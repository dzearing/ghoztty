# T4281 acceptance: a DOUBLE-CLICK on a pane header minimizes the pane into a
# blade (Mac `PaneHeaderCommands.minimizePane`, e7db2f5264) WHERE IT STANDS:
# at the row's edge from an end of the run on show, between its neighbours
# from the middle (T4577, Mac 9bc4487641). Only the last pane on show cannot.
#
# THE GAP. On Mac, double-clicking a pane's header collapses its row by one on
# the pane's side - the same restack a gutter drag makes - and the caret moves
# to the nearest pane still on show. Before T4281 a double-click on a Windows
# pane header did nothing past the first click's focus.
#
# ORACLE. The app's own model, not pixels: `+list --json` reports each leaf's
# `minimized` (T2103) and `focused`; the keyboard focus is read from the GUI
# thread; the pane windows' widths say the panes still on show took the room.
#
# Claims (four panes side by side: L | M | N | R):
#   A) a double-click on M's header (the MIDDLE of the run) minimizes M, and
#      only M - a blade between L and N, logged as the middle - and L and N
#      stay on show either side of it (T4577; before it, the middle only
#      focused)
#   B) a double-click on R's header (the run's trailing end) minimizes R too,
#      and only R joins M
#   C) the caret moves off the blade to N, the nearest pane on show - in the
#      model AND the keyboard
#   D) N widens: the panes on show take the room R gave up
#   E) a double-click on L's header (the leading end) minimizes L too
#   F) N, now the last pane on show, cannot be minimized: a double-click on its
#      header leaves it on show
#
# -NegativeControl double-clicks R's BODY (below its header) for claim B, where
# the terminal takes the click as a word selection: claim B MUST fail.
#
# Runs on the BACKGROUND test desktop, so it never takes the user's
# foreground - asserted at the end, not assumed. Only touches ghoztty
# processes running from this repo's zig-out*.
#
#   powershell -NoProfile -File test\win32\pane-header-minimize.ps1
param([string]$ExePath, [switch]$NegativeControl, [switch]$Interactive)

. (Join-Path $PSScriptRoot 'lib\CleanSlate.ps1')
$ErrorActionPreference = 'Stop'
$repo = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
$exe = Join-Path $repo 'zig-out\bin\ghoztty.exe'
if (-not (Test-Path $exe)) { $exe = 'D:\git\ghoztty\zig-out\bin\ghoztty.exe' }
if ($ExePath) { $exe = $ExePath }
$env:GHOZTTY_PIPE_SUFFIX = "-phmin$PID"
$errlog = Join-Path $env:TEMP "ghoztty-pane-header-minimize-stderr-$PID.log"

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

# Every visible terminal leaf of the top window, client coordinates, ordered
# left to right. Unary comma: a one-element array would otherwise unroll.
function Get-PaneBoxes([IntPtr]$top) {
    $c = Get-TestWindowRect -Window $top -Client
    $all = @(Get-TestChildWindows -Window $top -Class 'GhozttyTerminal' |
        Where-Object Visible | ForEach-Object {
            [pscustomobject]@{
                Hwnd = [int64]$_.Hwnd
                Left = $_.Left - $c.Left; Top = $_.Top - $c.Top
                Width = $_.Width; Height = $_.Height
            }
        })
    return , @($all | Sort-Object Left)
}

function Wait-PaneCount([IntPtr]$top, [int]$Count, [double]$Seconds = 6) {
    $deadline = (Get-Date).AddSeconds($Seconds)
    $boxes = @()
    while ((Get-Date) -lt $deadline) {
        $boxes = Get-PaneBoxes $top
        if ($boxes.Count -eq $Count) { return , $boxes }
        Start-Sleep -Milliseconds 200
    }
    return , $boxes
}

# Every terminal leaf `+list --json` reports, with Name, Focused, Minimized.
function Get-ListLeaves {
    $raw = (& $exe +list --json) -join "`n"
    $out = New-Object System.Collections.ArrayList
    try { $doc = $raw | ConvertFrom-Json } catch { return , @() }
    $walk = {
        param($node)
        if ($null -eq $node) { return }
        if ($node.type -eq 'leaf') {
            $t = $node.terminal
            [void]$out.Add([pscustomobject]@{ Name = [string]$t.name; Focused = [bool]$t.focused; Minimized = ($t.minimized -eq $true) })
        } else {
            & $walk $node.left
            & $walk $node.right
        }
    }
    $doc.data.windows | ForEach-Object { $_.tabs | ForEach-Object { & $walk $_.splits } }
    return , $out.ToArray()
}

function Get-Leaf([string]$name) {
    # Assigned first: the function returns its array wrapped (unary comma),
    # and piped straight on it would arrive as ONE object.
    $all = Get-ListLeaves
    return ($all | Where-Object { $_.Name -eq $name } | Select-Object -First 1)
}

