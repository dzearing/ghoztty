# T4106 acceptance - the loop's crash intake: scripts\crash-intake.ps1 reads
# the crash collector's issues and files or updates one parity task per issue.
#
#   powershell -NoProfile -File test\win32\crash-intake.ps1
#
# Non-interactive. Launches no Ghoztty and touches no user state.
#
# isolation: none - no ghoztty binary is run and no CLI verb is invoked; the
# only executables this script starts are powershell (the subject, and the
# parity-tasks.ps1 it drives against a FIXTURE tracker via -TaskDir), git
# (read-only tag lookups in a fixture repo), and in section I `go build` plus
# the relay it builds into the sandbox, run on a free loopback port with
# throwaway keys and its own STATE_DIR. Otherwise the collector is canned JSON
# or a loopback fake; the token store is a private -StateDir. (T680 meta-check
# reads this marker.)
#
# WHY IT EXISTS
#
# An intake that files twice turns one crash into two cards nobody merges; an
# intake that never says "regressed" lets a crash we claimed to fix come back
# unseen; and an intake whose skip looks like a quiet day hides that nothing is
# being read at all. Each of those is a section here.
#
# A - first run: one P0 card per Windows issue, carrying the issue key, the
#     top frames, counts and releases; a Mac-only issue is not filed; the map
#     records issue -> task.
# B - second run on the same answers: nothing filed, nothing noted.
# C - a grown count notes the open card; still no duplicate.
# D - a lost map still dedupes on the key written into the card.
# E - regression: a CLOSED card whose commit is in win-v1.57.21 and whose
#     issue now has events on ghoztty-windows@1.57.22 is reopened at P0; a
#     closed card whose fix is in no release is only noted.
# F - check: no token is a named SKIP (exit 0), configured and never run is
#     DUE (exit 3), just run is NOT DUE (exit 0); set-token stores the token
#     with DPAPI (not plaintext) and check then reads it.
# G - the HTTP path: a loopback fake Sentry answers the three calls, the
#     Bearer token is sent, and the outcome matches the canned run; an
#     unreachable collector is UNKNOWN, exit 1, with nothing filed.
# H - wiring: claim reaches the check, go.md's step 0 names it.
# I - the relay source (T4143): the real relay, built from relay/ and run on
#     loopback, holds two reports of one crash and one of another; the intake
#     reads them with the SECRET read key (a wrong key and the public ingest
#     key are UNKNOWN), files exactly two cards, links the latest dump, files
#     nothing on a re-run and updates the count on a new report; check SKIPs
#     without the key and set-token -Source relay stores it under DPAPI.
param(
    [string]$Repo
)

$ErrorActionPreference = 'Continue'
if (-not $Repo) { $Repo = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent }

. (Join-Path $PSScriptRoot 'lib\TestScore.ps1')

$script:failures = 0
$script:passes = 0
$script:skips = 0
function Assert($name, $cond, $detail = '') {
    if ($cond) { Write-Host "  PASS $name"; $script:passes++ }
    else { Write-Host "  FAIL $name $detail" -ForegroundColor Red; $script:failures++ }
}
function Say($m) { Write-Host $m }

$Subject = Join-Path $Repo 'scripts\crash-intake.ps1'
$Utf8 = New-Object System.Text.UTF8Encoding($false)

$sandbox = Join-Path $env:TEMP ("crash-intake-" + [guid]::NewGuid().ToString('N').Substring(0, 8))
New-Item -ItemType Directory -Path $sandbox -Force | Out-Null
$tasks = Join-Path $sandbox 'tasks'
$state = Join-Path $sandbox 'state'
$map = Join-Path $sandbox 'map.json'
$fixRepo = Join-Path $sandbox 'repo'
New-Item -ItemType Directory -Path $tasks, $state, $fixRepo -Force | Out-Null

# Nothing from the real environment may configure the subject.
foreach ($v in 'SENTRY_AUTH_TOKEN', 'GHOZTTY_SENTRY_ORG', 'GHOZTTY_SENTRY_PROJECT', 'GHOZTTY_SENTRY_URL', 'GHOZTTY_LOOP_LEDGER', 'GHOZTTY_CRASH_RELAY_URL', 'GHOZTTY_CRASH_RELAY_PROJECT', 'GHOZTTY_CRASH_READ_KEY') {
    Remove-Item "Env:$v" -ErrorAction SilentlyContinue
}

function Write-Text([string]$Path, [string]$Text) { [System.IO.File]::WriteAllText($Path, $Text, $Utf8) }
function Read-Text([string]$Path) { [System.IO.File]::ReadAllText($Path, $Utf8) }

function Invoke-Subject {
    param([string[]]$SubjectArgs, [string]$Stdin)
    $ErrorActionPreference = 'Continue'
    $all = @($SubjectArgs) + @('-TaskDir', $tasks, '-MapPath', $map, '-StateDir', $state, '-Repo', $fixRepo)
    if ($Stdin) { $out = @($Stdin | & powershell -NoProfile -ExecutionPolicy Bypass -File $Subject @all 2>&1 | ForEach-Object { $_.ToString() }) }
    else { $out = @(& powershell -NoProfile -ExecutionPolicy Bypass -File $Subject @all 2>&1 | ForEach-Object { $_.ToString() }) }
    return [pscustomobject]@{ Code = $LASTEXITCODE; Text = ($out -join "`n"); Lines = $out }
}

