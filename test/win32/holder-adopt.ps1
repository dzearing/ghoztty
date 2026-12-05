# T906 acceptance: a restarted session manager RE-ADOPTS the shells that
# outlived it, instead of rebuilding them.
#
# In the user's terms: the background process that manages persistent terminal
# sessions can die - crash, be killed, be replaced by a newer build - and when
# it comes back your pane is still the SAME running program, with the same
# scrollback and nothing to redo.
#
# T905 made the first half true: the ConPTY, the shell and its kill-on-close job
# live in a per-session `--pty-host` holder that escapes the agent's job, so the
# shell survives. But a surviving shell nobody picks back up is just a leak.
# T906 is the picking up: at startup the agent reads `sessions.json`, dials each
# recorded holder, and re-attaches at the exact output offset its on-disk ring
# snapshot ends at.
#
# The measurement that separates this from what shipped before is ONE NUMBER:
# the shell pid. `test\win32\agent-recovery.ps1` section C asserts the shell
# pids are NEW after an agent kill - the children died with the agent and the
# replacement RELAUNCHed them. Here, with holders on, they must be THE SAME
# pids. Same pid = the process was never restarted = nothing was lost. A test
# that only checked "the pane works again" would pass on a relaunch, which is
# precisely the outcome this task exists to replace.
#
# Sections:
#   A. Baseline: a holder-backed, agent-backed pane, RESPONSIVE, with a marker
#      typed into its scrollback. Records the shell pid, the holder pid and the
#      holder control pipe the agent wrote to `sessions.json`.
#   B. Kill ONLY the session manager. The app stays up (same pid), the holder
#      and the shell survive - the T905 property this builds on.
#   C. ADOPTION. A replacement agent comes up (the app's in-place recovery) and:
#      the session is alive again with the SAME shell pid and the SAME holder,
#      the marker from section A is still in the scrollback, no "session
#      restarted" divider was drawn, and the pane answers fresh input.
#      C8-C10 (T1443): then a FRESH viewer - the app relaunched with no saved
#      layout - re-attaches the adopted session and still shows the marker,
#      which reached the on-disk ring before the restart (premise A9). That
#      is the manager's restored history, served as its scrollback repaint.
#   D. ORPHAN REAP. A holder that no session record names can never be reached
#      again by anybody, so a starting agent shuts it down. Forced rather than
#      waited for: stop the app and agent (leaving the holder alive), delete
#      `sessions.json`, relaunch. The holder must be gone.
#   E. LINEAGE BOUNDARY (T1594). An ownerless holder of ANOTHER
#      GHOZTTY_AGENT_INSTANCE lineage survives this lineage's sweep.
#   F. BUILD-MODE BOUNDARY (T1595). Two hand-bound decoy pipes that differ only
#      in the `-debug` segment: the debug sweep sends the debug-shaped one
#      SHUTDOWN (the control) and never dials the release-shaped one - the
#      shape of the user's own live holders.
#
# `-NegativeControl` inverts section C's adoption assertions and E3/F5, so a
# run that scores this build as NOT adopting is available on demand.
#
# Hermetic: a per-run $env:LOCALAPPDATA, a private IPC endpoint (lib\Isolation),
# GHOSTTY_LOCAL_AGENT_BIN pinned to the agent under test, and only processes
# whose ExecutablePath is the exe/agent under test are ever stopped - never the
# user's installed release, which owns their live sessions.
#
#   powershell -NoProfile -File test\win32\holder-adopt.ps1
param(
    [string]$Exe = 'D:\git\ghoztty\zig-out\bin\ghoztty.exe',
    [string]$AgentExe = 'D:\git\ghoztty\zig-out\bin\ghoztty-agent.exe',
    [switch]$NegativeControl
)

$ErrorActionPreference = 'Continue'
. (Join-Path $PSScriptRoot 'lib\TestScore.ps1')

$script:passes = 0
$script:failures = 0

function Assert([string]$name, [bool]$cond) {
    if ($cond) { Write-Host "  PASS $name"; $script:passes++ }
    else { Write-Host "  FAIL $name" -ForegroundColor Red; $script:failures++ }
}
function Say($m) { Write-Host $m }

if (-not (Test-Path $Exe)) {
    Write-TestAssertedNothing -Label 'HOLDER-ADOPT' -Reason "exe not found: $Exe (build with: zig build -Dapp-runtime=win32 -Doptimize=Debug)"
}
if (-not (Test-Path $AgentExe)) {
    Write-TestAssertedNothing -Label 'HOLDER-ADOPT' -Reason "agent not found: $AgentExe (build with: zig build agent -Doptimize=Debug)"
}

. (Join-Path $PSScriptRoot 'lib\BuildMode.ps1')
Assert-GhozttyIsolatedBuild -Exe $Exe | Out-Null
. (Join-Path $PSScriptRoot 'lib\PaneLiveness.ps1')
# T1239: every launch below - the GUI and the CLI verbs that talk to it - goes
# through the harness, so the windows land on a background desktop instead of
# across whatever the user is reading.
. (Join-Path $PSScriptRoot 'lib\TestDesktop.ps1')

# --- process helpers: ONLY ever the binaries under test ----------------------

