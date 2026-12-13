//! Pure verb-argument logic shared by IPC servers: flag parsing (the Mac
//! server's prefix table), the Windows shell-flavor wrap table, and ConPTY
//! input normalization. No platform imports — everything here is unit
//! tested in the none-runtime test build.
const builtin = @import("builtin");
const std = @import("std");
const Allocator = std.mem.Allocator;

pub const EnvVar = struct { key: []const u8, value: []const u8 };

/// Flags shared by the window/pane verbs, parsed with the same prefix table
/// as the Mac server (unknown flags are ignored there too). Slices reference
/// the input arguments except `e_args`, which are duped (sentinel needed).
pub const VerbArgs = struct {
    target: ?[]const u8 = null,
    working_directory: ?[]const u8 = null,
    command: ?[]const u8 = null,
    shell: ?[]const u8 = null,
    title: ?[]const u8 = null,
    split_direction: ?[]const u8 = null,
    split_command: ?[]const u8 = null,
    name: ?[]const u8 = null,
    state: ?[]const u8 = null,
    pane: ?[]const u8 = null,
    percent: ?i64 = null,
    lines: ?i64 = null,
    layout: ?[]const u8 = null,
    /// `+new-remote-window --host/--port`: direct TCP dial to a listening
    /// ghoztty-agent. Port 0 ⇒ absent/invalid (0 is not a dialable port).
    host: ?[]const u8 = null,
    port: u16 = 0,
    /// `+new-remote-window --relay/--device/--token`: rendezvous-relay dial
    /// (T21). Parsed now so the T20 handler can refuse them explicitly.
    relay: ?[]const u8 = null,
    device: ?[]const u8 = null,
    token: ?[]const u8 = null,
    /// `+list --pid=<pid>`: resolve the pane whose shell is an ancestor
    /// of this process id (Windows; the tty-less equivalent of --tty).
    pid: ?u32 = null,
    /// `+new-window --view` / `+split --view`: open a VIEWER pane (a file or
    /// a website) instead of a terminal. Parsed here so the win32 server can
    /// answer `--view` explicitly instead of dropping it as an unknown flag
    /// and silently opening a terminal (T90b; viewer panes land in T90c–T90h).
    view: ?[]const u8 = null,
    /// `--color` / `--split-color` (T67): background tint for the new
    /// window/pane and for `+new-window`'s inline split. Values are raw
    /// strings here (`#rgb`, `#rrggbb`, or `random`) — resolution happens
    /// in the handler so parse errors can be ignored Mac-style.
    color: ?[]const u8 = null,
    split_color: ?[]const u8 = null,
    /// `--focus` / `--focus=true|false` (T1797, main 3081022ec): whether a
    /// programmatic command may take focus. The default is BACKGROUND - the
    /// window opens without activating, behind Ghoztty's frontmost window, and
    /// the pane that had the keyboard keeps it; `--focus` opts back into
    /// raise-and-focus. The win32 twin of the Mac's `IPCFocusPolicy.parse`:
    /// the last focus flag before `-e` wins, any other value is not a focus
    /// flag, and `--no-activate` (the old opt-out, now the default) is accepted
    /// as a no-op that cannot override an explicit `--focus`.
    focus: bool = false,
    /// `--cwd-implicit` (T135): the CLI auto-inserts `--working-directory=<its
    /// cwd>` when the caller gave none, and marks that insertion with this flag
    /// so the server can tell an explicit request apart from the default. Only
    /// consulted by the dropped-flag note on the idempotent focus path; both
    /// servers ignore it as an unknown flag when older.
    cwd_implicit: bool = false,
    /// `+reload --config` (T893): reload the APP's configuration from disk
    /// instead of a viewer pane's content. The one externally drivable entry
    /// to `reload_config` — the menu item comes back in-process from
    /// `TrackPopupMenuEx` and the keybind needs a foreground keyboard, so
    /// before this nothing a script can send reached `onConfigChange`.
    config: bool = false,
    /// `+new-window --from-focused` / `+split --from-focused`: mirror the
    /// keyboard "New Window"/split action on the focused window so the new
    /// frame inherits its remote host (T68, Mac §WP4 parity).
    from_focused: bool = false,
    /// `+close --force` (T2938, Mac 4b558ab8f): close with no confirmation
    /// and no undo window - a confirmation already up over the target's
    /// window is dismissed, every pane's session ENDS and its core is freed
    /// at once. An older server ignores it (a plain close).
    force: bool = false,
    /// `+split --tab` (T4305, Mac 1a796976b1): the new pane joins the anchor
    /// pane's PLACE as a tab instead of splitting it; `--direction` and
    /// `--percent` are ignored. Without `--focus` it joins behind the tab on
    /// show. An older server ignores it and splits.
    tab: bool = false,
    /// `--caller-pane=<id>` (T1079): the pane the command was invoked FROM,
    /// forwarded from `$GHOZTTY_PANE_ID` by `apprt.ipc.seedCallerPane`. A
    /// DEFAULT anchor only — see `callerAnchorPane` below for the whole rule.
    caller_pane: ?[]const u8 = null,
    env: []const EnvVar = &.{},
    /// Trailing `-e` arguments: exec this argv directly, no shell wrap.
    e_args: []const [:0]const u8 = &.{},
};

pub fn parseVerbArgs(
    arena: Allocator,
    arguments: ?[]const []const u8,
) Allocator.Error!VerbArgs {
    var result: VerbArgs = .{};
    const args = arguments orelse return result;

    var env: std.ArrayList(EnvVar) = .empty;
    var e_args: std.ArrayList([:0]const u8) = .empty;
    var e_flag = false;

    for (args) |arg| {
        if (e_flag) {
            try e_args.append(arena, try arena.dupeZ(u8, arg));
            continue;
        }
        if (std.mem.eql(u8, arg, "-e")) {
            e_flag = true;
        } else if (focusFlag(arg)) |on| {
            result.focus = on;
        } else if (std.mem.eql(u8, arg, "--no-activate")) {
            // Names the default. Recognised so it is never mistaken for an
            // unknown flag, and deliberately sets nothing.
        } else if (std.mem.eql(u8, arg, "--from-focused")) {
            result.from_focused = true;
        } else if (std.mem.eql(u8, arg, "--cwd-implicit")) {
            result.cwd_implicit = true;
        } else if (std.mem.eql(u8, arg, "--config")) {
            result.config = true;
        } else if (std.mem.eql(u8, arg, "--force")) {
            result.force = true;
        } else if (std.mem.eql(u8, arg, "--tab")) {
            result.tab = true;
        } else if (dropPrefix(arg, "--working-directory=")) |v| {
            result.working_directory = v;
        } else if (dropPrefix(arg, "--command=")) |v| {
            result.command = v;
        } else if (dropPrefix(arg, "--shell=")) |v| {
            result.shell = v;
        } else if (dropPrefix(arg, "--title=")) |v| {
            result.title = v;
        } else if (dropPrefix(arg, "--split=")) |v| {
            result.split_direction = v;
        } else if (dropPrefix(arg, "--direction=")) |v| {
            result.split_direction = v;
        } else if (dropPrefix(arg, "--split-command=")) |v| {
            result.split_command = v;
        } else if (dropPrefix(arg, "--target=")) |v| {
            result.target = v;
        } else if (dropPrefix(arg, "--name=")) |v| {
            result.name = v;
        } else if (dropPrefix(arg, "--state=")) |v| {
            result.state = v;
        } else if (dropPrefix(arg, "--pane=")) |v| {
            result.pane = v;
        } else if (dropPrefix(arg, caller_pane_flag)) |v| {
            result.caller_pane = v;
        } else if (dropPrefix(arg, "--lines=")) |v| {
            result.lines = std.fmt.parseInt(i64, v, 10) catch null;
        } else if (dropPrefix(arg, "--layout=")) |v| {
            result.layout = v;
        } else if (dropPrefix(arg, "--host=")) |v| {
            result.host = v;
        } else if (dropPrefix(arg, "--port=")) |v| {
            result.port = std.fmt.parseInt(u16, v, 10) catch 0;
        } else if (dropPrefix(arg, "--relay=")) |v| {
            result.relay = v;
        } else if (dropPrefix(arg, "--device=")) |v| {
            result.device = v;
        } else if (dropPrefix(arg, "--token=")) |v| {
            result.token = v;
        } else if (dropPrefix(arg, "--pid=")) |v| {
            result.pid = std.fmt.parseInt(u32, v, 10) catch null;
        } else if (dropPrefix(arg, "--percent=")) |v| {
            result.percent = std.fmt.parseInt(i64, v, 10) catch -1;
        } else if (dropPrefix(arg, "--split-percent=")) |v| {
            result.percent = std.fmt.parseInt(i64, v, 10) catch -1;
        } else if (dropPrefix(arg, "--view=")) |v| {
            result.view = v;
        } else if (dropPrefix(arg, "--color=")) |v| {
            result.color = v;
        } else if (dropPrefix(arg, "--split-color=")) |v| {
            result.split_color = v;
        } else if (dropPrefix(arg, "--env=")) |v| {
            if (std.mem.indexOfScalar(u8, v, '=')) |eq| {
                try env.append(arena, .{
                    .key = v[0..eq],
                    .value = v[eq + 1 ..],
                });
            }
        }
        // Unknown flags are ignored, matching the Mac server's prefix table.
    }

    result.env = env.items;
    result.e_args = e_args.items;
    return result;
}

/// The focus policy one argument sets, or null when it is not a focus flag
/// (`IPCFocusPolicy.fromFlag`): `--focus` and `--focus=true` opt in,
/// `--focus=false` is the default spelled out, and any other value is not a
/// focus flag at all rather than a guess.
fn focusFlag(arg: []const u8) ?bool {
    if (std.mem.eql(u8, arg, "--focus") or std.mem.eql(u8, arg, "--focus=true")) return true;
    if (std.mem.eql(u8, arg, "--focus=false")) return false;
    return null;
}

/// The flag `apprt.ipc.seedCallerPane` adds to carry `$GHOZTTY_PANE_ID` to the
/// app (`apprt.ipc.caller_pane_flag` aliases this, so the spelling the CLI
/// writes and the spelling both servers read cannot drift).
///
/// It is deliberately NOT `--pane=`: an explicit `--pane=` that names nothing
/// is a typo and must stay a hard error, while an implicit caller pane that no
/// longer resolves (the script's own pane was closed - ordinary) must fall
/// back to the app's focused window. The server tells the two apart by which
/// flag carried the name.
pub const caller_pane_flag = "--caller-pane=";

