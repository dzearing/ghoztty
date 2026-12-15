//! Remote implements the `termio` backend for a pane whose child process lives
//! on a remote machine, reached over a `RemoteConnection` (`src/remote/`). It is
//! the remote counterpart to `Exec` (the local subprocess+pty backend) and
//! exposes the EXACT same method set `termio/backend.zig` dispatches to, but does
//! NOT own a pty or a subprocess. Instead:
//!
//!   - A shared `connection.Connection` (one per conn-key, supplied by the caller —
//!     the C-API/Surface wiring lands in increment 4b) owns the two SSH channels,
//!     the MPSC writer, and the demux reader.
//!   - This backend OPENs a new session (or ATTACHes an existing one by
//!     `session_id`) on the connection to obtain a `*connection.Pane`. The pane
//!     carries a per-channel inbound ring (`inbound_ring.Channel`, §3.4).
//!   - There is NO per-pane read thread: the connection's single demux thread reads
//!     the data channel and `pushTo`s each frame's bytes into the target pane's
//!     ring, then wakes the pane's IO thread via a `Waker`. This backend backs that
//!     `Waker` with an `xev.Async` registered on the pane's OWN IO thread/loop
//!     (`Thread.zig` / `Termio.ThreadData.loop`); the async callback drains the
//!     ring and calls `Termio.processOutput` ON THIS PANE'S THREAD — the same call
//!     Exec's `ReadThread` makes — restoring per-pane parallelism with no cross-pane
//!     head-of-line blocking.
//!   - Input (`queueWrite`) is MPSC-enqueued as `DATA` via `connection.writeInput`
//!     (the pane owns its outbound byte offset). `resize` sends a `RESIZE` control
//!     frame. Teardown `DETACH`es (keep-alive) by default, NOT `CLOSE`.
//!
//! See design §3.1 (the union seam), §3.3 (the per-method behavior map this
//! mirrors), and §3.4 (thread topology, the inbound-ring mini-spec, and the
//! use-after-free teardown invariant).
//!
//! INCREMENT 4a SCOPE: this makes libghostty COMPILE with a structurally faithful
//! `.remote` arm wired to the already-built connection. The deepest `xev.Async`
//! drain wiring is implemented; a few agent-metadata refinements are marked
//! `// TODO(wp3)` where the protocol surface for them lands in a later increment.
const Remote = @This();

const std = @import("std");
const builtin = @import("builtin");
const assert = @import("../quirks.zig").inlineAssert;
const Allocator = std.mem.Allocator;
const xev = @import("../global.zig").xev;
const apprt = @import("../apprt.zig");
const renderer = @import("../renderer.zig");
const terminal = @import("../terminal/main.zig");
const termio = @import("../termio.zig");
const ProcessInfo = @import("../pty.zig").ProcessInfo;

const connection = @import("../remote/connection.zig");
const inbound_ring = @import("../remote/inbound_ring.zig");
const protocol = @import("../remote/protocol.zig");
const session_notice = @import("session_notice.zig");
const open_failed_notice = @import("open_failed_notice.zig");
const attach_failed_notice = @import("attach_failed_notice.zig");
const restore_park = @import("restore_park.zig");
const history_guard = @import("history_guard.zig");
const restore_history = @import("restore_history.zig");
const bringup_signal = @import("bringup_signal.zig");

const log = std.log.scoped(.io_remote);

/// The connection this pane rides on. Owned by the caller (the C-API/Surface
/// layer, increment 4b); shared across panes that target the same conn-key.
/// Never freed by this backend.
conn: *connection.Connection,

/// The agent session to ATTACH to, or null to OPEN a brand-new session. Duped
/// into `arena` so it is stable for this backend's lifetime.
session_id: ?[]const u8,

/// The command to run for an open-new session (null ⇒ the remote default shell).
/// Sent verbatim in the `OPEN` payload (§4.2). Duped into `arena`.
command: ?[]const u8,

/// The working directory hint for an open-new session and the terminal's initial
/// pwd. Duped into `arena`.
working_directory: ?[]const u8,

/// The shell to run for an open-new session (null ⇒ the remote's own default:
/// POSIX `$SHELL`/`/bin/sh`, Windows `%COMSPEC%`/cmd.exe). A path ON THE REMOTE
/// MACHINE, sourced from the per-host settings (never the local config). Sent
/// verbatim in the `OPEN` payload (§4.2). Duped into `arena`.
shell: ?[]const u8,

/// The TERM value advertised in `OPEN` (§4.2). Duped into `arena`.
term: []const u8,

/// Environment variables sent as the `OPEN.env` allowlist (§4.2) for an
/// open-new session. For the LOCAL agent these forward the surface's env
/// overrides (GHOZTTY_WINDOW_NAME/GHOZTTY_PANE_NAME set by the apprt + IPC,
/// plus any user `env` config) so an agent-backed pane reaches env parity with
/// an exec pane (T04a). Empty for a cross-machine remote window (env is
/// agent-side there). Each pair's key/value is duped into `arena`.
env: []const protocol.Open.EnvPair,

/// Explicit shell argv to exec verbatim (§ local shell integration, T04c), or
/// null to let the agent synthesize `<shell> -lic/-li`. Carries the
/// `shell_integration.setup()` argv-rewrite for bash/nushell/powershell so
/// those shells activate ghostty integration on the LOCAL agent. Null for cross-machine
/// windows and for env-only shells. Each element is duped into `arena`.
argv: ?[]const []const u8,

/// The FULL shell invocation that runs `command`, exec'd verbatim by the agent
/// instead of its own `<shell> [/c|-lic] <cmd>` synthesis (T468). Set only by a
/// LOCAL-agent apprt whose platform spells the keep-alive convention in ARGV
/// (Windows: `cmd /K`, `pwsh -NoExit -Command`) rather than inside the command
/// string (POSIX: `<cmd>; exec <shell> -li`), which is why it cannot simply ride
/// `command`. Coexists with `command`, which stays the session's label.
///
/// Used on the OPEN and on the two paths that deliberately RE-RUN the recorded
/// command (`rerun` / `prompt` relaunch) — never on the `restore` fresh-shell
/// open, whose whole purpose is to not re-run it (T230). Each element is duped
/// into `arena`. Null everywhere else, leaving `argv` in charge.
command_argv: ?[]const []const u8,

/// Pin this session against the agent's idle-TTL reaper (§7.1, T11). True only
/// for a persistent LOCAL-agent pane; sent in `OPEN.pinned`. Ignored on ATTACH.
pinned: bool,

/// True when the connection is the LOCAL agent (see `Config.local`). Gates
/// publishing the agent-reported tty for `getProcessInfo(.tty_name)` (wp3).
local: bool,

/// What to do when an ATTACH finds the session a DEAD-but-relaunchable tombstone
/// (the agent itself restarted and materialized it from disk, §5.4 reboot floor,
/// T12c). `.restore` (the default) refuses to re-run it and opens a fresh shell
/// with a notice instead (T230); `.rerun` respawns it in place (`RELAUNCH`) and
/// shows a restarted divider; `.prompt` leaves the pane in its exited state for
/// the user to decide. Only meaningful for the LOCAL-agent ATTACH path;
/// irrelevant on OPEN-new.
relaunch_policy: RelaunchPolicy,

/// Current grid/screen size, seeded by `initTerminal` and updated by `resize`.
/// Sent in `OPEN`/`RESIZE` (rows/cols + pixel geometry, §6.5).
grid_size: renderer.GridSize = .{},
screen_size: renderer.ScreenSize = .{ .width = 1, .height = 1 },

/// Cached exit code from an `EXIT` frame, surfaced by `childExitedAbnormally`.
/// Null until the agent reports the session exited.
exit_code: ?u32 = null,

/// True while a `.prompt`-policy pane is a dead-but-relaunchable tombstone waiting
/// for the user to consent to a respawn (T12c2). Set by `threadEnter` when it brings
/// up a live-but-childless pane (via `prepareRelaunchPane`) and shows an
/// "awaiting relaunch" prompt; the first keystroke in `queueWrite` clears it and
/// fires the deferred `RELAUNCH`. Touched only on the IO thread (threadEnter →
/// queueWrite), so no synchronization is needed.
awaiting_relaunch: bool = false,

/// With `awaiting_relaunch`, set when the pane is waiting IN PLACE after its
/// session's host died (T1793): it still shows everything up to this stream
/// offset, so the consented `RELAUNCH` replays only from here. Null on the
/// re-attach path, where the replay is the only copy of the history.
awaiting_relaunch_from: ?u64 = null,

/// When true, `threadExit` sends `CLOSE` (terminate the remote child + free the
/// session) instead of the default `DETACH` (keep-alive for re-attach). Set via
/// `Surface.setSessionCloseIntent` when the USER closes the pane/window — an
/// app quit never sets it, so quit keeps sessions alive for restore while an
/// explicit close actually ends the process (no orphaned pinned sessions
/// accumulating in the agent). Atomic: written on the GUI thread (before the
/// surface free joins the IO thread), read on the IO thread in `threadExit`.
close_on_exit: std.atomic.Value(bool) = .init(false),

/// The pty flavour our CHILD runs on, as the agent reported it in its HELLO
/// (T471), or null while unknown — before bring-up resolves the pane, or against
/// an agent too old to say. Drives `termio/history_guard.zig`: the scrollback
/// guard belongs to a ConPTY child, and on a CROSS-OS remote pane that is not
/// the same question as "is this a Windows app".
///
/// Written once by `threadEnter` after the pane is live (so the handshake has
/// certainly resolved — `waitHandshake`'s event orders the control reader's
/// write before this read) and read by `Termio.resize`. Both are the IO thread,
/// so it needs no synchronization of its own.
child_pty_flavor: ?protocol.PtyFlavor = null,

/// Owns the duped config strings for this backend's lifetime.
arena: std.heap.ArenaAllocator,

/// Cancellation token for this pane's session-establishing RPCs (OPEN/ATTACH).
/// `shutdown` (GUI thread, called by `Surface.deinit` BEFORE joining the IO
/// thread) cancels it so a doomed OPEN/ATTACH parked on a dead link wakes
/// immediately instead of waiting out its full timeout under the join — the
/// remote analogue of Exec signaling its quit pipe before joining its reader.
/// Stable for the backend's lifetime (lives in `Termio.backend`, which is
/// deinitialized only after the IO thread has joined).
canceller: connection.RpcCanceller = .{},

/// See `Config.size_pending`.
size_pending: bool = false,

/// The LIVE agent session id, published once `threadEnter` resolves the pane
/// (OPEN-new learns it from the agent's OPENED; ATTACH already knows it). Stored
/// here on the STABLE backend (`Termio.backend.remote`) so the GUI thread can
/// read it cross-thread for an on-demand cwd query (§WP4). It points into the IO
/// thread's `pane.session_id` (stable for the pane's lifetime). Published/cleared
/// with release/acquire ordering; readers must treat the slice as borrowed and
/// only valid while the pane is alive (the GUI reads it synchronously to issue a
/// query right after, well before any teardown).
live_session_id: std.atomic.Value(?[*]const u8) = .init(null),
live_session_id_len: std.atomic.Value(usize) = .init(0),

/// Set (release) the moment `threadEnter` returns — bound or failed — so the GUI
/// thread can tell "OPEN still in flight" from "OPEN finished". A success
/// publishes `live_session_id` BEFORE this flips, so a reader that sees it set
/// and still no id knows the pane will not get one from this bring-up. What the
/// IPC server's post-reply wait keys on (T1612): `+new-window`/`+split` answer
/// once their new pane's session is bound, so a `+list --json` straight after
/// reads its `session_id` instead of racing the OPEN.
bringup_settled: std.atomic.Value(bool) = .init(false),

/// Agent-reported process info for `getProcessInfo` (wp3): the child pid and
/// PTY slave path from `OPENED`/`ATTACHED`/`RELAUNCHED`, published by the IO
/// thread (`threadEnter` / relaunch) and read lock-free from the GUI thread
/// (`ghostty_surface_foreground_pid` / `ghostty_surface_tty_name`, which power
/// the IPC `+list` pid/tty fields). The tty is a single NUL-terminated pointer
/// (its length is derived at read time, so there is no two-atomic tear), duped
/// into `arena` (never freed until backend deinit) so a published pointer stays
/// valid even when a relaunch publishes a replacement. 0/null until the agent
/// reports them (older agent ⇒ never: `getProcessInfo` then returns null, the
/// pre-wp3 behavior).
child_pid: std.atomic.Value(i64) = .init(0),
tty_name_ptr: std.atomic.Value(?[*:0]const u8) = .init(null),

/// The LIVE foreground pid pushed by the agent (`META{foreground_pid}`, wp3):
/// the agent samples `tcgetpgrp` on its pty every second and pushes changes;
/// the control reader signals the pane's ring and the IO thread copies the
/// value here (see `drainRing`) for lock-free GUI reads. 0 = never reported
/// (older agent / Windows ConPTY) — `getProcessInfo` then falls back to
/// `child_pid`, which is also the correct answer for a fresh shell.
fg_pid: std.atomic.Value(i64) = .init(0),

/// Whether anything is running under this session's shell, as the agent last
/// reported it (`META{has_descendants}`, T356): the agent samples its own
/// process table once a second and pushes changes; the control reader signals
/// the pane's ring and the IO thread copies the value here (see `drainRing`) for
/// lock-free GUI reads. This is what lets the close confirmation be skipped for
/// an idle CROSS-MACHINE pane, whose shell is in no process table the app can
/// walk. `.unknown` until the agent reports (older agent, or nothing sampled
/// yet), which callers must read as "ask the user" — never as idle.
busy_state: std.atomic.Value(u8) = .init(@intFromEnum(inbound_ring.Channel.BusyState.unknown)),

/// WP-D3 fast, visually-correct re-attach. `restore_snapshot` is the app's OWN
/// structured VT repaint of the pane's screen (palette + modes + styles +
/// cursor + bounded scrollback) captured when the session was last persisted,
/// and `attach_offset` is the absolute agent-stream byte offset that snapshot
/// reflects. On ATTACH we (a) paint the snapshot directly for an instant,
/// correctly-sized frame and (b) pass `attach_offset` as the ATTACH
/// `last_byte_offset` so the agent replays ONLY the small gap produced while we
/// were detached, instead of re-parsing its whole ~2MB retained ring (the slow,
/// smeary path). Both null/0 for a normal OPEN or a legacy restore, which falls
/// back to the full-ring replay. `restore_snapshot` is duped into `arena`.
restore_snapshot: ?[]const u8 = null,

/// The absolute agent-stream byte offset the terminal has applied. Seeded from
/// the restore offset in `init`; advanced by `drainRing` (via
/// `Termio.processOutputTracked`) as replayed/live bytes are fed to the parser.
/// `appliedOffset()` = `attach_offset + applied_bytes`. Persisted on quit as the
/// next restore's `last_byte_offset`.
attach_offset: u64 = 0,
applied_bytes: std.atomic.Value(u64) = .init(0),

/// How many times `adoptStreamPos` has corrected the counted offset (T1956).
/// Only the IO thread touches it. It decides which corrections reach the log
/// at info: see `logCorrection`.
offset_corrections: u32 = 0,

/// T422: the app restored this pane's own sticky banner before bring-up, so the
/// session-interrupted notice keeps only its in-stream copy. See
/// `Config.pane_banner_restored`.
pane_banner_restored: bool = false,

/// T1687: see `Config.session_restored_elsewhere`.
session_restored_elsewhere: bool = false,

/// The message to paint into the pane when bring-up failed for a reason we
/// actually know — a refused OPEN (T469, `open_failed_notice`) or an ATTACH
/// that yielded no pane (T657, `attach_failed_notice`). Empty ⇒ nothing better
/// than the generic text.
///
/// It lives HERE, on the stable backend (`Termio.backend.remote`), because of
/// who reads it: `termio.Thread.threadMain`'s failure paint runs after
/// `threadEnter` has already returned an error and its `ThreadData` is gone, so
/// the only surviving handle is the `*Termio` — and the backend hangs off that.
/// A fixed buffer rather than an allocation: this is written on the way out of a
/// failing path, which is the worst possible place to add something else that
/// can fail or leak.
///
/// ONE buffer for both, because a bring-up fails once: a pane either never
/// opened or never re-attached, and the paint shows exactly one message.
///
/// Single-threaded by construction — written by the pane's IO thread inside
/// `threadEnter`, read by that same thread in the paint that follows it.
bring_up_notice_buf: [@max(open_failed_notice.max_len, attach_failed_notice.max_len)]u8 = undefined,
bring_up_notice_len: usize = 0,

/// Configuration for a remote backend. Mirrors the subset of `Exec.Config` that
/// makes sense for a remote pane: there is no env/shell-integration/resources-dir
/// machinery here (that all lives on the agent side), but the connection handle
/// and the open-vs-attach decision are remote-specific.
///
/// The `conn` handle is supplied by the caller; increment 4b wires the C API /
/// `Surface` construction that actually resolves a connection for a conn-key and
/// populates this. For now nothing constructs a `.remote` Config — the milestone
/// is a complete, compiling union arm.
pub const Config = struct {
    /// The shared connection to ride on (caller-owned). Required.
    conn: *connection.Connection,

    /// Non-null ⇒ ATTACH to this existing agent session; null ⇒ OPEN a new one.
    session_id: ?[]const u8 = null,

    /// Command for an open-new session (null ⇒ remote default shell). Wire `OPEN`.
    command: ?[]const u8 = null,

    /// Working directory hint + the terminal's initial pwd.
    working_directory: ?[]const u8 = null,

    /// Shell for an open-new session (null ⇒ the agent resolves its own
    /// default). A remote-native path (per-host setting), NEVER the local
    /// shell — a local path does not exist on a different remote OS.
    shell: ?[]const u8 = null,

    /// TERM value advertised to the agent. Deliberately NOT `xterm-ghostty`:
    /// the remote machine almost never has ghostty's terminfo installed, and an
    /// unknown TERM breaks curses apps and pagers there (git's less prints
    /// "terminal is not fully functional" on Windows). `xterm-256color` is
    /// understood everywhere and matches our VT emulation closely.
    term: []const u8 = "xterm-256color",

    /// Environment variables for an open-new session (the `OPEN.env` allowlist).
    /// Empty for cross-machine remote windows (env lives agent-side there);
    /// populated for the LOCAL agent to forward GHOZTTY_*/IPC/user vars (T04a).
    /// Borrowed from the caller; `init` dupes each pair into the backend arena.
    env: []const protocol.Open.EnvPair = &.{},

    /// Explicit shell argv to exec verbatim instead of the agent's synthesized
    /// `<shell> -lic/-li` (§ local shell integration, T04c). Set ONLY by the
    /// LOCAL-agent client for a plain interactive bash/nushell/powershell pane
    /// (the argv-rewrite `shell_integration.setup()` returns); null everywhere else
    /// (env-only shells, user-command panes, cross-machine windows). Borrowed
    /// from the caller; `init` dupes each element into the backend arena.
    argv: ?[]const []const u8 = null,

    /// The keep-alive invocation of an explicit `--command` for a LOCAL-agent
    /// pane whose platform spells that convention in argv (T468). Unlike `argv`
    /// it coexists with `command`. Null everywhere else. Borrowed from the
    /// caller; `init` dupes each element into the backend arena.
    command_argv: ?[]const []const u8 = null,

    /// Pin this session against the agent's idle-TTL reaper (§7.1, T11). Set true
    /// ONLY by the LOCAL-agent client for a persistent local pane the viewer's
    /// session-layout manifest (T05) references, so it survives the viewer
    /// quitting until a restore re-ATTACHes. False for cross-machine windows
    /// (they keep the idle-TTL). Sent in `OPEN.pinned`; irrelevant on ATTACH
    /// (the session was pinned at its original OPEN).
    pinned: bool = false,

    /// Relaunch policy for a dead-but-relaunchable ATTACH target (T12c). See the
    /// `relaunch_policy` field doc. Defaults to `.restore` — the same default the
    /// config ships, so a caller that leaves this out gets the safe policy rather
    /// than silently re-running a recorded command (T823).
    relaunch_policy: RelaunchPolicy = .restore,

    /// True when `conn` dials the LOCAL agent (same machine, UDS) — the
    /// session-persistence path. Gates surfacing the agent-reported tty from
    /// `getProcessInfo(.tty_name)` (wp3): a cross-machine agent's tty names a
    /// REMOTE device, and exposing it locally could false-match `+list --tty`
    /// against an unrelated local tty. Set from the same
    /// `local_shell_integration` signal as `pinned`.
    local: bool = false,

    /// WP-D3: the persisted structured VT screen snapshot to paint on ATTACH,
    /// and the absolute byte offset it reflects (used as the ATTACH
    /// `last_byte_offset`). Default null/0 → full-ring replay (pre-WP-D3
    /// behavior). `restore_snapshot` is borrowed; `init` dupes it into the arena.
    restore_snapshot: ?[]const u8 = null,
    restore_offset: u64 = 0,

    /// True ⇒ the app already put this pane's own sticky banner back from its
    /// session-layout manifest (T422), so the banner slot is SPOKEN FOR. The
    /// session-interrupted notice then writes only its in-stream copy and does
    /// not emit the OSC 7778 second carrier, which would otherwise replace a
    /// banner carrying that pane's own live state with a sentence identical in
    /// every restored pane — the reported loss.
    ///
    /// False is the safe default and covers everything else: a fresh OPEN, a
    /// re-attach to a live session, and a restored pane that had no banner. In
    /// that last case the slot really is empty, so the notice may use it and
    /// stays visible without the user scrolling back for it.
    pane_banner_restored: bool = false,

    /// True ⇒ this OPEN is a restored leaf whose recorded session the same
    /// restore pass already handed to another pane (T1684), so the pane is on a
    /// fresh shell for a reason the user cannot see. Bring-up then paints the
    /// `restored_elsewhere` notice under the same carrier and banner-slot rules
    /// as the session-interrupted one (T1687). Meaningless on an ATTACH, and
    /// false on every other path.
    session_restored_elsewhere: bool = false,
    /// The apprt has not reported the surface's real size yet (see
    /// `Surface.RemoteBackend.size_pending`); bring-up waits for it
    /// (`awaitRealSize`) before OPEN/ATTACH.
    size_pending: bool = false,
};

