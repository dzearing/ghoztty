# @timing-sensitive - it measures wall-clock cost, so it runs with nothing beside it (scripts/acceptance-parallel.ps1, T1960).
# switch-timing.ps1 - T4643: what a single-window workspace switch costs on a
# RELEASE build, from a real click on the pane sidebar's all-windows list.
#
# The user's bar (T4635): a switch hands the shared window over in 30 ms or
# less, and the picture lands within 50 ms of the click. The app logs both on
# every sidebar switch (app_workspace.zig showWorkspace):
#
#   workspace hand-off surrender_us=.. adopt_us=.. total_us=..        (the work)
#   workspace hand-off steps ...                       (which step took it)
#   workspace switch timing click_to_commit_us=.. click_to_present_us=..
#
# This script opens four workspaces in one window - a terminal, two split
# terminals, a markdown viewer and an HTML viewer - visits each once (warm-up,
# not scored), then clicks -Switches more sidebar headers round the four and
# asserts the p90 (nearest rank) of total_us and click_to_present_us.
#
# A Debug build's own checks inflate the steps being measured (single-window-
# mode.ps1 B4n reads ~9 ms for a_show_tab where a release reads it lower or
# higher), so the bar is judged on a release build: run with -ExePath pointing
# at a ReleaseSafe (or ReleaseFast) prefix. All three isolating knobs are set
# (lib\Isolation.ps1 -ReleaseSandbox), so the run never dials the user's agent
# or pipe. Build it first:
#
#   $env:ZIG_GLOBAL_CACHE_DIR = 'D:\zig-global-cache'
#   zig build -Dapp-runtime=win32 -Doptimize=ReleaseSafe --prefix zig-out-releasesafe
#   powershell -NoProfile -File test\win32\switch-timing.ps1 -ExePath zig-out-releasesafe\bin\ghoztty.exe
#
# A release build compiles the sidebar's row-geometry lines out; this run sets
# GHOZTTY_SIDEBAR_GEOMETRY_LOG=1 so they are written (sidebar_refresh.zig
# geometryLogOn), which is how it knows where each header is to click.
#
# The default -ExePath is this checkout's Debug zig-out: the run then scores
# that the lines are there and every switch was timed, and REPORTS the
# percentiles without holding them to the release bar (a Debug figure is not
# the user's). -Budget forces the bar on any build.
#
# With the display off, DWM's vblank clock keeps ticking but nothing presents,
# and the box is not the user's (T4182): a missed bar then is a SKIP naming
# the display. -NegativeControl sets both bars to 1 us and MUST go red.
#
# T4690 regression: after each timed terminal, split and viewer switch, the
# shared window must retain one visible sidebar with the same HWND. A cut-path
# run must finish every switch without duplicating that sidebar or crashing.
# Post-switch assertions happen after the timing sample and fade settle.
# -PaneCut -Switches 12 launches only the Debug app with the cut seam and
# stamps switch-timing-cut; the 20-switch default stays uncut and stamps only
# switch-timing. The caller's environment is restored after launch.
# Runs on the background test desktop; touches only repo zig-out* processes.
param(
    [string]$ExePath,
    [int]$Switches = 20,
    [int]$TotalP90Ms = 30,
    [int]$PresentP90Ms = 50,
    [switch]$Budget,
    [switch]$NegativeControl,
    [switch]$PaneCut = ($env:GHOZTTY_TEST_PANE_CUT -match '^[ \t\r\n]*(1|true|on)[ \t\r\n]*$'),
    [string]$KeepLog,
    [switch]$Interactive
)

. (Join-Path $PSScriptRoot 'lib\CleanSlate.ps1')
$ErrorActionPreference = 'Stop'
$repo = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
$ownExe = Join-Path $repo 'zig-out\bin\ghoztty.exe'
$exe = $ownExe
if ($ExePath) {
    $exe = if ([IO.Path]::IsPathRooted($ExePath)) { $ExePath } else { [IO.Path]::GetFullPath((Join-Path $repo $ExePath)) }
}

