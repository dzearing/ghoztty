//! The desk's edge under a scene that lags its window (T4511).
//!
//! A window with no redirection surface (T2548) has a backstop: one pixel of
//! the terminal background, stretched under everything the window composes.
//! While a window-edge GROW drag runs, DWM sometimes shows the new, wider
//! frame with the previous commit's scene in it: page, cards and desk at the
//! old width. The night films of 2026-12-22 read that frame pixel by pixel:
//! the settled layout, a desk margin, then the 12 px the frame just grew,
//! filled by the backstop - a flat band of terminal background beside the
//! desk's gradient, which is the flicker at the edge the user sees.
//!
//! So while the elevated desk is on the compositor, a column of the desk's
//! own right-edge colours lies over the backstop pixel, as its child: one
//! pixel wide, `rows` tall, stretched across the window and down the desk.
//! A lagging frame then shows the desk a step wider for one frame - the
//! margin it is about to have - instead of a band of another colour. Where
//! the scene is current the column is covered, so it changes nothing else.
//!
//! The flat style's desk is already the terminal background, so it keeps the
//! plain backstop; so does a window with no desk on the compositor.
//! `GHOZTTY_DESK_EDGE_BACKSTOP=0` turns it off, so a night film can score
//! the strip both ways on one build.
//!
//! Vtable slots are from the 10.0.26100 SDK headers (dcomp.h), the same
//! numbers `chrome_comp.zig` uses.
const std = @import("std");
const chrome_comp = @import("chrome_comp.zig");
const pane_floor = @import("pane_floor.zig");

const log = std.log.scoped(.desk_edge_backstop);

const HRESULT = std.os.windows.HRESULT;
const Obj = chrome_comp.Obj;

const slot_dcomp_device_create_visual = 7;
const slot_dcomp_device_create_surface = 8;
const slot_dcomp_visual_set_transform_matrix = 8;
const slot_dcomp_visual_set_interpolation = 11;
const slot_dcomp_visual_set_border_mode = 12;
const slot_dcomp_visual_set_content = 15;
const slot_dcomp_visual_add_visual = 16;

const DXGI_FORMAT_B8G8R8A8_UNORM: u32 = 87;
const DXGI_ALPHA_MODE_IGNORE: u32 = 3;
const DCOMPOSITION_BITMAP_INTERPOLATION_MODE_NEAREST_NEIGHBOR: u32 = 0;
const DCOMPOSITION_BORDER_MODE_HARD: u32 = 1;
pub const D2D_MATRIX_3X2_F = extern struct { m11: f32, m12: f32, m21: f32, m22: f32, dx: f32, dy: f32 };

/// The column's height in pixels: bands of a few pixels down a desk, where
/// the gradient moves a level or two.
pub const rows: usize = 128;

/// The backstop's stretch, which the column's transform undoes vertically.
/// The same as the floor's and the backstop's own.
const parent_scale: f32 = pane_floor.scale;

/// The column on one host: its surface, its visual (a child of the
/// backstop's), what it last uploaded and where it was last placed.
pub const Column = struct {
    surface: Obj,
    visual: Obj,
    /// The host that made it (`Host.epoch`): a rebuilt host's device cannot
    /// use it.
    epoch: u32,
    px: [rows]u32 = [_]u32{0} ** rows,
    uploaded: bool = false,
    top: i32 = 0,
    h: i32 = 0,
    shown: bool = false,
};

var knob_state: ?bool = null;

/// On unless `GHOZTTY_DESK_EDGE_BACKSTOP` is an explicit off. Read once.
pub fn enabled() bool {
    if (knob_state) |v| return v;
    const v = !chrome_comp.knobOff(std.process.getEnvVarOwned(std.heap.page_allocator, "GHOZTTY_DESK_EDGE_BACKSTOP") catch null);
    knob_state = v;
    return v;
}

/// The desk's colours down the column `x` of a `w`-wide buffer, over its
/// first `h` rows, sampled at each band's centre into `out`: 0x00RRGGBB.
/// False when there is nothing to read.
pub fn sampleEdge(out: *[rows]u32, px: []const u32, w: usize, x: usize, h: usize) bool {
    if (w == 0 or h == 0 or x >= w or px.len < w * h) return false;
    for (out, 0..) |*o, i| {
        const y = @min((2 * i + 1) * h / (2 * rows), h - 1);
        o.* = px[y * w + x] & 0x00FF_FFFF;
    }
    return true;
}

