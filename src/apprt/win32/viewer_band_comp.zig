//! A composition-hosted viewer's address band as a visual over its page
//! (T4078, a step of T4074), on the window thread.
//!
//! With the page composition-hosted (the default since T4081) it is a visual in the window's pane
//! layer (T4077) and moves in the window's DirectComposition commit, but the
//! nav band is still GDI paint in the viewer host - an SLWA-layered child
//! window DWM composes on its own schedule - so page and bar could split the
//! other way. Every paint of the band (`ViewerNavBar.paintBuffered`, the bar's
//! own WM_PAINT and a drag-hidden bar's host paint alike) is uploaded here
//! into a visual directly in front of the page's container, and
//! `ViewerPane.placeCompPage` writes the band's offset before it places and
//! commits the page, so one commit carries both.
//!
//! The pane layer composes over every child window, so while the address
//! field is being edited its real EDIT would sit under the band: the band
//! shows its picture as pieces around the field (`viewer_comp.bandPieces`),
//! and the hole shows the GDI layer, where the live EDIT is. The GDI band
//! keeps painting underneath throughout: it is the same picture, and it is
//! what shows if any step here fails - logged once, and the pane's band
//! stays GDI for its life.
const std = @import("std");
const chrome_comp = @import("chrome_comp.zig");
const viewer_comp = @import("viewer_comp.zig");

const log = std.log.scoped(.viewer_band);

pub const Band = struct {
    vis: chrome_comp.BandVis = .{},
    /// A step failed on this pane: the band stays GDI (logged once).
    failed: bool = false,
    /// The band's size as last uploaded.
    w: i32 = 0,
    h: i32 = 0,
    /// Where the page's container was last placed, and whether it shows.
    x: i32 = 0,
    y: i32 = 0,
    shown: bool = false,
    placed: bool = false,
    /// The host's client size at that placement: the band never shows past
    /// it (`viewer_comp.bandExtent`).
    host_w: i32 = 0,
    host_h: i32 = 0,
    /// Whether the field is cut out now, for the log's on/off lines.
    holed: bool = false,
    /// Uploads since the pane's band went up, for the log.
    uploads: u32 = 0,

    pub fn live(self: *const Band, h: *const chrome_comp.Host) bool {
        return !self.failed and h.bandCurrent(&self.vis);
    }

    /// A paint of the band: `px` holds `hgt` rows `stride` pixels apart, the
    /// band its left `w` columns. The first one hangs the visual in front of
    /// `page`. Re-applies the placement with the new size and `hole`, and
    /// commits (or leaves it to the batch or hold the paint runs under).
    pub fn upload(self: *Band, h: *chrome_comp.Host, page: chrome_comp.Obj, id: []const u8, px: []const u32, stride: i32, w: i32, hgt: i32, hole: ?viewer_comp.Rect) void {
        if (self.failed) return;
        const first = !h.bandCurrent(&self.vis);
        h.bandUpload(&self.vis, page, px, stride, w, hgt) catch return self.fail(h, id);
        self.w = w;
        self.h = hgt;
        self.uploads +%= 1;
        if (first) log.info("viewer pane {s}: address band visual up in front of the page's container (T4078) {d}x{d}", .{ id, w, hgt });
        // A repaint re-clips the band to its new size and leaves its offset
        // to whoever moves the page: mid-drag the thread's pose is ahead of
        // `x`/`y` (the last layout pass), and writing that back with a commit
        // put the bar a step behind the page (T4078's night-window film).
        const moves = viewer_comp.bandUploadMoves(first);
        log.debug("viewer band upload pane={s} size={d}x{d} stride={d} uploads={d} moves={}", .{ id, w, hgt, stride, self.uploads, moves });
        if (self.placed) self.apply(h, id, hole, true, moves);
    }

    /// The page's container is about to be placed at (`x`, `y`): the band
    /// goes to the same offset, uncommitted, so the page's commit carries it.
    pub fn place(self: *Band, h: *chrome_comp.Host, id: []const u8, x: i32, y: i32, host_w: i32, host_h: i32, shown: bool, hole: ?viewer_comp.Rect) void {
        self.x = x;
        self.y = y;
        self.host_w = host_w;
        self.host_h = host_h;
        self.shown = shown;
        self.placed = true;
        self.apply(h, id, hole, false, true);
    }

    fn apply(self: *Band, h: *chrome_comp.Host, id: []const u8, hole: ?viewer_comp.Rect, commit_now: bool, move: bool) void {
        if (!self.live(h)) return;
        const ext = viewer_comp.bandExtent(self.w, self.h, self.host_w, self.host_h);
        const pieces = viewer_comp.bandPieces(ext[0], ext[1], self.shown, hole);
        const holed = self.shown and hole != null and !viewer_comp.isEmpty(viewer_comp.intersect(.{ .left = 0, .top = 0, .right = ext[0], .bottom = ext[1] }, hole.?));
        if (holed != self.holed) {
            self.holed = holed;
            if (holed) {
                const r = hole.?;
                log.info("viewer pane {s}: address band cuts the field out for the edit (T4078) field={d},{d},{d},{d}", .{ id, r.left, r.top, r.right, r.bottom });
            } else log.info("viewer pane {s}: address band whole again after the edit (T4078)", .{id});
        }
        h.bandPlace(&self.vis, if (move) .{ self.x, self.y } else null, pieces, commit_now) catch self.fail(h, id);
    }

    fn fail(self: *Band, h: *chrome_comp.Host, id: []const u8) void {
        const f = chrome_comp.Host.lastFailure();
        log.warn("viewer pane {s}: address band visual failed at {s}: hr=0x{x:0>8}; the band stays GDI (T4078)", .{ id, f.stage, chrome_comp.hex(f.hr) });
        self.failed = true;
        h.bandDrop(&self.vis);
    }

    /// Take the band down: off `h`'s tree when given, else only the
    /// references (a host that is gone or was rebuilt).
    pub fn drop(self: *Band, h: ?*chrome_comp.Host) void {
        if (h) |host| host.bandDrop(&self.vis) else chrome_comp.Host.releaseBand(&self.vis);
        self.placed = false;
        self.holed = false;
    }
};
