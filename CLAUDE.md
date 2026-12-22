# Ghoztty

A fork of [Ghostty](https://github.com/ghostty-org/ghostty) that adds CLI-driven window management for AI agents and automation.

Ghoztty ships on **macOS and Windows**, and the two are kept symmetric; a
**Linux (WSL-first)** port is in bring-up behind them. Read the
platform-symmetry section below before you add anything.

## How to use these docs (progressive disclosure)

This file holds only the always-loaded core: the standing rules, the
non-negotiables, and a routing table. Everything else is partitioned by
scenario under `docs/claude/` — load the file for the work at hand rather than
all of them, and when you spawn a subagent (a test runner, a debugger, an
implementer), name the file(s) its task needs in its prompt so it loads only
its partition.

| If the task involves… | Read first |
|---|---|
| Driving ghoztty from a script or agent; any CLI verb, `+send-keys` semantics, targeting/naming, pane ids, IPC endpoints and timeouts, the `ghoztty://` scheme, links in terminal output | `docs/claude/cli.md` |
| Viewer panes (markdown/HTML/website/diff), navigation chrome, feedback capture, quoting, screenshots | `docs/claude/viewers.md` |
| Session persistence, `ghoztty-agent`, restore/re-attach/relaunch, the machine chooser, ANY app↔agent protocol change | `docs/claude/sessions.md` |
| Remote machines: `+new-remote-window`, per-host defaults, the connection pill, relay sign-in | `docs/claude/remote.md` |
| Building either platform, launch/debug, crash diagnostics, delivery | `docs/claude/build.md` |
| Writing or running ANY test or acceptance script; the harness audit rules | `docs/claude/testing.md` |
| Any pixel of win32 chrome | `docs/design/win32-design-system.md` + `docs/claude/win32-ui.md` |
| The Linux/WSL port, `src/apprt/gtk/`, any `seat: linux` task | `docs/design/linux-port.md` + `docs/claude/linux.md` (how to run anything in WSL: `scripts\linux\wsl-run.ps1` only) |

`docs/reference/` (from main) holds the **Mac** seat's topic reference docs —
how each area behaves on macOS now, with Swift code pointers and test names.
Read the matching one when porting a Mac behavior; the `docs/claude/` file for
the area stays the authority for the Windows side.

The Windows session protocol lives in `go.md`; parity work is tracked in
`docs/design/windows-parity-tasks/` (one file per task) with
`docs/design/windows-parity-tasks.md` as the narrative index.

## Platform symmetry is a standing rule

**Every new feature must land in BOTH the macOS and the Windows build.** (User
directive, 2026-07-13.) A feature that exists on one platform and not the other
is an unfinished feature, not a platform-specific one — the divergence is the
defect, the same way an off-scale spacing value is a defect in the win32 design
system even when it looks fine in isolation.

What that means in practice:

- **Translate the feature, not the implementation.** Where a concept has no
  native counterpart, build the Windows-native equivalent rather than skipping
  it or emulating the Mac mechanism: AF_UNIX socket → owner-only-DACL **named
  pipe**, LaunchAgent → **HKCU Run** entry, Keychain → **DPAPI** store,
  `+list --tty` → `+list --pid`, `-lic` shell invocation → per-flavor
  (`pwsh -NoExit -Command`, `cmd /K`, `wsl --`). Every one of those pairs is
  documented in the sections below; follow the pattern instead of inventing a
  new one.
- **The CLI surface is identical on both platforms.** A verb, flag, or default
  that exists on one CLI and not the other is the divergence this project
  explicitly does not ship — Windows briefly had `+relay-login`/`+relay-logout`
  with no Mac analog and they were **removed** (T141), not kept. If a capability
  needs a GUI affordance on one platform, give it that affordance on both.
- **Land both, or file the other half.** If you genuinely cannot implement the
  second platform in the same change (no box to validate on, a dependency that
  is not ready), the change is not done until a task exists for the other
  seat — on Windows that is
  `powershell -NoProfile -File scripts\parity-tasks.ps1 new -Title "…"`, with
  `seat: mac` for work that only the Mac seat can validate. Never leave the
  gap undocumented.
- **Both seats work the same branch**, so pull before starting and push at
  every task boundary.

**Linux is the third platform, in bring-up** (user directive, 2026-11-21: "the
mac version is first to get features, we port to windows and linux"). The GTK
frontend in `src/apprt/gtk/`, running under WSL2/WSLg first, follows the Mac
the same way Windows does. Plan, translation table and phases:
`docs/design/linux-port.md`. Until Linux reaches the Phase 1 baseline, a new
feature is not blocked on it: land Mac + Windows as above, and the Linux half
is a `seat: linux` task (`parity-tasks.ps1 new -Seat linux`), which the Windows
loop never claims. **Never start WSL unasked** - nothing in the Windows floor,
sweeps or go-loop may boot it.


## Non-negotiables (in force for every task, however small)

- **Never touch the user's installed Ghoztty** — not `/Applications/Ghoztty.app`
  on macOS, not `%LOCALAPPDATA%\Programs\Ghoztty` or a portable copy on
  Windows. The installed app is the user's primary terminal. Always build and
  test against the `zig-out` debug build.
- **Windows builds need two flags to be safe**: `$env:ZIG_GLOBAL_CACHE_DIR`
  must sit on the repo's drive, and `-Doptimize=Debug` is mandatory — a
  release-mode dev build derives the SAME IPC/agent endpoints as the user's
  installed release and silently drives their terminal. `docs/claude/build.md`
  has the full story (T243, T350).
- **Stop repo agents by `ExecutablePath`, never by process name** — the
  installed release runs its own `ghoztty-agent.exe` that owns the user's live
  sessions. Recipe in `docs/claude/build.md`.
- **The app↔agent wire protocol is a compatibility boundary.** A running agent
  is routinely a different build than the app talking to it. Evolve additively,
  detect capability at runtime via the HELLO handshake, and route any breaking
  change through the mandatory update process — full contract in
  `docs/claude/sessions.md`.
- **Code flows one way: from Ghostty into Ghoztty, never back.** Ghoztty is
  **never** contributed upstream - no pull request against ghostty-org/ghostty,
  no branch pushed there, no "upstreaming" of anything. `origin`
  (`github.com/dzearing/ghoztty`) is the only place anything is ever pushed,
  and the `upstream` remote is deliberately fetch-only (its push URL is set to
  a non-repository so `git push upstream` fails outright). Do not re-enable it.
  Pulling *from* upstream is allowed but is **the user's call, never the
  loop's**: wait to be told, then land it in **our mac build first** (Ghostty
  is mac-centric) and funnel it to the **windows port second** - at the first
  step the windows port is not a consideration. Full contract: D80.
- **"Merge back" means three different things here — never write it bare.**
  (1) The **cutover**: this branch → `main` on dzearing/ghoztty, so one trunk
  carries mac and windows and the PR pipeline builds both. That is the goal —
  `scripts\ship-readiness.ps1` is its gate and T1074 executes it. (2) An
  **upstream pull**: ghostty-org → this fork, per the rule above. (3)
  **Upstreaming**: this fork → ghostty-org, which never happens. Say which one
  you mean; the bare phrase has already caused two wrong turns (T1097).
- **No source file grows past its line ceiling.** `scripts/file-size-ratchet.ps1`
  runs in the pre-commit hook and in `parity-tasks.ps1 validate`: a `.zig` or
  `.swift` file listed in `scripts/file-size-budget.tsv` may not exceed its
  ceiling, and an unlisted one may not exceed 1,500 lines. When it refuses,
  put the new code in a new or smaller file, or land one of that file's split
  tasks first - never raise a ceiling to land a feature. After a split, run
  `tighten` and commit the budget with it (T4393).
- **UX components are shared, never re-implemented.** One control, one
  implementation: a button, chevron, pill, list row or text field is painted
  by its shared component, which owns its size, corner radius, colours and
  every state (rest/hover/pressed/active/disabled/focused). A call site says
  WHAT the control is and never passes a colour, a radius or a size. Before
  drawing anything interactive, find the component; if it lacks what you need,
  extend the component so every user of it gets the change. A second painter
  for the same kind of control is a defect even when it looks right (user
  directive, 2026-12-22; T4549, and `docs/claude/win32-ui.md`).
- **Everything gets tests**: pure logic → unit tests in the `none` lane;
  behavior → an on-box acceptance script in `test/win32/`. The harness rules in
  `docs/claude/testing.md` are enforced by sweeps and are not optional.

## Build & test quickstart

macOS:

```bash
zig build -Doptimize=Debug      # -> zig-out/Ghoztty-Debug.app (xcodebuild)
open -na zig-out/Ghoztty-Debug.app
```

Windows:

```powershell
$env:ZIG_GLOBAL_CACHE_DIR = 'D:\zig-global-cache'   # MUST be on the repo's drive
zig build -Dapp-runtime=win32 -Doptimize=Debug      # -> zig-out\bin\ghoztty.exe
```

The floor for any change — all green on the platform you changed, run through
the watchdog on Windows (details, filters, and the crash tooling are in
`docs/claude/build.md` and `docs/claude/testing.md`):

```powershell
powershell -NoProfile -File scripts\floor-lane.ps1 -Lane all   # lib + none + win32 + agent lanes
powershell -NoProfile -File test\win32\ipc-p1.ps1   # then ipc-p2.ps1, ipc-p3.ps1
```

## CLI at a glance

```
ghoztty +new-window | +split | +close | +rearrange | +read | +list | +sessions
        +send-keys | +set-state | +set-banner | +reload | +new-remote-window
        +stash | +restore | +agent-setup
```

All verbs are idempotent — named targets that already exist are focused, not
recreated — and every one answers or explains rather than blocking forever.
The semantics are subtle where it matters most (bracketed-paste framing and
trailing-newline rules in `+send-keys`, `--keys-file` for generated text, pane
identity and instance addressability, timeout policy): read
`docs/claude/cli.md` before scripting against them.

## Architecture

- **Zig core** (`src/`): terminal emulation, input handling, CLI commands, IPC client — shared by both platforms
- **Swift macOS app** (`macos/`): SwiftUI frontend, IPC server, split tree layout
- **Zig win32 app** (`src/apprt/win32/`): native Win32 frontend, IPC server (`IpcServer`/`IpcHandlers`/`IpcRegistry`), split tree layout, tab strip and chrome. Selected by `-Dapp-runtime=win32`, which is the default on Windows
- **`ghoztty-agent`** (`src/remote/agent/`): the session-persistence / remote-machines daemon, built by `zig build agent` and tested by `zig build test-agent`. One codebase, PTYs on macOS and ConPTYs on Windows
- Split panes use a binary tree (`SplitTree`) with a ratio (0.0–1.0) per split node, on both frontends
- IPC uses the same JSON messages on both platforms over a different local transport: a Unix domain socket at `$TMPDIR/ghostty[-debug]-<uid>.sock` on macOS, the named pipe `\\.\pipe\ghoztty[-debug]-<USERNAME>` on Windows. Both are overridden per pane by `$GHOZTTY_IPC_SOCKET` (see Instance addressability). The client side resolves in exactly one place on both platforms — `apprt.ipc.socketPath()` (`src/apprt/ipc.zig`), which delegates the pipe name to `ipc_client.endpointPath()` (`src/os/ipc_client.zig`) on Windows — so the derivation cannot drift
