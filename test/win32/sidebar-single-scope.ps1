# The sidebar offers no "only this window" button in single-window mode (T4554).
#
# User report (2026-12-22): the "show only this window's panes" button
# "doesn't even make sense in single window mode". With everything in one
# window, the sidebar's all-windows list IS the workspace switcher (T3205):
# every workspace, each a window to the list. Narrowing it to this window
# would hide the others, so in single-window mode the list is always the
# all-windows one and the header has no scope button; the new-window "+"
# takes its slot at the header's trailing edge.
#
# What it checks, from the app's own `pane sidebar outline|rows` geometry
# line (a background desktop cannot be photographed for geometry) and the
# workspaces IPC:
#
#   S1  single mode, sidebar expanded: the line is the all-windows OUTLINE,
#       `scope=-` (no button), and the "+" sits where the scope button sits
#       in separate mode (the same header, the same column width).
#   S2  a click on the "+" at its new spot still opens a new workspace (it is
#       hit-testable there), and a click where the "+" USED to sit opens none.
#   S3  the launch scope is all windows even when the user last left it on
#       "this window only" in separate mode (the remembered choice is kept
#       for separate mode, never drawn here).
#   P1  separate mode, same size: the scope button is back (`scope=x,y`), at
#       the header's trailing edge, with the "+" to its left.
#
# Runs on a BACKGROUND desktop (lib\TestDesktop.ps1) and never takes the
# user's foreground - asserted by the foreground watcher, not assumed.
#
# NEGATIVE CONTROL: -NegativeControl asserts single mode DOES log a scope
# button, which a correct build never does, so that run must end red.
#
#   powershell -NoProfile -File test\win32\sidebar-single-scope.ps1
param(
    [string]$ExePath,
    [switch]$Interactive,
    [switch]$NegativeControl
)

. (Join-Path $PSScriptRoot 'lib\CleanSlate.ps1')
$ErrorActionPreference = 'Continue'
$repo = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
$exe = Join-Path $repo 'zig-out\bin\ghoztty.exe'
if (-not (Test-Path $exe)) { $exe = 'D:\git\ghoztty\zig-out\bin\ghoztty.exe' }
if ($ExePath) { $exe = $ExePath }
$env:GHOZTTY_PIPE_SUFFIX = "-sbscope$PID"

. (Join-Path $PSScriptRoot 'lib\TestDesktop.ps1')
. (Join-Path $PSScriptRoot 'lib\PaneCapture.ps1')   # Invoke-GhozttyIpc
. (Join-Path $PSScriptRoot 'lib\ChromeGeometry.ps1')  # Get-TestChromeDip
. (Join-Path $PSScriptRoot 'lib\TestScore.ps1')

$script:pass = 0
$script:fail = 0
$script:negReached = $false
function Assert([bool]$cond, [string]$label) {
    if ($cond) { $script:pass++; Write-Host "PASS  $label" }
    else { $script:fail++; Write-Host "FAIL  $label" -ForegroundColor Red }
}

function Stop-RepoInstances { [void](Stop-RepoGhoztty -Exe $exe -AppOnly -SettleMs 500) }

$work = Join-Path $env:TEMP "ghoztty-sbscope-$PID"
$cfgHome = Join-Path $work 'xdg'
$cfgDir = Join-Path $cfgHome 'ghostty'
$cfgFile = Join-Path $cfgDir 'config-debug.ghostty'
New-Item -ItemType Directory -Force -Path $cfgDir | Out-Null
$localDir = Join-Path $work 'local'
New-Item -ItemType Directory -Force -Path $localDir | Out-Null
$script:errlog = Join-Path $env:TEMP "ghoztty-sbscope-stderr-$PID.log"

$anyRx = 'pane sidebar (outline|rows) mode='
function Get-LogCount { @(Get-Content $script:errlog -ErrorAction SilentlyContinue).Count }
# The LAST line matching after line $From, once one has appeared.
function Get-Last([int]$From, [string]$Pattern, [int]$Ms = 5000) {
    $deadline = (Get-Date).AddMilliseconds($Ms)
    do {
        Start-Sleep -Milliseconds 200
        $hit = @(Get-Content $script:errlog -ErrorAction SilentlyContinue | Select-Object -Skip $From | Where-Object { $_ -match $Pattern }) | Select-Object -Last 1
    } while (-not $hit -and (Get-Date) -lt $deadline)
    if ($hit) {
        # settle: a burst of geometry lines lands together; take the last of it
        Start-Sleep -Milliseconds 300
        $hit = @(Get-Content $script:errlog -ErrorAction SilentlyContinue | Select-Object -Skip $From | Where-Object { $_ -match $Pattern }) | Select-Object -Last 1
    }
    return [string]$hit
}
function Get-Pt([string]$line, [string]$key) {
    if ($line -match " $key=(-?\d+),(-?\d+)") { return @{ X = [int]$Matches[1]; Y = [int]$Matches[2] } }
    return $null
}
function Get-Sidebar($top) { @(Get-TestChildWindows -Window $top -Class 'GhozttyPaneSidebar' | Where-Object { $_.Visible }) | Select-Object -First 1 }
function Get-WsCount {
    $ws = Invoke-GhozttyIpc -Action 'workspaces' -Arguments @('--op=state')
    if ($null -eq $ws -or $null -eq $ws.data) { return -1 }
    return @($ws.data.workspaces).Count
}
function Wait-Until([scriptblock]$Cond, [int]$Ms = 5000) {
    $deadline = (Get-Date).AddMilliseconds($Ms)
    do { if (& $Cond) { return $true }; Start-Sleep -Milliseconds 200 } while ((Get-Date) -lt $deadline)
    return $false
}

