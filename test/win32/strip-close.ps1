# T4533 acceptance: every minimized strip carries the pane header's close
# button, and a press on it closes that pane where it is.
#
# THE CLAIM. Mac f679433763 put the pane header's close button on every strip:
# at the top of a vertical blade, centred in a peek-sided square there
# (`pane_stack_strip.closeRect`). A press on it closes exactly that pane on the
# header's close path - the strip is never brought out first, no other pane's
# collapse changes, and the caret stays where it is - and a press elsewhere on
# the strip still brings the pane out (D3 of pane-stack-strip.ps1). The window
# logs every button it lays (`strip close button hwnd=... left= top= right=
# bottom=`, client pixels, debug builds), which is where this script aims.
#
# Layout: P | (s1 | (s2 | s3)) at 760 DIP wide (pane-stack-strip.ps1's shape):
# two on show, two tucked into strips.
#
# Claims:
#   B1) every tucked pane's strip lays a close button: square, the pane
#       header's 20 DIP, inside the strip's column and within a peek of its top
#   B2) the caret on a pane on show; a press on one strip's button closes that
#       pane: its window is gone, three panes stay, the same two are on show,
#       the other strip is still a strip, and the caret has not moved
#   B3) the positive control for the routing: a press on the other strip
#       AWAY from its button brings that pane on show and focuses it, as
#       before - so B2's close was the button's, not any click on a strip
#
# -NegativeControl presses B2 at the strip's middle instead of its button,
# which brings the pane out rather than closing it, and MUST fail.
#
# Hermetic: per-run LOCALAPPDATA, per-run agent binary override, a private IPC
# pipe suffix, and it only ever kills ghoztty processes launched from this
# repo's zig-out. Runs on the BACKGROUND test desktop.
#
#   powershell -NoProfile -File test\win32\strip-close.ps1
param(
    [string]$ExePath,
    [string]$AgentExe,
    [switch]$NegativeControl,
    [switch]$Interactive
)

. (Join-Path $PSScriptRoot 'lib\CleanSlate.ps1')
$ErrorActionPreference = 'Continue'
$repo = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
$exe = Join-Path $repo 'zig-out\bin\ghoztty.exe'
if ($ExePath) { $exe = $ExePath }
$agent = Join-Path $repo 'zig-out\bin\ghoztty-agent.exe'
if ($AgentExe) { $agent = $AgentExe }

$script:pass = 0
$script:fail = 0
$root = Join-Path $env:TEMP "ghoztty-strip-close-$PID"

. (Join-Path $PSScriptRoot 'lib\TestDesktop.ps1')
. (Join-Path $PSScriptRoot 'lib\BuildMode.ps1')
. (Join-Path $PSScriptRoot 'lib\TestScore.ps1')
. (Join-Path $PSScriptRoot 'lib\ChromeGeometry.ps1')

function Assert([bool]$cond, [string]$label) {
    if ($cond) { $script:pass++; Write-Host "PASS  $label" }
    else { $script:fail++; Write-Host "FAIL  $label" -ForegroundColor Red }
}
function Say($m) { Write-Host $m }

function Stop-RepoInstances { [void](Stop-RepoGhoztty -Exe $exe -SettleMs 700) }

# No confirmation: a fresh shell has nothing running, and the dialog is the
# header's close path's own business, not this script's.
$appArgs = @('--config-default-files=false', '--session-persistence=false', '--confirm-close-surface=false')

