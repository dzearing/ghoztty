# T4580 acceptance: a split arrives in two beats (Mac 9bc4487641,
# `PaneStackState.arrivals` / `PaneStageView.arrivalOpacity`).
#
# THE CLAIM. Before T4580 a split snapped: the pane beside it jumped to its
# new size and the new pane appeared at once. `planStackSlide` now sees a
# pane new to the tab (`pane_arrival.arrivals`) and glides the neighbour
# aside like a run change, while the new pane waits at opacity 0 at its own
# place (`pane_arrival_comp.note` / `adopted`). Once every other card is
# within 4 DIP of its place (`roomMade`), the new pane's 0.32s ease-out fade
# is declared to the compositor (`pane_arrival_comp.tick`).
#
# Layout: one pane at 1200 DIP; `+split --direction=right` brings the second.
# The glide is stretched to 1.5 s (`GHOZTTY_STACK_SLIDE_MS`) so the sampler
# sees the neighbour in motion and the log order is unambiguous.
#
# Claims:
#   A1) the split plans an arrival: the debug log reads `pane arrival waits
#       for room: arriving=1`
#   A2) the new pane is held unseen before its fade: its visual is held at
#       opacity 0 (`held=1`, or `visual adopted: fading=false` when its visual
#       came after the plan) before `room made`
#   A3) the fade is declared to the compositor once the room is made
#       (`declared=1`, or `visual adopted: fading=true` for a visual that came
#       after the room was made)
#   A4) the neighbour glided rather than jumped: its window's right edge is
#       seen at 2+ positions strictly between where it started and where it
#       settles - or, carried at its old size (a split resizes it, so its
#       window holds its size until it lands), the room is made at least a
#       third of the glide after the plan (`after_ms=` on `room made`)
#   A5) nothing fell back to appearing at landing (`shown at landing without
#       a fade` never logs), and two panes are on show at rest
#
# -NegativeControl sets the glide to 0 ms (no glide, the answer before T4580
# for a split): A2 and A4 MUST fail (observed 2026-12-24: the room reads made
# 45 ms after the plan, before the new pane had a visual to hold).
#
# Hermetic: per-run LOCALAPPDATA, per-run agent binary override, a private IPC
# pipe suffix, and it only ever kills ghoztty processes launched from this
# repo's zig-out. Runs on the BACKGROUND test desktop.
#
#   powershell -NoProfile -File test\win32\pane-arrival-fade.ps1
param(
    [string]$ExePath,
    [string]$AgentExe,
    [switch]$NegativeControl,
    [switch]$Interactive
)

. (Join-Path $PSScriptRoot 'lib\CleanSlate.ps1')
$ErrorActionPreference = 'Continue'
$repo = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
$exe = Join-Path $repo 'zig-out\bin\ghoztty.exe'
if ($ExePath) { $exe = $ExePath }
$agent = Join-Path $repo 'zig-out\bin\ghoztty-agent.exe'
if ($AgentExe) { $agent = $AgentExe }

$script:pass = 0
$script:fail = 0
$root = Join-Path $env:TEMP "ghoztty-pane-arrival-fade-$PID"
$script:errlog = Join-Path $root 'app-stderr.log'
$slideMs = if ($NegativeControl) { 0 } else { 1500 }

. (Join-Path $PSScriptRoot 'lib\TestDesktop.ps1')
. (Join-Path $PSScriptRoot 'lib\BuildMode.ps1')
. (Join-Path $PSScriptRoot 'lib\TestScore.ps1')
. (Join-Path $PSScriptRoot 'lib\ChromeGeometry.ps1')

function Assert([bool]$cond, [string]$label) {
    if ($cond) { $script:pass++; Write-Host "PASS  $label" }
    else { $script:fail++; Write-Host "FAIL  $label" -ForegroundColor Red }
}
function Say($m) { Write-Host $m }
function Stop-RepoInstances { [void](Stop-RepoGhoztty -Exe $exe -SettleMs 700) }
function Get-LogLines([int]$from) { return @(Get-Content -Path $script:errlog -ErrorAction SilentlyContinue | Select-Object -Skip $from) }
function Get-Panes([IntPtr]$top) { return @(Get-TestChildWindows -Window $top -Class 'GhozttyTerminal' | Sort-Object Left) }
# The first line index in $lines matching $pattern at or after $from, else -1.
function Find-Line($lines, [string]$pattern, [int]$from = 0) {
    for ($i = $from; $i -lt $lines.Count; $i++) { if ($lines[$i] -match $pattern) { return $i } }
    return -1
}

