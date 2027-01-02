const Window = @import("Window.zig");

const std = @import("std");
const builtin = @import("builtin");
const App = @import("App.zig");
const PaneView = @import("PaneView.zig");
const pane_stash = @import("pane_stash.zig");
const PaneSidebar = @import("PaneSidebar.zig");
const w32 = @import("win32.zig");
const FrameClock = @import("FrameClock.zig");
const chrome_comp = @import("chrome_comp.zig");
const chrome_host_handoff = @import("chrome_host_handoff.zig");
const tree_shadow_keep = @import("tree_shadow_keep.zig");
const pane_layer_fade = @import("pane_layer_fade.zig");
const handoff_veil = @import("handoff_veil.zig");
const viewer_fade_park = @import("viewer_fade_park.zig");
const window_lifecycle = @import("window_lifecycle.zig");
const StripFace = @import("StripFace.zig").StripFace;
const desk_palette = @import("desk_palette.zig");
const rearrange_header = @import("rearrange_header.zig");
const pane_drop = @import("pane_drop.zig");
const pane_relocate = @import("pane_relocate.zig");
const drop_highlight = @import("drop_highlight.zig");
const DropHighlight = @import("DropHighlight.zig");
const PaneDragGhost = @import("PaneDragGhost.zig");
const pane_drag_ghost = @import("pane_drag_ghost.zig");
const window_broadcast = @import("window_broadcast.zig");
const prof = @import("handoff_profile.zig");
const PaneDesk = @import("PaneDesk.zig");
const Surface = @import("Surface.zig");
const viewer_warm_park = @import("viewer_warm_park.zig");
const adopt_redraw = @import("adopt_redraw.zig");
const pane_overlay_sync = @import("pane_overlay_sync.zig");
const restore_handoff_gate = @import("restore_handoff_gate.zig");
const viewer_reveal_wait = @import("viewer_reveal_wait.zig");

const BUSY_LIGHT_TIMER_ID = Window.BUSY_LIGHT_TIMER_ID;
const COMP_DRAG_TIMER_ID = Window.COMP_DRAG_TIMER_ID;
const DESK_FADE_TIMER_ID = Window.DESK_FADE_TIMER_ID;
const DRAG_QUIET_TIMER_ID = Window.DRAG_QUIET_TIMER_ID;
const FOCUS_GLOW_TICK_MS = Window.FOCUS_GLOW_TICK_MS;
const FOCUS_GLOW_TIMER_ID = Window.FOCUS_GLOW_TIMER_ID;
const FULLSCREEN_POLL_TIMER_ID = Window.FULLSCREEN_POLL_TIMER_ID;
const HEADER_SLOT_TIMER_ID = Window.HEADER_SLOT_TIMER_ID;
const HELD_TITLE_TIMER_ID = Window.HELD_TITLE_TIMER_ID;
const HERO_ANIM_TIMER_ID = Window.HERO_ANIM_TIMER_ID;
const HERO_SNAP_TIMER_ID = Window.HERO_SNAP_TIMER_ID;
const RESIZE_OVERLAY_TIMER_ID = Window.RESIZE_OVERLAY_TIMER_ID;
const RESIZE_TRACE_FLUSH_TIMER_ID = Window.RESIZE_TRACE_FLUSH_TIMER_ID;
const RearrangeDrag = Window.RearrangeDrag;
const SIDEBAR_SYNC_TIMER_ID = Window.SIDEBAR_SYNC_TIMER_ID;
const SIZE_BURST_TIMER_ID = Window.SIZE_BURST_TIMER_ID;
const STACK_SLIDE_TIMER_ID = Window.STACK_SLIDE_TIMER_ID;
const TAB_DWELL_TIMER_ID = Window.TAB_DWELL_TIMER_ID;
const TAB_TIP_TIMER_ID = Window.TAB_TIP_TIMER_ID;
const layerArrivingPane = Window.layerArrivingPane;
const log = Window.log;

/// Hand a live pane to `dest`: the child HWND moves under that window and the
/// pane's own back-pointer moves with it, in one step so the two can never
/// disagree (see `PaneView.setParentWindow`).
///
/// The pane's overlays - the dim wash, the banner strip, the scrollbar, the
/// read-only badge - are owned POPUPS, and Windows makes the pane's TOP-LEVEL
/// window their owner, not the pane (T3202): `SetParent` does not move them,
/// so they are handed to the destination explicitly, or they would die with
/// the window the pane left.
pub fn adoptPane(view: *PaneView, dest: *Window) void {
    // A parked workspace's panes live under the park host (T3191).
    const dest_hwnd = dest.hwnd orelse dest.app.parkHost() orelse return;
    if (view.hwnd()) |h| {
        if (w32.SetParent(h, dest_hwnd) == null) {
            log.warn("pane re-parent failed pane={s}", .{view.paneId()});
        }
    }
    view.reownPopups();
    view.setParentWindow(dest);
    dest.layerArrivingPane(view);
    // The destination may be on a monitor with a different DPI, and a child
    // window is never sent `WM_DPICHANGED` - the same reason a window dragged
    // between monitors has it forwarded (T1579) rather than waiting to be told.
    // A parked destination's panes sit under the park host on the primary
    // monitor, so they take the workspace's scale rather than that DPI (T3203).
    if (view.surface()) |surf| surf.handleDpiChange(window_broadcast.adoptDpi(dest.hwnd == null, dest.scale));
    // A viewer re-reads through the same rule (T3218): `setParentWindow` above
    // already points it at `dest`, so a parked destination answers with the
    // workspace's scale and a windowed one with its monitor's DPI.
    if (view.viewer()) |v| v.readScale();
}

// ---- Single-window mode: the shared HWND hand-off (T3191) -----------------
//
// Mac `surrenderWindow` / `adoptWindow` (window-modes.md "The hand-off"). In
// `single` mode every workspace is a Window controller and only the top-level
// HWND is shared: the workspace on show owns it (GWLP_USERDATA, the chrome,
// the sidebar), every other one is PARKED with `hwnd == null` and its pane
// HWNDs under the app's hidden park host. No pane is rebuilt and no process
// touched; the panes only change parent. The decisions (who adopts, when) are
// `workspace_host.zig`'s; App.showWorkspace carries them out through these.

/// Every timer this controller arms on its top-level HWND. A surrendered
/// window's pending timers would otherwise fire into the adopter.
pub const window_timer_ids = [_]usize{
    HERO_SNAP_TIMER_ID,    HERO_ANIM_TIMER_ID,            TAB_TIP_TIMER_ID,
    TAB_DWELL_TIMER_ID,    FOCUS_GLOW_TIMER_ID,           BUSY_LIGHT_TIMER_ID,
    SIDEBAR_SYNC_TIMER_ID, FULLSCREEN_POLL_TIMER_ID,      STACK_SLIDE_TIMER_ID,
    DRAG_QUIET_TIMER_ID,   COMP_DRAG_TIMER_ID,            RESIZE_TRACE_FLUSH_TIMER_ID,
    SIZE_BURST_TIMER_ID,   HELD_TITLE_TIMER_ID,           RESIZE_OVERLAY_TIMER_ID,
    DESK_FADE_TIMER_ID,    chrome_comp.IdleTrim.timer_id, HEADER_SLOT_TIMER_ID,
    handoff_veil.timer_id,
};

