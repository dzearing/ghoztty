//! Z-order policy for the win32 layered overlays — the banner strip
//! (`BannerOverlay`), the dim overlay (`DimOverlay`), the themed scrollbar
//! (`Scrollbar`), the read-only badge, the key-state indicator, the
//! hovered-URL bubble (`Surface.setMouseOverLink`, T180) and the resize
//! overlay (`Window.showResizeOverlay`). All of
//! them are `WS_POPUP` windows owned by the pane/window they decorate, which
//! is what keeps them glued above the terminal content: Windows never lets
//! an owned window sink below its owner, so the *relative* ordering is an
//! invariant we get for free.
//!
//! What ownership does NOT give us is anything about the windows in between.
//! Two ways an overlay ends up floating over OTHER applications, both of
//! them permanent until something re-places the popup — and until T142
//! every reposition said `SWP_NOZORDER`, i.e. "don't touch the z-order":
//!
//!   1. A stray `WS_EX_TOPMOST`. We never set it on an overlay, but any
//!      other process can (T142: a T131 verification probe did exactly that
//!      and never put it back, so for the rest of the day the banners of
//!      background windows sat over whatever was in front).
//!   2. Simply being SHOWN while its owner is not in front. `SWP_SHOWWINDOW`
//!      lifts a popup to the top of the non-topmost band, above unrelated
//!      windows — and it stays there. This one needs no stray probe at all,
//!      and it is measurable at baseline: `overlay-zorder.ps1` found a
//!      freshly-set banner on a BACKGROUND window sitting above the
//!      foreground window of the same app.
//!
//! So a reposition now re-checks both and heals them
//! (`win32.healOverlayZOrder` + `seatedAboveOwner`). The topmost check is
//! owner-RELATIVE, which is the subtlety: an overlay is *supposed* to be
//! topmost when its owner is, because Windows propagates the bit to owned
//! windows. That happens for real — `toggle_window_float_on_top`
//! (`App.zig`) and the quick terminal both make a window topmost — so
//! "clear the bit whenever we see it" would drop the banner out of the
//! topmost band and hide it behind its own window. Only an overlay that is
//! topmost while its owner is NOT is a stray.
//!
//! THE SET IS CLOSED (T721). Every `WS_POPUP` under `src/apprt/win32` has a
//! verdict now, so the next reader does not have to re-derive one:
//!
//!   - HEALED, the list at the top of this doc: banner strip, dim overlay,
//!     themed scrollbar, read-only badge, key-state indicator, hovered-URL
//!     bubble, resize overlay, drop highlight. All passive
//!     (`WS_EX_NOACTIVATE`), all decorations of a pane or window, all able to
//!     be visible while their owner is in the background — which is the whole
//!     defect.
//!   - NOT HEALED, and must not be: the find bar (`Surface.ensureSearchBar`)
//!     and the command palette (`Surface.ensureCommandPalette`). These are
//!     ACTIVATABLE popups — no `WS_EX_NOACTIVATE`, `SW_SHOW` activates them,
//!     focus goes into their own EDIT — and both DISMISS THEMSELVES the
//!     instant activation leaves them (the palette on `WM_ACTIVATE`/
//!     `WA_INACTIVE`, the find bar on `EN_KILLFOCUS` of its edit, both in
//!     `App.zig`). A popup that cannot be visible while its owner is in the
//!     background cannot reach either case above, so the heal would be dead
//!     code rather than a fix. Measured, not assumed: section I of
//!     `test\win32\overlay-zorder.ps1` drives both, and its I3 arm shows a
//!     stray topmost surviving a close/reopen and the popup dismissing anyway.
//!   - SEATED ON EVERY SHOW, by its own walk: the pane grab handle
//!     (`PaneGrabHandle`, T1830). Passive like the HEALED set, but it must
//!     sit ABOVE them - it is drawn over a pane's banner strip, which must not
//!     paint through it - so instead of `healOverlayZOrder`'s
//!     directly-above-the-owner it is inserted below the first visible window
//!     that is not the top-level's own (`seatAfter`), after the same
//!     stray-topmost check. It hides the moment the pointer is not over its
//!     window's own content, so it cannot linger over another app. (The pane
//!     sidebar's hover-open card was seated the same way until T2289 retired
//!     it with Mac's hover-open.)
//!   - NOT OURS: the tooltips (`ViewerNavBar`, `KeyStateIndicator`, `Window`, `PaneSidebar`, `help_tooltip`) are
//!     system `TOOLTIPS_CLASS` windows the OS places itself. They are created
//!     UNOWNED through `tooltip_window.create` (T1866) - owned, a topmost tip
//!     dragged a background window over the user's frontmost one (T1842) -
//!     so each owner destroys its own. And the modal dialogs
//!     (`ConfirmDialog`, `RenameDialog`, `MachineChooser`, `HostSettingsDialog`,
//!     `NewProcessDialog`, `BannerDialog`, `AgentIntegrationsDialog`,
//!     `UpdateProgress`) are activated top-levels with a caption. Nor are the
//!     app's own top-levels (`Window.zig`), one of which — the quick terminal —
//!     is a frameless `WS_POPUP` in its own right. None of these decorates
//!     anything, so there is no owner to be seated above.
//!   - NOT PRODUCT: the `WS_POPUP` fixtures inside `BannerOverlay`'s own tests
//!     and `class_redraw.measureResize`, which exist for the length of a test.
//!
//! A `grep WS_POPUP src\apprt\win32` is the sweep that produced that list; run
//! it again and every hit should land in one of the buckets above.
//!
//! No OS imports, so this unit-tests in every app-runtime lane (the
//! `split_geometry.zig` pattern); the windowing half is `healOverlayZOrder`
//! in `win32.zig`.

