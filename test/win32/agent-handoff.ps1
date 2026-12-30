# T907 acceptance: the background session manager UPDATES ITSELF while you keep
# working - no dialog, no lost session.
#
# In the user's terms: a newer build of the process that keeps your terminal
# sessions alive lands on disk, and it takes it. Your panes keep running the same
# programs; nothing asks you anything; nothing closes. Before this, a box with one
# always-open pane could only adopt an agent fix by closing every session (the
# mandatory confirmation) or by rebooting - so in practice it stayed old (T662).
#
# The measurement that separates this from a restart is the SAME ONE T906 uses:
# the shell pid. A restart gives you a working pane with a NEW pid; a handoff
# gives you the same pid, because the shell never stopped - it lives in a
# per-session `--pty-host` holder (T905) that both agents talk to in turn.
#
# Sections:
#   A. Baseline. A holder-backed, agent-backed pane with a marker in its
#      scrollback, served by an agent running from `ghoztty-agent.exe.bak` -
#      exactly the shape every delivery leaves behind, since a running exe cannot
#      be overwritten and is renamed out of the way. `+sessions --agent --json`
#      must already report this agent as handoff-READY.
#   B. The handoff. A newer build sits at the canonical path; the agent spawns it,
#      waits for READY, and exits. Measured: the old agent process is GONE, a new
#      one is serving, and it is running the CANONICAL binary.
#   C. Nothing was lost. Same shell pid, same holder process, the marker from
#      section A still in the scrollback, and the pane answers fresh input.
#      T1001 carries session-relaunch-notify's arm M across THIS path too: arm M
#      measures the guarantee against a KILLED manager (the crash shape), and
#      the shape it exists for is this one - a graceful stand-down and a
#      DIFFERENT build adopting holders the previous one created. So a second,
#      commanded pane runs a long-lived recorded program, and C6-C10 assert it
#      is the same process afterwards, that no pane claims an interruption in
#      its banner or its own scrollback, and that the panes keep their session
#      ids.
#   D. ROLLBACK. First reject a non-agent, then deny the checkpoint after a
#      genuine successor reaches READY. The ORIGINAL agent must still be
#      serving and its pane must still work - the "never neither" property.
#   E. LAZY DRAIN. With holder-backed spawning off, every live session is one the
#      agent owns directly and CANNOT be carried across a process boundary. The
#      handoff must WAIT - not proceed, not give up - and `+sessions --agent`
#      must name the count that is holding it back.
#   F. SIDE-BY-SIDE (T4646). A real older-stamped Debug agent stays at its
#      original path. Only current.json changes and the GUI is relaunched.
#      Polling is slower than the entire test, so only the new app asking
#      for a check can get the successor serving in less than a minute.
#
# `-NegativeControl` inverts the seven handoff-specific arms (B1-B3, C1-C4) and
# nothing else, so a run that scores this build as NOT handing off is available on
# demand - and exactly those seven go red, which is what makes them teeth-checked
# rather than decorative.
#
# `-BreakHolders` (T1001) is the teeth check for the survival arms: it takes
# the holders down the moment the predecessor has retired, which is the
# regression they exist for - a stand-down that reaps its holders on the way
# out. Measured under it (2026-09-27): C1, C2, C6, C8, C9 and C10 go red. C8 and
# C9 are red because a holder reaped under a LIVE successor now leaves an
# interrupted session (T1771), so the pane that re-attaches says "Session
# interrupted" in its banner and its scrollback and names the command it did not
# re-run - before T1771 it was silently replaced by a fresh shell and both arms
# stayed green. C3 stays green: that pane paints the lost session's last screen
# above the notice (T922), so the marker is still there to read. The run exits 1
# by design and nothing is stamped.
#
# Hermetic: a per-run $env:LOCALAPPDATA, a private IPC endpoint (lib\Isolation),
# a per-run COPY of the agent under test (never the installed one), and only
# processes whose ExecutablePath is under that per-run directory - or the exe
# under test - are ever stopped.
#
#   powershell -NoProfile -File test\win32\agent-handoff.ps1
param(
    [string]$Exe = 'D:\git\ghoztty\zig-out\bin\ghoztty.exe',
    [string]$AgentExe = 'D:\git\ghoztty\zig-out\bin\ghoztty-agent.exe',
    [switch]$NegativeControl,
    [switch]$BreakHolders
)

$ErrorActionPreference = 'Continue'
. (Join-Path $PSScriptRoot 'lib\TestScore.ps1')

$script:passes = 0
$script:failures = 0
$script:skipped = 0

function Assert([string]$name, [bool]$cond) {
    if ($cond) { Write-Host "  PASS $name"; $script:passes++ }
    else { Write-Host "  FAIL $name" -ForegroundColor Red; $script:failures++ }
}
function Say($m) { Write-Host $m }

if (-not (Test-Path $Exe)) {
    Write-TestAssertedNothing -Label 'AGENT-HANDOFF' -Reason "exe not found: $Exe (build with: zig build -Dapp-runtime=win32 -Doptimize=Debug)"
}
if (-not (Test-Path $AgentExe)) {
    Write-TestAssertedNothing -Label 'AGENT-HANDOFF' -Reason "agent not found: $AgentExe (build with: zig build agent -Doptimize=Debug)"
}

. (Join-Path $PSScriptRoot 'lib\BuildMode.ps1')
Assert-GhozttyIsolatedBuild -Exe $Exe | Out-Null
. (Join-Path $PSScriptRoot 'lib\PaneLiveness.ps1')
. (Join-Path $PSScriptRoot 'lib\AgentLineage.ps1')

$root = Join-Path $env:TEMP "ghoztty-agent-handoff-$PID"
$tmp = Join-Path $root 'run'
$agentDir = Join-Path $root 'agentdir'
# The RUNNING agent's image, in the shape a delivery leaves it: renamed out of
# the way so the newer build could take the canonical name.
$runningAgent = Join-Path $agentDir 'ghoztty-agent.exe.bak'
# What a handoff would adopt.
$canonicalAgent = Join-Path $agentDir 'ghoztty-agent.exe'

