//! Foreground-COMMAND sampling (T429) — what a session's shell is actually
//! running, so the restart notice (and anything else that wants a label for a
//! plain shell pane) can name it.
//!
//! Why this exists: `handleOpen` records a command label only from the OPEN
//! request (`command`/`shell`), and a plain local GUI pane sends neither — so
//! every such session persisted with no label at all and the notice printed
//! after an agent restart could never name what the user was running. The
//! valuable answer is not the shell path (that is true and useless — it
//! asserts a command was running when the pane was simply a prompt) but the
//! FOREGROUND program inside the shell: `claude`, `zig build`, `ping`.
//!
//! Semantics of a query, encoded in `FgQuery` and relied on by
//! `SessionStore.refreshForegroundCommands`:
//!   - `.cmd`  — a program is running in front of the shell; record its
//!               command line.
//!   - `.none` — the shell itself is the foreground (an idle prompt); CLEAR
//!               any recorded value. A stale "previous command" that had
//!               already finished is exactly the false assertion this feature
//!               exists to avoid.
//!   - null    — the query failed (process gone mid-walk, access denied);
//!               KEEP the last known value, the same keep-on-failure rule the
//!               cwd refresh uses (T425).
//!
//! Per-OS mechanism:
//!   - POSIX: the pty already knows — `tcgetpgrp` names the foreground process
//!     group leader. The pty-owning caller (`pty_child.zig`) resolves the pid
//!     and this module reads its command line (`/proc/<pid>/cmdline` on Linux;
//!     macOS has no procfs and its arm is deferred — see the seat:mac task).
//!   - Windows: ConPTY has no foreground process group, so "foreground" is
//!     approximated as the most recently created DIRECT child of the shell
//!     process — for an interactive shell that is the command the user typed
//!     (background `start /b` jobs are the rare exception and lose the tie).
//!     The command line comes from the child's PEB, the same cross-process
//!     read `process_cwd.zig` already does for the cwd.
//!
//! The process-table query is NOT a cheap single syscall, so callers must
//! treat this like `Child.queryCwd`: called on a slow periodic tick, OUTSIDE
//! the store lock (collect-then-act). Since T3023 the store takes ONE table
//! snapshot per refresh for every Windows session (`snapshotChildrenWindows`
//! + `queryWindowsIn`) instead of one Toolhelp walk, plus an `OpenProcess`
//! per candidate, for each session.

const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;
const process_cwd = @import("../../os/process_cwd.zig");
const utf16_text = @import("../../apprt/win32/utf16_text.zig");
const proc = @import("proc.zig");

/// The outcome of a foreground-command query. See the module doc for the
/// tri-state contract (`.cmd` record / `.none` clear / null keep).
pub const FgQuery = union(enum) {
    none,
    /// Caller-allocator-owned; the caller frees it.
    cmd: []u8,
};

// -----------------------------------------------------------------------------
// Pure selection logic (unit-testable on any OS)
// -----------------------------------------------------------------------------

/// One process-table row, as much of it as the selection rule needs.
pub const Entry = struct {
    pid: u32,
    ppid: u32,
    /// Executable basename (e.g. "node.exe"). Compared case-insensitively.
    name: []const u8 = "",
    /// Creation timestamp in any monotone unit (Windows: FILETIME ticks).
    /// 0 = unknown, which loses every tie-break.
    created: u64 = 0,
};

/// Infrastructure processes that can appear parented to a console process but
/// are never "the command the user ran".
const excluded_names = [_][]const u8{ "conhost.exe", "openconsole.exe" };

/// Pick the foreground candidate among `entries`: the most recently created
/// direct child of `shell_pid` that is not console infrastructure. Null when
/// the shell has no such child — an idle prompt.
pub fn pickForeground(entries: []const Entry, shell_pid: u32) ?u32 {
    var best: ?Entry = null;
    for (entries) |e| {
        if (e.ppid != shell_pid or e.pid == shell_pid) continue;
        if (isExcluded(e.name)) continue;
        if (best == null or e.created > best.?.created) best = e;
    }
    return if (best) |b| b.pid else null;
}

