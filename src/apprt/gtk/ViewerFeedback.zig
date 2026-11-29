//! The GTK viewer's feedback button (T3419, Linux L9j; Mac
//! `ViewerSplitLeaf` + `ViewerView.refreshWorktree`, win32 T633/T638).
//!
//! A viewer pane whose content belongs to a git worktree gets an icon-only
//! button at the trailing end of its nav bar, tooltip `Send feedback to
//! <root>`. With nowhere to file a report the button would be a lie, so it is
//! hidden whenever there is no worktree - and that is re-decided on EVERY
//! navigation, because a pane walks between a repo file, a dev server and a
//! remote site, each a different worktree or none.
//!
//! Which worktree is `viewer_worktree.zig`'s strategy D (file directory, else
//! the loopback listener's cwd, else the pane's `--working-directory`), then
//! `git rev-parse --show-toplevel`. Everything past the string work runs on a
//! worker thread - a /proc walk and a git launch must not stall the terminal
//! beside the pane - and lands back on the UI loop through `g_idle_add` and a
//! ref-counted `Link` the pane cuts when it closes (ViewerDiff's shape). A
//! resolution is tagged with a generation, so a slow answer for a location the
//! pane has already left is dropped instead of flashing the wrong button.
//! Answers are cached per (location, origin) for 15 s - negative ones too -
//! so a back/forward walk never re-launches git, while a dev server started
//! later still makes the button appear.
//!
//! The button opens the composer (T3544, the second half of this file): a
//! pill under the nav bar hosting the shared `composer.js` in a second web
//! view, Enter for a newline, Ctrl+Enter to send, Escape to close, and the
//! report filed into `<worktree>/temp/feedback/new/<stem>/report.json` by
//! win32's pure `viewer_feedback_report.zig` (staging + one atomic rename).
//! Its colours follow the libadwaita style (T3552): `composer_palette.zig`
//! derives them from the style manager's dark flag and the theme's card and
//! accent, and a style flip while the composer is open re-pushes them.
const ViewerFeedback = @This();

const std = @import("std");
const Allocator = std.mem.Allocator;

const build_config = @import("../../build_config.zig");
const Viewer = @import("Viewer.zig");
const wk = @import("webkit.zig");
const appimage_webkit = @import("appimage_webkit.zig");
const rules = @import("viewer_worktree.zig");
const host = @import("viewer_feedback_host.zig");
const content = @import("../win32/viewer_content.zig");
const page = @import("../win32/viewer_feedback_page.zig");
const report = @import("../win32/viewer_feedback_report.zig");
const git_run = @import("../win32/git_run.zig");
const bridge = @import("../win32/viewer_bridge.zig");
const doc = @import("../win32/viewer_feedback_doc.zig");
const quoting = @import("viewer_quote.zig");
const shot = @import("viewer_shot.zig");
const feedback_images = @import("../win32/viewer_feedback_images.zig");
const pane_snapshot = @import("pane_snapshot.zig");
const palette = @import("composer_palette.zig");

const log = std.log.scoped(.gtk_viewer);

const alloc = std.heap.c_allocator;

/// The button's icon: Adwaita's speech bubble (actions/), the nearest the
/// freedesktop set has to the Mac's `exclamationmark.bubble`.
pub const icon_name = "chat-message-new-symbolic";

button: ?*wk.GtkWidget = null,
/// The pane's `--working-directory`: leg 3's answer.
origin_dir: ?[]u8 = null,
/// The worktree root the button currently names; null = hidden.
root: ?[:0]u8 = null,
/// `Send feedback to <root>`, as set on the button.
tooltip: ?[:0]u8 = null,
cache: rules.Cache = .{ .alloc = std.heap.c_allocator },
link: ?*Link = null,
/// Bumped by every `refresh`; a completion for an older one is stale.
gen: u32 = 0,
/// The cache key hash of the resolution in flight.
inflight_hash: u64 = 0,
/// A resolution is in flight for the current generation.
pending: bool = false,
/// How many resolutions actually ran on a worker (cache misses); the tests
/// read it to prove a back/forward walk is served from the cache.
resolves: u32 = 0,
/// How many clicks the button has had.
clicks: u32 = 0,

// The composer (T3544). The band and its widgets are built once and hidden;
// the web view exists only while the composer is open.
band: ?*wk.GtkWidget = null,
slot: ?*wk.GtkWidget = null,
send_button: ?*wk.GtkWidget = null,
status: ?*wk.GtkWidget = null,
status_text: ?[:0]u8 = null,
view: ?*wk.GtkWidget = null,
ucm: ?*wk.UserContentManager = null,
message_handler: c_ulong = 0,
open: bool = false,
/// The page has loaded and said `ready`; before that nothing goes down.
ready: bool = false,
/// The report text. It lives on the pane, so closing and reopening the
/// composer keeps it.
text: std.ArrayListUnmanaged(u8) = .empty,
/// The caret, in the page's UTF-16 units; -1 = at the end.
caret: i64 = -1,
/// The last seed's generation; a snapshot from before it is dropped.
seed_gen: u32 = 0,
/// Wrapped lines, as the page last measured them.
lines: u32 = 1,
/// Bumped on every open and close, so a "Filed" auto-close timer from an
/// earlier composer never closes a new one.
close_gen: u32 = 0,
sending: bool = false,
/// Reports filed from this pane, and the folder of the last one.
sends: u32 = 0,
filed: ?[]u8 = null,
/// The draft's staging-folder name (T3553, Mac's `feedbackDraftStem`, win32
/// T645): minted when the composer opens, cleared when a report is filed.
/// Stable for the draft's whole life, so the footer link, the files the user
/// drops into that folder and the send's one atomic rename all name ONE
/// folder. The folder itself is made lazily - on the link's click or on the
/// send - so a composer opened and closed without a word leaves nothing.
stem_buf: [report.stem_len]u8 = undefined,
stem_len: usize = 0,
/// The footer: the draft-folder link (shown while no status is) and its
/// label, beside the status line and the key hints.
link_button: ?*wk.GtkWidget = null,
link_label: ?*wk.GtkWidget = null,
/// How many times the link opened the draft folder, and the last folder it
/// staged - the steps seam's `reveals=`/`staged=`.
reveals: u32 = 0,
staged: ?[]u8 = null,
/// Every passage quoted into this composer (T3545), and where the live ones
/// sit in `text` as byte spans - the page's own report of its quote blocks
/// after every edit, so a deleted block drops out and an edited one stays.
quotes: doc.Registry = .{},
spans: std.ArrayListUnmanaged(doc.Span) = .empty,
/// The pictures attached to this composer (T3546): the PNGs and the stable
/// chip numbers. What is IN the report is derived from the `[Image #N]` chips
/// still in `text`, so a deleted chip takes its picture out with it.
images: feedback_images.Store = .{},
/// The composer's `+` (screenshot) button.
shot_button: ?*wk.GtkWidget = null,
/// The thumbnail strip under the pill: a horizontal scroller and its row of
/// tiles, one per live chip, in text order; hidden while there are none.
strip: ?*wk.GtkWidget = null,
strip_row: ?*wk.GtkWidget = null,
tiles: std.ArrayListUnmanaged(*wk.GtkWidget) = .empty,
/// The numbers the tiles show, parallel to `tiles`.
tile_numbers: std.ArrayListUnmanaged(u32) = .empty,
/// The ringed tile: the chip the caret is in, or the tile last clicked.
selected: ?u32 = null,
/// Screenshots taken (`+` / Ctrl+Shift+S), and the last one's size.
shots: u32 = 0,
last_shot: [2]u32 = .{ 0, 0 },
/// The style manager's `notify::dark` while a composer page exists (T3552).
style_handler: c_ulong = 0,
/// The palette last pushed to the page, and how many pushes there have been -
/// the steps seam's `style=`/`bg=`/`vars=`.
palette_dark: bool = false,
palette_bg: [7]u8 = "#000000".*,
palette_pushes: u32 = 0,

/// What a worker completion needs to find its pane: the viewer pointer, read
/// and cleared only on the UI thread, behind a count every job holds.
const Link = struct {
    refs: std.atomic.Value(u32) = .init(1),
    viewer: ?*Viewer,

    fn ref(self: *Link) void {
        _ = self.refs.fetchAdd(1, .monotonic);
    }

    fn unref(self: *Link) void {
        if (self.refs.fetchSub(1, .acq_rel) == 1) alloc.destroy(self);
    }
};

