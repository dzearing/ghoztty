# Build, run & debug

> Progressive-disclosure doc routed from `/CLAUDE.md`. Load this when building
> either platform, launching a dev build, chasing a build failure or crash
> (crash diagnostics, minidumps, cdb), or staging a release/delivery. Test
> lanes and harness rules live in `docs/claude/testing.md`.

## Build, run & debug

Both platforms build from the same `zig build`; what differs is the app runtime
(`-Dapp-runtime`, which defaults to `none` on macOS and `win32` on Windows) and
what comes out the other end. **The installed app is the user's primary
terminal on both platforms — never test against it.**

### macOS

```bash
zig build -Doptimize=Debug      # -> zig-out/Ghoztty-Debug.app (xcodebuild)
open -na zig-out/Ghoztty-Debug.app
```

- **NEVER modify, replace, copy over, or touch `/Applications/Ghoztty.app` in
  any way.** Always test with the debug build at `zig-out/Ghoztty-Debug.app`.
  The debug build uses a separate socket (`ghostty-debug-<uid>.sock`) and a
  separate bundle identifier, so it runs alongside the release app.
- IPC endpoint: `$TMPDIR/ghostty[-debug]-<uid>.sock`.
- Logs: `sudo log stream --level debug --predicate
  'subsystem=="com.dzearing.ghoztty"'`.
- Swift frontend sources live in `macos/`; `zig build` drives `xcodebuild` for
  them (`src/build/GhosttyXcodebuild.zig`).

### Windows

```powershell
$env:ZIG_GLOBAL_CACHE_DIR = 'D:\zig-global-cache'   # MUST be on the repo's drive
zig build -Dapp-runtime=win32 -Doptimize=Debug      # -> zig-out\bin\ghoztty.exe
.\zig-out\bin\ghoztty.exe
```

