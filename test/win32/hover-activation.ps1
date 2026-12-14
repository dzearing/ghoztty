# T3275 acceptance: hovering any Ghoztty surface never activates its window.
#
# THE REPORT (T3272, P0, user 2026-11-20 and twice on 11-29): moving the mouse
# over a Ghoztty window that is NOT the one in use - no click - brought it to
# the front and took the keyboard from the app the user was in. The exact
# repro was a background window's HTML viewer address bar. A static audit of
# every pointer-motion path found nothing; this script is the standing proof
# that the hover paths stay activation-free, surface by surface.
#
# SHAPE. Run twice, once per present path - composition (the default: the
# banner and scrollbar are visuals inside the pane window) and popup
# (GHOZTTY_COMP_PRESENT=0: both are popup windows of their own). Each run is
# two Ghoztty windows on the background test desktop, plus a foreign
# (non-Ghoztty) popup:
#   * hv1 - the HOVERED window. It carries every surface kind the pointer can
#     cross: a terminal pane (body, scrollbar edge, banner band), a viewer
#     pane (body and nav bar, address field included), the pane sidebar (a
#     stashed pane puts it on screen), the banner and scrollbar popups (popup
#     path), the tab strip and caption buttons, and the pane grab handle
#     (which a hover in a pane's top band brings up).
#   * the launch window - the ACTIVE one. Set-TestActiveWindow makes it the
#     active window of the app's thread, so hv1 is exactly what a background
#     window is: not active, not holding the keyboard.
#   * a foreign popup in front of both - "the app the user was in".
#
# WHY A SECOND GHOZTTY WINDOW IS THE ACTIVE ONE. A background desktop has no
# foreground, and clearing the thread's focus (Clear-TestActiveWindow) leaves
# GetGUIThreadInfo's hwndActive where it was (measured on the 2026-12-14 probe:
# focus 0, active unchanged). With hv2 active instead, every way the app could
# activate hv1 - SetFocus into it, SetActiveWindow, SetForegroundWindow -
# moves hwndActive to hv1 and sends WM_ACTIVATE, which the app logs as
# `window activated hwnd=<hv1> cause=...` (T3272's trace line).
#
# THE HOVER. For each surface, the sequence the OS delivers for a real pass of
# the pointer, posted/sent to the hwnd under the point (posted input skips hit
# testing, so the target is named, as every script here does):
#   WM_NCHITTEST (sent) -> WM_SETCURSOR (sent, with that hit code) ->
#   two WM_MOUSEMOVEs (posted; Send-TestMouse routes a non-client hit to the
#   WM_NCMOUSEMOVE twin) -> a dwell long enough for hover timers and tooltips
#   -> WM_MOUSELEAVE / WM_NCMOUSELEAVE (posted).
#
# ORACLES, per surface, all four must hold:
#   1. hwndActive of the app thread is still hv2
#   2. the focused hwnd is still where it was (hv2's pane)
#   3. the app log has no new `window activated hwnd=<hv1>` line
#   4. z-order: hv1 is still below hv2 and below the foreign popup
#
# POSITIVE CONTROL (always on): `+new-window --target=hv1 --focus` - the
# app's own activation path - must flip hwndActive to hv1 and add the log
# line. That proves oracles 1-3 can see an activation at all; without it a
# dead oracle would read as a clean product. (A posted click cannot be the
# control: off the input desktop nothing turns it into WM_MOUSEACTIVATE, so
# it activates nothing whatever the product does - measured.)
#
# -NegativeControl folds that activation into the FIRST surface's hover, so
# the terminal-pane row must go red. It MUST fail.
#
# Reach controls: the top-band hover must bring the grab handle up (so the
# hover genuinely reached the pane's motion handler), and every hover target
# is asserted to exist before it is hovered - a missing surface is a FAIL,
# never a silent pass.
#
# Runs on the BACKGROUND test desktop and never takes the user's foreground -
# asserted at the end, not assumed. Only touches ghoztty processes running
# from this repo's zig-out*.
#
#   powershell -NoProfile -File test\win32\hover-activation.ps1
param([string]$ExePath, [switch]$NegativeControl, [switch]$Interactive)

