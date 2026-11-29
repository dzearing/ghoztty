//! The "New Remote Window" machine chooser on GTK (T3674, Linux L11a-2):
//! Ctrl+Shift+N, the window menu and Settings > Remote Machines open it.
//! Mac `MachineChooserView`, win32 `MachineChooser.zig`, as a libadwaita
//! dialog: the account line across the top, the machines on the left, the
//! selected machine's detail on the right - its name and state, New Window,
//! Host Settings..., and the sessions still running on it, each with Resume
//! (or Show, when one of our panes already holds it) and End.
//!
//! What it is for, on Linux today: a Disconnect (T3563) leaves the remote
//! session running, and this is where it comes back - Resume opens a window
//! whose pane ATTACHes to it.
//!
//! **It never waits on the network to open** (win32's T711). Rows come from
//! the remembered directory (`machine_cache`, shared with Settings), drawn as
//! "Checking status"; one fetch on a worker confirms who is online, and it
//! re-runs every `chooser_refresh.poll_ms` while the chooser is open, keeping
//! the list that is true through a transient failure.
//!
//! **A machine's roster is fetched on a worker** when it is selected, and
//! again in place on every poll tick, so a session a Disconnect just left
//! appears and one that exited goes. Local rides the shared local-agent
//! connection; a relay machine rides ONE warm connection (T3811, win32
//! T461): selecting it takes a `MachinePool` lease, which dials once, and
//! every fetch borrows that connection rather than dialing its own. The
//! roster is PUSHED on whichever connection the machine has (T3811, win32
//! T710: `RosterPush`), so it changes the moment a session does; the poll
//! refetch only runs for an agent too old to push.
//!
//! **Every session row carries a live CPU meter** (T3812, win32 T462/T812/
//! T813) when the machine's agent serves the pushed `session_cpu` stream
//! (`SessionCpu`, on the same connection the roster rides): a one-core bar
//! and its whole percent in a column reserved for every row, 0% shown, warn
//! and danger tones, the units on hover. **Name and CPU headers sort** the
//! list (win32 T602): a click flips the active column, an inactive one
//! starts in its natural direction, a chevron marks the active one, and the
//! order persists in `$XDG_STATE_HOME/ghoztty/chooser_session_sort`. Not
//! here yet, each a card of its own: Restore All (T335), See Activity,
//! rename and remove.
//!
//! **It is keyboard-first** (T3815, Mac `MachineChooserView`, win32
//! `handleKey`): focus opens in the "Filter machines..." field, which narrows
//! the list by name or hostname. Up/Down walk the machines; Right steps into
//! the selected machine's sessions, where Up/Down walk the rows (above the
//! first hands back) and Left steps out; Return resumes the session under the
//! cursor, else opens a New Window; Escape closes. The session cursor is
//! anchored to a session id, so it follows its row through a re-sort or a
//! CPU tick. The routing table is `rules.routeKey`.
//!
//! **The account row signs in and out** (T3575): Sign in with Google...
//! runs `relay_signin.signIn` on a worker (it waits on the browser for
//! minutes) and lands through `g_idle_add`; the store is the state, so a
//! chooser closed meanwhile is fine and the next one reads it. A sign-in
//! replays the relay-window record (`RelayWindows.start`). On Linux the row
//! also says when the sign-in is kept in a private file because no keyring
//! runs (the WSL default).
//!
//! One chooser at a time; GTK main thread only, except the job bodies, which
//! touch no GTK state and land back through `g_idle_add`, tagged with a
//! generation so a reply for a closed chooser or an older selection is
//! dropped.
const MachineChooser = @This();

const std = @import("std");
const Allocator = std.mem.Allocator;
const wk = @import("webkit.zig");

const rules = @import("machine_chooser_rules.zig");
const chooser_sessions = rules.chooser_sessions;
const chooser_session_sort = rules.chooser_session_sort;
const chooser_help = rules.chooser_help;
const chooser_cpu = rules.chooser_cpu;
const chooser_refresh = @import("../win32/chooser_refresh.zig");
const machine_pool = @import("../win32/machine_pool.zig");
const machine_cache = @import("../win32/machine_cache.zig");
const live = @import("../win32/settings_live.zig");
const relay_directory = @import("../../remote/relay_directory.zig");
const relay_signin = @import("../../remote/relay_signin.zig");
const relay_account = @import("../../remote/relay_account.zig");
const relay_revoke_pending = @import("../../remote/relay_revoke_pending.zig");
const relay_dial = @import("../../remote/relay_dial.zig");
const connection = @import("../../remote/connection.zig");
const ipc_remote_window = @import("ipc_remote_window.zig");
const RemoteLink = @import("RemoteLink.zig");
const MachinePool = @import("MachinePool.zig");
const RosterPush = @import("RosterPush.zig");
const SessionCpu = @import("SessionCpu.zig");
const HostSettingsDialog = @import("HostSettingsDialog.zig");
const IpcHandlers = @import("IpcHandlers.zig");
const Application = @import("class/application.zig").Application;
const Window = @import("class/window.zig").Window;
const Surface = @import("class/surface.zig").Surface;
const RelayWindows = @import("RelayWindows.zig");
const homedir = @import("../../os/homedir.zig");

const log = std.log.scoped(.gtk_chooser);

const c_alloc = std.heap.c_allocator;

/// The most machines the list shows (win32's and Settings' cap).
const max_machines = 64;
/// How long a roster or End RPC may take before the region says so.
const rpc_timeout_ns: u64 = 5 * std.time.ns_per_s;

pub const title = "New Remote Window";

app: *Application,
parent: *Window,
dialog: *wk.GtkWidget,
account_label: *wk.GtkWidget,
/// Sign in with Google... / Sign Out (T3575).
account_btn: *wk.GtkWidget,
/// "No keyring is running, so ..." under a stored account kept in the file.
account_store: *wk.GtkWidget,
/// The last account operation's sentence (a failed sign-in, a sign-out).
account_msg: *wk.GtkWidget,
machine_list: *wk.GtkWidget,
/// "Filter machines..." (T3815): narrows `machine_list` by name or hostname.
filter: *wk.GtkWidget,
/// "No machines", in the column while the filter matches nothing.
no_machines: *wk.GtkWidget,
detail_title: *wk.GtkWidget,
detail_subtitle: *wk.GtkWidget,
new_window_btn: *wk.GtkWidget,
host_btn: *wk.GtkWidget,
state_label: *wk.GtkWidget,
session_list: *wk.GtkWidget,
/// The Name / CPU column headers over the session list (T3812), in
/// `rules.header_keys` order; the row is hidden while no roster is shown.
header_row: *wk.GtkWidget,
header_btns: [rules.header_keys.len]*wk.GtkWidget,

/// This chooser's identity in every job it starts.
id: u64,

// ---- machines -----------------------------------------------------------

/// Owns `email` and every machine's strings; reset by each rebuild.
arena: std.heap.ArenaAllocator,
machines: std.ArrayListUnmanaged(rules.Machine) = .empty,
/// The machines the filter keeps, as indices into `machines`, in list-row
/// order: row r of `machine_list` is `machines[visible[r]]`.
visible_buf: [max_machines + 1]usize = undefined,
visible: []usize = &.{},
email: ?[]const u8 = null,
account: live.Account = .signed_out,
/// This build carries a Google OAuth client id (Sign In can work).
configured: bool = true,
/// The account store's path, and whether the stored account is in the
/// 0600 file rather than a keyring (T3575's Linux-only line).
store_path: ?[]const u8 = null,
stored_in_file: bool = false,
store_note_buf: [std.fs.max_path_bytes + 128]u8 = undefined,
/// The button signs out (an account is stored) rather than in.
account_signs_out: bool = false,
/// The signed-out row's "still removing it" sentence while a forced
/// sign-out's revocation is owed (T3676; win32 `syncPendingRevocation`).
pending_buf: [256]u8 = undefined,
pending_len: usize = 0,
/// The selected machine's id, kept across a rebuild (`rules.reselect`).
sel_buf: [128]u8 = undefined,
sel_len: usize = 0,
has_selection: bool = false,
/// The list is being rebuilt: ignore the row-selected it emits.
rebuilding: bool = false,
dir_inflight: bool = false,
dir_gen: u64 = 0,
misses: chooser_refresh.Misses = .{},
poll_source: c_uint = 0,

// ---- the roster -----------------------------------------------------------

/// Owns the roster's entries and labels; reset on each adopt.
roster_arena: std.heap.ArenaAllocator,
entries: []rules.Entry = &.{},
labels: [][]const u8 = &.{},
shown_buf: [rules.max_rows]usize = undefined,
shown: []usize = &.{},
roster_state: chooser_sessions.State = .loading,
roster_inflight: bool = false,
roster_gen: u64 = 0,
/// The machine the shown roster belongs to.
roster_for_buf: [128]u8 = undefined,
roster_for_len: usize = 0,
order: chooser_session_sort.Order = chooser_session_sort.initial,
session_rows: std.ArrayListUnmanaged(SessionRow) = .empty,
/// The keyboard session cursor (T3815), anchored to a session ID rather than
/// a row index so a re-sort never re-points it (`rules.cursorIndex`). Only
/// meaningful while it resolves in `shown`; Left or a step above the first
/// row drops it.
cursor_buf: [128]u8 = undefined,
cursor_len: usize = 0,
has_cursor: bool = false,

// ---- the warm connection and the pushed roster (T3811) ---------------------

/// This chooser's borrow on the SELECTED relay machine's warm connection:
/// moved with the selection, released on close (after `push.stop`).
lease: ?*MachinePool.Lease = null,
/// The relay base the lease's endpoint names (the device is the roster's
/// machine id), so a fetch can `borrow` the same endpoint back.
lease_base_buf: [512]u8 = undefined,
lease_base_len: usize = 0,
/// The pushed roster on whichever connection the selection rides.
push: RosterPush = .{},
/// T859: a fetch already condemned the pooled connection it failed over;
/// re-armed by the next roster that lands.
redialed: bool = false,
/// The pushed per-session CPU stream on the same connection (T3812).
cpu: SessionCpu = .{},
/// Whether the drawn rows reserve the meter column - what a frame or the
/// staleness check compares against to know the layout must move.
cpu_column: bool = false,

/// What the chooser last did, for the seam (`new-window`, `resume <id>`,
/// `show <id>`, `end <id>`, a failure sentence).
last_buf: [256]u8 = undefined,
last_len: usize = 0,

const SessionRow = struct {
    row: *wk.GtkWidget,
    action: *wk.GtkWidget,
    end: *wk.GtkWidget,
    entry: usize,
    /// The meter's bar and number (T3812), null while no column is reserved.
    bar: ?*wk.GtkWidget = null,
    value: ?*wk.GtkWidget = null,
    meter: ?*wk.GtkWidget = null,
};

var open_chooser: ?*MachineChooser = null;
var next_gen: u64 = 1;
/// What the last chooser did, kept after it closed (Resume closes it).
var last_global_buf: [256]u8 = undefined;
var last_global_len: usize = 0;

fn mint() u64 {
    const g = next_gen;
    next_gen += 1;
    return g;
}

/// The open chooser, for the seam and the jobs.
pub fn current() ?*MachineChooser {
    return open_chooser;
}

pub fn lastAction() []const u8 {
    return last_global_buf[0..last_global_len];
}

// ---------------------------------------------------------------------
// Opening and closing
// ---------------------------------------------------------------------

