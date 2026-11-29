//! The GTK machine chooser's model (T3674, Linux L11a-2): which machines it
//! lists, what each row and the detail header say, and which of a machine's
//! sessions are shown in what order. Pure, so it runs in the `none` lane;
//! `MachineChooser.zig` keeps the widgets, the workers and the opens.
//!
//! Almost every rule is win32's, which is Mac's word for word, so the three
//! seats cannot drift: the row and detail wording (`chooser_rows`), the
//! roster's filter, labels and Resume target (`chooser_sessions`), the sort
//! (`chooser_session_sort`) and the hover sentences (`chooser_help`). What
//! lives here is only the glue the GTK dialog needs between them.
const std = @import("std");

pub const chooser_rows = @import("../win32/chooser_rows.zig");
pub const chooser_sessions = @import("../win32/chooser_sessions.zig");
pub const chooser_session_sort = @import("../win32/chooser_session_sort.zig");
pub const chooser_help = @import("../win32/chooser_help.zig");
pub const chooser_cpu = @import("../win32/chooser_cpu.zig");

/// The local machine's row id. Never a relay device id: those are UUIDs.
pub const local_id = "local";

/// The local machine's detail header. Mac reads "This Mac", Windows "This
/// PC" (what each shell calls it); a Linux desktop has no house name for it,
/// so the plain one.
pub const local_detail_title = "This Computer";

pub const Kind = enum { local, relay };

/// One row of the machine list. Strings borrow the chooser's arena.
pub const Machine = struct {
    kind: Kind,
    /// `local_id`, or the relay device id.
    id: []const u8,
    name: []const u8,
    hostname: ?[]const u8 = null,
    presence: chooser_rows.Presence = .checking,

    pub fn isLocal(self: Machine) bool {
        return self.kind == .local;
    }

    /// The row as the list draws it (win32's `localRow` / `deviceRow`).
    pub fn rowText(self: Machine) chooser_rows.RowText {
        return switch (self.kind) {
            .local => chooser_rows.localRow(),
            .relay => chooser_rows.deviceRow(self.name, self.hostname, self.presence),
        };
    }

    /// The detail pane's title: "This Computer" for Local, else the name.
    pub fn detailTitle(self: Machine) []const u8 {
        return switch (self.kind) {
            .local => local_detail_title,
            .relay => self.name,
        };
    }

    /// The detail pane's subtitle: Mac's "N sessions" once the roster has
    /// loaded, then the machine's reachability and hostname
    /// (`chooser_rows.deviceDetail`). Local is "This machine".
    pub fn detailSubtitle(self: Machine, buf: []u8, sessions: ?usize) []const u8 {
        var inner: [256]u8 = undefined;
        const tail: []const u8 = switch (self.kind) {
            .local => "This machine",
            .relay => chooser_rows.deviceDetail(&inner, self.name, self.hostname, self.presence).subtitle,
        };
        const n = sessions orelse return copy(buf, tail);
        var cb: [32]u8 = undefined;
        const count = chooser_sessions.countLabel(&cb, n);
        return std.fmt.bufPrint(buf, "{s} \u{00b7} {s}", .{ count, tail }) catch copy(buf, tail);
    }
};

fn copy(buf: []u8, s: []const u8) []const u8 {
    const n = @min(buf.len, s.len);
    @memcpy(buf[0..n], s[0..n]);
    return buf[0..n];
}

/// The index to select after the list was rebuilt: the row whose id was
/// selected before (a refresh keeps the user's place), else the first row.
/// Null only for an empty list.
pub fn reselect(ids: []const []const u8, previous: ?[]const u8) ?usize {
    if (ids.len == 0) return null;
    if (previous) |p| for (ids, 0..) |id, i| if (std.mem.eql(u8, id, p)) return i;
    return 0;
}

// ---------------------------------------------------------------------
// The roster
// ---------------------------------------------------------------------

/// One roster session as the chooser reads it: the shared row model, and
/// whether one of our panes holds it (Show rather than Resume).
pub const Entry = struct {
    session: chooser_sessions.Session,
    open_locally: bool = false,
};

/// The most sessions one machine's roster shows.
pub const max_rows = 256;

