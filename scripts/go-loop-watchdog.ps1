# Watchdog for the go.md parity loop (tracker T139b).
#
# go.md says outright "Nothing supervises this loop": it perpetuates itself
# only through the /reset-context at the end of every turn, so a single turn
# that ends with a summary instead kills it silently. That has happened twice -
# six dead days (2026-07-21 -> 07-27) and again on 2026-07-28. This script is
# the supervisor: it watches the loop lock's heartbeat (scripts\go-loop-lock.ps1)
# and re-enters the loop when the heartbeat goes stale while tasks remain.
#
# Per tick:
#   0. If a stop has been requested (go-loop-exec.ps1 stop), do nothing at all.
#      This must come first: "tasks remain" is the re-entry trigger, so a
#      requested stop is exactly the state that would otherwise revive the loop.
#   1. If no open task file remains that this seat could work (status todo/
#      in-progress/blocked under docs\design\windows-parity-tasks\, minus
#      seat: mac tasks), do nothing - the loop is finished, not stuck.
#   2. Read the lock. Healthy (owner alive AND a recent sign of life AND a turn
#      that has completed recently) -> do nothing. Since T253 "sign of life" is
#      the newer of the heartbeat and the session transcript's mtime, so a turn
#      that is working beats it without anybody remembering to - see
#      scripts\go-loop-lock.ps1.
#
#      Since T1319 a sign of life is not enough on its own. A signal anything at
#      all can move - including this watchdog's own nudge, and including the
#      keystrokes that type a continuation into the composer and never send it -
#      cannot answer "is the loop WORKING". So the lock's `turn_age_minutes`
#      (which only a completed turn moves) is read too, and a held lock whose
#      turn has not completed inside -TurnStaleMinutes is re-entered anyway. A
#      pane holding UNSENT composer text trips the same wire at the lower
#      -TurnSuspectMinutes, because that is the exact shape that hid a 2h32m
#      stall behind a 31-minute transcript on 2026-09-04 - and since T1370 so
#      does an IDLE Claude TUI, which is what a turn truncated mid-sentence
#      leaves behind and what the composer arm cannot see.
#   3. Otherwise re-enter, choosing the cheapest action that fits:
#        a claude is alive IN THE PANE, pane not producing output
#                              -> send-keys the resume prompt + Enter
#                                 (the turn ended with a report; nudge it).
#                                 The default prompt is RESET-FIRST (T253) so
#                                 that a nudge landing on a session that was
#                                 alive after all costs a context reset, never
#                                 a second task in the same context.
#        pane alive but sitting at a shell prompt
#                              -> send-keys the resume shim + Enter
#        no lock at all, but the ledger's last pane is still open
#                              -> decide about THAT pane (T1478), which is the
#                                 parked-after-a-stop case: the session is idle
#                                 in a window nothing points at any more.
#        no lock / pane gone   -> +new-window running the resume shim
#      then hold off for -RearmMinutes so a wedged box is not spammed.
#
# None of those actions is evidence on its own: a focused window and a typed
# prompt both exit 0 over a loop that never comes back. -WaitForHeldSeconds
# gates the verdict on the LOCK reaching `held` instead (T1478).
#
# "A claude is alive IN THE PANE" is deliberately not "the pid I recorded is
# alive" (T241). A claude relaunched in the pane has a new pid and has not
# claimed the lock yet, so the recorded pid is a corpse while the pane is
# occupied - and on 2026-07-31 that made this script type the shim's PATH into
# a live Claude Code TUI, where it became a chat message. send-keys exit=0,
# nothing re-entered, no error anywhere. So the pane is asked directly
# (scripts\go-loop-pane-probe.ps1), and every typed re-entry is verified by
# reading the pane back afterwards.
#
# It also watches its own source and re-execs when this file or
# loop-session.ps1 changes, so an edit here takes effect without anyone
# remembering to restart a process that has been up for a week.
#
# Register it to autostart, which also starts it detached (no elevation needed;
# never start it with `Start-Process powershell -WindowStyle Hidden`, which
# flashes a focus-stealing console - T1192/T1198):
#   powershell -NoProfile -File scripts\go-loop-watchdog.ps1 -Install
#   powershell -NoProfile -File scripts\go-loop-watchdog.ps1 -Uninstall
#   powershell -NoProfile -File scripts\go-loop-watchdog.ps1 -Status
#
# -Install registers TWO things, because one of them is not enough (T440). The
# HKCU Run entry starts it at sign-in and that is all it ever does: on
# 2026-08-03 this process died at 09:14 and stayed dead for thirteen hours,
# because nothing between one logon and the next re-runs a Run entry. So
# -Install also creates a per-user scheduled task that re-launches this script
# every -ReviveMinutes. Re-launching is safe to do forever: the single-instance
# mutex makes it a no-op while the watchdog is alive, so the task is a revival
# trigger rather than a second supervisor.
#
# Every action is appended to %TEMP%\ghoztty-go-loop-watchdog.log, and every
# TICK - including the ticks where the right answer is to do nothing - stamps a
# heartbeat into the state file so a reader can tell "supervising quietly" from
# "gone" without reading a log to find out whether the silence-watcher is
# silent.
param(
    # Resolved in the body: the worktree this copy of the script lives in, so
    # lane B's watchdog supervises lane B without being told (T1984).
    [string]$Repo,
    [string]$LockPath,
    # One file per task (T479). The old -Tracker parameter pointed at
    # windows-parity-tasks.md, whose state table FROZE on 2026-07-29 when the
    # tasks moved one-per-file - the row count was fiction from then on, and
    # anyone tidying the historical table to zero would have switched this
    # supervisor off forever.
    [string]$TaskDir,
    [string]$GhozttyExe = "$env:LOCALAPPDATA\Programs\Ghoztty\ghoztty.exe",
    # RESET-FIRST, on purpose (T253). This text is typed into a session that may
    # be alive and mid-task: Claude Code QUEUES input received during a turn and
    # delivers it when the turn ends, so a bare "read go.md and go" starts a
    # SECOND task in a context that already holds one - the exact failure the
    # context rule exists to prevent. Phrased this way, a nudge that turns out to
    # be unnecessary costs a context reset instead of a rule violation, and a
    # nudge that was necessary does what step 7 would have done anyway.
    #
    # It deliberately does NOT begin with '/'. A leading slash opens Claude
    # Code's command menu, and the first Enter is then eaten selecting the
    # completion rather than submitting - the reset-context skill has to send
    # Enter twice and read the pane back to work around it, which is far too
    # much ceremony for an unattended safety net.
    [string]$ResumePrompt = 'Before starting any task, run /reset-context read go.md and go',
    # The same text, out of a FILE. Callers whose prompt is caller-authored (the
    # upgrade's resume prompt routinely carries quotes) must use this: passing it
    # as `powershell -File ... -ResumePrompt "<text>"` is the argv hop T210
    # exists to close. Wins over -ResumePrompt when the file is readable.
    [string]$ResumePromptFile,
    # No `--continue`: it resumes the MOST RECENT conversation in the repo, and
    # while a start-go controller chat is open that is the controller, not the
    # loop. On 2026-09-23 a forced re-entry opened a window that became a clone
    # of the controller, which declined to run the loop and tried to type the
    # loop prompt back into the controller's pane. The resume prompt resets
    # context before doing anything, so a fresh session loses nothing.
    [string]$ClaudeCommand = 'claude --dangerously-skip-permissions',
    # Lane-derived in the body ('main' for lane A, 'main-b' for lane B, T1984):
    # named targets are focused rather than recreated, so a shared name made lane
    # B's recovery focus lane A's window and report success.
    [string]$WindowTarget,
    [int]$PollSeconds = 300,
    [int]$StaleMinutes = 45,
    [int]$RearmMinutes = 20,
    # How many re-entries inside one unmoved turn before the log stops reading
    # like routine maintenance and says so (T1483). Three is one rearm window
    # short of an hour: long enough that a slow recovery is not shouted at,
    # short enough that 180 of them cannot pass unremarked for 63 hours.
    [int]$IneffectiveLimit = 3,
    # How long a NeedsUser alert stays told (T2097). The same blocker inside the
    # same unmoved turn is toasted once, then again after this many hours - a
    # toast dismissed at 3am is not a toast read.
    [double]$AlertRepeatHours = 12,
    # A quota that names when it clears is held until then rather than nudged
    # every -RearmMinutes (T1485): the retry lands this long after the reset,
    # and a hold never outlasts -QuotaFloorHours since the last re-entry, in
    # case the quota message is wrong.
    [double]$QuotaMarginMinutes = 2,
    [double]$QuotaFloorHours = 6,
    # The PROGRESS clock, beside the liveness one above (T1319). -StaleMinutes
    # asks "has anything touched this session lately"; these two ask "has the
    # loop finished a turn lately", which is the question a supervisor is for.
    # Defaults match go-loop-health.ps1's -TurnStaleMinutes so the observer and
    # the actor cannot disagree about what a stalled loop is.
    #
    # -TurnSuspectMinutes is the lower bar that the PANE unlocks: unsent text,
    # or a session with nothing in flight, plus no completed turn is a stalled
    # turn however fresh the transcript looks. Everything downstream still
    # applies - a pane that is producing output is never nudged - so these decide
    # when to LOOK, not when to type.
    [int]$TurnStaleMinutes = 180,
    [int]$TurnSuspectMinutes = 45,
    # The still-producing backstop's sample (T253). It was 5 lines over 8s, which
    # is too thin to tell "wedged" from "compiling": a session between phases, or
    # one whose bottom five lines are a static composer box, read as not
    # producing while the turn was alive. A whole screen over 20s catches the
    # spinner, the elapsed-time counter and any scrolling output, and 20s is free
    # here - the poll interval is 300s.
    [int]$ProbeGapSeconds = 20,
    [int]$ProbeLines = 60,
    [int]$VerifySeconds = 6,    # how long to give a shim'd pane to paint claude
    [string]$LogPath,
    # Overridable for the same reason LockPath and StatePath are: the harness
    # drives this script against the real repo with fixture state.
    [string]$StopPath,
    [string]$StatePath,
    [switch]$Once,          # single tick then exit (used by the acceptance test)
    # Recovery is gated on the LOOP, not on the exit code of the thing that
    # types (T1478). `+new-window` and `+send-keys` both answer "did the window
    # operation work", which is the one question that cannot see this failure:
    # on 2026-09-09 a resume, a forced tick and a `+new-window` all exited 0
    # over a loop that stayed down for seven minutes. With this set, a tick that
    # takes an action then polls the lock until it reads `held`, and says
    # RECOVERY UNCONFIRMED - and, under -Once, exits 5 - when it never does.
    # Zero (the daemon's default) keeps the poll loop non-blocking: the next
    # tick is the daemon's own confirmation.
    [int]$WaitForHeldSeconds = 0,
    # Negative control for the same arm. The history lookup below is what finds
    # a parked-but-idle loop pane once the lock is gone; this switch turns it
    # off so a test can prove the old behavior goes red.
    [switch]$NoPaneHistory,
    # Where Claude Code keeps its per-process session records and transcripts
    # (T1482). Test seams: the defaults are the real ~/.claude locations, and the
    # acceptance points them at fixtures to stage a pane the user has taken over.
    [string]$ClaudeSessionsDir = (Join-Path $env:USERPROFILE '.claude\sessions'),
    [string]$ClaudeProjectsRoot = (Join-Path $env:USERPROFILE '.claude\projects'),
    # Re-enter even though the lock looks healthy (T439). The two gates this
    # skips - "state is held" and the rearm hold-off - both exist to keep the
    # watchdog from interrupting a session that is working. A caller that KNOWS
    # the loop is broken while the lock still looks fine (the upgrade script,
    # whose resume prompt never landed) is the case they get wrong: the lock was
    # beaten minutes ago by the turn that launched the upgrade, so without this
    # the loop stays dead for up to -StaleMinutes. Everything downstream of the
    # gates still applies, including "the pane is still producing output, do not
    # nudge" - -Force says the heartbeat is not evidence, not that nothing is.
    [switch]$Force,
    [switch]$DryRun,        # decide and log, but take no action
    # T4145: the process whose presence means "the app is running" when +list
    # fails (default: the GUI exe -GhozttyExe names), and the app log the
    # wedged report quotes. Test seams; the defaults are the installed app's.
    [string]$AppExePath,
    [string]$AppLogPath = (Join-Path $env:LOCALAPPDATA 'ghoztty\ghoztty.log'),
    [int]$AppStartGraceSeconds = 30,
    # How often the revival scheduled task re-launches this script (T440). The
    # launch is a no-op whenever the watchdog is already alive, so this is the
    # WORST-CASE dead time after a crash, not a polling cost.
    [int]$ReviveMinutes = 10,
    # Test seam only. The single-instance mutex is global by design; an
    # acceptance script that needs its own short-lived watchdog (hermetic state
    # file, 2s poll) would otherwise be refused by the user's real one.
    # Lane-derived in the body (T1984): Global\GhozttyGoLoopWatchdog for lane A,
    # ...-b for lane B, so each lane gets its own supervisor.
    [string]$MutexName,
    [switch]$Install,
    [switch]$Uninstall,
    [switch]$Status         # report autostart + liveness, change nothing
)

