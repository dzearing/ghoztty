//! Pure drop resolution for rearrange-mode pane drags (T1528). No OS imports,
//! so these unit tests run in every app-runtime lane (the split_geometry.zig
//! pattern).
//!
//! Mac parity: this is `macos/Sources/Features/Splits/PaneDropResolver.swift`
//! (b18ee2d77), ported behavior-for-behavior. A screen point plus a SET of
//! candidate windows goes in, and the drop that point currently means comes
//! out as a VALUE — producing one touches nothing, which is what lets the same
//! answer drive both the live drop highlight (T1531) and the commit.
//!
//! Taking a set of windows rather than one is deliberate and is what makes
//! cross-tab and cross-window dragging (T1532) one code path instead of a
//! second one bolted on later: a resolver that knew about a single window
//! would have to be rewritten to learn about two. Applying a resolved target
//! is the tree-rearrange half's job (T1529).
//!
//! **Coordinate space is the one deliberate divergence from the Swift.**
//! AppKit screen coordinates grow UPWARD, so Mac's "nearer the top" is a
//! LARGER y and its pane rects are y-up; win32 screen coordinates grow
//! DOWNWARD, so every up/down comparison inverts here. Rects follow the win32
//! `RECT` convention — `left`/`top` inclusive, `right`/`bottom` exclusive.
//!
//! Distances are in PHYSICAL PIXELS, so the constants Mac states in points
//! are scaled through `Metrics.forScale` rather than baked, the same way
//! `split_geometry.bandPx` does it.

const std = @import("std");
const testing = std.testing;
const pane_id = @import("../ipc/pane_id.zig");

/// A point in screen coordinates, physical pixels, y growing downward.
pub const Point = struct {
    x: i32,
    y: i32,
};

/// A screen rectangle in win32 `RECT` terms: `right`/`bottom` are exclusive.
pub const Rect = struct {
    left: i32,
    top: i32,
    right: i32,
    bottom: i32,

    pub fn width(self: Rect) i32 {
        return self.right - self.left;
    }

    pub fn height(self: Rect) i32 {
        return self.bottom - self.top;
    }

    pub fn contains(self: Rect, p: Point) bool {
        return p.x >= self.left and p.x < self.right and
            p.y >= self.top and p.y < self.bottom;
    }
};

/// Which side of a pane (or of the window) the dragged pane lands on.
///
/// Spelled the way `apprt.action.SplitDirection` and Mac's
/// `SplitTree.NewDirection` are, so the drag half can hand a resolved side
/// straight to the tree mutation without a translation table.
pub const Side = enum {
    left,
    right,
    up,
    down,
};

/// Names the window a drop lands in without holding one.
///
/// The resolver is pure, so it must not hold an `HWND` or a `Window` — the
/// caller passes `@intFromPtr(hwnd)` and maps the answer back itself, and a
/// test fabricates window identities out of small integers.
pub const WindowRef = u64;

/// What a pane drag would do if the button were released right now.
pub const Target = union(enum) {
    /// Split `pane` on `side`, putting the dragged pane there.
    split: struct { window: WindowRef, pane: []const u8, side: Side },

    /// Exchange the dragged pane and `pane` in place.
    swap: struct { window: WindowRef, pane: []const u8 },

    /// Insert at the TOP level of the window's tree, on `side`, so the
    /// dragged pane spans the full width or height of the window.
    top_level: struct { window: WindowRef, side: Side },

    /// Move the pane into a new tab of its own, at `index` in the tab strip.
    new_tab: struct { window: WindowRef, index: usize },

    /// Move the pane into a new window at this screen point. This is what
    /// "released over nothing" means.
    new_window: Point,

    /// Stash the dragged pane in this window's pane sidebar at `index`, 0
    /// being the top of the stash (T1844, Mac `.stash(window:index:)`).
    stash: struct { window: WindowRef, index: usize },

    /// Place the dragged pane at `index` of this window's pane sidebar LIST -
    /// the list only, never the grid (T2303, Mac `.sidebarOrder`). A pane
    /// already on that grid just moves in the list; a stashed one comes out of
    /// the tray first; another tab's or window's joins this one.
    sidebar_order: struct { window: WindowRef, index: usize },

    /// Send the pane into the grid of the window tab a rail tile stands for
    /// (T2449, Mac `.joinWindow`): a cross-window move without dragging across
    /// the screen. `tab` is that tab's key, since a Windows window holds tabs
    /// where Mac's tab IS a window; `host` is the window whose sidebar shows
    /// the tile, and `rect` the tile, which lights itself as the target.
    join_window: struct { window: WindowRef, tab: u64, host: WindowRef, rect: Rect },

    /// A strip dragged along its own row (T2128, Mac `.reorder`): move the
    /// pane to `side` of the row's item made of the panes `beside`. `caret`
    /// is the insertion line to draw, in screen coordinates.
    reorder: struct { window: WindowRef, beside: []const []const u8, side: Side, caret: Rect },

    /// A strip dragged to a screen's edge (T2128, Mac `.tile`): a new window
    /// holding the pane, covering `frame` - that half of the screen's work
    /// area.
    tile: Rect,

    /// Put the pane in the gap of a divider (T2704, Mac `.insert`), between
    /// the panes `before` and `after` it on the divider's own axis. `landing`
    /// is where it would show, in screen coordinates.
    insert: struct {
        window: WindowRef,
        before: []const []const u8,
        after: []const []const u8,
        layout: RowDirection,
        landing: Rect,
    },

    /// Make the pane a tab of the place whose header is under the pointer
    /// (T4277, Mac `.tab`): at `index` in that place's tab order, beside
    /// `anchor`, the pane on show there. `caret` is where the slot draws, in
    /// screen coordinates.
    tab: struct { window: WindowRef, anchor: []const u8, index: usize, caret: Rect },

    /// The window this target lands in, or null for a brand new one.
    pub fn window(self: Target) ?WindowRef {
        return switch (self) {
            .tab => |s| s.window,
            .insert => |s| s.window,
            .split => |s| s.window,
            .swap => |s| s.window,
            .top_level => |s| s.window,
            .new_tab => |s| s.window,
            .new_window => null,
            .stash => |s| s.window,
            .sidebar_order => |s| s.window,
            .join_window => |s| s.window,
            .reorder => |s| s.window,
            .tile => null,
        };
    }
};

/// One leaf pane's screen rectangle, keyed by its `$GHOZTTY_PANE_ID`.
pub const PaneRect = struct {
    id: []const u8,
    rect: Rect,
};

/// Everything the resolver needs to know about ONE candidate window.
///
/// All rects are in SCREEN coordinates, because that is the only space a
/// cross-window drag has in common — two windows share no client space.
pub const Candidate = struct {
    window: WindowRef,

    /// Front-to-back ordering, 0 = frontmost. Decides which window owns a
    /// point that two overlapping windows both contain.
    z_order: u32,

    /// The split-tree area: the window's client rect minus the chrome.
    content_rect: Rect,

    /// The WHOLE window, chrome and borders included (T1538).
    ///
    /// Only used to decide which window OWNS an overlapped point — no drop is
    /// ever resolved against it. Without it a point on a window's caption
    /// belongs to no window, which reads as "over nothing" and makes a NEW
    /// window out of a release on a title bar; with two windows it would also
    /// hand the point to whatever window happens to lie behind.
    ///
    /// Optional because a caller that has only measured the split area is
    /// still answerable — it just cannot claim its own chrome.
    frame_rect: ?Rect = null,

    /// Every leaf pane's frame.
    pane_rects: []const PaneRect,

    /// The tab strip, when this window is showing one.
    tab_bar_rect: ?Rect = null,

    /// Tab buttons in visual order, left to right.
    tab_button_rects: []const Rect = &.{},

    /// The pane sidebar (T1844): the pinned panel, the mini rail's column, or
    /// the rail's card opened over the grid. Null while the sidebar is hidden
    /// - a sidebar the user hid outright is not a target.
    sidebar_rect: ?Rect = null,

    /// The stashed rows (or rail tiles), top to bottom. Only their vertical
    /// midpoints are read: the stash index is the gap nearest the pointer.
    stash_row_rects: []const Rect = &.{},

    /// The sidebar's LIST rows - this window's panes on the grid, in the
    /// list's order (T2303). Only their ids and vertical midpoints are read.
    pane_row_rects: []const PaneRect = &.{},

    /// Where the tray begins (T2303, Mac `trayTop`): the hairline between the
    /// list and the stash. Above it a drop places the pane in the list, at or
    /// below it the drop stashes. Null - no tray geometry - makes the whole
    /// sidebar the tray, as before the list had an order of its own.
    tray_top: ?i32 = null,

    /// The collapsed all-windows rail's tiles that stand for OTHER window
    /// tabs (T2449, Mac `windowGroups`): a drop on one joins that tab. This
    /// window's own tile is left out, so a drop there is the tray's.
    window_tiles: []const WindowTile = &.{},

    /// The dividers between its panes (T2704), from `dividerFor`.
    dividers: []const Divider = &.{},

    /// The pane headers of the places on show (T4277), each a drop target
    /// that makes the dragged pane a tab there. Only places on show: no
    /// hidden tab's, stashed or minimized pane's header.
    headers: []const Header = &.{},
};

/// One place's pane header as a tab drop target (T4277, Mac
/// `PaneHeaderMarker`), in screen coordinates.
pub const Header = struct {
    /// The whole header band: where the pointer means this place's tabs.
    band: Rect,
    /// Its tabs where they REST, in tab order - a place of one pane is one
    /// tab, its title. The drop index is read against these, never against
    /// tabs sliding aside, so it cannot oscillate.
    tabs: []const Rect,
    /// The pane of each tab, in the same order.
    ids: []const []const u8,
    /// The pane on show in the place: the one a new tab joins beside.
    shown: []const u8,
};

/// A rail tile standing for another window tab (T2449), in screen coordinates.
pub const WindowTile = struct {
    window: WindowRef,
    tab: u64,
    rect: Rect,
};

/// How much of a divider's split a pane dropped on it takes (T2704, Mac
/// `SplitTree.insertShare`). The preview's landing rect and the commit's
/// ratios are both derived from this one constant.
pub const insert_share: f32 = 1.0 / 3.0;

/// A divider a pane can be dropped on, in screen coordinates (T2704, Mac
/// `PaneDropCandidate.Divider`).
pub const Divider = struct {
    /// Where the pointer means this divider.
    rect: Rect,
    /// The middle of the gap, along the divider: zero-thick on its axis.
    line: Rect,
    /// Where a pane dropped here shows.
    landing: Rect,
    /// The panes either side of it: left then right, or top then bottom.
    before: []const []const u8,
    after: []const []const u8,
    /// `horizontal` is a left|right split, whose divider runs top to bottom.
    layout: RowDirection,
};

/// The divider between two sides of a split, or null when there is no gap
/// to drop in (Mac `Divider.all`, one split at a time).
///
/// `before` and `after` name the panes of each side; only the ones `rects`
/// has are counted, so a side with nothing on screen has no divider. Panes
/// overlapping in a stack have no gap either: the sides must not overlap by
/// more than a pixel. The returned divider borrows `before`/`after`.
pub fn dividerFor(
    layout: RowDirection,
    before: []const []const u8,
    after: []const []const u8,
    rects: []const PaneRect,
    metrics: Metrics,
) ?Divider {
    const b = boundsOf(before, rects) orelse return null;
    const a = boundsOf(after, rects) orelse return null;
    const across: Rect = .{
        .left = @min(b.left, a.left),
        .top = @min(b.top, a.top),
        .right = @max(b.right, a.right),
        .bottom = @max(b.bottom, a.bottom),
    };
    const reach_min = metrics.divider_reach;
    switch (layout) {
        .horizontal => {
            const start = b.right;
            const end = a.left;
            if (end < start - 1) return null;
            const mid = @divFloor(start + end, 2);
            const reach = @max(reach_min, @divFloor(end - start, 2));
            const left = across.left + shrink(mid - across.left);
            return .{
                .rect = .{ .left = mid - reach, .top = across.top, .right = mid + reach, .bottom = across.bottom },
                .line = .{ .left = mid, .top = across.top, .right = mid, .bottom = across.bottom },
                .landing = .{ .left = left, .top = across.top, .right = left + share(across.width()), .bottom = across.bottom },
                .before = before,
                .after = after,
                .layout = layout,
            };
        },
        .vertical => {
            // y grows DOWNWARD, so the gap runs from `before`'s bottom to
            // `after`'s top - the Swift reads it the other way up.
            const start = b.bottom;
            const end = a.top;
            if (end < start - 1) return null;
            const mid = @divFloor(start + end, 2);
            const reach = @max(reach_min, @divFloor(end - start, 2));
            const top = across.top + shrink(mid - across.top);
            return .{
                .rect = .{ .left = across.left, .top = mid - reach, .right = across.right, .bottom = mid + reach },
                .line = .{ .left = across.left, .top = mid, .right = across.right, .bottom = mid },
                .landing = .{ .left = across.left, .top = top, .right = across.right, .bottom = top + share(across.height()) },
                .before = before,
                .after = after,
                .layout = layout,
            };
        },
    }
}

/// `v` scaled by `insert_share`.
fn share(v: i32) i32 {
    return @intFromFloat(@round(@as(f32, @floatFromInt(v)) * insert_share));
}

/// `v` scaled by what is left after `insert_share`.
fn shrink(v: i32) i32 {
    return @intFromFloat(@round(@as(f32, @floatFromInt(v)) * (1 - insert_share)));
}

/// The union of the rects `rects` has for `ids`, or null when it has none.
fn boundsOf(ids: []const []const u8, rects: []const PaneRect) ?Rect {
    var out: ?Rect = null;
    for (ids) |id| {
        const r = for (rects) |p| {
            if (pane_id.eql(p.id, id)) break p.rect;
        } else continue;
        out = if (out) |o| .{
            .left = @min(o.left, r.left),
            .top = @min(o.top, r.top),
            .right = @max(o.right, r.right),
            .bottom = @max(o.bottom, r.bottom),
        } else r;
    }
    return out;
}

