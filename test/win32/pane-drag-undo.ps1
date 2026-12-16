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
#   D) (T4321) L released over open desktop pops out into a window of its
#      own; undo puts L | R back and the popped-out window is gone; redo pops
#      it out again; undo once more
#   E) (T4321) L popped out, then dragged from ITS window into R's: the
#      window it left is emptied and closes. Undo - pressed in the window
#      that stays - opens that window again holding L, and R's window is back
#      to R alone; redo carries L back and the window closes again; undo
#      reopens it; and (T4322) one more undo reaches the POP-OUT that made
#      that window - its record named the window that closed, and the one
#      the undo opened inherits it - so L | R is back in one window
# And over a second app run, with the tab strip always on show:
#   F) (T4321) L dropped on the tab strip becomes a tab of its own; undo puts
#      L | R back in one tab; redo makes the tab again; undo once more
#
# Not covered here: a drop into ANOTHER tab of the window that empties the
# tab it left (needs a tab-dwell switch mid-drag); its undo puts the tab back
# through the same insert path as E's reopened window.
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
. (Join-Path $PSScriptRoot 'lib\NativeTolerant.ps1')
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

# The same drag, every point in SCREEN coordinates posted to the SOURCE
# window as client messages (-Client): the press takes the capture, and a
# captured pointer over the open desktop or another window arrives exactly so
# (the rearrange-window-drop.ps1 rule).
function Send-DragClient($src, [int]$x0, [int]$y0, [int]$x1, [int]$y1) {
    $ok = Send-TestMouse -Window $src -Target $src -X $x0 -Y $y0 -Action down -Client
    $ok = $ok -and (Send-TestMouse -Window $src -Target $src -X ($x0 + (Get-TestChromeDip -Dip 40 -Scale $script:scale)) -Y $y0 -Action move -Client)
    Start-Sleep -Milliseconds 250  # settle: the travelled move starts the drag before the jump, as a hand would
    $ok = $ok -and (Send-TestMouse -Window $src -Target $src -X $x1 -Y $y1 -Action move -Client)
    Start-Sleep -Milliseconds 300  # settle: the target resolves on the move before the release reads it
    $ok = $ok -and (Send-TestMouse -Window $src -Target $src -X $x1 -Y $y1 -Action up -Client)
    return $ok
}

# Visible top-level windows of the app.
function Get-AppWindows([int]$AppPid) {
    return , @(Get-TestWindows -ProcessId $AppPid -Class 'GhozttyWindow' | Where-Object Visible)
}

# The app's one visible window that is not $top, or $null.
function Get-OtherWindow([int]$AppPid, [IntPtr]$top) {
    $o = @((Get-AppWindows $AppPid) | Where-Object { [int64]$_.Hwnd -ne [int64]$top })
    if ($o.Count -ne 1) { return $null }
    return [IntPtr][int64]$o[0].Hwnd
}

function Test-HasPane([IntPtr]$top, [int64]$hwnd) {
    return [bool](@(Get-TestChildWindows -Window $top -Class 'GhozttyTerminal' | Where-Object { [int64]$_.Hwnd -eq $hwnd }).Count)
}

# A chord in one of several windows: the keyboard moves between top-level
# windows of one thread only by activation (rearrange-window-drop.ps1).
function Send-ChordIn([IntPtr]$top, $hwnd, [string]$Key) {
    [void](Set-TestActiveWindow -Window $top)
    Start-Sleep -Milliseconds 300  # settle: activation reaches the thread before the chord
    return (Send-Chord $top $hwnd $Key)
}

# The window's tab strip in SCREEN coordinates, from `+list --json` (T231).
function Get-Strip([IntPtr]$top) {
    $json = Invoke-Tolerant { & $exe +list --json 2>$null } | Out-String
    if (-not $json.Trim()) { return $null }
    $data = $json | ConvertFrom-Json
    if (-not $data.data) { return $null }
    $w = @($data.data.windows)[0]
    if (-not $w -or -not $w.chrome -or -not $w.chrome.tab_strip) { return $null }
    $client = Get-TestWindowRect -Window $top -Client
    $b = $w.chrome.tab_strip.band
    [pscustomobject]@{
        Left = $client.Left + $b.left; Top = $client.Top + $b.top
        Right = $client.Left + $b.right; Bottom = $client.Top + $b.bottom
        TabCount = @($w.tabs).Count
    }
}

