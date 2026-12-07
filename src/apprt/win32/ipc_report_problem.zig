//! The `report-problem` IPC action (T4113): Report a Problem driven from a
//! test - the seam `test/win32/crash-upload.ps1` section Q is built on.
//!
//! Debug builds only, like `restart-pane`: the CLI verb list is a
//! cross-platform surface (T141) and this is instrumentation with one
//! consumer. The user's ways in are the Help menu row and the palette row;
//! both open the note dialog and end in `crash_auto_send.submitProblem`,
//! which this calls directly with the note the dialog would have returned -
//! a modal over a test on the background desktop is never wanted.
//!
//! ```
//! {"action":"report-problem","arguments":["--note=the tab froze"]}
//!   -> {"success":true,"data":{"stem":"20261206T210000Z-1234-report1","sending":true}}
//! ```
const std = @import("std");
const Allocator = std.mem.Allocator;

const build_config = @import("../../build_config.zig");
const App = @import("App.zig");
const ipc_capture = @import("ipc_capture.zig");
const crash_auto_send = @import("crash_auto_send.zig");

const errorResponse = ipc_capture.errorResponse;

pub const enabled = build_config.is_debug;

/// The note to send; absent is the same as a blank field.
pub fn parseNote(arguments: ?[]const []const u8) []const u8 {
    if (arguments) |args| for (args) |arg| {
        if (std.mem.startsWith(u8, arg, "--note=")) return arg["--note=".len..];
    };
    return "";
}

pub fn handle(app: *App, alloc: Allocator, arguments: ?[]const []const u8) Allocator.Error![]u8 {
    var stem_buf: [64]u8 = undefined;
    const r = crash_auto_send.submitProblem(app, parseNote(arguments), &stem_buf);
    if (r.stem.len == 0) return errorResponse(alloc, "no problem report was written (no crash folder, or a crash report is being written)", .{});
    var out: std.Io.Writer.Allocating = .init(alloc);
    errdefer out.deinit();
    std.json.Stringify.value(.{
        .success = true,
        .data = .{ .stem = r.stem, .sending = r.sending },
    }, .{}, &out.writer) catch return error.OutOfMemory;
    return out.toOwnedSlice();
}

test "parseNote takes --note= and defaults to blank" {
    try std.testing.expectEqualStrings("", parseNote(null));
    try std.testing.expectEqualStrings("", parseNote(&.{"--other=1"}));
    try std.testing.expectEqualStrings("a b", parseNote(&.{ "--x", "--note=a b" }));
}
