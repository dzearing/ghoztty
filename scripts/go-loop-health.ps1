# One-shot health answer for the go.md parity loop (user, 2026-08-11).
#
# The pieces this reads all existed - go-loop-lock.ps1 status, go-loop-exec.ps1
# list, go-loop-watchdog.ps1 -Status, the dashboard port - but answering "is the
# loop actually running, and for how long" meant running four commands and
# correlating them by hand. That is too much friction for a check that is
# supposed to happen every couple of hours, and friction is why it did not
# happen: on 2026-08-11 the loop was revived into a second window at 08:21 and
# nobody noticed until the user asked why the tracker had died.
#
# Every line is timestamped and carries UPTIME, because "alive" alone cannot
# tell a loop that has run all night from one revived forty seconds ago - and
# the difference between those two is the entire question.
#
#   powershell -NoProfile -File scripts\go-loop-health.ps1
#   powershell -NoProfile -File scripts\go-loop-health.ps1 -Json
#   powershell -NoProfile -File scripts\go-loop-health.ps1 -Postmortem
#
# It also answers "did today's digest get written?" (`digest=` on the line,
# T1223) - go.md step 0.5 had no enforcement at all, so a skipped morning was
# invisible until somebody asked for it - and "did anything actually SHIP?"
# (`publish=`, T1292), which had the same shape and cost three days of finished
# work sitting on the branch while the user ran a build from before it.
#
# And it answers the question all of those presuppose: "is the loop doing WORK?"
# (`turn_age=`, T1290). Every other clock here measures liveness - a pid, a port,
# a pane that produced output - and on 2026-09-03 the loop was inert for 14.5
# hours while this line said HEALTHY, because the watchdog's nudge had refreshed
# the transcript six minutes earlier. A nudge is a treatment, not evidence; only
# a completed turn moves `turn_started`, so only a completed turn clears this.
#
# Exit codes are the verdict, so a caller can branch without parsing:
#   0 healthy      - a live owner, recent activity, a turning loop, a marked window
#   1 degraded     - running, but something is off (no marked window, no
#                    watchdog, dashboard down, activity going stale, no turn
#                    completed inside -TurnStaleMinutes)
#   2 down         - no live loop owner at all
#   3 stopped      - quiet ON PURPOSE: somebody ran `go-loop-exec.ps1 stop`.
#                    Distinct from `down` because a supervisor that cannot tell
#                    them apart re-enters the loop the user just stopped.
[CmdletBinding()]
param(
    # Resolved in the body, not here: $PSScriptRoot is not yet bound while
    # parameter defaults are evaluated under PS 5.1, so a default that reads it
    # dies before the first line runs.
    [string]$Repo,
    [int]$Port = 7788,
    [string]$StopPath,
    # The loop lock to read. Defaults to whatever go-loop-lock.ps1 resolves for
    # ITS repo, which is the real one - deliberately not derived from -Repo, so
    # a fixture repo cannot make a live loop read as free. The harness passes an
    # explicit path when the lock IS the subject.
    [string]$LockPath,
    # Activity older than this means the loop is not turning even if the
    # process is alive. Deliberately generous: a build-and-test task legitimately
    # runs long, and a false "stalled" is worse than a late one.
    [int]$StaleMinutes = 45,
    # How long a single turn may run before "the loop is working" stops being a
    # believable reading of a quiet pane (T1290). Much more generous than
    # -StaleMinutes because this clock only moves at turn boundaries: a
    # build-and-test task with a long acceptance sweep genuinely runs over an
    # hour, and the shape this exists to catch was FOURTEEN AND A HALF hours.
    [int]$TurnStaleMinutes = 180,
    # Past this, a quiet turn is worth ASKING the pane about (T1319's arms, and
    # the watchdog's own threshold). The 180m backstop above is the last
    # resort; these two arms are what catch a wedge in tens of minutes.
    [int]$TurnSuspectMinutes = 45,
    # Skip the pane read. The harness sets it so a health run needs no live
    # Ghoztty, and it is the only way to get the pre-2026-09-06 behavior back.
    [switch]$NoPaneProbe,
    # Where Claude Code keeps background-task output files (default
    # %TEMP%\claude). The harness points it at a fixture (T4620).
    [string]$BackgroundTasksRoot = '',
    # The ghoztty the pane probe reads through. Same default as the watchdog's,
    # so both supervisors question the same binary.
    [string]$GhozttyExe = "$env:LOCALAPPDATA\Programs\Ghoztty\ghoztty.exe",
    # A file holding the pane tail to classify INSTEAD of reading the live pane
    # (T1379). A harness seam: what the line says about a working, idle or
    # wedged pane is only testable if the pane can be a fixture.
    [string]$PaneTailFile = '',
    # A pane-based stall is CONFIRMED by a second look before it is called
    # (T3094): this many seconds later the pane is read again and the turn
    # counter re-read, and a pane that is working by then - or a turn that has
    # advanced - was a turn boundary in flight, not a stall. 0 skips the wait.
    [int]$ReprobeSeconds = 15,
    # The harness seam for that second look: the pane tail to classify on the
    # re-probe. Without it a fixture run re-reads -PaneTailFile (no wait).
    [string]$ReprobeTailFile = '',
    # The instant the daily-digest window is judged against. Defaults to now;
    # the harness passes an explicit one so "before 05:00" and "after 05:00"
    # are both reachable without waiting for a particular hour of the day.
    [datetime]$DigestAsOf = [datetime]::MinValue,
    # T4178: the night-window verdict record and the clock that picks the night
    # (tests point both at fixtures; default <repo>\temp\night-window.jsonl, now).
    [string]$NightLog,
    [datetime]$NightAsOf = [datetime]::MinValue,
    # The daily publish's watermark, and the instant it is judged against
    # (T1292). Both are seams for the harness; the defaults are what the loop
    # actually reads.
    [string]$PublishWatermark = '',
    [datetime]$PublishAsOf = [datetime]::MinValue,
    # A pending "ship this now" request (T1294). Defaults beside the watermark.
    [string]$PublishRequest = '',
    # The install-location audit's watermark (T727), written by
    # scripts\deliver-audit.ps1. A seam for the harness; the default is what the
    # loop actually reads.
    [string]$DeliverWatermark = '',
    # How long a request may sit unhonoured before the run degrades. A request is
    # filed mid-turn and honoured at that turn's step 6.5, so anything under an
    # hour is in-flight rather than stuck.
    [int]$RequestStaleHours = 3,
    # Free space on the repo's drive (T4602): below this the run degrades and
    # names the largest comparison worktrees a sweep would remove. A full drive
    # stops every build, and with it the whole loop. -DiskFreeGB is the
    # harness's seam (fakes the reading); -1 reads the real drive.
    [double]$DiskFloorGB = 20,
    [double]$DiskFreeGB = -1,
    [switch]$Json,
    # Gather the evidence a death leaves behind, for dissecting WHY.
    [switch]$Postmortem
)

