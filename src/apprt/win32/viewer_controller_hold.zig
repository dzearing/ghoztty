//! Test seam (T4665): hold a composition controller's completion, so an
//! acceptance script can switch, switch again or close a workspace while its
//! viewer's web view is still being made. WebView2 answers in 10-200 ms on its
//! own, too short and too variable to aim at from outside.
//!
//! `GHOZTTY_TEST_HOLD_VIEWER_CONTROLLER_FILE` names a file, read at every
//! completion and then on a timer while anything is held:
//!   - `hold`       keep it until the file says otherwise;
//!   - `shown:<ms>` hand it over that long after its pane goes on show;
//!   - anything else, or no file: hand it over now.
//! Nothing blocks: a held completion is a table entry and a thread timer.
//! Debug builds only, like every GHOZTTY_TEST_* seam.
const std = @import("std");
const builtin = @import("builtin");
const w32 = @import("win32.zig");
const com = @import("com.zig");
const iface = @import("webview2_iface.zig");
const ViewerPane = @import("ViewerPane.zig");

const log = std.log.scoped(.viewer_controller_hold);

pub const test_file = "GHOZTTY_TEST_HOLD_VIEWER_CONTROLLER_FILE";

pub const Order = union(enum) { go, hold, shown: i64 };

/// What the file's text asks for. Nonsense is `go`: a typo in a script must
/// not strand a viewer without its page.
pub fn parse(text: []const u8) Order {
    const v = std.mem.trim(u8, text, " \t\r\n");
    if (std.mem.eql(u8, v, "hold")) return .hold;
    const prefix = "shown:";
    if (!std.mem.startsWith(u8, v, prefix)) return .go;
    const ms = std.fmt.parseInt(u31, v[prefix.len..], 10) catch return .go;
    return .{ .shown = ms };
}

/// Whether an entry held under `order` is due, its pane on show since
/// `shown_ms` (null while it is not).
pub fn due(order: Order, shown_ms: ?i64, now_ms: i64) bool {
    return switch (order) {
        .go => true,
        .hold => false,
        .shown => |after| now_ms -| (shown_ms orelse return false) >= after,
    };
}

const Entry = struct {
    p: *ViewerPane.Pending,
    result: com.HRESULT,
    cc: ?*iface.ICoreWebView2CompositionController,
    shown_ms: ?i64 = null,
};

const poll_ms: u32 = 15;

/// The UI thread's only.
var held: [16]?Entry = @splat(null);
var timer: usize = 0;
var delivering = false;

fn read() Order {
    const a = std.heap.page_allocator;
    const path = std.process.getEnvVarOwned(a, test_file) catch return .go;
    defer a.free(path);
    var buf: [32]u8 = undefined;
    const file = std.fs.cwd().openFile(path, .{}) catch return .go;
    defer file.close();
    const n = file.readAll(&buf) catch return .go;
    return parse(buf[0..n]);
}

/// Take a completion over. True when it is held: the caller returns, and the
/// same callback runs again later with the same arguments. The hop's
/// reference on `p` stays with the entry.
pub fn take(p: *ViewerPane.Pending, result: com.HRESULT, cc: ?*iface.ICoreWebView2CompositionController) bool {
    if (comptime builtin.mode != .Debug) return false;
    if (delivering or read() == .go) return false;
    const free = for (&held) |*e| {
        if (e.* == null) break e;
    } else return false;
    if (timer == 0) timer = w32.SetTimer(null, 0, poll_ms, @ptrCast(&onTimer));
    if (timer == 0) return false;
    // Borrowed for the duration of Invoke; the entry keeps it.
    if (cc) |c| c.addRef();
    free.* = .{ .p = p, .result = result, .cc = cc };
    log.info("viewer pane {s}: controller completion held (T4665)", .{if (p.pane) |vp| vp.paneId() else "gone"});
    return true;
}

test "T4665: the seam's orders, and when a held completion is due" {
    try std.testing.expectEqual(Order.hold, parse(" hold\r\n"));
    try std.testing.expectEqual(Order{ .shown = 150 }, parse("shown:150"));
    try std.testing.expectEqual(Order.go, parse("go"));
    try std.testing.expectEqual(Order.go, parse(""));
    try std.testing.expectEqual(Order.go, parse("shown:-5"));
    try std.testing.expect(due(.go, null, 0));
    try std.testing.expect(!due(.hold, 0, 1_000_000));
    // Not on show yet: `shown` has nothing to count from.
    try std.testing.expect(!due(.{ .shown = 150 }, null, 1_000_000));
    try std.testing.expect(!due(.{ .shown = 150 }, 1000, 1149));
    try std.testing.expect(due(.{ .shown = 150 }, 1000, 1150));
}

fn onTimer(_: ?w32.HWND, _: u32, _: usize, _: u32) callconv(.winapi) void {
    const order = read();
    const now = std.time.milliTimestamp();
    var left = false;
    for (&held) |*slot| {
        const e = if (slot.*) |*e| e else continue;
        const shown = if (e.p.pane) |vp| vp.visible and vp.parent_window.hwnd != null else false;
        if (!shown) e.shown_ms = null else if (e.shown_ms == null) e.shown_ms = now;
        if (!due(order, e.shown_ms, now)) {
            left = true;
            continue;
        }
        const entry = e.*;
        slot.* = null;
        log.info("viewer pane {s}: held controller completion handed over (T4665)", .{if (entry.p.pane) |vp| vp.paneId() else "gone"});
        delivering = true;
        defer delivering = false;
        _ = ViewerPane.onCompControllerCompleted(entry.p, entry.result, entry.cc);
        if (entry.cc) |c| c.release();
    }
    if (left) return;
    _ = w32.KillTimer(null, timer);
    timer = 0;
}