/// Open the chooser over `parent` (Ctrl+Shift+N, the menu, Settings). One at
/// a time: a second open re-presents the first.
pub fn open(app: *Application, parent: *Window) void {
    if (open_chooser) |c| {
        wk.adw_dialog_present(c.dialog, @ptrCast(c.parent));
        return;
    }
    const self = c_alloc.create(MachineChooser) catch return;
    self.* = build(app, parent);
    open_chooser = self;
    _ = wk.g_signal_connect_data(self.dialog, "closed", @ptrCast(&onClosed), self, null, 0);
    self.reload();
    self.poll_source = wk.g_timeout_add(chooser_refresh.poll_ms, &onPoll, self);
    wk.adw_dialog_present(self.dialog, @ptrCast(parent));
    // Focus opens in the filter (Mac `isFilterFocused`, win32 SetFocus).
    _ = wk.gtk_widget_grab_focus(self.filter);
    log.info("machine chooser: opened with {d} machine(s)", .{self.machines.items.len});
}

/// Close the chooser (the seam, Resume, New Window).
pub fn close(self: *MachineChooser) void {
    wk.adw_dialog_force_close(self.dialog);
}

fn onClosed(_: *wk.GtkWidget, self: *MachineChooser) callconv(.c) void {
    if (self.poll_source != 0) _ = wk.g_source_remove(self.poll_source);
    self.poll_source = 0;
    if (HostSettingsDialog.current()) |d| d.close();
    // The subscription FIRST, then the lease: the last lease frees the
    // connection the handler is registered on (T3811).
    self.push.stop();
    self.cpu.stop();
    self.releaseLease();
    if (open_chooser == self) open_chooser = null;
    self.machines.deinit(c_alloc);
    self.session_rows.deinit(c_alloc);
    self.arena.deinit();
    self.roster_arena.deinit();
    log.info("machine chooser: closed", .{});
    c_alloc.destroy(self);
}

fn setText(l: *wk.GtkWidget, text: []const u8) void {
    var zb: [1024]u8 = undefined;
    const z = std.fmt.bufPrintZ(&zb, "{s}", .{text}) catch return;
    wk.gtk_label_set_text(l, z.ptr);
}

fn setTip(w: *wk.GtkWidget, text: []const u8) void {
    var zb: [chooser_help.max_len + 1]u8 = undefined;
    const z = std.fmt.bufPrintZ(&zb, "{s}", .{text}) catch return;
    wk.gtk_widget_set_tooltip_text(w, z.ptr);
}

fn mkLabel(text: [*:0]const u8, xalign: f32) *wk.GtkWidget {
    const l = wk.gtk_label_new(text);
    wk.gtk_label_set_xalign(l, xalign);
    wk.gtk_label_set_ellipsize(l, wk.ellipsize_end);
    return l;
}

fn build(app: *Application, parent: *Window) MachineChooser {
    const dialog = wk.adw_dialog_new();
    wk.adw_dialog_set_title(dialog, title);
    // Mac's 840x540.
    wk.adw_dialog_set_content_width(dialog, 840);
    wk.adw_dialog_set_content_height(dialog, 540);

    const toolbar = wk.adw_toolbar_view_new();
    wk.adw_toolbar_view_add_top_bar(toolbar, wk.adw_header_bar_new());

    const outer = wk.gtk_box_new(wk.orientation_vertical, 0);
    // The account row (Mac `accountRow`): the email (and, on Linux, where
    // the sign-in is kept) on the left, Sign In / Sign Out on the right.
    const account_row = wk.gtk_box_new(wk.orientation_horizontal, 12);
    wk.gtk_widget_set_margin_start(account_row, 16);
    wk.gtk_widget_set_margin_end(account_row, 16);
    wk.gtk_widget_set_margin_top(account_row, 8);
    wk.gtk_widget_set_margin_bottom(account_row, 8);
    const account_text = wk.gtk_box_new(wk.orientation_vertical, 2);
    wk.gtk_widget_set_hexpand(account_text, 1);
    wk.gtk_widget_set_valign(account_text, 3); // GTK_ALIGN_CENTER
    const account_label = mkLabel("", 0);
    const account_store = mkLabel("", 0);
    wk.gtk_widget_add_css_class(account_store, "dim-label");
    wk.gtk_widget_add_css_class(account_store, "caption");
    wk.gtk_label_set_wrap(account_store, 1);
    wk.gtk_label_set_ellipsize(account_store, 0); // wrap, never cut the path
    const account_msg = mkLabel("", 0);
    wk.gtk_widget_add_css_class(account_msg, "dim-label");
    wk.gtk_widget_add_css_class(account_msg, "caption");
    wk.gtk_label_set_wrap(account_msg, 1);
    wk.gtk_label_set_ellipsize(account_msg, 0);
    wk.gtk_box_append(account_text, account_label);
    wk.gtk_box_append(account_text, account_store);
    wk.gtk_box_append(account_text, account_msg);
    wk.gtk_box_append(account_row, account_text);
    const account_btn = wk.gtk_button_new_with_label("Sign in with Google\u{2026}");
    wk.gtk_widget_set_valign(account_btn, 3);
    wk.gtk_box_append(account_row, account_btn);
    wk.gtk_box_append(outer, account_row);
    wk.gtk_box_append(outer, wk.gtk_separator_new(wk.orientation_horizontal));

    const paned = wk.gtk_paned_new(wk.orientation_horizontal);
    wk.gtk_widget_set_vexpand(paned, 1);
    wk.gtk_paned_set_shrink_start_child(paned, 0);
    wk.gtk_paned_set_shrink_end_child(paned, 0);
    wk.gtk_paned_set_position(paned, 260);

    // The machine column: the filter over the list (Mac `machineListColumn`).
    const column = wk.gtk_box_new(wk.orientation_vertical, 0);
    const filter = wk.gtk_search_entry_new();
    wk.gtk_search_entry_set_placeholder_text(filter, rules.filter_placeholder);
    wk.gtk_search_entry_set_search_delay(filter, 0);
    wk.gtk_widget_set_margin_start(filter, 12);
    wk.gtk_widget_set_margin_end(filter, 12);
    wk.gtk_widget_set_margin_top(filter, 12);
    wk.gtk_widget_set_margin_bottom(filter, 8);
    wk.gtk_box_append(column, filter);
    const machine_list = wk.gtk_list_box_new();
    wk.gtk_widget_add_css_class(machine_list, "navigation-sidebar");
    const msw = wk.gtk_scrolled_window_new();
    wk.gtk_widget_set_vexpand(msw, 1);
    wk.gtk_scrolled_window_set_policy(msw, wk.policy_never, wk.policy_automatic);
    wk.gtk_scrolled_window_set_child(msw, machine_list);
    wk.gtk_box_append(column, msw);
    const no_machines = mkLabel(rules.no_machines, 0.5);
    wk.gtk_widget_add_css_class(no_machines, "dim-label");
    wk.gtk_widget_set_vexpand(no_machines, 1);
    wk.gtk_widget_set_valign(no_machines, 3);
    wk.gtk_widget_set_visible(no_machines, 0);
    wk.gtk_box_append(column, no_machines);
    wk.gtk_paned_set_start_child(paned, column);

    // The detail pane.
    const detail = wk.gtk_box_new(wk.orientation_vertical, 8);
    wk.gtk_widget_set_margin_start(detail, 16);
    wk.gtk_widget_set_margin_end(detail, 16);
    wk.gtk_widget_set_margin_top(detail, 12);
    wk.gtk_widget_set_margin_bottom(detail, 12);
    const head = wk.gtk_box_new(wk.orientation_horizontal, 8);
    const titles = wk.gtk_box_new(wk.orientation_vertical, 2);
    wk.gtk_widget_set_hexpand(titles, 1);
    const detail_title = mkLabel("", 0);
    wk.gtk_widget_add_css_class(detail_title, "title-2");
    const detail_subtitle = mkLabel("", 0);
    wk.gtk_widget_add_css_class(detail_subtitle, "dim-label");
    wk.gtk_box_append(titles, detail_title);
    wk.gtk_box_append(titles, detail_subtitle);
    wk.gtk_box_append(head, titles);
    const host_btn = wk.gtk_button_new_with_label("Host Settings\u{2026}");
    wk.gtk_widget_set_valign(host_btn, 3);
    wk.gtk_box_append(head, host_btn);
    const new_window_btn = wk.gtk_button_new_with_label("New Window");
    wk.gtk_widget_add_css_class(new_window_btn, "suggested-action");
    wk.gtk_widget_set_valign(new_window_btn, 3);
    wk.gtk_box_append(head, new_window_btn);
    wk.gtk_box_append(detail, head);

    const state_label = mkLabel("", 0.5);
    wk.gtk_widget_add_css_class(state_label, "dim-label");
    wk.gtk_widget_set_margin_top(state_label, 24);
    wk.gtk_box_append(detail, state_label);
    // The column headers (T3812): CPU over the meter column, Name over the
    // titles. Flat buttons, so each is a real, focusable, clickable control.
    const header_row = wk.gtk_box_new(wk.orientation_horizontal, 0);
    wk.gtk_widget_set_margin_start(header_row, 6);
    var header_btns: [rules.header_keys.len]*wk.GtkWidget = undefined;
    for (rules.header_keys, 0..) |k, i| {
        const b = wk.gtk_button_new();
        wk.gtk_widget_add_css_class(b, "flat");
        wk.gtk_widget_add_css_class(b, "caption-heading");
        wk.g_object_set_data(@ptrCast(b), "ghoztty-sort-key", @ptrFromInt(@as(usize, @intFromEnum(k)) + 1));
        if (k == .cpu) {
            wk.gtk_widget_set_size_request(b, rules.meterWidth() + 12, -1);
        } else {
            wk.gtk_widget_set_hexpand(b, 1);
            wk.gtk_widget_set_halign(b, 1); // GTK_ALIGN_START
        }
        wk.gtk_box_append(header_row, b);
        header_btns[i] = b;
    }
    wk.gtk_widget_set_visible(header_row, 0);
    wk.gtk_box_append(detail, header_row);
    const session_list = wk.gtk_list_box_new();
    wk.gtk_widget_add_css_class(session_list, "boxed-list");
    wk.gtk_list_box_set_selection_mode(session_list, 0); // GTK_SELECTION_NONE
    const ssw = wk.gtk_scrolled_window_new();
    wk.gtk_widget_set_vexpand(ssw, 1);
    wk.gtk_scrolled_window_set_policy(ssw, wk.policy_never, wk.policy_automatic);
    wk.gtk_scrolled_window_set_child(ssw, session_list);
    wk.gtk_box_append(detail, ssw);
    wk.gtk_paned_set_end_child(paned, detail);

    wk.gtk_box_append(outer, paned);
    wk.adw_toolbar_view_set_content(toolbar, outer);
    wk.adw_dialog_set_child(dialog, toolbar);

    return .{
        .app = app,
        .parent = parent,
        .dialog = dialog,
        .account_label = account_label,
        .account_btn = account_btn,
        .account_store = account_store,
        .account_msg = account_msg,
        .machine_list = machine_list,
        .filter = filter,
        .no_machines = no_machines,
        .detail_title = detail_title,
        .detail_subtitle = detail_subtitle,
        .new_window_btn = new_window_btn,
        .host_btn = host_btn,
        .state_label = state_label,
        .session_list = session_list,
        .header_row = header_row,
        .header_btns = header_btns,
        // How you like to read the list is a property of you, not of the
        // chooser that happened to be open (win32 T602, Mac UserDefaults).
        .order = chooser_session_sort.load(c_alloc),
        .id = mint(),
        .arena = .init(c_alloc),
        .roster_arena = .init(c_alloc),
    };
}

