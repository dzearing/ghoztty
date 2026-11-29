//! The value logic behind the Settings window's curated controls (T2681) -
//! the win32 port of the pure halves of Mac `SettingsRowView.swift`'s
//! `SliderControl`, `NumberControl`, `MegabytesControl`, `ColorControl`,
//! `FlagsControl`, `ShellControl` and `FolderControl`.
//!
//! Everything here turns a control gesture into the value TEXT the config
//! parser accepts, or a value into what the control shows. Drawing and the
//! dialogs live in `SettingsWindow.zig`; the write itself always goes through
//! `SettingsModel`, which validates it with Ghostty's own parser.
const std = @import("std");

// ---------------------------------------------------------------------
// Slider (Mac `SliderControl`)
// ---------------------------------------------------------------------

/// `value` clamped to [min, max] and snapped to the nearest `step` from
/// `min` (SwiftUI's `Slider(in:step:)`).
pub fn snap(value: f64, min: f64, max: f64, step: f64) f64 {
    const v = std.math.clamp(value, min, max);
    if (step <= 0) return v;
    const n = @round((v - min) / step);
    return std.math.clamp(min + n * step, min, max);
}

/// Where `value` sits on the track, 0..1.
pub fn fraction(value: f64, min: f64, max: f64) f64 {
    if (max <= min) return 0;
    return std.math.clamp((value - min) / (max - min), 0, 1);
}

/// The snapped value at track position `frac` (0..1).
pub fn valueAt(frac: f64, min: f64, max: f64, step: f64) f64 {
    return snap(min + std.math.clamp(frac, 0, 1) * (max - min), min, max, step);
}

/// Mac `SliderControl.format`: three decimals, trailing zeros and point
/// trimmed (`0.7`, `0.15`, `1`). This is the text that is written.
pub fn formatValue(buf: []u8, value: f64) []const u8 {
    const text = std.fmt.bufPrint(buf, "{d:.3}", .{value}) catch return "";
    return trimZeros(text);
}

/// The slider's readout: `70%`, or with `inverted` (Dim unfocused panes,
/// where the key is the opacity a pane KEEPS) `30%`; a non-percent slider
/// shows its value.
pub fn sliderLabel(buf: []u8, value: f64, percent: bool, inverted: bool) []const u8 {
    if (!percent) return formatValue(buf, value);
    const shown = if (inverted) 1 - value else value;
    const pct: i64 = @intFromFloat(@round(shown * 100));
    return std.fmt.bufPrint(buf, "{d}%", .{pct}) catch "";
}

/// The slider's current value from its key's text, else `min` (Mac reads
/// `Double(value) ?? range.lowerBound`).
pub fn parseOr(text: []const u8, fallback: f64) f64 {
    return std.fmt.parseFloat(f64, std.mem.trim(u8, text, " \t")) catch fallback;
}

// ---------------------------------------------------------------------
// Stepper (Mac `NumberControl`)
// ---------------------------------------------------------------------

/// Mac `NumberControl.format`: a whole number without a point, else the
/// number as written (`13`, `13.5`).
pub fn formatNumber(buf: []u8, value: f64) []const u8 {
    if (value == @round(value) and @abs(value) < 1e15) {
        return std.fmt.bufPrint(buf, "{d}", .{@as(i64, @intFromFloat(value))}) catch "";
    }
    const text = std.fmt.bufPrint(buf, "{d:.6}", .{value}) catch return "";
    return trimZeros(text);
}

/// One click of the stepper's arrow: `dir` +1 or -1, clamped.
pub fn stepBy(current: f64, dir: i32, min: f64, max: f64, step: f64) f64 {
    return std.math.clamp(current + @as(f64, @floatFromInt(dir)) * step, min, max);
}

/// A typed number inside [min, max], or null (Mac shows "Enter a number
/// from MIN to MAX" and writes nothing).
pub fn parseInRange(text: []const u8, min: f64, max: f64) ?f64 {
    const v = std.fmt.parseFloat(f64, std.mem.trim(u8, text, " \t")) catch return null;
    if (std.math.isNan(v) or v < min or v > max) return null;
    return v;
}

/// Mac's inline problem for an out-of-range stepper entry.
pub fn rangeProblem(buf: []u8, min: f64, max: f64) []const u8 {
    var a: [32]u8 = undefined;
    var b: [32]u8 = undefined;
    return std.fmt.bufPrint(buf, "Enter a number from {s} to {s}", .{ formatNumber(&a, min), formatNumber(&b, max) }) catch "Enter a number in range";
}

// ---------------------------------------------------------------------
// Megabytes (Mac `MegabytesControl`)
// ---------------------------------------------------------------------

pub const megabyte: f64 = 1_000_000;

/// The MB a byte count reads as (`10000000` -> `10`, `2500000` -> `2.5`);
/// two decimals at most, as Mac's `NumberControlFormat.trim`.
pub fn bytesAsMegabytes(buf: []u8, bytes_text: []const u8) []const u8 {
    const bytes = parseOr(bytes_text, 0);
    const text = std.fmt.bufPrint(buf, "{d:.2}", .{bytes / megabyte}) catch return "";
    return trimZeros(text);
}

/// Typed megabytes as the byte count to write, or null when it is not a
/// number in 0..max (Mac: "Enter a size in megabytes, 0 to MAX").
pub fn megabytesToBytes(text: []const u8, max: f64) ?u64 {
    const mb = parseInRange(text, 0, max) orelse return null;
    return @intFromFloat(@round(mb * megabyte));
}

pub fn megabytesProblem(buf: []u8, max: f64) []const u8 {
    return std.fmt.bufPrint(buf, "Enter a size in megabytes, 0 to {d}", .{@as(i64, @intFromFloat(max))}) catch "Enter a size in megabytes";
}

/// Mac's unit caption beside the field.
pub const megabytes_unit = "MB per pane";

// ---------------------------------------------------------------------
// Color (Mac `ColorControl`)
// ---------------------------------------------------------------------

/// `#rrggbb` / `rrggbb` as 0xRRGGBB, or null (unset, a named color, or the
/// `cell-foreground` / `cell-background` words - Mac's `NSColor(hex:)`).
pub fn parseHex(text: []const u8) ?u32 {
    var t = std.mem.trim(u8, text, " \t");
    if (t.len > 0 and t[0] == '#') t = t[1..];
    if (t.len != 6) return null;
    return std.fmt.parseInt(u32, t, 16) catch null;
}