/// One resolution, owned by the worker until it posts, then by the idle.
const Job = struct {
    link: *Link,
    gen: u32,
    key: []u8,
    plan: union(enum) {
        directory: []u8,
        port: struct { port: u16, fallback: ?[]u8 },
    },
    /// The answer, filled on the worker.
    root: ?[]u8 = null,

    fn destroy(self: *Job) void {
        alloc.free(self.key);
        switch (self.plan) {
            .directory => |d| alloc.free(d),
            .port => |p| if (p.fallback) |f| alloc.free(f),
        }
        if (self.root) |r| alloc.free(r);
        self.link.unref();
        alloc.destroy(self);
    }
};

// -------------------------------------------------------------------------
// Widgets and lifetime
// -------------------------------------------------------------------------

/// Make the button and append it to the bar's row, after the address (the
/// Mac's trailing slot). Hidden until a worktree is found.
pub fn buildUi(self: *ViewerFeedback, v: *Viewer, bar_row: *wk.GtkWidget) void {
    const b = wk.gtk_button_new_from_icon_name(icon_name);
    wk.gtk_widget_add_css_class(b, "flat");
    wk.gtk_widget_set_focus_on_click(b, 0);
    wk.gtk_widget_set_margin_start(b, 4);
    wk.gtk_widget_set_visible(b, 0);
    _ = wk.g_signal_connect_data(b, "clicked", @ptrCast(&onClicked), v, null, 0);
    wk.gtk_box_append(bar_row, b);
    self.button = b;
}

pub fn buttonWidget(self: *const ViewerFeedback) ?*wk.GtkWidget {
    return self.button;
}

/// The pane's `--working-directory`. Set right after `create`, before the
/// first load commits, so the first resolution already has it.
pub fn setOriginDirectory(self: *ViewerFeedback, dir: ?[]const u8) void {
    if (self.origin_dir) |d| alloc.free(d);
    self.origin_dir = null;
    const d = dir orelse return;
    if (d.len == 0) return;
    self.origin_dir = alloc.dupe(u8, d) catch null;
}

pub fn deinit(self: *ViewerFeedback) void {
    // A worker still running holds its own ref; cutting the viewer here
    // makes its idle find nobody.
    if (self.link) |l| {
        l.viewer = null;
        l.unref();
    }
    self.link = null;
    // The composer's view is a child of the pane's box and goes with it;
    // only our own ref on its content manager is ours to drop.
    if (self.ucm) |m| {
        if (self.message_handler != 0) wk.g_signal_handler_disconnect(m, self.message_handler);
        wk.g_object_unref(m);
    }
    self.ucm = null;
    self.view = null;
    self.disconnectStyle();
    self.text.deinit(alloc);
    self.quotes.deinit(alloc);
    self.spans.deinit(alloc);
    self.images.deinit(alloc);
    // The tiles are children of the pane's box and go with it.
    self.tiles.deinit(alloc);
    self.tile_numbers.deinit(alloc);
    if (self.status_text) |t| alloc.free(t);
    self.status_text = null;
    if (self.filed) |f| alloc.free(f);
    self.filed = null;
    if (self.staged) |f| alloc.free(f);
    self.staged = null;
    self.cache.deinit();
    if (self.origin_dir) |d| alloc.free(d);
    self.origin_dir = null;
    if (self.root) |r| alloc.free(r);
    self.root = null;
    if (self.tooltip) |t| alloc.free(t);
    self.tooltip = null;
}

// -------------------------------------------------------------------------
// Resolution
// -------------------------------------------------------------------------

/// Re-decide the button for where the pane is NOW. Called on every committed
/// navigation (and when the pane is first told its origin).
pub fn refresh(self: *ViewerFeedback, v: *Viewer) void {
    var kbuf: [2 * std.fs.max_path_bytes + 2]u8 = undefined;
    const key = rules.Cache.key(&kbuf, v.current, self.origin_dir);
    const key_hash: u64 = if (key) |k| std.hash.Wyhash.hash(0, k) else 0;
    // The same question is already being answered (the pane's origin was set
    // and then its first load committed): let that answer land.
    if (self.pending and key != null and key_hash == self.inflight_hash) return;

    self.gen +%= 1;
    self.pending = false;

    var buf: [std.fs.max_path_bytes]u8 = undefined;
    const p = rules.plan(&buf, v.current, self.origin_dir, rules.realDirExists);
    if (p == .none) return self.setRoot(null);

    const k = key orelse return self.setRoot(null);
    if (self.cache.get(k, nowMs())) |hit| return self.setRoot(hit);

    const link = self.ensureLink(v) orelse return;
    const job = alloc.create(Job) catch return;
    const key_dup = alloc.dupe(u8, k) catch {
        alloc.destroy(job);
        return;
    };
    job.* = .{
        .link = link,
        .gen = self.gen,
        .key = key_dup,
        .plan = switch (p) {
            .none => unreachable,
            .directory => |d| .{ .directory = alloc.dupe(u8, d) catch {
                alloc.free(key_dup);
                alloc.destroy(job);
                return;
            } },
            .port => |pp| .{ .port = .{
                .port = pp.port,
                .fallback = if (pp.fallback) |f| (alloc.dupe(u8, f) catch null) else null,
            } },
        },
    };
    link.ref();
    const t = std.Thread.spawn(.{}, work, .{job}) catch |err| {
        log.warn("viewer feedback: cannot start the worktree probe err={}", .{err});
        job.destroy();
        return;
    };
    t.detach();
    self.pending = true;
    self.inflight_hash = key_hash;
    self.resolves += 1;
}

fn ensureLink(self: *ViewerFeedback, v: *Viewer) ?*Link {
    if (self.link) |l| return l;
    const l = alloc.create(Link) catch return null;
    l.* = .{ .viewer = v };
    self.link = l;
    return l;
}

fn nowMs() u64 {
    return @intCast(@max(0, std.time.milliTimestamp()));
}

/// ON THE WORKER: resolve the job's plan to a repo root, then post it.
fn work(job: *Job) void {
    var dbuf: [std.fs.max_path_bytes]u8 = undefined;
    const dir: ?[]const u8 = switch (job.plan) {
        .directory => |d| d,
        .port => |p| blk: {
            if (listenerCwd(p.port, &dbuf)) |cwd| {
                if (rules.realDirExists(cwd)) {
                    log.info("viewer feedback: port {d} is served from {s}", .{ p.port, cwd });
                    break :blk cwd;
                }
            }
            break :blk p.fallback;
        },
    };
    if (dir) |d| job.root = gitRoot(d);
    _ = wk.g_idle_add(&onIdle, job);
}

/// `git rev-parse --show-toplevel` in `dir`, trying each git binary until one
/// launches. Null for "not in a repo" and for "no git at all".
fn gitRoot(dir: []const u8) ?[]u8 {
    var out: [std.fs.max_path_bytes]u8 = undefined;
    var rbuf: [std.fs.max_path_bytes]u8 = undefined;
    for (0..rules.git_paths.len) |i| {
        const argv = rules.rootArgv(i, dir);
        const stdout = git_run.capture(alloc, &argv, &out) orelse continue;
        const root = rules.parseRoot(&rbuf, stdout) orelse return null;
        return alloc.dupe(u8, root) catch null;
    }
    return null;
}

/// Linux's lsof: the working directory of the process LISTENING on `port`,
/// into `buf`. Null when nothing listens, or the owner's fd table or cwd
/// cannot be read (another user's process) - the origin fallback.
fn listenerCwd(port: u16, buf: *[std.fs.max_path_bytes]u8) ?[]const u8 {
    const inode = listenInode(port) orelse return null;
    var proc = std.fs.openDirAbsolute("/proc", .{ .iterate = true }) catch return null;
    defer proc.close();
    var it = proc.iterate();
    while (it.next() catch null) |entry| {
        if (!rules.isPid(entry.name)) continue;
        if (!ownsSocket(entry.name, inode)) continue;
        var pbuf: [64]u8 = undefined;
        const cwd_link = std.fmt.bufPrint(&pbuf, "/proc/{s}/cwd", .{entry.name}) catch continue;
        return std.fs.readLinkAbsolute(cwd_link, buf) catch null;
    }
    return null;
}

fn listenInode(port: u16) ?u64 {
    for (rules.tcp_tables) |path| {
        const f = std.fs.openFileAbsolute(path, .{}) catch continue;
        defer f.close();
        const text = f.readToEndAlloc(alloc, 4 << 20) catch continue;
        defer alloc.free(text);
        if (rules.listenInode(text, port)) |i| return i;
    }
    return null;
}

