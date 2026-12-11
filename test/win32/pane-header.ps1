# T4273 acceptance: every pane wears a HEADER (Mac v1.58.0 `PaneHeaderBar`,
# e7db2f5264), on by default behind `macos-pane-header`.
#
# THE GAP. Mac puts a 30pt band on top of every pane card: the pane's kind
# glyph, its name with the directory dim beside it, and a close button. The
# band is real layout space, it is the pane's drag handle, a click on it
# focuses the pane and its close button closes the pane like Ctrl+Shift+W.
# Before T4273 the Windows panes had no header outside rearrange mode.
#
# ORACLE. Geometry and focus, not pixels (the rearrange-header.ps1 choice):
# a header that takes real layout space is a pane child window whose top moved
# DOWN by the band and whose height shrank by the same number - a band merely
# painted over the terminal moves nothing and reads here as a failure. The
# comparison baseline is a second launch with `--macos-pane-header=false`, the
# same window size and the same split, so every pixel of movement is the
# header's.
#
# Claims:
#   A) with the header on (the DEFAULT - no flag passed), EVERY pane sits
#      lower than with it off, by the same amount
#   B) that amount is the 30 DIP band at this monitor's scale
#   C) each pane keeps its width and loses exactly the band off its height
#   D) rearrange mode grows no second header over it: entering the mode
#      moves no pane (Mac: "with the header on, rearrange mode needs no header
#      of its own")
#   E) a click (press and release, no travel) on the UPPER pane's header
#      focuses that pane - the caret was in the lower one, which the split
#      created
#   F) a press on the LOWER pane's close button closes that pane, and only it
#
# -NegativeControl launches the "header on" run with `--macos-pane-header=false`
# too, so claim A must fail; it is how a run proves the oracle discriminates.
#
# Runs on the BACKGROUND test desktop, so it never takes the user's
# foreground - asserted at the end, not assumed. Only touches ghoztty
# processes running from this repo's zig-out*.
#
#   powershell -NoProfile -File test\win32\pane-header.ps1
param([string]$ExePath, [switch]$NegativeControl, [switch]$Interactive)

. (Join-Path $PSScriptRoot 'lib\CleanSlate.ps1')
$ErrorActionPreference = 'Stop'
$repo = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
$exe = Join-Path $repo 'zig-out\bin\ghoztty.exe'
if (-not (Test-Path $exe)) { $exe = 'D:\git\ghoztty\zig-out\bin\ghoztty.exe' }
if ($ExePath) { $exe = $ExePath }
$env:GHOZTTY_PIPE_SUFFIX = "-phdr$PID"
$errlog = Join-Path $env:TEMP "ghoztty-pane-header-stderr-$PID.log"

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

# Every terminal leaf of the top window, in the window's CLIENT coordinates,
# ordered top-down so the same pane is index 0 in every sample. Unary comma:
# a one-element array would otherwise unroll to a scalar.
function Get-PaneBoxes([IntPtr]$top) {
    $c = Get-TestWindowRect -Window $top -Client
    $all = @(Get-TestChildWindows -Window $top -Class 'GhozttyTerminal' |
        Where-Object Visible | ForEach-Object {
            [pscustomobject]@{
                Hwnd = [int64]$_.Hwnd
                Left = $_.Left - $c.Left; Top = $_.Top - $c.Top
                Width = $_.Width; Height = $_.Height
            }
        })
    return , @($all | Sort-Object Top)
}

function Wait-PaneCount([IntPtr]$top, [int]$Count, [double]$Seconds = 6) {
    $deadline = (Get-Date).AddSeconds($Seconds)
    $boxes = @()
    while ((Get-Date) -lt $deadline) {
        $boxes = Get-PaneBoxes $top
        if ($boxes.Count -eq $Count) { return , $boxes }
        Start-Sleep -Milliseconds 200
    }
    return , $boxes
}

