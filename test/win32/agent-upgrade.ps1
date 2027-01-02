# T147 acceptance: NON-DESTRUCTIVE local-agent upgrade delivery.
#
# The defect: the upgrade script deliberately swaps ghoztty-agent.exe WITHOUT
# killing the running agent (T89h) - killing it is the silent session reset
# docs/claude/sessions.md's "Agent contract & upgrade compatibility" section forbids. But
# nothing then ever ADOPTED the new binary, so an agent-side fix reached the
# user only after a reboot. The app now compares the running agent's HELLO build
# stamp against the one it ships beside, and refreshes at the two safe moments -
# silently when nothing is live, and never silently when something is.
#
# Measured by OUTCOME (agent pids, dialogs on screen, panes that still answer),
# not by log scraping:
#
#   A: premise - `ghoztty-agent --version` prints a parseable stamp. Everything
#      below rests on it, so it is asserted rather than assumed.
#   B: negative control - a CURRENT agent is never touched. No dialog, same
#      agent pid, pane still responsive after a full check cycle.
#   C: stale + a live session => NOTHING HAPPENS. No dialog, the same agent pid,
#      the live pane untouched, and the decision logged as a deliberate
#      leave-alone. This is T1056's contract assert (see below).
#   E: the adoption promise - closing the last pane makes the agent idle, and the
#      refresh then happens SILENTLY (new agent pid, no dialog anywhere in the
#      arm). "Ghoztty updates automatically the next time no sessions are open"
#      is a promise the code has to keep, and it is the whole reason leaving a
#      live agent alone costs the user nothing.
#   F: negative control - session-persistence=off never runs the check at all.
#   H: T229/T1056 - the user's shape: RESTORED windows, several BUSY sessions, a
#      stale agent. The app leaves every one of them alone. This is the arm that
#      stands for the 95 sessions the Mac 1.33.0 update tombstoned.
#   I: negative control - a refresh that CANNOT re-dial says so, and the app
#      stays up. Driven through the skew path, the only one that still restarts
#      an agent whose sessions are live.
#   J: T125 - a PROTOCOL SKEW (the handshake itself fails, so there is no
#      connection to judge) takes the mandatory-update path, and answering it
#      actually replaces the agent, leaves the full step trail, and brings the
#      panes back in place.
#   K: T125 negative control - a skew where the AGENT is the newer side is never
#      acted on. The app is the out-of-date one; downgrading it would eat
#      sessions a newer app could still have attached to. Plus T626: doing
#      nothing is not the same as saying nothing - the user gets a tray notice
#      naming the one act that cures it (update Ghoztty), once per run, and a
#      click on it goes looking for an update without touching the agent.
#   L: T907/T1056 - handoff-capable, but a session the agent owns DIRECTLY is
#      still live => the update drains and nobody is asked to hurry it along.
#   M: T907 - handoff-capable and every live session holder-backed => the app
#      STANDS DOWN. No dialog, the decision logged as such, no destructive
#      restart attempted, and the agent's own replacement carries the session
#      across.
#   O: T1038 - arm M's world with the handoff KILL SWITCH set => the agent
#      stops PROMISING a handoff it will not perform, so the app reads it as
#      the legacy generation (arm C's leave-alone) instead of standing down
#      for a replacement that never comes.
#   Q: T3253 - an agent from between T907 and T3251 (advertises agent_handoff
#      but not agent_handoff_rename, so it cannot see an in-app update) is
#      read as the legacy generation: leave-alone plus the waiting-update row,
#      never the "replacing itself" stand-down.
#   R: T3253 - a handoff-capable agent that does NOT replace itself: the app
#      stands down, then re-checks past the bound, logs "handoff overdue" and
#      puts the waiting-update row up. Nothing is restarted either way.
#
# T1068 - a leave-alone is silent but no longer INVISIBLE: the waiting update
# puts a quiet "Background Update Ready..." row on the window menu. The row is
# inside a popup this desktop cannot open, so B8/C10/E9/E10/L9 read the line the
# app logs when the row appears or retires.
#
# T1056 - what a STALE BUILD may cost the user, which is now nothing. An app
# update replaces ghoztty-agent.exe while the running agent keeps every PTY
# attached, and the staleness check used to read that build-stamp gap as grounds
# for a restart. It is not one: proto_version is negotiated in HELLO and a
# mismatch is fatal there, so an agent we can talk to has already agreed the wire
# contract, and everything since rides additive capabilities that degrade on
# their own. Mac's 1.33.0 update took that path and tombstoned 95 live sessions
# for a binary refresh nothing required.
#
# So the mandatory confirmation is now reserved for a skew the handshake actually
# flags as incompatible - arms J and I - and arms C/E/H/L assert that a stale
# BUILD produces no dialog and no restart while anything is live. Anyone reading
# "the confirmation never appears for a stale agent" as a regression should start
# here: it is the fix.
#
# T1037 - WHICH stale agent lands on WHICH policy arm, because the answer has
# changed twice under this harness and nothing was obliged to notice. T907 gave
# the agent the ability to replace ITSELF without losing a session (arm M);
# T1056 then made every OTHER live-session arm a leave-alone too. The three are
# told apart only by the decision line, so arms C/E/H/L each assert the reason
# they are named for rather than just "no dialog".
#
# Arms C/E/H/I run as the LEGACY generation via
# `GHOSTTY_AGENT_SUPPRESS_CAPS=agent_handoff` (the T469 test seam): the agent
# this tree builds then advertises what a pre-T907 agent advertised, so it cannot
# replace itself. That is the generation with the most to lose from a restart -
# it has no handoff to fall back on - and each of those arms asserts
# `handoff-capable=false` in the decision line, so an arm cannot silently stop
# exercising the case it names.
#
# The staleness INPUT is faked with GHOZTTY_AGENT_BUNDLED_VERSION (a debug-only
# hook): every stamp in a real build comes from the same binary the agent runs,
# so there is no way to fabricate an old agent from a new tree. The decision and
# the restart it drives are the shipping ones.
#
# T217: runs on a BACKGROUND Win32 desktop (test/win32/lib/TestDesktop.ps1), so
# it never takes the user's foreground - asserted at the end, not assumed. The
# private win32 driver this script used to carry (its own T86 GrabForeground +
# SendInput + EnumWindows) is gone. Notes on what the harness changes here:
#
#   * The GUI is launched with Start-OnTestDesktop, so its window is created on
#     the test desktop. The env this script sets (LOCALAPPDATA,
#     GHOSTTY_LOCAL_AGENT_BIN, GHOZTTY_AGENT_BUNDLED_VERSION,
#     GHOZTTY_PIPE_SUFFIX) still reaches it - CreateProcessW inherits the
#     harness process's block.
#   * ConfirmDialog is NOT a standard #32770: it runs its own nested pump
#     (ConfirmDialog.runModal) reading WM_KEYDOWN straight off the queue, so a
#     POSTED Escape/Tab/Enter drives it (Send-TestControlKey) with no foreground
#     grab and no focus call.
#   * The `+...` CLI invocations stay on Start-Process. They are console-only
#     and windowless; nothing about them can steal foreground, and routing them
#     through the desktop would buy nothing.
#
# Hermetic: per-run $env:LOCALAPPDATA + GHOSTTY_LOCAL_AGENT_BIN + a private IPC
# pipe suffix, and it only ever kills ghoztty / ghoztty-agent processes launched
# from the repo zig-out.
#
# -Release (T772): run the policy arms against the ReleaseFast staging build in
# zig-out-release, i.e. the lineage the user's own Ghoztty is in. Everything
# above is measured in the DEBUG lineage, and the decision the user actually
# meets is the release one - so "only in release" is precisely the class of
# defect this script could not see. What changes, and why each change is forced:
#
#   * THE STALENESS INPUT IS REAL. `GHOZTTY_AGENT_BUNDLED_VERSION` is debug-only
#     on purpose (a stray env var must never be able to kill a user's agent), so
#     a release run cannot fake an old agent. It builds one instead: a second
#     ReleaseFast agent stamped `-Dagent-version=<old>` is started as the
#     RUNNING agent while the app's bundled path points at the current binary.
#     Running != bundled with no test hook anywhere - the shape a real upgrade
#     produces. `-StaleAgentExe` names it; without one this script builds it
#     into zig-out-release-stale (about two minutes cold, seconds warm).
#   * ARMS I/J/K/N SKIP. All four are driven by `GHOZTTY_AGENT_PROTO_VERSION`,
#     the agent-side hook that is debug-only for the same reason, and a protocol
#     skew cannot be produced from one tree without it. They are counted as
#     SKIPPED in the verdict rather than quietly not run.
#   * ARM M NEEDS NO `GHOZTTY_AGENT_HANDOFF_FORCE` (also debug-only). A release
#     run has the thing force exists to fake: the old agent runs from
#     `ghoztty-agent.exe.bak` beside a genuinely NEWER `ghoztty-agent.exe`, which
#     is the real trigger, exactly as a delivery leaves it.
#   * ISOLATION IS THREE KNOBS, NOT TWO. A release build shares the user's
#     lineage - their agent's guard mutex, pipe and state dir - so
#     GHOZTTY_AGENT_INSTANCE joins the LOCALAPPDATA redirect and the pipe suffix
#     this script already sets, and `Assert-GhozttyIsolatedBuild -Allow` verifies
#     all three before a window opens. URL-scheme registration and path
#     self-heal are turned off (a release build would otherwise repoint the
#     user's `ghoztty://` handler at a temp exe). The compensating control is the
#     bystander pair at the end: the user's own agents and their `GhozttyAgent`
#     autostart value are enumerated before and asserted untouched after.
#   * THE CLI GOES THROUGH THE `.com` TWIN (T245) - a release `ghoztty.exe` is
#     GUI-subsystem, so a redirected stdout from it is empty and every `+list`
#     oracle would read as "no panes".
#   * THE APP LOG IS TWO SOURCES. A release build appends to
#     `%LOCALAPPDATA%\ghoztty\ghoztty.log` as well as writing stderr, and one
#     appended file serves the whole run - so each arm records the file's length
#     at launch and reads only the tail past it, on top of its own stderr
#     capture.
# @log-sink-literal - the shared-log read is the -Release arm only (its sink IS ghoztty.log); the Debug arm reads each app's stderr capture
#
#   powershell -NoProfile -File test\win32\agent-upgrade.ps1
#   powershell -NoProfile -File test\win32\agent-upgrade.ps1 -Release
#   powershell -NoProfile -File test\win32\agent-upgrade.ps1 -PacedOnly   # arms A and M
param(
    [string]$Exe = 'D:\git\ghoztty\zig-out\bin\ghoztty.exe',
    [string]$AgentExe = 'D:\git\ghoztty\zig-out\bin\ghoztty-agent.exe',
    # Measure the release lineage (see the block above). Implies a genuinely
    # stale agent binary rather than the debug staleness hook.
    [switch]$Release,
    # The genuinely-older agent for -Release. Defaults to
    # zig-out-release-stale\bin\ghoztty-agent.exe, built on demand when absent.
    [string]$StaleAgentExe = '',
    [switch]$NegativeControl,
    [switch]$Interactive,
    # Arm M alone (T4669), from an empty root: the launch that brings several
    # windows back while the agent is being replaced. Never writes the stamp.
    [switch]$PacedOnly
)

$ErrorActionPreference = 'Continue'
$script:failures = 0
$script:passes = 0
$script:skipped = 0
$root = Join-Path $env:TEMP "ghoztty-agent-upgrade-$PID"

. (Join-Path $PSScriptRoot 'lib\TestScore.ps1')
. (Join-Path $PSScriptRoot 'lib\TestDesktop.ps1')
. (Join-Path $PSScriptRoot 'lib\BuildMode.ps1')
. (Join-Path $PSScriptRoot 'lib\Isolation.ps1')
. (Join-Path $PSScriptRoot 'lib\AgentLineage.ps1')
# T3259 (T691 tranche 3): this run's OWN agent lineage, minted before the first
# teardown and before anything launches, in BOTH lineages. The debug run used to
# have none, so its app spawned the shared `local-debug` agent and its teardown
# could only be "every zig-out process". -Release's Set-GhozttyTestIsolation
# below derives the same `agentupg-<pid>` name, so the two agree.
[void](Set-GhozttyTestAgentLineage -Tag 'agentupg')

# -Release retargets the two DEFAULT paths only; an explicit -Exe/-AgentExe is
# always obeyed. The staging tree is not built here - the delivery scripts own
# that build, and building an app here would make one acceptance run ten minutes
# long. The STALE agent is different: nothing else in the tree owns it, and
# without it a -Release run would measure no staleness at all, so this script
# does build that one (agent-only, cached after the first).
$RepoRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$DefaultDebugExe = Join-Path $RepoRoot 'zig-out\bin\ghoztty.exe'  # T1993: this checkout's
$DefaultDebugAgent = Join-Path $RepoRoot 'zig-out\bin\ghoztty-agent.exe'
$StaleStamp = '20200101-t772old'
if ($Release) {
    if ($Exe -eq $DefaultDebugExe) { $Exe = Join-Path $RepoRoot 'zig-out-release\bin\ghoztty.exe' }
    if ($AgentExe -eq $DefaultDebugAgent) { $AgentExe = Join-Path $RepoRoot 'zig-out-release\bin\ghoztty-agent.exe' }
    if (-not (Test-Path $Exe) -or -not (Test-Path $AgentExe)) {
        $script:skipped++
        Write-Host "SKIP  -Release: no staging build at $(Split-Path $Exe). Build it with:"
        Write-Host '        zig build -Dapp-runtime=win32 -Doptimize=ReleaseFast -Dtarget=x86_64-windows-gnu -Dstrip=false --prefix zig-out-release'
        Write-Host ''
        # Never a green verdict over a run that measured nothing (T271).
        Write-TestVerdict -Pass 0 -Fail 0 -Skipped $script:skipped -Unit 'checks'
    }
}

# A release ghoztty.exe is GUI-subsystem: its stdout goes nowhere unless the
# `.com` twin runs it (T245). In the debug tree the .exe is already
# console-subsystem, so this resolves back to $Exe and nothing changes.
$CliExe = [System.IO.Path]::ChangeExtension($Exe, '.com')
if (-not (Test-Path $CliExe)) { $CliExe = $Exe }
# Write-Host, never the pipeline: a helper that asserts AND returns a value
# would otherwise hand its caller an array of @('  PASS ...', $realValue), and
# the caller's `.Pid` / `-eq` silently reads the wrong element. Start-App below
# does exactly that pairing.
function Assert($name, $cond) {
    if ($cond) { Write-Host "  PASS $name"; $script:passes++ }
    else { Write-Host "  FAIL $name" -ForegroundColor Red; $script:failures++ }
}
function Say($m) { Write-Host $m }
# A named absence, counted in the verdict. An arm whose INPUT cannot exist in
# this lineage says so here rather than quietly not running - the whole point of
# -Release is that what was never measured is visible.
function Skip($name, $why) {
    Write-Host "  SKIP $name - $why" -ForegroundColor Yellow
    $script:skipped++
}