fn connectOnce(self: *MachineChooser) void {
    _ = wk.g_signal_connect_data(self.machine_list, "row-selected", @ptrCast(&onMachineSelected), self, null, 0);
    _ = wk.g_signal_connect_data(self.new_window_btn, "clicked", @ptrCast(&onNewWindow), self, null, 0);
    _ = wk.g_signal_connect_data(self.host_btn, "clicked", @ptrCast(&onHostSettings), self, null, 0);
    _ = wk.g_signal_connect_data(self.account_btn, "clicked", @ptrCast(&onAccountButton), self, null, 0);
    for (self.header_btns) |b| _ = wk.g_signal_connect_data(b, "clicked", @ptrCast(&onHeader), self, null, 0);
    _ = wk.g_signal_connect_data(self.filter, "search-changed", @ptrCast(&onFilterChanged), self, null, 0);
    // The dialog's own key routing, ahead of the focused widget (capture),
    // so Up/Down/Right/Return/Escape work while the filter has the caret.
    const keys = wk.gtk_event_controller_key_new();
    wk.gtk_event_controller_set_propagation_phase(keys, 1); // GTK_PHASE_CAPTURE
    _ = wk.g_signal_connect_data(@ptrCast(keys), "key-pressed", @ptrCast(&onKeyPressed), self, null, 0);
    wk.gtk_widget_add_controller(self.dialog, keys);
    installMeterCss();
}

fn noteLast(self: *MachineChooser, comptime fmt: []const u8, args: anytype) void {
    const s = std.fmt.bufPrint(&self.last_buf, fmt, args) catch self.last_buf[0..0];
    self.last_len = s.len;
    @memcpy(last_global_buf[0..s.len], s);
    last_global_len = s.len;
    log.info("machine chooser: {s}", .{s});
}

pub fn last(self: *const MachineChooser) []const u8 {
    return self.last_buf[0..self.last_len];
}

// ---------------------------------------------------------------------
// The machine list
// ---------------------------------------------------------------------

/// Seed from local state (account, remembered directory), then ask the
/// relay on a worker. Called once at open.
fn reload(self: *MachineChooser) void {
    self.connectOnce();
    const a = self.arena.allocator();
    self.readAccount();
    const signed_in = self.account == .signed_in;

    var devices: std.ArrayList(DeviceRow) = .empty;
    if (signed_in) if (machine_cache.load(c_alloc, self.email orelse "")) |cached| {
        defer cached.deinit();
        for (cached.value.devices) |e| {
            devices.append(a, .{
                .id = a.dupe(u8, e.id) catch continue,
                .name = a.dupe(u8, e.name) catch continue,
                .hostname = if (e.hostname) |h| a.dupe(u8, h) catch null else null,
                .presence = .checking,
            }) catch break;
        }
    };
    self.setMachines(devices.items);
    if (signed_in) self.startDirectory();
}

fn signedIn(a: Allocator) bool {
    const path = relay_account.accountPath(a) catch return envToken();
    if (relay_account.isSignedIn(a, path)) return true;
    return envToken();
}

fn envToken() bool {
    const tok = std.posix.getenv("GHOSTTY_RELAY_TOKEN") orelse return false;
    return tok.len > 0;
}

/// Re-read the account from the store (open, and after a sign-in or out).
fn readAccount(self: *MachineChooser) void {
    const a = self.arena.allocator();
    self.email = relay_signin.signedInEmail(a);
    self.configured = relay_signin.isConfigured(a);
    self.account = if (signedIn(a))
        .signed_in
    else if (self.configured) .signed_out else .unconfigured;
    self.store_path = relay_account.accountPath(a) catch null;
    self.stored_in_file = false;
    if (self.email != null) if (self.store_path) |p| {
        self.stored_in_file = relay_account.location(a, p) == .file;
    };
    _ = self.syncPendingRevocation();
    self.drawAccount();
}

/// Re-read the pending-revocation record into the row's sentence (T3676,
/// win32 `MachineChooser.syncPendingRevocation`). Returns whether it
/// changed, so a poll tick that finds nothing new redraws nothing. A record
/// `usable` would discard is a revocation nobody is still performing, so it
/// says nothing. A small local read: GTK-thread safe.
fn syncPendingRevocation(self: *MachineChooser) bool {
    var next_buf: [256]u8 = undefined;
    var next: []const u8 = "";
    if (relay_revoke_pending.load(c_alloc)) |loaded_| {
        var loaded = loaded_;
        defer loaded.deinit();
        const rec = loaded.value();
        if (relay_revoke_pending.usable(rec))
            next = rules.relay_account_text.pendingRevocationText(&next_buf, rec.account_email);
    }
    if (std.mem.eql(u8, next, self.pending_buf[0..self.pending_len])) return false;
    @memcpy(self.pending_buf[0..next.len], next);
    self.pending_len = next.len;
    return true;
}

fn drawAccount(self: *MachineChooser) void {
    var tb: [200]u8 = undefined;
    const v = rules.accountView(&tb, .{
        .email = self.email,
        .env_token = envToken(),
        .configured = self.configured,
        .busy = account_busy,
        .pending = self.pending_buf[0..self.pending_len],
    });
    setText(self.account_label, v.status);
    wk.gtk_widget_set_visible(self.account_label, @intFromBool(v.status.len > 0));
    if (self.email) |e| {
        var hb: [chooser_help.max_len]u8 = undefined;
        setTip(self.account_label, chooser_help.signedIn(&hb, e));
    } else wk.gtk_widget_set_tooltip_text(self.account_label, null);

    if (v.button) |b| {
        var zb: [64]u8 = undefined;
        const z = std.fmt.bufPrintZ(&zb, "{s}", .{b}) catch "";
        wk.gtk_button_set_label(self.account_btn, z.ptr);
    }
    wk.gtk_widget_set_visible(self.account_btn, @intFromBool(v.button != null));
    wk.gtk_widget_set_sensitive(self.account_btn, @intFromBool(v.sensitive));
    self.account_signs_out = v.signs_out;
    // An unconfigured build has no button; the remedy goes where a person
    // looks for one (win32's footer hint).
    if (!self.configured and self.email == null)
        setTip(self.account_label, rules.relay_account_text.unconfigured_hint);

    const note: []const u8 = if (self.stored_in_file and account_busy == .none) blk: {
        var home_buf: [std.fs.max_path_bytes]u8 = undefined;
        const home = homedir.home(&home_buf) catch null;
        break :blk rules.storeNote(&self.store_note_buf, self.store_path orelse "", home);
    } else "";
    setText(self.account_store, note);
    wk.gtk_widget_set_visible(self.account_store, @intFromBool(note.len > 0));
    const msg = account_msg_buf[0..account_msg_len];
    setText(self.account_msg, msg);
    wk.gtk_widget_set_visible(self.account_msg, @intFromBool(msg.len > 0));
}

// ---------------------------------------------------------------------
// Sign in / sign out (a worker; win32 `RelayAccountRow`)
// ---------------------------------------------------------------------

/// The operation in flight, app-wide: the chooser can close and reopen
/// while a browser sign-in is still waiting, and the reopened one must show
/// it rather than offer a second flow. GTK thread only.
var account_busy: rules.Busy = .none;
/// The last operation's sentence, kept for the next chooser too.
var account_msg_buf: [256]u8 = undefined;
var account_msg_len: usize = 0;

fn setAccountMsg(s: []const u8) void {
    const n = @min(s.len, account_msg_buf.len);
    @memcpy(account_msg_buf[0..n], s[0..n]);
    account_msg_len = n;
}

const AccountJob = struct {
    kind: rules.Busy,
    /// `.force` is the "Sign Out Anyway" the confirmation offers (T3676).
    mode: relay_signin.SignOutMode = .revoke,
    ok: bool = false,
    machine: relay_signin.MachineOutcome = .nothing_to_revoke,
    message_buf: [256]u8 = undefined,
    message_len: usize = 0,
};

fn onAccountButton(_: *wk.GtkWidget, self: *MachineChooser) callconv(.c) void {
    if (account_busy != .none) return;
    const kind: rules.Busy = if (self.account_signs_out) .sign_out else .sign_in;
    if (kind == .sign_in and !self.configured) return;
    if (!startAccount(kind, .revoke)) return;
    self.noteLast("{s}", .{if (kind == .sign_in) "sign-in started" else "sign-out started"});
    self.drawAccount();
}

/// Start an account operation on a worker. GTK thread only; false when one
/// is already running or the worker did not start.
fn startAccount(kind: rules.Busy, mode: relay_signin.SignOutMode) bool {
    if (account_busy != .none) return false;
    const job = c_alloc.create(AccountJob) catch return false;
    job.* = .{ .kind = kind, .mode = mode };
    const t = std.Thread.spawn(.{}, runAccount, .{job}) catch |err| {
        log.warn("machine chooser: account worker did not start err={}", .{err});
        c_alloc.destroy(job);
        return false;
    };
    t.detach();
    account_busy = kind;
    setAccountMsg("");
    return true;
}

// ---- "Sign Out Anyway" (T3676; win32 `MachineChooser.offerForcedSignOut`) ----

/// The open confirmation, for the seam. GTK thread only.
var forced_confirm: ?*wk.GtkWidget = null;
/// What the last confirmation was answered with (`anyway` / `stay`), for
/// the seam; "" while none has been.
var forced_answer_buf: [16]u8 = undefined;
var forced_answer_len: usize = 0;

pub fn forcedConfirm() ?*wk.GtkWidget {
    return forced_confirm;
}

pub fn forcedAnswer() []const u8 {
    return forced_answer_buf[0..forced_answer_len];
}

/// A sign-out that could not revoke this machine left the user SIGNED IN:
/// say so and offer the way past it, rather than land them back on a row
/// that still shows their email with no explanation. Asked after the row
/// has been redrawn to its still-signed-in state, so the user sees the true
/// state behind the dialog. Enter keeps them signed in - the machine stays
/// reachable either way, so the default must not be the one that says so.
fn offerForcedSignOut(parent: *wk.GtkWidget) void {
    if (forced_confirm != null) return;
    const d = wk.adw_alert_dialog_new(
        rules.relay_account_text.not_revoked_title,
        rules.relay_account_text.not_revoked_body,
    );
    wk.adw_alert_dialog_add_response(d, "stay", "Stay Signed In");
    wk.adw_alert_dialog_add_response(d, "anyway", "Sign Out Anyway");
    wk.adw_alert_dialog_set_response_appearance(d, "anyway", wk.adw_response_destructive);
    wk.adw_alert_dialog_set_default_response(d, "stay");
    wk.adw_alert_dialog_set_close_response(d, "stay");
    _ = wk.g_signal_connect_data(d, "response", @ptrCast(&onForcedResponse), null, null, 0);
    _ = wk.g_signal_connect_data(d, "closed", @ptrCast(&onForcedClosed), null, null, 0);
    forced_confirm = d;
    forced_answer_len = 0;
    log.info("machine chooser: offering Sign Out Anyway", .{});
    wk.adw_dialog_present(d, parent);
}

/// Answer the confirmation as its button would (the seam), then close it.
pub fn answerForced(response: [:0]const u8) bool {
    const d = forced_confirm orelse return false;
    wk.g_signal_emit_by_name(@ptrCast(d), "response", response.ptr);
    wk.adw_dialog_force_close(d);
    return true;
}