function Get-Cards { @(Get-ChildItem -LiteralPath $tasks -Filter 'T*.md' | Sort-Object { [int]($_.BaseName.Substring(1)) }) }
function Find-CardFor([string]$Key) {
    foreach ($f in Get-Cards) { if ((Read-Text $f.FullName) -match [regex]::Escape("crash-issue: $Key")) { return $f } }
    return $null
}

# --- the canned collector ----------------------------------------------------
# Shapes as Sentry's API returns them (trimmed to the fields the reader uses).
function New-Issue([string]$Id, [string]$Title, [int]$Count, [string]$LastSeen) {
    return [ordered]@{
        id = $Id; shortId = "GHOZTTY-WIN-$Id"; title = $Title; culprit = 'ghoztty.exe!renderer.OpenGL.present'
        count = [string]$Count; userCount = 2; firstSeen = '2026-12-01T10:00:00Z'; lastSeen = $LastSeen
        status = 'unresolved'; substatus = 'ongoing'; permalink = "https://sentry.example/issues/$Id/"
        firstRelease = @{ version = 'ghoztty-windows@1.57.20' }
    }
}
function New-Event([string[]]$Fns) {
    # Sentry orders frames outermost first; the crashing frame is LAST.
    $frames = @()
    foreach ($fn in $Fns) { $frames += [ordered]@{ function = $fn; package = 'C:\Program Files\Ghoztty\ghoztty.exe'; filename = 'src/renderer/OpenGL.zig'; lineNo = 812; inApp = $true } }
    return @{ release = @{ version = 'ghoztty-windows@1.57.20' }; entries = @(@{ type = 'exception'; data = @{ values = @(@{ type = 'EXCEPTION_ACCESS_VIOLATION_READ'; stacktrace = @{ frames = $frames } }) } }) }
}
function New-Tags([hashtable]$Rel) {
    $vals = @(); foreach ($k in $Rel.Keys) { $vals += [ordered]@{ value = $k; count = $Rel[$k]; lastSeen = '2026-12-05T09:00:00Z' } }
    return @{ key = 'release'; topValues = $vals }
}
function Write-Canned([string]$Path, $Issues, [hashtable]$Events, [hashtable]$Tags) {
    Write-Text $Path (([ordered]@{ issues = @($Issues); latestEvents = $Events; releaseTags = $Tags }) | ConvertTo-Json -Depth 12)
}

$canned1 = Join-Path $sandbox 'canned1.json'
Write-Canned $canned1 @(
    (New-Issue '101' 'EXCEPTION_ACCESS_VIOLATION_READ: Fatal Error' 5 '2026-12-05T09:00:00Z'),
    (New-Issue '102' 'panic: index out of bounds' 2 '2026-12-04T22:00:00Z'),
    (New-Issue '103' 'macOS SIGSEGV in AppDelegate' 7 '2026-12-05T08:00:00Z')
) @{
    '101' = (New-Event @('main', 'renderer.Thread.drawFrame', 'renderer.OpenGL.present'))
    '102' = (New-Event @('main', 'terminal.Screen.resize'))
    '103' = (New-Event @('main'))
} @{
    '101' = (New-Tags @{ 'ghoztty-windows@1.57.20' = 5 })
    '102' = (New-Tags @{ 'ghoztty-windows@1.57.19' = 2 })
    '103' = (New-Tags @{ 'ghoztty-macos@1.57.2' = 7 })
}

# --- a fixture repo whose win-v tags say which release carries which commit ----
function Invoke-Git([string[]]$GitArgs) {
    $ErrorActionPreference = 'SilentlyContinue'
    $o = @(& git -C $fixRepo -c user.email=t@example.invalid -c user.name=t -c commit.gpgsign=false @GitArgs 2>$null)
    return (@($o) -join "`n").Trim()
}
Invoke-Git @('init', '-q') | Out-Null
Write-Text (Join-Path $fixRepo 'a.txt') 'a'
Invoke-Git @('add', 'a.txt') | Out-Null; Invoke-Git @('commit', '-q', '-m', 'base') | Out-Null
Invoke-Git @('tag', 'win-v1.57.20') | Out-Null
Write-Text (Join-Path $fixRepo 'a.txt') 'fix'
Invoke-Git @('commit', '-q', '-am', 'the fix') | Out-Null
$fixSha = Invoke-Git @('rev-parse', 'HEAD')
Invoke-Git @('tag', 'win-v1.57.21') | Out-Null
Write-Text (Join-Path $fixRepo 'a.txt') 'unreleased'
Invoke-Git @('commit', '-q', '-am', 'a fix nobody has shipped') | Out-Null
$unshippedSha = Invoke-Git @('rev-parse', 'HEAD')

# A healthy neighbour, so the fixture tracker is never empty.
Write-Text (Join-Path $tasks 'T10.md') "---`nid: T10`ntitle: `"neighbour`"`norder: null`ndeps: []`nstatus: `"todo`"`ncommits: []`nseat: `"win`"`npriority: `"P2`"`ntags: [`"infra`"]`n---`n`n# T10 - neighbour`n`n## Summary`n`nA neighbour.`n"

