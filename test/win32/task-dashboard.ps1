<#
.SYNOPSIS
  Acceptance test for the task dashboard server + page (T505).

.DESCRIPTION
  Starts scripts\task-dashboard.js on a private port and asserts the HTTP
  surface the page depends on, from outside, the way the page consumes it:

    - the served page carries the T505 event-L2 wiring (openEvent dialog,
      whole-card hover, the /api/commit fetch) and its inline script parses;
    - /api/data answers with an activity feed whose work items carry the sha
      the page hands to /api/commit, and carries every priority band the CLI
      knows, in queue order (T345 - the payload keeps its own copy of that
      closed set, so a band it has not learned is invisible on the charts);
    - /api/commit returns the FULL commit message for a real sha (oracle:
      git show -s on the same sha), and refuses a malformed or unknown sha
      with 400/404 rather than resolving whatever it was handed;
    - the pre-existing /api/task surface still answers, as the regression
      control;
    - a loop blocked by something only the user can clear reaches the payload
      with its reason and reset time (T1484), and a record belonging to a turn
      the loop has since completed does NOT - a stale "blocked" over a working
      loop being worse than none at all;
    - a live loop whose current turn has run past the stall threshold reaches
      the payload as stalled, with its turn age, while a fresh turn does not
      (T1298) - alive and turning are different questions;
    - every OTHER lane carries the same turn clock (T2228), so a stalled
      lane b reads as stalled on a board served from lane a, and a lane whose
      owner is gone carries no clock at all.

  The server is started on a port this script verified free first, because the
  server treats EADDRINUSE as "already serving" and exits 0 - a leftover
  server from an older tree would then be the thing under test. The page
  marker assertions double as the identity check: a stale server cannot serve
  the new page.

  No GUI, no desktop, no ghoztty processes - node + HTTP only.

  Prints a single verdict line via Write-TestVerdict, like every other script
  here. ASCII-only by design (PS 5.1 on this box mangles non-ASCII on
  rewrite).
#>
[CmdletBinding()]
param(
    [int]$Port = 0
)

$ErrorActionPreference = 'Stop'
$Repo = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
. (Join-Path $PSScriptRoot 'lib\TestScore.ps1')
. (Join-Path $PSScriptRoot 'lib\FreePort.ps1')

$script:pass = 0
$script:fail = 0
$script:skipped = 0
function Assert([string]$label, [bool]$cond, [string]$detail = '') {
    if ($cond) { $script:pass++; Write-Host "  PASS $label" }
    else {
        $script:fail++
        Write-Host "  FAIL $label$(if ($detail) { ' -- ' + $detail })"
    }
}

$node = Get-Command node -ErrorAction SilentlyContinue
if (-not $node) {
    Write-TestAssertedNothing -Reason 'node is not installed on this box, so the dashboard server cannot run'
}

$dash = Join-Path $Repo 'scripts\task-dashboard.js'
$page = Join-Path $Repo 'scripts\task-dashboard.page.html'

# --- draw a port the OS just handed out -------------------------------------
# The server's EADDRINUSE branch exits 0 with "(already serving)", so starting
# it on a busy port silently tests whatever other server holds it. Every port
# here is DRAWN (lib\FreePort.ps1), never scanned out of a fixed range: until
# T1991 this script and dashboard-dom.ps1 both took the first free port in
# 7861-7880, so side by side in the acceptance pool one of them answered the
# other's requests and this script went red 9 times.
$Port = Resolve-TestPort -Name 'dashboard' -Port $Port
$Base = "http://127.0.0.1:$Port"

# --- HTTP helper: status + body, no throw on 4xx ----------------------------
function Get-Http([string]$url, [int]$timeoutSec = 30) {
    try {
        $r = Invoke-WebRequest -UseBasicParsing -Uri $url -TimeoutSec $timeoutSec
        return [pscustomobject]@{ Status = [int]$r.StatusCode; Body = [string]$r.Content }
    } catch [System.Net.WebException] {
        $resp = $_.Exception.Response
        if ($null -eq $resp) { return [pscustomobject]@{ Status = -1; Body = $_.Exception.Message } }
        $sr = New-Object System.IO.StreamReader ($resp.GetResponseStream())
        $body = $sr.ReadToEnd(); $sr.Close()
        return [pscustomobject]@{ Status = [int]$resp.StatusCode; Body = $body }
    }
}