/// The pane a command with no explicit target should anchor at: the one it was
/// invoked FROM, or null to keep the server's focused-window fallback.
///
/// This is the win32 twin of `IPCServer.callerAnchorPane` (Swift) and it is the
/// ONE place the win32 server decides, as `apprt.ipc.seedCallerPane` is the ONE
/// place the CLI produces the flag. It exists because the focused window is
/// read on the app's side at HANDLE time: the user can switch windows between
/// the CLI invocation and the app's turn, and an agent's command is
/// asynchronous with respect to focus even when nobody touches anything.
///
/// Four ways to get null, all of them ordinary:
///
///   * The caller named an anchor of its own. `--target`, `--pane`, and
///     `--from-focused` all say where the command should land, and each wins
///     over the environment's default.
///   * Nothing was forwarded - a plain non-Ghoztty shell, or a pane baked by
///     an app/agent that predates the flag.
///   * The value is empty, which is the same as absent.
///   * The pane id no longer resolves (`isAlive`). A script outliving its own
///     pane is normal, so this falls back rather than failing the command -
///     which is exactly why the CLI sends `--caller-pane=` and not `--pane=`,
///     where a name that resolves to nothing is a typo and a hard error.
pub fn callerAnchorPane(
    args: VerbArgs,
    context: anytype,
    comptime isAlive: fn (@TypeOf(context), []const u8) bool,
) ?[]const u8 {
    if (args.target != null) return null;
    if (args.pane != null) return null;
    if (args.from_focused) return null;
    const caller = args.caller_pane orelse return null;
    if (caller.len == 0) return null;
    if (!isAlive(context, caller)) return null;
    return caller;
}

pub fn dropPrefix(arg: []const u8, comptime prefix: []const u8) ?[]const u8 {
    if (std.mem.startsWith(u8, arg, prefix)) return arg[prefix.len..];
    return null;
}

/// A viewer pane renders a file or a website; it has no shell, so there is
/// nothing for a command to run in. Byte-matches the Mac server's string
/// (`IPCServer.swift:387` for `+new-window`, `:574` for `+split`).
pub const view_command_conflict_error = "--view cannot be combined with --command/-e";

/// `+reload --config` reloads the APP's configuration and names no pane, so
/// a `--target` beside it is a mistake about which reload was meant. Both
/// servers answer with this exact string (T893).
pub const reload_config_target_error = "--config cannot be combined with --target";

/// Which kind of viewer a `--view=` value asks for. The split is the one the
/// Phase K band is built on: T374 ships WEB mode (the pane navigates to the URL
/// directly) and T90e ships FILE mode (render the file's content offline).
pub const ViewMode = enum { web, file };

/// Classify a `--view=` value. Deliberately NOT "does it contain `://`":
/// `file:///c:/src/README.md` names a file, and handing it to a browser would
/// render a markdown document as raw text — the silently-wrong-pane defect that
/// the interim error below exists to prevent, one level down.
///
/// Scheme comparison is ASCII case-insensitive because URL schemes are
/// (RFC 3986 §3.1), and a pasted `HTTPS://…` is a URL by any reading.
pub fn viewMode(value: []const u8) ViewMode {
    if (hasSchemePrefix(value, "about:")) return .web;
    if (hasSchemePrefix(value, "http://")) return .web;
    if (hasSchemePrefix(value, "https://")) return .web;
    return .file;
}

fn hasSchemePrefix(value: []const u8, comptime prefix: []const u8) bool {
    if (value.len < prefix.len) return false;
    return std.ascii.eqlIgnoreCase(value[0..prefix.len], prefix);
}

/// Whether `--view` was given alongside a command. `-e` counts: the Mac
/// parser folds trailing `-e` argv into `config.command` before the check,
/// so the two platforms reject the same command lines.
pub fn viewConflictsWithCommand(args: VerbArgs) bool {
    if (args.view == null) return false;
    return args.command != null or args.e_args.len > 0;
}

/// T968: the name `+new-window --name=` gives the window's FIRST pane, or null
/// when `--name` belongs to something else. With `--split` the flag names the
/// inline split pane (the pane the verb creates last), so the first pane gets
/// no name of its own; without one, the first pane IS the pane the verb
/// creates and the flag names it. Before this, a terminal window without
/// `--split` dropped the name and the next `--target=<name>` answered "not
/// found". Both frontends apply the same rule.
pub fn newWindowFirstPaneName(args: VerbArgs) ?[]const u8 {
    if (args.split_direction != null) return null;
    const name = args.name orelse return null;
    if (name.len == 0) return null;
    return name;
}

/// T135: the flags `+new-window` silently ignores when `--target` names a
/// window that already exists (the idempotent rule focuses it instead of
/// recreating). Returns a comma-joined list of the flag names the caller
/// actually passed and lost ("--command, --working-directory"), or null when
/// nothing meaningful was dropped — a bare re-focus stays silent. The CLI's
/// auto-inserted cwd (marked `--cwd-implicit`) is the default, not a request,
/// so it never counts.
pub fn droppedOnExistingTarget(arena: Allocator, args: VerbArgs) Allocator.Error!?[]const u8 {
    var dropped: std.ArrayList([]const u8) = .empty;
    if (args.command != null) try dropped.append(arena, "--command");
    if (args.e_args.len > 0) try dropped.append(arena, "-e");
    if (args.working_directory != null and !args.cwd_implicit)
        try dropped.append(arena, "--working-directory");
    if (args.view != null) try dropped.append(arena, "--view");
    if (args.title != null) try dropped.append(arena, "--title");
    if (args.split_direction != null) try dropped.append(arena, "--split");
    if (args.split_command != null) try dropped.append(arena, "--split-command");
    if (args.split_color != null) try dropped.append(arena, "--split-color");
    if (args.name != null) try dropped.append(arena, "--name");
    if (args.color != null) try dropped.append(arena, "--color");
    if (args.shell != null) try dropped.append(arena, "--shell");
    if (args.env.len > 0) try dropped.append(arena, "--env");
    if (dropped.items.len == 0) return null;
    return try std.mem.join(arena, ", ", dropped.items);
}

/// The directory a `+new-window` auto-launch should start the GUI in (T132),
/// or null to inherit the CLI's own cwd (today's behavior).
///
/// When `+new-window` finds no running instance it spawns one and re-sends the
/// request. Everything that instance starts inherits ITS cwd: the startup
/// window, any `working-directory = inherit` pane, and the session-persistence
/// agent — whose cwd is where a RELAUNCH lands a session that recorded none. A
/// detached launcher (a script, a scheduled task) sits in `C:\Windows\System32`,
/// so inheriting blindly puts the whole instance there even though the caller
/// said exactly where it wanted to be.
///
/// Only a real path is returned. `--working-directory=inherit` means "the
/// caller's cwd", which is what inheriting already does, and `home` is resolved
/// app-side against the user's profile — both leave the spawn unchanged. The
/// LAST occurrence wins, matching the request parser's last-flag-wins rule.
pub fn autoLaunchDirectory(arguments: ?[]const []const u8) ?[]const u8 {
    const args = arguments orelse return null;
    var found: ?[]const u8 = null;
    for (args) |arg| {
        const raw = dropPrefix(arg, "--working-directory=") orelse continue;
        const dir = std.mem.trim(u8, raw, &std.ascii.whitespace);
        if (dir.len == 0) continue;
        if (std.mem.eql(u8, dir, "inherit")) continue;
        if (std.mem.eql(u8, dir, "home")) continue;
        found = dir;
    }
    return found;
}

/// The `--working-directory=<dir>` argument an auto-launch appends to the
/// spawned GUI's command line, quoted for CreateProcessW command-line rules
/// (T236). Returns the full token, or null when it cannot be represented —
/// an embedded `"` (illegal in a Windows path anyway) or a buffer too small.
///
/// Why an argv argument at all, when the spawn already sets the new process's
/// working directory: the STARTUP window does not read the process cwd. Its
/// working directory comes from the resolved `working-directory` config, and
/// since T144 that resolved value is forwarded to the local agent on OPEN — so
/// it always outranks whatever directory the process happens to sit in. Saying
/// it on the command line makes the request explicit where inheriting was
/// accidental. (Since T506 that default is no longer unconditionally `home` on
/// Windows — a detached auto-launch has no console and no marker, so it still
/// resolves to `home`, but the argument is what pins the answer either way.)
///
/// Quoting: the whole token is wrapped in `"` only when the path contains
/// whitespace. Inside a quoted region a run of trailing backslashes would
/// escape the closing quote, so it is doubled (CommandLineToArgvW rules);
/// backslashes elsewhere are literal.
pub fn autoLaunchCwdArg(buf: []u8, cwd: []const u8) ?[]const u8 {
    if (std.mem.indexOfScalar(u8, cwd, '"') != null) return null;
    const prefix = "--working-directory=";

    if (std.mem.indexOfAny(u8, cwd, " \t") == null) {
        const needed = prefix.len + cwd.len;
        if (needed > buf.len) return null;
        @memcpy(buf[0..prefix.len], prefix);
        @memcpy(buf[prefix.len..needed], cwd);
        return buf[0..needed];
    }

    var trailing: usize = 0;
    while (trailing < cwd.len and cwd[cwd.len - 1 - trailing] == '\\')
        trailing += 1;

    const needed = 1 + prefix.len + cwd.len + trailing + 1;
    if (needed > buf.len) return null;
    buf[0] = '"';
    @memcpy(buf[1..][0..prefix.len], prefix);
    @memcpy(buf[1 + prefix.len ..][0..cwd.len], cwd);
    var i = 1 + prefix.len + cwd.len;
    for (0..trailing) |_| {
        buf[i] = '\\';
        i += 1;
    }
    buf[i] = '"';
    return buf[0..needed];
}

/// `+set-banner` arguments (T35), Mac handleSetBanner parity: `--target=`
/// and `--clear` are flags; every other argument is banner text, joined
/// with spaces. A literal `\n` becomes a line break so multi-line banners
/// can be set from one shell argument; surrounding whitespace/newlines are
/// trimmed (a stray trailing newline must not render as a blank line);
/// empty text implies clear.
pub const SetBannerArgs = struct {
    target: ?[]const u8 = null,
    /// Arena-allocated: joined, `\n`-unescaped, trimmed.
    text: []const u8 = "",
    clear: bool = false,
};

pub fn parseSetBannerArgs(
    arena: Allocator,
    arguments: ?[]const []const u8,
) Allocator.Error!SetBannerArgs {
    var result: SetBannerArgs = .{};
    const args = arguments orelse {
        result.clear = true;
        return result;
    };

    var parts: std.ArrayList([]const u8) = .empty;
    for (args) |arg| {
        if (dropPrefix(arg, "--target=")) |v| {
            result.target = v;
        } else if (std.mem.eql(u8, arg, "--clear")) {
            result.clear = true;
        } else {
            try parts.append(arena, arg);
        }
    }

    const joined = try std.mem.join(arena, " ", parts.items);
    const unescaped = try std.mem.replaceOwned(u8, arena, joined, "\\n", "\n");
    result.text = std.mem.trim(u8, unescaped, " \t\r\n");
    if (result.text.len == 0) result.clear = true;
    return result;
}

