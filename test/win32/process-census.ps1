# T4374 acceptance: scripts\process-census.ps1, the census that tells a
# healthy set of Ghoztty processes from a pile-up.
#
#   A. Constructed state, never a real process: -ProcessJson / -SessionsJson /
#      -Now stand in for the live reads. A healthy install (launcher + app,
#      launcher + agent, one holder per listed session, a fresh CLI) is CLEAN;
#      each leak shape is built on top of it and must be named by its kind:
#      STUCK LAUNCH, STUCK CLI, EXTRA AGENT, STRAY HOLDER, LINGERING HOLDER,
#      DETACHED - and an unanswered agent is said, not counted as clean
#      holders gone wrong.
#   B. The live census runs (exit 0 clean or 3 findings, never 1).
#
#   -NegativeControl adds one inverted assertion a healthy tree MUST fail.
#
# Non-interactive. Starts nothing that shows a window.
#
# isolation: none - the +verbs in here are constructed command-line DATA; the
# live arm reads the process table only (-SessionsJson unreachable) and never
# dials an app or agent, so there is no endpoint to isolate.
[CmdletBinding(PositionalBinding = $false)]
param([switch]$NegativeControl)

$ErrorActionPreference = 'Continue'
$repo = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
$census = Join-Path $repo 'scripts\process-census.ps1'

. (Join-Path $PSScriptRoot 'lib\TestScore.ps1')

$script:fail = 0
$script:pass = 0
function Assert([bool]$cond, [string]$label) {
    if ($cond) { $script:pass++; Write-Host "PASS  $label" }
    else { $script:fail++; Write-Host "FAIL  $label" }
}

$root = 'C:\Users\u\AppData\Local\Programs\Ghoztty'
$now = '2026-12-15 12:00:00'
function P([int]$id, [int]$ppid, [string]$name, [string]$path, [string]$at, [string]$cmd = '') {
    [pscustomobject]@{ ProcessId = $id; ParentProcessId = $ppid; Name = $name; ExecutablePath = $path; CreationDate = $at; CommandLine = $cmd }
}
function Healthy {
    @(
        (P 100 1 'ghoztty.exe' "$root\ghoztty.exe" '2026-12-15 02:00:00' '"ghoztty.exe"'),
        (P 101 100 'ghoztty.exe' "$root\app-1.58.9\ghoztty.exe" '2026-12-15 02:00:01' '"ghoztty.exe"'),
        (P 200 1 'ghoztty-agent.exe' "$root\ghoztty-agent.exe" '2026-12-11 18:00:00' 'ghoztty-agent.exe'),
        (P 201 200 'ghoztty-agent.exe' "$root\app-1.58.1\ghoztty-agent.exe" '2026-12-11 18:00:01' 'ghoztty-agent.exe'),
        (P 300 201 'ghoztty-pty-host-1-ab.exe' "$root\holder\ghoztty-pty-host-1-ab.exe" '2026-12-14 10:00:00'),
        (P 301 300 'pwsh.exe' 'C:\pwsh.exe' '2026-12-14 10:00:01'),
        (P 302 300 'conhost.exe' 'C:\conhost.exe' '2026-12-14 10:00:01'),
        (P 400 1 'ghoztty.com' "$root\ghoztty.com" '2026-12-15 11:59:50' 'ghoztty +list'),
        (P 401 400 'ghoztty.com' "$root\app-1.58.9\ghoztty.com" '2026-12-15 11:59:51' 'ghoztty +list')
    )
}
$healthySessions = '[{"id":"aa","alive":true,"attached":true,"pid":301,"pinned":true,"unattached_since":null,"fg_cmd":"pwsh"}]'

function Invoke-Census($procs, [string]$sessions = $healthySessions) {
    # In-process: PS 5.1 strips embedded quotes from a JSON argument that
    # crosses a native command line.
    $json = ConvertTo-Json -InputObject @($procs) -Depth 3 -Compress
    $global:LASTEXITCODE = 0
    $out = & $census -ProcessJson $json -SessionsJson $sessions -Now $now 2>&1 | ForEach-Object { $_.ToString() } | Out-String
    return [pscustomobject]@{ Out = $out; Exit = $LASTEXITCODE }
}