$savedLocalAppData = $env:LOCALAPPDATA
$savedAgentBin = $env:GHOSTTY_LOCAL_AGENT_BIN
$savedPipe = $env:GHOZTTY_PIPE_SUFFIX
$savedSlide = $env:GHOZTTY_STACK_SLIDE_MS
$savedArrival = $env:GHOZTTY_PANE_ARRIVAL
$env:GHOZTTY_PIPE_SUFFIX = "-arrival$PID"
$env:GHOZTTY_STACK_SLIDE_MS = "$slideMs"
# Off by default until T4593; this harness is its subject.
$env:GHOZTTY_PANE_ARRIVAL = '1'

Stop-RepoInstances
New-Item -ItemType Directory -Force $root | Out-Null
$tmp = Join-Path $root 'app'
New-Item -ItemType Directory -Force (Get-GhozttyAgentStateDir -Root $tmp) | Out-Null
$env:LOCALAPPDATA = $tmp
$env:GHOSTTY_LOCAL_AGENT_BIN = $agent

Reset-TestBody
Start-TestForegroundWatch
$td = New-TestDesktop -Interactive:$Interactive

try {
    Assert (Test-Path $exe) 'ghoztty exe exists in zig-out'
    Assert (Test-Path $agent) 'ghoztty-agent exe exists in zig-out'
    [void](Assert-GhozttyIsolatedBuild -Exe $exe)
    if ($NegativeControl) { Say 'NEGATIVE CONTROL: the glide is 0 ms (no glide) - A2 and A4 MUST fail' }

    Say "== setup: one pane at 1200 DIP, glide $slideMs ms"
    $app = Start-OnTestDesktop -Exe $exe -Arguments @('--config-default-files=false', '--session-persistence=false') -StdErr $script:errlog
    $top = Wait-TestWindow -ProcessId $app.Pid -Class 'GhozttyWindow'
    if ($top -eq [IntPtr]::Zero) { Write-TestAssertedNothing -Reason 'the app never opened a GhozttyWindow' }
    Start-Sleep -Milliseconds 800
    $dpi = [int](Get-TestWindowDpi -Window $top)
    if ($dpi -le 0) { $dpi = 96 }
    $scale = $dpi / 96.0
    [void](Set-TestWindowPos -Window $top -X 0 -Y 0 -Width (Get-TestChromeDip -Dip 1200 -Scale $scale) -Height (Get-TestChromeDip -Dip 700 -Scale $scale))
    Start-Sleep -Seconds 2
    $one = @(Get-Panes $top)
    if ($one.Count -ne 1) { Write-TestAssertedNothing -Reason "expected one pane before the split (got $($one.Count))" }
    $p = $one[0]
    $startRight = $p.Right

    Say '== split and watch'
    $log0 = @(Get-Content -Path $script:errlog -ErrorAction SilentlyContinue).Count
    $sw = [Diagnostics.Stopwatch]::StartNew()
    & $exe +split --direction=right --name=n1 | Out-Null
    $rights = New-Object System.Collections.Generic.List[int]
    # Until the neighbour has landed at its new size, or 20 s: on a loaded box
    # the split itself can come seconds late, and a fixed window then reads a
    # glide that has not started yet (2026-12-24).
    $landedAt = $null
    while ($sw.ElapsedMilliseconds -lt 20000) {
        $me = @(Get-Panes $top | Where-Object { $_.Hwnd -eq $p.Hwnd })
        if ($me.Count -eq 1 -and $me[0].Visible) {
            $rights.Add([int]$me[0].Right)
            if ($null -eq $landedAt -and [math]::Abs($me[0].Right - $startRight) -gt (Get-TestChromeDip -Dip 200 -Scale $scale)) { $landedAt = $sw.ElapsedMilliseconds }
        }
        if ($null -ne $landedAt -and $sw.ElapsedMilliseconds -gt $landedAt + 600) { break }
        if ($NegativeControl -and $sw.ElapsedMilliseconds -gt 4000) { break }
        Start-Sleep -Milliseconds 15
    }
    Start-Sleep -Milliseconds 500
    $after = @(Get-Panes $top)
    $mine = @($after | Where-Object { $_.Hwnd -eq $p.Hwnd })
    $endRight = if ($mine.Count -eq 1) { $mine[0].Right } else { $startRight }
    $lines = Get-LogLines $log0
    foreach ($l in @($lines | Where-Object { $_ -match 'pane arrival' })) { Say "      log: $($l.Trim())" }

    $iWait = Find-Line $lines 'pane arrival waits for room: arriving=1'
    Assert ($iWait -ge 0) 'A1: the split plans an arrival (pane arrival waits for room: arriving=1)'

    $iRoom = Find-Line $lines 'pane arrival room made: fades begin started=(\d+) declared=(\d+)' ([math]::Max(0, $iWait))
    $declared = if ($iRoom -ge 0 -and $lines[$iRoom] -match 'declared=(\d+)') { [int]$Matches[1] } else { 0 }
    $heldAtPlan = ($iWait -ge 0 -and $lines[$iWait] -match 'held=1')
    $iAdoptHeld = Find-Line $lines 'pane arrival visual adopted: fading=false' ([math]::Max(0, $iWait))
    $heldEarly = $heldAtPlan -or ($iAdoptHeld -ge 0 -and ($iRoom -lt 0 -or $iAdoptHeld -lt $iRoom))
    Assert ($iWait -ge 0 -and $heldEarly) "A2: the new pane's visual is held at opacity 0 before the room is made (held at plan=$heldAtPlan, adopted-held line=$iAdoptHeld, room line=$iRoom)"

    $iAdoptFade = Find-Line $lines 'pane arrival visual adopted: fading=true' ([math]::Max(0, $iWait))
    Assert ($iRoom -ge 0 -and ($declared -ge 1 -or $iAdoptFade -ge 0)) "A3: the fade is declared to the compositor once the room is made (declared=$declared, adopted-fading line=$iAdoptFade)"

    $lo = [math]::Min($startRight, $endRight)
    $hi = [math]::Max($startRight, $endRight)
    $between = @($rights | Where-Object { $_ -gt $lo -and $_ -lt $hi } | Sort-Object -Unique)
    Say ("      neighbour right edge {0} -> {1}; {2} samples, between: {3}" -f $startRight, $endRight, $rights.Count, ($between -join ', '))
    Assert ($hi - $lo -gt (Get-TestChromeDip -Dip 200 -Scale $scale)) "A4: control - the neighbour gave up real room ($lo..$hi px)"
    $afterMs = if ($iRoom -ge 0 -and $lines[$iRoom] -match 'after_ms=(\d+)') { [int]$Matches[1] } else { -1 }
    # A third of the real glide, in the negative control too, so it has teeth.
    $minMs = 500
    Assert ($iWait -ge 0 -and ($between.Count -ge 2 -or $afterMs -ge $minMs)) "A4: the room is made by a glide, not a jump ($($between.Count) positions between; room made $afterMs ms after the plan, need $minMs+)"

    $iLanded = Find-Line $lines 'pane arrival shown at landing without a fade'
    $shown = @($after | Where-Object Visible)
    Assert ($iLanded -lt 0 -and $shown.Count -eq 2) "A5: no pane fell back to appearing at landing (line=$iLanded) and two panes are on show ($($shown.Count))"

    Complete-TestBody
} catch {
    $script:fail++
    Say "FAIL  script terminated: $($_.Exception.Message)"
    Say "      at $($_.InvocationInfo.ScriptLineNumber): $($_.InvocationInfo.Line.Trim())"
} finally {
    Say '== cleanup'
    foreach ($r in @($script:GhozttyTestDesktopLaunches)) { if ($r) { $r.Killed = $true } }
    Remove-TestDesktop
    Stop-RepoInstances
    $env:LOCALAPPDATA = $savedLocalAppData
    if ($null -ne $savedAgentBin) { $env:GHOSTTY_LOCAL_AGENT_BIN = $savedAgentBin }
    else { Remove-Item env:GHOSTTY_LOCAL_AGENT_BIN -ErrorAction SilentlyContinue }
    $env:GHOZTTY_PIPE_SUFFIX = $savedPipe
    if ($null -ne $savedSlide) { $env:GHOZTTY_STACK_SLIDE_MS = $savedSlide }
    else { Remove-Item env:GHOZTTY_STACK_SLIDE_MS -ErrorAction SilentlyContinue }
    if ($null -ne $savedArrival) { $env:GHOZTTY_PANE_ARRIVAL = $savedArrival }
    else { Remove-Item env:GHOZTTY_PANE_ARRIVAL -ErrorAction SilentlyContinue }
    if ($script:fail -eq 0) { Remove-Item -Recurse -Force $root -ErrorAction SilentlyContinue }
    else { Say "artifacts preserved at $root" }
}

$fgSeen = @(Stop-TestForegroundWatch)
if (-not $Interactive -and $env:GHOZTTY_TEST_INTERACTIVE -ne '1') {
    $launched = @(Get-TestLaunchedPids)
    Assert ($fgSeen.Count -gt 0) 'Z1 the foreground watcher actually sampled (negative control)'
    $leaked = @($launched | Where-Object { $fgSeen -contains $_ })
    Assert ($leaked.Count -eq 0) 'Z2 no test-desktop app ever became foreground on the interactive desktop'
}

if ($script:fail -eq 0 -and -not $NegativeControl) {
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $repo 'scripts\guard-due.ps1') `
        update -Guard pane-arrival-fade -Repo $repo 2>&1 | ForEach-Object { Say "  $_" }
}

Say ''
Write-TestVerdict -Label 'T4580 PANE ARRIVAL FADE' -Pass $script:pass -Fail $script:fail
