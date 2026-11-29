//! A starting folder per shell (T3770, split from T3754).
//!
//! `shell-working-directory = <shell>=<folder>` (repeatable) names the folder
//! a pane opened on `<shell>` starts in when nothing else gives it one - no
//! `--working-directory`, nothing inherited from a pane of the same shell
//! family (`shell_family.inherit`). `<shell>` is spelled the way `--shell`
//! takes it: `pwsh.exe`, `pwsh`, `C:\Program Files\PowerShell\7\pwsh.exe`,
//! `cmd`, `wsl:Ubuntu`, or a bare `wsl` (any distro without its own entry).
//!
//! The folder follows the shell's family: a WSL shell takes a Linux path
//! (`/srv/app`, `~`, `~/src`) - it rides `wsl.exe --cd` - and a Windows shell
//! a Windows path that exists. Before this, every Windows shell started in
//! the one global `working-directory` and every WSL shell in `~`.
//!
//! Matching is by program name (`pwsh` == `pwsh.exe` == a path ending in
//! `pwsh.exe`, case-insensitive), plus the distro for WSL. A later entry for
//! the same shell wins, as a later value does for every other key.
//!
//! Pure: no win32, no filesystem (the existence check is a callback), so the
//! none lane tests every rule.

const std = @import("std");
const Allocator = std.mem.Allocator;
const shell_family = @import("shell_family.zig");

pub const Family = shell_family.Family;

/// One `<shell>=<folder>` value, split at its first `=` (a folder may hold
/// one; a shell spec never does). Both halves trimmed. Null when either half
/// is empty or there is no `=`.
pub const Entry = struct {
    shell: []const u8,
    folder: []const u8,

    pub fn parse(raw: []const u8) ?Entry {
        const eq = std.mem.indexOfScalar(u8, raw, '=') orelse return null;
        const shell = trimQuotes(std.mem.trim(u8, raw[0..eq], " \t"));
        const folder = trimQuotes(std.mem.trim(u8, raw[eq + 1 ..], " \t"));
        if (shell.len == 0 or folder.len == 0) return null;
        return .{ .shell = shell, .folder = folder };
    }
};

fn trimQuotes(s: []const u8) []const u8 {
    if (s.len >= 2 and s[0] == '"' and s[s.len - 1] == '"') return s[1 .. s.len - 1];
    return s;
}

/// Which shell a pane runs, for matching: its program's base name without
/// `.exe` (`pwsh`, `cmd`, `wsl`, `bash`) and, for WSL, the distro (`-d`).
pub const Identity = struct {
    program: []const u8,
    distro: ?[]const u8 = null,

    pub fn family(self: Identity) Family {
        return shell_family.ofProgram(self.program);
    }

    fn eql(a: Identity, b: Identity) bool {
        if (!std.ascii.eqlIgnoreCase(a.program, b.program)) return false;
        const ad = a.distro orelse return b.distro == null;
        const bd = b.distro orelse return false;
        return std.ascii.eqlIgnoreCase(ad, bd);
    }
};

fn programName(p: []const u8) []const u8 {
    const t = trimQuotes(std.mem.trim(u8, p, " \t"));
    const i = std.mem.lastIndexOfAny(u8, t, "/\\");
    var base = if (i) |n| t[n + 1 ..] else t;
    if (std.ascii.endsWithIgnoreCase(base, ".exe")) base = base[0 .. base.len - 4];
    return base;
}

/// The identity of a shell spec as `--shell` and this key take it.
pub fn ofSpec(spec: []const u8) Identity {
    const s = std.mem.trim(u8, spec, " \t");
    if (s.len > 4 and std.ascii.startsWithIgnoreCase(s, "wsl:")) {
        const d = std.mem.trim(u8, s[4..], " \t");
        if (d.len > 0) return .{ .program = "wsl", .distro = d };
    }
    return .{ .program = programName(s) };
}

/// The identity of a launch argv: `argv[0]`'s program, plus `-d` /
/// `--distribution <name>` for WSL.
pub fn ofArgv(argv: anytype) ?Identity {
    if (argv.len == 0) return null;
    const program = programName(argv[0]);
    if (program.len == 0) return null;
    var id: Identity = .{ .program = program };
    if (std.ascii.eqlIgnoreCase(program, "wsl")) {
        var i: usize = 1;
        while (i + 1 < argv.len) : (i += 1) {
            if (std.mem.eql(u8, argv[i], "-d") or std.mem.eql(u8, argv[i], "--distribution")) {
                id.distro = argv[i + 1];
                break;
            }
        }
    }
    return id;
}

/// Split a command line the way the Windows exec path splits a `.shell`
/// command (whitespace; a leading quoted program is kept whole).
pub fn splitCommandLine(alloc: Allocator, command: []const u8) Allocator.Error![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    var rest = std.mem.trim(u8, command, " \t");
    if (rest.len > 0 and rest[0] == '"') {
        if (std.mem.indexOfScalarPos(u8, rest, 1, '"')) |end| {
            try out.append(alloc, rest[1..end]);
            rest = rest[end + 1 ..];
        }
    }
    var it = std.mem.tokenizeAny(u8, rest, " \t");
    while (it.next()) |tok| try out.append(alloc, tok);
    return out.toOwnedSlice(alloc);
}

