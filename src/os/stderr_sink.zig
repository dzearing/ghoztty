//! The Windows log's stderr leg, written so that a stderr which stops
//! accepting bytes ends the leg instead of the process (T3378).
//!
//! Why this exists: `std.os.windows.WriteFile` maps only a handful of Win32
//! errors, and every other one goes through `windows.unexpectedError`, which
//! in a Debug build PRINTS a diagnostic and a stack trace with
//! `std.debug.print` - to stderr, under a recursive lock. So when stderr is
//! the thing failing, with an error std does not map (109 ERROR_BROKEN_PIPE
//! once the reader of an inherited pipe exits, 233 ERROR_PIPE_NOT_CONNECTED,
//! 536 ERROR_PIPE_LISTENING, 112 ERROR_DISK_FULL on a redirected file), that
//! print fails the same way and calls `unexpectedError` again, until the main
//! thread's stack is gone. T3376 was one trigger of it; any Debug app or CLI
//! whose stderr is a pipe the other side closed is another.
//!
//! The leg therefore writes with `kernel32.WriteFile` itself, which reports a
//! failure as a value and prints nothing, and on the FIRST failure it RETIRES
//! stderr for the rest of the process: the leg stops writing, and the
//! process's standard error handle is pointed at `NUL`, so the std code that
//! still prints to stderr on its own (`unexpectedError` from any other call
//! site, a panic's trace) writes into a sink that cannot fail and therefore
//! cannot recurse.
//!
//! What it cannot reach: an `unexpectedError` that fires somewhere else
//! BEFORE any log line has noticed stderr is broken. Debug builds log
//! constantly, so that window is short, but it is not zero.

const std = @import("std");
const builtin = @import("builtin");
const windows = std.os.windows;
const Writer = std.Io.Writer;

/// Set by the first failed stderr write; never cleared.
var retired = std.atomic.Value(bool).init(false);

/// The `NUL` handle stderr was pointed at when it retired. Opened at most
/// once; written only by `retire`, under the stderr lock its callers hold.
var nul_handle: ?windows.HANDLE = null;

extern "kernel32" fn SetStdHandle(nStdHandle: windows.DWORD, hHandle: windows.HANDLE) callconv(.winapi) windows.BOOL;

/// Whether stderr has failed once and been retired.
pub fn isRetired() bool {
    return retired.load(.acquire);
}

/// A `std.Io.Writer` over a raw handle whose drain cannot reach
/// `unexpectedError`: a failed `WriteFile` records its Win32 error in
/// `last_error` and surfaces as `error.WriteFailed`, and nothing is printed.
pub const Sink = struct {
    handle: windows.HANDLE,
    /// The Win32 error of the write that failed, or 0 while none has.
    last_error: u32 = 0,
    interface: Writer,

    pub fn init(handle: windows.HANDLE, buffer: []u8) Sink {
        return .{
            .handle = handle,
            .interface = .{
                .vtable = &.{ .drain = drain },
                .buffer = buffer,
            },
        };
    }

    fn put(self: *Sink, bytes: []const u8) Writer.Error!void {
        var rest = bytes;
        while (rest.len > 0) {
            const chunk: windows.DWORD = @intCast(@min(rest.len, std.math.maxInt(windows.DWORD)));
            var written: windows.DWORD = 0;
            if (windows.kernel32.WriteFile(self.handle, rest.ptr, chunk, &written, null) == 0) {
                self.last_error = @intFromEnum(windows.GetLastError());
                return error.WriteFailed;
            }
            // A pipe or file that accepts nothing without an error is just as
            // dead, and looping on it would spin forever.
            if (written == 0) {
                self.last_error = @intFromEnum(windows.Win32Error.NO_DATA);
                return error.WriteFailed;
            }
            rest = rest[written..];
        }
    }

    fn drain(w: *Writer, data: []const []const u8, splat: usize) Writer.Error!usize {
        const self: *Sink = @alignCast(@fieldParentPtr("interface", w));
        try self.put(w.buffered());
        w.end = 0;
        var n: usize = 0;
        for (data[0 .. data.len - 1]) |bytes| {
            try self.put(bytes);
            n += bytes.len;
        }
        const pattern = data[data.len - 1];
        for (0..splat) |_| {
            try self.put(pattern);
            n += pattern.len;
        }
        return n;
    }
};