/// 0xRRGGBB as the `#rrggbb` that is written (Mac `hexString`).
pub fn formatHex(buf: *[7]u8, rgb: u32) []const u8 {
    return std.fmt.bufPrint(buf, "#{x:0>6}", .{rgb & 0xFFFFFF}) catch unreachable;
}

/// COLORREF (0x00BBGGRR, what ChooseColorW speaks) <-> 0xRRGGBB.
pub fn toColorref(rgb: u32) u32 {
    return ((rgb & 0xFF) << 16) | (rgb & 0xFF00) | ((rgb >> 16) & 0xFF);
}
pub const fromColorref = toColorref;

// ---------------------------------------------------------------------
// Flags (Mac `FlagsControl`)
// ---------------------------------------------------------------------

/// Whether `flag` is on in a packed-flags value (`cursor,no-sudo,title`);
/// null when the value does not name it.
pub fn flagState(value: []const u8, flag: []const u8) ?bool {
    var result: ?bool = null;
    var it = std.mem.splitScalar(u8, value, ',');
    while (it.next()) |raw| {
        const part = std.mem.trim(u8, raw, " \t");
        if (part.len == 0) continue;
        if (std.mem.startsWith(u8, part, "no-")) {
            if (std.mem.eql(u8, part[3..], flag)) result = false;
        } else if (std.mem.eql(u8, part, flag)) result = true;
    }
    return result;
}

/// The value with `flag` set to `on` and EVERY schema flag written
/// explicitly, in schema order (Mac writes `options.map { (on ? "" : "no-")
/// + $0 }.joined(",")`). A flag the value does not name is written off, as
/// Mac's `set[flag] ?? false`.
pub fn composeFlags(alloc: std.mem.Allocator, options: []const []const u8, value: []const u8, flag: []const u8, on: bool) std.mem.Allocator.Error![]u8 {
    var out: std.ArrayListUnmanaged(u8) = .empty;
    errdefer out.deinit(alloc);
    for (options, 0..) |o, i| {
        if (i > 0) try out.append(alloc, ',');
        const state = if (std.mem.eql(u8, o, flag)) on else (flagState(value, o) orelse false);
        if (!state) try out.appendSlice(alloc, "no-");
        try out.appendSlice(alloc, o);
    }
    return out.toOwnedSlice(alloc);
}

// ---------------------------------------------------------------------
// Shell (Mac `ShellControl`)
// ---------------------------------------------------------------------

/// The Windows shells offered when found (Mac lists zsh, bash, fish, nu):
/// the program name a `command` line takes, and how the menu shows it.
pub const CommonShell = struct { program: []const u8, label: []const u8 };
pub const common_shells = [_]CommonShell{
    .{ .program = "pwsh.exe", .label = "PowerShell 7 (pwsh.exe)" },
    .{ .program = "powershell.exe", .label = "Windows PowerShell (powershell.exe)" },
    .{ .program = "cmd.exe", .label = "Command Prompt (cmd.exe)" },
};

/// One shell a picker offers (T3750): Settings > Shell, and the per-pane
/// pickers that read the same list (command palette, the + dropdown).
pub const ShellEntry = struct {
    /// What the menu shows.
    label: []const u8,
    /// The value the `command` key takes: the program, a quoted path when it
    /// holds a space, or `wsl.exe -d <distro> --cd ~` for one distro (a bare
    /// `wsl.exe` would land in the `/mnt/c` mirror of the app's folder).
    command: []const u8,
    /// The `--shell` / `command-shell` spelling: the program or path as is,
    /// or `wsl:<distro>` (T3749), which those two already understand.
    spec: []const u8,
};

pub const git_bash_label = "Git Bash (bash.exe)";

/// Where Git for Windows puts its login bash, in the order a lookup tries:
/// the machine-wide install, the 32-bit one, then the per-user one. PATH is
/// deliberately not searched: `C:\Windows\System32\bash.exe` is WSL's
/// launcher, not Git Bash. Each base is an environment value (empty = unset).
pub fn gitBashCandidates(
    buf: *[3][std.fs.max_path_bytes]u8,
    program_files: []const u8,
    program_files_x86: []const u8,
    local_app_data: []const u8,
) [3]?[]const u8 {
    const tails = [3][]const u8{ "\\Git\\bin\\bash.exe", "\\Git\\bin\\bash.exe", "\\Programs\\Git\\bin\\bash.exe" };
    const bases = [3][]const u8{ program_files, program_files_x86, local_app_data };
    var out: [3]?[]const u8 = .{ null, null, null };
    for (bases, tails, 0..) |raw, tail, i| {
        const base = std.mem.trimRight(u8, std.mem.trim(u8, raw, " \""), "\\/");
        if (base.len == 0) continue;
        out[i] = std.fmt.bufPrint(&buf[i], "{s}{s}", .{ base, tail }) catch null;
    }
    return out;
}

/// Whether a WSL distro name can ride a `command` line, which splits on
/// whitespace and knows no quoting on Windows. WSL names are letters, digits,
/// `.`, `-` and `_`, so this only ever drops a corrupt registry entry.
pub fn distroNameUsable(name: []const u8) bool {
    if (name.len == 0) return false;
    return std.mem.indexOfAny(u8, name, " \t\"") == null;
}

/// The list every shell picker shows, in this order: the common shells that
/// were found (`found`, already filtered and in `common_shells` order), Git
/// Bash when `git_bash` names its bash.exe, then one `WSL: <distro>` per
/// installed distro (`distros`, as `wsl_distros.listInstalled` returns them).
/// Strings are allocated in `arena`.
pub fn shellCatalog(
    arena: std.mem.Allocator,
    found: []const CommonShell,
    git_bash: ?[]const u8,
    distros: []const []const u8,
) std.mem.Allocator.Error![]ShellEntry {
    var out: std.ArrayList(ShellEntry) = .empty;
    for (found) |s| try out.append(arena, .{ .label = s.label, .command = s.program, .spec = s.program });
    if (git_bash) |path| {
        const command = if (std.mem.indexOfAny(u8, path, " \t") != null)
            try std.fmt.allocPrint(arena, "\"{s}\"", .{path})
        else
            try arena.dupe(u8, path);
        try out.append(arena, .{ .label = git_bash_label, .command = command, .spec = try arena.dupe(u8, path) });
    }
    for (distros) |name| {
        if (!distroNameUsable(name)) continue;
        try out.append(arena, .{
            .label = try std.fmt.allocPrint(arena, "WSL: {s}", .{name}),
            .command = try std.fmt.allocPrint(arena, "wsl.exe -d {s} --cd ~", .{name}),
            .spec = try std.fmt.allocPrint(arena, "wsl:{s}", .{name}),
        });
    }
    return out.items;
}