/// The folder configured for `id` among `values` (raw `<shell>=<folder>`
/// strings, file order), or null. An exact entry wins over a bare `wsl` one
/// for a distro; among equals the last wins.
pub fn find(values: anytype, id: Identity) ?[]const u8 {
    var exact: ?[]const u8 = null;
    var any_wsl: ?[]const u8 = null;
    for (values) |raw| {
        const e = Entry.parse(raw) orelse continue;
        const want = ofSpec(e.shell);
        if (want.eql(id)) {
            exact = e.folder;
        } else if (id.distro != null and want.distro == null and
            std.ascii.eqlIgnoreCase(want.program, "wsl") and
            std.ascii.eqlIgnoreCase(id.program, "wsl"))
        {
            any_wsl = e.folder;
        }
    }
    return exact orelse any_wsl;
}

/// Why `folder` cannot be a `family` shell's starting folder, or null. A WSL
/// folder is a Linux path (`/...`, `~`, `~/...`); a Windows folder is a drive
/// or UNC path that `exists` (the caller's filesystem check).
pub fn folderProblem(
    family: Family,
    folder: []const u8,
    ctx: anytype,
    comptime exists: fn (@TypeOf(ctx), []const u8) bool,
) ?[]const u8 {
    const f = std.mem.trim(u8, folder, " \t");
    if (f.len == 0) return "Enter a folder.";
    return switch (family) {
        .wsl => if (f[0] == '/' or (f[0] == '~' and (f.len == 1 or f[1] == '/')))
            null
        else
            "A WSL shell starts in a Linux folder: /path, ~ or ~/path.",
        .windows => if (!shell_family.isWindowsPath(f))
            "A Windows shell starts in a full Windows folder, like C:\\src."
        else if (!exists(ctx, f))
            "That folder doesn't exist."
        else
            null,
    };
}

/// T3905: what Settings says under a WSL folder on a Windows drive. A
/// warning, never a refusal - the folder saves and is used.
pub const windows_drive_warning = "This folder is on a Windows drive, so Linux tools run much slower there. A folder in your Linux home (~/...) is faster.";

/// Whether the Linux `folder` is a Windows drive as WSL mounts it by default:
/// `/mnt/<one letter>` or below it. That path goes through the 9P drive
/// bridge, which makes git, npm and builds many times slower than the
/// distro's own disk. A string check only: a distro's `[automount] root` can
/// move the mounts, and reading its `/etc/wsl.conf` would start WSL.
pub fn onWindowsDrive(folder: []const u8) bool {
    const f = std.mem.trim(u8, folder, " \t");
    const prefix = "/mnt/";
    if (!std.mem.startsWith(u8, f, prefix)) return false;
    const rest = f[prefix.len..];
    if (rest.len == 0 or !std.ascii.isAlphabetic(rest[0])) return false;
    return rest.len == 1 or rest[1] == '/';
}

/// What to warn about `folder` as a `family` shell's starting folder, or
/// null. Only a WSL folder on a Windows drive warns (T3905).
pub fn folderWarning(family: Family, folder: []const u8) ?[]const u8 {
    return switch (family) {
        .wsl => if (onWindowsDrive(folder)) windows_drive_warning else null,
        .windows => null,
    };
}

/// `folderWarning` for a `<shell>=<folder>` value; null for a malformed one
/// (that is `valueProblem`'s to report).
pub fn valueWarning(raw: []const u8) ?[]const u8 {
    const e = Entry.parse(raw) orelse return null;
    return folderWarning(ofSpec(e.shell).family(), e.folder);
}

/// Why `raw` cannot be a `shell-working-directory` value, or null: the
/// `<shell>=<folder>` shape, then the folder for that shell's family.
pub fn valueProblem(
    raw: []const u8,
    ctx: anytype,
    comptime exists: fn (@TypeOf(ctx), []const u8) bool,
) ?[]const u8 {
    const e = Entry.parse(raw) orelse
        return "Write it as shell=folder, like wsl:Ubuntu=~/src or pwsh.exe=C:\\src.";
    return folderProblem(ofSpec(e.shell).family(), e.folder, ctx, exists);
}

/// Whether `raw` is a bare folder rather than a `<shell>=<folder>` value: no
/// `=`, or a path in front of the first one (`/`, `~` or a drive letter - a
/// shell spec never starts that way, a folder may hold an `=`).
fn isBareFolder(raw: []const u8) bool {
    const v = trimQuotes(std.mem.trim(u8, raw, " \t"));
    if (std.mem.indexOfScalar(u8, v, '=') == null) return true;
    if (v.len > 0 and (v[0] == '/' or v[0] == '~')) return true;
    return v.len >= 3 and std.ascii.isAlphabetic(v[0]) and v[1] == ':' and (v[2] == '\\' or v[2] == '/');
}

