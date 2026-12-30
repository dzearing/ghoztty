const PaneSidebar = @import("PaneSidebar.zig");

const std = @import("std");
const builtin = @import("builtin");
const build_config = @import("../../build_config.zig");
const w32 = @import("win32.zig");
const brush_cache = @import("brush_cache.zig");
const clipboard_open = @import("clipboard_open.zig");
const FrameClock = @import("FrameClock.zig");
const frame_clock = @import("frame_clock.zig");
const pane_sidebar = @import("pane_sidebar.zig");
const outline = @import("pane_sidebar_outline.zig");
const IpcHandlers = @import("IpcHandlers.zig");
const tips = @import("pane_sidebar_tips.zig");
const sidebar_prefs = @import("pane_sidebar_prefs.zig");
const configpkg = @import("../../config.zig");
const shared_mod = @import("pane_sidebar_shared.zig");
const row_menu = @import("pane_sidebar_menu.zig");
const add_rules = @import("pane_sidebar_add.zig");
const rename_rules = @import("pane_sidebar_rename.zig");
const search_field = @import("pane_sidebar_search.zig");
const scroll_mod = @import("pane_sidebar_scroll.zig");
const motion = @import("pane_sidebar_motion.zig");
const child_comp = @import("child_comp.zig");
const sheen_comp = @import("pane_sidebar_sheen_comp.zig");
const sheen_layers = @import("pane_sidebar_sheen_layers.zig");
const reorder_comp = @import("pane_sidebar_reorder_comp.zig");
const comp_overlay = @import("../../renderer/comp_overlay.zig");
const reorder = @import("pane_sidebar_reorder.zig");
const pane_sidebar_order = @import("pane_sidebar_order.zig");
const window_order = @import("pane_sidebar_window_order.zig");
const cross_drop = @import("pane_sidebar_cross_drop.zig");
const transition = @import("pane_sidebar_transition.zig");
const xf = @import("pane_sidebar_xfade.zig");
const list_comp = @import("pane_sidebar_transition_comp.zig");
const Dib32 = @import("dib32.zig");
const rim_cache_mod = @import("pane_sidebar_rim_cache.zig");
const card_surface = @import("pane_sidebar_card_surface.zig");
const desk_palette = @import("desk_palette.zig");
const chrome_comp = @import("chrome_comp.zig");
const App = @import("App.zig");
const toc = @import("viewer_toc_layout.zig");
const color_math = @import("color_math.zig");
const pane_hue = @import("pane_hue.zig");
const chrome_theme = @import("chrome_theme.zig");
const system_colors = @import("system_colors.zig");
const tooltip_window = @import("tooltip_window.zig");
const banner_card = @import("banner_card.zig");
const type_ramp = @import("type_ramp.zig");
const list_selection = @import("list_selection.zig");
const icon_button = @import("icon_button.zig");
const icon_button_paint = @import("icon_button_paint.zig");
const pane_elevation = @import("pane_elevation.zig");
const pane_drop = @import("pane_drop.zig");
const drop_highlight = @import("drop_highlight.zig");
const PaneView = @import("PaneView.zig");
const Window = @import("Window.zig");
const PaneDesk = @import("PaneDesk.zig");
const gutter_bar = @import("gutter_bar.zig");
const gutter_bar_dc = @import("gutter_bar_dc.zig");
const sidebar_symbol = @import("sidebar_symbol.zig");
const sidebar_symbol_dc = @import("sidebar_symbol_dc.zig");
const dashed_well_dc = @import("dashed_well_dc.zig");
const busy_light = @import("busy_light.zig");
const pane_roster = @import("pane_roster.zig");

const Allocator = PaneSidebar.Allocator;
const Group = PaneSidebar.Group;
const anyWorking = PaneSidebar.anyWorking;
const countTerms = PaneSidebar.countTerms;
const groupName = PaneSidebar.groupName;
const isWorking = PaneSidebar.isWorking;
const log = PaneSidebar.log;
const ownLabel = PaneSidebar.ownLabel;
const paneMatches = PaneSidebar.paneMatches;
const projectKey = PaneSidebar.projectKey;
const projectWindowCount = PaneSidebar.projectWindowCount;
const tabKey = PaneSidebar.tabKey;
const ungrouped_key = PaneSidebar.ungrouped_key;

// -------------------------------------------------------------------------
// State pushed by the window
// -------------------------------------------------------------------------

