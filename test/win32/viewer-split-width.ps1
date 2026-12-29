# T4659: a split page keeps its own width across activation, workspace
# switches, divider drags, window resizes and a trip through hero mode.
# Compare each image stage (CSS width times DPR) to its own host. Equal
# viewports are intentional in hero: only the selected leaf may show.
# These are settled geometry and clip checks, not a film of presented frames.
# -NegativeControl gives the narrow page its wider neighbour's width. That
# still fits the widest host in the row, but must fail its own comparison.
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
    Write-TestAssertedNothing -Reason "no exe at $exe" -Label 'viewer-split-width'
}
$mode = Get-GhozttyBuildMode -Exe $exe
$release = $mode -ne 'Debug'
if ($release) {
    [void](Set-GhozttyTestIsolation -Tag 'vsw' -ReleaseSandbox)
} else {
    $env:GHOZTTY_PIPE_SUFFIX = "-vsw$PID"
}
Assert-GhozttyIsolatedBuild -Exe $exe -Allow:$release | Out-Null

$script:pass = 0
$script:fail = 0
$script:skipped = 0
function Assert([bool]$cond, [string]$label) {
    if ($cond) { $script:pass++; Write-Host "PASS  $label" }
    else { $script:fail++; Write-Host "FAIL  $label" -ForegroundColor Red }
}