/// The pixel distances the resolution rules are stated in.
///
/// Mac names these in points against a fixed 1pt-per-unit space; a win32
/// window can be on a 100%, 125%, 150% or 200% monitor, so a baked pixel
/// count would make the swap target a third of a pane on one monitor and a
/// twentieth of it on another.
pub const Metrics = struct {
    /// How far inside the window's content edge the top-level insert band
    /// reaches. Mac: 28pt.
    edge_band: i32,

    /// Floor on the swap rectangle's width and height, so a narrow pane still
    /// has a hittable center. Mac: 44pt.
    swap_minimum: i32,

    /// How far in from a screen's edge a dragged strip tiles to it (T2128).
    /// Mac: 12pt - narrower than the window edge band, so a window that fills
    /// the screen keeps its own edges just inside.
    screen_edge_band: i32 = 12,

    /// How far a strip's slot reaches into the cards either side of its
    /// gutter. Mac: 24pt - a strip is 36pt, so the slots either side of one
    /// meet across it.
    slot_reach: i32 = 24,

    /// How thick a slot's insertion caret is. Mac: 3pt.
    slot_caret: i32 = 3,

    /// How far either side of the middle of a gap the pointer means its
    /// divider (T2704). Mac: 10pt - gutters are thinner than a pointer is
    /// accurate.
    divider_reach: i32 = 10,

    /// The swap rectangle is this fraction of each of the pane's dimensions
    /// before the floor and the cap apply.
    pub const swap_fraction: f32 = 0.34;

    /// ...and never more than this fraction of them, so a small pane does not
    /// become mostly swap. The cap is applied AFTER the floor and therefore
    /// wins on a pane too small for both, which is Mac's order.
    pub const swap_maximum_fraction: f32 = 0.60;

    /// Below `edge_band * this` on either axis the edge band is suppressed
    /// entirely. A band on all four sides of a tiny window would tile the
    /// whole thing, leaving no way to reach a pane's own zones — the band is
    /// a refinement of pane targeting, so it must never eat all of it.
    pub const minimum_window_bands: i32 = 4;

    pub fn forScale(scale: f32) Metrics {
        return .{
            .edge_band = scaled(28, scale),
            .swap_minimum = scaled(44, scale),
            .screen_edge_band = scaled(12, scale),
            .slot_reach = scaled(24, scale),
            .slot_caret = scaled(3, scale),
            .divider_reach = scaled(10, scale),
        };
    }

    /// The smallest content rect on which the edge band still applies.
    pub fn minimumWindowForEdgeBand(self: Metrics) i32 {
        return self.edge_band * minimum_window_bands;
    }
};

fn scaled(points: i32, scale: f32) i32 {
    const v: f32 = @round(@as(f32, @floatFromInt(points)) * scale);
    return @max(@as(i32, @intFromFloat(v)), 1);
}

/// Where a point falls within a single pane.
pub const PaneZone = union(enum) {
    edge: Side,
    center,
};

/// The drop `point` currently means, or null for "nothing would happen" —
/// over a window of ours but not over any target (a divider), or over the
/// dragged pane itself.
///
/// `dragged` is the pane being moved, compared case-insensitively the way
/// every other pane-id comparison in this apprt is.
pub fn resolve(
    point: Point,
    candidates: []const Candidate,
    dragged: []const u8,
    metrics: Metrics,
) ?Target {
    // ONE window owns the point: the frontmost of ours that covers it at all,
    // strip or content. Everything below is then answered against that window
    // alone.
    //
    // The strip used to be searched across the whole candidate SET before the
    // content was looked at, which is invisible with one window and wrong with
    // two (T1538): a point over the front window's panes is also, quite often,
    // a point over the tab strip of a window sitting BEHIND it, and the drop
    // would open a tab in the window the user could not even see.
    const candidate = frontmost(candidates, point, windowHit) orelse {
        // Over no window of ours at all.
        return .{ .new_window = point };
    };

    // The tab strip sits outside the content rect and outranks it: it is
    // chrome, and a point on it is never also a point on a pane.
    if (tabBarContains(candidate, point)) {
        return .{ .new_tab = .{
            .window = candidate.window,
            .index = tabIndexAt(candidate, point),
        } };
    }

    // The sidebar next (T1844, Mac's precedence: tab bar, sidebar, edge band,
    // panes). It is chrome over the content - the rail's card opens OVER the
    // grid - so a point on it never also means a pane: above the tray it
    // places the pane in the list, in the tray it stashes (T2303).
    if (sidebarContains(candidate, point)) return sidebarHit(candidate, point, dragged);

    // Over the window but on neither the strip nor the split area — a border,
    // or the run of caption a strip does not claim. Nothing: a drop there is
    // not a request for a window of its own, it is a miss.
    if (!contentHit(candidate, point)) return null;

    // A pane header makes the pane a tab there (T4277, Mac: `.tab` resolves
    // before the window's edge band, which runs across the top row's
    // headers). On a header the answer is the header's, even when it is
    // "nothing": dropped back where it already is.
    for (candidate.headers) |hd| {
        if (!hd.band.contains(point)) continue;
        return headerTarget(candidate.window, hd, point, dragged, metrics);
    }

    // The window edge beats the pane under it. Dropping at the very edge of a
    // window reads as "put it down the whole side", which a pane's own
    // half-split cannot express.
    if (edgeBandSide(point, candidate.content_rect, metrics)) |side| {
        return .{ .top_level = .{ .window = candidate.window, .side = side } };
    }

    // A divider reaches a little over the panes either side of it, so it
    // comes before them (T2704). Where two meet, the nearer one.
    var nearest: ?Divider = null;
    for (candidate.dividers) |dv| {
        if (!dv.rect.contains(point)) continue;
        if (nearest) |n| {
            if (distanceSq(point, lineRect(dv.line)) >= distanceSq(point, lineRect(n.line))) continue;
        }
        nearest = dv;
    }
    if (nearest) |dv| return .{ .insert = .{
        .window = candidate.window,
        .before = dv.before,
        .after = dv.after,
        .layout = dv.layout,
        .landing = dv.landing,
    } };

    const pane = blk: {
        for (candidate.pane_rects) |p| {
            if (p.rect.contains(point)) break :blk p;
        }
        // Inside the window but between panes, on no divider. Nothing.
        break :blk null;
    } orelse return null;

    // A pane cannot be dropped onto itself: every zone of it is a no-op, and
    // a swap with itself is not a swap.
    if (pane_id.eql(pane.id, dragged)) return null;

    return switch (paneZone(point, pane.rect, metrics)) {
        .center => .{ .swap = .{ .window = candidate.window, .pane = pane.id } },
        .edge => |side| .{ .split = .{
            .window = candidate.window,
            .pane = pane.id,
            .side = side,
        } },
    };
}

/// Where in `tabs` a pane dropped at `x` joins (T4277, Mac): before the
/// first tab whose middle is right of the pointer, else at the end. `tabs`
/// are where they REST, so the answer depends on the pointer alone.
pub fn headerIndexAt(tabs: []const Rect, x: i32) usize {
    for (tabs, 0..) |r, i| {
        if (x < r.left + @divFloor(r.width(), 2)) return i;
    }
    return tabs.len;
}

/// The tab drop `point` means on header `hd`, or null when it would leave
/// the pane where it is: its own place's header, either side of its own
/// tab (Mac: dropped back where it is, nothing happens and no slot shows).
pub fn headerTarget(
    window: WindowRef,
    hd: Header,
    point: Point,
    dragged: []const u8,
    metrics: Metrics,
) ?Target {
    if (hd.tabs.len == 0 or hd.tabs.len != hd.ids.len) return null;
    const index = headerIndexAt(hd.tabs, point.x);
    for (hd.ids, 0..) |id, k| {
        if (!pane_id.eql(id, dragged)) continue;
        // A lone place's own header: there is nothing to be a tab of.
        if (hd.ids.len == 1) return null;
        if (index == k or index == k + 1) return null;
    }
    return .{ .tab = .{
        .window = window,
        .anchor = hd.shown,
        .index = index,
        .caret = headerCaret(hd, index, metrics),
    } };
}

/// A place named by another of its tabs (T4314, Mac
/// `PaneDropCandidate.renaming`): the tab on show being dragged out of its
/// place leaves the place there, shown by the tab that takes over (`heir`).
/// Every target on it - its edges, the dividers beside it, its header - is
/// then the place's, so `old` (the dragged tab) is renamed `new` in the
/// window's pane rects, BEFORE the dividers are read off them, and as the
/// header's pane on show. The header's own tab ids keep the dragged one, so
/// a drop either side of its own tab is still nothing.
pub fn renamePlace(rects: []PaneRect, headers: []Header, old: []const u8, new: []const u8) void {
    for (rects) |*r| {
        if (pane_id.eql(r.id, old)) r.id = new;
    }
    for (headers) |*h| {
        if (pane_id.eql(h.shown, old)) h.shown = new;
    }
}

/// The slot's caret for a drop at `index` of `hd`: a bar the band's height,
/// centred on the seam before tab `index` (after the last tab when it
/// appends).
pub fn headerCaret(hd: Header, index: usize, metrics: Metrics) Rect {
    const seam = if (index < hd.tabs.len) hd.tabs[index].left else hd.tabs[hd.tabs.len - 1].right;
    const w = metrics.slot_caret;
    const left = seam - @divFloor(w, 2);
    return .{ .left = left, .top = hd.band.top, .right = left + w, .bottom = hd.band.bottom };
}

/// The tab currently under the pointer, for T1532's long-hover timer that
/// switches tabs mid-drag.
///
/// Separate from `resolve` because it is a *dwell* result, not a drop: the
/// same point simultaneously means "release here to make a new tab" and "rest
/// here to open that tab".
pub fn hoveredTab(point: Point, candidates: []const Candidate) ?TabHit {
    // The same ownership rule `resolve` applies (T1543): the frontmost window
    // that covers the point AT ALL answers, so a strip lying under another
    // window's panes names no tab. It used to pick the frontmost STRIP, which
    // was harmless while only the drag's own window was ever asked - and
    // would open a tab in a window the user cannot see once every window is.
    const candidate = frontmost(candidates, point, windowHit) orelse return null;
    if (!tabBarContains(candidate, point)) return null;
    for (candidate.tab_button_rects, 0..) |r, i| {
        if (r.contains(point)) return .{ .window = candidate.window, .index = i };
    }
    // The strip's background or its "+" button names no tab.
    return null;
}

pub const TabHit = struct {
    window: WindowRef,
    index: usize,
};

/// Which candidate OWNS the point - the frontmost window that covers it at
/// all, by the same rule `resolve` uses - as an index into `candidates`.
///
/// A pane drag brings a window's sidebar into the drag the first time the
/// pointer is over that window (T3178, Mac 343b000e8): every sidebar lists
/// every window's panes in all-windows mode, so arming them all at the
/// drag's start redrew windows x panes rows before the drag could move. This
/// is the "which window is the pointer over" half of that, kept here so it is
/// the resolver's own ownership answer and not a second one.
pub fn windowUnder(point: Point, candidates: []const Candidate) ?usize {
    var best: ?usize = null;
    for (candidates, 0..) |c, i| {
        if (!windowHit(c, point)) continue;
        if (best == null or c.z_order < candidates[best.?].z_order) best = i;
    }
    return best;
}

/// The swap rectangle inscribed in a pane.
pub fn swapRect(rect: Rect, metrics: Metrics) Rect {
    const w = swapExtent(rect.width(), metrics);
    const h = swapExtent(rect.height(), metrics);
    const cx = rect.left + @divFloor(rect.width(), 2);
    const cy = rect.top + @divFloor(rect.height(), 2);
    return .{
        .left = cx - @divFloor(w, 2),
        .top = cy - @divFloor(h, 2),
        .right = cx - @divFloor(w, 2) + w,
        .bottom = cy - @divFloor(h, 2) + h,
    };
}

fn swapExtent(extent: i32, metrics: Metrics) i32 {
    if (extent <= 0) return 0;
    const e: f32 = @floatFromInt(extent);
    const wanted: i32 = @intFromFloat(@round(e * Metrics.swap_fraction));
    const cap: i32 = @intFromFloat(@round(e * Metrics.swap_maximum_fraction));
    return @min(@max(wanted, metrics.swap_minimum), cap);
}

/// Which pane zone a point falls in.
///
/// Outside the swap rectangle the pane is divided into four triangles by its
/// diagonals — "nearest edge wins" — which is what makes the corners behave:
/// a point up and to the left reads as whichever it is more of.
pub fn paneZone(point: Point, rect: Rect, metrics: Metrics) PaneZone {
    if (swapRect(rect, metrics).contains(point)) return .center;
    return .{ .edge = nearestSide(point, rect) };
}

/// The top-level insert side a point in the window's edge band means, or null
/// when it is not in the band.
pub fn edgeBandSide(point: Point, content_rect: Rect, metrics: Metrics) ?Side {
    if (!content_rect.contains(point)) return null;

    const minimum = metrics.minimumWindowForEdgeBand();
    if (content_rect.width() < minimum or content_rect.height() < minimum) return null;

    // In PIXELS, not normalized: the band is an absolute distance, so the
    // edge it names must be the one actually nearest in pixels. Using the
    // pane triangles' normalized distances here would miss — 30px from a
    // short window's side is "nearer" in fractions than 10px from its very
    // long bottom, and the drop would fall out of the band entirely.
    const to_left = point.x - content_rect.left;
    const to_right = content_rect.right - 1 - point.x;
    const to_top = point.y - content_rect.top;
    const to_bottom = content_rect.bottom - 1 - point.y;

    const nearest = @min(@min(to_left, to_right), @min(to_top, to_bottom));
    if (nearest > metrics.edge_band) return null;

    // Horizontal first, so an exact corner is deterministic.
    if (nearest == to_left) return .left;
    if (nearest == to_right) return .right;
    if (nearest == to_top) return .up;
    return .down;
}

