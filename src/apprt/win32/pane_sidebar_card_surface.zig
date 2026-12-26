//! When the sidebar's card material may reuse its DIB section (T2995).
//!
//! `PaneSidebar.ensureMaterial` caches the card behind the rail and the
//! expanded list - the desk's first columns with the pane card painted over
//! them - in one 32bpp DIB section. Before this it freed that section and made
//! a new one whenever anything the material depends on changed, and a window
//! resize changes the column's height on every step: a drag-resize was a
//! `CreateDIBSection` per frame, plus another for every new desk generation.
//!
//! The section is now grow-only in height, the shape `BannerOverlay`'s card
//! surface took in T1349. Its WIDTH stays exact: a row's stride is the width,
//! so a shorter frame's pixels are the section's first `w * h` words, still
//! contiguous for the readers that take `bits` as a `w`-wide image (the
//! translucent paint, T1905) and still at (0, 0) for the `BitBlt`s. A width
//! change (the rail opening into the list, a column glide's settle) still makes
//! a new section; those are discrete events, not a per-frame stream.
//!
//! Pure policy, so the none lane tests it; `PaneSidebar` owns the GDI objects.
const std = @import("std");

/// Rows a new section is rounded up to. A drag that grows the window by a few
/// pixels a step makes a new section once per quantum rather than once per
/// step; at the widest panel (about 300 px at 100%) a quantum is ~300 KB.
pub const height_quantum: i32 = 256;

/// The height a new section for a `h`-tall material is made at.
pub fn capacityHeight(h: i32) i32 {
    if (h <= 0) return 0;
    const q = height_quantum;
    return @divFloor(h + q - 1, q) * q;
}

/// Whether a section `cap_w` x `cap_h` can hold a `w` x `h` material: the same
/// width (the stride), and no taller than it was made.
pub fn fits(cap_w: i32, cap_h: i32, w: i32, h: i32) bool {
    return w > 0 and h > 0 and w == cap_w and h <= cap_h;
}

// --- tests -----------------------------------------------------------------

const testing = std.testing;

/// A section's life over a run of material sizes: how many sections it made.
fn countAllocs(sizes: []const [2]i32) u32 {
    var cap_w: i32 = 0;
    var cap_h: i32 = 0;
    var allocs: u32 = 0;
    for (sizes) |s| {
        if (fits(cap_w, cap_h, s[0], s[1])) continue;
        cap_w = s[0];
        cap_h = capacityHeight(s[1]);
        allocs += 1;
    }
    return allocs;
}

test "capacityHeight rounds up to the quantum and never below the height" {
    try testing.expectEqual(@as(i32, 0), capacityHeight(0));
    try testing.expectEqual(@as(i32, 0), capacityHeight(-5));
    try testing.expectEqual(height_quantum, capacityHeight(1));
    try testing.expectEqual(height_quantum, capacityHeight(height_quantum));
    try testing.expectEqual(2 * height_quantum, capacityHeight(height_quantum + 1));
    var h: i32 = 1;
    while (h < 3000) : (h += 37) try testing.expect(capacityHeight(h) >= h);
}

test "fits keeps the width exact and the height grow-only" {
    try testing.expect(fits(64, 512, 64, 512));
    try testing.expect(fits(64, 512, 64, 100)); // shorter: reused
    try testing.expect(!fits(64, 512, 64, 513)); // taller: a new section
    try testing.expect(!fits(64, 512, 63, 100)); // narrower: the stride moved
    try testing.expect(!fits(64, 512, 65, 100));
    try testing.expect(!fits(0, 0, 64, 100)); // nothing made yet
    try testing.expect(!fits(64, 512, 64, 0)); // nothing to hold
}

test "a resize burst makes a section only when the column outgrows it" {
    // A drag-resize: the column's height moves a few pixels a step, down and
    // back up, at a fixed rail width. Before T2995 every step was a section.
    var sizes: [400][2]i32 = undefined;
    for (&sizes, 0..) |*s, i| {
        const step: i32 = @intCast(i);
        const h: i32 = if (i < 200) 900 - step * 2 else 500 + (step - 200) * 2;
        s.* = .{ 72, h };
    }
    // Starts at 900 (cap 1024), shrinks to 502, grows back to 898: one section.
    try testing.expectEqual(@as(u32, 1), countAllocs(&sizes));
}

test "growing past the capacity makes one section per quantum, not per step" {
    var sizes: [300][2]i32 = undefined;
    for (&sizes, 0..) |*s, i| s.* = .{ 72, 200 + @as(i32, @intCast(i)) * 3 };
    // 200 -> 1097: caps 256, 512, 768, 1024, 1280.
    try testing.expectEqual(@as(u32, 5), countAllocs(&sizes));
}

test "a width change still makes a new section" {
    const sizes = [_][2]i32{ .{ 72, 800 }, .{ 72, 790 }, .{ 280, 790 }, .{ 280, 780 }, .{ 72, 780 } };
    try testing.expectEqual(@as(u32, 3), countAllocs(&sizes));
}

/// What a card paint fell back to (T4609). The user saw the expanded card as
/// a flat dark slab beside a glass grid, which is what both fallbacks draw:
/// `no_desk` is the elevated style's card painted with no desk under it (the
/// side panel's flat material), `no_bitmap` is the card's section that could
/// not be made (a flat fill and a rounded surface).
pub const CardFallback = enum { none, no_desk, no_bitmap };

/// Which fallback a card paint took: whether the style is `elevated`, whether
/// it had a desk, and whether the cache holds a bitmap once it was built.
pub fn cardFallback(elevated: bool, has_desk: bool, has_bitmap: bool) CardFallback {
    if (!has_bitmap) return .no_bitmap;
    if (elevated and !has_desk) return .no_desk;
    return .none;
}

test "cardFallback: only an elevated card off the desk, or one with no bitmap, is a fallback" {
    try testing.expectEqual(CardFallback.none, cardFallback(true, true, true));
    try testing.expectEqual(CardFallback.none, cardFallback(false, false, true));
    try testing.expectEqual(CardFallback.no_desk, cardFallback(true, false, true));
    try testing.expectEqual(CardFallback.no_bitmap, cardFallback(true, true, false));
    try testing.expectEqual(CardFallback.no_bitmap, cardFallback(false, false, false));
}