fn onForcedResponse(_: *wk.GtkWidget, response: [*:0]const u8, _: ?*anyopaque) callconv(.c) void {
    const r = std.mem.span(response);
    const n = @min(r.len, forced_answer_buf.len);
    @memcpy(forced_answer_buf[0..n], r[0..n]);
    forced_answer_len = n;
    log.info("machine chooser: Sign Out Anyway answered {s}", .{r});
    if (!std.mem.eql(u8, r, "anyway")) return;
    if (!startAccount(.sign_out, .force)) return;
    if (open_chooser) |c| {
        c.noteLast("forced sign-out started", .{});
        c.drawAccount();
    }
}

fn onForcedClosed(_: *wk.GtkWidget, _: ?*anyopaque) callconv(.c) void {
    forced_confirm = null;
}

/// Worker thread: the blocking flow. Touches no GTK state.
fn runAccount(job: *AccountJob) void {
    defer _ = wk.g_idle_add(&onAccountDone, job);
    var arena_state = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var msg: []const u8 = "";
    switch (job.kind) {
        .sign_in => if (relay_signin.signIn(a, .{})) |_| {
            job.ok = true;
        } else |err| {
            log.warn("machine chooser: sign-in failed err={}", .{err});
            msg = relay_signin.errorMessage(err);
        },
        .sign_out => {
            const out = relay_signin.signOut(a, job.mode);
            job.ok = out.signedOut();
            job.machine = out.machine;
            msg = rules.relay_account_text.signOutMessage(out);
        },
        .none => {},
    }
    const n = @min(msg.len, job.message_buf.len);
    @memcpy(job.message_buf[0..n], msg[0..n]);
    job.message_len = n;
}

/// GTK thread: the store already changed; tell the open chooser (if any)
/// and bring the account's windows back after a sign-in.
fn onAccountDone(ud: ?*anyopaque) callconv(.c) c_int {
    const job: *AccountJob = @ptrCast(@alignCast(ud orelse return 0));
    defer c_alloc.destroy(job);
    account_busy = .none;
    setAccountMsg(job.message_buf[0..job.message_len]);
    // An open chooser logs it through `noteLast`.
    if (open_chooser == null)
        log.info("machine chooser: {s} {s}", .{ @tagName(job.kind), if (job.ok) "ok" else "failed" });
    if (open_chooser) |self| {
        self.noteLast("{s} {s}", .{ @tagName(job.kind), if (job.ok) "ok" else "failed" });
        self.readAccount();
        if (job.ok) switch (job.kind) {
            .sign_in => {
                self.misses = .{};
                self.startDirectory();
            },
            .sign_out => if (self.account != .signed_in) self.setMachines(&.{}),
            .none => {},
        };
        // T3676: a sign-out that could not revoke this machine kept the user
        // signed in; the row now says so, and this offers the way past it.
        if (job.kind == .sign_out and job.machine == .not_revoked)
            offerForcedSignOut(@ptrCast(self.parent));
    }
    // T3817 (win32 T713): a sign-out that signed out closes the account's
    // relay windows, their far sessions detached and their record kept, so
    // the next sign-in's replay below brings them back.
    if (job.ok and job.kind == .sign_out)
        _ = RelayWindows.suspendForSignOut(Application.default());
    // The record keeps every relay window a signed-out launch could not
    // bring back; the sign-in is when they can (win32 T3389's replay).
    if (job.ok and job.kind == .sign_in) {
        if (RelayWindows.start(Application.default()))
            log.info("machine chooser: sign-in is replaying the relay window record", .{});
    }
    return 0;
}

pub fn accountButton(self: *const MachineChooser) *wk.GtkWidget {
    return self.account_btn;
}

pub fn accountStoreLabel(self: *const MachineChooser) *wk.GtkWidget {
    return self.account_store;
}

pub fn accountMsgLabel(self: *const MachineChooser) *wk.GtkWidget {
    return self.account_msg;
}

pub fn accountBusy() rules.Busy {
    return account_busy;
}

const DeviceRow = struct {
    id: []const u8,
    name: []const u8,
    hostname: ?[]const u8 = null,
    presence: rules.chooser_rows.Presence,
};

/// Replace the list: Local first, then `devices` (borrowed from `arena`,
/// which outlives this call). Keeps the selection by id.
fn setMachines(self: *MachineChooser, devices: []const DeviceRow) void {
    self.machines.clearRetainingCapacity();
    self.machines.append(c_alloc, .{ .kind = .local, .id = rules.local_id, .name = "Local", .presence = .online }) catch return;
    for (devices) |d| {
        if (self.machines.items.len >= max_machines) break;
        self.machines.append(c_alloc, .{
            .kind = .relay,
            .id = d.id,
            .name = d.name,
            .hostname = d.hostname,
            .presence = d.presence,
        }) catch break;
    }
    self.drawMachines();
}

fn selectedId(self: *const MachineChooser) ?[]const u8 {
    if (!self.has_selection) return null;
    return self.sel_buf[0..self.sel_len];
}

pub fn selectedMachine(self: *const MachineChooser) ?rules.Machine {
    const id = self.selectedId() orelse return null;
    for (self.machines.items) |m| if (std.mem.eql(u8, m.id, id)) return m;
    return null;
}

fn drawMachines(self: *MachineChooser) void {
    self.rebuilding = true;
    defer self.rebuilding = false;
    wk.gtk_list_box_remove_all(self.machine_list);
    self.visible = rules.filtered(&self.visible_buf, self.machines.items, self.filterText());
    const empty = self.visible.len == 0;
    wk.gtk_widget_set_visible(self.no_machines, @intFromBool(empty));
    wk.gtk_widget_set_visible(self.machine_list, @intFromBool(!empty));
    var ids: [max_machines + 1][]const u8 = undefined;
    for (self.visible, 0..) |mi, i| {
        const m = self.machines.items[mi];
        ids[i] = m.id;
        const rt = m.rowText();
        const row = wk.gtk_list_box_row_new();
        const box = wk.gtk_box_new(wk.orientation_horizontal, 8);
        wk.gtk_widget_set_margin_top(box, 6);
        wk.gtk_widget_set_margin_bottom(box, 6);
        const dot = wk.gtk_label_new("\u{25CF}");
        wk.gtk_widget_add_css_class(dot, switch (m.presence) {
            .online => "success",
            .offline => "dim-label",
            .checking => "warning",
        });
        if (m.kind == .relay) setTip(dot, chooser_help.machineStatus(m.presence)) else wk.gtk_widget_set_visible(dot, 0);
        wk.gtk_box_append(box, dot);
        const texts = wk.gtk_box_new(wk.orientation_vertical, 0);
        var zb: [256]u8 = undefined;
        const t = mkLabel((std.fmt.bufPrintZ(&zb, "{s}", .{rt.title}) catch "?").ptr, 0);
        var sb: [256]u8 = undefined;
        const s = mkLabel((std.fmt.bufPrintZ(&sb, "{s}", .{rt.subtitle}) catch "").ptr, 0);
        wk.gtk_widget_add_css_class(s, "dim-label");
        wk.gtk_widget_add_css_class(s, "caption");
        wk.gtk_box_append(texts, t);
        wk.gtk_box_append(texts, s);
        wk.gtk_box_append(box, texts);
        wk.gtk_list_box_row_set_child(row, box);
        wk.gtk_list_box_append(self.machine_list, row);
    }
    const pick = rules.reselect(ids[0..self.visible.len], self.selectedId()) orelse {
        // The filter matched nothing: nothing is selected, so nothing is
        // offered (win32's "No machines" state has no actions at all).
        self.clearSelection();
        return;
    };
    if (wk.gtk_list_box_get_row_at_index(self.machine_list, @intCast(pick))) |row|
        wk.gtk_list_box_select_row(self.machine_list, row);
    self.rebuilding = false;
    self.selectIndex(self.visible[pick]);
}

/// No machine is selected (the filter hid every row): an empty detail with
/// no actions, and the roster forgotten so a re-shown machine fetches anew.
fn clearSelection(self: *MachineChooser) void {
    self.has_selection = false;
    self.has_cursor = false;
    self.clearRoster();
    self.roster_state = .loading;
    self.roster_for_len = 0;
    setText(self.detail_title, "");
    setText(self.detail_subtitle, "");
    wk.gtk_widget_set_visible(self.new_window_btn, 0);
    wk.gtk_widget_set_visible(self.host_btn, 0);
    wk.gtk_list_box_remove_all(self.session_list);
    self.session_rows.clearRetainingCapacity();
    wk.gtk_widget_set_visible(self.state_label, 0);
    self.drawHeader(false);
}

/// The filter field's text (borrowed from GTK until the next edit).
fn filterText(self: *const MachineChooser) []const u8 {
    return std.mem.sliceTo(wk.gtk_editable_get_text(self.filter), 0);
}

fn onFilterChanged(_: *wk.GtkWidget, self: *MachineChooser) callconv(.c) void {
    self.drawMachines();
    log.info("machine chooser: filter shows {d} of {d} machine(s)", .{ self.visible.len, self.machines.items.len });
}

/// Set the filter (the seam): the same redraw typing gives, run now rather
/// than on GTK's search-changed timer.
pub fn setFilter(self: *MachineChooser, text: []const u8) void {
    var zb: [256]u8 = undefined;
    const z = std.fmt.bufPrintZ(&zb, "{s}", .{text}) catch return;
    wk.gtk_editable_set_text(self.filter, z.ptr);
    self.drawMachines();
}

/// The list row the selected machine is drawn at, if the filter shows it.
fn selectedRow(self: *const MachineChooser) ?usize {
    const id = self.selectedId() orelse return null;
    for (self.visible, 0..) |mi, r| if (std.mem.eql(u8, self.machines.items[mi].id, id)) return r;
    return null;
}

/// Select list row `r` (keyboard or seam): the row highlight and the detail.
fn selectRow(self: *MachineChooser, r: usize) void {
    if (r >= self.visible.len) return;
    if (wk.gtk_list_box_get_row_at_index(self.machine_list, @intCast(r))) |row| {
        self.rebuilding = true;
        wk.gtk_list_box_select_row(self.machine_list, row);
        self.rebuilding = false;
    }
    self.selectIndex(self.visible[r]);
}

fn onMachineSelected(_: *wk.GtkWidget, row: ?*wk.GtkWidget, self: *MachineChooser) callconv(.c) void {
    if (self.rebuilding) return;
    const r = row orelse return;
    const i: usize = @intCast(@max(wk.gtk_list_box_row_get_index(r), 0));
    if (i >= self.visible.len) return;
    self.selectIndex(self.visible[i]);
}

/// Select the machine at `i`: draw its detail, then fetch or refresh its
/// roster (`chooser_sessions.transitionFor`).
pub fn selectIndex(self: *MachineChooser, i: usize) void {
    if (i >= self.machines.items.len) return;
    const m = self.machines.items[i];
    const prev = self.roster_for_buf[0..self.roster_for_len];
    const same = self.roster_for_len > 0 and std.mem.eql(u8, prev, m.id);
    const n = @min(m.id.len, self.sel_buf.len);
    @memcpy(self.sel_buf[0..n], m.id[0..n]);
    self.sel_len = n;
    self.has_selection = true;
    if (!same) {
        // A different machine: drop what is shown (machine A's sessions
        // under machine B's name is worse than nothing) and fetch. The
        // session cursor belonged to that roster.
        self.has_cursor = false;
        self.clearRoster();
        self.roster_state = .loading;
        self.roster_inflight = false;
        @memcpy(self.roster_for_buf[0..n], m.id[0..n]);
        self.roster_for_len = n;
        self.redialed = false;
        self.drawDetail();
        // The lease BEFORE the fetch: a relay fetch borrows the connection
        // the lease dials (T3811).
        self.syncConnection(m);
        self.startRoster(null);
    } else {
        // The same machine again (every directory refresh redraws the list):
        // keep its lease - taking it if a sign-in has since made it possible -
        // and refetch only what a push is not already keeping current.
        self.drawDetail();
        self.syncConnection(m);
        if (!self.roster_inflight and !self.push.live()) self.startRoster(null);
    }
}