$ErrorActionPreference = 'Continue'
# What this invocation was started with, so a self-restart hands the replacement
# the same switches (T1198). The re-exec used to pass -Repo alone, which in the
# harness meant a replacement on the LIVE mutex and log rather than the fixture's.
$BoundArgs = @{} + $PSBoundParameters

# Which loop lane this watchdog supervises (T1984). Every name that used to be a
# box-wide singleton - mutex, Run entry + revive task, log, resume shim, window
# target - is lane-qualified here, and lane A's are the historical names.
. (Join-Path $PSScriptRoot 'lib\LoopLane.ps1')
. (Join-Path $PSScriptRoot 'lib\LoopLedger.ps1')
. (Join-Path $PSScriptRoot 'lib\LoopMark.ps1')   # Get-LoopLockOwnerPane (T2966)
if (-not $Repo) { $Repo = Split-Path -Parent $PSScriptRoot }
$Lane = Get-LoopLaneId -Repo $Repo
if (-not $MutexName) { $MutexName = Get-LoopLaneWatchdogMutex $Lane }
if (-not $WindowTarget) { $WindowTarget = Get-LoopLaneWindowTarget $Lane }

if (-not $LockPath) { $LockPath = Join-Path (Join-Path $Repo 'temp') 'go-loop.lock.json' }
if (-not $TaskDir) { $TaskDir = Join-Path $Repo 'docs\design\windows-parity-tasks' }
if (-not $LogPath) { $LogPath = Get-LoopLaneWatchdogLog $Lane }
if (-not $StatePath) { $StatePath = Join-Path (Join-Path $Repo 'temp') 'go-loop.watchdog.json' }

$lockScript = Join-Path $PSScriptRoot 'go-loop-lock.ps1'
$probeScript = Join-Path $PSScriptRoot 'go-loop-pane-probe.ps1'
. $probeScript      # Get-PaneOccupant / Read-PaneOccupant
# New-LoopPromptFile / Get-LoopPromptNeedle (T210). Functions only, no side
# effects at load.
. (Join-Path $PSScriptRoot 'loop-session.ps1')
# Send-LoopUserAlert (T2097): the toast for a blocker only the user can clear.
. (Join-Path $PSScriptRoot 'lib\UserAlert.ps1')
# Get-LoopPidSessionVerdict (T1482): is the session in that pane still the loop's?
. (Join-Path $PSScriptRoot 'lib\LoopPaneSession.ps1')
# Get-GhozttyAppState (T4145): gone vs wedged, when +list does not answer.
. (Join-Path $PSScriptRoot 'lib\AppState.ps1')
. (Join-Path $PSScriptRoot 'lib\StaleWorktrees.ps1')   # Start-StaleWorktreeSweepIfDue (T4602)
. (Join-Path $PSScriptRoot 'lib\TempRetention.ps1')    # Start-TempSweepIfDue (T4615)
if (-not $AppExePath) { $AppExePath = Resolve-GhozttyAppExePath $GhozttyExe }
$runKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'
$runValue = Get-LoopLaneTaskName $Lane

function Log($m) {
    $line = "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss') $m"
    try { $line | Add-Content $LogPath } catch { }
    # Write-Host, not the pipeline: Invoke-Tick returns its action string and a
    # log line leaking into that stream would make the return value an array.
    Write-Host $line
}

# -ResumePromptFile wins over -ResumePrompt, but only when it actually reads: an
# unreadable or empty file must fall back to the default prompt rather than
# re-enter the loop with an empty message. Which one won is logged, because a
# re-entry that types the wrong prompt is the failure this whole file exists to
# catch.
if ($ResumePromptFile) {
    $fromFile = ''
    try { $fromFile = (Get-Content -LiteralPath $ResumePromptFile -Raw -ErrorAction Stop) } catch { $fromFile = '' }
    if ($fromFile -and $fromFile.Trim()) {
        $ResumePrompt = $fromFile.Trim()
        Log "resume prompt read from file ($($ResumePrompt.Length) chars): $ResumePromptFile"
    } else {
        Log "WARNING: -ResumePromptFile '$ResumePromptFile' is missing or empty; falling back to -ResumePrompt"
    }
}

# --- install / uninstall --------------------------------------------------