/// The state that belongs to the top-level HWND, not to the workspace on it:
/// handed from the surrendering controller to the adopter with the window
/// (Mac hands the fullscreen handler over the same way).
pub const WindowBound = struct {
    is_fullscreen: bool,
    saved_placement: ?w32.WINDOWPLACEMENT,
    translucent: bool,
    noredir: bool,
    start_maximized: bool,
    /// The visibility poll's last answer for the window (T3192): covered,
    /// minimized or cloaked belongs to the window, so the adopter's panes
    /// start held exactly when the surrendering one's were.
    occluded: bool,
    /// The window-sized paint buffers (T3304, PA-W20): a function of the
    /// HWND's size and nothing the workspace owns, so they move to the
    /// adopter instead of being freed and built again at its first paint.
    buffers: HandedBuffers = .{},
    /// The left nav (T4606): one surface owned by the window, as on the Mac.
    /// It stays on show across the switch and the adopter takes it
    /// (`PaneSidebar.handOver`). Before T4606 it was destroyed and built
    /// again, so the column vanished and came back on every switch.
    sidebar: ?*PaneSidebar = null,
    /// The window's chrome composition host (T4607): its device, targets and
    /// backstop, reset of the leaving workspace's layers. Torn down and built
    /// again before, the window had no composition tree between the two.
    chrome_host: ?chrome_comp.Host = null,
};

/// What `WindowBound` carries of the window's paint buffers (T3304). Measured
/// on a ReleaseSafe build, freeing the desk overlay alone cost ~5.8 ms of a
/// switch, and every one of these was then re-allocated and faulted in by
/// the adopter's first paint. Their pixels are the surrendering workspace's,
/// so `takeBuffers` marks each one as holding nothing worth reading.
pub const HandedBuffers = struct {
    caption_mirror: chrome_comp.Mirror = .{},
    caption_buf: chrome_comp.Mirror = .{},
    strip_buf: chrome_comp.Mirror = .{},
    desk_overlay: chrome_comp.Overlay = .{},
    overlay_scratch: chrome_comp.Mirror = .{},
};

/// Is this workspace parked - a controller with no window (single-window
/// mode)? Only a managed workspace can be; a window between `onDestroy` and
/// its free is not one.
pub fn isParked(self: *const Window) bool {
    return self.hwnd == null and self.app.workspaces.isParked(@constCast(self));
}

/// Every pane of every tab of this window, in tab order.
pub fn eachPane(self: *Window, ctx: anytype, comptime f: fn (@TypeOf(ctx), *PaneView) void) void {
    for (0..self.tab_count) |t| {
        var it = self.tab_trees[t].iterator();
        while (it.next()) |entry| f(ctx, entry.view);
    }
}

pub fn reparentPane(parent: w32.HWND, view: *PaneView) void {
    const h = view.hwnd() orelse return;
    if (w32.SetParent(h, parent) == null)
        log.warn("workspace pane re-parent failed pane={s}", .{view.paneId()});
    // Its popups follow it to the new top-level (T3202): left owned by the
    // shared window, a parked workspace's banner died when that window closed
    // under it.
    view.reownPopups();
}

fn holdFadingPage(h: *chrome_comp.Host, view: *PaneView) void {
    if (view.viewer()) |vp| viewer_fade_park.hold(vp, h);
}

pub fn parkPaneHidden(_: void, view: *PaneView) void {
    // Under a switch's hold the picture stays up in the leaving layer (T4622),
    // so let go of it before the window hides: hiding re-places a visual the
    // pane still has, clipped to nothing, and the leaving panes went blank
    // (T4675). With no hold the window goes first, so its picture never
    // leaves it bare.
    const leaving = if (view.surface()) |sf| (if (sf.parent_window.chrome_host) |*h| h.hold else false) else false;
    if (leaving) leaveTree(view);
    view.setWindowHidden(true);
    view.setVisible(false);
    if (view.hwnd()) |h| _ = w32.ShowWindow(h, w32.SW_HIDE);
    // Its popups (dim wash, banner strip, badges, an open search bar) are
    // owned windows, which hiding the pane does not hide: left up, they
    // would float over the workspace that adopts the window (T3192).
    view.hideOverlays();
    // Its picture leaves the window's composition tree while the host that
    // made it is still up (T4425): a surrender tears that host down next,
    // and a visual still held keeps the host's whole device alive - about
    // 6 MB of GPU memory a workspace switch. Adopting re-syncs a fresh one.
    // Its card's shadow picture stays, for that sync to hang again rather
    // than render (T4658); the host outlives the switch since T4607.
    if (!leaving) leaveTree(view);
    if (view.viewer()) |vp| vp.parkCompPage();
}

fn leaveTree(view: *PaneView) void {
    const sf = view.surface() orelse return;
    tree_shadow_keep.park(sf);
    sf.dropTreeVisual();
}

fn markWarm(_: void, view: *PaneView) void {
    if (view.viewer()) |vp| vp.warm_park = true;
}

/// The workspace is on show again (adopted, or out in a window of its own):
/// its viewers' hides are ordinary hides from here, trimmed and suspended.
fn endWarmPark(_: void, view: *PaneView) void {
    const vp = view.viewer() orelse return;
    // A parked page has no top-level to forward WM_SETTINGCHANGE (T4633).
    vp.recheckHosting();
    if (!vp.warm_park) return;
    vp.warm_park = false;
    // A viewer of a background tab is hidden and still awake: it gets the
    // sleep its park skipped.
    if (!vp.visible) vp.applySleep(false);
}

fn releaseKeptShadow(_: void, view: *PaneView) void {
    if (view.surface()) |sf| sf.tree_shadow_kept.release();
}

fn sleepWarm(slept: *bool, view: *PaneView) void {
    const vp = view.viewer() orelse return;
    if (!vp.warm_park) return;
    vp.warm_park = false;
    if (vp.visible) return;
    vp.applySleep(false);
    slept.* = true;
}

/// A parked workspace that fell out of the retained set (T4636) gets the
/// trim and suspend its viewer pages skipped when it parked warm. Run on
/// every parked workspace after a switch; a retained or windowed one, or one
/// with nothing warm, is left alone.
pub fn evictIfCold(self: *Window) void {
    if (!self.isParked()) return;
    if (self.app.workspaces.retains(self, viewer_warm_park.keep())) return;
    // Its desk picture goes too (T4640): only a retained workspace keeps one.
    self.pane_desk.deinit();
    // And its cards' shadow pictures (T4658).
    self.eachPane({}, releaseKeptShadow);
    var slept = false;
    self.eachPane(&slept, sleepWarm);
    if (!slept) return;
    prof.count(.evictions);
    log.info("workspace left the retained set; its viewer pages sleep name={s}", .{self.ipc_name orelse "?"});
}