pub fn selectId(self: *MachineChooser, id: []const u8) bool {
    // Only a machine the filter shows can be selected, as by a person.
    for (self.visible, 0..) |mi, r| if (std.mem.eql(u8, self.machines.items[mi].id, id)) {
        self.selectRow(r);
        return true;
    };
    return false;
}

fn drawDetail(self: *MachineChooser) void {
    const m = self.selectedMachine() orelse return;
    setText(self.detail_title, m.detailTitle());
    var sb: [384]u8 = undefined;
    const count: ?usize = if (self.roster_state == .loaded) self.shown.len else null;
    setText(self.detail_subtitle, m.detailSubtitle(&sb, count));
    var hb: [chooser_help.max_len]u8 = undefined;
    setTip(self.new_window_btn, chooser_help.newWindow(&hb, m.detailTitle()));
    wk.gtk_widget_set_visible(self.new_window_btn, 1);
    // Host Settings... edits a relay machine's defaults (Mac's management
    // menu has none for Local).
    wk.gtk_widget_set_visible(self.host_btn, @intFromBool(m.kind == .relay));
    if (m.kind == .relay) setTip(self.host_btn, chooser_help.manage(&hb, m.name));
}

// ---------------------------------------------------------------------
// The directory fetch (a worker)
// ---------------------------------------------------------------------

const DirJob = struct {
    arena: std.heap.ArenaAllocator,
    owner: u64,
    gen: u64,
    account: []const u8,
    err: ?anyerror = null,
    unauthorized: bool = false,
    devices: []const relay_directory.Device = &.{},
};

fn startDirectory(self: *MachineChooser) void {
    if (self.dir_inflight) return;
    const job = c_alloc.create(DirJob) catch return;
    self.dir_gen = mint();
    job.* = .{ .arena = .init(c_alloc), .owner = self.id, .gen = self.dir_gen, .account = "" };
    job.account = job.arena.allocator().dupe(u8, self.email orelse "") catch "";
    const t = std.Thread.spawn(.{}, runDirectory, .{job}) catch {
        job.arena.deinit();
        c_alloc.destroy(job);
        return;
    };
    t.detach();
    self.dir_inflight = true;
}

fn runDirectory(job: *DirJob) void {
    defer _ = wk.g_idle_add(&onDirectory, job);
    const a = job.arena.allocator();
    const token = ipc_remote_window.resolveToken(a) orelse {
        job.err = error.NoToken;
        return;
    };
    const base = relay_directory.resolveBase(a) catch relay_directory.default_base;
    const parsed = relay_directory.listDevices(a, base, token) catch |err| {
        job.err = err;
        if (err == error.Unauthorized) {
            job.unauthorized = true;
            machine_cache.clear(a);
        }
        return;
    };
    job.devices = parsed.value.devices;
    var entries: std.ArrayList(machine_cache.Entry) = .empty;
    for (job.devices) |d| entries.append(a, .{ .id = d.id, .name = d.name, .hostname = d.hostname }) catch break;
    machine_cache.save(a, job.account, entries.items);
}

fn onDirectory(ud: ?*anyopaque) callconv(.c) c_int {
    const job: *DirJob = @ptrCast(@alignCast(ud orelse return 0));
    defer {
        job.arena.deinit();
        c_alloc.destroy(job);
    }
    const self = open_chooser orelse return 0;
    if (self.id != job.owner or self.dir_gen != job.gen) return 0;
    self.dir_inflight = false;
    if (job.unauthorized) {
        self.misses.succeeded();
        self.setMachines(&.{});
        log.info("machine chooser: the relay refused the credential; list cleared", .{});
        return 0;
    }
    if (job.err) |err| {
        // Keep the list that is true; say so only after a streak.
        if (self.misses.failed()) log.warn("machine chooser: directory fetch failed err={}", .{err});
        return 0;
    }
    self.misses.succeeded();
    const a = self.arena.allocator();
    var devices: std.ArrayList(DeviceRow) = .empty;
    for (job.devices) |d| {
        devices.append(a, .{
            .id = a.dupe(u8, d.id) catch continue,
            .name = a.dupe(u8, d.name) catch continue,
            .hostname = if (d.hostname) |h| a.dupe(u8, h) catch null else null,
            .presence = rules.chooser_rows.Presence.fromOnline(d.online),
        }) catch break;
    }
    self.setMachines(devices.items);
    log.info("machine chooser: directory has {d} machine(s)", .{devices.items.len});
    return 0;
}

fn onPoll(ud: ?*anyopaque) callconv(.c) c_int {
    const self: *MachineChooser = @ptrCast(@alignCast(ud orelse return 0));
    if (open_chooser != self) return 0;
    // The armed revocation completes in the background (T3676); the row's
    // "still removing it" goes the moment it does.
    if (self.syncPendingRevocation()) self.drawAccount();
    switch (chooser_refresh.tick(self.account == .signed_in, self.dir_inflight)) {
        .fetch => self.startDirectory(),
        .skip_signed_out, .skip_inflight => {},
    }
    // A pooled link whose socket dropped sits in `reconnecting` for good and
    // never notifies again; the sweep replaces it once it has stayed down
    // through the settle window, and the fresh one re-subscribes through
    // `onPoolChange` (T1636).
    MachinePool.shared.sweep();
    // Local has no pool feed: recovery can swap the shared connection with
    // the chooser open, and the subscription dies with the old socket.
    self.syncLocalPush();
    // A CPU stream can go quiet with its link nominally up (T813): the
    // column goes when its frames stop, not when the socket says so.
    self.syncCpuColumn();
    // A pushed roster is already current; only an agent too old to push
    // (or a machine with nothing warm to ride) is refetched on the beat.
    if (self.has_selection and !self.roster_inflight and !self.push.live()) self.startRoster(null);
    // Which rows OUR panes hold is local truth the agent cannot push: a
    // Disconnect's detach can land before its window is gone, and nothing
    // refetches a pushed roster to correct the Show it was adopted with.
    if (self.push.live()) self.refreshLocalHolds();
    return 1;
}

/// Re-adopt the shown roster when a row's "one of our panes holds it"
/// answer moved (Show <-> Resume). No RPC: the sessions are the ones on
/// screen, copied out first because adopting resets their arena.
fn refreshLocalHolds(self: *MachineChooser) void {
    if (self.roster_state != .loaded) return;
    const m = self.selectedMachine() orelse return;
    const device: ?[]const u8 = if (m.kind == .relay) m.id else null;
    var moved = false;
    for (self.entries) |e| {
        const held = IpcHandlers.paneHoldingSession(self.app, e.session.id, device) != null;
        if (held != e.open_locally) moved = true;
    }
    if (!moved) return;
    var arena: std.heap.ArenaAllocator = .init(c_alloc);
    defer arena.deinit();
    const a = arena.allocator();
    const copies = a.alloc(chooser_sessions.Session, self.entries.len) catch return;
    for (self.entries, 0..) |e, i| {
        var s = e.session;
        s.id = a.dupe(u8, s.id) catch return;
        s.activity = a.dupe(u8, s.activity) catch return;
        s.title = if (s.title) |t| a.dupe(u8, t) catch return else null;
        s.cwd = if (s.cwd) |c| a.dupe(u8, c) catch return else null;
        s.argv = if (s.argv) |v| a.dupe(u8, v) catch return else null;
        s.fg_cmd = if (s.fg_cmd) |f| a.dupe(u8, f) catch return else null;
        copies[i] = s;
    }
    log.info("machine chooser: roster for {s} re-read which sessions our panes hold", .{m.id});
    self.adoptRoster(copies);
}

// ---------------------------------------------------------------------
// The warm connection and the pushed roster (T3811)
// ---------------------------------------------------------------------

/// The selection moved to `m`: hold a lease on exactly its endpoint (a
/// relay machine), or none (Local rides `LocalAgent`), and point the pushed
/// roster at whatever connection that machine already has. A relay
/// machine's connection arrives later, through `onPoolChange`.
fn syncConnection(self: *MachineChooser, m: rules.Machine) void {
    switch (m.kind) {
        .local => {
            // Idempotent: a re-selection of Local keeps its subscription.
            if (self.lease != null) {
                self.push.stop();
                self.cpu.stop();
                self.releaseLease();
            }
            self.syncLocalPush();
        },
        .relay => {
            var arena: std.heap.ArenaAllocator = .init(c_alloc);
            defer arena.deinit();
            const a = arena.allocator();
            const base = relay_directory.resolveBase(a) catch relay_directory.default_base;
            var kbuf: [machine_pool.max_key]u8 = undefined;
            const want = machine_pool.key(&kbuf, .{ .relay = .{ .base = base, .device = m.id } });
            if (self.lease) |l| if (want) |k| if (std.mem.eql(u8, l.key(), k)) return;
            // Leaving a machine: the handlers come off while its socket is
            // still alive, then the lease that may free it. The CPU readings
            // go with it - machine A's numbers never sit on machine B's rows.
            self.push.stop();
            self.cpu.stop();
            self.releaseLease();
            if (want == null or base.len > self.lease_base_buf.len) return;
            // No credential: no lease and no dial - the fetch says signed out.
            const token = ipc_remote_window.resolveToken(a) orelse return;
            self.lease = MachinePool.shared.acquire(
                .{ .relay = .{ .base = base, .device = m.id } },
                token,
                self,
                onPoolChange,
            );
            if (self.lease != null) {
                @memcpy(self.lease_base_buf[0..base.len], base);
                self.lease_base_len = base.len;
            }
        },
    }
}

fn releaseLease(self: *MachineChooser) void {
    const l = self.lease orelse return;
    self.lease = null;
    self.lease_base_len = 0;
    MachinePool.shared.release(l);
}

/// The leased endpoint, while the lease is on the machine the roster shows.
fn leasedEndpoint(self: *const MachineChooser) ?MachinePool.Endpoint {
    if (self.lease == null) return null;
    return .{ .relay = .{
        .base = self.lease_base_buf[0..self.lease_base_len],
        .device = self.roster_for_buf[0..self.roster_for_len],
    } };
}

/// Local selected: keep the pushed roster on the shared local connection
/// (the same one `startRoster` reads), whatever recovery did to it.
fn syncLocalPush(self: *MachineChooser) void {
    const m = self.selectedMachine() orelse return;
    if (m.kind != .local) return;
    const conn: ?*connection.Connection = if (self.app.getConfig().get().@"session-persistence")
        self.app.rt().local_agent.sharedConnection()
    else
        null;
    _ = self.push.retarget(self.id, &onPushIdle, conn);
    if (self.cpu.retarget(self.id, &onCpuIdle, conn)) self.syncCpuColumn();
}

