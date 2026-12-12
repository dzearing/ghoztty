# T4277 acceptance: a pane dragged by its header onto ANOTHER pane's header
# becomes a tab there (Mac 165beb1d47, `PaneDropTarget.tab`).
#
# THE GAP. Before T4277 a header was part of its pane to a drop: releasing a
# dragged pane on another pane's header split or swapped with it (the header
# sits in the window's top edge band, so it even spanned the pane across the
# whole window). Mac makes it a tab of that place, which is the main way tabs
# get made there.
#
# ORACLE. Geometry and IDENTITY, not pixels. Every terminal pane is a child
# HWND. A tab behind the one on show stays mounted at the place's frame but
# hidden (T4303), so "it became a tab" is: ONE terminal on show, spanning
# both panes' old room, and it is the SAME HWND as the dragged pane - and the
# other pane's HWND still exists, hidden (a tab, not a closed pane). The slot
# is the drop preview window (`GhozttyDropHighlight`): a narrow caret inside
# the target header's band, not a wash over the pane.
#
# The drag is driven by POSTED mouse messages (down / move / up), as every
# GUI script here is: the app runs on a background desktop where injected
# input does not exist, and the drag reads its points out of lparam and holds
# the capture itself, so the posted sequence is the real code path.
#
# Claims, over one app run (two terminals side by side, L | R):
#   B) dragged over its OWN header, a lone pane shows no slot, and a release
#      there changes nothing (Mac: dropped back where it is, nothing happens)
#   A) dragged over R's header it shows a slot - a caret inside R's header
#      band - and released there, L becomes a tab of R's place: one terminal
#      on show (L's own HWND) across the whole row, R alive and hidden behind
#      it, and the app logs the tab drop
#
# -NegativeControl inverts claim A to "R is still on show beside L" - the
# pre-T4277 behaviour - and MUST fail.
#
# Runs on the BACKGROUND test desktop and never takes the user's foreground -
# asserted at the end. Only touches ghoztty processes running from this
# repo's zig-out*.
#
#   powershell -NoProfile -File test\win32\pane-tab-drop.ps1
param([string]$ExePath, [switch]$NegativeControl, [switch]$Interactive)

. (Join-Path $PSScriptRoot 'lib\CleanSlate.ps1')
$ErrorActionPreference = 'Stop'
$repo = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
$exe = Join-Path $repo 'zig-out\bin\ghoztty.exe'
if (-not (Test-Path $exe)) { $exe = 'D:\git\ghoztty\zig-out\bin\ghoztty.exe' }
if ($ExePath) { $exe = $ExePath }
$env:GHOZTTY_PIPE_SUFFIX = "-ptd$PID"
$errlog = Join-Path $env:TEMP "ghoztty-pane-tab-drop-stderr-$PID.log"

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