/// Which roster entries are shown, in what order: only actionable ones
/// (`chooser_sessions.isActionable` - a session still running, and not held
/// by a viewer that is not ours), sorted by `order` on the label each row
/// shows, ties by id (`chooser_session_sort.less`). `labels[i]` is entry
/// i's label and `cpus[i]` its newest CPU reading (T3812), compared as the
/// whole percent the meter DISPLAYS (`displayedCpu`) so sub-point jitter in
/// the pushed stream never reshuffles rows that read alike. `cpus` may be
/// empty (no stream): every row then sorts as 0%, i.e. by name.
pub fn displayed(
    out: []usize,
    entries: []const Entry,
    labels: []const []const u8,
    cpus: []const ?f32,
    order: chooser_session_sort.Order,
) []usize {
    std.debug.assert(labels.len == entries.len);
    std.debug.assert(cpus.len == 0 or cpus.len == entries.len);
    var n: usize = 0;
    for (entries, 0..) |e, i| {
        if (n == out.len) break;
        if (!chooser_sessions.isActionable(e.session, e.open_locally)) continue;
        out[n] = i;
        n += 1;
    }
    const Ctx = struct {
        entries: []const Entry,
        labels: []const []const u8,
        cpus: []const ?f32,
        order: chooser_session_sort.Order,
        fn cpuOf(ctx: @This(), i: usize) i32 {
            if (ctx.cpus.len == 0) return 0;
            return chooser_session_sort.displayedCpu(ctx.cpus[i]);
        }
        fn lessThan(ctx: @This(), a: usize, b: usize) bool {
            return chooser_session_sort.less(ctx.order, .{
                .name = ctx.labels[a],
                .cpu = ctx.cpuOf(a),
                .id = ctx.entries[a].session.id,
            }, .{
                .name = ctx.labels[b],
                .cpu = ctx.cpuOf(b),
                .id = ctx.entries[b].session.id,
            });
        }
    };
    std.sort.pdq(usize, out[0..n], Ctx{ .entries = entries, .labels = labels, .cpus = cpus, .order = order }, Ctx.lessThan);
    return out[0..n];
}

/// The column headers, left to right: CPU over the meter column (only while
/// the machine's agent serves the stream), then Name. win32's
/// `paintHeader` order, Mac's `sessionHeader`.
pub const header_keys = [_]chooser_session_sort.Key{ .cpu, .name };

/// The chevron on a header: the ACTIVE column names its direction (the sort
/// is never signalled by row order alone), an inactive one has none.
pub fn headerIcon(order: chooser_session_sort.Order, key: chooser_session_sort.Key) ?[:0]const u8 {
    if (order.key != key) return null;
    return if (order.ascending) "pan-up-symbolic" else "pan-down-symbolic";
}

/// The meter column's width in GTK px: win32's `chooser_cpu.columnWidth` at
/// scale 1 (GTK px are already logical), so the bar, its gap and the number
/// keep Mac's proportions.
pub fn meterWidth() i32 {
    return chooser_cpu.columnWidth(1);
}

/// The CSS class a reading's TONE is drawn in (`chooser_cpu.tone`): warn
/// past 40%, danger from one full core, else none. The classes resolve to
/// libadwaita's own warning / error colours, so they clear contrast on both
/// light and dark.
pub fn meterClass(cpu_pct: f32) ?[:0]const u8 {
    return switch (chooser_cpu.tone(cpu_pct)) {
        .warn => "gz-cpu-warn",
        .danger => "gz-cpu-danger",
        else => null,
    };
}

/// A session card's second line: its working directory, then what it runs
/// (`chooser_sessions.command`), joined by a middle dot. Empty when neither
/// is known.
pub fn subline(buf: []u8, s: chooser_sessions.Session) []const u8 {
    const cwd = nonEmpty(s.cwd);
    const cmd = chooser_sessions.command(s);
    if (cwd != null and cmd != null)
        return std.fmt.bufPrint(buf, "{s} \u{00b7} {s}", .{ cwd.?, cmd.? }) catch copy(buf, cwd.?);
    return copy(buf, cwd orelse cmd orelse "");
}

/// The card's action button (Mac `sessionDetailRow`, T1746): a session open
/// in one of our windows is brought forward, any other is resumed.
pub fn actionLabel(open_locally: bool) []const u8 {
    return if (open_locally) "Show" else "Resume";
}

pub fn actionHelp(open_locally: bool) []const u8 {
    return if (open_locally) chooser_help.show_session else chooser_help.resume_session;
}

/// The roster region's placeholder when it has no rows to draw: the state's
/// own sentence, else "No active sessions" for a loaded but empty list.
pub fn placeholder(state: chooser_sessions.State, shown: usize) ?[]const u8 {
    if (chooser_sessions.stateText(state)) |t| return t;
    if (shown == 0) return chooser_sessions.empty_text;
    return null;
}

/// The roster state a failed fetch lands in: a refused credential and a
/// protocol skew are told apart from "couldn't reach", because each sends
/// the user somewhere different (T319, T628).
pub fn failureState(err: anyerror) chooser_sessions.State {
    if (err == error.Unauthorized) return .unauthorized;
    return switch (dial_failure.classify(err)) {
        .incompatible => .incompatible,
        .unauthorized => .unauthorized,
        .unreachable_machine => .failed,
    };
}

const dial_failure = @import("../win32/dial_failure.zig");

// ---------------------------------------------------------------------
// The account row (T3575): win32's words (`relay_account_text`), Mac's
// composition - the email over Sign Out, or the Sign in with Google button
// alone - plus one sentence only Linux needs: where the sign-in is kept.
// ---------------------------------------------------------------------

pub const relay_account_text = @import("../win32/relay_account_text.zig");

/// Which account operation is running, if any.
pub const Busy = enum { none, sign_in, sign_out };

pub const AccountInput = struct {
    /// The stored account's email; null when nothing is stored.
    email: ?[]const u8 = null,
    /// A `GHOSTTY_RELAY_TOKEN` stands in for an account (a developer's).
    env_token: bool = false,
    /// This build carries a Google OAuth client id.
    configured: bool = true,
    busy: Busy = .none,
    /// The signed-out row's "still removing it" sentence while a forced
    /// sign-out's revocation is owed (`pendingRevocationText`, T3676), or "".
    pending: []const u8 = "",
};