/// The pool's feed for the machine this chooser is browsing. `ctx` is the
/// chooser: its lease is released in `onClosed` before it is freed, and the
/// pool never calls a released lease.
fn onPoolChange(ctx: *anyopaque, conn: ?*connection.Connection, failure: MachinePool.Failure) void {
    const self: *MachineChooser = @ptrCast(@alignCast(ctx));
    if (conn) |c| {
        _ = self.push.retarget(self.id, &onPushIdle, c);
        if (self.cpu.retarget(self.id, &onCpuIdle, c)) self.syncCpuColumn();
        // A connection is not a roster, it is what one is fetched over.
        if (!self.roster_inflight) self.startRoster(null);
        return;
    }
    if (failure == .redialing) {
        // The handle is valid for this call only and freed right after:
        // the last moment to unsubscribe properly. The replacement (or a
        // real failure) follows from the dial.
        self.push.stop();
        self.cpu.stop();
        self.syncCpuColumn();
        return;
    }
    // The pool is about to free it: forget, never write to it.
    self.push.forget();
    self.cpu.forget();
    self.syncCpuColumn();
    // A roster already on screen beats an error card about its socket.
    if (self.roster_state == .loaded) return;
    const next: chooser_sessions.State = switch (failure) {
        .unauthorized => .unauthorized,
        .incompatible => .incompatible,
        .none, .offline, .redialing => .failed,
    };
    if (self.roster_state == next) return;
    self.roster_state = next;
    log.info("machine chooser: roster for {s} failed state={s} (the pool's verdict)", .{
        self.roster_for_buf[0..self.roster_for_len], @tagName(next),
    });
    self.drawRoster();
}

/// Main thread: a pushed roster landed for chooser `ud`. Adopted through
/// the same path a fetched one takes.
fn onPushIdle(ud: ?*anyopaque) callconv(.c) c_int {
    const self = open_chooser orelse return 0;
    if (self.id != @intFromPtr(ud)) return 0;
    var owned = self.push.take() orelse return 0;
    defer owned.deinit();
    var arena: std.heap.ArenaAllocator = .init(c_alloc);
    defer arena.deinit();
    const sessions = toSessions(arena.allocator(), owned.sessions) catch return 0;
    self.redialed = false;
    self.adoptRoster(sessions);
    log.info("machine chooser: roster for {s} adopted from a push ({d} session(s))", .{
        self.roster_for_buf[0..self.roster_for_len], sessions.len,
    });
    return 0;
}

/// Main thread: a CPU frame landed for chooser `ud` (T3812). The meters
/// update in place; the rows are only rebuilt when the layout must move -
/// the column appeared, or a CPU sort's displayed order changed.
fn onCpuIdle(ud: ?*anyopaque) callconv(.c) c_int {
    const self = open_chooser orelse return 0;
    if (self.id != @intFromPtr(ud)) return 0;
    if (self.cpu.supported() != self.cpu_column) {
        self.resort();
        self.drawRoster();
        return 0;
    }
    if (self.order.key == .cpu) {
        var before_buf: [rules.max_rows]usize = undefined;
        const n = self.shown.len;
        @memcpy(before_buf[0..n], self.shown);
        self.resort();
        if (!std.mem.eql(usize, before_buf[0..n], self.shown)) {
            self.drawRoster();
            return 0;
        }
    }
    self.updateMeters();
    return 0;
}

/// The column must follow `cpu.supported()`: redraw when it moved.
fn syncCpuColumn(self: *MachineChooser) void {
    if (self.cpu.supported() == self.cpu_column) return;
    log.info("machine chooser: cpu column {s}", .{if (self.cpu.supported()) "shown" else "hidden"});
    self.resort();
    self.drawRoster();
}

/// Recompute the displayed order from the entries, their labels and the
/// newest CPU readings.
fn resort(self: *MachineChooser) void {
    var cpus_buf: [rules.max_rows]?f32 = undefined;
    const cpus: []const ?f32 = if (self.entries.len <= cpus_buf.len and self.cpu.supported()) blk: {
        for (self.entries, 0..) |e, i| cpus_buf[i] = self.cpu.get(e.session.id);
        break :blk cpus_buf[0..self.entries.len];
    } else &.{};
    self.shown = rules.displayed(&self.shown_buf, self.entries, self.labels, cpus, self.order);
}

// ---------------------------------------------------------------------
// The roster fetch (a worker per fetch)
// ---------------------------------------------------------------------

const RosterTarget = union(enum) {
    local: *connection.Connection,
    /// The machine's warm connection, borrowed for this fetch; the worker
    /// gives the reference back.
    pooled: *MachinePool.Entry,
    /// No pool for it (refused, or an End before the connection is warm):
    /// the pre-pool dial-per-fetch.
    relay: struct { device: []const u8 },
};

const RosterJob = struct {
    arena: std.heap.ArenaAllocator,
    owner: u64,
    gen: u64,
    machine: []const u8,
    target: RosterTarget,
    /// End this session first (the card's End button).
    end: ?[]const u8 = null,
    end_ok: ?bool = null,
    err: ?anyerror = null,
    sessions: []chooser_sessions.Session = &.{},
    /// T859: the pooled entry whose RPC proved it gone, else 0.
    dead_entry: u64 = 0,
};

fn startRoster(self: *MachineChooser, end: ?[]const u8) void {
    const m = self.selectedMachine() orelse return;
    var target: RosterTarget = .{ .relay = .{ .device = "" } };
    switch (m.kind) {
        .local => {},
        .relay => if (self.leasedEndpoint()) |ep| {
            if (MachinePool.shared.borrow(ep)) |e| {
                target = .{ .pooled = e };
            } else if (end == null) {
                // Leased but not warm yet: the dial answers through
                // `onPoolChange`, which fetches. Dialing a second connection
                // here is the exact cost the pool removes.
                return;
            }
        },
    }
    const job = c_alloc.create(RosterJob) catch {
        if (target == .pooled) target.pooled.release();
        return;
    };
    self.roster_gen = mint();
    job.* = .{
        .arena = .init(c_alloc),
        .owner = self.id,
        .gen = self.roster_gen,
        .machine = "",
        .target = target,
    };
    const a = job.arena.allocator();
    job.machine = a.dupe(u8, m.id) catch "";
    if (end) |e| job.end = a.dupe(u8, e) catch null;
    switch (m.kind) {
        .local => {
            // With session persistence off no local pane rides an agent,
            // and showing the chooser must not start one.
            if (!self.app.getConfig().get().@"session-persistence") {
                _ = wk.g_idle_add(&onRoster, job);
                self.roster_inflight = true;
                return;
            }
            const conn = self.app.rt().local_agent.sharedConnection() orelse {
                job.err = error.NoLocalAgent;
                _ = wk.g_idle_add(&onRoster, job);
                self.roster_inflight = true;
                return;
            };
            job.target = .{ .local = conn };
        },
        .relay => if (job.target == .relay) {
            job.target = .{ .relay = .{ .device = a.dupe(u8, m.id) catch "" } };
        },
    }
    const t = std.Thread.spawn(.{}, runRoster, .{job}) catch {
        if (job.target == .pooled) job.target.pooled.release();
        job.arena.deinit();
        c_alloc.destroy(job);
        return;
    };
    t.detach();
    self.roster_inflight = true;
}

fn runRoster(job: *RosterJob) void {
    defer _ = wk.g_idle_add(&onRoster, job);
    switch (job.target) {
        .local => |conn| fetchOn(job, conn),
        .pooled => |e| {
            defer e.release();
            fetchOn(job, e.conn());
            if (job.err) |err| if (connectionGone(e.conn(), err)) {
                job.dead_entry = e.id;
            };
        },
        .relay => |r| {
            const a = job.arena.allocator();
            const token = ipc_remote_window.resolveToken(a) orelse {
                job.err = error.Unauthorized;
                return;
            };
            const base = relay_directory.resolveBase(a) catch relay_directory.default_base;
            var d = relay_dial.dial(c_alloc, base, r.device, token, .raw) catch |err| {
                job.err = err;
                return;
            };
            defer d.deinit();
            fetchOn(job, d.conn);
        },
    }
}

/// The fetch's failure says the connection it rode is gone (win32
/// `SessionRoster.connectionGone`, T859).
fn connectionGone(c: *connection.Connection, err: anyerror) bool {
    if (err == error.ConnectionClosed) return true;
    return switch (c.state()) {
        .connected, .degraded => false,
        .reconnecting, .reattaching, .dead => true,
    };
}

/// End `job.end` if asked, then read the roster, copying it into the job's
/// arena so it outlives the connection.
fn fetchOn(job: *RosterJob, conn: *connection.Connection) void {
    if (job.end) |sid| {
        job.end_ok = conn.closeSession(sid, rpc_timeout_ns) catch |err| blk: {
            log.warn("machine chooser: End {s} failed err={}", .{ sid, err });
            break :blk false;
        };
    }
    var owned = conn.requestSessions(rpc_timeout_ns) catch |err| {
        job.err = err;
        return;
    };
    defer owned.deinit();
    job.sessions = toSessions(job.arena.allocator(), owned.sessions) catch {
        job.err = error.OutOfMemory;
        return;
    };
}

/// The wire's owned rows as the chooser's sessions, copied into `a`. ONE
/// conversion for the fetched and the pushed roster.
fn toSessions(a: Allocator, rows: []const connection.OwnedSession) ![]chooser_sessions.Session {
    const out = try a.alloc(chooser_sessions.Session, rows.len);
    for (rows, 0..) |s, i| out[i] = .{
        .id = try a.dupe(u8, s.id),
        .alive = s.alive,
        .relaunchable = s.relaunchable,
        .exit_code = s.exit_code,
        .attached = s.attached,
        .activity = try a.dupe(u8, s.activity),
        .pid = s.pid,
        .title = if (s.title) |t| try a.dupe(u8, t) else null,
        .cwd = if (s.cwd) |c| try a.dupe(u8, c) else null,
        .argv = if (s.argv) |v| try a.dupe(u8, v) else null,
        .fg_cmd = if (s.fg_cmd) |f| try a.dupe(u8, f) else null,
    };
    return out;
}

fn onRoster(ud: ?*anyopaque) callconv(.c) c_int {
    const job: *RosterJob = @ptrCast(@alignCast(ud orelse return 0));
    defer {
        job.arena.deinit();
        c_alloc.destroy(job);
    }
    const self = open_chooser orelse return 0;
    if (self.id != job.owner or self.roster_gen != job.gen) return 0;
    self.roster_inflight = false;
    if (!std.mem.eql(u8, job.machine, self.roster_for_buf[0..self.roster_for_len])) return 0;
    if (job.end) |sid| {
        if (job.end_ok orelse false) self.noteLast("end {s}", .{sid}) else self.noteLast("end {s} failed", .{sid});
    }
    if (job.err) |err| {
        log.info("machine chooser: roster for {s} failed err={}", .{ job.machine, err });
        // T859: the fetch proved the pooled connection dead. Condemn it and
        // dial again now - once, until a roster lands - instead of showing a
        // list known to be wrong. The fresh connection refetches through
        // `onPoolChange`.
        if (job.dead_entry != 0 and !self.redialed) if (self.leasedEndpoint()) |ep| {
            if (MachinePool.shared.redialNow(ep, job.dead_entry)) {
                self.redialed = true;
                log.info("chooser roster: the pooled connection was gone; redialing device={s}", .{job.machine});
                return 0;
            }
        };
        // A refresh in place that fails keeps the rows it has.
        if (self.roster_state != .loaded) {
            self.roster_state = rules.failureState(err);
            self.drawRoster();
        }
        return 0;
    }
    self.redialed = false;
    self.adoptRoster(job.sessions);
    return 0;
}

fn clearRoster(self: *MachineChooser) void {
    _ = self.roster_arena.reset(.retain_capacity);
    self.entries = &.{};
    self.labels = &.{};
    self.shown = &.{};
}