/// A parked workspace counts as hidden (T3192; Mac `updateSeen` on
/// surrender, window-modes.md "Parked counts as hidden"): every pane of every
/// tab stops presenting and gives back its render targets, and its popups go.
/// Run on surrender and on a workspace that stays parked from birth, whose
/// fresh surfaces would otherwise start out drawing. Layout passes made while
/// parked are held by `PaneView.setVisible`.
pub fn holdParkedPanes(self: *Window) void {
    if (!self.isParked()) return;
    self.eachPane({}, parkPaneHidden);
}

pub fn refreshPaneDpi(_: void, view: *PaneView) void {
    if (view.surface()) |surf| surf.handleDpiChange(null);
}

/// Hand the window-sized paint buffers out of this controller (T3304): its
/// own fields are left empty, so the `releaseWindowBound` that follows frees
/// nothing the adopter is about to use.
pub fn giveBuffers(self: *Window) HandedBuffers {
    const out: HandedBuffers = .{
        .caption_mirror = self.caption_mirror,
        .caption_buf = self.caption_buf,
        .strip_buf = self.strip_buf,
        .desk_overlay = self.desk_overlay,
        .overlay_scratch = self.overlay_scratch,
    };
    self.caption_mirror = .{};
    self.caption_buf = .{};
    self.strip_buf = .{};
    self.desk_overlay = .{};
    self.overlay_scratch = .{};
    return out;
}

/// Take the buffers the surrendering workspace handed over (T3304). They
/// hold ITS pixels: the caption mirror may not be skipped to until this
/// workspace's painters fill it, and the desk overlay follows a desk visual
/// on a chrome host this workspace does not have - so it starts over at the
/// next upload, which re-copies the whole desk and clears what lay over it.
/// The double buffers and the overlay scratch are painted whole before every
/// read, so they need nothing.
pub fn takeBuffers(self: *Window, b: HandedBuffers) void {
    self.caption_mirror.deinit();
    self.caption_buf.deinit();
    self.strip_buf.deinit();
    self.desk_overlay.deinit();
    self.overlay_scratch.deinit();
    self.overlay_check_scratch.deinit();
    self.caption_mirror = b.caption_mirror;
    self.caption_mirror.valid = false;
    self.caption_buf = b.caption_buf;
    self.strip_buf = b.strip_buf;
    self.desk_overlay = b.desk_overlay;
    self.desk_overlay.reset();
    self.overlay_scratch = b.overlay_scratch;
}

/// Window-sized paint buffers this controller has built (T3304): the seam's
/// `buffer_builds`, which stays flat across hand-offs at one window size.
pub fn paintBufferBuilds(self: *const Window) u32 {
    return self.caption_mirror.builds +| self.caption_buf.builds +|
        self.strip_buf.builds +| self.overlay_scratch.builds;
}

/// Give the shared window up (Mac `surrenderWindow`): this workspace parks.
/// Its panes go hidden under `park`, everything it built against the HWND
/// (chrome, sidebar, timers, fonts) is released, and `hwnd` becomes null.
/// Returns the HWND and the state that goes with it, for the adopter; null
/// when this controller has no window.
pub fn surrenderWindow(self: *Window, park: w32.HWND) ?struct { hwnd: w32.HWND, bound: WindowBound } {
    const hwnd = self.hwnd orelse return null;
    // A second switch must not inherit a cold restore's held commit. Its
    // pending timer belongs to this workspace, not the next HWND owner.
    // Nothing of it is committed: the hold below carries on over the same
    // frame until the next adopter's.
    if (self.restore_handoff.started_ms != null) {
        self.restore_handoff.started_ms = null;
        FrameClock.disarm(hwnd, DESK_FADE_TIMER_ID);
        if (self.chrome_host) |*h| {
            h.holdCommits();
            h.reveal_hold = false;
        }
        self.eachPane(false, endColdScrollbarWait);
        log.info("workspace handoff superseded name={s}", .{self.ipc_name orelse "?"});
    }
    // Land a glide while we still own its clock (T4692). It may release a
    // sidebar column hold, so do this before taking the hand-off hold.
    if (self.stack_slide != null) self.endStackSlide();
    // Nothing the teardown below commits reaches the screen (T4607): the
    // leaving frame stays up until the adopter's first one replaces it.
    if (self.chrome_host) |*h| {
        h.holdCommits();
        // Its pane pictures stay up over the adopter's and fade out (T4622):
        // detached before the panes park, so parking takes their references
        // and leaves the visuals hanging in the leaving layer.
        pane_layer_fade.detachLeaving(h, App.clientAreaAnimationsEnabled());
    }
    prof.lap(.s_hold);
    // Transient UI that lives on the window: it is the workspace's on show,
    // and answering it later there is not possible once the window moved.
    self.dismissDialogs();
    self.cancelTabRename();
    _ = self.cancelPaneDrag();
    self.resetPointerTransients();
    self.tabTipReset();
    for (window_timer_ids) |id| _ = w32.KillTimer(hwnd, id);
    // A fade still running is this workspace's shade going; parked, there is
    // nothing to fade, and its frame-clock subscription goes with it.
    FrameClock.disarm(hwnd, DESK_FADE_TIMER_ID);
    self.endDeskFade();
    prof.lap(.s_transients);

    var bound: WindowBound = .{
        .is_fullscreen = self.is_fullscreen,
        .saved_placement = self.saved_placement,
        .translucent = self.translucent,
        .noredir = self.noredir,
        .start_maximized = self.start_maximized,
        .occluded = self.occluded,
    };

    // The owned chrome children: the adopter makes its own, except the
    // sidebar, which stays on show and goes to the adopter (T4606).
    // Keep the sidebar attached until this controller loses the HWND below:
    // hiding/reparenting panes can re-enter sidebar sync while hwnd is live.
    if (self.grab_handle) |gh| {
        gh.destroy();
        self.grab_handle = null;
    }
    if (self.resize_overlay_hwnd) |ro| {
        _ = w32.DestroyWindow(ro);
        self.resize_overlay_hwnd = null;
    }
    prof.lap(.s_chrome_children);

    // A viewer page stays whole in the leaving layer too (T4624): held, its
    // park below hides and detaches nothing until the fade ends.
    if (self.chrome_host) |*h| self.eachPane(h, holdFadingPage);
    prof.lap(.s_hold_pages);
    // The leaving workspace is the most recently shown parked one after
    // this switch, so with any retained set at all it stays warm (T4636):
    // its viewer pages pause but keep their renderer and its tiles.
    if (viewer_warm_park.keep() > 0) self.eachPane({}, markWarm);
    // The panes leave the window, hidden (the background-tab path: they give
    // back their render targets and draw nothing while parked).
    self.eachPane({}, parkPaneHidden);
    self.eachPane({}, handoff_veil.parkPane);
    prof.lap(.s_park_hidden);
    self.eachPane(park, reparentPane);
    prof.lap(.s_reparent);

    // The window presenter is the workspace's, not the window's (T3195): its
    // panes' contexts are in its share group and their links name it, and
    // nothing re-links a pane to another presenter. Destroyed here, as it
    // was, the panes came back on show handing their frames to nobody. It
    // parks with them, its region empty behind their hidden windows.
    const keep = self.presenter;
    self.presenter = null;
    bound.buffers = self.giveBuffers();
    bound.chrome_host = window_lifecycle.releaseWindowBoundKeepHost(self);
    if (bound.chrome_host) |*h| chrome_host_handoff.resetForAdopter(h);
    prof.lap(.s_release_bound);
    self.presenter = keep;
    if (keep) |p| p.reparent(park);
    prof.lap(.s_presenter);
    _ = w32.SetWindowLongPtrW(hwnd, w32.GWLP_USERDATA, 0);
    // Transfer only after the last pane/host callback, next to disassociation:
    // no sync can recreate a sidebar on this workspace between these steps.
    bound.sidebar = self.sidebar;
    self.sidebar = null;
    self.hwnd = null;
    self.is_fullscreen = false;
    self.saved_placement = null;
    // Parked is hidden whatever the window was (`PaneView.setVisible` holds
    // it); the adopter takes the window's own answer from `bound`.
    self.occluded = false;
    log.info("workspace surrendered the window name={s}", .{self.ipc_name orelse "?"});
    return .{ .hwnd = hwnd, .bound = bound };
}