# One launch: a 1400x900 window split down into two panes. Returns the app, its
# top window and the settled pane boxes.
function Start-Run([bool]$HeaderOn) {
    $argv = @(
        '--config-default-files=false',
        '--session-persistence=false',
        '--window-show-tab-bar=always',
        '--confirm-close-surface=false',
        '--keybind=ctrl+shift+f9=toggle_rearrange_mode')
    # The header run passes NO flag: on is the default, and the default is
    # what the claim is about.
    if (-not $HeaderOn) { $argv += '--macos-pane-header=false' }
    $sp = @{ Exe = $exe; Arguments = $argv }
    if (-not $ExePath) { $sp.StdErr = $errlog }
    $app = Start-OnTestDesktop @sp
    # The window wait below is the launch handshake; no fixed sleep here.
    if ($app.Process -and $app.Process.HasExited) { Write-TestAssertedNothing -Reason 'GUI died at launch' }
    $top = Wait-TestWindow -ProcessId ([int]$app.Pid) -Class 'GhozttyWindow'
    if ($top -eq [IntPtr]::Zero) { Write-TestAssertedNothing -Reason 'top window not found' }
    Set-TestWindowSize -Window $top -Width 1400 -Height 900 | Out-Null
    Start-Sleep -Milliseconds 500  # settle: the resize relayout lands on the app loop, unobservable from here before the split
    & $exe +split --direction=down | Out-Null
    $boxes = Wait-PaneCount $top 2
    Start-Sleep -Milliseconds 600  # settle: the second pane exists; its placement pass is what the boxes below read
    $boxes = Get-PaneBoxes $top
    return [pscustomobject]@{ App = $app; Top = $top; Boxes = $boxes }
}

Stop-RepoInstances
Remove-Item (Get-GhozttySessionLayoutPath -Root $env:LOCALAPPDATA) -Force -ErrorAction SilentlyContinue
Remove-Item $errlog -ErrorAction SilentlyContinue

Start-TestForegroundWatch
$td = New-TestDesktop -Interactive:$Interactive