fn ownsSocket(pid: []const u8, inode: u64) bool {
    var pbuf: [64]u8 = undefined;
    const fd_path = std.fmt.bufPrint(&pbuf, "/proc/{s}/fd", .{pid}) catch return false;
    var fds = std.fs.openDirAbsolute(fd_path, .{ .iterate = true }) catch return false;
    defer fds.close();
    var it = fds.iterate();
    while (it.next() catch null) |fd| {
        var lbuf: [128]u8 = undefined;
        const target = fds.readLink(fd.name, &lbuf) catch continue;
        if (rules.socketInode(target) == inode) return true;
    }
    return false;
}

/// ON THE UI LOOP: take a worker's answer, if the pane is still there and
/// still where the job was asked about.
fn onIdle(data: ?*anyopaque) callconv(.c) c_int {
    const job: *Job = @ptrCast(@alignCast(data orelse return 0));
    defer job.destroy();
    const v = job.link.viewer orelse return 0;
    const self = &v.feedback;
    // Cache the answer whatever happens next: it is true for its key.
    self.cache.put(job.key, job.root, nowMs());
    if (job.gen != self.gen) return 0;
    self.pending = false;
    self.setRoot(job.root);
    return 0;
}

/// Show the button for `root`, or hide it.
fn setRoot(self: *ViewerFeedback, root: ?[]const u8) void {
    const same = if (self.root) |old|
        (if (root) |r| std.mem.eql(u8, old, r) else false)
    else
        root == null;
    if (same) return;

    if (self.root) |old| alloc.free(old);
    self.root = null;
    if (self.tooltip) |t| alloc.free(t);
    self.tooltip = null;

    const b = self.button orelse return;
    const r = root orelse {
        // Nowhere to file now: a composer left open would be a lie too. Its
        // text stays on the pane for when a worktree comes back.
        if (self.open) self.hideComposer();
        wk.gtk_widget_set_visible(b, 0);
        wk.gtk_widget_set_tooltip_text(b, null);
        log.info("viewer feedback: worktree=none", .{});
        return;
    };
    self.root = alloc.dupeZ(u8, r) catch return;
    var tbuf: [std.fs.max_path_bytes + 32]u8 = undefined;
    self.tooltip = alloc.dupeZ(u8, rules.tooltipText(&tbuf, r)) catch null;
    wk.gtk_widget_set_tooltip_text(b, if (self.tooltip) |t| t.ptr else null);
    wk.gtk_widget_set_visible(b, 1);
    log.info("viewer feedback: worktree={s} name={s}", .{ r, rules.worktreeName(r) });
}

/// The steps seam's `feedback` line.
pub fn describe(self: *const ViewerFeedback, buf: []u8) []const u8 {
    const visible = if (self.button) |b| wk.gtk_widget_get_visible(b) != 0 else false;
    return std.fmt.bufPrint(buf, "button={} worktree={s} tip={s} pending={} resolves={d} clicks={d}", .{
        visible,
        if (self.root) |r| r else "-",
        if (self.tooltip) |t| t else "-",
        self.pending,
        self.resolves,
        self.clicks,
    }) catch "feedback OVERFLOW";
}

// -------------------------------------------------------------------------
// The composer (T3544)
// -------------------------------------------------------------------------
//
// The button opens a band under the nav bar: a pill holding the shared
// `composer.js` page in a SECOND web view (win32's D43 shape) and a round
// send button, with a footer line under it. The view exists only while the
// composer is open - D43's mitigation: a closed composer costs the pane
// nothing - and everything a user would miss lives here on the pane instead,
// so every open re-seeds the page from `text`. The page pushes a snapshot up
// on every edit; nothing here ever asks it a question.

/// Line box and font, in CSS pixels: Adwaita's body text.
const line_px: f32 = 20;
const font_px: f32 = 14;
/// How long the "Filed" confirmation shows before the composer closes.
const filed_close_ms: c_uint = 1500;
/// Reads the page's selection at send time: what the user was pointing at.
const selection_js = "String(window.getSelection ? window.getSelection() : '')";

/// Build the (hidden) composer band; the caller packs it under the bar.
pub fn buildComposerUi(self: *ViewerFeedback, v: *Viewer) *wk.GtkWidget {
    const band = wk.gtk_box_new(wk.orientation_vertical, 2);
    wk.gtk_widget_set_margin_start(band, 8);
    wk.gtk_widget_set_margin_end(band, 8);
    wk.gtk_widget_set_margin_top(band, 4);
    wk.gtk_widget_set_margin_bottom(band, 4);
    wk.gtk_widget_set_visible(band, 0);

    const pill = wk.gtk_box_new(wk.orientation_horizontal, 6);
    wk.gtk_widget_add_css_class(pill, "card");
    const slot = wk.gtk_box_new(wk.orientation_horizontal, 0);
    wk.gtk_widget_set_hexpand(slot, 1);
    wk.gtk_widget_set_margin_start(slot, 10);
    wk.gtk_widget_set_margin_top(slot, 6);
    wk.gtk_widget_set_margin_bottom(slot, 6);
    wk.gtk_box_append(pill, slot);

    // The Mac's two circular buttons in the pill's trailing edge: `+` takes a
    // screenshot of the pane (T3546), `↑` sends.
    const shot_b = wk.gtk_button_new_from_icon_name("list-add-symbolic");
    wk.gtk_widget_add_css_class(shot_b, "circular");
    wk.gtk_widget_add_css_class(shot_b, "flat");
    wk.gtk_widget_set_valign(shot_b, wk.align_end);
    wk.gtk_widget_set_margin_bottom(shot_b, 4);
    wk.gtk_widget_set_tooltip_text(shot_b, "Add a screenshot of this pane (Ctrl+Shift+S)");
    wk.gtk_widget_set_focus_on_click(shot_b, 0);
    _ = wk.g_signal_connect_data(shot_b, "clicked", @ptrCast(&onShotClicked), v, null, 0);
    wk.gtk_box_append(pill, shot_b);

    const send_b = wk.gtk_button_new_from_icon_name("go-up-symbolic");
    wk.gtk_widget_add_css_class(send_b, "circular");
    wk.gtk_widget_add_css_class(send_b, "suggested-action");
    wk.gtk_widget_set_valign(send_b, wk.align_end);
    wk.gtk_widget_set_margin_end(send_b, 6);
    wk.gtk_widget_set_margin_bottom(send_b, 4);
    wk.gtk_widget_set_tooltip_text(send_b, "Send (Ctrl+Enter)");
    wk.gtk_widget_set_focus_on_click(send_b, 0);
    _ = wk.g_signal_connect_data(send_b, "clicked", @ptrCast(&onSendClicked), v, null, 0);
    wk.gtk_box_append(pill, send_b);
    wk.gtk_box_append(band, pill);

    // The thumbnail carousel (T3546; win32 T646): one tile per live chip,
    // scrolled sideways once it is wider than the pane.
    const strip = wk.gtk_scrolled_window_new();
    wk.gtk_scrolled_window_set_policy(strip, wk.policy_automatic, wk.policy_never);
    wk.gtk_widget_set_visible(strip, 0);
    const row = wk.gtk_box_new(wk.orientation_horizontal, 4);
    wk.gtk_scrolled_window_set_child(strip, row);
    wk.gtk_box_append(band, strip);

    // The footer (Mac's `footer`): the draft-folder link OR the status line
    // (a "Filed ..." or a failure takes the link's place, T3553), then the
    // key hints at the trailing edge.
    const footer = wk.gtk_box_new(wk.orientation_horizontal, 6);

    // The link: a flat button holding a folder icon and the underlined path,
    // middle-truncated so a narrow pane keeps both ends of it readable.
    const link_b = wk.gtk_button_new();
    wk.gtk_widget_add_css_class(link_b, "flat");
    wk.gtk_widget_add_css_class(link_b, "dim-label");
    wk.gtk_widget_add_css_class(link_b, "caption");
    wk.gtk_widget_set_focus_on_click(link_b, 0);
    wk.gtk_widget_set_tooltip_text(link_b, host.staging_tooltip);
    wk.gtk_widget_set_visible(link_b, 0);
    const link_row = wk.gtk_box_new(wk.orientation_horizontal, 4);
    wk.gtk_box_append(link_row, wk.gtk_image_new_from_icon_name("folder-symbolic"));
    const link_l = wk.gtk_label_new("");
    wk.gtk_label_set_ellipsize(link_l, wk.ellipsize_middle);
    wk.gtk_box_append(link_row, link_l);
    wk.gtk_button_set_child(link_b, link_row);
    _ = wk.g_signal_connect_data(link_b, "clicked", @ptrCast(&onLinkClicked), v, null, 0);
    wk.gtk_box_append(footer, link_b);

    const status = wk.gtk_label_new("");
    wk.gtk_label_set_xalign(status, 0);
    wk.gtk_label_set_ellipsize(status, wk.ellipsize_middle);
    wk.gtk_widget_add_css_class(status, "dim-label");
    wk.gtk_widget_add_css_class(status, "caption");
    wk.gtk_box_append(footer, status);

    // The hints take the slack, so they sit at the trailing edge whichever of
    // the two before them is showing.
    const hints = wk.gtk_label_new(host.footer_hints);
    wk.gtk_label_set_xalign(hints, 1);
    wk.gtk_widget_set_hexpand(hints, 1);
    wk.gtk_widget_add_css_class(hints, "dim-label");
    wk.gtk_widget_add_css_class(hints, "caption");
    wk.gtk_box_append(footer, hints);
    wk.gtk_box_append(band, footer);

    self.link_button = link_b;
    self.link_label = link_l;
    self.band = band;
    self.slot = slot;
    self.send_button = send_b;
    self.shot_button = shot_b;
    self.strip = strip;
    self.strip_row = row;
    self.status = status;
    return band;
}