# Autostart is an HKCU Run entry (the mechanism T89h gave the local agent) PLUS
# a repeating per-user scheduled task. Neither alone is enough: a Run entry
# fires at sign-in only, so a watchdog that dies at 09:14 is gone until the next
# logon - which is exactly what happened on 2026-08-03 (T440).
#
# The task carries BOTH triggers now (T829). `schtasks /sc ONLOGON` does need
# elevation, which is why this was minute-repetition only for a year; the
# ScheduledTasks module registering an AtLogOn trigger for one's OWN account
# does not, measured on the box. So a session appearing revives the watchdog
# immediately instead of up to -ReviveMinutes later, and this loop stays
# installable from an ordinary session.
#
# The command itself is wscript.exe on a generated launcher, not powershell.exe
# (T1192): a Run entry firing powershell at sign-in gets a console before it can
# read -WindowStyle Hidden, and with Windows Terminal as the default terminal
# application that console is a real window that takes focus. go-loop-boot.ps1
# owns the launcher, so the Run entry and the revive task cannot end up with two
# different launch shapes; it prints the command line to use.
function Get-RunCommand {
    $bootScript = Join-Path $PSScriptRoot 'go-loop-boot.ps1'
    $out = (& powershell -NoProfile -ExecutionPolicy Bypass -File $bootScript launcher `
        -Repo $Repo -WatchdogScript $PSCommandPath 2>&1 | Out-String).Trim()
    if ($LASTEXITCODE -eq 0 -and $out -match '^wscript') { return $out }
    # Loud rather than silent: a Run entry is only read at sign-in, so a quiet
    # fallback here would not be noticed until the next reboot.
    Log "WARNING: could not build the windowless launcher ($out); falling back to powershell"
    return "powershell -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$PSCommandPath`" -Repo `"$Repo`""
}

# The two starts a person is present for go the same way (T1198): -Install
# starting the daemon by hand, and the daemon re-executing itself when its
# source changes. Both were `Start-Process powershell -WindowStyle Hidden`, which
# flashes a focus-stealing console for the reason given above. The generated
# launcher is argument-free and the re-exec has to carry this invocation's
# switches, so this writes its own one-shot VBS of the same shape under the
# repo's temp\ and starts it with wscript.exe, which is GUI-subsystem and gets
# no console at all.
function ConvertTo-ProcessArg([string]$a) {
    if ($a -ne '' -and $a -notmatch '[\s"]') { return $a }
    # CommandLineToArgvW rules: backslashes before a quote double, the quote
    # escapes; a trailing run of backslashes doubles before the closing quote.
    $q = [regex]::Replace($a, '(\\*)"', { param($m) ($m.Groups[1].Value * 2) + '\"' })
    $q = [regex]::Replace($q, '(\\+)$', { param($m) $m.Groups[1].Value * 2 })
    return '"' + $q + '"'
}

function Start-WatchdogWindowless {
    param([string[]]$ArgumentList)
    $cmd = (@('powershell.exe') + @($ArgumentList | ForEach-Object { ConvertTo-ProcessArg $_ })) -join ' '
    $dir = Join-Path $Repo 'temp'
    if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
    $vbs = Join-Path $dir 'go-loop-watchdog-relaunch.vbs'
    # VBS string literals escape a quote by doubling it.
    $body = @(
        "' GENERATED by scripts\go-loop-watchdog.ps1 (T1198) - rewritten on every start.",
        'Option Explicit',
        'Dim shell',
        'Set shell = CreateObject("WScript.Shell")',
        "shell.Run `"$($cmd -replace '"', '""')`", 0, False"
    )
    Set-Content -LiteralPath $vbs -Value $body -Encoding ASCII
    Start-Process -FilePath 'wscript.exe' -ArgumentList @('//B', '//Nologo', "`"$vbs`"") | Out-Null
}

# The arguments a replacement daemon is started with: this invocation's own,
# minus the one-shot mode switches, with -Repo resolved.
function Get-RelaunchArgs {
    $a = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $PSCommandPath, '-Repo', $Repo)
    foreach ($k in @($BoundArgs.Keys | Sort-Object)) {
        if ($k -in @('Repo', 'Install', 'Uninstall', 'Status', 'Once')) { continue }
        $v = $BoundArgs[$k]
        if ($v -is [System.Management.Automation.SwitchParameter]) {
            if ($v.IsPresent) { $a += "-$k" }
        } else {
            $a += "-$k"; $a += [string]$v
        }
    }
    return $a
}

function Test-ReviveTask {
    & schtasks /query /tn $runValue *> $null
    return ($LASTEXITCODE -eq 0)
}

# Ask the single-instance mutex, not the process list: a command-line match on
# the script name also matches the shell that is running -Install right now.
function Test-WatchdogRunning {
    $m = New-Object System.Threading.Mutex($false, $MutexName)
    try {
        if ($m.WaitOne(0)) { $m.ReleaseMutex(); return $false }
        return $true
    } finally { $m.Dispose() }
}

# The long-running watchdog is the invocation with no mode switch; -Install /
# -Uninstall / -Once shells must never be mistaken for it.
function Get-WatchdogProcs {
    return @(Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" | Where-Object {
        $_.CommandLine -like '*go-loop-watchdog.ps1*' -and
        $_.CommandLine -notlike '*-Install*' -and
        $_.CommandLine -notlike '*-Uninstall*' -and
        $_.CommandLine -notlike '*-Status*' -and
        $_.CommandLine -notlike '*-Once*'
    })
}

if ($Install) {
    $cmd = Get-RunCommand
    Set-ItemProperty -Path $runKey -Name $runValue -Value $cmd
    Log "installed Run entry $runValue -> $cmd"

    # The task's SHAPE lives in one place (T829). It used to be a `schtasks
    # /create /sc MINUTE` right here, which registered the Task Scheduler
    # defaults along with the schedule: battery-gated, 72-hour execution limit,
    # and no logon trigger - so a laptop on battery never revived, the 72-hour
    # limit killed the very watchdog the task had started, and a session
    # appearing waited up to -ReviveMinutes to be noticed. go-loop-boot.ps1
    # owns the shape and reads it back after registering; two owners of one
    # task is how the flags drift apart again.
    $bootScript = Join-Path $PSScriptRoot 'go-loop-boot.ps1'
    $out = (& powershell -NoProfile -ExecutionPolicy Bypass -File $bootScript install `
        -Repo $Repo -WatchdogScript $PSCommandPath -TaskName $runValue -ReviveMinutes $ReviveMinutes 2>&1 |
        Out-String).Trim()
    if ($LASTEXITCODE -eq 0) { Log "installed revive task $runValue (at logon + every ${ReviveMinutes}m)" }
    else { Log "WARNING: could not install the revive task (exit $LASTEXITCODE): $out" }

    if (Test-WatchdogRunning) {
        Log "watchdog already running (pid $((Get-WatchdogProcs).ProcessId -join ', '))"
        exit 0
    }
    Start-WatchdogWindowless (Get-RelaunchArgs)
    Log 'watchdog started'
    exit 0
}
if ($Uninstall) {
    Remove-ItemProperty -Path $runKey -Name $runValue -ErrorAction SilentlyContinue
    & schtasks /delete /tn $runValue /f *> $null
    Get-WatchdogProcs | ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
    Log "uninstalled Run entry + revive task $runValue and stopped any running watchdog"
    exit 0
}

# --- helpers --------------------------------------------------------------

# How many open tasks THIS seat could still work: files under $TaskDir whose
# frontmatter status is todo/in-progress/blocked(...), minus `seat: "mac"`
# tasks - parity-tasks.ps1 `next` will never hand one of those to this box, so
# they cannot justify re-entering a loop that would find nothing to do (T479).
#
# The status sweep is a whole-file grep on purpose: a body line that happens to
# start with `status: "todo"` (a task quoting the frontmatter format) can only
# INFLATE the count, and an inflated count keeps the supervisor alive - the safe
# direction. The seat check errs the other way (a false mac match deflates), so
# it reads only the frontmatter block of the open files it filters.
function Get-RemainingTasks {
    if (-not (Test-Path $TaskDir)) { return -1 }   # unknown: never blocks re-entry
    $open = @(Select-String -Path (Join-Path $TaskDir 'T*.md') `
            -Pattern '^status:\s*"?(todo|in-progress|blocked)' -List `
            -ErrorAction SilentlyContinue | ForEach-Object Path)
    if ($open.Count -eq 0) {
        # A task dir with no task files at all is a broken checkout, not a
        # finished project: stay "unknown" rather than declaring the loop done.
        if (@(Get-ChildItem -Path $TaskDir -Filter 'T*.md' -ErrorAction SilentlyContinue).Count -eq 0) { return -1 }
        return 0
    }
    # This lane's seat (LoopLane.ps1): `win` for a Windows lane, `linux` for lane
    # 'l'. A task counts when its seat is this lane's or `any`; no `seat:` field
    # means `win`. Before the Linux lane this skipped `mac` only, which counted
    # every `seat: linux` task as Windows work.
    $mySeat = Get-LoopLaneSeat $Lane
    $remaining = 0
    foreach ($p in $open) {
        $seat = 'win'
        foreach ($line in @(Get-Content -Path $p -TotalCount 40 -ErrorAction SilentlyContinue | Select-Object -Skip 1)) {
            if ($line -match '^---') { break }                       # end of frontmatter
            if ($line -match '^seat:\s*"?(\w+)') { $seat = $Matches[1].ToLowerInvariant(); break }
        }
        if ($seat -eq $mySeat -or $seat -eq 'any') { $remaining++ }
    }
    return $remaining
}

# -NoPaneProbe is load-bearing (T440). `status` now answers "is the loop alive"
# with the PANE's opinion when the recorded pid is dead, which is right for
# every reader - and wrong for this one. "The recorded pid is a corpse but a
# claude is sitting in the pane" is not a healthy loop to the watchdog, it is
# its single most important cue: that is the relaunched-but-idle session (T241,
# T439), and the whole nudge path below exists to re-enter it. Reading it as
# `held` would make the watchdog do nothing in exactly the case it was built
# for. So it asks the pid question here and decides about the pane itself,
# further down, with a probe it can act on.
function Get-Lock {
    $raw = & powershell -NoProfile -ExecutionPolicy Bypass -File $lockScript status `
        -Repo $Repo -LockPath $LockPath -StaleMinutes $StaleMinutes -NoPaneProbe -Json 2>&1 | Out-String
    try { return ($raw | ConvertFrom-Json) } catch { return $null }
}

# The loop's last known pane, from the lock's own append-only ledger (T1478).
#
# `Get-Lock` can only name a pane while a lock EXISTS, and the shape this
# answers is the one where it does not: a stop request makes the next claim
# RELEASE the lock and unmark the window, so the session parks at its composer
# with nothing anywhere pointing at it. The watchdog then read `state=free`,
# found no pane, and logged "no live loop pane, opening a new window" over a
# window that was open and occupied - while `+new-window --target=main` focused
# that same window (named targets are focused, not recreated) and exited 0.
# Three commands, three successes, seven minutes down.
#
# The ledger is written on every transition including `release`, so the pane
# that parked is the last row's pane_id. It is a CANDIDATE, never an answer:
# the pane must still exist, and the occupant probe below decides what - if
# anything - to type into it.
function Get-HistoryPane {
    $path = Join-Path (Split-Path -Parent $LockPath) 'go-loop-history.jsonl'
    if (-not (Test-Path $path)) { return '' }
    $rows = @(Get-Content -Path $path -Tail 40 -ErrorAction SilentlyContinue)
    for ($i = $rows.Count - 1; $i -ge 0; $i--) {
        $row = $null
        try { $row = $rows[$i] | ConvertFrom-Json } catch { continue }
        if ($row -and $row.pane_id) { return [string]$row.pane_id }
    }
    return ''
}

function Invoke-Ghoztty($argList) {
    # T279: the command line is built HERE, not by PowerShell 5.1, whose builder
    # copies an embedded `"` through unescaped and drops a trailing `\` into the
    # closing quote. This path carries a generated shim PATH and a pane's
    # `--command=`, both of which can contain either.
    #
    # It also settles T663 for this script: reaching CreateProcess directly
    # captures a GUI-subsystem exe's stdout with no `2>&1` merge, so a stderr
    # line can no longer land inside the `+list --json` this parses.
    $r = Invoke-NativeExact -FilePath (Resolve-GhozttyCliExe $GhozttyExe) -Arguments @($argList)
    return @{ Code = $r.Code; Out = $r.Out.Trim(); Err = $r.Err.Trim() }
}

function Test-PaneExists($paneId) {
    if (-not $paneId) { return $false }
    $r = Invoke-Ghoztty @('+list', '--json')
    if ($r.Code -ne 0) { return $false }
    return ($r.Out -match [regex]::Escape($paneId))
}

# The window name a re-entry may open (T2663).
#
# Named targets are focused, not recreated, so `+new-window --target=main` is
# only a re-entry when no OTHER window already answers to `main`. And `main`
# is exactly the name the user's own chat gets (the upgrade script opens it
# as --target=main): on 2026-11-03 07:01 a forced re-entry focused the
# controller chat's window, exited 0, opened nothing, and the lock never
# reached held. So the configured name is used only when it is free or is
# already this lane's marked loop window; when a window that is NOT ours holds
# it, the re-entry opens under `<target>-loop` instead - a name nothing but this
# function ever gives a window, so it is trusted marked or not (a re-entry
# whose session has not claimed yet is unmarked, and a rearm must focus it
# rather than open a second one). A `+list` that cannot be read keeps the
# configured name: that is the pre-T2663 behavior, never a worse one.
#
# -ForeignPane (T4697): the pane this tick just judged to be the user's own
# session (T1482). Its window is never the re-entry's, even though the lock
# still names that pane: on 2026-12-31 the T2966 rule below handed `main` back
# for it, so `+new-window` only focused the user's window and exited 0, twice.
function Resolve-ReentryTarget([string]$ForeignPane = '') {
    $r = $null
    try { $r = Invoke-Ghoztty @('+list', '--json') } catch { $r = $null }
    if (-not $r -or $r.Code -ne 0) { return $WindowTarget }
    $j = $null
    try { $j = $r.Out | ConvertFrom-Json } catch { return $WindowTarget }
    $marker = Get-LoopLaneMarker $Lane
    foreach ($w in @($j.data.windows | ForEach-Object { $_ })) {
        if ([string]$w.target -ne $WindowTarget) { continue }
        $title = [string]$w.title
        if ($ForeignPane -and (ConvertTo-Json $w -Depth 12 -Compress) -match [regex]::Escape($ForeignPane)) {
            $alt = "$WindowTarget-loop"
            Log "  re-entry target '$WindowTarget' holds pane $ForeignPane, which is the user's session now - opening as '$alt' instead (T4697)"
            return $alt
        }
        if ($title.StartsWith($marker, [StringComparison]::Ordinal)) { return $WindowTarget }
        # T2966: a window the USER renamed is still the loop's when it holds the
        # pane the lock names - re-enter it rather than open a second window.
        $ownerPane = Get-LoopLockOwnerPane -LockPath $LockPath
        if ($ownerPane -and (ConvertTo-Json $w -Depth 12 -Compress) -match [regex]::Escape($ownerPane)) {
            Log "  re-entry target '$WindowTarget' was renamed by the user ('$title'); it holds the lock's pane $ownerPane, so it is still the loop's (T2966)"
            return $WindowTarget
        }
        $alt = "$WindowTarget-loop"
        Log ("  re-entry target '$WindowTarget' is held by a window that is not this lane's loop " +
             "(title '$title', no '$marker' marker) - opening as '$alt' instead, so the re-entry " +
             "opens a window rather than focusing somebody else's (T2663)")
        return $alt
    }
    return $WindowTarget
}

# Is there an APP to talk to at all (T849)? Distinct from Test-PaneExists, which
# answers `$false` for both "that pane is closed" and "nothing is listening" -
# the same answer for two states whose recoveries are opposite. Every IPC verb
# needs a running instance, so when this is false the last-resort branch must
# LAUNCH one rather than ask one to open a window.
#
# An unreachable or missing exe counts as no app: it is the same dead end from
# where the caller stands, and a probe that throws must never take the
# supervisor down with it.
# T4145: a failed +list is GONE only when no process runs the app's exe; with one running it is
# WEDGED (or still STARTING), and launching a copy beside it is futile - the
# copy hands its argv over and exits (2026-12-05: three such launches in an hour).
function Get-AppState {
    $r = $null
    try { $r = Invoke-Ghoztty @('+list', '--json') } catch {
        Log "  note: the app probe failed ($($_.Exception.Message)); checking for the app's process"
        $r = @{ Code = -1; Out = ''; Err = $_.Exception.Message }
    }
    try {
        return Get-GhozttyAppState -ListResult $r -AppExePath $AppExePath -LogPath $AppLogPath -StartGraceSeconds $AppStartGraceSeconds
    } catch {
        Log "  note: the app-process check failed ($($_.Exception.Message)); treating the app as gone"
        return [pscustomobject]@{ State = $(if ($r.Code -eq 0) { 'running' } else { 'gone' }); Pid = 0; AgeSeconds = 0; StallLine = ''; Err = '' }
    }
}

# A stale heartbeat with a live claude means the turn ended without a reset -
# unless the session is simply mid-task and slow. Sample the pane twice: output
# that is still moving means it is working, so leave it alone.
#
# Since T253 this is the SECOND line of defence, not the first - the lock's own
# freshness now follows the session transcript, so a working turn rarely reaches
# here at all. It is still widened, because a backstop that cannot tell a
# compiling session from a wedged one is not a backstop (see -ProbeLines).
function Test-PaneProducing($paneId, $gapSeconds = $ProbeGapSeconds, $lines = $ProbeLines) {
    $a = Invoke-Ghoztty @('+read', "--name=$paneId", "--lines=$lines")
    if ($a.Code -ne 0) { return $false }
    Start-Sleep -Seconds $gapSeconds
    $b = Invoke-Ghoztty @('+read', "--name=$paneId", "--lines=$lines")
    if ($b.Code -ne 0) { return $false }
    return ($a.Out -ne $b.Out)
}

# The resume command carries a quoted prompt; sending it through send-keys or
# --command as one argument is exactly the quoting that T138's upgrade script
# got wrong (its log shows `--continue read`, the prompt truncated at the first
# space). A generated .cmd shim sidesteps every layer of quoting.
function New-ResumeShim {
    $path = Get-LoopLaneResumeShim $Lane
    $body = @(
        '@echo off',
        "cd /d `"$Repo`"",
        "$ClaudeCommand `"$ResumePrompt`""
    ) -join "`r`n"
    Set-Content -Path $path -Value $body -Encoding ascii
    return $path
}

# The lock names a dead pid but the pane holds a live claude (T241): point the
# lock at that claude so the next tick reads `healthy` instead of re-deciding.
# Only when it is unambiguous - guessing an owner is worse than leaving the
# lock stale, because the nudged session rewrites it at go.md step 0 anyway.
function Invoke-Adopt($lock, $paneId) {
    if (-not $lock -or -not $paneId) { return }
    $recorded = $null
    if ($lock.claude_start) {
        try {
            $recorded = [datetime]::Parse($lock.claude_start, [Globalization.CultureInfo]::InvariantCulture,
                [Globalization.DateTimeStyles]::RoundtripKind)
        } catch { $recorded = $null }
    }
    $cands = @(Get-Process claude -ErrorAction SilentlyContinue | Where-Object {
        $start = $null
        try { $start = $_.StartTime } catch { $start = $null }
        (-not $recorded) -or (-not $start) -or ($start -gt $recorded)
    })
    if ($cands.Count -ne 1) {
        Log "  adopt skipped: $($cands.Count) candidate claude process(es); the nudged session will reclaim the lock itself"
        return
    }
    $out = & powershell -NoProfile -ExecutionPolicy Bypass -File $lockScript adopt `
        -Repo $Repo -LockPath $LockPath -PaneId $paneId -ClaudePid $cands[0].Id 2>&1 | Out-String
    Log "  adopt pid=$($cands[0].Id): $($out.Trim())"
}

function Read-State {
    if (-not (Test-Path $StatePath)) { return $null }
    try { return (Get-Content $StatePath -Raw | ConvertFrom-Json) } catch { return $null }
}

# Merge rather than overwrite: the state file now carries two independent
# stories - the last RE-ENTRY (for the rearm hold-off) and the last TICK (for
# anyone asking whether this process still exists). Writing one must not erase
# the other.
function Update-State($fields) {
    $dir = Split-Path -Parent $StatePath
    if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Force $dir | Out-Null }
    $obj = [ordered]@{}
    $cur = Read-State
    if ($cur) { foreach ($p in $cur.PSObject.Properties) { $obj[$p.Name] = $p.Value } }
    foreach ($k in $fields.Keys) { $obj[$k] = $fields[$k] }
    $tmp = "$StatePath.$PID.tmp"
    ($obj | ConvertTo-Json -Depth 5) | Out-File -FilePath $tmp -Encoding utf8
    # T2497: replace in ONE step. `Move-Item -Force` over an existing file
    # deletes the destination and then renames, so a reader (-Status, the
    # health line) landing between the two saw no state at all - and a process
    # killed there left none: P9 read "last tick: never" off a watchdog that had
    # ticked a dozen times. File.Replace swaps the content atomically; the
    # first write (no destination yet) and a replace refused by a reader's
    # handle fall back to the move.
    try {
        if (Test-Path -LiteralPath $StatePath) {
            # .NET resolves relative paths against the process directory, not
            # PowerShell's location, so hand it provider paths.
            [IO.File]::Replace((Resolve-Path -LiteralPath $tmp).ProviderPath,
                (Resolve-Path -LiteralPath $StatePath).ProviderPath, $null)
            return
        }
    } catch { }
    Move-Item -Force $tmp $StatePath
}

function Write-State($action) {
    Update-State @{ last_action = $action; last_action_at = (Get-Date).ToString('o') }
}

# --- the repetition clock (T1483) -------------------------------------------
#
# A re-entry is only worth taking if the LAST one achieved something, and until
# now nothing here asked. `last_action_at` says when the watchdog last typed;
# these two say whether any of it worked. The key is the turn the loop was on
# when the action fired, so the count resets the moment a turn completes and
# climbs only while the same one refuses to move.

# Get-LoopTurnKey and Get-LoopIneffectiveCount are the pure halves, in
# loop-session.ps1 - so the harness can compute the same key the watchdog will,
# rather than asserting against a number only this file knows how to derive.
function Get-IneffectiveCount([string]$turnKey) {
    return (Get-LoopIneffectiveCount -State (Read-State) -TurnKey $turnKey)
}

function Add-Ineffective([string]$turnKey, $blocker) {
    Update-State @{
        recovery_turn_key    = $turnKey
        recovery_ineffective = (Get-IneffectiveCount $turnKey) + 1
        recovery_blocked     = [bool]$blocker.Blocked
        recovery_blocked_kind = [string]$blocker.Kind
        recovery_blocked_why  = [string]$blocker.Why
        recovery_blocked_resets_at = [string]$blocker.ResetsAt
        recovery_needs_user   = $false
        recovery_remedy       = ''
    }
}

# The beacon this watchdog is judged by (T440). A supervisor that is doing its
# job writes no actions at all, so "last action" cannot distinguish healthy from
# gone - and the only other evidence was a log that stops, which nobody reads
# until they already suspect. Every tick stamps this instead.
#
# ONLY the long-running daemon writes it. A -Once tick (the acceptance harness,
# and the upgrade script's -Force handoff) is a process that exits seconds
# later; stamping its pid here would report the supervisor as dead moments after
# a handoff that worked.
function Write-Health($tickAction) {
    if ($Once) { return }
    Update-State @{
        watchdog_pid  = $PID
        watchdog_host = $env:COMPUTERNAME
        tick_at       = (Get-Date).ToString('o')
        poll_seconds  = $PollSeconds
        last_tick     = $tickAction
    }
}
function Get-MinutesSinceAction {
    $s = Read-State
    if (-not $s -or -not $s.last_action_at) { return [double]::PositiveInfinity }
    try { return ((Get-Date) - [datetime]::Parse($s.last_action_at, [Globalization.CultureInfo]::InvariantCulture,
            [Globalization.DateTimeStyles]::RoundtripKind)).TotalMinutes }
    catch { return [double]::PositiveInfinity }
}

# The ledger heartbeat (T1981 -> T1984). A lane's claim on its task is only
# touched by `note` and `set-status`, and a turn can run an hour without either,
# so the claim needs a pulse that does not depend on the turn remembering. This
# is it, on a HEALTHY tick only: a dead lane's claim must age out, which is the
# whole point of the TTL. It refreshes this lane's claim on each task its
# worktree has in-progress; Update-LedgerClaimTouch refuses a claim another lane
# holds, so it can never extend somebody else's. Returns a log suffix, never
# throws.
function Update-LaneClaimTouch {
    if ($DryRun -or $Once) { return '' }
    $ledger = Get-LedgerPath
    if (-not $ledger) { return '' }
    try {
        $ids = @(Select-String -Path (Join-Path $TaskDir 'T*.md') -Pattern '^status:\s*"?in-progress' -List `
                -ErrorAction SilentlyContinue | ForEach-Object { [IO.Path]::GetFileNameWithoutExtension($_.Path) })
        $ledgerLane = Get-LedgerLane -Root $Repo
        $touched = @($ids | Where-Object { Update-LedgerClaimTouch -Id $_ -Lane $ledgerLane -LedgerPath $ledger })
        # T2386: and this lane's unpushed reservations (a close, or a release
        # after a split), which a turn can leave unpushed for longer than the
        # TTL while it builds a child task.
        $touched += @(Update-LedgerLaneReservationsTouch -Lane $ledgerLane -LedgerPath $ledger)
        if ($touched.Count) { return " ledger-touch=$($touched -join ',')" }
        return ''
    } catch { return " ledger-touch-failed($($_.Exception.Message))" }
}

