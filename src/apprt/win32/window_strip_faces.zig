const Window = @import("Window.zig");

const std = @import("std");
const input = @import("../../input.zig");
const PaneView = @import("PaneView.zig");
const terminal = @import("../../terminal/main.zig");
const w32 = @import("win32.zig");
const chrome_comp = @import("chrome_comp.zig");
const comp_tree = @import("../../renderer/comp_tree.zig");
const pane_stack_grid = @import("pane_stack_grid.zig");
const pane_stack_layout = @import("pane_stack_layout.zig");
const pane_stack_strip = @import("pane_stack_strip.zig");
const pane_stack_slide = @import("pane_stack_slide.zig");
const strip_face = @import("strip_face.zig");
const strip_close = @import("strip_close.zig");
const StripFace = @import("StripFace.zig").StripFace;
const strip_face_popup = @import("StripFace.zig");
const comp_overlay = @import("../../renderer/comp_overlay.zig");
const color_math = @import("color_math.zig");

const askOpeningFrame = Window.askOpeningFrame;
const glideDeclareOn = Window.glideDeclareOn;
const glideStallAtUnfold = Window.glideStallAtUnfold;
const log = Window.log;
const paneClientRect = Window.paneClientRect;
const stackTrace = Window.stackTrace;
const stackTraceOn = Window.stackTraceOn;
const traceRect = Window.traceRect;
const winRect = Window.winRect;

/// Lay the strip's face over every card of the active tab gliding into or
/// out of its strip, and take it off every other pane (T2288; Mac a81db68f9
/// `PaneCardView.collapse`). Rides every layout pass, so it is repainted on
/// each frame of the glide; once a card reaches its strip the glide drops it
/// and the strip the window paints - the same band, the same name - takes
/// over, so nothing pops.
pub fn updateStripFaces(self: *Window) void {
    for (0..self.tab_count) |tab| {
        var it = self.tab_trees[tab].iterator();
        while (it.next()) |entry| {
            // The acceptance oracle (stack-fold-slide.ps1 F17): a card that
            // opened out of its strip, now placed as a live pane, and how
            // often its terminal was resized since it stood at its new size.
            if (entry.view.glide_landed) {
                entry.view.glide_landed = false;
                const h = entry.view.hwnd();
                log.debug("stack unfold landed resizes={d} live={d}", .{
                    entry.view.resizeCount() -% entry.view.glide_resizes_at,
                    @intFromBool(if (h) |hw| w32.GetWindowLongW(hw, w32.GWL_STYLE) & w32.WS_VISIBLE_STYLE != 0 else false),
                });
            }
            if (tab == self.active_tab and self.paintStripFace(entry.view)) continue;
            const f = entry.view.strip_face orelse continue;
            if (!f.shown) {
                f.hide();
                continue;
            }
            if (self.face_hides_deferred and self.face_hides_len < self.face_hides.len) {
                self.face_hides[self.face_hides_len] = entry.view;
                self.face_hides_len += 1;
            } else f.hide();
        }
    }
}

/// Commit the strip faces straight after a grid pass's placement batch (T2485
/// D15 i). Laid with the other overlays, a face went up after the region cut
/// and the desk fill of the strips the panes left - 8 ms median and up to 18
/// after the batch on the real desktop (run57/run58) - so on nearly every glide
/// tick the compositor showed the panes moved and the folding card's face
/// still where the last tick had it: each tick's step landed over two frames,
/// and a frame carrying both read as a jump. The face takes the region the cut
/// is about to apply (`plannedCardRegion`), and a face this pass drops is
/// still hidden only after the desk paint (`retireStripFaces`).
/// `GHOZTTY_FACE_ORDER=legacy` keeps the old order for an A/B.
pub fn commitStripFacesEarly(self: *Window) void {
    if (faceOrderLegacy() or self.closing) return;
    self.face_hides_deferred = true;
    self.face_region_planned = true;
    self.updateStripFaces();
    self.face_region_planned = false;
    self.face_hides_deferred = false;
    self.strip_faces_placed = true;
    if (stackTraceOn()) {
        var t: i64 = 0;
        _ = w32.QueryPerformanceCounter(&t);
        stackTrace("stack trace faces early qpc={d}", .{t});
    }
}

/// Whether the chrome host can take a strip face at all (T2843): it has a
/// pane tree to hang one in and has not given up on faces. Asked before a
/// declaration builds its pictures, since a refusal throws them away.
/// `GHOZTTY_FACE_PREFLIGHT=0` asks only whether there is a host, as before.
pub fn faceTreeUp(self: *Window) bool {
    const host = if (self.chrome_host) |*h| h else return false;
    if (!facePreflightOn()) return true;
    return host.faceAvailable();
}

pub fn facePreflightOn() bool {
    const S = struct {
        var v: ?bool = null;
    };
    if (S.v) |v| return v;
    const v = if (std.process.getEnvVarOwned(std.heap.page_allocator, "GHOZTTY_FACE_PREFLIGHT")) |s| blk: {
        defer std.heap.page_allocator.free(s);
        break :blk !std.mem.eql(u8, s, "0");
    } else |_| true;
    S.v = v;
    return v;
}

/// `GHOZTTY_FACE_COMP=0` (T2777 A/B, negative control): a strip face stays on
/// its layered popup even in the composition pane tree.
pub fn faceCompWanted() bool {
    const S = struct {
        var v: ?bool = null;
    };
    if (S.v) |v| return v;
    const v = if (std.process.getEnvVarOwned(std.heap.page_allocator, "GHOZTTY_FACE_COMP")) |s| blk: {
        defer std.heap.page_allocator.free(s);
        break :blk !std.mem.eql(u8, s, "0");
    } else |_| true;
    S.v = v;
    return v;
}

/// The clip a strip face's visual takes (T2777), in the face's own pixels:
/// the box of its card's region (`region`, already moved to the face's
/// origin; null for the whole face), with the card's corner radius when the
/// box is the whole card. A region does not clip a visual, so the visual
/// carries the shape the popup's region gave it.
pub fn faceClip(view: *PaneView, region: ?*anyopaque, w: i32, h: i32) comp_tree.Clip {
    var c: comp_tree.Clip = .{ .right = @floatFromInt(w), .bottom = @floatFromInt(h) };
    const rgn = region orelse return c;
    var box: w32.RECT = undefined;
    if (w32.GetRgnBox(rgn, &box) == 0) return c;
    const cut = strip_face.clipBox(.{ .left = box.left, .top = box.top, .right = box.right, .bottom = box.bottom }, w, h);
    c = .{
        .left = @floatFromInt(cut.box.left),
        .top = @floatFromInt(cut.box.top),
        .right = @floatFromInt(cut.box.right),
        .bottom = @floatFromInt(cut.box.bottom),
    };
    if (cut.whole) if (view.surface()) |s| if (s.tree_shape.radius > 0) {
        c.bottom_radius = s.tree_shape.radius;
        if (!s.tree_shape.square_top) c.top_radius = s.tree_shape.radius;
    };
    return c;
}