# One launch in $Mode with the sidebar expanded, 1100x800; returns the top
# window, the sidebar and its expanded geometry line, or $null.
function Start-Mode([string]$Mode) {
    Stop-RepoInstances
    [System.IO.File]::WriteAllText($cfgFile, "macos-window-mode = $Mode`n")
    Remove-Item $script:errlog -ErrorAction SilentlyContinue
    $env:XDG_CONFIG_HOME = $cfgHome
    # A private LOCALAPPDATA: the sidebar's remembered scope (P1 sets it for
    # S3) is this run's, never the debug build's own.
    $savedLocal = $env:LOCALAPPDATA
    $env:LOCALAPPDATA = $localDir
    try {
        $app = Start-OnTestDesktop -Exe $exe -StdErr $script:errlog -Arguments @(
            '--background=#101014', '--session-persistence=false', '--macos-pane-style=flat',
            '--macos-pane-sidebar=expanded', '--window-show-tab-bar=always')
    } finally {
        Remove-Item Env:XDG_CONFIG_HOME -ErrorAction SilentlyContinue
        $env:LOCALAPPDATA = $savedLocal
    }
    if (-not $app) { Assert $false "$Mode setup: the app came up"; return $null }
    $top = Wait-TestWindow -ProcessId $app.Pid -Class 'GhozttyWindow'
    if ($top -eq [IntPtr]::Zero) { Assert $false "$Mode setup: top window found"; return $null }
    $dpi = [int](Get-TestWindowDpi -Window $top)
    $scale = if ($dpi -gt 0) { $dpi / 96.0 } else { 1.0 }
    $mark = Get-LogCount
    [void](Set-TestWindowSize -Window $top -Width (Get-TestChromeDip -Dip 1100 -Scale $scale) -Height (Get-TestChromeDip -Dip 800 -Scale $scale))
    $line = Get-Last 0 ($anyRx + 'expanded') 8000
    # settle: the resize relays the column out and logs one more geometry line; take the last
    Start-Sleep -Milliseconds 800
    $line = Get-Last 0 ($anyRx + 'expanded') 3000
    $sb = Get-Sidebar $top
    Assert ($line -and $sb) "$Mode setup: the sidebar is expanded and logged its geometry"
    if (-not $line -or -not $sb) { return $null }
    return @{ App = $app; Top = $top; Sb = $sb; Line = $line; Scale = $scale }
}