pub fn sendButtonWidget(self: *const ViewerFeedback) ?*wk.GtkWidget {
    return self.send_button;
}

pub fn shotButtonWidget(self: *const ViewerFeedback) ?*wk.GtkWidget {
    return self.shot_button;
}

/// The tile showing image `n`, for the steps seam's `thumb`.
pub fn tileWidget(self: *const ViewerFeedback, n: u32) ?*wk.GtkWidget {
    for (self.tile_numbers.items, 0..) |num, i| {
        if (num == n) return self.tiles.items[i];
    }
    return null;
}

/// The button: open the composer, or close it when it is open (the Mac's
/// toggle).
fn onClicked(_: *wk.GtkWidget, ud: ?*anyopaque) callconv(.c) void {
    const v: *Viewer = @ptrCast(@alignCast(ud orelse return));
    const self = &v.feedback;
    self.clicks += 1;
    if (self.open) self.closeComposer(v) else self.openComposer(v);
}

fn onSendClicked(_: *wk.GtkWidget, ud: ?*anyopaque) callconv(.c) void {
    const v: *Viewer = @ptrCast(@alignCast(ud orelse return));
    v.feedback.send(v);
}

fn onShotClicked(_: *wk.GtkWidget, ud: ?*anyopaque) callconv(.c) void {
    const v: *Viewer = @ptrCast(@alignCast(ud orelse return));
    v.feedback.takeShot(v);
}

pub fn openComposer(self: *ViewerFeedback, v: *Viewer) void {
    const root = self.root orelse return;
    const band = self.band orelse return;
    self.open = true;
    self.close_gen +%= 1;
    wk.gtk_widget_set_visible(band, 1);
    // Minted here so the footer link names a concrete folder from the moment
    // the composer appears (T3553); the folder is made on the link's click or
    // the send.
    if (self.stem_len == 0) {
        const stem = report.makeStem(
            &self.stem_buf,
            @intCast(@max(0, std.time.timestamp())),
            std.crypto.random.int(u24),
        );
        self.stem_len = stem.len;
    }
    // A "Filed ..." from the last report is not true of this one: the footer
    // goes back to the draft's link.
    self.setStatus("");
    if (self.view == null) self.createView(v) else self.focusComposer();
    log.info("viewer feedback: composer open worktree={s} chars={d} stem={s}", .{ root, self.text.items.len, self.draftStem() orelse "-" });
}

pub fn closeComposer(self: *ViewerFeedback, v: *Viewer) void {
    if (!self.open) return;
    self.hideComposer();
    // The caret goes back to the page the report was about.
    _ = wk.gtk_widget_grab_focus(wk.asWidget(v.view));
    log.info("viewer feedback: composer closed chars={d}", .{self.text.items.len});
}

/// Close without touching focus: the pane walked somewhere with no worktree.
fn hideComposer(self: *ViewerFeedback) void {
    self.open = false;
    self.close_gen +%= 1;
    if (self.band) |b| wk.gtk_widget_set_visible(b, 0);
    self.destroyView();
}

fn createView(self: *ViewerFeedback, v: *Viewer) void {
    const slot = self.slot orelse return;
    // The composer is a web view too: no web process through a refused
    // AppImage link (T3800).
    if (!appimage_webkit.readyForWebKit("viewer feedback composer")) {
        // No empty band where the composer would have been.
        self.hideComposer();
        return;
    }
    const w = wk.webkit_web_view_new();
    const cv = wk.asWebView(w);
    const m = wk.webkit_web_view_get_user_content_manager(cv);
    const script = wk.webkit_user_script_new(host.shim_js, wk.inject_top_frame, wk.inject_at_document_start, null, null);
    wk.webkit_user_content_manager_add_script(m, script);
    wk.webkit_user_script_unref(script);
    if (wk.webkit_user_content_manager_register_script_message_handler(m, host.handler_name, null) == 0) {
        log.warn("viewer feedback: could not register the {s} handler; the composer cannot report", .{host.handler_name});
    }
    _ = wk.g_object_ref(m);
    self.ucm = m;
    self.message_handler = wk.g_signal_connect_data(
        m,
        "script-message-received::" ++ host.handler_name,
        @ptrCast(&onComposerMessage),
        v,
        null,
        0,
    );
    wk.gtk_widget_set_hexpand(w, 1);
    wk.gtk_widget_set_size_request(w, -1, host.boxHeight(self.lines, line_px, 0));
    wk.gtk_box_append(slot, w);
    self.view = w;
    self.ready = false;
    // The page's colours follow the style while it is up (T3552).
    if (self.style_handler == 0) {
        self.style_handler = wk.g_signal_connect_data(
            wk.adw_style_manager_get_default(),
            "notify::dark",
            @ptrCast(&onStyleDark),
            v,
            null,
            0,
        );
    }

    const html = page.documentAlloc(alloc) catch return;
    defer alloc.free(html);
    const z = alloc.dupeZ(u8, html) catch return;
    defer alloc.free(z);
    wk.webkit_web_view_load_html(cv, z.ptr, null);
    _ = wk.gtk_widget_grab_focus(w);
}

fn destroyView(self: *ViewerFeedback) void {
    if (self.ucm) |m| {
        if (self.message_handler != 0) wk.g_signal_handler_disconnect(m, self.message_handler);
        wk.webkit_user_content_manager_unregister_script_message_handler(m, host.handler_name, null);
        wk.g_object_unref(m);
    }
    self.ucm = null;
    self.message_handler = 0;
    self.disconnectStyle();
    if (self.view) |w| if (self.slot) |s| wk.gtk_box_remove(s, w);
    self.view = null;
    self.ready = false;
}

/// Deliver one JSON message down to the page.
fn post(self: *ViewerFeedback, json: []const u8) void {
    const w = self.view orelse return;
    const script = host.deliverScript(alloc, json) catch return;
    defer alloc.free(script);
    wk.webkit_web_view_evaluate_javascript(wk.asWebView(w), script.ptr, @intCast(script.len), null, null, null, null, null);
}

fn disconnectStyle(self: *ViewerFeedback) void {
    if (self.style_handler != 0) wk.g_signal_handler_disconnect(wk.adw_style_manager_get_default(), self.style_handler);
    self.style_handler = 0;
}

/// The style flipped (the desktop's preference, or `window-theme`): re-dress
/// the open page rather than leave a light pill in a dark pane.
fn onStyleDark(_: *wk.AdwStyleManager, _: ?*anyopaque, ud: ?*anyopaque) callconv(.c) void {
    const v: *Viewer = @ptrCast(@alignCast(ud orelse return));
    const self = &v.feedback;
    if (self.view == null or !self.ready) return;
    self.pushVars();
}

/// A theme's named colour, or null when the theme does not define it.
fn themeColor(widget: *wk.GtkWidget, name: [*:0]const u8) ?wk.GdkRGBA {
    var c: wk.GdkRGBA = undefined;
    if (wk.gtk_style_context_lookup_color(wk.gtk_widget_get_style_context(widget), name, &c) == 0) return null;
    return c;
}

