# Close-then-reopen acceptance (tracker T4146): close a couple of panes, open
# new ones, and every new pane is a FRESH shell - never the session (or the
# screen) of a pane that was just closed.
#
#   powershell -NoProfile -File test\win32\pane-reopen-fresh-session.ps1
#
# User report (twice, T4031 then T4146): "I open a WSL window. I open a couple
# panes inside. I close them, I reopen. I expect new bash prompts but they are
# the same shell I just closed." T4031's harness (remote-inherit.ps1 4b) only
# ever SPLIT; this one closes first, which is the step the report turns on.
#
# Two routes, the same cycle on each:
#   A. LOCAL window, session persistence ON (the default): panes are hosted by
#      the local agent - the route a `wsl:<distro>` pane takes on Windows. The
#      shell here is cmd.exe (WSL is never started by a harness, CLAUDE.md);
#      the agent/session plumbing under it is the same.
#   B. REMOTE window on a loopback ghoztty-agent - the route a WSL machine
#      dialed from the chooser takes.
#
# The cycle: open two panes (a keyboard ctrl+d split and a `+split`), echo a
# unique marker into each, close both (ctrl+w on one, `+close` on the other),
# open two more the same way, and then a tab (ctrl+t) closed and reopened.
# Oracles, per new pane: its session id is not any earlier pane's, no two
# panes share one, and its screen carries none of the closed panes' markers.
# Then, once the close-undo window (`undo-timeout`, 5 s by default) has run
# out, the closed panes' sessions must be gone from the agent.
#
# Runs on a background Win32 desktop (test/win32/lib/TestDesktop.ps1), so it
# never takes the user's foreground - asserted at the end, not assumed.
param(
    [string]$Exe = 'D:\git\ghoztty\zig-out\bin\ghoztty.exe',
    [string]$AgentExe = 'D:\git\ghoztty\zig-out\bin\ghoztty-agent.exe',
    [int]$Port = 0,
    [switch]$Interactive
)

$ErrorActionPreference = 'Continue'
$script:failures = 0
$script:passes = 0
$tmp = Join-Path $env:TEMP "ghoztty-t4146-$PID"
New-Item -ItemType Directory -Force $tmp | Out-Null
# Isolate the IPC endpoint (inherited through CreateProcessW) so this run's
# +verbs reach THIS instance and not whatever answers the shared pipe.
$env:GHOZTTY_PIPE_SUFFIX = "-t4146$PID"

. (Join-Path $PSScriptRoot 'lib\TestDesktop.ps1')
. (Join-Path $PSScriptRoot 'lib\FreePort.ps1')
. (Join-Path $PSScriptRoot 'lib\ListTree.ps1')
. (Join-Path $PSScriptRoot 'lib\CleanSlate.ps1')
. (Join-Path $PSScriptRoot 'lib\TestScore.ps1')   # T271/T1768: arms the run

$Port = Resolve-TestPort -Name 'agent' -Port $Port

function Assert($name, $cond) {
    if ($cond) { "  PASS $name"; $script:passes++ } else { "  FAIL $name"; $script:failures++ }
}

function Stop-DebugGhoztty {
    Reset-GhozttyTestState -Exe $Exe -SettleMs 1000 | Out-Null
}

function Get-ListJson {
    cmd /c "`"$Exe`" +list --json > `"$tmp\list.json`" 2>&1" | Out-Null
    Get-Content "$tmp\list.json" -Raw
}

# Every leaf of one window, as objects carrying name / session_id.
function Get-WindowLeaves([string]$target) {
    $raw = Get-ListJson
    $j = $null
    try { $j = $raw | ConvertFrom-Json } catch { $j = $null }
    # @() OUTSIDE the if: a one-element result unrolls to a bare object on PS5.1.
    $win = @(if ($null -ne $j) { $j.data.windows | ForEach-Object { $_ } | Where-Object { $_.target -eq $target } })
    $leaves = @()
    if ($win.Count -eq 1) {
        foreach ($t in @($win[0].tabs | ForEach-Object { $_ })) {
            foreach ($lf in (Get-GhozttyListLeaves $t.splits)) { $leaves += $lf }
        }
    }
    , $leaves
}