/// Which working directory an OPEN should carry (T144).
///
/// `explicit` is the REMOTE-native cwd the apprt resolved for this surface —
/// the parent pane's live cwd for a tab/split, or an IPC/menu-supplied path.
/// It always wins.
///
/// `local` is the surface config's already-resolved `working-directory`, i.e.
/// what the EXEC backend would chdir into: the focused surface's pwd when
/// `window-inherit-working-directory` applies, else the platform default
/// (`$HOME` / `%HOMEDRIVE%%HOMEPATH%` for a GUI launch). It is only usable
/// when the agent runs on THIS machine.
///
/// The distinction is the whole point: a CROSS-MACHINE agent may run a
/// different OS, where a local path does not exist — forwarding one makes the
/// agent's spawn fail and never reply OPENED (a blank, wedged pane). The LOCAL
/// session-persistence agent is this same machine, so refusing to forward it
/// buys nothing and costs everything: the OPEN carries no cwd, the agent
/// spawns the child in the AGENT's own inherited cwd, and an agent started by
/// the HKCU `Run` autostart entry inherits `C:\WINDOWS\system32` — measured on
/// the box, and exactly the user-reported symptom. Mac already forwards it
/// (`TerminalController.swift`, "the agent runs on THIS machine"); this is the
/// shared-core home for that rule so both apprts get it.
pub fn openWorkingDirectory(
    explicit: ?[]const u8,
    local: ?[]const u8,
    is_local_agent: bool,
) ?[]const u8 {
    if (explicit) |e| return e;
    return if (is_local_agent) local else null;
}

/// What a restored pane does when its ATTACH target comes back as a
/// dead-but-relaunchable tombstone across an agent restart (§5.4, T12c). Mirrors
/// `config.SessionRelaunch`; kept local so this backend need not import config.
///
/// `restore` is the default (T230) and is the only one of the three that never
/// puts a recorded command back on a CPU: it opens a brand-new session on a
/// fresh shell in the dead session's working directory and prints
/// `session_notice` above it. `rerun` respawns the recorded command; `prompt`
/// respawns it on the first keystroke.
///
/// The three names are the ones the Mac seat ships (T823): the policy landed on
/// both platforms independently — `notify`/`auto` here, `restore`/`rerun` there
/// — and a setting the user can spell on one platform and not the other is the
/// divergence this project does not ship.
pub const RelaunchPolicy = enum {
    restore,
    rerun,
    prompt,

    /// The bytes this policy asks the AGENT to splice into the replay stream
    /// (`protocol.Relaunch.notice`) — the only slot that is reliably between the
    /// restored scrollback and the respawned child's first output.
    ///
    /// The mode reset has to be ordered by the producer because a local inject
    /// races the respawned program: under `rerun` that means we could disable the
    /// mouse tracking the re-run TUI had just enabled, which is the opposite of
    /// the bug this fixes. Gated on `Connection.supportsRelaunchNotice`; against
    /// an older agent the client injects the same bytes itself, which is
    /// visible-but-racy rather than absent.
    ///
    /// Empty for `restore` by construction: it never reaches a `RELAUNCH` (it
    /// opens a fresh session instead), so there is no agent-side stream to splice
    /// anything into, and its own notice is `session_notice`, held above the
    /// viewport by `Termio.holdNoticeAboveLocked` rather than carried on the
    /// wire. It does still emit `replay_mode_reset` — directly, in
    /// `threadEnter` — behind the restored screen it paints for itself (T922);
    /// there the mode hazard arrives from OUR snapshot rather than from the
    /// agent's replay, so there is nobody else to order it.
    pub fn streamNotice(self: RelaunchPolicy) []const u8 {
        return switch (self) {
            .rerun, .prompt => replay_mode_reset,
            .restore => "",
        };
    }
};

/// VT state the reboot-scrollback replay leaves stuck ON in the respawned pane,
/// reset once the replay has landed and before the new child owns the screen.
///
/// The replay is the DEAD session's raw byte stream (`agent/ring_snapshot.zig`),
/// so every mode the dead program enabled is re-enabled by replaying it — but the
/// program that consumed those reports is gone. Left set, mouse tracking makes a
/// plain shell receive SGR mouse reports as typed input (`35;1;12M` → a
/// `command not found` on every pointer move), and a hidden cursor / disabled
/// autowrap / stuck SGR make the pane look broken. The respawned program
/// re-enables whatever it needs, so resetting is safe.
///
/// Used by every path that puts a DEAD program's screen back in front of a pane
/// whose program is gone: the two respawning-with-replay policies (`rerun` and
/// the keystroke-deferred `prompt`, which get it spliced into the agent's replay
/// stream) and, since T922, `restore` — which respawns nothing but paints the
/// app's own persisted snapshot of the dead screen, and so re-arms the same
/// modes by a different carrier. The ordinary alive re-attach must be left alone
/// — there the child is still running and still OWNS these modes, so a live TUI
/// that enabled mouse tracking would stop receiving events.
///
/// Scoped to MODE state on purpose. `RIS` (`\x1bc`) would throw away the very
/// scrollback the replay exists to restore. Three tempting extras are also
/// deliberately absent because ghostty applies them UNCONDITIONALLY — i.e. they
/// misfire on the overwhelmingly common pane that the replay left in a perfectly
/// good state:
///
///   - `?1049l`/`?1047l`/`?47l` (alt screen): `switchScreenMode` restores the
///     saved cursor (1049) or erases the display (1047) even when we are already
///     on the primary screen, which is where a replay that restored visible
///     scrollback necessarily left us.
///   - `?6l` (origin): `setMode` homes the cursor whether or not the value changed.
///   - `\x1b[r` (DECSTBM): resetting the scroll region homes the cursor too.
///
/// Each would move the respawned shell's first prompt on top of the restored
/// output. A pane whose snapshot genuinely ends inside an alt-screen TUI is the
/// residual gap; it is rarer than "every relaunched pane" and the cure is worse
/// there.
///
/// One piece of state that is not a mode rides along: the shell-integration
/// PROMPT the dead shell left open (T1698). A shell with OSC 133 marks its
/// prompt `133;A … 133;B`, and a session that died at its prompt — which is
/// nearly every session — ends the replay still inside that input region. Left
/// open, the divider and every byte the respawned child prints are written as
/// "prompt input", and the first resize that follows (a split settling the
/// pane's width is enough) clears the whole region so the shell can redraw it:
/// the dead prompt, the divider and the fresh banner are blanked together,
/// which is how "--- session restarted ---" went missing. `133;D` ends the dead
/// command, which returns the cursor to plain output and moves nothing.
pub const replay_mode_reset =
    input_mode_reset ++
    "\x1b[?7h" ++ // DECAWM: autowrap back on (its default)
    "\x1b[?25h" ++ // DECTCEM: cursor visible again
    "\x1b[?2026l" ++ // synchronized output: a replay cut mid-frame must not freeze rendering
    "\x1b[0m" ++ // SGR: default text attributes
    semantic_prompt_close;

/// OSC 133;D — "the command is finished". See `replay_mode_reset`.
const semantic_prompt_close = "\x1b]133;D\x1b\\";

/// The marker printed above a relaunched session's fresh output.
///
/// Byte-identical to `agent/session.zig`'s `reboot_divider` by contract (main
/// a7f7476e1): the agent bakes that string into a preloaded ring snapshot, so
/// when it replays scrollback it owns the divider and the client suppresses its
/// own — there is exactly one canonical string either way.
const restart_divider = "\r\n\x1b[2m--- session restarted ---\x1b[0m\r\n";

/// The INPUT-REPORTING modes — the subset of `replay_mode_reset` that is an
/// agreement between the terminal and a **process**, not a description of the
/// picture: "send me mouse reports, in this encoding; tell me about focus; frame
/// my pastes; encode my arrow keys this way; tell me when the theme changes".
///
/// Kept as its own list because two different restores must be able to say
/// "whatever process asked for these is gone": the raw ring replay
/// (`replay_mode_reset`, which adds the display bits above), and the app's own
/// persisted screen snapshot (`Surface.sessionSnapshot`) — a picture of a
/// PREVIOUS app run's grid, which may describe a child that has since been
/// relaunched (see `threadEnter`). A second, drifting copy of this list is
/// exactly how a mode gets missed, which is why there is one.
///
/// Same discipline as its parent: mode state only, nothing that moves the cursor
/// or erases (see the doc above and the structural test). "Mode" here includes
/// the two keyboard-encoding states that are not DEC modes — the kitty keyboard
/// flag stack and modifyOtherKeys — because they are exactly the same kind of
/// agreement: they change what a keypress sends, for the benefit of a program
/// that may no longer be there.
pub const input_mode_reset =
    "\x1b[?9l" ++ // X10 mouse reporting
    "\x1b[?1000l" ++ // normal button-press mouse tracking
    "\x1b[?1002l" ++ // button-event (drag) tracking
    "\x1b[?1003l" ++ // any-event (hover) tracking — the reported spam
    "\x1b[?1004l" ++ // focus in/out reporting
    "\x1b[?1005l" ++ // UTF-8 mouse encoding
    "\x1b[?1006l" ++ // SGR mouse encoding
    "\x1b[?1015l" ++ // urxvt mouse encoding
    "\x1b[?1016l" ++ // SGR-pixel mouse encoding
    "\x1b[?2004l" ++ // bracketed paste
    "\x1b[?2031l" ++ // color-scheme change reports (DSR on light/dark switch)
    "\x1b[?2048l" ++ // in-band size reports (DSR on every resize)
    "\x1b[?1l" ++ // DECCKM: normal (not application) cursor keys
    "\x1b>" ++ // DECKPNM: normal (not application) keypad
    // Kitty keyboard protocol: pop the WHOLE flag stack (a pop count past the
    // stack depth clears it). Claude Code pushes `CSI > 1 u`/`CSI > 5 u`; left
    // pushed, the terminal encodes Ctrl-C, Escape and every modified key as
    // `CSI … u`, which a plain shell does not understand — Ctrl-C stops working.
    "\x1b[<99u" ++
    // xterm modifyOtherKeys back to off (`CSI > 4 m`): Claude Code sets
    // `CSI > 4 ; 2 m`, with the same effect on Ctrl/Alt chords.
    "\x1b[>4m";

/// A single `OPEN.env` key/value pair. Re-exported so surface-construction code
/// (`Surface.zig`) can build the forwarded env list without importing the wire
/// protocol module directly.
pub const EnvPair = protocol.Open.EnvPair;

/// Initialize the remote backend state. Like `Exec.init`, this does NOT touch the
/// wire — it only records what `threadEnter` will need. It does NOT open/attach a
/// channel (that happens on the IO thread in `threadEnter`).
pub fn init(alloc: Allocator, cfg: Config) !Remote {
    var arena = std.heap.ArenaAllocator.init(alloc);
    errdefer arena.deinit();
    const aa = arena.allocator();

    const session_id = if (cfg.session_id) |s| try aa.dupe(u8, s) else null;
    const command = if (cfg.command) |c| try aa.dupe(u8, c) else null;
    const working_directory = if (cfg.working_directory) |w| try aa.dupe(u8, w) else null;
    const shell = if (cfg.shell) |s| try aa.dupe(u8, s) else null;
    const term = try aa.dupe(u8, cfg.term);
    const restore_snapshot = if (cfg.restore_snapshot) |s| try aa.dupe(u8, s) else null;

    // Dupe the forwarded env allowlist (keys and values) into our arena so it
    // is stable for the backend's lifetime (the caller only lends it).
    const env = try aa.alloc(protocol.Open.EnvPair, cfg.env.len);
    for (cfg.env, 0..) |pair, i| env[i] = .{
        .key = try aa.dupe(u8, pair.key),
        .value = try aa.dupe(u8, pair.value),
    };

    // Dupe the explicit shell argv (if any) into our arena, element by element,
    // so it is stable for the backend's lifetime (the caller only lends it).
    const argv: ?[]const []const u8 = if (cfg.argv) |src| argv: {
        const dst = try aa.alloc([]const u8, src.len);
        for (src, 0..) |a, i| dst[i] = try aa.dupe(u8, a);
        break :argv dst;
    } else null;

    // Same for the command's keep-alive invocation (T468).
    const command_argv: ?[]const []const u8 = if (cfg.command_argv) |src| argv: {
        const dst = try aa.alloc([]const u8, src.len);
        for (src, 0..) |a, i| dst[i] = try aa.dupe(u8, a);
        break :argv dst;
    } else null;

    return .{
        .conn = cfg.conn,
        .session_id = session_id,
        .command = command,
        .working_directory = working_directory,
        .shell = shell,
        .term = term,
        .env = env,
        .argv = argv,
        .command_argv = command_argv,
        .pinned = cfg.pinned,
        .local = cfg.local,
        .relaunch_policy = cfg.relaunch_policy,
        .restore_snapshot = restore_snapshot,
        .size_pending = cfg.size_pending,
        // The offset is only meaningful WITH a snapshot: attaching at offset>0
        // without painting the prior content would leave the screen blank above
        // the gap-fill. No snapshot ⇒ offset 0 ⇒ full-ring replay.
        .attach_offset = if (restore_snapshot != null) cfg.restore_offset else 0,
        .pane_banner_restored = cfg.pane_banner_restored,
        .session_restored_elsewhere = cfg.session_restored_elsewhere,
        .arena = arena,
    };
}

/// The absolute agent-stream byte offset applied to the terminal so far (WP-D3):
/// the offset we attached at plus everything drained since. Persisted on quit
/// so the next re-attach replays only the gap. Lock-free.
pub fn appliedOffset(self: *const Remote) u64 {
    return self.attach_offset + self.applied_bytes.load(.monotonic);
}

pub fn deinit(self: *Remote) void {
    self.arena.deinit();
    self.* = undefined;
}

/// Abort any blocking work this backend may be doing on its IO thread so that
/// thread can be joined promptly. Called by `Surface.deinit` on the GUI thread
/// BEFORE it joins the IO thread (mirroring how Exec signals its read thread's
/// quit pipe before the join).
///
/// The one blocking wait a remote pane's IO thread can be parked in is a
/// session-establishing RPC (`threadEnter`'s OPEN/ATTACH). On a link that died
/// silently (e.g. a WSS transport that will never deliver another byte — the
/// readers see no error, so nothing fails the parked slot) that wait runs the
/// full RPC timeout; joining through it beachballs the GUI thread, and during
/// reconnect churn (a fresh doomed ATTACH every cycle) it looks permanent.
/// Cancelling is always safe: the surface is being torn down, so the RPC's
/// result could never be used anyway.
///
/// Thread-safe: only touches the atomic canceller and the connection's
/// rpc-slot table (under its own lock). The connection outlives the surface
/// (the GUI retains it until after `ghostty_surface_free` returns).
pub fn shutdown(self: *Remote) void {
    self.canceller.cancel();
    self.conn.cancelRpcsFor(&self.canceller);
}

/// The LIVE agent session id for this backend, or null if no pane is currently
/// resolved (pre-`threadEnter` or post-`threadExit`). Lock-free; safe to call
/// from any thread. The returned slice borrows the pane's `session_id` and is
/// only valid while the pane is alive — callers use it synchronously (e.g. to
/// issue a cwd query) and must not retain it. (§WP4)
pub fn liveSessionId(self: *const Remote) ?[]const u8 {
    const ptr = self.live_session_id.load(.acquire) orelse return null;
    const len = self.live_session_id_len.load(.acquire);
    if (len == 0) return null;
    return ptr[0..len];
}

/// The command this remote pane was OPENed with, or null if it uses the agent's
/// default shell. Immutable after `init` (duped into `arena` and never mutated),
/// so it is safe to read from any thread. The returned slice borrows the
/// backend's arena and is only valid while the backend is alive — callers use it
/// synchronously (e.g. to seed a new window's command) and must not retain it.
/// Used so a new window/tab/split inherits the parent remote frame's command
/// (§WP4): if the parent ran an explicit command we re-run it; if it used the
/// default shell (null) the new frame also uses the default shell.
pub fn remoteCommand(self: *const Remote) ?[]const u8 {
    const cmd = self.command orelse return null;
    if (cmd.len == 0) return null;
    return cmd;
}

/// Render and keep the pane message for an OPEN the agent refused (T469), so
/// `termio.Thread`'s failure paint can show the reason instead of the generic
/// "exhausting a system resource" text. Called on the IO thread, on the way out
/// of a failing `threadEnter`.
fn recordOpenRefusal(self: *Remote, refusal: protocol.RefusalCopy) void {
    const msg = open_failed_notice.format(
        &self.bring_up_notice_buf,
        refusal.reason(),
        refusal.detail(),
    );
    self.bring_up_notice_len = msg.len;
    log.warn(
        "OPEN refused by the agent reason={s} detail={?s}",
        .{ refusal.reason(), refusal.detail() },
    );
}

/// The same, for an `ATTACH_FAILED` the agent sent (T657) — the refusals no
/// `ATTACHED` payload could describe.
fn recordAttachRefusal(self: *Remote, refusal: protocol.RefusalCopy) void {
    const msg = attach_failed_notice.format(
        &self.bring_up_notice_buf,
        refusal.reason(),
        refusal.detail(),
    );
    self.bring_up_notice_len = msg.len;
    log.warn(
        "ATTACH refused by the agent reason={s} detail={?s}",
        .{ refusal.reason(), refusal.detail() },
    );
}

/// ...and for an ATTACH the agent DID answer, with a status that yields no pane
/// (T657). This is the common case by far — a session the agent no longer has,
/// or one whose process ended for good — and it needs no capability at all,
/// because the status has ridden `ATTACHED`
/// since long before there was a frame to refuse on. Before this the answer
/// reached the pane as a bare `error.RemoteAttachFailed` and the generic paint
/// blamed the system for "exhausting a system resource".
fn recordAttachFailure(self: *Remote, outcome: *const connection.AttachOutcome) void {
    const r = attach_failed_notice.reasonForStatus(
        @tagName(outcome.status),
        outcome.attached_elsewhere,
    );
    // The detail names the machine-readable state behind the sentence, so a bug
    // report carries what the log line would have.
    var detail_buf: [attach_failed_notice.max_detail_len]u8 = undefined;
    const detail = std.fmt.bufPrint(&detail_buf, "status={s} relaunchable={} attached_elsewhere={}", .{
        @tagName(outcome.status),
        outcome.relaunchable,
        outcome.attached_elsewhere,
    }) catch null;
    const msg = attach_failed_notice.format(&self.bring_up_notice_buf, r, detail);
    self.bring_up_notice_len = msg.len;
}

/// Which bring-up RPC a transport failure interrupted (T3252).
const BringUpPhase = enum { attach, open };

/// T3252: an OPEN/ATTACH that got NO answer — the link closed while it was
/// parked (`ConnectionClosed`/`BrokenPipe`) or the agent stayed silent past the
/// RPC bound (`Timeout`). Paint a message that names that, instead of the
/// generic "error starting IO thread ... exhausting a system resource" text a
/// user met after relaunching, and log the facts a field report needs to tell
/// a dying agent from a busy one: the session, the agent build the link
/// handshook with, the link state at failure, and how long we waited.
///
/// Any other error is left alone (a refusal already recorded its own notice;
/// `Cancelled` is a teardown nobody sees). Called on the IO thread on the way
/// out of a failing `threadEnter`, like the other `record*` helpers.
fn recordTransportFailure(
    self: *Remote,
    phase: BringUpPhase,
    session_id: ?[]const u8,
    err: anyerror,
    started_ms: i64,
) void {
    const r = attach_failed_notice.reasonForTransport(@errorName(err)) orelse return;
    const waited_ms = std.time.milliTimestamp() - started_ms;
    const link = self.conn.state();
    const build = self.conn.peerBuildVersion();
    log.warn(
        "bring-up {s} got no answer err={s} session={s} local={} link={s} agent_build={s} waited_ms={d}",
        .{
            @tagName(phase),
            @errorName(err),
            session_id orelse "(new)",
            self.local,
            @tagName(link),
            if (build) |b| @as([]const u8, b) else "unknown",
            waited_ms,
        },
    );
    var detail_buf: [attach_failed_notice.max_detail_len]u8 = undefined;
    const detail = std.fmt.bufPrint(&detail_buf, "{s} err={s} link={s} waited={d}ms", .{
        @tagName(phase),
        @errorName(err),
        @tagName(link),
        waited_ms,
    }) catch null;
    const msg = switch (phase) {
        .attach => attach_failed_notice.format(&self.bring_up_notice_buf, r, detail),
        .open => open_failed_notice.format(&self.bring_up_notice_buf, r, detail),
    };
    self.bring_up_notice_len = msg.len;
}

/// The message to paint instead of the generic IO-thread failure text, or null
/// when this pane's bring-up failed for a reason we have nothing better to say
/// about (a timeout, a dead link, an agent too old to answer a refusal).
pub fn bringUpNotice(self: *const Remote) ?[]const u8 {
    if (self.bring_up_notice_len == 0) return null;
    return self.bring_up_notice_buf[0..self.bring_up_notice_len];
}

/// The pty flavour of the child on the far end, or null while unknown (see the
/// field). Read by `Termio` through `backend.childPtyFlavor` to decide whether
/// this pane's resizes need the scrollback guard (T471).
pub fn childPtyFlavor(self: *const Remote) ?protocol.PtyFlavor {
    return self.child_pty_flavor;
}