# --- status ---------------------------------------------------------------

if ($Status) {
    $s = Read-State
    $tickAge = 'never'
    if ($s -and $s.tick_at) {
        try {
            $t = [datetime]::Parse($s.tick_at, [Globalization.CultureInfo]::InvariantCulture,
                [Globalization.DateTimeStyles]::RoundtripKind)
            $tickAge = '{0:N1}m ago' -f ((Get-Date) - $t).TotalMinutes
        } catch { $tickAge = 'unparseable' }
    }
    $run = (Get-ItemProperty -Path $runKey -Name $runValue -ErrorAction SilentlyContinue)
    $lines = @(
        "lane:       $Lane (mutex $MutexName, task $runValue, repo $Repo)",
        "running:    $(Test-WatchdogRunning)",
        "pids:       $((Get-WatchdogProcs).ProcessId -join ', ')",
        "last tick:  $tickAge (action=$(if ($s) { $s.last_tick } else { '-' }))",
        "recovery:   $(if ($s -and $s.recovery_ineffective) { "$($s.recovery_ineffective) re-entry(s) inside one unmoved turn" +
            $(if ($s.recovery_blocked) { " - BLOCKED($($s.recovery_blocked_kind)): $($s.recovery_blocked_why)" +
                $(if ($s.recovery_blocked_resets_at) { " (clears $($s.recovery_blocked_resets_at))" } else { '' }) } else { '' }) }
            else { 'nothing repeating' })",
        "needs you:  $(if ($s -and $s.recovery_needs_user) { "YES - $($s.recovery_remedy)" +
            $(if ($s.user_alert_at) { " (alerted $($s.user_alert_at): $($s.user_alert_result))" } else { '' }) } else { 'no' })",
        "run entry:  $(if ($run) { 'present' } else { 'MISSING' })",
        "revive task:$(if (Test-ReviveTask) { " present (every ${ReviveMinutes}m)" } else { ' MISSING' })",
        "state file: $StatePath"
    )
    $lines
    exit 0
}

