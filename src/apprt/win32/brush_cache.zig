//! A solid GDI brush that follows a palette (T308).
//!
//! Both dialog panels used to create their brushes once, at window-class
//! registration, from constants: `bg_brush = CreateSolidBrush(COLOR_BG)`. That
//! is fine for a color that cannot change and wrong for one that can — a GDI
//! brush is immutable, so "the theme flipped" has to mean a NEW object, and a
//! process-lifetime handle made from the dark palette keeps painting the dark
//! palette forever.
//!
//! So the brush is keyed on the color it was made for: ask for the same color
//! and you get the same handle back (no churn on the paint path, which is the
//! reason these were hoisted out of `WM_PAINT` in the first place); ask for a
//! different one and the old object is deleted and replaced exactly once.
//!
//! Single-threaded by construction, like `system_colors`' accent cache: every
//! caller is on the UI thread inside a window procedure or a paint it drives.

const std = @import("std");
const w32 = @import("win32.zig");

/// A COLORREF is `0x00BBGGRR` — the top byte is zero for every real color, so
/// `0xFFFFFFFF` cannot be one and is safe as "nothing cached yet".
const no_color: u32 = 0xFFFFFFFF;

pub const CachedBrush = struct {
    handle: ?w32.HBRUSH = null,
    color: u32 = no_color,

    /// The brush for `color`, created on first use and whenever the color
    /// moves. Null only when GDI refuses to make one, which every caller
    /// already has to handle (the old code stored `?HBRUSH` for the same
    /// reason).
    pub fn get(self: *CachedBrush, color: u32) ?w32.HBRUSH {
        if (self.handle) |h| {
            if (self.color == color) return h;
            _ = w32.DeleteObject(@ptrCast(h));
            self.handle = null;
            self.color = no_color;
        }
        const h = w32.CreateSolidBrush(color) orelse return null;
        self.handle = h;
        self.color = color;
        return h;
    }

    /// Drop the cached object. Not needed at process exit (Windows reclaims
    /// GDI objects with the process) — it exists so a test can prove the
    /// replacement path deletes rather than leaks.
    pub fn deinit(self: *CachedBrush) void {
        if (self.handle) |h| _ = w32.DeleteObject(@ptrCast(h));
        self.handle = null;
        self.color = no_color;
    }
};

/// Chrome painters (tab strip icon buttons, the pane sidebar, the banner)
/// paint in a handful of colors that change only with the theme, a hover
/// state or a shade step, and used to make and delete a brush or pen for
/// every primitive of every paint (T2998, audit finding PA-W14). A single
/// `CachedBrush` per call site does not fit them: one helper such as
/// `fillRect` paints many colors per frame, and a one-slot cache would
/// thrash exactly as often as the old create/delete did.
///
/// So these are small per-thread tables keyed on what the object was made
/// for (a brush: its color; a pen: style, width and color), least recently
/// used out. The working set of a paint is a dozen or so entries, well under
/// `slots`, so a steady repaint creates nothing. Eviction deletes the oldest
/// object; every caller selects a cached object only for the span of one
/// primitive and restores the DC's previous object straight after, so the
/// evicted object is never still selected when it is deleted.
///
/// Callers must NOT `DeleteObject` what these return.
pub fn GdiCache(comptime slots: usize) type {
    return struct {
        const Self = @This();
        const Slot = struct { key: u64 = 0, handle: ?*anyopaque = null, used: u64 = 0 };

        entries: [slots]Slot = [_]Slot{.{}} ** slots,
        clock: u64 = 0,
        /// Objects ever created through this table - the number a test (and
        /// a reader asking "does a steady repaint allocate?") watches.
        created: u64 = 0,

        /// The cached object for `key`, made with `make` on a miss.
        pub fn get(self: *Self, key: u64, make: anytype) ?*anyopaque {
            self.clock += 1;
            var victim: usize = 0;
            for (&self.entries, 0..) |*e, i| {
                if (e.handle != null and e.key == key) {
                    e.used = self.clock;
                    return e.handle;
                }
                const v = &self.entries[victim];
                // Empty slots first, then the least recently used.
                if (v.handle != null and (e.handle == null or e.used < v.used)) victim = i;
            }
            const h = make.create() orelse return null;
            const v = &self.entries[victim];
            if (v.handle) |old| _ = w32.DeleteObject(old);
            v.* = .{ .key = key, .handle = h, .used = self.clock };
            self.created += 1;
            return h;
        }

        pub fn deinit(self: *Self) void {
            for (&self.entries) |*e| {
                if (e.handle) |h| _ = w32.DeleteObject(h);
                e.* = .{};
            }
        }
    };
}