function Get-TestApps {
    return , @(Get-CimInstance Win32_Process -Filter "Name='ghoztty.exe'" |
        Where-Object { $_.ExecutablePath -eq $Exe })
}
function Get-TestAgentProcs {
    return , @(Get-CimInstance Win32_Process -Filter "Name='ghoztty-agent.exe'" |
        Where-Object { $_.ExecutablePath -eq $AgentExe })
}
# The session manager itself: an agent process that is NOT a per-session holder
# (holders are the same binary in `--pty-host` mode).
function Get-TestAgents {
    return , @((Get-TestAgentProcs) | Where-Object { $_.CommandLine -notmatch '--pty-host' })
}
function Get-TestHolders {
    return , @((Get-TestAgentProcs) | Where-Object { $_.CommandLine -match '--pty-host' })
}
function Test-Alive([int]$procId) {
    if ($procId -le 0) { return $false }
    return $null -ne (Get-Process -Id $procId -ErrorAction SilentlyContinue)
}
# Stop the app and the session manager but DELIBERATELY leave holders running -
# section D needs a live orphan, and section B needs the holder to outlive the
# agent it was serving.
function Stop-AppAndAgent {
    foreach ($p in (Get-TestApps)) { Stop-Process -Id $p.ProcessId -Force -ErrorAction SilentlyContinue }
    foreach ($p in (Get-TestAgents)) { Stop-Process -Id $p.ProcessId -Force -ErrorAction SilentlyContinue }
    Start-Sleep -Milliseconds 900
}
function Stop-Everything {
    Stop-AppAndAgent
    foreach ($p in (Get-TestHolders)) { Stop-Process -Id $p.ProcessId -Force -ErrorAction SilentlyContinue }
    Start-Sleep -Milliseconds 500
}

function Wait-NewAgent($excludePids, $timeoutSec = 45) {
    $excludePids = @($excludePids | ForEach-Object { [int]$_ })
    $deadline = (Get-Date).AddSeconds($timeoutSec)
    while ((Get-Date) -lt $deadline) {
        $fresh = @((Get-TestAgents) | Where-Object { $excludePids -notcontains [int]$_.ProcessId })
        if ($fresh.Count -gt 0) { return [int]$fresh[0].ProcessId }
        Start-Sleep -Milliseconds 400
    }
    return 0
}

# --- CLI plumbing ------------------------------------------------------------

# T1239: every CLI verb runs on the TEST DESKTOP, so a verb that auto-launches
# the app cannot throw a window across what the user is reading. The old shape
# was a `cmd /c "... > file"` dance, which existed only because a GUI-subsystem
# exe writes nothing to a PowerShell redirect (T245) - the harness captures both
# handles to a file itself, so the dance goes with it. The wait is still bounded,
# or a wedged server hangs the script instead of failing it.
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

function Get-Sessions([string]$tmp, [string]$tag) {
    $code = Run-Cli '+sessions --json' "$tmp\sess-$tag.json" 12
    if ($code -ne 0) { return @() }
    $rows = $null
    try { $rows = (Out-Text "$tmp\sess-$tag.json") | ConvertFrom-Json } catch { return @() }
    if ($null -eq $rows) { return @() }
    return @($rows)
}
function Alive-Rows($rows) { return , @($rows | Where-Object { $_.alive -eq $true }) }
function Wait-AliveCount([string]$tmp, [string]$tag, [int]$target, [int]$timeoutSec = 45) {
    $deadline = (Get-Date).AddSeconds($timeoutSec)
    $rows = @()
    while ((Get-Date) -lt $deadline) {
        $rows = Get-Sessions $tmp $tag
        $alive = Alive-Rows $rows
        if ($alive.Count -ge $target) { return , $rows }
        Start-Sleep -Milliseconds 600
    }
    return , $rows
}

# `sessions.json` under the (per-run) agent state dir. Found, not re-derived, so
# a state-dir move cannot silently turn this into a test of nothing.
function Find-SessionsFile([string]$root, [int]$timeoutSec = 45) {
    $deadline = (Get-Date).AddSeconds($timeoutSec)
    while ((Get-Date) -lt $deadline) {
        foreach ($c in @(Get-ChildItem -Path $root -Filter 'sessions.json' -Recurse -File -ErrorAction SilentlyContinue)) {
            $txt = Get-Content -LiteralPath $c.FullName -Raw -ErrorAction SilentlyContinue
            if ($txt -and $txt -match '"holder_pipe"') { return $c.FullName }
        }
        Start-Sleep -Milliseconds 500
    }
    return $null
}
function Read-HolderRecord([string]$metaPath, [string]$sessionId) {
    if (-not $metaPath -or -not (Test-Path $metaPath)) { return $null }
    $meta = $null
    try { $meta = (Get-Content -LiteralPath $metaPath -Raw) | ConvertFrom-Json } catch { return $null }
    foreach ($s in @($meta.sessions)) {
        if ($s.PSObject.Properties.Name -notcontains 'holder_pipe' -or -not $s.holder_pipe) { continue }
        if ($sessionId -and [string]$s.id -ne $sessionId) { continue }
        return $s
    }
    return $null
}

# Flatten +list's split tree to its terminal leaves. `+list --json` already
# reports each leaf's `session_id` (T332), which is the join key against
# `+sessions --json` and against `sessions.json` - so the pane under test is
# tied to ONE session rather than to whichever record happens to be first.
function Leaves-Of($node) {
    if ($null -eq $node) { return @() }
    # The leaf's fields hang off `terminal`, not off the node itself.
    if ($node.type -eq 'leaf') { return @($node.terminal) }
    if ($node.type -eq 'split') { return @(Leaves-Of $node.left) + @(Leaves-Of $node.right) }
    return @()
}
# `+list --json` wraps its payload in a `data` envelope. Unwrapping it here (and
# tolerating a bare shape) is load-bearing: reading `$tree.windows` directly
# yields nothing, every leaf lookup comes back empty, and the assertions below
# fail for a reason that has nothing to do with the build under test.
function Windows-Of($tree) {
    if ($null -eq $tree) { return @() }
    if ($null -ne $tree.data) { return @($tree.data.windows) }
    return @($tree.windows)
}
function All-Leaves($tree) {
    $acc = @()
    foreach ($w in (Windows-Of $tree)) {
        foreach ($t in @($w.tabs)) { $acc += Leaves-Of $t.splits }
    }
    return , $acc
}
function Get-Tree([string]$tmp, [string]$tag) {
    $rc = Run-Cli '+list --json' "$tmp\list-$tag.json" 12
    if ($rc -ne 0) { return $null }
    try { return ((Out-Text "$tmp\list-$tag.json") | ConvertFrom-Json) } catch { return $null }
}