/// The palette for the style right now: the style manager's dark flag, the
/// theme's card composited onto its window, and its accent.
fn currentPalette(self: *const ViewerFeedback) palette.Palette {
    const dark = wk.adw_style_manager_get_dark(wk.adw_style_manager_get_default()) != 0;
    var card: ?palette.Rgb = null;
    var accent: ?palette.Rgb = null;
    if (self.band) |b| {
        const under_default = if (dark) palette.Rgb{ .r = 0x24, .g = 0x24, .b = 0x24 } else palette.Rgb{ .r = 0xfa, .g = 0xfa, .b = 0xfa };
        const under = if (themeColor(b, "window_bg_color")) |w| palette.composite(w.red, w.green, w.blue, 1, under_default) else under_default;
        if (themeColor(b, "card_bg_color")) |c| card = palette.composite(c.red, c.green, c.blue, c.alpha, under);
        if (themeColor(b, "accent_bg_color")) |a| accent = palette.composite(a.red, a.green, a.blue, 1, under);
    }
    return palette.derive(dark, card, accent);
}

fn pushVars(self: *ViewerFeedback) void {
    const p = self.currentPalette();
    var fg: [7]u8 = undefined;
    var bg: [7]u8 = undefined;
    var ph: [7]u8 = undefined;
    var sel: [7]u8 = undefined;
    var qbg: [7]u8 = undefined;
    var qac: [7]u8 = undefined;
    var ink: [7]u8 = undefined;
    var edge: [7]u8 = undefined;
    const vars: page.Vars = .{
        .face = "Cantarell, \"Noto Sans\", \"DejaVu Sans\"",
        .font_px = font_px,
        .line_px = line_px,
        .fg = palette.hex(&fg, p.fg),
        .bg = palette.hex(&bg, p.bg),
        .placeholder = palette.hex(&ph, p.placeholder),
        .selection = palette.hex(&sel, p.selection),
        .placeholder_text = "Describe what you see. Ctrl+Enter sends.",
        .quote_bg = palette.hex(&qbg, p.quote_bg),
        .quote_accent = palette.hex(&qac, p.quote_accent),
        .quote_indent_px = 12,
        .quote_bar_px = 3,
        .quote_bar_x_px = 2,
        .image_pad_px = 2,
        .image_radius_px = 4,
        .image_ink = palette.hex(&ink, p.image_ink),
        .image_edge = palette.hex(&edge, p.image_edge),
        // A paste over the store's cap is refused at the page, not
        // base64-ed across the channel to be refused here.
        .image_max_bytes = feedback_images.max_image_bytes,
    };
    self.palette_dark = p.dark;
    @memcpy(&self.palette_bg, &bg);
    self.palette_pushes += 1;
    log.info("viewer feedback: composer palette style={s} bg={s} fg={s}", .{ if (p.dark) "dark" else "light", &bg, &fg });
    const json = vars.json(alloc) catch return;
    defer alloc.free(json);
    self.post(json);
}

/// Make the page equal the pane's buffer - the only native write there is.
/// The quote spans go down with it, so the page rebuilds each block with its
/// id (T935); `undo` marks a seed that is ONE edit (a quote going in), which
/// the page journals so Ctrl+Z takes it back out (T983).
fn pushSeed(self: *ViewerFeedback, undo: bool) void {
    self.seed_gen +%= 1;
    const quotes = quoting.seedSpans(alloc, self.text.items, self.spans.items, self.quotes.entries.items) catch &.{};
    defer if (quotes.len != 0) alloc.free(quotes);
    // ...and the live image chips, so each is rebuilt as one atomic node
    // (T936) rather than eleven characters a Backspace could split.
    const chips = shot.seedImageSpans(alloc, self.text.items, &self.images) catch &.{};
    defer if (chips.len != 0) alloc.free(chips);
    const json = page.seedJson(alloc, self.text.items, self.caret, self.seed_gen, quotes, chips, undo) catch return;
    defer alloc.free(json);
    self.post(json);
}

fn focusComposer(self: *ViewerFeedback) void {
    const w = self.view orelse return;
    _ = wk.gtk_widget_grab_focus(w);
    if (self.ready) self.post(page.focus_json);
}

/// The page's Quote button (T3545; win32 `ViewerPane.acceptQuote`, Mac
/// `handleQuoteMessage`): register the passage with its referential context,
/// put it into the composer at the caret as its own block, and open the
/// composer - the user pressed Quote to say something about the passage, and
/// a quote filed into a composer they cannot see is one they do not know they
/// made. A pane in no working tree has nowhere to file, so the quote is
/// dropped there (the toolbar's Copy still works).
pub fn acceptQuote(self: *ViewerFeedback, v: *Viewer, q: bridge.Quote) void {
    if (self.root == null) {
        log.info("viewer quote dropped: no worktree to file into", .{});
        return;
    }
    const id = self.quotes.add(alloc, q) catch |err| {
        log.warn("viewer quote not registered: {s}", .{@errorName(err)});
        return;
    };
    const index = self.quotes.entries.items.len - 1;
    const entry = self.quotes.entries.items[index];
    const s = quoting.splice(alloc, self.text.items, self.caret, self.spans.items, entry.text, index) catch return;
    defer s.deinit(alloc);
    self.text.clearRetainingCapacity();
    self.text.appendSlice(alloc, s.text) catch return;
    self.spans.clearRetainingCapacity();
    self.spans.appendSlice(alloc, s.spans) catch {};
    self.caret = s.caret_units;

    // A closed composer seeds its new page from the buffer on `ready`; an
    // open one gets the edit now, journalled so Ctrl+Z takes it back out.
    if (!self.open) {
        self.openComposer(v);
    } else if (self.ready) {
        self.pushSeed(true);
        self.focusComposer();
    }
    // The acceptance oracle: the context it recorded, which is the half a
    // "the text arrived" check would miss.
    log.info("viewer quote id={d} bytes={d} heading={s} block={s} offset={?d} live={d}", .{
        id,
        entry.text.len,
        entry.heading_id orelse "-",
        entry.block_selector orelse "-",
        entry.document_offset,
        quoting.liveCount(self.spans.items, self.quotes.entries.items),
    });
}

/// A message from the composer's page: the shim's send/close chords, or the
/// shared page's own traffic.
fn onComposerMessage(_: *wk.UserContentManager, value: *wk.JSCValue, ud: ?*anyopaque) callconv(.c) void {
    const v: *Viewer = @ptrCast(@alignCast(ud orelse return));
    const self = &v.feedback;
    const json = wk.jsc_value_to_json(value, 0) orelse return;
    defer wk.g_free(json);
    const text = std.mem.span(json);
    if (host.hostVerb(alloc, text)) |verb| {
        switch (verb) {
            .send => self.send(v),
            .close => self.closeComposer(v),
            .shot => self.takeShot(v),
        }
        return;
    }
    const parsed = page.parse(alloc, text) orelse return;
    defer parsed.deinit();
    switch (parsed.message) {
        .ready => {
            // A fresh page - or one that reloaded itself - heals from the
            // pane's buffer.
            self.ready = true;
            self.pushVars();
            self.pushSeed(false);
            if (self.open) self.focusComposer();
        },
        .state => |st| self.adoptState(st),
        .image => |im| {
            // A paste or a drop the page already decoded to PNG; one it could
            // not hand over says why rather than vanishing.
            if (im.png) |png| {
                _ = self.attachImage(v, png, "paste");
            } else {
                log.warn("viewer feedback: image refused by the page: {s} bytes={d}", .{ @tagName(im.problem), im.bytes });
                self.setStatus(switch (im.problem) {
                    .too_large => "That image is too large to attach",
                    else => "That is not an image this can attach",
                });
            }
        },
        .focus, .journal => {},
    }
}

/// Keep the page's snapshot - unless it was measured before the latest seed.
fn adoptState(self: *ViewerFeedback, st: page.State) void {
    if (st.gen != self.seed_gen) return;
    self.text.clearRetainingCapacity();
    self.text.appendSlice(alloc, st.text) catch {};
    self.caret = if (st.caret) |c| @intCast(c) else -1;
    // ...then where its quote blocks are, against the text just written. A
    // snapshot reporting none leaves none: the user deleted them.
    self.spans.clearRetainingCapacity();
    if (st.quotes.len != 0) {
        if (quoting.adoptSpans(alloc, self.text.items, st.quotes, &self.quotes)) |got| {
            defer alloc.free(got);
            self.spans.appendSlice(alloc, got) catch {};
        } else |_| {}
    }
    if (st.lines != self.lines) {
        self.lines = st.lines;
        if (self.view) |w| wk.gtk_widget_set_size_request(w, -1, host.boxHeight(self.lines, line_px, 0));
    }
    // The strip follows the text: a chip deleted is a tile gone, and the tile
    // whose chip holds the caret is the ringed one.
    self.selected = shot.chipAtCaret(alloc, self.text.items, self.caret, &self.images) orelse self.selected;
    self.refreshStrip(null);
}