. (Join-Path $PSScriptRoot 'lib\CleanSlate.ps1')
. (Join-Path $PSScriptRoot 'lib\TestScore.ps1')
. (Join-Path $PSScriptRoot 'lib\NativeTolerant.ps1')
$ErrorActionPreference = 'Stop'
$repo = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
$exe = Join-Path $repo 'zig-out\bin\ghoztty.exe'
if ($ExePath) { $exe = $ExePath }

$env:GHOZTTY_PIPE_SUFFIX = "-hoveract$PID"
$script:errlog = $null   # per present path, set by Invoke-PresentPath
$mdFile = Join-Path $env:TEMP "ghoztty-hover-activation-$PID.md"

. (Join-Path $PSScriptRoot 'lib\TestDesktop.ps1')

$script:pass = 0
$script:fail = 0
function Assert([bool]$cond, [string]$label) {
    if ($cond) { $script:pass++; Write-Host "PASS  $($script:label)$label" }
    else { $script:fail++; Write-Host "FAIL  $($script:label)$label" -ForegroundColor Red }
}

$WM_NCHITTEST = 0x0084
$WM_SETCURSOR = 0x0020
$WM_MOUSEMOVE = 0x0200
$WM_NCMOUSELEAVE = 0x02A2
$WM_MOUSELEAVE = 0x02A3

function Stop-RepoInstances { [void](Stop-RepoGhoztty -Exe $exe -AppOnly -SettleMs 500) }

function Get-MakeLParam([int]$lo, [int]$hi) {
    return [IntPtr]([int64](($hi -band 0xFFFF) * 65536 + ($lo -band 0xFFFF)))
}

# Every `window activated hwnd=<hex>` line the app has logged for $Hwnd.
function Get-ActivationCount([int64]$Hwnd) {
    if (-not $script:errlog -or -not (Test-Path $script:errlog)) { return 0 }
    $hex = '{0:x}' -f $Hwnd
    return @(Get-Content $script:errlog -ErrorAction SilentlyContinue |
            Where-Object { $_ -match "window activated hwnd=$hex " }).Count
}

function Wait-Until([scriptblock]$Cond, [int]$TimeoutMs = 5000) {
    $sw = [Diagnostics.Stopwatch]::StartNew()
    while ($sw.ElapsedMilliseconds -lt $TimeoutMs) {
        if (& $Cond) { return $true }
        Start-Sleep -Milliseconds 100
    }
    return [bool](& $Cond)
}

function Get-Child([IntPtr]$top, [string]$class) {
    return @(Get-TestChildWindows -Window $top -Class $class | Where-Object Visible) | Select-Object -First 1
}

