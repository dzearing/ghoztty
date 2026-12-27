//! The window's chrome composition host across a single-window workspace
//! switch (T4607).
//!
//! The host (`chrome_comp.Host`) is the window's DirectComposition device,
//! its two targets and the backstop under them: a function of the HWND, like
//! the paint buffers T3304 hands over. Before T4607 a switch tore it down at
//! `surrenderWindow` and the adopter built a new one at `adoptWindow`, so for
//! the frames in between the window had no composition tree at all - with a
//! redirection surface it showed the stale GDI pixels, without one (T2548)
//! nothing - the likeliest cause of "the entire window flashes" (user,
//! 2026-12-25).
//!
//! Now the host rides `WindowBound` to the adopter. What hangs in it is the
//! leaving workspace's scene, so `resetForAdopter` takes that scene off the
//! tree WITHOUT committing: the screen keeps the leaving workspace's last
//! frame until the adopter's first frame replaces it in one commit (the hold
//! `adoptWindow` opens and releases after a synchronous paint).
const std = @import("std");
const chrome_comp = @import("chrome_comp.zig");
const pane_layer_fade = @import("pane_layer_fade.zig");

const Host = chrome_comp.Host;
const Obj = chrome_comp.Obj;
const HRESULT = std.os.windows.HRESULT;

const log = std.log.scoped(.chrome_host_handoff);

/// Leave on `h` only what belongs to the window: the device, the targets, the
/// backstop (and the debug fill). Every layer the surrendering workspace put
/// up - the desk and everything over it (caption band, overlay, glows,
/// lights, card shadows, a hero slide), the pane layer's root with its pane
/// pictures, folding faces and a divider's gutter - leaves the tree and is
/// released. Nothing is committed here: the next commit on the host is the
/// adopter's, so the leaving frame stays up until the new one replaces it.
///
/// The epoch moves on (T4368): a visual the leaving workspace made on this
/// host now reads as hanging in a tree that is gone, exactly as if the host
/// had been rebuilt, so its owner releases it rather than reusing it. Pane
/// pictures, viewer pages and the desk-edge column all key on that.
pub fn resetForAdopter(h: *Host) void {
    // The scene's container off its parent: the backstop's base without a
    // redirection surface, the target's root otherwise (left to the debug
    // fill when there is one, as `attachTestFill` set it).
    if (h.root_visual) |root| {
        if (h.base_visual) |base| {
            _ = chrome_comp.slot(*const fn (Obj, Obj) callconv(.winapi) HRESULT, base, chrome_comp.slot_dcomp_visual_remove_visual)(base, root);
        } else {
            _ = chrome_comp.slot(*const fn (Obj, ?Obj) callconv(.winapi) HRESULT, h.target, chrome_comp.slot_dcomp_target_set_root)(h.target, h.fill_visual);
        }
    }
    h.releaseDesk();
    // The pane layer: its target and the target's own root stay (a window
    // keeps them for its life); the leaving `pane_root` has normally gone to
    // the cross-fade's leaving layer already (T4622, `surrenderWindow`), and
    // one still here goes at once. The adopter's first pane makes the next.
    pane_layer_fade.detachLeaving(h, false);
    if (h.face_root) |r| chrome_comp.release(r);
    h.face_root = null;
    Host.releaseGlow(&h.gutter_vis);
    // Whatever the leaving workspace uploaded is in the tree just released:
    // the commit it was waiting for is the adopter's now.
    h.commit_pending = true;
    const was = h.epoch;
    h.epoch = chrome_comp.next_epoch.fetchAdd(1, .monotonic);
    log.info("chrome composition host handed to the adopter: epoch {d} -> {d}", .{ was, h.epoch });
}

test "T4607: a reset host keeps the window's objects and moves to a new epoch" {
    // Only fields the reset reads are set: no COM is reached, since nothing
    // the leaving workspace made is up (a host between two scenes).
    var h: Host = undefined;
    h.root_visual = null;
    h.base_visual = null;
    h.pane_target = null;
    h.face_root = null;
    h.pane_root = null;
    h.gutter_vis = .{};
    h.shadow_root = null;
    h.cap_visual = null;
    h.cap_surface = null;
    h.ovl_visual = null;
    h.ovl_surface = null;
    h.glows = .{ .{}, .{} };
    h.lights_vis = .{};
    h.hero_box = null;
    h.hero_pics = .{ null, null };
    h.hero_surfs = .{ null, null };
    h.desk_surface = null;
    h.desk_visual = null;
    h.commit_pending = false;
    h.epoch = chrome_comp.next_epoch.fetchAdd(1, .monotonic);
    const before = h.epoch;
    resetForAdopter(&h);
    try std.testing.expect(h.epoch != before);
    try std.testing.expect(h.epoch != 0);
    try std.testing.expect(h.commit_pending);
    try std.testing.expect(h.pane_root == null and h.face_root == null and h.desk_visual == null);
}