/// Place the column at `rect` (window client coordinates) in `mode`, hiding
/// it when there is nothing to show.
pub fn place(self: *PaneSidebar, target: w32.RECT, mode: pane_sidebar.Mode, scale: f32) void {
    const changed = mode != self.mode or scale != self.scale;
    // Collapsing or expanding glides (T2291): picture the column as it is
    // shown, before the mode it paints in changes.
    const flipping = changed and scale == self.scale and
        self.mode != .hidden and mode != .hidden;
    const leaving: ?xf.Column = if (flipping) self.snapshotColumn() else null;
    if (changed and !flipping) self.dropColumn();
    self.mode = mode;
    self.scale = scale;
    var rect = target;
    if (leaving) |c| {
        self.startColumn(c, rect.right - rect.left);
        // Handed to the compositor now, in the pass that declared the grid's
        // leading card (T2872): its commit is still open, so the card's edge
        // and the grid go up in ONE commit and start moving in one frame.
        // Declared on the grid's first step instead, the column's face came
        // up two frames after the grid had started. Later when the leading
        // card is not declared yet.
        if (self.column) |*nc| if (nc.following and !nc.declare_tried and self.window.paneSidebarFollowT0() != null) {
            nc.declare_tried = true;
            var cr: w32.RECT = undefined;
            if (w32.GetClientRect(self.hwnd, &cr) != 0) _ = self.declareColumn(nc, cr.right - cr.left, null);
        };
    }
    // The leading card's commit waited for this (T2872): both go up now.
    self.window.releaseColumnCommitHold();
    if (self.column) |*c| {
        // Placed again mid-glide (a layout pass, a window resize): it goes to
        // the width the window gives it now, from where it is drawn.
        // Declared (T2827), the compositor's glide goes somewhere else now:
        // declared again toward it (T2856) - a followed edge from where the
        // compositor has it, a glide on its own clock on what is left of its
        // ease - or, when that cannot be, back to steps from the width the
        // grid's edge gives it.
        const new_to = rect.right - rect.left;
        if (c.declared and c.to_w != new_to) {
            const was = c.to_w;
            const at = self.reachedWidth(c);
            c.declared = false;
            c.to_w = new_to;
            var redeclared = false;
            if (c.h == rect.bottom - rect.top) {
                var held: w32.RECT = undefined;
                const cur_w = if (w32.GetClientRect(self.hwnd, &held) != 0) held.right - held.left else c.hold_w;
                redeclared = self.declareColumn(c, cur_w, at);
            }
            if (redeclared) {
                log.info("pane sidebar column redeclared: its landing moved {d} -> {d} from={d}", .{ was, new_to, at });
            } else {
                self.window.dropSidebarColumn();
                log.info("pane sidebar column undeclared: its landing moved {d} -> {d}", .{ was, new_to });
            }
        }
        c.to_w = new_to;
        if (c.h != rect.bottom - rect.top) {
            self.dropColumn();
        } else rect.right = rect.left + self.columnWidth(c);
    }
    // T1877: a field that is no longer on screen gives the caret back, and a
    // query filters the panel but never the rail - a mode change re-asks.
    if (self.search_focus and !self.searchShown()) self.releaseSearchFocus();
    // T2339: a rename field lives in the panel's rows; the rail has none.
    if (self.rename != null and mode != .expanded) self.endRename(false, "collapsed");
    if (changed and !self.search.isEmpty()) self.refresh();
    if (mode == .hidden or rect.right <= rect.left or rect.bottom <= rect.top) {
        _ = w32.ShowWindow(self.hwnd, w32.SW_HIDE);
        return;
    }
    var cur: w32.RECT = undefined;
    const moved = blk: {
        if (w32.GetWindowRect(self.hwnd, &cur) == 0) break :blk true;
        var tl = w32.POINT{ .x = cur.left, .y = cur.top };
        const parent = w32.GetParent(self.hwnd) orelse break :blk true;
        _ = w32.ScreenToClient(parent, &tl);
        break :blk tl.x != rect.left or tl.y != rect.top or
            cur.right - cur.left != rect.right - rect.left or
            cur.bottom - cur.top != rect.bottom - rect.top;
    };
    if (moved or w32.IsWindowVisible(self.hwnd) == 0) {
        _ = w32.SetWindowPos(
            self.hwnd,
            null,
            rect.left,
            rect.top,
            rect.right - rect.left,
            rect.bottom - rect.top,
            w32.SWP_NOZORDER | w32.SWP_NOACTIVATE | w32.SWP_SHOWWINDOW,
        );
    }
    self.syncCompFill();
    // A new shape (the rail expanded into the panel, or back) shows the
    // selected row in it (T1878).
    if (changed) if (self.selectedIndex()) |i| self.revealItem(i);
    // ...unless the all-windows list was scrolled somewhere in this layout:
    // a list that appears takes that up (T2336).
    if (changed) self.takeScroll();
    // Reaching up beside the tab strip, or no longer (T1900), moves every
    // row by the strip's height inside a column that may not have resized.
    const reach = self.window.paneSidebarReachPx();
    const reached = reach != self.reach;
    self.reach = reach;
    if (changed or reached) _ = w32.InvalidateRect(self.hwnd, null, 0);
    // A width change can cross the narrow-window line, which turns the
    // rail's toggle on or off (T2289): repaint it and re-set its tip.
    const can = self.window.paneSidebarCanExpand();
    const can_changed = can != self.can_expand;
    self.can_expand = can;
    if (can_changed and !changed and !reached) _ = w32.InvalidateRect(self.hwnd, null, 0);
    if (moved or changed or can_changed) self.syncTips();
    if (changed or can_changed) self.logOutline();
}

/// Repaint the column: what it paints over changed (the window's desk,
/// T1850) though nothing on the list did.
pub fn repaint(self: *PaneSidebar) void {
    self.columnStale();
    _ = w32.InvalidateRect(self.hwnd, null, 0);
}

/// What a running glide shows, or shows over, changed: its kept frames are
/// drawn afresh on the next frame (T2403).
pub fn columnStale(self: *PaneSidebar) void {
    if (self.column) |*c| c.dropFrames();
}

/// The window just painted desk generation `gen`. A new one (a resize - the
/// gradient spans the whole width, so even one that leaves this column the
/// same size moves its colours - or a new variant) needs this column's slice
/// repainted, or the column and the grid's margin meet at a seam.
pub fn deskPainted(self: *PaneSidebar, gen: u32) void {
    if (self.last_desk_gen == gen) return;
    self.last_desk_gen = gen;
    self.repaint();
}

