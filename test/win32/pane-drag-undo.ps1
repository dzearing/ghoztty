# T4317 acceptance: a pane DRAG is one undoable step on Windows, as Mac's
# "Move Pane" undo (`PaneMoveCoordinator`) and Linux's (T3706) are -
# ctrl+shift+z puts the layout back as it was before the drop, ctrl+shift+y
# makes the move again.
#
# THE GAP. Before T4317 only +rearrange (T2234) and a close were undoable
# here: a drag drop committed straight into the tab's tree and ctrl+shift+z
# had nothing to put back.
#
# ORACLE. Geometry and IDENTITY, not pixels: every terminal pane is a child
# HWND, so "the layout is back" is the same HWNDs on show in the same order,
# and "it became a tab" is one terminal on show where two were (the other
# still exists, hidden). The app's own log names the record and the replay
# (`pane move recorded for undo`, `undo: pane move put back`).
#
# The drag is driven by POSTED mouse messages (down / move / up), as in
# pane-tab-drop.ps1: the app runs on a background desktop where injected
# input does not exist, and the drag reads its points from lparam.
#
# Claims, over one app run (two terminals side by side, L | R):
#   A) L dragged by its header onto R's center swaps them (R | L); undo puts
#      L | R back; redo swaps them again; undo once more puts L | R back
#   B) L dragged onto R's header becomes a tab of R's place (one on show);
#      undo puts L | R back, both on show, in place; redo makes the tab again
#   C) a release that moves nothing records nothing: a drop of L back on its
#      own header leaves no undo entry (the next undo is B's, not a no-op)
#
# Not covered here: a drop into ANOTHER tab of the window (needs a tab-dwell
# switch mid-drag); its undo runs the same code path over two trees.
#
# -NegativeControl launches with --undo-timeout=0 (undo off): claim A's undo
# must then fail.
#
# Runs on the BACKGROUND test desktop and never takes the user's foreground -
# asserted at the end. Only touches ghoztty processes running from this
# repo's zig-out*.
#
#   powershell -NoProfile -File test\win32\pane-drag-undo.ps1
param([string]$ExePath, [switch]$NegativeControl, [switch]$Interactive)

. (Join-Path $PSScriptRoot 'lib\CleanSlate.ps1')
$ErrorActionPreference = 'Stop'
$repo = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
$exe = Join-Path $repo 'zig-out\bin\ghoztty.exe'
if (-not (Test-Path $exe)) { $exe = 'D:\git\ghoztty\zig-out\bin\ghoztty.exe' }
if ($ExePath) { $exe = $ExePath }
$env:GHOZTTY_PIPE_SUFFIX = "-pdu$PID"
$errlog = Join-Path $env:TEMP "ghoztty-pane-drag-undo-stderr-$PID.log"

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

function Get-Terms([IntPtr]$top) {
    return , @(Get-TestChildWindows -Window $top -Class 'GhozttyTerminal' | ForEach-Object {
            [pscustomobject]@{
                Hwnd = [int64]$_.Hwnd
                Visible = [bool]$_.Visible
                Left = $_.Left; Top = $_.Top
                Width = $_.Width; Height = $_.Height
            }
        } | Sort-Object Left)
}

function Get-Shown([IntPtr]$top) {
    return , @((Get-Terms $top) | Where-Object Visible)
}

# The HWNDs on show, left to right: the layout's identity.
function Get-Order([IntPtr]$top) {
    return ((Get-Shown $top) | ForEach-Object { $_.Hwnd }) -join ','
}

function Wait-Cond([scriptblock]$Cond, [int]$TimeoutMs = 4000) {
    $deadline = (Get-Date).AddMilliseconds($TimeoutMs)
    do {
        if (& $Cond) { return $true }
        Start-Sleep -Milliseconds 50
    } while ((Get-Date) -lt $deadline)
    return [bool](& $Cond)
}

function Get-LogCount([string]$pattern) {
    if (-not (Test-Path $errlog)) { return 0 }
    return @(Select-String -Path $errlog -Pattern $pattern -ErrorAction SilentlyContinue).Count
}

function Send-Chord($top, $hwnd, [string]$Key) {
    [void](Focus-TestWindow -Window $top -Child ([IntPtr]$hwnd))
    return (Send-TestKeys -Window $top -Target ([IntPtr]$hwnd) -Modifiers ctrl, shift -Key $Key)
}