$work = Join-Path $env:TEMP "ghoztty-vsw-$PID"
New-Item -ItemType Directory -Force -Path $work | Out-Null
$errlog = Join-Path $work 'stderr.log'
Add-Type -AssemblyName System.Drawing
$imgs = @()
foreach ($spec in @(@{ N = 'one'; W = 1152; H = 1152; C = 'SteelBlue' }, @{ N = 'two'; W = 2500; H = 950; C = 'IndianRed' }, @{ N = 'three'; W = 2000; H = 950; C = 'SeaGreen' })) {
    $p = Join-Path $work "$($spec.N).png"
    $bmp = New-Object System.Drawing.Bitmap $spec.W, $spec.H
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    $g.Clear([System.Drawing.Color]::FromName($spec.C))
    $g.Dispose()
    $bmp.Save($p, [System.Drawing.Imaging.ImageFormat]::Png)
    $bmp.Dispose()
    $imgs += $p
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

# Each right split is off the original terminal, so the newest is nearest
# it. Use the natural size, never a sort by measured viewport width: that
# would miss two pages getting each other's sizes.
$images = @('2000x950', '2500x950', '1152x1152')
function Page-Widths {
    $pages = @{}
    $clips = @{}
    foreach ($l in (Log-Lines)) {
        if ($l -match 'viewer image pane=(\S+) event=\w+ natural=(\d+x\d+) viewport=([\d.]+)x[\d.]+ dpr=([\d.]+)') {
            $pages[$Matches[2]] = @{ Id = $Matches[1]; Width = [math]::Round([double]$Matches[3] * [double]$Matches[4]) }
        } elseif ($l -match 'viewer comp clip pane=(\S+) right=(\d+) bottom=(\d+)') {
            $clips[$Matches[1]] = "$($Matches[2])x$($Matches[3])"
        }
    }
    if ($clips.Count) {
        foreach ($p in $pages.Values) { $p.Clip = $clips[$p.Id] }
    }
    return $pages
}

function Focused-Name($node) {
    if ($null -eq $node) { return }
    if ($node.type -eq 'leaf') {
        if ($node.terminal.focused) { return $node.terminal.name }
        return
    }
    Focused-Name $node.left
    Focused-Name $node.right
}
function Click-Pane($pane, [string]$name) {
    if (-not $pane) { throw "missing pane $name" }
    $sent = Send-TestMouse -Window $shared -Target ([IntPtr]$pane.Hwnd) -X ([int](($pane.Left + $pane.Right) / 2)) -Y ([int](($pane.Top + $pane.Bottom) / 2)) -Action click
    $deadline = (Get-Date).AddSeconds(4)
    do {
        $list = Invoke-GhozttyIpc -Action 'list'
        $focused = @(foreach ($w in $list.data.windows) {
            if ($w.target -eq 'vsw-b') { foreach ($t in $w.tabs) { if ($t.selected) { Focused-Name $t.splits } } }
        })
        if ($focused.Count -eq 1 -and $focused[0] -eq $name) { break }
        Start-Sleep -Milliseconds 100
    } while ((Get-Date) -lt $deadline)
    Assert ($sent -and $focused.Count -eq 1 -and $focused[0] -eq $name) "click $name focused its pane (saw $focused)"
    # settle: the focus glow fades after the focus transition
    Start-Sleep -Milliseconds 500
    Check-Widths "after clicking $name"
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
        Write-TestAssertedNothing -Reason 'the GUI did not come up' -Label 'viewer-split-width'
    }
    $shared = Wait-TestWindow -ProcessId $app.Pid -Class 'GhozttyWindow' -TimeoutMs 20000
    if ($shared -eq [IntPtr]::Zero) { Write-TestAssertedNothing -Reason 'no terminal window appeared' -Label 'viewer-split-width' }
    $shared = [IntPtr]$shared
    $dpi = Get-TestWindowDpi -Window $shared
    $scale = if ($dpi -gt 0) { $dpi / 96.0 } else { 1.0 }
    [void](Set-TestWindowSize -Window $shared -Width (Get-TestChromeDip -Dip 1500 -Scale $scale) -Height (Get-TestChromeDip -Dip 900 -Scale $scale))
    # settle: the resize debounce (0.3s) lands before B opens, so it is born at this size
    Start-Sleep -Milliseconds 800

    $r = Invoke-GhozttyIpc -Action 'new-window' -Arguments @('--target=vsw-b', '--title=VSW-B', '--name=vsw-term')
    Assert ($r -and $r.success) 'setup: workspace B (terminal) opened, parked'
    $k = 0
    foreach ($img in $imgs) {
        $k++
        $r = Invoke-GhozttyIpc -Action 'split' -Arguments @('--target=vsw-b', '--pane=vsw-term', '--direction=right', "--name=vsw-$k", "--view=$img")
        Assert ($r -and $r.success) "setup: image viewer $k split into B"
    }
    # settle: the three pages load while B is parked
    Start-Sleep -Seconds 2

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
    $groups = Last-Line 0 $twoRx 3000
    if (-not $groups) {
        # T4655: a parked +new-window joins the list on the next refresh.
        $rc = Get-TestWindowRect -Window $shared
        [void](Set-TestWindowSize -Window $shared -Width ($rc.Width + 2) -Height $rc.Height)
        # settle: the resize debounce (0.3s) re-gathers the lists
        Start-Sleep -Milliseconds 600
        [void](Set-TestWindowSize -Window $shared -Width $rc.Width -Height $rc.Height)
        $groups = Last-Line 0 $twoRx 5000
    }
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

    function Viewers { Get-TestChildWindows -Window $shared -Class 'GhozttyViewer' | Sort-Object Left }
    function Terminal { Get-TestChildWindows -Window $shared -Class 'GhozttyTerminal' | Where-Object Visible }
    function Check-Widths([string]$step, [switch]$Hero) {
        $client = Get-TestWindowRect -Window $shared -Client
        $deadline = (Get-Date).AddSeconds(8)
        do {
            $terms = @(Terminal)
            $hosts = @(Viewers)
            $pages = Page-Widths
            $layout = $terms.Count -eq 1 -and $hosts.Count -eq 3
            $widths = $true
            $clips = $true
            $details = @()
            if ($layout) {
                $prev = $terms[0]
                $layout = $prev.Width -gt 0 -and $prev.Left -ge $client.Left -and $prev.Right -le $client.Right
                if ($Hero) { $layout = $layout -and $prev.Width -gt 0.6 * $client.Width }
                for ($i = 0; $i -lt 3; $i++) {
                    $v = $hosts[$i]
                    $p = $pages[$images[$i]]
                    $w = $p.Width
                    if ($Hero) {
                        $layout = $layout -and -not $v.Visible -and $v.Width -eq $terms[0].Width
                        $wantClip = '0x0'
                    } else {
                        $layout = $layout -and $v.Visible -and $prev.Right -le $v.Left -and $v.Width -gt 0 -and $v.Right -le $client.Right
                        $prev = $v
                        $wantClip = "$($v.Width)x$($v.Height)"
                    }
                    if ($NegativeControl -and $step -eq 'B first shown' -and $i -eq 0) { $w = $hosts[1].Width }
                    $widths = $widths -and $null -ne $w -and [math]::Abs($w - $v.Width) -le 2
                    $clips = $clips -and ($release -or ($p -and $p.Clip -eq $wantClip))
                    $details += "$($images[$i]) host=$($v.Width) page=$w clip=$($p.Clip)"
                }
            }
            if ($layout -and $widths -and $clips) { break }
            Start-Sleep -Milliseconds 150
        } while ((Get-Date) -lt $deadline)
        $desc = "terminal=$($terms.Count) viewers=$($hosts.Count) $($details -join '; ')"
        $kind = if ($Hero) { 'only the terminal visible, three hidden hero-sized viewers' } else { 'four visible non-overlapping panes' }
        Assert $layout "$step - $kind ($desc)"
        Assert ($details.Count -eq 3 -and $widths) "$step - each page matches its own host within 2 px ($desc)"
        if (-not $release) { Assert ($details.Count -eq 3 -and $clips) "$step - each composition clip matches host visibility and size ($desc)" }
        if ($terms.Count -ne 1 -or $hosts.Count -ne 3) { throw "cannot drive the next step: $desc" }
    }

    Assert (Switch-To 'B') 'B shown from the sidebar'
    Check-Widths 'B first shown'
    Assert (Switch-To 'A') 'switched to A'
    Assert (Switch-To 'B') 'switched back to B'
    Check-Widths 'B shown again'

    Click-Pane (Terminal) 'vsw-term'
    $index = 3
    foreach ($v in @(Viewers)) {
        Click-Pane $v "vsw-$index"
        $index--
    }

    # Grab the outer split between the two widest viewers. A posted drag
    # alone proves nothing: the same rightmost pane must actually shrink.
    $row = @(Viewers)
    $right = $row[2]
    $x = [int](($row[1].Right + $right.Left) / 2)
    $y = [int](($right.Top + $right.Bottom) / 2)
    $dx = Get-TestChromeDip -Dip 64 -Scale $scale
    [void](Send-TestMouse -Window $shared -Target $shared -X $x -Y $y -Action down)
    for ($i = 1; $i -le 8; $i++) {
        [void](Send-TestMouse -Window $shared -Target $shared -X ([int]($x + $dx * $i / 8)) -Y $y -Action move)
    }
    [void](Send-TestMouse -Window $shared -Target $shared -X ($x + $dx) -Y $y -Action up)
    $deadline = (Get-Date).AddSeconds(4)
    do {
        $moved = @(Viewers | Where-Object { $_.Hwnd -eq $right.Hwnd -and $_.Width -lt ($right.Width - $dx / 2) })
        if ($moved.Count -eq 1) { break }
        Start-Sleep -Milliseconds 100
    } while ((Get-Date) -lt $deadline)
    Assert ($moved.Count -eq 1) "drag moved the divider (rightmost width $($right.Width) -> $($moved.Width))"
    Check-Widths 'after dragging the divider'

    $rc = Get-TestWindowRect -Window $shared
    [void](Set-TestWindowSize -Window $shared -Width ([int]($rc.Width * 0.8)) -Height $rc.Height)
    # settle: resize debounce plus the pages' reports
    Start-Sleep -Milliseconds 1200
    Check-Widths 'after the window shrank'
    [void](Set-TestWindowSize -Window $shared -Width $rc.Width -Height $rc.Height)
    # settle: resize debounce plus the pages' reports
    Start-Sleep -Milliseconds 1200
    Check-Widths 'after the window grew back'

    Assert (Switch-To 'A') 'switched to A for the parked resize'
    [void](Set-TestWindowSize -Window $shared -Width ([int]($rc.Width * 0.85)) -Height $rc.Height)
    # settle: the resize debounce lands while B is parked
    Start-Sleep -Milliseconds 900
    Assert (Switch-To 'B') 'switched back to B after a parked resize'
    Check-Widths 'B shown after a parked resize'
    Click-Pane (Terminal) 'vsw-term'

    # The user's log: the jump came as the window stopped being the active,
    # lit one (focus glow to rest with no glow). Minimize and restore, and
    # maximize and restore.
    [void](Send-TestSysCommand -Window $shared -Command minimize)
    # settle: the visibility poll (250 ms) reads the minimize and the panes hold hidden
    Start-Sleep -Milliseconds 1200
    [void](Send-TestSysCommand -Window $shared -Command restore)
    # settle: shown again, the panes re-placed and the pages' reports land
    Start-Sleep -Milliseconds 1500
    Check-Widths 'after a minimize and restore'
    [void](Send-TestSysCommand -Window $shared -Command maximize)
    # settle: the maximize lays out and the pages report
    Start-Sleep -Milliseconds 1500
    Check-Widths 'maximized'
    [void](Send-TestSysCommand -Window $shared -Command minimize)
    # settle: the visibility poll reads the minimize
    Start-Sleep -Milliseconds 1200
    [void](Send-TestSysCommand -Window $shared -Command restore)
    # settle: back to maximized, re-placed, reports land
    Start-Sleep -Milliseconds 1500
    Check-Widths 'maximized, after a minimize and restore'
    Assert (Switch-To 'A') 'maximized: switched to A'
    Assert (Switch-To 'B') 'maximized: switched back to B'
    Check-Widths 'maximized, B shown again'
    Click-Pane (Terminal) 'vsw-term'
    $termH = [IntPtr](Terminal).Hwnd
    Assert (Send-TestKeys -Window $shared -Target $termH -Modifiers ctrl,shift -Key Space) 'sent hero toggle to the terminal'
    Check-Widths 'maximized, terminal in hero' -Hero
    Assert (Send-TestKeys -Window $shared -Target $termH -Modifiers ctrl,shift -Key Space) 'sent hero restore'
    Check-Widths 'maximized, back to the grid'
    [void](Send-TestSysCommand -Window $shared -Command restore)
    # settle: the restore lays out and the pages report
    Start-Sleep -Milliseconds 1500
    Check-Widths 'restored from maximized'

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
        update -Guard viewer-split-width -Repo $repo 2>&1 | ForEach-Object { Write-Host "  $_" }
} elseif (-not $own) { Write-Host "  NOT STAMPED (-ExePath $exe is not this checkout's zig-out build)" }

Write-TestVerdict -Pass $script:pass -Fail $script:fail -Skipped $script:skipped -Label 'viewer-split-width'