/// Initialize the terminal state for this backend (mirrors `Exec.initTerminal`):
/// set the initial pwd if we have a working-directory hint and seed the grid /
/// screen size from the terminal. The pwd is otherwise resolved lazily from the
/// remote child's OSC 7 (§3.3).
pub fn initTerminal(self: *Remote, t: *terminal.Terminal) void {
    if (self.working_directory) |cwd| t.setPwd(cwd) catch |err| {
        log.warn("error setting initial pwd err={}", .{err});
    };

    // Seed our grid/screen size from the terminal. This can't fail because we
    // haven't opened a channel yet (null `td`), so `resize` only records the
    // sizes; `threadEnter` sends them in `OPEN`.
    self.resize(null, .{
        .columns = t.cols,
        .rows = t.rows,
    }, .{
        .width = t.width_px,
        .height = t.height_px,
    }) catch unreachable;
}

pub fn threadEnter(
    self: *Remote,
    alloc: Allocator,
    io: *termio.Termio,
    td: *termio.Termio.ThreadData,
) !void {
    // Flip the flag, THEN wake anyone waiting on a bring-up (T3024): the IPC
    // listener holding a +new-window/+split reply re-checks on this bump
    // instead of polling the GUI thread every 15 ms.
    defer {
        self.bringup_settled.store(true, .release);
        bringup_signal.bump();
    }

    // Set true when the pane below came back via RELAUNCH (a dead-but-relaunchable
    // session respawned across an agent restart) rather than a live attach/open —
    // used after bring-up to print a "session restarted" divider (T12c).
    var did_relaunch = false;
    // Set when the pane's persisted session was a dead tombstone and the
    // `.restore` policy (T230) opened a FRESH session instead of respawning the
    // recorded command. Holds the command we refused to re-run (arena-owned, so
    // it outlives the ATTACH outcome), or null when the agent recorded none /
    // is too old to report one. Drives the notice printed after bring-up.
    var notice_command: ?[]const u8 = null;
    var did_notify = false;
    // Which sentence the notice says (T1687). Only the restored-elsewhere OPEN
    // below changes it.
    var notice_reason: session_notice.Reason = .agent_restarted;
    // True when the AGENT is new enough to splice `RelaunchPolicy.streamNotice()`
    // into the replay stream itself. When it is, the client injects nothing of its
    // own; when it isn't (older agent), the client injects the same bytes after
    // the drain, which works but races the respawned child.
    //
    // Read INSIDE the relaunch branch rather than here: the negotiated set is only
    // certainly resolved once an RPC has round-tripped (`child_pty_flavor` above
    // says the same thing about the same handshake), and reading it too early
    // would answer "old agent" against a new one and silently pick the racy path.
    var agent_owns_notice = false;
    // Set true when the agent ALREADY replayed pre-restart scrollback + the restart
    // divider from a ring disk snapshot (§5.4, T13) — the client then suppresses its
    // own snapshot-less divider so there is exactly one marker.
    var relaunch_replayed = false;
    // The width/height the replayed scrollback was drawn at (0 = unknown). Used to
    // replay at that width and reflow to the live pane so in-place prompt redraws
    // don't smear (§5.4). Only meaningful with `relaunch_replayed`.
    var replay_cols: u16 = 0;
    var replay_rows: u16 = 0;
    // The absolute offset at which the RESPAWNED child's own output starts, i.e.
    // everything the agent queued ahead of it (T1264). 0 = nothing replayed, or an
    // agent too old to say. The boundary the replayed screen is parked at.
    var relaunch_replay_bytes: u64 = 0;
    // Set on a live ATTACH from the agent-reported pre-attach geometry + ring
    // head (T106): the raw ring replay is geometry-bound VT, so we replay at
    // the geometry it was drawn at and reflow to the live grid once the drain
    // has applied everything up to `attach_snapshot_at`. 0 = unknown/older
    // agent → keep today's live-width replay.
    var attach_replay_rows: u16 = 0;
    var attach_replay_cols: u16 = 0;
    var attach_snapshot_at: u64 = 0;
    // The session's REAL working directory as the AGENT reports it (T166).
    // `initTerminal` could only seed the pwd from what the app already knew —
    // on a restore that is the config-resolved default (e.g. $HOME), not where
    // the re-attached session actually lives — so `+list --json` answered the
    // default for every restored pane while `+sessions --json` had the truth.
    // Every attach-family reply carries the recorded cwd (ATTACHED alive,
    // ATTACHED dead → restore/rerun/prompt); null means an older agent, and the
    // seeded value stands (degrade, don't fail). Arena-owned.
    var attach_cwd: ?[]const u8 = null;

    // T4373: never ATTACH a session that a live pane on this same connection
    // already shows. The agent re-binds it on its own channel and warns the
    // previous holder only when that holder is another connection (T1506), so
    // taking it from a pane of our own was silent on both sides: the old pane
    // froze and this "new" pane showed a shell that was already running. This
    // pane gets a fresh shell instead, under the same "open in another pane"
    // notice a restore gives a session another pane took (T1687).
    const attach_sid: ?[]const u8 = if (self.session_id) |sid| sid: {
        if (self.conn.hasLivePaneFor(sid)) {
            log.warn(
                "attach: session={s} is already live in another pane on this connection; " ++
                    "opening a fresh shell instead of taking it (T4373)",
                .{sid},
            );
            self.session_restored_elsewhere = true;
            break :sid null;
        }
        break :sid sid;
    } else null;

    // Open a new session or attach to an existing one to obtain our pane.
    const pane: *connection.Pane = if (attach_sid) |sid| pane: {
        // ATTACH: re-attach to an existing agent session (§3.3 / §7.3).
        //
        // ATTACH resizes the session's pty to the geometry it carries, so it must
        // carry the pane's REAL size. See `awaitRealSize`.
        if (self.size_pending) self.awaitRealSize(io);
        const rows: u16 = @intCast(@min(self.grid_size.rows, std.math.maxInt(u16)));
        const cols: u16 = @intCast(@min(self.grid_size.columns, std.math.maxInt(u16)));
        // WHICH re-attach this is, at info: the two paths look identical from
        // outside and behave very differently (a delta attach paints our own
        // snapshot and asks for a small gap; a full-ring attach re-parses the
        // agent's whole geometry-bound ring). Without this line the only way to
        // tell them apart on box is to eyeball the pane. `snapshot=` is the
        // decoded VT byte count, so a manifest whose snapshot was dropped or
        // failed to decode reads as `offset=0 snapshot=0`.
        log.info("attach: session={s} offset={d} snapshot={d}", .{
            sid,
            self.attach_offset,
            if (self.restore_snapshot) |s| s.len else 0,
        });
        var attach_refusal: protocol.RefusalCopy = .{};
        const attach_started_ms = std.time.milliTimestamp();
        var outcome = self.conn.attachChannelRefusable(
            sid,
            rows,
            cols,
            // WP-D3: attach at the byte offset our persisted screen snapshot
            // reflects (0 on a legacy/fresh attach) so the agent gap-fills ONLY
            // the bytes produced while we were detached (§7.3) instead of
            // re-parsing its whole retained ring. The snapshot painted below in
            // `threadEnter` supplies everything at/below this offset.
            self.attach_offset,
            false,
            &self.canceller,
            &attach_refusal,
        ) catch |err| {
            // The agent told us it could not answer, and why (T657). Keep the
            // sentence for the failure paint — the error itself carries no
            // payload, and without this the pane would come up blank and blame
            // a timeout for a refusal that took milliseconds.
            if (err == error.AttachRefused) self.recordAttachRefusal(attach_refusal);
            // T3252: no answer at all — the link closed under us or the agent
            // stayed silent. Say THAT in the pane, and log what a field report
            // needs to tell the two apart (which session, which agent build,
            // what the link thought it was, and how long we waited).
            self.recordTransportFailure(.attach, sid, err, attach_started_ms);
            return err;
        };
        // There is no steal retry here any more (T703). §5.3 specified one — a
        // live ATTACH could come back `attached_elsewhere` with no pane, and
        // this is where we re-attached with `force = true` to reclaim it — but
        // no agent has ever refused: an ATTACH on a live session re-binds it to
        // the newest caller, which is precisely what the two paths through here
        // need (the WP-D1 reconnect swap re-attaches the same window, WP-D2
        // restore re-attaches after a relaunch, and in both the previous holder
        // is our OWN superseded connection). The retry could only ever run
        // against a hypothetical agent, and a real refusal will arrive
        // capability-gated with a retry written for it.
        defer outcome.deinit();
        if (outcome.pane) |p| {
            // T739: the two numbers whose disagreement is the whole defect —
            // what we asked to resume from, and where the agent's stream
            // actually ends. For a pane that produced nothing since the manifest
            // was written they must be EQUAL; a `requested` above `head` means
            // we recorded a position the session never reached (which the clamp
            // below then pulls back, skipping whatever sat in between). Logged
            // unconditionally because there is no way to read either number from
            // outside the app, and the pane looks identical whichever way it went.
            //
            // T621: `scrollback=` is the third thing that cannot be read from
            // outside — with it true and `requested=0` the agent sends ONE
            // reflowed repaint carrying this session's history and skips the raw
            // ring entirely, which on the cross-machine paths is the difference
            // between a pane that is usable at once and one that waits for up to
            // a ring's worth of geometry-bound VT to cross a relay.
            log.info("attach: requested={d} head={d} resumed_at={d} repaints={} labeled={} scrollback={}", .{
                self.attach_offset,
                outcome.snapshot_at_offset,
                outcome.resume_offset,
                self.conn.peerRepaintsOnAttach(),
                self.conn.peerLabelsRepaints(),
                self.conn.peerSendsScrollbackOnAttach(),
            });
            attach_replay_rows = outcome.replay_rows;
            attach_replay_cols = outcome.replay_cols;
            attach_snapshot_at = outcome.snapshot_at_offset;
            // T532: the connection clamps a resume point that sits ABOVE the
            // agent's stream head (a session id whose byte stream restarted
            // under it — an agent restart, or a manifest written before one).
            // Rebase our absolute base onto what was actually honored, or every
            // later `appliedOffset()` and the manifest entry written from it
            // stay in that phantom future and the NEXT restore freezes too.
            if (outcome.resume_offset != self.attach_offset) {
                log.warn(
                    "attach: recorded offset {d} is ahead of the agent's stream head {d}; " ++
                        "resuming from the head (the session's stream restarted under this id)",
                    .{ self.attach_offset, outcome.resume_offset },
                );
                self.attach_offset = outcome.resume_offset;
            }
            // Copy out of `outcome` before its `defer deinit()` frees it.
            if (outcome.cwd) |c|
                attach_cwd = self.arena.allocator().dupe(u8, c) catch null;
            break :pane p;
        }

        // No live pane. A DEAD-but-relaunchable tombstone means the AGENT itself
        // restarted (a reboot or an agent upgrade) and materialized this session
        // from its on-disk metadata (§5.4 reboot floor, T12b) — the recorded
        // argv/cwd COULD bring the process back.
        //
        // T230: by default we refuse to. Re-executing a recorded command is
        // unsafe as a default — it was recorded in a world that no longer
        // exists, it may be a build/migration/agent loop that must not run
        // twice, and the user never asked for it again ("We should not ever
        // re-execute the commands which were previously ran"). So `restore` (the
        // default) opens a BRAND-NEW session on a fresh shell, placed in the
        // dead session's recorded working directory — a cwd is not a command; it
        // re-creates no side effects — and prints a notice naming the command it
        // did not run. `rerun` and `prompt` keep the old respawning behavior for
        // anyone who opts back in.
        if (outcome.status == .dead and outcome.relaunchable and
            self.relaunch_policy == .restore)
        {
            // Copy out of `outcome` before its `defer deinit()` frees it. The
            // arena lives as long as this backend, which outlives the notice.
            //
            // Prefer the agent's sampled FOREGROUND command (T429): for a plain
            // shell pane `argv` is null (nobody passed --command), and what the
            // user thinks of as "the previous command" is the program they ran
            // INSIDE the shell — `claude`, not `cmd.exe`. `argv` remains the
            // fallback for panes opened with an explicit command, and an older
            // agent that reports neither keeps today's behavior (no line).
            const aa = self.arena.allocator();
            const label: ?[]const u8 = outcome.fg_cmd orelse outcome.argv;
            notice_command = if (label) |v| aa.dupe(u8, v) catch null else null;
            const cwd: ?[]const u8 = if (outcome.cwd) |c|
                (aa.dupe(u8, c) catch self.working_directory)
            else
                self.working_directory;
            // The fresh shell opens THERE, so that is also the pwd to report
            // (T166) — the initTerminal seed was the restore-path default.
            attach_cwd = cwd;

            // Retire the tombstone. It is pinned against the idle reaper (every
            // persistent local pane is), the manifest is about to point at the
            // NEW session id, and nothing will ever attach to it again — so
            // without this it would sit in the agent's `sessions.json` forever
            // and be re-offered on every subsequent restart.
            //
            // Fire-and-forget on purpose: we are on the pane's IO thread with a
            // user waiting for a prompt, and the answer changes nothing. The
            // bounded-RPC version of this cost 1.5 s per pane on box (measured,
            // and it timed out) for a result we would only have logged. An agent
            // too old to advertise CLOSE_SESSION just keeps the tombstone.
            self.conn.closeSessionNoWait(sid) catch |err| {
                log.info("restore policy: could not retire dead session err={} (harmless)", .{err});
            };

            const open: protocol.Open = .{
                // The whole point: NO command. A fresh interactive shell.
                .command = null,
                .cwd = cwd,
                .shell = self.shell,
                .term = self.term,
                .env = self.env,
                .argv = self.argv,
                .pinned = self.pinned,
                .rows = rows,
                .cols = cols,
                .px_w = @intCast(@min(self.screen_size.width, std.math.maxInt(u16))),
                .px_h = @intCast(@min(self.screen_size.height, std.math.maxInt(u16))),
            };
            var refusal: protocol.RefusalCopy = .{};
            const p = self.conn.openChannelRefusable(open, &self.canceller, &refusal) catch |err| {
                log.warn("restore policy: fresh session open failed err={}", .{err});
                if (err == error.OpenRefused) self.recordOpenRefusal(refusal);
                return error.RemoteAttachFailed;
            };
            did_notify = true;
            log.info(
                "dead relaunchable session NOT re-run (restore policy); opened a fresh shell instead",
                .{},
            );
            break :pane p;
        }

        // `rerun`: RELAUNCH it in place on the SAME channel the dead ATTACHED
        // arrived on and stream fresh output.
        if (outcome.status == .dead and outcome.relaunchable and
            self.relaunch_policy == .rerun)
        {
            // The respawn runs in the RECORDED cwd (the agent's on-disk floor),
            // so report that rather than the restore-path seed (T166).
            if (outcome.cwd) |c|
                attach_cwd = self.arena.allocator().dupe(u8, c) catch null;
            const px_w: u16 = @intCast(@min(self.screen_size.width, std.math.maxInt(u16)));
            const px_h: u16 = @intCast(@min(self.screen_size.height, std.math.maxInt(u16)));
            // The ATTACH above round-tripped, so the handshake has resolved and
            // this answer is the real one (T824).
            agent_owns_notice = self.conn.supportsRelaunchNotice();
            const r = self.conn.relaunchChannelCancellable(
                sid,
                outcome.channel,
                rows,
                cols,
                px_w,
                px_h,
                // Respawn fidelity (wp3): the agent's on-disk record has no
                // env/TERM/argv, so send our live copies — the respawned shell
                // keeps GHOZTTY_PANE_ID & co. and its shell integration. A
                // command pane sends its keep-alive invocation (T468): `rerun`
                // exists to re-run the recorded command, so it should come back
                // the way it was opened, keep-alive included.
                .{
                    .env = self.env,
                    .term = self.term,
                    .argv = self.command_argv orelse self.argv,
                    // T824: undo the VT modes the ring replay re-arms, spliced by
                    // the agent between the replayed scrollback and the re-run
                    // command's first byte. Null against an older agent — the
                    // fallback inject happens after the drain below.
                    .notice = if (agent_owns_notice) self.relaunch_policy.streamNotice() else null,
                },
                &self.canceller,
            ) catch |err| {
                log.warn("relaunch of dead session failed err={}", .{err});
                return error.RemoteAttachFailed;
            };
            if (r.pane) |p| {
                log.info(
                    "relaunched dead session pid={} ok={} found={} replayed={}",
                    .{ r.pid, r.ok, r.found, r.replayed },
                );
                // A relaunch is a FRESH stream from offset 0 (the replay included):
                // the persisted snapshot's offset described the dead one.
                self.attach_offset = 0;
                did_relaunch = true;
                relaunch_replayed = r.replayed;
                replay_cols = r.replay_cols;
                replay_rows = r.replay_rows;
                relaunch_replay_bytes = r.replay_bytes;
                break :pane p;
            }
            log.warn(
                "relaunch did not yield a live pane ok={} found={}",
                .{ r.ok, r.found },
            );
            return error.RemoteAttachFailed;
        }

        // Same dead-but-relaunchable tombstone under the `prompt` policy (T12c2):
        // do NOT respawn the process yet — the user must consent. Bring up a
        // live-but-childless pane on the session's channel (ring pre-registered so
        // the eventual respawn's first DATA is not dropped) and mark it awaiting;
        // `threadEnter` prints a prompt below and `queueWrite` fires the deferred
        // `RELAUNCH` on the first keystroke.
        if (outcome.status == .dead and outcome.relaunchable and
            self.relaunch_policy == .prompt)
        {
            // The eventual keystroke-relaunch runs in the recorded cwd (T166).
            if (outcome.cwd) |c|
                attach_cwd = self.arena.allocator().dupe(u8, c) catch null;
            const p = self.conn.prepareRelaunchPane(sid, outcome.channel) catch |err| {
                log.warn("prepare relaunch pane failed err={}", .{err});
                return error.RemoteAttachFailed;
            };
            // Whatever relaunch the user consents to starts a fresh stream at 0.
            self.attach_offset = 0;
            self.awaiting_relaunch = true;
            log.info("dead relaunchable session under prompt policy; awaiting user keystroke to relaunch", .{});
            break :pane p;
        }

        // .dead(!relaunchable) / .not_found / attached_elsewhere(!force): nothing
        // registered. The caller (4b) decides
        // recovery tier (§7.4); for now this is fatal to the pane bring-up.
        // (`defer outcome.deinit()` frees it once.)
        log.warn(
            "attach did not yield a live pane status={} relaunchable={} attached_elsewhere={}",
            .{ outcome.status, outcome.relaunchable, outcome.attached_elsewhere },
        );
        // ...and SAY it in the pane (T657). The agent answered — it named the
        // state in `ATTACHED.status`, immediately, and has done so on every
        // agent that has ever shipped — but that answer stopped here, at a log
        // line, and the user got the generic "exhausting a system resource"
        // paint. This is the resume path: a reboot, an app upgrade, a session
        // picked from the chooser. It should say which of those went wrong.
        self.recordAttachFailure(&outcome);
        return error.RemoteAttachFailed;
    } else pane: {
        // OPEN-new: start a brand-new remote session (§3.3 open-new). Spawn it at
        // the pane's real size too: a `--command` pane's program (a `/wt`
        // window's Claude Code) otherwise draws its first frame at 49×17 and is
        // resized under it a moment later.
        if (self.size_pending) self.awaitRealSize(io);
        const open: protocol.Open = .{
            .command = self.command,
            .cwd = self.working_directory,
            .shell = self.shell,
            .term = self.term,
            .env = self.env,
            // T468: the apprt's keep-alive invocation when it built one, else
            // the shell-integration rewrite. Never both — a `command` pane gets
            // no integration rewrite (see `Surface.forwarded_argv`).
            .argv = self.command_argv orelse self.argv,
            .pinned = self.pinned,
            .rows = @intCast(@min(self.grid_size.rows, std.math.maxInt(u16))),
            .cols = @intCast(@min(self.grid_size.columns, std.math.maxInt(u16))),
            .px_w = @intCast(@min(self.screen_size.width, std.math.maxInt(u16))),
            .px_h = @intCast(@min(self.screen_size.height, std.math.maxInt(u16))),
        };
        // T752: an OPEN that asked for a directory gets the same two-step the
        // agent-reported ATTACH cwd below gets — terminal pwd AND the apprt's
        // cached copy, the one `+list --json` reports and the one a session
        // layout capture records. `initTerminal` already seeded the terminal
        // half, but nothing told the surface, so the pane's directory was
        // knowable only to whoever asked `core_surface.pwd()` and paid a
        // terminal lock for it. That hole is what made the recorded directory
        // survive exactly ONE restore: the restored pane opened in the right
        // place and then recorded nothing, so the next restore lost it again.
        if (self.working_directory) |cwd| attach_cwd = cwd;
        var refusal: protocol.RefusalCopy = .{};
        const open_started_ms = std.time.milliTimestamp();
        const p = self.conn.openChannelRefusable(open, &self.canceller, &refusal) catch |err| {
            // The agent told us WHY it will not open this pane (T469). Keep the
            // sentence for the failure paint below — the error itself carries no
            // payload, and without this the pane would come up blank and then
            // blame `error.Timeout` for a refusal that took milliseconds.
            if (err == error.OpenRefused) self.recordOpenRefusal(refusal);
            self.recordTransportFailure(.open, null, err, open_started_ms);
            return err;
        };
        // T4373: a fresh pane says which session and shell it got, so a field
        // log can tell "a new shell" from "re-attached to a running one" (the
        // ATTACH path logs `attach: session=`); before this a fresh OPEN left
        // only the ambiguous `attach: applying agent-reported cwd` line.
        log.info("open: fresh session={s} pid={d}", .{ p.session_id, p.pid });
        // T1687: the restore gave this pane's session to another pane (T1684)
        // and this OPEN is the fresh shell it got instead. Every other reason a
        // restored pane comes up on a shell it did not have says so; this one
        // used to be a log line only, so the pane the user expected their work
        // in was silently a different one.
        if (self.session_restored_elsewhere) {
            did_notify = true;
            notice_reason = .restored_elsewhere;
            log.info("restored session is held by another pane; opened a fresh shell and said so", .{});
        }
        break :pane p;
    };
    // On any failure after this point we DETACH the pane (keep-alive teardown,
    // §3.3) so the remote session survives for a later re-attach.
    errdefer self.conn.detachChannel(pane);

    // What kind of pty is on the far end (T471). The agent reports it in its
    // HELLO and this pane's terminal needs it to decide whether a resize must
    // guard the scrollback against the child's repaint. Null from an agent older
    // than T471, which `history_guard.enabledFor` reads as "assume this
    // machine's" — the pre-T471 answer, right for every same-OS pane.
    self.child_pty_flavor = self.conn.peerPtyFlavor();
    log.debug("child pty flavour: {?s}", .{
        if (self.child_pty_flavor) |f| f.toString() else null,
    });

    // Re-assert the winsize now that the pane is live. ATTACH carries only
    // rows/cols (the agent zeroes the pixel geometry), and a forced-reclaim
    // retry above re-applies the same possibly-stale seed — so send one
    // authoritative RESIZE with the full current geometry. Harmless when it
    // matches what ATTACH/OPEN already applied; it guarantees the agent PTY
    // and the client grid agree at bring-up (WP-D2 restore: "big window,
    // small content").
    self.conn.sendResize(
        pane,
        @intCast(@min(self.grid_size.rows, std.math.maxInt(u16))),
        @intCast(@min(self.grid_size.columns, std.math.maxInt(u16))),
        @intCast(@min(self.screen_size.width, std.math.maxInt(u16))),
        @intCast(@min(self.screen_size.height, std.math.maxInt(u16))),
    ) catch |err| log.warn("post-attach RESIZE re-assert failed err={}", .{err});

    // Publish the resolved live session id on the STABLE backend so the GUI thread
    // can read it for an on-demand cwd query (§WP4). `pane.session_id` is stable
    // for the pane's lifetime; we publish the pointer + len with release ordering
    // (the len last so a reader that sees a non-null ptr also sees the right len).
    const sid = pane.session_id;
    if (sid.len > 0) {
        self.live_session_id.store(sid.ptr, .release);
        self.live_session_id_len.store(sid.len, .release);
    }

    // Publish the agent-reported pid/tty for `getProcessInfo` (wp3). All three
    // bring-up paths land here: OPEN-new (OPENED), re-attach (ATTACHED), and
    // auto-relaunch (RELAUNCHED) — each filled `pane.pid`/`pane.tty`.
    self.publishProcessInfo(pane);

    // Apply the working directory this bring-up resolved (T166): the one the
    // agent reported for an ATTACH / relaunch, or the one our own OPEN asked
    // for (T752). Set the terminal's
    // pwd (what `core_surface.pwd()` answers) and tell the surface (what keeps
    // the apprt's cached copy — the one `+list --json` actually reports —
    // from staying frozen on the initTerminal seed). Same two-step shape as
    // the OSC 7 path in `stream_handler.zig`.
    if (attach_cwd) |cwd| {
        log.info("attach: applying agent-reported cwd={s}", .{cwd});
        applyAgentCwd(io, alloc, &self.canceller, cwd);
    }

    // The async handle the demux thread notifies to wake THIS pane's IO thread.
    // It is registered on this thread's xev loop; its callback drains the ring.
    var ring_async = try xev.Async.init();
    errdefer ring_async.deinit();

    // Publish our thread-data backend state FIRST so the waker/callback ctx point
    // at the final, stable location (inside `td.backend.remote`).
    td.backend = .{ .remote = .{
        .conn = self.conn,
        .pane = pane,
        .io = io,
        .ring_async = ring_async,
    } };
    const rd = &td.backend.remote;

    // Point the pane's inbound ring at our async so the demux thread's
    // `Channel.push` wakes this thread. The pane (and its ring) were created with
    // a no-op waker by `openChannel`/`attachChannel`; we swap in ours now, before
    // any drain happens. Safe because the demux thread only ever reads the waker
    // under the channel-table lock during a push, and we have not yet begun
    // draining.
    pane.ring.waker = .{ .ctx = rd, .wakeFn = wakeFromDemux };

    // Arm the async wait: every notify drains the ring on this thread.
    rd.ring_async.wait(
        td.loop,
        &rd.ring_async_c,
        termio.Termio.ThreadData,
        td,
        ringReady,
    );

    // A relaunched session (T12c) streams a FRESH shell. When the agent had a ring
    // disk snapshot (T13) it already replayed pre-restart scrollback + the divider
    // ahead of the fresh output (`relaunch_replayed`), so we print nothing — doing
    // so would double the divider AND land it BEFORE the replayed scrollback (our
    // inject is synchronous; the replay drains async from the channel ring). Only
    // when there was NO snapshot (blank relaunch) do we print the divider ourselves,
    // so the restart is visible rather than looking like a spontaneous new prompt.
    if (did_notify) {
        // T922/D78: FIRST, bring back what the dead session left on screen.
        //
        // The pane is on a brand-new session that shares no byte stream with the
        // snapshot — which is why this used to be skipped — but the user settled
        // what a reboot should feel like in favour of the Mac's answer: "you can
        // read the error, the build output or the last thing your agent said
        // before the reboot took it". The old screen is HISTORY here, not a live
        // frame: it is painted above the notice, and the notice's own fold
        // carries the pair into the scrollback below.
        //
        // Ordering matters and is the whole trick. The notice fold
        // (`session_notice.foldIntoScrollback`, armed below and fired on the last
        // tick before the child's first byte) scrolls by `cursor.y` — everything
        // above the cursor — so painting the restored screen first makes that one
        // move carry the history too, landing it directly above the notice with
        // no blank gap and nothing left on the active screen for the fresh
        // shell's `ESC[H ESC[2J` to erase. That is why this path needs no
        // `restore_park`-style park of its own (T666), and no `park_target`:
        // there is no agent repaint to wait for, because there is no gap-fill —
        // the new session's stream starts at 0.
        if (restore_history.historyToPaint(self.restore_snapshot, self.attach_offset)) |snap| {
            // A snapshot taken inside a full-screen program — on Windows, every
            // Claude Code pane since T1801 — is the program's last frame on the
            // ALTERNATE screen. Painted as it is, it lands on an alternate screen
            // still at the restored pane's placeholder size, which has no
            // scrollback: the frame's top rows scroll away, and leaving the alt
            // screen afterwards discards the rest — the end of the conversation
            // the user asked to keep. So it is turned into plain history first
            // (T1819): the primary screen's rows, then the frame, painted on the
            // primary where the notice fold takes them into the scrollback.
            const size = size: {
                io.renderer_state.mutex.lock();
                defer io.renderer_state.mutex.unlock();
                break :size .{ io.terminal.cols, io.terminal.rows };
            };
            const alt_history = restore_history.altHistory(alloc, snap, size[0], size[1]) catch |err| alt: {
                log.warn("restore policy: could not flatten a full-screen snapshot err={}", .{err});
                break :alt null;
            };
            defer if (alt_history) |h| alloc.free(h);
            @call(.always_inline, termio.Termio.processOutput, .{ io, alt_history orelse snap });

            // The snapshot restores MODES as well as rows (the formatter emits
            // every differing mode), and the program that armed them is gone —
            // the same hazard T824 named on the relaunch path, arriving by a
            // different carrier. Left set, mouse tracking turns every pointer
            // move into typed input at the fresh prompt, and a snapshot that
            // could not be flattened above would leave the new shell running on
            // the alternate screen with no scrollback to scroll. Read the screen
            // back rather than assuming: the alt-screen exit must not fire on a
            // pane that is already on the primary, where it would erase the
            // restored rows.
            const on_alt = alt: {
                io.renderer_state.mutex.lock();
                defer io.renderer_state.mutex.unlock();
                break :alt io.terminal.screens.active_key == .alternate;
            };
            if (on_alt) @call(.always_inline, termio.Termio.processOutput, .{
                io, restore_history.alt_screen_exit,
            });
            @call(.always_inline, termio.Termio.processOutput, .{ io, replay_mode_reset });
            log.info("restore policy: restored {d} bytes of the dead session's screen (full_screen={} alt={})", .{
                snap.len,
                alt_history != null,
                on_alt,
            });
        }

        // T230: this pane's session is gone and we deliberately did not put its
        // command back on a CPU. Say so, name what it was, and leave the user on
        // the fresh prompt below to decide.
        //
        // The in-stream text is written here and folded into the scrollback by
        // the drain, on the last tick before the child's first bytes are parsed
        // (T423). Not here, because bring-up is not finished: the fresh shell is
        // about to hand us conhost's whole screen buffer as absolutely-positioned
        // VT and erase anything left on the active screen (cmd.exe's
        // `ESC[H ESC[2J`, measured), and this pane may still be narrowed by the
        // creation of a split's sibling. Above the viewport is the one region
        // that repaint never reaches — and it is where the user asked for the
        // notice to be: inline, above the shell content, in the console logging.
        // `Termio.holdNoticeAboveLocked` is what keeps it there afterwards.
        var notice_buf: [session_notice.max_len]u8 = undefined;
        const notice = session_notice.formatFor(&notice_buf, notice_reason, notice_command);
        @call(.always_inline, termio.Termio.processOutput, .{ io, notice });
        io.armNoticeFold();

        // The second carrier: on screen without the user having to scroll for
        // it — but ONLY into a banner slot nobody else owns (T422). The user's
        // own banner carries that pane's live state (goal, status, PR links);
        // this sentence is identical in every restored pane, so replacing N
        // distinct banners with N copies of it is strictly negative. When the
        // restore brought a banner back, the notice settles for the scrollback
        // copy T423 made durable.
        if (!self.pane_banner_restored) {
            var banner_buf: [session_notice.max_len]u8 = undefined;
            const banner = session_notice.formatBannerFor(&banner_buf, notice_reason, notice_command);
            @call(.always_inline, termio.Termio.processOutput, .{ io, banner });
        }
    } else if (did_relaunch and !relaunch_replayed) {
        @call(.always_inline, termio.Termio.processOutput, .{ io, restart_divider });
    } else if (self.awaiting_relaunch) {
        // Prompt policy (T12c2): the pane is a dead tombstone with no child. Show
        // an interactive affordance — `queueWrite` respawns it on the first key.
        //
        // Same `Label:` shape as the notice next door, and for the same reason
        // (T424): the user asked for a colon rather than an em dash, and this is
        // the same voice on a sibling path. Keep the two in step.
        const prompt =
            "\r\n\x1b[1mSession ended:\x1b[0m \x1b[2mpress any key to relaunch\x1b[0m\r\n";
        @call(.always_inline, termio.Termio.processOutput, .{ io, prompt });
    }

    // §5.4 smear fix: replay the reboot-scrollback at the width it was CAPTURED
    // at, then reflow to the live pane. The raw byte stream is full of in-place
    // prompt redraws (`\r` + erase-to-end) that only land cleanly at their
    // original width; drained straight into a narrower grid, each redraw wraps and
    // the erase can't reclaim the row it already pushed to scrollback, so the
    // prompts stack (the visible "spam"). Rendered at the capture width every
    // redraw self-erases to one prompt; the trailing reflow re-wraps that single
    // logical line to the live width. Guarded to the relaunch-replayed case with a
    // known capture width that actually differs from the live grid. A current
    // agent sends 0 — it replays a content history that re-wraps at any width —
    // so this only runs for a RAW replay (an older agent, or a history conversion
    // that failed), and it is only exact when the drain right below consumes that
    // whole replay; see the note after the drain.
    const live_cols: u16 = @intCast(@min(self.grid_size.columns, std.math.maxInt(u16)));
    const live_rows: u16 = @intCast(@min(self.grid_size.rows, std.math.maxInt(u16)));
    const reflow_replay = relaunch_replayed and replay_cols != 0 and replay_cols != live_cols;
    if (reflow_replay) io.reflowLocalGrid(replay_cols, live_rows);

    // T106: geometry-faithful ATTACH replay. On a full-ring re-attach
    // (`attach_offset == 0` — the win32 restore path, no persisted snapshot)
    // the agent's raw ring bytes are geometry-bound VT: conhost paints with
    // `ESC[H` re-homes and bottom-row line feeds whose scroll (and thus
    // scrollback) semantics only hold at the geometry they were emitted at.
    // Parsed into a grid with MORE rows, the recorded scrolls never trigger, the
    // replayed content stays on the visible screen, and conhost's post-attach
    // fresh-paint (`ESC[H ESC[2J` + viewport redraw) erases all of it — total
    // scrollback loss (the visible-relaunch bug). So: reflow the local grid to
    // the agent-reported capture geometry first, and have the drain reflow back
    // to the live grid exactly when the replay is fully applied (`applied_bytes`
    // reaches the ring head S carried by ATTACHED). An older agent omits the
    // capture geometry (0) → keep today's live-width replay.
    //
    // T666: this applies to the SNAPSHOT attach path (`attach_offset > 0`) too,
    // and it used to be gated away from it. The gap-fill there is the same raw,
    // geometry-bound ConPTY bytes — only shorter — so at a different live width
    // its in-place redraws overwrite the wrong columns and the pane comes back
    // holding shredded text ("…>SPMKal or external command,MK…C1' is not"). That
    // went unnoticed for as long as the repaint erased it a frame later; parking
    // the screen into scrollback keeps it, so it has to be replayed correctly
    // rather than thrown away. The persisted snapshot is painted AFTER this
    // reflow on purpose: the agent's `replay_*` geometry is the geometry the
    // session had when the app last saved it, which is the geometry that
    // snapshot was captured at, and the reflow back at the boundary re-wraps the
    // restored history and the gap-fill together, in one pass, to the live grid.
    if (!did_relaunch and !did_notify and !self.awaiting_relaunch and
        attach_snapshot_at > 0 and
        attach_replay_cols != 0 and attach_replay_rows != 0 and
        (attach_replay_cols != live_cols or attach_replay_rows != live_rows))
    {
        io.reflowLocalGrid(attach_replay_cols, attach_replay_rows);
        rd.attach_reflow_target = attach_snapshot_at;
    }

    // WP-D3: paint the persisted structured snapshot for an instant, correctly
    // sized frame BEFORE the agent's delta replay lands on top. Applied only on
    // the normal live re-attach path (not a relaunch / awaiting-relaunch, which
    // stream a fresh shell and print their own divider) and only when we
    // attached at a real offset (`attach_offset > 0`), so the snapshot and the
    // agent's `(attach_offset, S]` gap-fill meet exactly with no double-paint.
    // This is our OWN clean VT repaint (palette+modes+styles+cursor+bounded
    // scrollback), NOT the agent's raw in-place-redraw ring, so it reflows to
    // the live width without smearing and parses in well under a frame.
    //
    // `did_notify` (T230) is excluded because it has ALREADY painted the
    // snapshot, up where the notice is written (T922): the pane is running a
    // BRAND-NEW session that shares no byte stream with it, so the old screen
    // goes in as history above the notice rather than as a frame this replay
    // continues — and none of the offset bookkeeping below applies to it, since
    // there is no gap-fill to meet.
    if (!did_relaunch and !did_notify and !self.awaiting_relaunch and self.attach_offset > 0) {
        if (self.restore_snapshot) |snap| {
            if (snap.len > 0) {
                @call(.always_inline, termio.Termio.processOutput, .{ io, snap });

                // …then drop the INPUT-reporting modes it may carry. The
                // snapshot is a picture of the PREVIOUS app run's grid, so its
                // `?1003h` & co. describe whatever program owned the pane back
                // then — and a pane can be ALIVE here while running a completely
                // different child, because an agent restart between the two app
                // runs relaunches every session as a plain login shell. Restoring
                // a dead TUI's mouse tracking onto that shell is the reported
                // spam: `35;106;15M35;103;14M…` typed at the prompt on every
                // pointer move. (This is the belt for snapshots ALREADY on disk;
                // new ones no longer capture these modes at all — see
                // `Surface.sessionSnapshot`, which clears `extra.input_modes`.)
                //
                // Gated on the same capability the park below is, and for the
                // same reason: `grid_snapshot` is what makes this a fix instead
                // of a trade. The agent appends a repaint of the CURRENT screen
                // — modes included — derived continuously from the child's own
                // byte stream, and it lands in the drain just below. So a live
                // TUI gets its real mouse tracking back from the one source that
                // actually knows, and only an agent too old to send one keeps
                // today's behavior (its own dead-mode hazard included) rather
                // than losing a live TUI's mouse.
                if (rd.conn.peerRepaintsOnAttach()) {
                    @call(.always_inline, termio.Termio.processOutput, .{ io, input_mode_reset });
                }

                // T666: the paint we just made sits on the VISIBLE SCREEN, and
                // the next thing the agent sends is a repaint of the session's
                // current viewport that homes to row 1 and erases as it goes
                // (`agent/grid_snapshot.zig`, then ConPTY's own fresh paint
                // behind it). Left where it is, every row of restored history is
                // overwritten — which is why a re-attached pane used to come back
                // holding one screen and nothing above it. Park it into
                // scrollback instead, at the exact offset the repaint starts at
                // so the replay that CONTINUES this screen still lands on it
                // first. Gated on the peer promising that repaint: without one
                // there is nothing coming to fill the viewport we would blank.
                if (rd.conn.peerRepaintsOnAttach()) rd.park_target = attach_snapshot_at;
            }
        }
    }

    // T1264: the relaunch equivalent of the T666 park above. The respawned shell
    // REPAINTS — conhost hands over its whole screen buffer as absolutely-
    // positioned VT — so anything still on the active screen when its first bytes
    // land is overwritten. The replay ends with the restart divider, which put the
    // divider squarely in the line of fire: it survived or vanished according to
    // how the replay happened to sit in the window, which is why the same
    // assertion passed at one geometry and failed at another. Park the replayed
    // screen into SCROLLBACK at the replay's end offset and the repaint lands on
    // blank rows instead. Only where the child actually repaints (conhost), and
    // only when something was replayed — a blank relaunch has nothing to protect.
    if (did_relaunch and relaunch_replay_bytes > 0 and
        history_guard.enabledFor(self.child_pty_flavor))
    {
        rd.park_target = relaunch_replay_bytes;
    }

    // T532, the WRITER half. A relaunch, a restore-policy fresh shell, and a
    // prompt-deferred relaunch all begin a NEW byte stream at 0 — `Connection`
    // arms their panes with `discard_below = 0` for exactly that reason. Our
    // absolute base has to follow, or `appliedOffset()` keeps counting from the
    // DEAD stream's offset and the manifest written from it records a resume
    // point into a stream that no longer exists. That is how a 43 MB offset
    // against a minutes-old agent came to be recorded on 2026-08-06; the clamp
    // in `attachChannel` is the reader's defence against such a record, and
    // this is what stops one being written. Placed after the three blocks above
    // that read `attach_offset` (each already excludes these paths) and before
    // the first drain, which is the first thing to advance `applied_bytes`.
    if (did_relaunch or did_notify or self.awaiting_relaunch) self.attach_offset = 0;

    // A post-attach boundary can be satisfied before a single byte arrives: when
    // the resume point was clamped to the agent's head there is no gap to fill,
    // so the repaint is ALL that is coming. Settle it here rather than leaving
    // the park (and any reflow) waiting on a chunk with nothing below the
    // boundary in it — the drain's own check only runs once it has bytes.
    if (rd.attach_reflow_target > 0 or rd.park_target > 0) {
        if (self.appliedOffset() >= @max(rd.attach_reflow_target, rd.park_target)) {
            finishAttachBoundary(rd);
        }
    }

    // Drain once immediately in case DATA landed in the ring between registration
    // and arming the wait (the agent may stream a snapshot right after OPENED).
    drainRing(td);

    // Reflow the just-replayed scrollback back to the live width. Leaves the grid
    // at `self.size.grid()` so later real resizes stay consistent. Fresh child
    // output (produced at the live width — the authoritative RESIZE above set the
    // agent pty) then continues to land at the live width.
    if (reflow_replay) io.reflowLocalGrid(live_cols, live_rows);

    // T824, the OLD-AGENT fallback. The replayed reboot-scrollback has now landed
    // IN FULL: the agent queues every replay DATA frame ahead of `RELAUNCHED` on
    // the same channel, and the demux thread pushes them into the ring in order
    // before it wakes the waiter this `threadEnter` was parked on — so the drain
    // above saw all of them. Which makes this the first point at which we can undo
    // what the replay did to the terminal's MODE state; injected before the drain,
    // the replay's own `ESC[?1003h` would just turn mouse tracking back on.
    //
    // Only when the agent could NOT do it for us. A new agent splices the same
    // bytes into the stream (`RelaunchPolicy.streamNotice`), which is strictly better:
    // this inject still races the RESPAWNED child, so a `rerun` TUI that has
    // already re-enabled mouse tracking can have it switched back off here.
    //
    // Deliberately NOT done on the ordinary alive re-attach path, nor on the
    // `restore` policy. On the live re-attach the child is still running and
    // still OWNS these modes — a live TUI that enabled mouse tracking would stop
    // receiving events the moment we reset it. `restore` is excluded for the
    // opposite reason: since T922 it does paint a dead screen, so it does have
    // modes to undo, but it emits the same reset ITSELF at the point it paints,
    // with no respawned child to race.
    if (did_relaunch and relaunch_replayed and !agent_owns_notice) {
        const reset = self.relaunch_policy.streamNotice();
        if (reset.len > 0) {
            @call(.always_inline, termio.Termio.processOutput, .{ io, reset });
        }
    }
}

