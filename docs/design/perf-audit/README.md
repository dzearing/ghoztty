# Windows performance audit (T2957)

This folder holds the performance audit of the Windows port: the measured
baselines, and the audit write-ups (`audit-N.md`, from T2965 onward).

## The baseline

`scripts\perf-baseline.ps1` measures, on the hidden test desktop and never
against an installed Ghoztty:

| Phase | What | How |
|---|---|---|
| `idle` | app CPU (% of one core), context switches/s, GPU engine %, memory | 1 window 1400x900, 1 cmd pane at its prompt, 10 s settle, then 60 s |
| `busy` | wall time, app CPU, GPU engine % while a pane prints 64 MB; `busy.perf` (the app's own counters) and `busy.wakeup_attribution` (CPU and context switches by thread) | a `+split` pane running `type` of a generated file, timed to a marker file; the busy app runs under `GHOZTTY_PERF=1` (T3059) |
| `resize` | app CPU and GPU engine % during resizes | `SetWindowPos` to a new size every 50 ms for 8 s |
| `busy_agent`, `resize_agent` | the same two spans through the session agent, the default pane type (`session-persistence` defaults to true); `busy_agent.agent` is the agent processes' CPU and `busy_agent.perf.agent_feed` the `termio/Remote.zig` feed counters | `-BusyPath both` (the default, T3302) runs the busy phase twice: persistence off into `busy`/`resize`, then on into these keys. `-BusyPath exec` or `agent` runs one. Before T3302 a baseline measured the local pty path only (PA-C22) |
| `cycle` | private bytes, working set, handles, GDI/USER objects, threads, GPU memory, child processes | at start, with 10 panes over 3 tabs, after closing them all; twice |
| `viewer` | the WebView2 tree (every `msedgewebview2.exe` under the app, by `--type=` role): process count, private bytes, CPU; app private bytes and GDI/USER growth; the residual tree and app leak after closing | 1 terminal plus 3 viewers split beside it (a 60-section markdown file, `git-status:` on a scratch repo, a static page from a loopback listener); `open` = 60 s shown; `hidden` = a new tab over them for 60 s; `after_close` = every viewer closed, the tree every 10 s for 90 s (T3033) |
| `agent` | `ghoztty-agent.exe` idle CPU, memory per session, handles across detach/attach | persistence on, 4 extra sessions, 3 app kill/relaunch cycles |

Each number in the JSON sits beside a `method` string. A number the box could
not read is `null` with a `*_reason` field. Each build runs in its own child
process under `Set-GhozttyTestIsolation -ReleaseSandbox`: a private app pipe,
a private agent lineage, and a private `LOCALAPPDATA`. That isolation applies
to the Debug build as well, so the agent being measured is always the run's
own.

```powershell
# both builds (zig-out Debug, and zig-out-release ReleaseFast) -> one JSON
powershell -NoProfile -File scripts\perf-baseline.ps1 -Out temp\perf.json
# one build or one phase
powershell -NoProfile -File scripts\perf-baseline.ps1 -Build Release -Phase cycle
# repeatability / regression: every metric of b against a, within tolerance
powershell -NoProfile -File scripts\perf-baseline.ps1 -Compare docs\design\perf-audit\baseline-1.json,temp\perf.json
```

The ReleaseFast build is the launch-upgrade staging build:
`zig build -Dapp-runtime=win32 -Doptimize=ReleaseFast -Dtarget=x86_64-windows-gnu -Dstrip=false --prefix zig-out-release`.
Rebuild it at the commit you are measuring. The script runs whatever binary
is there, and the JSON records which version that was.

The tolerances are in the script, and every JSON carries a copy. CPU and GPU
engine time are noisy: their tolerance is ±50-75% relative, with a small
absolute floor. Idle CPU has its own floor (`idle_cpu_pct`, ±0.05 points, two
clock ticks over 60 s; T3111), because at a few tenths of a percent the busy
floor of 0.5 let a 7x rise pass. Memory has ±15%. Handle and object counts
have ±10%.

### Busy is a median of three (T3080)

One release build read 27.9 s then 13.7 s of busy CPU (T2971), and 8.9 /
10.2 / 13.4 s in one morning (T3880). A single busy run is one draw, so an
audit that compared single runs reported regressions that were not there
(audit-5's 2.3x). The busy span and the resize after it now run
`-BusyRepeats` times (default 3), each in a fresh app. Every scalar in
`busy` and `resize` is the **median**. `busy.runs` lists each run.
`busy.spread` gives each metric's min, max and `<metric>_spread_pct`, which
is (max - min) / median. `box_other_cpu_pct_max` is what other processes
burned over the span, as a percent of all cores.

- **The smallest effect the busy phase can resolve is that run's
  `cpu_s_spread_pct`.** If two builds' median CPU differs by less, the
  difference is noise. On a quiet box (other load about 11%) the spread was
  2.1% for `cpu_s`, 8.7% for `cpu_cycle_s` and 11% for `wall_s`
  (`temp\T3080-busy3.json`, 2026-12-08).
- `-Compare` widens a busy or resize metric's tolerance to the larger of the
  two documents' measured spread when that is wider than the family's, and
  tags the row `run spread N%`. A document with no repeats (baselines 1-9)
  is named `SINGLE-RUN BUSY`. Re-measure it before calling a busy change a
  regression.
- `MISSING` rows (a's metrics that b never measured, e.g. a busy-only b) are
  counted apart from the OUT count. Before T3080 they were added to it, which
  printed "191 of 11 metrics".

### Reading busy.perf (T3059)

The busy app runs under `GHOZTTY_PERF=1` and `busy.perf` is parsed from the
counter lines it logs over the busy span (Debug: its stderr; release: the
sandbox `ghoztty.log`). Each line is a rate over a window of at least 1 s.

| Field | Source | Meaning |
|---|---|---|
| `reads_per_s`, `batches_per_s`, `pty_kb_per_s` | `perf pty` (`termio/Exec.zig`) | the pty reader's `ReadFile` calls, parse batches and bytes per second; mean over the busy pane's windows |
| `coalesce_waits_per_s` | `coalesce_waits_per_s=` on the same line (T3060) | the reader's coalescing waits per second; null on a build that predates them (parsed since T3302) |
| `bytes_per_batch` | the same lines | total bytes / total batches: how much output each terminal-lock round parses |
| `queue_render_per_s` | `perf queue_render_per_s` (`termio/stream_handler.zig`) | render requests per second from the busiest stream handler |
| `render_notifies_per_s` | `notifies_per_s=` on the same line (T3061) | the wakeups those requests actually posted after coalescing (`renderer/wake_coalesce.zig`); before T3061 every request posted one, and the field is null on such a build. Under a flood it should sit near `renderer_wakeups_per_s`, not near `queue_render_per_s` |
| `renderer_wakeups_per_s` | `perf wakeups_per_s` (`renderer/Thread.zig`) | renderer thread wakeups per second; the MEDIAN over all renderer threads' windows, so the idle anchor pane does not drag it |
| `fps`, `fps_max_gap_ms` | `perf pane= fps=` (`renderer/OpenGL.zig`) | frames per second and the longest gap between frames, from the pane with the most windows |
| `agent_feed.*` | `perf agent_feed` (`termio/Remote.zig`) | in `busy_agent.perf` (persistence on; T3302): the agent data lane's kB, slices, feeds per second and its parse/lock/work/yield ms per second |
| `windows.*` | | how many counter windows each figure is built from (not compared) |

`-Compare` checks every `busy.perf` and `busy_agent.perf` rate against the `perf_rate` tolerance
(±35%, floor 5); `fps_max_gap_ms` and the window counts are not compared.
A pre-T3302 document measured with `-BusyPersistence` kept its agent-path run
under `busy`; `-Compare` scores it as `busy_agent` and prints `DEFINITION
CHANGED`, and a busy path only one document measured prints `BUSY PATH`.
`busy.wakeup_attribution` has the same shape as the idle one: per-thread
context switches and cycles over the busy span, grouped by thread name
(`io-reader`, `renderer`, `main`) or start module.

First reading (2026-11-17, 64 MB ASCII, both builds): about 29-31k reads/s at
about 94 bytes a batch, 29-32k `queue_render` calls/s, ~118 renderer wakeups/s
and ~119 fps. The `io-reader` threads carry about 27k of the ~31k context
switches/s, which confirms that the reader's per-batch syscalls explain the
busy wakeup rate (PA-C03, PA-C04).

### Reading idle CPU (T3111)

Windows charges `cpu_pct` (user + kernel time) in whole clock ticks of
15.625 ms to whatever thread the tick interrupts. Over the 60 s idle span one
tick is 0.026%, so an idle `cpu_pct` of 0.03 is ONE tick and 0.21 is eight: a
count of samples, not a measurement. `cpu_ticks` prints that count.
`cpu_cycle_pct` (and `mcycles_per_s`, per thread in
`wakeup_attribution.top_threads_by_cycles` / `by_group_cycles`) comes from the
exact cycle counter and is the number to compare. `timer_resolution_ms` is the
system clock interval at both ends of the span: another process's
`timeBeginPeriod(1)` changes it from 15.6 to 1 ms.

**Baselines 1-3 read user time only.** Until T3111 the reader took
`CreateTime + UserTime` for `user + kernel` (offset 0x20 of the process record
is CreateTime), so their `cpu_pct` and `cpu_s` leave kernel time out. Compare
CPU against a T3111-or-later JSON only.

### Idle CPU across sessions: the reference arm (T3242)

Exact cycles fixed the tick problem, not the box. The same 11-15 ReleaseFast
binary read 0.50-0.55% `cpu_cycle_pct` that day and 0.69-0.74% on 11-18
(`t3234/old-*.json`), and a baseline-to-baseline compare filed that drift as
a P1 regression (T3234). So **absolute idle CPU is only compared inside one
session**:

- `-Compare` treats two documents as one session when they were generated
  within 2 hours of each other on the same boot (`boot_time`, recorded since
  T3242). Across sessions every `idle_cpu_pct` row (the app's idle phase and
  the agent's idle) prints as `XSESS` with the verdict it would have had, is
  not scored, and a `CROSS-SESSION` line says how many and what to do.
- To judge idle across sessions, measure with a **reference arm**:
  `-Build Release -Phase idle -ReferenceExe <repo>\zig-out-<name>\bin\ghoztty.exe`,
  a pinned build of a known commit inside this repo (the test-desktop
  cleanup stops nothing outside it, T3880). The idle phase then runs head,
  ref, head, ref, ... (`-ReferenceRounds`, default 3 per arm), each a fresh
  app with the same settle and span, and records `idle.vs_reference`: both
  medians, each arm's round-to-round spread, and `cycle_ratio` /
  `wakeups_ratio` (head / ref). The box's drift divides out of the ratio, so
  `-Compare` scores the ratios across sessions (`ref_ratio`, floor ±0.15,
  widened to both arms' measured spread). Two documents that pinned
  different reference exes (`reference_sha256`) are `XREF`, not scored.
- The arm is noisy at idle: on 2026-12-13 a 2 x 30 s arm read 1.06 then 1.52
  for the SAME two binaries back to back, one ref round reading 0.09% beside
  0.69%. That is why the default is 3 rounds (a median of 3 resists one bad
  round) and why `-Compare` names any arm whose rounds disagree by more than
  half their median (`NOISY ARM`).

### Where the CPU goes: sampled stacks (T3159)

`wpr -start CPU` needs an elevated shell, and the loop never has one.
`scripts\cpu-sample.ps1` is a user-mode sampling profiler that needs only
same-user access. On each tick it finds the threads that are on a CPU right
now (their cycle counter moves across a 30 us probe), suspends them, walks
their stacks with dbghelp against the `.pdb` beside the exe, and counts one
tick per walk. It reports top self functions, inclusive functions, source
lines, threads and stacks per process, plus a folded-stack file for a flame
graph.

```powershell
# the agent family (daemon + the busy pane's holder) over the busy flood
powershell -NoProfile -File scripts\perf-baseline.ps1 -Build Release -Phase busy -BusyPersistence -SampleAgent temp\agent-prof.json
# any process, standalone
powershell -NoProfile -File scripts\cpu-sample.ps1 -ProcessId 1234 -Seconds 20 -Out temp\prof.json -Folded temp\prof.folded
```

A sampled run's busy wall and CPU are perturbed, so never compare them
against a baseline. `-Mode cycles` is the first design. It charges every
thread's cycles to wherever that thread is parked, so relay code that runs
short bursts and then blocks reads as "all waiting". Use it only for
comparison. Acceptance: `test\win32\cpu-sample.ps1`.

First finding: the agent's own code is ~3% of its flood CPU. The rest is
per-message kernel cost: one message per ~113-byte ConPTY line, at every hop.
That is T3236.

## Files

- `baseline-1.json` is the first baseline (T2958, commit 4d1e6a270, both builds).
- `baseline-1-repeat.json` is a second run made straight after it. In the
  `-Compare` of the two, all 198 metrics are within tolerance. The leak deltas
  needed their own family (`delta_mb`), because the two runs read 27.3 MB and
  36.1 MB for the same delta. The script carries that family; the JSON
  files' own tolerance block predates it. Under T3111's tighter idle floor
  the two disagree on idle CPU (release 0.03 vs 0.18, debug 0.34 vs 0.13):
  the same code gave 1 and 7 clock ticks.
- `baseline-2.json` is the audit-2 baseline (T3072, commit 879fba35a, both
  builds). Against baseline-1, 42 of 198 metrics are out of tolerance, all of
  them better. See `audit-2.md`.
- `baseline-3.json` is the audit-3 baseline (T3101, commit d0d874326, both
  builds). It is the first with the per-thread and residue census (T2989) and
  the settled-cycle slope and Debug leak report (T3005). Against baseline-2,
  12 of 198 metrics are out of tolerance: 9 better, 3 worse. The worse ones are
  +12 idle threads (T3105's IPC listeners, T3152) and USER objects
  (T3153). See `audit-3.md`.
- `baseline-4.json` is the audit-4 baseline (T3151, commit 424c9e5ab, both
  builds), and the first with kernel time and cycle counts (T3111). Against
  baseline-3, 28 of 398 metrics are out of tolerance. Busy wakeups fell about
  8x (T3060/T3061) and cycle memory fell 60-100 MB. Idle app cycles (T3234)
  and the agent's idle CPU and release memory (T3235) are worse. See
  `audit-4.md`.
- `baseline-5.json` is the audit-5 baseline (T3316, commit 5eaac0760a, both
  builds). Against baseline-4, 42 of 536 metrics are out of tolerance. Idle
  and agent idle CPU are better (the agent's fell about 5x, T3235). Busy CPU
  read worse but did not reproduce in interleaved same-day runs (T3880:
  baseline-4's number was a low draw). The viewer-open growth that also read
  worse (T3881) was T3169's control tab inside the
  number: since T3169, compare viewer growth across documents with
  `growth_vs_warm`, which `-Compare` does on its own for a pre-T3169 `a`.
  See `audit-5.md`.
- `baseline-6.json` to `baseline-8.json` are the audit-6 (T3877), audit-7
  (T4138) and audit-8 (T4194, commit 5ff1a09fa7) baselines; each
  `audit-N.md` carries its `-Compare` against the one before. Baselines 7
  and 8 ran with the display off, so their busy and resize rows compare only
  with each other (T4195).
- `baseline-9.json` to `baseline-11.json` are the audit-9 (T4202), audit-10
  (T4218) and audit-11 (T4238, commit d7f785e597) baselines. Baseline-11 is
  the first that T3116's display check guarantees ran with the display lit,
  so compare its busy CPU with an earlier one only after re-measuring that one
  lit (T4260).
- `audit-1.md` to `audit-11.md` are the audit write-ups; `audit-N/` holds each
  area's detail.

What baseline-1 already shows. These numbers are measured, not explained;
explaining them is the area audits' job:

- about 323 MB private with one idle pane, in Debug and ReleaseFast alike
- about 54 app threads per terminal pane (611 with 10 panes)
- the first open/close of 10 panes leaves about 825 MB behind; the second
  leaves 27-36 MB
- 64 MB of `type` output takes about 30 s (about 2 MB/s)
- 160-210 context switches/s at idle
- the agent: about 19 MB per session, plus 60-76 MB in the session's console
  and shell processes