$ErrorActionPreference = 'Continue'
if (-not $Repo) { $Repo = Split-Path -Parent $PSScriptRoot }
if ($DigestAsOf -eq [datetime]::MinValue) { $DigestAsOf = Get-Date }
if ($PublishAsOf -eq [datetime]::MinValue) { $PublishAsOf = Get-Date }
if (-not $PublishWatermark) { $PublishWatermark = Join-Path $env:LOCALAPPDATA 'ghoztty\daily-publish' }
if (-not $PublishRequest) { $PublishRequest = "$PublishWatermark-request" }
if (-not $DeliverWatermark) { $DeliverWatermark = Join-Path $env:LOCALAPPDATA 'ghoztty\deliver-audit.json' }
# Get-LoopStop. loop-session.ps1 is documented as free of load-time side effects.
. (Join-Path $PSScriptRoot 'loop-session.ps1')
# The lane overview (T1984). Functions only, both of them.
. (Join-Path $PSScriptRoot 'lib\LoopLane.ps1')
. (Join-Path $PSScriptRoot 'lib\LoopLedger.ps1')
. (Join-Path $PSScriptRoot 'lib\DigestState.ps1')
. (Join-Path $PSScriptRoot 'lib\StaleWorktrees.ps1')
. (Join-Path $PSScriptRoot 'lib\TempRetention.ps1')   # Get-TempSweepRecord (T4615)
$IsoFmt = 'yyyy-MM-ddTHH:mm:ssK'
function Now-Iso { (Get-Date).ToString($IsoFmt) }

function Format-Age([double]$minutes) {
    if ([double]::IsInfinity($minutes)) { return 'unknown' }
    if ($minutes -lt 0) { $minutes = 0 }
    $t = [TimeSpan]::FromMinutes($minutes)
    if ($t.TotalDays -ge 1) { return '{0}d {1:00}h {2:00}m' -f $t.Days, $t.Hours, $t.Minutes }
    if ($t.TotalHours -ge 1) { return '{0}h {1:00}m' -f [math]::Floor($t.TotalHours), $t.Minutes }
    return '{0}m' -f [math]::Floor($t.TotalMinutes)
}

function Test-Port([int]$P) {
    $c = New-Object System.Net.Sockets.TcpClient
    try { $c.Connect('127.0.0.1', $P); return $true } catch { return $false } finally { $c.Dispose() }
}

# --- the loop lock ---------------------------------------------------------

$lock = $null
try {
    # -StaleMinutes is passed through, not left to the lock's own 30m default:
    # the watchdog passes its 45m, so without this a loop quiet for 30-45m
    # (a turn waiting on a background floor run) read DOWN here while the
    # watchdog, the thing that acts, logged it healthy (2026-09-23 18:37).
    $lockArgs = @('status', '-Json', '-StaleMinutes', $StaleMinutes)
    if ($LockPath) { $lockArgs += @('-LockPath', $LockPath, '-NoPaneProbe') }
    $raw = & powershell -NoProfile -File (Join-Path $PSScriptRoot 'go-loop-lock.ps1') @lockArgs 2>$null
    if ($raw) { $lock = ($raw | Out-String | ConvertFrom-Json) }
} catch { }

$state = 'free'
$uptime = '-'
$uptimeMin = 0
$turn = 0
$pane = ''
$loopPid = 0
$ageMin = [double]::PositiveInfinity
$turnAgeMin = [double]::PositiveInfinity
$turnStarted = ''
$transcript = ''
if ($lock -and $lock.state) {
    $state = [string]$lock.state
    if ($lock.PSObject.Properties.Name -contains 'uptime') { $uptime = [string]$lock.uptime }
    if ($lock.PSObject.Properties.Name -contains 'uptime_minutes') { $uptimeMin = [double]$lock.uptime_minutes }
    $turn = [int]$lock.turn
    $pane = [string]$lock.pane_id
    $loopPid = [int]$lock.claude_pid
    if ($lock.PSObject.Properties.Name -contains 'age_minutes') { $ageMin = [double]$lock.age_minutes }
    if (($lock.PSObject.Properties.Name -contains 'turn_age_minutes') -and $null -ne $lock.turn_age_minutes) {
        $turnAgeMin = [double]$lock.turn_age_minutes
    }
    if ($lock.PSObject.Properties.Name -contains 'turn_started') { $turnStarted = [string]$lock.turn_started }
    if ($lock.PSObject.Properties.Name -contains 'transcript') { $transcript = [string]$lock.transcript }
}

# --- the marked execution window -------------------------------------------
#
# A held lock with no [go-loop]-marked window is the shape the 2026-08-11
# duplication left behind: the lock moved to a revived session while an older
# window kept believing it was primary.
#
# Counted from `list`'s EXEC flag rather than by matching '[go-loop]' here, so
# the count is THIS lane's marker (T1984): lane B's '[go-loop b]' window is not
# a duplicate of lane A's, and the claim and this check must agree on that.
$marked = 0
try {
    $list = & powershell -NoProfile -File (Join-Path $PSScriptRoot 'go-loop-exec.ps1') list 2>$null
    $marked = @($list | Where-Object { $_ -match '^EXEC ' }).Count
} catch { }