pub const AccountView = struct {
    /// The row's line; "" draws no line (Mac's signed-out row is the button
    /// alone, win32 T316).
    status: []const u8,
    /// The button's caption; null hides it (an unconfigured build has
    /// nothing to press, win32 T747).
    button: ?[]const u8,
    sensitive: bool,
    /// Sign Out when an account is stored; else Sign In.
    signs_out: bool,
};

pub fn accountView(buf: []u8, in: AccountInput) AccountView {
    const email = nonEmpty(in.email);
    const stored = email != null;
    if (in.busy != .none) return .{
        .status = if (in.busy == .sign_in)
            relay_account_text.statusText(email, true, in.configured, "")
        else
            "Signing out\u{2026}",
        .button = if (in.busy == .sign_in)
            relay_account_text.buttonLabel(false, true)
        else
            relay_account_text.buttonLabel(true, false),
        .sensitive = false,
        .signs_out = in.busy == .sign_out,
    };
    const status: []const u8 = if (email) |e|
        (std.fmt.bufPrint(buf, "Signed in as {s}", .{e}) catch e)
    else if (in.env_token)
        "Signed in as your account"
    else
        relay_account_text.statusText(null, false, in.configured, in.pending);
    // Sign Out needs no client id; Sign In does.
    const button: ?[]const u8 = if (stored)
        relay_account_text.buttonLabel(true, false)
    else if (in.configured)
        relay_account_text.buttonLabel(false, false)
    else
        null;
    return .{ .status = status, .button = button, .sensitive = true, .signs_out = stored };
}

/// The line under a stored account when it lives in the 0600 file rather
/// than a keyring (`relay_account.location() == .file`). WSL runs no keyring
/// daemon, so this is the WSL default; the Mac (Keychain) and Windows
/// (DPAPI) rows never need it. `path` is shown under `~` when it is in
/// `home`.
pub fn storeNote(buf: []u8, path: []const u8, home: ?[]const u8) []const u8 {
    var shown = path;
    var tilde = false;
    if (nonEmpty(home)) |h| {
        const hh = std.mem.trimRight(u8, h, "/");
        if (hh.len > 0 and path.len > hh.len + 1 and std.mem.startsWith(u8, path, hh) and path[hh.len] == '/') {
            shown = path[hh.len + 1 ..];
            tilde = true;
        }
    }
    return std.fmt.bufPrint(
        buf,
        "No keyring is running, so your sign-in is kept in a private file only you can read ({s}{s}).",
        .{ if (tilde) "~/" else "", shown },
    ) catch "No keyring is running, so your sign-in is kept in a private file only you can read.";
}

fn nonEmpty(v: ?[]const u8) ?[]const u8 {
    const s = v orelse return null;
    return if (s.len == 0) null else s;
}

// ---------------------------------------------------------------------
// The management menu (T3814): win32's model (`chooser_menu`, Mac's
// `managementActions`) and win32's words for the flows behind it
// (`chooser_manage_text`). The GTK dialog shows it from a `...` button in
// the detail header and from a right-click on a machine row, both built
// from `menu`, so the two cannot disagree.
// ---------------------------------------------------------------------

pub const chooser_menu = @import("../win32/chooser_menu.zig");
pub const manage_text = @import("../win32/chooser_manage_text.zig");

/// The menu state for `m`. Host Settings is wired on GTK
/// (`HostSettingsDialog`), so it is on; the chooser lists no direct-TCP
/// machines, so a non-local row is a relay row.
pub fn menuState(m: Machine) chooser_menu.State {
    return .{
        .kind = switch (m.kind) {
            .local => .local,
            .relay => .relay,
        },
        .host_settings = true,
    };
}

/// `m`'s menu (empty for Local, which has no management actions).
pub fn menu(m: Machine, out: *[chooser_menu.max_items]chooser_menu.Item) []chooser_menu.Item {
    return chooser_menu.build(menuState(m), out);
}

/// An item's label as GTK shows it: win32's title with the real ellipsis,
/// the character the detail pane's Host Settings button already uses.
pub fn menuLabel(id: chooser_menu.Id) [:0]const u8 {
    return switch (id) {
        .host_settings => "Host Settings\u{2026}",
        .rename => "Rename\u{2026}",
        .remove => "Remove from Account\u{2026}",
    };
}

/// The action an item fires, in the chooser's `chooser.` action group.
pub fn menuAction(id: chooser_menu.Id) [:0]const u8 {
    return switch (id) {
        .host_settings => "chooser.host-settings",
        .rename => "chooser.rename",
        .remove => "chooser.remove",
    };
}

/// The item a `chooser.<name>` action names (with or without the group
/// prefix), or null for anything else - the one dispatch both the button's
/// menu and the row's right-click land in.
pub fn menuIdOf(action: []const u8) ?chooser_menu.Id {
    const prefix = "chooser.";
    inline for (std.meta.fields(chooser_menu.Id)) |f| {
        const id: chooser_menu.Id = @enumFromInt(f.value);
        const full = menuAction(id);
        if (std.mem.eql(u8, action, full) or std.mem.eql(u8, action, full[prefix.len..])) return id;
    }
    return null;
}