$savedLocalAppData = $env:LOCALAPPDATA
$savedAgentBin = $env:GHOSTTY_LOCAL_AGENT_BIN
$savedHolderFlag = $env:GHOZTTY_AGENT_PTY_HOLDER
$savedForce = $env:GHOZTTY_AGENT_HANDOFF_FORCE
$savedInterval = $env:GHOZTTY_AGENT_HANDOFF_INTERVAL_MS

# --- process helpers: ONLY the binaries under test ---------------------------
#
# The running agent's image name is `ghoztty-agent.exe.bak`, so a `Name=` filter
# for `ghoztty-agent.exe` would walk straight past the very process this script
# is about. Matched on ExecutablePath under the per-run directory instead, which
# is also what keeps the user's installed agent (and its live sessions) out of
# reach of every Stop-Process below.
function Get-RunAgentProcs {
    return , @(Get-CimInstance Win32_Process -Filter "Name LIKE 'ghoztty-agent%'" |
        Where-Object { $_.ExecutablePath -and $_.ExecutablePath.StartsWith($agentDir, 'OrdinalIgnoreCase') })
}
function Get-TestApps {
    return , @(Get-CimInstance Win32_Process -Filter "Name='ghoztty.exe'" |
        Where-Object { $_.ExecutablePath -eq $Exe })
}
# The session manager: an agent process that is NOT a per-session holder.
function Get-TestAgents {
    return , @((Get-RunAgentProcs) | Where-Object { $_.CommandLine -notmatch '--pty-host' })
}
function Get-TestHolders {
    return , @((Get-RunAgentProcs) | Where-Object { $_.CommandLine -match '--pty-host' })
}
function Test-Alive([int]$procId) {
    if ($procId -le 0) { return $false }
    return $null -ne (Get-Process -Id $procId -ErrorAction SilentlyContinue)
}
# T1001: the commanded pane's recorded program. Its count is unique per run, so
# a ping left over from another run (or another harness's marker range) can
# neither satisfy nor spoil "the same process is still running".
$MARK_CMD = 5600 + ($PID % 89)
$CMD_REC = "ping -n $MARK_CMD 127.0.0.1"
function Get-MarkerPingPids {
    return , @(Get-CimInstance Win32_Process -Filter "Name='PING.EXE'" |
        Where-Object { $_.CommandLine -like "*-n $MARK_CMD *" } |
        ForEach-Object { [int]$_.ProcessId } | Sort-Object)
}
function Stop-MarkerPings {
    foreach ($p in (Get-MarkerPingPids)) { Stop-Process -Id $p -Force -ErrorAction SilentlyContinue }
}
function Stop-AppAndAgent {
    foreach ($p in (Get-TestApps)) { Stop-Process -Id $p.ProcessId -Force -ErrorAction SilentlyContinue }
    foreach ($p in (Get-TestAgents)) { Stop-Process -Id $p.ProcessId -Force -ErrorAction SilentlyContinue }
    Start-Sleep -Milliseconds 900
}
function Stop-Everything {
    Stop-AppAndAgent
    foreach ($p in (Get-TestHolders)) { Stop-Process -Id $p.ProcessId -Force -ErrorAction SilentlyContinue }
    Stop-MarkerPings
    Start-Sleep -Milliseconds 500
}
# T1540: put the fixture images back for the next arm - WAITING for the file to
# be free rather than copying blind. Stop-Process returns before a killed
# process's image is unmapped, and Defender scans a freshly written .exe, so a
# bare Copy-Item over the renamed image (or a silenced Remove-Item of the
# canonical one) raced the previous arm's processes: alone there was slack, in a
# suite sweep there was not, and the copy threw "being used by another process"
# and unwound the body with everything past it unmeasured. Bounded; returns a
# string naming what never came free ('' on success) so the caller ASSERTS it.
function Wait-RunAgentsGone([int]$timeoutSec = 30) {
    $deadline = (Get-Date).AddSeconds($timeoutSec)
    while ((Get-Date) -lt $deadline) {
        $left = Get-RunAgentProcs
        if ($left.Count -eq 0) { return $true }
        foreach ($p in $left) { Stop-Process -Id $p.ProcessId -Force -ErrorAction SilentlyContinue }
        Start-Sleep -Milliseconds 300
    }
    return ((Get-RunAgentProcs).Count -eq 0)
}
function Invoke-FixtureFileOp([scriptblock]$op, [int]$timeoutSec = 30) {
    $deadline = (Get-Date).AddSeconds($timeoutSec)
    $last = ''
    while ($true) {
        try { & $op; return '' } catch { $last = $_.Exception.Message }
        if ((Get-Date) -ge $deadline) { return $last }
        Start-Sleep -Milliseconds 400
    }
}
# The arm's starting shape: the binary under test at the RENAMED name, nothing
# at the canonical one.
function Set-AgentFixture {
    $why = @()
    if (-not (Wait-RunAgentsGone 30)) {
        $why += "agent processes still running from $agentDir"
    }
    $e = Invoke-FixtureFileOp { Copy-Item -LiteralPath $AgentExe -Destination $runningAgent -Force -ErrorAction Stop }
    if ($e) { $why += "copy to .bak: $e" }
    $e = Invoke-FixtureFileOp {
        if (Test-Path -LiteralPath $canonicalAgent) { Remove-Item -LiteralPath $canonicalAgent -Force -ErrorAction Stop }
    }
    if ($e) { $why += "remove canonical: $e" }
    return ($why -join '; ')
}
# The "delivery": a build lands at the canonical name.
function Set-CanonicalAgent([string]$source) {
    return (Invoke-FixtureFileOp { Copy-Item -LiteralPath $source -Destination $canonicalAgent -Force -ErrorAction Stop })
}

function Wait-NewAgent($excludePids, $timeoutSec = 45) {
    $excludePids = @($excludePids | ForEach-Object { [int]$_ })
    $deadline = (Get-Date).AddSeconds($timeoutSec)
    while ((Get-Date) -lt $deadline) {
        $fresh = @((Get-TestAgents) | Where-Object { $excludePids -notcontains [int]$_.ProcessId })
        if ($fresh.Count -gt 0) { return $fresh[0] }
        Start-Sleep -Milliseconds 400
    }
    return $null
}

