//! The pane header's ... menu, as rules (T4280; Mac
//! `PaneHeaderCommands.menu`, e7db2f5264). The header's ... button and a
//! right-click anywhere on its band open this one menu, and every item runs a
//! command that already exists on THAT pane - the header adds a place to ask,
//! never a new behavior.
//!
//! Mac's order, translated item for item:
//!
//! - **Terminal:** Rename Pane..., Show/Hide Banner and Edit Banner... (or Set
//!   Banner... on a pane without one), Pane Color...
//! - Split Left / Split Up (T4572); Move Tab to Own Pane (a tabbed place only);
//!   Minimize to Blade (disabled where the pane is not at an end of its row's
//!   run); Hero Mode; Move to New Window (disabled on a window's last pane);
//!   Stash Pane (only where the window has a pane sidebar; always enabled on
//!   a tab, whose place keeps the others).
//! - **Terminal:** Copy Pane ID / Clear Scrollback. **Viewer:** Open in
//!   Browser, Reveal in File Explorer (Mac's Reveal in Finder), Copy Address.
//! - Close Pane, or Close Tab on a tabbed place.
//!
//! Each item that has an action carries it, so the window labels the row with
//! the chord the live config gives that action (`menu_label.accelTrigger`) -
//! Mac's `keyboardShortcut(for:)`. An item with no action (Pane Color, Copy
//! Pane ID, the viewer's three) shows no chord, as on Mac.
//!
//! No OS imports, so this unit-tests in every app-runtime lane; the window half
//! is `Window.openPaneHeaderMenu`.

const std = @import("std");
const input = @import("../../input.zig");

/// A command id. Non-zero, because `TrackPopupMenuEx` answers 0 for a menu
/// dismissed without a choice.
pub const Id = enum(u16) {
    rename = 1,
    toggle_banner = 2,
    banner = 3,
    color = 4,
    split_left = 5,
    split_up = 6,
    untab = 7,
    minimize = 8,
    hero = 9,
    pop_out = 10,
    stash = 11,
    copy_id = 12,
    clear = 13,
    open_browser = 14,
    reveal = 15,
    copy_address = 16,
    close = 17,
};

pub const Cmd = struct {
    id: Id,
    /// The Windows menu text: `&` marks the access key.
    title: []const u8,
    enabled: bool = true,
    /// The binding the row advertises the chord of, when it has one.
    action: ?input.Binding.Action = null,
};

pub const Item = union(enum) {
    separator,
    cmd: Cmd,
};

/// What the menu needs to know about the pane and its window.
pub const Facts = struct {
    /// What the pane is. A terminal and a viewer differ in their first and
    /// third groups (Mac `surface` vs `viewer`).
    kind: Kind,
    /// The terminal carries a banner (Show/Hide + Edit, else Set).
    has_banner: bool = false,
    /// That banner is on show under the header.
    banner_shown: bool = false,
    /// How many tabs share the pane's place (1 = no tab group).
    tabs: usize = 1,
    /// The pane is at an end of its row's run (Mac `canMinimizePane`).
    can_minimize: bool = false,
    /// Not the window's last pane (Mac `PaneMoveCoordinator.canPopOut`).
    can_pop_out: bool = false,
    /// The window has a pane sidebar to stash into (Mac `hasPaneSidebar`).
    has_sidebar: bool = true,
    /// More than one pane on show (Mac `visibleLeaves.count > 1`).
    can_stash: bool = false,
    /// Viewer: a website or an HTML file, which a browser can open
    /// (Mac `ViewerView.browserURL`).
    has_page: bool = false,
    /// Viewer: a local file behind the page (Mac `fileURL`).
    has_file: bool = false,
    /// Viewer: an address to copy (Mac `!currentURL.isEmpty`).
    has_address: bool = false,

    pub const Kind = enum { terminal, viewer };
};

/// The most rows `build` can write, separators included.
pub const max_items = 20;