/// The catalog entry a shell row's current value names, matched against the
/// form that row writes (`spec` for the scripted row, else `command`), case-
/// insensitively the way Windows matches program names.
pub fn shellEntryFor(entries: []const ShellEntry, value: []const u8, scripted: bool) ?usize {
    const v = std.mem.trim(u8, value, " \t");
    if (v.len == 0) return null;
    for (entries, 0..) |e, i| {
        const form = if (scripted) e.spec else e.command;
        if (std.ascii.eqlIgnoreCase(form, v)) return i;
    }
    return null;
}

/// The distro a `wsl:<distro>` shell spec names (T3749's `--shell` form), or
/// null for any other value. Mirrors `ipc/args.zig` `wslDistroSpec`.
pub fn wslSpecDistro(value: []const u8) ?[]const u8 {
    const v = std.mem.trim(u8, value, " \t");
    if (v.len <= 4 or !std.ascii.startsWithIgnoreCase(v, "wsl:")) return null;
    const distro = std.mem.trim(u8, v[4..], " \t");
    return if (distro.len == 0) null else distro;
}

/// The "unset" entry: what runs when the key is not in the file. On Windows
/// `command` falls back to cmd.exe (Config.finalize) and `command-shell`
/// to the `--shell` flag, then cmd.exe (IpcHandlers).
pub fn shellDefaultLabel(scripted: bool) []const u8 {
    return if (scripted) "The --shell flag, else cmd.exe" else "Default shell (cmd.exe)";
}

pub const other_shell_label = "Other\u{2026}";

/// What the per-shell folder table (T3910) shows for a row's shell spec, the
/// way the Shell menu names it: `wsl:Ubuntu` is "WSL: Ubuntu", a bare `wsl`
/// is every distro, `pwsh` / `C:\...\pwsh.exe` is the common shell's label, a
/// Git Bash path is Git Bash; anything else is the spec as written. May
/// write into `buf`.
pub fn shellSpecLabel(buf: []u8, spec: []const u8) []const u8 {
    const s = std.mem.trim(u8, spec, " \t\"");
    if (wslSpecDistro(s)) |d| return std.fmt.bufPrint(buf, "WSL: {s}", .{d}) catch s;
    const slash = std.mem.lastIndexOfAny(u8, s, "/\\");
    var base = if (slash) |i| s[i + 1 ..] else s;
    if (std.ascii.endsWithIgnoreCase(base, ".exe")) base = base[0 .. base.len - 4];
    if (std.ascii.eqlIgnoreCase(base, "wsl")) return wsl_any_distro_label;
    for (common_shells) |c| {
        const prog = c.program[0 .. c.program.len - 4];
        if (std.ascii.eqlIgnoreCase(base, prog)) return c.label;
    }
    if (std.ascii.eqlIgnoreCase(base, "bash") and slash != null and std.ascii.indexOfIgnoreCase(s, "git") != null) return git_bash_label;
    return s;
}

/// A bare `wsl` row: it applies to every distro without one of its own.
pub const wsl_any_distro_label = "WSL (any distro)";

/// The table's Add button, and its caption when it has no rows (T3910).
pub const shell_folder_add_label = "Add a Shell\u{2026}";
pub const shell_folder_empty_caption = "No shell has a folder of its own yet. Add one to start it somewhere other than the default.";
pub const shell_folder_bad_label = "Not readable";

test "T3910 shellSpecLabel names a row's shell the way the Shell menu does" {
    var b: [64]u8 = undefined;
    try std.testing.expectEqualStrings("WSL: Ubuntu", shellSpecLabel(&b, "wsl:Ubuntu"));
    try std.testing.expectEqualStrings(wsl_any_distro_label, shellSpecLabel(&b, "wsl.exe"));
    try std.testing.expectEqualStrings("PowerShell 7 (pwsh.exe)", shellSpecLabel(&b, "pwsh"));
    try std.testing.expectEqualStrings("PowerShell 7 (pwsh.exe)", shellSpecLabel(&b, "C:\\Program Files\\PowerShell\\7\\pwsh.exe"));
    try std.testing.expectEqualStrings("Command Prompt (cmd.exe)", shellSpecLabel(&b, "CMD.EXE"));
    try std.testing.expectEqualStrings(git_bash_label, shellSpecLabel(&b, "C:\\Program Files\\Git\\bin\\bash.exe"));
    try std.testing.expectEqualStrings("nu.exe", shellSpecLabel(&b, "nu.exe"));
}

/// The program word of a command line: the first word, or a leading
/// "quoted path".
pub fn programOf(command: []const u8) []const u8 {
    const t = std.mem.trim(u8, command, " \t");
    if (t.len == 0) return t;
    if (t[0] == '"') {
        const end = std.mem.indexOfScalarPos(u8, t, 1, '"') orelse t.len;
        return t[1..end];
    }
    const end = std.mem.indexOfAny(u8, t, " \t") orelse t.len;
    return t[0..end];
}

/// Mac `ShellControl.problem`, for Windows: null when the command's program
/// exists - an absolute path, or a name found on `path_env` (`;`-separated)
/// as written or with one of `pathext` (`.EXE;.CMD;...`). `exists` answers
/// "is this a file". A `wsl:<distro>` spec (T3750) is checked as `wsl.exe`;
/// whether that distro is installed is the caller's question.
pub fn shellProblem(
    buf: []u8,
    command: []const u8,
    path_env: []const u8,
    pathext: []const u8,
    ctx: anytype,
    comptime exists: fn (@TypeOf(ctx), []const u8) bool,
) ?[]const u8 {
    const program = if (wslSpecDistro(command) != null) "wsl.exe" else programOf(command);
    if (program.len == 0) return "Enter a shell.";
    if (isAbsolute(program)) {
        if (exists(ctx, program) or hasExtMatch(program, pathext, ctx, exists)) return null;
        return std.fmt.bufPrint(buf, "{s} isn't an executable file.", .{program}) catch "That isn't an executable file.";
    }
    if (std.mem.indexOfAny(u8, program, "\\/") == null) {
        var dirs = std.mem.splitScalar(u8, path_env, ';');
        var join: [std.fs.max_path_bytes]u8 = undefined;
        while (dirs.next()) |raw| {
            const dir = std.mem.trim(u8, std.mem.trim(u8, raw, " "), "\"");
            if (dir.len == 0) continue;
            const sep: []const u8 = if (dir[dir.len - 1] == '\\' or dir[dir.len - 1] == '/') "" else "\\";
            const full = std.fmt.bufPrint(&join, "{s}{s}{s}", .{ dir, sep, program }) catch continue;
            if (exists(ctx, full) or hasExtMatch(full, pathext, ctx, exists)) return null;
        }
    }
    return std.fmt.bufPrint(buf, "{s} isn't on your PATH.", .{program}) catch "That isn't on your PATH.";
}