// ---- pictures (T3546) -----------------------------------------------------

/// The `+` button and Ctrl+Shift+S: a picture of the pane's page from the
/// app's own render (Wayland has no global capture), attached at the caret.
pub fn takeShot(self: *ViewerFeedback, v: *Viewer) void {
    if (!self.open) return;
    const bytes = pane_snapshot.png(wk.asWidget(v.view)) orelse {
        self.setStatus("Could not take a screenshot");
        log.warn("viewer feedback: screenshot failed", .{});
        return;
    };
    defer wk.g_bytes_unref(bytes);
    var len: usize = 0;
    const data = wk.g_bytes_get_data(bytes, &len) orelse return;
    const png = data[0..len];
    if (feedback_images.pngSize(png)) |s| self.last_shot = .{ s.width, s.height };
    if (self.attachImage(v, png, "screenshot")) self.shots += 1;
}

/// Store one PNG and put its `[Image #N]` chip at the caret. False when the
/// picture could not be taken; the footer says why.
fn attachImage(self: *ViewerFeedback, v: *Viewer, png: []const u8, how: []const u8) bool {
    const number = self.images.add(alloc, png) catch |err| {
        log.warn("viewer feedback: image rejected: {s}", .{@errorName(err)});
        self.setStatus(switch (err) {
            error.TooLarge, error.Full => "That image is too large to attach",
            else => "That is not an image this can attach",
        });
        return false;
    };
    const a = shot.attach(alloc, self.text.items, self.caret, self.spans.items, number) catch return false;
    defer a.deinit(alloc);
    self.text.clearRetainingCapacity();
    self.text.appendSlice(alloc, a.text) catch return false;
    self.spans.clearRetainingCapacity();
    self.spans.appendSlice(alloc, a.spans) catch {};
    self.caret = a.caret_units;
    self.selected = number;

    // One journalled edit, so Ctrl+Z takes the chip back out - and the
    // picture leaves the report with it, because the report is derived from
    // the text. A closed composer seeds it on `ready`.
    if (!self.open) {
        self.openComposer(v);
    } else if (self.ready) {
        self.pushSeed(true);
        self.focusComposer();
    }
    self.refreshStrip(number);
    const size = feedback_images.pngSize(png);
    var nbuf: [128]u8 = undefined;
    const live = self.liveNumbers(&nbuf);
    log.info("viewer feedback: image=#{d} via={s} bytes={d} size={d}x{d} live={s}", .{
        number,
        how,
        png.len,
        if (size) |s| s.width else 0,
        if (size) |s| s.height else 0,
        live,
    });
    return true;
}

/// The live chip numbers as `1,3`, or `-`.
fn liveNumbers(self: *const ViewerFeedback, buf: []u8) []const u8 {
    const nums = self.images.carousel(alloc, self.text.items) catch return "-";
    defer alloc.free(nums);
    return shot.numbersText(buf, nums);
}

/// Make the strip show the live chips, in text order. The tiles are rebuilt
/// only when that list changed; `reveal` scrolls a tile into view (the
/// picture that just arrived).
fn refreshStrip(self: *ViewerFeedback, reveal: ?u32) void {
    const row = self.strip_row orelse return;
    const strip = self.strip orelse return;
    const nums = self.images.carousel(alloc, self.text.items) catch return;
    defer alloc.free(nums);

    if (!std.mem.eql(u32, nums, self.tile_numbers.items)) {
        for (self.tiles.items) |t| wk.gtk_box_remove(row, t);
        self.tiles.clearRetainingCapacity();
        self.tile_numbers.clearRetainingCapacity();
        for (nums) |n| {
            const idx = self.images.find(n) orelse continue;
            const tile = self.makeTile(n, self.images.entries.items[idx]) orelse continue;
            wk.gtk_box_append(row, tile);
            self.tiles.append(alloc, tile) catch break;
            self.tile_numbers.append(alloc, n) catch {
                _ = self.tiles.pop();
                wk.gtk_box_remove(row, tile);
                break;
            };
        }
        wk.gtk_widget_set_visible(strip, @intFromBool(self.tiles.items.len != 0));
        var nbuf: [128]u8 = undefined;
        log.info("viewer feedback: carousel tiles={d} images={s}", .{
            self.tiles.items.len,
            shot.numbersText(&nbuf, self.tile_numbers.items),
        });
    }
    if (self.selected) |s| if (std.mem.indexOfScalar(u32, self.tile_numbers.items, s) == null) {
        self.selected = null;
    };
    for (self.tiles.items, self.tile_numbers.items) |t, n| {
        if (self.selected != null and self.selected.? == n)
            wk.gtk_widget_add_css_class(t, "suggested-action")
        else
            wk.gtk_widget_remove_css_class(t, "suggested-action");
    }
    if (reveal) |n| if (self.tileWidget(n)) |t| {
        if (wk.gtk_scrolled_window_get_child(strip)) |vp| wk.gtk_viewport_scroll_to(vp, t, null);
    };
}

/// One tile: the picture fitted into the thumbnail box over its `#N`.
fn makeTile(self: *ViewerFeedback, n: u32, e: feedback_images.Entry) ?*wk.GtkWidget {
    const bytes = wk.g_bytes_new(e.png.ptr, e.png.len);
    defer wk.g_bytes_unref(bytes);
    var err: ?*wk.GError = null;
    const texture = wk.gdk_texture_new_from_bytes(bytes, &err) orelse {
        if (err) |x| wk.g_error_free(x);
        log.warn("viewer feedback: image #{d} would not decode for its thumbnail", .{n});
        return null;
    };
    defer wk.g_object_unref(texture);
    const size = shot.thumbSize(e.pixel_width orelse 0, e.pixel_height orelse 0);
    const pic = wk.gtk_picture_new_for_paintable(texture);
    wk.gtk_picture_set_content_fit(pic, wk.content_fit_contain);
    wk.gtk_picture_set_can_shrink(pic, 1);
    wk.gtk_widget_set_size_request(pic, size.w, size.h);
    var lbuf: [24]u8 = undefined;
    const caption = std.fmt.bufPrintZ(&lbuf, "#{d}", .{n}) catch "#";
    const label = wk.gtk_label_new(caption.ptr);
    wk.gtk_widget_add_css_class(label, "caption");
    const col = wk.gtk_box_new(wk.orientation_vertical, 2);
    wk.gtk_box_append(col, pic);
    wk.gtk_box_append(col, label);

    const b = wk.gtk_button_new();
    wk.gtk_widget_add_css_class(b, "flat");
    wk.gtk_widget_set_focus_on_click(b, 0);
    wk.gtk_button_set_child(b, col);
    var tbuf: [32]u8 = undefined;
    const tip = std.fmt.bufPrintZ(&tbuf, "Image #{d}", .{n}) catch "Image";
    wk.gtk_widget_set_tooltip_text(b, tip.ptr);
    wk.g_object_set_data(b, tile_key, @ptrFromInt(@as(usize, n)));
    const v: *Viewer = @alignCast(@fieldParentPtr("feedback", self));
    _ = wk.g_signal_connect_data(b, "clicked", @ptrCast(&onTileClicked), v, null, 0);
    return b;
}

/// The object-data key a tile carries its image number under.
const tile_key = "ghoztty-image";

/// A click on a tile selects its chip in the composer, whole (the page's
/// `pick`), and rings the tile - Mac's "clicking a thumbnail scrolls to its
/// chip".
fn onTileClicked(b: *wk.GtkWidget, ud: ?*anyopaque) callconv(.c) void {
    const v: *Viewer = @ptrCast(@alignCast(ud orelse return));
    const self = &v.feedback;
    const n: u32 = @intCast(@intFromPtr(wk.g_object_get_data(b, tile_key) orelse return));
    self.selected = n;
    self.refreshStrip(null);
    if (self.ready) {
        const json = page.pickJson(alloc, n) catch return;
        defer alloc.free(json);
        self.post(json);
        self.focusComposer();
    }
    log.info("viewer feedback: thumb #{d} picked", .{n});
}

