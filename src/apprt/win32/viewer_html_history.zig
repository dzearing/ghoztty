//! Which local pages a viewer pane's Back and Forward may return to, and with
//! what read access (T4674).
//!
//! A rendered `.html` file is served under a read grant: one directory, pinned
//! when the pane opens the file. When the pane goes to a website the grant is
//! dropped, because a website must never read the user's disk. The page is
//! still in the browser's history though, and its URL (`https://ghoztty-page/
//! index.html`) does not say which directory it came from - so without this
//! record a Back got a 404 instead of the page.
//!
//! The rules, all here so they are testable without a browser:
//!
//! - Only a URL the pane COMMITTED while a grant was in force is remembered,
//!   together with that grant's root. The root is never re-derived.
//! - Only a history walk re-arms a grant, and only for a remembered URL, whole
//!   (query and fragment included). A website that sends the pane to a page
//!   address - by link, script, or by redirecting a history walk - gets nothing.
//! - Until the page commits, the website is still on screen. So an armed grant
//!   answers only the page's own document and what that document asks for, and
//!   it ends with the navigation that armed it.
//!
//! Plain data: no OS imports, unit tested in the `none` lane. The WebView2 half
//! is `viewer_pane_html.zig`.

const std = @import("std");
const Allocator = std.mem.Allocator;
const NavKind = @import("viewer_content.zig").NavKind;

const Self = @This();

/// Chromium keeps 50 entries per view, so an older record than this names a
/// page no history walk can reach.
pub const max_pages = 64;

const Page = struct {
    url: []u8,
    root: []u8,

    fn init(alloc: Allocator, url: []const u8, root: []const u8) Allocator.Error!Page {
        const u = try alloc.dupe(u8, url);
        errdefer alloc.free(u);
        return .{ .url = u, .root = try alloc.dupe(u8, root) };
    }

    fn deinit(self: Page, alloc: Allocator) void {
        alloc.free(self.url);
        alloc.free(self.root);
    }
};

/// A history walk that is under way: the page it is going to, and the
/// browser's id for the navigation (null when the runtime would not say).
const Armed = struct { page: Page, id: ?u64 };

/// Oldest first; each URL once, with the root it was last shown under.
pages: std.ArrayListUnmanaged(Page) = .empty,
armed: ?Armed = null,

pub fn deinit(self: *Self, alloc: Allocator) void {
    self.disarm(alloc);
    for (self.pages.items) |p| p.deinit(alloc);
    self.pages.deinit(alloc);
    self.* = .{};
}

/// The pane committed `url` while `root` was its grant. Best effort: a page
/// that could not be remembered is one Back cannot reload, as before T4674.
pub fn remember(self: *Self, alloc: Allocator, url: []const u8, root: []const u8) void {
    const page = Page.init(alloc, url, root) catch return;
    if (self.indexOf(url)) |i| {
        self.pages.orderedRemove(i).deinit(alloc);
    } else if (self.pages.items.len >= max_pages) {
        self.pages.orderedRemove(0).deinit(alloc);
    }
    self.pages.append(alloc, page) catch page.deinit(alloc);
}

fn indexOf(self: *const Self, url: []const u8) ?usize {
    for (self.pages.items, 0..) |p, i| if (std.mem.eql(u8, p.url, url)) return i;
    return null;
}

/// A top-level navigation is starting. Ends whatever the last one armed, and
/// arms the remembered grant when this one is a history walk back onto it.
pub fn navigationStarting(
    self: *Self,
    alloc: Allocator,
    url: []const u8,
    kind: ?NavKind,
    redirected: bool,
    id: ?u64,
) void {
    self.disarm(alloc);
    if (redirected) return;
    if ((kind orelse return) != .back_or_forward) return;
    const p = self.pages.items[self.indexOf(url) orelse return];
    self.armed = .{ .page = Page.init(alloc, p.url, p.root) catch return, .id = id };
}

/// A navigation ended without loading. Only the one that armed the grant ends
/// it: pressing Back while a website loads reports that load as failed AFTER
/// the walk back has started.
pub fn navigationFailed(self: *Self, alloc: Allocator, id: ?u64) void {
    const a = self.armed orelse return;
    if (a.id == null or id == null or a.id.? == id.?) self.disarm(alloc);
}

pub fn disarm(self: *Self, alloc: Allocator) void {
    if (self.armed) |a| a.page.deinit(alloc);
    self.armed = null;
}