Write-Host "task-dashboard acceptance (T505) on port $Port"
# stderr: n/a - this starts node (the dashboard server), not ghoztty.
$srv = Start-Process -FilePath $node.Source -ArgumentList ('"' + $dash + '" --port ' + $Port) `
    -WorkingDirectory $Repo -WindowStyle Hidden -PassThru
try {
    # --- readiness ----------------------------------------------------------
    $up = $false
    foreach ($i in 1..60) {
        $r = Get-Http "$Base/" 5
        if ($r.Status -eq 200) { $up = $true; break }
        Start-Sleep -Milliseconds 500
    }
    Assert 'server answers GET / within 30s' $up
    if (-not $up) { throw 'ABORT: server never came up; nothing else can be measured' }
    $html = (Get-Http "$Base/").Body

    # --- section A: the page ships the event L2 (T505) ----------------------
    Assert 'A1 page defines the openEvent dialog' ($html -match 'function openEvent\(')
    Assert 'A2 page fetches /api/commit for the full message' ($html -match '/api/commit\?sha=')
    Assert 'A3 timeline cards have a whole-card hover state' ($html -match '\.ev:hover')
    Assert 'A4 timeline cards are keyboard-openable' ($html -match "openEvent\(a\)")
    Assert 'A4b the Reviews view is in the nav and reads /api/prs (T1182)' ($html -match "\['reviews', 'Reviews'\]" -and $html -match "fetch\('api/prs'")

    # The inline script must PARSE - a syntax error takes the whole dashboard
    # down to a blank page while the server keeps answering 200.
    $m = [regex]::Match($html, '(?s)<script>(.*?)</script>')
    Assert 'A5 page has one inline script' $m.Success
    if ($m.Success) {
        $tmp = Join-Path $env:TEMP "task-dashboard-page-$PID.js"
        [System.IO.File]::WriteAllText($tmp, $m.Groups[1].Value)
        & $node.Source --check $tmp 2>&1 | Out-Null
        Assert 'A6 the inline page script parses (node --check)' ($LASTEXITCODE -eq 0)
        Remove-Item $tmp -Force -ErrorAction SilentlyContinue
    }

    # A7: every child the server starts passes windowsHide. After a
    # self-restart the server is detached with no console, so a git or
    # powershell child without it gets a NEW console, and the default terminal
    # put a window on the user's screen every few seconds (2026-11-24).
    $src = [System.IO.File]::ReadAllText((Join-Path $Repo 'scripts\task-dashboard.js'))
    $calls = [regex]::Matches($src, '(?s)(?<![.\w])(execFileSync|execFile|execSync|spawnSync|spawn|exec)\((?:[^()]|\((?:[^()]|\([^()]*\))*\))*\)')
    $bare = @($calls | Where-Object { $_.Value -notmatch 'windowsHide:\s*true' } | ForEach-Object { ($_.Value -split "`n")[0].Trim() })
    Assert 'A7 every child process the server starts passes windowsHide' ($calls.Count -ge 5 -and $bare.Count -eq 0) "calls=$($calls.Count) without windowsHide: $($bare -join ' | ')"

    # --- section B: /api/data carries what the cards need -------------------
    $data = $null
    $r = Get-Http "$Base/api/data" 120
    Assert 'B1 /api/data answers 200' ($r.Status -eq 200) "got $($r.Status)"
    try { $data = $r.Body | ConvertFrom-Json } catch {}
    Assert 'B2 /api/data is JSON with an activity feed' ($null -ne $data -and $null -ne $data.activity)
    $work = @($data.activity | Where-Object { $_.kind -eq 'work' })
    Assert 'B3 the feed has at least one work event' ($work.Count -ge 1) "got $($work.Count)"
    Assert 'B4 work events carry the sha the L2 fetch needs' `
        ($work.Count -ge 1 -and $work[0].sha -match '^[0-9a-f]{7,40}$') "got '$(if ($work.Count) { $work[0].sha })'"

    # The priority bands are the queue's own vocabulary, and the dashboard keeps
    # a SECOND copy of the closed set (here, and again in the page's PRI_LABEL /
    # priRank). A band the CLI knows and this payload does not is invisible on
    # the charts: that is exactly how `P3` hid in two real task files until T345
    # went looking. Assert the set, and assert its order, since "reviewed and
    # deliberately last" must still rank ahead of "nobody has looked yet".
    $bands = @($data.priorities | ForEach-Object { $_.priority })
    Assert 'B5 the payload carries every priority band, untriaged last' `
        (($bands -join ',') -eq 'P0,P1,P2,P3,untriaged') "got '$($bands -join ',')'"

    # --- section C: /api/commit, both directions ----------------------------
    # C4 proves the endpoint serves the WHOLE message, not just the subject, so
    # it needs a commit that actually has a body. It used to take HEAD blindly
    # and went red whenever the newest commit was a one-liner - which the loop's
    # own `chore(tracker): ...` commits routinely are (ae4ba7b5b, 2026-08-17).
    # A red that depends on what someone last committed is not evidence about
    # the endpoint, so pick the newest commit with a body and say so when there
    # is none rather than failing an assertion nothing in the code can satisfy.
    $head = (& git -C $Repo rev-parse --short=9 HEAD).Trim()
    foreach ($cand in (& git -C $Repo log -40 --format=%h)) {
        $cand = $cand.Trim()
        if (-not $cand) { continue }
        if ((& git -C $Repo show -s --format=%b $cand) -join "`n" -match '\S') {
            $head = (& git -C $Repo rev-parse --short=9 $cand).Trim()
            break
        }
    }
    $subject = (& git -C $Repo show -s --format=%s $head).Trim()
    $r = Get-Http "$Base/api/commit?sha=$head"
    Assert 'C1 a real sha answers 200' ($r.Status -eq 200) "got $($r.Status)"
    $j = $null
    try { $j = $r.Body | ConvertFrom-Json } catch {}
    Assert 'C2 the answer echoes the sha' ($null -ne $j -and $j.sha -eq $head)
    $firstLine = if ($null -ne $j -and $j.body) { ($j.body -split "`n")[0].Trim() } else { '' }
    Assert 'C3 the body is the full message (first line = git subject)' ($firstLine -eq $subject) `
        "got '$firstLine' want '$subject'"
    $bodyText = (& git -C $Repo show -s --format=%b $head) -join "`n"
    if ($bodyText -match '\S') {
        Assert 'C4 the body reaches past the first paragraph' `
            ($null -ne $j -and $j.body.Length -gt $firstLine.Length)
    }
    else {
        "  SKIP C4: no commit with a body in the last 40 - nothing to prove the full-message path against"
        $script:skipped++
    }

    if ($work.Count -ge 1 -and $work[0].sha) {
        $r = Get-Http "$Base/api/commit?sha=$($work[0].sha)"
        $j = $null
        try { $j = $r.Body | ConvertFrom-Json } catch {}
        Assert 'C5 the sha exactly as the feed ships it resolves' `
            ($r.Status -eq 200 -and $null -ne $j -and $j.body.Length -gt 0) "got $($r.Status)"
    } else {
        Write-Host 'SKIP  C5: no work event in the feed to take a sha from'
        $script:skipped++
    }

    $r = Get-Http "$Base/api/commit?sha=zzz"
    Assert 'C6 a non-hex sha is refused with 400' ($r.Status -eq 400) "got $($r.Status)"
    $r = Get-Http "$Base/api/commit?sha=..%2F..%2Fsecret"
    Assert 'C7 a traversal-shaped sha is refused with 400' ($r.Status -eq 400) "got $($r.Status)"
    $r = Get-Http "$Base/api/commit?sha=$('deadbeef' * 5)"
    Assert 'C8 an unknown-but-valid-hex sha answers 404' ($r.Status -eq 404) "got $($r.Status)"
    $r = Get-Http "$Base/api/commit"
    Assert 'C9 a missing sha is refused with 400' ($r.Status -eq 400) "got $($r.Status)"

    # --- section D: the pre-existing surface still answers ------------------
    $r = Get-Http "$Base/api/task?id=T505"
    $j = $null
    try { $j = $r.Body | ConvertFrom-Json } catch {}
    Assert 'D1 /api/task still serves a task body' `
        ($r.Status -eq 200 -and $null -ne $j -and $j.body -match '## Summary') "got $($r.Status)"

    # --- section E: the click path, in a real browser -----------------------
    # ?selftest=event makes the page itself click the first timeline card,
    # require the event dialog + a loaded commit message, and close it again,
    # writing the verdict into the DOM - which --dump-dom can read. An HTTP
    # probe cannot see a click path; this can.
    $edge = @(
        "$env:ProgramFiles (x86)\Microsoft\Edge\Application\msedge.exe",
        "${env:ProgramFiles(x86)}\Microsoft\Edge\Application\msedge.exe",
        "$env:ProgramFiles\Microsoft\Edge\Application\msedge.exe"
    ) | Where-Object { Test-Path $_ } | Select-Object -First 1
    if ($edge) {
        # A PRIVATE profile, always (T2111). Without --user-data-dir Edge uses
        # %LOCALAPPDATA%'s default profile: alone that is the user's real one,
        # and in an acceptance worker (its own fresh LOCALAPPDATA) it is a
        # brand-new profile, so Edge runs first-run setup and its helper
        # processes outlive the launcher while still holding the redirected
        # stdout - the ReadAllText below then threw a sharing violation and
        # aborted the suite. dashboard-dom.ps1 has always done it this way.
        $edgeWork = Join-Path $env:TEMP "task-dashboard-edge-$PID"
        New-Item -ItemType Directory -Force -Path $edgeWork | Out-Null
        $dom = Join-Path $edgeWork 'dom.html'
        $edgeProfile = Join-Path $edgeWork 'edge-profile'
        & cmd /c "`"$edge`" --headless=new --disable-gpu --hide-scrollbars --no-first-run --user-data-dir=`"$edgeProfile`" --virtual-time-budget=20000 --dump-dom `"$Base/?selftest=event`" > `"$dom`" 2>nul"
        # A helper that still holds the file a moment after the launcher exits
        # is waited out (bounded), not allowed to abort every later section.
        $domText = ''
        $readErr = ''
        $deadline = (Get-Date).AddSeconds(20)
        while (Test-Path $dom) {
            try { $domText = [System.IO.File]::ReadAllText($dom); $readErr = ''; break }
            catch [System.IO.IOException] {
                $readErr = $_.Exception.Message
                if ((Get-Date) -gt $deadline) { break }
                Start-Sleep -Milliseconds 250
            }
        }
        $verdictLine = ([regex]::Match($domText, 'T505-SELFTEST [^<]*')).Value
        Assert 'E1 the in-browser click path passes' ($verdictLine -eq 'T505-SELFTEST PASS') `
            "got '$verdictLine'$(if ($readErr) { '; dom file still locked after 20s: ' + $readErr })"
        # The profile is a scratch dir this script made; a still-exiting
        # helper may hold a file in it, which is not worth a failure.
        Remove-Item $edgeWork -Recurse -Force -ErrorAction SilentlyContinue
    } else {
        Write-Host 'SKIP  E1: Edge is not installed on this box'
        $script:skipped++
    }

    # --- section F: the blocked loop the payload has to report (T1484) ------
    # A loop stopped by something only the user can clear - a spend limit - is
    # what the page's top bar exists for, and "blocked" is a state no harness
    # can wait for on a live box. So the two files the answer is derived from
    # are staged: the loop lock, and the watchdog state the supervisor stamps
    # its classification into. `--loop` prints exactly that half of the
    # payload, so all three cases cost milliseconds instead of a history walk.
    #
    # The third case is the one that matters most. The bar clearing itself is
    # not a timer: the watchdog records the TURN it was looking at, and a turn
    # that has since completed makes the record history. A stale "blocked" over
    # a working loop is worse than no bar at all, so it is measured here rather
    # than assumed.
    $fix = Join-Path $env:TEMP "dashboard-loop-$PID"
    New-Item -ItemType Directory -Force -Path $fix | Out-Null
    try {
        $lockFile = Join-Path $fix 'lock.json'
        $wdFile   = Join-Path $fix 'watchdog.json'
        # A live pid, so the payload reads the loop as running without shelling
        # out to the real lock for a second opinion.
        @{ state = 'held'; pane_id = 'FIXTURE'; claude_pid = $PID; turn = 12
           turn_started = '2026-09-09T13:00:00.0000000-07:00'
           acquired = '2026-09-09T13:00:00.0000000-07:00'
           heartbeat = (Get-Date).ToString('o') } |
            ConvertTo-Json | Out-File -FilePath $lockFile -Encoding utf8
        function Write-WdFixture($turnKey, $blocked) {
            @{ watchdog_pid = $PID; tick_at = (Get-Date).ToString('o'); poll_seconds = 300
               last_tick = 'nudge'; recovery_turn_key = $turnKey; recovery_ineffective = 180
               recovery_blocked = $blocked; recovery_blocked_kind = 'usage-limit'
               recovery_blocked_why = "You've hit your monthly spend limit"
               recovery_blocked_resets_at = '2026-09-12 01:00' } |
                ConvertTo-Json | Out-File -FilePath $wdFile -Encoding utf8
        }
        function Get-LoopJson {
            $env:GHOZTTY_LOOP_LOCK = $lockFile
            $env:GHOZTTY_WATCHDOG_STATE = $wdFile
            try { $out = & $node.Source $dash --loop 2>$null } finally {
                Remove-Item Env:GHOZTTY_LOOP_LOCK, Env:GHOZTTY_WATCHDOG_STATE -ErrorAction SilentlyContinue
            }
            try { return ($out -join "`n" | ConvertFrom-Json) } catch { return $null }
        }

        Write-WdFixture 'started=2026-09-09T13:00:00.0000000-07:00' $true
        $j = Get-LoopJson
        Assert 'F1 a blocked loop reaches the payload' `
            ($null -ne $j -and $null -ne $j.loop -and $null -ne $j.loop.blocked) `
            "loop=$($j.loop | ConvertTo-Json -Compress)"
        Assert 'F2 it carries the reason and when it clears, not just a flag' `
            ($null -ne $j.loop.blocked -and $j.loop.blocked.kind -eq 'usage-limit' -and
             $j.loop.blocked.why -match 'monthly spend limit' -and
             $j.loop.blocked.resetsAt -eq '2026-09-12 01:00') `
            "$($j.loop.blocked | ConvertTo-Json -Compress)"

        # The freshness rule: the same record, against a loop that has since
        # completed that turn.
        Write-WdFixture 'started=2026-09-08T09:00:00.0000000-07:00' $true
        $j = Get-LoopJson
        Assert 'F3 a block recorded against an older turn is history, not news' `
            ($null -ne $j -and $null -ne $j.loop -and $null -eq $j.loop.blocked) `
            "$($j.loop.blocked | ConvertTo-Json -Compress)"

        # And the plain negative control: the supervisor looked and found no
        # blocker.
        Write-WdFixture 'started=2026-09-09T13:00:00.0000000-07:00' $false
        $j = Get-LoopJson
        Assert 'F4 a loop the supervisor found unblocked reports nothing' `
            ($null -ne $j -and $null -ne $j.loop -and $null -eq $j.loop.blocked) `
            "$($j.loop.blocked | ConvertTo-Json -Compress)"

        # T2097: a blocker only the user can clear carries the remedy through,
        # so the bar can say what to do instead of promising it will lift.
        Write-WdFixture 'started=2026-09-09T13:00:00.0000000-07:00' $true
        $wd = Get-Content $wdFile -Raw | ConvertFrom-Json
        $wd.recovery_blocked_kind = 'login'
        $wd.recovery_blocked_why = 'Login expired - Please run /login'
        $wd | Add-Member -NotePropertyName recovery_needs_user -NotePropertyValue $true -Force
        $wd | Add-Member -NotePropertyName recovery_remedy -NotePropertyValue 'sign in again: type /login in the [go-loop] window' -Force
        $wd | ConvertTo-Json | Out-File -FilePath $wdFile -Encoding utf8
        $j = Get-LoopJson
        Assert 'F5 a login block reaches the payload as needing the user, with the remedy' `
            ($null -ne $j -and $null -ne $j.loop.blocked -and $j.loop.blocked.kind -eq 'login' -and
             $j.loop.blocked.needsUser -eq $true -and $j.loop.blocked.remedy -match '/login') `
            "$($j.loop.blocked | ConvertTo-Json -Compress)"
        # Negative control for F5: the quota record (F1's) does not need the user.
        Write-WdFixture 'started=2026-09-09T13:00:00.0000000-07:00' $true
        $j = Get-LoopJson
        Assert 'F6 a usage-limit block does not claim to need the user' `
            ($null -ne $j.loop.blocked -and $j.loop.blocked.needsUser -eq $false -and -not $j.loop.blocked.remedy) `
            "$($j.loop.blocked | ConvertTo-Json -Compress)"
        # And the page itself words the two differently.
        Assert 'F7 the block bar has a needs-you wording that names the remedy' `
            ($html -match 'B\.needsUser' -and $html -match 'Only you can clear this' -and $html -match 'B\.remedy')

        # T1298: alive is not turning. The 2026-09-03 shape - a live pid, a
        # marked window, a fresh heartbeat, and no turn finished for fourteen
        # hours - has to reach the payload as a stalled turn. Staged with a
        # fresh heartbeat on purpose: the liveness clocks all read fine, so only
        # turn_started can say it.
        function Write-LockFixture($turnStarted) {
            $o = @{ state = 'held'; pane_id = 'FIXTURE'; claude_pid = $PID; turn = 12
                    acquired = (Get-Date).AddDays(-1).ToString('o')
                    heartbeat = (Get-Date).ToString('o') }
            if ($turnStarted) { $o.turn_started = $turnStarted }
            $o | ConvertTo-Json | Out-File -FilePath $lockFile -Encoding utf8
        }
        Write-WdFixture 'none' $false
        Write-LockFixture ((Get-Date).AddHours(-14).ToString('o'))
        $j = Get-LoopJson
        $ageH = if ($j -and $null -ne $j.loop.turnAgeMs) { [double]$j.loop.turnAgeMs / 3600000 } else { -1 }
        Assert 'F8 a live loop whose turn started 14h ago reads as stalled, with its age' `
            ($null -ne $j -and $j.loop.running -eq $true -and $j.loop.turnStalled -eq $true -and
             $ageH -gt 13.9 -and $ageH -lt 14.1) `
            "running=$($j.loop.running) stalled=$($j.loop.turnStalled) ageH=$ageH"
        # Negative control: the same live loop one minute into its turn.
        Write-LockFixture ((Get-Date).AddMinutes(-1).ToString('o'))
        $j = Get-LoopJson
        Assert 'F9 a turn one minute old is not stalled' `
            ($null -ne $j -and $j.loop.turnStalled -eq $false -and $null -ne $j.loop.turnAgeMs -and
             [double]$j.loop.turnAgeMs -lt 300000) `
            "stalled=$($j.loop.turnStalled) ageMs=$($j.loop.turnAgeMs)"
        # A lock written before turn_started existed falls back to the
        # heartbeat (Get-TurnAgeMinutes' rule), not to the day-old acquire.
        Write-LockFixture $null
        $j = Get-LoopJson
        Assert 'F10 a lock without turn_started measures from the heartbeat' `
            ($null -ne $j -and $j.loop.turnStalled -eq $false -and $null -ne $j.loop.turnAgeMs -and
             [double]$j.loop.turnAgeMs -lt 300000) `
            "stalled=$($j.loop.turnStalled) ageMs=$($j.loop.turnAgeMs)"
        Assert 'F11 the loop card says "not turning" and hands over the postmortem command' `
            ($html -match 'L\.turnStalled' -and $html -match 'Alive, but not turning' -and
             $html -match 'go-loop-health\.ps1 -Postmortem' -and $html -match "'this turn '")

        # T2228: the same clock for the OTHER lanes. The board is served from
        # lane a, so a lane-b turn stalled for fourteen hours read "running,
        # turn 62" there. Three staged lane trees (GHOZTTY_LANE_ROOTS, lane a
        # first): a fresh live turn, a live turn 14h old, and a lock whose
        # owner is gone with an equally old turn - which must NOT read as
        # stalled, because a lane that is not running has no turn to measure.
        $laneFix = Join-Path $fix 'lanes'
        function Write-LaneLock([string]$name, [int]$ownerPid, [datetime]$turnStarted, [int]$turn) {
            $t = Join-Path (Join-Path $laneFix $name) 'temp'
            New-Item -ItemType Directory -Force -Path $t | Out-Null
            @{ state = 'held'; pane_id = "FIXTURE-$name"; claude_pid = $ownerPid; turn = $turn
               turn_started = $turnStarted.ToString('o')
               acquired = (Get-Date).AddDays(-1).ToString('o')
               heartbeat = (Get-Date).ToString('o') } |
                ConvertTo-Json | Out-File -FilePath (Join-Path $t 'go-loop.lock.json') -Encoding utf8
            return (Join-Path $laneFix $name)
        }
        # A pid that is not running: a process this script started and waited out.
        $gone = Start-Process -FilePath $env:ComSpec -ArgumentList '/c exit 0' -WindowStyle Hidden -PassThru
        $gone.WaitForExit()
        $rootA = Write-LaneLock 'ghoztty'   $PID      ((Get-Date).AddMinutes(-2)) 30
        $rootB = Write-LaneLock 'ghoztty-b' $PID      ((Get-Date).AddHours(-14))  62
        $rootC = Write-LaneLock 'ghoztty-c' $gone.Id  ((Get-Date).AddHours(-14))  5
        $env:GHOZTTY_LANE_ROOTS = ($rootA, $rootB, $rootC) -join ';'
        $env:GHOZTTY_LOOP_LEDGER = 'off'
        try { $out = & $node.Source $dash --loop 2>$null } finally {
            Remove-Item Env:GHOZTTY_LANE_ROOTS, Env:GHOZTTY_LOOP_LEDGER -ErrorAction SilentlyContinue
        }
        $j = $null; try { $j = ($out -join "`n" | ConvertFrom-Json) } catch { }
        $lanes = if ($j) { @($j.lanes | ForEach-Object { $_ }) } else { @() }
        $la = $lanes | Where-Object { $_.id -eq 'a' }
        $lb = $lanes | Where-Object { $_.id -eq 'b' }
        $lc = $lanes | Where-Object { $_.id -eq 'c' }
        Assert 'F12 three staged lane trees reach the payload as lanes a, b, c' `
            ((($lanes | ForEach-Object { $_.id }) -join ',') -eq 'a,b,c') `
            "lanes=$($j.lanes | ConvertTo-Json -Compress)"
        $bH = if ($lb -and $null -ne $lb.turnAgeMs) { [double]$lb.turnAgeMs / 3600000 } else { -1 }
        Assert 'F13 the other lane, alive with a 14h-old turn, reads as stalled with its age' `
            ($lb -and $lb.running -eq $true -and $lb.turnStalled -eq $true -and $lb.turn -eq 62 -and
             $bH -gt 13.9 -and $bH -lt 14.1) `
            "$($lb | ConvertTo-Json -Compress)"
        Assert 'F14 negative control: a lane two minutes into its turn is not stalled' `
            ($la -and $la.running -eq $true -and $la.turnStalled -eq $false -and $null -ne $la.turnAgeMs -and
             [double]$la.turnAgeMs -lt 600000) `
            "$($la | ConvertTo-Json -Compress)"
        Assert 'F15 a lane whose owner is gone has no turn clock, however old its lock' `
            ($lc -and $lc.running -eq $false -and $lc.turnStalled -eq $false -and $null -eq $lc.turnAgeMs) `
            "$($lc | ConvertTo-Json -Compress)"
        Assert 'F16 the lane rows word a stalled lane the way the loop card does' `
            ($html -match 'ln\.turnStalled' -and $html -match "'alive, but not turning'" -and
             $html -match 'no turn has finished in ')
    } finally {
        Remove-Item $fix -Recurse -Force -ErrorAction SilentlyContinue
    }
    # --- section G: the payload answers inside the poll interval (T1660) ----
    # The page polls /api/data every 5s and node is single-threaded with
    # execFileSync, so a build that costs longer than the interval queues the
    # next poll behind it and never catches up: on 2026-09-18 a seven-second
    # build was measured at the endpoint as 58s. The floor here is the poll
    # interval itself, read out of the page rather than duplicated, and the
    # budget is half of it - a payload that needs more than half the interval
    # is already on the path back to a growing queue.
    $pollMs = 5000
    $pm = [regex]::Match($html, 'POLL_MS\s*=\s*(\d+)')
    if ($pm.Success) { $pollMs = [int]$pm.Groups[1].Value }
    $budgetMs = [int]($pollMs / 2)

    # Section B already paid for the first build (the cold one, which walks the
    # git history). What the page lives on afterwards is this.
    #
    # Measured through Invoke-RestMethod, the way the 57.9s reading that filed
    # T1660 was taken. NOT through Get-Http: `Invoke-WebRequest
    # -UseBasicParsing` spends seconds of its OWN on a six-megabyte body under
    # PS 5.1, which would make this assertion a measurement of the client.
    $times = @()
    foreach ($i in 1..3) {
        $sw = [Diagnostics.Stopwatch]::StartNew()
        $ok = $true
        try { $null = Invoke-RestMethod "$Base/api/data" -TimeoutSec 120 } catch { $ok = $false }
        $sw.Stop()
        if (-not $ok) { $times = @(); break }
        $times += [int]$sw.ElapsedMilliseconds
    }
    $worst = if ($times.Count) { ($times | Measure-Object -Maximum).Maximum } else { -1 }
    Assert "G1 a warm /api/data answers inside ${budgetMs}ms (half the ${pollMs}ms poll)" `
        ($times.Count -eq 3 -and $worst -lt $budgetMs) "times = $($times -join ', ') ms"

    # --- the payload carries what the board draws, not the whole tracker (T1664)
    # On 2026-11-21 the poll was 13.7 MB: every task's progress log, plain
    # terms, goals, validation checklist and summary, and all 3530 timeline
    # events, re-parsed by the page every five seconds. G4 is the wire size a
    # browser actually downloads (it sends Accept-Encoding: gzip); G5/G6 are
    # the structural rules, so a field moving back into the payload goes red
    # here even while the gzip budget still has room.
    $wire = -1; $rawLen = -1
    try {
        $rq = [System.Net.HttpWebRequest]::Create("$Base/api/data")
        $rq.Headers.Add('Accept-Encoding', 'gzip')
        $rq.AutomaticDecompression = [System.Net.DecompressionMethods]::None
        $rq.Timeout = 120000
        $rs = $rq.GetResponse()
        $ms = New-Object System.IO.MemoryStream
        $rs.GetResponseStream().CopyTo($ms); $rs.Close()
        $wire = [int]$ms.Length
        $enc = [string]$rs.Headers['Content-Encoding']
    } catch { $enc = "error: $($_.Exception.Message)" }
    Assert 'G4 /api/data is gzipped for a client that asks, and under 1 MB on the wire' `
        ($enc -eq 'gzip' -and $wire -gt 0 -and $wire -lt 1MB) "encoding=$enc wire=$wire bytes"
    $full = $null
    try {
        $rq = [System.Net.HttpWebRequest]::Create("$Base/api/data")
        $rq.Timeout = 120000
        $rs = $rq.GetResponse()
        $sr = New-Object System.IO.StreamReader ($rs.GetResponseStream(), [System.Text.Encoding]::UTF8)
        $fullText = $sr.ReadToEnd(); $sr.Close(); $rs.Close()
        $rawLen = [System.Text.Encoding]::UTF8.GetByteCount($fullText)
        $full = $fullText | ConvertFrom-Json
    } catch {}
    Write-Host ("  info /api/data: {0:N0} bytes uncompressed, {1:N0} on the wire gzipped" -f $rawLen, $wire)
    $leak = @()
    if ($full) {
        foreach ($t in @($full.tasks)) {
            if ($null -ne $t.validation) { $leak += "$($t.id).validation" }
            if ($t.bucket -ne 'in_progress') {
                foreach ($k in 'plain', 'goals', 'progress', 'summary') {
                    if ($null -ne $t.$k) { $leak += "$($t.id).$k" }
                }
            }
        }
    }
    Assert 'G5 only in-progress tasks carry plain/goals/progress/summary, and none carries validation' `
        ($null -ne $full -and $leak.Count -eq 0) "leaked: $(($leak | Select-Object -First 8) -join ', ') ($($leak.Count) in all)"
    $win = if ($full) { @($full.activity).Count } else { -1 }
    $tot = if ($full) { [int]$full.activityTotal } else { -1 }
    Assert 'G6 the poll carries a window of the timeline and names the whole count' `
        ($win -gt 0 -and $win -le 120 -and $tot -ge $win) "window=$win total=$tot"
    if ($tot -gt $win -and $win -gt 0) {
        $pg = $null
        try { $pg = (Get-Http "$Base/api/activity?from=$win&n=5" 60).Body | ConvertFrom-Json } catch {}
        $pgItems = @(if ($pg) { $pg.items | ForEach-Object { $_ } })
        $winShas = @($full.activity | ForEach-Object { $_.sha })
        Assert 'G7 /api/activity pages past the window with events the window does not hold' `
            ($pgItems.Count -ge 1 -and $pg.total -eq $tot -and $winShas -notcontains $pgItems[0].sha) `
            "items=$($pgItems.Count) total=$($pg.total)"
        $old = $pgItems | Where-Object { $_.sha } | Select-Object -First 1
        if ($old) {
            $one = $null
            try { $one = (Get-Http "$Base/api/activity?sha=$($old.sha)" 60).Body | ConvertFrom-Json } catch {}
            $oneItems = @(if ($one) { $one.items | ForEach-Object { $_ } })
            Assert 'G8 /api/activity?sha= finds an event older than the window (the ?event= deep link)' `
                ($oneItems.Count -eq 1 -and $oneItems[0].sha -eq $old.sha) "sha=$($old.sha) got=$($oneItems.Count)"
        }
    }

    # ...and the speed must not come from serving a stale answer. A second
    # server, pointed at a fixture tracker, is asked for the payload, has a
    # task added under it, and is asked again immediately: the new task has to
    # be there. This is the check that would fail if the cache key stopped
    # noticing a task-file write.
    $fxDir = Join-Path $env:TEMP "dashboard-fixture-$PID"
    New-Item -ItemType Directory -Force -Path $fxDir | Out-Null
    $fxPort = Resolve-TestPort -Name 'fixture'
    $fxSrv = $null
    try {
        function Write-FxTask([string]$id, [string]$status) {
            $t = "---`nid: $id`ntitle: `"fixture $id`"`nstatus: `"$status`"`nseat: `"win`"`n---`n`n# $id`n"
            [System.IO.File]::WriteAllText((Join-Path $fxDir "$id.md"), $t)
        }
        Write-FxTask 'T9001' 'todo'
        Write-FxTask 'T9002' 'done'
        # Section H's open PR (T1182): ONE pull request, so the PS 5.1
        # one-element-array collapse is crossed on the way through node.
        $prBody = "## What it does`n`nThe banner fades when it collapses.`n`n## What to test`n`n- [ ] collapse a banner`n"
        $prFx = @(@{ number = 77; title = 'Banner fades'; url = 'https://github.com/dzearing/ghoztty/pull/77'; headRefName = 'feature/fade';
            createdAt = '2026-10-20T12:00:00Z'; updatedAt = (Get-Date).ToUniversalTime().ToString('o'); isDraft = $false; reviewDecision = 'REVIEW_REQUIRED';
            mergeable = 'MERGEABLE'; mergeStateStatus = 'BLOCKED'; body = $prBody; additions = 12; deletions = 1;
            statusCheckRollup = @(@{ __typename = 'CheckRun'; name = 'build-test'; status = 'COMPLETED'; conclusion = 'SUCCESS' });
            commits = @(@{ oid = 'abcdef0123456789abcdef0123456789abcdef01'; messageHeadline = 'banner: fade' });
            files = @(@{ path = 'src/apprt/win32/Banner.zig'; additions = 12; deletions = 1 }) })
        $prFile = Join-Path $fxDir 'prs.json'
        [System.IO.File]::WriteAllText($prFile, (ConvertTo-Json -InputObject $prFx -Depth 6))
        $env:GHOZTTY_TASK_DIR = $fxDir
        $env:GHOZTTY_PRS_JSON = $prFile
        $fxSrv = Start-Process -FilePath $node.Source -ArgumentList ('"' + $dash + '" --port ' + $fxPort) `
            -WorkingDirectory $Repo -WindowStyle Hidden -PassThru
        Remove-Item Env:GHOZTTY_TASK_DIR, Env:GHOZTTY_PRS_JSON -ErrorAction SilentlyContinue
        $fxBase = "http://127.0.0.1:$fxPort"
        $fxUp = $false
        foreach ($i in 1..60) {
            if ((Get-Http "$fxBase/" 5).Status -eq 200) { $fxUp = $true; break }
            Start-Sleep -Milliseconds 500
        }
        if (-not $fxUp) {
            Assert 'G2 the fixture server came up' $false 'never answered GET /'
        } else {
            $before = ((Get-Http "$fxBase/api/data" 120).Body | ConvertFrom-Json)
            Write-FxTask 'T9003' 'todo'
            $after = ((Get-Http "$fxBase/api/data" 120).Body | ConvertFrom-Json)
            Assert 'G2 a task written between two polls shows up in the next payload' `
                ($null -ne $before -and $null -ne $after -and
                 $before.tasks.Count -eq 2 -and $after.tasks.Count -eq 3) `
                "before=$($before.tasks.Count) after=$($after.tasks.Count)"
            # And the live half is never frozen by the cache: the stamp the
            # page shows as "updated Ns ago" has to move on every answer.
            Start-Sleep -Milliseconds 1100
            $again = ((Get-Http "$fxBase/api/data" 120).Body | ConvertFrom-Json)
            Assert 'G3 a cache-hit answer still carries a fresh generatedAt' `
                ($null -ne $again -and $again.generatedAt -gt $after.generatedAt) `
                "after=$($after.generatedAt) again=$($again.generatedAt)"

            # --- section H: /api/prs, the Reviews view's read (T1182) ---
            # The server spawns the real pr-health.ps1 -Detail against the
            # capture, so the parse, the spawn and the shaping are all live.
            $pr = $null
            $pRaw = (Get-Http "$fxBase/api/prs" 90).Body
            try { $pr = $pRaw | ConvertFrom-Json } catch {}
            # @() OUTSIDE the if: an if-expression unrolls its result, and a
            # one-element answer would come back as a bare object.
            $one = @(if ($pr) { $pr.prs | ForEach-Object { $_ } })
            Assert 'H1 /api/prs answers a verdict with the open PR' ($pr -and $pr.verdict -eq 'OK' -and $one.Count -eq 1 -and $one[0].number -eq 77) "body=$pRaw"
            if ($one.Count -eq 1) {
                Assert 'H2 the plain summary comes from the "What it does" section' ($one[0].summary -eq 'The banner fades when it collapses.') "summary=$($one[0].summary)"
                Assert 'H3 a single test step and a single commit arrive as LISTS' ($pRaw -match '"toTest":\["collapse a banner"\]' -and $pRaw -match '"commits":\[\{') "body=$pRaw"
                Assert 'H4 the band and the file counts ride along' ($one[0].band -eq 'HEALTHY' -and @($one[0].files).Count -eq 1 -and $one[0].additions -eq 12)
            }
            $sw = [Diagnostics.Stopwatch]::StartNew()
            $cached = (Get-Http "$fxBase/api/prs" 30).Body
            $sw.Stop()
            Assert 'H5 a second read is served from the cache, not a fresh spawn' ($cached -eq $pRaw -and $sw.ElapsedMilliseconds -lt 1500) ("{0}ms" -f $sw.ElapsedMilliseconds)
            $withBadge = ((Get-Http "$fxBase/api/data" 120).Body | ConvertFrom-Json)
            Assert 'H6 /api/data carries the open-PR count for the nav badge' ($withBadge -and $withBadge.reviews -and $withBadge.reviews.open -eq 1 -and $withBadge.reviews.needs -eq 0) "reviews=$($withBadge.reviews | ConvertTo-Json -Compress)"

            # --- G9: search still reaches a summary the poll no longer carries (T1664)
            $st = "---`nid: T9004`ntitle: `"fixture T9004`"`nstatus: `"todo`"`nseat: `"win`"`n---`n`n# T9004`n`n## Summary`n`nThe zebraquokka phrase lives only in this summary.`n"
            [System.IO.File]::WriteAllText((Join-Path $fxDir 'T9004.md'), $st)
            $srch = $null
            try { $srch = (Get-Http "$fxBase/api/search?q=ZebraQuokka" 60).Body | ConvertFrom-Json } catch {}
            $ids = @(if ($srch) { $srch.ids | ForEach-Object { $_ } })
            $polled = ((Get-Http "$fxBase/api/data" 120).Body | ConvertFrom-Json)
            $t4 = @(if ($polled) { $polled.tasks | Where-Object { $_.id -eq 'T9004' } })
            Assert 'G9 /api/search matches a summary-only phrase, case-insensitively, that /api/data does not ship' `
                ($ids.Count -eq 1 -and $ids[0] -eq 'T9004' -and $t4.Count -eq 1 -and $null -eq $t4[0].summary) `
                "ids=$($ids -join ',') polled=$($t4.Count)"
        }
    } finally {
        Remove-Item Env:GHOZTTY_TASK_DIR, Env:GHOZTTY_PRS_JSON -ErrorAction SilentlyContinue
        if ($fxSrv -and -not $fxSrv.HasExited) { Stop-Process -Id $fxSrv.Id -Force -ErrorAction SilentlyContinue }
        Remove-Item $fxDir -Recurse -Force -ErrorAction SilentlyContinue
    }
} catch {
    # An abort mid-suite (server died, JSON refused to parse where an Assert
    # did not guard it) must still end in the one verdict line, red - not in a
    # PowerShell error with no verdict and whatever exit code falls out.
    $script:fail++
    Write-Host "  FAIL suite aborted: $($_.Exception.Message)"
} finally {
    if ($srv -and -not $srv.HasExited) { Stop-Process -Id $srv.Id -Force -ErrorAction SilentlyContinue }
}