/// The interpreter the wsl row runs the command through inside the distro, and
/// the fallback it execs back into when `$SHELL` is unset. Absolute and POSIX:
/// a distro without `/bin/sh` cannot run anything.
pub const wsl_inner_shell = "/bin/sh";

/// The characters `cmd.exe` treats as operators outside quotes, and therefore
/// the ones a QUOTED segment has to have escaped when it reaches cmd without
/// quotes of its own (see `cmdShellArgs`). `^` is in the set because it is
/// cmd's own escape character and so must escape itself.
const cmd_special_chars = "&<>()@^|";

/// `--command=` for the `cmd.exe` flavor, re-split into argv elements (T1601).
///
/// THE CONTRACT, both platforms: `--command=<string>` is the command line the
/// pane's SHELL runs, quoted the way you would quote it at that shell's prompt.
/// Mac hands the string to `sh -lic` as one argument and interior quotes just
/// work; on Windows four of the five flavors get the same thing for free,
/// because `pwsh -Command`, `wsl -e /bin/sh -lic`, `nu -e` and a posix `-lic`
/// all parse their command line by the same CRT rules
/// `CommandCore.windowsCreateCommandLine` writes it with, so the round trip is
/// lossless (all four measured 2026-09-16 against a path with a space in it).
///
/// `cmd.exe` is the one that does not, and it is the DEFAULT shell. CRT quoting
/// renders an interior `"` as `\"`; cmd has no backslash escape, so it strips
/// the wrapper quotes and hands `\"` onward, and whatever the pane actually
/// runs then receives a literal quote glued into the path and splits at the
/// space. Measured the same day: `--shell=cmd --command=powershell -File
/// "C:\a b\x.ps1"` ran nothing at all, which is why the soak had to give up its
/// quoting (T782). No pre-escape fixes it — CRT quoting can never emit a bare
/// `"`, so the bytes cmd needs are unreachable through a single argv element.
///
/// So the command is re-split here into the elements
/// `windowsCreateCommandLine` renders back into the line cmd needs:
///
///   - split on whitespace that is OUTSIDE quotes; `"` toggles quoting and is
///     otherwise dropped. That is cmd's own tokenizer rather than the CRT's — a
///     backslash is a path separator here, never an escape;
///   - a segment that CARRIED quotes and holds whitespace is emitted bare, so
///     CRT puts real quotes back around it: byte-identical to what the caller
///     wrote, and quotes cmd honours;
///   - a segment that carried quotes and holds NO whitespace would be emitted
///     unquoted by CRT, so any cmd operator inside it is caret-escaped — the
///     caller quoted `a&b` to make it data, and it stays data;
///   - a segment with no quotes is passed through verbatim, so `&&`, `|` and
///     `>` go on being the operators the caller typed.
///
/// One thing does not survive and cannot: an EMPTY quoted argument (`""`),
/// which CRT renders as nothing at all. `-e` is the way to pass an argv whose
/// elements are exact.
pub fn cmdShellArgs(
    arena: Allocator,
    command: []const u8,
) Allocator.Error![]const [:0]const u8 {
    var out: std.ArrayList([:0]const u8) = .empty;
    var seg: std.ArrayList(u8) = .empty;
    defer seg.deinit(arena);

    var in_quotes = false;
    var quoted = false; // this segment carried at least one `"`
    var open = false; // a segment is being accumulated

    var i: usize = 0;
    while (i <= command.len) : (i += 1) {
        if (i < command.len) {
            const ch = command[i];
            if (ch == '"') {
                in_quotes = !in_quotes;
                quoted = true;
                open = true;
                continue;
            }
            if (in_quotes or (ch != ' ' and ch != '\t')) {
                try seg.append(arena, ch);
                open = true;
                continue;
            }
        }
        // Unquoted whitespace, or the end of the string: flush.
        if (open) {
            try out.append(arena, try finishCmdSegment(arena, seg.items, quoted));
            seg.clearRetainingCapacity();
            quoted = false;
            open = false;
        }
    }
    return out.items;
}

/// One `cmdShellArgs` segment, its quotes already removed: caret-escape cmd's
/// operators when the caller had quoted the segment AND
/// `windowsCreateCommandLine` is going to emit it without quotes of its own
/// (which it does for anything holding no space, tab, newline or `"`).
fn finishCmdSegment(
    arena: Allocator,
    text: []const u8,
    quoted: bool,
) Allocator.Error![:0]const u8 {
    if (!quoted) return try arena.dupeZ(u8, text);
    if (std.mem.indexOfAny(u8, text, " \t\n\"") != null) return try arena.dupeZ(u8, text);
    if (std.mem.indexOfAny(u8, text, cmd_special_chars) == null)
        return try arena.dupeZ(u8, text);

    var buf: std.ArrayList(u8) = .empty;
    defer buf.deinit(arena);
    for (text) |ch| {
        if (std.mem.indexOfScalar(u8, cmd_special_chars, ch) != null)
            try buf.append(arena, '^');
        try buf.append(arena, ch);
    }
    return try arena.dupeZ(u8, buf.items);
}

/// The Windows shell-flavor table (spec, "Architecture decisions"): build
/// the argv that runs `command` inside `shell`. The config Command
/// `.direct` argv form is required on Windows — the `.shell` path
/// whitespace-splits with no quoting rules.
///
/// Every flavor keeps the shell ALIVE after the command (Mac behavior:
/// `shell -lic '<cmd>; exec shell -li'`).
///
///   pwsh / powershell  -> shell -NoExit -Command <cmd>
///   cmd                -> shell /K <cmd, re-split by `cmdShellArgs`>
///   wsl                -> shell -e /bin/sh -lic "<cmd>; exec \"$SHELL\" -li"
///                         (runs in the default distro — see below)
///   nu / nushell       -> shell -e <cmd>
///   anything else      -> shell -lic "<cmd>; exec \"shell\" -li"
///                         (posix shells, e.g. git-bash)
///
/// The wsl row is the one that takes an ARGV rather than a command string, and
/// that is why it needs `-e` and an inner shell (T656). `wsl -- <cmd>` hands
/// the rest of the Windows command line to the distro's default shell **as
/// written**, so the quoting Windows applies to a spaced argument survives into
/// the distro and bash looks for a program literally named `"echo hi"` —
/// `command not found`, naming the whole line. `-e` execs an argv instead, so
/// the command reaches `/bin/sh -lic` as one properly-unquoted argument.
///
/// `/bin/sh` because it is the one interpreter every distro is guaranteed to
/// have (it is dash on Ubuntu, and dash accepts `-lic`); `exec "$SHELL" -li`
/// because the pane must be left in the user's REAL login shell, exactly as the
/// posix row leaves it. `$SHELL` is set by WSL from the distro's passwd entry,
/// and falls back to `/bin/sh` if it somehow is not.
pub fn wrapShellCommandArgv(
    arena: Allocator,
    shell: []const u8,
    command: []const u8,
) Allocator.Error![]const [:0]const u8 {
    // T3735: `wsl:<distro>` is the wsl row aimed at one distro.
    if (wslDistroSpec(shell)) |distro| {
        const inner = try wrapShellCommandArgv(arena, wsl_program, command);
        var argv: std.ArrayList([:0]const u8) = .empty;
        try argv.append(arena, wsl_program);
        try argv.append(arena, "-d");
        try argv.append(arena, try arena.dupeZ(u8, distro));
        try argv.appendSlice(arena, inner[1..]);
        return argv.items;
    }
    var base = std.fs.path.basename(shell);
    if (std.ascii.endsWithIgnoreCase(base, ".exe")) base = base[0 .. base.len - 4];

    var argv: std.ArrayList([:0]const u8) = .empty;
    try argv.append(arena, try arena.dupeZ(u8, shell));
    if (std.ascii.eqlIgnoreCase(base, "pwsh") or
        std.ascii.eqlIgnoreCase(base, "powershell"))
    {
        try argv.append(arena, "-NoExit");
        try argv.append(arena, "-Command");
        try argv.append(arena, try arena.dupeZ(u8, command));
    } else if (std.ascii.eqlIgnoreCase(base, "cmd")) {
        try argv.append(arena, "/K");
        for (try cmdShellArgs(arena, command)) |part| try argv.append(arena, part);
    } else if (std.ascii.eqlIgnoreCase(base, "wsl")) {
        try argv.append(arena, "-e");
        try argv.append(arena, wsl_inner_shell);
        try argv.append(arena, "-lic");
        try argv.append(arena, try std.fmt.allocPrintSentinel(
            arena,
            "{s}; exec \"${{SHELL:-{s}}}\" -li",
            .{ command, wsl_inner_shell },
            0,
        ));
    } else if (std.ascii.eqlIgnoreCase(base, "nu") or
        std.ascii.eqlIgnoreCase(base, "nushell"))
    {
        try argv.append(arena, "-e");
        try argv.append(arena, try arena.dupeZ(u8, command));
    } else {
        // Mac parity: run the command, then exec a login shell so the pane
        // survives with the profile loaded. The exec target is quoted for
        // spaced Windows paths (C:\Program Files\Git\bin\bash.exe).
        try argv.append(arena, "-lic");
        try argv.append(arena, try std.fmt.allocPrintSentinel(
            arena,
            "{s}; exec \"{s}\" -li",
            .{ command, shell },
            0,
        ));
    }
    return argv.items;
}

/// The program a WSL shell spec runs.
pub const wsl_program = "wsl.exe";

/// The prefix that names one WSL distro as a shell (T3735): `wsl:Ubuntu`.
pub const wsl_spec_prefix = "wsl:";

/// The distro a `wsl:<distro>` shell spec names, or null when `spec` is not
/// that form (an empty distro is not that form either).
pub fn wslDistroSpec(spec: []const u8) ?[]const u8 {
    if (spec.len <= wsl_spec_prefix.len) return null;
    if (!std.ascii.startsWithIgnoreCase(spec, wsl_spec_prefix)) return null;
    const distro = std.mem.trim(u8, spec[wsl_spec_prefix.len..], " \t");
    return if (distro.len == 0) null else distro;
}

/// Whether `spec` names a WSL shell at all: `wsl:<distro>`, or a bare `wsl` /
/// `wsl.exe` / a path ending in `wsl.exe`.
pub fn isWslShell(spec: []const u8) bool {
    if (wslDistroSpec(spec) != null) return true;
    var base = std.fs.path.basename(spec);
    if (std.ascii.endsWithIgnoreCase(base, ".exe")) base = base[0 .. base.len - 4];
    return std.ascii.eqlIgnoreCase(base, "wsl");
}

