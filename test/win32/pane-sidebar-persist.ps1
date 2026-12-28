# @timing-sensitive - red beside other scripts (launch and log waits miss under load), green alone (T4643 due sweep, 2026-12-28)
# T1847 acceptance: the pane sidebar's pin, hidden flag and width survive a
# restart (Mac `PaneSidebarState` keeps the new-window defaults in
# UserDefaults, and `SessionLayoutManifest` records each window's pin and
# hidden flags).
#
# Two stores, two sections:
#
#   A. The new-window DEFAULTS (`%LOCALAPPDATA%\ghoztty\pane_sidebar-debug`),
#      session persistence OFF so nothing is restored and every window is new:
#        1. A fresh profile opens on the rail and has written no file.
#        2. The pin writes `1 0 240`; an edge drag to 300 writes `1 0 300`.
#        3. Relaunched, the new window opens PINNED at 300 DIP.
#        4. ctrl+shift+s writes `1 1 300`; relaunched, the sidebar is hidden.
#   B. The per-window flags in the SESSION LAYOUT, persistence ON:
#        5. A pinned window records `"pane_sidebar_pinned":true` in the
#           manifest.
#        6. With the defaults file rewritten to "unpinned", the restored window
#           comes back on the RAIL: the flags are every window's (T2336, Mac
#           b07b7fa0b), so a restore applies only the per-window part and the
#           recorded copy - kept for an older build - is never applied, or
#           windows restored one after another would fight over them.
#        7. A manifest with the fields stripped (a pre-T1847 one) restores the
#           window on the defaults too: the rail.
#   C. The sidebar's own list ORDER (T2302), persistence ON:
#        8. No order is written until a reorder; a manifest carrying one
#           (a closed pane's id, then the live pane's) is restored and
#           re-recorded holding the live pane alone - Mac never persists a
#           closed pane.
#   D. The all-windows SCOPE (T2564, Mac 8aefd0c91), persistence OFF:
#        9. A defaults file from before the scope persisted (three fields)
#           opens in ALL WINDOWS, its one window folded with no search;
#           turning the scope off writes `1 0 240 0` and a relaunch opens in
#           this window; turning it back on writes `1 0 240 1` and a relaunch
#           opens in all windows again.
#   E. The configured START (T2588, Mac 92ab0c9f1 `macos-pane-sidebar`),
#      persistence OFF:
#       10. Over an expanded file, `collapsed` opens on the rail and `hidden`
#           opens hidden, and neither writes the file; shown again, the hidden
#           start's sidebar is the remembered panel. Over a rail file,
#           `expanded` opens the panel and leaves the file; `remember` opens
#           as the file says. (A reload's changed-only rule is the none
#           lane's `T2588:` tests.)
#
# Isolation: LOCALAPPDATA points at a throwaway dir for every launched
# instance, so the defaults file, the manifest and the agent state dir are all
# this run's own. Runs on a BACKGROUND desktop (lib\TestDesktop.ps1) and never
# takes the user's foreground - asserted by the foreground watcher.
# -NegativeControl deletes the defaults file before the step-3 relaunch, so
# the window opens on the rail and the run MUST fail.
#
#   powershell -NoProfile -File test\win32\pane-sidebar-persist.ps1
param(
    [string]$Exe = 'D:\git\ghoztty\zig-out\bin\ghoztty.exe',
    [switch]$NegativeControl,
    [switch]$Interactive
)

. (Join-Path $PSScriptRoot 'lib\CleanSlate.ps1')
$ErrorActionPreference = 'Continue'
$script:failures = 0
$script:passes = 0
# A launch that found another instance on the shared pipe would forward and
# exit; this run's instances answer only to it.
. (Join-Path $PSScriptRoot 'lib\Isolation.ps1')
[void](Set-GhozttyTestIsolation -Tag 't1847')

function Assert($name, $cond) {
    if ($cond) { "  PASS $name"; $script:passes++ } else { "  FAIL $name"; $script:failures++ }
}
. (Join-Path $PSScriptRoot 'lib\TestDesktop.ps1')
. (Join-Path $PSScriptRoot 'lib\ChromeGeometry.ps1')

