//! A pane's overlays follow its composition visual (T4625).
//!
//! When a pane's swap chain joins (or leaves) the window's composition tree,
//! the overlays that hang under its visual - the scrollbar strip, the banner
//! card, the bell border - have to move with it. `Surface.syncTreeVisual`
//! posts `WM_APP_COMP_OVERLAY` to the pane for that, which is right for a tree
//! the renderer thread changed: the UI thread answers on its next turn.
//!
//! A single-window workspace switch is different. It re-hangs every pane of
//! the incoming workspace under one held commit (`adoptWindow`), and a posted
//! answer arrives after the hold is released: the user's 1.60.6 log shows the
//! scrollbar attaching 65 ms after `workspace adopted the window`, so it
//! popped in a frame or more after the panes it belongs to. `treeChanged` is
//! the message's body, so the switch runs it in place, under the hold. The
//! posted message still arrives later and finds nothing left to do.
const Surface = @import("Surface.zig");

/// Bring `surface`'s visual and every overlay under it up to date with the
/// window's composition tree. The caller updates the window's dim washes
/// (`Window.updateDimOverlays`), which cover every pane at once.
pub fn treeChanged(surface: *Surface) void {
    surface.syncTreeVisual();
    surface.updateBellBorder();
    if (surface.scrollbar) |sb| sb.onTreeChanged();
    if (surface.banner_overlay) |b| b.onTreeChanged();
}