// ---------------------------------------------------------------------
// Keyboard: the filter, the machine cursor and the roster cursor (T3815)
// ---------------------------------------------------------------------
//
// Mac's `MachineChooserView` and win32's `handleKey`: the dialog is driven
// from the keyboard with focus parked in the filter field. Up/Down walk the
// machines; Right steps into the selected machine's sessions, where Up/Down
// walk the rows (above the first hands back to the machines) and Left steps
// back out; Return resumes the session under the cursor, else runs the
// machine's primary action (New Window); Escape closes.

pub const text_search = @import("../win32/text_search.zig");

/// The filter field's placeholder (Mac `TextField("Filter machines…")`,
/// win32's EM_SETCUEBANNER).
pub const filter_placeholder = "Filter machines\u{2026}";
/// The machine column when the filter matches nothing (Mac, win32).
pub const no_machines = "No machines";

/// Whether machine `m` survives filter `needle`: Mac's
/// `filteredMachines` - a case-insensitive substring of the name or the
/// hostname, and Local only while "Local" contains it. An empty needle
/// keeps everything.
pub fn machineMatches(m: Machine, needle: []const u8) bool {
    if (needle.len == 0) return true;
    return switch (m.kind) {
        .local => text_search.containsIgnoreCase("Local", needle),
        .relay => text_search.containsIgnoreCase(m.name, needle) or
            (if (m.hostname) |h| text_search.containsIgnoreCase(h, needle) else false),
    };
}

/// The indices into `machines` the list shows under `needle`, in order.
pub fn filtered(out: []usize, machines: []const Machine, needle: []const u8) []usize {
    var n: usize = 0;
    for (machines, 0..) |m, i| {
        if (n == out.len) break;
        if (!machineMatches(m, needle)) continue;
        out[n] = i;
        n += 1;
    }
    return out[0..n];
}

/// The key a routing decision is about; anything else is `.other`.
pub const Key = enum { up, down, left, right, enter, escape, other };

pub const KeyInput = struct {
    key: Key,
    /// The filter field holds the keyboard focus.
    filter_focused: bool = true,
    /// Bytes typed into the filter.
    filter_len: usize = 0,
    /// A button (or any control other than the filter and the lists) holds
    /// focus: Return belongs to IT, as it does on win32.
    button_focused: bool = false,
    /// The roster cursor's anchored session is still displayed.
    in_roster: bool = false,
};

pub const KeyAction = union(enum) {
    /// Not ours: let GTK deliver it (typing into the filter, a caret move,
    /// Return on a focused button).
    pass,
    close,
    /// Step the machine selection by this many rows (clamped).
    machine_step: i32,
    /// Step the roster cursor by this many rows (`chooser_session_sort.steppedCursor`).
    roster_step: i32,
    enter_roster,
    leave_roster,
    resume_cursor,
    /// The selected machine's primary action: New Window.
    open_selection,
};

/// Whether Left/Right belong to the roster cursor rather than to the filter's
/// caret: the filter owns them while it has focus AND text to move through
/// (win32 `horizontalIsNav`).
pub fn horizontalIsNav(filter_focused: bool, filter_len: usize) bool {
    return !(filter_focused and filter_len > 0);
}

/// What a key does in the chooser. Pure.
pub fn routeKey(in: KeyInput) KeyAction {
    return switch (in.key) {
        .escape => .close,
        .enter => if (in.button_focused)
            .pass
        else if (in.in_roster)
            .resume_cursor
        else
            .open_selection,
        .left, .right => if (in.button_focused or !horizontalIsNav(in.filter_focused, in.filter_len))
            .pass
        else if (in.key == .right)
            .enter_roster
        else
            .leave_roster,
        .up, .down => blk: {
            if (in.button_focused) break :blk .pass;
            const d: i32 = if (in.key == .up) -1 else 1;
            break :blk if (in.in_roster) .{ .roster_step = d } else .{ .machine_step = d };
        },
        .other => .pass,
    };
}

/// The machine row after stepping `delta` from `current` over `count` shown
/// rows: clamped at both ends (no wrap), and the first row from no selection.
/// Null only for an empty list.
pub fn machineStep(current: ?usize, delta: i32, count: usize) ?usize {
    if (count == 0) return null;
    const cur = current orelse return 0;
    const next = @as(i64, @intCast(@min(cur, count - 1))) + delta;
    if (next < 0) return 0;
    if (next >= count) return count - 1;
    return @intCast(next);
}

/// Where the roster cursor sits in `shown` (displayed order) when it is
/// anchored to session `anchor`: its index, or null when that session is no
/// longer displayed (it exited, was ended, or the machine changed).
pub fn cursorIndex(
    entries: []const Entry,
    shown: []const usize,
    anchor: ?[]const u8,
) ?usize {
    const id = anchor orelse return null;
    for (shown, 0..) |e, i| if (std.mem.eql(u8, entries[e].session.id, id)) return i;
    return null;
}

/// Right: the displayed index the cursor enters at - where it already is when
/// its anchor still resolves, else the first row. Null for an empty roster.
pub fn enterIndex(entries: []const Entry, shown: []const usize, anchor: ?[]const u8) ?usize {
    if (shown.len == 0) return null;
    return cursorIndex(entries, shown, anchor) orelse 0;
}