# The posted hover over one surface: hit test, cursor, two moves, dwell, leave.
function Invoke-Hover([IntPtr]$top, [IntPtr]$target, [int]$x, [int]$y) {
    $pt = Get-MakeLParam $x $y
    $ht = [int64](Invoke-TestMessage -Window $target -Message $WM_NCHITTEST -LParam $pt)
    $code = if ($ht -eq [int64]::MinValue) { 1 } else { [int]$ht }
    [void](Invoke-TestMessage -Window $target -Message $WM_SETCURSOR -WParam $target `
            -LParam (Get-MakeLParam $code $WM_MOUSEMOVE))
    [void](Send-TestMouse -Window $top -Target $target -X ($x - 6) -Y $y -Action move)
    [void](Send-TestMouse -Window $top -Target $target -X $x -Y $y -Action move)
    # The dwell IS the subject: hover timers, tooltips and the grab handle's
    # reveal all fire off a resting pointer, so it has to rest.
    # settle: the resting pointer is what hover timers fire on
    Start-Sleep -Milliseconds 900
    $nonClient = ($code -ne 1 -and $code -ne 0 -and $code -ne -1 -and $code -ne -2)
    $leave = if ($nonClient) { $WM_NCMOUSELEAVE } else { $WM_MOUSELEAVE }
    [void](Send-TestRawMessage -Window $target -Message $leave)
    return $code
}

# Hover one surface and score the four oracles against the baseline.
function Test-Surface($s, [string]$name, [IntPtr]$target, [int]$x, [int]$y, [switch]$WithActivate) {
    if ($target -eq [IntPtr]::Zero) {
        Assert $false "$name`: the surface exists to hover"
        return
    }
    $before = Get-ActivationCount $s.W1
    $code = Invoke-Hover $s.W1 $target $x $y
    # -NegativeControl: an activation the app makes itself, inside the row's
    # scoring window - the oracles below have to see it.
    if ($WithActivate) { Invoke-Tolerant { & $exe +new-window --target=hv1 --focus 2>$null | Out-Null } }
    # The app's reaction to the leave (and anything a dwell timer queued)
    # lands asynchronously; give it the same window a steal would take.
    # settle: an asynchronous steal needs time to land before it is scored
    Start-Sleep -Milliseconds 400
    $act = [int64](Get-TestActiveWindow -Window $s.W1)
    $foc = [int64](Get-TestFocusedWindow -Window $s.W1)
    $after = Get-ActivationCount $s.W1
    $z1 = Get-TestZIndex -Window $s.W1
    $z2 = Get-TestZIndex -Window $s.W2
    $zf = Get-TestZIndex -Window $s.Foreign
    Assert ($act -eq [int64]$s.W2) "$name (hit=$code): the active window is still the other one (active=$act, hv2=$([int64]$s.W2), hv1=$([int64]$s.W1))"
    Assert ($foc -eq $s.Focus) "$name`: keyboard focus did not move (focus=$foc, was $($s.Focus))"
    Assert ($after -eq $before) "$name`: no 'window activated' line for hv1 ($before -> $after)"
    Assert ($z1 -gt $z2 -and $z1 -gt $zf) "$name`: hv1 still sits behind the other window and the foreign app (z hv1=$z1 hv2=$z2 foreign=$zf)"
    # A failed row leaves hv1 active; put the baseline back so the next row is
    # scored on its own.
    if ($act -ne [int64]$s.W2 -or $foc -ne $s.Focus) {
        [void](Set-TestActiveWindow -Window $s.W2)
        $s.Focus = [int64](Get-TestFocusedWindow -Window $s.W1)
    }
}

function Center($r) { @{ X = [int](($r.Left + $r.Right) / 2); Y = [int](($r.Top + $r.Bottom) / 2) } }