// -- a dragged strip (T2128) ----------------------------------------------

/// Which way a row runs: `horizontal` lays its items out left to right, a
/// `vertical` one (a column) top to bottom. Mac `PaneLayout.Direction`.
pub const RowDirection = enum { horizontal, vertical };

/// One item of a collapsed row, as the strip drag sees it: the screen rect its
/// panes show in (a card on show, or its strip) and those panes. A column in
/// the row is ONE item holding several panes.
pub const RowItem = struct {
    rect: Rect,
    panes: []const []const u8,
};

/// Where in its row a dragged strip can go (Mac `PaneBladeDrag.Slot`): one
/// slot per place between two of the row's items, cards and strips alike, and
/// one at each end.
pub const Slot = struct {
    /// Where the pointer means this slot.
    rect: Rect,
    /// The insertion line to draw: the gutter at the slot.
    caret: Rect,
    /// The item the pane goes beside, by its panes, and which side of it.
    beside: []const []const u8,
    side: Side,
};

/// A strip - a pane minimized in a collapsed row - being dragged (Mac
/// `PaneBladeDrag`). It gets targets of its own instead of a pane's:
/// `resolveBlade`.
pub const BladeDrag = struct {
    /// The window the strip lives in.
    window: WindowRef,
    slots: []const Slot,
    /// Every monitor's work area, for tiling to an edge.
    screens: []const Rect,
    /// The strip's own pane, left out of the sidebar list's index (T2303).
    dragged: []const u8 = "",
};

/// The most items a row's slots are worked out over. A row wider than this
/// keeps slots for its first items only - the failure that costs nothing (a
/// far slot is not a target) rather than one that needs an allocator on every
/// mouse move.
pub const max_row_items: usize = 64;

/// The slots of a row (Mac `PaneBladeDrag.slots`): `items` in order, leading
/// to trailing; `dragged`'s own item is left out, since a drop beside itself
/// changes nothing. Written into `out` (room for `items.len + 1`), each slot's
/// `beside` borrowing from `ids` (room for every pane of the row); returns the
/// slots written.
pub fn bladeSlots(
    items: []const RowItem,
    direction: RowDirection,
    dragged: []const u8,
    metrics: Metrics,
    out: []Slot,
    ids: [][]const u8,
) []Slot {
    // The dragged pane leaves wherever it was: its own item, or the column it
    // was one pane of. What is left of each item is what a slot names.
    var others: [max_row_items]RowItem = undefined;
    var n_others: usize = 0;
    var n_ids: usize = 0;
    var own_index: ?usize = null;
    for (items[0..@min(items.len, max_row_items)], 0..) |item, i| {
        if (item.panes.len == 1 and pane_id.eql(item.panes[0], dragged)) {
            own_index = i;
            continue;
        }
        const start = n_ids;
        for (item.panes) |p| {
            if (pane_id.eql(p, dragged)) continue;
            if (n_ids >= ids.len) break;
            ids[n_ids] = p;
            n_ids += 1;
        }
        others[n_others] = .{ .rect = item.rect, .panes = ids[start..n_ids] };
        n_others += 1;
    }
    if (n_others == 0) return out[0..0];

    var across = others[0].rect;
    for (others[1..n_others]) |o| {
        across.left = @min(across.left, o.rect.left);
        across.top = @min(across.top, o.rect.top);
        across.right = @max(across.right, o.rect.right);
        across.bottom = @max(across.bottom, o.rect.bottom);
    }
    // y grows downward here, so a column's leading edge is its TOP - the
    // inversion of the Swift, where it is the higher y.
    const before: Side, const after: Side = switch (direction) {
        .horizontal => .{ .left, .right },
        .vertical => .{ .up, .down },
    };

    var n: usize = 0;
    // Slot k sits before others[k] (k == n_others: after the last). The
    // dragged item's own place is the slot that replaced it - index
    // `own_index` - and is skipped.
    var k: usize = 0;
    while (k <= n_others) : (k += 1) {
        if (own_index) |own| if (k == own) continue;
        if (n >= out.len) break;
        const from: i32, const to: i32 = if (k == 0)
            .{ leadEdge(others[0].rect, direction), leadEdge(others[0].rect, direction) }
        else if (k == n_others)
            .{ trailEdge(others[k - 1].rect, direction), trailEdge(others[k - 1].rect, direction) }
        else
            // Leaving out the dragged pane's own item leaves its neighbours'
            // gap wider; the slot spans it.
            .{ trailEdge(others[k - 1].rect, direction), leadEdge(others[k].rect, direction) };
        const band = slotBand(from, to, across, direction, metrics);
        out[n] = if (k == 0)
            .{ .rect = band.rect, .caret = band.caret, .beside = others[0].panes, .side = before }
        else
            .{ .rect = band.rect, .caret = band.caret, .beside = others[k - 1].panes, .side = after };
        n += 1;
    }
    return out[0..n];
}

fn leadEdge(r: Rect, direction: RowDirection) i32 {
    return if (direction == .horizontal) r.left else r.top;
}

fn trailEdge(r: Rect, direction: RowDirection) i32 {
    return if (direction == .horizontal) r.right else r.bottom;
}

const SlotBand = struct { rect: Rect, caret: Rect };

fn slotBand(from: i32, to: i32, across: Rect, direction: RowDirection, metrics: Metrics) SlotBand {
    const mid = @divFloor(from + to, 2);
    const reach = @max(metrics.slot_reach, @divFloor(to - from, 2));
    const lo = mid - @divFloor(metrics.slot_caret, 2);
    return switch (direction) {
        .horizontal => .{
            .rect = .{ .left = mid - reach, .top = across.top, .right = mid + reach, .bottom = across.bottom },
            .caret = .{ .left = lo, .top = across.top, .right = lo + metrics.slot_caret, .bottom = across.bottom },
        },
        .vertical => .{
            .rect = .{ .left = across.left, .top = mid - reach, .right = across.right, .bottom = mid + reach },
            .caret = .{ .left = across.left, .top = lo, .right = across.right, .bottom = lo + metrics.slot_caret },
        },
    };
}

/// What dropping a strip at `point` means (Mac `resolveBlade`). A strip is a
/// pane put away in its row, so it has the targets of a pane being put
/// somewhere else in that row, or taken out of the window - never a pane's own
/// split quadrants or swap:
///
/// 1. **A screen's edge** (`screen_edge_band`): a new window tiled to that
///    half of the screen. Outermost, so it wins at the very edge.
/// 2. **The pane sidebar**: stash it, as for any pane.
/// 3. **A slot in its own row**, between two of its cards or strips or at
///    either end: the pane moves there.
/// 4. **A window's edge band**: a top-level insert, as for any pane.
///
/// Anywhere else, nothing - not a new window: the card settles back.
pub fn resolveBlade(
    point: Point,
    candidates: []const Candidate,
    blade: BladeDrag,
    metrics: Metrics,
) ?Target {
    if (tileFrame(point, blade.screens, metrics)) |frame| return .{ .tile = frame };

    // The pane sidebar is chrome, as for any pane: the list or the tray.
    if (frontmost(candidates, point, sidebarContains)) |c| {
        return sidebarHit(c, point, blade.dragged);
    }

    // Its own row's slots answer over its own window, or over no window at
    // all (a slot at the row's end reaches past the content edge) - never over
    // another window lying on top.
    const over = frontmost(candidates, point, contentHit);
    const own_window = if (over) |c| c.window == blade.window else true;
    if (own_window) {
        var best: ?Slot = null;
        var best_d: i64 = std.math.maxInt(i64);
        for (blade.slots) |slot| {
            const d = distanceSq(point, slot.caret);
            if (d < best_d) {
                best = slot;
                best_d = d;
            }
        }
        if (best) |slot| if (slot.rect.contains(point)) return .{ .reorder = .{
            .window = blade.window,
            .beside = slot.beside,
            .side = slot.side,
            .caret = slot.caret,
        } };
    }

    const c = over orelse return null;
    const side = edgeBandSide(point, c.content_rect, metrics) orelse return null;
    return .{ .top_level = .{ .window = c.window, .side = side } };
}

/// The half of a screen a point at its edge tiles to, or null when the point
/// is not at any screen's edge.
pub fn tileFrame(point: Point, screens: []const Rect, metrics: Metrics) ?Rect {
    for (screens) |s| {
        // One pixel of slack all round, as Mac's `insetBy(-1, -1)`: a pointer
        // pinned against the screen's edge still counts.
        if (point.x < s.left - 1 or point.x > s.right or
            point.y < s.top - 1 or point.y > s.bottom) continue;
        const to_left = point.x - s.left;
        const to_right = s.right - 1 - point.x;
        const to_top = point.y - s.top;
        const to_bottom = s.bottom - 1 - point.y;
        const nearest = @min(@min(to_left, to_right), @min(to_top, to_bottom));
        if (nearest > metrics.screen_edge_band) return null;
        const mid_x = s.left + @divFloor(s.width(), 2);
        const mid_y = s.top + @divFloor(s.height(), 2);
        // Horizontal first, so an exact corner is deterministic.
        if (nearest == to_left) return .{ .left = s.left, .top = s.top, .right = mid_x, .bottom = s.bottom };
        if (nearest == to_right) return .{ .left = mid_x, .top = s.top, .right = s.right, .bottom = s.bottom };
        if (nearest == to_top) return .{ .left = s.left, .top = s.top, .right = s.right, .bottom = mid_y };
        return .{ .left = s.left, .top = mid_y, .right = s.right, .bottom = s.bottom };
    }
    return null;
}

/// A divider's zero-thick line as the one-pixel rect `distanceSq` measures,
/// since an exclusive edge equal to its inclusive one would hold no pixel.
fn lineRect(r: Rect) Rect {
    return .{
        .left = r.left,
        .top = r.top,
        .right = @max(r.right, r.left + 1),
        .bottom = @max(r.bottom, r.top + 1),
    };
}

/// How far a point is from a rect, squared (0 inside it).
fn distanceSq(p: Point, r: Rect) i64 {
    const dx: i64 = @max(r.left - p.x, 0, p.x - (r.right - 1));
    const dy: i64 = @max(r.top - p.y, 0, p.y - (r.bottom - 1));
    return dx * dx + dy * dy;
}

/// The edge a point is nearest to as a FRACTION of the pane's own dimensions
/// — the four triangles cut by the pane's diagonals.
///
/// Normalized rather than absolute so a 2000x200 pane still divides along its
/// diagonals; in pixels its diagonals would be so shallow that nearly every
/// position read as up or down.
///
/// Ties break horizontal-first — left, right, up, down — so an exact corner
/// is deterministic.
fn nearestSide(point: Point, rect: Rect) Side {
    const w = rect.width();
    const h = rect.height();
    if (w <= 0 or h <= 0) return .right;

    const fw: f32 = @floatFromInt(w);
    const fh: f32 = @floatFromInt(h);
    const to_left: f32 = @as(f32, @floatFromInt(point.x - rect.left)) / fw;
    const to_right: f32 = @as(f32, @floatFromInt(rect.right - 1 - point.x)) / fw;
    // y grows DOWNWARD here, so the pane's top edge is `top` and "insert
    // above" is proximity to it. This is the inversion of the Swift.
    const to_top: f32 = @as(f32, @floatFromInt(point.y - rect.top)) / fh;
    const to_bottom: f32 = @as(f32, @floatFromInt(rect.bottom - 1 - point.y)) / fh;

    const nearest = @min(@min(to_left, to_right), @min(to_top, to_bottom));
    if (nearest == to_left) return .left;
    if (nearest == to_right) return .right;
    if (nearest == to_top) return .up;
    return .down;
}

// -- private --------------------------------------------------------------

fn contentHit(c: Candidate, p: Point) bool {
    return c.content_rect.contains(p);
}

fn tabBarContains(c: Candidate, p: Point) bool {
    const r = c.tab_bar_rect orelse return false;
    return r.contains(p);
}

fn sidebarContains(c: Candidate, p: Point) bool {
    const r = c.sidebar_rect orelse return false;
    return r.contains(p);
}

/// What a point on `c`'s sidebar means (T2303, Mac `sidebarHit`): the sidebar
/// is two lists split at the tray's hairline. Above it, the window's panes - a
/// drop places the pane in the list; at or below it, the tray - a drop
/// stashes. With no tray geometry the whole sidebar is the tray. On a tile
/// that stands for another window tab (T2449, Mac `joinWindow`), the drop
/// joins that tab instead.
pub fn sidebarHit(c: Candidate, point: Point, dragged: []const u8) Target {
    for (c.window_tiles) |t| if (t.rect.contains(point)) return .{ .join_window = .{
        .window = t.window,
        .tab = t.tab,
        .host = c.window,
        .rect = t.rect,
    } };
    if (c.tray_top) |top| if (point.y < top) return .{ .sidebar_order = .{
        .window = c.window,
        .index = listIndexAt(c.pane_row_rects, dragged, point),
    } };
    return .{ .stash = .{
        .window = c.window,
        .index = stashIndexAt(c.stash_row_rects, point),
    } };
}

/// A LIST drag's target (T2303, Mac 0a547522d `PaneDragSession.listTarget`):
/// a sidebar row dragged up or down its own list. The pointer is held to the
/// source window's sidebar - at its middle, and inside its top and bottom - and
/// resolved against that sidebar alone, so a release beside the bar, over the
/// grid or past the window lands the row level with the pointer and never
/// moves the pane anywhere else. Null when the window shows no sidebar.
pub fn listTarget(point: Point, own: Candidate, dragged: []const u8) ?Target {
    const r = own.sidebar_rect orelse return null;
    if (r.height() <= 0) return null;
    const held: Point = .{
        .x = r.left + @divFloor(r.width(), 2),
        .y = std.math.clamp(point.y, r.top, r.bottom - 1),
    };
    // A list drag never leaves its window (Mac `listTarget` rebuilds the
    // sidebar without its `windowGroups`): another window's group under the
    // held row is still this list's place, not a join (T1879).
    var list_only = own;
    list_only.window_tiles = &.{};
    return sidebarHit(list_only, held, dragged);
}

