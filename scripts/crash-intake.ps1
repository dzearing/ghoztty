<#
.SYNOPSIS
  Crash intake (T4106): read the crash collector's issues and file or update
  one parity task per crash issue.

.DESCRIPTION
  Crash reports leave the machine since T4090 (`+crash-report --send`) and go
  up on their own after a crash since T4103. What arrives at the collector is
  grouped there into ISSUES - one per distinct crash. This script is the loop's
  reading of that list:

    - an issue with no task gets one: a P0 `fix` card carrying the issue key
      (`crash-issue: sentry:<id>`), the top frames of its latest event, its
      event and user counts, first/last seen, the releases it hit and a link;
    - an issue whose task is open gets a progress note when its count grew;
    - an issue whose task is CLOSED and that recurs on a release carrying the
      fix (a win-v tag that contains one of the card's commits) is a
      regression: the task is reopened at P0, with the release named;
    - an issue whose fix is not in any release yet only gets a note - users
      on the old build still hitting it is expected, not a regression.

  The issue -> task map is committed (docs/design/windows-parity-crash-intake.json)
  so a second run, on either lane, updates instead of duplicating; the card
  text carries the key too, so a lost map still dedupes.

  THE SOURCE. The reader speaks the Sentry web API
  (`/api/0/projects/<org>/<project>/issues/`, `/api/0/issues/<id>/events/latest/`,
  `/api/0/issues/<id>/tags/release/`). Today's collector is the relay
  (T4107), which stores reports and has no read API, so until a Sentry
  project exists every check is a named SKIP; `-FromFile` reads the same
  three answers from a JSON file (the harness's canned responses).

  CREDENTIALS. Never in the repo. The token comes from SENTRY_AUTH_TOKEN, else
  from a DPAPI (CurrentUser) file written by `set-token` (the token piped on
  stdin, never on argv). Org/project/url from GHOZTTY_SENTRY_ORG /
  GHOZTTY_SENTRY_PROJECT / GHOZTTY_SENTRY_URL (the same names the release's
  symbol upload reads, T4105), else from config.json beside the token. A
  missing piece is a named skip, exit 0.

.EXAMPLE
  scripts\crash-intake.ps1 check          # claim runs this: DUE / NOT DUE / SKIP
  scripts\crash-intake.ps1 run            # file/update the cards, then commit them
  scripts\crash-intake.ps1 run -DryRun    # say what it would do, write nothing
  Get-Content tok.txt | scripts\crash-intake.ps1 set-token

  Exit codes: check 0 nothing owed (not due / skip), 3 DUE.
              run 0 done or skipped, 1 the collector could not be read
              (CRASH INTAKE UNKNOWN - nothing filed, nothing changed).
#>
[CmdletBinding()]
param(
    [Parameter(Position = 0)]
    [ValidateSet('check', 'run', 'set-token', 'status')]
    [string]$Command = 'check',

    # Canned collector answers: {"issues": [...], "latestEvents": {"<id>": {...}},
    # "releaseTags": {"<id>": {...}}} - exactly what the three API calls return.
    [string]$FromFile,

    # Passed through to parity-tasks.ps1 (a fixture tracker in the harness).
    [string]$TaskDir,
    # The committed issue -> task map.
    [string]$MapPath,
    # Box-local state: last attempt, token, config. Not committed.
    [string]$StateDir,
    # Repo root (for git tag lookups and the default paths).
    [string]$Repo,

    [int]$IntervalMinutes = 60,
    # Most new cards one run files; the rest are named DEFERRED and filed next run.
    [int]$MaxNew = 10,
    # ISO time standing in for now (tests).
    [string]$Now,
    [int]$TimeoutSec = 30,
    [switch]$DryRun
)

$ErrorActionPreference = 'Stop'
if (-not $Repo) { $Repo = Split-Path -Parent $PSScriptRoot }
if (-not $MapPath) { $MapPath = Join-Path $Repo 'docs\design\windows-parity-crash-intake.json' }
if (-not $StateDir) {
    $base = if ($env:LOCALAPPDATA) { $env:LOCALAPPDATA } else { $env:TEMP }
    $StateDir = Join-Path $base 'ghoztty\crash-intake'
}
$TasksScript = Join-Path $PSScriptRoot 'parity-tasks.ps1'
$NowTime = if ($Now) { [datetime]::Parse($Now, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::AdjustToUniversal -bor [Globalization.DateTimeStyles]::AssumeUniversal) } else { [datetime]::UtcNow }
$Utf8 = New-Object System.Text.UTF8Encoding($false)
$ReleasePrefix = 'ghoztty-windows@'

# ---------------------------------------------------------------------------
# box-local state
# ---------------------------------------------------------------------------
function Get-StatePath { Join-Path $StateDir 'state.json' }
function Get-TokenPath { Join-Path $StateDir 'sentry-token.dpapi' }

function Read-JsonFile([string]$Path) {
    if (-not (Test-Path -LiteralPath $Path)) { return $null }
    try { return ([System.IO.File]::ReadAllText($Path, $Utf8) | ConvertFrom-Json) } catch { return $null }
}
function Write-JsonFile([string]$Path, $Object) {
    $dir = Split-Path -Parent $Path
    if ($dir -and -not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
    $tmp = "$Path.tmp-$PID"
    [System.IO.File]::WriteAllText($tmp, (($Object | ConvertTo-Json -Depth 8) + "`n"), $Utf8)
    # PS 5.1 hands $null to a .NET string as "", which File.Replace refuses.
    Move-Item -LiteralPath $tmp -Destination $Path -Force
}

function Read-Token {
    if ($env:SENTRY_AUTH_TOKEN) { return @{ Token = $env:SENTRY_AUTH_TOKEN.Trim(); From = 'SENTRY_AUTH_TOKEN' } }
    $p = Get-TokenPath
    if (-not (Test-Path -LiteralPath $p)) { return $null }
    try {
        Add-Type -AssemblyName System.Security
        $plain = [System.Security.Cryptography.ProtectedData]::Unprotect(
            [System.IO.File]::ReadAllBytes($p), $null, [System.Security.Cryptography.DataProtectionScope]::CurrentUser)
        return @{ Token = $Utf8.GetString($plain).Trim(); From = 'DPAPI store' }
    }
    catch { return @{ Token = $null; From = "DPAPI store unreadable ($($_.Exception.Message))" } }
}

function Get-CollectorConfig {
    $cfg = Read-JsonFile (Join-Path $StateDir 'config.json')
    $pick = {
        param($envName, $prop, $default)
        $v = [Environment]::GetEnvironmentVariable($envName)
        if ($v) { return $v.Trim() }
        if ($cfg -and $cfg.PSObject.Properties[$prop] -and $cfg.$prop) { return ([string]$cfg.$prop).Trim() }
        return $default
    }
    $c = [ordered]@{
        Url     = (& $pick 'GHOZTTY_SENTRY_URL' 'url' 'https://sentry.io').TrimEnd('/')
        Org     = & $pick 'GHOZTTY_SENTRY_ORG' 'org' ''
        Project = & $pick 'GHOZTTY_SENTRY_PROJECT' 'project' ''
        Token   = $null
        Missing = @()
    }
    $tok = Read-Token
    if ($tok -and $tok.Token) { $c.Token = $tok.Token }
    elseif ($tok) { $c.Missing += $tok.From }
    else { $c.Missing += 'no token (SENTRY_AUTH_TOKEN, or `crash-intake.ps1 set-token`)' }
    if (-not $c.Org) { $c.Missing += 'no org (GHOZTTY_SENTRY_ORG)' }
    if (-not $c.Project) { $c.Missing += 'no project (GHOZTTY_SENTRY_PROJECT)' }
    return [pscustomobject]$c
}

function Format-Ago([timespan]$t) {
    if ($t.TotalMinutes -lt 1) { return 'just now' }
    if ($t.TotalHours -lt 1) { return ('{0}m ago' -f [int][math]::Floor($t.TotalMinutes)) }
    if ($t.TotalDays -lt 1) { return ('{0}h{1:00}m ago' -f [int][math]::Floor($t.TotalHours), $t.Minutes) }
    return ('{0}d ago' -f [int][math]::Floor($t.TotalDays))
}

# ---------------------------------------------------------------------------
# reading the collector
# ---------------------------------------------------------------------------
function Invoke-SentryGet([pscustomobject]$Cfg, [string]$PathAndQuery) {
    $uri = $Cfg.Url + $PathAndQuery
    $headers = @{ Authorization = "Bearer $($Cfg.Token)"; Accept = 'application/json' }
    $resp = Invoke-WebRequest -Uri $uri -Headers $headers -UseBasicParsing -TimeoutSec $TimeoutSec -Method Get
    # Invoke-WebRequest decodes as ISO-8859-1 without a charset; read the bytes.
    $text = $Utf8.GetString($resp.RawContentStream.ToArray())
    return ($text | ConvertFrom-Json)
}

# Returns @{ Issues = [raw]; Events = @{id=raw}; Tags = @{id=raw} } or throws.
function Read-Collector([pscustomobject]$Cfg) {
    if ($FromFile) {
        $doc = [System.IO.File]::ReadAllText($FromFile, $Utf8) | ConvertFrom-Json
        $events = @{}; $tags = @{}
        if ($doc.latestEvents) { foreach ($p in $doc.latestEvents.PSObject.Properties) { $events[$p.Name] = $p.Value } }
        if ($doc.releaseTags) { foreach ($p in $doc.releaseTags.PSObject.Properties) { $tags[$p.Name] = $p.Value } }
        return @{ Issues = @($doc.issues | ForEach-Object { $_ }); Events = $events; Tags = $tags }
    }
    $org = [uri]::EscapeDataString($Cfg.Org); $proj = [uri]::EscapeDataString($Cfg.Project)
    $q = [uri]::EscapeDataString('is:unresolved')
    $issues = @(Invoke-SentryGet $Cfg "/api/0/projects/$org/$proj/issues/?query=$q&statsPeriod=14d&limit=100" | ForEach-Object { $_ })
    $events = @{}; $tags = @{}
    foreach ($i in $issues) {
        $id = [string]$i.id
        $tags[$id] = Invoke-SentryGet $Cfg "/api/0/issues/$([uri]::EscapeDataString($id))/tags/release/"
        $events[$id] = Invoke-SentryGet $Cfg "/api/0/issues/$([uri]::EscapeDataString($id))/events/latest/"
    }
    return @{ Issues = $issues; Events = $events; Tags = $tags }
}

# The crashing thread's frames, innermost first: the exception entry's
# stacktrace, else (a minidump event) the crashed thread's.
function Get-TopFrames($Event, [int]$Max = 8) {
    if (-not $Event) { return @() }
    $frames = $null
    foreach ($e in @($Event.entries | ForEach-Object { $_ })) {
        if ($e.type -eq 'exception') {
            $vals = @($e.data.values | ForEach-Object { $_ })
            if ($vals.Count -gt 0 -and $vals[-1].stacktrace) { $frames = @($vals[-1].stacktrace.frames | ForEach-Object { $_ }) }
        }
    }
    if (-not $frames) {
        foreach ($e in @($Event.entries | ForEach-Object { $_ })) {
            if ($e.type -eq 'threads') {
                $t = @($e.data.values | ForEach-Object { $_ } | Where-Object { $_.crashed })[0]
                if ($t -and $t.stacktrace) { $frames = @($t.stacktrace.frames | ForEach-Object { $_ }) }
            }
        }
    }
    if (-not $frames) { return @() }
    [array]::Reverse($frames)
    $out = @()
    foreach ($f in $frames) {
        if ($out.Count -ge $Max) { break }
        $fn = if ($f.function) { [string]$f.function } elseif ($f.instructionAddr) { [string]$f.instructionAddr } else { '?' }
        $mod = if ($f.package) { [System.IO.Path]::GetFileName(([string]$f.package -replace '\\', '/')) } else { '' }
        $loc = if ($f.filename) { ' {0}:{1}' -f $f.filename, $f.lineNo } else { '' }
        $out += ('{0}{1}{2}' -f $fn, $(if ($mod) { " ($mod)" } else { '' }), $loc)
    }
    return $out
}

function Get-Version([string]$Text) {
    $m = [regex]::Match([string]$Text, '(\d+)\.(\d+)\.(\d+)')
    if (-not $m.Success) { return $null }
    return [version]('{0}.{1}.{2}' -f $m.Groups[1].Value, $m.Groups[2].Value, $m.Groups[3].Value)
}

function ConvertTo-Issue($Raw, $Event, $Tags) {
    $id = [string]$Raw.id
    $rels = @()
    if ($Tags -and $Tags.topValues) {
        foreach ($v in @($Tags.topValues | ForEach-Object { $_ })) {
            $rels += [pscustomobject]@{ Name = [string]$v.value; Count = [int]$v.count; LastSeen = [string]$v.lastSeen }
        }
    }
    if ($rels.Count -eq 0 -and $Raw.firstRelease -and $Raw.firstRelease.version) {
        $rels += [pscustomobject]@{ Name = [string]$Raw.firstRelease.version; Count = 0; LastSeen = '' }
    }
    if ($rels.Count -eq 0 -and $Event -and $Event.release) {
        $rv = if ($Event.release.version) { $Event.release.version } else { $Event.release }
        $rels += [pscustomobject]@{ Name = [string]$rv; Count = 0; LastSeen = '' }
    }
    return [pscustomobject]@{
        Key       = "sentry:$id"
        Id        = $id
        ShortId   = [string]$Raw.shortId
        Title     = [string]$Raw.title
        Culprit   = [string]$Raw.culprit
        Count     = [int]("0" + [string]$Raw.count)
        Users     = [int]$Raw.userCount
        FirstSeen = [string]$Raw.firstSeen
        LastSeen  = [string]$Raw.lastSeen
        Substatus = [string]$Raw.substatus
        Link      = [string]$Raw.permalink
        Releases  = $rels
        Frames    = @(Get-TopFrames $Event)
    }
}

# ---------------------------------------------------------------------------
# the tracker
# ---------------------------------------------------------------------------
function Get-TaskDirPath { if ($TaskDir) { $TaskDir } else { Join-Path $Repo 'docs\design\windows-parity-tasks' } }

function Invoke-Tasks([string[]]$TaskArgs) {
    $all = @($TaskArgs)
    if ($TaskDir) { $all += @('-TaskDir', $TaskDir) }
    $ErrorActionPreference = 'Continue'
    $out = @(& powershell -NoProfile -ExecutionPolicy Bypass -File $TasksScript @all 2>&1 | ForEach-Object { $_.ToString() })
    return [pscustomobject]@{ Code = $LASTEXITCODE; Text = ($out -join "`n") }
}

function Read-Card([string]$TaskId) {
    $p = Join-Path (Get-TaskDirPath) "$TaskId.md"
    if (-not (Test-Path -LiteralPath $p)) { return $null }
    $text = [System.IO.File]::ReadAllText($p, $Utf8)
    $status = ([regex]::Match($text, '(?m)^status:\s*"?(.*?)"?\s*$')).Groups[1].Value
    $commits = @()
    $cm = [regex]::Match($text, '(?m)^commits:\s*(\[.*\])\s*$')
    if ($cm.Success) { try { $commits = @($cm.Groups[1].Value | ConvertFrom-Json | ForEach-Object { [string]$_ }) } catch { } }
    return [pscustomobject]@{ Id = $TaskId; Path = $p; Text = $text; Status = $status; Commits = $commits }
}

function Find-CardByKey([string]$Key) {
    $needle = "crash-issue: $Key"
    foreach ($f in Get-ChildItem -LiteralPath (Get-TaskDirPath) -Filter 'T*.md' -ErrorAction SilentlyContinue) {
        $t = [System.IO.File]::ReadAllText($f.FullName, $Utf8)
        if ($t -match ('(?m)' + [regex]::Escape($needle) + '\s*$')) { return [IO.Path]::GetFileNameWithoutExtension($f.Name) }
    }
    return $null
}

function Test-Closed([string]$Status) { return ($Status -match '^(done|skipped)') }

# The first win-v release that carries one of the card's commits, or $null
# when the fix has not shipped yet (or the card names no commit).
function Get-FixVersion([string[]]$Commits) {
    $best = $null
    foreach ($c in $Commits) {
        if (-not $c) { continue }
        $ErrorActionPreference = 'Continue'
        $tags = @(& git -C $Repo tag --contains $c --list 'win-v*' 2>$null)
        foreach ($t in $tags) {
            $v = Get-Version $t
            if ($v -and ($null -eq $best -or $v -lt $best)) { $best = $v }
        }
    }
    return $best
}

function Format-Card([pscustomobject]$I) {
    $rels = (@($I.Releases | ForEach-Object { if ($_.Count) { '{0} ({1})' -f $_.Name, $_.Count } else { $_.Name } }) -join ', ')
    $lines = @(
        '## Crash report'
        ''
        "crash-issue: $($I.Key)"
        ''
        ('- **Collector issue:** [{0}]({1})' -f $(if ($I.ShortId) { $I.ShortId } else { $I.Key }), $I.Link)
        ('- **Where:** `{0}`' -f $I.Culprit)
        ('- **Events:** {0} from {1} user(s); first seen {2}, last seen {3}' -f $I.Count, $I.Users, $I.FirstSeen, $I.LastSeen)
        ('- **Releases:** {0}' -f $(if ($rels) { $rels } else { 'unknown' }))
        ''
        'Top frames of the latest event, innermost first:'
        ''
        '```'
    )
    if ($I.Frames.Count -gt 0) { $lines += $I.Frames } else { $lines += '(no symbolicated frames - fetch the dump and read it with scripts\crash-catch.ps1 / cdb)' }
    $lines += @('```', '')
    return ($lines -join "`n")
}

function Add-CrashSection([string]$TaskId, [pscustomobject]$I) {
    $p = Join-Path (Get-TaskDirPath) "$TaskId.md"
    $text = [System.IO.File]::ReadAllText($p, $Utf8)
    $criteria = @(
        '## Validation criteria'
        ''
        '- [ ] the cause is found from the dump (scripts\fetch-symbols.ps1 + cdb) and named here'
        '- [ ] the fix lands with a test that reproduces the crash'
        '- [ ] no new events for this issue from a release carrying the fix (crash-intake reopens this card if one arrives)'
    ) -join "`n"
    $vc = $text.IndexOf("## Validation criteria")
    if ($vc -lt 0) { $text = $text.TrimEnd() + "`n`n" + (Format-Card $I) + "`n" + $criteria + "`n"; }
    else { $text = $text.Substring(0, $vc) + (Format-Card $I) + "`n" + $criteria + "`n" }
    [System.IO.File]::WriteAllText($p, $text, $Utf8)
}

# ---------------------------------------------------------------------------
# commands
# ---------------------------------------------------------------------------
switch ($Command) {
    'set-token' {
        $tok = [Console]::In.ReadToEnd().Trim()
        if (-not $tok) { Write-Output 'CRASH INTAKE REFUSED: no token on stdin (pipe it in; it never goes on the command line)'; exit 1 }
        Add-Type -AssemblyName System.Security
        $blob = [System.Security.Cryptography.ProtectedData]::Protect($Utf8.GetBytes($tok), $null, [System.Security.Cryptography.DataProtectionScope]::CurrentUser)
        if (-not (Test-Path -LiteralPath $StateDir)) { New-Item -ItemType Directory -Force -Path $StateDir | Out-Null }
        [System.IO.File]::WriteAllBytes((Get-TokenPath), $blob)
        Write-Output ("crash-intake: token stored (DPAPI, this user only) at {0}" -f (Get-TokenPath))
        exit 0
    }

    { $_ -in 'check', 'status' } {
        $cfg = Get-CollectorConfig
        if ($cfg.Missing.Count -gt 0) {
            Write-Output ("CRASH INTAKE SKIP: no crash collector to read - {0}. Today's collector is the relay, which stores reports and has no issues API (T4143); a Sentry project switches this on." -f ($cfg.Missing -join '; '))
            exit 0
        }
        $st = Read-JsonFile (Get-StatePath)
        $last = $null
        if ($st -and $st.lastAttempt) { $last = [datetime]::Parse($st.lastAttempt, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::AdjustToUniversal) }
        if ($null -eq $last -or ($NowTime - $last).TotalMinutes -ge $IntervalMinutes) {
            $since = if ($last) { 'last run ' + (Format-Ago ($NowTime - $last)) } else { 'never run on this box' }
            Write-Output ("CRASH INTAKE DUE: {0} ({1}/{2}) - before step 1 run: powershell -NoProfile -File scripts\crash-intake.ps1 run, then commit the cards and the map" -f $since, $cfg.Org, $cfg.Project)
            exit 3
        }
        $next = $last.AddMinutes($IntervalMinutes) - $NowTime
        $tail = if ($st.lastResult) { "; last: $($st.lastResult)" } else { '' }
        Write-Output ("CRASH INTAKE NOT DUE: last run {0}, due in {1}m{2}" -f (Format-Ago ($NowTime - $last)), [int][math]::Ceiling($next.TotalMinutes), $tail)
        exit 0
    }

    'run' {
        $cfg = Get-CollectorConfig
        if (-not $FromFile -and $cfg.Missing.Count -gt 0) {
            Write-Output ("CRASH INTAKE SKIP: no crash collector to read - {0}" -f ($cfg.Missing -join '; '))
            exit 0
        }
        # Stamp the attempt FIRST: it is the soft lease that keeps the other
        # lane's claim from saying DUE while this run is in flight.
        $state = [ordered]@{ lastAttempt = $NowTime.ToString('o'); lastResult = 'running' }
        if (-not $DryRun) { Write-JsonFile (Get-StatePath) $state }

        try { $src = Read-Collector $cfg }
        catch {
            $why = $_.Exception.Message -replace '\s+', ' '
            if (-not $DryRun) { $state.lastResult = "UNKNOWN: $why"; Write-JsonFile (Get-StatePath) $state }
            Write-Output ("CRASH INTAKE UNKNOWN: the collector could not be read ({0}) - nothing filed, nothing changed" -f $why)
            exit 1
        }

        $map = Read-JsonFile $MapPath
        $issuesMap = @{}
        if ($map -and $map.issues) { foreach ($p in $map.issues.PSObject.Properties) { $issuesMap[$p.Name] = $p.Value } }

        $filed = @(); $updated = 0; $reopened = @(); $unchanged = 0; $deferred = 0; $ignored = 0; $noted = 0
        foreach ($raw in $src.Issues) {
            $id = [string]$raw.id
            $I = ConvertTo-Issue $raw $src.Events[$id] $src.Tags[$id]
            # Windows releases only: the Mac seat may share the project (T4108).
            if (-not (@($I.Releases | Where-Object { $_.Name.StartsWith($ReleasePrefix) }).Count)) { $ignored++; continue }

            $entry = $issuesMap[$I.Key]
            $taskId = if ($entry) { [string]$entry.task } else { Find-CardByKey $I.Key }
            $card = if ($taskId) { Read-Card $taskId } else { $null }
            $prevCount = if ($entry) { [int]$entry.count } else { 0 }
            $relText = (@($I.Releases | ForEach-Object { $_.Name }) -join ', ')

            if (-not $card) {
                if ($filed.Count -ge $MaxNew) { $deferred++; Write-Output ("  DEFERRED {0} {1} (over -MaxNew {2}; next run)" -f $I.Key, $I.Title, $MaxNew); continue }
                $title = 'Crash: {0}' -f $I.Title
                if ($title.Length -gt 140) { $title = $title.Substring(0, 137) + '...' }
                $title += $(if ($I.ShortId) { " ($($I.ShortId))" } else { '' })
                $summary = 'Filed by crash intake (T4106) from collector issue {0}: {1} event(s) from {2} user(s) on {3}, last seen {4}. The crashing frames and the link are under Crash report; fetch the dump and its release symbols, find the cause, fix it with a test that reproduces it.' -f $I.Key, $I.Count, $I.Users, $relText, $I.LastSeen
                if ($DryRun) { Write-Output ("  WOULD FILE {0} {1}" -f $I.Key, $title); $filed += 'T?'; continue }
                $r = Invoke-Tasks @('new', '-Title', $title, '-Summary', $summary, '-Priority', 'P0', '-Tags', 'fix', '-Seat', 'win', '-UserReport', '-NoSimilarCheck')
                $m = [regex]::Match($r.Text, 'created (T\d+)')
                if (-not $m.Success) { Write-Output ("  FILE FAILED {0}: {1}" -f $I.Key, ($r.Text -replace '\s+', ' ')); continue }
                $taskId = $m.Groups[1].Value
                Add-CrashSection $taskId $I
                $filed += $taskId
                $issuesMap[$I.Key] = [pscustomobject]@{ task = $taskId; count = $I.Count; lastSeen = $I.LastSeen; title = $I.Title }
                Write-Output ("  FILED {0} {1} {2} ({3} events)" -f $taskId, $I.Key, $I.Title, $I.Count)
                continue
            }

            if (Test-Closed $card.Status) {
                $fixV = Get-FixVersion $card.Commits
                $hit = $null
                if ($fixV) {
                    $hit = @($I.Releases | Where-Object { $_.Name.StartsWith($ReleasePrefix) -and (Get-Version $_.Name) -and (Get-Version $_.Name) -ge $fixV } |
                        Sort-Object { Get-Version $_.Name } -Descending)[0]
                }
                $alreadyReopened = $entry -and $entry.PSObject.Properties['reopenedFor'] -and $entry.reopenedFor -eq $I.LastSeen
                if ($hit -and -not $alreadyReopened -and $card.Status -match '^done') {
                    $why = 'crash-intake: {0} recurred on {1}, a release carrying the fix (first fixed in win-v{2}); {3} events, last seen {4}' -f $I.Key, $hit.Name, $fixV, $I.Count, $I.LastSeen
                    if ($DryRun) { Write-Output ("  WOULD REOPEN {0} {1}" -f $card.Id, $why); $reopened += $card.Id; continue }
                    $r1 = Invoke-Tasks @('set-status', $card.Id, '-Status', 'todo', '-SourceNote', $why)
                    $r2 = Invoke-Tasks @('set-priority', $card.Id, '-Priority', 'P0', '-Summary', $why)
                    if ($r1.Code -ne 0) { Write-Output ("  REOPEN FAILED {0}: {1}" -f $card.Id, ($r1.Text -replace '\s+', ' ')); continue }
                    $reopened += $card.Id
                    $issuesMap[$I.Key] = [pscustomobject]@{ task = $card.Id; count = $I.Count; lastSeen = $I.LastSeen; title = $I.Title; reopenedFor = $I.LastSeen }
                    Write-Output ("  REOPENED {0} at P0: {1} recurred on {2} (fixed in win-v{3})" -f $card.Id, $I.Key, $hit.Name, $fixV)
                    continue
                }
                if ($I.Count -gt $prevCount) {
                    $why = if ($card.Status -notmatch '^done') { "card is $($card.Status)" } elseif ($fixV) { "no event from a release at or past win-v$fixV" } else { 'the fix is not in a release yet' }
                    $note = 'crash-intake: {0} now {1} events ({2} users), last seen {3} on {4} - not reopened: {5}' -f $I.Key, $I.Count, $I.Users, $I.LastSeen, $relText, $why
                    if (-not $DryRun) { [void](Invoke-Tasks @('note', $card.Id, '-Text', $note)) }
                    $noted++
                    Write-Output ("  NOTED {0} (closed; {1})" -f $card.Id, $why)
                }
                else { $unchanged++ }
                $keep = [ordered]@{ task = $card.Id; count = $I.Count; lastSeen = $I.LastSeen; title = $I.Title }
                if ($entry -and $entry.PSObject.Properties['reopenedFor']) { $keep.reopenedFor = $entry.reopenedFor }
                $issuesMap[$I.Key] = [pscustomobject]$keep
                continue
            }

            # Open card.
            if ($I.Count -gt $prevCount) {
                $note = 'crash-intake: {0} now {1} events ({2} users, was {3}), last seen {4} on {5}' -f $I.Key, $I.Count, $I.Users, $prevCount, $I.LastSeen, $relText
                if (-not $DryRun) { [void](Invoke-Tasks @('note', $card.Id, '-Text', $note)) }
                $updated++
                Write-Output ("  UPDATED {0} {1}: {2} -> {3} events" -f $card.Id, $I.Key, $prevCount, $I.Count)
            }
            else { $unchanged++ }
            $keep = [ordered]@{ task = $card.Id; count = $I.Count; lastSeen = $I.LastSeen; title = $I.Title }
            if ($entry -and $entry.PSObject.Properties['reopenedFor']) { $keep.reopenedFor = $entry.reopenedFor }
            $issuesMap[$I.Key] = [pscustomobject]$keep
        }

        $summary = 'filed {0}, updated {1}, reopened {2}, noted {3}, unchanged {4}' -f $filed.Count, $updated, $reopened.Count, $noted, $unchanged
        if ($deferred) { $summary += ", deferred $deferred" }
        if ($ignored) { $summary += ", $ignored not Windows" }
        if (-not $DryRun) {
            $sorted = [ordered]@{}
            foreach ($k in ($issuesMap.Keys | Sort-Object)) { $sorted[$k] = $issuesMap[$k] }
            Write-JsonFile $MapPath ([ordered]@{ lastRun = $NowTime.ToString('o'); issues = $sorted })
            $state.lastResult = $summary
            Write-JsonFile (Get-StatePath) $state
        }
        $changedIds = @($filed) + @($reopened) | Where-Object { $_ -and $_ -ne 'T?' }
        $commitHint = if (-not $DryRun -and ($filed.Count -or $updated -or $reopened.Count -or $noted)) { ' - commit the map and the cards it touched' } else { '' }
        $verb = if ($DryRun) { 'CRASH INTAKE DRY RUN' } else { 'CRASH INTAKE DONE' }
        Write-Output ("{0}: {1} issue(s) - {2}{3}{4}" -f $verb, @($src.Issues).Count, $summary, $(if ($changedIds) { ' (' + ($changedIds -join ', ') + ')' } else { '' }), $commitHint)
        exit 0
    }
}