# --- every loop lane on the box (T1984) ---------------------------------------
#
# Each lane's own health run is the verdict on that lane; this is the overview
# beside it, so one command shows both lanes, what each is working and whether
# each has a supervisor. It never moves THIS lane's verdict: a lane that is down
# says so on its own line, and stopping one lane must not read as the other one
# degrading. A lane's task comes from the shared claim ledger (T1981), because a
# claim made in another worktree is not in this worktree's task files until it
# is pushed and pulled.
$laneId = Get-LoopLaneId -Repo $Repo
$lanes = @()
try {
    $claims = @{}
    $ledgerPath = Get-LedgerPath
    if ($ledgerPath) { $claims = Get-LedgerOtherLaneClaims -Lane '' -LedgerPath $ledgerPath }
    foreach ($ln in @(Get-LoopLanes -Repo $Repo)) {
        $st = 'free'
        if ($ln.Self) { $st = $state }
        elseif (Test-Path -LiteralPath $ln.LockPath) {
            $lr = & powershell -NoProfile -File (Join-Path $PSScriptRoot 'go-loop-lock.ps1') status -Json `
                -Repo $ln.Root -LockPath $ln.LockPath -NoPaneProbe -StaleMinutes $StaleMinutes 2>$null
            try { $lj = ($lr | Out-String | ConvertFrom-Json); if ($lj -and $lj.state) { $st = [string]$lj.state } } catch { }
        }
        if (Get-LoopStop -Path $ln.StopPath) { $st = 'stopped' }
        $rootKey = $ln.Root.ToLowerInvariant()
        $tasks = @($claims.Keys | Where-Object {
            $c = $claims[$_]
            # T2033: a reservation is a task the lane already FINISHED (closed,
            # not yet pushed/pulled) - not what it is working on.
            (-not $c.closed) -and
            (([string]$c.lane).ToLowerInvariant() -eq $rootKey -or ([string]$c.root).TrimEnd('\').ToLowerInvariant() -eq $rootKey)
        } | Sort-Object)
        $lanes += [pscustomobject]@{
            id       = $ln.Id
            root     = $ln.Root
            self     = [bool]$ln.Self
            state    = $st
            tasks    = $tasks
            watchdog = (Test-LoopLaneWatchdogRunning $ln.Id)
        }
    }
} catch { }
$lanesText = (@($lanes | ForEach-Object {
    "$($_.id):$($_.state)/$(if ($_.tasks.Count) { $_.tasks -join '+' } else { '-' })/$(if ($_.watchdog) { 'dog' } else { 'nodog' })"
}) -join ',')
if (-not $lanesText) { $lanesText = 'unknown' }

# --- the supervisor ---------------------------------------------------------

$watchdog = $false
try {
    $w = & powershell -NoProfile -File (Join-Path $PSScriptRoot 'go-loop-watchdog.ps1') -Status 2>$null
    $watchdog = [bool]@($w | Where-Object { $_ -match '^running:\s+True' }).Count
} catch { }

$dashboard = Test-Port $Port

# --- what the loop is working on -------------------------------------------

$inProgress = @()
try {
    $taskDir = Join-Path $Repo 'docs\design\windows-parity-tasks'
    $inProgress = @(Get-ChildItem $taskDir -Filter 'T*.md' -File -ErrorAction Stop |
        ForEach-Object {
            $head = Get-Content $_.FullName -TotalCount 20 -ErrorAction SilentlyContinue
            if ($head -match '^status:\s*"?in-progress"?') { $_.BaseName }
        })
} catch { }

# A decision the loop filed and is waiting on is one of the named suspects for
# a stall, so it is reported rather than left to a separate command.
$openDecisions = 0
try {
    $decDir = Join-Path $Repo 'docs\design\windows-parity-decisions'
    $openDecisions = @(Get-ChildItem $decDir -Filter 'D*.md' -File -ErrorAction Stop |
        Where-Object { (Get-Content $_.FullName -TotalCount 20 -ErrorAction SilentlyContinue) -match '^status:\s*"?open"?' }).Count
} catch { }

# --- the daily digest (T1223) ----------------------------------------------
#
# go.md step 0.5 asks for one digest a day, written for the user to read over
# coffee. On 2026-09-01 the loop simply did not write one, and nothing anywhere
# said so - the user found out by asking at 05:18. Before that, 08-24 through
# 08-29 went missing the same silent way. A step whose omission produces no
# signal is a step that eventually stops happening, so the omission gets a
# field here, beside the dead-lock and dead-watchdog lines somebody already
# reads.
#
# This never WRITES one, and must not: a generated placeholder turns the light
# green while destroying the thing the light measures. The digest is worth
# reading because somebody looked at the day and thought about it.
#
# Three states, and the middle one is why this is not a one-liner:
#   present  - today's file is on disk
#   missing  - past 05:00, the loop was turning today, and there is no file
#   not-due  - before 05:00, or the loop did not turn today at all (a box that
#              was off overnight, or a loop stopped on purpose, owes nothing;
#              and the standing rule is never to backfill a missed day)
# The answer lives in lib\DigestState.ps1 since T1262, because the claim asks
# the same question on behalf of the turn that owes the digest.
$digest = Get-DigestState -Repo $Repo -AsOf $DigestAsOf

# T4178: did D104's night window open last night? On 2026-12-07 three P0 films
# stayed parked through 00:00-04:00 while lane a turned six times, and nothing
# said why. Lane a only (no other lane may open it). `night=` is the summary's
# state (opened | lost(<kind>) | no-checks | unrecorded | not-owed); a note -
# DEGRADED - only when cards were parked for it and it never opened for a
# reason other than the user being at the box, which is the window working.
$nightState = 'n/a'
$nightLine = $null
$nightFlag = $false
if ($laneId -eq 'a') {
    try {
        . (Join-Path $PSScriptRoot 'lib\NightWindow.ps1')
        $nAsOf = if ($NightAsOf -ne [datetime]::MinValue) { $NightAsOf } else { Get-Date }
        $nLog = if ($NightLog) { $NightLog } else { Join-Path $Repo 'temp\night-window.jsonl' }
        $nDir = if ($env:GHOZTTY_TASK_DIR) { $env:GHOZTTY_TASK_DIR } else { Join-Path $Repo 'docs\design\windows-parity-tasks' }
        $nParked = @((Get-NightWindowParked -Dir $nDir) | ForEach-Object { $_.Id })
        $ns = Get-NightWindowSummary -Records (Read-NightWindowLog -Path $nLog) -Night (Get-NightWindowLastNight -Now $nAsOf) -ParkedNow $nParked
        $nightState = if (-not $ns.Owed -and $ns.State -ne 'opened') { 'not-owed' } elseif ($ns.State -eq 'lost') { "lost($($ns.Dominant))" } else { $ns.State }
        $nightLine = Format-NightWindowSummary $ns
        $nightFlag = [bool]$ns.Flag
    } catch { $nightState = 'unknown' }
}
$digestRel = $digest.Path
# `partial:<slugs>` (T1279) when the file is there but a morning step's H2
# category is not - steps 0.6/0.7 skipped in silence read healthy before.
$digestState = $digest.Field
# T2789: a digest is owed by the lane that OWNS the morning block (T2115), and
# only that lane may write it. Lane b read DEGRADED every morning between 05:00
# and lane a's first turn, with a remedy telling it to write a file
# morning-owner.ps1 forbids it to write. Ask the owner question the way the
# claim does (go-loop-exec.ps1), and only when there is something owed, so a
# present / not-due digest costs nothing. A refused lane reports
# `owed-by-a` (`owed-by-a:partial:<slugs>` for an incomplete file) and carries
# no note: the owning lane's own health line still says `missing`.
$digestOwedElsewhere = $false
if ($digest.State -eq 'missing' -or $digest.State -eq 'partial') {
    $ownerScript = Join-Path $PSScriptRoot 'morning-owner.ps1'
    if (Test-Path -LiteralPath $ownerScript) {
        $null = & powershell -NoProfile -ExecutionPolicy Bypass -File $ownerScript -Repo $Repo -StaleMinutes $StaleMinutes 2>&1 | Out-String
        if ($LASTEXITCODE -eq 3) {
            $digestOwedElsewhere = $true
            $digestState = if ($digest.State -eq 'missing') { 'owed-by-a' } else { "owed-by-a:$($digest.Field)" }
        }
    }
}

# --- the daily publish (T1292) ---------------------------------------------
#
# The digest field above exists because a step whose omission produces no signal
# eventually stops happening. Delivery had exactly that shape and it was worse,
# because the omission was *reported* - one polite SKIP line per evening in a
# temp log nobody reads - while the user went three days downloading a build
# from before the fix they had asked for. "Nothing shipped" has to be visible in
# the same place as "no digest", so it is.
#
# Read from the publish watermark alone: no gh, no network, no clock beyond the
# local date. daily-publish.ps1 is what reconciles a pushed tag against the
# release CI actually created, so by the time a state gets here it is honest.
#
#   ok         - published (or tagged and building) today or yesterday, and the
#                release carries everything on this branch
#   ok+<n>     - the same, except n commits have landed since that release and
#                are on nobody's machine (T1294)
#   stale-<n>d - the last publish was n days ago, n >= 2
#   failed     - the last attempt did not produce a release, or died before it
#                could record one (T1369)
#   never      - nothing has ever been published from this box
#
# The `+<n>` suffix exists because `ok` was true and misleading on 2026-09-03:
# the day HAD published, and 24 commits - including the fix for the bug the user
# had just reported - sat behind it. "Published" and "current" are different
# questions, and only the second one is the one a user feels. It is deliberately
# NOT a degrade: a commit landing after a release is the normal state of an
# afternoon, and a light that is always red is not a light. What degrades is a
# publish REQUEST that has gone unhonoured, because that is somebody asking for a
# release and not getting one.
# An `attempting` stamp older than this is a publish nobody finished (T1369).
# Two hours: the local packaging path's ReleaseFast build is the slowest thing
# that legitimately sits in this state, and it is nowhere near that.
function Test-PublishAttemptAbandoned($Wm, [datetime]$AsOf) {
    if (-not $Wm.at) { return $true }
    try { return (($AsOf - [datetime]::Parse([string]$Wm.at)).TotalHours -ge 2) } catch { return $true }
}

$publishState = 'never'
$publishTag = ''
$publishDate = ''
$publishCommit = ''
$publishBehind = $null
$requestReason = ''
$requestAgeHours = $null
try {
    if (Test-Path -LiteralPath $PublishWatermark) {
        $wmText = [IO.File]::ReadAllText($PublishWatermark).Trim()
        $wm = $null
        if ($wmText.StartsWith('{')) { $wm = $wmText | ConvertFrom-Json }
        elseif ($wmText -match '^(\d{4}-\d{2}-\d{2})') { $wm = [pscustomobject]@{ date = $Matches[1]; tag = ''; result = '' } }
        if ($wm -and $wm.date) {
            $publishDate = [string]$wm.date
            $publishTag = [string]$wm.tag
            $publishCommit = [string]$wm.commit
            $days = [int]([math]::Floor(($PublishAsOf.Date - ([datetime]::ParseExact($publishDate, 'yyyy-MM-dd', $null)).Date).TotalDays))
            if ([string]$wm.result -eq 'failed') { $publishState = 'failed' }
            elseif ([string]$wm.result -eq 'attempting' -and (Test-PublishAttemptAbandoned $wm $PublishAsOf)) {
                # A run that stamped `attempting` and never got as far as an
                # outcome - a crash, a reboot, a killed turn. Live for the
                # minutes a real publish takes, and after that it is a day that
                # shipped nothing while reading `ok`.
                $publishState = 'failed'
            }
            elseif ($days -ge 2) { $publishState = "stale-${days}d" }
            elseif ($days -lt 0) { $publishState = 'ok' }
            else { $publishState = 'ok' }
        }
    }
} catch { $publishState = 'never' }

# How far the shipped release is behind this branch. Local git only; a commit the
# repo does not have (a watermark from another clone) leaves the count unknown
# rather than guessed.
if ($publishState -eq 'ok' -and $publishCommit) {
    try {
        & git -C $Repo cat-file -e "$publishCommit^{commit}" 2>$null
        if ($LASTEXITCODE -eq 0) {
            $n = (& git -C $Repo rev-list --count "$publishCommit..HEAD" 2>$null)
            if ($LASTEXITCODE -eq 0 -and "$n" -match '^\d+$') {
                $publishBehind = [int]$n
                if ($publishBehind -gt 0) { $publishState = "ok+$publishBehind" }
            }
        }
    } catch { $publishBehind = $null }
}

# A release hold (daily-publish.ps1, `<watermark>-hold`) is the user's own
# choice, not a fault: while it stands, a waiting request and a quiet stretch
# are what was asked for. Say so on the line and do not degrade, or every check
# is red until the user says publish. A FAILED release still degrades.
$publishHeld = Test-Path -LiteralPath "$PublishWatermark-hold"

# A pending request is the loop being ASKED to ship and not having shipped.
try {
    if (Test-Path -LiteralPath $PublishRequest) {
        $rqText = [IO.File]::ReadAllText($PublishRequest).Trim()
        if ($rqText) {
            if ($rqText.StartsWith('{')) {
                $rq = $rqText | ConvertFrom-Json
                $requestReason = [string]$rq.reason
                if ($rq.at) { try { $requestAgeHours = ((Get-Date) - [datetime]::Parse([string]$rq.at)).TotalHours } catch { $requestAgeHours = $null } }
            } else {
                $requestReason = ($rqText -split "`n")[0].Trim()
            }
            if (-not $requestReason) { $requestReason = '(no reason recorded)' }
        }
    }
} catch { $requestReason = '' }