/// Where in the list a drop at `point` lands: the number of list rows, the
/// dragged one aside, whose vertical midpoint lies above it. Measured as the
/// rows are laid out, not as they slide.
pub fn listIndexAt(rows: []const PaneRect, dragged: []const u8, point: Point) usize {
    var n: usize = 0;
    for (rows) |r| {
        if (pane_id.eql(r.id, dragged)) continue;
        const mid = r.rect.top + @divFloor(r.rect.height(), 2);
        if (point.y > mid) n += 1;
    }
    return n;
}

/// The gap between stashed rows nearest `point`: the number of rows whose
/// vertical midpoint lies above it. A point above every row - the grid
/// section, the header - is the top of the stash, and one below them all
/// appends.
pub fn stashIndexAt(rows: []const Rect, point: Point) usize {
    var n: usize = 0;
    for (rows) |r| {
        const mid = r.top + @divFloor(r.height(), 2);
        if (point.y >= mid) n += 1;
    }
    return n;
}

/// The lowest-z-order candidate `pred` accepts.
///
/// Mac sorts the array up front; picking the minimum in one pass is the same
/// arbitration without asking a pure function for an allocator or mutating
/// the caller's slice.
fn frontmost(
    candidates: []const Candidate,
    point: Point,
    comptime pred: fn (Candidate, Point) bool,
) ?Candidate {
    var best: ?Candidate = null;
    for (candidates) |c| {
        if (!pred(c, point)) continue;
        if (best == null or c.z_order < best.?.z_order) best = c;
    }
    return best;
}

/// Does this candidate cover the point at ALL?
///
/// The window's whole frame when it published one, and otherwise the two rects
/// it did publish (they are disjoint — the strip sits above the content). This
/// is what decides which window owns an overlapped point.
fn windowHit(c: Candidate, p: Point) bool {
    if (c.frame_rect) |f| {
        if (f.contains(p)) return true;
    }
    return contentHit(c, p) or tabBarContains(c, p) or sidebarContains(c, p);
}

/// Over a button: insert at that button's index. Over the strip's background
/// or its "+": append. Either way the strip means "tab".
fn tabIndexAt(c: Candidate, point: Point) usize {
    for (c.tab_button_rects, 0..) |r, i| {
        if (r.contains(point)) return i;
    }
    return c.tab_button_rects.len;
}

// -- tests ----------------------------------------------------------------

const dragged_id = "AAAAAAAA-0000-4000-8000-000000000001";
const other_id = "BBBBBBBB-0000-4000-8000-000000000002";
const third_id = "CCCCCCCC-0000-4000-8000-000000000003";

const m1 = Metrics{ .edge_band = 28, .swap_minimum = 44 };

/// One window, 1000x800 at the origin, split left/right down the middle with
/// the dragged pane on the left.
fn twoPaneCandidate(panes: []const PaneRect) Candidate {
    return .{
        .window = 1,
        .z_order = 0,
        .content_rect = .{ .left = 0, .top = 0, .right = 1000, .bottom = 800 },
        .pane_rects = panes,
    };
}

test "Metrics.forScale scales Mac's point constants into pixels" {
    try testing.expectEqual(@as(i32, 28), Metrics.forScale(1.0).edge_band);
    try testing.expectEqual(@as(i32, 44), Metrics.forScale(1.0).swap_minimum);
    try testing.expectEqual(@as(i32, 35), Metrics.forScale(1.25).edge_band);
    try testing.expectEqual(@as(i32, 56), Metrics.forScale(2.0).edge_band);
    try testing.expectEqual(@as(i32, 88), Metrics.forScale(2.0).swap_minimum);
}

test "windowUnder names the frontmost window covering the point, or none (T3178)" {
    const none = [_]PaneRect{};
    const back: Candidate = .{
        .window = 1,
        .z_order = 2,
        .content_rect = .{ .left = 0, .top = 40, .right = 1000, .bottom = 800 },
        .frame_rect = .{ .left = 0, .top = 0, .right = 1000, .bottom = 800 },
        .pane_rects = &none,
    };
    const front: Candidate = .{
        .window = 2,
        .z_order = 0,
        .content_rect = .{ .left = 600, .top = 340, .right = 1400, .bottom = 900 },
        .frame_rect = .{ .left = 600, .top = 300, .right = 1400, .bottom = 900 },
        .pane_rects = &none,
    };
    // Listed back-first, so the answer must come from z_order, not position.
    const cands = [_]Candidate{ back, front };
    // Only the back window there.
    try testing.expectEqual(@as(?usize, 0), windowUnder(.{ .x = 100, .y = 100 }, &cands));
    // Both cover it: the front one owns it.
    try testing.expectEqual(@as(?usize, 1), windowUnder(.{ .x = 700, .y = 500 }, &cands));
    // A caption counts: the frame, not only the split area.
    try testing.expectEqual(@as(?usize, 1), windowUnder(.{ .x = 1200, .y = 310 }, &cands));
    // Over neither: no sidebar joins the drag.
    try testing.expectEqual(@as(?usize, null), windowUnder(.{ .x = 5000, .y = 5000 }, &cands));
    try testing.expectEqual(@as(?usize, null), windowUnder(.{ .x = 10, .y = 10 }, &.{}));
}

test "a point over no window at all makes a new window there" {
    const panes = [_]PaneRect{.{ .id = dragged_id, .rect = .{ .left = 0, .top = 0, .right = 500, .bottom = 800 } }};
    const cands = [_]Candidate{twoPaneCandidate(&panes)};
    const t = resolve(.{ .x = 5000, .y = 5000 }, &cands, dragged_id, m1).?;
    try testing.expect(t == .new_window);
    try testing.expectEqual(@as(i32, 5000), t.new_window.x);
    try testing.expect(t.window() == null);
}

test "an empty candidate set always makes a new window" {
    const t = resolve(.{ .x = 10, .y = 10 }, &.{}, dragged_id, m1).?;
    try testing.expect(t == .new_window);
}

test "the centre of another pane swaps with it" {
    const panes = [_]PaneRect{
        .{ .id = dragged_id, .rect = .{ .left = 0, .top = 0, .right = 500, .bottom = 800 } },
        .{ .id = other_id, .rect = .{ .left = 500, .top = 0, .right = 1000, .bottom = 800 } },
    };
    const cands = [_]Candidate{twoPaneCandidate(&panes)};
    const t = resolve(.{ .x = 750, .y = 400 }, &cands, dragged_id, m1).?;
    try testing.expect(t == .swap);
    try testing.expectEqualStrings(other_id, t.swap.pane);
    try testing.expectEqual(@as(WindowRef, 1), t.window().?);
}

test "each quadrant of another pane splits it on that side" {
    const panes = [_]PaneRect{
        .{ .id = dragged_id, .rect = .{ .left = 0, .top = 0, .right = 500, .bottom = 800 } },
        .{ .id = other_id, .rect = .{ .left = 500, .top = 0, .right = 1000, .bottom = 800 } },
    };
    const cands = [_]Candidate{twoPaneCandidate(&panes)};

    const cases = [_]struct { p: Point, side: Side }{
        .{ .p = .{ .x = 540, .y = 400 }, .side = .left },
        .{ .p = .{ .x = 960, .y = 400 }, .side = .right },
        .{ .p = .{ .x = 750, .y = 60 }, .side = .up },
        .{ .p = .{ .x = 750, .y = 740 }, .side = .down },
    };
    for (cases) |c| {
        const t = resolve(c.p, &cands, dragged_id, m1).?;
        try testing.expect(t == .split);
        try testing.expectEqualStrings(other_id, t.split.pane);
        try testing.expectEqual(c.side, t.split.side);
    }
}

test "y grows downward: the pane's upper quadrant is `up`, not `down`" {
    // The inversion of the Swift. A pane spanning y 100..500 has its TOP at
    // y=100 here, where AppKit would have it at the larger y.
    const rect = Rect{ .left = 0, .top = 100, .right = 400, .bottom = 500 };
    try testing.expectEqual(Side.up, nearestSide(.{ .x = 200, .y = 110 }, rect));
    try testing.expectEqual(Side.down, nearestSide(.{ .x = 200, .y = 490 }, rect));
}

test "an exact corner breaks horizontal-first" {
    const rect = Rect{ .left = 0, .top = 0, .right = 400, .bottom = 400 };
    // Dead on the top-left diagonal: left and up are equidistant.
    try testing.expectEqual(Side.left, nearestSide(.{ .x = 10, .y = 10 }, rect));
    // Top-right: right and up are equidistant, and right wins over up.
    try testing.expectEqual(Side.right, nearestSide(.{ .x = 389, .y = 10 }, rect));
}

test "a pane cannot be dropped onto itself" {
    const panes = [_]PaneRect{
        .{ .id = dragged_id, .rect = .{ .left = 0, .top = 0, .right = 500, .bottom = 800 } },
        .{ .id = other_id, .rect = .{ .left = 500, .top = 0, .right = 1000, .bottom = 800 } },
    };
    const cands = [_]Candidate{twoPaneCandidate(&panes)};
    // Centre of the dragged pane, well clear of the window's edge band.
    try testing.expect(resolve(.{ .x = 250, .y = 400 }, &cands, dragged_id, m1) == null);
    // ...and its quadrant, too.
    try testing.expect(resolve(.{ .x = 100, .y = 400 }, &cands, dragged_id, m1) == null);
}

test "the dragged pane is matched case-insensitively" {
    var lowered: [36]u8 = undefined;
    _ = std.ascii.lowerString(&lowered, dragged_id);
    const panes = [_]PaneRect{
        .{ .id = dragged_id, .rect = .{ .left = 0, .top = 0, .right = 500, .bottom = 800 } },
    };
    const cands = [_]Candidate{twoPaneCandidate(&panes)};
    try testing.expect(resolve(.{ .x = 250, .y = 400 }, &cands, &lowered, m1) == null);
}

test "a gap between panes with no divider listed resolves to nothing" {
    const panes = [_]PaneRect{
        .{ .id = dragged_id, .rect = .{ .left = 0, .top = 0, .right = 498, .bottom = 800 } },
        .{ .id = other_id, .rect = .{ .left = 502, .top = 0, .right = 1000, .bottom = 800 } },
    };
    const cands = [_]Candidate{twoPaneCandidate(&panes)};
    try testing.expect(resolve(.{ .x = 500, .y = 400 }, &cands, dragged_id, m1) == null);
}

// -- dividers (T2704) -------------------------------------------------------

/// A | B with a 4px gutter at x 498..502, and C (the dragged pane) elsewhere.
const gap_panes = [_]PaneRect{
    .{ .id = other_id, .rect = .{ .left = 0, .top = 0, .right = 498, .bottom = 800 } },
    .{ .id = third_id, .rect = .{ .left = 502, .top = 0, .right = 1000, .bottom = 800 } },
};
const gap_before = [_][]const u8{other_id};
const gap_after = [_][]const u8{third_id};

fn gapCandidate(dividers: []const Divider) Candidate {
    var c = twoPaneCandidate(&gap_panes);
    c.dividers = dividers;
    return c;
}

test "a divider reaches its reach either side of the middle of the gap" {
    const dv = dividerFor(.horizontal, &gap_before, &gap_after, &gap_panes, m1).?;
    try testing.expectEqual(@as(i32, 500), dv.line.left);
    try testing.expectEqual(@as(i32, 490), dv.rect.left);
    try testing.expectEqual(@as(i32, 510), dv.rect.right);
    try testing.expectEqual(@as(i32, 0), dv.rect.top);
    try testing.expectEqual(@as(i32, 800), dv.rect.bottom);
    const cands = [_]Candidate{gapCandidate(&.{dv})};
    // Inside the reach, over either pane: an insert in the gap.
    for ([_]i32{ 491, 500, 509 }) |x| {
        const t = resolve(.{ .x = x, .y = 400 }, &cands, dragged_id, m1).?;
        try testing.expect(t == .insert);
        try testing.expectEqualStrings(other_id, t.insert.before[0]);
        try testing.expectEqualStrings(third_id, t.insert.after[0]);
        try testing.expectEqual(RowDirection.horizontal, t.insert.layout);
        try testing.expectEqual(@as(WindowRef, 1), t.window().?);
    }
    // Just past it, the pane under the pointer as before.
    try testing.expect(resolve(.{ .x = 489, .y = 400 }, &cands, dragged_id, m1).? == .split);
    try testing.expect(resolve(.{ .x = 511, .y = 400 }, &cands, dragged_id, m1).? == .split);
}

test "a divider lands a third of its split's space, centred on the gap's share" {
    const dv = dividerFor(.horizontal, &gap_before, &gap_after, &gap_panes, m1).?;
    // across = 0..1000; left = 500 * 2/3, width = 1000 / 3.
    try testing.expectEqual(@as(i32, 333), dv.landing.left);
    try testing.expectEqual(@as(i32, 333 + 333), dv.landing.right);
    try testing.expectEqual(@as(i32, 0), dv.landing.top);
    try testing.expectEqual(@as(i32, 800), dv.landing.bottom);
}

test "a vertical divider runs across, with y growing downward" {
    const panes = [_]PaneRect{
        .{ .id = other_id, .rect = .{ .left = 0, .top = 0, .right = 1000, .bottom = 298 } },
        .{ .id = third_id, .rect = .{ .left = 0, .top = 302, .right = 1000, .bottom = 900 } },
    };
    const dv = dividerFor(.vertical, &gap_before, &gap_after, &panes, m1).?;
    try testing.expectEqual(@as(i32, 300), dv.line.top);
    try testing.expectEqual(@as(i32, 290), dv.rect.top);
    try testing.expectEqual(@as(i32, 310), dv.rect.bottom);
    try testing.expectEqual(@as(i32, 200), dv.landing.top);
    try testing.expectEqual(@as(i32, 500), dv.landing.bottom);
    try testing.expectEqual(@as(i32, 1000), dv.landing.right);
}