. (Join-Path $PSScriptRoot 'lib\TestDesktop.ps1')
. (Join-Path $PSScriptRoot 'lib\PaneCapture.ps1')   # Invoke-GhozttyIpc
. (Join-Path $PSScriptRoot 'lib\TestScore.ps1')
. (Join-Path $PSScriptRoot 'lib\BuildMode.ps1')
. (Join-Path $PSScriptRoot 'lib\UserPresence.ps1')  # Get-DisplayState
. (Join-Path $PSScriptRoot 'lib\Isolation.ps1')
. (Join-Path $PSScriptRoot 'lib\ChromeGeometry.ps1')  # Get-TestChromeDip

if (-not (Test-Path $exe)) {
    Write-Host "  no build at $exe - build a release prefix first (see the header)"
    Write-TestAssertedNothing -Reason "no exe at $exe" -Label 'switch-timing'
}

$mode = Get-GhozttyBuildMode -Exe $exe
$release = $mode -ne 'Debug'
Write-Host "  build: $exe (mode $mode)"
if ($PaneCut -and $release) {
    Write-TestAssertedNothing -Reason '-PaneCut requires a Debug build' -Label 'switch-timing'
}
if ($release) {
    [void](Set-GhozttyTestIsolation -Tag 'swt' -ReleaseSandbox)
} else {
    $env:GHOZTTY_PIPE_SUFFIX = "-swt$PID"
}
Assert-GhozttyIsolatedBuild -Exe $exe -Allow:$release | Out-Null
$scoreBar = $release -or $Budget -or $NegativeControl
if ($NegativeControl) { $TotalP90Ms = 0; $PresentP90Ms = 0 }

$script:pass = 0
$script:fail = 0
$script:skipped = 0
function Assert([bool]$cond, [string]$label) {
    if ($cond) { $script:pass++; Write-Host "PASS  $label" }
    else { $script:fail++; Write-Host "FAIL  $label" -ForegroundColor Red }
}

$work = Join-Path $env:TEMP "ghoztty-swt-$PID"
New-Item -ItemType Directory -Force -Path $work | Out-Null
$errlog = Join-Path $work 'stderr.log'
$md = Join-Path $work 'page.md'
$html = Join-Path $work 'page.html'
[IO.File]::WriteAllText($md, "# Switch timing`n`nA markdown page in a parked workspace.`n`n- one`n- two`n- three`n")
[IO.File]::WriteAllText($html, "<!DOCTYPE html><html><body style='font-family:sans-serif'><h1>Switch timing</h1><p>An HTML page in a parked workspace.</p></body></html>")

function Log-Lines { return @(Get-Content $errlog -ErrorAction SilentlyContinue) }
function Log-Count { return @(Log-Lines).Count }
# The LAST line matching after line $From, once one has appeared.
function Last-Line([int]$From, [string]$Pattern, [int]$Ms = 4000) {
    $deadline = (Get-Date).AddMilliseconds($Ms)
    do {
        $hit = @(Log-Lines | Select-Object -Skip $From | Where-Object { $_ -match $Pattern }) | Select-Object -Last 1
        if ($hit) { return [string]$hit }
        Start-Sleep -Milliseconds 100
    } while ((Get-Date) -lt $deadline)
    return ''
}
function Heads([string]$line) {
    $out = @()
    if ($line -match ' heads=(\S*)') {
        foreach ($h in ($Matches[1] -split ';' | Where-Object { $_ })) {
            if ($h -match '^([PWU])(\d+)@(-?\d+),(-?\d+)$') { $out += , @{ Kind = $Matches[1]; Group = [int]$Matches[2]; X = [int]$Matches[3]; Y = [int]$Matches[4] } }
        }
    }
    return , $out
}
function Point([string]$line, [string]$field) {
    if ($line -match (" $field=(-?\d+),(-?\d+)")) { return @{ X = [int]$Matches[1]; Y = [int]$Matches[2] } }
    return $null
}
# Nearest-rank percentile of a list of numbers.
function Pctl([double[]]$v, [double]$p) {
    if ($v.Count -eq 0) { return -1 }
    $s = @($v | Sort-Object)
    $k = [int][math]::Ceiling($p / 100.0 * $s.Count) - 1
    return $s[[math]::Max(0, [math]::Min($s.Count - 1, $k))]
}

[void](Stop-RepoGhoztty -Exe $exe -AppOnly -SettleMs 500)
Start-TestForegroundWatch
$td = New-TestDesktop -Interactive:$Interactive
$app = $null
$displaySeen = New-Object System.Collections.Generic.List[string]
$displaySeen.Add((Get-DisplayState))
$env:GHOZTTY_SIDEBAR_GEOMETRY_LOG = '1'