# --- the install-location audit (T727) --------------------------------------
#
# Same shape as the two fields above, and the same reason: on 2026-08-10 both
# portable install locations held a DEBUG ghoztty.exe beside a release
# ghoztty.com for most of a day, and the only way to find out was to read file
# sizes by hand. scripts\deliver-audit.ps1 runs the read-only audit once a day
# from the claim and leaves its verdict here.
#
#   ok         - every reachable location agrees, audited today or yesterday
#   wrong      - a location was reached and is not what it should be
#   skipped    - nothing was reachable (a sleeping NAS), or the audit timed out
#   stale-<n>d - nobody has audited for n days, n >= 2
#   never      - the audit has never run on this box
#
# `wrong` is reported and does NOT degrade the run. The state it names is fixed
# by a delivery, which needs a release build and is therefore a task rather than
# a thing this turn can do - and a light that stays red until someone gets round
# to it is a light people learn to read past (the same argument `publish=ok+<n>`
# makes about a commit landing after a release). What degrades is the READER
# stopping, because then nobody is looking at all.
$deliverState = 'never'
$deliverSummary = ''
$deliverProblems = 0
try {
    if (Test-Path -LiteralPath $DeliverWatermark) {
        $dwm = [IO.File]::ReadAllText($DeliverWatermark).Trim() | ConvertFrom-Json
        if ($dwm -and $dwm.date) {
            $deliverSummary = [string]$dwm.summary
            $deliverProblems = [int]$dwm.problems
            $days = [int]([math]::Floor(((Get-Date).Date - ([datetime]::ParseExact([string]$dwm.date, 'yyyy-MM-dd', $null)).Date).TotalDays))
            if ($days -ge 2) { $deliverState = "stale-${days}d" }
            else { $deliverState = [string]$dwm.result }
        }
    }
} catch { $deliverState = 'never' }

