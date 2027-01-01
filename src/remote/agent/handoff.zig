//! **Non-destructive agent handoff** (T907, increment 4 of the T705 split —
//! design: `docs/design/agent-nondestructive-handoff.md`).
//!
//! The `ghoztty-agent` outlives the app on purpose, so a delivery swaps
//! `ghoztty-agent.exe` on disk and leaves the RUNNING agent alone. Until now the
//! only two ways to adopt that newer build were both lossy (T662): a silent
//! restart, allowed only at zero live sessions — a box with one always-open pane
//! never reaches it — or a mandatory dialog that closes every session. On a
//! long-lived box the agent simply stayed old.
//!
//! With per-session holders (T904–T906) the shell, its ConPTY and its
//! kill-on-close job live OUTSIDE the agent, so replacing the agent costs
//! nothing. This module is the replacement act:
//!
//! ```
//!   old agent ──spawn(newer exe, --handoff-successor=<private pipe>)──► successor
//!             ◄─────────────── READY <pid> <stamp> ────────────────────
//!             ───── snapshot rings + persist, then GO ────────────────►
//!             ──── exit(0): every holder is released, nothing killed
//!                                                       successor takes the
//!                                                       guard + public pipe and
//!                                                       re-adopts the holders
//! ```
//!
//! ## "Never neither"
//!
//! The old agent gives up NOTHING until the successor has proven it started: it
//! keeps its listener, its guard and its holder connections right up to the GO.
//! Every failure before that point — the exe would not spawn, the successor died
//! on startup, it never answered, it answered with the wrong build — ends with
//! the successor terminated and the old agent still serving, exactly as it was.
//! The successor, for its part, binds nothing public and takes no guard until it
//! has been told GO, so the two can never both be listening either.
//!
//! The one window that exists by construction is between GO and the successor's
//! bind: for a few milliseconds no agent owns the public pipe. That is the same
//! link drop the app's in-place recovery already handles (T145/T723), and the
//! sessions are in holders throughout, so it costs a reconnect and nothing else.
//!
//! ## Who decides
//!
//! The agent does, on its own supervisor thread. A negotiated local HANDOFF
//! request only wakes the same check that runs without an app (T4646). The
//! agent chooses the binary from its own install and checks its live holders;
//! the caller supplies neither a path nor permission to bypass the drain.
//!
//! ## Mixed generations drain lazily
//!
//! A legacy session — one whose ConPTY the agent itself owns, because it predates
//! holders or was opened with the holder path off — cannot be carried across a
//! process boundary at all (the HPCON wall, see the design doc). So the handoff
//! WAITS: while any live session is legacy the supervisor does nothing but say
//! so, and the count is reported through `+sessions --agent`. Every such session
//! that closes brings the box one step closer; the forced path remains the
//! existing explicit confirmation the app offers.

const std = @import("std");
const thread_stack = @import("../../os/thread_stack.zig");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;

const agent_build = @import("../agent_build.zig");
const agent_lineage = @import("../agent_lineage.zig");
const pipe_stream = @import("../pipe_stream.zig");
const internal_os = @import("../../os/main.zig");
const session = @import("session.zig");
const update_sbs = @import("../../apprt/win32/update_sbs.zig");
const layout = @import("../../apprt/win32/sbs_layout.zig");

const is_windows = builtin.os.tag == .windows;
const log = std.log.scoped(.agent_handoff);

// =============================================================================
// Environment knobs
// =============================================================================

/// Kill switch. Any non-empty value but "0" disables the supervisor entirely
/// AND withdraws `agent_handoff` from the HELLO (T1038), so a box that hits
/// trouble is put back on the pre-T907 behavior — the app restarts a stale
/// agent again — without a downgrade.
pub const env_disable = "GHOZTTY_AGENT_NO_HANDOFF";

/// How often the supervisor looks at the binary on disk, in milliseconds.
/// Lowered by acceptance scripts; the default is deliberately unhurried — the
/// check is a `stat`, and only a CHANGED file costs a `--version` spawn.
pub const env_interval = "GHOZTTY_AGENT_HANDOFF_INTERVAL_MS";

/// **Debug builds only.** Hand off to the on-disk binary at the next check
/// without requiring it to be a newer build.
///
/// Every stamp in one tree comes from one binary, so without this an acceptance
/// script could never reach the handoff arm at all: there is no way to make a
/// second, NEWER agent out of the tree under test. It is read once and then
/// **removed from this process's environment block**, so no descendant inherits
/// it — a successor that did would hand off again immediately, forever.
///
/// Never honored in a release build, where a stray environment variable must not
/// be able to restart a user's agent.
pub const env_force = "GHOZTTY_AGENT_HANDOFF_FORCE";

/// True iff the kill switch (`env_disable`) is set in this process's
/// environment. Public because the switch has TWO halves (T1038): the
/// supervisor must not start, and the HELLO must stop advertising
/// `agent_handoff` — a peer that believes the promise stands down and never
/// restarts us, so advertising it with the supervisor off leaves an agent
/// nothing ever upgrades. `main.zig` asks this once at startup for the second.
pub fn disabled(alloc: Allocator) bool {
    const v = std.process.getEnvVarOwned(alloc, env_disable) catch return false;
    defer alloc.free(v);
    return disabledValue(v);
}

/// The kill switch's reading of a value: any non-empty value but "0" disables.
pub fn disabledValue(v: []const u8) bool {
    return v.len > 0 and !std.mem.eql(u8, v, "0");
}

pub const default_interval_ms: u64 = 30 * std.time.ms_per_s;

// One supervisor per process. Requests before startup or during a check
// coalesce into one wake; only the supervisor ever runs a check.
var wake: std.Thread.ResetEvent = .{};

pub fn request() void {
    if (is_windows) wake.set();
}

/// How long the old agent waits for the successor to answer at all. Generous:
/// a cold-started exe on a loaded box, reading `sessions.json` on the way.
pub const dial_timeout_ms: u64 = 20 * std.time.ms_per_s;

/// How long the old agent waits for the READY line once connected.
pub const ready_timeout_ms: u64 = 10 * std.time.ms_per_s;

/// The successor's own deadline: if it has not been told GO within this, it
/// exits rather than lingering as a process that binds nothing and does nothing.
/// Comfortably longer than the two above, so the OLD agent's timeout is always
/// the one that fires first and the rollback is always the deliberate one.
pub const successor_deadline_ms: u64 = 60 * std.time.ms_per_s;

// =============================================================================
// The wire between the two agents (pure)
// =============================================================================
//
// Two newline-terminated ASCII lines over a private, owner-only-DACL named pipe.
// Deliberately not the JSON frame protocol the app speaks: this conversation has
// exactly two messages, it happens between two builds of the SAME program, and
// the whole value of the handoff is that it cannot half-work — a parser with
// more than one shape to get wrong is the wrong tool.

/// What the successor says when it is up and waiting for permission.
pub const Ready = struct {
    pid: u32,
    /// The successor's baked build stamp. It must equal the stamp the old agent
    /// read out of the binary it spawned: a mismatch means the process about to
    /// inherit every session is not the one that was probed, which is not a fact
    /// to discover after exiting.
    stamp: []const u8,
};

/// `READY <pid> <stamp>\n` into `buf`.
pub fn formatReady(buf: []u8, pid: u32, stamp: []const u8) ![]const u8 {
    return std.fmt.bufPrint(buf, "READY {d} {s}\n", .{ pid, stamp });
}