try {
    if ($NegativeControl) {
        Write-Host 'NEGATIVE CONTROL: the "header on" run is launched with the header OFF - claim A MUST fail'
    }

    # --- Baseline: the header off ----------------------------------------
    $off = Start-Run -HeaderOn $false
    Assert ($off.Boxes.Count -eq 2) "setup: two panes with the header off (got $($off.Boxes.Count))"
    if ($off.Boxes.Count -ne 2) { Write-TestAssertedNothing -Reason 'the split never produced two panes' }
    foreach ($p in $off.Boxes) { Write-Host "      off: top=$($p.Top) h=$($p.Height) w=$($p.Width)" }
    $dpi = Get-TestWindowDpi -Window $off.Top
    $expected = [int][math]::Round(30.0 * ($dpi / 96.0), [MidpointRounding]::AwayFromZero)
    Write-Host "      monitor dpi = $dpi, expected header band = $expected px"
    Stop-RepoInstances

    # --- The header on (the default) ---------------------------------------
    $on = Start-Run -HeaderOn (-not $NegativeControl)
    $app = $on.App
    $top = $on.Top
    Assert ($on.Boxes.Count -eq 2) "setup: two panes with the header on (got $($on.Boxes.Count))"
    if ($on.Boxes.Count -ne 2) { Write-TestAssertedNothing -Reason 'the split never produced two panes' }
    foreach ($p in $on.Boxes) { Write-Host "      on:  top=$($p.Top) h=$($p.Height) w=$($p.Width)" }
    Assert (-not (Test-TestDesktopLeak -ProcessId ([int]$app.Pid))) 'GUI is NOT enumerable on the interactive desktop'

    # --- Claims A-C: the band is real layout space -------------------------
    $deltas = @()
    for ($i = 0; $i -lt 2; $i++) { $deltas += ($on.Boxes[$i].Top - $off.Boxes[$i].Top) }
    Assert (($deltas | Where-Object { $_ -le 0 }).Count -eq 0) `
        "A: EVERY pane sits lower for its own header - deltas $($deltas -join ', ') px"
    Assert (($deltas | Select-Object -Unique).Count -eq 1) 'A: by the SAME amount in each pane'
    $d0 = [int]$deltas[0]
    Assert ([math]::Abs($d0 - $expected) -le 1) "B: the band is the 30 DIP header - measured $d0 px, expected $expected px"
    for ($i = 0; $i -lt 2; $i++) {
        Assert ($on.Boxes[$i].Width -eq $off.Boxes[$i].Width) "C: pane $i keeps its width ($($off.Boxes[$i].Width) px)"
        $lost = $off.Boxes[$i].Height - $on.Boxes[$i].Height
        Assert ([math]::Abs($lost - $d0) -le 1) "C: pane $i lost exactly the band off its height ($lost px)"
    }
    if ($NegativeControl) { throw 'negative control: claim A has been scored; stopping' }

    # --- Claim D: rearrange mode adds no second header ---------------------
    $focused = [IntPtr](Get-TestFocusedWindow -Window $top)
    Assert (Send-TestKeys -Window $top -Target $focused -Modifiers ctrl, shift -Key F9) 'D: ctrl+shift+f9 (toggle_rearrange_mode) delivered'
    Start-Sleep -Milliseconds 1200  # settle: claim D asserts NOTHING moved, so there is no change to poll for
    $mode = Get-PaneBoxes $top
    $moved = $false
    for ($i = 0; $i -lt [math]::Min(2, $mode.Count); $i++) {
        if ($mode[$i].Top -ne $on.Boxes[$i].Top -or $mode[$i].Height -ne $on.Boxes[$i].Height) { $moved = $true }
    }
    Assert ($mode.Count -eq 2 -and -not $moved) 'D: entering rearrange mode moves no pane - the pane header is its header'
    $focused = [IntPtr](Get-TestFocusedWindow -Window $top)
    [void](Send-TestKeys -Window $top -Target $focused -Key Escape)
    Start-Sleep -Milliseconds 800  # settle: leaving the mode moves nothing either (claim D), nothing to poll

    # --- Claim E: a click on the UNFOCUSED pane's header focuses it --------
    # Whichever pane the caret is not in: where the split leaves the caret on
    # the test desktop is not this claim's business.
    $upper = $on.Boxes[0]
    $lower = $on.Boxes[1]
    $before = [int64](Get-TestFocusedWindow -Window $top)
    Write-Host "      focused before: $before (upper=$($upper.Hwnd) lower=$($lower.Hwnd))"
    Assert ($before -eq $upper.Hwnd -or $before -eq $lower.Hwnd) 'E: setup - the caret is in one of the two panes'
    $other = if ($before -eq $upper.Hwnd) { $lower } else { $upper }
    # Send-TestMouse takes SCREEN points; the boxes are client-relative.
    $cr = Get-TestWindowRect -Window $top -Client
    $hx = $cr.Left + $other.Left + [int]($other.Width / 3)
    $hy = $cr.Top + $other.Top - [int]($d0 / 2)
    Assert (Send-TestMouse -Window $top -Target $top -X $hx -Y $hy -Action down) 'E: press on the other pane''s header delivered'
    Assert (Send-TestMouse -Window $top -Target $top -X $hx -Y $hy -Action up) 'E: release delivered'
    $got = 0
    for ($t = 0; $t -lt 20; $t++) {
        $got = [int64](Get-TestFocusedWindow -Window $top)
        if ($got -eq $other.Hwnd) { break }
        Start-Sleep -Milliseconds 100
    }
    Assert ($got -eq $other.Hwnd) "E: the click focused the pane whose header it hit (focused=$got)"
    $still = Get-PaneBoxes $top
    Assert ($still.Count -eq 2 -and $still[0].Top -eq $upper.Top -and $still[1].Top -eq $lower.Top) `
        'E: a click is not a drag - no pane moved'

    # --- Claim F: the lower pane's close button closes it ------------------
    $scale = $dpi / 96.0
    $cx = $cr.Left + $lower.Left + $lower.Width - [int][math]::Round(20 * $scale, [MidpointRounding]::AwayFromZero)
    $cy = $cr.Top + $lower.Top - [int]($d0 / 2)
    Assert (Send-TestMouse -Window $top -Target $top -X $cx -Y $cy -Action down) 'F: press on the lower close button delivered'
    Assert (Send-TestMouse -Window $top -Target $top -X $cx -Y $cy -Action up) 'F: release delivered'
    $left = Wait-PaneCount $top 1
    Assert ($left.Count -eq 1) "F: one pane left (got $($left.Count))"
    if ($left.Count -eq 1) { Assert ($left[0].Hwnd -eq $upper.Hwnd) 'F: the one left is the UPPER pane - the close hit its own pane' }
    Assert (-not ($app.Process -and $app.Process.HasExited)) 'F: the window survives closing one of two panes'

    Complete-TestBody
} catch {
    if (-not ($NegativeControl -and "$_" -like 'negative control*')) { throw }
} finally {
    if ($td) { Remove-TestDesktop -Desktop $td }
    Stop-RepoInstances
}

$fgSeen = @(Stop-TestForegroundWatch)
Write-Host "foreground pids seen on the interactive desktop: $($fgSeen -join ' ')"
$launched = @(Get-TestLaunchedPids)
$leaked = @($fgSeen | Where-Object { $launched -contains $_ })
Assert ($fgSeen.Count -gt 0) 'the foreground watcher actually sampled (negative control)'
Assert ($leaked.Count -eq 0) 'no test-desktop app ever became foreground on the interactive desktop'

if ($script:fail -eq 0 -and -not $NegativeControl) {
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $repo 'scripts\guard-due.ps1') `
        update -Guard pane-header -Repo $repo 2>&1 | ForEach-Object { "  $_" }
}

Write-Host ''
Write-TestVerdict -Label 'T4273 PANE HEADER' -Pass $script:pass -Fail $script:fail