# --- verdict ----------------------------------------------------------------

$alive = ($state -eq 'held')
$notes = @()
# WAITING IS NOT DEAD (T4620). A turn that starts a long command in the
# background goes quiet until its notification arrives, and past -StaleMinutes
# the lock calls that `stale-heartbeat`. On 2026-12-26 14:39 that read DOWN here
# for a loop whose claude was alive and whose 50-minute sweep was still running
# - and start-go's rule for DOWN re-enters the loop, opening a second window
# beside a working one. The watchdog already told the two apart (`bg=1
# bgdead=0`); this asks the same question through the same helpers. Only a
# task that is still running holds the waiver: a dead or hung one (finished,
# notification lost) is the stall the watchdog exists to break, so it stays
# DOWN, and so does a stale-dead owner.
$bgWaiting = @()
if ($state -eq 'stale-heartbeat' -and $lock -and $lock.owner_alive) {
    try {
        $bgWaiting = @(Select-LoopPendingBackgroundTaskIds -States @(
            Get-LoopBackgroundTaskStates -TranscriptPath $transcript -TasksRoot $BackgroundTasksRoot))
    } catch { $bgWaiting = @() }
}
if ($bgWaiting.Count -gt 0) {
    $alive = $true
    $notes += ("the session has been quiet for $(Format-Age $ageMin) waiting on its own background " +
        "task$(if ($bgWaiting.Count -gt 1) { 's' }) $($bgWaiting -join ', '), still running - a long wait, not a dead loop " +
        '(the lock reads stale-heartbeat; T4620)')
}
if (-not $alive) { $notes += "loop owner is $state" }
if ($alive -and $marked -eq 0) { $notes += 'no [go-loop]-marked window' }
if ($alive -and $marked -gt 1) { $notes += "$marked marked windows (duplicate loops)" }
if ($alive -and $bgWaiting.Count -eq 0 -and $ageMin -gt $StaleMinutes) { $notes +="no activity for $([math]::Round($ageMin))m" }
# The progress gate (T1290). `age_minutes` above answers "did anything happen in
# that pane", which the watchdog's own nudge is enough to satisfy - so on
# 2026-09-03 the loop sat inert from 14:29 to 05:07 the next morning while this
# line read HEALTHY, six minutes after the nudge that had just refreshed the
# clock it was reading. A turn counter that has not advanced is the number that
# describes the thing being supervised, and it is the one that must decide.
$turnStalled = $false
# WHAT WAS THE PANE DOING (T1379). The note below used to end "read it with
# `ghoztty +read`" - the watchdog read and logged the pane (T1370) while this
# line, the one a human actually reads, decided on turn_age alone and sent them
# to do the reading by hand. So the pane is read ONCE here, for every quiet turn
# past the suspect bar (the backstop included), and its answer goes on the line
# (`pane_state=`) and into the note. A probe that throws is a note of its own,
# never a quiet pass (the 2026-09-06 lesson, kept below).
$paneProbed = $false
$paneState = $null
if ($alive -and -not $NoPaneProbe -and $pane -and $turnAgeMin -gt $TurnSuspectMinutes) {
    $paneProbed = $true
    try {
        . (Join-Path $PSScriptRoot 'go-loop-pane-probe.ps1')
        $paneState = if ($PaneTailFile) {
            ConvertTo-PaneState -Tail ([string](Get-Content -LiteralPath $PaneTailFile -Raw -Encoding UTF8))
        } else {
            Read-PaneState -PaneId $pane -GhozttyExe (Resolve-GhozttyCliExe -Exe $GhozttyExe)
        }
    } catch {
        $notes += ("the pane probe failed after $(Format-Age $turnAgeMin) of quiet turn, " +
            "so the composer and idle arms could not be asked: $($_.Exception.Message)")
    }
}
$paneWorking = if (-not $paneProbed) { 'not-asked' }
               elseif ($paneState -and $paneState.Working) { [string]$paneState.Working }
               else { 'unknown' }