/// Parse one READY line (with or without its newline). Null for anything that is
/// not exactly the expected shape — an unparseable greeting is a failed handoff,
/// never a hopeful guess, because the next thing the old agent would do on a
/// "yes" is exit.
pub fn parseReady(raw: []const u8) ?Ready {
    const line = std.mem.trim(u8, raw, " \t\r\n");
    var it = std.mem.tokenizeAny(u8, line, " \t");
    const verb = it.next() orelse return null;
    if (!std.mem.eql(u8, verb, "READY")) return null;
    const pid_tok = it.next() orelse return null;
    const stamp = it.next() orelse return null;
    if (it.next() != null) return null;
    if (stamp.len == 0) return null;
    const pid = std.fmt.parseInt(u32, pid_tok, 10) catch return null;
    return .{ .pid = pid, .stamp = stamp };
}

/// The old agent's permission to take over.
pub const go_line = "GO\n";

/// Is `raw` the GO line? Anything else — including a truncated read or a closed
/// pipe — is not, and the successor exits rather than binding on a maybe.
pub fn isGo(raw: []const u8) bool {
    return std.mem.eql(u8, std.mem.trim(u8, raw, " \t\r\n"), "GO");
}

// =============================================================================
// Which binary would we hand off TO (pure)
// =============================================================================

/// `--force-replace` must never cross the Debug/release boundary. Read
/// the family, not the mode name: ReleaseSafe also uses debug endpoints.
fn matchesEndpoints(output: []const u8, is_debug: bool) bool {
    var lines = std.mem.tokenizeAny(u8, output, "\r\n");
    if (!std.mem.eql(u8, lines.next() orelse return false, "ghoztty-agent")) return false;
    var found = false;
    while (lines.next()) |line| {
        const prefix = "  - endpoints     : ";
        if (!std.mem.startsWith(u8, line, prefix)) continue;
        if (found or !std.mem.eql(u8, line[prefix.len..], if (is_debug) "debug" else "release")) return false;
        found = true;
    }
    return found;
}

/// Unlike a launcher starting cold, a running agent must never guess a
/// version by enumerating siblings: a complete folder may not be activated
/// yet, or may have been rolled back. Compare versions as well as stamps
/// because the latter do not order two builds from the same day.
fn activatedPath(alloc: Allocator, buf: []u8, running: update_sbs.RunningFrom, bytes: []const u8) ?[]const u8 {
    const version = layout.parseCurrent(alloc, bytes) orelse return null;
    defer alloc.free(version);
    if (layout.order(layout.parseVersion(version).?, layout.parseVersion(running.version).?) != .gt) return null;
    return update_sbs.payloadImagePath(buf, running.root, version, "ghoztty-agent.exe") catch null;
}

fn activeSibling(alloc: Allocator, buf: []u8, running: update_sbs.RunningFrom) ?[]const u8 {
    var dir = std.fs.cwd().openDir(running.root, .{}) catch return null;
    defer dir.close();
    const bytes = dir.readFileAlloc(alloc, layout.current_file, layout.max_current_bytes) catch return null;
    defer alloc.free(bytes);
    return activatedPath(alloc, buf, running, bytes);
}

/// The one answer to "which binary would we hand off to?", asked at every
/// check and AGAIN just before GO, so a conversion or an update that was taken
/// back in between is never followed.
///
/// `exe` is the path we were launched from, `current_leaf` the name our image
/// carries now (see `candidateFor`). The result is in `buf`.
fn resolveCandidate(alloc: Allocator, buf: []u8, exe: []const u8, current_leaf: ?[]const u8) ?[]const u8 {
    if (update_sbs.runningFrom(exe)) |running| return activeSibling(alloc, buf, running);

    const replaced = candidateFor(exe, current_leaf, fileExists) orelse return null;
    const root = std.fs.path.dirnameWindows(replaced) orelse return null;
    return convertedPayload(alloc, buf, root) catch |err| switch (err) {
        // Still a flat install: the file at our old name IS the new build -
        // unless only the MSI conversion makes our kind of name, in which case
        // whatever is there is not a build to run.
        error.NotConverted => {
            if (isMsiAside(current_leaf orelse leafName(exe))) return null;
            return std.fmt.bufPrint(buf, "{s}", .{replaced}) catch null;
        },
        error.NotReady => null,
    };
}

/// The activated agent of a flat root that became side-by-side under us
/// (T4666). Both converters (`msi_migrate.zig`, `portable_migrate.zig`) move
/// our image aside and put the stable LAUNCHER at its name, so the file there
/// must never be the successor: it would wait on the real agent for that
/// agent's whole life, and a rollback would end the launcher and not the agent.
///
/// `NotReady` until the conversion can no longer be taken back: every root
/// image is placed and the MSI half has dropped its pending marker. Unlike the
/// launcher, which must start something, an unreadable `current.json` is an
/// answer of "not now" here, never a guess.
fn convertedPayload(alloc: Allocator, buf: []u8, root: []const u8) error{ NotConverted, NotReady }![]const u8 {
    var dir = std.fs.cwd().openDir(root, .{}) catch return error.NotReady;
    defer dir.close();
    const bytes = dir.readFileAlloc(alloc, layout.current_file, layout.max_current_bytes) catch |err| switch (err) {
        error.FileNotFound => return error.NotConverted,
        else => return error.NotReady,
    };
    defer alloc.free(bytes);
    const version = layout.parseCurrent(alloc, bytes) orelse return error.NotReady;
    defer alloc.free(version);

    for (update_sbs.root_images) |img| dir.access(img.root_name, .{}) catch return error.NotReady;
    if (dir.access(layout.msi_pending_file, .{})) |_| {
        return error.NotReady;
    } else |err| if (err != error.FileNotFound) return error.NotReady;

    const path = update_sbs.payloadImagePath(buf, root, version, "ghoztty-agent.exe") catch return error.NotReady;
    return if (fileExists(path)) path else error.NotReady;
}

fn fileExists(path: []const u8) bool {
    std.fs.cwd().access(path, .{}) catch return false;
    return true;
}

/// `path` without a trailing `<marker><digits>`, or null when it has none.
fn stripDigitSuffix(path: []const u8, marker: []const u8) ?[]const u8 {
    const head = std.mem.trimRight(u8, path, "0123456789");
    if (head.len == path.len or head.len <= marker.len) return null;
    if (!std.ascii.endsWithIgnoreCase(head, marker)) return null;
    return head[0 .. head.len - marker.len];
}

fn isMsiAside(leaf: []const u8) bool {
    return stripDigitSuffix(leaf, layout.msi_aside_marker) != null;
}

/// Strip the backup suffix a flat install's delivery leaves on the RUNNING agent's image.
///
/// A running exe cannot be deleted or overwritten on Windows, so
/// `upgrade-ghoztty-windows.ps1` renames it out of the way
/// (`ghoztty-agent.exe` → `ghoztty-agent.exe.bak`, or `.bak-20260803-090358`)
/// and copies the new build into the ORIGINAL path. From inside the running
/// process, therefore, "the newer build on disk" is our own image path with that
/// suffix removed — the same reasoning `agent_upgrade.imageIsAgent` matches on
/// from the app side, and the reason it matches on a prefix rather than a name.
///
/// Returns the input unchanged when it carries no such suffix, which is the
/// steady state (a freshly installed agent has never been renamed).
pub fn stripBackupSuffix(path: []const u8) []const u8 {
    // The in-app updater's shape (T3251): `update_apply.sidelineName` renames
    // the running agent to `ghoztty-agent.exe.old-<unix stamp>` so msiexec can
    // write the new build at the canonical path. This is how EVERY release box
    // takes an update, and before T3251 it was not recognised at all, so a
    // handoff-capable agent never once replaced itself after an in-app update.
    //
    // The portable conversion leaves the same shape and the MSI conversion its
    // own (T4666); there the file now at the old name is the launcher, which is
    // `resolveCandidate`'s to know.
    for ([_][]const u8{ ".old-", layout.msi_aside_marker }) |marker| {
        if (stripDigitSuffix(path, marker)) |original| return original;
    }

    const marker = ".bak";
    // Find the LAST `.bak` that starts a suffix of the form `.bak` or `.bak-…`,
    // so `.exe.bak-2026…` and `.exe.bak` both resolve to `.exe`.
    var i = path.len;
    while (i > marker.len) {
        i -= 1;
        if (path[i] != '.') continue;
        if (i + marker.len > path.len) continue;
        if (!std.ascii.eqlIgnoreCase(path[i .. i + marker.len], marker)) continue;
        const rest = path[i + marker.len ..];
        if (rest.len == 0 or rest[0] == '-') return path[0..i];
    }
    return path;
}