# Wait until the window lists exactly $count panes, each bound to a session.
function Wait-WindowLeaves([string]$target, [int]$count) {
    $leaves = @()
    $deadline = (Get-Date).AddSeconds(15)
    while ((Get-Date) -lt $deadline) {
        $leaves = @(Get-WindowLeaves $target | ForEach-Object { $_ })
        if ($leaves.Count -eq $count -and @($leaves | Where-Object { -not $_.session_id }).Count -eq 0) { break }
        Start-Sleep -Milliseconds 300
    }
    , $leaves
}

function Read-Pane([string]$name) {
    $out = Join-Path $tmp "read-$name.txt"
    cmd /c "`"$Exe`" +read --name=$name --lines=60 > `"$out`" 2>&1" | Out-Null
    Get-Content $out -Raw
}

# Poll a pane's screen until it matches $like (a -like pattern), up to 10 s.
function Wait-PaneText([string]$name, [string]$like) {
    $deadline = (Get-Date).AddSeconds(10)
    while ((Get-Date) -lt $deadline) {
        if ((Read-Pane $name) -like $like) { return $true }
        Start-Sleep -Milliseconds 250
    }
    return $false
}

function Get-WindowHwnd([string]$target) {
    $raw = Get-ListJson
    try { $j = $raw | ConvertFrom-Json } catch { return [IntPtr]::Zero }
    $w = @($j.data.windows | Where-Object { $_.target -eq $target })
    if ($w.Count -eq 0) { return [IntPtr]::Zero }
    return [IntPtr][int64]$w[0].id
}

# One keyboard chord to the window's focused pane, the way a user types it.
function Send-Chord([string]$target, [string]$mods, [string]$key) {
    $top = Get-WindowHwnd $target
    if ($top -eq [IntPtr]::Zero) { return $false }
    Focus-TestWindow -Window $top | Out-Null
    $active = [IntPtr](Wait-TestFocusedWindow -Window $top -Class 'GhozttyTerminal')
    if ($active -eq [IntPtr]::Zero) { return $false }
    return (Send-TestKeys -Window $top -Target $active -Modifiers $mods -Key $key)
}

# Name the one pane in $after that is not in $before (keyboard-made panes
# carry generated names), so +send-keys / +read can address it.
function Get-NewLeaf($before, $after) {
    $old = @($before | ForEach-Object { $_.name })
    @($after | Where-Object { $old -notcontains $_.name })
}

# A remote pane's interactive close asks Close vs Disconnect (T1390), with
# Disconnect the Enter default - the answer a user most likely gave. Take it
# (or the button named), so the cycle runs the user's real path. Returns the
# button pressed, or '' when no confirmation came up (a local pane).
function Resolve-CloseConfirm([string]$caption = 'Disconnect') {
    $dlg = Wait-TestWindow -ProcessId $script:app.Pid -Class 'GhozttyConfirmDialog' -TimeoutMs 3000
    if (-not $dlg -or $dlg -eq [IntPtr]::Zero) { return '' }
    $btn = @(Get-TestControls -Window $dlg -Class 'Button' | Where-Object { $_.Text -eq $caption })
    if ($btn.Count -ne 1) { return "missing:$caption" }
    [void](Send-TestControlClick -Control ([IntPtr]$btn[0].Hwnd))
    Start-Sleep -Milliseconds 500   # settle: the dialog's click lands and the close it answers runs before the leaf poll
    return $caption
}