function Get-PreviewRect([int]$AppPid) {
    $w = @(Get-TestWindows -ProcessId $AppPid -Class 'GhozttyDropHighlight' | Where-Object Visible)
    if ($w.Count -eq 0) { return $null }
    $p = $w[0]
    [pscustomobject]@{ Left = $p.Left; Top = $p.Top; Width = $p.Width; Height = $p.Height }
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

# The app publishes the pointer a live drag asked for as this window property
# (T1536); non-zero means the press became a drag.
if (-not ('PaneTabDropProp' -as [type])) {
    Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;
public static class PaneTabDropProp {
    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    public static extern IntPtr GetPropW(IntPtr hWnd, string lpString);
}
"@
}
function Get-DragCursorProp([IntPtr]$top) {
    return [int64][PaneTabDropProp]::GetPropW($top, 'GhozttyDragCursor')
}

Stop-RepoInstances
Remove-Item (Get-GhozttySessionLayoutPath -Root $env:LOCALAPPDATA) -Force -ErrorAction SilentlyContinue
Remove-Item $errlog -ErrorAction SilentlyContinue

Start-TestForegroundWatch
$td = New-TestDesktop -Interactive:$Interactive

try {
    if ($NegativeControl) {
        Write-Host 'NEGATIVE CONTROL: claim A is inverted to "R is still on show beside L" - this run MUST fail'
    }

    $app = Start-OnTestDesktop -Exe $exe -StdErr $errlog -Arguments @(
        '--config-default-files=false', '--macos-pane-style=flat',
        '--session-persistence=false')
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
    $scale = (Get-TestWindowDpi -Window $top) / 96.0
    $inBand = (Get-TestChromeDip -Dip 8 -Scale $scale)        # 8 DIP above a pane's top is inside its header
    $hy = $L.Top - $inBand
    $gx = $L.Left + (Get-TestChromeDip -Dip 60 -Scale $scale)  # on L's title, clear of the header's buttons
    Write-Host ("      L hwnd={0} at {1},{2} {3}x{4}; R hwnd={5} at {6},{7} {8}x{9}" -f `
            $L.Hwnd, $L.Left, $L.Top, $L.Width, $L.Height, $R.Hwnd, $R.Left, $R.Top, $R.Width, $R.Height)

    # ---------------------------------------------------------------
    # B) over its own header: no slot, and a release changes nothing
    # ---------------------------------------------------------------
    Assert (Send-TestMouse -Window $top -Target $top -X $gx -Y $hy -Action down) 'B: press on L''s header delivered'
    $ownX = $L.Left + [int]($L.Width * 0.45)
    Assert (Send-TestMouse -Window $top -Target $top -X $ownX -Y $hy -Action move) 'B: travel along L''s own header delivered'
    [void](Wait-Cond { (Get-DragCursorProp $top) -ne 0 })
    Assert ((Get-DragCursorProp $top) -ne 0) 'B: the header drag is live'
    Start-Sleep -Milliseconds 400  # settle: an ABSENCE is the claim, so this waits out the time a preview takes to appear
    Assert ($null -eq (Get-PreviewRect $appPid)) 'B: a lone pane over its own header shows no slot'
    [void](Send-TestMouse -Window $top -Target $top -X $ownX -Y $hy -Action up)
    Start-Sleep -Milliseconds 800  # settle: a no-op release must still be given time to move something, or "nothing moved" proves nothing
    $afterB = Get-Shown $top
    Assert ($afterB.Count -eq 2 -and $afterB[0].Hwnd -eq $L.Hwnd -and $afterB[1].Hwnd -eq $R.Hwnd) 'B: and the release there leaves both panes on show, in place'

    # ---------------------------------------------------------------
    # A) over R's header: a slot, then L becomes a tab of R's place
    # ---------------------------------------------------------------
    $tx = $R.Left + [int]($R.Width * 0.6)
    $dropsAt = Get-LogCount 'pane dropped on a header became a tab'
    Assert (Send-TestMouse -Window $top -Target $top -X $gx -Y $hy -Action down) 'A: press on L''s header delivered'
    Assert (Send-TestMouse -Window $top -Target $top -X ($gx + (Get-TestChromeDip -Dip 40 -Scale $scale)) -Y $hy -Action move) 'A: travel past the threshold delivered'
    Start-Sleep -Milliseconds 250  # settle: the travelled move starts the drag before the jump to the other header, as a hand would
    Assert (Send-TestMouse -Window $top -Target $top -X $tx -Y $hy -Action move) 'A: move onto R''s header delivered'
    [void](Wait-Cond { $null -ne (Get-PreviewRect $appPid) } 3000)
    $pv = Get-PreviewRect $appPid
    Assert ($null -ne $pv) 'A: over another pane''s header a slot is previewed'
    if ($pv) {
        Write-Host ("      slot at {0},{1} {2}x{3}" -f $pv.Left, $pv.Top, $pv.Width, $pv.Height)
        Assert ($pv.Left -ge $R.Left -and ($pv.Left + $pv.Width) -le ($R.Left + $R.Width)) 'A: the slot is in R''s header, not L''s'
        Assert ($pv.Top -ge ($R.Top - (Get-TestChromeDip -Dip 48 -Scale $scale)) -and ($pv.Top + $pv.Height) -le ($R.Top + (Get-TestChromeDip -Dip 4 -Scale $scale))) 'A: the slot lies in the header band, not over the pane''s body'
        Assert ($pv.Width -le (Get-TestChromeDip -Dip 16 -Scale $scale)) "A: the slot is a caret at a seam, not a wash (width $($pv.Width))"
    }
    [void](Send-TestMouse -Window $top -Target $top -X $tx -Y $hy -Action up)
    [void](Wait-Cond { (Get-Shown $top).Count -eq 1 } 4000)
    Start-Sleep -Milliseconds 500  # settle: the place's glide ends before the box is read
    $all = Get-Terms $top
    $shown = Get-Shown $top
    Write-Host ("      after: {0} terminals, {1} on show" -f $all.Count, $shown.Count)
    if ($NegativeControl) {
        Assert ($shown.Count -eq 2) 'A (inverted): R is still on show beside L'
    } else {
        Assert ($shown.Count -eq 1) 'A: one terminal on show in the place'
        Assert ($shown.Count -ge 1 -and $shown[0].Hwnd -eq $L.Hwnd) 'A: it is L, the dragged pane, on show - the same HWND'
        if ($shown.Count -ge 1) {
            Assert ($shown[0].Width -ge ($L.Width + $R.Width - (Get-TestChromeDip -Dip 40 -Scale $scale))) "A: the place spans both panes' old room (width $($shown[0].Width))"
        }
        $rNow = @($all | Where-Object { $_.Hwnd -eq $R.Hwnd })
        Assert ($all.Count -eq 2 -and $rNow.Count -eq 1) 'A: R is still alive - both terminals exist'
        Assert ($rNow.Count -eq 1 -and -not $rNow[0].Visible) 'A: R is hidden behind L, a tab, not closed'
        Assert ((Get-LogCount 'pane dropped on a header became a tab') -gt $dropsAt) 'A: the app logged the tab drop'
    }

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
        update -Guard pane-tab-drop -Repo $repo 2>&1 | ForEach-Object { "  $_" }
}

Write-Host ''
Write-TestVerdict -Label 'T4277 PANE TAB DROP' -Pass $script:pass -Fail $script:fail
