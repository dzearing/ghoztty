# Session-taken acceptance (tracker T3265, for T1506).
#
# THE BEHAVIOR. A terminal session streams to ONE viewer, and the agent re-binds
# it to the NEWEST attach (T703). T1506 made the losing side honest: the agent
# sends the pane that lost the session DETACHED{taken} (capability
# `session_taken`), the pane prints "Session opened elsewhere: ..." and stops
# sending input, and the agent drops input from any connection that no longer
# holds the session. The unit tests cover each half; this drives the whole thing
# against the real app and a real agent.
#
# WHO TAKES IT. Every in-app path that could attach a session another window
# holds now refuses to (launch restore and the local Restore All withhold live
# holders, T851; the chooser does not offer an attached session, T1791). The
# remaining in-app taker is the cross-machine arm, which needs a relay. So
# "window B" here is `remote-test-client --attach=<id>` (added for this task):
# a second viewer on the same agent pipe that sends exactly the ATTACH a window
# sends. Window A - the side the user sees - is the real app.
#
# Sections:
#   A. Window A opens a session-backed pane; a PRE marker typed there runs.
#   B. Window B attaches the same session (and its replay carries PRE, which
#      proves it is the same shell). Window A's pane then says
#      "Session opened elsewhere".
#   C. A marker typed into window A after the take never reaches the shell
#      (window B's stream never shows it), while a marker window B types does.
#   D. Window A does not show what window B's typing printed.
#
# `-NegativeControl` runs the same fixture against an agent that hides
# `session_taken` (GHOSTTY_AGENT_SUPPRESS_CAPS, the T469 seam): an older
# agent's pane is never told, so section B's notice must be ABSENT - the run
# shows the notice assertion scoring red against the state it exists to refuse.
# (The agent-side input fence holds either way, so section C stays green.)
#
# Non-interactive; asserts and exits nonzero on any failure. Hermetic: a private
# IPC endpoint and agent lineage, every app launch on the background test
# desktop (no window takes the user's focus), and it only ever kills processes
# running from the repo zig-out.
#
#   powershell -NoProfile -File test\win32\session-taken.ps1
param(
    [string]$Exe = 'D:\git\ghoztty\zig-out\bin\ghoztty.exe',
    [string]$ClientExe = 'D:\git\ghoztty\zig-out\bin\remote-test-client.exe',
    [switch]$NegativeControl
)

. (Join-Path $PSScriptRoot 'lib\CleanSlate.ps1')
. (Join-Path $PSScriptRoot 'lib\TestDesktop.ps1')
[void](Set-GhozttyTestAgentLineage -Tag 'taken')

$ErrorActionPreference = 'Continue'
$script:failures = 0
$script:passes = 0
$repo = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
if (-not (Test-Path $Exe)) { $Exe = Join-Path $repo 'zig-out\bin\ghoztty.exe' }
$tmp = Join-Path $env:TEMP "ghoztty-t3265-$PID"
New-Item -ItemType Directory -Force $tmp | Out-Null

function Assert($name, $cond) {
    if ($cond) { "  PASS $name"; $script:passes++ } else { "  FAIL $name"; $script:failures++ }
}

# Resolved BEFORE isolation: this may shell out to zig (lib\TestClient.ps1).
. (Join-Path $PSScriptRoot 'lib\TestClient.ps1')
$ClientExe = Resolve-RemoteTestClient -ClientExe $ClientExe -Repo $repo

. (Join-Path $PSScriptRoot 'lib\Isolation.ps1')
[void](Set-GhozttyTestIsolation -Tag 't3265')
. (Join-Path $PSScriptRoot 'lib\PipeBridge.ps1')

if ($NegativeControl) {
    $env:GHOSTTY_AGENT_SUPPRESS_CAPS = 'session_taken'
} else {
    Remove-Item Env:\GHOSTTY_AGENT_SUPPRESS_CAPS -ErrorAction SilentlyContinue
}