try {
Write-Host '--- A. constructed state ---'
$h = Invoke-Census (Healthy)
Assert ($h.Out -match 'CENSUS CLEAN: 7 process\(es\): 3 launcher, 1 app, 1 cli, 1 agent, 1 holder; sessions 1 listed') `
    "a healthy install is CLEAN and counted by role ($($h.Out.Trim()))"
Assert ($h.Exit -eq 0) 'clean -> exit 0'

$stuck = (Healthy) + (P 500 1 'ghoztty.exe' "$root\app-1.58.9\ghoztty.exe" '2026-12-15 11:00:00' '"ghoztty.exe"')
$r = Invoke-Census $stuck
Assert (($r.Out -match 'STUCK LAUNCH\s+pid 500') -and ($r.Out -match 'beside pid 101')) 'a second app an hour old is a STUCK LAUNCH naming the owner'
Assert ($r.Exit -eq 3) 'a finding -> exit 3'
$fresh = (Healthy) + (P 500 1 'ghoztty.exe' "$root\app-1.58.9\ghoztty.exe" '2026-12-15 11:58:00' '"ghoztty.exe"')
Assert ((Invoke-Census $fresh).Out -match 'CENSUS CLEAN') 'a second app two minutes old is a launch in flight, not a leak'

$cli = (Healthy) + (P 600 1 'ghoztty.com' "$root\app-1.58.9\ghoztty.com" '2026-12-15 10:00:00' 'ghoztty.com +send-keys --name=x hi')
$r = Invoke-Census $cli
Assert ($r.Out -match 'STUCK CLI\s+pid 600.*\+send-keys') 'a two-hour-old +send-keys is a STUCK CLI naming its verb'

$agent = (Healthy) + (P 700 1 'ghoztty-agent.exe' "$root\app-1.58.9\ghoztty-agent.exe" '2026-12-15 03:00:00' 'ghoztty-agent.exe')
$r = Invoke-Census $agent
Assert ($r.Out -match 'EXTRA AGENT\s+pid 700.*beside pid 201') 'a second agent daemon in one install is an EXTRA AGENT'
$dev = (Healthy) + (P 701 1 'ghoztty-agent.exe' 'D:\git\ghoztty\zig-out\bin\ghoztty-agent.exe' '2026-12-15 03:00:00' 'ghoztty-agent.exe')
Assert ((Invoke-Census $dev).Out -match 'CENSUS CLEAN') "a dev build's agent is its own install, not an extra"

$stray = (Healthy) + (P 310 201 'ghoztty-pty-host-1-ab.exe' "$root\holder\ghoztty-pty-host-1-ab.exe" '2026-12-12 10:00:00') +
    (P 311 310 'claude.exe' 'C:\claude.exe' '2026-12-12 10:00:01')
$r = Invoke-Census $stray
Assert ($r.Out -match 'STRAY HOLDER\s+pid 310.*pid 311.*agent pid 201') 'a holder whose shell the agent does not list is a STRAY HOLDER'
$unread = Invoke-Census $stray 'unreachable'
Assert (($unread.Out -notmatch 'STRAY HOLDER') -and ($unread.Out -match 'UNREAD')) 'an agent that does not answer is SAID, never read as stray holders'

$linger = (Healthy) + (P 320 201 'ghoztty-pty-host-1-ab.exe' "$root\holder\ghoztty-pty-host-1-ab.exe" '2026-12-15 10:00:00') +
    (P 321 320 'conhost.exe' 'C:\conhost.exe' '2026-12-15 10:00:01')
Assert ((Invoke-Census $linger).Out -match 'LINGERING HOLDER\s+pid 320') 'a holder with only its console left, two hours on, is LINGERING'
$reused = (Healthy) + (P 330 201 'ghoztty-pty-host-1-ab.exe' "$root\holder\ghoztty-pty-host-1-ab.exe" '2026-12-15 10:00:00') +
    (P 331 330 'pwsh.exe' 'C:\pwsh.exe' '2026-12-01 10:00:00')
Assert ((Invoke-Census $reused).Out -match 'LINGERING HOLDER\s+pid 330') 'a "child" older than its parent is pid reuse, not the holder''s shell'

$since = [DateTimeOffset]::new([datetime]::Parse('2026-12-13 12:00:00')).ToUnixTimeMilliseconds()
$det = '[{"id":"aa","alive":true,"attached":false,"pid":301,"pinned":true,"unattached_since":' + $since + ',"fg_cmd":"claude"}]'
$r = Invoke-Census (Healthy) $det
Assert ($r.Out -match 'DETACHED\s+pid 300.*session aa unviewed for 48 h, pinned so never reaped; running: claude; resume or kill it in the machine chooser') `
    'a pinned session unviewed for two days is DETACHED, with what it is running'
$recent = '[{"id":"aa","alive":true,"attached":false,"pid":301,"pinned":true,"unattached_since":' + ($since + 40 * 3600000) + ',"fg_cmd":"claude"}]'
Assert ((Invoke-Census (Healthy) $recent).Out -match 'CENSUS CLEAN') 'a session detached for eight hours is persistence doing its job'

$js = & $census -ProcessJson (ConvertTo-Json -InputObject @($stuck) -Depth 3 -Compress) -SessionsJson $healthySessions -Now $now -Format json 2>&1 | ForEach-Object { $_.ToString() } | Out-String
$jo = $null; try { $jo = $js | ConvertFrom-Json } catch { }
Assert ($jo -and $jo.verdict -eq 'leaks' -and @($jo.findings)[0].kind -eq 'STUCK LAUNCH') '-Format json carries the verdict and each finding'

if ($NegativeControl) {
    Assert ($h.Out -match 'CENSUS LEAKS') 'NEGATIVE CONTROL: a healthy install must not report leaks (this must FAIL)'
}

Write-Host '--- B. live census ---'
$live = & powershell -NoProfile -ExecutionPolicy Bypass -File $census -SessionsJson unreachable 2>&1 | ForEach-Object { $_.ToString() } | Out-String
$code = $LASTEXITCODE
Assert (($code -eq 0 -or $code -eq 3) -and ($live -match 'CENSUS (CLEAN|LEAKS)')) "the live census runs (exit $code): $(($live.Trim() -split "`n")[-1])"

Complete-TestBody  # T1039: the run reached the end of its body
} finally { }

if ($script:fail -eq 0 -and -not $NegativeControl) {
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $repo 'scripts\guard-due.ps1') `
        update -Guard process-census -Repo $repo | ForEach-Object { "  $_" }
}

Write-Host ''
Write-TestVerdict -Pass $script:pass -Fail $script:fail -Label 'PROCESS-CENSUS' -MinPass 15