/// Wait (bounded) for the GUI to report this surface's real size, and adopt it
/// as the bring-up geometry.
///
/// A surface is constructed at a placeholder size (800×600 px in the embedded
/// apprt: 49×17 cells) and the IO thread starts before the view is laid out, so
/// `threadEnter` used to OPEN/ATTACH — and send its "authoritative" RESIZE — at
/// 49×17, with the real size following a moment later. For a new pane that
/// means its program starts at the wrong size; for a re-attach it is worse: the agent applies it to a LIVE program's pty, so on every app
/// restart or update each pane's program got a SIGWINCH to 49×17 and then
/// another back. Claude Code re-renders on each: a 49-column copy of its screen
/// lands in the scrollback (the "content laid out at the wrong width"), followed
/// by a full-width one (duplicated text). Measured: thousands of `RESIZE 17×49`
/// in one agent log, and the user's own ring snapshots recorded at 49×17.
///
/// `Termio.size_reported` says the GUI has laid the view out; the size itself is
/// in `Termio.pending_resize` (the latest-wins slot the GUI thread fills), which
/// we only PEEK — the IO loop applies it normally right after bring-up, which
/// then matches what the agent already has. (Construction ALSO queues a resize,
/// at the placeholder, which is why the pending slot alone proves nothing.) A
/// view that is never laid out (hidden) costs the bound and proceeds as before.
fn awaitRealSize(self: *Remote, io: *termio.Termio) void {
    const deadline_ns: u64 = 1500 * std.time.ns_per_ms;
    var timer = std.time.Timer.start() catch return;
    while (timer.read() < deadline_ns) {
        if (self.canceller.isCancelled()) return;
        if (io.size_reported.load(.acquire)) {
            // The resize the report queued (or, if the real size happens to
            // equal the placeholder, the one construction queued — the same).
            if (io.peekPendingResize()) |size| {
                self.grid_size = size.grid();
                self.screen_size = size.screen;
                // Our own grid too: everything bring-up paints (the restore
                // snapshot, the agent's replay and repaint) carries absolute
                // cursor positions for THIS size.
                io.adoptSizeLocal(size);
            }
            return;
        }
        std.Thread.sleep(2 * std.time.ns_per_ms);
    }
    log.info("re-attach: no real surface size within the wait; attaching at the placeholder", .{});
}