try {
    if (-not (Test-Path $Subject)) { throw 'scripts\crash-intake.ps1 missing' }

    # =====================================================================
    Say ''
    Say 'A - first run: one card per Windows issue'
    # =====================================================================
    $r = Invoke-Subject @('run', '-FromFile', $canned1, '-Now', '2026-12-05T10:00:00Z')
    Assert 'A0 run exits 0 with a DONE verdict' ($r.Code -eq 0 -and $r.Lines[-1] -match '^CRASH INTAKE DONE: 3 issue\(s\) - filed 2,') "code=$($r.Code) text=$($r.Text)"
    $c101 = Find-CardFor 'sentry:101'; $c102 = Find-CardFor 'sentry:102'
    Assert 'A1 each Windows issue got its own card' ($c101 -and $c102 -and $c101.Name -ne $c102.Name) "cards=$((Get-Cards | ForEach-Object Name) -join ',')"
    Assert 'A2 the Mac-only issue was not filed, and is counted as such' (-not (Find-CardFor 'sentry:103') -and $r.Lines[-1] -match '1 not Windows') "last=$($r.Lines[-1])"
    if ($c101) {
        $t = Read-Text $c101.FullName
        Assert 'A3 the card is a P0 fix from a user, seat win' ($t -match '(?m)^priority: "P0"' -and $t -match '(?m)^tags: \["fix"\]' -and $t -match '(?m)^user-report: true' -and $t -match '(?m)^seat: "win"')
        Assert 'A4 the title names the crash and the short id' ($t -match '(?m)^title: "Crash: EXCEPTION_ACCESS_VIOLATION_READ: Fatal Error \(GHOZTTY-WIN-101\)"') ($t -split "`n" | Select-String '^title')
        Assert 'A5 the frames are innermost first, module and line named' ($t -match '(?s)```\s*renderer\.OpenGL\.present \(ghoztty\.exe\) src/renderer/OpenGL\.zig:812\s*renderer\.Thread\.drawFrame')
        Assert 'A6 counts, releases and the link are on the card' ($t -match '5 from 2 user' -and $t -match 'ghoztty-windows@1\.57\.20 \(5\)' -and $t -match '\]\(https://sentry\.example/issues/101/\)')
        Assert 'A7 the Summary is written (no scaffold) and validation criteria are concrete' ($t -match 'Filed by crash intake \(T4106\) from collector issue sentry:101' -and $t -notmatch 'TODO: the observable checks')
    }
    $m = Get-Content -LiteralPath $map -Raw | ConvertFrom-Json
    Assert 'A8 the map records issue -> task with the count' ($m.issues.'sentry:101'.task -eq $c101.BaseName -and [int]$m.issues.'sentry:101'.count -eq 5 -and -not $m.issues.'sentry:103') ($m | ConvertTo-Json -Depth 5 -Compress)
    $v = & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $Repo 'scripts\parity-tasks.ps1') validate -TaskDir $tasks -NoPushCheck -NoCiCheck -NoGuardDue 2>&1 | ForEach-Object { $_.ToString() }
    Assert 'A9 the filed cards carry no SCAFFOLD SUMMARY' (-not (($v -join "`n") -match 'SCAFFOLD SUMMARY.*T(?!10)\d+')) (($v | Select-String 'SCAFFOLD') -join ' | ')

    # =====================================================================
    Say ''
    Say 'B - second run on the same answers updates nothing'
    # =====================================================================
    $before = @(Get-Cards).Count
    $snap101 = Read-Text $c101.FullName
    $r = Invoke-Subject @('run', '-FromFile', $canned1, '-Now', '2026-12-05T11:00:00Z')
    Assert 'B1 nothing filed, nothing noted' (@(Get-Cards).Count -eq $before -and $r.Lines[-1] -match 'filed 0, updated 0, reopened 0, noted 0, unchanged 2') "last=$($r.Lines[-1])"
    Assert 'B2 the card is byte for byte untouched' ((Read-Text $c101.FullName) -eq $snap101)

    # =====================================================================
    Say ''
    Say 'C - a grown count notes the open card'
    # =====================================================================
    $canned2 = Join-Path $sandbox 'canned2.json'
    Write-Canned $canned2 @((New-Issue '101' 'EXCEPTION_ACCESS_VIOLATION_READ: Fatal Error' 9 '2026-12-05T11:30:00Z')) @{ '101' = (New-Event @('main')) } @{ '101' = (New-Tags @{ 'ghoztty-windows@1.57.20' = 9 }) }
    $r = Invoke-Subject @('run', '-FromFile', $canned2, '-Now', '2026-12-05T12:00:00Z')
    $t = Read-Text $c101.FullName
    Assert 'C1 UPDATED 5 -> 9, no new card' ($r.Text -match "UPDATED $($c101.BaseName) sentry:101: 5 -> 9 events" -and @(Get-Cards).Count -eq $before) "text=$($r.Text)"
    Assert 'C2 the progress log carries the new count' ($t -match 'crash-intake: sentry:101 now 9 events \(2 users, was 5\)')

    # =====================================================================
    Say ''
    Say 'D - a lost map still dedupes on the card key'
    # =====================================================================
    Remove-Item -LiteralPath $map -Force
    $r = Invoke-Subject @('run', '-FromFile', $canned1, '-Now', '2026-12-05T13:00:00Z')
    Assert 'D1 no duplicate card when the map is gone' (@(Get-Cards).Count -eq $before -and $r.Lines[-1] -match 'filed 0') "last=$($r.Lines[-1])"
    $m = Get-Content -LiteralPath $map -Raw | ConvertFrom-Json
    Assert 'D2 the map is rebuilt from the cards' ($m.issues.'sentry:101'.task -eq $c101.BaseName -and $m.issues.'sentry:102'.task -eq $c102.BaseName)

    # =====================================================================
    Say ''
    Say 'E - regression: recurrence on a release carrying the fix reopens at P0'
    # =====================================================================
    # Close both cards by hand: 101 fixed by a commit win-v1.57.21 carries,
    # 102 by one no release carries yet.
    foreach ($pair in @(@($c101, $fixSha), @($c102, $unshippedSha))) {
        $p = $pair[0].FullName
        $txt = (Read-Text $p) -replace '(?m)^status: ".*"$', 'status: "done"' -replace '(?m)^commits: \[\]$', ('commits: ["{0}"]' -f $pair[1])
        Write-Text $p $txt
    }
    $canned3 = Join-Path $sandbox 'canned3.json'
    Write-Canned $canned3 @(
        (New-Issue '101' 'EXCEPTION_ACCESS_VIOLATION_READ: Fatal Error' 12 '2026-12-06T08:00:00Z'),
        (New-Issue '102' 'panic: index out of bounds' 4 '2026-12-06T08:00:00Z')
    ) @{ '101' = (New-Event @('main')); '102' = (New-Event @('main')) } @{
        '101' = (New-Tags @{ 'ghoztty-windows@1.57.20' = 9; 'ghoztty-windows@1.57.22' = 3 })
        '102' = (New-Tags @{ 'ghoztty-windows@1.57.19' = 2; 'ghoztty-windows@1.57.22' = 2 })
    }
    $r = Invoke-Subject @('run', '-FromFile', $canned3, '-Now', '2026-12-06T09:00:00Z')
    $t1 = Read-Text $c101.FullName; $t2 = Read-Text $c102.FullName
    Assert 'E1 the card whose fix shipped in 1.57.21 is REOPENED on a 1.57.22 event' ($r.Text -match "REOPENED $($c101.BaseName) at P0: sentry:101 recurred on ghoztty-windows@1\.57\.22 \(fixed in win-v1\.57\.21\)") "text=$($r.Text)"
    Assert 'E2 it is todo again, at P0, with the reason journaled' ($t1 -match '(?m)^status: "todo"' -and $t1 -match '(?m)^priority: "P0"' -and $t1 -match 'status: done -> todo' -and $t1 -match 'recurred on ghoztty-windows@1\.57\.22')
    Assert 'E3 the card whose fix is in no release is only NOTED, still done' ($r.Text -match "NOTED $($c102.BaseName) \(closed; the fix is not in a release yet\)" -and $t2 -match '(?m)^status: "done"') "text=$($r.Text)"
    $r = Invoke-Subject @('run', '-FromFile', $canned3, '-Now', '2026-12-06T10:00:00Z')
    Assert 'E4 the next run does not reopen or note again' ($r.Lines[-1] -match 'filed 0, updated 0, reopened 0, noted 0, unchanged 2') "last=$($r.Lines[-1])"

    # =====================================================================
    Say ''
    Say 'F - check: skip, due, not due; the token store'
    # =====================================================================
    $freshState = Join-Path $sandbox 'state-f'
    $ErrorActionPreference = 'SilentlyContinue'
    function Invoke-Check([string]$Now, [string]$St = $freshState) {
        $o = @(& powershell -NoProfile -ExecutionPolicy Bypass -File $Subject check -StateDir $St -Now $Now 2>&1 | ForEach-Object { $_.ToString() })
        return [pscustomobject]@{ Code = $LASTEXITCODE; Text = ($o -join "`n") }
    }
    $r = Invoke-Check '2026-12-05T10:00:00Z'
    Assert 'F1 nothing configured: CRASH INTAKE SKIP names what is missing, exit 0' ($r.Code -eq 0 -and $r.Text -match '^CRASH INTAKE SKIP: no crash collector to read - no token .*no org .*no project' -and $r.Text -match 'T4143') "code=$($r.Code) text=$($r.Text)"
    $env:GHOZTTY_SENTRY_ORG = 'acme'; $env:GHOZTTY_SENTRY_PROJECT = 'ghoztty-win'
    $secret = 'sntrys_fixture_' + [guid]::NewGuid().ToString('N')
    $o = @($secret | & powershell -NoProfile -ExecutionPolicy Bypass -File $Subject set-token -StateDir $freshState 2>&1 | ForEach-Object { $_.ToString() })
    $tokFile = Join-Path $freshState 'sentry-token.dpapi'
    Assert 'F2 set-token stores the token, and not as plaintext' ((Test-Path $tokFile) -and -not ([System.IO.File]::ReadAllText($tokFile, [Text.Encoding]::Default) -match [regex]::Escape($secret)) -and -not (($o -join ' ') -match [regex]::Escape($secret))) ($o -join ' ')
    $r = Invoke-Check '2026-12-05T10:00:00Z'
    Assert 'F3 configured, never run: CRASH INTAKE DUE, exit 3' ($r.Code -eq 3 -and $r.Text -match '^CRASH INTAKE DUE: never run on this box \(acme/ghoztty-win\)') "code=$($r.Code) text=$($r.Text)"
    Write-Text (Join-Path $freshState 'state.json') '{"lastAttempt":"2026-12-05T09:40:00Z","lastResult":"filed 0, updated 0"}'
    $r = Invoke-Check '2026-12-05T10:00:00Z'
    Assert 'F4 run 20m ago: CRASH INTAKE NOT DUE, due in 40m, exit 0' ($r.Code -eq 0 -and $r.Text -match '^CRASH INTAKE NOT DUE: last run 20m ago, due in 40m') "code=$($r.Code) text=$($r.Text)"
    $r = Invoke-Check '2026-12-05T10:41:00Z'
    Assert 'F5 an hour on: DUE again' ($r.Code -eq 3 -and $r.Text -match '^CRASH INTAKE DUE: last run 1h01m ago') "code=$($r.Code) text=$($r.Text)"
    $r = @(& powershell -NoProfile -ExecutionPolicy Bypass -File $Subject set-token -StateDir $freshState 2>&1 | ForEach-Object { $_.ToString() })
    Assert 'F6 set-token with nothing on stdin is refused' ($LASTEXITCODE -eq 1 -and ($r -join ' ') -match 'CRASH INTAKE REFUSED') ($r -join ' ')
    $ErrorActionPreference = 'Continue'

    # =====================================================================
    Say ''
    Say 'G - the HTTP path against a loopback fake Sentry'
    # =====================================================================
    $listener = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Loopback, 0)
    $listener.Start()
    $port = $listener.LocalEndpoint.Port
    $canned = Get-Content -LiteralPath $canned1 -Raw | ConvertFrom-Json
    $routes = @{}
    $routes['/api/0/projects/acme/ghoztty-win/issues/'] = ($canned.issues | ConvertTo-Json -Depth 12 -Compress)
    foreach ($id in '101', '102', '103') {
        $routes["/api/0/issues/$id/events/latest/"] = ($canned.latestEvents.$id | ConvertTo-Json -Depth 12 -Compress)
        $routes["/api/0/issues/$id/tags/release/"] = ($canned.releaseTags.$id | ConvertTo-Json -Depth 12 -Compress)
    }
    $log = [System.Collections.ArrayList]::Synchronized([System.Collections.ArrayList]::new())
    $rs = [runspacefactory]::CreateRunspace(); $rs.Open()
    $ps = [powershell]::Create(); $ps.Runspace = $rs
    [void]$ps.AddScript({
        param($listener, $routes, $log)
        while ($true) {
            try { $c = $listener.AcceptTcpClient() } catch { break }
            try {
                $s = $c.GetStream(); $rd = New-Object System.IO.StreamReader($s)
                $req = $rd.ReadLine(); $auth = ''
                while (($h = $rd.ReadLine())) { if ($h -match '^Authorization:\s*(.*)$') { $auth = $Matches[1] } }
                $path = ($req -split ' ')[1]; $bare = ($path -split '\?')[0]
                [void]$log.Add("$path|$auth")
                $body = if ($routes.ContainsKey($bare)) { $routes[$bare] } else { $null }
                $code = if ($body) { '200 OK' } else { '404 Not Found' }
                if (-not $body) { $body = '{"detail":"not found"}' }
                $bytes = [Text.Encoding]::UTF8.GetBytes($body)
                $head = [Text.Encoding]::ASCII.GetBytes("HTTP/1.1 $code`r`nContent-Type: application/json`r`nContent-Length: $($bytes.Length)`r`nConnection: close`r`n`r`n")
                $s.Write($head, 0, $head.Length); $s.Write($bytes, 0, $bytes.Length); $s.Flush()
            } catch { } finally { $c.Close() }
        }
    }).AddArgument($listener).AddArgument($routes).AddArgument($log)
    $handle = $ps.BeginInvoke()
    try {
        $tasksG = Join-Path $sandbox 'tasks-g'; New-Item -ItemType Directory -Path $tasksG -Force | Out-Null
        Copy-Item (Join-Path $tasks 'T10.md') $tasksG
        $env:GHOZTTY_SENTRY_URL = "http://127.0.0.1:$port"
        $ErrorActionPreference = 'SilentlyContinue'
        $o = @(& powershell -NoProfile -ExecutionPolicy Bypass -File $Subject run -TaskDir $tasksG -MapPath (Join-Path $sandbox 'map-g.json') -StateDir $freshState -Repo $fixRepo -Now '2026-12-05T12:00:00Z' 2>&1 | ForEach-Object { $_.ToString() })
        $code = $LASTEXITCODE
        $ErrorActionPreference = 'Continue'
        $calls = @($log)
        Assert 'G1 over HTTP: DONE, the same 2 filed and 1 not Windows as the canned run' ($code -eq 0 -and $o[-1] -match '^CRASH INTAKE DONE: 3 issue\(s\) - filed 2,.*1 not Windows') "code=$code out=$($o -join ' | ')"
        Assert 'G2 the issues list was asked for unresolved issues' (@($calls | Where-Object { $_ -match '^/api/0/projects/acme/ghoztty-win/issues/\?query=is%3Aunresolved' }).Count -eq 1) ($calls -join ' ; ')
        Assert 'G3 every call carried the stored token as a Bearer header' ($calls.Count -eq 7 -and @($calls | Where-Object { $_ -notmatch ([regex]::Escape("|Bearer $secret") + '$') }).Count -eq 0) "calls=$($calls.Count)"
        $gCards = @(Get-ChildItem -LiteralPath $tasksG -Filter 'T*.md' | Where-Object { (Read-Text $_.FullName) -match 'crash-issue: sentry:10[12]' })
        Assert 'G4 the two cards landed in the tracker' ($gCards.Count -eq 2)
    }
    finally {
        $listener.Stop(); [void]$ps.EndInvoke($handle); $ps.Dispose(); $rs.Close()
    }
    # Unreachable: the port is now closed.
    $tasksU = Join-Path $sandbox 'tasks-u'; New-Item -ItemType Directory -Path $tasksU -Force | Out-Null
    Copy-Item (Join-Path $tasks 'T10.md') $tasksU
    $mapU = Join-Path $sandbox 'map-u.json'
    $ErrorActionPreference = 'SilentlyContinue'
    $o = @(& powershell -NoProfile -ExecutionPolicy Bypass -File $Subject run -TaskDir $tasksU -MapPath $mapU -StateDir $freshState -Repo $fixRepo -TimeoutSec 5 2>&1 | ForEach-Object { $_.ToString() })
    $code = $LASTEXITCODE
    $ErrorActionPreference = 'Continue'
    Assert 'G5 an unreachable collector is CRASH INTAKE UNKNOWN, exit 1, never a quiet done' ($code -eq 1 -and $o[-1] -match '^CRASH INTAKE UNKNOWN: the collector could not be read') "code=$code out=$($o -join ' | ')"
    Assert 'G6 nothing filed and no map written' (@(Get-ChildItem -LiteralPath $tasksU -Filter 'T*.md').Count -eq 1 -and -not (Test-Path $mapU))
    $st = Get-Content -LiteralPath (Join-Path $freshState 'state.json') -Raw | ConvertFrom-Json
    Assert 'G7 the failed attempt is remembered with its reason (check shows it)' ($st.lastResult -match '^UNKNOWN: ')
    foreach ($v in 'GHOZTTY_SENTRY_ORG', 'GHOZTTY_SENTRY_PROJECT', 'GHOZTTY_SENTRY_URL') { Remove-Item "Env:$v" -ErrorAction SilentlyContinue }

    # =====================================================================
    Say ''
    Say 'I - the relay source (T4143): a real loopback relay, built from relay/'
    # =====================================================================
    $go = Get-Command go -ErrorAction SilentlyContinue
    if (-not $go) {
        Write-Host '  SKIP I: go is not installed, so the relay cannot be built' -ForegroundColor Yellow; $script:skips++
    }
    else {
        $relayExe = Join-Path $sandbox 'crash-relay.exe'
        Push-Location (Join-Path $Repo 'relay')
        $ErrorActionPreference = 'SilentlyContinue'
        $bo = @(& go build -o $relayExe . 2>&1 | ForEach-Object { $_.ToString() })
        $ErrorActionPreference = 'Continue'
        Pop-Location
        Assert 'I0 the relay builds' (Test-Path $relayExe) ($bo -join ' | ')
        $probe = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Loopback, 0); $probe.Start()
        $rport = $probe.LocalEndpoint.Port; $probe.Stop()
        $ingestKey = [guid]::NewGuid().ToString('N')
        $readKey = 'read-' + [guid]::NewGuid().ToString('N')
        $relayEnv = @{
            LISTEN_ADDR = "127.0.0.1:$rport"; METRICS_ADDR = '127.0.0.1:0'; STATE_DIR = (Join-Path $sandbox 'relay-state')
            DEV_AUTH = 'true'; DEV_CLIENT_TOKEN = [guid]::NewGuid().ToString('N'); DEV_EMAIL = 'dev@example.invalid'
            CRASH_INGEST_KEY = $ingestKey; CRASH_READ_KEY = $readKey; RATELIMIT_CRASH_PER_MIN = '1000'
        }
        $saved = @{}
        foreach ($k in $relayEnv.Keys) { $saved[$k] = [Environment]::GetEnvironmentVariable($k); [Environment]::SetEnvironmentVariable($k, $relayEnv[$k]) }
        $relay = $null
        try {
            $relay = Start-Process -FilePath $relayExe -PassThru -WindowStyle Hidden `
                -RedirectStandardError (Join-Path $sandbox 'relay.err') -RedirectStandardOutput (Join-Path $sandbox 'relay.out')
        }
        finally { foreach ($k in $relayEnv.Keys) { [Environment]::SetEnvironmentVariable($k, $saved[$k]) } }
        $base = "http://127.0.0.1:$rport"
        try {
            Add-Type -AssemblyName System.Net.Http
            $http = [System.Net.Http.HttpClient]::new()
            $up = $false
            for ($i = 0; $i -lt 100 -and -not $up; $i++) {
                try { $null = $http.GetAsync("$base/healthz").Result; $up = $true } catch { Start-Sleep -Milliseconds 100 }
            }
            Assert 'I1 the relay is listening' $up
            # Three reports shaped like src/crash/upload.zig's: two of one crash
            # (same code, same module+offset), one of another.
            function Send-Report([string]$Release, [string]$Report, [string]$Dump) {
                $mp = [System.Net.Http.MultipartFormDataContent]::new()
                $mp.Add([System.Net.Http.StringContent]::new($Release), 'sentry[release]')
                $mp.Add([System.Net.Http.StringContent]::new('ReleaseFast'), 'sentry[tags][build_mode]')
                $mp.Add([System.Net.Http.ByteArrayContent]::new([Text.Encoding]::ASCII.GetBytes($Dump)), 'upload_file_minidump', 'x.dmp')
                $mp.Add([System.Net.Http.ByteArrayContent]::new([Text.Encoding]::ASCII.GetBytes($Report)), 'report', 'x.txt')
                $resp = $http.PostAsync("$base/api/1/minidump/?sentry_key=$ingestKey", $mp).Result
                return [int]$resp.StatusCode
            }
            $av = "kind=crash`r`nbuild=1.57.30`r`nmode=ReleaseFast`r`ncode=0xC0000005 (EXCEPTION_ACCESS_VIOLATION)`r`nmodule=ghoztty.exe+0x1A2B3C`r`naccess=read 0x0`r`n"
            $so = "kind=crash`r`nbuild=1.57.30`r`nmode=ReleaseFast`r`ncode=0xC00000FD (EXCEPTION_STACK_OVERFLOW)`r`nmodule=ntdll.dll+0x9F00`r`n"
            $codes = @(
                (Send-Report 'ghoztty-windows@1.57.30' $av 'MDMP-one'),
                (Send-Report 'ghoztty-windows@1.57.30' $av 'MDMP-two'),
                (Send-Report 'ghoztty-windows@1.57.30' $so 'MDMP-three')
            )
            Assert 'I2 the relay stored all three reports' (@($codes | Where-Object { $_ -ne 200 }).Count -eq 0) ($codes -join ',')

            $tasksI = Join-Path $sandbox 'tasks-i'; New-Item -ItemType Directory -Path $tasksI -Force | Out-Null
            Copy-Item (Join-Path $tasks 'T10.md') $tasksI
            $mapI = Join-Path $sandbox 'map-i.json'; $stateI = Join-Path $sandbox 'state-i'
            function Invoke-RelayRun([string]$Key, [string]$Now) {
                $env:GHOZTTY_CRASH_RELAY_URL = $base; $env:GHOZTTY_CRASH_READ_KEY = $Key
                $ErrorActionPreference = 'SilentlyContinue'
                $o = @(& powershell -NoProfile -ExecutionPolicy Bypass -File $Subject run -TaskDir $tasksI -MapPath $mapI -StateDir $stateI -Repo $fixRepo -Now $Now -TimeoutSec 10 2>&1 | ForEach-Object { $_.ToString() })
                $c = $LASTEXITCODE
                $ErrorActionPreference = 'Continue'
                Remove-Item Env:GHOZTTY_CRASH_RELAY_URL, Env:GHOZTTY_CRASH_READ_KEY -ErrorAction SilentlyContinue
                return [pscustomobject]@{ Code = $c; Lines = $o; Text = ($o -join ' | ') }
            }
            $r = Invoke-RelayRun 'not-the-key' '2026-12-07T10:00:00Z'
            Assert 'I3 a wrong read key is CRASH INTAKE UNKNOWN, exit 1, nothing filed' ($r.Code -eq 1 -and $r.Lines[-1] -match '^CRASH INTAKE UNKNOWN' -and @(Get-ChildItem -LiteralPath $tasksI -Filter 'T*.md').Count -eq 1) "code=$($r.Code) $($r.Text)"
            $r = Invoke-RelayRun $ingestKey '2026-12-07T10:00:00Z'
            Assert 'I4 the public INGEST key cannot read the reports' ($r.Code -eq 1 -and $r.Lines[-1] -match '^CRASH INTAKE UNKNOWN') "code=$($r.Code) $($r.Text)"
            $r = Invoke-RelayRun $readKey '2026-12-07T10:00:00Z'
            Assert 'I5 three reports are two issues: exactly two cards filed' ($r.Code -eq 0 -and $r.Lines[-1] -match '^CRASH INTAKE DONE: 2 issue\(s\) - filed 2,') "code=$($r.Code) $($r.Text)"
            $iCards = @(Get-ChildItem -LiteralPath $tasksI -Filter 'T*.md' | Where-Object { (Read-Text $_.FullName) -match 'crash-issue: relay:[0-9a-f]{12}' })
            Assert 'I6 both cards carry a relay: key' ($iCards.Count -eq 2) "cards=$($iCards.Count)"
            $avCard = @($iCards | Where-Object { (Read-Text $_.FullName) -match 'EXCEPTION_ACCESS_VIOLATION' })[0]
            if ($avCard) {
                $t = Read-Text $avCard.FullName
                Assert 'I7 the twice-reported crash counts 2 events, users unknown, on its release' ($t -match '\*\*Events:\*\* 2 from users unknown' -and $t -match 'ghoztty-windows@1\.57\.30 \(2\)') (($t -split "`n" | Select-String 'Events|Releases') -join ' | ')
                Assert 'I8 the title names the exception and the faulting module+offset' ($t -match '(?m)^title: "Crash: EXCEPTION_ACCESS_VIOLATION \(0xC0000005\) at ghoztty\.exe\+0x1A2B3C"') (($t -split "`n" | Select-String '^title') -join '')
                Assert 'I9 the card quotes the latest report''s crash fields' ($t -match '(?s)```\s*kind=crash\s*code=0xC0000005 \(EXCEPTION_ACCESS_VIOLATION\)\s*module=ghoztty\.exe\+0x1A2B3C\s*access=read 0x0')
                $link = ([regex]::Match($t, '\]\((http://127\.0\.0\.1:\d+/api/1/crash-reports/[0-9a-f]{32}/minidump\.dmp)\)')).Groups[1].Value
                $dump = $null
                if ($link) {
                    $req = [System.Net.Http.HttpRequestMessage]::new([System.Net.Http.HttpMethod]::Get, $link)
                    $req.Headers.Authorization = [System.Net.Http.Headers.AuthenticationHeaderValue]::new('Bearer', $readKey)
                    $resp = $http.SendAsync($req).Result
                    if ($resp.IsSuccessStatusCode) { $dump = $resp.Content.ReadAsStringAsync().Result }
                }
                Assert 'I10 the card links the LATEST dump, and the read key fetches it' ($dump -eq 'MDMP-two') "link=$link dump=$dump"
            }
            else { Assert 'I7 an access-violation card exists' $false }
            $r = Invoke-RelayRun $readKey '2026-12-07T11:00:00Z'
            Assert 'I11 a second run files nothing' ($r.Code -eq 0 -and $r.Lines[-1] -match 'filed 0, updated 0, reopened 0, noted 0, unchanged 2') "$($r.Text)"
            [void](Send-Report 'ghoztty-windows@1.57.30' $so 'MDMP-four')
            $r = Invoke-RelayRun $readKey '2026-12-07T12:00:00Z'
            Assert 'I12 a third report of the second crash UPDATES its card 1 -> 2' ($r.Code -eq 0 -and $r.Text -match 'UPDATED T\d+ relay:[0-9a-f]{12}: 1 -> 2 events' -and $r.Lines[-1] -match 'filed 0, updated 1') "$($r.Text)"

            # check: relay configured but no key is a SKIP that says how to add
            # one; set-token -Source relay stores it (DPAPI) and check is DUE.
            $stateC = Join-Path $sandbox 'state-ic'
            $env:GHOZTTY_CRASH_RELAY_URL = $base
            $ErrorActionPreference = 'SilentlyContinue'
            $o = @(& powershell -NoProfile -ExecutionPolicy Bypass -File $Subject check -StateDir $stateC 2>&1 | ForEach-Object { $_.ToString() }); $c = $LASTEXITCODE
            Assert 'I13 relay without a read key: SKIP naming the relay key, exit 0' ($c -eq 0 -and ($o -join ' ') -match '^CRASH INTAKE SKIP: .*no relay read key.*set-token -Source relay') ($o -join ' ')
            $o = @($readKey | & powershell -NoProfile -ExecutionPolicy Bypass -File $Subject set-token -Source relay -StateDir $stateC 2>&1 | ForEach-Object { $_.ToString() })
            $kf = Join-Path $stateC 'relay-read-key.dpapi'
            Assert 'I14 set-token -Source relay stores the key, not as plaintext' ((Test-Path $kf) -and -not ([System.IO.File]::ReadAllText($kf, [Text.Encoding]::Default) -match [regex]::Escape($readKey)) -and -not (Test-Path (Join-Path $stateC 'sentry-token.dpapi'))) ($o -join ' ')
            $o = @(& powershell -NoProfile -ExecutionPolicy Bypass -File $Subject check -StateDir $stateC 2>&1 | ForEach-Object { $_.ToString() }); $c = $LASTEXITCODE
            Assert 'I15 with the stored key: CRASH INTAKE DUE, exit 3' ($c -eq 3 -and ($o -join ' ') -match '^CRASH INTAKE DUE: never run on this box') "code=$c $($o -join ' ')"
            $ErrorActionPreference = 'Continue'
            Remove-Item Env:GHOZTTY_CRASH_RELAY_URL -ErrorAction SilentlyContinue
            $http.Dispose()
        }
        finally {
            if ($relay -and -not $relay.HasExited) { Stop-Process -Id $relay.Id -Force -ErrorAction SilentlyContinue; $relay.WaitForExit(5000) | Out-Null }
        }
    }

    # =====================================================================
    Say ''
    Say 'H - wiring'
    # =====================================================================
    $exec = Read-Text (Join-Path $Repo 'scripts\go-loop-exec.ps1')
    Assert 'H1 claim asks crash-intake.ps1 check' ($exec -match "'crash-intake\.ps1'" -and $exec -match '\$crashScript check')
    $go = Read-Text (Join-Path $Repo 'go.md')
    Assert 'H2 go.md step 0 tells the turn what CRASH INTAKE DUE means' ($go -match 'CRASH INTAKE DUE' -and $go -match 'scripts\\crash-intake\.ps1 run')
}
catch {
    Write-Host "  FAIL harness crashed: $($_.Exception.Message)" -ForegroundColor Red
    Write-Host "    at $($_.InvocationInfo.ScriptLineNumber): $($_.InvocationInfo.Line.Trim())"
    $script:failures++
}
finally {
    if (Test-Path -LiteralPath $sandbox) { Remove-Item -LiteralPath $sandbox -Recurse -Force -ErrorAction SilentlyContinue }
}

Complete-TestBody
if ($script:failures -eq 0 -and $script:skips -eq 0) {
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $Repo 'scripts\guard-due.ps1') `
        update -Guard crash-intake -Repo $Repo 2>&1 | ForEach-Object { "  $_" }
}

Say ''
Write-TestVerdict -Pass $script:passes -Fail $script:failures -Skipped $script:skips -Label 'CRASH-INTAKE'