fn hasExtMatch(base: []const u8, pathext: []const u8, ctx: anytype, comptime exists: fn (@TypeOf(ctx), []const u8) bool) bool {
    // A name that already carries an extension is only tried as written.
    if (std.mem.lastIndexOfScalar(u8, std.fs.path.basenameWindows(base), '.') != null) return false;
    var exts = std.mem.splitScalar(u8, pathext, ';');
    var buf: [std.fs.max_path_bytes]u8 = undefined;
    while (exts.next()) |e| {
        if (e.len == 0) continue;
        const full = std.fmt.bufPrint(&buf, "{s}{s}", .{ base, e }) catch continue;
        if (exists(ctx, full)) return true;
    }
    return false;
}

fn isAbsolute(p: []const u8) bool {
    if (p.len >= 3 and std.ascii.isAlphabetic(p[0]) and p[1] == ':' and (p[2] == '\\' or p[2] == '/')) return true;
    return std.mem.startsWith(u8, p, "\\\\");
}

// ---------------------------------------------------------------------
// Shell on Linux (T3631): the GTK seat's half of Mac `ShellControl`. The
// shell list, the default line and the PATH walk are POSIX ones: `:`-split
// PATH, `/`-rooted paths, no PATHEXT, and Mac's `isExecutableFile` test.
// ---------------------------------------------------------------------

/// The shells offered when found on PATH, in Mac's order (zsh, bash, fish,
/// nu). The row writes the absolute path the PATH walk found.
pub const posix_shells = [_][]const u8{ "zsh", "bash", "fish", "nu" };

/// The "unset" entry on Linux: `command` falls back to the login shell
/// (`$SHELL`, then the passwd entry), and `command-shell` runs a scripted
/// window's command as `$SHELL -lic`, like the Mac.
pub fn shellDefaultLabelPosix(scripted: bool) []const u8 {
    return if (scripted) "Your login shell, as -lic" else "Your login shell";
}

/// `programOf` for a POSIX `command` value: the parser's `direct:` and
/// `shell:` prefixes are not part of the program.
pub fn programOfPosix(command: []const u8) []const u8 {
    var t = std.mem.trim(u8, command, " \t");
    for ([_][]const u8{ "direct:", "shell:" }) |prefix| {
        if (std.mem.startsWith(u8, t, prefix)) t = t[prefix.len..];
    }
    return programOf(t);
}

/// The absolute path `program` resolves to: itself when it has a `/`, else
/// the first `path_env` (`:`-separated) dir that holds it. Null when no
/// such executable exists. `exists` answers "is this an executable file".
pub fn resolvePosix(
    buf: []u8,
    program: []const u8,
    path_env: []const u8,
    ctx: anytype,
    comptime exists: fn (@TypeOf(ctx), []const u8) bool,
) ?[]const u8 {
    if (program.len == 0) return null;
    if (std.mem.indexOfScalar(u8, program, '/') != null) {
        return if (exists(ctx, program)) program else null;
    }
    var dirs = std.mem.splitScalar(u8, path_env, ':');
    while (dirs.next()) |raw| {
        // An empty PATH entry is the current directory, which a shell row
        // must not depend on.
        const dir = std.mem.trim(u8, raw, " ");
        if (dir.len == 0) continue;
        const sep: []const u8 = if (dir[dir.len - 1] == '/') "" else "/";
        const full = std.fmt.bufPrint(buf, "{s}{s}{s}", .{ dir, sep, program }) catch continue;
        if (exists(ctx, full)) return full;
    }
    return null;
}

/// Mac `ShellControl.problem`, for Linux: null when the command's program
/// is an executable file - a path, or a name found on `path_env`.
pub fn shellProblemPosix(
    buf: []u8,
    command: []const u8,
    path_env: []const u8,
    ctx: anytype,
    comptime exists: fn (@TypeOf(ctx), []const u8) bool,
) ?[]const u8 {
    const program = programOfPosix(command);
    if (program.len == 0) return "Enter a shell.";
    var join: [std.fs.max_path_bytes]u8 = undefined;
    if (resolvePosix(&join, program, path_env, ctx, exists) != null) return null;
    if (std.mem.indexOfScalar(u8, program, '/') != null) {
        return std.fmt.bufPrint(buf, "{s} isn't an executable file.", .{program}) catch "That isn't an executable file.";
    }
    return std.fmt.bufPrint(buf, "{s} isn't on your PATH.", .{program}) catch "That isn't on your PATH.";
}

// ---------------------------------------------------------------------
// Folder (Mac `FolderControl`)
// ---------------------------------------------------------------------

pub const folder_home_label = "Home folder";
pub const folder_inherit_label = "Where Ghoztty was launched";
pub const folder_choose_label = "Choose Folder\u{2026}";

/// What the folder popup shows for the key's file value ("" when unset):
/// unset and `home` read as the home folder, `inherit` as where Ghoztty was
/// launched, anything else as the path with the profile folder as `~`.
pub fn folderLabel(buf: []u8, value: []const u8, home: []const u8) []const u8 {
    const v = std.mem.trim(u8, value, " \t\"");
    if (v.len == 0 or std.mem.eql(u8, v, "home")) return folder_home_label;
    if (std.mem.eql(u8, v, "inherit")) return folder_inherit_label;
    if (home.len > 0 and v.len >= home.len and std.ascii.eqlIgnoreCase(v[0..home.len], home) and
        (v.len == home.len or v[home.len] == '\\' or v[home.len] == '/'))
    {
        return std.fmt.bufPrint(buf, "~{s}", .{v[home.len..]}) catch v;
    }
    return v;
}

