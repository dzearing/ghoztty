# Execution-window marking and duplicate resolution for the go.md loop (T139).
#
# The lock (scripts\go-loop-lock.ps1) answers "is another session already
# working the loop?". It cannot answer "which windows are even TRYING to?" -
# and that distinction matters, because the user routinely keeps a second
# Claude window open on this repo that only FILES tasks and never executes
# them. That window must never be treated as a rival, and must never be closed.
#
# So an execution window says so out loud: its Ghoztty window title is pinned
# to "<marker> ..." (default marker "[go-loop]") via `ghoztty +rename`, which
# `+list --json` reports back. Marked = executing. Unmarked = leave alone,
# always.
#
# `claim` is the one command go.md step 0 runs. It:
#   1. takes the lock,
#   2. on success marks this window and resolves any OTHER marked window as a
#      duplicate - it messages that window (so its session is told why), then
#      closes it, then CONTINUES; the user is never asked. A marked window that
#      holds more than one terminal pane is only unmarked, never messaged or
#      closed: its other panes are not the loop's (2026-12-22, T4563),
#   3. on BUSY stands down: messages the primary, unmarks, and closes itself.
#
# The arbiter is the lock, not a negotiation: whoever holds it is primary. That
# is symmetric (both sides compute the same answer) and cannot deadlock.
#
# `stop` / `resume` are the loop's off switch (user, 2026-08-23). `stop` does
# not interrupt anything: it writes a request that the NEXT `claim` refuses, so
# the turn in flight finishes its build, test, commit and push first. The
# watchdog and the health check read the same flag, or the loop simply comes
# back - see the Graceful stop block in loop-session.ps1.
#
# `recover` is the turn's own escape from the one state it cannot reset out of
# (T849): the Ghoztty APP has exited while the agent still hosts this session's
# ConPTYs, so the session is alive, healthy and detached with no UI. Every reset
# path ends in "send keys to a pane", so go.md step 7 has nowhere to type, and
# before this the only way out was the watchdog noticing up to 45 minutes later.
#
# Actions: claim | mark | unmark | list | stop | resume | recover
# Exit codes: 0 primary (carry on), 3 stood down (stop), 4 stopped by request
#             (the queue is drained; do not pick a task), 5 resume/recover did
#             not bring the loop back, 2 error (recover: an app IS running, so
#             whatever failed was not this), 6 recover: the app is running but
#             WEDGED (its process is up, +list fails) - lock released, nothing
#             launched, the app named (T4145).
#
#   powershell -NoProfile -File scripts\go-loop-exec.ps1 claim
#   powershell -NoProfile -File scripts\go-loop-exec.ps1 list
param(
    [Parameter(Position = 0)]
    [ValidateSet('claim', 'mark', 'unmark', 'list', 'stop', 'resume', 'recover')]
    [string]$Action = 'list',

    [string]$Repo,
    [string]$LockPath,
    [string]$PaneId = $env:GHOZTTY_PANE_ID,
    [int]$ClaudePid = 0,
    [string]$GhozttyExe,
    # Lane-derived in the body (T1984): '[go-loop]' for lane A, '[go-loop b]' for
    # lane B. The duplicate test below is a StartsWith, so one shared marker made
    # each lane's claim close the other lane's window as a duplicate.
    [string]$Marker,
    [string]$Label = 'ghoztty parity',
    [int]$StaleMinutes = 30,
    [int]$GraceSeconds = 5,
    [switch]$NoSelfClose,     # stand down without closing this window (tests)
    [switch]$NoClose,         # find duplicates but do not close them (tests)
    [string]$StopPath,        # override the stop-flag location (tests)
    [string]$Reason,          # stop: why, recorded in the flag for whoever finds it
    [switch]$Force,           # stop: also give up the lock now, do not wait for the turn
    # resume: how long to wait for the restarted loop to take the lock before
    # calling the resume incomplete (T1478).
    [int]$HeldTimeoutSeconds = 150,
    [switch]$NoRecover,       # resume: clear the flag only, restart nothing (tests)
    # stop/resume: act on this worktree's lane only. Without it both act on
    # EVERY lane (2026-11-29: a `stop` run from the main repo before a reboot
    # stopped lane a only, and lane b went on to claim a new task, because each
    # lane reads the flag in its own worktree's temp\).
    [switch]$ThisLane,
    [string]$StatePath,       # resume: the watchdog's rearm/beacon state (tests)
    # resume/recover: the spawned watchdog's log and task dir (T1713). Without
    # them a hermetic harness's forced tick logged into the REAL
    # %TEMP%\ghoztty-go-loop-watchdog.log and counted the real queue
    # (remaining=479), which read as the live loop being down.
    [string]$LogPath,
    [string]$TaskDir,
    # claim: the instant the daily-digest check is judged against (T1262).
    # Defaults to now; the harness passes one so "before 05:00" is reachable.
    [datetime]$DigestAsOf = [datetime]::MinValue,
    # recover (T4145): the process that means "the app is running" when +list
    # fails (default: the GUI exe -GhozttyExe names) and the app log quoted for
    # a wedged app. Test seams.
    [string]$AppExePath,
    [string]$AppLogPath = (Join-Path $env:LOCALAPPDATA 'ghoztty\ghoztty.log'),
    [int]$AppStartGraceSeconds = 30,
    [switch]$Json
)

$ErrorActionPreference = 'Continue'

if (-not $Repo) { $Repo = Split-Path -Parent $PSScriptRoot }
. (Join-Path $PSScriptRoot 'lib\LoopLane.ps1')
. (Join-Path $PSScriptRoot 'lib\LoopMark.ps1')
if (-not $Marker) { $Marker = Get-LoopLaneMarker (Get-LoopLaneId -Repo $Repo) }
if (-not $LockPath) { $LockPath = Join-Path (Join-Path $Repo 'temp') 'go-loop.lock.json' }
if (-not $GhozttyExe) {
    $GhozttyExe = 'ghoztty'
    $installed = Join-Path $env:LOCALAPPDATA 'Programs\Ghoztty\ghoztty.exe'
    if (Test-Path $installed) { $GhozttyExe = $installed }
}
. (Join-Path $PSScriptRoot 'lib\AppState.ps1')
if (-not $AppExePath) { $AppExePath = Resolve-GhozttyAppExePath $GhozttyExe }
$lockScript = Join-Path $PSScriptRoot 'go-loop-lock.ps1'
# New-LoopPromptFile (T210). Functions only, no side effects at load.
. (Join-Path $PSScriptRoot 'loop-session.ps1')