# --- section I: the launcher returns to a caller that captures it (T1701) ---
# scripts\task-dashboard.ps1 -NoPane, run the way a script or tool runs it:
# stdout/stderr captured through pipes. Before T1701 the detached node server
# inherited the write end of the caller's pipe, so the launcher exited but its
# output never reached EOF and the caller hung until its own timeout. The
# launcher runs from a FIXTURE checkout (a temp folder holding copies of the
# three dashboard files), so the temp\task-dashboard.log rotation it performs
# never touches this tree's real log. I3 is the teeth: the pre-T1701
# Start-Process line, put back into a second fixture, must still hang here.
function Invoke-LauncherCaptured([string]$launcher, [int]$port, [int]$eofSec) {
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = 'powershell.exe'
    $psi.Arguments = "-NoProfile -ExecutionPolicy Bypass -File `"$launcher`" -Port $port -NoPane"
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.CreateNoWindow = $true
    $p = [System.Diagnostics.Process]::Start($psi)
    $null = $p.Handle   # cache it before exit (ps-startprocess-exitcode trap)
    $o = $p.StandardOutput.ReadToEndAsync()
    $e = $p.StandardError.ReadToEndAsync()
    $exited = $p.WaitForExit(60000)
    $eof = $o.Wait($eofSec * 1000) -and $e.Wait(1000)
    if (-not $exited) { try { $p.Kill() } catch {} }
    return [pscustomobject]@{
        Exited = $exited
        Eof    = $eof
        Out    = $(if ($o.IsCompleted) { $o.Result.Trim() } else { '' })
    }
}
function Stop-FixtureServer([string]$root) {
    Get-CimInstance Win32_Process -Filter "Name='node.exe'" |
        Where-Object { $_.CommandLine -and $_.CommandLine -like "*$root*" } |
        ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
}
function New-LauncherFixture([string]$root, [string]$launcherText) {
    $s = Join-Path $root 'scripts'
    New-Item -ItemType Directory -Force $s | Out-Null
    Copy-Item $dash, $page -Destination $s
    [IO.File]::WriteAllText((Join-Path $s 'task-dashboard.ps1'), $launcherText)
    return (Join-Path $s 'task-dashboard.ps1')
}
$liveLauncher = Join-Path $Repo 'scripts\task-dashboard.ps1'
$liveText = [IO.File]::ReadAllText($liveLauncher)
$fixI = Join-Path $env:TEMP "t1701-launcher-$PID"
$fixOld = Join-Path $env:TEMP "t1701-launcher-old-$PID"
# Two DRAWN ports (T1991), and two different ones: the OS may hand the first
# back on the second draw, since nothing holds it in between.
$portI = Resolve-TestPort -Name 'launcher'
$portOld = $portI
foreach ($i in 1..8) {
    if ($portOld -ne $portI) { break }
    $portOld = Resolve-TestPort -Name 'launcher-old'
}
if ($portOld -eq $portI) {
    $script:skipped++
    Write-Host "  SKIP I the OS handed back the same port ($portI) eight times for the launcher fixtures"
} else {
    try {
        $fl = New-LauncherFixture $fixI $liveText
        $r = Invoke-LauncherCaptured $fl $portI 15
        Assert 'I1 the launcher exits and its captured output reaches EOF while the server keeps running' `
            ($r.Exited -and $r.Eof -and $r.Out -match 'serving') "exited=$($r.Exited) eof=$($r.Eof) out=$($r.Out)"
        $g = Get-Http "http://127.0.0.1:$portI/" 30
        $logI = Join-Path $fixI 'temp\task-dashboard.log'
        Assert 'I2 the server it left behind answers, and still writes its stdout log' `
            ($g.Status -eq 200 -and (Test-Path $logI) -and ((Get-Content $logI -Raw) -match "localhost:$portI")) `
            "status=$($g.Status) log=$(Test-Path $logI)"

        # Teeth: the pre-T1701 spawn, verbatim, in place of the fixed one.
        $oldSpawn = "    Start-Process -FilePath 'node' ``" + "`n" +
            "        -ArgumentList @(`$Script, '--port', `$Port) ``" + "`n" +
            "        -WorkingDirectory `$RepoRoot -WindowStyle Hidden ``" + "`n" +
            "        -RedirectStandardOutput `$outLog -RedirectStandardError `$errLog | Out-Null" + "`n"
        $oldText = [regex]::Replace($liveText,
            '(?ms)^    \$nodeExe = .*?-WindowStyle Hidden \| Out-Null\r?\n', { param($m) $oldSpawn })
        if ($oldText -eq $liveText) {
            Assert 'I3 the pre-T1701 spawn could be re-created for the teeth leg' $false 'the fixed spawn block was not found in the launcher'
        } else {
            $flOld = New-LauncherFixture $fixOld $oldText
            $rOld = Invoke-LauncherCaptured $flOld $portOld 8
            Assert 'I3 teeth: the pre-T1701 spawn still leaves the caller without EOF (so I1 can see the bug)' `
                ($rOld.Exited -and -not $rOld.Eof) "exited=$($rOld.Exited) eof=$($rOld.Eof)"
        }
    } finally {
        Stop-FixtureServer $fixI
        Stop-FixtureServer $fixOld
        Start-Sleep -Milliseconds 500
        Remove-Item $fixI, $fixOld -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# --- section J: the server picks up its own code changes (T2166) -----------
# Before T2166 the page reloaded itself when task-dashboard.js changed (the
# pageVersion() stamp), but the node process answering it was still the old
# one, so an endpoint the new page called 404'd until a manual -Stop. Here a
# fixture copy of the server runs with a short poll; editing that copy must
# hand the port to a new process running the NEW code (J2/J3), an edit that
# does not parse must leave the old one serving (J4 - the replacement would
# otherwise be nothing at all), and the next good save must still land (J5).
# J0 runs the watcher's branch table (--selftest R1-R8) for the logic the
# timing here cannot reach. J1 is the control: the fixture is serving.
function Get-ServerId([int]$port) {
    $r = Get-Http "http://127.0.0.1:$port/api/server" 5
    if ($r.Status -ne 200) { return $null }
    try { return ($r.Body | ConvertFrom-Json) } catch { return $null }
}
function Wait-ServerId([int]$port, [scriptblock]$until, [int]$sec) {
    $deadline = (Get-Date).AddSeconds($sec)
    while ((Get-Date) -lt $deadline) {
        $id = Get-ServerId $port
        if ($id -and (& $until $id)) { return $id }
        Start-Sleep -Milliseconds 250
    }
    return (Get-ServerId $port)
}
# The selftest's R5/R6 legs log to stderr on purpose; under Stop, PS 5.1 turns
# a native stderr line into a terminating error, so lower it for this call.
$eapJ = $ErrorActionPreference
$ErrorActionPreference = 'Continue'
try {
    $selfOut = (& node $dash --selftest 2>&1 | ForEach-Object { $_.ToString() }) -join "`n"
} finally { $ErrorActionPreference = $eapJ }
$rPass = ([regex]::Matches($selfOut, '(?m)^\s+PASS R\d')).Count
$rFail = ([regex]::Matches($selfOut, '(?m)^\s+FAIL R\d')).Count
Assert 'J0 the code-reload branch table passes (--selftest R1-R8)' ($rPass -ge 8 -and $rFail -eq 0) "pass=$rPass fail=$rFail"

$fixJ = Join-Path $env:TEMP "t2166-reload-$PID"
$portJ = Resolve-TestPort -Name 'reload'
$fjs = Join-Path $fixJ 'scripts\task-dashboard.js'
try {
    New-Item -ItemType Directory -Force (Join-Path $fixJ 'scripts') | Out-Null
    Copy-Item $dash, $page -Destination (Join-Path $fixJ 'scripts')
    $env:GHOZTTY_DASHBOARD_CODE_POLL_MS = '300'
    try {
        # stderr: n/a - this starts node (the dashboard server), not ghoztty.
        $srvJ = Start-Process -FilePath $node.Source -ArgumentList @("`"$fjs`"", '--port', $portJ) `
            -WorkingDirectory $fixJ -WindowStyle Hidden -PassThru
    } finally {
        Remove-Item Env:\GHOZTTY_DASHBOARD_CODE_POLL_MS -ErrorAction SilentlyContinue
    }
    $id1 = Wait-ServerId $portJ { param($x) $true } 20
    Assert 'J1 the fixture server answers /api/server with its pid and code stamp' `
        ($id1 -and $id1.pid -eq $srvJ.Id -and $id1.code) "id=$($id1 | ConvertTo-Json -Compress)"
    if ($id1) {
        # A real behaviour change, not just a touch: the new code answers a
        # route the old one 404s - the T1182 shape this task was filed on.
        $orig = [IO.File]::ReadAllText($fjs)
        $marker = "      if (url === '/api/server') {"
        $newText = $orig.Replace($marker,
            "      if (url === '/api/t2166') { return send(res, 200, 'text/plain', 'new-code'); }`n" + $marker)
        $before = Get-Http "http://127.0.0.1:$portJ/api/t2166" 5
        [IO.File]::WriteAllText($fjs, $newText)
        $id2 = Wait-ServerId $portJ { param($x) $x.pid -ne $id1.pid } 20
        Assert 'J2 an edit to the server file hands the port to a new process' `
            ($before.Status -eq 404 -and $id2 -and $id2.pid -ne $id1.pid -and $id2.code -eq $id2.onDisk) `
            "before=$($before.Status) id2=$($id2 | ConvertTo-Json -Compress)"
        $after = Get-Http "http://127.0.0.1:$portJ/api/t2166" 5
        Assert 'J3 the new process serves the NEW code (a route the old one 404d)' `
            ($after.Status -eq 200 -and $after.Body -eq 'new-code') "status=$($after.Status) body=$($after.Body)"

        # J4: a save that does not parse. Wait well past settle + check.
        [IO.File]::WriteAllText($fjs, $newText + "`n}}} not javascript (((`n")
        Start-Sleep -Seconds 4
        $id3 = Get-ServerId $portJ
        Assert 'J4 an edit that does not parse leaves the old server serving' `
            ($id3 -and $id3.pid -eq $id2.pid -and $id3.code -ne $id3.onDisk) "id3=$($id3 | ConvertTo-Json -Compress)"

        [IO.File]::WriteAllText($fjs, $newText + "`n// fixed (T2166 J5)`n")
        $id4 = Wait-ServerId $portJ { param($x) $x.pid -ne $id2.pid } 20
        Assert 'J5 the next save that parses is picked up' `
            ($id4 -and $id4.pid -ne $id2.pid -and $id4.code -eq $id4.onDisk) "id4=$($id4 | ConvertTo-Json -Compress)"
    }
} catch {
    # An unwind here must end red, not skip J's remaining legs and still
    # reach a green verdict (body-complete-audit D1).
    $script:fail++
    Write-Host "  FAIL J section aborted: $($_.Exception.Message)"
} finally {
    Stop-FixtureServer $fixJ
    Start-Sleep -Milliseconds 500
    Remove-Item $fixJ -Recurse -Force -ErrorAction SilentlyContinue
}

# --- section K: the history stays warm with no page open (T4515) ------------
# Before T4515 the git walk only ever ran behind a request, so three days with
# no page open left 159 tracker commits for the next poll: 19s on node's one
# thread, every request hung, and the user read it as "the status page does
# not load". A fixture checkout (its own git repo, one task file) gets 200
# tracker commits through fast-import while its server runs with nobody
# asking; the first request after that must answer in under 2s (K2). K3 is
# the teeth: the same 200 commits under a server with the warm timer off
# (GHOZTTY_DASHBOARD_WARM_MS=0) must still be slow, or K2 measured nothing.
function New-WarmFixture([string]$root) {
    # git writes advisories to stderr; under Stop, PS 5.1 makes them fatal.
    $ErrorActionPreference = 'Continue'
    $taskDir = Join-Path $root 'docs\design\windows-parity-tasks'
    New-Item -ItemType Directory -Force (Join-Path $root 'scripts'), $taskDir | Out-Null
    Copy-Item $dash, $page -Destination (Join-Path $root 'scripts')
    [IO.File]::WriteAllText((Join-Path $taskDir 'T1.md'), "---`nid: T1`ntitle: `"warm`"`nstatus: `"todo`"`n---`n")
    & git -C $root init -q 2>&1 | Out-Null
    & git -C $root config core.autocrlf false 2>&1 | Out-Null
    & git -C $root -c user.email=t4515@example.com -c user.name=T4515 add -A 2>&1 | Out-Null
    & git -C $root -c user.email=t4515@example.com -c user.name=T4515 commit -q -m base 2>&1 | Out-Null
}
# 200 commits, each moving T1's status, in one fast-import (seconds, not the
# minutes 200 `git commit` calls cost here).
function Add-TrackerCommits([string]$root, [int]$count) {
    $ErrorActionPreference = 'Continue'
    $branch = (& git -C $root rev-parse --abbrev-ref HEAD).Trim()
    $sb = New-Object System.Text.StringBuilder
    $ts = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
    for ($i = 1; $i -le $count; $i++) {
        $st = @('todo', 'in-progress', 'done')[$i % 3]
        $body = "---`nid: T1`ntitle: `"warm`"`nstatus: `"$st`"`n---`n"
        $msg = "move $i"
        [void]$sb.Append("commit refs/heads/$branch`n")
        [void]$sb.Append("committer T4515 <t4515@example.com> $($ts + $i) +0000`n")
        [void]$sb.Append("data $($msg.Length)`n$msg`n")
        if ($i -eq 1) { [void]$sb.Append("from refs/heads/$branch^0`n") }
        [void]$sb.Append("M 100644 inline docs/design/windows-parity-tasks/T1.md`n")
        [void]$sb.Append("data $([Text.Encoding]::UTF8.GetByteCount($body))`n$body`n")
    }
    $streamFile = Join-Path $root 'fast-import.txt'
    [IO.File]::WriteAllText($streamFile, $sb.ToString(), (New-Object Text.UTF8Encoding $false))
    cmd /c "git -C `"$root`" fast-import --quiet < `"$streamFile`"" 2>&1 | Out-Null
    Remove-Item $streamFile -ErrorAction SilentlyContinue
    & git -C $root reset -q --hard 2>&1 | Out-Null
    return [int](& git -C $root rev-list --count HEAD)
}
# Start a fixture server, take its first (cold) answer, land the commits, wait
# a few warm periods, then time the next request.
function Measure-AfterCommits([string]$root, [string]$port, [string]$warmMs) {
    $env:GHOZTTY_DASHBOARD_WARM_MS = $warmMs
    try {
        # stderr: n/a - this starts node (the dashboard server), not ghoztty.
        [void](Start-Process -FilePath $node.Source -ArgumentList @("`"$(Join-Path $root 'scripts\task-dashboard.js')`"", '--port', $port) `
            -WorkingDirectory $root -WindowStyle Hidden -PassThru)
    } finally { Remove-Item Env:\GHOZTTY_DASHBOARD_WARM_MS -ErrorAction SilentlyContinue }
    $first = Get-Http "http://127.0.0.1:$port/api/data" 60
    $commits = Add-TrackerCommits $root 200
    # Long enough for the warm timer (1s here) to have walked all 200 - the
    # walk itself is the ~10s a cold request would pay - with margin.
    # settle: no request may be made meanwhile - asking would itself trigger the walk being measured
    Start-Sleep -Seconds 25
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $after = Get-Http "http://127.0.0.1:$port/api/data" 120
    $sw.Stop()
    return [pscustomobject]@{ First = $first.Status; Commits = $commits; Status = $after.Status; Ms = $sw.ElapsedMilliseconds }
}
$fixKw = Join-Path $env:TEMP "t4515-warm-$PID"
$fixKc = Join-Path $env:TEMP "t4515-cold-$PID"
try {
    New-WarmFixture $fixKw
    New-WarmFixture $fixKc
    $warm = Measure-AfterCommits $fixKw (Resolve-TestPort -Name 'warm') '1000'
    Assert 'K1 the warm fixture server answered its first request, and the 200 tracker commits landed' `
        ($warm.First -eq 200 -and $warm.Commits -ge 201) "first=$($warm.First) commits=$($warm.Commits)"
    Assert 'K2 with the warm timer on, the first request after 200 tracker commits answers in under 2s' `
        ($warm.Status -eq 200 -and $warm.Ms -lt 2000) "status=$($warm.Status) ms=$($warm.Ms)"
    Stop-FixtureServer $fixKw
    $cold = Measure-AfterCommits $fixKc (Resolve-TestPort -Name 'cold') '0'
    Assert 'K3 negative control: with the warm timer off, the same request pays the walk (>= 2s)' `
        ($cold.Status -eq 200 -and $cold.Commits -ge 201 -and $cold.Ms -ge 2000) "status=$($cold.Status) commits=$($cold.Commits) ms=$($cold.Ms)"
} catch {
    $script:fail++
    Write-Host "  FAIL K section aborted: $($_.Exception.Message)"
} finally {
    Stop-FixtureServer $fixKw
    Stop-FixtureServer $fixKc
    # settle: let the killed node processes release the fixture folders before they are removed
    Start-Sleep -Milliseconds 500
    Remove-Item $fixKw, $fixKc -Recurse -Force -ErrorAction SilentlyContinue
}

# --- stamp (T783) -----------------------------------------------------------
# A clean green run records the covered files so scripts\guard-due.ps1 can
# answer "has anyone run this harness against the code as it now stands?".
# Red or skipped runs leave the stamp alone - red must stay due.
Complete-TestBody  # T1039: before the stamp, which is a child process reading this run's state
if ($script:fail -eq 0) {
    if ($script:skipped -gt 0) {
        "  stamp NOT updated: $($script:skipped) section(s) skipped, so this run did not cover the whole harness"
    } else {
        & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $Repo 'scripts\guard-due.ps1') `
            update -Guard task-dashboard -Repo $Repo 2>&1 | ForEach-Object { "  $_" }
    }
}

Write-TestVerdict -Label 'T505 TASK DASHBOARD' -Pass $script:pass -Fail $script:fail -Skipped $script:skipped