/// T3909: with a WSL shell for new windows the row talks Linux - the
/// distro's home instead of the Windows profile, no launch folder (it is a
/// Windows one), and a typed Linux path instead of the folder dialog.
pub const folder_linux_home_label = "Linux home (~)";
pub const folder_type_linux_label = "Type a Linux Folder\u{2026}";

/// What the WSL row shows for that shell's own folder (null when it has
/// none): the home label for none or `~`, else the Linux path as written.
pub fn linuxFolderLabel(folder: ?[]const u8) []const u8 {
    const f = std.mem.trim(u8, folder orelse "", " \t\"");
    if (f.len == 0 or std.mem.eql(u8, f, "~")) return folder_linux_home_label;
    return f;
}

// ---------------------------------------------------------------------
// Font (Mac `FontControl`, T3765)
// ---------------------------------------------------------------------
//
// `font-family` is a repeatable key: the first value is the font, the rest
// are fallbacks. Mac's row is a picker over the installed fixed-pitch
// families; a pick replaces the FIRST value of the user's file and keeps the
// fallbacks, "Default" removes the key, "+N fallback" counts the rest, and a
// primary that is not installed says so. Each platform enumerates its own
// families (fontconfig, DirectWrite); the rules are here.

/// The picker's "unset" item: Ghostty's embedded default font.
pub const font_default_label = "Default (JetBrains Mono)";

/// One picker item: the family written (`""` = Default, remove the key) and
/// what the menu shows.
pub const FontChoice = struct { value: []const u8, label: []const u8 };

/// The installed monospaced families as the picker lists them (Mac
/// `monospacedFamilies`): hidden families (a leading `.`) and blanks dropped,
/// duplicates folded, sorted. Caller frees the slice; the strings are
/// borrowed from `names`.
pub fn fontFamilies(alloc: std.mem.Allocator, names: []const []const u8) std.mem.Allocator.Error![]const []const u8 {
    var out: std.ArrayListUnmanaged([]const u8) = .empty;
    errdefer out.deinit(alloc);
    for (names) |n| {
        if (n.len == 0 or n[0] == '.') continue;
        try out.append(alloc, n);
    }
    std.mem.sort([]const u8, out.items, {}, struct {
        fn lt(_: void, a: []const u8, b: []const u8) bool {
            return std.mem.lessThan(u8, a, b);
        }
    }.lt);
    var w: usize = 0;
    for (out.items) |n| {
        if (w > 0 and std.mem.eql(u8, out.items[w - 1], n)) continue;
        out.items[w] = n;
        w += 1;
    }
    out.shrinkRetainingCapacity(w);
    return out.toOwnedSlice(alloc);
}

/// Whether `family` is in `families`, as fontconfig and DirectWrite match a
/// family name: ASCII case-insensitively.
pub fn hasFamily(families: []const []const u8, family: []const u8) bool {
    for (families) |f| if (std.ascii.eqlIgnoreCase(f, family)) return true;
    return false;
}

/// The picker's items: Default, then each installed monospaced family, then
/// - when the config names a primary the list does not hold - that primary,
/// marked "(not installed)" only when no family of that name is installed at
/// all (an installed proportional font is listed by its plain name). The
/// labels are allocated with `alloc` (an arena).
pub fn fontChoices(
    alloc: std.mem.Allocator,
    mono: []const []const u8,
    all: []const []const u8,
    primary: []const u8,
) std.mem.Allocator.Error![]const FontChoice {
    var out: std.ArrayListUnmanaged(FontChoice) = .empty;
    try out.append(alloc, .{ .value = "", .label = font_default_label });
    for (mono) |f| try out.append(alloc, .{ .value = f, .label = f });
    if (primary.len > 0 and !hasFamily(mono, primary)) {
        const label = if (hasFamily(all, primary))
            primary
        else
            try std.fmt.allocPrint(alloc, "{s} (not installed)", .{primary});
        try out.append(alloc, .{ .value = primary, .label = label });
    }
    return out.toOwnedSlice(alloc);
}

/// The item a primary selects: Default for none, else the family that names
/// it (case-insensitively, as the font is matched). Null only when `choices`
/// does not hold it, which `fontChoices` rules out. `choices` is any slice
/// of items with a `value` field (a frontend's own option type).
pub fn fontChoiceIndex(choices: anytype, primary: []const u8) ?usize {
    if (primary.len == 0) {
        for (choices, 0..) |c, i| if (c.value.len == 0) return i;
        return null;
    }
    for (choices, 0..) |c, i| if (std.mem.eql(u8, c.value, primary)) return i;
    for (choices, 0..) |c, i| if (c.value.len > 0 and std.ascii.eqlIgnoreCase(c.value, primary)) return i;
    return null;
}

/// What a pick writes (Mac `FontControl`'s setter): the user's file's list
/// with its FIRST value replaced by `family`, every fallback kept - or just
/// `[family]` when the file sets none. Null means "write nothing": `family`
/// is empty (Default, which removes the key instead) or already first.
/// Caller frees the slice; the strings are borrowed.
pub fn fontPick(alloc: std.mem.Allocator, file_list: []const []const u8, family: []const u8) std.mem.Allocator.Error!?[]const []const u8 {
    if (family.len == 0) return null;
    if (file_list.len > 0 and std.mem.eql(u8, file_list[0], family)) return null;
    const out = try alloc.alloc([]const u8, @max(file_list.len, 1));
    if (file_list.len > 0) @memcpy(out, file_list);
    out[0] = family;
    return out;
}

/// Mac's "+N fallback" beside the picker, for the list in effect; null when
/// there is no fallback.
pub fn fontFallbackLabel(buf: []u8, list_len: usize) ?[]const u8 {
    if (list_len < 2) return null;
    return std.fmt.bufPrint(buf, "+{d} fallback", .{list_len - 1}) catch null;
}

/// Mac's warning under a primary no installed family matches.
pub fn fontNotInstalledText(buf: []u8, primary: []const u8) []const u8 {
    return std.fmt.bufPrint(buf, "{s} isn't installed \u{2014} Ghoztty uses the next font.", .{primary}) catch "";
}

// ---------------------------------------------------------------------