/// The menu for a pane, Mac's order. Writes into `out`, returns the filled
/// prefix.
pub fn build(f: Facts, out: *[max_items]Item) []const Item {
    var n: usize = 0;
    const add = struct {
        fn cmd(o: *[max_items]Item, i: *usize, c: Cmd) void {
            o[i.*] = .{ .cmd = c };
            i.* += 1;
        }
        fn sep(o: *[max_items]Item, i: *usize) void {
            o[i.*] = .separator;
            i.* += 1;
        }
    };

    if (f.kind == .terminal) {
        add.cmd(out, &n, .{ .id = .rename, .title = "&Rename Pane\u{2026}", .action = .prompt_surface_title });
        if (f.has_banner) {
            add.cmd(out, &n, .{ .id = .toggle_banner, .title = if (f.banner_shown) "&Hide Banner" else "S&how Banner" });
            add.cmd(out, &n, .{ .id = .banner, .title = "Edit &Banner\u{2026}", .action = .prompt_surface_banner });
        } else {
            add.cmd(out, &n, .{ .id = .banner, .title = "Set &Banner\u{2026}", .action = .prompt_surface_banner });
        }
        add.cmd(out, &n, .{ .id = .color, .title = "Pane &Color\u{2026}" });
        add.sep(out, &n);
    }

    // A new pane opens before this one - left of it, or above it - and
    // pushes the row over (T4572; Mac 9bc4487641 PaneHeaderCommands).
    add.cmd(out, &n, .{ .id = .split_left, .title = "Spl&it Left", .action = .{ .new_split = .left } });
    add.cmd(out, &n, .{ .id = .split_up, .title = "Split &Up", .action = .{ .new_split = .up } });
    if (f.tabs > 1) add.cmd(out, &n, .{ .id = .untab, .title = "Move &Tab to Own Pane" });
    add.cmd(out, &n, .{ .id = .minimize, .title = "&Minimize to Blade", .enabled = f.can_minimize });
    add.cmd(out, &n, .{ .id = .hero, .title = "H&ero Mode", .action = .toggle_hero_mode });
    add.cmd(out, &n, .{ .id = .pop_out, .title = "Move to &New Window", .enabled = f.can_pop_out });
    // A tab can always go: its place keeps the others.
    if (f.has_sidebar) add.cmd(out, &n, .{
        .id = .stash,
        .title = "&Stash Pane",
        .action = .stash_pane,
        .enabled = f.tabs > 1 or f.can_stash,
    });

    add.sep(out, &n);
    switch (f.kind) {
        .terminal => {
            add.cmd(out, &n, .{ .id = .copy_id, .title = "Copy &Pane ID" });
            add.cmd(out, &n, .{ .id = .clear, .title = "C&lear Scrollback", .action = .clear_screen });
        },
        .viewer => {
            add.cmd(out, &n, .{ .id = .open_browser, .title = "&Open in Browser", .enabled = f.has_page });
            add.cmd(out, &n, .{ .id = .reveal, .title = "Reveal in File E&xplorer", .enabled = f.has_file });
            add.cmd(out, &n, .{ .id = .copy_address, .title = "Copy &Address", .enabled = f.has_address });
        },
    }

    add.sep(out, &n);
    add.cmd(out, &n, .{
        .id = .close,
        .title = if (f.tabs > 1) "Cl&ose Tab" else "Cl&ose Pane",
        .action = .close_surface,
    });
    return out[0..n];
}

/// `title`, a tab and `accel` (the formatted chord) in `buf`, or `title` alone
/// when there is no chord or it would not fit - a row never shows half a
/// chord. The tab is how a Windows menu right-aligns its accelerator column.
pub fn label(buf: []u8, title: []const u8, accel: []const u8) []const u8 {
    if (accel.len == 0) return title;
    if (title.len + 1 + accel.len > buf.len) return title;
    @memcpy(buf[0..title.len], title);
    buf[title.len] = '\t';
    @memcpy(buf[title.len + 1 ..][0..accel.len], accel);
    return buf[0 .. title.len + 1 + accel.len];
}

/// The item `id` names in `items`, or null when it is not in this menu (a
/// stale command after the menu's modal loop rebuilt the window).
pub fn find(items: []const Item, id: Id) ?Cmd {
    for (items) |it| switch (it) {
        .cmd => |c| if (c.id == id) return c,
        .separator => {},
    };
    return null;
}

// -------------------------------------------------------------------------
// Tests
// -------------------------------------------------------------------------

const testing = std.testing;

fn ids(items: []const Item, buf: []?Id) []const ?Id {
    for (items, 0..) |it, i| buf[i] = switch (it) {
        .cmd => |c| c.id,
        .separator => null,
    };
    return buf[0..items.len];
}

test "pane_header_menu: a terminal without a banner reads Mac's order, Set Banner in place of Show/Edit" {
    var out: [max_items]Item = undefined;
    const items = build(.{ .kind = .terminal, .can_pop_out = true, .can_stash = true, .can_minimize = true }, &out);
    var b: [max_items]?Id = undefined;
    try testing.expectEqualSlices(?Id, &.{
        .rename,      .banner,     .color,  null,
        .split_left, .split_up, .minimize, .hero,
        .pop_out,     .stash,      null,    .copy_id,
        .clear,       null,        .close,
    }, ids(items, &b));
    try testing.expectEqualStrings("Set &Banner\u{2026}", find(items, .banner).?.title);
    try testing.expectEqualStrings("Cl&ose Pane", find(items, .close).?.title);
    for (items) |it| switch (it) {
        .cmd => |c| try testing.expect(c.enabled),
        .separator => {},
    };
}

test "pane_header_menu: a banner adds Show/Hide before Edit Banner, worded by whether it is on show" {
    var out: [max_items]Item = undefined;
    var items = build(.{ .kind = .terminal, .has_banner = true, .banner_shown = false }, &out);
    try testing.expectEqualStrings("S&how Banner", find(items, .toggle_banner).?.title);
    try testing.expectEqualStrings("Edit &Banner\u{2026}", find(items, .banner).?.title);
    var b: [max_items]?Id = undefined;
    try testing.expectEqualSlices(?Id, &.{ .rename, .toggle_banner, .banner, .color, null }, ids(items, &b)[0..5]);
    items = build(.{ .kind = .terminal, .has_banner = true, .banner_shown = true }, &out);
    try testing.expectEqualStrings("&Hide Banner", find(items, .toggle_banner).?.title);
}

