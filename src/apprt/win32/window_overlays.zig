const Window = @import("Window.zig");

const std = @import("std");
const builtin = @import("builtin");
const input = @import("../../input.zig");
const App = @import("App.zig");
const paint_probe = @import("paint_probe.zig");
const PaneView = @import("PaneView.zig");
const pane_stash = @import("pane_stash.zig");
const terminal = @import("../../terminal/main.zig");
const w32 = @import("win32.zig");
const FrameClock = @import("FrameClock.zig");
const dim_math = @import("dim_math.zig");
const chrome_comp = @import("chrome_comp.zig");
const pane_elevation = @import("pane_elevation.zig");
const shadow_layer = @import("shadow_layer.zig");
const pane_stack_strip = @import("pane_stack_strip.zig");
const strip_face = @import("strip_face.zig");
const StripFace = @import("StripFace.zig").StripFace;
const busy_light = @import("busy_light.zig");
const window_active = @import("window_active.zig");
const PaneDesk = @import("PaneDesk.zig");
const comp_overlay = @import("../../renderer/comp_overlay.zig");
const desk_palette = @import("desk_palette.zig");
const desk_fade = @import("desk_fade.zig");
const window_pane_handoff = @import("window_pane_handoff.zig");
const chrome_fanout = @import("chrome_fanout.zig");

const BUSY_LIGHT_TIMER_ID = Window.BUSY_LIGHT_TIMER_ID;
const DESK_FADE_TIMER_ID = Window.DESK_FADE_TIMER_ID;
const FOCUS_GLOW_TICK_MS = Window.FOCUS_GLOW_TICK_MS;
const FOCUS_GLOW_TIMER_ID = Window.FOCUS_GLOW_TIMER_ID;
const MAX_DRAG_NODES = Window.MAX_DRAG_NODES;
const PaneSlot = Window.PaneSlot;
const TuckedStrip = Window.TuckedStrip;
const beginPaneBatch = Window.beginPaneBatch;
const deskSinkUploadLight = Window.deskSinkUploadLight;
const endPaneBatch = Window.endPaneBatch;
const lightsSinkUpload = Window.lightsSinkUpload;
const log = Window.log;
const paintMovedBands = Window.paintMovedBands;
const stackTrace = Window.stackTrace;
const stackTraceOn = Window.stackTraceOn;

/// Show/hide/reposition the unfocused-split dim overlays (T74): every
/// unfocused pane of the active tab's split gets a click-through layered
/// popup filled with `unfocused-split-fill` at 1 - `unfocused-split-opacity`
/// alpha (Mac parity). Walks ALL tabs so a tab switch hides the old tab's
/// overlays (they are popups — hiding the pane HWND does not hide them).
/// Idempotent and cheap; called from layoutSplits, focus changes, WM_MOVE,
/// and config reload.
pub fn updateDimOverlays(self: *Window) void {
    // A window on its way out has no dim worth placing, and its panes are
    // being torn down under us — the same guard `healOverlayZOrders` has kept
    // since T142, for the same reason. This sweep is the one that was reached
    // re-entrantly from a viewer pane's WebView2 `close()` pump and walked a
    // surface mid-free (T1356).
    if (self.closing) return;
    const config = &self.app.config;
    // Config clamps opacity to [0.15, 1]; 1 → alpha 0 → feature off.
    const alpha = dim_math.overlayAlpha(config.@"unfocused-split-opacity");
    const fill = config.@"unfocused-split-fill" orelse config.background;
    const color = w32.RGB(fill.r, fill.g, fill.b);
    // Glass panes never dim (T2281, Mac 9da9618f8): focus changes only a
    // glass pane's rim and glow.
    const glass = self.paneGlass();

    // T1345: every unfocused pane's wash moves on the same layout pass, so
    // they move together. One `SetWindowPos` per popup is one window-manager
    // transaction and one composite each — at 8 panes that is 7 of them for a
    // single mouse move of a splitter drag, which the drag measurement found
    // sitting in the `overlay` term. The panes themselves have been placed
    // this way since T1031; this is the same argument one level up.
    // Only during a LIVE pass. Outside one there is no drag to keep up with,
    // and a deferred move plus an immediate z-order heal on the same popup is
    // an interaction worth not having for nothing.
    var hdwp = if (chrome_fanout.state.suppressed())
        beginPaneBatch(self.paneCountAllTabs())
    else
        null;

    // The strip's face over a card gliding into or out of its strip (T2288)
    // is laid first: a pane wearing one yields its dim wash to it. A grid
    // pass may have laid them already, straight after its batch.
    if (!self.strip_faces_placed) self.updateStripFaces();

    for (0..self.tab_count) |tab| {
        const tree = self.tab_trees[tab];
        var it = tree.iterator();
        while (it.next()) |entry| {
            const dim = dim_math.shouldDim(.{
                .alpha = alpha,
                .active_tab = tab == self.active_tab,
                .is_split = pane_stash.isVisiblySplit(tree),
                .zoomed = tree.zoomed != null,
                .hero = self.tab_hero_active[tab],
                .focused_pane = entry.view == self.tab_active_pane[tab],
                .viewer = entry.view.kind == .viewer,
                // Read after the layout batch has landed, so a pane that
                // just folded already reads hidden (T2185). The pane's own
                // style bit, not `IsWindowVisible`: a window not yet shown
                // would read every pane hidden.
                .hidden = if (entry.view.hwnd()) |h|
                    w32.GetWindowLongW(h, w32.GWL_STYLE) & w32.WS_VISIBLE_STYLE == 0
                else
                    true,
                .glass = glass,
            });
            const face_up = if (entry.view.strip_face) |f| f.shown else false;
            if (dim and !face_up) {
                entry.view.showDimOverlay(color, alpha, &hdwp);
            } else {
                entry.view.hideDimOverlay();
            }
        }
    }
    // Closed HERE, not at the end of this function: the banner/badge/pill
    // passes below place their popups directly, and leaving the batch open
    // across them would land the washes after chrome computed from the same
    // layout. There is no early return between the open and this line.
    // Clocked as chrome moves (T1350): this call is where the batched washes
    // actually move.
    const batch_clock = if (hdwp != null) chrome_fanout.startMoveClock() else null;
    endPaneBatch(hdwp);
    chrome_fanout.stopMoveClock(batch_clock);

    // Pane banners glue to the same layout/visibility/config events (T35).
    self.updatePaneBanners();
    // ...under their pane's dim, the way Mac dims the whole pane (T2308).
    self.seatDimsOverChrome();
    // ...and so does the read-only badge (T445).
    self.updateReadonlyBadges();
    // ...and the bell frame (T1919).
    self.updateBellBorders();
    // ...and the sidebar-hover tint (T2278).
    self.updateHoverTints();
    // ...and the key-state pill (T446).
    self.updateKeyStateIndicators();
    // ...and the pane sidebar's selection and roster (T1828).
    self.syncPaneSidebar();
    // ...and the focused card's glow (T1834).
    self.syncFocusGlow();
    // ...and the busy panes' lights (T1899).
    self.syncBusyLights();
}

