# T4374: census of this user's Ghoztty processes - which ones are expected
# and which ones are a pile-up.
#
# A user report (2026-12-15, several machines) said ghoztty and ghoztty-agent
# processes accumulate over days. A process list alone cannot say which of
# them are wrong: a healthy box runs a launcher beside every app and agent it
# starts, one pty host per live session, and a short-lived CLI per command.
# This script reads the process table (ExecutablePath, parent, start time) and
# the agent's own session roster (`ghoztty +sessions --json`), and names every
# process that does not fit one of those shapes:
#
#   STUCK LAUNCH     a second app (no +verb) older than -StuckMinutes: a launch
#                    that forwarded to the running app and never exited
#   STUCK CLI        a `ghoztty +verb` older than -StuckMinutes
#   EXTRA AGENT      more than one agent daemon for one install
#   LAUNCHER ORPHAN  a launcher stub with no child (it should wait 1:1)
#   STRAY HOLDER     a pty host whose shell is not a session the agent knows
#   LINGERING HOLDER a pty host whose shell is gone, older than its 10 min linger
#   DETACHED         a live session nobody has viewed for -DetachedHours: it is
#                    pinned, so the agent's idle reaper never ends it. That is
#                    by design (D18: never age a live session out; tell the
#                    user instead - the T534 reminder), so the remedy is the
#                    machine chooser's Resume or Kill, not a reaper (T4376)
#
# Read-only: it never stops anything. Exit 0 = nothing out of shape, 3 = at
# least one finding, 1 = the census itself could not run.
#
#   powershell -NoProfile -File scripts\process-census.ps1
#   powershell -NoProfile -File scripts\process-census.ps1 -Format json
#
# -ProcessJson / -SessionsJson / -Now stand in for the live reads, so the
# acceptance harness (test\win32\process-census.ps1) constructs every shape
# without starting a process.
[CmdletBinding(PositionalBinding = $false)]
param(
    [string]$ProcessJson,
    [string]$SessionsJson,
    [string]$Now,
    [string]$Ghoztty = 'ghoztty',
    [int]$StuckMinutes = 5,
    [int]$LingerMinutes = 15,
    [int]$DetachedHours = 24,
    [ValidateSet('text', 'json')][string]$Format = 'text'
)

$ErrorActionPreference = 'Stop'

function ConvertTo-Array($v) {
    # PS 5.1: ConvertFrom-Json hands a JSON array over as ONE object.
    if ($null -eq $v) { return @() }
    return @($v | ForEach-Object { $_ })
}

function Get-Field($o, [string]$n) {
    if ($null -eq $o) { return $null }
    $p = $o.PSObject.Properties[$n]
    if ($p) { return $p.Value }
    return $null
}

try {
    $nowAt = if ($Now) { [datetime]::Parse($Now, [Globalization.CultureInfo]::InvariantCulture) } else { Get-Date }

    if ($PSBoundParameters.ContainsKey('ProcessJson')) {
        $all = ConvertTo-Array ($ProcessJson | ConvertFrom-Json)
    } else {
        $all = @(Get-CimInstance Win32_Process | ForEach-Object {
            [pscustomobject]@{
                ProcessId       = [int]$_.ProcessId
                ParentProcessId = [int]$_.ParentProcessId
                Name            = [string]$_.Name
                ExecutablePath  = [string]$_.ExecutablePath
                CreationDate    = $_.CreationDate
                CommandLine     = [string]$_.CommandLine
            }
        })
    }

    $sessionsKnown = $true
    if ($PSBoundParameters.ContainsKey('SessionsJson')) {
        if ($SessionsJson -eq 'unreachable') { $sessions = @(); $sessionsKnown = $false }
        else { $sessions = ConvertTo-Array ($SessionsJson | ConvertFrom-Json) }
    } else {
        $sessions = @()
        try {
            $raw = & $Ghoztty +sessions --json 2>$null | Out-String
            if ($LASTEXITCODE -eq 0 -and $raw.Trim()) { $sessions = ConvertTo-Array ($raw | ConvertFrom-Json) }
            else { $sessionsKnown = $false }
        } catch { $sessionsKnown = $false }
    }
} catch {
    Write-Output "CENSUS UNKNOWN: $($_.Exception.Message)"
    exit 1
}