$fakeLocal = Join-Path $env:TEMP ("ghoztty-t1847-" + [Guid]::NewGuid().ToString('N').Substring(0, 8))
New-Item -ItemType Directory -Force -Path (Join-Path $fakeLocal 'ghoztty') | Out-Null
$prefFile = Join-Path $fakeLocal 'ghoztty\pane_sidebar-debug'
$manifest = Get-GhozttySessionLayoutPath -Root $fakeLocal
$errlog = Join-Path $fakeLocal 'app-stderr.log'

function Read-Pref { if (Test-Path $prefFile) { (Get-Content $prefFile -Raw).Trim() } else { '<absent>' } }
function Wait-Pref([string]$Want, [int]$Ms = 4000) {
    $deadline = (Get-Date).AddMilliseconds($Ms)
    do {
        if ((Read-Pref) -eq $Want) { return $true }
        Start-Sleep -Milliseconds 150
    } while ((Get-Date) -lt $deadline)
    return $false
}
# The last line of this launch's log matching $Pattern, waiting up to $Ms.
function Wait-LogLine([string]$Pattern, [int]$Ms = 5000) {
    $deadline = (Get-Date).AddMilliseconds($Ms)
    do {
        $hit = @(Get-Content $script:errlog -ErrorAction SilentlyContinue | Where-Object { $_ -match $Pattern }) | Select-Object -Last 1
        if ($hit) { return $hit }
        Start-Sleep -Milliseconds 150
    } while ((Get-Date) -lt $deadline)
    return $null
}
# The panel header's all-windows toggle, client coordinates
# (pane-sidebar-all-windows.ps1's Get-ScopeCenter).
function Get-ScopePoint($sb) {
    $margin = Px 12; $card = Px 52; $tile = Px 28
    $inset = [int][math]::Truncate(($card - $tile) / 2)
    return @{ X = $sb.Width - (Px 4) - [int]($tile / 2); Y = $margin + $inset + [int]($tile / 2) }
}
function Read-Manifest { if (Test-Path $manifest) { Get-Content $manifest -Raw } else { '' } }
function Wait-Manifest([string]$Pattern, [int]$Ms = 6000) {
    $deadline = (Get-Date).AddMilliseconds($Ms)
    do {
        if ((Read-Manifest) -match $Pattern) { return $true }
        Start-Sleep -Milliseconds 200
    } while ((Get-Date) -lt $deadline)
    return $false
}
# No BOM: PS 5.1's UTF8 encoding writes one, the JSON parser rejects the file,
# and restore silently falls back to a fresh window (session-restore-maximized.ps1).
function Write-NoBom([string]$Path, [string]$Text) {
    [System.IO.File]::WriteAllText($Path, $Text, (New-Object System.Text.UTF8Encoding $false))
}

function Get-Sidebar($top) { @(Get-TestChildWindows -Window $top -Class 'GhozttyPaneSidebar') | Select-Object -First 1 }
function Get-Panes($top) { @(Get-TestChildWindows -Window $top -Class 'GhozttyTerminal') }
function Px([double]$Dip) { Get-TestChromeDip -Dip $Dip -Scale $script:scale }
function Near([int]$A, [int]$B) { [math]::Abs($A - $B) -le 2 }
function Width-Is($top, [double]$Dip) {
    $sb = Get-Sidebar $top
    # T2290: an expanded column is the card at $Dip in the rail's 12 DIP
    # insets; the 76 DIP rail is already a column width.
    $want = if ($Dip -eq 76) { Px 76 } else { (Px 12) + (Px $Dip) + (Px 12) }
    return ($null -ne $sb -and $sb.Visible -and (Near $sb.Width $want))
}
function Describe($top) {
    $sb = Get-Sidebar $top
    if ($null -eq $sb) { return '<none>' }
    return "visible=$($sb.Visible) width=$($sb.Width)"
}