/// Re-read the roster: this window's active tab, or - in the all-windows
/// scope - every tab of every window. Cheap when nothing it shows has
/// changed; repaints only when something did.
pub fn refresh(self: *PaneSidebar) void {
    self.refreshes +%= 1;
    PaneSidebar.refreshes_all +%= 1;
    self.roster_stale = false;
    if (self.all_windows) return self.refreshAll();
    const win = self.window;
    if (win.tab_count == 0) {
        if (self.entries.items.len != 0 or self.groups.items.len != 0) {
            self.clearAll();
            self.signature = 0;
            _ = w32.InvalidateRect(self.hwnd, null, 0);
        }
        return;
    }
    const tree = win.tab_trees[win.active_tab];
    const active = win.tab_active_pane[win.active_tab];
    var views: [pane_sidebar.max_items]*PaneView = undefined;
    var order_buf: [pane_sidebar_order.max_ids][]const u8 = undefined;
    const n = pane_sidebar.rosterOrdered(tree, win.paneSidebarOrder(&order_buf), &views);

    // This window's header holds the list (T2324, Mac e94a9737e): its name
    // and its fold are part of what the roster shows. The fold defaults open
    // (`shared_mod.folded`), keyed on the tab shown now.
    const key = tabKey(win, win.active_tab);
    var name_buf: [name_cap]u8 = undefined;
    const name = groupName(win, win.active_tab, &name_buf);
    const folded = self.groupFolded(key, false);
    // ...and a `<project>: <name>` window's list is under its group's header
    // (T2350, Mac 32bc9a6b5): the group's window count and its fold - one
    // fold for every list - are part of it too.
    const split = outline.splitWindowTitle(name);
    const project_key: u64 = if (split) |sp| projectKey(sp.project) else 0;
    const project_size: usize = if (split) |sp| projectWindowCount(win.app, sp.project) else 0;
    const project_folded = split != null and self.folded_projects.contains(project_key);

    var h = std.hash.Wyhash.init(0);
    h.update("one");
    h.update(std.mem.asBytes(&n));
    for (views[0..n]) |v| hashView(&h, v, v == active);
    h.update(name);
    h.update(std.mem.asBytes(&key));
    const fo: u8 = @intFromBool(folded);
    h.update(std.mem.asBytes(&fo));
    h.update(std.mem.asBytes(&project_size));
    const pf: u8 = @intFromBool(project_folded);
    h.update(std.mem.asBytes(&pf));
    const sig = h.final();
    if (sig == self.signature) return;
    self.signature = sig;
    self.clearAll();
    self.appendGroup(.{
        .window = win,
        .tab = win.active_tab,
        .key = key,
        .wkey = window_order.windowKey(&win.tab_uuid[win.active_tab]),
        .pkey = if (split) |sp| window_order.projectKey(sp.project) else .{},
        .label = &.{},
        .project = &.{},
        .project_key = project_key,
        .project_size = project_size,
        .panes = n,
        .own = true,
        .tabbed = win.tab_count > 1,
        // Every row's busy is in the signature already (`hashView`).
        .busy = anyWorking(views[0..n], std.time.milliTimestamp()),
    }, ownLabel(name), if (split) |sp| sp.project else null);
    self.appendEntries(views[0..n], win, win.active_tab, 0, true, active);
    self.rosterChanged();
}

/// What a row shows about `v`, into the roster's signature.
pub fn hashView(h: *std.hash.Wyhash, v: *PaneView, selected: bool) void {
    h.update(std.mem.asBytes(&v));
    h.update(std.mem.asBytes(&v.stash_seq));
    const sel: u8 = @intFromBool(selected);
    h.update(std.mem.asBytes(&sel));
    if (v.title()) |t| h.update(t);
    h.update("\x00");
    switch (v.kind) {
        .terminal => |s| {
            h.update(std.mem.asBytes(&s.activity_state));
            const working: u8 = @intFromBool(isWorking(v, std.time.milliTimestamp()));
            h.update(std.mem.asBytes(&working));
            h.update(std.mem.asBytes(&s.bell));
            if (s.banner_text) |b| h.update(b);
            h.update("\x00");
            if (s.pwd) |p| h.update(p);
        },
        .viewer => |vp| {
            h.update(std.mem.asBytes(&vp.mode));
            if (vp.location) |l| h.update(l);
        },
    }
    h.update("\x01");
}

/// The roster changed: repaint and re-sync the tips.
pub fn rosterChanged(self: *PaneSidebar) void {
    // The item being renamed went away (its pane or window closed): there
    // is nothing left to name.
    if (self.rename != null and !self.renameTargetLive()) self.endRename(false, "gone");
    self.columnStale();
    self.revealSelected();
    // The rows moved under the pointer: the hovered index may name another
    // pane now.
    self.syncHoverTint();
    _ = w32.InvalidateRect(self.hwnd, null, 0);
    self.logOutline();
    self.logMarks();
    self.logText();
    self.syncTips();
}