/// The root that answers a page-host request made while a walk is under way,
/// or null when the walk has no claim on it. `referer` is how the returning
/// document's own requests are told from the website's: they can arrive ahead
/// of the commit event, and a page cannot forge where it was sent from.
pub fn rootFor(self: *const Self, uri: []const u8, referer: ?[]const u8) ?[]const u8 {
    const a = self.armed orelse return null;
    const doc = stripFragment(a.page.url);
    if (std.mem.eql(u8, stripFragment(uri), doc)) return a.page.root;
    if (referer) |r| if (std.mem.eql(u8, stripFragment(r), doc)) return a.page.root;
    return null;
}

/// The web view committed `url`. When that is the page the walk was going to,
/// hand over its root (the caller frees it) and end the walk.
pub fn takeCommitted(self: *Self, alloc: Allocator, url: []const u8) ?[]u8 {
    const a = self.armed orelse return null;
    if (!std.mem.eql(u8, a.page.url, url)) return null;
    self.armed = null;
    alloc.free(a.page.url);
    return a.page.root;
}

fn stripFragment(url: []const u8) []const u8 {
    return url[0 .. std.mem.indexOfScalar(u8, url, '#') orelse url.len];
}

const testing = std.testing;
const index_url = "https://ghoztty-page/index.html";

test "T4674: a walk back re-arms the remembered root and hands it over at commit" {
    const alloc = testing.allocator;
    var h: Self = .{};
    defer h.deinit(alloc);
    h.remember(alloc, index_url, "C:\\site");

    h.navigationStarting(alloc, index_url, .back_or_forward, false, 7);
    // The website is still on screen: the document and what it asks for, only.
    try testing.expectEqualStrings("C:\\site", h.rootFor(index_url, null).?);
    try testing.expectEqualStrings("C:\\site", h.rootFor("https://ghoztty-page/app.css", index_url).?);
    try testing.expect(h.rootFor("https://ghoztty-page/app.css", null) == null);
    try testing.expect(h.rootFor("https://ghoztty-page/secret.js", "http://127.0.0.1/") == null);

    try testing.expect(h.takeCommitted(alloc, "http://127.0.0.1/") == null);
    const root = h.takeCommitted(alloc, index_url).?;
    defer alloc.free(root);
    try testing.expectEqualStrings("C:\\site", root);
    try testing.expect(h.armed == null);
}

test "T4674: nothing but an unredirected history walk to a remembered URL arms" {
    const alloc = testing.allocator;
    var h: Self = .{};
    defer h.deinit(alloc);
    h.remember(alloc, index_url, "C:\\site");

    const cases = [_]struct { url: []const u8, kind: ?NavKind, redirected: bool }{
        .{ .url = index_url, .kind = .new_document, .redirected = false },
        .{ .url = index_url, .kind = .reload, .redirected = false },
        .{ .url = index_url, .kind = null, .redirected = false },
        .{ .url = index_url, .kind = .back_or_forward, .redirected = true },
        .{ .url = "https://ghoztty-page/secret.html", .kind = .back_or_forward, .redirected = false },
        .{ .url = index_url ++ "?x=1", .kind = .back_or_forward, .redirected = false },
        .{ .url = index_url ++ "#x", .kind = .back_or_forward, .redirected = false },
    };
    for (cases) |c| {
        h.navigationStarting(alloc, c.url, c.kind, c.redirected, 1);
        try testing.expect(h.armed == null);
    }
}

test "T4674: an armed walk ends with its own navigation, not with another's" {
    const alloc = testing.allocator;
    var h: Self = .{};
    defer h.deinit(alloc);
    h.remember(alloc, index_url, "C:\\site");

    h.navigationStarting(alloc, index_url, .back_or_forward, false, 8);
    h.navigationFailed(alloc, 7); // the website load Back cancelled
    try testing.expect(h.armed != null);
    h.navigationFailed(alloc, 8);
    try testing.expect(h.armed == null);

    h.navigationStarting(alloc, index_url, .back_or_forward, false, 9);
    h.navigationStarting(alloc, "http://127.0.0.1/", .new_document, false, 10);
    try testing.expect(h.armed == null);
}

test "T4674: one record per URL, newest root, and a bounded list" {
    const alloc = testing.allocator;
    var h: Self = .{};
    defer h.deinit(alloc);
    h.remember(alloc, index_url, "C:\\one");
    h.remember(alloc, index_url, "C:\\two");
    try testing.expectEqual(@as(usize, 1), h.pages.items.len);
    try testing.expectEqualStrings("C:\\two", h.pages.items[0].root);

    var buf: [64]u8 = undefined;
    for (0..max_pages) |i| {
        h.remember(alloc, try std.fmt.bufPrint(&buf, "https://ghoztty-page/{d}", .{i}), "C:\\two");
    }
    try testing.expectEqual(@as(usize, max_pages), h.pages.items.len);
    try testing.expect(h.indexOf(index_url) == null); // the oldest went first
}