# --- one tick -------------------------------------------------------------

function Invoke-Tick {
    # Only the tick that decides a quota hold sets the early wake (T1485); every
    # other path - healthy, stopped, a re-entry - sleeps the ordinary poll.
    $script:QuotaWakeAt = $null
    # A deliberate stop outranks everything below, including open tasks -
    # "tasks remain" is the watchdog's whole trigger, so without this check a
    # requested stop is precisely the condition that makes it re-enter. Checked
    # first and cheaply, before any lock or pane probe.
    $stop = Get-LoopStop -Repo $Repo -Path $StopPath
    if ($stop) {
        Log ("stopped by request at $($stop.requested_at) by $($stop.requested_by)" +
             $(if ($stop.reason) { " - $($stop.reason)" } else { '' }) +
             '; not re-entering. Clear with go-loop-exec.ps1 resume')
        return 'stopped'
    }

    $remaining = Get-RemainingTasks
    if ($remaining -eq 0) { Log 'idle: no open tasks for this seat'; return 'none' }

    $lock = Get-Lock
    $state = 'free'
    if ($lock -and $lock.state) { $state = $lock.state }

    # The progress clock (T1319). `turn_age_minutes` is the lock's own field -
    # only a completed turn moves it - and it is null on a lock written before
    # T1290, which reads as "unknown" rather than as zero.
    $turnAge = [double]::PositiveInfinity
    if ($lock -and ($lock.PSObject.Properties.Name -contains 'turn_age_minutes') -and
        $null -ne $lock.turn_age_minutes) {
        $turnAge = [double]$lock.turn_age_minutes
    }
    $turnText = if ([double]::IsInfinity($turnAge)) { 'unknown' } else { '{0:N1}m' -f $turnAge }
    # Assigned unconditionally: the lines below the held block quote it too, and
    # an undefined variable interpolates to nothing rather than saying so.
    # Every decision line carries BOTH clocks and the limit each was measured
    # against. The 2026-09-04 log said `healthy` thirty times and the number it
    # believed - 31.51m of transcript age against a 2h32m turn - could only be
    # reconstructed afterwards by re-deriving it.
    $clocks = ("age=$($lock.age_minutes)m(by=$($lock.activity_by)) " +
               "turn_age=$turnText(limit=${TurnStaleMinutes}m)")

    # WHY THE TURN IS NOT MOVING, not just that it is not (T1483). The stall
    # line below was correct 716 times over 63.5 hours and carried no reason,
    # while the reason sat in the session transcript in machine-readable form:
    # every nudge was answered "You've hit your monthly spend limit ... resets
    # Sep 12, 1am", and the loop came back when the quota reset rather than
    # because the 180th nudge differed from the 179th. Read it here, once, so
    # every line downstream can say it.
    #
    # And STAMP it here, on every tick that observes it (T1487) - not only when
    # a recovery action fires. The dashboard bar reads this record, and an
    # action comes 45m+ after the block began; an unblocked tick likewise
    # clears it rather than waiting for a turn to complete.
    $blocker = @{ Blocked = $false; Kind = 'none'; Why = ''; ResetsAt = ''; Source = 'none' }
    try {
        $tp = if ($lock -and ($lock.PSObject.Properties.Name -contains 'transcript')) { [string]$lock.transcript } else { '' }
        $blocker = Resolve-LoopBlocker -TranscriptPath $tp
    } catch { Log "  note: the blocker probe failed: $($_.Exception.Message)" }
    $turnKey = Get-LoopTurnKey $lock
    try {
        $stamp = Get-LoopBlockerStamp -State (Read-State) -TurnKey $turnKey -Blocker $blocker `
            -WindowMarker (Get-LoopLaneMarker $Lane)
        if ($stamp) {
            $prior = Read-State
            Update-State $stamp
            if (-not $blocker.Blocked) {
                Log "  BLOCK LIFTED: the session's last answer is no longer an error; cleared the blocked record (T1487)"
            } elseif (-not ($prior -and $prior.recovery_blocked -and [string]$prior.recovery_blocked_since -eq [string]$stamp.recovery_blocked_since)) {
                Log "  BLOCK OBSERVED($($blocker.Kind)): recorded for the dashboard on this tick, since $($stamp.recovery_blocked_since) (T1487)"
            }
        }
    } catch { Log "  note: the blocker stamp failed: $($_.Exception.Message)" }

    if ($state -eq 'held' -and -not $Force) {
        # The pane is only read once the turn clock is already elevated: the
        # probe costs an IPC round trip per tick, and unsent text - or an idle
        # session - ten minutes after a turn completed is a user typing or the
        # gap between turns, not a stall. One read answers both questions
        # (T1370).
        # PROBE ON EVERY TICK, DECIDE ON THE SAME BARS (user, 2026-09-07).
        #
        # The read used to be gated on the same threshold the verdict uses, which
        # made the log unable to answer the one question needed to move that
        # threshold. Two idle stalls today were each caught at ~47m, and both had
        # gone quiet about 40m in - so the obvious move is a lower bar. But the
        # evidence for it did not exist and COULD NOT: a pane under 45m was never
        # looked at, and past 45m an idle pane is stalled by definition, so
        # "healthy and idle" was impossible by construction rather than unobserved.
        # Counting it and calling it proof is the circular argument this comment
        # exists to stop someone (me, next time) from making.
        #
        # So: look every tick, change no threshold. After a few days the log can
        # say how often a HEALTHY loop under 45m reads idle - during a 4-minute
        # Start-Sleep, a long build, a background lane - and that is the number
        # that decides whether the bar can come down. `probed=` marks a real
        # observation so a future reader never has to guess again.
        $pane = @{ Composer = ''; Working = 'unknown' }
        $probed = $false
        if ($lock.pane_id) {
            $pane = Read-PaneState -PaneId $lock.pane_id -GhozttyExe $GhozttyExe
            $probed = $true
        }
        # And SAY what it saw. T1319's arm was diagnosed off `limit=180m` alone -
        # the log named the bar it chose but never the observation behind it, so
        # "the composer looked empty" and "the composer was never read" were the
        # same line. Both now appear on every decision (T1370).
        # And whether the session is idle because it is WAITING (T1711): a turn
        # that ended on run_in_background owes nobody a nudge until its own
        # task reports back. `bg=` names the count so a held nudge is readable.
        # Since T2717 `bg=` counts only tasks still RUNNING (or unprovable);
        # `bgdead=` names the un-notified ones whose output nobody is writing
        # any more - a lost notification, which no longer excuses an idle pane.
        # Since T2805 it first REAPS orphaned Start-Job workers: their inherited
        # handles are what keep a finished task's tool host alive forever, and
        # once they go the host exits and Claude Code delivers the notification
        # itself - a real wake-up, not a nudge. `bghung=` counts the tasks still
        # held only by leaked handles (no longer a wait either).
        try {
            # -DryRun takes no action: it names what it WOULD reap.
            $reaped = if ($DryRun) { @(Get-LoopOrphanJobWorkers | ForEach-Object { $_.Pid }) } else { @(Stop-LoopOrphanJobWorkers) }
            if ($reaped.Count -gt 0) {
                Log "  $(if ($DryRun) { 'would reap' } else { 'reaped' }) $($reaped.Count) orphaned Start-Job worker(s) (pid $($reaped -join ',')): their parent is gone and their inherited handles hold tool hosts open (T2805)"
            }
        } catch { Log "  note: the orphan-job reaper failed: $($_.Exception.Message)" }
        # T4602: comparison worktrees of closed tasks filled D: to 10 GB. Lane a
        # alone sweeps (the lanes share one repo), at most every 6h, windowless
        # and detached so a slow delete never holds up the tick.
        if ($Lane -eq 'a' -and -not $DryRun) {
            try {
                if (Start-StaleWorktreeSweepIfDue -Repo $Repo) {
                    Log '  started the comparison-worktree sweep (T4602; temp\worktree-sweep.json records it)'
                }
            } catch { Log "  note: the worktree sweep did not start: $($_.Exception.Message)" }
            # T4615: the repo's own temp\ (night films, repro captures) reached
            # 98 GB with no retention. Same cadence, same windowless start.
            try {
                if (Start-TempSweepIfDue -Repo $Repo) {
                    Log '  started the temp\ retention sweep (T4615; temp\temp-sweep.json records it)'
                }
            } catch { Log "  note: the temp sweep did not start: $($_.Exception.Message)" }
        }
        $bgPending = @()
        $bgDead = @()
        $bgHung = @()
        try {
            $bgTp = if ($lock -and ($lock.PSObject.Properties.Name -contains 'transcript')) { [string]$lock.transcript } else { '' }
            foreach ($bgT in @(Get-LoopBackgroundTaskStates -TranscriptPath $bgTp)) {
                if (-not $bgT) { continue }
                if ($bgT.State -eq 'dead') { $bgDead += $bgT.Id }
                elseif ($bgT.State -eq 'hung') { $bgHung += $bgT.Id }
                else { $bgPending += $bgT.Id }
            }
        } catch { Log "  note: the background-task probe failed: $($_.Exception.Message)" }
        # T1712: 'suggestion' is Claude Code's greyed predicted prompt in an
        # idle composer - text the loop never types - so the log stops calling
        # it unsent input. The stall arms treat both kinds alike.
        $composerWord = switch (Get-LoopComposerKind $pane.Composer) {
            '' { 'none' }
            'suggestion' { 'suggestion' }
            default { 'pending' }
        }
        $seen = ("composer=$composerWord " +
                 "session=$($pane.Working) bg=$($bgPending.Count) bgdead=$($bgDead.Count) bghung=$($bgHung.Count) probed=$probed" +
                 $(if ($blocker.Blocked) { " blocked=$($blocker.Kind)" } else { '' }))
        $verdict = Resolve-LoopStallVerdict -TurnAgeMinutes $turnAge `
            -StaleMinutes $TurnStaleMinutes -SuspectMinutes $TurnSuspectMinutes `
            -ComposerText $pane.Composer -PaneState $pane.Working `
            -BackgroundPending $bgPending.Count
        if (-not $verdict.Stalled) {
            Log "healthy: pane=$($lock.pane_id) pid=$($lock.claude_pid) $clocks $seen remaining=$remaining$(Update-LaneClaimTouch)"
            return 'none'
        }
        Log ("STALLED(by=$($verdict.Clock)): the lock reads held but $($verdict.Why) - " +
             "deciding by the turn clock, not the pane pulse ($clocks $seen; T1319)")
    }
    if ($Force) { Log "forced: re-entry requested despite state=$state (caller knows the loop is broken; T439)" }

    # The blocker was classified (and stamped) at the top of the tick (T1487).
    $blockText = ''
    if ($blocker.Blocked) {
        $blockText = ("BLOCKED($($blocker.Kind), by=$($blocker.Source)): the session's last answer was not work, it was " +
                      "'" + $blocker.Why + "'" +
                      $(if ($blocker.ResetsAt) { " - clears $($blocker.ResetsAt)" } else { '' }))
    }

    # And how many times this exact non-recovery has already been attempted.
    # 180 identical re-entries inside one unmoved turn is the signal nobody was
    # reading; it is a number now, on the line, rather than 951 log lines a
    # human would have to count.
    $ineffective = Get-IneffectiveCount $turnKey
    if ($blocker.Blocked) { Log "  $blockText" }
    if ($ineffective -ge $IneffectiveLimit) {
        Log ("RECOVERY INEFFECTIVE: $ineffective re-entries inside this same turn have changed nothing " +
             "(turn=$($lock.turn) $clocks). " +
             $(if ($blocker.Blocked) { "This is why: $blockText. Typing cannot clear it; the loop resumes when it clears." }
               else { "Nothing in the transcript explains it - read the pane with 'ghoztty +read --name=$($lock.pane_id)'." }))
    }

    # A BLOCKER NOBODY HERE CAN CLEAR (T2097). Every arm below types into a
    # session or opens a new one, and against an expired login each of them is
    # answered by the same 'Please run /login' - 171 times over 2.5 days on
    # 2026-10-18..20, across both lanes, with the user told nothing. So stop
    # typing and say so to the one person who can fix it: once per blocker,
    # by toast (no focus change), and on the state the dashboard reads.
    # -Force still re-enters: a caller who forces a tick has said the evidence
    # here is not to be trusted.
    if ($blocker.NeedsUser -and -not $Force) {
        $marker = Get-LoopLaneMarker $Lane
        $remedy = Get-LoopBlockerRemedy -Kind $blocker.Kind -WindowMarker $marker
        Update-State @{
            recovery_turn_key          = $turnKey
            recovery_ineffective       = $ineffective
            recovery_blocked           = $true
            recovery_blocked_kind      = [string]$blocker.Kind
            recovery_blocked_why       = [string]$blocker.Why
            recovery_blocked_resets_at = [string]$blocker.ResetsAt
            recovery_needs_user        = $true
            recovery_remedy            = $remedy
        }
        Log "NEEDS USER: $blockText. Nothing typed into the pane can clear it, so not re-entering. Remedy: $remedy"
        $alertKey = "$turnKey|$($blocker.Kind)|$($blocker.Why)"
        $st = Read-State
        if (Test-LoopUserAlertDue -State $st -Key $alertKey -RepeatHours $AlertRepeatHours) {
            if ($DryRun) {
                Log '  would alert the user (dry run)'
            } else {
                $toast = Send-LoopUserAlert -Title "The Ghoztty loop $marker needs you" `
                    -Body "$($blocker.Why) - $remedy"
                $banner = Send-LoopPaneBanner -GhozttyExe $GhozttyExe -PaneId ([string]$lock.pane_id) `
                    -Text "**The loop needs you:** $($blocker.Why) - $remedy"
                $sent = "toast=$toast; banner=$banner"
                Update-State @{ user_alert_key = $alertKey; user_alert_at = (Get-Date).ToString('o'); user_alert_result = $sent }
                Log "  ALERTED the user ($sent)"
            }
        } else {
            Log "  already alerted the user at $($st.user_alert_at); the next reminder is due ${AlertRepeatHours}h after that"
        }
        return 'notify'
    }

    # A QUOTA WITH A KNOWN RESET (T1485). Waiting it out in -RearmMinutes slots
    # typed 180 nudges that could only fail on 2026-09-09..12 and still came
    # back eleven minutes late. Hold until the instant it clears, then retry at
    # once; Resolve-LoopQuotaHold sends anything uncertain back to the cadence.
    $quota = @{ Mode = 'cadence'; Until = $null; Why = '' }
    if ($blocker.Blocked) {
        $lastAt = $null
        try { $lastAt = (Read-State).last_action_at } catch { $lastAt = $null }
        $quota = Resolve-LoopQuotaHold -Blocker $blocker -LastActionAt $lastAt `
            -MarginMinutes $QuotaMarginMinutes -FloorHours $QuotaFloorHours
    }
    if ($quota.Mode -eq 'hold' -and -not $Force) {
        $script:QuotaWakeAt = $quota.Until
        # T1486: a hold is a blocker the user should be able to SEE. Stamp it
        # where the dashboard's bar reads it (T1484 keys on recovery_turn_key
        # matching the lock's turn) - a hold is not an ineffective re-entry, so
        # the count is carried, not bumped - and say so once on the loop's own
        # pane, the first place anyone looks. The next turn's own banner
        # replaces it, so nothing needs clearing.
        Update-State @{
            recovery_hold_until        = $quota.Until.ToString('o')
            recovery_turn_key          = $turnKey
            recovery_ineffective       = $ineffective
            recovery_blocked           = $true
            recovery_blocked_kind      = [string]$blocker.Kind
            recovery_blocked_why       = [string]$blocker.Why
            recovery_blocked_resets_at = [string]$blocker.ResetsAt
            recovery_needs_user        = $false
            recovery_remedy            = ''
        }
        $holdKey = "$turnKey|$($blocker.Kind)|$($quota.Until.ToString('o'))"
        $stHold = Read-State
        if ([string]$stHold.pane_notice_key -ne $holdKey) {
            $resume = $quota.Until.ToString('ddd HH:mm')
            if ($DryRun) {
                Log "  would banner the loop pane: paused until about $resume (dry run)"
            } else {
                $banner = Send-LoopPaneBanner -GhozttyExe $GhozttyExe -PaneId ([string]$lock.pane_id) `
                    -Text ("**The loop is paused:** $($blocker.Why) - it picks up on its own at about $resume. " +
                           'Nothing needs doing.')
                Update-State @{ pane_notice_key = $holdKey; pane_notice_at = (Get-Date).ToString('o'); pane_notice_result = $banner }
                Log "  BANNERED the loop pane: paused until about $resume (banner=$banner)"
            }
        }
        Log ("QUOTA HOLD: $($quota.Why); not re-entering until $($quota.Until.ToString('yyyy-MM-dd HH:mm')) " +
             "(typing cannot clear a quota; the ${QuotaFloorHours}h floor still retries if the message is wrong)")
        return 'hold'
    }
    $rearmWaived = $false
    if ($quota.Mode -eq 'retry') {
        $rearmWaived = $true
        Log "QUOTA CLEARED: $($quota.Why) - retrying now rather than waiting out the ${RearmMinutes}m rearm"
    } elseif ($blocker.Blocked -and $quota.Why) {
        Log "  quota schedule: $($quota.Why)"
    }

    $since = Get-MinutesSinceAction
    if ($since -lt $RearmMinutes -and -not $Force -and -not $rearmWaived) {
        Log ("stale ($state) but rearm not elapsed ({0:N1}m < {1}m); waiting" -f $since, $RearmMinutes)
        return 'none'
    }

    $paneId = ''
    if ($lock) { $paneId = $lock.pane_id }
    $paneAlive = Test-PaneExists $paneId
    # No lock, or a lock naming a pane that is gone: the loop's own ledger still
    # remembers where it was parked (T1478). Without this the next branch is the
    # new-window one, whose log line is false in exactly the state that needs it
    # most - a session sitting idle in the window it was told to stand down in.
    if (-not $paneAlive -and -not $NoPaneHistory) {
        $histPane = Get-HistoryPane
        if ($histPane -and (Test-PaneExists $histPane)) {
            Log ("no pane on the lock, but the loop's last pane $histPane is still open " +
                 '(from go-loop-history.jsonl) - deciding about that pane, not a new window')
            $paneId = $histPane
            $paneAlive = $true
        }
    }
    $ownerAlive = $false
    if ($lock -and $null -ne $lock.owner_alive) { $ownerAlive = [bool]$lock.owner_alive }

    # T241: ask the PANE who is listening, not the lock. The recorded pid is
    # stale for the whole window between a claude relaunching in the pane and
    # that session running go.md step 0, and typing a shell command into a TUI
    # is a silent no-op.
    $occupant = 'unknown'
    if ($paneAlive) {
        $occupant = Read-PaneOccupant -PaneId $paneId -GhozttyExe $GhozttyExe
        Log "pane $paneId occupant=$occupant (lock owner_alive=$ownerAlive)"
    }

    # T1482: the pane is the loop's by record (the lock, or the ledger) - but
    # the WINDOW is the user's, and they may have taken it over for their own
    # session. The nudge below is reset-first, so typing it there would clear
    # their context and start the loop in their work. Ask the session itself:
    # only a positive 'foreign' stops the typing; 'unknown' keeps the old
    # behaviour (see scripts\lib\LoopPaneSession.ps1 for why).
    $foreignPane = ''
    if ($paneAlive -and ($ownerAlive -or $occupant -eq 'claude')) {
        $claudePid = 0
        try {
            $shellPid = Get-PaneShellPid -PaneId $paneId -GhozttyExe $GhozttyExe
            if ($shellPid -gt 0) {
                $procs = @(Get-CimInstance Win32_Process -ErrorAction Stop |
                    Select-Object ProcessId, ParentProcessId, Name, CommandLine, CreationDate)
                $claudePid = Find-ClaudeDescendant -ShellPid $shellPid -Procs $procs
            }
        } catch { $claudePid = 0 }
        $pidFrom = 'pane'
        if ($claudePid -le 0 -and $ownerAlive -and $lock -and $lock.pane_id -eq $paneId) {
            $claudePid = [int]$lock.claude_pid
            $pidFrom = 'lock'
        }
        $ident = Get-LoopPidSessionVerdict -ClaudePid $claudePid `
            -SessionsDir $ClaudeSessionsDir -ProjectsRoot $ClaudeProjectsRoot
        Log "pane $paneId session=$($ident.Verdict) (claude pid=$claudePid from $pidFrom): $($ident.Why)"
        # T4697: the user typed into the pane, but its session still holds the
        # lock and is working. A second loop could not claim that lock, so a
        # window for it only pops up and closes again (2026-12-31: 13:48, 14:10
        # and 14:32, over a session busy with what the user had asked for).
        if ($ident.Verdict -eq 'foreign' -and $ownerAlive -and $lock.pane_id -eq $paneId -and (Test-PaneProducing $paneId)) {
            Log "pane $paneId is the user's session now, but it holds the lock and is still working; leaving it alone (T4697)"
            return 'none'
        }
        if ($ident.Verdict -eq 'foreign') {
            Log ("NOT THE LOOP'S: pane $paneId now holds somebody else's session ($($ident.Why)) - " +
                 'typing nothing into it; re-entering in a window of its own instead (T1482)')
            $foreignPane = $paneId
            $paneAlive = $false
            # Unmark it, so the next claim's duplicate sweep - which closes every
            # OTHER window carrying this lane's marker - never closes the user's.
            if (-not $DryRun) {
                $lm = Get-LoopLaneMarker $Lane
                $lj = $null
                try { $lj = (Invoke-Ghoztty @('+list', '--json')).Out | ConvertFrom-Json } catch { $lj = $null }
                foreach ($w in @($lj.data.windows | ForEach-Object { $_ })) {
                    if (-not ([string]$w.title).StartsWith($lm, [StringComparison]::Ordinal)) { continue }
                    if ((ConvertTo-Json $w -Depth 12 -Compress) -notmatch [regex]::Escape($paneId)) { continue }
                    $r = Invoke-Ghoztty @('+rename', "--target=$paneId", '--title=')
                    Log "  unmarked that window (it carried '$lm') exit=$($r.Code)"
                }
            }
        }
    }

    if ($paneAlive -and ($ownerAlive -or $occupant -eq 'claude')) {
        if (Test-PaneProducing $paneId) {
            Log "stale heartbeat but pane $paneId is still producing output; not nudging"
            return 'none'
        }
        Log "re-entering: nudge live session in pane $paneId (state=$state, occupant=$occupant, $clocks, remaining=$remaining)"
        if ($DryRun) { return 'nudge' }
        # T210: the prompt goes through a file when the exe supports it, never
        # blindly - PowerShell 5.1 does not escape an embedded `"` when it builds
        # a native command line, and +send-keys concatenates its positional
        # arguments with no separator, so a re-tokenized prompt arrives as
        # run-together prose. The default prompt has no quotes, but -ResumePrompt
        # is caller text and this is the loop's safety net.
        #
        # The capability probe is not optional here: this watchdog is a long-lived
        # HKCU Run process driving whichever ghoztty is INSTALLED, which is
        # routinely older than the repo. An exe without the flag would type
        # `--keys-file=C:\...` into the pane - the T241 failure, recreated by its
        # own fix.
        # T562: wipe the composer before typing. The wedge this nudge most
        # often arrives at IS a full composer - a continuation an earlier reset
        # typed and never submitted - and typing on top of it concatenates into
        # one run-together message that clears nothing (the 2026-07-28
        # "nn/clear" failure, which reset-context.sh already guards with the
        # same keystroke).
        $r = Invoke-Ghoztty @('+send-keys', "--target=$paneId", 'C-u')
        Log "  wiped composer exit=$($r.Code) $($r.Out)"
        Start-Sleep -Milliseconds 500
        $keys = New-LoopSendKeysText -Exe $GhozttyExe -Text $ResumePrompt -Tag 'watchdog-nudge'
        if ($keys.Degraded) { Log '  note: this ghoztty predates --keys-file; prompt sent through argv' }
        $r = Invoke-Ghoztty (@('+send-keys', "--target=$paneId") + $keys.Args + @('Enter'))
        Log "  send-keys exit=$($r.Code) $($r.Out)"
        if ($keys.File) { Remove-Item -LiteralPath $keys.File -ErrorAction SilentlyContinue }
        # And VERIFY it was submitted, not merely typed (T562). Exit 0 says the
        # bytes reached the pane; only motion says the session took them. A
        # backstop that leaves the loop at a full composer has not backstopped
        # anything - that is the exact state it was woken up to clear.
        #
        # The watchdog can read the composer, so it hands the gate the direct
        # question rather than the motion proxy (user, 2026-09-06): this pane
        # routinely has a background lane run streaming into it, and motion
        # alone called that "submitted" over a composer that sat unsent for 76
        # minutes.
        $gate = Wait-LoopSubmitted `
            -Read { (Invoke-Ghoztty @('+read', "--name=$paneId", '--lines=60')).Out } `
            -Submit { Invoke-Ghoztty (@('+send-keys', "--target=$paneId") + (Get-LoopSubmitArgs)) | Out-Null } `
            -Composer { (Read-PaneState -PaneId $paneId -GhozttyExe $GhozttyExe).Composer } `
            -Text $ResumePrompt
        if ($gate.Submitted) { Log "  NUDGE SUBMITTED: $($gate.Why)" }
        else { Log "  NUDGE UNSUBMITTED: $($gate.Why)" }
        # The lock still names a dead pid, so every later tick would re-decide
        # from scratch. Hand it the pane's own claude when that is unambiguous.
        if (-not $ownerAlive) { Invoke-Adopt $lock $paneId }
        Add-Ineffective $turnKey $blocker
        Write-State 'nudge'
        return 'nudge'
    }

    $shim = New-ResumeShim
    if ($paneAlive) {
        Log "re-entering: no claude in pane $paneId (occupant=$occupant), running the resume shim there (remaining=$remaining)"
        if ($DryRun) { return 'restart-in-pane' }
        # T280: the shim PATH rides the same transport the prompt does - a file,
        # whose bytes `+send-keys` writes verbatim. It used to be a positional
        # argument with every backslash doubled by hand, which worked but left
        # two transports for one kind of text and only one of them safe. The
        # capability probe still decides: against an exe that predates
        # `--keys-file` the helper degrades to the escaped positional, which is
        # exactly what this line used to do unconditionally.
        $keys = New-LoopSendKeysText -Exe $GhozttyExe -Text $shim -Tag 'watchdog-shim'
        if ($keys.Degraded) { Log '  note: this ghoztty predates --keys-file; shim path sent through argv' }
        $r = Invoke-Ghoztty (@('+send-keys', "--target=$paneId") + $keys.Args + @('Enter'))
        Log "  send-keys exit=$($r.Code) $($r.Out)"
        if ($keys.File) { Remove-Item -LiteralPath $keys.File -ErrorAction SilentlyContinue }
        # Verify rather than assume: a shim path that landed in a TUI shows up
        # as text and re-enters nothing, which is the T241 failure exactly.
        Start-Sleep -Seconds $VerifySeconds
        $after = Read-PaneOccupant -PaneId $paneId -GhozttyExe $GhozttyExe
        if ($after -eq 'claude') { Log "  RESTART-IN-PANE OK: pane $paneId is running claude" }
        elseif ($after -eq 'shell') { Log "  RESTART-IN-PANE UNVERIFIED: pane $paneId is still at a shell prompt after ${VerifySeconds}s" }
        else { Log "  RESTART-IN-PANE UNVERIFIED: pane $paneId occupant is $after" }
        Add-Ineffective $turnKey $blocker
        Write-State 'restart-in-pane'
        return 'restart-in-pane'
    }

    # Reached only when NOTHING is open to type into: no lock pane, no ledger
    # pane, or one that no longer exists. Say which, because "no live loop pane"
    # used to print over a pane that was alive and merely idle (T1478).
    # ...and whether there is an APP to ask at all (T849). `+new-window` is an
    # IPC call: with no instance listening it exits 1 with "No running Ghoztty
    # instance found. Launch Ghoztty first." (src/cli/new_window.zig), so the
    # supervisor's own last resort could not fire in the one state that most
    # needs it. That state is not hypothetical - it is session persistence
    # working as designed: the app is closed, the agent still hosts the
    # session's ConPTYs, the loop is alive and detached with no UI to type into.
    #
    # The remedy is to satisfy the precondition rather than report it. Launching
    # the exe with the shim as its `--initial-command=` (T2662: never
    # `--command=`, see below) is the same window this branch already opens -
    # T104 made the launch path forward a command, and T487 made a launch
    # against an ALREADY-RUNNING instance forward its initial-command as that
    # window's `--command` - so this is the one
    # call that works either way, and the probe below only decides which line
    # goes in the log.
    $appState = Get-AppState
    $appAlive = ($appState.State -eq 'running')
    if ($appState.State -in @('wedged', 'starting')) {
        # T4145: an app process IS running and does not answer. Launching
        # another copy is futile and opening a window is impossible, so report
        # it - and do not count it as an ineffective re-entry, since none was
        # made. The next tick asks again; once the app is closed (or T4144's
        # bounded quit lets it exit) the probe reads gone and launch-app runs.
        if ($appState.State -eq 'starting') {
            Log ("re-entering: no live loop pane, and the app (pid=$($appState.Pid)) started " +
                 "$($appState.AgeSeconds)s ago and is not answering yet - waiting for it rather than " +
                 "launching a second copy (state=$state, remaining=$remaining)")
            return 'app-starting'
        }
        Log ("re-entering: no live loop pane - APP WEDGED " + (Format-GhozttyAppWedged $appState $AppExePath) +
             " (state=$state, remaining=$remaining)")
        return 'app-wedged'
    }
    $histLabel = if ($NoPaneHistory) { 'not looked up' } else {
        $hp = Get-HistoryPane
        if (-not $hp) { 'none' } elseif ($hp -eq $foreignPane) { "$hp (no longer the loop's)" } else { "$hp (closed)" }
    }
    $lockLabel = if ($lock -and $lock.pane_id) { $lock.pane_id } else { 'none' }
    if ($foreignPane -and $lockLabel -eq $foreignPane) { $lockLabel = "$foreignPane (no longer the loop's)" }
    Log ("re-entering: no live loop pane anywhere (lock pane=$lockLabel, " +
         "last pane=$histLabel, " +
         "app=$(if ($appAlive) { 'running' } else { 'gone' })) - " +
         "$(if ($appAlive) { 'opening a new window' } else { 'no app is running, so LAUNCHING one with the resume shim' }) " +
         "(state=$state, remaining=$remaining)")
    if (-not $appAlive) {
        if ($DryRun) { return 'launch-app' }
        # Not Invoke-Ghoztty: that resolves the `.com` CLI twin and waits for it.
        # This wants the GUI exe, detached, exactly as a user double-clicking it
        # would start it.
        #
        # T2662: `--initial-command=`, NEVER `--command=`. At LAUNCH these are
        # config keys, not `+new-window` flags: `command` is the default for
        # EVERY surface the app ever creates, and the app launched here is the
        # user's own terminal. On 2026-11-03, after a reboot, this line made the
        # loop shim the command of every pane the user opened, and two of those
        # panes took lane b's lock. `initial-command` runs in the first surface
        # only (core Surface.init hands it to `app.first`, and App.run opens
        # that window before session restore - T406), so every later pane gets
        # the user's own shell. It is the config key, not `-e`, on purpose: `-e`
        # also forces quit-after-last-window-closed, which would make the
        # user's terminal exit when the loop window closes.
        $launchArgs = @("--working-directory=$Repo", "--initial-command=$shim")
        try {
            $p = Start-Process -FilePath $GhozttyExe -ArgumentList $launchArgs -PassThru -ErrorAction Stop
            Log "  launch-app started $GhozttyExe pid=$($p.Id) --initial-command=$shim"
        } catch {
            Log "  LAUNCH-APP FAILED: could not start $GhozttyExe ($($_.Exception.Message))"
        }
        Add-Ineffective $turnKey $blocker
        Write-State 'launch-app'
        return 'launch-app'
    }
    if ($DryRun) { return 'new-window' }
    $target = Resolve-ReentryTarget -ForeignPane $foreignPane
    $r = Invoke-Ghoztty @('+new-window', "--target=$target", "--working-directory=$Repo", "--command=$shim")
    Log "  new-window exit=$($r.Code) $($r.Out)"
    Add-Ineffective $turnKey $blocker
    Write-State 'new-window'
    return 'new-window'
}

