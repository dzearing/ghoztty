//! The pane header bands a window has painted into its own surface (T4295),
//! as a record the next layout pass can clear from.
//!
//! In the flat pane style the headers are GDI paint on the top-level window,
//! and the panes are child windows over it. When a layout moves a header
//! (a pane closes, a divider moves, the window is resized), the band it used
//! to occupy can end up UNDER a pane, where nothing ever paints again: the
//! parent clips its children. Those pixels are invisible until a pane's
//! picture lags its window - a divider drag narrows the pane's visual a frame
//! ahead of the band paint - and then the old header shows through in the
//! sliver beside the divider. The frame lab filmed exactly that on
//! 2026-12-11: a header's right end, close x and all, trailing the divider at
//! a height where no header has been since the scene was set up.
//!
//! The gutters had the same defect and the same cure (T2418,
//! `Window.clearVacatedGutters`): remember what was painted, and fill it with
//! the background once the panes have moved, under them as well as around
//! them. This is the header half of that record. No OS imports.

const std = @import("std");

/// A rectangle in client pixels, right/bottom exclusive (the shape of
/// `w32.RECT`, so a window's rects convert field for field).
pub const Rect = struct {
    left: i32,
    top: i32,
    right: i32,
    bottom: i32,

    pub fn empty(self: Rect) bool {
        return self.right <= self.left or self.bottom <= self.top;
    }

    pub fn eql(a: Rect, b: Rect) bool {
        return a.left == b.left and a.top == b.top and a.right == b.right and a.bottom == b.bottom;
    }

    fn unite(a: Rect, b: Rect) Rect {
        return .{
            .left = @min(a.left, b.left),
            .top = @min(a.top, b.top),
            .right = @max(a.right, b.right),
            .bottom = @max(a.bottom, b.bottom),
        };
    }
};

/// Every band painted since the record was last cleared. A band painted
/// twice is one entry. Bands accumulate across paints on purpose: a glide or
/// a drag paints its headers at many places between two clears, and each of
/// them may be under a pane now. When there is no room left, the last entry
/// grows to cover the new band - filling more of what lies under a pane with
/// background is harmless, forgetting a band is the defect.
pub fn Record(comptime capacity: usize) type {
    return struct {
        const Self = @This();

        bands: [capacity]Rect = undefined,
        len: usize = 0,

        pub fn add(self: *Self, r: Rect) void {
            if (r.empty()) return;
            for (self.bands[0..self.len]) |b| if (b.eql(r)) return;
            if (self.len < capacity) {
                self.bands[self.len] = r;
                self.len += 1;
                return;
            }
            if (capacity == 0) return;
            self.bands[capacity - 1] = self.bands[capacity - 1].unite(r);
        }

        pub fn items(self: *const Self) []const Rect {
            return self.bands[0..self.len];
        }

        pub fn clear(self: *Self) void {
            self.len = 0;
        }

        /// The box around every recorded band, or null with none.
        pub fn box(self: *const Self) ?Rect {
            if (self.len == 0) return null;
            var out = self.bands[0];
            for (self.bands[1..self.len]) |b| out = out.unite(b);
            return out;
        }
    };
}

test "T4295: a band painted again is recorded once" {
    var r: Record(4) = .{};
    const band: Rect = .{ .left = 10, .top = 40, .right = 300, .bottom = 78 };
    r.add(band);
    r.add(band);
    try std.testing.expectEqual(@as(usize, 1), r.items().len);
    try std.testing.expect(r.items()[0].eql(band));
}

test "T4295: bands painted at different places all stay recorded until cleared" {
    var r: Record(4) = .{};
    r.add(.{ .left = 0, .top = 282, .right = 887, .bottom = 320 });
    r.add(.{ .left = 0, .top = 516, .right = 897, .bottom = 554 });
    try std.testing.expectEqual(@as(usize, 2), r.items().len);
    const b = r.box().?;
    try std.testing.expect(b.eql(.{ .left = 0, .top = 282, .right = 897, .bottom = 554 }));
    r.clear();
    try std.testing.expectEqual(@as(usize, 0), r.items().len);
    try std.testing.expect(r.box() == null);
}

test "T4295: an empty band is not recorded" {
    var r: Record(2) = .{};
    r.add(.{ .left = 5, .top = 5, .right = 5, .bottom = 9 });
    r.add(.{ .left = 5, .top = 9, .right = 8, .bottom = 9 });
    try std.testing.expectEqual(@as(usize, 0), r.items().len);
}

test "T4295: a full record grows its last band rather than forget a new one" {
    var r: Record(2) = .{};
    r.add(.{ .left = 0, .top = 0, .right = 10, .bottom = 10 });
    r.add(.{ .left = 20, .top = 0, .right = 30, .bottom = 10 });
    r.add(.{ .left = 40, .top = 50, .right = 60, .bottom = 60 });
    try std.testing.expectEqual(@as(usize, 2), r.items().len);
    try std.testing.expect(r.items()[0].eql(.{ .left = 0, .top = 0, .right = 10, .bottom = 10 }));
    // The new band is inside what the last entry now covers.
    try std.testing.expect(r.items()[1].eql(.{ .left = 20, .top = 0, .right = 60, .bottom = 60 }));
}