test "a wide gutter's divider reaches the whole gutter" {
    const panes = [_]PaneRect{
        .{ .id = other_id, .rect = .{ .left = 0, .top = 0, .right = 470, .bottom = 800 } },
        .{ .id = third_id, .rect = .{ .left = 530, .top = 0, .right = 1000, .bottom = 800 } },
    };
    const dv = dividerFor(.horizontal, &gap_before, &gap_after, &panes, m1).?;
    try testing.expectEqual(@as(i32, 470), dv.rect.left);
    try testing.expectEqual(@as(i32, 530), dv.rect.right);
}

test "panes overlapping in a stack have no divider to drop on" {
    const panes = [_]PaneRect{
        .{ .id = other_id, .rect = .{ .left = 0, .top = 0, .right = 600, .bottom = 800 } },
        .{ .id = third_id, .rect = .{ .left = 400, .top = 0, .right = 1000, .bottom = 800 } },
    };
    try testing.expect(dividerFor(.horizontal, &gap_before, &gap_after, &panes, m1) == null);
    // Touching, or a pixel over, is still a gap.
    const touching = [_]PaneRect{
        .{ .id = other_id, .rect = .{ .left = 0, .top = 0, .right = 501, .bottom = 800 } },
        .{ .id = third_id, .rect = .{ .left = 500, .top = 0, .right = 1000, .bottom = 800 } },
    };
    try testing.expect(dividerFor(.horizontal, &gap_before, &gap_after, &touching, m1) != null);
}

test "a side with nothing on screen has no divider" {
    const panes = [_]PaneRect{gap_panes[0]};
    try testing.expect(dividerFor(.horizontal, &gap_before, &gap_after, &panes, m1) == null);
}

test "a side spans every pane of it that is on screen" {
    // (A over D) | B: the divider runs the height of both A and D.
    const fourth = "DDDDDDDD-0000-4000-8000-000000000004";
    const panes = [_]PaneRect{
        .{ .id = other_id, .rect = .{ .left = 0, .top = 100, .right = 498, .bottom = 400 } },
        .{ .id = fourth, .rect = .{ .left = 0, .top = 404, .right = 498, .bottom = 800 } },
        .{ .id = third_id, .rect = .{ .left = 502, .top = 100, .right = 1000, .bottom = 800 } },
    };
    const before = [_][]const u8{ other_id, fourth };
    const dv = dividerFor(.horizontal, &before, &gap_after, &panes, m1).?;
    try testing.expectEqual(@as(i32, 100), dv.rect.top);
    try testing.expectEqual(@as(i32, 800), dv.rect.bottom);
    try testing.expectEqual(@as(usize, 2), dv.before.len);
}

test "the window's edge band beats a divider" {
    const dv = dividerFor(.horizontal, &gap_before, &gap_after, &gap_panes, m1).?;
    const cands = [_]Candidate{gapCandidate(&.{dv})};
    // The divider runs the full height; its top 28px are the edge band's.
    const t = resolve(.{ .x = 500, .y = 10 }, &cands, dragged_id, m1).?;
    try testing.expect(t == .top_level);
    try testing.expectEqual(Side.up, t.top_level.side);
}

test "where two dividers meet, the nearer one wins" {
    // A | (B over C): a vertical gap at x=500 and, right of it, a horizontal
    // one at y=400. Near the T-junction both reach the pointer.
    const fourth = "DDDDDDDD-0000-4000-8000-000000000004";
    const panes = [_]PaneRect{
        .{ .id = other_id, .rect = .{ .left = 0, .top = 0, .right = 498, .bottom = 800 } },
        .{ .id = third_id, .rect = .{ .left = 502, .top = 0, .right = 1000, .bottom = 398 } },
        .{ .id = fourth, .rect = .{ .left = 502, .top = 402, .right = 1000, .bottom = 800 } },
    };
    const right_side = [_][]const u8{ third_id, fourth };
    const top = [_][]const u8{third_id};
    const bottom = [_][]const u8{fourth};
    const dvs = [_]Divider{
        dividerFor(.horizontal, &gap_before, &right_side, &panes, m1).?,
        dividerFor(.vertical, &top, &bottom, &panes, m1).?,
    };
    var c = twoPaneCandidate(&panes);
    c.dividers = &dvs;
    const cands = [_]Candidate{c};
    const near_vertical = resolve(.{ .x = 502, .y = 395 }, &cands, dragged_id, m1).?;
    try testing.expectEqual(RowDirection.horizontal, near_vertical.insert.layout);
    const near_horizontal = resolve(.{ .x = 508, .y = 401 }, &cands, dragged_id, m1).?;
    try testing.expectEqual(RowDirection.vertical, near_horizontal.insert.layout);
}

test "Metrics.forScale scales the divider's reach" {
    try testing.expectEqual(@as(i32, 10), Metrics.forScale(1.0).divider_reach);
    try testing.expectEqual(@as(i32, 15), Metrics.forScale(1.5).divider_reach);
}

test "the window's edge band inserts at the top level, beating the pane under it" {
    const panes = [_]PaneRect{
        .{ .id = dragged_id, .rect = .{ .left = 0, .top = 0, .right = 500, .bottom = 800 } },
        .{ .id = other_id, .rect = .{ .left = 500, .top = 0, .right = 1000, .bottom = 800 } },
    };
    const cands = [_]Candidate{twoPaneCandidate(&panes)};

    const cases = [_]struct { p: Point, side: Side }{
        .{ .p = .{ .x = 3, .y = 400 }, .side = .left },
        .{ .p = .{ .x = 996, .y = 400 }, .side = .right },
        .{ .p = .{ .x = 500, .y = 3 }, .side = .up },
        .{ .p = .{ .x = 500, .y = 796 }, .side = .down },
    };
    for (cases) |c| {
        const t = resolve(c.p, &cands, dragged_id, m1).?;
        try testing.expect(t == .top_level);
        try testing.expectEqual(c.side, t.top_level.side);
        try testing.expectEqual(@as(WindowRef, 1), t.window().?);
    }
}

test "the edge band is an absolute distance, not a fraction of the window" {
    const wide = Rect{ .left = 0, .top = 0, .right = 4000, .bottom = 300 };
    // 30px from the left is OUTSIDE the 28px band even though it is a far
    // smaller fraction of the width than 10px is of the height.
    try testing.expect(edgeBandSide(.{ .x = 30, .y = 150 }, wide, m1) == null);
    try testing.expectEqual(Side.up, edgeBandSide(.{ .x = 2000, .y = 10 }, wide, m1).?);
}

test "a window too small for four bands has no edge band at all" {
    const tiny = Rect{ .left = 0, .top = 0, .right = 100, .bottom = 100 };
    try testing.expect(edgeBandSide(.{ .x = 2, .y = 50 }, tiny, m1) == null);
    // One pixel over the threshold on both axes and it is back.
    const ok = Rect{ .left = 0, .top = 0, .right = 112, .bottom = 112 };
    try testing.expectEqual(Side.left, edgeBandSide(.{ .x = 2, .y = 56 }, ok, m1).?);
}

test "a point outside the content rect is never in its edge band" {
    const r = Rect{ .left = 0, .top = 0, .right = 1000, .bottom = 800 };
    try testing.expect(edgeBandSide(.{ .x = -5, .y = 400 }, r, m1) == null);
}

test "the swap rectangle is floored, then capped, so a small pane is not mostly swap" {
    // 1000x800: 34% is 340x272, comfortably over the 44px floor.
    const big = swapRect(.{ .left = 0, .top = 0, .right = 1000, .bottom = 800 }, m1);
    try testing.expectEqual(@as(i32, 340), big.width());
    try testing.expectEqual(@as(i32, 272), big.height());

    // 100x100: 34% is 34, under the floor, so the floor lifts it to 44 —
    // still under the 60% cap of 60.
    const small = swapRect(.{ .left = 0, .top = 0, .right = 100, .bottom = 100 }, m1);
    try testing.expectEqual(@as(i32, 44), small.width());

    // 60x60: the floor wants 44 but the 60% cap is 36, and the cap wins.
    const tiny = swapRect(.{ .left = 0, .top = 0, .right = 60, .bottom = 60 }, m1);
    try testing.expectEqual(@as(i32, 36), tiny.width());
}

test "the swap rectangle is centred in its pane" {
    const r = swapRect(.{ .left = 100, .top = 200, .right = 600, .bottom = 600 }, m1);
    try testing.expectEqual(@as(i32, 350), r.left + @divFloor(r.width(), 2));
    try testing.expectEqual(@as(i32, 400), r.top + @divFloor(r.height(), 2));
}

test "a degenerate pane rect resolves rather than dividing by zero" {
    const empty = Rect{ .left = 10, .top = 10, .right = 10, .bottom = 10 };
    try testing.expectEqual(Side.right, nearestSide(.{ .x = 10, .y = 10 }, empty));
    try testing.expectEqual(@as(i32, 0), swapRect(empty, m1).width());
}

test "the tab strip makes a new tab at the index under the pointer" {
    const panes = [_]PaneRect{.{ .id = other_id, .rect = .{ .left = 0, .top = 40, .right = 1000, .bottom = 800 } }};
    const buttons = [_]Rect{
        .{ .left = 0, .top = 0, .right = 120, .bottom = 40 },
        .{ .left = 120, .top = 0, .right = 240, .bottom = 40 },
    };
    const cands = [_]Candidate{.{
        .window = 7,
        .z_order = 0,
        .content_rect = .{ .left = 0, .top = 40, .right = 1000, .bottom = 800 },
        .pane_rects = &panes,
        .tab_bar_rect = .{ .left = 0, .top = 0, .right = 1000, .bottom = 40 },
        .tab_button_rects = &buttons,
    }};

    const first = resolve(.{ .x = 60, .y = 20 }, &cands, dragged_id, m1).?;
    try testing.expect(first == .new_tab);
    try testing.expectEqual(@as(usize, 0), first.new_tab.index);
    try testing.expectEqual(@as(WindowRef, 7), first.new_tab.window);

    const second = resolve(.{ .x = 180, .y = 20 }, &cands, dragged_id, m1).?;
    try testing.expectEqual(@as(usize, 1), second.new_tab.index);

    // Past the last button — the strip's background — appends.
    const append = resolve(.{ .x = 700, .y = 20 }, &cands, dragged_id, m1).?;
    try testing.expectEqual(@as(usize, 2), append.new_tab.index);
}

test "the tab strip outranks the content rect when they overlap" {
    // A strip drawn INSIDE the content rect must still read as chrome.
    const panes = [_]PaneRect{.{ .id = other_id, .rect = .{ .left = 0, .top = 0, .right = 1000, .bottom = 800 } }};
    const buttons = [_]Rect{.{ .left = 0, .top = 0, .right = 120, .bottom = 40 }};
    const cands = [_]Candidate{.{
        .window = 7,
        .z_order = 0,
        .content_rect = .{ .left = 0, .top = 0, .right = 1000, .bottom = 800 },
        .pane_rects = &panes,
        .tab_bar_rect = .{ .left = 0, .top = 0, .right = 1000, .bottom = 40 },
        .tab_button_rects = &buttons,
    }};
    const t = resolve(.{ .x = 60, .y = 20 }, &cands, dragged_id, m1).?;
    try testing.expect(t == .new_tab);
}

test "hoveredTab names a button but never the strip's background" {
    const buttons = [_]Rect{
        .{ .left = 0, .top = 0, .right = 120, .bottom = 40 },
        .{ .left = 120, .top = 0, .right = 240, .bottom = 40 },
    };
    const cands = [_]Candidate{.{
        .window = 7,
        .z_order = 0,
        .content_rect = .{ .left = 0, .top = 40, .right = 1000, .bottom = 800 },
        .pane_rects = &.{},
        .tab_bar_rect = .{ .left = 0, .top = 0, .right = 1000, .bottom = 40 },
        .tab_button_rects = &buttons,
    }};
    const hit = hoveredTab(.{ .x = 180, .y = 20 }, &cands).?;
    try testing.expectEqual(@as(usize, 1), hit.index);
    try testing.expectEqual(@as(WindowRef, 7), hit.window);

    // The background names no tab, even though a DROP there would append.
    try testing.expect(hoveredTab(.{ .x = 700, .y = 20 }, &cands) == null);
    // Off the strip entirely.
    try testing.expect(hoveredTab(.{ .x = 180, .y = 400 }, &cands) == null);
}

test "overlapping windows are arbitrated by z-order, not by array order" {
    const back_panes = [_]PaneRect{.{ .id = other_id, .rect = .{ .left = 0, .top = 0, .right = 1000, .bottom = 800 } }};
    const front_panes = [_]PaneRect{.{ .id = third_id, .rect = .{ .left = 0, .top = 0, .right = 1000, .bottom = 800 } }};
    const cands = [_]Candidate{
        .{
            .window = 2,
            .z_order = 5,
            .content_rect = .{ .left = 0, .top = 0, .right = 1000, .bottom = 800 },
            .pane_rects = &back_panes,
        },
        .{
            .window = 3,
            .z_order = 0,
            .content_rect = .{ .left = 0, .top = 0, .right = 1000, .bottom = 800 },
            .pane_rects = &front_panes,
        },
    };
    const t = resolve(.{ .x = 500, .y = 400 }, &cands, dragged_id, m1).?;
    try testing.expect(t == .swap);
    try testing.expectEqual(@as(WindowRef, 3), t.swap.window);
    try testing.expectEqualStrings(third_id, t.swap.pane);
}