$procs = @($all | ForEach-Object {
    $at = $_.CreationDate
    if ($at -isnot [datetime]) { $at = [datetime]::Parse([string]$at, [Globalization.CultureInfo]::InvariantCulture) }
    [pscustomobject]@{
        Pid  = [int]$_.ProcessId
        PPid = [int]$_.ParentProcessId
        Name = ([string]$_.Name).ToLowerInvariant()
        Path = [string]$_.ExecutablePath
        At   = $at
        Cmd  = [string]$_.CommandLine
    }
})
$byPid = @{}
foreach ($p in $procs) { $byPid[$p.Pid] = $p }

# A child is a process whose parent pid is P AND that started after P did: a
# parent pid alone can name a reused pid (memory: process-tree-kill-pid-reuse).
function Get-Children($p) {
    return @($procs | Where-Object { $_.PPid -eq $p.Pid -and $_.At -ge $p.At -and $_.Pid -ne $p.Pid })
}
function Get-LiveParent($p) {
    $q = $byPid[$p.PPid]
    if ($q -and $q.At -le $p.At) { return $q }
    return $null
}

function Get-Family([string]$name) {
    if ($name -match '^ghoztty-pty-host.*\.exe$') { return 'holder' }
    if ($name -eq 'ghoztty-agent.exe') { return 'agent' }
    if ($name -eq 'ghoztty.exe' -or $name -eq 'ghoztty.com') { return 'app' }
    return $null
}

$ours = @($procs | Where-Object { Get-Family $_.Name })

# A launcher is the side-by-side stub at <root>\<name>: its child is
# <root>\app-<v>\<name>. Its install root is its own directory; a versioned
# image's root is the directory above app-<v>; anything else (a zig-out dev
# build, a portable copy) is its own root.
function Get-Root($p) {
    $dir = Split-Path $p.Path -Parent
    if (-not $dir) { return '(unknown path)' }
    if ((Split-Path $dir -Leaf) -match '^app-') { return (Split-Path $dir -Parent) }
    if ((Split-Path $dir -Leaf) -eq 'holder') { return (Split-Path $dir -Parent) }
    return $dir
}
function Test-Launcher($p) {
    if ((Get-Family $p.Name) -eq 'holder' -or -not $p.Path) { return $false }
    $dir = Split-Path $p.Path -Parent
    if ((Split-Path $dir -Leaf) -match '^app-') { return $false }
    return [bool](Test-Path -LiteralPath (Join-Path $dir 'current') -PathType Leaf) -or
        [bool](@(Get-Children $p | Where-Object { $_.Name -eq $p.Name -and $_.Path -match '\\app-[^\\]+\\[^\\]+$' }).Count)
}
function Get-Verb([string]$cmd) {
    if ($cmd -match '(?:^|\s)(\+[a-z][a-z0-9-]*)') { return $Matches[1] }
    return $null
}

$findings = New-Object System.Collections.ArrayList
function Add-Finding([string]$kind, $p, [string]$why) {
    $age = [int][Math]::Floor(($nowAt - $p.At).TotalMinutes)
    [void]$findings.Add([pscustomobject]@{
        kind = $kind; pid = $p.Pid; name = $p.Name; path = $p.Path
        started = $p.At.ToString('yyyy-MM-dd HH:mm:ss'); age_min = $age; why = $why
    })
}

$counts = [ordered]@{ launcher = 0; app = 0; cli = 0; agent = 0; holder = 0 }
$apps = @(); $agents = @()
foreach ($p in $ours) {
    $fam = Get-Family $p.Name
    if ($fam -eq 'holder') { $counts.holder++; continue }
    if (Test-Launcher $p) {
        $counts.launcher++
        if (-not @(Get-Children $p | Where-Object { $_.Name -eq $p.Name }).Count) {
            Add-Finding 'LAUNCHER ORPHAN' $p 'a launcher stub with no child; it is meant to wait on exactly one'
        }
        continue
    }
    if ($fam -eq 'agent') { $counts.agent++; $agents += $p; continue }
    if (Get-Verb $p.Cmd) {
        $counts.cli++
        $ageMin = ($nowAt - $p.At).TotalMinutes
        if ($ageMin -gt $StuckMinutes) {
            Add-Finding 'STUCK CLI' $p ("``{0}`` still running after {1:N0} min" -f (Get-Verb $p.Cmd), $ageMin)
        }
        continue
    }
    $counts.app++; $apps += $p
}

