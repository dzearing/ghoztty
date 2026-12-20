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
const sidebar_refresh = @import("sidebar_refresh.zig");
const sidebar_entries = @import("sidebar_entries.zig");
const sidebar_drop_paint = @import("sidebar_drop_paint.zig");
const sidebar_reorder_motion = @import("sidebar_reorder_motion.zig");
const sidebar_item_drag = @import("sidebar_item_drag.zig");
const sidebar_list_motion = @import("sidebar_list_motion.zig");
const sidebar_column = @import("sidebar_column.zig");
const sidebar_paint_rows = @import("sidebar_paint_rows.zig");
const sidebar_paint_heads = @import("sidebar_paint_heads.zig");
const sidebar_paint_tiles = @import("sidebar_paint_tiles.zig");
const sidebar_hover_tips = @import("sidebar_hover_tips.zig");
const sidebar_search_rename = @import("sidebar_search_rename.zig");
const sidebar_menus = @import("sidebar_menus.zig");
const pane_roster = @import("pane_roster.zig");

const TIMER_ANIM = PaneSidebar.TIMER_ANIM;
const TIMER_COLUMN = PaneSidebar.TIMER_COLUMN;
const TIMER_LEAVE = PaneSidebar.TIMER_LEAVE;
const TIMER_REORDER = PaneSidebar.TIMER_REORDER;
const TIMER_SETTLE = PaneSidebar.TIMER_SETTLE;
const TIMER_XFADE = PaneSidebar.TIMER_XFADE;
const WM_PRESS_PROBE = PaneSidebar.WM_PRESS_PROBE;
const WM_RESYNC_HOVER = PaneSidebar.WM_RESYNC_HOVER;
const altDown = PaneSidebar.altDown;
const debugLeaveDelayMs = PaneSidebar.debugLeaveDelayMs;
const fromHwnd = PaneSidebar.fromHwnd;
const log = PaneSidebar.log;
const setSizeCursor = PaneSidebar.setSizeCursor;
const xOf = PaneSidebar.xOf;
const yOf = PaneSidebar.yOf;