test "z-order arbitrates the tab strip too" {
    const buttons = [_]Rect{.{ .left = 0, .top = 0, .right = 120, .bottom = 40 }};
    const cands = [_]Candidate{
        .{
            .window = 2,
            .z_order = 5,
            .content_rect = .{ .left = 0, .top = 40, .right = 1000, .bottom = 800 },
            .pane_rects = &.{},
            .tab_bar_rect = .{ .left = 0, .top = 0, .right = 1000, .bottom = 40 },
            .tab_button_rects = &buttons,
        },
        .{
            .window = 3,
            .z_order = 0,
            .content_rect = .{ .left = 0, .top = 40, .right = 1000, .bottom = 800 },
            .pane_rects = &.{},
            .tab_bar_rect = .{ .left = 0, .top = 0, .right = 1000, .bottom = 40 },
            .tab_button_rects = &buttons,
        },
    };
    const t = resolve(.{ .x = 60, .y = 20 }, &cands, dragged_id, m1).?;
    try testing.expectEqual(@as(WindowRef, 3), t.new_tab.window);
    try testing.expectEqual(@as(WindowRef, 3), hoveredTab(.{ .x = 60, .y = 20 }, &cands).?.window);
}

test "the front window's PANES beat a strip behind them (T1538)" {
    // The shape a second window makes: a back window whose strip lies under
    // the front window's split area. Before one window owned the point, the
    // strip was searched across the whole set first and this dropped a tab
    // into the window the user could not see.
    const front_panes = [_]PaneRect{.{ .id = other_id, .rect = .{ .left = 0, .top = 0, .right = 1000, .bottom = 800 } }};
    const buttons = [_]Rect{.{ .left = 0, .top = 380, .right = 120, .bottom = 420 }};
    const cands = [_]Candidate{
        .{
            .window = 7,
            .z_order = 0,
            .content_rect = .{ .left = 0, .top = 0, .right = 1000, .bottom = 800 },
            .pane_rects = &front_panes,
        },
        .{
            .window = 8,
            .z_order = 4,
            .content_rect = .{ .left = 0, .top = 420, .right = 1000, .bottom = 800 },
            .pane_rects = &.{},
            .tab_bar_rect = .{ .left = 0, .top = 380, .right = 1000, .bottom = 420 },
            .tab_button_rects = &buttons,
        },
    };
    const t = resolve(.{ .x = 500, .y = 400 }, &cands, dragged_id, m1).?;
    try testing.expect(t == .swap);
    try testing.expectEqual(@as(WindowRef, 7), t.swap.window);
    // And the dwell agrees (T1543): resting over that hidden button opens
    // nothing, since the user is looking at the front window's pane.
    try testing.expect(hoveredTab(.{ .x = 60, .y = 400 }, &cands) == null);
    // Uncovered, the same button in the back window IS a dwell target, and
    // names that window rather than the front one.
    var moved = cands;
    moved[0].content_rect = .{ .left = 2000, .top = 0, .right = 3000, .bottom = 800 };
    moved[0].pane_rects = &.{};
    const hit = hoveredTab(.{ .x = 60, .y = 400 }, &moved).?;
    try testing.expectEqual(@as(WindowRef, 8), hit.window);
    try testing.expectEqual(@as(usize, 0), hit.index);
}

test "a point on a window's own chrome is a miss, not a new window" {
    // Between the strip and the content — the caption run a strip does not
    // claim. A new window there would be a gesture the user never made, and
    // before the frame rect that is exactly what it was.
    const cands = [_]Candidate{
        .{
            .window = 7,
            .z_order = 0,
            .frame_rect = .{ .left = 0, .top = 0, .right = 1000, .bottom = 800 },
            .content_rect = .{ .left = 0, .top = 100, .right = 1000, .bottom = 800 },
            .pane_rects = &.{},
            .tab_bar_rect = .{ .left = 0, .top = 0, .right = 400, .bottom = 40 },
            .tab_button_rects = &.{},
        },
    };
    try testing.expect(resolve(.{ .x = 700, .y = 20 }, &cands, dragged_id, m1) == null);
}

test "a window's chrome still beats a window BEHIND it" {
    const behind = [_]PaneRect{.{ .id = other_id, .rect = .{ .left = 0, .top = 0, .right = 1000, .bottom = 800 } }};
    const cands = [_]Candidate{
        .{
            .window = 7,
            .z_order = 0,
            .frame_rect = .{ .left = 0, .top = 0, .right = 1000, .bottom = 800 },
            .content_rect = .{ .left = 0, .top = 100, .right = 1000, .bottom = 800 },
            .pane_rects = &.{},
            .tab_bar_rect = .{ .left = 0, .top = 0, .right = 400, .bottom = 40 },
            .tab_button_rects = &.{},
        },
        .{
            .window = 8,
            .z_order = 3,
            .frame_rect = .{ .left = 0, .top = 0, .right = 1000, .bottom = 800 },
            .content_rect = .{ .left = 0, .top = 0, .right = 1000, .bottom = 800 },
            .pane_rects = &behind,
        },
    };
    try testing.expect(resolve(.{ .x = 700, .y = 20 }, &cands, dragged_id, m1) == null);
}

test "a drop lands in ANOTHER window, named by that window's ref" {
    const mine = [_]PaneRect{.{ .id = dragged_id, .rect = .{ .left = 0, .top = 0, .right = 500, .bottom = 800 } }};
    const theirs = [_]PaneRect{.{ .id = other_id, .rect = .{ .left = 2000, .top = 0, .right = 3000, .bottom = 800 } }};
    const cands = [_]Candidate{
        .{
            .window = 1,
            .z_order = 1,
            .content_rect = .{ .left = 0, .top = 0, .right = 1000, .bottom = 800 },
            .pane_rects = &mine,
        },
        .{
            .window = 2,
            .z_order = 0,
            .content_rect = .{ .left = 2000, .top = 0, .right = 3000, .bottom = 800 },
            .pane_rects = &theirs,
        },
    };
    const t = resolve(.{ .x = 2500, .y = 400 }, &cands, dragged_id, m1).?;
    try testing.expect(t == .swap);
    try testing.expectEqual(@as(WindowRef, 2), t.swap.window);
    try testing.expectEqualStrings(other_id, t.swap.pane);
}

test "Target.window answers for every kind" {
    const split: Target = .{ .split = .{ .window = 1, .pane = other_id, .side = .left } };
    const swap: Target = .{ .swap = .{ .window = 2, .pane = other_id } };
    const top: Target = .{ .top_level = .{ .window = 3, .side = .down } };
    const tab: Target = .{ .new_tab = .{ .window = 4, .index = 0 } };
    const win: Target = .{ .new_window = .{ .x = 0, .y = 0 } };
    try testing.expectEqual(@as(?WindowRef, 1), split.window());
    try testing.expectEqual(@as(?WindowRef, 2), swap.window());
    try testing.expectEqual(@as(?WindowRef, 3), top.window());
    try testing.expectEqual(@as(?WindowRef, 4), tab.window());
    try testing.expectEqual(@as(?WindowRef, null), win.window());
}

// -- the sidebar (T1844) ----------------------------------------------------

/// A window whose content starts right of a 200px sidebar, with two stashed
/// rows at y 400-440 and 440-480.
const sidebar_rows = [_]Rect{
    .{ .left = 0, .top = 400, .right = 200, .bottom = 440 },
    .{ .left = 0, .top = 440, .right = 200, .bottom = 480 },
};

fn sidebarCandidate(panes: []const PaneRect, rows: []const Rect) Candidate {
    return .{
        .window = 1,
        .z_order = 0,
        .content_rect = .{ .left = 200, .top = 0, .right = 1200, .bottom = 800 },
        .pane_rects = panes,
        .sidebar_rect = .{ .left = 0, .top = 0, .right = 200, .bottom = 800 },
        .stash_row_rects = rows,
    };
}

test "anywhere on the sidebar means stash" {
    const panes = [_]PaneRect{.{ .id = other_id, .rect = .{ .left = 200, .top = 0, .right = 1200, .bottom = 800 } }};
    const cands = [_]Candidate{sidebarCandidate(&panes, &sidebar_rows)};
    const t = resolve(.{ .x = 100, .y = 700 }, &cands, dragged_id, m1).?;
    try testing.expect(t == .stash);
    try testing.expectEqual(@as(WindowRef, 1), t.window().?);
}

test "the stash index is the gap between stashed rows nearest the pointer" {
    const cands = [_]Candidate{sidebarCandidate(&.{}, &sidebar_rows)};
    const cases = [_]struct { y: i32, index: usize }{
        // The grid section, above every stashed row: the top of the stash.
        .{ .y = 50, .index = 0 },
        .{ .y = 405, .index = 0 }, // upper half of the first row
        .{ .y = 425, .index = 1 }, // lower half of the first row
        .{ .y = 445, .index = 1 }, // upper half of the second
        .{ .y = 470, .index = 2 }, // lower half of the second
        .{ .y = 790, .index = 2 }, // below them all: appends
    };
    for (cases) |c| {
        const t = resolve(.{ .x = 100, .y = c.y }, &cands, dragged_id, m1).?;
        try testing.expectEqual(c.index, t.stash.index);
    }
}

test "with nothing stashed the sidebar stashes at the top" {
    const cands = [_]Candidate{sidebarCandidate(&.{}, &.{})};
    const t = resolve(.{ .x = 100, .y = 600 }, &cands, dragged_id, m1).?;
    try testing.expectEqual(@as(usize, 0), t.stash.index);
}

test "the sidebar beats the edge band and the pane under it" {
    // The open card sits OVER the grid: its rect overlaps the content's left
    // edge band and the pane there, and a point on it is still a stash.
    const panes = [_]PaneRect{.{ .id = other_id, .rect = .{ .left = 0, .top = 0, .right = 1000, .bottom = 800 } }};
    var c = twoPaneCandidate(&panes);
    c.sidebar_rect = .{ .left = 0, .top = 0, .right = 300, .bottom = 800 };
    const cands = [_]Candidate{c};
    const on_band = resolve(.{ .x = 5, .y = 400 }, &cands, dragged_id, m1).?;
    try testing.expect(on_band == .stash);
    const on_pane = resolve(.{ .x = 250, .y = 400 }, &cands, dragged_id, m1).?;
    try testing.expect(on_pane == .stash);
    // Past the card: the pane again.
    const past = resolve(.{ .x = 500, .y = 400 }, &cands, dragged_id, m1).?;
    try testing.expect(past == .swap);
}

test "the tab strip beats the sidebar where they overlap" {
    var c = sidebarCandidate(&.{}, &.{});
    c.tab_bar_rect = .{ .left = 0, .top = 0, .right = 1200, .bottom = 40 };
    const cands = [_]Candidate{c};
    const t = resolve(.{ .x = 100, .y = 20 }, &cands, dragged_id, m1).?;
    try testing.expect(t == .new_tab);
}

test "a hidden sidebar resolves as before" {
    const panes = [_]PaneRect{.{ .id = other_id, .rect = .{ .left = 0, .top = 0, .right = 1000, .bottom = 800 } }};
    const cands = [_]Candidate{twoPaneCandidate(&panes)};
    const t = resolve(.{ .x = 5, .y = 400 }, &cands, dragged_id, m1).?;
    try testing.expect(t == .top_level);
}

test "a point on another window's sidebar stashes THERE" {
    const panes = [_]PaneRect{.{ .id = dragged_id, .rect = .{ .left = 0, .top = 0, .right = 1000, .bottom = 800 } }};
    var other = sidebarCandidate(&.{}, &.{});
    other.window = 2;
    other.z_order = 0;
    other.content_rect = .{ .left = 2200, .top = 0, .right = 3000, .bottom = 800 };
    other.sidebar_rect = .{ .left = 2000, .top = 0, .right = 2200, .bottom = 800 };
    var own = twoPaneCandidate(&panes);
    own.z_order = 1;
    const cands = [_]Candidate{ own, other };
    const t = resolve(.{ .x = 2100, .y = 300 }, &cands, dragged_id, m1).?;
    try testing.expectEqual(@as(WindowRef, 2), t.stash.window);
}

test "T2449: a drop on another window's rail tile joins that window's tab" {
    // Mac PaneDropResolverSidebarTests `joinWindow`: the rail of window 1
    // shows tiles for windows 2 and 3 (its own is left out of the list).
    const tiles = [_]WindowTile{
        .{ .window = 2, .tab = 0xB, .rect = .{ .left = 0, .top = 100, .right = 52, .bottom = 132 } },
        .{ .window = 3, .tab = 0xC, .rect = .{ .left = 0, .top = 140, .right = 52, .bottom = 172 } },
    };
    var c = sidebarCandidate(&.{}, &.{});
    c.window_tiles = &tiles;
    const cands = [_]Candidate{c};
    const on_b = resolve(.{ .x = 20, .y = 110 }, &cands, dragged_id, m1).?;
    try testing.expectEqual(@as(WindowRef, 2), on_b.join_window.window);
    try testing.expectEqual(@as(u64, 0xB), on_b.join_window.tab);
    try testing.expectEqual(c.window, on_b.join_window.host);
    try testing.expectEqual(@as(i32, 100), on_b.join_window.rect.top);
    try testing.expectEqual(@as(?WindowRef, 2), on_b.window());
    const on_c = resolve(.{ .x = 20, .y = 171 }, &cands, dragged_id, m1).?;
    try testing.expectEqual(@as(u64, 0xC), on_c.join_window.tab);
    // Between the tiles, and on this window's own (unlisted) tile: the tray.
    try testing.expect(resolve(.{ .x = 20, .y = 135 }, &cands, dragged_id, m1).? == .stash);
    try testing.expect(resolve(.{ .x = 20, .y = 40 }, &cands, dragged_id, m1).? == .stash);
}

test "T2449: tiles only count on the sidebar that shows them" {
    // A tile rect that lies outside the sidebar is never reached: the point
    // has to be on the sidebar first.
    const tiles = [_]WindowTile{.{ .window = 2, .tab = 1, .rect = .{ .left = 5000, .top = 0, .right = 5052, .bottom = 32 } }};
    var c = sidebarCandidate(&.{}, &.{});
    c.window_tiles = &tiles;
    const cands = [_]Candidate{c};
    const t = resolve(.{ .x = 5010, .y = 10 }, &cands, dragged_id, m1);
    try testing.expect(t == null or t.? != .join_window);
}

