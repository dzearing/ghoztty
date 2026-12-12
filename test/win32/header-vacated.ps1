# T4295 acceptance: a pane header that a layout moved leaves no copy of
# itself in the window's own surface, under the pane that now stands there.
#
# THE DEFECT. In the flat pane style the headers are the top-level window's
# own GDI paint and the panes are child windows over it. A layout that moves
# a header (here: the lower pane closes, so the upper one grows over where the
# lower one's header was) used to leave the old band in the window's surface,
# where `WS_CLIPCHILDREN` keeps every later paint off it. It is invisible
# until a pane's picture lags its window: the frame lab filmed a divider drag
# (2026-12-11) showing an old header's right end - close x and all - in the
# sliver beside the divider, at a height no header had been at since the
# scene was laid out. The gutters had the same defect (T2418); the fix gives
# the header bands the same record and the same clear.
#
# ORACLE. The window's own surface, read with the composition chrome OFF
# (`GHOZTTY_COMP_CHROME=0`), so the synchronous capture is the GDI surface the
# panes stand over. After the close, the rows where the lower pane's header
# was are scanned across the middle of the grown pane: pixels in the header's
# colour (sampled from the header the window shows now - the closed pane was
# focused, so its band wore the same focused lift) are a stale band.
#
# Claims:
#   A) the product clears it: no header-coloured run in the old band's rows
#   B) the positive control (`GHOZTTY_KEEP_VACATED_GUTTERS=1`, which since
#      T4295 keeps the old header bands as well as the old gutters) DOES leave
#      one there - the oracle sees a stale band when there is one
#
# -NegativeControl runs the product leg with the keep knob as well, so claim A
# must fail.
#
# Runs on the BACKGROUND test desktop; only touches ghoztty processes running
# from this repo's zig-out*.
#
#   powershell -NoProfile -File test\win32\header-vacated.ps1
param([string]$ExePath, [switch]$NegativeControl, [switch]$Interactive)

. (Join-Path $PSScriptRoot 'lib\CleanSlate.ps1')
$ErrorActionPreference = 'Stop'
$repo = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
$exe = Join-Path $repo 'zig-out\bin\ghoztty.exe'
if (-not (Test-Path $exe)) { $exe = 'D:\git\ghoztty\zig-out\bin\ghoztty.exe' }
if ($ExePath) { $exe = $ExePath }
$env:GHOZTTY_PIPE_SUFFIX = "-hvac$PID"
# The GDI surface is the subject: the synchronous capture reads it only with
# the composition chrome off (TestDesktop.ps1, Get-TestChromePixels).
$env:GHOZTTY_COMP_CHROME = '0'
$errlog = Join-Path $env:TEMP "ghoztty-header-vacated-stderr-$PID.log"

. (Join-Path $PSScriptRoot 'lib\BuildMode.ps1')
Assert-GhozttyIsolatedBuild -Exe $exe | Out-Null
. (Join-Path $PSScriptRoot 'lib\TestDesktop.ps1')
. (Join-Path $PSScriptRoot 'lib\TestScore.ps1')

$script:pass = 0
$script:fail = 0
function Assert([bool]$cond, [string]$label) {
    if ($cond) { $script:pass++; Write-Host "PASS  $label" }
    else { $script:fail++; Write-Host "FAIL  $label" -ForegroundColor Red }
}

function Stop-RepoInstances {
    [void](Stop-RepoGhoztty -Exe $exe -SettleMs 800)
}

# Every terminal leaf of the top window, in SCREEN coordinates, top-down.
function Get-PaneBoxes([IntPtr]$top) {
    $all = @(Get-TestChildWindows -Window $top -Class 'GhozttyTerminal' | Where-Object Visible)
    return , @($all | Sort-Object Top)
}

function Wait-PaneCount([IntPtr]$top, [int]$Count, [double]$Seconds = 8) {
    $deadline = (Get-Date).AddSeconds($Seconds)
    $boxes = @()
    while ((Get-Date) -lt $deadline) {
        $boxes = Get-PaneBoxes $top
        if ($boxes.Count -eq $Count) { return , $boxes }
        Start-Sleep -Milliseconds 200
    }
    return , $boxes
}