/// The pane the elevated style lights as focused (T1834): the active tab's
/// focused pane, but only among siblings - Mac's `isSplit && isFocusedPane`,
/// since a lone pane (a single leaf, a zoomed one, a hero tab) has nothing
/// to stand out from.
pub fn focusGlowTarget(self: *Window) ?*PaneView {
    if (self.paneStyle() != .elevated) return null;
    if (self.tab_count == 0) return null;
    const tab = self.active_tab;
    if (self.tab_hero_active[tab]) return null;
    const tree = self.tab_trees[tab];
    if (!pane_stash.isVisiblySplit(tree) or tree.zoomed != null) return null;
    return self.tab_active_pane[tab];
}

/// Start the glow's move when the lit pane changes; the fade clock does the
/// repainting. Idempotent, so it rides every `updateDimOverlays` trigger.
///
/// No paint here (T2232): at the fade's first instant the level is 0, so a
/// paint now redraws the frame already on screen - and it is a whole desk
/// repaint, synchronous, per focus change. A burst of clicks then spent ~15ms
/// each of GUI-thread time painting nothing new, and every IPC request queued
/// behind them waited tens of seconds. WM_TIMER is only generated once the
/// queue is empty, so the tick paints once per burst, 16ms after the last one.
pub fn syncFocusGlow(self: *Window) void {
    const target = self.focusGlowTarget();
    if (target == self.glow_to) return;
    const hwnd = self.hwnd orelse return;
    self.glow_from = self.glow_to;
    self.glow_to = target;
    self.glow_t0_ms = std.time.milliTimestamp();
    self.glow_fade_declared = false;
    self.glow_open_deferred = false;
    self.glow_layer_owed = false;
    self.glow_stalled = false;
    log.debug("focus glow moves from={} to={}", .{ self.glow_from != null, target != null });
    // A compositor fade's end tick is a plain timer under the same id.
    FrameClock.disarm(hwnd, FOCUS_GLOW_TIMER_ID);
    _ = FrameClock.arm(hwnd, FOCUS_GLOW_TIMER_ID, FOCUS_GLOW_TICK_MS);
}

pub fn focusGlowTick(self: *Window) void {
    self.focusGlowStep();
    self.debugGlowStall();
}

/// `GHOZTTY_DEBUG_GLOW_FADE_STALL_MS=<n>` (debug builds, T2627): block this
/// thread for n ms once per move, right after its first tick declared the
/// fade (or, on the stepped arm, painted its first step) - the on-screen
/// oracle's stand-in for a busy UI thread (`scripts\focus-glow-onscreen.ps1`).
/// A compositor fade keeps moving through it; a stepped one freezes.
pub fn debugGlowStall(self: *Window) void {
    if (comptime builtin.mode != .Debug) return;
    if (self.glow_stalled) return;
    self.glow_stalled = true;
    const raw = std.process.getEnvVarOwned(std.heap.page_allocator, "GHOZTTY_DEBUG_GLOW_FADE_STALL_MS") catch return;
    defer std.heap.page_allocator.free(raw);
    const ms = std.fmt.parseInt(u32, std.mem.trim(u8, raw, " \t\r\n"), 10) catch return;
    if (ms == 0) return;
    log.info("focus glow debug stall ms={d} declared={}", .{ ms, self.glow_fade_declared });
    std.Thread.sleep(@as(u64, @min(ms, 5000)) * std.time.ns_per_ms);
}

pub fn focusGlowStep(self: *Window) void {
    const hwnd = self.hwnd orelse return;
    const elapsed = std.time.milliTimestamp() - self.glow_t0_ms;
    // On the compositor (T2574) the fade is declared once, from this first
    // tick - still one paint per burst of focus changes (T2232) - and DWM
    // runs it; the clock then sleeps until the fade is over.
    if (self.glowOnCompositor()) {
        if (!self.glow_fade_declared) {
            self.glowTickRepaint();
            if (self.glow_fade_declared) {
                // The opening pane's layer was left for the next paint
                // (T4026): the clock stays armed to make it.
                if (self.glow_layer_owed) return;
                FrameClock.disarm(hwnd, FOCUS_GLOW_TIMER_ID);
                const left = @max(pane_elevation.GLOW_FADE_MS - elapsed, 1);
                _ = w32.SetTimer(hwnd, FOCUS_GLOW_TIMER_ID, @intCast(left), null);
                return;
            }
            // The paint took the window's own arm: step it as before.
        } else if (elapsed < pane_elevation.GLOW_FADE_MS) {
            // A layer the declaring paint left owed (T4026) is built now,
            // unless a glide tick already did.
            if (self.glow_layer_owed) {
                self.glowTickRepaint();
                if (self.glow_layer_owed) return;
            }
            // A layout pass declared it before this tick: the frame clock
            // goes too, so only the end tick is left.
            FrameClock.disarm(hwnd, FOCUS_GLOW_TIMER_ID);
            _ = w32.SetTimer(hwnd, FOCUS_GLOW_TIMER_ID, @intCast(pane_elevation.GLOW_FADE_MS - elapsed), null);
            return;
        } else {
            FrameClock.disarm(hwnd, FOCUS_GLOW_TIMER_ID);
            const host = &self.chrome_host.?;
            log.info("focus glow fade on the compositor done desk_uploads={d}", .{(host.desk_full +% host.desk_partial) -% self.glow_fade_mark});
            self.glow_from = null;
            // Takes the faded-out layer down; the desk itself is unchanged.
            self.glowTickRepaint();
            return;
        }
    }
    if (elapsed >= pane_elevation.GLOW_FADE_MS) {
        FrameClock.disarm(hwnd, FOCUS_GLOW_TIMER_ID);
        self.glow_from = null;
    }
    self.glowTickRepaint();
}