test "T1879: a list drag held over another window's group stays in its own list" {
    // Mac `listTarget` drops the sidebar's `windowGroups`: an own row dragged
    // past another window's group in the outline is placed in the list (or
    // the tray), never sent away. A free drag over the same point joins.
    const groups = [_]WindowTile{.{ .window = 2, .tab = 0xB, .rect = .{ .left = 0, .top = 300, .right = 200, .bottom = 500 } }};
    var c = sidebarCandidate(&.{}, &.{});
    c.window_tiles = &groups;
    const held = listTarget(.{ .x = 900, .y = 400 }, c, dragged_id).?;
    try testing.expect(held != .join_window);
    const cands = [_]Candidate{c};
    const free = resolve(.{ .x = 20, .y = 400 }, &cands, dragged_id, m1).?;
    try testing.expectEqual(@as(u64, 0xB), free.join_window.tab);
}

test "Target.window answers for a stash" {
    const s: Target = .{ .stash = .{ .window = 9, .index = 3 } };
    try testing.expectEqual(@as(?WindowRef, 9), s.window());
}

// -- two lists: the panes, and the tray under its hairline (T2303) --------
// Mac PaneDropResolverSidebarTests e77422577, with y flipped: the panes a, b,
// c top-down above the tray's hairline at y=280, the stashed B and A below.

const pane_a = dragged_id;
const pane_b = "CCCCCCCC-0000-4000-8000-000000000003";
const pane_c = "DDDDDDDD-0000-4000-8000-000000000004";
const stashed_a = "EEEEEEEE-0000-4000-8000-000000000005";
const list_rows = [_]PaneRect{
    .{ .id = pane_a, .rect = .{ .left = 0, .top = 20, .right = 240, .bottom = 60 } },
    .{ .id = pane_b, .rect = .{ .left = 0, .top = 60, .right = 240, .bottom = 100 } },
    .{ .id = pane_c, .rect = .{ .left = 0, .top = 100, .right = 240, .bottom = 140 } },
};
const tray_rows = [_]Rect{
    .{ .left = 0, .top = 290, .right = 240, .bottom = 330 },
    .{ .left = 0, .top = 330, .right = 240, .bottom = 370 },
};

fn twoLists() Candidate {
    return .{
        .window = 1,
        .z_order = 0,
        .content_rect = .{ .left = 240, .top = 0, .right = 1200, .bottom = 600 },
        .pane_rects = &.{},
        .sidebar_rect = .{ .left = 0, .top = 0, .right = 240, .bottom = 600 },
        .stash_row_rects = &tray_rows,
        .pane_row_rects = &list_rows,
        .tray_top = 280,
    };
}

fn resolveTwoLists(y: i32, dragging: []const u8) ?Target {
    const cands = [_]Candidate{twoLists()};
    return resolve(.{ .x = 100, .y = y }, &cands, dragging, m1);
}

test "above the tray a drop places the pane in the list" {
    // a dragged below c's middle: the end of the list without it.
    try testing.expectEqual(@as(usize, 2), resolveTwoLists(130, pane_a).?.sidebar_order.index);
    // ...and above b's middle, where it was.
    try testing.expectEqual(@as(usize, 0), resolveTwoLists(75, pane_a).?.sidebar_order.index);
    // c dragged to the top.
    try testing.expectEqual(@as(usize, 0), resolveTwoLists(10, pane_c).?.sidebar_order.index);
    // The empty list below the rows, still above the tray: the end.
    try testing.expectEqual(@as(usize, 2), resolveTwoLists(200, pane_b).?.sidebar_order.index);
    try testing.expectEqual(@as(WindowRef, 1), resolveTwoLists(200, pane_b).?.sidebar_order.window);
}

test "below the tray's hairline a drop stashes" {
    try testing.expectEqual(@as(usize, 0), resolveTwoLists(300, pane_a).?.stash.index);
    try testing.expectEqual(@as(usize, 1), resolveTwoLists(345, pane_a).?.stash.index);
    try testing.expectEqual(@as(usize, 2), resolveTwoLists(590, pane_a).?.stash.index);
    // The hairline itself is the tray's.
    try testing.expect(resolveTwoLists(280, pane_a).? == .stash);
}

test "a stashed pane dragged above the tray comes back into the list" {
    // Below b's middle: between b and c.
    try testing.expectEqual(@as(usize, 2), resolveTwoLists(90, stashed_a).?.sidebar_order.index);
    // Within the tray: a move.
    try testing.expectEqual(@as(usize, 0), resolveTwoLists(300, stashed_a).?.stash.index);
}

test "a row on a list row's middle has not yet passed it" {
    // Mac counts a row only once its middle is strictly above the point.
    try testing.expectEqual(@as(usize, 0), resolveTwoLists(80, pane_a).?.sidebar_order.index);
    try testing.expectEqual(@as(usize, 1), resolveTwoLists(81, pane_a).?.sidebar_order.index);
}

test "a strip on the sidebar's list joins the list" {
    var f: RowFixture = .{};
    var b = f.blade();
    b.dragged = stashed_a;
    const cands = [_]Candidate{twoLists()};
    const t = resolveBlade(.{ .x = 100, .y = 90 }, &cands, b, m1).?;
    try testing.expectEqual(@as(usize, 2), t.sidebar_order.index);
}

test "a list drag is held to its own sidebar wherever the pointer goes" {
    const own = twoLists();
    // Over the grid, level with the gap under b: still the list, at that gap.
    try testing.expectEqual(@as(usize, 1), listTarget(.{ .x = 900, .y = 90 }, own, pane_a).?.sidebar_order.index);
    // Far past the window's top: the top of the list.
    try testing.expectEqual(@as(usize, 0), listTarget(.{ .x = 100, .y = -500 }, own, pane_c).?.sidebar_order.index);
    // Past its bottom: the tray's end - the sidebar's last line is the tray.
    try testing.expectEqual(@as(usize, 2), listTarget(.{ .x = -300, .y = 5000 }, own, pane_a).?.stash.index);
}

test "a list drag over a hidden sidebar has no target" {
    var own = twoLists();
    own.sidebar_rect = null;
    try testing.expect(listTarget(.{ .x = 100, .y = 90 }, own, pane_a) == null);
}

test "Target.window answers for a list place" {
    const s: Target = .{ .sidebar_order = .{ .window = 7, .index = 1 } };
    try testing.expectEqual(@as(?WindowRef, 7), s.window());
}

// -- a strip's targets (T2128, Mac PaneDropResolverTests 2811a3043) -------

const strip_a = "A0000000-0000-4000-8000-00000000000A";
const strip_b = "B0000000-0000-4000-8000-00000000000B";
const card_c = "C0000000-0000-4000-8000-00000000000C";
const card_d = "D0000000-0000-4000-8000-00000000000D";
const strip_e = "E0000000-0000-4000-8000-00000000000E";

/// A collapsed row across a 1000x800 window at the origin: strips a and b on
/// the left, c and d on show, strip e on the right - 10px gutters, 36px
/// strips. b is the strip being dragged.
const row_items = [_]RowItem{
    .{ .rect = .{ .left = 0, .top = 0, .right = 36, .bottom = 800 }, .panes = &.{strip_a} },
    .{ .rect = .{ .left = 46, .top = 0, .right = 82, .bottom = 800 }, .panes = &.{strip_b} },
    .{ .rect = .{ .left = 92, .top = 0, .right = 492, .bottom = 800 }, .panes = &.{card_c} },
    .{ .rect = .{ .left = 502, .top = 0, .right = 954, .bottom = 800 }, .panes = &.{card_d} },
    .{ .rect = .{ .left = 964, .top = 0, .right = 1000, .bottom = 800 }, .panes = &.{strip_e} },
};

const row_panes = [_]PaneRect{
    .{ .id = strip_a, .rect = row_items[0].rect },
    .{ .id = strip_b, .rect = row_items[1].rect },
    .{ .id = card_c, .rect = row_items[2].rect },
    .{ .id = card_d, .rect = row_items[3].rect },
    .{ .id = strip_e, .rect = row_items[4].rect },
};

const test_screen = Rect{ .left = -500, .top = -300, .right = 2060, .bottom = 1140 };

/// Storage for one test's blade: the slots borrow their ids from here.
const RowFixture = struct {
    slots_buf: [8]Slot = undefined,
    ids_buf: [8][]const u8 = undefined,

    fn blade(self: *RowFixture) BladeDrag {
        const slots = bladeSlots(&row_items, .horizontal, strip_b, m1, &self.slots_buf, &self.ids_buf);
        return .{ .window = 1, .slots = slots, .screens = &.{test_screen} };
    }
};

fn rowCandidate() Candidate {
    return .{
        .window = 1,
        .z_order = 0,
        .content_rect = .{ .left = 0, .top = 0, .right = 1000, .bottom = 800 },
        .pane_rects = &row_panes,
    };
}

fn expectIds(want: []const []const u8, got: []const []const u8) !void {
    try testing.expectEqual(want.len, got.len);
    for (want, got) |w, g| try testing.expect(pane_id.eql(w, g));
}

test "a strip has a slot between every two of its row's items but its own" {
    var f: RowFixture = .{};
    const b = f.blade();
    // Before a; [between a and c is where b already is]; c|d; d|e; after e.
    try testing.expectEqual(@as(usize, 4), b.slots.len);
    try expectIds(&.{strip_a}, b.slots[0].beside);
    try expectIds(&.{card_c}, b.slots[1].beside);
    try expectIds(&.{card_d}, b.slots[2].beside);
    try expectIds(&.{strip_e}, b.slots[3].beside);
    try testing.expectEqual(Side.left, b.slots[0].side);
    for (b.slots[1..]) |s| try testing.expectEqual(Side.right, s.side);
    // The c|d slot's caret runs down the middle of their gutter.
    const caret = b.slots[1].caret;
    try testing.expectEqual(@as(i32, 497), caret.left + @divFloor(caret.width(), 2));
    try testing.expectEqual(@as(i32, 800), caret.height());
}

test "a strip dropped in a gutter of its row moves there" {
    var f: RowFixture = .{};
    const b = f.blade();
    const cands = [_]Candidate{rowCandidate()};
    const t = resolveBlade(.{ .x = 497, .y = 400 }, &cands, b, m1).?;
    try testing.expectEqual(@as(WindowRef, 1), t.reorder.window);
    try expectIds(&.{card_c}, t.reorder.beside);
    try testing.expectEqual(Side.right, t.reorder.side);
    // A slot reaches a little way into the cards either side of it.
    const near = resolveBlade(.{ .x = 480, .y = 400 }, &cands, b, m1).?;
    try testing.expect(near == .reorder);
}

test "a strip over a pane has no target there" {
    // No quadrant, no swap: the middle of a card on show means nothing.
    var f: RowFixture = .{};
    const cands = [_]Candidate{rowCandidate()};
    try testing.expectEqual(@as(?Target, null), resolveBlade(.{ .x = 290, .y = 400 }, &cands, f.blade(), m1));
}

test "a strip at the window's edge inserts at the top level" {
    var f: RowFixture = .{};
    const cands = [_]Candidate{rowCandidate()};
    // y grows downward: 10px from the top is the top edge (Mac's y=790).
    const t = resolveBlade(.{ .x = 290, .y = 10 }, &cands, f.blade(), m1).?;
    try testing.expectEqual(@as(WindowRef, 1), t.top_level.window);
    try testing.expectEqual(Side.up, t.top_level.side);
}

test "a strip at the screen's edge tiles that half" {
    var f: RowFixture = .{};
    const b = f.blade();
    const cands = [_]Candidate{rowCandidate()};
    try testing.expectEqual(
        Rect{ .left = -500, .top = -300, .right = 780, .bottom = 1140 },
        resolveBlade(.{ .x = -495, .y = 500 }, &cands, b, m1).?.tile,
    );
    try testing.expectEqual(
        Rect{ .left = 780, .top = -300, .right = 2060, .bottom = 1140 },
        resolveBlade(.{ .x = 2055, .y = 500 }, &cands, b, m1).?.tile,
    );
    try testing.expectEqual(
        Rect{ .left = -500, .top = -300, .right = 2060, .bottom = 420 },
        resolveBlade(.{ .x = 300, .y = -295 }, &cands, b, m1).?.tile,
    );
    try testing.expectEqual(
        Rect{ .left = -500, .top = 420, .right = 2060, .bottom = 1140 },
        resolveBlade(.{ .x = 300, .y = 1135 }, &cands, b, m1).?.tile,
    );
    // Off any edge and off every window: nothing (not a new window).
    try testing.expectEqual(@as(?Target, null), resolveBlade(.{ .x = 1500, .y = 500 }, &cands, b, m1));
}

test "the screen edge is a scaled distance with a pixel of slack" {
    const screens = [_]Rect{test_screen};
    const m2 = Metrics.forScale(2.0);
    try testing.expectEqual(@as(i32, 24), m2.screen_edge_band);
    // 20px in is past a 100% band but inside a 200% one.
    try testing.expectEqual(@as(?Rect, null), tileFrame(.{ .x = -480, .y = 0 }, &screens, m1));
    try testing.expect(tileFrame(.{ .x = -480, .y = 0 }, &screens, m2) != null);
    // A pointer pinned one pixel past the edge still tiles.
    try testing.expect(tileFrame(.{ .x = -501, .y = 0 }, &screens, m1) != null);
    try testing.expectEqual(@as(?Rect, null), tileFrame(.{ .x = -503, .y = 0 }, &screens, m1));
}

test "a strip over another window has only its edges" {
    var f: RowFixture = .{};
    const b = f.blade();
    const other_panes = [_]PaneRect{.{ .id = other_id, .rect = .{ .left = 1200, .top = 0, .right = 1800, .bottom = 800 } }};
    const other: Candidate = .{
        .window = 2,
        .z_order = 0,
        .content_rect = .{ .left = 1200, .top = 0, .right = 1800, .bottom = 800 },
        .pane_rects = &other_panes,
    };
    const cands = [_]Candidate{ rowCandidate(), other };
    try testing.expectEqual(@as(?Target, null), resolveBlade(.{ .x = 1500, .y = 400 }, &cands, b, m1));
    const t = resolveBlade(.{ .x = 1790, .y = 400 }, &cands, b, m1).?;
    try testing.expectEqual(@as(WindowRef, 2), t.top_level.window);
    try testing.expectEqual(Side.right, t.top_level.side);
}

