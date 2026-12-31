# T4696: an HTML page split into a workspace that is off screen must not leave
# that workspace's glide clock stuck. In 1.60.22 it did: every later split
# there stopped partway, covering the terminal, and closing it left a gap.
# Split a page into parked B, show B, split a second page, close it. Reads the
# glide's own log lines and the settled pane rectangles.
# -NegativeControl judges the row as if the second page still held its place
# after the close, which has to fail.
#
# Runs on the background test desktop; touches only repo zig-out* processes.
param(
    [string]$ExePath,
    [switch]$NegativeControl,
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
. (Join-Path $PSScriptRoot 'lib\Isolation.ps1')
. (Join-Path $PSScriptRoot 'lib\ChromeGeometry.ps1')  # Get-TestChromeDip

if (-not (Test-Path $exe)) {
    Write-TestAssertedNothing -Reason "no exe at $exe" -Label 'viewer-parked-split'
}
$mode = Get-GhozttyBuildMode -Exe $exe
$release = $mode -ne 'Debug'
if ($release) {
    [void](Set-GhozttyTestIsolation -Tag 'vps' -ReleaseSandbox)
} else {
    $env:GHOZTTY_PIPE_SUFFIX = "-vps$PID"
}
Assert-GhozttyIsolatedBuild -Exe $exe -Allow:$release | Out-Null

$script:pass = 0
$script:fail = 0
$script:skipped = 0
function Assert([bool]$cond, [string]$label) {
    if ($cond) { $script:pass++; Write-Host "PASS  $label" }
    else { $script:fail++; Write-Host "FAIL  $label" -ForegroundColor Red }
}

$work = Join-Path $env:TEMP "ghoztty-vps-$PID"
New-Item -ItemType Directory -Force -Path $work | Out-Null
$errlog = Join-Path $work 'stderr.log'
foreach ($n in 'first', 'second') {
    [IO.File]::WriteAllText((Join-Path $work "$n.html"), "<!doctype html><title>$n</title><body style='background:#246'><h1>$n</h1></body>")
}

function Log-Lines { return @(Get-Content $errlog -ErrorAction SilentlyContinue) }
function Log-Count { return @(Log-Lines).Count }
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

[void](Stop-RepoGhoztty -Exe $exe -AppOnly -SettleMs 500)
Start-TestForegroundWatch
$td = New-TestDesktop -Interactive:$Interactive
$app = $null
$env:GHOZTTY_SIDEBAR_GEOMETRY_LOG = '1'

try {
    $app = Start-OnTestDesktop -Exe $exe -StdErr $errlog -AllowReleaseBuild:$release -Arguments @(
        '--config-default-files=false', '--session-persistence=false', '--background=#101014',
        '--macos-window-mode=single', '--macos-pane-sidebar=expanded', '--macos-pane-min-width=120',
        '--keybind=ctrl+shift+space=toggle_hero_mode')
    if (-not $app -or ($app.Process -and $app.Process.HasExited)) {
        Write-TestAssertedNothing -Reason 'the GUI did not come up' -Label 'viewer-parked-split'
    }
    $shared = Wait-TestWindow -ProcessId $app.Pid -Class 'GhozttyWindow' -TimeoutMs 20000
    if ($shared -eq [IntPtr]::Zero) { Write-TestAssertedNothing -Reason 'no terminal window appeared' -Label 'viewer-parked-split' }
    $shared = [IntPtr]$shared
    $dpi = Get-TestWindowDpi -Window $shared
    $scale = if ($dpi -gt 0) { $dpi / 96.0 } else { 1.0 }
    [void](Set-TestWindowSize -Window $shared -Width (Get-TestChromeDip -Dip 1500 -Scale $scale) -Height (Get-TestChromeDip -Dip 900 -Scale $scale))
    # settle: the resize debounce (0.3s) lands before B opens, so it is born at this size
    Start-Sleep -Milliseconds 800

    $r = Invoke-GhozttyIpc -Action 'new-window' -Arguments @('--target=vsw-b', '--title=VSW-B', '--name=vsw-term')
    Assert ($r -and $r.success) 'setup: workspace B (terminal) opened, parked'
    $r = Invoke-GhozttyIpc -Action 'split' -Arguments @('--target=vsw-b', '--pane=vsw-term', '--direction=right', '--name=vps-1', "--view=$work\first.html")
    Assert ($r -and $r.success) 'setup: first page split into parked B'
    # settle: the page is created and placed while B is parked
    Start-Sleep -Milliseconds 1500
    $onShow = @(Get-TestChildWindows -Window $shared -Class 'GhozttyViewer' | Where-Object Visible)
    Assert ($onShow.Count -eq 0) "setup: B was off screen for that split (visible pages: $($onShow.Count))"

    function Sidebar { return @(Get-TestChildWindows -Window $shared -Class 'GhozttyPaneSidebar' | Where-Object { $_.Visible }) | Select-Object -First 1 }
    function Click-Sidebar([int]$x, [int]$y) {
        $sb = Sidebar
        if (-not $sb) { return $false }
        return Send-TestMouse -Window $shared -Target ([IntPtr]$sb.Hwnd) -X ($sb.Left + $x) -Y ($sb.Top + $y) -Action click
    }
    $line = Last-Line 0 'pane sidebar (outline|rows) mode=' 6000
    if ($line -and $line -notmatch 'pane sidebar outline ') {
        $sc = Point $line 'scope'
        $mark = Log-Count
        if ($sc) { [void](Click-Sidebar $sc.X $sc.Y) }
        $line = Last-Line $mark 'pane sidebar outline mode=' 4000
    }
    Assert ($line -match 'pane sidebar outline mode=expanded') 'setup: the sidebar lists all windows'
    $twoRx = 'pane sidebar all-windows groups=2 .* windows=2 '
    # T4655 refreshes the list on open. Never resize to refresh it: a grid
    # change would also settle a stuck parked glide before first show (T4692).
    $groups = Last-Line 0 $twoRx 3000
    $order = if ($groups -match ' order=(.*)$') { @($Matches[1] -split '\|') } else { @() }
    $gOf = @{}
    for ($i = 0; $i -lt $order.Count; $i++) { if ($order[$i] -like '*VSW-B*') { $gOf['B'] = $i } else { $gOf['A'] = $i } }
    Assert ($gOf.Count -eq 2) "setup: both workspaces on the list ($($order -join ' | '))"

    function Switch-To([string]$who) {
        $ln = Last-Line 0 'pane sidebar outline mode=' 500
        $hd = @((Heads $ln) | Where-Object { $_.Kind -eq 'W' -and $_.Group -eq $gOf[$who] }) | Select-Object -First 1
        if (-not $hd) { return $false }
        $mark = Log-Count
        if (-not (Click-Sidebar $hd.X $hd.Y)) { return $false }
        $ok = [bool](Last-Line $mark 'workspace switch timing click_to_commit_us=' 4000)
        # settle: the cross-fade and the pages' resize reports land before the check
        Start-Sleep -Milliseconds 1200
        return $ok
    }

    function Row {
        $v = @(Get-TestChildWindows -Window $shared -Class 'GhozttyViewer' | Where-Object Visible | Sort-Object Left)
        $t = @(Get-TestChildWindows -Window $shared -Class 'GhozttyTerminal' | Where-Object Visible)
        return , @($t + $v | Sort-Object Left)
    }
    # The row fills the grid: panes side by side, no overlap, no gap wider than
    # a gutter, and the same outer edges the row had before.
    function Check-Row([string]$step, [int]$Count, $Edges) {
        $max = Get-TestChromeDip -Dip 24 -Scale $scale
        $deadline = (Get-Date).AddSeconds(6)
        do {
            $row = Row
            $ok = $row.Count -eq $Count
            for ($i = 1; $ok -and $i -lt $row.Count; $i++) {
                $gap = $row[$i].Left - $row[$i - 1].Right
                $ok = $gap -ge 0 -and $gap -le $max
            }
            if ($ok -and $Edges) { $ok = [math]::Abs($row[0].Left - $Edges[0]) -le 2 -and [math]::Abs($row[-1].Right - $Edges[1]) -le 2 }
            if ($ok) { break }
            Start-Sleep -Milliseconds 150
        } while ((Get-Date) -lt $deadline)
        $desc = @($row | ForEach-Object { "$($_.Left)..$($_.Right)" }) -join ' | '
        Assert $ok "$step - $Count panes fill the row with no overlap or gap ($desc; edges=$($Edges -join '..'))"
        return , $row
    }

    Assert (Switch-To 'B') 'B shown from the sidebar'
    $row = Check-Row 'B first shown' 2 $null
    $edges = @($row[0].Left, $row[-1].Right)

    $mark = Log-Count
    $r = Invoke-GhozttyIpc -Action 'split' -Arguments @('--target=vsw-b', '--pane=vsw-term', '--direction=right', '--name=vps-2', "--view=$work\second.html")
    Assert ($r -and $r.success) 'second page split into B on screen'
    Assert ([bool](Last-Line $mark 'pane arrival waits for room: arriving=1' 4000)) 'the second split started a glide'
    Assert ([bool](Last-Line $mark 'pane arrival room made: ' 4000)) 'the glide made room for it'
    Assert ([bool](Last-Line $mark 'stack glide landing timer ' 4000)) 'the glide landed'
    [void](Check-Row 'after the second split' 3 $edges)
    # A page faded for the glide has to come back.
    $faded = @(Log-Lines | Select-Object -Skip $mark | ForEach-Object { if ($_ -match 'viewer pane (\S+): host faded for the drag') { $Matches[1] } } | Select-Object -Unique)
    $back = @($faded | Where-Object { Last-Line $mark "viewer pane $_`: host shown again after the drag" 3000 })
    Assert ($back.Count -eq $faded.Count) "every page faded for the glide is shown again ($($back.Count) of $($faded.Count))"

    $r = Invoke-GhozttyIpc -Action 'close' -Arguments @('--target=vps-2')
    Assert ($r -and $r.success) 'second page closed'
    $want = if ($NegativeControl) { 3 } else { 2 }
    [void](Check-Row 'after closing the second page' $want $edges)

    Assert (-not ($app.Process -and $app.Process.HasExited)) 'no crash'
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
if (-not $Interactive -and $env:GHOZTTY_TEST_INTERACTIVE -ne '1') {
    $leaked = @($script:GhozttyTestDesktopPids | Where-Object { $fgSeen -contains $_ })
    Assert ($leaked.Count -eq 0) "no test-desktop app ever became foreground on the interactive desktop (saw $($leaked -join ','))"
}

$own = [string]::Equals([IO.Path]::GetFullPath($exe), [IO.Path]::GetFullPath($ownExe), [StringComparison]::OrdinalIgnoreCase)
if ($script:fail -eq 0 -and $script:skipped -eq 0 -and -not $NegativeControl -and $own -and (Test-TestBodyComplete)) {
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $repo 'scripts\guard-due.ps1') `
        update -Guard viewer-parked-split -Repo $repo 2>&1 | ForEach-Object { Write-Host "  $_" }
} elseif (-not $own) { Write-Host "  NOT STAMPED (-ExePath $exe is not this checkout's zig-out build)" }

Write-TestVerdict -Pass $script:pass -Fail $script:fail -Skipped $script:skipped -Label 'viewer-parked-split'