/// Where the outline put everything, in the column's client coordinates -
/// once per roster or mode change, all-windows scope only. A background
/// desktop cannot be photographed row by row, so the acceptance script
/// clicks from this: heads (`W`indow / `P`roject + group), shown items
/// (group, `g`rid / `s`tashed), the hairline count and the scope toggle.
///
/// The single-window roster logs the same shape as `pane sidebar rows ...`
/// (T1845), with each item's pane id after a `#`, so the row-actions script
/// can right-click and Alt-click the row of the pane it means. Both lines
/// name the collapse/expand toggle's center and whether it can expand
/// (T2289), so a script clicks it
/// rather than re-deriving where it sits.
pub fn logOutline(self: *PaneSidebar) void {
    if (self.mode == .hidden) return;
    if (!self.all_windows) return self.logRows();
    // Laid out either way: the pass clamps the scroll offset.
    const l = self.currentLayout();
    if (!geometryLogOn()) return;
    var buf: [4096]u8 = undefined;
    var fbs = std.io.fixedBufferStream(&buf);
    const w = fbs.writer();
    w.print("mode={s} heads=", .{@tagName(l.mode)}) catch {};
    for (l.heads[0..l.head_count]) |hd| {
        // The Ungrouped header (T2524) as `U`.
        const k: u8 = if (self.isUngroupedHead(hd)) 'U' else if (hd.kind == .project) 'P' else 'W';
        w.print("{c}{d}@{d},{d};", .{ k, hd.index, hd.rect.centerX(), hd.rect.centerY() }) catch break;
    }
    w.writeAll(" items=") catch {};
    for (self.entries.items[0..@min(l.count, self.entries.items.len)], 0..) |e, i| {
        if (!l.shown(i)) continue;
        const sec: u8 = if (e.section == .stashed) 's' else 'g';
        w.print("g{d}{c}@{d},{d};", .{ e.group, sec, l.items[i].centerX(), l.items[i].centerY() }) catch break;
    }
    const rules = l.rule_count + @intFromBool(l.section_rule != null);
    w.print(" rules={d}", .{rules}) catch {};
    logScope(w, &l);
    // The rail of windows (T2445): how many of the items above are window
    // tiles, and which of them is drawn selected.
    var wt: usize = 0;
    var wsel: ?u16 = null;
    var wown: ?u16 = null;
    var wbusy: usize = 0;
    for (0..@min(l.count, self.entries.items.len)) |i| if (l.windowTile(i)) {
        wt += 1;
        if (self.tileGroup(i)) |g| {
            if (self.windowTileSelected(g)) wsel = self.entries.items[i].group;
            // T2449: this window's own tile, the one a drop never joins.
            if (g.own) wown = self.entries.items[i].group;
            // T2447: tiles sheening with their window's busy rolled up.
            if (g.busy) wbusy += 1;
        }
    };
    if (wsel) |g| {
        w.print(" wtiles={d} wsel=g{d}", .{ wt, g }) catch {};
    } else w.print(" wtiles={d} wsel=-", .{wt}) catch {};
    if (wown) |g| w.print(" wown=g{d}", .{g}) catch {};
    w.print(" wbusy={d}", .{wbusy}) catch {};
    self.logToggle(w, &l);
    // The search field (T1877): where to click it, and whether the "No
    // matching panes" note is up.
    if (l.search.width() > 0) {
        w.print(" search={d},{d} nomatch={d}", .{ l.search.centerX(), l.search.centerY(), @intFromBool(l.no_match != null) }) catch {};
    }
    logScroll(w, &l);
    // Each head's chevron, in heads order: a click there folds even another
    // window's group, where a click on the name raises it (T1924).
    w.writeAll(" chev=") catch {};
    for (l.heads[0..l.head_count]) |hd| {
        w.print("{d},{d};", .{ hd.chevron.centerX(), hd.chevron.centerY() }) catch break;
    }
    // Each head's hover x (T2298), in heads order.
    w.writeAll(" hx=") catch {};
    for (0..l.head_count) |k| {
        const x = l.headClose(k, self.scale);
        w.print("{d},{d};", .{ x.centerX(), x.centerY() }) catch break;
    }
    // Each head's hover + (T2323), in heads order, and the header's +.
    w.writeAll(" ha=") catch {};
    for (0..l.head_count) |k| {
        const a = l.headAdd(k, self.scale);
        w.print("{d},{d};", .{ a.centerX(), a.centerY() }) catch break;
    }
    w.print(" add={d},{d}", .{ l.add.centerX(), l.add.centerY() }) catch {};
    // The rail's new-window + above every window (T2407), or `-`.
    if (l.rail_add.width() > 0) {
        w.print(" radd={d},{d}", .{ l.rail_add.centerX(), l.rail_add.centerY() }) catch {};
    } else w.writeAll(" radd=-") catch {};
    self.logPencils(w, &l);
    self.logHeadLook(w, &l);
    // The Ungrouped header's window count (T2524), or `-` with none up.
    w.writeAll(" ucount=") catch {};
    for (l.heads[0..l.head_count]) |hd| {
        if (self.isUngroupedHead(hd)) break w.print("{d}", .{self.groups.items[hd.index].project_size}) catch {};
    } else w.writeAll("-") catch {};
    // The drag-only well (T2313): its center, or `-` at rest.
    if (l.drop_slot) |sl| {
        w.print(" tray={d},{d}", .{ sl.centerX(), sl.centerY() }) catch {};
    } else w.writeAll(" tray=-") catch {};
    // Whose sidebar this is (T2449): every window's logs this line, and the
    // rail's tiles are told apart per window.
    w.print(" win={d}", .{if (self.window.hwnd) |h| @intFromPtr(h) else 0}) catch {};
    logGeometry("outline", fbs.getWritten());
}

/// Whether the geometry lines (`pane sidebar outline` / `rows`) are written:
/// always in a Debug build (`builtin.mode`, not `is_debug`, which ReleaseSafe
/// shares while its log level drops debug lines), and in any other only under
/// `GHOZTTY_SIDEBAR_GEOMETRY_LOG` (T4643), so a release-build timing harness
/// can click real rows. Read once; off, the line is never even formatted.
var geometry_log_cache: ?bool = null;
pub fn geometryLogOn() bool {
    if (builtin.mode == .Debug) return true;
    if (geometry_log_cache) |on| return on;
    const on = std.process.hasNonEmptyEnvVarConstant("GHOZTTY_SIDEBAR_GEOMETRY_LOG");
    geometry_log_cache = on;
    return on;
}

/// One geometry line: debug level in a Debug build, as before; info under
/// the release gate, since a release build compiles debug lines out.
fn logGeometry(comptime what: []const u8, text: []const u8) void {
    if (builtin.mode == .Debug) {
        log.debug("pane sidebar " ++ what ++ " {s}", .{text});
    } else {
        log.info("pane sidebar " ++ what ++ " {s}", .{text});
    }
}

/// The collapse/expand toggle on a geometry line (T2289): its center, and
/// whether a click there can expand (`can=0` is the narrow window's dimmed
/// rail button).
pub fn logToggle(self: *const PaneSidebar, w: anytype, l: *const pane_sidebar.Layout) void {
    w.print(" toggle={d},{d} can={d}", .{ l.toggle.centerX(), l.toggle.centerY(), @intFromBool(self.can_expand) }) catch {};
}

/// The all-windows button on a geometry line: its center, or `-` where the
/// expanded header does not offer it (single-window mode, T4554). The rail
/// has no header buttons and keeps its historical `0,0`, which the scripts'
/// line parsers expect.
pub fn logScope(w: anytype, l: *const pane_sidebar.Layout) void {
    if (l.scope.width() > 0 or l.mode != .expanded) {
        w.print(" scope={d},{d}", .{ l.scope.centerX(), l.scope.centerY() }) catch {};
    } else w.writeAll(" scope=-") catch {};
}

/// The scroll state (T1878) at the end of a geometry line: the offset of
/// its range, the viewport's top and bottom, and the pinned head (`-` for
/// none) - so the script can tell a row in view from one scrolled away.
pub fn logScroll(w: anytype, l: *const pane_sidebar.Layout) void {
    w.print(" scroll={d}/{d} view={d},{d} sticky=", .{ l.scroll, l.max_scroll, l.viewport.top, l.viewport.bottom }) catch return;
    if (l.sticky) |k| w.print("{d}", .{k}) catch {} else w.writeAll("-") catch {};
}

