# T4534 acceptance: closing a pane never takes the caret from a focused
# viewer pane.
#
# THE CLAIM. Mac f679433763 (`removeSurfaceNode`): a close moves the caret
# only when the closed pane HAD it. With the caret in a viewer, closing any
# other pane - another terminal, the terminal focused last before the viewer,
# a terminal whose shell exits - leaves the caret in the viewer. Before T4534
# Windows kept it only for the sidebar's x (T2298) and a strip's close button
# (T4533); every other close of an unfocused pane handed the caret to that
# pane's neighbour (`closeSplitPane` in window_tab_close.zig).
#
# Layout: P | a | b | V at 1600 DIP (every pane ~400 DIP, none tucked), the
# caret in the viewer V (`+split --view --focus`). Each leg picks a victim
# whose neighbour is a TERMINAL, so the old rule would visibly move the caret:
#
#   C1) `+close --target=a`: a's next pane is b. The caret stays in V.
#   C2) `+close` of P, the terminal focused last before V (Mac's test
#       closingTheTerminalLastFocusedLeavesTheCaretInTheViewer): P's next is b.
#   C3) a fresh terminal c split off b (in the background), then b's shell
#       exits: b's next is c. The caret stays in V.
#
# Two oracles per leg, because they fail differently: +list --json says the
# tab's active pane (the model, what window-targeted verbs act on) is still
# the viewer, and the app's GUI thread's focused window is still the one it
# was before the close (the keyboard - a deferred SetFocus onto the
# neighbour is what the old rule did).
#
# -NegativeControl asserts C1's old behaviour (the caret on b) and MUST fail.
#
# Hermetic: per-run LOCALAPPDATA, per-run agent binary override, a private IPC
# pipe suffix, and it only ever kills ghoztty processes launched from this
# repo's zig-out. Runs on the BACKGROUND test desktop.
#
#   powershell -NoProfile -File test\win32\close-keeps-viewer-caret.ps1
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
$root = Join-Path $env:TEMP "ghoztty-close-viewer-caret-$PID"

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

$appArgs = @('--config-default-files=false', '--session-persistence=false', '--confirm-close-surface=false')

# Poll $cond until it holds or $timeoutMs passes; its last answer.
function Wait-Until([scriptblock]$cond, [int]$timeoutMs = 8000) {
    $deadline = (Get-Date).AddMilliseconds($timeoutMs)
    do {
        if (& $cond) { return $true }
        Start-Sleep -Milliseconds 150
    } while ((Get-Date) -lt $deadline)
    return [bool](& $cond)
}
function List-Json { (& $exe +list --json 2>$null | Out-String) | ConvertFrom-Json }

# The selected tab's leaves in tree order: name, id, type, focused.
function Get-Leaves {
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
    if ($node.type -eq 'leaf') {
        $t = $node.terminal
        [void]$acc.Add([pscustomobject]@{ Name = [string]$t.name; Id = [string]$t.id; Type = [string]$t.type; Focused = [bool]$t.focused })
        return
    }
    Add-Leaves $node.left $acc
    Add-Leaves $node.right $acc
}
function Format-Leaves($leaves) {
    return (($leaves | ForEach-Object {
        $n = if ($_.Name) { $_.Name } else { '(unnamed)' }
        "$n/$($_.Type)$(if ($_.Focused) { '*' })"
    }) -join ', ')
}
# The focused leaf's label: its name, else '(unnamed)'; $null when none.
function Focused-Label {
    $f = @(Get-Leaves | Where-Object Focused)
    if ($f.Count -ne 1) { return $null }
    if ($f[0].Name) { return $f[0].Name }
    return '(unnamed)'
}

# True when the GUI thread's focused window is $expected for the whole hold -
# sampled across it, so a late deferred SetFocus onto a neighbour is caught.
function Test-FocusStays([IntPtr]$top, [int64]$expected, [int]$holdMs = 1500) {
    $held = 0
    while ($held -le $holdMs) {
        $f = [int64](Get-TestFocusedWindow -Window $top)
        if ($f -ne $expected) { $script:lastFocus = $f; return $false }
        Start-Sleep -Milliseconds 50
        $held += 50
    }
    $script:lastFocus = $expected
    return $true
}
function Describe-Hwnd([int64]$h) {
    if ($h -eq 0) { return '0' }
    return ('{0:x} ({1})' -f $h, (Get-TestWindowClass -Window ([IntPtr]$h)))
}

