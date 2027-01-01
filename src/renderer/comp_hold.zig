//! Composition devices whose commits are held (T4675).
//!
//! `chrome_comp.Host.holdCommits` keeps a window's own commits back so that a
//! workspace switch reaches the screen in one. The pane overlays (scrollbar,
//! dim, badges) hang on the SAME DirectComposition device and commit it
//! themselves, and a device's Commit takes everything written on it, whoever
//! wrote it. So the first scrollbar that hid in a switch put the half-done
//! switch on screen: the 2026-12-31 night film has the leaving panes emptied
//! on every one of its 14 switches, several frames before the new ones came.
//!
//! The host names its device here for the length of a hold, and everyone else
//! who commits asks `deferred` first. A commit kept back is owed by whoever
//! ends the hold (`end`). Renderer threads commit devices of their own through
//! the same code, so this is locked; with nothing held it costs one load.
const std = @import("std");

const Obj = *anyopaque;

pub const Holds = struct {
    const Entry = struct { dev: ?Obj = null, owed: bool = false };
    /// One per window holding at once; a switch holds one.
    pub const max = 16;

    mutex: std.Thread.Mutex = .{},
    count: std.atomic.Value(u32) = .init(0),
    entries: [max]Entry = @splat(.{}),

    /// Hold `dev`'s commits. Held already, nothing changes. With no room the
    /// device is not held, and its overlays commit as they did before T4675.
    pub fn begin(self: *Holds, dev: Obj) void {
        self.mutex.lock();
        defer self.mutex.unlock();
        for (self.entries) |e| if (e.dev == dev) return;
        for (&self.entries) |*e| if (e.dev == null) {
            e.* = .{ .dev = dev };
            _ = self.count.fetchAdd(1, .release);
            return;
        };
    }

    /// Whether a commit on `dev` must wait: true when it is held, and the
    /// commit is then owed by `end`.
    pub fn deferred(self: *Holds, dev: Obj) bool {
        if (self.count.load(.acquire) == 0) return false;
        self.mutex.lock();
        defer self.mutex.unlock();
        for (&self.entries) |*e| if (e.dev == dev) {
            e.owed = true;
            return true;
        };
        return false;
    }

    /// Let `dev` commit again. True when a commit was kept back meanwhile.
    pub fn end(self: *Holds, dev: Obj) bool {
        if (self.count.load(.acquire) == 0) return false;
        self.mutex.lock();
        defer self.mutex.unlock();
        for (&self.entries) |*e| if (e.dev == dev) {
            const owed = e.owed;
            e.* = .{};
            _ = self.count.fetchSub(1, .release);
            return owed;
        };
        return false;
    }
};

/// The process's held devices.
pub var holds: Holds = .{};

test "T4675: a commit on a held device waits and is owed to whoever ends the hold" {
    var h: Holds = .{};
    var a: u8 = 0;
    var b: u8 = 0;
    // Nothing held: everyone commits.
    try std.testing.expect(!h.deferred(&a));
    h.begin(&a);
    // Only the held device waits; another pane's own device does not.
    try std.testing.expect(!h.deferred(&b));
    try std.testing.expect(h.deferred(&a));
    try std.testing.expect(h.end(&a));
    try std.testing.expect(!h.deferred(&a));
    // Ended once, nothing is owed twice.
    try std.testing.expect(!h.end(&a));
}

test "T4675: a hold nobody committed under owes nothing, and holding twice is one hold" {
    var h: Holds = .{};
    var a: u8 = 0;
    h.begin(&a);
    h.begin(&a);
    try std.testing.expectEqual(@as(u32, 1), h.count.load(.acquire));
    try std.testing.expect(!h.end(&a));
    try std.testing.expectEqual(@as(u32, 0), h.count.load(.acquire));
}

test "T4675: with no room the device is left to commit as before" {
    var h: Holds = .{};
    var devs: [Holds.max + 1]u8 = @splat(0);
    for (&devs) |*d| h.begin(d);
    try std.testing.expect(h.deferred(&devs[0]));
    try std.testing.expect(!h.deferred(&devs[Holds.max]));
    _ = h.end(&devs[0]);
    h.begin(&devs[Holds.max]);
    try std.testing.expect(h.deferred(&devs[Holds.max]));
}