/// The rename pencils on a geometry line (T2339): each head's (`hr=`, in
/// heads order) and each shown row's (`ir=`, in the `items=` order, `-` for a
/// row that has none - a viewer's).
pub fn logPencils(self: *const PaneSidebar, w: anytype, l: *const pane_sidebar.Layout) void {
    w.writeAll(" hr=") catch return;
    for (0..l.head_count) |k| {
        const r = l.headRename(k, self.scale);
        w.print("{d},{d};", .{ r.centerX(), r.centerY() }) catch return;
    }
    w.writeAll(" ir=") catch return;
    for (0..@min(l.count, self.entries.items.len)) |i| {
        if (!l.shown(i)) continue;
        const r = l.rowRename(i, self.scale);
        if (r.width() > 0) {
            w.print("{d},{d};", .{ r.centerX(), r.centerY() }) catch return;
        } else w.writeAll("-;") catch return;
    }
}

/// Each head's look on a geometry line (T2340), in heads order: its window
/// icon's center (`hicon=`, `-` on a project head) and whether it is drawn
/// selected (`hsel=`, one digit a head: 0 not, 1 in the accent, 2 the
/// unaccented pill - T2446).
pub fn logHeadLook(self: *const PaneSidebar, w: anytype, l: *const pane_sidebar.Layout) void {
    w.writeAll(" hicon=") catch return;
    for (l.heads[0..l.head_count]) |hd| {
        if (hd.icon.width() > 0) {
            w.print("{d},{d};", .{ hd.icon.centerX(), hd.icon.centerY() }) catch return;
        } else w.writeAll("-;") catch return;
    }
    w.writeAll(" hsel=") catch return;
    for (l.heads[0..l.head_count]) |hd| {
        const sel: pane_sidebar.HeadSelection = if (hd.index < self.groups.items.len) self.headDrawnSelection(hd, self.groups.items[hd.index]) else .none;
        const digit: u8 = switch (sel) {
            .none => '0',
            .accent => '1',
            .unemphasized => '2',
        };
        w.writeByte(digit) catch return;
    }
    // Whether each head sheens with its window's busy (T2447): 1 folded and
    // busy, 0 otherwise.
    w.writeAll(" hbusy=") catch return;
    for (l.heads[0..l.head_count]) |hd| {
        const shows = if (hd.index < self.groups.items.len) blk: {
            const g = self.groups.items[hd.index];
            const folded = if (hd.kind == .project) self.folded_projects.contains(g.project_key) else self.groupFolded(g.key, self.filterActive());
            break :blk pane_sidebar.headShowsBusy(hd.kind, folded, g.busy);
        } else false;
        w.writeByte(if (shows) '1' else '0') catch return;
    }
}

/// How `paintHead` draws header `hd` selected (`pane_sidebar.headSelection`).
pub fn headDrawnSelection(self: *const PaneSidebar, hd: pane_sidebar.Head, g: Group) pane_sidebar.HeadSelection {
    const folded = if (hd.kind == .project) self.folded_projects.contains(g.project_key) else self.groupFolded(g.key, self.filterActive());
    const clicked = self.all_windows and !g.own and self.clicked_window != null and self.clicked_window.? == g.key;
    return pane_sidebar.headSelection(hd.kind, g.own, folded, clicked, self.all_windows);
}

pub fn logRows(self: *PaneSidebar) void {
    const l = self.currentLayout();
    if (!geometryLogOn()) return;
    var buf: [4096]u8 = undefined;
    var fbs = std.io.fixedBufferStream(&buf);
    const w = fbs.writer();
    // This window's header (T2324): the outline line's `W` shape.
    w.print("mode={s} heads=", .{@tagName(l.mode)}) catch {};
    // A grouped window's group header (T2350) logs as the outline's `P`.
    for (l.heads[0..l.head_count]) |hd| {
        // The Ungrouped header (T2524) as `U`.
        const k: u8 = if (self.isUngroupedHead(hd)) 'U' else if (hd.kind == .project) 'P' else 'W';
        w.print("{c}{d}@{d},{d};", .{ k, hd.index, hd.rect.centerX(), hd.rect.centerY() }) catch break;
    }
    w.writeAll(" items=") catch {};
    for (self.entries.items[0..@min(l.count, self.entries.items.len)], 0..) |e, i| {
        if (!l.shown(i)) continue;
        const sec: u8 = if (e.section == .stashed) 's' else 'g';
        w.print("g0{c}@{d},{d}#{s};", .{ sec, l.items[i].centerX(), l.items[i].centerY(), e.pane.paneId() }) catch break;
    }
    const rules = l.rule_count + @intFromBool(l.section_rule != null);
    w.print(" rules={d}", .{rules}) catch {};
    logScope(w, &l);
    w.print(" add={d},{d}", .{ l.add.centerX(), l.add.centerY() }) catch {};
    // The header's chevron, hover x and hover + (panel), and the rail's +
    // in its slot (`-` where there is none).
    // The window's header's, and its group header's as `p...` (T2350).
    for (l.heads[0..l.head_count], 0..) |hd, k| {
        const x = l.headClose(k, self.scale);
        const a = l.headAdd(k, self.scale);
        const r = l.headRename(k, self.scale);
        if (hd.kind == .window) {
            w.print(" chev={d},{d}; hx={d},{d}; ha={d},{d};", .{ hd.chevron.centerX(), hd.chevron.centerY(), x.centerX(), x.centerY(), a.centerX(), a.centerY() }) catch {};
        } else {
            const count = if (hd.index < self.groups.items.len) self.groups.items[hd.index].project_size else 0;
            w.print(" pchev={d},{d}; phx={d},{d}; pha={d},{d}; phr={d},{d}; pcount={d}", .{ hd.chevron.centerX(), hd.chevron.centerY(), x.centerX(), x.centerY(), a.centerX(), a.centerY(), r.centerX(), r.centerY(), count }) catch {};
        }
    }
    self.logPencils(w, &l);
    self.logHeadLook(w, &l);
    if (l.rail_add.width() > 0) {
        w.print(" radd={d},{d}", .{ l.rail_add.centerX(), l.rail_add.centerY() }) catch {};
    } else w.writeAll(" radd=-") catch {};
    self.logToggle(w, &l);
    logScroll(w, &l);
    // The empty tray (T2276): its well's center, or `-` while something is
    // stashed, and whether a STASHED caption is laid out over it (never,
    // since T2313 - the script asserts the 0).
    if (l.drop_slot) |sl| {
        w.print(" tray={d},{d} cap={d} wr={d},{d},{d},{d}", .{ sl.centerX(), sl.centerY(), @intFromBool(l.stashed_caption != null), sl.left, sl.top, sl.right, sl.bottom }) catch {};
    } else w.writeAll(" tray=-") catch {};
    logGeometry("rows", fbs.getWritten());
}