try {
    # Honor the original environment-only control as well as -PaneCut.
    # Only the app needs the override, not subsequent helpers or the caller.
    $savedPaneCut = [Environment]::GetEnvironmentVariable('GHOZTTY_TEST_PANE_CUT', 'Process')
    try {
        if ($PaneCut) { $env:GHOZTTY_TEST_PANE_CUT = '1' }
        else { Remove-Item Env:GHOZTTY_TEST_PANE_CUT -ErrorAction SilentlyContinue }
        $app = Start-OnTestDesktop -Exe $exe -StdErr $errlog -AllowReleaseBuild:$release -Arguments @(
            '--config-default-files=false', '--session-persistence=false', '--background=#101014',
            '--macos-window-mode=single', '--macos-pane-sidebar=expanded', '--macos-pane-header=false')
    } finally {
        [Environment]::SetEnvironmentVariable('GHOZTTY_TEST_PANE_CUT', $savedPaneCut, 'Process')
    }
    if (-not $app -or ($app.Process -and $app.Process.HasExited)) {
        Write-TestAssertedNothing -Reason 'the GUI did not come up' -Label 'switch-timing'
    }
    $shared = Wait-TestWindow -ProcessId $app.Pid -Class 'GhozttyWindow' -TimeoutMs 20000
    if ($shared -eq [IntPtr]::Zero) { Write-TestAssertedNothing -Reason 'no terminal window appeared' -Label 'switch-timing' }
    $shared = [IntPtr]$shared
    $dpi = Get-TestWindowDpi -Window $shared
    $scale = if ($dpi -gt 0) { $dpi / 96.0 } else { 1.0 }
    [void](Set-TestWindowSize -Window $shared -Width (Get-TestChromeDip -Dip 1100 -Scale $scale) -Height (Get-TestChromeDip -Dip 900 -Scale $scale))
    # settle: the resize debounce (0.3s) lands before workspaces open, so they are born at this size; a late one only re-lays them out
    Start-Sleep -Milliseconds 800

    # Three more workspaces, parked as they open: two split terminals, a
    # markdown page, an HTML page.
    $r = Invoke-GhozttyIpc -Action 'new-window' -Arguments @('--target=swt-b', '--title=SWT-B')
    Assert ($r -and $r.success) 'setup: workspace B (terminal) opened'
    $r = Invoke-GhozttyIpc -Action 'split' -Arguments @('--target=swt-b', '--direction=right')
    Assert ($r -and $r.success) 'setup: workspace B split into two terminals'
    $r = Invoke-GhozttyIpc -Action 'new-window' -Arguments @('--target=swt-c', '--title=SWT-C', "--view=$md")
    Assert ($r -and $r.success) 'setup: workspace C (markdown viewer) opened'
    $r = Invoke-GhozttyIpc -Action 'new-window' -Arguments @('--target=swt-d', '--title=SWT-D', "--view=$html")
    Assert ($r -and $r.success) 'setup: workspace D (HTML viewer) opened'
    # settle: the viewers' pages load before the first switch; a slow load only makes the warm-up (unscored) slower
    Start-Sleep -Seconds 2
    $tops = @(Get-TestWindows -ProcessId $app.Pid -Class 'GhozttyWindow' | Where-Object { $_.Visible })
    Assert ($tops.Count -eq 1) "setup: one window on screen in single-window mode ($($tops.Count))"

    function Visible-Sidebars { return @(Get-TestChildWindows -Window $shared -Class 'GhozttyPaneSidebar' | Where-Object { $_.Visible }) }
    $script:sidebarHwnd = 0
    function Assert-Sidebar([string]$visit) {
        $visible = @(Visible-Sidebars)
        Assert ($visible.Count -eq 1) "$visit`: exactly one visible sidebar ($($visible.Count))"
        if ($visible.Count -eq 1) {
            if ($script:sidebarHwnd -eq 0) { $script:sidebarHwnd = $visible[0].Hwnd }
            Assert ($visible[0].Hwnd -eq $script:sidebarHwnd) "$visit`: the same sidebar remains attached to the shared window ($($visible[0].Hwnd))"
        }
    }
    function Sidebar { return @(Visible-Sidebars) | Select-Object -First 1 }
    function Click-At([int]$x, [int]$y) {
        $sb = Sidebar
        if (-not $sb) { return $false }
        return Send-TestMouse -Window $shared -Target ([IntPtr]$sb.Hwnd) -X ($sb.Left + $x) -Y ($sb.Top + $y) -Action click
    }

    # The all-windows list: the geometry line must be on the log (the gate).
    $anyRx = 'pane sidebar (outline|rows) mode='
    $line = Last-Line 0 $anyRx 6000
    Assert ([bool]$line) "setup: the sidebar's geometry line is on the log (release gate GHOZTTY_SIDEBAR_GEOMETRY_LOG; $(if ($release) { 'release' } else { 'debug' }) build)"
    if (-not $line) { throw 'no sidebar geometry line - nothing to click' }
    if ($line -notmatch 'pane sidebar outline ') {
        $sc = Point $line 'scope'
        $mark = Log-Count
        if ($sc) { [void](Click-At $sc.X $sc.Y) }
        $line = Last-Line $mark 'pane sidebar outline mode=' 4000
    }
    Assert ($line -match 'pane sidebar outline mode=expanded') "setup: the sidebar lists all windows, expanded ($(if ($line -match 'mode=\w+') { $Matches[0] } else { 'no outline line' }))"
    # The roster as it stands once all four have joined it.
    # A workspace opened parked by +new-window does not reach the shown
    # window's all-windows list until something else refreshes it (T4655).
    # Reported, then nudged: a 2 px resize is a layout refresh of every list.
    $fourRx = 'pane sidebar all-windows groups=4 .* windows=4 '
    $groups = Last-Line 0 $fourRx 3000
    if (-not $groups) {
        Write-Host "  ROSTER LAG: the list still lacks the three parked workspaces 3 s after they opened (T4655) - nudging with a resize"
        $rc = Get-TestWindowRect -Window $shared
        if ($rc) {
            [void](Set-TestWindowSize -Window $shared -Width ($rc.Width + 2) -Height $rc.Height)
            # settle: the resize debounce (0.3s) is what re-gathers the lists
            Start-Sleep -Milliseconds 600
            [void](Set-TestWindowSize -Window $shared -Width $rc.Width -Height $rc.Height)
        }
        $groups = Last-Line 0 $fourRx 5000
    }
    if (-not $groups) {
        @(Log-Lines | Where-Object { $_ -match 'pane sidebar all-windows groups=' }) | ForEach-Object { Write-Host "  seen: $_" }
        $groups = Last-Line 0 'pane sidebar all-windows groups=' 500
    }
    Write-Host "  $groups"
    $order = if ($groups -match ' order=(.*)$') { @($Matches[1] -split '\|') } else { @() }
    $gOf = @{}
    for ($k = 0; $k -lt $order.Count; $k++) {
        foreach ($t in 'SWT-B', 'SWT-C', 'SWT-D') { if ($order[$k] -like "*$t*") { $gOf[$t] = $k } }
    }
    for ($k = 0; $k -lt $order.Count; $k++) { if (-not ($gOf.Values -contains $k)) { $gOf['A'] = $k } }
    Assert ($order.Count -eq 4 -and $gOf.Count -eq 4) "setup: four workspaces on the list, each found ($($order -join ' | '))"
    Assert-Sidebar 'setup'

    # One switch: click the target's header, read the three lines it logs.
    $script:samples = @()
    function Switch-To([string]$who, [bool]$scored) {
        $ln = Last-Line 0 'pane sidebar outline mode=' 500
        $hd = @((Heads $ln) | Where-Object { $_.Kind -eq 'W' -and $_.Group -eq $gOf[$who] }) | Select-Object -First 1
        if (-not $hd) { Write-Host "  no header for $who (g$($gOf[$who])) on: $ln"; return $false }
        $mark = Log-Count
        if (-not (Click-At $hd.X $hd.Y)) { Write-Host "  click on $who not delivered"; return $false }
        $intent = Last-Line $mark 'workspace switch from the sidebar name=' 4000
        $targetName = if ($who -eq 'A') { 'window-[0-9]+' } else { [regex]::Escape($who.ToLowerInvariant()) }
        Assert ($intent -match "workspace switch from the sidebar name=$targetName(?:\s|$)") "switch to $who`: sidebar click selected the requested workspace"
        $tm = Last-Line $mark 'workspace switch timing click_to_commit_us=' 4000
        if (-not $tm) { Write-Host "  no switch timing line after clicking $who"; return $false }
        # A first viewer's adoption waits for its web view, logged after the
        # timing line: 204 ms on a loaded box. This asks who, not how fast.
        $adopted = Last-Line $mark 'workspace adopted the window name=' 4000
        Assert ($adopted -match "workspace adopted the window name=$targetName(?:\s|$)") "switch to $who`: requested workspace took the window"
        $ho = Last-Line $mark 'workspace hand-off surrender_us=' 200
        $st = Last-Line $mark 'workspace hand-off steps ' 200
        $s = [ordered]@{ To = $who; Scored = $scored; Total = -1; Present = -1; Commit = -1; Fade = 0; Steps = '' }
        if ($ho -match 'total_us=(\d+)') { $s.Total = [int]$Matches[1] }
        if ($tm -match 'click_to_commit_us=(\d+) click_to_present_us=(\d+) pane_fade_ms=(\d+)') {
            $s.Commit = [int]$Matches[1]; $s.Present = [int]$Matches[2]; $s.Fade = [int]$Matches[3]
        }
        if ($st -match 'hand-off steps (.*)$') { $s.Steps = $Matches[1] }
        $script:samples += , ([pscustomobject]$s)
        Write-Host ("  {0} {1,-3} total_us={2,6} click_to_commit_us={3,6} click_to_present_us={4,6}" -f $(if ($scored) { 'switch' } else { 'warmup' }), $who, $s.Total, $s.Commit, $s.Present)
        Assert ($s.Total -ge 0 -and $s.Commit -ge 0 -and $s.Present -ge 0 -and [bool]$st) "switch to $who`: hand-off completed with timing and steps"
        # settle: the product's cross-fade (pane_fade_ms) runs out before the next click; a late one only times the next switch with a fade in flight
        Start-Sleep -Milliseconds ([math]::Max(400, $s.Fade + 250))
        Assert-Sidebar "after $who"
        return $true
    }

    # Warm-up: each parked workspace is shown once, then back to A.
    $ring = @('B', 'C', 'D', 'A')
    $warm = 0
    foreach ($w in @('SWT-B', 'SWT-C', 'SWT-D', 'A')) { if (Switch-To $w $false) { $warm++ } }
    Assert ($warm -eq 4) "warm-up: every workspace was shown once from a sidebar click ($warm of 4)"
    $displaySeen.Add((Get-DisplayState))

    $done = 0
    for ($i = 0; $i -lt $Switches; $i++) {
        $w = $ring[$i % 4]
        $name = if ($w -eq 'A') { 'A' } else { "SWT-$w" }
        if (Switch-To $name $true) { $done++ }
    }
    $displaySeen.Add((Get-DisplayState))
    Assert ($done -eq $Switches) "every one of $Switches sidebar clicks switched and was timed ($done)"
    Assert (-not ($app.Process -and $app.Process.HasExited)) 'no crash across the switches'
    $fadeStarts = @(Log-Lines | Where-Object { $_ -match 'workspace pane cross-fade started' }).Count
    Write-Host "  workspace pane cross-fade starts: $fadeStarts"
    if ($PaneCut) {
        Assert ($fadeStarts -eq 0) "pane-cut branch selected: no workspace pane cross-fade started ($fadeStarts)"
    } elseif ($fadeStarts -eq 0) {
        # Animation effects may be disabled. The timing and ownership checks
        # still apply, but this run cannot serve as the animated A/B control.
        Write-Host '  No animated comparison: the default path did not start a fade.'
    }

    $scored = @($script:samples | Where-Object { $_.Scored -and $_.Total -ge 0 -and $_.Present -ge 0 })
    $tot = [double[]]@($scored | ForEach-Object { $_.Total })
    $pre = [double[]]@($scored | ForEach-Object { $_.Present })
    $tP50 = Pctl $tot 50; $tP90 = Pctl $tot 90; $pP50 = Pctl $pre 50; $pP90 = Pctl $pre 90
    Write-Host ("  SWITCH TIMING n={0} total_us p50={1} p90={2} max={3} | click_to_present_us p50={4} p90={5} max={6} | {7} build | display {8}" -f `
            $scored.Count, $tP50, $tP90, ($tot | Measure-Object -Maximum).Maximum, $pP50, $pP90, ($pre | Measure-Object -Maximum).Maximum,
        $(if ($release) { 'release' } else { 'debug' }), (($displaySeen | Select-Object -Unique) -join ','))
    $worst = @($scored | Sort-Object Total -Descending) | Select-Object -First 1
    if ($worst) { Write-Host "  slowest hand-off ($($worst.To), $($worst.Total) us): $($worst.Steps)" }

    if ($scoreBar) {
        $dark = @($displaySeen | Where-Object { $_ -ne 'on' }).Count -gt 0 -and -not $NegativeControl
        $tOk = $tP90 -ge 0 -and $tP90 -le ($TotalP90Ms * 1000)
        $pOk = $pP90 -ge 0 -and $pP90 -le ($PresentP90Ms * 1000)
        foreach ($c in @(@{ Ok = $tOk; Label = "the hand-off's total_us p90 is at most $TotalP90Ms ms ($tP90 us over $($scored.Count) switches)" },
                @{ Ok = $pOk; Label = "click_to_present_us p90 is at most $PresentP90Ms ms ($pP90 us over $($scored.Count) switches)" })) {
            if (-not $c.Ok -and $dark) {
                $script:skipped++
                Write-Host "SKIP  $($c.Label) - the display was not lit for the whole run ($(($displaySeen | Select-Object -Unique) -join ','))"
            } else { Assert $c.Ok $c.Label }
        }
    } else {
        Write-Host "  (debug build: the $TotalP90Ms/$PresentP90Ms ms bar is the release build's; pass -ExePath to a release prefix, or -Budget)"
        Assert ($scored.Count -eq $Switches -and $tP90 -gt 0 -and $pP90 -gt 0) "every scored switch carried both timings ($($scored.Count) of $Switches)"
    }

    Complete-TestBody
} catch {
    Write-Host "ERROR $_" -ForegroundColor Red
    $script:fail++
} finally {
    Remove-Item Env:GHOZTTY_SIDEBAR_GEOMETRY_LOG -ErrorAction SilentlyContinue
    if ($app) { Stop-Process -Id $app.Pid -Force -ErrorAction SilentlyContinue }
    Remove-TestDesktop
    [void](Stop-RepoGhoztty -Exe $exe -AppOnly -SettleMs 300)
    if ($KeepLog) { Copy-Item $errlog $KeepLog -Force -ErrorAction SilentlyContinue }
    Remove-Item $work -Recurse -Force -ErrorAction SilentlyContinue
}

$fgSeen = @(Stop-TestForegroundWatch)
$background = -not $Interactive -and $env:GHOZTTY_TEST_INTERACTIVE -ne '1'
if ($background) {
    $leaked = @($script:GhozttyTestDesktopPids | Where-Object { $fgSeen -contains $_ })
    Assert ($leaked.Count -eq 0) "no test-desktop app ever became foreground on the interactive desktop (saw $($leaked -join ','))"
}

# --- distinct default/cut stamps: only clean runs of this Debug build -----
$own = [string]::Equals([IO.Path]::GetFullPath($exe), [IO.Path]::GetFullPath($ownExe), [StringComparison]::OrdinalIgnoreCase)
if ($background -and $script:fail -eq 0 -and $script:skipped -eq 0 -and -not $NegativeControl -and -not $Budget -and $own -and -not $release -and (Test-TestBodyComplete)) {
    if ($PaneCut -and $Switches -eq 12) {
        & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $repo 'scripts\guard-due.ps1') `
            update -Guard switch-timing-cut -Repo $repo 2>&1 | ForEach-Object { Write-Host "  $_" }
    } elseif (-not $PaneCut -and $Switches -eq 20) {
        & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $repo 'scripts\guard-due.ps1') `
            update -Guard switch-timing -Repo $repo 2>&1 | ForEach-Object { Write-Host "  $_" }
    }
} elseif (-not $own) { Write-Host "  NOT STAMPED (-ExePath $exe is not this checkout's zig-out build)" }

Write-TestVerdict -Pass $script:pass -Fail $script:fail -Skipped $script:skipped -Label 'switch-timing'