# One app per install root; any other that has lived past the stuck window
# is a launch that forwarded and never exited. The OLDEST is the owner.
foreach ($g in ($apps | Group-Object { Get-Root $_ })) {
    $sorted = @($g.Group | Sort-Object At)
    foreach ($extra in ($sorted | Select-Object -Skip 1)) {
        if (($nowAt - $extra.At).TotalMinutes -gt $StuckMinutes) {
            Add-Finding 'STUCK LAUNCH' $extra ("a second app beside pid {0}, the oldest in {1}" -f $sorted[0].Pid, $g.Name)
        }
    }
}

# One agent daemon per install root and agent instance.
foreach ($g in ($agents | Group-Object { "$(Get-Root $_)|$(if ($_.Cmd -match '--instance[= ](\S+)') { $Matches[1] })" })) {
    $sorted = @($g.Group | Sort-Object At)
    foreach ($extra in ($sorted | Select-Object -Skip 1)) {
        Add-Finding 'EXTRA AGENT' $extra ("a second agent beside pid {0}" -f $sorted[0].Pid)
    }
}

# Holders: match each one's shell (a direct child) to the agent's roster.
$sessByPid = @{}
foreach ($s in $sessions) {
    $sp = Get-Field $s 'pid'
    if ($null -ne $sp) { $sessByPid[[int]$sp] = $s }
}
$detachedCut = $DetachedHours * 3600 * 1000
$nowMs = [long]([DateTimeOffset]$nowAt).ToUnixTimeMilliseconds()
foreach ($h in ($ours | Where-Object { (Get-Family $_.Name) -eq 'holder' })) {
    $kids = @(Get-Children $h | Where-Object { $_.Name -notin @('conhost.exe', 'openconsole.exe') })
    if (-not $kids.Count) {
        if (($nowAt - $h.At).TotalMinutes -gt $LingerMinutes) {
            Add-Finding 'LINGERING HOLDER' $h 'its shell is gone and it outlived the no-owner linger'
        }
        continue
    }
    if (-not $sessionsKnown) { continue }
    $match = $null
    foreach ($k in $kids) { if ($sessByPid.ContainsKey($k.Pid)) { $match = $sessByPid[$k.Pid]; break } }
    if (-not $match) {
        $parent = Get-LiveParent $h
        $who = if ($parent) { "agent pid $($parent.Pid)" } else { 'no live parent' }
        Add-Finding 'STRAY HOLDER' $h ("its shell (pid {0}) is no session the agent lists ({1})" -f $kids[0].Pid, $who)
        continue
    }
    $attached = [bool](Get-Field $match 'attached')
    $since = Get-Field $match 'unattached_since'
    if (-not $attached -and $null -ne $since -and ($nowMs - [long]$since) -gt $detachedCut) {
        $hours = [Math]::Floor(($nowMs - [long]$since) / 3600000)
        $pinned = [bool](Get-Field $match 'pinned')
        Add-Finding 'DETACHED' $h ("session {0} unviewed for {1} h{2}; running: {3}; resume or kill it in the machine chooser" -f (Get-Field $match 'id'), $hours,
            $(if ($pinned) { ', pinned so never reaped' } else { '' }), (Get-Field $match 'fg_cmd'))
    }
}

$total = $ours.Count
$summary = ('{0} process(es): {1} launcher, {2} app, {3} cli, {4} agent, {5} holder; sessions {6}' -f $total,
    $counts.launcher, $counts.app, $counts.cli, $counts.agent, $counts.holder,
    $(if ($sessionsKnown) { "$(@($sessions).Count) listed" } else { 'UNREAD (agent not answering)' }))

if ($Format -eq 'json') {
    [pscustomobject]@{
        verdict  = $(if ($findings.Count) { 'leaks' } else { 'clean' })
        counts   = $counts
        sessions_read = $sessionsKnown
        findings = @($findings)
    } | ConvertTo-Json -Depth 5
} else {
    foreach ($f in $findings) {
        Write-Output ("  {0,-16} pid {1} {2} since {3} ({4} min): {5}" -f $f.kind, $f.pid, $f.name, $f.started, $f.age_min, $f.why)
        Write-Output ("                   {0}" -f $f.path)
    }
    if ($findings.Count) { Write-Output "CENSUS LEAKS: $($findings.Count) finding(s) - $summary" }
    else { Write-Output "CENSUS CLEAN: $summary" }
}
if ($findings.Count) { exit 3 }
exit 0