/// T3907: the `shell-working-directory` value for what was typed in
/// Settings. The user types only the folder: a bare folder gets the shell
/// new windows open (`command`, the live command line - `wsl.exe -d Ubuntu
/// --cd ~` is `wsl:Ubuntu`, `C:\...\pwsh.exe -NoLogo` is `pwsh`), written
/// into `buf`. A value that already names its shell comes back unchanged.
/// Null when `command` names no program (nothing to tie the folder to).
pub fn qualify(alloc: Allocator, buf: []u8, typed: []const u8, command: []const u8) Allocator.Error!?[]const u8 {
    const v = std.mem.trim(u8, typed, " \t");
    if (!isBareFolder(v)) return v;
    const argv = try splitCommandLine(alloc, command);
    defer alloc.free(argv);
    const id = ofArgv(argv) orelse return null;
    const folder = trimQuotes(v);
    return (if (id.distro) |d|
        std.fmt.bufPrint(buf, "wsl:{s}={s}", .{ d, folder })
    else
        std.fmt.bufPrint(buf, "{s}={s}", .{ id.program, folder })) catch null;
}

/// T3909: the `--shell` spec of the WSL shell the `command` line runs
/// (`wsl.exe -d Ubuntu --cd ~` is `wsl:Ubuntu`, a bare `wsl.exe` is `wsl`),
/// written into `buf` - the name its `shell-working-directory` entry is keyed
/// by. Null for a Windows shell, an empty command, or a `buf` too small.
pub fn wslSpecOf(alloc: Allocator, buf: []u8, command: []const u8) Allocator.Error!?[]const u8 {
    const argv = try splitCommandLine(alloc, command);
    defer alloc.free(argv);
    const id = ofArgv(argv) orelse return null;
    if (id.family() != .wsl) return null;
    return (if (id.distro) |d|
        std.fmt.bufPrint(buf, "wsl:{s}", .{d})
    else
        std.fmt.bufPrint(buf, "wsl", .{})) catch null;
}

/// T3909: the `shell-working-directory` values (file order) with `spec`'s own
/// folder set to `folder`. Every entry for exactly that shell is dropped and
/// `spec=folder` appended, so the row Settings shows is the one in effect;
/// entries for other shells keep their place. `folder` null means "back to
/// the default": the entries are dropped, and only when a broader one would
/// still apply (a bare `wsl` entry, for a distro) and is not `~` is `spec=~`
/// appended, so the shell really does start at home. Allocated in `alloc`
/// (an arena in every caller).
pub fn withFolder(
    alloc: Allocator,
    values: []const []const u8,
    spec: []const u8,
    folder: ?[]const u8,
) Allocator.Error![]const []const u8 {
    const id = ofSpec(spec);
    var out: std.ArrayList([]const u8) = .empty;
    for (values) |v| {
        if (Entry.parse(v)) |e| if (ofSpec(e.shell).eql(id)) continue;
        try out.append(alloc, v);
    }
    const want: ?[]const u8 = if (folder) |f| std.mem.trim(u8, f, " \t") else blk: {
        const still = find(out.items, id) orelse break :blk null;
        break :blk if (std.mem.eql(u8, still, "~")) null else "~";
    };
    if (want) |f| try out.append(alloc, try std.fmt.allocPrint(alloc, "{s}={s}", .{ spec, f }));
    return out.toOwnedSlice(alloc);
}

// ---------------------------------------------------------------------
// The Settings table (T3910): Terminal > Shell > "Starting folder per
// shell" shows the key as shell | folder rows instead of asking the user
// to type `shell=folder`. The rules below are what its cells read and write.
// ---------------------------------------------------------------------

/// Whether two shell specs name the same shell (`pwsh` and `pwsh.exe`,
/// `wsl:Ubuntu` and `WSL:ubuntu`).
pub fn sameShell(a: []const u8, b: []const u8) bool {
    return ofSpec(a).eql(ofSpec(b));
}

/// One row of the table: a shell and the folder in effect for it. `spec`
/// is empty for a value that is not `shell=folder` at all; `folder` then
/// holds its raw text, so the row still shows and can be removed. `last` is
/// the file index of the entry the row shows.
pub const TableRow = struct {
    spec: []const u8,
    folder: []const u8,
    last: usize,
};

/// The table's rows for `values` (file order): one per shell, in the order
/// each shell first appears, holding the folder in effect (the last entry
/// for it wins, as `find` reads it). Allocated in `alloc`.
pub fn tableRows(alloc: Allocator, values: []const []const u8) Allocator.Error![]TableRow {
    var out: std.ArrayList(TableRow) = .empty;
    outer: for (values, 0..) |raw, i| {
        const e = Entry.parse(raw) orelse {
            try out.append(alloc, .{ .spec = "", .folder = std.mem.trim(u8, raw, " \t"), .last = i });
            continue;
        };
        for (out.items) |*row| if (row.spec.len > 0 and sameShell(row.spec, e.shell)) {
            row.* = .{ .spec = e.shell, .folder = e.folder, .last = i };
            continue :outer;
        };
        try out.append(alloc, .{ .spec = e.shell, .folder = e.folder, .last = i });
    }
    return out.toOwnedSlice(alloc);
}

