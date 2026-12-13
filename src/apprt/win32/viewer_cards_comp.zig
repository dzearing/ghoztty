//! A composition-hosted viewer's own cards over its page (T4084, a step of
//! T4074), on the window thread.
//!
//! With the page composition-hosted (the default since T4081) it is a visual in the window's pane
//! layer (T4077), and that layer composes over every child window - so the
//! find card, the contents card and whatever else the viewer host parents
//! over the page would sit under it. The host is a layered window whose
//! children all draw into its one surface, so a live mirror of that surface
//! (`Host.mirrorEnsure`, `CreateSurfaceFromHwnd`) hangs directly in front of
//! the page's container, clipped to the cards that are open right now
//! (`viewer_comp.cardPieces`), each piece rounded where its card's window
//! region rounds (T4094). DWM keeps the mirror current - the find
//! field's typing and caret included - so nothing is drawn into it, and
//! `ViewerPane.placeCompPage` places it with the page, in the page's commit.
//!
//! The address band is not one of these cards: it has its own visual, in
//! front of this one (T4078). Any failure logs once and leaves the cards
//! where they were, under the page, for the pane's life.
const std = @import("std");
const chrome_comp = @import("chrome_comp.zig");
const viewer_comp = @import("viewer_comp.zig");
const w32 = @import("win32.zig");

const log = std.log.scoped(.viewer_cards);

pub const Cards = struct {
    vis: chrome_comp.BandVis = .{},
    /// A step failed on this pane: the cards stay under the page (logged once).
    failed: bool = false,
    /// How many cards the last placement showed, for the on/off log lines.
    shown_n: usize = 0,
    /// Cards past `viewer_comp.max_cards` were seen (logged once).
    overflow_logged: bool = false,
    /// The pieces the last `viewer card piece` lines described (T4094).
    logged: [viewer_comp.max_cards]viewer_comp.Piece = .{viewer_comp.Piece{}} ** viewer_comp.max_cards,
    /// The T4084 negative-control knob was read (debug builds only).
    knob_read: bool = false,

    pub fn live(self: *const Cards, h: *const chrome_comp.Host) bool {
        return !self.failed and h.bandCurrent(&self.vis);
    }

    /// Put the mirror at the page container's offset (`x`, `y`), showing
    /// `cards` (host-client pixels). With no card to show it is not made at
    /// all, and one already made shows nothing. Uncommitted when `commit_now`
    /// is false: the page's commit carries it.
    pub fn place(self: *Cards, h: *chrome_comp.Host, page: chrome_comp.Obj, src: w32.HWND, id: []const u8, x: i32, y: i32, host_w: i32, host_h: i32, shown: bool, cards: []const viewer_comp.Card, commit_now: bool) void {
        if (self.failed) return;
        if (!self.knob_read) {
            self.knob_read = true;
            if (viewer_comp.cardMirrorWithheld()) {
                self.failed = true;
                log.info("viewer pane {s}: card mirror withheld by {s}; the cards stay under the page (T4084 negative control)", .{ id, viewer_comp.no_card_mirror_test_knob });
                return;
            }
        }
        var dropped: usize = 0;
        const pieces = viewer_comp.cardPieces(cards, host_w, host_h, shown, &dropped);
        var n: usize = 0;
        for (pieces) |p| {
            if (!viewer_comp.isEmpty(p.rect)) n += 1;
        }
        if (dropped > 0 and !self.overflow_logged) {
            self.overflow_logged = true;
            log.warn("viewer pane {s}: {d} card(s) past the mirror's {d} stay under the page (T4084)", .{ id, dropped, viewer_comp.max_cards });
        }
        if (n == 0 and !h.bandCurrent(&self.vis)) {
            self.note(id, 0);
            return;
        }
        const first = !h.bandCurrent(&self.vis);
        h.mirrorEnsure(&self.vis, page, src) catch return self.fail(h, id);
        if (first) log.info("viewer pane {s}: card mirror up in front of the page's container (T4084)", .{id});
        h.mirrorPlace(&self.vis, .{ x, y }, pieces, commit_now) catch return self.fail(h, id);
        // On a change of count or of any corner's radius - not on every
        // move, which a divider drag makes many of.
        if (n != self.shown_n or !sameRadii(pieces, self.logged)) {
            self.logged = pieces;
            for (pieces[0..n]) |p| log.debug("viewer card piece pane={s} rect={d},{d},{d},{d} radii={d:.1},{d:.1},{d:.1},{d:.1}", .{ id, p.rect.left, p.rect.top, p.rect.right, p.rect.bottom, p.radii[0], p.radii[1], p.radii[2], p.radii[3] });
        }
        self.note(id, n);
    }

    fn sameRadii(a: [viewer_comp.max_cards]viewer_comp.Piece, b: [viewer_comp.max_cards]viewer_comp.Piece) bool {
        for (a, b) |x, y| if (!std.meta.eql(x.radii, y.radii)) return false;
        return true;
    }

    fn note(self: *Cards, id: []const u8, n: usize) void {
        if (n == self.shown_n) return;
        self.shown_n = n;
        log.info("viewer pane {s}: {d} card(s) shown over the page (T4084)", .{ id, n });
    }

    fn fail(self: *Cards, h: *chrome_comp.Host, id: []const u8) void {
        const f = chrome_comp.Host.lastFailure();
        log.warn("viewer pane {s}: card mirror failed at {s}: hr=0x{x:0>8}; the cards stay under the page (T4084)", .{ id, f.stage, chrome_comp.hex(f.hr) });
        self.failed = true;
        h.bandDrop(&self.vis);
    }

    /// Take the mirror down: off `h`'s tree when given, else only the
    /// references (a host that is gone or was rebuilt).
    pub fn drop(self: *Cards, h: ?*chrome_comp.Host) void {
        if (h) |host| host.bandDrop(&self.vis) else chrome_comp.Host.releaseBand(&self.vis);
        self.shown_n = 0;
        self.logged = .{viewer_comp.Piece{}} ** viewer_comp.max_cards;
    }
};