/// The glow tick's desk repaint, counted (T2897): the desk paint itself is
/// `GetDC`, outside `WM_PAINT`, and a capture redraws the glow from the clock,
/// so the count is the only evidence a focus change ran its tick.
pub fn glowTickRepaint(self: *Window) void {
    self.repaintPaneDesk();
    paint_probe.tick(.focus_glow);
}

/// One of the focus glow's compositor layers (T2574): the pane it is lit
/// for, what it was built from, and its opacity's last declared course.
pub const GlowLayerState = struct {
    view: ?*PaneView = null,
    card: pane_elevation.Card = .{ .left = 0, .top = 0, .right = 0, .bottom = 0 },
    gen: u32 = 0,
    desk_w: i32 = 0,
    desk_h: i32 = 0,
    t0_ms: i64 = 0,
    from: f32 = 0,
    to: f32 = 0,
    /// The kept layer build its surface holds (T2843), so the next build of
    /// the same keep sends only what changed.
    keep: u8 = std.math.maxInt(u8),
    keep_gen: u32 = 0,

    /// Where its opacity is at `now_ms`.
    fn level(self: GlowLayerState, now_ms: i64) f32 {
        const x = @as(f64, @floatFromInt(now_ms - self.t0_ms)) / @as(f64, @floatFromInt(pane_elevation.GLOW_FADE_MS));
        return self.from + (self.to - self.from) * @as(f32, @floatCast(pane_elevation.fadeCurve(x)));
    }
};

/// Whether the focus glow is carried as its own compositor layers (T2574):
/// the desk is on the chrome host's visual and the host can take them.
/// `GHOZTTY_DEBUG_GLOW_STEPPED=1` (debug builds): keep it in the desk and
/// step its fade on this thread, the on-screen oracle's A/B arm.
pub fn glowOnCompositor(self: *Window) bool {
    const host = if (self.chrome_host) |*h| h else return false;
    if (!host.glowAvailable()) return false;
    if (comptime builtin.mode == .Debug) {
        if (std.process.hasNonEmptyEnvVarConstant("GHOZTTY_DEBUG_GLOW_STEPPED")) return false;
    }
    return true;
}

pub var tree_shadows_state: ?bool = null;

/// Whether tree panes' card shadows go up as their own visuals (T2741).
/// `GHOZTTY_COMP_SHADOWS=0` keeps them in the desk compose: the A/B of
/// scripts\comp-shadow-onscreen.ps1, and the way back if a box misdraws them.
pub var resize_tree_shadows_state: ?bool = null;

/// `GHOZTTY_RESIZE_TREE_SHADOWS=1` keeps the tree panes' shadow layers up
/// through a window-edge drag, as before T4075 - the film's A/B. Read once.
pub fn resizeTreeShadowsLive() bool {
    if (resize_tree_shadows_state) |v| return v;
    const v = std.process.hasNonEmptyEnvVarConstant("GHOZTTY_RESIZE_TREE_SHADOWS");
    resize_tree_shadows_state = v;
    return v;
}

pub fn treeShadowsOn() bool {
    if (tree_shadows_state) |v| return v;
    var buf: [8]u8 = undefined;
    var fba = std.heap.FixedBufferAllocator.init(&buf);
    const raw = std.process.getEnvVarOwned(fba.allocator(), "GHOZTTY_COMP_SHADOWS") catch null;
    const v = if (raw) |r| !std.mem.eql(u8, r, "0") else true;
    tree_shadows_state = v;
    return v;
}

pub const TreeShadowKnobs = struct { double: bool, nomask: bool, nobody: bool };
pub var tree_shadow_knobs: ?TreeShadowKnobs = null;

pub fn treeShadowKnobs() TreeShadowKnobs {
    if (tree_shadow_knobs) |k| return k;
    const k: TreeShadowKnobs = .{
        .double = chrome_comp.debugKnob("GHOZTTY_COMP_SHADOWS_DOUBLE"),
        .nomask = chrome_comp.debugKnob("GHOZTTY_COMP_SHADOWS_NOMASK"),
        // T2793's A/B: shadows ride, bodies stay in the desk compose.
        .nobody = chrome_comp.debugKnob("GHOZTTY_COMP_SHADOWS_NOBODY"),
    };
    tree_shadow_knobs = k;
    return k;
}