$paneComposer = if ($paneState) { [string]$paneState.Composer } else { '' }
$paneLast = if ($paneState) { [string]$paneState.LastOutput } else { '' }
if ($alive -and $turnAgeMin -gt $TurnStaleMinutes) {
    $turnStalled = $true
    $head = ("no turn has completed for $(Format-Age $turnAgeMin) (turn $turn started " +
        "$(if ($turnStarted) { $turnStarted } else { 'before this field existed' }))")
    $said = if ($paneLast) { "; its last output was '$paneLast'" } else { '' }
    $notes += switch ($paneWorking) {
        'working' {
            "$head - the pane shows the session WORKING$said, so this is a very long turn rather than a dead one"
        }
        'idle' {
            if ($paneComposer -and (Get-LoopComposerKind $paneComposer) -eq 'suggestion') {
                # T1712: text the loop never types is Claude Code's greyed
                # prompt suggestion, drawn in an idle composer - not input.
                "$head - the pane is IDLE at an empty composer showing Claude Code's prompt " +
                "suggestion ('$paneComposer')${said}: the turn ended without its continuation"
            } elseif ($paneComposer) {
                "$head - the pane is IDLE with unsent text in its composer ('$paneComposer')${said}: the turn " +
                'typed its continuation and never submitted it (go.md step 7)'
            } else {
                "$head - the pane is IDLE at an empty composer${said}: the turn ended without its continuation"
            }
        }
        'unknown' {
            "$head - and the pane could not be read, so what it is doing is unknown; read it with " +
            '`ghoztty +read --name=<pane>` before theorising (an API 529 sits there looking exactly like a live session)'
        }
        default {
            "$head - the pane may be moving without the loop working; read it with " +
            '`ghoztty +read --name=<pane>` before theorising (an API 529 sits there looking exactly like a live session)'
        }
    }
}
# AND SAY WHY, WHEN THE SESSION ITSELF SAYS WHY (T1483).
#
# The note above ends "read the pane before theorising", which is sound advice
# and useless to a loop running unattended: between 2026-09-09 and 2026-09-12
# nobody read the pane for 63.5 hours, and the reason was sitting in the session
# transcript the whole time in machine-readable form - every turn's first reply
# was "You've hit your monthly spend limit ... your weekly limit resets Sep 12,
# 1am". This line is the one a controller actually reads, so it carries the
# answer rather than the instruction to go looking for it. Same classifier the
# watchdog uses, for the same reason AF exists: two supervisors must not reach
# different conclusions about one session.
$blocker = @{ Blocked = $false; Kind = 'none'; Why = ''; ResetsAt = ''; Source = 'none' }
if ($alive -and $turnAgeMin -gt $TurnSuspectMinutes) {
    try {
        . (Join-Path $PSScriptRoot 'loop-session.ps1')
        $blocker = Resolve-LoopBlocker -TranscriptPath $transcript
    } catch {
        $notes += "the session transcript could not be classified, so an external blocker would be invisible here: $($_.Exception.Message)"
    }
}
$blockerRemedy = ''
if ($blocker.Blocked -and $blocker.NeedsUser) {
    # The one blocker that does NOT lift on its own (T2097): saying "resumes once
    # that lifts" over an expired login is how 2.5 days passed with nobody told.
    $blockerRemedy = Get-LoopBlockerRemedy -Kind $blocker.Kind -WindowMarker (Get-LoopLaneMarker $laneId)
    $notes += ("the session is BLOCKED($($blocker.Kind)) and only YOU can clear it - its last answer was " +
        "'$($blocker.Why)'. To fix: $blockerRemedy")
} elseif ($blocker.Blocked) {
    $notes += ("the session is BLOCKED($($blocker.Kind)) and no amount of nudging clears it - its last answer was " +
        "'$($blocker.Why)'" +
        $(if ($blocker.ResetsAt) { " (clears $($blocker.ResetsAt))" } else { '' }) +
        ' - the loop resumes on its own once that lifts')
}