/// `GHOZTTY_FACE_ORDER=legacy` (T2485 D15 i A/B): commit the strip faces with
/// the other overlays, after the cut and the desk fill.
pub fn faceOrderLegacy() bool {
    const S = struct {
        var v: ?bool = null;
    };
    if (S.v) |v| return v;
    const v = if (std.process.getEnvVarOwned(std.heap.page_allocator, "GHOZTTY_FACE_ORDER")) |s| blk: {
        defer std.heap.page_allocator.free(s);
        break :blk std.mem.eql(u8, s, "legacy");
    } else |_| false;
    S.v = v;
    return v;
}

/// `GHOZTTY_STRIP_FACE_HOLD=0` (T2870 A/B): drop a moving strip's face the
/// moment it catches up, even while the glide's cards are still on their way
/// - the leading blade then goes missing after a hitch until the landing.
pub fn stripFaceHoldOn() bool {
    const S = struct {
        var v: ?bool = null;
    };
    if (S.v) |v| return v;
    const v = if (std.process.getEnvVarOwned(std.heap.page_allocator, "GHOZTTY_STRIP_FACE_HOLD")) |s| blk: {
        defer std.heap.page_allocator.free(s);
        break :blk !std.mem.eql(u8, s, "0");
    } else |_| true;
    S.v = v;
    return v;
}

/// `GHOZTTY_CUT_ORDER=legacy` (T2732 A/B): cut the card regions after the
/// held resize work and the strip faces, as before.
pub fn cutOrderLegacy() bool {
    const S = struct {
        var v: ?bool = null;
    };
    if (S.v) |v| return v;
    const v = if (std.process.getEnvVarOwned(std.heap.page_allocator, "GHOZTTY_CUT_ORDER")) |s| blk: {
        defer std.heap.page_allocator.free(s);
        break :blk std.mem.eql(u8, s, "legacy");
    } else |_| false;
    S.v = v;
    return v;
}

/// Hide the strip faces a grid layout pass dropped, after the pass has painted
/// the desk (T2485 anomaly a). A face that has caught up stands for the strip
/// the desk paints in its place - the same band, the same name. Hidden before
/// that paint, DWM could compose the window in between and show the slot's
/// old desk pixels, an empty card, for a frame: an already-folded blade
/// blinking as the next pane folds. Hidden after it, whichever of the two
/// lands first, the slot shows the same strip.
pub fn retireStripFaces(self: *Window) void {
    const n = self.face_hides_len;
    self.face_hides_len = 0;
    if (n == 0) return;
    // The desk's GDI paint is queued ahead of the hide.
    _ = w32.GdiFlush();
    for (self.face_hides[0..n]) |view| {
        if (view.strip_face) |f| f.hide();
        // A folding card's banner rode it on the face (T2674); the pass that
        // dropped the face placed the banner while the face still stood, so
        // with the face down the banner is placed again - off show with its
        // tucked pane, after the same desk paint.
        if (view.surface()) |s| if (s.banner_overlay) |o| o.updatePosition(s.scale);
    }
    if (stackTraceOn()) {
        var t: i64 = 0;
        _ = w32.QueryPerformanceCounter(&t);
        stackTrace("stack trace faces retired after the desk paint n={d} qpc={d}", .{ n, t });
    } else log.debug("stack strip faces retired after the desk paint n={d}", .{n});
}