/// The last path component of `path` (either separator).
fn leafName(path: []const u8) []const u8 {
    const at = std.mem.lastIndexOfAny(u8, path, "\\/") orelse return path;
    return path[at + 1 ..];
}

/// The handoff candidate when our image may have been renamed WHILE RUNNING
/// (T3251).
///
/// `launch_path` is the path the process was started from — what
/// `std.fs.selfExePath` returns on Windows, because it reads the PEB's
/// `ImagePathName`, which a rename never updates. `current_leaf` is the file
/// name the running image carries NOW (from the mapped section, which does
/// follow a rename), or null when it could not be read.
///
/// Before T3251 the supervisor looked only at `launch_path`, so it could see a
/// rename only for an agent that had been LAUNCHED from a backup name — which is
/// exactly what the acceptance scripts did, and what no real delivery does. A
/// real delivery renames the running `ghoztty-agent.exe` aside and writes the
/// new build in its place; seen through the PEB, nothing had happened.
///
/// Renames are always within the install directory (both the updater and the
/// upgrade script rename in place, so a rename is atomic and cannot fail for
/// space), so only the LEAF of the current name matters and the device-form
/// path never has to be translated back into a drive letter.
pub fn candidateFor(
    launch_path: []const u8,
    current_leaf: ?[]const u8,
    exists: *const fn ([]const u8) bool,
) ?[]const u8 {
    if (current_leaf) |cur| {
        const launch_leaf = leafName(launch_path);
        if (cur.len > 0 and
            !std.ascii.eqlIgnoreCase(cur, launch_leaf) and
            std.ascii.eqlIgnoreCase(stripBackupSuffix(cur), launch_leaf))
        {
            // We were renamed aside from the very name we were launched under,
            // so whatever sits at that name now is a different file.
            if (!exists(launch_path)) return null;
            return launch_path;
        }
    }
    // Launched from a backup name (the pre-T3251 test shape), or not renamed.
    return candidatePath(launch_path, exists);
}

/// The path of the binary a handoff would run, or null when there is none to
/// consider (our image is not a backup, so nothing newer has been laid down
/// beside it under the canonical name).
///
/// `exists` answers "is there a file here?" and is injected so the rule is
/// testable without a filesystem.
pub fn candidatePath(self_exe: []const u8, exists: *const fn ([]const u8) bool) ?[]const u8 {
    const canonical = stripBackupSuffix(self_exe);
    if (canonical.len == self_exe.len) return null;
    if (!exists(canonical)) return null;
    return canonical;
}

// =============================================================================
// The decision (pure)
// =============================================================================

/// What the supervisor should do about the binary it just looked at.
pub const Verdict = enum {
    /// Nothing to adopt: no candidate on disk, it is not newer, or we could not
    /// read its stamp. Rule 1 of the upgrade policy — never act on a guess.
    none,
    /// A newer build IS there, but live sessions still own their ConPTY inside
    /// this process and cannot be carried across. Wait for them to close.
    wait_drain,
    /// Stale, and every live session is holder-backed. Hand off.
    handoff,
};

/// The whole policy in one pure function.
///
/// `on_disk == null` means we could not read the candidate's stamp (no file, or
/// `--version` failed), which is `.none` for the same reason the app's policy
/// treats an unreadable bundled binary that way: an unknown is not evidence.
///
/// `force` is the debug-only test seam (`env_force`) and skips ONLY the
/// staleness comparison. It deliberately does NOT skip the drain gate: a test
/// that could lose a session would be testing something we do not ship.
///
/// It is safe for `force` to skip the comparison entirely — including the "is
/// this the same build?" half — because `candidatePath` has already refused the
/// only dangerous case structurally: a candidate that resolves back to the
/// RUNNING image is not a candidate at all. What is left is a different file,
/// which under `force` is exactly what a test wants and in production is
/// unreachable (the flag is release-gated off).
pub fn decide(
    self_stamp: []const u8,
    on_disk: ?[]const u8,
    mix: session.SessionTable.LiveMix,
    force: bool,
) Verdict {
    const candidate = on_disk orelse return .none;
    if (candidate.len == 0) return .none;
    if (!force and !agent_build.isStale(self_stamp, candidate)) return .none;
    return if (mix.handoffSafe()) .handoff else .wait_drain;
}

// =============================================================================
// Reporting (pure)
// =============================================================================

/// One clause for the log line / `+sessions --agent`, naming what is holding a
/// handoff back. Written into `buf`.
pub fn formatDrain(buf: []u8, legacy: usize) ![]const u8 {
    return std.fmt.bufPrint(
        buf,
        "{d} session{s} still owned by this agent must close first",
        .{ legacy, if (legacy == 1) "" else "s" },
    );
}

// =============================================================================
// The private pipe name
// =============================================================================

/// `\\.\pipe\ghoztty-agent-handoff[-debug]-<user>-<nonce>` — one name per
/// attempt, so a retried handoff never meets the previous attempt's pipe.
///
/// Build-mode segmented and lineage-suffixed for the same reason every other
/// endpoint here is (T350): a debug agent under test must not be able to talk to
/// the release agent the user is sitting in front of.
pub fn pipeName(alloc: Allocator, is_debug: bool, nonce: u64) ![]u8 {
    var user_buf: [256]u8 = undefined;
    const user = userName(&user_buf) orelse "user";
    var sfx_buf: [agent_lineage.max_len]u8 = undefined;
    const suffix = agent_lineage.fromEnv(&sfx_buf) orelse "";
    return std.fmt.allocPrint(
        alloc,
        "\\\\.\\pipe\\ghoztty-agent-handoff{s}{s}{s}-{s}-{x:0>16}",
        .{
            if (is_debug) "-debug" else "",
            if (suffix.len > 0) "-" else "",
            suffix,
            user,
            nonce,
        },
    );
}

fn userName(buf: []u8) ?[]const u8 {
    const v = std.process.getEnvVarOwned(std.heap.page_allocator, "USERNAME") catch return null;
    defer std.heap.page_allocator.free(v);
    if (v.len == 0 or v.len > buf.len) return null;
    // Pipe names are a flat namespace: keep it to characters that cannot be
    // mistaken for a separator.
    for (v, 0..) |c, i| buf[i] = if (std.ascii.isAlphanumeric(c) or c == '-' or c == '_') c else '_';
    return buf[0..v.len];
}

// =============================================================================
// Mechanism (Windows)
// =============================================================================

pub const Supervisor = if (is_windows) win.SupervisorImpl else stub.SupervisorImpl;

/// The successor's half: bind the private pipe named on our command line, report
/// READY, and block until the predecessor says GO. Returns an error on anything
/// else, and the caller must then exit WITHOUT binding anything public.
pub const awaitGo = if (is_windows) win.awaitGoImpl else stub.awaitGoImpl;

