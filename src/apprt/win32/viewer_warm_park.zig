//! A parked workspace that stays warm (T4636).
//!
//! The user, on a single-window switch: "I should never see repainting... we
//! should try to retain a few windows open and not rebuild them on every
//! click." Before this, parking a workspace hid each viewer page the way a
//! background tab hides it (T3035): the renderer's memory target went Low at
//! once, which lets WebView2 throw away its rastered tiles, and 30 s later the
//! page was suspended outright. Coming back then paid a wake and a full
//! re-raster of the page - the repaint the user sees.
//!
//! The policy: the `keep` most recently shown PARKED workspaces (default 3,
//! `GHOZTTY_WORKSPACE_RETAIN=<n>` to change it, 0 for the old behaviour) are
//! RETAINED. Their viewer pages still stop producing frames (`IsVisible =
//! false`, which costs nothing to undo), but are neither trimmed nor
//! suspended, so the page and its tiles are there when the workspace comes
//! back. A workspace that falls out of the set - a fourth one shown since -
//! is EVICTED: its viewers get the trim and the suspend timer they skipped.
//!
//! Memory: a retained page keeps its renderer at the Normal target instead of
//! Low. What that costs is the page's own working set (WebView2 shares the
//! browser and GPU processes across every page), so the price of the policy
//! is at most `keep` pages' worth of renderer heap over what the old path
//! held, and nothing for workspaces with no viewer. Terminal panes are not
//! touched by it: a parked terminal already keeps its grid and its swap chain.
const std = @import("std");

/// How many parked workspaces stay warm when nothing says otherwise.
pub const default_keep: usize = 3;
/// A ceiling on the override: a typo must not keep every workspace's pages
/// at full memory forever.
pub const max_keep: usize = 16;

/// `GHOZTTY_WORKSPACE_RETAIN`'s value read as a count: absent or unreadable is
/// the default, larger than `max_keep` is clamped.
pub fn keepFrom(raw: ?[]const u8) usize {
    const s = std.mem.trim(u8, raw orelse return default_keep, " \t");
    const v = std.fmt.parseUnsigned(usize, s, 10) catch return default_keep;
    return @min(v, max_keep);
}

var keep_state: ?usize = null;

/// The policy in force, read once.
pub fn keep() usize {
    if (keep_state) |k| return k;
    const raw = std.process.getEnvVarOwned(std.heap.page_allocator, "GHOZTTY_WORKSPACE_RETAIN") catch null;
    defer if (raw) |r| std.heap.page_allocator.free(r);
    const k = keepFrom(raw);
    keep_state = k;
    std.log.scoped(.viewer_warm_park).info("parked workspaces kept warm: {d} (T4636)", .{k});
    return k;
}

test "T4636: the retain count reads the override, clamps it, and defaults the rest" {
    try std.testing.expectEqual(default_keep, keepFrom(null));
    try std.testing.expectEqual(@as(usize, 0), keepFrom("0"));
    try std.testing.expectEqual(@as(usize, 5), keepFrom(" 5 "));
    try std.testing.expectEqual(max_keep, keepFrom("999"));
    try std.testing.expectEqual(default_keep, keepFrom("lots"));
    try std.testing.expectEqual(default_keep, keepFrom("-1"));
}