/// The face over `view`'s card, at the card's collapse: the strip's band and
/// name over what of the card is drawn, so the content reads through it at
/// `1 - collapse` as the title comes in. False when it has none to show - not
/// gliding to or from a strip, or still too wide for any of the face.
pub fn paintStripFace(self: *Window, view: *PaneView) bool {
    const slide = if (self.stack_slide) |*s| s else return false;
    // A strip that stays a strip and moves (T2825) has a face of its own.
    const face = slide.stripFace(pane_stack_grid.viewId(view)) orelse return self.declareMovingStrip(view);
    const parent = self.hwnd orelse return false;
    const h = view.hwnd() orelse return false;
    const live = w32.GetWindowLongW(h, w32.GWL_STYLE) & w32.WS_VISIBLE_STYLE != 0;
    // A card opening out of its strip (T2458): its pane is hidden at its new
    // size and the face is the whole card, from the strip's band alone until
    // the frame the pane draws at that size lands.
    const opening = view.openingCarried();
    if (!live and view.glide_snap != .ready and !opening) return false;
    // What of the card is drawn (Mac `paneRect.intersection(clip)`): the pane
    // window cut to its card, inside the client area.
    const at = paneClientRect(parent, view, h) orelse return false;
    if (opening) askOpeningFrame(view, at);
    // Where the glide has the pane: a fold's window pulled back inside its
    // card for the move (T2485 D14) is still drawn - and its frame carried -
    // where the glide puts it, so the face does not hold the pull's offset
    // and then jump when the hidden window goes back.
    const glide_at: pane_stack_grid.PxRect = .{
        .left = at.left - view.fold_pull[0],
        .top = at.top - view.fold_pull[1],
        .right = at.right - view.fold_pull[0],
        .bottom = at.bottom - view.fold_pull[1],
    };
    // A fold carrying its pane's last frame (T2457): the face is the whole
    // card, opaque, with the frame laid over the band at what is left of the
    // content's strength. The frame is the pane at the size it is held at, so
    // it must match the window it stands in for. An opening card's frame is
    // the size it was asked at; a hand that re-sizes it mid-glide has the
    // last one drawn pinned all the same until the next lands. A folding
    // card keeps its frame whatever the window does after (T2485): the drag
    // goes on squeezing the held window while the terminal stays held, so the
    // frame pinned and clipped is what the pane shows. Dropping it fell back
    // to a live pane the fold had already hidden - a frame with no card at
    // all, flipping with one showing it.
    const carried: ?strip_face.Content = carried: {
        if (view.glide_snap != .ready) break :carried null;
        const fr = view.glideFrame() orelse break :carried null;
        if (!opening and !strip_face.carriedFits(fr.w, fr.h, at.width(), at.height())) {
            // T2485 oracle: the window moved off the frame's size; the frame
            // still carries the card, pinned and clipped.
            log.debug("stack fold carried misfit frame={d}x{d} at={d}x{d} live={d}", .{
                fr.w, fr.h, at.width(), at.height(), @intFromBool(live),
            });
        }
        break :carried .{ .pixels = fr.pixels, .w = fr.w, .h = fr.h, .x = 0, .y = 0 };
    };
    if (!live and carried == null and !opening) return false;
    const inner = self.cardLeafRect(view, winRect(face.card));
    var client: w32.RECT = undefined;
    if (!self.layoutClientRect(parent, &client)) return false;
    const vis: pane_stack_grid.PxRect = .{
        .left = @max(@max(glide_at.left, inner.left), client.left),
        .top = @max(@max(glide_at.top, inner.top), client.top),
        .right = @min(@min(glide_at.right, inner.right), client.right),
        .bottom = @min(@min(glide_at.bottom, inner.bottom), client.bottom),
    };
    if (vis.width() <= 0 or vis.height() <= 0) return false;
    // Carried, the content fades over the whole tween, measured along the
    // stack from the pane's held length (`strip_face.tweenCollapse`), and the
    // face itself is opaque; live, the face is blended over the pane at
    // Mac's last-120 collapse.
    const content_alpha: u8 = if (carried != null) a: {
        const card = face.card;
        const horiz = face.axis == .horizontal;
        const drawn: f64 = @floatFromInt(if (horiz) card.width() else card.height());
        const full: f64 = @floatFromInt(if (horiz) at.width() else at.height());
        const sc: f64 = @floatCast(self.scale);
        const c = strip_face.tweenCollapse(drawn, strip_face.strip_dip * sc, full, strip_face.fade_span_dip * sc);
        break :a 255 - strip_face.alphaOf(c);
    } else 0;
    const alpha: u8 = if (carried != null or opening) 255 else strip_face.alphaOf(strip_face.collapseOf(vis, self.scale));
    // A live strip card in the composition pane tree (T2822) has its face
    // declared from the fold's first frame - held at nothing until the card
    // reaches the fade - so it is up on the compositor before any stall.
    const live_decl = carried == null and !opening and self.liveFaceDeclarable(view);
    if (alpha == 0 and !live_decl) return false;

    if (view.strip_face == null) {
        view.strip_face = StripFace.create(self.app.core_app.alloc, h, self.app.hinstance) catch |err| {
            log.warn("strip face create failed err={}", .{err});
            return false;
        };
    }
    const f = view.strip_face.?;
    // A strip that was moving on this face (T2825) is a card now: the desk
    // paints none of its strip.
    f.still = null;
    const face_was_up = f.shown;
    // The unfold arm of comp-glide-hold-onscreen.ps1 (T2779): its stall
    // lands once the opening card's content is well in, so the film sees
    // whether the face goes on opening through it.
    if (opening and carried != null and content_alpha >= 153 and !self.glide_unfold_stalled and glideStallAtUnfold()) {
        self.glide_unfold_stalled = true;
        self.glide_stall_due = true;
    }
    // A fold carrying its frame, and a card opening out of its strip (T2779),
    // in the composition pane tree, are handed to the compositor whole
    // (T2778) and only handed again on a retarget or when the opening card's
    // frame lands, so they glide on through a busy window thread; frames
    // step the rest.
    if ((carried != null or opening or live_decl) and self.declareStripFace(view, f, face.card, face.axis, at, glide_at, carried, opening, client)) {
        self.stripFaceCarriedTail(view, h, f, live, carried != null, face_was_up, opening, content_alpha, face.card, face.axis);
        return f.shown;
    }
    // Not declared after all: frames step the face, and a live one shows
    // only inside the fade.
    if (alpha == 0) return false;
    var tb: i64 = 0;
    if (stackTraceOn()) _ = w32.QueryPerformanceCounter(&tb);
    // T2461: the face's paint and commit, for the glide line.
    const perf_t0: ?std.time.Instant = if (self.drag_perf_on) std.time.Instant.now() catch null else null;
    const w = vis.width();
    const ht = vis.height();
    // The face never outgrows the pane it covers (`vis` is cut to it), so the
    // DIB is made at the pane's size once and every frame of the glide reuses
    // it (T2461).
    const painting = f.begin(w, ht, at.width(), at.height()) orelse return f.shown;
    const frame = painting.frame;
    // Each stepped face's phases (T2732): begin, the band fill, the name, the
    // finish and the region, for the `stack trace face cost` line below.
    var tp: [5]i64 = .{ 0, 0, 0, 0, 0 };
    if (stackTraceOn()) _ = w32.QueryPerformanceCounter(&tp[0]);
    // The carried frame pinned where the glide has the pane.
    const pinned: ?strip_face.Content = if (carried) |c| p: {
        var p = c;
        p.x = glide_at.left - vis.left;
        p.y = glide_at.top - vis.top;
        break :p p;
    } else null;
    // What the content covers at full strength - all of a fold's first,
    // widest frames - no band shows under, so none is painted there (T2461).
    const hole = strip_face.holeOf(pinned, content_alpha);

    // The band, as the strip paints it once the card is in: over the glass
    // sheet over the desk (T2160), else solid.
    const bg = self.stripBackground();
    const strip_rgb = self.stripFace(bg, false);
    if (self.glassDesk()) |g| {
        const lut = pane_stack_strip.GlassLut.init(.{ .bg = bg, .sheet = .{} });
        // Rows shared among the sheet workers (T2946): a 4K fold's widest
        // face is ~1.4M px of band on its heaviest ticks.
        strip_face.fillGlassShared(frame, .{
            .pixels = g.desk.pixels,
            .w = g.desk.w,
            .h = g.desk.h,
            .x = vis.left - g.area.left,
            .y = vis.top - g.area.top,
        }, &lut, hole, .auto);
    } else strip_face.fillSolid(frame, strip_rgb, hole);
    if (stackTraceOn()) _ = w32.QueryPerformanceCounter(&tp[1]);

    // The name along it, laid out over the face as the strip lays it out
    // over itself.
    const axis = face.axis;
    if (self.stripLabelFont(axis == .horizontal)) |font| {
        const old_mode = w32.SetBkMode(painting.dc, w32.TRANSPARENT);
        defer _ = w32.SetBkMode(painting.dc, old_mode);
        const ink = pane_stack_strip.inkRgb(strip_rgb, color_math.isLight(bg), false);
        self.paintStripLabel(painting.dc, view, .{ .left = 0, .top = 0, .right = w, .bottom = ht }, axis, font, ink);
    }
    // Its close button rides the face with the name (T4538).
    strip_close.paintFace(self, painting.dc, view, .{ .left = 0, .top = 0, .right = w, .bottom = ht }, axis, strip_rgb);
    // At full strength the face is the strip about to take over (T2301).
    if (!opening and alpha == 255) {
        const fl: f32 = @floatFromInt(vis.left);
        const ft: f32 = @floatFromInt(vis.top);
        self.logStripHandover(pane_stack_grid.viewId(view), axis, fl, ft, w, ht, .{
            .l = fl,
            .t = ft,
            .r = @as(f32, @floatFromInt(vis.right)),
            .b = @as(f32, @floatFromInt(vis.bottom)),
        });
    }
    _ = w32.GdiFlush();
    if (stackTraceOn()) _ = w32.QueryPerformanceCounter(&tp[2]);
    // The carried frame over the band and its name - the name shows through
    // at what the content has lost - and every pixel opaque, in one pass.
    strip_face.finishShared(frame, pinned, content_alpha, .auto);
    if (stackTraceOn()) _ = w32.QueryPerformanceCounter(&tp[3]);

    // Cut to the pane's own region - its card's rounded shape, or its slide
    // cut - from where the face sits inside the pane window. Committed ahead
    // of this pass's cut (`commitStripFacesEarly`), the face takes the region
    // the cut is about to give the pane, not the one it still has.
    var region: ?*anyopaque = null;
    if (self.face_region_planned) {
        if (self.plannedCardRegion(view, h)) |rgn| {
            _ = w32.OffsetRgn(rgn, at.left - vis.left, at.top - vis.top);
            region = rgn;
        }
    } else if (w32.CreateRectRgn(0, 0, 0, 0)) |rgn| {
        if (w32.GetWindowRgn(h, rgn) == 0) {
            _ = w32.DeleteObject(rgn);
        } else {
            _ = w32.OffsetRgn(rgn, at.left - vis.left, at.top - vis.top);
            region = rgn;
        }
    }
    var pt: w32.POINT = .{ .x = vis.left, .y = vis.top };
    _ = w32.ClientToScreen(parent, &pt);
    // The acceptance oracle (stack-fold-slide.ps1 F10-F12): how far in, and
    // the band, read at the face's corner where no name is drawn.
    log.debug("strip face alpha={d} band={x:0>6} size={d}x{d}", .{ alpha, frame.pixels[0] & 0xFF_FFFF, w, ht });
    var tq: [2]i64 = .{ 0, 0 };
    if (stackTraceOn()) _ = w32.QueryPerformanceCounter(&tq[0]);
    tp[4] = tq[0];
    strip_face_popup.stamp_commits = stackTraceOn();
    f.commit_stamps = .{ 0, 0, 0, 0 };
    // In the composition pane tree the face is a picture in this window's
    // own tree, over the pane visuals (T2777): a window capture contains it
    // (the T2561 blind spot), and the compositor carries it with the panes.
    // The popup stays the path off the tree and when the host cannot take
    // it; `GHOZTTY_FACE_COMP=0` keeps it for an A/B.
    const on_tree = faceCompWanted() and self.chrome_host != null and
        f.commitVisual(&self.chrome_host, vis.left, vis.top, alpha, faceClip(view, region, w, ht));
    if (on_tree) {
        if (region) |r| _ = w32.DeleteObject(r);
    } else {
        f.commit(pt.x, pt.y, alpha, region);
        // The acceptance oracle (stack-fold-slide.ps1 F13, T2646): the
        // pixels the popup was just handed, card cut included - what a
        // PrintWindow photo of it is a copy of, when the system answers one.
        if (comptime std.log.logEnabled(.debug, .win32)) {
            const top = strip_face.topColor(frame);
            log.debug("strip face pixels top={x:0>6} permille={d}", .{ top.rgb, top.permille });
        }
    }
    if (stackTraceOn()) _ = w32.QueryPerformanceCounter(&tq[1]);
    if (perf_t0) |t0| if (std.time.Instant.now()) |t1| {
        const us = t1.since(t0) / std.time.ns_per_us;
        self.face_paints +|= 1;
        self.face_total_us +|= us;
        self.face_max_us = @max(self.face_max_us, us);
    } else |_| {};
    // Every face commit, where it stands against the pane window it carries
    // (T2485 D17): set against a captured frame, it says whether a dark
    // column at a fold's start is the face's, the pane's, or neither's.
    if (stackTraceOn()) stackTrace("stack trace face hwnd={x} qpc={d} vis={f} at={f} pull={d} alpha={d} carried={} live={}", .{
        @intFromPtr(h),
        tq[1],
        traceRect(vis),
        traceRect(at),
        view.fold_pull[0],
        alpha,
        carried != null,
        live,
    });
    // Where a stepped face's time went (T2732): a face paint's 3-10 ms tail
    // sits between a glide tick's batch and its cut. `rgn`/`ulw`/`show` are
    // the popup commit's card cut (into its pixels since T2942; a
    // SetWindowRgn before), UpdateLayeredWindow and show + z heal
    // (all 0 on the composition tree, `tree=1`).
    if (stackTraceOn()) {
        const cs = f.commit_stamps;
        const us = struct {
            fn d(a: i64, b: i64) i64 {
                return if (a == 0 or b == 0) 0 else @divTrunc(b - a, 10);
            }
        }.d;
        stackTrace("stack trace face cost hwnd={x} total_us={d} begin_us={d} fill_us={d} label_us={d} finish_us={d} region_us={d} commit_us={d} rgn_us={d} ulw_us={d} show_us={d} tree={d} w={d} h={d} carried={}", .{
            @intFromPtr(h),
            us(tb, tq[1]),
            us(tb, tp[0]),
            us(tp[0], tp[1]),
            us(tp[1], tp[2]),
            us(tp[2], tp[3]),
            us(tp[3], tp[4]),
            us(tq[0], tq[1]),
            us(cs[0], cs[1]),
            us(cs[1], cs[2]),
            us(cs[2], cs[3]),
            @intFromBool(on_tree),
            w,
            ht,
            carried != null,
        });
    }
    // The trace's cost of a fold's first face (T2485 D10): its paint and the
    // commit, in microseconds.
    if (stackTraceOn() and carried != null and !face_was_up and f.shown) {
        stackTrace("stack trace face first paint_us={d} commit_us={d} live={d}", .{
            @divTrunc(tq[0] - tb, 10), @divTrunc(tq[1] - tq[0], 10), @intFromBool(live),
        });
    }
    self.stripFaceCarriedTail(view, h, f, live, carried != null, face_was_up, opening, content_alpha, face.card, face.axis);
    return f.shown;
}