fn setStatus(self: *ViewerFeedback, text: []const u8) void {
    if (self.status_text) |t| alloc.free(t);
    self.status_text = alloc.dupeZ(u8, text) catch null;
    if (self.status) |l| wk.gtk_label_set_text(l, if (self.status_text) |t| t.ptr else "");
    self.refreshFooter();
}

/// The footer shows the status line when there is one, else the draft's
/// folder link (Mac's `switch model.status`).
fn refreshFooter(self: *ViewerFeedback) void {
    const has_status = if (self.status_text) |t| t.len != 0 else false;
    if (self.status) |l| wk.gtk_widget_set_visible(l, @intFromBool(has_status));
    const b = self.link_button orelse return;
    var buf: [std.fs.max_path_bytes]u8 = undefined;
    const text: ?[]const u8 = if (has_status) null else self.linkText(&buf);
    if (text) |t| {
        var zbuf: [std.fs.max_path_bytes + 1]u8 = undefined;
        const z = std.fmt.bufPrintZ(&zbuf, "{s}", .{t}) catch "";
        if (self.link_label) |l| wk.gtk_label_set_text(l, z.ptr);
    }
    wk.gtk_widget_set_visible(b, @intFromBool(text != null));
}

/// `<worktree name>/temp/feedback/.staging/<stem>`, or null with no draft or
/// no worktree - the two states with nothing to link to.
fn linkText(self: *const ViewerFeedback, buf: []u8) ?[]const u8 {
    const stem = self.draftStem() orelse return null;
    const root = self.root orelse return null;
    return host.stagingLinkText(buf, rules.worktreeName(root), stem);
}

/// The draft's staging-folder name, or null when no draft is in progress.
pub fn draftStem(self: *const ViewerFeedback) ?[]const u8 {
    if (self.stem_len == 0) return null;
    return self.stem_buf[0..self.stem_len];
}

pub fn linkButtonWidget(self: *const ViewerFeedback) ?*wk.GtkWidget {
    return self.link_button;
}

fn onLinkClicked(_: *wk.GtkWidget, ud: ?*anyopaque) callconv(.c) void {
    const v: *Viewer = @ptrCast(@alignCast(ud orelse return));
    v.feedback.revealDraft(v);
}

/// Open the draft's folder in the file manager, materializing it first - the
/// draft's pictures plus a work-in-progress `report.json` - so it never opens
/// empty or stale (T3553, Mac's `revealFeedbackStagingFolder`, win32 T645).
/// The point is not only seeing where the report lands: files the user drops
/// in ride along, because the send publishes the folder whole.
///
/// The staged `report.json` carries no branch/commit and no page selection:
/// those cost two git spawns and a script round trip, and this runs on the UI
/// thread. The published report gets them from the send.
pub fn revealDraft(self: *ViewerFeedback, v: *Viewer) void {
    const root = self.root orelse return;
    const stem = self.draftStem() orelse return;
    var arena = std.heap.ArenaAllocator.init(alloc);
    defer arena.deinit();
    const aa = arena.allocator();
    const parts = self.draftParts(v, aa, root, null) catch {
        self.setStatus("Could not open this draft's folder");
        return;
    };
    const folder = report.stage(
        aa,
        parts.ctx,
        parts.body,
        parts.quotes,
        parts.images,
        stem,
        @intCast(@max(0, std.time.timestamp())),
    ) catch |err| {
        log.warn("viewer feedback: staging failed err={}", .{err});
        self.setStatus("Could not open this draft's folder");
        return;
    };
    self.reveals += 1;
    if (self.staged) |f| alloc.free(f);
    self.staged = alloc.dupe(u8, folder) catch null;
    log.info("viewer feedback: reveal stem={s} folder={s}", .{ stem, folder });
    Viewer.openWithAppFrom(alloc, self.link_button orelse wk.asWidget(v.view), folder);
}

// ---- sending ---------------------------------------------------------------

/// Ctrl+Enter or the send button. Reads the page's selection first (what the
/// user was pointing at), then files off the UI thread.
pub fn send(self: *ViewerFeedback, v: *Viewer) void {
    if (self.sending) return;
    if (self.root == null) return;
    if (!host.hasContent(self.text.items)) {
        self.setStatus("Nothing to send yet");
        return;
    }
    const link = self.ensureLink(v) orelse return;
    link.ref();
    self.sending = true;
    wk.webkit_web_view_evaluate_javascript(v.view, selection_js, selection_js.len, null, null, null, &onSelection, link);
}

fn onSelection(source: ?*wk.GObject, result: *wk.GAsyncResult, ud: ?*anyopaque) callconv(.c) void {
    const link: *Link = @ptrCast(@alignCast(ud orelse return));
    defer link.unref();
    var err: ?*wk.GError = null;
    const value = if (source) |s| wk.webkit_web_view_evaluate_javascript_finish(@ptrCast(s), result, &err) else null;
    if (err) |e| wk.g_error_free(e);
    var raw: ?[*:0]u8 = null;
    if (value) |val| {
        raw = wk.jsc_value_to_string(val);
        wk.g_object_unref(val);
    }
    defer if (raw) |r| wk.g_free(r);
    var selection: ?[]const u8 = null;
    if (raw) |r| {
        const s = std.mem.span(r);
        if (std.mem.trim(u8, s, " \t\r\n").len != 0) selection = s;
    }
    const v = link.viewer orelse return;
    v.feedback.beginSend(v, selection);
}

/// One filing, owned by the worker until it posts, then by the idle.
const SendJob = struct {
    arena: std.heap.ArenaAllocator,
    link: *Link,
    ctx: report.Context = undefined,
    body: []const u8 = "",
    quotes: []report.Quote = &.{},
    images: []report.Image = &.{},
    epoch: u64,
    suffix: u24,
    ok: bool = false,
    folder: []const u8 = "",
    stem: []const u8 = "",
    /// The composer's draft folder (T3553); null mints a fresh one.
    draft_stem: ?[]const u8 = null,
    err_name: []const u8 = "",

    fn destroy(self: *SendJob) void {
        self.link.unref();
        self.arena.deinit();
        alloc.destroy(self);
    }
};

fn beginSend(self: *ViewerFeedback, v: *Viewer, selection: ?[]const u8) void {
    const root = self.root orelse {
        self.sending = false;
        return;
    };
    const link = self.link orelse {
        self.sending = false;
        return;
    };
    const job = alloc.create(SendJob) catch {
        self.sending = false;
        return;
    };
    link.ref();
    job.* = .{
        .arena = .init(alloc),
        .link = link,
        .epoch = @intCast(@max(0, std.time.timestamp())),
        .suffix = std.crypto.random.int(u24),
    };
    self.fillJob(v, job, root, selection) catch {
        job.destroy();
        self.sending = false;
        self.setStatus("Could not file: out of memory");
        return;
    };
    const t = std.Thread.spawn(.{}, sendWork, .{job}) catch |err| {
        log.warn("viewer feedback: cannot start the send err={}", .{err});
        job.destroy();
        self.sending = false;
        self.setStatus("Could not file: no thread");
        return;
    };
    t.detach();
    self.setStatus("Sending...");
}

fn fillJob(self: *ViewerFeedback, v: *Viewer, job: *SendJob, root: []const u8, selection: ?[]const u8) !void {
    const aa = job.arena.allocator();
    const parts = try self.draftParts(v, aa, root, selection);
    job.ctx = parts.ctx;
    job.body = parts.body;
    job.quotes = parts.quotes;
    job.images = parts.images;
    // The send publishes the draft's own folder (T3553), so whatever the
    // user dropped into it through the footer link rides along.
    if (self.draftStem()) |s| job.draft_stem = try aa.dupe(u8, s);
}

/// What the composer holds right now, rendered the way a report wants it -
/// shared by the send and by the draft folder's staging write, so the folder
/// the user opens holds the report the send would file (win32's
/// `feedbackSnapshot`). Everything is copied into `aa`.
const DraftParts = struct {
    ctx: report.Context,
    body: []const u8,
    quotes: []report.Quote,
    images: []report.Image,
};

