# T4409 acceptance (Mac 5d120b9f1d, FocusKeepsCollapsedTests): putting the
# caret in a pane of ANOTHER row never changes a stacked row's collapse.
#
# THE CLAIM. A stacked row's run used to slide to show its own most recently
# focused pane whenever the window laid out again. So after an agent's side
# pane (+split, no focus) had made its caller a strip, focusing any pane in
# another row brought the caller back out and sent the side pane into a
# strip. `pane_stack_layout.stickyRun` now slides a row only for the FOCUSED
# pane (or a featured one), so the row stays as it was.
#
# Layout: (P | side) over bot, the window narrow enough that the top row has
# room for one card. `side` is opened off P without the caret, so it is the
# card on show and P is the strip.
#
# Claims:
#   K1) with the side pane opened, it is on show and P is tucked
#   K2) a `ghoztty://focus/bot` link (the IPC focus the CLI and palette share)
#       moves the caret to bot, and the top row is unchanged: side still on
#       show, P still tucked
#   K3) control: focusing P itself still brings it out (and side tucks), so
#       K2 is not a row that has stopped sliding altogether
#
# -NegativeControl inverts K2 to "P came back out" - the answer before T4409 -
# and MUST fail.
#
# Hermetic: per-run LOCALAPPDATA, per-run agent binary override, a private IPC
# pipe suffix, and it only ever kills ghoztty processes launched from this
# repo's zig-out. Runs on the BACKGROUND test desktop.
#
#   powershell -NoProfile -File test\win32\focus-keeps-collapsed.ps1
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

# Room for one 225 DIP card and a strip in the top row, not two cards.
$narrowDip = 440

$script:pass = 0
$script:fail = 0
$root = Join-Path $env:TEMP "ghoztty-focus-keeps-collapsed-$PID"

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

$appArgs = @('--config-default-files=false', '--session-persistence=false')

function Px([double]$Dip) { Get-TestChromeDip -Dip $Dip -Scale $script:scale }

# Every leaf of the selected tab: name (P for the unnamed first pane), id,
# focus, minimized (+list --json, T2103: minimized = tucked).
function Get-Leaves {
    $out = New-Object System.Collections.ArrayList
    $walk = $null
    $walk = {
        param($node)
        if ($null -eq $node) { return }
        if ($node.type -eq 'leaf') {
            $t = $node.terminal
            $name = if ($t.name -and [string]$t.name -ne [string]$t.id) { [string]$t.name } else { 'P' }
            [void]$out.Add([pscustomobject]@{ Name = $name; Id = [string]$t.id; Focused = [bool]$t.focused; Minimized = ($t.minimized -eq $true) })
            return
        }
        & $walk $node.left
        & $walk $node.right
    }
    $j = $null
    try { $j = (& $exe +list --json 2>$null | Out-String) | ConvertFrom-Json } catch { return @() }
    foreach ($tab in @($j.data.windows[0].tabs | ForEach-Object { $_ })) {
        if ($tab.selected) { & $walk $tab.splits }
    }
    return $out.ToArray()
}
function Get-Leaf([string]$name) { @(Get-Leaves | Where-Object { $_.Name -eq $name }) | Select-Object -First 1 }
function Format-Leaves {
    return ((Get-Leaves | ForEach-Object { "$($_.Name)$(if ($_.Minimized) { '[min]' })$(if ($_.Focused) { '*' })" }) -join ' ')
}
# Wait until the leaf `$name` reads `$minimized` (and, when given, focus is on
# `$focus`).
function Wait-State([string]$name, [bool]$minimized, [string]$focus, [int]$ms = 6000) {
    $deadline = (Get-Date).AddMilliseconds($ms)
    do {
        $l = Get-Leaf $name
        $f = @(Get-Leaves | Where-Object Focused) | Select-Object -First 1
        if ($l -and $l.Minimized -eq $minimized -and (-not $focus -or ($f -and $f.Name -eq $focus))) { return $true }
        Start-Sleep -Milliseconds 250
    } while ((Get-Date) -lt $deadline)
    return $false
}
# Wait until `+list` reports `$n` panes.
function Wait-LeafCount([int]$n, [int]$ms = 8000) {
    $deadline = (Get-Date).AddMilliseconds($ms)
    do {
        if (@(Get-Leaves).Count -eq $n) { return $true }
        Start-Sleep -Milliseconds 250
    } while ((Get-Date) -lt $deadline)
    return $false
}
function Focus-Link([string]$target) {
    $link = "ghoztty-debug://focus/$target"
    & $exe $link 2>&1 | Out-Null
}

# -----------------------------------------------------------------------------

$savedLocalAppData = $env:LOCALAPPDATA
$savedAgentBin = $env:GHOSTTY_LOCAL_AGENT_BIN
$savedPipe = $env:GHOZTTY_PIPE_SUFFIX
$env:GHOZTTY_PIPE_SUFFIX = "-fkc$PID"

Stop-RepoInstances
New-Item -ItemType Directory -Force $root | Out-Null
$tmp = Join-Path $root 'app'
New-Item -ItemType Directory -Force (Get-GhozttyAgentStateDir -Root $tmp) | Out-Null
$env:LOCALAPPDATA = $tmp
$env:GHOSTTY_LOCAL_AGENT_BIN = $agent

Reset-TestBody
Start-TestForegroundWatch
$td = New-TestDesktop -Interactive:$Interactive