# --- CLI plumbing (T1238: on the test desktop; the harness captures both
# --- handles to a file, which is what the old `cmd /c` redirect was for -
# --- ghoztty.exe is GUI-subsystem and writes nothing to a PowerShell pipe) ----

function Run-Cli([string]$argsLine, [string]$out, [int]$timeoutSec = 15) {
    $argv = @($argsLine -split '\s+' | Where-Object { $_ -ne '' })
    $r = Invoke-OnTestDesktop -Exe $Exe -Arguments $argv -TimeoutSec $timeoutSec
    $text = if ($null -ne $r.Output) { $r.Output } else { '' }
    [System.IO.File]::WriteAllText($out, $text)
    if ($r.TimedOut) { return $null }
    return $r.ExitCode
}
function Run-CliArgs([string[]]$argv, [string]$out, [int]$timeoutSec = 15) {
    return Run-Cli ($argv -join ' ') $out $timeoutSec
}
function Out-Text([string]$f) { if (Test-Path $f) { return (Get-Content $f -Raw) } return '' }

function Get-Sessions([string]$tag) {
    $code = Run-Cli '+sessions --json' "$tmp\sess-$tag.json" 12
    if ($code -ne 0) { return @() }
    try { $rows = (Out-Text "$tmp\sess-$tag.json") | ConvertFrom-Json } catch { return @() }
    if ($null -eq $rows) { return @() }
    return @($rows)
}
function Get-AgentReport([string]$tag) {
    $code = Run-Cli '+sessions --agent --json' "$tmp\agent-$tag.json" 12
    if ($code -ne 0) { return $null }
    try { return ((Out-Text "$tmp\agent-$tag.json") | ConvertFrom-Json) } catch { return $null }
}
function Alive-Rows($rows) { return , @($rows | Where-Object { $_.alive -eq $true }) }
function Wait-AliveCount([string]$tag, [int]$target, [int]$timeoutSec = 45) {
    $deadline = (Get-Date).AddSeconds($timeoutSec)
    $rows = @()
    while ((Get-Date) -lt $deadline) {
        $rows = Get-Sessions $tag
        if ((Alive-Rows $rows).Count -ge $target) { return , $rows }
        Start-Sleep -Milliseconds 600
    }
    return , $rows
}
function Leaves-Of($node) {
    if ($null -eq $node) { return @() }
    if ($node.type -eq 'leaf') { return @($node.terminal) }
    if ($node.type -eq 'split') { return @(Leaves-Of $node.left) + @(Leaves-Of $node.right) }
    return @()
}
function Windows-Of($tree) {
    if ($null -eq $tree) { return @() }
    if ($null -ne $tree.data) { return @($tree.data.windows) }
    return @($tree.windows)
}
function All-Leaves($tree) {
    $acc = @()
    foreach ($w in (Windows-Of $tree)) { foreach ($t in @($w.tabs)) { $acc += Leaves-Of $t.splits } }
    return , $acc
}
function Get-Tree([string]$tag) {
    $rc = Run-Cli '+list --json' "$tmp\list-$tag.json" 12
    if ($rc -ne 0) { return $null }
    try { return ((Out-Text "$tmp\list-$tag.json") | ConvertFrom-Json) } catch { return $null }
}
# `Test-PaneLive`, retried with a FRESH token each time.
#
# Not padding, and not a longer timeout in disguise: the probe SENDS ONCE and
# then polls, so a send that lands while the app is rebuilding its windows in
# place is typed into a surface that is about to be destroyed - and no amount of
# polling afterwards can make those keystrokes reappear. That rebuild is exactly
# what a handoff triggers (the link drops, the app settles for 5s, then replaces
# every agent-backed leaf), and the assertions before this one all complete in
# less time than the settle window. Measured: the pane answered a hand-typed
# token seconds later, while the one-shot probe had already given up.
function Test-PaneLiveRetry([string]$target, [string]$tag, [int]$attempts = 5, [int]$perAttemptSec = 25) {
    for ($i = 1; $i -le $attempts; $i++) {
        if (Test-PaneLive -Exe $Exe -Target $target -Tmp $tmp -Tag "$tag$i" -TimeoutSec $perAttemptSec) { return $true }
    }
    return $false
}

function Read-PaneText([string]$target, [string]$tag) {
    $rc = Run-Cli "+read --name=$target --lines=2000" "$tmp\read-$tag.txt" 12
    if ($rc -ne 0) { return '' }
    return ((Out-Text "$tmp\read-$tag.txt") -replace "`0", '' -replace '\s', '')
}

# Launch the app and wait until it answers IPC AND a session manager is up.
# Returns @{ App = <pid>; Agent = <proc> }.
#
# `stateTag` gives the section its OWN `%LOCALAPPDATA%`, and that is not tidiness:
# the app persists a session layout there, so a second section launched over the
# first one's state RESTORES that layout - and the pane this section then splits
# off is a restored TOMBSTONE with no live shell behind it. Every "the pane still
# works" assertion downstream would then be measuring the wrong pane, which is
# how the drain arm managed to observe zero live sessions on a box with a window
# open.
#
# persistence: on (default) - every call gets a state dir of its OWN
# ($env:LOCALAPPDATA = state-<tag>), which is precisely how this helper keeps one
# launch from restoring the previous one's layout.
function Start-AppAndWait([string]$title, [string]$paneName, [string]$stateTag, [int]$timeoutSec = 60) {
    $state = Join-Path $root "state-$stateTag"
    New-Item -ItemType Directory -Force $state | Out-Null
    $env:LOCALAPPDATA = $state

    $before = @((Get-TestAgents) | ForEach-Object { [int]$_.ProcessId })
    [void](Start-OnTestDesktop -Exe $Exe -Arguments @(
        "--title=$title", '--window-width=100', '--window-height=30'))

    $appPid = 0
    $deadline = (Get-Date).AddSeconds($timeoutSec)
    while ((Get-Date) -lt $deadline) {
        $rc = Run-Cli '+list --json' "$tmp\list-boot.json" 10
        if ($rc -eq 0 -and (Out-Text "$tmp\list-boot.json") -match '\S') {
            $app = @((Get-TestApps) | Where-Object { $_.CommandLine -like "*$title*" })
            if ($app.Count -ge 1) { $appPid = [int]$app[0].ProcessId; break }
        }
        Start-Sleep -Milliseconds 600
    }
    if ($appPid -le 0) { return @{ App = 0; Agent = $null } }

    # Name a pane so +send-keys / +read have a stable target across the agent
    # swap (pane names are the APP's, and the app never restarts here).
    $firstId = $null
    foreach ($lf in (All-Leaves (Get-Tree 'boot'))) { if (-not $firstId) { $firstId = $lf.id } }
    if ($firstId) {
        Run-Cli "+split --pane=$firstId --name=$paneName --direction=right" "$tmp\split.txt" 20 | Out-Null
    } else {
        Run-Cli "+new-window --name=$paneName" "$tmp\newwin.txt" 20 | Out-Null
    }
    return @{ App = $appPid; Agent = (Wait-NewAgent $before $timeoutSec) }
}