/// `values` without `row`: every entry for its shell, or - for a malformed
/// row - that one value.
pub fn withoutRow(alloc: Allocator, values: []const []const u8, row: TableRow) Allocator.Error![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    for (values, 0..) |v, i| {
        if (row.spec.len == 0) {
            if (i == row.last) continue;
        } else if (Entry.parse(v)) |e| if (sameShell(e.shell, row.spec)) continue;
        try out.append(alloc, v);
    }
    return out.toOwnedSlice(alloc);
}

/// `values` with one row set to `spec=folder`, in place: the row being
/// edited is `at` (its spec; null for a new row). The entry lands where the
/// first entry for `at` - or, for a new row, for `spec` - already is, so
/// editing a cell never moves its row; with neither, it is appended. Every
/// other entry for either shell is dropped, so a shell never has two rows.
pub fn withRow(
    alloc: Allocator,
    values: []const []const u8,
    at: ?[]const u8,
    spec: []const u8,
    folder: []const u8,
) Allocator.Error![]const []const u8 {
    const line = try std.fmt.allocPrint(alloc, "{s}={s}", .{ std.mem.trim(u8, spec, " \t"), std.mem.trim(u8, folder, " \t") });
    const anchor = at orelse spec;
    var out: std.ArrayList([]const u8) = .empty;
    var placed = false;
    for (values) |v| {
        const e = Entry.parse(v) orelse {
            try out.append(alloc, v);
            continue;
        };
        const is_anchor = sameShell(e.shell, anchor);
        if (!is_anchor and !sameShell(e.shell, spec)) {
            try out.append(alloc, v);
            continue;
        }
        if (is_anchor and !placed) {
            try out.append(alloc, line);
            placed = true;
        }
    }
    if (!placed) try out.append(alloc, line);
    return out.toOwnedSlice(alloc);
}

/// `argv` with a WSL `--cd ~` (the default home, T3749) replaced by
/// `folder`, or null when the argv already names another folder or has no
/// `--cd` to replace. Allocated in `alloc` (an arena in every caller).
pub fn withWslFolder(
    alloc: Allocator,
    argv: anytype,
    folder: []const u8,
) Allocator.Error!?[]const [:0]const u8 {
    var at: ?usize = null;
    for (argv, 0..) |a, i| if (std.mem.eql(u8, a, "--cd") and i + 1 < argv.len) {
        at = i + 1;
    };
    const i = at orelse return null;
    if (!std.mem.eql(u8, argv[i], "~")) return null;
    const out = try alloc.alloc([:0]const u8, argv.len);
    for (argv, 0..) |a, n| out[n] = try alloc.dupeZ(u8, if (n == i) folder else a);
    return out;
}

/// `argv` starting in `folder` (T3772): a WSL shell's default `--cd ~`
/// replaced the way `withWslFolder` does, or, for an interactive `wsl.exe`
/// that names no folder at all (`wsl.exe`, `wsl.exe -d Ubuntu`), `--cd
/// <folder>` appended. Null when the argv already names another folder, or
/// runs a command - any word that is not one of wsl.exe's own options starts
/// the command line, and a `--cd` after it would be that command's argument.
pub fn withWslStartFolder(
    alloc: Allocator,
    argv: anytype,
    folder: []const u8,
) Allocator.Error!?[]const [:0]const u8 {
    if (try withWslFolder(alloc, argv, folder)) |out| return out;
    if (argv.len == 0) return null;
    var i: usize = 1;
    while (i < argv.len) : (i += 1) {
        const a: []const u8 = argv[i];
        const takes_value = for ([_][]const u8{ "-d", "--distribution", "-u", "--user", "--shell-type" }) |o| {
            if (std.mem.eql(u8, a, o)) break true;
        } else false;
        if (takes_value) {
            if (i + 1 >= argv.len) return null;
            i += 1;
            continue;
        }
        if (std.mem.eql(u8, a, "--system")) continue;
        // `--cd` (already a folder), `-e`/`--exec`/`--` (a command) or a
        // command word: not ours to add to.
        return null;
    }
    const out = try alloc.alloc([:0]const u8, argv.len + 2);
    for (argv, 0..) |a, n| out[n] = try alloc.dupeZ(u8, a);
    out[argv.len] = try alloc.dupeZ(u8, "--cd");
    out[argv.len + 1] = try alloc.dupeZ(u8, folder);
    return out;
}

/// The folder a new pane on a `family` shell starts in when nothing asked for
/// one and nothing was inherited (T3906): its `shell-working-directory` entry
/// (`found`), else - for a WSL shell - the distro's `~`. Null for a Windows
/// shell with no entry, which keeps the global `working-directory`.
///
/// The `~` is the fix: a WSL shell with no folder in its argv (`wsl.exe`,
/// `wsl.exe -d Ubuntu`) started in the `/mnt/c` mirror of the pane's Windows
/// process folder - the home folder, the launch folder, a chosen Windows
/// folder - which is the opposite of "this window is Linux".
pub fn startFolder(family: Family, found: ?[]const u8) ?[]const u8 {
    return switch (family) {
        .windows => found,
        .wsl => found orelse "~",
    };
}