/// The program a shell spec launches - `wsl.exe` for `wsl:<distro>`, the spec
/// itself otherwise. What an agent's OPEN.shell carries, so an agent that
/// predates the spec never tries to run `wsl:Ubuntu` as a file name.
pub fn shellProgram(spec: []const u8) []const u8 {
    return if (wslDistroSpec(spec) != null) wsl_program else spec;
}

/// The interactive argv for a WSL shell with no command (T3735):
/// `wsl.exe [-d <distro>] --cd <folder>`. The folder is the explicit
/// working directory when one was given (`--cd` takes a Linux path or a
/// Windows one), else `~` - the distro's own home, never the slow `/mnt/c`
/// mirror of whatever Windows folder the pane was spawned in.
pub fn wslInteractiveArgv(
    arena: Allocator,
    spec: []const u8,
    working_directory: ?[]const u8,
) Allocator.Error![]const [:0]const u8 {
    var argv: std.ArrayList([:0]const u8) = .empty;
    if (wslDistroSpec(spec)) |distro| {
        try argv.append(arena, wsl_program);
        try argv.append(arena, "-d");
        try argv.append(arena, try arena.dupeZ(u8, distro));
    } else {
        try argv.append(arena, try arena.dupeZ(u8, spec));
    }
    try argv.append(arena, "--cd");
    const wd: ?[]const u8 = if (working_directory) |w| (if (w.len > 0) w else null) else null;
    try argv.append(arena, try arena.dupeZ(u8, wd orelse "~"));
    return argv.items;
}

/// The argv a LOCAL exec pane (no session-persistence agent) spawns for a verb
/// that may carry `-e`, `--command` and `--shell` (T1665), or null for the
/// config's default command:
///
///   -e <argv…>         -> the argv verbatim (`-e` means "exec exactly this")
///   --command=<cmd>    -> `wrapShellCommandArgv(<shell>, cmd)`, where <shell> is
///                         `--shell` else `default_shell`
///   --shell=<s> alone  -> `<s>`, interactive — the same bare `<shell>` the
///                         agent spawns for an OPEN carrying a shell and no
///                         command, so persistence on and off open one shell
///   none of them       -> null
///
/// The third row is the fix: it used to fall through to null, so with
/// `session-persistence = false` a `--shell=pwsh` pane silently opened the
/// default shell. An empty `--shell=` is "not given", as on the agent path.
pub fn localExecArgv(
    arena: Allocator,
    e_args: []const [:0]const u8,
    command: ?[]const u8,
    shell_flag: ?[]const u8,
    default_shell: []const u8,
) Allocator.Error!?[]const [:0]const u8 {
    if (e_args.len > 0) return e_args;
    const shell: ?[]const u8 = if (shell_flag) |s| (if (s.len > 0) s else null) else null;
    if (command) |cmd| return try wrapShellCommandArgv(arena, shell orelse default_shell, cmd);
    const s = shell orelse return null;
    const argv = try arena.alloc([:0]const u8, 1);
    argv[0] = try arena.dupeZ(u8, s);
    return argv;
}

/// The `+send-keys` argument that says "these bytes are final" (T661).
///
/// The CLI resolves every keypress to the byte a terminal sends for it before
/// the request leaves: `Enter` and a trailing newline both become CR, and a
/// newline in the MIDDLE of a text argument stays LF because it is content.
/// So every newline still in a marked request is CONTENT, and a server may
/// only touch it under the terminal-wide paste convention (`input.paste`:
/// verbatim to a program in bracketed-paste mode, LF mapped to CR otherwise)
/// — never unconditionally. Rewriting an interior LF for a TUI is the
/// divergence T604 documented and T661 removed, and rewriting a
/// `--keys-file=` trailing LF makes a prompt file submit itself against D52.
///
/// It exists because the flat `--keys=` payload from a resolved CLI and from a
/// pre-T604 one — where `\n` did mean Enter — are byte-indistinguishable. A
/// single all-text send carries no `--segments=` to key off (the CLI only
/// emits that when there is a boundary to preserve), so the generation has to
/// be stated rather than guessed.
///
/// Purely additive: a server that predates it ignores an argument it does not
/// know and normalizes as it always did, and the macOS server — which never
/// normalized in the first place — ignores it forever.
pub const keys_resolved_prefix = "--keys-resolved=";

/// The argument the CLI sends. A value is carried rather than a bare flag so
/// the wire shape matches every other `+send-keys` argument.
pub const keys_resolved_arg = keys_resolved_prefix ++ "1";

/// Whether a `--keys-resolved=` VALUE (everything after the prefix) means
/// resolved. Anything but an explicit `0` counts, so a value this build does
/// not recognize errs toward the newer, correct behavior rather than silently
/// reinstating the rewrite.
pub fn keysResolvedValue(value: []const u8) bool {
    return !std.mem.eql(u8, value, "0");
}

/// ConPTY input convention: Enter is CR. A bare LF never comes from a real
/// keyboard and Windows shells don't execute on it, but the send-keys `\n`
/// notation means "Enter" to the user — normalize LF and CRLF to CR.
/// Returns an owned slice (length <= bytes.len).
///
/// Unconditional, so it is only for a request WITHOUT `keys_resolved_arg`
/// above. A resolved CLI has already spelled Enter as CR, and every LF still
/// in its payload is content — content a bracketed-paste receiver must get
/// verbatim. See `verbs.prepareRun` (apprt/ipc/verbs.zig) for the three-way rule.
pub fn normalizeConptyInput(alloc: Allocator, bytes: []const u8) Allocator.Error![]u8 {
    const normalized = try alloc.alloc(u8, bytes.len);
    errdefer alloc.free(normalized);
    var n: usize = 0;
    var i: usize = 0;
    while (i < bytes.len) : (i += 1) {
        const b = bytes[i];
        if (b == '\n') {
            normalized[n] = '\r';
        } else if (b == '\r' and i + 1 < bytes.len and bytes[i + 1] == '\n') {
            normalized[n] = '\r';
            i += 1;
        } else {
            normalized[n] = b;
        }
        n += 1;
    }
    return alloc.realloc(normalized, n) catch normalized[0..n];
}

/// Validate a `+rearrange` layout node (shape + direction) and collect its
/// pane names in traversal order. Returns an error MESSAGE (arena-owned)
/// or null when valid — callers wrap it in their error response.
pub fn validateLayout(
    arena: Allocator,
    node: std.json.Value,
    names: *std.ArrayList([]const u8),
) Allocator.Error!?[]u8 {
    if (node != .object)
        return try arena.dupe(u8, "layout node must have either 'pane' or 'direction'");
    const obj = node.object;

    if (obj.get("pane")) |pane| {
        if (pane != .string)
            return try arena.dupe(u8, "layout node must have either 'pane' or 'direction'");
        try names.append(arena, pane.string);
        return null;
    }

    const direction = obj.get("direction") orelse
        return try arena.dupe(u8, "layout node must have either 'pane' or 'direction'");
    if (direction != .string or
        (!std.ascii.eqlIgnoreCase(direction.string, "horizontal") and
            !std.ascii.eqlIgnoreCase(direction.string, "vertical")))
    {
        return try std.fmt.allocPrint(
            arena,
            "invalid direction '{s}' (expected 'horizontal' or 'vertical')",
            .{if (direction == .string) direction.string else "?"},
        );
    }
    const left = obj.get("left") orelse
        return try arena.dupe(u8, "split node must have 'left' child");
    const right = obj.get("right") orelse
        return try arena.dupe(u8, "split node must have 'right' child");

    if (try validateLayout(arena, left, names)) |err| return err;
    if (try validateLayout(arena, right, names)) |err| return err;
    return null;
}

/// First duplicate in `names`, or null. (+rearrange rejects duplicates.)
pub fn firstDuplicate(names: []const []const u8) ?[]const u8 {
    for (names, 0..) |a, i| {
        for (names[i + 1 ..]) |b| {
            if (std.mem.eql(u8, a, b)) return a;
        }
    }
    return null;
}

// -----------------------------------------------------------------------------

const testing = std.testing;

fn testArena() std.heap.ArenaAllocator {
    return std.heap.ArenaAllocator.init(testing.allocator);
}

test "autoLaunchDirectory: returns a real path, ignores inherit/home/empty" {
    // A real path is what the auto-launched instance should start in.
    try testing.expectEqualStrings("D:\\git\\ghoztty", autoLaunchDirectory(&[_][]const u8{
        "--target=main", "--working-directory=D:\\git\\ghoztty", "--command=claude",
    }).?);

    // The sentinels resolve elsewhere: `inherit` IS the fallback behavior and
    // `home` is expanded app-side, so neither changes the spawn.
    try testing.expect(autoLaunchDirectory(&[_][]const u8{"--working-directory=inherit"}) == null);
    try testing.expect(autoLaunchDirectory(&[_][]const u8{"--working-directory=home"}) == null);

    // Nothing to go on ⇒ inherit (null), never an empty string CreateProcessW
    // would reject.
    try testing.expect(autoLaunchDirectory(&[_][]const u8{"--working-directory="}) == null);
    try testing.expect(autoLaunchDirectory(&[_][]const u8{"--working-directory=   "}) == null);
    try testing.expect(autoLaunchDirectory(&[_][]const u8{"--target=main"}) == null);
    try testing.expect(autoLaunchDirectory(null) == null);

    // A flag that merely starts the same way is not a match.
    try testing.expect(autoLaunchDirectory(&[_][]const u8{"--working-directory-ish=/tmp"}) == null);

    // Last occurrence wins (the request parser's rule).
    try testing.expectEqualStrings("/second", autoLaunchDirectory(&[_][]const u8{
        "--working-directory=/first", "--working-directory=/second",
    }).?);
}

test "autoLaunchCwdArg: plain path is passed unquoted" {
    var buf: [256]u8 = undefined;
    try testing.expectEqualStrings(
        "--working-directory=D:\\git\\ghoztty",
        autoLaunchCwdArg(&buf, "D:\\git\\ghoztty").?,
    );
    // A trailing backslash outside quotes is literal — no doubling.
    try testing.expectEqualStrings(
        "--working-directory=C:\\x\\",
        autoLaunchCwdArg(&buf, "C:\\x\\").?,
    );
}

test "autoLaunchCwdArg: whitespace quotes the whole token" {
    var buf: [256]u8 = undefined;
    try testing.expectEqualStrings(
        "\"--working-directory=C:\\my dir\"",
        autoLaunchCwdArg(&buf, "C:\\my dir").?,
    );
    try testing.expectEqualStrings(
        "\"--working-directory=C:\\a\tb\"",
        autoLaunchCwdArg(&buf, "C:\\a\tb").?,
    );
}