const table_slots = 32;
threadlocal var brushes: GdiCache(table_slots) = .{};
threadlocal var pens: GdiCache(table_slots) = .{};

/// A solid brush in `color` (a COLORREF), shared and owned by the cache.
pub fn solidBrush(color: u32) ?w32.HBRUSH {
    const Make = struct {
        c: u32,
        fn create(m: @This()) ?*anyopaque {
            return @ptrCast(w32.CreateSolidBrush(m.c) orelse return null);
        }
    };
    return @ptrCast(brushes.get(color, Make{ .c = color }));
}

/// A cosmetic or geometric pen, shared and owned by the cache. Same
/// arguments as `CreatePen`.
pub fn pen(style: i32, width: i32, color: u32) ?*anyopaque {
    const Make = struct {
        s: i32,
        w: i32,
        c: u32,
        fn create(m: @This()) ?*anyopaque {
            return w32.CreatePen(m.s, m.w, m.c);
        }
    };
    const key: u64 = @as(u64, color) |
        (@as(u64, @as(u16, @truncate(@as(u32, @bitCast(width))))) << 32) |
        (@as(u64, @as(u16, @truncate(@as(u32, @bitCast(style))))) << 48);
    return pens.get(key, Make{ .s = style, .w = width, .c = color });
}

/// How many objects this thread's tables have created so far.
pub fn createdCount() u64 {
    return brushes.created + pens.created;
}

test "CachedBrush: same color reuses the handle, a new color replaces it" {
    const testing = std.testing;
    var b: CachedBrush = .{};
    defer b.deinit();

    // Two arbitrary distinct colors standing for "a dark surface" and "a light
    // one". Deliberately NOT the retired dialog literals: T563's sweep reads
    // any of those left under `src/apprt/win32/` as a surface that never got
    // re-themed, and a test fixture that happens to spell one is a false
    // positive nobody can tell from a real one.
    const dark = w32.RGB(18, 24, 30);
    const light = w32.RGB(236, 240, 244);

    const first = b.get(dark);
    try testing.expect(first != null);
    // The point of the cache: a paint path asking again must not allocate.
    try testing.expectEqual(first, b.get(dark));

    // ...and the point of the invalidation: a theme flip must not keep
    // painting the old color.
    const second = b.get(light);
    try testing.expect(second != null);
    try testing.expect(second.? != first.?);
    try testing.expectEqual(second, b.get(light));
}

test "CachedBrush: an untouched cache has nothing to delete" {
    var b: CachedBrush = .{};
    b.deinit();
    b.deinit();
    try std.testing.expect(b.handle == null);
}

test "solidBrush/pen: a repeated paint creates nothing new" {
    const testing = std.testing;
    const a = w32.RGB(10, 20, 30);
    const b = w32.RGB(200, 100, 50);
    const b1 = solidBrush(a);
    const p1 = pen(0, 1, b);
    try testing.expect(b1 != null and p1 != null);
    const before = createdCount();
    for (0..100) |_| {
        try testing.expectEqual(b1, solidBrush(a));
        try testing.expectEqual(p1, pen(0, 1, b));
        _ = solidBrush(b);
        _ = pen(6, 2, a);
    }
    // Only the two keys first seen inside the loop were made.
    try testing.expectEqual(before + 2, createdCount());
    // Width and style are part of a pen's identity.
    try testing.expect(pen(0, 2, b) != p1);
    try testing.expect(pen(6, 1, b) != p1);
}

test "GdiCache: past capacity the least recently used entry is replaced" {
    const testing = std.testing;
    var t: GdiCache(2) = .{};
    defer t.deinit();
    const Make = struct {
        c: u32,
        fn create(m: @This()) ?*anyopaque {
            return @ptrCast(w32.CreateSolidBrush(m.c) orelse return null);
        }
    };
    const h1 = t.get(1, Make{ .c = w32.RGB(1, 1, 1) });
    const h2 = t.get(2, Make{ .c = w32.RGB(2, 2, 2) });
    try testing.expectEqual(h1, t.get(1, Make{ .c = w32.RGB(1, 1, 1) })); // 1 is now newest
    _ = t.get(3, Make{ .c = w32.RGB(3, 3, 3) }); // evicts 2
    try testing.expectEqual(@as(u64, 3), t.created);
    try testing.expectEqual(h1, t.get(1, Make{ .c = w32.RGB(1, 1, 1) }));
    try testing.expectEqual(@as(u64, 3), t.created);
    _ = h2;
    _ = t.get(2, Make{ .c = w32.RGB(2, 2, 2) }); // 2 was evicted: made again
    try testing.expectEqual(@as(u64, 4), t.created);
}