# The only question worth gating a recovery on (T1478): did the LOOP come back?
#
# Every exit code on the path here answers something narrower - the window was
# focused, the bytes reached the pane - and on 2026-09-09 all of them were 0
# while health kept reading DOWN. The lock going `held` is the loop itself
# saying a session ran go.md step 0, so it is the one signal that cannot be
# produced by a malformed `+send-keys` or an idempotent `+new-window`.
function Wait-LoopHeld([int]$seconds) {
    $deadline = (Get-Date).AddSeconds($seconds)
    while ((Get-Date) -lt $deadline) {
        $l = Get-Lock
        if ($l -and $l.state -eq 'held' -and $l.owner_alive) { return $true }
        Start-Sleep -Seconds 3
    }
    return $false
}

# Returns the action, and reports whether the loop actually came back when the
# caller asked to be gated on it.
function Confirm-Recovery($action) {
    if ($WaitForHeldSeconds -le 0) { return $true }
    # T4145: a wedged app is a diagnosis, not a recovery - a caller gated on
    # the loop coming back must not read it as success, and there is nothing
    # to wait for.
    if ($action -in @('app-wedged', 'app-starting')) {
        Log "  RECOVERY UNCONFIRMED: $action, so nothing was re-entered - the loop is still down"
        return $false
    }
    if ($action -notin @('nudge', 'restart-in-pane', 'new-window', 'launch-app')) { return $true }
    if ($DryRun) { return $true }
    if (Wait-LoopHeld $WaitForHeldSeconds) {
        Log "  RECOVERED: the lock reads held within ${WaitForHeldSeconds}s of the $action"
        return $true
    }
    Log ("  RECOVERY UNCONFIRMED: the $action reported success but the lock never reached held " +
         "within ${WaitForHeldSeconds}s - the loop is still down. Read the pane: " +
         "ghoztty +read --name=<pane>")
    return $false
}

