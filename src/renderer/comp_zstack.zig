//! Where each overlay layer sits among a pane root's children (T2771).
//!
//! `IDCompositionVisual::AddVisual` only knows "at the front", "at the back"
//! and "next to that sibling", so a layer attached with an end of the order
//! lands wherever the attach ORDER puts it: the last overlay to show up won,
//! and a bell flash that started after the banner card drew under it.
//!
//! The fix is a rank per overlay and a record, per root, of what is attached
//! and in which order. A layer goes directly above the topmost attached
//! sibling whose rank is not above its own (`AddVisual(insertAbove=TRUE,
//! reference)`), or at the back when there is none, so the children are
//! always sorted by rank however they arrived. Equal ranks keep the old
//! "last one on top" behaviour among themselves.
//!
//! The ranks follow the Mac pane's ZStack (`SurfaceView.swift`, bottom to
//! top): the frozen terminal copy of a banner glide, the terminal and its
//! scroller, the banner card, the bell border, the unfocused-split dim, and -
//! from `TerminalSplitTreeView.swift`, an overlay on the whole pane view -
//! the sidebar hover tint.
//!
//! Window thread only, and pure: the visuals are opaque pointers here, so the
//! ordering is unit-tested without COM.
const std = @import("std");

pub const Obj = *anyopaque;

/// Bottom to top. `back` and `front` are the two ends `Layer.attach` has
/// always offered; the named ranks sit between them.
pub const Rank = enum(u8) {
    back = 0,
    banner_freeze = 10,
    scrollbar = 20,
    banner = 30,
    bell = 40,
    dim = 50,
    hover_tint = 60,
    front = 255,
};

/// Where `AddVisual` should put a new child: above `reference`, or - with no
/// reference - at the back of the root's children.
pub const Placement = struct {
    reference: ?Obj,

    /// `AddVisual`'s insertAbove. TRUE either way: above the reference, or
    /// "above no sibling", which the docs spell out is the back.
    pub fn insertAbove(_: Placement) i32 {
        return 1;
    }
};

pub const capacity = 16;

/// Negative control for T2771 (`comp-present.ps1` section V). Flipping it
/// attaches every overlay at the top of the stack whatever its rank, which is
/// where `.front` put each one before T2771: the last overlay to show up wins,
/// so a bell that rings in an already-dimmed pane draws over the dim.
pub const T2771_NEUTERED = false;

test "ZStack: the T2771 negative control ships clear" {
    try std.testing.expect(!T2771_NEUTERED);
}

pub const ZStack = struct {
    /// The slot generation these entries were attached on. A layer on a
    /// newer tree resets the record: the old tree's children went with it.
    generation: u64 = 0,
    len: usize = 0,
    /// Bottom to top, as the root's children actually are.
    items: [capacity]Entry = undefined,

    pub const Entry = struct { visual: Obj, rank: Rank };

    /// Where `visual` goes for `rank`, recorded as attached there. Null: the
    /// record is full, so the caller falls back to an unordered attach (and
    /// the layer is not tracked; ordering among the rest still holds).
    pub fn insert(self: *ZStack, generation: u64, visual: Obj, rank: Rank) ?Placement {
        if (generation != self.generation) {
            self.generation = generation;
            self.len = 0;
        }
        self.remove(visual);
        if (self.len == capacity) return null;
        // Topmost entry whose rank is not above ours.
        var at: usize = 0;
        var i: usize = self.len;
        if (T2771_NEUTERED) at = self.len else while (i > 0) : (i -= 1) {
            if (@intFromEnum(self.items[i - 1].rank) <= @intFromEnum(rank)) {
                at = i;
                break;
            }
        }
        const reference: ?Obj = if (at == 0) null else self.items[at - 1].visual;
        std.mem.copyBackwards(Entry, self.items[at + 1 .. self.len + 1], self.items[at..self.len]);
        self.items[at] = .{ .visual = visual, .rank = rank };
        self.len += 1;
        return .{ .reference = reference };
    }

    /// `visual` came off the root.
    pub fn remove(self: *ZStack, visual: Obj) void {
        for (self.items[0..self.len], 0..) |e, i| {
            if (e.visual != visual) continue;
            std.mem.copyForwards(Entry, self.items[i .. self.len - 1], self.items[i + 1 .. self.len]);
            self.len -= 1;
            return;
        }
    }

    /// Bottom-to-top rank names joined by ',' (the `overlay attached` log
    /// line comp-present.ps1 section V reads).
    pub fn describe(self: *const ZStack, buf: []u8) []const u8 {
        var w: std.Io.Writer = .fixed(buf);
        for (self.items[0..self.len], 0..) |e, i| {
            if (i > 0) w.writeByte(',') catch break;
            w.writeAll(@tagName(e.rank)) catch break;
        }
        return w.buffered();
    }

    /// Bottom-to-top ranks, for tests and probes.
    pub fn ranks(self: *const ZStack, out: []Rank) []Rank {
        const n = @min(out.len, self.len);
        for (self.items[0..n], 0..) |e, i| out[i] = e.rank;
        return out[0..n];
    }
};