/// The desk paint's half of the tree panes' card shadows (T2741): every pane
/// in `slots` whose visual is in the window's tree puts its card's shadow up
/// as a visual and has its card (`cards`, the same order) composed without
/// one; every other pane of the window takes its shadow down. `all` is every
/// card on the desk - the sidebar's included - which a layer keeps off.
/// `eligible` false takes every shadow down, back into the compose.
///
/// A card may ride WHOLE (T2793): its layer carries its fill, rim and edge
/// too, and `whole[i]` comes back true so the desk leaves it out - a glide
/// that only moves such cards then recomposes nothing on the desk. Only
/// where every pixel of the card is the layer's: `bodies` (the glow on its
/// own layers, so the desk's rim is the resting one the body carries), the
/// full share (not trading its shadow for a strip's), and no busy light
/// round it (`lit[i]`, the desk's ring). On glass the body is the card
/// composed over `desk` where it lies (T2833); without one, glass cards
/// ride their shadows alone.
pub fn syncTreeShadows(
    self: *Window,
    slots: []const PaneSlot,
    cards: []pane_elevation.Card,
    all: []const pane_elevation.Card,
    style: pane_elevation.CardStyle,
    eligible: bool,
    bodies: bool,
    lit: []const bool,
    whole: []bool,
    desk: ?shadow_layer.Desk,
) void {
    @memset(whole, false);
    // T4075: not under a window-edge drag. Every step changes every card's
    // size, and a layer is re-rendered on a new size - ~16 ms of CPU a step
    // on the 2026-12-04 film, which slowed the drag (78 frames for 30 widths
    // instead of 61) and landed every pane's content a compose behind its
    // frame. The desk composes the shadows for the drag (the
    // `GHOZTTY_COMP_SHADOWS=0` look, 10-26 bad of ~61 against 58-69 of ~77),
    // and `WM_EXITSIZEMOVE` repaints the desk to put the layers back.
    const held = self.in_size_loop and !resizeTreeShadowsLive();
    if (held and self.tree_shadows_up > 0) self.tree_shadows_held = true;
    const on = eligible and !held and treeShadowsOn() and
        (if (self.chrome_host) |*h| h.shadowAvailable() else false);
    const alloc = self.app.core_app.alloc;
    // The on-screen oracle's controls (comp-shadow-onscreen.ps1): the desk
    // keeps baking a shadow that went up (it must then fail to match), and
    // a layer laid without keeping off its neighbours.
    const knobs = treeShadowKnobs();
    var up: usize = 0;
    var wholes: usize = 0;
    for (0..self.tab_count) |tab| {
        var it = self.tab_trees[tab].iterator();
        while (it.next()) |entry| {
            const sf = entry.view.surface() orelse continue;
            const at: ?usize = if (on) for (slots, 0..) |sl, i| {
                if (sl.view == entry.view) break i;
            } else null else null;
            const i = at orelse {
                sf.dropTreeShadow();
                continue;
            };
            const can_whole = bodies and !knobs.nobody and !knobs.double and
                cards[i].shadow >= 1 and !(i < lit.len and lit[i]);
            switch (sf.syncTreeShadow(alloc, cards[i], if (knobs.nomask) all[0..0] else all, style, can_whole, desk)) {
                .off => {},
                .shadow => {
                    if (!knobs.double) cards[i].shadow = 0;
                    up += 1;
                },
                .whole => {
                    cards[i].shadow = 0;
                    if (i < whole.len) whole[i] = true;
                    up += 1;
                    wholes += 1;
                },
            }
        }
    }
    if (up != self.tree_shadows_up or wholes != self.tree_wholes_up) {
        log.info("pane shadow visuals up={d} whole={d}", .{ up, wholes });
        self.tree_shadows_up = up;
        self.tree_wholes_up = wholes;
    }
}

/// The desk paint's half of the tucked strips' blade shadows (T2796): see
/// `blade_rides`. `eligible` is the tree shadows' terms (the desk on the
/// compositor, nothing GDI-drawn over it, no lit gutter bar), on glass as
/// on a solid style (T2840); `GHOZTTY_COMP_SHADOWS=0` keeps every blade in
/// the compose with the card shadows, and the tree shadows' DOUBLE / NOMASK
/// knobs are its on-screen oracle's controls too.
pub fn syncBladeRides(self: *Window, bands: []pane_stack_strip.Band, tucked: []const TuckedStrip, style: pane_elevation.CardStyle, eligible: bool) void {
    const host = if (self.chrome_host) |*h| h else return self.blade_rides.dropAll(null);
    var ids: [MAX_DRAG_NODES]usize = undefined;
    for (tucked, 0..) |s, i| ids[i] = @intFromPtr(s.view);
    const knobs = bladeKnobs();
    const before = self.blade_rides.up;
    const up = self.blade_rides.sync(
        self.app.core_app.alloc,
        host,
        bands,
        ids[0..tucked.len],
        style.is_light,
        style.scale,
        pane_elevation.radiusPx(style.scale),
        eligible and treeShadowsOn() and !knobs.off,
        .{ .double = knobs.double, .nomask = knobs.nomask },
    );
    if (up != before) log.info("blade layer visuals up={d}", .{up});
}

pub const BladeKnobs = struct { off: bool, double: bool, nomask: bool };
pub var blade_knobs: ?BladeKnobs = null;

/// The blade layers' own A/B (scripts\comp-blade-onscreen.ps1, T2796):
/// `GHOZTTY_COMP_BLADES=0` keeps the blades baked while the card layers
/// ride, and `_DOUBLE` / `_NOMASK` are the tree shadows' controls for the
/// blades alone (the tree shadows' own knobs reach the blades too).
pub fn bladeKnobs() BladeKnobs {
    if (blade_knobs) |k| return k;
    var buf: [8]u8 = undefined;
    var fba = std.heap.FixedBufferAllocator.init(&buf);
    const raw = std.process.getEnvVarOwned(fba.allocator(), "GHOZTTY_COMP_BLADES") catch null;
    const tree = treeShadowKnobs();
    const k: BladeKnobs = .{
        .off = if (raw) |r| std.mem.eql(u8, r, "0") else false,
        .double = tree.double or chrome_comp.debugKnob("GHOZTTY_COMP_BLADES_DOUBLE"),
        .nomask = tree.nomask or chrome_comp.debugKnob("GHOZTTY_COMP_BLADES_NOMASK"),
    };
    blade_knobs = k;
    return k;
}