/// `argv` back as the whitespace-split command line `splitCommandLine`
/// reads: the program quoted when it holds a space. Null when any later word
/// holds whitespace - that line would split it in two.
pub fn joinCommandLine(alloc: Allocator, argv: []const [:0]const u8) Allocator.Error!?[:0]const u8 {
    var out: std.ArrayList(u8) = .empty;
    for (argv, 0..) |a, i| {
        const spaced = std.mem.indexOfAny(u8, a, " \t") != null;
        if (i > 0) try out.append(alloc, ' ');
        if (spaced) {
            if (i > 0) return null;
            try out.append(alloc, '"');
            try out.appendSlice(alloc, a);
            try out.append(alloc, '"');
        } else try out.appendSlice(alloc, a);
    }
    return try out.toOwnedSliceSentinel(alloc, 0);
}

test "T3909 wslSpecOf names the WSL shell a command runs, and nothing else" {
    var b: [64]u8 = undefined;
    const a = std.testing.allocator;
    try std.testing.expectEqualStrings("wsl:Ubuntu", (try wslSpecOf(a, &b, "wsl.exe -d Ubuntu --cd ~")).?);
    try std.testing.expectEqualStrings("wsl", (try wslSpecOf(a, &b, "C:\\stub\\wsl.exe")).?);
    try std.testing.expectEqualStrings("wsl:Debian", (try wslSpecOf(a, &b, "\"C:\\Windows\\System32\\wsl.exe\" --distribution Debian")).?);
    try std.testing.expect((try wslSpecOf(a, &b, "pwsh.exe -NoLogo")) == null);
    try std.testing.expect((try wslSpecOf(a, &b, "")) == null);
}

test "T3909 withFolder: one entry for the shell, others kept, home drops it" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const vals = [_][]const u8{ "wsl=/home/x/wip", "pwsh.exe=C:\\src", "wsl = ~/git" };
    // Every bare-wsl entry is replaced by the one typed; pwsh keeps its place.
    const set = try withFolder(a, &vals, "wsl", "~/src2");
    try std.testing.expectEqual(@as(usize, 2), set.len);
    try std.testing.expectEqualStrings("pwsh.exe=C:\\src", set[0]);
    try std.testing.expectEqualStrings("wsl=~/src2", set[1]);
    try std.testing.expectEqualStrings("~/src2", find(set, ofSpec("wsl")).?);
    // Home: the entries go, nothing is added (the default is already ~).
    const home = try withFolder(a, &vals, "wsl", null);
    try std.testing.expectEqual(@as(usize, 1), home.len);
    try std.testing.expect(find(home, ofSpec("wsl")) == null);
    // A distro under a broader bare-wsl entry: home writes an explicit ~.
    const d = try withFolder(a, &vals, "wsl:Ubuntu", null);
    try std.testing.expectEqualStrings("wsl:Ubuntu=~", d[d.len - 1]);
    try std.testing.expectEqualStrings("~", find(d, ofSpec("wsl:Ubuntu")).?);
    // A distro's own entry, matched however its case is spelled.
    const own = [_][]const u8{"WSL:ubuntu=/srv"};
    const o = try withFolder(a, &own, "wsl:Ubuntu", "/opt");
    try std.testing.expectEqual(@as(usize, 1), o.len);
    try std.testing.expectEqualStrings("wsl:Ubuntu=/opt", o[0]);
}

test "T3910 tableRows: one row per shell, first-seen order, last folder wins" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const vals = [_][]const u8{ "wsl:Ubuntu=~/src", "pwsh.exe=C:\\src", "junk", "WSL:ubuntu=/opt" };
    const rows = try tableRows(a, &vals);
    try std.testing.expectEqual(@as(usize, 3), rows.len);
    try std.testing.expectEqualStrings("WSL:ubuntu", rows[0].spec);
    try std.testing.expectEqualStrings("/opt", rows[0].folder);
    try std.testing.expectEqual(@as(usize, 3), rows[0].last);
    try std.testing.expectEqualStrings("pwsh.exe", rows[1].spec);
    // A malformed value is a row of its own, with no shell.
    try std.testing.expectEqualStrings("", rows[2].spec);
    try std.testing.expectEqualStrings("junk", rows[2].folder);
    try std.testing.expect(sameShell("pwsh", "pwsh.exe"));
    try std.testing.expect(!sameShell("wsl", "wsl:Ubuntu"));
}