fn isExcluded(name: []const u8) bool {
    for (excluded_names) |x| {
        if (std.ascii.eqlIgnoreCase(name, x)) return true;
    }
    return false;
}

/// Normalize a raw `/proc/<pid>/cmdline` image in place: argv strings are
/// NUL-separated (with a trailing NUL), so every NUL becomes a space and the
/// result is trimmed. Returns the trimmed slice of `buf`.
pub fn normalizeCmdline(buf: []u8) []u8 {
    for (buf) |*c| {
        if (c.* == 0) c.* = ' ';
    }
    const trimmed = std.mem.trim(u8, buf, " ");
    return buf[(@intFromPtr(trimmed.ptr) - @intFromPtr(buf.ptr))..][0..trimmed.len];
}

// -----------------------------------------------------------------------------
// Windows: one process-table query + PEB command-line read
// -----------------------------------------------------------------------------

/// The direct children of a set of shells, read from ONE process-table query
/// (T3023): every row whose parent is one of `parents`, console infrastructure
/// already dropped. A refresh that answers N sessions takes one of these, not
/// N; `queryWindowsIn` then answers each shell from it.
pub const ChildTable = struct {
    entries: []Entry,

    pub fn deinit(self: ChildTable, alloc: Allocator) void {
        alloc.free(self.entries);
    }
};

/// Take one process-table snapshot and keep the direct children of `parents`.
/// Windows only; null elsewhere or when the table cannot be read (the caller
/// KEEPS every last known value, the tri-state's null).
pub fn snapshotChildrenWindows(alloc: Allocator, parents: []const u32) ?ChildTable {
    if (comptime builtin.os.tag != .windows) return null;
    const table = proc.querySystemProcessInformation(alloc) orelse return null;
    defer alloc.free(table.alloc_buf);
    return childrenFromProcessInformation(alloc, table.data, parents);
}

/// Walk a `SystemProcessInformation` buffer for the direct children of
/// `parents`. The table carries each process's creation time and image name,
/// so no per-candidate `OpenProcess` is needed (the Toolhelp walk this replaced
/// took one per child). Null on a malformed table or OOM.
pub fn childrenFromProcessInformation(
    alloc: Allocator,
    buf: []align(8) const u8,
    parents: []const u32,
) ?ChildTable {
    const Info = proc.SystemProcessInformationHead;
    var out: std.ArrayList(Entry) = .empty;
    var off: usize = 0;
    while (true) {
        if (off + @sizeOf(Info) > buf.len) {
            out.deinit(alloc);
            return null;
        }
        const info: *const Info = @ptrCast(@alignCast(buf.ptr + off));
        const pid: u32 = @truncate(info.UniqueProcessId);
        const ppid: u32 = @truncate(info.InheritedFromUniqueProcessId);
        if (pid != ppid and std.mem.indexOfScalar(u32, parents, ppid) != null and
            !excludedImage(info.ImageName))
        {
            out.append(alloc, .{
                .pid = pid,
                .ppid = ppid,
                .created = if (info.CreateTime > 0) @intCast(info.CreateTime) else 0,
            }) catch {
                out.deinit(alloc);
                return null;
            };
        }
        if (info.NextEntryOffset == 0) break;
        if (info.NextEntryOffset % 8 != 0) {
            out.deinit(alloc);
            return null;
        }
        off += info.NextEntryOffset;
    }
    return .{ .entries = out.toOwnedSlice(alloc) catch {
        out.deinit(alloc);
        return null;
    } };
}

/// Whether a table row's image name is console infrastructure. The name points
/// into the same buffer; a null buffer (the System Idle Process, a synthetic
/// test row) is not excluded.
fn excludedImage(name: std.os.windows.UNICODE_STRING) bool {
    const ptr = name.Buffer orelse return false;
    const wide = ptr[0 .. name.Length / 2];
    // Basename to UTF-8 in a stack buffer through the bounded helper (T991).
    var name_buf: [780]u8 = undefined;
    const n = utf16_text.toUtf8AllOrNothing(&name_buf, wide[0..@min(wide.len, 260)]);
    return isExcluded(name_buf[0..n]);
}