function New-StaleAgent {
    # F needs a genuinely stale agent, not FORCE (which deliberately bypasses
    # the comparison) or the app's bundled-stamp hook. Build BEFORE redirecting
    # LOCALAPPDATA; always let Zig's cache check the twin against these sources.
    $repo = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
    $cache = $env:ZIG_GLOBAL_CACHE_DIR
    Push-Location $repo
    try {
        $env:ZIG_GLOBAL_CACHE_DIR = Join-Path ([IO.Path]::GetPathRoot($repo)) 'zig-global-cache'
        & zig build agent -Dapp-runtime=win32 -Doptimize=Debug "-Dagent-version=$staleStamp" --prefix $twin
        if ($LASTEXITCODE -ne 0) { throw "older Debug agent build failed: $LASTEXITCODE" }
    } finally {
        Pop-Location
        $env:ZIG_GLOBAL_CACHE_DIR = $cache
    }
}

$staleStamp = '20200101-1111111111'
$twin = Join-Path $root 'stale'
$staleAgent = Join-Path $twin 'bin\ghoztty-agent.exe'
New-StaleAgent
Assert-GhozttyIsolatedAgent -Exe $staleAgent | Out-Null
Assert-GhozttyIsolatedAgent -Exe $AgentExe | Out-Null

try {
    New-Item -ItemType Directory -Force $tmp | Out-Null
    New-Item -ItemType Directory -Force $agentDir | Out-Null
    # A placeholder until the first section claims its own state dir: the
    # isolation probe below needs SOME LOCALAPPDATA, and it must not be the
    # user's.
    $env:LOCALAPPDATA = Join-Path $root 'state-boot'
    New-Item -ItemType Directory -Force $env:LOCALAPPDATA | Out-Null
    # THE test fixture: the app spawns the RENAMED copy, so from inside that
    # process "the newer build on disk" is the canonical name beside it. A-E
    # use identical copies and FORCE; only F uses an older-stamped twin.
    #
    # The canonical name is deliberately NOT created yet. A delivery lands while
    # the agent is already running, and the baseline below has to be measurable
    # before anything moves - with the file already there, the supervisor's first
    # tick would hand off before there was a pane to measure.
    Copy-Item -LiteralPath $AgentExe -Destination $runningAgent -Force
    Remove-Item -LiteralPath $canonicalAgent -Force -ErrorAction SilentlyContinue
    $env:GHOSTTY_LOCAL_AGENT_BIN = $runningAgent
    # Holder-backed is the DEFAULT since T909 - clear an inherited opt-out
    # rather than setting the flag, so this measures what a real box does.
    Remove-Item env:GHOZTTY_AGENT_PTY_HOLDER -ErrorAction SilentlyContinue
    $env:GHOZTTY_AGENT_HANDOFF_FORCE = '1'
    $env:GHOZTTY_AGENT_HANDOFF_INTERVAL_MS = '2000'

    . (Join-Path $PSScriptRoot 'lib\Isolation.ps1')
    [void](Set-GhozttyTestIsolation -Tag 'hndof907')
    Assert-GhozttyPrivateEndpoint -Exe $Exe

    # T1238: the GUI and every CLI call below start on a background test desktop,
    # so this script no longer throws a window across the user's screen.
    . (Join-Path $PSScriptRoot 'lib\TestDesktop.ps1')
    $td = New-TestDesktop
    Stop-Everything

    # ========================================================================
    Say "== A: baseline - a holder-backed pane served by a RENAMED agent image"
    # ========================================================================
    $pane = 't907p'
    $boot = Start-AppAndWait 't907-handoff' $pane 'a' 60
    $appPid = [int]$boot.App
    Assert 'A1 premise: the app is up and answering IPC' ($appPid -gt 0)
    if ($appPid -le 0) { Write-TestVerdict -Label 'AGENT-HANDOFF' -Pass $script:passes -Fail $script:failures -Skipped $script:skipped }
    Assert-GhozttyIsolated -Exe $Exe

    $agentA = $boot.Agent
    Assert 'A2 premise: a session manager is running' ($null -ne $agentA)
    if ($null -eq $agentA) { Write-TestVerdict -Label 'AGENT-HANDOFF' -Pass $script:passes -Fail $script:failures -Skipped $script:skipped }
    $agentPidA = [int]$agentA.ProcessId
    Assert 'A3 premise: it is running the RENAMED image, as it is after any delivery' (
        [string]$agentA.ExecutablePath -eq $runningAgent)

    $paneLeaf = $null
    $deadline = (Get-Date).AddSeconds(45)
    while ((Get-Date) -lt $deadline) {
        $lv = @((All-Leaves (Get-Tree 'a')) | Where-Object { $_.name -eq $pane })
        if ($lv.Count -eq 1 -and $lv[0].session_id) { $paneLeaf = $lv[0]; break }
        Start-Sleep -Milliseconds 700
    }
    Assert 'A4 the named pane exists and is agent-backed (it carries a session id)' ($null -ne $paneLeaf)
    $sessionId = if ($paneLeaf) { [string]$paneLeaf.session_id } else { '' }

    $rowsA = Wait-AliveCount 'a' 1 45
    $shellPidA = 0
    foreach ($r in (Alive-Rows $rowsA)) { if ([string]$r.id -eq $sessionId) { $shellPidA = [int]$r.pid } }
    Assert 'A5 the agent roster reports a shell pid for that session' ($shellPidA -gt 0)

    $holdersA = Get-TestHolders
    $holderPid = if ($holdersA.Count -ge 1) { [int]$holdersA[0].ProcessId } else { 0 }
    Assert 'A6 the session is holder-backed (its shell can outlive the manager)' ($holderPid -gt 0)

    # The report a user would run to ask "what will an update cost me?". It must
    # already say: nothing.
    $repA = Get-AgentReport 'a'
    Assert 'A7 +sessions --agent reports this agent as handoff-READY, with an empty drain' (
        $null -ne $repA -and [string]$repA.handoff -eq 'ready' -and [int]$repA.legacy_sessions -eq 0)

    $marker = "T907MARK$PID" + "Z"
    Run-CliArgs @('+send-keys', "--target=$pane", 'echo', 'Space', $marker, 'Enter') "$tmp\keys-a.txt" 12 | Out-Null
    $sawMarker = $false
    $deadline = (Get-Date).AddSeconds(30)
    while ((Get-Date) -lt $deadline) {
        $txt = Read-PaneText $pane 'a'
        if (([regex]::Matches($txt, [regex]::Escape($marker))).Count -ge 2) { $sawMarker = $true; break }
        Start-Sleep -Milliseconds 700
    }
    Assert 'A8 the pane is LIVE and the marker is in its scrollback' $sawMarker

    # T1001: the commanded pane - a long-lived recorded program that must still
    # be running, as the same process, once the newer build has taken over. Its
    # own window, and `--command=` carries its own quotes because Run-Cli splits
    # on whitespace and the test desktop rejoins unquoted tokens with spaces.
    $cmdPane = 't1001c'
    Run-CliArgs @('+new-window', '--target=t1001w', "--name=$cmdPane", "--command=`"$CMD_REC`"") "$tmp\newwin-cmd.txt" 25 | Out-Null
    $pingPidsA = @()
    $deadline = (Get-Date).AddSeconds(30)
    while ((Get-Date) -lt $deadline) {
        $pingPidsA = Get-MarkerPingPids
        if ($pingPidsA.Count -ge 1) { break }
        Start-Sleep -Milliseconds 500
    }
    Assert "A9 the commanded pane is running '$CMD_REC'" ($pingPidsA.Count -ge 1)

    # Session ids BEFORE, so "the same session" is a comparison rather than a
    # vibe - for every pane, not just the one A4 named.
    $sidA = @{}
    $leavesA = @()
    $deadline = (Get-Date).AddSeconds(30)
    while ((Get-Date) -lt $deadline) {
        $leavesA = @((All-Leaves (Get-Tree 'a9')) | Where-Object { $_.name -eq $pane -or $_.name -eq $cmdPane })
        if ($leavesA.Count -eq 2 -and @($leavesA | Where-Object { -not $_.session_id }).Count -eq 0) { break }
        Start-Sleep -Milliseconds 600
    }
    foreach ($lf in $leavesA) { $sidA[[string]$lf.name] = [string]$lf.session_id }
    Assert "A10 both panes are agent-backed ('$($sidA[$pane])', '$($sidA[$cmdPane])')" (
        [string]$sidA[$pane] -ne '' -and [string]$sidA[$cmdPane] -ne '')
    # Re-snapshot: the commanded pane brought a holder of its own, and C2 counts.
    $holdersA = Get-TestHolders
    Assert "A11 both sessions are holder-backed ($($holdersA.Count) holders)" ($holdersA.Count -ge 2)

    # ========================================================================
    Say "== B: the handoff - the agent adopts the newer build on its own"
    # ========================================================================
    # The delivery: a newer build lands under the canonical name while the agent
    # is serving. Nobody kills anything and nobody is asked - the supervisor
    # thread inside the running agent notices it, spawns it, waits for READY and
    # exits.
    Assert 'B0 premise: no handoff happened before the newer build existed' (Test-Alive $agentPidA)
    $fixB = Set-CanonicalAgent $AgentExe
    Assert "B0b fixture: the newer build landed at the canonical name ($fixB)" ($fixB -eq '')

    $agentB = Wait-NewAgent @($agentPidA) 90
    $handedOff = ($null -ne $agentB)
    if ($NegativeControl) { $handedOff = -not $handedOff }
    Assert 'B1 a successor session manager took over, with nobody asked' $handedOff

    $oldGone = $false
    $deadline = (Get-Date).AddSeconds(30)
    while ((Get-Date) -lt $deadline) {
        if (-not (Test-Alive $agentPidA)) { $oldGone = $true; break }
        Start-Sleep -Milliseconds 500
    }
    if ($NegativeControl) { $oldGone = -not $oldGone }
    Assert 'B2 the predecessor exited (it retired only AFTER the successor was up)' $oldGone

    if ($BreakHolders) {
        Say '  TEETH CHECK (-BreakHolders): reaping the holders as the predecessor retires - C1/C2/C3/C6/C10 MUST go red'
        foreach ($h in $holdersA) { Stop-Process -Id $h.ProcessId -Force -ErrorAction SilentlyContinue }
        Start-Sleep -Seconds 2
    }

    $fromCanonical = ($null -ne $agentB -and [string]$agentB.ExecutablePath -eq $canonicalAgent)
    if ($NegativeControl) { $fromCanonical = -not $fromCanonical }
    Assert 'B3 the successor is running the NEWER binary, not the renamed one' $fromCanonical

    # ========================================================================
    Say "== C: nothing was lost - same shell, same holder, same scrollback"
    # ========================================================================
    # Guarded on B, and that is not bookkeeping: every assertion below is "the
    # thing that was here before is still here", which is trivially true when
    # NOTHING HAPPENED. Without this, a build that never hands off scores a clean
    # section C - the exact false pass this script exists to make impossible.
    if (-not $NegativeControl -and ($null -eq $agentB)) {
        Write-Host "  SKIP C: no handoff took place, so 'nothing was lost' would measure nothing" -ForegroundColor Yellow
        $script:failures++
        $script:skipped++
        Write-TestVerdict -Label 'AGENT-HANDOFF' -Pass $script:passes -Fail $script:failures -Skipped $script:skipped
    }

    $rowsC = Wait-AliveCount 'c' 1 60
    $shellPidC = 0
    foreach ($r in (Alive-Rows $rowsC)) { if ([string]$r.id -eq $sessionId) { $shellPidC = [int]$r.pid } }

    # THE assertion. A restart gives a working pane with a DIFFERENT pid; only a
    # handoff gives the same one, because the shell never stopped.
    $kept = ($shellPidA -gt 0 -and $shellPidC -eq $shellPidA -and (Test-Alive $shellPidA))
    if ($NegativeControl) { $kept = -not $kept }
    Assert 'C1 the session is alive under the NEW manager with the SAME shell pid' $kept

    $sameHolder = ((Test-Alive $holderPid) -and (Get-TestHolders).Count -eq $holdersA.Count)
    if ($NegativeControl) { $sameHolder = -not $sameHolder }
    Assert 'C2 the same holder is still serving it (no second shell was spawned)' $sameHolder

    $txtC = ''
    $deadline = (Get-Date).AddSeconds(40)
    while ((Get-Date) -lt $deadline) {
        $txtC = Read-PaneText $pane 'c'
        if ($txtC -match [regex]::Escape($marker)) { break }
        Start-Sleep -Milliseconds 700
    }
    $keptText = ($txtC -match [regex]::Escape($marker))
    if ($NegativeControl) { $keptText = -not $keptText }
    Assert 'C3 the pre-handoff marker is still in the pane scrollback' $keptText

    $noDivider = ($txtC -notmatch 'sessionrestarted')
    if ($NegativeControl) { $noDivider = -not $noDivider }
    Assert 'C4 no "session restarted" divider was drawn (nothing restarted)' $noDivider

    $liveC = Test-PaneLiveRetry $pane 'C'
    Assert 'C5 the pane is LIVE under the new manager (fresh input round-trips)' $liveC
    if (-not $liveC) {
        # Say WHAT was there instead. "The pane is dead" and "there is no pane by
        # that name any more" are different defects with different fixes, and a
        # bare red arm sends the next reader hunting through the wrong half.
        Say "    diagnostic: leaves seen ->"
        foreach ($lf in (All-Leaves (Get-Tree 'cdiag'))) {
            Say "      id=$($lf.id) name=$($lf.name) session=$($lf.session_id)"
        }
        Run-CliArgs @('+send-keys', "--target=$pane", 'echo', 'Space', 'CDIAG', 'Enter') "$tmp\keys-cdiag.txt" 12 | Out-Null
        Say "    diagnostic: +send-keys said -> $((Out-Text "$tmp\keys-cdiag.txt") -replace '\s+', ' ')"
        Start-Sleep -Seconds 6
        $diagTxt = Read-PaneText $pane 'cdiag'
        Say "    diagnostic: CDIAG hits -> $(([regex]::Matches($diagTxt, 'CDIAG')).Count)"
        Say "    diagnostic: pane tail -> $($diagTxt.Substring([Math]::Max(0, $diagTxt.Length - 260)))"
        Say "    diagnostic: agent report -> $((Get-AgentReport 'cdiag' | ConvertTo-Json -Compress))"
    }

    # ---- T1001: arm M's assertions, across a genuine upgrade ----------------
    # THE assertion for the commanded pane: the user's program never stopped. A
    # re-execute would show the same marker under a brand new pid.
    $pingPidsC = Get-MarkerPingPids
    $survived = @($pingPidsC | Where-Object { $pingPidsA -contains $_ })
    Assert "C6 the recorded command is STILL RUNNING as the same process (before: $($pingPidsA -join ',') / after: $($pingPidsC -join ','))" (
        $pingPidsA.Count -ge 1 -and $survived.Count -eq $pingPidsA.Count)

    $leavesC = @()
    $deadline = (Get-Date).AddSeconds(45)
    while ((Get-Date) -lt $deadline) {
        $leavesC = @((All-Leaves (Get-Tree 'c6')) | Where-Object { $_.name -eq $pane -or $_.name -eq $cmdPane })
        if ($leavesC.Count -eq 2) { break }
        Start-Sleep -Milliseconds 600
    }
    Assert "C7 both panes are still listed after the upgrade ($($leavesC.Count))" ($leavesC.Count -eq 2)

    # Nothing told the user otherwise - neither the banner (a native overlay a
    # screen clear cannot reach) nor the pane's own scrollback.
    $bannersC = @($leavesC | ForEach-Object { [string]$_.banner }) -join ' | '
    Assert "C8 no pane banner claims the session was interrupted (banners: '$bannersC')" (
        $bannersC -notmatch 'Session interrupted')
    $noticed = @()
    foreach ($name in @($pane, $cmdPane)) {
        if ((Read-PaneText $name "c9-$name") -match 'sessioninterrupted') { $noticed += $name }
    }
    Assert "C9 no pane scrollback carries the interrupted notice ($($noticed -join ',') did)" ($noticed.Count -eq 0)

    $sidC = @{}
    foreach ($lf in $leavesC) { $sidC[[string]$lf.name] = [string]$lf.session_id }
    $sameSid = ([string]$sidA[$pane] -ne '' -and [string]$sidA[$cmdPane] -ne '' -and
        $sidC[$pane] -eq $sidA[$pane] -and $sidC[$cmdPane] -eq $sidA[$cmdPane])
    Assert "C10 both panes are on the SAME session ('$($sidA[$pane])' -> '$($sidC[$pane])', '$($sidA[$cmdPane])' -> '$($sidC[$cmdPane])')" $sameSid
    Stop-MarkerPings

    # ========================================================================
    Say "== D: rejection and rollback leave the ORIGINAL agent serving"
    # ========================================================================
    # A non-agent fails the endpoint probe. D6 below goes beyond that probe
    # and exercises rollback with a successor that really can report READY.
    Stop-Everything
    $fixD = Set-AgentFixture
    Assert "D0 fixture: the agent images were reset once the previous arm's processes let go ($fixD)" ($fixD -eq '')

    $paneD = 't907d'
    $bootD = Start-AppAndWait 't907-rollback' $paneD 'd' 60
    Assert 'D1 premise: the app came up for the rollback arm' ([int]$bootD.App -gt 0)
    $agentD = $bootD.Agent
    Assert 'D2 premise: a session manager is running' ($null -ne $agentD)
    $agentPidD = if ($agentD) { [int]$agentD.ProcessId } else { 0 }

    $fixD2 = Set-CanonicalAgent (Join-Path $env:SystemRoot 'System32\ping.exe')
    Assert "D2b fixture: the broken stand-in landed at the canonical name ($fixD2)" ($fixD2 -eq '')
    # Give the supervisor several intervals to try, fail and roll back.
    Start-Sleep -Seconds 12
    Assert 'D3 the ORIGINAL manager is still running after a failed handoff' (Test-Alive $agentPidD)
    Assert 'D4 no successor took over (it never reported READY, so nothing was handed over)' (
        @((Get-TestAgents) | Where-Object { [int]$_.ProcessId -ne $agentPidD }).Count -eq 0)
    Assert 'D5 its pane still works - "neither agent" never happened' (
        Test-PaneLiveRetry $paneD 'D')

    # Keep the roster readable but deny both overwriting it and replacing it
    # by rename. Do not unlock until the predecessor answers fresh input: an
    # eventual recovery after we let go is not proof of a safe rollback.
    $stateD = Get-GhozttyAgentStateDir -Root $env:LOCALAPPDATA -Exe $Exe
    $logD = Join-Path $stateD 'agent.log'
    $rosterD = [IO.File]::Open((Join-Path $stateD 'sessions.json'), 'Open', 'Read', 'Read')
    try {
        $fixD3 = Set-CanonicalAgent $AgentExe
        Assert "D6 fixture: a valid successor landed with the checkpoint locked ($fixD3)" ($fixD3 -eq '')
        $deferred = $false
        $deadline = (Get-Date).AddSeconds(30)
        while ((Get-Date) -lt $deadline) {
            if ((Out-Text $logD) -match " $agentPidD .*handoff deferred: incomplete checkpoint") {
                $deferred = $true
                break
            }
            if (-not (Test-Alive $agentPidD)) { break }
            Start-Sleep -Milliseconds 400
        }
        Assert 'D7 the predecessor explicitly deferred after a failed checkpoint' $deferred
        Assert 'D8 the original manager still serves a responsive pane before unlock' (
            $agentPidD -gt 0 -and (Test-PaneLiveRetry $paneD 'D8' 2) -and
            (Get-AgentReport 'd8').agent_pid -eq $agentPidD)
    } finally {
        $rosterD.Dispose()
    }

    # ========================================================================
    Say "== E: lazy drain - a session the agent owns directly holds it back"
    # ========================================================================
    Stop-Everything
    $fixE = Set-AgentFixture
    Assert "E0 fixture: the agent images were reset once the previous arm's processes let go ($fixE)" ($fixE -eq '')
    # Holder-backed spawning OFF: the agent owns this session's ConPTY itself,
    # and a ConPTY cannot be carried across a process boundary at any price.
    $env:GHOZTTY_AGENT_PTY_HOLDER = '0'

    $paneE = 't907e'
    $bootE = Start-AppAndWait 't907-drain' $paneE 'e' 60
    Assert 'E1 premise: the app came up for the drain arm' ([int]$bootE.App -gt 0)
    $agentE = $bootE.Agent
    Assert 'E2 premise: a session manager is running' ($null -ne $agentE)
    $agentPidE = if ($agentE) { [int]$agentE.ProcessId } else { 0 }
    [void](Wait-AliveCount 'e' 1 45)
    Assert 'E3 premise: the live session is NOT holder-backed' ((Get-TestHolders).Count -eq 0)

    $repE = Get-AgentReport 'e'
    Assert 'E4 +sessions --agent reports the handoff as DRAINING and names the count' (
        $null -ne $repE -and [string]$repE.handoff -eq 'draining' -and [int]$repE.legacy_sessions -ge 1)

    $fixE2 = Set-CanonicalAgent $AgentExe
    Assert "E4b fixture: the newer build landed at the canonical name ($fixE2)" ($fixE2 -eq '')
    Start-Sleep -Seconds 12
    Assert 'E5 the handoff WAITED - the same manager is still serving' (Test-Alive $agentPidE)
    Assert 'E6 no successor was spawned while a legacy session was live' (
        @((Get-TestAgents) | Where-Object { [int]$_.ProcessId -ne $agentPidE }).Count -eq 0)
    Assert 'E7 the pane is untouched by the waiting' (
        Test-PaneLiveRetry $paneE 'E')
    # ========================================================================
    Say '== F: current.json switches while the old image stays put (T4646)'
    # ========================================================================
    Stop-Everything
    $env:GHOZTTY_AGENT_PTY_HOLDER = $null
    $env:GHOZTTY_AGENT_HANDOFF_FORCE = $null
    $env:GHOZTTY_AGENT_HANDOFF_INTERVAL_MS = '300000'
    $oldDir = Join-Path $agentDir 'app-1.58.1'
    $newDir = Join-Path $agentDir 'app-1.60.11'
    # F5 must reject a highest-folder scan: this later build is staged only.
    $stagedDir = Join-Path $agentDir 'app-1.60.12'
    New-Item -ItemType Directory -Force -Path $oldDir,$newDir,$stagedDir | Out-Null
    Copy-Item -LiteralPath $AgentExe -Destination (Join-Path $stagedDir 'ghoztty-agent.exe') -ErrorAction Stop
    $oldImage = Join-Path $oldDir 'ghoztty-agent.exe'
    $newImage = Join-Path $newDir 'ghoztty-agent.exe'
    Copy-Item -LiteralPath $staleAgent -Destination $oldImage -ErrorAction Stop
    Copy-Item -LiteralPath $AgentExe -Destination $newImage -ErrorAction Stop
    $pointer = Join-Path $agentDir 'current.json'
    [IO.File]::WriteAllText($pointer, '{"version":"1.58.1"}')
    $env:GHOSTTY_LOCAL_AGENT_BIN = $oldImage
    $bootF = Start-AppAndWait 't4646-old' 't4646p' 'f' 60
    $oldPid = [int]$bootF.Agent.ProcessId
    Assert 'F1 a live pane is hosted by the original version' (
        $oldPid -gt 0 -and $bootF.Agent.ExecutablePath -eq $oldImage -and
        (Test-PaneLiveRetry 't4646p' 'F1' 2))
    $beforeF = Alive-Rows (Wait-AliveCount 'f' 2)
    $portFile = Join-Path (Get-GhozttyAgentStateDir -Root $env:LOCALAPPDATA -Exe $Exe) 'port.json'
    $pipeF = (Out-Text $portFile | ConvertFrom-Json).pipe
    $reportF = Get-AgentReport 'f'
    Assert 'F2 both shells are on the stale manager; staging a newer directory was not activation' (
        $beforeF.Count -ge 2 -and $pipeF -and $reportF.agent_pid -eq $oldPid -and
        $reportF.running -eq $staleStamp -and $reportF.handoff -eq 'ready')

    # Only the GUI goes away. A new GUI has to negotiate the check over the
    # existing connection, not cold-start an agent or send it a path to run.
    foreach ($app in (Get-TestApps)) {
        if ($app.ProcessId -eq $bootF.App) { Stop-Process -Id $app.ProcessId -Force -ErrorAction Stop }
    }
    Wait-Process -Id $bootF.App -Timeout 10 -ErrorAction SilentlyContinue
    Assert 'F3 predecessor still serves after GUI shutdown' ((Get-AgentReport 'f3').agent_pid -eq $oldPid)
    [IO.File]::WriteAllText("$pointer.next", '{"version":"1.60.11"}')
    $clock = [Diagnostics.Stopwatch]::StartNew()
    [IO.File]::Replace("$pointer.next", $pointer, "$pointer.previous")
    $env:GHOSTTY_LOCAL_AGENT_BIN = $newImage
    $logF = Join-Path $tmp 'new-app.log'
    # persistence: on - restore the live sessions across the version flip.
    [void](Start-OnTestDesktop -Exe $Exe -Arguments @('--title=t4646-new') -StdErr $logF)
    $switched = $false
    while ($clock.Elapsed.TotalSeconds -lt 60) {
        # Wait for the serving pid, NOT a transient --version probe.
        $afterF = Get-AgentReport 'f4'
        if ($afterF.agent_pid -gt 0 -and $afterF.agent_pid -ne $oldPid -and
            $afterF.status -eq 'current' -and -not (Test-Alive $oldPid)) {
            $switched = $clock.Elapsed.TotalSeconds -lt 60
            break
        }
        Start-Sleep -Milliseconds 400
    }
    Assert "F4 within 60s the new manager serves ($oldPid -> $($afterF.agent_pid), $($clock.Elapsed))" $switched
    if ($switched) {
        $serving = @((Get-TestAgents) | Where-Object { $_.ProcessId -eq $afterF.agent_pid })
        # A GUI recovery spawn also has the right path and can adopt holders.
        # Require the predecessor's GO receipt for this exact serving process.
        $handoffLog = Out-Text (Join-Path (Split-Path -Parent $portFile) 'agent.log')
        Assert 'F5 same pipe, activated image and a new build via the original manager' (
            $serving.Count -eq 1 -and $serving[0].ExecutablePath -eq $newImage -and
            $serving[0].CommandLine -match '--handoff-successor=' -and
            $handoffLog -match " $oldPid .*handoff: successor pid $($afterF.agent_pid) .* is taking over" -and
            $afterF.running -and $afterF.running -ne $staleStamp -and $pipeF -and
            (Out-Text $portFile | ConvertFrom-Json).pipe -eq $pipeF)
        $liveF = Alive-Rows (Get-Sessions 'f5')
        foreach ($old in $beforeF) {
            $same = @($liveF | Where-Object { $_.id -eq $old.id -and $_.pid -eq $old.pid })
            Assert "F6 session $($old.id) kept shell $($old.pid)" (
                $old.id -and $same.Count -eq 1 -and (Test-Alive $old.pid))
        }
        Assert 'F7 restored pane answers fresh input' (Test-PaneLiveRetry 't4646p' 'F7' 3)
        $textF = Out-Text $logF
        Assert 'F8 app saw a stale manager without an overdue handoff' (
            $textF -match 'agent upgrade check: stale' -and $textF -notmatch 'handoff overdue')
    }
    Complete-TestBody  # T1039: the run reached the end of its body
} finally {
    Stop-Everything
    Remove-TestDesktop | Out-Null
    $env:LOCALAPPDATA = $savedLocalAppData
    if ($null -ne $savedAgentBin) { $env:GHOSTTY_LOCAL_AGENT_BIN = $savedAgentBin }
    else { Remove-Item env:GHOSTTY_LOCAL_AGENT_BIN -ErrorAction SilentlyContinue }
    if ($null -ne $savedHolderFlag) { $env:GHOZTTY_AGENT_PTY_HOLDER = $savedHolderFlag }
    else { Remove-Item env:GHOZTTY_AGENT_PTY_HOLDER -ErrorAction SilentlyContinue }
    if ($null -ne $savedForce) { $env:GHOZTTY_AGENT_HANDOFF_FORCE = $savedForce }
    else { Remove-Item env:GHOZTTY_AGENT_HANDOFF_FORCE -ErrorAction SilentlyContinue }
    if ($null -ne $savedInterval) { $env:GHOZTTY_AGENT_HANDOFF_INTERVAL_MS = $savedInterval }
    else { Remove-Item env:GHOZTTY_AGENT_HANDOFF_INTERVAL_MS -ErrorAction SilentlyContinue }
    Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue
}

# --- stamp (T783) -----------------------------------------------------------
if ($script:failures -eq 0 -and -not $NegativeControl -and -not $BreakHolders) {
    $repo = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $repo 'scripts\guard-due.ps1') `
        update -Guard agent-handoff -Repo $repo 2>&1 | ForEach-Object { "  $_" }
}

Write-TestVerdict -Label 'AGENT-HANDOFF' -Pass $script:passes -Fail $script:failures -Skipped $script:skipped