/// Match the chrome host's glow layers to the lit panes (T2574), after a
/// paint that put the desk - composed without any glow - on the compositor:
/// a layer for the pane the glow is moving to and, mid-move, the one it is
/// leaving, each rebuilt when the picture under it was recomposed, and the
/// move's fade declared to DWM the first time it is seen here.
pub fn syncGlowLayers(
    self: *Window,
    slots: []const PaneSlot,
    cards: []const pane_elevation.Card,
    strips: []const pane_stack_strip.Band,
    style: pane_elevation.CardStyle,
    bar: ?PaneDesk.Bar,
) void {
    const host = &self.chrome_host.?;
    const now = std.time.milliTimestamp();
    const moving = now - self.glow_t0_ms < pane_elevation.GLOW_FADE_MS;
    const Want = struct { view: *PaneView, card: usize, target: f32 };
    var want: [2]Want = undefined;
    var nw: usize = 0;
    for (slots, 0..) |slot, i| {
        if (self.glow_to != null and slot.view == self.glow_to.?) {
            want[nw] = .{ .view = slot.view, .card = i, .target = 1 };
            nw += 1;
        } else if (moving and self.glow_from != null and slot.view == self.glow_from.?) {
            want[nw] = .{ .view = slot.view, .card = i, .target = 0 };
            nw += 1;
        }
        if (nw == want.len) break;
    }
    // A layer whose pane is no longer lit comes down.
    for (&self.glow_layers, 0..) |*g, i| {
        const v = g.view orelse continue;
        const kept = for (want[0..nw]) |wv| {
            if (wv.view == v) break true;
        } else false;
        if (!kept) {
            host.glowHide(i);
            g.* = .{};
        }
    }
    const declare = !self.glow_fade_declared and moving;
    if (declare) self.glow_fade_mark = host.desk_full +% host.desk_partial;
    var segs: [comp_overlay.ease_segments]comp_overlay.Cubic = undefined;
    const dur_s = @as(f64, @floatFromInt(pane_elevation.GLOW_FADE_MS)) / 1000.0;
    comp_overlay.fitCurve(pane_elevation.fadeCurve, dur_s, &segs);
    const desk = self.pane_desk.desk orelse return;
    self.glow_layer_owed = false;
    for (want[0..nw]) |wv| {
        const i = for (self.glow_layers, 0..) |g, j| {
            if (g.view == wv.view) break j;
        } else for (self.glow_layers, 0..) |g, j| {
            if (g.view == null) break j;
        } else continue;
        const g = &self.glow_layers[i];
        const fresh = g.view != wv.view;
        if (deferOpeningGlow(fresh, wv.target, now - self.glow_t0_ms, self.glow_open_deferred)) {
            self.glow_open_deferred = true;
            self.glow_layer_owed = true;
            continue;
        }
        if (fresh or g.gen != self.pane_desk.compose_gen or !std.meta.eql(g.card, cards[wv.card]) or g.desk_w != desk.w or g.desk_h != desk.h) {
            // T2843: the layer's build and its upload apart, under the trace.
            var t0: i64 = 0;
            var t1: i64 = 0;
            var t2: i64 = 0;
            const traced = stackTraceOn();
            if (traced) _ = w32.QueryPerformanceCounter(&t0);
            self.pane_desk.glow_trace = traced;
            const layer = self.pane_desk.glowLayer(cards, wv.card, strips, style, bar) orelse return self.glowLayersFailed("build");
            if (traced) _ = w32.QueryPerformanceCounter(&t1);
            const surfaces0 = host.glow_surfaces;
            // Only what changed, when this surface holds the build before
            // this one of the same kept layer (T2843).
            var dirty_buf: [48]chrome_comp.Rect = undefined;
            var dirty_n: usize = 0;
            const partial = !fresh and layer.dirty != null and g.keep == layer.keep and g.keep_gen == layer.prev_gen and layer.dirty.?.len <= dirty_buf.len;
            if (partial) for (layer.dirty.?) |d| {
                dirty_buf[dirty_n] = .{ .left = d.left, .top = d.top, .right = d.right, .bottom = d.bottom };
                dirty_n += 1;
            };
            const cv = layer.canvas;
            host.glowUpload(i, layer.px, cv.left, cv.top, cv.right - cv.left, cv.bottom - cv.top, if (partial) dirty_buf[0..dirty_n] else null) catch return self.glowLayersFailed("upload");
            g.keep = layer.keep;
            g.keep_gen = layer.gen;
            if (traced) {
                _ = w32.QueryPerformanceCounter(&t2);
                var sent: i64 = 0;
                for (dirty_buf[0..dirty_n]) |d| sent += @as(i64, d.right - d.left) * (d.bottom - d.top);
                stackTrace("stack trace glow build={d} upload={d} new_surface={} w={d} h={d} kept={} partial={} sent={d} rects={d} unlit_comp={}", .{ t1 - t0, t2 - t1, host.glow_surfaces != surfaces0, cv.right - cv.left, cv.bottom - cv.top, self.pane_desk.glow_kept, partial, if (partial) sent else @as(i64, cv.right - cv.left) * (cv.bottom - cv.top), dirty_n, self.pane_desk.glow_unlit_comp });
                const gp = self.pane_desk.glow_parts;
                stackTrace("stack trace glow parts {d}/{d} {d}/{d} {d}/{d} {d}/{d}", .{ gp[0].ticks, gp[0].area, gp[1].ticks, gp[1].area, gp[2].ticks, gp[2].area, gp[3].ticks, gp[3].area });
            }
            g.view = wv.view;
            g.card = cards[wv.card];
            g.gen = self.pane_desk.compose_gen;
            g.desk_w = desk.w;
            g.desk_h = desk.h;
        }
        // A new layer starts where the window's own arm would show it now;
        // a move's fade runs from wherever the layer is.
        const at: f32 = if (fresh) (if (moving) (if (wv.target == 1) pane_elevation.fadeLevel(now - self.glow_t0_ms) else 1 - pane_elevation.fadeLevel(now - self.glow_t0_ms)) else wv.target) else g.level(now);
        if (declare or (fresh and moving)) {
            host.glowFade(i, at, wv.target, &segs, dur_s) catch return self.glowLayersFailed("fade");
            g.* = .{ .view = g.view, .card = g.card, .gen = g.gen, .desk_w = g.desk_w, .desk_h = g.desk_h, .t0_ms = now, .from = at, .to = wv.target, .keep = g.keep, .keep_gen = g.keep_gen };
        } else if (fresh) {
            host.glowFade(i, at, at, null, 0) catch return self.glowLayersFailed("opacity");
            g.from = at;
            g.to = at;
            g.t0_ms = now;
        }
    }
    if (declare) {
        self.glow_fade_declared = true;
        log.info("focus glow fade on the compositor layers={d} uploads={d}", .{ nw, host.glow_uploads });
    }
}