pub fn threadExit(self: *Remote, td: *termio.Termio.ThreadData) void {
    assert(td.backend == .remote);
    const rd = &td.backend.remote;

    // §3.4 teardown order (use-after-free guard): this IS the consumer thread, and
    // by the time `threadExit` runs the xev loop has stopped, so no further
    // `drainRing`/`ringReady` will run — the consumer has stopped draining. We may
    // now DETACH or CLOSE, which deregisters the channel under the connection's
    // table lock (after which no in-flight demux `pushTo` can touch the ring) and
    // frees the ring + pane. DETACH (the default) keeps the remote session alive
    // for a later re-attach; CLOSE (user closed the pane/window — see
    // `close_on_exit`) terminates the child and frees the agent session.
    // Un-publish the live session id BEFORE the pane (and its `session_id`
    // backing) is freed, so the GUI thread never reads a dangling slice. Clear
    // the len first, then the ptr (mirror of the publish order).
    self.live_session_id_len.store(0, .release);
    self.live_session_id.store(null, .release);

    if (self.close_on_exit.load(.acquire)) {
        self.conn.closeChannel(rd.pane);
    } else {
        self.conn.detachChannel(rd.pane);
    }
    rd.pane = undefined;
}

pub fn focusGained(
    self: *Remote,
    td: *termio.Termio.ThreadData,
    focused: bool,
) !void {
    _ = self;
    _ = td;
    _ = focused;
    // §3.3: focus is "forwarded as DATA if enabled". The local terminal already
    // emits the focus-event escape (DECSET 1004) as normal output through
    // `queueWrite` when the remote child enables it, so there is nothing
    // backend-specific to forward here for the common path.
    // TODO(wp3): explicit focus-tracking forwarding if/when the agent opts in.
}

/// Resize the remote pane. Mirrors `Exec.resize`, which forwards the new geometry
/// to the local pty via `TIOCSWINSZ`; here we forward it to the agent's remote pty
/// via a `RESIZE` control frame.
///
/// `td` is null ONLY for the `initTerminal` seed call (before any channel exists):
/// then we just record the size, which `threadEnter` sends in `OPEN`. For every
/// live resize the IO thread passes its `ThreadData` (which owns the pane handle),
/// and we send the wire `RESIZE` so the remote shell is told its new window size
/// and repaints. Without this, a surface that starts at 0x0 (the GUI: the Cocoa
/// SurfaceView lays out AFTER `ghostty_surface_new`) would OPEN a 0x0 remote pty
/// and the resize that follows would never reach the agent — the remote shell
/// stays 0x0 and never paints, so the window renders BLANK (WP4 bug).
pub fn resize(
    self: *Remote,
    td: ?*termio.Termio.ThreadData,
    grid_size: renderer.GridSize,
    screen_size: renderer.ScreenSize,
) !void {
    self.grid_size = grid_size;
    self.screen_size = screen_size;

    // No channel yet (the `initTerminal` seed): just record; `OPEN` carries it.
    const td_live = td orelse return;
    assert(td_live.backend == .remote);
    const rd = &td_live.backend.remote;
    // T1506: a pane whose session another window took must not resize it under
    // that window (the agent drops it anyway; this keeps it off the wire).
    if (rd.taken) return;
    log.debug("RESIZE send rows={} cols={} ch={x}", .{
        grid_size.rows, grid_size.columns, rd.pane.id,
    });
    rd.conn.sendResize(
        rd.pane,
        @intCast(@min(grid_size.rows, std.math.maxInt(u16))),
        @intCast(@min(grid_size.columns, std.math.maxInt(u16))),
        @intCast(@min(screen_size.width, std.math.maxInt(u16))),
        @intCast(@min(screen_size.height, std.math.maxInt(u16))),
    ) catch |err| log.warn("error sending RESIZE err={}", .{err});
}

pub fn queueWrite(
    self: *Remote,
    alloc: Allocator,
    td: *termio.Termio.ThreadData,
    data: []const u8,
    linefeed: bool,
) !void {
    _ = alloc;
    assert(td.backend == .remote);
    const rd = &td.backend.remote;

    // If the agent reported the session exited we stop sending input. Same for
    // a session another window took (T1506): it is somebody else's shell now.
    if (rd.exited or rd.taken) return;

    // Prompt policy (T12c2): a dead-but-relaunchable pane is showing the
    // "press any key to relaunch" affordance. The first keystroke consents to the
    // respawn — fire the deferred RELAUNCH and swallow the triggering byte(s) (there
    // is no child yet to receive them). An empty write (e.g. a focus report) is
    // ignored so it does not spuriously relaunch.
    if (self.awaiting_relaunch) {
        if (data.len == 0) return;
        self.performAwaitedRelaunch(td);
        return;
    }

    if (!linefeed) {
        // Fast path: enqueue the bytes as a single DATA frame (§3.4). The pane
        // owns its outbound byte offset; the connection's MPSC writer owns the
        // socket.
        try rd.conn.writeInput(rd.pane, data);
        return;
    }

    // Slow path: translate bare `\r` into `\r\n` (matches Exec's linefeed mode)
    // before framing. We chunk through a small stack buffer to bound the temp.
    var buf: [1024]u8 = undefined;
    var i: usize = 0;
    while (i < data.len) {
        var buf_i: usize = 0;
        while (i < data.len and buf_i < buf.len - 1) {
            const ch = data[i];
            i += 1;
            if (ch != '\r') {
                buf[buf_i] = ch;
                buf_i += 1;
                continue;
            }
            buf[buf_i] = '\r';
            buf[buf_i + 1] = '\n';
            buf_i += 2;
        }
        try rd.conn.writeInput(rd.pane, buf[0..buf_i]);
    }
}

/// Fire the deferred `RELAUNCH` for a `.prompt`-policy pane once the user consents
/// with a keystroke (T12c2). Runs on the IO thread (from `queueWrite`), which parks
/// on the RPC exactly like `threadEnter`'s `.rerun` relaunch — `shutdown` cancels the
/// canceller so a doomed relaunch under teardown wakes immediately. On success the
/// pane's child is live and streaming on its already-armed ring; we print the
/// "restarted" divider above the fresh output. On failure the pane stays childless
/// and we print a note (the pane still tears down cleanly on threadExit).
fn performAwaitedRelaunch(self: *Remote, td: *termio.Termio.ThreadData) void {
    assert(td.backend == .remote);
    const rd = &td.backend.remote;

    // Clear the flag first so a second keystroke racing in cannot double-fire.
    self.awaiting_relaunch = false;
    const replay_from = self.awaiting_relaunch_from;
    self.awaiting_relaunch_from = null;

    const rows: u16 = @intCast(@min(self.grid_size.rows, std.math.maxInt(u16)));
    const cols: u16 = @intCast(@min(self.grid_size.columns, std.math.maxInt(u16)));
    const px_w: u16 = @intCast(@min(self.screen_size.width, std.math.maxInt(u16)));
    const px_h: u16 = @intCast(@min(self.screen_size.height, std.math.maxInt(u16)));

    // The pane has been up since `threadEnter`, so the handshake has long since
    // resolved. No local fallback here, unlike `threadEnter`: the replay arrives
    // asynchronously AFTER this call returns and there is no point at which we
    // know it has all landed, so an inject would as likely be overwritten by the
    // replay as apply to it. Against an old agent the `prompt` policy keeps
    // today's behavior (modes stay as the replay left them) rather than a reset
    // that lands in an arbitrary place.
    const agent_owns_notice = rd.conn.supportsRelaunchNotice();
    const res = rd.conn.sendRelaunchOnPane(
        rd.pane,
        rows,
        cols,
        px_w,
        px_h,
        // Respawn fidelity (wp3): same live env/TERM/argv as the rerun path.
        .{
            .env = self.env,
            .term = self.term,
            .argv = self.command_argv orelse self.argv,
            // T824: same replay mode reset as the rerun path, and for the same
            // reason — the agent replays this tombstone's ring here too.
            .notice = if (agent_owns_notice) self.relaunch_policy.streamNotice() else null,
            // A pane waiting in place after its host died (T1793) already shows
            // the session's history; only an agent that sent it `EXIT{lost}` —
            // which therefore honors this — ever puts it here.
            .replay_from = replay_from,
        },
        &self.canceller,
    ) catch |err| {
        log.warn("awaited relaunch failed err={}", .{err});
        const note = "\r\n\x1b[2m--- relaunch failed ---\x1b[0m\r\n";
        @call(.always_inline, termio.Termio.processOutput, .{ rd.io, note });
        return;
    };
    if (!res.ok) {
        log.warn("awaited relaunch not ok found={}", .{res.found});
        const note = "\r\n\x1b[2m--- relaunch failed (session no longer available) ---\x1b[0m\r\n";
        @call(.always_inline, termio.Termio.processOutput, .{ rd.io, note });
        return;
    }

    log.info("relaunched dead session on keystroke pid={}", .{res.pid});
    // The respawned child has a fresh pid + pty; re-publish for `getProcessInfo`
    // (`sendRelaunchOnPane` updated the pane's pid/tty on ok).
    self.publishProcessInfo(rd.pane);
    // Same contract as `threadEnter`'s `did_relaunch and !relaunch_replayed`
    // (T1264): whenever the agent replayed the dead session's scrollback it has
    // spliced the divider into that stream itself, in the one place it belongs —
    // between the old output and the respawned child's first byte. Ours is
    // synchronous and the replay drains async below, so an unconditional inject
    // here lands ABOVE the scrollback it is supposed to close off, and doubles the
    // marker once the agent bakes one in. Keep it for the blank relaunch, where
    // there is nothing to replay and the restart would otherwise look like a
    // spontaneous new prompt.
    if (!res.replayed) {
        @call(.always_inline, termio.Termio.processOutput, .{ rd.io, restart_divider });
    }

    // T1264: the same park `threadEnter` arms on the rerun path, for the same
    // reason — the respawned shell repaints over whatever is on the active screen,
    // and the divider is the last thing on it. With a replay in flight the park
    // has to wait for its end offset; with nothing to replay the child's repaint
    // is the very next thing that can arrive, so park now, synchronously, while
    // the tombstone prompt and the divider we just wrote are still the screen.
    if (history_guard.enabledFor(self.child_pty_flavor)) {
        if (res.replay_bytes > 0) {
            rd.park_target = res.replay_bytes;
        } else {
            parkRestoredScreen(rd.io);
        }
    }

    // The respawned session's DATA arrives on the ring (armed since threadEnter);
    // drain once immediately in case it landed while we were parked on the RPC (the
    // async notify is coalesced, so ringReady will also run, but this is prompt).
    drainRing(td);

    // Same post-replay mode reset as `threadEnter`: consenting to a relaunch also
    // replays the dead session's raw byte stream, which re-enables whatever modes
    // (mouse tracking above all) the dead program had on. See `replay_mode_reset`.
    // Only ours to inject when the agent didn't splice it into the stream itself.
    if (res.replayed and !agent_owns_notice) {
        @call(.always_inline, termio.Termio.processOutput, .{ rd.io, replay_mode_reset });
    }
}

/// The session's HOST died while this pane was showing it (T1793): the agent
/// kept it as an interrupted tombstone and said so with `EXIT{lost}`. Before
/// this the pane got an ordinary EXIT and closed, exactly as if the program had
/// finished - the user's work vanished and nothing said why.
///
/// Instead the pane stays, and gets what a re-attached interrupted pane gets,
/// by the same `session-relaunch` policy:
///   * `restore` (default): the dead program's screen is kept as history, the
///     "Session interrupted" notice is written above a FRESH shell (never the
///     recorded command), and the sticky banner repeats it;
///   * `rerun`: the recorded command is respawned under a restart divider;
///   * `prompt`: the pane waits for a keystroke, as on re-attach.
/// Every respawn is IN PLACE on the same channel, replaying from where this pane
/// already stands, so nothing on screen arrives twice.
///
/// Returns false when the respawn could not be made — the caller then closes the
/// pane the way it always did, which is the honest fallback for a pane with no
/// child behind it. Runs on the IO thread, in the drain, after the dead
/// program's final output has rendered.
fn respawnLostInPlace(self: *Remote, td: *termio.Termio.ThreadData, ch: *inbound_ring.Channel) bool {
    assert(td.backend == .remote);
    const rd = &td.backend.remote;
    const io = rd.io;

    var cmd_buf: [inbound_ring.Channel.max_lost_command_len]u8 = undefined;
    const command: ?[]const u8 = if (ch.lostCommand()) |c| blk: {
        @memcpy(cmd_buf[0..c.len], c);
        break :blk cmd_buf[0..c.len];
    } else null;
    // Where this pane stands in the session's stream: everything before it is
    // already on screen. Read before anything local is painted (local paints do
    // not advance it, but the order makes that irrelevant).
    const replay_from = self.appliedOffset();
    const runtime_ms = ch.runtime_ms;
    // The exit belonged to the dead child; re-arm for the respawned one's.
    ch.clearExit();
    log.warn("the session's host died under this pane; respawning in place policy={s} at={d}", .{
        @tagName(self.relaunch_policy),
        replay_from,
    });

    // The dead program's screen becomes history, its modes are undone.
    paintLostScreen(io, td.alloc);

    switch (self.relaunch_policy) {
        .prompt => {
            const prompt =
                "\r\n\x1b[1mSession ended:\x1b[0m \x1b[2mpress any key to relaunch\x1b[0m\r\n";
            @call(.always_inline, termio.Termio.processOutput, .{ io, prompt });
            self.awaiting_relaunch_from = replay_from;
            self.awaiting_relaunch = true;
            return true;
        },
        .rerun => @call(.always_inline, termio.Termio.processOutput, .{ io, restart_divider }),
        .restore => {
            var notice_buf: [session_notice.max_len]u8 = undefined;
            @call(.always_inline, termio.Termio.processOutput, .{
                io, session_notice.formatFor(&notice_buf, .host_lost, command),
            });
            io.armNoticeFold();
            if (!self.pane_banner_restored) {
                var banner_buf: [session_notice.max_len]u8 = undefined;
                @call(.always_inline, termio.Termio.processOutput, .{
                    io, session_notice.formatBannerFor(&banner_buf, .host_lost, command),
                });
            }
        },
    }

    const fresh = self.relaunch_policy == .restore;
    const res = rd.conn.sendRelaunchOnPane(
        rd.pane,
        @intCast(@min(self.grid_size.rows, std.math.maxInt(u16))),
        @intCast(@min(self.grid_size.columns, std.math.maxInt(u16))),
        @intCast(@min(self.screen_size.width, std.math.maxInt(u16))),
        @intCast(@min(self.screen_size.height, std.math.maxInt(u16))),
        .{
            .env = self.env,
            .term = self.term,
            // A fresh shell gets the shell-integration rewrite and never the
            // keep-alive invocation, which carries the command it must not re-run.
            .argv = if (fresh) self.argv else (self.command_argv orelse self.argv),
            .fresh_shell = fresh,
            .replay_from = replay_from,
        },
        &self.canceller,
    ) catch |err| {
        log.warn("in-place respawn after a lost host failed err={}", .{err});
        ch.signalExit(1, runtime_ms);
        return false;
    };
    if (!res.ok) {
        log.warn("in-place respawn after a lost host not ok found={}", .{res.found});
        // Put the exit back so the caller closes the pane as it always did.
        ch.signalExit(1, runtime_ms);
        return false;
    }
    log.info("respawned in place after a lost host pid={}", .{res.pid});
    self.publishProcessInfo(rd.pane);

    // T3328: under `restore` the pane now runs a fresh shell, not the command it
    // was opened with, so that shell's `exit` must close it like any shell's
    // rather than hold it for the command's `wait-after-command`. The mailbox
    // is FIFO, so this lands before the new shell's own `child_exited`. Same
    // timed retries as that push: never a forever park on the GUI's mailbox.
    if (fresh) {
        while (td.surface_mailbox.push(.child_is_shell, .{ .ns = 10 * std.time.ns_per_ms }) == 0) {
            if (io.closing.load(.acquire)) break;
        }
    }

    // The notice fold (restore) moves the old screen into the scrollback on the
    // shell's first byte. The divider (rerun) has no fold, so park the screen
    // now, as `performAwaitedRelaunch` does, before the shell's repaint erases it.
    if (!fresh and history_guard.enabledFor(self.child_pty_flavor)) parkRestoredScreen(io);
    return true;
}

/// Turn whatever a dead program left on screen into history (T1793): a
/// full-screen program's last frame is copied onto the primary screen, where it
/// can scroll away instead of vanishing with the alternate screen, and the modes
/// it armed are undone so the fresh prompt reads keys and the pointer normally.
fn paintLostScreen(io: *termio.Termio, gpa: Allocator) void {
    const frame: ?[]u8 = frame: {
        io.renderer_state.mutex.lock();
        defer io.renderer_state.mutex.unlock();
        break :frame restore_history.liveAltFrame(gpa, &io.terminal) catch |err| {
            log.warn("could not keep the dead program's full-screen frame err={}", .{err});
            break :frame null;
        };
    };
    defer if (frame) |f| gpa.free(f);
    const on_alt = alt: {
        io.renderer_state.mutex.lock();
        defer io.renderer_state.mutex.unlock();
        break :alt io.terminal.screens.active_key == .alternate;
    };
    if (on_alt) @call(.always_inline, termio.Termio.processOutput, .{ io, restore_history.alt_screen_exit });
    if (frame) |f| {
        @call(.always_inline, termio.Termio.processOutput, .{ io, "\x1b[0m\r\n" });
        @call(.always_inline, termio.Termio.processOutput, .{ io, f });
    }
    @call(.always_inline, termio.Termio.processOutput, .{ io, replay_mode_reset });
}

pub fn childExitedAbnormally(
    self: *Remote,
    gpa: Allocator,
    t: *terminal.Terminal,
    exit_code: u32,
    runtime_ms: u64,
) !void {
    _ = self;
    _ = gpa;
    _ = t;
    // §3.3: overlay from an `EXIT{code}`. The remote has no local `subprocess.args`
    // to render a command line into the overlay text, so increment 4a logs the
    // exit; the exit-diagnostics overlay text is wired when the agent surfaces the
    // remote command (a later increment).
    // TODO(wp3): render the remote command + a richer overlay from agent metadata.
    log.warn(
        "remote child exited abnormally code={} runtime={}ms",
        .{ exit_code, runtime_ms },
    );
}

pub fn getProcessInfo(self: *Remote, comptime info: ProcessInfo) ?ProcessInfo.Type(info) {
    // §3.3: cached agent metadata or null (wp3). The metadata is published by
    // the IO thread from `OPENED`/`ATTACHED`/`RELAUNCHED` replies (see
    // `publishProcessInfo`); an older agent never reports it and every caller
    // handles the null. Callable from any thread (the GUI reads it for the IPC
    // `+list` pid/tty fields).
    return switch (info) {
        // Prefer the LIVE foreground pid the agent samples via `tcgetpgrp`
        // (pushed as `META{foreground_pid}` on change — full Exec parity);
        // fall back to the child pid when the agent has not reported one
        // (older agent, Windows ConPTY, or a fresh shell where they are the
        // same process anyway).
        .foreground_pid => pid: {
            const fg = self.fg_pid.load(.acquire);
            if (fg > 0) break :pid @intCast(fg);
            const pid = self.child_pid.load(.acquire);
            if (pid <= 0) break :pid null;
            break :pid @intCast(pid);
        },
        .tty_name => tty: {
            const ptr = self.tty_name_ptr.load(.acquire) orelse break :tty null;
            break :tty std.mem.sliceTo(ptr, 0);
        },
    };
}