// ---------------------------------------------------------------------
// Tests
// ---------------------------------------------------------------------

const testing = std.testing;

test "filter: name or hostname, case-insensitive; Local only under 'Local'" {
    const ms = [_]Machine{
        .{ .kind = .local, .id = local_id, .name = "Local" },
        .{ .kind = .relay, .id = "d1", .name = "Studio Mac", .hostname = "studio.lan" },
        .{ .kind = .relay, .id = "d2", .name = "Build Box", .hostname = null },
    };
    var buf: [8]usize = undefined;
    try testing.expectEqualSlices(usize, &.{ 0, 1, 2 }, filtered(&buf, &ms, ""));
    try testing.expectEqualSlices(usize, &.{1}, filtered(&buf, &ms, "STUDIO"));
    try testing.expectEqualSlices(usize, &.{1}, filtered(&buf, &ms, ".lan"));
    try testing.expectEqualSlices(usize, &.{2}, filtered(&buf, &ms, "box"));
    try testing.expectEqualSlices(usize, &.{0}, filtered(&buf, &ms, "loc"));
    try testing.expectEqualSlices(usize, &.{}, filtered(&buf, &ms, "zzz"));
    // A device named like Local is matched by its own name, not Local's rule.
    const named = Machine{ .kind = .relay, .id = "d3", .name = "Office" };
    try testing.expect(!machineMatches(named, "local"));
    // A short out buffer caps rather than overflows.
    var one: [1]usize = undefined;
    try testing.expectEqualSlices(usize, &.{0}, filtered(&one, &ms, ""));
}

test "routeKey: win32 handleKey's table" {
    // Escape always closes.
    try testing.expectEqual(KeyAction.close, routeKey(.{ .key = .escape }));
    try testing.expectEqual(KeyAction.close, routeKey(.{ .key = .escape, .button_focused = true }));
    // Return: a focused button keeps it; the roster cursor resumes; else New Window.
    try testing.expectEqual(KeyAction.pass, routeKey(.{ .key = .enter, .button_focused = true, .in_roster = true }));
    try testing.expectEqual(KeyAction.resume_cursor, routeKey(.{ .key = .enter, .in_roster = true }));
    try testing.expectEqual(KeyAction.open_selection, routeKey(.{ .key = .enter }));
    // Up/Down: the roster when the cursor is in it, else the machines.
    try testing.expectEqual(KeyAction{ .machine_step = -1 }, routeKey(.{ .key = .up }));
    try testing.expectEqual(KeyAction{ .machine_step = 1 }, routeKey(.{ .key = .down, .filter_len = 3 }));
    try testing.expectEqual(KeyAction{ .roster_step = 1 }, routeKey(.{ .key = .down, .in_roster = true }));
    try testing.expectEqual(KeyAction.pass, routeKey(.{ .key = .down, .button_focused = true }));
    // Right/Left: navigation from an empty filter or from a list...
    try testing.expectEqual(KeyAction.enter_roster, routeKey(.{ .key = .right }));
    try testing.expectEqual(KeyAction.leave_roster, routeKey(.{ .key = .left, .in_roster = true }));
    try testing.expectEqual(KeyAction.enter_roster, routeKey(.{ .key = .right, .filter_focused = false, .filter_len = 4 }));
    // ...but caret keys in a filter with text, and a button's own.
    try testing.expectEqual(KeyAction.pass, routeKey(.{ .key = .right, .filter_len = 4 }));
    try testing.expectEqual(KeyAction.pass, routeKey(.{ .key = .left, .filter_len = 1, .in_roster = true }));
    try testing.expectEqual(KeyAction.pass, routeKey(.{ .key = .right, .button_focused = true }));
    try testing.expectEqual(KeyAction.pass, routeKey(.{ .key = .other }));
}

test "machineStep: clamps at both ends, starts at the top, empty is null" {
    try testing.expectEqual(@as(?usize, null), machineStep(0, 1, 0));
    try testing.expectEqual(@as(?usize, 0), machineStep(null, 1, 3));
    try testing.expectEqual(@as(?usize, 0), machineStep(null, -1, 3));
    try testing.expectEqual(@as(?usize, 1), machineStep(0, 1, 3));
    try testing.expectEqual(@as(?usize, 2), machineStep(2, 1, 3));
    try testing.expectEqual(@as(?usize, 0), machineStep(0, -1, 3));
    // A selection past a list the filter just shortened steps from its end.
    try testing.expectEqual(@as(?usize, 0), machineStep(5, -1, 2));
}