/// Take the shared window (Mac `adoptWindow`): this parked workspace goes on
/// show in `hwnd`, with the HWND-bound state `bound` carried over. Its panes
/// come into the window, its chrome is rebuilt against it, its title lands at
/// once, and focus goes back to its focused pane when the window is active.
pub fn adoptWindow(self: *Window, hwnd: w32.HWND, bound: WindowBound, leaving_shade: ?desk_palette.Variant) void {
    std.debug.assert(self.hwnd == null);
    // The shade fades from the workspace that left (T3183, Mac
    // `windowDidUnpark(from: leavingShade)`): set before anything below paints
    // the desk, so the first frame in the window is the OLD gradient whole and
    // never a flash of the new one.
    self.beginDeskFade(leaving_shade);
    self.hwnd = hwnd;
    self.is_fullscreen = bound.is_fullscreen;
    self.saved_placement = bound.saved_placement;
    self.translucent = bound.translucent;
    self.noredir = bound.noredir;
    self.start_maximized = bound.start_maximized;
    self.occluded = bound.occluded;
    self.takeBuffers(bound.buffers);
    _ = w32.SetWindowLongPtrW(hwnd, w32.GWLP_USERDATA, @bitCast(@intFromPtr(self)));
    // The left nav comes with the window, still on show (T4606): from here
    // every layout below places the column it already has.
    if (bound.sidebar) |sb| {
        std.debug.assert(self.sidebar == null);
        self.sidebar = sb;
        sb.handOver(self);
    }
    prof.lap(.a_fields);

    // The window's host comes with it (T4607), still holding the leaving
    // frame: every commit until the end of this adoption is held, so the
    // screen goes from that frame to this workspace's first in one commit.
    // A window that came without one (the knob, a failed build) builds it.
    std.debug.assert(self.chrome_host == null);
    self.chrome_host = bound.chrome_host;
    if (self.chrome_host == null and chrome_comp.enabled()) {
        const backstop: u32 = (@as(u32, self.app.config.background.r) << 16) |
            (@as(u32, self.app.config.background.g) << 8) | self.app.config.background.b;
        self.chrome_host = chrome_comp.create(hwnd, 0, if (self.noredir) backstop else null);
    }
    if (self.chrome_host) |*h| h.holdCommits();
    if (self.restore_handoff.cold) if (self.chrome_host) |*h| {
        h.reveal_hold = true;
        self.restore_handoff.started_ms = std.time.milliTimestamp();
        self.restore_handoff.desk_full0 = h.desk_full;
        self.restore_handoff.terminals = true;
        self.eachPane({}, beginColdScrollbarWait);
    };
    // Whole desk uploads over the adoption (T4640): the host's desk surface
    // went with the leaving scene, so at least one must land before the
    // release, memo hit or not.
    const desk_full0: u32 = if (self.chrome_host) |*h| h.desk_full else 0;
    const dpi = w32.GetDpiForWindow(hwnd);
    if (dpi != 0) self.scale = @as(f32, @floatFromInt(dpi)) / 96.0;
    prof.lap(.a_host);
    self.createTabFont();
    prof.lap(.a_tab_font);
    // The window's opacity is this workspace's own toggle (Mac's
    // `isBackgroundOpaque` is per controller).
    self.syncTranslucency();
    prof.lap(.a_translucency);

    // Shown by the layout below, but hollow until the commit (T4675).
    handoff_veil.veil(self);
    self.eachPane(hwnd, reparentPane);
    prof.lap(.a_reparent);
    // Its presenter comes in with its panes (T3195); the layout pass below
    // re-places it over them.
    if (self.presenter) |p| p.reparent(hwnd);
    prof.lap(.a_presenter);
    // A parked pane kept the DPI of the window it was last in.
    self.eachPane({}, refreshPaneDpi);
    prof.lap(.a_dpi);

    // The strip depends on this workspace's tabs. The frame does not: the
    // non-client answer (`handleNcCalcSize`) reads only the HWND's own style,
    // which the switch does not change, so no SWP_FRAMECHANGED here (T4606).
    // It re-ran the frame calculation and repainted the frame on every switch.
    self.updateTabBarVisibility();
    // The caret goes to this workspace's focused pane in the SAME turn,
    // before its first layout in the window, and never into a strip of a
    // collapsed row (T3194, Mac `adoptWindow` /
    // `switchingBackDoesNotReplayTheStack`). Laid out with the caret still on
    // a strip, the tab featured that strip's run and brought it out, and the
    // next activation put the first run back: every blade replayed out and
    // in. `showTabIndex` below lays out against this pane and focuses it.
    if (self.active_tab < self.tab_count) {
        const was = self.tab_active_pane[self.active_tab];
        const caret = self.caretPaneOnShow(self.active_tab);
        self.tab_active_pane[self.active_tab] = caret;
        log.info("workspace adopt caret pane={s} moved_off_strip={}", .{ caret.paneId(), caret != was });
    }
    prof.lap(.a_tab_bar);
    // Shown again (T3192): settle whether anybody can see the window, so the
    // tab's layout below shows the panes, or holds them behind a window that
    // is covered or minimized, without waiting for the poll. It settles the
    // flag only (T4652): `showTabIndex` is the one pass that places and shows
    // each pane, so no viewer is shown at its parked placement first.
    const active = w32.windowIsActive(hwnd);
    self.refreshOcclusionBeforeShow(active);
    prof.lap(.a_occlusion);
    // Its sidebar catches up (Mac `adoptWindow`, T3205): while parked it
    // missed what the shared sidebar did - expanded, hidden, resized - and no
    // WM_ACTIVATE comes to say so, the window never having stopped being
    // active. Taken before the first layout, so the grid is laid out beside
    // the column it will have; no glide, none of it was on show.
    const want = PaneSidebar.remembered;
    self.pane_sidebar_expanded = want.expanded;
    self.pane_sidebar_hidden = want.hidden;
    self.pane_sidebar_width_dip = want.width_dip;
    log.info("workspace adopt sidebar expanded={} hidden={} width={d:.0}", .{ want.expanded, want.hidden, want.width_dip });
    // Its folded panes take their final places before anything shows (T4626).
    @import("window_stack_sweep.zig").settleBeforeShow(self);
    // Its own parts timed too (T4640): the biggest step of the hand-off.
    const desk_was = .{
        .memo_hits = self.pane_desk.memo_hits,
        .memo_misses = self.pane_desk.memo_misses,
        .memo_partial = self.pane_desk.memo_partial,
        .compose_ns = self.pane_desk.compose_ns,
    };
    const host_was: [2]u32 = if (self.chrome_host) |*h| .{ h.desk_full, h.desk_partial } else .{ 0, 0 };
    // Ready terminal visuals must exist before the first desk paint, so their
    // kept shadows and desk memo can be reused; the later resync places all panes.
    if (self.active_tab < self.tab_count) {
        var it = self.tab_trees[self.active_tab].iterator();
        while (it.next()) |entry| {
            const sf = entry.view.surface() orelse continue;
            if (sf.comp_tree_slot.published()) sf.syncTreeVisual();
        }
    }
    prof.showBegin();
    self.showTabIndex(self.active_tab, active);
    // Its pages came back warm through the shows and hides above (T4636).
    self.eachPane({}, endWarmPark);
    prof.showLap(.st_warm);
    prof.showEnd();
    // What the pass's desk paint did (T4640): a memo hit or a compose, and
    // what went up to the host.
    const host_now: [2]u32 = if (self.chrome_host) |*h| .{ h.desk_full, h.desk_partial } else .{ 0, 0 };
    log.info("workspace adopt desk hits={d} misses={d} partial={d} compose_us={d} why={s} uploads_full={d} uploads_rect={d}", .{
        self.pane_desk.memo_hits -% desk_was.memo_hits,
        self.pane_desk.memo_misses -% desk_was.memo_misses,
        self.pane_desk.memo_partial -% desk_was.memo_partial,
        (self.pane_desk.compose_ns -% desk_was.compose_ns) / std.time.ns_per_us,
        @tagName(PaneDesk.full_why),
        host_now[0] -% host_was[0],
        host_now[1] -% host_was[1],
    });
    prof.lap(.a_show_tab);
    // Every pane picture goes into the host built above (T4368). Each one
    // still hangs in the surrendered host's tree, which is gone; only a pane
    // the layout happened to move re-synced, and the rest drew into nothing
    // (win-v1.58.9's blank pane). The same sweep a device-loss rebuild runs.
    self.resyncPaneTree();
    prof.lap(.a_resync);
    // Read before anything below lays the window out again (T4363).
    self.adopt_frame = .{
        .resized = self.frame_wait_resizes,
        .waits = self.frame_wait_count,
        .timeouts = self.frame_wait_timeouts,
    };
    self.refreshRemotePill();
    self.syncPaneSidebar();
    if (self.sidebar) |sb| sb.catchUp();
    self.invalidateChrome();
    prof.lap(.a_sidebar);
    // Painted now, under the hold (T4607): the desk, the caption band and the
    // panes' pictures go up together in the commit the release makes, over
    // the leaving frame - never a frame of the tree half-built. Our own
    // windows only (T4658): another thread's - WebView2's - draws itself,
    // and a synchronous paint of it waited on the browser.
    const painted = adopt_redraw.redraw(hwnd);
    prof.lap(.a_redraw);
    log.info("workspace hand-off redraw top_us={d} children_us={d} own={d} foreign={d} hidden={d} slowest_us={d} slowest={s}", .{
        painted.top_us, painted.children_us, painted.own,            painted.foreign,
        painted.hidden, painted.slowest_us,  painted.slowestClass(),
    });
    var paint_buf: [384]u8 = undefined;
    log.info("workspace hand-off paint {s}", .{prof.paint.format(&paint_buf)});
    log.info("workspace hand-off flat {s}", .{prof.flat.format(&paint_buf)});
    log.info("workspace hand-off desk {s}", .{prof.desk.format(&paint_buf)});
    // A cold front's first commit waits on the frame clock (T4664), and so
    // does a switch that beat a viewer's web view (T4665): never this thread.
    beginViewerWait(self, desk_full0);
    if (restoreHandoffTick(self)) return;
    finishAdoption(self, hwnd, desk_full0);
}