test "autoLaunchCwdArg: trailing backslashes are doubled inside quotes" {
    var buf: [256]u8 = undefined;
    // One trailing backslash would escape the closing quote; it is doubled.
    try testing.expectEqualStrings(
        "\"--working-directory=C:\\my dir\\\\\"",
        autoLaunchCwdArg(&buf, "C:\\my dir\\").?,
    );
    // A whole run doubles, not just the last one.
    try testing.expectEqualStrings(
        "\"--working-directory=C:\\my dir\\\\\\\\\"",
        autoLaunchCwdArg(&buf, "C:\\my dir\\\\").?,
    );
    // Interior backslashes are untouched.
    try testing.expectEqualStrings(
        "\"--working-directory=C:\\a b\\c\"",
        autoLaunchCwdArg(&buf, "C:\\a b\\c").?,
    );
}

test "autoLaunchCwdArg: unrepresentable paths return null" {
    var buf: [256]u8 = undefined;
    // An embedded quote cannot appear in a Windows path and cannot be
    // round-tripped through the command line — refuse rather than mangle.
    try testing.expect(autoLaunchCwdArg(&buf, "C:\\evil\"dir") == null);

    // A buffer too small refuses rather than truncating to a wrong path.
    var tiny: [8]u8 = undefined;
    try testing.expect(autoLaunchCwdArg(&tiny, "D:\\git\\ghoztty") == null);
}

test "parseSetBannerArgs: text joined, \\n unescaped, trimmed" {
    var arena = testArena();
    defer arena.deinit();
    const args = [_][]const u8{ "--target=dev", "**PR #1**", "ready\\nline2 " };
    const parsed = try parseSetBannerArgs(arena.allocator(), &args);
    try testing.expectEqualStrings("dev", parsed.target.?);
    try testing.expectEqualStrings("**PR #1** ready\nline2", parsed.text);
    try testing.expect(!parsed.clear);
}

test "parseSetBannerArgs: --clear, empty text implies clear, no args" {
    var arena = testArena();
    defer arena.deinit();

    const cleared = try parseSetBannerArgs(arena.allocator(), &[_][]const u8{
        "--target=dev", "--clear", "ignored text",
    });
    try testing.expect(cleared.clear);
    try testing.expectEqualStrings("dev", cleared.target.?);

    const empty = try parseSetBannerArgs(arena.allocator(), &[_][]const u8{
        "--target=dev", "  ", "\\n",
    });
    try testing.expect(empty.clear);

    const none = try parseSetBannerArgs(arena.allocator(), null);
    try testing.expect(none.clear);
    try testing.expect(none.target == null);
}

test "parseVerbArgs: full flag set" {
    var arena = testArena();
    defer arena.deinit();
    const args = [_][]const u8{
        "--target=dev",              "--working-directory=C:\\src", "--command=npm run dev",
        "--shell=pwsh",              "--title=Dev",                 "--split=down",
        "--split-command=htop",      "--name=term",                 "--state=busy",
        "--pane=logs",               "--percent=30",                "--lines=10",
        "--no-activate",             "--env=A=1",                   "--env=B=x=y",
        "--layout={\"pane\":\"a\"}", "--pid=4242",
        "--from-focused",            "--color=#334455",
        "--split-color=random",
    };
    const parsed = try parseVerbArgs(arena.allocator(), &args);
    try testing.expectEqualStrings("dev", parsed.target.?);
    try testing.expectEqualStrings("C:\\src", parsed.working_directory.?);
    try testing.expectEqualStrings("npm run dev", parsed.command.?);
    try testing.expectEqualStrings("pwsh", parsed.shell.?);
    try testing.expectEqualStrings("Dev", parsed.title.?);
    try testing.expectEqualStrings("down", parsed.split_direction.?);
    try testing.expectEqualStrings("htop", parsed.split_command.?);
    try testing.expectEqualStrings("term", parsed.name.?);
    try testing.expectEqualStrings("busy", parsed.state.?);
    try testing.expectEqualStrings("logs", parsed.pane.?);
    try testing.expectEqual(@as(?i64, 30), parsed.percent);
    try testing.expectEqual(@as(?i64, 10), parsed.lines);
    // `--no-activate` names the default (T1797): accepted, sets nothing.
    try testing.expect(!parsed.focus);
    try testing.expect(parsed.from_focused);
    try testing.expectEqualStrings("#334455", parsed.color.?);
    try testing.expectEqualStrings("random", parsed.split_color.?);
    try testing.expectEqual(@as(usize, 2), parsed.env.len);
    try testing.expectEqualStrings("A", parsed.env[0].key);
    try testing.expectEqualStrings("1", parsed.env[0].value);
    // --env values may themselves contain '=': split on the FIRST one.
    try testing.expectEqualStrings("B", parsed.env[1].key);
    try testing.expectEqualStrings("x=y", parsed.env[1].value);
    try testing.expectEqualStrings("{\"pane\":\"a\"}", parsed.layout.?);
    try testing.expectEqual(@as(?u32, 4242), parsed.pid);
}

test "parseVerbArgs: --caller-pane= is captured, not dropped as an unknown flag" {
    var arena = testArena();
    defer arena.deinit();

    const parsed = try parseVerbArgs(arena.allocator(), &[_][]const u8{
        "--direction=right", "--caller-pane=PANE-1",
    });
    try testing.expectEqualStrings("PANE-1", parsed.caller_pane.?);
    // It is NOT --pane=: the two must stay distinguishable, because only one
    // of them is a hard error when it resolves to nothing.
    try testing.expect(parsed.pane == null);

    const none = try parseVerbArgs(arena.allocator(), &[_][]const u8{"--direction=right"});
    try testing.expect(none.caller_pane == null);
}

/// `isAlive` for the precedence tests: only "PANE-1" names a live pane.
fn testPaneAlive(_: void, name: []const u8) bool {
    return std.mem.eql(u8, name, "PANE-1");
}

test "callerAnchorPane: anchors at the invoking pane when the caller named none" {
    const args = try parseVerbArgs(testing.allocator, &[_][]const u8{
        "--direction=right", "--caller-pane=PANE-1",
    });
    try testing.expectEqualStrings(
        "PANE-1",
        callerAnchorPane(args, {}, testPaneAlive).?,
    );
}

test "callerAnchorPane: an anchor the caller named explicitly wins" {
    // --target, --pane and --from-focused are the caller saying WHERE it wants
    // the command to land; the caller pane is only the default.
    const with_target = try parseVerbArgs(testing.allocator, &[_][]const u8{
        "--target=dev", "--caller-pane=PANE-1",
    });
    try testing.expect(callerAnchorPane(with_target, {}, testPaneAlive) == null);

    const with_pane = try parseVerbArgs(testing.allocator, &[_][]const u8{
        "--pane=logs", "--caller-pane=PANE-1",
    });
    try testing.expect(callerAnchorPane(with_pane, {}, testPaneAlive) == null);

    const focused = try parseVerbArgs(testing.allocator, &[_][]const u8{
        "--from-focused", "--caller-pane=PANE-1",
    });
    try testing.expect(callerAnchorPane(focused, {}, testPaneAlive) == null);
}

test "callerAnchorPane: an absent or empty pane id keeps the focused-window fallback" {
    const absent = try parseVerbArgs(testing.allocator, &[_][]const u8{"--direction=right"});
    try testing.expect(callerAnchorPane(absent, {}, testPaneAlive) == null);

    const empty = try parseVerbArgs(testing.allocator, &[_][]const u8{"--caller-pane="});
    try testing.expect(callerAnchorPane(empty, {}, testPaneAlive) == null);
}

test "callerAnchorPane: a caller pane that no longer resolves falls back" {
    // A script outliving its own pane is ordinary, so this is a fallback and
    // never an error - the difference from an explicit `--pane=` that names
    // nothing, which stays a hard error in the handler.
    const gone = try parseVerbArgs(testing.allocator, &[_][]const u8{"--caller-pane=PANE-GONE"});
    try testing.expect(callerAnchorPane(gone, {}, testPaneAlive) == null);
}

test "newWindowFirstPaneName: --name names the first pane unless --split takes it" {
    var arena = testArena();
    defer arena.deinit();
    const alloc = arena.allocator();

    // The T968 shape: no --split, so the first pane is the pane being named.
    const bare = try parseVerbArgs(alloc, &[_][]const u8{"--name=worker"});
    try testing.expectEqualStrings("worker", newWindowFirstPaneName(bare).?);

    // Alongside --target the window keeps its name and the pane gets its own.
    const both = try parseVerbArgs(alloc, &[_][]const u8{ "--target=main", "--name=worker" });
    try testing.expectEqualStrings("worker", newWindowFirstPaneName(both).?);

    // A viewer window's one pane is named the same way.
    const viewer = try parseVerbArgs(alloc, &[_][]const u8{ "--view=README.md", "--name=doc" });
    try testing.expectEqualStrings("doc", newWindowFirstPaneName(viewer).?);

    // With --split the name belongs to the inline split pane instead.
    const split = try parseVerbArgs(alloc, &[_][]const u8{ "--split=down", "--name=worker" });
    try testing.expect(newWindowFirstPaneName(split) == null);

    // No name, or an empty one, names nothing.
    const none = try parseVerbArgs(alloc, &[_][]const u8{"--target=main"});
    try testing.expect(newWindowFirstPaneName(none) == null);
    const empty = try parseVerbArgs(alloc, &[_][]const u8{"--name="});
    try testing.expect(newWindowFirstPaneName(empty) == null);
}

test "droppedOnExistingTarget: names exactly the flags the caller passed" {
    var arena = testArena();
    defer arena.deinit();
    const alloc = arena.allocator();

    const parsed = try parseVerbArgs(alloc, &[_][]const u8{
        "--target=main", "--working-directory=C:\\src", "--command=claude",
    });
    const dropped = (try droppedOnExistingTarget(alloc, parsed)).?;
    try testing.expectEqualStrings("--command, --working-directory", dropped);
}

test "droppedOnExistingTarget: the CLI's implicit cwd never counts" {
    var arena = testArena();
    defer arena.deinit();
    const alloc = arena.allocator();

    // A bare `+new-window --target=x` always arrives with the CLI's own cwd
    // inserted and marked; that is the default, not a request.
    const bare = try parseVerbArgs(alloc, &[_][]const u8{
        "--target=main", "--working-directory=C:\\wherever", "--cwd-implicit",
    });
    try testing.expect(bare.cwd_implicit);
    try testing.expect(try droppedOnExistingTarget(alloc, bare) == null);

    // ...but an explicit --working-directory alongside the marker still counts
    // for OTHER flags: only the cwd mention is suppressed.
    const with_cmd = try parseVerbArgs(alloc, &[_][]const u8{
        "--target=main", "--working-directory=C:\\wherever", "--cwd-implicit",
        "--command=claude",
    });
    try testing.expectEqualStrings(
        "--command",
        (try droppedOnExistingTarget(alloc, with_cmd)).?,
    );
}

