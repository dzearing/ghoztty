# go-loop guard acceptance (tracker T139): the parity loop must never run twice
# and must never stay dead.
#
# Sections:
#   A. Lock lifecycle: free -> acquire -> held -> heartbeat -> release -> free.
#   B. Second session refused: a DIFFERENT pane, while the recorded owner is a
#      live process with a fresh heartbeat, gets BUSY (exit 3) and the lock file
#      still names the first owner. This is the two-loops-at-once case.
#   C. Same pane re-acquires (that is a /reset-context turn, not a rival) and
#      the turn counter advances.
#   D. Dead owner is taken over (reason=dead-owner) - a crash never wedges it.
#   E. Stale heartbeat is taken over (reason=stale-heartbeat) even with the
#      owner process alive - that is the turn-ended-with-a-summary case.
#   F. Pid recycling cannot hold the lock: same pid, wrong recorded start time
#      => treated as dead.
#   G. heartbeat/release from a non-owner => exit 4, lock untouched.
#   H. Watchdog decisions (dry run): healthy lock => none; stale + open task
#      files => new-window; no open task for this seat (all closed, or only
#      seat: mac left) => none; missing task dir => still re-enters; rearm
#      window not elapsed => none. Plus the app-gone arms (T849): with NO
#      instance answering `+list` the last resort LAUNCHES the app with the
#      resume shim instead of asking it for a window, an app that answers is
#      the negative control for that same probe, a healthy lock is still not
#      recovered, and `go-loop-exec.ps1 recover` - the turn's own way out when
#      `/reset-context` has nowhere to type - refuses (exit 2) while an app is
#      up, diagnoses APP GONE when one is not, and scores RECOVER INCOMPLETE
#      (exit 5) when the launch it made does not bring the loop back.
#   I. Watchdog REAL re-entry, against a live debug GUI: no lock at all =>
#      it opens a window running the resume shim (asserted by reading the
#      pane's own output back).
#   J. Watchdog REAL nudge: lock owned by a live process with a stale
#      heartbeat, its pane alive and quiet => the resume prompt is typed into
#      that pane instead of opening a second window.
#   P. The supervisor's own liveness is observable (T440): a running watchdog
#      stamps a beacon on every tick including the quiet ones, a -Once tick
#      never does, -Status reports both autostart hooks, and the every-10-minute
#      revive task is registered so a dead watchdog cannot wait for a logon.
#   Q. `status` asks the PANE when the recorded pid is dead (T440), so a claude
#      relaunched in the owning pane reads as held rather than stale-dead -
#      while `acquire` stays pid-based, on purpose.
#   T. A path typed into a pane arrives verbatim (T280): the re-entry's shim
#      path rides `+send-keys --keys-file=`, whose bytes are written with no
#      escape processing, with the old positional send as the negative control -
#      it must still arrive mangled, or the arm is measuring nothing.
#   R. A turn longer than the staleness window is not nudged (T253): the lock's
#      freshness follows the session TRANSCRIPT, which Claude Code advances by
#      itself, so a working turn is visibly alive without anybody remembering to
#      beat the heartbeat - and the nudge, when it does fire, is reset-first so
#      landing it on a live session cannot queue a second task into that context.
#   S. Stranded work (T847): paths dirty at claim time are a dead turn's work.
#      claim snapshots and reports them; `parity-tasks.ps1 validate` fails while
#      they stay dirty; `ack-stranded` hands them to an OPEN task (the ack
#      survives re-claims and dies with the task); resolving the tree deletes
#      the snapshot. All against a fixture git repo + fixture task dir.
#   W. Shared-index commit guard (T948): two sessions, one working tree, one
#      index. The 2026-08-17 swallow is reproduced against a fixture repo - A
#      stages, B commits with -A - and must be REFUSED by the pre-commit hook
#      while A holds; A's own git passes through on its key; a hold past its ttl
#      is cleared rather than obeyed; the commit path commits only its pathspec
#      and reads the result back; and `verify` still catches a foreign path in a
#      finished commit, which is what a bypassed hook leaves behind.
#   V. Boot revival (T829): after a reboot with nobody at the keyboard nothing
#      of ours can run at all, so the loop's answer is to MEASURE the gap
#      between power-on and a desktop existing, record it once per boot, and be
#      loud about it on the way back. Plus the links below that one, which are
#      ours to hold: the revive task fires AT LOGON, is not battery-gated, and
#      carries no execution time limit that would kill the watchdog it started.
#   X. The loop has an off switch and every re-entry path reads it (2026-08-23).
#   Y. The daily digest is enforced rather than remembered (T1223).
#   Z. The daily publish is on the health line, so "nothing shipped" is visible
#      in the same place as "no digest" (T1292).
#  AA. The health line measures WORK, not keystrokes (T1290): a turn that has
#      not completed inside -TurnStaleMinutes reddens the verdict however fresh
#      the pane is, so the watchdog's own nudge can no longer buy health.
#  BB. The WATCHDOG decides by that same clock (T1319): a held lock whose turn
#      has not completed is re-entered, and a composer holding unsent text is
#      read as a stalled turn rather than as activity.
#  CC. WHY the turn is not moving, and how many times that has been ignored
#      (T1483): a session blocked from OUTSIDE this box - a spend limit, a 5xx -
#      is named by both supervisors from the transcript it wrote, with the
#      instant it clears; and re-entries inside one unmoved turn are counted, so
#      180 of them cannot read like the first one.
#
# Hermetic: every lock/state/tracker file lives under a per-run temp dir, the
# repo's own temp\go-loop.lock.json is never touched, and only ghoztty
# processes launched from zig-out are killed.
#
#   powershell -NoProfile -File test\win32\go-loop-guard.ps1
param(
    [string]$Repo = 'D:\git\ghoztty',
    [string]$Exe = 'D:\git\ghoztty\zig-out\bin\ghoztty.exe'
)

$ErrorActionPreference = 'Continue'

# T1511: the shared scorer, and the dot-source is also what ARMS the run - a
# body that unwinds before `Complete-TestBody` may not print a pass, and the
# guard-stamping child below reads the same state and refuses to write.
. (Join-Path $PSScriptRoot 'lib\TestScore.ps1')

$script:failures = 0
$script:passes = 0
$root = Join-Path $env:TEMP "ghoztty-go-loop-$PID"
$lock = Join-Path $root 'go-loop.lock.json'
$state = Join-Path $root 'go-loop.watchdog.json'
$taskDir = Join-Path $root 'tasks'
$emptyTaskDir = Join-Path $root 'tasks-empty'
$macOnlyTaskDir = Join-Path $root 'tasks-mac-only'
$log = Join-Path $root 'watchdog.log'
# Isolated like the lock and the state file: a stop pending in the REAL repo
# must not decide what these arms observe.
$stopFile = Join-Path $root 'go-loop.stop.json'
$lockScript = Join-Path $Repo 'scripts\go-loop-lock.ps1'
$dogScript = Join-Path $Repo 'scripts\go-loop-watchdog.ps1'
$execScript = Join-Path $Repo 'scripts\go-loop-exec.ps1'

# Get-PaneOccupant (section M drives it directly) and, transitively,
# loop-session.ps1's New-LoopSendKeysText - the transport sections M and T use to
# put a PATH into a pane without an escape layer eating half of it.
. (Join-Path $Repo 'scripts\go-loop-pane-probe.ps1')
# Explicitly, not through the probe's conditional load: section BB drives
# Resolve-LoopStallVerdict directly, and a helper that happens to be in scope
# because another file needed something else is not a dependency anybody can see.
. (Join-Path $Repo 'scripts\loop-session.ps1')
# T2025: the window marker and the resume shim are per-LANE (T1984), so the
# names this harness expects come from the same library the scripts under test
# read, for the same -Repo. Lane-A literals made every run from
# D:\git\ghoztty-b red at K2/L2/I4 against scripts behaving as designed.
. (Join-Path $Repo 'scripts\lib\LoopLane.ps1')
$laneId = Get-LoopLaneId -Repo $Repo
$laneMarker = Get-LoopLaneMarker $laneId
$laneMarkerLike = [System.Management.Automation.WildcardPattern]::Escape($laneMarker) + '*'
$laneShim = Get-LoopLaneResumeShim $laneId

New-Item -ItemType Directory -Force $root | Out-Null

function Assert($name, $cond) {
    if ($cond) { "  PASS $name"; $script:passes++ } else { "  FAIL $name"; $script:failures++ }
}

# Run the lock script and return @{ Code; Out; Raw }.
#
# `Out` has the message's leading ISO timestamp removed. Every assertion here
# asks what the lock ANSWERED - `^ACQUIRED`, `^held`, `^stale-dead` - and
# b64c3e8aa (2026-08-11) prefixed each message with `$(Now-Iso) ` for the uptime
# report without moving those anchors, which turned 26 of them red against a lock
# script that was working perfectly. The timestamp is a log prefix, not part of
# the answer, so it is stripped in ONE place rather than dulled into 26 loose
# substring matches. `Raw` keeps the whole line, and A0 below asserts the prefix
# is really there, so this can never quietly paper over a missing verb.
function Lock-Run([string[]]$extra) {
    $argList = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $lockScript,
        '-Repo', $Repo, '-LockPath', $lock) + $extra
    $out = (& powershell @argList 2>&1 | ForEach-Object { $_.ToString() } | Out-String).Trim()
    return @{ Code = $LASTEXITCODE; Raw = $out; Out = ($out -replace '^\d{4}-\d{2}-\d{2}T[\d:.+-]+\s+', '') }
}

function Dog-Run([string[]]$extra, [string]$taskDirPath) {
    if (-not $taskDirPath) { $taskDirPath = $taskDir }
    $argList = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $dogScript,
        '-Repo', $Repo, '-LockPath', $lock, '-StatePath', $state,
        '-TaskDir', $taskDirPath, '-LogPath', $log,
        '-StopPath', $stopFile, '-Once') + $extra
    $out = & powershell @argList 2>&1 | ForEach-Object { $_.ToString() } | Out-String
    return @{ Code = $LASTEXITCODE; Out = $out.Trim() }
}

function Exec-Run([string[]]$extra) {
    $argList = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $execScript,
        '-Repo', $Repo, '-LockPath', $lock, '-StopPath', $stopFile, '-GhozttyExe', $Exe,
        '-LogPath', $log, '-TaskDir', $taskDir) + $extra   # T1713: never the real log/queue
    $out = & powershell @argList 2>&1 | ForEach-Object { $_.ToString() } | Out-String
    return @{ Code = $LASTEXITCODE; Out = $out.Trim() }
}

function Read-LockFile { if (Test-Path $lock) { Get-Content $lock -Raw | ConvertFrom-Json } else { $null } }
function Write-LockFile($obj) { ($obj | ConvertTo-Json -Depth 5) | Out-File -FilePath $lock -Encoding utf8 }

# "This loop has shown no sign of life for N minutes" - which since T253 means
# BOTH signals, not just the heartbeat. Every fixture here is acquired from the
# session running this script, so `acquire` records that session's own live
# transcript; backdating the heartbeat alone would leave the lock reading fresh
# off the harness's own pulse, and the assertions below would be measuring this
# file rather than the code. Section R owns the case where the transcript is
# deliberately kept moving.
function Set-LockStale($minutes) {
    $L = Read-LockFile
    $L.heartbeat = (Get-Date).AddMinutes(-$minutes).ToString('o')
    if ($L.PSObject.Properties.Name -contains 'transcript') { $L.transcript = '' }
    Write-LockFile $L
}

# A live stand-in for "somebody else's claude": a hidden sleeping powershell.
function Start-Sleeper {
    return Start-Process powershell -PassThru -WindowStyle Hidden `
        -ArgumentList '-NoProfile', '-Command', 'Start-Sleep -Seconds 900'
}

$sleepers = @()
function Kill-Sleepers { foreach ($s in $sleepers) { Stop-Process -Id $s.Id -Force -ErrorAction SilentlyContinue } }

. (Join-Path $PSScriptRoot 'lib\CleanSlate.ps1')

# T441: this run's own IPC endpoint, before any CLI call. Sections I/J drive a
# live GUI and this script's whole subject is a watchdog that CLOSES windows —
# pointed at the user's installed release by an inherited `$GHOZTTY_IPC_SOCKET`
# it would close theirs.
. (Join-Path $PSScriptRoot 'lib\Isolation.ps1')
[void](Set-GhozttyTestIsolation -Tag 'gloop')

# T248: one shared reset instead of a private copy — see lib\CleanSlate.ps1.
# Exact-exe rather than a '*zig-out*' CommandLine match (T53b), plus the
# sibling agent and the debug session-layout manifest, so a previous run's
# pane cannot be focused in place of this run's fixture.
function Stop-DebugGhoztty {
    Reset-GhozttyTestState -Exe $Exe -SettleMs 800 | Out-Null
}

function Ghoz($argList) {
    $out = & $Exe @argList 2>&1 | ForEach-Object { $_.ToString() } | Out-String
    return @{ Code = $LASTEXITCODE; Out = $out.Trim() }
}

# Depth-first walk of a +list --json splits tree.
function Find-Leaves($node, $acc) {
    if ($null -eq $node) { return }
    if ($node.type -eq 'leaf') { $acc.Add($node.terminal) | Out-Null; return }
    Find-Leaves $node.left $acc
    Find-Leaves $node.right $acc
}
# T2497: every GUI wait in sections I-L polls for its condition for up to this
# many 500ms ticks (30s). The old budget was 20 (10s), and on a box running two
# lanes' builds and sweeps a window open, a title change or a typed line landed
# after it - a different handful of assertions red each run, none of them about
# the code. A wait breaks on success, so a green run is no slower.
$pollTicks = 60

# One `+list --json`, parsed, asked again on a failed round trip (T2497). A
# single IPC call that times out under load is not "the window is gone", and
# reading it that way scored L6 (unmarked window untouched) red off a title of
# $null. Returns $null only when every attempt failed.
function Get-ListJson {
    for ($attempt = 1; $attempt -le 4; $attempt++) {
        $r = Ghoz @('+list', '--json')
        if ($r.Code -eq 0) {
            try { return ($r.Out | ConvertFrom-Json) } catch { }
        }
        Start-Sleep -Milliseconds (500 * $attempt)
    }
    return $null
}
# Poll a condition until it holds or the budget runs out; $true if it held.
function Wait-Cond([scriptblock]$cond, [int]$ticks = $pollTicks) {
    for ($i = 0; $i -lt $ticks; $i++) {
        if (& $cond) { return $true }
        Start-Sleep -Milliseconds 500
    }
    return [bool](& $cond)
}
function Get-WindowPane($target) {
    $j = Get-ListJson
    if (-not $j) { return $null }
    foreach ($w in $j.data.windows) {
        if ($w.target -ne $target) { continue }
        foreach ($t in $w.tabs) {
            $acc = New-Object System.Collections.ArrayList
            Find-Leaves $t.splits $acc
            if ($acc.Count -gt 0) { return $acc[0] }
        }
    }
    return $null
}
function Get-WindowTitle($target) {
    $j = Get-ListJson
    if (-not $j) { return $null }
    foreach ($w in $j.data.windows) { if ($w.target -eq $target) { return $w.title } }
    return $null
}
# A window's title once the shell inside it has stopped retitling it (T2497).
# cmd sets the title as it starts, so a title captured the moment the window
# exists can change a second later with nobody touching it - which L6 then
# reported as "the unmarked window was touched".
function Get-StableTitle($target) {
    $prev = Get-WindowTitle $target
    for ($i = 0; $i -lt $pollTicks; $i++) {
        Start-Sleep -Milliseconds 1000
        $cur = Get-WindowTitle $target
        if ($null -ne $cur -and $cur -eq $prev) { return $cur }
        $prev = $cur
    }
    return $prev
}
function New-TestWindow($target) {
    Ghoz @('+new-window', "--target=$target", "--working-directory=$Repo") | Out-Null
    for ($i = 0; $i -lt $pollTicks; $i++) {
        Start-Sleep -Milliseconds 500
        $p = Get-WindowPane $target
        if ($p) { return $p }
    }
    return $null
}

# One-file-per-task fixtures (T479; the watchdog counts open task files, not
# rows in the frozen tracker table). $taskDir holds exactly one task this seat
# could work: a win todo, beside a done task, a mac-seat todo and a linux-seat
# todo that must not count - so every `remaining=1` assertion below is also
# asserting all three exclusions. $emptyTaskDir is all closed; $macOnlyTaskDir's only open task
# belongs to the Mac seat.
function Write-TaskFixture([string]$dir, [string]$id, [string]$status, [string]$seat) {
    New-Item -ItemType Directory -Force $dir | Out-Null
    @(
        '---'
        "id: $id"
        "title: `"fixture $id`""
        "status: `"$status`""
        "seat: `"$seat`""
        '---'
        ''
        "# $id - fixture"
    ) -join "`r`n" | Out-File -FilePath (Join-Path $dir "$id.md") -Encoding utf8
}
Write-TaskFixture $taskDir 'T999' 'todo' 'win'
Write-TaskFixture $taskDir 'T998' 'done' 'win'
Write-TaskFixture $taskDir 'T997' 'todo' 'mac'
Write-TaskFixture $taskDir 'T996' 'todo' 'linux'   # the Linux lane's; a win lane must not count it
Write-TaskFixture $emptyTaskDir 'T999' 'done' 'win'
Write-TaskFixture $macOnlyTaskDir 'T999' 'todo' 'mac'

# --- A. lifecycle ---------------------------------------------------------
"A. lock lifecycle"
$r = Lock-Run @('status')
Assert 'A1 status on a missing lock reports FREE' ($r.Code -eq 0 -and $r.Out -match '^FREE')

$owner = Start-Sleeper; $sleepers += $owner
$r = Lock-Run @('acquire', '-PaneId', 'PANE-A', '-ClaudePid', $owner.Id)
Assert 'A2 acquire on a free lock succeeds' ($r.Code -eq 0 -and $r.Out -match '^ACQUIRED')
# ...and the stamp Lock-Run strips is genuinely on the wire (b64c3e8aa): without
# this the normalization above could hide a message that lost its verb entirely.
Assert 'A2b the message carries its ISO timestamp prefix' `
    ($r.Raw -match '^\d{4}-\d{2}-\d{2}T[\d:.+-]+\s+ACQUIRED')
Assert 'A3 acquire reports reason=free' ($r.Out -match 'reason=free')
$L = Read-LockFile
Assert 'A4 lock records the pane id' ($L.pane_id -eq 'PANE-A')
Assert 'A5 lock records the owner pid' ([int]$L.claude_pid -eq $owner.Id)
Assert 'A6 lock records the owner process name' ($L.claude_name -eq 'powershell')
Assert 'A7 lock records the owner start time' ($L.claude_start -match '^\d{4}-\d{2}-\d{2}T')
Assert 'A8 lock records a heartbeat' ($L.heartbeat -match '^\d{4}-\d{2}-\d{2}T')

$r = Lock-Run @('status', '-PaneId', 'PANE-A')
Assert 'A9 status reports held/alive/mine' ($r.Out -match '^held' -and $r.Out -match 'alive=True' -and $r.Out -match 'mine=True')

$before = (Read-LockFile).heartbeat
Start-Sleep -Milliseconds 1100
$r = Lock-Run @('heartbeat', '-PaneId', 'PANE-A')
Assert 'A10 heartbeat from the owner succeeds' ($r.Code -eq 0 -and $r.Out -match '^HEARTBEAT')
Assert 'A11 heartbeat advances the timestamp' ((Read-LockFile).heartbeat -ne $before)

# --- B. a second session is refused --------------------------------------
""
"B. second session refused"
$r = Lock-Run @('acquire', '-PaneId', 'PANE-B', '-ClaudePid', $PID)
Assert 'B1 a different pane is refused with exit 3' ($r.Code -eq 3)
Assert 'B2 refusal names the current owner' ($r.Out -match '^BUSY' -and $r.Out -match 'owner_pane=PANE-A')
Assert 'B3 refusal reports the heartbeat age' ($r.Out -match 'age=\d')
Assert 'B4 the lock still belongs to the first session' ((Read-LockFile).pane_id -eq 'PANE-A')

# --- C. same pane re-acquires --------------------------------------------
""
"C. same pane re-acquires (a /reset-context turn)"
$turnBefore = [int](Read-LockFile).turn
$r = Lock-Run @('acquire', '-PaneId', 'PANE-A', '-ClaudePid', $owner.Id)
Assert 'C1 same pane re-acquire succeeds' ($r.Code -eq 0 -and $r.Out -match '^ACQUIRED')
Assert 'C2 reason is own-lock' ($r.Out -match 'reason=own-lock')
Assert 'C3 the turn counter advances' ([int](Read-LockFile).turn -eq $turnBefore + 1)
# The upgrade script kills claude and relaunches it in the SAME pane: a new pid
# in a known pane is the same loop slot, not a rival.
$relaunched = Start-Sleeper; $sleepers += $relaunched
$r = Lock-Run @('acquire', '-PaneId', 'PANE-A', '-ClaudePid', $relaunched.Id)
Assert 'C4 a relaunched claude in the same pane keeps the lock' ($r.Code -eq 0 -and $r.Out -match 'reason=own-lock')
Assert 'C5 the lock now records the new pid' ([int](Read-LockFile).claude_pid -eq $relaunched.Id)

# --- D. dead owner is taken over -----------------------------------------
""
"D. dead owner taken over"
Stop-Process -Id $relaunched.Id -Force -ErrorAction SilentlyContinue
Start-Sleep -Milliseconds 600
$r = Lock-Run @('status', '-PaneId', 'PANE-B')
Assert 'D1 status sees the owner is gone' ($r.Out -match '^stale-dead' -and $r.Out -match 'alive=False')
$newOwner = Start-Sleeper; $sleepers += $newOwner
$r = Lock-Run @('acquire', '-PaneId', 'PANE-B', '-ClaudePid', $newOwner.Id)
Assert 'D2 a new session takes a dead owner''s lock' ($r.Code -eq 0 -and $r.Out -match 'reason=dead-owner')
Assert 'D3 the lock now names the new pane' ((Read-LockFile).pane_id -eq 'PANE-B')
Assert 'D4 the turn counter restarts for a new owner' ([int](Read-LockFile).turn -eq 1)

# --- E. stale heartbeat is taken over ------------------------------------
""
"E. stale heartbeat taken over"
Set-LockStale 120
$r = Lock-Run @('status', '-PaneId', 'PANE-C')
Assert 'E1 status flags a stale heartbeat with the owner alive' ($r.Out -match '^stale-heartbeat' -and $r.Out -match 'alive=True')
$r = Lock-Run @('acquire', '-PaneId', 'PANE-C', '-ClaudePid', $PID)
Assert 'E2 a stale lock is taken over' ($r.Code -eq 0 -and $r.Out -match 'reason=stale-heartbeat')
# ...but not before it is stale: -StaleMinutes is honoured.
Set-LockStale 40
$r = Lock-Run @('acquire', '-PaneId', 'PANE-D', '-ClaudePid', $PID, '-StaleMinutes', 90)
Assert 'E3 a 40m-old heartbeat is NOT stale at -StaleMinutes 90' ($r.Code -eq 3)
$r = Lock-Run @('acquire', '-PaneId', 'PANE-D', '-ClaudePid', $PID, '-StaleMinutes', 30)
Assert 'E4 the same lock IS stale at -StaleMinutes 30' ($r.Code -eq 0 -and $r.Out -match 'reason=stale-heartbeat')

# --- F. pid recycling ----------------------------------------------------
""
"F. recycled pid cannot hold the lock"
$L = Read-LockFile
$L.claude_start = (Get-Date).AddDays(-3).ToString('o')   # same live pid, wrong process
Write-LockFile $L
$r = Lock-Run @('status', '-PaneId', 'PANE-E')
Assert 'F1 a start-time mismatch reads as a dead owner' ($r.Out -match '^stale-dead')
$r = Lock-Run @('acquire', '-PaneId', 'PANE-E', '-ClaudePid', $PID)
Assert 'F2 the lock is taken over' ($r.Code -eq 0 -and $r.Out -match 'reason=dead-owner')

# --- G. non-owner heartbeat/release --------------------------------------
""
"G. non-owner cannot heartbeat or release"
$r = Lock-Run @('heartbeat', '-PaneId', 'PANE-X')
Assert 'G1 heartbeat from a stranger exits 4' ($r.Code -eq 4 -and $r.Out -match '^NOTOWNER')
$r = Lock-Run @('release', '-PaneId', 'PANE-X')
Assert 'G2 release from a stranger exits 4' ($r.Code -eq 4 -and $r.Out -match '^NOTOWNER')
Assert 'G3 the lock survives both' ((Read-LockFile).pane_id -eq 'PANE-E')
$r = Lock-Run @('release', '-PaneId', 'PANE-E')
Assert 'G4 the owner can release' ($r.Code -eq 0 -and $r.Out -match '^RELEASED')
Assert 'G5 the lock file is gone' (-not (Test-Path $lock))
$r = Lock-Run @('release', '-PaneId', 'PANE-E')
Assert 'G6 releasing an absent lock is a no-op' ($r.Code -eq 0 -and $r.Out -match '^FREE')

# --- H. watchdog decisions (dry run) -------------------------------------
""
"H. watchdog decisions"
$healthy = Start-Sleeper; $sleepers += $healthy
Lock-Run @('acquire', '-PaneId', 'PANE-H', '-ClaudePid', $healthy.Id) | Out-Null
$r = Dog-Run @('-DryRun')
Assert 'H1 a healthy lock produces no action' ($r.Out -match 'ACTION none')
Assert 'H2 the healthy tick is logged' ($r.Out -match 'healthy: pane=PANE-H')

# Which window the last-resort branch opens depends on whether an APP is
# running (T849), so every arm below that expects `new-window` says so with a
# stand-in that ANSWERS `+list` - an empty window list, which is "an app is up
# and the pane is not in it", the state these arms were always about. Before
# T849 they read the question off whatever ghoztty happened to be running on
# the box, which was this session's own installed app: correct here and a
# false red on a box with nothing open.
$fakeAppUp = Join-Path $root 'fake-ghoztty-app-up.cmd'
@('@echo off', 'echo {"data":{"windows":[]}}', 'exit /b 0') -join "`r`n" |
    Out-File -FilePath $fakeAppUp -Encoding ascii

Set-LockStale 120
$r = Dog-Run @('-DryRun', '-GhozttyExe', $fakeAppUp)
Assert 'H3 a stale lock with a gone pane opens a window' ($r.Out -match 'ACTION new-window')
Assert 'H4 the re-entry names the remaining task count' ($r.Out -match 'remaining=1')

Remove-Item $lock -Force -ErrorAction SilentlyContinue
$r = Dog-Run @('-DryRun', '-GhozttyExe', $fakeAppUp)
Assert 'H5 no lock at all also re-enters' ($r.Out -match 'ACTION new-window')

$r = Dog-Run @('-DryRun') $emptyTaskDir
Assert 'H6 a task dir with nothing open produces no action' ($r.Out -match 'ACTION none')
Assert 'H7 and says why' ($r.Out -match 'no open tasks for this seat')
$r = Dog-Run @('-DryRun') $macOnlyTaskDir
Assert 'H7b a dir whose only open task is seat: mac also idles' ($r.Out -match 'ACTION none' -and $r.Out -match 'no open tasks for this seat')
$r = Dog-Run @('-DryRun', '-GhozttyExe', $fakeAppUp) (Join-Path $root 'no-such-tasks')
Assert 'H7c a missing task dir never blocks re-entry' ($r.Out -match 'ACTION new-window' -and $r.Out -match 'remaining=-1')

# Rearm: a real (non-dry) action stamps the state file; the next tick holds off.
([ordered]@{ last_action = 'new-window'; last_action_at = (Get-Date).ToString('o') } |
    ConvertTo-Json) | Out-File -FilePath $state -Encoding utf8
$r = Dog-Run @('-DryRun')
Assert 'H8 the rearm window suppresses a second re-entry' ($r.Out -match 'ACTION none')
Assert 'H9 and says so' ($r.Out -match 'rearm not elapsed')
$r = Dog-Run @('-DryRun', '-RearmMinutes', 0, '-GhozttyExe', $fakeAppUp)
Assert 'H10 -RearmMinutes 0 re-enters again' ($r.Out -match 'ACTION new-window')
Remove-Item $state -Force -ErrorAction SilentlyContinue

# --- H11-H16. the app is GONE, not just the pane (T849) -------------------
#
# Session persistence means the app and the session have separate lifetimes: the
# window can close while ghoztty-agent.exe goes on hosting the session's
# ConPTYs, leaving the loop alive, healthy, and with no UI to type into. Every
# recovery above ends in an IPC call, and `+new-window` against no instance
# exits 1 with "No running Ghoztty instance found. Launch Ghoztty first."
# (src/cli/new_window.zig) - so the supervisor's own last resort could not fire
# in the one state that most needs it, and the loop waited out the 45-minute
# sweep instead.
""
"H11-H16. app-gone recovery (T849)"
# A stand-in that answers the way the CLI does with nothing listening. Same
# shape as the app-up stub above, opposite verdict, so the two arms differ in
# exactly the thing under test.
$fakeAppGone = Join-Path $root 'fake-ghoztty-app-gone.cmd'
@('@echo off', 'echo No running Ghoztty instance found. 1>&2', 'exit /b 1') -join "`r`n" |
    Out-File -FilePath $fakeAppGone -Encoding ascii

Remove-Item $lock -Force -ErrorAction SilentlyContinue
$r = Dog-Run @('-DryRun', '-GhozttyExe', $fakeAppGone)
Assert 'H11 no app at all launches one instead of asking for a window' ($r.Out -match 'ACTION launch-app')
Assert 'H12 and says which state it saw' ($r.Out -match 'app=gone' -and $r.Out -match 'LAUNCHING one with the resume shim')
# The negative control for the same probe: the ONLY difference between these two
# runs is whether the stand-in answers, and the verdict must follow it.
$r = Dog-Run @('-DryRun', '-GhozttyExe', $fakeAppUp)
Assert 'H13 an app that answers still gets asked for a window' ($r.Out -match 'ACTION new-window' -and $r.Out -match 'app=running')
# A pane that IS reachable is still the better target: launching is the last
# resort of a last resort, never the first thing tried.
Lock-Run @('acquire', '-PaneId', 'PANE-H', '-ClaudePid', $PID) | Out-Null
$r = Dog-Run @('-DryRun', '-GhozttyExe', $fakeAppGone)
Assert 'H14 a healthy lock is not recovered just because the app probe would fail' ($r.Out -match 'ACTION none')
Remove-Item $lock -Force -ErrorAction SilentlyContinue

# And the TURN's own way out, which is the half that makes this seconds rather
# than minutes: `go-loop-exec.ps1 recover`. It refuses outright when an app is
# running, because "the reset failed" has many causes and typing at a live loop
# over a misdiagnosis is worse than reporting one.
# Exec-Run pins the repo's own zig-out exe, and which ghoztty answers is the
# whole question here - so these two drive the script against the stand-ins
# directly. -NoRecover stops after the diagnosis: this arm pins WHAT it decided,
# not the window it would open (I/J own real re-entry against a live GUI).
# -StatePath is not optional here: without it the watchdog this spawns would
# write its rearm stamp into the REAL repo's temp\, and suppress the live
# supervisor's next re-entry for twenty minutes.
function Recover-Run([string]$exeArg, [string[]]$more) {
    $argList = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $execScript,
        '-Repo', $Repo, '-LockPath', $lock, '-StopPath', $stopFile, '-StatePath', $state,
        '-LogPath', $log, '-TaskDir', $taskDir,   # T1713: same reason, for the log and queue
        '-GhozttyExe', $exeArg, 'recover', '-PaneId', 'PANE-NONE') + $more
    $o = & powershell @argList 2>&1 | ForEach-Object { $_.ToString() } | Out-String
    return @{ Code = $LASTEXITCODE; Out = $o.Trim() }
}
$r = Recover-Run $fakeAppUp @('-NoRecover')
Assert 'H15 recover refuses while an app is answering (exit 2)' ($r.Code -eq 2 -and $r.Out -match 'NOT THE APP-GONE CASE')
$r = Recover-Run $fakeAppGone @('-NoRecover')
Assert 'H16 with no app it says so and stops at -NoRecover' ($r.Code -eq 0 -and $r.Out -match 'APP GONE' -and $r.Out -match 'nothing was restarted')
# T1133's rule, for this gate: the failure verdict has to be OBSERVED. Driven
# for real against the app-gone stand-in, the watchdog launches it, the
# stand-in exits, and the lock never reaches `held` - which is exactly the
# 2026-09-09 shape the loop must not report as success. -HeldTimeoutSeconds
# keeps the wait short; the verdict, not the duration, is what is being pinned.
Remove-Item $state -Force -ErrorAction SilentlyContinue
$r = Recover-Run $fakeAppGone @('-HeldTimeoutSeconds', '6')
Assert 'H17 a launch the loop never comes back from is RECOVER INCOMPLETE (exit 5)' `
    ($r.Code -eq 5 -and $r.Out -match 'RECOVER INCOMPLETE')
Assert 'H18 and the watchdog really took the launch-app path getting there' ($r.Out -match 'ACTION launch-app')
Remove-Item $state -Force -ErrorAction SilentlyContinue

# T2662: and WHAT it launched the app with. At launch `--command=` is a config
# key - the default command of every surface the app ever opens - and the app
# launched here is the user's own terminal: after the 2026-11-03 reboot every
# pane the user opened ran the loop shim and two of them took lane b's lock. The
# shim belongs in `--initial-command=` (first surface only). A stand-in that
# records its argv and answers like nothing is listening, so the probe says
# "gone" and the launch line is the one that carries --working-directory.
$fakeAppGoneArgv = Join-Path $root 'fake-ghoztty-app-gone-argv.cmd'
$argvLog = Join-Path $root 'fake-app-argv.txt'
Remove-Item $argvLog -Force -ErrorAction SilentlyContinue
@('@echo off', "echo %*>>`"$argvLog`"", 'echo No running Ghoztty instance found. 1>&2', 'exit /b 1') -join "`r`n" |
    Out-File -FilePath $fakeAppGoneArgv -Encoding ascii
$r = Recover-Run $fakeAppGoneArgv @('-HeldTimeoutSeconds', '6')
# T2497: what the app was launched WITH, read from either end. The stand-in
# records its own argv - but it is a .cmd started into a new console, and on a
# loaded box that console sometimes stalls for over a minute before running its
# first line (measured: 2 of 60 launches under 16 CPU burners never exited
# inside 60s). The launch itself had happened, with the right arguments, and
# H19/H20 went red over it. The process exists from the moment it is created, so
# its CommandLine carries the same argv whether or not cmd ever gets to echo it;
# take whichever answers first, and end a stalled stand-in ourselves.
$launchPid = 0
if ($r.Out -match 'launch-app started .*fake-ghoztty-app-gone-argv\.cmd pid=(\d+)') { $launchPid = [int]$Matches[1] }
$launchLine = $null
[void](Wait-Cond {
    $script:launchLine = @(Get-Content -LiteralPath $argvLog -ErrorAction SilentlyContinue |
        Where-Object { $_ -match '--working-directory' }) | Select-Object -First 1
    if (-not $script:launchLine -and $launchPid) {
        $lp = Get-CimInstance Win32_Process -Filter "ProcessId=$launchPid" -ErrorAction SilentlyContinue
        if ($lp -and $lp.CommandLine -match 'fake-ghoztty-app-gone-argv\.cmd' -and $lp.CommandLine -match '--working-directory') {
            $script:launchLine = $lp.CommandLine
        }
    }
    [bool]$script:launchLine
})
if ($launchPid) {
    $lp = Get-CimInstance Win32_Process -Filter "ProcessId=$launchPid" -ErrorAction SilentlyContinue
    if ($lp -and $lp.CommandLine -match 'fake-ghoztty-app-gone-argv\.cmd') {
        Stop-Process -Id $launchPid -Force -ErrorAction SilentlyContinue
    }
}
Assert 'H19 the app-gone launch hands the shim to --initial-command (first surface only)' `
    ($r.Out -match 'ACTION launch-app' -and $launchLine -and $launchLine -match '--initial-command=\S*resume')
# Negative half: `--command=` anywhere on the launch line is the defect itself.
Assert 'H20 and never as --command, which would make it every pane''s default' `
    ($launchLine -and $launchLine -notmatch '(^|\s)"?--command=')
Remove-Item $state, $argvLog -Force -ErrorAction SilentlyContinue

# --- H21-H29. the app is WEDGED, not gone (T4145) ---------------------------
#
# 2026-12-05 17:12: the installed app was alive with its windows up but
# half-quit (T4144), so +list answered "No running Ghoztty instance found".
# recover read that as APP GONE and released the lock, and the watchdog then
# launched a fresh ghoztty.exe three times in an hour - each copy exited beside
# the live one - ending in RECOVERY INEFFECTIVE with no cause named. The stand-in
# here is the same shape: the app-gone .cmd answers +list exactly as the CLI did
# that day, while a long-lived process runs the app's "exe" (-AppExePath, a copy
# of ping.exe) and a fake app log carries that pid's still-waiting line.
""
"H21-H29. wedged-app recovery (T4145)"
. (Join-Path $Repo 'scripts\lib\AppState.ps1')
$wedgedExe = Join-Path $root 'fake-wedged-app.exe'
Copy-Item -LiteralPath (Join-Path $env:SystemRoot 'System32\PING.EXE') -Destination $wedgedExe -Force
$wedged = Start-Process -FilePath $wedgedExe -ArgumentList @('-n', '600', '127.0.0.1') -WindowStyle Hidden -PassThru
$appLog = Join-Path $root 'fake-app.log'
@("2026-12-06T01:12:00.000Z $($wedged.Id) info(win32): unrelated line",
  "2026-12-06T01:12:38.819Z $($wedged.Id) warning(win32_ipc): IPC request action=set-banner still waiting after 13495022ms - queued",
  "2026-12-06T01:12:39.000Z 99999 warning(win32_ipc): IPC request action=list still waiting after 5ms - another pid") |
    Out-File -FilePath $appLog -Encoding utf8
$wedgedArgs = @('-AppExePath', $wedgedExe, '-AppLogPath', $appLog)
try {
    # The library first, on injected processes: every verdict, and the pid filter.
    $gone = @{ Code = 1; Err = 'No running Ghoztty instance found.' }
    $old = [pscustomobject]@{ Id = $wedged.Id; StartTime = (Get-Date).AddMinutes(-10) }
    $young = [pscustomobject]@{ Id = $wedged.Id; StartTime = (Get-Date).AddSeconds(-2) }
    $s1 = Get-GhozttyAppState -ListResult @{ Code = 0 } -Processes @($old) -LogPath $appLog
    $s2 = Get-GhozttyAppState -ListResult $gone -Processes @() -LogPath $appLog
    $s3 = Get-GhozttyAppState -ListResult $gone -Processes @($young) -LogPath $appLog
    $s4 = Get-GhozttyAppState -ListResult $gone -Processes @($old) -LogPath $appLog
    Assert 'H21 the probe tells running / gone / starting / wedged apart' `
        ($s1.State -eq 'running' -and $s2.State -eq 'gone' -and $s3.State -eq 'starting' -and $s4.State -eq 'wedged')
    Assert 'H22 a wedged verdict quotes THAT pid''s still-waiting line, not another pid''s' `
        ($s4.StallLine -match 'action=set-banner still waiting' -and $s4.StallLine -notmatch 'another pid')
    # The process lookup is by full path: the real stand-in is found, and the
    # same file name at another path is not.
    $found = @(Get-GhozttyAppProcesses $wedgedExe)
    $other = @(Get-GhozttyAppProcesses (Join-Path $root 'elsewhere\fake-wedged-app.exe'))
    Assert 'H23 the app process is matched by full exe path only' `
        ($found.Count -eq 1 -and $found[0].Id -eq $wedged.Id -and $other.Count -eq 0)

    # The watchdog, against the real stand-in process.
    Remove-Item $lock, $state -Force -ErrorAction SilentlyContinue
    $r = Dog-Run (@('-DryRun', '-GhozttyExe', $fakeAppGone, '-AppStartGraceSeconds', '0') + $wedgedArgs)
    Assert 'H24 a wedged app is reported, not launched over' `
        ($r.Out -match 'ACTION app-wedged' -and $r.Out -notmatch 'ACTION launch-app')
    Assert 'H25 and the report names the pid and the stall line' `
        ($r.Out -match "APP WEDGED .*pid=$($wedged.Id)" -and $r.Out -match 'action=set-banner still waiting')
    $r = Dog-Run (@('-DryRun', '-GhozttyExe', $fakeAppGone) + $wedgedArgs)
    Assert 'H26 an app still inside its start grace is waited for, not launched over' `
        ($r.Out -match 'ACTION app-starting' -and $r.Out -notmatch 'ACTION launch-app')
    # Negative control: the same tick with the process gone launches (H11's verdict).
    $r = Dog-Run (@('-DryRun', '-GhozttyExe', $fakeAppGone, '-AppStartGraceSeconds', '0',
        '-AppExePath', (Join-Path $root 'elsewhere\fake-wedged-app.exe'), '-AppLogPath', $appLog))
    Assert 'H27 with no such process the same tick still launches (the probe can say gone)' ($r.Out -match 'ACTION launch-app')
    # A forced tick gated on the loop coming back must not read a wedge as success.
    $r = Dog-Run (@('-RearmMinutes', '0', '-Force', '-WaitForHeldSeconds', '5', '-GhozttyExe', $fakeAppGone,
        '-AppStartGraceSeconds', '0') + $wedgedArgs)
    Assert 'H28 a gated tick over a wedged app is RECOVERY UNCONFIRMED (exit 5)' `
        ($r.Code -eq 5 -and $r.Out -match 'ACTION app-wedged')

    # recover: names the wedge, releases the lock, launches nothing (exit 6).
    # The lock is this session's own (recover runs as -PaneId PANE-NONE), as it
    # is for a real turn whose reset failed.
    Lock-Run @('acquire', '-PaneId', 'PANE-NONE', '-ClaudePid', $PID) | Out-Null
    $r = Recover-Run $fakeAppGone (@('-HeldTimeoutSeconds', '6', '-AppStartGraceSeconds', '0') + $wedgedArgs)
    $lk = $null; try { $lk = Get-Content -LiteralPath $lock -Raw | ConvertFrom-Json } catch { }
    Assert 'H29 recover over a wedged app says APP WEDGED, exits 6, releases the lock and launches nothing' `
        ($r.Code -eq 6 -and $r.Out -match "APP WEDGED .*pid=$($wedged.Id)" -and $r.Out -notmatch 'APP GONE' -and
         $r.Out -notmatch 'launch-app' -and (-not $lk -or $lk.state -ne 'held'))
} catch {
    # A throw in this section is a red, never an unwind past the verdict.
    Assert "H21-H29 section ran to the end (threw: $($_.Exception.Message))" $false
} finally {
    Stop-Process -Id $wedged.Id -Force -ErrorAction SilentlyContinue
    Remove-Item $lock, $state -Force -ErrorAction SilentlyContinue
}

# --- I / J. real re-entry against a live GUI -----------------------------
""
"I. real re-entry (new window)"
Stop-DebugGhoztty
Assert-GhozttyPrivateEndpoint -Exe $Exe
# T211 desktop: every window these sections open is driven over IPC, never by
# SendInput or screen capture, so this migrates off the interactive desktop
# cleanly - and a watchdog test that yanks the user's foreground while they
# work is exactly what they asked us to stop doing.
. (Join-Path $PSScriptRoot 'lib\TestDesktop.ps1')
$td = $null
try {
    $td = New-TestDesktop
    Start-OnTestDesktop -Exe $Exe -Arguments @('--session-persistence=false') -WorkingDirectory $Repo | Out-Null
} catch {
    # A desktop we cannot create must not cost the whole suite; say so loudly
    # and fall back, rather than reporting a green run that never happened.
    "  NOTE test desktop unavailable ($_); falling back to the interactive desktop"
    $td = $null
    # T689: the fallback keeps the app's stderr the same way the test-desktop
    # path does - this is the branch that runs when something is already wrong.
    Start-Process $Exe -ArgumentList '--session-persistence=false' `
        -RedirectStandardError (Join-Path $root 'app-fallback.err.txt') | Out-Null
}
$ready = $false
for ($i = 0; $i -lt 40; $i++) {
    Start-Sleep -Milliseconds 500
    if ((Ghoz @('+list')).Code -eq 0) { $ready = $true; break }
}
Assert 'I0 the debug GUI is up' $ready
# Before the watchdog is pointed at anything: prove it is ours.
if ($ready) { Assert-GhozttyIsolated -Exe $Exe }

if ($ready) {
    Remove-Item $lock, $state -Force -ErrorAction SilentlyContinue
    $marker = 'GO-LOOP-REENTRY-OK'
    $r = Dog-Run @('-GhozttyExe', $Exe, '-ClaudeCommand', 'echo', '-ResumePrompt', $marker,
        '-WindowTarget', 'go-loop-test')
    Assert 'I1 the watchdog opened a window' ($r.Out -match 'ACTION new-window')
    $pane = $null
    for ($i = 0; $i -lt $pollTicks; $i++) {
        Start-Sleep -Milliseconds 500
        $pane = Get-WindowPane 'go-loop-test'
        if ($pane) { break }
    }
    Assert 'I2 the window exists and has a pane' ($null -ne $pane)
    if ($pane) {
        $seen = ''
        for ($i = 0; $i -lt $pollTicks; $i++) {
            Start-Sleep -Milliseconds 500
            $seen = (Ghoz @('+read', "--name=$($pane.id)", '--lines=20')).Out
            if ($seen -match $marker) { break }
        }
        Assert 'I3 the pane really ran the resume shim' ($seen -match $marker)
    }
    Assert 'I4 the shim carries the whole quoted prompt' `
        ((Get-Content $laneShim -Raw) -match "echo `"$marker`"")
    Assert 'I5 the re-entry is recorded in the state file' `
        ((Test-Path $state) -and ((Get-Content $state -Raw | ConvertFrom-Json).last_action -eq 'new-window'))
    Ghoz @('+close', '--target=go-loop-test') | Out-Null

    ""
    "I6. re-entry when the target name is held by a window that is not the loop (T2663)"
    # The 2026-11-03 shape: the user's own chat window is named `main`, the
    # watchdog runs `+new-window --target=main`, the existing window is merely
    # focused, the command exits 0 and no loop ever starts.
    $busyName = 'go-loop-held'
    Ghoz @('+new-window', "--target=$busyName", "--working-directory=$Repo") | Out-Null
    $busyPane = $null
    for ($i = 0; $i -lt $pollTicks; $i++) {
        Start-Sleep -Milliseconds 500
        $busyPane = Get-WindowPane $busyName
        if ($busyPane) { break }
    }
    Assert 'I6a an unmarked window already answers to the target name' ($null -ne $busyPane)
    if ($busyPane) {
        Remove-Item $lock, $state -Force -ErrorAction SilentlyContinue
        $marker6 = 'GO-LOOP-REENTRY-T2663'
        $r = Dog-Run @('-GhozttyExe', $Exe, '-ClaudeCommand', 'echo', '-ResumePrompt', $marker6,
            '-WindowTarget', $busyName)
        Assert 'I6b the watchdog still reports a new window' ($r.Out -match 'ACTION new-window')
        $altPane = $null
        for ($i = 0; $i -lt $pollTicks; $i++) {
            Start-Sleep -Milliseconds 500
            $altPane = Get-WindowPane "$busyName-loop"
            if ($altPane) { break }
        }
        Assert 'I6c a NEW window opened under the reserved <target>-loop name' ($null -ne $altPane)
        if ($altPane) {
            $seen = ''
            for ($i = 0; $i -lt $pollTicks; $i++) {
                Start-Sleep -Milliseconds 500
                $seen = (Ghoz @('+read', "--name=$($altPane.id)", '--lines=20')).Out
                if ($seen -match $marker6) { break }
            }
            Assert 'I6d the new window really ran the resume shim' ($seen -match $marker6)
        }
        $busySeen = (Ghoz @('+read', "--name=$($busyPane.id)", '--lines=40')).Out
        Assert 'I6e the window that held the name was left alone' ($busySeen -notmatch $marker6)
        $logText = if (Test-Path $log) { Get-Content $log -Raw } else { '' }
        Assert 'I6f the log says why the name moved' ($logText -match "held by a window that is not this lane's loop")
        Ghoz @('+close', "--target=$busyName-loop") | Out-Null
    }
    Ghoz @('+close', "--target=$busyName") | Out-Null

    ""
    "J. real re-entry (nudge a live but stalled session)"
    $r = Ghoz @('+new-window', '--target=go-loop-live', "--working-directory=$Repo")
    $pane = $null
    for ($i = 0; $i -lt $pollTicks; $i++) {
        Start-Sleep -Milliseconds 500
        $pane = Get-WindowPane 'go-loop-live'
        if ($pane) { break }
    }
    Assert 'J0 a stand-in loop pane is open' ($null -ne $pane)
    if ($pane) {
        $live = Start-Sleeper; $sleepers += $live
        Lock-Run @('acquire', '-PaneId', $pane.id, '-ClaudePid', $live.Id) | Out-Null
        Set-LockStale 120
        Remove-Item $state -Force -ErrorAction SilentlyContinue
        Start-Sleep -Seconds 2   # let the pane settle so its tail stops moving
        $r = Dog-Run @('-GhozttyExe', $Exe, '-ResumePrompt', 'read go.md and go', '-ProbeGapSeconds', 3)
        Assert 'J1 a live owner in a live pane is nudged, not replaced' ($r.Out -match 'ACTION nudge')
        Assert 'J2 no second window was opened' (-not (Get-WindowPane 'go-loop-test'))
        $seen = ''
        for ($i = 0; $i -lt $pollTicks; $i++) {
            Start-Sleep -Milliseconds 500
            $seen = (Ghoz @('+read', "--name=$($pane.id)", '--lines=20')).Out
            if ($seen -match 'read go\.md and go') { break }
        }
        Assert 'J3 the resume prompt was typed into the pane' ($seen -match 'read go\.md and go')

        # A pane that is still producing output is mid-task: leave it alone.
        #
        # The producer must outlast the probe, which is the bug this arm had
        # until 2026-09-18: `(1,1,9999)` echoes take under a second of CPU, so
        # on an idle box the loop had finished long before the watchdog's second
        # sample, the pane read static, and J4/J5 went red over a watchdog that
        # was behaving perfectly. It passed only when the box was loaded enough
        # to stretch 9999 echoes past five seconds - a test that measures the
        # box, inverted. The count is now effectively unbounded (hours at this
        # rate); the C-c and the +close below are what end it.
        Remove-Item $state -Force -ErrorAction SilentlyContinue
        Ghoz @('+send-keys', "--target=$($pane.id)", 'for /l %i in (1,1,99999999) do @echo busy %i', 'Enter') | Out-Null
        # Wait for the producer to be RUNNING rather than assuming two seconds
        # is enough (T1174). On a loaded box - several harnesses and a build in
        # flight - cmd had not started echoing inside that window, the pane read
        # static, and J4/J5 went red over a watchdog that was right. Poll for
        # the loop's own output; a pane that never gets going inside the budget
        # is a box too slow to measure this on, so the arm reports SKIP (not
        # measured) instead of FAIL (broken).
        $busySeen = $false
        for ($i = 0; $i -lt 60; $i++) {
            $bA = (Ghoz @('+read', "--name=$($pane.id)", '--lines=20')).Out
            if ($bA -match 'busy \d+') { $busySeen = $true; break }
            Start-Sleep -Milliseconds 500
        }
        if (-not $busySeen) {
            "  SKIP J3b-J5 (the busy loop never produced output inside 30s; box too loaded to measure)"
            $script:skipped++
        } else {
            # And SAY whether the pane was producing, rather than inferring it
            # from the verdict. Without this the arm cannot tell "the watchdog
            # correctly left a busy pane alone" from "the producer died and the
            # watchdog was wrong about a static one" - which is exactly the
            # confusion that made the old red unreadable. Polled for the same
            # reason as above: a changed tail is the evidence, not the clock.
            $bB = $bA
            for ($i = 0; $i -lt 20 -and $bB -eq $bA; $i++) {
                Start-Sleep -Milliseconds 500
                $bB = (Ghoz @('+read', "--name=$($pane.id)", '--lines=20')).Out
            }
            Assert 'J3b the pane really is still producing (the arm below measures nothing otherwise)' ($bA -ne $bB)
            $r = Dog-Run @('-GhozttyExe', $Exe, '-ProbeGapSeconds', 3)
            Assert 'J4 a pane that is still producing output is not nudged' ($r.Out -match 'ACTION none')
            Assert 'J5 and the watchdog says why' ($r.Out -match 'still producing output')
        }
        Ghoz @('+send-keys', "--target=$($pane.id)", 'C-c') | Out-Null
        Ghoz @('+close', '--target=go-loop-live') | Out-Null
    }

    ""
    "K. execution-window marking"
    $paneA = New-TestWindow 'exec-a'
    $paneC = New-TestWindow 'plain-c'
    Assert 'K0 two stand-in windows are open' ($null -ne $paneA -and $null -ne $paneC)
    "  (lane $laneId, marker '$laneMarker')"
    Assert 'K0b lane a keeps the historical marker and shim names' `
        ((Get-LoopLaneMarker 'a') -eq '[go-loop]' -and
         (Split-Path -Leaf (Get-LoopLaneResumeShim 'a')) -eq 'ghoztty-go-loop-resume.cmd')
    if ($paneA -and $paneC) {
        $r = Exec-Run @('mark', '-PaneId', $paneA.id)
        Assert 'K1 mark succeeds' ($r.Code -eq 0 -and $r.Out -match '^MARKED')
        Assert 'K2 the window title carries the marker' (Wait-Cond { (Get-WindowTitle 'exec-a') -like $laneMarkerLike })
        Assert 'K3 an unmarked window keeps its own title' ((Get-WindowTitle 'plain-c') -notlike $laneMarkerLike)
        $r = Exec-Run @('list', '-PaneId', $paneA.id)
        Assert 'K4 list flags only the marked window' `
            (([regex]::Matches($r.Out, '(?m)^EXEC ')).Count -eq 1 -and $r.Out -match 'EXEC exec-a')
        $r = Exec-Run @('unmark', '-PaneId', $paneA.id)
        Assert 'K5 unmark succeeds' ($r.Code -eq 0 -and $r.Out -match '^UNMARKED')
        Assert 'K6 the marker is gone from the title' (Wait-Cond { $t = Get-WindowTitle 'exec-a'; $null -ne $t -and $t -notlike $laneMarkerLike })
    }

    ""
    "L. duplicate execution windows resolve themselves"
    $paneB = New-TestWindow 'exec-b'
    Assert 'L0 a second execution window is open' ($null -ne $paneB)
    if ($paneA -and $paneB -and $paneC) {
        # A holds the lock (a live owner); B is a marked duplicate; C is the
        # user's task-filing window - unmarked, and must be left strictly alone.
        $primary = Start-Sleeper; $sleepers += $primary
        Remove-Item $lock -Force -ErrorAction SilentlyContinue
        Lock-Run @('acquire', '-PaneId', $paneA.id, '-ClaudePid', $primary.Id) | Out-Null
        Exec-Run @('mark', '-PaneId', $paneB.id) | Out-Null
        $titleC = Get-StableTitle 'plain-c'

        $r = Exec-Run @('claim', '-PaneId', $paneA.id, '-GraceSeconds', 1)
        Assert 'L1 the lock holder claims primary' ($r.Code -eq 0 -and $r.Out -match '^PRIMARY')
        Assert 'L2 it marks its own window' (Wait-Cond { (Get-WindowTitle 'exec-a') -like $laneMarkerLike })
        Assert 'L3 it names the duplicate' ($r.Out -match 'DUPLICATE execution window target=exec-b')
        Assert 'L4 it reports resolving exactly one' ($r.Out -match 'resolved 1 duplicate')
        $gone = $false
        for ($i = 0; $i -lt $pollTicks; $i++) {
            Start-Sleep -Milliseconds 500
            if (-not (Get-WindowPane 'exec-b')) { $gone = $true; break }
        }
        Assert 'L5 the duplicate window is closed' $gone
        Assert 'L6 the UNMARKED window is untouched' `
            (($null -ne (Get-WindowPane 'plain-c')) -and ((Get-WindowTitle 'plain-c') -eq $titleC))

        # The loser's side of the same protocol: a marked window that does not
        # hold the lock stands down, tells the primary, and unmarks itself.
        $paneD = New-TestWindow 'exec-d'
        Assert 'L7 a would-be duplicate is open' ($null -ne $paneD)
        if ($paneD) {
            Exec-Run @('mark', '-PaneId', $paneD.id) | Out-Null
            $r = Exec-Run @('claim', '-PaneId', $paneD.id, '-NoSelfClose')
            Assert 'L8 it stands down with exit 3' ($r.Code -eq 3 -and $r.Out -match '^STAND-DOWN')
            Assert 'L9 it names the primary it deferred to' ($r.Out -match "notified primary in pane $($paneA.id)")
            Assert 'L10 it unmarks itself' (Wait-Cond { $t = Get-WindowTitle 'exec-d'; $null -ne $t -and $t -notlike $laneMarkerLike })
            $seen = ''
            for ($i = 0; $i -lt $pollTicks; $i++) {
                Start-Sleep -Milliseconds 500
                $seen = (Ghoz @('+read', "--name=$($paneA.id)", '--lines=20')).Out
                if ($seen -match 'stood down') { break }
            }
            Assert 'L11 the primary was really told, in its own pane' ($seen -match 'duplicate execution window .* stood down')

            # ...and with self-close on (the default), the duplicate goes away.
            Exec-Run @('mark', '-PaneId', $paneD.id) | Out-Null
            Exec-Run @('claim', '-PaneId', $paneD.id) | Out-Null
            $gone = $false
            for ($i = 0; $i -lt $pollTicks; $i++) {
                Start-Sleep -Milliseconds 500
                if (-not (Get-WindowPane 'exec-d')) { $gone = $true; break }
            }
            Assert 'L12 a stood-down duplicate closes itself' $gone
        }

        # T4563: a marked window that holds a SECOND terminal (on 2026-12-22 the
        # user's own Claude session, restored beside the dead loop's pane) is
        # unmarked and nothing in it is closed or typed into. L3-L5 above are the
        # negative control: a one-pane duplicate is still closed.
        $paneE = New-TestWindow 'exec-e'
        if ($paneE) {
            Ghoz @('+split', "--target=$($paneE.id)", '--name=exec-e-user', "--working-directory=$Repo") | Out-Null
            $twoPanes = {
                $j = Get-ListJson; $n = 0
                if ($j) { foreach ($w in $j.data.windows) { if ($w.target -ne 'exec-e') { continue }
                    foreach ($t in $w.tabs) { $acc = New-Object System.Collections.ArrayList; Find-Leaves $t.splits $acc; $n += $acc.Count } } }
                $n
            }
            Assert 'L13 a marked window holding two terminals is open' (Wait-Cond { (& $twoPanes) -eq 2 })
            Exec-Run @('mark', '-PaneId', $paneE.id) | Out-Null
            Assert 'L13b it carries the marker' (Wait-Cond { (Get-WindowTitle 'exec-e') -like $laneMarkerLike })
            $r = Exec-Run @('claim', '-PaneId', $paneA.id, '-GraceSeconds', 1)
            Assert 'L14 claim names it SHARED, not a duplicate' `
                ($r.Out -match 'SHARED marked window target=exec-e' -and $r.Out -notmatch 'DUPLICATE execution window target=exec-e')
            # An absence: watched across the claim's 1s grace and twice that again,
            # so a close that lands late is still seen.
            $held = $true
            $until = (Get-Date).AddSeconds(3)
            while ((Get-Date) -lt $until) {
                if ((& $twoPanes) -ne 2) { $held = $false; break }
                Start-Sleep -Milliseconds 250
            }
            Assert 'L15 both of its panes are still open' ($held -and (& $twoPanes) -eq 2)
            Assert 'L16 its marker is gone, so the next claim and the health check leave it alone' `
                (Wait-Cond { $t = Get-WindowTitle 'exec-e'; $null -ne $t -and $t -notlike $laneMarkerLike })
            $seenE = (Ghoz @('+read', "--name=$($paneE.id)", '--lines=20')).Out
            Assert 'L17 nothing was typed into it' ($seenE -notmatch 'duplicate execution window')
            Ghoz @('+close', '--target=exec-e') | Out-Null
        } else { Assert 'L13 a marked window holding two terminals is open' $false }
        # Say so when the app itself is gone: every window assertion above then
        # measures its absence, and on 2026-09-23 that read as an L regression
        # when a concurrent harness's clean-slate reset had killed it (T1715).
        if ((Ghoz @('+list')).Code -ne 0) {
            "  NOTE the debug app stopped answering during section L - window failures here are " +
                "its absence, not the protocol; was another acceptance script running at the same time? (T401)"
        }
        Ghoz @('+close', '--target=exec-a') | Out-Null
        Ghoz @('+close', '--target=plain-c') | Out-Null
    }

    ""
    "N. a live Claude TUI is never sent a shell command (T241)"
    # The 2026-07-31 near-miss: the lock named a DEAD pid while a claude was
    # running in the pane, so the watchdog typed the resume shim's PATH into a
    # TUI. It became a chat message; send-keys reported 0; nothing re-entered.
    $paneN = New-TestWindow 'go-loop-tui'
    Assert 'N0 a stand-in loop pane is open' ($null -ne $paneN)
    if ($paneN) {
        $dead = Start-Sleeper; $sleepers += $dead
        Remove-Item $lock, $state -Force -ErrorAction SilentlyContinue
        Lock-Run @('acquire', '-PaneId', $paneN.id, '-ClaudePid', $dead.Id) | Out-Null
        Stop-Process -Id $dead.Id -Force -ErrorAction SilentlyContinue
        Start-Sleep -Milliseconds 600
        Assert 'N1 the lock now reads stale-dead' ((Lock-Run @('status', '-PaneId', $paneN.id)).Out -match '^stale-dead')

        # Positive control first: a pane genuinely at a shell prompt still gets
        # the shim, so N3 is not just "the watchdog stopped doing anything".
        $r = Dog-Run @('-DryRun', '-GhozttyExe', $Exe)
        Assert 'N2 a dead owner at a shell prompt still gets the shim' ($r.Out -match 'ACTION restart-in-pane')
        Assert 'N3 and the pane was classified as a shell' ($r.Out -match 'occupant=shell')

        # Now put a stand-in TUI in the pane and re-decide. It must keep the
        # bottom of the screen (a plain `echo` scrolls a shell prompt back
        # under it, which is the "claude exited" case, not this one), and it
        # must be quiet so the still-producing check does not veto the nudge.
        $fake = Join-Path $root 'fake-tui.cmd'
        @(
            '@echo off',
            'echo   bypass permissions on (shift+tab to cycle)',
            'ping -n 120 127.0.0.1 >nul'
        ) -join "`r`n" | Out-File -FilePath $fake -Encoding ascii
        $fk = New-LoopSendKeysText -Exe $Exe -Text $fake -Tag 'guard-faketui'
        Ghoz (@('+send-keys', "--target=$($paneN.id)") + $fk.Args + @('Enter')) | Out-Null
        if ($fk.File) { Remove-Item -LiteralPath $fk.File -ErrorAction SilentlyContinue }
        Start-Sleep -Seconds 3
        $r = Dog-Run @('-DryRun', '-GhozttyExe', $Exe, '-ProbeGapSeconds', 3)
        Assert 'N4 a live claude in the pane is nudged, not shim''d' ($r.Out -match 'ACTION nudge')
        Assert 'N5 and the watchdog says who it found' ($r.Out -match 'occupant=claude')
        Assert 'N6 the shim was never typed into it' ($r.Out -notmatch 'ACTION restart-in-pane')
        Ghoz @('+send-keys', "--target=$($paneN.id)", 'C-c') | Out-Null
        Ghoz @('+close', '--target=go-loop-tui') | Out-Null
    }

    ""
    "T. a path reaches a pane VERBATIM through --keys-file (T280)"
    # Sections M10-M13 pin the transport helper's contract; this pins the same
    # claim ON THE WIRE, because the helper being right about which argument to
    # build says nothing about what the pane actually receives.
    #
    # One plausible Windows path carrying every escape `+send-keys` processes in
    # a positional argument: \t (twice), \n, and a trailing backslash.
    $payload = 'C:\Users\tom\AppData\nook\text\go.cmd\'

    $paneT = New-TestWindow 'go-loop-keys'
    Assert 'T0 a stand-in pane is open' ($null -ne $paneT)
    if ($paneT) {
        $tk = New-LoopSendKeysText -Exe $Exe -Text $payload -Tag 'guard-wire'
        Ghoz (@('+send-keys', "--target=$($paneT.id)") + $tk.Args) | Out-Null
        if ($tk.File) { Remove-Item -LiteralPath $tk.File -ErrorAction SilentlyContinue }
        $seen = ''
        for ($i = 0; $i -lt 12; $i++) {
            Start-Sleep -Milliseconds 500
            $seen = (Ghoz @('+read', "--name=$($paneT.id)", '--lines=20')).Out
            if ($seen -match [regex]::Escape($payload)) { break }
        }
        # Nothing is submitted: the payload is only ever typed at the prompt, so
        # a mangled one cannot run whatever it happens to spell.
        Assert 'T1 the path arrives at the pane character for character' `
            ($seen -match [regex]::Escape($payload))
        Ghoz @('+close', '--target=go-loop-keys') | Out-Null
    }

    # The pre-T280 send, as the negative control. A payload that was never at
    # risk proves nothing, so the old transport must genuinely arrive broken -
    # its own window, because the mangled \n submits a line and there is no
    # reason to make T1 share a pane with that.
    $paneU = New-TestWindow 'go-loop-keys-raw'
    Assert 'T2 a second stand-in pane is open' ($null -ne $paneU)
    if ($paneU) {
        Ghoz @('+send-keys', "--target=$($paneU.id)", $payload) | Out-Null
        Start-Sleep -Seconds 2
        $rawSeen = (Ghoz @('+read', "--name=$($paneU.id)", '--lines=20')).Out
        Assert 'T3 the raw positional send does NOT deliver it intact' `
            ($rawSeen -notmatch [regex]::Escape($payload))
        Ghoz @('+close', '--target=go-loop-keys-raw') | Out-Null
    }
}

# --- M / O: pure, so they run even when no GUI came up --------------------
""
"O. adopt: a relaunched claude in the owning pane keeps the lock"
$adopter = Start-Sleeper; $sleepers += $adopter
Remove-Item $lock -Force -ErrorAction SilentlyContinue
Lock-Run @('acquire', '-PaneId', 'PANE-O', '-ClaudePid', $PID) | Out-Null
$r = Lock-Run @('adopt', '-PaneId', 'PANE-O', '-ClaudePid', $adopter.Id)
Assert 'O1 adopt succeeds for the owning pane' ($r.Code -eq 0 -and $r.Out -match '^ADOPTED')
$L = Read-LockFile
Assert 'O2 the lock now names the new pid' ([int]$L.claude_pid -eq $adopter.Id)
Assert 'O3 the pane is unchanged' ($L.pane_id -eq 'PANE-O')
Assert 'O4 the reason records the adoption' ($L.reason -eq 'adopted')
Assert 'O5 the lock reads healthy again' ((Lock-Run @('status', '-PaneId', 'PANE-O')).Out -match '^held')
$r = Lock-Run @('adopt', '-PaneId', 'PANE-STRANGER', '-ClaudePid', $adopter.Id)
Assert 'O6 adopt from another pane is refused' ($r.Code -eq 4 -and $r.Out -match '^NOTOWNER')
$r = Lock-Run @('adopt', '-PaneId', 'PANE-O', '-ClaudePid', 999999)
Assert 'O7 adopting a dead pid is refused' ($r.Code -eq 2 -and $r.Out -match 'not a live process')

# --- M. pane occupancy classifier (pure) ----------------------------------
""
"M. pane occupancy classifier"
Assert 'M1 a cmd prompt is a shell' ((Get-PaneOccupant -Tail "some output`r`nD:\git\ghoztty>") -eq 'shell')
Assert 'M2 a powershell prompt is a shell' ((Get-PaneOccupant -Tail "PS D:\git\ghoztty> ") -eq 'shell')
Assert 'M3 a git-bash prompt is a shell' ((Get-PaneOccupant -Tail "David@BOX MINGW64 /d/git`r`n$ ") -eq 'shell')
Assert 'M4 the Claude composer is claude' `
    ((Get-PaneOccupant -Tail "  bypass permissions on (shift+tab to cycle)") -eq 'claude')
Assert 'M5 an interrupt hint is claude' ((Get-PaneOccupant -Tail "Determining... (esc to interrupt)") -eq 'claude')
Assert 'M6 an empty pane is unknown' ((Get-PaneOccupant -Tail '') -eq 'unknown')
Assert 'M7 unrecognised output is unknown' ((Get-PaneOccupant -Tail "building...`r`nlink ok") -eq 'unknown')

# --- U. one identity implementation (T168) --------------------------------
""
"U. process identity has exactly one implementation"
# The lock decides who may WORK and the upgrade decides whether to RELAUNCH,
# both from the same fact: is the claude that owned this loop still the same
# live process? They used to answer it from separate copies of one resolver,
# which is the shape of the bug T138 fixed - a fix applied to one copy leaves
# the other making the opposite call. These arms go red if a copy comes back.
$lockSrc = Get-Content $lockScript -Raw
Assert 'U1 the lock dot-sources the shared helpers' ($lockSrc -match 'loop-session\.ps1')
Assert 'U2 the lock keeps no private pid resolver' (-not ($lockSrc -match 'function\s+Resolve-ClaudePid'))
Assert 'U3 the lock keeps no private process stamp' (-not ($lockSrc -match 'function\s+Get-ProcStamp'))

# ...and the convergence is not only textual. A junk $env:CLAUDE_PID must not
# take the lock down with it: the private copy cast it to [int] unguarded, which
# is a TERMINATING error under this script's ErrorActionPreference, so a stray
# value in the environment would have failed `status` outright instead of
# falling through to the ancestry walk. The shared resolver TryParses.
$savedClaudePid = $env:CLAUDE_PID
try {
    $env:CLAUDE_PID = 'not-a-pid'
    $r = Lock-Run @('status', '-NoPaneProbe')
} finally {
    if ($null -eq $savedClaudePid) { Remove-Item Env:\CLAUDE_PID -ErrorAction SilentlyContinue }
    else { $env:CLAUDE_PID = $savedClaudePid }
}
Assert 'U4 a non-numeric CLAUDE_PID does not fail the lock' `
    ($r.Code -eq 0 -and $r.Out -notmatch 'Cannot convert' -and $r.Out -match '^(FREE|held|stale)')

# --- R. a working turn is never nudged (T253, pure) ------------------------
""
"R. a long turn beats the staleness window by itself"
# The 2026-07-31 failure: 46 minutes of build + acceptance run + delivery with
# nobody refreshing the heartbeat, so the watchdog typed a prompt into a session
# that was working. The heartbeat is a checkpoint a model has to remember; the
# transcript is a pulse Claude Code emits on every message and tool result.
$rPane = 'PANE-R'
$rTrans = Join-Path $root 'session-R.jsonl'
'{"type":"user"}' | Out-File -FilePath $rTrans -Encoding utf8
$rProc = Start-Sleeper; $sleepers += $rProc
Remove-Item $lock, $state -Force -ErrorAction SilentlyContinue
$r = Lock-Run @('acquire', '-PaneId', $rPane, '-ClaudePid', $rProc.Id, '-TranscriptPath', $rTrans)
Assert 'R1 acquire records the session transcript' `
    ($r.Code -eq 0 -and (Read-LockFile).transcript -eq $rTrans)
Assert 'R2 and says which pulse it got' ($r.Out -match 'pulse=transcript')

# A turn that has been working for two hours without a checkpoint.
$L = Read-LockFile
$L.heartbeat = (Get-Date).AddMinutes(-120).ToString('o')
Write-LockFile $L
(Get-Item $rTrans).LastWriteTime = Get-Date

$r = Lock-Run @('status', '-PaneId', $rPane)
Assert 'R3 a moving transcript keeps a 2h-old heartbeat healthy' ($r.Out -match '^held')
Assert 'R4 and names the transcript as the signal' ($r.Out -match 'by=transcript')
$S = (Lock-Run @('status', '-PaneId', $rPane, '-Json')).Out | ConvertFrom-Json
Assert 'R5 the checkpoint age is still reported separately' ([double]$S.heartbeat_age_minutes -gt 100)
Assert 'R6 the pulse does not rewrite the turn or the pid' `
    ([int]$S.turn -eq 1 -and [int]$S.claude_pid -eq $rProc.Id)

# The watchdog must therefore do nothing at all - without even reaching the
# pane probe, which is what made this a false nudge rather than a near miss.
$r = Dog-Run @('-DryRun')
Assert 'R7 the watchdog leaves a working turn alone' ($r.Out -match 'ACTION none')
Assert 'R8 and logs it as healthy, by the transcript' ($r.Out -match 'healthy: .*by=transcript')

# A second session must not be able to take the lock either: "no sign of life"
# is one rule, and both readers ask the same question.
$r = Lock-Run @('acquire', '-PaneId', 'PANE-R-RIVAL')
Assert 'R9 a rival cannot take the lock from a working turn' ($r.Code -eq 3 -and $r.Out -match '^BUSY')

# Positive controls: the transcript rescues nothing once IT goes quiet, and a
# lock that never had one behaves exactly as it did before T253.
(Get-Item $rTrans).LastWriteTime = (Get-Date).AddMinutes(-180)
$r = Lock-Run @('status', '-PaneId', $rPane)
Assert 'R10 a transcript that stopped moving is stale again' ($r.Out -match '^stale-heartbeat')
Assert 'R11 and the signal falls back to the heartbeat' ($r.Out -match 'by=heartbeat')
$r = Dog-Run @('-DryRun')
Assert 'R12 and the watchdog re-enters, as it always did' ($r.Out -match 'ACTION (nudge|restart-in-pane|new-window)')

$L = Read-LockFile
$L.transcript = ''
Write-LockFile $L
$r = Lock-Run @('status', '-PaneId', $rPane)
Assert 'R13 a lock with no transcript at all is unchanged behaviour' `
    ($r.Out -match '^stale-heartbeat' -and $r.Out -match 'by=heartbeat')

# ...and it does not have to stay that way: a lock written before T253 gains the
# pulse at the next heartbeat, which also runs inside the session.
$r = Lock-Run @('heartbeat', '-PaneId', $rPane, '-TranscriptPath', $rTrans)
$L = Read-LockFile
Assert 'R14 heartbeat adopts the pulse for a lock that had none' `
    ($r.Code -eq 0 -and $L.transcript -eq $rTrans)
Assert 'R15 without disturbing the turn or the pid' `
    ([int]$L.turn -eq 1 -and [int]$L.claude_pid -eq $rProc.Id)
Remove-Item $lock, $state -Force -ErrorAction SilentlyContinue

# The nudge itself, when it does fire. Claude Code QUEUES text typed during a
# turn and delivers it at the end, so the prompt has to be one that cannot start
# a second task in a context that already holds one.
$dogAst = [System.Management.Automation.Language.Parser]::ParseFile($dogScript, [ref]$null, [ref]$null)
function Get-DogDefault($name) {
    $p = $dogAst.ParamBlock.Parameters | Where-Object { $_.Name.VariablePath.UserPath -eq $name }
    if (-not $p -or -not $p.DefaultValue) { return '' }
    return $p.DefaultValue.Extent.Text.Trim("'", '"')
}
$prompt = Get-DogDefault 'ResumePrompt'
Assert 'R16 the default nudge resets the context first' ($prompt -match '/reset-context read go\.md and go')
Assert 'R17 and does not lead with a slash (the command menu eats the first Enter)' `
    ($prompt -and -not $prompt.StartsWith('/'))
Assert 'R18 the still-producing backstop samples a screen, not five lines' `
    ([int](Get-DogDefault 'ProbeLines') -ge 40 -and [int](Get-DogDefault 'ProbeGapSeconds') -ge 15)
# The whole point of rule 1: claude output in the SCROLLBACK with a shell
# prompt at the bottom means claude exited. Shim it, do not nudge it.
Assert 'M8 claude output above a shell prompt is a shell' `
    ((Get-PaneOccupant -Tail "esc to interrupt`r`nbypass permissions on`r`nD:\git\ghoztty>") -eq 'shell')
# ...and a composer line must never read as a prompt just because it ends in
# '>' (the loose "ends with >" regex is the trap this anchored rule replaces).
Assert 'M9 the composer line is not a shell prompt' `
    ((Get-PaneOccupant -Tail "  bypass permissions on`r`n| > run: dir D:\git >") -eq 'claude')
# send-keys eats backslash escapes in a POSITIONAL argument, so a shim path
# under a user called "tom" would arrive with a TAB in it. T280 retired the
# hand-escaping: the path rides `--keys-file=`, whose bytes are written verbatim,
# and the escaper survives only inside the transport helper's degraded branch -
# an exe that predates the flag, where argv is the only thing left. These arms
# are the helper's contract; section T measures the same claim on the wire.
$mPath = 'C:\Users\tom\AppData\nook\text\go.cmd\'
$mKeys = New-LoopSendKeysText -Exe $Exe -Text $mPath -Tag 'guard-transport'
Assert 'M20 a path travels as a file, not as argv' `
    ($mKeys.Args.Count -eq 1 -and $mKeys.Args[0] -like '--keys-file=*' -and -not $mKeys.Degraded)
Assert 'M21 and the file holds the path VERBATIM - nothing doubled, nothing lost' `
    ($mKeys.File -and ([IO.File]::ReadAllText($mKeys.File) -ceq $mPath))
if ($mKeys.File) { Remove-Item -LiteralPath $mKeys.File -ErrorAction SilentlyContinue }

# The named case the escaper still exists for: an INSTALLED ghoztty older than
# T210. A stand-in whose `+send-keys --help` never says "keys-file" is what the
# watchdog met on day one (measured 2026-08-01 against +96fbe40c7), and there the
# doubling is still what makes the path arrive intact.
$oldExe = Join-Path $root 'old-ghoztty.cmd'
@('@echo off', 'echo Usage: ghoztty +send-keys --target=NAME [--enter] text...') -join "`r`n" |
    Out-File -FilePath $oldExe -Encoding ascii
$mOld = New-LoopSendKeysText -Exe $oldExe -Text $mPath -Tag 'guard-transport-old'
Assert 'M22 an exe without --keys-file degrades to argv, and says so' `
    ($mOld.Degraded -and -not $mOld.File -and $mOld.Args[0] -notlike '--keys-file=*')
Assert 'M23 and the degraded argv is escaped, so the path still survives' `
    ($mOld.Args[0] -ceq 'C:\\Users\\tom\\AppData\\nook\\text\\go.cmd\\')
# T440: a WORKING Claude Code scrolls every idle-composer marker off the screen.
# Measured on the box 2026-08-04, a pane with a live session mid-task came back
# 'unknown' - the answer that makes the watchdog type a shell command at it.
Assert 'M12 a busy session is claude' `
    ((Get-PaneOccupant -Tail "Kneading... (15m 9s - 47.1k tokens)") -eq 'claude')
# Chrome wording has drifted twice; the transcript glyphs have not. Built from
# code points because this file must stay ASCII.
$bullet = [string][char]0x25CF
$connector = [string][char]0x23BF
Assert 'M13 a transcript bullet is claude' `
    ((Get-PaneOccupant -Tail "$bullet Reading go.md") -eq 'claude')
Assert 'M14 a tool-result connector is claude' `
    ((Get-PaneOccupant -Tail "  $connector  Read 373 lines") -eq 'claude')
# ...and rule 1 still outranks all of it, which is what makes matching
# scrollback safe: a claude that EXITED leaves its glyphs AND a shell prompt.
Assert 'M15 glyphs above a shell prompt are still a shell' `
    ((Get-PaneOccupant -Tail "$bullet Reading go.md`r`n  $connector  Read 373 lines`r`nD:\git\ghoztty>") -eq 'shell')

# T244: the exact claude-in-this-pane walk. Pure - a fake Win32_Process
# snapshot drives Find-ClaudeDescendant directly.
function New-FakeProc([int]$ProcessId, [int]$ParentProcessId, [string]$Name, [string]$CommandLine) {
    [pscustomobject]@{
        ProcessId = $ProcessId; ParentProcessId = $ParentProcessId
        Name = $Name; CommandLine = $CommandLine
    }
}
$fakeTable = @(
    (New-FakeProc 100 1   'pwsh.exe'   'pwsh')                                          # the pane's shell
    (New-FakeProc 200 100 'claude.exe' 'claude --dangerously-skip-permissions')         # claude under it
    (New-FakeProc 300 200 'pwsh.exe'   'pwsh -NoProfile')                               # claude's tool shell
    (New-FakeProc 400 2   'claude.exe' 'claude')                                        # claude in ANOTHER pane
)
Assert 'M16 a live claude under the shell is found' `
    ((Find-ClaudeDescendant -ShellPid 100 -Procs $fakeTable) -eq 200)
Assert 'M17 a claude in another pane does not count' `
    ((Find-ClaudeDescendant -ShellPid 2 -Procs @((New-FakeProc 100 1 'pwsh.exe' 'pwsh'))) -eq 0)
# Chrome's native-messaging host is claude.exe too, but it is not a TUI in any
# pane - a browser launched FROM the pane must not classify the pane as claude.
$chromeTable = @(
    (New-FakeProc 100 1   'pwsh.exe'   'pwsh')
    (New-FakeProc 500 100 'chrome.exe' 'chrome')
    (New-FakeProc 501 500 'claude.exe' '"C:\Users\u\.local\bin\claude.exe" --chrome-native-host')
)
Assert 'M18 the chrome native host is not a pane claude' `
    ((Find-ClaudeDescendant -ShellPid 100 -Procs $chromeTable) -eq 0)
# Windows reuses pids, so a torn snapshot can hold a parent loop; the walk
# must terminate, not hang the watchdog.
$loopTable = @(
    (New-FakeProc 100 300 'pwsh.exe' 'pwsh')
    (New-FakeProc 300 100 'cmd.exe'  'cmd')
)
Assert 'M19 a pid loop in the snapshot terminates with no match' `
    ((Find-ClaudeDescendant -ShellPid 100 -Procs $loopTable) -eq 0)

# --- S. the submission gate (T562, pure) ----------------------------------
# `send-keys` exiting 0 means the bytes reached the pane, not that the session
# acted on them. On 2026-08-07 the loop sat all night at a composer holding an
# unsubmitted `read go.md and go` while every log in the chain said OK. The gate
# both the watchdog nudge and the upgrade's reuse path now run through decides
# from MOTION, and presses the submit again when a pane holding the prompt will
# not move. I/O is injected, so the decision is checkable without a pane.
""
"S. submission gate"
. (Join-Path $Repo 'scripts\loop-session.ps1')
$P562 = 'read go.md and go'
# A pane that answers on its own is submitted, and nothing extra is pressed.
$presses = 0
$feed = 0
$g = Wait-LoopSubmitted -Text $P562 -SettleSeconds 0 -WatchSeconds 3 `
    -Read { $script:feed++; "working... $script:feed" } -Submit { $script:presses++ }
Assert 'S1 a moving pane is submitted' ($g.Submitted)
Assert 'S2 and nothing extra was pressed' ($g.Attempts -eq 0 -and $presses -eq 0)

# The filed wedge: the prompt is on screen and the pane is frozen. Pressing the
# submit wakes it - which is the ONE thing the old code never did, because it
# read "on screen" as success.
$presses = 0
$woke = $false
$g = Wait-LoopSubmitted -Text $P562 -SettleSeconds 0 -WatchSeconds 2 `
    -Read { if ($script:woke) { "answering $script:presses" } else { "> $P562" } } `
    -Submit { $script:presses++; $script:woke = $true }
Assert 'S3 a frozen pane holding the prompt is submitted by the gate' ($g.Submitted)
Assert 'S4 with exactly one press' ($g.Attempts -eq 1 -and $presses -eq 1)
# The regression that broke every happy-path run while this was being built:
# the baseline must be FROZEN. Re-read it after the press and the pane's answer
# lands inside the new baseline, so the one-shot change is invisible and the
# gate reports a wedge over a pane it just woke up.
Assert 'S5 a ONE-SHOT change counts as motion (the baseline is frozen)' `
    ($g.Why -match 'after 1 extra submit')

# A pane that will not wake is a failure, and it says which failure it is.
$presses = 0
$g = Wait-LoopSubmitted -Text $P562 -SettleSeconds 0 -WatchSeconds 1 -MaxSubmits 2 `
    -Read { "> $P562" } -Submit { $script:presses++ }
Assert 'S6 an unrecoverable wedge is NOT reported as submitted' (-not $g.Submitted)
Assert 'S7 bounded: it presses MaxSubmits times and stops' ($presses -eq 2 -and $g.Attempts -eq 2)
Assert 'S8 and names the state a human can act on' ($g.Why -match 'TYPED BUT NOT SUBMITTED')

# Nothing on screen and nothing moving means nothing landed. Pressing Enter
# cannot submit a prompt that was never typed, and doing so would paper over
# the real failure - so this path presses nothing at all.
$presses = 0
$g = Wait-LoopSubmitted -Text $P562 -SettleSeconds 0 -WatchSeconds 1 `
    -Read { 'an empty pane' } -Submit { $script:presses++ }
Assert 'S9 an empty pane is a delivery failure, not a submit failure' `
    (-not $g.Submitted -and $g.Why -match 'nothing landed to submit')
Assert 'S10 and no Enter is spent on it' ($presses -eq 0)

# Both callers must actually be wired to it, or the gate is decoration.
$dogSrc = Get-Content $dogScript -Raw
Assert 'S11 the watchdog nudge runs through the gate' ($dogSrc -match 'Wait-LoopSubmitted')
Assert 'S12 and wipes the composer before typing over it' ($dogSrc -match "'C-u'")
$upSrc = Get-Content (Join-Path $Repo 'scripts\upgrade-ghoztty-windows.ps1') -Raw
Assert 'S13 the upgrade reuse path runs through the same gate' ($upSrc -match 'Wait-LoopSubmitted')

# --- S14-S20: a background shell falsifies MOTION, so the composer decides ---
# THE LIVE FAILURE (user, 2026-09-06). The loop left `floor-lane.ps1` streaming
# into its pane, so the pane repainted every second regardless of the composer.
# The gate read that as "the pane moved on its own", logged NUDGE SUBMITTED at
# 08:21:37, and the composer sat holding 'commit and push, then reset context'
# through the 08:26, 08:31 and 08:36 ticks - a 76-minute dead turn with the
# T1393 work uncommitted, cleared in the end by one human Enter. Motion is a
# proxy; the composer is the thing itself, so when a caller can read it, it wins.
$presses = 0
$tick = 0
$g = Wait-LoopSubmitted -Text $P562 -SettleSeconds 0 -WatchSeconds 2 -MaxSubmits 2 `
    -Read { $script:tick++; "lane output line $script:tick" } `
    -Composer { 'commit and push, then reset context' } `
    -Submit { $script:presses++ }
Assert 'S14 a noisy pane with a full composer is NOT reported as submitted' (-not $g.Submitted)
Assert 'S15 and it says the prompt was typed but not submitted' ($g.Why -match 'TYPED BUT NOT SUBMITTED')
Assert 'S16 and it actually spent its presses trying' ($presses -eq 2 -and $g.Attempts -eq 2)

# The same noisy pane, but a press empties the composer: that is a real submit,
# and it is found even though the pane was moving the whole time for other
# reasons.
$presses = 0
$g = Wait-LoopSubmitted -Text $P562 -SettleSeconds 0 -WatchSeconds 2 -MaxSubmits 2 `
    -Read { 'lane output, always changing' } `
    -Composer { if ($script:presses -ge 1) { '' } else { 'commit and push' } } `
    -Submit { $script:presses++ }
Assert 'S17 a composer that empties after a press is submitted' ($g.Submitted)
Assert 'S18 and it took exactly the one press' ($g.Attempts -eq 1 -and $presses -eq 1)
Assert 'S19 and it names the composer, not the pixels' ($g.Why -match 'composer emptied')

# A composer holding only whitespace is empty - the same normalization the
# stall verdict uses, so the watchdog cannot nudge a composer the gate called
# sent.
$presses = 0
$g = Wait-LoopSubmitted -Text $P562 -SettleSeconds 0 -WatchSeconds 1 `
    -Read { 'static' } -Composer { "  `r`n  " } -Submit { $script:presses++ }
Assert 'S20 a whitespace-only composer counts as empty' ($g.Submitted -and $presses -eq 0)

# Back-compat: a caller with no composer reader keeps the motion rule, because
# upgrade-ghoztty-windows.ps1 has no pane probe to hand it.
$g = Wait-LoopSubmitted -Text $P562 -SettleSeconds 0 -WatchSeconds 2 `
    -Read { "moving $(Get-Random)" } -Submit { }
Assert 'S21 without a composer reader the motion rule still applies' ($g.Submitted)

# And the watchdog must actually pass one, or every assertion above is theory.
Assert 'S22 the watchdog hands the gate a composer reader' ($dogSrc -match '-Composer\s*\{')

# --- P. the supervisor's own liveness is observable (T440) ----------------
# The watchdog died at 09:14 on 2026-08-03 and nothing noticed for thirteen
# hours, because the only evidence it was gone was a log that stopped. It now
# stamps a beacon on every tick - healthy ticks included - so "the supervisor is
# missing" is a state a reader can see.
""
"P. watchdog health beacon"
$pState = Join-Path $root 'go-loop.watchdog-beacon.json'
$pLog = Join-Path $root 'watchdog-beacon.log'
# A private mutex name, or the user's real watchdog refuses this one on sight.
$pMutex = "Global\GhozttyGoLoopWatchdogTest$PID"
# The all-closed task dir makes every tick decide 'none' immediately, so this
# daemon never reads a pane, opens a window, or types anything.
$dog = Start-Process powershell -PassThru -WindowStyle Hidden -ArgumentList @(
    '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $dogScript,
    '-Repo', $Repo, '-LockPath', $lock, '-StatePath', $pState,
    '-TaskDir', $emptyTaskDir, '-LogPath', $pLog, '-MutexName', $pMutex,
    '-StopPath', $stopFile, '-PollSeconds', '2', '-DryRun')
# Wait for a beacon from a completed TICK, not merely for a beacon. The daemon
# stamps `last_tick = 'start'` before its first tick on purpose - a supervisor
# that has just come up should be visibly alive - so a wait that broke on
# `tick_at` alone was racing the first tick, and P3 went red whenever the box
# was loaded enough for the read to win. Observed 2026-09-18; it is a defect in
# the wait, not in the beacon, so the fix belongs here.
$beacon = $null
foreach ($i in 1..40) {
    Start-Sleep -Milliseconds 500
    if (Test-Path $pState) {
        try { $beacon = Get-Content $pState -Raw | ConvertFrom-Json } catch { continue }
        if ($beacon.tick_at -and $beacon.last_tick -ne 'start') { break }
    }
}
Assert 'P1 a running watchdog stamps a beacon' ($null -ne $beacon -and $null -ne $beacon.tick_at)
Assert 'P2 the beacon names the live watchdog pid' ($beacon -and [int]$beacon.watchdog_pid -eq $dog.Id)
Assert 'P3 the beacon records the tick that ran' ($beacon -and $beacon.last_tick -eq 'none')
Assert 'P4 the beacon carries the poll interval' ($beacon -and [int]$beacon.poll_seconds -eq 2)
# It must keep beating while nothing happens - that is the whole point.
$firstTick = $beacon.tick_at
# Polled, not slept (T2497): a 2s poll interval is a floor, not a promise, and a
# loaded box can take longer than one fixed 4s nap to run the next tick.
$beacon2 = $null
[void](Wait-Cond {
    try { $script:beacon2 = Get-Content $pState -Raw -ErrorAction Stop | ConvertFrom-Json } catch { return $false }
    $script:beacon2 -and $script:beacon2.tick_at -ne $firstTick
})
Assert 'P5 the beacon advances on a quiet tick' ($beacon2 -and $beacon2.tick_at -ne $firstTick)
Stop-Process -Id $dog.Id -Force -ErrorAction SilentlyContinue
# Gone before -Status reads the file, so P9 measures what a dead watchdog leaves
# behind rather than racing the last write of a live one.
Wait-Process -Id $dog.Id -Timeout 30 -ErrorAction SilentlyContinue

# A -Once tick must NOT stamp it. The upgrade script's handoff runs -Once, and a
# process that exits two seconds later stamping its pid here would report the
# supervisor as dead moments after a handoff that worked.
$onceState = Join-Path $root 'go-loop.watchdog-once.json'
'{"last_action":"nudge","last_action_at":"2026-01-01T00:00:00.0000000+00:00"}' |
    Out-File -FilePath $onceState -Encoding utf8
$argsOnce = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $dogScript,
    '-Repo', $Repo, '-LockPath', $lock, '-StatePath', $onceState,
    '-TaskDir', $emptyTaskDir, '-LogPath', $pLog, '-StopPath', $stopFile, '-Once')
& powershell @argsOnce | Out-Null
$onceObj = Get-Content $onceState -Raw | ConvertFrom-Json
Assert 'P6 a -Once tick writes no beacon' ($null -eq $onceObj.tick_at)
Assert 'P7 a -Once tick leaves the action history alone' ($onceObj.last_action -eq 'nudge')

# -Status is the human-readable version of the same question.
$argsStatus = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $dogScript,
    '-Repo', $Repo, '-StatePath', $pState, '-Status')
$statusOut = (& powershell @argsStatus 2>&1 | ForEach-Object { $_.ToString() } | Out-String)
Assert 'P8 -Status reports liveness' ($statusOut -match 'running:')
Assert 'P9 -Status reports the last tick' ($statusOut -match 'last tick:\s+\d')
Assert 'P10 -Status reports both autostart hooks' `
    ($statusOut -match 'run entry:' -and $statusOut -match 'revive task:')

# The fix for "gone until the next logon": a repeating per-user task that
# re-launches the watchdog, which the single-instance mutex makes a no-op while
# it is alive. Read-only here - installing/uninstalling would touch the real
# supervisor this box is running.
$taskQuery = (& schtasks /query /tn 'GhozttyGoLoopWatchdog' /fo LIST /v 2>&1 |
    ForEach-Object { $_.ToString() } | Out-String)
Assert 'P11 the revive task is registered (run -Install if this fails)' ($LASTEXITCODE -eq 0)

# P12 follows the chain rather than grepping the /TR line for the script name
# (T1172/T1192). Since the launch went windowless the action is wscript.exe on a
# generated launcher, so "go-loop-watchdog.ps1 appears in the task" is no longer
# true of a correctly registered task - it was red for a day on exactly that.
# What must stay true is that the task ENDS UP running the watchdog, whichever
# host it goes through.
$realAction = $null
try { $realAction = @((Get-ScheduledTask -TaskName 'GhozttyGoLoopWatchdog' -ErrorAction Stop).Actions)[0] } catch { }
$realExec = if ($realAction) { [string]$realAction.Execute } else { '' }
$realArgs = if ($realAction) { [string]$realAction.Arguments } else { '' }
$launched = "$realExec $realArgs"
if ($realArgs -match '"([^"]+\.vbs)"') {
    $vbsPath = $Matches[1]
    if (Test-Path -LiteralPath $vbsPath) { $launched += "`n" + (Get-Content -LiteralPath $vbsPath -Raw) }
}
Assert 'P12 the revive task ends up launching the watchdog' ($launched -match 'go-loop-watchdog\.ps1')
# T1192: powershell.exe under an Interactive principal is handed a console
# before it can read -WindowStyle Hidden, and with Windows Terminal as the
# default terminal application that console is a real window that takes focus.
# wscript.exe is GUI-subsystem and is given none.
Assert 'P12b the revive task launches windowless, so a revival cannot steal focus' `
    ($realExec -match '(^|\\)wscript(\.exe)?$')

# The READ side of the same beacon: the dashboard's own rule, asserted by the
# dashboard's own code (a rule re-implemented here would drift from it).
$dash = Join-Path $Repo 'scripts\task-dashboard.js'
if (Get-Command node -ErrorAction SilentlyContinue) {
    $dashOut = (& node $dash --selftest 2>&1 | ForEach-Object { $_.ToString() } | Out-String)
    Assert 'P13 the dashboard reads the beacon correctly' ($LASTEXITCODE -eq 0 -and $dashOut -match 'ALL PASS')
    if ($dashOut -notmatch 'ALL PASS') { $dashOut.Trim() }
} else {
    "  SKIP P13 (node not on PATH)"
    $script:skipped++
}

# --- Q. the lock follows a relaunch, not a pid (T440) ---------------------
# The upgrade kills claude and relaunches it in the SAME pane; nothing updates
# the lock until that session reaches go.md step 0. For that whole window
# `status` said stale-dead about a session that was working, and the dashboard
# said "nothing running" (user, 2026-08-03).
""
"Q. status asks the pane when the recorded pid is dead"
# A stand-in ghoztty whose +read answers like a pane with Claude Code in it.
$fakeExe = Join-Path $root 'fake-ghoztty-claude.cmd'
@('@echo off', 'echo   bypass permissions on (shift+tab to cycle)', 'exit /b 0') -join "`r`n" |
    Out-File -FilePath $fakeExe -Encoding ascii
$fakeShell = Join-Path $root 'fake-ghoztty-shell.cmd'
@('@echo off', 'echo D:\git\ghoztty^>', 'exit /b 0') -join "`r`n" |
    Out-File -FilePath $fakeShell -Encoding ascii

Remove-Item $lock -Force -ErrorAction SilentlyContinue
Lock-Run @('acquire', '-PaneId', 'PANE-Q', '-ClaudePid', $PID) | Out-Null
# Kill the recorded owner by hand: a pid that never existed is as dead as one
# that exited, and does not require killing something real.
$L = Read-LockFile
$L.claude_pid = 999999
$L.claude_name = 'claude'
$L.claude_start = ''
Write-LockFile $L

$r = Lock-Run @('status', '-PaneId', 'PANE-Q', '-NoPaneProbe')
Assert 'Q1 without the probe a dead pid is still stale-dead' ($r.Out -match '^stale-dead')
$r = Lock-Run @('status', '-PaneId', 'PANE-Q', '-GhozttyExe', $fakeExe)
Assert 'Q2 a claude in the owning pane keeps the lock held' ($r.Out -match '^held')
Assert 'Q3 and says the pane is what answered' ($r.Out -match 'by=pane')
$r = Lock-Run @('status', '-PaneId', 'PANE-Q', '-GhozttyExe', $fakeShell)
Assert 'Q4 a shell prompt in the pane does not count as alive' ($r.Out -match '^stale-dead')
$r = Lock-Run @('status', '-PaneId', 'PANE-Q', '-GhozttyExe', (Join-Path $root 'no-such.exe'))
Assert 'Q5 an unreachable ghoztty never invents a live loop' ($r.Out -match '^stale-dead')
# The probe must not paper over a genuinely absent owner process either: with a
# LIVE recorded pid the fast path answers and the pane is never read.
$qAlive = Start-Sleeper; $sleepers += $qAlive
Lock-Run @('adopt', '-PaneId', 'PANE-Q', '-ClaudePid', $qAlive.Id) | Out-Null
$r = Lock-Run @('status', '-PaneId', 'PANE-Q', '-GhozttyExe', $fakeShell)
Assert 'Q6 a live recorded pid is held on its own evidence' ($r.Out -match '^held' -and $r.Out -match 'by=pid')

# acquire is deliberately NOT pane-aware: a probe that misreads must never be
# able to wedge the loop, so a dead recorded owner is still taken over.
$L = Read-LockFile
$L.claude_pid = 999999
Write-LockFile $L
$r = Lock-Run @('acquire', '-PaneId', 'PANE-Q-OTHER', '-ClaudePid', $PID)
Assert 'Q7 acquire still takes over a dead owner' ($r.Code -eq 0 -and $r.Out -match 'reason=dead-owner')

# --- S. stranded work at claim (T847) --------------------------------------
""
"S. stranded work: dirty-at-claim paths are snapshotted, gated by validate, ack-able"
# A fixture git repo whose dirtiness this section fully controls. The claim runs
# with -Repo pointed here, so its lock AND its snapshot land in this repo's own
# temp\ (ignored, like the real one) and the real repo's snapshot is never
# touched; the fixture task dir keeps the ack away from the real tracker.
$taskScript = Join-Path $Repo 'scripts\parity-tasks.ps1'
$sRepo = Join-Path $root 'stranded-repo'
$sTasks = Join-Path $root 'stranded-tasks'
New-Item -ItemType Directory -Force $sRepo, $sTasks | Out-Null
git -C $sRepo init -q 2>$null
[System.IO.File]::WriteAllText((Join-Path $sRepo '.gitignore'), "temp/`n", (New-Object System.Text.UTF8Encoding $false))
git -C $sRepo add .gitignore 2>$null
git -C $sRepo -c user.email='t@t' -c user.name='t' commit -q -m 'fixture' 2>$null
$sSnap = Join-Path (Join-Path $sRepo 'temp') 'go-loop.stranded.json'
$sTaskLines = @('---', 'id: T1', 'title: "fixture T1"', 'deps: []', 'status: "todo"',
    'commits: []', '---', '', '# T1 - fixture', '', '## Progress log', '')
[System.IO.File]::WriteAllText((Join-Path $sTasks 'T1.md'), ($sTaskLines -join "`n"), (New-Object System.Text.UTF8Encoding $false))

function SClaim([string]$paneId) {
    $out = & powershell -NoProfile -ExecutionPolicy Bypass -File $execScript claim `
        -Repo $sRepo -PaneId $paneId -GhozttyExe $Exe -NoClose 2>&1 |
            ForEach-Object { $_.ToString() } | Out-String
    return @{ Code = $LASTEXITCODE; Out = $out.Trim() }
}
# GHOZTTY_STRANDED_REPO is scoped to each call: a leaked value would point every
# later validate in this shell's children at the fixture.
function STask([string[]]$argList) {
    $env:GHOZTTY_STRANDED_REPO = $sRepo
    try {
        $out = & powershell -NoProfile -File $taskScript @argList -TaskDir $sTasks 2>&1 |
            ForEach-Object { $_.ToString() } | Out-String
        return @{ Code = $LASTEXITCODE; Out = $out.Trim() }
    } finally { Remove-Item Env:GHOZTTY_STRANDED_REPO -ErrorAction SilentlyContinue }
}

$paneS = New-TestWindow 'stranded-s'
if ($null -eq $paneS) {
    "  SKIP S (no pane for claim)"; $script:skipped++
} else {
    Set-Content -Path (Join-Path $sRepo 'orphan.txt') -Value 'left behind'
    $r = SClaim $paneS.id
    Assert 'S1 claim reports the dirty path as stranded' ($r.Code -eq 0 -and $r.Out -match 'STRANDED WORK: 1 path' -and $r.Out -match 'orphan\.txt')
    Assert 'S2 the snapshot exists in the fixture repo temp' (Test-Path $sSnap)

    $r = STask @('validate')
    Assert 'S3 validate fails while the stranded path stays dirty' ($r.Code -ne 0 -and $r.Out -match 'STRANDED WORK' -and $r.Out -match 'orphan\.txt')

    $r = STask @('ack-stranded', 'T1')
    Assert 'S4 ack-stranded hands the paths to an open task' ($r.Code -eq 0 -and $r.Out -match 'T1 now owns 1 stranded path')
    $r = STask @('validate')
    Assert 'S5 validate passes on an acknowledged snapshot' ($r.Code -eq 0 -and $r.Out -match 'STRANDED WORK ACKNOWLEDGED')

    # The ack must survive the next turn's re-claim - the owed task may not be
    # picked for days, and a re-claim that dropped it would re-redden validate.
    $r = SClaim $paneS.id
    Assert 'S6 a re-claim carries the ack forward' ((Get-Content $sSnap -Raw) -match '"ackTask":\s*"T1"')

    # A closed task cannot keep absorbing the gate.
    & powershell -NoProfile -File $taskScript set-status T1 -Status done -TaskDir $sTasks -NoNote 2>&1 | Out-Null
    $r = STask @('validate')
    Assert 'S7 the ack dies with the task: validate fails once T1 closes' ($r.Code -ne 0 -and $r.Out -match 'STRANDED WORK' -and $r.Out -notmatch 'ACKNOWLEDGED')

    # Resolving the tree resolves the gate, and the snapshot cleans itself up.
    Remove-Item (Join-Path $sRepo 'orphan.txt') -Force
    $r = STask @('validate')
    Assert 'S8 validate passes once the tree is clean' ($r.Code -eq 0 -and $r.Out -notmatch 'STRANDED WORK')
    Assert 'S9 the resolved snapshot deleted itself' (-not (Test-Path $sSnap))

    $r = SClaim $paneS.id
    Assert 'S10 a clean tree claims clean' ($r.Out -match 'tree clean at claim')

    # T1236: a due CI-evidence row (the MSI packaging row) is cleared BY THE
    # CLAIM from the build machine's answer - and only from a green run over
    # exactly these bytes. The run list comes from a file through the same
    # env var guard-due's stamp-ci reads, so the rules are the shipped ones.
    $msi = Join-Path $sRepo 'dist\windows-installer\build-msi.sh'
    New-Item -ItemType Directory -Force (Split-Path -Parent $msi) | Out-Null
    [System.IO.File]::WriteAllText($msi, "# fixture msi v1`n", (New-Object System.Text.UTF8Encoding $false))
    git -C $sRepo add -A 2>$null
    git -C $sRepo -c user.email='t@t' -c user.name='t' commit -q -m 'msi v1' 2>$null
    $msiSha1 = (git -C $sRepo rev-parse HEAD 2>$null | Out-String).Trim()
    [System.IO.File]::WriteAllText($msi, "# fixture msi v2`n", (New-Object System.Text.UTF8Encoding $false))
    git -C $sRepo add -A 2>$null
    git -C $sRepo -c user.email='t@t' -c user.name='t' commit -q -m 'msi v2' 2>$null
    $msiSha2 = (git -C $sRepo rev-parse HEAD 2>$null | Out-String).Trim()
    $sStamp = Join-Path $sRepo 'test\win32\release-artifacts-packaging.stamp.json'
    $sRuns = Join-Path $root 'stranded-runs.json'
    function Set-SRuns([string]$sha, [string]$job) {
        $runs = @([pscustomobject]@{ databaseId = 9; headSha = $sha; workflowName = 'Fork CI'
                status = 'completed'; conclusion = 'success'; url = 'https://example.invalid/9'
                jobs = @([pscustomobject]@{ name = 'windows-cross'; conclusion = $job }) })
        [System.IO.File]::WriteAllText($sRuns, (ConvertTo-Json -Depth 6 -InputObject $runs), (New-Object System.Text.UTF8Encoding $false))
    }
    $env:GHOZTTY_GUARD_CI_RUNS_JSON = $sRuns
    try {
        Set-SRuns $msiSha1 'success'
        $r = SClaim $paneS.id
        Assert 'S11 a green run over OTHER bytes: the claim stamps nothing and still exits 0' `
            ($r.Code -eq 0 -and $r.Out -match 'CI EVIDENCE REJECTED release-artifacts-packaging' -and -not (Test-Path $sStamp))
        Set-SRuns $msiSha2 'failure'
        $r = SClaim $paneS.id
        Assert 'S12 a red packaging job: the claim stamps nothing and still exits 0' `
            ($r.Code -eq 0 -and $r.Out -match "job 'windows-cross' concluded failure" -and -not (Test-Path $sStamp))
        Set-SRuns $msiSha2 'success'
        $r = SClaim $paneS.id
        Assert 'S13 a green run over exactly these bytes: the claim stamps the row' `
            ($r.Code -eq 0 -and $r.Out -match 'STAMPED FROM CI release-artifacts-packaging' -and (Test-Path $sStamp))
        $last = (git -C $sRepo log -1 --format='%s' --name-only 2>$null | Out-String)
        Assert 'S14 and commits the stamp, so it is never stranded work' `
            ($last -match 'cleared from CI at claim \(T1236\)' -and $last -match 'release-artifacts-packaging\.stamp\.json' -and
             $r.Out -notmatch 'STRANDED WORK')
        $r = SClaim $paneS.id
        Assert 'S15 a current row costs nothing next turn: no stamp-ci line at all' `
            ($r.Code -eq 0 -and $r.Out -notmatch 'CI EVIDENCE|STAMPED FROM CI|STAMP UNCHANGED|STAMP REFUSED')
    } finally { Remove-Item Env:GHOZTTY_GUARD_CI_RUNS_JSON -ErrorAction SilentlyContinue }
    Ghoz @('+close', "--target=$($paneS.id)") | Out-Null
}

# --- V. boot revival (T829) ------------------------------------------------
""
"V. boot revival: the sign-in gap is measured, recorded once per boot, and loud"
# Pure: the classifier is driven with known boot/logon times instead of
# rebooting the box, and the task arm registers a fixture-named task so the real
# supervisor's registration is never touched. The one arm that reads the REAL
# task is read-only, and is there because the shape on THIS box is the thing
# that has to be right - a fixture proving `install` can produce a good task
# says nothing about whether anyone ran it.
$bootScript = Join-Path $Repo 'scripts\go-loop-boot.ps1'
$bootLedger = Join-Path $root 'boots.jsonl'
$fixtureTask = 'GhozttyGoLoopBootGuardFixture'

function Boot-Run([string[]]$extra) {
    $argList = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $bootScript,
        '-Repo', $Repo, '-LedgerPath', $bootLedger) + $extra
    $out = (& powershell @argList 2>&1 | ForEach-Object { $_.ToString() } | Out-String)
    return @{ Code = $LASTEXITCODE; Out = $out.Trim() }
}
function Ledger-Rows { if (Test-Path $bootLedger) { @(Get-Content $bootLedger | Where-Object { $_.Trim() }) } else { @() } }

# A box that signed itself back in is the outcome this task wants, and it must
# read as a quiet success rather than an outage.
$r = Boot-Run @('record', '-BootTime', '2026-08-01T03:00:00', '-LogonTime', '2026-08-01T03:01:00')
Assert 'V1 an unattended sign-in records quietly' `
    ($r.Code -eq 0 -and $r.Out -match 'signed in by itself after 1m' -and $r.Out -notmatch 'BOOT OUTAGE')
# @(...) around the call, not just inside the function: a one-element array
# returned from a PowerShell function unrolls to the bare string, and [-1] on a
# string is its last CHARACTER - which matches nothing and reads as a real bug.
Assert 'V2 it lands in the ledger as unattended' (@(Ledger-Rows)[-1] -match '"unattended":true')

# The measured failure: 25 hours with no desktop. Loud, with the span and the
# one-time human fix in the same block.
$r = Boot-Run @('record', '-BootTime', '2026-08-02T03:00:00', '-LogonTime', '2026-08-03T04:09:00')
Assert 'V3 a reboot nobody signed in to is a loud BOOT OUTAGE' ($r.Out -match 'BOOT OUTAGE')
Assert 'V4 the outage names the measured span' ($r.Out -match '1d 1h 9m')
Assert 'V5 the outage names the fix a human can act on' ($r.Out -match 'Sign-in options')

# Once per boot, not once per turn: `claim` calls this every time.
$before = (Ledger-Rows).Count
$r = Boot-Run @('record', '-BootTime', '2026-08-02T03:00:00', '-LogonTime', '2026-08-03T04:09:00')
Assert 'V6 re-recording the same boot says nothing' ($r.Out -eq '')
Assert 'V7 re-recording the same boot adds no row' ((Ledger-Rows).Count -eq $before)

$r = Boot-Run @('record', '-BootTime', '2026-08-04T03:00:00', '-LogonTime', '2026-08-04T03:00:30')
Assert 'V8 a different boot is a new row' ((Ledger-Rows).Count -eq ($before + 1))

# T931: LastBootUpTime is now-minus-uptime, so clock corrections slide it by
# seconds. The live ledger held SEVEN rows for one reboot, each a fresh BOOT
# OUTAGE shout, and 15 real days of downtime read as 46. Same boot, drifted key:
$before = (Ledger-Rows).Count
$r = Boot-Run @('record', '-BootTime', '2026-08-02T03:00:04', '-LogonTime', '2026-08-03T04:09:00')
Assert 'V8a a drifted boot time is the same boot: silent' ($r.Out -eq '')
Assert 'V8b ...and adds no row' ((Ledger-Rows).Count -eq $before)
# Same boot again, but explorer restarted since, so the shell start moved too -
# the 2026-08-26 shape, which recorded an unattended boot as a six-day outage.
$r = Boot-Run @('record', '-BootTime', '2026-08-02T03:00:07', '-LogonTime', '2026-08-05T10:00:00')
Assert 'V8c a restarted shell on the same boot is not a new outage' ($r.Out -notmatch 'BOOT OUTAGE' -and (Ledger-Rows).Count -eq $before)
# ...and the negative control: the SAME record with the tolerance switched off
# is the old behaviour, a fresh shout. Also pins the span's rounding, which
# printed this one as "3d 6h 60m".
$negLedger = Join-Path $root 'boots-neg.jsonl'
& powershell -NoProfile -ExecutionPolicy Bypass -File $bootScript record -Repo $Repo -LedgerPath $negLedger `
    -BootTime '2026-08-02T03:00:00' -LogonTime '2026-08-03T04:09:00' *> $null
$neg = (& powershell -NoProfile -ExecutionPolicy Bypass -File $bootScript record -Repo $Repo -LedgerPath $negLedger `
    -BootTime '2026-08-02T03:00:04' -LogonTime '2026-08-05T10:00:00' -BootToleranceMinutes 0 2>&1 |
    ForEach-Object { $_.ToString() } | Out-String)
Assert 'V8d negative control: with no drift tolerance the same boot shouts again' ($neg -match 'BOOT OUTAGE')
Assert 'V8e a span never prints 60 minutes' ($neg -match '3d 7h 0m' -and $neg -notmatch '60m')
# A ledger that already HOLDS drift duplicates (every box that ran T829) must
# total each boot once: append one by hand, as the old key would have.
Add-Content -LiteralPath $bootLedger -Encoding utf8 -Value '{"boot":"2026-08-02T03:00:02","logon":"2026-08-03T04:09:00","signInMin":1509.0,"unattended":false}'

# `check`'s link-1 verdict comes from the ledger, never from the registry - the
# registry on this box reads "configured" (AutoLogonSID set to the user's own
# SID) while the box demonstrably does not sign itself in.
$r = Boot-Run @('check', '-Json', '-TaskName', $fixtureTask)
$j = $null
try { $j = ($r.Out | ConvertFrom-Json) } catch { }
Assert 'V9 check reads link 1 off the last recorded boot' ($null -ne $j -and $j.link1 -eq 'unattended')
Assert 'V10 check totals the downtime it has measured, each boot once' ($null -ne $j -and [math]::Round([double]$j.lost_minutes) -eq 1509)
Assert 'V10a a drift duplicate already in the ledger is not a boot' ($null -ne $j -and [int]$j.boots_recorded -eq 3 -and [int]$j.outages -eq 1)
Assert 'V10b check names the last outage for the dashboard (T931)' `
    ($null -ne $j -and $null -ne $j.last_outage -and [string]$j.last_outage.boot -eq '2026-08-02T03:00:00')
Assert 'V10c check carries the sign-in fix wording verbatim' ($null -ne $j -and (@($j.sign_in_fix) -join ' ') -match 'Sign-in options')
Assert 'V11 an unregistered revive task is BROKEN, not merely noted' `
    ($r.Code -eq 2 -and $null -ne $j -and @($j.broken).Count -gt 0)

# `install` owns the task SHAPE, and reads it back rather than trusting that
# Register-ScheduledTask did what it was told.
$r = Boot-Run @('install', '-TaskName', $fixtureTask, '-WatchdogScript', $dogScript)
Assert 'V12 install registers the revive task' ($r.Code -eq 0 -and $r.Out -match 'INSTALLED')
Assert 'V13 install verifies the shape it just wrote' `
    ($r.Out -match 'atLogon=True' -and $r.Out -match 'repeats=True' -and
     $r.Out -match 'batteryGate=False' -and $r.Out -match 'timeLimited=False')
# T1192, on the fixture rather than the live supervisor: the shape the INSTALLER
# writes, not the shape this box happens to be carrying. P12/P12b assert the
# real task; these assert that a fresh install produces it, which is the half
# that regressed - the live task was fixed by hand and the installer was not,
# so the next -Install would have put the focus-stealing console back.
$fixtureVbs = Join-Path (Split-Path -Parent $dogScript) `
    ("$([System.IO.Path]::GetFileNameWithoutExtension($dogScript))-launch.vbs")
Assert 'V13a install writes a launcher next to the watchdog it was given' (Test-Path -LiteralPath $fixtureVbs)
$fixtureVbsText = if (Test-Path -LiteralPath $fixtureVbs) { Get-Content -LiteralPath $fixtureVbs -Raw } else { '' }
Assert 'V13b the launcher points at THAT watchdog, not this box''s' `
    ($fixtureVbsText -match [regex]::Escape($dogScript))
Assert 'V13c the launcher gives it no console' ($fixtureVbsText -match '(?m),\s*0\s*,\s*False\s*$')
$fixtureAction = $null
try { $fixtureAction = @((Get-ScheduledTask -TaskName $fixtureTask -ErrorAction Stop).Actions)[0] } catch { }
Assert 'V13d install registers wscript.exe, not powershell.exe' `
    ($null -ne $fixtureAction -and ([string]$fixtureAction.Execute) -match '(^|\\)wscript(\.exe)?$')
Assert 'V13e install reads the launch shape back and says so' ($r.Out -match 'windowless=True')

$r = Boot-Run @('install', '-TaskName', $fixtureTask, '-WatchdogScript', $dogScript)
Assert 'V14 install is idempotent' ($r.Code -eq 0 -and $r.Out -match 'atLogon=True')
$r = Boot-Run @('check', '-Json', '-TaskName', $fixtureTask)
$j = $null
try { $j = ($r.Out | ConvertFrom-Json) } catch { }
# Scoped to the task: the fixture name has no HKCU Run entry and is not
# supposed to, so the whole `broken` list would never empty here.
Assert 'V15 check stops calling the task broken once it is installed' `
    ($null -ne $j -and @($j.broken | Where-Object { $_ -match 'revive task' }).Count -eq 0)
& powershell -NoProfile -Command "Unregister-ScheduledTask -TaskName '$fixtureTask' -Confirm:`$false -ErrorAction SilentlyContinue" *> $null

# Read-only, on the REAL supervisor task, for the same reason P11/P12 are: the
# flags that matter are the ones on this box. A laptop on battery would never
# revive, and the default 72-hour execution limit kills the watchdog the task
# itself started.
$realTask = $null
try { $realTask = Get-ScheduledTask -TaskName 'GhozttyGoLoopWatchdog' -ErrorAction Stop } catch { }
if ($null -eq $realTask) {
    "  SKIP V16-V18 (no GhozttyGoLoopWatchdog task; run go-loop-watchdog.ps1 -Install)"
    $script:skipped++
} else {
    $realLogon = @($realTask.Triggers | Where-Object { $_.CimClass.CimClassName -eq 'MSFT_TaskLogonTrigger' }).Count
    Assert 'V16 the real revive task fires at logon (run go-loop-boot.ps1 install if this fails)' ($realLogon -gt 0)
    Assert 'V17 the real revive task is not battery-gated' `
        (-not ([bool]$realTask.Settings.DisallowStartIfOnBatteries -or [bool]$realTask.Settings.StopIfGoingOnBatteries))
    Assert 'V18 the real revive task has no execution time limit' `
        (([string]$realTask.Settings.ExecutionTimeLimit) -in @('', 'PT0S'))
}

# One owner for the shape: the watchdog must delegate rather than register its
# own defaults again. Asserted on the source because running -Install for real
# would re-register the supervisor this box is relying on right now.
$dogSrc = Get-Content $dogScript -Raw
Assert 'V19 the watchdog delegates the task shape to go-loop-boot.ps1' `
    ($dogSrc -match 'go-loop-boot\.ps1' -and $dogSrc -notmatch 'schtasks\s+/create')

# --- W. shared-index commit guard (T948) -----------------------------------
""
"W. commit guard: one index, two sessions - the swallow is prevented, and caught"
# The 2026-08-17 shape, reproduced: session A stages its own paths, session B
# commits with -A in the gap, and git commits the INDEX - which holds both. Run
# against a fixture repo so the real one is never committed to; the guard script
# is pointed at it with -Repo, and `install` deliberately wires the fixture to
# the REAL scripts\githooks, because the hook under test is the shipped one.
$cgScript = Join-Path $Repo 'scripts\git-commit-guard.ps1'
$wRepo = Join-Path $root 'commit-guard-repo'
New-Item -ItemType Directory -Force $wRepo | Out-Null
git -C $wRepo init -q 2>$null
git -C $wRepo config user.email 't@t' 2>$null
git -C $wRepo config user.name 't' 2>$null
Set-Content -Path (Join-Path $wRepo 'base.txt') -Value 'base'
git -C $wRepo add base.txt 2>$null
git -C $wRepo commit -q -m 'fixture' 2>$null

function CG([string[]]$argList) {
    $out = & powershell -NoProfile -ExecutionPolicy Bypass -File $cgScript @argList -Repo $wRepo 2>&1 |
        ForEach-Object { $_.ToString() } | Out-String
    return @{ Code = $LASTEXITCODE; Out = $out.Trim() }
}
# A commit attempted the way the OTHER window attempts it: whatever is in the
# tree, no lock key, straight `git commit`.
function WCommit([string]$msg) {
    $out = & git -C $wRepo commit -m $msg 2>&1 | ForEach-Object { $_.ToString() } | Out-String
    return @{ Code = $LASTEXITCODE; Out = $out.Trim() }
}
function WHead { (& git -C $wRepo rev-parse HEAD 2>$null | Select-Object -First 1) }

$r = CG @('install')
Assert 'W1 install arms the hook via core.hooksPath' `
    ($r.Code -eq 0 -and (& git -C $wRepo config --local --get core.hooksPath) -match 'githooks')

# Session A holds while it stages; session B stages everything and commits.
CG @('hold', '-Key', 'AAA', '-Holder', 'session A') | Out-Null
Set-Content -Path (Join-Path $wRepo 'a-work.txt') -Value 'session A work, half written'
$headBefore = WHead
Set-Content -Path (Join-Path $wRepo 'b-work.txt') -Value 'session B work'
git -C $wRepo add -A 2>$null
$r = WCommit 'session B: a -A commit in the gap'
Assert 'W2 the -A commit from the second session is REFUSED' ($r.Code -ne 0 -and $r.Out -match 'COMMIT REFUSED')
Assert 'W3 the refusal names the holder and the remedy' ($r.Out -match 'session A' -and $r.Out -match 'git-commit-guard\.ps1 release')
Assert 'W4 nothing was committed: HEAD did not move' ((WHead) -eq $headBefore)

# The holder's own git carries the key and is never in its own way.
$env:GHOZTTY_COMMIT_LOCK_KEY = 'AAA'
$r = WCommit 'session A: my own commit'
Remove-Item Env:GHOZTTY_COMMIT_LOCK_KEY -ErrorAction SilentlyContinue
Assert 'W5 the holder itself commits normally' ($r.Code -eq 0 -and (WHead) -ne $headBefore)

# A second session cannot take a live hold, and cannot quietly overwrite it.
$r = CG @('hold', '-Key', 'BBB', '-Holder', 'session B')
Assert 'W6 a second hold is BUSY (exit 3)' ($r.Code -eq 3 -and $r.Out -match 'BUSY' -and $r.Out -match 'session A')
$r = CG @('status')
Assert 'W7 the lock still names the first holder' ($r.Out -match 'held' -and $r.Out -match 'session A')

# A crashed holder must never wedge the repo: past its ttl the hook clears the
# lock instead of obeying it.
CG @('release', '-Force') | Out-Null
CG @('hold', '-Key', 'CCC', '-TtlSeconds', '1') | Out-Null
Start-Sleep -Seconds 2
Set-Content -Path (Join-Path $wRepo 'after-stale.txt') -Value 'x'
git -C $wRepo add -A 2>$null
$r = WCommit 'after a stale hold'
Assert 'W8 a hold past its ttl is cleared, not obeyed' ($r.Code -eq 0)
$r = CG @('status')
Assert 'W9 and the stale lock file is gone' ($r.Out -match '^free')

# The commit path proves what it committed. A foreign path staged in the shared
# index is EXCLUDED by the pathspec and named out loud, rather than riding along.
Set-Content -Path (Join-Path $wRepo 'mine.txt') -Value 'mine'
Set-Content -Path (Join-Path $wRepo 'theirs.txt') -Value 'theirs'
git -C $wRepo add theirs.txt 2>$null
$r = CG @('commit', '-Paths', 'mine.txt', '-Message', 'only my own path')
$committed = @(& git -C $wRepo show --pretty=format: --name-only HEAD 2>$null | Where-Object { $_ })
Assert 'W10 commit reports exactly the requested paths' ($r.Code -eq 0 -and $r.Out -match 'COMMITTED')
Assert 'W11 the commit contains only the requested path' ($committed.Count -eq 1 -and $committed[0] -eq 'mine.txt')
Assert 'W12 the excluded foreign path is named, not silently dropped' ($r.Out -match 'theirs\.txt')

# And the detection arm, which is what a bypassed hook leaves: read a finished
# commit back and refuse to call it clean when it carries somebody else's work.
$r = CG @('verify', '-Paths', 'docs/nothing-like-this.md', '-Sha', 'HEAD')
Assert 'W13 verify catches a commit carrying foreign paths (exit 5)' ($r.Code -eq 5 -and $r.Out -match 'SWALLOWED WORK' -and $r.Out -match 'mine\.txt')
$r = CG @('verify', '-Paths', 'mine.txt', '-Sha', 'HEAD')
Assert 'W14 verify passes a commit that carries only its own paths' ($r.Code -eq 0 -and $r.Out -match 'CLEAN')

# The documented invocation is `-Paths 'a','b'`, and `powershell -File` hands
# that over as ONE string - it binds every argument as text and never splits an
# array. Caught the first real turn that used it: git rejected a single absurd
# pathspec. Both spellings must mean the same thing.
Set-Content -Path (Join-Path $wRepo 'two-a.txt') -Value 'a'
Set-Content -Path (Join-Path $wRepo 'two-b.txt') -Value 'b'
$r = CG @('commit', '-Paths', 'two-a.txt,two-b.txt', '-Message', 'a comma-separated pathspec')
$committed = @(& git -C $wRepo show --pretty=format: --name-only HEAD 2>$null | Where-Object { $_ })
Assert 'W16 a comma-separated -Paths is two paths, not one' `
    ($r.Code -eq 0 -and $committed.Count -eq 2 -and ($committed -contains 'two-a.txt') -and ($committed -contains 'two-b.txt'))

# git narrates on stderr while succeeding ("LF will be replaced by CRLF", push
# progress), and PowerShell 5.1 turns each such line into a terminating
# ErrorRecord under $ErrorActionPreference = 'Stop'. That killed the guard's
# first real commit with exit code 0 in hand, so the fixture is made to produce
# exactly that warning: a CRLF file under autocrlf, staged through the guard.
git -C $wRepo config core.autocrlf true 2>$null
[System.IO.File]::WriteAllText((Join-Path $wRepo 'crlf.txt'), "one`r`ntwo`r`n")
$r = CG @('commit', '-Paths', 'crlf.txt', '-Message', 'a file that makes git warn')
Assert 'W17 a git warning on stderr is not a failure' ($r.Code -eq 0 -and $r.Out -match 'COMMITTED')
git -C $wRepo config --unset core.autocrlf 2>$null

# T2073: a staged exec bit on a NEW file. core.filemode is false on Windows, so
# `update-index --chmod=+x` is the only way to record one, and a pathspec commit
# builds its tree from the working tree and ignores the index's mode: 651ab1bde
# shipped a +x script as 100644 under "all requested". The control proves the
# fixture really has the defect - a bare pathspec commit drops the bit.
function WTreeMode([string]$p) {
    $l = (& git -C $wRepo ls-tree HEAD -- $p 2>$null | Select-Object -First 1)
    if ($l) { ($l -split ' ')[0] } else { '' }
}
Set-Content -Path (Join-Path $wRepo 'ctl-exec.sh') -Value 'echo control'
git -C $wRepo add ctl-exec.sh 2>$null
git -C $wRepo update-index --chmod=+x ctl-exec.sh 2>$null
& git -C $wRepo commit -q -m 'control: a bare pathspec commit' -- ctl-exec.sh 2>$null | Out-Null
Assert 'W17f control: a bare pathspec commit records a staged +x new file as 100644 (the T2073 loss)' `
    ((WTreeMode 'ctl-exec.sh') -eq '100644')
git -C $wRepo update-index --chmod=-x ctl-exec.sh 2>$null   # leave no staged mode behind

Set-Content -Path (Join-Path $wRepo 'new-exec.sh') -Value 'echo hi'
Set-Content -Path (Join-Path $wRepo 'beside-exec.txt') -Value 'plain'
git -C $wRepo add new-exec.sh 2>$null
git -C $wRepo update-index --chmod=+x new-exec.sh 2>$null
$r = CG @('commit', '-Paths', 'new-exec.sh,beside-exec.txt', '-Message', 'a new executable script')
$committed = @(& git -C $wRepo show --pretty=format: --name-only HEAD 2>$null | Where-Object { $_ })
Assert 'W17g the guard carries a staged +x on a new file: HEAD holds 100755, and says it carried it' `
    ($r.Code -eq 0 -and $r.Out -match 'COMMITTED' -and (WTreeMode 'new-exec.sh') -eq '100755' -and
     $r.Out -match 'carried the staged mode of new-exec\.sh')
Assert 'W17h the carried commit is still exactly the requested paths, the plain file still 100644' `
    ($committed.Count -eq 2 -and ($committed -contains 'new-exec.sh') -and ($committed -contains 'beside-exec.txt') -and
     (WTreeMode 'beside-exec.txt') -eq '100644')
# Scoped to the committed paths: W10's foreign theirs.txt is still staged here.
$staleMode = @(& git -C $wRepo diff --cached --name-only -- new-exec.sh beside-exec.txt 2>$null | Where-Object { $_ })
Assert 'W17i and no staged mode is left behind to block the next pull --rebase' ($staleMode.Count -eq 0)

# A change that is ONLY a mode leaves a pathspec commit nothing to commit; the
# failure must name the mode and the way that works, not just "nothing to commit".
git -C $wRepo update-index --chmod=+x beside-exec.txt 2>$null
$headBefore = WHead
$r = CG @('commit', '-Paths', 'beside-exec.txt', '-Message', 'mode only')
Assert 'W17j a mode-only change fails naming MODE-ONLY CHANGE and the hold recipe (HEAD unmoved)' `
    ($r.Code -eq 6 -and $r.Out -match 'MODE-ONLY CHANGE' -and $r.Out -match 'beside-exec\.txt: HEAD 100644, index 100755' -and
     $r.Out -match 'hold' -and (WHead) -eq $headBefore)
git -C $wRepo update-index --chmod=-x beside-exec.txt 2>$null

# A git that died mid-write leaves an empty index.lock that wedges every commit
# after it (lane b 2026-11-01 15:09, lane a 2026-11-02 01:51). An old empty lock
# with no git from its time still running is debris and is cleared; a lock
# written seconds ago may belong to a git that is running right now and is left.
$wIndexLock = Join-Path $wRepo '.git\index.lock'
[System.IO.File]::WriteAllBytes($wIndexLock, [byte[]]@())
(Get-Item -LiteralPath $wIndexLock).LastWriteTime = (Get-Date).AddMinutes(-5)
Set-Content -Path (Join-Path $wRepo 'after-dead-git.txt') -Value 'x'
$r = CG @('commit', '-Paths', 'after-dead-git.txt', '-Message', 'after a git died holding the index')
Assert 'W17b an old empty index.lock with no git alive is cleared and the commit lands' `
    ($r.Code -eq 0 -and $r.Out -match 'cleared a stale index\.lock' -and $r.Out -match 'COMMITTED' -and -not (Test-Path -LiteralPath $wIndexLock))
[System.IO.File]::WriteAllBytes($wIndexLock, [byte[]]@())
Set-Content -Path (Join-Path $wRepo 'fresh-lock.txt') -Value 'x'
$headBefore = WHead
$r = CG @('commit', '-Paths', 'fresh-lock.txt', '-Message', 'beside a lock written just now')
Assert 'W17c a freshly written index.lock is left alone (the commit fails, HEAD stays)' `
    ($r.Code -ne 0 -and (Test-Path -LiteralPath $wIndexLock) -and (WHead) -eq $headBefore)
# T1412: the refusal says WHY it kept the lock, with its age, instead of
# passing git's "remove the file manually" advice through bare.
Assert 'W17c2 the refusal names the lock age and why it was kept' `
    ($r.Out -match 'index\.lock: 0 bytes, written .*\(\d+s ago\) - younger than \d+s')
Remove-Item -LiteralPath $wIndexLock -Force -ErrorAction SilentlyContinue

# A lock that a git which is STILL RUNNING may own is never debris, however old
# it is: that git started before the lock was written. `cat-file --batch` waits
# on stdin, so it stays alive for as long as this test keeps the pipe open.
$psi = New-Object System.Diagnostics.ProcessStartInfo
$psi.FileName = 'git'
$psi.Arguments = "-C `"$wRepo`" cat-file --batch"
$psi.UseShellExecute = $false
$psi.RedirectStandardInput = $true
$psi.RedirectStandardOutput = $true
$psi.CreateNoWindow = $true
$liveGit = [System.Diagnostics.Process]::Start($psi)
Start-Sleep -Milliseconds 500
[System.IO.File]::WriteAllBytes($wIndexLock, [byte[]]@())
Start-Sleep -Seconds 11   # past the guard's 10s floor, so only the live git keeps it
Set-Content -Path (Join-Path $wRepo 'live-git-lock.txt') -Value 'x'
$headBefore = WHead
$r = CG @('commit', '-Paths', 'live-git-lock.txt', '-Message', 'beside a lock a running git may own')
Assert 'W17d an old empty index.lock whose git is still running is left alone and named' `
    ($r.Code -ne 0 -and (Test-Path -LiteralPath $wIndexLock) -and (WHead) -eq $headBefore -and
     $r.Out -match 'a git that started before it is still running \(pid \d+ started')
$liveGit.StandardInput.Close()
if (-not $liveGit.WaitForExit(5000)) { $liveGit.Kill() }
Remove-Item -LiteralPath $wIndexLock -Force -ErrorAction SilentlyContinue
# Negative control for W17d: the same lock with that git gone is cleared.
[System.IO.File]::WriteAllBytes($wIndexLock, [byte[]]@())
(Get-Item -LiteralPath $wIndexLock).LastWriteTime = (Get-Date).AddMinutes(-5)
$r = CG @('commit', '-Paths', 'live-git-lock.txt', '-Message', 'after the running git exited')
Assert 'W17e the same old lock is cleared once no git from its time is running' `
    ($r.Code -eq 0 -and $r.Out -match 'cleared a stale index\.lock' -and -not (Test-Path -LiteralPath $wIndexLock))

# -Push is the shape go.md step 6 uses, and it was unexercised until it failed
# on a real turn: `$push = ...` inside the script assigned a hashtable to the
# [switch]$Push PARAMETER (PowerShell variable names are case-insensitive) and
# died in parameter binding before the verb ran. A bare repo makes the whole
# path real without a network.
$wBare = Join-Path $root 'commit-guard-remote.git'
git init -q --bare $wBare 2>$null
git -C $wRepo remote add origin $wBare 2>$null
git -C $wRepo push -q -u origin HEAD 2>$null
Set-Content -Path (Join-Path $wRepo 'pushed.txt') -Value 'pushed'
$r = CG @('commit', '-Push', '-Paths', 'pushed.txt', '-Message', 'a commit that pushes')
$remoteHead = (& git -C $wBare rev-parse HEAD 2>$null | Select-Object -First 1)
Assert 'W18 -Push commits and pushes' `
    ($r.Code -eq 0 -and $r.Out -match 'PUSHED' -and $remoteHead -eq (WHead))

# --- T1057: the push is not optional -------------------------------------
# `-Push` was an opt-in switch and a plain `git commit` bypassed the guard
# entirely, so "push immediately after every commit" (go.md step 4) was
# honour-system - and the user had to state it twice, two weeks apart. These
# arms score the mechanical version: commit pushes on its own, opting out is
# explicit and says why, and the state "HEAD is ahead of origin" is something
# the turn boundary can SEE.
Set-Content -Path (Join-Path $wRepo 'default-push.txt') -Value 'no -Push flag anywhere'
$r = CG @('commit', '-Paths', 'default-push.txt', '-Message', 'a commit with no push flag')
$remoteHead = (& git -C $wBare rev-parse HEAD 2>$null | Select-Object -First 1)
Assert 'W19 commit pushes by default - no flag needed' `
    ($r.Code -eq 0 -and $r.Out -match 'PUSHED' -and $remoteHead -eq (WHead))
$r = CG @('unpushed')
Assert 'W20 unpushed is clean right after a pushing commit' ($r.Code -eq 0 -and $r.Out -match 'push clean')

# Opting out is a decision, and a decision leaves a record.
Set-Content -Path (Join-Path $wRepo 'held-back.txt') -Value 'deliberately local'
$r = CG @('commit', '-NoPush', '-Reason', 'testing the opt-out', '-Paths', 'held-back.txt', '-Message', 'a commit held back')
Assert 'W21 -NoPush skips the push and prints the reason' `
    ($r.Code -eq 0 -and $r.Out -match 'PUSH SKIPPED \(-NoPush\)' -and $r.Out -match 'testing the opt-out')
Assert 'W22 the held-back commit really did not reach the remote' `
    ((& git -C $wBare rev-parse HEAD 2>$null | Select-Object -First 1) -ne (WHead))

# Teeth: the planted unpushed commit is CAUGHT, with a non-zero exit, and it is
# named rather than merely counted.
$r = CG @('unpushed')
Assert 'W23 unpushed catches the local-only commit (exit 7)' `
    ($r.Code -eq 7 -and $r.Out -match 'UNPUSHED WORK: 1 commit' -and $r.Out -match 'a commit held back')
$r = CG @('unpushed', '-Json')
Assert 'W24 the json answer says the same thing' ($r.Code -eq 7 -and $r.Out -match '"count":\s*1' -and $r.Out -match '"clean":\s*false')

# And the remedy the message names actually resolves it.
$r = CG @('push')
Assert 'W25 push ships the backlog' ($r.Code -eq 0 -and $r.Out -match 'PUSHED 1 commit')
$r = CG @('unpushed')
Assert 'W26 and unpushed goes clean again' ($r.Code -eq 0 -and $r.Out -match 'push clean')

# T1551: a WILDCARD pathspec. `git add` expands it, and the read-back used to
# compare the commit against the literal pattern - so closing T711 committed 19
# stamp files and was then refused as T948 (exit 5) with the commit already
# made. Every expansion is a requested file, so it commits AND pushes.
$wStamps = Join-Path $wRepo 'stamps'
New-Item -ItemType Directory -Force (Join-Path $wStamps 'deep') | Out-Null
Set-Content -Path (Join-Path $wStamps 'one.stamp.json') -Value '1'
Set-Content -Path (Join-Path $wStamps 'two.stamp.json') -Value '2'
Set-Content -Path (Join-Path $wStamps 'deep\three.stamp.json') -Value '3'
$headBefore = WHead
$r = CG @('commit', '-Paths', 'stamps/*.stamp.json', '-Message', 'stamps by wildcard')
$committed = @(& git -C $wRepo show --pretty=format: --name-only HEAD 2>$null | Where-Object { $_ })
$remoteHead = (& git -C $wBare rev-parse HEAD 2>$null | Select-Object -First 1)
Assert 'W26a a wildcard pathspec whose every expansion was requested commits and pushes (no T948 refusal)' `
    ($r.Code -eq 0 -and $r.Out -match 'COMMITTED' -and $r.Out -notmatch 'SWALLOWED WORK' -and
     $r.Out -match 'PUSHED' -and $remoteHead -eq (WHead) -and (WHead) -ne $headBefore)
Assert 'W26b the wildcard expanded as git expands it (3 files, * crossing into deep/)' `
    ($committed.Count -eq 3 -and ($committed -contains 'stamps/deep/three.stamp.json'))
$r = CG @('verify', '-Paths', 'stamps/*.stamp.json', '-Sha', 'HEAD')
Assert 'W26c verify reads the same wildcard back as CLEAN' ($r.Code -eq 0 -and $r.Out -match 'CLEAN')

# Negative control: the wildcard must not blunt the guard. The commit holds
# stamps/ files AND a path the pattern does not reach; verify must still call
# the stranger foreign, and only the stranger.
Set-Content -Path (Join-Path $wStamps 'four.stamp.json') -Value '4'
Set-Content -Path (Join-Path $wRepo 'stranger.txt') -Value 'not a stamp'
$r = CG @('commit', '-Paths', 'stamps/four.stamp.json,stranger.txt', '-Message', 'a stamp and a stranger')
$r = CG @('verify', '-Paths', 'stamps/*.stamp.json', '-Sha', 'HEAD')
Assert 'W26d control: a path outside the wildcard is still SWALLOWED WORK (exit 5), and named alone' `
    ($r.Code -eq 5 -and $r.Out -match 'SWALLOWED WORK: HEAD contains 1 foreign' -and $r.Out -match 'stranger\.txt' -and $r.Out -notmatch 'four\.stamp')
$r = CG @('verify', '-Paths', 'stamps/*.txt', '-Sha', 'HEAD~1')
Assert 'W26e control: a wildcard that misses every committed name is not a free pass (all 3 foreign)' `
    ($r.Code -eq 5 -and $r.Out -match 'contains 3 foreign')

# A rejected push is the one recoverable failure, and go.md step 4 says how:
# pull with rebase, push again. Reported-and-left is what leaves work here.
$pBare = Join-Path $root 'reject-remote.git'
$pRepo = Join-Path $root 'reject-mine'
$pOther = Join-Path $root 'reject-theirs'
git init -q --bare $pBare 2>$null
git clone -q $pBare $pRepo 2>$null
git -C $pRepo config user.email 't@t' 2>$null; git -C $pRepo config user.name 't' 2>$null
Set-Content -Path (Join-Path $pRepo 'seed.txt') -Value 'seed'
git -C $pRepo add seed.txt 2>$null
git -C $pRepo -c core.hooksPath= commit -q -m 'seed' 2>$null
git -C $pRepo push -q -u origin HEAD 2>$null
git clone -q $pBare $pOther 2>$null
git -C $pOther config user.email 't@t' 2>$null; git -C $pOther config user.name 't' 2>$null
Set-Content -Path (Join-Path $pOther 'theirs-first.txt') -Value 'landed first'
git -C $pOther add theirs-first.txt 2>$null
git -C $pOther -c core.hooksPath= commit -q -m 'the other seat got there first' 2>$null
git -C $pOther push -q origin HEAD 2>$null

Set-Content -Path (Join-Path $pRepo 'mine-second.txt') -Value 'mine'
$r = & powershell -NoProfile -ExecutionPolicy Bypass -File $cgScript commit `
    -Repo $pRepo -Paths 'mine-second.txt' -Message 'mine, onto a branch that moved' 2>&1 |
    ForEach-Object { $_.ToString() } | Out-String
$pCode = $LASTEXITCODE
$pRemote = (& git -C $pBare rev-parse HEAD 2>$null | Select-Object -First 1)
$pLocal = (& git -C $pRepo rev-parse HEAD 2>$null | Select-Object -First 1)
Assert 'W27 a rejected push is rebased and pushed, not reported and left' `
    ($pCode -eq 0 -and $r -match 'push rejected' -and $r -match 'PUSHED' -and $pRemote -eq $pLocal)
$pLog = @(& git -C $pRepo log --oneline 2>$null | Where-Object { $_ })
Assert 'W28 the other seat''s commit survived the rebase' `
    (@($pLog | Where-Object { $_ -match 'the other seat got there first' }).Count -gt 0)

# T1986: loop lane B works in its own worktree on a LOCAL branch (lane-b) that
# tracks the shared trunk, because git will not check one branch out twice. A
# bare `git push` refuses that under push.default=simple, so before the fix every
# lane B commit stayed on the box. The guard now pushes HEAD to the upstream it
# tracks by name.
$lRepo = Join-Path $root 'lane-b-repo'
git clone -q $pBare $lRepo 2>$null
git -C $lRepo config user.email 't@t' 2>$null; git -C $lRepo config user.name 't' 2>$null
$lTrunk = (& git -C $lRepo symbolic-ref --short refs/remotes/origin/HEAD 2>$null | Select-Object -First 1)
if (-not $lTrunk) { $lTrunk = 'origin/' + (& git -C $pRepo symbolic-ref --short HEAD 2>$null | Select-Object -First 1) }
git -C $lRepo checkout -q -b lane-b --track $lTrunk 2>$null
$lTrunkBranch = $lTrunk -replace '^origin/', ''
# Negative control: the old bare push really is refused on this shape, so the
# arm below is measuring the fix and not a git that happens to allow it.
Set-Content -Path (Join-Path $lRepo 'bare-push.txt') -Value 'bare'
git -C $lRepo add bare-push.txt 2>$null
git -C $lRepo -c core.hooksPath= commit -q -m 'bare push control' 2>$null
$eapL = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
$bareOut = (& git -C $lRepo -c push.default=simple push 2>&1 | ForEach-Object { $_.ToString() } | Out-String)
$bareCode = $LASTEXITCODE
$ErrorActionPreference = $eapL
Assert 'W28c control: a bare push from a renamed tracking branch is refused' `
    ($bareCode -ne 0 -and $bareOut -match 'does not match|upstream branch')
Set-Content -Path (Join-Path $lRepo 'lane-b.txt') -Value 'from lane b'
$r = & powershell -NoProfile -ExecutionPolicy Bypass -File $cgScript commit `
    -Repo $lRepo -Paths 'lane-b.txt' -Message 'a lane b commit' 2>&1 |
    ForEach-Object { $_.ToString() } | Out-String
$lCode = $LASTEXITCODE
$lRemote = (& git -C $pBare rev-parse "refs/heads/$lTrunkBranch" 2>$null | Select-Object -First 1)
$lLocal = (& git -C $lRepo rev-parse HEAD 2>$null | Select-Object -First 1)
Assert 'W28d a commit on a renamed tracking branch pushes to the trunk it tracks' `
    ($lCode -eq 0 -and $r -match 'PUSHED' -and $lRemote -eq $lLocal)
Assert 'W28e and no lane-b branch was created on the remote' `
    (-not (& git -C $pBare rev-parse --verify --quiet refs/heads/lane-b 2>$null))
# The rejected-push path uses the same destination: lane A moves the trunk, lane
# B's push is rejected, rebased, and lands on the trunk.
Set-Content -Path (Join-Path $pOther 'lane-a-moved.txt') -Value 'lane a'
git -C $pOther pull -q --rebase 2>$null
git -C $pOther add lane-a-moved.txt 2>$null
git -C $pOther -c core.hooksPath= commit -q -m 'lane a moved the trunk' 2>$null
git -C $pOther push -q origin HEAD 2>$null
Set-Content -Path (Join-Path $lRepo 'lane-b-2.txt') -Value 'lane b again'
$r = & powershell -NoProfile -ExecutionPolicy Bypass -File $cgScript commit `
    -Repo $lRepo -Paths 'lane-b-2.txt' -Message 'lane b onto a moved trunk' 2>&1 |
    ForEach-Object { $_.ToString() } | Out-String
$lCode = $LASTEXITCODE
$lRemote = (& git -C $pBare rev-parse "refs/heads/$lTrunkBranch" 2>$null | Select-Object -First 1)
$lLocal = (& git -C $lRepo rev-parse HEAD 2>$null | Select-Object -First 1)
Assert 'W28f a rejected lane b push is rebased onto the trunk and pushed there' `
    ($lCode -eq 0 -and $r -match 'push rejected' -and $r -match 'PUSHED' -and $lRemote -eq $lLocal)
Assert 'W28f2 control: a linear rejected push still takes the rebase path' `
    ($r -match 'pulling with rebase' -and $r -notmatch 'MERGE')
$w3Old = if ($r -match 'COMMITTED ([0-9a-f]+)') { $Matches[1] } else { 'none' }
$w3New = (& git -C $lRepo rev-parse --short HEAD 2>$null | Select-Object -First 1)
Assert 'W28rw1 the rebase names the commit''s own rewrite, and only that one' `
    ($r -match ('REWROTE ' + [regex]::Escape($w3Old) + ' -> ' + [regex]::Escape($w3New) + ' ') -and @([regex]::Matches($r, 'REWROTE ')).Count -eq 1)

# T3128: the T3002 shape. A commit's push is rejected and its rebase refused
# (a dirty tracked file), so it stays local under the sha COMMITTED printed -
# the one a turn records with set-status -Commit. The NEXT commit's push
# rebases it to a new sha, and the guard must name that rewrite. Since T3349 a
# dirty file blocks only when the pulled range changes it too, so lane a's
# commit touches lane-b.txt as well.
Set-Content -Path (Join-Path $pOther 'lane-a-again.txt') -Value 'lane a again'
git -C $pOther pull -q --rebase 2>$null
Set-Content -Path (Join-Path $pOther 'lane-b.txt') -Value 'lane a rewrote lane b''s file'
git -C $pOther add lane-a-again.txt lane-b.txt 2>$null
git -C $pOther -c core.hooksPath= commit -q -m 'lane a moved the trunk again' 2>$null
git -C $pOther push -q origin HEAD 2>$null
Set-Content -Path (Join-Path $lRepo 'lane-b.txt') -Value 'a dirty tracked edit that blocks the rebase'
Set-Content -Path (Join-Path $lRepo 'fix-a.txt') -Value 'the fix'
$r = & powershell -NoProfile -ExecutionPolicy Bypass -File $cgScript commit `
    -Repo $lRepo -Paths 'fix-a.txt' -Message 'the fix whose push fails' 2>&1 |
    ForEach-Object { $_.ToString() } | Out-String
$rwCode = $LASTEXITCODE
$rwOld = if ($r -match 'COMMITTED ([0-9a-f]+)') { $Matches[1] } else { '' }
Assert 'W28rw2 control: the dirty file blocks the rebase, the push fails, the fix stays local' `
    ($rwCode -eq 6 -and $rwOld -and $r -notmatch 'PUSHED')
Assert 'W28rw2b a dirty file the pulled range changes still refuses, and the edit is untouched (T3349)' `
    ($r -match 'replaying the commits in memory' -and $r -match 'branch was not moved' -and
     ([System.IO.File]::ReadAllText((Join-Path $lRepo 'lane-b.txt'))).Trim() -eq 'a dirty tracked edit that blocks the rebase' -and
     (& git -C $lRepo log -1 --format=%s 2>$null | Select-Object -First 1) -eq 'the fix whose push fails')
git -C $lRepo checkout -q -- lane-b.txt 2>$null
Set-Content -Path (Join-Path $lRepo 'next-b.txt') -Value 'the next commit'
$r = & powershell -NoProfile -ExecutionPolicy Bypass -File $cgScript commit `
    -Repo $lRepo -Paths 'next-b.txt' -Message 'the next commit, whose push rebases the fix' 2>&1 |
    ForEach-Object { $_.ToString() } | Out-String
$rwCode = $LASTEXITCODE
$rwNew = (& git -C $lRepo log --format=%h --grep='the fix whose push fails' 2>$null | Select-Object -First 1)
$lRemote = (& git -C $pBare rev-parse "refs/heads/$lTrunkBranch" 2>$null | Select-Object -First 1)
$lLocal = (& git -C $lRepo rev-parse HEAD 2>$null | Select-Object -First 1)
Assert 'W28rw3 the next push rebases the stranded fix and lands both' `
    ($rwCode -eq 0 -and $r -match 'PUSHED' -and $lRemote -eq $lLocal -and $rwNew -and $rwNew -ne $rwOld)
Assert 'W28rw4 the rebase names the rewrite old -> new, so a recorded sha can be corrected (T3128)' `
    ($r -match ('REWROTE ' + [regex]::Escape($rwOld) + ' -> ' + [regex]::Escape($rwNew) + ' the fix whose push fails') -and
     $r -match 'record the new one \(T3128\)')

# T3349: the go.md step 6 shape. The work is committed while the claimed task
# card is dirty (set-status has edited it) and the other window has an edit
# staged; the branch moved. `pull --rebase` refuses any dirty tree, so before
# the fix the work commit stayed local and the card recorded a sha the next
# push's rebase discarded. Now the commits are replayed in memory and the
# branch moved by a two-way read-tree: the push lands, and neither dirty file is
# touched. The subject carries an em dash, which a text round trip would mangle.
Set-Content -Path (Join-Path $pOther 'lane-a-third.txt') -Value 'lane a a third time'
git -C $pOther pull -q --rebase 2>$null
git -C $pOther add lane-a-third.txt 2>$null
git -C $pOther -c core.hooksPath= commit -q -m 'lane a moves the trunk a third time' 2>$null
git -C $pOther push -q origin HEAD 2>$null
$t3349Card = 'the task card set-status just edited'
Set-Content -Path (Join-Path $lRepo 'bare-push.txt') -Value $t3349Card
Set-Content -Path (Join-Path $lRepo 'lane-b-2.txt') -Value 'staged by the other window'
git -C $lRepo add lane-b-2.txt 2>$null
Set-Content -Path (Join-Path $lRepo 'work-3349.txt') -Value 'the work'
$t3349Subject = 'the work ' + [char]0x2014 + ' beside a dirty task card'
$t3349Msg = Join-Path $root 't3349-msg.txt'
[System.IO.File]::WriteAllText($t3349Msg, $t3349Subject + "`n", (New-Object System.Text.UTF8Encoding($false)))
$r = & powershell -NoProfile -ExecutionPolicy Bypass -File $cgScript commit `
    -Repo $lRepo -Paths 'work-3349.txt' -MessageFile $t3349Msg 2>&1 |
    ForEach-Object { $_.ToString() } | Out-String
$t3349Code = $LASTEXITCODE
$t3349Old = if ($r -match 'COMMITTED ([0-9a-f]+)') { $Matches[1] } else { 'none' }
$lRemote = (& git -C $pBare rev-parse "refs/heads/$lTrunkBranch" 2>$null | Select-Object -First 1)
$lLocal = (& git -C $lRepo rev-parse HEAD 2>$null | Select-Object -First 1)
$t3349New = (& git -C $lRepo rev-parse --short HEAD 2>$null | Select-Object -First 1)
Assert 'W28rw5 a dirty task card no longer strands the work commit: it is rebased in memory and pushed (T3349)' `
    ($t3349Code -eq 0 -and $r -match 'PUSHED' -and $r -match 'without touching the dirty tree' -and $lRemote -eq $lLocal -and
     (Test-Path (Join-Path $lRepo 'lane-a-third.txt')))
$t3349Status = (& git -C $lRepo status --porcelain 2>$null | Out-String)
Assert 'W28rw6 the dirty card is left exactly as it was, and the staged edit is still staged' `
    (([System.IO.File]::ReadAllText((Join-Path $lRepo 'bare-push.txt'))).Trim() -eq $t3349Card -and
     $t3349Status -match '(?m)^ M bare-push\.txt' -and $t3349Status -match '(?m)^M  lane-b-2\.txt')
Assert 'W28rw7 the rewrite is named, so the card can record the sha origin got' `
    ($r -match ('REWROTE ' + [regex]::Escape($t3349Old) + ' -> ' + [regex]::Escape($t3349New) + ' '))
$t3349Raw = Join-Path $root 't3349-commit.txt'
& cmd /c "git -C `"$lRepo`" cat-file commit HEAD > `"$t3349Raw`""
$t3349Text = [System.IO.File]::ReadAllText($t3349Raw, [System.Text.Encoding]::UTF8)
Assert 'W28rw8 the replayed commit keeps its message byte for byte (em dash intact) and its author' `
    ($t3349Text.Contains($t3349Subject) -and $t3349Text -match '(?m)^author t <t@t> ')
# T4623: under a UTF-8 console (code page 65001) .NET writes a BOM down any
# redirected stdin before the caller's bytes, so a commit object handed to
# `hash-object --stdin` arrived as BOM + "tree ..." and git refused it: W28rw2b,
# rw5, rw7 and q all went red on 2026-12-26 with the guard unchanged. Whether a
# run sees it depends on the console it inherits, so the arms above cannot be
# relied on to catch a return; this one reads the source.
$cgText = [System.IO.File]::ReadAllText($cgScript)
Assert 'W28rw9 the replayed commit object is never fed to git on stdin, where a UTF-8 console prepends a BOM (T4623)' `
    ($cgText -notmatch "'hash-object'[^\r\n]*'--stdin'" -and $cgText -match "'hash-object', '-t', 'commit', '-w', '--', \`$objFile")
git -C $lRepo checkout -q -- bare-push.txt 2>$null
git -C $lRepo reset -q -- lane-b-2.txt 2>$null
git -C $lRepo checkout -q -- lane-b-2.txt 2>$null

# T2256: a main merge raced by the other lane. A plain `pull --rebase` drops the
# merge and replays what it brought in, so the merge-base never moves. The guard
# must answer a range holding a merge with a merge pull, keeping the merge commit.
$mSide = 'side-main'
git -C $pOther pull -q --rebase 2>$null
git -C $pOther checkout -q -b $mSide 2>$null
Set-Content -Path (Join-Path $pOther 'main-a.txt') -Value 'main a'
git -C $pOther add main-a.txt 2>$null
git -C $pOther -c core.hooksPath= commit -q -m 'main commit a' 2>$null
Set-Content -Path (Join-Path $pOther 'main-b.txt') -Value 'main b'
git -C $pOther add main-b.txt 2>$null
git -C $pOther -c core.hooksPath= commit -q -m 'main commit b' 2>$null
git -C $pOther push -q origin $mSide 2>$null
git -C $pOther checkout -q $lTrunkBranch 2>$null
git -C $pRepo pull -q --rebase 2>$null
git -C $pRepo fetch -q origin 2>$null
git -C $pRepo -c core.hooksPath= merge -q --no-ff --no-edit "origin/$mSide" 2>$null
$mMerge = (& git -C $pRepo rev-parse HEAD 2>$null | Select-Object -First 1)
$mParents = @((& git -C $pRepo rev-list --parents -n 1 $mMerge 2>$null | Select-Object -First 1) -split ' ' | Where-Object { $_ })
# The other lane moves the trunk meanwhile.
Set-Content -Path (Join-Path $pOther 'race.txt') -Value 'raced'
git -C $pOther add race.txt 2>$null
git -C $pOther -c core.hooksPath= commit -q -m 'the other lane raced the merge' 2>$null
git -C $pOther push -q origin HEAD 2>$null
# Negative control: the plain rebase really does flatten this shape.
$eapM = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
& git -C $pRepo -c rebase.autoStash=false pull -q --rebase 2>&1 | Out-Null
$ErrorActionPreference = $eapM
$mFlat = (& git -C $pRepo rev-list --merges --count "origin/$lTrunkBranch..HEAD" 2>$null | Select-Object -First 1)
$mFlatHasMerge = $false
& git -C $pRepo merge-base --is-ancestor $mMerge HEAD 2>$null; if ($LASTEXITCODE -eq 0) { $mFlatHasMerge = $true }
Assert 'W28f3 control: a plain pull --rebase flattens the merge (no merge commit survives)' `
    ($mParents.Count -eq 3 -and "$mFlat" -eq '0' -and -not $mFlatHasMerge)
& git -C $pRepo rebase --abort 2>$null | Out-Null
& git -C $pRepo reset -q --hard $mMerge 2>$null | Out-Null
$r = & powershell -NoProfile -ExecutionPolicy Bypass -File $cgScript push -Repo $pRepo 2>&1 |
    ForEach-Object { $_.ToString() } | Out-String
$mCode = $LASTEXITCODE
$mRemote = (& git -C $pBare rev-parse "refs/heads/$lTrunkBranch" 2>$null | Select-Object -First 1)
$mLocal = (& git -C $pRepo rev-parse HEAD 2>$null | Select-Object -First 1)
Assert 'W28f4 a rejected push of a merge commit is merge-pulled, says so, and pushes' `
    ($mCode -eq 0 -and $r -match 'push rejected' -and $r -match 'MERGE' -and $r -match 'kept the merge commit' -and $mRemote -eq $mLocal)
$mKept = $false
& git -C $pBare merge-base --is-ancestor $mMerge $mRemote 2>$null; if ($LASTEXITCODE -eq 0) { $mKept = $true }
$mSideOk = $false
& git -C $pBare merge-base --is-ancestor "refs/heads/$mSide" $mRemote 2>$null; if ($LASTEXITCODE -eq 0) { $mSideOk = $true }
$mLog = @(& git -C $pBare log --format=%s $mRemote 2>$null)
Assert 'W28f5 the pushed head carries the ORIGINAL merge commit (both parents), the merged side and the raced commit' `
    ($mKept -and $mSideOk -and @($mLog | Where-Object { $_ -eq 'the other lane raced the merge' }).Count -eq 1 -and
     @($mLog | Where-Object { $_ -eq 'main commit a' }).Count -eq 1)

# T2190: a push-rebase that pulls in the other lane's source is compiled before
# it is pushed. The 2026-10-23 shape: lane b gives a function a new argument and
# updates every caller it knows of; this lane adds a new caller with the old
# arity. Git rebases that without a conflict and the result does not build. The
# "compiler" here is a fake (-BuildCheckScript) that knows exactly that rule, so
# the section measures the guard's decision, not zig.
$tBare = Join-Path $root 'bc-remote.git'
$tMine = Join-Path $root 'bc-mine'
$tTheirs = Join-Path $root 'bc-theirs'
$tFake = Join-Path $root 'bc-fake'
New-Item -ItemType Directory -Force $tFake | Out-Null
$tFakeScript = Join-Path $tFake 'fake-build.ps1'
$tRan = Join-Path $tFake 'ran.txt'
Set-Content -Path $tFakeScript -Encoding ascii -Value @'
param([string]$Repo)
Add-Content -LiteralPath (Join-Path $PSScriptRoot 'ran.txt') -Value $Repo
$mod = Get-Content -Raw -LiteralPath (Join-Path $Repo 'src\mod.zig')
if ($mod -notmatch 'resize') { exit 0 }
$bad = @(Get-ChildItem -LiteralPath (Join-Path $Repo 'src') -Filter *.zig |
    Where-Object { $_.Name -ne 'mod.zig' -and (Get-Content -Raw -LiteralPath $_.FullName) -match 'at\(x\)' })
if ($bad.Count -gt 0) { "error: at() expects 2 arguments, found 1 in $($bad[0].Name)"; exit 1 }
exit 0
'@
function TCommit([string]$dir, [string]$rel, [string]$text, [string]$msg) {
    $full = Join-Path $dir $rel
    New-Item -ItemType Directory -Force (Split-Path -Parent $full) | Out-Null
    Set-Content -Path $full -Value $text
    git -C $dir add -- $rel 2>$null
    git -C $dir -c core.hooksPath= commit -q -m $msg 2>$null
}
function TGuard([string[]]$argList) {
    $o = & powershell -NoProfile -ExecutionPolicy Bypass -File $cgScript @argList -Repo $tMine -BuildCheckScript $tFakeScript 2>&1 |
        ForEach-Object { $_.ToString() } | Out-String
    return @{ Code = $LASTEXITCODE; Out = $o.Trim() }
}
function TRev([string]$dir, [string]$ref) { (& git -C $dir rev-parse $ref 2>$null | Select-Object -First 1) }
git init -q --bare $tBare 2>$null
git clone -q $tBare $tMine 2>$null
git -C $tMine config user.email 't@t' 2>$null; git -C $tMine config user.name 't' 2>$null
TCommit $tMine 'src/mod.zig' 'pub fn at(x) {}' 'seed mod'
TCommit $tMine 'src/user.zig' 'at(x)' 'seed user'
git -C $tMine push -q -u origin HEAD 2>$null
git clone -q $tBare $tTheirs 2>$null
git -C $tTheirs config user.email 't@t' 2>$null; git -C $tTheirs config user.name 't' 2>$null
$tBranch = (& git -C $tMine symbolic-ref --short HEAD 2>$null | Select-Object -First 1)

# The other lane changes the signature and its known caller, and lands first.
Set-Content -Path (Join-Path $tTheirs 'src\mod.zig') -Value 'pub fn at(x, resize) {}'
Set-Content -Path (Join-Path $tTheirs 'src\user.zig') -Value 'at(x, resize)'
git -C $tTheirs add -A 2>$null
git -C $tTheirs -c core.hooksPath= commit -q -m 'lane b gave at a resize argument' 2>$null
git -C $tTheirs push -q origin HEAD 2>$null
$tTheirsHead = TRev $tTheirs 'HEAD'
# This lane adds a caller with the old arity: textually clean, does not build.
Set-Content -Path (Join-Path $tMine 'src\caller2.zig') -Value 'at(x)'
Remove-Item -LiteralPath $tRan -Force -ErrorAction SilentlyContinue
$r = TGuard @('commit', '-Paths', 'src/caller2.zig', '-Message', 'a new caller of at')
$tRemote = TRev $tBare "refs/heads/$tBranch"
$tAhead = (& git -C $tMine rev-list --count '@{u}..HEAD' 2>$null | Select-Object -First 1)
Assert 'W28t1 a push-rebase that pulled source compiles the merged tree, and a red build is NOT pushed (exit 8, REBASE BROKE THE BUILD)' `
    ($r.Code -eq 8 -and $r.Out -match 'REBASE BROKE THE BUILD' -and (Test-Path $tRan) -and $tRemote -eq $tTheirsHead)
Assert 'W28t2 the refusal names the pulled source commit, and the commit stays local on top of it' `
    ($r.Out -match 'lane b gave at a resize argument' -and "$tAhead" -eq '1' -and (TRev $tMine 'HEAD~1') -eq $tTheirsHead)

# Negative control: the same broken pair, check disabled, is pushed. The other
# lane moves the trunk again with source so the push is rejected and rebased.
TCommit $tTheirs 'src/other.zig' 'pub fn b() {}' 'lane b adds other'
git -C $tTheirs push -q origin HEAD 2>$null
Remove-Item -LiteralPath $tRan -Force -ErrorAction SilentlyContinue
$r = TGuard @('push', '-NoBuildCheck', '-Reason', 'negative control')
$tRemote = TRev $tBare "refs/heads/$tBranch"
& powershell -NoProfile -ExecutionPolicy Bypass -File $tFakeScript -Repo $tMine 2>&1 | Out-Null
$tBrokenCode = $LASTEXITCODE
Remove-Item -LiteralPath $tRan -Force -ErrorAction SilentlyContinue
Assert 'W28t3 control: with -NoBuildCheck the broken pair IS pushed, and says the check was skipped' `
    ($r.Code -eq 0 -and $r.Out -match 'BUILD CHECK SKIPPED \(-NoBuildCheck\): negative control' -and
     $tRemote -eq (TRev $tMine 'HEAD') -and $tBrokenCode -eq 1)

# The common path costs nothing: a pull with no source in it runs no build.
# (This lane's commit also repairs the caller, so the tree builds again.)
TCommit $tTheirs 'docs/notes.md' 'notes' 'lane b wrote docs only'
git -C $tTheirs pull -q --rebase 2>$null
git -C $tTheirs push -q origin HEAD 2>$null
Set-Content -Path (Join-Path $tMine 'src\caller2.zig') -Value 'at(x, resize)'
$r = TGuard @('commit', '-Paths', 'src/caller2.zig', '-Message', 'repair the caller')
$tRemote = TRev $tBare "refs/heads/$tBranch"
Assert 'W28t4 a pull with no source changes pushes without building' `
    ($r.Code -eq 0 -and $r.Out -match 'push rejected' -and $r.Out -match 'PUSHED' -and
     -not (Test-Path $tRan) -and $r.Out -notmatch 'building the merged tree' -and $tRemote -eq (TRev $tMine 'HEAD'))

# And a source pull that still builds is compiled, then pushed.
git -C $tTheirs pull -q --rebase 2>$null
TCommit $tTheirs 'src/other.zig' 'pub fn b(y) {}' 'lane b changes other'
git -C $tTheirs push -q origin HEAD 2>$null
Set-Content -Path (Join-Path $tMine 'src\caller3.zig') -Value 'at(x, resize)'
$r = TGuard @('commit', '-Paths', 'src/caller3.zig', '-Message', 'a correct new caller')
$tRemote = TRev $tBare "refs/heads/$tBranch"
Assert 'W28t5 a source pull whose merged tree builds is compiled and then pushed' `
    ($r.Code -eq 0 -and (Test-Path $tRan) -and $r.Out -match 'merged tree builds' -and $r.Out -match 'PUSHED' -and
     $tRemote -eq (TRev $tMine 'HEAD'))

# T2047: the merge commit itself goes through the guard. git refuses a pathspec
# commit while MERGE_HEAD exists, so T1902's main merge was committed bare -
# no lock, no read-back, no push - and its rejected push was then rebased,
# which re-raised every conflict it had resolved. Here: a conflicted merge,
# resolved, committed by the guard while the other lane races the trunk.
function PGuard([string[]]$argList) {
    $o = & powershell -NoProfile -ExecutionPolicy Bypass -File $cgScript @argList -Repo $pRepo 2>&1 |
        ForEach-Object { $_.ToString() } | Out-String
    return @{ Code = $LASTEXITCODE; Out = $o.Trim() }
}
$eapK = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
& git -C $pRepo pull -q --no-rebase 2>&1 | Out-Null
Set-Content -Path (Join-Path $pRepo 'conflict.txt') -Value 'base'
& git -C $pRepo add conflict.txt 2>&1 | Out-Null
& git -C $pRepo -c core.hooksPath= commit -q -m 'conflict base' 2>&1 | Out-Null
& git -C $pRepo push -q origin HEAD 2>&1 | Out-Null
& git -C $pOther pull -q --no-rebase 2>&1 | Out-Null
& git -C $pOther checkout -q -b side-two 2>&1 | Out-Null
Set-Content -Path (Join-Path $pOther 'conflict.txt') -Value 'side'
Set-Content -Path (Join-Path $pOther 'side-only.txt') -Value 'side only'
& git -C $pOther add conflict.txt side-only.txt 2>&1 | Out-Null
& git -C $pOther -c core.hooksPath= commit -q -m 'side two' 2>&1 | Out-Null
& git -C $pOther push -q origin side-two 2>&1 | Out-Null
& git -C $pOther checkout -q $lTrunkBranch 2>&1 | Out-Null
Set-Content -Path (Join-Path $pRepo 'conflict.txt') -Value 'trunk'
& git -C $pRepo add conflict.txt 2>&1 | Out-Null
& git -C $pRepo -c core.hooksPath= commit -q -m 'conflict trunk' 2>&1 | Out-Null
& git -C $pRepo push -q origin HEAD 2>&1 | Out-Null
& git -C $pRepo fetch -q origin 2>&1 | Out-Null
& git -C $pRepo -c core.hooksPath= merge -q --no-ff --no-edit origin/side-two 2>&1 | Out-Null
$ErrorActionPreference = $eapK
$kHead0 = (& git -C $pRepo rev-parse HEAD 2>$null | Select-Object -First 1)
$kMergeHead = Join-Path $pRepo '.git\MERGE_HEAD'

# Negative control 1: an unresolved merge is refused, and nothing is made.
$r = PGuard @('commit', '-Message', 'merge side two')
Assert 'W28s1 control: the guard refuses a merge with conflicts left (exit 2, no commit, merge still in progress)' `
    ($r.Code -eq 2 -and $r.Out -match 'MERGE UNRESOLVED' -and $r.Out -match 'conflict\.txt' -and
     (& git -C $pRepo rev-parse HEAD 2>$null | Select-Object -First 1) -eq $kHead0 -and (Test-Path $kMergeHead))

Set-Content -Path (Join-Path $pRepo 'conflict.txt') -Value 'resolved'
& git -C $pRepo add conflict.txt 2>$null

# Negative control 2: something the merge did not bring, staged by somebody
# else, would ride along with a whole-index commit - so it is refused.
Set-Content -Path (Join-Path $pRepo 'stray.txt') -Value 'not the merge'
& git -C $pRepo add stray.txt 2>$null
$r = PGuard @('commit', '-Message', 'merge side two')
Assert 'W28s2 control: a foreign staged path is refused during a merge (exit 5, named, no commit)' `
    ($r.Code -eq 5 -and $r.Out -match 'MERGE INDEX HOLDS FOREIGN WORK' -and $r.Out -match 'stray\.txt' -and
     (& git -C $pRepo rev-parse HEAD 2>$null | Select-Object -First 1) -eq $kHead0 -and (Test-Path $kMergeHead))
& git -C $pRepo rm -q --cached stray.txt 2>$null | Out-Null
Remove-Item -LiteralPath (Join-Path $pRepo 'stray.txt') -Force

# The other lane races the trunk while the merge is being committed.
$eapK = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
& git -C $pOther pull -q --no-rebase 2>&1 | Out-Null
Set-Content -Path (Join-Path $pOther 'race-two.txt') -Value 'raced again'
& git -C $pOther add race-two.txt 2>&1 | Out-Null
& git -C $pOther -c core.hooksPath= commit -q -m 'the other lane raced the second merge' 2>&1 | Out-Null
& git -C $pOther push -q origin HEAD 2>&1 | Out-Null
$ErrorActionPreference = $eapK
$kRaceLanded = @(& git -C $pBare log --format=%s "refs/heads/$lTrunkBranch" -n 1 2>$null) -contains 'the other lane raced the second merge'
Assert 'W28s0 fixture: the other lane''s race commit really reached the remote' $kRaceLanded

# A requested extra path rides with the merge (the tracker note, in real life).
Set-Content -Path (Join-Path $pRepo 'merge-note.txt') -Value 'T1902 merged side two'
$r = PGuard @('commit', '-Paths', 'merge-note.txt', '-Message', 'merge side two')
$kRemote = (& git -C $pBare rev-parse "refs/heads/$lTrunkBranch" 2>$null | Select-Object -First 1)
$kLocal = (& git -C $pRepo rev-parse HEAD 2>$null | Select-Object -First 1)
$kMerge = (& git -C $pRepo log --format=%H --merges --grep '^merge side two$' -n 1 2>$null | Select-Object -First 1)
$kParents = @()
if ($kMerge) { $kParents = @((& git -C $pRepo rev-list --parents -n 1 $kMerge 2>$null | Select-Object -First 1) -split ' ' | Where-Object { $_ }) }
Assert 'W28s3 the guard commits the resolved merge whole and reads it back (two parents, the requested path in it)' `
    ($r.Out -match 'COMMITTED \S+ \(merge of 2 parents' -and $kParents.Count -eq 3 -and
     @(& git -C $pRepo diff --name-only "$kMerge^1" $kMerge 2>$null) -contains 'merge-note.txt' -and -not (Test-Path $kMergeHead))
Assert 'W28s4 its rejected push is merge-pulled, not rebased, and lands (no conflict re-raised)' `
    ($r.Code -eq 0 -and $r.Out -match 'push rejected' -and $r.Out -match 'MERGE' -and $r.Out -notmatch 'CONFLICT' -and
     $kRemote -eq $kLocal -and -not (Test-Path (Join-Path $pRepo '.git\rebase-merge')))
$kKept = $false
if ($kMerge) { & git -C $pBare merge-base --is-ancestor $kMerge $kRemote 2>$null; if ($LASTEXITCODE -eq 0) { $kKept = $true } }
$kResolved = ((& git -C $pBare show "${kRemote}:conflict.txt" 2>$null) -join '').Trim()
$kRaced = @(& git -C $pBare log --format=%s $kRemote 2>$null | Where-Object { $_ -eq 'the other lane raced the second merge' }).Count
Assert 'W28s5 the remote carries the ORIGINAL merge commit, its resolution, and the raced commit' `
    ($kKept -and $kResolved -eq 'resolved' -and $kRaced -eq 1)

# T2027: both lanes re-stamp the same harness. Two commits that each rewrite one
# stamp.json conflicted on the rebase above, and a stamp left dirty by a green
# run made `pull --rebase` refuse outright. Two clones of one remote, carrying
# the real .gitattributes line, play the two lanes.
. (Join-Path $Repo 'scripts\lib\StampMerge.ps1')
$sAttr = @(Get-Content -LiteralPath (Join-Path $Repo '.gitattributes') | Where-Object { $_ -match 'stamp\.json\s+merge=' })
Assert 'W28g .gitattributes routes guard stamps to the stamp merge driver' `
    ($sAttr.Count -eq 1 -and $sAttr[0] -match '^test/win32/\*\.stamp\.json merge=ghoztty-stamp$')
function SStamp([string]$dir, [string]$name, [string]$when) {
    $d = Join-Path $dir 'test\win32'
    New-Item -ItemType Directory -Force $d | Out-Null
    $body = "{`n  `"guard`": `"$name`",`n  `"generated`": `"$when`",`n  `"files`": {`n    `"a.txt`": `"$when`"`n  }`n}`n"
    [System.IO.File]::WriteAllText((Join-Path $d "$name.stamp.json"), $body, (New-Object System.Text.UTF8Encoding $false))
}
function SGenerated([string]$text) { $g = Get-StampGenerated $text; if ($g) { $g.ToString('o') } else { '' } }
function SCommitted([string]$bare, [string]$name) {
    $eapS = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
    try { return ((& git -C $bare show "HEAD:test/win32/$name.stamp.json" 2>$null) -join "`n") }
    finally { $ErrorActionPreference = $eapS }
}
function SGuard([string]$repoDir, [string[]]$argList) {
    $o = & powershell -NoProfile -ExecutionPolicy Bypass -File $cgScript @argList -Repo $repoDir 2>&1 |
        ForEach-Object { $_.ToString() } | Out-String
    return @{ Code = $LASTEXITCODE; Out = $o.Trim() }
}
function New-StampLanes([string]$tag, [bool]$driver) {
    $bare = Join-Path $root "stamp-$tag.git"
    $la = Join-Path $root "stamp-$tag-a"
    $lb = Join-Path $root "stamp-$tag-b"
    git init -q --bare $bare 2>$null
    git clone -q $bare $la 2>$null
    git -C $la config user.email 't@t' 2>$null; git -C $la config user.name 't' 2>$null
    Copy-Item -LiteralPath (Join-Path $Repo '.gitattributes') -Destination (Join-Path $la '.gitattributes')
    SStamp $la 'shared' '2026-10-16T09:00:00-07:00'
    git -C $la add -A 2>$null
    git -C $la -c core.hooksPath= commit -q -m 'seed' 2>$null
    git -C $la push -q -u origin HEAD 2>$null
    git clone -q $bare $lb 2>$null
    git -C $lb config user.email 't@t' 2>$null; git -C $lb config user.name 't' 2>$null
    if ($driver) { SGuard $la @('install') | Out-Null; SGuard $lb @('install') | Out-Null }
    return @{ Bare = $bare; A = $la; B = $lb }
}

# Negative control: no driver registered, the T1986 shape conflicts exactly as
# it did that day, so the arms below measure the fix and not a lucky git.
$sn = New-StampLanes 'neg' $false
SStamp $sn.B 'shared' '2026-10-16T11:00:00-07:00'
SGuard $sn.B @('commit', '-Paths', 'test/win32/shared.stamp.json', '-Message', 'lane b stamps') | Out-Null
SStamp $sn.A 'shared' '2026-10-16T12:00:00-07:00'
$r = SGuard $sn.A @('commit', '-Paths', 'test/win32/shared.stamp.json', '-Message', 'lane a stamps')
Assert 'W28h control: without the driver two stamp commits conflict on the rebase' `
    ($r.Code -ne 0 -and $r.Out -match 'rebase did not run' -and $r.Out -match 'CONFLICT|conflict')
# T2292: the conflict is reported, and the shared tree is NOT left mid-rebase.
$snGd = (& git -C $sn.A rev-parse --absolute-git-dir 2>$null | Select-Object -First 1)
Assert 'W28h2 a conflicting push-rebase is ABORTED, never left mid-rebase in the shared tree' `
    ($r.Out -match 'PULL ABORTED' -and -not (Test-Path (Join-Path $snGd 'rebase-merge')) -and
     -not (Test-Path (Join-Path $snGd 'REBASE_HEAD')) -and -not (Test-Path (Join-Path $snGd 'CHERRY_PICK_HEAD')))
& git -C $sn.A rebase --abort 2>$null | Out-Null

# The fix, both directions: the lane that pushes second keeps ITS stamp when it
# is the newer one, and takes the pulled one when that is newer.
$sp = New-StampLanes 'drv' $true
$drv = (& git -C $sp.A config --local --get merge.ghoztty-stamp.driver 2>$null | Select-Object -First 1)
Assert 'W28i install registers the stamp merge driver in local config' `
    ($drv -match 'stamp-merge\.ps1' -and $drv -match '%O %A %B')
SStamp $sp.B 'shared' '2026-10-16T11:00:00-07:00'
SGuard $sp.B @('commit', '-Paths', 'test/win32/shared.stamp.json', '-Message', 'lane b stamps') | Out-Null
SStamp $sp.A 'shared' '2026-10-16T12:00:00-07:00'
$r = SGuard $sp.A @('commit', '-Paths', 'test/win32/shared.stamp.json', '-Message', 'lane a stamps newer')
Assert 'W28j the second lane''s stamp commit rebases through the driver and pushes' `
    ($r.Code -eq 0 -and $r.Out -match 'push rejected' -and $r.Out -match 'PUSHED')
Assert 'W28k and the newer stamp (the second lane''s) is what the remote holds' `
    ((SGenerated (SCommitted $sp.Bare 'shared')) -eq (SGenerated "{`"generated`":`"2026-10-16T12:00:00-07:00`"}"))
SStamp $sp.B 'shared' '2026-10-16T10:30:00-07:00'
$r = SGuard $sp.B @('commit', '-Paths', 'test/win32/shared.stamp.json', '-Message', 'lane b stamps older')
Assert 'W28l an OLDER stamp pushed second gives way to the newer one already on the trunk' `
    ($r.Code -eq 0 -and $r.Out -match 'PUSHED' -and
     (SGenerated (SCommitted $sp.Bare 'shared')) -eq (SGenerated "{`"generated`":`"2026-10-16T12:00:00-07:00`"}"))

# A dirty stamp: lane a ran a harness (stamp left uncommitted) and commits
# something else; lane b moved the trunk, stamp included. Control first - a bare
# pull --rebase refuses this tree, which is the outright block the task names.
SStamp $sp.B 'shared' '2026-10-16T13:00:00-07:00'
SGuard $sp.B @('commit', '-Paths', 'test/win32/shared.stamp.json', '-Message', 'lane b stamps again') | Out-Null
& git -C $sp.A pull -q --rebase 2>$null | Out-Null
SStamp $sp.A 'shared' '2026-10-16T14:00:00-07:00'
SStamp $sp.B 'shared' '2026-10-16T13:30:00-07:00'
SGuard $sp.B @('commit', '-Paths', 'test/win32/shared.stamp.json', '-Message', 'lane b moves the trunk') | Out-Null
$probe = Join-Path $root 'stamp-probe'
git clone -q $sp.Bare $probe 2>$null
SStamp $probe 'shared' '2026-10-16T15:00:00-07:00'
SStamp $sp.B 'other' '2026-10-16T13:40:00-07:00'
SGuard $sp.B @('commit', '-Paths', 'test/win32/other.stamp.json', '-Message', 'lane b adds a stamp') | Out-Null
$eapS = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
$probeOut = (& git -C $probe -c rebase.autoStash=false pull --rebase 2>&1 | ForEach-Object { $_.ToString() } | Out-String)
$probeCode = $LASTEXITCODE
$ErrorActionPreference = $eapS
Assert 'W28m control: a bare pull --rebase refuses a tree holding a dirty stamp' `
    ($probeCode -ne 0 -and $probeOut -match 'unstaged changes|uncommitted changes|Please commit or stash')
Set-Content -Path (Join-Path $sp.A 'lane-a-work.txt') -Value 'lane a work'
$r = SGuard $sp.A @('commit', '-Paths', 'lane-a-work.txt', '-Message', 'lane a work beside a dirty stamp')
$aRemote = (& git -C $sp.Bare rev-parse HEAD 2>$null | Select-Object -First 1)
$aLocal = (& git -C $sp.A rev-parse HEAD 2>$null | Select-Object -First 1)
Assert 'W28n a dirty stamp is parked across the rebase and the commit pushes' `
    ($r.Code -eq 0 -and $r.Out -match 'parking 1 dirty guard stamp' -and $r.Out -match 'PUSHED' -and $aRemote -eq $aLocal)
$aDisk = [System.IO.File]::ReadAllText((Join-Path $sp.A 'test\win32\shared.stamp.json'))
Assert 'W28o the parked stamp is back, still uncommitted, because it is the newer one' `
    ((SGenerated $aDisk) -eq (SGenerated "{`"generated`":`"2026-10-16T14:00:00-07:00`"}") -and
     ((& git -C $sp.A status --porcelain -- test/win32/shared.stamp.json 2>$null | Out-String) -match 'M'))
# Older parked stamp: the trunk's newer one stands and the tree comes back clean.
& git -C $sp.A checkout -q HEAD -- test/win32/shared.stamp.json 2>$null
SStamp $sp.A 'shared' '2026-10-16T08:00:00-07:00'
SStamp $sp.B 'shared' '2026-10-16T16:00:00-07:00'
& git -C $sp.B pull -q --rebase 2>$null | Out-Null
SGuard $sp.B @('commit', '-Paths', 'test/win32/shared.stamp.json', '-Message', 'lane b newest') | Out-Null
Set-Content -Path (Join-Path $sp.A 'lane-a-work-2.txt') -Value 'more'
$r = SGuard $sp.A @('commit', '-Paths', 'lane-a-work-2.txt', '-Message', 'lane a again')
$aDisk = [System.IO.File]::ReadAllText((Join-Path $sp.A 'test\win32\shared.stamp.json'))
Assert 'W28p an older parked stamp is dropped for the newer pulled one' `
    ($r.Code -eq 0 -and $r.Out -match 'stamp dropped' -and
     (SGenerated $aDisk) -eq (SGenerated "{`"generated`":`"2026-10-16T16:00:00-07:00`"}"))
# Anything that is not a stamp is still nobody's to move: it is never parked
# and never written. Since T3349 it no longer blocks a pull that does not touch
# it - the commits are replayed in memory around it - and the edit is untouched.
SStamp $sp.B 'shared' '2026-10-16T17:00:00-07:00'
SGuard $sp.B @('commit', '-Paths', 'test/win32/shared.stamp.json', '-Message', 'lane b once more') | Out-Null
Set-Content -Path (Join-Path $sp.A '.gitattributes') -Value 'a half-written edit' -NoNewline
Set-Content -Path (Join-Path $sp.A 'lane-a-work-3.txt') -Value 'more'
$r = SGuard $sp.A @('commit', '-Paths', 'lane-a-work-3.txt', '-Message', 'lane a beside a real edit')
Assert 'W28q a dirty non-stamp file is never parked or written, and no longer strands the commit (T3349)' `
    ($r.Code -eq 0 -and $r.Out -match 'PUSHED' -and $r.Out -match 'without touching the dirty tree' -and
     ([System.IO.File]::ReadAllText((Join-Path $sp.A '.gitattributes'))) -eq 'a half-written edit')
& git -C $sp.A checkout -q -- .gitattributes 2>$null
Assert 'W28r an unreadable stamp is never decided, so git keeps the conflict' `
    ($null -eq (Select-NewerStamp '<<<<<<< ours' "{`"generated`":`"2026-10-16T12:00:00-07:00`"}") -and
     (Select-NewerStamp "{`"generated`":`"2026-10-16T12:00:00-07:00`"}" "{`"generated`":`"2026-10-16T12:00:00-07:00`"}") -eq 'ours')

# T2292: a transient index.lock in the MIDDLE of the push-rejected rebase. A
# post-checkout hook (rebase runs it on the checkout of the new base, before the
# first pick) plants a non-empty index.lock - the shape of the other window's
# git mid-write - and, for the transient arms, removes it a few seconds later.
# The first pick then fails exactly as it did on lane b on 2026-10-25.
function New-LockFaultRepo([string]$tag, [int]$clearAfter) {
    $bare = Join-Path $root "lockfault-$tag.git"
    $mine = Join-Path $root "lockfault-$tag-mine"
    $them = Join-Path $root "lockfault-$tag-theirs"
    git init -q --bare $bare 2>$null
    git clone -q $bare $mine 2>$null
    git -C $mine config user.email 't@t' 2>$null; git -C $mine config user.name 't' 2>$null
    Set-Content -Path (Join-Path $mine 'seed.txt') -Value 'seed'
    git -C $mine add seed.txt 2>$null
    git -C $mine -c core.hooksPath= commit -q -m 'seed' 2>$null
    git -C $mine push -q -u origin HEAD 2>$null
    git clone -q $bare $them 2>$null
    git -C $them config user.email 't@t' 2>$null; git -C $them config user.name 't' 2>$null
    Set-Content -Path (Join-Path $them 'theirs.txt') -Value 'theirs'
    git -C $them add theirs.txt 2>$null
    git -C $them -c core.hooksPath= commit -q -m 'the other lane moved the trunk' 2>$null
    git -C $them push -q origin HEAD 2>$null
    $clear = if ($clearAfter -gt 0) { "( sleep $clearAfter; rm -f `"`$g/index.lock`" ) >/dev/null 2>&1 &" } else { '' }
    $hook = "#!/bin/sh`ng=`$(git rev-parse --absolute-git-dir)`n[ -f `"`$g/lockfault-armed`" ] || exit 0`n" +
        "rm -f `"`$g/lockfault-armed`"`nprintf x > `"`$g/index.lock`"`n$clear`nexit 0`n"
    $gd = (& git -C $mine rev-parse --absolute-git-dir 2>$null | Select-Object -First 1)
    [System.IO.File]::WriteAllText((Join-Path $gd 'hooks\post-checkout'), $hook)
    return @{ Bare = $bare; Mine = $mine; Gd = $gd }
}
function Test-MidOp([string]$gd) {
    return ((Test-Path (Join-Path $gd 'rebase-merge')) -or (Test-Path (Join-Path $gd 'rebase-apply')) -or
        (Test-Path (Join-Path $gd 'REBASE_HEAD')) -or (Test-Path (Join-Path $gd 'CHERRY_PICK_HEAD')))
}
$lf = New-LockFaultRepo 'ctl' 4
Set-Content -Path (Join-Path $lf.Mine 'mine.txt') -Value 'mine'
git -C $lf.Mine add mine.txt 2>$null
git -C $lf.Mine -c core.hooksPath= commit -q -m 'mine' 2>$null
New-Item -ItemType File -Force (Join-Path $lf.Gd 'lockfault-armed') | Out-Null
$eapF = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
$fOut = (& git -C $lf.Mine -c rebase.autoStash=false pull --rebase 2>&1 | ForEach-Object { $_.ToString() } | Out-String)
$fCode = $LASTEXITCODE
$ErrorActionPreference = $eapF
Assert 'W28lk1 control: the planted lock really stops a bare pull --rebase mid-rebase' `
    ($fCode -ne 0 -and $fOut -match 'index\.lock' -and (Test-MidOp $lf.Gd))
# Wait for the hook's own timer to take the lock away (bounded), then undo.
$lfDeadline = (Get-Date).AddSeconds(15)
while ((Test-Path (Join-Path $lf.Gd 'index.lock')) -and (Get-Date) -lt $lfDeadline) { Start-Sleep -Milliseconds 200 }
& git -C $lf.Mine rebase --abort 2>$null | Out-Null

$lf = New-LockFaultRepo 'fix' 4
Set-Content -Path (Join-Path $lf.Mine 'mine.txt') -Value 'mine'
New-Item -ItemType File -Force (Join-Path $lf.Gd 'lockfault-armed') | Out-Null
$r = SGuard $lf.Mine @('commit', '-Paths', 'mine.txt', '-Message', 'mine, rebased past a busy lock')
$fRemote = (& git -C $lf.Bare rev-parse HEAD 2>$null | Select-Object -First 1)
$fLocal = (& git -C $lf.Mine rev-parse HEAD 2>$null | Select-Object -First 1)
Assert 'W28lk2 a transient index.lock mid-rebase is waited out, the rebase finished, and the commit pushed' `
    ($r.Code -eq 0 -and $r.Out -match 'busy index\.lock' -and $r.Out -match 'FINISHED' -and $r.Out -match 'PUSHED' -and
     $fRemote -eq $fLocal)
Assert 'W28lk3 and the tree is not left mid-rebase (no rebase-merge, REBASE_HEAD or CHERRY_PICK_HEAD)' `
    (-not (Test-MidOp $lf.Gd) -and -not (Test-Path (Join-Path $lf.Gd 'index.lock')))
Assert 'W28lk4 the other lane''s commit survived' `
    (@(& git -C $lf.Mine log --oneline 2>$null | Where-Object { $_ -match 'the other lane moved the trunk' }).Count -eq 1)

# A lock that never goes cannot be worked around (abort needs the index too):
# the guard must SAY the tree is still mid-rebase and name the lock, not exit 6
# over git's generic advice.
$lf = New-LockFaultRepo 'stuck' 0
Set-Content -Path (Join-Path $lf.Mine 'mine.txt') -Value 'mine'
New-Item -ItemType File -Force (Join-Path $lf.Gd 'lockfault-armed') | Out-Null
$r = SGuard $lf.Mine @('commit', '-Paths', 'mine.txt', '-Message', 'mine, behind a lock that stays', '-PullLockWaitSeconds', '1')
Assert 'W28lk5 a lock that never clears: exit 6, STILL MID-REBASE named with the lock diagnosis' `
    ($r.Code -eq 6 -and $r.Out -match 'STILL MID-REBASE' -and $r.Out -match 'index\.lock: .*not empty')
Remove-Item -LiteralPath (Join-Path $lf.Gd 'index.lock') -Force -ErrorAction SilentlyContinue
& git -C $lf.Mine rebase --abort 2>$null | Out-Null
$r = SGuard $lf.Mine @('push')
Assert 'W28lk6 once the lock is gone, push recovers the local commit' `
    ($r.Code -eq 0 -and $r.Out -match 'PUSHED' -and -not (Test-MidOp $lf.Gd))

# A branch nobody has ever pushed is the same problem with a longer tail.
$oRepo = Join-Path $root 'no-upstream-repo'
New-Item -ItemType Directory -Force $oRepo | Out-Null
git -C $oRepo init -q 2>$null
git -C $oRepo config user.email 't@t' 2>$null; git -C $oRepo config user.name 't' 2>$null
Set-Content -Path (Join-Path $oRepo 'only-here.txt') -Value 'only here'
git -C $oRepo add only-here.txt 2>$null
git -C $oRepo commit -q -m 'never shared' 2>$null
$r = & powershell -NoProfile -ExecutionPolicy Bypass -File $cgScript unpushed -Repo $oRepo 2>&1 |
    ForEach-Object { $_.ToString() } | Out-String
Assert 'W29 a branch with no upstream counts as unpushed' ($LASTEXITCODE -eq 7 -and $r -match 'no upstream')
# ...and committing there is not a FAILURE - the commit is fine, there is just
# nowhere to send it. Exiting non-zero would read as "the commit failed", so the
# skip is said out loud and the teeth stay with the gate above.
Set-Content -Path (Join-Path $oRepo 'second.txt') -Value 'second'
$r = & powershell -NoProfile -ExecutionPolicy Bypass -File $cgScript commit `
    -Repo $oRepo -Paths 'second.txt' -Message 'nowhere to push this' 2>&1 |
    ForEach-Object { $_.ToString() } | Out-String
Assert 'W29b a commit with no upstream succeeds and says the push was skipped' `
    ($LASTEXITCODE -eq 0 -and $r -match 'COMMITTED' -and $r -match 'PUSH SKIPPED' -and $r -match 'no upstream')

# The gate end of it: `parity-tasks.ps1 validate` is what every commit passes
# through, so that is where the answer has to have teeth. Both directions.
$wTasks = Join-Path $root 'push-tasks'
New-Item -ItemType Directory -Force $wTasks | Out-Null
$wTaskLines = @('---', 'id: T1', 'title: "fixture T1"', 'deps: []', 'status: "todo"',
    'commits: []', '---', '', '# T1 - fixture', '', '## Progress log', '')
[System.IO.File]::WriteAllText((Join-Path $wTasks 'T1.md'), ($wTaskLines -join "`n"), (New-Object System.Text.UTF8Encoding $false))
function WValidate([string[]]$extra) {
    $env:GHOZTTY_UNPUSHED_REPO = $wRepo
    try {
        $out = & powershell -NoProfile -File $taskScript validate -TaskDir $wTasks @extra 2>&1 |
            ForEach-Object { $_.ToString() } | Out-String
        return @{ Code = $LASTEXITCODE; Out = $out.Trim() }
    } finally { Remove-Item Env:GHOZTTY_UNPUSHED_REPO -ErrorAction SilentlyContinue }
}
$r = WValidate @()
Assert 'W30 validate passes while the branch is level with its upstream' ($r.Code -eq 0 -and $r.Out -notmatch 'UNPUSHED WORK')
Set-Content -Path (Join-Path $wRepo 'gate-me.txt') -Value 'unpushed on purpose'
CG @('commit', '-NoPush', '-Reason', 'planting one for the gate', '-Paths', 'gate-me.txt', '-Message', 'a commit the gate must catch') | Out-Null
$r = WValidate @()
Assert 'W31 validate FAILS over an unpushed commit' ($r.Code -ne 0 -and $r.Out -match 'UNPUSHED WORK')
$r = WValidate @('-NoPushCheck')
Assert 'W32 the -NoPushCheck hatch is open, and says it was taken' ($r.Code -eq 0 -and $r.Out -match 'PUSH CHECK SKIPPED')
CG @('push') | Out-Null
$r = WValidate @()
Assert 'W33 validate goes green once the commit is pushed' ($r.Code -eq 0 -and $r.Out -notmatch 'UNPUSHED WORK')

# --- T1072: a bare `git commit` cannot pile up unpushed work ---------------
# The guard pushes and the turn boundary catches what it did not, but a plain
# `git commit` from either window went around both - its work sat local until
# the next claim. The hooks now warn on the first unpushed bare commit and
# refuse the second. Same fixture, level with its upstream after W33.
function WBare([string]$file, [string]$msg) {
    Set-Content -Path (Join-Path $wRepo $file) -Value $msg
    git -C $wRepo add -- $file 2>$null
    return (WCommit $msg)
}
$r = WBare 'bare-one.txt' 'a bare commit, first'
Assert 'W33a the first bare commit lands, and post-commit says it is NOT PUSHED' `
    ($r.Code -eq 0 -and $r.Out -match 'NOT PUSHED' -and $r.Out -match 'git-commit-guard\.ps1 push')
$headBefore = WHead
$r = WBare 'bare-two.txt' 'a bare commit, second'
Assert 'W33b the second bare commit is REFUSED while the first is unpushed' `
    ($r.Code -ne 0 -and $r.Out -match 'COMMIT REFUSED' -and $r.Out -match '1 commit\(s\) ahead' -and (WHead) -eq $headBefore)
Assert 'W33c the refusal names the unpushed commit and the remedy' `
    ($r.Out -match 'a bare commit, first' -and $r.Out -match 'git-commit-guard\.ps1 push' -and $r.Out -match 'GHOZTTY_ALLOW_UNPUSHED')
# Negative control: the same commit with the hooks unwired goes through, so the
# refusal above is the hook's and not something else about the fixture.
$out = & git -C $wRepo -c core.hooksPath= commit -m 'control: no hooks' 2>&1 | ForEach-Object { $_.ToString() } | Out-String
Assert 'W33d control: without the hook the second bare commit is NOT refused' `
    ($LASTEXITCODE -eq 0 -and $out -notmatch 'COMMIT REFUSED' -and (WHead) -ne $headBefore)
git -C $wRepo reset -q --soft $headBefore 2>$null
$env:GHOZTTY_ALLOW_UNPUSHED = '1'
try { $r = WCommit 'a bare commit, hatch taken' } finally { Remove-Item Env:GHOZTTY_ALLOW_UNPUSHED -ErrorAction SilentlyContinue }
Assert 'W33e GHOZTTY_ALLOW_UNPUSHED=1 lets it through, and says it was taken' `
    ($r.Code -eq 0 -and $r.Out -match 'UNPUSHED CHECK SKIPPED' -and (WHead) -ne $headBefore)
# The guard's own commit is exempt: it pushes itself, and a push that failed
# for want of network must not wedge its next commit.
Set-Content -Path (Join-Path $wRepo 'guard-while-ahead.txt') -Value 'guard commit over unpushed work'
$r = CG @('commit', '-NoPush', '-Reason', 'T1072 exemption arm', '-Paths', 'guard-while-ahead.txt', '-Message', 'a guard commit while ahead')
Assert 'W33f a guard commit is not refused while the branch is ahead' `
    ($r.Code -eq 0 -and $r.Out -match 'COMMITTED' -and $r.Out -notmatch 'COMMIT REFUSED')
$r = CG @('push')
$r = WBare 'bare-three.txt' 'a bare commit after the push'
Assert 'W33g once pushed, a bare commit is allowed again' ($r.Code -eq 0 -and $r.Out -notmatch 'COMMIT REFUSED')
CG @('push') | Out-Null
$r = CG @('unpushed')
Assert 'W33h and the fixture is level again for the arms below' ($r.Code -eq 0 -and $r.Out -match 'push clean')

# --- T1245: the message file is written for THIS commit, or there is no commit
# `-MessageFile temp\msg2.txt` was run on a turn that never wrote that file, and
# a leftover from an earlier turn was sitting there: the guard proved the PATHS
# and never asked whether the SUBJECT belonged to this work, so e4824918e went
# out - and was pushed - titled after somebody else's task. A stale message is
# worse than a missing one, because a missing one would have been noticed.
$msgPath = Join-Path $wRepo 'temp\msg.txt'
New-Item -ItemType Directory -Force (Split-Path $msgPath) | Out-Null
Set-Content -Path (Join-Path $wRepo 'msg-missing.txt') -Value 'x'
$headBefore = WHead
$r = CG @('commit', '-Paths', 'msg-missing.txt', '-MessageFile', $msgPath)
Assert 'W34 a -MessageFile that does not exist is REFUSED, and the path is named' `
    ($r.Code -eq 2 -and $r.Out -match 'MESSAGE FILE MISSING' -and $r.Out -match 'msg\.txt')
Assert 'W35 nothing was committed over the missing message' ((WHead) -eq $headBefore)

[System.IO.File]::WriteAllText($msgPath, "   `r`n`t`r`n", (New-Object System.Text.UTF8Encoding $false))
$r = CG @('commit', '-Paths', 'msg-missing.txt', '-MessageFile', $msgPath)
Assert 'W36 an empty / whitespace-only message file is REFUSED' `
    ($r.Code -eq 2 -and $r.Out -match 'MESSAGE FILE EMPTY')
Assert 'W37 nothing was committed over the empty message' ((WHead) -eq $headBefore)

# The remedy for staleness is that a message cannot survive its own commit.
[System.IO.File]::WriteAllText($msgPath, "the subject written for this commit`n", (New-Object System.Text.UTF8Encoding $false))
$r = CG @('commit', '-Paths', 'msg-missing.txt', '-MessageFile', $msgPath)
Assert 'W38 a real message file commits normally' `
    ($r.Code -eq 0 -and $r.Out -match 'COMMITTED' -and
     (& git -C $wRepo log -1 --pretty=%s 2>$null) -match 'the subject written for this commit')
Assert 'W39 the message file is consumed, so it cannot be reused stale' (-not (Test-Path $msgPath))

# A UTF-8 BOM is three bytes git commits INTO THE SUBJECT, invisible at the
# console and permanent in the feed. `Set-Content -Encoding utf8` (PS 5.1)
# writes one, which is how 2d9959fd6 went out with a mojibake first character.
# Normalised, not refused: the message is right, only its first three bytes
# are not.
Set-Content -Path (Join-Path $wRepo 'msg-bom.txt') -Value 'work behind a BOM-headed message'
Set-Content -Path $msgPath -Value 'chore(tracker): a subject behind a BOM' -Encoding utf8
$bomBytes = [System.IO.File]::ReadAllBytes($msgPath)
Assert 'W39a the fixture really has a BOM (the trap this asserts against)' `
    ($bomBytes.Length -ge 3 -and $bomBytes[0] -eq 0xEF -and $bomBytes[1] -eq 0xBB -and $bomBytes[2] -eq 0xBF)
$r = CG @('commit', '-Paths', 'msg-bom.txt', '-MessageFile', $msgPath)
$bomSubject = (& git -C $wRepo log -1 --pretty=%s 2>$null)
Assert 'W39b a BOM-headed message file still commits' ($r.Code -eq 0 -and $r.Out -match 'COMMITTED')
Assert 'W39c and the subject starts at the first REAL character' `
    ($bomSubject -eq 'chore(tracker): a subject behind a BOM')
Assert 'W39d the strip is said out loud rather than done silently' ($r.Out -match 'stripped a UTF-8 BOM')
Assert 'W39e the original message file is still consumed (T1245 unchanged)' (-not (Test-Path $msgPath))

# T1014: the rest of the subject hazards, each caught BEFORE the shared index is
# touched. A UTF-16 file is what PS 5.1's bare Out-File and `>` write; git
# refuses it with "NUL byte", but only after the guard has staged. Normalised
# the same way as the UTF-8 BOM.
Set-Content -Path (Join-Path $wRepo 'msg-utf16.txt') -Value 'work behind a UTF-16 message'
'chore(tracker): a subject written by Out-File' | Out-File -FilePath $msgPath
$u16Bytes = [System.IO.File]::ReadAllBytes($msgPath)
Assert 'W39f the fixture really is UTF-16 (the trap this asserts against)' `
    ($u16Bytes.Length -ge 2 -and $u16Bytes[0] -eq 0xFF -and $u16Bytes[1] -eq 0xFE)
$r = CG @('commit', '-Paths', 'msg-utf16.txt', '-MessageFile', $msgPath)
Assert 'W39g a UTF-16 message file commits, with the subject intact' `
    ($r.Code -eq 0 -and $r.Out -match 'COMMITTED' -and
     (& git -C $wRepo log -1 --pretty=%s 2>$null) -eq 'chore(tracker): a subject written by Out-File')
Assert 'W39h the re-encode is said out loud' ($r.Out -match 're-encoded .* from UTF-16')

# A subject that starts with whitespace or an invisible character survives git's
# cleanup (which only drops blank LINES), so it is permanent after a push and
# defeats the dashboard's startsWith('chore(tracker)') test. Refused.
Set-Content -Path (Join-Path $wRepo 'msg-indent.txt') -Value 'x'
$headBefore = WHead
[System.IO.File]::WriteAllText($msgPath, "`r`n  chore(tracker): indented subject`n", (New-Object System.Text.UTF8Encoding $false))
$r = CG @('commit', '-Paths', 'msg-indent.txt', '-MessageFile', $msgPath)
Assert 'W39i a subject that starts with whitespace is REFUSED, file named' `
    ($r.Code -eq 2 -and $r.Out -match 'SUBJECT STARTS WITH whitespace' -and $r.Out -match 'msg\.txt')
Assert 'W39j nothing was committed or staged over it' `
    ((WHead) -eq $headBefore -and -not (@(& git -C $wRepo diff --cached --name-only 2>$null) -contains 'msg-indent.txt'))
# A doubled BOM: the first is normalised away, the second is a U+FEFF in the text.
[System.IO.File]::WriteAllBytes($msgPath, [byte[]](@(0xEF,0xBB,0xBF,0xEF,0xBB,0xBF) + [System.Text.Encoding]::ASCII.GetBytes("doubled`n")))
$r = CG @('commit', '-Paths', 'msg-indent.txt', '-MessageFile', $msgPath)
Assert 'W39k a subject behind an invisible U+FEFF is REFUSED' `
    ($r.Code -eq 2 -and $r.Out -match 'U\+FEFF' -and (WHead) -eq $headBefore)
$r = CG @('commit', '-Paths', 'msg-indent.txt', '-Message', "`tinline subject")
Assert 'W39l -Message gets the same subject check' ($r.Code -eq 2 -and $r.Out -match 'SUBJECT STARTS WITH whitespace')
# NUL bytes with no BOM: not text this script can decode. Refused before staging.
[System.IO.File]::WriteAllBytes($msgPath, [byte[]](0x61,0x00,0x62,0x0A))
$r = CG @('commit', '-Paths', 'msg-indent.txt', '-MessageFile', $msgPath)
Assert 'W39m a BOM-less file with a NUL byte is REFUSED before staging' `
    ($r.Code -eq 2 -and $r.Out -match 'MESSAGE FILE NOT TEXT' -and (WHead) -eq $headBefore -and
     -not (@(& git -C $wRepo diff --cached --name-only 2>$null) -contains 'msg-indent.txt'))
# Negative control: leading BLANK lines are git's to strip, not a refusal.
[System.IO.File]::WriteAllText($msgPath, "`n`nfix: blank lines above are fine`n", (New-Object System.Text.UTF8Encoding $false))
$r = CG @('commit', '-Paths', 'msg-indent.txt', '-MessageFile', $msgPath)
Assert 'W39n leading blank lines still commit (the check is not firing on everything)' `
    ($r.Code -eq 0 -and (& git -C $wRepo log -1 --pretty=%s 2>$null) -eq 'fix: blank lines above are fine')

# The 2026-09-01 shape end to end: a second turn commits with the same path and
# never writes it. Before this it inherited the first turn's subject; now it is
# the missing-file refusal, which is a stop rather than a wrong feed item.
Set-Content -Path (Join-Path $wRepo 'msg-stale.txt') -Value 'second turn work'
$headBefore = WHead
$r = CG @('commit', '-Paths', 'msg-stale.txt', '-MessageFile', $msgPath)
Assert 'W40 the next turn cannot inherit the last turn''s subject' `
    ($r.Code -eq 2 -and (WHead) -eq $headBefore)

# T2036: two loop lanes are two WORKTREES of one repository, and every worktree
# reads the one shared .git/config. `install` wrote core.hooksPath there, so the
# lane that claimed last armed ITS hooks (and its stamp merge driver) for both:
# on 2026-10-16 lane A was committing through lane B's pre-commit. The fixture
# is that box in miniature - a main tree and a linked `lane-b` tree, each with
# its own copy of the guard - started from the broken shape the old install
# left behind, so the control below proves the arms measure the fix.
$wt = Join-Path $root 'wtcfg'
$wtA = Join-Path $wt 'main'
$wtB = Join-Path $wt 'lane-b'
New-Item -ItemType Directory -Force (Join-Path $wtA 'scripts\lib') | Out-Null
New-Item -ItemType Directory -Force (Join-Path $wtA 'scripts\githooks') | Out-Null
foreach ($rel in @('scripts\git-commit-guard.ps1', 'scripts\stamp-merge.ps1', 'scripts\lib\StampMerge.ps1', 'scripts\githooks\pre-commit')) {
    Copy-Item -LiteralPath (Join-Path $Repo $rel) -Destination (Join-Path $wtA $rel)
}
git -C $wtA init -q 2>$null
git -C $wtA config user.email 't@t' 2>$null; git -C $wtA config user.name 't' 2>$null
git -C $wtA add -A 2>$null
git -C $wtA -c core.hooksPath= commit -q -m 'fixture' 2>$null
git -C $wtA worktree add -q -b lane-b $wtB 2>$null
function WtHooks([string]$dir) { (& git -C $dir config --get core.hooksPath 2>$null | Select-Object -First 1) }
function WtDriver([string]$dir) { (& git -C $dir config --get merge.ghoztty-stamp.driver 2>$null | Select-Object -First 1) }
function WtOwn([string]$value, [string]$dir) {
    if (-not $value) { return $false }
    $v = ($value -replace '\\', '/').TrimEnd('/')
    $d = ((Join-Path $dir 'scripts') -replace '\\', '/').TrimEnd('/')
    return $v.StartsWith("$d/", [System.StringComparison]::OrdinalIgnoreCase)
}
function WtInstall([string]$dir) {
    $o = & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $dir 'scripts\git-commit-guard.ps1') install -Repo $dir 2>&1 |
        ForEach-Object { $_.ToString() } | Out-String
    return @{ Code = $LASTEXITCODE; Out = $o.Trim() }
}
# The state the pre-fix install leaves after lane B claims last: lane B's paths
# in the shared file.
git -C $wtA config --local core.hooksPath ((Join-Path $wtB 'scripts\githooks') -replace '\\', '/') 2>$null
Assert 'W41 control: with one shared entry the main tree runs lane B''s hooks' `
    (WtOwn (WtHooks $wtA) $wtB)

$rB = WtInstall $wtB
Assert 'W42 lane B''s install arms its own hooks for lane B' `
    ($rB.Code -eq 0 -and (WtOwn (WtHooks $wtB) $wtB))
Assert 'W43 and hands the shared entry back, so the main tree runs the main tree''s hooks' `
    (WtOwn (WtHooks $wtA) $wtA)
$rA = WtInstall $wtA
Assert 'W44 after BOTH lanes install, each worktree''s effective hooksPath is its own' `
    ($rA.Code -eq 0 -and (WtOwn (WtHooks $wtA) $wtA) -and (WtOwn (WtHooks $wtB) $wtB))
Assert 'W45 and each worktree merges stamps with its own driver' `
    ((WtOwn ((WtDriver $wtA) -replace "^.*-File '", '') $wtA) -and (WtOwn ((WtDriver $wtB) -replace "^.*-File '", '') $wtB))
$rA2 = WtInstall $wtA; $rB2 = WtInstall $wtB
Assert 'W46 a second install in each lane changes nothing (already set)' `
    ($rA2.Out -match 'hooksPath already set' -and $rA2.Out -match 'driver registered \(already set\)' -and
     $rB2.Out -match 'hooksPath already set' -and $rB2.Out -match 'driver registered \(already set\)')
# The behaviour, not the config: a hook edit made in lane B fires for lane B's
# commits and for nobody else's.
$wtMark = (Join-Path $wt 'hook-b-ran.txt') -replace '\\', '/'
$hookB = Join-Path $wtB 'scripts\githooks\pre-commit'
$hookText = [IO.File]::ReadAllText($hookB) -replace "`r`n", "`n"
$hookText = $hookText -replace '^(#!/bin/sh\n)', "`$1echo ran >> '$wtMark'`n"
[IO.File]::WriteAllText($hookB, $hookText)
git -C $wtA commit -q --allow-empty -m 'lane a commits' 2>$null
$aCommitted = ($LASTEXITCODE -eq 0)
Assert 'W47 a commit in the main tree does not run lane B''s edited hook' `
    ($aCommitted -and -not (Test-Path -LiteralPath $wtMark))
git -C $wtB commit -q --allow-empty -m 'lane b commits' 2>$null
Assert 'W48 a commit in lane B does run it (positive control)' `
    ($LASTEXITCODE -eq 0 -and (Test-Path -LiteralPath $wtMark))

# The one arm about THIS box: claim arms the guard every turn, so the real repo
# should be wired right now. Read-only - nothing here reconfigures the real repo.
# Effective, and THIS tree's own (T2036): the other lane's hooks dir also
# matches 'githooks'.
$realHooks = (& git -C $Repo config --get core.hooksPath 2>$null | Select-Object -First 1)
$ownHooks = ((Join-Path $Repo 'scripts\githooks') -replace '\\', '/').TrimEnd('/')
Assert 'W15 the real repo has its OWN guard armed (run go-loop-exec.ps1 claim if this fails)' `
    ($realHooks -and (($realHooks -replace '\\', '/').TrimEnd('/') -ieq $ownHooks))

# --- X. the loop has an off switch, and the watchdog honours it (2026-08-23/24)
# The loop had no way to be stopped on purpose. Closing the window is not it:
# the watchdog re-enters whenever the lock goes stale while tasks remain, which
# is exactly what a closed window looks like. The stop is therefore a request
# honoured at a turn boundary - and it is only a stop if EVERY re-entry path
# reads it, which is what these arms score.
#
# X7 exists because the first attempt shipped broken in the most invisible way
# possible: the check was added to the watchdog and armed, and the watchdog
# went on opening a window every twenty minutes for a full day, because
# PowerShell reads a script once and that process had been up for six days.
# Nothing anywhere reported that the running copy was stale.
$xRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("gz-stop-" + [guid]::NewGuid().ToString('N').Substring(0, 8))
$xRepo = Join-Path $xRoot 'repo'
New-Item -ItemType Directory -Force -Path (Join-Path $xRepo 'temp') | Out-Null
$xFlag = Join-Path $xRepo 'temp\go-loop.stop.json'
$Exec = Join-Path $Repo 'scripts\go-loop-exec.ps1'

function XExec([string[]]$a) {
    # .ToString() per record before Out-String: a merged stream formats
    # ErrorRecords differently per host, so the captured text would depend on
    # who ran the suite (test\win32\stderr-capture-audit.ps1 C1).
    $out = & powershell -NoProfile -ExecutionPolicy Bypass -File $Exec @a 2>&1 |
        ForEach-Object { $_.ToString() } | Out-String
    return @{ Out = $out; Code = $LASTEXITCODE }
}

$r = XExec @('stop', '-Repo', $xRepo, '-PaneId', 'none', '-Reason', 'harness arm')
Assert 'X1 stop writes the flag and says the turn in flight finishes' `
    ($r.Code -eq 0 -and (Test-Path -LiteralPath $xFlag) -and $r.Out -match 'STOP REQUESTED')

$r = XExec @('claim', '-Repo', $xRepo, '-PaneId', 'none')
Assert 'X2 claim refuses with exit 4 and names the reason, not a rival' `
    ($r.Code -eq 4 -and $r.Out -match 'STOPPED by request' -and $r.Out -match 'harness arm' -and $r.Out -notmatch 'STAND-DOWN')

# Exit 4 must be its OWN code: 3 means "another window is primary" and would
# send whoever reads it hunting for a duplicate that does not exist.
Assert 'X3 the refusal tells the reader how to undo it' ($r.Out -match 'go-loop-exec\.ps1 resume')

$r = & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $Repo 'scripts\go-loop-health.ps1') -Repo $xRepo 2>&1 |
    ForEach-Object { $_.ToString() } | Out-String
$hCode = $LASTEXITCODE
Assert 'X4 health calls it STOPPED (exit 3), not DOWN - a supervisor must not revive it' `
    ($hCode -eq 3 -and $r -match 'STOPPED')

# -NoRecover is the flag-only half of resume. Since T1478 the full command also
# RESTARTS the loop - clearing the flag alone left it parked, because the stopped
# session released the lock and went idle, so there was no next turn to claim
# anything. This fixture repo has no pane and no session, so the restart could
# only ever report failure; the arm below scores that failure on purpose.
$r = XExec @('resume', '-Repo', $xRepo, '-PaneId', 'none', '-NoRecover')
Assert 'X5 resume clears the flag' ($r.Code -eq 0 -and -not (Test-Path -LiteralPath $xFlag) -and $r.Out -match 'RESUMED')
Assert 'X5a -NoRecover says it restarted nothing' ($r.Out -match 'nothing was restarted')

# And the full command, against a loop that cannot come back: it must go RED
# rather than report the 2026-09-09 success over a loop that is still down.
XExec @('stop', '-Repo', $xRepo, '-PaneId', 'none', '-Reason', 'harness arm 2') | Out-Null
# T1713: -LogPath/-TaskDir are what keep this arm's forced tick out of the REAL
# watchdog log - before resume forwarded them, X5b wrote 'LAUNCH-APP FAILED ...
# gz-stop-*\no-such-ghoztty.exe' there on every sweep, which read as the live
# loop being down. X5e/X5f score the redirection from both sides.
$x5Log = Join-Path $xRoot 'x5-watchdog.log'
$x5Tasks = Join-Path $xRoot 'tasks'
New-Item -ItemType Directory -Force $x5Tasks | Out-Null
@('---', 'id: T999', 'title: "fixture"', 'status: "todo"', 'seat: "win"', '---', '', '# T999') `
    -join "`r`n" | Out-File -FilePath (Join-Path $x5Tasks 'T999.md') -Encoding utf8
$realDogLog = Get-LoopLaneWatchdogLog $laneId
$realDogLogStart = 0L
if (Test-Path -LiteralPath $realDogLog) { $realDogLogStart = (Get-Item -LiteralPath $realDogLog).Length }
$r = XExec @('resume', '-Repo', $xRepo, '-PaneId', 'none', '-HeldTimeoutSeconds', 5,
    '-LogPath', $x5Log, '-TaskDir', $x5Tasks,
    '-GhozttyExe', (Join-Path $xRoot 'no-such-ghoztty.exe'))
$x5Tail = ''
if (Test-Path -LiteralPath $realDogLog) {
    $fs = [System.IO.File]::Open($realDogLog, 'Open', 'Read', 'ReadWrite')
    try {
        $st0 = $realDogLogStart; if ($fs.Length -lt $st0) { $st0 = 0 }
        $null = $fs.Seek($st0, 'Begin')
        $x5Tail = (New-Object System.IO.StreamReader($fs)).ReadToEnd()
    } finally { $fs.Dispose() }
}
Assert 'X5e the forced tick logged into the fixture log, not nowhere' `
    ((Test-Path -LiteralPath $x5Log) -and ((Get-Content -LiteralPath $x5Log -Raw) -match 'no-such-ghoztty'))
Assert "X5f and appended nothing naming this fixture to the REAL $realDogLog" `
    ($x5Tail.IndexOf($xRoot, [System.StringComparison]::OrdinalIgnoreCase) -lt 0)
Assert 'X5b a resume that does not bring the loop back exits 5' ($r.Code -eq 5)
Assert 'X5c and says the loop did not come back, with the remedy' `
    ($r.Out -match 'RESUME INCOMPLETE' -and $r.Out -match '\+read')
Assert 'X5d but the stop flag is still cleared - the failure is the restart, not the flag' `
    (-not (Test-Path -LiteralPath $xFlag))

# -NoSelfClose -NoClose: this arm runs a REAL claim, and claim resolves
# duplicates by closing windows. The fixture must never be able to reach the
# user's actual windows.
$r = XExec @('claim', '-Repo', $xRepo, '-PaneId', 'none', '-NoSelfClose', '-NoClose')
Assert 'X6 and claim stops answering 4 once the request is cleared' `
    ($r.Code -ne 4 -and $r.Out -notmatch 'STOPPED by request')

# --- the watchdog reads the same flag, and re-reads its own source ---------
# Run a COPY so editing it cannot disturb the real supervisor, and give it its
# own mutex or it exits against the live one.
$xScripts = Join-Path $xRoot 'scripts'
Copy-Item -Path (Join-Path $Repo 'scripts') -Destination $xScripts -Recurse -Force
$xWd = Join-Path $xScripts 'go-loop-watchdog.ps1'
$xLog = Join-Path $xRoot 'wd.log'
$xMutex = "Global\GhozttyGoLoopWatchdogTest$([guid]::NewGuid().ToString('N').Substring(0,8))"
& powershell -NoProfile -ExecutionPolicy Bypass -File $Exec stop -Repo $xRepo -PaneId 'none' -Reason 'watchdog arm' | Out-Null

$xProc = Start-Process -FilePath 'powershell.exe' -PassThru -WindowStyle Hidden -ArgumentList @(
    '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $xWd,
    '-Repo', $xRepo, '-LogPath', $xLog, '-PollSeconds', '2', '-MutexName', $xMutex)
$null = $xProc.Handle   # cache before the child can exit (ExitCodeAudit)

function XWaitLog([string]$needle, [int]$sec) {
    $deadline = (Get-Date).AddSeconds($sec)
    while ((Get-Date) -lt $deadline) {
        if (Test-Path -LiteralPath $xLog) {
            $t = Get-Content -LiteralPath $xLog -Raw -ErrorAction SilentlyContinue
            if ($t -and $t -match [regex]::Escape($needle)) { return $true }
        }
        Start-Sleep -Milliseconds 400
    }
    return $false
}

Assert 'X7 the watchdog refuses to re-enter while a stop is pending' (XWaitLog 'not re-entering' 25)
Assert 'X8 and it says out loud that it is watching its own source' (XWaitLog 'watching own source' 25)

# The arm that the first attempt would have failed: change the source under a
# RUNNING watchdog and it must pick the change up by itself.
Add-Content -LiteralPath $xWd -Value "`n# harness: a real byte change to force a self-restart`n"
$restarted = XWaitLog 'own source changed on disk' 30
Assert 'X9 a running watchdog re-execs when its own source changes' $restarted
Assert 'X10 and the replacement actually started' (XWaitLog 'replacement started' 15)

# The replacement must be a DIFFERENT live process, or "restarted" is a log line
# that means nothing.
$xAlive = $false
if ($restarted) {
    $deadline = (Get-Date).AddSeconds(15)
    while ((Get-Date) -lt $deadline) {
        $live = @(Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" -ErrorAction SilentlyContinue |
            Where-Object { $_.CommandLine -and $_.CommandLine.Contains($xWd) -and $_.ProcessId -ne $xProc.Id })
        if ($live.Count -ge 1) { $xAlive = $true; break }
        Start-Sleep -Milliseconds 400
    }
}
Assert 'X11 a new watchdog process is alive after the re-exec' $xAlive

# The re-exec goes through wscript, never a direct powershell child (T1198): a
# direct `Start-Process powershell -WindowStyle Hidden` gets a console that
# Windows Terminal draws as a real, focus-stealing window. A direct child's
# parent is the old watchdog; a windowless one's is the (already exited)
# wscript.exe. The replacement must also carry the fixture's own switches - it
# used to get -Repo alone, i.e. the LIVE watchdog's mutex and log.
$xRelaunchOk = $false; $xArgsOk = $false
if ($xAlive) {
    $xNew = @($live)[0]
    $xRelaunchOk = ($xNew.ParentProcessId -ne $xProc.Id) -and
        (Test-Path -LiteralPath (Join-Path $xRepo 'temp\go-loop-watchdog-relaunch.vbs'))
    $xArgsOk = $xNew.CommandLine.Contains($xMutex) -and $xNew.CommandLine.Contains($xLog)
}
Assert 'X11a the replacement was started windowless (via wscript), not as a direct powershell child' $xRelaunchOk
Assert 'X11b the replacement carries the original switches (fixture mutex and log)' $xArgsOk
$xDirect = @(Get-Content -LiteralPath (Join-Path $Repo 'scripts\go-loop-watchdog.ps1') |
    Where-Object { $_ -notmatch '^\s*#' -and $_ -match "Start-Process\s+(-FilePath\s+)?'?powershell" })
Assert 'X11c the watchdog never starts powershell directly (both detached starts are windowless)' `
    ($xDirect.Count -eq 0)

# Tear down every fixture watchdog, parent and replacement alike.
foreach ($p in @(Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" -ErrorAction SilentlyContinue |
        Where-Object { $_.CommandLine -and $_.CommandLine.Contains($xWd) })) {
    Stop-Process -Id $p.ProcessId -Force -ErrorAction SilentlyContinue
}
Remove-Item -LiteralPath $xRoot -Recurse -Force -ErrorAction SilentlyContinue

# --- Y. the daily digest is enforced, not remembered (T1223) ---------------
#
# go.md step 0.5 asks for one digest a day. It had no check of any kind, so the
# 2026-09-01 miss was invisible until the user asked for it, and 08-24..08-29
# went the same way with nobody noticing at all. These arms score the field
# that makes a miss visible - and, because a check nobody has watched go red is
# indistinguishable from a check that cannot (T1133), the FIRST arm is the
# missing case, not the happy one.
$yRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("gz-digest-" + [guid]::NewGuid().ToString('N').Substring(0, 8))
$yRepo = Join-Path $yRoot 'repo'
$yDigests = Join-Path $yRepo 'docs\design\windows-parity-digests'
New-Item -ItemType Directory -Force -Path $yDigests | Out-Null
New-Item -ItemType Directory -Force -Path (Join-Path $yRepo 'temp') | Out-Null
$yHist = Join-Path $yRepo 'temp\go-loop-history.jsonl'
$yHealth = Join-Path $Repo 'scripts\go-loop-health.ps1'
$yToday = (Get-Date).ToString('yyyy-MM-dd')
$yFile = Join-Path $yDigests "$yToday.md"

function YHealth([string]$asOf) {
    $out = & powershell -NoProfile -ExecutionPolicy Bypass -File $yHealth `
        -Repo $yRepo -DigestAsOf $asOf 2>&1 | ForEach-Object { $_.ToString() } | Out-String
    return $out
}

# The loop turned at 06:00 today and there is no file: that is the miss.
Set-Content -LiteralPath $yHist -Encoding ascii -Value ('{"at":"' + $yToday + 'T06:00:00-07:00","event":"heartbeat","turn":1}')
$y = YHealth "${yToday}T09:00:00"
Assert 'Y1 a skipped digest reads missing on the plain line, with no -Postmortem' ($y -match 'digest=missing')
Assert 'Y2 and the line says which step owes it and where the file goes' `
    ($y -match 'go\.md step 0\.5' -and $y -match [regex]::Escape("windows-parity-digests\$yToday.md"))
Assert 'Y3 the check reports the miss and never writes one (backfill stays forbidden)' `
    (-not (Test-Path -LiteralPath $yFile))

# Same fixture, file present: the positive control for Y1.
Set-Content -LiteralPath $yFile -Encoding ascii -Value @('---', "date: `"$yToday`"", '---', '## Commentary', 'x',
    '## Task triage', 'x', '## Feature ideas', 'x')
$y = YHealth "${yToday}T09:00:00"
Assert 'Y4 a written digest reads present, and stops nagging' `
    ($y -match 'digest=present' -and $y -notmatch 'digest is missing' -and $y -notmatch 'digest is incomplete')

# T1279: the file is there but steps 0.6/0.7 never wrote their categories -
# the 2026-09-01 digest, which read present. A heading inside a paragraph or
# at H3 is not the category.
Set-Content -LiteralPath $yFile -Encoding ascii -Value @('---', "date: `"$yToday`"", '---', '## Commentary',
    'the ## Task triage tab comes later', '### Feature ideas')
$y = YHealth "${yToday}T09:00:00"
Assert 'Y7 a Commentary-only digest reads partial and names the absent categories' `
    ($y -match 'digest=partial:task-triage,feature-ideas(\s|$)')
# A note is what degrades a live run (the fixture has no live owner, so its
# verdict is DOWN either way); Y4 is the same line with no such note.
Assert 'Y8 ...and carries a note naming the headings to write' `
    ($y -match 'digest is incomplete' -and $y -match '## Task triage, ## Feature ideas')
Assert 'Y9 the check never writes the missing categories itself' `
    ((Get-Content -LiteralPath $yFile -Raw) -notmatch '(?m)^## Task triage')

# A day the loop never turned owes nothing - a box that was off overnight, or a
# loop stopped on purpose, must not be reported as delinquent.
Remove-Item -LiteralPath $yFile -Force
Set-Content -LiteralPath $yHist -Encoding ascii -Value ('{"at":"' + (Get-Date).AddDays(-3).ToString('yyyy-MM-dd') + 'T06:00:00-07:00","event":"heartbeat","turn":1}')
$y = YHealth "${yToday}T09:00:00"
Assert 'Y5 a day the loop spent stopped is not-due, not missing' ($y -match 'digest=not-due')

# And before 05:00 nothing is owed yet, however busy the loop has been.
Set-Content -LiteralPath $yHist -Encoding ascii -Value ('{"at":"' + $yToday + 'T03:30:00-07:00","event":"heartbeat","turn":1}')
$y = YHealth "${yToday}T04:30:00"
Assert 'Y6 before 05:00 the digest is not-due even with the loop turning' ($y -match 'digest=not-due')

Remove-Item -LiteralPath $yRoot -Recurse -Force -ErrorAction SilentlyContinue

# --- Z. delivery is on the health line too (T1292) --------------------------
#
# The digest field above exists because an omission with no signal eventually
# stops happening. Delivery had the same shape and it was worse: the daily
# publish DID report its skips, one line an evening into a temp log nobody
# reads, while the user spent three days installing a build from before the fix
# they had asked for. `publish=` puts "nothing shipped" where "no digest"
# already lives. First arm is the stale case, not the happy one (T1133).
$zRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("gz-publish-" + [guid]::NewGuid().ToString('N').Substring(0, 8))
$zRepo = Join-Path $zRoot 'repo'
New-Item -ItemType Directory -Force -Path (Join-Path $zRepo 'temp') | Out-Null
New-Item -ItemType Directory -Force -Path (Join-Path $zRepo 'docs\design\windows-parity-digests') | Out-Null
$zWm = Join-Path $zRoot 'daily-publish'
$zHealth = Join-Path $Repo 'scripts\go-loop-health.ps1'
$zNow = [datetime]'2026-09-03T09:00:00'

function ZHealth([string]$json) {
    if ($null -eq $json) {
        Remove-Item -LiteralPath $zWm -Force -ErrorAction SilentlyContinue
    } else {
        Set-Content -LiteralPath $zWm -Encoding ascii -Value $json
    }
    return (& powershell -NoProfile -ExecutionPolicy Bypass -File $zHealth `
            -Repo $zRepo -PublishWatermark $zWm -PublishAsOf $zNow.ToString('o') `
            -DigestAsOf $zNow.ToString('o') 2>&1 | ForEach-Object { $_.ToString() } | Out-String)
}

# Three days since anything shipped - the exact state of this box on 2026-09-03.
$z = ZHealth '{"date":"2026-08-31","at":"2026-08-31T19:31:00-07:00","tag":"win-v1.36.0","commit":"abc1234","result":"published"}'
Assert 'Z1 a three-day-old publish reads stale on the plain line' ($z -match 'publish=stale-3d')
Assert 'Z2 and the note says the landed work is not on the user''s machine' `
    ($z -match 'nothing has shipped since 2026-08-31')
Assert 'Z3 and the run is degraded, not healthy' ($z -match 'DEGRADED')

# The positive control for Z1: yesterday's publish is the normal cadence.
$z = ZHealth '{"date":"2026-09-02","at":"2026-09-02T18:02:00-07:00","tag":"win-v1.36.2","commit":"abc1234","result":"published"}'
Assert 'Z4 yesterday''s publish reads ok, and stops nagging' `
    ($z -match 'publish=ok' -and $z -notmatch 'nothing has shipped since')

# A tag CI never turned into a release used to be indistinguishable from a good
# publish; daily-publish.ps1 reconciles it and this is where that surfaces.
$z = ZHealth '{"date":"2026-09-03","at":"2026-09-03T06:10:00-07:00","tag":"win-v1.36.3","commit":"abc1234","result":"failed"}'
Assert 'Z5 a tag that never became a release reads failed, even dated today' ($z -match 'publish=failed')
Assert 'Z6 and the note names the tag to go and look at' ($z -match 'win-v1\.36\.3')
Assert 'Z6b and the run is degraded, not healthy' ($z -match 'DEGRADED')
Assert 'Z6c and the note says the loop retries once a fix lands (T1369)' ($z -match 'retries on its own')

# T1369: a run that stamped `attempting` and never recorded an outcome - a
# crash, a reboot, a killed turn - is a day that shipped nothing just as much as
# a failed one, and it used to read `ok` on the strength of its date alone.
$z = ZHealth '{"date":"2026-09-03","at":"2026-09-03T06:10:00-07:00","tag":"win-v1.36.4","commit":"abc1234","result":"attempting","attempts":1}'
Assert 'Z6d an abandoned attempt reads failed rather than ok' ($z -match 'publish=failed')

# ...but a publish that is running RIGHT NOW is not abandoned, and must not
# light the board red for the ten minutes it takes.
$z = ZHealth '{"date":"2026-09-03","at":"2026-09-03T08:58:00-07:00","tag":"win-v1.36.4","commit":"abc1234","result":"attempting","attempts":1}'
Assert 'Z6e an attempt from two minutes ago is a publish in flight, not a failure' ($z -match 'publish=ok')

$z = ZHealth $null
Assert 'Z7 no watermark at all reads never, not ok' ($z -match 'publish=never')

# --- Z8..Z12. published is not the same question as current (T1294) ---------
#
# On 2026-09-03 the day HAD published, so this field read `ok`, and 24 commits
# sat behind that release - among them the fix for the installer bug the user
# had reported that morning. They downloaded the same broken installer and
# reported the same bug again. `ok` was true and it was the wrong true thing.
$zReqPath = Join-Path $zRoot 'daily-publish-request'
function ZHealthReq([string]$json, [string]$request, [string]$repo) {
    if ($null -eq $json) { Remove-Item -LiteralPath $zWm -Force -ErrorAction SilentlyContinue }
    else { Set-Content -LiteralPath $zWm -Encoding ascii -Value $json }
    if ($null -eq $request) { Remove-Item -LiteralPath $zReqPath -Force -ErrorAction SilentlyContinue }
    else { Set-Content -LiteralPath $zReqPath -Encoding ascii -Value $request }
    return (& powershell -NoProfile -ExecutionPolicy Bypass -File $zHealth `
            -Repo $repo -PublishWatermark $zWm -PublishRequest $zReqPath `
            -PublishAsOf $zNow.ToString('o') -DigestAsOf $zNow.ToString('o') 2>&1 |
        ForEach-Object { $_.ToString() } | Out-String)
}

# Measured against the REAL repo, because the count is a git question: a
# watermark pointing back at HEAD~3 must read ok+<n>, not ok. n is asked of
# git rather than assumed to be 3 (T3082): HEAD~3 walks first parents only,
# so when one of those three is a merge, <wm>..HEAD also holds every commit
# the merge brought in - all of them genuinely stranded, and all counted.
$zBehindCommit = (& git -C $Repo rev-parse --short HEAD~3 2>$null)
if ($LASTEXITCODE -eq 0 -and $zBehindCommit) {
    $zBehindCommit = $zBehindCommit.Trim()
    $zBehindN = [int]((& git -C $Repo rev-list --count "$zBehindCommit..HEAD" 2>$null) | Select-Object -Last 1)
    $z = ZHealthReq "{`"date`":`"2026-09-03`",`"at`":`"2026-09-03T06:10:00-07:00`",`"tag`":`"win-v1.36.2`",`"commit`":`"$zBehindCommit`",`"result`":`"published`"}" $null $Repo
    Assert "Z8 a release three first-parent commits behind HEAD reads ok+$zBehindN (git's count), not ok" (($zBehindN -ge 3) -and ($z -match "publish=ok\+$zBehindN\b"))

    $zHead = (& git -C $Repo rev-parse --short HEAD).Trim()
    $z = ZHealthReq "{`"date`":`"2026-09-03`",`"at`":`"2026-09-03T06:10:00-07:00`",`"tag`":`"win-v1.36.2`",`"commit`":`"$zHead`",`"result`":`"published`"}" $null $Repo
    Assert 'Z9 a release that carries HEAD reads plain ok' ($z -match 'publish=ok(?!\+)')
} else {
    Assert 'Z8/Z9 SKIP: could not resolve HEAD~3 in this repo' $true
}

# A request that has gone unhonoured is the loop being ASKED to ship and not
# shipping - that one DOES degrade, because somebody is waiting on it.
$zOld = (Get-Date).AddHours(-9).ToString('yyyy-MM-ddTHH:mm:sszzz')
$z = ZHealthReq '{"date":"2026-09-03","at":"2026-09-03T06:10:00-07:00","tag":"win-v1.36.2","commit":"abc1234","result":"published"}' `
    "{`"at`":`"$zOld`",`"reason`":`"T1291: the installer dies silently`",`"commit`":`"abc1234`"}" $zRepo
Assert 'Z10 an unhonoured publish request degrades the run' ($z -match 'DEGRADED')
Assert 'Z11 and the note quotes what is waiting' ($z -match 'T1291: the installer dies silently')

# A request filed minutes ago is in flight - this turn's step 6.5 ships it - and
# must not paint the loop red on its way past.
$zFresh = (Get-Date).ToString('yyyy-MM-ddTHH:mm:sszzz')
$z = ZHealthReq '{"date":"2026-09-03","at":"2026-09-03T06:10:00-07:00","tag":"win-v1.36.2","commit":"abc1234","result":"published"}' `
    "{`"at`":`"$zFresh`",`"reason`":`"filed this minute`",`"commit`":`"abc1234`"}" $zRepo
Assert 'Z12 a request filed this minute is in flight, not a fault' ($z -notmatch 'filed this minute')

Remove-Item -LiteralPath $zRoot -Recurse -Force -ErrorAction SilentlyContinue

# --- AA. the health line measures WORK, not keystrokes (T1290) -------------
#
# On 2026-09-03 the loop was inert from 14:29 to 05:07 the next morning - no
# turn, no commit - and the health line read HEALTHY the whole way through. The
# watchdog had found the lock stale at 04:59, nudged the pane, and logged that
# the pane moved; six minutes later the health check measured that nudge and
# called it activity. The cure manufactured the symptom of health.
#
# So there is a third clock beside the heartbeat and the transcript pulse:
# `turn_started`, which ONLY a completed turn moves, because only a completed
# turn reaches go.md step 0 again. First arm is the stall, not the happy case
# (T1133): a green light nobody has watched go red is not a light.
$aaRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("gz-turn-" + [guid]::NewGuid().ToString('N').Substring(0, 8))
$aaRepo = Join-Path $aaRoot 'repo'
New-Item -ItemType Directory -Force -Path (Join-Path $aaRepo 'temp') | Out-Null
New-Item -ItemType Directory -Force -Path (Join-Path $aaRepo 'docs\design\windows-parity-digests') | Out-Null
$aaLock = Join-Path $aaRoot 'go-loop.lock.json'
$aaTranscript = Join-Path $aaRoot 'transcript.jsonl'
$aaHealth = Join-Path $Repo 'scripts\go-loop-health.ps1'
$aaNow = Get-Date
# Publish and digest are deliberately made CLEAN in this fixture: the arms
# below assert that the turn gate is the sole reason the verdict moves, and a
# second standing complaint would let a broken gate pass them.
$aaWatermark = Join-Path $aaRoot 'daily-publish'
Set-Content -LiteralPath $aaWatermark -Encoding ascii -Value ('{"date":"' + $aaNow.ToString('yyyy-MM-dd') + '","tag":"win-vAA","result":"published"}')
# A live owner this fixture can point at without inventing one: THIS process.
$aaProc = Get-Process -Id $PID
$aaIso = 'yyyy-MM-ddTHH:mm:ss.fffffffK'

function AAWriteLock([object]$turnStarted, [datetime]$heartbeat) {
    # The transcript is touched to NOW every time - that is the nudge, and the
    # thing the old verdict was reading.
    Set-Content -LiteralPath $aaTranscript -Encoding ascii -Value '{}'
    $o = [ordered]@{
        version      = 1
        pane_id      = 'AA-FIXTURE-PANE'
        claude_pid   = $PID
        claude_name  = $aaProc.ProcessName
        claude_start = $aaProc.StartTime.ToString($aaIso)
        session_id   = 'aa-fixture'
        transcript   = $aaTranscript
        host         = $env:COMPUTERNAME
        repo         = $aaRepo
        acquired     = $aaNow.AddDays(-3).ToString($aaIso)
        heartbeat    = $heartbeat.ToString($aaIso)
        turn         = 66
        reason       = 'own-lock'
    }
    if ($null -ne $turnStarted) { $o['turn_started'] = ([datetime]$turnStarted).ToString($aaIso) }
    Set-Content -LiteralPath $aaLock -Encoding ascii -Value ($o | ConvertTo-Json -Depth 4)
}

function AAHealth([switch]$AsJson, [int]$TurnStaleMinutes = 0) {
    # -NoPaneProbe: this fixture's pane id is invented, so the composer/idle
    # arms would read a pane that does not exist and add a "could not read the
    # pane" note - a standing complaint that would let a broken turn gate pass
    # AA1b. The arms have their own coverage below (AF).
    $a = @('-Repo', $aaRepo, '-LockPath', $aaLock, '-DigestAsOf', $aaNow.ToString('o'),
           '-PublishAsOf', $aaNow.ToString('o'), '-PublishWatermark', $aaWatermark,
           '-NoPaneProbe')
    if ($AsJson) { $a += '-Json' }
    if ($TurnStaleMinutes -gt 0) { $a += @('-TurnStaleMinutes', "$TurnStaleMinutes") }
    return (& powershell -NoProfile -ExecutionPolicy Bypass -File $aaHealth @a 2>&1 |
        ForEach-Object { $_.ToString() } | Out-String)
}

# The exact 2026-09-03 shape: transcript touched seconds ago, heartbeat and turn
# 14.5 hours old, turn counter unchanged.
AAWriteLock $aaNow.AddHours(-14.5) $aaNow.AddHours(-14.5)
$aa = AAHealth
Assert 'AA1 a 14.5h-old turn behind fresh pane activity is not HEALTHY' `
    ($aa -match 'DEGRADED' -and $aa -notmatch 'HEALTHY')
# The teeth check: run the SAME fixture with the gate widened out of the way and
# diff the complaints. Exactly one appears, and it is this one. Without this arm
# AA1 passes on any unrelated grumble - which is how a gate that cannot fail
# ships looking like one that can. Asserted on the NOTES rather than the verdict
# word, because the suite runs on a background desktop where the dashboard port
# and the marked-window count are legitimately not what a foreground box has.
$aaNarrowJson = (AAHealth -AsJson) | ConvertFrom-Json
$aaWideJson = (AAHealth -AsJson -TurnStaleMinutes 100000) | ConvertFrom-Json
# Unwrapped inline, not through a helper: a PS 5.1 function that returns an
# EMPTY array unrolls it to $null at the call site, and the widened run's note
# list is empty by construction - so the helper form failed this arm for a
# reason that had nothing to do with the gate.
$aaNarrowNotes = @($aaNarrowJson.notes)
$aaWideNotes = @($aaWideJson.notes)
Assert 'AA1b and it is the turn gate alone that reddens it - one added note, no others' `
    ($aaNarrowNotes.Count -eq ($aaWideNotes.Count + 1) -and
     @($aaWideNotes | Where-Object { $_ -match 'no turn has completed' }).Count -eq 0 -and
     @($aaNarrowNotes | Where-Object { $_ -match 'no turn has completed' }).Count -eq 1)
Assert 'AA2 the plain line carries the progress clock, not just the liveness one' `
    ($aa -match 'turn_age=14h')
Assert 'AA3 and the note names the last completed turn and how long ago it started' `
    ($aa -match 'no turn has completed for 14h' -and $aa -match 'turn 66 started')
Assert 'AA4 the note sends the reader to the pane, where a 529 is visible' `
    ($aa -match '\+read' -and $aa -match '529')

# THE arm this task exists for: nudging again refreshes the transcript and must
# change nothing. AAWriteLock re-touches it on every call.
AAWriteLock $aaNow.AddHours(-14.5) $aaNow.AddHours(-14.5)
$aa = AAHealth
Assert 'AA5 a second nudge does not buy health - only a completed turn does' `
    ($aa -match 'DEGRADED' -and $aa -match 'no turn has completed')

# Back-compat: a lock written before turn_started existed falls back to the
# HEARTBEAT, never to the transcript pulse - otherwise the upgrade itself would
# have re-introduced the bug for every lock already on disk.
AAWriteLock $null $aaNow.AddHours(-14.5)
$aa = AAHealth
Assert 'AA6 a pre-T1290 lock falls back to the heartbeat, so it still reads stalled' `
    ($aa -match 'no turn has completed for 14h')

# The positive control for AA1: a turn that started four minutes ago. Only the
# progress note is asserted away - this fixture cannot speak for the dashboard
# or the watchdog, which have notes of their own.
AAWriteLock $aaNow.AddMinutes(-4) $aaNow.AddMinutes(-4)
$aa = AAHealth
Assert 'AA7 a turn that started minutes ago produces no progress complaint' `
    ($aa -match 'turn_age=4m' -and $aa -notmatch 'no turn has completed')

$aa = AAHealth -AsJson
$aaJson = $null
try { $aaJson = $aa | ConvertFrom-Json } catch { }
Assert 'AA8 -Json carries turn_age_minutes and turn_stalled for the dashboard' `
    ($null -ne $aaJson -and $aaJson.turn_age_minutes -ge 3 -and $aaJson.turn_age_minutes -le 6 -and
     $aaJson.turn_stalled -eq $false)

# --- AF. health asks the pane the same question the watchdog does ----------
# WHY (user, 2026-09-06). Twice in one morning the watchdog logged
# STALLED(by=composer) over a composer holding unsent text while the health
# line, reading the same loop, printed HEALTHY - once for 76 minutes with the
# turn's work uncommitted. The controller checks health, so health said all was
# well while the loop was wedged. The 180m backstop was its only turn arm; the
# suspect+composer and suspect+idle arms lived in the watchdog alone.
#
# Health now runs the SAME Resolve-LoopStallVerdict, and blindness is a note in
# its own right - T1370's lesson being that "the composer looked empty" and
# "the composer was never read" must never print the same.
""
"AF. health and the watchdog cannot disagree"

# The fixture's pane id is invented, so the probe genuinely cannot read it -
# which is exactly the blind case, and it needs no live Ghoztty to produce.
AAWriteLock $aaNow.AddHours(-2) $aaNow.AddHours(-2)
function AFHealth([switch]$NoProbe, [int]$Suspect = 0) {
    $a = @('-Repo', $aaRepo, '-LockPath', $aaLock, '-DigestAsOf', $aaNow.ToString('o'),
           '-PublishAsOf', $aaNow.ToString('o'), '-PublishWatermark', $aaWatermark, '-Json')
    if ($NoProbe) { $a += '-NoPaneProbe' }
    if ($Suspect -gt 0) { $a += @('-TurnSuspectMinutes', "$Suspect") }
    return (& powershell -NoProfile -ExecutionPolicy Bypass -File $aaHealth @a 2>&1 |
        ForEach-Object { $_.ToString() } | Out-String | ConvertFrom-Json)
}

# A 2h turn is past the 45m suspect bar but well under the 180m backstop -
# precisely the window in which the two supervisors used to disagree.
$afBlind = AFHealth
$afQuiet = AFHealth -NoProbe
$afBlindNotes = @($afBlind.notes)
$afQuietNotes = @($afQuiet.notes)
Assert 'AF1 an unreadable pane on a 2h-quiet turn is a note, not a silent pass' `
    (@($afBlindNotes | Where-Object { $_ -match 'pane could not be read' }).Count -eq 1)
Assert 'AF2 and it is that note alone that separates the two runs' `
    ($afBlindNotes.Count -eq ($afQuietNotes.Count + 1))
Assert 'AF3 -NoPaneProbe restores the pre-2026-09-06 silence for the harness' `
    (@($afQuietNotes | Where-Object { $_ -match 'pane could not be read' }).Count -eq 0)
# Under the suspect bar there is nothing to ask about, so no probe and no note -
# health must not read a pane on every tick of a healthy loop.
Assert 'AF4 a turn under the suspect bar is not probed at all' `
    (@(@((AFHealth -Suspect 600).notes) | Where-Object { $_ -match 'pane could not be read' }).Count -eq 0)
# The backstop still owns the 180m case by itself, with its own richer note, and
# must not be doubled up by the new arm.
AAWriteLock $aaNow.AddHours(-14.5) $aaNow.AddHours(-14.5)
$afStale = @((AFHealth).notes)
Assert 'AF5 past the backstop the turn note stands alone, not doubled' `
    (@($afStale | Where-Object { $_ -match 'no turn has completed' }).Count -eq 1 -and
     @($afStale | Where-Object { $_ -match 'stalled\(by=' }).Count -eq 0)
# And the wiring itself: health must go through the shared verdict, or every
# assertion above is about a copy that can drift from the watchdog's.
$afHealthSrc = Get-Content $aaHealth -Raw
Assert 'AF6 health calls the same verdict function the watchdog does' `
    ($afHealthSrc -match 'Resolve-LoopStallVerdict')

# --- AJ. the health line says what the pane was DOING (T1379) ---------------
# WHY: the watchdog read the pane and logged working/idle (T1370), while this
# line - the one a human reads - decided on turn_age alone and ended its
# DEGRADED note with "read it with ghoztty +read". On 2026-09-04 the reason for
# the stall (`API Error: 529 Overloaded`) was sitting on the last line above the
# composer the whole time. The pane is a FIXTURE here (-PaneTailFile), because
# what the line says about a working, idle or wedged session is the subject.
""
"AJ. the health line reports the pane's state, not an instruction to go read it"

$agRule = ([string][char]0x2500) * 40
function AGPane([string[]]$Body, [string]$Composer = '') {
    return ((@('* Read(go.md)', '') + $Body + @(
        "$agRule> $Composer",
        "$agRule  ctx: 117k/1000k (12%) | files: 1 changed | v2.1.251",
        '  users/dzearing/windows-amd64 | D:\git\ghoztty',
        '  ' + ([string][char]0x23F5) + ' bypass permissions on - 7 shells'
    )) -join "`r`n")
}
$agSpin = '  ' + ([string][char]0x2733) + ' Whirlpooling' + ([string][char]0x2026) +
          ' (3m 1s ' + ([string][char]0x00B7) + ' thought for 25s)'
$agTail = Join-Path $aaRoot 'pane-tail.txt'
$agTail2 = Join-Path $aaRoot 'pane-tail-reprobe.txt'
function AGHealth([string]$Tail, [switch]$AsJson, [switch]$NoProbe, [int]$Suspect = 0, $Reprobe = $null) {
    [System.IO.File]::WriteAllText($agTail, $Tail, (New-Object System.Text.UTF8Encoding $false))
    $a = @('-Repo', $aaRepo, '-LockPath', $aaLock, '-DigestAsOf', $aaNow.ToString('o'),
           '-PublishAsOf', $aaNow.ToString('o'), '-PublishWatermark', $aaWatermark,
           '-PaneTailFile', $agTail)
    if ($AsJson) { $a += '-Json' }
    if ($NoProbe) { $a += '-NoPaneProbe' }
    if ($Suspect -gt 0) { $a += @('-TurnSuspectMinutes', "$Suspect") }
    if ($null -ne $Reprobe) {
        [System.IO.File]::WriteAllText($agTail2, [string]$Reprobe, (New-Object System.Text.UTF8Encoding $false))
        $a += @('-ReprobeTailFile', $agTail2)
    }
    return (& powershell -NoProfile -ExecutionPolicy Bypass -File $aaHealth @a 2>&1 |
        ForEach-Object { $_.ToString() } | Out-String)
}
$agIdle529 = AGPane @('  API Error: 529 Overloaded', '')

# The pure reader first.
Assert 'AJ1 the last output is the last line above the composer, chrome stripped' `
    ((Get-PaneLastOutput -Tail $agIdle529) -eq 'API Error: 529 Overloaded')
Assert 'AJ2 a pane with no composer quotes nothing (status bars are not output)' `
    ((Get-PaneLastOutput -Tail "D:\git\ghoztty>`r`nsome shell text") -eq '')
Assert 'AJ3 the TUI''s Tip line is chrome, not output' `
    ((Get-PaneLastOutput -Tail (AGPane @('  real output', '  Tip: Use /btw to ask a quick side question'))) -eq 'real output')

# Past the 180m backstop - the case whose note used to send a human to the pane.
AAWriteLock $aaNow.AddHours(-14.5) $aaNow.AddHours(-14.5)
$ag = AGHealth $agIdle529
Assert 'AJ4 an idle pane past the backstop reads pane_state=idle on the line' ($ag -match 'pane_state=idle\b')
Assert 'AJ5 and the note says it is idle at an empty composer and quotes the 529' `
    ($ag -match 'IDLE at an empty composer' -and $ag -match "last output was 'API Error: 529 Overloaded'")
Assert 'AJ6 and no longer tells the reader to go and read the pane' ($ag -notmatch '\+read --name')
$ag = AGHealth (AGPane @('  Committed and pushed.', '') '/reset-context read go.md and go')
Assert 'AJ7 an unsent continuation is named as one, with the text' `
    ($ag -match 'unsent text in its composer' -and $ag -match '/reset-context read go\.md and go' -and $ag -match 'step 7')
# T1712: Claude Code's greyed prompt suggestion is not input somebody typed.
$ag = AGHealth (AGPane @('  Committed and pushed.', '') 'keep going')
Assert 'AJ7b a prompt suggestion is named as one, not as an unsent continuation' `
    ($ag -match 'prompt suggestion' -and $ag -match "'keep going'" -and $ag -notmatch 'unsent text' -and $ag -match 'ended without its continuation')
$ag = AGHealth (AGPane @($agSpin))
Assert 'AJ8 a working pane past the backstop reads as a long turn, not a dead one' `
    ($ag -match 'pane_state=working\b' -and $ag -match 'WORKING' -and $ag -match 'very long turn')
$agJ = $null; try { $agJ = (AGHealth $agIdle529 -AsJson) | ConvertFrom-Json } catch { }
Assert 'AJ9 -Json carries pane_state, pane_composer and pane_last_output' `
    ($null -ne $agJ -and $agJ.pane_state -eq 'idle' -and $agJ.pane_composer -eq '' -and
     $agJ.pane_last_output -eq 'API Error: 529 Overloaded')
# Negative controls: without the probe the line must say it never asked - not
# idle, not working - and keep the old instruction, the only honest note left.
$ag = AGHealth $agIdle529 -NoProbe
Assert 'AJ10 -NoPaneProbe reads pane_state=not-asked and keeps the +read advice' `
    ($ag -match 'pane_state=not-asked\b' -and $ag -match '\+read --name' -and $ag -notmatch 'IDLE at')
$ag = AGHealth ''
Assert 'AJ11 an empty read is unknown, never idle, and says so' `
    ($ag -match 'pane_state=unknown\b' -and $ag -match 'could not be read' -and $ag -notmatch 'IDLE at')
# Under the suspect bar the pane is not asked at all (a healthy loop is not
# probed every tick), even with a fixture standing by.
AAWriteLock $aaNow.AddMinutes(-4) $aaNow.AddMinutes(-4)
Assert 'AJ12 a fresh turn is not probed' ((AGHealth $agIdle529) -match 'pane_state=not-asked\b')
# Inside the suspect window the stall arm's note quotes the output too.
AAWriteLock $aaNow.AddHours(-2) $aaNow.AddHours(-2)
$ag = AGHealth $agIdle529
Assert 'AJ13 a 2h quiet turn at an idle pane reports idle and quotes the last output' `
    ($ag -match 'pane_state=idle\b' -and $ag -match "last output: 'API Error: 529 Overloaded'")
# A TURN BOUNDARY IS NOT A STALL (T3094). The idle arm used to fire on ONE
# read, and twice on 2026-11-14 that read landed between a turn's last output
# and its continuation: DEGRADED stalled(by=idle) over a pane the watchdog
# logged working in the same minute, HEALTHY again 8-13 s later. The verdict
# is now asked twice; the second look is the -ReprobeTailFile fixture here.
$ag = AGHealth $agIdle529 -Reprobe (AGPane @($agSpin))
Assert 'AJ14 an idle read that is WORKING on the second look is not a stall' `
    ($ag -notmatch 'stalled\(by=' -and $ag -notmatch 'IDLE at' -and $ag -match 'pane_state=working\b')
$agJ = $null; try { $agJ = (AGHealth $agIdle529 -AsJson -Reprobe (AGPane @($agSpin))) | ConvertFrom-Json } catch { }
Assert 'AJ15 -Json names why it was cleared (stall_reprobe)' `
    ($null -ne $agJ -and $agJ.stall_reprobe -eq 'cleared(pane working)' -and -not $agJ.turn_stalled)
# Negative controls: idle twice IS the stall, and says it looked twice...
$ag = AGHealth $agIdle529 -Reprobe $agIdle529
Assert 'AJ16 idle on both looks is still reported stalled(by=idle), as confirmed' `
    ($ag -match 'stalled\(by=idle\)' -and $ag -match 'second look' -and $ag -match 'pane_state=idle\b')
# ...and a second look that cannot read the pane never clears the first.
$agJ = $null; try { $agJ = (AGHealth $agIdle529 -AsJson -Reprobe '') | ConvertFrom-Json } catch { }
Assert 'AJ17 an unreadable re-probe keeps the stall (blind is not working)' `
    ($null -ne $agJ -and $agJ.turn_stalled -and $agJ.stall_reprobe -eq 'confirmed(idle, re-probe unreadable)')

Remove-Item -LiteralPath $aaRoot -Recurse -Force -ErrorAction SilentlyContinue

# --- BB. the WATCHDOG decides by the same clock (T1319) --------------------
#
# AA above is the observer; this is the actor. On 2026-09-04 they disagreed in
# the worst direction for two and a half hours: the health line said
# `DOWN ... turn_age=2h 32m` and the watchdog - the only thing that recovers an
# unattended loop - said `healthy: ... age=31.51m (by=transcript)` every five
# minutes, because the transcript's 31 minutes measured the keystrokes that
# typed `/rc` into the composer and never sent it. A supervisor that reports
# correctly and never acts is not a supervisor.
""
"BB. the watchdog reads the progress clock, not the pane pulse"

# --- the composer classifier (pure) ---
# A composer box, borders and all. Written from code points so this file stays
# ASCII (PS 5.1 mojibakes a BOM-less non-ASCII source), which is also what the
# classifier itself has to survive.
$bbV = [string][char]0x2502      # box side
$bbH = ([string][char]0x2500) * 20
$bbTL = [string][char]0x256D; $bbTR = [string][char]0x256E
$bbBL = [string][char]0x2570; $bbBR = [string][char]0x256F
function BBPane([string]$composer) {
    return (@(
        '* Read(go.md)',
        '  ' + ([string][char]0x23BF) + '  Read 240 lines',
        '',
        "$bbTL$bbH$bbTR",
        "$bbV > $composer",
        "$bbBL$bbH$bbBR",
        '  ? for shortcuts                              bypass permissions on'
    ) -join "`r`n")
}
Assert 'BB1 an unsent continuation is pending composer text' `
    ((Get-PaneComposerText -Tail (BBPane '/rc')) -eq '/rc')
Assert 'BB2 the exact 2026-09-04 text is read back whole' `
    ((Get-PaneComposerText -Tail (BBPane '/reset-context read go.md and go')) -eq '/reset-context read go.md and go')
Assert 'BB3 an empty composer is not pending text' ((Get-PaneComposerText -Tail (BBPane '')) -eq '')

# The chrome this box actually renders, measured off the loop's own pane on
# 2026-09-04 (Claude Code v2.1.251, 98-column pane). It is NOT a box: the
# composer is a full-width horizontal RULE with the input row under it, and
# because the rule is exactly the pane width the input row arrives from `+read`
# as a CONTINUATION of it - one logical line, `<98 rule chars>> text`. That is
# why the indent rule above survives both chromes: a border flattens to
# whitespace whichever shape it has, and only the transcript's own `> message`
# sits at column 0.
$bbRule = ([string][char]0x2500) * 98
function BBRulePane([string]$composer, [string]$status) {
    return (@(
        '* Read(go.md)',
        '',
        "$bbRule> $composer",
        "$bbRule  $status",
        '  users/dzearing/windows-amd64 | D:\git\ghoztty',
        '  ' + ([string][char]0x23F5) + ' bypass permissions on - 6 shells'
    ) -join "`r`n")
}
Assert 'BB3b the rule-style composer this box renders is read the same way' `
    ((Get-PaneComposerText -Tail (BBRulePane '/rc' 'ctx: 205k/1000k')) -eq '/rc')
Assert 'BB3c and an empty one is still empty' `
    ((Get-PaneComposerText -Tail (BBRulePane '' 'ctx: 205k/1000k')) -eq '')
# The false positive that would have nudged this box forever: the user's custom
# status line carries a right-aligned `/rc` on EVERY pane, all the time. A
# "does the pane contain a slash command" check would fire on it once a turn ran
# long - which is also the likeliest reading of "`/rc` appears in the composer"
# in the incident report this task was filed from.
Assert 'BB3d a slash command in the status line is not pending composer text' `
    ((Get-PaneComposerText -Tail (BBRulePane '' 'ctx: 205k/1000k (21%) | files: 9 changed | v2.1.251                  /rc')) -eq '')
Assert 'BB4 the TUI placeholder is not pending text' `
    ((Get-PaneComposerText -Tail (BBPane 'Try "how do I..."')) -eq '')
# THE false positive that would nudge every working session forever: Claude Code
# renders a SUBMITTED user message as '> text' at column 0. Only the composer's
# marker is indented, because a border sits to its left.
Assert 'BB5 a submitted message in the transcript is not pending text' `
    ((Get-PaneComposerText -Tail "> read go.md and go`r`n`r`n* Bash(git status)`r`n  done") -eq '')
Assert 'BB6 an empty pane reads as no composer' ((Get-PaneComposerText -Tail '') -eq '')
Assert 'BB7 a shell prompt is not a composer' `
    ((Get-PaneComposerText -Tail "D:\git\ghoztty>") -eq '')
# Only the bottom of the screen is the composer; scrollback that happens to hold
# an indented '>' must not resurrect as pending input.
Assert 'BB8 an indented marker far up the scrollback is out of the window' `
    ((Get-PaneComposerText -Tail ((@("  > stale text") + (1..20 | ForEach-Object { "line $_" })) -join "`r`n")) -eq '')
# A RECALLED prompt (Up arrow) draws `History N/M` inside the rule. Measured
# 2026-11-17 (v2.1.326) on the loop's own pane holding a recalled `/clear`: the
# label broke the whitespace-only run left of the marker, so the pane read as
# no composer at all - `composer=none session=unknown` - while Enter would
# have sent `/clear`.
$bbHist = ([string][char]0x2500) * 3 + ' History 99/100 ' + ([string][char]0x2500) * 80
function BBHistPane([string]$composer) {
    return (@(
        '* Read(go.md)',
        '',
        "$bbHist> $composer",
        "$bbRule  ctx: 202k/1000k (20%)",
        '  users/dzearing/windows-amd64 | D:\git\ghoztty'
    ) -join "`r`n")
}
Assert 'BB8b a recalled prompt under a History label is pending text' `
    ((Get-PaneComposerText -Tail (BBHistPane '/clear')) -eq '/clear')
Assert 'BB8c a History-labelled composer is still a recognised composer' `
    ((Get-PaneComposerShape -Tail (BBHistPane '/clear')) -eq 'recognised')
Assert 'BB8d a working spinner above a History-labelled composer reads as working, not unknown' `
    ((Get-PaneWorkingState -Tail ("* Whirlpooling... (3m 1s)`r`n" + (BBHistPane '/clear'))) -eq 'working')
# The label is matched literally with rule on both sides, so an indented
# transcript line that merely contains ` > ` is still not a composer.
Assert 'BB8e an indented transcript line with words before a > is not a composer' `
    ((Get-PaneComposerText -Tail "  done a > b`r`n  next") -eq '')

# --- the stall verdict (pure) ---
$bbFresh = Resolve-LoopStallVerdict -TurnAgeMinutes 4 -StaleMinutes 180 -SuspectMinutes 45 -ComposerText ''
Assert 'BB9 a turn that started minutes ago is not stalled' `
    (-not $bbFresh.Stalled -and $bbFresh.Clock -eq 'none')
$bbLong = Resolve-LoopStallVerdict -TurnAgeMinutes 240 -StaleMinutes 180 -SuspectMinutes 45 -ComposerText ''
Assert 'BB10 no turn inside the limit is stalled, whatever the pane shows' `
    ($bbLong.Stalled -and $bbLong.Clock -eq 'turn' -and $bbLong.Why -match 'no turn has completed for 240')
# The arm this task exists for: 2h32m is UNDER the 180m backstop, so the turn
# clock alone would still have waited another half hour. The composer is what
# makes the 2026-09-04 shape catchable.
$bbShape = Resolve-LoopStallVerdict -TurnAgeMinutes 152 -StaleMinutes 180 -SuspectMinutes 45 -ComposerText '/rc'
Assert 'BB11 the 2026-09-04 shape - fresh pane, unsent text, turn unmoved - is stalled' `
    ($bbShape.Stalled -and $bbShape.Clock -eq 'composer')
Assert 'BB12 and the verdict quotes the text it decided on' ($bbShape.Why -match "'/rc'")
# Positive controls in both directions: the same composer text early in a turn
# is a user typing, and an empty composer late in one is just a long turn.
$bbEarly = Resolve-LoopStallVerdict -TurnAgeMinutes 10 -StaleMinutes 180 -SuspectMinutes 45 -ComposerText '/rc'
Assert 'BB13 unsent text early in a turn is somebody typing, not a stall' (-not $bbEarly.Stalled)
$bbQuiet = Resolve-LoopStallVerdict -TurnAgeMinutes 152 -StaleMinutes 180 -SuspectMinutes 45 -ComposerText ''
Assert 'BB14 a long turn with an empty composer is left alone' (-not $bbQuiet.Stalled)
$bbUnknown = Resolve-LoopStallVerdict -TurnAgeMinutes ([double]::PositiveInfinity) -StaleMinutes 180 -SuspectMinutes 45
Assert 'BB15 a lock that cannot say when its turn started reads as stalled, not as fine' `
    ($bbUnknown.Stalled -and $bbUnknown.Why -match 'unknown time')

# --- AG. an IDLE session with unsent text needs no 45-minute wait ------------
# WHY (user, 2026-09-06). Four wedges in one day, every one of them
# `composer=pending session=idle`, every one caught by the 45m bar at 58.8,
# 59.3, 60.0 and 61.6 minutes - and every one of them had been sitting there
# since about the five-minute mark. ~3.7 hours of loop time spent waiting for a
# bar that exists to rule out an explanation ('a message queued against a
# running turn') that IDLE has already ruled out: there is no turn to have
# queued against, and nothing running to consume the text.
#
# The text matched no script, no watchdog nudge and no transcript because it
# was Claude Code's greyed prompt suggestion (T1712, section AK): the session
# had simply gone idle, so idle-with-nothing-running is the stall this arm
# catches, and the suggestion is only what that idle composer happened to show.
$agIdle = Resolve-LoopStallVerdict -TurnAgeMinutes 20 -StaleMinutes 180 -SuspectMinutes 45 `
    -ComposerText 'run the due guards and commit' -PaneState 'idle'
Assert 'AG1 unsent text on an IDLE session is stalled well before the 45m bar' `
    ($agIdle.Stalled -and $agIdle.Clock -eq 'composer-idle')
Assert 'AG2 and the verdict says idle is why, and quotes the text' `
    ($agIdle.Why -match 'IDLE' -and $agIdle.Why -match "'run the due guards and commit'")

# The innocent explanation the 45m bar exists for: text queued against a turn
# that IS running. Idle is what removes it, so working must keep it.
$agWorking = Resolve-LoopStallVerdict -TurnAgeMinutes 20 -StaleMinutes 180 -SuspectMinutes 45 `
    -ComposerText 'a queued follow-up' -PaneState 'working'
Assert 'AG3 the same text on a WORKING session is queuing, and is left alone' (-not $agWorking.Stalled)

# T1370's rule: a probe that could not classify the pane has not said 'idle'.
$agUnknown = Resolve-LoopStallVerdict -TurnAgeMinutes 20 -StaleMinutes 180 -SuspectMinutes 45 `
    -ComposerText 'a queued follow-up' -PaneState 'unknown'
Assert 'AG4 an unreadable pane does not qualify as idle' (-not $agUnknown.Stalled)

# Under the idle bar, even idle is a turn boundary in flight, not a wedge.
$agFresh = Resolve-LoopStallVerdict -TurnAgeMinutes 3 -StaleMinutes 180 -SuspectMinutes 45 `
    -ComposerText 'just typed' -PaneState 'idle'
Assert 'AG5 a turn boundary in flight is not a wedge' (-not $agFresh.Stalled)

# The old arm still owns the case idle cannot reach, and keeps its own clock
# name so a log written before today still reads the same way.
$agLate = Resolve-LoopStallVerdict -TurnAgeMinutes 60 -StaleMinutes 180 -SuspectMinutes 45 `
    -ComposerText 'still here' -PaneState 'unknown'
Assert 'AG6 past 45m the original composer arm still fires, under its own name' `
    ($agLate.Stalled -and $agLate.Clock -eq 'composer')

# The four measured cases, at the age they were ACTUALLY caught and at the age
# they would now be caught. Both must be stalled, or the change saves nothing.
$agSaved = 0
foreach ($t in @('/reset-context read go.md and go', 'commit and push it',
                 'finish the turn: commit, push, then /reset-context',
                 'run the due guards and commit')) {
    $early = Resolve-LoopStallVerdict -TurnAgeMinutes 16 -StaleMinutes 180 -SuspectMinutes 45 `
        -ComposerText $t -PaneState 'idle'
    $late = Resolve-LoopStallVerdict -TurnAgeMinutes 59 -StaleMinutes 180 -SuspectMinutes 45 `
        -ComposerText $t -PaneState 'idle'
    if ($early.Stalled -and $late.Stalled) { $agSaved++ }
}
Assert 'AG7 all four measured wedges are caught at 16m, not 59m' ($agSaved -eq 4)

# --- AH. a WORKING session's queued text is not a wedge, and must not be wiped -
# WHY (user, 2026-09-07). The nudge wipes the composer before it types, so a
# false positive on this arm does not waste a nudge - it DESTROYS queued input.
# Measured that same afternoon:
#   16:24:08 healthy: composer=pending session=working   <- 'keep going', queued
#   16:29:09 STALLED(by=composer) ... session=working
#   16:29:29   wiped composer                            <- 'keep going', gone
# The arm fired on a session that was actively working, on text queued exactly
# as queuing is meant to work, purely because 45 minutes had passed. The bar was
# only ever a proxy for "queuing has stopped being a believable story";
# session=working says outright that it still is.
$ahWorking = Resolve-LoopStallVerdict -TurnAgeMinutes 46 -StaleMinutes 180 -SuspectMinutes 45 `
    -ComposerText 'keep going' -PaneState 'working'
Assert 'AH1 the measured false positive is no longer a stall' (-not $ahWorking.Stalled)

# The mirror of AG4: an unreadable pane has not said 'working' either, so it
# still falls to the arm rather than being excused by a failed probe.
$ahUnknown = Resolve-LoopStallVerdict -TurnAgeMinutes 46 -StaleMinutes 180 -SuspectMinutes 45 `
    -ComposerText 'keep going' -PaneState 'unknown'
Assert 'AH2 an unreadable pane still counts, it has not said working' `
    ($ahUnknown.Stalled -and $ahUnknown.Clock -eq 'composer')

# A turn wedged past the BACKSTOP is stalled whatever the pane claims - that is
# what a backstop is for, and it is the safety net this exemption leans on.
$ahBackstop = Resolve-LoopStallVerdict -TurnAgeMinutes 200 -StaleMinutes 180 -SuspectMinutes 45 `
    -ComposerText 'keep going' -PaneState 'working'
Assert 'AH3 past the backstop even a working session is stalled' `
    ($ahBackstop.Stalled -and $ahBackstop.Clock -eq 'turn')

# And the two composer arms must not disagree about the same pane: idle fires
# early, working never fires, so no state can satisfy both.
$ahIdle = Resolve-LoopStallVerdict -TurnAgeMinutes 46 -StaleMinutes 180 -SuspectMinutes 45 `
    -ComposerText 'keep going' -PaneState 'idle'
Assert 'AH4 the same text on an idle pane is still caught, under the idle clock' `
    ($ahIdle.Stalled -and $ahIdle.Clock -eq 'composer-idle')

# --- AK. a prompt SUGGESTION is named as one, not as unsent input (T1712) ----
# WHY. 'keep going' sat in the loop's composer on every idle stall from
# 2026-09-04, and three incident write-ups went looking for whoever typed it.
# Nobody did: Claude Code draws a greyed predicted next prompt in an idle
# composer (tengu_prompt_suggestion; promptSuggestionUnusedStreak=21 on this
# box), and `+read` drops the grey. Plain text cannot show the styling, so the
# kind is decided by ORIGIN: the loop only ever types a slash command or the
# go.md continuation. The verdicts must not move - an idle session with nothing
# running is the stall either way - only the words do.
# The pane shape is the measured one (v2.1.306+): a full-width rule whose
# input row arrives as a continuation of it, marker `>` + U+00A0.
$akRule = ([string][char]0x2500) * 92
$akNbsp = [string][char]0x00A0
$akTail = ("  Committed and pushed.`r`n`r`n" + $akRule + '>' + $akNbsp + "keep going`r`n" +
    $akRule + "  ctx: 121k/1000k (12%) | v2.1.327`r`n  lane-b | D:\git\ghoztty-b")
$akText = Get-PaneComposerText -Tail $akTail
Assert "AK1 the measured pane shape yields the suggestion text (got '$akText')" ($akText -eq 'keep going')
Assert 'AK2 text the loop never types is classed as a suggestion' `
    ((Get-LoopComposerKind $akText) -eq 'suggestion')
Assert 'AK3 a slash command is still pending input' `
    ((Get-LoopComposerKind '/reset-context read go.md and go') -eq 'command')
Assert 'AK4 the bare go.md continuation is still pending input' `
    ((Get-LoopComposerKind 'read go.md and go') -eq 'continuation')
Assert 'AK5 an empty composer has no kind' ((Get-LoopComposerKind '   ') -eq '')
$akIdle = Resolve-LoopStallVerdict -TurnAgeMinutes 20 -StaleMinutes 180 -SuspectMinutes 45 `
    -ComposerText $akText -PaneState 'idle'
Assert 'AK6 a suggestion on an IDLE session is still stalled on the idle clock' `
    ($akIdle.Stalled -and $akIdle.Clock -eq 'composer-idle')
Assert "AK7 and the line calls it a suggestion, not unsent text ($($akIdle.Why))" `
    ($akIdle.Why -match 'prompt suggestion' -and $akIdle.Why -notmatch 'unsent' -and $akIdle.Why -match "'keep going'")
$akCmd = Resolve-LoopStallVerdict -TurnAgeMinutes 20 -StaleMinutes 180 -SuspectMinutes 45 `
    -ComposerText '/reset-context read go.md and go' -PaneState 'idle'
Assert 'AK8 a typed, unsent continuation is still called unsent text' `
    ($akCmd.Stalled -and $akCmd.Why -match "unsent text: '/reset-context read go\.md and go'" -and $akCmd.Why -notmatch 'suggestion')
$akLate = Resolve-LoopStallVerdict -TurnAgeMinutes 60 -StaleMinutes 180 -SuspectMinutes 45 `
    -ComposerText 'keep going' -PaneState 'unknown'
Assert 'AK9 the 45m composer arm still fires on a suggestion, and names it' `
    ($akLate.Stalled -and $akLate.Clock -eq 'composer' -and $akLate.Why -match 'prompt suggestion')

# --- AI. a session waiting on its OWN background task is not stalled (T1711) --
# WHY. On 2026-09-23 three turns (12:45, 16:05, 16:25) ended on purpose with a
# harness running under run_in_background, waiting for its <task-notification>.
# The pane read idle with 'keep going' in the composer, the composer-idle arm
# fired at ~19m, and the nudge wiped the wait: the results landed in a session
# that had already reset, and the next turn re-ran the whole harness.
$aiWait = Resolve-LoopStallVerdict -TurnAgeMinutes 19.5 -StaleMinutes 180 -SuspectMinutes 45 `
    -ComposerText 'keep going' -PaneState 'idle' -BackgroundPending 2
Assert 'AI1 the measured 16:25 shape, with its tasks outstanding, is not a stall' `
    (-not $aiWait.Stalled -and $aiWait.Why -match 'background')
# Teeth: the SAME pane with nothing outstanding is still caught - the exemption
# is the task count and nothing else.
$aiBare = Resolve-LoopStallVerdict -TurnAgeMinutes 19.5 -StaleMinutes 180 -SuspectMinutes 45 `
    -ComposerText 'keep going' -PaneState 'idle' -BackgroundPending 0
Assert 'AI2 the same pane with no task outstanding is still stalled (composer-idle)' `
    ($aiBare.Stalled -and $aiBare.Clock -eq 'composer-idle')
$aiIdle = Resolve-LoopStallVerdict -TurnAgeMinutes 60 -StaleMinutes 180 -SuspectMinutes 45 `
    -ComposerText '' -PaneState 'idle' -BackgroundPending 1
Assert 'AI3 the idle arm defers to an outstanding task too' (-not $aiIdle.Stalled)
# A task that never reports back must not hold the loop forever.
$aiBack = Resolve-LoopStallVerdict -TurnAgeMinutes 200 -StaleMinutes 180 -SuspectMinutes 45 `
    -ComposerText 'keep going' -PaneState 'idle' -BackgroundPending 3
Assert 'AI4 past the backstop an outstanding task excuses nothing' `
    ($aiBack.Stalled -and $aiBack.Clock -eq 'turn')

# The transcript reader, on the real line shapes Claude Code writes: a
# backgrounded command, a background agent, the notification that ends one, and
# a line that only QUOTES a launch (escaped quotes - a turn grepping an older
# transcript), which must not count.
$aiLines = @(
    '{"type":"user","toolUseResult":{"stdout":"","stderr":"","interrupted":false,"backgroundTaskId":"b03svkhsd"}}',
    '{"type":"user","toolUseResult":{"isAsync":true,"status":"async_launched","agentId":"a28a9a7eb64579a1b"}}',
    '{"type":"queue-operation","operation":"enqueue","content":"<task-notification>\n<task-id>a28a9a7eb64579a1b</task-id>\n<status>completed</status>"}',
    '{"type":"user","message":{"content":[{"type":"tool_result","content":"{\"toolUseResult\":{\"backgroundTaskId\":\"bquoted01\"}}"}]}}'
)
$aiPend = @(Get-LoopPendingBackgroundTasksFromLines -Lines $aiLines)
Assert 'AI5 only the un-notified launch is pending (agent notified, quoted launch ignored)' `
    ($aiPend.Count -eq 1 -and $aiPend[0] -eq 'b03svkhsd')
$aiDone = @(Get-LoopPendingBackgroundTasksFromLines -Lines ($aiLines +
    '{"type":"user","message":{"role":"user","content":"<task-notification>\n<task-id>b03svkhsd</task-id>\n<status>killed</status>"}}'))
Assert 'AI6 a notification of any status ends the wait' ($aiDone.Count -eq 0)
$aiFile = Join-Path $env:TEMP "go-loop-guard-ai-$PID.jsonl"
[System.IO.File]::WriteAllLines($aiFile, [string[]]$aiLines)
# An empty tasks root: no output file for any id, so every probe answers
# 'unknown' and the T1711 waiver stands exactly as before T2717.
$aiRoot = Join-Path $env:TEMP "go-loop-guard-ai-root-$PID"
[void][System.IO.Directory]::CreateDirectory($aiRoot)
$aiRead = @(Get-LoopPendingBackgroundTasks -TranscriptPath $aiFile -TasksRoot $aiRoot)
$aiMissing = @(Get-LoopPendingBackgroundTasks -TranscriptPath (Join-Path $env:TEMP 'no-such-transcript.jsonl') -TasksRoot $aiRoot)
Assert 'AI7 the IO half reads a file to the same answer' ($aiRead.Count -eq 1 -and $aiRead[0] -eq 'b03svkhsd')
Assert 'AI8 an unreadable transcript waits on nothing (the pre-T1711 behavior)' ($aiMissing.Count -eq 0)

# --- AI9-AI13. a lost notification no longer holds the loop (T2717) ---
# WHY. Four stalls on 2026-11-04/05 sat 1.5-2.5h at `bg=1..3` with no harness
# process on the box: the notification was lost and the waiver trusted the
# transcript until the 180m backstop. The output file Claude Code writes each
# backgrounded command to is the evidence: held open while the command runs,
# free once it ends. Fixture layout is the real one,
# <root>\<project>\<session>\tasks\<id>.output.
$aiTasks = Join-Path $aiRoot 'proj01\sess01\tasks'
[void][System.IO.Directory]::CreateDirectory($aiTasks)
$aiOut = Join-Path $aiTasks 'b03svkhsd.output'
[System.IO.File]::WriteAllText($aiOut, 'harness output')
$aiDeadState = Test-LoopBackgroundTaskLive -Id 'b03svkhsd' -TasksRoot $aiRoot
$aiDeadPend = @(Get-LoopPendingBackgroundTasks -TranscriptPath $aiFile -TasksRoot $aiRoot)
Assert "AI9 an output file nobody is writing reads dead (got '$aiDeadState')" ($aiDeadState -eq 'dead')
Assert "AI10 and a dead task is no longer pending, so the waiver lifts (got $($aiDeadPend.Count))" ($aiDeadPend.Count -eq 0)
# Teeth: the SAME file with a writer holding it - the running command - is live
# and still waits. Without this arm AI10 passes on a probe that calls everything dead.
$aiHold = [System.IO.File]::Open($aiOut, 'Open', 'Write', 'ReadWrite')
try {
    $aiLiveState = Test-LoopBackgroundTaskLive -Id 'b03svkhsd' -TasksRoot $aiRoot
    $aiLivePend = @(Get-LoopPendingBackgroundTasks -TranscriptPath $aiFile -TasksRoot $aiRoot)
} finally { $aiHold.Dispose() }
Assert "AI11 an output file a writer still holds reads live (got '$aiLiveState')" ($aiLiveState -eq 'live')
Assert "AI12 and a live task still holds the waiver (got $($aiLivePend.Count))" `
    ($aiLivePend.Count -eq 1 -and $aiLivePend[0] -eq 'b03svkhsd')
$aiStates = @(Get-LoopBackgroundTaskStates -TranscriptPath $aiFile -TasksRoot $aiRoot)
$aiNone = Test-LoopBackgroundTaskLive -Id 'bnosuchid' -TasksRoot $aiRoot
Assert "AI13 the states list names the dead task, and an id with no file is unknown, not dead (got '$aiNone')" `
    ($aiStates.Count -eq 1 -and $aiStates[0].State -eq 'dead' -and $aiNone -eq 'unknown')

# --- AI14-AI21. a HELD file can still be a finished task (T2805) ---
# WHY. Three stalls on 2026-11-07/08 sat 2-2.5h at `bg=1 bgdead=0` over sweeps
# that had finished: the output file was held by the tool host (no child, no
# CPU, never exiting) and by an ORPHANED Start-Job worker that had inherited
# the host's handles - so the host never saw EOF and the notification never
# came. The decision is scored pure first, one arm per condition, each with a
# fixture that differs from the hung one in exactly that condition.
$hT0 = Get-Date '2026-11-08T10:00:00'
$hProcs = @(
    @{ Pid = 100; Parent = 1;   Name = 'claude.exe';     CommandLine = 'claude';  Created = $hT0 },
    @{ Pid = 1;   Parent = 0;   Name = 'explorer.exe';   CommandLine = '';        Created = $hT0.AddDays(-1) },
    @{ Pid = 200; Parent = 100; Name = 'cmd.exe';        CommandLine = 'cmd /c';  Created = $hT0.AddMinutes(1) },
    @{ Pid = 300; Parent = 200; Name = 'powershell.exe'; CommandLine = 'powershell -Command x'; Created = $hT0.AddMinutes(1) },
    @{ Pid = 301; Parent = 300; Name = 'conhost.exe';    CommandLine = 'conhost'; Created = $hT0.AddMinutes(1) },
    # The orphan: its parent 999 is gone.
    @{ Pid = 400; Parent = 999; Name = 'powershell.exe'; CommandLine = '"C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe" -Version 5.1 -s -NoLogo -NoProfile'; Created = $hT0.AddMinutes(30) }
)
$hCpu0 = @{ 200 = 0; 300 = 0 }
$hV = Resolve-LoopHeldTaskHung -HolderPids @(200, 300, 400) -Procs $hProcs -CpuDeltaMs $hCpu0
Assert "AI14 idle childless host + an orphaned holder reads hung (got $($hV.Hung): $($hV.Why))" `
    ($hV.Hung -and @($hV.Orphans) -contains 400)
$hV = Resolve-LoopHeldTaskHung -HolderPids @(200, 300) -Procs $hProcs -CpuDeltaMs $hCpu0
Assert "AI15 no orphaned holder is never hung - a host waiting in-process is a real wait (got $($hV.Hung))" (-not $hV.Hung)
$hKid = @{ Pid = 500; Parent = 300; Name = 'powershell.exe'; CommandLine = 'powershell -File sweep.ps1'; Created = $hT0.AddMinutes(2) }
$hV = Resolve-LoopHeldTaskHung -HolderPids @(200, 300, 400) -Procs ($hProcs + $hKid) -CpuDeltaMs $hCpu0
Assert "AI16 a host with a live native child is still running (got $($hV.Hung): $($hV.Why))" (-not $hV.Hung)
$hV = Resolve-LoopHeldTaskHung -HolderPids @(200, 300, 500, 400) -Procs ($hProcs + $hKid) -CpuDeltaMs @{ 200 = 0; 300 = 0; 500 = 0 }
Assert "AI16b three live holders - a command tree - is never hung (got $($hV.Hung): $($hV.Why))" (-not $hV.Hung)
$hV = Resolve-LoopHeldTaskHung -HolderPids @(200, 300, 400) -Procs $hProcs -CpuDeltaMs @{ 200 = 0; 300 = 15.6 }
Assert "AI17 a host still using CPU is still working (got $($hV.Hung))" (-not $hV.Hung)
$hV = Resolve-LoopHeldTaskHung -HolderPids @(200, 300, 400) -Procs $hProcs -CpuDeltaMs @{ 200 = 0 }
Assert "AI18 a host whose CPU could not be read is not hung - unread is never evidence (got $($hV.Hung))" (-not $hV.Hung)
# Pid reuse: the orphan's parent pid is alive again, as a YOUNGER process.
$hReused = @($hProcs | Where-Object { $_.Pid -ne 400 }) + @(
    @{ Pid = 400; Parent = 600; Name = 'powershell.exe'; CommandLine = '-s -NoLogo -NoProfile'; Created = $hT0.AddMinutes(30) },
    @{ Pid = 600; Parent = 1; Name = 'notepad.exe'; CommandLine = 'notepad'; Created = $hT0.AddHours(5) })
$hV = Resolve-LoopHeldTaskHung -HolderPids @(200, 300, 400) -Procs $hReused -CpuDeltaMs $hCpu0
Assert "AI18b a parent pid reused by a younger process still counts as gone (got $($hV.Hung))" $hV.Hung
Assert 'AI18c the job-worker shape is recognised, and an ordinary powershell is not' `
    ((Test-LoopJobWorkerCommandLine '"C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe" -Version 5.1 -s -NoLogo -NoProfile') -and
     -not (Test-LoopJobWorkerCommandLine 'powershell.exe -NoProfile -File scripts\x.ps1 -s'))
$hOrph = @(Get-LoopOrphanJobWorkers -Procs $hProcs -MinAgeSeconds 120 -Now $hT0.AddHours(1))
$hYoung = @(Get-LoopOrphanJobWorkers -Procs $hProcs -MinAgeSeconds 120 -Now $hT0.AddMinutes(31))
Assert "AI18d the reaper picks the orphaned worker only, and never one younger than its age bar (got $($hOrph.Count)/$($hYoung.Count))" `
    ($hOrph.Count -eq 1 -and $hOrph[0].Pid -eq 400 -and $hYoung.Count -eq 0)
$hSel = @(Select-LoopPendingBackgroundTaskIds -States @(
    @{ Id = 'l1'; State = 'live' }, @{ Id = 'u1'; State = 'unknown' },
    @{ Id = 'd1'; State = 'dead' }, @{ Id = 'h1'; State = 'hung' }, $null))
Assert "AI18e the waiver selector keeps live and unknown, drops dead and hung (got $($hSel -join ','))" `
    (($hSel -join ',') -eq 'l1,u1')

# The real shape, end to end. Host A (our child, so never an orphan) writes to
# the task's output file and captures native child B's output through a pipe;
# B starts a grandchild J that inherits every inheritable handle, and B is then
# killed. J holds A's file AND B's pipe, so A blocks forever - exactly the
# 2026-11-07 tool host. J is given a Start-Job worker's command-line tail so the
# reaper's real selector picks it: a genuine Start-Job worker built here exits
# with its parent (measured while writing this), and the box's 62 survived for a
# reason that is still open (T2850), so the fixture builds the surviving
# state directly rather than depending on that reason.
$hId = 'bhung2805'
$hOut = Join-Path $aiTasks "$hId.output"
[System.IO.File]::WriteAllLines($aiFile, [string[]]@(
    "{`"type`":`"user`",`"toolUseResult`":{`"stdout`":`"`",`"backgroundTaskId`":`"$hId`"}}"))
$hInner = ('$psi = New-Object System.Diagnostics.ProcessStartInfo ''powershell.exe'', ''-NoProfile -Command "Start-Sleep 900;#" -s -NoLogo -NoProfile''; ' +
           '$psi.UseShellExecute = $false; [void][System.Diagnostics.Process]::Start($psi); Start-Sleep 900')
$hCmd = "`$o = & powershell.exe -NoProfile -EncodedCommand $([Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($hInner))); 'host-done'"
$hA = Start-Process powershell.exe -PassThru -WindowStyle Hidden -RedirectStandardOutput $hOut `
    -ArgumentList @('-NoProfile', '-EncodedCommand', [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($hCmd)))
$hB = $null; $hJ = $null
$hDeadline = (Get-Date).AddSeconds(45)
while ((Get-Date) -lt $hDeadline -and -not $hJ) {
    Start-Sleep -Milliseconds 500
    if (-not $hB) { $hB = Get-CimInstance Win32_Process -Filter "ParentProcessId=$($hA.Id) AND Name='powershell.exe'" | Select-Object -First 1 }
    if ($hB) { $hJ = Get-CimInstance Win32_Process -Filter "ParentProcessId=$($hB.ProcessId) AND Name='powershell.exe'" | Select-Object -First 1 }
}
try {
    Assert "AI19 fixture: the host, its child and the job worker all started (A=$($hA.Id) B=$($hB.ProcessId) J=$($hJ.ProcessId))" `
        ($hB -and $hJ -and (Test-LoopJobWorkerCommandLine $hJ.CommandLine))
    $hLive = @(Get-LoopBackgroundTaskStates -TranscriptPath $aiFile -TasksRoot $aiRoot)
    Assert "AI19b teeth: while B runs the task is live, not hung (got '$($hLive[0].State)')" `
        ($hLive.Count -eq 1 -and $hLive[0].State -eq 'live')
    Stop-Process -Id $hB.ProcessId -Force -ErrorAction SilentlyContinue
    # Poll until the judgement settles (T3346). One read is a 1s CPU sample plus
    # a Restart Manager query, and on a loaded box (a parallel sweep) either can
    # read 'live' once - a stray CPU tick, an unread holder list. That is the
    # safe direction the watchdog re-asks next tick, so the fixture re-asks too,
    # and every unsettled read's reason goes into the message.
    $hHung = @(); $hSeen = @()
    $hDeadline = (Get-Date).AddSeconds(20)
    do {
        Start-Sleep -Seconds 1
        $hHung = @(Get-LoopBackgroundTaskStates -TranscriptPath $aiFile -TasksRoot $aiRoot)
        if ($hHung.Count -eq 1 -and $hHung[0].State -eq 'hung') { break }
        $hSeen += "'$($hHung[0].State)'$(if ($hHung[0].Why) { ": $($hHung[0].Why)" })"
    } while ((Get-Date) -lt $hDeadline)
    $hNote = if ($hSeen.Count) { "; unsettled reads first: $($hSeen -join ' | ')" } else { '' }
    Assert "AI20 with B gone the host is held open only by the orphaned worker: hung (got '$($hHung[0].State)': $($hHung[0].Why)$hNote)" `
        ($hHung.Count -eq 1 -and $hHung[0].State -eq 'hung' -and @($hHung[0].Orphans) -contains [int]$hJ.ProcessId)
    # From the SAME snapshot AI20 judged - a second snapshot is a second sample
    # and was the whole flake (got 1 twice, 2026-11-21 and 11-25).
    $hPend = @(Select-LoopPendingBackgroundTaskIds -States $hHung)
    Assert "AI20b and a hung task no longer holds the waiver (got $($hPend.Count))" ($hPend.Count -eq 0)
    # The wrapper the supervisors call composes the same two halves; asked once
    # more here so its wiring stays scored end to end, re-asked like AI20.
    $hPend2 = @('x')
    for ($hTry = 0; $hTry -lt 5 -and $hPend2.Count -ne 0; $hTry++) {
        $hPend2 = @(Get-LoopPendingBackgroundTasks -TranscriptPath $aiFile -TasksRoot $aiRoot)
    }
    Assert "AI20b2 Get-LoopPendingBackgroundTasks agrees: nothing pending (got $($hPend2.Count) after $hTry read(s))" ($hPend2.Count -eq 0)
    Assert 'AI20c the host really is stuck - it has not exited' (-not $hA.HasExited)
    $hKilled = @(Stop-LoopOrphanJobWorkers -MinAgeSeconds 0)
    Assert "AI21 the reaper kills the orphaned worker (killed: $($hKilled -join ','))" ($hKilled -contains [int]$hJ.ProcessId)
    $hExited = $hA.WaitForExit(15000)
    $hAfter = Test-LoopBackgroundTaskLive -Id $hId -TasksRoot $aiRoot
    Assert "AI21b and the host exits by itself once the leaked handles go, freeing the file (exited=$hExited, state '$hAfter')" `
        ($hExited -and $hAfter -eq 'dead' -and ((Get-Content -LiteralPath $hOut -Raw) -match 'host-done'))
} catch {
    "  FAIL AI19-AI21 the end-to-end hung-host fixture threw: $($_.Exception.Message)"
    $script:failures++
} finally {
    foreach ($hp in @($hA.Id, $hB.ProcessId, $hJ.ProcessId)) {
        if ($hp) { Stop-Process -Id $hp -Force -ErrorAction SilentlyContinue }
    }
}
Remove-Item $aiFile -Force -ErrorAction SilentlyContinue
Remove-Item -LiteralPath $aiRoot -Recurse -Force -ErrorAction SilentlyContinue

# --- the watchdog acts on it ---
Remove-Item $lock, $state -Force -ErrorAction SilentlyContinue
$bbProc = Start-Sleeper; $sleepers += $bbProc
Lock-Run @('acquire', '-PaneId', 'PANE-BB', '-ClaudePid', $bbProc.Id) | Out-Null
# Fresh transcript and fresh heartbeat - this fixture is HELD by every liveness
# measure there is. Only the turn is old.
$L = Read-LockFile
$L.turn_started = (Get-Date).AddMinutes(-200).ToString('o')
Write-LockFile $L
Assert 'BB16 the lock still reads held - no liveness signal is stale' `
    ((Lock-Run @('status', '-PaneId', 'PANE-BB')).Out -match '^held')
$r = Dog-Run @('-DryRun')
# Either last resort is a re-entry, and this arm's subject is the DECISION, not
# which one. The pick is `new-window` when an app answers and `launch-app` when
# none does (T849, covered by H11), and that depends on the section-I debug app
# still being alive this late in the run: on 2026-09-23 a concurrent acceptance
# script's clean-slate reset killed it, and BB17 went red over a decision that
# was right (T1715). BB20 is still the teeth - same fixture, ACTION none.
Assert 'BB17 a held lock whose turn has not completed is re-entered anyway' `
    ($r.Out -match 'ACTION (new-window|launch-app)')
Assert 'BB18 and the log names the clock it decided on' ($r.Out -match 'STALLED\(by=turn\)')
Assert 'BB19 and the number, so a wrong call is auditable' `
    ($r.Out -match 'no turn has completed for 200' -and $r.Out -match 'turn_age=200\.\d+m\(limit=180m\)')
# Teeth, the AA1b way: the SAME fixture with the turn gate widened out of the
# way does nothing at all. Without this arm BB17 passes on any unrelated
# staleness - which is how a gate that cannot fail ships looking like one that can.
$r = Dog-Run @('-DryRun', '-TurnStaleMinutes', '100000', '-TurnSuspectMinutes', '100000')
Assert 'BB20 widening the turn gate makes the same fixture healthy again' `
    ($r.Out -match 'ACTION none' -and $r.Out -match 'healthy:')
Assert 'BB21 and the healthy line carries both clocks, not just the pulse' `
    ($r.Out -match 'healthy:.*age=[\d.]+m\(by=\w+\).*turn_age=200\.\d+m')
# The safe direction: between the suspect bar and the backstop, a composer the
# watchdog cannot read is never treated as full. "Could not see the pane" must
# not be the thing that types into it.
$r = Dog-Run @('-DryRun', '-TurnStaleMinutes', '100000', '-TurnSuspectMinutes', '45')
Assert 'BB22 an unreadable composer does not count as unsent text' `
    ($r.Out -match 'ACTION none' -and $r.Out -match 'healthy:')
# And the log SAYS what it saw, so the next miss is readable in the log rather
# than only in the limit it chose (T1370). On 2026-09-05 `limit=180m` was the
# only evidence that the composer had been read as empty.
Assert 'BB22b and the healthy line names the observation, not just the clocks' `
    ($r.Out -match 'healthy:.*composer=none session=unknown')
Assert 'BB22c and how many of its own background tasks the session is waiting on (T1711)' `
    ($r.Out -match 'healthy:.*session=unknown bg=\d+ bgdead=\d+ bghung=\d+ probed=')

# --- BB23-BB34. is the session WORKING, or merely present? (T1370) ---------
#
# BB3d already refused the status line's `/rc` as pending text, and it was
# right: on this box EVERY pane carries a right-aligned slash-command
# indicator - `/rc` on a healthy pane mid-turn, `/rc failed` on another - so it
# is a record of the last command, not input waiting to be sent. That is also
# why the composer arm did not fire on 2026-09-05: the composer really WAS
# empty. An API transport error truncated the turn before anything was typed.
#
# So the discriminator that shape needs is not "is there text" but "is Claude
# working". A Claude Code TUI in flight renders a spinner with the elapsed time
# directly above the composer; an idle one renders nothing there. Idle plus a
# turn clock that has not moved is a stalled turn, whatever the composer holds.
$bbSpin = '  ' + ([string][char]0x2733) + ' Whirlpooling' + ([string][char]0x2026) +
          ' (3m 1s ' + ([string][char]0x00B7) + ' ' + ([string][char]0x2193) +
          ' 6.3k tokens ' + ([string][char]0x00B7) + ' thought for 25s)'
$bbStatus = 'ctx: 117k/1000k (12%) | files: 1 changed | v2.1.251 (Opus 5 (1M context))                  /rc'
function BBLivePane([string[]]$Body) {
    return ((@('* Read(go.md)', '') + $Body + @(
        "$bbRule> ",
        "$bbRule  $bbStatus",
        '  users/dzearing/windows-amd64 | D:\git\ghoztty',
        '  ' + ([string][char]0x23F5) + ' bypass permissions on - 7 shells'
    )) -join "`r`n")
}
# Measured off the loop's own pane 2026-09-05 17:20 while this task was being
# worked - a turn demonstrably in flight.
$bbWorking = BBLivePane @($bbSpin, '  Tip: Use /btw to ask a quick side question')
# And the 2026-09-05 15:45 stall: same chrome, same status-line `/rc`, no
# spinner, and the transport error that ended the turn still on screen.
$bbIdle = BBLivePane @(
    '  The response stopped arriving. The response above may be incomplete.',
    '')
Assert 'BB23 a pane with the elapsed-time spinner is working' `
    ((Get-PaneWorkingState -Tail $bbWorking) -eq 'working')
Assert 'BB24 the 2026-09-05 pane - same chrome, no spinner - is idle' `
    ((Get-PaneWorkingState -Tail $bbIdle) -eq 'idle')
# The composer arm's own reading of that pane, which is what made the miss
# invisible: it is empty, and correctly so.
Assert 'BB25 and its composer really is empty, so the composer arm was right' `
    ((Get-PaneComposerText -Tail $bbIdle) -eq '')
# Safe direction everywhere else: "I cannot see a Claude composer" is never
# "the session is idle", because idle is the answer that types into a pane.
Assert 'BB26 a pane with no composer at all is unknown, not idle' `
    ((Get-PaneWorkingState -Tail "D:\git\ghoztty>") -eq 'unknown')
Assert 'BB27 an empty read is unknown, not idle' ((Get-PaneWorkingState -Tail '') -eq 'unknown')
# The spinner only counts where it lives - just above the composer. One left
# behind in the scrollback must not report a dead session as working.
Assert 'BB28 a spinner far up the scrollback is out of the window' `
    ((Get-PaneWorkingState -Tail (BBLivePane (@($bbSpin) + (1..14 | ForEach-Object { "  line $_" })))) -eq 'idle')
# The other spinner shape, early in a turn before any tokens have arrived.
Assert 'BB29 the early-turn spinner counts too' `
    ((Get-PaneWorkingState -Tail (BBLivePane @('  ' + ([string][char]0x2733) + ' Herding' + ([string][char]0x2026) + ' (7s ' + ([string][char]0x00B7) + ' esc to interrupt)'))) -eq 'working')

# --- the verdict's third arm ---
$bbStuck = Resolve-LoopStallVerdict -TurnAgeMinutes 67 -StaleMinutes 180 -SuspectMinutes 45 `
    -ComposerText '' -PaneState 'idle'
Assert 'BB30 the 2026-09-05 shape - idle session, empty composer, turn unmoved - is stalled' `
    ($bbStuck.Stalled -and $bbStuck.Clock -eq 'idle')
Assert 'BB31 and it names the 67 minutes it decided on' ($bbStuck.Why -match '67')
# The gate that protects a slow build: working is working, however long it runs.
$bbBusy = Resolve-LoopStallVerdict -TurnAgeMinutes 152 -StaleMinutes 180 -SuspectMinutes 45 `
    -ComposerText '' -PaneState 'working'
Assert 'BB32 a long turn that is still working is left alone' (-not $bbBusy.Stalled)
$bbIdleEarly = Resolve-LoopStallVerdict -TurnAgeMinutes 10 -StaleMinutes 180 -SuspectMinutes 45 `
    -ComposerText '' -PaneState 'idle'
Assert 'BB33 an idle pane early in a turn is between turns, not a stall' (-not $bbIdleEarly.Stalled)
$bbBlind = Resolve-LoopStallVerdict -TurnAgeMinutes 152 -StaleMinutes 180 -SuspectMinutes 45 `
    -ComposerText '' -PaneState 'unknown'
Assert 'BB34 a pane the probe could not classify is not nudged' (-not $bbBlind.Stalled)

# --- BB35-BB42. do we still RECOGNISE the composer? (T1320) ----------------
#
# Every fixture above is a picture this repo drew, so a Claude Code chrome
# change that moved the marker would read every live pane as an EMPTY composer
# and leave all of them green. The shape is therefore its own answer -
# recognised / unrecognised / blind - and the claim reports it off the loop's
# own live pane every turn. These arms pin the classifier and the report line,
# including the red one, against a chrome it must NOT recognise.
#
# The chrome measured off the loop's own pane 2026-10-24 (Claude Code v2.1.306,
# 92 columns): the same full-width rule, but the marker is now `>` + U+00A0.
$bbRule92 = ([string][char]0x2500) * 92
# Every concatenated element is parenthesised: in an array literal the comma
# binds tighter than `+`, which silently re-shapes the fixture otherwise.
$bbLive1024 = (@(
    ('  ' + ([string][char]0x2733) + ' Bootstrapping' + ([string][char]0x2026) + ' (1m 59s ' + ([string][char]0x00B7) + ' 2.3k tokens)'),
    '  Tip: Use /btw to ask a quick side question without interrupting',
    ("$bbRule92>" + ([string][char]0x00A0)),
    "$bbRule92  ctx: 120k/1000k (12%) | files: 1 changed | v2.1.306",
    '  users/dzearing/windows-amd64 | D:\git\ghoztty'
) -join "`r`n")
Assert 'BB35 the 2026-10-24 live chrome is recognised' ((Get-PaneComposerShape -Tail $bbLive1024) -eq 'recognised')
Assert 'BB36 and its NBSP-marked composer reads as empty, not as text' ((Get-PaneComposerText -Tail $bbLive1024) -eq '')
Assert 'BB37 the earlier fixtures are recognised too (box, rule)' `
    ((Get-PaneComposerShape -Tail (BBPane '')) -eq 'recognised' -and (Get-PaneComposerShape -Tail $bbIdle) -eq 'recognised')
# THE drift this task exists for: a chrome that puts its marker at column 0
# (or behind a glyph the indent rule does not know). Text reads '' exactly as an
# empty composer does - which is why the shape is a separate answer.
$bbDrifted = (@(
    '* Read(go.md)',
    '',
    (([string][char]0x276F) + ' /rc'),
    '  ctx: 120k/1000k (12%) | v2.9.0'
) -join "`r`n")
Assert 'BB38 a drifted chrome reads as an empty composer (the silent miss)' ((Get-PaneComposerText -Tail $bbDrifted) -eq '')
Assert 'BB39 ...and its shape says so: unrecognised, not recognised' ((Get-PaneComposerShape -Tail $bbDrifted) -eq 'unrecognised')
Assert 'BB40 an empty read is blind, not unrecognised' ((Get-PaneComposerShape -Tail '') -eq 'blind')
$bbRed = @(Format-PaneComposerReport -Shape 'unrecognised' -Tail $bbDrifted -PaneId 'P1')
Assert 'BB41 the claim line for a drifted chrome is COMPOSER UNRECOGNISED, with the tail it saw' `
    ($bbRed[0] -match '^  COMPOSER UNRECOGNISED: pane P1' -and ($bbRed -join "`n") -match '\| # /rc')
$bbGreen = @(Format-PaneComposerReport -Shape 'recognised' -Tail $bbLive1024 -PaneId 'P1')
Assert 'BB42 and the live chrome gets the quiet line, no COMPOSER UNRECOGNISED' `
    ($bbGreen.Count -eq 1 -and $bbGreen[0] -match 'composer recognised' -and ($bbGreen -join "`n") -notmatch 'UNRECOGNISED')

# --- BB43-BB49. a SOFT-WRAPPED composer row (T4197) --------------------------
#
# Measured off the controller's read of the loop pane 2026-12-07 18:12 (Claude
# Code v2.1.332, 276 columns), mid tool call: the running tool's progress block,
# the spinner, the Tip, the right-aligned update notice, the composer rule and
# the `>`+NBSP marker all reached `+read` as ONE logical line of 2486 cells,
# because every row in it is full-width. The marker was therefore not at line
# start, the composer read `unrecognised`, the session `unknown`, and health
# went DEGRADED over a loop that was demonstrably working. Rows rebuilt here
# from that capture (temp\pane-unknown-ctl.txt, gitignored), padded to the
# measured width and joined with no newline, exactly as +read returned them.
$bbW = 276
$bbDot = [string][char]0x00B7
function BBRow([string]$s) { if ($s.Length -ge $bbW) { return $s } else { return $s + (' ' * ($bbW - $s.Length)) } }
function BBWrapPane([string]$composer, [switch]$Idle) {
    # -Idle: the same soft-wrapped chrome over a FINISHED reply - no running
    # tool (its own `(1m 0s ...` counter is a working sign too) and no spinner.
    if ($Idle) {
        $rows = @((BBRow (([string][char]0x25CF) + ' Committed and pushed; resetting context.')), (BBRow ''))
    } else {
        $rows = @(
            (BBRow (([string][char]0x25CF) + " Ack guard to T4062 and re-validate $bbDot 1m 1s")),
            (BBRow ('  ' + ([string][char]0x23BF) + '  $ powershell -NoProfile -File scripts\parity-tasks.ps1 guard-ack T4062 -Guard resize-debounce')),
            (BBRow ('     ALL PASS 16 assertions but 1' + ([string][char]0x2026) + " (1m 0s $bbDot 4 lines)")),
            (BBRow '     (ctrl+b to run in background)'),
            (BBRow '')
        )
    }
    if (-not $Idle) {
        $rows += (BBRow (([string][char]0x273B) + ' Pondering' + ([string][char]0x2026) + " (10m 54s $bbDot " + ([string][char]0x2193) + ' 13.9k tokens)'))
        $rows += (BBRow ('  ' + ([string][char]0x23BF) + ' Tip: Use /btw to ask a side question without interrupting Claude'))
    }
    $rows += (BBRow ((' ' * 235) + ([string][char]0x26A0) + " Update installed $bbDot Restart to update"))
    $rows += (([string][char]0x2500) * $bbW)
    $logical = ($rows -join '') + '>' + ([string][char]0x00A0) + $composer
    return (@(
        '  Ran 1 shell command',
        '',
        $logical,
        (([string][char]0x2500) * $bbW),
        '  ctx: 219k/1000k (22%) | files: 30 changed | v2.1.332 (Opus 5.5)',
        '  users/dzearing/windows-amd64 | D:\git\ghoztty',
        ('  ' + ([string][char]0x23F5) + ' bypass permissions on ' + $bbDot + ' 2 background tasks ' + $bbDot + ' esc to interrupt')
    ) -join "`r`n")
}
$bbWrap = BBWrapPane ''
Assert 'BB43 a composer row soft-wrapped onto a running tool block is recognised' `
    ((Get-PaneComposerShape -Tail $bbWrap) -eq 'recognised')
Assert 'BB44 ...and the spinner in that same logical line reads as working, not unknown' `
    ((Get-PaneWorkingState -Tail $bbWrap) -eq 'working')
Assert 'BB45 ...and its NBSP-marked composer is empty' ((Get-PaneComposerText -Tail $bbWrap) -eq '')
Assert 'BB46 an unsent continuation in a soft-wrapped composer row is pending text' `
    ((Get-PaneComposerText -Tail (BBWrapPane '/rc')) -eq '/rc')
Assert 'BB47 the same chrome over a finished reply is idle, not unknown' `
    ((Get-PaneWorkingState -Tail (BBWrapPane '' -Idle)) -eq 'idle')
Assert 'BB48 the last output above it is the session text, not the rule' `
    ((Get-PaneLastOutput -Tail $bbWrap) -match '^Ack guard to T4062')
# The split is at a LONG rule only, and the marker must still follow the rule
# directly: words between a rule and a `>` keep it a transcript line.
Assert 'BB49 words after a mid-line rule and before a > are not a composer' `
    ((Get-PaneComposerShape -Tail ('some output' + (([string][char]0x2500) * 60) + ' a > b')) -eq 'unrecognised')

Remove-Item $lock, $state -Force -ErrorAction SilentlyContinue

# --- CC. an external blocker is NAMED, and repetition is counted (T1483) ----
#
# WHY. Between 2026-09-09 09:46 and 2026-09-12 01:11 the loop did no work for
# 63.5 hours. Nothing failed to detect it: the watchdog logged STALLED(by=turn)
# 716 times, turn_age climbing from 604m to 3,804m, and it nudged the pane 180
# times. Every nudge was answered in under a second by:
#
#   "You've hit your monthly spend limit - raise it at claude.ai/settings/usage
#    - your weekly limit resets Sep 12, 1am (America/Los_Angeles)"
#
# and the loop came back at 01:11 because the quota reset at 01:00, not because
# the 180th nudge differed from the 179th. Two things were missing, and neither
# is the detector:
#   1. The REASON. It was machine-readable the whole time - Claude Code writes
#      that reply into the session transcript with `isApiErrorMessage: true` and
#      a `quotaLimits.resetsAt` epoch - and neither supervisor read it. The
#      health note said "read the pane before theorising"; nobody was standing
#      in front of the pane for three days.
#   2. The COUNT. 180 identical re-entries inside one unmoved turn read exactly
#      like the first one. A repetition nobody totals is a repetition nobody
#      sees.
#
# The fixture below is the real thing: entries shaped exactly like the ones in
# transcript c41566bf for 2026-09-10 12:00-13:00, quotaLimits and all.
""
"CC. the blocker is named and the repetition is counted"

$ccRoot = Join-Path $root 'blocker'
New-Item -ItemType Directory -Force $ccRoot | Out-Null
$ccBlocked = Join-Path $ccRoot 'blocked.jsonl'
$ccClear = Join-Path $ccRoot 'clear.jsonl'
$ccRecovered = Join-Path $ccRoot 'recovered.jsonl'
$ccApi = Join-Path $ccRoot 'api.jsonl'

# The measured message, written from code points so this file stays ASCII (the
# real one carries U+00B7 separators, which is also what the classifier's
# whitespace normalisation has to survive).
$ccDot = [string][char]0x00B7
$ccLimitText = ("You've hit your monthly spend limit $ccDot raise it at " +
    "claude.ai/settings/usage?from=cc_cli_limit_message $ccDot your weekly limit resets " +
    'Sep 12, 1am (America/Los_Angeles)')
# 1789200000 = 2026-09-12 01:00 America/Los_Angeles, the instant the loop
# actually came back. The prose and the epoch are both in the real entry.
$ccResetEpoch = 1789200000
$ccResetLocal = ([datetimeoffset]::FromUnixTimeSeconds($ccResetEpoch)).LocalDateTime.ToString('yyyy-MM-dd HH:mm')

function CCEntry($type, $text, [switch]$ApiError, [int]$Resets) {
    $o = [ordered]@{
        type      = $type
        timestamp = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ss.fffZ')
        message   = [ordered]@{ role = $type; content = @([ordered]@{ type = 'text'; text = $text }) }
    }
    if ($ApiError) { $o['isApiErrorMessage'] = $true }
    if ($Resets) { $o['quotaLimits'] = [ordered]@{ status = 'rejected'; resetsAt = $Resets } }
    return ($o | ConvertTo-Json -Depth 6 -Compress)
}

# The exact 20-minute cycle the log shows, three times over: the nudge arrives,
# the answer is the limit, nothing happens.
$ccNudge = 'Before starting any task, run /reset-context read go.md and go'
$ccBlockedLines = @()
foreach ($i in 1..3) {
    $ccBlockedLines += (CCEntry 'user' $ccNudge)
    $ccBlockedLines += (CCEntry 'assistant' $ccLimitText -ApiError -Resets $ccResetEpoch)
}
Set-Content -LiteralPath $ccBlocked -Encoding utf8 -Value ($ccBlockedLines -join "`n")
# A session doing ordinary work.
Set-Content -LiteralPath $ccClear -Encoding utf8 -Value ((@(
    (CCEntry 'user' 'read go.md and go'),
    (CCEntry 'assistant' 'Claiming the loop.')) -join "`n"))
# The same blocker, followed by a turn that worked - which is what 01:11 looked
# like, and must NOT read as blocked.
Set-Content -LiteralPath $ccRecovered -Encoding utf8 -Value ((@(
    (CCEntry 'assistant' $ccLimitText -ApiError -Resets $ccResetEpoch),
    (CCEntry 'user' $ccNudge),
    (CCEntry 'assistant' 'Claiming the loop.')) -join "`n"))
# The OTHER shape this classifier meets - transient, no quota, worth retrying.
Set-Content -LiteralPath $ccApi -Encoding utf8 -Value (CCEntry 'assistant' 'API Error: 529 Overloaded' -ApiError)

$ccBlock = Resolve-LoopBlocker -TranscriptPath $ccBlocked
Assert 'CC1 the measured 2026-09-10 rejection is classified as a usage limit' `
    ($ccBlock.Blocked -and $ccBlock.Kind -eq 'usage-limit' -and $ccBlock.Source -eq 'transcript')
Assert 'CC2 and it quotes the sentence, so the log needs no second lookup' `
    ($ccBlock.Why -match 'monthly spend limit')
Assert 'CC3 and it names the instant the loop actually came back, from the epoch' `
    ($ccBlock.ResetsAt -eq $ccResetLocal)
Assert 'CC4 a working session is not blocked' `
    (-not (Resolve-LoopBlocker -TranscriptPath $ccClear).Blocked)
# THE false positive that would park the supervisor forever: an error the
# session has already recovered from. Only the newest answer counts.
Assert 'CC5 a blocker the session has since recovered from is history, not a blocker' `
    (-not (Resolve-LoopBlocker -TranscriptPath $ccRecovered).Blocked)
$ccApiV = Resolve-LoopBlocker -TranscriptPath $ccApi
Assert 'CC6 a transport error is api-error, not a quota - the two need different answers' `
    ($ccApiV.Blocked -and $ccApiV.Kind -eq 'api-error')
Assert 'CC7 a transcript that does not exist answers "not blocked" rather than throwing' `
    (-not (Resolve-LoopBlocker -TranscriptPath (Join-Path $ccRoot 'nope.jsonl')).Blocked)
Assert 'CC8 no transcript at all is the same' `
    (-not (Resolve-LoopBlocker -TranscriptPath '').Blocked)
# The fallback for a lock with no transcript field: the same sentence is on the
# SCREEN, so a supervisor that can see the pane is never blind.
$ccPane = Resolve-LoopBlocker -TranscriptPath '' -PaneTail ("* Read(go.md)`r`n" + $ccLimitText)
Assert 'CC9 the pane carries the same sentence, and is read when the transcript cannot be' `
    ($ccPane.Blocked -and $ccPane.Kind -eq 'usage-limit' -and $ccPane.Source -eq 'pane')
Assert 'CC10 and it recovers the reset from the prose when there is no epoch' `
    ($ccPane.ResetsAt -match 'Sep 12')
# The pane arm must MATCH, never assume: an ordinary screen is not a blocker.
Assert 'CC11 an ordinary pane is not a blocker' `
    (-not (Resolve-LoopBlocker -TranscriptPath '' -PaneTail 'PS> git status').Blocked)

# --- the watchdog says it -------------------------------------------------
Remove-Item $lock, $state -Force -ErrorAction SilentlyContinue
$ccProc = Start-Sleeper; $sleepers += $ccProc
Lock-Run @('acquire', '-PaneId', 'PANE-CC', '-ClaudePid', $ccProc.Id, '-TranscriptPath', $ccBlocked) | Out-Null
$L = Read-LockFile
$L.turn_started = (Get-Date).AddMinutes(-3800).ToString('o')
Write-LockFile $L
$r = Dog-Run @('-DryRun')
Assert 'CC12 the 63-hour shape still re-enters - naming the blocker must not stop the retry' `
    ($r.Out -match 'ACTION ')
Assert 'CC13 and the decision line now says WHY the turn is not moving' `
    ($r.Out -match 'BLOCKED\(usage-limit, by=transcript\)')
Assert 'CC14 and names when it clears, which is the one fact that predicts recovery' `
    ($r.Out -match [regex]::Escape($ccResetLocal))
# The negative control for CC13: the identical fixture with a working session
# must produce no BLOCKED line at all. Without this arm CC13 passes against a
# watchdog that prints the word unconditionally.
$L.transcript = $ccClear
Write-LockFile $L
$r = Dog-Run @('-DryRun')
Assert 'CC15 a stalled-but-unblocked loop prints no blocker line' `
    ($r.Out -match 'ACTION ' -and $r.Out -notmatch 'BLOCKED\(')

# --- the repetition is counted --------------------------------------------
# Replay of the real 2026-09-09..12 shape by its own numbers: 180 re-entries
# inside ONE turn that never completes. Seeded into the watchdog's state rather
# than performed, because performing them means 180 real `+new-window` calls
# against the user's terminal - and what is under test is the COUNT, which the
# watchdog reads from that file on every tick.
$L.transcript = $ccBlocked
Write-LockFile $L
$ccTurnKey = Get-LoopTurnKey (Read-LockFile)
Assert 'CC16 the turn key is the turn-start instant, so it moves only when a turn completes' `
    ($ccTurnKey -eq ("started=" + [string](Read-LockFile).turn_started))
function CCSeed([int]$n, [string]$key) {
    Set-Content -LiteralPath $state -Encoding utf8 -Value (@{
        last_action = 'nudge'
        last_action_at = (Get-Date).AddHours(-1).ToString('o')
        recovery_turn_key = $key
        recovery_ineffective = $n
        recovery_blocked = $true
        recovery_blocked_kind = 'usage-limit'
        recovery_blocked_why = $ccLimitText
    } | ConvertTo-Json -Depth 4)
}
CCSeed 180 $ccTurnKey
$r = Dog-Run @('-DryRun')
Assert 'CC17 the 180 re-entries of 2026-09-09..12 escalate into one countable line' `
    ($r.Out -match 'RECOVERY INEFFECTIVE: 180 re-entries')
Assert 'CC18 and it names the blocker as the reason, rather than sending a reader to the pane' `
    ($r.Out -match 'Typing cannot clear it')
# Teeth: below the limit the same fixture stays quiet. Without this arm CC17
# passes against a watchdog that shouts on every tick, which is the same thing
# as never shouting.
CCSeed 1 $ccTurnKey
$r = Dog-Run @('-DryRun')
Assert 'CC19 one re-entry is ordinary maintenance and is not shouted about' `
    ($r.Out -notmatch 'RECOVERY INEFFECTIVE')
# THE arm that keeps the counter honest: the count belongs to a TURN, so a
# completed turn clears it. Without this, one bad night leaves the watchdog
# shouting forever.
CCSeed 180 'started=some-older-turn'
$r = Dog-Run @('-DryRun')
Assert 'CC20 a count from a turn that has since completed does not carry over' `
    ($r.Out -notmatch 'RECOVERY INEFFECTIVE')
Assert 'CC21 and the pure counter agrees, keyed on the turn and nothing else' `
    ((Get-LoopIneffectiveCount -State (Get-Content $state -Raw | ConvertFrom-Json) -TurnKey $ccTurnKey) -eq 0)
CCSeed 7 $ccTurnKey
Assert 'CC22 while a matching turn reads its count back' `
    ((Get-LoopIneffectiveCount -State (Get-Content $state -Raw | ConvertFrom-Json) -TurnKey $ccTurnKey) -eq 7)
# And the wiring: every action the watchdog can take has to advance the count,
# or the seeded arms above are measuring a number nothing writes.
$ccDogSrc = Get-Content $dogScript -Raw
# Four since T849 split the last resort in two: `new-window` when an app is
# answering, `launch-app` when none is. A new action that forgets this line is
# an action whose repetitions are invisible, which is the failure CC17 exists
# to catch - so this count is meant to go red when one is added, and the fix is
# to wire the new arm up, not to raise the number.
Assert 'CC23 all four re-entry actions advance the count' `
    (([regex]::Matches($ccDogSrc, 'Add-Ineffective \$turnKey \$blocker')).Count -eq 4)

# --- health says it too ---------------------------------------------------
# AF's rule, applied to the new fact: the actor and the observer must not reach
# different conclusions about one session.
$L = Read-LockFile
$L.turn_started = (Get-Date).AddMinutes(-3800).ToString('o')
$L.transcript = $ccBlocked
Write-LockFile $L
function CCHealth([switch]$AsJson) {
    $a = @('-Repo', $Repo, '-LockPath', $lock, '-NoPaneProbe')
    if ($AsJson) { $a += '-Json' }
    return (& powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $Repo 'scripts\go-loop-health.ps1') @a 2>&1 |
        ForEach-Object { $_.ToString() } | Out-String)
}
$ccH = CCHealth
Assert 'CC24 the health line names the blocker where a controller actually looks' `
    ($ccH -match 'blocked=usage-limit')
Assert 'CC25 and the note explains that nudging cannot clear it' `
    ($ccH -match 'BLOCKED\(usage-limit\)' -and $ccH -match 'monthly spend limit')
Assert 'CC26 and a blocked loop is never HEALTHY' ($ccH -match 'DEGRADED')
$ccHJson = $null
try { $ccHJson = (CCHealth -AsJson) | ConvertFrom-Json } catch { }
Assert 'CC27 -Json carries it for the dashboard' `
    ($null -ne $ccHJson -and $ccHJson.blocked -eq $true -and $ccHJson.blocked_kind -eq 'usage-limit' -and
     $ccHJson.blocked_resets_at -eq $ccResetLocal)
# The negative control for CC24-CC27, the AA1b way: the same stalled fixture
# with a working transcript reports no blocker.
$L = Read-LockFile
$L.transcript = $ccClear
Write-LockFile $L
$ccClearH = CCHealth
Assert 'CC28 an unblocked stall still reports blocked=no' `
    ($ccClearH -match 'blocked=no' -and $ccClearH -notmatch 'BLOCKED\(')
# And the wiring, AF6's way: both supervisors must go through the one
# classifier, or every assertion above is about a copy that can drift.
Assert 'CC29 health and the watchdog call the same classifier' `
    ((Get-Content (Join-Path $Repo 'scripts\go-loop-health.ps1') -Raw) -match 'Resolve-LoopBlocker' -and
     (Get-Content $dogScript -Raw) -match 'Resolve-LoopBlocker')

# --- CC30-CC51. a blocker only the USER can clear stops the typing (T2097) --
#
# WHY. 2026-10-18 06:32 to 2026-10-20 17:37: both lanes' Claude sign-in
# expired, every nudge was answered 'Login expired - Please run /login', and the
# watchdog re-entered 171 times inside one unmoved turn. CC above made it NAME
# the blocker - but a quota lifts on its own and a login never does, so naming
# it in a log nobody reads cost 2.5 days. The fixture is the measured entry from
# transcript 59a6443a (2026-10-18T13:47:30Z), `"error":"authentication_failed"`
# and U+00B7 separator included.
""
"CC30. a blocker only the user can clear stops the retries and tells them"

$ccLoginText = "Login expired $ccDot Please run /login"
function CCLoginEntry([switch]$NoErrorField) {
    $o = [ordered]@{
        type              = 'assistant'
        timestamp         = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ss.fffZ')
        message           = [ordered]@{ role = 'assistant'; model = '<synthetic>'
                                        content = @([ordered]@{ type = 'text'; text = $ccLoginText }) }
        isApiErrorMessage = $true
    }
    if (-not $NoErrorField) { $o['error'] = 'authentication_failed' }
    return ($o | ConvertTo-Json -Depth 6 -Compress)
}
$ccLogin = Join-Path $ccRoot 'login.jsonl'
Set-Content -LiteralPath $ccLogin -Encoding utf8 -Value ((@(
    (CCEntry 'user' $ccNudge), (CCLoginEntry), (CCEntry 'user' $ccNudge), (CCLoginEntry)) -join "`n"))
$ccLoginV = Resolve-LoopBlocker -TranscriptPath $ccLogin
Assert 'CC30 the measured 2026-10-18 entry is a login blocker' `
    ($ccLoginV.Blocked -and $ccLoginV.Kind -eq 'login' -and $ccLoginV.Source -eq 'transcript')
Assert 'CC31 and it is the kind that needs the user' ($ccLoginV.NeedsUser -eq $true)
# The structured field is the primary key; the prose is the fallback. Prove the
# prose alone still classifies, so a field rename upstream degrades to the text
# match rather than to "api-error, keep nudging".
$ccLoginNoField = Join-Path $ccRoot 'login-nofield.jsonl'
Set-Content -LiteralPath $ccLoginNoField -Encoding utf8 -Value (CCLoginEntry -NoErrorField)
$ccV = Resolve-LoopBlocker -TranscriptPath $ccLoginNoField
Assert 'CC32 the sentence alone, without the error field, is still a login blocker' `
    ($ccV.Kind -eq 'login' -and $ccV.NeedsUser)
$ccV = Resolve-LoopBlocker -TranscriptPath '' -PaneTail ("> read go.md and go`r`n  " + $ccLoginText)
Assert 'CC33 and the pane fallback sees it too' ($ccV.Blocked -and $ccV.Kind -eq 'login' -and $ccV.NeedsUser -and $ccV.Source -eq 'pane')
# Teeth: the self-clearing kinds must NOT be promoted, or every 529 and every
# quota would stop the retries that do eventually work.
Assert 'CC34 a usage limit lifts on its own, so it does not need the user' `
    ((Resolve-LoopBlocker -TranscriptPath $ccBlocked).NeedsUser -ne $true)
Assert 'CC35 nor does a transport error' ((Resolve-LoopBlocker -TranscriptPath $ccApi).NeedsUser -ne $true)
Assert 'CC36 the remedy names /login and the lane window' `
    ((Get-LoopBlockerRemedy -Kind 'login' -WindowMarker '[go-loop b]') -match '/login' -and
     (Get-LoopBlockerRemedy -Kind 'login' -WindowMarker '[go-loop b]') -match [regex]::Escape('[go-loop b]') -and
     -not (Get-LoopBlockerRemedy -Kind 'usage-limit'))

# --- the watchdog stops typing and alerts, once ------------------------------
$ccSink = Join-Path $ccRoot 'alerts.jsonl'
$ccPrevSink = $env:GHOZTTY_LOOP_ALERT_SINK
$env:GHOZTTY_LOOP_ALERT_SINK = $ccSink
Remove-Item $state, $ccSink -Force -ErrorAction SilentlyContinue
$L = Read-LockFile
$L.turn_started = (Get-Date).AddMinutes(-3800).ToString('o')
$L.transcript = $ccLogin
Write-LockFile $L
$r = Dog-Run @('-DryRun')
Assert 'CC37 an expired login is not nudged: the decision is notify' `
    ($r.Out -match 'ACTION notify' -and $r.Out -notmatch 'ACTION (nudge|new-window|launch-app|restart-in-pane)')
Assert 'CC38 and the log says it needs the user, with the remedy' `
    ($r.Out -match 'NEEDS USER' -and $r.Out -match '/login')
Assert 'CC39 a dry run alerts nobody' (-not (Test-Path $ccSink))
$r = Dog-Run @()
$ccAlerts = @(if (Test-Path $ccSink) { Get-Content $ccSink })
# Two channels per alert: the toast, and a banner on the loop pane - the toast
# alone can be switched off, and was, on this box.
Assert 'CC40 a real tick alerts the user exactly once on each channel, and still does not type' `
    ($r.Out -match 'ACTION notify' -and $ccAlerts.Count -eq 2 -and
     $r.Out -match 'ALERTED the user \(toast=sink; banner=sink\)')
$ccToast = @($ccAlerts | ForEach-Object { $_ | ConvertFrom-Json } | Where-Object { $_.title })
$ccBanner = @($ccAlerts | ForEach-Object { $_ | ConvertFrom-Json } | Where-Object { $_.banner })
Assert 'CC41 the toast carries the sentence and the remedy' `
    ($ccToast.Count -eq 1 -and $ccToast[0].body -match 'Login expired' -and $ccToast[0].body -match '/login')
Assert 'CC41b and the banner goes on the loop pane itself, saying the same' `
    ($ccBanner.Count -eq 1 -and $ccBanner[0].banner -eq 'PANE-CC' -and $ccBanner[0].body -match '/login')
$r = Dog-Run @()
$ccAlerts = @(if (Test-Path $ccSink) { Get-Content $ccSink })
Assert 'CC42 the next tick over the same blocker does not alert again' `
    ($ccAlerts.Count -eq 2 -and $r.Out -match 'already alerted')
$ccSt = Get-Content $state -Raw | ConvertFrom-Json
Assert 'CC43 the state the dashboard reads says it needs the user, and how to fix it' `
    ($ccSt.recovery_needs_user -eq $true -and $ccSt.recovery_blocked_kind -eq 'login' -and
     $ccSt.recovery_remedy -match '/login' -and $ccSt.recovery_turn_key -eq (Get-LoopTurnKey (Read-LockFile)))
# The re-arm: a NEW blocker (the turn moved, then expired again) is told anew,
# and the same one is retold after the repeat window. Pure, so no clock waits.
$ccKey = [string]$ccSt.user_alert_key
Assert 'CC44 the same blocker inside the repeat window is not due' `
    (-not (Test-LoopUserAlertDue -State $ccSt -Key $ccKey -RepeatHours 12))
Assert 'CC45 a different blocker is due at once' `
    (Test-LoopUserAlertDue -State $ccSt -Key ($ccKey + '-other') -RepeatHours 12)
Assert 'CC46 and the same one is due again after the window' `
    (Test-LoopUserAlertDue -State $ccSt -Key $ccKey -RepeatHours 12 -Now (Get-Date).AddHours(13))
# -Force is the caller saying the evidence is not to be trusted; it still
# re-enters. Negative control for CC37 at the same time: the identical fixture
# under -Force must reach a re-entry arm, so CC37's notify is the branch and not
# a watchdog that has stopped deciding anything.
$r = Dog-Run @('-DryRun', '-Force')
Assert 'CC47 -Force still re-enters over a login blocker' `
    ($r.Out -match 'ACTION ' -and $r.Out -notmatch 'ACTION notify')

# --- health tells the same story ---------------------------------------------
$ccH = CCHealth
Assert 'CC48 health names the login blocker as one that needs the user' `
    ($ccH -match 'blocked=login\(needs-you\)' -and $ccH -match 'only YOU can clear it' -and $ccH -match '/login')
Assert 'CC49 and does not promise it will lift on its own' ($ccH -notmatch 'resumes on its own')
$ccHJson = $null
try { $ccHJson = (CCHealth -AsJson) | ConvertFrom-Json } catch { }
Assert 'CC50 -Json carries needs-user and the remedy' `
    ($null -ne $ccHJson -and $ccHJson.blocked_kind -eq 'login' -and $ccHJson.blocked_needs_user -eq $true -and
     $ccHJson.blocked_remedy -match '/login')
# Negative control for CC48-CC50: the quota fixture keeps its old wording.
$L = Read-LockFile
$L.transcript = $ccBlocked
Write-LockFile $L
$ccH = CCHealth
Assert 'CC51 a usage limit is still reported as lifting on its own' `
    ($ccH -match 'blocked=usage-limit ' -and $ccH -match 'resumes on its own' -and $ccH -notmatch 'needs-you')
$env:GHOZTTY_LOOP_ALERT_SINK = $ccPrevSink

# --- CC52-CC66. a quota with a known reset is waited for, not polled (T1485) --
#
# WHY. 2026-09-09..12: the transcript said the quota cleared 2026-09-12 01:00
# (quotaLimits.resetsAt), and the watchdog nudged every 20 minutes for 63 hours
# regardless - 180 typings that could only fail - then recovered at 01:11
# because that is where the next 20-minute slot fell. Now: hold until the
# reset, retry at once when it passes, and send anything uncertain back to the
# ordinary cadence.
""
"CC52. a quota with a known reset is waited for, not polled"

$qhNow = Get-Date
$qhBlock = @{ Blocked = $true; Kind = 'usage-limit'; Why = 'limit'; ResetsAt = $qhNow.AddHours(2).ToString('yyyy-MM-dd HH:mm') }
$qhV = Resolve-LoopQuotaHold -Blocker $qhBlock -LastActionAt $qhNow.AddHours(-1) -Now $qhNow
Assert "CC52 a future reset holds, until the reset plus the margin (got $($qhV.Mode))" `
    ($qhV.Mode -eq 'hold' -and $qhV.Until -is [datetime] -and
     $qhV.Until.ToString('yyyy-MM-dd HH:mm') -eq ([datetime]::ParseExact($qhBlock.ResetsAt, 'yyyy-MM-dd HH:mm', $null)).AddMinutes(2).ToString('yyyy-MM-dd HH:mm'))
$qhV = Resolve-LoopQuotaHold -Blocker $qhBlock -LastActionAt $qhNow.AddHours(-1) -Now $qhNow.AddHours(2).AddMinutes(3)
Assert "CC53 once it has passed with nothing tried since, it is retry - not cadence (got $($qhV.Mode))" ($qhV.Mode -eq 'retry')
$qhV = Resolve-LoopQuotaHold -Blocker $qhBlock -LastActionAt $qhNow.AddHours(2).AddMinutes(3) -Now $qhNow.AddHours(2).AddMinutes(10)
Assert "CC54 and once something has been tried after it, back to the cadence (got $($qhV.Mode))" ($qhV.Mode -eq 'cadence')
# The negative controls the task names: past, missing, unparseable -> cadence.
$qhPast = @{ Blocked = $true; Kind = 'usage-limit'; Why = 'limit'; ResetsAt = $qhNow.AddHours(-3).ToString('yyyy-MM-dd HH:mm') }
$qhV = Resolve-LoopQuotaHold -Blocker $qhPast -LastActionAt $qhNow.AddMinutes(-30) -Now $qhNow
Assert "CC55 a reset in the past (with a try since) falls back to the cadence (got $($qhV.Mode))" ($qhV.Mode -eq 'cadence')
$qhV = Resolve-LoopQuotaHold -Blocker @{ Blocked = $true; Kind = 'usage-limit'; Why = 'limit'; ResetsAt = '' } -LastActionAt $qhNow.AddMinutes(-5) -Now $qhNow
Assert "CC56 a quota with no reset falls back to the cadence (got $($qhV.Mode))" ($qhV.Mode -eq 'cadence')
$qhV = Resolve-LoopQuotaHold -Blocker @{ Blocked = $true; Kind = 'usage-limit'; Why = 'limit'; ResetsAt = 'Sep 12, 1am (America/Los_Angeles)' } -LastActionAt $qhNow.AddMinutes(-5) -Now $qhNow
Assert "CC57 the prose reset is for humans: unparseable falls back to the cadence (got $($qhV.Mode))" ($qhV.Mode -eq 'cadence')
$qhV = Resolve-LoopQuotaHold -Blocker @{ Blocked = $true; Kind = 'api-error'; Why = '529'; ResetsAt = $qhBlock.ResetsAt } -LastActionAt $qhNow.AddMinutes(-5) -Now $qhNow
Assert "CC58 an api-error is never held - retrying IS its remedy (got $($qhV.Mode))" ($qhV.Mode -eq 'cadence')
$qhV = Resolve-LoopQuotaHold -Blocker $qhBlock -LastActionAt $qhNow.AddHours(-7) -Now $qhNow -FloorHours 6
Assert "CC59 the floor: a hold never outlasts -FloorHours since the last re-entry (got $($qhV.Mode))" ($qhV.Mode -eq 'cadence')
$qhV = Resolve-LoopQuotaHold -Blocker $qhBlock -LastActionAt $qhNow.AddHours(-1).ToUniversalTime().ToString('o') -Now $qhNow
Assert "CC60 the state file's round-trip timestamp is read as the instant it names (got $($qhV.Mode))" ($qhV.Mode -eq 'hold')

# --- the watchdog obeys it -----------------------------------------------------
function QHTranscript([string]$name, [int]$epoch) {
    $p = Join-Path $ccRoot $name
    Set-Content -LiteralPath $p -Encoding utf8 -Value ((@(
        (CCEntry 'user' $ccNudge), (CCEntry 'assistant' $ccLimitText -ApiError -Resets $epoch)) -join "`n"))
    return $p
}
function QHSeed([double]$minutesAgo) {
    Set-Content -LiteralPath $state -Encoding utf8 -Value (@{
        last_action = 'nudge'
        last_action_at = (Get-Date).AddMinutes(-$minutesAgo).ToString('o')
    } | ConvertTo-Json -Depth 4)
}
$qhReentry = 'ACTION (nudge|new-window|launch-app|restart-in-pane)'
$qhFuture = QHTranscript 'quota-future.jsonl' ([int][DateTimeOffset]::UtcNow.AddHours(2).ToUnixTimeSeconds())
$L = Read-LockFile
$L.turn_started = (Get-Date).AddMinutes(-3800).ToString('o')
$L.transcript = $qhFuture
Write-LockFile $L
QHSeed 60
$r = Dog-Run @('-DryRun')
Assert 'CC61 a future reset produces no re-entry: the decision is hold' `
    ($r.Out -match 'ACTION hold' -and $r.Out -notmatch $qhReentry -and $r.Out -match 'QUOTA HOLD: the quota clears')
Assert 'CC62 and the state records when the hold ends' `
    ([string]((Get-Content $state -Raw | ConvertFrom-Json).recovery_hold_until) -ne '')
# Negative control for CC61, the same seed: a reset already past re-enters on
# the cadence, so CC61's hold is the reset time and not a watchdog that has
# stopped re-entering over every quota.
$L.transcript = QHTranscript 'quota-past.jsonl' ([int][DateTimeOffset]::UtcNow.AddHours(-3).ToUnixTimeSeconds())
Write-LockFile $L
QHSeed 60
$r = Dog-Run @('-DryRun')
Assert 'CC63 a reset in the past re-enters on the cadence, as before' `
    ($r.Out -match $qhReentry -and $r.Out -notmatch 'QUOTA HOLD')
# Promptly after: the reset passed 10 minutes ago, the last nudge was 15
# minutes ago (before it). The 20m rearm alone would wait; the cleared quota
# must not.
$L.transcript = QHTranscript 'quota-cleared.jsonl' ([int][DateTimeOffset]::UtcNow.AddMinutes(-10).ToUnixTimeSeconds())
Write-LockFile $L
QHSeed 15
$r = Dog-Run @('-DryRun')
Assert 'CC64 the moment the quota clears the retry goes, without waiting out the rearm' `
    ($r.Out -match 'QUOTA CLEARED' -and $r.Out -match $qhReentry -and $r.Out -notmatch 'rearm not elapsed')
# An api-error under the same 15-minute seed is untouched: the rearm still
# governs, and nothing about quotas is said.
$L.transcript = $ccApi
Write-LockFile $L
QHSeed 15
$r = Dog-Run @('-DryRun')
Assert 'CC65 an api-error keeps the ordinary cadence' `
    ($r.Out -match 'rearm not elapsed' -and $r.Out -notmatch 'QUOTA (HOLD|CLEARED)')
# -Force is the caller distrusting the evidence: it re-enters over a hold.
$L.transcript = $qhFuture
Write-LockFile $L
QHSeed 60
$r = Dog-Run @('-DryRun', '-Force')
Assert 'CC66 -Force still re-enters over a quota hold' `
    ($r.Out -match $qhReentry -and $r.Out -notmatch 'ACTION hold')

# --- CC67-CC73. a quota hold is SAID: on the loop pane and the dashboard (T1486) --
#
# WHY. T1485 made a quota with a known reset a silent hold: no typing, and also
# no recovery_blocked* stamp - so the dashboard's T1484 bar (which keys on
# recovery_turn_key equal to the lock's turn) went dark for exactly the state
# it exists to show, and the loop's own pane said nothing at all.
""
"CC67. a quota hold says so on the loop's own pane and where the dashboard reads"
$qhPrevSink = $env:GHOZTTY_LOOP_ALERT_SINK
$qhSink = Join-Path $ccRoot 'hold-alerts.jsonl'
$env:GHOZTTY_LOOP_ALERT_SINK = $qhSink
Remove-Item $qhSink -Force -ErrorAction SilentlyContinue
$L = Read-LockFile
$L.transcript = $qhFuture
Write-LockFile $L
QHSeed 60
$r = Dog-Run @()
$qhLines = @(if (Test-Path $qhSink) { Get-Content $qhSink })
$qhObjs = @($qhLines | ForEach-Object { $_ | ConvertFrom-Json })
$qhBanners = @($qhObjs | Where-Object { $_.banner })
Assert 'CC67 a real hold tick banners the loop pane exactly once, and still does not type' `
    ($r.Out -match 'ACTION hold' -and $r.Out -notmatch $qhReentry -and $qhBanners.Count -eq 1 -and
     $qhBanners[0].banner -eq 'PANE-CC' -and $r.Out -match 'BANNERED the loop pane')
Assert 'CC68 the banner names the pause and that it resumes on its own' `
    ($qhBanners.Count -eq 1 -and $qhBanners[0].body -match 'paused' -and $qhBanners[0].body -match 'picks up on its own')
Assert 'CC69 a quota lifts by itself, so no toast is raised for it' `
    (@($qhObjs | Where-Object { $_.title }).Count -eq 0)
$qhSt = Get-Content $state -Raw | ConvertFrom-Json
Assert 'CC70 the state the dashboard reads carries the hold, keyed to the live turn' `
    ($qhSt.recovery_blocked -eq $true -and $qhSt.recovery_blocked_kind -eq 'usage-limit' -and
     [string]$qhSt.recovery_blocked_resets_at -ne '' -and $qhSt.recovery_needs_user -eq $false -and
     $qhSt.recovery_turn_key -eq (Get-LoopTurnKey (Read-LockFile)))
$r = Dog-Run @()
$qhLines = @(if (Test-Path $qhSink) { Get-Content $qhSink })
Assert 'CC71 the next tick over the same hold does not banner again' `
    ($r.Out -match 'ACTION hold' -and $qhLines.Count -eq 1 -and $r.Out -notmatch 'BANNERED')
# A NEW hold (a later reset) is told anew - dry run, so it only says it would.
$L.transcript = QHTranscript 'quota-future2.jsonl' ([int][DateTimeOffset]::UtcNow.AddHours(3).ToUnixTimeSeconds())
Write-LockFile $L
$r = Dog-Run @('-DryRun')
Assert 'CC72 a different hold is told again' ($r.Out -match 'ACTION hold' -and $r.Out -match 'would banner the loop pane')
# Negative control: a transport error is not a hold and gets no banner, so
# CC67's banner is the hold branch and not a watchdog bannering every blocker.
$L.transcript = $ccApi
Write-LockFile $L
QHSeed 60
$r = Dog-Run @('-DryRun')
$qhLines = @(if (Test-Path $qhSink) { Get-Content $qhSink })
Assert 'CC73 an api-error re-enters on the cadence and banners nothing' `
    ($r.Out -match $qhReentry -and $r.Out -notmatch 'banner the loop pane|BANNERED' -and $qhLines.Count -eq 1)
$env:GHOZTTY_LOOP_ALERT_SINK = $qhPrevSink

# --- CC74-CC85. a block is recorded on the tick that SEES it (T1487) ---------
#
# WHY. The dashboard bar (T1484) reads recovery_blocked*, and only a recovery
# ACTION used to write it: the first record landed after the stall arms (45m+)
# plus the rearm hold-off, and a lifted block stayed on the screen until a turn
# completed. The watchdog classifies on every 5-minute poll anyway, so the
# observing tick now stamps the verdict, and an unblocked tick clears it.
""
"CC74. the block is recorded on the observing tick, and cleared the same way"
$obNow = Get-Date '2026-09-10T12:00:00'
$obUsage = @{ Blocked = $true; Kind = 'usage-limit'; Why = 'spend limit'; ResetsAt = '2026-09-12 01:00'; NeedsUser = $false }
$obNone = @{ Blocked = $false; Kind = 'none'; Why = ''; ResetsAt = ''; NeedsUser = $false }
$obS = Get-LoopBlockerStamp -State $null -TurnKey 'started=A' -Blocker $obUsage -Now $obNow
Assert 'CC74 a first observation stamps the blocker, keyed to the turn, since now' `
    ($obS.recovery_blocked -eq $true -and $obS.recovery_blocked_kind -eq 'usage-limit' -and
     $obS.recovery_turn_key -eq 'started=A' -and $obS.recovery_blocked_since -eq $obNow.ToString('o') -and
     $obS.recovery_blocked_resets_at -eq '2026-09-12 01:00' -and $obS.recovery_needs_user -eq $false)
$obPrev = [pscustomobject]@{ recovery_turn_key = 'started=A'; recovery_ineffective = 7; recovery_blocked = $true
    recovery_blocked_kind = 'usage-limit'; recovery_blocked_why = 'spend limit'; recovery_blocked_since = 'EARLIER' }
$obS = Get-LoopBlockerStamp -State $obPrev -TurnKey 'started=A' -Blocker $obUsage -Now $obNow
Assert 'CC75 an observation carries the re-entry count and never bumps it' ($obS.recovery_ineffective -eq 7)
Assert 'CC76 and keeps "since" from the first tick that saw this same blocker' ($obS.recovery_blocked_since -eq 'EARLIER')
$obS = Get-LoopBlockerStamp -State $obPrev -TurnKey 'started=A' -Blocker (@{ Blocked = $true; Kind = 'api-error'; Why = '529'; NeedsUser = $false }) -Now $obNow
Assert 'CC77 a different blocker starts its own "since"' ($obS.recovery_blocked_since -eq $obNow.ToString('o'))
$obS = Get-LoopBlockerStamp -State $obPrev -TurnKey 'started=B' -Blocker $obUsage -Now $obNow
Assert 'CC78 and so does the same blocker in a new turn, whose count starts at 0' `
    ($obS.recovery_blocked_since -eq $obNow.ToString('o') -and $obS.recovery_ineffective -eq 0)
$obS = Get-LoopBlockerStamp -State $obPrev -TurnKey 'started=A' -Blocker $obNone -Now $obNow
Assert 'CC79 an unblocked tick clears a standing record, why and remedy included' `
    ($obS -and $obS.recovery_blocked -eq $false -and $obS.recovery_blocked_why -eq '' -and
     $obS.recovery_needs_user -eq $false -and $obS.recovery_remedy -eq '' -and -not $obS.Contains('recovery_ineffective'))
Assert 'CC80 an unblocked tick over an unblocked record writes nothing' `
    ($null -eq (Get-LoopBlockerStamp -State ([pscustomobject]@{ recovery_blocked = $false }) -TurnKey 'started=A' -Blocker $obNone) -and
     $null -eq (Get-LoopBlockerStamp -State $null -TurnKey 'started=A' -Blocker $obNone))
$obS = Get-LoopBlockerStamp -State $null -TurnKey 'started=A' -Blocker $ccLoginV -WindowMarker '[go-loop b]'
Assert 'CC81 a login blocker is stamped as needing the user, with the lane window in the remedy' `
    ($obS.recovery_needs_user -eq $true -and $obS.recovery_remedy -match '/login' -and $obS.recovery_remedy -match '\[go-loop b\]')

# The wiring: a HEALTHY tick (young turn, nothing stalled) over a blocked
# transcript - the window the old code could not see at all.
Remove-Item $lock, $state -Force -ErrorAction SilentlyContinue
$obProc = Start-Sleeper; $sleepers += $obProc
Lock-Run @('acquire', '-PaneId', 'PANE-OB', '-ClaudePid', $obProc.Id, '-TranscriptPath', $ccBlocked) | Out-Null
$L = Read-LockFile
$L.turn_started = (Get-Date).AddMinutes(-3).ToString('o')
Write-LockFile $L
$obKey = Get-LoopTurnKey (Read-LockFile)
$r = Dog-Run @('-DryRun')
$obSt = Get-Content $state -Raw | ConvertFrom-Json
Assert 'CC82 a healthy tick over a blocked session takes no action but records the block at once' `
    ($r.Out -match 'ACTION none' -and $r.Out -match 'healthy:.*blocked=usage-limit' -and $r.Out -match 'BLOCK OBSERVED\(usage-limit\)' -and
     $obSt.recovery_blocked -eq $true -and $obSt.recovery_turn_key -eq $obKey -and [int]$obSt.recovery_ineffective -eq 0 -and
     [string]$obSt.recovery_blocked_since -ne '')
$obSince = [string]$obSt.recovery_blocked_since
$r = Dog-Run @('-DryRun')
$obSt = Get-Content $state -Raw | ConvertFrom-Json
Assert 'CC83 the next tick over the same block is quiet and keeps its "since"' `
    ($r.Out -notmatch 'BLOCK OBSERVED' -and [string]$obSt.recovery_blocked_since -eq $obSince)
$L = Read-LockFile
$L.transcript = $ccRecovered
Write-LockFile $L
$r = Dog-Run @('-DryRun')
$obSt = Get-Content $state -Raw | ConvertFrom-Json
Assert 'CC84 the first tick after the session recovers clears the record, same turn' `
    ($r.Out -match 'BLOCK LIFTED' -and $obSt.recovery_blocked -eq $false -and (Get-LoopTurnKey (Read-LockFile)) -eq $obKey)
# Negative control for CC82: the same healthy tick over a working session
# stamps nothing, so CC82 is the classifier speaking, not a tick that always
# writes a block.
$r = Dog-Run @('-DryRun')
$obSt = Get-Content $state -Raw | ConvertFrom-Json
Assert 'CC85 a working session is never recorded as blocked, and an already-clear record is not re-cleared' `
    ($r.Out -match 'ACTION none' -and $r.Out -notmatch 'BLOCK (OBSERVED|LIFTED)' -and $r.Out -notmatch 'blocked=' -and
     $obSt.recovery_blocked -eq $false)
# The dashboard's read of this record (turn-key gate included) is section F
# of test\win32\task-dashboard.ps1; the fields written here are the ones it reads.

Remove-Item $lock, $state -Force -ErrorAction SilentlyContinue

# --- MK: claim marks the RIGHT window, or says it did not (T2842) ----------
# 2026-11-08: one pane id on two windows made `+rename --target=<id>` answer
# "ambiguous"; the claim discarded that and printed "marked this window", so
# lane a ran unmarked for 1h50m. The fallback picks a window by TARGET - the
# only holder, or the holder whose copy of the pane runs this process's shell -
# and anything it cannot decide must read MARK FAILED. Pure: the selector
# alone, so it needs no app.
. (Join-Path $repo 'scripts\lib\LoopMark.ps1')
$mkPane = 'F6AEC833-7923-4048-85E5-7A4D1F2E4EE4'
function MkWin($target, $leaves) { [pscustomobject]@{ Target = $target; Leaves = @($leaves) } }
function MkLeaf($id, $leafPid) { [pscustomobject]@{ id = $id; pid = $leafPid } }
$mkOther = MkWin 'window-5' @((MkLeaf 'AAAA0000-0000-0000-0000-000000000000' 900))
$mkOne = Select-LoopMarkTarget -Windows @($mkOther, (MkWin 'window-1' @((MkLeaf $mkPane 72412)))) -PaneId $mkPane -Ancestors @(1, 2)
Assert "MK1 one holder: marked by its target (got '$($mkOne.Target)')" ($mkOne.Target -eq 'window-1')
# The 2026-11-08 shape: two holders; this process runs under pid 72412's shell.
$mkTwo = @($mkOther, (MkWin 'window-2' @((MkLeaf $mkPane 46668))), (MkWin 'window-1' @((MkLeaf $mkPane 72412))))
$mkDup = Select-LoopMarkTarget -Windows $mkTwo -PaneId $mkPane -Ancestors @(36904, 72412, 69172)
Assert "MK2 duplicate id: the holder running THIS shell is picked (got '$($mkDup.Target)')" ($mkDup.Target -eq 'window-1')
$mkNone = Select-LoopMarkTarget -Windows $mkTwo -PaneId $mkPane -Ancestors @(36904)
Assert 'MK3 duplicate id and no ancestor match: no target (reads MARK FAILED)' ($null -eq $mkNone.Target -and $mkNone.Why -match '2 windows')
$mkGone = Select-LoopMarkTarget -Windows @($mkOther) -PaneId $mkPane -Ancestors @(72412)
Assert 'MK4 no holder at all: no target' ($null -eq $mkGone.Target)
# The live walk: this harness's own parent is an ancestor, and the walk never
# lists this process itself.
$mkAnc = @(Get-SelfAncestorPids)
$mkParent = [int](Get-CimInstance Win32_Process -Filter "ProcessId=$PID").ParentProcessId
Assert 'MK5 the ancestor walk starts at this process''s parent' ($mkAnc.Count -ge 1 -and $mkAnc[0] -eq $mkParent -and -not ($mkAnc -contains $PID))
# And the claim no longer prints a mark it never checked.
$mkSrc = Get-Content (Join-Path $repo 'scripts\go-loop-exec.ps1') -Raw
Assert 'MK6 claim does not discard the rename result' (-not ($mkSrc -match 'Set-Mark \$PaneId \| Out-Null'))

# --- MR: a window the USER renamed is still the loop's (T2966) ---------------
# 2026-11-14: the user retitled both loop windows; +rename keeps a user's title,
# so the marker could not come back and health read windows=0 over a healthy
# loop. The lock's pane id is the identity; the title is a label. Pure.
$mrOwner = '0D5B924D-9CC2-4F21-9EA2-0200782DDCEA'
$mrMarked = [pscustomobject]@{ Title = '[go-loop] ghoztty parity'; Panes = @('11111111-0000-0000-0000-000000000000') }
$mrRenamed = [pscustomobject]@{ Title = 'go loop: ghoztty 1'; Panes = @('22222222-0000-0000-0000-000000000000', $mrOwner) }
$mrRenamedLeaves = [pscustomobject]@{ Title = 'go loop: ghoztty 1'; Leaves = @((MkLeaf $mrOwner.ToLowerInvariant() 5)) }
$mrUsers = [pscustomobject]@{ Title = 'ghoztty: manager'; Panes = @('33333333-0000-0000-0000-000000000000') }
$mrLaneB = [pscustomobject]@{ Title = '[go-loop b] ghoztty parity'; Panes = @('44444444-0000-0000-0000-000000000000') }
Assert 'MR1 a marked title is the loop' ((Get-LoopWindowRole -Window $mrMarked -Marker '[go-loop]' -OwnerPane $mrOwner) -eq 'marked')
Assert 'MR2 a renamed window holding the lock owner''s pane is the loop' ((Get-LoopWindowRole -Window $mrRenamed -Marker '[go-loop]' -OwnerPane $mrOwner) -eq 'lock-owner')
Assert 'MR3 same through Leaves, pane id compared case-insensitively' ((Get-LoopWindowRole -Window $mrRenamedLeaves -Marker '[go-loop]' -OwnerPane $mrOwner) -eq 'lock-owner')
Assert 'MR4 the user''s other renamed window is NOT the loop' ((Get-LoopWindowRole -Window $mrUsers -Marker '[go-loop]' -OwnerPane $mrOwner) -eq '')
Assert 'MR5 no lock owner: a renamed window is not the loop' ((Get-LoopWindowRole -Window $mrRenamed -Marker '[go-loop]' -OwnerPane '') -eq '')
Assert 'MR6 lane b''s marked window is not lane a''s loop' ((Get-LoopWindowRole -Window $mrLaneB -Marker '[go-loop]' -OwnerPane $mrOwner) -eq '')
# The exact refusal +rename gave on 2026-11-14, and the T2842 refusal it must not be confused with.
Assert 'MR7 the user-rename refusal is recognised' (Test-UserRenamedRefusal "window '0D5B924D' was renamed by the user ('go loop: ghoztty 1'); +rename leaves a user's title alone until they clear it")
Assert 'MR8 an ambiguous-id refusal is NOT a user rename' (-not (Test-UserRenamedRefusal "pane id '0D5B924D' is ambiguous: 2 windows hold it"))
$mrLock = Join-Path $env:TEMP "t2966-lock-$PID.json"
'{ "pane_id": "' + $mrOwner + '", "state": "held" }' | Out-File -FilePath $mrLock -Encoding utf8
Assert 'MR9 the lock owner''s pane is read from the lock file' ((Get-LoopLockOwnerPane -LockPath $mrLock) -eq $mrOwner)
Remove-Item $mrLock -Force -ErrorAction SilentlyContinue
Assert 'MR10 no lock file: no owner pane' ((Get-LoopLockOwnerPane -LockPath $mrLock) -eq '')
# Wiring: every reader that asked the title now asks the lock too.
$mrDog = Get-Content (Join-Path $repo 'scripts\go-loop-watchdog.ps1') -Raw
Assert 'MR11 list classifies windows by Get-LoopWindowRole' ($mkSrc -match 'Get-LoopWindowRole -Window \$w')
Assert 'MR12 claim keeps a user''s title instead of reading MARK FAILED' ($mkSrc -match 'Test-UserRenamedRefusal \$first')
Assert 'MR13 watchdog re-entry accepts the window holding the lock''s pane' ($mrDog -match 'Get-LoopLockOwnerPane -LockPath \$LockPath' -and $mrDog -match "lib\\LoopMark\.ps1")

# --- FR: a pane the user took over is never the re-entry target (T4697) ------
# 2026-12-31: the user typed into the loop's pane, T1482 judged it theirs, and
# the T2966 rule (lock owner's pane = ours) then handed the same window back,
# so the re-entry focused it and opened nothing. Runs the shipped function.
$frAst = [System.Management.Automation.Language.Parser]::ParseInput($mrDog, [ref]$null, [ref]$null)
$frFn = $frAst.Find({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Resolve-ReentryTarget' }, $true)
$frRun = {
    param($FnText, $Title, $Owner, $Foreign)
    $WindowTarget = 'main'; $Lane = 'a'; $LockPath = 'unused'
    $frJson = @{ data = @{ windows = @(@{ target = 'main'; title = $Title; panes = @(@{ id = $Owner }) }) } } | ConvertTo-Json -Depth 8
    function Log($m) { }
    function Invoke-Ghoztty($a) { return @{ Code = 0; Out = $frJson; Err = '' } }
    function Get-LoopLaneMarker($l) { return '[go-loop]' }
    function Get-LoopLockOwnerPane($LockPath) { return $Owner }
    . ([scriptblock]::Create($FnText))
    if ($Foreign) { Resolve-ReentryTarget -ForeignPane $Foreign } else { Resolve-ReentryTarget }
}
$frText = $frFn.Extent.Text
Assert 'FR1 the lock owner''s renamed window, taken over by the user: opens beside it' ((& $frRun $frText 'my chat' $mrOwner $mrOwner) -eq 'main-loop')
Assert 'FR2 same while the loop marker is still on the title' ((& $frRun $frText '[go-loop] x' $mrOwner $mrOwner) -eq 'main-loop')
Assert 'FR3 not taken over: the renamed window is still the loop''s (T2966)' ((& $frRun $frText 'my chat' $mrOwner '') -eq 'main')
Assert 'FR4 the re-entry passes the foreign pane' ($mrDog -match 'Resolve-ReentryTarget -ForeignPane \$foreignPane')
# The shipped branch that leaves a working lock owner alone, run with stubs.
$frIf = $frAst.Find({ param($n) $n -is [System.Management.Automation.Language.IfStatementAst] -and
    $n.Clauses[0].Item1.Extent.Text -match "'foreign'" -and $n.Clauses[0].Item1.Extent.Text -match 'Test-PaneProducing' }, $true)
$frHold = {
    param($IfText, $Alive, $Producing, $LockPane)
    $ident = @{ Verdict = 'foreign' }; $ownerAlive = $Alive; $paneId = 'P1'; $lock = @{ pane_id = $LockPane }
    function Log($m) { }
    function Test-PaneProducing($p) { return $Producing }
    $r = & ([scriptblock]::Create('param($ident,$ownerAlive,$paneId,$lock)' + "`n" + $IfText)) $ident $ownerAlive $paneId $lock
    if ($r) { [string]$r } else { 'falls through' }
}
$frIfText = if ($frIf) { $frIf.Extent.Text } else { '' }
Assert 'FR5 taken over, holding the lock and working: left alone' ((& $frHold $frIfText $true $true 'P1') -eq 'none')
Assert 'FR6 taken over and idle: still re-enters' ($frIf -and (& $frHold $frIfText $true $false 'P1') -eq 'falls through')
Assert 'FR7 the lock is another pane''s: still re-enters' ($frIf -and (& $frHold $frIfText $true $true 'P2') -eq 'falls through')

# --- cleanup --------------------------------------------------------------
Kill-Sleepers
Stop-DebugGhoztty
if ($td) { Remove-TestDesktop }
Remove-Item -Recurse -Force $root -ErrorAction SilentlyContinue
Remove-Item $laneShim -Force -ErrorAction SilentlyContinue

# --- stamp (T783) ---------------------------------------------------------
# A green run RECORDS the content of every file it covers, so
# scripts\guard-due.ps1 can answer "has anything run this harness against the
# code as it now stands?". Stamped only on a CLEAN sweep: a run with skipped
# sections proved less than the whole harness claims, and a stamp written over
# unmeasured code is the green hat this suite spends so much effort refusing.
# A red run leaves the stamp alone on purpose - red must stay due.
Complete-TestBody  # T1039: before the stamp, a child process that reads this run's state
if ($script:failures -eq 0) {
    if ($script:skipped -gt 0) {
        "  stamp NOT updated: $($script:skipped) section(s) skipped, so this run did not cover the whole harness"
    } else {
        & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $Repo 'scripts\guard-due.ps1') `
            update -Guard go-loop -Repo $Repo 2>&1 | ForEach-Object { "  $_" }
    }
}

""
Write-TestVerdict -Pass $script:passes -Fail $script:failures -Skipped ([int]$script:skipped)