fn adoptRoster(self: *MachineChooser, sessions: []const chooser_sessions.Session) void {
    const m = self.selectedMachine() orelse return;
    self.clearRoster();
    const a = self.roster_arena.allocator();
    const entries = a.alloc(rules.Entry, sessions.len) catch return;
    const labels = a.alloc([]const u8, sessions.len) catch return;
    const device: ?[]const u8 = if (m.kind == .relay) m.id else null;
    for (sessions, 0..) |s0, i| {
        var s = s0;
        s.id = a.dupe(u8, s0.id) catch "";
        s.activity = a.dupe(u8, s0.activity) catch "idle";
        s.title = if (s0.title) |t| a.dupe(u8, t) catch null else null;
        s.cwd = if (s0.cwd) |c| a.dupe(u8, c) catch null else null;
        s.argv = if (s0.argv) |v| a.dupe(u8, v) catch null else null;
        s.fg_cmd = if (s0.fg_cmd) |f| a.dupe(u8, f) catch null else null;
        const pane = IpcHandlers.paneHoldingSession(self.app, s.id, device);
        entries[i] = .{ .session = s, .open_locally = pane != null };
        var live_title: chooser_sessions.Live = .{};
        if (pane) |p| live_title = .{
            .open = true,
            .pane_title = if (p.surface.getTitle()) |t| a.dupe(u8, t) catch null else null,
            .window_title = if (p.surface.titleOverride()) |t| a.dupe(u8, t) catch null else null,
            .pane_count = 1,
        };
        var lb: [chooser_sessions.max_live_title]u8 = undefined;
        labels[i] = a.dupe(u8, chooser_sessions.label(&lb, s, live_title, null)) catch "";
    }
    self.entries = entries;
    self.labels = labels;
    self.roster_state = .loaded;
    self.resort();
    self.drawRoster();
    self.drawDetail();
}

fn drawRoster(self: *MachineChooser) void {
    wk.gtk_list_box_remove_all(self.session_list);
    self.session_rows.clearRetainingCapacity();
    const ph = rules.placeholder(self.roster_state, self.shown.len);
    setText(self.state_label, ph orelse "");
    wk.gtk_widget_set_visible(self.state_label, @intFromBool(ph != null));
    self.cpu_column = self.cpu.supported();
    self.drawHeader(self.roster_state == .loaded and self.shown.len > 0);
    if (self.roster_state != .loaded) return;
    for (self.shown) |i| {
        const e = self.entries[i];
        const row = wk.adw_action_row_new();
        // The meter column is reserved on EVERY row while the machine's agent
        // serves the stream, so the meters stack into one scannable strip;
        // a session the last frame did not name gets an empty track.
        var meter: ?*wk.GtkWidget = null;
        var bar: ?*wk.GtkWidget = null;
        var value: ?*wk.GtkWidget = null;
        if (self.cpu_column) {
            const box = wk.gtk_box_new(wk.orientation_horizontal, @intFromFloat(chooser_cpu.gap_dip));
            wk.gtk_widget_set_size_request(box, rules.meterWidth(), -1);
            wk.gtk_widget_set_valign(box, 3);
            const b = wk.gtk_progress_bar_new();
            wk.gtk_widget_add_css_class(b, "gz-cpu-bar");
            wk.gtk_widget_set_size_request(b, @intFromFloat(chooser_cpu.bar_dip), -1);
            wk.gtk_widget_set_valign(b, 3);
            const v = mkLabel("", 1);
            wk.gtk_widget_add_css_class(v, "caption");
            wk.gtk_widget_add_css_class(v, "numeric");
            wk.gtk_widget_set_size_request(v, @intFromFloat(chooser_cpu.value_dip), -1);
            wk.gtk_box_append(box, b);
            wk.gtk_box_append(box, v);
            wk.adw_action_row_add_prefix(row, box);
            meter = box;
            bar = b;
            value = v;
        }
        wk.adw_preferences_row_set_use_markup(row, 0);
        var zb: [512]u8 = undefined;
        wk.adw_preferences_row_set_title(row, (std.fmt.bufPrintZ(&zb, "{s}", .{self.labels[i]}) catch "session").ptr);
        var sb: [512]u8 = undefined;
        var szb: [513]u8 = undefined;
        const sub = rules.subline(&sb, e.session);
        wk.adw_action_row_set_subtitle(row, (std.fmt.bufPrintZ(&szb, "{s}", .{sub}) catch "").ptr);
        var ab: [16]u8 = undefined;
        const action = wk.gtk_button_new_with_label((std.fmt.bufPrintZ(&ab, "{s}", .{rules.actionLabel(e.open_locally)}) catch "Resume").ptr);
        wk.gtk_widget_set_valign(action, 3);
        setTip(action, rules.actionHelp(e.open_locally));
        const end = wk.gtk_button_new_from_icon_name("window-close-symbolic");
        wk.gtk_widget_set_valign(end, 3);
        wk.gtk_widget_add_css_class(end, "flat");
        setTip(end, chooser_help.end_session);
        wk.g_object_set_data(@ptrCast(action), "ghoztty-entry", @ptrFromInt(i + 1));
        wk.g_object_set_data(@ptrCast(end), "ghoztty-entry", @ptrFromInt(i + 1));
        _ = wk.g_signal_connect_data(action, "clicked", @ptrCast(&onSessionAction), self, null, 0);
        _ = wk.g_signal_connect_data(end, "clicked", @ptrCast(&onSessionEnd), self, null, 0);
        wk.adw_action_row_add_suffix(row, action);
        wk.adw_action_row_add_suffix(row, end);
        if (self.cursorOn(e.session.id)) wk.gtk_widget_add_css_class(row, "gz-roster-cursor");
        wk.gtk_list_box_append(self.session_list, row);
        self.session_rows.append(c_alloc, .{
            .row = row,
            .action = action,
            .end = end,
            .entry = i,
            .bar = bar,
            .value = value,
            .meter = meter,
        }) catch break;
    }
    self.updateMeters();
}

/// The headers: CPU only over a reserved meter column, a chevron on the
/// active one, and each says what a click will do (`chooser_help.sortHeader`).
fn drawHeader(self: *MachineChooser, visible: bool) void {
    wk.gtk_widget_set_visible(self.header_row, @intFromBool(visible));
    for (rules.header_keys, self.header_btns) |k, b| {
        wk.gtk_widget_set_visible(b, @intFromBool(k != .cpu or self.cpu_column));
        const box = wk.gtk_box_new(wk.orientation_horizontal, 4);
        var tb: [16]u8 = undefined;
        wk.gtk_box_append(box, wk.gtk_label_new((std.fmt.bufPrintZ(&tb, "{s}", .{k.columnTitle()}) catch "").ptr));
        if (rules.headerIcon(self.order, k)) |icon| wk.gtk_box_append(box, wk.gtk_image_new_from_icon_name(icon.ptr));
        wk.gtk_button_set_child(b, box);
        var hb: [chooser_help.max_len]u8 = undefined;
        setTip(b, chooser_help.sortHeader(&hb, self.order, k));
    }
}

/// Write the newest readings into the drawn meters, in place.
fn updateMeters(self: *MachineChooser) void {
    if (!self.cpu_column) return;
    const interval = self.cpu.intervalMs();
    for (self.session_rows.items) |r| {
        const bar = r.bar orelse continue;
        const value = r.value orelse continue;
        const pct = self.cpu.get(self.entries[r.entry].session.id);
        wk.gtk_progress_bar_set_fraction(bar, chooser_cpu.barFill(pct orelse 0));
        var vb: [16]u8 = undefined;
        setText(value, if (pct) |p| chooser_cpu.formatPct(&vb, p) else "");
        for ([_][:0]const u8{ "gz-cpu-warn", "gz-cpu-danger" }) |cls| {
            wk.gtk_widget_remove_css_class(bar, cls.ptr);
            wk.gtk_widget_remove_css_class(value, cls.ptr);
        }
        if (pct) |p| if (rules.meterClass(p)) |cls| {
            wk.gtk_widget_add_css_class(bar, cls.ptr);
            wk.gtk_widget_add_css_class(value, cls.ptr);
        };
        var hb: [chooser_cpu.max_help_len]u8 = undefined;
        if (r.meter) |m| setTip(m, if (pct) |p| chooser_cpu.helpText(&hb, p, interval) else "");
    }
}

/// The meter's tones, once per process: libadwaita's own warning / error
/// colours, so they hold contrast on light and dark alike.
var meter_css_installed = false;
fn installMeterCss() void {
    if (meter_css_installed) return;
    const display = wk.gdk_display_get_default() orelse return;
    const pv = wk.gtk_css_provider_new();
    wk.gtk_css_provider_load_from_string(pv,
        \\progressbar.gz-cpu-bar > trough { min-height: 4px; min-width: 24px; }
        \\progressbar.gz-cpu-bar > trough > progress { min-height: 4px; }
        \\progressbar.gz-cpu-warn > trough > progress { background-color: @warning_color; }
        \\progressbar.gz-cpu-danger > trough > progress { background-color: @error_color; }
        \\label.gz-cpu-warn { color: @warning_color; }
        \\label.gz-cpu-danger { color: @error_color; }
        \\row.gz-roster-cursor { background-color: alpha(@accent_bg_color, 0.18); box-shadow: inset 3px 0 @accent_bg_color; }
    );
    wk.gtk_style_context_add_provider_for_display(display, pv, wk.style_provider_priority_application);
    meter_css_installed = true;
}

fn onHeader(button: *wk.GtkWidget, self: *MachineChooser) callconv(.c) void {
    const t = @intFromPtr(wk.g_object_get_data(@ptrCast(button), "ghoztty-sort-key"));
    if (t == 0) return;
    const Tag = std.meta.Tag(chooser_session_sort.Key);
    if (t - 1 > std.math.maxInt(Tag)) return;
    self.sortBy(@enumFromInt(@as(Tag, @intCast(t - 1))));
}

fn entryOf(button: *wk.GtkWidget) ?usize {
    const t = @intFromPtr(wk.g_object_get_data(@ptrCast(button), "ghoztty-entry"));
    return if (t == 0) null else t - 1;
}

/// The displayed row for session `sid`, for the seam.
pub fn sessionRow(self: *const MachineChooser, sid: []const u8) ?SessionRow {
    for (self.session_rows.items) |r| if (std.mem.eql(u8, self.entries[r.entry].session.id, sid)) return r;
    return null;
}

pub fn click(button: *wk.GtkWidget) void {
    wk.g_signal_emit_by_name(@ptrCast(button), "clicked");
}

// ---------------------------------------------------------------------
// The keyboard (T3815)
// ---------------------------------------------------------------------

const key_left: c_uint = 0xff51;
const key_up: c_uint = 0xff52;
const key_right: c_uint = 0xff53;
const key_down: c_uint = 0xff54;
const key_return: c_uint = 0xff0d;
const key_kp_enter: c_uint = 0xff8d;
const key_escape: c_uint = 0xff1b;
/// Shift | Control | Alt (Mod1) | Super: a chord, never navigation.
const chord_mods: c_uint = (1 << 0) | (1 << 2) | (1 << 3) | (1 << 26);

fn keyOf(keyval: c_uint) rules.Key {
    return switch (keyval) {
        key_up => .up,
        key_down => .down,
        key_left => .left,
        key_right => .right,
        key_return, key_kp_enter => .enter,
        key_escape => .escape,
        else => .other,
    };
}

fn onKeyPressed(_: *wk.GtkEventController, keyval: c_uint, _: c_uint, state: c_uint, self: *MachineChooser) callconv(.c) c_int {
    const k = keyOf(keyval);
    // Shift+Left selects in the filter, Ctrl+Return is someone's binding:
    // only bare keys navigate (Escape closes under any modifier, as win32).
    if (k != .escape and state & chord_mods != 0) return 0;
    return @intFromBool(self.handleKey(k));
}