function Ghoz([string[]]$argList) {
    # T279: the command line is built HERE, not by PowerShell. This script hands
    # ghoztty a window LABEL (`--title=$Marker $Label`) and a duplicate-window
    # NOTE - text a caller composed, which can carry a `"` or end in `\`, and
    # PowerShell 5.1 puts neither on a command line intact.
    #
    # It also settles T663 for this script: reaching CreateProcess directly
    # captures a GUI-subsystem exe's stdout without the `2>&1` merge that used to
    # force it, so `+list --json` is parsed from stdout alone and a stderr line
    # can no longer break ConvertFrom-Json. Err is kept separately for the log.
    $r = Invoke-NativeExact -FilePath (Resolve-GhozttyCliExe $GhozttyExe) -Arguments $argList
    return @{ Code = $r.Code; Out = $r.Out.Trim(); Err = $r.Err.Trim() }
}

function Get-Windows {
    # T2497: one failed `+list` is not "no windows". On a loaded box a single
    # IPC round trip can time out, and reading that as an empty list made claim
    # skip its own marking, miss the primary it should notify, and leave a
    # stood-down duplicate open - every one of them a wrong answer from a
    # process that simply asked once. Ask again before believing the empty list.
    $j = $null
    for ($attempt = 1; $attempt -le 4; $attempt++) {
        $r = Ghoz @('+list', '--json')
        if ($r.Code -eq 0) {
            try { $j = $r.Out | ConvertFrom-Json; break } catch { $j = $null }
        }
        Start-Sleep -Milliseconds (500 * $attempt)
    }
    if (-not $j) { return @() }
    $out = @()
    foreach ($w in $j.data.windows) {
        $panes = New-Object System.Collections.ArrayList
        foreach ($t in $w.tabs) { Add-Leaves $t.splits $panes }
        $out += [pscustomobject]@{
            Id     = $w.id
            Target = $w.target
            Title  = $w.title
            Panes  = @($panes | ForEach-Object { $_.id })
            # T2842: id + shell pid per pane, for Set-MarkChecked's fallback.
            Leaves = @($panes)
        }
    }
    return $out
}
function Add-Leaves($node, $acc) {
    if ($null -eq $node) { return }
    if ($node.type -eq 'leaf') { $acc.Add($node.terminal) | Out-Null; return }
    Add-Leaves $node.left $acc
    Add-Leaves $node.right $acc
}

function Get-MyWindow($windows) {
    if (-not $PaneId) { return $null }
    foreach ($w in $windows) { if ($w.Panes -contains $PaneId) { return $w } }
    return $null
}

function Test-Marked($w) {
    if (-not $w -or -not $w.Title) { return $false }
    return $w.Title.StartsWith($Marker)
}

function Set-Mark($paneId) {
    return Ghoz @('+rename', "--target=$paneId", "--title=$Marker $Label")
}
# T2842: mark, and SAY whether it worked. A rename by pane id fails when that
# id is ambiguous (two windows hold it); fall back to the window target that
# holds THIS process's pane. Returns @{ Ok; Line } - the line is what the
# caller prints, `MARK FAILED ...` whenever the title did not land.
function Set-MarkChecked($paneId) {
    $r = Set-Mark $paneId
    if ($r.Code -eq 0) { return @{ Ok = $true; Line = "  marked this window `"$Marker $Label`"" } }
    $first = "$($r.Out) $($r.Err)".Trim()
    # T2966: the user named this window, and +rename keeps a user's name. That
    # is not a failure to fix - the lock's pane id identifies the loop window
    # (list, health and the watchdog's re-entry all read it), so keep their
    # title and say so, rather than retry by target and print MARK FAILED.
    if (Test-UserRenamedRefusal $first) {
        $named = ''
        if ($first -match "renamed by the user \('([^']*)'\)") { $named = " '$($Matches[1])'" }
        return @{ Ok = $true; Line = "  kept the user's window title$named (no $Marker marker); this window is the loop by the pane id on the lock (T2966)" }
    }
    $pick = Select-LoopMarkTarget -Windows (Get-Windows) -PaneId $paneId -Ancestors (Get-SelfAncestorPids)
    if ($pick.Target) {
        $r2 = Ghoz @('+rename', "--target=$($pick.Target)", "--title=$Marker $Label")
        if ($r2.Code -eq 0) {
            return @{ Ok = $true; Line = "  marked this window `"$Marker $Label`" by target $($pick.Target) (rename by pane id failed: $first; $($pick.Why))" }
        }
        return @{ Ok = $false; Line = "  MARK FAILED: rename by pane id: $first; by target $($pick.Target): $("$($r2.Out) $($r2.Err)".Trim())" }
    }
    return @{ Ok = $false; Line = "  MARK FAILED: rename by pane id: $first; no fallback ($($pick.Why)). Mark by hand: ghoztty +rename --target=<window> --title=`"$Marker $Label`"" }
}
function Clear-Mark($paneId) {
    # An empty title unpins the window title; the pane's own title takes over.
    return Ghoz @('+rename', "--target=$paneId", '--title=')
}

function Send-Note($paneId, $text) {
    # T210: through a file when the exe supports it, never argv otherwise. This is
    # the duplicate-window message and it is prose - PowerShell 5.1 does not
    # escape an embedded `"` when it builds a native command line, and +send-keys
    # concatenates positional arguments with NO separator, so a re-tokenized note
    # arrives as run-together text. $GhozttyExe here is usually the INSTALLED
    # release, which can predate the flag, so the transport is probed not assumed.
    $keys = New-LoopSendKeysText -Exe $GhozttyExe -Text $text -Tag 'exec-note'
    try { return Ghoz (@('+send-keys', "--target=$paneId") + $keys.Args + @('Enter')) }
    finally { if ($keys.File) { Remove-Item -LiteralPath $keys.File -ErrorAction SilentlyContinue } }
}

# Identity must be forwarded to the lock, not re-derived there: the lock script
# would otherwise fall back to the CALLING shell's $env:GHOZTTY_PANE_ID, which
# is the harness's pane, not the one being claimed.
function Lock-Args([string]$action) {
    $a = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $lockScript, $action,
        '-Repo', $Repo, '-LockPath', $LockPath, '-StaleMinutes', $StaleMinutes)
    if ($PaneId) { $a += @('-PaneId', $PaneId) }
    if ($ClaudePid -gt 0) { $a += @('-ClaudePid', $ClaudePid) }
    return $a
}

function Get-LockStatus {
    $raw = & powershell @(Lock-Args 'status') -Json 2>&1 | Out-String
    try { return ($raw | ConvertFrom-Json) } catch { return $null }
}

$windows = Get-Windows
$mine = Get-MyWindow $windows