# Poll until $ok (given the leaves) holds, or the time is up. Returns the last
# leaves read.
function Wait-Leaves([scriptblock]$ok, [double]$Seconds = 4) {
    $deadline = (Get-Date).AddSeconds($Seconds)
    $leaves = @()
    do {
        $leaves = Get-ListLeaves
        if (& $ok $leaves) { return , $leaves }
        Start-Sleep -Milliseconds 150
    } while ((Get-Date) -lt $deadline)
    return , $leaves
}

function Get-LogCount([string]$pattern) {
    if (-not (Test-Path $errlog)) { return 0 }
    return @(Select-String -Path $errlog -Pattern $pattern -ErrorAction SilentlyContinue).Count
}

# Double-click the header band of the pane at client box $box (a third of the
# way in, mid-band). -Body clicks 40 px below the band instead.
function Send-HeaderDoubleClick([IntPtr]$top, $box, [int]$band, [switch]$Body) {
    $cr = Get-TestWindowRect -Window $top -Client
    $x = $cr.Left + $box.Left + [int]($box.Width / 3)
    $y = if ($Body) { $cr.Top + $box.Top + 40 } else { $cr.Top + $box.Top - [int]($band / 2) }
    $target = if ($Body) { [IntPtr]$box.Hwnd } else { $top }
    return (Send-TestMouse -Window $top -Target $target -X $x -Y $y -Action doubleclick)
}

Stop-RepoInstances
Remove-Item (Get-GhozttySessionLayoutPath -Root $env:LOCALAPPDATA) -Force -ErrorAction SilentlyContinue
Remove-Item $errlog -ErrorAction SilentlyContinue

Start-TestForegroundWatch
$td = New-TestDesktop -Interactive:$Interactive