/// The column's transform under the backstop's (which scales both ways by
/// `parent_scale`): one pixel across stays the backstop's whole width, and
/// `rows` pixels down become `h` starting at `top`.
pub fn childMatrix(top: i32, h: i32) D2D_MATRIX_3X2_F {
    const fh: f32 = @floatFromInt(h);
    const ft: f32 = @floatFromInt(top);
    return .{
        .m11 = 1,
        .m12 = 0,
        .m21 = 0,
        .m22 = fh / (@as(f32, @floatFromInt(rows)) * parent_scale),
        .dx = 0,
        .dy = ft / parent_scale,
    };
}

fn slot(comptime F: type, obj: Obj, index: usize) F {
    const vtbl: *const [*]const *const anyopaque = @ptrCast(@alignCast(obj));
    return @ptrCast(vtbl.*[index]);
}

var last_hr: HRESULT = 0;
var stage: []const u8 = "";
var failed_once = false;

fn check(hr: HRESULT) chrome_comp.Error!void {
    if (hr < 0) {
        last_hr = hr;
        return error.ComFailed;
    }
}

fn release(obj: Obj) void {
    _ = slot(*const fn (Obj) callconv(.winapi) u32, obj, 2)(obj);
}

/// Commit on `host`'s device, or leave it to the batch open there.
fn commitOn(host: *chrome_comp.Host) void {
    const open = host.defer_commit;
    host.defer_commit = true;
    host.commit_pending = true;
    if (!open) host.flush() catch {};
}

fn make(host: *chrome_comp.Host) chrome_comp.Error!Column {
    const parent = host.backstop_visual orelse return error.Unavailable;
    stage = "edge-surface";
    var surface: ?Obj = null;
    try check(slot(*const fn (Obj, u32, u32, u32, u32, *?Obj) callconv(.winapi) HRESULT, host.dcomp, slot_dcomp_device_create_surface)(host.dcomp, 1, rows, DXGI_FORMAT_B8G8R8A8_UNORM, DXGI_ALPHA_MODE_IGNORE, &surface));
    const surf = surface orelse return error.ComFailed;
    errdefer release(surf);
    stage = "edge-visual";
    var visual: ?Obj = null;
    try check(slot(*const fn (Obj, *?Obj) callconv(.winapi) HRESULT, host.dcomp, slot_dcomp_device_create_visual)(host.dcomp, &visual));
    const vis = visual orelse return error.ComFailed;
    errdefer release(vis);
    try check(slot(*const fn (Obj, u32) callconv(.winapi) HRESULT, vis, slot_dcomp_visual_set_interpolation)(vis, DCOMPOSITION_BITMAP_INTERPOLATION_MODE_NEAREST_NEIGHBOR));
    try check(slot(*const fn (Obj, u32) callconv(.winapi) HRESULT, vis, slot_dcomp_visual_set_border_mode)(vis, DCOMPOSITION_BORDER_MODE_HARD));
    // The backstop's only child: over its pixel, under every sibling the
    // backstop has (the container the scene hangs from).
    try check(slot(*const fn (Obj, Obj, i32, ?Obj) callconv(.winapi) HRESULT, parent, slot_dcomp_visual_add_visual)(parent, vis, 0, null));
    stage = "";
    return .{ .surface = surf, .visual = vis, .epoch = host.epoch };
}

/// Take `col` off `host`'s backstop, then release it (T4607). The backstop
/// outlives a single-window workspace switch, so a column only released
/// would stay in the adopter's tree. Nothing is committed: the caller
/// commits, or the host is torn down next. A column from an older host has
/// no tree here to leave.
pub fn detach(col: *?Column, host: ?*chrome_comp.Host) void {
    const c = col.* orelse return;
    if (host) |h| if (c.epoch == h.epoch) if (h.backstop_visual) |parent| {
        _ = slot(*const fn (Obj, Obj) callconv(.winapi) HRESULT, parent, chrome_comp.slot_dcomp_visual_remove_visual)(parent, c.visual);
    };
    drop(col);
}

/// Release `col`'s objects. Nothing is committed: its host is gone or
/// rebuilt, or the caller commits.
pub fn drop(col: *?Column) void {
    const c = col.* orelse return;
    release(c.visual);
    release(c.surface);
    col.* = null;
}