# One close leg: the caret is in the viewer before, $closeAction closes the
# victim, and both oracles must still name the viewer after.
function Invoke-CloseLeg([string]$leg, [string]$victim, [string]$oldHeir, [scriptblock]$closeAction) {
    $before = @(Get-Leaves)
    $focusHwnd = [int64](Get-TestFocusedWindow -Window $top)
    Say ("      before: {0}; focused window {1}" -f (Format-Leaves $before), (Describe-Hwnd $focusHwnd))
    if ((Focused-Label) -ne 'v') { Write-TestAssertedNothing -Reason "$leg setup: the caret is not in the viewer before the close (+list: $(Format-Leaves $before))" }
    if ($focusHwnd -eq 0) { Write-TestAssertedNothing -Reason "$leg setup: the app's GUI thread has no focused window to hold" }
    $n = $before.Count
    & $closeAction
    $gone = Wait-Until { @(Get-Leaves).Count -eq ($n - 1) } 12000
    Assert $gone "$leg the victim closed ($n -> $(@(Get-Leaves).Count) panes)"
    $kbd = Test-FocusStays $top $focusHwnd
    $after = @(Get-Leaves)
    Say ("      after:  {0}; focused window {1}" -f (Format-Leaves $after), (Describe-Hwnd $script:lastFocus))
    $label = Focused-Label
    if ($NegativeControl -and $leg -eq 'C1') {
        Assert ($label -eq $oldHeir) "NEGATIVE $leg the caret moved to $oldHeir (+list says '$label')"
        return
    }
    Assert ($label -eq 'v') "$leg +list: the viewer is still the focused pane (says '$label'; the old rule gave '$oldHeir')"
    Assert $kbd "$leg keyboard: the focused window never left $(Describe-Hwnd $focusHwnd) (saw $(Describe-Hwnd $script:lastFocus))"
}

# -----------------------------------------------------------------------------

$savedLocalAppData = $env:LOCALAPPDATA
$savedAgentBin = $env:GHOSTTY_LOCAL_AGENT_BIN
$savedPipe = $env:GHOZTTY_PIPE_SUFFIX
$env:GHOZTTY_PIPE_SUFFIX = "-closecaret$PID"

Stop-RepoInstances
New-Item -ItemType Directory -Force $root | Out-Null
$tmp = Join-Path $root 'app'
New-Item -ItemType Directory -Force (Get-GhozttyAgentStateDir -Root $tmp) | Out-Null
$env:LOCALAPPDATA = $tmp
$env:GHOSTTY_LOCAL_AGENT_BIN = $agent
$md = Join-Path $root 'page.md'
Set-Content -Path $md -Value "# Caret fixture`n`nsome text`n" -Encoding ascii

Reset-TestBody
Start-TestForegroundWatch
$td = New-TestDesktop -Interactive:$Interactive