function Get-Panes([IntPtr]$top) {
    return @(Get-TestChildWindows -Window $top -Class 'GhozttyTerminal' | Sort-Object Left)
}
function Get-VisiblePanes([IntPtr]$top) {
    return @(Get-Panes $top | Where-Object Visible)
}
function Wait-Shown([IntPtr]$top, [int]$n, [int]$timeoutSec = 20) {
    $deadline = (Get-Date).AddSeconds($timeoutSec)
    do {
        $v = @(Get-VisiblePanes $top)
        if ($v.Count -eq $n) { return $v }
        Start-Sleep -Milliseconds 300
    } while ((Get-Date) -lt $deadline)
    return @(Get-VisiblePanes $top)
}
# Poll $cond until it holds or $timeoutMs passes; its last answer.
function Wait-Until([scriptblock]$cond, [int]$timeoutMs = 8000) {
    $deadline = (Get-Date).AddMilliseconds($timeoutMs)
    do {
        if (& $cond) { return $true }
        Start-Sleep -Milliseconds 150
    } while ((Get-Date) -lt $deadline)
    return [bool](& $cond)
}
function Format-Cols($cols) {
    return (($cols | ForEach-Object { "$($_.Left)-$($_.Right)$(if (-not $_.Visible) { '(hidden)' })" }) -join ' | ')
}
function List-Json { (& $exe +list --json 2>$null | Out-String) | ConvertFrom-Json }
function Walk-Focused($node) {
    if ($null -eq $node) { return $null }
    if ($node.type -eq 'leaf') {
        if ($node.terminal.focused) { return $node.terminal.name }
        return $null
    }
    $l = Walk-Focused $node.left
    if ($null -ne $l) { return $l }
    return Walk-Focused $node.right
}
function Focused-Pane-Name {
    $j = List-Json
    foreach ($tab in @($j.data.windows[0].tabs | ForEach-Object { $_ })) {
        if (-not $tab.selected) { continue }
        return (Walk-Focused $tab.splits)
    }
    return $null
}

# The selected tab's leaves, by name ('' for an unnamed pane): what the tree
# holds now. A closed pane is parked for undo (T1825) with its window kept
# hidden, so the window list cannot say whether it closed; the tree can.
function Get-LeafNames {
    $j = List-Json
    $acc = New-Object System.Collections.ArrayList
    foreach ($tab in @($j.data.windows[0].tabs | ForEach-Object { $_ })) {
        if (-not $tab.selected) { continue }
        Add-Leaves $tab.splits $acc
    }
    return @($acc)
}
function Add-Leaves($node, $acc) {
    if ($null -eq $node) { return }
    if ($node.type -eq 'leaf') { [void]$acc.Add([string]$node.terminal.name); return }
    Add-Leaves $node.left $acc
    Add-Leaves $node.right $acc
}

# The last close button the window logged for pane window $hwnd, in SCREEN
# pixels (the log is client pixels; $origin is the client's screen origin).
function Get-CloseButton([string]$log, [IntPtr]$hwnd, $origin) {
    if (-not (Test-Path $log)) { return $null }
    $hex = '{0:x}' -f [int64]$hwnd
    $hit = @(Select-String -Path $log -Pattern "strip close button hwnd=$hex axis=(\w+) left=(-?\d+) top=(-?\d+) right=(-?\d+) bottom=(-?\d+)")
    if ($hit.Count -eq 0) { return $null }
    $m = $hit[-1].Matches[0]
    return [pscustomobject]@{
        Axis = $m.Groups[1].Value
        Left = [int]$m.Groups[2].Value + $origin.Left
        Top = [int]$m.Groups[3].Value + $origin.Top
        Right = [int]$m.Groups[4].Value + $origin.Left
        Bottom = [int]$m.Groups[5].Value + $origin.Top
    }
}

# -----------------------------------------------------------------------------

$savedLocalAppData = $env:LOCALAPPDATA
$savedAgentBin = $env:GHOSTTY_LOCAL_AGENT_BIN
$savedPipe = $env:GHOZTTY_PIPE_SUFFIX
$env:GHOZTTY_PIPE_SUFFIX = "-stripclose$PID"

Stop-RepoInstances
New-Item -ItemType Directory -Force $root | Out-Null
$tmp = Join-Path $root 'app'
New-Item -ItemType Directory -Force (Get-GhozttyAgentStateDir -Root $tmp) | Out-Null
$env:LOCALAPPDATA = $tmp
$env:GHOSTTY_LOCAL_AGENT_BIN = $agent
$appLog = Join-Path $tmp 'ghoztty\ghoztty-debug.log'

Reset-TestBody
Start-TestForegroundWatch
$td = New-TestDesktop -Interactive:$Interactive