test "droppedOnExistingTarget: -e, --view, split flags and --env all count" {
    var arena = testArena();
    defer arena.deinit();
    const alloc = arena.allocator();

    const parsed = try parseVerbArgs(alloc, &[_][]const u8{
        "--target=main", "--view=README.md",   "--title=T",
        "--split=down",  "--split-command=ls", "--name=p",
        "--color=#123",  "--env=A=1",          "-e",
        "cmd",           "/c",                 "dir",
    });
    try testing.expectEqualStrings(
        "-e, --view, --title, --split, --split-command, --name, --color, --env",
        (try droppedOnExistingTarget(alloc, parsed)).?,
    );

    // Target + --no-activate alone: nothing meaningful was dropped.
    const quiet = try parseVerbArgs(alloc, &[_][]const u8{
        "--target=main", "--no-activate",
    });
    try testing.expect(try droppedOnExistingTarget(alloc, quiet) == null);
}

// T1797: the flag vocabulary of the background-by-default contract, case for
// case with the Mac's IPCFocusPolicyTests so the two parsers cannot disagree.
test "parseVerbArgs: --focus opts in; background is the default" {
    var arena = testArena();
    defer arena.deinit();
    const a = arena.allocator();

    try testing.expect(!(try parseVerbArgs(a, &[_][]const u8{ "--target=dev", "--view=README.md" })).focus);
    try testing.expect((try parseVerbArgs(a, &[_][]const u8{ "--focus", "--view=README.md" })).focus);

    // `--no-activate` names the default: accepted, harmless, leaks nowhere.
    const legacy = try parseVerbArgs(a, &[_][]const u8{ "--no-activate", "--target=x", "-e", "zsh" });
    try testing.expect(!legacy.focus);
    try testing.expectEqualStrings("x", legacy.target.?);
    try testing.expectEqual(@as(usize, 1), legacy.e_args.len);

    // A no-op cannot override an explicit request, in either order.
    try testing.expect((try parseVerbArgs(a, &[_][]const u8{ "--focus", "--no-activate" })).focus);
    // T2938: `+close --force` is a switch; absent means a plain close.
    try testing.expect((try parseVerbArgs(a, &[_][]const u8{ "--target=x", "--force" })).force);
    try testing.expect(!(try parseVerbArgs(a, &[_][]const u8{"--target=x"})).force);
    try testing.expect((try parseVerbArgs(a, &[_][]const u8{ "--no-activate", "--focus" })).focus);

    // After `-e` everything is the command being run.
    const dash_e = try parseVerbArgs(a, &[_][]const u8{ "-e", "mytool", "--focus" });
    try testing.expect(!dash_e.focus);
    try testing.expectEqualStrings("--focus", dash_e.e_args[1]);

    // Boolean spellings; anything else is not a focus flag at all.
    try testing.expect((try parseVerbArgs(a, &[_][]const u8{"--focus=true"})).focus);
    try testing.expect(!(try parseVerbArgs(a, &[_][]const u8{"--focus=false"})).focus);
    try testing.expect(!(try parseVerbArgs(a, &[_][]const u8{ "--focus", "--focus=false" })).focus);
    try testing.expect(!(try parseVerbArgs(a, &[_][]const u8{"--focus=yes"})).focus);
    try testing.expect(!(try parseVerbArgs(a, &[_][]const u8{"--focused"})).focus);

    // `+new-remote-window` shares this parser, so it reads the same flag.
    try testing.expect((try parseVerbArgs(a, &[_][]const u8{ "--host=h", "--port=1", "--focus" })).focus);
}

test "parseVerbArgs: --view is captured, not dropped as an unknown flag" {
    var arena = testArena();
    defer arena.deinit();

    // A path and a URL are both just the flag's value here; classification
    // (and relative-path resolution) happens CLI-side in cli/view_arg.zig.
    const file = try parseVerbArgs(arena.allocator(), &[_][]const u8{
        "--target=dev", "--view=D:\\git\\ghoztty\\README.md",
    });
    try testing.expectEqualStrings("D:\\git\\ghoztty\\README.md", file.view.?);

    const url = try parseVerbArgs(arena.allocator(), &[_][]const u8{"--view=https://example.com"});
    try testing.expectEqualStrings("https://example.com", url.view.?);

    // Absent stays absent — a terminal request must not look like a viewer.
    const none = try parseVerbArgs(arena.allocator(), &[_][]const u8{"--target=dev"});
    try testing.expect(none.view == null);
}

test "viewConflictsWithCommand: --command and -e both conflict, alone neither does" {
    var arena = testArena();
    defer arena.deinit();
    const alloc = arena.allocator();

    const with_command = try parseVerbArgs(alloc, &[_][]const u8{
        "--view=README.md", "--command=pwsh",
    });
    try testing.expect(viewConflictsWithCommand(with_command));

    // `-e` is a command too: Mac folds it into `config.command` before the
    // same check, so a `--view -e` line must be rejected on both platforms.
    const with_e = try parseVerbArgs(alloc, &[_][]const u8{
        "--view=README.md", "-e", "pwsh", "-NoLogo",
    });
    try testing.expect(viewConflictsWithCommand(with_e));

    // Each one on its own is a perfectly good request.
    const view_only = try parseVerbArgs(alloc, &[_][]const u8{"--view=README.md"});
    try testing.expect(!viewConflictsWithCommand(view_only));
    const command_only = try parseVerbArgs(alloc, &[_][]const u8{"--command=pwsh"});
    try testing.expect(!viewConflictsWithCommand(command_only));

    // `--split-command` is NOT a conflict: it configures the OTHER pane of an
    // inline split, which stays a terminal. Mac checks `config.command` only.
    const split_command = try parseVerbArgs(alloc, &[_][]const u8{
        "--view=README.md", "--split-command=pwsh",
    });
    try testing.expect(!viewConflictsWithCommand(split_command));
}

test "viewMode: web is http(s)/about, and everything else is a file" {
    // The three the win32 server builds a live pane for as of T374.
    try testing.expectEqual(ViewMode.web, viewMode("http://localhost:3000"));
    try testing.expectEqual(ViewMode.web, viewMode("https://example.com/a/b?c=d"));
    try testing.expectEqual(ViewMode.web, viewMode("about:blank"));

    // Schemes are case-insensitive (RFC 3986 §3.1); a pasted address is a URL
    // however the user's clipboard capitalized it.
    try testing.expectEqual(ViewMode.web, viewMode("HTTPS://example.com"));
    try testing.expectEqual(ViewMode.web, viewMode("Http://example.com"));

    // The reason this is not "does it contain `://`". A `file://` URL NAMES A
    // FILE: handing it to a browser renders markdown as raw text, which is the
    // silently-wrong-pane defect one level down from the unknown-flag drop.
    try testing.expectEqual(ViewMode.file, viewMode("file:///c:/src/README.md"));

    // Plain paths, in both platforms' spellings, plus a bare host (which the
    // omnibox will complete later — it is not a URL yet).
    try testing.expectEqual(ViewMode.file, viewMode("README.md"));
    try testing.expectEqual(ViewMode.file, viewMode("C:\\src\\repo\\README.md"));
    try testing.expectEqual(ViewMode.file, viewMode("/usr/share/doc/x.md"));
    try testing.expectEqual(ViewMode.file, viewMode("\\\\server\\share\\x.md"));
    try testing.expectEqual(ViewMode.file, viewMode("example.com"));

    // A prefix of a scheme is not a scheme, and an empty value is not a URL.
    try testing.expectEqual(ViewMode.file, viewMode("http"));
    try testing.expectEqual(ViewMode.file, viewMode("about"));
    try testing.expectEqual(ViewMode.file, viewMode(""));
}

test "parseVerbArgs: -e captures everything after, no flag parsing" {
    var arena = testArena();
    defer arena.deinit();
    const args = [_][]const u8{ "--target=x", "-e", "cmd", "/K", "--target=not-a-flag" };
    const parsed = try parseVerbArgs(arena.allocator(), &args);
    try testing.expectEqualStrings("x", parsed.target.?);
    try testing.expectEqual(@as(usize, 3), parsed.e_args.len);
    try testing.expectEqualStrings("--target=not-a-flag", parsed.e_args[2]);
}

test "parseVerbArgs: remote-window flags (--host/--port/--relay/--device/--token)" {
    var arena = testArena();
    defer arena.deinit();
    const args = [_][]const u8{
        "--host=winbox", "--port=7777",     "--relay=https://r.example",
        "--device=dev1", "--token=abc.def",
    };
    const parsed = try parseVerbArgs(arena.allocator(), &args);
    try testing.expectEqualStrings("winbox", parsed.host.?);
    try testing.expectEqual(@as(u16, 7777), parsed.port);
    try testing.expectEqualStrings("https://r.example", parsed.relay.?);
    try testing.expectEqualStrings("dev1", parsed.device.?);
    try testing.expectEqualStrings("abc.def", parsed.token.?);
}

test "parseVerbArgs: bad or out-of-range --port parses as 0 (absent)" {
    var arena = testArena();
    defer arena.deinit();
    for ([_][]const u8{ "--port=abc", "--port=70000", "--port=-1", "--port=" }) |bad| {
        const args = [_][]const u8{bad};
        const parsed = try parseVerbArgs(arena.allocator(), &args);
        try testing.expectEqual(@as(u16, 0), parsed.port);
    }
}

test "parseVerbArgs: --direction aliases --split" {
    var arena = testArena();
    defer arena.deinit();
    const args = [_][]const u8{"--direction=left"};
    const parsed = try parseVerbArgs(arena.allocator(), &args);
    try testing.expectEqualStrings("left", parsed.split_direction.?);
}

test "parseVerbArgs: --config is a valueless flag, off unless given (T893)" {
    var arena = testArena();
    defer arena.deinit();

    // Absent.
    {
        const args = [_][]const u8{"--target=dev"};
        const parsed = try parseVerbArgs(arena.allocator(), &args);
        try testing.expect(!parsed.config);
    }

    // Alone: the app-wide form names no target.
    {
        const args = [_][]const u8{"--config"};
        const parsed = try parseVerbArgs(arena.allocator(), &args);
        try testing.expect(parsed.config);
        try testing.expect(parsed.target == null);
    }

    // Both: parsed, so the server can REFUSE the combination rather than
    // silently picking one of the two reloads.
    {
        const args = [_][]const u8{ "--config", "--target=dev" };
        const parsed = try parseVerbArgs(arena.allocator(), &args);
        try testing.expect(parsed.config);
        try testing.expectEqualStrings("dev", parsed.target.?);
    }
}