/// Take every glow layer down: the desk is off the compositor, or about to
/// carry the glow itself. A move still under way goes back on the window's
/// own clock.
/// Whether the desk composes the focus glow itself this paint (T2843): no
/// fade is running and no glowing card rides whole. Then `out` holds
/// `glows` with each card re-indexed into the desk's own card list, the one
/// without the cards that ride whole.
pub fn glowAtRest(self: *const Window, glows: []const pane_elevation.Glow, whole: []const bool, out: *[2]pane_elevation.Glow) bool {
    if (glowRestOff()) return false;
    if (std.time.milliTimestamp() - self.glow_t0_ms < pane_elevation.GLOW_FADE_MS) return false;
    if (glows.len > out.len) return false;
    return deskGlows(glows, whole, out[0..glows.len]);
}

/// `glows` re-indexed past the cards that ride whole, into `out`; false
/// when one of them glows round such a card.
pub fn deskGlows(glows: []const pane_elevation.Glow, whole: []const bool, out: []pane_elevation.Glow) bool {
    for (glows, out) |g, *o| {
        if (g.card < whole.len and whole[g.card]) return false;
        var skipped: usize = 0;
        for (whole[0..@min(g.card, whole.len)]) |wh| {
            if (wh) skipped += 1;
        }
        o.* = .{ .card = g.card - skipped, .level = g.level };
    }
    return true;
}

pub var glow_rest_off_state: ?bool = null;

/// `GHOZTTY_COMP_GLOW_REST=0` keeps the glow on its layers at rest too: the
/// A/B arm of T2843's glide measurement.
pub fn glowRestOff() bool {
    if (glow_rest_off_state) |v| return v;
    var buf: [8]u8 = undefined;
    var fba = std.heap.FixedBufferAllocator.init(&buf);
    const raw = std.process.getEnvVarOwned(fba.allocator(), "GHOZTTY_COMP_GLOW_REST") catch null;
    const v = if (raw) |r| std.mem.eql(u8, r, "0") else false;
    glow_rest_off_state = v;
    return v;
}

test "deskGlows re-indexes past whole cards and refuses a whole glowing card" {
    var out: [2]pane_elevation.Glow = undefined;
    const whole = [_]bool{ true, false, true, false };
    try std.testing.expect(deskGlows(&.{.{ .card = 3, .level = 1 }}, &whole, out[0..1]));
    try std.testing.expectEqual(@as(usize, 1), out[0].card);
    try std.testing.expect(deskGlows(&.{ .{ .card = 1, .level = 0.5 }, .{ .card = 3, .level = 0.5 } }, &whole, out[0..2]));
    try std.testing.expectEqual(@as(usize, 0), out[0].card);
    try std.testing.expectEqual(@as(usize, 1), out[1].card);
    try std.testing.expect(!deskGlows(&.{.{ .card = 2, .level = 1 }}, &whole, out[0..1]));
    // No card rides whole: the indices are the desk's as they stand.
    try std.testing.expect(deskGlows(&.{.{ .card = 2, .level = 1 }}, &.{}, out[0..1]));
    try std.testing.expectEqual(@as(usize, 2), out[0].card);
}

/// How soon after a focus move its first paint may leave the pane the glow
/// moves TO without a layer (T4026). The fade is an ease-out from 0, so this
/// early it is at most ~5% (a 2.7% glow on a light desk, less on a dark one),
/// and the layer is a whole lit-and-unlit compose of the card: ~3 ms of a 4K
/// blade-open click whose frame had none to spare. The next paint builds it
/// at the level the fade has reached by then, as any layer that starts
/// mid-fade does.
pub const GLOW_OPEN_DEFER_MS: i64 = 8;

/// Whether a glow layer is left for the next paint (T4026): a new layer for
/// the pane the glow moves to, within `GLOW_OPEN_DEFER_MS` of the move, once
/// per move.
pub fn deferOpeningGlow(fresh: bool, target: f32, elapsed_ms: i64, already: bool) bool {
    return fresh and target == 1 and !already and elapsed_ms >= 0 and elapsed_ms < GLOW_OPEN_DEFER_MS;
}

test "deferOpeningGlow: only a new opening layer, early, once a move (T4026)" {
    const t = std.testing;
    try t.expect(deferOpeningGlow(true, 1, 0, false));
    try t.expect(deferOpeningGlow(true, 1, GLOW_OPEN_DEFER_MS - 1, false));
    // Late enough that the glow would show.
    try t.expect(!deferOpeningGlow(true, 1, GLOW_OPEN_DEFER_MS, false));
    // The leaving pane is lit right now: never left out.
    try t.expect(!deferOpeningGlow(true, 0, 0, false));
    // A layer already up is rebuilt as before.
    try t.expect(!deferOpeningGlow(false, 1, 0, false));
    // Once a move: the next paint builds it.
    try t.expect(!deferOpeningGlow(true, 1, 0, true));
    // A clock that went backwards is not "early".
    try t.expect(!deferOpeningGlow(true, 1, -5, false));
    // What is left out is near invisible.
    try t.expect(pane_elevation.fadeLevel(GLOW_OPEN_DEFER_MS) < 0.06);
}

pub fn dropGlowLayers(self: *Window) void {
    self.glow_layer_owed = false;
    for (&self.glow_layers, 0..) |*g, i| {
        if (g.view == null) continue;
        if (self.chrome_host) |*h| h.glowHide(i);
        g.* = .{};
    }
    if (self.glow_fade_declared and std.time.milliTimestamp() - self.glow_t0_ms < pane_elevation.GLOW_FADE_MS) {
        self.glow_fade_declared = false;
        if (self.hwnd) |hwnd| {
            FrameClock.disarm(hwnd, FOCUS_GLOW_TIMER_ID);
            _ = FrameClock.arm(hwnd, FOCUS_GLOW_TIMER_ID, FOCUS_GLOW_TICK_MS);
        }
    }
}