/// The roster's activity marks, logged when the tally moves: how many rows
/// are busy and carry a bell dot (a stashed pane whose bell rang). The
/// acceptance script scores the bell from this line, since a dot is a few
/// pixels on a background desktop. A question has no mark in the sidebar
/// (T2280, Mac 2924ea5cc), so it is not counted.
pub fn logMarks(self: *PaneSidebar) void {
    var tally: [2]usize = .{ 0, 0 };
    for (self.entries.items) |e| {
        if (e.busy) tally[0] += 1;
        if (e.bell and e.section == .stashed) tally[1] += 1;
    }
    if (std.mem.eql(usize, &tally, &self.logged_marks)) return;
    self.logged_marks = tally;
    log.info("pane sidebar marks busy={d} bell={d}", .{ tally[0], tally[1] });
}

/// What each row says - pane id, title and subtitle - logged when it changes,
/// for the acceptance script: text drawn on a background desktop cannot be
/// read back, and the title rule (a banner's title names its pane, T2085) is
/// exactly what it scores.
pub fn logText(self: *PaneSidebar) void {
    var buf: [4096]u8 = undefined;
    var fbs = std.io.fixedBufferStream(&buf);
    const w = fbs.writer();
    for (self.entries.items) |e| {
        var t8: [name_cap]u8 = undefined;
        var s8: [name_cap]u8 = undefined;
        const tn = std.unicode.utf16LeToUtf8(&t8, e.title[0..@min(e.title.len, name_cap / 3)]) catch 0;
        const sn = std.unicode.utf16LeToUtf8(&s8, e.subtitle[0..@min(e.subtitle.len, name_cap / 3)]) catch 0;
        w.print(" #{s} title={s} sub={s};", .{ e.pane.paneId(), t8[0..tn], s8[0..sn] }) catch break;
    }
    const line = fbs.getWritten();
    const h = std.hash.Wyhash.hash(0x74657874, line);
    if (h == self.logged_text) return;
    self.logged_text = h;
    log.debug("pane sidebar text{s}", .{line});
}

pub const TabRef = struct { window: *Window, tab: usize };
pub const name_cap = 768; // a 256-unit tab title as UTF-8

/// Every tab of every window in the all-windows list's order - names, then
/// the user's drag order (`arrangeAll`) - whether or not a sidebar is showing.
/// What `goto_window` walks (T3132; Mac 997b26535 walks "the windows in the
/// pane sidebar's all-windows order"). A Windows tab is the Mac window's
/// counterpart, so each tab is one stop. Returns how many.
pub fn allWindowsOrder(app: *App, out: *[pane_sidebar.max_heads]TabRef) usize {
    const max_heads = pane_sidebar.max_heads;
    var refs: [max_heads]TabRef = undefined;
    var names_buf: [max_heads][name_cap]u8 = undefined;
    var names: [max_heads][]const u8 = undefined;
    var wkey_bufs: [max_heads]window_order.Key = undefined;
    var wkeys: [max_heads][]const u8 = undefined;
    const nref = gatherAll(app, &refs, &names_buf, &names, &wkey_bufs, &wkeys);
    var placed: [max_heads]outline.Placed = undefined;
    const n = arrangeAll(names[0..nref], wkeys[0..nref], &placed);
    for (placed[0..n], 0..) |p, i| out[i] = refs[p.index];
    return n;
}

/// Every tab of every window the all-windows list gathers, with its name
/// and its order key, indexed alike. Returns how many.
pub fn gatherAll(
    app: *App,
    refs: *[pane_sidebar.max_heads]TabRef,
    names_buf: *[pane_sidebar.max_heads][name_cap]u8,
    names: *[pane_sidebar.max_heads][]const u8,
    wkey_bufs: *[pane_sidebar.max_heads]window_order.Key,
    wkeys: *[pane_sidebar.max_heads][]const u8,
) usize {
    // In the order the tabs opened (T3134; Mac 5558742c6), so a name tie
    // in the outline - its last tie-break is this index - goes by it rather
    // than by window and strip position, which a tab drag reorders.
    var found: [pane_sidebar.max_heads]TabRef = undefined;
    var opened: [pane_sidebar.max_heads]u64 = undefined;
    var nf: usize = 0;
    gather: for (app.windows.items) |w| {
        if (w.closing or w.is_quick_terminal) continue;
        for (0..w.tab_count) |t| {
            if (nf == pane_sidebar.max_heads) break :gather;
            found[nf] = .{ .window = w, .tab = t };
            opened[nf] = w.tab_opened[t];
            nf += 1;
        }
    }
    var perm: [pane_sidebar.max_heads]usize = undefined;
    const n = outline.openedOrder(opened[0..nf], &perm);
    for (perm[0..n], 0..) |src, i| {
        const r = found[src];
        refs[i] = r;
        names[i] = groupName(r.window, r.tab, &names_buf[i]);
        wkey_bufs[i] = window_order.windowKey(&r.window.tab_uuid[r.tab]);
        wkeys[i] = wkey_bufs[i].slice();
    }
    return n;
}

/// Name order, then the user's (T2337): the order every window shares.
pub fn arrangeAll(names: []const []const u8, wkeys: []const []const u8, out: *[pane_sidebar.max_heads]outline.Placed) usize {
    var by_name: [pane_sidebar.max_heads]outline.Placed = undefined;
    const n_name = outline.outlineOrder(names, &by_name);
    var worder_buf: [window_order.max_keys][]const u8 = undefined;
    return window_order.arrange(by_name[0..n_name], wkeys, PaneSidebar.shared.windowOrder(&worder_buf), out);
}