/// Route one key through `rules.routeKey` and act on it. Returns whether it
/// was consumed. The seam's `--op=key` lands here too, so the harness drives
/// the same table a key press does.
pub fn handleKey(self: *MachineChooser, k: rules.Key) bool {
    const focus = self.focusWidget();
    const in_filter = if (focus) |f| f == self.filter or wk.gtk_widget_is_ancestor(f, self.filter) != 0 else false;
    const in_list = if (focus) |f| f == self.machine_list or wk.gtk_widget_is_ancestor(f, self.machine_list) != 0 else false;
    const action = rules.routeKey(.{
        .key = k,
        .filter_focused = in_filter,
        .filter_len = self.filterText().len,
        // Anything else holding focus (a button, a session row's Resume/End,
        // a header) keeps its own Return and arrows, as on win32.
        .button_focused = focus != null and !in_filter and !in_list,
        .in_roster = self.cursorResolved() != null,
    });
    switch (action) {
        .pass => return false,
        .close => self.close(),
        .machine_step => |d| {
            const r = rules.machineStep(self.selectedRow(), d, self.visible.len) orelse return true;
            self.selectRow(r);
            log.info("machine chooser: key selects {s}", .{self.machines.items[self.visible[r]].id});
        },
        .enter_roster => {
            const i = rules.enterIndex(self.entries, self.shown, self.cursorId()) orelse return true;
            self.setCursor(self.entries[self.shown[i]].session.id);
        },
        .leave_roster => self.clearCursor(),
        .roster_step => |d| {
            const next = chooser_session_sort.steppedCursor(self.cursorResolved(), d, self.shown.len);
            if (next) |i| self.setCursor(self.entries[self.shown[i]].session.id) else self.clearCursor();
        },
        // Both close the chooser on success: touch nothing after them.
        .resume_cursor => {
            const sid = self.cursorId() orelse return true;
            const row = self.sessionRow(sid) orelse return true;
            click(row.action);
        },
        .open_selection => if (self.has_selection) click(self.new_window_btn),
    }
    return true;
}

fn focusWidget(self: *const MachineChooser) ?*wk.GtkWidget {
    const root = wk.gtk_widget_get_root(self.dialog) orelse return null;
    const f = wk.gtk_root_get_focus(root) orelse return null;
    // Focus outside the dialog (the window behind it) reads as none.
    if (f != self.dialog and wk.gtk_widget_is_ancestor(f, self.dialog) == 0) return null;
    return f;
}

fn cursorId(self: *const MachineChooser) ?[]const u8 {
    if (!self.has_cursor) return null;
    return self.cursor_buf[0..self.cursor_len];
}

fn cursorOn(self: *const MachineChooser, sid: []const u8) bool {
    const id = self.cursorId() orelse return false;
    return std.mem.eql(u8, id, sid);
}

/// The displayed index the cursor's session sits at, or null when it is not
/// in the roster (none, or that session went).
fn cursorResolved(self: *const MachineChooser) ?usize {
    return rules.cursorIndex(self.entries, self.shown, self.cursorId());
}

/// The session id the cursor is on, for the seam (null when it does not
/// resolve: a cursor whose session left reads as out of the roster).
pub fn cursorSession(self: *const MachineChooser) ?[]const u8 {
    const i = self.cursorResolved() orelse return null;
    return self.entries[self.shown[i]].session.id;
}

fn setCursor(self: *MachineChooser, sid: []const u8) void {
    const n = @min(sid.len, self.cursor_buf.len);
    @memcpy(self.cursor_buf[0..n], sid[0..n]);
    self.cursor_len = n;
    self.has_cursor = true;
    self.paintCursor();
    log.info("chooser roster: cursor on {s}", .{sid});
}

fn clearCursor(self: *MachineChooser) void {
    self.has_cursor = false;
    self.paintCursor();
    // Said out loud as win32 does: Left is the harness's "reset to the top".
    log.info("chooser roster: cursor left the list", .{});
}

/// Move the highlight to the cursor's row, in place, and bring it into view.
fn paintCursor(self: *MachineChooser) void {
    for (self.session_rows.items) |r| {
        if (self.cursorOn(self.entries[r.entry].session.id)) {
            wk.gtk_widget_add_css_class(r.row, "gz-roster-cursor");
            if (wk.gtk_widget_get_parent(self.session_list)) |vp| wk.gtk_viewport_scroll_to(vp, r.row, null);
        } else wk.gtk_widget_remove_css_class(r.row, "gz-roster-cursor");
    }
}

// ---------------------------------------------------------------------
// Actions
// ---------------------------------------------------------------------

fn onSessionEnd(button: *wk.GtkWidget, self: *MachineChooser) callconv(.c) void {
    const i = entryOf(button) orelse return;
    if (i >= self.entries.len) return;
    // End rides a roster job: the RPC, then the fresh roster.
    self.startRoster(self.entries[i].session.id);
}

fn onSessionAction(button: *wk.GtkWidget, self: *MachineChooser) callconv(.c) void {
    const i = entryOf(button) orelse return;
    if (i >= self.entries.len) return;
    const e = self.entries[i];
    const m = self.selectedMachine() orelse return;
    const device: ?[]const u8 = if (m.kind == .relay) m.id else null;
    // Show: one of our panes already holds it - never attach twice.
    if (IpcHandlers.paneHoldingSession(self.app, e.session.id, device)) |p| {
        IpcHandlers.focusPane(p);
        self.noteLast("show {s}", .{e.session.id});
        self.close();
        return;
    }
    switch (chooser_sessions.resumeTarget(if (m.kind == .relay) .{ .remote = m.id } else .local, e.session)) {
        .none => return,
        .local => |sid| {
            Surface.pending_restore = .{ .session_id = sid };
            _ = self.app.newWindowForIpc(null, null, &.{}, null, true);
            Surface.pending_restore = null;
            self.noteLast("resume {s}", .{sid});
            self.close();
        },
        .remote => |r| {
            if (self.openRelay(m, r.session)) {
                self.noteLast("resume {s}", .{r.session});
                self.close();
            }
        },
    }
}

fn onNewWindow(_: *wk.GtkWidget, self: *MachineChooser) callconv(.c) void {
    const m = self.selectedMachine() orelse return;
    switch (m.kind) {
        .local => {
            _ = self.app.newWindowForIpc(null, null, &.{}, null, true);
            self.noteLast("new-window local", .{});
            self.close();
        },
        .relay => if (self.openRelay(m, null)) {
            self.noteLast("new-window {s}", .{m.id});
            self.close();
        },
    }
}

/// Dial relay machine `m` and open a window on it: a fresh session, or an
/// ATTACH to `session`. The one remote open tail (`openWith`), so it gets
/// the per-host defaults and returns at relaunch like any relay window.
fn openRelay(self: *MachineChooser, m: rules.Machine, session: ?[]const u8) bool {
    var arena_state = std.heap.ArenaAllocator.init(c_alloc);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const token = ipc_remote_window.resolveToken(a) orelse {
        self.noteLast("{s}", .{chooser_sessions.unauthorized_text});
        return false;
    };
    const base = relay_directory.resolveBase(a) catch relay_directory.default_base;
    const machine: RemoteLink.Machine = .{ .relay = .{ .base = base, .device = m.id, .token = token, .name = m.name } };
    const dialed = RemoteLink.dial(machine) catch |err| {
        log.warn("machine chooser: dial to {s} failed err={}", .{ m.name, err });
        self.noteLast("{s}", .{chooser_sessions.stateText(rules.failureState(err)) orelse chooser_sessions.failed_text});
        return false;
    };
    const link = RemoteLink.adopt(dialed, machine) catch return false;
    _ = ipc_remote_window.openWith(self.app, .{ .link = link, .session_id = session }, true, .{});
    return true;
}

fn onHostSettings(_: *wk.GtkWidget, self: *MachineChooser) callconv(.c) void {
    const m = self.selectedMachine() orelse return;
    if (m.kind != .relay) return;
    _ = HostSettingsDialog.present(c_alloc, @ptrCast(self.parent), m.id, m.name, null, null);
}

/// Sort by `key` (a column header's click): flips the active column.
pub fn sortBy(self: *MachineChooser, key: chooser_session_sort.Key) void {
    self.order = chooser_session_sort.toggled(self.order, key);
    chooser_session_sort.save(c_alloc, self.order);
    log.info("machine chooser: sorted by {s} {s}", .{ @tagName(self.order.key), if (self.order.ascending) "asc" else "desc" });
    self.resort();
    self.drawRoster();
}

/// The column header button for `key`, for the seam.
pub fn headerButton(self: *const MachineChooser, key: chooser_session_sort.Key) *wk.GtkWidget {
    for (rules.header_keys, self.header_btns) |k, b| if (k == key) return b;
    unreachable;
}

pub fn sortOrder(self: *const MachineChooser) chooser_session_sort.Order {
    return self.order;
}

/// The meter column is reserved (T3812).
pub fn cpuColumn(self: *const MachineChooser) bool {
    return self.cpu_column;
}

pub fn cpuFrames(self: *MachineChooser) u64 {
    return self.cpu.frames();
}

pub fn cpuInterval(self: *MachineChooser) u32 {
    return self.cpu.intervalMs();
}

/// The drawn meter's number for session `sid` ("" for an empty track), or
/// null when no column is reserved.
pub fn meterText(self: *const MachineChooser, sid: []const u8) ?[]const u8 {
    const r = self.sessionRow(sid) orelse return null;
    const v = r.value orelse return null;
    return std.mem.sliceTo(wk.gtk_label_get_text(v), 0);
}

// ---------------------------------------------------------------------
// Reading it back (the seam)
// ---------------------------------------------------------------------

pub fn rosterState(self: *const MachineChooser) chooser_sessions.State {
    return self.roster_state;
}

pub fn rosterInflight(self: *const MachineChooser) bool {
    return self.roster_inflight;
}

/// The selection's roster is served by pushes (T3811).
pub fn pushLive(self: *const MachineChooser) bool {
    return self.push.live();
}

/// This chooser holds a pool lease (a relay machine is selected).
pub fn leased(self: *const MachineChooser) bool {
    return self.lease != null;
}

pub fn machineList(self: *const MachineChooser) []const rules.Machine {
    return self.machines.items;
}

pub fn shownSessions(self: *const MachineChooser) []const usize {
    return self.shown;
}

pub fn entry(self: *const MachineChooser, i: usize) rules.Entry {
    return self.entries[i];
}

pub fn labelOf(self: *const MachineChooser, i: usize) []const u8 {
    return self.labels[i];
}

pub fn filterEntry(self: *const MachineChooser) *wk.GtkWidget {
    return self.filter;
}

pub fn machineListBox(self: *const MachineChooser) *wk.GtkWidget {
    return self.machine_list;
}

pub fn filterFocused(self: *const MachineChooser) bool {
    const f = self.focusWidget() orelse return false;
    return f == self.filter or wk.gtk_widget_is_ancestor(f, self.filter) != 0;
}

pub fn visibleMachines(self: *const MachineChooser) []const usize {
    return self.visible;
}

pub fn noMachinesShown(self: *const MachineChooser) bool {
    return wk.gtk_widget_get_visible(self.no_machines) != 0;
}

pub fn newWindowButton(self: *const MachineChooser) *wk.GtkWidget {
    return self.new_window_btn;
}

pub fn hostSettingsButton(self: *const MachineChooser) *wk.GtkWidget {
    return self.host_btn;
}

pub fn accountLabel(self: *const MachineChooser) *wk.GtkWidget {
    return self.account_label;
}

pub fn detailLabels(self: *const MachineChooser) [3]*wk.GtkWidget {
    return .{ self.detail_title, self.detail_subtitle, self.state_label };
}