/// A fold's face handed to the compositor whole (T2778; the T2572 shape for
/// the cards beside it): the band, the strip's name and the carried frame as
/// three pictures, the face cut to the card, and the card's edges, the
/// frame's place (pinned where the glide has the pane), the name's place and
/// the frame's strength all on the glide's 45 ms follower - so a busy window
/// thread no longer freezes the folding card while its neighbours glide on.
/// Declared on the fold's first face, then again only when the landing moves
/// (a drag reshaping the row), from where the compositor has got to.
///
/// An opening card (T2458, `opening`) the same way since T2779: its face is
/// the band and name alone until the frame its pane draws at its new size
/// lands (`carried` null), then that frame fading in - its strength held at
/// 0 until its line rises into 0..1. The landing of the frame is a window
/// thread event, so it is a new declaration from where the compositor has
/// the face, the way a retarget is; so is a frame asked again at another
/// size by a drag.
///
/// The per-frame fade limit (T2442, `Slide.limitFade`) is not applied: it
/// exists for SLOW window-thread frames, and on the compositor's clock every
/// frame is a display frame, where the limit never bites. A test's forced
/// slow frames (`GHOZTTY_STACK_SLIDE_DT_MS`) stay on frames, so its oracle
/// still sees the limit.
///
/// `card` is the face's card (grid pixels), `at` the pane window and
/// `glide_at` where the glide has it, `client` the layout's client rect.
/// False: frames step the face.
pub fn declareStripFace(
    self: *Window,
    view: *PaneView,
    f: *StripFace,
    card: pane_stack_grid.PxRect,
    axis: pane_stack_layout.Direction,
    at: pane_stack_grid.PxRect,
    glide_at: pane_stack_grid.PxRect,
    carried: ?strip_face.Content,
    opening: bool,
    client: w32.RECT,
) bool {
    if (!faceCompWanted() or !glideDeclareOn() or self.stack_slide_dt_ms != null) return false;
    // Asked before the band, frame and name are built (T2843): without a
    // pane tree the host refuses every face, and building them first cost
    // each face tick of the compositor chrome ~0.6 ms thrown away.
    if (!self.faceTreeUp()) return false;
    const slide = if (self.stack_slide) |*s| s else return false;
    const id = pane_stack_grid.viewId(view);
    const land = slide.landing(id) orelse return false;
    const now = std.time.Instant.now() catch return false;
    const Box = struct { l: f32, t: f32, r: f32, b: f32 };
    const cut = struct {
        fn of(a: anytype, b: anytype, c: anytype) Box {
            return .{
                .l = @floatFromInt(@max(@max(a.left, b.left), c.left)),
                .t = @floatFromInt(@max(@max(a.top, b.top), c.top)),
                .r = @floatFromInt(@min(@min(a.right, b.right), c.right)),
                .b = @floatFromInt(@min(@min(a.bottom, b.bottom), c.bottom)),
            };
        }
    }.of;
    const land_pane = self.cardLeafRect(view, winRect(land.pane));
    const land_card = self.cardLeafRect(view, winRect(land.card));
    const to_box = cut(land_pane, land_card, client);
    if (to_box.r <= to_box.l or to_box.b <= to_box.t) return false;
    const horiz = axis == .horizontal;
    const sc: f64 = @floatCast(self.scale);
    const full: f64 = @floatFromInt(if (horiz) at.width() else at.height());
    const d1: f64 = @floatFromInt(if (horiz) land.card.width() else land.card.height());

    // Where this declaration starts: the compositor's own place on a
    // retarget, this frame's on a new one.
    var from: comp_tree.FacePose = undefined;
    var d0: f64 = undefined;
    const content_id = strip_face.FaceDecl.ContentId.of(carried);
    if (f.decl) |d| {
        // Unchanged landing and the same frame: the declared glide runs on.
        if (d.to.clip.left == to_box.l and d.to.clip.top == to_box.t and d.to.clip.right == to_box.r and
            d.to.clip.bottom == to_box.b and d.to.content_x == @as(f32, @floatFromInt(land_pane.left)) and
            d.to.content_y == @as(f32, @floatFromInt(land_pane.top)) and
            strip_face.FaceDecl.ContentId.eql(d.content, content_id) and d.live == (carried == null and !opening)) return true;
        from = d.reached(now);
        d0 = if (horiz) from.clip.right - from.clip.left else from.clip.bottom - from.clip.top;
    } else {
        const inner = self.cardLeafRect(view, winRect(card));
        const b = cut(glide_at, inner, client);
        if (b.r <= b.l or b.b <= b.t) return false;
        from = .{
            .clip = .{ .left = b.l, .top = b.t, .right = b.r, .bottom = b.b },
            .content_x = @floatFromInt(glide_at.left),
            .content_y = @floatFromInt(glide_at.top),
        };
        // Rounded as the card's region rounds it, when nothing cuts the card.
        if (b.l == @as(f32, @floatFromInt(inner.left)) and b.r == @as(f32, @floatFromInt(inner.right)) and
            b.t == @as(f32, @floatFromInt(inner.top)) and b.b == @as(f32, @floatFromInt(inner.bottom)))
        {
            if (view.surface()) |s| if (s.tree_shape.radius > 0) {
                from.clip.bottom_radius = s.tree_shape.radius;
                if (!s.tree_shape.square_top) from.clip.top_radius = s.tree_shape.radius;
            };
        }
        d0 = @floatFromInt(if (horiz) card.width() else card.height());
    }
    // A live card's face (T2822) fades whole at Mac's last-120 collapse; a
    // carried or opening one fades its frame over the tween.
    const live = carried == null and !opening;
    const line = if (live)
        strip_face.liveLine(d0, d1, strip_face.strip_dip * sc, strip_face.fade_span_dip * sc) orelse return false
    else
        strip_face.fadeLine(d0, d1, strip_face.strip_dip * sc, full, strip_face.fade_span_dip * sc) orelse return false;
    from.opacity = line.from;
    var to: comp_tree.FacePose = .{
        .clip = .{
            .left = to_box.l,
            .top = to_box.t,
            .right = to_box.r,
            .bottom = to_box.b,
            .top_radius = from.clip.top_radius,
            .bottom_radius = from.clip.bottom_radius,
        },
        .content_x = @floatFromInt(land_pane.left),
        .content_y = @floatFromInt(land_pane.top),
        .opacity = line.to,
    };

    // The name's picture: the face as it starts, laid out as the stepped
    // face lays it out; it rides the face's centre from there.
    const nw: i32 = @intFromFloat(@round(from.clip.right - from.clip.left));
    const nh: i32 = @intFromFloat(@round(from.clip.bottom - from.clip.top));
    if (nw <= 0 or nh <= 0) return false;
    const pw: f32 = @floatFromInt(nw);
    const ph: f32 = @floatFromInt(nh);
    const n0 = strip_face.nameOffset(axis, from.clip.left, from.clip.top, from.clip.right, from.clip.bottom, pw, ph);
    const n1 = strip_face.nameOffset(axis, to.clip.left, to.clip.top, to.clip.right, to.clip.bottom, pw, ph);
    from.name_x = n0.x;
    from.name_y = n0.y;
    to.name_x = n1.x;
    to.name_y = n1.y;
    if (!opening) self.logStripHandover(id, axis, n1.x, n1.y, nw, nh, to_box);

    const dist = comp_tree.FacePose.distance(from, to);
    const tau_s = slide.tau_ms / 1000.0;
    var segs: [comp_overlay.follower_segments]comp_overlay.Cubic = undefined;
    const span_s = comp_overlay.fitFollower(dist, tau_s, pane_stack_slide.snap_px, &segs);
    if (span_s <= 0) return false;
    const decl: strip_face.FaceDecl = .{ .t0 = now, .from = from, .to = to, .dist = dist, .tau_s = tau_s, .content = content_id, .live = live };

    // The band: everywhere the face goes on the way, never moved - the
    // glass over the desk is the desk's pixel where it stands.
    const band: w32.RECT = .{
        .left = @max(@as(i32, @intFromFloat(@floor(@min(from.clip.left, to.clip.left)))), client.left),
        .top = @max(@as(i32, @intFromFloat(@floor(@min(from.clip.top, to.clip.top)))), client.top),
        .right = @min(@as(i32, @intFromFloat(@ceil(@max(from.clip.right, to.clip.right)))), client.right),
        .bottom = @min(@as(i32, @intFromFloat(@ceil(@max(from.clip.bottom, to.clip.bottom)))), client.bottom),
    };
    const bw = band.right - band.left;
    const bh = band.bottom - band.top;
    if (bw <= 0 or bh <= 0) return false;
    const alloc = self.app.core_app.alloc;
    const band_px = alloc.alloc(u32, @as(usize, @intCast(bw)) * @as(usize, @intCast(bh))) catch return false;
    defer alloc.free(band_px);
    const bg = self.stripBackground();
    const strip_rgb = self.stripFace(bg, false);
    {
        const fr: strip_face.Frame = .{ .pixels = band_px, .stride = @intCast(bw), .w = @intCast(bw), .h = @intCast(bh) };
        if (self.glassDesk()) |g| {
            const lut = pane_stack_strip.GlassLut.init(.{ .bg = bg, .sheet = .{} });
            strip_face.fillGlass(fr, .{
                .pixels = g.desk.pixels,
                .w = g.desk.w,
                .h = g.desk.h,
                .x = band.left - g.area.left,
                .y = band.top - g.area.top,
            }, &lut, null);
        } else strip_face.fillSolid(fr, strip_rgb, null);
        strip_face.finish(fr, null, 0);
    }

    // The carried frame, top-down and opaque; none yet on an opening card
    // whose frame has not landed.
    var content_pic: chrome_comp.FacePic = .{ .px = &.{}, .stride = 0, .w = 0, .h = 0 };
    var content_px: []u32 = &.{};
    defer if (content_px.len > 0) alloc.free(content_px);
    if (carried) |c| {
        content_px = alloc.alloc(u32, @as(usize, @intCast(c.w)) * @as(usize, @intCast(c.h))) catch return false;
        strip_face.finish(.{ .pixels = content_px, .stride = @intCast(c.w), .w = @intCast(c.w), .h = @intCast(c.h) }, .{
            .pixels = c.pixels,
            .w = c.w,
            .h = c.h,
            .x = 0,
            .y = 0,
        }, 255);
        content_pic = .{ .px = content_px, .stride = c.w, .w = c.w, .h = c.h };
    }

    // The name: white on black in the face's DIB, then ink at that coverage.
    var name_pic: ?chrome_comp.FacePic = null;
    if (f.begin(nw, nh, nw, nh)) |p| {
        for (0..p.frame.h) |y| @memset(p.frame.row(y), 0);
        if (self.stripLabelFont(horiz)) |font| {
            const old_mode = w32.SetBkMode(p.dc, w32.TRANSPARENT);
            defer _ = w32.SetBkMode(p.dc, old_mode);
            self.paintStripLabel(p.dc, view, .{ .left = 0, .top = 0, .right = nw, .bottom = nh }, axis, font, .{ .r = 255, .g = 255, .b = 255 });
        }
        _ = w32.GdiFlush();
        const ink = pane_stack_strip.inkRgb(strip_rgb, color_math.isLight(bg), false);
        for (0..p.frame.h) |y| strip_face.inkFromCoverage(p.frame.row(y), ink);
        // Its close button rides the face with the name (T4538).
        strip_close.layFace(self, view, p.frame.pixels, @intCast(p.frame.stride), nw, nh, axis, strip_rgb);
        name_pic = .{ .px = p.frame.pixels, .stride = @intCast(p.frame.stride), .w = nw, .h = nh };
    }

    const fade = decl.fadeTimes();
    const ok = f.declareVisual(&self.chrome_host, .{
        .band = .{ .px = band_px, .stride = bw, .w = bw, .h = bh },
        .band_x = band.left,
        .band_y = band.top,
        .name = name_pic,
        .content = content_pic,
        .from = from,
        .to = to,
        .curve = &segs,
        .span_s = span_s,
        .fade_enter_s = fade.enter_s,
        .fade_leave_s = fade.leave_s,
        .live = live,
    }, decl, opening);
    return ok;
}