/// Viewer pages on show that this window's host still waits for (T4665).
fn viewersPending(self: *Window) usize {
    const h = if (self.chrome_host) |*host| host else return 0;
    if (self.active_tab >= self.tab_count) return 0;
    var n: usize = 0;
    var it = self.tab_trees[self.active_tab].iterator();
    while (it.next()) |entry| {
        const vp = entry.view.viewer() orelse continue;
        if (viewer_reveal_wait.pending(vp, h)) n += 1;
    }
    return n;
}

/// The switch beat a viewer's web view: keep holding the leaving frame until
/// its page can go up with the workspace, or the gate's limit. A cold restore
/// holds already and counts its viewers in the same wait.
fn beginViewerWait(self: *Window, desk_full0: u32) void {
    if (self.restore_handoff.started_ms != null) return;
    const h = if (self.chrome_host) |*host| host else return;
    const n = viewersPending(self);
    if (n == 0) return;
    h.reveal_hold = true;
    self.restore_handoff.started_ms = std.time.milliTimestamp();
    self.restore_handoff.desk_full0 = desk_full0;
    self.restore_handoff.terminals = false;
    log.info("workspace handoff waiting for viewers name={s} viewers={d}", .{ self.ipc_name orelse "?", n });
}

fn finishAdoption(self: *Window, hwnd: w32.HWND, desk_full0: u32) void {
    if (self.chrome_host) |*h| {
        h.releaseHold() catch |err| log.warn("workspace adopt: the held commit failed err={}", .{err});
        // The leaving workspace's panes, still whole over this one's, fade out
        // (T4622): the switch is a cross-fade, never a cut.
        pane_layer_fade.fadeOut(h);
    }
    handoff_veil.armLift(self);
    prof.lap(.a_release);
    if (self.desk_fade_from != null) _ = FrameClock.arm(hwnd, DESK_FADE_TIMER_ID, FOCUS_GLOW_TICK_MS);
    log.info("workspace adopted the window name={s} shade_fade={} desk_uploads_full={d}", .{
        self.ipc_name orelse "?",
        self.desk_fade_from != null,
        if (self.chrome_host) |*h| h.desk_full -% desk_full0 else 0,
    });
}