test "roster cursor: anchored to the session id, so it follows a re-sort" {
    const mk = struct {
        fn e(id: []const u8) Entry {
            return .{ .session = .{ .id = id, .activity = "idle" } };
        }
    };
    const entries = [_]Entry{ mk.e("a"), mk.e("b"), mk.e("c") };
    // Displayed as c, a, b (a CPU sort, say).
    const shown = [_]usize{ 2, 0, 1 };
    try testing.expectEqual(@as(?usize, 1), cursorIndex(&entries, &shown, "a"));
    // The list re-sorts underneath it to b, c, a: the cursor follows "a".
    const resorted = [_]usize{ 1, 2, 0 };
    try testing.expectEqual(@as(?usize, 2), cursorIndex(&entries, &resorted, "a"));
    // A session that left the roster resolves to nothing - back to machines.
    try testing.expectEqual(@as(?usize, null), cursorIndex(&entries, &shown, "gone"));
    try testing.expectEqual(@as(?usize, null), cursorIndex(&entries, &shown, null));
    // Right enters at the anchor if it resolves, else the first row.
    try testing.expectEqual(@as(?usize, 1), enterIndex(&entries, &shown, "a"));
    try testing.expectEqual(@as(?usize, 0), enterIndex(&entries, &shown, "gone"));
    try testing.expectEqual(@as(?usize, null), enterIndex(&entries, &.{}, null));
    // Stepping uses win32's steppedCursor: above the top leaves the list.
    try testing.expectEqual(@as(?usize, null), chooser_session_sort.steppedCursor(0, -1, 3));
    try testing.expectEqual(@as(?usize, 2), chooser_session_sort.steppedCursor(2, 1, 3));
}

test "filter wording is Mac's" {
    try testing.expectEqualStrings("Filter machines\u{2026}", filter_placeholder);
    try testing.expectEqualStrings("No machines", no_machines);
}

test "menu: Local has none; a relay machine gets Host Settings | Rename | Remove" {
    var buf: [chooser_menu.max_items]chooser_menu.Item = undefined;
    const local: Machine = .{ .kind = .local, .id = local_id, .name = "Local" };
    try testing.expectEqual(@as(usize, 0), menu(local, &buf).len);
    try testing.expect(!chooser_menu.hasMenu(menuState(local)));

    const relay: Machine = .{ .kind = .relay, .id = "d1", .name = "Box" };
    const items = menu(relay, &buf);
    const want = [_]?chooser_menu.Id{ .host_settings, null, .rename, null, .remove };
    try testing.expectEqual(want.len, items.len);
    for (items, want) |item, w| switch (item) {
        .separator => try testing.expect(w == null),
        .cmd => |c| try testing.expectEqual(w.?, c.id),
    };
}

test "menuLabel is win32's title with a real ellipsis, so the seats cannot drift" {
    const ellipsis = "\u{2026}";
    var buf: [chooser_menu.max_items]chooser_menu.Item = undefined;
    for (chooser_menu.build(.{ .kind = .relay, .host_settings = true }, &buf)) |item| switch (item) {
        .separator => {},
        .cmd => |c| {
            var utf8: [64]u8 = undefined;
            const n = try std.unicode.utf16LeToUtf8(&utf8, c.title);
            const win = utf8[0..n];
            try testing.expect(std.mem.endsWith(u8, win, "..."));
            const label: []const u8 = menuLabel(c.id);
            try testing.expect(std.mem.endsWith(u8, label, ellipsis));
            try testing.expectEqualStrings(win[0 .. win.len - 3], label[0 .. label.len - ellipsis.len]);
        },
    };
}

test "menuAction and menuIdOf round-trip, with or without the group prefix" {
    inline for (std.meta.fields(chooser_menu.Id)) |f| {
        const id: chooser_menu.Id = @enumFromInt(f.value);
        try testing.expectEqual(id, menuIdOf(menuAction(id)).?);
        try testing.expectEqual(id, menuIdOf(menuAction(id)["chooser.".len..]).?);
    }
    try testing.expect(menuIdOf("chooser.close") == null);
    try testing.expect(menuIdOf("") == null);
}

test "Local reads Local in the list and This Computer in the detail" {
    const m: Machine = .{ .kind = .local, .id = local_id, .name = "Local" };
    try testing.expectEqualStrings("Local", m.rowText().title);
    try testing.expectEqualStrings("This machine", m.rowText().subtitle);
    try testing.expectEqualStrings(local_detail_title, m.detailTitle());
    var buf: [128]u8 = undefined;
    try testing.expectEqualStrings("This machine", m.detailSubtitle(&buf, null));
    try testing.expectEqualStrings("2 sessions \u{00b7} This machine", m.detailSubtitle(&buf, 2));
}

test "a relay row names its presence and a hostname that adds something" {
    const m: Machine = .{ .kind = .relay, .id = "d1", .name = "box", .hostname = "box.lan", .presence = .online };
    try testing.expectEqualStrings("box", m.rowText().title);
    try testing.expectEqualStrings("box.lan", m.rowText().subtitle);
    var buf: [128]u8 = undefined;
    try testing.expectEqualStrings("Online \u{00b7} box.lan", m.detailSubtitle(&buf, null));
    try testing.expectEqualStrings("1 session \u{00b7} Online \u{00b7} box.lan", m.detailSubtitle(&buf, 1));
    const same: Machine = .{ .kind = .relay, .id = "d2", .name = "Box", .hostname = "box", .presence = .checking };
    try testing.expectEqualStrings("Relay device", same.rowText().subtitle);
    try testing.expectEqualStrings("Checking status", same.detailSubtitle(&buf, null));
}