const stub = struct {
    const SupervisorImpl = struct {
        pub fn start(_: Allocator, _: *session.SessionStore, _: []const u8) void {}
    };
    fn awaitGoImpl(_: Allocator, _: []const u8) !void {
        return error.Unsupported;
    }
};

const win = struct {
    const windows = std.os.windows;
    const job_spawn = @import("../../apprt/win32/job_spawn.zig");

    extern "kernel32" fn SetEnvironmentVariableW(
        lpName: [*:0]const u16,
        lpValue: ?[*:0]const u16,
    ) callconv(.winapi) windows.BOOL;

    extern "kernel32" fn PeekNamedPipe(
        hNamedPipe: windows.HANDLE,
        lpBuffer: ?*anyopaque,
        nBufferSize: windows.DWORD,
        lpBytesRead: ?*windows.DWORD,
        lpTotalBytesAvail: ?*windows.DWORD,
        lpBytesLeftThisMessage: ?*windows.DWORD,
    ) callconv(.winapi) windows.BOOL;

    extern "kernel32" fn GetModuleHandleW(lpModuleName: ?[*:0]const u16) callconv(.winapi) ?windows.HMODULE;

    extern "kernel32" fn K32GetMappedFileNameW(
        hProcess: windows.HANDLE,
        lpv: ?*anyopaque,
        lpFilename: [*]u16,
        nSize: windows.DWORD,
    ) callconv(.winapi) windows.DWORD;

    /// The file name our running image carries NOW, as UTF-8 in `buf` (T3251).
    ///
    /// Asked of the mapped image section rather than the PEB: the section's
    /// file object follows a rename, the PEB's `ImagePathName` is frozen at
    /// launch. The answer is NT device form (`\Device\HarddiskVolume3\...`), and
    /// only the leaf is returned because only the leaf is needed (see
    /// `candidateFor`). Null on any failure, which `candidateFor` reads as "not
    /// renamed" — the pre-T3251 behavior, never a guess.
    fn currentImageLeaf(buf: []u8) ?[]const u8 {
        const base = GetModuleHandleW(null) orelse return null;
        var wbuf: [1024]u16 = undefined;
        const n = K32GetMappedFileNameW(windows.GetCurrentProcess(), @ptrCast(base), &wbuf, wbuf.len);
        if (n == 0 or n >= wbuf.len) return null;
        const wide = wbuf[0..n];
        const at = std.mem.lastIndexOfScalar(u16, wide, '\\');
        const leaf_w = if (at) |i| wide[i + 1 ..] else wide;
        const len = std.unicode.utf16LeToUtf8(buf, leaf_w) catch return null;
        return buf[0..len];
    }

    fn takeForceFlag(alloc: Allocator) bool {
        if (!@import("agent_build_options").is_debug) return false;
        const v = std.process.getEnvVarOwned(alloc, env_force) catch return false;
        defer alloc.free(v);
        const on = v.len > 0 and !std.mem.eql(u8, v, "0");
        // Remove it from OUR environment block whether or not it was on, so a
        // successor can never inherit it and hand off again in a loop. A child
        // spawned with no explicit environment inherits the block as it stands
        // NOW, so clearing it here is enough — there is no per-spawn filtering
        // to remember at each call site.
        _ = SetEnvironmentVariableW(std.unicode.utf8ToUtf16LeStringLiteral(env_force), null);
        return on;
    }

    /// The background thread that watches the binary beside us.
    const SupervisorImpl = struct {
        alloc: Allocator,
        store: *session.SessionStore,
        self_stamp: []const u8,
        interval_ms: u64,
        force: bool,
        /// Different version folders can have identical size and mtime.
        probed: ?Probed = null,

        const Probed = struct {
            path: []u8,
            size: u64,
            mtime: i128,
            stamp: []u8,
            /// Handoffs attempted against THIS exact file that rolled back.
            failures: usize = 0,
        };

        /// How many times a given on-disk binary is tried before the supervisor
        /// stops reaching for it.
        ///
        /// A rollback is safe — the old agent keeps serving — but it is not free:
        /// it spawns a process every interval, forever, against a build that has
        /// already proven it will not come up. The count resets when the file
        /// changes, which is the only event that makes the next attempt different
        /// from the last one. Same shape, and the same reasoning, as the app's
        /// `max_agent_upgrade_attempts`.
        const max_attempts_per_build: usize = 3;

        /// Start watching. Best-effort: a supervisor that cannot start leaves the
        /// agent exactly as it was before T907, which is a working agent.
        pub fn start(alloc: Allocator, store: *session.SessionStore, self_stamp: []const u8) void {
            if (disabled(alloc)) {
                log.debug("handoff supervisor disabled by {s}", .{env_disable});
                return;
            }
            const force = takeForceFlag(alloc);
            const self = alloc.create(SupervisorImpl) catch return;
            self.* = .{
                .alloc = alloc,
                .store = store,
                .self_stamp = self_stamp,
                .interval_ms = intervalMs(alloc),
                .force = force,
            };
            const t = std.Thread.spawn(thread_stack.config, run, .{self}) catch {
                alloc.destroy(self);
                return;
            };
            t.detach();
        }

        fn run(self: *SupervisorImpl) void {
            while (true) {
                wake.timedWait(self.interval_ms *| std.time.ns_per_ms) catch {};
                wake.reset();
                self.tick();
            }
        }

        fn liveMix(self: *SupervisorImpl) session.SessionTable.LiveMix {
            self.store.mutex.lock();
            defer self.store.mutex.unlock();
            return self.store.table.liveMix();
        }

        fn tick(self: *SupervisorImpl) void {
            const exe = internal_os.self_exe.productExePathAlloc(self.alloc) catch return;
            defer self.alloc.free(exe);
            var buf_path: [std.fs.max_path_bytes]u8 = undefined;
            const candidate = candidateNow(self.alloc, &buf_path, exe) orelse return;

            const stamp = self.candidateStamp(candidate) orelse return;

            const mix = self.liveMix();

            switch (decide(self.self_stamp, stamp, mix, self.force)) {
                .none => return,
                .wait_drain => {
                    var buf: [128]u8 = undefined;
                    const why = formatDrain(&buf, mix.legacy) catch return;
                    log.info(
                        "a newer agent ({s}) is on disk but the handoff is waiting: {s}",
                        .{ stamp, why },
                    );
                },
                .handoff => {
                    if (self.probed) |p| if (p.failures >= max_attempts_per_build) {
                        log.debug(
                            "not retrying the handoff to {s}: {d} attempt(s) already rolled back",
                            .{ stamp, p.failures },
                        );
                        return;
                    };
                    if (self.perform(exe, candidate, stamp) == .deferred) return;
                    if (self.probed) |*p| {
                        p.failures += 1;
                        if (p.failures >= max_attempts_per_build) log.warn(
                            "handoff to {s} rolled back {d} times; not trying again until that binary changes",
                            .{ stamp, p.failures },
                        );
                    }
                },
            }
        }

        fn candidateNow(alloc: Allocator, buf: []u8, exe: []const u8) ?[]const u8 {
            var leaf_buf: [1024]u8 = undefined;
            return resolveCandidate(alloc, buf, exe, currentImageLeaf(&leaf_buf));
        }

        /// Cache successful probes only. A sharing violation during an update
        /// may clear without changing any of the file's metadata.
        fn candidateStamp(self: *SupervisorImpl, path: []const u8) ?[]const u8 {
            const st = std.fs.cwd().statFile(path) catch return null;
            if (self.probed) |p| {
                if (p.size == st.size and p.mtime == st.mtime and std.mem.eql(u8, p.path, path)) return p.stamp;
                self.alloc.free(p.path);
                self.alloc.free(p.stamp);
                self.probed = null;
            }

            const result = std.process.Child.run(.{
                .allocator = self.alloc,
                .argv = &.{ path, "--version" },
                .max_output_bytes = 4096,
            }) catch return null;
            defer self.alloc.free(result.stdout);
            defer self.alloc.free(result.stderr);

            const parsed = agent_build.parseVersionOutput(result.stdout) orelse return null;
            const owned = self.alloc.dupe(u8, parsed) catch return null;
            const key = self.alloc.dupe(u8, path) catch {
                self.alloc.free(owned);
                return null;
            };
            self.probed = .{ .path = key, .size = st.size, .mtime = st.mtime, .stamp = owned };
            return owned;
        }

        /// Success exits the process. A change in eligibility is not evidence
        /// against the successor and must not consume its retry budget.
        fn perform(
            self: *SupervisorImpl,
            exe: []const u8,
            candidate: []const u8,
            stamp: []const u8,
        ) enum { failed, deferred } {
            var arena_state = std.heap.ArenaAllocator.init(self.alloc);
            defer arena_state.deinit();
            const arena = arena_state.allocator();

            // Pin the image across the family check and spawn: even a flat
            // install must not swap the checked file out from under us. This
            // gate also applies to Debug's forced same-stamp test path.
            const path_w = windows.sliceToPrefixedFileW(null, candidate) catch return .deferred;
            const image = windows.OpenFile(path_w.span(), .{
                .access_mask = windows.SYNCHRONIZE | windows.GENERIC_READ,
                .share_access = windows.FILE_SHARE_READ,
                .creation = windows.FILE_OPEN,
            }) catch return .deferred;
            defer windows.CloseHandle(image);
            const mode = std.process.Child.run(.{
                .allocator = arena,
                .argv = &.{ candidate, "--build-mode" },
                .max_output_bytes = 4096,
            }) catch return .deferred;
            if (mode.term != .Exited or mode.term.Exited != 0 or !matchesEndpoints(mode.stdout, is_debug_build)) {
                log.warn("handoff refused: successor endpoint family unknown or different", .{});
                return .failed;
            }

            var nonce: u64 = 0;
            std.crypto.random.bytes(std.mem.asBytes(&nonce));
            const pipe = pipeName(arena, is_debug_build, nonce) catch return .failed;

            const cmd = buildCommandLine(arena, candidate, pipe) catch |err| {
                log.warn("handoff: could not build the successor command line: {}", .{err});
                return .failed;
            };
            const cmd_w = std.unicode.utf8ToUtf16LeAllocZ(arena, cmd) catch return .failed;

            log.info("handoff: starting successor ({s} -> {s})", .{ self.self_stamp, stamp });

            // Out of our job, for the same reason a holder is: the successor must
            // outlive us, and a job teardown that kills us would kill it too.
            const spawned = job_spawn.spawnEscapingJob(
                arena,
                cmd_w,
                job_spawn.DETACHED_PROCESS | job_spawn.CREATE_NO_WINDOW,
                "agent handoff",
            ) catch |err| {
                log.warn("handoff aborted: could not spawn the successor: {}", .{err});
                return .failed;
            };
            windows.CloseHandle(spawned.pi.hThread);
            var keep_successor = false;
            defer if (!keep_successor) {
                _ = windows.kernel32.TerminateProcess(spawned.pi.hProcess, 1);
                windows.CloseHandle(spawned.pi.hProcess);
            };

            const handle = dialSuccessor(arena, pipe, spawned.pi.hProcess) catch |err| {
                log.warn("handoff aborted: the successor never answered ({}); this agent keeps serving", .{err});
                return .failed;
            };
            var stream = pipe_stream.PipeStream.init(handle);
            const io = stream.serverStream();
            defer io.close();

            var line_buf: [512]u8 = undefined;
            const line = readLine(handle, io, &line_buf, ready_timeout_ms) catch |err| {
                log.warn("handoff aborted: no READY from the successor ({}); this agent keeps serving", .{err});
                return .failed;
            };
            const ready = parseReady(line) orelse {
                log.warn("handoff aborted: the successor greeted with something else; this agent keeps serving", .{});
                return .failed;
            };
            // The process that answered must be the BINARY WE SPAWNED. The pipe
            // carries an owner-only DACL and a per-attempt nonce, so this is not
            // the first line of defence — but a mismatch means the thing about to
            // inherit every session is not the thing we probed, and that is not a
            // fact to discover after exiting.
            if (!std.mem.eql(u8, ready.stamp, stamp)) {
                log.warn(
                    "handoff aborted: the successor reports build {s}, but the binary we spawned reports {s}; this agent keeps serving",
                    .{ ready.stamp, stamp },
                );
                return .failed;
            }

            // We kept serving while the successor started. A new shell may
            // have fallen back to a directly owned ConPTY in that time.
            if (!self.liveMix().handoffSafe()) return .deferred;

            // Never release the holders without a durable roster from which
            // the successor can adopt them. A failed checkpoint can be retried.
            self.store.snapshotRings();
            if (!self.store.persistMetaForHandoff()) {
                log.warn("handoff deferred: incomplete checkpoint", .{});
                return .deferred;
            }

            // A rollback or another update may have landed during startup.
            // Giving up now still leaves every session with its original owner.
            var again_buf: [std.fs.max_path_bytes]u8 = undefined;
            const again = candidateNow(arena, &again_buf, exe) orelse "";
            if (!std.mem.eql(u8, again, candidate)) {
                log.warn("handoff aborted: the successor is no longer the active version", .{});
                return .deferred;
            }

            io.writeAll(go_line) catch |err| {
                log.warn("handoff aborted: could not send GO ({}); this agent keeps serving", .{err});
                return .failed;
            };

            keep_successor = true;
            log.info(
                "handoff: successor pid {d} ({s}) is taking over; exiting so it can adopt the holders",
                .{ ready.pid, ready.stamp },
            );
            // Exit rather than unwind: process death is what releases the holder
            // connections, and it is the same teardown the console-ctrl stop
            // already uses. Nothing is terminated on the way out.
            std.process.exit(0);
        }

        /// Every argument we were started with, retargeted at `candidate` and
        /// carrying the handoff pipe + `--force-replace`.
        fn buildCommandLine(arena: Allocator, candidate: []const u8, pipe: []const u8) ![]u8 {
            const args = try std.process.argsAlloc(arena);
            var out: std.ArrayList(u8) = .empty;
            try appendQuoted(arena, &out, candidate);
            for (args[1..]) |a| {
                // Never carry a previous handoff's private pipe forward, and
                // never double `--force-replace`.
                if (std.mem.startsWith(u8, a, successor_flag ++ "=")) continue;
                if (std.mem.eql(u8, a, "--force-replace") or std.mem.eql(u8, a, "--replace")) continue;
                try out.append(arena, ' ');
                try appendQuoted(arena, &out, a);
            }
            try out.append(arena, ' ');
            try appendQuoted(arena, &out, try std.fmt.allocPrint(arena, "{s}={s}", .{ successor_flag, pipe }));
            try out.appendSlice(arena, " --force-replace");
            return out.toOwnedSlice(arena);
        }

        const is_debug_build = @import("agent_build_options").is_debug;
    };

    /// Quote one argument the way `CommandLineToArgvW` un-quotes it. Our
    /// arguments are paths and flag=value pairs — they can contain spaces but
    /// never a `"` — so this is the short, correct rule rather than the full
    /// backslash-run dance. (Same reasoning, and same shape, as the holder
    /// spawn's quoting in `pty_holder_child.zig`.)
    fn appendQuoted(arena: Allocator, out: *std.ArrayList(u8), arg: []const u8) !void {
        const needs = std.mem.indexOfAny(u8, arg, " \t") != null;
        if (!needs) return out.appendSlice(arena, arg);
        try out.append(arena, '"');
        try out.appendSlice(arena, arg);
        try out.append(arena, '"');
    }

    fn intervalMs(alloc: Allocator) u64 {
        const v = std.process.getEnvVarOwned(alloc, env_interval) catch return default_interval_ms;
        defer alloc.free(v);
        const n = std.fmt.parseInt(u64, std.mem.trim(u8, v, " \t\r\n"), 10) catch return default_interval_ms;
        // A zero/absurd interval would spin; clamp rather than refuse, so a typo
        // in a test script slows the loop instead of disabling the feature.
        return @max(n, 100);
    }

    /// Connect to the successor's private pipe, giving up early if the process
    /// died — a successor that crashed on startup must fail the handoff in
    /// milliseconds, not after the full dial timeout.
    fn dialSuccessor(alloc: Allocator, pipe: []const u8, proc: windows.HANDLE) !windows.HANDLE {
        var waited: u64 = 0;
        while (true) {
            if (pipe_stream.dialHandle(alloc, pipe)) |h| return h else |_| {}
            if (windows.kernel32.WaitForSingleObject(proc, 0) == windows.WAIT_OBJECT_0) {
                return error.SuccessorDied;
            }
            if (waited >= dial_timeout_ms) return error.Timeout;
            std.Thread.sleep(50 * std.time.ns_per_ms);
            waited += 50;
        }
    }

    /// Read one newline-terminated line, bounded. `PeekNamedPipe` never blocks
    /// and never consumes, which is how a deadline is put on an overlapped pipe
    /// read (the same poll `holder_adopt.waitReadable` uses).
    fn readLine(handle: windows.HANDLE, io: anytype, buf: []u8, timeout_ms: u64) ![]const u8 {
        var len: usize = 0;
        var waited: u64 = 0;
        while (true) {
            var avail: windows.DWORD = 0;
            if (PeekNamedPipe(handle, null, 0, null, &avail, null) == 0) return error.Closed;
            if (avail > 0) {
                if (len >= buf.len) return error.LineTooLong;
                const n = try io.read(buf[len..]);
                if (n == 0) return error.Closed;
                len += n;
                if (std.mem.indexOfScalar(u8, buf[0..len], '\n')) |nl| return buf[0..nl];
                continue;
            }
            if (waited >= timeout_ms) return error.Timeout;
            std.Thread.sleep(25 * std.time.ns_per_ms);
            waited += 25;
        }
    }

    /// The successor's half.
    fn awaitGoImpl(alloc: Allocator, pipe: []const u8) !void {
        var listener = try pipe_stream.PipeListener.bind(alloc, pipe);
        defer listener.deinit();

        // Nothing about this wait is cancellable — `accept` blocks in the kernel
        // — so the deadline is a thread that ends the process. Safe by
        // construction: until GO lands we hold no guard and no public pipe, so
        // there is nothing for an abrupt exit to leave behind.
        const watchdog = std.Thread.spawn(thread_stack.config, deadlineWatchdog, .{}) catch null;
        if (watchdog) |t| t.detach();

        const handle = try listener.accept();
        var stream = pipe_stream.PipeStream.init(handle);
        const io = stream.serverStream();
        defer io.close();

        var buf: [256]u8 = undefined;
        const greeting = try formatReady(
            &buf,
            @intCast(windows.GetCurrentProcessId()),
            @import("agent_build_options").agent_version,
        );
        try io.writeAll(greeting);

        var line_buf: [256]u8 = undefined;
        const line = try readLine(handle, io, &line_buf, successor_deadline_ms);
        if (!isGo(line)) return error.HandoffRefused;
        handoff_done.store(true, .release);
    }

    var handoff_done: std.atomic.Value(bool) = .init(false);

    fn deadlineWatchdog() void {
        std.Thread.sleep(successor_deadline_ms * std.time.ns_per_ms);
        if (handoff_done.load(.acquire)) return;
        std.debug.print(
            "ghoztty-agent: handoff: predecessor never said GO within {d}ms; exiting without binding anything\n",
            .{successor_deadline_ms},
        );
        std.process.exit(3);
    }
};