Stop-RepoInstances
Start-TestForegroundWatch
$td = New-TestDesktop -Interactive:$Interactive
if ($NegativeControl) { Write-Host 'NEGATIVE CONTROL: asserts single mode logs a scope button - this run MUST fail' }
$single = $null
$sep = $null
try {
    # --- P1 first: separate mode, the button's own spot (and it leaves the
    # remembered scope however it found it; S3 forces "this window only").
    $s = Start-Mode 'separate'
    if ($s) {
        $sc = Get-Pt $s.Line 'scope'
        $ad = Get-Pt $s.Line 'add'
        Assert ($null -ne $sc) "P1: separate mode has the scope button ($(if ($s.Line -match ' scope=(\S+)') { $Matches[1] }))"
        Assert ($sc -and $ad -and $ad.X -lt $sc.X -and $ad.Y -eq $sc.Y) "P1: the + sits left of it on the same row (add=$($ad.X),$($ad.Y) scope=$($sc.X),$($sc.Y))"
        $sep = @{ Scope = $sc; Add = $ad; Width = $s.Sb.Width }
        # Leave the remembered scope on "this window only" for S3: click the
        # scope button if the launch came up in all windows.
        if ($s.Line -match 'pane sidebar outline ' -and $sc) {
            $mark = Get-LogCount
            [void](Send-TestMouse -Window $s.Top -Target ([IntPtr]$s.Sb.Hwnd) -X ($s.Sb.Left + $sc.X) -Y ($s.Sb.Top + $sc.Y) -Action move)
            # settle: a sidebar button takes a click only once it has seen the pointer arrive
            Start-Sleep -Milliseconds 150
            [void](Send-TestMouse -Window $s.Top -Target ([IntPtr]$s.Sb.Hwnd) -X ($s.Sb.Left + $sc.X) -Y ($s.Sb.Top + $sc.Y) -Button left -Action click)
            $off = Get-Last $mark 'pane sidebar scope all_windows=false' 3000
            Assert ([bool]$off) 'P1: the scope button turned "this window only" on (remembered for S3)'
        } else {
            Assert ($s.Line -match 'pane sidebar rows ') 'P1: separate mode launched on "this window only" already'
        }
        $sepLaunch = Get-Last 0 'pane sidebar scope at launch all_windows=' 1000
        Assert ($sepLaunch -match 'all_windows=false' -or $s.Line -match 'pane sidebar outline ') "P1: separate mode launched in the scope the user left ($sepLaunch)"
        Assert (-not ($s.App.Process -and $s.App.Process.HasExited)) 'P1: no crash'
    }

    # --- S1-S3: single mode.
    $s = Start-Mode 'single'
    if ($s) {
        $launch = Get-Last 0 'pane sidebar scope at launch all_windows=' 1000
        Assert ($launch -match 'all_windows=true') "S3: single mode launches in all windows though separate mode left it on this window ($launch)"
        Assert ($s.Line -match 'pane sidebar outline ') "S1: the list is the all-windows outline ($(if ($s.Line -match 'pane sidebar (\w+) ') { $Matches[1] }))"
        $hasScope = $s.Line -match ' scope=-?\d+,-?\d+'
        if ($NegativeControl) {
            $script:negReached = $true
            Assert $hasScope 'NEGATIVE CONTROL: single mode logs a scope button'
        } else {
            Assert ($s.Line -match ' scope=- ') "S1: no scope button in single mode ($(if ($s.Line -match ' scope=(\S+)') { $Matches[1] }))"
        }
        $ad = Get-Pt $s.Line 'add'
        Assert ($null -ne $ad) 'S1: the + is logged'
        if ($sep -and $ad) {
            Assert ($s.Sb.Width -eq $sep.Width) "S1: setup: the column is as wide as in separate mode ($($s.Sb.Width) vs $($sep.Width))"
            Assert ($ad.X -eq $sep.Scope.X -and $ad.Y -eq $sep.Scope.Y) "S1: the + took the scope button's slot (add=$($ad.X),$($ad.Y); separate scope=$($sep.Scope.X),$($sep.Scope.Y))"
        }

        # S2: where the + used to sit, nothing; at its new spot, a workspace.
        $n0 = Get-WsCount
        Assert ($n0 -eq 1) "S2: setup: one workspace ($n0)"
        if ($sep -and $ad) {
            $old = $sep.Add
            [void](Send-TestMouse -Window $s.Top -Target ([IntPtr]$s.Sb.Hwnd) -X ($s.Sb.Left + $old.X) -Y ($s.Sb.Top + $old.Y) -Action move)
            # settle: a sidebar button takes a click only once it has seen the pointer arrive
            Start-Sleep -Milliseconds 150
            [void](Send-TestMouse -Window $s.Top -Target ([IntPtr]$s.Sb.Hwnd) -X ($s.Sb.Left + $old.X) -Y ($s.Sb.Top + $old.Y) -Button left -Action click)
            # settle: proving a click opened NOTHING needs the time a new workspace takes to appear
            Start-Sleep -Milliseconds 1500
            $n1 = Get-WsCount
            Assert ($n1 -eq $n0) "S2: a click where the + used to sit opens nothing ($n0 -> $n1)"
            [void](Send-TestMouse -Window $s.Top -Target ([IntPtr]$s.Sb.Hwnd) -X ($s.Sb.Left + $ad.X) -Y ($s.Sb.Top + $ad.Y) -Action move)
            # settle: a sidebar button takes a click only once it has seen the pointer arrive
            Start-Sleep -Milliseconds 150
            [void](Send-TestMouse -Window $s.Top -Target ([IntPtr]$s.Sb.Hwnd) -X ($s.Sb.Left + $ad.X) -Y ($s.Sb.Top + $ad.Y) -Button left -Action click)
            $grew = Wait-Until { (Get-WsCount) -eq ($n0 + 1) } 6000
            Assert $grew "S2: a click on the + at its new spot opens a workspace ($n0 -> $(Get-WsCount))"
        }
        Assert (-not ($s.App.Process -and $s.App.Process.HasExited)) 'S: no crash'
    }
    Complete-TestBody
} finally {
    Remove-TestDesktop
    Stop-RepoInstances
    Remove-Item $script:errlog -Force -ErrorAction SilentlyContinue
    Remove-Item $work -Recurse -Force -ErrorAction SilentlyContinue
}

$fgSeen = @(Stop-TestForegroundWatch)
$leaked = @(Get-TestLaunchedPids | Where-Object { $fgSeen -contains $_ })
Assert ($leaked.Count -eq 0) "no test-desktop app ever became foreground on the interactive desktop (saw $($leaked -join ','))"
if ($NegativeControl -and -not $script:negReached) { Assert $false 'NEGATIVE CONTROL never reached its inverted assertion' }

Write-Host ''
if ($script:fail -eq 0 -and -not $NegativeControl) {
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $repo 'scripts\guard-due.ps1') `
        update -Guard sidebar-single-scope -Repo $repo 2>&1 | ForEach-Object { "  $_" }
}
Write-TestVerdict -Label 'SIDEBAR SINGLE SCOPE' -Pass $script:pass -Fail $script:fail