# Drag from ($x0,$y0) past the threshold, then to ($x1,$y1), and release.
function Send-Drag($top, [int]$x0, [int]$y0, [int]$x1, [int]$y1) {
    $ok = Send-TestMouse -Window $top -Target $top -X $x0 -Y $y0 -Action down
    $ok = $ok -and (Send-TestMouse -Window $top -Target $top -X ($x0 + (Get-TestChromeDip -Dip 40 -Scale $script:scale)) -Y $y0 -Action move)
    Start-Sleep -Milliseconds 250  # settle: the travelled move starts the drag before the jump, as a hand would
    $ok = $ok -and (Send-TestMouse -Window $top -Target $top -X $x1 -Y $y1 -Action move)
    Start-Sleep -Milliseconds 300  # settle: the target resolves on the move before the release reads it
    $ok = $ok -and (Send-TestMouse -Window $top -Target $top -X $x1 -Y $y1 -Action up)
    return $ok
}

Stop-RepoInstances
Remove-Item (Get-GhozttySessionLayoutPath -Root $env:LOCALAPPDATA) -Force -ErrorAction SilentlyContinue
Remove-Item $errlog -ErrorAction SilentlyContinue

Start-TestForegroundWatch
$td = New-TestDesktop -Interactive:$Interactive

try {
    $timeout = if ($NegativeControl) { '0' } else { '30s' }
    if ($NegativeControl) {
        Write-Host 'NEGATIVE CONTROL: --undo-timeout=0 disables undo - this run MUST fail'
    }

    $app = Start-OnTestDesktop -Exe $exe -StdErr $errlog -Arguments @(
        '--config-default-files=false', '--macos-pane-style=flat',
        '--session-persistence=false', "--undo-timeout=$timeout")
    $appPid = [int]$app.Pid
    Start-Sleep -Seconds 3  # settle: a launch that dies does so in its first seconds; checked just below
    if ($app.Process -and $app.Process.HasExited) { Write-TestAssertedNothing -Reason 'GUI died at launch' }
    $top = Wait-TestWindow -ProcessId $appPid -Class 'GhozttyWindow'
    if ($top -eq [IntPtr]::Zero) { Write-TestAssertedNothing -Reason 'top window not found' }
    Set-TestWindowSize -Window $top -Width 1400 -Height 900 | Out-Null
    Start-Sleep -Milliseconds 500  # settle: the resize relays the window before the split lands in it
    & $exe +split --direction=right | Out-Null
    [void](Wait-Cond { (Get-Shown $top).Count -eq 2 } 6000)
    Start-Sleep -Milliseconds 800  # settle: the split's glide ends before the boxes are read
    $before = Get-Shown $top
    if ($before.Count -ne 2) { Write-TestAssertedNothing -Reason "the split put $($before.Count) terminals on show, not two" }
    $L = $before[0]
    $R = $before[1]
    $script:scale = (Get-TestWindowDpi -Window $top) / 96.0
    $hy = $L.Top - (Get-TestChromeDip -Dip 8 -Scale $script:scale)   # inside a pane's header band
    $order0 = "$($L.Hwnd),$($R.Hwnd)"
    $swapped = "$($R.Hwnd),$($L.Hwnd)"
    Write-Host ("      L hwnd={0} at {1},{2} {3}x{4}; R hwnd={5} at {6},{7}" -f `
            $L.Hwnd, $L.Left, $L.Top, $L.Width, $L.Height, $R.Hwnd, $R.Left, $R.Top)
    Assert ((Get-Order $top) -eq $order0) "setup: L | R on show ($(Get-Order $top))"

    # Where to press and release, recomputed from whatever is on show now.
    function Get-Points {
        $s = Get-Shown $top
        $a = $s[0]; $b = $s[$s.Count - 1]
        [pscustomobject]@{
            LeftHeaderX  = $a.Left + (Get-TestChromeDip -Dip 60 -Scale $script:scale)
            RightCenterX = $b.Left + [int]($b.Width / 2)
            RightCenterY = $b.Top + [int]($b.Height / 2)
            RightHeaderX = $b.Left + [int]($b.Width * 0.6)
        }
    }

    # ---------------------------------------------------------------
    # A) a swap, undone, redone, undone
    # ---------------------------------------------------------------
    $recAt = Get-LogCount 'pane move recorded for undo'
    $p = Get-Points
    Assert (Send-Drag $top $p.LeftHeaderX $hy $p.RightCenterX $p.RightCenterY) 'A: drag of L onto R''s center delivered'
    [void](Wait-Cond { (Get-Order $top) -eq $swapped } 4000)
    Assert ((Get-Order $top) -eq $swapped) "A: the drop swapped them, R | L ($(Get-Order $top))"
    Assert ((Get-LogCount 'pane move recorded for undo') -gt $recAt) 'A: the app recorded the move for undo'

    $putAt = Get-LogCount 'undo: pane move put back'
    Assert (Send-Chord $top $L.Hwnd 'Z') 'A: ctrl+shift+z delivered'
    [void](Wait-Cond { (Get-Order $top) -eq $order0 } 4000)
    Assert ((Get-Order $top) -eq $order0) "A: undo put L | R back ($(Get-Order $top))"
    Assert ((Get-LogCount 'undo: pane move put back') -gt $putAt) 'A: the app logged the move put back'

    Assert (Send-Chord $top $L.Hwnd 'Y') 'A: ctrl+shift+y delivered'
    [void](Wait-Cond { (Get-Order $top) -eq $swapped } 4000)
    Assert ((Get-Order $top) -eq $swapped) "A: redo swapped them again ($(Get-Order $top))"

    Assert (Send-Chord $top $L.Hwnd 'Z') 'A: ctrl+shift+z delivered (after redo)'
    [void](Wait-Cond { (Get-Order $top) -eq $order0 } 4000)
    Assert ((Get-Order $top) -eq $order0) "A: undo after redo put L | R back ($(Get-Order $top))"
    Start-Sleep -Milliseconds 500  # settle: the relayout ends before the next drag reads the boxes

    # ---------------------------------------------------------------
    # B) a header drop that makes a tab, undone and redone
    # ---------------------------------------------------------------
    $tabAt = Get-LogCount 'pane dropped on a header became a tab'
    $p = Get-Points
    Assert (Send-Drag $top $p.LeftHeaderX $hy $p.RightHeaderX $hy) 'B: drag of L onto R''s header delivered'
    [void](Wait-Cond { (Get-Shown $top).Count -eq 1 } 4000)
    Assert ((Get-Shown $top).Count -eq 1 -and (Get-Terms $top).Count -eq 2) "B: L became a tab of R's place (on show: $(Get-Order $top))"
    Assert ((Get-LogCount 'pane dropped on a header became a tab') -gt $tabAt) 'B: the app logged the tab drop'

    Assert (Send-Chord $top (Get-Shown $top)[0].Hwnd 'Z') 'B: ctrl+shift+z delivered'
    [void](Wait-Cond { (Get-Order $top) -eq $order0 } 4000)
    Assert ((Get-Order $top) -eq $order0) "B: undo put L | R back, both on show ($(Get-Order $top))"
    $afterUndo = Get-Shown $top
    Assert ($afterUndo.Count -eq 2 -and [math]::Abs($afterUndo[0].Left - $L.Left) -le 2 -and [math]::Abs($afterUndo[1].Left - $R.Left) -le 2) 'B: each pane back in the place it had'

    Assert (Send-Chord $top $L.Hwnd 'Y') 'B: ctrl+shift+y delivered'
    [void](Wait-Cond { (Get-Shown $top).Count -eq 1 } 4000)
    Assert ((Get-Shown $top).Count -eq 1 -and (Get-Terms $top).Count -eq 2) "B: redo made the tab again (on show: $(Get-Order $top))"
    Assert (Send-Chord $top (Get-Shown $top)[0].Hwnd 'Z') 'B: ctrl+shift+z delivered (after redo)'
    [void](Wait-Cond { (Get-Order $top) -eq $order0 } 4000)
    Assert ((Get-Order $top) -eq $order0) "B: undo after redo put L | R back ($(Get-Order $top))"
    Start-Sleep -Milliseconds 500  # settle: the relayout ends before the next drag reads the boxes

    # ---------------------------------------------------------------
    # C) a release that moves nothing records nothing
    # ---------------------------------------------------------------
    $recAt = Get-LogCount 'pane move recorded for undo'
    $p = Get-Points
    $ownX = $L.Left + [int]($L.Width * 0.45)
    Assert (Send-Drag $top $p.LeftHeaderX $hy $ownX $hy) 'C: drag of L back onto its own header delivered'
    Start-Sleep -Milliseconds 800  # settle: an ABSENCE is the claim, so a record would have time to land
    Assert ((Get-Order $top) -eq $order0) "C: nothing moved ($(Get-Order $top))"
    Assert ((Get-LogCount 'pane move recorded for undo') -eq $recAt) 'C: and nothing was recorded for undo'

    Complete-TestBody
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
        update -Guard pane-drag-undo -Repo $repo 2>&1 | ForEach-Object { "  $_" }
}

Write-Host ''
Write-TestVerdict -Label 'T4317 PANE DRAG UNDO' -Pass $script:pass -Fail $script:fail