/// The command-line flag that makes a starting agent a handoff SUCCESSOR: it
/// binds this private pipe, reports READY, and waits for GO before it takes the
/// single-instance guard or binds the public pipe.
pub const successor_flag = "--handoff-successor";

// =============================================================================
// Tests
// =============================================================================

const testing = std.testing;

test "disabledValue: any non-empty value but \"0\" is the kill switch (T1038)" {
    try std.testing.expect(!disabledValue(""));
    try std.testing.expect(!disabledValue("0"));
    try std.testing.expect(disabledValue("1"));
    try std.testing.expect(disabledValue("yes"));
}

test "READY round-trips, and anything else is refused" {
    var buf: [128]u8 = undefined;
    const line = try formatReady(&buf, 4242, "20260817-abcdef012");
    try testing.expectEqualStrings("READY 4242 20260817-abcdef012\n", line);

    const r = parseReady(line).?;
    try testing.expectEqual(@as(u32, 4242), r.pid);
    try testing.expectEqualStrings("20260817-abcdef012", r.stamp);
    // With or without the newline, and tolerant of CRLF (a line that crossed a
    // console on the way somewhere would still be the same message).
    try testing.expect(parseReady("READY 1 dev") != null);
    try testing.expect(parseReady("READY 1 dev\r\n") != null);

    // Everything that is not exactly the greeting. The old agent EXITS on a
    // successful parse, so a hopeful guess here costs the user their agent.
    try testing.expect(parseReady("") == null);
    try testing.expect(parseReady("GO") == null);
    try testing.expect(parseReady("READY") == null);
    try testing.expect(parseReady("READY 4242") == null);
    try testing.expect(parseReady("READY x dev") == null);
    try testing.expect(parseReady("READY -1 dev") == null);
    try testing.expect(parseReady("READY 1 dev extra") == null);
    try testing.expect(parseReady("ready 1 dev") == null);
}