/// Stop writing to stderr for the rest of the process, and point the
/// process's standard error handle at `NUL` so std's own stderr prints land
/// somewhere that cannot fail. Call with the stderr lock held.
pub fn retire() void {
    retired.store(true, .release);
    reassert();
}

/// Re-point standard error at `NUL` if something put a real handle back since
/// `retire` (the CLI-launch console probe resets the standard handles to the
/// caller's console, `cli_launch.zig`). Call with the stderr lock held.
pub fn reassert() void {
    const h = nul_handle orelse open: {
        const opened = windows.kernel32.CreateFileW(
            std.unicode.utf8ToUtf16LeStringLiteral("NUL"),
            windows.GENERIC_WRITE,
            windows.FILE_SHARE_READ | windows.FILE_SHARE_WRITE,
            null,
            windows.OPEN_EXISTING,
            windows.FILE_ATTRIBUTE_NORMAL,
            null,
        );
        if (opened == windows.INVALID_HANDLE_VALUE) return;
        nul_handle = opened;
        break :open opened;
    };
    if (windows.peb().ProcessParameters.hStdError != h) {
        _ = SetStdHandle(windows.STD_ERROR_HANDLE, h);
    }
}

/// Write one `std.log` line to stderr, formatted exactly as
/// `std.log.defaultLog` formats it, through a `Sink`. The first failed write
/// retires stderr; a retired stderr writes nothing. Shared by the app/CLI's
/// `logFn` (`main_ghostty.zig`) and the agent's (`agent_log.zig`).
pub fn logLine(
    comptime level: std.log.Level,
    comptime scope: @TypeOf(.EnumLiteral),
    comptime format: []const u8,
    args: anytype,
) void {
    const level_txt = comptime level.asText();
    const prefix = if (scope == .default) ": " else "(" ++ @tagName(scope) ++ "): ";

    std.debug.lockStdErr();
    defer std.debug.unlockStdErr();
    if (isRetired()) {
        reassert();
        return;
    }
    var buf: [256]u8 = undefined;
    var sink = Sink.init(windows.peb().ProcessParameters.hStdError, &buf);
    const w = &sink.interface;
    nosuspend w.print(level_txt ++ prefix ++ format ++ "\n", args) catch {
        retire();
        return;
    };
    nosuspend w.flush() catch retire();
}

/// Ask, once at startup, whether stderr can take a write at all, and retire
/// it now if it cannot - before any of the many direct stderr writers (CLI
/// error messages, `std.debug.print`) meets it through std's recursing
/// WriteFile. A zero-byte write sends nothing and fails exactly where a real
/// one would: a pipe server nobody connected to (536), a pipe whose reader
/// left (232). A stderr that breaks LATER is caught by the first log line to
/// fail. Only Debug builds have the recursion, so this is a no-op elsewhere,
/// and a process with no stderr at all (a GUI-subsystem release, a detached
/// agent) has nothing to protect: std maps that one.
pub fn probe() void {
    if (comptime builtin.os.tag != .windows or !std.posix.unexpected_error_tracing) return;
    probeHandle();
}

fn probeHandle() void {
    const h = windows.peb().ProcessParameters.hStdError;
    if (@intFromPtr(h) == 0 or h == windows.INVALID_HANDLE_VALUE) return;
    var n: windows.DWORD = 0;
    if (windows.kernel32.WriteFile(h, "", 0, &n, null) != 0) return;
    std.debug.lockStdErr();
    defer std.debug.unlockStdErr();
    retire();
}

/// Test hook: undo `retire` and put `original` back as standard error.
fn resetForTest(original: windows.HANDLE) void {
    retired.store(false, .release);
    _ = SetStdHandle(windows.STD_ERROR_HANDLE, original);
}