# The rail's pin: centered in the 28 DIP tile at the top of the 52 DIP card,
# which sits a 12 DIP margin in (pane-sidebar.ps1's Get-PinCenter).
function Get-RailPin($sb) {
    $margin = Px 12; $card = Px 52; $tile = Px 28
    $inset = [int][math]::Truncate(($card - $tile) / 2)
    return @{ X = $sb.Left + $margin + $inset + [int]($tile / 2); Y = $sb.Top + $margin + $inset + [int]($tile / 2) }
}
function Invoke-EdgeDrag($top, $target, [int]$x0, [int]$y, [double[]]$steps) {
    $ok = Send-TestMouse -Window $top -Target ([IntPtr]$target) -X $x0 -Y $y -Action down
    $x = $x0
    foreach ($s in $steps) {
        $x = $x0 + (Px $s)
        [void](Send-TestMouse -Window $top -Target ([IntPtr]$target) -X $x -Y $y -Action move)
        Start-Sleep -Milliseconds 120
    }
    [void](Send-TestMouse -Window $top -Target ([IntPtr]$target) -X $x -Y $y -Action up)
    Start-Sleep -Milliseconds 500
    return $ok
}
function Send-HideChord($top) {
    $p = @(Get-Panes $top) | Select-Object -First 1
    if ($null -eq $p) { return $false }
    [void](Focus-TestWindow -Window $top -Child ([IntPtr]$p.Hwnd))
    $r = Send-TestKeys -Window $top -Target ([IntPtr]$p.Hwnd) -Modifiers ctrl,shift -Key S
    Start-Sleep -Milliseconds 600
    return $r
}