pub fn wndProc(hwnd: w32.HWND, msg: u32, wparam: usize, lparam: isize) callconv(.winapi) isize {
    const self = fromHwnd(hwnd) orelse return w32.DefWindowProcW(hwnd, msg, wparam, lparam);
    switch (msg) {
        w32.WM_ERASEBKGND => return 1,
        WM_RESYNC_HOVER => {
            self.resyncHover(if (wparam != 0) "activate" else "deactivate");
            return 0;
        },
        w32.WM_TIMER => {
            switch (wparam) {
                TIMER_ANIM => self.onMotionTick(),
                TIMER_XFADE => self.onTransitionTick(),
                TIMER_COLUMN => self.onColumnTick(),
                TIMER_REORDER => self.onReorderTick(),
                TIMER_SETTLE => self.onSettleTick(),
                TIMER_LEAVE => {
                    _ = w32.KillTimer(hwnd, TIMER_LEAVE);
                    self.leave_deferred = false;
                    log.info("pane sidebar deferred leave fired", .{});
                    self.onMouseLeave(hwnd);
                },
                else => {},
            }
            return 0;
        },
        w32.WM_PAINT => {
            var ps: w32.PAINTSTRUCT = undefined;
            const hdc = w32.BeginPaint(hwnd, &ps) orelse return 0;
            defer _ = w32.EndPaint(hwnd, &ps);
            var r: w32.RECT = undefined;
            if (w32.GetClientRect(hwnd, &r) != 0) {
                // T2801: the window's own paint, the one that moves the
                // compositor's sheens and drives the motion clock.
                self.paint_live = true;
                defer self.paint_live = false;
                self.paint_full = ps.rcPaint.left <= r.left and ps.rcPaint.top <= r.top and ps.rcPaint.right >= r.right and ps.rcPaint.bottom >= r.bottom;
                const timed = self.scroll_paint_pending;
                self.scroll_paint_pending = false;
                const t0 = if (timed) std.time.Instant.now() catch null else null;
                self.paintBuffered(hdc, r.right - r.left, r.bottom - r.top, ps.rcPaint);
                if (t0) |start| if (std.time.Instant.now()) |end| {
                    const l = self.currentLayout();
                    log.info("pane sidebar scroll paint us={d} full={} mode={s} items={d} offset={d}/{d}", .{
                        end.since(start) / std.time.ns_per_us, self.paint_full, @tagName(l.mode), l.count, l.scroll, l.max_scroll,
                    });
                } else |_| {};
            }
            // A lost device takes the tree with it (T2765); whatever hangs
            // on it comes back on the rebuilt one.
            if (self.comp.checkLost()) self.syncCompFill();
            return 0;
        },
        w32.WM_NCHITTEST => {
            var pt = w32.POINT{ .x = xOf(lparam), .y = yOf(lparam) };
            _ = w32.ScreenToClient(hwnd, &pt);
            // Up beside the tab strip (T1900) the column only draws: the row
            // is the caption's, so a drag there moves the window and a
            // double-click maximizes it, as on the rest of the band.
            if (pt.y < self.window.paneSidebarReachPx()) return w32.HTTRANSPARENT;
            return w32.DefWindowProcW(hwnd, msg, wparam, lparam);
        },
        // A press that will raise ANOTHER window must not first bring this
        // one over it (T2863): the down would activate this window and only
        // the up raise the target.
        w32.WM_MOUSEACTIVATE => {
            if (((@as(usize, @bitCast(lparam)) >> 16) & 0xFFFF) == w32.WM_LBUTTONDOWN) {
                if (self.pressLeavesWindowBehind()) {
                    log.info("pane sidebar press raises another window; this one stays behind", .{});
                    return w32.MA_NOACTIVATE;
                }
            }
            return w32.DefWindowProcW(hwnd, msg, wparam, lparam);
        },
        // Debug builds only: what WM_MOUSEACTIVATE would answer for a press
        // at client (LOWORD, HIWORD) of lparam (T2863). A harness on a
        // background desktop has no cursor to press with, and a posted click
        // never brings the activation message at all.
        WM_PRESS_PROBE => {
            if (comptime !build_config.is_debug) return 0;
            return if (self.pressLeavesWindowBehindAt(xOf(lparam), yOf(lparam))) w32.MA_NOACTIVATE else w32.MA_ACTIVATE;
        },
        // The same column into a caller's DC, so a pixel probe can photograph
        // it synchronously (the TOC card's T835 reason).
        w32.WM_PRINTCLIENT => {
            if (wparam == 0) return 0;
            var r: w32.RECT = undefined;
            if (w32.GetClientRect(hwnd, &r) == 0) return 0;
            const into: w32.HDC = @ptrFromInt(wparam);
            // What the window shows, alpha and all (T1905).
            if (self.translucentOpacity()) |o| {
                if (self.paintPremultiplied(into, r.right - r.left, r.bottom - r.top, r, o)) return 0;
            }
            self.paint(into, r.right - r.left, r.bottom - r.top);
            return 0;
        },
        // The edge's sizer (T1846): over the band, and for the whole drag.
        w32.WM_SETCURSOR => {
            if (self.edge != null) {
                setSizeCursor();
                return 1;
            }
            var pt: w32.POINT = undefined;
            if (w32.GetCursorPos_(&pt) != 0 and w32.ScreenToClient(hwnd, &pt) != 0) {
                // The thumb is a thumb, not the sizer under it (T1878).
                if (self.thumb_drag != null or self.thumbAt(pt.x, pt.y) != null) {
                    _ = w32.SetCursor(w32.LoadCursorW(null, w32.IDC_ARROW));
                    return 1;
                }
                if (self.onEdgeAt(pt.x, pt.y)) {
                    setSizeCursor();
                    return 1;
                }
                // The search field's text takes the text cursor (T1877), and
                // so does a rename field's (T2339).
                if (self.hitAt(pt.x, pt.y) == .search or self.inRenameField(pt.x, pt.y)) {
                    _ = w32.SetCursor(w32.LoadCursorW(null, w32.IDC_IBEAM));
                    return 1;
                }
            }
            return w32.DefWindowProcW(hwnd, msg, wparam, lparam);
        },
        w32.WM_CAPTURECHANGED => {
            // Capture taken away mid-drag (another window, a menu): a cancel.
            if (self.item_drag) |d| if (d.settle == null) self.endItemDrag(false);
            // The capture ends any leave tracking: the next move re-arms it
            // (T2341).
            self.tracking = false;
            self.edgeEnd();
            if (self.thumb_drag != null) {
                self.thumb_drag = null;
                _ = w32.InvalidateRect(hwnd, null, 0);
            }
            return 0;
        },
        // The wheel scrolls the list under the pointer (T1878); always
        // consumed, so it never falls through to the parent window's grid.
        w32.WM_MOUSEWHEEL => {
            const delta: i16 = @bitCast(@as(u16, @truncate(wparam >> 16)));
            self.onWheel(delta);
            return 0;
        },
        w32.WM_MOUSEMOVE => {
            const x = xOf(lparam);
            const y = yOf(lparam);
            if (self.thumb_drag) |d| {
                const l = self.currentLayout();
                self.scrollTo(scroll_mod.dragOffset(&l, y, d.grab, self.scale));
                return 0;
            }
            if (self.edge != null) {
                self.edgeMove(hwnd, x, y);
                return 0;
            }
            // A window or group held: it follows the pointer, and no row
            // under it lights up (T2337, Mac `HoverTrackingView.isHeld`).
            if (self.item_drag) |*d| {
                if (d.settle == null) {
                    d.pointer = y;
                    self.itemRelayout();
                }
                return 0;
            }
            if (self.maybeStartItemDrag(hwnd, x, y)) return 0;
            if (self.maybeStartRowDrag(hwnd, x, y)) return 0;
            // On the edge the pointer means the sizer, not the row under it.
            const on_edge = self.onEdgeAt(x, y);
            self.setHover(if (on_edge) .none else self.hitAt(x, y));
            self.setEdgeHover(on_edge);
            if (!self.tracking) {
                var tme = w32.TRACKMOUSEEVENT{
                    .cbSize = @sizeOf(w32.TRACKMOUSEEVENT),
                    .dwFlags = w32.TME_LEAVE,
                    .hwndTrack = hwnd,
                    .dwHoverTime = 0,
                };
                if (w32.TrackMouseEvent(&tme) != 0) self.tracking = true;
            }
            return 0;
        },
        w32.WM_MOUSELEAVE => {
            self.tracking = false;
            if (comptime builtin.mode == .Debug) {
                // T2797: hold the hover for the film. A second leave while
                // one is deferred keeps the first deadline.
                if (self.leave_deferred) return 0;
                const ms = debugLeaveDelayMs();
                if (ms > 0 and w32.SetTimer(hwnd, TIMER_LEAVE, ms, null) != 0) {
                    self.leave_deferred = true;
                    log.info("pane sidebar leave deferred ms={d}", .{ms});
                    return 0;
                }
            }
            self.onMouseLeave(hwnd);
            return 0;
        },
        w32.WM_LBUTTONDOWN => {
            // Activation is on the up over the same target (the standard
            // button affordance), so a press that slides off does nothing.
            self.press_x = xOf(lparam);
            self.press_y = yOf(lparam);
            // The overlay thumb (T1878) takes the press on its own height,
            // ahead of the resize band it overlaps.
            if (self.thumbAt(self.press_x, self.press_y)) |grab| {
                self.thumb_drag = .{ .grab = grab };
                _ = w32.SetCapture(hwnd);
                _ = w32.InvalidateRect(hwnd, null, 0);
                log.info("pane sidebar thumb drag start surface=rail", .{});
                return 0;
            }
            // A rename field (T2339): a press in it puts the caret down; a
            // press anywhere else keeps the name - then does what it does.
            if (self.rename != null) {
                if (self.inRenameField(self.press_x, self.press_y)) {
                    self.renameClick(self.press_x);
                    return 0;
                }
                self.endRename(true, "click");
            }
            if (self.onEdgeAt(self.press_x, self.press_y)) {
                self.edgeBegin(hwnd, self.press_x, self.press_y);
                return 0;
            }
            self.pressed = self.hitAt(self.press_x, self.press_y);
            // Alt is the click's modifier when it is down at the PRESS (a
            // swap the user started holding Alt is a swap even if Alt comes
            // up first).
            self.press_alt = altDown();
            _ = w32.SetCapture(hwnd);
            _ = w32.InvalidateRect(hwnd, null, 0);
            return 0;
        },
        w32.WM_LBUTTONUP => {
            if (self.thumb_drag != null) {
                // Cleared here as well as on CAPTURECHANGED: a press whose
                // SetCapture did not take never gets that message.
                self.thumb_drag = null;
                _ = w32.InvalidateRect(hwnd, null, 0);
                _ = w32.ReleaseCapture();
                return 0;
            }
            if (self.edge != null) {
                // The release lands where the last move did; ending here
                // rather than only on WM_CAPTURECHANGED keeps the log line
                // ahead of anything the release triggers.
                self.edgeMove(hwnd, xOf(lparam), yOf(lparam));
                self.edgeEnd();
                _ = w32.ReleaseCapture();
                return 0;
            }
            if (self.item_drag) |d| {
                // Let go: it lands (ended before the capture goes, so the
                // CAPTURECHANGED that follows is not read as a cancel).
                if (d.settle == null) {
                    self.item_drag.?.pointer = yOf(lparam);
                    self.itemRelayout();
                    self.endItemDrag(true);
                }
                self.pressed = .none;
                _ = w32.ReleaseCapture();
                return 0;
            }
            _ = w32.ReleaseCapture();
            const hit = self.hitAt(xOf(lparam), yOf(lparam));
            const pressed = self.pressed;
            self.pressed = .none;
            _ = w32.InvalidateRect(hwnd, null, 0);
            const alt = self.press_alt or altDown();
            self.press_alt = false;
            if (std.meta.eql(hit, pressed)) {
                // A click in the search field puts the caret where it landed.
                if (hit == .search) self.search.setCaret(self.searchCaretAt(xOf(lparam)));
                self.activate(hit, alt);
            }
            return 0;
        },
        // The search field's keyboard (T1877).
        w32.WM_SETFOCUS => {
            if (self.rename != null) {
                log.info("pane sidebar rename focus=true", .{});
                self.repaint();
            } else if (self.searchShown()) {
                self.search_focus = true;
                log.info("pane sidebar search focus=true", .{});
                self.repaint();
            }
            return 0;
        },
        w32.WM_KILLFOCUS => {
            // Clicking away keeps the name (Mac: the field resigning).
            if (self.rename != null) self.endRename(true, "focus");
            if (self.search_focus) {
                self.search_focus = false;
                log.info("pane sidebar search focus=false", .{});
                self.repaint();
            }
            return 0;
        },
        w32.WM_KEYDOWN => {
            if (self.rename != null) {
                if (self.renameKey(@intCast(wparam & 0xFFFF), wparam, lparam)) return 0;
                return w32.DefWindowProcW(hwnd, msg, wparam, lparam);
            }
            if (self.searchShown() and self.searchKey(@intCast(wparam & 0xFFFF), wparam, lparam)) return 0;
            return w32.DefWindowProcW(hwnd, msg, wparam, lparam);
        },
        w32.WM_CHAR => {
            const unit: u16 = @truncate(wparam);
            // Return / Escape / Backspace arrive here too, translated from
            // their key: the key handler already acted on them.
            if (unit < 0x20 or unit == 0x7F) return 0;
            if (self.rename) |*r| {
                if (r.field.insert(&.{unit})) self.repaint();
                return 0;
            }
            if (!self.searchShown()) return 0;
            self.searchEdited(self.search.insert(&.{unit}));
            return 0;
        },
        // The row menu opens on the release, the Windows convention (a
        // shell list's context menu does), over the row under the pointer.
        w32.WM_RBUTTONDOWN => return 0,
        w32.WM_RBUTTONUP => {
            const x = xOf(lparam);
            const y = yOf(lparam);
            switch (self.hitAt(x, y)) {
                .item, .item_button, .item_close => |i| self.openRowMenu(hwnd, i, x, y),
                // A window row's menu (T2527); a project header has none.
                .head, .head_fold, .head_close, .head_add, .head_rename => |k| self.openWindowMenu(hwnd, k, x, y),
                else => {},
            }
            return 0;
        },
        else => return w32.DefWindowProcW(hwnd, msg, wparam, lparam),
    }
}