/// Answer the foreground query for `shell_pid` from a `ChildTable` taken by
/// `snapshotChildrenWindows` over a parent set that included it.
pub fn queryWindowsIn(alloc: Allocator, table: ChildTable, shell_pid: u32) ?FgQuery {
    if (comptime builtin.os.tag != .windows) return null;
    if (shell_pid == 0) return null;
    const fg_pid = pickForeground(table.entries, shell_pid) orelse return .none;
    const cmd = process_cwd.cmdlineFromPid(fg_pid, alloc) orelse return null;
    if (cmd.len == 0) {
        alloc.free(cmd);
        return null;
    }
    return .{ .cmd = cmd };
}

/// Windows foreground-command query for the shell process `shell_pid`: one
/// table snapshot, answered for that one shell. A caller answering several
/// sessions takes `snapshotChildrenWindows` once instead (T3023).
pub fn queryWindows(alloc: Allocator, shell_pid: u32) ?FgQuery {
    if (comptime builtin.os.tag != .windows) return null;
    if (shell_pid == 0) return null;
    const table = snapshotChildrenWindows(alloc, &.{shell_pid}) orelse return null;
    defer table.deinit(alloc);
    return queryWindowsIn(alloc, table, shell_pid);
}

// -----------------------------------------------------------------------------
// Linux: /proc/<pid>/cmdline
// -----------------------------------------------------------------------------

/// Read `pid`'s command line from procfs. Null on any failure (process gone,
/// kernel thread with an empty cmdline, permission).
pub fn cmdlineLinux(alloc: Allocator, pid: i64) ?[]u8 {
    if (comptime builtin.os.tag != .linux) return null;
    if (pid <= 0) return null;
    var path_buf: [64]u8 = undefined;
    const path = std.fmt.bufPrint(&path_buf, "/proc/{d}/cmdline", .{pid}) catch return null;
    const raw = std.fs.cwd().readFileAlloc(alloc, path, 64 * 1024) catch return null;
    defer alloc.free(raw);
    const norm = normalizeCmdline(raw);
    if (norm.len == 0) return null;
    return alloc.dupe(u8, norm) catch null;
}

// -----------------------------------------------------------------------------
// Tests
// -----------------------------------------------------------------------------

test "pickForeground: no children means an idle prompt" {
    const entries = [_]Entry{
        .{ .pid = 100, .ppid = 1, .name = "cmd.exe", .created = 5 },
        .{ .pid = 300, .ppid = 200, .name = "node.exe", .created = 9 },
    };
    try std.testing.expect(pickForeground(&entries, 100) == null);
}

test "pickForeground: the single direct child wins; grandchildren don't count" {
    const entries = [_]Entry{
        .{ .pid = 100, .ppid = 1, .name = "cmd.exe", .created = 5 },
        .{ .pid = 200, .ppid = 100, .name = "node.exe", .created = 8 },
        .{ .pid = 300, .ppid = 200, .name = "git.exe", .created = 9 },
    };
    try std.testing.expectEqual(@as(?u32, 200), pickForeground(&entries, 100));
}

test "pickForeground: multiple children pick the most recently created" {
    const entries = [_]Entry{
        .{ .pid = 200, .ppid = 100, .name = "svc.exe", .created = 3 },
        .{ .pid = 201, .ppid = 100, .name = "ping.exe", .created = 7 },
        .{ .pid = 202, .ppid = 100, .name = "old.exe", .created = 1 },
    };
    try std.testing.expectEqual(@as(?u32, 201), pickForeground(&entries, 100));
}