/// The server end of a named pipe no client has connected to - T3376's own
/// stderr, which was the app's IPC pipe. Every write to it fails with
/// ERROR_PIPE_LISTENING (536), which std's WriteFile does not map. (A plain
/// pipe whose reader closed is no fixture for this: it answers 232
/// ERROR_NO_DATA, which std maps to BrokenPipe and so never recursed.)
fn listeningPipe() !windows.HANDLE {
    const S = struct {
        var seq = std.atomic.Value(u32).init(0);
    };
    var name_buf: [96]u8 = undefined;
    const name = try std.fmt.bufPrint(&name_buf, "\\\\.\\pipe\\ghoztty-t3378-{d}-{d}", .{
        windows.GetCurrentProcessId(),
        S.seq.fetchAdd(1, .monotonic),
    });
    var wide: [96:0]u16 = undefined;
    const len = try std.unicode.utf8ToUtf16Le(&wide, name);
    wide[len] = 0;
    const h = windows.kernel32.CreateNamedPipeW(
        wide[0..len :0].ptr,
        windows.PIPE_ACCESS_OUTBOUND,
        windows.PIPE_TYPE_BYTE,
        1,
        4096,
        4096,
        0,
        null,
    );
    if (h == windows.INVALID_HANDLE_VALUE) return error.CreatePipeFailed;
    return h;
}

test "a write to a pipe nobody is listening on fails as a value, with an error std does not map" {
    if (comptime builtin.os.tag != .windows) return error.SkipZigTest;
    const wr = try listeningPipe();
    defer windows.CloseHandle(wr);

    var buf: [16]u8 = undefined;
    var sink = Sink.init(wr, &buf);
    // Longer than the buffer, so both the buffered bytes and a direct data
    // slice go through the drain.
    try std.testing.expectError(error.WriteFailed, sink.interface.print("{s} {d}\n", .{ "a log line that overflows the buffer", 42 }));
    // The positive control: this is the error that std's own WriteFile hands
    // to `unexpectedError` (it maps only NO_DATA to BrokenPipe), so the same
    // write through `std.fs.File` in a Debug build is the recursion. If
    // Windows ever answers with a mapped error here, this fixture no longer
    // reproduces the hazard and needs a new dead stderr.
    try std.testing.expectEqual(@as(u32, @intFromEnum(windows.Win32Error.PIPE_LISTENING)), sink.last_error);
}

test "a short line held in the buffer fails at flush, not silently" {
    if (comptime builtin.os.tag != .windows) return error.SkipZigTest;
    const wr = try listeningPipe();
    defer windows.CloseHandle(wr);

    var buf: [64]u8 = undefined;
    var sink = Sink.init(wr, &buf);
    try sink.interface.print("short\n", .{});
    try std.testing.expectError(error.WriteFailed, sink.interface.flush());
    try std.testing.expect(sink.last_error != 0);
}

test "a live pipe receives the whole line" {
    if (comptime builtin.os.tag != .windows) return error.SkipZigTest;
    var rd: windows.HANDLE = undefined;
    var wr: windows.HANDLE = undefined;
    try windows.CreatePipe(&rd, &wr, &.{
        .nLength = @sizeOf(windows.SECURITY_ATTRIBUTES),
        .lpSecurityDescriptor = null,
        .bInheritHandle = windows.FALSE,
    });
    defer windows.CloseHandle(rd);
    defer windows.CloseHandle(wr);

    var buf: [8]u8 = undefined;
    var sink = Sink.init(wr, &buf);
    try sink.interface.print("info: {s} {d}\n", .{ "hello", 7 });
    try sink.interface.flush();

    var got: [64]u8 = undefined;
    var n: windows.DWORD = 0;
    try std.testing.expect(windows.kernel32.ReadFile(rd, &got, got.len, &n, null) != 0);
    try std.testing.expectEqualStrings("info: hello 7\n", got[0..n]);
    try std.testing.expectEqual(@as(u32, 0), sink.last_error);
}