try {
    Assert (Test-Path $exe) 'ghoztty exe exists in zig-out'
    Assert (Test-Path $agent) 'ghoztty-agent exe exists in zig-out'
    [void](Assert-GhozttyIsolatedBuild -Exe $exe)
    if ($NegativeControl) {
        Say 'NEGATIVE CONTROL: K2 is inverted to "P came back out" - this run MUST fail'
    }

    # ---- setup: (P | side) over bot ---------------------------------------------
    Say '== setup: (P | side) over bot'
    $app = Start-OnTestDesktop -Exe $exe -Arguments $appArgs
    $top = Wait-TestWindow -ProcessId $app.Pid -Class 'GhozttyWindow'
    if ($top -eq [IntPtr]::Zero) { Write-TestAssertedNothing -Reason 'the app never opened a GhozttyWindow' }
    # Two DPI readings in a row must agree (pane-stack-grid.ps1's reason).
    # settle: a window read the moment it appears can still answer 96 before it takes its monitor's DPI
    Start-Sleep -Milliseconds 800
    $dpi = [int](Get-TestWindowDpi -Window $top)
    for ($i = 0; $i -lt 10; $i++) {
        Start-Sleep -Milliseconds 400
        $again = [int](Get-TestWindowDpi -Window $top)
        if ($again -eq $dpi) { break }
        $dpi = $again
    }
    if ($dpi -le 0) { $dpi = 96 }
    $script:scale = $dpi / 96.0
    [void](Set-TestWindowPos -Window $top -X 0 -Y 0 -Width (Px 1500) -Height (Px 800))
    [void](Wait-LeafCount 1)
    $first = @(Get-Leaves)
    if ($first.Count -ne 1) { Write-TestAssertedNothing -Reason "+list did not list the one first pane (got $($first.Count))" }
    $firstPaneId = $first[0].Id
    & $exe +split --pane=$firstPaneId --direction=down --name=bot | Out-Null
    if (-not (Wait-LeafCount 2)) { Write-TestAssertedNothing -Reason "the bot split never came up ($(Format-Leaves))" }
    # The caret back on P by a real focus change, so the split's featuring ends
    # (T2257) and the next split is the only featured pane.
    Focus-Link 'bot'
    if (-not (Wait-State 'bot' $false 'bot')) { Write-TestAssertedNothing -Reason "the caret never went to bot ($(Format-Leaves))" }
    Focus-Link $firstPaneId
    if (-not (Wait-State 'P' $false 'P')) { Write-TestAssertedNothing -Reason "the caret never came back to P ($(Format-Leaves))" }
    & $exe +split --pane=$firstPaneId --direction=right --name=side | Out-Null
    [void](Wait-LeafCount 3)
    $leaves = @(Get-Leaves)
    Say ("      wide: {0}" -f (Format-Leaves))
    if ($leaves.Count -ne 3) { Write-TestAssertedNothing -Reason "the layout never had three panes ($(Format-Leaves))" }

    [void](Set-TestWindowPos -Window $top -X 0 -Y 0 -Width (Px $narrowDip) -Height (Px 800))

    # ---- K1: the side pane is on show, its caller the strip ---------------------
    Say "== K1: $narrowDip DIP wide, side pane opened without the caret"
    $k1 = Wait-State 'P' $true 'P'
    Say ("      {0}" -f (Format-Leaves))
    if (-not $k1) { Write-TestAssertedNothing -Reason "the top row never collapsed to the side pane ($(Format-Leaves))" }
    Assert (-not (Get-Leaf 'side').Minimized) 'K1: the side pane is on show'
    Assert ((Get-Leaf 'P').Minimized) 'K1: its caller P is the strip'
    Assert ((Get-Leaf 'P').Focused) 'K1: P kept the caret'

    # ---- K2: focus in the other row changes nothing up here ---------------------
    Say '== K2: ghoztty://focus/bot (the other row)'
    Focus-Link 'bot'
    $moved = Wait-State 'bot' $false 'bot'
    # A wrong answer is a relayout that brings P out, so the claim is that
    # nothing happens: there is no event to wait on.
    # settle: the absence of a relayout can only be observed by waiting past when it would land
    Start-Sleep -Milliseconds 1500
    Say ("      {0}" -f (Format-Leaves))
    Assert $moved 'K2: the caret is on bot'
    if ($NegativeControl) {
        Assert (-not (Get-Leaf 'P').Minimized) 'NEGATIVE: P came back out'
    } else {
        Assert ((Get-Leaf 'P').Minimized) 'K2: P is still the strip'
        Assert (-not (Get-Leaf 'side').Minimized) 'K2: the side pane is still on show'
    }

    # ---- K3: control - focusing P itself brings it out --------------------------
    Say '== K3: ghoztty://focus/P (control)'
    Focus-Link $firstPaneId
    $out = Wait-State 'P' $false 'P'
    [void](Wait-State 'side' $true 'P')
    Say ("      {0}" -f (Format-Leaves))
    Assert $out 'K3: P is on show with the caret'
    Assert ((Get-Leaf 'side').Minimized) 'K3: the side pane became the strip'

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
        update -Guard focus-keeps-collapsed -Repo $repo 2>&1 | ForEach-Object { Say "  $_" }
}

Say ''
Write-TestVerdict -Label 'T4409 FOCUS KEEPS COLLAPSED' -Pass $script:pass -Fail $script:fail
