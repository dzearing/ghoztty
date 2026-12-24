# T4580/T4581 acceptance: a split arrives in two beats (Mac 9bc4487641,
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
# Section A, Animation effects on:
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
#   A6) the fade DWM was handed is Mac's: 0.32 s (280-360 ms), from 0 to 1,
#       eased OUT - most of the change in the first half (the declared curve
#       read back at a quarter and a half: `pane arrival fade curve:`). The
#       composed pixels cannot be sampled on the background desktop
#       (CopyFromScreen is dead there), so the curve the compositor runs is
#       read where it is declared.
#   A7) the new pane never slides: from the first sample its window exists
#       to rest, its rectangle is the one it rests at (within 1 px).
#
# Section B, Animation effects off (the Remote Desktop seam turns in-window
# motion off, the same switch as Settings > Animation effects): the pane is
# simply there -
#   B1) no arrival is planned or faded (no `pane arrival` line at all)
#   B2) the neighbour gives up its room without a glide: no glide lands
#       (`stack glide landing timer`, which run A logs as the control)
#   B3) two panes are on show, the new one at rest from its first sample
#
# -NegativeControl skips the hold (`GHOZTTY_TEST_NO_ARRIVAL_HOLD`, Debug
# builds only): the new pane shows at once while the room is made, the answer
# before T4580. A2, A3 and A6 MUST fail.
# -NoGlideControl sets the glide to 0 ms (no glide, the answer before T4580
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
    [switch]$NoGlideControl,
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
$slideMs = if ($NoGlideControl) { 0 } else { 1500 }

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
function Get-Panes([IntPtr]$top) { return @(Get-TestChildWindows -Window $top -Class 'GhozttyTerminal' | Sort-Object Left) }
# The first line index in $lines matching $pattern at or after $from, else -1.
function Find-Line($lines, [string]$pattern, [int]$from = 0) {
    for ($i = $from; $i -lt $lines.Count; $i++) { if ($lines[$i] -match $pattern) { return $i } }
    return -1
}
function Get-RectKey($w) { return "$($w.Left),$($w.Top),$($w.Right),$($w.Bottom)" }
# Two rectangles within 1 px on every edge.
function Test-SameRect($a, $b) {
    return ([math]::Abs($a.Left - $b.Left) -le 1 -and [math]::Abs($a.Top - $b.Top) -le 1 -and
        [math]::Abs($a.Right - $b.Right) -le 1 -and [math]::Abs($a.Bottom - $b.Bottom) -le 1)
}

# Until `$Count` panes are on show and none has moved for half a second, or
# `$TimeoutMs`: the handshake for "the layout is at rest" before a sample
# starts and after it ends. Returns the panes it saw last.
function Wait-PanesAtRest([IntPtr]$top, [int]$Count, [int]$TimeoutMs = 10000) {
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $last = ''
    $still = 0
    $panes = @()
    while ($sw.ElapsedMilliseconds -lt $TimeoutMs) {
        $panes = @(Get-Panes $top | Where-Object Visible)
        $key = ($panes | ForEach-Object { Get-RectKey $_ }) -join ';'
        if ($panes.Count -eq $Count -and $key -eq $last) { $still++ } else { $still = 0 }
        $last = $key
        if ($still -ge 5) { break }
        Start-Sleep -Milliseconds 100
    }
    return $panes
}