- **Prefer `scripts\zig-build.ps1` for a hand-run build** (T998):
  `powershell -NoProfile -File scripts\zig-build.ps1 -Dapp-runtime=win32 -Doptimize=Debug`
  forwards every argument to `zig build`, sets the cache and temp variables
  below for you, and — the reason it exists — recognizes a **torn cache entry**
  (a half-written file under `.zig-cache\<bucket>\<hash>\` or a half-extracted
  package, usually after a crash or reboot mid-build), deletes exactly that
  entry, loudly, and builds once more. A bare `zig build` reports the same torn
  entry as a compile error in your change. The floor lanes, the delivery's
  staging build and the acceptance harnesses' own rebuild all take the same heal
  (`scripts\lib\CacheHeal.ps1`), so a `CACHE HEAL:` line in any of their output
  means the first red run was the cache, not the code.
- **`ZIG_GLOBAL_CACHE_DIR` must sit on the same drive as the repo.** Across
  drives, `std.fs.path.relative` returns an absolute path and zig 0.15.2's build
  runner panics in `convertPathArg` (`assert(!isAbsolute(child_cwd_rel))` in std
  `Run.zig`) — it aborts the run before any test executes, which reads like a
  test failure and is not one.

  **`build.zig` now refuses that shell before the panic can happen** (T243): the
  first thing `build()` does is compare the build root's drive letter against the
  resolved global cache's, and a mismatch is `error:
  GlobalCacheOnDifferentDrive` with the `$env:`/`set` line to paste. A doc note
  was not enough — this trap was paid at least four separate times (T242,
  T257/T262, T225), and one of those turns re-ran the identical command on the
  assumption of a transient, because a panic with no `error:` line naming this
  repo is exactly the shape of a flake. It never *sets* the variable for you: a
  build script that silently relocates a user's cache is its own surprise.
  Decision logic is pure (`src/build/drive_check.zig`, asserted by `zig build
  test` via the `src/build/build_test.zig` aggregator — the main test binary
  roots at `src/main.zig` and reaches no build logic at all); "cannot tell" is
  always answered as "no mismatch", so a POSIX seat, a UNC checkout, or a
  same-drive CI box is untouched.
- **A `test` block under `src/build/` runs only if the aggregator imports it,
  and that is now checked rather than remembered** (T736). The main test binary
  roots at `src/main.zig`, so a test written next to a build helper runs in no
  step at all: `wasm_patch_growable_table.zig`'s seven assertions sat orphaned
  for a month reading as coverage, and `TestFilterGuard.zig` was wired in
  correctly only because that turn happened to think of it. At configure time
  `src/build/BuildTestSweep.zig` walks the tree, finds every file with a
  top-level `test` block, and checks it is reachable from
  `src/build/build_test.zig` through sibling `@import`s; `build.zig` hangs a
  failing step off `test_step` for anything that is not, naming the file. A
  helper whose tests genuinely cannot run under the aggregator's module root
  says so in its own doc comment — `//! build-test-exempt: <reason>` — which
  satisfies the sweep and leaves the reason where the next reader is. The
  parsing half is pure and is asserted by the aggregator it polices.
- **A bare `error: Unexpected` from zig means the drive is full, not that the
  code is red** (T1054). Zig never evicts its build cache: every distinct build
  hash keeps its whole output under `.zig-cache\o\<hash>\`, and a debug
  `ghoztty.exe` is 48 MB with a 100 MB `.pdb` beside it, so this repo produces
  roughly 40 GB a day that nothing removes. On 2026-08-21 that reached exactly 0
  bytes free on `D:` — 31,359 entries, 1,235 GB — and every floor lane then died
  in five seconds with that one line, naming no file, no line and no disk.

  Two mechanisms now stand in front of it, and both live outside `build.zig`
  because a build that cannot start cannot diagnose itself:

  - `scripts\go-loop-exec.ps1 claim` runs `scripts\build-cache.ps1 sweep` once a
    turn. It asks the cheap questions only — free space on the cache drives
    (O(1)) and one non-recursive count of `.zig-cache\o` — and when either is
    over its limit it deletes the caches **whole** and prints what it reclaimed.
    Whole, not by age: pruning `o\` alone leaves the manifests in `h\` naming
    outputs that no longer exist, and the next build fails with `failed to spawn
    build runner ... FileNotFound`, which is a worse message than the one being
    fixed. `build-cache.ps1 check` reports without deleting; `clear -Force` is
    the manual hatch.
  - `scripts\floor-lane.ps1` refuses to launch a lane below 10 GB free and says
    `FLOOR PREFLIGHT FAIL: less than N GB free - the build cache needs pruning`,
    with the command to run. Same class of fix as `GlobalCacheOnDifferentDrive`
    above: when the ENVIRONMENT is at fault, say so rather than relaying a
    message about something else.

  Acceptance: `test\win32\build-cache.ps1`. Stale `zig-out-*` staging copies and
  `.dumps` are **reported and never deleted** — they sit outside a cache, so
  "entirely regenerable" is an assumption rather than a fact.
- **A PRIVATE global cache is fine; a BUSY box is not** (T842). "Build it
  somewhere private" — `--cache-dir` + `--global-cache-dir` + `--prefix` all of
  its own — is the obvious tool for a clean-room reproduction, a bisect harness
  or a second seat, and it was recorded on 2026-08-14 as untrustworthy here
  after two ad-hoc runs failed two different ways. Measured properly on
  2026-09-18 it is **not** the cache: **5/5 cold fresh-cache
  `zig build test -Dapp-runtime=none` runs passed on a quiet box**, in a tight
  423–455 s band, and all eight fresh caches fetched their 22 packages whole
  (`Get-TornPackage`, 0 suspects). What failed was the two attempts that shared
  the box with a concurrent build — and those had a *named* cause (T1648), not a
  cache one.

  The rule that falls out of it: **quiesce the box before you measure, whatever
  cache you use.** Concurrent builds are this box's actual source of
  irreproducibility, and the loudest of them is the idle soak daemon —
  `powershell -NoProfile -File scripts\soak-daemon.ps1 pause -Reason "<why>"`,
  then `resume` when you are done. That is what its own header means by "what a
  turn should reach for if it wants the machine to itself". Budget about seven
  minutes per cold run: a fresh global cache re-fetches and rebuilds every
  third-party dependency, which the shared cache never does.
- **`-Doptimize=Debug` is not optional**, and the reason is not speed — it is
  **endpoint isolation** (T350). The IPC pipe, the local agent's pipe and the
  state directory are all derived from the build mode: `is_debug` (Debug or
  ReleaseSafe) gets the `-debug` names, anything else gets *the same names the
  user's installed Ghoztty is already using*. So a `zig build
  -Dapp-runtime=win32` without the flag leaves a release build in `zig-out`, and
  from that moment `+new-window` opens windows in the user's terminal, the
  path-filtered kills match nothing, and the acceptance suite reports passes
  about a binary nobody here built. A private `GHOZTTY_PIPE_SUFFIX` does not fix
  it **on its own** — it moves the APP endpoint and nothing else, so the panes
  such a run opens still land on the agent holding the user's live sessions
  (that partial state is what T1158 actually was). Isolating a release-lineage
  run takes **all three knobs**: `GHOZTTY_PIPE_SUFFIX` for the app endpoint,
  `GHOZTTY_AGENT_INSTANCE` for the agent's pipe, state dir, guard mutex and
  autostart value (T167, `src/remote/agent_lineage.zig`), and `LOCALAPPDATA`
  for the files. `Set-GhozttyTestIsolation -ReleaseSandbox` sets all three in
  one call. `test\win32\lib\BuildMode.ps1` refuses such a run before anything is
  launched, and since T1158 it VERIFIES the sandbox rather than taking the
  caller's word — `Get-GhozttyReleaseSandboxGaps` names whichever knob is
  missing (acceptance: `test\win32\build-mode-guard.ps1` section D);
  `GHOZTTY_TEST_ALLOW_RELEASE=1` is the opt-in for a script whose subject really
  is the release build, and it is held to the same bar.
- **The release-subject scripts** (T1126) are the ones whose default exe is
  `zig-out-release\bin\ghoztty.exe`: `log-append.ps1` (the file sink is
  compiled out of Debug), `profile-latency.ps1` (latency on a Debug build means
  nothing) and `soak.ps1`. Each holds `-ReleaseSandbox`, and each prints
  `SKIP ALL: no release build ...` with the build command when that exe is
  absent, so a Debug suite run scores them SKIP or PASS and never FAIL. To run
  them green, build the staging release first (the same command
  `scripts\launch-upgrade.ps1` runs) and run them as usual:
  `zig build -Dapp-runtime=win32 -Doptimize=ReleaseFast -Dtarget=x86_64-windows-gnu -Dstrip=false --prefix zig-out-release`.
  `build-mode-guard.ps1` section I finds every such script from its source and
  fails one that lacks either half.
- **And build it BEFORE you run an acceptance script, not after** (T1028). The
  same pre-flight now also refuses a `zig-out` exe that is OLDER than the sources
  it would measure: a stale exe that still passes exits 0, and exiting 0 stamps
  the harness guard as having seen code it never saw. See the freshness rule in
  `docs/claude/testing.md` (acceptance: `test\win32\build-fresh-guard.ps1`).
- **Never run or overwrite an installed Ghoztty** — not the installed release
  under `%LOCALAPPDATA%\Programs\Ghoztty`, not an extracted portable copy. This
  is the on-box analog of the `/Applications/Ghoztty.app` rule. Always run the
  freshly built `zig-out\bin\ghoztty.exe`.
- **The installed app is the user's, and only the updater may replace it**
  (T1218; decision D85, 2026-08-31). The rule above used to have a sanctioned
  exception: a morning job swapped `%LOCALAPPDATA%\Programs\Ghoztty` out of a
  repo build so the user got the day's fixes within hours. Asked directly, they
  chose the other thing — *"the terminal should only ever run something that was
  actually published"* — so the exception is gone. The in-app updater taking a
  **published release** is the one path that writes those bytes; the way to get
  today's work to the user is `scripts\daily-publish.ps1` (it pushes the release
  tag; CI builds the release), and their
  terminal then offers the update like it does for every other user.

  This is enforced, not merely documented: `scripts\install-ownership.ps1` holds
  the rule, and `upgrade-ghoztty-windows.ps1` / `launch-upgrade.ps1` **refuse** a
  user-install target (exit 3) rather than defaulting away from it. Those scripts
  still work — pointed at the dev install, `%LOCALAPPDATA%\ghoztty\dev-install`,
  which the loop owns. Acceptance, including the demonstration that the refusal
  fires: `test\win32\install-ownership.ps1` (`-TeethCheck` for the negative
  control). Why it needs a guard rather than a note: a swap that comes back
  succeeds — the terminal keeps working, and the only symptom is a version
  number describing bytes nobody ever released.
- **The portable copies hold published releases only, too** (T1221). The Desktop
  portable (`D:\Users\David\Desktop\Ghoztty-portable-x64`) and the network share
  (`\\homeassistant\share\ghoztty-windows`) answer the D85 question the same
  way the install does, and the share's `Ghoztty-portable-x64.zip` is the
  strongest case of all: it is what a stranger downloads. So a repo build is
  **refused** there (exit 3, `Get-PublishedOnlyDirs` in
  `scripts\install-ownership.ps1`): `deliver-windows-build.ps1` refuses it before
  staging anything, and `upgrade-ghoztty-windows.ps1`'s mirror refuses it per
  location. The one way in is a published release:

  ```powershell
  powershell -NoProfile -File scripts\deliver-windows-build.ps1 -FromRelease latest   # or a win-v* tag
  ```

  which downloads that release's portable zip, delivers its binaries with every
  read-back the script already makes, and publishes **the zip itself, byte for
  byte** (SHA-256 checked) as the share's download - nothing is rebuilt. The
  audit (`-VerifyOnly`, which the claim runs daily) FAILS when the build the
  portable locations agree on is not one a `win-v*` tag carries, and holds them
  to the release's file set rather than a repo build's (no `.pdb`, no
  `ghostty-vt.dll`). Lane A alone delivers. Acceptance: section I of
  `test\win32\deliver-windows-build.ps1`.
- **A debug build announces itself** (T43): its whole caption/tab band is
  tinted warning amber and its title carries `" [DEBUG]"`, so a dev instance is
  never mistaken for the user's installed release. Gated on `Debug`/
  `ReleaseSafe` (the Mac banner's own gate). `GHOZTTY_DEBUG_MARKER=0` turns the
  tint off — the GUI acceptance harness sets it, because those scripts measure
  debug chrome as the proxy for what ships (see
  `docs/design/win32-design-system.md` §2.5).
- **Debug builds link the Console subsystem**, so `std.log` output goes to
  stderr in the shell you launched from, like every other platform — and ALSO
  append `info` and above to `%LOCALAPPDATA%\ghoztty\ghoztty-debug.log` (T1508),
  because the app an acceptance script auto-launches has a stderr nobody
  captures: read that file when a harness says the app answered wrongly. Release
  builds use the GUI subsystem (no console) and append `info` and above to
  `%LOCALAPPDATA%\ghoztty\ghoztty.log` (the two names never collide, T350); add `-Dwindows-console=true` to give a
  release build a console when you need to debug one live.
- **The agent and its pty holders log to `agent.log` in the agent's state dir**
  (T1721): `%LOCALAPPDATA%\ghoztty\local-agent[-debug][-<instance>]\agent.log`
  (+ `agent.log.1`, the same 4 MiB two-generation bound), the Windows spelling
  of the Mac LaunchAgent's `<state dir>/agent.log` redirect. They are spawned
  detached with no std handles, so this file is the only place a replay gap,
  a holder drop or an adoption failure is ever recorded; holder lines carry a
  `holder ` tag after the stamp. stderr is still written too. Acceptance:
  `test\win32\agent-log.ps1`.
- IPC endpoint: the named pipe `\\.\pipe\ghoztty[-debug]-<USERNAME>` — the
  `-debug` suffix is what lets a debug build run alongside the installed
  release. `GHOZTTY_PIPE_SUFFIX` overrides the suffix; `GHOZTTY_IPC_SOCKET`
  (baked into every pane) overrides the whole endpoint, see Instance
  addressability in `docs/claude/cli.md`.
- **A leftover agent no longer fails the build** (T192). The agent outlives the
  app on purpose, so a `ghoztty-agent.exe` left running from `zig-out\bin` by an
  earlier test run holds its own image file open — and Windows will not let
  anything replace a running image, so the install step used to die with
  `unable to update file … AccessDenied` **after `ghoztty.exe` had already
  installed**. That shape is the expensive part: exit 1 over a binary that
  really did change, which reads as "my change did not build" and turns a real
  test result into a suspected stale-binary artifact.

  A build-time host tool (`src/build/install_unlock_main.zig`, wired by
  `InstallUnlock.zig`) now runs ahead of every Windows install step and moves a
  locked destination aside as `<name>.old-<n>`, so the install's own atomic
  rename lands on an empty path; the leftover is deleted by a later build once
  the process holding it exits. Renaming, not killing: a build that terminated
  processes would take a concurrently-running acceptance suite's agent, and its
  live sessions, with it. The move must go through `MoveFileExW` — Zig's
  `std.fs.Dir.rename` opens the source with `GENERIC_WRITE | DELETE`, which a
  running image's share mode denies, so it fails on exactly the file this
  exists for. A still-running process keeps the `ExecutablePath` it was created
  with, so the path-filtered kills below still find it after the move.

  `GHOZTTY_INSTALL_UNLOCK=0` turns the guard off and reproduces the original
  failure from the same tree; acceptance:
  `test\win32\build-locked-artifact.ps1`.

  To stop a repo agent by hand, match on `ExecutablePath`, never on name — the
  installed release runs its own agent from `%LOCALAPPDATA%\Programs\Ghoztty`
  and owns the user's live sessions:

  ```powershell
  Get-CimInstance Win32_Process -Filter "Name='ghoztty-agent.exe'" |
      Where-Object { $_.ExecutablePath -eq 'D:\git\ghoztty\zig-out\bin\ghoztty-agent.exe' } |
      ForEach-Object { Stop-Process -Id $_.ProcessId -Force }
  ```
- **`ghoztty.com` is the CLI entry point from PowerShell/cmd** (T245).
  PowerShell keys its wait-and-redirect decision on the PE subsystem field, so
  `ghoztty +verb > file` against the GUI-subsystem `ghoztty.exe` writes 0 bytes
  silently (`$LASTEXITCODE` stays empty). The build therefore installs
  `ghoztty.com` — the SAME binary with the optional-header Subsystem WORD
  flipped to console (`src/build/patch_subsystem_main.zig`) — as a required
  sibling; PATHEXT resolves `.COM` before `.EXE`, so bare `ghoztty` from
  PowerShell or cmd gets working redirection, pipes, and exit codes (the
  devenv.com pattern). A GUI launch through the twin respawns `ghoztty.exe`
  detached (`runComShimGuiRespawn`), so a shell never blocks on the terminal it
  launched. Do NOT reintroduce a small relay shim: Defender's ML quarantined
  that shape on sight (`src/cli/com_shim.zig` has the story). Scripts calling
  `ghoztty.exe` by explicit path still need pipe capture, or should call the
  `.com`. Acceptance: `test/win32/cli-shim-redirect.ps1`.
  **The MSI does not carry the twin** (T2071): its custom-action DLL derives
  it from the installed `ghoztty.exe` after InstallFiles and deletes it before
  RemoveFiles, with the same `makeConsoleTwin` the build tool uses
  (`src/apprt/win32/console_twin.zig`) - about 20 MB off every download. The
  portable ZIP still ships both. Acceptance: `test/win32/install-console-twin.ps1`.
- The session-persistence agent builds alongside the app as
  `zig-out\bin\ghoztty-agent.exe` (a required sibling of `ghoztty.exe`); its
  state lives under `%LOCALAPPDATA%\ghoztty\local-agent[-debug]\` and it is
  dialed over `\\.\pipe\ghoztty-agent[-debug]-<USERNAME>`. A stale agent from an
  earlier build keeps running by design — see Agent contract & upgrade
  compatibility.
- Release/delivery build (what ships, and what the delivery scripts stage):

  ```powershell
  zig build -Dapp-runtime=win32 -Doptimize=ReleaseFast `
      -Dtarget=x86_64-windows-gnu -Dstrip=false --prefix zig-out-release
  ```

  `-Dstrip=false` is load-bearing: a stripped release build produces
  undebuggable crash dumps. What ships to the USER is a published release
  (`scripts\daily-publish.ps1` pushes the tag, CI builds it, then the in-app updater — see the
  install-ownership rule above). `scripts/launch-upgrade.ps1` (never a
  hand-rolled `Start-Process`) still drives a delivery to the dev install and
  nowhere else (the portable locations take
  published releases only, T1221); `go.md` has the full protocol and the staleness gates.

- **Where a process's CPU goes, without elevation** (T3159):
  `scripts\cpu-sample.ps1 -ProcessId <pid>` (or `-ImagePath <exe>` for every
  process of that exe, holders born mid-run included) is a user-mode
  sampling profiler: on-CPU stacks via dbghelp, symbolized from the `.pdb`
  beside the exe. It is the stand-in for `wpr -start CPU`, which needs admin.
  `perf-baseline.ps1 -SampleAgent` runs it over the agent family for the
  busy flood. Reading and caveats: `docs/design/perf-audit/README.md`.
- **Symbols for a shipped build** (T1936): the packages carry no `.pdb`, so
  every `win-v*` release publishes `Ghoztty-symbols-<version>-x64.zip`, a
  symbol store built by `dist\windows-installer\build-symbols-zip.py`. That
  script refuses an image/PDB pair whose GUID/age differ. To symbolize the
  installed app (or a user's dump or WPR trace), run
  `scripts\fetch-symbols.ps1` and use the `_NT_SYMBOL_PATH` it prints. The
  full recipe is in HACKING.md, "Symbolizing an installed build".
  **Never use a `ghoztty.pdb` found beside the installed exe**: on this box
  the one in `%LOCALAPPDATA%\Programs\Ghoztty` is a 2026-08-31 leftover from
  the retired repo-build swap and matches no released build. cdb reports it
  as `mismatched pdb`; forcing it with `.reload /i` gives confident, wrong
  frame names (png, spirv_cross and ImGui symbols on a GL thread, T2839).

- **Slow over Remote Desktop or on a Cloud PC** (T1950/T1951). With no GPU in
  the session, Ghoztty falls back to the bundled Mesa (`<install>\gl\opengl32.dll`)
  on WARP, so every present is drawn on the CPU and then encoded for the wire.
  Since win-v1.39.10 the app detects that (a software `GL_RENDERER`, or
  `SM_REMOTESESSION`) and enters **low-power rendering**: the focused pane
  presents at up to ~30 fps, other panes at 4, hidden windows not at all, and
  glass, blur, blink and the dim layer are off unless the user's config sets
  them. The log says so (`low-power rendering on: renderer="..."`);
  `GHOZTTY_LOW_POWER=on|off` pins it.

  To find out what a session actually costs, copy `scripts\rdp-perf-probe.ps1`
  to the remote machine and run it there (it is standalone):

  ```powershell
  powershell -NoProfile -ExecutionPolicy Bypass -File rdp-perf-probe.ps1            # snapshot, read-only
  powershell -NoProfile -ExecutionPolicy Bypass -File rdp-perf-probe.ps1 -Measure   # + low-power off vs auto
  ```

  The snapshot reports the session, the adapters, and for each running
  `ghoztty.exe` its version, loaded GL modules (system vs bundled Mesa), CPU in
  cores, busy threads (the WARP pool shows as a crowd at ~10% each), memory,
  windows/panes and the renderer's log lines. `-Measure` starts a separate
  instance (own pipe, agent name and LOCALAPPDATA, persistence off) and records
  fps, swap cost, CPU and echo latency with low-power off and on. Its echo
  figure is the server half of a keystroke only, and it cannot resolve less
  than the `+read alone ms` column. Acceptance: `test\win32\rdp-perf-probe.ps1`.

  What the user can change on the remote side: the group policy "Use hardware
  graphics adapters for all Remote Desktop Services sessions" (real GPU instead
  of WARP), "Prioritize H.264/AVC 444 graphics mode", or better, run Ghoztty
  locally and reach the machine with `ghoztty +new-remote-window`, so only
  terminal bytes cross the wire.


## Reading a graphics driver reset (T4680)

A driver reset is not an app crash: the app stays up and rebuilds, Windows logs
`nvlddmkm` 153 in the **System** log, and there is no dump. An app crash is in
the **Application** log with a dump (`crash-catch.ps1`).

On the first loss the app writes its last graphics calls to its log
(`src/renderer/gl_trace.zig`, always on, one report per 10 s):

```
gpu trace: device lost (guilty) noticed by pane=7868952 at 2027-01-01T02:45:03.952Z marks=51 stalled=1
gpu trace: first stall pane=3279332 op=finish began=2027-01-01T02:45:01.900Z ms=2041
```

`first stall` is the call that hung and the pane it was drawing; `noticed by` is
only whoever asked first. `stalled=0` means no call of ours hung for long, which
points away from our drawing. The times are UTC, as in the System log's XML.

`acceptance-parallel.ps1` prints `GPU RESET ...` with the scripts that were
running, and keeps it in `summary.json`. It never fails a run.

To stage one: `GHOZTTY_GL_SIMULATE_RESET_STALL_MS` with
`GHOZTTY_GL_SIMULATE_RESET_AFTER` (Debug builds; `gl-device-lost.ps1` arm I).

## What is installed on this box, and how to clear it

`scripts\ghoztty-cleanup.ps1` (T1188) is the inventory. Run it before any claim
that this machine is "clean", and read its verdict rather than a memory of which
folders somebody deleted:

```powershell
powershell -NoProfile -File scripts\ghoztty-cleanup.ps1 inventory   # read-only
powershell -NoProfile -File scripts\ghoztty-cleanup.ps1 clean       # proposes, per item
powershell -NoProfile -File scripts\ghoztty-cleanup.ps1 verdict     # exit 0 = accounted for
```

It enumerates every artifact class with its provenance: the four install
locations above, every `zig-out*` prefix in the repo, Apps & Features
registrations, HKCU Run values, the settings key, the user PATH entry, Start
Menu and Startup drops, scheduled tasks, the state directory
(`%LOCALAPPDATA%\ghoztty`, which holds `relay.env` and the DPAPI account store),
live named pipes and running processes.

Three things about it are load-bearing:

- **It never offers `msiexec /x` on a protected product code.** The registered
  "Ghoztty 26.7.502" `{A10466B5-D625-4A80-95D2-8AA648F5086C}` is a ghost whose
  uninstall would delete the LIVE install's files. Protected entries are
  reported with the refusal and never with a command string.
- **Nothing is removed without a per-item yes.** There is no `-Force` and no
  "remove all"; unanswered means keep. `-Answer id=y,id2=n` is the scripted form
  the harness uses.
- **The verdict is about accounting, not emptiness.** An item is accounted for
  when it is gone, permanently protected, or explicitly kept with
  `keep <id> -Reason "<why>"` (recorded in `temp\ghoztty-cleanup-keep.json`, so
  it survives the pane it was printed in). An unaccounted removable artifact is
  the only thing that makes the box dirty. That verdict is the evidence T1179
  records for "no prior Ghoztty".

Acceptance: `test\win32\ghoztty-cleanup.ps1` (guard `ghoztty-cleanup`);
`-NegativeControl` drops the ghost from the protected list and proves it then IS
offered, which is the demonstration that the refusal is real.

## "Which Ghoztty am I running?" — the four version surfaces (T1205)

A Windows upgrade cannot replace a running image, so after an install the FILE
on disk and the PROCESS in front of the user are routinely different builds.
That is normal; the defect was that nothing said so, and four surfaces gave
four different answers. They now mean four distinct things, and each says which
it is:

| Surface | Answers | Where it comes from |
|---|---|---|
| `ghoztty +version` "Running Instance", and the About box | the build THIS window is running | `provenance.collect` over the running process |
| `ghoztty --version` (no instance) | the build of the exe you just invoked | `build_config.version_string` |
| Apps & Features | the release the user downloaded (`1.35.0`) | the MSI's `ARPDISPLAYVERSION` |
| MSI `ProductVersion` (`26.8.3108`) | upgrade sequencing only, never shown | `build-msi.sh`'s `yy.m.dNNN` (NNN = the release's 2-minute slot of the day, T2320) |

