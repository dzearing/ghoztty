//! A viewer page in the cross-fade's leaving layer (T4624).
//!
//! T4622 keeps the leaving workspace's pane layer up over the adopter's and
//! fades it out. A terminal pane's picture survives that (its flip chain keeps
//! the last Present), but a composition-hosted viewer page went blank at
//! once: parking clipped its container to nothing (`placeCompPage` with the
//! host hidden), told the web view it was hidden, and pointed the web view at
//! no visual (`parkCompPage`), all in the surrender - so the new workspace
//! showed through the page's hole for the whole 350 ms.
//!
//! So a page whose workspace surrenders while a leaving layer is up is HELD:
//! `ViewerPane.comp_fading` makes the hide, the clip and the detach no-ops,
//! and the page keeps drawing where it hangs. The park finishes when the
//! leaving layer drops (`pane_layer_fade.end`, through `Fade.after_end`), when
//! the workspace comes back first (`ViewerPane.unparkCompPage`), or when the
//! pane goes (`ViewerPane.releaseWebView`). The host is named by the window it
//! paints (`hwnd`), never by a pointer: a `Host` is a value that moves with
//! the window from one workspace's controller to the next.
const std = @import("std");
const w32 = @import("win32.zig");
const chrome_comp = @import("chrome_comp.zig");
const commit_coherence = @import("commit_coherence.zig");
const pane_layer_fade = @import("pane_layer_fade.zig");
const ViewerPane = @import("ViewerPane.zig");

const log = std.log.scoped(.viewer_fade_park);

const Entry = struct { hwnd: usize, vp: *ViewerPane };

/// Pages held in a leaving layer, on every window (the UI thread's only).
/// Full, a page parks at once, as it did before T4624.
var held: [32]?Entry = @splat(null);

/// Hold `vp`'s page in the leaving layer `h` has up (call before the pane
/// parks). Nothing happens when there is no page in this host or no fade.
pub fn hold(vp: *ViewerPane, h: *chrome_comp.Host) void {
    if (vp.comp_fading or vp.comp_visual == null) return;
    if (h.epoch != vp.comp_epoch or !pane_layer_fade.active(h)) return;
    const free = for (&held) |*e| {
        if (e.* == null) break e;
    } else {
        log.warn("viewer pane {s}: no room to hold the page in the leaving layer; it parks at once", .{vp.paneId()});
        return;
    };
    free.* = .{ .hwnd = @intFromPtr(h.hwnd), .vp = vp };
    vp.comp_fading = true;
    h.pane_fade.after_end = drain;
    log.info("viewer pane {s}: page held in the leaving layer (T4624)", .{vp.paneId()});
}

/// The leaving layer on `hwnd` dropped: every page held in it parks now.
/// The caller commits.
pub fn drain(hwnd: w32.HWND) void {
    const key = @intFromPtr(hwnd);
    for (&held) |*e| {
        const entry = e.* orelse continue;
        if (entry.hwnd != key) continue;
        e.* = null;
        finish(entry.vp, "fade ended");
    }
}

/// `vp` is shown again or going before its fade ended: park it now.
pub fn release(vp: *ViewerPane) void {
    if (!vp.comp_fading) return;
    for (&held) |*e| {
        if (e.*) |entry| if (entry.vp == vp) {
            e.* = null;
        };
    }
    finish(vp, "released early");
}

/// What the surrender's park deferred: the hide (the page pauses), then the
/// detach. Its visuals hang in a tree that is gone or going, so they are
/// released without a host (`placeCompPage`'s rebuilt-host shape); the next
/// commit on the device frees them.
fn finish(vp: *ViewerPane, why: []const u8) void {
    vp.comp_fading = false;
    if (!vp.visible) {
        if (vp.controller) |c| _ = c.setVisible(false);
        // A page parked warm pauses without the trim and suspend (T4636).
        if (!vp.warm_park) vp.applySleep(false);
    }
    if (vp.comp_controller) |c| _ = c.setRootVisualTarget(null);
    if (vp.comp_visual) |vis| {
        vp.comp_visual = null;
        commit_coherence.forget(@intFromPtr(vis));
        vp.dropCompPageVis();
        vp.dropCompRound();
        vp.band.drop(null);
        vp.cards.drop(null);
        chrome_comp.Host.releaseBand(&vp.toc_slide);
        chrome_comp.Host.releaseRef(vis);
        vp.comp_parked = true;
    }
    log.info("viewer pane {s}: held page let go ({s})", .{ vp.paneId(), why });
}

/// How many pages are held now (the harness's and the tests' question).
pub fn count() usize {
    var n: usize = 0;
    for (held) |e| {
        if (e != null) n += 1;
    }
    return n;
}