# --- main -----------------------------------------------------------------

if ($Once) {
    $action = Invoke-Tick
    if ($action -is [array]) { $action = $action[-1] }
    $ok = Confirm-Recovery $action
    "ACTION $action"
    if (-not $ok) { "RECOVERY UNCONFIRMED"; exit 5 }
    exit 0
}

# --- self-restart on a script change ---------------------------------------
#
# This process runs for weeks. PowerShell reads a script ONCE, at start, so
# every edit to this file or to loop-session.ps1 is inert until somebody
# remembers to restart it - and nothing anywhere says the running copy is
# stale. That is not hypothetical: on 2026-08-23 a stop check was added here
# and armed, and the watchdog kept opening a window every twenty minutes for a
# full day because the process had been up since 2026-08-18 and was still
# executing the old body. The user saw the loop restarting itself and had no
# way to tell why.
#
# So the process watches its own source. When the bytes change it re-execs and
# lets the replacement pick up where it left off; a watchdog is exactly the
# kind of thing that must not need a human to notice it is out of date.
$WatchedScripts = @($PSCommandPath, (Join-Path $PSScriptRoot 'loop-session.ps1'),
    (Join-Path $PSScriptRoot 'lib\LoopLane.ps1'), (Join-Path $PSScriptRoot 'lib\UserAlert.ps1'),
    (Join-Path $PSScriptRoot 'lib\AppState.ps1'))