/// Whether anything is running under this pane's shell, as the owning agent last
/// reported it (T356) — the cross-machine answer to the question
/// `ProcessTree.hasDescendants` answers locally.
///
/// Null means UNKNOWN and callers must treat it as "cannot skip the
/// confirmation": the agent is older than `capability.session_busy`, or has not
/// sampled this session yet, or — the case worth naming — the LINK IS NOT UP. A
/// value pushed before a disconnect describes a machine we have since stopped
/// hearing from, and its staleness is unbounded; a job could have started on the
/// far side at any point since. So a connection that is not connected reports
/// null rather than its last-known answer.
///
/// Callable from any thread (the GUI reads it in the close path).
pub fn shellHasDescendants(self: *Remote) ?bool {
    if (self.conn.state() != .connected) return null;
    return switch (@as(
        inbound_ring.Channel.BusyState,
        @enumFromInt(self.busy_state.load(.acquire)),
    )) {
        .unknown => null,
        .idle => false,
        .busy => true,
    };
}

/// Publish the pane's agent-reported pid/tty for `getProcessInfo` (wp3). Runs on
/// the IO thread (`threadEnter`, and again after an in-place relaunch replaces
/// the child). The tty is duped into `arena` so previously-published pointers
/// remain valid for racing readers; only LOCAL-agent connections publish it (a
/// cross-machine tty names a remote device and could false-match local
/// `+list --tty` lookups — see `Config.local`).
fn publishProcessInfo(self: *Remote, pane: *const connection.Pane) void {
    if (pane.pid > 0) self.child_pid.store(pane.pid, .release);

    // A (re)published pane means a fresh child or a fresh viewer binding: any
    // previously-cached live foreground pid is stale (the agent re-pushes the
    // current one within a tick of the rebind — `bindLocked` resets its sampler
    // baseline). Until then the child pid above is the correct fallback.
    self.fg_pid.store(0, .release);
    // Likewise the busy answer (T356): a fresh child or a fresh viewer binding
    // makes the previous answer meaningless, and `bindLocked` clears the agent's
    // own record so the current one is re-pushed within a tick. Until then the
    // pane is UNKNOWN, i.e. its close confirms — the safe direction.
    self.busy_state.store(
        @intFromEnum(inbound_ring.Channel.BusyState.unknown),
        .release,
    );

    if (!self.local) return;
    const tty = pane.tty orelse return;
    if (tty.len == 0) return;
    const copy = self.arena.allocator().dupeZ(u8, tty) catch return;
    self.tty_name_ptr.store(copy.ptr, .release);
}

// -----------------------------------------------------------------------------
// Inbound ring drain path (the read side, §3.4)
// -----------------------------------------------------------------------------

/// Waker callback invoked by the connection's demux thread after it pushes DATA
/// into this pane's ring (`inbound_ring.Channel.push`). It MUST be cheap and
/// non-blocking — it only notifies our async handle, which schedules `ringReady`
/// to run on THIS pane's IO thread. `ctx` is the `ThreadData.remote` for this
/// pane (a stable pointer for the thread's life).
/// Make `cwd` the pane's working directory: the terminal's pwd (what
/// `core_surface.pwd()` answers) and the surface's cached copy (what
/// `+list --json` and session-layout capture actually read). Same two-step
/// shape as the OSC 7 path in `stream_handler.zig`. Used for the directory an
/// ATTACH / relaunch / OPEN resolved (T166, T752) and for every later move the
/// agent pushes as `META{cwd}` (T1583). Runs on the pane's IO thread.
fn applyAgentCwd(
    io: *termio.Termio,
    alloc: Allocator,
    canceller: *const connection.RpcCanceller,
    cwd: []const u8,
) void {
    {
        io.renderer_state.mutex.lock();
        defer io.renderer_state.mutex.unlock();
        io.terminal.setPwd(cwd) catch |err| {
            log.warn("agent cwd: error setting terminal pwd err={}", .{err});
        };
    }
    const req = apprt.surface.Message.WriteReq.init(alloc, cwd) catch |err| {
        log.warn("agent cwd: error creating pwd_change req err={}", .{err});
        return;
    };
    const msg: apprt.surface.Message = .{ .pwd_change = req };
    if (io.surface_mailbox.push(msg, .{ .instant = {} }) != 0) return;
    // The surface mailbox is the SHARED app mailbox, drained only by the GUI
    // thread — which during a restore rebuild is busy building the other
    // windows, so at bring-up it is routinely full (measured: 2 of 3 restored
    // panes dropped here). Timed retries until it lands — unless this surface
    // is being torn down (`shutdown` cancels before deinit joins this thread),
    // in which case nobody cares, drop it. Mirrors
    // `stream_handler.surfaceMessageWriter`.
    while (io.surface_mailbox.push(msg, .{ .ns = 10 * std.time.ns_per_ms }) == 0) {
        if (canceller.isCancelled() or io.closing.load(.acquire)) {
            req.deinit();
            return;
        }
    }
}

fn wakeFromDemux(ctx: *anyopaque) void {
    const rd: *ThreadData = @ptrCast(@alignCast(ctx));
    rd.ring_async.notify() catch |err|
        log.warn("error notifying ring async err={}", .{err});
}

/// Everything that happens at the post-attach boundary, in the order it has to
/// happen in: reflow back to the live grid FIRST, so the park then scrolls the
/// restored history at the geometry the user is actually looking at rather than
/// at the replay geometry it was reconstructed under. Either half may be
/// inactive; both clear themselves.
fn finishAttachBoundary(rd: *ThreadData) void {
    if (rd.attach_reflow_target > 0) finishAttachReflow(rd);
    if (rd.park_target > 0) {
        parkRestoredScreen(rd.io);
        rd.park_target = 0;
    }
}

/// T106: the attach replay is fully applied — reflow the local grid from the
/// capture geometry back to the CURRENT live grid (read fresh from the backend,
/// so a user resize that raced the replay wins) and disarm. The authoritative
/// post-attach RESIZE already re-asserted the pty geometry in `threadEnter`, so
/// conhost's repaint of the final viewport follows in the stream and now parses
/// at the matching grid.
fn finishAttachReflow(rd: *ThreadData) void {
    rd.attach_reflow_target = 0;
    const remote = &rd.io.backend.remote;
    const cols: u16 = @intCast(@min(remote.grid_size.columns, std.math.maxInt(u16)));
    const rows: u16 = @intCast(@min(remote.grid_size.rows, std.math.maxInt(u16)));
    rd.io.reflowLocalGrid(cols, rows);
}

/// The most bytes handed to the parser in ONE `processOutputTracked` call, and
/// therefore the most work done in one hold of the pane's renderer mutex (T111).
///
/// The GUI thread takes that same mutex for ordinary interactive work — reading
/// a pane's pwd/title for `+list`, input, focus, resize — so the mutex hold time
/// here IS the GUI's worst-case stall. Local Exec never had to think about this:
/// its reader parses whatever one ConPTY `ReadFile` returned, which the OS hands
/// out in ~4 KiB pieces, so its holds are naturally short. (Since T3060/T3062
/// the ConPTY pipe is 64 KiB and Exec coalesces a flood toward 16 KiB per
/// parse; the slice here was not re-tuned to match.) The agent path
/// interposes a 256 KiB inbound ring that COALESCES the stream, so an unsliced
/// drain fed the parser 16 KiB at a time — 4x Exec's granularity, measured at
/// ~330 ms of held-lock parsing per chunk under a storm, which stalled `+list`
/// for 0.3–3.3 s (vs 0.1–0.6 s on Exec under the identical storm).
///
/// Slicing at Exec's natural granularity restores parity: same total parse work,
/// same byte order, just released and re-taken often enough that a GUI waiter
/// gets in. Note this is the OPPOSITE of T62, which BATCHED Exec's tiny writes
/// up to this size — both fixes converge on "one lock cycle per ~4 KiB", from
/// opposite directions.
const max_parse_slice = 4 * 1024;

/// Feed `bytes` to the terminal in `max_parse_slice` pieces, so no single
/// renderer-mutex hold covers more than that. The parser is a streaming state
/// machine and `applied_bytes` advances per slice under the same lock, so the
/// split is invisible to both the terminal and any snapshot reader (WP-D3):
/// slicing only makes the (grid, offset) pair advance in finer steps.
fn feedSliced(rd: *ThreadData, bytes: []const u8) void {
    feed_telemetry.bytes(bytes.len);
    feedSlices(bytes, LiveFeed{ .rd = rd });
    feed_telemetry.report();
}

/// The loop of `feedSliced`, generic over what "feed a slice" and "between
/// lock cycles" do so the yield's reachability is unit tested (T3068).
///
/// `ctx.afterSlice()` runs after EVERY slice, the last one included. It used to
/// run only while `it.rest.len > 0`, i.e. between two slices of the SAME call —
/// and `drainRing` hands this at most `slice_bytes_max` per call, never over
/// `max_parse_slice`, so there never was a second slice and the handoff never
/// ran on any agent-backed pane: every `lockPriority` site was a plain lock
/// (PA-C15). The next lock after the last slice is the next ring pop's parse, a
/// re-lock with nothing but a pop and a memcpy in between, which is exactly the
/// lost-race shape the handoff exists for.
fn feedSlices(bytes: []const u8, ctx: anytype) void {
    var it: SliceIter = .{ .rest = bytes };
    while (it.next()) |slice| {
        ctx.feed(slice);
        ctx.afterSlice();
    }
}

const LiveFeed = struct {
    rd: *ThreadData,

    fn feed(self: LiveFeed, slice: []const u8) void {
        const rd = self.rd;
        const parse_start = feed_telemetry.now();
        // T1460: when telemetry is on, take the twin that reports its own
        // mutex acquire time, so `parse_ms_per_s` is split into the wait and
        // the work rather than being a number nobody can act on. When it is
        // off this is the original call, unchanged — see the twin's comment
        // for why that matters on this particular mutex.
        if (feed_telemetry.timing()) |t| {
            @call(.always_inline, termio.Termio.processOutputTrackedTimed, .{
                rd.io, slice, &rd.io.backend.remote.applied_bytes, t,
            });
        } else {
            @call(.always_inline, termio.Termio.processOutputTracked, .{
                rd.io, slice, &rd.io.backend.remote.applied_bytes,
            });
        }
        feed_telemetry.parsed(parse_start);
    }

    fn afterSlice(self: LiveFeed) void {
        // T111b/T114/T115: bounding the HOLD (above) is not enough on its own,
        // because nothing bounds how often we re-take it. `processOutputTracked`
        // self-locks and unlocks, and the next iteration re-locks after
        // nothing but a slice-pointer bump — so a GUI thread parked on this
        // same mutex loses race after race rather than one long race. Zig's
        // Mutex is a futex and promises no fairness; Exec never hit this
        // because it has PeekNamedPipe/ReadFile syscalls between its unlock
        // and next lock, which IS the window a parked waiter needs.
        //
        // T111b tried a bare `std.Thread.yield()` here and it was not enough:
        // `SwitchToThread` only yields to a thread already runnable on the
        // SAME processor, so it is a hint, not a handoff — a `+read` still
        // spiked to ~11.9 s and the RENDERER thread (which takes this same
        // mutex once per frame, and is where it notices a stop request) was
        // measured waiting 65392 ms, blocking `+close` for 33 s in its join.
        // So the waiter now announces itself (`lockPriority`) and we keep the
        // mutex UNLOCKED until it is in — a real handoff, bounded so a stream
        // of waiters cannot starve the drain in turn.
        //
        // T3068: gated on a waiter actually being announced, so the
        // uncontended cost per slice is one atomic load. (The bare
        // `SwitchToThread` the uncontended branch of the handoff makes was
        // unreachable here since the drain went to 1 KiB pops; running it per
        // KiB now would be ~512 syscalls a wake for nobody.)
        const state = self.rd.io.renderer_state;
        if (state.hasPriorityWaiters()) {
            const yield_start = feed_telemetry.now();
            state.yieldToPriorityWaiters();
            feed_telemetry.yielded(yield_start);
        }
    }
};

/// Env-gated telemetry (GHOZTTY_PERF) for the AGENT data path, added by T1458.
///
/// `Exec.zig` has logged `reads_per_s`/`kb_per_s` for the local-ConPTY reader
/// for a long time, and every measurement of "is the terminal keeping up?"
/// leaned on it. But a pane whose PTY is held by `ghoztty-agent` never enters
/// that loop at all, so on the build we ship the busiest path in the program
/// had no throughput number whatsoever: a capture of a 9-second storm came back
/// with `reads_per_s NO SAMPLES` and nothing to put in its place.
///
/// The two clocks here are the ones the comments above are arguments about, and
/// neither had ever been read. `parse_ms_per_s` is time spent inside the parser
/// under the renderer mutex; `yield_ms_per_s` is time spent handing that mutex
/// to a priority waiter between slices - the T111b handoff, which is bounded by
/// construction but whose actual cost per second of stream was never measured.
/// Together with the renderer's `fps`/`swap_avg_us` they say which thread the
/// second went to.
///
/// T1460 split `parse_ms_per_s` in two. It brackets a call that SELF-LOCKS the
/// renderer mutex, so the ~500 ms/s it reported was lock wait PLUS parse and
/// could not say which — and the two have opposite fixes (starve the drain less
/// vs parse faster). `lock_ms_per_s` and `work_ms_per_s` are those halves; the
/// old number stays on the line as their sum, because a partition you cannot
/// check against a total is just two more numbers.
///
/// Threadlocal, like every other counter in this family: one pane, one thread.
const feed_telemetry = struct {
    threadlocal var enabled: ?bool = null;
    threadlocal var window_start: ?std.time.Instant = null;
    threadlocal var total_bytes: u64 = 0;
    threadlocal var total_slices: u64 = 0;
    threadlocal var total_feeds: u64 = 0;
    threadlocal var parse_ns: u64 = 0;
    threadlocal var yield_ns: u64 = 0;
    threadlocal var lock_split: termio.Termio.TrackedTiming = .{};

    fn isOn() bool {
        return enabled orelse on: {
            const on = std.process.hasNonEmptyEnvVarConstant("GHOZTTY_PERF");
            enabled = on;
            break :on on;
        };
    }

    fn now() ?std.time.Instant {
        if (!isOn()) return null;
        return std.time.Instant.now() catch null;
    }

    /// The accumulator to hand `processOutputTrackedTimed`, or null when
    /// telemetry is off — which is also the signal to call the untimed
    /// original instead.
    fn timing() ?*termio.Termio.TrackedTiming {
        if (!isOn()) return null;
        return &lock_split;
    }

    fn bytes(n: usize) void {
        if (!isOn()) return;
        total_bytes += n;
        total_feeds += 1;
    }

    fn parsed(start: ?std.time.Instant) void {
        const s = start orelse return;
        total_slices += 1;
        const end = std.time.Instant.now() catch return;
        parse_ns += end.since(s);
    }

    fn yielded(start: ?std.time.Instant) void {
        const s = start orelse return;
        const end = std.time.Instant.now() catch return;
        yield_ns += end.since(s);
    }

    fn report() void {
        if (!isOn()) return;
        const tick = std.time.Instant.now() catch return;
        const start = window_start orelse {
            window_start = tick;
            return;
        };
        const elapsed = tick.since(start);
        if (elapsed < std.time.ns_per_s) return;
        log.info(
            "perf agent_feed kb_per_s={d} slices_per_s={d} feeds_per_s={d} " ++
                "parse_ms_per_s={d} lock_ms_per_s={d} work_ms_per_s={d} yield_ms_per_s={d}",
            .{
                (total_bytes * std.time.ns_per_s / @max(elapsed, 1)) / 1024,
                total_slices * std.time.ns_per_s / @max(elapsed, 1),
                total_feeds * std.time.ns_per_s / @max(elapsed, 1),
                msPerSecond(parse_ns, elapsed),
                msPerSecond(lock_split.lock_ns, elapsed),
                msPerSecond(lock_split.work_ns, elapsed),
                msPerSecond(yield_ns, elapsed),
            },
        );
        window_start = tick;
        total_bytes = 0;
        total_slices = 0;
        total_feeds = 0;
        parse_ns = 0;
        yield_ns = 0;
        lock_split = .{};
    }
};

/// Scale a nanosecond total accumulated over `elapsed_ns` into milliseconds per
/// wall-clock second — the unit every duration on the `perf agent_feed` line is
/// in, so 500 reads as "half of every second went here".
///
/// Split out and unit tested (T1460) because the report line now carries a
/// PARTITION — `lock_ms_per_s` + `work_ms_per_s` should reconstruct
/// `parse_ms_per_s` — and that claim only holds if all four go through the same
/// scaling. It is also the one piece of the telemetry that can be checked
/// without a live pane: the counters themselves are threadlocal and only mean
/// anything on an io thread with an agent-held ConPTY behind it.
fn msPerSecond(total_ns: u64, elapsed_ns: u64) u64 {
    return (total_ns * std.time.ns_per_s / @max(elapsed_ns, 1)) / std.time.ns_per_ms;
}

/// The pure half of `feedSliced`: hands out the input in `max_parse_slice`
/// pieces, in order, covering every byte exactly once. Split out so the
/// boundary arithmetic — which must not drop, duplicate, or reorder a byte of
/// terminal output — is unit tested without a live pane.
const SliceIter = struct {
    rest: []const u8,

    fn next(self: *SliceIter) ?[]const u8 {
        if (self.rest.len == 0) return null;
        const n = @min(self.rest.len, max_parse_slice);
        defer self.rest = self.rest[n..];
        return self.rest[0..n];
    }
};

/// xev callback: the demux thread woke us because bytes landed in the ring. Drain
/// the whole ring and feed `processOutput` on this thread (the same call Exec's
/// `ReadThread` makes, self-locking the renderer mutex). Re-arm to keep waiting.
fn ringReady(
    td_: ?*termio.Termio.ThreadData,
    _: *xev.Loop,
    _: *xev.Completion,
    r: xev.Async.WaitError!void,
) xev.CallbackAction {
    _ = r catch |err| {
        log.warn("error in ring async wait err={}", .{err});
        return .rearm;
    };
    const td = td_ orelse return .rearm;
    drainRing(td);
    return .rearm;
}

/// T666: push the pane's current screen into SCROLLBACK, leaving a blank
/// viewport for the repaint that is about to land on it.
///
/// Called on the pane's IO thread with a restored WP-D3 screen (plus whatever
/// replay continued it) sitting on the visible rows. See `restore_park.zig` for
/// why a repaint would otherwise destroy all of it.
///
/// Two things are deliberately NOT parked. The ALTERNATE screen has no
/// scrollback at all, so line feeds there discard rows instead of saving them —
/// and an alt-screen session's repaint re-enters alt and redraws the whole frame
/// anyway, so there is nothing to protect. And a screen whose geometry reads as
/// zero rows is left alone rather than guessed at.
fn parkRestoredScreen(io: *termio.Termio) void {
    var cup_buf: [restore_park.cup_max_len]u8 = undefined;

    // Read the geometry the paint actually produced. One short hold, on the same
    // mutex `processOutput` takes, so nothing else is mid-parse underneath us.
    io.renderer_state.mutex.lock();
    const on_primary = io.terminal.screens.active_key == .primary;
    const rows = io.terminal.rows;
    const cursor_y = io.terminal.screens.active.cursor.y;
    io.renderer_state.mutex.unlock();

    if (!on_primary) return;
    const p = restore_park.plan(&cup_buf, rows, cursor_y) orelse return;

    @call(.always_inline, termio.Termio.processOutput, .{ io, p.cup });

    // One line feed per occupied row, streamed from a fixed buffer: the count is
    // bounded only by the pane's height, which is not a size to put on the stack.
    var feeds: [64]u8 = @splat('\n');
    var left: usize = p.newlines;
    while (left > 0) {
        const n = @min(left, feeds.len);
        @call(.always_inline, termio.Termio.processOutput, .{ io, feeds[0..n] });
        left -= n;
    }
}

/// `GHOZTTY_RESUME_COUNT_BYTES=1` puts the pre-T739 accounting back: the applied
/// offset is once again "every byte we fed the parser", repaints included.
///
/// A seam rather than a comment because T739's whole claim is the ABSENCE of
/// something — no offset past the agent's head, no clamp warning — and an
/// absence is evidence only when the same harness can be made to see it present.
/// Nothing else changes, so a red arm names this rule and not the weather.
/// Unset in every real launch; read once per pane on its IO thread.
fn countBytesSeam() bool {
    // Atomic tri-state (0 unknown / 1 on / 2 off): every pane has its own IO
    // thread, and they all compute the same answer, but "the same answer" is
    // still a data race if it goes through a plain global.
    const S = struct {
        var cached: std.atomic.Value(u8) = .init(0);
    };
    switch (S.cached.load(.monotonic)) {
        1 => return true,
        2 => return false,
        else => {},
    }
    var buf: [8]u8 = undefined;
    var fba = std.heap.FixedBufferAllocator.init(&buf);
    const on = if (std.process.getEnvVarOwned(fba.allocator(), "GHOZTTY_RESUME_COUNT_BYTES")) |v|
        v.len > 0 and !std.mem.eql(u8, v, "0")
    else |err|
        // A value longer than the buffer is still a value: anything but "not
        // set" means the seam is on, so an over-long "1 " cannot read as off.
        err == error.OutOfMemory;
    if (on) log.warn("T739 seam: GHOZTTY_RESUME_COUNT_BYTES — counting repaint bytes as stream position", .{});
    S.cached.store(if (on) 1 else 2, .monotonic);
    return on;
}