/// The all-windows list as it shows now, as an order (T2405; Mac
/// `PaneSidebarWindowGrouping.pinned`): read back over the same windows it
/// lists them exactly so, whatever their names. Taken before a rename the
/// user commits, so the rename moves nothing. Its keys point into its own
/// buffers: fill it in place.
pub const ShownOrder = struct {
    wkeys: [pane_sidebar.max_heads]window_order.Key = undefined,
    pkeys: [pane_sidebar.max_heads]window_order.Key = undefined,
    keys: [pane_sidebar.max_heads * 2][]const u8 = undefined,
    len: usize = 0,

    pub fn take(self: *ShownOrder, app: *App) void {
        var refs: [pane_sidebar.max_heads]TabRef = undefined;
        var names_buf: [pane_sidebar.max_heads][name_cap]u8 = undefined;
        var names: [pane_sidebar.max_heads][]const u8 = undefined;
        var wkeys: [pane_sidebar.max_heads][]const u8 = undefined;
        const n = gatherAll(app, &refs, &names_buf, &names, &self.wkeys, &wkeys);
        var placed: [pane_sidebar.max_heads]outline.Placed = undefined;
        const m = arrangeAll(names[0..n], wkeys[0..n], &placed);
        self.len = window_order.allKeys(placed[0..m], wkeys[0..n], &self.pkeys, &self.keys);
    }

    pub fn slice(self: *const ShownOrder) []const []const u8 {
        return self.keys[0..self.len];
    }
};

/// Store `keys` as the order every window's list shares, and persist it.
pub fn storeWindowOrder(alloc: Allocator, keys: []const []const u8, why: []const u8) void {
    if (!PaneSidebar.shared.setWindowOrder(alloc, keys)) return;
    var saved: [window_order.max_keys][]const u8 = undefined;
    window_order.save(alloc, PaneSidebar.shared.windowOrder(&saved));
    log.info("pane sidebar window order pinned as shown by {s}", .{why});
}

/// Window `w`, just retitled by the user, keeps its place in the
/// all-windows list (T2405; Mac `renameWindowKeepingPlace`): `before`, taken
/// ahead of the rename, becomes the order, except for what the new name asks
/// for (`window_order.renamingWindow`). `tab` is the one renamed; null for
/// a window-wide title, which names every one of its tabs, so a new group
/// goes where the first of them shows.
pub fn keepWindowPlace(app: *App, w: *Window, tab: ?usize, before: *const ShownOrder, why: []const u8) void {
    if (!app.hasWindow(w) or w.tab_count == 0) return;
    const pinned = before.slice();
    var first: usize = 0;
    if (tab) |t| {
        if (t >= w.tab_count) return;
        first = t;
    } else {
        var first_at: usize = std.math.maxInt(usize);
        for (0..w.tab_count) |t| {
            const k = window_order.windowKey(&w.tab_uuid[t]);
            for (pinned, 0..) |p, i| if (i < first_at and std.mem.eql(u8, p, k.slice())) {
                first = t;
                first_at = i;
            };
        }
    }
    var nb: [name_cap]u8 = undefined;
    const project = if (outline.splitWindowTitle(groupName(w, first, &nb))) |s| s.project else null;
    const key = window_order.windowKey(&w.tab_uuid[first]);
    var kb: window_order.Key = .{};
    var out: [window_order.max_keys][]const u8 = undefined;
    const n = window_order.renamingWindow(pinned, key.slice(), project, &kb, &out);
    storeWindowOrder(app.core_app.alloc, out[0..n], why);
}