/// One step of a held reveal (T4664, T4665), from the adoption and then from
/// the desk fade's frame timer. The hand-off itself is done; this commits its
/// scene once every terminal on show (a cold Restore All's) has its first
/// picture and its scrollbar in the window's tree, and every viewer on show
/// its page, or gives up at the gate's limit.
/// False when no reveal is held, so the timer's own fade may step.
pub fn restoreHandoffTick(self: *Window) bool {
    const started = self.restore_handoff.started_ms orelse return false;
    const hwnd = self.hwnd orelse {
        self.restore_handoff.started_ms = null;
        return true;
    };
    var visible: usize = 0;
    var ready: usize = 0;
    var refused = self.closing;
    if (self.restore_handoff.terminals and self.active_tab < self.tab_count) {
        var it = self.tab_trees[self.active_tab].iterator();
        while (it.next()) |entry| {
            const sf = entry.view.surface() orelse continue;
            const pane_hwnd = entry.view.hwnd() orelse continue;
            // Its own style, not IsWindowVisible: a hidden parent is not a
            // pane that left the layout.
            if (w32.GetWindowLongW(pane_hwnd, w32.GWL_STYLE) & w32.WS_VISIBLE_STYLE == 0) continue;
            visible += 1;
            // Published is not presented: the visual joins the tree here,
            // under the hold, and the pane counts once it has a frame too.
            if (!coldPaneReady(self, sf) and sf.comp_tree_slot.published()) pane_overlay_sync.treeChanged(sf);
            refused = refused or sf.comp_tree_slot.refused.load(.acquire);
            if (coldPaneReady(self, sf)) ready += 1;
        }
    }
    const now = std.time.milliTimestamp();
    const viewers = viewersPending(self);
    const decision = restore_handoff_gate.decideAll(started, now, visible, ready, viewers, refused);
    if (decision == .pending) {
        if (FrameClock.arm(hwnd, DESK_FADE_TIMER_ID, FOCUS_GLOW_TICK_MS)) return true;
        log.warn("workspace handoff timer arm failed name={s}", .{self.ipc_name orelse "?"});
    }
    const name = self.ipc_name orelse "?";
    switch (decision) {
        .ready => log.info("workspace handoff ready name={s} picture={} scrollbar={} panes={d} waited_ms={d}", .{ name, visible != 0, visible != 0, visible, now -| started }),
        .timed_out => log.warn("workspace handoff timed out name={s} ready={d}/{d} viewers={d}", .{ name, ready, visible, viewers }),
        .refused => log.warn("workspace handoff renderer refused name={s}", .{name}),
        .pending => {},
    }
    self.restore_handoff.started_ms = null;
    FrameClock.disarm(hwnd, DESK_FADE_TIMER_ID);
    self.eachPane(true, endColdScrollbarWait);
    // The washes follow the visuals that joined (`WM_APP_COMP_OVERLAY`'s arm).
    self.updateDimOverlays();
    if (self.chrome_host) |*h| {
        // Another pass may have ended its own hold meanwhile: what it left
        // pending goes up in this release.
        h.reveal_hold = false;
        h.holdCommits();
    }
    // The shade fade starts with the reveal, not with the adoption before it.
    self.desk_fade_t0_ms = std.time.milliTimestamp();
    finishAdoption(self, hwnd, self.restore_handoff.desk_full0);
    return true;
}

/// Whether `sf`'s first picture and its scrollbar both hang in this window's
/// composition tree now.
fn coldPaneReady(self: *Window, sf: *Surface) bool {
    const h = if (self.chrome_host) |*host| host else return false;
    if (!sf.has_presented_frame.load(.acquire) or !sf.comp_tree_slot.published()) return false;
    if (sf.tree_visual == null or sf.tree_epoch != h.epoch) return false;
    if (sf.tree_gen != sf.comp_tree_slot.currentGeneration()) return false;
    const sb = sf.scrollbar orelse return true;
    return sb.on_visual and sb.layer.attached;
}

fn beginColdScrollbarWait(_: void, view: *PaneView) void {
    if (view.surface()) |sf| if (sf.scrollbar) |sb| sb.beginColdTreeWait();
}

fn endColdScrollbarWait(revealed: bool, view: *PaneView) void {
    if (view.surface()) |sf| if (sf.scrollbar) |sb| sb.endColdTreeWait(revealed);
}

/// Load a window of this parked workspace's own (T3191; Mac
/// `windowDidClose` -> the next workspace loads a window): the shared window
/// closed under it. Its panes come out of the park host into a new top-level.
pub fn promoteToOwnWindow(self: *Window) !void {
    if (self.hwnd != null) return;
    try self.createTopLevel(self.app, .{ .force_opaque = self.toggled_opaque });
    const hwnd = self.hwnd orelse return error.Win32Error;
    self.eachPane(hwnd, reparentPane);
    // Its presenter, parked with the panes, comes out with them (T3195).
    if (self.presenter) |p| p.reparent(hwnd);
    self.eachPane(self, layerArrivingPane);
    self.eachPane({}, refreshPaneDpi);
    self.updateTabBarVisibility();
    _ = w32.ShowWindow(hwnd, if (self.start_maximized) w32.SW_MAXIMIZE else w32.SW_SHOW);
    self.showTabIndex(self.active_tab, true);
    // Promotion skips adoptWindow. Hang the parked viewers in this new
    // host too, including those prepared before their first show (T4633).
    self.resyncPaneTree();
    self.eachPane({}, endWarmPark);
    self.syncPaneSidebar();
    self.updateWindowTitle();
    log.info("workspace loaded a window of its own name={s}", .{self.ipc_name orelse "?"});
}

/// Repair the window a pane has just LEFT (T1538).
///
/// Three outcomes, the ones `pane_relocate.sourceAftermath` names: the tab
/// re-lays out, the emptied tab's slot goes, or - when that was the window's
/// last pane in its last tab - the window closes. The slot is dropped through
/// `removeTabSlot` and never `closeTabByIndex`: the close path marks every
/// session in the tree it removes as ENDING, and the pane that emptied this
/// tab is still running next door.
pub fn collapseAfterRelocation(self: *Window, source_tab: usize, fallback: *PaneView) void {
    if (source_tab >= self.tab_count) return;
    if (self.tab_trees[source_tab].isEmpty()) {
        // `removeTabSlot` posts WM_CLOSE when this was the last tab, and the
        // window then closes holding no trees - so nothing there can end a
        // session either.
        self.removeTabSlot(source_tab);
        return;
    }
    self.settleLeftTab(source_tab, fallback);
    // A pane may have arrived in a BACKGROUND tab - a cross-window swap sends
    // one into whatever tab this window is showing, which need not be the tab
    // the drag started in after a dwell switch.
    if (source_tab != self.active_tab) self.setTabSurfacesVisible(source_tab, false);
    self.layoutSplits();
    self.app.markLayoutDirty();
    if (self.hwnd) |h| _ = w32.InvalidateRect(h, null, 0);
}

/// Has this window been toggled OPAQUE against a translucent config?
///
/// The one answer the `new_window` action and the rearrange drop both
/// inherit from, read off the toggle itself (T1789) rather than the window's
/// current mode, which a refused `setTranslucent` could leave out of step.
pub fn isForcedOpaque(self: *const Window) bool {
    if (self.app.config.@"background-opacity" >= 1.0) return false;
    return self.toggled_opaque;
}