test "reselect keeps the selected id, else the first row" {
    const ids = [_][]const u8{ "local", "a", "b" };
    try testing.expectEqual(@as(?usize, 2), reselect(&ids, "b"));
    try testing.expectEqual(@as(?usize, 0), reselect(&ids, "gone"));
    try testing.expectEqual(@as(?usize, 0), reselect(&ids, null));
    try testing.expectEqual(@as(?usize, null), reselect(&.{}, "a"));
}

test "displayed: only running sessions not held elsewhere, sorted by label then id" {
    const entries = [_]Entry{
        .{ .session = .{ .id = "s1", .alive = true } },
        .{ .session = .{ .id = "s2", .alive = false } }, // exited: never a row
        .{ .session = .{ .id = "s3", .alive = true, .attached = true } }, // another viewer's
        .{ .session = .{ .id = "s4", .alive = true, .attached = true }, .open_locally = true }, // ours: Show
        .{ .session = .{ .id = "s0", .alive = true } },
    };
    const labels = [_][]const u8{ "zsh", "x", "y", "Build", "zsh" };
    var out: [8]usize = undefined;
    const asc = displayed(&out, &entries, &labels, &.{}, chooser_session_sort.initial);
    try testing.expectEqualSlices(usize, &.{ 3, 4, 0 }, asc);
    var out2: [8]usize = undefined;
    const desc = displayed(&out2, &entries, &labels, &.{}, .{ .key = .name, .ascending = false });
    // Ties stay ascending by id whichever way the column points.
    try testing.expectEqualSlices(usize, &.{ 4, 0, 3 }, desc);
}

test "displayed: a CPU sort orders by the displayed percent, busiest first, ties by name" {
    const entries = [_]Entry{
        .{ .session = .{ .id = "s1", .alive = true } },
        .{ .session = .{ .id = "s2", .alive = true } },
        .{ .session = .{ .id = "s3", .alive = true } },
        .{ .session = .{ .id = "s4", .alive = true } },
    };
    const labels = [_][]const u8{ "alpha", "beta", "gamma", "delta" };
    // gamma and beta DISPLAY the same 17%: the name breaks the tie, so the
    // pushed stream's fractional jitter cannot swap them. No reading is 0%.
    const cpus = [_]?f32{ 3.2, 16.6, 17.4, null };
    var out: [8]usize = undefined;
    const busiest = displayed(&out, &entries, &labels, &cpus, chooser_session_sort.toggled(chooser_session_sort.initial, .cpu));
    try testing.expectEqualSlices(usize, &.{ 1, 2, 0, 3 }, busiest);
    var out2: [8]usize = undefined;
    const quietest = displayed(&out2, &entries, &labels, &cpus, .{ .key = .cpu, .ascending = true });
    try testing.expectEqualSlices(usize, &.{ 3, 0, 1, 2 }, quietest);
    // Readings do not move a NAME sort.
    var out3: [8]usize = undefined;
    try testing.expectEqualSlices(usize, &.{ 0, 1, 3, 2 }, displayed(&out3, &entries, &labels, &cpus, chooser_session_sort.initial));
}

test "headerIcon: only the active column carries a chevron, pointing its way" {
    const by_name = chooser_session_sort.initial;
    try testing.expectEqualStrings("pan-up-symbolic", headerIcon(by_name, .name).?);
    try testing.expectEqual(@as(?[:0]const u8, null), headerIcon(by_name, .cpu));
    const by_cpu = chooser_session_sort.toggled(by_name, .cpu);
    try testing.expectEqualStrings("pan-down-symbolic", headerIcon(by_cpu, .cpu).?);
    try testing.expectEqual(@as(?[:0]const u8, null), headerIcon(by_cpu, .name));
}

test "meterClass follows chooser_cpu's tones: quiet, warn past 40%, danger from a core" {
    try testing.expectEqual(@as(?[:0]const u8, null), meterClass(0));
    try testing.expectEqual(@as(?[:0]const u8, null), meterClass(39.4));
    try testing.expectEqualStrings("gz-cpu-warn", meterClass(40).?);
    try testing.expectEqualStrings("gz-cpu-danger", meterClass(100).?);
    try testing.expectEqualStrings("gz-cpu-danger", meterClass(380).?);
    try testing.expect(meterWidth() > 0);
}

test "displayed never writes past its buffer" {
    const entries = [_]Entry{
        .{ .session = .{ .id = "a", .alive = true } },
        .{ .session = .{ .id = "b", .alive = true } },
        .{ .session = .{ .id = "c", .alive = true } },
    };
    const labels = [_][]const u8{ "a", "b", "c" };
    var out: [2]usize = undefined;
    try testing.expectEqual(@as(usize, 2), displayed(&out, &entries, &labels, &.{}, chooser_session_sort.initial).len);
}

test "subline joins the folder and the command" {
    var buf: [128]u8 = undefined;
    try testing.expectEqualStrings("/src \u{00b7} make", subline(&buf, .{ .cwd = "/src", .fg_cmd = "make" }));
    try testing.expectEqualStrings("/src", subline(&buf, .{ .cwd = "/src" }));
    try testing.expectEqualStrings("vim x", subline(&buf, .{ .argv = "vim x" }));
    try testing.expectEqualStrings("", subline(&buf, .{ .cwd = "" }));
}