switch ($Action) {

    'list' {
        # T2966: the lock's pane id is the identity, the title is a label. A
        # window the user renamed is still the loop when it holds the lock
        # owner's pane, and reads EXEC with a note saying why.
        $ownerPane = Get-LoopLockOwnerPane -LockPath $LockPath
        $rows = foreach ($w in $windows) {
            $role = Get-LoopWindowRole -Window $w -Marker $Marker -OwnerPane $ownerPane
            [pscustomobject]@{
                target = $w.Target
                marked = ($role -ne '')
                role   = $role
                self   = ($null -ne $mine -and $w.Id -eq $mine.Id)
                title  = $w.Title
                pane   = @($w.Panes)[0]
            }
        }
        if ($Json) { $rows | ConvertTo-Json -Depth 4 }
        else {
            foreach ($r in $rows) {
                $flag = '     '
                if ($r.marked) { $flag = 'EXEC ' }
                $me = ''
                if ($r.self) { $me = '  <- this session' }
                $why = ''
                if ($r.role -eq 'lock-owner') { $why = '  (renamed by the user; holds the lock owner''s pane)' }
                "$flag$($r.target)  $($r.title)$me$why"
            }
        }
        exit 0
    }

    'mark' {
        if (-not $PaneId) { 'ERROR no pane id (not running in a Ghoztty pane)'; exit 2 }
        $m = Set-MarkChecked $PaneId
        if (-not $m.Ok) { "ERROR rename failed:$($m.Line)"; exit 2 }
        "MARKED pane=$PaneId title=`"$Marker $Label`""
        exit 0
    }

    'unmark' {
        if (-not $PaneId) { 'ERROR no pane id (not running in a Ghoztty pane)'; exit 2 }
        Clear-Mark $PaneId | Out-Null
        "UNMARKED pane=$PaneId"
        exit 0
    }

    'stop' {
        $path = Set-LoopStop -Repo $Repo -Path $StopPath -Reason $Reason
        "STOP REQUESTED $path"
        # Every other lane too: a lane reads the flag in its OWN worktree.
        if (-not $ThisLane -and -not $StopPath) {
            foreach ($ln in @(Get-LoopLanes -Repo $Repo)) {
                if ($ln.Self) { continue }
                $p = Set-LoopStop -Path $ln.StopPath -Reason $Reason
                "STOP REQUESTED $p (lane $($ln.Id))"
            }
        }
        if ($Reason) { "  reason: $Reason" }
        "  the turn in flight finishes normally - build, test, commit, push, merge."
        "  the NEXT claim refuses (exit 4), so no new task is picked up."
        "  resume with: powershell -NoProfile -File scripts\go-loop-exec.ps1 resume"
        if ($Force) {
            # Only for a loop that is already dead: releasing a live turn's lock
            # invites a second window to claim it mid-build.
            & powershell @(Lock-Args 'release') 2>&1 | Out-String | Out-Null
            if ($PaneId) { Clear-Mark $PaneId | Out-Null }
            "  -Force: lock released and window unmarked now"
        }
        exit 0
    }

    'resume' {
        # Every other lane first, each through its own worktree's copy of this
        # command (its flag, lock and watchdog live there), then this one.
        if (-not $ThisLane -and -not $StopPath) {
            foreach ($ln in @(Get-LoopLanes -Repo $Repo)) {
                if ($ln.Self) { continue }
                $other = Join-Path $ln.Root 'scripts\go-loop-exec.ps1'
                if (-not (Test-Path -LiteralPath $other)) { $other = $PSCommandPath }
                $laneArgs = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $other, 'resume', '-Repo', $ln.Root, '-ThisLane',
                    '-HeldTimeoutSeconds', $HeldTimeoutSeconds)
                if ($NoRecover) { $laneArgs += '-NoRecover' }
                "lane $($ln.Id) ($($ln.Root)):"
                $o = (& powershell @laneArgs 2>&1 | ForEach-Object { $_.ToString() } | Out-String).Trim()
                foreach ($line in ($o -split "`r?`n")) { if ($line.Trim()) { "  $line" } }
            }
            "lane $(Get-LoopLaneId -Repo $Repo) ($Repo):"
        }
        if (Clear-LoopStop -Repo $Repo -Path $StopPath) {
            "RESUMED stop request cleared"
        } else {
            "RESUMED no stop request was set (nothing to clear)"
        }

        # Clearing the flag used to be the whole of `resume`, and it said
        # "claim will take the loop again on the next turn" - a future that
        # cannot arrive (T1478). A stop makes the session running the loop
        # PARK: go.md step 0 tells it not to pick a task and not to
        # /reset-context, so it reports and goes idle at its composer. Nothing
        # then re-triggers it, so there is no next turn to claim anything. On
        # 2026-09-09 that left the loop down for seven minutes across three
        # recovery commands that each exited 0.
        #
        # So resume RESTARTS the loop and is judged on the loop coming back:
        # the watchdog's forced tick decides what the parked window needs
        # (a prompt typed into the idle session, a shim, or a new window) and
        # -WaitForHeldSeconds gates the verdict on the lock reaching `held`.
        if ($NoRecover) {
            "  -NoRecover: the stop flag is clear, but nothing was restarted"
            exit 0
        }
        # A loop that is already running needs nothing typed at it. -Force below
        # deliberately skips the watchdog's "is this session healthy" gate, so
        # without this a resume on a live loop would nudge a working turn.
        $cur = Get-LockStatus
        if ($cur -and $cur.state -eq 'held' -and $cur.owner_alive) {
            "  the loop is already running (pane=$($cur.pane_id)); nothing to restart"
            exit 0
        }
        $dog = Join-Path $PSScriptRoot 'go-loop-watchdog.ps1'
        $dogArgs = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $dog,
            '-Repo', $Repo, '-Once', '-Force', '-RearmMinutes', '0',
            '-WaitForHeldSeconds', $HeldTimeoutSeconds)
        if ($LockPath) { $dogArgs += @('-LockPath', $LockPath) }
        if ($StopPath) { $dogArgs += @('-StopPath', $StopPath) }
        if ($StatePath) { $dogArgs += @('-StatePath', $StatePath) }
        if ($LogPath) { $dogArgs += @('-LogPath', $LogPath) }
        if ($TaskDir) { $dogArgs += @('-TaskDir', $TaskDir) }
        if ($GhozttyExe) { $dogArgs += @('-GhozttyExe', $GhozttyExe) }
        "  restarting the loop (watchdog forced tick, up to ${HeldTimeoutSeconds}s for it to take the lock)"
        $out = (& powershell @dogArgs 2>&1 | ForEach-Object { $_.ToString() } | Out-String).Trim()
        $code = $LASTEXITCODE
        foreach ($line in ($out -split "`r?`n")) { if ($line.Trim()) { "    $line" } }
        if ($code -eq 0) {
            "RESUMED the loop is running again (lock held)"
            exit 0
        }
        "RESUME INCOMPLETE the stop flag is clear but the loop did not come back"
        "  read the loop pane: ghoztty +read --name=<pane>   (or go-loop-health.ps1 -Postmortem)"
        "  then retry: powershell -NoProfile -File scripts\go-loop-exec.ps1 resume"
        exit 5
    }

    'recover' {
        # THE APP IS GONE AND THE SESSION IS NOT (T849).
        #
        # Found closing out T478: the turn was complete and pushed, and
        # `/reset-context` answered "not in a Ghoztty pane". It was right - the
        # app had exited while ghoztty-agent.exe went on hosting this session's
        # ConPTYs. That is session persistence working exactly as designed, and
        # it is also the one state in which the loop cannot perpetuate itself,
        # because step 7's every path ends in "send keys to a pane". The
        # watchdog did recover it - after up to 45 minutes of dead time, which
        # is the safety net doing a job the turn should have done in seconds.
        #
        # The FIRST thing this asks is whether the app is really gone, because
        # "the reset failed" has many causes and only one of them is this one.
        # A running app means the failure was something else, and typing at a
        # live loop over a misdiagnosis is worse than reporting it.
        $probe = Ghoz @('+list', '--json')
        if ($probe.Code -eq 0) {
            "NOT THE APP-GONE CASE a Ghoztty app IS running and answering +list."
            "  Whatever failed, it was not 'there is nowhere to type'. Read the reset's own"
            "  log first: %TEMP%\reset-context-last.log (or /tmp/reset-context-last.log)."
            exit 2
        }
        # T4145: "+list does not answer" is not "no app". With the app's own exe
        # still running, the app is WEDGED (2026-12-05: a T4144 half-quit), and
        # launching another copy only hands it argv and exits - three times in an
        # hour that day. Say what is wrong, give up the lock (this session's UI is
        # in that wedged app, so the watchdog must be free to take over once it
        # is closed), and launch nothing. Exit 6: its own code, because neither
        # 2 (an app answers) nor 5 (a launch did not come back) is what happened.
        $appState = Get-GhozttyAppState -ListResult $probe -AppExePath $AppExePath -LogPath $AppLogPath -StartGraceSeconds $AppStartGraceSeconds
        if ($appState.State -in @('wedged', 'starting')) {
            if ($appState.State -eq 'wedged') { "APP WEDGED $(Format-GhozttyAppWedged $appState $AppExePath)" }
            else { "APP STARTING $AppExePath (pid=$($appState.Pid)) started $($appState.AgeSeconds)s ago and is not answering yet" }
            $rel = (& powershell @(Lock-Args 'release') 2>&1 | Out-String).Trim()
            foreach ($line in ($rel -split "`r?`n")) { if ($line.Trim()) { "  $($line.Trim())" } }
            "  nothing launched. Close the wedged app (or wait for it to quit); the watchdog re-enters"
            "  on its next tick once +list answers or the process is gone."
            exit 6
        }
        "APP GONE +list finds no running instance$(if ($probe.Err) { " ($($probe.Err))" })"

        # Give up the lock before asking for a replacement. Two reasons, and the
        # second is the one that bites: this session is detached with no UI and
        # is about to end, so holding the loop's lock would make every later
        # tick read `held` over a window nobody can see; and `Wait-LoopHeld`
        # below gates on exactly `held` + a live owner, which THIS session
        # already satisfies - so without the release the recovery would confirm
        # itself instantly and falsely.
        $rel = (& powershell @(Lock-Args 'release') 2>&1 | Out-String).Trim()
        foreach ($line in ($rel -split "`r?`n")) { if ($line.Trim()) { "  $($line.Trim())" } }
        # No Clear-Mark here, unlike `stop -Force`: unmarking the window is an
        # IPC call, and there is no app to receive it. The window is gone with
        # the app, so its title went with it.

        $dog = Join-Path $PSScriptRoot 'go-loop-watchdog.ps1'
        $dogArgs = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $dog,
            '-Repo', $Repo, '-Once', '-Force', '-RearmMinutes', '0',
            '-WaitForHeldSeconds', $HeldTimeoutSeconds)
        if ($LockPath) { $dogArgs += @('-LockPath', $LockPath) }
        if ($StopPath) { $dogArgs += @('-StopPath', $StopPath) }
        if ($StatePath) { $dogArgs += @('-StatePath', $StatePath) }
        if ($LogPath) { $dogArgs += @('-LogPath', $LogPath) }
        if ($TaskDir) { $dogArgs += @('-TaskDir', $TaskDir) }
        if ($GhozttyExe) { $dogArgs += @('-GhozttyExe', $GhozttyExe) }
        if ($NoRecover) {
            "  -NoRecover: the lock is released, but nothing was restarted"
            exit 0
        }
        "  launching a fresh loop window (watchdog forced tick, up to ${HeldTimeoutSeconds}s for it to take the lock)"
        $out = (& powershell @dogArgs 2>&1 | ForEach-Object { $_.ToString() } | Out-String).Trim()
        $code = $LASTEXITCODE
        foreach ($line in ($out -split "`r?`n")) { if ($line.Trim()) { "    $line" } }
        if ($code -eq 0) {
            "RECOVERED the loop is running again in a new window (lock held)"
            exit 0
        }
        "RECOVER INCOMPLETE the app was launched but the loop did not come back"
        "  read the watchdog's log: %TEMP%\ghoztty-go-loop-watchdog.log"
        "  then retry: powershell -NoProfile -File scripts\go-loop-exec.ps1 recover"
        exit 5
    }

    'claim' {
        # 0. Has somebody asked the queue to drain? Checked BEFORE the lock, so
        # a stop costs nothing and cannot be defeated by lock contention. Exit 4
        # is its own code: 3 means "another window is primary" and would send a
        # reader looking for a rival that does not exist.
        $stop = Get-LoopStop -Repo $Repo -Path $StopPath
        if ($stop) {
            "STOPPED by request at $($stop.requested_at) by $($stop.requested_by)"
            if ($stop.reason) { "  reason: $($stop.reason)" }
            "  do NOT pick up a task. The queue is drained by request, not broken."
            "  resume with: powershell -NoProfile -File scripts\go-loop-exec.ps1 resume"
            # Hand back the loop so nothing looks alive: an unreleased lock with
            # a stale heartbeat is precisely what the watchdog re-enters on.
            & powershell @(Lock-Args 'release') 2>&1 | Out-String | Out-Null
            if ($PaneId) { Clear-Mark $PaneId | Out-Null; "  unmarked this window" }
            exit 4
        }

        # 1. The lock is the arbiter.
        $acq = & powershell @(Lock-Args 'acquire') 2>&1 | Out-String
        $acqCode = $LASTEXITCODE
        $acq = $acq.Trim()

        if ($acqCode -eq 3) {
            # 2. Stand down - but only for a primary that is really there.
            $lock = Get-LockStatus
            $ownerPane = ''
            if ($lock) { $ownerPane = $lock.pane_id }
            $ownerWindow = $null
            foreach ($w in $windows) { if ($w.Panes -contains $ownerPane) { $ownerWindow = $w } }

            "STAND-DOWN $acq"
            if ($ownerWindow) {
                Send-Note $ownerPane ("$Marker duplicate execution window (pane $PaneId) stood down; " +
                    'you hold the loop lock and are primary.') | Out-Null
                "  notified primary in pane $ownerPane"
            } else {
                "  primary pane $ownerPane is not in this app's window list; standing down anyway"
            }
            if ($PaneId) { Clear-Mark $PaneId | Out-Null; "  unmarked this window" }
            if (-not $NoSelfClose -and $PaneId -and $ownerWindow) {
                "  closing this duplicate window"
                Ghoz @('+close', "--target=$PaneId") | Out-Null
            }
            exit 3
        }
        if ($acqCode -ne 0) { "ERROR acquire failed ($acqCode): $acq"; exit 2 }

        # 3. We are primary. Say so in the title, then clear out any rival.
        "PRIMARY $acq"
        if ($PaneId) {
            # T2842: never claim a mark that did not land.
            (Set-MarkChecked $PaneId).Line
        }

        # T783: is the loop's own harness stale? Reported here because this is
        # the one command every turn runs first, and because a loop-script edit
        # can arrive by `git pull` from a turn that never touched it. REPORTED,
        # never enforced: a claim that could exit nonzero over a stale stamp
        # would wedge the loop, which is the disease and not the cure. The teeth
        # are in `parity-tasks.ps1 validate`, at the pre-commit gate.
        # T1054: zig never evicts its build cache and this repo builds all day,
        # so the drive fills on roughly a monthly clock - and a full drive does
        # not announce itself. Every floor lane dies in five seconds with a bare
        # `error: Unexpected` from zig, which reads as red code, so a turn can
        # spend its whole context on a compiler error that is really a disk.
        # Reported (and cleared) HERE because this is the one command every turn
        # runs before it needs the disk, and because clearing is only safe when
        # no lane is mid-build - which at claim time is guaranteed. Never fatal
        # and never nonzero: a claim that can fail over housekeeping wedges the
        # loop. The check itself is O(1) on free space plus one non-recursive
        # directory enumeration, so a healthy box pays nothing for it.
        $cacheScript = Join-Path $PSScriptRoot 'build-cache.ps1'
        if (Test-Path -LiteralPath $cacheScript) {
            $cacheOut = & powershell -NoProfile -ExecutionPolicy Bypass -File $cacheScript sweep -Repo $Repo 2>&1 | Out-String
            foreach ($line in ($cacheOut -split "`r?`n")) { if ($line.Trim()) { "  $($line.Trim())" } }
        }
        # T4518: the idle soak daemon's private lane caches live OUTSIDE the
        # repo, so the sweep above never saw them, and they reached 383 GB and
        # left D: at 8 GB. Reported here (one line, read-only, never fatal);
        # the daemon itself caps each lane before its round.
        $soakScript = Join-Path $PSScriptRoot 'soak-daemon.ps1'
        if (Test-Path -LiteralPath $soakScript) {
            $soakOut = & powershell -NoProfile -ExecutionPolicy Bypass -File $soakScript cache -Repo $Repo 2>&1 | Out-String
            foreach ($line in ($soakOut -split "`r?`n")) { if ($line.Trim()) { "  $($line.Trim())" } }
        }

        $dueScript = Join-Path $PSScriptRoot 'guard-due.ps1'
        # T1236: a due row that the build machine CAN answer (`CiEvidence`,
        # today the MSI packaging row) is cleared here from CI's answer, before
        # the report below reads it - T1189 added `stamp-ci`, but it only ran
        # when a turn remembered to, which is the shape that let twelve turns
        # pass `-NoGuardDue`. The claim is the right moment because the run that
        # proves this code is the one the PREVIOUS turn's push started. The
        # content check inside stamp-ci is untouched: a run that built other
        # bytes stamps nothing. A stamp it does write is committed (and pushed)
        # here through the commit guard, so it is never stranded work. Never
        # fatal, like everything else in this block.
        if (Test-Path -LiteralPath $dueScript) {
            # -IgnoreRunState: the evidence here is the CI run, never the calling
            # process, so a claim made from inside a scored harness run (which
            # exports GHOZTTY_TEST_BODY=pending) must not be refused for it.
            $ciStampOut = & powershell -NoProfile -ExecutionPolicy Bypass -File $dueScript stamp-ci -DueOnly -IgnoreRunState -Repo $Repo 2>&1 | Out-String
            foreach ($line in ($ciStampOut -split "`r?`n")) { if ($line.Trim()) { "  $line" } }
            $newStamps = @([regex]::Matches($ciStampOut, '(?m)^\s*stamp:\s*(\S+)\s*$') | ForEach-Object { $_.Groups[1].Value })
            $commitGuard = Join-Path $PSScriptRoot 'git-commit-guard.ps1'
            if ($newStamps.Count -gt 0 -and $ciStampOut -match 'STAMPED FROM CI' -and (Test-Path -LiteralPath $commitGuard)) {
                # One line and comma-joined: `-File` binds every argument as one
                # string, and git-commit-guard splits -Paths on commas itself.
                $msg = 'chore(guard): advisory guard stamp cleared from CI at claim (T1236)'
                $cOut = & powershell -NoProfile -ExecutionPolicy Bypass -File $commitGuard commit -Repo $Repo -Paths ($newStamps -join ',') -Message $msg 2>&1 | Out-String
                foreach ($line in ($cOut -split "`r?`n")) { if ($line.Trim()) { "    $($line.Trim())" } }
            }
        }
        if (Test-Path -LiteralPath $dueScript) {
            $dueOut = & powershell -NoProfile -ExecutionPolicy Bypass -File $dueScript check -Repo $Repo 2>&1 | Out-String
            foreach ($line in ($dueOut -split "`r?`n")) { if ($line.Trim()) { "  $line" } }
        }

        # T948: arm the shared-index commit guard. core.hooksPath is LOCAL
        # config - it cannot arrive by `git pull`, and a clone where nobody ran
        # `install` has no guard at all - so it is re-asserted here, in the one
        # command every turn runs first. Idempotent and silent-ish when already
        # set; never fatal, because a repo that cannot take a hook config is
        # still a repo the loop must be able to work in.
        $guardScript = Join-Path $PSScriptRoot 'git-commit-guard.ps1'
        if (Test-Path -LiteralPath $guardScript) {
            $guardOut = & powershell -NoProfile -ExecutionPolicy Bypass -File $guardScript install -Repo $Repo 2>&1 | Out-String
            foreach ($line in ($guardOut -split "`r?`n")) { if ($line.Trim()) { "  $line" } }
        }

        # T957: keep the `upstream` remote wired up. Same argument as the commit
        # guard above and the same remedy: a remote is LOCAL config, so it cannot
        # arrive by `git pull` and a fresh clone has none - and without it every
        # sha docs\design\windows-parity-upstream-pull-plan.md pins is reachable
        # from no ref at all, which makes them `git gc` bait. Never fatal: a
        # fetch needs GitHub, and a loop that cannot claim because the network
        # is down is a worse failure than a stale upstream ref. Fetches at most
        # once a day.
        #
        # T1099: `ensure` also ANCHORS each plan sha with a local tag, and the
        # line printed below is now the full verdict rather than "upstream/main
        # resolved". It used to be the weaker one, which is why this block could
        # print UPSTREAM OK on the very turn whose acceptance run scored five
        # failures against this repo. It can print UPSTREAM PROBLEM now; it still
        # exits 0, because the teeth belong in test\win32\upstream-remote.ps1
        # (via guard-due), not in a claim that must never wedge.
        $upstreamScript = Join-Path $PSScriptRoot 'upstream-remote.ps1'
        if (Test-Path -LiteralPath $upstreamScript) {
            $upOut = & powershell -NoProfile -ExecutionPolicy Bypass -File $upstreamScript ensure -Repo $Repo 2>&1 | Out-String
            foreach ($line in ($upOut -split "`r?`n")) { if ($line.Trim()) { "  $line" } }
        }

        # T727: what is sitting in the install locations RIGHT NOW. Everything
        # `deliver-windows-build.ps1` checks, it checked as part of a DELIVERY -
        # so on 2026-08-10 both portable locations held a DEBUG ghoztty.exe
        # beside a release ghoztty.com for seventeen hours and nothing was ever
        # going to say so. The read-only audit runs at most once a day, out of
        # process with a deadline (a sleeping NAS is the one thing here that can
        # take minutes), and reports rather than refuses: a stale portable copy
        # is fixed by a delivery, which is a task, not something a claim may
        # block on. `deliver=` on scripts\go-loop-health.ps1 is the same verdict
        # for a reader that is not a turn.
        $auditScript = Join-Path $PSScriptRoot 'deliver-audit.ps1'
        if (Test-Path -LiteralPath $auditScript) {
            $auditOut = & powershell -NoProfile -ExecutionPolicy Bypass -File $auditScript -Repo $Repo 2>&1 | Out-String
            foreach ($line in ($auditOut -split "`r?`n")) { if ($line.Trim()) { "  $line" } }
        }

        # T1262: does THIS turn owe today's digest? T1223 put the answer on
        # go-loop-health.ps1, which a human or the supervisor reads - but the
        # turn that owes the digest reads this report, and on 2026-09-01 the
        # turn walked straight past go.md step 0.5. Asked through
        # lib\DigestState.ps1 so health and claim cannot disagree, with
        # -Turning because a claim IS a turn. Only the lane that owns the
        # morning block (morning-owner.ps1, T2115) is told it owes one; any
        # other lane is told who does. Reported, never refused: a claim that
        # could fail over a missing digest would wedge the loop, and the remedy
        # is the turn writing it, not a placeholder.
        . (Join-Path $PSScriptRoot 'lib\DigestState.ps1')
        $digestAsOf = $DigestAsOf
        if ($digestAsOf -eq [datetime]::MinValue) { $digestAsOf = Get-Date }
        $digest = Get-DigestState -Repo $Repo -AsOf $digestAsOf -Turning
        if ($digest.State -eq 'missing' -or $digest.State -eq 'partial') {
            $ownerScript = Join-Path $PSScriptRoot 'morning-owner.ps1'
            $ownerOut = ''; $ownerCode = 0
            if (Test-Path -LiteralPath $ownerScript) {
                $ownerOut = (& powershell -NoProfile -ExecutionPolicy Bypass -File $ownerScript -Repo $Repo 2>&1 | Out-String).Trim()
                $ownerCode = $LASTEXITCODE
            }
            if ($ownerCode -eq 3) {
                "  digest $($digest.Field) for $($digest.Date), and another lane owns the morning block - not this turn's to write"
            } elseif ($digest.State -eq 'partial') {
                # T1279: the file exists, so DIGEST OWED stays silent - but a
                # morning step whose H2 category is absent was skipped.
                $absent = (@($digest.Missing) | ForEach-Object { "## $_" }) -join ', '
                "  DIGEST INCOMPLETE: $($digest.Path) has no $absent - finish it before step 1 (go.md steps 0.5-0.7)"
            } else {
                "  DIGEST OWED: $($digest.Path) does not exist and it is past 05:00 - write it before step 1 (go.md steps 0.5-0.7; never backfill an older day)"
            }
        } else {
            "  digest $($digest.State) ($($digest.Date))"
        }

        # T2260: is a MAIN INTAKE due? It used to ride the morning block, so a
        # Mac commit waited up to a day just to be read. Now any lane's claim
        # asks main-intake.ps1 (main moved past the watermark AND the window
        # since the last intake has passed; BUSY while another lane holds the
        # lease). Reported, never refused - the remedy is this turn running
        # the intake before step 1, and a claim that refused over it would
        # wedge the loop on a network blip.
        $intakeScript = Join-Path $PSScriptRoot 'main-intake.ps1'
        if (Test-Path -LiteralPath $intakeScript) {
            $intakeOut = & powershell -NoProfile -ExecutionPolicy Bypass -File $intakeScript check -Repo $Repo 2>&1 | Out-String
            foreach ($line in ($intakeOut -split "`r?`n")) { if ($line.Trim()) { "  $line" } }
        }

        # T4106: is a CRASH intake due? Crash reports from the field land at
        # the collector grouped into issues, and only this read turns them
        # into tasks. Hourly, any lane; reported, never refused - the remedy
        # is the turn running `crash-intake.ps1 run` before step 1, and with
        # no collector to read (no token / org / project) it is a named SKIP.
        $crashScript = Join-Path $PSScriptRoot 'crash-intake.ps1'
        if (Test-Path -LiteralPath $crashScript) {
            $crashOut = & powershell -NoProfile -ExecutionPolicy Bypass -File $crashScript check -Repo $Repo 2>&1 | Out-String
            foreach ($line in ($crashOut -split "`r?`n")) { if ($line.Trim()) { "  $line" } }
        }

        # T1823: a shell "open with" picker sitting on the user's desktop is a
        # focus pull some earlier turn caused, and nothing else here would ever
        # say so. Reported, never refused - the picker is the user's to dismiss.
        $pickerScript = Join-Path $PSScriptRoot 'focus-pull-scan.ps1'
        if (Test-Path -LiteralPath $pickerScript) {
            $pickerOut = & powershell -NoProfile -ExecutionPolicy Bypass -File $pickerScript 2>&1 | Out-String
            foreach ($line in ($pickerOut -split "`r?`n")) { if ($line.Trim()) { "  $line" } }
        }

        # T829: did the box come back from its last reboot by itself, or did the
        # loop sit dead until somebody signed in? Reported HERE for the same
        # reason the guard report above is: this is the one command every turn
        # runs, and it is the first moment after a reboot that anything of ours
        # is alive to say so. Nothing can send a signal DURING that outage -
        # with no interactive session there is no process to send one - so the
        # signal is the first thing seen on the way back, and it is a measured
        # number rather than somebody's recollection. Idempotent on the boot
        # timestamp, so it speaks once per reboot and stays silent every other
        # turn.
        $bootScript = Join-Path $PSScriptRoot 'go-loop-boot.ps1'
        if (Test-Path -LiteralPath $bootScript) {
            $bootOut = & powershell -NoProfile -ExecutionPolicy Bypass -File $bootScript record -Repo $Repo 2>&1 | Out-String
            foreach ($line in ($bootOut -split "`r?`n")) { if ($line.Trim()) { $line } }
        }

        # T1335: an UNCORRECTED hardware error since the last report. The crash
        # hunt's most decisive possible evidence used to wait in the event log
        # for somebody to think of asking (T449 asked once, wrongly). Corrected
        # errors - hundreds a day here - print nothing at all; an uncorrected
        # one prints once, device named, and its time is watermarked beside the
        # lock so the next turn is silent until there is a new one. Reported,
        # never refused: the hardware log is not a state a turn can clear.
        $wheaScript = Join-Path $PSScriptRoot 'whea-report.ps1'
        if (Test-Path -LiteralPath $wheaScript) {
            $wheaMark = $LockPath -replace '\.lock\.json$', '.whea.json'
            if ($wheaMark -eq $LockPath) { $wheaMark = "$LockPath.whea.json" }
            $wheaOut = & powershell -NoProfile -ExecutionPolicy Bypass -File $wheaScript -Claim -WatermarkPath $wheaMark 2>&1 | Out-String
            foreach ($line in ($wheaOut -split "`r?`n")) { if ($line.Trim()) { $line } }
        }

        # T847: anything dirty in the tree RIGHT NOW is a dead turn's work -
        # this turn has not touched a file yet. The CLAUDE.md split sat
        # uncommitted for two days while task commits landed around it, because
        # nothing at any turn boundary was obliged to notice; this snapshot is
        # the noticing. Same division of labor as the guard-due report above:
        # reported here, enforced by `parity-tasks.ps1 validate`, which fails
        # while these paths are still dirty - fold them into their own commit,
        # revert them, or hand them to a filed task with
        # `parity-tasks.ps1 ack-stranded <Tid>` (the ack survives re-claims).
        # The snapshot lives NEXT TO THE LOCK, so a harness driving claim with
        # a fixture -LockPath never touches the real repo's snapshot. Caveat:
        # a manual mid-turn `claim` re-snapshots the turn's own uncommitted
        # edits as stranded; the validate failure that causes is loud and its
        # message says what to do, which beats a silent miss in both directions.
        $strandedPath = $LockPath -replace '\.lock\.json$', '.stranded.json'
        if ($strandedPath -eq $LockPath) { $strandedPath = "$LockPath.stranded.json" }
        $gitDirty = @(& git -C $Repo status --porcelain 2>$null)
        if ($LASTEXITCODE -ne 0) {
            "  (stranded-work check skipped: git status failed in $Repo)"
        } elseif (@($gitDirty | Where-Object { $_ }).Count -eq 0) {
            if (Test-Path -LiteralPath $strandedPath) {
                Remove-Item -LiteralPath $strandedPath -Force -ErrorAction SilentlyContinue
            }
            "  tree clean at claim"
        } else {
            $paths = @($gitDirty | Where-Object { $_ } | ForEach-Object { $_.Substring(3) })
            $ackTask = $null; $ackPaths = @()
            if (Test-Path -LiteralPath $strandedPath) {
                try {
                    $old = Get-Content -LiteralPath $strandedPath -Raw | ConvertFrom-Json
                    if ($old.ackTask) { $ackTask = [string]$old.ackTask; $ackPaths = @($old.ackPaths) }
                } catch { }
            }
            $snapDir = Split-Path -Parent $strandedPath
            if ($snapDir -and -not (Test-Path -LiteralPath $snapDir)) {
                New-Item -ItemType Directory -Path $snapDir -Force | Out-Null
            }
            ([ordered]@{
                takenAt  = (Get-Date).ToString('o')
                pane     = $PaneId
                paths    = $paths
                ackTask  = $ackTask
                ackPaths = $ackPaths
            } | ConvertTo-Json -Depth 4) | Out-File -FilePath $strandedPath -Encoding utf8
            "  STRANDED WORK: $($paths.Count) path(s) already dirty at claim (a dead turn's work) - validate will fail while they stay dirty; fold, revert, or ack-stranded them"
            foreach ($p in @($paths | Select-Object -First 8)) { "    $p" }
            if ($paths.Count -gt 8) { "    ... and $($paths.Count - 8) more" }
        }

        # T1057: is anything committed here that origin has never seen? The
        # tree being clean says nothing about that - a turn that committed and
        # died before pushing leaves a spotless tree and work only this box
        # has. Reported here and FAILED ON by `parity-tasks.ps1 validate`, the
        # same two-ended arrangement as stranded work above, because the rule
        # that says to push every commit (go.md step 4) had to be restated by
        # the user twice while it was honour-system.
        $pushGuard = Join-Path $PSScriptRoot 'git-commit-guard.ps1'
        if (Test-Path -LiteralPath $pushGuard) {
            $pushOut = & powershell -NoProfile -ExecutionPolicy Bypass -File $pushGuard unpushed -Repo $Repo 2>&1 | Out-String
            foreach ($line in ($pushOut -split "`r?`n")) { if ($line.Trim()) { "  $line" } }
        }

        # T2393: autostash entries on refs/stash. That stack is shared by every
        # worktree of this repo, so an entry a conflicting autostash pull left
        # behind sits there unlabelled until some turn pops it as its own.
        # Reported, never fatal: dropping one is the user's call, and the hook
        # in front of the shell tools (scripts\hooks\deny-git-autostash.ps1)
        # is what stops new ones.
        $stashRows = @(& git -C $Repo stash list '--format=%gd|%ci|%gs' 2>$null | Where-Object { $_ -match '\|(?:[^|]*: )?autostash$' })
        if ($stashRows.Count -gt 0) {
            $oldest = ($stashRows[-1] -split '\|', 3)
            "  STASH LITTER: $($stashRows.Count) autostash entr$(if ($stashRows.Count -eq 1) { 'y' } else { 'ies' }) on the shared stash (oldest $($oldest[0]) from $($oldest[1])) - not this turn's work; never pop one as your own, inspect with git stash show -p (T2393)"
        }

        # T3721: a previous turn kept the WSL VM up with wsl-run -KeepRunning
        # and never gave it back; vmIdleTimeout=-1 holds that memory until
        # somebody does. Reported, never fatal. Reads one file, no wsl.exe.
        try {
            . (Join-Path $PSScriptRoot 'lib\WslLease.ps1')
            $wslLease = Get-WslLeaseReport $Repo
            if ($wslLease) { "  $wslLease" }
        } catch { }

        # T1658: a test run a previous turn backgrounded and then reset away
        # from is still running - the claim reports stranded FILES above, and
        # this is the stranded RUN. Reported, never fatal: acceptance-parallel
        # and floor-lane already WAIT for it on the same lock; the line is so
        # the turn knows why, and reads that run's results instead of
        # re-running the same scripts beside it.
        try {
            . (Join-Path $PSScriptRoot 'lib\MachineLock.ps1')
            $inFlight = Get-TestRunInFlight -Repo $Repo
            if ($inFlight) {
                "  TEST RUN IN FLIGHT: $($inFlight.Text) holds this worktree's test-run lock - most likely a batch a previous turn started before its reset. acceptance-parallel and floor-lane will wait for it; read its results when it ends rather than running the same scripts beside it (T1658)"
            }
            # T3915: the same for a Linux run. wsl-run refuses a second clone
            # run outright; this line is how the turn learns why, before it
            # tries. On 2026-11-28 four stacked runs wedged the WSL service.
            $wslInFlight = Get-TestRunInFlight -Kind wslclone
            if ($wslInFlight) {
                "  WSL RUN IN FLIGHT: $($wslInFlight.Text) holds the WSL clone lock - most likely a Linux run a previous turn started before its reset. Another clone-mode wsl-run is refused until it ends; read that run's output instead of starting another (T3915)"
            }
        } catch {
            "  test-run lock not read ($($_.Exception.Message))"
        }

        # T1219: what did the build machine say about the commit this branch is
        # sitting on? Every push this loop makes starts a build and, until this
        # line, nothing in the turn ever read the answer - fork-ci's
        # windows-cross job was red for ten hours on 2026-08-31 with the exact
        # failure that later killed the win-v1.36.0 release run, and the release
        # was the first thing to notice. Same two-ended arrangement as stranded
        # and unpushed work above: REPORTED here (never fatal - a claim that can
        # exit nonzero over a build machine's mood would wedge the loop) and
        # FAILED ON by `parity-tasks.ps1 validate`. An in-progress run is
        # reported, not failed: this turn's own push is usually still building.
        $ciScript = Join-Path $PSScriptRoot 'ci-status.ps1'
        if (Test-Path -LiteralPath $ciScript) {
            $ciOut = & powershell -NoProfile -ExecutionPolicy Bypass -File $ciScript check -Repo $Repo 2>&1 | Out-String
            foreach ($line in ($ciOut -split "`r?`n")) { if ($line.Trim()) { "  $line" } }
        }

        # T1320: does the stall catch still recognise a REAL composer? Its only
        # tests render the box this repo believes Claude Code draws, so a chrome
        # change that moves the marker would read every pane as empty with every
        # arm still green. This pane is the loop's own Claude Code TUI, mid tool
        # call, so its composer is on screen right now - the one live sample
        # every turn is guaranteed to have. Reported, never refused (the remedy
        # is teaching go-loop-pane-probe.ps1 the new shape); the red line is
        # demonstrated in section BB of test\win32\go-loop-guard.ps1.
        if ($PaneId) {
            try {
                . (Join-Path $PSScriptRoot 'go-loop-pane-probe.ps1')
                $probe = Read-PaneState -PaneId $PaneId -GhozttyExe $GhozttyExe
                Format-PaneComposerReport -Shape $probe.Shape -Tail $probe.Tail -PaneId $PaneId
            } catch {
                "  composer not read (the pane probe threw: $($_.Exception.Message))"
            }
        }

        $dupes = @()
        foreach ($w in $windows) {
            if ($mine -and $w.Id -eq $mine.Id) { continue }
            if (Test-Marked $w) { $dupes += $w }
        }
        if ($dupes.Count -eq 0) { "  no duplicate execution windows"; exit 0 }

        foreach ($d in $dupes) {
            $pane = @($d.Panes)[0]
            # A marked window that holds MORE than one terminal is not a loop's
            # window alone, and its first pane is not known to be the loop's. On
            # 2026-12-22 the app died with the loop window holding the user's own
            # Claude session beside the loop pane; the relaunch restored that
            # window with its '[go-loop]' title, this claim closed Panes[0] (the
            # old loop pane, by luck of order) and left the title, and the next
            # claim would have typed "this window is closing" into the user's
            # session and closed it. So unpin the title and close nothing: a real
            # duplicate loop in there still reaches its own claim, reads BUSY and
            # stands itself down (section L of go-loop-guard.ps1).
            if (@($d.Panes).Count -gt 1) {
                $u = Clear-Mark $pane
                "  SHARED marked window target=$($d.Target) holds $(@($d.Panes).Count) panes title=`"$($d.Title)`" - unmarked (exit $($u.Code)), nothing closed; a duplicate loop in it stands down at its own claim"
                continue
            }
            "  DUPLICATE execution window target=$($d.Target) pane=$pane title=`"$($d.Title)`""
            Send-Note $pane ("$Marker this window is a duplicate execution window. " +
                "Pane $PaneId holds the loop lock and is primary. Stop working; this window is closing.") | Out-Null
            if ($NoClose) { "    (not closing: -NoClose)"; continue }
            Start-Sleep -Seconds $GraceSeconds
            $r = Ghoz @('+close', "--target=$pane")
            "    closed (exit $($r.Code))"
        }
        "  resolved $($dupes.Count) duplicate(s); continuing"
        exit 0
    }
}