function Get-ScriptStamp {
    # Content hash, not mtime: `git pull` and `git checkout` both rewrite
    # mtimes on files whose content did not change, and a false restart every
    # pull is its own bug.
    $parts = foreach ($f in $WatchedScripts) {
        if (Test-Path -LiteralPath $f) {
            try { (Get-FileHash -LiteralPath $f -Algorithm SHA256).Hash } catch { 'unreadable' }
        } else { 'missing' }
    }
    return ($parts -join '/')
}

function Restart-Self {
    param([string]$Why)
    Log "$Why; re-executing this watchdog so the change takes effect"
    # Release the single-instance mutex FIRST or the replacement finds it held
    # and exits immediately, leaving no watchdog at all - strictly worse than
    # the stale one we are replacing.
    try { $mutex.ReleaseMutex() } catch { }
    try { $mutex.Dispose() } catch { }
    try {
        Start-WatchdogWindowless (Get-RelaunchArgs)
        Log '  replacement started'
    } catch {
        Log "  replacement FAILED to start: $($_.Exception.Message) - staying up on the old body"
        return $false
    }
    return $true
}

# Single instance: a second watchdog would double every re-entry. This is also
# what makes the revive scheduled task safe to fire every few minutes forever.
#
# The wait retries briefly rather than failing instantly: a self-restart hands
# the mutex from parent to child, and a child that gave up on the first try
# would leave the box with no watchdog at all.
$mutex = New-Object System.Threading.Mutex($false, $MutexName)
$got = $false
foreach ($attempt in 1..10) {
    if ($mutex.WaitOne(0)) { $got = $true; break }
    Start-Sleep -Milliseconds 500
}
if (-not $got) { Log 'another go-loop watchdog is running; exiting'; exit 0 }

Log "=== go-loop watchdog start lane=$Lane (poll=${PollSeconds}s, stale=${StaleMinutes}m, rearm=${RearmMinutes}m, repo=$Repo, mutex=$MutexName)"
Write-Health 'start'
$ScriptStamp = Get-ScriptStamp
Log "  watching own source ($($WatchedScripts.Count) files) for changes"
# T4567: host the human-input clock UserPresence reads (idempotent each tick; one host per session).
try { . (Join-Path $PSScriptRoot '..\test\win32\lib\InputClock.ps1'); Log "  input clock: $(Start-InputClock)" } catch { Log "  input clock failed: $_" }
while ($true) {
    try { $null = Start-InputClock } catch { }
    $now = Get-ScriptStamp
    if ($now -ne $ScriptStamp) {
        if (Restart-Self -Why 'own source changed on disk') { exit 0 }
        # Start-Process failed: keep running the old body rather than dying,
        # but re-stamp so the failure is logged once and not every poll.
        $ScriptStamp = $now
    }

    $action = 'error'
    try { $action = Invoke-Tick } catch { Log "tick error: $_" }
    if ($action -is [array]) { $action = $action[-1] }
    # After the tick, not before: the beacon should mean "a tick completed",
    # so a watchdog wedged inside one goes stale exactly like a dead one.
    try { Write-Health $action } catch { Log "health write failed: $_" }
    # A quota hold knows the instant it ends (T1485); wake for it rather than
    # at the next poll, so the retry is minutes after the reset, not up to a
    # whole -PollSeconds later.
    $sleep = $PollSeconds
    if ($script:QuotaWakeAt -is [datetime]) {
        $toWake = [int][math]::Ceiling(($script:QuotaWakeAt - (Get-Date)).TotalSeconds) + 1
        if ($toWake -ge 1 -and $toWake -lt $sleep) {
            $sleep = $toWake
            Log "  waking at the quota reset in ${sleep}s instead of the ${PollSeconds}s poll"
        }
    }
    Start-Sleep -Seconds $sleep
}