/// `GHOZTTY_DEBUG_GHOST` (T2488), honoured by debug builds only: a release
/// build ignores it, so no environment can make the user's terminal invisible.
/// ReleaseSafe counts as debug here (T2516), as it does for the endpoints
/// (`build_config.is_debug`): release.yml refuses to publish one, and it is how
/// a film measures paint timing at release speed without a window the person at
/// the desk can see.
pub fn ghostRequested() bool {
    if (comptime !ghostBuild()) return false;
    return std.process.hasNonEmptyEnvVarConstant("GHOZTTY_DEBUG_GHOST");
}

pub fn ghostBuild() bool {
    return builtin.mode == .Debug or builtin.mode == .ReleaseSafe;
}

pub fn ghostOpaqueRequested() bool {
    if (comptime !ghostBuild()) return false;
    const v = std.process.getEnvVarOwned(std.heap.page_allocator, "GHOZTTY_DEBUG_GHOST") catch return false;
    defer std.heap.page_allocator.free(v);
    return std.mem.eql(u8, v, "bottom");
}

/// Bring the window a pane was just dropped into to the front.
///
/// The drop is an explicit act of pointing at that window, so leaving it
/// behind its neighbours would hide the result of the gesture. Focus INSIDE it
/// is `finishRearrangeDrop`'s deferred `SetFocus`, which only reaches the
/// keyboard once the window is foreground - which is this call.
pub fn raiseForDrop(self: *Window) void {
    const h = self.hwnd orelse return;
    _ = w32.SetForegroundWindow(h);
}

/// A tab's first leaf in tree order, or null for an empty tree.
/// The tail of a stash drop that moved the pane between tabs or windows
/// (T1844): re-lay out, persist, refresh the sidebar, and keep the keyboard
/// on the pane the tab still shows - the dragged one is stashed.
pub fn finishStashDrop(self: *Window) void {
    self.layoutSplits();
    self.app.markLayoutDirty();
    self.syncPaneSidebar();
    if (self.hwnd) |h| _ = w32.InvalidateRect(h, null, 0);
    if (self.tab_count == 0) return;
    if (self.tab_active_pane[self.active_tab].hwnd()) |h| App.deferSetFocus(h); // T48
}

/// Repair the tab a pane just LEFT for the stash (T1844): if what left was
/// its last pane on screen, the top of the stash comes back (invariant 1),
/// and the tab's active pane becomes one that is actually on screen.
pub fn settleLeftTab(self: *Window, tab: usize, fallback: *PaneView) void {
    _ = pane_stash.normalize(&self.tab_trees[tab]);
    var it = self.tab_trees[tab].leafIterator();
    while (it.next()) |entry| {
        if (pane_stash.isHidden(entry.view)) continue;
        self.tab_active_pane[tab] = entry.view;
        return;
    }
    self.tab_active_pane[tab] = self.firstLeaf(tab) orelse fallback;
}

pub fn firstLeaf(self: *Window, tab: usize) ?*PaneView {
    if (tab >= self.tab_count) return null;
    var it = self.tab_trees[tab].leafIterator();
    const entry = it.next() orelse return null;
    return entry.view;
}

/// The shared tail of every rearrange commit: re-lay the window out, persist
/// it, and put the keyboard back on the pane the user was carrying.
pub fn finishRearrangeDrop(self: *Window, view: *PaneView) void {
    self.finishRearrangeDropFocusing(view, view);
}

/// `finishRearrangeDrop`, with the caret going to `focus` rather than to the
/// pane that moved - a pane swapped into a strip's place stays folded, and
/// focusing it would bring it back out (T2142).
pub fn finishRearrangeDropFocusing(self: *Window, view: *PaneView, focus: *PaneView) void {
    // Placed anywhere but the stash, a stashed pane is restored in the same
    // commit that placed it (T1844, Mac's `PaneMoveCoordinator.apply` rule),
    // so a restore-by-drag is one step.
    pane_stash.unmark(view);
    self.layoutSplits();
    self.app.markLayoutDirty(); // T110: a rearranged layout must survive restore
    if (self.hwnd) |h| _ = w32.InvalidateRect(h, null, 0);
    if (focus.hwnd()) |h| App.deferSetFocus(h); // T48: defer out of WndProc
}

/// A client point of this window, on screen.
pub fn screenPoint(self: *Window, x: i32, y: i32) pane_drag_ghost.Point {
    var p = w32.POINT{ .x = x, .y = y };
    if (self.hwnd) |h| _ = w32.ClientToScreen(h, &p);
    self.drag_pointer = .{ .x = p.x, .y = p.y };
    return self.drag_pointer.?;
}

/// Put the ghost card up for the pane `d` carries, under client point (x, y)
/// (T2703). The card is drawn from the picture the pane already has, if any,
/// and a fresh one is asked for at the card's own size; when it lands
/// (`heroOnSnapReady`) the card is drawn once more with it.
pub fn showDragGhost(self: *Window, d: *RearrangeDrag, x: i32, y: i32) void {
    const owner = self.hwnd orelse return;
    if (self.drag_ghost == null) {
        self.drag_ghost = PaneDragGhost.create(self.app.core_app.alloc, owner, self.app.hinstance) catch |err| {
            log.warn("pane drag ghost create failed err={}", .{err});
            return;
        };
    }
    const card = self.dragGhostCard(d.view, false) orelse return;
    self.drag_ghost.?.show(card, self.screenPoint(x, y));
    // Ask for the picture at the size the card draws it, 1:1.
    const size = pane_drag_ghost.cardSize(card.pane_w, card.pane_h, card.scale);
    const lay = pane_drag_ghost.layout(size, card.scale);
    const want = pane_drag_ghost.contentRequest(card.pane_w, card.pane_h, .{ .w = lay.body.width(), .h = lay.body.height() });
    if (want.w > 0 and want.h > 0 and d.view.glideSnapRequest(@intCast(want.w), @intCast(want.h))) d.ghost_waiting = true;
}

/// The card for `view` as it is now. `with_content` false draws the card
/// without the pane's picture: at the drag's first move the cached one may
/// be any age (another tab's hero thumbnail, a fold's frame), and a stale
/// picture is a worse answer than none for the moment it takes the fresh one
/// to arrive.
pub fn dragGhostCard(self: *Window, view: *PaneView, with_content: bool) ?PaneDragGhost.Card {
    const h = view.hwnd() orelse return null;
    var r: w32.RECT = undefined;
    if (w32.GetClientRect(h, &r) == 0) return null;
    const bg: pane_drag_ghost.Rgb = if (view.surface()) |s| s.effectiveBackground() else self.chromePalette().bar;
    var card: PaneDragGhost.Card = .{
        .pane_w = r.right - r.left,
        .pane_h = r.bottom - r.top,
        .scale = self.scale,
        .background = bg,
        .title = if (view.title()) |t| t else if (view.surface() != null) "Terminal" else "Viewer",
    };
    if (with_content) if (view.glideFrame()) |f| {
        card.content = .{ .pixels = f.pixels, .w = f.w, .h = f.h };
    };
    return card;
}