# Launch with LOCALAPPDATA redirected; returns the top window. Keeps the
# placement memory (and so the defaults file) - the relaunch half of every
# step is the subject.
function Launch([bool]$Persist, [string[]]$Extra = @()) {
    $saved = $env:LOCALAPPDATA
    $env:LOCALAPPDATA = $fakeLocal
    $flag = if ($Persist) { '--session-persistence=true' } else { '--session-persistence=false' }
    try {
        # persistence: per section - OFF for the defaults file (A), ON for the manifest (B).
        $a = Start-OnTestDesktop -Exe $Exe -StdErr $script:errlog -KeepWindowPlacement `
            -Arguments (@($flag, '--macos-pane-style=flat') + $Extra)
    } finally { $env:LOCALAPPDATA = $saved }
    Start-Sleep -Seconds 3
    $script:app = $a
    $script:launched += $a.Pid
    $t = Wait-TestWindow -ProcessId $a.Pid -Class 'GhozttyWindow'
    if ($t -ne [IntPtr]::Zero) {
        $dpi = Get-TestWindowDpi -Window $t
        if ($dpi -gt 0) { $script:scale = $dpi / 96.0 }
        # Wide enough for the pinned panel (>= 720 DIP).
        [void](Set-TestWindowSize -Window $t -Width (Px 1100) -Height (Px 700))
        Start-Sleep -Milliseconds 700
    }
    return $t
}
function Stop-App {
    if ($script:app) { Stop-Process -Id $script:app.Pid -Force -ErrorAction SilentlyContinue }
    Start-Sleep -Milliseconds 800
}

. (Join-Path $PSScriptRoot 'lib\Transcript.ps1')
$transcript = New-TestTranscript -Name 't1847'

[void](Stop-RepoGhoztty -Exe $Exe -SettleMs 500)
Start-TestForegroundWatch
$td = New-TestDesktop -Interactive:$Interactive
$script:launched = @()
$script:reachedEnd = $false
$script:scale = 1.0

& {
try {
    Assert-GhozttyPrivateEndpoint -Exe $Exe

    "== 1: a fresh profile opens on the rail and writes nothing"
    $top = Launch $false
    if ($top -eq [IntPtr]::Zero) { "  SETUP FAIL: top window not found"; $script:failures++; return }
    Assert "window is NOT enumerable on the interactive desktop" (-not (Test-TestDesktopLeak -ProcessId $script:app.Pid))
    Assert "the 76 DIP rail is up ($(Describe $top))" (Width-Is $top 76)
    Assert "no defaults file yet ($(Read-Pref))" ((Read-Pref) -eq '<absent>')

    "== 2: the pin and an edge drag write the defaults file"
    $sb = Get-Sidebar $top
    $pin = Get-RailPin $sb
    Assert "pin click delivered" (Send-TestMouse -Window $top -Target ([IntPtr]$sb.Hwnd) -X $pin.X -Y $pin.Y -Action click)
    Start-Sleep -Milliseconds 600
    Assert "pinned: the 240 DIP panel ($(Describe $top))" (Width-Is $top 240)
    Assert "the file says pinned, shown, 240 ($(Read-Pref))" (Wait-Pref '1 0 240 1')
    $sb = Get-Sidebar $top
    [void](Invoke-EdgeDrag $top $sb.Hwnd ($sb.Right - 2) ($sb.Top + (Px 300)) @(30, 60))
    Assert "the drag widened the panel to 300 ($(Describe $top))" (Width-Is $top 300)
    Assert "the drag's end wrote the width ($(Read-Pref))" (Wait-Pref '1 0 300 1')
    Stop-App

    "== 3: relaunched, a new window opens pinned at the remembered width"
    if ($NegativeControl) {
        "  NEGATIVE CONTROL: deleting the defaults file - this run MUST fail"
        Remove-Item $prefFile -Force -ErrorAction SilentlyContinue
    }
    $top = Launch $false
    Assert "relaunched" ($top -ne [IntPtr]::Zero)
    Assert "the new window is pinned at 300 DIP ($(Describe $top))" (Width-Is $top 300)

    "== 4: hidden survives a restart too"
    Assert "ctrl+shift+s delivered" (Send-HideChord $top)
    $sb = Get-Sidebar $top
    Assert "the sidebar is hidden ($(Describe $top))" ($null -eq $sb -or -not $sb.Visible)
    Assert "the file says hidden ($(Read-Pref))" (Wait-Pref '1 1 300 1')
    Stop-App
    $top = Launch $false
    $sb = Get-Sidebar $top
    Assert "relaunched, the new window's sidebar is hidden ($(Describe $top))" ($top -ne [IntPtr]::Zero -and ($null -eq $sb -or -not $sb.Visible))
    Assert "ctrl+shift+s shows it again" (Send-HideChord $top)
    Assert "pinned at 300 again ($(Describe $top))" (Width-Is $top 300)
    Assert "the file says shown ($(Read-Pref))" (Wait-Pref '1 0 300 1')
    Stop-App

    "== 5: a pinned window records its flags in the session layout"
    Remove-Item $manifest -Force -ErrorAction SilentlyContinue
    $top = Launch $true
    Assert "launched with persistence on" ($top -ne [IntPtr]::Zero)
    Assert "it opens pinned from the defaults ($(Describe $top))" (Width-Is $top 300)
    # Any layout change schedules a manifest write; a resize is one.
    [void](Set-TestWindowSize -Window $top -Width (Px 1120) -Height (Px 700))
    Assert "the manifest records pane_sidebar_pinned:true" (Wait-Manifest '"pane_sidebar_pinned"\s*:\s*true')
    Assert "and pane_sidebar_hidden:false" ((Read-Manifest) -match '"pane_sidebar_hidden"\s*:\s*false')
    Stop-App

    "== 6: the defaults, not the manifest's copy, decide the restored flags (T2336)"
    Write-NoBom $prefFile "0 0 240`n"
    Assert "setup: the manifest carries the window's pinned copy" ((Read-Manifest) -match '"pane_sidebar_pinned"\s*:\s*true')
    $top = Launch $true
    Assert "restored" ($top -ne [IntPtr]::Zero)
    Assert "the restored window is on the RAIL, the shared default ($(Describe $top))" (Width-Is $top 76)
    Assert "and the default is left as it was ($(Read-Pref))" (Wait-Pref '0 0 240')
    Stop-App

    "== 7: a manifest without the fields restores on the defaults"
    $m = Read-Manifest
    $stripped = $m -replace ',\s*"pane_sidebar_(pinned|hidden)"\s*:\s*(true|false)', ''
    Assert "setup: both fields stripped" ($stripped -ne $m -and $stripped -notmatch 'pane_sidebar_')
    Write-NoBom $manifest $stripped
    Write-NoBom $prefFile "0 0 240`n"
    $top = Launch $true
    Assert "restored" ($top -ne [IntPtr]::Zero)
    Assert "the window is on the rail, the default ($(Describe $top))" (Width-Is $top 76)
    Stop-App

    "== 8: the sidebar's own order (T2302) is restored and re-recorded, pruned to the window's panes"
    $m = Read-Manifest
    Assert "no order is written before the first reorder" ($m -notmatch 'pane_sidebar_order')
    $leafId = $null
    try {
        $j = $m | ConvertFrom-Json
        foreach ($n in @($j.windows[0].tabs[0].nodes)) {
            if ($n.leaf -and $n.leaf.pane_id) { $leafId = [string]$n.leaf.pane_id; break }
        }
    } catch { }
    Assert "setup: the restored pane has a stable id ($leafId)" ($leafId -match '^[0-9A-Fa-f-]{36}$')
    $ghost = '00000000-0000-4000-8000-0000000000AA'
    $withOrder = ([regex]'\{\s*"id"\s*:').Replace($m, "{`"pane_sidebar_order`":[`"$ghost`",`"$leafId`"],`"id`":", 1)
    Assert "setup: an order naming a closed pane and the live one is in the manifest" ($withOrder -match 'pane_sidebar_order')
    Write-NoBom $manifest $withOrder
    $top = Launch $true
    Assert "restored" ($top -ne [IntPtr]::Zero)
    [void](Set-TestWindowSize -Window $top -Width (Px 1120) -Height (Px 700))
    Assert "the re-recorded order keeps the live pane" (Wait-Manifest ('"pane_sidebar_order"\s*:\s*\[\s*"' + $leafId + '"\s*\]'))
    Assert "and drops the pane the window does not hold" ((Read-Manifest) -notmatch $ghost)
    Stop-App

    "== 9: the all-windows scope is on at launch and remembers being left off (T2564)"
    Write-NoBom $prefFile "1 0 240`n"
    $script:errlog = Join-Path $fakeLocal 'app-stderr-scope1.log'
    $top = Launch $false
    Assert "launched from a three-field defaults file" ($top -ne [IntPtr]::Zero)
    Assert "it opens in all windows (log)" ($null -ne (Wait-LogLine 'pane sidebar scope at launch all_windows=true'))
    $g = Wait-LogLine 'pane sidebar all-windows groups=1 '
    Assert "...its one window folded, no search ($g)" ($null -ne $g -and $g -match ' search=0 ' -and $g -match ' folded=1 ')
    $sb = Get-Sidebar $top
    Assert "scope click delivered" (Send-TestMouse -Window $top -Target ([IntPtr]$sb.Hwnd) -X ($sb.Left + (Get-ScopePoint $sb).X) -Y ($sb.Top + (Get-ScopePoint $sb).Y) -Action click)
    Assert "the click turned the scope off (log)" ($null -ne (Wait-LogLine 'pane sidebar scope all_windows=false'))
    Assert "the file says this window ($(Read-Pref))" (Wait-Pref '1 0 240 0')
    Stop-App
    $script:errlog = Join-Path $fakeLocal 'app-stderr-scope2.log'
    $top = Launch $false
    Assert "relaunched, it opens in this window (log)" ($null -ne (Wait-LogLine 'pane sidebar scope at launch all_windows=false'))
    $sb = Get-Sidebar $top
    Assert "scope click delivered" (Send-TestMouse -Window $top -Target ([IntPtr]$sb.Hwnd) -X ($sb.Left + (Get-ScopePoint $sb).X) -Y ($sb.Top + (Get-ScopePoint $sb).Y) -Action click)
    Assert "the click turned the scope on (log)" ($null -ne (Wait-LogLine 'pane sidebar scope all_windows=true'))
    Assert "the file says all windows ($(Read-Pref))" (Wait-Pref '1 0 240 1')
    Stop-App
    $script:errlog = Join-Path $fakeLocal 'app-stderr-scope3.log'
    $top = Launch $false
    Assert "relaunched, it opens in all windows again (log)" ($null -ne (Wait-LogLine 'pane sidebar scope at launch all_windows=true'))
    Stop-App

    "== 10: macos-pane-sidebar forces the start and is never remembered (T2588, Mac 92ab0c9f1)"
    Write-NoBom $prefFile "1 0 300 1`n"
    $script:errlog = Join-Path $fakeLocal 'app-stderr-start1.log'
    $top = Launch $false @('--macos-pane-sidebar=collapsed')
    Assert "collapsed: launched over an expanded defaults file" ($top -ne [IntPtr]::Zero)
    Assert "collapsed: the window opens on the RAIL ($(Describe $top))" (Width-Is $top 76)
    Assert "collapsed: the start is logged" ($null -ne (Wait-LogLine 'pane sidebar start=collapsed moved=true'))
    Stop-App
    Assert "collapsed: the file keeps the user's expanded choice ($(Read-Pref))" ((Read-Pref) -eq '1 0 300 1')

    $script:errlog = Join-Path $fakeLocal 'app-stderr-start2.log'
    $top = Launch $false @('--macos-pane-sidebar=hidden')
    $sb = Get-Sidebar $top
    Assert "hidden: the window opens with no sidebar ($(Describe $top))" ($top -ne [IntPtr]::Zero -and ($null -eq $sb -or -not $sb.Visible))
    Assert "hidden: the file is untouched ($(Read-Pref))" ((Read-Pref) -eq '1 0 300 1')
    Assert "hidden: ctrl+shift+s shows it" (Send-HideChord $top)
    Assert "hidden: shown, it is the remembered 300 DIP panel ($(Describe $top))" (Width-Is $top 300)
    Assert "hidden: the toggle is the user's and is written ($(Read-Pref))" (Wait-Pref '1 0 300 1')
    Stop-App

    Write-NoBom $prefFile "0 0 240 1`n"
    $script:errlog = Join-Path $fakeLocal 'app-stderr-start3.log'
    $top = Launch $false @('--macos-pane-sidebar=expanded')
    Assert "expanded: the window opens on the 240 DIP panel over a rail default ($(Describe $top))" (Width-Is $top 240)
    Stop-App
    Assert "expanded: the file keeps the rail ($(Read-Pref))" ((Read-Pref) -eq '0 0 240 1')

    $script:errlog = Join-Path $fakeLocal 'app-stderr-start4.log'
    $top = Launch $false @('--macos-pane-sidebar=remember')
    Assert "remember: the window opens as the file left it, the rail ($(Describe $top))" (Width-Is $top 76)
    Stop-App

    $script:reachedEnd = $true
} catch {
    "  FAIL body threw: $($_.Exception.Message)"
    $script:failures++
} finally {
    Remove-TestDesktop
    [void](Stop-RepoGhoztty -Exe $Exe -SettleMs 500)
}

Assert "the body ran to its last section" ($script:reachedEnd -eq $true)
$fgSeen = @(Stop-TestForegroundWatch)
if (-not $Interactive -and $env:GHOZTTY_TEST_INTERACTIVE -ne '1') {
    $launched = @($script:launched | Select-Object -Unique)
    Assert "the foreground watcher actually sampled (negative control)" ($fgSeen.Count -gt 0)
    $leaked = @($launched | Where-Object { $fgSeen -contains $_ })
    Assert "no test-desktop app ever became foreground on the interactive desktop" ($leaked.Count -eq 0)
}
Remove-Item -Recurse -Force $fakeLocal -ErrorAction SilentlyContinue

} 2>&1 | Tee-Object -FilePath $transcript

Complete-TestBody  # T1039: the run reached the end of its body

if ($script:failures -eq 0 -and -not $NegativeControl) {
    $repo = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $repo 'scripts\guard-due.ps1') `
        update -Guard pane-sidebar-persist -Repo $repo 2>&1 | ForEach-Object { "  $_" }
}

""
exit (Complete-TestTranscript -Name 't1847' -Path $transcript `
        -Label 'T1847 ACCEPTANCE' -Pass $script:passes -Fail $script:failures).Code