fn draftParts(self: *ViewerFeedback, v: *Viewer, aa: Allocator, root: []const u8, selection: ?[]const u8) !DraftParts {
    const loc: []const u8 = v.current;
    const kind = host.kindFor(loc, content.modeFor(loc) == .image);
    const file = host.filePath(loc);
    var vbuf: [32]u8 = undefined;
    const vw = wk.asWidget(v.view);
    const viewport = host.viewportText(&vbuf, wk.gtk_widget_get_width(vw), wk.gtk_widget_get_height(vw));
    // A web page's own title; for a file, its name - the bundled template's
    // title is ours, not the document's.
    const title: ?[]const u8 = if (file) |f|
        std.fs.path.basename(f)
    else if (wk.webkit_web_view_get_title(v.view)) |t| std.mem.span(t) else null;
    const root_d = try aa.dupe(u8, root);
    var ctx: report.Context = .{
        .location = try aa.dupe(u8, loc),
        .kind = kind.text(),
        .file_path = if (file) |f| try aa.dupe(u8, f) else null,
        .page_title = if (title) |t| (if (t.len != 0) try aa.dupe(u8, t) else null) else null,
        // An image report carries no selection - the kind promises that.
        .selection = if (kind != .image) (if (selection) |s| try aa.dupe(u8, s) else null) else null,
        .pane_id = if (v.pane_id) |p| try aa.dupe(u8, p) else null,
        .viewport = if (viewport) |s| try aa.dupe(u8, s) else null,
        .worktree_path = root_d,
        .worktree_name = rules.worktreeName(root_d),
        .app_version = build_config.version_string,
    };
    if (ctx.file_path) |p| {
        const buf = try aa.alloc(u8, p.len);
        ctx.relative_path = report.relativePath(buf, p, root_d);
    }
    // Each live quote renders as a markdown blockquote in the body, and
    // carries its referential context in `quotes` (T3545).
    // ...and each live chip as an image link to its file in the folder, the
    // PNGs copied into the job (T3546).
    const imgs = try shot.reportImages(aa, self.text.items, &self.images);
    return .{
        .ctx = ctx,
        .images = imgs.images,
        .body = try shot.renderBody(aa, self.text.items, self.spans.items, imgs.numbers),
        .quotes = try quoting.reportQuotes(aa, self.text.items, self.spans.items, self.quotes.entries.items),
    };
}

/// ON THE WORKER: the revision as of NOW (a branch switched under an
/// all-day pane is the one the report must name), then the staged folder and
/// its one atomic rename into the queue.
fn sendWork(job: *SendJob) void {
    const aa = job.arena.allocator();
    job.ctx.branch = revision(aa, job.ctx.worktree_path, .branch);
    job.ctx.commit = revision(aa, job.ctx.worktree_path, .commit);
    // `sourceLine`: search the file for each passage, at send time.
    if (job.quotes.len != 0) if (job.ctx.file_path) |path| {
        if (std.fs.cwd().readFileAlloc(aa, path, quoting.source_cap)) |source| {
            quoting.resolveSourceLines(aa, source, job.quotes);
        } else |err| log.debug("viewer feedback: source read failed path={s} err={}", .{ path, err });
    };
    if (report.write(aa, job.ctx, job.body, job.quotes, job.images, job.epoch, job.suffix, job.draft_stem)) |w| {
        job.ok = true;
        job.folder = w.folder;
        job.stem = w.stem;
    } else |err| {
        job.err_name = @errorName(err);
    }
    _ = wk.g_idle_add(&onSent, job);
}

const Which = enum { branch, commit };

/// One `git rev-parse` against the worktree root. Null for every state that
/// is not an answer (no git, a detached HEAD, an unborn repo). BLOCKING.
fn revision(aa: Allocator, root: []const u8, which: Which) ?[]const u8 {
    for (0..rules.git_paths.len) |i| {
        var buf: [512]u8 = undefined;
        const out = switch (which) {
            .branch => blk: {
                const argv = rules.branchArgv(i, root);
                break :blk git_run.capture(alloc, &argv, &buf);
            },
            .commit => blk: {
                const argv = rules.commitArgv(i, root);
                break :blk git_run.capture(alloc, &argv, &buf);
            },
        } orelse continue;
        const parsed = switch (which) {
            .branch => rules.parseBranch(out),
            .commit => rules.parseCommit(out),
        } orelse return null;
        return aa.dupe(u8, parsed) catch null;
    }
    return null;
}

/// ON THE UI LOOP: the filing landed, or did not.
fn onSent(data: ?*anyopaque) callconv(.c) c_int {
    const job: *SendJob = @ptrCast(@alignCast(data orelse return 0));
    defer job.destroy();
    const v = job.link.viewer orelse return 0;
    const self = &v.feedback;
    self.sending = false;
    if (!job.ok) {
        // The text stays: a failed send is one the next press retries.
        var buf: [160]u8 = undefined;
        self.setStatus(std.fmt.bufPrint(&buf, "Could not file: {s}", .{job.err_name}) catch "Could not file");
        log.warn("viewer feedback: send failed err={s}", .{job.err_name});
        return 0;
    }
    self.sends += 1;
    if (self.filed) |f| alloc.free(f);
    self.filed = alloc.dupe(u8, job.folder) catch null;
    log.info("viewer feedback: filed {s}", .{job.folder});
    // The composer clears behind a filed report...
    self.text.clearRetainingCapacity();
    self.caret = -1;
    self.spans.clearRetainingCapacity();
    // The pictures went with the report; the next one starts at #1.
    self.images.deinit(alloc);
    // The draft folder was RENAMED into the queue, so the stem now names a
    // filed report; the next composer opens a new draft (T3553).
    self.stem_len = 0;
    self.selected = null;
    self.refreshStrip(null);
    if (self.ready) self.pushSeed(false);
    var buf: [256]u8 = undefined;
    self.setStatus(host.filedText(&buf, job.stem));
    // ...shows the confirmation, then closes - unless the user has since
    // closed and reopened it, which is a new composer.
    if (!self.open) return 0;
    const t = alloc.create(CloseTimer) catch return 0;
    job.link.ref();
    t.* = .{ .link = job.link, .gen = self.close_gen };
    _ = wk.g_timeout_add(filed_close_ms, &onFiledTimeout, t);
    return 0;
}

const CloseTimer = struct { link: *Link, gen: u32 };

fn onFiledTimeout(data: ?*anyopaque) callconv(.c) c_int {
    const t: *CloseTimer = @ptrCast(@alignCast(data orelse return 0));
    defer {
        t.link.unref();
        alloc.destroy(t);
    }
    const v = t.link.viewer orelse return 0;
    const self = &v.feedback;
    if (self.open and self.close_gen == t.gen and !self.sending) self.closeComposer(v);
    return 0;
}

/// The steps seam's `composer` line; the text is escaped onto one line.
pub fn describeComposer(self: *const ViewerFeedback, buf: []u8) []const u8 {
    var tbuf: [1024]u8 = undefined;
    var n: usize = 0;
    for (self.text.items) |c| {
        var one: [1]u8 = .{c};
        const esc: []const u8 = switch (c) {
            '\n' => "\\n",
            '\\' => "\\\\",
            else => &one,
        };
        if (n + esc.len > tbuf.len) break;
        @memcpy(tbuf[n..][0..esc.len], esc);
        n += esc.len;
    }
    var nbuf: [128]u8 = undefined;
    var tbuf2: [128]u8 = undefined;
    // The footer link as it is ON SCREEN: its label while the button shows.
    const link_shown = if (self.link_button) |b| wk.gtk_widget_get_visible(b) != 0 else false;
    const link_text: []const u8 = if (link_shown)
        (if (self.link_label) |l| std.mem.span(wk.gtk_label_get_text(l)) else "-")
    else
        "-";
    return std.fmt.bufPrint(buf, "open={} view={} ready={} lines={d} sending={} sends={d} quotes={d} quoted={d} images={s} tiles={s} sel={?d} shots={d} shot={d}x{d} style={s} bg={s} vars={d} stem={s} link={s} reveals={d} staged={s} filed={s} status={s} text={s}", .{
        self.open,
        self.view != null,
        self.ready,
        self.lines,
        self.sending,
        self.sends,
        quoting.liveCount(self.spans.items, self.quotes.entries.items),
        self.quotes.entries.items.len,
        self.liveNumbers(&nbuf),
        shot.numbersText(&tbuf2, self.tile_numbers.items),
        self.selected,
        self.shots,
        self.last_shot[0],
        self.last_shot[1],
        if (self.palette_dark) "dark" else "light",
        &self.palette_bg,
        self.palette_pushes,
        self.draftStem() orelse "-",
        link_text,
        self.reveals,
        if (self.staged) |f| f else "-",
        if (self.filed) |f| f else "-",
        if (self.status_text) |s| s else "-",
        tbuf[0..n],
    }) catch "composer OVERFLOW";
}