/// T739: take the connection's absolute stream position as OUR applied position,
/// having just proved (an empty pop after reading it) that every byte behind it
/// is parsed.
///
/// This is what keeps the persisted resume point off the end of the agent's
/// stream. `applied_bytes` counts every byte fed to the parser, and two of the
/// things the agent sends on ATTACH are not stream bytes at all — its
/// scrollback-lost marker and its grid-snapshot repaint — so counting them put
/// the recorded offset past the agent's head by exactly the repaint's size on
/// EVERY re-attach. The next attach was then clamped back to the head (T532) and
/// whatever real output sat between the two was never replayed. The connection
/// derives its position from the frames' own anchors and the `data_repaint`
/// framing, so it is right where counting cannot be.
///
/// A position BELOW our base is not this stream's (a relaunch resets
/// `attach_offset` to 0 while a stale value could still be in flight), and is
/// ignored rather than rebased onto — the offset must never walk backwards into
/// history the pane has already shown.
///
/// Taken under the renderer mutex so a WP-D3 snapshot reader keeps seeing a
/// consistent (grid, offset) pair, exactly as `processOutputTracked` does.
fn adoptStreamPos(rd: *ThreadData, pos: u64) void {
    if (countBytesSeam()) return;
    const remote = &rd.io.backend.remote;
    if (pos < remote.attach_offset) return;
    // The only thing that makes these differ is bytes we were fed that are not
    // the session's stream, so a line here names the repaint the agent injected
    // and the size of the error it would have been. A busy pane used to correct
    // in +/- pairs too — the second chattiest line on the Cloud PC (T1956) —
    // from adopting a position one frame behind what it had parsed; the caller
    // now refuses an unsettled position (T1999), so a correction is the repaint
    // again. Still, the 1st, 2nd, 4th, 8th... per pane stay at info, with the
    // running count; the rest go to debug.
    const before = remote.appliedOffset();
    if (before != pos) {
        remote.offset_corrections +|= 1;
        const n = remote.offset_corrections;
        const delta = @as(i64, @intCast(before)) - @as(i64, @intCast(pos));
        if (logCorrection(n)) log.info(
            "resume offset corrected: counted={d} stream={d} (delta {d}) n={d}",
            .{ before, pos, delta, n },
        ) else log.debug(
            "resume offset corrected: counted={d} stream={d} (delta {d}) n={d}",
            .{ before, pos, delta, n },
        );
    }
    rd.io.renderer_state.mutex.lock();
    defer rd.io.renderer_state.mutex.unlock();
    remote.applied_bytes.store(pos - remote.attach_offset, .monotonic);
}

/// Whether the `n`th (1-based) offset correction on a pane is logged at info
/// (T1956): powers of two, so the first one is always there, a pane that keeps
/// correcting still says so, and a million corrections cost twenty lines.
fn logCorrection(n: u32) bool {
    return n != 0 and std.math.isPowerOfTwo(n);
}

test "logCorrection: first, then powers of two only" {
    try std.testing.expect(!logCorrection(0));
    try std.testing.expect(logCorrection(1));
    try std.testing.expect(logCorrection(2));
    try std.testing.expect(!logCorrection(3));
    try std.testing.expect(logCorrection(4));
    try std.testing.expect(!logCorrection(5));
    try std.testing.expect(!logCorrection(1000));
    try std.testing.expect(logCorrection(1024));
    var info: u32 = 0;
    var i: u32 = 1;
    while (i <= 1_000_000) : (i += 1) {
        if (logCorrection(i)) info += 1;
    }
    try std.testing.expectEqual(@as(u32, 20), info);
    // Saturated, the counter stays quiet rather than wrapping back to 1.
    try std.testing.expect(!logCorrection(std.math.maxInt(u32)));
}

/// How much `drainRing` parses between mailbox-pressure checks at the start of
/// every wake. Small enough that one slice of real program output cannot fill
/// half the 64-slot mailbox (Claude Code emits at most a handful of messages per
/// KiB); the per-slice cost is one renderer-mutex lock cycle.
const slice_bytes = 1024;

/// The largest slice `drainRing` grows to (T3228). One slice is one lock cycle,
/// so at a fixed 1 KiB a 2 MB re-attach replay was ~2,048 cycles; at this cap it
/// is ~512. It is `max_parse_slice` on purpose: `feedSliced` would cut anything
/// bigger into pieces of that size anyway, so a larger pop would not lengthen
/// any hold, and keeping them equal keeps one pop = one lock cycle = one
/// pressure check.
const slice_bytes_max = max_parse_slice;

/// The byte budget of one wake. It used to be implied by the chunk count
/// (512 chunks of 1 KiB); with the slice growing, the chunk count alone would
/// let a wake run to 2 MB before the loop got its mailbox drain back.
const max_bytes_per_wake = 512 * 1024;

/// The next drain slice size, from the mailbox occupancy before and after the
/// slice just parsed (T3228). Grow (double, up to `slice_bytes_max`) only when
/// the slice posted so few messages that a slice twice its size, posting twice
/// as many, would still leave the queue under half full - the line
/// `underPressure` yields at. Otherwise drop straight back to `slice_bytes`, so
/// a burst of queries or `?2026h` is met at the size that was already proven
/// safe for it. The queue only grows during a drain (this thread is its only
/// consumer), so `after - before` is at least what the slice itself posted.
fn nextDrainSlice(cur: usize, before: usize, after: usize, capacity: usize) usize {
    const added = after -| before;
    if (after + 2 * added < capacity / 2) return @min(cur * 2, slice_bytes_max);
    return slice_bytes;
}

/// Drain the pane's inbound ring fully into the terminal. Called on the pane's IO
/// thread (from `ringReady` or once eagerly in `threadEnter`). For each chunk:
///   1. pop from the ring (SPSC consumer side),
///   2. `processOutput` (parses + renders, self-locks the renderer mutex),
///   3. on the paused→flowing low-water edge, emit `FLOW{resume}` so the agent
///      resumes draining that session's PTY (§3.4 consumer-side flow control).
fn drainRing(td: *termio.Termio.ThreadData) void {
    assert(td.backend == .remote);
    const rd = &td.backend.remote;
    const ch = rd.pane.ring;

    // Cap the work per wake instead of draining until empty. processOutput
    // runs ON this IO thread (unlike Exec, whose ReadThread parses while the
    // IO thread drains the termio mailbox), so replies it generates (CPR,
    // DA1, color queries, ...) pile into our own 64-slot mailbox and nothing
    // drains it until we return to the xev loop. An unbounded drain of a big
    // burst (e.g. a re-attach ring replay) can fill it and previously parked
    // this thread on its own queue — producer == consumer, a self-deadlock
    // that also wedged the GUI thread when Surface.deinit joined us. Bail
    // after a bounded number of chunks and re-notify so the loop runs our
    // mailbox drain between bursts.
    //
    // A byte cap alone is not enough: 512 KiB of Claude Code output holds
    // thousands of `?2026h` (each posts a sync-output timer message) and
    // hundreds of queries, so the mailbox overflows long before the cap and
    // every overflowing message costs `Mailbox.send` a 50 ms wait and then a
    // drop — minutes of a frozen, unresponsive pane. So the drain also works in
    // small slices and yields as soon as the mailbox is half full.
    //
    // T3228: "small" starts at `slice_bytes` every wake and grows toward
    // `slice_bytes_max` only while the slices are posting almost nothing to the
    // mailbox (`nextDrainSlice`), so plain text replays at a quarter of the lock
    // cycles and a query-dense stream stays at 1 KiB.
    var buf: [slice_bytes_max]u8 = undefined;
    var slice_len: usize = slice_bytes;
    var drained: usize = 0;
    var chunks: usize = 0;
    const max_chunks_per_wake = max_bytes_per_wake / slice_bytes;
    while (chunks < max_chunks_per_wake and drained < max_bytes_per_wake) : (chunks += 1) {
        // T115: the surface is being torn down and the GUI thread is already
        // blocked in `io_thr.join()` waiting for us to return to the loop and
        // see the stop. Parsing the rest of a flooded ring into a terminal
        // that is about to be freed buys the user nothing and costs them a
        // frozen window: a full wake is up to 512 KiB of parse (~7.7 s in the
        // debug build, measured when it was 32 x 16 KiB), most of T63's 10 s close
        // bound. Bail immediately instead — same precedent as the EXIT
        // notification below, which is likewise dropped once `closing` is set.
        if (rd.io.closing.load(.acquire)) return;

        if (rd.io.mailbox.underPressure()) {
            rd.ring_async.notify() catch |err|
                log.warn("error re-notifying ring async err={}", .{err});
            return;
        }

        // T739: the connection's authoritative stream position, read BEFORE the
        // pop. If that pop comes up empty, everything the connection had handed
        // to the ring at the moment of this read has already been applied — so
        // adopting the position is exact, with no window in which we could claim
        // bytes we have not parsed. Read after the pop instead and a push landing
        // in between would be claimed unapplied.
        //
        // T1999: and only if no routed frame is between "bytes in the ring" and
        // "position published" — the data reader learns how much the ring took
        // only after the push, so we can parse a frame and pop empty before its
        // position lands. Adopting then pulled the offset a frame behind what was
        // parsed (the +16/-16 correction pairs). Unsettled, ask for a wake on the
        // publish instead, or retry at once if it has already happened.
        const snap = rd.pane.streamSnapshot();
        const res = ch.pop(buf[0..slice_len]);
        if (res.read == 0) {
            if (snap.settled) {
                adoptStreamPos(rd, snap.pos);
                break;
            }
            if (rd.pane.requestAdoptWake()) continue;
            break;
        }

        // T423: the child's first bytes are in hand and nothing else can run on
        // this thread before we parse them, so this is the last — and the only
        // guaranteed — moment to put the session-interrupted notice above the
        // viewport. No-op unless a notice is pending.
        rd.io.settleNotice();

        // WP-D3: feed via the tracked path so `applied_bytes` advances under the
        // renderer mutex in lockstep with the parse — a snapshot reader then sees
        // a consistent (grid, offset) pair. This counts every byte fed to the
        // terminal (the agent's `(attach_offset, S]` gap-fill and then live DATA),
        // so `appliedOffset()` tracks the true absolute stream position.
        //
        // T106: while an attach-replay reflow is pending, everything at/below
        // `attach_reflow_target` must parse at the capture geometry and
        // everything above it (conhost's post-attach repaint + live output) at
        // the live grid — so a chunk that straddles the boundary is split and
        // the reflow-back runs exactly at the boundary.
        var chunk: []const u8 = buf[0..res.read];
        drained += res.read;
        const queued_before = rd.io.mailbox.queued();

        // The post-attach boundary: the absolute offset where our replay of the
        // stream the pane ALREADY had ends and the agent's repaint of the
        // session's CURRENT screen begins. Two things fire there — the T106
        // reflow back to the live grid, and the T666 park of the restored screen
        // into scrollback — and both are anchored at the same offset, so they
        // share one split of a straddling chunk. A chunk can hold both sides of
        // it (the boundary is a byte offset, not a frame), and feeding the head
        // twice would double-paint it.
        const boundary = @max(rd.attach_reflow_target, rd.park_target);
        if (boundary > 0) {
            const applied = rd.io.backend.remote.appliedOffset();
            if (applied >= boundary) {
                finishAttachBoundary(rd);
            } else if (applied + chunk.len > boundary) {
                const head: usize = @intCast(boundary - applied);
                feedSliced(rd, chunk[0..head]);
                finishAttachBoundary(rd);
                chunk = chunk[head..];
            }
        }
        if (chunk.len > 0) feedSliced(rd, chunk);
        slice_len = nextDrainSlice(
            slice_len,
            queued_before,
            rd.io.mailbox.queued(),
            termio.Mailbox.capacity,
        );

        if (res.send_resume) rd.conn.sendFlowResume(ch.id) catch |err|
            log.warn("error sending FLOW resume err={}", .{err});
    } else {
        // Hit the cap with the ring possibly non-empty: schedule another
        // wake and return to the loop. EXIT handling below is deferred to
        // the wake that finds the ring empty, preserving "final bytes
        // render before close".
        rd.ring_async.notify() catch |err|
            log.warn("error re-notifying ring async err={}", .{err});
        return;
    }

    // EXIT handling, mirroring local Exec (`Exec.zig` `processExit` →
    // `surface_mailbox.push(.child_exited)` → `Surface.childExited`). The agent
    // frames `EXIT` AFTER the session's final DATA (§6.4), and the control reader
    // turns it into `ch.signalExit` (which also wakes us); we check it only AFTER
    // the drain loop above has emptied the ring for this wake, so the shell's
    // final bytes have already rendered before we ask the surface to close. The
    // `rd.exited` guard makes this fire EXACTLY once even though `ringReady`
    // re-arms and may wake again. This reuses `Surface.childExited`'s existing
    // close / `wait-after-command` logic, so a remote shell `exit` closes the
    // pane just like a local one — no special remote close path.
    // Republish the agent's live foreground pid (wp3): the control reader
    // signaled it on the ring (`signalForegroundPid`, which also woke us);
    // copy it onto the STABLE Remote backend so GUI-thread `getProcessInfo`
    // reads never touch the pane/ring (which die at threadExit).
    const fg = ch.foregroundPid();
    if (fg > 0) rd.io.backend.remote.fg_pid.store(fg, .release);

    // Same republish for the agent's "is anything running under this shell?"
    // answer (T356), signalled on the ring by the control reader. `.unknown` is
    // never republished: it only means the agent has not told us, and stamping
    // it would erase a real answer we already hold.
    const busy = ch.busyState();
    if (busy != .unknown) {
        rd.io.backend.remote.busy_state.store(@intFromEnum(busy), .release);
    }

    // The session's working directory moved (T1583): the agent read it from
    // the OS, which is the only source for a shell that reports no OSC 7 — a
    // cross-machine cmd.exe has no shell integration and no pid on this box.
    // Applied exactly like the ATTACH cwd, so `+list --json` and the
    // session-layout record follow the user's `cd` instead of staying frozen
    // on the directory the pane was opened in.
    //
    // A shell that DOES report OSC 7 outranks it: its claim is the shell's own
    // idea of where it is, which the process cwd can disagree with — pwsh's
    // `Set-Location` never moves it, and a WSL shell's host process never
    // leaves the directory it was launched in. So once the stream has carried
    // a pwd, pushes are consumed (the generation still advances) and dropped.
    var cwd_buf: [inbound_ring.Channel.max_cwd_len]u8 = undefined;
    if (ch.takeCwd(&rd.cwd_gen_seen, &cwd_buf)) |cwd| {
        if (rd.io.terminal_stream.handler.seen_pwd) {
            log.debug("agent pushed cwd={s}; shell reports OSC 7, keeping its value", .{cwd});
        } else {
            log.debug("agent pushed cwd={s}", .{cwd});
            applyAgentCwd(rd.io, td.alloc, &rd.io.backend.remote.canceller, cwd);
        }
    }

    // T1506: another window ATTACHed this session and it no longer streams here.
    // Say so once, after whatever output already arrived has rendered, and stop
    // sending input (`queueWrite`/`resize` check `rd.taken`). The pane stays: it
    // is not closed under the user, and nothing it shows was lost.
    if (!rd.taken and ch.isTaken()) {
        rd.taken = true;
        log.warn("this pane's session was taken by another viewer; input stopped ch={x}", .{ch.id});
        @call(.always_inline, termio.Termio.processOutput, .{ rd.io, session_notice.taken_notice });
        return;
    }

    // T1793: the session's HOST died, not its program. Respawn in place under a
    // notice instead of closing; only a respawn that cannot be made falls through
    // to the ordinary close below.
    if (!rd.exited and ch.isExited() and ch.exitWasLost()) {
        if (rd.io.backend.remote.respawnLostInPlace(td, ch)) return;
    }

    if (!rd.exited and ch.isExited()) {
        rd.exited = true;
        // Coerce the agent's i64 exit code to the surface message's u32. A negative
        // code (e.g. a signal encoded as <0 by some agents) saturates to 0 rather
        // than wrapping to a huge value; a normal 0..255 status passes through.
        const code: u32 = if (ch.exit_code < 0)
            0
        else if (ch.exit_code > std.math.maxInt(u32))
            std.math.maxInt(u32)
        else
            @intCast(ch.exit_code);
        // Timed retries on the SHARED app mailbox — never a forever park
        // (the GUI thread is the only consumer; if it's busy or joining us
        // in Surface.deinit, a forever wait here deadlocks the app). If the
        // surface is closing, the exit notification is moot: drop it.
        const msg: apprt.surface.Message = .{ .child_exited = .{
            .exit_code = code,
            .runtime_ms = ch.runtime_ms,
        } };
        while (td.surface_mailbox.push(msg, .{ .ns = 10 * std.time.ns_per_ms }) == 0) {
            if (rd.io.closing.load(.acquire)) break;
        }
    }
}

/// The thread-local data for the remote backend. Lives inside
/// `termio.Termio.ThreadData.backend` (a stable location for the IO thread's
/// life), so the demux waker and the xev callbacks can hold a `*ThreadData`.
pub const ThreadData = struct {
    /// The shared connection (caller-owned; not freed here).
    conn: *connection.Connection,

    /// Our pane handle on the connection. Owned by the connection; freed by
    /// `detachChannel`/`closeChannel` in `threadExit`. Set to `undefined` after
    /// teardown.
    pane: *connection.Pane,

    /// Back-reference to the Termio so the drain path can call `processOutput`.
    io: *termio.Termio,

    /// The async handle the demux thread notifies to wake this thread's drain.
    ring_async: xev.Async,
    ring_async_c: xev.Completion = .{},

    /// Set true once the agent reports the session exited (stops further input).
    exited: bool = false,

    /// Set true once the agent says another viewer took this session (T1506,
    /// `Channel.isTaken`). Stops input and resizes; the pane stays open with a
    /// notice. Touched only on the pane's IO thread.
    taken: bool = false,

    /// T106 geometry-faithful attach replay: nonzero while the local grid is
    /// reflowed to the agent-reported capture geometry so the raw ring replay
    /// lands correctly. Holds the absolute stream offset of the replay's end
    /// (ATTACHED's `snapshot_at_offset`); once `applied_bytes` reaches it the
    /// drain reflows back to the live grid and clears this. Set on BOTH attach
    /// paths since T666 — the snapshot path's gap-fill is the same geometry-bound
    /// ConPTY bytes as the full ring's — so it is compared against
    /// `appliedOffset()` (absolute), never against `applied_bytes`, which is only
    /// the same number when `attach_offset` is 0. Touched only on the pane's IO
    /// thread.
    attach_reflow_target: u64 = 0,

    /// T666: nonzero while a restored WP-D3 screen is still waiting to be parked
    /// into scrollback. Holds the absolute stream offset the agent will repaint
    /// at (ATTACHED's `snapshot_at_offset`) — the boundary between the replay
    /// that continues our restored screen and the repaint that would overwrite
    /// it. When the drain reaches that offset it emits the park and clears this.
    /// Only ever set on the snapshot attach path (`attach_offset > 0`) with a
    /// peer that promises the repaint. Touched only on the pane's IO thread.
    park_target: u64 = 0,

    /// The last `META{cwd}` generation this pane applied (T1583; see
    /// `Channel.takeCwd`). Touched only on the pane's IO thread.
    cwd_gen_seen: u32 = 0,

    pub fn deinit(self: *ThreadData, alloc: Allocator) void {
        _ = alloc;
        // The pane/ring were already torn down by `threadExit` (`detachChannel`).
        // The connection is caller-owned. We only own the async handle here.
        self.ring_async.deinit();
        self.* = undefined;
    }
};

// -----------------------------------------------------------------------------
// Tests
// -----------------------------------------------------------------------------

test "T111 slice iter: covers the input exactly, in order, bounded pieces" {
    const testing = std.testing;

    // Deliberately not a multiple of the slice size: the tail piece is the
    // easiest one to get wrong.
    var buf: [max_parse_slice * 2 + 7]u8 = undefined;
    for (&buf, 0..) |*b, i| b.* = @truncate(i);

    var it: SliceIter = .{ .rest = &buf };
    var seen: usize = 0;
    var pieces: usize = 0;
    while (it.next()) |slice| {
        try testing.expect(slice.len > 0);
        try testing.expect(slice.len <= max_parse_slice);
        // Same bytes, same order, at the expected offset.
        try testing.expectEqualSlices(u8, buf[seen..][0..slice.len], slice);
        seen += slice.len;
        pieces += 1;
    }
    try testing.expectEqual(buf.len, seen);
    try testing.expectEqual(@as(usize, 3), pieces);
}

test "T111 slice iter: sub-slice input is one piece, empty input is none" {
    const testing = std.testing;

    var one: SliceIter = .{ .rest = "hello" };
    try testing.expectEqualStrings("hello", one.next().?);
    try testing.expectEqual(@as(?[]const u8, null), one.next());

    var none: SliceIter = .{ .rest = "" };
    try testing.expectEqual(@as(?[]const u8, null), none.next());
}

test "relaunch: the restart divider is byte-identical to the agent's" {
    const testing = std.testing;
    // `agent/session.zig` bakes `reboot_divider` into a preloaded ring snapshot
    // and the client prints `restart_divider` when there was no snapshot, so the
    // two are the SAME marker reached by two routes. A drift here shows up as two
    // different "restarted" strings depending on whether scrollback was replayed
    // — and silently breaks anything (the E2E harness included) that greps for it.
    const agent_session = @import("../remote/agent/session.zig");
    try testing.expectEqualStrings(agent_session.reboot_divider, restart_divider);
}

test "T111 slice iter: exact multiple yields no empty trailing piece" {
    const testing = std.testing;

    var buf: [max_parse_slice * 2]u8 = undefined;
    @memset(&buf, 'z');
    var it: SliceIter = .{ .rest = &buf };
    var pieces: usize = 0;
    while (it.next()) |slice| {
        try testing.expectEqual(max_parse_slice, slice.len);
        pieces += 1;
    }
    try testing.expectEqual(@as(usize, 2), pieces);
}

test "T111 slice bound stays at or under the drain buffer it slices" {
    // A parse slice is the most work one mutex hold may cover; keep it bounded.
    try std.testing.expect(max_parse_slice <= 16 * 1024);
    try std.testing.expect(max_parse_slice > 0);
}