test "pane_header_menu: a viewer drops the terminal rows and offers Open in Browser / Reveal / Copy Address" {
    var out: [max_items]Item = undefined;
    const items = build(.{ .kind = .viewer, .has_page = true, .has_file = false, .has_address = true }, &out);
    var b: [max_items]?Id = undefined;
    try testing.expectEqualSlices(?Id, &.{
        .split_left, .split_up, .minimize, .hero,         .pop_out, .stash, null,
        .open_browser, .reveal,    .copy_address, null,       .close,
    }, ids(items, &b));
    try testing.expect(find(items, .open_browser).?.enabled);
    try testing.expect(!find(items, .reveal).?.enabled);
    try testing.expect(find(items, .copy_address).?.enabled);
    try testing.expect(find(items, .rename) == null);
    try testing.expect(find(items, .copy_id) == null);
}

test "pane_header_menu: the last pane cannot pop out, stash or minimize - the rows stay, grayed" {
    var out: [max_items]Item = undefined;
    const items = build(.{ .kind = .terminal }, &out);
    try testing.expect(!find(items, .pop_out).?.enabled);
    try testing.expect(!find(items, .stash).?.enabled);
    try testing.expect(!find(items, .minimize).?.enabled);
    try testing.expect(find(items, .hero).?.enabled);
}

test "pane_header_menu: a window with no pane sidebar has no Stash Pane" {
    var out: [max_items]Item = undefined;
    const items = build(.{ .kind = .terminal, .has_sidebar = false, .can_stash = true }, &out);
    try testing.expect(find(items, .stash) == null);
}

test "pane_header_menu: a tabbed place adds Move Tab to Own Pane, enables Stash, and closes a Tab" {
    var out: [max_items]Item = undefined;
    const items = build(.{ .kind = .terminal, .tabs = 3, .can_stash = false }, &out);
    var b: [max_items]?Id = undefined;
    const got = ids(items, &b);
    // Untab sits right after the splits, before Minimize (Mac).
    try testing.expectEqualSlices(?Id, &.{ .split_left, .split_up, .untab, .minimize }, got[4..8]);
    try testing.expect(find(items, .stash).?.enabled);
    try testing.expectEqualStrings("Cl&ose Tab", find(items, .close).?.title);
}

test "pane_header_menu: each row advertises the action Mac reads its chord from" {
    var out: [max_items]Item = undefined;
    const items = build(.{ .kind = .terminal, .has_banner = true }, &out);
    const Expect = struct { id: Id, action: ?input.Binding.Action };
    const cases = [_]Expect{
        .{ .id = .rename, .action = .prompt_surface_title },
        .{ .id = .toggle_banner, .action = null },
        .{ .id = .banner, .action = .prompt_surface_banner },
        .{ .id = .color, .action = null },
        .{ .id = .split_left, .action = .{ .new_split = .left } },
        .{ .id = .split_up, .action = .{ .new_split = .up } },
        .{ .id = .minimize, .action = null },
        .{ .id = .hero, .action = .toggle_hero_mode },
        .{ .id = .pop_out, .action = null },
        .{ .id = .stash, .action = .stash_pane },
        .{ .id = .copy_id, .action = null },
        .{ .id = .clear, .action = .clear_screen },
        .{ .id = .close, .action = .close_surface },
    };
    for (cases) |c| {
        const got = find(items, c.id).?.action;
        if (c.action) |want| {
            try testing.expect(got != null);
            try testing.expectEqual(want.hash(), got.?.hash());
        } else try testing.expect(got == null);
    }
}

test "pane_header_menu: label puts the chord after a tab, and never half a chord" {
    var buf: [32]u8 = undefined;
    try testing.expectEqualStrings("Split R&ight\tCtrl+Shift+O", label(&buf, "Split R&ight", "Ctrl+Shift+O"));
    try testing.expectEqualStrings("Pane &Color\u{2026}", label(&buf, "Pane &Color\u{2026}", ""));
    var tiny: [8]u8 = undefined;
    try testing.expectEqualStrings("Split R&ight", label(&tiny, "Split R&ight", "Ctrl+Shift+O"));
}

test "pane_header_menu: ids are non-zero (0 is a dismissed menu) and every build fits max_items" {
    inline for (std.meta.fields(Id)) |fld| try testing.expect(fld.value != 0);
    var out: [max_items]Item = undefined;
    // The largest menu: a tabbed terminal with a banner.
    const items = build(.{ .kind = .terminal, .has_banner = true, .tabs = 2 }, &out);
    try testing.expect(items.len <= max_items);
    try testing.expectEqual(@as(usize, 17), items.len);
}