/// A glow layer step failed: the glow goes back into the desk on this host
/// for good, and the next paint composes it there.
pub fn glowLayersFailed(self: *Window, step: []const u8) void {
    const f = chrome_comp.Host.lastFailure();
    log.warn("focus glow layer {s} failed at {s}: hr=0x{x:0>8}; the glow stays in the desk", .{ step, f.stage, chrome_comp.hex(f.hr) });
    if (self.chrome_host) |*h| h.glow_failed = true;
    self.dropGlowLayers();
    self.pane_desk.forget();
    if (self.hwnd) |hwnd| _ = w32.InvalidateRect(hwnd, null, 0);
}

/// A pane's progress report as its light should show it now (T1899): null
/// for a viewer, a pane with nothing in progress, or a report that expired.
pub fn busyReportFor(view: *PaneView, now_ms: i64) ?busy_light.Report {
    const s = view.surface() orelse return null;
    return s.liveProgress(now_ms);
}

/// Start, retime or stop the busy light's clock for what the active tab
/// shows, and repaint the desk when the set of lights changed. Idempotent
/// and cheap, so it rides every report, every layout and every tick.
pub fn syncBusyLights(self: *Window) void {
    const hwnd = self.hwnd orelse return;
    if (self.closing) return;
    const now = std.time.milliTimestamp();
    var sig: u64 = 0;
    var lit: usize = 0;
    if (self.paneStyle() == .elevated) {
        var slots: [MAX_DRAG_NODES]PaneSlot = undefined;
        const n = self.deskSlots(&slots);
        var h = std.hash.Wyhash.init(0);
        for (slots[0..n]) |slot| {
            const r = busyReportFor(slot.view, now) orelse continue;
            const shape = busy_light.shapeFor(r) orelse continue;
            lit += 1;
            h.update(std.mem.asBytes(&@intFromPtr(slot.view)));
            h.update(std.mem.asBytes(&r.state));
            switch (shape) {
                .ring => h.update("ring"),
                .bar => |pct| h.update(&[_]u8{ 'b', pct }),
            }
        }
        if (lit > 0) sig = h.final() | 1;
    }
    // T2909: the light circles only in the window in use; anywhere else it
    // holds still at the top, the way it does with Animation effects off,
    // and its clock only watches for an expiry.
    const want: u32 = if (lit == 0)
        0
    else if (App.clientAreaAnimationsEnabled() and self.inUse())
        busy_light.FRAME_MS
    else
        busy_light.IDLE_TICK_MS;
    var restill = false;
    if (want != self.busy_timer_ms) {
        if (want == 0) {
            _ = w32.KillTimer(hwnd, BUSY_LIGHT_TIMER_ID);
        } else {
            if (self.busy_timer_ms == 0) self.busy_t0_ms = now;
            _ = w32.SetTimer(hwnd, BUSY_LIGHT_TIMER_ID, want, null);
            log.info("busy light clock={s} lit={d}", .{ if (want == busy_light.FRAME_MS) "turning" else "still", lit });
        }
        // Turning <-> still with the same lights: the head moves to (or
        // from) the top, which only a full paint of the rings draws.
        restill = self.busy_timer_ms != 0 and want != 0;
        self.busy_timer_ms = want;
    }
    if (restill and sig == self.busy_sig) self.repaintPaneDesk();
    if (sig != self.busy_sig) {
        if ((sig == 0) != (self.busy_sig == 0))
            log.info("busy light {s} lit={d}", .{ if (sig == 0) "off" else "on", lit });
        self.busy_sig = sig;
        self.repaintPaneDesk();
    }
}

/// Whether this window is the one in use (T2909, `window_active.inUse`):
/// activated, and seen - not covered, cloaked or minimized.
pub fn inUse(self: *const Window) bool {
    const hwnd = self.hwnd orelse return false;
    return window_active.inUse(self.activated, self.occluded or w32.IsIconic(hwnd) != 0);
}

/// Activation or visibility moved (T2909): the motion only the window in use
/// runs starts or holds still here. Cheap and idempotent.
pub fn inUseChanged(self: *Window) void {
    if (self.closing) return;
    self.syncBusyLights();
    if (self.sidebar) |sb| sb.repaint();
    // Activated: the panes go to full pace now, not at the next poll.
    self.syncPace();
}

/// Where every light's head is right now.
pub fn busyHead(self: *const Window) f32 {
    return busy_light.headAt(std.time.milliTimestamp() - self.busy_t0_ms, self.busy_timer_ms == busy_light.FRAME_MS);
}

pub fn busyLightTick(self: *Window) void {
    // Expiry and anything else that changed first; it repaints in full when
    // the set of lights moved.
    self.syncBusyLights();
    if (self.busy_timer_ms != busy_light.FRAME_MS) return;
    const hwnd = self.hwnd orelse return;
    // Nobody can see a minimised window turn.
    if (w32.IsIconic(hwnd) != 0) return;
    if (self.pane_desk.lightCount() == 0) return;
    if (self.chromeDc(hwnd)) |dc| {
        defer _ = w32.ReleaseDC(hwnd, dc);
        // Narrow the clip to the lights, so a translucent window's
        // alpha-correct pass buffers only that much.
        if (self.pane_desk.lightBounds()) |b| {
            const area = self.deskRect();
            _ = w32.IntersectClipRect(dc, area.left + b.left, area.top + b.top, area.left + b.right, area.top + b.bottom);
        }
        self.paintAlphaCorrect(dc, paintBusyLightFrame);
        // The capture-proof count (T2897): a pixel read re-derives this
        // frame from the clock, so only this line says the tick ran.
        paint_probe.tick(.busy_ring);
    }
}

pub fn paintBusyLightFrame(self: *Window, hdc: w32.HDC) void {
    const area = self.deskRect();
    // The rings go up to the desk's visual when it carries the desk (T2509).
    const live = if (self.chrome_host) |*ch| ch.deskLive() else false;
    // Or to their own layer, when the last paint put them there (T2626).
    self.pane_desk.sink = if (live) .{ .ctx = self, .upload = deskSinkUploadLight, .lights = lightsSinkUpload } else null;
    defer self.pane_desk.sink = null;
    self.pane_desk.paintLightFrame(self.desk_hdc orelse hdc, area.left, area.top, self.busyHead(), self.deskOpacity());
}