# One run: launch on the test desktop, size to 1200 DIP with one pane, split
# right, and sample both panes' windows until the neighbour has landed. The
# result carries the log lines from the split on, the neighbour's right edge
# at every sample, and the new pane's rectangle at every sample it was on show.
function Invoke-SplitRun([string]$Tag) {
    $errlog = Join-Path $root "app-stderr-$Tag.log"
    $app = Start-OnTestDesktop -Exe $exe -Arguments @('--config-default-files=false', '--session-persistence=false') -StdErr $errlog
    $top = Wait-TestWindow -ProcessId $app.Pid -Class 'GhozttyWindow'
    if ($top -eq [IntPtr]::Zero) { Write-TestAssertedNothing -Reason "[$Tag] the app never opened a GhozttyWindow" }
    [void](Wait-PanesAtRest $top 1)
    $dpi = [int](Get-TestWindowDpi -Window $top)
    if ($dpi -le 0) { $dpi = 96 }
    $scale = $dpi / 96.0
    [void](Set-TestWindowPos -Window $top -X 0 -Y 0 -Width (Get-TestChromeDip -Dip 1200 -Scale $scale) -Height (Get-TestChromeDip -Dip 700 -Scale $scale))
    $one = @(Wait-PanesAtRest $top 1)
    if ($one.Count -ne 1) { Write-TestAssertedNothing -Reason "[$Tag] expected one pane before the split (got $($one.Count))" }
    $p = $one[0]
    $startRight = $p.Right

    $log0 = @(Get-Content -Path $errlog -ErrorAction SilentlyContinue).Count
    $sw = [Diagnostics.Stopwatch]::StartNew()
    & $exe +split --direction=right --name=n1 | Out-Null
    $rights = New-Object System.Collections.Generic.List[int]
    $newRects = New-Object System.Collections.Generic.List[object]
    # Until the neighbour has landed at its new size, or 20 s: on a loaded box
    # the split itself can come seconds late, and a fixed window then reads a
    # glide that has not started yet (2026-12-24).
    $landedAt = $null
    $quick = ($Tag -ne 'on') -or $NoGlideControl
    while ($sw.ElapsedMilliseconds -lt 20000) {
        $all = @(Get-Panes $top)
        $me = @($all | Where-Object { $_.Hwnd -eq $p.Hwnd })
        if ($me.Count -eq 1 -and $me[0].Visible) {
            $rights.Add([int]$me[0].Right)
            if ($null -eq $landedAt -and [math]::Abs($me[0].Right - $startRight) -gt (Get-TestChromeDip -Dip 200 -Scale $scale)) { $landedAt = $sw.ElapsedMilliseconds }
        }
        foreach ($n in @($all | Where-Object { $_.Hwnd -ne $p.Hwnd -and $_.Visible })) {
            $newRects.Add([pscustomobject]@{ Ms = $sw.ElapsedMilliseconds; Left = $n.Left; Top = $n.Top; Right = $n.Right; Bottom = $n.Bottom })
        }
        if ($null -ne $landedAt -and $sw.ElapsedMilliseconds -gt $landedAt + 600) { break }
        if ($quick -and $sw.ElapsedMilliseconds -gt 4000) { break }
        Start-Sleep -Milliseconds 15
    }
    [void](Wait-PanesAtRest $top 2 5000)
    $after = @(Get-Panes $top)
    $mine = @($after | Where-Object { $_.Hwnd -eq $p.Hwnd })
    $endRight = if ($mine.Count -eq 1) { $mine[0].Right } else { $startRight }
    $rest = @($after | Where-Object { $_.Hwnd -ne $p.Hwnd -and $_.Visible })
    $lines = @(Get-Content -Path $errlog -ErrorAction SilentlyContinue | Select-Object -Skip $log0)
    foreach ($l in @($lines | Where-Object { $_ -match 'pane arrival' })) { Say "      log: $($l.Trim())" }
    Stop-RepoInstances
    return [pscustomobject]@{
        Lines = $lines; Rights = $rights; NewRects = $newRects; Scale = $scale
        StartRight = $startRight; EndRight = $endRight; After = $after
        Rest = if ($rest.Count -eq 1) { $rest[0] } else { $null }
    }
}

# A7/B3: every sample of the new pane is at the rectangle it rests at.
function Get-SlidSamples($run) {
    if ($null -eq $run.Rest) { return @() }
    return @($run.NewRects | Where-Object { -not (Test-SameRect $_ $run.Rest) })
}