/// Records the order of `feedSlices` callbacks: 'f' per feed, 'y' per
/// between-lock-cycles point.
const FeedRecorder = struct {
    log: *std.ArrayListUnmanaged(u8),
    fed: *usize,

    fn feed(self: FeedRecorder, slice: []const u8) void {
        self.fed.* += slice.len;
        self.log.append(std.testing.allocator, 'f') catch unreachable;
    }

    fn afterSlice(self: FeedRecorder) void {
        self.log.append(std.testing.allocator, 'y') catch unreachable;
    }
};

test "T3068 feedSlices: the priority handoff point is reached for a drainRing-sized chunk" {
    // PA-C15: drainRing hands feedSliced at most `slice_bytes_max` per call
    // (T3228), never more than one parse slice. The handoff used to run only
    // BETWEEN two slices of one call, so it never ran at all. It must be
    // reached for exactly this shape.
    const testing = std.testing;
    try testing.expect(slice_bytes_max <= max_parse_slice);

    var calls: std.ArrayListUnmanaged(u8) = .empty;
    defer calls.deinit(testing.allocator);
    var fed: usize = 0;
    var chunk: [slice_bytes]u8 = undefined;
    @memset(&chunk, 'a');
    feedSlices(&chunk, FeedRecorder{ .log = &calls, .fed = &fed });
    try testing.expectEqualStrings("fy", calls.items);
    try testing.expectEqual(chunk.len, fed);
}

test "T3228 nextDrainSlice: grows to the parse slice on quiet output, never past it" {
    const testing = std.testing;
    const cap = termio.Mailbox.capacity;
    // A grown slice is still one parse slice, so one pop stays one lock cycle.
    try testing.expect(slice_bytes_max <= max_parse_slice);
    try testing.expect(slice_bytes < slice_bytes_max);
    try testing.expect(max_bytes_per_wake >= slice_bytes_max);

    // Plain text posts nothing: 1 -> 2 -> 4 KiB, then it holds there.
    var cur: usize = slice_bytes;
    cur = nextDrainSlice(cur, 0, 0, cap);
    try testing.expectEqual(@as(usize, 2 * 1024), cur);
    cur = nextDrainSlice(cur, 0, 0, cap);
    try testing.expectEqual(@as(usize, 4 * 1024), cur);
    cur = nextDrainSlice(cur, 0, 0, cap);
    try testing.expectEqual(slice_bytes_max, cur);

    // A few messages per slice, still far from half: keeps growing.
    try testing.expectEqual(@as(usize, 2 * 1024), nextDrainSlice(slice_bytes, 2, 5, cap));
}

test "T3228 nextDrainSlice: a query-dense slice drops straight back to 1 KiB" {
    const testing = std.testing;
    const cap = termio.Mailbox.capacity; // 64: half is 32
    // 10 messages from one slice: a doubled slice could post 20 more on top
    // of the 10 queued, 30 < 32 - allowed, but only just.
    try testing.expectEqual(@as(usize, 2 * 1024), nextDrainSlice(slice_bytes, 0, 10, cap));
    // 11 from one slice: 11 + 22 = 33 would cross half. Back to 1 KiB.
    try testing.expectEqual(slice_bytes, nextDrainSlice(slice_bytes_max, 0, 11, cap));
    // Already near half from earlier slices, even a quiet one does not grow.
    try testing.expectEqual(slice_bytes, nextDrainSlice(2 * 1024, 31, 32, cap));
    try testing.expectEqual(slice_bytes, nextDrainSlice(2 * 1024, 40, 40, cap));
    // The occupancy cannot shrink mid-drain, but if it reads lower it is not
    // a negative growth.
    try testing.expectEqual(@as(usize, 2 * 1024), nextDrainSlice(slice_bytes, 5, 3, cap));
}

test "T3068 feedSlices: a handoff point follows every slice, the last included" {
    const testing = std.testing;

    var calls: std.ArrayListUnmanaged(u8) = .empty;
    defer calls.deinit(testing.allocator);
    var fed: usize = 0;
    var big: [max_parse_slice * 2 + 7]u8 = undefined;
    @memset(&big, 'b');
    feedSlices(&big, FeedRecorder{ .log = &calls, .fed = &fed });
    try testing.expectEqualStrings("fyfyfy", calls.items);
    try testing.expectEqual(big.len, fed);

    // Nothing to feed: no lock cycle, so no handoff either.
    calls.clearRetainingCapacity();
    feedSlices("", FeedRecorder{ .log = &calls, .fed = &fed });
    try testing.expectEqualStrings("", calls.items);
}

test "T1460 msPerSecond scales a nanosecond total into ms per wall-clock second" {
    const testing = std.testing;

    // Half of a one-second window is 500 ms/s — the shape of the number T1458
    // measured, and the reason this task exists.
    try testing.expectEqual(
        @as(u64, 500),
        msPerSecond(500 * std.time.ns_per_ms, std.time.ns_per_s),
    );

    // The window is rarely exactly a second: the report fires on the first
    // slice after one has elapsed, so a 2 s window with 500 ms in it is
    // 250 ms/s, not 500.
    try testing.expectEqual(
        @as(u64, 250),
        msPerSecond(500 * std.time.ns_per_ms, 2 * std.time.ns_per_s),
    );

    // A zero-length window cannot divide by zero (the clock is allowed to
    // return the same instant twice).
    try testing.expectEqual(@as(u64, 0), msPerSecond(0, 0));
}

test "T1460 the lock/work halves reconstruct the total they partition" {
    const testing = std.testing;

    // The whole point of the split: `lock_ms_per_s` + `work_ms_per_s` must
    // come back to `parse_ms_per_s`, because the timed twin brackets the same
    // call the outer clock does. Rounding to whole milliseconds is the only
    // slack, and it is per-term, so the sum can trail the total by at most one
    // ms per term — assert that bound rather than exact equality, which is
    // what a reader of the log line is allowed to conclude.
    const elapsed = 3 * std.time.ns_per_s;
    const lock_ns: u64 = 1_234_567_890;
    const work_ns: u64 = 210_987_654;
    const parse_ns_total = lock_ns + work_ns;

    const parse = msPerSecond(parse_ns_total, elapsed);
    const lock = msPerSecond(lock_ns, elapsed);
    const work = msPerSecond(work_ns, elapsed);

    try testing.expect(lock + work <= parse);
    try testing.expect(parse - (lock + work) <= 2);
}

test "T144 openWorkingDirectory: local agent falls back to the local resolved cwd" {
    const testing = std.testing;

    // A fresh local-agent window: no explicit remote cwd, but the surface
    // config resolved one (home, or the focused pane's pwd). It must be
    // forwarded — otherwise the agent spawns the child in its OWN cwd, which
    // on the win32 autostart path is C:\WINDOWS\system32.
    try testing.expectEqualStrings(
        "C:\\Users\\dave",
        openWorkingDirectory(null, "C:\\Users\\dave", true).?,
    );
}

test "T144 openWorkingDirectory: cross-machine never forwards a local path" {
    const testing = std.testing;

    // The local path may not exist on the remote OS; forwarding it wedges the
    // OPEN. Null means "the agent picks its own default".
    try testing.expect(openWorkingDirectory(null, "C:\\Users\\dave", false) == null);
}

test "T144 openWorkingDirectory: an explicit remote cwd always wins" {
    const testing = std.testing;

    // Tab/split inheritance (the parent pane's live cwd) and IPC
    // --working-directory both arrive as `explicit`, on either agent flavor.
    try testing.expectEqualStrings(
        "/work/ghoztty",
        openWorkingDirectory("/work/ghoztty", "C:\\Users\\dave", true).?,
    );
    try testing.expectEqualStrings(
        "/work/ghoztty",
        openWorkingDirectory("/work/ghoztty", "C:\\Users\\dave", false).?,
    );
}

test "T144 openWorkingDirectory: nothing to forward stays null" {
    const testing = std.testing;

    // `working-directory = inherit` resolves to null; the agent's default is
    // then the only answer either flavor can give.
    try testing.expect(openWorkingDirectory(null, null, true) == null);
    try testing.expect(openWorkingDirectory(null, null, false) == null);
}

test "T657 every ATTACHED status that yields no pane maps to its own sentence" {
    const testing = std.testing;

    // The coupling this pins: `attach_failed_notice` is deliberately free of
    // the protocol import and matches STATUS TAG NAMES as strings, so a rename
    // of `AttachStatus` would not break the build — it would silently degrade
    // every restore failure to the generic "does not recognize the reason"
    // sentence. This is the one place both sides are in scope, so it is where
    // that has to be caught.
    const S = protocol.Attached.AttachStatus;
    const reason = attach_failed_notice.reason;
    try testing.expectEqualStrings(
        reason.session_not_found,
        attach_failed_notice.reasonForStatus(@tagName(S.not_found), false),
    );
    try testing.expectEqualStrings(
        reason.session_ended,
        attach_failed_notice.reasonForStatus(@tagName(S.dead), false),
    );
    // A steal reply carries `.alive`, so the elsewhere flag has to win.
    try testing.expectEqualStrings(
        reason.attached_elsewhere,
        attach_failed_notice.reasonForStatus(@tagName(S.alive), true),
    );

    // ...and each of those renders a DIFFERENT message, or the status carries
    // no information to the person reading the pane.
    var a: [attach_failed_notice.max_len]u8 = undefined;
    var b: [attach_failed_notice.max_len]u8 = undefined;
    const missing = attach_failed_notice.format(&a, reason.session_not_found, null);
    const ended = attach_failed_notice.format(&b, reason.session_ended, null);
    try testing.expect(!std.mem.eql(u8, missing, ended));
}

test "T3252 the no-answer errors the connection returns map to a pane notice" {
    const testing = std.testing;
    // Same coupling as T657, the other way round: `reasonForTransport` matches
    // ERROR NAMES as strings, so a rename in `connection.PendingError` would
    // silently put the relaunch failure back on the "exhausting a system
    // resource" paint. These are the exact errors `rpcCall` hands an OPEN or
    // ATTACH that never got an answer (`PendingRpc.PendingError`).
    const reason = attach_failed_notice.reason;
    const closed: anyerror = error.ConnectionClosed;
    const timeout: anyerror = error.Timeout;
    try testing.expectEqualStrings(
        reason.link_lost,
        attach_failed_notice.reasonForTransport(@errorName(closed)).?,
    );
    try testing.expectEqualStrings(
        reason.no_answer,
        attach_failed_notice.reasonForTransport(@errorName(timeout)).?,
    );
    // ...and both render a real sentence on the OPEN side too, not the
    // unknown-token fallback.
    var buf: [open_failed_notice.max_len]u8 = undefined;
    for ([_][]const u8{ reason.link_lost, reason.no_answer }) |r| {
        const out = open_failed_notice.format(&buf, r, null);
        try testing.expect(std.mem.indexOf(u8, out, "does not recognize") == null);
        try testing.expect(std.mem.indexOf(u8, out, "system resource") == null);
    }
}

test "T824 replay_mode_reset disarms every mode a dead TUI could leave armed" {
    const testing = std.testing;
    // The user-visible symptom is mouse reports typed into a shell, so the mouse
    // family is the part that must not quietly lose a member: a TUI that used
    // any-event tracking with SGR-pixel encoding leaves BOTH set, and disarming
    // only the tracking still spams on every pointer move.
    for ([_][]const u8{
        "\x1b[?9l", // X10
        "\x1b[?1000l", // button press
        "\x1b[?1002l", // drag
        "\x1b[?1003l", // any-event / hover
        "\x1b[?1005l", // UTF-8 encoding
        "\x1b[?1006l", // SGR encoding
        "\x1b[?1015l", // urxvt encoding
        "\x1b[?1016l", // SGR-pixel encoding
        "\x1b[?1004l", // focus reporting
        "\x1b[?2004l", // bracketed paste
        "\x1b[?1l", // DECCKM
        "\x1b>", // DECKPNM
        "\x1b[?7h", // DECAWM back ON
        "\x1b[?25h", // cursor visible
        "\x1b[0m", // SGR reset
    }) |seq| {
        try testing.expect(std.mem.indexOf(u8, replay_mode_reset, seq) != null);
    }

    // And NONE of the four that ghostty applies unconditionally: each one homes
    // the cursor or erases, which would drop the respawned shell's first prompt
    // on top of the scrollback the replay exists to restore.
    for ([_][]const u8{
        "\x1b[?1049", // alt screen (save/restore cursor)
        "\x1b[?1047", // alt screen (erase on exit)
        "\x1b[?6l", // origin mode (homes)
        "\x1bc", // RIS (throws away the scrollback)
    }) |banned| {
        try testing.expect(std.mem.indexOf(u8, replay_mode_reset, banned) == null);
    }
    // DECSTBM reset (`ESC [ r`) homes too. Checked as a whole sequence so the
    // `\x1b[?...` members above cannot mask its absence.
    try testing.expect(std.mem.indexOf(u8, replay_mode_reset, "\x1b[r") == null);

    // It fits the wire cap the agent enforces, or the tail would be truncated
    // off and the last modes in the list would silently never be reset.
    try testing.expect(replay_mode_reset.len <= protocol.Relaunch.max_notice_bytes);
}

test "T1055 input_mode_reset: every process-facing report mode comes back off" {
    const testing = std.testing;
    // The persisted screen snapshot (`Surface.sessionSnapshot`) is a picture of a
    // PREVIOUS app run's grid, and a snapshot already on disk still re-emits the
    // modes that grid had — `?1003h`/`?1006h` included. Repainted onto a pane
    // whose child was relaunched as a plain shell in between, that arms mouse
    // tracking against a shell, which then reads every pointer move as typed
    // input (`35;106;15M35;103;14M…`). Whatever asked for these is gone; they all
    // reset — and the two "send me a report" agreements T824 missed are here too.
    for ([_][]const u8{
        "\x1b[?9l", // X10
        "\x1b[?1000l", // button press
        "\x1b[?1002l", // drag
        "\x1b[?1003l", // any-event / hover — the reported spam
        "\x1b[?1004l", // focus reporting
        "\x1b[?1005l", // UTF-8 encoding
        "\x1b[?1006l", // SGR encoding
        "\x1b[?1015l", // urxvt encoding
        "\x1b[?1016l", // SGR-pixel encoding
        "\x1b[?2004l", // bracketed paste
        "\x1b[?2031l", // color-scheme change reports
        "\x1b[?2048l", // in-band size reports
        "\x1b[?1l", // DECCKM
        "\x1b>", // DECKPNM
    }) |seq| {
        try testing.expect(std.mem.indexOf(u8, input_mode_reset, seq) != null);
    }

    // It is INPUT state only: the display bits belong to `replay_mode_reset`, so
    // a snapshot repaint (which sets its own cursor visibility, SGR and wrap from
    // the grid it is restoring) is not disturbed by this list landing after it.
    for ([_][]const u8{
        "\x1b[?7h", // DECAWM
        "\x1b[?25h", // DECTCEM
        "\x1b[0m", // SGR reset
    }) |display| {
        try testing.expect(std.mem.indexOf(u8, input_mode_reset, display) == null);
    }

    // Same discipline as its parent: nothing that homes the cursor or erases, or
    // it would eat the restored rows it is emitted on top of.
    for ([_][]const u8{
        "\x1b[?1049", // alt screen (save/restore cursor)
        "\x1b[?1047", // alt screen (erase on exit)
        "\x1b[?6l", // origin mode (homes)
        "\x1bc", // RIS
    }) |banned| {
        try testing.expect(std.mem.indexOf(u8, input_mode_reset, banned) == null);
    }
    try testing.expect(std.mem.indexOf(u8, input_mode_reset, "\x1b[r") == null);
}

test "T1055 input_mode_reset is a prefix of replay_mode_reset (one list, not two)" {
    const testing = std.testing;
    // The two resets must never drift: a mode added to one and missed by the
    // other is precisely how `?1003h` survived a restore in the first place.
    // `replay_mode_reset` is literally built from this one plus the display bits,
    // and this is the assertion that keeps it that way.
    try testing.expect(std.mem.startsWith(u8, replay_mode_reset, input_mode_reset));
    try testing.expect(replay_mode_reset.len > input_mode_reset.len);
}

/// Replay a relaunched pane into a terminal (T1698): the dead session's ring,
/// which ends at the dead shell's OSC 133 prompt with its input region still
/// open, then the divider, then `reset`, then the respawned shell's first
/// output — before that shell has marked a prompt of its own — and then the
/// resize that follows as a split settles the pane's width. Answers whether the
/// divider is still anywhere in the pane, screen or scrollback.
///
/// The resize is the trigger: with `shell_redraws_prompt` on (the default) a
/// resize whose cursor is not in plain output clears the whole prompt region it
/// is in, from that region's start down, so the shell can redraw it. Whatever
/// the dead shell left open decides where that region starts.
fn relaunchDividerSurvives(reset: []const u8) !bool {
    const alloc = std.testing.allocator;
    var t = try terminal.Terminal.init(alloc, .{ .cols = 64, .rows = 20, .max_scrollback = 4096 });
    defer t.deinit(alloc);
    var s = t.vtStream();
    defer s.deinit();

    const prompt = "\x1b]133;A\x1b\\C:\\Users\\David>\x1b]133;B\x1b\\";
    s.nextSlice(prompt ++ "echo hi\r\nhi\r\n\r\n" ++ prompt ++ "\r\n");
    s.nextSlice(restart_divider);
    s.nextSlice(reset);
    s.nextSlice("Microsoft Windows [Version 10.0.26200.9550]\r\n" ++
        "(c) Microsoft Corporation. All rights reserved.\r\n\r\n");
    try t.resize(alloc, 31, 20);

    const all = try t.screens.active.dumpStringAlloc(alloc, .{ .screen = .{} });
    defer alloc.free(all);
    return std.mem.indexOf(u8, all, "session restarted") != null;
}

test "T1698 the relaunch reset closes the dead shell's prompt so a resize keeps the divider" {
    const testing = std.testing;

    // Negative control: without the reset this is the reported pane. The
    // replay leaves the dead shell's prompt open, a resize clears it "for the
    // shell to redraw", and the divider goes with it.
    try testing.expect(!try relaunchDividerSurvives(""));
    // The modes alone do not help — it is the prompt, not a mode.
    try testing.expect(!try relaunchDividerSurvives(input_mode_reset));

    // The reset every replaying policy sends.
    try testing.expect(try relaunchDividerSurvives(replay_mode_reset));
    try testing.expect(try relaunchDividerSurvives(RelaunchPolicy.rerun.streamNotice()));
    try testing.expect(try relaunchDividerSurvives(RelaunchPolicy.prompt.streamNotice()));
}

test "T824 only the replaying policies ask the agent to splice a mode reset" {
    const testing = std.testing;
    // `rerun` and `prompt` are the two that RELAUNCH, i.e. the two whose panes
    // get the dead session's raw ring replayed into them.
    try testing.expectEqualStrings(replay_mode_reset, RelaunchPolicy.rerun.streamNotice());
    try testing.expectEqualStrings(replay_mode_reset, RelaunchPolicy.prompt.streamNotice());

    // `restore` (the default, T230) opens a BRAND-NEW session instead of
    // respawning: nothing is replayed, so there is nothing to undo. Sending a
    // reset there would be a reset of a live fresh shell's own modes.
    try testing.expectEqual(@as(usize, 0), RelaunchPolicy.restore.streamNotice().len);
}

test "input_mode_reset: clears the keyboard encodings a dead TUI pushed" {
    const testing = std.testing;
    // Every one of the user's panes runs Claude Code, which pushes kitty keyboard
    // flags and sets modifyOtherKeys. Replayed into a restored pane and left
    // there, Ctrl-C reaches the new shell as `CSI 99 ; 5 u` — the "unresponsive"
    // pane. Assert against a REAL terminal, through the real parser.
    const alloc = testing.allocator;
    var t: terminal.Terminal = try .init(alloc, .{ .cols = 80, .rows = 24 });
    defer t.deinit(alloc);
    var s: terminal.TerminalStream = .initAlloc(alloc, .init(&t));
    defer s.deinit();

    s.nextSlice("\x1b[>1u\x1b[>5u\x1b[>4;2m");
    try testing.expect(t.screens.active.kitty_keyboard.current().int() != 0);
    try testing.expect(t.flags.modify_other_keys_2);

    s.nextSlice(input_mode_reset);
    try testing.expectEqual(@as(u5, 0), t.screens.active.kitty_keyboard.current().int());
    try testing.expect(!t.flags.modify_other_keys_2);
}

test "replay_mode_reset: ends synchronized output (a frame cut mid-replay)" {
    const testing = std.testing;
    var applied = try parseModeSequence(replay_mode_reset);
    defer applied.deinit();
    try testing.expect(applied.get(.synchronized_output).? == false);
}

/// Parse a pure set/reset-mode sequence into the final state of each mode it
/// touches. Test helper for the two `replay_mode_reset` tests.
fn parseModeSequence(bytes: []const u8) !std.AutoHashMap(terminal.Mode, bool) {
    const testing = std.testing;
    var out = std.AutoHashMap(terminal.Mode, bool).init(testing.allocator);
    errdefer out.deinit();
    var p: terminal.Parser = .init();
    defer p.deinit();
    for (bytes) |c| {
        for (p.next(c)) |action_| {
            const action = action_ orelse continue;
            const csi = switch (action) {
                .csi_dispatch => |v| v,
                else => continue,
            };
            if (csi.final != 'h' and csi.final != 'l') continue;
            const ansi = csi.intermediates.len == 0;
            for (csi.params) |raw| {
                const mode = terminal.modes.modeFromInt(raw, ansi) orelse continue;
                try out.put(mode, csi.final == 'h');
            }
        }
    }
    return out;
}