try {
    Assert (Test-Path $exe) 'ghoztty exe exists in zig-out'
    Assert (Test-Path $agent) 'ghoztty-agent exe exists in zig-out'
    [void](Assert-GhozttyIsolatedBuild -Exe $exe)
    if ($NegativeControl) {
        Say 'NEGATIVE CONTROL: B2 presses the strip middle, not its button - this run MUST fail'
    }

    # ---- setup: P | (s1 | (s2 | s3)) at 760 DIP ------------------------------
    $rowDip = 760
    Say "== setup: P | (s1 | (s2 | s3)), $rowDip DIP wide"
    $app = Start-OnTestDesktop -Exe $exe -Arguments $appArgs
    $top = Wait-TestWindow -ProcessId $app.Pid -Class 'GhozttyWindow'
    if ($top -eq [IntPtr]::Zero) { Write-TestAssertedNothing -Reason 'the app never opened a GhozttyWindow' }
    $dpi = [int](Get-TestWindowDpi -Window $top)
    for ($i = 0; $i -lt 10; $i++) {
        Start-Sleep -Milliseconds 400
        $again = [int](Get-TestWindowDpi -Window $top)
        if ($again -eq $dpi) { break }
        $dpi = $again
    }
    if ($dpi -le 0) { $dpi = 96 }
    $script:scale = $dpi / 96.0
    [void](Set-TestWindowPos -Window $top -X 0 -Y 0 -Width (Get-TestChromeDip -Dip 1500 -Scale $script:scale) -Height (Get-TestChromeDip -Dip 700 -Scale $script:scale))
    & $exe +split --direction=right --name=s1 | Out-Null
    [void](Wait-Until { @(Get-Panes $top).Count -ge 2 })
    & $exe +split --pane=s1 --direction=right --name=s2 | Out-Null
    [void](Wait-Until { @(Get-Panes $top).Count -ge 3 })
    & $exe +split --pane=s2 --direction=right --name=s3 | Out-Null
    $c4 = @(Wait-Shown $top 4)
    if ($c4.Count -ne 4) { Write-TestAssertedNothing -Reason "four panes never came up on show (got $($c4.Count))" }
    # The first pane has no name of its own; 'P' only labels it here.
    $names = @('P', 's1', 's2', 's3')
    [void](Set-TestWindowPos -Window $top -X 200 -Y 60 -Width (Get-TestChromeDip -Dip $rowDip -Scale $script:scale) -Height (Get-TestChromeDip -Dip 700 -Scale $script:scale))
    $shown = @(Wait-Shown $top 2)
    $all = @(Get-Panes $top)
    Say ("      dpi {0}; panes: {1}" -f $dpi, (Format-Cols $all))
    if ($shown.Count -ne 2 -or $all.Count -ne 4) { Write-TestAssertedNothing -Reason "the $rowDip DIP row never settled on two on show of four (got $($shown.Count) of $($all.Count))" }
    $tucked = @()
    for ($i = 0; $i -lt $all.Count; $i++) {
        if (-not $all[$i].Visible) { $tucked += [pscustomobject]@{ Pane = $all[$i]; Name = $names[$i] } }
    }
    if ($tucked.Count -ne 2) { Write-TestAssertedNothing -Reason "expected two tucked panes, got $($tucked.Count)" }
    $origin = Get-TestWindowRect -Window $top -Client

    # ---- B1: every strip lays its close button --------------------------------
    Say '== B1: a close button on every strip'
    $btnPx = [int][math]::Round(20 * $script:scale, [MidpointRounding]::AwayFromZero)
    $peekPx = [int][math]::Round(36 * $script:scale, [MidpointRounding]::AwayFromZero)
    $buttons = @{}
    foreach ($t in $tucked) {
        $b = $null
        $deadline = (Get-Date).AddSeconds(8)
        while ($null -eq $b -and (Get-Date) -lt $deadline) {
            $b = Get-CloseButton $appLog $t.Pane.Hwnd $origin
            if ($null -eq $b) { Start-Sleep -Milliseconds 300 }
        }
        if ($null -eq $b) { Assert $false "B1: strip $($t.Name) logged a close button"; continue }
        $buttons[[string][int64]$t.Pane.Hwnd] = $b
        $w = $b.Right - $b.Left
        $h = $b.Bottom - $b.Top
        Say ("      {0}: button {1},{2}-{3},{4} ({5}); pane window {6}-{7} x {8}-{9}" -f $t.Name, $b.Left, $b.Top, $b.Right, $b.Bottom, $b.Axis, $t.Pane.Left, $t.Pane.Right, $t.Pane.Top, $t.Pane.Bottom)
        Assert ($b.Axis -eq 'horizontal') "B1: $($t.Name)'s strip is a vertical blade (axis $($b.Axis))"
        Assert ($w -eq $h -and $w -le $btnPx -and $w -ge ($btnPx - 4)) "B1: $($t.Name)'s button is the header's ${btnPx}px square (${w}x${h})"
        Assert ($b.Left -ge ($t.Pane.Left - $peekPx) -and $b.Right -le ($t.Pane.Right + $peekPx)) "B1: $($t.Name)'s button sits in its strip's column"
        Assert (($b.Top - $origin.Top) -lt ($t.Pane.Top - $origin.Top + 2 * $peekPx)) "B1: $($t.Name)'s button is at the top of its blade (top $($b.Top), pane top $($t.Pane.Top))"
    }
    if ($buttons.Count -ne 2) { Write-TestAssertedNothing -Reason 'the strips never logged their close buttons' }

    # ---- B2: a press on one strip's button closes that pane in place ---------
    Say '== B2: the close button closes its pane'
    # The caret on the rightmost pane on show (a click on it moves nothing).
    $onShow = @(Get-VisiblePanes $top)
    $keep = $onShow[-1]
    [void](Send-TestMouse -Window $top -Target $keep.Hwnd -X ($keep.Left + 60) -Y ($keep.Top + 80))
    [void](Wait-Until { (Focused-Pane-Name) -eq 's3' })
    $focusBefore = Focused-Pane-Name
    $shownBefore = @($onShow | ForEach-Object { [int64]$_.Hwnd })
    $victim = $tucked[0]
    $other = $tucked[1]
    $b = $buttons[[string][int64]$victim.Pane.Hwnd]
    if ($NegativeControl) {
        $px = [int](($b.Left + $b.Right) / 2)
        $py = $victim.Pane.Top + [int](($victim.Pane.Bottom - $victim.Pane.Top) / 2)
    } else {
        $px = [int](($b.Left + $b.Right) / 2)
        $py = [int](($b.Top + $b.Bottom) / 2)
    }
    Say ("      caret on '{0}'; pressing {1} at {2},{3}" -f $focusBefore, $victim.Name, $px, $py)
    [void](Send-TestMouse -Window $top -X $px -Y $py)
    [void](Wait-Until { @(Get-LeafNames).Count -ne 4 -or @(Get-VisiblePanes $top | Where-Object { $shownBefore -notcontains [int64]$_.Hwnd }).Count -gt 0 })
    # settle: a strip coming out or a caret moving after the close would do so within the layout's glide.
    Start-Sleep -Milliseconds 700
    $after = @(Get-Panes $top)
    Say ("      panes: {0}" -f (Format-Cols $after))
    $leaves = @(Get-LeafNames)
    Say ("      tree: {0}" -f (($leaves | ForEach-Object { if ($_) { $_ } else { '(unnamed)' } }) -join ', '))
    # The victim is the unnamed first pane: the tree keeps s1, s2, s3 only.
    Assert ($leaves.Count -eq 3) "B2: three panes stay in the tree ($($leaves.Count))"
    Assert (@($leaves | Where-Object { -not $_ }).Count -eq 0 -and @($leaves | Where-Object { $_ -in @('s1', 's2', 's3') }).Count -eq 3) "B2: $($victim.Name)'s pane is the one closed (s1, s2 and s3 remain)"
    $hidden = @($after | Where-Object { [int64]$_.Hwnd -eq [int64]$victim.Pane.Hwnd -and $_.Visible })
    Assert ($hidden.Count -eq 0) "B2: $($victim.Name)'s window never came on show"
    $shownAfter = @($after | Where-Object Visible | ForEach-Object { [int64]$_.Hwnd })
    $sameShown = ($shownAfter.Count -eq $shownBefore.Count) -and (@($shownBefore | Where-Object { $shownAfter -notcontains $_ }).Count -eq 0)
    Assert $sameShown "B2: the same two panes are on show (no strip came out, none folded)"
    $o = @($after | Where-Object { [int64]$_.Hwnd -eq [int64]$other.Pane.Hwnd })
    Assert ($o.Count -eq 1 -and -not $o[0].Visible) "B2: $($other.Name) is still a strip"
    $focusAfter = Focused-Pane-Name
    Assert ($null -ne $focusBefore -and $focusAfter -eq $focusBefore) "B2: the caret stayed on '$focusBefore' (+list says '$focusAfter')"

    # ---- B3: elsewhere on a strip still brings the pane out -------------------
    Say '== B3: a press away from the button brings the pane out'
    $p = @($after | Where-Object { [int64]$_.Hwnd -eq [int64]$other.Pane.Hwnd })[0]
    $ob = Get-CloseButton $appLog $other.Pane.Hwnd $origin
    if ($p -and $ob) {
        $sx = [int](($ob.Left + $ob.Right) / 2)
        $sy = $p.Top + [int](($p.Bottom - $p.Top) / 2)
        [void](Send-TestMouse -Window $top -X $sx -Y $sy)
        [void](Wait-Until { @(Get-Panes $top | Where-Object { [int64]$_.Hwnd -eq [int64]$other.Pane.Hwnd -and $_.Visible }).Count -eq 1 })
        $now = @(Get-Panes $top)
        Say ("      panes: {0}" -f (Format-Cols $now))
        $me = @($now | Where-Object { [int64]$_.Hwnd -eq [int64]$other.Pane.Hwnd })
        Assert ($me.Count -eq 1 -and $me[0].Visible) "B3: $($other.Name) came on show"
        $leaves3 = @(Get-LeafNames)
        Assert ($leaves3.Count -eq 3) "B3: nothing closed ($($leaves3.Count) panes in the tree)"
        $f = Focused-Pane-Name
        Assert ($f -eq $other.Name) "B3: $($other.Name) has the caret (+list says '$f')"
    } else {
        Assert $false "B3: $($other.Name)'s strip is still there to press"
    }

    Complete-TestBody
} catch {
    $script:fail++
    Say "FAIL  script terminated: $($_.Exception.Message)"
    Say "      at $($_.InvocationInfo.ScriptLineNumber): $($_.InvocationInfo.Line.Trim())"
} finally {
    Say '== cleanup'
    foreach ($r in @($script:GhozttyTestDesktopLaunches)) { if ($r) { $r.Killed = $true } }
    Remove-TestDesktop
    Stop-RepoInstances
    $env:LOCALAPPDATA = $savedLocalAppData
    if ($null -ne $savedAgentBin) { $env:GHOSTTY_LOCAL_AGENT_BIN = $savedAgentBin }
    else { Remove-Item env:GHOSTTY_LOCAL_AGENT_BIN -ErrorAction SilentlyContinue }
    $env:GHOZTTY_PIPE_SUFFIX = $savedPipe
    if ($script:fail -eq 0) { Remove-Item -Recurse -Force $root -ErrorAction SilentlyContinue }
    else { Say "artifacts preserved at $root" }
}

$fgSeen = @(Stop-TestForegroundWatch)
if (-not $Interactive -and $env:GHOZTTY_TEST_INTERACTIVE -ne '1') {
    $launched = @(Get-TestLaunchedPids)
    Assert ($fgSeen.Count -gt 0) 'Z1 the foreground watcher actually sampled (negative control)'
    $leaked = @($launched | Where-Object { $fgSeen -contains $_ })
    Assert ($leaked.Count -eq 0) 'Z2 no test-desktop app ever became foreground on the interactive desktop'
}

if ($script:fail -eq 0 -and -not $NegativeControl) {
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $repo 'scripts\guard-due.ps1') `
        update -Guard strip-close -Repo $repo 2>&1 | ForEach-Object { Say "  $_" }
}

Say ''
Write-TestVerdict -Label 'T4533 STRIP CLOSE' -Pass $script:pass -Fail $script:fail
