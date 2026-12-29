//! A parked pane's card-shadow picture, kept for its return (T4658).
//!
//! An elevated terminal card rides its shadow - and, riding whole (T2793), its
//! fill, rim and edge - as a picture in the window's composition tree
//! (`Surface.syncTreeShadow`). Parking a workspace takes every pane's visual
//! out of the tree (T4425, `parkPaneHidden`), and the shadow went with it, so
//! the adoption that brought the workspace back rendered the whole layer on
//! the CPU again: 44-65 ms of every switch into a single-terminal workspace on
//! a ReleaseSafe build (`workspace hand-off desk` d_shadows, 2026-12-28), for
//! a picture that had not changed while it was parked.
//!
//! Now the park keeps the picture's surface (`park`); only the visual leaves
//! the tree. The next sync that would render the same key on the same
//! composition device hangs the kept surface in a new visual instead
//! (`reuse`). A different key, or a host built on another device, lets it go
//! and renders as before. A workspace leaving the retained set
//! (`evictIfCold`) and the surface's own teardown let it go too, so it costs
//! GPU memory only while a retained workspace is parked.
//!
//! The kept surface holds a reference on the device it lives on: compared by
//! pointer, which cannot be reused by a new device while that reference is
//! held.
const std = @import("std");
const chrome_comp = @import("chrome_comp.zig");
const shadow_layer = @import("shadow_layer.zig");
const Surface = @import("Surface.zig");

const Host = chrome_comp.Host;
const Obj = chrome_comp.Obj;
const ShadowVis = chrome_comp.ShadowVis;
const HRESULT = std.os.windows.HRESULT;
const check = chrome_comp.check;
const slot = chrome_comp.slot;

const log = std.log.scoped(.tree_shadow_keep);

pub const Kept = struct {
    surface: ?Obj = null,
    /// The composition device the surface was made on (a reference).
    dcomp: ?Obj = null,
    w: i32 = 0,
    h: i32 = 0,
    key: ?shadow_layer.Key = null,

    pub fn held(self: *const Kept) bool {
        return self.surface != null;
    }

    /// Whether this picture is the one a sync on `dcomp` would render for
    /// `key`.
    pub fn fits(self: *const Kept, dcomp: Obj, key: shadow_layer.Key) bool {
        if (self.surface == null) return false;
        const k = self.key orelse return false;
        return self.dcomp == dcomp and std.meta.eql(k, key);
    }

    pub fn release(self: *Kept) void {
        if (self.surface) |s| chrome_comp.release(s);
        if (self.dcomp) |d| chrome_comp.release(d);
        self.* = .{};
    }
};

/// The park's half: keep `sf`'s shadow picture before its visual leaves the
/// tree. Nothing when it has none, or when it hangs in a host's earlier tree
/// (its key no longer says what the surface holds there).
pub fn park(sf: *Surface) void {
    const key = sf.tree_shadow_key orelse return;
    const surface = sf.tree_shadow.surface orelse return;
    const h = if (sf.parent_window.chrome_host) |*x| x else return;
    if (sf.tree_shadow_epoch != h.epoch or !h.shadowCurrent(&sf.tree_shadow)) return;
    sf.tree_shadow_kept.release();
    chrome_comp.addRefObj(surface);
    chrome_comp.addRefObj(h.dcomp);
    sf.tree_shadow_kept = .{ .surface = surface, .dcomp = h.dcomp, .w = sf.tree_shadow.w, .h = sf.tree_shadow.h, .key = key };
}

/// The sync's half: hang the kept picture as `sv` under `h`'s shadow root
/// when it is the one `key` would render; true when it did. A kept picture
/// that does not fit is let go, and the caller renders.
pub fn reuse(kept: *Kept, h: *Host, sv: *ShadowVis, key: shadow_layer.Key) bool {
    if (!kept.held()) return false;
    defer kept.release();
    if (!kept.fits(h.dcomp, key)) return false;
    // A visual a host's earlier tree held is only references now.
    if (sv.live()) {
        if (h.shadowCurrent(sv)) return false;
        Host.releaseShadow(sv);
    }
    const root = h.shadow_root orelse return false;
    const vis = hang(h, root, kept.surface.?) catch {
        log.warn("kept card shadow could not be hung again; rendering it", .{});
        return false;
    };
    // The surface's reference moves to `sv`; the release above takes only
    // the device's.
    sv.* = .{ .visual = vis[0], .effect = vis[1], .surface = kept.surface, .w = kept.w, .h = kept.h, .desk_gen = h.desk_gen, .opacity = 0 };
    kept.surface = null;
    h.commit_pending = true;
    log.info("pane shadow picture hung again, kept over the park {d}x{d}", .{ sv.w, sv.h });
    return true;
}

/// A new visual for `surface` at the bottom of `root`, at opacity 0 until
/// `shadowShow` - as `Host.uploadShadow` makes one.
fn hang(h: *Host, root: Obj, surface: Obj) chrome_comp.Error![2]Obj {
    const vis = try h.newVisual();
    errdefer chrome_comp.release(vis);
    var e: ?Obj = null;
    try check(slot(*const fn (Obj, *?Obj) callconv(.winapi) HRESULT, h.dcomp, chrome_comp.slot_dcomp_device_create_effect_group)(h.dcomp, &e));
    const effect = e orelse return error.ComFailed;
    errdefer chrome_comp.release(effect);
    try check(slot(*const fn (Obj, f32) callconv(.winapi) HRESULT, effect, chrome_comp.slot_dcomp_effect_set_opacity_float)(effect, 0));
    try check(slot(*const fn (Obj, ?Obj) callconv(.winapi) HRESULT, vis, chrome_comp.slot_dcomp_visual_set_effect)(vis, effect));
    try check(slot(*const fn (Obj, ?Obj) callconv(.winapi) HRESULT, vis, chrome_comp.slot_dcomp_visual_set_content)(vis, surface));
    try check(slot(*const fn (Obj, Obj, i32, ?Obj) callconv(.winapi) HRESULT, root, chrome_comp.slot_dcomp_visual_add_visual)(root, vis, chrome_comp.at_back, null));
    return .{ vis, effect };
}

test "T4658: a kept picture fits only its own key on its own device" {
    // `fits` reads no COM: the objects are never called.
    const dev_a: Obj = @ptrFromInt(0x1000);
    const dev_b: Obj = @ptrFromInt(0x2000);
    const surf: Obj = @ptrFromInt(0x3000);
    const key: shadow_layer.Key = .{ .w = 800, .h = 600, .shadow = 1, .scale = 1, .is_light = false, .glass = false };
    var k: Kept = .{ .surface = surf, .dcomp = dev_a, .w = 840, .h = 640, .key = key };
    try std.testing.expect(k.fits(dev_a, key));
    // Another device: the surface means nothing there.
    try std.testing.expect(!k.fits(dev_b, key));
    // The card grew while parked: a new picture.
    var wider = key;
    wider.w = 801;
    try std.testing.expect(!k.fits(dev_a, wider));
    // A neighbour moved next to it: the mask changed.
    var masked = key;
    masked.mask.n = 1;
    try std.testing.expect(!k.fits(dev_a, masked));
    // Nothing kept fits nothing.
    const empty: Kept = .{};
    try std.testing.expect(!empty.fits(dev_a, key));
    try std.testing.expect(!empty.held());
    k = .{};
}