pub fn showDropPreview(self: *Window, hl: drop_highlight.Highlight, over_other_window: bool) void {
    const owner = self.hwnd orelse return;
    if (self.drop_preview == null) {
        self.drop_preview = DropHighlight.create(
            self.app.core_app.alloc,
            owner,
            self.app.hinstance,
        ) catch |err| {
            log.warn("drop preview create failed err={}", .{err});
            return;
        };
    }
    self.drop_preview.?.show(hl, self.chromePalette(), self.scale, over_other_window);
}

pub fn hideDropPreview(self: *Window) void {
    if (self.drop_preview) |p| p.hide();
}

/// Can a pane be moved out into a window of its own?
///
/// **Yes, since T1538.** The header's pop-out button was drawn, measured and
/// hit-tested from T1530 and shipped DISABLED behind this constant, because
/// the thing it asks for — taking a live pane out of one top-level window and
/// into another with its process, scrollback and agent session intact — is
/// cross-window relocation, which this apprt did not have. It has it now
/// (`commitCrossWindowDrop` / `commitPopOutDrop`), under the rule that makes
/// it survivable: the removal happens WITHOUT the session-close intent, so a
/// rearrange never ends a session.
///
/// The constant stays as the one place the capability is stated, so a build
/// that ever has to take it away again turns off the button, the drop and the
/// preview together rather than three-quarters of them.
pub const pane_pop_out_supported = true;

/// Whether THIS window's pane could pop out. Mac's rule
/// (`PaneHeaderView.canPopOut`), stated once in `pane_relocate`: a window's
/// last pane cannot — the window would close and another open to hold the very
/// same pane.
pub fn canPopOutPane(self: *Window) bool {
    if (!pane_pop_out_supported) return false;
    if (self.tab_count == 0) return false;
    return pane_relocate.popOutAllowed(self.leafCount(self.active_tab), self.tab_count);
}

/// The pop-out button on `view`'s header: move that pane into a window of its
/// own, beside the window it came from (T1538).
///
/// The button is a gesture with no pointer travel, so there is no drop point
/// to place the new window against. It goes one header-step down and to the
/// right of this window, the way a duplicated window does everywhere else —
/// far enough that the two do not look like one window, near enough to read as
/// having come out of it.
pub fn popOutPane(self: *Window, view: *PaneView) void {
    if (!self.canPopOutPane()) return;
    const source_tab = self.findTabIndex(view) orelse return;
    const at = self.findHandle(source_tab, view) orelse return;
    const h = self.hwnd orelse return;
    var wr: w32.RECT = undefined;
    if (w32.GetWindowRect(h, &wr) == 0) return;
    const step = rearrange_header.Metrics.forScale(self.scale).height;
    const point: pane_drop.Point = .{ .x = wr.left + step, .y = wr.top + step };
    const frame = self.newWindowFrameAt(point) orelse return;
    self.commitPopOutDrop(view, source_tab, at, frame);
}

pub fn rearrangeMetrics(self: *const Window) rearrange_header.Metrics {
    return rearrange_header.Metrics.forStyle(self.headerStyle() orelse .rearrange, self.scale);
}

/// Whether every pane wears the pane header (T4273): Mac's
/// `macos-pane-header`, read under the same key as the other `macos-pane-*`
/// settings (T1831), default on. The quick terminal has one pane and no
/// rearranging, so it keeps its bare look.
pub fn paneHeaderOn(self: *const Window) bool {
    if (self.is_quick_terminal) return false;
    return self.app.config.@"macos-pane-header";
}

/// Which header the panes wear now, or null for none (T4273): the pane
/// header while the setting is on - rearrange mode then needs none of its
/// own - else rearrange mode's while that mode is on. The one question every
/// header site asks, so layout, paint and hit test cannot disagree.
pub fn headerStyle(self: *const Window) ?rearrange_header.Style {
    return rearrange_header.styleFor(self.paneHeaderOn(), self.rearrange_mode);
}

/// `view`'s header in `slot` with the controls it carries (T4274): the pane
/// header grows its (i) on a pane with a banner. The one answer paint and hit
/// test share, so an (i) that is drawn is also the one that is clicked.
pub fn paneHeaderLayout(self: *const Window, view: *PaneView, slot: w32.RECT) ?rearrange_header.Layout {
    const base = self.rearrangeHeaderFor(slot) orelse return null;
    if (self.headerStyle() != .pane) return base;
    // Every pane header carries its maximize (T4540) left of the close, and
    // its ... (T4280) left of that.
    const m = self.rearrangeMetrics();
    const l = rearrange_header.withMore(rearrange_header.withMax(base, m), m);
    const s = view.surface() orelse return l;
    if (s.banner_text == null) return l;
    return rearrange_header.withInfo(l, m);
}

pub fn toHeaderRect(r: w32.RECT) rearrange_header.Rect {
    return .{ .left = r.left, .top = r.top, .right = r.right, .bottom = r.bottom };
}

/// The header band for a pane occupying `slot`, or null when there is none.
///
/// The ONE answer the layout pass, the paint pass and the hit test all take,
/// which is what stops a reserved-but-unpainted band (dead window background
/// that still eats clicks) from being representable — see the module header.
pub fn rearrangeHeaderFor(self: *const Window, slot: w32.RECT) ?rearrange_header.Layout {
    if (self.headerStyle() == null) return null;
    if (self.tab_count > 0 and self.tab_hero_active[self.active_tab]) {
        // Hero mode (T4542, Mac `HeroPaneHeader`): the hero pane wears its
        // pane header - rearrange mode's has no grid to rearrange there - over
        // the box its panes are placed in. Every hero caller passes the hero
        // slot (`heroPaneSlot`).
        if (self.headerStyle() != .pane) return null;
        return rearrange_header.layout(toHeaderRect(self.heroLeafBox(slot)), self.rearrangeMetrics());
    }
    // Inside the card's rim in the elevated style (T1831), the same rect the
    // pane's child is placed in - so the header and the terminal under it
    // share their left and right edges.
    return rearrange_header.layout(toHeaderRect(self.cardInner(slot)), self.rearrangeMetrics());
}

/// How far down a pane starts because of its rearrange header. Zero when the
/// mode is off or the pane is too small to carry one.
pub fn rearrangeHeaderInset(self: *const Window, slot: w32.RECT) i32 {
    const l = self.rearrangeHeaderFor(slot) orelse return 0;
    return l.band.height();
}

test "T3473: handoff kills every workspace timer once, and header rects map edge for edge" {
    // `surrenderWindow` kills `window_timer_ids` on the HWND it hands away:
    // an id listed twice is harmless, but an id that collides with another
    // timer would kill the wrong one, so the list stays a set.
    for (window_timer_ids, 0..) |a, i| {
        for (window_timer_ids[i + 1 ..]) |b| try std.testing.expect(a != b);
    }
    // The header band the layout, paint and hit-test passes all share is
    // computed from this conversion, so each edge must land on its own edge.
    const r = toHeaderRect(.{ .left = 3, .top = 5, .right = 70, .bottom = 90 });
    try std.testing.expectEqual(@as(i32, 3), r.left);
    try std.testing.expectEqual(@as(i32, 5), r.top);
    try std.testing.expectEqual(@as(i32, 70), r.right);
    try std.testing.expectEqual(@as(i32, 90), r.bottom);
}