test "T3910 withRow edits in place, adds at the end, never two rows for a shell" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const vals = [_][]const u8{ "wsl:Ubuntu=~/src", "pwsh.exe=C:\\src", "wsl:ubuntu=/opt" };
    // A folder edit keeps the row's place and folds its duplicate.
    const f = try withRow(a, &vals, "wsl:Ubuntu", "wsl:Ubuntu", "~/git");
    try std.testing.expectEqual(@as(usize, 2), f.len);
    try std.testing.expectEqualStrings("wsl:Ubuntu=~/git", f[0]);
    try std.testing.expectEqualStrings("pwsh.exe=C:\\src", f[1]);
    // A new row is appended.
    const n = try withRow(a, &vals, null, "cmd.exe", "C:\\w");
    try std.testing.expectEqualStrings("cmd.exe=C:\\w", n[n.len - 1]);
    try std.testing.expectEqual(@as(usize, 4), n.len);
    // A new row for a shell already listed replaces that row, in its place.
    const d = try withRow(a, &vals, null, "pwsh", "D:\\x");
    try std.testing.expectEqual(@as(usize, 3), d.len);
    try std.testing.expectEqualStrings("pwsh=D:\\x", d[1]);
    // Changing a row's shell to one listed elsewhere leaves one row.
    const s = try withRow(a, &vals, "pwsh.exe", "wsl:Ubuntu", "~");
    try std.testing.expectEqual(@as(usize, 1), s.len);
    try std.testing.expectEqualStrings("wsl:Ubuntu=~", s[0]);
    // Removing a row drops every entry for its shell; a malformed row its value.
    const r = try withoutRow(a, &vals, .{ .spec = "WSL:ubuntu", .folder = "/opt", .last = 2 });
    try std.testing.expectEqual(@as(usize, 1), r.len);
    try std.testing.expectEqualStrings("pwsh.exe=C:\\src", r[0]);
    const junk = [_][]const u8{ "x", "pwsh=C:\\a" };
    const j = try withoutRow(a, &junk, .{ .spec = "", .folder = "x", .last = 0 });
    try std.testing.expectEqual(@as(usize, 1), j.len);
}

test "joinCommandLine round-trips through splitCommandLine" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const line = (try joinCommandLine(arena, &.{ "C:\\Program Files\\x\\wsl.exe", "-d", "Ubuntu", "--cd", "/srv" })).?;
    try std.testing.expectEqualStrings("\"C:\\Program Files\\x\\wsl.exe\" -d Ubuntu --cd /srv", line);
    const back = try splitCommandLine(arena, line);
    try std.testing.expectEqual(@as(usize, 5), back.len);
    try std.testing.expectEqualStrings("C:\\Program Files\\x\\wsl.exe", back[0]);
    try std.testing.expect((try joinCommandLine(arena, &.{ "wsl.exe", "--cd", "/my src" })) == null);
}

const testing = std.testing;
const A = []const []const u8;

const Fake = struct {
    fn yes(_: void, _: []const u8) bool {
        return true;
    }
    fn no(_: void, _: []const u8) bool {
        return false;
    }
};

test "Entry.parse splits at the first =, trims, and refuses a half" {
    const e = Entry.parse(" wsl:Ubuntu = ~/src ").?;
    try testing.expectEqualStrings("wsl:Ubuntu", e.shell);
    try testing.expectEqualStrings("~/src", e.folder);
    const q = Entry.parse("\"C:\\Program Files\\PowerShell\\7\\pwsh.exe\"=C:\\a=b").?;
    try testing.expectEqualStrings("C:\\Program Files\\PowerShell\\7\\pwsh.exe", q.shell);
    try testing.expectEqualStrings("C:\\a=b", q.folder);
    try testing.expect(Entry.parse("pwsh.exe") == null);
    try testing.expect(Entry.parse("=C:\\src") == null);
    try testing.expect(Entry.parse("pwsh=") == null);
}

test "ofSpec / ofArgv name the same shell however it is spelled" {
    const pw = ofSpec("pwsh.exe");
    try testing.expect(pw.eql(ofSpec("PWSH")));
    try testing.expect(pw.eql(ofSpec("C:\\Program Files\\PowerShell\\7\\pwsh.exe")));
    try testing.expect(pw.eql(ofArgv(@as(A, &.{ "C:\\Program Files\\PowerShell\\7\\pwsh.exe", "-NoLogo" })).?));
    const ub = ofSpec("wsl:Ubuntu");
    try testing.expect(ub.eql(ofArgv(@as(A, &.{ "wsl.exe", "-d", "ubuntu", "--cd", "~" })).?));
    try testing.expect(ub.eql(ofArgv(@as(A, &.{ "C:\\Windows\\System32\\wsl.exe", "--distribution", "Ubuntu" })).?));
    try testing.expect(!ub.eql(ofArgv(@as(A, &.{ "wsl.exe", "--cd", "~" })).?));
    try testing.expect(ofSpec("wsl").eql(ofArgv(@as(A, &.{ "wsl.exe", "--cd", "~" })).?));
    try testing.expect(!pw.eql(ofSpec("powershell.exe")));
    try testing.expectEqual(Family.wsl, ub.family());
    try testing.expectEqual(Family.windows, pw.family());
    try testing.expect(ofArgv(@as(A, &.{})) == null);
}

test "splitCommandLine keeps a quoted program whole" {
    const a = testing.allocator;
    const got = try splitCommandLine(a, "\"C:\\Program Files\\PowerShell\\7\\pwsh.exe\" -NoLogo");
    defer a.free(got);
    try testing.expectEqual(@as(usize, 2), got.len);
    try testing.expectEqualStrings("C:\\Program Files\\PowerShell\\7\\pwsh.exe", got[0]);
    const w = try splitCommandLine(a, "  wsl.exe -d Ubuntu  --cd ~ ");
    defer a.free(w);
    try testing.expectEqual(@as(usize, 5), w.len);
    try testing.expect(ofSpec("wsl:Ubuntu").eql(ofArgv(w).?));
}