fn trimZeros(text: []const u8) []const u8 {
    if (std.mem.indexOfScalar(u8, text, '.') == null) return text;
    var t = text;
    while (t.len > 0 and t[t.len - 1] == '0') t = t[0 .. t.len - 1];
    if (t.len > 0 and t[t.len - 1] == '.') t = t[0 .. t.len - 1];
    if (std.mem.eql(u8, t, "-0")) return "0";
    return t;
}

const testing = std.testing;

test "settings_controls: slider snaps, formats and reads inverted" {
    try testing.expectApproxEqAbs(@as(f64, 0.7), snap(0.71, 0.15, 1, 0.05), 1e-9);
    try testing.expectApproxEqAbs(@as(f64, 0.15), snap(-3, 0.15, 1, 0.05), 1e-9);
    try testing.expectApproxEqAbs(@as(f64, 1), snap(4, 0.15, 1, 0.05), 1e-9);
    try testing.expectApproxEqAbs(@as(f64, 0.5), fraction(0.575, 0.15, 1), 1e-9);
    try testing.expectApproxEqAbs(@as(f64, 0.35), valueAt(0.5, 0.1, 0.6, 0.05), 1e-9);
    try testing.expectApproxEqAbs(@as(f64, 0.6), valueAt(2, 0.1, 0.6, 0.05), 1e-9);
    var b: [32]u8 = undefined;
    try testing.expectEqualStrings("0.7", formatValue(&b, 0.7000000001));
    try testing.expectEqualStrings("0.15", formatValue(&b, 0.15));
    try testing.expectEqualStrings("1", formatValue(&b, 1));
    try testing.expectEqualStrings("0", formatValue(&b, 0));
    // Dim unfocused panes: the key keeps 0.7 of the pane, Mac reads 30%.
    try testing.expectEqualStrings("30%", sliderLabel(&b, 0.7, true, true));
    try testing.expectEqualStrings("70%", sliderLabel(&b, 0.7, true, false));
    try testing.expectEqualStrings("0.25", sliderLabel(&b, 0.25, false, false));
    try testing.expectApproxEqAbs(@as(f64, 0.15), parseOr("nope", 0.15), 1e-9);
}

test "settings_controls: stepper formats, steps and range-checks" {
    var b: [64]u8 = undefined;
    try testing.expectEqualStrings("13", formatNumber(&b, 13));
    try testing.expectEqualStrings("13.5", formatNumber(&b, 13.5));
    try testing.expectApproxEqAbs(@as(f64, 125), stepBy(120, 1, 120, 800, 5), 1e-9);
    try testing.expectApproxEqAbs(@as(f64, 120), stepBy(120, -1, 120, 800, 5), 1e-9);
    try testing.expectApproxEqAbs(@as(f64, 800), stepBy(798, 1, 120, 800, 5), 1e-9);
    try testing.expectEqual(@as(?f64, 300), parseInRange(" 300 ", 120, 800));
    try testing.expectEqual(@as(?f64, null), parseInRange("80", 120, 800));
    try testing.expectEqual(@as(?f64, null), parseInRange("abc", 120, 800));
    try testing.expectEqualStrings("Enter a number from 120 to 800", rangeProblem(&b, 120, 800));
}

test "settings_controls: megabytes read and write as bytes" {
    var b: [64]u8 = undefined;
    try testing.expectEqualStrings("10", bytesAsMegabytes(&b, "10000000"));
    try testing.expectEqualStrings("2.5", bytesAsMegabytes(&b, "2500000"));
    try testing.expectEqualStrings("0", bytesAsMegabytes(&b, ""));
    try testing.expectEqual(@as(?u64, 25_000_000), megabytesToBytes("25", 4096));
    try testing.expectEqual(@as(?u64, 1_500_000), megabytesToBytes("1.5", 4096));
    try testing.expectEqual(@as(?u64, null), megabytesToBytes("5000", 4096));
    try testing.expectEqual(@as(?u64, null), megabytesToBytes("-1", 4096));
    try testing.expectEqualStrings("Enter a size in megabytes, 0 to 4096", megabytesProblem(&b, 4096));
}

test "settings_controls: colors round-trip through hex and COLORREF" {
    try testing.expectEqual(@as(?u32, 0x1a2b3c), parseHex("#1A2B3C"));
    try testing.expectEqual(@as(?u32, 0x1a2b3c), parseHex("1a2b3c"));
    try testing.expectEqual(@as(?u32, null), parseHex(""));
    try testing.expectEqual(@as(?u32, null), parseHex("red"));
    try testing.expectEqual(@as(?u32, null), parseHex("cell-foreground"));
    var b: [7]u8 = undefined;
    try testing.expectEqualStrings("#0a0b0c", formatHex(&b, 0x0a0b0c));
    try testing.expectEqual(@as(u32, 0x3c2b1a), toColorref(0x1a2b3c));
    try testing.expectEqual(@as(u32, 0x1a2b3c), fromColorref(toColorref(0x1a2b3c)));
}

test "settings_controls: flags read and compose every flag explicitly" {
    try testing.expectEqual(@as(?bool, true), flagState("cursor,no-sudo,title", "cursor"));
    try testing.expectEqual(@as(?bool, false), flagState("cursor, no-sudo ,title", "sudo"));
    try testing.expectEqual(@as(?bool, null), flagState("cursor", "title"));
    // A later mention wins, as the parser applies them in order.
    try testing.expectEqual(@as(?bool, false), flagState("cursor,no-cursor", "cursor"));
    const opts = [_][]const u8{ "cursor", "sudo", "title" };
    const out = try composeFlags(testing.allocator, &opts, "cursor,no-sudo,title", "sudo", true);
    defer testing.allocator.free(out);
    try testing.expectEqualStrings("cursor,sudo,title", out);
    const off = try composeFlags(testing.allocator, &opts, "cursor", "cursor", false);
    defer testing.allocator.free(off);
    try testing.expectEqualStrings("no-cursor,no-sudo,no-title", off);
}

const FakeFs = struct {
    files: []const []const u8,
    fn exists(self: FakeFs, p: []const u8) bool {
        for (self.files) |f| if (std.ascii.eqlIgnoreCase(f, p)) return true;
        return false;
    }
};