const std = @import("std");
const testing = std.testing;

/// `WS_EX_TOPMOST`. Duplicated from `win32.zig` so this policy stays
/// importable from lanes with no win32 bindings; `win32.zig` asserts at
/// comptime that the two agree.
pub const ex_topmost: u32 = 0x00000008;

pub fn isTopmost(ex_style: u32) bool {
    return ex_style & ex_topmost != 0;
}

/// True when the overlay's topmost bit is one nobody in this app asked for:
/// set on the overlay while its owner's top-level window is not topmost.
/// Such an overlay floats over other applications' foreground windows and,
/// unhealed, stays that way forever.
///
/// `owner_ex` must come from the owner's TOP-LEVEL ancestor: `WS_EX_TOPMOST`
/// is a property of top-level windows, and our pane overlays are owned by a
/// child (the surface HWND), which never carries the bit.
pub fn isStray(overlay_ex: u32, owner_ex: u32) bool {
    return isTopmost(overlay_ex) and !isTopmost(owner_ex);
}

/// How many times a band change is attempted before we give up and log
/// (T277). `SetWindowPos` can report SUCCESS on a `HWND_TOPMOST` it did not
/// make: measured on this box with no foreground window (a background
/// desktop, a locked session, the gap between two windows taking focus), the
/// first call returns TRUE with `GetLastError() == 0` and `WS_EX_TOPMOST`
/// still clear, while an identical call issued immediately after takes. So
/// the outcome is READ BACK rather than inferred from the return value.
///
/// Three, not one and not a spin: the second attempt is the one that has been
/// observed to land, and a window that will not change bands at all must not
/// wedge the UI thread.
pub const band_change_attempts: u8 = 3;

/// True once the window's ex-style agrees with the band we asked for, i.e.
/// there is nothing left to retry. The only honest test of a band change,
/// because the API's own success value does not imply it.
pub fn bandSettled(ex_style: u32, want_topmost: bool) bool {
    return isTopmost(ex_style) == want_topmost;
}

/// One window in the run directly above a top-level window, nearest first
/// (`GetWindow(.., GW_HWNDPREV)` from the root): what `seatAfter` needs to
/// know about it.
pub const ZStep = struct {
    /// The popup being seated.
    is_self: bool = false,
    /// Owned by the same top-level window: a pane's banner strip, dim
    /// overlay, scrollbar, badge. A seated popup goes ABOVE these.
    is_sibling: bool = false,
    is_visible: bool = true,
    /// In the other band than the root (a topmost window above a normal
    /// root: the taskbar, an always-on-top app). The root's band ends here,
    /// so a walk that reaches one has reached the top (T4070): seating below
    /// it would put the popup INTO the topmost band.
    other_band: bool = false,
};

/// The index in `above` the popup is inserted AFTER (i.e. placed directly
/// below), or null for the top of the band. That is the first visible window
/// above the root that is not one of the root's own popups: the popup lands
/// above all of its siblings and below everything that is not this window's,
/// so one shown on a background window never floats over another app (the
/// T142 shape this file describes).
pub fn seatAfter(above: []const ZStep) ?usize {
    for (above, 0..) |s, i| {
        if (isSeat(s)) return i;
    }
    return null;
}

/// Is this the window a popup seats directly below? `seatAfter`'s test for
/// one step, for a walker that reads the z-order one window at a time and
/// must not stop early (T4070).
pub fn isSeat(s: ZStep) bool {
    return !(s.is_self or s.is_sibling or !s.is_visible);
}