# One full sweep on one present path. $Popup pins GHOZTTY_COMP_PRESENT=0: the
# banner and the scrollbar are then GhozttyBannerOverlay / GhozttyScrollbar
# popups of their own (the opt-out, and machines with no GL/D3D interop);
# on the composition path (the default) both are visuals inside the pane
# window, so the pane window is what the pointer crosses there.
function Invoke-PresentPath([string]$Path, [bool]$Popup) {
    $script:label = "[$Path] "
    $script:errlog = Join-Path $env:TEMP "ghoztty-hover-activation-$Path-$PID.log"
    Remove-Item $script:errlog -ErrorAction SilentlyContinue
    Stop-RepoInstances
    if ($Popup) { $env:GHOZTTY_COMP_PRESENT = '0' } else { $env:GHOZTTY_COMP_PRESENT = '1' }
    try {
        $app = Start-OnTestDesktop -Exe $exe -StdErr $script:errlog -Arguments @(
            '--session-persistence=false', '--window-show-tab-bar=always',
            '--macos-pane-style=flat', '--macos-pane-header=false')
    } finally { Remove-Item env:GHOZTTY_COMP_PRESENT -ErrorAction SilentlyContinue }
    $appPid = [int]$app.Pid
    $w2 = Wait-TestWindow -ProcessId $appPid -Class 'GhozttyWindow'
    if ($w2 -eq [IntPtr]::Zero) { Write-TestAssertedNothing -Reason "$Path`: launch window not found" }

    Invoke-Tolerant { & $exe +new-window --target=hv1 2>$null | Out-Null }
    $script:w1 = [IntPtr]::Zero
    [void](Wait-Until {
            $tops = @(Get-TestWindows -ProcessId $appPid -Class 'GhozttyWindow' | Where-Object { $_.Hwnd -ne [int64]$w2 })
            if ($tops.Count -ge 1) { $script:w1 = [IntPtr]$tops[0].Hwnd; return $true }
            return $false
        } 10000)
    $w1 = $script:w1
    if ($w1 -eq [IntPtr]::Zero) { Write-TestAssertedNothing -Reason "$Path`: +new-window --target=hv1 opened no second window" }
    Set-TestWindowSize -Window $w1 -Width 1400 -Height 900 | Out-Null

    Invoke-Tolerant { & $exe +split --target=hv1 --direction=right "--view=$mdFile" 2>$null | Out-Null }
    [void](Wait-Until { $null -ne (Get-Child $w1 'GhozttyViewerNav') } 15000)
    Invoke-Tolerant { & $exe +split --target=hv1 --direction=down --name=hvs 2>$null | Out-Null }
    [void](Wait-Until { @(Get-TestChildWindows -Window $w1 -Class 'GhozttyTerminal' | Where-Object Visible).Count -ge 2 } 8000)
    Invoke-Tolerant { & $exe +stash --target=hvs 2>$null | Out-Null }
    [void](Wait-Until { $null -ne (Get-Child $w1 'GhozttyPaneSidebar') } 8000)
    # A banner on the terminal pane (viewer panes carry none - their banner
    # slot is terminal-only, ViewerPane.healOverlayZOrders).
    Invoke-Tolerant { & $exe +set-banner --target=hv1 'T3275 hover probe' 2>$null | Out-Null }
    if ($Popup) {
        [void](Wait-Until { @(Get-TestWindows -ProcessId $appPid -Class 'GhozttyBannerOverlay').Count -ge 1 } 8000)
    } else {
        # The composition banner is a visual with no window to wait on; give
        # the band the layout pass it pushes the pane down by.
        # settle: the comp banner has no window to wait on
        Start-Sleep -Milliseconds 800
    }

    $pane = Get-Child $w1 'GhozttyTerminal'
    $viewer = Get-Child $w1 'GhozttyViewer'
    $nav = Get-Child $w1 'GhozttyViewerNav'
    $sidebar = Get-Child $w1 'GhozttyPaneSidebar'
    $edit = @(Get-TestChildWindows -Window ([IntPtr]$(if ($nav) { $nav.Hwnd } else { 0 })) -Class 'Edit') | Select-Object -First 1
    $banner = @(Get-TestWindows -ProcessId $appPid -Class 'GhozttyBannerOverlay') | Select-Object -First 1
    $bar = @(Get-TestWindows -ProcessId $appPid -Class 'GhozttyScrollbar' |
            Where-Object { $pane -and $_.Left -ge $pane.Left -and $_.Left -le $pane.Right + 16 -and $_.Top -ge $pane.Top - 60 -and $_.Top -le $pane.Bottom }) | Select-Object -First 1
    $wr = Get-TestWindowRect -Window $w1
    Assert ($null -ne $pane) 'setup: hv1 has a terminal pane'
    Assert ($null -ne $viewer -and $null -ne $nav) 'setup: hv1 has a viewer pane with its nav bar'
    Assert ($null -ne $sidebar) 'setup: the stashed pane put the sidebar on screen'
    if ($Popup) {
        Assert ($null -ne $banner) 'setup: the banner is a popup window on this path'
        Assert ($null -ne $bar) 'setup: the scrollbar is a popup window on this path'
    }
    if (-not $pane -or -not $nav -or -not $viewer) { Write-TestAssertedNothing -Reason "$Path`: the surfaces to hover never came up" }

    # The other window must not COVER hv1: the grab handle samples the window
    # really under the cursor (and hides over another window), as the OS
    # would on a real hover of a background window's visible part.
    [void](Set-TestWindowPos -Window $w2 -X ($wr.Right + 40) -Y $wr.Top -Width 500 -Height 400)
    # Make the launch window the active one, then put the foreign app in front.
    Assert (Set-TestActiveWindow -Window $w2) 'setup: the other Ghoztty window is the active one'
    $script:foreign = New-TestForeignWindow -Visible -Rect @(($wr.Left + 20), ($wr.Bottom - 60), 120, 40)
    Assert ($script:foreign -ne [IntPtr]::Zero) 'setup: a foreign window exists'
    $s = [pscustomobject]@{
        W1 = $w1; W2 = $w2; Foreign = $script:foreign
        Focus = [int64](Get-TestFocusedWindow -Window $w1)
    }
    $z1 = Get-TestZIndex -Window $w1; $z2 = Get-TestZIndex -Window $w2; $zf = Get-TestZIndex -Window $script:foreign
    Assert ([int64](Get-TestActiveWindow -Window $w1) -eq [int64]$w2) 'setup: hv1 is NOT the active window'
    Assert ($z1 -gt $z2 -and $z1 -gt $zf) "setup: hv1 starts behind the other window and the foreign app (z hv1=$z1 hv2=$z2 foreign=$zf)"
    if ($NegativeControl) { Write-Host 'NEGATIVE CONTROL: the terminal-pane hover carries an app activation - this run MUST fail' }

    # --- each surface kind ---
    $c = Center $pane
    Test-Surface $s 'terminal pane' ([IntPtr]$pane.Hwnd) $c.X $c.Y -WithActivate:$NegativeControl
    Test-Surface $s 'terminal scrollbar edge' ([IntPtr]$pane.Hwnd) ($pane.Right - 4) $c.Y

    # The banner: its own popup on the popup path, the top of the pane window
    # on the composition path (where it also shares the grab-handle band).
    if ($banner) {
        $bc = Center $banner
        Test-Surface $s 'banner popup' ([IntPtr]$banner.Hwnd) $bc.X $bc.Y
    }
    Test-Surface $s 'terminal top band (banner, grab handle reveal)' ([IntPtr]$pane.Hwnd) ($pane.Left + 60) ($pane.Top + 6)

    # The grab handle: a resting hover in the top band brings it up - the reach
    # control for the pane's motion path - and then the handle itself is hovered.
    [void](Send-TestMouse -Window $w1 -Target ([IntPtr]$pane.Hwnd) -X $c.X -Y ($pane.Top + 6) -Action move)
    $script:handle = $null
    $up = Wait-Until {
        $script:handle = @(Get-TestWindows -ProcessId $appPid -Class 'GhozttyPaneGrabHandle') | Select-Object -First 1
        return ($null -ne $script:handle)
    } 3000
    Assert $up 'reach: the top-band hover brought the grab handle up (the hover reached the pane)'
    if ($script:handle) {
        $hc = Center $script:handle
        Test-Surface $s 'pane grab handle' ([IntPtr]$script:handle.Hwnd) $hc.X $hc.Y
    }

    $vc = Center $viewer
    Test-Surface $s 'viewer pane body' ([IntPtr]$viewer.Hwnd) $vc.X ($vc.Y + 60)
    # The reported repro: the viewer's address bar. The field is painted by the
    # nav bar (its Edit stays hidden until the field is clicked), so the point
    # is the field's rect when the Edit exists, else the nav bar's right half.
    $ax = if ($edit) { [int](($edit.Left + $edit.Right) / 2) } else { [int]($nav.Left + $nav.Width * 0.6) }
    $ay = [int](($nav.Top + $nav.Bottom) / 2)
    Test-Surface $s 'viewer address bar' ([IntPtr]$nav.Hwnd) $ax $ay
    Test-Surface $s 'viewer nav buttons' ([IntPtr]$nav.Hwnd) ($nav.Left + 20) $ay

    $sc = Center $sidebar
    Test-Surface $s 'pane sidebar' ([IntPtr]$sidebar.Hwnd) $sc.X ($sidebar.Top + 40)
    if ($bar) {
        $rc = Center $bar
        Test-Surface $s 'scrollbar popup' ([IntPtr]$bar.Hwnd) $rc.X $rc.Y
    }

    # The tab strip and the caption buttons share the window's own top band;
    # Send-TestMouse routes them through the window's hit test.
    Test-Surface $s 'tab strip' $w1 ($wr.Left + 160) ($wr.Top + 14)
    Test-Surface $s 'caption buttons' $w1 ($wr.Right - 30) ($wr.Top + 14)

    # --- positive control: an app activation of hv1 IS seen by the oracles ---
    # A posted click cannot be the control: off the input desktop nothing
    # turns it into WM_MOUSEACTIVATE, so only the app's own activation path
    # (`+new-window --target=<existing> --focus`, cli-focus-policy.ps1 K) moves
    # the active window here - which is exactly the kind of call a steal is.
    $before = Get-ActivationCount $s.W1
    Invoke-Tolerant { & $exe +new-window --target=hv1 --focus 2>$null | Out-Null }
    $activated = Wait-Until { [int64](Get-TestActiveWindow -Window $w1) -eq [int64]$w1 } 3000
    Assert $activated 'positive control: an app activation DOES make hv1 the active window'
    $logged = Wait-Until { (Get-ActivationCount $s.W1) -gt $before } 3000
    Assert $logged "positive control: and the app logs 'window activated hwnd=<hv1>'"

    Assert (-not ($app.Process -and $app.Process.HasExited)) 'no crash'
    $script:launched += $script:GhozttyTestDesktopPids
    [void](Remove-TestForeignWindow -Window $script:foreign)
    $script:foreign = [IntPtr]::Zero
    # The kill below is ours, not a crash for the postmortem to report.
    foreach ($r in $script:GhozttyTestDesktopLaunches) { if ($r.Pid -eq $appPid) { $r.Killed = $true } }
    Stop-RepoInstances
}