# One leg: split down, note where the lower pane's header is, close the lower
# pane, then count header-coloured pixels left in those rows under the pane
# that grew over them.
function Invoke-Leg([bool]$Keep, [string]$Name) {
    if ($Keep) { $env:GHOZTTY_KEEP_VACATED_GUTTERS = '1' } else { Remove-Item Env:\GHOZTTY_KEEP_VACATED_GUTTERS -ErrorAction SilentlyContinue }
    try {
        $argv = @(
            '--config-default-files=false',
            '--session-persistence=false',
            '--confirm-close-surface=false',
            '--macos-pane-style=flat',
            '--background=#202830')
        $sp = @{ Exe = $exe; Arguments = $argv }
        if (-not $ExePath) { $sp.StdErr = $errlog }
        $app = Start-OnTestDesktop @sp
    } finally { Remove-Item Env:\GHOZTTY_KEEP_VACATED_GUTTERS -ErrorAction SilentlyContinue }
    if ($app.Process -and $app.Process.HasExited) { Write-TestAssertedNothing -Reason "$Name : GUI died at launch" }
    $top = Wait-TestWindow -ProcessId ([int]$app.Pid) -Class 'GhozttyWindow'
    if ($top -eq [IntPtr]::Zero) { Write-TestAssertedNothing -Reason "$Name : top window not found" }
    Set-TestWindowSize -Window $top -Width 1200 -Height 800 | Out-Null
    Start-Sleep -Milliseconds 500  # settle: the resize relayout lands on the app loop, unobservable from here before the split
    & $exe +split --direction=down --name=hvlower | Out-Null
    $boxes = Wait-PaneCount $top 2
    if ($boxes.Count -ne 2) { Write-TestAssertedNothing -Reason "$Name : the split never produced two panes" }
    Start-Sleep -Milliseconds 800  # settle: the split's placement pass and the header paint behind it
    $boxes = Get-PaneBoxes $top
    $upper = $boxes[0]; $lower = $boxes[1]
    $dpi = Get-TestWindowDpi -Window $top
    $band = [int][math]::Round(30.0 * ($dpi / 96.0), [MidpointRounding]::AwayFromZero)
    # The lower pane's header band: the rows straight above its terminal.
    $bandTop = $lower.Top - $band
    $bandBottom = $lower.Top
    # The header's colour, read off the lower header while it is still there
    # (it is the focused pane: the split put the caret in it).
    $shot = Get-TestChromePixels -Window $top -AllowUniform
    try {
        $hdr = Get-TestPixel -Shot $shot -X ([int]($lower.Left + $lower.Width / 3)) -Y ([int]($bandTop + 4)) -ChildOk
    } finally { Close-TestWindowPixels $shot }
    Write-Host "      $Name : lower pane at y=$($lower.Top), band $bandTop..$bandBottom, header rgb $($hdr.R),$($hdr.G),$($hdr.B)"

    & $exe +close --target=hvlower | Out-Null
    $boxes = Wait-PaneCount $top 1
    if ($boxes.Count -ne 1) { Write-TestAssertedNothing -Reason "$Name : the lower pane never closed" }
    Start-Sleep -Milliseconds 800  # settle: the close's layout pass and its clears
    $grown = $boxes[0]
    $covers = $grown.Top -le $bandTop -and $grown.Bottom -ge $bandBottom

    $stale = 0; $read = 0
    $shot = Get-TestChromePixels -Window $top -AllowUniform
    try {
        $y0 = $bandTop + 3; $y1 = $bandBottom - 3
        $x0 = [int]($grown.Left + $grown.Width * 0.2); $x1 = [int]($grown.Left + $grown.Width * 0.8)
        for ($y = $y0; $y -lt $y1; $y += 4) {
            for ($x = $x0; $x -lt $x1; $x += 6) {
                $p = Get-TestPixel -Shot $shot -X $x -Y $y -ChildOk
                if ($null -eq $p) { continue }
                $read++
                if ([math]::Abs($p.R - $hdr.R) + [math]::Abs($p.G - $hdr.G) + [math]::Abs($p.B - $hdr.B) -le 6) { $stale++ }
            }
        }
    } finally { Close-TestWindowPixels $shot }
    Stop-RepoInstances
    return [pscustomobject]@{ Covers = $covers; Stale = $stale; Read = $read; Hdr = $hdr }
}

Stop-RepoInstances
Remove-Item (Get-GhozttySessionLayoutPath -Root $env:LOCALAPPDATA) -Force -ErrorAction SilentlyContinue
Remove-Item $errlog -ErrorAction SilentlyContinue

Start-TestForegroundWatch
$td = New-TestDesktop -Interactive:$Interactive
try {
    if ($NegativeControl) { Write-Host 'NEGATIVE CONTROL: the product leg keeps its old header bands too - claim A MUST fail' }

    $ctl = Invoke-Leg -Keep $true -Name 'control'
    Assert $ctl.Covers 'setup (control): the upper pane grew over the closed pane''s header band'
    Assert ($ctl.Read -gt 0) "setup (control): the band's rows were read ($($ctl.Read) samples)"
    Assert ($ctl.Stale -gt 0) "B: with the old bands kept, the oracle sees the stale header under the pane ($($ctl.Stale) of $($ctl.Read) samples in the header's colour)"

    $prod = Invoke-Leg -Keep ([bool]$NegativeControl) -Name 'product'
    Assert $prod.Covers 'setup (product): the upper pane grew over the closed pane''s header band'
    Assert ($prod.Read -gt 0) "setup (product): the band's rows were read ($($prod.Read) samples)"
    Assert ($prod.Stale -eq 0) "A: the old header band is cleared from under the pane ($($prod.Stale) of $($prod.Read) samples in the header's colour)"

    Complete-TestBody
} finally {
    if ($td) { Remove-TestDesktop -Desktop $td }
    Stop-RepoInstances
    Remove-Item Env:\GHOZTTY_COMP_CHROME -ErrorAction SilentlyContinue
}

$fgSeen = @(Stop-TestForegroundWatch)
$launched = @(Get-TestLaunchedPids)
$leaked = @($fgSeen | Where-Object { $launched -contains $_ })
Assert ($fgSeen.Count -gt 0) 'the foreground watcher actually sampled (negative control)'
Assert ($leaked.Count -eq 0) 'no test-desktop app ever became foreground on the interactive desktop'

if ($script:fail -eq 0 -and -not $NegativeControl) {
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $repo 'scripts\guard-due.ps1') `
        update -Guard header-vacated -Repo $repo 2>&1 | ForEach-Object { "  $_" }
}

Write-Host ''
Write-TestVerdict -Label 'T4295 HEADER VACATED' -Pass $script:pass -Fail $script:fail
