//! The commit-coherence oracle (T4074): does any DirectComposition commit
//! publish a composition-hosted viewer's page container and the visuals
//! riding its offset (the address band, the card mirror, the contents slide)
//! at DIFFERENT offsets?
//!
//! Every one of those visuals is written to the same pose by every writer -
//! the layout pass (`ViewerPane.placeCompPage`), the drag's preplace
//! (`preplaceCompAt`) and the drag's composition thread - so a commit that
//! carries them apart is a commit that landed between two writes of ONE
//! frame. The night-window film (2026-12-13, `divider-flicker.ps1 -Live`)
//! caught exactly that shape once a drag: the address bar a step ahead of
//! both its page and the divider bar for a single composed frame. Pixels can
//! only be read on the input desktop; this reads the writes instead, so an
//! off-desktop drag (`drag-stall.ps1`'s viewer arm) can say whether such a
//! commit happens and which committer made it.
//!
//! Off unless `GHOZTTY_COMMIT_COHERENCE=1`: every pose write and commit takes
//! a small lock while it is on.
const std = @import("std");

const log = std.log.scoped(.commit_coherence);

/// One page container and its riders, by visual address.
pub const max_pairs = 16;
pub const max_entries = 2 * max_pairs;

pub const Entry = struct {
    vis: usize,
    x: f32 = 0,
    y: f32 = 0,
    written: bool = false,
    /// Who wrote it last, for the split line.
    by: []const u8 = "",
};

pub const Split = struct {
    page: Entry,
    rider: Entry,
};

/// The pure part: pairs, last-written poses, and the check a commit runs.
pub const Ledger = struct {
    pairs: [max_pairs][2]usize = undefined,
    np: usize = 0,
    entries: [max_entries]Entry = undefined,
    ne: usize = 0,
    commits: u64 = 0,
    splits: u64 = 0,

    fn find(self: *Ledger, vis: usize) ?*Entry {
        for (self.entries[0..self.ne]) |*e| if (e.vis == vis) return e;
        return null;
    }

    fn ensure(self: *Ledger, vis: usize) ?*Entry {
        if (self.find(vis)) |e| return e;
        if (self.ne == max_entries) return null;
        self.entries[self.ne] = .{ .vis = vis };
        self.ne += 1;
        return &self.entries[self.ne - 1];
    }

    /// `rider` rides `page`'s offset. Idempotent; a rider re-paired to a
    /// new page (a host rebuilt) replaces its old pair.
    pub fn pair(self: *Ledger, page: usize, rider: usize) void {
        for (self.pairs[0..self.np]) |*p| if (p[1] == rider) {
            p[0] = page;
            _ = self.ensure(page);
            return;
        };
        if (self.np == max_pairs) return;
        if (self.ensure(page) == null or self.ensure(rider) == null) return;
        self.pairs[self.np] = .{ page, rider };
        self.np += 1;
    }

    /// Drop every pair `vis` is in (a page or rider released: its address
    /// may be reused by an unrelated visual).
    pub fn forget(self: *Ledger, vis: usize) void {
        var i: usize = 0;
        while (i < self.np) {
            if (self.pairs[i][0] == vis or self.pairs[i][1] == vis) {
                self.pairs[i] = self.pairs[self.np - 1];
                self.np -= 1;
            } else i += 1;
        }
        var j: usize = 0;
        while (j < self.ne) {
            if (!self.paired(self.entries[j].vis)) {
                self.entries[j] = self.entries[self.ne - 1];
                self.ne -= 1;
            } else j += 1;
        }
    }

    fn paired(self: *const Ledger, vis: usize) bool {
        for (self.pairs[0..self.np]) |p| if (p[0] == vis or p[1] == vis) return true;
        return false;
    }

    /// A pose write; ignored for a visual in no pair.
    pub fn wrote(self: *Ledger, vis: usize, x: f32, y: f32, by: []const u8) void {
        const e = self.find(vis) orelse return;
        e.* = .{ .vis = vis, .x = x, .y = y, .written = true, .by = by };
    }

    /// A commit went up: the first pair it carried apart, if any.
    pub fn committed(self: *Ledger) ?Split {
        self.commits +%= 1;
        var first: ?Split = null;
        for (self.pairs[0..self.np]) |p| {
            const a = self.find(p[0]) orelse continue;
            const b = self.find(p[1]) orelse continue;
            if (!a.written or !b.written) continue;
            if (@abs(a.x - b.x) <= 0.5 and @abs(a.y - b.y) <= 0.5) continue;
            self.splits +%= 1;
            if (first == null) first = .{ .page = a.*, .rider = b.* };
        }
        return first;
    }
};