function Get-TabCount {
    $json = Invoke-Tolerant { & $exe +list --json 2>$null } | Out-String
    if (-not $json.Trim()) { return -1 }
    $data = $json | ConvertFrom-Json
    if (-not $data.data) { return -1 }
    return @((@($data.data.windows)[0]).tabs).Count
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
    # Placed, not only sized: D and E release over the open desktop to the
    # right of it.
    Set-TestWindowPos -Window $top -X 40 -Y 40 -Width 1100 -Height 800 | Out-Null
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
    # The put-back glides (T4385: a pane coming back grows to its place as the
    # glide starts, then moves), so read the place once it has settled.
    $settleSw = [Diagnostics.Stopwatch]::StartNew()
    [void](Wait-Cond { $s = Get-Shown $top; $s.Count -eq 2 -and [math]::Abs($s[0].Left - $L.Left) -le 2 -and [math]::Abs($s[1].Left - $R.Left) -le 2 } 4000)
    Write-Host "      B: put-back place settled after $($settleSw.ElapsedMilliseconds) ms"
    $afterUndo = Get-Shown $top
    Assert ($afterUndo.Count -eq 2 -and [math]::Abs($afterUndo[0].Left - $L.Left) -le 2 -and [math]::Abs($afterUndo[1].Left - $R.Left) -le 2) "B: each pane back in the place it had (lefts now $(($afterUndo | ForEach-Object { $_.Left }) -join ' | '), had $($L.Left) | $($R.Left))"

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

    # ---------------------------------------------------------------
    # D) a pop-out, undone, redone, undone (T4321)
    # ---------------------------------------------------------------
    $topRect = Get-TestWindowRect -Window $top
    $deskX = $topRect.Right + 260
    $deskY = $topRect.Top + 300
    $p = Get-Points
    Assert (Send-DragClient $top $p.LeftHeaderX $hy $deskX $deskY) 'D: drag of L off the window delivered'
    [void](Wait-Cond { (Get-AppWindows $appPid).Count -eq 2 } 5000)
    $w2 = Get-OtherWindow $appPid $top
    Assert ($null -ne $w2 -and (Test-HasPane $w2 $L.Hwnd)) 'D: L popped out into a window of its own (same HWND)'
    Assert ((Get-Shown $top).Count -eq 1) "D: R's window keeps R alone (on show: $(Get-Order $top))"

    $putAt = Get-LogCount 'undo: pane move put back'
    Assert (Send-ChordIn $top $R.Hwnd 'Z') 'D: ctrl+shift+z delivered'
    [void](Wait-Cond { (Get-AppWindows $appPid).Count -eq 1 -and (Get-Order $top) -eq $order0 } 5000)
    Assert ((Get-AppWindows $appPid).Count -eq 1) 'D: undo closed the popped-out window'
    Assert ((Get-Order $top) -eq $order0) "D: undo put L | R back ($(Get-Order $top))"
    Assert ((Get-LogCount 'undo: pane move put back') -gt $putAt) 'D: the app logged the move put back'

    Assert (Send-ChordIn $top $R.Hwnd 'Y') 'D: ctrl+shift+y delivered'
    [void](Wait-Cond { (Get-AppWindows $appPid).Count -eq 2 } 5000)
    $w2 = Get-OtherWindow $appPid $top
    Assert ($null -ne $w2 -and (Test-HasPane $w2 $L.Hwnd)) 'D: redo popped L out again'

    Assert (Send-ChordIn $top $R.Hwnd 'Z') 'D: ctrl+shift+z delivered (after redo)'
    [void](Wait-Cond { (Get-AppWindows $appPid).Count -eq 1 -and (Get-Order $top) -eq $order0 } 5000)
    Assert ((Get-AppWindows $appPid).Count -eq 1 -and (Get-Order $top) -eq $order0) "D: undo after redo put L | R back in one window ($(Get-Order $top))"
    Start-Sleep -Milliseconds 500  # settle: the relayout ends before the next drag reads the boxes

    # ---------------------------------------------------------------
    # E) a drop that empties its window, undone, redone, undone (T4321)
    # ---------------------------------------------------------------
    $p = Get-Points
    Assert (Send-DragClient $top $p.LeftHeaderX $hy $deskX $deskY) 'E: drag of L off the window delivered'
    [void](Wait-Cond { (Get-AppWindows $appPid).Count -eq 2 } 5000)
    $w2 = Get-OtherWindow $appPid $top
    if ($null -eq $w2) { Write-TestAssertedNothing -Reason 'E: the pop-out that sets E up never opened a window' }
    Start-Sleep -Milliseconds 700  # settle: the new window lays L out before its header is read
    $w2Rect = Get-TestWindowRect -Window $w2
    $L2 = (Get-Shown $w2)[0]
    $R1 = (Get-Shown $top)[0]
    $gx = $L2.Left + (Get-TestChromeDip -Dip 60 -Scale $script:scale)
    $gy = $L2.Top - (Get-TestChromeDip -Dip 8 -Scale $script:scale)
    $tx = $R1.Left + [int]($R1.Width * 0.88)
    $ty = $R1.Top + [int]($R1.Height / 2)
    Assert (Send-DragClient $w2 $gx $gy $tx $ty) "E: drag of L from its own window into R's delivered"
    [void](Wait-Cond { (Get-AppWindows $appPid).Count -eq 1 -and (Get-Shown $top).Count -eq 2 } 5000)
    Assert ((Get-AppWindows $appPid).Count -eq 1) 'E: the window L left was emptied and closed'
    Assert ((Get-Shown $top).Count -eq 2 -and (Test-HasPane $top $L.Hwnd)) "E: L is in R's window now (on show: $(Get-Order $top))"

    $putAt = Get-LogCount 'undo: pane move put back'
    Assert (Send-ChordIn $top $R.Hwnd 'Z') 'E: ctrl+shift+z delivered in the window that stayed'
    [void](Wait-Cond { (Get-AppWindows $appPid).Count -eq 2 } 5000)
    $w3 = Get-OtherWindow $appPid $top
    Assert ($null -ne $w3 -and (Test-HasPane $w3 $L.Hwnd)) 'E: undo opened the emptied window again, holding L (same HWND)'
    Assert ((Get-Shown $top).Count -eq 1 -and -not (Test-HasPane $top $L.Hwnd)) "E: and R's window is back to R alone (on show: $(Get-Order $top))"
    Assert ((Get-LogCount 'undo: pane move put back') -gt $putAt) 'E: the app logged the move put back'
    if ($w3) {
        $r3 = Get-TestWindowRect -Window $w3
        $r2 = $w2Rect
        Assert ($null -ne $r2 -and [math]::Abs($r3.Left - $r2.Left) -le 2 -and [math]::Abs($r3.Top - $r2.Top) -le 2) `
            ("E: at the frame it had ({0},{1} was {2},{3})" -f $r3.Left, $r3.Top, $r2.Left, $r2.Top)
    }

    Assert (Send-ChordIn $top $R.Hwnd 'Y') 'E: ctrl+shift+y delivered'
    [void](Wait-Cond { (Get-AppWindows $appPid).Count -eq 1 -and (Get-Shown $top).Count -eq 2 } 5000)
    Assert ((Get-AppWindows $appPid).Count -eq 1 -and (Test-HasPane $top $L.Hwnd)) 'E: redo carried L back and its window closed again'

    Assert (Send-ChordIn $top $R.Hwnd 'Z') 'E: ctrl+shift+z delivered (after redo)'
    [void](Wait-Cond { (Get-AppWindows $appPid).Count -eq 2 } 5000)
    $w4 = Get-OtherWindow $appPid $top
    Assert ($null -ne $w4 -and (Test-HasPane $w4 $L.Hwnd)) 'E: undo after redo opened it again, holding L'

    # T4322: the pop-out that made that window is the next undo. It named the
    # window that closed; the window the undo opened in its place inherits it,
    # so one more ctrl+shift+z takes L home and closes the window again.
    $putAt = Get-LogCount 'undo: pane move put back'
    Assert (Send-ChordIn $top $R.Hwnd 'Z') 'E: second ctrl+shift+z delivered'
    [void](Wait-Cond { (Get-AppWindows $appPid).Count -eq 1 -and (Get-Order $top) -eq $order0 } 5000)
    Assert ((Get-AppWindows $appPid).Count -eq 1) 'E: the second undo reached the pop-out and closed its window (T4322)'
    Assert ((Get-Order $top) -eq $order0) "E: and put L | R back as before the pop-out ($(Get-Order $top))"
    Assert ((Get-LogCount 'undo: pane move put back') -gt $putAt) 'E: the app logged the pop-out put back'
    Assert ((Get-LogCount 'move undo\(s\) kept for its return') -gt 0) 'E: the app logged the emptied window''s records kept'

    # ---------------------------------------------------------------
    # F) a new-tab drop, undone, redone, undone (T4321) - a second run
    # ---------------------------------------------------------------
    foreach ($r in $script:GhozttyTestDesktopLaunches) { if ($r.Pid -eq $appPid) { $r.Killed = $true } }
    Stop-RepoInstances
    $app = Start-OnTestDesktop -Exe $exe -StdErr $errlog -Arguments @(
        '--config-default-files=false', '--macos-pane-style=flat',
        '--session-persistence=false', "--undo-timeout=$timeout",
        '--window-show-tab-bar=always')
    $appPid = [int]$app.Pid
    Start-Sleep -Seconds 3  # settle: a launch that dies does so in its first seconds; checked just below
    if ($app.Process -and $app.Process.HasExited) { Write-TestAssertedNothing -Reason 'F: GUI died at launch' }
    $top = Wait-TestWindow -ProcessId $appPid -Class 'GhozttyWindow'
    if ($top -eq [IntPtr]::Zero) { Write-TestAssertedNothing -Reason 'F: top window not found' }
    Set-TestWindowPos -Window $top -X 40 -Y 40 -Width 1100 -Height 800 | Out-Null
    Start-Sleep -Milliseconds 500  # settle: the resize relays the window before the split lands in it
    & $exe +split --direction=right | Out-Null
    [void](Wait-Cond { (Get-Shown $top).Count -eq 2 } 6000)
    Start-Sleep -Milliseconds 800  # settle: the split's glide ends before the boxes are read
    $fs = Get-Shown $top
    if ($fs.Count -ne 2) { Write-TestAssertedNothing -Reason "F: the split put $($fs.Count) terminals on show, not two" }
    $fOrder = "$($fs[0].Hwnd),$($fs[1].Hwnd)"
    $fy = $fs[0].Top - (Get-TestChromeDip -Dip 8 -Scale $script:scale)
    $fx = $fs[0].Left + (Get-TestChromeDip -Dip 60 -Scale $script:scale)
    $strip = Get-Strip $top
    if (-not $strip) { Write-TestAssertedNothing -Reason 'F: the window published no tab strip geometry' }
    Assert ($strip.TabCount -eq 1) "F: one tab to start (got $($strip.TabCount))"
    $sx = $strip.Right - (Get-TestChromeDip -Dip 60 -Scale $script:scale)
    $sy = [int](($strip.Top + $strip.Bottom) / 2)
    Assert (Send-DragClient $top $fx $fy $sx $sy) 'F: drag of L onto the tab strip delivered'
    [void](Wait-Cond { (Get-TabCount) -eq 2 } 5000)
    Assert ((Get-TabCount) -eq 2) "F: L became a tab of its own (tabs: $(Get-TabCount))"

    $putAt = Get-LogCount 'undo: pane move put back'
    Assert (Send-ChordIn $top (Get-Shown $top)[0].Hwnd 'Z') 'F: ctrl+shift+z delivered'
    [void](Wait-Cond { (Get-TabCount) -eq 1 -and (Get-Order $top) -eq $fOrder } 5000)
    Assert ((Get-TabCount) -eq 1) "F: undo took the new tab away (tabs: $(Get-TabCount))"
    Assert ((Get-Order $top) -eq $fOrder) "F: and put L | R back in one tab ($(Get-Order $top))"
    Assert ((Get-LogCount 'undo: pane move put back') -gt $putAt) 'F: the app logged the move put back'

    Assert (Send-ChordIn $top (Get-Shown $top)[0].Hwnd 'Y') 'F: ctrl+shift+y delivered'
    [void](Wait-Cond { (Get-TabCount) -eq 2 } 5000)
    Assert ((Get-TabCount) -eq 2) "F: redo made the tab again (tabs: $(Get-TabCount))"

    Assert (Send-ChordIn $top (Get-Shown $top)[0].Hwnd 'Z') 'F: ctrl+shift+z delivered (after redo)'
    [void](Wait-Cond { (Get-TabCount) -eq 1 -and (Get-Order $top) -eq $fOrder } 5000)
    Assert ((Get-TabCount) -eq 1 -and (Get-Order $top) -eq $fOrder) "F: undo after redo put L | R back ($(Get-Order $top))"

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
Write-TestVerdict -Label 'T4317/T4321 PANE DRAG UNDO' -Pass $script:pass -Fail $script:fail
