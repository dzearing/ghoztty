# T1531 acceptance: dragging a pane header MOVES the pane inside its own
# window, and the drop is previewed before the button comes up.
#
# THE DEFECT. T1530 gave every pane a header while rearrange mode is on, but
# the band does nothing: a press on it is claimed and dropped on the floor, so
# the mode still cannot rearrange anything. T1528 resolved a drag point to a
# drop and T1529 taught the split tree to move and swap leaves; T1531 is the
# gesture that joins them - capture on press, a live highlight over the rect
# the pane would land in, and the tree mutation on release.
#
# ORACLE. Geometry and IDENTITY, not pixels. Every terminal pane is a child
# HWND, so a move is observable twice over: the SLOTS the children occupy
# change, and the same HANDLES still occupy them. That second half is the one
# that matters - a rearrange that rebuilt the pane would leave the layout
# looking right and the user's shell dead, which is exactly the failure T1529's
# identity rule exists to prevent, and a slot-only oracle would pass over it.
#
# The preview is checked the same way: it is a real top-level window
# (`GhozttyDropHighlight`), so "was the drop previewed, and over the right
# rect" is a rect comparison against the pane the pointer was over, not a
# screenshot. Screen probes are dead on the background desktop anyway.
#
# The drag is driven by POSTED mouse messages (down / move / up) rather than
# SendInput, for the same reason every other GUI script here is: the app runs
# on a background desktop where injected input does not exist. That is not a
# weaker gesture for this feature - the drag reads its points out of lparam and
# holds the capture itself, so the posted sequence is the real code path.
#
# Five claims, over three app runs (each run starts from a known layout, so no
# claim inherits the previous one's tree):
#   B) a press that does not travel is a CLICK: nothing moves
#   D) Escape mid-drag cancels: the preview goes and nothing moves
#   A) dropping on a pane's CENTER swaps the two panes, both still alive
#   C) dropping on a pane's lower edge puts the dragged pane BELOW it
#   E) dropping in the window's bottom edge band spans the pane across the
#      whole window - which is what makes a top-level drop different from
#      splitting the pane that happens to be there (three panes, so the two
#      answers have different widths)
#
# A positive control (ctrl+k clear_screen, the T55 pattern) runs first, so an
# injection failure aborts instead of reading as a T1531 regression.
#
# T1536 adds two claims about the drag's SOURCE, scored inside the runs above:
#   F) a live drag asks for the MOVE pointer (IDC_SIZEALL), and only a live
#      one: not on a press that has not travelled, not after the release or
#      the cancel. The real cursor cannot be read off the background desktop
#      (T228), so the app publishes what it asked for as the window property
#      `GhozttyDragCursor`, and this reads it with GetPropW.
#   G) the pane being carried is MARKED: its header band is painted in a
#      different color from the pane that stays put while the drag is live,
#      and goes back to matching it after the release / the cancel. Read from
#      a WM_PRINTCLIENT capture of the parent, which is the window that paints
#      the headers - real pixels, not a flag.
#
# T2706 adds a fourth run (Mac 30d13ea14, `PaneFootprint`):
#   H) a pane's BANNER strip is part of that pane to a drop: dropping on the
#      strip previews the top half of the bannered pane measured from its
#      header's top, and lands the dragged pane directly above it
#
# -NegativeControl inverts claim A to "the panes do not swap" - the pre-T1531
# behavior - and MUST fail; it is how a run proves the oracle discriminates.
#
# Runs on the BACKGROUND test desktop, so it never takes the user's
# foreground - asserted at the end, not assumed. Only touches ghoztty
# processes running from this repo's zig-out*.
#
#   powershell -NoProfile -File test\win32\rearrange-drag.ps1
param([string]$ExePath, [switch]$NegativeControl, [switch]$Interactive)

. (Join-Path $PSScriptRoot 'lib\CleanSlate.ps1')
$ErrorActionPreference = 'Stop'
$repo = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
$exe = Join-Path $repo 'zig-out\bin\ghoztty.exe'
if (-not (Test-Path $exe)) { $exe = 'D:\git\ghoztty\zig-out\bin\ghoztty.exe' }
if ($ExePath) { $exe = $ExePath }
$env:GHOZTTY_PIPE_SUFFIX = "-rdrg$PID"
$errlog = Join-Path $env:TEMP 'ghoztty-rearrange-drag-stderr.log'

. (Join-Path $PSScriptRoot 'lib\BuildMode.ps1')
Assert-GhozttyIsolatedBuild -Exe $exe | Out-Null
. (Join-Path $PSScriptRoot 'lib\TestDesktop.ps1')
. (Join-Path $PSScriptRoot 'lib\TestScore.ps1')
. (Join-Path $PSScriptRoot 'lib\NativeTolerant.ps1')

$script:pass = 0
$script:fail = 0
function Assert([bool]$cond, [string]$label) {
    if ($cond) { $script:pass++; Write-Host "PASS  $label" }
    else { $script:fail++; Write-Host "FAIL  $label" -ForegroundColor Red }
}