/// A strip that stays a strip and moves (T2417 - the grid shifting under a
/// pane sidebar's collapse or expand) handed to the compositor whole (T2825;
/// the T2778 shape): its band over everywhere it goes, never moved, and its
/// name, both cut to the part of the strip that shows - `visiblePart` of
/// the tab as drawn when the glide starts, running on the glide's follower
/// to the landing's. Stepped, the strip is painted into the desk at every
/// tick, so a busy window thread froze it while the cards beside it glided
/// on. Declared, the desk paints only the part the strip covers at both
/// ends (`StripFace.still`: every edge moves one way on the follower, so it
/// is under the face all the way) and stops changing on the tick.
/// Declared again only when the landing moves, from where the compositor
/// has got to. False - the strip is stepped as before - off the
/// composition tree, under `-NoDeclare`, under a test's forced slow frames,
/// or once the strip has caught up and no card is still gliding.
pub fn declareMovingStrip(self: *Window, view: *PaneView) bool {
    if (!faceCompWanted() or !glideDeclareOn() or self.stack_slide_dt_ms != null) return false;
    // Before the grid is laid out (T2843; `declareStripFace`).
    if (!self.faceTreeUp()) return false;
    const slide = if (self.stack_slide) |*s| s else return false;
    const id = pane_stack_grid.viewId(view);
    const sg = slide.findStrip(id) orelse return false;
    // Caught up: the strip the desk paints stands for it - once the glide's
    // cards have landed too (T2870). Until then their child windows stay
    // where the glide found them (T2571), over the desk and under the face
    // layer: a card folding past this strip's landing still has its window
    // there, so the strip the desk paints is not seen until the landing moves
    // it, and with the face gone the landing showed that window's background
    // - after a hitch, a third of a second with no blade. The face stands
    // held at its landing until then, over the same band the desk paints.
    if (slide.movingStrip(id) == null) {
        if (!stripFaceHoldOn() or !slide.cardSliding()) return false;
        const f = view.strip_face orelse return false;
        return f.decl != null and f.still != null and f.on_visual;
    }
    const parent = self.hwnd orelse return false;
    const h = view.hwnd() orelse return false;
    var grid = self.stackGrid() orelse return false;
    defer grid.deinit();
    const p = grid.placement(id) orelse return false;
    // The rule `Slide.shownStrip` draws by: a strip whose tab has moved on
    // again since the glide was set up is drawn where the layout has it.
    const laid = p.tab orelse return false;
    if (!std.meta.eql(laid, sg.to)) return false;
    const axis = p.tab_axis orelse .horizontal;
    const leads = p.strip_leads orelse true;
    var client: w32.RECT = undefined;
    if (!self.layoutClientRect(parent, &client)) return false;
    const now = std.time.Instant.now() catch return false;
    const horiz = axis == .horizontal;

    const Rect = pane_stack_strip.Rect;
    const rectOf = struct {
        fn f(r: pane_stack_grid.PxRect) Rect {
            return .{ .left = r.left, .top = r.top, .right = r.right, .bottom = r.bottom };
        }
    }.f;
    const clipOf = struct {
        fn f(r: Rect, c: w32.RECT) comp_tree.Clip {
            return .{
                .left = @floatFromInt(@max(r.left, c.left)),
                .top = @floatFromInt(@max(r.top, c.top)),
                .right = @floatFromInt(@min(r.right, c.right)),
                .bottom = @floatFromInt(@min(r.bottom, c.bottom)),
            };
        }
    }.f;
    const drawn = sg.drawn.round();
    const tuck = p.strip_tuck;
    // The tuck is the strip in front's reach over this one; a tab drawn no
    // longer than it is shown whole (`visiblePart`).
    const tuck0 = @min(tuck, pane_stack_slide.along(drawn, axis) - 1);
    const to_clip = clipOf(pane_stack_strip.visiblePart(rectOf(sg.to), axis, leads, tuck), client);
    if (to_clip.right <= to_clip.left or to_clip.bottom <= to_clip.top) return false;

    if (view.strip_face == null) {
        view.strip_face = StripFace.create(self.app.core_app.alloc, h, self.app.hinstance) catch |err| {
            log.warn("strip face create failed err={}", .{err});
            return false;
        };
    }
    const f = view.strip_face.?;
    var from: comp_tree.FacePose = .{ .opacity = 0 };
    if (f.decl) |d| if (f.still != null and f.on_visual) {
        // Unchanged landing: the declared glide runs on.
        if (d.to.clip.left == to_clip.left and d.to.clip.top == to_clip.top and
            d.to.clip.right == to_clip.right and d.to.clip.bottom == to_clip.bottom) return true;
        from = d.reached(now);
    };
    if (f.decl == null or f.still == null or !f.on_visual) {
        from.clip = clipOf(pane_stack_strip.visiblePart(rectOf(drawn), axis, leads, tuck0), client);
    }
    if (from.clip.right <= from.clip.left or from.clip.bottom <= from.clip.top) return false;
    from.opacity = 0;
    var to: comp_tree.FacePose = .{ .clip = to_clip, .opacity = 0 };
    // Nothing is carried: the content layer is empty, and placed with the
    // clip so no offset moves.
    from.content_x = from.clip.left;
    from.content_y = from.clip.top;
    to.content_x = from.clip.left;
    to.content_y = from.clip.top;

    // The name's picture: the strip's visible part as the glide starts, laid
    // out as the desk lays the name out over it; it rides the part's centre.
    const nw: i32 = @intFromFloat(@round(from.clip.right - from.clip.left));
    const nh: i32 = @intFromFloat(@round(from.clip.bottom - from.clip.top));
    if (nw <= 0 or nh <= 0) return false;
    const pw: f32 = @floatFromInt(nw);
    const ph: f32 = @floatFromInt(nh);
    const n0 = strip_face.nameOffset(axis, from.clip.left, from.clip.top, from.clip.right, from.clip.bottom, pw, ph);
    const n1 = strip_face.nameOffset(axis, to.clip.left, to.clip.top, to.clip.right, to.clip.bottom, pw, ph);
    from.name_x = n0.x;
    from.name_y = n0.y;
    to.name_x = n1.x;
    to.name_y = n1.y;

    const dist = comp_tree.FacePose.distance(from, to);
    const tau_s = slide.tau_ms / 1000.0;
    var segs: [comp_overlay.follower_segments]comp_overlay.Cubic = undefined;
    const span_s = comp_overlay.fitFollower(dist, tau_s, pane_stack_slide.snap_px, &segs);
    if (span_s <= 0) return false;
    const decl: strip_face.FaceDecl = .{ .t0 = now, .from = from, .to = to, .dist = dist, .tau_s = tau_s };

    // The band over both tabs whole and everything between: the glass over
    // the desk is the desk's pixel where it stands.
    const band: w32.RECT = .{
        .left = @max(@min(drawn.left, sg.to.left), client.left),
        .top = @max(@min(drawn.top, sg.to.top), client.top),
        .right = @min(@max(drawn.right, sg.to.right), client.right),
        .bottom = @min(@max(drawn.bottom, sg.to.bottom), client.bottom),
    };
    const bw = band.right - band.left;
    const bh = band.bottom - band.top;
    if (bw <= 0 or bh <= 0) return false;
    const alloc = self.app.core_app.alloc;
    const band_px = alloc.alloc(u32, @as(usize, @intCast(bw)) * @as(usize, @intCast(bh))) catch return false;
    defer alloc.free(band_px);
    const bg = self.stripBackground();
    const hovered = if (self.strip_hover) |hv| hv == view else false;
    const strip_rgb = self.stripFace(bg, hovered);
    {
        const fr: strip_face.Frame = .{ .pixels = band_px, .stride = @intCast(bw), .w = @intCast(bw), .h = @intCast(bh) };
        if (self.glassDesk()) |g| {
            const lut = pane_stack_strip.GlassLut.init(.{ .bg = bg, .sheet = .{} });
            strip_face.fillGlass(fr, .{
                .pixels = g.desk.pixels,
                .w = g.desk.w,
                .h = g.desk.h,
                .x = band.left - g.area.left,
                .y = band.top - g.area.top,
            }, &lut, null);
        } else strip_face.fillSolid(fr, strip_rgb, null);
        strip_face.finish(fr, null, 0);
    }

    // The name: white on black in the face's DIB, then ink at that coverage.
    var name_pic: ?chrome_comp.FacePic = null;
    if (f.begin(nw, nh, nw, nh)) |pt| {
        for (0..pt.frame.h) |y| @memset(pt.frame.row(y), 0);
        if (self.stripLabelFont(horiz)) |font| {
            const old_mode = w32.SetBkMode(pt.dc, w32.TRANSPARENT);
            defer _ = w32.SetBkMode(pt.dc, old_mode);
            self.paintStripLabel(pt.dc, view, .{ .left = 0, .top = 0, .right = nw, .bottom = nh }, axis, font, .{ .r = 255, .g = 255, .b = 255 });
        }
        _ = w32.GdiFlush();
        const ink = pane_stack_strip.inkRgb(strip_rgb, color_math.isLight(bg), hovered);
        for (0..pt.frame.h) |y| strip_face.inkFromCoverage(pt.frame.row(y), ink);
        // Its close button rides the face with the name (T4538).
        strip_close.layFace(self, view, pt.frame.pixels, @intCast(pt.frame.stride), nw, nh, axis, strip_rgb);
        name_pic = .{ .px = pt.frame.pixels, .stride = @intCast(pt.frame.stride), .w = nw, .h = nh };
    }

    const ok = f.declareVisual(&self.chrome_host, .{
        .band = .{ .px = band_px, .stride = bw, .w = bw, .h = bh },
        .band_x = band.left,
        .band_y = band.top,
        .name = name_pic,
        .content = .{ .px = &.{}, .stride = 0, .w = 0, .h = 0 },
        .from = from,
        .to = to,
        .curve = &segs,
        .span_s = span_s,
    }, decl, false);
    if (!ok) return false;
    // What the desk goes on painting: the tab as it is drawn now and as it
    // lands, both - inside the face wherever the follower has it.
    f.still = .{
        .left = @max(drawn.left, sg.to.left),
        .top = @max(drawn.top, sg.to.top),
        .right = @min(drawn.right, sg.to.right),
        .bottom = @min(drawn.bottom, sg.to.bottom),
    };
    // The acceptance oracle (comp-glide-hold-onscreen.ps1's strip arm).
    log.debug("stack strip face declared clip_left={d:.0}->{d:.0} clip_right={d:.0}->{d:.0} still={d},{d},{d},{d}", .{
        from.clip.left, to.clip.left, from.clip.right, to.clip.right,
        f.still.?.left, f.still.?.top, f.still.?.right, f.still.?.bottom,
    });
    return true;
}