$saved = @{}
foreach ($k in 'LOCALAPPDATA', 'GHOSTTY_LOCAL_AGENT_BIN', 'GHOZTTY_PIPE_SUFFIX', 'GHOZTTY_STACK_SLIDE_MS',
    'GHOZTTY_PANE_ARRIVAL', 'GHOZTTY_TEST_NO_ARRIVAL_HOLD', 'GHOZTTY_TEST_REMOTE_SESSION_FILE') {
    $saved[$k] = [Environment]::GetEnvironmentVariable($k, 'Process')
}
$env:GHOZTTY_PIPE_SUFFIX = "-arrival$PID"
$env:GHOZTTY_STACK_SLIDE_MS = "$slideMs"
# Off by default until T4593; this harness is its subject.
$env:GHOZTTY_PANE_ARRIVAL = '1'
if ($NegativeControl) { $env:GHOZTTY_TEST_NO_ARRIVAL_HOLD = '1' }
else { Remove-Item env:GHOZTTY_TEST_NO_ARRIVAL_HOLD -ErrorAction SilentlyContinue }

Stop-RepoInstances
New-Item -ItemType Directory -Force $root | Out-Null
$tmp = Join-Path $root 'app'
New-Item -ItemType Directory -Force (Get-GhozttyAgentStateDir -Root $tmp) | Out-Null
$env:LOCALAPPDATA = $tmp
$env:GHOSTTY_LOCAL_AGENT_BIN = $agent
$remoteFile = Join-Path $root 'remote-session.txt'

Reset-TestBody
Start-TestForegroundWatch
$td = New-TestDesktop -Interactive:$Interactive