/// Lay the desk's edge under the scene: `px` is the desk buffer (`w` wide),
/// whose column `edge_x` is the window's last desk pixel, over `h` rows
/// placed at client `top`. Uploads only when the colours changed.
pub fn sync(col: *?Column, host: *chrome_comp.Host, px: []const u32, w: usize, edge_x: usize, top: i32, h: i32) void {
    if (!enabled() or host.backstop_visual == null or h <= 0) return hide(col, host);
    if (col.*) |c| if (c.epoch != host.epoch) drop(col);
    var want: [rows]u32 = undefined;
    if (!sampleEdge(&want, px, w, edge_x, @intCast(h))) return hide(col, host);
    if (col.* == null) col.* = make(host) catch {
        if (!failed_once) log.warn("desk edge backstop failed at {s}: hr=0x{x:0>8}; the plain backstop stays", .{ stage, @as(u32, @bitCast(last_hr)) });
        failed_once = true;
        return;
    };
    const c = &col.*.?;
    var changed = false;
    if (!c.uploaded or !std.mem.eql(u32, &c.px, &want)) {
        host.drawRect(c.surface, &want, 1, .{ .left = 0, .top = 0, .right = 1, .bottom = @intCast(rows) }) catch return hide(col, host);
        c.px = want;
        c.uploaded = true;
        changed = true;
    }
    if (!c.shown or c.top != top or c.h != h) {
        const m = childMatrix(top, h);
        check(slot(*const fn (Obj, *const D2D_MATRIX_3X2_F) callconv(.winapi) HRESULT, c.visual, slot_dcomp_visual_set_transform_matrix)(c.visual, &m)) catch return hide(col, host);
        if (!c.shown) {
            check(slot(*const fn (Obj, ?Obj) callconv(.winapi) HRESULT, c.visual, slot_dcomp_visual_set_content)(c.visual, c.surface)) catch return hide(col, host);
            log.info("desk edge backstop shown: {d} rows over {d} px at top {d}", .{ rows, h, top });
        }
        c.top = top;
        c.h = h;
        c.shown = true;
        changed = true;
    }
    if (changed) commitOn(host);
}

/// Back to the plain backstop: the column shows nothing until the next
/// `sync`.
pub fn hide(col: *?Column, host: ?*chrome_comp.Host) void {
    const c = if (col.*) |*cc| cc else return;
    if (!c.shown) return;
    c.shown = false;
    const h = host orelse return;
    if (c.epoch != h.epoch) return drop(col);
    _ = slot(*const fn (Obj, ?Obj) callconv(.winapi) HRESULT, c.visual, slot_dcomp_visual_set_content)(c.visual, null);
    commitOn(h);
}

test "T4511: the edge column reads the desk's last column at each band's centre" {
    const w = 4;
    const h = 256;
    var px: [w * h]u32 = undefined;
    for (0..h) |y| for (0..w) |x| {
        px[y * w + x] = 0xAA00_0000 | @as(u32, @intCast(y << 8)) | @as(u32, @intCast(x));
    };
    var out: [rows]u32 = undefined;
    try std.testing.expect(sampleEdge(&out, &px, w, 3, h));
    // Two rows a band: band i's centre is row 2i+1; alpha dropped.
    try std.testing.expectEqual(@as(u32, (1 << 8) | 3), out[0]);
    try std.testing.expectEqual(@as(u32, (255 << 8) | 3), out[rows - 1]);
    // A narrower area than the buffer (a drag's canvas): its own last column.
    try std.testing.expect(sampleEdge(&out, &px, w, 1, h));
    try std.testing.expectEqual(@as(u32, (1 << 8) | 1), out[0]);
    // Nothing to read.
    try std.testing.expect(!sampleEdge(&out, &px, w, w, h));
    try std.testing.expect(!sampleEdge(&out, px[0..10], w, 0, h));
    // A desk shorter than the column: rows repeat, never read past it.
    try std.testing.expect(sampleEdge(&out, &px, w, 0, 3));
    try std.testing.expectEqual(@as(u32, 2 << 8), out[rows - 1]);
}

test "T4511: under the backstop's stretch the column spans the desk exactly" {
    const m = childMatrix(40, 768);
    // Content row r lands at (r * m22 + dy) * parent_scale.
    const at0 = (0 * m.m22 + m.dy) * parent_scale;
    const at_end = (@as(f32, @floatFromInt(rows)) * m.m22 + m.dy) * parent_scale;
    try std.testing.expectApproxEqAbs(@as(f32, 40), at0, 1e-3);
    try std.testing.expectApproxEqAbs(@as(f32, 808), at_end, 1e-2);
    // Across, the backstop's own stretch stands.
    try std.testing.expectEqual(@as(f32, 1), m.m11);
    try std.testing.expect(parent_scale >= 16384);
}
