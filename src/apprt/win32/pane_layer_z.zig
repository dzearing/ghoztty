//! Where a new visual goes in the window's pane layer (T4510).
//!
//! The pane layer holds, bottom to top: the panes (and viewer pages) in the
//! order they were adopted, the folding cards' faces (one container,
//! T2777), and - only while the elevated style's divider drag holds it -
//! that drag's accent bar (T4440), which has to stay over everything else in
//! the layer, or a pane's early present or a face covers it and the drag
//! shows a frame with the bar only in the tab row.
//!
//! Every insert here is `AddVisual(root, visual, FALSE, reference)`: with a
//! reference FALSE is directly UNDER it, and with none it is the top of the
//! z-order (dcomp.h remarks; `comp_overlay.addVisualInsertAbove`). So the
//! whole rule is which reference to name.
//!
//! Filmed 2026-12-20 03:05 (blade-fold-film base#2, f92-f94): the face
//! container is made the first time a face goes up, which in a fresh
//! window's first blade fold is DURING the divider drag, after the bar went
//! up - and was put on top, over the bar.

/// The reference a pane or viewer page goes in under: the faces, which
/// cover the cards they stand for whichever was adopted last; else the
/// dragged bar when it is in front (`bar_front`); else none (the top).
pub fn paneRef(comptime T: type, faces: ?T, bar: ?T, bar_front: bool) ?T {
    return faces orelse faceRootRef(T, bar, bar_front);
}

/// The reference the faces' container goes in under: the dragged bar when it
/// is in front, else none (the top). The non-elevated gutter sits at the
/// bottom of the layer and is never a reference: under it would be under
/// every pane (T2822's hidden face).
pub fn faceRootRef(comptime T: type, bar: ?T, bar_front: bool) ?T {
    return if (bar_front) bar else null;
}

const std = @import("std");

test "T4510: faces made during a drag go in under the front bar, not over it" {
    const bar: u8 = 1;
    try std.testing.expectEqual(@as(?*const u8, &bar), faceRootRef(*const u8, &bar, true));
    // No bar up: the top, as before.
    try std.testing.expectEqual(@as(?*const u8, null), faceRootRef(*const u8, null, false));
    // The plain style's gutter is at the bottom: never a reference.
    try std.testing.expectEqual(@as(?*const u8, null), faceRootRef(*const u8, &bar, false));
}

test "T4510: a pane goes in under the faces first, else under the front bar, else on top" {
    const faces: u8 = 0;
    const bar: u8 = 1;
    try std.testing.expectEqual(@as(?*const u8, &faces), paneRef(*const u8, &faces, &bar, true));
    try std.testing.expectEqual(@as(?*const u8, &faces), paneRef(*const u8, &faces, null, false));
    try std.testing.expectEqual(@as(?*const u8, &bar), paneRef(*const u8, null, &bar, true));
    try std.testing.expectEqual(@as(?*const u8, null), paneRef(*const u8, null, &bar, false));
    try std.testing.expectEqual(@as(?*const u8, null), paneRef(*const u8, null, null, false));
}
