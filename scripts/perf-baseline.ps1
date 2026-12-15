# T2958 (step 1 of the T2957 performance audit): a repeatable baseline of what
# the Windows port costs - CPU idle and busy, memory and handle growth over a
# pane/tab open-close cycle, GPU memory and engine time, and the agent on its
# own - written as JSON with the METHOD beside every number, so a re-audit is
# a rerun and a diff rather than hand work.
#
# WHERE IT RUNS. Only on the hidden test desktop (test\win32\lib\TestDesktop.ps1),
# never the user's, and only against builds in this repo: zig-out (Debug) and
# zig-out-release (ReleaseFast, built by the command printed when it is
# missing). Every run takes all the isolating knobs (Set-GhozttyTestIsolation
# -ReleaseSandbox: private app pipe, private agent lineage, private
# LOCALAPPDATA) - for the Debug build too, so the agent measured is this run's
# and no other harness's. The installed Ghoztty is never touched.
#
# WHAT IT MEASURES (each phase is one fresh app):
#   idle    1 window, 1 pane at a cmd prompt, 10 s settle, then -IdleSeconds:
#           app CPU (% of one core), context switches/s (the wakeup rate,
#           summed over the app's threads from SystemProcessInformation), and
#           GPU engine utilisation. The wakeups are then split by thread
#           (T2989): the top 10 threads and every switch grouped by the
#           module the thread started in plus its name, and a census of the
#           kernel handle types, window classes and thread groups it holds.
#   busy   a pane that `type`s a generated -BusyMB file: wall time, app CPU
#           seconds and % of one core, GPU engine %; then -ResizeSeconds of
#           window resizes, same counters. The busy app runs under
#           GHOZTTY_PERF=1 and busy.perf is its own counter lines over the
#           span (T3059: pty reads and batches per second, bytes per batch,
#           queue_render, renderer wakeups, fps), with busy CPU and context
#           switches split by thread as for idle.
#           T3302: -BusyPath both (the default) runs all of it twice - once
#           persistence off (busy, resize) and once through the session
#           agent (busy_agent, resize_agent), the default pane type, whose
#           busy_agent.perf.agent_feed carries the Remote.zig feed counters.
#   cycle   private bytes, working set, kernel/GDI/USER handles, threads, GPU
#           dedicated+shared memory and descendant processes: at start, after
#           10 panes over 3 tabs, after closing them all - twice, so the
#           first-cycle one-time costs (atlases, arenas) are separated from
#           what each cycle leaves behind. The residue is broken down by
#           kind (T2989): kernel handles by type, windows by class, threads
#           by group, and the USER objects that are not windows.
#           Then (T3005) warm-up cycles until two in a row are quiet, a
#           per-cycle SLOPE over -SettledCycles more (fill vs leak), a
#           closed-and-idle sample, a committed-memory split by owner
#           (heap / GPU write-combined pool / other, VirtualQueryEx), and on
#           Debug the DebugAllocator's leak report at a clean quit.
#           -AppEnv NAME=VALUE sets app env for A/B runs. Every launch's
#           own environment block is read back (T3231) into app_env_reached,
#           and a knob that did not reach the app fails the run.
#   viewer  (T3033) one terminal plus three viewers split beside it - a
#           markdown file, git-status: on a scratch repo, a static page from a
#           loopback listener. open: the WebView2 tree (every msedgewebview2.exe
#           under the app, by --type= role) process count and private bytes,
#           app private bytes and GDI/USER growth, CPU over
#           -ViewerVisibleSeconds shown; hidden: a new tab over them, CPU and
#           private bytes over -ViewerHiddenSeconds; after_close: every viewer
#           closed, the tree every 10 s for -ViewerCloseSeconds (residual) and
#           the app's leak against before the first viewer. Since T3169 a
#           terminal-only CONTROL tab is opened and closed first (warm_base),
#           so viewer_leak excludes the covering tab's GL driver arena, and an
#           attribution block splits open/leak by region class, private_rw
#           allocation, and window/handle/thread kind. Since T3173 a restored
#           arm relaunches the three viewers as one window of three tabs (the
#           middle one active) and counts renderers after the restore and after
#           revealing one tab: T3036's "renderer count = viewers ever shown"
#           (1, then 2). A mismatch is an error, so the run exits 1.
#           Since T3174 a fourth viewer is a heavy live page (large DOM,
#           images, timers, an animation), the tree at open/hidden/after_close
#           also carries working set and private working set (whole tree and
#           renderers), and hidden.suspended says per viewer whether the app
#           logged its page suspended during the span (Debug builds).
#           Since T3198 a hidden_writer span follows hidden: still hidden,
#           the markdown file rewritten 10x/s for -ViewerWriterSeconds, app +
#           tree + renderer CPU against the quiet hidden span, and (Debug)
#           the markdown pane's render/owed log counts.
#           Since T3217 a large_patch span (after the repeat rounds) opens
#           git-status: on a repo whose big.txt carries a ~5 MB change
#           (-LargePatchLines) and records app private bytes before, at the
#           peak while the patch is pushed, and settled after (retained_mb).
#           Since T3219 a card_slide span follows the open span: the
#           markdown viewer (compact, under 720 DIP) has its contents card
#           slid in and out -ViewerSlideRounds times by posted clicks on its
#           nav bar's contents button, and app threads, private bytes and
#           GPU memory are sampled settled before and after (delta). T3040
#           releases the slide's compositor host when each slide ends, so
#           the delta is ~0; -AppEnv GHOZTTY_COMP_SHARED_DEVICE=0 is the
#           negative control.
#   agent  session persistence on: ghoztty-agent.exe idle CPU and wakeups,
#           private bytes per hosted session, and its handles/threads across
#           -AttachCycles app kill (detach) / relaunch (re-attach) cycles.
#   anim    (T3123) 3 panes side by side at 1400x900; one warm-up round then
#           -AnimRounds rounds of: hero mode on and off (ctrl+shift+space),
#           a divider drag past the fold point and back (the stack fold and
#           unfold glides), and a grab-handle drag of a pane (the drag
#           ghost). A settled sample after each round: what an animation
#           keeps once it has LANDED (T3001's snapshot copies) shows as
#           private_mb growth per round. Each animation's own evidence
#           (hero showed 1 pane, the fold showed 2, the ghost came up) is
#           recorded per round, so a round where it never ran is named.
#
# A metric the box cannot read is null with a reason, never a guess.
#
# USAGE
#   powershell -NoProfile -File scripts\perf-baseline.ps1                       # both builds -> temp\perf-baseline-<stamp>.json
#   powershell -NoProfile -File scripts\perf-baseline.ps1 -Build Debug -Out x.json
#   powershell -NoProfile -File scripts\perf-baseline.ps1 -Compare a.json,b.json  # repeatability / regression diff
#   powershell -NoProfile -File scripts\perf-baseline.ps1 -Build Release -Phase idle -ReferenceExe zig-out-<name>\bin\ghoztty.exe
#       # idle against a pinned exe interleaved in this session (T3242): the only idle CPU -Compare scores across sessions
#
# -Compare exits 0 when every metric of b is within the stated tolerance of a,
# 1 otherwise, and prints one row per metric. The tolerances are in
# $script:Tolerance below and are written into every JSON it emits.
param(
    [ValidateSet('Both', 'Debug', 'Release')][string]$Build = 'Both',
    [string]$Out,
    [int]$IdleSeconds = 60,
    [int]$BusyMB = 64,
    # ascii: 108-char ASCII lines (a handful of glyphs, warm atlas after the
    # first screen). cjk: every CJK unified ideograph in turn, so nearly every
    # cell is a glyph the atlas has not seen - the font-atlas upload load
    # (T2973). The cjk file is written UTF-8 and typed under `chcp 65001`.
    [ValidateSet('ascii', 'cjk')][string]$BusyText = 'ascii',
    # T3080: run the busy span (and the resize after it) this many times, each
    # in a fresh app, and record the median plus the spread. One release build
    # read 27.9 s then 13.7 s of busy CPU (T2971): a single draw cannot judge
    # a per-frame fix. -BusyRepeats 1 is the old single run.
    [int]$BusyRepeats = 3,
    [int]$ResizeSeconds = 8,
    [int]$AgentSessions = 4,
    [int]$AttachCycles = 3,
    # T3033: the viewer phase's three spans - shown and idle, in a background
    # tab, and after closing every viewer (the residual WebView2 tree).
    [int]$ViewerVisibleSeconds = 60,
    [int]$ViewerHiddenSeconds = 60,
    [int]$ViewerCloseSeconds = 90,
    # T3198: the hidden_writer span (0 skips it): the hidden markdown viewer's
    # file rewritten 10x/s for this long.
    [int]$ViewerWriterSeconds = 30,
    # T3169: open/close the three viewers this many MORE times after
    # after_close (no hidden span), so a residue is told apart as one-time
    # warm-up (later cycles ~0) or a per-open leak (each cycle adds it again).
    [int]$ViewerRepeatCycles = 2,
    # T3217: the large_patch span's big.txt rewrite, in 100-char lines (the
    # default is a ~5 MB patch; the app caps a patch at 8 MB).
    [int]$LargePatchLines = 50000,
    # T3219: the card_slide span's rounds (0 skips it): the compact markdown
    # viewer's contents card slid in and back out this many times.
    [int]$ViewerSlideRounds = 3,
    # T3123: the anim phase's measured rounds (after one warm-up round). Each
    # round toggles hero mode on and off, folds and unfolds a stacked pane by
    # its divider, and drags a pane by its grab handle.
    [int]$AnimRounds = 4,
    # all | idle | busy | cycle | viewer | agent | anim, comma-separated or as an array
    [string[]]$Phase = @('all'),
    # The cycle phase's panes: mixed (3 tabs holding 4+3+3, the baseline
    # shape), tabs (10 tabs of one pane), splits (one tab of 10) or one (a
    # single split, 2 panes). An A/B knob for a residue that may follow tabs,
    # panes, or only the first pane ever opened (T2976).
    [ValidateSet('mixed', 'tabs', 'splits', 'one')][string]$CycleShape = 'mixed',
    # T3232: how many panes the 'splits' shape opens in its one tab (the
    # original pane plus N-1 splits), for a per-pane cost curve: run it at
    # 2, 5 and 10 and divide the open1 growth by N-1.
    [ValidateRange(2, 16)][int]$CyclePanes = 10,
    # T3005: after the two classic cycles, keep cycling until two in a row
    # each grow private bytes and GPU memory by <= -SettleBudgetMB (cap
    # -CycleMaxWarmup), then measure -SettledCycles more and report the
    # per-cycle SLOPE: ~0 is bounded fill, a steady climb is a leak.
    # -SettledCycles 0 is the old two-cycle phase.
    [int]$SettledCycles = 5,
    [int]$CycleMaxWarmup = 8,
    [double]$SettleBudgetMB = 2.0,
    # A closed-and-idle sample this long after the last cycle: does what the
    # cycles left get trimmed back while nothing happens?
    [int]$CycleIdleSeconds = 30,
    # NAME=VALUE pairs set in the app's environment, for A/B runs
    # (GHOZTTY_COMP_PRESENT=0 and friends). Recorded in the JSON.
    [string[]]$AppEnv = @(),
    # T3157: extra app command-line arguments (--cursor-style-blink=false and
    # friends), for config A/B runs. Recorded in the JSON.
    [string[]]$AppArg = @(),
    # T3302 (PA-C22): which output paths the busy phase measures. 'both'
    # (the default) runs it twice - persistence off (busy, resize: the
    # termio/Exec.zig reader) and persistence on (busy_agent, resize_agent:
    # the session agent and termio/Remote.zig, which is the DEFAULT pane
    # type, config session-persistence = true). Before T3302 a baseline
    # measured the Exec path only, so the path most panes take had no busy
    # row and a regression there could not trip -Compare.
    [ValidateSet('both', 'exec', 'agent')][string]$BusyPath = 'both',
    # T3016: the old opt-in for the agent path. Kept as -BusyPath agent.
    [switch]$BusyPersistence,
    # T3159: with -BusyPath agent (or -BusyPersistence), run scripts\cpu-sample.ps1 over every
    # ghoztty-agent.exe of this build (daemon + the busy pane's holder) for
    # the busy span and write its report here. Sampling suspends the agent's
    # threads ~500 times a second, so a sampled run's wall time is not a
    # baseline number - leave it off for those.
    [string]$SampleAgent,
    [string[]]$Compare,
    # T3111: measure this ghoztty.exe instead of the build's zig-out folder -
    # an A/B against an older commit built into its own prefix. Only with
    # -Build Debug or -Build Release, and it must be a zig-out* build tree
    # INSIDE this repo (copy a worktree's prefix to zig-out-<name>\): the
    # test-desktop cleanup refuses to stop any exe outside it (T3880).
    [string]$Exe,
    # T3242: the idle phase's REFERENCE ARM. Idle CPU drifts with the box
    # (P/E-core placement, background load): the same 11-15 binary read 0.50%
    # cycle CPU that day and 0.69-0.74% on 11-18, which T3234 filed as a P1
    # regression. With this set the idle phase measures this pinned exe (a
    # zig-out*\bin\ghoztty.exe build tree of a known commit, same rule as
    # -Exe) interleaved with the measured one in the same session - head,
    # ref, head, ref, head, ref for -ReferenceRounds 3 - and records
    # idle.vs_reference: both medians, each arm's spread, and head/ref
    # ratios, which -Compare scores across sessions where it refuses to score
    # the absolute numbers. 3 rounds, not 2: one ref round of the same
    # binary read 0.09% beside 0.69% (2026-12-13), and a median of two is a
    # mean that one such round drags 50%.
    [string]$ReferenceExe,
    [ValidateRange(1, 7)][int]$ReferenceRounds = 3,
    # T3111: check the CPU-time reader against Get-Process and exit.
    [switch]$SelfTest,
    # T3880: print the ghoztty.exe this run would measure and exit, launching
    # nothing - how test\win32\perf-baseline-reader.ps1 proves -Exe is honoured.
    [switch]$PrintExe,
    # T3116: measure even with the display off or dimmed. With the monitor
    # asleep every present is OCCLUDED and the GL driver spin-waits in its
    # swap: on 2026-12-09 the same release binary read 54.6% resize CPU with
    # the display lit and 343% asleep. A run without this switch refuses to
    # start on a dark display and flags one that went dark under it.
    [switch]$AllowDisplayOff
)

$ErrorActionPreference = 'Stop'
$Phase = @($Phase | ForEach-Object { "$_" -split ',' } | ForEach-Object { $_.Trim() } | Where-Object { $_ })
$bad = @($Phase | Where-Object { @('all', 'idle', 'busy', 'cycle', 'viewer', 'agent', 'anim') -notcontains $_ })
if ($bad.Count) { Write-Host "unknown -Phase: $($bad -join ',')"; exit 2 }
$AppEnv = @($AppEnv | ForEach-Object { "$_" -split ',' } | ForEach-Object { $_.Trim() } | Where-Object { $_ })
$AppArg = @($AppArg | ForEach-Object { "$_" -split ',' } | ForEach-Object { $_.Trim() } | Where-Object { $_ })
foreach ($x in $AppArg) { if ($x -notmatch '^--[a-z]') { Write-Host "bad -AppArg entry (want --name=value): $x"; exit 2 } }
$appEnvMap = [ordered]@{}
foreach ($kv in $AppEnv) {
    if ($kv -notmatch '^([A-Za-z_][A-Za-z0-9_]*)=(.*)$') { Write-Host "bad -AppEnv entry (want NAME=VALUE): $kv"; exit 2 }
    $appEnvMap[$Matches[1]] = $Matches[2]
}
$repo = Split-Path $PSScriptRoot -Parent
$lib = Join-Path $repo 'test\win32\lib'

# Relative tolerance and absolute floor per metric family: b is within when
# |b - a| <= max(abs, rel * |a|). Wide on CPU and GPU engine time (scheduler
# and DWM noise), tight on handle and object counts.
$script:Tolerance = [ordered]@{
    cpu_pct       = @{ rel = 0.50; abs = 0.5;  note = 'percent of one core' }
    # T3111: an idle app runs at a few tenths of a percent, so the 0.5 floor
    # above let 0.03% -> 0.21% (7x) pass as "within tolerance". The idle floor
    # is two clock ticks over the 60 s span (2 x 15.6 ms / 60 s = 0.052%).
    idle_cpu_pct  = @{ rel = 0.50; abs = 0.05; note = 'idle percent of one core: floor of two clock ticks over 60 s' }
    wakeups       = @{ rel = 0.35; abs = 20;   note = 'context switches per second' }
    seconds       = @{ rel = 0.30; abs = 0.5;  note = 'wall or CPU seconds' }
    mb            = @{ rel = 0.15; abs = 5;    note = 'megabytes' }
    delta_mb      = @{ rel = 0.50; abs = 15;   note = 'megabytes left behind by an open/close cycle: a difference of two readings, so it carries the noise of both (run1 27.3 vs run2 36.1 MB on 2026-11-14)' }
    gpu_mb        = @{ rel = 0.20; abs = 5;    note = 'GPU megabytes' }
    gpu_pct       = @{ rel = 0.75; abs = 3;    note = 'GPU engine percent' }
    handles       = @{ rel = 0.10; abs = 30;   note = 'kernel handles' }
    objects       = @{ rel = 0.10; abs = 10;   note = 'GDI or USER objects' }
    # T3123: what the anim phase's rounds leave behind, counted exactly. HEAD
    # read +9 then +1 on two runs; a build keeping each pane's snapshot DIB
    # read +12, which the objects floor of 10 would pass.
    object_delta  = @{ rel = 0.00; abs = 1;    note = 'GDI objects an animation round left behind: exact counts, one per pane that kept its snapshot' }
    threads       = @{ rel = 0.15; abs = 3;    note = 'threads' }
    count         = @{ rel = 0.00; abs = 1;    note = 'process or session counts' }
    # T3217: what a diff pane keeps after showing a ~5 MB patch (T3039 drops
    # every copy once the page has it); its own criterion is 1 MB.
    patch_retained_mb = @{ rel = 0.00; abs = 1; note = 'megabytes a diff pane kept after showing a multi-megabyte patch (viewer.large_patch.retained_mb): T3039''s criterion is within 1 MB' }
    perf_rate     = @{ rel = 0.35; abs = 5;    note = 'the app''s GHOZTTY_PERF counters (reads, batches, renders, wakeups, fps per second; bytes per batch): rates set by the scheduler as much as by the code, so the wakeups tolerance' }
    # T3242: head/reference ratios from the idle phase's reference arm. The
    # box's drift divides out, so these are what crosses sessions. T3234's
    # same-bytes interleave read 1.02-1.04 head/ref (0.716/0.686, 0.748/0.736).
    ref_ratio     = @{ rel = 0.00; abs = 0.15; note = 'head / reference ratio from the idle reference arm (T3242): run interleaved in one session, so box drift divides out' }
}

# T3242: absolute idle CPU is only comparable inside one session. Two
# documents are the same session when both were generated within this many
# hours of each other and on the same boot (when both record it).
$script:SessionHours = 2.0

# ---------------------------------------------------------------- compare
function Get-MetricFamily([string]$Path) {
    $leaf = ($Path -split '\.')[-1]
    # T3059: the app's own GHOZTTY_PERF counters. Window counts follow the
    # span's wall time and are not a metric.
    if ($Path -match '\.perf\.windows\.' -or $leaf -match '_gap_') { return $null }
    # T3080: a run set's spread and bookkeeping describe the noise, not the
    # build; the medians beside them are the metrics.
    if ($Path -match '\.spread\.' -or $leaf -eq 'repeats') { return $null }
    # T3242: the reference arm's medians are absolute numbers taken in the
    # same session as idle.cpu_cycle_pct (scored there); only the ratios are
    # metrics of their own.
    if ($Path -match '\.vs_reference\.') { if ($leaf -match '_ratio$') { return 'ref_ratio' } else { return $null } }
    if ($Path -match '\.perf\.') { return 'perf_rate' }
    if ($Path -match '\.large_patch\.' -and $leaf -eq 'retained_mb') { return 'patch_retained_mb' }
    if ($Path -match '\.leak\.'-and $leaf -match '_mb$' -and $leaf -notmatch 'gpu') { return 'delta_mb' }
    if ($Path -match '\.anim\.leak\.' -and $leaf -match '^(warm_round|measured)_gdi$') { return 'object_delta' }
    # T3111: idle CPU (the app's idle phase, the agent's idle_cpu_pct) has its
    # own small floor; busy and resize CPU keep the wide one.
    if ($leaf -match '^(idle_)?cpu.*pct$' -and ($Path -match '\.idle\.' -or $leaf -like 'idle_*')) { return 'idle_cpu_pct' }
    switch -regex ($leaf) {
        'gpu.*_mb$' { return 'gpu_mb' }
        'gpu.*pct'  { return 'gpu_pct' }
        '^cpu.*pct$' { return 'cpu_pct' }
        'wakeups'   { return 'wakeups' }
        '_s$|seconds' { return 'seconds' }
        '_mb$'      { return 'mb' }
        'handles'   { return 'handles' }
        'gdi|user'  { return 'objects' }
        'threads'   { return 'threads' }
        'procs|sessions|attached' { return 'count' }
        default     { return $null }
    }
}

# Flatten every numeric leaf under "builds" into path -> value.
function Get-Leaves([object]$Node, [string]$Prefix, [hashtable]$Acc) {
    if ($null -eq $Node) { return }
    if ($Node -is [System.Management.Automation.PSCustomObject]) {
        foreach ($p in $Node.PSObject.Properties) {
            if ($p.Name -eq 'method' -or $p.Name -eq 'reason') { continue }
            Get-Leaves $p.Value ($(if ($Prefix) { "$Prefix.$($p.Name)" } else { $p.Name })) $Acc
        }
        return
    }
    if ($Node -is [double] -or $Node -is [int] -or $Node -is [long] -or $Node -is [decimal]) { $Acc[$Prefix] = [double]$Node }
}

if ($Compare) {
    # Under -File a comma list arrives as ONE string.
    $Compare = @($Compare | ForEach-Object { "$_" -split ',' } | ForEach-Object { $_.Trim() } | Where-Object { $_ })
    if ($Compare.Count -ne 2) { Write-Host 'usage: -Compare <a.json>,<b.json>'; exit 2 }
    $a = Get-Content -Raw $Compare[0] | ConvertFrom-Json
    $b = Get-Content -Raw $Compare[1] | ConvertFrom-Json
    # T3302: before T3302 a -BusyPersistence document wrote its agent-path
    # run under busy/resize (busy.persistence true), where a default document
    # now keeps the persistence-off run. Score it as busy_agent/resize_agent:
    # like against like, never the agent path against the local pty.
    $legacyAgent = @()
    foreach ($doc in @(@('a', $a), @('b', $b))) {
        if (-not $doc[1].builds) { continue }
        foreach ($bp in @($doc[1].builds.PSObject.Properties)) {
            $bn = $bp.Value
            if ($bn -and $bn.busy -and $bn.busy.persistence -eq $true -and -not $bn.busy_agent) {
                $bn | Add-Member -NotePropertyName busy_agent -NotePropertyValue $bn.busy
                [void]$bn.PSObject.Properties.Remove('busy')
                if ($bn.resize -and -not $bn.resize_agent) {
                    $bn | Add-Member -NotePropertyName resize_agent -NotePropertyValue $bn.resize
                    [void]$bn.PSObject.Properties.Remove('resize')
                }
                $legacyAgent += "$($doc[0]) $($bp.Name)"
            }
        }
    }
    $la = @{}; $lb = @{}
    Get-Leaves $a.builds '' $la
    Get-Leaves $b.builds '' $lb
    $bad = 0; $rows = 0; $missing = 0
    # T3881: T3169 put a terminal CONTROL tab (open, close) between the viewer
    # phase's base and its three viewers, and viewer.open.growth stayed
    # "open minus base" - so from T3169 on it carries that tab's GL driver
    # arena (~40 MB, ~53 handles, ~11 USER, ~6 threads). A document from
    # before T3169 has no viewer.control; its growth is what the later
    # document calls growth_vs_warm (open minus warm_base). Scored straight,
    # baseline-4 -> baseline-5 read as a 6 -> 50 MB regression that was the
    # definition moving. Score like against like and say so.
    $remapped = @{}
    foreach ($bld in @($la.Keys | ForEach-Object { ($_ -split '\.')[0] } | Sort-Object -Unique)) {
        $aHasControl = @($la.Keys | Where-Object { $_.StartsWith("$bld.viewer.control.") }).Count -gt 0
        $bHasWarm = @($lb.Keys | Where-Object { $_.StartsWith("$bld.viewer.open.growth_vs_warm.") }).Count -gt 0
        if (-not $aHasControl -and $bHasWarm) { $remapped[$bld] = $true }
    }
    # T3242: absolute idle CPU across sessions measures the box as much as
    # the build (same 11-15 bytes: 0.50% then, 0.69-0.74% on 11-18). Such
    # rows print as XSESS with what the verdict would have been, and are not
    # scored; the reference arm's ratios are. A document without a
    # generated stamp (a synthetic fixture) cannot be placed and is scored.
    $crossSession = $false; $sessionWhy = ''
    $genA = $null; $genB = $null
    try { if ($a.generated) { $genA = [datetime]$a.generated } } catch {}
    try { if ($b.generated) { $genB = [datetime]$b.generated } } catch {}
    if ($genA -and $genB) {
        $hrs = [math]::Abs(($genB - $genA).TotalHours)
        if ($hrs -gt $script:SessionHours) { $crossSession = $true; $sessionWhy = ('generated {0:N1} h apart' -f $hrs) }
        elseif ($a.boot_time -and $b.boot_time -and "$($a.boot_time)" -ne "$($b.boot_time)") { $crossSession = $true; $sessionWhy = 'different boots' }
    }
    # Ratios against different reference exes are not one scale.
    $refDiffers = @{}
    foreach ($bld in @($la.Keys | Where-Object { $_ -match '^[^.]+\.idle\.vs_reference\.cycle_ratio$' } | ForEach-Object { ($_ -split '\.')[0] } | Sort-Object -Unique)) {
        $ra = $a.builds.$bld.idle.vs_reference.reference_sha256; $rb = $null
        if ($b.builds.$bld.idle.vs_reference) { $rb = $b.builds.$bld.idle.vs_reference.reference_sha256 }
        if ($rb -and $ra -ne $rb) { $refDiffers[$bld] = "$ra vs $rb" }
    }
    $xsess = 0; $xref = 0; $ratioRows = 0
    foreach ($k in ($la.Keys | Sort-Object)) {
        $fam = Get-MetricFamily $k
        if (-not $fam) { continue }
        $kb = $k; $tag = ''
        if ($k -match '^([^.]+)\.viewer\.open\.growth\.(.+)$' -and $remapped.ContainsKey($Matches[1])) {
            $kb = "$($Matches[1]).viewer.open.growth_vs_warm.$($Matches[2])"
            $tag = ' vs b.growth_vs_warm'
        }
        if (-not $lb.ContainsKey($kb)) { Write-Host ("MISSING  {0}" -f $kb); $missing++; continue }
        $t = $script:Tolerance[$fam]
        $va = $la[$k]; $vb = $lb[$kb]
        $lim = [math]::Max($t.abs, $t.rel * [math]::Abs($va))
        # T3080: a median over repeats carries its run set's measured spread.
        # Where either document measured one wider than the family's rel, the
        # spread is the honest tolerance: a difference inside one build's own
        # run-to-run range is not a regression.
        if ($k -match '^([^.]+)\.(busy|resize|busy_agent|resize_agent)\.([^.]+)$') {
            $sk = "$($Matches[1]).$($Matches[2]).spread.$($Matches[3])_spread_pct"
            $spr = @(@($la[$sk], $lb[$sk]) | Where-Object { $null -ne $_ } | Measure-Object -Maximum).Maximum
            if ($null -ne $spr -and ($spr / 100.0) * [math]::Abs($va) -gt $lim) {
                $lim = ($spr / 100.0) * [math]::Abs($va)
                $tag += (' run spread {0:N0}%' -f $spr)
            }
        }
        # T3242: a ratio's own noise is both arms' round-to-round spread (a
        # ratio of two medians moves by up to the sum). Where either document
        # measured more than the family's floor, that is the tolerance - a
        # 2 x 30 s arm read 1.06 then 1.52 for the same two binaries.
        if ($fam -eq 'ref_ratio' -and $k -match '^([^.]+)\.idle\.vs_reference\.(cycle|wakeups)_ratio$') {
            $kind = $Matches[2]; $bldR = $Matches[1]
            $sums = @(foreach ($lv in @($la, $lb)) {
                $h = $lv["$bldR.idle.vs_reference.spread.head_${kind}_spread_pct"]; $r = $lv["$bldR.idle.vs_reference.spread.ref_${kind}_spread_pct"]
                if ($null -ne $h -and $null -ne $r) { $h + $r }
            })
            $spr = @($sums | Measure-Object -Maximum).Maximum
            if ($null -ne $spr -and ($spr / 100.0) * [math]::Abs($va) -gt $lim) {
                $lim = ($spr / 100.0) * [math]::Abs($va)
                $tag += (' arm spread {0:N0}%' -f $spr)
            }
        }
        $ok = [math]::Abs($vb - $va) -le $lim
        $bld0 = ($k -split '\.')[0]
        if ($fam -eq 'idle_cpu_pct' -and $crossSession) {
            $xsess++
            Write-Host ("{0,-6} {1,-58} {2,12:N2} {3,12:N2}  (+-{4:N2} {5}; not scored across sessions, would be {6})" -f 'XSESS', $k, $va, $vb, $lim, $fam, $(if ($ok) { 'ok' } else { 'OUT' }))
            continue
        }
        if ($fam -eq 'ref_ratio' -and $refDiffers.ContainsKey($bld0)) {
            $xref++
            Write-Host ("{0,-6} {1,-58} {2,12:N2} {3,12:N2}  (+-{4:N2} {5}; not scored: a and b used different reference exes, would be {6})" -f 'XREF', $k, $va, $vb, $lim, $fam, $(if ($ok) { 'ok' } else { 'OUT' }))
            continue
        }
        if ($fam -eq 'ref_ratio') { $ratioRows++ }
        $rows++
        if (-not $ok) { $bad++ }
        Write-Host ("{0,-6} {1,-58} {2,12:N2} {3,12:N2}  (+-{4:N2} {5}{6})" -f $(if ($ok) { 'ok' } else { 'OUT' }), $k, $va, $vb, $lim, $fam, $tag)
    }
    Write-Host ''
    if ($xsess) {
        $next = if ($ratioRows) { "the $ratioRows reference-arm ratio row(s) above are scored instead" } else { 'neither document has a shared reference arm, so idle CPU is not judged here - re-measure both with -ReferenceExe <a pinned zig-out*\bin\ghoztty.exe> (or interleave them in one session)' }
        Write-Host ("CROSS-SESSION a={0} b={1} ({2}): {3} absolute idle CPU row(s) not scored - box drift reads as a code change across sessions (T3242: the same binary read 0.50% then 0.69-0.74%); {4}" -f $a.generated, $b.generated, $sessionWhy, $xsess, $next)
    }
    foreach ($bld in ($refDiffers.Keys | Sort-Object)) {
        Write-Host ("REFERENCE DIFFERS {0}.idle.vs_reference: a and b pinned different reference exes ({1}) - their ratios are on different scales and were not scored" -f $bld, $refDiffers[$bld])
    }
    # T3242: an arm whose rounds disagree by more than half its median cannot
    # resolve a regression smaller than that; say so instead of a quiet ok.
    foreach ($side in @(@('a', $la), @('b', $lb))) {
        $lv = $side[1]
        foreach ($key in @($lv.Keys | Where-Object { $_ -match '^[^.]+\.idle\.vs_reference\.spread\.(head|ref)_cycle_spread_pct$' } | Sort-Object)) {
            if ($lv[$key] -gt 50) {
                Write-Host ("NOISY ARM {0}: {1} = {2:N0}% - its idle rounds disagree by more than half their median, so the cycle ratio cannot resolve a change smaller than that; re-measure with more -ReferenceRounds or a longer -IdleSeconds" -f $side[0], $key, $lv[$key])
            }
        }
    }
    # T3174 added a fourth viewer (the heavy live page): documents with a
    # different viewer count measure different workloads in every viewer
    # figure, so say so rather than read the difference as a regression.
    foreach ($bld in @($la.Keys | Where-Object { $_ -match '^[^.]+\.viewer\.open\.viewers$' } | ForEach-Object { ($_ -split '\.')[0] } | Sort-Object -Unique)) {
        $va = $la["$bld.viewer.open.viewers"]; $vb = $lb["$bld.viewer.open.viewers"]
        if ($null -ne $vb -and $va -ne $vb) {
            Write-Host ("DEFINITION CHANGED {0}.viewer: a opened {1} viewers and b {2} (T3174 added the heavy live page) - the viewer rows compare different workloads" -f $bld, $va, $vb)
        }
    }
    foreach ($la1 in $legacyAgent) {
        $sd, $bn1 = $la1 -split ' ', 2
        Write-Host ("DEFINITION CHANGED {0} {1}.busy: measured with the pre-T3302 -BusyPersistence (persistence on), so it is scored as {1}.busy_agent/resize_agent - the agent path - not against the persistence-off busy row (T3302)" -f $sd, $bn1)
    }
    # T3302: one document measured a busy path the other never did - say
    # which, so the MISSING rows read as a phase not run, not a regression.
    foreach ($bld in @(@($la.Keys) + @($lb.Keys) | ForEach-Object { ($_ -split '\.')[0] } | Sort-Object -Unique)) {
        foreach ($bk in @('busy', 'busy_agent')) {
            $ha = $la.ContainsKey("$bld.$bk.cpu_s"); $hb = $lb.ContainsKey("$bld.$bk.cpu_s")
            if ($ha -ne $hb) {
                Write-Host ("BUSY PATH {0}.{1}: only {2} measured it ({3}) - run both documents with -BusyPath both to compare the two output paths (T3302)" -f $bld, $bk, $(if ($ha) { 'a' } else { 'b' }), $(if ($bk -eq 'busy') { 'persistence off, the local pty path' } else { 'persistence on, the session agent path' }))
            }
        }
    }
    foreach ($bld in ($remapped.Keys | Sort-Object)) {
        Write-Host ("DEFINITION CHANGED {0}.viewer.open.growth: a predates the T3169 control tab, so it is scored against b's growth_vs_warm (open minus warm_base); b's own growth includes that tab's driver arena (T3881)" -f $bld)
    }
    # T3080: a busy span measured once is one draw from a 1.5-2x spread.
    foreach ($side in @(@('a', $la), @('b', $lb))) {
        $lv = $side[1]
        foreach ($bk in @($lv.Keys | Where-Object { $_ -match '^[^.]+\.busy(_agent)?\.cpu_s$' } | ForEach-Object { $_ -replace '\.cpu_s$', '' } | Sort-Object -Unique)) {
            $n = $lv["$bk.repeats"]
            if ($null -eq $n -or $n -lt 3) {
                Write-Host ("SINGLE-RUN BUSY {0}: {1} is {2} run(s), not a median of 3 or more (T3080) - its busy CPU is one draw and cannot carry the tolerance; re-measure with -BusyRepeats 3" -f $side[0], $bk, $(if ($null -eq $n) { 1 } else { $n }))
            }
        }
    }
    # T3080: MISSING rows are a's metrics that b never measured (a phase not
    # run). They used to be added to the OUT count but not to the total, which
    # printed "191 of 11 metrics" for a busy-only b against a full baseline.
    if ($bad -eq 0 -and $missing -eq 0) { Write-Host "COMPARE WITHIN TOLERANCE ($rows metrics)"; exit 0 }
    $why = @()
    if ($bad) { $why += "$bad of $rows metrics out of tolerance" }
    if ($missing) { $why += "$missing of a's metrics missing from b" }
    if (-not $bad) { $why += "all $rows compared metrics within tolerance" }
    Write-Host "COMPARE OUT OF TOLERANCE: $($why -join '; ')"
    exit 1
}

$stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
if (-not $Out) { $Out = Join-Path $repo "temp\perf-baseline-$stamp.json" }
$Out = [IO.Path]::GetFullPath($Out)
New-Item -ItemType Directory -Force (Split-Path $Out -Parent) | Out-Null
$commit = (& git -C $repo rev-parse --short HEAD 2>$null)

# T3116: the display gate. Every CPU, wakeup and GPU number this script takes
# is a measurement of the box, not the app, while the display is dark (see
# -AllowDisplayOff). 'unknown' (no reading, e.g. a remote session) is recorded
# rather than refused, so a box that cannot answer still measures.
. (Join-Path $repo 'test\win32\lib\UserPresence.ps1')
$script:DisplayDark = @('off', 'dimmed')
$displayStart = Get-DisplayState
if (-not $SelfTest -and -not $PrintExe -and -not $AllowDisplayOff -and $script:DisplayDark -contains $displayStart) {
    Write-Host "PERF BASELINE REFUSED: the display is $displayStart - with the monitor asleep every present is occluded and the GL driver spin-waits, so CPU reads several times high (T3116: 54.6% lit vs 343% asleep, same binary). Measure with the display lit, or pass -AllowDisplayOff to record the dark-display cost on purpose."
    exit 3
}

# ---------------------------------------------------------------- both
# Each build runs in its own child process: isolation is process-wide env
# (pipe suffix, agent lineage, LOCALAPPDATA), so one process per build is the
# only way the two cannot share anything.
if ($BusyPersistence) { $BusyPath = 'agent' }   # T3302: the pre-T3302 switch
# -SampleAgent samples the busy span only when the agent path alone is
# measured (the pre-T3302 -BusyPersistence shape); otherwise it profiles the
# agent phase's idle span (T3235), so the default both-path busy numbers are
# never perturbed by sampling.
$sampleBusy = [bool]($SampleAgent -and $BusyPath -eq 'agent')
if ($Build -eq 'Both' -and $Exe) { Write-Host 'PERF BASELINE: -Exe needs -Build Debug or -Build Release'; exit 2 }
if ($Build -eq 'Both' -and $ReferenceExe) { Write-Host 'PERF BASELINE: -ReferenceExe needs -Build Debug or -Build Release (one pinned exe is one build mode)'; exit 2 }
# T3242: the boot a document was measured on - -Compare reads two documents
# from different boots as different sessions for absolute idle CPU.
$bootTime = $null
try { $bootTime = (Get-CimInstance Win32_OperatingSystem).LastBootUpTime.ToString('o') } catch {}
if ($Build -eq 'Both' -and -not $SelfTest) {
    $parts = [ordered]@{}
    $exit = 0
    foreach ($b in @('Debug', 'Release')) {
        $part = Join-Path $env:TEMP "perf-baseline-$b-$PID.json"
        $childArgs = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $PSCommandPath, '-Build', $b, '-Out', $part,
            '-IdleSeconds', $IdleSeconds, '-BusyMB', $BusyMB, '-BusyText', $BusyText, '-BusyRepeats', $BusyRepeats, '-ResizeSeconds', $ResizeSeconds,
            '-AgentSessions', $AgentSessions, '-AttachCycles', $AttachCycles, '-Phase', ($Phase -join ','),
            '-CycleShape', $CycleShape, '-CyclePanes', $CyclePanes, '-SettledCycles', $SettledCycles, '-CycleMaxWarmup', $CycleMaxWarmup,
            '-SettleBudgetMB', $SettleBudgetMB, '-CycleIdleSeconds', $CycleIdleSeconds,
            '-ViewerVisibleSeconds', $ViewerVisibleSeconds, '-ViewerHiddenSeconds', $ViewerHiddenSeconds, '-ViewerCloseSeconds', $ViewerCloseSeconds, '-ViewerWriterSeconds', $ViewerWriterSeconds, '-ViewerRepeatCycles', $ViewerRepeatCycles, '-LargePatchLines', $LargePatchLines, '-ViewerSlideRounds', $ViewerSlideRounds,
            '-AnimRounds', $AnimRounds)
        if ($AppEnv.Count) { $childArgs += @('-AppEnv', ($AppEnv -join ',')) }
        if ($AppArg.Count) { $childArgs += @('-AppArg', ($AppArg -join ',')) }
        $childArgs += @('-BusyPath', $BusyPath)
        if ($AllowDisplayOff) { $childArgs += '-AllowDisplayOff' }
        if ($SampleAgent) { $childArgs += @('-SampleAgent', ([IO.Path]::ChangeExtension([IO.Path]::GetFullPath($SampleAgent), ".$($b.ToLower()).json"))) }
        Write-Host "== $b build"
        & powershell @childArgs
        if ($LASTEXITCODE -ne 0) { $exit = 1 }
        if (Test-Path $part) {
            $parts[$b.ToLower()] = (Get-Content -Raw $part | ConvertFrom-Json).builds.($b.ToLower())
            Remove-Item $part -ErrorAction SilentlyContinue
        } else {
            $parts[$b.ToLower()] = [pscustomobject]@{ error = "the $b run wrote no result (exit $LASTEXITCODE)" }
        }
    }
    $doc = [ordered]@{
        schema    = 'ghoztty-perf-baseline/1'
        task      = 'T2958'
        generated = (Get-Date).ToString('o')
        commit    = $commit
        boot_time = $bootTime
        machine   = [ordered]@{
            cpu   = (Get-CimInstance Win32_Processor | Select-Object -First 1).Name
            cores = [Environment]::ProcessorCount
            ram_gb = [math]::Round((Get-CimInstance Win32_ComputerSystem).TotalPhysicalMemory / 1GB, 1)
            gpu   = ((Get-CimInstance Win32_VideoController | ForEach-Object { $_.Name }) -join '; ')
            os    = (Get-CimInstance Win32_OperatingSystem).Version
        }
        parameters = [ordered]@{ idle_seconds = $IdleSeconds; busy_mb = $BusyMB; busy_text = $BusyText; busy_repeats = $BusyRepeats; resize_seconds = $ResizeSeconds; agent_sessions = $AgentSessions; attach_cycles = $AttachCycles; cycle_shape = $CycleShape; cycle_panes = $CyclePanes; settled_cycles = $SettledCycles; cycle_max_warmup = $CycleMaxWarmup; settle_budget_mb = $SettleBudgetMB; cycle_idle_seconds = $CycleIdleSeconds; viewer_visible_seconds = $ViewerVisibleSeconds; viewer_hidden_seconds = $ViewerHiddenSeconds; viewer_close_seconds = $ViewerCloseSeconds; viewer_writer_seconds = $ViewerWriterSeconds; viewer_repeat_cycles = $ViewerRepeatCycles; large_patch_lines = $LargePatchLines; viewer_slide_rounds = $ViewerSlideRounds; app_env = $appEnvMap; app_args = @($AppArg) }
        tolerance = $script:Tolerance
        builds    = $parts
    }
    $doc | ConvertTo-Json -Depth 12 | Set-Content -Path $Out -Encoding ascii
    Write-Host ''
    Write-Host "PERF BASELINE written: $Out"
    exit $exit
}

# ---------------------------------------------------------------- one build
. (Join-Path $lib 'CleanSlate.ps1')
. (Join-Path $lib 'Isolation.ps1')
. (Join-Path $lib 'TestDesktop.ps1')
. (Join-Path $lib 'ChromeGeometry.ps1')
# T4240: TestDesktop.ps1 tells every harness's app to draw whatever the
# monitor is doing; the baseline measures the app as users run it, which stops
# presenting while the display is asleep (the -AllowDisplayOff cost).
Remove-Item Env:GHOZTTY_IGNORE_DISPLAY_STATE -ErrorAction SilentlyContinue
. (Join-Path $lib 'ProcessMemory.ps1')
. (Join-Path $lib 'JobTeardown.ps1')
. (Join-Path $PSScriptRoot 'lib\PerfRunSummary.ps1')
# T3302: the GHOZTTY_PERF counter parser (busy.perf) lives in a lib so
# test\win32\perf-baseline-reader.ps1 can feed it log text directly.
. (Join-Path $PSScriptRoot 'lib\PerfCounters.ps1')

