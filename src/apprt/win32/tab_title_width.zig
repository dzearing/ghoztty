//! Per-tab cache of measured title widths (T3117, the remainder of PA-W03).
//!
//! The tab strip asks every tab for its preferred width on every strip paint
//! (T235), and the only way to get that number is `GetTextExtentPoint32W` on
//! the bell prefix and the title. A spinner title repaints the strip ten times
//! a second, so before this every tab was measured ten times a second even
//! though only one title changed. This module remembers each tab's last
//! measurement and the key it was taken under, so a paint measures only the
//! tabs whose key moved.
//!
//! Pure (no OS imports), the `tab_strip_layout.zig` pattern: the painter owns
//! the HDC and passes a context whose `measure(i)` does the real work, so the
//! hit/miss rules are unit-tested here with a counting fake.
//!
//! **The key is the string the painter MEASURES, not the raw title.** A title
//! that leads with an animated glyph is measured as a fixed cell plus the text
//! after it (T60, `measureTitleText`), so its key is "spinner + rest": a key on
//! the raw string would change on every spinner frame and the cache would miss
//! every paint, which is exactly the case it exists for.

const std = @import("std");
const title_spinner = @import("title_spinner.zig");

/// What a measurement depends on. Two equal keys measure to the same width.
pub const Key = struct {
    /// Hash of the bell prefix and the measured form of the title.
    text_hash: u64,
    /// Total UTF-16 length of what was hashed, so a hash collision also has
    /// to collide on length.
    text_len: u32,
    /// The font the strip measures in (`tab_font`). A DPI change recreates it.
    font: usize,
    /// The title font's em in physical px; sizes the spinner's fixed cell.
    em: i32,
    /// The window's DPI scale, bit-cast. Belt and braces beside `font`: a
    /// freed handle value can be reused by the next font.
    scale_bits: u32,
};

/// Build the key for one tab: `prefix` (the bell glyph or nothing), the raw
/// `title`, and the font state it will be measured in.
pub fn keyFor(prefix: []const u16, title: []const u16, font: usize, em: i32, scale: f32) Key {
    var h = std.hash.Wyhash.init(0x3117);
    h.update(std.mem.sliceAsBytes(prefix));
    // A separator so ("ab","c") and ("a","bc") hash apart.
    h.update(&[_]u8{0xFF});
    var len: usize = prefix.len;
    if (title_spinner.forPaint(title)) |sp| {
        // Only the text after the glyph is measured; the glyph is a fixed cell.
        h.update(&[_]u8{1});
        const rest = title[sp.rest..];
        h.update(std.mem.sliceAsBytes(rest));
        len += rest.len;
    } else {
        h.update(&[_]u8{0});
        h.update(std.mem.sliceAsBytes(title));
        len += title.len;
    }
    return .{
        .text_hash = h.final(),
        .text_len = @intCast(len),
        .font = font,
        .em = em,
        .scale_bits = @bitCast(scale),
    };
}

/// A cache with one slot per tab index. Slots are positional: a tab that moves
/// (reorder, close) simply misses once under its new index.
pub fn Cache(comptime n: usize) type {
    return struct {
        const Self = @This();

        const Entry = struct { key: Key, width: i32 };

        entries: [n]?Entry = [_]?Entry{null} ** n,
        /// How many real measurements have been taken. A probe for tests and
        /// traces: a paint with one changed title moves it by one.
        measures: u64 = 0,

        /// The width for tab `i` under `key`: the stored one when the key is
        /// unchanged, otherwise `ctx.measure(i)`, stored for next time.
        pub fn width(self: *Self, i: usize, key: Key, ctx: anytype) i32 {
            if (self.entries[i]) |e| {
                if (std.meta.eql(e.key, key)) return e.width;
            }
            const w: i32 = ctx.measure(i);
            self.measures += 1;
            self.entries[i] = .{ .key = key, .width = w };
            return w;
        }

        /// Forget everything (font torn down, window reset).
        pub fn clear(self: *Self) void {
            self.entries = [_]?Entry{null} ** n;
        }
    };
}

// ---------------------------------------------------------------------------
// Tests

const testing = std.testing;

fn u16s(comptime s: []const u8) [s.len]u16 {
    var out: [s.len]u16 = undefined;
    for (s, 0..) |c, i| out[i] = c;
    return out;
}