/// The all-windows roster (T1829): every tab of every window as a group, in
/// outline order (`pane_sidebar_outline.outlineOrder`), each listing its
/// panes the way this window's own roster does.
pub fn refreshAll(self: *PaneSidebar) void {
    const max_heads = pane_sidebar.max_heads;
    var refs: [max_heads]TabRef = undefined;
    var names_buf: [max_heads][name_cap]u8 = undefined;
    var names: [max_heads][]const u8 = undefined;
    var wkey_bufs: [max_heads]window_order.Key = undefined;
    var wkeys: [max_heads][]const u8 = undefined;
    const nref = gatherAll(self.window.app, &refs, &names_buf, &names, &wkey_bufs, &wkeys);
    var all_placed: [max_heads]outline.Placed = undefined;
    const n_all = arrangeAll(names[0..nref], wkeys[0..nref], &all_placed);

    // Searching (T1877): only the panes the query matches, only the windows
    // holding one, and nothing folded - a hit inside a folded group would
    // read as no hit (Mac `allWindows`).
    var q_buf: [search_field.cap * 3]u8 = undefined;
    const query: ?[]const u8 = if (self.filterActive()) self.search.utf8(&q_buf) else null;
    const home = if (query != null) std.process.getEnvVarOwned(self.alloc, "USERPROFILE") catch null else null;
    defer if (home) |hm| self.alloc.free(hm);

    const Span = struct { start: usize, grid: usize, stashed: usize, busy: bool };
    const now_ms = std.time.milliTimestamp();
    var views: [pane_sidebar.max_items]*PaneView = undefined;
    var spans: [max_heads]Span = undefined;
    var placed: [max_heads]outline.Placed = undefined;
    var np: usize = 0;
    var nv: usize = 0;
    var h = std.hash.Wyhash.init(0);
    h.update("all");
    h.update(std.mem.asBytes(&n_all));
    if (query) |q| {
        h.update("search\x00");
        h.update(q);
    }
    for (all_placed[0..n_all]) |p| {
        const r = refs[p.index];
        const own = self.isOwn(r);
        const active = r.window.tab_active_pane[r.tab];
        var order_buf: [pane_sidebar_order.max_ids][]const u8 = undefined;
        const order = r.window.paneSidebarOrder(&order_buf);
        const listed = pane_sidebar.rosterOrdered(r.window.tab_trees[r.tab], order, views[nv..]);
        // The window's busy is all of its panes', a search's misses too
        // (T2447): it is the window's, not the list's.
        const busy = anyWorking(views[nv .. nv + listed], now_ms);
        // Keep the hits, in roster order (the grid, then the stash).
        var got: usize = 0;
        var grid: usize = 0;
        for (views[nv .. nv + listed]) |v| {
            if (query) |q| {
                if (!paneMatches(q, names[p.index], v, home)) continue;
            }
            views[nv + got] = v;
            got += 1;
            if (v.stash_seq == 0) grid += 1;
        }
        if (query != null and got == 0) continue;
        const gi = np;
        placed[gi] = p;
        np += 1;
        spans[gi] = .{ .start = nv, .grid = grid, .stashed = got - grid, .busy = busy };
        const b: u8 = @intFromBool(busy);
        h.update(std.mem.asBytes(&b));
        h.update(std.mem.asBytes(&r.window));
        h.update(std.mem.asBytes(&r.tab));
        h.update(names[p.index]);
        h.update("\x00");
        const o: u8 = @intFromBool(own);
        h.update(std.mem.asBytes(&o));
        const q: u8 = @intFromBool(r.window.tab_count > 1);
        h.update(std.mem.asBytes(&q));
        h.update(std.mem.asBytes(&got));
        for (views[nv .. nv + got]) |v| hashView(&h, v, self.rowSelected(own, v, active));
        nv += got;
    }
    inline for (.{ &self.unfolded, &self.folded_projects }) |set| {
        var fold_acc: u64 = 0;
        var fit = set.keyIterator();
        while (fit.next()) |k| fold_acc ^= k.*;
        h.update(std.mem.asBytes(&fold_acc));
        h.update(std.mem.asBytes(&set.count()));
    }
    self.window_count = n_all;
    const sig = h.final();
    if (sig == self.signature) return;
    self.signature = sig;

    // A press holds an index into the old outline. If membership or order
    // moved, its release must not act on the window now at that index.
    if (self.drag == null and self.item_drag == null) switch (self.pressed) {
        .head, .head_fold, .head_close, .head_add, .head_rename, .item, .item_button, .item_close, .item_rename => {
            var identities_changed = np != self.groups.items.len;
            if (!identities_changed) for (placed[0..np], 0..) |p, gi| {
                const r = refs[p.index];
                const g = &self.groups.items[gi];
                const pkey = if (p.project) |pr| projectKey(pr) else ungrouped_key;
                if (g.key != tabKey(r.window, r.tab) or g.project_key != pkey) {
                    identities_changed = true;
                    break;
                }
            };
            if (identities_changed) self.pressed = .none;
        },
        else => {},
    };

    self.clearAll();
    // Beside a group, the lone windows go under an Ungrouped header (T2524,
    // Mac 7bee055c9): its count is theirs - the ones listed, a search's
    // matches - carried on the first of them, which it names.
    var lones: usize = 0;
    var grouped = false;
    for (placed[0..np]) |p| {
        if (p.project == null) lones += 1 else grouped = true;
    }
    const heads_ungrouped = grouped and lones > 0;
    const ungrouped_folded = query == null and self.folded_projects.contains(ungrouped_key);
    var first_lone = true;
    var specs: [max_heads]outline.GroupSpec = undefined;
    for (placed[0..np], 0..) |p, gi| {
        const r = refs[p.index];
        const own = self.isOwn(r);
        const sp = spans[gi];
        const key = tabKey(r.window, r.tab);
        const project_key: u64 = if (p.project) |pr| projectKey(pr) else ungrouped_key;
        const heads = heads_ungrouped and p.project == null and first_lone;
        if (heads) first_lone = false;
        self.appendGroup(.{
            .window = r.window,
            .tab = r.tab,
            .key = key,
            .wkey = wkey_bufs[p.index],
            .pkey = if (p.project) |pr| window_order.projectKey(pr) else .{},
            .label = &.{},
            .project = &.{},
            .project_key = project_key,
            .project_size = if (heads) lones else if (outline.opensProject(placed[0..np], gi)) outline.projectSize(placed[0..np], gi) else 0,
            .panes = sp.grid + sp.stashed,
            .own = own,
            .tabbed = r.window.tab_count > 1,
            .busy = sp.busy,
        }, p.label, p.project);
        self.appendEntries(views[sp.start .. sp.start + sp.grid + sp.stashed], r.window, r.tab, @intCast(gi), own, r.window.tab_active_pane[r.tab]);
        specs[gi] = .{
            .project = p.project,
            .grid = sp.grid,
            .stashed = sp.stashed,
            .folded = self.groupFolded(key, query != null),
            .project_folded = if (p.project != null)
                query == null and self.folded_projects.contains(project_key)
            else
                heads_ungrouped and ungrouped_folded,
        };
    }
    var lines: [pane_sidebar.max_heads * 5 + pane_sidebar.max_items]pane_sidebar.Line = undefined;
    const nl = outline.buildLines(specs[0..np], &lines);
    self.lines.appendSlice(self.alloc, lines[0..nl]) catch {};
    // The order, for the acceptance script: `project/worktree` or the name.
    if (geometryLogOn()) {
        var ob: [1024]u8 = undefined;
        var ofs = std.io.fixedBufferStream(&ob);
        for (placed[0..np], 0..) |p, gi| {
            const sep: []const u8 = if (gi == 0) "" else "|";
            if (p.project) |pr| {
                ofs.writer().print("{s}{s}/{s}", .{ sep, pr, p.label }) catch break;
            } else ofs.writer().print("{s}{s}", .{ sep, p.label }) catch break;
        }
        const terms = if (query) |q| countTerms(q) else 0;
        var folds: usize = 0;
        for (specs[0..np]) |s| folds += @intFromBool(s.folded);
        var gb: [1200]u8 = undefined;
        const gl = std.fmt.bufPrint(&gb, "groups={d} panes={d} lines={d} search={d} windows={d} folded={d} order={s}", .{ np, nv, nl, terms, n_all, folds, ofs.getWritten() }) catch "";
        logGeometry("all-windows", gl);
    }
    self.rosterChanged();
}