try {
    if ($NegativeControl) {
        Write-Host "NEGATIVE CONTROL: claim B double-clicks R's BODY, not its header - claim B MUST fail"
    }
    $argv = @(
        '--config-default-files=false',
        '--session-persistence=false',
        '--window-show-tab-bar=always',
        '--confirm-close-surface=false')
    $sp = @{ Exe = $exe; Arguments = $argv }
    if (-not $ExePath) { $sp.StdErr = $errlog }
    $app = Start-OnTestDesktop @sp
    if ($app.Process -and $app.Process.HasExited) { Write-TestAssertedNothing -Reason 'GUI died at launch' }
    $top = Wait-TestWindow -ProcessId ([int]$app.Pid) -Class 'GhozttyWindow'
    if ($top -eq [IntPtr]::Zero) { Write-TestAssertedNothing -Reason 'top window not found' }
    Set-TestWindowSize -Window $top -Width 1800 -Height 800 | Out-Null
    Start-Sleep -Milliseconds 500  # settle: the resize relayout lands on the app loop, unobservable from here before the split
    & $exe +split --direction=right --name=phm_mid | Out-Null
    [void](Wait-PaneCount $top 2)
    & $exe +split --direction=right --name=phm_next --pane=phm_mid | Out-Null
    [void](Wait-PaneCount $top 3)
    & $exe +split --direction=right --name=phm_right --pane=phm_next | Out-Null
    $boxes = Wait-PaneCount $top 4
    Start-Sleep -Milliseconds 800  # settle: the fourth pane exists; its placement pass is what the boxes below read
    $boxes = Get-PaneBoxes $top
    Assert ($boxes.Count -eq 4) "setup: four panes side by side (got $($boxes.Count))"
    if ($boxes.Count -ne 4) { Write-TestAssertedNothing -Reason 'the splits never produced four panes' }
    Assert (-not (Test-TestDesktopLeak -ProcessId ([int]$app.Pid))) 'GUI is NOT enumerable on the interactive desktop'
    $leaves = Get-ListLeaves
    Assert ($leaves.Count -eq 4 -and @($leaves | Where-Object Minimized).Count -eq 0) 'setup: +list reports four leaves, none minimized'
    # Named by place, not by the split that made them: the tree walk +list does
    # reads a row left to right, whichever pane each split happened to divide.
    $nL = $leaves[0].Name; $nM = $leaves[1].Name; $nN = $leaves[2].Name; $nR = $leaves[3].Name
    Write-Host "      leaves left to right: $nL | $nM | $nN | $nR"
    $L = $boxes[0]; $M = $boxes[1]; $N = $boxes[2]; $R = $boxes[3]
    foreach ($b in $boxes) { Write-Host "      pane: left=$($b.Left) top=$($b.Top) w=$($b.Width) hwnd=$($b.Hwnd)" }
    $dpi = Get-TestWindowDpi -Window $top
    $band = [int][math]::Round(30.0 * ($dpi / 96.0), [MidpointRounding]::AwayFromZero)

    # --- Claim A: the middle of the run becomes a blade where it stands ------
    Assert (Send-HeaderDoubleClick $top $M $band) 'A: double-click on the middle pane''s header delivered'
    $leaves = Wait-Leaves { param($l) ($l | Where-Object { $_.Name -eq $nM -and $_.Minimized }) -ne $null } 5
    $minimized = @($leaves | Where-Object Minimized | ForEach-Object Name)
    Assert ($minimized.Count -eq 1 -and $minimized[0] -eq $nM) "A: the middle pane, and only it, is minimized (minimized: $($minimized -join ','))"
    Assert ((Get-LogCount 'pane header minimize pane=.*side=middle') -ge 1) 'A: logged as a fold in the middle of the run'
    Start-Sleep -Milliseconds 700  # settle: the fold's glide lands before the boxes are read
    $mid = Get-PaneBoxes $top
    $lA = $mid | Where-Object { $_.Hwnd -eq $L.Hwnd } | Select-Object -First 1
    $nA = $mid | Where-Object { $_.Hwnd -eq $N.Hwnd } | Select-Object -First 1
    Assert ($lA -and $nA -and $lA.Left -lt $nA.Left) 'A: L and N stay on show either side of the blade'

    # --- Claims B-D: the trailing end folds into a blade --------------------
    if ($NegativeControl) {
        Assert (Send-HeaderDoubleClick $top $R $band -Body) 'B: (negative control) double-click on R''s BODY delivered'
    } else {
        Assert (Send-HeaderDoubleClick $top $R $band) 'B: double-click on the right pane''s header delivered'
    }
    $leaves = Wait-Leaves { param($l) ($l | Where-Object { $_.Name -eq $nR -and $_.Minimized }) -ne $null } 5
    $minimized = @($leaves | Where-Object Minimized | ForEach-Object Name)
    Assert ($minimized.Count -eq 2 -and ($minimized -contains $nR) -and ($minimized -contains $nM)) "B: the right pane joins the middle one, and only it (minimized: $($minimized -join ','))"
    if ($NegativeControl) { throw 'negative control: claim B has been scored; stopping' }
    Assert ((Get-LogCount 'pane header minimize pane=.*side=trailing') -ge 1) 'B: the fold was the row''s trailing collapse'

    $leaves = Wait-Leaves { param($l) ($l | Where-Object { $_.Name -eq $nN -and $_.Focused }) -ne $null } 3
    Assert ((Get-Leaf $nN).Focused) 'C: the model''s caret moved to N, the nearest pane on show'
    $kb = 0
    for ($t = 0; $t -lt 20; $t++) {
        $kb = [int64](Get-TestFocusedWindow -Window $top)
        if ($kb -eq $N.Hwnd) { break }
        Start-Sleep -Milliseconds 100
    }
    Assert ($kb -eq $N.Hwnd) "C: the keyboard followed it (focused=$kb, N=$($N.Hwnd))"

    $deadline = (Get-Date).AddSeconds(4)
    do {
        $now = Get-PaneBoxes $top
        $m2 = $now | Where-Object { $_.Hwnd -eq $N.Hwnd } | Select-Object -First 1
        if ($m2 -and $m2.Width -gt $N.Width + 50) { break }
        Start-Sleep -Milliseconds 150
    } while ((Get-Date) -lt $deadline)
    Assert ($m2 -and $m2.Width -gt $N.Width + 50) "D: N widened into the room (was $($N.Width) px, now $($m2.Width) px)"

    # --- Claim E: the leading end folds too -------------------------------
    $l2 = (Get-PaneBoxes $top) | Where-Object { $_.Hwnd -eq $L.Hwnd } | Select-Object -First 1
    if (-not $l2) { $l2 = $L }
    Assert (Send-HeaderDoubleClick $top $l2 $band) 'E: double-click on the left pane''s header delivered'
    $leaves = Wait-Leaves { param($l) ($l | Where-Object { $_.Name -eq $nL -and $_.Minimized }) -ne $null } 5
    Assert ((Get-Leaf $nL).Minimized) 'E: the left pane is minimized at the row''s leading end'
    Assert ((Get-LogCount 'pane header minimize pane=.*side=leading') -ge 1) 'E: logged as the leading collapse'

    # --- Claim F: the last pane on show stays ------------------------------
    Start-Sleep -Milliseconds 700  # settle: the fold's glide lands before M's box is read for the click
    $m3 = (Get-PaneBoxes $top) | Where-Object { $_.Hwnd -eq $N.Hwnd } | Select-Object -First 1
    if (-not $m3) { $m3 = $N }
    $minBefore = Get-LogCount 'pane header minimize pane='
    Assert (Send-HeaderDoubleClick $top $m3 $band) 'F: double-click on the last pane on show delivered'
    Start-Sleep -Milliseconds 900  # settle: claim F asserts NOTHING folded, so there is no change to poll for
    Assert (-not (Get-Leaf $nN).Minimized) 'F: the last pane on show is not minimized'
    Assert ((Get-LogCount 'pane header minimize pane=') -eq $minBefore) 'F: no minimize was logged'
    Complete-TestBody
} catch {
    if (-not ($NegativeControl -and "$_" -like 'negative control*')) { throw }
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
        update -Guard pane-header-minimize -Repo $repo 2>&1 | ForEach-Object { "  $_" }
}

Write-Host ''
Write-TestVerdict -Label 'T4281 PANE HEADER MINIMIZE' -Pass $script:pass -Fail $script:fail