var ledger: Ledger = .{};
var mu: std.Thread.Mutex = .{};

pub fn enabled() bool {
    const S = struct {
        var v: ?bool = null;
    };
    if (S.v) |v| return v;
    const raw = std.process.getEnvVarOwned(std.heap.page_allocator, "GHOZTTY_COMMIT_COHERENCE") catch {
        S.v = false;
        return false;
    };
    defer std.heap.page_allocator.free(raw);
    const v = std.mem.eql(u8, raw, "1");
    S.v = v;
    if (v) log.info("commit coherence oracle on (T4074)", .{});
    return v;
}

pub fn pair(page: usize, rider: usize) void {
    if (!enabled()) return;
    mu.lock();
    defer mu.unlock();
    ledger.pair(page, rider);
}

pub fn forget(vis: usize) void {
    if (!enabled()) return;
    mu.lock();
    defer mu.unlock();
    ledger.forget(vis);
}

pub fn wrote(vis: usize, x: f32, y: f32, by: []const u8) void {
    if (!enabled()) return;
    mu.lock();
    defer mu.unlock();
    ledger.wrote(vis, x, y, by);
}

/// A device commit succeeded, made by `who`.
pub fn committed(who: []const u8) void {
    if (!enabled()) return;
    mu.lock();
    defer mu.unlock();
    const s = ledger.committed() orelse return;
    if (ledger.splits > 40) return;
    log.warn("commit coherence split by={s} page={d:.0},{d:.0} (last write {s}) rider={d:.0},{d:.0} (last write {s}) splits={d} commits={d}", .{
        who, s.page.x, s.page.y, s.page.by, s.rider.x, s.rider.y, s.rider.by, ledger.splits, ledger.commits,
    });
}

/// The totals so far, for the drag's summary line.
pub fn totals() struct { commits: u64, splits: u64 } {
    mu.lock();
    defer mu.unlock();
    return .{ .commits = ledger.commits, .splits = ledger.splits };
}

test "T4074: a commit with a page and its rider at one pose is coherent" {
    var l: Ledger = .{};
    l.pair(1, 2);
    l.wrote(1, 100, 30, "pane");
    l.wrote(2, 100, 30, "band");
    try std.testing.expect(l.committed() == null);
    try std.testing.expectEqual(@as(u64, 0), l.splits);
}

test "T4074: a commit between the rider's write and the page's is a split" {
    var l: Ledger = .{};
    l.pair(1, 2);
    l.wrote(1, 100, 30, "pane");
    l.wrote(2, 100, 30, "band");
    _ = l.committed();
    // The rider moves first; a commit lands before the page follows.
    l.wrote(2, 93, 30, "pose");
    const s = l.committed() orelse return error.TestExpectedSplit;
    try std.testing.expectEqual(@as(f32, 100), s.page.x);
    try std.testing.expectEqual(@as(f32, 93), s.rider.x);
    try std.testing.expectEqualStrings("pose", s.rider.by);
    l.wrote(1, 93, 30, "pane");
    try std.testing.expect(l.committed() == null);
    try std.testing.expectEqual(@as(u64, 1), l.splits);
    try std.testing.expectEqual(@as(u64, 3), l.commits);
}

test "T4074: unpaired visuals and forgotten pairs are never scored" {
    var l: Ledger = .{};
    l.wrote(7, 1, 1, "pose");
    l.pair(1, 2);
    l.wrote(1, 0, 0, "pane");
    l.wrote(2, 5, 0, "band");
    l.forget(1);
    try std.testing.expect(l.committed() == null);
    try std.testing.expectEqual(@as(usize, 0), l.np);
    try std.testing.expectEqual(@as(usize, 0), l.ne);
}

test "T4074: a rider re-paired to a new page leaves the old pair" {
    var l: Ledger = .{};
    l.pair(1, 2);
    l.pair(3, 2);
    try std.testing.expectEqual(@as(usize, 1), l.np);
    l.wrote(3, 4, 4, "pane");
    l.wrote(2, 4, 4, "band");
    l.wrote(1, 9, 9, "pane");
    try std.testing.expect(l.committed() == null);
}