test "wrapShellCommandArgv: every flavor branch" {
    var arena = testArena();
    defer arena.deinit();
    const alloc = arena.allocator();

    const cases = [_]struct { shell: []const u8, expect: []const []const u8 }{
        .{ .shell = "pwsh", .expect = &.{ "pwsh", "-NoExit", "-Command", "echo hi" } },
        .{ .shell = "pwsh.exe", .expect = &.{ "pwsh.exe", "-NoExit", "-Command", "echo hi" } },
        .{ .shell = "C:\\Program Files\\PowerShell\\7\\pwsh.exe", .expect = &.{ "C:\\Program Files\\PowerShell\\7\\pwsh.exe", "-NoExit", "-Command", "echo hi" } },
        .{ .shell = "PowerShell.exe", .expect = &.{ "PowerShell.exe", "-NoExit", "-Command", "echo hi" } },
        // T1601: cmd takes the command re-split rather than as one element —
        // `echo hi` has no quoting to preserve, so the rendered line is the
        // same one it always got (`cmd /K echo hi`).
        .{ .shell = "cmd.exe", .expect = &.{ "cmd.exe", "/K", "echo", "hi" } },
        .{ .shell = "CMD", .expect = &.{ "CMD", "/K", "echo", "hi" } },
        // T656: an argv, not a command string — `wsl -- <cmd>` lets Windows'
        // own quoting reach the distro's shell as part of the command.
        .{ .shell = "wsl.exe", .expect = &.{ "wsl.exe", "-e", "/bin/sh", "-lic", "echo hi; exec \"${SHELL:-/bin/sh}\" -li" } },
        .{ .shell = "WSL", .expect = &.{ "WSL", "-e", "/bin/sh", "-lic", "echo hi; exec \"${SHELL:-/bin/sh}\" -li" } },
        .{ .shell = "nu", .expect = &.{ "nu", "-e", "echo hi" } },
        .{ .shell = "nushell.exe", .expect = &.{ "nushell.exe", "-e", "echo hi" } },
        .{ .shell = "C:\\Program Files\\Git\\bin\\bash.exe", .expect = &.{ "C:\\Program Files\\Git\\bin\\bash.exe", "-lic", "echo hi; exec \"C:\\Program Files\\Git\\bin\\bash.exe\" -li" } },
        .{ .shell = "zsh", .expect = &.{ "zsh", "-lic", "echo hi; exec \"zsh\" -li" } },
        // A `/` path reads the same on every host.
        .{ .shell = "/usr/bin/zsh", .expect = &.{ "/usr/bin/zsh", "-lic", "echo hi; exec \"/usr/bin/zsh\" -li" } },
    };
    for (cases) |case| {
        // A `C:\` path is a path only where the host's basename reads `\`
        // (T3331: on Linux it is one file name, and no flavor matches).
        if (builtin.os.tag != .windows and std.mem.indexOfScalar(u8, case.shell, '\\') != null) continue;
        const argv = try wrapShellCommandArgv(alloc, case.shell, "echo hi");
        try testing.expectEqual(case.expect.len, argv.len);
        for (case.expect, argv) |want, got| try testing.expectEqualStrings(want, got);
    }
}

test "wsl shell spec: wsl:<distro> names a distro (T3735)" {
    try testing.expectEqualStrings("Ubuntu", wslDistroSpec("wsl:Ubuntu").?);
    try testing.expectEqualStrings("Ubuntu-22.04", wslDistroSpec("WSL: Ubuntu-22.04").?);
    try testing.expect(wslDistroSpec("wsl:") == null);
    try testing.expect(wslDistroSpec("wsl: ") == null);
    try testing.expect(wslDistroSpec("wsl.exe") == null);
    try testing.expect(wslDistroSpec("pwsh") == null);

    try testing.expect(isWslShell("wsl:Debian"));
    try testing.expect(isWslShell("wsl"));
    try testing.expect(isWslShell("WSL.EXE"));
    try testing.expect(!isWslShell("pwsh.exe"));
    try testing.expect(!isWslShell("wslconfig.exe"));
    if (builtin.os.tag == .windows) try testing.expect(isWslShell("C:\\Windows\\System32\\wsl.exe"));

    try testing.expectEqualStrings("wsl.exe", shellProgram("wsl:Ubuntu"));
    try testing.expectEqualStrings("pwsh", shellProgram("pwsh"));
}

test "wslInteractiveArgv: the distro's home unless a folder was asked for (T3735)" {
    var arena = testArena();
    defer arena.deinit();
    const alloc = arena.allocator();
    const cases = [_]struct { spec: []const u8, wd: ?[]const u8, expect: []const []const u8 }{
        .{ .spec = "wsl:Ubuntu", .wd = null, .expect = &.{ "wsl.exe", "-d", "Ubuntu", "--cd", "~" } },
        .{ .spec = "wsl.exe", .wd = null, .expect = &.{ "wsl.exe", "--cd", "~" } },
        .{ .spec = "wsl", .wd = "", .expect = &.{ "wsl", "--cd", "~" } },
        .{ .spec = "wsl:Debian", .wd = "/srv/app", .expect = &.{ "wsl.exe", "-d", "Debian", "--cd", "/srv/app" } },
        .{ .spec = "wsl.exe", .wd = "C:\\src", .expect = &.{ "wsl.exe", "--cd", "C:\\src" } },
    };
    for (cases) |case| {
        const argv = try wslInteractiveArgv(alloc, case.spec, case.wd);
        try testing.expectEqual(case.expect.len, argv.len);
        for (case.expect, argv) |want, got| try testing.expectEqualStrings(want, got);
    }
}

test "wrapShellCommandArgv: wsl:<distro> is the wsl row aimed at that distro (T3735)" {
    var arena = testArena();
    defer arena.deinit();
    const argv = try wrapShellCommandArgv(arena.allocator(), "wsl:Ubuntu", "echo hi");
    const want = [_][]const u8{ "wsl.exe", "-d", "Ubuntu", "-e", "/bin/sh", "-lic", "echo hi; exec \"${SHELL:-/bin/sh}\" -li" };
    try testing.expectEqual(want.len, argv.len);
    for (want, argv) |w, g| try testing.expectEqualStrings(w, g);
}

test "localExecArgv: --shell alone opens that shell (T1665)" {
    var arena = testArena();
    defer arena.deinit();
    const alloc = arena.allocator();

    // The defect: a shell with no command used to produce null (default shell).
    const alone = (try localExecArgv(alloc, &.{}, null, "pwsh", "cmd.exe")).?;
    try testing.expectEqual(@as(usize, 1), alone.len);
    try testing.expectEqualStrings("pwsh", alone[0]);

    // Nothing asked for: the config's default command stands.
    try testing.expect((try localExecArgv(alloc, &.{}, null, null, "cmd.exe")) == null);
    // An empty `--shell=` is "not given".
    try testing.expect((try localExecArgv(alloc, &.{}, null, "", "cmd.exe")) == null);

    // --command wraps in --shell, else in the default shell.
    const wrapped = (try localExecArgv(alloc, &.{}, "echo hi", "pwsh", "cmd.exe")).?;
    try testing.expectEqualStrings("pwsh", wrapped[0]);
    try testing.expectEqualStrings("-NoExit", wrapped[1]);
    const dflt = (try localExecArgv(alloc, &.{}, "echo hi", "", "cmd.exe")).?;
    try testing.expectEqualStrings("cmd.exe", dflt[0]);
    try testing.expectEqualStrings("/K", dflt[1]);

    // -e wins over both, verbatim.
    const e: []const [:0]const u8 = &.{ "ping", "-n", "1" };
    const exec = (try localExecArgv(alloc, e, "echo hi", "pwsh", "cmd.exe")).?;
    try testing.expectEqual(e.ptr, exec.ptr);
}

test "cmdShellArgs: a quoted path survives the round trip through CRT quoting" {
    var arena = testArena();
    defer arena.deinit();
    const alloc = arena.allocator();

    const cases = [_]struct {
        in: []const u8,
        expect: []const []const u8,
        why: []const u8,
    }{
        .{
            .in = "claude",
            .expect = &.{"claude"},
            .why = "a bare command is one element",
        },
        .{
            .in = "npm run dev",
            .expect = &.{ "npm", "run", "dev" },
            .why = "unquoted words split on whitespace",
        },
        .{
            // The T1601 case: CRT re-quotes the spaced element, so cmd gets
            // `powershell -File "C:\a b\x.ps1"` with real quotes.
            .in = "powershell -File \"C:\\a b\\x.ps1\"",
            .expect = &.{ "powershell", "-File", "C:\\a b\\x.ps1" },
            .why = "a quoted spaced path becomes one element CRT will re-quote",
        },
        .{
            .in = "for /l %i in (1,1,10) do @echo hi",
            .expect = &.{ "for", "/l", "%i", "in", "(1,1,10)", "do", "@echo", "hi" },
            .why = "unquoted cmd syntax is passed through verbatim",
        },
        .{
            .in = "dir \"C:\\a b\" & echo done",
            .expect = &.{ "dir", "C:\\a b", "&", "echo", "done" },
            .why = "an unquoted operator stays an operator",
        },
        .{
            .in = "echo \"a & b\"",
            .expect = &.{ "echo", "a & b" },
            .why = "a quoted operator with spaces is protected by CRT's quotes",
        },
        .{
            .in = "echo \"a&b\"",
            .expect = &.{ "echo", "a^&b" },
            .why = "a quoted operator CRT would emit bare is caret-escaped",
        },
        .{
            .in = "echo \"a^b\"",
            .expect = &.{ "echo", "a^^b" },
            .why = "cmd's own escape character escapes itself",
        },
        .{
            .in = "echo a&b",
            .expect = &.{ "echo", "a&b" },
            .why = "an unquoted operator is NOT escaped",
        },
        .{
            .in = "-File\"C:\\a b\"",
            .expect = &.{"-FileC:\\a b"},
            .why = "a partially quoted segment is one element, as cmd would read it",
        },
        .{
            .in = "   spaced   out   ",
            .expect = &.{ "spaced", "out" },
            .why = "runs of whitespace collapse",
        },
        .{
            .in = "",
            .expect = &.{},
            .why = "an empty command yields no elements",
        },
    };

    for (cases) |case| {
        const got = try cmdShellArgs(alloc, case.in);
        testing.expectEqual(case.expect.len, got.len) catch |err| {
            std.debug.print("cmdShellArgs('{s}'): {s}\n", .{ case.in, case.why });
            return err;
        };
        for (case.expect, got) |want, have| {
            testing.expectEqualStrings(want, have) catch |err| {
                std.debug.print("cmdShellArgs('{s}'): {s}\n", .{ case.in, case.why });
                return err;
            };
        }
    }
}