# T3080: whole-box CPU over a span (GetSystemTimes), so a busy run that shared
# the box with another lane's build says so. Kernel time includes idle.
if (-not ('PerfBoxTimes' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class PerfBoxTimes {
    [DllImport("kernel32.dll")] static extern bool GetSystemTimes(out long idle, out long kernel, out long user);
    public static long[] Read() {
        long i, k, u;
        if (!GetSystemTimes(out i, out k, out u)) return null;
        return new long[] { i, k, u };
    }
}
'@
}
function Get-BoxTimes { return [PerfBoxTimes]::Read() }
# Percent of ALL cores that processes other than the app burned between two
# Get-BoxTimes readings; $null when either is unreadable.
function Get-BoxOtherPct($B0, $B1, $AppCpuS, $WallS) {
    if ($null -eq $B0 -or $null -eq $B1 -or -not $WallS) { return $null }
    $idle = $B1[0] - $B0[0]
    $total = ($B1[1] - $B0[1]) + ($B1[2] - $B0[2])
    if ($total -le 0) { return $null }
    $boxPct = 100.0 * ($total - $idle) / $total
    $appPct = 100.0 * [double]$AppCpuS / ([double]$WallS * [Environment]::ProcessorCount)
    return [math]::Round([math]::Max(0.0, $boxPct - $appPct), 1)
}

$isRelease = $Build -eq 'Release'

if (-not ('PerfSnap' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class PerfSnap {
    [DllImport("ntdll.dll")] static extern int NtQuerySystemInformation(int cls, IntPtr buf, int len, out int ret);
    // SystemProcessInformation (class 5), x64 layout: the process record is
    // 0x100 bytes (NumberOfThreads at 0x04, CycleTime at 0x18, CreateTime at
    // 0x20, UserTime at 0x28, KernelTime at 0x30, UniqueProcessId at 0x50),
    // followed by NumberOfThreads SYSTEM_THREAD_INFORMATION records of 0x50
    // bytes, ContextSwitches at 0x40.
    //
    // T3111: until 2026-11-15 this read 0x20 + 0x28 as "user + kernel". 0x20
    // is CreateTime, a constant, so every cpu_pct in baselines 1-3 was USER
    // time only - kernel time was never counted. Verified against
    // Get-Process (StartTime / UserProcessorTime / PrivilegedProcessorTime).
    // Returns { user+kernel, contextSwitches, threads, user, kernel, cycles }.
    public static long[] Read(int pid) {
        int len = 4 << 20;
        for (int tries = 0; tries < 6; tries++) {
            IntPtr buf = Marshal.AllocHGlobal(len);
            try {
                int ret;
                int st = NtQuerySystemInformation(5, buf, len, out ret);
                if ((uint)st == 0xC0000004u) { len *= 2; continue; }
                if (st != 0) return null;
                long p = buf.ToInt64();
                while (true) {
                    int next = Marshal.ReadInt32(new IntPtr(p));
                    long id = Marshal.ReadIntPtr(new IntPtr(p + 0x50)).ToInt64();
                    if (id == pid) {
                        int n = Marshal.ReadInt32(new IntPtr(p + 4));
                        long cycles = Marshal.ReadInt64(new IntPtr(p + 0x18));
                        long user = Marshal.ReadInt64(new IntPtr(p + 0x28));
                        long kern = Marshal.ReadInt64(new IntPtr(p + 0x30));
                        long cs = 0;
                        for (int i = 0; i < n; i++) cs += (uint)Marshal.ReadInt32(new IntPtr(p + 0x100 + i * 0x50 + 0x40));
                        return new long[] { user + kern, cs, n, user, kern, cycles };
                    }
                    if (next == 0) return null;
                    p += next;
                }
            } finally { Marshal.FreeHGlobal(buf); }
        }
        return null;
    }

    // T2989: the same snapshot, per thread - flattened [tid, contextSwitches]
    // pairs - so a wakeup rate can be split by the thread that woke. Thread id
    // is CLIENT_ID.UniqueThread at 0x30 of each 0x50-byte thread record.
    public static long[] Threads(int pid) {
        int len = 4 << 20;
        for (int tries = 0; tries < 6; tries++) {
            IntPtr buf = Marshal.AllocHGlobal(len);
            try {
                int ret;
                int st = NtQuerySystemInformation(5, buf, len, out ret);
                if ((uint)st == 0xC0000004u) { len *= 2; continue; }
                if (st != 0) return null;
                long p = buf.ToInt64();
                while (true) {
                    int next = Marshal.ReadInt32(new IntPtr(p));
                    long id = Marshal.ReadIntPtr(new IntPtr(p + 0x50)).ToInt64();
                    if (id == pid) {
                        int n = Marshal.ReadInt32(new IntPtr(p + 4));
                        var o = new long[n * 2];
                        for (int i = 0; i < n; i++) {
                            long t = p + 0x100 + i * 0x50;
                            o[i * 2] = Marshal.ReadIntPtr(new IntPtr(t + 0x30)).ToInt64();
                            o[i * 2 + 1] = (uint)Marshal.ReadInt32(new IntPtr(t + 0x40));
                        }
                        return o;
                    }
                    if (next == 0) return null;
                    p += next;
                }
            } finally { Marshal.FreeHGlobal(buf); }
        }
        return null;
    }

    [DllImport("kernel32.dll", SetLastError = true)] static extern IntPtr OpenThread(uint access, bool inherit, uint tid);
    [DllImport("kernel32.dll")] static extern bool CloseHandle(IntPtr h);
    [DllImport("kernel32.dll")] static extern int GetThreadDescription(IntPtr h, out IntPtr desc);
    [DllImport("kernel32.dll")] static extern IntPtr LocalFree(IntPtr p);
    [DllImport("ntdll.dll")] static extern int NtQueryInformationThread(IntPtr h, int cls, out IntPtr info, int len, IntPtr ret);
    [DllImport("kernel32.dll")] static extern bool QueryThreadCycleTime(IntPtr h, out ulong cycles);
    [DllImport("ntdll.dll")] static extern int NtQueryTimerResolution(out uint min, out uint max, out uint cur);
    // T3111: the current system clock interval in 100 ns units (156250 is
    // the default 15.6 ms; 10000 is a 1 ms timeBeginPeriod), -1 unread.
    public static long TimerResolution100ns() {
        uint mn, mx, cur;
        return NtQueryTimerResolution(out mn, out mx, out cur) == 0 ? (long)cur : -1;
    }
    // T3111: a live thread's exact cycle count (QueryThreadCycleTime), -1
    // when it cannot be opened. Unlike UserTime/KernelTime, which the clock
    // tick charges in whole 15.6 ms quanta to whatever thread it interrupts,
    // this counts every cycle the thread ran, so a thread that wakes 60
    // times a second for microseconds is measured, not sampled.
    public static long Cycles(uint tid) {
        IntPtr h = OpenThread(0x0800, false, tid); // QUERY_LIMITED_INFORMATION
        if (h == IntPtr.Zero) return -1;
        try {
            ulong c;
            return QueryThreadCycleTime(h, out c) ? (long)c : -1;
        } finally { CloseHandle(h); }
    }
    // A live thread's name (SetThreadDescription; "" when it has none) and
    // its Win32 start address (ThreadQuerySetWin32StartAddress, class 9) -
    // the function the creator passed, not RtlUserThreadStart. Null when the
    // thread has already exited.
    public static object[] Describe(uint tid) {
        IntPtr h = OpenThread(0x0040 | 0x0800, false, tid); // QUERY_INFORMATION | QUERY_LIMITED_INFORMATION
        if (h == IntPtr.Zero) return null;
        try {
            string name = "";
            IntPtr d;
            if (GetThreadDescription(h, out d) >= 0 && d != IntPtr.Zero) {
                name = Marshal.PtrToStringUni(d) ?? "";
                LocalFree(d);
            }
            IntPtr start;
            long addr = NtQueryInformationThread(h, 9, out start, IntPtr.Size, IntPtr.Zero) == 0 ? start.ToInt64() : 0;
            return new object[] { name, addr };
        } finally { CloseHandle(h); }
    }
}
'@
}

# T3231: an -AppEnv A/B is only an A/B if the knob reached the app. A run
# once read 87 threads on both legs of a chrome A/B and nothing in the JSON
# could say whether the knob had been seen (it was T3880's -Exe bug: both
# legs ran the same build). This reads the environment block a launched
# process actually holds - the PEB's ProcessParameters, the same block the
# app's own getenv reads - so every launch is checked against $appEnvMap.
if (-not ('PerfProcEnv' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class PerfProcEnv {
    [DllImport("kernel32.dll", SetLastError = true)] static extern IntPtr OpenProcess(uint access, bool inherit, int pid);
    [DllImport("kernel32.dll")] static extern bool CloseHandle(IntPtr h);
    [DllImport("kernel32.dll", SetLastError = true)] static extern bool ReadProcessMemory(IntPtr h, IntPtr addr, byte[] buf, IntPtr size, out IntPtr read);
    [DllImport("ntdll.dll")] static extern int NtQueryInformationProcess(IntPtr h, int cls, byte[] buf, int len, out int ret);
    public static string LastError = "";
    static byte[] Read(IntPtr h, long addr, int len) {
        byte[] b = new byte[len]; IntPtr got;
        if (!ReadProcessMemory(h, new IntPtr(addr), b, new IntPtr(len), out got) || got.ToInt64() != len)
            throw new Exception("ReadProcessMemory at 0x" + addr.ToString("x") + " failed: " + Marshal.GetLastWin32Error());
        return b;
    }
    // x64 only: PROCESS_BASIC_INFORMATION.PebBaseAddress at 0x08, PEB.
    // ProcessParameters at 0x20, RTL_USER_PROCESS_PARAMETERS.Environment at
    // 0x80 and EnvironmentSize at 0x3F0. NAME=VALUE entries, or null with
    // LastError set.
    public static string[] Entries(int pid) {
        LastError = "";
        if (IntPtr.Size != 8) { LastError = "32-bit reader"; return null; }
        IntPtr h = OpenProcess(0x0400 | 0x0010, false, pid); // QUERY_INFORMATION | VM_READ
        if (h == IntPtr.Zero) { LastError = "OpenProcess failed: " + Marshal.GetLastWin32Error(); return null; }
        try {
            byte[] pbi = new byte[48]; int ret;
            int st = NtQueryInformationProcess(h, 0, pbi, pbi.Length, out ret);
            if (st != 0) { LastError = "NtQueryInformationProcess: 0x" + st.ToString("x8"); return null; }
            long peb = BitConverter.ToInt64(pbi, 0x08);
            long pp = BitConverter.ToInt64(Read(h, peb + 0x20, 8), 0);
            long env = BitConverter.ToInt64(Read(h, pp + 0x80, 8), 0);
            long size = BitConverter.ToInt64(Read(h, pp + 0x3F0, 8), 0);
            if (env == 0 || size <= 0 || size > 16 * 1024 * 1024) { LastError = "no environment block (size " + size + ")"; return null; }
            string block = System.Text.Encoding.Unicode.GetString(Read(h, env, (int)size));
            int end = block.IndexOf("\0\0");
            if (end >= 0) block = block.Substring(0, end);
            return block.Split(new[] { '\0' }, StringSplitOptions.RemoveEmptyEntries);
        } catch (Exception e) { LastError = e.Message; return null; }
        finally { CloseHandle(h); }
    }
}
'@
}
# Name -> value as the process holds it ($null when absent); throws when the
# block cannot be read. Windows env names are case-insensitive, and a leading
# '=' entry (=C:=C:\...) is a drive cwd, never a knob.
function Get-ProcessEnvValues([int]$ProcessId, [string[]]$Names) {
    $entries = [PerfProcEnv]::Entries($ProcessId)
    if ($null -eq $entries) { throw "environment of pid ${ProcessId} unreadable: $([PerfProcEnv]::LastError)" }
    $out = [ordered]@{}
    foreach ($n in $Names) { $out[$n] = $null }
    foreach ($e in $entries) {
        $i = $e.IndexOf('=', 1)
        if ($i -lt 1) { continue }
        $k = $e.Substring(0, $i)
        foreach ($n in $Names) { if ($k -ieq $n) { $out[$n] = $e.Substring($i + 1) } }
    }
    return $out
}

# T3111: -SelfTest checks the SystemProcessInformation reader against
# Get-Process for THIS process - the offsets once read CreateTime as kernel
# time and nothing noticed for three baselines. No app, no desktop.
if ($SelfTest) {
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $tmp = [IO.Path]::GetTempFileName()
    while ($sw.ElapsedMilliseconds -lt 1500) { [void][IO.File]::GetAttributes($tmp); $x = 0; for ($k = 0; $k -lt 2000; $k++) { $x += $k } }
    Remove-Item $tmp
    $me = Get-Process -Id $PID
    $r = [PerfSnap]::Read($PID)
    $me.Refresh()
    $u = $me.UserProcessorTime.Ticks; $k = $me.PrivilegedProcessorTime.Ticks
    $tick = 156250
    $okU = [math]::Abs($r[3] - $u) -le 2 * $tick
    $okK = [math]::Abs($r[4] - $k) -le 2 * $tick
    $okSum = $r[0] -eq ($r[3] + $r[4])
    $okCy = $r[5] -gt 0
    Write-Host ("SELFTEST user   reader={0} get-process={1} {2}" -f $r[3], $u, $(if ($okU) { 'ok' } else { 'MISMATCH' }))
    Write-Host ("SELFTEST kernel reader={0} get-process={1} {2}" -f $r[4], $k, $(if ($okK) { 'ok' } else { 'MISMATCH' }))
    Write-Host ("SELFTEST total  reader={0} = user+kernel {1}" -f $r[0], $(if ($okSum) { 'ok' } else { 'MISMATCH' }))
    Write-Host ("SELFTEST cycles reader={0} {1}" -f $r[5], $(if ($okCy) { 'ok' } else { 'MISSING' }))
    $tr = [PerfSnap]::TimerResolution100ns()
    Write-Host ("SELFTEST timer  {0} ms" -f $(if ($tr -gt 0) { $tr / 1e4 } else { 'unread' }))
    # T3231: the -AppEnv reader, on a child that inherits a knob set here
    # (positive) and one never set (negative), read out of the child's own
    # environment block.
    $okEnv = $false
    $envVal = "t3231-$PID"
    $env:GHOZTTY_PERFB_SELFTEST = $envVal
    $child = $null
    try {
        $child = Start-Process -FilePath "$env:SystemRoot\System32\ping.exe" -ArgumentList '-n', '30', '127.0.0.1' -WindowStyle Hidden -PassThru
        Start-Sleep -Milliseconds 500
        $seen = Get-ProcessEnvValues -ProcessId $child.Id -Names @('GHOZTTY_PERFB_SELFTEST', 'GHOZTTY_PERFB_SELFTEST_UNSET')
        $okEnv = ($seen['GHOZTTY_PERFB_SELFTEST'] -ceq $envVal) -and ($null -eq $seen['GHOZTTY_PERFB_SELFTEST_UNSET'])
        Write-Host ("SELFTEST appenv set={0} unset={1} {2}" -f $seen['GHOZTTY_PERFB_SELFTEST'], $(if ($null -eq $seen['GHOZTTY_PERFB_SELFTEST_UNSET']) { '<absent>' } else { $seen['GHOZTTY_PERFB_SELFTEST_UNSET'] }), $(if ($okEnv) { 'ok' } else { 'MISMATCH' }))
    } catch { Write-Host "SELFTEST appenv FAILED: $_" }
    finally {
        Remove-Item Env:GHOZTTY_PERFB_SELFTEST -ErrorAction SilentlyContinue
        if ($child) { try { $child.Kill() } catch { } }
    }
    if ($okU -and $okK -and $okSum -and $okCy -and $okEnv -and $k -gt 0) { Write-Host 'SELFTEST PASS'; exit 0 }
    Write-Host 'SELFTEST FAIL'; exit 1
}

# T3880: PowerShell variable names are case-insensitive, so `$exe` IS the
# -Exe parameter. Assigning the default first overwrote it, and every -Exe
# run since T3111 silently measured this repo's own zig-out build. Resolve
# the override before the default, never after.
if ($Exe) {
    $exe = [IO.Path]::GetFullPath($Exe)
    # Never the user's install (CLAUDE.md non-negotiable): only a build tree.
    if ($exe -notmatch '\\zig-out[^\\]*\\bin\\ghoztty\.exe$') {
        Write-Host "PERF BASELINE: -Exe must be a zig-out*\bin\ghoztty.exe build tree, not $exe"
        exit 2
    }
} else {
    $exe = Join-Path $repo $(if ($isRelease) { 'zig-out-release\bin\ghoztty.exe' } else { 'zig-out\bin\ghoztty.exe' })
}
# T3242: the idle reference arm's pinned exe. Named $refBin, not
# $referenceExe: PowerShell names are case-insensitive (the T3880 trap).
$refBin = $null
if ($ReferenceExe) {
    $refBin = [IO.Path]::GetFullPath($ReferenceExe)
    if ($refBin -notmatch '\\zig-out[^\\]*\\bin\\ghoztty\.exe$') {
        Write-Host "PERF BASELINE: -ReferenceExe must be a zig-out*\bin\ghoztty.exe build tree, not $refBin"
        exit 2
    }
    # Inside this repo: the test-desktop cleanup refuses to stop an exe
    # outside it (T3880), which would strand every reference app.
    if (-not $refBin.StartsWith($repo.TrimEnd('\') + '\', [StringComparison]::OrdinalIgnoreCase)) {
        Write-Host "PERF BASELINE: -ReferenceExe must sit inside this repo (copy the pinned build's prefix to $repo\zig-out-<name>\), not $refBin"
        exit 2
    }
    if ($refBin -eq $exe) { Write-Host "PERF BASELINE: -ReferenceExe is the measured exe itself ($exe) - a reference arm needs a different, pinned build"; exit 2 }
}
if ($PrintExe) { Write-Host "PERF BASELINE EXE: $exe"; if ($refBin) { Write-Host "PERF BASELINE REFERENCE EXE: $refBin" }; exit 0 }
if (-not (Test-Path $exe)) {
    Write-Host "PERF BASELINE: $exe is missing. Build it with:"
    if ($isRelease) { Write-Host '  zig build -Dapp-runtime=win32 -Doptimize=ReleaseFast -Dtarget=x86_64-windows-gnu -Dstrip=false --prefix zig-out-release' }
    else { Write-Host '  zig build -Dapp-runtime=win32 -Doptimize=Debug' }
    exit 2
}
if ($refBin -and -not (Test-Path $refBin)) {
    Write-Host "PERF BASELINE: -ReferenceExe $refBin is missing. Build the pinned commit in its own worktree and copy its prefix to zig-out-<name>\ inside this repo (T3880)"
    exit 2
}
[void](Set-GhozttyTestIsolation -Tag 'perfb' -ReleaseSandbox -Quiet)
# Inherited by every app this run starts.
foreach ($k in $appEnvMap.Keys) { Set-Item -Path "env:$k" -Value $appEnvMap[$k] }
$work = Join-Path $env:TEMP "ghoztty-perfb-$PID"
New-Item -ItemType Directory -Force $work | Out-Null

# T2989: every window a process owns on the test desktop - top-levels (hidden
# included), their children, and message-only windows - counted by class and
# kind. Windows are the one USER object type that can be enumerated, so a USER
# count that moves while this census does not is menus, icons, cursors, hooks
# or accelerator tables. Runs on a fresh thread bound to the desktop: window
# enumeration is scoped to the calling thread's desktop, and SetThreadDesktop
# refuses a thread that already owns windows (the PowerShell host's does).
if (-not ('PerfWindows' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;
public static class PerfWindows {
    delegate bool EnumProc(IntPtr h, IntPtr l);
    [DllImport("user32.dll", SetLastError = true, CharSet = CharSet.Unicode)] static extern IntPtr OpenDesktopW(string name, uint flags, bool inherit, uint access);
    [DllImport("user32.dll")] static extern bool CloseDesktop(IntPtr h);
    [DllImport("user32.dll", SetLastError = true)] static extern bool SetThreadDesktop(IntPtr h);
    [DllImport("user32.dll")] static extern bool EnumWindows(EnumProc f, IntPtr l);
    [DllImport("user32.dll")] static extern bool EnumChildWindows(IntPtr parent, EnumProc f, IntPtr l);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern IntPtr FindWindowExW(IntPtr parent, IntPtr after, string cls, string title);
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetClassNameW(IntPtr h, StringBuilder sb, int max);

    static string Cls(IntPtr h) { var sb = new StringBuilder(256); GetClassNameW(h, sb, 256); return sb.ToString(); }
    static void Add(Dictionary<string, int> d, string k) { int c; d.TryGetValue(k, out c); d[k] = c + 1; }

    // "kind:class" -> count, kind one of top / child / msg. Null on failure,
    // with the reason in Error.
    public static string Error = "";
    public static Dictionary<string, int> Census(string desktop, uint pid) {
        Dictionary<string, int> result = null;
        string err = "";
        var t = new Thread(delegate() {
            IntPtr hd = IntPtr.Zero;
            if (!string.IsNullOrEmpty(desktop)) {
                hd = OpenDesktopW(desktop, 0, false, 0x0001 | 0x0040); // READOBJECTS | ENUMERATE
                if (hd == IntPtr.Zero) { err = "OpenDesktop(" + desktop + ") failed: " + Marshal.GetLastWin32Error(); return; }
                if (!SetThreadDesktop(hd)) { err = "SetThreadDesktop failed: " + Marshal.GetLastWin32Error(); CloseDesktop(hd); return; }
            }
            try {
                var d = new Dictionary<string, int>();
                var tops = new List<IntPtr>();
                EnumWindows(delegate(IntPtr h, IntPtr l) {
                    uint p; GetWindowThreadProcessId(h, out p);
                    if (p == pid) tops.Add(h);
                    return true;
                }, IntPtr.Zero);
                foreach (var h in tops) {
                    Add(d, "top:" + Cls(h));
                    EnumChildWindows(h, delegate(IntPtr c, IntPtr l) { Add(d, "child:" + Cls(c)); return true; }, IntPtr.Zero);
                }
                IntPtr m = IntPtr.Zero;
                for (int guard = 0; guard < 100000; guard++) {
                    m = FindWindowExW(new IntPtr(-3), m, null, null);
                    if (m == IntPtr.Zero) break;
                    uint p; GetWindowThreadProcessId(m, out p);
                    if (p == pid) Add(d, "msg:" + Cls(m));
                }
                result = d;
            } finally { if (hd != IntPtr.Zero) CloseDesktop(hd); }
        });
        t.Start();
        if (!t.Join(15000)) { Error = "window census timed out"; return null; }
        Error = err;
        return result;
    }
}
'@
}

# T3005: where the app's committed memory lives, by owner, read from outside
# with VirtualQueryEx - no debugger, no injected thread. Every committed
# region is put in one class:
#   heap          MEM_PRIVATE inside an allocation that starts with an NT heap
#                 segment (0xffeeffee) or segment-heap (0xddeeddee) signature
#                 at +0x10 - the NT heaps, LFH included. A heap's large blocks
#                 (VirtualAlloc'd past the heap threshold) carry no signature
#                 and land in private_rw.
#   writecombine  MEM_PRIVATE with PAGE_WRITECOMBINE: the GPU driver's upload
#                 pool (T2782's census).
#   uncached      MEM_PRIVATE with PAGE_NOCACHE.
#   stack         MEM_PRIVATE in an allocation that holds a PAGE_GUARD region.
#   private_rw    every other MEM_PRIVATE region (Zig's page allocator - the
#                 whole Debug DebugAllocator - driver arenas, heap large blocks).
#   mapped        MEM_MAPPED (sections, including GPU shared allocations).
#   image         MEM_IMAGE.
if (-not ('PerfRegions' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
public static class PerfRegions {
    [StructLayout(LayoutKind.Sequential)]
    struct MBI { public IntPtr BaseAddress; public IntPtr AllocationBase; public uint AllocationProtect; public ushort PartitionId; public IntPtr RegionSize; public uint State; public uint Protect; public uint Type; }
    [DllImport("kernel32.dll", SetLastError = true)] static extern IntPtr OpenProcess(uint access, bool inherit, int pid);
    [DllImport("kernel32.dll")] static extern bool CloseHandle(IntPtr h);
    [DllImport("kernel32.dll")] static extern IntPtr VirtualQueryEx(IntPtr p, IntPtr addr, out MBI mbi, IntPtr len);
    [DllImport("kernel32.dll")] static extern bool ReadProcessMemory(IntPtr p, IntPtr addr, byte[] buf, IntPtr len, out IntPtr read);

    public static string Error = "";
    // class -> committed bytes, plus "regions:<class>" -> region count.
    public static Dictionary<string, long> Census(int pid) {
        Error = "";
        IntPtr h = OpenProcess(0x0400 | 0x0010, false, pid); // QUERY_INFORMATION | VM_READ
        if (h == IntPtr.Zero) { Error = "OpenProcess failed: " + Marshal.GetLastWin32Error(); return null; }
        try {
            var regions = new List<MBI>();
            var guarded = new HashSet<long>();
            long addr = 0;
            int size = Marshal.SizeOf(typeof(MBI));
            while (true) {
                MBI m;
                if (VirtualQueryEx(h, new IntPtr(addr), out m, new IntPtr(size)) == IntPtr.Zero) break;
                long rs = m.RegionSize.ToInt64();
                if (rs <= 0) break;
                if (m.State == 0x1000) {
                    regions.Add(m);
                    if ((m.Protect & 0x100) != 0) guarded.Add(m.AllocationBase.ToInt64());
                }
                addr = m.BaseAddress.ToInt64() + rs;
                if (addr <= 0) break;
            }
            var heapBase = new Dictionary<long, bool>();
            var d = new Dictionary<string, long>();
            string[] all = { "heap", "writecombine", "uncached", "stack", "private_rw", "mapped", "image" };
            foreach (var k in all) { d[k] = 0; d["regions:" + k] = 0; }
            byte[] buf = new byte[0x18];
            foreach (var m in regions) {
                string cls;
                long ab = m.AllocationBase.ToInt64();
                if (m.Type == 0x1000000) cls = "image";
                else if (m.Type == 0x40000) cls = "mapped";
                else if ((m.Protect & 0x400) != 0) cls = "writecombine";
                else if ((m.Protect & 0x200) != 0) cls = "uncached";
                else if (guarded.Contains(ab)) cls = "stack";
                else {
                    bool isHeap;
                    if (!heapBase.TryGetValue(ab, out isHeap)) {
                        IntPtr got;
                        isHeap = false;
                        if (ReadProcessMemory(h, new IntPtr(ab), buf, new IntPtr(buf.Length), out got) && got.ToInt64() == buf.Length) {
                            uint sig = BitConverter.ToUInt32(buf, 0x10);
                            isHeap = sig == 0xffeeffeeu || sig == 0xddeeddeeu;
                        }
                        heapBase[ab] = isHeap;
                    }
                    cls = isHeap ? "heap" : "private_rw";
                }
                d[cls] += m.RegionSize.ToInt64();
                d["regions:" + cls] += 1;
            }
            return d;
        } finally { CloseHandle(h); }
    }

    // T3130: the private_rw class split by ALLOCATION (one VirtualAlloc
    // reservation), so a residue can be named by shape. Per allocation base:
    // reserved bytes, committed bytes, and a kind -
    //   heap_large  first qword points into an NT heap: a HEAP_VIRTUAL_ALLOC
    //               block (malloc above the heap threshold), its LIST_ENTRY.
    //   exact       the whole reservation is committed: what Zig's
    //               page_allocator (and any VirtualAlloc(COMMIT|RESERVE)) makes.
    //   arena       part of the reservation is only reserved: a grow-in-place
    //               arena (GL driver pools, std.heap.ArenaAllocator never is).
    // Returns base -> {reserve, commit, kind} as a flat long[3] (kind 0/1/2).
    public static Dictionary<long, long[]> Allocs(int pid) {
        Error = "";
        IntPtr h = OpenProcess(0x0400 | 0x0010, false, pid);
        if (h == IntPtr.Zero) { Error = "OpenProcess failed: " + Marshal.GetLastWin32Error(); return null; }
        try {
            var info = new Dictionary<long, long[]>(); // base -> reserve, commit, flags(1=guard,2=nonprivate,4=wc/nc,8=heap)
            long addr = 0;
            int size = Marshal.SizeOf(typeof(MBI));
            while (true) {
                MBI m;
                if (VirtualQueryEx(h, new IntPtr(addr), out m, new IntPtr(size)) == IntPtr.Zero) break;
                long rs = m.RegionSize.ToInt64();
                if (rs <= 0) break;
                if (m.State != 0x10000) {
                    long ab = m.AllocationBase.ToInt64();
                    long[] e;
                    if (!info.TryGetValue(ab, out e)) { e = new long[4]; info[ab] = e; }
                    e[0] += rs;
                    if (m.State == 0x1000) {
                        e[1] += rs;
                        if ((m.Protect & 0x100) != 0) e[3] |= 1;
                        if ((m.Protect & 0x600) != 0) e[3] |= 4;
                    }
                    if (m.Type != 0x20000) e[3] |= 2;
                }
                addr = m.BaseAddress.ToInt64() + rs;
                if (addr <= 0) break;
            }
            byte[] buf = new byte[0x18];
            var heaps = new List<long[]>(); // [base, end]
            foreach (var kv in info) {
                if ((kv.Value[3] & 7) != 0 || kv.Value[1] == 0) continue;
                IntPtr got;
                if (ReadProcessMemory(h, new IntPtr(kv.Key), buf, new IntPtr(buf.Length), out got) && got.ToInt64() == buf.Length) {
                    uint sig = BitConverter.ToUInt32(buf, 0x10);
                    if (sig == 0xffeeffeeu || sig == 0xddeeddeeu) { kv.Value[3] |= 8; heaps.Add(new long[] { kv.Key, kv.Key + kv.Value[0] }); }
                }
            }
            var outp = new Dictionary<long, long[]>();
            foreach (var kv in info) {
                long[] e = kv.Value;
                if ((e[3] & 15) != 0 || e[1] == 0) continue; // private_rw only
                long kind = e[1] == e[0] ? 1 : 2;
                IntPtr got;
                if (ReadProcessMemory(h, new IntPtr(kv.Key), buf, new IntPtr(buf.Length), out got) && got.ToInt64() == buf.Length) {
                    long flink = BitConverter.ToInt64(buf, 0);
                    foreach (var hp in heaps) if (flink >= hp[0] && flink < hp[1]) { kind = 0; break; }
                }
                outp[kv.Key] = new long[] { e[0], e[1], kind };
            }
            return outp;
        } finally { CloseHandle(h); }
    }
}
'@
}
# T3130: the private_rw allocations, by base. Kept raw so two samples diff.
function Get-AllocCensus([int]$ProcessId) {
    $d = [PerfRegions]::Allocs($ProcessId)
    if ($null -eq $d) { return @{ error = [PerfRegions]::Error } }
    return $d
}
$script:AllocKinds = @('heap_large', 'exact', 'arena')
function Get-AllocBucket([long]$Bytes) {
    if ($Bytes -lt 64KB) { return 'lt64k' }
    if ($Bytes -lt 1MB) { return '64k-1m' }
    if ($Bytes -lt 4MB) { return '1m-4m' }
    if ($Bytes -lt 16MB) { return '4m-16m' }
    if ($Bytes -lt 64MB) { return '16m-64m' }
    return 'ge64m'
}
# What B holds in private_rw that A did not: new allocations whole, grown
# ones by their growth. Summed by kind and by committed-size bucket, plus the
# 15 biggest, so "290 MB of private_rw" becomes "N exact 1-4 MB allocations".
function Get-AllocDelta($A, $B) {
    if ($A -is [hashtable] -or $B -is [hashtable]) { return [ordered]@{ error = 'an allocation census failed' } }
    $byKind = [ordered]@{}; foreach ($k in $script:AllocKinds) { $byKind[$k] = [ordered]@{ mb = 0.0; count = 0 } }
    $byBucket = [ordered]@{}
    foreach ($bk in 'lt64k', '64k-1m', '1m-4m', '4m-16m', '16m-64m', 'ge64m') { $byBucket[$bk] = [ordered]@{ mb = 0.0; count = 0 } }
    $rows = New-Object System.Collections.Generic.List[object]
    $gone = 0.0
    foreach ($base in @($B.Keys)) {
        $e = $B[$base]
        $was = if ($A.ContainsKey($base)) { [long]$A[$base][1] } else { 0 }
        $grew = [long]$e[1] - $was
        if ($grew -le 0) { continue }
        $kind = $script:AllocKinds[[int]$e[2]]
        $bucket = Get-AllocBucket ([long]$e[1])
        $byKind[$kind].mb += $grew / 1MB; $byKind[$kind].count++
        $byBucket[$bucket].mb += $grew / 1MB; $byBucket[$bucket].count++
        $rows.Add([pscustomobject]@{ base = ('0x{0:x}' -f [long]$base); kind = $kind; reserve_mb = [math]::Round($e[0] / 1MB, 2); commit_mb = [math]::Round($e[1] / 1MB, 2); grew_mb = [math]::Round($grew / 1MB, 2); new = ($was -eq 0) })
    }
    foreach ($base in @($A.Keys)) { if (-not $B.ContainsKey($base)) { $gone += [long]$A[$base][1] / 1MB } }
    foreach ($k in @($byKind.Keys)) { $byKind[$k].mb = [math]::Round($byKind[$k].mb, 1) }
    foreach ($k in @($byBucket.Keys)) { $byBucket[$k].mb = [math]::Round($byBucket[$k].mb, 1) }
    # Same-size allocations, most bytes first: N copies of one size is one owner's shape.
    $sizes = @($rows | Where-Object { $_.new } | Group-Object commit_mb | ForEach-Object { [pscustomobject]@{ commit_mb = [double]$_.Name; count = $_.Count; total_mb = [math]::Round([double]$_.Name * $_.Count, 1); kinds = (@($_.Group | ForEach-Object kind | Sort-Object -Unique) -join '+') } } | Sort-Object total_mb -Descending | Select-Object -First 12)
    return [ordered]@{
        grew_mb = [math]::Round((($rows | Measure-Object grew_mb -Sum).Sum), 1)
        released_mb = [math]::Round($gone, 1)
        by_kind = $byKind
        by_bucket = $byBucket
        by_size = $sizes
        top = @($rows | Sort-Object grew_mb -Descending | Select-Object -First 15)
    }
}
function Get-RegionCensus([int]$ProcessId) {
    $d = [PerfRegions]::Census($ProcessId)
    if ($null -eq $d) { return [ordered]@{ error = [PerfRegions]::Error } }
    $o = [ordered]@{}
    foreach ($k in 'heap', 'writecombine', 'uncached', 'stack', 'private_rw', 'mapped', 'image') {
        $o["${k}_mb"] = [math]::Round($d[$k] / 1MB, 1)
    }
    $o.private_total_mb = [math]::Round(($d['heap'] + $d['writecombine'] + $d['uncached'] + $d['stack'] + $d['private_rw']) / 1MB, 1)
    $o.regions = [ordered]@{}
    foreach ($k in 'heap', 'writecombine', 'uncached', 'stack', 'private_rw', 'mapped', 'image') { $o.regions[$k] = $d["regions:$k"] }
    return $o
}
function Get-RegionDelta($A, $B) {
    if ($A.Contains('error') -or $B.Contains('error')) { return [ordered]@{ error = 'a region census failed' } }
    $o = [ordered]@{}
    foreach ($k in @($A.Keys)) { if ($k -like '*_mb') { $o[$k] = [math]::Round($B[$k] - $A[$k], 1) } }
    return $o
}
# Least-squares slope of a series against its index: the per-cycle growth.
function Get-Slope([double[]]$Y) {
    $n = $Y.Count
    if ($n -lt 2) { return $null }
    $mx = ($n - 1) / 2.0
    $my = ($Y | Measure-Object -Average).Average
    $num = 0.0; $den = 0.0
    for ($i = 0; $i -lt $n; $i++) { $num += ($i - $mx) * ($Y[$i] - $my); $den += ($i - $mx) * ($i - $mx) }
    return [math]::Round($num / $den, 2)
}

$cores = [Environment]::ProcessorCount
function Get-Snap([int]$ProcessId) {
    $r = [PerfSnap]::Read($ProcessId)
    if ($null -eq $r) { return $null }
    return [pscustomobject]@{ Cpu100ns = $r[0]; Ctx = $r[1]; Threads = $r[2]; User100ns = $r[3]; Kernel100ns = $r[4]; Cycles = $r[5]; At = [Diagnostics.Stopwatch]::GetTimestamp() }
}
# T3111: the cycle counter runs at the invariant TSC rate, which is the
# processor's nominal clock; cycles / this = seconds of one core.
$script:cycleHz = 1e6 * [double]((Get-CimInstance Win32_Processor | Select-Object -First 1).MaxClockSpeed)
# CPU % of ONE core, CPU seconds and context switches/s between two snaps.
# cpu_pct is user + kernel time, which Windows charges in whole clock ticks
# (15.6 ms; one tick over a 60 s idle span is 0.026%), so a small idle number
# is a COUNT of ticks that landed on the app, not a measurement of its work.
# cpu_cycle_pct is the same quantity from the exact cycle counter (T3111).
function Get-Rate($A, $B) {
    if ($null -eq $A -or $null -eq $B) { return $null }
    $sec = ($B.At - $A.At) / [double][Diagnostics.Stopwatch]::Frequency
    $cpu = ($B.Cpu100ns - $A.Cpu100ns) / 1e7
    $o = [ordered]@{
        wall_s  = [math]::Round($sec, 2)
        cpu_s   = [math]::Round($cpu, 3)
        cpu_pct = [math]::Round(100.0 * $cpu / $sec, 2)
        cpu_user_pct = [math]::Round(100.0 * (($B.User100ns - $A.User100ns) / 1e7) / $sec, 2)
        cpu_kernel_pct = [math]::Round(100.0 * (($B.Kernel100ns - $A.Kernel100ns) / 1e7) / $sec, 2)
        cpu_ticks = [math]::Round(($B.Cpu100ns - $A.Cpu100ns) / 156250.0, 1)
        cpu_cycle_pct = $null
        mcycles_per_s = $null
        wakeups_per_s = [math]::Round(($B.Ctx - $A.Ctx) / $sec, 1)
    }
    if ($script:cycleHz -gt 0 -and $B.Cycles -ge $A.Cycles) {
        $cy = [double]($B.Cycles - $A.Cycles)
        $o.cpu_cycle_pct = [math]::Round(100.0 * $cy / $script:cycleHz / $sec, 3)
        $o.mcycles_per_s = [math]::Round($cy / 1e6 / $sec, 2)
    }
    return [pscustomobject]$o
}

# ---------------------------------------------------------------- attribution (T2989)
# tid -> context switches, from one snapshot. $null when unreadable.
function Get-ThreadCtx([int]$ProcessId) {
    $r = [PerfSnap]::Threads($ProcessId)
    if ($null -eq $r) { return $null }
    $h = @{}
    for ($i = 0; $i -lt $r.Length; $i += 2) { $h[[long]$r[$i]] = [long]$r[$i + 1] }
    return $h
}
# T3111: tid -> exact cycle count for every thread in a Get-ThreadCtx table
# (threads that cannot be opened are left out).
function Get-ThreadCycles([hashtable]$Ctx) {
    if ($null -eq $Ctx) { return $null }
    $h = @{}
    foreach ($tid in $Ctx.Keys) { $c = [PerfSnap]::Cycles([uint32]$tid); if ($c -ge 0) { $h[$tid] = $c } }
    return $h
}

# "module+0xoffset" for an address in $ProcessId, from its loaded-module list.
# The exe's entry point rides along as $script:mainEntry: the main (UI)
# thread is the one whose Win32 start address is it, and it carries no name.
function Get-ModuleMap([int]$ProcessId) {
    try {
        $p = Get-Process -Id $ProcessId -ErrorAction Stop
        $script:mainEntry = $p.MainModule.EntryPointAddress.ToInt64()
        return @($p.Modules | ForEach-Object {
                [pscustomobject]@{ Base = $_.BaseAddress.ToInt64(); End = $_.BaseAddress.ToInt64() + $_.ModuleMemorySize; Name = $_.ModuleName }
            })
    } catch { return @() }
}
function Resolve-Address([long]$Addr, $Map) {
    if ($Addr -eq 0) { return $null }
    foreach ($m in $Map) { if ($Addr -ge $m.Base -and $Addr -lt $m.End) { return ('{0}+0x{1:x}' -f $m.Name, ($Addr - $m.Base)) } }
    return ('0x{0:x}' -f $Addr)
}

# One thread's identity: its name when it has one, else where it started.
# Name and start are both read while the thread is alive, so call this while
# the app still runs.
function Get-ThreadIdentity([long]$Tid, $Map) {
    $d = [PerfSnap]::Describe([uint32]$Tid)
    if ($null -eq $d) { return [pscustomobject]@{ Name = ''; Start = $null; Module = '(exited)' } }
    $start = Resolve-Address ([long]$d[1]) $Map
    $mod = if ($start) { ($start -split '\+')[0] } else { '(unknown)' }
    $name = [string]$d[0]
    if (-not $name -and $script:mainEntry -and [long]$d[1] -eq $script:mainEntry) { $name = 'main' }
    return [pscustomobject]@{ Name = $name; Start = $start; Module = $mod }
}

# Which threads the context switches between two Get-ThreadCtx snapshots
# belong to: the top $Top threads, and every switch grouped by the module the
# thread started in (named threads keep their own name as the group, since
# the apprt's renderer/io threads all start inside ghoztty.exe).
function Get-WakeupAttribution([int]$ProcessId, [hashtable]$Before, [hashtable]$After, [double]$Seconds, [int]$Top = 10, [hashtable]$CyBefore = $null, [hashtable]$CyAfter = $null) {
    if ($null -eq $Before -or $null -eq $After -or $Seconds -le 0) { return $null }
    $map = Get-ModuleMap $ProcessId
    $haveCy = $null -ne $CyBefore -and $null -ne $CyAfter
    $rows = foreach ($tid in $After.Keys) {
        $was = if ($Before.ContainsKey($tid)) { $Before[$tid] } else { 0 }
        $d = $After[$tid] - $was
        # T3111: cycles spent by the thread over the span; $null when unread.
        $mc = $null
        if ($haveCy -and $CyAfter.ContainsKey($tid)) {
            $c0 = if ($CyBefore.ContainsKey($tid)) { $CyBefore[$tid] } else { 0 }
            $mc = [math]::Round(($CyAfter[$tid] - $c0) / 1e6 / $Seconds, 3)
        }
        if ($d -le 0 -and -not ($mc -gt 0)) { continue }
        $id = Get-ThreadIdentity $tid $map
        [pscustomobject]@{
            tid = [long]$tid
            name = $id.Name
            start = $id.Start
            group = $(if ($id.Name) { "$($id.Module) [$($id.Name)]" } else { $id.Module })
            new = -not $Before.ContainsKey($tid)
            wakeups_per_s = [math]::Round([math]::Max($d, 0) / $Seconds, 2)
            mcycles_per_s = $mc
        }
    }
    $rows = @($rows)
    $total = ($rows | Measure-Object -Property wakeups_per_s -Sum).Sum
    $groups = @($rows | Group-Object group | ForEach-Object {
            $g = [ordered]@{
                group = $_.Name
                threads = $_.Count
                wakeups_per_s = [math]::Round((($_.Group | Measure-Object -Property wakeups_per_s -Sum).Sum), 2)
            }
            if ($haveCy) { $g.mcycles_per_s = [math]::Round((($_.Group | Where-Object { $null -ne $_.mcycles_per_s } | Measure-Object -Property mcycles_per_s -Sum).Sum), 3) }
            [pscustomobject]$g
        } | Sort-Object wakeups_per_s -Descending)
    $o = [ordered]@{
        method = "per-thread ContextSwitches (SystemProcessInformation) at both ends of the span; a thread's group is its start module (NtQueryInformationThread Win32StartAddress against the process's module list) plus its SetThreadDescription name; threads that exited inside the span are not counted" + $(if ($haveCy) { '; mcycles_per_s is QueryThreadCycleTime at both ends (exact, not tick-sampled; T3111)' } else { '' })
        threads_seen = $After.Count
        threads_exited = @($Before.Keys | Where-Object { -not $After.ContainsKey($_) }).Count
        attributed_wakeups_per_s = [math]::Round([double]$total, 1)
        top_threads = @($rows | Sort-Object wakeups_per_s -Descending | Select-Object -First $Top)
        by_group = $groups
    }
    if ($haveCy) {
        $o.attributed_mcycles_per_s = [math]::Round([double](($rows | Where-Object { $null -ne $_.mcycles_per_s } | Measure-Object -Property mcycles_per_s -Sum).Sum), 2)
        $o.top_threads_by_cycles = @($rows | Where-Object { $null -ne $_.mcycles_per_s } | Sort-Object mcycles_per_s -Descending | Select-Object -First $Top)
        $o.by_group_cycles = @($groups | Sort-Object mcycles_per_s -Descending)
    }
    return $o
}

# Everything census-able a process holds: kernel handles by type (WcmHandles,
# lib\ProcessMemory.ps1), windows by kind and class (PerfWindows), threads by
# group (name or start module). A hashtable of three hashtables.
function Get-ObjectCensus([int]$ProcessId) {
    $win = [PerfWindows]::Census($script:testDesktopName, [uint32]$ProcessId)
    $w = @{}
    if ($win) { foreach ($kv in $win.GetEnumerator()) { $w[$kv.Key] = $kv.Value } }
    $map = Get-ModuleMap $ProcessId
    $t = @{}
    $ctx = Get-ThreadCtx $ProcessId
    if ($ctx) {
        foreach ($tid in $ctx.Keys) {
            $id = Get-ThreadIdentity $tid $map
            $k = if ($id.Name) { "$($id.Module) [$($id.Name)]" } else { $id.Module }
            $t[$k] = 1 + [int]$t[$k]
        }
    }
    $p = Get-Process -Id $ProcessId -ErrorAction SilentlyContinue
    $user = if ($p) { [int][WcmDrv]::GetGuiResources($p.Handle, 1) } else { $null }
    $gdi = if ($p) { [int][WcmDrv]::GetGuiResources($p.Handle, 0) } else { $null }
    return @{ handles = (Get-HandleTypes $ProcessId); windows = $w; threads = $t; user = $user; gdi = $gdi; windowError = [PerfWindows]::Error }
}

# [{ name, delta }] for every key whose count moved, biggest move first.
function Get-CountDelta([hashtable]$Before, [hashtable]$After) {
    $keys = @(@($Before.Keys) + @($After.Keys) | Sort-Object -Unique)
    return @(foreach ($k in $keys) {
            $d = [int]$After[$k] - [int]$Before[$k]
            if ($d -ne 0) { [pscustomobject]@{ name = $k; delta = $d } }
        }) | Sort-Object { -[math]::Abs($_.delta) }, name
}

# What moved between two Get-ObjectCensus results, for the JSON.
function Format-CensusDelta($A, $B) {
    if ($null -eq $A -or $null -eq $B) { return $null }
    $wa = 0; foreach ($v in $A.windows.Values) { $wa += $v }
    $wb = 0; foreach ($v in $B.windows.Values) { $wb += $v }
    $o = [ordered]@{
        handle_types = @(Get-CountDelta $A.handles $B.handles)
        windows = @(Get-CountDelta $A.windows $B.windows)
        threads = @(Get-CountDelta $A.threads $B.threads)
        window_count_delta = $wb - $wa
        user_object_delta = $(if ($null -ne $A.user -and $null -ne $B.user) { $B.user - $A.user } else { $null })
        gdi_object_delta = $(if ($null -ne $A.gdi -and $null -ne $B.gdi) { $B.gdi - $A.gdi } else { $null })
    }
    # USER objects that are not windows: menus, icons, cursors, hooks,
    # accelerator tables, DWP structures - not enumerable from outside.
    if ($null -ne $o.user_object_delta) { $o.user_non_window_delta = $o.user_object_delta - $o.window_count_delta }
    if ($B.windowError) { $o.window_reason = $B.windowError }
    return $o
}

# T3120: per-kind growth across a series of censuses (one per settled cycle):
# the least-squares slope of every kernel handle type, window class and thread
# group that moved at all, plus non-window USER objects, with the raw series
# beside each so a step is told apart from a steady climb.
function Get-CensusSlopes($Series) {
    $s = @($Series | Where-Object { $null -ne $_ })
    if ($s.Count -lt 2) { return $null }
    $rows = { param($pick)
        $keys = @($s | ForEach-Object { @((& $pick $_).Keys) } | Sort-Object -Unique)
        @(foreach ($k in $keys) {
                $ys = [double[]]@($s | ForEach-Object { [double][int](& $pick $_)[$k] })
                if (($ys | Sort-Object -Unique).Count -gt 1) { [pscustomobject]@{ name = $k; per_cycle = (Get-Slope $ys); series = @($ys | ForEach-Object { [int]$_ }) } }
            }) | Sort-Object { -[math]::Abs($_.per_cycle) }, name
    }
    $nonWin = @(foreach ($c in $s) {
            $wc = 0; foreach ($v in $c.windows.Values) { $wc += $v }
            if ($null -ne $c.user) { $c.user - $wc } else { $null }
        })
    return [ordered]@{
        method = 'T3120: Get-ObjectCensus after the last warm-up cycle and after each measured cycle; per_cycle = least-squares slope of that kind over the series; only kinds whose count moved are listed'
        handle_types = @(& $rows { param($c) $c.handles })
        windows = @(& $rows { param($c) $c.windows })
        threads = @(& $rows { param($c) $c.threads })
        user_non_window = [ordered]@{ per_cycle = $(if ($nonWin -notcontains $null) { Get-Slope ([double[]]$nonWin) } else { $null }); series = $nonWin }
    }
}

# Totals of one census, for a reader who wants the composition not the delta.
function Format-CensusTotals($C) {
    if ($null -eq $C) { return $null }
    $wc = 0; foreach ($v in $C.windows.Values) { $wc += $v }
    return [ordered]@{
        user = $C.user
        windows = $wc
        window_classes = @($C.windows.GetEnumerator() | Sort-Object Value -Descending | ForEach-Object { [pscustomobject]@{ name = $_.Key; count = $_.Value } })
        handle_types = @($C.handles.GetEnumerator() | Sort-Object Value -Descending | ForEach-Object { [pscustomobject]@{ name = $_.Key; count = $_.Value } })
        thread_groups = @($C.threads.GetEnumerator() | Sort-Object Value -Descending | ForEach-Object { [pscustomobject]@{ name = $_.Key; count = $_.Value } })
    }
}

# GPU engine utilisation charged to a pid, sampled once a second in a
# background job so the foreground can drive a workload meanwhile.
function Start-GpuSampler([int]$ProcessId, [int]$Seconds) {
    # One Get-Counter call per sample, so every sample is already emitted when
    # Stop-Job ends a sampler early (a single -MaxSamples call emits nothing
    # until it has them all).
    Start-Job -ArgumentList $ProcessId, $Seconds -ScriptBlock {
        param($procId, $n)
        for ($i = 0; $i -lt $n; $i++) {
            try {
                $set = Get-Counter -Counter "\GPU Engine(pid_${procId}_*)\Utilization Percentage" -SampleInterval 1 -MaxSamples 1 -ErrorAction Stop
                $tot = 0.0
                foreach ($c in $set.CounterSamples) { $tot += $c.CookedValue }
                [pscustomobject]@{ Sum = $tot }
            } catch { [pscustomobject]@{ Error = "$_" } }
        }
    }
}
function Stop-GpuSampler($Job) {
    [void](Wait-Job $Job -Timeout 120)
    $rows = @(Receive-Job $Job -ErrorAction SilentlyContinue)
    Remove-Job $Job -Force -ErrorAction SilentlyContinue
    $err = @($rows | Where-Object { $_.PSObject.Properties.Name -contains 'Error' })
    $ok = @($rows | Where-Object { $_.PSObject.Properties.Name -contains 'Sum' })
    if ($ok.Count -eq 0) {
        $why = if ($err.Count) { $err[0].Error } else { 'no samples' }
        return [pscustomobject]@{ gpu_engine_pct = $null; gpu_engine_peak_pct = $null; reason = "GPU Engine counters unreadable: $why" }
    }
    $avg = ($ok | Measure-Object -Property Sum -Average).Average
    $peak = ($ok | Measure-Object -Property Sum -Maximum).Maximum
    return [pscustomobject]@{ gpu_engine_pct = [math]::Round($avg, 2); gpu_engine_peak_pct = [math]::Round($peak, 2); samples = $ok.Count }
}

# Verbs go through the console twin when there is one: a release ghoztty.exe is
# a GUI-subsystem binary.
$cli = Join-Path (Split-Path $exe -Parent) 'ghoztty.com'
if (-not (Test-Path $cli)) { $cli = $exe }
function Invoke-Verb([string[]]$VerbArgs) {
    $o = @(& $cli @VerbArgs 2>&1 | ForEach-Object { "$_" }) -join "`n"
    return [pscustomobject]@{ Code = $LASTEXITCODE; Text = $o.Trim() }
}
# Every leaf pane in `+list --json` (objects carrying id + pid). Unrolled.
function Get-PaneLeaves {
    $r = Invoke-Verb @('+list', '--json')
    if ($r.Code -ne 0 -or [string]::IsNullOrWhiteSpace($r.Text)) { return @() }
    $acc = New-Object System.Collections.ArrayList
    $walk = $null
    $walk = {
        param($o)
        if ($null -eq $o) { return }
        if ($o -is [System.Array]) { foreach ($x in $o) { & $walk $x }; return }
        if ($o -is [System.Management.Automation.PSCustomObject]) {
            $names = @($o.PSObject.Properties.Name)
            if (($names -contains 'id') -and ($names -contains 'pid')) { [void]$acc.Add($o) }
            foreach ($p in $o.PSObject.Properties) { & $walk $p.Value }
        }
    }
    try { & $walk ($r.Text | ConvertFrom-Json) } catch { return @() }
    return $acc.ToArray()
}
function Wait-PaneCount([int]$Want, [int]$TimeoutSec = 20) {
    $deadline = (Get-Date).AddSeconds($TimeoutSec)
    do { if (@(Get-PaneLeaves).Count -eq $Want) { return $true }; Start-Sleep -Milliseconds 250 } while ((Get-Date) -lt $deadline)
    return $false
}

function Format-Sample($S) {
    return [ordered]@{
        private_mb  = $S.PrivMB
        working_set_mb = $S.WsMB
        handles     = $S.Handles
        gdi         = $S.Gdi
        user        = $S.User
        threads     = $S.Threads
        gpu_dedicated_mb = $S.GpuDedMB
        gpu_shared_mb    = $S.GpuShMB
        child_procs = $S.Procs
        child_private_mb = $S.ProcMB
    }
}
function Get-FullSample([int]$ProcessId, [string]$Label, [switch]$Settle) {
    $s = if ($Settle) { Wait-Settled $ProcessId $Label } else { Get-Sample $ProcessId $Label }
    $ws = (Get-Process -Id $ProcessId).WorkingSet64
    $s | Add-Member -NotePropertyName WsMB -NotePropertyValue ([math]::Round($ws / 1MB, 1))
    return $s
}

$launchBase = @('--config-default-files=false', '--confirm-close-surface=false', '--undo-timeout=1s') + $AppArg
$script:app = $null
$script:appEnvChecks = @()
function Start-App([bool]$Persist, [string[]]$Extra = @(), [string]$Bin = $exe) {
    $err = Join-Path $work ("app-{0}.err" -f ([guid]::NewGuid().ToString('N').Substring(0, 6)))
    $a = $launchBase + @("--session-persistence=$($Persist.ToString().ToLower())") + $Extra
    $script:app = Start-OnTestDesktop -Exe $Bin -StdErr $err -Arguments $a -AllowReleaseBuild:($isRelease -or $Bin -ne $exe)
    $script:appErr = $err
    # T3231: what this launch actually holds of every -AppEnv knob.
    if ($appEnvMap.Count) {
        $names = @($appEnvMap.Keys)
        try { $seen = Get-ProcessEnvValues -ProcessId $script:app.Pid -Names $names; $why = $null }
        catch { $seen = $null; $why = "$_" }
        $script:appEnvChecks += [pscustomobject]@{ Pid = $script:app.Pid; Seen = $seen; Error = $why }
    }
    $top = Wait-TestWindow -ProcessId $script:app.Pid -Class 'GhozttyWindow' -TimeoutMs 30000
    if ($top -eq [IntPtr]::Zero) { throw "the app window never appeared (stderr: $err)" }
    [void](Set-TestWindowPos -Window ([IntPtr]$top) -X 20 -Y 20 -Width 1400 -Height 900)
    $deadline = (Get-Date).AddSeconds(20)
    do { if (@(Get-PaneLeaves).Count -ge 1) { break }; Start-Sleep -Milliseconds 300 } while ((Get-Date) -lt $deadline)
    return [pscustomobject]@{ Pid = $script:app.Pid; Top = [IntPtr]$top }
}
function Stop-App([string]$Bin = $exe) { [void](Stop-RepoGhoztty -Exe $Bin -AppOnly -SettleMs 500) }

# T3242: one idle span of one exe in a fresh app - the reference arm's unit.
# The same settle and span as the idle phase; CPU (tick and exact cycles) and
# context switches only, no attribution.
function Measure-IdleArm([string]$Bin) {
    try {
        $a = Start-App $false @() $Bin
        Start-Sleep -Seconds 10
        $s0 = Get-Snap $a.Pid
        Start-Sleep -Seconds $IdleSeconds
        $s1 = Get-Snap $a.Pid
        return Get-Rate $s0 $s1
    } finally { Stop-App $Bin }
}
function Get-Median([double[]]$V) {
    $v = @($V | Sort-Object)
    if (-not $v.Count) { return $null }
    if ($v.Count % 2) { return $v[[int][math]::Floor($v.Count / 2)] }
    return ($v[$v.Count / 2 - 1] + $v[$v.Count / 2]) / 2.0
}

# T3059 (PA-C02): where the app's GHOZTTY_PERF lines land. A Debug exe is a
# console app and logs to the stderr Start-App redirects; a release exe is
# GUI-subsystem and appends to %LOCALAPPDATA%\ghoztty\ghoztty.log, which the
# -ReleaseSandbox isolation points at this run's private profile.
function Get-AppLogPath {
    if ($isRelease) { return (Join-Path $env:LOCALAPPDATA 'ghoztty\ghoztty.log') }
    return $script:appErr
}
function Get-FileLength([string]$Path) {
    if (-not $Path -or -not (Test-Path -LiteralPath $Path)) { return 0L }
    return (Get-Item -LiteralPath $Path).Length
}
# The text appended to $Path since byte $Offset (shared read: the app still
# holds the file open).
function Read-FileFrom([string]$Path, [long]$Offset) {
    if (-not $Path -or -not (Test-Path -LiteralPath $Path)) { return '' }
    $fs = [IO.File]::Open($Path, 'Open', 'Read', 'ReadWrite,Delete')
    try {
        if ($Offset -gt $fs.Length) { $Offset = 0 }
        [void]$fs.Seek($Offset, 'Begin')
        $sr = New-Object IO.StreamReader($fs, [Text.Encoding]::UTF8)
        return $sr.ReadToEnd()
    } finally { $fs.Close() }
}

function Get-AgentInfo {
    $r = Invoke-Verb @('+sessions', '--agent', '--json')
    try { return ($r.Text | ConvertFrom-Json) } catch { return $null }
}
function Get-SessionRows {
    $r = Invoke-Verb @('+sessions', '--json')
    if ($r.Code -ne 0 -or [string]::IsNullOrWhiteSpace($r.Text)) { return @() }
    try { $j = $r.Text | ConvertFrom-Json } catch { return @() }
    return @($j | ForEach-Object { $_ })
}
# A cold sandbox has no agent and the first app gives up on it after ~2 s, so
# bring one app up purely to start the agent; apps started after it find it
# running. Returns the agent pid (T3016: shared by the agent phase and
# -BusyPersistence).
function Start-SandboxAgent {
    [void](Start-App $true)
    $agentPid = $null
    $deadline = (Get-Date).AddSeconds(40)
    do {
        Start-Sleep -Milliseconds 500
        $info = Get-AgentInfo
        if ($info -and $info.agent_pid) { $agentPid = [int]$info.agent_pid }
    } while (-not $agentPid -and (Get-Date) -lt $deadline)
    if (-not $agentPid) { throw 'no agent came up for the sandbox lineage' }
    Stop-App
    Start-Sleep -Seconds 2
    return $agentPid
}

# T3033: the WebView2 tree this app spawned - every msedgewebview2.exe whose
# parent chain reaches the app (one environment per app, so its browser is the
# app's child and the renderer, GPU and utility processes are the browser's)
# - with each process's role from the --type= switch on its command line (the
# browser process has none).
function Get-WebViewTree([int]$ProcessId) {
    $desc = Get-Descendants $ProcessId
    $wv = @($desc | Where-Object { "$($_.Name)" -ieq 'msedgewebview2.exe' })
    $cmd = @{}
    if ($wv.Count) {
        $filter = (@($wv | ForEach-Object { "ProcessId=$([int]$_.ProcessId)" })) -join ' OR '
        foreach ($p in @(Get-CimInstance Win32_Process -Filter $filter -Property ProcessId, CommandLine -ErrorAction SilentlyContinue)) {
            $cmd[[int]$p.ProcessId] = "$($p.CommandLine)"
        }
    }
    $rows = New-Object System.Collections.ArrayList
    foreach ($d in $wv) {
        $role = 'browser'
        if ("$($cmd[[int]$d.ProcessId])" -match '--type=([A-Za-z0-9-]+)') { $role = $Matches[1] }
        [void]$rows.Add([pscustomobject]@{ Pid = [int]$d.ProcessId; Role = $role; PrivMB = [double]$d.PrivatePageCount / 1MB })
    }
    return $rows.ToArray()
}
# CPU (100 ns) of each pid now; a pid that has exited is absent.
function Get-PidCpu([int[]]$Pids) {
    $o = @{}
    # A $null from an empty tree casts to pid 0, the System Idle Process.
    foreach ($p in $Pids) { if ($p -le 0) { continue }; $r = [PerfSnap]::Read($p); if ($null -ne $r) { $o[$p] = $r[0] } }
    return $o
}
# T3174: working set and private working set for each row of a tree, in MB
# (WsMB / PrivWsMB). Private bytes alone could not see T3035's hidden-viewer
# saving: a low memory target and a suspend give back resident pages (trimmed
# working set, dropped caches), not committed memory. Only at the sample
# points - the perf class enumerates every process, too slow for the
# tree-stability poll. A row whose process exited, or a provider that did not
# answer, keeps no figure (null, never 0).
function Add-WebViewWorkingSet($Tree) {
    $tree = @($Tree | Where-Object { $null -ne $_ })
    if ($tree.Count -eq 0) { return , $tree }
    $pws = @{}
    try {
        $filter = (@($tree | ForEach-Object { "IDProcess=$([int]$_.Pid)" })) -join ' OR '
        foreach ($r in @(Get-CimInstance Win32_PerfRawData_PerfProc_Process -Filter $filter -Property IDProcess, WorkingSetPrivate -OperationTimeoutSec 20 -ErrorAction Stop)) {
            $pws[[int]$r.IDProcess] = [double]$r.WorkingSetPrivate / 1MB
        }
    } catch { }
    foreach ($t in $tree) {
        $ws = $null
        $p = Get-Process -Id $t.Pid -ErrorAction SilentlyContinue
        if ($null -ne $p) { $ws = [double]$p.WorkingSet64 / 1MB }
        $t | Add-Member -NotePropertyName WsMB -NotePropertyValue $ws -Force
        $t | Add-Member -NotePropertyName PrivWsMB -NotePropertyValue $(if ($pws.ContainsKey($t.Pid)) { $pws[$t.Pid] } else { $null }) -Force
    }
    return , $tree
}
# Sum of a column over rows; null when no row carries it (never a fake 0).
function Get-ColumnSum($Rows, [string]$Name) {
    $have = @($Rows | Where-Object { $null -ne $_.PSObject.Properties[$Name] -and $null -ne $_.$Name })
    if ($have.Count -eq 0) { return $null }
    $s = 0.0; foreach ($x in $have) { $s += $x.$Name }
    return [math]::Round($s, 1)
}
# One tree as JSON numbers: process count, renderer count, private MB, and the
# per-role breakdown (an array, so -Compare does not score it). A tree that
# went through Add-WebViewWorkingSet also carries working_set_mb and
# private_ws_mb (whole tree, the renderers alone, and per role).
function Format-WebViewTree($Tree) {
    # An empty tree arrives as $null (a function's empty array unrolls to
    # nothing), and @($null) is one element - drop it.
    $tree = @($Tree | Where-Object { $null -ne $_ })
    $priv = 0.0; foreach ($t in $tree) { $priv += $t.PrivMB }
    $hasWs = @($tree | Where-Object { $null -ne $_.PSObject.Properties['WsMB'] }).Count -gt 0
    $o = [ordered]@{
        procs = $tree.Count
        renderer_procs = @($tree | Where-Object { $_.Role -eq 'renderer' }).Count
        private_mb = [math]::Round($priv, 1)
    }
    if ($hasWs) {
        $rend = @($tree | Where-Object { $_.Role -eq 'renderer' })
        $o.working_set_mb = Get-ColumnSum $tree 'WsMB'
        $o.private_ws_mb = Get-ColumnSum $tree 'PrivWsMB'
        $o.renderer_private_mb = Get-ColumnSum $rend 'PrivMB'
        $o.renderer_working_set_mb = Get-ColumnSum $rend 'WsMB'
        $o.renderer_private_ws_mb = Get-ColumnSum $rend 'PrivWsMB'
    }
    $o.roles = @($tree | Group-Object Role | Sort-Object Name | ForEach-Object {
            $m = 0.0; foreach ($x in $_.Group) { $m += $x.PrivMB }
            $row = [ordered]@{ role = $_.Name; procs = $_.Count; private_mb = [math]::Round($m, 1) }
            if ($hasWs) { $row.working_set_mb = Get-ColumnSum $_.Group 'WsMB'; $row.private_ws_mb = Get-ColumnSum $_.Group 'PrivWsMB' }
            [pscustomobject]$row })
    return $o
}
# T3174: per viewer pane, whether the app logged its page suspended
# (ViewerPane.zig onTrySuspendCompleted: "viewer pane <id>: TrySuspend
# suspended", log.debug) in $Text. Debug builds only: a release exe logs no
# debug lines, so its state is unknown (null), never false.
function Get-ViewerSuspendState([hashtable]$IdsByName, [string]$Text, [bool]$Known) {
    $o = [ordered]@{}
    foreach ($n in @($IdsByName.Keys | Sort-Object)) {
        if (-not $Known -or -not $IdsByName[$n]) { $o[$n] = $null; continue }
        $id = [regex]::Escape("$($IdsByName[$n])")
        $o[$n] = [regex]::IsMatch($Text, "viewer pane ${id}: TrySuspend suspended")
    }
    return $o
}
# CPU % of one core charged to a WebView2 tree between two Get-PidCpu reads:
# a process alive at both ends counts its delta, one born inside the span its
# whole lifetime (all of which fell inside it); one that exited inside the
# span is lost, and the count of those is returned beside the figure.
function Get-TreeCpuPct([hashtable]$Before, [hashtable]$After, [double]$Seconds) {
    $cpu = 0.0
    foreach ($p in $After.Keys) {
        if ($Before.ContainsKey($p)) { $cpu += ($After[$p] - $Before[$p]) / 1e7 } else { $cpu += $After[$p] / 1e7 }
    }
    $lost = @($Before.Keys | Where-Object { -not $After.ContainsKey($_) }).Count
    return [pscustomobject]@{ cpu_pct = [math]::Round(100.0 * $cpu / $Seconds, 2); cpu_s = [math]::Round($cpu, 3); exited_in_span = $lost }
}
# The app process alone (no descendants), for the viewer phase's blocks.
function Format-AppSample($S) {
    return [ordered]@{ private_mb = $S.PrivMB; gdi = $S.Gdi; user = $S.User; handles = $S.Handles; threads = $S.Threads }
}
# Viewer windows under the top window: [total, visible-with-size].
function Get-ViewerWindowCount([IntPtr]$Top) {
    $all = @(Get-TestChildWindows -Window $Top -Class 'GhozttyViewer')
    $vis = @($all | Where-Object { $_.Visible -and $_.Width -gt 0 -and $_.Height -gt 0 })
    return @($all.Count, $vis.Count)
}
# ctrl+shift+t on the first visible terminal pane; the new tab's listed pane,
# found as the one leaf not in $Known. Throws when no tab opens.
function Open-TerminalTab($App, [string[]]$Known) {
    $panes = @(Get-TestChildWindows -Window $App.Top -Class 'GhozttyTerminal' | Where-Object { $_.Visible -and $_.Width -gt 0 })
    if ($panes.Count -lt 1) { throw 'no visible terminal pane to open a tab from' }
    $hw = [IntPtr][int64]$panes[0].Hwnd
    $f = Focus-TestWindow -Window $App.Top -Child $hw
    $k = Send-TestKeys -Window $App.Top -Target $hw -Modifiers ctrl, shift -Key T
    if (-not ($f -and $k)) { throw "ctrl+shift+t was not delivered (focus=$f keys=$k)" }
    $tabPane = $null
    $deadline = (Get-Date).AddSeconds(20)
    do { Start-Sleep -Milliseconds 300; $tabPane = @(Get-PaneLeaves | Where-Object { $Known -notcontains $_.id }) | Select-Object -First 1 } while ($null -eq $tabPane -and (Get-Date) -lt $deadline)
    if ($null -eq $tabPane) { throw 'ctrl+shift+t opened no listed pane' }
    return $tabPane
}

$result = [ordered]@{
    exe = $exe
    build = $Build
    version = ((& $cli +version 2>$null | ForEach-Object { "$_" }) -join ' ').Trim()
}
$want = if ($Phase -contains 'all') { @('idle', 'busy', 'cycle', 'viewer', 'agent', 'anim') } else { $Phase }
$failed = $false

[void](Stop-RepoGhoztty -Exe $exe -SettleMs 500 -ScopeToLineage)
Start-TestForegroundWatch
$td = New-TestDesktop
$script:testDesktopName = if ($td.Interactive) { '' } else { $td.Name }
try {
    # ------------------------------------------------------------ idle
    if ($want -contains 'idle') {
        Write-Host "[$Build] idle: 1 window, 1 pane, $IdleSeconds s"
        try {
            $a = Start-App $false
            Start-Sleep -Seconds 10
            $job = Start-GpuSampler $a.Pid ([math]::Min($IdleSeconds, 30))
            $t0 = Get-ThreadCtx $a.Pid
            $c0 = Get-ThreadCycles $t0
            $s0 = Get-Snap $a.Pid
            $tr0 = [PerfSnap]::TimerResolution100ns()
            Start-Sleep -Seconds $IdleSeconds
            $s1 = Get-Snap $a.Pid
            $tr1 = [PerfSnap]::TimerResolution100ns()
            $t1 = Get-ThreadCtx $a.Pid
            $c1 = Get-ThreadCycles $t1
            $gpu = Stop-GpuSampler $job
            $r = Get-Rate $s0 $s1
            $result.idle = [ordered]@{
                method = "1 window 1400x900, 1 cmd pane at its prompt, persistence off; 10 s settle, then CPU time and summed thread context switches (NtQuerySystemInformation class 5) over $IdleSeconds s; GPU Engine(pid_*) utilisation summed over engines, 1 s samples, first 30 s. cpu_pct is user+kernel tick-charged time (baselines 1-3: user only); cpu_cycle_pct is the exact cycle count at the nominal $([math]::Round($script:cycleHz / 1e6)) MHz (T3111)"
                cpu_pct = $r.cpu_pct
                cpu_user_pct = $r.cpu_user_pct
                cpu_kernel_pct = $r.cpu_kernel_pct
                cpu_ticks = $r.cpu_ticks
                cpu_cycle_pct = $r.cpu_cycle_pct
                mcycles_per_s = $r.mcycles_per_s
                # The system clock interval at both ends (ms): another
                # process's timeBeginPeriod changes how often the app's
                # timers can fire, which no number of ours would show.
                timer_resolution_ms = @($(if ($tr0 -gt 0) { [math]::Round($tr0 / 1e4, 3) } else { $null }), $(if ($tr1 -gt 0) { [math]::Round($tr1 / 1e4, 3) } else { $null }))
                wakeups_per_s = $r.wakeups_per_s
                threads = $s1.Threads
                gpu_engine_pct = $gpu.gpu_engine_pct
                gpu_engine_peak_pct = $gpu.gpu_engine_peak_pct
            }
            if ($gpu.reason) { $result.idle.gpu_reason = $gpu.reason }
            $result.idle.wakeup_attribution = Get-WakeupAttribution $a.Pid $t0 $t1 $r.wall_s -CyBefore $c0 -CyAfter $c1
            $result.idle.memory = Format-Sample (Get-FullSample $a.Pid 'idle')
            $result.idle.objects = Format-CensusTotals (Get-ObjectCensus $a.Pid)
        } catch { $failed = $true; $result.idle = [ordered]@{ error = "$_" } }
        finally { Stop-App }
        # T3242: the reference arm. The span above is head round 1; then
        # ref, head, ref, ... so each arm sees the same box at the same time.
        if ($refBin -and -not $result.idle.error) {
            Write-Host "[$Build] idle reference arm: $ReferenceRounds round(s) of $refBin interleaved with this build"
            try {
                $rounds = @([pscustomobject]@{ arm = 'head'; cpu_cycle_pct = $r.cpu_cycle_pct; cpu_pct = $r.cpu_pct; wakeups_per_s = $r.wakeups_per_s })
                for ($i = 0; $i -lt $ReferenceRounds; $i++) {
                    $rr = Measure-IdleArm $refBin
                    $rounds += [pscustomobject]@{ arm = 'ref'; cpu_cycle_pct = $rr.cpu_cycle_pct; cpu_pct = $rr.cpu_pct; wakeups_per_s = $rr.wakeups_per_s }
                    if ($i -lt $ReferenceRounds - 1) {
                        $hr = Measure-IdleArm $exe
                        $rounds += [pscustomobject]@{ arm = 'head'; cpu_cycle_pct = $hr.cpu_cycle_pct; cpu_pct = $hr.cpu_pct; wakeups_per_s = $hr.wakeups_per_s }
                    }
                }
                $head = @($rounds | Where-Object { $_.arm -eq 'head' }); $ref = @($rounds | Where-Object { $_.arm -eq 'ref' })
                $hc = Get-Median @($head | ForEach-Object { $_.cpu_cycle_pct } | Where-Object { $null -ne $_ })
                $rc = Get-Median @($ref | ForEach-Object { $_.cpu_cycle_pct } | Where-Object { $null -ne $_ })
                $hw = Get-Median @($head | ForEach-Object { $_.wakeups_per_s })
                $rw = Get-Median @($ref | ForEach-Object { $_.wakeups_per_s })
                # Each arm's own round-to-round spread, (max - min) / median:
                # -Compare widens the ratio's tolerance to it (the T3080 rule).
                $spr = {
                    param($V, $M)
                    $v = @($V | Where-Object { $null -ne $_ })
                    if ($v.Count -lt 2 -or -not $M) { return $null }
                    $mm = $v | Measure-Object -Minimum -Maximum
                    return [math]::Round(100.0 * ($mm.Maximum - $mm.Minimum) / $M, 1)
                }
                $refVer = (@(& $refBin +version 2>$null | ForEach-Object { "$_".Trim() } | Where-Object { $_ }) | Select-Object -First 1)
                $result.idle.vs_reference = [ordered]@{
                    method = "the reference arm (T3242): $(@($rounds | ForEach-Object { $_.arm }) -join ', ') - each a fresh app, 10 s settle, $IdleSeconds s span, in this one session; ratios are head median / reference median, so the box's drift (core placement, background load) divides out. -Compare scores the ratios across sessions, where it refuses absolute idle CPU"
                    reference_exe = $refBin
                    reference_version = $refVer
                    reference_sha256 = (Get-FileHash -Algorithm SHA256 -LiteralPath $refBin).Hash.Substring(0, 16).ToLower()
                    rounds = $rounds
                    head_cycle_pct = $(if ($null -ne $hc) { [math]::Round($hc, 3) } else { $null })
                    ref_cycle_pct = $(if ($null -ne $rc) { [math]::Round($rc, 3) } else { $null })
                    head_wakeups_per_s = [math]::Round($hw, 1)
                    ref_wakeups_per_s = [math]::Round($rw, 1)
                    cycle_ratio = $(if ($hc -and $rc -gt 0) { [math]::Round($hc / $rc, 3) } else { $null })
                    wakeups_ratio = $(if ($rw -gt 0) { [math]::Round($hw / $rw, 3) } else { $null })
                    spread = [ordered]@{
                        head_cycle_spread_pct = (& $spr @($head | ForEach-Object { $_.cpu_cycle_pct }) $hc)
                        ref_cycle_spread_pct = (& $spr @($ref | ForEach-Object { $_.cpu_cycle_pct }) $rc)
                        head_wakeups_spread_pct = (& $spr @($head | ForEach-Object { $_.wakeups_per_s }) $hw)
                        ref_wakeups_spread_pct = (& $spr @($ref | ForEach-Object { $_.wakeups_per_s }) $rw)
                    }
                }
                if ($null -eq $result.idle.vs_reference.cycle_ratio) { $result.idle.vs_reference.reason = 'no exact cycle count on this box (cpu_cycle_pct null), so no cycle ratio' }
                Write-Host ("[$Build] idle vs reference: head {0}% ref {1}% cycle_ratio {2}; wakeups {3}/{4} ratio {5}" -f $result.idle.vs_reference.head_cycle_pct, $result.idle.vs_reference.ref_cycle_pct, $result.idle.vs_reference.cycle_ratio, $result.idle.vs_reference.head_wakeups_per_s, $result.idle.vs_reference.ref_wakeups_per_s, $result.idle.vs_reference.wakeups_ratio)
            } catch { $failed = $true; $result.idle.vs_reference = [ordered]@{ error = "$_" } }
        }
    }

    # ------------------------------------------------------------ busy
    # T3302 (PA-C22): one pass per output path. Exec (persistence off) keeps
    # the historical keys busy/resize; the agent path (the default pane type)
    # writes busy_agent/resize_agent, so -Compare scores each against itself.
    $busyPasses = @(switch ($BusyPath) {
            'exec' { @{ Persist = $false; Key = 'busy'; ResizeKey = 'resize' } }
            'agent' { @{ Persist = $true; Key = 'busy_agent'; ResizeKey = 'resize_agent' } }
            default { @{ Persist = $false; Key = 'busy'; ResizeKey = 'resize' }; @{ Persist = $true; Key = 'busy_agent'; ResizeKey = 'resize_agent' } }
        })
    if ($want -contains 'busy') { foreach ($busyPass in $busyPasses) {
        $busyPersist = [bool]$busyPass.Persist
        $busyKey = $busyPass.Key; $resizeKey = $busyPass.ResizeKey
        # T3080: the span runs -BusyRepeats times, each in a fresh app, and
        # the record holds the MEDIAN with the spread beside it.
        $reps = [math]::Max(1, $BusyRepeats)
        if ($sampleBusy -and $busyPersist -and $reps -gt 1) {
            Write-Host '  -SampleAgent perturbs the span it samples, so busy runs once'
            $reps = 1
        }
        Write-Host "[$Build] $busyKey ($(if ($busyPersist) { 'persistence on: the session agent path' } else { 'persistence off: the local pty path' })): type a $BusyMB MB file, then $ResizeSeconds s of resizes, $reps time(s)"
        $busyRuns = @(); $resizeRuns = @()
        try {
            $big = Join-Path $work "big-$BusyText.txt"
            if (-not (Test-Path $big)) {
                if ($BusyText -eq 'cjk') {
                    # U+4E00..U+9FFF, 40 ideographs (80 columns) per line, the
                    # whole block once per chunk, so each pass walks every glyph.
                    $sb = New-Object Text.StringBuilder
                    $col = 0
                    for ($cp = 0x4E00; $cp -le 0x9FFF; $cp++) {
                        [void]$sb.Append([char]$cp)
                        $col++
                        if ($col -eq 40) { [void]$sb.Append("`r`n"); $col = 0 }
                    }
                    [void]$sb.Append("`r`n")
                    $chunk = (New-Object Text.UTF8Encoding($false)).GetBytes($sb.ToString())
                } else {
                    $line = ('0123456789abcdefghijklmnopqrstuvwxyz' * 3) + "`r`n"
                    $chunk = [Text.Encoding]::ASCII.GetBytes(($line * 4096))
                }
                $fs = [IO.File]::Create($big)
                try { while ($fs.Length -lt $BusyMB * 1MB) { $fs.Write($chunk, 0, $chunk.Length) } } finally { $fs.Close() }
            }
            $typeCmd = if ($BusyText -eq 'cjk') { "chcp 65001 >nul & type `"$big`"" } else { "type `"$big`"" }
            $marker = Join-Path $work 'busy.done'
            $agentExe = Join-Path (Split-Path $exe) 'ghoztty-agent.exe'
            # Every ghoztty-agent.exe of THIS build (the daemon and its
            # per-session holders): pid -> snap.
            function Get-AgentFamilySnaps {
                $m = @{}
                foreach ($p in @(Get-CimInstance Win32_Process -Filter "Name='ghoztty-agent.exe'" -ErrorAction SilentlyContinue)) {
                    if ($p.ExecutablePath -and ([IO.Path]::GetFullPath($p.ExecutablePath) -ieq [IO.Path]::GetFullPath($agentExe))) {
                        $sn = Get-Snap ([int]$p.ProcessId)
                        if ($sn) { $m[[int]$p.ProcessId] = $sn }
                    }
                }
                return $m
            }
            if ($busyPersist) { [void](Start-SandboxAgent) }
            for ($rep = 1; $rep -le $reps; $rep++) {
            try {
            Remove-Item $marker -ErrorAction SilentlyContinue
            # T3059: the busy app alone runs under GHOZTTY_PERF (an -AppEnv
            # value wins), so the other phases measure the build as shipped.
            $perfWas = $env:GHOZTTY_PERF
            if (-not $perfWas) { $env:GHOZTTY_PERF = '1' }
            try { $a = Start-App $busyPersist } finally { $env:GHOZTTY_PERF = $perfWas }
            Start-Sleep -Seconds 6
            $anchor = @(Get-PaneLeaves)[0].id
            $job = Start-GpuSampler $a.Pid 120
            $f0 = if ($busyPersist) { Get-AgentFamilySnaps } else { @{} }
            $perfLog = Get-AppLogPath
            $perfOff = Get-FileLength $perfLog
            $t0 = Get-ThreadCtx $a.Pid
            $c0 = Get-ThreadCycles $t0
            $bx0 = Get-BoxTimes
            $s0 = Get-Snap $a.Pid
            $sampler = $null
            if ($sampleBusy -and $busyPersist) {
                $sampleOut = [IO.Path]::GetFullPath($SampleAgent)
                $sampleLog = [IO.Path]::ChangeExtension($sampleOut, '.txt')
                $sampler = Start-Process powershell -WindowStyle Hidden -PassThru -RedirectStandardOutput $sampleLog -ArgumentList @(
                    '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$(Join-Path $PSScriptRoot 'cpu-sample.ps1')`"",
                    '-ImagePath', "`"$agentExe`"", '-StopFile', "`"$marker`"", '-Seconds', '600', '-Top', '25',
                    '-Out', "`"$sampleOut`"", '-Folded', "`"$([IO.Path]::ChangeExtension($sampleOut, '.folded'))`"")
                $null = $sampler.Handle
                Start-Sleep -Seconds 3   # Add-Type compile + first scan, before the flood starts
            }
            # T4358: on the agent path the app only quits between runs, so the
            # agent keeps the previous run's sessions and this app RESTORES
            # them - and +split --name=perfbusy then reuses the restored pane
            # ("already exists ... reused it, no split created"), runs no
            # command, and the run read as a 600 s output stall. Each run now
            # closes its busy pane before the app stops (below); this is the
            # refusal if that ever stops holding.
            $startLeaves = @(Get-PaneLeaves).Count
            if ($startLeaves -gt 1) { throw "the app came up with $startLeaves panes, not 1 - an earlier run's sessions were restored, so this run would measure a reused pane (T4358)" }
            $r = Invoke-Verb @('+split', "--target=$anchor", '--name=perfbusy', '--direction=right', "--command=$typeCmd & echo done> `"$marker`"")
            if ($r.Code -ne 0) { throw "+split for the busy pane failed: $($r.Text)" }
            if ("$($r.Text)" -match 'reused it') { throw "+split reused an existing perfbusy pane instead of starting the busy command: $($r.Text) (T4358)" }
            $deadline = (Get-Date).AddSeconds(600)
            while (-not (Test-Path $marker) -and (Get-Date) -lt $deadline) { Start-Sleep -Milliseconds 100 }
            $s1 = Get-Snap $a.Pid
            $bx1 = Get-BoxTimes
            $t1 = Get-ThreadCtx $a.Pid
            $c1 = Get-ThreadCycles $t1
            $f1 = if ($busyPersist) { Get-AgentFamilySnaps } else { @{} }
            if ($sampler) {
                if (-not $sampler.WaitForExit(60000)) { try { $sampler.Kill() } catch { } }
                $result.agent_sample = [ordered]@{ report = $sampleOut; log = $sampleLog; note = 'cpu-sample.ps1 ran over the busy span: this run''s busy wall/cpu are perturbed by the sampling' }
            }
            # The last counter window closes up to a second after the output
            # stops; give it that second before reading the log back.
            Start-Sleep -Milliseconds 1500
            $perfText = Read-FileFrom $perfLog $perfOff
            Stop-Job $job -ErrorAction SilentlyContinue
            $gpu = Stop-GpuSampler $job
            if (-not (Test-Path $marker)) { throw 'the busy pane never finished its output within 600 s' }
            $rb = Get-Rate $s0 $s1
            $agentBusy = $null
            if ($busyPersist) {
                # A process alive at both ends counts its delta; one born during
                # the span (the busy pane's holder) counts its whole lifetime,
                # all of which fell inside the span.
                $daemonS = 0.0; $holderS = 0.0; $n = 0
                foreach ($procId in $f1.Keys) {
                    $end = $f1[$procId]
                    $cpu = if ($f0.ContainsKey($procId)) { ($end.Cpu100ns - $f0[$procId].Cpu100ns) / 1e7 } else { $end.Cpu100ns / 1e7 }
                    if ($f0.ContainsKey($procId)) { $daemonS += $cpu } else { $holderS += $cpu }
                    $n++
                }
                $agentBusy = [ordered]@{
                    method = 'every ghoztty-agent.exe of this build (daemon + per-session holders): CPU delta over the busy span for a process alive at both ends, whole-lifetime CPU for one born inside it (the busy pane''s holder)'
                    processes = $n
                    agent_cpu_s = [math]::Round($daemonS + $holderS, 3)
                    existing_cpu_s = [math]::Round($daemonS, 3)
                    new_holder_cpu_s = [math]::Round($holderS, 3)
                }
            }
            $run = [ordered]@{
                run = $rep
                wall_s = $rb.wall_s
                cpu_s = $rb.cpu_s
                cpu_pct = $rb.cpu_pct
                # T3080: the exact cycle count as seconds at the nominal clock -
                # a second CPU reading beside the tick-charged cpu_s.
                cpu_cycle_s = $(if ($null -ne $rb.mcycles_per_s -and $script:cycleHz -gt 0) { [math]::Round($rb.mcycles_per_s * 1e6 * $rb.wall_s / $script:cycleHz, 3) } else { $null })
                wakeups_per_s = $rb.wakeups_per_s
                gpu_engine_pct = $gpu.gpu_engine_pct
                gpu_engine_peak_pct = $gpu.gpu_engine_peak_pct
                # T3080: what everything ELSE on the box burned over the span,
                # percent of all cores - the other lanes' builds and sweeps.
                box_other_cpu_pct = (Get-BoxOtherPct $bx0 $bx1 $rb.cpu_s $rb.wall_s)
            }
            if ($gpu.reason) { $run.gpu_reason = $gpu.reason }
            if ($agentBusy) { $run.agent = $agentBusy }
            # T3059 (PA-C02): what the busy CPU was spent on - the app's own
            # reader/renderer counters, and CPU and context switches by thread.
            $run.perf = Get-PerfCounters $perfText
            $run.wakeup_attribution = Get-WakeupAttribution $a.Pid $t0 $t1 $rb.wall_s -CyBefore $c0 -CyAfter $c1
            $busyRuns += [pscustomobject]$run
            Start-Sleep -Seconds 3

            $job = Start-GpuSampler $a.Pid $ResizeSeconds
            $s0 = Get-Snap $a.Pid
            $sw = [Diagnostics.Stopwatch]::StartNew()
            $i = 0
            while ($sw.Elapsed.TotalSeconds -lt $ResizeSeconds) {
                $w = 900 + (($i * 37) % 600); $h = 600 + (($i * 23) % 350)
                [void](Set-TestWindowPos -Window $a.Top -X 20 -Y 20 -Width $w -Height $h)
                Start-Sleep -Milliseconds 50
                $i++
            }
            $s1 = Get-Snap $a.Pid
            $gpu = Stop-GpuSampler $job
            $rr = Get-Rate $s0 $s1
            $resizeRuns += [pscustomobject][ordered]@{
                run = $rep
                resizes = $i
                cpu_pct = $rr.cpu_pct
                wakeups_per_s = $rr.wakeups_per_s
                gpu_engine_pct = $gpu.gpu_engine_pct
                gpu_engine_peak_pct = $gpu.gpu_engine_peak_pct
                gpu_reason = $gpu.reason
            }
            } catch { throw "$busyKey run $rep of ${reps}: $_" }
            finally {
                # T4358: end the busy pane's agent session, so the next run's
                # fresh app does not restore it (see the refusal above).
                if ($busyPersist) {
                    [void](Invoke-Verb @('+close', '--target=perfbusy', '--force'))
                    Start-Sleep -Milliseconds 800
                }
                Stop-App
            }
            Write-Host ("  run {0}/{1}: cpu_s {2} wall_s {3} cycle_s {4} box_other {5}%" -f $rep, $reps, $run.cpu_s, $run.wall_s, $run.cpu_cycle_s, $run.box_other_cpu_pct)
            }

            # T3080: the record is the median run-set, not one draw.
            $busyKeys = @('wall_s', 'cpu_s', 'cpu_pct', 'cpu_cycle_s', 'wakeups_per_s', 'gpu_engine_pct', 'gpu_engine_peak_pct')
            $sum = Get-PerfRunSummary $busyRuns $busyKeys 'cpu_s'
            $mid = $busyRuns[$sum.MedianRun]
            $busyRec = [ordered]@{
                method = "+split a cmd pane running ``type`` of a $BusyMB MB file ($(if ($BusyText -eq 'cjk') { '40-ideograph UTF-8 lines walking U+4E00..U+9FFF' } else { '108-char ASCII lines' })) then writing a marker; wall time from the split to the marker, app CPU over the same span; GPU Engine(pid_*) summed, 1 s samples. Run $reps time(s), each in a fresh app (T3080): every scalar is the MEDIAN over the runs; agent, perf and wakeup_attribution are the median-cpu_s run's; spread is the run-to-run range"
                output_mb = $BusyMB
                persistence = $busyPersist
                repeats = $reps
            }
            foreach ($k in $busyKeys) { $busyRec[$k] = $sum.Medians[$k] }
            if ($mid.gpu_reason) { $busyRec.gpu_reason = $mid.gpu_reason }
            if ($mid.agent) { $busyRec.agent = $mid.agent }
            $busyRec.perf = $mid.perf
            $busyRec.wakeup_attribution = $mid.wakeup_attribution
            $sp = $sum.Spread
            $sp.box_other_cpu_pct_max = (@($busyRuns | ForEach-Object { $_.box_other_cpu_pct } | Where-Object { $null -ne $_ }) | Measure-Object -Maximum).Maximum
            $sp.median_run = $mid.run
            $sp.note = 'cpu_s_spread_pct is (max - min) / median over this build''s own runs: a change in median busy CPU smaller than it cannot be told from run-to-run noise on this box. box_other_cpu_pct is what other processes burned over each span, percent of all cores'
            $busyRec.spread = $sp
            $busyRec.runs = @($busyRuns | ForEach-Object { [ordered]@{ run = $_.run; wall_s = $_.wall_s; cpu_s = $_.cpu_s; cpu_pct = $_.cpu_pct; cpu_cycle_s = $_.cpu_cycle_s; wakeups_per_s = $_.wakeups_per_s; box_other_cpu_pct = $_.box_other_cpu_pct } })
            $resizeKeys = @('resizes', 'cpu_pct', 'wakeups_per_s', 'gpu_engine_pct', 'gpu_engine_peak_pct')
            $rsum = Get-PerfRunSummary $resizeRuns $resizeKeys 'cpu_pct'
            $resizeRec = [ordered]@{
                method = "SetWindowPos to a new size every 50 ms for $ResizeSeconds s (2 panes open, one holding the busy output); app CPU and GPU Engine over the span. After each busy run (T3080): every scalar is the MEDIAN over the runs"
                repeats = $reps
            }
            foreach ($k in $resizeKeys) { $resizeRec[$k] = $rsum.Medians[$k] }
            $rmid = $resizeRuns[$rsum.MedianRun]
            if ($rmid.gpu_reason) { $resizeRec.gpu_reason = $rmid.gpu_reason }
            $resizeRec.spread = $rsum.Spread
            $result[$busyKey] = $busyRec
            $result[$resizeKey] = $resizeRec
            Write-Host ("  {0} median cpu_s {1} (runs {2}..{3}, spread {4}%) - a change smaller than the spread is noise" -f $busyKey, $busyRec.cpu_s, $sp.cpu_s_min, $sp.cpu_s_max, $sp.cpu_s_spread_pct)
        } catch { $failed = $true; $result[$busyKey] = [ordered]@{ error = "$_" } }
        finally { Stop-App }
    } }

    # ------------------------------------------------------------ cycle
    if ($want -contains 'cycle') {
        $shape = @(switch ($CycleShape) { 'tabs' { @(0) * 10 } 'splits' { @($CyclePanes - 1) } 'one' { @(1) } default { @(3, 2, 2) } })
        $paneTotal = $shape.Count + ($shape | Measure-Object -Sum).Sum
        Write-Host "[$Build] cycle: $paneTotal panes over $($shape.Count) tab(s) ($CycleShape), closed, twice"
        try {
            # quit-after-last-window-closed only acts at the very end: Windows
            # defaults it off, and the DebugAllocator reports at exit (T3005).
            $a = Start-App $false @('--quit-after-last-window-closed=true')
            Start-Sleep -Seconds 5
            $orig = @(Get-PaneLeaves)[0].id
            $start = Get-FullSample $a.Pid 'start' -Settle
            $census = @(Get-ObjectCensus $a.Pid)
            $regions = [ordered]@{ start = Get-RegionCensus $a.Pid }
            $allocs = @{ start = Get-AllocCensus $a.Pid }
            $cycles = @()
            # One open/close cycle; returns its open and closed samples.
            function Invoke-PaneCycle([int]$c) {
                $made = New-Object System.Collections.ArrayList
                # More tabs (ctrl+shift+t on the live pane), then splits; the
                # mixed shape's tabs hold 4 + 3 + 3 panes.
                $tabAnchors = @($orig)
                for ($t = 1; $t -lt $shape.Count; $t++) {
                    $ids = @(Get-PaneLeaves | ForEach-Object { $_.id })
                    $panes = @(Get-TestChildWindows -Window $a.Top -Class 'GhozttyTerminal' | Where-Object { $_.Visible -and $_.Width -gt 0 })
                    if ($panes.Count -lt 1) { throw 'no visible terminal pane to open a tab from' }
                    $hw = [IntPtr][int64]$panes[0].Hwnd
                    $f = Focus-TestWindow -Window $a.Top -Child $hw
                    $k = Send-TestKeys -Window $a.Top -Target $hw -Modifiers ctrl, shift -Key T
                    if (-not ($f -and $k)) { throw "ctrl+shift+t was not delivered (focus=$f keys=$k)" }
                    $new = $null
                    $deadline = (Get-Date).AddSeconds(20)
                    do { Start-Sleep -Milliseconds 300; $new = @(Get-PaneLeaves | Where-Object { $ids -notcontains $_.id }) | Select-Object -First 1 } while ($null -eq $new -and (Get-Date) -lt $deadline)
                    if ($null -eq $new) { throw 'ctrl+shift+t opened no listed pane' }
                    [void]$made.Add($new.id)
                    $tabAnchors += $new.id
                }
                $plan = $shape
                for ($ti = 0; $ti -lt $plan.Count; $ti++) {
                    $target = $tabAnchors[$ti]
                    for ($j = 0; $j -lt $plan[$ti]; $j++) {
                        $nm = "pb$c$ti$j"
                        $dir = if ($j % 2 -eq 0) { 'right' } else { 'down' }
                        $r = Invoke-Verb @('+split', "--target=$target", "--name=$nm", "--direction=$dir")
                        if ($r.Code -ne 0) { throw "+split $nm failed: $($r.Text)" }
                        [void]$made.Add($nm)
                        $target = $nm
                    }
                }
                if (-not (Wait-PaneCount $paneTotal 30)) { throw "expected $paneTotal panes, +list shows $(@(Get-PaneLeaves).Count)" }
                Start-Sleep -Seconds 4
                $open = Get-FullSample $a.Pid "open $c" -Settle
                if ($c -eq 1) { $allocs.open1 = Get-AllocCensus $a.Pid }
                for ($m = $made.Count - 1; $m -ge 0; $m--) {
                    $r = Invoke-Verb @('+close', "--target=$($made[$m])")
                    if ($r.Code -ne 0) { throw "+close $($made[$m]) failed: $($r.Text)" }
                }
                if (-not (Wait-PaneCount 1 30)) { throw "panes did not close back to 1 ($(@(Get-PaneLeaves).Count) left)" }
                Start-Sleep -Seconds 3
                $closed = Get-FullSample $a.Pid "closed $c" -Settle
                return [pscustomobject]@{ Open = $open; Closed = $closed }
            }
            foreach ($c in 1, 2) {
                $cy = Invoke-PaneCycle $c
                $census += Get-ObjectCensus $a.Pid
                if ($c -eq 1) { $regions.cycle1_closed = Get-RegionCensus $a.Pid; $allocs.cycle1_closed = Get-AllocCensus $a.Pid }
                $cycles +=[ordered]@{ open = (Format-Sample $cy.Open); closed = (Format-Sample $cy.Closed) }
            }

            # T3005: the two cycles above sit inside the GPU driver's
            # upload-pool fill (T2782), so their difference cannot tell fill
            # from leak. Warm up until two cycles in a row are quiet, then
            # take a slope over -SettledCycles more.
            $settle = $null
            if ($SettledCycles -gt 0) {
                $prev = $cy.Closed
                $quiet = 0; $warm = 0
                $gpuSum = { param($s) if ($null -eq $s.GpuDedMB) { 0.0 } else { $s.GpuDedMB + $s.GpuShMB } }
                $warmRows = @()
                while ($quiet -lt 2 -and $warm -lt $CycleMaxWarmup) {
                    $warm++
                    $cy = Invoke-PaneCycle (2 + $warm)
                    $dP = $cy.Closed.PrivMB - $prev.PrivMB
                    $dG = (& $gpuSum $cy.Closed) - (& $gpuSum $prev)
                    $warmRows += [ordered]@{ private_mb = [math]::Round($dP, 1); gpu_mb = [math]::Round($dG, 1) }
                    if ($dP -le $SettleBudgetMB -and $dG -le $SettleBudgetMB) { $quiet++ } else { $quiet = 0 }
                    $prev = $cy.Closed
                }
                $settledOk = $quiet -ge 2
                Write-Host "[$Build] cycle: $warm warm-up cycle(s) after the first two, $(if ($settledOk) { 'settled' } else { "NEVER settled (cap $CycleMaxWarmup) - measuring anyway" }); $SettledCycles measured"
                $series = @($prev)
                $regions.settle_start = Get-RegionCensus $a.Pid
                # T3120: an object census after the last warm-up and every
                # measured cycle, so the settled slope is split by kernel
                # handle type and non-window USER objects, not only totals.
                $settleCensus = @(Get-ObjectCensus $a.Pid)
                for ($m = 1; $m -le $SettledCycles; $m++) {
                    $cy = Invoke-PaneCycle (2 + $warm + $m)
                    $series += $cy.Closed
                    $settleCensus += Get-ObjectCensus $a.Pid
                }
                $slopeOf = { param($sel) Get-Slope ([double[]]@($series | ForEach-Object { [double](& $sel $_) })) }
                $settle = [ordered]@{
                    method = "after cycles 1-2, warm-up cycles until two in a row each grow private bytes and GPU dedicated+shared memory by <= $SettleBudgetMB MB (cap $CycleMaxWarmup), then $SettledCycles measured cycles; slope = least-squares growth per cycle of the settled closed samples (the last warm-up closed sample plus each measured one). ~0 after settling = bounded fill; a steady positive slope = a leak"
                    warmup_cycles = $warm
                    settled = $settledOk
                    measured_cycles = $SettledCycles
                    warmup_deltas = $warmRows
                    closed_private_mb = @($series | ForEach-Object { $_.PrivMB })
                    closed_gpu_shared_mb = @($series | ForEach-Object { $_.GpuShMB })
                    census_slopes = Get-CensusSlopes $settleCensus
                }
                $settleSlopes = [ordered]@{
                    settled_private_mb_per_cycle = & $slopeOf { param($s) $s.PrivMB }
                    settled_working_set_mb_per_cycle = & $slopeOf { param($s) $s.WsMB }
                    settled_handles_per_cycle = & $slopeOf { param($s) $s.Handles }
                    settled_gdi_per_cycle = & $slopeOf { param($s) $s.Gdi }
                    settled_user_per_cycle = & $slopeOf { param($s) $s.User }
                    settled_threads_per_cycle = & $slopeOf { param($s) $s.Threads }
                    settled_gpu_dedicated_mb_per_cycle = $(if ($null -ne $prev.GpuDedMB) { & $slopeOf { param($s) $s.GpuDedMB } } else { $null })
                    settled_gpu_shared_mb_per_cycle = $(if ($null -ne $prev.GpuShMB) { & $slopeOf { param($s) $s.GpuShMB } } else { $null })
                }
            }
            $regions.last_closed = Get-RegionCensus $a.Pid
            $lastClosed = $cy.Closed

            # Closed and idle: does anything the cycles left get trimmed back?
            $idleSample = $null
            if ($CycleIdleSeconds -gt 0) {
                Start-Sleep -Seconds $CycleIdleSeconds
                $idleSample = Get-FullSample $a.Pid 'closed idle' -Settle
                $regions.closed_idle = Get-RegionCensus $a.Pid
            }
            $first = Format-Sample $start
            $result.cycle = [ordered]@{
                method = 'one window, persistence off, cmd panes: settled sample (lib\ProcessMemory.ps1 Get-Sample + working set) at start, with 10 panes open over 3 tabs (ctrl+shift+t x2, then +split 3/2/2), and after +close of every added pane plus the 1 s undo window; cycles 1 and 2 as cycle1/cycle2, then the settle block (T3005) when -SettledCycles > 0. GPU memory is the GPU Process Memory counter set summed over adapters.'
                shape = $CycleShape
                panes = $paneTotal
                start = $first
                cycle1 = $cycles[0]
                cycle2 = $cycles[1]
                leak = [ordered]@{
                    first_cycle_private_mb = [math]::Round($cycles[0].closed.private_mb - $first.private_mb, 1)
                    second_cycle_private_mb = [math]::Round($cycles[1].closed.private_mb - $cycles[0].closed.private_mb, 1)
                    second_cycle_handles = $cycles[1].closed.handles - $cycles[0].closed.handles
                    second_cycle_gdi = $cycles[1].closed.gdi - $cycles[0].closed.gdi
                    second_cycle_user = $cycles[1].closed.user - $cycles[0].closed.user
                    second_cycle_threads = $cycles[1].closed.threads - $cycles[0].closed.threads
                    second_cycle_gpu_dedicated_mb = $(if ($null -ne $first.gpu_dedicated_mb) { [math]::Round($cycles[1].closed.gpu_dedicated_mb - $cycles[0].closed.gpu_dedicated_mb, 1) } else { $null })
                }
            }
            # T2989: what each cycle left, by kind - kernel handle type,
            # window class, thread group - and the USER objects that are not
            # windows at all.
            $result.cycle.residue = [ordered]@{
                method = 'object census (handle types: SystemExtendedHandleInformation + ObjectTypesInformation; windows: top-level, child and message-only windows of the pid on the test desktop, by class; threads: by start module and name) at start and after each cycle closed; user_non_window_delta = GetGuiResources(USER) delta minus window-count delta'
                first_cycle = Format-CensusDelta $census[0] $census[1]
                second_cycle = Format-CensusDelta $census[1] $census[2]
                at_start = Format-CensusTotals $census[0]
            }
            if ($settle) {
                foreach ($k in $settleSlopes.Keys) { $result.cycle.leak[$k] = $settleSlopes[$k] }
                $result.cycle.settle = $settle
            }
            $result.cycle.last_closed = Format-Sample $lastClosed
            if ($idleSample) {
                $result.cycle.closed_idle = Format-Sample $idleSample
                $result.cycle.closed_idle.after_seconds = $CycleIdleSeconds
            }
            # T3005: the committed-memory split by owner (heap vs the GPU
            # driver's write-combined pool vs everything else), so a residue
            # is attributed instead of guessed at.
            $regions.method = 'VirtualQueryEx walk of every committed region, classed: heap = MEM_PRIVATE in an allocation whose base carries the NT heap segment (0xffeeffee) or segment heap (0xddeeddee) signature at +0x10; writecombine = MEM_PRIVATE with PAGE_WRITECOMBINE (the GPU driver upload pool); uncached = PAGE_NOCACHE; stack = an allocation holding a PAGE_GUARD region; private_rw = every other MEM_PRIVATE region (Zig page allocator incl. the Debug DebugAllocator, driver arenas, heap large blocks); mapped = MEM_MAPPED; image = MEM_IMAGE. Taken at start, after cycle 1 closed, at the settle start, after the last cycle closed, and closed-and-idle'
            $regions.first_cycle = Get-RegionDelta $regions.start $regions.cycle1_closed
            if ($regions.Contains('settle_start')) { $regions.settled = Get-RegionDelta $regions.settle_start $regions.last_closed }
            if ($regions.Contains('closed_idle')) { $regions.idle = Get-RegionDelta $regions.last_closed $regions.closed_idle }
            # T3130: private_rw by allocation - what the first cycle grew, and what 10 open panes hold.
            if ($allocs.Contains('cycle1_closed')) {
                $regions.private_rw_allocs = [ordered]@{
                    method = 'T3130: VirtualQueryEx walk grouped by AllocationBase, private_rw allocations only; kind heap_large = first qword points into an NT heap (a HEAP_VIRTUAL_ALLOC block), exact = the whole reservation committed (Zig page_allocator shape), arena = part of the reservation only reserved (grow-in-place pools, e.g. GL driver arenas). first_cycle = start -> cycle 1 closed; open1 = start -> 10 panes open in cycle 1. New allocations count whole, grown ones by their growth'
                    first_cycle = Get-AllocDelta $allocs.start $allocs.cycle1_closed
                }
                if ($allocs.Contains('open1')) { $regions.private_rw_allocs.open1 = Get-AllocDelta $allocs.start $allocs.open1 }
            }
            $result.cycle.regions = $regions
            if ($null -eq $first.gpu_dedicated_mb) { $result.cycle.gpu_reason = 'GPU Process Memory counters unreadable on this box' }

            # T3005: a Debug build's DebugAllocator reports every allocation
            # still live at exit on stderr (global.zig GlobalState.deinit), so
            # quit the app the way a user does and read what it names.
            if (-not $isRelease) {
                $gpa = [ordered]@{ method = 'Debug build only: WM_SYSCOMMAND SC_CLOSE to the window after the last cycle (confirm-close off, persistence off, quit-after-last-window-closed on), wait up to 30 s for the process to exit, then count DebugAllocator leak lines ("leaked") on its stderr. Allocations live at exit, not per-cycle growth; read with the slope' }
                $errPath = $script:appErr
                [void](Send-TestSysCommand -Window $a.Top -Command close)
                $p = Get-Process -Id $a.Pid -ErrorAction SilentlyContinue
                $gpa.exited = if ($p) { $p.WaitForExit(30000) } else { $true }
                $lines = @()
                if ($errPath -and (Test-Path $errPath)) {
                    # Plain strings: Get-Content's carry PSProvider note
                    # properties, which ConvertTo-Json -Depth 12 walks until it
                    # runs out of memory.
                    $lines = @(Get-Content $errPath -ErrorAction SilentlyContinue | Where-Object { $_ -match 'leaked' } | ForEach-Object { [string]$_ })
                    # The work dir is removed at the end; keep the full report
                    # (stack traces included) beside the JSON.
                    $keep = [IO.Path]::ChangeExtension($Out, '.debug-stderr.txt')
                    Copy-Item $errPath $keep -Force
                    $gpa.stderr = $keep
                }
                else { $gpa.reason = 'no stderr capture for the app' }
                $gpa.leak_lines = $lines.Count
                $gpa.first_lines = @($lines | Select-Object -First 5)
                if (-not $gpa.exited) { $gpa.reason = 'the app did not exit within 30 s of SC_CLOSE, so the allocator never reported' }
                $result.cycle.gpa_leak_report = $gpa
            }
        } catch { $failed = $true; $result.cycle = [ordered]@{ error = "$_" } }
        finally { Stop-App }
    }

    # ------------------------------------------------------------ anim
    # T3123: what an animation keeps after it lands. T3001 found every pane
    # that ever glided, was dragged or showed in hero mode holding two
    # full-size pixel copies of itself for life, and its fix could only be
    # checked by a log line, because nothing here ever animated a pane.
    if ($want -contains 'anim') {
        $rounds = [math]::Max(1, $AnimRounds)
        Write-Host "[$Build] anim: 3 panes, 1 warm-up + $rounds round(s) of hero on/off, stack fold/unfold, grab-handle drag"
        try {
            $a = Start-App $false
            Start-Sleep -Seconds 4
            $orig = @(Get-PaneLeaves)[0].id
            # --pane, not --target: a --target pane name splits that window's
            # ACTIVE pane (docs/claude/cli.md), which built P over pa1 | pa2.
            foreach ($sp in @(@("--target=$orig", 'pa1'), @('--pane=pa1', 'pa2'))) {
                $r = Invoke-Verb @('+split', $sp[0], "--name=$($sp[1])", '--direction=right')
                if ($r.Code -ne 0) { throw "+split $($sp[1]) failed: $($r.Text)" }
                Start-Sleep -Milliseconds 800
            }
            if (-not (Wait-PaneCount 3 20)) { throw "expected 3 panes, +list shows $(@(Get-PaneLeaves).Count)" }
            $shownOf = { @(Get-TestChildWindows -Window $a.Top -Class 'GhozttyTerminal' | Where-Object { $_.Visible -and $_.Width -gt 0 } | Sort-Object Left) }
            $waitShown = {
                param([int]$n, [int]$sec)
                $deadline = (Get-Date).AddSeconds($sec)
                do { $v = @(& $shownOf); if ($v.Count -eq $n) { return $v }; Start-Sleep -Milliseconds 200 } while ((Get-Date) -lt $deadline)
                return @(& $shownOf)
            }
            # 3 on show AND the same rects on two reads 300 ms apart: hero mode
            # ending and an unfold both glide the panes back, and a divider
            # read mid-glide is somewhere else by the time it is pressed.
            $waitSettled3 = {
                $deadline = (Get-Date).AddSeconds(8)
                $prev = ''
                do {
                    $v = @(& $shownOf)
                    $key = ($v | ForEach-Object { "$($_.Left),$($_.Right)" }) -join ';'
                    if ($v.Count -eq 3 -and $key -eq $prev) { return $v }
                    $prev = $key
                    Start-Sleep -Milliseconds 300
                } while ((Get-Date) -lt $deadline)
                return @(& $shownOf)
            }
            $cols = @(& $waitShown 3 20)
            if ($cols.Count -ne 3) { throw "3 panes never came up side by side ($($cols.Count) on show)" }
            Start-Sleep -Seconds 2
            $dpi = [int](Get-TestWindowDpi -Window $a.Top); if ($dpi -le 0) { $dpi = 96 }
            $scale = $dpi / 96.0
            $logPath = Get-AppLogPath
            $logFrom = Get-FileLength $logPath
            $base = Get-FullSample $a.Pid 'anim base' -Settle
            $regionsBase = Get-RegionCensus $a.Pid

            # One round: each animation once, with its own evidence that it ran.
            function Invoke-AnimRound([int]$n) {
                $ev = [ordered]@{ round = $n }
                $c = @(& $waitSettled3)
                if ($c.Count -ne 3) { throw "round ${n}: $($c.Count) panes on show at the start, not 3" }
                $y = [int](($c[0].Top + $c[0].Bottom) / 2)

                # Hero mode: ctrl+shift+space on the first pane shows it alone
                # (the carousel thumbnails are the hero captures); again ends it.
                $hw = [IntPtr][int64]$c[0].Hwnd
                [void](Focus-TestWindow -Window $a.Top -Child $hw)
                $k1 = Send-TestKeys -Window $a.Top -Target $hw -Modifiers ctrl, shift -Key Space
                $ev.hero_on = (@(& $waitShown 1 5).Count -eq 1) -and $k1
                Start-Sleep -Milliseconds 800
                $heroHw = @(& $shownOf | Select-Object -First 1)
                $tgt = if ($heroHw.Count) { [IntPtr][int64]$heroHw[0].Hwnd } else { $hw }
                $k2 = Send-TestKeys -Window $a.Top -Target $tgt -Modifiers ctrl, shift -Key Space
                $c = @(& $waitShown 3 5)
                $ev.hero_off = ($c.Count -eq 3) -and $k2
                if ($c.Count -ne 3) { throw "round ${n}: hero mode did not end ($($c.Count) panes on show)" }
                $c = @(& $waitSettled3)
                if ($c.Count -ne 3) { throw "round ${n}: the panes never settled after hero mode ($($c.Count) on show)" }

                # Stack fold and unfold: the root divider (P | pa1) dragged past
                # the point where pa1 and pa2 stop fitting at their minimum
                # (225 DIP, as stack-fold-slide.ps1 derives it) folds one into
                # a strip; dragged back in the same press, it unfolds.
                $gutter = $c[1].Left - $c[0].Right
                $foldAt = $c[2].Right - 2 * (Get-TestChromeDip -Dip 225 -Scale $scale) - $gutter
                $xFold = [int]($foldAt + (Get-TestChromeDip -Dip 100 -Scale $scale))
                $x0 = [int](($c[0].Right + $c[1].Left) / 2)
                [void](Send-TestMouse -Window $a.Top -Target $a.Top -X $x0 -Y $y -Action down -HoldMs 0)
                Start-Sleep -Milliseconds 150
                foreach ($i in 1..6) { [void](Send-TestMouse -Window $a.Top -Target $a.Top -X ([int]($x0 + ($xFold - $x0) * $i / 6)) -Y $y -Action move -HoldMs 0); Start-Sleep -Milliseconds 30 }
                $minShown = 3
                $deadline = (Get-Date).AddSeconds(3)
                do { $minShown = [math]::Min($minShown, @(& $shownOf).Count); Start-Sleep -Milliseconds 100 } while ((Get-Date) -lt $deadline)
                $ev.folded = ($minShown -le 2)
                $ev.fold_min_shown = $minShown
                $ev.fold_x = @($x0, $xFold, [int]$c[2].Right)
                $ev.cols = ($c | ForEach-Object { "$($_.Left)-$($_.Right)x$($_.Top)-$($_.Bottom)" }) -join ' '
                foreach ($i in 1..6) { [void](Send-TestMouse -Window $a.Top -Target $a.Top -X ([int]($xFold + ($x0 - $xFold) * $i / 6)) -Y $y -Action move -HoldMs 0); Start-Sleep -Milliseconds 30 }
                $c = @(& $waitShown 3 4)
                [void](Send-TestMouse -Window $a.Top -Target $a.Top -X $x0 -Y $y -Action up -HoldMs 0)
                $ev.unfolded = ($c.Count -eq 3)
                $c = @(& $waitSettled3)
                if ($c.Count -ne 3) { throw "round ${n}: the unfold did not bring 3 panes back ($($c.Count) on show)" }

                # Drag ghost: hover the last pane's top edge so its grab handle
                # comes up, press it, travel, come back and drop it where it
                # was (pane-drag-ghost.ps1 Start-HandleDrag).
                $p = $c[2]
                $hx0 = $p.Left + 100; $hy0 = $p.Top + (Get-TestChromeDip -Dip 10 -Scale $scale)
                [void](Send-TestMouse -Window $a.Top -Target ([IntPtr][int64]$p.Hwnd) -X $hx0 -Y $hy0 -Action move)
                Start-Sleep -Milliseconds 400
                $h = @(Get-TestWindows -ProcessId $a.Pid -Class 'GhozttyPaneGrabHandle' | Where-Object Visible) | Select-Object -First 1
                $ev.ghost = $false
                if ($h) {
                    $hx = $h.Left + [int]($h.Width / 2); $hy = $h.Top + [int]($h.Height / 2)
                    [void](Send-TestMouse -Window $a.Top -Target ([IntPtr][int64]$h.Hwnd) -X $hx -Y $hy -Action down)
                    [void](Send-TestMouse -Window $a.Top -Target $a.Top -X ($hx - 300) -Y ($hy + 200) -Action move)
                    Start-Sleep -Milliseconds 300
                    $ev.ghost = [bool](@(Get-TestWindows -ProcessId $a.Pid -Class 'GhozttyPaneDragGhost' | Where-Object Visible).Count)
                    [void](Send-TestMouse -Window $a.Top -Target $a.Top -X ($hx - 150) -Y ($hy + 100) -Action move)
                    Start-Sleep -Milliseconds 200
                    # Escape cancels the drag (T1844, App.zig): any drop, even
                    # back where it started, can re-arrange the panes, and the
                    # next round's fold needs P | pa1 | pa2.
                    [void](Send-TestKeys -Window $a.Top -Target ([IntPtr][int64]$p.Hwnd) -Key Escape)
                    Start-Sleep -Milliseconds 200
                    [void](Send-TestMouse -Window $a.Top -Target $a.Top -X $hx -Y $hy -Action up)
                }
                Start-Sleep -Milliseconds 800
                if (@(Get-PaneLeaves).Count -ne 3) { throw "round ${n}: the grab-handle drag changed the pane count to $(@(Get-PaneLeaves).Count)" }
                $c = @(& $waitSettled3)
                if ($c.Count -ne 3) { throw "round ${n}: $($c.Count) panes on show after the drag, not 3" }
                # Still one row: the cancelled drag left the layout alone.
                $ev.layout_kept = (@($c | Select-Object -ExpandProperty Top -Unique).Count -eq 1)
                Start-Sleep -Seconds 2
                $ev.sample = Get-FullSample $a.Pid "anim round $n" -Settle
                return $ev
            }

            $warmRound = Invoke-AnimRound 0
            $regionsWarm = Get-RegionCensus $a.Pid
            $series = @($warmRound.sample)
            $roundRows = @()
            foreach ($n in 0..$rounds) {
                $ev = if ($n -eq 0) { $warmRound } else { Invoke-AnimRound $n }
                if ($n -gt 0) { $series += $ev.sample }
                $row = [ordered]@{}
                foreach ($k in @('round', 'hero_on', 'hero_off', 'folded', 'fold_min_shown', 'fold_x', 'cols', 'unfolded', 'ghost', 'layout_kept')) { $row[$k] = $ev[$k] }
                $row.private_mb = $ev.sample.PrivMB
                $roundRows += $row
            }
            $regionsLast = Get-RegionCensus $a.Pid
            $last = $series[-1]
            $slopeOf = { param($sel) Get-Slope ([double[]]@($series | ForEach-Object { [double](& $sel $_) })) }
            # Every animation must have run in every measured round, or the
            # growth below measures less than it says.
            $missed = @()
            foreach ($row in $roundRows) {
                foreach ($k in @('hero_on', 'hero_off', 'folded', 'unfolded', 'ghost', 'layout_kept')) { if (-not $row[$k]) { $missed += "round $($row.round) $k" } }
            }
            # The Debug build logs each pane's snapshot pixels as it gives them
            # back (T3001's oracle): count them, and the bytes, over the phase.
            $released = $null
            $text = if ($isRelease) { '' } else { Read-FileFrom $logPath $logFrom }
            if ($text -and $Out) { [IO.File]::WriteAllText([IO.Path]::ChangeExtension($Out, '.anim-stderr.txt'), $text) }
            if ($text) {
                $rel = @([regex]::Matches($text, 'pane snapshot released hwnd=\S+ buffer=(\d+) dib=(\d+)'))
                $released = [ordered]@{ lines = $rel.Count; kb = [math]::Round((($rel | ForEach-Object { [double]$_.Groups[1].Value + [double]$_.Groups[2].Value }) | Measure-Object -Sum).Sum / 1KB, 0) }
            }
            $baseF = Format-Sample $base
            $result.anim = [ordered]@{
                method = "one window 1400x900, persistence off, 3 cmd panes side by side (P | pa1 | pa2). One warm-up round, then $rounds measured rounds; a round is hero mode on and off (ctrl+shift+space via Send-TestKeys), the root divider pressed and dragged 100 DIP past the fold point (pa1 + pa2 at their 225 DIP minimum) and back in one press (the stack fold and unfold glides), and pa2 dragged by its grab handle 300 px away and dropped back where it started (the drag ghost). A settled sample (lib\ProcessMemory.ps1 Get-Sample + working set) at base and after each round. leak.warm_round = base -> warm-up round; leak.measured = warm-up -> last round; leak.*_per_round = least-squares slope over the warm-up and measured samples. ~0 per round = what the animations allocate is given back when they land; a steady climb = something an animation keeps"
                rounds = $rounds
                dpi = $dpi
                base = $baseF
                after_warmup = Format-Sample $warmRound.sample
                last = Format-Sample $last
                round_rows = $roundRows
                leak = [ordered]@{
                    warm_round_private_mb = [math]::Round($warmRound.sample.PrivMB - $base.PrivMB, 1)
                    measured_private_mb = [math]::Round($last.PrivMB - $warmRound.sample.PrivMB, 1)
                    # T3123: the GDI objects the animations leave behind, as
                    # exact counts. Each pane's snapshot is a DIB section, so a
                    # pane that keeps its picture after landing (T3001's
                    # shape) is +1 here per pane, while its pixels (~1-3 MB at
                    # this geometry) drown in the private_mb noise: a
                    # releaseSnapshot-stubbed build read +12 vs HEAD's +9 on
                    # 2026-12-09, at +56.6 vs +56.9 MB.
                    warm_round_gdi = $warmRound.sample.Gdi - $base.Gdi
                    measured_gdi = $last.Gdi - $warmRound.sample.Gdi
                    private_mb_per_round = & $slopeOf { param($s) $s.PrivMB }
                    working_set_mb_per_round = & $slopeOf { param($s) $s.WsMB }
                    handles_per_round = & $slopeOf { param($s) $s.Handles }
                    gdi_per_round = & $slopeOf { param($s) $s.Gdi }
                    user_per_round = & $slopeOf { param($s) $s.User }
                    threads_per_round = & $slopeOf { param($s) $s.Threads }
                    gpu_dedicated_mb_per_round = $(if ($null -ne $last.GpuDedMB) { & $slopeOf { param($s) $s.GpuDedMB } } else { $null })
                    gpu_shared_mb_per_round = $(if ($null -ne $last.GpuShMB) { & $slopeOf { param($s) $s.GpuShMB } } else { $null })
                }
                regions = [ordered]@{
                    method = 'VirtualQueryEx committed bytes by class (see the cycle phase): warm_round = base -> after the warm-up round; measured = after the warm-up round -> after the last round'
                    warm_round = Get-RegionDelta $regionsBase $regionsWarm
                    measured = Get-RegionDelta $regionsWarm $regionsLast
                }
            }
            if ($null -ne $released) { $result.anim.snapshots_released = $released }
            else { $result.anim.snapshots_released_reason = 'the app log carries no snapshot-release lines (a release build logs at info, and the line is debug)' }
            # Hero mode captures its thumbnails only while the window is NOT
            # occluded (Window.heroSnapTick), and with the monitor asleep every
            # window is (T4240) - then hero mode animates and captures nothing,
            # and this phase measures the fold and the drag ghost alone.
            if ($text) {
                $result.anim.hero_snaps_committed = ([regex]::Matches($text, 'hero snap committed')).Count
                if ($result.anim.hero_snaps_committed -eq 0 -and $text -match 'hero snap held \(window hidden\)') {
                    $result.anim.hero_snaps_reason = 'hero mode took no thumbnail: the window read occluded the whole time (display asleep, T4240), so the hero capture cost is NOT in these numbers'
                    Write-Host '  anim: hero mode captured no thumbnails (window occluded - display asleep?); its cost is not measured'
                }
            }
            if ($missed.Count) {
                $result.anim.not_run = $missed
                Write-Host "  anim: NOT every animation ran: $($missed -join '; ')"
            }
            Write-Host ("  anim: private {0} MB base, +{1} warm-up, {2} MB/round over {3} round(s); GDI +{4} warm-up, +{5} after" -f $baseF.private_mb, $result.anim.leak.warm_round_private_mb, $result.anim.leak.private_mb_per_round, $rounds, $result.anim.leak.warm_round_gdi, $result.anim.leak.measured_gdi)
        } catch { $failed = $true; $result.anim = [ordered]@{ error = "$_" } }
        finally { Stop-App }
    }

    # ------------------------------------------------------------ viewer
    # T3033 (PA-V01): until this phase nothing in the baseline opened a viewer,
    # so every viewer cost in audit-1 (V-findings.md) was an estimate.
    if ($want -contains 'viewer') {
        Write-Host "[$Build] viewer: markdown + git-status: + website; ${ViewerVisibleSeconds} s shown, ${ViewerHiddenSeconds} s in a background tab, ${ViewerCloseSeconds} s after closing"
        $srvJob = $null
        $srvPidFile = Join-Path $work 'viewer-server.pid'
        try {
            $vdir = Join-Path $work 'viewer'
            $vrepo = Join-Path $vdir 'repo'
            New-Item -ItemType Directory -Force $vrepo | Out-Null
            # The markdown: 60 sections with headings, emphasis, code, links
            # and lists - a contents card's worth, about 12 KB.
            $doc = Join-Path $vdir 'doc.md'
            $sections = 1..60 | ForEach-Object { "## Section $_`n`nParagraph $_ with **bold**, ``code`` and a [link](https://example.invalid/$_).`n`n- item a`n- item b`n" }
            [IO.File]::WriteAllText($doc, "# Perf viewer`n`n$($sections -join "`n")")
            # The git-status: repository: two committed files, one modified,
            # one untracked - a staged-free working tree with both kinds.
            [IO.File]::WriteAllText((Join-Path $vrepo 'a.txt'), (1..200 | ForEach-Object { "line $_" }) -join "`n")
            [IO.File]::WriteAllText((Join-Path $vrepo 'b.txt'), "b`n")
            # git's stderr (a CRLF warning) is a terminating NativeCommandError
            # under this script's Stop preference in PS 5.1, so Continue here.
            $eap = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
            try {
                foreach ($g in @(@('init', '-q'), @('config', 'core.autocrlf', 'false'), @('config', 'user.email', 'perf@example.invalid'), @('config', 'user.name', 'perf'), @('add', '-A'), @('commit', '-q', '-m', 'base'))) {
                    & git.exe -C $vrepo @g 2>&1 | Out-Null
                }
            } finally { $ErrorActionPreference = $eap }
            if (-not (& git.exe -C $vrepo rev-parse --short HEAD 2>$null)) { throw "the git-status: scratch repository could not be created in $vrepo" }
            [IO.File]::WriteAllText((Join-Path $vrepo 'a.txt'), (1..200 | ForEach-Object { if ($_ % 20 -eq 0) { "changed $_" } else { "line $_" } }) -join "`n")
            [IO.File]::WriteAllText((Join-Path $vrepo 'c.txt'), "untracked`n")

            # The website: a static page from a loopback listener in a
            # background job (not a descendant of the app, so it is never in
            # the measured tree). Pending() polling, not a blocking Accept, and
            # its pid on disk, so teardown is bounded (lib\JobTeardown.ps1).
            $portFile = Join-Path $vdir 'port.txt'
            # T3174: /heavy is a live page - a large DOM (3000 rows), 48
            # canvas-drawn images, a ~25 MB script heap, a 50 ms timer
            # rewriting 200 cells and a requestAnimationFrame canvas - so a
            # hidden viewer has caches to trim and timers to freeze, as the
            # audit's 50-150 MB per hidden website assumed. Every other path
            # is the static page.
            $srvJob = Start-Job -ArgumentList $srvPidFile, $portFile -ScriptBlock {
                param($pidFile, $portFile)
                [IO.File]::WriteAllText($pidFile, "$PID")
                $paras = (1..120 | ForEach-Object { "<p>Paragraph $_ of a static page served for the perf baseline viewer phase.</p>" }) -join ''
                $html = '<!doctype html><html><head><meta charset="utf-8"><title>perf viewer site</title></head><body style="font-family:sans-serif"><h1>Perf viewer site</h1>' + $paras + '</body></html>'
                $body = [Text.Encoding]::UTF8.GetBytes($html)
                $heavyJs = @'
var keep = [];
for (var i = 0; i < 250; i++) { var a = new Array(25000); for (var j = 0; j < a.length; j++) a[j] = { i: i, j: j }; keep.push(a); }
var t = document.getElementById('t'), rows = [];
for (var r = 0; r < 3000; r++) { var tr = document.createElement('tr'); for (var c = 0; c < 6; c++) { var td = document.createElement('td'); td.textContent = 'r' + r + 'c' + c; tr.appendChild(td); } t.appendChild(tr); rows.push(tr); }
var imgs = document.getElementById('imgs');
for (var k = 0; k < 48; k++) { var cv = document.createElement('canvas'); cv.width = 512; cv.height = 512; var g = cv.getContext('2d');
  for (var s = 0; s < 64; s++) { g.fillStyle = 'hsl(' + ((k * 37 + s * 11) % 360) + ',70%,50%)'; g.fillRect((s % 8) * 64, Math.floor(s / 8) * 64, 64, 64); }
  var im = new Image(); im.width = 128; im.height = 128; im.src = cv.toDataURL('image/png'); imgs.appendChild(im); }
var n = 0;
setInterval(function () { n++; for (var q = 0; q < 200; q++) { rows[(n * 200 + q) % rows.length].firstChild.textContent = 'tick ' + n; } }, 50);
var an = document.getElementById('an'), ag = an.getContext('2d'), f = 0;
(function frame() { f++; ag.fillStyle = 'hsl(' + (f % 360) + ',60%,50%)'; ag.fillRect(0, 0, 400, 200); ag.fillStyle = '#fff'; ag.fillText('frame ' + f, 10, 20); requestAnimationFrame(frame); })();
'@
                $heavy = '<!doctype html><html><head><meta charset="utf-8"><title>perf heavy live page</title></head><body style="font-family:sans-serif"><h1>Perf heavy live page</h1><canvas id="an" width="400" height="200"></canvas><div id="imgs"></div><table id="t"></table><script>' + $heavyJs + '</script></body></html>'
                $heavyBody = [Text.Encoding]::UTF8.GetBytes($heavy)
                $l = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback, 0)
                $l.Start()
                [IO.File]::WriteAllText($portFile, "$($l.LocalEndpoint.Port)")
                while ($true) {
                    if (-not $l.Pending()) { Start-Sleep -Milliseconds 50; continue }
                    $c = $l.AcceptTcpClient()
                    try {
                        $s = $c.GetStream()
                        $s.ReadTimeout = 2000
                        $buf = New-Object byte[] 8192
                        $nr = $s.Read($buf, 0, $buf.Length)
                        $req = [Text.Encoding]::ASCII.GetString($buf, 0, [math]::Max(0, $nr))
                        $out = if ($req -match '^GET /heavy[ ?]') { $heavyBody } else { $body }
                        $hdr = [Text.Encoding]::ASCII.GetBytes("HTTP/1.1 200 OK`r`nContent-Type: text/html; charset=utf-8`r`nContent-Length: $($out.Length)`r`nCache-Control: no-store`r`nConnection: close`r`n`r`n")
                        $s.Write($hdr, 0, $hdr.Length)
                        $s.Write($out, 0, $out.Length)
                        $s.Flush()
                    } catch { } finally { $c.Close() }
                }
            }
            $deadline = (Get-Date).AddSeconds(30)
            while (-not (Test-Path $portFile) -and (Get-Date) -lt $deadline) { Start-Sleep -Milliseconds 200 }
            $port = "$(Get-Content $portFile -Raw -ErrorAction SilentlyContinue)".Trim()
            if ($port -notmatch '^\d+$') { throw 'the loopback site never reported a port' }

            $a = Start-App $false
            Start-Sleep -Seconds 5
            $orig = @(Get-PaneLeaves)[0].id
            $baseApp = Get-FullSample $a.Pid 'viewer base' -Settle
            $baseTree = Get-WebViewTree $a.Pid
            $vRegions = [ordered]@{ base = Get-RegionCensus $a.Pid }

            # --- control (T3169): the same terminal tab the hidden span opens,
            # opened and closed BEFORE any viewer. A first terminal tab grows
            # the GL driver's arena (T3130) and that memory is kept, so without
            # this the viewers' leak carried the covering tab's residue. The
            # viewer figures below are then also taken against warm_base.
            $ctlPane = Open-TerminalTab $a @(Get-PaneLeaves | ForEach-Object { $_.id })
            Start-Sleep -Seconds 5
            $ctlOpenApp = Get-FullSample $a.Pid 'viewer control open' -Settle
            $r = Invoke-Verb @('+close', "--target=$($ctlPane.id)")
            if ($r.Code -ne 0) { throw "+close of the control tab failed: $($r.Text)" }
            if (-not (Wait-PaneCount 1 30)) { throw "the control tab did not close back to 1 pane ($(@(Get-PaneLeaves).Count) left)" }
            Start-Sleep -Seconds 3
            $warmApp = Get-FullSample $a.Pid 'viewer warm base' -Settle
            $vRegions.warm_base = Get-RegionCensus $a.Pid
            $vAllocs = [ordered]@{ warm_base = Get-AllocCensus $a.Pid }
            $vObjWarm = Get-ObjectCensus $a.Pid

            # --- open: four viewers beside the one terminal, all in tab 1
            # (T3174 added pvheavy, the live page; three before it)
            $splits = @(
                @('+split', "--target=$orig", '--name=pvmd', '--direction=right', "--view=$doc"),
                @('+split', '--target=pvmd', '--name=pvgs', '--direction=down', "--working-directory=$vrepo", '--view=git-status:'),
                @('+split', "--target=$orig", '--name=pvweb', '--direction=down', "--view=http://127.0.0.1:$port/"),
                @('+split', '--target=pvweb', '--name=pvheavy', '--direction=right', "--view=http://127.0.0.1:$port/heavy")
            )
            $vNames = @($splits | ForEach-Object { $_[2] -replace '^--name=', '' })
            $nV = $vNames.Count
            $sw = [Diagnostics.Stopwatch]::StartNew()
            foreach ($sa in $splits) {
                $r = Invoke-Verb $sa
                if ($r.Code -ne 0) { throw "$($sa[2]): +split --view failed: $($r.Text)" }
            }
            if (-not (Wait-PaneCount ($nV + 1) 30)) { throw "expected $($nV + 1) panes (1 terminal + $nV viewers), +list shows $(@(Get-PaneLeaves).Count)" }
            $deadline = (Get-Date).AddSeconds(30)
            do { $vc = Get-ViewerWindowCount $a.Top; if ($vc[1] -ge $nV) { break }; Start-Sleep -Milliseconds 250 } while ((Get-Date) -lt $deadline)
            if ($vc[1] -lt $nV) { throw "only $($vc[1]) of $nV viewer windows became visible ($($vc[0]) exist)" }
            # Pane id per viewer name: the suspend log names the pane by id.
            $vIds = @{}
            foreach ($lf in @(Get-PaneLeaves)) {
                foreach ($pn in @('name', 'ipc_name')) {
                    $pv = $lf.PSObject.Properties[$pn]
                    if ($null -ne $pv -and $vNames -contains "$($pv.Value)") { $vIds["$($pv.Value)"] = "$($lf.id)" }
                }
            }
            foreach ($n in $vNames) { if (-not $vIds.ContainsKey($n)) { $vIds[$n] = $null } }
            # The tree is up when its process count holds for 3 s running
            # (renderers start after the controllers, the site one after its
            # navigation), capped at 45 s.
            $stable = 0; $prevN = -1; $deadline = (Get-Date).AddSeconds(45)
            do {
                Start-Sleep -Seconds 1
                $n = @(Get-WebViewTree $a.Pid).Count
                if ($n -gt 0 -and $n -eq $prevN) { $stable++ } else { $stable = 0 }
                $prevN = $n
            } while ($stable -lt 3 -and (Get-Date) -lt $deadline)
            $treeUpS = [math]::Round($sw.Elapsed.TotalSeconds, 1)
            Start-Sleep -Seconds 5
            $openApp = Get-FullSample $a.Pid 'viewer open' -Settle
            $openTree = Add-WebViewWorkingSet (Get-WebViewTree $a.Pid)
            $vRegions.open = Get-RegionCensus $a.Pid
            $vAllocs.open = Get-AllocCensus $a.Pid
            $vObjOpen = Get-ObjectCensus $a.Pid
            $wvReason = $null
            if (@($openTree | Where-Object { $null -ne $_ }).Count -eq 0) {
                $wvReason = "no msedgewebview2.exe process descends from the app with $nV viewers shown - "
                $wvReason += 'WebView2 discovery failed on this desktop, so every webview figure in this phase is empty, not zero'
            }
            # CPU while shown and idle - after 15 s more, so the span does not
            # catch the pages' first layout and the first git-status: listing
            # (the first two Debug runs read 1.87 and 3.49% app CPU without it).
            Start-Sleep -Seconds 15
            $c0 = Get-PidCpu @($openTree | ForEach-Object { $_.Pid })
            $s0 = Get-Snap $a.Pid
            Start-Sleep -Seconds $ViewerVisibleSeconds
            $s1 = Get-Snap $a.Pid
            $c1 = Get-PidCpu @(Get-WebViewTree $a.Pid | ForEach-Object { $_.Pid })
            $openRate = Get-Rate $s0 $s1
            $openWv = Get-TreeCpuPct $c0 $c1 $openRate.wall_s
            $openWvBlock = Format-WebViewTree $openTree
            $openWvBlock.cpu_pct = $openWv.cpu_pct
            $openWvBlock.exited_in_span = $openWv.exited_in_span
            $result.viewer = [ordered]@{
                method = "one app (persistence off, 1 cmd pane); $nV viewers +split beside it in tab 1: a 60-section markdown file, git-status: on a scratch repo (1 modified, 1 untracked), a static 120-paragraph page, and (T3174) a heavy live page (3000-row table, 48 canvas images, ~25 MB script heap, a 50 ms DOM timer and a requestAnimationFrame canvas), both from a loopback listener. The WebView2 tree is every msedgewebview2.exe descending from the app, role from --type=; app figures are the app process alone. Tree memory at open/hidden/after_close: private bytes, working set and private working set (T3174), whole tree and renderers alone"
                base = [ordered]@{
                    method = 'before any viewer: app settled, WebView2 tree (expected empty: the environment is created on the first viewer)'
                    app = Format-AppSample $baseApp
                    webview = Format-WebViewTree $baseTree
                }
                control = [ordered]@{
                    method = 'T3169: a terminal tab (ctrl+shift+t, the hidden span''s covering tab) opened, 5 s, settled; closed, 3 s, settled = warm_base. growth = open minus base; leak = warm_base minus base: what one terminal tab open/close leaves (the GL driver arena, T3130). The viewer figures are also given against warm_base'
                    open = Format-AppSample $ctlOpenApp
                    growth = [ordered]@{ private_mb = [math]::Round($ctlOpenApp.PrivMB - $baseApp.PrivMB, 1); gdi = $ctlOpenApp.Gdi - $baseApp.Gdi; user = $ctlOpenApp.User - $baseApp.User; threads = $ctlOpenApp.Threads - $baseApp.Threads }
                    warm_base = Format-AppSample $warmApp
                    leak = [ordered]@{ private_mb = [math]::Round($warmApp.PrivMB - $baseApp.PrivMB, 1); gdi = $warmApp.Gdi - $baseApp.Gdi; user = $warmApp.User - $baseApp.User; handles = $warmApp.Handles - $baseApp.Handles; threads = $warmApp.Threads - $baseApp.Threads }
                }
                open = [ordered]@{
                    method = "$nV viewers shown: the tree counted once its process count held for 3 s (cap 45 s) plus 5 s, app settled; then 15 s more and CPU over $ViewerVisibleSeconds s shown and idle (app: user+kernel; webview: per-process user+kernel, a process born in the span counted whole). growth = app minus base"
                    viewers = $nV
                    tree_up_s = $treeUpS
                    app = Format-AppSample $openApp
                    growth = [ordered]@{ private_mb = [math]::Round($openApp.PrivMB - $baseApp.PrivMB, 1); gdi = $openApp.Gdi - $baseApp.Gdi; user = $openApp.User - $baseApp.User; handles = $openApp.Handles - $baseApp.Handles; threads = $openApp.Threads - $baseApp.Threads }
                    growth_vs_warm = [ordered]@{ private_mb = [math]::Round($openApp.PrivMB - $warmApp.PrivMB, 1); gdi = $openApp.Gdi - $warmApp.Gdi; user = $openApp.User - $warmApp.User; handles = $openApp.Handles - $warmApp.Handles; threads = $openApp.Threads - $warmApp.Threads }
                    webview = $openWvBlock
                }
            }
            $result.viewer.open.app.cpu_pct = $openRate.cpu_pct
            $result.viewer.open.app.wakeups_per_s = $openRate.wakeups_per_s
            if ($wvReason) { $result.viewer.webview_reason = $wvReason }

            # --- card_slide (T3219): the compact markdown viewer's contents
            # card slid in and out. T3040 puts the slide on the shared D3D11
            # device and releases its DirectComposition host when the slide
            # ends; audit-1's PA-V08 estimated ~50 driver threads and ~12 MB
            # GPU kept per viewer that slid before that. Clicks are posted to
            # the nav bar (no real input), at the contents tool's centre as the
            # app's own Debug 'viewer nav tips' line places it.
            if ($ViewerSlideRounds -gt 0) {
                $slide = [ordered]@{
                    method = "T3219: right after open, the markdown viewer (pvmd, the only viewer in the top row; compact below 720 DIP, so its card is an overlay) has its contents card slid in and back out $ViewerSlideRounds time(s) by a WM_LBUTTONDOWN/UP posted at the centre of its nav bar's contents tool, each slide awaited by the app's 'viewer toc slide done' line. App settled before the first slide (before) and 5 s after the last (after); delta = after minus before. T3040: the slide's compositor host is released when each slide ends, so threads and GPU memory return to before (a few threads, < 1 MB). -AppEnv GHOZTTY_COMP_SHARED_DEVICE=0 is the negative control. Debug builds only (the click target and the slide's end are read from debug log lines)"
                    rounds = $ViewerSlideRounds
                }
                $mdId = $vIds['pvmd']
                $why = $null
                if ($isRelease) { $why = 'a release exe logs no nav tips or slide lines, so the contents button cannot be found and the slides cannot be awaited' }
                elseif (-not $mdId) { $why = 'the markdown viewer''s pane id was never read from +list' }
                $navHw = [IntPtr]::Zero; $tool = $null
                $sLogPath = Get-AppLogPath
                $mdEsc = if ($mdId) { [regex]::Escape("$mdId") } else { '' }
                if (-not $why) {
                    # pvmd is the viewer host nearest the top (pvgs sits under
                    # it, pvweb/pvheavy under the terminal).
                    $hosts = @(Get-TestChildWindows -Window $a.Top -Class 'GhozttyViewer' | Where-Object { $_.Visible -and $_.Width -gt 0 } | Sort-Object Top, @{ Expression = 'Left'; Descending = $true })
                    if ($hosts.Count -lt 1) { $why = 'no visible viewer host under the window' }
                    else {
                        # Not $nv: PowerShell names ignore case, so that is
                        # $nV (the viewer count) and the repeat rounds below
                        # then waited for <hwnd>+1 panes (T3217).
                        $navFound = Get-TestChildWindow -Window ([IntPtr][int64]$hosts[0].Hwnd) -Class 'GhozttyViewerNav' -AllowHidden
                        if ($navFound -and $navFound -ne [IntPtr]::Zero) { $navHw = [IntPtr]$navFound } else { $why = 'the markdown viewer host has no nav bar window' }
                        $slide.pane_width_px = $hosts[0].Width
                    }
                }
                if (-not $why) {
                    $tipRx = "viewer nav tips pane=${mdEsc}(.*)"
                    $deadline = (Get-Date).AddSeconds(15)
                    do {
                        $tail = $null
                        foreach ($m in [regex]::Matches((Read-FileFrom $sLogPath 0), $tipRx)) { $tail = $m.Groups[1].Value }
                        if ($tail -and $tail -match 'contents:paint=-?\d+,-?\d+,-?\d+,-?\d+:tool=(-?\d+),(-?\d+),(-?\d+),(-?\d+)') {
                            $tool = @([int]$Matches[1], [int]$Matches[2], [int]$Matches[3], [int]$Matches[4])
                        }
                        if ($tool) { break }
                        Start-Sleep -Milliseconds 250
                    } while ((Get-Date) -lt $deadline)
                    if (-not $tool) {
                        # With the display dark every viewer is born hidden and
                        # defers its web view (as large_patch found, T3217): the
                        # document never loads, has no headings, and so no card.
                        $why = if ($script:DisplayDark -contains $displayStart -or $wvReason) {
                            "not measured (display $displayStart): the viewers deferred their web views, so the markdown document never loaded its headings and has no contents card - run with the display lit"
                        } else {
                            "the markdown viewer's nav bar shows no contents button (not compact: the pane is $($slide.pane_width_px) px wide), so there is no card to slide"
                        }
                    }
                }
                if ($why) {
                    $slide.reason = $why
                } else {
                    $x = [int](($tool[0] + $tool[2]) / 2); $y = [int](($tool[1] + $tool[3]) / 2)
                    $lp = [IntPtr](($y -shl 16) -bor $x)
                    $slBefore = Get-FullSample $a.Pid 'viewer before card slide' -Settle
                    $slides = New-Object System.Collections.ArrayList
                    $slideErr = $null
                    :rounds for ($rd = 1; $rd -le $ViewerSlideRounds; $rd++) {
                        foreach ($to in @(1, 0)) {
                            $from = Get-FileLength $sLogPath
                            [void](Invoke-TestMessage -Window $navHw -Message 0x0200 -LParam $lp)
                            [void](Invoke-TestMessage -Window $navHw -Message 0x0201 -WParam ([IntPtr]1) -LParam $lp)
                            [void](Invoke-TestMessage -Window $navHw -Message 0x0202 -LParam $lp)
                            $doneRx = "viewer toc slide done pane=${mdEsc} to=$to ms=(\d+) compositor=(\w+)"
                            $deadline = (Get-Date).AddSeconds(10); $hit = $null
                            do {
                                $hit = [regex]::Match((Read-FileFrom $sLogPath $from), $doneRx)
                                if ($hit.Success) { break }
                                Start-Sleep -Milliseconds 100
                            } while ((Get-Date) -lt $deadline)
                            if (-not $hit.Success) { $slideErr = "round ${rd}: the slide to=$to never logged its end within 10 s"; break rounds }
                            [void]$slides.Add([pscustomobject]@{ round = $rd; to = $to; ms = [int]$hit.Groups[1].Value; compositor = ($hit.Groups[2].Value -eq 'true') })
                            Start-Sleep -Milliseconds 300
                        }
                    }
                    Start-Sleep -Seconds 5
                    $slAfter = Get-FullSample $a.Pid 'viewer after card slide' -Settle
                    $slBlock = { param($S) [ordered]@{ private_mb = $S.PrivMB; handles = $S.Handles; threads = $S.Threads; gpu_dedicated_mb = $S.GpuDedMB; gpu_shared_mb = $S.GpuShMB } }
                    $slide.slides = $slides.Count
                    $slide.compositor_slides = @($slides | Where-Object { $_.compositor }).Count
                    $slide.slide_ms_max = if ($slides.Count) { ($slides | Measure-Object -Property ms -Maximum).Maximum } else { $null }
                    $slide.before = & $slBlock $slBefore
                    $slide.after = & $slBlock $slAfter
                    $slide.delta = [ordered]@{
                        private_mb = [math]::Round($slAfter.PrivMB - $slBefore.PrivMB, 1)
                        handles = $slAfter.Handles - $slBefore.Handles
                        threads = $slAfter.Threads - $slBefore.Threads
                        gpu_dedicated_mb = $(if ($null -ne $slAfter.GpuDedMB -and $null -ne $slBefore.GpuDedMB) { [math]::Round($slAfter.GpuDedMB - $slBefore.GpuDedMB, 1) } else { $null })
                        gpu_shared_mb = $(if ($null -ne $slAfter.GpuShMB -and $null -ne $slBefore.GpuShMB) { [math]::Round($slAfter.GpuShMB - $slBefore.GpuShMB, 1) } else { $null })
                    }
                    if ($slideErr) { $slide.reason = $slideErr }
                    Write-Host ("[$Build] viewer card_slide: {0} slide(s) ({1} on the compositor); delta threads {2:+0;-0;0}, private {3} MB, GPU dedicated {4} MB, shared {5} MB" -f $slide.slides, $slide.compositor_slides, $slide.delta.threads, $slide.delta.private_mb, $slide.delta.gpu_dedicated_mb, $slide.delta.gpu_shared_mb)
                }
                if ($slide.reason) { Write-Host "[$Build] viewer card_slide: NOT MEASURED - $($slide.reason)" }
                $result.viewer.card_slide = $slide
            }

            # --- hidden: a new tab over them (ctrl+shift+t on the terminal),
            # so every viewer sits in a background tab.
            $hLogPath = Get-AppLogPath
            $hLogFrom = Get-FileLength $hLogPath
            $tabPane = Open-TerminalTab $a @(Get-PaneLeaves | ForEach-Object { $_.id })
            Start-Sleep -Seconds 5
            $vcHidden = Get-ViewerWindowCount $a.Top
            $hTree0 = Get-WebViewTree $a.Pid
            $c0 = Get-PidCpu @($hTree0 | ForEach-Object { $_.Pid })
            $s0 = Get-Snap $a.Pid
            Start-Sleep -Seconds $ViewerHiddenSeconds
            $s1 = Get-Snap $a.Pid
            $hTree1 = Add-WebViewWorkingSet (Get-WebViewTree $a.Pid)
            # T3174: did each page actually reach suspended (T3035 suspends
            # after 30 s hidden)? Read from the app's own debug line.
            $hLogText = if ($isRelease) { '' } else { Read-FileFrom $hLogPath $hLogFrom }
            $hSusp = Get-ViewerSuspendState $vIds $hLogText (-not $isRelease)
            $c1 = Get-PidCpu @($hTree1 | ForEach-Object { $_.Pid })
            $hiddenApp = Get-FullSample $a.Pid 'viewer hidden'
            $hRate = Get-Rate $s0 $s1
            $hWv = Get-TreeCpuPct $c0 $c1 $hRate.wall_s
            $hWvBlock = Format-WebViewTree $hTree1
            $hWvBlock.cpu_pct = $hWv.cpu_pct
            $hWvBlock.exited_in_span = $hWv.exited_in_span
            $hWvBlock.private_mb_change = [math]::Round($hWvBlock.private_mb - $openWvBlock.private_mb, 1)
            foreach ($ck in @('working_set_mb', 'private_ws_mb', 'renderer_private_mb', 'renderer_working_set_mb', 'renderer_private_ws_mb')) {
                $hv = $hWvBlock[$ck]; $ov = $openWvBlock[$ck]
                $hWvBlock["${ck}_change"] = if ($null -ne $hv -and $null -ne $ov) { [math]::Round($hv - $ov, 1) } else { $null }
            }
            $nSusp = @($hSusp.Values | Where-Object { $_ -eq $true }).Count
            $result.viewer.hidden = [ordered]@{
                method = "ctrl+shift+t on the terminal opens tab 2 over the viewers' tab; 5 s, then CPU over $ViewerHiddenSeconds s (as in open) and the tree and app sampled at its end. viewer_windows_visible must be 0 (the viewers really are hidden); *_change = tree now minus tree when open (private bytes, working set, private working set; whole tree and renderers). suspended: per viewer, whether the app logged 'TrySuspend suspended' for its pane during the span (T3035 suspends after 30 s hidden; Debug builds only - null on a release exe, which logs no debug lines)"
                seconds = $ViewerHiddenSeconds
                viewer_windows_visible = $vcHidden[1]
                app = Format-AppSample $hiddenApp
                webview = $hWvBlock
                suspended = $hSusp
                suspended_count = $(if ($isRelease) { $null } else { $nSusp })
            }
            $result.viewer.hidden.app.cpu_pct = $hRate.cpu_pct
            $result.viewer.hidden.app.wakeups_per_s = $hRate.wakeups_per_s
            if ($vcHidden[1] -gt 0) { $result.viewer.hidden.reason = "$($vcHidden[1]) viewer window(s) still visible after the covering tab opened: the hidden figures are not of hidden viewers" }

            # --- hidden_writer (T3198): still hidden, the markdown viewer's
            # file is rewritten 10x/s. T3037 makes a hidden markdown pane owe
            # the reload instead of rendering it, so this span should cost
            # what the quiet hidden span cost; *_change is the difference.
            if ($ViewerWriterSeconds -gt 0) {
                $wLogFrom = Get-FileLength $hLogPath
                $wTree0 = Get-WebViewTree $a.Pid
                $wRend0 = @($wTree0 | Where-Object { $null -ne $_ -and $_.Role -eq 'renderer' } | ForEach-Object { $_.Pid })
                $c0 = Get-PidCpu @($wTree0 | ForEach-Object { $_.Pid })
                $r0 = Get-PidCpu $wRend0
                $s0 = Get-Snap $a.Pid
                $wSw = [Diagnostics.Stopwatch]::StartNew()
                $saves = 0
                $docBase = [IO.File]::ReadAllText($doc)
                while ($wSw.Elapsed.TotalSeconds -lt $ViewerWriterSeconds) {
                    $saves++
                    # Every save changes the bytes (and the length), so an
                    # "unchanged" skip can never stand in for the owed reload.
                    [IO.File]::WriteAllText($doc, "$docBase`n`nsave $saves of the hidden-writer span`n")
                    $next = $saves * 100
                    while ($wSw.Elapsed.TotalMilliseconds -lt $next) { Start-Sleep -Milliseconds 10 }
                }
                $s1 = Get-Snap $a.Pid
                $wTree1 = Get-WebViewTree $a.Pid
                $c1 = Get-PidCpu @($wTree1 | ForEach-Object { $_.Pid })
                $r1 = Get-PidCpu @($wTree1 | Where-Object { $null -ne $_ -and $_.Role -eq 'renderer' } | ForEach-Object { $_.Pid })
                $wRate = Get-Rate $s0 $s1
                $wWv = Get-TreeCpuPct $c0 $c1 $wRate.wall_s
                $wRend = Get-TreeCpuPct $r0 $r1 $wRate.wall_s
                $wLogText = if ($isRelease) { '' } else { Read-FileFrom $hLogPath $wLogFrom }
                $mdId = $vIds['pvmd']
                $wRenders = $null; $wOwed = $null
                if (-not $isRelease -and $mdId) {
                    $mdEsc = [regex]::Escape("$mdId")
                    $wRenders = [regex]::Matches($wLogText, "viewer pane ${mdEsc}: file rendered bytes=").Count
                    $wOwed = [regex]::Matches($wLogText, "viewer pane ${mdEsc}: file reload owed \(hidden\)").Count
                }
                $result.viewer.hidden_writer = [ordered]@{
                    method = "T3198: right after hidden, the viewers still under the covering tab, the markdown viewer's file is rewritten every 100 ms (each save a different length) for $ViewerWriterSeconds s; CPU over the span as in hidden (app: user+kernel; webview: the whole tree and the renderers alone). *_change = this span minus the quiet hidden span: what a writer costs a hidden markdown viewer (T3037: ~0, the reload is owed until shown). renders/owed: the markdown pane's 'file rendered' and 'file reload owed (hidden)' log lines in the span (Debug builds only - null on a release exe)"
                    seconds = [math]::Round($wRate.wall_s, 1)
                    saves = $saves
                    app = [ordered]@{ cpu_pct = $wRate.cpu_pct; wakeups_per_s = $wRate.wakeups_per_s; cpu_pct_change = [math]::Round($wRate.cpu_pct - $hRate.cpu_pct, 2) }
                    webview = [ordered]@{ cpu_pct = $wWv.cpu_pct; cpu_pct_change = [math]::Round($wWv.cpu_pct - $hWv.cpu_pct, 2); exited_in_span = $wWv.exited_in_span; renderer_cpu_pct = $wRend.cpu_pct; renderer_exited_in_span = $wRend.exited_in_span }
                    renders = $wRenders
                    owed = $wOwed
                }
                if (-not $isRelease -and -not $mdId) { $result.viewer.hidden_writer.reason = 'the markdown viewer''s pane id was never read from +list, so renders/owed could not be counted' }
                # Put the file back as the open span saw it.
                [IO.File]::WriteAllText($doc, $docBase)
            }

            # --- after_close: close every viewer and the covering tab, then
            # watch the tree for the residual (PA-V02: the browser tree is
            # expected to stay up for the app's life).
            foreach ($t in @(@("$($tabPane.id)") + @($vNames[($nV - 1)..0]))) {
                $r = Invoke-Verb @('+close', "--target=$t")
                if ($r.Code -ne 0) { throw "+close $t failed: $($r.Text)" }
            }
            if (-not (Wait-PaneCount 1 30)) { throw "panes did not close back to 1 ($(@(Get-PaneLeaves).Count) left)" }
            $closeSw = [Diagnostics.Stopwatch]::StartNew()
            $series = New-Object System.Collections.ArrayList
            $step = 10
            for ($t = $step; $t -le $ViewerCloseSeconds; $t += $step) {
                while ($closeSw.Elapsed.TotalSeconds -lt $t) { Start-Sleep -Milliseconds 200 }
                $tr = Format-WebViewTree (Get-WebViewTree $a.Pid)
                [void]$series.Add([pscustomobject]@{ t_s = $t; procs = $tr.procs; renderer_procs = $tr.renderer_procs; private_mb = $tr.private_mb })
            }
            $closeTree = Add-WebViewWorkingSet (Get-WebViewTree $a.Pid)
            $closeApp = Get-FullSample $a.Pid 'viewer closed' -Settle
            $result.viewer.after_close = [ordered]@{
                method = "+close the covering tab and all $nV viewers (to 1 pane), then the tree every 10 s for $ViewerCloseSeconds s (series) and the residual tree and settled app at the end. leak = app at the end minus base (before any viewer); it includes what the covering tab's terminal pane left behind"
                seconds = $ViewerCloseSeconds
                app = Format-AppSample $closeApp
                leak = [ordered]@{ private_mb = [math]::Round($closeApp.PrivMB - $baseApp.PrivMB, 1); gdi = $closeApp.Gdi - $baseApp.Gdi; user = $closeApp.User - $baseApp.User; handles = $closeApp.Handles - $baseApp.Handles; threads = $closeApp.Threads - $baseApp.Threads }
                viewer_leak = [ordered]@{ private_mb = [math]::Round($closeApp.PrivMB - $warmApp.PrivMB, 1); gdi = $closeApp.Gdi - $warmApp.Gdi; user = $closeApp.User - $warmApp.User; handles = $closeApp.Handles - $warmApp.Handles; threads = $closeApp.Threads - $warmApp.Threads }
                webview = Format-WebViewTree $closeTree
                series = $series.ToArray()
            }
            # T3169: what the viewers hold and leave, by owner: committed
            # regions by class, private_rw by allocation, windows/handles/
            # threads by kind - all against warm_base, so the terminal tab's
            # driver arena is out of the figure.
            $vRegions.closed = Get-RegionCensus $a.Pid
            $vAllocs.closed = Get-AllocCensus $a.Pid
            $vObjClosed = Get-ObjectCensus $a.Pid
            $result.viewer.after_close.viewer_leak.method = 'app at the end minus warm_base (after the control tab, before any viewer): the viewers'' own residue, the covering tab''s driver arena already paid by the control'
            $result.viewer.attribution = [ordered]@{
                method = 'T3169: regions = VirtualQueryEx committed bytes by class (see the cycle phase); private_rw_allocs = private_rw grouped by AllocationBase (T3130 kinds); objects = handle types, windows by class, thread groups. control_leak = base -> warm_base; viewer_open = warm_base -> 3 viewers open; viewer_leak = warm_base -> every viewer and the covering tab closed'
                regions = [ordered]@{
                    control_leak = Get-RegionDelta $vRegions.base $vRegions.warm_base
                    viewer_open = Get-RegionDelta $vRegions.warm_base $vRegions.open
                    viewer_leak = Get-RegionDelta $vRegions.warm_base $vRegions.closed
                }
                private_rw_allocs = [ordered]@{
                    viewer_open = Get-AllocDelta $vAllocs.warm_base $vAllocs.open
                    viewer_leak = Get-AllocDelta $vAllocs.warm_base $vAllocs.closed
                }
                objects = [ordered]@{
                    viewer_open = Format-CensusDelta $vObjWarm $vObjOpen
                    viewer_leak = Format-CensusDelta $vObjWarm $vObjClosed
                }
            }

            # --- repeat (T3169): the same three viewers opened and closed
            # again. A residue the first round left that later rounds do not
            # add to is warm-up (DLLs, the WebView2 environment, the worker
            # pool); one every round adds again is a per-open leak.
            $prev = $closeApp; $prevObj = $vObjClosed
            $rounds = New-Object System.Collections.ArrayList
            for ($rc = 1; $rc -le $ViewerRepeatCycles; $rc++) {
                foreach ($sa in $splits) {
                    $r = Invoke-Verb $sa
                    if ($r.Code -ne 0) { throw "repeat $rc $($sa[2]): +split --view failed: $($r.Text)" }
                }
                if (-not (Wait-PaneCount ($nV + 1) 30)) { throw "repeat ${rc}: expected $($nV + 1) panes, +list shows $(@(Get-PaneLeaves).Count)" }
                $deadline = (Get-Date).AddSeconds(30)
                do { $vc = Get-ViewerWindowCount $a.Top; if ($vc[1] -ge $nV) { break }; Start-Sleep -Milliseconds 250 } while ((Get-Date) -lt $deadline)
                if ($vc[1] -lt $nV) { throw "repeat ${rc}: only $($vc[1]) of $nV viewer windows became visible" }
                Start-Sleep -Seconds 10
                foreach ($t in @($vNames[($nV - 1)..0])) {
                    $r = Invoke-Verb @('+close', "--target=$t")
                    if ($r.Code -ne 0) { throw "repeat ${rc}: +close $t failed: $($r.Text)" }
                }
                if (-not (Wait-PaneCount 1 30)) { throw "repeat ${rc}: panes did not close back to 1" }
                Start-Sleep -Seconds 10
                $rs = Get-FullSample $a.Pid "viewer repeat $rc closed" -Settle
                $ro = Get-ObjectCensus $a.Pid
                [void]$rounds.Add([ordered]@{
                        round = $rc
                        app = Format-AppSample $rs
                        added = [ordered]@{ private_mb = [math]::Round($rs.PrivMB - $prev.PrivMB, 1); gdi = $rs.Gdi - $prev.Gdi; user = $rs.User - $prev.User; handles = $rs.Handles - $prev.Handles; threads = $rs.Threads - $prev.Threads }
                        objects = Format-CensusDelta $prevObj $ro
                    })
                $prev = $rs; $prevObj = $ro
            }
            if ($ViewerRepeatCycles -gt 0) {
                $result.viewer.repeat = [ordered]@{
                    method = "T3169: the $nV viewers +split again, 10 s once all 3 are visible, +close, 10 s, settled; $ViewerRepeatCycles round(s). added = this round's closed app minus the previous round's (round 1 against after_close): ~0 means the first round's viewer_leak was warm-up, not a per-open leak"
                    rounds = $rounds.ToArray()
                    total_added = [ordered]@{ private_mb = [math]::Round($prev.PrivMB - $closeApp.PrivMB, 1); gdi = $prev.Gdi - $closeApp.Gdi; user = $prev.User - $closeApp.User; threads = $prev.Threads - $closeApp.Threads }
                }
                Write-Host ("  viewer: {0} more open/close round(s) added +{1} MB / +{2} GDI / +{3} USER / +{4} threads in all" -f $ViewerRepeatCycles, `
                    $result.viewer.repeat.total_added.private_mb, $result.viewer.repeat.total_added.gdi, $result.viewer.repeat.total_added.user, $result.viewer.repeat.total_added.threads)
            }
            Write-Host ("  viewer: open tree {0} procs / {1} MB (app +{2} MB, +{3} GDI, +{4} USER); hidden {5}% CPU tree / {6}% app; after close {7} procs / {8} MB left" -f `
                $openWvBlock.procs, $openWvBlock.private_mb, $result.viewer.open.growth.private_mb, $result.viewer.open.growth.gdi, $result.viewer.open.growth.user, `
                $hWvBlock.cpu_pct, $hRate.cpu_pct, $result.viewer.after_close.webview.procs, $result.viewer.after_close.webview.private_mb)
            Write-Host ("  viewer: hidden vs open - renderers private {0} MB / working set {1} MB / private ws {2} MB; tree working set {3} MB; suspended {4} of {5} ({6})" -f `
                $hWvBlock.renderer_private_mb_change, $hWvBlock.renderer_working_set_mb_change, $hWvBlock.renderer_private_ws_mb_change, $hWvBlock.working_set_mb_change, `
                $(if ($isRelease) { '?' } else { $nSusp }), $nV, (@($hSusp.Keys | ForEach-Object { "$_=$($hSusp[$_])" }) -join ' '))
            if ($result.viewer.Contains('hidden_writer')) {
                $hw = $result.viewer.hidden_writer
                Write-Host ("  viewer: hidden writer - {0} saves in {1} s: app {2}% ({3:+0.##;-0.##;0} vs quiet hidden), tree {4}%, renderers {5}%; markdown renders {6}, owed {7}" -f `
                    $hw.saves, $hw.seconds, $hw.app.cpu_pct, $hw.app.cpu_pct_change, $hw.webview.cpu_pct, $hw.webview.renderer_cpu_pct, `
                    $(if ($null -eq $hw.renders) { '?' } else { $hw.renders }), $(if ($null -eq $hw.owed) { '?' } else { $hw.owed }))
            }
            Write-Host ("  viewer: control tab leaves +{0} MB / +{1} GDI / +{2} USER; viewers leave +{3} MB / +{4} GDI / +{5} USER over warm_base" -f `
                $result.viewer.control.leak.private_mb, $result.viewer.control.leak.gdi, $result.viewer.control.leak.user, `
                $result.viewer.after_close.viewer_leak.private_mb, $result.viewer.after_close.viewer_leak.gdi, $result.viewer.after_close.viewer_leak.user)

            # --- large_patch (T3217): a diff pane showing a multi-megabyte
            # patch. T3039 dropped the transient copies of a patch (up to
            # 8 MB each) and the copy the pane used to keep after pushing it;
            # the other viewers' patches are a few bytes, so nothing above can
            # see either. One git-status: pane on its own scratch repo whose
            # only change is big.txt: first a small edit (the pane, its page
            # and one tiny patch push are the "before"), then big.txt rewritten
            # to ~5 MB of new lines - the live re-check re-lists and re-opens
            # the same file, so the only new work is the big patch. Peak is
            # app private bytes polled every 50 ms until the patch line is
            # logged and 3 s after; retained = settled after minus before.
            # Own try: a failed span is named and keeps the figures above.
            $lp = [ordered]@{ method = "T3217: git-status: +split beside the terminal on a scratch repo whose one change is big.txt; settled (before) with a small edit shown, then big.txt rewritten to $LargePatchLines lines of 100 chars; app private bytes polled every 50 ms until 'viewer diff ... file=big.txt ... patch=N' is logged and 3 s after (peak), then 10 s and settled (after). peak_growth_mb = peak minus before (the transient copies); retained_mb = after minus before (what the pane kept); the pane is closed after" }
            try {
                $bigRepo = Join-Path $vdir 'bigrepo'
                New-Item -ItemType Directory -Force $bigRepo | Out-Null
                $bigFile = Join-Path $bigRepo 'big.txt'
                [IO.File]::WriteAllText($bigFile, (1..50 | ForEach-Object { "base line $_" }) -join "`n")
                $eap = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
                try {
                    foreach ($g in @(@('init', '-q'), @('config', 'core.autocrlf', 'false'), @('config', 'user.email', 'perf@example.invalid'), @('config', 'user.name', 'perf'), @('add', '-A'), @('commit', '-q', '-m', 'base'))) {
                        & git.exe -C $bigRepo @g 2>&1 | Out-Null
                    }
                } finally { $ErrorActionPreference = $eap }
                if (-not (& git.exe -C $bigRepo rev-parse --short HEAD 2>$null)) { throw "the large-patch scratch repository could not be created in $bigRepo" }
                [IO.File]::WriteAllText($bigFile, (1..50 | ForEach-Object { if ($_ -eq 25) { 'small edit' } else { "base line $_" } }) -join "`n")
                $logPath = Get-AppLogPath
                $logOff = Get-FileLength $logPath
                $patchRx = 'viewer diff pane=\S+ file=big\.txt status=\S+ patch=(\d+)'
                $r = Invoke-Verb @('+split', "--target=$orig", '--name=pvbig', '--direction=right', "--working-directory=$bigRepo", '--view=git-status:')
                if ($r.Code -ne 0) { throw "pvbig: +split --view failed: $($r.Text)" }
                if (-not (Wait-PaneCount 2 30)) { throw "expected 2 panes with the large-patch viewer, +list shows $(@(Get-PaneLeaves).Count)" }
                $first = $null
                $deadline = (Get-Date).AddSeconds(45)
                do {
                    Start-Sleep -Milliseconds 250
                    $lpText = Read-FileFrom $logPath $logOff
                    $m = [regex]::Match($lpText, $patchRx)
                    if ($m.Success) { $first = [long]$m.Groups[1].Value }
                    # With the display asleep every window is occluded, so the
                    # pane is born hidden and defers its web view: no listing,
                    # no patch, nothing to measure (seen 2026-12-10).
                    $bornHidden = $lpText -match 'hidden at birth, web view deferred'
                } while ($null -eq $first -and -not $bornHidden -and (Get-Date) -lt $deadline)
                if ($null -eq $first -and $bornHidden) {
                    throw "not measured (display $displayStart): the large-patch pane was hidden at birth and deferred its web view, so no patch was ever fetched - run with the display lit"
                }
                if ($null -eq $first) {
                    $seen = @([regex]::Matches((Read-FileFrom $logPath $logOff), '[^\r\n]*viewer (diff|pane)[^\r\n]*') | Select-Object -Last 4 | ForEach-Object { $_.Value.Trim() })
                    throw "the large-patch pane never logged its first (small) patch for big.txt in 45 s; its last viewer lines: $(if ($seen) { $seen -join ' | ' } else { 'none' })"
                }
                Start-Sleep -Seconds 5
                $lpBefore = Get-FullSample $a.Pid 'viewer large_patch before' -Settle

                $logOff = Get-FileLength $logPath
                $line = 'x' * 98
                $sb = New-Object Text.StringBuilder (($LargePatchLines + 1) * 101)
                for ($i = 1; $i -le $LargePatchLines; $i++) { [void]$sb.Append(('{0:D6}' -f $i)).Append($line, 0, 94).Append("`n") }
                $p = Get-Process -Id $a.Pid
                $peak = [long]0; $patchBytes = $null; $tail = $null
                $sw = [Diagnostics.Stopwatch]::StartNew()
                [IO.File]::WriteAllText($bigFile, $sb.ToString())
                $sb = $null
                $deadline = (Get-Date).AddSeconds(60)
                do {
                    $p.Refresh()
                    if ($p.PrivateMemorySize64 -gt $peak) { $peak = $p.PrivateMemorySize64 }
                    if ($null -eq $patchBytes -and ($sw.ElapsedMilliseconds % 500) -lt 60) {
                        foreach ($mm in [regex]::Matches((Read-FileFrom $logPath $logOff), $patchRx)) {
                            if ([long]$mm.Groups[1].Value -ge 1MB) { $patchBytes = [long]$mm.Groups[1].Value; $tail = (Get-Date).AddSeconds(3) }
                        }
                    }
                    Start-Sleep -Milliseconds 50
                } while ((Get-Date) -lt $deadline -and ($null -eq $tail -or (Get-Date) -lt $tail))
                $shownS = [math]::Round($sw.Elapsed.TotalSeconds, 1)
                if ($null -eq $patchBytes) { throw "big.txt's ~$([math]::Round($LargePatchLines * 101 / 1MB, 1)) MB patch was never logged in 60 s (log $logPath)" }
                Start-Sleep -Seconds 10
                $lpAfter = Get-FullSample $a.Pid 'viewer large_patch after' -Settle
                $lp.patch_bytes = $patchBytes
                $lp.first_patch_bytes = $first
                $lp.shown_after_write_s = $shownS
                $lp.before = Format-AppSample $lpBefore
                $lp.peak_private_mb = [math]::Round($peak / 1MB, 1)
                $lp.after = Format-AppSample $lpAfter
                $lp.peak_growth_mb = [math]::Round($peak / 1MB - $lpBefore.PrivMB, 1)
                $lp.retained_mb = [math]::Round($lpAfter.PrivMB - $lpBefore.PrivMB, 1)
                $lp.within_1mb = ([math]::Abs($lp.retained_mb) -le 1.0)
                $r = Invoke-Verb @('+close', '--target=pvbig')
                if ($r.Code -ne 0) { throw "+close pvbig failed: $($r.Text)" }
                if (-not (Wait-PaneCount 1 30)) { throw "the large-patch pane did not close back to 1 pane" }
                Write-Host ("  viewer: large patch {0:N1} MB - app peak +{1} MB while pushing it, {2:+0.0;-0.0;0.0} MB retained after it settled ({3})" -f `
                    ($patchBytes / 1MB), $lp.peak_growth_mb, $lp.retained_mb, $(if ($lp.within_1mb) { 'within 1 MB' } else { 'OVER 1 MB' }))
            } catch {
                $lp.reason = "$_"
                Write-Host "  viewer: large_patch span failed: $_"
            }
            $result.viewer.large_patch = $lp

            # --- restored (T3173): the same three viewers restored by a
            # relaunch into one window, one per tab, the middle tab active.
            # T3036 defers a background-tab viewer's start() to its first
            # show, so the tree must carry one renderer per viewer EVER SHOWN:
            # 1 after the restore, 2 once a background tab is revealed. A
            # build that starts every restored viewer eagerly reads 3 at once.
            # Own try: a failed arm is named under viewer.restored and does
            # not discard the live figures above.
            Stop-App
            $mDir = Join-Path $env:LOCALAPPDATA 'ghoztty'
            $getManifest = {
                $f = @(Get-ChildItem -Path $mDir -Filter 'session-layout*.json' -File -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending)
                if ($f.Count -lt 1) { return $null }
                try { return [pscustomobject]@{ Path = $f[0].FullName; Doc = (Get-Content $f[0].FullName -Raw | ConvertFrom-Json) } } catch { return $null }
            }
            $manifestLeaves = {
                param($w)
                $o = New-Object System.Collections.ArrayList
                foreach ($tab in @($w.tabs)) { foreach ($n in @($tab.nodes)) { if ($null -ne $n -and $n.leaf) { [void]$o.Add($n.leaf) } } }
                return $o.ToArray()
            }
            # No agent for the whole arm: restore has two sources (the
            # manifest and the agent's own copy of every layout, T194/T334),
            # and with an agent the captured three-split window came back
            # beside the injected one. A missing agent binary (viewer-restore
            # section J's knob) leaves the manifest the only source.
            $savedAgentBin = $env:GHOSTTY_LOCAL_AGENT_BIN
            try {
                [void](Stop-RepoGhoztty -Exe $exe -SettleMs 500 -ScopeToLineage)
                $env:GHOSTTY_LOCAL_AGENT_BIN = Join-Path $work 'no-such-agent.exe'
                foreach ($f in @(Get-ChildItem -Path $mDir -Filter 'session-layout*.json' -File -ErrorAction SilentlyContinue)) { Remove-Item -LiteralPath $f.FullName -Force }
                # Capture: a persistence-on app records the three viewers the
                # way the app itself writes them (git-status: included); its
                # terminal is closed so the window it records is viewers only.
                $ca = Start-App $true
                Start-Sleep -Seconds 3
                $corig = @(Get-PaneLeaves)[0].id
                $csplits = @(
                    @('+split', "--target=$corig", '--name=pvmd', '--direction=right', "--view=$doc"),
                    @('+split', '--target=pvmd', '--name=pvgs', '--direction=down', "--working-directory=$vrepo", '--view=git-status:'),
                    @('+split', "--target=$corig", '--name=pvweb', '--direction=down', "--view=http://127.0.0.1:$port/")
                )
                foreach ($sa in $csplits) {
                    $r = Invoke-Verb $sa
                    if ($r.Code -ne 0) { throw "restored capture $($sa[2]): +split --view failed: $($r.Text)" }
                }
                if (-not (Wait-PaneCount 4 30)) { throw "restored capture: expected 4 panes, +list shows $(@(Get-PaneLeaves).Count)" }
                $r = Invoke-Verb @('+close', "--target=$corig", '--force')
                if ($r.Code -ne 0) { throw "restored capture: +close of the terminal failed: $($r.Text)" }
                if (-not (Wait-PaneCount 3 30)) { throw "restored capture: the terminal did not close (+list shows $(@(Get-PaneLeaves).Count))" }
                $cap = $null; $capWin = $null; $capLeaves = @()
                $deadline = (Get-Date).AddSeconds(30)
                do {
                    Start-Sleep -Milliseconds 500
                    $cap = & $getManifest
                    if ($null -ne $cap) {
                        foreach ($w in @($cap.Doc.windows)) {
                            $lv = @(& $manifestLeaves $w)
                            if ($lv.Count -eq 3 -and @($lv | Where-Object { $_.kind -eq 'viewer' }).Count -eq 3) { $capWin = $w; $capLeaves = $lv }
                        }
                    }
                } while ($null -eq $capWin -and (Get-Date) -lt $deadline)
                if ($null -eq $capWin) { throw "restored capture: the manifest never recorded a window of exactly three viewers (dir $mDir)" }
                Stop-App
                # The relaunch reads ONE window: tab 0 the markdown, tab 1
                # git-status: (active), tab 2 the site - a viewer born before
                # the active tab and one born after it, the two ways T3036
                # names a restored tab ending up behind.
                $byName = @{}
                foreach ($l in $capLeaves) { $byName["$($l.ipc_name)"] = $l }
                foreach ($n in @('pvmd', 'pvgs', 'pvweb')) { if (-not $byName.ContainsKey($n)) { throw "restored capture: the manifest has no viewer named $n (has: $(@($byName.Keys) -join ','))" } }
                $rTabs = @('pvmd', 'pvgs', 'pvweb' | ForEach-Object {
                        [pscustomobject][ordered]@{ nodes = @([pscustomobject]@{ leaf = $byName[$_] }); uuid = [guid]::NewGuid().ToString() } })
                $rWin = [pscustomobject][ordered]@{
                    id = [guid]::NewGuid().ToString(); uuid = [guid]::NewGuid().ToString()
                    frame = $capWin.frame; frame_dpi = $capWin.frame_dpi
                    ipc_name = 'pvrestored'; active_tab = 1
                    tabs = $rTabs
                }
                $cap.Doc.windows = @($rWin)
                [IO.File]::WriteAllText($cap.Path, ($cap.Doc | ConvertTo-Json -Depth 50), (New-Object Text.UTF8Encoding $false))

                $ra = Start-App $true
                if (-not (Wait-PaneCount 3 45)) { throw "restored: expected the 3 restored viewers, +list shows $(@(Get-PaneLeaves).Count) pane(s)" }
                # Every chance to start what it should not: the tree must hold
                # for 3 s running (cap 45 s), then 10 s more.
                $waitTree = {
                    $stable = 0; $prevN = -1; $dl = (Get-Date).AddSeconds(45)
                    do {
                        Start-Sleep -Seconds 1
                        $n = @(Get-WebViewTree $ra.Pid | Where-Object { $null -ne $_ }).Count
                        if ($n -eq $prevN) { $stable++ } else { $stable = 0 }
                        $prevN = $n
                    } while ($stable -lt 3 -and (Get-Date) -lt $dl)
                    Start-Sleep -Seconds 10
                }
                & $waitTree
                $rvc0 = Get-ViewerWindowCount $ra.Top
                $rTree0 = Format-WebViewTree (Get-WebViewTree $ra.Pid)
                $rApp0 = Get-FullSample $ra.Pid 'viewer restored' -Settle
                # A dark display parks the window (the app's visibility poll:
                # nobody can see it), and a parked window shows no pane - so a
                # revealed tab is never SHOWN and rightly never starts. Then
                # the active viewer may also be parked before it starts. With
                # the display dark the arm can only say "no background viewer
                # started" (at most 1); the reveal is null with the reason.
                $dispR = Get-DisplayState
                $dark = $script:DisplayDark -contains $dispR
                $want0 = 1; $want1 = 2
                $ok0 = if ($dark) { $rTree0.renderer_procs -le $want0 } else { $rTree0.renderer_procs -eq $want0 }
                $revealBlock = $null; $ok1 = $true; $rTree1 = $null; $rApp1 = $null
                if ($dark) {
                    $revealBlock = [ordered]@{ viewers_shown = $want1; webview = $null; reason = "the display was ${dispR}: a parked window shows no pane, so the revealed tab is not shown and does not start - measure with the display lit" }
                } else {
                    # The reveal: focusing the site viewer by name switches to
                    # its tab (tab 2, born after the active one), and THAT
                    # starts it.
                    $r = Invoke-Verb @('+new-window', '--name=pvweb', '--focus')
                    if ($r.Code -ne 0) { throw "restored: focusing pvweb by name failed: $($r.Text)" }
                    $deadline = (Get-Date).AddSeconds(30)
                    do { if (@(Get-WebViewTree $ra.Pid | Where-Object { $null -ne $_ -and $_.Role -eq 'renderer' }).Count -ge 2) { break }; Start-Sleep -Milliseconds 500 } while ((Get-Date) -lt $deadline)
                    & $waitTree
                    $rvc1 = Get-ViewerWindowCount $ra.Top
                    $rTree1 = Format-WebViewTree (Get-WebViewTree $ra.Pid)
                    $rApp1 = Get-FullSample $ra.Pid 'viewer restored revealed' -Settle
                    $ok1 = $rTree1.renderer_procs -eq $want1
                    $revealBlock = [ordered]@{
                        viewers_shown = $want1
                        viewer_windows_visible = $rvc1[1]
                        app = Format-AppSample $rApp1
                        webview = $rTree1
                    }
                    $dispR2 = Get-DisplayState
                    if ($script:DisplayDark -contains $dispR2) { $ok1 = $true; $revealBlock.reason = "the display went ${dispR2} during the reveal - its figure is not scored" }
                }
                $ok = $ok0 -and $ok1
                $result.viewer.restored = [ordered]@{
                    method = 'T3173: no agent (GHOSTTY_LOCAL_AGENT_BIN at a missing file, so the manifest is the only restore source); a persistence-on app records the same three viewers (terminal closed, so the window is viewers only); the relaunch reads them as ONE window of three tabs - markdown, git-status: (active), site - so one viewer is born before the active tab and one after it. after_restore: 3 panes listed, the tree held 3 s (cap 45 s) plus 10 s, app settled. after_reveal: +new-window --name=pvweb --focus switches to the site tab, same wait. T3036 criterion: renderer_procs = viewers ever shown (1, then 2); a build that starts every restored viewer eagerly reads 3 at once. With the display dark the window is parked: after_restore is scored as at most 1 and after_reveal is null with the reason. Before T3036 there was no such figure: the live phases above never restore a window'
                    viewers = 3
                    display = $dispR
                    after_restore = [ordered]@{
                        viewers_shown = $want0
                        viewer_windows_visible = $rvc0[1]
                        app = Format-AppSample $rApp0
                        webview = $rTree0
                    }
                    after_reveal = $revealBlock
                    renderers_match_shown = $ok
                }
                $revealTxt = if ($null -ne $rTree1) { "{0} renderer(s) / tree {1} MB / app {2} MB" -f $rTree1.renderer_procs, $rTree1.private_mb, $rApp1.PrivMB } else { "not measured (display $dispR)" }
                Write-Host ("  viewer: restored 3 viewers in 3 tabs: {0} renderer(s) / tree {1} MB / app {2} MB; after revealing one {3} (want {4} then {5}: {6})" -f `
                    $rTree0.renderer_procs, $rTree0.private_mb, $rApp0.PrivMB, $revealTxt, $want0, $want1, $(if ($ok) { 'ok' } else { 'MISMATCH' }))
                if (-not $ok) {
                    $failed = $true
                    $got1 = if ($null -ne $rTree1) { "$($rTree1.renderer_procs)" } else { 'n/a' }
                    $result.viewer.restored.error = "renderer count does not follow the viewers ever shown: $($rTree0.renderer_procs) after the restore (want $(if ($dark) { 'at most ' })$want0), $got1 after revealing one tab (want $want1) - a restored background-tab viewer started before it was shown, or a revealed one did not start (T3036)"
                }
            } catch {
                $failed = $true
                $result.viewer.restored = [ordered]@{ error = "$_"; partial = $result.viewer.restored }
            } finally {
                if ($null -ne $savedAgentBin) { $env:GHOSTTY_LOCAL_AGENT_BIN = $savedAgentBin }
                else { Remove-Item env:GHOSTTY_LOCAL_AGENT_BIN -ErrorAction SilentlyContinue }
                Stop-App
                # The relaunch is persistence-on: put the sandbox back the way
                # the agent phase expects it - no manifest to restore and no
                # agent this arm started.
                [void](Stop-RepoGhoztty -Exe $exe -SettleMs 500 -ScopeToLineage)
                foreach ($f in @(Get-ChildItem -Path $mDir -Filter 'session-layout*.json' -File -ErrorAction SilentlyContinue)) { Remove-Item -LiteralPath $f.FullName -Force -ErrorAction SilentlyContinue }
            }
        } catch { $failed = $true; $result.viewer = [ordered]@{ error = "$_"; partial = $result.viewer } }
        finally {
            Stop-App
            if ($srvJob) { [void](Stop-JobBounded -Job $srvJob -PidFile $srvPidFile -Label 'viewer loopback site') }
        }
    }

    # ------------------------------------------------------------ agent
    if ($want -contains 'agent') {
        Write-Host "[$Build] agent: $AgentSessions sessions, $AttachCycles detach/attach cycles"
        try {
            # A cold sandbox has no agent and the first app gives up on it after
            # ~2 s, so bring one app up purely to start the agent, then measure
            # in apps that find it running.
            $agentPid = Start-SandboxAgent
            $a = Start-App $true
            Start-Sleep -Seconds 6
            $base = Get-FullSample $agentPid 'agent base' -Settle
            $sessBase = @(Get-SessionRows).Count

            # T3235: the idle span is split by thread too, so an idle cost
            # names the thread that wakes rather than only the process total.
            $it0 = Get-ThreadCtx $agentPid
            $ic0 = Get-ThreadCycles $it0
            $s0 = Get-Snap $agentPid
            Start-Sleep -Seconds 30
            $s1 = Get-Snap $agentPid
            $it1 = Get-ThreadCtx $agentPid
            $ic1 = Get-ThreadCycles $it1
            $idle = Get-Rate $s0 $s1
            $idleAttr = Get-WakeupAttribution $agentPid $it0 $it1 $idle.wall_s -CyBefore $ic0 -CyAfter $ic1
            # T3235: with -SampleAgent and no -BusyPath agent, a SECOND 30 s
            # idle span (after the measured one, so the numbers above are not
            # perturbed) is profiled in cycles mode, which charges each wake to
            # the stack it woke into - the wait that keeps firing.
            $idleSample = $null
            if ($SampleAgent -and -not $sampleBusy) {
                $idleOut = [IO.Path]::ChangeExtension([IO.Path]::GetFullPath($SampleAgent), '.agent-idle.json')
                $idleLog = [IO.Path]::ChangeExtension($idleOut, '.txt')
                $sp = Start-Process powershell -WindowStyle Hidden -PassThru -RedirectStandardOutput $idleLog -ArgumentList @(
                    '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$(Join-Path $PSScriptRoot 'cpu-sample.ps1')`"",
                    '-ProcessId', $agentPid, '-Mode', 'cycles', '-Seconds', '30', '-Top', '25', '-SymbolPath', "`"$(Split-Path $exe)`"",
                    '-Out', "`"$idleOut`"", '-Folded', "`"$([IO.Path]::ChangeExtension($idleOut, '.folded'))`"")
                $null = $sp.Handle
                if (-not $sp.WaitForExit(120000)) { try { $sp.Kill() } catch { } }
                $idleSample = [ordered]@{ report = $idleOut; log = $idleLog; note = 'cpu-sample.ps1 -Mode cycles over a second 30 s idle span, after the measured one' }
            }

            $anchor = @(Get-PaneLeaves)[0].id
            $target = $anchor
            for ($n = 1; $n -le $AgentSessions; $n++) {
                $nm = "pbag$n"
                $r = Invoke-Verb @('+split', "--target=$target", "--name=$nm", "--direction=$(if ($n % 2) { 'right' } else { 'down' })")
                if ($r.Code -ne 0) { throw "+split $nm failed: $($r.Text)" }
                $target = $nm
            }
            Start-Sleep -Seconds 6
            $more = Get-FullSample $agentPid 'agent +sessions' -Settle
            $sessMore = @(Get-SessionRows).Count
            $added = $sessMore - $sessBase
            $perSession = if ($added -gt 0) { [math]::Round(($more.PrivMB - $base.PrivMB) / $added, 2) } else { $null }
            $perSessionChild = if ($added -gt 0) { [math]::Round(($more.ProcMB - $base.ProcMB) / $added, 2) } else { $null }

            $att = @()
            for ($c = 1; $c -le $AttachCycles; $c++) {
                Stop-App
                Start-Sleep -Seconds 3
                $det = Get-FullSample $agentPid "detached $c" -Settle
                $detAttached = @(Get-SessionRows | Where-Object { $_.attached }).Count
                $a = Start-App $true
                Start-Sleep -Seconds 8
                $re = Get-FullSample $agentPid "attached $c" -Settle
                $reAttached = @(Get-SessionRows | Where-Object { $_.attached }).Count
                # The app's own side of the same re-attach (T3016): its threads
                # (the agent connection's reader threads among them) and its
                # private bytes once every restored pane's replay has landed.
                $appRe = Get-FullSample $a.Pid "app attached $c" -Settle
                $att += [ordered]@{
                    detached = [ordered]@{ handles = $det.Handles; threads = $det.Threads; private_mb = $det.PrivMB; attached_sessions = $detAttached }
                    attached = [ordered]@{ handles = $re.Handles; threads = $re.Threads; private_mb = $re.PrivMB; attached_sessions = $reAttached }
                    app = [ordered]@{ threads = $appRe.Threads; private_mb = $appRe.PrivMB; handles = $appRe.Handles }
                }
            }
            $result.agent = [ordered]@{
                method = "persistence on; agent started by a throwaway app, then measured: idle = 30 s CPU and context switches with 1 attached session; per-session = (private bytes, and its ConPTY/shell descendants' private bytes) delta after $AgentSessions +split panes divided by the +sessions --json delta; attach/detach = app killed (sessions stay pinned) then relaunched (restore re-attaches), $AttachCycles times, settled agent sample after each"
                idle_cpu_pct = $idle.cpu_pct
                idle_cpu_cycle_pct = $idle.cpu_cycle_pct
                idle_wakeups_per_s = $idle.wakeups_per_s
                idle_wakeup_attribution = $idleAttr
                idle_sample = $idleSample
                base = Format-Sample $base
                sessions_base = $sessBase
                sessions_after = $sessMore
                per_session_private_mb = $perSession
                per_session_child_private_mb = $perSessionChild
                attach_cycles = $att
                attach_cycle_handle_growth = $(if ($att.Count -ge 2) { $att[-1].attached.handles - $att[0].attached.handles } else { $null })
                attach_cycle_thread_growth = $(if ($att.Count -ge 2) { $att[-1].attached.threads - $att[0].attached.threads } else { $null })
            }
            if ($null -eq $perSession) { $result.agent.per_session_reason = "+sessions --json showed no added sessions ($sessBase -> $sessMore): the panes did not go through the agent" }
        } catch { $failed = $true; $result.agent = [ordered]@{ error = "$_" } }
        finally { Stop-App }
    }
} finally {
    [void](Stop-RepoGhoztty -Exe $exe -SettleMs 500 -ScopeToLineage)
    Remove-TestDesktop
    Remove-Item -Recurse -Force $work -ErrorAction SilentlyContinue
}
# T3231: did every -AppEnv knob reach every app this run measured? A knob
# that did not makes the run an A/B of nothing, so it fails the run.
if ($appEnvMap.Count) {
    $knobs = [ordered]@{}
    $bad = @()
    foreach ($k in $appEnvMap.Keys) {
        $want = "$($appEnvMap[$k])"
        $vals = @($script:appEnvChecks | Where-Object { $_.Seen } | ForEach-Object { $_.Seen[$k] })
        $miss = @($vals | Where-Object { $_ -cne $want }).Count
        $knobs[$k] = [ordered]@{ want = $want; seen = @($vals | ForEach-Object { if ($null -eq $_) { '<absent>' } else { $_ } } | Select-Object -Unique); launches_missing = $miss }
        if ($miss) { $bad += "$k=$want missing or different in $miss of $($vals.Count) launch(es)" }
    }
    $unread = @($script:appEnvChecks | Where-Object { -not $_.Seen })
    $result.app_env_reached = [ordered]@{
        method = 'T3231: each app launch''s environment block read from its PEB (ProcessParameters.Environment) right after start, compared with -AppEnv'
        launches_checked = @($script:appEnvChecks).Count
        launches_unread = $unread.Count
        unread_errors = @($unread | ForEach-Object { $_.Error } | Select-Object -Unique)
        knobs = $knobs
        reached = (-not $bad.Count -and -not $unread.Count -and @($script:appEnvChecks).Count -gt 0)
    }
    if (-not $result.app_env_reached.reached) {
        $failed = $true
        $why = @($bad) + @($unread | ForEach-Object { "pid $($_.Pid): $($_.Error)" })
        if (-not @($script:appEnvChecks).Count) { $why += 'no app launch was checked' }
        $result.app_env_reached.error = "-AppEnv did not reach the measured app: $($why -join '; ')"
        Write-Host "APP ENV NOT REACHED: $($result.app_env_reached.error)"
    } else {
        Write-Host "APP ENV REACHED: $(@($appEnvMap.Keys | ForEach-Object { "$_=$($appEnvMap[$_])" }) -join ', ') in all $(@($script:appEnvChecks).Count) launch(es)"
    }
}
$fgSeen = @(Stop-TestForegroundWatch)
$leaked = @(Get-TestLaunchedPids | Where-Object { $fgSeen -contains $_ })
if ($leaked.Count) { $failed = $true; $result.foreground_leak = "test-desktop pids reached the interactive foreground: $($leaked -join ',')" }

# T3116: a display that went dark DURING the run (the monitor's sleep timer
# fires minutes in) invalidates it as surely as one dark at the start.
$displayEnd = Get-DisplayState
$result.display = [ordered]@{ start = $displayStart; end = $displayEnd; allowed_dark = [bool]$AllowDisplayOff }
if (-not $AllowDisplayOff -and $script:DisplayDark -contains $displayEnd) {
    $failed = $true
    $result.display.error = "the display was $displayEnd at the end of the run: CPU and GPU numbers taken while it was dark measure the GL driver's occluded spin, not the app (T3116)"
}

$doc = [ordered]@{
    schema = 'ghoztty-perf-baseline/1'
    task = 'T2958'
    generated = (Get-Date).ToString('o')
    commit = $commit
    boot_time = $bootTime
    parameters = [ordered]@{ busy_repeats = $BusyRepeats; cycle_shape = $CycleShape; cycle_panes = $CyclePanes; settled_cycles = $SettledCycles; cycle_max_warmup = $CycleMaxWarmup; settle_budget_mb = $SettleBudgetMB; cycle_idle_seconds = $CycleIdleSeconds; viewer_visible_seconds = $ViewerVisibleSeconds; viewer_hidden_seconds = $ViewerHiddenSeconds; viewer_close_seconds = $ViewerCloseSeconds; viewer_writer_seconds = $ViewerWriterSeconds; viewer_repeat_cycles = $ViewerRepeatCycles; app_env = $appEnvMap; app_args = @($AppArg) }
    tolerance = $script:Tolerance
    builds = [ordered]@{ ($Build.ToLower()) = $result }
}
$doc | ConvertTo-Json -Depth 12 | Set-Content -Path $Out -Encoding ascii
Write-Host "PERF BASELINE ($Build) written: $Out$(if ($failed) { ' - WITH ERRORS, read the error fields' })"
exit $(if ($failed) { 1 } else { 0 })