test "retire points standard error at NUL, so std's own stderr print cannot fail any more" {
    if (comptime builtin.os.tag != .windows) return error.SkipZigTest;
    const original = windows.peb().ProcessParameters.hStdError;
    defer resetForTest(original);

    // The broken stderr the crash had: std's own writer on it would recurse.
    const wr = try listeningPipe();
    defer windows.CloseHandle(wr);
    _ = SetStdHandle(windows.STD_ERROR_HANDLE, wr);

    try std.testing.expect(!isRetired());
    retire();
    try std.testing.expect(isRetired());
    const nul = windows.peb().ProcessParameters.hStdError;
    try std.testing.expect(nul != wr);
    try std.testing.expect(nul == nul_handle.?);

    // Exactly the path `unexpectedError` takes: if standard error were still
    // the dead pipe, this print would recurse until the stack overflowed.
    std.debug.print("T3378: this line goes to NUL\n", .{});

    // Something resets the standard handles behind our back; reassert wins.
    _ = SetStdHandle(windows.STD_ERROR_HANDLE, wr);
    reassert();
    try std.testing.expect(windows.peb().ProcessParameters.hStdError == nul);
}

test "a log line to a dead stderr retires it instead of recursing, and the next line is dropped" {
    if (comptime builtin.os.tag != .windows) return error.SkipZigTest;
    const original = windows.peb().ProcessParameters.hStdError;
    defer resetForTest(original);
    const wr = try listeningPipe();
    defer windows.CloseHandle(wr);
    _ = SetStdHandle(windows.STD_ERROR_HANDLE, wr);

    // Through std's own writer this exact line is the stack overflow.
    logLine(.info, .t3378, "first line after stderr died: {d}", .{1});
    try std.testing.expect(isRetired());
    try std.testing.expect(windows.peb().ProcessParameters.hStdError == nul_handle.?);

    // Retired: nothing is written, and a handle put back behind our back is
    // replaced with NUL again.
    _ = SetStdHandle(windows.STD_ERROR_HANDLE, wr);
    logLine(.warn, .default, "second line", .{});
    try std.testing.expect(windows.peb().ProcessParameters.hStdError == nul_handle.?);
}

test "a log line to a live stderr arrives formatted like std.log.defaultLog" {
    if (comptime builtin.os.tag != .windows) return error.SkipZigTest;
    const original = windows.peb().ProcessParameters.hStdError;
    defer resetForTest(original);
    var rd: windows.HANDLE = undefined;
    var wr: windows.HANDLE = undefined;
    try windows.CreatePipe(&rd, &wr, &.{
        .nLength = @sizeOf(windows.SECURITY_ATTRIBUTES),
        .lpSecurityDescriptor = null,
        .bInheritHandle = windows.FALSE,
    });
    defer windows.CloseHandle(rd);
    defer windows.CloseHandle(wr);
    _ = SetStdHandle(windows.STD_ERROR_HANDLE, wr);

    logLine(.warn, .t3378, "value={d}", .{5});
    logLine(.err, .default, "plain", .{});
    try std.testing.expect(!isRetired());

    var got: [128]u8 = undefined;
    var n: windows.DWORD = 0;
    try std.testing.expect(windows.kernel32.ReadFile(rd, &got, got.len, &n, null) != 0);
    try std.testing.expectEqualStrings("warning(t3378): value=5\nerror: plain\n", got[0..n]);
}

test "the startup probe retires a stderr nobody can read, and leaves a live one alone" {
    if (comptime builtin.os.tag != .windows) return error.SkipZigTest;
    const original = windows.peb().ProcessParameters.hStdError;
    defer resetForTest(original);

    var rd: windows.HANDLE = undefined;
    var live: windows.HANDLE = undefined;
    try windows.CreatePipe(&rd, &live, &.{
        .nLength = @sizeOf(windows.SECURITY_ATTRIBUTES),
        .lpSecurityDescriptor = null,
        .bInheritHandle = windows.FALSE,
    });
    defer windows.CloseHandle(rd);
    defer windows.CloseHandle(live);
    _ = SetStdHandle(windows.STD_ERROR_HANDLE, live);
    probeHandle();
    try std.testing.expect(!isRetired());
    try std.testing.expect(windows.peb().ProcessParameters.hStdError == live);

    const dead = try listeningPipe();
    defer windows.CloseHandle(dead);
    _ = SetStdHandle(windows.STD_ERROR_HANDLE, dead);
    probeHandle();
    try std.testing.expect(isRetired());
    try std.testing.expect(windows.peb().ProcessParameters.hStdError == nul_handle.?);
}