test "cmdShellArgs: rendering the elements back reproduces the line cmd needs" {
    // The half the element list cannot show on its own: what
    // `CommandCore.windowsCreateCommandLine` writes for those elements is the
    // command line measured to work against cmd.exe on 2026-09-16 — real
    // quotes around the spaced path, not the `\"` that broke it.
    var arena = testArena();
    defer arena.deinit();
    const alloc = arena.allocator();

    const argv = try wrapShellCommandArgv(
        alloc,
        "cmd.exe",
        "powershell -nop -File \"C:\\a b\\x.ps1\"",
    );
    const line = try renderWindowsCommandLineForTest(alloc, argv);
    try testing.expectEqualStrings(
        "cmd.exe /K powershell -nop -File \"C:\\a b\\x.ps1\"",
        line,
    );
}

/// `CommandCore.windowsCreateCommandLine`, duplicated for the test above so
/// this module keeps compiling in the `none` runtime (CommandCore pulls in the
/// spawn graph). Kept byte-identical to the original on purpose — if the two
/// drift, the assertion above stops describing the line cmd actually receives.
fn renderWindowsCommandLineForTest(
    alloc: Allocator,
    argv: []const [:0]const u8,
) ![]const u8 {
    var buf: std.ArrayList(u8) = .empty;
    for (argv, 0..) |arg, arg_i| {
        if (arg_i != 0) try buf.append(alloc, ' ');
        if (std.mem.indexOfAny(u8, arg, " \t\n\"") == null) {
            try buf.appendSlice(alloc, arg);
            continue;
        }
        try buf.append(alloc, '"');
        var backslashes: usize = 0;
        for (arg) |byte| switch (byte) {
            '\\' => backslashes += 1,
            '"' => {
                try buf.appendNTimes(alloc, '\\', backslashes * 2 + 1);
                try buf.append(alloc, '"');
                backslashes = 0;
            },
            else => {
                try buf.appendNTimes(alloc, '\\', backslashes);
                try buf.append(alloc, byte);
                backslashes = 0;
            },
        };
        try buf.appendNTimes(alloc, '\\', backslashes * 2);
        try buf.append(alloc, '"');
    }
    return buf.items;
}

test "normalizeConptyInput: LF and CRLF become CR, lone CR unchanged" {
    const cases = [_]struct { in: []const u8, out: []const u8 }{
        .{ .in = "echo hi\n", .out = "echo hi\r" },
        .{ .in = "a\r\nb", .out = "a\rb" },
        .{ .in = "a\rb", .out = "a\rb" },
        .{ .in = "a\n\nb", .out = "a\r\rb" },
        .{ .in = "plain", .out = "plain" },
        .{ .in = "", .out = "" },
        .{ .in = "\r\n", .out = "\r" },
    };
    for (cases) |case| {
        const got = try normalizeConptyInput(testing.allocator, case.in);
        defer testing.allocator.free(got);
        try testing.expectEqualStrings(case.out, got);
    }
}

// T661: the marker that turns the rewrite above OFF. Its whole job is to be
// unambiguous on the wire, so the two ways it could go wrong are pinned here.
test "keys_resolved_arg: spelling a server can key off" {
    try testing.expect(std.mem.startsWith(u8, keys_resolved_arg, keys_resolved_prefix));
    try testing.expect(keysResolvedValue(keys_resolved_arg[keys_resolved_prefix.len..]));

    // A server parses `--keys=` in the same loop, so the marker must not be
    // mistaken for a payload — which would send the literal text "resolved=1"
    // to the pane and drop the real keys entirely.
    try testing.expect(!std.mem.startsWith(u8, keys_resolved_arg, "--keys="));
}

test "keysResolvedValue: only an explicit 0 means unresolved" {
    try testing.expect(keysResolvedValue("1"));
    try testing.expect(keysResolvedValue("true"));
    // A value from a newer CLI errs toward verbatim rather than quietly
    // reinstating the newline rewrite this marker exists to prevent.
    try testing.expect(keysResolvedValue("2"));
    try testing.expect(keysResolvedValue(""));
    try testing.expect(!keysResolvedValue("0"));
}

test "validateLayout: valid nested layout collects names in order" {
    var arena = testArena();
    defer arena.deinit();
    const alloc = arena.allocator();
    const layout = try std.json.parseFromSliceLeaky(std.json.Value, alloc,
        \\{"direction":"horizontal","ratio":30,"left":{"pane":"a"},
        \\ "right":{"direction":"VERTICAL","left":{"pane":"b"},"right":{"pane":"c"}}}
    , .{});
    var names: std.ArrayList([]const u8) = .empty;
    try testing.expectEqual(@as(?[]u8, null), try validateLayout(alloc, layout, &names));
    try testing.expectEqual(@as(usize, 3), names.items.len);
    try testing.expectEqualStrings("a", names.items[0]);
    try testing.expectEqualStrings("b", names.items[1]);
    try testing.expectEqualStrings("c", names.items[2]);
}

test "validateLayout: error messages" {
    var arena = testArena();
    defer arena.deinit();
    const alloc = arena.allocator();
    const cases = [_]struct { json: []const u8, msg: []const u8 }{
        .{ .json = "{\"direction\":\"diagonal\",\"left\":{\"pane\":\"a\"},\"right\":{\"pane\":\"b\"}}", .msg = "invalid direction 'diagonal' (expected 'horizontal' or 'vertical')" },
        .{ .json = "{\"direction\":\"horizontal\",\"right\":{\"pane\":\"b\"}}", .msg = "split node must have 'left' child" },
        .{ .json = "{\"direction\":\"horizontal\",\"left\":{\"pane\":\"a\"}}", .msg = "split node must have 'right' child" },
        .{ .json = "{\"ratio\":50}", .msg = "layout node must have either 'pane' or 'direction'" },
        .{ .json = "[1,2]", .msg = "layout node must have either 'pane' or 'direction'" },
    };
    for (cases) |case| {
        const layout = try std.json.parseFromSliceLeaky(std.json.Value, alloc, case.json, .{});
        var names: std.ArrayList([]const u8) = .empty;
        const err = (try validateLayout(alloc, layout, &names)).?;
        try testing.expectEqualStrings(case.msg, err);
    }
}

test "firstDuplicate" {
    try testing.expectEqual(@as(?[]const u8, null), firstDuplicate(&.{ "a", "b", "c" }));
    try testing.expectEqualStrings("b", firstDuplicate(&.{ "a", "b", "c", "b" }).?);
    try testing.expectEqual(@as(?[]const u8, null), firstDuplicate(&.{}));
}

/// What `+split` created, for its reply (T2250).
pub const SplitCreated = struct {
    /// The `--name` it was given, if any.
    name: ?[]const u8 = null,
    pane_id: []const u8,
    window_name: []const u8,
    /// The `--view` it shows, if it is a viewer.
    view: ?[]const u8 = null,
    /// Whether it is on show as laid out; null when the window had not laid
    /// it out.
    on_show: ?bool = null,
    /// `+split --tab` (T4305): the pane is a tab, so the reply calls it one.
    tab: bool = false,
    /// `--tab` without `--focus`: it joined behind the tab on show.
    behind_tab: bool = false,
};

/// The reply to a `+split` that creates a pane: which pane, where, and - when
/// it did not come on show - that it is a strip, or a tab behind the one on
/// show. The Mac's `createdMessage` (main 71da9a680, 1a796976b1), character
/// for character: the reply used to say "created" without naming the pane,
/// so a caller could not tell a pane that opened from one that never did.
pub fn splitCreatedMessage(alloc: Allocator, created: SplitCreated) Allocator.Error![]u8 {
    var out: std.ArrayListUnmanaged(u8) = .empty;
    errdefer out.deinit(alloc);
    const w = out.writer(alloc);
    const noun: []const u8 = if (created.tab) "tab" else "pane";
    if (created.name) |n|
        try w.print("created {s} '{s}' ({s})", .{ noun, n, created.pane_id })
    else
        try w.print("created {s} {s}", .{ noun, created.pane_id });
    try w.print(" in window '{s}'", .{created.window_name});
    if (created.view) |v| try w.print(", showing {s}", .{v});
    if (created.behind_tab)
        try w.writeAll("; it is a tab behind the one on show (pass --focus to show it)")
    else if (created.on_show == false)
        try w.writeAll("; it is minimized to a strip, since its row has no room for it on show");
    return out.toOwnedSlice(alloc);
}

test "splitCreatedMessage calls a --tab pane a tab and says when it is behind the one on show (T4305)" {
    const id = "11111111-2222-3333-4444-555555555555";
    const behind = try splitCreatedMessage(testing.allocator, .{
        .name = "logs",
        .pane_id = id,
        .window_name = "dev",
        .on_show = false,
        .tab = true,
        .behind_tab = true,
    });
    defer testing.allocator.free(behind);
    try testing.expectEqualStrings("created tab 'logs' (" ++ id ++ ") in window 'dev'; it is a tab behind the one on show (pass --focus to show it)", behind);

    const shown = try splitCreatedMessage(testing.allocator, .{ .pane_id = id, .window_name = "dev", .on_show = true, .tab = true });
    defer testing.allocator.free(shown);
    try testing.expectEqualStrings("created tab " ++ id ++ " in window 'dev'", shown);
}

test "parseVerbArgs: --tab is a switch (T4305)" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const on = try parseVerbArgs(arena.allocator(), &.{ "--tab", "--focus" });
    try testing.expect(on.tab and on.focus);
    const off = try parseVerbArgs(arena.allocator(), &.{"--focus"});
    try testing.expect(!off.tab);
}

test "splitCreatedMessage names the pane, its window, its view and whether it is on show" {
    const id = "11111111-2222-3333-4444-555555555555";
    const named = try splitCreatedMessage(testing.allocator, .{
        .name = "doc",
        .pane_id = id,
        .window_name = "dev",
        .view = "D:/a.md",
        .on_show = true,
    });
    defer testing.allocator.free(named);
    try testing.expectEqualStrings("created pane 'doc' (" ++ id ++ ") in window 'dev', showing D:/a.md", named);

    const unnamed = try splitCreatedMessage(testing.allocator, .{ .pane_id = id, .window_name = "dev" });
    defer testing.allocator.free(unnamed);
    try testing.expectEqualStrings("created pane " ++ id ++ " in window 'dev'", unnamed);

    const strip = try splitCreatedMessage(testing.allocator, .{ .pane_id = id, .window_name = "dev", .on_show = false });
    defer testing.allocator.free(strip);
    try testing.expect(std.mem.endsWith(u8, strip, "; it is minimized to a strip, since its row has no room for it on show"));
}
