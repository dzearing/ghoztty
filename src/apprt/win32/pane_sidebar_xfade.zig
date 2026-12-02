//! A list transition running on the pane sidebar's panel (T1880): what kind
//! it is, when it started, and the picture of the frame it leaves from. The
//! curve and the pixel math are `pane_sidebar_transition`; this is the GDI
//! side that holds the picture.

const std = @import("std");
const Dib32 = @import("dib32.zig");
const tr = @import("pane_sidebar_transition.zig");

pub const Kind = union(enum) {
    /// The scope switch; true going to all windows.
    scope: bool,
    fold: Fold,
    /// Many groups folding, or unfolding, at once (T2349): a drag's lift and
    /// its drop.
    folds: Folds,
};

/// A fold of many groups at once (T2349): the bands that fold, measured in
/// the tall frame, which way they go, and how far the list was scrolled. A
/// scroll that moved under it lands it.
pub const Folds = struct {
    bands: [tr.max_bands]tr.Band = undefined,
    count: usize = 0,
    opening: bool,
    scroll: i32,

    pub fn slice(self: *const Folds) []const tr.Band {
        return self.bands[0..self.count];
    }
};

/// A fold, as the list stood before it: the folded head's index and bottom,
/// how far down the list's content reached, and how far it was scrolled. The
/// frame after is measured against these at paint time; when the head moved
/// (the list re-scrolled under the fold) the transition is dropped and the
/// fold simply lands.
pub const Fold = struct {
    head: usize,
    y0: i32,
    bottom: i32,
    scroll: i32,
};

/// The column collapsing or expanding (T2291): the width it is leaving from
/// and the one it goes to, and the picture it left (`old_w` x `h`). The
/// column is drawn `tr.columnWidthAt` wide meanwhile, the two frames
/// crossfading in it (`tr.composeColumn`).
pub const Column = struct {
    start_ms: u64 = 0,
    from_w: i32,
    to_w: i32,
    h: i32,
    old: ?Dib32 = null,
    /// How long it runs: `tr.column_ms`, or the stretched one an acceptance
    /// script asks for (`GHOZTTY_SIDEBAR_COLUMN_MS`) to catch it mid-glide.
    ms: u64 = tr.column_ms,
    /// What it has put on screen so far (T2401), logged as it lands.
    frames: tr.Frames = .{},
    /// Whether its clock has been anchored at its first frame (T2401).
    anchored: bool = false,
    /// Whether it follows the grid's glide (T2406) rather than its own
    /// clock: its width is the grid's leading edge less the gutter at every
    /// grid step, and it lands when the grid's glide does. Off when there is
    /// no grid glide to follow; then it eases alone, on its own clock.
    following: bool = false,
    /// A glide handed to the compositor (T2827,
    /// `Window.declareSidebarColumn`), asked once, on its first grid step -
    /// or, on its own clock, its first frame (T2856):
    /// whether it was tried, whether it took, and the width the column's
    /// window holds meanwhile - placed once, never past the narrower of the
    /// two widths, under the visual that draws the glide. A change of where
    /// it goes takes it back to steps.
    declare_tried: bool = false,
    declared: bool = false,
    hold_w: i32 = 0,
    /// What the compositor was handed (T2856), so a landing that moves
    /// mid-glide is declared again from the edge it has reached rather than
    /// handed back to steps: when, from which width, toward which, and the
    /// follower's time constant (0 for a column on its own clock, whose edge
    /// is its clock's).
    decl_t0: ?std.time.Instant = null,
    decl_w0: i32 = 0,
    decl_to_w: i32 = 0,
    decl_tau_s: f64 = 0,
    /// The frame it goes to (`new_w` x `h`), drawn once and kept for the
    /// glide (T2403): re-rendering the whole panel every frame cost 8-11 ms
    /// against an 8.3 ms period at 120 Hz. Drawn again only when the width
    /// it goes to changes or what it shows does (`dropFrames`).
    new: ?Dib32 = null,
    new_w: i32 = 0,
    /// The window's backdrop where neither frame reaches, and the frame put
    /// together over it - both `buf_w` wide, the widest the column is drawn
    /// in this glide - kept the same way. Per frame the glide only composes.
    under: ?Dib32 = null,
    out: ?Dib32 = null,
    buf_w: i32 = 0,
    /// The two pictures a declared glide hands the compositor (T2872): the
    /// frame it left over the backdrop, then the frame it goes to, the
    /// narrower of them with its card widened - `pics_w` x `2 * h`, opaque.
    /// Made when the glide starts, so its declaration on the grid's first
    /// step only uploads them and goes up a frame sooner; `pics_inset` is
    /// how far inside the column's edge the card reads as ending.
    pics: ?Dib32 = null,
    pics_w: i32 = 0,
    pics_inset: i32 = 0,
    /// How many times the new frame was drawn, logged as the glide lands.
    drawn: u32 = 0,

    pub fn progress(self: *const Column, now_ms: u64) f64 {
        return tr.progress(now_ms -| self.start_ms, self.ms);
    }

    pub fn widthAt(self: *const Column, now_ms: u64) i32 {
        return tr.columnWidthAt(self.from_w, self.to_w, self.progress(now_ms));
    }

    pub fn done(self: *const Column, now_ms: u64) bool {
        return now_ms -| self.start_ms >= self.ms;
    }

    /// Forget the kept frames, so the next frame draws them afresh: what the
    /// column shows, or what it shows over, changed mid-glide.
    pub fn dropFrames(self: *Column) void {
        inline for (.{ "new", "under", "out", "pics" }) |f| {
            if (@field(self, f)) |d| d.destroy();
            @field(self, f) = null;
        }
        self.new_w = 0;
        self.buf_w = 0;
        self.pics_w = 0;
    }

    pub fn deinit(self: *Column) void {
        if (self.old) |d| d.destroy();
        self.old = null;
        self.dropFrames();
    }
};

pub const Xfade = struct {
    kind: Kind,
    start_ms: u64 = 0,
    w: i32,
    h: i32,
    old: ?Dib32 = null,
    /// The compositor was asked to play it (T2802): once, on its first
    /// frame.
    comp_tried: bool = false,
    /// It is on the compositor now; paints are the plain frame under it.
    on_comp: bool = false,
    /// Frames the UI thread composed itself, logged as it lands: 0 when the
    /// compositor played it all.
    ui_steps: u32 = 0,

    pub fn duration(self: *const Xfade) u64 {
        return switch (self.kind) {
            .scope => tr.scope_ms,
            .fold, .folds => tr.fold_ms,
        };
    }

    pub fn deinit(self: *Xfade) void {
        if (self.old) |d| d.destroy();
        self.old = null;
    }
};