try {
    Assert (Test-Path $exe) 'ghoztty exe exists in zig-out'
    Assert (Test-Path $agent) 'ghoztty-agent exe exists in zig-out'
    [void](Assert-GhozttyIsolatedBuild -Exe $exe)
    if ($NegativeControl) {
        Say 'NEGATIVE CONTROL: C1 asserts the caret moved to b (the old rule) - this run MUST fail'
    }

    # ---- setup: P | a | b | V, the caret in V ---------------------------------
    Say '== setup: P | a | b | V at 1600 DIP, the caret in the viewer'
    $app = Start-OnTestDesktop -Exe $exe -Arguments $appArgs
    $top = Wait-TestWindow -ProcessId $app.Pid -Class 'GhozttyWindow'
    if ($top -eq [IntPtr]::Zero) { Write-TestAssertedNothing -Reason 'the app never opened a GhozttyWindow' }
    $dpi = [int](Get-TestWindowDpi -Window $top)
    if ($dpi -le 0) { $dpi = 96 }
    $scale = $dpi / 96.0
    [void](Set-TestWindowPos -Window $top -X 0 -Y 0 -Width (Get-TestChromeDip -Dip 1600 -Scale $scale) -Height (Get-TestChromeDip -Dip 700 -Scale $scale))
    [void](Wait-Until { @(Get-Leaves).Count -ge 1 })
    & $exe +split --direction=right --name=a | Out-Null
    [void](Wait-Until { @(Get-Leaves).Count -ge 2 })
    & $exe +split --pane=a --direction=right --name=b | Out-Null
    [void](Wait-Until { @(Get-Leaves).Count -ge 3 })
    # The caret leaves P (focused at launch) for the viewer: P is the
    # terminal focused last when C2 closes it.
    & $exe +split --pane=b --direction=right --name=v "--view=$md" --focus | Out-Null
    [void](Wait-Until { (Focused-Label) -eq 'v' } 12000)
    $leaves = @(Get-Leaves)
    Say ("      dpi {0}; tree: {1}" -f $dpi, (Format-Leaves $leaves))
    $shape = ($leaves.Count -eq 4) -and ($leaves[0].Name -notin @('a', 'b', 'v')) -and ($leaves[1].Name -eq 'a') -and ($leaves[2].Name -eq 'b') -and ($leaves[3].Name -eq 'v') -and ($leaves[3].Type -eq 'viewer')
    if (-not $shape) { Write-TestAssertedNothing -Reason "the layout never settled on P | a | b | V (got $(Format-Leaves $leaves))" }
    $pId0 = $leaves[0].Id
    # The keyboard oracle reads the GUI thread's focus: let the viewer's
    # deferred SetFocus land in the page (Chromium's input window) first.
    [void](Wait-Until {
        $h = [int64](Get-TestFocusedWindow -Window $top)
        $h -ne 0 -and (Get-TestWindowClass -Window ([IntPtr]$h)) -like 'Chrome_*'
    } 10000)
    $tucked = @(Get-TestChildWindows -Window $top -Class 'GhozttyTerminal' | Where-Object { -not $_.Visible })
    if ($tucked.Count -gt 0) { Write-TestAssertedNothing -Reason "$($tucked.Count) terminal(s) tucked into strips: the row is too narrow for this script's shape" }

    # ---- C1: +close a terminal that is not the one focused last ---------------
    Say '== C1: +close a (its next pane is the terminal b)'
    Invoke-CloseLeg 'C1' 'a' 'b' { & $exe +close --target=a | Out-Null }

    # ---- C2: +close the terminal focused last before the viewer ---------------
    Say '== C2: +close P, the terminal focused last before the viewer'
    Invoke-CloseLeg 'C2' '(unnamed)' 'b' { & $exe +close "--target=$pId0" | Out-Null }

    # ---- C3: a terminal's shell exits -----------------------------------------
    Say '== C3: b''s shell exits (its next pane is the terminal c)'
    & $exe +split --pane=b --direction=right --name=c | Out-Null
    [void](Wait-Until { @(Get-Leaves).Count -eq 3 })
    $l3 = @(Get-Leaves)
    Say ("      tree: {0}" -f (Format-Leaves $l3))
    if (-not (($l3.Count -eq 3) -and ($l3[0].Name -eq 'b') -and ($l3[1].Name -eq 'c') -and ($l3[2].Name -eq 'v'))) {
        Write-TestAssertedNothing -Reason "C3 setup: the tree never settled on b | c | V (got $(Format-Leaves $l3))"
    }
    # The background split leaves the caret where it is (T1797).
    [void](Wait-Until { (Focused-Label) -eq 'v' } 4000)
    Invoke-CloseLeg 'C3' 'b' 'c' { & $exe +send-keys --target=b 'exit' Enter | Out-Null }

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
        update -Guard close-keeps-viewer-caret -Repo $repo 2>&1 | ForEach-Object { Say "  $_" }
}

Say ''
Write-TestVerdict -Label 'T4534 CLOSE KEEPS VIEWER CARET' -Pass $script:pass -Fail $script:fail