test "GO is recognized, and a truncated or empty read is not" {
    try testing.expect(isGo("GO"));
    try testing.expect(isGo("GO\n"));
    try testing.expect(isGo("GO\r\n"));
    try testing.expect(!isGo(""));
    try testing.expect(!isGo("G"));
    try testing.expect(!isGo("GONE"));
    try testing.expect(!isGo("NO"));
}

test "stripBackupSuffix undoes what every delivery does to the running image" {
    // The two shapes `upgrade-ghoztty-windows.ps1` produces.
    try testing.expectEqualStrings(
        "C:\\p\\Ghoztty\\ghoztty-agent.exe",
        stripBackupSuffix("C:\\p\\Ghoztty\\ghoztty-agent.exe.bak"),
    );
    try testing.expectEqualStrings(
        "C:\\p\\Ghoztty\\ghoztty-agent.exe",
        stripBackupSuffix("C:\\p\\Ghoztty\\ghoztty-agent.exe.bak-20260803-090358"),
    );
    // Case-insensitive, like the filesystem.
    try testing.expectEqualStrings("C:\\p\\a.exe", stripBackupSuffix("C:\\p\\a.exe.BAK"));

    // The steady state: a binary that has never been renamed is left alone.
    try testing.expectEqualStrings(
        "C:\\p\\Ghoztty\\ghoztty-agent.exe",
        stripBackupSuffix("C:\\p\\Ghoztty\\ghoztty-agent.exe"),
    );
    // A `.bak` that is not a SUFFIX, and a directory that merely contains one.
    try testing.expectEqualStrings("C:\\p\\a.bak.exe", stripBackupSuffix("C:\\p\\a.bak.exe"));
    try testing.expectEqualStrings("C:\\bak\\a.exe", stripBackupSuffix("C:\\bak\\a.exe"));
    try testing.expectEqualStrings("", stripBackupSuffix(""));

    // The in-app updater's shape (T3251), the one every release box sees.
    try testing.expectEqualStrings(
        "C:\\p\\Ghoztty\\ghoztty-agent.exe",
        stripBackupSuffix("C:\\p\\Ghoztty\\ghoztty-agent.exe.old-1794933656"),
    );
    try testing.expectEqualStrings("ghoztty-agent.exe", stripBackupSuffix("ghoztty-agent.exe.old-1"));
    // Only digits make a sideline: these are somebody else's files.
    try testing.expectEqualStrings("a.exe.old-keep", stripBackupSuffix("a.exe.old-keep"));
    try testing.expectEqualStrings("a.exe.old-", stripBackupSuffix("a.exe.old-"));
    try testing.expectEqualStrings(".old-5", stripBackupSuffix(".old-5"));
}