# Whitespace-stripped pane text: a minimized window wraps a marker one character
# per row, so collapsing whitespace is what makes this measure "is it there"
# rather than "how wide is the pane".
function Read-PaneText([string]$tmp, [string]$target, [string]$tag) {
    $rc = Run-Cli "+read --name=$target --lines=2000" "$tmp\read-$tag.txt" 12
    if ($rc -ne 0) { return '' }
    return ((Out-Text "$tmp\read-$tag.txt") -replace "`0", '' -replace '\s', '')
}

$root = Join-Path $env:TEMP "ghoztty-holder-adopt-$PID"
$tmp = Join-Path $root 'run'
$savedLocalAppData = $env:LOCALAPPDATA
$savedAgentBin = $env:GHOSTTY_LOCAL_AGENT_BIN
$savedHolderFlag = $env:GHOZTTY_AGENT_PTY_HOLDER
$td = New-TestDesktop
$script:decoyPids = @()

try {
    Stop-Everything
    New-Item -ItemType Directory -Force $tmp | Out-Null
    $env:LOCALAPPDATA = $tmp
    $env:GHOSTTY_LOCAL_AGENT_BIN = $AgentExe
    # The subject. Holder-backed spawning is the DEFAULT since T909, so this
    # arm sets NOTHING and asserts what a real box does - it only CLEARS an
    # inherited opt-out, because with holders off there is nothing to adopt and
    # the whole script would silently degrade into the relaunch path
    # agent-recovery.ps1 already covers.
    Remove-Item env:GHOZTTY_AGENT_PTY_HOLDER -ErrorAction SilentlyContinue

    . (Join-Path $PSScriptRoot 'lib\Isolation.ps1')
    [void](Set-GhozttyTestIsolation -Tag 'adopt906')
    Assert-GhozttyPrivateEndpoint -Exe $Exe

    # ========================================================================
    Say "== A: baseline - a holder-backed pane with a marker in its scrollback"
    # ========================================================================
    # persistence: on (default) - an agent-backed pane is the whole subject.
    $before = @((Get-TestAgents) | ForEach-Object { [int]$_.ProcessId })
    [void](Start-OnTestDesktop -Exe $Exe -Arguments @(
        '--title=t906-adopt', '--window-width=100', '--window-height=30'))

    $appPid = 0
    $deadline = (Get-Date).AddSeconds(45)
    while ((Get-Date) -lt $deadline) {
        $rc = Run-Cli '+list --json' "$tmp\list-a.json" 10
        if ($rc -eq 0 -and (Out-Text "$tmp\list-a.json") -match '\S') {
            $app = @((Get-TestApps) | Where-Object { $_.CommandLine -like '*t906-adopt*' })
            if ($app.Count -ge 1) { $appPid = [int]$app[0].ProcessId; break }
        }
        Start-Sleep -Milliseconds 600
    }
    Assert 'A1 premise: the app is up and answering IPC' ($appPid -gt 0)
    if ($appPid -le 0) {
        Write-TestVerdict -Label 'HOLDER-ADOPT' -Pass $script:passes -Fail $script:failures
    }
    Assert-GhozttyIsolated -Exe $Exe

    # Name a pane so +send-keys / +read have a stable target across the agent
    # restart (pane names are the app's, and the app never restarts here).
    $pane = 't906p'
    $firstId = $null
    foreach ($lf in (All-Leaves (Get-Tree $tmp 'a1'))) { if (-not $firstId) { $firstId = $lf.id } }
    if ($firstId) {
        Run-Cli "+split --pane=$firstId --name=$pane --direction=right" "$tmp\split.txt" 20 | Out-Null
    } else {
        Run-Cli "+new-window --name=$pane" "$tmp\newwin.txt" 20 | Out-Null
    }

    $agentPid = Wait-NewAgent $before 45
    Assert 'A2 premise: a session manager is running' ($agentPid -ne 0)

    # The pane under test, and the session behind it. Everything after this is
    # about THAT session - not "some session", which on a two-pane window would
    # let the assertions pass against the pane nobody typed into.
    $paneLeaf = $null
    $deadline = (Get-Date).AddSeconds(45)
    while ((Get-Date) -lt $deadline) {
        $lv = @((All-Leaves (Get-Tree $tmp 'a2')) | Where-Object { $_.name -eq $pane })
        if ($lv.Count -eq 1 -and $lv[0].session_id) { $paneLeaf = $lv[0]; break }
        Start-Sleep -Milliseconds 700
    }
    Assert 'A3 the named pane exists and is agent-backed (it carries a session id)' (
        $null -ne $paneLeaf)
    if ($null -eq $paneLeaf) {
        # Say WHAT was there instead. A silent "no such pane" sends the next
        # reader hunting through the build for a defect in the app.
        Say "    diagnostic: leaves seen ->"
        foreach ($lf in (All-Leaves (Get-Tree $tmp 'diag'))) {
            Say "      id=$($lf.id) name=$($lf.name) type=$($lf.type) session=$($lf.session_id)"
        }
    }
    $sessionId = if ($paneLeaf) { [string]$paneLeaf.session_id } else { '' }

    $rowsA = Wait-AliveCount $tmp 'a' 1 45
    $aliveA = Alive-Rows $rowsA
    $shellPidA = 0
    foreach ($r in $aliveA) { if ([string]$r.id -eq $sessionId) { $shellPidA = [int]$r.pid } }
    # The pane's shell pid, from the agent's own roster - this is the number
    # section C compares against.
    Assert 'A4 the agent roster reports a shell pid for that session' ($shellPidA -gt 0)

    $metaPath = Find-SessionsFile $tmp 45
    $recA = Read-HolderRecord $metaPath $sessionId
    Assert 'A5 sessions.json names the holder control pipe for that session' (
        $null -ne $recA -and [string]$recA.holder_pipe -match 'pty-host')
    $holderPid = if ($recA) { [int]$recA.holder_pid } else { 0 }
    Assert 'A6 the recorded pid IS a live --pty-host holder' (
        $holderPid -gt 0 -and
        (@((Get-TestHolders) | Where-Object { [int]$_.ProcessId -eq $holderPid }).Count -eq 1))
    # How many holders exist now, so section C can prove adoption did not spawn
    # another one beside the shell it was supposed to pick up.
    $holderCountA = (Get-TestHolders).Count
    Assert 'A7 every alive session is holder-backed' (
        $holderCountA -gt 0 -and $holderCountA -eq $aliveA.Count)

    # A marker that must still be readable after the manager restarts. Typed,
    # not injected: only a working shell can echo it back.
    $marker = "T906MARK$PID" + "Z"
    Run-CliArgs @('+send-keys', "--target=$pane", 'echo', 'Space', $marker, 'Enter') "$tmp\keys-a.txt" 12 | Out-Null
    $sawMarker = $false
    $deadline = (Get-Date).AddSeconds(30)
    while ((Get-Date) -lt $deadline) {
        $txt = Read-PaneText $tmp $pane 'a'
        if (([regex]::Matches($txt, [regex]::Escape($marker))).Count -ge 2) { $sawMarker = $true; break }
        Start-Sleep -Milliseconds 700
    }
    Assert 'A8 the pane is LIVE and the marker is in its scrollback' $sawMarker

    # T1443: scroll the marker OFF the visible screen. While it is on screen the
    # console host repaints it as live output whenever a viewer resizes the
    # session, so C10 would pass without the manager's restored history ever
    # being read - measured: the arm stayed green against an agent with the
    # T1443 fix disabled. Off screen, restored history is the ONLY source of it.
    # `cmd /c "..."` reads the same in PowerShell and in cmd.
    $fillFile = Join-Path $tmp 'fill-keys.txt'
    [System.IO.File]::WriteAllText($fillFile, 'cmd /c "for /L %i in (1,1,60) do @echo fill%i"')
    Run-CliArgs @('+send-keys', "--target=$pane", "--keys-file=$fillFile") "$tmp\keys-fill.txt" 12 | Out-Null
    Run-CliArgs @('+send-keys', "--target=$pane", 'Enter') "$tmp\keys-fill2.txt" 12 | Out-Null
    $sawFill = $false
    $deadline = (Get-Date).AddSeconds(30)
    while ((Get-Date) -lt $deadline) {
        if ((Read-PaneText $tmp $pane 'fill') -match 'fill60') { $sawFill = $true; break }
        Start-Sleep -Milliseconds 700
    }
    Assert 'A8b premise: 60 lines of output pushed the marker above the visible screen (T1443)' $sawFill

    # T1443 premise: the marker is in the ring snapshot ON DISK, i.e. BEFORE the
    # offset the replacement manager will ack the holder at. Only then is it
    # history the new manager restores rather than output the holder re-sends -
    # and only restored history is what section C's fresh attach (C8-C10) can
    # lose. Found, not derived: the session's `.ring` (snapshot) or `.ringlog`
    # (the durable append log the holder is acked against, T911) under this
    # run's state dir, named by the session id's 32 hex digits.
    $ringHasMarker = $false
    $ringStem = ($sessionId -replace '[^0-9A-Fa-f]', '').ToLowerInvariant()
    $ringFilesSeen = @()
    $deadline = (Get-Date).AddSeconds(45)
    while ((Get-Date) -lt $deadline -and $ringStem) {
        $ringFilesSeen = @(Get-ChildItem -Path $tmp -Recurse -File -ErrorAction SilentlyContinue |
            Where-Object { $_.Name -match '\.(ring|ringlog)$' })
        foreach ($rf in $ringFilesSeen) {
            if ($rf.BaseName.ToLowerInvariant() -ne $ringStem) { continue }
            $raw = $null
            try { $raw = [System.IO.File]::ReadAllBytes($rf.FullName) } catch { $raw = $null }
            # The echoed command line is pre-restart output exactly like the command's own.
            # echo-marker: a presence check on disk - either copy proves it was restored
            if ($null -ne $raw -and [System.Text.Encoding]::ASCII.GetString($raw).Contains($marker)) {
                $ringHasMarker = $true
            }
        }
        if ($ringHasMarker) { break }
        Start-Sleep -Milliseconds 700
    }
    if (-not $ringHasMarker) {
        Say "    diagnostic: session '$sessionId'; ring files seen -> $(@($ringFilesSeen | ForEach-Object { "$($_.Name)($($_.Length))" }) -join ', ')"
    }
    Assert 'A9 premise: the marker reached the on-disk ring snapshot (T1443)' $ringHasMarker

    # ========================================================================
    Say "== B: kill ONLY the session manager - app, holder and shell live on"
    # ========================================================================
    Stop-Process -Id $agentPid -Force -ErrorAction SilentlyContinue
    Start-Sleep -Seconds 3
    Assert 'B1 premise: the session manager is really gone' (-not (Test-Alive $agentPid))
    Assert 'B2 the app did NOT restart (recovery is in place)' (Test-Alive $appPid)
    Assert 'B3 the holder survived the manager (T905)' (Test-Alive $holderPid)
    Assert 'B4 the shell survived the manager (T905)' (Test-Alive $shellPidA)

    # ========================================================================
    Say "== C: adoption - the replacement manager picks the SAME shell back up"
    # ========================================================================
    $newAgentPid = Wait-NewAgent (@($before) + @($agentPid)) 60
    Assert 'C1 a replacement session manager came up' ($newAgentPid -ne 0 -and $newAgentPid -ne $agentPid)

    $rowsC = Wait-AliveCount $tmp 'c' 1 60
    $aliveC = Alive-Rows $rowsC
    $shellPidC = 0
    foreach ($r in $aliveC) { if ([string]$r.id -eq $sessionId) { $shellPidC = [int]$r.pid } }
    if ($shellPidC -le 0 -and $aliveC.Count -ge 1) { $shellPidC = [int]$aliveC[0].pid }

    # THE assertion. A relaunch would give a working pane with a DIFFERENT pid;
    # only adoption gives the same one.
    $adopted = ($shellPidA -gt 0 -and $shellPidC -eq $shellPidA -and (Test-Alive $shellPidA))
    if ($NegativeControl) { $adopted = -not $adopted }
    Assert 'C2 the session is alive again with the SAME shell pid (adopted, not relaunched)' $adopted

    $sameHolder = (Test-Alive $holderPid) -and
        (@((Get-TestHolders) | Where-Object { [int]$_.ProcessId -eq $holderPid }).Count -eq 1)
    if ($NegativeControl) { $sameHolder = -not $sameHolder }
    Assert 'C3 the same holder is still serving it (no second holder spawned)' $sameHolder

    Assert 'C4 no holder was added (adoption picked shells up, it did not respawn them)' (
        (Get-TestHolders).Count -eq $holderCountA)

    # T4089: the replacement manager names each session it adopted, so an
    # update's handoff leaves a per-session record in the agent's log.
    $agentLogs = @(Get-ChildItem (Join-Path $env:LOCALAPPDATA 'ghoztty') -Directory -Filter 'local-agent-debug*' -ErrorAction SilentlyContinue |
        ForEach-Object { Join-Path $_.FullName 'agent.log' } | Where-Object { Test-Path $_ })
    $adoptLine = ($sessionId -ne '') -and $agentLogs.Count -gt 0 -and
        [bool](Select-String -Path $agentLogs -Pattern ('session ' + [regex]::Escape($sessionId) + ': adopted its holder on ') -Quiet)
    Assert 'C4b the agent log names the adopted session by id (T4089)' $adoptLine

    # Scrollback continuity: what the user typed before the manager died is
    # still on screen afterwards.
    $txtC = ''
    $deadline = (Get-Date).AddSeconds(40)
    while ((Get-Date) -lt $deadline) {
        $txtC = Read-PaneText $tmp $pane 'c'
        if ($txtC -match [regex]::Escape($marker)) { break }
        Start-Sleep -Milliseconds 700
    }
    $kept = ($txtC -match [regex]::Escape($marker))
    if ($NegativeControl) { $kept = -not $kept }
    Assert 'C5 the pre-restart marker is still in the pane scrollback' $kept

    # A session that never stopped must not be told it restarted.
    $divider = 'sessionrestarted'   # whitespace-stripped form of the divider text
    $noDivider = ($txtC -notmatch $divider)
    if ($NegativeControl) { $noDivider = -not $noDivider }
    Assert 'C6 no "session restarted" divider was drawn (nothing restarted)' $noDivider

    # And it still works: fresh input reaches the child and output comes back.
    Assert 'C7 the pane is LIVE again (fresh input round-trips)' (
        Test-PaneLive -Exe $Exe -Target $pane -Tmp $tmp -Tag 'C' -TimeoutSec 40)

    # ------------------------------------------------------------------------
    # C8-C10 (T1443): a FRESH viewer of the adopted session still gets the
    # history from before the manager restart. C5 cannot see this: the app in
    # C never restarted, so it was showing its own copy. A viewer that brings
    # no resume point (here: the app relaunched with no saved layout) gets the
    # manager's scrollback-bearing repaint INSTEAD of its raw ring - and the
    # adopted session's emulator used to be built from what the shell printed
    # after adoption (C7's round trip) alone, so that repaint, sent in place
    # of the ring, dropped everything from before the restart.
    # ------------------------------------------------------------------------
    foreach ($p in (Get-TestApps)) { Stop-Process -Id $p.ProcessId -Force -ErrorAction SilentlyContinue }
    Start-Sleep -Milliseconds 900
    foreach ($f in @(Get-ChildItem -Path $tmp -Filter 'session-layout*.json' -Recurse -File -ErrorAction SilentlyContinue)) {
        Remove-Item -LiteralPath $f.FullName -Force -ErrorAction SilentlyContinue
    }
    Assert 'C8 premise: the app is gone, the adopted manager is not, and no saved layout is left' (
        (Get-TestApps).Count -eq 0 -and (Test-Alive $newAgentPid) -and
        @(Get-ChildItem -Path $tmp -Filter 'session-layout*.json' -Recurse -File -ErrorAction SilentlyContinue).Count -eq 0)

    # persistence: on (default) - launch recovery re-attaching the orphaned
    # session from scratch IS the fresh viewer under test.
    [void](Start-OnTestDesktop -Exe $Exe -Arguments @(
        '--title=t1443-fresh', '--window-width=100', '--window-height=30'))
    $freshLeaf = $null
    $deadline = (Get-Date).AddSeconds(60)
    while ((Get-Date) -lt $deadline) {
        $lv = @((All-Leaves (Get-Tree $tmp 'c9')) | Where-Object { [string]$_.session_id -eq $sessionId })
        if ($lv.Count -ge 1) { $freshLeaf = $lv[0]; break }
        Start-Sleep -Milliseconds 700
    }
    Assert 'C9 the relaunched app re-attached the adopted session (no saved layout to resume from)' (
        $null -ne $freshLeaf)

    $txtFresh = ''
    if ($freshLeaf) {
        $freshTarget = if ($freshLeaf.name) { [string]$freshLeaf.name } else { [string]$freshLeaf.id }
        $deadline = (Get-Date).AddSeconds(30)
        while ((Get-Date) -lt $deadline) {
            $txtFresh = Read-PaneText $tmp $freshTarget 'c10'
            # The echoed line scrolled off with its output (A8b): neither copy is repaintable.
            # echo-marker: history survival, not "the command ran"
            if ($txtFresh -match [regex]::Escape($marker)) { break }
            Start-Sleep -Milliseconds 700
        }
        # echo-marker: same presence check as C10 below, for the diagnostic only
        if ($txtFresh -notmatch [regex]::Escape($marker)) {
            Say "    diagnostic: fresh pane '$freshTarget' read $($txtFresh.Length) non-space char(s)"
        }
    }
    # echo-marker: history survival (see the wait above); A8b pushed both copies off screen
    $freshKept = ($txtFresh -match [regex]::Escape($marker))
    if ($NegativeControl) { $freshKept = -not $freshKept }
    Assert 'C10 the fresh attach shows the history from before the manager restart (T1443)' $freshKept

    # ========================================================================
    Say "== D: orphan reap - a holder no record names is shut down at startup"
    # ========================================================================
    # Force the state the sweep exists for: the holder is alive, and nothing on
    # disk points at it any more. Before T906 that shell ran until the box
    # rebooted, unreachable by every agent and every viewer.
    Stop-AppAndAgent
    Assert 'D1 premise: the orphaned holder is still running' (Test-Alive $holderPid)
    $metaNow = @(Get-ChildItem -Path $tmp -Filter 'sessions.json' -Recurse -File -ErrorAction SilentlyContinue)
    foreach ($f in $metaNow) { Remove-Item -LiteralPath $f.FullName -Force -ErrorAction SilentlyContinue }
    Assert 'D2 premise: no session record names it any more' (
        @(Get-ChildItem -Path $tmp -Filter 'sessions.json' -Recurse -File -ErrorAction SilentlyContinue).Count -eq 0)

    $beforeD = @((Get-TestAgents) | ForEach-Object { [int]$_.ProcessId })
    # persistence: on (default) - the subject is what a NORMAL startup does to
    # an orphaned holder inside this run's private state dir, so the launch has
    # to be the ordinary one; whatever it restores is this script's own work.
    [void](Start-OnTestDesktop -Exe $Exe -Arguments @(
        '--title=t906-reap', '--window-width=100', '--window-height=30'))
    $reapAgent = Wait-NewAgent $beforeD 60
    Assert 'D3 premise: a fresh session manager started' ($reapAgent -ne 0)

    $gone = $false
    $deadline = (Get-Date).AddSeconds(30)
    while ((Get-Date) -lt $deadline) {
        if (-not (Test-Alive $holderPid)) { $gone = $true; break }
        Start-Sleep -Milliseconds 700
    }
    Assert 'D4 the orphaned holder was reaped by the starting manager' $gone
    $shellGone = $false
    $deadline = (Get-Date).AddSeconds(15)
    while ((Get-Date) -lt $deadline) {
        if (-not (Test-Alive $shellPidA)) { $shellGone = $true; break }
        Start-Sleep -Milliseconds 500
    }
    Assert 'D5 its shell went with it (the holder owns the kill-on-close job)' $shellGone

    # ========================================================================
    Say "== E: the sweep stops at the lineage boundary (T1594)"
    # ========================================================================
    # D proved the sweep KILLS. This proves the other half - what it may not
    # touch - because the two are the same code path and only the pipe name
    # tells them apart. Until T1594 the holder control pipe carried the
    # username and the build mode but NOT the GHOZTTY_AGENT_INSTANCE lineage,
    # so this run's sandboxed manager enumerated holders belonging to every
    # other lineage on the box - including the user's real ones - and its
    # empty roster classified each of them as an orphan. Measured under T1593.
    #
    # The foreign holder here is deliberately in exactly the shape D reaps:
    # ownerless (so its pipe accepts the dial), unrecorded (so no roster
    # claims it), same binary, same build mode. The ONLY thing between it and
    # the kill is the lineage segment.
    Stop-AppAndAgent
    $foreignId = "t1594-$PID"
    $ourLineage = $env:GHOZTTY_AGENT_INSTANCE
    # Run-unique, for the same reason the pipe suffix is (T352/T903): a fixed
    # lineage is the endpoint a holder LEAKED by an earlier run of this script
    # is still serving on, and "did the foreign holder survive" would then be
    # answering about that one.
    $env:GHOZTTY_AGENT_INSTANCE = "t1594other-$PID"
    # T1036: the agent answers for its own endpoints before it is launched.
    Assert-GhozttyIsolatedAgent -Exe $AgentExe | Out-Null
    $foreign = Start-Process -FilePath $AgentExe `
        -ArgumentList @('--pty-host', '--session-id', $foreignId, '--exit-linger-ms', '120000') `
        -WindowStyle Hidden -PassThru
    # exitcode-audit: the foreign holder is killed in the finally block below;
    # nothing scores its exit code, only whether it is still alive.
    $null = $foreign.Handle
    $env:GHOZTTY_AGENT_INSTANCE = $ourLineage
    $foreignPid = [int]$foreign.Id

    # It has to actually be SERVING before the sweep runs, or "it survived"
    # would just mean "it had not bound its pipe yet".
    $foreignUp = $false
    $deadline = (Get-Date).AddSeconds(20)
    while ((Get-Date) -lt $deadline) {
        if ((Test-Alive $foreignPid) -and
            @((Get-TestHolders) | Where-Object { $_.CommandLine -match [regex]::Escape($foreignId) }).Count -eq 1) {
            $foreignUp = $true; break
        }
        Start-Sleep -Milliseconds 500
    }
    Assert 'E1 premise: a holder of ANOTHER lineage is up and serving' $foreignUp

    $beforeE = @((Get-TestAgents) | ForEach-Object { [int]$_.ProcessId })
    # persistence: on (default) - the subject is the sweep a NORMAL startup
    # runs, so the launch has to be the ordinary one. With persistence off
    # there is no session manager, no sweep, and E3 would pass by doing
    # nothing at all.
    [void](Start-OnTestDesktop -Exe $Exe -Arguments @(
        '--title=t1594-lineage', '--window-width=100', '--window-height=30'))
    $sweepAgent = Wait-NewAgent $beforeE 60
    Assert 'E2 premise: this lineage started a session manager, which sweeps' ($sweepAgent -ne 0)

    # Give the sweep the same room section D gave it to do its killing. A pass
    # here has to mean "it ran and left this alone", not "we asked too early".
    Start-Sleep -Seconds 8
    $survived = Test-Alive $foreignPid
    if ($NegativeControl) { $survived = -not $survived }
    Assert 'E3 the other lineage''s holder is UNTOUCHED (its shells are not ours to end)' $survived

    # ========================================================================
    Say "== F: the sweep stops at the build-mode boundary (T1595)"
    # ========================================================================
    # E proved the lineage segment. The OTHER segment in the sweep's scope is
    # the build mode, and it is the one that matters most on this box: every
    # acceptance run is a DEBUG agent, and the holders serving the user's own
    # panes are RELEASE holders, same user, feet away. Until now only the
    # isHolderPipe unit test said a debug sweep leaves them alone.
    #
    # A real release holder cannot be stood up here - a release-mode build
    # derives the user's live endpoints (T243/T350), which is exactly what a
    # test must never drive. So both subjects are hand-bound DECOY pipes that
    # play an ownerless holder's part of the conversation: accept a dial, send
    # a HELLO, and record whether a SHUTDOWN came back. The two names are
    # derived from the holder pipe the agent itself recorded in section A and
    # differ in ONE place - the `-debug` segment. The debug-shaped decoy is the
    # teeth: the sweep must dial it and send it SHUTDOWN, which proves the
    # sweep ran, enumerated, and would kill an ownerless pipe in that shape.
    # Strip the segment and the release decoy IS that pipe.
    Stop-AppAndAgent
    $recordedPipe = if ($recA) { [string]$recA.holder_pipe } else { '' }
    $bareRecorded = $recordedPipe -replace '^\\\\\.\\pipe\\', ''
    # The holder's id segment is its own (not the pane's session id), so the
    # prefix is cut at the shape pty_host.defaultPipeName builds: through the
    # last `~` under a lineage, else `ghoztty-pty-host-debug-<user>-`.
    $tilde = $bareRecorded.LastIndexOf('~')
    $prefixDbg = if ($tilde -ge 0) { $bareRecorded.Substring(0, $tilde + 1) }
        else { "ghoztty-pty-host-debug-$($env:USERNAME)-" }
    $shapeOk = ($prefixDbg -match '^ghoztty-pty-host-debug-') -and
        ($bareRecorded.Length -gt $prefixDbg.Length) -and
        $bareRecorded.StartsWith($prefixDbg, [System.StringComparison]::OrdinalIgnoreCase)
    Say "  recorded holder pipe: '$recordedPipe' -> sweep prefix '$prefixDbg'"
    Assert 'F1 premise: the recorded holder pipe is debug-shaped, so the sweep prefix is known' $shapeOk
    $prefixRel = $prefixDbg -replace '^ghoztty-pty-host-debug-', 'ghoztty-pty-host-'
    $decoyDbgName = "${prefixDbg}t1595dbg-$PID"
    $decoyRelName = "${prefixRel}t1595rel-$PID"

    # The decoy: an ASCII-only script in its own hidden powershell, so a
    # blocking pipe server cannot stall this one. It writes what happened to
    # a file, one word per line: listening / connected / shutdown.
    $decoyScript = Join-Path $tmp 't1595-decoy.ps1'
    [System.IO.File]::WriteAllText($decoyScript, @'
param([string]$Name, [string]$Out, [int]$TimeoutSec = 120)
$ErrorActionPreference = 'Stop'
try {
    $s = New-Object System.IO.Pipes.NamedPipeServerStream($Name,
        [System.IO.Pipes.PipeDirection]::InOut, 1,
        [System.IO.Pipes.PipeTransmissionMode]::Byte,
        [System.IO.Pipes.PipeOptions]::Asynchronous)
} catch { [System.IO.File]::WriteAllText($Out, "bindfailed $($_.Exception.Message)`n"); exit 1 }
[System.IO.File]::WriteAllText($Out, "listening`n")
$ar = $s.BeginWaitForConnection($null, $null)
if (-not $ar.AsyncWaitHandle.WaitOne($TimeoutSec * 1000)) { [System.IO.File]::AppendAllText($Out, "timeout`n"); exit 0 }
$s.EndWaitForConnection($ar)
[System.IO.File]::AppendAllText($Out, "connected`n")
# HELLO: len u32 BE = 0, type 0x01. The sweep checks only the frame type.
$s.Write([byte[]](0, 0, 0, 0, 1), 0, 5); $s.Flush()
$buf = New-Object byte[] 5
$got = 0
$deadline = (Get-Date).AddSeconds(10)
while ($got -lt 5 -and (Get-Date) -lt $deadline) {
    $rar = $s.BeginRead($buf, $got, 5 - $got, $null, $null)
    if (-not $rar.AsyncWaitHandle.WaitOne(10000)) { break }
    $n = $s.EndRead($rar)
    if ($n -le 0) { break }
    $got += $n
}
if ($got -ge 5 -and $buf[4] -eq 9) { [System.IO.File]::AppendAllText($Out, "shutdown`n") }
else { [System.IO.File]::AppendAllText($Out, "noframe $got`n") }
'@)
    function Start-Decoy([string]$name, [string]$out) {
        $p = Start-Process -FilePath 'powershell.exe' -ArgumentList @(
            '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $decoyScript,
            '-Name', $name, '-Out', $out) -WindowStyle Hidden -PassThru
        # exitcode-audit: a decoy is killed in the finally block; only the
        # words it wrote to its file are scored, never its exit code.
        $null = $p.Handle
        $script:decoyPids += [int]$p.Id
        return $p
    }
    function Decoy-Says([string]$out, [string]$word) {
        if (-not (Test-Path $out)) { return $false }
        $lines = @((Get-Content -LiteralPath $out -ErrorAction SilentlyContinue) | ForEach-Object { $_.Trim() })
        return ($lines -contains $word)
    }
    $decoyDbgOut = Join-Path $tmp 't1595-decoy-dbg.txt'
    $decoyRelOut = Join-Path $tmp 't1595-decoy-rel.txt'
    if ($shapeOk) {
        [void](Start-Decoy $decoyDbgName $decoyDbgOut)
        [void](Start-Decoy $decoyRelName $decoyRelOut)
    }
    $bound = $false
    $deadline = (Get-Date).AddSeconds(20)
    while ($shapeOk -and (Get-Date) -lt $deadline) {
        if ((Decoy-Says $decoyDbgOut 'listening') -and (Decoy-Says $decoyRelOut 'listening')) { $bound = $true; break }
        Start-Sleep -Milliseconds 300
    }
    Assert 'F2 premise: both decoys are bound (debug-shaped and release-shaped, same user and lineage)' $bound

    $beforeF = @((Get-TestAgents) | ForEach-Object { [int]$_.ProcessId })
    # persistence: on (default) - same reason as D and E: the subject is the
    # sweep an ordinary startup runs.
    [void](Start-OnTestDesktop -Exe $Exe -Arguments @(
        '--title=t1595-buildmode', '--window-width=100', '--window-height=30'))
    $sweepAgentF = Wait-NewAgent $beforeF 60
    Assert 'F3 premise: a debug session manager started, which sweeps' ($sweepAgentF -ne 0)

    $dbgShut = $false
    $deadline = (Get-Date).AddSeconds(30)
    while ($bound -and (Get-Date) -lt $deadline) {
        if (Decoy-Says $decoyDbgOut 'shutdown') { $dbgShut = $true; break }
        Start-Sleep -Milliseconds 400
    }
    Assert 'F4 control: the sweep dialed the DEBUG-shaped decoy and sent it SHUTDOWN' $dbgShut
    # The sweep's whole budget is 2s; it has had that and more once F4 fired.
    Start-Sleep -Seconds 4
    $relUntouched = $bound -and -not (Decoy-Says $decoyRelOut 'connected')
    if ($NegativeControl) { $relUntouched = -not $relUntouched }
    Assert 'F5 the RELEASE-shaped decoy was never dialed (a debug agent cannot reach the user''s holders)' $relUntouched

    Complete-TestBody  # T1039: the run reached the end of its body
} finally {
    Stop-Everything
    foreach ($d in @($script:decoyPids)) { Stop-Process -Id $d -Force -ErrorAction SilentlyContinue }
    Remove-TestDesktop | Out-Null
    $env:LOCALAPPDATA = $savedLocalAppData
    if ($null -ne $savedAgentBin) { $env:GHOSTTY_LOCAL_AGENT_BIN = $savedAgentBin }
    else { Remove-Item env:GHOSTTY_LOCAL_AGENT_BIN -ErrorAction SilentlyContinue }
    if ($null -ne $savedHolderFlag) { $env:GHOZTTY_AGENT_PTY_HOLDER = $savedHolderFlag }
    else { Remove-Item env:GHOZTTY_AGENT_PTY_HOLDER -ErrorAction SilentlyContinue }
    Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue
}

# --- stamp (T783) -----------------------------------------------------------
if ($script:failures -eq 0 -and -not $NegativeControl) {
    $repo = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $repo 'scripts\guard-due.ps1') `
        update -Guard holder-adopt -Repo $repo 2>&1 | ForEach-Object { "  $_" }
}

Write-TestVerdict -Label 'HOLDER-ADOPT' -Pass $script:passes -Fail $script:failures