test "settings_controls: shell check finds absolute paths and PATH programs" {
    const fs: FakeFs = .{ .files = &.{ "C:\\Windows\\System32\\cmd.exe", "C:\\Tools\\pwsh.exe" } };
    const path = "C:\\Windows\\System32;\"C:\\Tools\\\";";
    var b: [256]u8 = undefined;
    try testing.expect(shellProblem(&b, "cmd.exe /K", path, ".EXE;.CMD", fs, FakeFs.exists) == null);
    try testing.expect(shellProblem(&b, "pwsh -NoLogo", path, ".EXE;.CMD", fs, FakeFs.exists) == null);
    try testing.expect(shellProblem(&b, "\"C:\\Tools\\pwsh.exe\" -NoLogo", path, ".EXE", fs, FakeFs.exists) == null);
    try testing.expectEqualStrings("Enter a shell.", shellProblem(&b, "  ", path, ".EXE", fs, FakeFs.exists).?);
    try testing.expectEqualStrings("fish isn't on your PATH.", shellProblem(&b, "fish -l", path, ".EXE", fs, FakeFs.exists).?);
    try testing.expectEqualStrings("D:\\nope.exe isn't an executable file.", shellProblem(&b, "D:\\nope.exe", path, ".EXE", fs, FakeFs.exists).?);
    try testing.expectEqualStrings("pwsh.exe", programOf("pwsh.exe -NoLogo"));
    try testing.expectEqualStrings("C:\\a b\\x.exe", programOf("\"C:\\a b\\x.exe\" -y"));
    try testing.expectEqualStrings("Default shell (cmd.exe)", shellDefaultLabel(false));
}

test "shellCatalog: common shells, Git Bash, then one WSL entry per distro (T3750)" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const found = [_]CommonShell{ common_shells[0], common_shells[2] };
    const distros = [_][]const u8{ "Debian", "bad name", "Ubuntu-22.04" };
    const got = try shellCatalog(arena, &found, "C:\\Program Files\\Git\\bin\\bash.exe", &distros);
    try testing.expectEqual(@as(usize, 5), got.len);
    try testing.expectEqualStrings("pwsh.exe", got[0].command);
    try testing.expectEqualStrings("pwsh.exe", got[0].spec);
    try testing.expectEqualStrings("Command Prompt (cmd.exe)", got[1].label);
    // A spaced path is quoted for `command` (which splits on whitespace)
    // and kept bare for `--shell` / `command-shell` (one argv word).
    try testing.expectEqualStrings(git_bash_label, got[2].label);
    try testing.expectEqualStrings("\"C:\\Program Files\\Git\\bin\\bash.exe\"", got[2].command);
    try testing.expectEqualStrings("C:\\Program Files\\Git\\bin\\bash.exe", got[2].spec);
    try testing.expectEqualStrings("WSL: Debian", got[3].label);
    try testing.expectEqualStrings("wsl.exe -d Debian --cd ~", got[3].command);
    try testing.expectEqualStrings("wsl:Debian", got[3].spec);
    // A name that cannot ride a command line is dropped, not mangled.
    try testing.expectEqualStrings("WSL: Ubuntu-22.04", got[4].label);
    try testing.expectEqualStrings("wsl:Ubuntu-22.04", got[4].spec);

    const none = try shellCatalog(arena, &.{}, null, &.{});
    try testing.expectEqual(@as(usize, 0), none.len);
    const unspaced = try shellCatalog(arena, &.{}, "D:\\Git\\bin\\bash.exe", &.{});
    try testing.expectEqualStrings("D:\\Git\\bin\\bash.exe", unspaced[0].command);
}

test "shellEntryFor: matches the form the row writes (T3750)" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const distros = [_][]const u8{"Ubuntu"};
    const got = try shellCatalog(arena_state.allocator(), &common_shells, null, &distros);
    try testing.expectEqual(@as(?usize, 3), shellEntryFor(got, "WSL.EXE -d ubuntu --cd ~", false));
    try testing.expectEqual(@as(?usize, 3), shellEntryFor(got, " wsl:Ubuntu ", true));
    try testing.expectEqual(@as(?usize, null), shellEntryFor(got, "wsl:Ubuntu", false));
    try testing.expectEqual(@as(?usize, 0), shellEntryFor(got, "PWSH.exe", true));
    try testing.expectEqual(@as(?usize, null), shellEntryFor(got, "", false));
}

test "gitBashCandidates: machine, x86, then per-user; unset bases skipped (T3750)" {
    var buf: [3][std.fs.max_path_bytes]u8 = undefined;
    const c = gitBashCandidates(&buf, "C:\\Program Files\\", "", "C:\\Users\\u\\AppData\\Local");
    try testing.expectEqualStrings("C:\\Program Files\\Git\\bin\\bash.exe", c[0].?);
    try testing.expect(c[1] == null);
    try testing.expectEqualStrings("C:\\Users\\u\\AppData\\Local\\Programs\\Git\\bin\\bash.exe", c[2].?);
}

test "shellProblem: a wsl:<distro> spec is checked as wsl.exe (T3750)" {
    const fs: FakeFs = .{ .files = &.{"C:\\Windows\\System32\\wsl.exe"} };
    var b: [256]u8 = undefined;
    try testing.expect(shellProblem(&b, "wsl:Ubuntu", "C:\\Windows\\System32", ".EXE", fs, FakeFs.exists) == null);
    try testing.expectEqualStrings("wsl.exe isn't on your PATH.", shellProblem(&b, "wsl:Ubuntu", "C:\\Nope", ".EXE", fs, FakeFs.exists).?);
    try testing.expectEqualStrings("Ubuntu", wslSpecDistro("wsl: Ubuntu").?);
    try testing.expect(wslSpecDistro("wsl:") == null);
    try testing.expect(wslSpecDistro("wsl.exe") == null);
}