/// How a walk up from the root ended, and therefore where the popup goes
/// (T4070). `top` is only ever right when the walk reached the top of the
/// z-order and found NOTHING visible that is not this window's: then the
/// window already is the frontmost, and the top of the band raises it over
/// nothing. A walk that was cut short knows no such thing - a background
/// window routinely has hundreds of hidden windows above it - so it seats
/// below the first foreign window it saw, hidden or not, which is still above
/// the root and therefore still below every visible window above that.
/// Raising an owned popup to the top drags its OWNER up with it: the whole
/// Ghoztty window jumping in front of the app the user is in.
pub const WalkEnd = enum { reached_top, cut_short };

pub const Seat = union(enum) {
    /// Directly below the window at this step.
    after: usize,
    /// The top of the band.
    top,
};

/// The seat for a walk of `above` (nearest first) that ended as `end`.
/// `seatAfter` decides when a visible foreign window was seen; otherwise a
/// cut-short walk falls back to the first foreign window of any visibility,
/// and only a walk that reached the top answers `top`. A cut-short walk that
/// saw nothing but this window's own popups seats below the last one it saw:
/// never the top.
pub fn seatFor(above: []const ZStep, end: WalkEnd) Seat {
    var w: SeatWalk = .{};
    for (above) |s| if (w.feed(s)) |seat| return seat;
    return w.finish(end);
}

/// `seatFor` one step at a time, for the window code's walk up the live
/// z-order: no buffer, so no fixed cap to run out of (the pre-T4070 walk
/// stopped after 64 windows and answered the top).
pub const SeatWalk = struct {
    i: usize = 0,
    first_foreign: ?usize = null,

    /// Feed the next window above (nearest first). Non-null: the seat is
    /// decided, stop walking.
    pub fn feed(self: *SeatWalk, s: ZStep) ?Seat {
        if (s.other_band) return self.finish(.reached_top);
        defer self.i += 1;
        if (isSeat(s)) return .{ .after = self.i };
        if (self.first_foreign == null and !s.is_self and !s.is_sibling) self.first_foreign = self.i;
        return null;
    }

    /// The walk is over without a visible foreign window.
    pub fn finish(self: *const SeatWalk, end: WalkEnd) Seat {
        if (end == .reached_top or self.i == 0) return .top;
        if (self.first_foreign) |f| return .{ .after = f };
        return .{ .after = self.i - 1 };
    }
};

test "seatFor: only a walk that reached the top answers top (T4070)" {
    const hidden_foreign: ZStep = .{ .is_visible = false };
    // Nothing visible above, and the walk saw the whole chain: top.
    try testing.expectEqual(Seat.top, seatFor(&.{ .{ .is_sibling = true }, hidden_foreign }, .reached_top));
    // The same, cut short: below the first foreign window, hidden or not.
    try testing.expectEqual(Seat{ .after = 1 }, seatFor(&.{ .{ .is_sibling = true }, hidden_foreign, hidden_foreign }, .cut_short));
    // Cut short over nothing but siblings: below the last one seen, never top.
    try testing.expectEqual(Seat{ .after = 1 }, seatFor(&.{ .{ .is_sibling = true }, .{ .is_self = true } }, .cut_short));
    // A visible foreign window decides whatever the ending.
    try testing.expectEqual(Seat{ .after = 2 }, seatFor(&.{ hidden_foreign, .{ .is_sibling = true }, .{} }, .cut_short));
    try testing.expectEqual(Seat{ .after = 2 }, seatFor(&.{ hidden_foreign, .{ .is_sibling = true }, .{} }, .reached_top));
    // Nothing above the root at all.
    try testing.expectEqual(Seat.top, seatFor(&.{}, .reached_top));
    // The frontmost normal window: the walk meets the topmost band (the
    // taskbar) first. That is the top of OUR band - never below the taskbar,
    // which would make the popup topmost - even though the walk did not reach
    // the end of the chain.
    try testing.expectEqual(Seat.top, seatFor(&.{ .{ .is_sibling = true }, hidden_foreign, .{ .other_band = true }, .{} }, .cut_short));
    // A visible foreign window before the band boundary still decides.
    try testing.expectEqual(Seat{ .after = 1 }, seatFor(&.{ hidden_foreign, .{}, .{ .other_band = true } }, .cut_short));
}

test "seatAfter: above its siblings, below the first foreign window" {
    // Nothing above the root: top of the band.
    try testing.expectEqual(@as(?usize, null), seatAfter(&.{}));
    // Banner + dim overlay of this window, then another app's window.
    try testing.expectEqual(@as(?usize, 2), seatAfter(&.{
        .{ .is_sibling = true },
        .{ .is_sibling = true },
        .{},
    }));
    // The popup itself and a hidden foreign window are passed over.
    try testing.expectEqual(@as(?usize, 3), seatAfter(&.{
        .{ .is_self = true },
        .{ .is_visible = false },
        .{ .is_sibling = true },
        .{},
    }));
    // Only siblings: the top.
    try testing.expectEqual(@as(?usize, null), seatAfter(&.{ .{ .is_sibling = true }, .{ .is_self = true } }));
}