Rules that keep them from drifting back together into one lie:

- **Nothing in About may be sourced from a build other than the running one.**
  The original box printed the running process's version beside the ON-DISK
  file's mtime, so a window from yesterday read as freshly updated — the user
  opened About specifically to confirm an install and it told them the
  opposite. The file's date now appears only inside the stale-build paragraph,
  labelled as the other build's.
- **Staleness is two runtime facts, not two version strings**
  (`image_freshness.zig`): the process's creation time versus the exe's
  last-write time. An equal version string does not mean an equal build — this
  branch ships many builds per version — and a version resource is stamped by
  the packaging pipeline rather than by whatever replaced the file.
- **The app volunteers it.** A one-minute timer asks the question and a tray
  balloon says it once per build that appears on disk; clicking it spawns the
  new exe (escaping the job object) and quits this one. Nobody opens About
  unless they already suspect something, so a surface that only answers when
  asked does not close the gap.
- **`ARPDISPLAYVERSION` is what Apps & Features shows; `ProductVersion` is
  what the installer sequences on.** Never make the second one readable by
  changing it — the date-derived number is what guarantees a newer package
  compares greater.

Acceptance: `test\win32\ipc-version.ps1` section 2b moves the on-disk exe's
timestamp past the running process's start and asserts the notice appears, then
restores it and asserts the notice goes away (its own negative control).
Sections A20–A22 of `test\win32\release-artifacts.ps1` hold the ARP wiring
statically; the live proof is the package read-back inside `build-msi.sh`,
which needs Docker.

**And the installer itself is walked, on this box, with a real `msiexec`**
(T1299). `test\win32\install-walkthrough.ps1` downloads the newest PUBLISHED
`win-v*` package, runs it through `scripts\msi-test-identity.ps1` - which gives
it its own ProductCode, UpgradeCode, install directory, component GUIDs and
Start Menu name, so nothing it does can reach the user's Ghoztty - and then
installs it, upgrades it, re-runs it at the same version, tries an older package
over it and uninstalls it, asserting the OUTCOME each time (files, PATH entry,
shortcut, Apps & Features version, a terminal window that opens) rather than
msiexec's exit code. No Docker and no rebuild: the subject is the bytes that
were published. `-Msi <path>` walks a local package instead, `-TeethCheck`
proves the refusal that keeps it off the user's product goes red, and a case the
package predates - a release older than the feature under test - is named and
skipped rather than asserted either way. Its `guard-due.ps1` row is advisory for
the reason `release-artifacts-packaging` is: this box cannot build a package, so
the newest release is by definition the world before the edit that made the row
due.