test "pickForeground: console infrastructure never counts as the command" {
    const entries = [_]Entry{
        .{ .pid = 200, .ppid = 100, .name = "conhost.exe", .created = 9 },
        .{ .pid = 201, .ppid = 100, .name = "OpenConsole.exe", .created = 8 },
    };
    try std.testing.expect(pickForeground(&entries, 100) == null);

    const mixed = [_]Entry{
        .{ .pid = 200, .ppid = 100, .name = "conhost.exe", .created = 9 },
        .{ .pid = 201, .ppid = 100, .name = "claude.exe", .created = 2 },
    };
    try std.testing.expectEqual(@as(?u32, 201), pickForeground(&mixed, 100));
}

test "pickForeground: a child with unknown creation time still counts" {
    const entries = [_]Entry{
        .{ .pid = 200, .ppid = 100, .name = "x.exe", .created = 0 },
    };
    try std.testing.expectEqual(@as(?u32, 200), pickForeground(&entries, 100));
}

test "normalizeCmdline: NUL-separated argv becomes one spaced line" {
    var buf = "claude\x00--continue\x00go\x00".*;
    try std.testing.expectEqualStrings("claude --continue go", normalizeCmdline(&buf));
}

test "normalizeCmdline: empty and all-NUL images trim to nothing" {
    var empty = "".*;
    try std.testing.expectEqualStrings("", normalizeCmdline(&empty));
    var nuls = "\x00\x00".*;
    try std.testing.expectEqualStrings("", normalizeCmdline(&nuls));
}

test "queryWindows: our own shell-less process reports an idle prompt or a child" {
    // Smoke only: the test runner's direct children are unpredictable, but the
    // call must never crash and must return a well-formed tri-state.
    if (comptime builtin.os.tag != .windows) return error.SkipZigTest;
    const alloc = std.testing.allocator;
    const pid = std.os.windows.GetCurrentProcessId();
    if (queryWindows(alloc, pid)) |q| switch (q) {
        .none => {},
        .cmd => |c| alloc.free(c),
    };
}

test "childrenFromProcessInformation: keeps the direct children of the asked shells, drops conhost, refuses a malformed table (T3023)" {
    if (comptime builtin.os.tag != .windows) return error.SkipZigTest;
    const alloc = std.testing.allocator;
    const Info = proc.SystemProcessInformationHead;
    const stride = 160;
    var buf: [stride * 5]u8 align(8) = @splat(0);
    var conhost = std.unicode.utf8ToUtf16LeStringLiteral("conhost.exe").*;
    // pid, ppid, created, conhost?
    const rows = [_]struct { u32, u32, i64, bool }{
        .{ 100, 4, 1, false }, // shell A
        .{ 200, 4, 2, false }, // shell B
        .{ 101, 100, 50, false }, // A's command
        .{ 102, 100, 90, true }, // A's console host: never the foreground
        .{ 201, 300, 70, false }, // a child of a shell nobody asked about
    };
    for (rows, 0..) |r, i| {
        const info: *Info = @ptrCast(@alignCast(&buf[i * stride]));
        info.NextEntryOffset = if (i + 1 < rows.len) stride else 0;
        info.UniqueProcessId = r[0];
        info.InheritedFromUniqueProcessId = r[1];
        info.CreateTime = r[2];
        if (r[3]) info.ImageName = .{
            .Length = conhost.len * 2,
            .MaximumLength = conhost.len * 2,
            .Buffer = &conhost,
        };
    }
    const t = childrenFromProcessInformation(alloc, &buf, &.{ 100, 200 }).?;
    defer t.deinit(alloc);
    try std.testing.expectEqual(@as(usize, 1), t.entries.len);
    try std.testing.expectEqual(@as(?u32, 101), pickForeground(t.entries, 100));
    try std.testing.expectEqual(@as(?u32, null), pickForeground(t.entries, 200));

    const first: *Info = @ptrCast(@alignCast(&buf[0]));
    first.NextEntryOffset = stride * 5;
    try std.testing.expect(childrenFromProcessInformation(alloc, &buf, &.{100}) == null);
    first.NextEntryOffset = stride + 4;
    try std.testing.expect(childrenFromProcessInformation(alloc, &buf, &.{100}) == null);
}