/// The `strip face handover` oracle line (T2301): where a folding card's
/// face lands its name and band against where the strip at rest paints them,
/// so the handover can be checked off the input desktop. The name lands with
/// its picture (`nw` x `nh`) at `nx`, `ny`; the band lands on `to_box`. The
/// strip at rest is its laid tab, its name over the part of it that shows.
pub fn logStripHandover(self: *Window, id: pane_stack_grid.Id, axis: pane_stack_layout.Direction, nx: f32, ny: f32, nw: i32, nh: i32, to_box: anytype) void {
    var g = self.stackGrid() orelse return;
    defer g.deinit();
    const p = g.placement(id) orelse return;
    const t = p.tab orelse return;
    const tab: pane_stack_strip.Rect = .{ .left = t.left, .top = t.top, .right = t.right, .bottom = t.bottom };
    const rest = pane_stack_strip.visiblePart(tab, p.tab_axis orelse axis, p.strip_leads orelse true, p.strip_tuck);
    const px: i32 = @intFromFloat(@round(nx));
    const py: i32 = @intFromFloat(@round(ny));
    const gap = strip_face.handoverGap(axis, .{ .left = px, .top = py, .right = px + nw, .bottom = py + nh }, rest, self.scale);
    const bl: i32 = @intFromFloat(@round(to_box.l));
    const bt: i32 = @intFromFloat(@round(to_box.t));
    const br: i32 = @intFromFloat(@round(to_box.r));
    const bb: i32 = @intFromFloat(@round(to_box.b));
    log.info("strip face handover axis={s} style={s} name_dx={d} name_dy={d} band_dl={d} band_dt={d} band_dr={d} band_db={d}", .{
        @tagName(axis),                     @tagName(self.paneStyle()), gap.dx,          gap.dy,
        bl - tab.left,                      bt - tab.top,               br - tab.right, bb - tab.bottom,
    });
}