const Fake = struct {
    calls: u32 = 0,
    w: i32 = 100,
    pub fn measure(self: *Fake, i: usize) i32 {
        self.calls += 1;
        return self.w + @as(i32, @intCast(i));
    }
};

test "unchanged key returns the stored width without measuring" {
    var c: Cache(4) = .{};
    var f: Fake = .{};
    const t = u16s("pwsh");
    const k = keyFor(&.{}, &t, 7, 20, 1.25);
    try testing.expectEqual(@as(i32, 100), c.width(0, k, &f));
    f.w = 999; // a second measurement would now be visible
    try testing.expectEqual(@as(i32, 100), c.width(0, k, &f));
    try testing.expectEqual(@as(u32, 1), f.calls);
    try testing.expectEqual(@as(u64, 1), c.measures);
}

test "title, prefix, font, em and scale changes each re-measure" {
    var c: Cache(1) = .{};
    var f: Fake = .{};
    const a = u16s("cmd");
    const b = u16s("cmd.exe");
    const bell = u16s("!");
    const keys = [_]Key{
        keyFor(&.{}, &a, 7, 20, 1.0),
        keyFor(&.{}, &b, 7, 20, 1.0), // title
        keyFor(&bell, &b, 7, 20, 1.0), // bell prefix
        keyFor(&bell, &b, 8, 20, 1.0), // font
        keyFor(&bell, &b, 8, 24, 1.0), // em
        keyFor(&bell, &b, 8, 24, 1.5), // scale
    };
    for (keys) |k| _ = c.width(0, k, &f);
    try testing.expectEqual(@as(u32, keys.len), f.calls);
}

test "prefix/title boundary is part of the key" {
    const ab = u16s("ab");
    const cc = u16s("c");
    const a = u16s("a");
    const bc = u16s("bc");
    try testing.expect(!std.meta.eql(keyFor(&ab, &cc, 1, 1, 1), keyFor(&a, &bc, 1, 1, 1)));
}

test "spinner frames share a key; the text after them does not" {
    // U+2733 and U+2722: two frames of an animated leading glyph.
    const f1 = [_]u16{ 0x2733, ' ', 'b', 'u', 'i', 'l', 'd' };
    const f2 = [_]u16{ 0x2722, ' ', 'b', 'u', 'i', 'l', 'd' };
    const f3 = [_]u16{ 0x2722, ' ', 't', 'e', 's', 't', 's' };
    try testing.expect(title_spinner.forPaint(&f1) != null);
    const k1 = keyFor(&.{}, &f1, 1, 20, 1);
    try testing.expect(std.meta.eql(k1, keyFor(&.{}, &f2, 1, 20, 1)));
    try testing.expect(!std.meta.eql(k1, keyFor(&.{}, &f3, 1, 20, 1)));
    // And a spinner title never collides with the same text sans glyph.
    const plain = u16s("build");
    try testing.expect(!std.meta.eql(k1, keyFor(&.{}, &plain, 1, 20, 1)));
}

test "a paint with N tabs and one changed title measures one title" {
    const n = 8;
    var c: Cache(n) = .{};
    var f: Fake = .{};
    var titles: [n][1]u16 = undefined;
    for (0..n) |i| titles[i] = .{@as(u16, 'a') + @as(u16, @intCast(i))};

    // First paint measures every tab.
    for (0..n) |i| _ = c.width(i, keyFor(&.{}, &titles[i], 1, 20, 1), &f);
    try testing.expectEqual(@as(u32, n), f.calls);

    // Ten more paints with tab 3 retitled once: exactly one more measurement.
    titles[3] = .{'Z'};
    for (0..10) |_| {
        for (0..n) |i| _ = c.width(i, keyFor(&.{}, &titles[i], 1, 20, 1), &f);
    }
    try testing.expectEqual(@as(u32, n + 1), f.calls);
}

test "clear forgets every slot" {
    var c: Cache(2) = .{};
    var f: Fake = .{};
    const t = u16s("x");
    const k = keyFor(&.{}, &t, 1, 1, 1);
    _ = c.width(0, k, &f);
    c.clear();
    _ = c.width(0, k, &f);
    try testing.expectEqual(@as(u32, 2), f.calls);
}