# The whole close-then-reopen cycle on one window. $label prefixes the asserts
# and the markers, so the two routes never read each other's text.
function Invoke-ReopenCycle([string]$target, [string]$label) {
    $script:lastClosed = @()
    $base = @(Wait-WindowLeaves $target 1 | ForEach-Object { $_ })
    Assert "[$label] the window starts with one pane bound to a session" ($base.Count -eq 1 -and $base[0].session_id)
    $seen = @{}   # every session id this window has ever shown
    foreach ($l in $base) { $seen[[string]$l.session_id] = 'base' }

    # --- open two panes: a ctrl+d split and a +split ---
    Assert "[$label] ctrl+d injected" (Send-Chord $target 'ctrl' 'D')
    $one = @(Wait-WindowLeaves $target 2 | ForEach-Object { $_ })
    $kb = @(Get-NewLeaf $base $one)
    cmd /c "`"$Exe`" +split --target=$target > `"$tmp\split-$label-1.txt`" 2>&1" | Out-Null
    $two = @(Wait-WindowLeaves $target 3 | ForEach-Object { $_ })
    $cli = @(Get-NewLeaf $one $two)
    Assert "[$label] two panes opened (keyboard + CLI)" ($kb.Count -eq 1 -and $cli.Count -eq 1)
    if ($kb.Count -ne 1 -or $cli.Count -ne 1) { return }
    $closed = @($kb[0], $cli[0])
    $markers = @()
    $i = 0
    foreach ($p in $closed) {
        $i++
        $m = "T4146-$label-OLD-$i"
        $markers += $m
        $seen[[string]$p.session_id] = 'closed'
        # argv-audit: a fixed ASCII marker (T4146-<label>-OLD-<n>) typed as text, then submitted
        & $Exe +send-keys --target=$($p.name) "echo $m" Enter 2>&1 | Out-Null
    }
    $echoed = 0
    foreach ($p in $closed) { if (Wait-PaneText $p.name "*T4146-$label-OLD-*") { $echoed++ } }
    Assert "[$label] both panes echoed their marker (control)" ($echoed -eq 2)
    $closedSids = @($closed | ForEach-Object { [string]$_.session_id })
    "    [$label] panes about to close: $($closed.name -join ', ') sessions: $($closedSids -join ', ')"

    # --- close both: ctrl+w the keyboard split (it took focus; a CLI split
    # does not, T1797), then +close the other ---
    Assert "[$label] ctrl+w injected" (Send-Chord $target 'ctrl' 'W')
    $answer = Resolve-CloseConfirm
    "    [$label] close confirmation answered: '$answer'"
    if ($label -eq 'rem') { Assert "[$label] the remote close asked, and took Disconnect (the default)" ($answer -eq 'Disconnect') }
    $mid = @(Wait-WindowLeaves $target 2 | ForEach-Object { $_ })
    "    [$label] after ctrl+w: $(@($mid | ForEach-Object { $_.name }) -join ', ')"
    Assert "[$label] ctrl+w closed the keyboard split" (@($mid | Where-Object { $_.name -eq $kb[0].name }).Count -eq 0)
    & $Exe +close --target=$($cli[0].name) 2>&1 | Out-Null
    $back = @(Wait-WindowLeaves $target 1 | ForEach-Object { $_ })
    Assert "[$label] both panes closed (one pane left)" ($back.Count -eq 1)

    # --- reopen two: the same way, at once (inside the undo window, as a user would) ---
    Assert "[$label] ctrl+d injected again" (Send-Chord $target 'ctrl' 'D')
    $r1 = @(Wait-WindowLeaves $target 2 | ForEach-Object { $_ })
    $kb2 = @(Get-NewLeaf $back $r1)
    cmd /c "`"$Exe`" +split --target=$target > `"$tmp\split-$label-2.txt`" 2>&1" | Out-Null
    $r2 = @(Wait-WindowLeaves $target 3 | ForEach-Object { $_ })
    $cli2 = @(Get-NewLeaf $r1 $r2)
    Assert "[$label] two panes reopened" ($kb2.Count -eq 1 -and $cli2.Count -eq 1)
    $fresh = @($kb2) + @($cli2)
    foreach ($p in $fresh) { [void](Wait-PaneText $p.name '*>*') }   # a prompt has painted
    Start-Sleep -Seconds 2   # settle: the absence check below needs the new shells' whole startup to have landed - a fixed span by design
    foreach ($p in $fresh) {
        $sid = [string]$p.session_id
        "    [$label] reopened pane $($p.name) session $sid"
        Assert "[$label] reopened pane $($p.name) has a session" ($sid -ne '')
        Assert "[$label] reopened pane $($p.name) is NOT a closed pane's session" (-not $seen.ContainsKey($sid))
        $screen = Read-Pane $p.name
        $leak = @($markers | Where-Object { $screen -like "*$_*" })
        Assert "[$label] reopened pane $($p.name) shows none of the closed panes' output" ($leak.Count -eq 0)
        $seen[$sid] = 'fresh'
    }
    $allNow = @($r2 | ForEach-Object { [string]$_.session_id })
    Assert "[$label] no two live panes share a session" ((@($allNow | Sort-Object -Unique)).Count -eq $allNow.Count)

    # --- a tab: ctrl+t, mark, ctrl+w, ctrl+t again ---
    $pre = @(Get-WindowLeaves $target | ForEach-Object { $_ })
    Assert "[$label] ctrl+t injected" (Send-Chord $target 'ctrl' 'T')
    $t1 = @(Wait-WindowLeaves $target ($pre.Count + 1) | ForEach-Object { $_ })
    $tab = @(Get-NewLeaf $pre $t1)
    Assert "[$label] a tab opened" ($tab.Count -eq 1)
    if ($tab.Count -eq 1) {
        $tm = "T4146-$label-TAB-OLD"
        # argv-audit: a fixed ASCII marker (T4146-<label>-TAB-OLD) typed as text, then submitted
        & $Exe +send-keys --target=$($tab[0].name) "echo $tm" Enter 2>&1 | Out-Null
        [void](Wait-PaneText $tab[0].name "*$tm*")
        $seen[[string]$tab[0].session_id] = 'closed'
        $closedSids += [string]$tab[0].session_id
        Assert "[$label] ctrl+w on the tab injected" (Send-Chord $target 'ctrl' 'W')
        $answer = Resolve-CloseConfirm
        "    [$label] tab close confirmation answered: '$answer'"
        $t0 = @(Wait-WindowLeaves $target $pre.Count | ForEach-Object { $_ })
        Assert "[$label] the tab closed" ($t0.Count -eq $pre.Count)
        Assert "[$label] ctrl+t injected again" (Send-Chord $target 'ctrl' 'T')
        $t2 = @(Wait-WindowLeaves $target ($pre.Count + 1) | ForEach-Object { $_ })
        $tab2 = @(Get-NewLeaf $t0 $t2)
        Assert "[$label] a tab reopened" ($tab2.Count -eq 1)
        if ($tab2.Count -eq 1) {
            [void](Wait-PaneText $tab2[0].name '*>*')
            Start-Sleep -Seconds 2   # settle: the absence check below needs the new tab's whole startup to have landed - a fixed span by design
            $sid = [string]$tab2[0].session_id
            "    [$label] reopened tab $($tab2[0].name) session $sid"
            Assert "[$label] reopened tab is NOT a closed pane's session" ($sid -ne '' -and -not $seen.ContainsKey($sid))
            Assert "[$label] reopened tab shows none of the closed tab's output" (-not ((Read-Pane $tab2[0].name) -like "*$tm*"))
        }
    }
    $script:lastClosed = @($closedSids)
}