// --- tests ------------------------------------------------------------------

fn fake(n: usize) Obj {
    return @ptrFromInt(0x1000 + n * 0x10);
}

test "ZStack: a later, lower-ranked overlay goes UNDER the earlier, higher one (T2771)" {
    var z: ZStack = .{};
    // The dim wash first, then a bell flash: the bell must sit below it.
    const dim = z.insert(1, fake(1), .dim).?;
    try std.testing.expectEqual(@as(?Obj, null), dim.reference);
    const bell = z.insert(1, fake(2), .bell).?;
    try std.testing.expectEqual(@as(?Obj, null), bell.reference); // back: below the dim
    var buf: [capacity]Rank = undefined;
    try std.testing.expectEqualSlices(Rank, &.{ .bell, .dim }, z.ranks(&buf));
}

test "ZStack: any attach order ends sorted by rank, each above its nearest lower sibling" {
    var z: ZStack = .{};
    _ = z.insert(1, fake(1), .hover_tint).?;
    _ = z.insert(1, fake(2), .scrollbar).?;
    const banner = z.insert(1, fake(3), .banner).?;
    try std.testing.expectEqual(@as(?Obj, fake(2)), banner.reference);
    _ = z.insert(1, fake(4), .dim).?;
    const bell = z.insert(1, fake(5), .bell).?;
    try std.testing.expectEqual(@as(?Obj, fake(3)), bell.reference);
    _ = z.insert(1, fake(6), .back).?;
    _ = z.insert(1, fake(7), .front).?;
    var buf: [capacity]Rank = undefined;
    try std.testing.expectEqualSlices(Rank, &.{ .back, .scrollbar, .banner, .bell, .dim, .hover_tint, .front }, z.ranks(&buf));
    var text: [256]u8 = undefined;
    try std.testing.expectEqualStrings("back,scrollbar,banner,bell,dim,hover_tint,front", z.describe(&text));
}

test "ZStack: equal ranks keep last-attached-on-top" {
    var z: ZStack = .{};
    _ = z.insert(1, fake(1), .front).?;
    const second = z.insert(1, fake(2), .front).?;
    try std.testing.expectEqual(@as(?Obj, fake(1)), second.reference);
}

test "ZStack: remove, re-attach and a new generation" {
    var z: ZStack = .{};
    _ = z.insert(1, fake(1), .scrollbar).?;
    _ = z.insert(1, fake(2), .bell).?;
    z.remove(fake(1));
    const again = z.insert(1, fake(2), .bell).?; // already there: moved, not doubled
    try std.testing.expectEqual(@as(?Obj, null), again.reference);
    try std.testing.expectEqual(@as(usize, 1), z.len);
    // A new tree: nothing from the old one is a sibling any more.
    const fresh = z.insert(2, fake(3), .dim).?;
    try std.testing.expectEqual(@as(?Obj, null), fresh.reference);
    try std.testing.expectEqual(@as(usize, 1), z.len);
    z.remove(fake(99)); // not there: no-op
    try std.testing.expectEqual(@as(usize, 1), z.len);
}

test "ZStack: a full record declines rather than misplacing" {
    var z: ZStack = .{};
    for (0..capacity) |i| _ = z.insert(1, fake(i), .bell).?;
    try std.testing.expectEqual(@as(?Placement, null), z.insert(1, fake(capacity), .dim));
    try std.testing.expectEqual(@as(i32, 1), (Placement{ .reference = null }).insertAbove());
}