test "find: exact entry, then a bare wsl entry for a distro, last wins" {
    const values = [_][]const u8{
        "pwsh.exe=C:\\one",
        "wsl=~/any",
        "garbage",
        "PWSH=C:\\two",
        "wsl:Ubuntu=/srv/app",
    };
    try testing.expectEqualStrings("C:\\two", find(&values, ofSpec("pwsh")).?);
    try testing.expectEqualStrings("/srv/app", find(&values, ofSpec("wsl:ubuntu")).?);
    try testing.expectEqualStrings("~/any", find(&values, ofSpec("wsl:Debian")).?);
    try testing.expectEqualStrings("~/any", find(&values, ofArgv(@as(A, &.{ "wsl.exe", "--cd", "~" })).?).?);
    try testing.expect(find(&values, ofSpec("cmd.exe")) == null);
    try testing.expect(find(@as(A, &.{}), ofSpec("pwsh")) == null);
}

test "folderProblem: WSL takes a Linux folder, Windows an existing Windows one" {
    try testing.expect(folderProblem(.wsl, "~", {}, Fake.no) == null);
    try testing.expect(folderProblem(.wsl, "~/src", {}, Fake.no) == null);
    try testing.expect(folderProblem(.wsl, "/srv/app", {}, Fake.no) == null);
    try testing.expect(folderProblem(.wsl, "C:\\src", {}, Fake.yes) != null);
    try testing.expect(folderProblem(.wsl, "~user", {}, Fake.yes) != null);
    try testing.expect(folderProblem(.wsl, "src", {}, Fake.yes) != null);
    try testing.expect(folderProblem(.windows, "C:\\src", {}, Fake.yes) == null);
    try testing.expect(folderProblem(.windows, "\\\\server\\share", {}, Fake.yes) == null);
    try testing.expect(folderProblem(.windows, "C:\\nope", {}, Fake.no) != null);
    try testing.expect(folderProblem(.windows, "/home/me", {}, Fake.yes) != null);
    try testing.expect(folderProblem(.windows, "~", {}, Fake.yes) != null);
    try testing.expect(folderProblem(.windows, "  ", {}, Fake.yes) != null);
}

test "valueProblem checks the shape, then the folder for the shell's family" {
    try testing.expect(valueProblem("wsl:Ubuntu=~/src", {}, Fake.no) == null);
    try testing.expect(valueProblem("pwsh.exe=C:\\src", {}, Fake.yes) == null);
    try testing.expect(valueProblem("pwsh.exe=~/src", {}, Fake.yes) != null);
    try testing.expect(valueProblem("wsl:Ubuntu=C:\\src", {}, Fake.yes) != null);
    try testing.expect(valueProblem("~/src", {}, Fake.yes) != null);
}

test "T3905 a WSL folder on a Windows drive warns, and still saves" {
    for ([_][]const u8{ "/mnt/q/git", "/mnt/c", "/mnt/q", "/mnt/c/", " /mnt/d/src/app " }) |f| {
        try testing.expectEqualStrings(windows_drive_warning, folderWarning(.wsl, f).?);
        // A warning, never a refusal.
        try testing.expect(folderProblem(.wsl, f, {}, Fake.no) == null);
    }
    for ([_][]const u8{ "~/git", "~", "/home/me/git", "/mnt/data", "/mnt/wslg", "/mnt", "/mnt/", "/srv/mnt/c", "/mnt/cd/x" }) |f|
        try testing.expect(folderWarning(.wsl, f) == null);
    // A Windows shell never warns, whatever its folder.
    try testing.expect(folderWarning(.windows, "C:\\src") == null);
    try testing.expect(folderWarning(.windows, "/mnt/c") == null);
    // As a value: the shell's family decides.
    try testing.expect(valueWarning("wsl:Ubuntu=/mnt/q/git") != null);
    try testing.expect(valueWarning("wsl=/mnt/c") != null);
    try testing.expect(valueWarning("wsl:Ubuntu=~/git") == null);
    try testing.expect(valueWarning("pwsh.exe=C:\\src") == null);
    try testing.expect(valueWarning("cmd=/mnt/c") == null);
    try testing.expect(valueWarning("garbage") == null);
}

