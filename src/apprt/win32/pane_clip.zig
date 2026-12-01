//! How much of a pane its window shows, for the pane's popups (T2227). The
//! rule and its geometry are `pane_clip_math.zig`; this is the window walk.

const w32 = @import("win32.zig");
const math = @import("pane_clip_math.zig");

pub const Clip = math.Clip;

fn fromRect(r: w32.RECT) math.Rect {
    return .{ .left = r.left, .top = r.top, .right = r.right, .bottom = r.bottom };
}

/// The part of `hwnd` that is on show inside its ancestors, in screen
/// coordinates: its window rect intersected with the client area of every
/// window that clips it (each parent of a WS_CHILD, up to the top-level).
/// Null when none of it is.
pub fn visibleRect(hwnd: w32.HWND) ?math.Rect {
    var wr: w32.RECT = undefined;
    if (w32.GetWindowRect(hwnd, &wr) == 0) return null;
    return visibleRectOf(hwnd, fromRect(wr));
}

/// `visibleRect` for `r` (screen coordinates) standing in for `hwnd`'s own
/// window rect: what of it `hwnd`'s ancestors leave on show (T2817).
pub fn visibleRectOf(hwnd: w32.HWND, r: math.Rect) ?math.Rect {
    var vis = r;
    var h = hwnd;
    while (w32.GetWindowLongW(h, w32.GWL_STYLE) & w32.WS_CHILD != 0) {
        const parent = w32.GetParent(h) orelse break;
        var cr: w32.RECT = undefined;
        if (w32.GetClientRect(parent, &cr) == 0) break;
        var tl: w32.POINT = .{ .x = cr.left, .y = cr.top };
        var br: w32.POINT = .{ .x = cr.right, .y = cr.bottom };
        _ = w32.ClientToScreen(parent, &tl);
        _ = w32.ClientToScreen(parent, &br);
        vis = math.intersect(vis, .{ .left = tl.x, .top = tl.y, .right = br.x, .bottom = br.y }) orelse return null;
        h = parent;
    }
    return vis;
}

/// How much of `owner` (a pane) is in view.
pub fn ownerClip(owner: w32.HWND) Clip {
    var wr: w32.RECT = undefined;
    if (w32.GetWindowRect(owner, &wr) == 0) return .none;
    return math.clip(fromRect(wr), visibleRect(owner));
}

/// Where `owner` (a pane) is drawn, in screen coordinates (T2817): its window
/// rect, or - mid-glide in the composition tree - `glide` (`top`'s client
/// pixels, `Surface.tree_glide_at`), where its visual is while the window
/// stays put. False when the window is gone.
pub fn drawnRect(owner: w32.HWND, glide: ?w32.RECT, top: ?w32.HWND, out: *w32.RECT) bool {
    var wr: w32.RECT = undefined;
    if (w32.GetWindowRect(owner, &wr) == 0) return false;
    var origin: w32.POINT = .{ .x = 0, .y = 0 };
    var g: ?math.Rect = null;
    if (glide) |r| if (top) |t| if (w32.ClientToScreen(t, &origin) != 0) {
        g = fromRect(r);
    };
    const d = math.drawnRect(fromRect(wr), g, .{ origin.x, origin.y });
    out.* = .{ .left = d.left, .top = d.top, .right = d.right, .bottom = d.bottom };
    return true;
}

/// How much of `owner` is in view when it is drawn at `r` (screen
/// coordinates) rather than at its window - a pane whose visual a tree glide
/// moves while its window stays put (T2817, `pane_clip_math.drawnRect`).
pub fn rectClip(owner: w32.HWND, r: w32.RECT) Clip {
    const at = fromRect(r);
    return math.clip(at, visibleRectOf(owner, at));
}

/// Whether `owner` is on show with ALL of it in view - the condition for a
/// popup with content of its own (scrollbar, banner, badge, pill, bell frame)
/// to be shown over it. A hidden owner is not.
pub fn ownerWhollyInView(owner: w32.HWND) bool {
    if (w32.IsWindowVisible_(owner) == 0) return false;
    return ownerClip(owner) == .whole;
}