/// The desk's opacity on a translucent window, as `PaneDesk` takes it; null
/// on an opaque one, where it blits the composite as it is (T1852). Mac's
/// `PaneDesk` takes `.opacity(backgroundOpacity)`; the card bases do not.
pub fn deskOpacity(self: *const Window) ?u8 {
    if (!self.translucent) return null;
    return desk_palette.opacityByte(self.app.config.@"background-opacity");
}

/// Repaint the window-owned desk pixels now - the same `GetDC` pass a
/// layout makes, for a change that moved nothing (the glow's fade).
/// Start the shade crossfade from `leaving` (T3183), when one is owed: the
/// elevated style, Animation effects on, and a gradient other than this
/// workspace's own. The first frame is the old desk whole.
pub fn beginDeskFade(self: *Window, leaving: ?desk_palette.Variant) void {
    self.endDeskFade();
    if (!desk_fade.owed(desk_palette.Variant, self.paneStyle() == .elevated, App.clientAreaAnimationsEnabled(), leaving, self.desk_variant)) return;
    self.desk_fade_from = leaving;
    self.desk_fade_t0_ms = std.time.milliTimestamp();
    self.desk_fades_started +%= 1;
    self.desk_fade_last_keep = 255;
    self.pane_desk.fade = .{ .from = leaving, .keep = 255 };
    log.info("workspace shade fade from={d} to={d}", .{ if (leaving) |v| v.seed else 0, if (self.desk_variant) |v| v.seed else 0 });
}

/// Drop the crossfade: the desk is this workspace's own gradient again.
pub fn endDeskFade(self: *Window) void {
    self.desk_fade_from = null;
    self.pane_desk.fade = null;
}

/// One frame of the crossfade: the old desk at what is left of it, the desk
/// and the sidebar's slice of it repainted. The last frame drops it and
/// repaints the whole window, glass washes included (`setDeskVariant`'s
/// refresh), since the panes over the desk may carry slices of it.
pub fn deskFadeTick(self: *Window) void {
    // A cold Restore All's held first commit rides this timer (T4664).
    if (window_pane_handoff.restoreHandoffTick(self)) return;
    const hwnd = self.hwnd orelse return;
    const from = self.desk_fade_from orelse {
        FrameClock.disarm(hwnd, DESK_FADE_TIMER_ID);
        return;
    };
    const k = desk_fade.keep(std.time.milliTimestamp() - self.desk_fade_t0_ms) orelse {
        FrameClock.disarm(hwnd, DESK_FADE_TIMER_ID);
        self.endDeskFade();
        log.info("workspace shade fade done frames={d}", .{self.desk_fade_frames});
        _ = w32.InvalidateRect(hwnd, null, 0);
        if (self.sidebar) |sb| sb.repaint();
        if (self.paneGlass()) self.updateDimOverlays();
        return;
    };
    if (k == self.desk_fade_last_keep and self.pane_desk.desk_fade != null) return;
    self.desk_fade_last_keep = k;
    self.pane_desk.fade = .{ .from = from, .keep = k };
    self.desk_fade_frames +%= 1;
    self.repaintPaneDesk();
    if (self.sidebar) |sb| sb.repaint();
}

pub fn repaintPaneDesk(self: *Window) void {
    if (self.closing) return;
    if (self.paneStyle() != .elevated) return;
    const hwnd = self.hwnd orelse return;
    if (self.chromeDc(hwnd)) |dc| {
        // Nothing is validated after it, so the desk may blit only what
        // changed (T2454): a glow's fade, a light coming on.
        self.pane_desk.blit_changed_only = true;
        self.paintAlphaCorrect(dc, paintMovedBands);
        self.pane_desk.blit_changed_only = false;
        _ = w32.ReleaseDC(hwnd, dc);
    }
}

/// Show/reposition/hide every pane's key-state pill (T446). Rides the same
/// triggers as the read-only badges, which is what keeps a pill glued to its
/// pane across a divider drag, a tab switch, a DPI change and a window move.
/// A pane with no pending key sequence and no active key table pays one test.
pub fn updateKeyStateIndicators(self: *Window) void {
    for (0..self.tab_count) |tab| {
        var it = self.tab_trees[tab].iterator();
        while (it.next()) |entry| {
            // Key tables and key sequences are terminal-input state; a viewer
            // pane has no keybinding stack to be inside.
            const surface = entry.view.surface() orelse continue;
            surface.updateKeyStateIndicator();
        }
    }
}

/// Show/reposition/hide every pane's read-only badge (T445). Rides the same
/// triggers as the dim overlays and the banners, which is what keeps a badge
/// glued to its pane across a divider drag, a tab switch, a DPI change and a
/// window move. A pane that is not read-only pays one bool test.
/// Glue, fade or hide every pane's `bell-features = border` frame (T1919).
/// Rides the dim-overlay triggers and every bell mark change.
pub fn updateBellBorders(self: *Window) void {
    if (self.closing) return;
    for (0..self.tab_count) |tab| {
        var it = self.tab_trees[tab].iterator();
        while (it.next()) |entry| {
            // A viewer has no terminal to ring.
            const surface = entry.view.surface() orelse continue;
            surface.updateBellBorder();
        }
    }
}

/// Glue, fade or hide every pane's sidebar-hover tint (T2278): the one pane
/// named by `App.sidebar_hover_pane` takes it, every other fades out. Rides
/// the layout pass, and every sidebar hover change in any window.
pub fn updateHoverTints(self: *Window) void {
    if (self.closing) return;
    const target = self.app.sidebar_hover_pane;
    const c = self.app.sidebar_hover_color;
    for (0..self.tab_count) |tab| {
        var it = self.tab_trees[tab].iterator();
        while (it.next()) |entry| entry.view.updateHoverTint(entry.view == target, c, self.scale);
    }
}