test "bandSettled: only the ex-style answers, in both directions" {
    try testing.expect(bandSettled(ex_topmost, true));
    try testing.expect(!bandSettled(0, true));
    try testing.expect(bandSettled(0, false));
    try testing.expect(!bandSettled(ex_topmost, false));
    // Unrelated bits never decide it. 0x100 is WS_EX_WINDOWEDGE, which every
    // ordinary top-level window carries — and is exactly what the failing
    // T277 read back looked like.
    try testing.expect(!bandSettled(0x100, true));
    try testing.expect(bandSettled(0x100, false));
    try testing.expect(bandSettled(0x100 | ex_topmost, true));
}

test "band_change_attempts leaves room for the retry that lands" {
    // One attempt is the bug this constant exists to fix; an unbounded spin
    // would hang the UI thread on a window that will not move.
    try testing.expect(band_change_attempts >= 2);
    try testing.expect(band_change_attempts <= 5);
}

/// One window seen while walking DOWN from the owner through the windows
/// stacked directly above it, looking for the overlay.
pub const WalkWindow = struct {
    /// This is the overlay we are placing.
    is_self: bool,
    /// Hidden windows are in the z-order but cannot occlude anything.
    is_visible: bool,
    /// Another popup owned by the same window — a sibling overlay of another
    /// pane. Harmless between us and our owner.
    is_sibling: bool,
};

pub const WalkStep = enum {
    /// The overlay is already seated directly above its owner (modulo
    /// hidden and sibling windows): nothing to do.
    seated,
    /// This window neither is us nor could occlude us: look further down.
    keep_walking,
    /// A foreign visible window sits between the overlay and its owner —
    /// which means the overlay is somewhere above it, over other apps.
    reseat,
};

pub fn walkStep(w: WalkWindow) WalkStep {
    if (w.is_self) return .seated;
    if (!w.is_visible) return .keep_walking;
    if (w.is_sibling) return .keep_walking;
    return .reseat;
}

test "walkStep: seated when we are the first thing above the owner" {
    try testing.expectEqual(WalkStep.seated, walkStep(.{
        .is_self = true,
        .is_visible = true,
        .is_sibling = true,
    }));
    // Ourselves while hidden still counts as seated — a hidden overlay has
    // no z-order problem, and hiding is how the panes of inactive tabs park.
    try testing.expectEqual(WalkStep.seated, walkStep(.{
        .is_self = true,
        .is_visible = false,
        .is_sibling = true,
    }));
}

test "walkStep: hidden and sibling windows do not count as occluders" {
    // A hidden window of any provenance: keep looking.
    try testing.expectEqual(WalkStep.keep_walking, walkStep(.{
        .is_self = false,
        .is_visible = false,
        .is_sibling = false,
    }));
    // Another pane's overlay on the same window: fine to be above us.
    try testing.expectEqual(WalkStep.keep_walking, walkStep(.{
        .is_self = false,
        .is_visible = true,
        .is_sibling = true,
    }));
}

test "walkStep: a foreign visible window between us and the owner means reseat" {
    try testing.expectEqual(WalkStep.reseat, walkStep(.{
        .is_self = false,
        .is_visible = true,
        .is_sibling = false,
    }));
}

test "isStray only fires on overlay-topmost, owner-not" {
    // WS_EX_LAYERED | WS_EX_NOACTIVATE | WS_EX_TOOLWINDOW — what the pane
    // overlays are actually created with.
    const overlay: u32 = 0x00080000 | 0x08000000 | 0x00000080;
    // A plain window (WS_EX_APPWINDOW-ish) and a float-on-top one.
    const plain: u32 = 0x00040000;
    const floating: u32 = plain | ex_topmost;

    // Healthy: neither is topmost.
    try testing.expect(!isStray(overlay, plain));
    // The T142 defect: a stray probe topmosted the overlay only.
    try testing.expect(isStray(overlay | ex_topmost, plain));
    // Legitimate: `toggle_window_float_on_top` / quick terminal — the OS
    // propagates the owner's bit to the overlay, and clearing it would hide
    // the banner behind its own window.
    try testing.expect(!isStray(overlay | ex_topmost, floating));
    // Owner topmost, overlay not (mid-propagation): not ours to "fix" by
    // clearing a bit that is already clear.
    try testing.expect(!isStray(overlay, floating));
}

test "isTopmost reads only the topmost bit" {
    try testing.expect(!isTopmost(0));
    try testing.expect(isTopmost(ex_topmost));
    try testing.expect(!isTopmost(~ex_topmost));
    try testing.expect(isTopmost(0xFFFFFFFF));
}