test "candidateFor: an image renamed WHILE RUNNING finds the build laid down at its launch name (T3251)" {
    const Fake = struct {
        fn yes(_: []const u8) bool {
            return true;
        }
        fn no(_: []const u8) bool {
            return false;
        }
    };
    const launch = "C:\\Users\\u\\AppData\\Local\\Programs\\Ghoztty\\ghoztty-agent.exe";

    // The production shape on every release box: launched as ghoztty-agent.exe,
    // sidelined by the in-app updater, the new build written at the old name.
    // Through the PEB alone this resolved to null, and the agent never handed off.
    try testing.expectEqualStrings(launch, candidateFor(launch, "ghoztty-agent.exe.old-1794933656", Fake.yes).?);
    // The upgrade script's shape, same story.
    try testing.expectEqualStrings(launch, candidateFor(launch, "ghoztty-agent.exe.bak-20260803-090358", Fake.yes).?);
    try testing.expectEqualStrings(launch, candidateFor(launch, "GHOZTTY-AGENT.EXE.bak", Fake.yes).?);

    // Renamed, but nothing was written back: nothing to adopt.
    try testing.expect(candidateFor(launch, "ghoztty-agent.exe.old-1", Fake.no) == null);

    // Not renamed (the steady state), or the current name is unreadable: never
    // our own path — handing off to ourselves is a restart with extra steps.
    try testing.expect(candidateFor(launch, "ghoztty-agent.exe", Fake.yes) == null);
    try testing.expect(candidateFor(launch, null, Fake.yes) == null);
    try testing.expect(candidateFor(launch, "", Fake.yes) == null);

    // Renamed to something that is not one of OUR backup shapes: not evidence.
    try testing.expect(candidateFor(launch, "ghoztty-agent.exe.old-keep", Fake.yes) == null);
    try testing.expect(candidateFor(launch, "other.exe.bak", Fake.yes) == null);

    // Launched FROM a backup name (what the acceptance scripts do) still works,
    // with or without a readable current name.
    const bak = "C:\\p\\ghoztty-agent.exe.bak";
    try testing.expectEqualStrings("C:\\p\\ghoztty-agent.exe", candidateFor(bak, "ghoztty-agent.exe.bak", Fake.yes).?);
    try testing.expectEqualStrings("C:\\p\\ghoztty-agent.exe", candidateFor(bak, null, Fake.yes).?);
}

test "T4646: a successor must report exactly one matching endpoint family" {
    const debug = "ghoztty-agent\r\n  - build mode    : .ReleaseSafe\r\n  - endpoints     : debug\r\n";
    const release = "ghoztty-agent\n  - build mode    : .ReleaseFast\n  - endpoints     : release\n";
    try testing.expect(matchesEndpoints(debug, true));
    try testing.expect(matchesEndpoints(release, false));
    try testing.expect(!matchesEndpoints(debug, false));
    try testing.expect(!matchesEndpoints(release, true));
    for ([_][]const u8{
        "",
        "ghoztty-agent\n  - build mode    : .Debug\n",
        "ghoztty-agent\n  - endpoints     : unknown\n",
        "ghoztty-agent\n  - endpoints     : debug-extra\n",
        debug ++ "  - endpoints     : release\n",
        release ++ "  - endpoints     : debug\n",
    }) |output| {
        try testing.expect(!matchesEndpoints(output, true));
        try testing.expect(!matchesEndpoints(output, false));
    }
}

test "T4646: a pointer flip selects the newer sibling, not the launcher or previous build" {
    const running = update_sbs.runningFrom("C:\\Install Root\\app-1.60.9\\ghoztty-agent.exe").?;
    var buf: [256]u8 = undefined;
    try testing.expectEqualStrings(
        "C:\\Install Root\\app-1.60.10\\ghoztty-agent.exe",
        activatedPath(testing.allocator, &buf, running, "{\"version\":\"1.60.10\",\"previous\":\"1.60.9\"}").?,
    );
}

test "T4646: unchanged, rolled back, malformed and unsafe pointers never trigger handoff" {
    const running = update_sbs.runningFrom("C:\\G\\app-1.60.10\\ghoztty-agent.exe").?;
    var buf: [256]u8 = undefined;
    for ([_][]const u8{
        "{\"version\":\"1.60.10\"}",
        "{\"version\":\"1.60.9\",\"previous\":\"1.60.11\"}",
        "{\"version\":\"1.60.10-rc.1\"}",
        "{\"version\":\"1.60.11.partial\"}",
        "{\"version\":\"1.61/../other\"}",
        "{",
    }) |bytes| try testing.expect(activatedPath(testing.allocator, &buf, running, bytes) == null);
}

test "T4666: a flat image moved aside by a conversion follows the activated payload, never the launcher" {
    if (!is_windows) return error.SkipZigTest;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const root = try tmp.dir.realpathAlloc(testing.allocator, ".");
    defer testing.allocator.free(root);
    const exe = try std.fs.path.join(testing.allocator, &.{ root, "ghoztty-agent.exe" });
    defer testing.allocator.free(exe);
    const payload = try std.fs.path.join(testing.allocator, &.{ root, "app-1.61.0", "ghoztty-agent.exe" });
    defer testing.allocator.free(payload);

    var buf: [std.fs.max_path_bytes]u8 = undefined;
    const H = struct {
        fn ask(b: []u8, path: []const u8, leaf: ?[]const u8) ?[]const u8 {
            return resolveCandidate(testing.allocator, b, path, leaf);
        }
    };
    const msi = "ghoztty-agent.exe.msi-old-4242";
    const portable = "ghoztty-agent.exe.old-4242";

    // A plain flat update: the file at our old name is the new build. The MSI
    // conversion's name without a converted root is a rollback in progress.
    try tmp.dir.writeFile(.{ .sub_path = "ghoztty-agent.exe", .data = "x" });
    try testing.expectEqualStrings(exe, H.ask(&buf, exe, portable).?);
    try testing.expect(H.ask(&buf, exe, msi) == null);

    // Converted, but not every root image is placed: it can still be undone.
    try tmp.dir.makeDir("app-1.61.0");
    try tmp.dir.writeFile(.{ .sub_path = "app-1.61.0/ghoztty-agent.exe", .data = "x" });
    try tmp.dir.writeFile(.{ .sub_path = "current.json", .data = "{\"version\":\"1.61.0\"}" });
    for ([_][]const u8{ msi, portable }) |leaf| try testing.expect(H.ask(&buf, exe, leaf) == null);

    // Placed, and the MSI half has still to finish.
    for (update_sbs.root_images) |img| try tmp.dir.writeFile(.{ .sub_path = img.root_name, .data = "x" });
    try tmp.dir.writeFile(.{ .sub_path = layout.msi_pending_file, .data = "x" });
    for ([_][]const u8{ msi, portable }) |leaf| try testing.expect(H.ask(&buf, exe, leaf) == null);

    // Committed.
    try tmp.dir.deleteFile(layout.msi_pending_file);
    for ([_][]const u8{ msi, portable, "GHOZTTY-AGENT.EXE.MSI-OLD-7" }) |leaf|
        try testing.expectEqualStrings(payload, H.ask(&buf, exe, leaf).?);

    // Put back under our own name, or moved by somebody else: not evidence.
    for ([_]?[]const u8{ "ghoztty-agent.exe", "ghoztty-agent.exe.msi-old-", "ghoztty-agent.exe.msi-old-x", null }) |leaf|
        try testing.expect(H.ask(&buf, exe, leaf) == null);

    // An unusable pointer, or a payload that is not there, never falls back to
    // the launcher at our old name.
    for ([_][]const u8{ "{", "{\"version\":\"1.62.0\"}" }) |bytes| {
        try tmp.dir.writeFile(.{ .sub_path = "current.json", .data = bytes });
        for ([_][]const u8{ msi, portable }) |leaf| try testing.expect(H.ask(&buf, exe, leaf) == null);
    }
}