# HEALTH AND THE WATCHDOG MUST NOT DISAGREE (user, 2026-09-06).
#
# The 180m backstop above was this line's only turn arm, so twice in one
# morning the watchdog logged STALLED(by=composer) over a composer holding
# unsent text while this line, six feet away, printed HEALTHY - once for 76
# minutes with the turn's work uncommitted. Two supervisors reading the same
# pane and reaching opposite verdicts is worse than either being wrong alone:
# the controller checks THIS one, and it said everything was fine.
#
# So ask the same question through the same function the watchdog uses, rather
# than growing a second opinion here. `Resolve-LoopStallVerdict` carries all
# three arms (180m backstop, suspect+composer, suspect+idle) and is unit
# tested; only the backstop is re-stated above, with its own richer note.
$stallReprobe = 'none'
if (-not $turnStalled -and $paneProbed) {
    # A probe that THROWS must not read as a quiet pass. The first cut called
    # Resolve-GhozttyCliExe with no -Exe; PowerShell wrote two red blocks to
    # stderr, the arm was skipped, and the line still printed HEALTHY - a
    # broken supervisor reporting health, which is the failure this whole block
    # exists to end. So the probe (read once, above the backstop) is wrapped,
    # and being unable to look is itself a note.
    $verdict = if ($paneState) {
        Resolve-LoopStallVerdict -TurnAgeMinutes $turnAgeMin `
            -StaleMinutes $TurnStaleMinutes -SuspectMinutes $TurnSuspectMinutes `
            -ComposerText ([string]$paneState.Composer) `
            -PaneState $(if ($paneState.Working) { [string]$paneState.Working } else { 'unknown' }) `
            -BackgroundPending @(Get-LoopPendingBackgroundTasks -TranscriptPath $transcript).Count
    } else { @{ Stalled = $false; Clock = 'none'; Why = '' } }
    # T1370's lesson, re-learned here: "the composer looked empty" and "the
    # composer was never read" must never be the same line. Read-PaneState
    # answers a failed probe with a BLIND record rather than an exception, so
    # without this a ghoztty that cannot be reached reads as a quiet, healthy
    # pane - measured with -GhozttyExe pointed at a path that does not exist,
    # which printed HEALTHY.
    if ($paneState -and [string]$paneState.Working -eq 'unknown') {
        $notes += ("the pane could not be read after $(Format-Age $turnAgeMin) of quiet turn, " +
            'so a wedged composer would be invisible here - check the pane by hand with ' +
            '`ghoztty +read --name=<pane>`')
    }
    # A TURN BOUNDARY IS NOT A STALL (T3094). Twice on 2026-11-14 the 2h
    # postmortem tick read `stalled(by=idle)` while the pane tail showed a live
    # spinner, and a re-run 8-13 s later read HEALTHY at turn+1 - the probe had
    # caught the composer between a turn's last output and its continuation
    # landing. The watchdog logged session=working in the same minute. So a
    # pane-based verdict is asked again after a short gap: the turn counter
    # first (it moving is proof by itself), then the pane through the same
    # verdict function. Only a stall that survives both is reported.
    if ($verdict.Stalled -and $verdict.Clock -ne 'turn') {
        $firstClock = [string]$verdict.Clock
        $live = -not $PaneTailFile
        if ($live -and $ReprobeSeconds -gt 0) { Start-Sleep -Seconds $ReprobeSeconds }
        $turn2 = $turn
        if ($live) {
            try {
                $lockArgs2 = @('status', '-Json', '-StaleMinutes', $StaleMinutes)
                if ($LockPath) { $lockArgs2 += @('-LockPath', $LockPath, '-NoPaneProbe') }
                $raw2 = & powershell -NoProfile -File (Join-Path $PSScriptRoot 'go-loop-lock.ps1') @lockArgs2 2>$null
                if ($raw2) { $l2 = ($raw2 | Out-String | ConvertFrom-Json); if ($l2 -and $l2.turn) { $turn2 = [int]$l2.turn } }
            } catch { }
        }
        if ($turn2 -gt $turn) {
            $stallReprobe = "cleared(turn $turn -> $turn2)"
            $verdict = @{ Stalled = $false; Clock = 'none'; Why = '' }
        } else {
            $pane2 = $null
            try {
                $pane2 = if ($PaneTailFile) {
                    $rf = if ($ReprobeTailFile) { $ReprobeTailFile } else { $PaneTailFile }
                    ConvertTo-PaneState -Tail ([string](Get-Content -LiteralPath $rf -Raw -Encoding UTF8))
                } else {
                    Read-PaneState -PaneId $pane -GhozttyExe (Resolve-GhozttyCliExe -Exe $GhozttyExe)
                }
            } catch { $pane2 = $null }
            # A re-probe that cannot read the pane does NOT clear the first
            # verdict: being unable to look twice is no better than once.
            if ($pane2 -and $pane2.Working -and [string]$pane2.Working -ne 'unknown') {
                $v2 = Resolve-LoopStallVerdict -TurnAgeMinutes $turnAgeMin `
                    -StaleMinutes $TurnStaleMinutes -SuspectMinutes $TurnSuspectMinutes `
                    -ComposerText ([string]$pane2.Composer) -PaneState ([string]$pane2.Working) `
                    -BackgroundPending @(Get-LoopPendingBackgroundTasks -TranscriptPath $transcript).Count
                if (-not $v2.Stalled) {
                    $stallReprobe = "cleared(pane $([string]$pane2.Working))"
                    $verdict = $v2
                    $paneState = $pane2
                    $paneWorking = [string]$pane2.Working
                    $paneComposer = [string]$pane2.Composer
                    $paneLast = [string]$pane2.LastOutput
                } else {
                    $stallReprobe = "confirmed($firstClock)"
                }
            } else {
                $stallReprobe = "confirmed($firstClock, re-probe unreadable)"
            }
        }
    }
    if ($verdict.Stalled) {
        $turnStalled = $true
        $notes += ("stalled(by=$($verdict.Clock)): $($verdict.Why)" +
            $(if ($paneLast) { " (last output: '$paneLast')" } else { '' }) +
            $(if ($stallReprobe -like 'confirmed*') { ' - and still so on a second look, so this is not a turn boundary in flight' } else { '' }) + ' - the watchdog ' +
            'sees this too and will nudge; if it keeps recurring, the turn is ending ' +
            'without submitting its own continuation, which is a go.md step 7 failure')
    }
}
if (-not $watchdog) { $notes += 'watchdog is not running' }
if (-not $dashboard) { $notes += "dashboard is not listening on $Port" }
# One claim per running lane is the normal shape with two lanes (2026-10-29:
# a:T2473 + b:T2485 printed DEGRADED); only claims beyond that are a leftover.
$heldLanes = @($lanes | Where-Object { $_.state -eq 'held' }).Count
if ($inProgress.Count -gt [Math]::Max(1, $heldLanes)) {
    $notes += "$($inProgress.Count) tasks claimed in-progress for $([Math]::Max(1, $heldLanes)) running lane(s)"
}
if ($digestOwedElsewhere) {
    # Lane a owns it (T2115/T2789): nothing for this lane to do, so no note.
} elseif ($digestState -eq 'missing') {
    $notes += "today's digest is missing - go.md step 0.5, write $digestRel (never backfill an older day)"
} elseif ($digest.State -eq 'partial') {
    $notes += ("today's digest is incomplete - $digestRel has no " +
        ((@($digest.Missing) | ForEach-Object { "## $_" }) -join ', ') +
        ' (go.md steps 0.5-0.7 each write one; finish them, never stub them)')
}
if ($nightFlag) {
    $notes += ("$nightLine - scripts\night-window.ps1 night says the same; the parked films wait another day")
}
if ($publishState -eq 'never') {
    $notes += 'nothing has ever been published from this box - go.md step 6.5, scripts\daily-publish.ps1 -Check says whether one is due'
} elseif ($publishState -eq 'failed') {
    $notes += ("the last publish did not land: $(if ($publishTag) { $publishTag } else { $publishDate }) was tagged and no release exists - " +
        'check the Release (Windows) run for that tag; once a fix has landed, the next task-boundary run of ' +
        'scripts\daily-publish.ps1 retries on its own (T1369)')
} elseif ($publishState -like 'stale-*' -and -not $publishHeld) {
    $notes += "nothing has shipped since $publishDate ($publishState) - the work that has landed since is not on the user's machine"
}
if ($deliverState -eq 'never') {
    $notes += 'the install locations have never been audited - go.md step 0 runs scripts\deliver-audit.ps1; run it by hand to see what is in them'
} elseif ($deliverState -like 'stale-*') {
    $notes += "nobody has audited the install locations for $($deliverState -replace 'stale-') - the audit that would notice a wrong build sitting there is not running"
}
# `wrong` deliberately adds no note: it is on the line and in the claim report,
# and it must not hold the run degraded until somebody delivers.
if ($requestReason -and -not $publishHeld -and ($null -eq $requestAgeHours -or $requestAgeHours -ge $RequestStaleHours)) {
    $notes += ("a publish was requested and has not gone out" +
        $(if ($null -ne $requestAgeHours) { " ($([math]::Round($requestAgeHours))h ago)" } else { '' }) +
        ": $requestReason - the next task-boundary run of scripts\daily-publish.ps1 ships it")
}
# T4602: a drive the comparison worktrees filled stops every build. Only a low
# reading pays for the worktree walk and the sizes, so a healthy run stays fast.
$disk = Get-RepoDiskState -Repo $Repo -FloorGB $DiskFloorGB -FreeGBOverride $DiskFreeGB
# T4615: the repo's own temp\ is the third writer on D:. Its size comes from the
# last temp-sweep record - one small file - never from walking 100 GB here.
$tempRec = Get-TempSweepRecord -StatePath (Join-Path $Repo 'temp\temp-sweep.json')
$diskLargest = @()
if ($disk.Low) {
    try {
        $sweepable = @(Get-StaleWorktrees -Repo $Repo | Where-Object { $_.Sweepable } | Select-Object -First 10)
        $diskLargest = @($sweepable | ForEach-Object {
                [pscustomobject]@{ Path = $_.Path; GB = [math]::Round((Get-TreeBuildBytes -Path $_.Path) / 1GB, 1) }
            } | Sort-Object GB -Descending | Select-Object -First 3)
    } catch {}
    $named = if ($diskLargest.Count) { ' - largest sweepable: ' + (($diskLargest | ForEach-Object { "$($_.Path) ($($_.GB) GB)" }) -join ', ') } else { ' - no comparison worktree is sweepable' }
    $tempNamed = if ($tempRec.TempGB -ge 0) { "; repo temp\ held $($tempRec.TempGB) GB at its last sweep ($($tempRec.AgeHours)h ago)" } else { '; repo temp\ has never been swept' }
    $notes += ("$($disk.Drive) has $($disk.FreeGB) GB free (floor $($disk.FloorGB) GB)$named$tempNamed; " +
        'free it with: powershell -NoProfile -File scripts\worktree-sweep.ps1 sweep, then scripts\temp-sweep.ps1 sweep')
}

$verdict = 'healthy'
$code = 0
if (-not $alive) { $verdict = 'down'; $code = 2 }
elseif ($notes.Count -gt 0) { $verdict = 'degraded'; $code = 1 }

# A requested stop reads EXACTLY like a dead loop - no owner, no marked window,
# no activity - so without this the 2-hourly supervisor check answers DOWN and
# revives the thing the user just asked to stop. Its own verdict and its own
# exit code (3), because "stopped" is not a degraded "down": nothing is wrong.
$stopReq = Get-LoopStop -Repo $Repo -Path $StopPath
if ($stopReq) {
    $verdict = 'stopped'
    $code = 3
    $notes = @(("stopped by request at $($stopReq.requested_at) by $($stopReq.requested_by)" +
        $(if ($stopReq.reason) { " - $($stopReq.reason)" } else { '' }))) +
        @('resume with: powershell -NoProfile -File scripts\go-loop-exec.ps1 resume') +
        # A loop parked on purpose is not turning BY DESIGN, so the progress
        # note is dropped here with the other two: nothing is wrong.
        ($notes | Where-Object { $_ -notmatch '^loop owner is |^watchdog is not running$|^no turn has completed ' })
}

if ($Json) {
    [ordered]@{
        at             = Now-Iso
        verdict        = $verdict
        state          = $state
        uptime         = $uptime
        uptime_minutes = $uptimeMin
        turn           = $turn
        pane_id        = $pane
        claude_pid     = $loopPid
        age_minutes    = if ([double]::IsInfinity($ageMin)) { $null } else { $ageMin }
        turn_started     = $turnStarted
        turn_age_minutes = if ([double]::IsInfinity($turnAgeMin)) { $null } else { $turnAgeMin }
        turn_stalled     = $turnStalled
        bg_waiting       = @($bgWaiting)
        pane_state       = $paneWorking
        pane_composer    = $paneComposer
        pane_last_output = $paneLast
        stall_reprobe    = $stallReprobe
        blocked          = [bool]$blocker.Blocked
        blocked_kind     = [string]$blocker.Kind
        blocked_why      = [string]$blocker.Why
        blocked_resets_at = [string]$blocker.ResetsAt
        blocked_needs_user = [bool]$blocker.NeedsUser
        blocked_remedy   = $blockerRemedy
        marked_windows = $marked
        watchdog       = $watchdog
        dashboard      = $dashboard
        in_progress    = $inProgress
        open_decisions = $openDecisions
        digest         = $digestState
        digest_path    = $digestRel
        digest_missing = @($digest.Missing)
        publish        = $publishState
        publish_tag    = $publishTag
        publish_date   = $publishDate
        publish_commit = $publishCommit
        publish_behind = $publishBehind
        publish_request = $requestReason
        publish_held   = $publishHeld
        night            = $nightState
        night_summary    = $nightLine
        deliver          = $deliverState
        deliver_problems = $deliverProblems
        deliver_summary  = $deliverSummary
        disk             = $disk.Text
        disk_free_gb     = $disk.FreeGB
        disk_largest     = @($diskLargest)
        temp             = $tempRec.Text
        temp_swept_at    = $(if ($tempRec.At) { $tempRec.At.ToString('o') } else { $null })
        stopped        = [bool]$stopReq
        lane           = $laneId
        lanes          = @($lanes)
        notes          = $notes
    } | ConvertTo-Json -Depth 4
} else {
    $task = if ($inProgress.Count) { $inProgress -join ',' } else { 'none' }
    "$(Now-Iso) $($verdict.ToUpper()) uptime=$uptime turn=$turn turn_age=$(Format-Age $turnAgeMin) pane_state=$paneWorking state=$state bg_wait=$($bgWaiting.Count) pane=$pane pid=$loopPid " +
    "task=$task decisions_open=$openDecisions digest=$digestState publish=$publishState$(if ($publishHeld) { '(held' + $(if ($requestReason) { ',request-waiting' } else { '' }) + ')' } else { '' }) night=$nightState deliver=$(if ($deliverState -eq 'wrong') { "wrong($deliverProblems)" } else { $deliverState }) blocked=$(if ($blocker.Blocked) { $blocker.Kind + $(if ($blocker.NeedsUser) { '(needs-you)' } else { '' }) } else { 'no' }) windows=$marked watchdog=$watchdog dashboard=$dashboard $($disk.Text) $($tempRec.Text) lane=$laneId lanes=$lanesText"
    foreach ($n in $notes) { "  - $n" }
}

if ($Postmortem) {
    ''
    '=== lock history (newest last) ==='
    $hist = Join-Path $Repo 'temp\go-loop-history.jsonl'
    if (Test-Path $hist) { Get-Content $hist -Tail 20 } else { "(none yet: $hist)" }
    ''
    '=== watchdog log ==='
    $wlog = Get-LoopLaneWatchdogLog $laneId
    if (Test-Path $wlog) { Get-Content $wlog -Tail 20 } else { "(none: $wlog)" }
    ''
    '=== the loop pane, last 30 lines (T1290) ==='
    # Three stalls running were theorised about from the ledger when the answer
    # was one command away in the pane: "API Error: 529 Overloaded" reads as a
    # perfectly live session to every other probe here.
    if ($pane) {
        $exe = "$env:LOCALAPPDATA\Programs\Ghoztty\ghoztty.exe"
        if (Test-Path -LiteralPath $exe) {
            try { (& $exe +read "--name=$pane" '--lines=30' 2>&1 | ForEach-Object { $_.ToString() }) } catch { "(read failed: $_)" }
        } else { "(no ghoztty.exe at $exe)" }
    } else { '(no pane recorded on the lock)' }
    ''
    '=== ghoztty / agent process ages (a restart kills the loop AND the tracker) ==='
    Get-CimInstance Win32_Process -Filter "Name='ghoztty.exe' OR Name='ghoztty-agent.exe'" |
        Select-Object ProcessId, Name, CreationDate, ExecutablePath | Format-Table -AutoSize | Out-String
    '=== claude processes ==='
    Get-Process claude -ErrorAction SilentlyContinue |
        Select-Object Id, StartTime | Sort-Object StartTime | Format-Table -AutoSize | Out-String
}

exit $code