try {
    Assert (Test-Path $exe) 'ghoztty exe exists in zig-out'
    Assert (Test-Path $agent) 'ghoztty-agent exe exists in zig-out'
    [void](Assert-GhozttyIsolatedBuild -Exe $exe)
    if ($NegativeControl) { Say 'NEGATIVE CONTROL: the hold is skipped - A2, A3 and A6 MUST fail' }
    if ($NoGlideControl) { Say 'NEGATIVE CONTROL: the glide is 0 ms (no glide) - A2 and A4 MUST fail' }

    Say "== A: Animation effects on, one pane at 1200 DIP, split right, glide $slideMs ms"
    $run = Invoke-SplitRun -Tag 'on'
    $lines = $run.Lines
    $scale = $run.Scale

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

    $lo = [math]::Min($run.StartRight, $run.EndRight)
    $hi = [math]::Max($run.StartRight, $run.EndRight)
    $between = @($run.Rights | Where-Object { $_ -gt $lo -and $_ -lt $hi } | Sort-Object -Unique)
    Say ("      neighbour right edge {0} -> {1}; {2} samples, between: {3}" -f $run.StartRight, $run.EndRight, $run.Rights.Count, ($between -join ', '))
    Assert ($hi - $lo -gt (Get-TestChromeDip -Dip 200 -Scale $scale)) "A4: control - the neighbour gave up real room ($lo..$hi px)"
    $afterMs = if ($iRoom -ge 0 -and $lines[$iRoom] -match 'after_ms=(\d+)') { [int]$Matches[1] } else { -1 }
    # A third of the real glide, in the negative control too, so it has teeth.
    $minMs = 500
    Assert ($iWait -ge 0 -and ($between.Count -ge 2 -or $afterMs -ge $minMs)) "A4: the room is made by a glide, not a jump ($($between.Count) positions between; room made $afterMs ms after the plan, need $minMs+)"

    $iLanded = Find-Line $lines 'pane arrival shown at landing without a fade'
    $shown = @($run.After | Where-Object Visible)
    Assert ($iLanded -lt 0 -and $shown.Count -eq 2) "A5: no pane fell back to appearing at landing (line=$iLanded) and two panes are on show ($($shown.Count))"

    $iCurve = Find-Line $lines 'pane arrival fade curve: dur_ms=(\d+) q1=([\d.]+) mid=([\d.]+) end=([\d.]+)'
    $curveOk = $false
    $curveSay = 'no fade curve was declared'
    if ($iCurve -ge 0 -and $lines[$iCurve] -match 'dur_ms=(\d+) q1=([\d.]+) mid=([\d.]+) end=([\d.]+)') {
        $dur = [int]$Matches[1]
        $q1 = [double]::Parse($Matches[2], [Globalization.CultureInfo]::InvariantCulture)
        $mid = [double]::Parse($Matches[3], [Globalization.CultureInfo]::InvariantCulture)
        $end = [double]::Parse($Matches[4], [Globalization.CultureInfo]::InvariantCulture)
        # Ease-out: past half way by a quarter of the time, three quarters by
        # half of it (Mac's cubic reads 0.578 and 0.875; a linear ramp 0.25
        # and 0.5; an ease-in less still).
        $curveOk = ($dur -ge 280 -and $dur -le 360 -and $q1 -ge 0.45 -and $mid -ge 0.75 -and $mid -gt $q1 -and $end -ge 0.99)
        $curveSay = "dur=${dur}ms q1=$q1 mid=$mid end=$end"
    }
    Assert $curveOk "A6: the declared fade is a 0.32 s ease-out from 0 to 1 ($curveSay)"

    $slid = @(Get-SlidSamples $run)
    $restKey = if ($run.Rest) { Get-RectKey $run.Rest } else { 'none' }
    $firstKey = if ($run.NewRects.Count -gt 0) { Get-RectKey $run.NewRects[0] } else { 'none' }
    Assert ($null -ne $run.Rest -and $run.NewRects.Count -ge 3 -and $slid.Count -eq 0) "A7: the new pane never slides ($($run.NewRects.Count) samples, first $firstKey, rest $restKey, $($slid.Count) elsewhere)"

    Say '== B: Animation effects off (the Remote Desktop seam), split right'
    [IO.File]::WriteAllText($remoteFile, '1')
    $env:GHOZTTY_TEST_REMOTE_SESSION_FILE = $remoteFile
    $off = Invoke-SplitRun -Tag 'off'
    Remove-Item env:GHOZTTY_TEST_REMOTE_SESSION_FILE -ErrorAction SilentlyContinue
    $arrivalLines = @($off.Lines | Where-Object { $_ -match 'pane arrival' })
    Assert ($arrivalLines.Count -eq 0) "B1: with effects off no arrival is planned or faded ($($arrivalLines.Count) pane arrival lines)"
    # A landed glide logs its landing once (`reportGlideMoves`); run A's line
    # is the control that the oracle can read one at all.
    $glideOn = @($run.Lines | Where-Object { $_ -match 'stack glide landing timer' }).Count
    $glideOff = @($off.Lines | Where-Object { $_ -match 'stack glide landing timer' }).Count
    $lo = [math]::Min($off.StartRight, $off.EndRight)
    $hi = [math]::Max($off.StartRight, $off.EndRight)
    Assert ($glideOn -ge 1 -and $glideOff -eq 0 -and $hi - $lo -gt (Get-TestChromeDip -Dip 200 -Scale $off.Scale)) "B2: the neighbour gave up its room without a glide ($lo..$hi px; glides landed: effects on $glideOn, off $glideOff)"
    $slidOff = @(Get-SlidSamples $off)
    $shownOff = @($off.After | Where-Object Visible)
    Assert ($shownOff.Count -eq 2 -and $off.NewRects.Count -ge 1 -and $slidOff.Count -eq 0) "B3: the new pane is simply there ($($shownOff.Count) on show, $($off.NewRects.Count) samples, $($slidOff.Count) away from its rest)"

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
    foreach ($k in $saved.Keys) { [Environment]::SetEnvironmentVariable($k, $saved[$k], 'Process') }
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

if ($script:fail -eq 0 -and -not $NegativeControl -and -not $NoGlideControl) {
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $repo 'scripts\guard-due.ps1') `
        update -Guard pane-arrival-fade -Repo $repo 2>&1 | ForEach-Object { Say "  $_" }
}

Say ''
Write-TestVerdict -Label 'T4580 PANE ARRIVAL FADE' -Pass $script:pass -Fail $script:fail