test "a window lying over the strip's row takes the point from its slots" {
    var f: RowFixture = .{};
    const b = f.blade();
    // Window 2 is in front and covers the c|d gutter of window 1's row.
    const front: Candidate = .{
        .window = 2,
        .z_order = 0,
        .content_rect = .{ .left = 400, .top = 200, .right = 1000, .bottom = 600 },
        .pane_rects = &.{},
    };
    var own = rowCandidate();
    own.z_order = 1;
    const cands = [_]Candidate{ own, front };
    try testing.expectEqual(@as(?Target, null), resolveBlade(.{ .x = 497, .y = 400 }, &cands, b, m1));
    // Below the front window the same gutter is a slot again.
    try testing.expect(resolveBlade(.{ .x = 497, .y = 700 }, &cands, b, m1).? == .reorder);
}

test "a column's slots run top to bottom" {
    const top = "10000000-0000-4000-8000-000000000001";
    const middle = "20000000-0000-4000-8000-000000000002";
    const bottom = "30000000-0000-4000-8000-000000000003";
    // y grows downward: the column's first item is the one with the least y.
    const items = [_]RowItem{
        .{ .rect = .{ .left = 0, .top = 0, .right = 800, .bottom = 36 }, .panes = &.{top} },
        .{ .rect = .{ .left = 0, .top = 46, .right = 800, .bottom = 490 }, .panes = &.{middle} },
        .{ .rect = .{ .left = 0, .top = 500, .right = 800, .bottom = 800 }, .panes = &.{bottom} },
    };
    var out: [4]Slot = undefined;
    var ids: [4][]const u8 = undefined;
    const slots = bladeSlots(&items, .vertical, top, m1, &out, &ids);
    try testing.expectEqual(@as(usize, 2), slots.len);
    try expectIds(&.{middle}, slots[0].beside);
    try expectIds(&.{bottom}, slots[1].beside);
    try testing.expectEqual(Side.down, slots[0].side);
    try testing.expectEqual(Side.down, slots[1].side);
    // In the gutter between middle and bottom.
    try testing.expectEqual(@as(i32, 495), slots[0].caret.top + @divFloor(slots[0].caret.height(), 2));
}

test "a strip of a column in a row leaves its column" {
    // b is one pane of the column [b, x]: the slots name the column by what
    // is left of it.
    const x = "F0000000-0000-4000-8000-00000000000F";
    const items = [_]RowItem{
        .{ .rect = .{ .left = 0, .top = 0, .right = 36, .bottom = 800 }, .panes = &.{strip_a} },
        .{ .rect = .{ .left = 46, .top = 0, .right = 82, .bottom = 800 }, .panes = &.{ strip_b, x } },
        .{ .rect = .{ .left = 92, .top = 0, .right = 992, .bottom = 800 }, .panes = &.{card_c} },
    };
    var out: [4]Slot = undefined;
    var ids: [4][]const u8 = undefined;
    const slots = bladeSlots(&items, .horizontal, strip_b, m1, &out, &ids);
    try testing.expectEqual(@as(usize, 4), slots.len);
    try expectIds(&.{strip_a}, slots[0].beside);
    try expectIds(&.{strip_a}, slots[1].beside);
    try expectIds(&.{x}, slots[2].beside);
    try expectIds(&.{card_c}, slots[3].beside);
}

test "a row holding only the dragged strip has no slots" {
    const items = [_]RowItem{row_items[1]};
    var out: [2]Slot = undefined;
    var ids: [2][]const u8 = undefined;
    try testing.expectEqual(@as(usize, 0), bladeSlots(&items, .horizontal, strip_b, m1, &out, &ids).len);
}

test "a strip on the sidebar stashes" {
    var f: RowFixture = .{};
    var c = rowCandidate();
    c.sidebar_rect = .{ .left = -240, .top = 0, .right = 0, .bottom = 800 };
    const cands = [_]Candidate{c};
    const t = resolveBlade(.{ .x = -100, .y = 400 }, &cands, f.blade(), m1).?;
    try testing.expectEqual(@as(WindowRef, 1), t.stash.window);
    try testing.expectEqual(@as(usize, 0), t.stash.index);
}

test "Target.window answers for a reorder and a tile" {
    const r: Target = .{ .reorder = .{ .window = 4, .beside = &.{}, .side = .left, .caret = test_screen } };
    try testing.expectEqual(@as(?WindowRef, 4), r.window());
    const t: Target = .{ .tile = test_screen };
    try testing.expectEqual(@as(?WindowRef, null), t.window());
}

// ---------------------------------------------------------------------------
// Drag to a tab (T4277)

const hdr_ids = [_][]const u8{
    "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
    "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb",
    "cccccccccccccccccccccccccccccccccccc",
};
const hdr_tabs = [_]Rect{
    .{ .left = 10, .top = 0, .right = 110, .bottom = 28 },
    .{ .left = 110, .top = 0, .right = 210, .bottom = 28 },
};

/// A left pane holding two tabs (a on show, b behind) and a lone right
/// pane c, each with a 28px header.
fn tabbedCandidate() Candidate {
    const S = struct {
        const panes = [_]PaneRect{
            .{ .id = hdr_ids[0], .rect = .{ .left = 0, .top = 0, .right = 500, .bottom = 800 } },
            .{ .id = hdr_ids[2], .rect = .{ .left = 500, .top = 0, .right = 1000, .bottom = 800 } },
        };
        const lone_tabs = [_]Rect{.{ .left = 510, .top = 0, .right = 900, .bottom = 28 }};
        const headers = [_]Header{
            .{
                .band = .{ .left = 0, .top = 0, .right = 500, .bottom = 28 },
                .tabs = &hdr_tabs,
                .ids = hdr_ids[0..2],
                .shown = hdr_ids[0],
            },
            .{
                .band = .{ .left = 500, .top = 0, .right = 1000, .bottom = 28 },
                .tabs = &lone_tabs,
                .ids = hdr_ids[2..3],
                .shown = hdr_ids[2],
            },
        };
    };
    var c = twoPaneCandidate(&S.panes);
    c.headers = &S.headers;
    return c;
}

const elsewhere = "dddddddddddddddddddddddddddddddddddd";

test "headerIndexAt: the first tab whose middle is right of the pointer (T4277)" {
    try testing.expectEqual(@as(usize, 0), headerIndexAt(&hdr_tabs, 0));
    try testing.expectEqual(@as(usize, 0), headerIndexAt(&hdr_tabs, 59));
    try testing.expectEqual(@as(usize, 1), headerIndexAt(&hdr_tabs, 60));
    try testing.expectEqual(@as(usize, 1), headerIndexAt(&hdr_tabs, 159));
    try testing.expectEqual(@as(usize, 2), headerIndexAt(&hdr_tabs, 160));
    try testing.expectEqual(@as(usize, 2), headerIndexAt(&hdr_tabs, 499));
}

test "a pane dropped on another place's header becomes a tab there, before the edge band (T4277)" {
    const c = tabbedCandidate();
    const m = Metrics.forScale(1.0);
    // y=5 is inside the top edge band: the header outranks it.
    const t = resolve(.{ .x = 150, .y = 5 }, &.{c}, elsewhere, m).?;
    try testing.expect(t == .tab);
    try testing.expectEqualStrings(hdr_ids[0], t.tab.anchor);
    try testing.expectEqual(@as(usize, 1), t.tab.index);
    // The caret sits on the seam before tab 1.
    try testing.expect(t.tab.caret.left <= 110 and t.tab.caret.right > 110);
    try testing.expectEqual(@as(i32, 0), t.tab.caret.top);
    try testing.expectEqual(@as(i32, 28), t.tab.caret.bottom);
    // Past the last tab's middle it appends.
    try testing.expectEqual(@as(usize, 2), resolve(.{ .x = 400, .y = 10 }, &.{c}, elsewhere, m).?.tab.index);
    // A lone place's header: its title is one tab.
    const lone = resolve(.{ .x = 520, .y = 10 }, &.{c}, hdr_ids[0], m).?;
    try testing.expect(lone == .tab);
    try testing.expectEqualStrings(hdr_ids[2], lone.tab.anchor);
    try testing.expectEqual(@as(usize, 0), lone.tab.index);
    try testing.expectEqual(@as(usize, 1), resolve(.{ .x = 800, .y = 10 }, &.{c}, hdr_ids[0], m).?.tab.index);
    // Below the header the pane's own zones answer as before.
    try testing.expect(resolve(.{ .x = 250, .y = 400 }, &.{c}, elsewhere, m).? == .swap);
}

test "dropped back where it already is, a tab is no drop at all (T4277)" {
    const c = tabbedCandidate();
    const m = Metrics.forScale(1.0);
    // Tab b (index 1) either side of itself: the seams 1 and 2.
    try testing.expectEqual(@as(?Target, null), resolve(.{ .x = 100, .y = 10 }, &.{c}, hdr_ids[1], m));
    try testing.expectEqual(@as(?Target, null), resolve(.{ .x = 300, .y = 10 }, &.{c}, hdr_ids[1], m));
    // ...but before tab a it reorders.
    const t = resolve(.{ .x = 20, .y = 10 }, &.{c}, hdr_ids[1], m).?;
    try testing.expectEqual(@as(usize, 0), t.tab.index);
    // A lone pane on its own header: nothing, wherever on it.
    try testing.expectEqual(@as(?Target, null), resolve(.{ .x = 520, .y = 10 }, &.{c}, hdr_ids[2], m));
    try testing.expectEqual(@as(?Target, null), resolve(.{ .x = 990, .y = 10 }, &.{c}, hdr_ids[2], m));
}

test "the tab index depends on the pointer alone, so it never oscillates (T4277)" {
    // Sweeping right across a header the index only ever grows: it is read
    // against resting tabs, never against tabs moved aside for the slot.
    const c = tabbedCandidate();
    const m = Metrics.forScale(1.0);
    var last: usize = 0;
    var x: i32 = 0;
    while (x < 500) : (x += 1) {
        const t = resolve(.{ .x = x, .y = 10 }, &.{c}, elsewhere, m).?;
        try testing.expect(t.tab.index >= last);
        last = t.tab.index;
    }
    try testing.expectEqual(@as(usize, 2), last);
}

test "a dragged tab on show reads its own place as its heir's: its edge splits the heir, its strip still knows it (T4314)" {
    // tabbedCandidate: a on show with b behind it on the left, c alone on
    // the right. Dragging a, its place is renamed b.
    const m = Metrics.forScale(1.0);
    var rects = [_]PaneRect{
        .{ .id = hdr_ids[0], .rect = .{ .left = 0, .top = 0, .right = 500, .bottom = 800 } },
        .{ .id = hdr_ids[2], .rect = .{ .left = 500, .top = 0, .right = 1000, .bottom = 800 } },
    };
    const lone_tabs = [_]Rect{.{ .left = 510, .top = 0, .right = 900, .bottom = 28 }};
    var headers = [_]Header{
        .{ .band = .{ .left = 0, .top = 0, .right = 500, .bottom = 28 }, .tabs = &hdr_tabs, .ids = hdr_ids[0..2], .shown = hdr_ids[0] },
        .{ .band = .{ .left = 500, .top = 0, .right = 1000, .bottom = 28 }, .tabs = &lone_tabs, .ids = hdr_ids[2..3], .shown = hdr_ids[2] },
    };
    // Before the rename its own place is the dragged pane's own rect, where
    // every zone is a drop onto itself: nothing at its edge or its center.
    var c = twoPaneCandidate(&rects);
    c.headers = &headers;
    try testing.expectEqual(@as(?Target, null), resolve(.{ .x = 60, .y = 400 }, &.{c}, hdr_ids[0], m));
    try testing.expectEqual(@as(?Target, null), resolve(.{ .x = 250, .y = 400 }, &.{c}, hdr_ids[0], m));

    renamePlace(&rects, &headers, hdr_ids[0], hdr_ids[1]);
    try testing.expectEqualStrings(hdr_ids[1], rects[0].id);
    try testing.expectEqualStrings(hdr_ids[2], rects[1].id);
    try testing.expectEqualStrings(hdr_ids[1], headers[0].shown);
    // The header's tabs keep the dragged tab: either side of it is nothing.
    try testing.expectEqualStrings(hdr_ids[0], headers[0].ids[0]);

    // A drop near its own place's left edge (inside the pane, off the
    // window's edge band) splits the heir's place.
    const t = resolve(.{ .x = 60, .y = 400 }, &.{c}, hdr_ids[0], m).?;
    try testing.expect(t == .split);
    try testing.expectEqualStrings(hdr_ids[1], t.split.pane);
    // The center names the heir; the window refuses a swap with its own
    // place (`pane_tabs.sameGroup`).
    const mid = resolve(.{ .x = 250, .y = 400 }, &.{c}, hdr_ids[0], m).?;
    try testing.expect(mid == .swap and pane_id.eql(mid.swap.pane, hdr_ids[1]));
    // Its own strip: before tab 0 and after tab 0 (seams 0 and 1) nothing,
    // past b it reorders, anchored on the heir.
    try testing.expectEqual(@as(?Target, null), resolve(.{ .x = 20, .y = 10 }, &.{c}, hdr_ids[0], m));
    try testing.expectEqual(@as(?Target, null), resolve(.{ .x = 100, .y = 10 }, &.{c}, hdr_ids[0], m));
    const re = resolve(.{ .x = 300, .y = 10 }, &.{c}, hdr_ids[0], m).?;
    try testing.expect(re == .tab);
    try testing.expectEqual(@as(usize, 2), re.tab.index);
    try testing.expectEqualStrings(hdr_ids[1], re.tab.anchor);
}