Stop-RepoInstances
Set-Content -Path $mdFile -Value "# hover activation`n`nA viewer pane for T3275." -Encoding ascii
Start-TestForegroundWatch
$td = New-TestDesktop -Interactive:$Interactive
$script:launched = @()
$script:foreign = [IntPtr]::Zero
$script:label = ''

try {
    Invoke-PresentPath -Path 'comp' -Popup $false
    Invoke-PresentPath -Path 'popup' -Popup $true
    $script:label = ''
    Complete-TestBody
} finally {
    if ($script:foreign -ne [IntPtr]::Zero) { [void](Remove-TestForeignWindow -Window $script:foreign) }
    Remove-TestDesktop
    Stop-RepoInstances
    Remove-Item $mdFile -ErrorAction SilentlyContinue
}
$launched = $script:launched

$fgSeen = @(Stop-TestForegroundWatch)
if (-not $Interactive -and $env:GHOZTTY_TEST_INTERACTIVE -ne '1') {
    $launched = @($launched | Select-Object -Unique)
    Assert ($fgSeen.Count -gt 0) 'the foreground watcher actually sampled (negative control)'
    $leaked = @($launched | Where-Object { $fgSeen -contains $_ })
    Assert ($leaked.Count -eq 0) 'no test-desktop app ever became foreground on the interactive desktop'
}

Write-Host ''
if ($script:fail -eq 0 -and -not $NegativeControl) {
    $ErrorActionPreference = 'Continue'
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $repo 'scripts\guard-due.ps1') `
        update -Guard hover-activation -Repo $repo 2>&1 | ForEach-Object { "  $_" }
}
Write-TestVerdict -Label 'T3275 HOVER ACTIVATION' -Pass $script:pass -Fail $script:fail