# The agent's own session list, through a `+sessions` call on the app.
function Get-AgentSessionIds([string]$extra) {
    $out = Join-Path $tmp "sessions.txt"
    cmd /c "`"$Exe`" +sessions --json $extra > `"$out`" 2>&1" | Out-Null
    $raw = Get-Content $out -Raw
    @([regex]::Matches([string]$raw, '[0-9a-f]{32}') | ForEach-Object { $_.Value })
}

Stop-DebugGhoztty
Start-TestForegroundWatch
$td = New-TestDesktop -Interactive:$Interactive

try {
    "== 0: start the GUI (session persistence ON - the default) and a loopback agent"
    $env:GHOSTTY_AGENT_LOCK = Join-Path $tmp 'agent.lock'
    $agent = Start-OnTestDesktop -Exe $AgentExe -Arguments @('--listen', "127.0.0.1:$Port", '--headless')
    # persistence: on (default) - the agent-backed local pane is the subject.
    $app = Start-OnTestDesktop -Exe $Exe
    Start-Sleep -Seconds 3   # settle: the app and the loopback agent finish starting before the first check
    Assert "GUI is running" (-not ($app.Process -and $app.Process.HasExited))
    $win0 = Wait-TestWindow -ProcessId $app.Pid -Class 'GhozttyWindow'
    Assert "GUI window is up" ($win0 -ne [IntPtr]::Zero)
    Assert "agent is running" (-not ($agent.Process -and $agent.Process.HasExited))

    "== A: LOCAL window (local agent) - close, then reopen"
    cmd /c "`"$Exe`" +new-window --target=locw > `"$tmp\open-loc.txt`" 2>&1" | Out-Null
    Assert "local window opened" ($LASTEXITCODE -eq 0)
    Invoke-ReopenCycle 'locw' 'loc'
    $locClosed = @($script:lastClosed)

    "== B: REMOTE window (loopback agent) - close, then reopen"
    cmd /c "`"$Exe`" +new-remote-window --host=127.0.0.1 --port=$Port --name=remw > `"$tmp\open-rem.txt`" 2>&1" | Out-Null
    Assert "remote window opened" ($LASTEXITCODE -eq 0)
    Invoke-ReopenCycle 'remw' 'rem'

    "== C: once the undo window has run out, the closed sessions are gone from the agent"
    Start-Sleep -Seconds 8   # settle: the close-undo window (undo-timeout, 5 s) must run out - a fixed span by design
    # `+sessions` dials the LOCAL agent only; the remote half of this oracle
    # is the per-pane session check above (a closed session handed back would
    # show there as a repeated id).
    $locLive = @(Get-AgentSessionIds '')
    "    local agent sessions now: $($locLive -join ', ')"
    Assert "local agent listed its sessions (control)" ($locLive.Count -gt 0)
    $locLeft = @($locClosed | Where-Object { $_ -and $locLive -contains $_ })
    Assert "no closed local pane's session is still alive on the local agent" ($locLeft.Count -eq 0)

    "== cleanup"
    & $Exe +close --target=remw 2>&1 | Out-Null
    & $Exe +close --target=locw 2>&1 | Out-Null
    Start-Sleep -Seconds 1   # settle: the closes land before the reset kills the app
    Complete-TestBody
} finally {
    Remove-TestDesktop
    Stop-DebugGhoztty
    Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue
}

$fgSeen = @(Stop-TestForegroundWatch)
"foreground pids seen on the interactive desktop: $($fgSeen -join ' ')"
if (-not $Interactive -and $env:GHOZTTY_TEST_INTERACTIVE -ne '1') {
    $launched = @(Get-TestLaunchedPids)
    Assert "the foreground watcher actually sampled (negative control)" ($fgSeen.Count -gt 0)
    $leaked = @($launched | Where-Object { $fgSeen -contains $_ })
    Assert "no test-desktop app ever became foreground on the interactive desktop" ($leaked.Count -eq 0)
}

if ($script:failures -eq 0) {
    # A clean green run stamps the covered files (T783/T1768); red stays due.
    $gdRepo = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $gdRepo 'scripts\guard-due.ps1') `
        update -Guard pane-reopen-fresh-session -Repo $gdRepo 2>&1 | ForEach-Object { "  $_" }
}
Write-TestVerdict -Label 'T4146 PANE REOPEN' -Pass $script:passes -Fail $script:failures