test "candidatePath: only a renamed image has a newer build beside it" {
    const Fake = struct {
        fn yes(_: []const u8) bool {
            return true;
        }
        fn no(_: []const u8) bool {
            return false;
        }
    };

    // The production shape: we are running the `.bak` the delivery left, and the
    // new build sits under the canonical name.
    try testing.expectEqualStrings(
        "C:\\p\\ghoztty-agent.exe",
        candidatePath("C:\\p\\ghoztty-agent.exe.bak", Fake.yes).?,
    );

    // Not renamed ⇒ nothing was laid down beside us ⇒ nothing to hand off to.
    // This is the case on every box that has never taken a delivery, and it must
    // never resolve to our own path (handing off to ourselves is a restart with
    // extra steps).
    try testing.expect(candidatePath("C:\\p\\ghoztty-agent.exe", Fake.yes) == null);
    // Renamed, but the canonical name is gone (a delivery that removed rather
    // than replaced): no file, no handoff.
    try testing.expect(candidatePath("C:\\p\\ghoztty-agent.exe.bak", Fake.no) == null);
}

test "decide: never on a guess, never while a legacy session is live" {
    const mine = "20260810-aaaaaaaaa";
    const newer = "20260817-bbbbbbbbb";
    const older = "20260701-ccccccccc";
    const clean: session.SessionTable.LiveMix = .{ .holder_backed = 3, .legacy = 0 };
    const mixed: session.SessionTable.LiveMix = .{ .holder_backed = 3, .legacy = 2 };
    const empty: session.SessionTable.LiveMix = .{};

    // Rule 1: an unreadable candidate is not evidence of anything.
    try testing.expectEqual(Verdict.none, decide(mine, null, clean, false));
    try testing.expectEqual(Verdict.none, decide(mine, "", clean, false));

    // Current and NEWER are both left alone — never downgrade, exactly as the
    // app-side policy does not.
    try testing.expectEqual(Verdict.none, decide(mine, mine, clean, false));
    try testing.expectEqual(Verdict.none, decide(mine, older, clean, false));

    // The headline: stale, and nothing live that cannot be carried.
    try testing.expectEqual(Verdict.handoff, decide(mine, newer, clean, false));
    // Idle is the same answer for the same reason.
    try testing.expectEqual(Verdict.handoff, decide(mine, newer, empty, false));

    // A single legacy session holds the whole box back, however many
    // holder-backed ones there are. It WAITS — it never proceeds and it never
    // gives up.
    try testing.expectEqual(Verdict.wait_drain, decide(mine, newer, mixed, false));
    try testing.expectEqual(
        Verdict.wait_drain,
        decide(mine, newer, .{ .holder_backed = 0, .legacy = 1 }, false),
    );
}

test "decide: the force seam skips staleness and NOTHING else" {
    const mine = "20260810-aaaaaaaaa";
    const older = "20260701-ccccccccc";
    const clean: session.SessionTable.LiveMix = .{ .holder_backed = 1, .legacy = 0 };
    const mixed: session.SessionTable.LiveMix = .{ .holder_backed = 1, .legacy = 1 };

    // What it is for: one tree cannot produce two stamps, so an acceptance script
    // could otherwise never reach the handoff arm at all. Including the case the
    // acceptance script actually creates — two copies of the SAME binary, one
    // renamed — which is why the equality half is skipped too.
    try testing.expectEqual(Verdict.handoff, decide(mine, older, clean, true));
    try testing.expectEqual(Verdict.handoff, decide(mine, mine, clean, true));

    // What it must NOT skip. A forced test that could lose a session would be
    // testing something we do not ship.
    try testing.expectEqual(Verdict.wait_drain, decide(mine, older, mixed, true));
    try testing.expectEqual(Verdict.wait_drain, decide(mine, mine, mixed, true));
    // Nor does it invent a candidate.
    try testing.expectEqual(Verdict.none, decide(mine, null, clean, true));
    try testing.expectEqual(Verdict.none, decide(mine, "", clean, true));
}

test "LiveMix.handoffSafe is about legacy sessions, not about being idle" {
    const M = session.SessionTable.LiveMix;
    try testing.expect((M{}).handoffSafe());
    try testing.expect((M{ .holder_backed = 9 }).handoffSafe());
    try testing.expect(!(M{ .legacy = 1 }).handoffSafe());
    try testing.expect(!(M{ .holder_backed = 9, .legacy = 1 }).handoffSafe());
    try testing.expectEqual(@as(usize, 10), (M{ .holder_backed = 9, .legacy = 1 }).live());
}

test "formatDrain pluralizes the count a user is asked to wait for" {
    var buf: [128]u8 = undefined;
    try testing.expectEqualStrings(
        "1 session still owned by this agent must close first",
        try formatDrain(&buf, 1),
    );
    var buf2: [128]u8 = undefined;
    try testing.expectEqualStrings(
        "3 sessions still owned by this agent must close first",
        try formatDrain(&buf2, 3),
    );
}

test "pipeName is build-mode segmented and unique per attempt" {
    const alloc = testing.allocator;
    const debug = try pipeName(alloc, true, 0x1234);
    defer alloc.free(debug);
    const release = try pipeName(alloc, false, 0x1234);
    defer alloc.free(release);

    try testing.expect(std.mem.startsWith(u8, debug, "\\\\.\\pipe\\ghoztty-agent-handoff-debug-"));
    try testing.expect(std.mem.startsWith(u8, release, "\\\\.\\pipe\\ghoztty-agent-handoff-"));
    // T350 endpoint isolation: a dev agent's handoff must be unreachable from
    // the release agent the user is sitting in front of.
    try testing.expect(!std.mem.eql(u8, debug, release));
    // The nonce is what stops a retried handoff meeting the previous attempt's
    // pipe (a name only vanishes when its last handle closes).
    const other = try pipeName(alloc, true, 0x5678);
    defer alloc.free(other);
    try testing.expect(!std.mem.eql(u8, debug, other));
    try testing.expect(std.mem.endsWith(u8, debug, "0000000000001234"));
}