function Ghoz([string[]]$GhozArgs) {
    return Invoke-OnTestDesktop -Exe $Exe -Arguments $GhozArgs
}
function Get-Leaves($node) {
    if ($null -eq $node) { return @() }
    if ($node.type -eq 'leaf') { return @($node.terminal) }
    $out = @()
    $out += Get-Leaves $node.left
    $out += Get-Leaves $node.right
    return $out
}
function Get-WindowTerminal([string]$Target) {
    $json = $null
    try { $json = (Ghoz @('+list', '--json')).Output | ConvertFrom-Json } catch {}
    if ($null -eq $json) { return $null }
    $win = $json.data.windows | Where-Object { $_.target -eq $Target }
    if ($null -eq $win) { return $null }
    $leaves = @()
    foreach ($tab in $win.tabs) { $leaves += Get-Leaves $tab.splits }
    return ($leaves | Where-Object { $_.type -eq 'terminal' } | Select-Object -First 1)
}
function Read-Pane([string]$PaneId) {
    return [string](Ghoz @('+read', "--name=$PaneId", '--lines=60')).Output
}
function Wait-PaneText([string]$PaneId, [string]$Needle, [int]$TimeoutSec) {
    $deadline = (Get-Date).AddSeconds($TimeoutSec)
    do {
        $text = Read-Pane $PaneId
        if ($text.Contains($Needle)) { return $text }
        Start-Sleep -Milliseconds 400
    } while ((Get-Date) -lt $deadline)
    return $null
}
function Wait-PaneCount([string]$PaneId, [string]$Needle, [int]$Min, [int]$TimeoutSec) {
    $deadline = (Get-Date).AddSeconds($TimeoutSec)
    do {
        $text = Read-Pane $PaneId
        if ((Count-Of $text $Needle) -ge $Min) { return $text }
        Start-Sleep -Milliseconds 400
    } while ((Get-Date) -lt $deadline)
    return $null
}
function Count-Of([string]$Haystack, [string]$Needle) {
    if ([string]::IsNullOrEmpty($Haystack)) { return 0 }
    return ([regex]::Matches($Haystack, [regex]::Escape($Needle))).Count
}

. (Join-Path $PSScriptRoot 'lib\Transcript.ps1')
$transcript = New-TestTranscript -Name 'session-taken'

$td = New-TestDesktop