function Stop-RepoInstances {
    [void](Stop-RepoGhoztty -Exe $exe -SettleMs 800)
}

# Every terminal leaf of the top window in SCREEN coordinates, ordered the way
# the eye reads them (top row first, then left to right), so index 0 is the
# same slot in every sample. The HWND rides along: it is what makes an
# identity claim possible at all.
#
# Unary comma on the return: PowerShell unrolls an array on return, so a
# one-element result would arrive as a scalar whose .Count is $null.
function Get-PaneBoxes([IntPtr]$top) {
    $all = @(Get-TestChildWindows -Window $top -Class 'GhozttyTerminal' |
        Where-Object Visible | ForEach-Object {
            [pscustomobject]@{
                Hwnd = [int64]$_.Hwnd
                Left = $_.Left; Top = $_.Top
                Width = $_.Width; Height = $_.Height
                Right = $_.Left + $_.Width; Bottom = $_.Top + $_.Height
            }
        })
    return , @($all | Sort-Object Top, Left)
}

function Show-Boxes([string]$label, $boxes) {
    foreach ($b in $boxes) {
        Write-Host ("      {0}: hwnd={1} x={2} y={3} w={4} h={5}" -f `
            $label, $b.Hwnd, $b.Left, $b.Top, $b.Width, $b.Height)
    }
}

function Get-LeafIds($node) {
    if ($node.type -eq 'leaf') { return @([string]$node.terminal.id) }
    return @(Get-LeafIds $node.left) + @(Get-LeafIds $node.right)
}

# T2706: the band pane box $p reserves for its banner, on whichever path draws
# it - the popup glued ABOVE the pane's window, or (composition path, where the
# window spans the band) the `band=` of the app's last-row line for that pane
# HWND. Same oracle as rearrange-window-drop.ps1. $null with no log to read.
function Get-BannerInset([int]$AppPid, $p) {
    foreach ($o in @(Get-TestWindows -ProcessId $AppPid -Class 'GhozttyBannerOverlay' | Where-Object Visible)) {
        if ([math]::Abs($o.Left - $p.Left) -le 2 -and [math]::Abs(($o.Top + $o.Height) - $p.Top) -le 2) {
            return [pscustomobject]@{ Path = 'popup'; Inset = [int]$o.Height }
        }
    }
    if (-not (Test-Path $errlog)) { return $null }
    $b = 0
    foreach ($l in @(Get-Content $errlog)) {
        if ($l -match 'pane grid last row hwnd=(\d+) .*band=(\d+)' -and [int64]$Matches[1] -eq [int64]$p.Hwnd) {
            $b = [int]$Matches[2]
        }
    }
    return [pscustomobject]@{ Path = 'visual'; Inset = $b }
}

# The visible drop preview's screen rect, or $null when none is up.
function Get-PreviewRect([int]$AppPid) {
    $w = @(Get-TestWindows -ProcessId $AppPid -Class 'GhozttyDropHighlight' | Where-Object Visible)
    if ($w.Count -eq 0) { return $null }
    $p = $w[0]
    [pscustomobject]@{
        Left = $p.Left; Top = $p.Top; Width = $p.Width; Height = $p.Height
    }
}

# T3175: wait for the preview instead of reading it after a fixed sleep. A
# fixed 400 ms was enough alone and not beside three other scripts loading the
# box; the deadline keeps "no preview at all" a failure.
function Wait-PreviewRect([int]$AppPid, [double]$Seconds = 3) {
    $deadline = (Get-Date).AddSeconds($Seconds)
    do {
        $p = Get-PreviewRect $AppPid
        if ($null -ne $p) { return $p }
        Start-Sleep -Milliseconds 50
    } while ((Get-Date) -lt $deadline)
    return $null
}

# T3175: the layout after a drop, once it has SETTLED into what the claim
# expects (`$Done` is handed the boxes), or whatever is there when the
# deadline runs out - so the asserts below still say what went wrong. The
# fixed 1.5 s this replaces read section E's three-pane relayout mid-flight
# beside other scripts ("all three panes still visible", got 2) and passed
# alone. Same shape as section H's wait.
function Wait-PaneLayout([IntPtr]$top, [scriptblock]$Done, [double]$Seconds = 6) {
    $t0 = Get-Date
    $deadline = $t0.AddSeconds($Seconds)
    do {
        Start-Sleep -Milliseconds 100
        $boxes = Get-PaneBoxes $top
        $ok = [bool](& $Done $boxes)
    } while ((Get-Date) -lt $deadline -and -not $ok)
    Write-Host ("      layout {0} after {1} ms" -f $(if ($ok) { 'settled' } else { 'NOT settled' }), [int]((Get-Date) - $t0).TotalMilliseconds)
    return , $boxes
}

# T1536: the pointer a live drag asked for, from the property the app
# publishes on its top window. 0 when there is none - no drag, or a build that
# predates T1536.
if (-not ('RearrangeDragProp' -as [type])) {
    Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;
public static class RearrangeDragProp {
    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    public static extern IntPtr GetPropW(IntPtr hWnd, string lpString);
}
"@
}
function Get-DragCursorProp([IntPtr]$top) {
    return [int64][RearrangeDragProp]::GetPropW($top, 'GhozttyDragCursor')
}
$IDC_SIZEALL = 32646

# T1536: the header band color of each pane, as "r,g,b", sampled two rows
# below the band's top edge - above the grip, the title and the button, which
# are all vertically centred, and above the separator rule along the bottom.
# The capture is the composed window (Get-TestChromePixels): the bands are the flat desk visual's (T4427).
function Get-HeaderColors([IntPtr]$top, $boxes, [int]$band) {
    # The flat style's headers ride its desk visual since T4427, the way the elevated
    # style's ride the desk overlay: the window's own surface no longer holds them,
    # so this reads the composed window (a DWM copy, settled).
    $shot = Get-TestChromePixels -Window $top
    try {
        return , @($boxes | ForEach-Object {
            $px = Get-TestPixel -Shot $shot -X ($_.Left + [int]($_.Width / 2)) -Y ($_.Top - $band + 2)
            if ($null -eq $px) { '?' } else { '{0},{1},{2}' -f $px.R, $px.G, $px.B }
        })
    } finally {
        Close-TestWindowPixels $shot
    }
}

function Test-Near([int]$a, [int]$b, [int]$tol = 2) {
    return ([math]::Abs($a - $b) -le $tol)
}

# One app, one window, sized, with `$Splits` extra panes split off to the
# right, and rearrange mode ON. Every claim starts from one of these so no
# claim inherits the tree the previous one left.
function Start-Session([int]$Splits) {
    $sp = @{
        Exe = $exe
        Arguments = @(
            '--config-default-files=false', '--macos-pane-header=false',
            # T1831: pane-width oracles assume flush flat panes; the elevated default insets them (pane-elevation.ps1 covers that).
            '--macos-pane-style=flat',
            '--session-persistence=false',
            '--window-show-tab-bar=always',
            '--keybind=ctrl+shift+f9=toggle_rearrange_mode')
    }
    if (-not $ExePath) { $sp.StdErr = $errlog }
    $app = Start-OnTestDesktop @sp
    $appPid = [int]$app.Pid
    Start-Sleep -Seconds 3
    if ($app.Process -and $app.Process.HasExited) {
        Write-TestAssertedNothing -Reason 'GUI died at launch'
    }
    $top = Wait-TestWindow -ProcessId $appPid -Class 'GhozttyWindow'
    if ($top -eq [IntPtr]::Zero) {
        Write-TestAssertedNothing -Reason 'top window not found'
    }
    Set-TestWindowSize -Window $top -Width 1400 -Height 900 | Out-Null
    Start-Sleep -Milliseconds 500
    for ($i = 0; $i -lt $Splits; $i++) {
        & $exe +split --direction=right | Out-Null
        Start-Sleep -Milliseconds 1000
    }
    [pscustomobject]@{ App = $app; Pid = $appPid; Top = $top }
}

# End a run's app DELIBERATELY.
#
# The postmortem reporter (T527) treats any launch that is gone and was not
# marked `Killed` as a crash, and only `Remove-TestDesktop` does that marking -
# it is written for a script that launches once. This script launches three
# times on purpose, so each run marks its own app before stopping it. Without
# this the log ends with two `CRASHED - 0xFFFFFFFF` reports for apps that were
# shut down exactly as intended, which is worse than noise: it is a false crash
# report in a green run.
function Close-Session($s) {
    if ($s) {
        foreach ($r in $script:GhozttyTestDesktopLaunches) {
            if ($r.Pid -eq $s.Pid) { $r.Killed = $true }
        }
    }
    Stop-RepoInstances
}

function Enter-RearrangeMode($s) {
    $focused = [IntPtr](Get-TestFocusedWindow -Window $s.Top)
    $r = Send-TestKeys -Window $s.Top -Target $focused -Modifiers ctrl, shift -Key F9
    Start-Sleep -Milliseconds 1200
    return $r
}

function Send-Escape($s) {
    $focused = [IntPtr](Get-TestFocusedWindow -Window $s.Top)
    $r = Send-TestKeys -Window $s.Top -Target $focused -Key Escape
    Start-Sleep -Milliseconds 1000
    return $r
}

Stop-RepoInstances
Remove-Item (Get-GhozttySessionLayoutPath -Root $env:LOCALAPPDATA) -Force -ErrorAction SilentlyContinue
Remove-Item $errlog -ErrorAction SilentlyContinue

Start-TestForegroundWatch
$td = New-TestDesktop -Interactive:$Interactive
$session = $null

try {
    if ($NegativeControl) {
        Write-Host 'NEGATIVE CONTROL: claim A is inverted to "the panes do not swap" - this run MUST fail'
    }

    # ===================================================================
    # RUN 1 - two panes side by side: the click, the cancel, and the swap
    # ===================================================================
    $session = Start-Session -Splits 1
    $top = $session.Top
    $dpi = Get-TestWindowDpi -Window $top
    $band = [int][math]::Round(24.0 * ($dpi / 96.0))
    Write-Host "      monitor dpi = $dpi, header band = $band px"

    # Positive control: a chord posted at the focused pane reaches binding
    # dispatch. Without this a "nothing moved" verdict cannot be told from
    # dead input.
    $haveLog = (Test-Path $errlog)
    $focused = [IntPtr](Get-TestFocusedWindow -Window $top)
    $r = Send-TestKeys -Window $top -Target $focused -Modifiers ctrl -Key K
    if (-not $r) { Write-TestAssertedNothing -Reason 'control chord not sent' }
    Start-Sleep -Milliseconds 400
    if ($haveLog) {
        if (-not (Select-String -Path $errlog -Pattern 'clear_screen' -Quiet)) {
            Write-TestAssertedNothing -Reason 'positive control failed (clear_screen never dispatched) - injection broken, not a T1531 verdict'
        }
        Write-Host 'OK    positive control: injection reaches bindings (clear_screen dispatched)'
    } else {
        Write-Host 'OK    positive control degraded: no debug log (release build), chord delivery only'
    }

    Assert (Enter-RearrangeMode $session) 'setup: ctrl+shift+f9 (toggle_rearrange_mode) delivered'
    $before = Get-PaneBoxes $top
    Assert ($before.Count -eq 2) "setup: two terminal panes (got $($before.Count))"
    if ($before.Count -ne 2) { Write-TestAssertedNothing -Reason 'the split never produced two panes' }
    Show-Boxes 'before' $before

    $left = $before[0]; $right = $before[1]
    # The grab point: inside the LEFT pane's header band, which sits directly
    # above the pane's own window.
    $grabX = $left.Left + 60
    $grabY = $left.Top - [int]($band / 2)
    # The centre of the right pane - `pane_drop`'s swap zone.
    $swapX = $right.Left + [int]($right.Width / 2)
    $swapY = $right.Top + [int]($right.Height / 2)

    # --- Claim B: a press that never travels is a click ---------------------
    Assert (Send-TestMouse -Window $top -Target $top -X $grabX -Y $grabY -Action down) 'B: press on the header delivered'
    Start-Sleep -Milliseconds 200
    Assert ($null -eq (Get-PreviewRect $session.Pid)) 'B: a press alone previews nothing'
    Assert ((Get-DragCursorProp $top) -eq 0) 'F: a press that has not travelled asks for no drag pointer'
    $hcPress = Get-HeaderColors $top $before $band
    Write-Host ("      header colors on a press: {0}" -f ($hcPress -join ' | '))
    Assert ($hcPress[0] -eq $hcPress[1]) 'G: a press that has not travelled marks no pane'
    Assert (Send-TestMouse -Window $top -Target $top -X $grabX -Y $grabY -Action up) 'B: release delivered'
    Start-Sleep -Milliseconds 800
    $afterClick = Get-PaneBoxes $top
    $clickMoved = $false
    for ($i = 0; $i -lt 2; $i++) {
        if ($afterClick[$i].Hwnd -ne $before[$i].Hwnd) { $clickMoved = $true }
        if ($afterClick[$i].Left -ne $before[$i].Left) { $clickMoved = $true }
    }
    Assert (-not $clickMoved) 'B: a click on the header moved nothing'

    # --- Claim D: Escape mid-drag cancels -----------------------------------
    Assert (Send-TestMouse -Window $top -Target $top -X $grabX -Y $grabY -Action down) 'D: press on the header delivered'
    Assert (Send-TestMouse -Window $top -Target $top -X $swapX -Y $swapY -Action move) 'D: move onto the other pane delivered'
    Assert ($null -ne (Wait-PreviewRect $session.Pid)) 'D: the drop is previewed while the button is down'
    Assert (Send-Escape $session) 'D: Escape delivered'
    Assert ($null -eq (Get-PreviewRect $session.Pid)) 'D: Escape took the preview away'
    Assert ((Get-DragCursorProp $top) -eq 0) 'F: the cancel took the drag pointer away'
    [void](Send-TestMouse -Window $top -Target $top -X $swapX -Y $swapY -Action up)
    Start-Sleep -Milliseconds 800
    $afterCancel = Get-PaneBoxes $top
    $cancelMoved = $false
    for ($i = 0; $i -lt 2; $i++) {
        if ($afterCancel[$i].Hwnd -ne $before[$i].Hwnd) { $cancelMoved = $true }
    }
    Assert (-not $cancelMoved) 'D: a cancelled drag moved nothing'

    # --- Claim A: the centre of a pane SWAPS the two ------------------------
    Assert (Enter-RearrangeMode $session) 'A: back into rearrange mode'
    Assert (Send-TestMouse -Window $top -Target $top -X $grabX -Y $grabY -Action down) 'A: press on the header delivered'
    Assert (Send-TestMouse -Window $top -Target $top -X $swapX -Y $swapY -Action move) 'A: move onto the other pane centre delivered'
    $prev = Wait-PreviewRect $session.Pid
    Assert ($null -ne $prev) 'A: the swap is previewed'
    $cur = Get-DragCursorProp $top
    Assert ($cur -eq $IDC_SIZEALL) "F: the live drag asks for the move pointer (IDC_SIZEALL=$IDC_SIZEALL, got $cur)"
    $hcDrag = Get-HeaderColors $top $before $band
    Write-Host ("      header colors mid-drag: carried={0} staying={1}" -f $hcDrag[0], $hcDrag[1])
    Assert ($hcDrag[0] -ne $hcDrag[1]) 'G: the carried pane''s header is marked - a different color from the pane that stays'
    Assert ($hcDrag[1] -eq $hcPress[1]) 'G: and the pane that stays keeps its resting header'
    if ($prev) {
        Write-Host ("      preview: x={0} y={1} w={2} h={3}" -f $prev.Left, $prev.Top, $prev.Width, $prev.Height)
        # A swap previews the box in the middle of the pane it would trade
        # with - the box that means a swap (T2705, Mac `SwapDropBox`) - centred
        # on the pane's slot, which is the pane window plus the header band.
        $slotCx = $right.Left + $right.Width / 2
        $slotCy = ($right.Top - $band) + ($right.Height + $band) / 2
        Assert (Test-Near ($prev.Left + $prev.Width / 2) $slotCx) 'A: the swap box is centred across the target pane'
        Assert (Test-Near ($prev.Top + $prev.Height / 2) $slotCy) 'A: the swap box is centred down the target pane INCLUDING its header'
        Assert (($prev.Width -lt $right.Width) -and ($prev.Height -lt $right.Height)) 'A: the swap box is smaller than the pane - its center, not the whole of it'
    }
    Assert (Send-TestMouse -Window $top -Target $top -X $swapX -Y $swapY -Action up) 'A: release delivered'
    # Until the two have traded slots (or the wait runs out and the claims
    # below say what is there instead).
    [void](Wait-PaneLayout $top { param($b) $b.Count -eq 2 -and $b[0].Hwnd -eq $before[1].Hwnd })
    Assert (-not ($session.App.Process -and $session.App.Process.HasExited)) 'A: no crash on the drop'
    Assert ($null -eq (Get-PreviewRect $session.Pid)) 'A: the preview goes away on release'
    Assert ((Get-DragCursorProp $top) -eq 0) 'F: the release took the drag pointer away'
    $afterRelease = Get-PaneBoxes $top
    if ($afterRelease.Count -eq 2) {
        $hcAfter = Get-HeaderColors $top $afterRelease $band
        Write-Host ("      header colors after the drop: {0}" -f ($hcAfter -join ' | '))
        Assert (($hcAfter[0] -eq $hcAfter[1]) -and ($hcAfter[0] -eq $hcPress[1])) `
            'G: the mark comes off with the drop - both headers back at rest'
    }

    $afterSwap = Get-PaneBoxes $top
    Show-Boxes 'after ' $afterSwap
    Assert ($afterSwap.Count -eq 2) "A: both panes still visible (got $($afterSwap.Count))"
    if ($afterSwap.Count -ne 2) { Write-TestAssertedNothing -Reason 'a pane vanished over the drop' }
    if ($NegativeControl) {
        Assert ($afterSwap[0].Hwnd -eq $before[0].Hwnd) `
            'NEGATIVE: the panes did NOT swap (pre-T1531 behavior)'
    } else {
        Assert ($afterSwap[0].Hwnd -eq $before[1].Hwnd) `
            'A: the pane that was on the right now holds the left slot'
        Assert ($afterSwap[1].Hwnd -eq $before[0].Hwnd) `
            'A: the dragged pane now holds the right slot'
    }
    # Identity: the same two windows, not two new ones. A rearrange that
    # rebuilt the panes would pass every rect claim above and kill both shells.
    $beforeIds = @($before | ForEach-Object { $_.Hwnd } | Sort-Object)
    $afterIds = @($afterSwap | ForEach-Object { $_.Hwnd } | Sort-Object)
    Assert (($beforeIds -join ',') -eq ($afterIds -join ',')) `
        'A: the same pane windows survived the move - no pane was rebuilt'
    # The slots themselves did not move: a swap exchanges occupants, it does
    # not reshape the tree.
    Assert ((Test-Near $afterSwap[0].Left $before[0].Left) -and (Test-Near $afterSwap[0].Width $before[0].Width)) `
        'A: the slots are unchanged - the panes traded places inside them'

    Close-Session $session
    $session = $null

    # ===================================================================
    # RUN 2 - two panes: an edge drop SPLITS the pane under the pointer
    # ===================================================================
    $session = Start-Session -Splits 1
    $top = $session.Top
    Assert (Enter-RearrangeMode $session) 'C: rearrange mode on'
    $before2 = Get-PaneBoxes $top
    Assert ($before2.Count -eq 2) "C: two panes to start (got $($before2.Count))"
    if ($before2.Count -ne 2) { Write-TestAssertedNothing -Reason 'run 2 setup produced the wrong layout' }
    Show-Boxes 'before' $before2
    $l2 = $before2[0]; $r2 = $before2[1]

    $grabX = $l2.Left + 60
    $grabY = $l2.Top - [int]($band / 2)
    # 80% down the right pane: past the swap rectangle, nearest the pane's
    # bottom edge, and far enough from the window's own bottom that the
    # top-level edge band (28 DIP) does not claim the point instead.
    $dropX = $r2.Left + [int]($r2.Width / 2)
    $dropY = $r2.Top + [int]($r2.Height * 0.8)

    Assert (Send-TestMouse -Window $top -Target $top -X $grabX -Y $grabY -Action down) 'C: press on the header delivered'
    Assert (Send-TestMouse -Window $top -Target $top -X $dropX -Y $dropY -Action move) 'C: move onto the lower edge delivered'
    $prev2 = Wait-PreviewRect $session.Pid
    Assert ($null -ne $prev2) 'C: the split is previewed'
    if ($prev2) {
        Write-Host ("      preview: x={0} y={1} w={2} h={3}" -f $prev2.Left, $prev2.Top, $prev2.Width, $prev2.Height)
        $slotH = $r2.Height + $band
        Assert (Test-Near $prev2.Height ([int]($slotH / 2)) 3) `
            'C: the preview is HALF the target pane tall - the half the pane will take'
        Assert (Test-Near $prev2.Width $r2.Width) 'C: and the target pane wide'
        Assert (Test-Near ($prev2.Top + $prev2.Height) $r2.Bottom 3) `
            'C: and it is the BOTTOM half, which is the edge the pointer was nearest'
    }
    Assert (Send-TestMouse -Window $top -Target $top -X $dropX -Y $dropY -Action up) 'C: release delivered'
    $after2 = Wait-PaneLayout $top { param($b) $b.Count -eq 2 -and $b[1].Hwnd -eq $l2.Hwnd }
    Assert (-not ($session.App.Process -and $session.App.Process.HasExited)) 'C: no crash on the drop'
    Show-Boxes 'after ' $after2
    Assert ($after2.Count -eq 2) "C: both panes still visible (got $($after2.Count))"
    if ($after2.Count -eq 2) {
        Assert ($after2[0].Hwnd -eq $r2.Hwnd) 'C: the pane that stayed is on top'
        Assert ($after2[1].Hwnd -eq $l2.Hwnd) 'C: the dragged pane landed BELOW it'
        Assert (Test-Near $after2[0].Width $after2[1].Width 4) `
            'C: they are stacked, not side by side - the same width'
        Assert ($after2[1].Top -gt $after2[0].Bottom) 'C: and genuinely one above the other'
    }

    Close-Session $session
    $session = $null

    # ===================================================================
    # RUN 3 - three panes: the window edge band spans the WHOLE window
    # ===================================================================
    # Three panes is what makes this claim mean anything: with two, "split the
    # pane on its bottom edge" and "put it down the bottom of the window"
    # produce the same picture. With three they do not - a top-level drop is
    # full width, a pane split is a quarter of it.
    $session = Start-Session -Splits 2
    $top = $session.Top
    Assert (Enter-RearrangeMode $session) 'E: rearrange mode on'
    $before3 = Get-PaneBoxes $top
    Assert ($before3.Count -eq 3) "E: three panes to start (got $($before3.Count))"
    if ($before3.Count -ne 3) { Write-TestAssertedNothing -Reason 'run 3 setup produced the wrong layout' }
    Show-Boxes 'before' $before3

    $client = Get-TestWindowRect -Window $top -Client
    # The grid starts after the pane sidebar's column (T1828), so "the whole
    # window" for a top-level drop is the client minus that column.
    $sbar = @(Get-TestChildWindows -Window $top -Class 'GhozttyPaneSidebar') | Where-Object Visible | Select-Object -First 1
    $gridW = ($client.Right - $client.Left) - $(if ($sbar) { $sbar.Width } else { 0 })
    $first = $before3[0]
    $grabX = $first.Left + 60
    $grabY = $first.Top - [int]($band / 2)
    # Inside the window's bottom edge band (28 DIP).
    $edgeX = $client.Left + [int](($client.Right - $client.Left) / 2)
    $edgeY = $client.Bottom - 8

    Assert (Send-TestMouse -Window $top -Target $top -X $grabX -Y $grabY -Action down) 'E: press on the header delivered'
    Assert (Send-TestMouse -Window $top -Target $top -X $edgeX -Y $edgeY -Action move) 'E: move into the window edge band delivered'
    $prev3 = Wait-PreviewRect $session.Pid
    Assert ($null -ne $prev3) 'E: the top-level drop is previewed'
    if ($prev3) {
        Write-Host ("      preview: x={0} y={1} w={2} h={3}" -f $prev3.Left, $prev3.Top, $prev3.Width, $prev3.Height)
        Assert (Test-Near $prev3.Width $gridW 4) `
            'E: the preview spans the WHOLE grid width - not one pane of it'
    }
    Assert (Send-TestMouse -Window $top -Target $top -X $edgeX -Y $edgeY -Action up) 'E: release delivered'
    # Until the dragged pane lies across the bottom of three (T3175: a fixed
    # 1.5 s read this relayout mid-flight beside other scripts).
    $after3 = Wait-PaneLayout $top { param($b) $b.Count -eq 3 -and $b[2].Hwnd -eq $first.Hwnd -and (Test-Near $b[2].Width $gridW 6) }
    Assert (-not ($session.App.Process -and $session.App.Process.HasExited)) 'E: no crash on the drop'
    Show-Boxes 'after ' $after3
    Assert ($after3.Count -eq 3) "E: all three panes still visible (got $($after3.Count))"
    if ($after3.Count -eq 3) {
        # Reading order puts the two survivors on the top row and the dragged
        # pane last, across the bottom.
        $bottom = $after3[2]
        Assert ($bottom.Hwnd -eq $first.Hwnd) 'E: the dragged pane is the one across the bottom'
        Assert (Test-Near $bottom.Width $gridW 6) `
            'E: and it spans the whole grid, which a pane split never would'
        Assert ($after3[0].Top -lt $bottom.Top -and $after3[1].Top -lt $bottom.Top) `
            'E: the other two share the row above it'
        $ids3 = @($before3 | ForEach-Object { $_.Hwnd } | Sort-Object)
        $ids3after = @($after3 | ForEach-Object { $_.Hwnd } | Sort-Object)
        Assert (($ids3 -join ',') -eq ($ids3after -join ',')) `
            'E: the same three pane windows survived - no pane was rebuilt'
    }

    Close-Session $session
    $session = $null

    # ===================================================================
    # RUN 4 - a pane's BANNER is part of that pane to a drop (T2706)
    # ===================================================================
    # Mac 30d13ea14 (`PaneFootprint`, test aBannerIsPartOfItsPaneToADrop): the
    # targets measure the pane as drawn, banner and header included. Here the
    # resolver is handed the layout SLOT (Window.collectSlots) and the pane's
    # window is placed inside it below the header and the banner
    # (Window.leafRect), so a point on the banner strip is inside the pane it
    # belongs to. The bannered pane sits in the LOWER row of the right column,
    # so its banner is nowhere near the window's own edge band, and a drop on
    # the strip's middle is nearest that pane's TOP edge.
    $session = Start-Session -Splits 1
    $top = $session.Top
    & $exe +split --direction=down | Out-Null
    $deadline = (Get-Date).AddSeconds(8)
    while ((Get-Date) -lt $deadline -and (Get-PaneBoxes $top).Count -lt 3) { Start-Sleep -Milliseconds 100 }
    $leafIds = @()
    $wj = (Invoke-Tolerant { & $exe +list --json } | Out-String | ConvertFrom-Json).data.windows |
        Where-Object { [string]$_.id -eq ([string][int64]$top) } | Select-Object -First 1
    if ($wj) { $leafIds = @(Get-LeafIds $wj.tabs[0].splits) }
    Assert ($leafIds.Count -eq 3) "H: setup: +list names three leaves (got $($leafIds.Count))"
    if ($leafIds.Count -ne 3) { Write-TestAssertedNothing -Reason 'run 4 setup produced the wrong layout' }
    # The down split lands on whichever column has focus, so read the layout
    # rather than assume it: the tallest pane is the unsplit column (the one
    # dragged), the other two are the split column top to bottom.
    $shape = Get-PaneBoxes $top
    if ($shape.Count -ne 3) { Write-TestAssertedNothing -Reason 'run 4 setup produced the wrong layout' }
    $tall = @($shape | Sort-Object Height -Descending)[0]
    $short = @($shape | Where-Object { $_.Hwnd -ne $tall.Hwnd } | Sort-Object Top)
    # Tree order is left before right, top before bottom: the split column's
    # lower leaf is the last one when that column is on the right, else the
    # second.
    $lowerLeaf = if ($tall.Left -lt $short[0].Left) { $leafIds[2] } else { $leafIds[1] }
    & $exe +set-banner "--target=$lowerLeaf" '**T2706** a banner is part of its pane' | Out-Null
    # Until the pane has reserved its band (the layout pass ran).
    $deadline = (Get-Date).AddSeconds(8)
    while ((Get-Date) -lt $deadline) {
        $b = @((Get-PaneBoxes $top) | Where-Object { $_.Hwnd -eq $short[1].Hwnd })
        if ($b.Count -eq 1) { $i = Get-BannerInset $session.Pid $b[0]; if ($null -eq $i -or $i.Inset -gt 0) { break } }
        Start-Sleep -Milliseconds 100
    }
    Assert (Enter-RearrangeMode $session) 'H: rearrange mode on'
    $before4 = Get-PaneBoxes $top
    Assert ($before4.Count -eq 3) "H: three panes to start (got $($before4.Count))"
    if ($before4.Count -ne 3) { Write-TestAssertedNothing -Reason 'run 4 setup produced the wrong layout' }
    Show-Boxes 'before' $before4
    $dragged = @($before4 | Where-Object { $_.Hwnd -eq $tall.Hwnd })[0]
    $pair = @($before4 | Where-Object { $_.Hwnd -ne $tall.Hwnd } | Sort-Object Top)
    $upper = $pair[0]; $bannered = $pair[1]
    Assert ($dragged.Height -gt $bannered.Height -and $bannered.Top -gt $upper.Top) 'H: setup: one pane spans the window and the other column is split in two'

    $inset = Get-BannerInset $session.Pid $bannered
    if ($null -eq $inset) {
        Write-Host '      NOT RUN H: no debug log to read the banner band from (release build)'
    } else {
        Write-Host ("      banner: path={0} inset={1} px" -f $inset.Path, $inset.Inset)
        Assert ($inset.Inset -gt 0) "H: setup: the lower pane reserves a band for its banner ($($inset.Path), $($inset.Inset) px)"
        if ($inset.Inset -le 0) { Write-TestAssertedNothing -Reason 'the banner never reserved its band' }
        # Where the pane's window starts relative to its band: below it when
        # the banner is a popup glued above the window, at its top when the
        # window spans the band (composition path).
        $off = if ($inset.Path -eq 'popup') { $inset.Inset } else { 0 }
        $slotTop = $bannered.Top - $off - $band
        $stripTop = $slotTop + $band
        $dropX = $bannered.Left + [int]($bannered.Width / 2)
        $dropY = $stripTop + [int]($inset.Inset / 2)
        Write-Host ("      slot top={0} banner strip {1}..{2}; drop at ({3},{4})" -f $slotTop, $stripTop, ($stripTop + $inset.Inset), $dropX, $dropY)

        $grabX = $dragged.Left + 60
        $grabY = $dragged.Top - [int]($band / 2)
        Assert (Send-TestMouse -Window $top -Target $top -X $grabX -Y $grabY -Action down) 'H: press on the header delivered'
        Assert (Send-TestMouse -Window $top -Target $top -X $dropX -Y $dropY -Action move) 'H: move onto the lower pane''s banner strip delivered'
        $prev4 = $null
        $deadline = (Get-Date).AddSeconds(3)
        while ((Get-Date) -lt $deadline -and $null -eq $prev4) {
            Start-Sleep -Milliseconds 50
            $prev4 = Get-PreviewRect $session.Pid
        }
        Assert ($null -ne $prev4) 'H: a drop on the banner strip is previewed - the strip is not a dead zone'
        if ($prev4) {
            Write-Host ("      preview: x={0} y={1} w={2} h={3}" -f $prev4.Left, $prev4.Top, $prev4.Width, $prev4.Height)
            $slotH = $bannered.Bottom - $slotTop
            Assert (Test-Near $prev4.Top $slotTop 3) 'H: the preview starts at the bannered pane''s top - header and banner included'
            Assert (Test-Near $prev4.Height ([int]($slotH / 2)) 3) 'H: and is the top HALF of that pane, banner counted in its height'
            Assert ((Test-Near $prev4.Left $bannered.Left) -and (Test-Near $prev4.Width $bannered.Width)) 'H: and that pane wide'
        }
        Assert (Send-TestMouse -Window $top -Target $top -X $dropX -Y $dropY -Action up) 'H: release delivered'
        # Until the dragged pane has left its column (or the wait runs out and
        # the claims below say what is there instead).
        $deadline = (Get-Date).AddSeconds(6)
        do {
            Start-Sleep -Milliseconds 100
            $after4 = Get-PaneBoxes $top
            $moved = ($after4.Count -eq 3 -and $after4[1].Hwnd -eq $dragged.Hwnd)
        } while ((Get-Date) -lt $deadline -and -not $moved)
        Assert (-not ($session.App.Process -and $session.App.Process.HasExited)) 'H: no crash on the drop'
        Show-Boxes 'after ' $after4
        Assert ($after4.Count -eq 3) "H: all three panes still visible (got $($after4.Count))"
        if ($after4.Count -eq 3) {
            Assert ($after4[0].Hwnd -eq $upper.Hwnd) 'H: the upper pane stays on top'
            Assert ($after4[1].Hwnd -eq $dragged.Hwnd) 'H: the dragged pane landed directly ABOVE the bannered pane'
            Assert ($after4[2].Hwnd -eq $bannered.Hwnd) 'H: and the bannered pane is still below it'
        }
    }
    Complete-TestBody  # T1039: the run reached the end of its body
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

# A clean green run stamps the covered files (T783) so scripts\guard-due.ps1 can
# answer "has this been checked against the code as it now stands?". Never
# under -NegativeControl: that run is red on purpose.
if ($script:fail -eq 0 -and -not $NegativeControl) {
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $repo 'scripts\guard-due.ps1') `
        update -Guard rearrange-drag -Repo $repo 2>&1 | ForEach-Object { "  $_" }
}

Write-Host ''
Write-TestVerdict -Label 'T1531 REARRANGE PANE DRAG' -Pass $script:pass -Fail $script:fail