/// Where the desk paints tucked card `id`'s strip (T2825): `shownStripTab`,
/// or - while the strip moves on a face declared to the compositor
/// (`declareMovingStrip`) - only the part it covers at both ends of the
/// glide, so the desk stands still on the tick; `faced` then says the face
/// carries its name. Null for a card with no strip.
pub fn deskStripTab(self: *Window, id: pane_stack_grid.Id, p: pane_stack_grid.Placement) ?struct { tab: pane_stack_grid.PxRect, faced: bool } {
    const t = self.shownStripTab(id, p) orelse return null;
    const slide = if (self.stack_slide) |*s| s else return .{ .tab = t, .faced = false };
    if (slide.movingStrip(id) == null) return .{ .tab = t, .faced = false };
    const view: *PaneView = @ptrFromInt(id);
    const f = view.strip_face orelse return .{ .tab = t, .faced = false };
    if (!f.on_visual) return .{ .tab = t, .faced = false };
    const s = f.still orelse return .{ .tab = t, .faced = false };
    return .{ .tab = .{ .left = s.left, .top = s.top, .right = @max(s.left, s.right), .bottom = @max(s.top, s.bottom) }, .faced = true };
}

/// After a face commit (stepped or declared): the live pane under a face
/// carrying it goes, and the carried content's oracle lines. `carried`: the
/// face carries the card's frame; `face_was_up`: it was up before this pass.
pub fn stripFaceCarriedTail(
    self: *Window,
    view: *PaneView,
    h: w32.HWND,
    f: *StripFace,
    live: bool,
    carried: bool,
    face_was_up: bool,
    opening: bool,
    content_alpha: u8,
    card: pane_stack_grid.PxRect,
    axis: pane_stack_layout.Direction,
) void {
    _ = self;
    f.carrying = carried and f.shown;
    // The face is up carrying the card, so the live pane under it goes -
    // after, never before, so no frame shows the desk where the card is. A
    // face this pass first showed is on screen only after the next
    // composition (T2485 A1): hiding the pane at once left one frame with
    // neither, an empty card at every fold's start. Waiting that composition
    // out here (DwmFlush) cost the pass 7-13 ms, a dropped frame and a jump
    // at every fold (T2485 D10). So the pane stays up under the face for this
    // pass, and the next pass's placement batch hides it (`placeGrid` hides a
    // card its face carries) in the same frame as its neighbours' moves.
    if (carried and live and f.shown and face_was_up) {
        _ = w32.SetWindowPos(h, null, 0, 0, 0, 0, w32.SWP_NOZORDER | w32.SWP_NOACTIVATE |
            w32.SWP_NOMOVE | w32.SWP_NOSIZE | w32.SWP_HIDEWINDOW);
        view.setVisible(false);
    }
    // The acceptance oracle (stack-fold-slide.ps1 F1/F8/F10/F16): how strong
    // the carried content is, and where its card is drawn.
    // Opening (T2458, F17): the same, plus whether the frame has landed yet
    // and how often the pane was resized since it stood at its new size.
    if (opening) log.debug("stack unfold carried content_alpha={d} card={d},{d} live={d} frame={d} resizes={d}", .{
        content_alpha,
        card.left,
        if (axis == .horizontal) card.width() else card.height(),
        @intFromBool(w32.GetWindowLongW(h, w32.GWL_STYLE) & w32.WS_VISIBLE_STYLE != 0),
        @intFromBool(carried),
        view.resizeCount() -% view.glide_resizes_at,
    }) else if (carried) log.debug("stack fold carried content_alpha={d} card={d},{d} live={d}", .{
        content_alpha,
        card.left,
        if (axis == .horizontal) card.width() else card.height(),
        @intFromBool(w32.GetWindowLongW(h, w32.GWL_STYLE) & w32.WS_VISIBLE_STYLE != 0),
    });
}

test "T3477: a strip face's clip is the whole face with no region, and the cut card's straight box with one" {
    const testing = std.testing;
    // Neither path reads the view: only a region box that is the whole card
    // asks the pane for its corner radius.
    const view: *PaneView = @ptrFromInt(@alignOf(PaneView));
    const bare = faceClip(view, null, 120, 30);
    try testing.expectEqual(comp_tree.Clip{ .right = 120, .bottom = 30 }, bare);
    // A card inset at the left and running past the face's right edge:
    // clipped to the face, straight-cornered.
    const rgn = w32.CreateRectRgn(10, 0, 140, 30) orelse return error.SkipZigTest;
    defer _ = w32.DeleteObject(rgn);
    const cut = faceClip(view, rgn, 120, 30);
    try testing.expectEqual(comp_tree.Clip{ .left = 10, .top = 0, .right = 120, .bottom = 30 }, cut);
    try testing.expect(!cut.rounded());
}