# Arm I runs its agent from a COPY under this script's temp root, so its command
# line never mentions zig-out and the `*zig-out*` filter alone left it running
# after the script exited. A leftover agent owns the agent pipe name (which is
# NOT namespaced by GHOZTTY_PIPE_SUFFIX), so the NEXT run's app dials the corpse
# instead of spawning its own: measured 2026-08-03 as 33 failures on a re-run of
# a script that had just passed 85. Match the temp root too.
$script:TestProcRoot = Join-Path $env:TEMP 'ghoztty-agent-upgrade-'
# T199: Stop-TestProcs below is the deliberate teardown; this is the one that
# runs when the script does NOT reach it (a throw, an early exit, a failed
# assertion), which is when a leak actually happens. Same rule, one root.
. (Join-Path $PSScriptRoot 'lib\HarnessLeak.ps1')
Register-HarnessGhozttyRoot -Root $root | Out-Null
function Stop-TestProcs {
    # T351: deliberately NOT the shared Stop-RepoGhoztty, which matches on the
    # exact image NAME of $Exe and its sibling. This script also runs agents from
    # a per-run staging root under a renamed image, and both are invisible to an
    # exact-name filter - see the next paragraph.
    #
    # `ghoztty-agent%`, not `ghoztty-agent.exe`: arm M runs its agent from
    # `ghoztty-agent.exe.bak` (the image name a real delivery leaves the RUNNING
    # agent with), and Win32_Process.Name is the image name recorded at
    # creation - so an exact-name filter would walk straight past the one
    # process that arm is about and leak it into the next run.
    #
    # T2053: and matched by WHERE THE IMAGE LIVES, never by `*zig-out*` in the
    # command line. That filter killed every debug ghoztty on the box - the
    # other loop lane's app under test (D:\git\ghoztty-b\zig-out), every
    # parallel worker's mirror - and the victims read as `CRASHED 0xFFFFFFFF`
    # (Stop-Process's exit code) in whatever script they belonged to. The same
    # goes for the temp root: `ghoztty-agent-upgrade-*` also matched a second
    # run of this script under another pid.
    foreach ($n in @('ghoztty.exe', 'ghoztty-agent%')) {
        # cleanslate-exempt: LIKE, because the image under test is ghoztty-agent.exe.bak
        Get-CimInstance Win32_Process -Filter "Name LIKE '$n'" |
            Where-Object { Test-OwnRunProc $_ } |
            ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
    }
    Start-Sleep -Milliseconds 700
}
# The image directories this run launches from: this checkout's zig-out trees
# (zig-out, zig-out-release, zig-out-release-stale), the -Exe/-AgentExe/
# -StaleAgentExe directories when they were passed from elsewhere, and this
# run's own temp root. Each compared with a trailing separator, except the
# zig-out prefix, which is deliberately a stem inside this checkout only.
function Get-OwnTestProcPrefixes {
    $dirs = @("$root\")
    foreach ($p in @($Exe, $AgentExe, $StaleAgentExe)) {
        if ($p) { $dirs += ((Split-Path -Parent ([IO.Path]::GetFullPath($p))).TrimEnd('\') + '\') }
    }
    return @($dirs) + @((Join-Path $RepoRoot 'zig-out'))
}
function Test-OwnTestProc([string]$ImagePath) {
    if (-not $ImagePath) { return $false }
    foreach ($pre in (Get-OwnTestProcPrefixes)) {
        if ($ImagePath.StartsWith($pre, [StringComparison]::OrdinalIgnoreCase)) { return $true }
    }
    # An earlier run's root is still ours to sweep once the run that made it is
    # gone - the 2026-08-03 corpse holding the agent pipe (see above) came from
    # exactly that. A root whose run is still alive is a concurrent run's.
    $rx = '^' + [regex]::Escape($script:TestProcRoot) + '(\d+)\\'
    if ($ImagePath -match $rx) {
        return ($null -eq (Get-Process -Id ([int]$Matches[1]) -ErrorAction SilentlyContinue))
    }
    return $false
}
# T3259 (T691 tranche 3): Test-OwnTestProc answers "could this run have launched
# that image?", and for the zig-out trees the answer is yes for EVERY concurrent
# run of this checkout too - so the teardown killed their apps and agents. A
# process from a temp root is decided by the path alone (this run's root, or a
# dead run's). One from a shared tree is ours only when it says so: an agent or
# ConPTY holder whose command line names THIS run's lineage, or an app pid the
# test-desktop helpers recorded launching.
function Test-OwnRunProc($proc) {
    $img = [string]$proc.ExecutablePath
    if (-not (Test-OwnTestProc $img)) { return $false }
    if ($img.StartsWith($script:TestProcRoot, [StringComparison]::OrdinalIgnoreCase)) { return $true }
    if ([string]$proc.Name -like 'ghoztty-agent*') {
        $lineage = Get-GhozttyAgentLineage
        if (-not $lineage) { return $false }
        return (Test-GhozttyAgentLineageOwned -CommandLine ([string]$proc.CommandLine) -Instance $lineage)
    }
    # ASSIGN first: the helper returns `, @(...)`, and wrapping the CALL in @()
    # nests that array one level deeper, so -contains never matched and arm B's
    # app outlived its teardown (C1 onward: 'the GUI came up' red). Same trap
    # Stop-RepoGhoztty's kill loop documents.
    $ownPids = Get-GhozttyHarnessLaunchedPid
    if ($null -eq $ownPids) { return $false }
    return ($ownPids -contains [int]$proc.ProcessId)
}

# The agents belonging to THIS run (their command line names this run's state
# dir). Never the user's release agent, never another test's.
function Get-RunAgents($tmp) {
    # `--pty-host` children are the same binary (T904): one per holder-backed
    # session, spawned by the agent under test. They are NOT the session manager,
    # and every `Agent-Pid` comparison in this script means the manager - so a
    # holder answering "the agent pid" would make "same pid" and "new pid" both
    # arbitrary. Holders became the default in T909, which is when this filter
    # started earning its place.
    # `LIKE 'ghoztty-agent%'` for arm M, whose agent runs from
    # `ghoztty-agent.exe.bak` - see Stop-TestProcs.
    return , @(Get-CimInstance Win32_Process -Filter "Name LIKE 'ghoztty-agent%'" |
        Where-Object { $_.CommandLine -like "*$tmp*" -and $_.CommandLine -notmatch '--pty-host' })
}
function Agent-Pid($tmp) {
    $a = Get-RunAgents $tmp
    if ($a.Count -eq 0) { return 0 }
    return [int]$a[0].ProcessId
}
function Wait-AgentPid($tmp, $timeoutSec = $script:AgentSpawnBudgetSec, $notPid = 0) {
    $deadline = (Get-Date).AddSeconds($timeoutSec)
    while ((Get-Date) -lt $deadline) {
        $p = Agent-Pid $tmp
        if ($p -ne 0 -and $p -ne $notPid) { return $p }
        Start-Sleep -Milliseconds 400
    }
    return (Agent-Pid $tmp)
}

function Run-CliArgs($argv, $out, $timeoutSec = 15) {
    # persistence: on (default) unless a caller passes its own - section F launches with =false as its negative control.
    # $CliExe, not $Exe: in the release lineage the answer only comes back
    # through the `.com` twin (T245).
    $p = Start-Process -FilePath $CliExe -WindowStyle Hidden -PassThru `
        -ArgumentList $argv -RedirectStandardOutput $out -RedirectStandardError "$out.err"
    # Cache the handle BEFORE the process can exit. Touching `.Handle` after
    # exit is too late: PowerShell then reads back an EMPTY ExitCode, and every
    # caller that gates on `-eq 0` scores a working CLI as a failure. (That is
    # exactly how this script's first run reported "no panes" against a build
    # whose +list output was sitting complete in the file.)
    $null = $p.Handle
    if (-not $p.WaitForExit($timeoutSec * 1000)) {
        Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue
        return $null
    }
    $p.WaitForExit()
    return $p.ExitCode
}
function Out-Text($f) { if (Test-Path $f) { Get-Content $f -Raw } else { '' } }

function Get-List($tmp, $tag, $timeoutSec = 12) {
    # Judged on the OUTPUT, not the exit code: the answer is the JSON, and a
    # harness that discards a complete answer over a shell-plumbing detail is a
    # harness that fabricates failures.
    Run-CliArgs @('+list', '--json') "$tmp\list-$tag.json" $timeoutSec | Out-Null
    try { return (Out-Text "$tmp\list-$tag.json" | ConvertFrom-Json) } catch { return $null }
}
function Windows-Of($tree) {
    if ($null -eq $tree) { return , @() }
    if ($null -ne $tree.data) { return , @($tree.data.windows) }
    return , @($tree.windows)
}
function Leaves-Of($node) {
    if ($null -eq $node) { return @() }
    if ($node.type -eq 'leaf') { return @($node.terminal) }
    if ($node.type -eq 'split') { return @(Leaves-Of $node.left) + @(Leaves-Of $node.right) }
    return @()
}
function All-Leaves($tree) {
    $acc = @()
    foreach ($w in Windows-Of $tree) {
        foreach ($t in @($w.tabs)) { $acc += Leaves-Of $t.splits }
    }
    return , $acc
}
function Leaf-Count($tree) { return (All-Leaves $tree).Count }

# THE liveness oracle for a pane: type a unique marker and read it back.
function Test-PaneResponsive($tmp, $target, $tag, $timeoutSec = 25) {
    $marker = "T147x$($tag)x$(Get-Random -Maximum 999999)"
    Run-CliArgs @('+send-keys', "--target=$target", 'echo', 'Space', $marker, 'Enter') `
        "$tmp\keys-$tag.txt" 12 | Out-Null
    $deadline = (Get-Date).AddSeconds($timeoutSec)
    while ((Get-Date) -lt $deadline) {
        # Same rule as Get-List: the marker coming back IS the oracle, so the
        # read is never gated on an exit code.
        Run-CliArgs @('+read', "--name=$target", '--lines=300') "$tmp\read-$tag.txt" 12 | Out-Null
        $txt = (Out-Text "$tmp\read-$tag.txt") -replace "`0", '' -replace '\s', ''
        if ($txt -match [regex]::Escape($marker)) { return $true }
        Start-Sleep -Milliseconds 600
    }
    return $false
}

# The confirmation, on the test desktop. Class-filtered by the harness, so
# "found" already means it is a GhozttyConfirmDialog owned by this app.
function Find-Dialog($appPid) {
    return Get-TestWindow -ProcessId ([int]$appPid) -Class 'GhozttyConfirmDialog'
}
function Wait-Dialog($appPid, $timeoutSec = 30) {
    return Wait-TestWindow -ProcessId ([int]$appPid) -Class 'GhozttyConfirmDialog' `
        -TimeoutMs ($timeoutSec * 1000)
}
# Take "Update Now", verified. A blind Tab+Enter is NOT safe here: measured on
# box, the confirmation can come up with focus on a control that is neither
# button, and one Tab then lands on "Later" - so the run silently measures the
# DECLINE path while asserting things about the accept path. Tab until the
# focused control's own text says Update, then Enter.
function Confirm-Update($dlg) {
    for ($k = 0; $k -lt 4; $k++) {
        $f = Get-TestFocusedWindow -Window $dlg
        $t = if ($f -ne [IntPtr]::Zero) { Get-TestControlText -Control $f } else { '' }
        if ($t -like '*Update*') { break }
        Send-TestControlKey -Control $dlg -Key Tab | Out-Null
        [void](Wait-TestFocusedWindow -Window $dlg -Previous ([int64]$f) -TimeoutMs 1500)
    }
    $f = [IntPtr](Wait-TestFocusedWindow -Window $dlg)
    $t = if ($f -ne [IntPtr]::Zero) { Get-TestControlText -Control $f } else { '' }
    Assert "  (focus is on 'Update Now' before Enter)" ($t -like '*Update*')
    return (Send-TestControlKey -Control $dlg -Key Enter)
}

function Wait-NoDialog($appPid, $timeoutSec = 12) {
    $deadline = (Get-Date).AddSeconds($timeoutSec)
    while ((Get-Date) -lt $deadline) {
        if ((Find-Dialog $appPid) -eq [IntPtr]::Zero) { return $true }
        Start-Sleep -Milliseconds 400
    }
    return $false
}

# The app's decision log (T201). A DEBUG build is Console-subsystem, so std.log
# goes to STDERR and each arm's own capture file is the whole story - no offset
# bookkeeping across arms. A RELEASE build is GUI-subsystem and ALSO appends to
# %LOCALAPPDATA%\ghoztty\ghoztty.log, one file for the whole run; the stderr
# handle this harness hands it still receives the same lines, but the file is the
# sink the shipping build is designed around, so a release run reads BOTH and an
# arm sees only the tail past the length recorded at its launch. Opened with
# FileShare.ReadWrite because the app still holds it.
function Read-FileFrom($path, $offset = 0) {
    if (-not $path -or -not (Test-Path $path)) { return '' }
    try {
        $fs = [System.IO.File]::Open($path, 'Open', 'Read', 'ReadWrite')
        try {
            if ($fs.Length -le $offset) { return '' }
            $fs.Position = $offset
            $len = [int]($fs.Length - $offset)
            $buf = New-Object byte[] $len
            $n = $fs.Read($buf, 0, $len)
            return [System.Text.Encoding]::UTF8.GetString($buf, 0, $n)
        } finally { $fs.Dispose() }
    } catch { return '' }
}
# Release only: the shared log file, and the length each arm's launch saw.
$script:SharedLog = $null
$script:SharedLogOffsets = @{}
function Get-SharedLogLength {
    if (-not $script:SharedLog -or -not (Test-Path $script:SharedLog)) { return 0 }
    try { return [int64](Get-Item $script:SharedLog).Length } catch { return 0 }
}
function Read-AppLog($path) {
    $text = Read-FileFrom $path 0
    if ($script:SharedLog -and $path -and $script:SharedLogOffsets.ContainsKey($path)) {
        $text += Read-FileFrom $script:SharedLog $script:SharedLogOffsets[$path]
    }
    return $text
}
# Poll rather than read once: the line we want may not be flushed yet, and a
# bare read would turn a timing gap into a false failure.
function Wait-LogMatch($path, $pattern, $timeoutSec = 25) {
    $deadline = (Get-Date).AddSeconds($timeoutSec)
    while ((Get-Date) -lt $deadline) {
        if ((Read-AppLog $path) -match $pattern) { return $true }
        Start-Sleep -Milliseconds 400
    }
    return $false
}

# T3269 (T1518's shape, for every arm): the launch and the agent spawn are the
# slow stages on a loaded box, and neither is what any arm here tests. Under 16
# CPU burners on 2026-11-19 a 40s window wait and a 25s agent wait both ran out
# (H5, O2) and cascaded into 32 reds that were all one slow launch. Both waits
# return the moment their answer arrives, so the budgets cost a healthy box
# nothing; the asserts name the miss so a red says launch vs behaviour.
$LaunchBudgetSec = 120
$AgentSpawnBudgetSec = 90
function Launch-Miss($appPid) {
    if ($appPid -ne 0) { return '' }
    return " [MISS: $script:AppMiss]"
}
function Agent-Miss($appPid, $agentPid) {
    if ($agentPid -ne 0) { return '' }
    if ($appPid -eq 0) { return ' [MISS: the GUI never came up, so nothing spawned an agent - the launch miss above, not this one]' }
    if (@(Get-Process -Id $appPid -ErrorAction SilentlyContinue).Count -eq 0) {
        return " [MISS: the app (pid $appPid) exited before an agent for this run appeared]"
    }
    return " [MISS: the app (pid $appPid) is up and no agent for this run appeared in ${AgentSpawnBudgetSec}s - the spawn failed, not a slow launch]"
}

# Launch the GUI ON THE TEST DESKTOP and wait for its window. Sets
# $script:AppLog (this launch's captured stderr, which is also its stdout - the
# harness points both handles at one file) and $script:AppTop (the owner hwnd,
# needed for the modality assertions). Returns the pid, or 0.
function Start-App($tmp, $title, $extraArgs = @()) {
    $argv = @("--title=$title") + $extraArgs
    $script:AppLog = Join-Path $tmp "applog-$title.err.txt"
    $script:AppTop = [IntPtr]::Zero
    # Release: everything already in the shared log belongs to an EARLIER arm.
    if ($script:SharedLog) { $script:SharedLogOffsets[$script:AppLog] = (Get-SharedLogLength) }
    # persistence: on (default) - the agent under test only owns sessions when persistence is on.
    # -AllowReleaseBuild in the release lineage: the helper runs the same T1033
    # pre-flight on every launch, and this script's SUBJECT is that build. The
    # opt-in is checked, not trusted - the three isolating knobs are in place
    # above, and the bystander pair at the end is the proof they held.
    $app = Start-OnTestDesktop -Exe $Exe -Arguments $argv -StdErr $script:AppLog `
        -AllowReleaseBuild:$Release
    $script:AppMiss = ''
    $top = Wait-TestWindow -ProcessId $app.Pid -Class 'GhozttyWindow' -TimeoutMs ($LaunchBudgetSec * 1000)
    $script:AppTop = $top
    if ($top -eq [IntPtr]::Zero) {
        # T3269: say WHICH miss - a process that died is a crash at launch, one
        # still running with no window after the loaded-box budget is a launch
        # that never finished. Neither is the behaviour the arm is about.
        $tail = ((Read-AppLog $script:AppLog) -split "`n" | Where-Object { $_.Trim() } | Select-Object -Last 1)
        $script:AppMiss = if (@(Get-Process -Id $app.Pid -ErrorAction SilentlyContinue).Count -eq 0) {
            "the launch failed: '$title' (pid $($app.Pid)) exited before its window appeared; last log line: $tail"
        } else {
            "a slow launch, not the defect: '$title' (pid $($app.Pid)) is running but had no window after ${LaunchBudgetSec}s; last log line: $tail"
        }
        return 0
    }
    Assert "leak: '$title' has no window on the interactive desktop" `
        (-not (Test-TestDesktopLeak -ProcessId $app.Pid))
    return [int]$app.Pid
}
function Wait-Panes($tmp, $tag, $target, $timeoutSec = 40) {
    $deadline = (Get-Date).AddSeconds($timeoutSec)
    while ((Get-Date) -lt $deadline) {
        $tree = Get-List $tmp $tag 10
        if ((Leaf-Count $tree) -ge $target) { return $tree }
        Start-Sleep -Milliseconds 500
    }
    return (Get-List $tmp "$tag-last" 10)
}

# A stamp that is unambiguously NEWER than any real build, so the policy's
# never-downgrade rule can't quietly turn the test into a no-op.
$FAKE_NEW = '29991231-t147fake'

# --- T625: the What's New accessory on the restart dialog --------------------
# The accessory shows the AGENT-scoped notes this user has not seen yet, split
# on the same anchor the What's New window uses. Both halves of that split are
# arranged here from the REPO's own bundled notes rather than from literals, so
# the arm keeps measuring the accessory rather than a version string that fell
# out of date the next time a release landed.
$notesRoot = Join-Path (Split-Path -Parent (Split-Path -Parent $PSScriptRoot)) 'release-notes'
# T3171: the exe embeds the shared agent notes overlaid by release-notes\windows\agent.
$agentNoteVersions = @(@('agent', 'windows\agent') | ForEach-Object {
        Get-ChildItem -Path (Join-Path $notesRoot $_) -Filter '*.json' -ErrorAction SilentlyContinue } |
    ForEach-Object { $_.BaseName } | Sort-Object -Unique | ForEach-Object { [System.Version]$_ } | Sort-Object)
$notesCurrent = if ($agentNoteVersions.Count -gt 0) { $agentNoteVersions[-1].ToString() } else { $null }
$notesAnchor = if ($agentNoteVersions.Count -gt 1) { $agentNoteVersions[-2].ToString() } else { $null }
$savedNotesVersion = $env:GHOZTTY_WHATS_NEW_VERSION

# The build's own seen-version store, under this run's redirected LOCALAPPDATA
# (set below) - never the user's. The file name splits by lineage the same way
# the agent state dir does (`whats-new-seen[-debug]`).
function Set-SeenNotesVersion([string]$version) {
    $dir = Join-Path $env:LOCALAPPDATA 'ghoztty'
    if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    $name = if ($Release) { 'whats-new-seen' } else { 'whats-new-seen-debug' }
    [System.IO.File]::WriteAllText((Join-Path $dir $name), $version)
}

# T2053: the OTHER LANE's app, as far as a victim filter can tell - an image
# named ghoztty.exe in somebody else's zig-out, `zig-out` in its command line.
# A renamed ping, so it opens no window and dies on its own within 20 minutes
# if this run never reaches its own kill. Every Stop-TestProcs below must walk
# past it; P4 at the end says whether they did.
$otherLaneDir = Join-Path $env:TEMP "ghoztty-t2053-otherlane-$PID\zig-out\bin"
New-Item -ItemType Directory -Force $otherLaneDir | Out-Null
$otherLaneExe = Join-Path $otherLaneDir 'ghoztty.exe'
Copy-Item (Join-Path $env:SystemRoot 'System32\PING.EXE') $otherLaneExe -Force
# persistence: not applicable - a renamed ping wearing the image name, never ghoztty
# stderr: n/a - a copy of ping.exe wearing our name, not the app.
$otherLane = Start-Process -FilePath $otherLaneExe -ArgumentList '-n', '1200', '127.0.0.1' `
    -WindowStyle Hidden -PassThru
$null = $otherLane.Handle

Stop-TestProcs
New-Item -ItemType Directory -Force $root | Out-Null
$savedLocalAppData = $env:LOCALAPPDATA
$savedAgentBin = $env:GHOSTTY_LOCAL_AGENT_BIN
$savedOverride = $env:GHOZTTY_AGENT_BUNDLED_VERSION
$savedProto = $env:GHOZTTY_AGENT_PROTO_VERSION
$savedPipe = $env:GHOZTTY_PIPE_SUFFIX
# T1037: the three knobs that decide WHICH arm of the policy a stale agent lands
# on - whether it can replace itself at all, whether its sessions can be carried
# across when it does, and how long it waits before doing it.
$savedSuppress = $env:GHOSTTY_AGENT_SUPPRESS_CAPS
$savedHolder = $env:GHOZTTY_AGENT_PTY_HOLDER
$savedForce = $env:GHOZTTY_AGENT_HANDOFF_FORCE
$savedInterval = $env:GHOZTTY_AGENT_HANDOFF_INTERVAL_MS
$savedNoHandoff = $env:GHOZTTY_AGENT_NO_HANDOFF
$savedInstance = $env:GHOZTTY_AGENT_INSTANCE
$savedScheme = $env:GHOZTTY_URL_SCHEME
$savedSelfheal = $env:GHOZTTY_PATH_SELFHEAL
$savedOverdue = $env:GHOZTTY_AGENT_HANDOFF_OVERDUE_MS
$savedPace = $env:GHOZTTY_RESTORE_PACE_MS

# BYSTANDERS (T269/T772). What a -Release run must leave exactly as it found it:
# the agents it did not start - in the release lineage that is the USER'S own,
# holding their live panes - and the autostart Run values it did not write.
# Enumerated before the first launch and asserted at the end.
$RunKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'
# Only the long-lived DAEMONS that are not a dev build. A `--pty-host` child
# ends whenever its pane does (the user closing a tab mid-run is not this
# script touching anything), and a `zig-out` agent belongs to some harness -
# with two loop lanes, the other lane's run ends its own agents in the middle of
# ours. Both used to land in this set and fail P1 for things this script never
# did (T1069's validation run: two pids gone, neither ours).
function Get-BystanderAgentPids {
    return , @(Get-CimInstance Win32_Process -Filter "Name LIKE 'ghoztty-agent%'" |
        Where-Object {
            ([string]$_.CommandLine -notmatch '--pty-host') -and
            ([string]$_.ExecutablePath -notmatch '\\zig-out')
        } |
        ForEach-Object { [int]$_.ProcessId })
}
function Get-GhozttyRunValues {
    $props = (Get-ItemProperty $RunKey -ErrorAction SilentlyContinue)
    $map = @{}
    if ($props) {
        foreach ($p in $props.PSObject.Properties) {
            if ($p.Name -like 'GhozttyAgent*') { $map[$p.Name] = [string]$p.Value }
        }
    }
    return $map
}
$bystandersBefore = Get-BystanderAgentPids
$runValuesBefore = Get-GhozttyRunValues
if ($Release) { Say "bystander agents before: $($bystandersBefore -join ' ')" }

$tmp = Join-Path $root 'run'
# `local-agent` in the release lineage, `local-agent-debug` in the debug one -
# the same `build_config.is_debug` split the pipe name and the guard key use,
# plus the T167 instance suffix a release run sets below.
$env:LOCALAPPDATA = $tmp
$env:GHOSTTY_LOCAL_AGENT_BIN = $AgentExe
$env:GHOZTTY_AGENT_BUNDLED_VERSION = $null
# Holders ON is the shipping default (T909) and every arm below depends on
# knowing which it got, so it is stated rather than inherited: arm L turns them
# off to build its legacy session, and arms B-K are unaffected either way.
$env:GHOZTTY_AGENT_PTY_HOLDER = '1'
$env:GHOSTTY_AGENT_SUPPRESS_CAPS = $null
$env:GHOZTTY_AGENT_HANDOFF_FORCE = $null
$env:GHOZTTY_AGENT_HANDOFF_INTERVAL_MS = $null
$env:GHOZTTY_AGENT_NO_HANDOFF = $null
# Isolate the IPC endpoint unconditionally: every `+list` / `+read` /
# `+send-keys` below is an oracle, and an instance answering the shared pipe
# would answer them about somebody else's windows.
$env:GHOZTTY_PIPE_SUFFIX = "-agentupg$PID"

if ($Release) {
    # The other two thirds of the sandbox (T1158). A release build shares the
    # USER'S lineage - their agent's guard mutex, its pipe and its state dir - so
    # without GHOZTTY_AGENT_INSTANCE every session an arm opens would land in the
    # agent that owns their live panes, PINNED, where nothing reaps it. The
    # shared helper is what sets it (and arms the removal of the autostart Run
    # value the release app is then free to write), with this run's own root as
    # the LOCALAPPDATA sandbox, i.e. exactly where it already points.
    Set-GhozttyTestIsolation -Tag 'agentupg' -ReleaseSandbox -SandboxRoot $tmp |
        Out-Null
    # A release build registers HKCU\Software\Classes\ghoztty at launch, pointed
    # at its own exe - it would hand the user's `ghoztty://` links to a binary
    # under zig-out-release. A debug build registers `ghoztty-debug://` and never
    # collides, which is why the debug run has never needed either of these.
    $env:GHOZTTY_URL_SCHEME = '0'
    $env:GHOZTTY_PATH_SELFHEAL = '0'
    # The release log sink. Every arm reads only the tail past its own launch.
    $script:SharedLog = Join-Path $tmp 'ghoztty\ghoztty.log'
}

# `local-agent` in the release lineage, `local-agent-debug` in the debug one -
# the same `build_config.is_debug` split the pipe name and the guard key use -
# plus the T167 instance suffix, which is why this is derived AFTER the sandbox
# is set rather than spelled out. Arm C's pre-started agent publishes its
# port.json here, so a name read wrong shows up as an app that never finds it.
# T2005: the DEBUG run follows the ambient lineage too - a second loop lane's
# runner sets one, and the app then publishes into `local-agent-debug-<inst>`.
$stateDirName = Get-GhozttyAgentStateDirLeaf -Instance (Get-GhozttyAgentLineage) -ReleaseLineage:$Release
New-Item -ItemType Directory -Force (Join-Path $tmp "ghoztty\$stateDirName") | Out-Null

# T1033: this script launches the app itself (Start-Process, not the test
# desktop's helper), so it asks the pre-flight question the helper asks: are
# these bytes ours to drive, or the ones the user's installed Ghoztty owns?
# Here rather than at the top of the file so the `+version` it runs is itself
# inside the hermetic env above. -Allow in release mode is an opt-in that is
# CHECKED: it refuses unless all three isolating knobs above are set.
$buildMode = if ($Release) {
    Assert-GhozttyIsolatedBuild -Exe $Exe -Allow | Out-Null
    # Asked of the `.com` twin: a GUI-subsystem exe answers `+version` into a
    # console that is not there, so the mode would read as UNKNOWN - and an
    # unknown mode passes the release check below vacuously, which is the one
    # reading that must not be possible here.
    Get-GhozttyBuildMode -Exe $CliExe
} else {
    Assert-GhozttyIsolatedBuild -Exe $Exe
}
Say "build mode under test: $buildMode"

# --- staleness, for real (T772) ----------------------------------------------
# In the debug lineage a stale agent is one env var. In the release lineage
# there is no hook at all, so an OLDER AGENT BINARY has to exist: same tree, same
# ReleaseFast configuration, a different `-Dagent-version` stamp. It is built
# here rather than by a delivery script because nothing else in the tree wants
# one; the build is agent-only (about two minutes cold, seconds warm).
$script:StaleAgent = $null
if ($Release) {
    $script:StaleAgent = if ($StaleAgentExe) { $StaleAgentExe } else {
        Join-Path $RepoRoot 'zig-out-release-stale\bin\ghoztty-agent.exe'
    }
    if (-not (Test-Path $script:StaleAgent)) {
        if ($StaleAgentExe) {
            Say "  -StaleAgentExe does not exist: $StaleAgentExe"
            $script:StaleAgent = $null
        } else {
            Say "  building the stale agent twin (stamp $StaleStamp) - first run only ..."
            $cacheSaved = $env:ZIG_GLOBAL_CACHE_DIR
            if (-not $cacheSaved) { $env:ZIG_GLOBAL_CACHE_DIR = 'D:\zig-global-cache' }
            # The same configuration the staging tree is built with (the SKIP
            # text above prints it), so the twin differs from the bundled agent
            # in its STAMP and nothing else.
            & zig build agent -Dapp-runtime=win32 -Doptimize=ReleaseFast `
                -Dtarget=x86_64-windows-gnu -Dstrip=false `
                "-Dagent-version=$StaleStamp" --prefix (Join-Path $RepoRoot 'zig-out-release-stale') 2>&1 |
                ForEach-Object { "    $_" }
            $env:ZIG_GLOBAL_CACHE_DIR = $cacheSaved
            if (-not (Test-Path $script:StaleAgent)) { $script:StaleAgent = $null }
        }
    }
    if ($script:StaleAgent) { Say "  stale agent twin: $script:StaleAgent" }
}

# The agent pipe the app derives for THIS run's lineage - the name a spawn would
# have used, so a pre-started agent is indistinguishable from one the app
# started. (`\\.\pipe\ghoztty-agent[-debug][-<instance>]-<user>`.)
$script:RunAgentPipe = "\\.\pipe\ghoztty-agent-$($env:GHOZTTY_AGENT_INSTANCE)-$($env:USERNAME -replace '[\\/]', '_')"

# Release only: start the agent this arm wants ALREADY RUNNING, from the binary
# named, and wait until it actually answers. It publishes `port.json` in the
# app's own state dir, which is the app's find path (dial the recorded pipe), so
# nothing here is a test seam - it is the same file, with the same contents, that
# the app's own spawn would have written. Returns the pid, or 0.
#
# Why the arms pre-start an agent at all rather than letting the app spawn one:
# an upgrade arm needs a SPECIFIC build already serving before the app is
# launched - that is the whole premise it judges - and only the release lineage
# can arrange that by starting a binary, since the debug lineage flips a hook
# instead. So the pre-start stays.
#
# What used to ALSO make it necessary was a stall, and that stall is now fixed:
# a ReleaseFast agent did not answer its pipe for 15-30 seconds (measured
# 2026-09-15), against the app's `spawn_deadline_ms` of 2000ms, so a cold launch
# came up with "session-restore: no local agent". T1593 found it - the orphan
# holder sweep spent ten seconds per BUSY holder pipe inside `WaitNamedPipeW`,
# on the startup path, before the accept loop existed - and bounded the probe;
# the same binary now answers in tens of milliseconds. The wait below is
# therefore ordinary patience for a process start, not cover for a defect, and
# `test\win32\agent-first-answer.ps1` is what keeps it that way.
function Start-LineageAgent($tag, $bin) {
    if (-not $bin) { return 0 }
    $dir = Join-Path $tmp "ghoztty\$stateDirName"
    New-Item -ItemType Directory -Force $dir | Out-Null
    $port = Join-Path $dir 'port.json'
    Remove-Item $port -Force -ErrorAction SilentlyContinue
    $sess = Join-Path $dir 'sessions.json'
    # The redirections are load-bearing twice over: they capture the agent's own
    # banner next to the arm that started it, and they force Start-Process onto
    # CreateProcess rather than ShellExecute - arm M's agent runs from
    # `ghoztty-agent.exe.bak`, and ShellExecute refuses an extension it has no
    # association for ("the system cannot find all the information required").
    # persistence: this is the AGENT, not the app - it opens no window and
    # restores nothing; what it restores sessions FOR is the app the arm launches
    # next, which declares its own intent.
    $p = Start-Process -FilePath $bin -PassThru -WindowStyle Hidden `
        -ArgumentList "--listen-pipe=$script:RunAgentPipe", "--port-file=$port", `
        "--sessions-file=$sess", '--headless' `
        -RedirectStandardOutput "$tmp\agent-$tag.out.txt" -RedirectStandardError "$tmp\agent-$tag.err.txt"
    # Cache the handle BEFORE the child can exit, or a refused agent reads back
    # as a running one (the T351 ExitCode trap).
    $null = $p.Handle
    $deadline = (Get-Date).AddSeconds(120)
    $published = $false
    while ((Get-Date) -lt $deadline) {
        if ($p.HasExited) { return 0 }
        if (-not $published) {
            if (Test-Path $port) { $published = $true } else { Start-Sleep -Milliseconds 300; continue }
        }
        # Published is not ready: ASK it. `+sessions` dials the agent recorded in
        # port.json through the same client the app uses, so "it answered me" is
        # the same fact the app's own dial is about to establish.
        Run-CliArgs @('+sessions') "$tmp\agentprobe-$tag.txt" 30 | Out-Null
        $probe = (Out-Text "$tmp\agentprobe-$tag.txt") + (Out-Text "$tmp\agentprobe-$tag.txt.err")
        if ($probe -notmatch 'could not connect to the local agent') { return [int]$p.Id }
        Start-Sleep -Milliseconds 500
    }
    return 0
}

# What every arm below says instead of touching GHOZTTY_AGENT_BUNDLED_VERSION.
# Debug: flip the hook. Release: arrange the world - an older agent already
# running and answering, with the app's bundled path left pointing at the
# current binary.
function Set-StaleWorld($tag, $runningBin = $null) {
    if (-not $Release) {
        $env:GHOZTTY_AGENT_BUNDLED_VERSION = $FAKE_NEW
        return -1
    }
    if (-not $runningBin) { $runningBin = $script:StaleAgent }
    return (Start-LineageAgent $tag $runningBin)
}
# The other half: an agent that is CURRENT (arm B's negative control, and arm H's
# layout-building phase). In debug the app spawns it and the hook stays off.
function Set-CurrentWorld($tag = $null, $runningBin = $null) {
    if (-not $Release) {
        $env:GHOZTTY_AGENT_BUNDLED_VERSION = $null
        return -1
    }
    if (-not $tag) { return -1 }
    if (-not $runningBin) { $runningBin = $AgentExe }
    return (Start-LineageAgent $tag $runningBin)
}
# "This arm's world was actually arranged." In debug the hook cannot fail, so it
# is trivially true; in release it is the pre-started agent's pid, and a zero
# there means every assert after it would be measuring an app with no agent.
function Assert-StaleWorld($name, $agentPid) {
    Assert $name ($agentPid -ne 0)
}

Start-TestForegroundWatch
$td = New-TestDesktop -Interactive:$Interactive

try {

Assert "setup: ghoztty exe exists in zig-out" (Test-Path $Exe)
if ($Release) {
    # Positive control for the switch itself: a -Release run against a Debug
    # staging tree would exercise the -debug lineage and prove nothing about the
    # one the user is in. An unreadable mode fails this too - it is the same
    # claim either way, "this is measuring the release lineage".
    Assert "setup: -Release is measuring a release-lineage build (got '$buildMode')" `
        ($buildMode -and -not (Test-GhozttyIsolatedBuildMode -Mode $buildMode))
}
Assert "setup: agent exe exists in zig-out" (Test-Path $AgentExe)

# ============================================================================
Say "== A: premise - the agent reports a parseable build stamp"
# ============================================================================
$verOut = Join-Path $tmp 'version.txt'
$vp = Start-Process -FilePath $AgentExe -ArgumentList @('--version') -WindowStyle Hidden -PassThru `
    -RedirectStandardOutput $verOut -RedirectStandardError "$verOut.err"
$null = $vp.Handle
$vp.WaitForExit()
$verText = (Out-Text $verOut).Trim()
Say "    --version => '$verText'"
Assert "A1 --version exits 0" ($vp.ExitCode -eq 0)
Assert "A2 --version prints 'ghoztty-agent <stamp>'" ($verText -match '^ghoztty-agent\s+\S+$')
$stamp = ($verText -split '\s+')[-1]
Assert "A3 the stamp is non-empty" ($stamp.Length -gt 0)
# The date prefix is what the never-downgrade rule orders on; a build with no
# date ('dev') still works, but say so out loud rather than silently.
if ($stamp -notmatch '^\d{8}-') { Say "    NOTE: stamp '$stamp' has no YYYYMMDD prefix (dev build)" }

if ($Release) {
    # A4-A6 are the release run's OWN premise, and it is a stronger one: every
    # stale arm below rests on two real binaries disagreeing, so the
    # disagreement is measured here rather than assumed. Without this, a stale
    # twin accidentally built from the same stamp would make arms C/E/H/L/M pass
    # as "current" arms while claiming to be stale ones.
    Assert "A4 a stale agent twin exists to be older than the bundled one" ($null -ne $script:StaleAgent)
    if ($script:StaleAgent) {
        $sverOut = Join-Path $tmp 'version-stale.txt'
        # persistence: a `--version` probe - it prints a line and exits, opening
        # no window and touching no session.
        $svp = Start-Process -FilePath $script:StaleAgent -ArgumentList @('--version') -WindowStyle Hidden `
            -PassThru -RedirectStandardOutput $sverOut -RedirectStandardError "$sverOut.err"
        $null = $svp.Handle
        $svp.WaitForExit()
        $staleText = (Out-Text $sverOut).Trim()
        $staleStampRead = ($staleText -split '\s+')[-1]
        Say "    stale twin --version => '$staleText'"
        Assert "A5 the stale twin prints its own stamp" ($staleText -match '^ghoztty-agent\s+\S+$')
        # The never-downgrade rule orders on the date prefix, so "older" has to
        # be true in exactly that sense.
        Assert "A6 the stale twin really is OLDER than the bundled build ($staleStampRead < $stamp)" `
            ($staleStampRead -ne $stamp -and ($staleStampRead -split '-')[0] -lt ($stamp -split '-')[0])
    }
}

if (-not $PacedOnly) {  # ================= arms B-L, skipped by -PacedOnly ===
# ============================================================================
Say "== B: negative control - a CURRENT agent is never touched"
# ============================================================================
# Release: the CURRENT agent is started here and given time to answer, for the
# reason Start-LineageAgent's header gives. Debug: the app spawns its own.
$currentB = Set-CurrentWorld 'b'
Assert-StaleWorld "B0 a current agent is already running for the app to find" $currentB
$appPidB = Start-App $tmp 't147-current'
$logB = $script:AppLog
Assert "B1 the GUI came up$(Launch-Miss $appPidB)" ($appPidB -ne 0)
$treeB = Wait-Panes $tmp 'b0' 1
Assert "B2 it has a pane" ((Leaf-Count $treeB) -ge 1)
$agentB = Wait-AgentPid $tmp
Assert "B3 an agent is running for this run$(Agent-Miss $appPidB $agentB)" ($agentB -ne 0)
# The launch check has already run by the time +list answers; give it room
# anyway, then assert nothing happened.
Start-Sleep -Seconds 6
Assert "B4 no confirmation dialog for a current agent" ((Find-Dialog $appPidB) -eq [IntPtr]::Zero)
Assert "B5 the agent was NOT restarted (same pid)" ((Agent-Pid $tmp) -eq $agentB)
$leafB = (All-Leaves (Get-List $tmp 'b1' 10))[0]
Assert "B6 the pane still works" (Test-PaneResponsive $tmp $leafB.id 'b')
# T201: "nothing happened" must be SAID, not inferred from an absence. Before
# this, the .none arm logged nothing at all, so a current agent and a check that
# never ran produced identical logs.
Assert "B7 the no-op decision is logged with its reason" `
    (Wait-LogMatch $logB 'agent upgrade check: no action, running agent is the bundled build' 20)
# T1068: a current agent has nothing waiting, so the menu grows no row for it.
Assert "B8 no waiting-update row for a current agent" `
    ((Read-AppLog $logB) -notmatch 'agent update affordance: shown')
Stop-TestProcs

# ============================================================================
Say "== C: stale LEGACY agent + a live session => the app leaves it strictly alone"
# ============================================================================
# THE T1056 contract assert. The agent is stale, it cannot replace itself (a
# pre-T907 generation), and it owns a live session - the exact state that used to
# put a modal on screen offering to end that session for a binary refresh. The
# app must now do nothing at all: the running agent is protocol-compatible by the
# fact that we are talking to it, so the newer build costs the user nothing until
# the next quiet moment (arm E) and everything to adopt right now.
#
# Measured as three separate facts, because each of them failed differently in
# the field: no dialog (the user is not asked), the same agent pid (nothing was
# restarted behind the ask), and a responsive pane (the session survived).
#
# T1037: the agent for arms C-I is made a pre-T907 one at the source. Suppressing
# the capability in its HELLO is the whole difference between the two
# generations, and it is what a box that has not yet taken the agent-side update
# actually advertises. Set here and left set through arm K; the new arms at the
# end clear it. The agent reads it once at startup, so it must be in place BEFORE
# the app spawns one - which is why Stop-TestProcs at the end of B matters.
$env:GHOSTTY_AGENT_SUPPRESS_CAPS = 'agent_handoff'
# In release the stale agent is started HERE, from the older binary, and the app
# below finds it through the port.json it publishes - running != bundled with no
# hook in sight. In debug this is the one env var.
$staleC = Set-StaleWorld 'c'
Assert-StaleWorld "C0 a genuinely older agent is already running for the app to find" $staleC
$appPidC = Start-App $tmp 't147-stale-decline'
$logC = $script:AppLog
$topC = $script:AppTop
Assert "C1 the GUI came up$(Launch-Miss $appPidC)" ($appPidC -ne 0)
$agentC = Wait-AgentPid $tmp
Assert "C2 an agent is running for this run$(Agent-Miss $appPidC $agentC)" ($agentC -ne 0)

# The decision has to be logged even though nothing happens - in fact
# ESPECIALLY because nothing happens. This arm's whole outcome is an absence, and
# an absence is indistinguishable from a check that never ran unless the check
# says what it decided (T201). The clause also has to be THIS arm's: a
# leave-alone that silently became "current" or "bundled unknown" would pass
# every other assert here while measuring nothing.
Assert "C3 the decision is logged as a deliberate leave-alone" `
    (Wait-LogMatch $logC 'agent upgrade check: stale with live sessions, but protocol-compatible; leaving it alone' 25)
# T1037: and that the agent under test really is the generation with the most to
# lose - a pre-T907 one, which cannot replace itself. Without this, the day the
# seam stops working this arm silently becomes a re-test of arm M.
Assert "C4 the agent under test really is the legacy generation" `
    (Wait-LogMatch $logC 'agent upgrade check: stale with live sessions.*handoff-capable=false' 25)

# THE contract assert, in three parts. Give the app the same wall-clock it used
# to need to raise the dialog before concluding there is none.
$dlgC = Wait-Dialog $appPidC 25
if ($NegativeControl) {
    Say 'NEGATIVE CONTROL: asserting the stale agent DID raise a confirmation - this run MUST fail'
    Assert "C5 a confirmation was raised for a stale-but-compatible agent (inverted)" ($dlgC -ne [IntPtr]::Zero)
} else {
    Assert "C5 NO confirmation was raised (a build gap is not the user's problem)" `
        ($dlgC -eq [IntPtr]::Zero)
}
Assert "C6 the owner window was never disabled by a modal" `
    (($topC -ne [IntPtr]::Zero) -and (Test-TestWindowEnabled -Window $topC))
Assert "C7 the agent is still running, untouched (same pid)" ((Agent-Pid $tmp) -eq $agentC)
# "Left alone" means left alone: `agent restart: begin` is the first line of the
# destructive path (H/J), so its absence is the checkable form of "the app
# touched nothing".
Assert "C8 the app attempted no destructive restart of its own" `
    ((Read-AppLog $logC) -notmatch 'agent restart: begin')
$treeC = Wait-Panes $tmp 'c0' 1
$leafC = (All-Leaves $treeC)[0]
Assert "C9 the live pane is still responsive" (Test-PaneResponsive $tmp $leafC.id 'c')
# T1068: leaving it alone is silent, but no longer invisible - the window menu
# grows a quiet "Background Update Ready..." row (never a dialog: C5 above).
Assert "C10 the waiting update is surfaced as a menu row (when_idle)" `
    (Wait-LogMatch $logC 'agent update affordance: shown \(when_idle\)' 10)
Stop-TestProcs

# ============================================================================
Say "== E: the adoption promise - the agent refreshes SILENTLY once it goes idle"
# ============================================================================
# This is the other half of arm C, and the reason C costs the user nothing:
# leaving a stale agent alone is only acceptable if it is genuinely adopted at
# the next quiet moment. Here that moment is made to arrive - the last window
# closes, the agent goes idle, and the refresh happens with no UI at all.
# Arm C's stale world died with its processes; this arm needs its own. (In
# debug the hook set in C is still in force and this is a no-op.)
$staleE = Set-StaleWorld 'e'
Assert-StaleWorld "E0 a genuinely older agent is already running for the app to find" $staleE
$appPidE = Start-App $tmp 't147-idle'
$logE = $script:AppLog
Assert "E1 the GUI came up$(Launch-Miss $appPidE)" ($appPidE -ne 0)
$agentE = Wait-AgentPid $tmp
Assert "E2 an agent is running for this run$(Agent-Miss $appPidE $agentE)" ($agentE -ne 0)
Assert "E3 the stale agent was left alone while its session was live" `
    (Wait-LogMatch $logE 'agent upgrade check: stale with live sessions, but protocol-compatible' 25)
Assert "E4 the live agent was not restarted (same pid)" ((Agent-Pid $tmp) -eq $agentE)
$treeE = Wait-Panes $tmp 'e0' 1
$winE = (Windows-Of $treeE)[0]
# Close the only window: its session ENDS (user close intent), so the agent goes
# idle - the moment the deferral promised. Targeted by the registered NAME, not
# the numeric window id: `+close --target=<id>` is a silent no-op, and a close
# that never happened would make the rest of this section vacuous.
Run-CliArgs @('+close', "--target=$($winE.target)") "$tmp\close-e.txt" 15 | Out-Null
$closed = $false
$deadline = (Get-Date).AddSeconds(20)
while ((Get-Date) -lt $deadline) {
    if ((Leaf-Count (Get-List $tmp 'e1' 10)) -eq 0) { $closed = $true; break }
    Start-Sleep -Milliseconds 500
}
Assert "E5 the window actually closed (the agent is now idle)" $closed
$agentE2 = Wait-AgentPid $tmp ([Math]::Max(40, $AgentSpawnBudgetSec)) $agentE
Assert "E6 the idle agent was refreshed without ever asking (new pid)" ($agentE2 -ne 0 -and $agentE2 -ne $agentE)
Assert "E7 no dialog was shown anywhere in this arm" ((Find-Dialog $appPidE) -eq [IntPtr]::Zero)
# The silent arm is the one most in need of a log line: it restarts the agent
# with no UI at all, so the log is the ONLY record that it happened.
Assert "E8 the silent idle refresh is logged with its reason" `
    (Wait-LogMatch $logE 'agent upgrade check: stale and idle, refreshing now' 20)
# T1068: the row goes up while the session is live and comes down with the
# refresh, so the menu never offers an update that has already happened.
Assert "E9 the waiting-update row was shown while the session was live" `
    (Wait-LogMatch $logE 'agent update affordance: shown \(when_idle\)' 5)
Assert "E10 ... and retired once the idle refresh installed it" `
    (Wait-LogMatch $logE 'agent update affordance: cleared' 20)
Stop-TestProcs

# ============================================================================
Say "== F: negative control - session-persistence=off never runs the check"
# ============================================================================
$appPidF = Start-App $tmp 't147-nopersist' @('--session-persistence=false')
$logF = $script:AppLog
Assert "F1 the GUI came up$(Launch-Miss $appPidF)" ($appPidF -ne 0)
Wait-Panes $tmp 'f0' 1 | Out-Null
Start-Sleep -Seconds 6
Assert "F2 no dialog with persistence off" ((Find-Dialog $appPidF) -eq [IntPtr]::Zero)
Assert "F3 no agent was spawned at all" ((Agent-Pid $tmp) -eq 0)
# The other half of B7: now that a decision always logs, "the check never ran"
# is a checkable claim rather than the default silence.
Assert "F4 no decision line at all with persistence off" `
    ((Read-AppLog $logF) -notmatch 'agent upgrade check:')
Stop-TestProcs

# ============================================================================
Say "== H: T1056 - the user's shape: RESTORED windows, several BUSY sessions, a stale agent"
# ============================================================================
# Arm C passes with ONE freshly-created window holding ONE idle pane. What the
# user actually hits - and what cost 95 sessions on Mac's 1.33.0 update - is
# different in three ways, all of which this arm reproduces:
#
#   * the app RESTORED its windows from the manifest, so every pane is an
#     ATTACH to a session the agent already owned rather than a fresh spawn;
#   * there is more than one window and more than one session; and
#   * the sessions are STREAMING - real work in flight, the thing the user
#     would actually mourn.
#
# The oracle is that ALL of it survives the app noticing a stale agent: no
# dialog, no restart, three panes still answering. Before T1056 this arm asked
# the user to end all three for a binary refresh, and the accepted path is what
# T229 was filed for - so the destructive machinery those asserts covered now
# lives in arm J, which still reaches it through the skew.
if ($Release -and $script:StaleAgent) {
    # The release shape of this arm is the most faithful one in the script: the
    # BUILDING app ships the old agent (bundled == running, so it decides
    # "current" and does nothing), and the RESTORING app below ships the new one.
    # That is an app update landing on a box whose agent is still the previous
    # build, with every session already on it - the state the user is in, and the
    # one that cost 95 sessions on Mac.
    $env:GHOSTTY_LOCAL_AGENT_BIN = $script:StaleAgent
    $staleH = Set-StaleWorld 'h' $script:StaleAgent
    Assert-StaleWorld "H0 the old agent is running and answering before the layout is built" $staleH
} else {
    Set-CurrentWorld | Out-Null
}
$appPidH1 = Start-App $tmp 't229-build'
Assert "H1 the layout GUI came up$(Launch-Miss $appPidH1)" ($appPidH1 -ne 0)
Wait-Panes $tmp 'h0' 1 | Out-Null
Run-CliArgs @('+new-window', '--target=t229w2') "$tmp\h-nw.txt" 20 | Out-Null
Wait-Panes $tmp 'h1' 2 | Out-Null
Run-CliArgs @('+split', '--target=t229w2', '--name=t229p2', '--direction=down') "$tmp\h-sp.txt" 20 | Out-Null
$treeH = Wait-Panes $tmp 'h2' 3
Assert "H2 three panes across two windows" `
    (((Leaf-Count $treeH) -ge 3) -and ((Windows-Of $treeH).Count -ge 2))
foreach ($lf in (All-Leaves $treeH)) {
    Run-CliArgs @('+send-keys', "--target=$($lf.id)", 'for /l %i in (1,1,2000000) do @echo t229-noise %i', 'Enter') `
        "$tmp\h-busy-$($lf.id).txt" 15 | Out-Null
}
Start-Sleep -Seconds 5
$agentH = Wait-AgentPid $tmp
Assert "H3 an agent is running for this run$(Agent-Miss $appPidH1 $agentH)" ($agentH -ne 0)
# Let the debounced session-layout manifest settle, then kill ONLY the app: the
# agent keeps every session, which is what makes the relaunch a RESTORE.
Start-Sleep -Seconds 4
Stop-Process -Id $appPidH1 -Force -ErrorAction SilentlyContinue
Start-Sleep -Seconds 2
Assert "H4 killing the app left the agent (and its sessions) alive" ((Agent-Pid $tmp) -eq $agentH)

if ($Release) {
    # The app update: same agent still running, a NEWER binary beside the app.
    $env:GHOSTTY_LOCAL_AGENT_BIN = $AgentExe
    # The premise of the release shape, stated: the agent still running was
    # spawned from the OLD binary and the app is now pointed at the new one.
    # (That the app AGREES it is stale is H7, which is the arm's own oracle.)
    Assert "H4b the app now ships a different agent binary than the one running" `
        (($null -ne $script:StaleAgent) -and ($script:StaleAgent -ne $AgentExe) -and ((Agent-Pid $tmp) -ne 0))
} else {
    $env:GHOZTTY_AGENT_BUNDLED_VERSION = $FAKE_NEW
}
$appPidH2 = Start-App $tmp 't229-restore'
$logH = $script:AppLog
Assert "H5 the restoring GUI came up$(Launch-Miss $appPidH2)" ($appPidH2 -ne 0)
Assert "H6 the restored layout came back" ((Leaf-Count (Wait-Panes $tmp 'h3' 3 60)) -ge 3)
Assert "H7 the restoring app found the stale agent and said so" `
    (Wait-LogMatch $logH 'agent upgrade check: stale with live sessions, but protocol-compatible' 40)
Assert "H8 ... reporting the generation that cannot replace itself" `
    (Wait-LogMatch $logH 'agent upgrade check: stale with live sessions.*handoff-capable=false' 40)
# THE assert this arm exists for, in the shape the user reported it. Same wait
# the dialog needed when this arm still raised one.
$dlgH = Wait-Dialog $appPidH2 25
if ($NegativeControl) {
    Say 'NEGATIVE CONTROL: asserting the restored busy layout WAS offered up for a restart - this run MUST fail'
    Assert "H9 a confirmation was raised over the restored busy sessions (inverted)" ($dlgH -ne [IntPtr]::Zero)
} else {
    Assert "H9 NO confirmation was raised over the restored busy sessions" ($dlgH -eq [IntPtr]::Zero)
}
Assert "H10 the agent that owns all three sessions was never restarted" ((Agent-Pid $tmp) -eq $agentH)
Assert "H11 the app attempted no destructive restart of its own" `
    ((Read-AppLog $logH) -notmatch 'agent restart: begin')
Assert "H12 the app is still running" `
    (@(Get-Process -Id $appPidH2 -ErrorAction SilentlyContinue).Count -eq 1)
# The user-visible half: the busy sessions are still THERE, on the agent nobody
# touched. Retried per pane because these are streaming and a single write can
# land in a repaint - what has to survive is the pane, not one keystroke.
$aliveH = 0
foreach ($lf in (All-Leaves (Get-List $tmp 'h4' 15))) {
    for ($i = 1; $i -le 3; $i++) {
        if (Test-PaneResponsive $tmp $lf.id "h$($lf.id)-$i" 20) { $aliveH++; break }
    }
}
Assert "H13 all three busy sessions survived (they were never at risk)" ($aliveH -ge 3)
Stop-TestProcs

# =============================== THE SKEW FAMILY ============================
# Arms I, J, K and N are one family: each one needs the running agent to
# disagree with this app about the PROTOCOL, and that disagreement cannot be
# produced from a single tree - both ends compile the same
# `protocol.proto_version`. The only way in is the agent-side
# `GHOZTTY_AGENT_PROTO_VERSION` hook, which is debug-only on purpose (a stray env
# var must not be able to cut a user's app off from its own sessions), so a
# release-lineage run has no way to reach any of them. They SKIP with that
# reason and are counted in the verdict rather than silently not running (T772).
if ($Release) {
    $skewWhy = 'the protocol-skew input (GHOZTTY_AGENT_PROTO_VERSION) is a debug-only agent hook; a skew cannot be built from one release tree'
    Skip 'I (a refresh that cannot re-dial)' $skewWhy
    Skip 'J (the mandatory-update path + the What''s New accessory)' $skewWhy
    Skip 'K (a newer agent is never downgraded)' $skewWhy
    Skip 'N (no accessory when there is nothing new)' $skewWhy
} else {

# ============================================================================
Say "== I: negative control - a refresh that CANNOT re-dial says so"
# ============================================================================
# The failure mode T229 is named for: consent to a destructive act, then
# nothing. `reconnectForRecovery() orelse return` was the one exit in the whole
# chain that logged nothing at all - on the path where the agent every pane was
# riding has just been terminated. Here the re-dial is made impossible (the
# agent binary is gone, so find-or-spawn cannot succeed) and the requirement is
# that the app SAYS so and STAYS UP, rather than vanishing.
#
# Driven through the SKEW, because since T1056 that is the only trigger left
# that restarts an agent on purpose - a stale build is left alone (arms C/H).
# The skew input is the agent-side proto hook, which the agent reads at startup
# and which is independent of whether its binary is still on disk afterwards.
#
# The break has to be arranged BEFORE the app starts: a process gets a SNAPSHOT
# of the environment at CreateProcess time, so changing GHOSTTY_LOCAL_AGENT_BIN
# in this harness afterwards is invisible to it (measured - the first cut of
# this arm did exactly that and the re-dial happily succeeded). So point the app
# at a COPY, then move the copy out from under it once the dialog is up. A
# running .exe cannot be deleted on Windows, but it CAN be renamed.
# Keep the copy's FILE NAME - Win32_Process.Name is the image name recorded at
# creation, and every agent-pid helper in this script filters on
# 'ghoztty-agent*'. A copy called anything else is invisible to them.
$agentCopyDir = Join-Path $tmp 'agentcopy'
New-Item -ItemType Directory -Force $agentCopyDir | Out-Null
$agentCopy = Join-Path $agentCopyDir 'ghoztty-agent.exe'
Copy-Item $AgentExe $agentCopy -Force
$env:GHOSTTY_LOCAL_AGENT_BIN = $agentCopy
$env:GHOZTTY_AGENT_BUNDLED_VERSION = $null
$env:GHOZTTY_AGENT_PROTO_VERSION = '0'
$appPidI = Start-App $tmp 't229-nodial'
$logI = $script:AppLog
Assert "I1 the GUI came up$(Launch-Miss $appPidI)" ($appPidI -ne 0)
$agentI = Wait-AgentPid $tmp
Assert "I2 an agent is running for this run$(Agent-Miss $appPidI $agentI)" ($agentI -ne 0)
$dlgI = Wait-Dialog $appPidI 60
Assert "I3 the skew confirmation appeared" ($dlgI -ne [IntPtr]::Zero)
# Break the spawn between the ask and the answer. Rename, not delete: the copy
# is the running agent's own image.
Rename-Item $agentCopy (Join-Path $agentCopyDir 'ghoztty-agent.bak') -Force -ErrorAction SilentlyContinue
Assert "I3b the agent binary really is gone from the path the app holds" `
    (-not (Test-Path $agentCopy))
if ($dlgI -ne [IntPtr]::Zero) { Confirm-Update $dlgI }
# Not Wait-NoDialog: the FAILURE dialog (I7) is itself a GhozttyConfirmDialog,
# so "no dialog" is never true here and would score a working fix as broken.
Assert "I4 the confirmation was answered with 'Update Now'" `
    (Wait-LogMatch $logI 'user confirmed destructive agent restart to clear a protocol skew' 25)
Assert "I5 the app is STILL RUNNING after a failed refresh" `
    (@(Get-Process -Id $appPidI -ErrorAction SilentlyContinue).Count -eq 1)
Assert "I6 the failed re-dial is logged as an ABORT, not silence" `
    (Wait-LogMatch $logI 'in-place recovery ABORTED: no local agent could be re-dialed' 40)
Assert "I7 the user is TOLD, in the same modal channel that asked for consent" `
    ((Wait-LogMatch $logI 'agent refresh failed; telling the user' 30) -and `
     ((Wait-TestWindow -ProcessId $appPidI -Class 'GhozttyConfirmDialog' -TimeoutMs 20000) -ne [IntPtr]::Zero))
$env:GHOZTTY_AGENT_PROTO_VERSION = $null
$env:GHOSTTY_LOCAL_AGENT_BIN = $AgentExe
Stop-TestProcs

# ============================================================================
Say "== J: T125 - a PROTOCOL SKEW takes the mandatory-update path"
# ============================================================================
# Arms B-I all measure the T147 question: "is the running agent an older
# BUILD?", which needs a working connection to ask. This arm is the case T147
# deliberately did not cover: the handshake itself fails, so there is NO
# connection to judge, and until T125 the app just gave up - no dialog, no
# explanation, session persistence quietly off for the rest of the run.
#
# The skew INPUT is GHOZTTY_AGENT_PROTO_VERSION, a debug-only hook on the AGENT
# (mirroring GHOZTTY_AGENT_BUNDLED_VERSION on the app) - both ends compile the
# same protocol.proto_version constant, so a skew cannot otherwise be produced
# from one tree. The agent inherits this harness's environment when the app
# spawns it, so setting it here is what makes the spawned agent disagree.
# proto_version is 1, so 0 is an agent from the past.
$env:GHOZTTY_AGENT_BUNDLED_VERSION = $null
$env:GHOZTTY_AGENT_PROTO_VERSION = '0'
# T625: the What's New ACCESSORY hangs off this dialog, so this arm is also
# where it is measured. It only has something to show when the bundled AGENT
# notes contain a release this user has not seen, which is a state the harness
# has to arrange: seed the debug anchor store one release below the newest
# bundled agent notes, and tell the build to call itself that newest version.
# (A dev build's own version comes from the branch's git description and sits
# below every bundled file, so without the override the cap correctly drops
# them all and the accessory would be absent for a reason that has nothing to
# do with the code under test.)
Set-SeenNotesVersion $notesAnchor
$env:GHOZTTY_WHATS_NEW_VERSION = $notesCurrent
$appPidJ = Start-App $tmp 't125-skew-old'
$logJ = $script:AppLog
$topJ = $script:AppTop
Assert "J1 the GUI came up$(Launch-Miss $appPidJ)" ($appPidJ -ne 0)
$agentJ = Wait-AgentPid $tmp
Assert "J2 the skewed agent is running$(Agent-Miss $appPidJ $agentJ)" ($agentJ -ne 0)
$dlgJ = Wait-Dialog $appPidJ 60
Assert "J3 the skew raised the mandatory confirmation (it used to raise nothing)" `
    ($dlgJ -ne [IntPtr]::Zero)
if ($dlgJ -ne [IntPtr]::Zero) {
    Assert "J4 it is the SAME dialog the staleness path uses" `
        ((Get-TestWindowText -Window $dlgJ) -like '*background terminal process*')
    Assert "J5 the owner is disabled while it is up (mandatory, not advisory)" `
        (($topJ -ne [IntPtr]::Zero) -and (-not (Test-TestWindowEnabled -Window $topJ)))
    # --- T625: the What's New accessory ------------------------------------
    # The dialog names the COST ("this closes your sessions"). Mac hangs the
    # release notes off the same alert so the answer can be an informed one;
    # until T625 the win32 dialog offered the cost and nothing else.
    $notesJ = Get-TestChildWindow -Window $dlgJ -Class 'GhozttyWhatsNewNotes'
    Assert "J5a the restart dialog carries the What's new accessory" `
        ($notesJ -ne [IntPtr]::Zero)
    if ($notesJ -ne [IntPtr]::Zero) {
        # The control publishes the model it is showing as its window text, so
        # the notes can be asserted to be the RIGHT ones without photographing
        # them.
        $modelJ = Get-TestWindowText -Window $notesJ
        Say "    accessory model: $modelJ"
        Assert "J5b it is showing the release the user has not seen yet" `
            ($modelJ -match 'releases=([1-9]\d*) ' )
        Assert "J5c it is showing that release's actual notes, not an empty band" `
            ($modelJ -match 'notes=([1-9]\d*) ')
        # A fixed band: the notes scroll inside it, so a release with twelve
        # bullets and one with two produce the same dialog and the buttons the
        # user is reaching for never move.
        $rectJ = @(Get-TestChildWindows -Window $dlgJ -Class 'GhozttyWhatsNewNotes')[0]
        Assert "J5d the band is a real region, not a sliver" `
            ($rectJ.Height -ge 150 -and $rectJ.Width -ge 300)
        # And the accessory sits ABOVE the buttons rather than over them: the
        # OK button is still findable and enabled with the notes in place.
        $okJ = Get-TestChildWindow -Window $dlgJ -Class 'Button'
        Assert "J5e the buttons are still there with the notes in place" `
            (($okJ -ne [IntPtr]::Zero) -and (Test-TestWindowEnabled -Window $okJ))
    }
}
# Same contract as C5: consent comes BEFORE the destruction.
Assert "J6 nothing was killed while the dialog was up" ((Agent-Pid $tmp) -eq $agentJ)
Assert "J7 the decision is logged with its reason, while the dialog is still up" `
    (Wait-LogMatch $logJ 'agent upgrade check: protocol skew, running agent speaks an OLDER protocol' 25)
Assert "J8 the pending modal announces itself before it blocks" `
    (Wait-LogMatch $logJ 'showing mandatory protocol-skew confirmation.*waiting for the user' 25)
# Answering it must actually cure the skew. The replacement agent inherits the
# APP's environment, not this harness's - and the app was launched with the
# override set - so clear it first, exactly as a real upgrade would leave a
# binary that speaks the current protocol.
$env:GHOZTTY_AGENT_PROTO_VERSION = $null
if ($dlgJ -ne [IntPtr]::Zero) { Say "    Update Now => $(Confirm-Update $dlgJ)" }
Assert "J9 the confirmation was answered with 'Update Now'" `
    (Wait-LogMatch $logJ 'user confirmed destructive agent restart to clear a protocol skew' 25)
$agentJ2 = Wait-AgentPid $tmp ([Math]::Max(40, $AgentSpawnBudgetSec)) $agentJ
Assert "J10 the skewed agent was REPLACED (new pid)" ($agentJ2 -ne 0 -and $agentJ2 -ne $agentJ)
Assert "J11 the app survived the restart it promised to survive" `
    (@(Get-Process -Id $appPidJ -ErrorAction SilentlyContinue).Count -eq 1)
# --- the destructive-restart machinery (T229/T421/T426) ----------------------
# These asserts used to hang off the staleness path (arms D and H), which since
# T1056 no longer restarts anything while a session is live. The machinery is
# unchanged and shared - `restartForUpgrade` + `recoverLocalAgentInPlace`, one
# restart story rather than two - so it is measured here instead, on the only
# trigger that still reaches it. Losing them with arm D would have left the
# whole T229 step trail untested at HEAD.
#
# What this arm can and cannot reach, measured rather than assumed: the KILL half
# runs in full (every line below fires), but the RE-DIAL that follows it cannot
# succeed here. The app got GHOZTTY_AGENT_PROTO_VERSION in its environment
# SNAPSHOT at CreateProcess time, so every agent it spawns afterwards - the
# replacement included - is skewed too, and clearing the variable in this harness
# afterwards is invisible to it. The run therefore ends in `in-place recovery
# ABORTED`, which is a real production shape (arm I is where the user being told
# about it is asserted) but not the successful-rebuild one. That half is measured
# by OUTCOME rather than by a log line, in `test/win32/agent-recovery.ps1` arm H
# (surfaces replaced, sessions alive, pane responsive, topology intact) and in
# `test/win32/holder-adopt.ps1`.
$treeJ = Wait-Panes $tmp 'j0' 1 60
Assert "J12 the window still has its pane after the restart" ((Leaf-Count $treeJ) -ge 1)
$leafJ = (All-Leaves $treeJ)[0]
# Deliberately not "responsive ON THE NEW AGENT": with the re-dial aborted this
# pane is not agent-backed, and claiming otherwise would be a pass that means
# something it does not.
Assert "J13 the app's pane still works after the restart" (Test-PaneResponsive $tmp $leafJ.id 'j')
# T229: a hang inside the destructive restart used to leave the log ending at
# the confirm, with no way to tell WHICH step it stopped in.
Assert "J14 the destructive restart leaves a step trail (begin)" `
    (Wait-LogMatch $logJ 'agent restart: begin' 25)
Assert "J15 ... and names the step that can wedge (retiring the connection)" `
    (Wait-LogMatch $logJ 'agent restart: retiring the shared connection' 25)
Assert "J16 ... and the step after it (terminate)" `
    (Wait-LogMatch $logJ 'agent restart: terminating agent pid' 25)
Assert "J17 the restart reports its OUTCOME, not just its intent" `
    (Wait-LogMatch $logJ 'protocol-skew agent restart finished: \d+ window\(s\) rebuilt' 40)
# T421. J11 asserts the app survived; this asserts that it would have been
# BROUGHT BACK if it had not. The guard is armed inside the confirmed path
# itself, so this is the only place the arming half is exercised end to end -
# `test/win32/relaunch-guard.ps1` drives the watching half directly.
Assert "J18 T421: the destructive window is SUPERVISED (guard armed)" `
    (Wait-LogMatch $logJ 'relaunch guard: ARMED \(guard pid \d+ watching app pid \d+' 30)
# T1069. After the aborted re-dial the app raises the modal failure notice, which
# does not return until it is answered. The guard used to be disarmed only by the
# `defer` of the function that raised it, so it stayed ARMED - marker on disk -
# for as long as the notice was up, and closing the app from under it read as a
# death inside a refresh. The destructive window is over by then, so the guard is
# disarmed FIRST: the line is logged, it comes before the notice, and the marker
# is gone while the notice is still on screen.
Assert "J18a T1069: the guard is DISARMED after the failed recovery" `
    (Wait-LogMatch $logJ 'relaunch guard: disarmed' 30)
$failTextJ = Read-AppLog $logJ
$disarmAtJ = $failTextJ.IndexOf('relaunch guard: disarmed')
$noticeAtJ = $failTextJ.IndexOf('agent refresh failed; telling the user')
Assert "J18b T1069: ... BEFORE the modal failure notice is raised" `
    (($disarmAtJ -ge 0) -and ($noticeAtJ -gt $disarmAtJ))
$markerJ = Join-Path $tmp ("ghoztty\" + $(if ($Release) { 'agent-refresh.marker' } else { 'agent-refresh-debug.marker' }))
Assert "J18c T1069: ... so no guard marker is on disk while the notice is up" `
    ((-not (Test-Path -LiteralPath $markerJ)) -and `
     ((Wait-TestWindow -ProcessId $appPidJ -Class 'GhozttyConfirmDialog' -TimeoutMs 20000) -ne [IntPtr]::Zero))
# The identity gate (T421): the pid out of port.json is verified to be the agent
# before it is killed, so a stale/recycled pid can never make this a self-kill.
Assert "J19 T421: the kill target was VERIFIED as the agent binary first" `
    (Wait-LogMatch $logJ "agent restart: pid \d+ verified as '.*ghoztty-agent\.exe'" 30)
Assert "J20 T421: ... and the terminate step reports that it returned" `
    (Wait-LogMatch $logJ 'agent restart: pid \d+ terminate returned' 30)
# T426. Four times the app ended cleanly INSIDE that terminate call, and the
# only mechanism consistent with all four is a shared kill-on-close job dying
# with the process being killed. The restart now measures that BEFORE the kill,
# because by the time it matters the app is gone and nobody can ask.
Assert "J21 T426: the restart records the job facts before the kill" `
    (Wait-LogMatch $logJ 'agent restart: job facts before the kill' 30)
# ... and records the ANSWER, not just the question. `?` for every field would
# satisfy the line above while measuring nothing.
Assert "J22 T426: ... including whether the agent shares OUR job" `
    (Wait-LogMatch $logJ 'SHARED_JOB=(yes|no)' 30)
# T771. SHARED_JOB asks MEMBERSHIP, and a process is never a member of a job it
# merely holds a handle to - so it read `no` through every one of the deaths it
# was added to explain. AGENT_OWNS_JOB is the term that predicts them, and it
# has to be on the line or the next investigation reads the old one again.
Assert "J22b T771: ... and whether OUR job is the agent's (the fatal relation)" `
    (Wait-LogMatch $logJ 'AGENT_OWNS_JOB=(yes|no|\?)' 30)
# ... and in THIS arm it must never be `yes`: J23 below asserts the agent spawn
# escaped the app's job, so an app standing in the agent's job here would mean
# that escape did not happen. A `?` is allowed (a jobless app cannot enumerate a
# membership it has none of); a `yes` is a real failure, not a flaky probe.
Assert "J22c T771: ... and it is NOT the agent's job here, because the spawn escaped" `
    (-not (Wait-LogMatch $logJ 'AGENT_OWNS_JOB=yes' 2))
# The structural half: the agent this build spawns is not in the app's job in
# the first place, so there is no shared job left to tear down. Direct
# membership probe: test\win32\agent-job-escape.ps1.
Assert "J23 T426: the agent spawn NAMES which job escape it got" `
    (Wait-LogMatch $logJ 'spawned local agent pid \d+ \(job escape=[^)]+\)' 30)
# T674 TIGHTENED THIS. It used to accept "escaped OR said so loudly", because
# tier 1 needs a job chain that permits breakaway (this box's does not:
# ACCESS_DENIED, measured) and tier 2 needs a shell window, which THIS
# harness's background test desktop does not have - so degrading was the
# expected outcome here and the only assertable invariant was that it was loud.
# The jobless-donor tier removed that excuse: there is no shell window here
# either, and the escape still happens. Anything less than an escape on this
# desktop is now a regression, and this arm is where it gets caught, because
# the background desktop is the one environment that exercises tier 3. The
# membership outcome itself is measured by test\win32\agent-job-escape.ps1.
$logTextJ = Read-AppLog $logJ
$escapedJ = $logTextJ -match 'spawned local agent pid \d+ \(job escape=(breakaway|shell-parent|jobless-parent)\)'
Assert "J24 T674: it ESCAPED - with no shell window, via the jobless-donor tier" $escapedJ
Assert "J25 T674: and nothing here degraded into the job" `
    ($logTextJ -notmatch 'local agent pid \d+ is INSIDE this app''s job object')
# The notes overrides belong to this arm; arm N sets its own.
$env:GHOZTTY_WHATS_NEW_VERSION = $null
Stop-TestProcs

# ============================================================================
Say "== K: T125 negative control - a NEWER agent is never downgraded"
# ============================================================================
# The other direction of the same skew, and the one that must NOT act: if the
# agent speaks a protocol newer than this app, the APP is the out-of-date side.
# Killing the agent there would replace a newer binary with an older one AND end
# sessions a newer app could still have attached to. Without this arm, an
# implementation that simply restarts on any skew would pass arm J and quietly
# eat the user's sessions on every rollback.
$env:GHOZTTY_AGENT_PROTO_VERSION = '9999'
$appPidK = Start-App $tmp 't125-skew-new'
$logK = $script:AppLog
Assert "K1 the GUI came up$(Launch-Miss $appPidK)" ($appPidK -ne 0)
$agentK = Wait-AgentPid $tmp
Assert "K2 the newer-protocol agent is running$(Agent-Miss $appPidK $agentK)" ($agentK -ne 0)
Assert "K3 the app noticed the skew and named its direction" `
    (Wait-LogMatch $logK 'running agent speaks a NEWER protocol' 40)
Start-Sleep -Seconds 6
Assert "K4 NO confirmation was shown (nothing for the user to consent to)" `
    ((Find-Dialog $appPidK) -eq [IntPtr]::Zero)
Assert "K5 the newer agent was NOT touched (same pid)" ((Agent-Pid $tmp) -eq $agentK)
Assert "K6 the app is still running (degraded, not broken)" `
    (@(Get-Process -Id $appPidK -ErrorAction SilentlyContinue).Count -eq 1)

# --- T626: doing nothing must not mean SAYING nothing ------------------------
# K1-K6 above are the whole of the old contract, and they were satisfied by an
# app that told the user precisely nothing: windows quietly stopped keeping
# their sessions and the reason lived in a log file. The notice is the tray
# balloon the update path already uses - a report, not a question, because
# there is nothing here for the user to consent to and nothing they can repair
# from inside a dialog.
#
# What can and cannot be measured here: this desktop has no shell, so no
# notification area exists to draw a balloon in and `shown=` is expected to be
# False. So the arm asserts the two things that are true wherever it runs - the
# app decided to tell the user and said what the shell answered, and a click on
# THAT balloon's icon routes to an update check - and leaves "a balloon is drawn
# on screen" to the interactive pass, exactly as
# test\win32\notification-click-focus.ps1 documents for the desktop balloon.
Assert "K7 T626: the app said out loud that it told the user to update" `
    (Wait-LogMatch $logK 'app is older than its agent: told the user to update' 30)
$logTextK = Read-AppLog $logK
Assert "K8 T626: ... and recorded the shell's answer rather than assuming one" `
    ($logTextK -match 'told the user to update \(shown=(True|False|true|false)')
Assert "K9 T626: ... naming the version pair in the LOG, where it belongs" `
    ($logTextK -match 'agent protocol 9999, this app \d+')

# Once per run, not once per check. The skew is re-evaluated every time a
# window looks for the agent, and a notice that re-fired on each one would nag
# about something the user may not be able to fix this minute. Driven by
# posting the app's own re-check message (WM_APP+12, the one a closing
# persistent window posts), so the second evaluation is the real one.
$msgWndK = Find-TestMessageWindow -ProcessId $appPidK
Assert "K10 T626: found the app's message-only window to re-check through" `
    ($msgWndK -ne [IntPtr]::Zero)
if ($msgWndK -ne [IntPtr]::Zero) {
    $skewBefore = ([regex]::Matches($logTextK, 'running agent speaks a NEWER protocol')).Count
    [void](Send-TestRawMessage -Window $msgWndK -Message ([uint32]0x800C))
    Start-Sleep -Seconds 3
    $logTextK2 = Read-AppLog $logK
    $skewAfter = ([regex]::Matches($logTextK2, 'running agent speaks a NEWER protocol')).Count
    # The control: without this, "still one notice" would also be the reading
    # of a re-check that never happened.
    Assert "K11 T626: CONTROL - the skew really was evaluated a second time" `
        ($skewAfter -gt $skewBefore)
    Assert "K12 T626: the user is told once per run, not once per check" `
        ((([regex]::Matches($logTextK2, 'told the user to update')).Count) -eq 1)

    # The balloon's click contract: uid 5 (tray_notify.app_outdated_uid) under
    # NOTIFYICON_VERSION - wparam is the uid, lparam's low word the event.
    [void](Send-TestRawMessage -Window $msgWndK -Message ([uint32]0x8003) `
        -WParam ([IntPtr]5) -LParam ([IntPtr]0x0405))
    Assert "K13 T626: clicking the notice goes looking for an update" `
        (Wait-LogMatch $logK 'app-older notice clicked: looking for an update' 20)
    # And the standing rule of this whole direction, re-asserted AFTER the
    # click: the cure is a newer app, so nothing on this path may ever go near
    # the agent holding the user's sessions.
    Assert "K14 T626: the newer agent is STILL untouched after the notice and its click" `
        ((Agent-Pid $tmp) -eq $agentK)
    Assert "K15 T626: and no dialog was raised to deliver news" `
        ((Find-Dialog $appPidK) -eq [IntPtr]::Zero)
}
$env:GHOZTTY_AGENT_PROTO_VERSION = $null
Stop-TestProcs

# ============================================================================
Say "== N: T625 negative control - nothing new to show means no accessory"
# ============================================================================
# The accessory is EVIDENCE, and evidence you do not have must not be faked
# with an empty band: a user who is up to date should get the dialog exactly as
# it was before T625, not a blank rectangle between the question and the
# buttons. Same skew, same dialog, one thing changed - the anchor is seeded at
# the newest bundled agent release, so the split has no fresh half at all.
#
# This is the control that gives arm J's J5a its meaning: the same
# Get-TestChildWindow call, against the same build on the same desktop, is
# known to find the accessory a few arms earlier.
Set-SeenNotesVersion $notesCurrent
$env:GHOZTTY_WHATS_NEW_VERSION = $notesCurrent
$env:GHOZTTY_AGENT_BUNDLED_VERSION = $null
$env:GHOZTTY_AGENT_PROTO_VERSION = '0'
$appPidN = Start-App $tmp 't625-noneW'
$logN = $script:AppLog
Assert "N1 the GUI came up$(Launch-Miss $appPidN)" ($appPidN -ne 0)
$agentN = Wait-AgentPid $tmp
Assert "N2 the skewed agent is running$(Agent-Miss $appPidN $agentN)" ($agentN -ne 0)
# T1518: wait in two stages so a miss says WHICH miss it was. This is the last
# arm of a long run and its setup starts a fresh app and agent, so on a loaded
# box the app can take more than a minute to reach the skew decision at all -
# that is a slow launch, not the defect. The defect this control catches is
# the app reaching the decision and then raising nothing, so the slow stage
# (reaching the decision) gets a generous budget, and the dialog itself only
# a short one once the app has logged that it is about to show it (the line
# sits directly before ConfirmDialog.show in App.zig).
$decidedN = Wait-LogMatch $logN 'agent upgrade check: protocol skew, running agent speaks an OLDER protocol' 120
$showingN = $decidedN -and
    (Wait-LogMatch $logN 'showing mandatory protocol-skew confirmation.*waiting for the user' 30)
$waitN = if ($showingN) { 30 } else { 5 }
if ($NegativeControl) {
    # Suppress the dialog as far as this arm can see (look for a class the app
    # never creates): N3 must go red with the third MISS reason, not be waited
    # away by the bigger decision budget above.
    Say 'NEGATIVE CONTROL: arm N looks for a dialog class that never exists - N3 MUST fail naming the showing-but-no-dialog miss'
    $dlgN = Wait-TestWindow -ProcessId ([int]$appPidN) -Class 'GhozttyConfirmDialogNeverCreated' -TimeoutMs ($waitN * 1000)
} else {
    $dlgN = Wait-Dialog $appPidN $waitN
}
$missN = if ($dlgN -ne [IntPtr]::Zero) { '' }
    elseif ($appPidN -eq 0) { ' [MISS: the GUI window never came up (N1), so there was no app to look for a dialog under - a slow launch, not the defect]' }
    elseif (-not $decidedN) { ' [MISS: the app never reached the skew decision in 120s - a slow launch, not the defect]' }
    elseif (-not $showingN) { ' [MISS: the app decided the skew but never logged that it was showing the question]' }
    else { ' [MISS: the app logged it was showing the question, and no dialog appeared in 30s]' }
Assert "N3a the app reached the skew decision" $decidedN
Assert "N3 the question is still asked (the dialog is not conditional on notes)$missN" `
    ($dlgN -ne [IntPtr]::Zero)
if ($dlgN -ne [IntPtr]::Zero) {
    Assert "N4 no accessory when there is nothing new to say" `
        ((Get-TestChildWindow -Window $dlgN -Class 'GhozttyWhatsNewNotes') -eq [IntPtr]::Zero)
    Assert "N5 it is still the mandatory-update dialog" `
        ((Get-TestWindowText -Window $dlgN) -like '*background terminal process*')
    # Answer it Later: this arm is about what the dialog SHOWS, and declining
    # leaves the agent alone for the arms after it.
    Send-TestControlKey -Control $dlgN -Key Escape | Out-Null
}
$env:GHOZTTY_AGENT_PROTO_VERSION = $null
$env:GHOZTTY_WHATS_NEW_VERSION = $null
Stop-TestProcs

}  # ============================ end of the skew family =======================

# ============================================================================
Say "== L: T907/T1056 - handoff-capable, but a session it owns DIRECTLY holds it back"
# ============================================================================
# The mixed-generation box: the agent CAN replace itself, but a ConPTY it owns
# in-process cannot be carried across a process boundary at any price, so the
# update drains instead - each such session that closes brings it nearer.
#
# Until T1056 the confirmation was still offered here, on the argument that
# forcing it early was the only thing left for a user to decide. Forcing it early
# meant ending those sessions, which is the act the fix removes: waiting costs
# the user nothing (the agent is compatible) and forcing costs them their work.
# So this arm now measures the same absence arms C and H do, and is told apart
# from them only by its reason clause.
#
# Built by keeping the capability and taking the HOLDERS away: with
# GHOZTTY_AGENT_PTY_HOLDER=0 every session this agent spawns is one it owns
# directly, which is exactly the state a box in the middle of the T909 rollout
# is in.
$env:GHOSTTY_AGENT_SUPPRESS_CAPS = $null
$env:GHOZTTY_AGENT_PTY_HOLDER = '0'
# The holder switch is read by the AGENT at startup, so in release - where the
# stale agent is started by this script rather than by the app - it has to be in
# place before Set-StaleWorld, which it now is.
$staleL = Set-StaleWorld 'l'
Assert-StaleWorld "L0 a genuinely older agent is already running for the app to find" $staleL
$appPidL = Start-App $tmp 't907-draining'
$logL = $script:AppLog
Assert "L1 the GUI came up$(Launch-Miss $appPidL)" ($appPidL -ne 0)
$agentL = Wait-AgentPid $tmp
Assert "L2 an agent is running for this run$(Agent-Miss $appPidL $agentL)" ($agentL -ne 0)
$dlgL = Wait-Dialog $appPidL 40
if ($NegativeControl) {
    Say 'NEGATIVE CONTROL: asserting the draining agent DID raise a confirmation - this run MUST fail'
    Assert "L3 a confirmation was raised while the update drains (inverted)" ($dlgL -ne [IntPtr]::Zero)
} else {
    Assert "L3 NO confirmation appears while the update drains" ($dlgL -eq [IntPtr]::Zero)
}
Assert "L4 the app attempted no destructive restart of its own" `
    ((Read-AppLog $logL) -notmatch 'agent restart: begin')
# The decision, not just the absence: this arm, arm C and arm M all end in "no
# dialog", and only the log says which policy arm produced it.
Assert "L5 the decision names the DRAINING reason, not the legacy one" `
    (Wait-LogMatch $logL 'agent upgrade check: stale and self-replacing, but sessions the agent owns directly must close first' 25)
# At least one legacy session, and the capability still advertised - the two
# facts that separate this arm from arm C's. The count itself is deliberately
# not pinned: by this point in the run the app restores whatever the earlier
# arms left in the manifest, so "how many" is history, not policy.
Assert "L6 ... and reports the agent as handoff-capable with a legacy session" `
    (Wait-LogMatch $logL 'agent upgrade check: stale and self-replacing.*, [1-9]\d* of them legacy, handoff-capable=true' 25)
Assert "L7 the agent was not restarted (same pid)" ((Agent-Pid $tmp) -eq $agentL)
$treeL = Wait-Panes $tmp 'l0' 1
$leafL = (All-Leaves $treeL)[0]
Assert "L8 the legacy session is still responsive" (Test-PaneResponsive $tmp $leafL.id 'l')
Assert "L9 the draining update is surfaced as a menu row (draining)" `
    (Wait-LogMatch $logL 'agent update affordance: shown \(draining\)' 10)
Stop-TestProcs

}  # ====================================== end of arms B-L ================

# --- arm M's saved windows (T4669) -------------------------------------------
# What arm M is about is a launch that is still bringing windows back when the
# agent replaces itself: that overlap is where T4667 crashed. The arm used to
# get its windows from whatever the earlier arms left on file, so run alone it
# restored one window and never entered the paced restore. It now has a root of
# its own and saves what it needs: three windows, four terminals (one window
# split), every shell live and every screen on file.
#
# The handoff is made to land inside the restore rather than near it. The
# agent's own poll is set to ten minutes, so the only thing that can start the
# replacement is the restoring app's request (T4646), and the debug seam
# GHOZTTY_RESTORE_PACE_MS holds the later windows back until well after it.
# The overlap is then read from the app's log, in order; nothing is timed.
function Get-SavedPanes($tree) {
    $rows = @()
    # ASSIGN first: looping over the call itself gets the whole list as ONE item.
    $wins = Windows-Of $tree
    foreach ($w in $wins) {
        foreach ($t in @($w.tabs)) {
            foreach ($lf in @(Leaves-Of $t.splits)) {
                if ($lf.session_id) {
                    $rows += [pscustomobject]@{ window = [string]$w.target; id = [string]$lf.id
                        sid = [string]$lf.session_id; pid = [int]$lf.pid }
                }
            }
        }
    }
    return , $rows
}
function Show-SavedPanes($panes) {
    return (@($panes | ForEach-Object { "$($_.window)/$($_.pid)/$($_.sid)" }) -join ' ')
}
# The panes of $want on screen in the same window with the same session AND shell.
function Get-KeptPanes($want, $have) {
    return , @($want | Where-Object {
            $p = $_
            @($have | Where-Object { $_.window -eq $p.window -and $_.sid -eq $p.sid -and $_.pid -eq $p.pid }).Count -eq 1
        })
}
# "The agent was replaced while windows were still waiting to be restored", as
# the app logs it: windows were queued, the restore picked up a new link with
# some of them left, and built one after that.
function Test-PacedOverlap([string]$text) {
    return $text -match ('(?s)restored the last-focused window [^\r\n]*; [1-9]\d* more follow one every' +
        '.*the local agent link is back after \d+ms; resuming with [1-9]\d* window\(s\) on a fresh probe' +
        '.*session-restore: paced window ')
}
# Save the layout on an agent whose own poll never comes due, then close the app
# and leave the agent and its shells running. Returns the panes and the agent.
function New-PacedFixture($dir, $tag, [switch]$OneWindow) {
    New-Item -ItemType Directory -Force (Join-Path $dir "ghoztty\$stateDirName") | Out-Null
    $env:LOCALAPPDATA = $dir
    $env:GHOZTTY_AGENT_BUNDLED_VERSION = $null
    $env:GHOZTTY_AGENT_HANDOFF_INTERVAL_MS = '600000'
    $want = if ($OneWindow) { 1 } else { 4 }
    $app = Start-App $dir "$tag-save"
    Wait-Panes $dir "$tag-s0" 1 | Out-Null
    if (-not $OneWindow) {
        Run-CliArgs @('+new-window', '--target=t4669w2') "$dir\nw2.txt" 20 | Out-Null
        Run-CliArgs @('+new-window', '--target=t4669w3') "$dir\nw3.txt" 20 | Out-Null
        Run-CliArgs @('+split', '--target=t4669w3', '--name=t4669p4', '--direction=down') "$dir\sp4.txt" 20 | Out-Null
    }
    $tree = Wait-Panes $dir "$tag-s1" $want
    foreach ($lf in (All-Leaves $tree)) { [void](Test-PaneResponsive $dir $lf.id "$tag-seed-$($lf.id)" 20) }
    # Every session AND every screen has to be on file before the app goes.
    $file = Get-GhozttySessionLayoutPath -Root $dir
    $ready = $false
    $panes = @()
    $deadline = (Get-Date).AddSeconds(40)
    while (-not $ready -and (Get-Date) -lt $deadline) {
        Start-Sleep -Milliseconds 500
        $panes = Get-SavedPanes (Get-List $dir "$tag-s2" 10)
        $text = "$(Out-Text $file)"
        $ready = $panes.Count -eq $want -and @($panes | Where-Object { $_.pid -le 0 -or -not $text.Contains($_.sid) }).Count -eq 0 -and
            [regex]::Matches($text, '"screen_snapshot"\s*:\s*"[^"]').Count -ge $want
    }
    $agent = Agent-Pid $dir
    Stop-Process -Id $app -Force -ErrorAction SilentlyContinue
    Wait-Process -Id $app -Timeout 10 -ErrorAction SilentlyContinue
    return [pscustomobject]@{ App = $app; Panes = $panes; Agent = $agent; Ready = $ready
        Windows = @($panes | ForEach-Object { $_.window } | Sort-Object -Unique).Count; Log = $script:AppLog }
}
function Wait-KeptPanes($dir, $tag, $want, $timeoutSec = 40) {
    $deadline = (Get-Date).AddSeconds($timeoutSec)
    do {
        $have = Get-SavedPanes (Get-List $dir $tag 10)
        if ((Get-KeptPanes $want $have).Count -eq $want.Count) { break }
        Start-Sleep -Milliseconds 500
    } while ((Get-Date) -lt $deadline)
    return , $have
}

# ============================================================================
Say "== M: T907 - handoff-capable + every session holder-backed => the app stands down"
# ============================================================================
# THE contract T1037 exists to write down. The running agent is stale, a session
# is live, and the app asks nobody and restarts nothing: the agent replaces
# itself, hands the per-session holders to its successor and exits, and the live
# session never notices. A dialog here would be the defect - it would be asking
# the user to consent to losing sessions that are not going to be lost.
#
# Two seams are needed to make the agent actually do it, and both are about the
# same limitation: one tree bakes one stamp into one binary, so there is no way
# to put a genuinely newer agent on disk here.
#
#   * GHOZTTY_AGENT_HANDOFF_FORCE (debug-only) skips the "is the file on disk
#     newer?" comparison. It is consumed by the agent that reads it (removed
#     from its own environment block), so the successor does not hand off again
#     forever.
#   * The running agent has to be started from `ghoztty-agent.exe.bak`, because
#     force does NOT skip the structural refusal: the candidate is our own image
#     path with the delivery's backup suffix stripped, and an agent running from
#     the canonical name resolves to ITSELF and is refused outright. That is the
#     shape a real delivery leaves behind - a running exe cannot be overwritten
#     on Windows, so the upgrade renames it and copies the new build into the
#     original path - which is why the copy beside it is what gets spawned.
#
# In RELEASE neither seam is available, and neither is needed: the pair of real
# binaries this run already has IS the shape force exists to fake. The OLD agent
# runs from `ghoztty-agent.exe.bak` with the genuinely NEWER one sitting at the
# canonical name beside it, which is precisely what a delivery leaves behind - so
# the supervisor's own "is the file on disk newer?" comparison is what fires,
# with no hook anywhere in the chain.
$handoffDir = Join-Path $tmp 'handoff'
New-Item -ItemType Directory -Force $handoffDir | Out-Null
$runningAgentM = Join-Path $handoffDir 'ghoztty-agent.exe.bak'
$bundledAgentM = Join-Path $handoffDir 'ghoztty-agent.exe'
$sourceForRunningM = if ($Release -and $script:StaleAgent) { $script:StaleAgent } else { $AgentExe }
Copy-Item $sourceForRunningM $runningAgentM -Force
Copy-Item $AgentExe $bundledAgentM -Force
$env:GHOZTTY_AGENT_PTY_HOLDER = '1'
$env:GHOZTTY_AGENT_HANDOFF_INTERVAL_MS = '2000'
if ($Release) {
    # The app's bundled path is the NEW copy; the running agent is the old one
    # this script starts from the .bak beside it.
    $env:GHOSTTY_LOCAL_AGENT_BIN = $bundledAgentM
    $staleM = Set-StaleWorld 'm' $runningAgentM
    Assert-StaleWorld "M0 the old agent is running from the delivery's .bak, beside a newer binary" $staleM
} else {
    $env:GHOSTTY_LOCAL_AGENT_BIN = $runningAgentM
    $env:GHOZTTY_AGENT_HANDOFF_FORCE = '1'
}
# The saved windows need the debug seams, so a release run keeps the shape it
# always had: whatever is on file in the shared root, and no claim of overlap.
$rootM = $tmp
$savedM = $null
if ($Release) {
    Skip 'M0a, M12-M16 (several windows coming back across the replacement)' 'GHOZTTY_AGENT_BUNDLED_VERSION and GHOZTTY_RESTORE_PACE_MS are debug-only'
} else {
    $rootM = Join-Path $root 'paced'
    if ($NegativeControl) { Say 'NEGATIVE CONTROL: saving ONE window instead of three - the overlap asserts MUST fail' }
    $savedM = New-PacedFixture $rootM 'm' -OneWindow:$NegativeControl
    Assert "M0a three windows with four live shells and their screens are on file ($(Show-SavedPanes $savedM.Panes))" `
        ($savedM.Ready -and $savedM.Windows -eq 3 -and $savedM.Panes.Count -eq 4 -and $savedM.Agent -ne 0)
    $env:GHOZTTY_AGENT_BUNDLED_VERSION = $FAKE_NEW
    $env:GHOZTTY_RESTORE_PACE_MS = '2500'
}
$appPidM = Start-App $rootM 't907-standdown'
$logM = $script:AppLog
Assert "M1 the GUI came up$(Launch-Miss $appPidM)" ($appPidM -ne 0)
# The agent that was already serving the saved windows; by now it may be gone.
$agentM = if ($savedM) { $savedM.Agent } else { Wait-AgentPid $rootM }
Assert "M2 an agent is running for this run$(Agent-Miss $appPidM $agentM)" ($agentM -ne 0)
$treeM = Wait-Panes $rootM 'm0' 1
Assert "M3 it has a live session to lose" ((Leaf-Count $treeM) -ge 1)
$leafM = (All-Leaves $treeM)[0]
Assert "M4 the app STOOD DOWN and said so" `
    (Wait-LogMatch $logM 'agent upgrade check: stale, but the agent is replacing itself without losing any session' 30)
Assert "M5 ... reporting the agent as handoff-capable with nothing legacy" `
    (Wait-LogMatch $logM 'agent upgrade check: stale, but the agent.*, 0 of them legacy, handoff-capable=true' 30)
if ($NegativeControl) {
    Say 'NEGATIVE CONTROL: asserting a confirmation appeared for a fully holder-backed agent - this run MUST fail'
    Assert "M6 a confirmation was raised for a handoff-capable agent (inverted)" `
        ((Wait-Dialog $appPidM 20) -ne [IntPtr]::Zero)
} else {
    # "No dialog appeared" is only evidence when the same wait, against the same
    # build, on the same desktop, is known to find one. Arm L used to be that
    # positive control; since T1056 it is a no-dialog arm too, so the control is
    # arms J and I - the skew confirmation, found by this same Wait-Dialog
    # earlier in this run.
    Assert "M6 NO confirmation was raised (nothing for the user to consent to)" `
        ((Wait-Dialog $appPidM 20) -eq [IntPtr]::Zero)
}
# Standing down means standing down: not a quieter restart, no restart at all.
# `agent restart: begin` is the first line of the destructive path (H11), so its
# absence is the checkable form of "the app touched nothing".
Assert "M7 the app attempted no destructive restart of its own" `
    ((Read-AppLog $logM) -notmatch 'agent restart: begin')
# ... and the stand-down was a stand-down from something REAL: the agent did
# replace itself. Without this, an agent whose supervisor never ran would pass
# every assert above.
$agentM2 = Wait-AgentPid $rootM ([Math]::Max(60, $AgentSpawnBudgetSec)) $agentM
Assert "M8 the agent replaced ITSELF (new pid, nobody asked)" `
    ($agentM2 -ne 0 -and $agentM2 -ne $agentM)
Assert "M9 the old agent is gone" `
    (@(Get-Process -Id $agentM -ErrorAction SilentlyContinue).Count -eq 0)
# THE user-visible half: the session was carried across the replacement. Retried
# because the app's link to the agent drops mid-handoff and the keystrokes of a
# single attempt can land in that gap - the pane is what has to survive, not one
# particular write to it.
$liveM = $false
for ($i = 1; $i -le 4; $i++) {
    if (Test-PaneResponsive $rootM $leafM.id "m$i" 20) { $liveM = $true; break }
}
Assert "M10 the live session came across to the successor" $liveM
Assert "M11 the app survived the replacement it stood down for" `
    (@(Get-Process -Id $appPidM -ErrorAction SilentlyContinue).Count -eq 1)
if ($savedM) {
    $haveM = Wait-KeptPanes $rootM 'm-kept' $savedM.Panes
    $keptM = Get-KeptPanes $savedM.Panes $haveM
    $textM = Read-AppLog $logM
    Assert "M12 the agent was replaced while windows were still coming back" (Test-PacedOverlap $textM)
    Assert "M13 every saved shell is back in its window with its id and pid ($($keptM.Count) of 4; on screen: $(Show-SavedPanes $haveM))" `
        ($keptM.Count -eq 4)
    Assert "M14 ... and nothing came back twice" `
        ($haveM.Count -eq 4 -and @($haveM | ForEach-Object { $_.sid } | Sort-Object -Unique).Count -eq 4)
    $muteM = @($haveM | Where-Object {
            $p = $_
            -not (@(1, 2, 3) | Where-Object { Test-PaneResponsive $rootM $p.id "mk$($p.id)-$_" 15 } | Select-Object -First 1)
        })
    Assert "M15 every one of them accepts input after the replacement (silent: $(Show-SavedPanes $muteM))" `
        ($haveM.Count -eq 4 -and $muteM.Count -eq 0)
    # The reading can say no: the same build's launch that had nothing to restore.
    Assert "M16 control: a launch with no saved windows does not read as an overlap" `
        (-not (Test-PacedOverlap (Read-AppLog $savedM.Log)))
    Stop-TestProcs

    # The same saved windows, the same stale agent, and ONE difference: the agent
    # does not offer the request that wakes it. If the overlap above came from
    # anything else (the poll, the link, the fixture), it shows up here too.
    Say '== MC: control - the same restore with only the wake request withheld'
    $rootMC = Join-Path $root 'paced-nowake'
    $env:GHOSTTY_AGENT_SUPPRESS_CAPS = 'agent_handoff_request'
    $env:GHOZTTY_RESTORE_PACE_MS = $null
    $savedMC = New-PacedFixture $rootMC 'mc'
    Assert "MC1 the same four shells in three windows are on file ($(Show-SavedPanes $savedMC.Panes))" `
        ($savedMC.Ready -and $savedMC.Windows -eq 3 -and $savedMC.Panes.Count -eq 4)
    $env:GHOZTTY_AGENT_BUNDLED_VERSION = $FAKE_NEW
    $env:GHOZTTY_RESTORE_PACE_MS = '2500'
    $appPidMC = Start-App $rootMC 't4669-nowake'
    $logMC = $script:AppLog
    Assert "MC2 the app stood down for an agent that can replace itself$(Launch-Miss $appPidMC)" `
        (Wait-LogMatch $logMC 'agent upgrade check: stale, but the agent is replacing itself without losing any session' 30)
    Assert "MC3 the paced restore finished on its own" (Wait-LogMatch $logMC 'session-restore: restored 3 window\(s\)' 40)
    Assert "MC4 nobody replaced the agent, and no overlap is read" `
        ((Agent-Pid $rootMC) -eq $savedMC.Agent -and -not (Test-PacedOverlap (Read-AppLog $logMC)))
    $keptMC = Get-KeptPanes $savedMC.Panes (Wait-KeptPanes $rootMC 'mc-kept' $savedMC.Panes)
    Assert "MC5 every saved shell is back with its id and pid ($($keptMC.Count) of 4)" ($keptMC.Count -eq 4)
    $env:GHOSTTY_AGENT_SUPPRESS_CAPS = $null
    $env:GHOZTTY_RESTORE_PACE_MS = $null
    $env:LOCALAPPDATA = $tmp
}
$env:GHOZTTY_AGENT_HANDOFF_FORCE = $null
$env:GHOZTTY_AGENT_HANDOFF_INTERVAL_MS = $null
$env:GHOSTTY_LOCAL_AGENT_BIN = $AgentExe
Stop-TestProcs

if (-not $PacedOnly) {  # ================= arms O-R, skipped by -PacedOnly ===
# ============================================================================
Say "== O: T1038 - the handoff kill switch withdraws the promise, not just the supervisor"
# ============================================================================
# Arm M's world exactly - stale agent run from the delivery's .bak, newer binary
# beside it, holders on, a live session, and (in debug) the force seam - plus
# GHOZTTY_AGENT_NO_HANDOFF. Before T1038 the switch stopped only the supervisor:
# the HELLO still carried agent_handoff, the app believed it and stood down
# (arm M's M4 line), and nothing ever upgraded the agent. With both halves of
# the switch in place the agent advertises what it will actually do, and the app
# takes the legacy generation's path - arm C's leave-alone, adopted at the next
# idle (arm E) - which is what the switch promises.
#
# Arm M is this arm's negative control: same world, switch unset, and the
# stand-down line plus a self-replacement. A seam that stopped reaching the
# agent would turn N into a re-run of M and fail N1/N2 below.
$handoffDirO = Join-Path $tmp 'handoff-o'
New-Item -ItemType Directory -Force $handoffDirO | Out-Null
$runningAgentO = Join-Path $handoffDirO 'ghoztty-agent.exe.bak'
$bundledAgentO = Join-Path $handoffDirO 'ghoztty-agent.exe'
$sourceForRunningO = if ($Release -and $script:StaleAgent) { $script:StaleAgent } else { $AgentExe }
Copy-Item $sourceForRunningO $runningAgentO -Force
Copy-Item $AgentExe $bundledAgentO -Force
$env:GHOZTTY_AGENT_PTY_HOLDER = '1'
$env:GHOZTTY_AGENT_HANDOFF_INTERVAL_MS = '2000'
$env:GHOZTTY_AGENT_NO_HANDOFF = '1'
if ($Release) {
    $env:GHOSTTY_LOCAL_AGENT_BIN = $bundledAgentO
    $staleO = Set-StaleWorld 'o' $runningAgentO
    Assert-StaleWorld "O0 the old agent is running from the delivery's .bak, beside a newer binary" $staleO
} else {
    $env:GHOSTTY_LOCAL_AGENT_BIN = $runningAgentO
    $env:GHOZTTY_AGENT_HANDOFF_FORCE = '1'
    $env:GHOZTTY_AGENT_BUNDLED_VERSION = $FAKE_NEW
}
$appPidO = Start-App $tmp 't1038-killswitch'
$logO = $script:AppLog
Assert "O1 the GUI came up$(Launch-Miss $appPidO)" ($appPidO -ne 0)
$agentO = Wait-AgentPid $tmp
Assert "O2 an agent is running for this run$(Agent-Miss $appPidO $agentO)" ($agentO -ne 0)
$treeO = Wait-Panes $tmp 'o0' 1
Assert "O3 it has a live session" ((Leaf-Count $treeO) -ge 1)
$leafO = (All-Leaves $treeO)[0]
# THE assert: the switch reached the HELLO, so the app no longer reads a promise.
if ($NegativeControl) {
    Say 'NEGATIVE CONTROL: asserting the kill-switched agent still advertised the handoff - this run MUST fail'
    Assert "O4 the agent is reported as handoff-capable (inverted)" `
        (Wait-LogMatch $logO 'agent upgrade check: stale.*handoff-capable=true' 25)
} else {
    Assert "O4 the agent is reported as NOT handoff-capable" `
        (Wait-LogMatch $logO 'agent upgrade check: stale with live sessions.*handoff-capable=false' 25)
}
Assert "O5 ... and the app takes the legacy leave-alone, not the stand-down" `
    (Wait-LogMatch $logO 'agent upgrade check: stale with live sessions, but protocol-compatible; leaving it alone' 25)
Assert "O6 the stand-down for a self-replacement was never logged" `
    ((Read-AppLog $logO) -notmatch 'replacing itself without losing any session')
Assert "O7 no confirmation was raised (T1056: a build gap is not the user's problem)" `
    ((Wait-Dialog $appPidO 15) -eq [IntPtr]::Zero)
Assert "O8 the app attempted no destructive restart of its own" `
    ((Read-AppLog $logO) -notmatch 'agent restart: begin')
# The supervisor half, still holding: several intervals pass with the force seam
# armed, and the agent does not replace itself. Wait-AgentPid answers the
# CURRENT pid when no other one turns up, so "unchanged" is the pass.
$agentO2 = Wait-AgentPid $tmp 12 $agentO
Assert "O9 the kill-switched agent did NOT replace itself (same pid)" `
    ($agentO2 -eq $agentO -and (Get-RunAgents $tmp).Count -eq 1)
if ($agentO2 -ne $agentO) {
    (Read-AppLog $logO) -split "`n" | Where-Object { $_ -match 'agent' } | Select-Object -Last 25 | ForEach-Object { Say "      | $_" }
}
Assert "O10 the live pane is still responsive" (Test-PaneResponsive $tmp $leafO.id 'o' 20)
$env:GHOZTTY_AGENT_NO_HANDOFF = $null
$env:GHOZTTY_AGENT_HANDOFF_FORCE = $null
$env:GHOZTTY_AGENT_HANDOFF_INTERVAL_MS = $null
$env:GHOZTTY_AGENT_BUNDLED_VERSION = $null
$env:GHOSTTY_LOCAL_AGENT_BIN = $AgentExe
Stop-TestProcs

# ============================================================================
Say "== Q: T3253 - an agent too old to see an in-app update is not trusted to replace itself"
# ============================================================================
# The user's box on 2026-11-19: an agent built before T3251 advertised
# agent_handoff, could not see the in-app updater's renamed sideline, and the
# app stood down ("replacing itself") at every launch with no row, no bound and
# no end. Such an agent advertises agent_handoff WITHOUT agent_handoff_rename,
# which is exactly what the T469 suppression seam makes this tree's agent say.
# Arm M is the negative control: same holder-backed world with both strings,
# and the stand-down line.
if ($Release) {
    Skip "Q1-Q8 T3253 old-generation arm" 'GHOZTTY_AGENT_BUNDLED_VERSION is debug-only; arm M carries the release shape'
} else {
    $env:GHOZTTY_AGENT_PTY_HOLDER = '1'
    $env:GHOSTTY_LOCAL_AGENT_BIN = $AgentExe
    $env:GHOZTTY_AGENT_BUNDLED_VERSION = $FAKE_NEW
    $env:GHOSTTY_AGENT_SUPPRESS_CAPS = 'agent_handoff_rename'
    $appPidQ = Start-App $tmp 't3253-oldgen'
    $logQ = $script:AppLog
    Assert "Q1 the GUI came up$(Launch-Miss $appPidQ)" ($appPidQ -ne 0)
    $agentQ = Wait-AgentPid $tmp
    Assert "Q2 an agent is running for this run$(Agent-Miss $appPidQ $agentQ)" ($agentQ -ne 0)
    $treeQ = Wait-Panes $tmp 'q0' 1
    Assert "Q3 it has a live session" ((Leaf-Count $treeQ) -ge 1)
    $leafQ = (All-Leaves $treeQ)[0]
    if ($NegativeControl) {
        Say 'NEGATIVE CONTROL: asserting the T907-era agent was trusted to replace itself - this run MUST fail'
        Assert "Q4 the app stood down for the old agent (inverted)" `
            (Wait-LogMatch $logQ 'agent upgrade check: stale, but the agent is replacing itself' 25)
    } else {
        Assert "Q4 the old agent is reported as NOT handoff-capable" `
            (Wait-LogMatch $logQ 'agent upgrade check: stale with live sessions.*0 of them legacy, handoff-capable=false' 25)
    }
    Assert "Q5 ... so the app takes the legacy leave-alone" `
        (Wait-LogMatch $logQ 'agent upgrade check: stale with live sessions, but protocol-compatible; leaving it alone' 25)
    Assert "Q6 the waiting update is surfaced as a menu row (when_idle)" `
        (Wait-LogMatch $logQ 'agent update affordance: shown \(when_idle\)' 10)
    Assert "Q7 the 'replacing itself' stand-down was never logged" `
        ((Read-AppLog $logQ) -notmatch 'replacing itself without losing any session')
    Assert "Q8 nothing was restarted, no dialog, the pane still answers" `
        (((Read-AppLog $logQ) -notmatch 'agent restart: begin') -and
         ((Wait-Dialog $appPidQ 10) -eq [IntPtr]::Zero) -and
         (Test-PaneResponsive $tmp $leafQ.id 'q' 20))
    $env:GHOSTTY_AGENT_SUPPRESS_CAPS = $null
    $env:GHOZTTY_AGENT_BUNDLED_VERSION = $null
    Stop-TestProcs
}

# ============================================================================
Say "== R: T3253 - a stand-down whose agent never replaces itself turns overdue and shows the row"
# ============================================================================
# The general bound behind arm Q. The agent is handoff-capable on every string
# and every session is holder-backed, so the app stands down - but the agent
# runs from its canonical name with no newer build beside it, so its own
# supervisor has nothing to hand off to and never moves. Before T3253 that
# stand-down lasted until the next launch re-stood-down. Now the app looks
# again past the bound (8s here via GHOZTTY_AGENT_HANDOFF_OVERDUE_MS, ten
# minutes in a real build) and, finding the same build, says so and shows the
# waiting-update row. Arm M is the control the other way: there the agent
# DOES replace itself inside the bound, and no overdue line is ever logged.
if ($Release) {
    Skip "R1-R9 T3253 overdue arm" 'GHOZTTY_AGENT_HANDOFF_OVERDUE_MS and the bundled-stamp hook are debug-only'
} else {
    $env:GHOZTTY_AGENT_PTY_HOLDER = '1'
    $env:GHOZTTY_AGENT_HANDOFF_INTERVAL_MS = '2000'
    $env:GHOSTTY_LOCAL_AGENT_BIN = $AgentExe
    $env:GHOZTTY_AGENT_BUNDLED_VERSION = $FAKE_NEW
    $env:GHOZTTY_AGENT_HANDOFF_OVERDUE_MS = '8000'
    $appPidR = Start-App $tmp 't3253-overdue'
    $logR = $script:AppLog
    Assert "R1 the GUI came up$(Launch-Miss $appPidR)" ($appPidR -ne 0)
    $agentR = Wait-AgentPid $tmp
    Assert "R2 an agent is running for this run$(Agent-Miss $appPidR $agentR)" ($agentR -ne 0)
    $treeR = Wait-Panes $tmp 'r0' 1
    Assert "R3 it has a live session" ((Leaf-Count $treeR) -ge 1)
    $leafR = (All-Leaves $treeR)[0]
    Assert "R4 the app first STOOD DOWN for a capable, fully holder-backed agent" `
        (Wait-LogMatch $logR 'agent upgrade check: stale, but the agent is replacing itself.*handoff-capable=true' 30)
    if ($NegativeControl) {
        Say 'NEGATIVE CONTROL: asserting the stand-down never turned overdue - this run MUST fail'
        Assert "R5 no overdue line within the bound (inverted)" `
            (-not (Wait-LogMatch $logR 'handoff overdue' 30))
    } else {
        Assert "R5 past the bound the app logged the handoff as OVERDUE (and which build)" `
            (Wait-LogMatch $logR 'agent upgrade check: handoff overdue - the agent said it was replacing itself \d+s ago and is still build .*\[handoff overdue check\]' 30)
    }
    Assert "R6 ... and the decision line names the overdue path" `
        (Wait-LogMatch $logR 'agent upgrade check: handoff overdue: the agent said it was replacing itself but the same build is still running' 10)
    Assert "R7 the waiting update is surfaced as a menu row (when_idle)" `
        (Wait-LogMatch $logR 'agent update affordance: shown \(when_idle\)' 10)
    $agentR2 = Wait-AgentPid $tmp 3 $agentR
    Assert "R8 the agent was left alone (same pid, no restart, no dialog)" `
        ($agentR2 -eq $agentR -and
         ((Read-AppLog $logR) -notmatch 'agent restart: begin') -and
         ((Wait-Dialog $appPidR 5) -eq [IntPtr]::Zero))
    Assert "R9 the live pane is still responsive" (Test-PaneResponsive $tmp $leafR.id 'r' 20)
    $env:GHOZTTY_AGENT_HANDOFF_OVERDUE_MS = $null
    $env:GHOZTTY_AGENT_HANDOFF_INTERVAL_MS = $null
    $env:GHOZTTY_AGENT_BUNDLED_VERSION = $null
    Stop-TestProcs
}
}  # ====================================== end of arms O-R ================

} catch {
    # T1511: the foreground-leak checks below are part of this run too, so this
    # try cannot END in `Complete-TestBody`. It SCORES its own throw instead -
    # the other half of the same rule: an unwind here can no longer reach a
    # green verdict or write a stamp.
    $script:failures++
    Say "  FAIL the run terminated: $($_.Exception.Message)"
    Say "       at $($_.InvocationInfo.ScriptLineNumber): $($_.InvocationInfo.Line.Trim())"
} finally {
    Remove-TestDesktop
    Stop-TestProcs
    $env:LOCALAPPDATA = $savedLocalAppData
    $env:GHOSTTY_LOCAL_AGENT_BIN = $savedAgentBin
    $env:GHOZTTY_AGENT_BUNDLED_VERSION = $savedOverride
    $env:GHOZTTY_AGENT_PROTO_VERSION = $savedProto
    $env:GHOZTTY_WHATS_NEW_VERSION = $savedNotesVersion
    $env:GHOZTTY_PIPE_SUFFIX = $savedPipe
    $env:GHOSTTY_AGENT_SUPPRESS_CAPS = $savedSuppress
    $env:GHOZTTY_AGENT_PTY_HOLDER = $savedHolder
    $env:GHOZTTY_AGENT_HANDOFF_FORCE = $savedForce
    $env:GHOZTTY_AGENT_HANDOFF_INTERVAL_MS = $savedInterval
    $env:GHOZTTY_AGENT_NO_HANDOFF = $savedNoHandoff
    $env:GHOZTTY_AGENT_INSTANCE = $savedInstance
    $env:GHOZTTY_URL_SCHEME = $savedScheme
    $env:GHOZTTY_PATH_SELFHEAL = $savedSelfheal
    $env:GHOZTTY_AGENT_HANDOFF_OVERDUE_MS = $savedOverdue
    $env:GHOZTTY_RESTORE_PACE_MS = $savedPace
    # The per-run root holds every arm's APP LOG, and a failing Wait-LogMatch
    # assert is answerable only from it - so a failure that needs the log costs a
    # whole second run today, with the evidence deleted again at the end of it.
    # Set GHOZTTY_TEST_KEEP_ROOT=1 to keep it (and print where it is); unset,
    # which is every CI and sweep run, this is byte-identical to before.
    if ($env:GHOZTTY_TEST_KEEP_ROOT -eq '1') {
        Say "KEEPING test root for inspection: $root"
    } else {
        Remove-Item -Recurse -Force $root -ErrorAction SilentlyContinue
    }
}

$fgSeen = @(Stop-TestForegroundWatch)
Say "foreground pids seen on the interactive desktop: $($fgSeen -join ' ')"
if (-not $Interactive -and $env:GHOZTTY_TEST_INTERACTIVE -ne '1') {
    # Get-TestLaunchedPids, not the live pid list: Remove-TestDesktop has run by
    # now and emptied the live one, which would score this against nothing.
    $launched = @(Get-TestLaunchedPids)
    Assert "G1 the foreground watcher actually sampled (negative control)" ($fgSeen.Count -gt 0)
    $leaked = @($launched | Where-Object { $fgSeen -contains $_ })
    Assert "G2 no test-desktop app ever became foreground on the interactive desktop" ($leaked.Count -eq 0)
}

# --- BYSTANDERS (T269/T772) --------------------------------------------------
# What the box looked like before, still looks like now. This is what makes a
# release-lineage run safe rather than merely intended to be: in that lineage the
# agents this script did not start are the USER'S, holding their live panes, and
# the `GhozttyAgent` autostart value is theirs too. A debug run asserts the same
# pair - it has never been in doubt there, which is exactly what makes it a
# control for the release run beside it.
$stillAlive = @(Get-Process -Id $bystandersBefore -ErrorAction SilentlyContinue |
    ForEach-Object { [int]$_.Id })
$goneBy = @($bystandersBefore | Where-Object { $stillAlive -notcontains $_ })
Assert "P1 bystander agents untouched (before: $($bystandersBefore.Count), gone: $($goneBy -join ' '))" `
    ($goneBy.Count -eq 0)
# T2053: and the other lane's app. Before this the teardown matched `*zig-out*`
# in the command line and killed every debug ghoztty on the box; lane B's apps
# died as `CRASHED 0xFFFFFFFF` in whatever script they belonged to.
Assert "P4 another tree's zig-out ghoztty.exe survived every teardown (pid $($otherLane.Id))" `
    (-not $otherLane.HasExited)
Stop-Process -Id $otherLane.Id -Force -ErrorAction SilentlyContinue
$null = $otherLane.WaitForExit(5000)
Remove-Item -Recurse -Force (Join-Path $env:TEMP "ghoztty-t2053-otherlane-$PID") -ErrorAction SilentlyContinue
# A RELEASE app writes the agent autostart Run value; its name carries the
# lineage suffix, so it can only ever be a NEW value beside the user's, never an
# overwrite of theirs. Both halves are measured, then ours is removed - a Run
# entry pointing into %TEMP% would try to start a deleted agent at every logon.
$runValuesAfter = Get-GhozttyRunValues
$clobbered = @($runValuesBefore.Keys | Where-Object {
    -not $runValuesAfter.ContainsKey($_) -or $runValuesAfter[$_] -ne $runValuesBefore[$_]
})
Assert "P2 the user's autostart Run values are untouched (changed: $($clobbered -join ' '))" `
    ($clobbered.Count -eq 0)
# T2917: Set-GhozttyTestIsolation redirected every autostart write to a private
# test key, so the real key must have gained nothing at all.
$addedRealRun = @($runValuesAfter.Keys | Where-Object { -not $runValuesBefore.ContainsKey($_) })
Assert "P3b nothing was added to the REAL Run key (redirect held; added: $($addedRealRun -join ' '))" ($addedRealRun.Count -eq 0)
foreach ($name in @($runValuesAfter.Keys | Where-Object { -not $runValuesBefore.ContainsKey($_) })) {
    Say "  this run added Run value '$name' -> removing it"
    Assert "P3 added Run value '$name' names a lineage of ours, not the user's" `
        ($name -like '*agentupg*')
    Remove-ItemProperty -Path $RunKey -Name $name -ErrorAction SilentlyContinue
}

# --- stamp (T783/T1037) ------------------------------------------------------
# This harness went 12 days red at HEAD because nothing tied an edit of the
# upgrade DECISION to a run of the only thing that measures it end to end.
# A clean green run stamps the code it covers; a red one leaves the stamp alone,
# so red stays due.
#
# Only the DEBUG run stamps. A -Release run skips the whole skew family by
# construction, and the standing harness rule is that a run with skipped sections
# is not the evidence a stamp stands for - it is additional evidence, in a
# lineage the debug run cannot reach.
Complete-TestBody
if ($script:failures -eq 0 -and -not $NegativeControl -and -not $Release -and -not $PacedOnly) {
    $repo = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $repo 'scripts\guard-due.ps1') `
        update -Guard agent-upgrade -Repo $repo 2>&1 | ForEach-Object { "  $_" }
}

Say ""
Write-TestVerdict -Pass $script:passes -Fail $script:failures -Skipped $script:skipped `
    -Label $(if ($Release) { 'AGENT-UPGRADE (RELEASE LINEAGE)' } else { 'AGENT-UPGRADE' })