test "the action button and its help follow whether the session is open here" {
    try testing.expectEqualStrings("Show", actionLabel(true));
    try testing.expectEqualStrings("Resume", actionLabel(false));
    try testing.expectEqualStrings(chooser_help.show_session, actionHelp(true));
    try testing.expectEqualStrings(chooser_help.resume_session, actionHelp(false));
}

test "placeholder: a state's sentence, the empty sentence, or rows" {
    try testing.expectEqualStrings(chooser_sessions.loading_text, placeholder(.loading, 0).?);
    try testing.expectEqualStrings(chooser_sessions.empty_text, placeholder(.loaded, 0).?);
    try testing.expectEqual(@as(?[]const u8, null), placeholder(.loaded, 3));
    try testing.expectEqualStrings(chooser_sessions.unauthorized_text, placeholder(failureState(error.Unauthorized), 0).?);
    try testing.expectEqual(chooser_sessions.State.failed, failureState(error.ConnectionRefused));
}

test "accountView: Mac's composition - email over Sign Out, or the button alone" {
    var buf: [200]u8 = undefined;
    const in_ = accountView(&buf, .{ .email = "me@example.com" });
    try testing.expectEqualStrings("Signed in as me@example.com", in_.status);
    try testing.expectEqualStrings("Sign Out", in_.button.?);
    try testing.expect(in_.signs_out and in_.sensitive);

    const out = accountView(&buf, .{});
    try testing.expectEqualStrings("", out.status);
    try testing.expectEqualStrings("Sign in with Google\u{2026}", out.button.?);
    try testing.expect(!out.signs_out and out.sensitive);

    // An empty stored email reads as nothing stored.
    try testing.expect(!accountView(&buf, .{ .email = "" }).signs_out);
}

test "accountView: an env token is an account with nothing to sign out of" {
    var buf: [200]u8 = undefined;
    const v = accountView(&buf, .{ .env_token = true });
    try testing.expectEqualStrings("Signed in as your account", v.status);
    try testing.expectEqualStrings("Sign in with Google\u{2026}", v.button.?);
    try testing.expect(!v.signs_out);
}

test "accountView: an unconfigured build has no Sign In button, but keeps Sign Out" {
    var buf: [200]u8 = undefined;
    const v = accountView(&buf, .{ .configured = false });
    try testing.expectEqualStrings(relay_account_text.unconfigured_status, v.status);
    try testing.expect(v.button == null);
    const s = accountView(&buf, .{ .configured = false, .email = "me@example.com" });
    try testing.expectEqualStrings("Sign Out", s.button.?);
}

test "accountView: busy rows say what is happening and cannot be pressed again" {
    var buf: [200]u8 = undefined;
    const i = accountView(&buf, .{ .busy = .sign_in });
    try testing.expectEqualStrings(relay_account_text.statusText(null, true, true, ""), i.status);
    try testing.expectEqualStrings("Signing in\u{2026}", i.button.?);
    try testing.expect(!i.sensitive);
    const o = accountView(&buf, .{ .busy = .sign_out, .email = "me@example.com" });
    try testing.expectEqualStrings("Signing out\u{2026}", o.status);
    try testing.expect(!o.sensitive and o.signs_out);
}

test "accountView: a signed-out row says a forced sign-out is still removing this machine (T3676)" {
    var buf: [200]u8 = undefined;
    var pb: [256]u8 = undefined;
    const pending = relay_account_text.pendingRevocationText(&pb, "me@example.com");
    const v = accountView(&buf, .{ .pending = pending });
    try testing.expectEqualStrings(pending, v.status);
    try testing.expectEqualStrings("Sign in with Google\u{2026}", v.button.?);
    // Mac shows it only under a live Sign In: an unconfigured build keeps
    // its setup pointer, and a signed-in row its email.
    try testing.expectEqualStrings(
        relay_account_text.unconfigured_status,
        accountView(&buf, .{ .pending = pending, .configured = false }).status,
    );
    try testing.expectEqualStrings(
        "Signed in as me@example.com",
        accountView(&buf, .{ .pending = pending, .email = "me@example.com" }).status,
    );
}

test "storeNote: names the private file, under ~ when it is in home" {
    var buf: [300]u8 = undefined;
    try testing.expectEqualStrings(
        "No keyring is running, so your sign-in is kept in a private file only you can read (~/.local/share/ghoztty/account.dat).",
        storeNote(&buf, "/home/me/.local/share/ghoztty/account.dat", "/home/me/"),
    );
    // Outside home (a GHOSTTY_ACCOUNT_STORE override): the full path.
    try testing.expectEqualStrings(
        "No keyring is running, so your sign-in is kept in a private file only you can read (/tmp/x/a.dat).",
        storeNote(&buf, "/tmp/x/a.dat", "/home/me"),
    );
    // A sibling that merely shares the prefix is not under home.
    try testing.expect(std.mem.indexOf(u8, storeNote(&buf, "/home/meg/a.dat", "/home/me"), "(/home/meg/a.dat)") != null);
    // Too small a buffer still says the fact.
    var small: [8]u8 = undefined;
    try testing.expect(std.mem.indexOf(u8, storeNote(&small, "/a", null), "private file") != null);
}