& {

if ($NegativeControl) { "  [negative control] agent hides session_taken" }
Reset-GhozttyTestState -Exe $Exe -SettleMs 1000 | Out-Null
Assert-GhozttyPrivateEndpoint -Exe $Exe

$haveClient = ($ClientExe -and (Test-Path $ClientExe))
Assert "remote-test-client available ($(Get-RemoteTestClientBuildCommand))" $haveClient

$pc = $null
$tag = [guid]::NewGuid().ToString('N').Substring(0, 6)
$pre = "T3265PRE$tag"
$fromA = "T3265AAA$tag"
$fromB = "T3265BBB$tag"

"== A: window A opens a session-backed pane"
$r = Ghoz @('+new-window', '--target=t3265a')
Assert "A +new-window exit 0" ($r.ExitCode -eq 0)
$term = $null
$deadline = (Get-Date).AddSeconds(30)
do {
    $term = Get-WindowTerminal 't3265a'
    if ($term -and $term.session_id) { break }
    Start-Sleep -Milliseconds 500
} while ((Get-Date) -lt $deadline)
Assert-GhozttyIsolated -Exe $Exe
$sid = if ($term) { [string]$term.session_id } else { '' }
$paneA = if ($term) { [string]$term.id } else { '' }
Assert "A the pane is bound to an agent session ($sid)" (-not [string]::IsNullOrEmpty($sid))
Assert "A the pane has an id ($paneA)" (-not [string]::IsNullOrEmpty($paneA))

[void](Ghoz @('+send-keys', "--target=$paneA", 'echo', 'Space', $pre, 'Enter'))
# echo-marker: needs TWO sightings - the typed line's echo plus the shell's printed output
$seenPre = Wait-PaneCount $paneA $pre 2 20
Assert "A window A's shell ran the PRE marker (positive control)" ($null -ne $seenPre)
$preNotice = Read-Pane $paneA
Assert "A no 'Session opened elsewhere' before anything takes it" (-not $preNotice.Contains('Session opened elsewhere'))

if (-not ($haveClient -and $sid -and $paneA)) {
    "SETUP FAIL: no session-backed pane or no client; sections B-D not run"
} else {
    "== B: window B attaches the same session"
    $pipe = "\\.\pipe\$(Get-LocalAgentPipeName)"
    $clientOut = Join-Path $tmp 'b.out'
    $clientErr = Join-Path $tmp 'b.err'
    $pc = Start-Process -FilePath $ClientExe -WindowStyle Hidden -PassThru `
        -ArgumentList "--pipe=$pipe --attach=$sid --exec `"echo $fromB`" --timeout 15" `
        -RedirectStandardOutput $clientOut -RedirectStandardError $clientErr
    $null = $pc.Handle
    $attached = $false
    $deadline = (Get-Date).AddSeconds(20)
    do {
        if ((Test-Path $clientErr) -and ((Get-Content $clientErr -Raw) -match 'attached: id=\S+ status=alive')) { $attached = $true; break }
        if ($pc.HasExited) { break }
        Start-Sleep -Milliseconds 200
    } while ((Get-Date) -lt $deadline)
    Assert "B window B's ATTACH was answered alive" $attached

    $noticeText = Wait-PaneText $paneA 'Session opened elsewhere' 12
    $hasNotice = ($null -ne $noticeText)
    if ($NegativeControl) {
        Assert "B (negative control) an agent without session_taken leaves window A untold" (-not $hasNotice)
    } else {
        Assert "B window A's pane says 'Session opened elsewhere'" $hasNotice
    }

    "== C: window A's typing never reaches the shell; window B's does"
    [void](Ghoz @('+send-keys', "--target=$paneA", 'echo', 'Space', $fromA, 'Enter'))
    if (-not $pc.WaitForExit(75000)) { Stop-Process -Id $pc.Id -Force -ErrorAction SilentlyContinue }
    $bText = if (Test-Path $clientOut) { Get-Content $clientOut -Raw } else { '' }
    $bErr = if (Test-Path $clientErr) { Get-Content $clientErr -Raw } else { '' }
    "  client stderr: $(($bErr -split "`r?`n" | Where-Object { $_ }) -join ' | ')"
    Assert "B window B's replay carries window A's PRE marker (same shell)" ((Count-Of $bText $pre) -ge 1)
    Assert "C window B's typed marker ran in the shell" ((Count-Of $bText $fromB) -ge 2)
    Assert "C window A's marker typed after the take never reached the shell" ((Count-Of $bText $fromA) -eq 0)

    "== D: window A does not show window B's output"
    $aText = Read-Pane $paneA
    Assert "D window A's pane never printed window B's marker" ((Count-Of $aText $fromB) -eq 0)
}

"== teardown"
Reset-GhozttyTestState -Exe $Exe -SettleMs 1000 | Out-Null
if ($pc -and -not $pc.HasExited) { Stop-Process -Id $pc.Id -Force -ErrorAction SilentlyContinue }
Remove-Item Env:\GHOSTTY_AGENT_SUPPRESS_CAPS -ErrorAction SilentlyContinue
Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue
Remove-TestDesktop | Out-Null

} 2>&1 | Tee-Object -FilePath $transcript

""
Complete-TestBody
if ($script:failures -eq 0 -and -not $NegativeControl) {
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $repo 'scripts\guard-due.ps1') `
        update -Guard session-taken -Repo $repo 2>&1 | ForEach-Object { "  $_" }
}
exit (Complete-TestTranscript -Name 'session-taken' -Path $transcript `
        -Label 'T3265 ACCEPTANCE' -Pass $script:passes -Fail $script:failures).Code