test "T3907 qualify: a bare folder takes the shell new windows open" {
    var buf: [256]u8 = undefined;
    const a = testing.allocator;
    // WSL with a distro, the way Settings' shell row writes it.
    try testing.expectEqualStrings("wsl:Ubuntu=~/git", (try qualify(a, &buf, "~/git", "wsl.exe -d Ubuntu --cd ~")).?);
    try testing.expectEqualStrings("wsl:Ubuntu=/mnt/q/git", (try qualify(a, &buf, " /mnt/q/git ", "wsl.exe -d Ubuntu")).?);
    // WSL without a distro, and a full-path Windows shell.
    try testing.expectEqualStrings("wsl=/srv/app", (try qualify(a, &buf, "/srv/app", "C:\\Windows\\System32\\wsl.exe")).?);
    try testing.expectEqualStrings("pwsh=C:\\src", (try qualify(a, &buf, "C:\\src", "\"C:\\Program Files\\PowerShell\\7\\pwsh.exe\" -NoLogo")).?);
    // A folder holding an `=` is still a bare folder.
    try testing.expectEqualStrings("wsl:Ubuntu=/srv/a=b", (try qualify(a, &buf, "/srv/a=b", "wsl.exe -d Ubuntu")).?);
    try testing.expectEqualStrings("cmd=D:\\x=y", (try qualify(a, &buf, "D:\\x=y", "cmd.exe")).?);
    // A value that names its shell is kept as typed.
    try testing.expectEqualStrings("pwsh.exe=C:\\src", (try qualify(a, &buf, "pwsh.exe=C:\\src", "wsl.exe -d Ubuntu")).?);
    try testing.expectEqualStrings("wsl:Debian=~", (try qualify(a, &buf, "wsl:Debian=~", "cmd.exe")).?);
    // No command: nothing to tie a bare folder to.
    try testing.expect((try qualify(a, &buf, "~/git", "")) == null);
    // And the result is checked for the right family.
    try testing.expect(valueProblem((try qualify(a, &buf, "~/git", "wsl.exe -d Ubuntu")).?, {}, Fake.no) == null);
    try testing.expect(valueProblem((try qualify(a, &buf, "C:\\src", "wsl.exe -d Ubuntu")).?, {}, Fake.yes) != null);
    try testing.expect(valueProblem((try qualify(a, &buf, "~/git", "cmd.exe")).?, {}, Fake.yes) != null);
}

test "withWslFolder replaces only the default ~" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const got = (try withWslFolder(arena, @as(A, &.{ "wsl.exe", "-d", "Ubuntu", "--cd", "~" }), "/srv/app")).?;
    try testing.expectEqual(@as(usize, 5), got.len);
    try testing.expectEqualStrings("/srv/app", got[4]);
    try testing.expectEqualStrings("Ubuntu", got[2]);
    try testing.expect((try withWslFolder(arena, @as(A, &.{ "wsl.exe", "--cd", "/home/me/src" }), "/srv")) == null);
    try testing.expect((try withWslFolder(arena, @as(A, &.{"wsl.exe"}), "/srv")) == null);
    try testing.expect((try withWslFolder(arena, @as(A, &.{ "wsl.exe", "--cd" }), "/srv")) == null);
}

test "T3772 withWslStartFolder: replaces ~, appends to a folderless shell, leaves a command alone" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const home = (try withWslStartFolder(arena, @as(A, &.{ "wsl.exe", "-d", "Ubuntu", "--cd", "~" }), "/srv/app")).?;
    try testing.expectEqual(@as(usize, 5), home.len);
    try testing.expectEqualStrings("/srv/app", home[4]);

    const bare = (try withWslStartFolder(arena, @as(A, &.{"wsl.exe"}), "/srv")).?;
    try testing.expectEqual(@as(usize, 3), bare.len);
    try testing.expectEqualStrings("--cd", bare[1]);
    try testing.expectEqualStrings("/srv", bare[2]);

    const distro = (try withWslStartFolder(arena, @as(A, &.{ "wsl.exe", "-d", "Debian", "-u", "me", "--system" }), "/srv")).?;
    try testing.expectEqual(@as(usize, 8), distro.len);
    try testing.expectEqualStrings("Debian", distro[2]);
    try testing.expectEqualStrings("--cd", distro[6]);
    try testing.expectEqualStrings("/srv", distro[7]);

    // Already somewhere else, a command, or a dangling option: untouched.
    try testing.expect((try withWslStartFolder(arena, @as(A, &.{ "wsl.exe", "--cd", "/home/me" }), "/srv")) == null);
    try testing.expect((try withWslStartFolder(arena, @as(A, &.{ "wsl.exe", "-e", "htop" }), "/srv")) == null);
    try testing.expect((try withWslStartFolder(arena, @as(A, &.{ "wsl.exe", "--", "ls" }), "/srv")) == null);
    try testing.expect((try withWslStartFolder(arena, @as(A, &.{ "wsl.exe", "ls", "-l" }), "/srv")) == null);
    try testing.expect((try withWslStartFolder(arena, @as(A, &.{ "wsl.exe", "-d" }), "/srv")) == null);
    try testing.expect((try withWslStartFolder(arena, @as(A, &.{}), "/srv")) == null);
}

test "T3906 startFolder: a WSL shell starts in ~ unless its own folder says otherwise" {
    try testing.expectEqualStrings("~", startFolder(.wsl, null).?);
    try testing.expectEqualStrings("~/git", startFolder(.wsl, "~/git").?);
    try testing.expectEqualStrings("/mnt/d/src", startFolder(.wsl, "/mnt/d/src").?);
    try testing.expect(startFolder(.windows, null) == null);
    try testing.expectEqualStrings("D:\\src", startFolder(.windows, "D:\\src").?);

    // The default joins a folderless interactive argv as `--cd ~`, so no
    // Windows process folder is ever translated into `/mnt/c/...`.
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const bare = (try withWslStartFolder(arena, @as(A, &.{ "wsl.exe", "-d", "Ubuntu" }), startFolder(.wsl, null).?)).?;
    try testing.expectEqual(@as(usize, 5), bare.len);
    try testing.expectEqualStrings("--cd", bare[3]);
    try testing.expectEqualStrings("~", bare[4]);
}