test "settings_controls: the Linux shell check walks a POSIX PATH" {
    const fs: FakeFs = .{ .files = &.{ "/usr/bin/bash", "/usr/local/bin/fish" } };
    const path = "/usr/local/sbin::/usr/bin/:/usr/local/bin";
    var b: [256]u8 = undefined;
    try testing.expect(shellProblemPosix(&b, "bash -l", path, fs, FakeFs.exists) == null);
    try testing.expect(shellProblemPosix(&b, "/usr/bin/bash", path, fs, FakeFs.exists) == null);
    try testing.expect(shellProblemPosix(&b, "direct:/usr/local/bin/fish -l", path, fs, FakeFs.exists) == null);
    try testing.expect(shellProblemPosix(&b, "shell:fish", path, fs, FakeFs.exists) == null);
    try testing.expectEqualStrings("Enter a shell.", shellProblemPosix(&b, " ", path, fs, FakeFs.exists).?);
    try testing.expectEqualStrings("zsh isn't on your PATH.", shellProblemPosix(&b, "zsh", path, fs, FakeFs.exists).?);
    try testing.expectEqualStrings("/bin/nope isn't an executable file.", shellProblemPosix(&b, "/bin/nope -x", path, fs, FakeFs.exists).?);
    // A Windows-style path list is not walked: `;` is not a separator here.
    try testing.expect(shellProblemPosix(&b, "bash", "/usr/bin;/bin", fs, FakeFs.exists) != null);
    var j: [256]u8 = undefined;
    try testing.expectEqualStrings("/usr/bin/bash", resolvePosix(&j, "bash", path, fs, FakeFs.exists).?);
    try testing.expectEqualStrings("/usr/local/bin/fish", resolvePosix(&j, "fish", path, fs, FakeFs.exists).?);
    try testing.expect(resolvePosix(&j, "nu", path, fs, FakeFs.exists) == null);
    try testing.expectEqualStrings("/usr/bin/zsh", programOfPosix("direct:/usr/bin/zsh -l"));
    try testing.expectEqualStrings("Your login shell", shellDefaultLabelPosix(false));
    try testing.expectEqualStrings("zsh", posix_shells[0]);
}

test "settings_controls: folder labels" {
    var b: [256]u8 = undefined;
    const home = "C:\\Users\\me";
    try testing.expectEqualStrings(folder_home_label, folderLabel(&b, "", home));
    try testing.expectEqualStrings(folder_home_label, folderLabel(&b, "home", home));
    try testing.expectEqualStrings(folder_inherit_label, folderLabel(&b, "inherit", home));
    try testing.expectEqualStrings("~\\src", folderLabel(&b, "c:\\users\\me\\src", home));
    try testing.expectEqualStrings("C:\\Users\\meow", folderLabel(&b, "C:\\Users\\meow", home));
    try testing.expectEqualStrings("D:\\work", folderLabel(&b, "D:\\work", home));
}

test "T3909 settings_controls: the WSL folder row's labels" {
    try testing.expectEqualStrings(folder_linux_home_label, linuxFolderLabel(null));
    try testing.expectEqualStrings(folder_linux_home_label, linuxFolderLabel("~"));
    try testing.expectEqualStrings(folder_linux_home_label, linuxFolderLabel(" "));
    try testing.expectEqualStrings("~/git", linuxFolderLabel("~/git"));
    try testing.expectEqualStrings("/srv/app", linuxFolderLabel("/srv/app"));
}

test "settings_controls: font families list like Mac's monospacedFamilies" {
    const names = [_][]const u8{ "Hack", ".Hidden Mono", "DejaVu Sans Mono", "", "Hack", "Cascadia Code" };
    const fams = try fontFamilies(testing.allocator, &names);
    defer testing.allocator.free(fams);
    try testing.expectEqual(@as(usize, 3), fams.len);
    try testing.expectEqualStrings("Cascadia Code", fams[0]);
    try testing.expectEqualStrings("DejaVu Sans Mono", fams[1]);
    try testing.expectEqualStrings("Hack", fams[2]);
    try testing.expect(hasFamily(fams, "hack"));
    try testing.expect(!hasFamily(fams, "Menlo"));
}

test "settings_controls: font picker items mark only a missing primary" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const mono = [_][]const u8{ "DejaVu Sans Mono", "Hack" };
    const all = [_][]const u8{ "DejaVu Sans", "DejaVu Sans Mono", "Hack" };

    const plain = try fontChoices(arena, &mono, &all, "");
    try testing.expectEqual(@as(usize, 3), plain.len);
    try testing.expectEqualStrings("", plain[0].value);
    try testing.expectEqualStrings(font_default_label, plain[0].label);
    try testing.expectEqual(@as(?usize, 0), fontChoiceIndex(plain, ""));

    const listed = try fontChoices(arena, &mono, &all, "Hack");
    try testing.expectEqual(@as(usize, 3), listed.len);
    try testing.expectEqual(@as(?usize, 2), fontChoiceIndex(listed, "Hack"));
    try testing.expectEqual(@as(?usize, 2), fontChoiceIndex(listed, "hack"));

    const missing = try fontChoices(arena, &mono, &all, "Menlo");
    try testing.expectEqual(@as(usize, 4), missing.len);
    try testing.expectEqualStrings("Menlo", missing[3].value);
    try testing.expectEqualStrings("Menlo (not installed)", missing[3].label);
    try testing.expectEqual(@as(?usize, 3), fontChoiceIndex(missing, "Menlo"));

    // Installed, just not monospaced: listed by its own name, no warning.
    const proportional = try fontChoices(arena, &mono, &all, "DejaVu Sans");
    try testing.expectEqualStrings("DejaVu Sans", proportional[3].label);
}

test "settings_controls: a font pick replaces the first value and keeps fallbacks" {
    const a = testing.allocator;
    const empty = (try fontPick(a, &.{}, "Hack")).?;
    defer a.free(empty);
    try testing.expectEqual(@as(usize, 1), empty.len);
    try testing.expectEqualStrings("Hack", empty[0]);

    const list = [_][]const u8{ "Menlo", "Symbols Nerd Font", "Noto Emoji" };
    const picked = (try fontPick(a, &list, "Hack")).?;
    defer a.free(picked);
    try testing.expectEqual(@as(usize, 3), picked.len);
    try testing.expectEqualStrings("Hack", picked[0]);
    try testing.expectEqualStrings("Symbols Nerd Font", picked[1]);
    try testing.expectEqualStrings("Noto Emoji", picked[2]);
    try testing.expectEqualStrings("Menlo", list[0]);

    try testing.expect((try fontPick(a, &list, "")) == null);
    try testing.expect((try fontPick(a, &list, "Menlo")) == null);
}

test "settings_controls: font fallback count and not-installed warning" {
    var b: [128]u8 = undefined;
    try testing.expect(fontFallbackLabel(&b, 0) == null);
    try testing.expect(fontFallbackLabel(&b, 1) == null);
    try testing.expectEqualStrings("+1 fallback", fontFallbackLabel(&b, 2).?);
    try testing.expectEqualStrings("+3 fallback", fontFallbackLabel(&b, 4).?);
    try testing.expectEqualStrings("Menlo isn't installed \u{2014} Ghoztty uses the next font.", fontNotInstalledText(&b, "Menlo"));
}
