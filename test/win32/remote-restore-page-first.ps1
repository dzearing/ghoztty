# T4671 acceptance: a window brought back from ANOTHER machine belongs to that
# machine even when its first pane is a page.
#
# In the user's terms: restore everything from another computer, then lose this
# computer's own background process. Only the panes whose shells live here may
# say "Session helper unreachable"; the ones from the other machine keep working.
#
# WHAT WENT WRONG
#
# A new window read "which agent am I on?" off its first pane's overrides. A
# page has none, so a restored remote window that starts with one recorded THIS
# box's agent before its own transport was installed. A local outage then
# counted its panes as frozen and put the give-up notice on them.
#
# THE FIXTURE: two agent lineages on one box.
#
#   far app   -> far agent: window-1 (terminal) + `farview` (page | terminal)
#   far app goes away; lib\PipeBridge + lib\FakeRelay offer its agent as a device
#   near app  -> near agent, run from a COPY of the exe under this run's folder:
#                window-1 (terminal) + `nearview` (page | terminal), then
#                relaunched, so its windows are restored ones too
#   Restore All on the device row brings the two far windows into the near app
#
#   A  all four terminals are on their own sessions: two near, two far
#   B  the near agent's exe is taken away and the agent ended, so nothing can
#      replace it; the app runs its retries out and gives up. Both near
#      terminals say so (the controls that the outage is real), neither far one
#      does, and the app counts two frozen panes, not three
#   C  during that outage the far window that starts with a page still answers
#      input, and a split opened in it lands on the far agent and answers too
#
# GHOZTTY_TEST_AGENT_RETRY_MS (Debug builds only) shortens the 89 s of retry
# delays; the number of retries is the shipped one.
#
# Hermetic: a per-run LOCALAPPDATA, IPC endpoint and both lineages; only this
# run's own processes are ever stopped. Everything is on the test desktop.
#
#   powershell -NoProfile -File test\win32\remote-restore-page-first.ps1
param(
    [string]$ExePath,
    [switch]$KeepState
)

# T351: dot-sourced first - it drops an inherited $GHOZTTY_IPC_SOCKET.
. (Join-Path $PSScriptRoot 'lib\CleanSlate.ps1')
. (Join-Path $PSScriptRoot 'lib\TestDesktop.ps1')
. (Join-Path $PSScriptRoot 'lib\TestScore.ps1')
. (Join-Path $PSScriptRoot 'lib\PaneLiveness.ps1')
. (Join-Path $PSScriptRoot 'lib\BuildMode.ps1')
. (Join-Path $PSScriptRoot 'lib\FreePort.ps1')
. (Join-Path $PSScriptRoot 'lib\FakeRelay.ps1')
. (Join-Path $PSScriptRoot 'lib\PipeBridge.ps1')
$ErrorActionPreference = 'Continue'

$repo = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
$exe = Join-Path $repo 'zig-out\bin\ghoztty.exe'
if ($ExePath) { $exe = $ExePath }
$agentExe = Join-Path (Split-Path $exe -Parent) 'ghoztty-agent.exe'

$script:passes = 0
$script:failures = 0
function Assert([string]$name, [bool]$cond) {
    if ($cond) { Write-Host "  PASS $name"; $script:passes++ }
    else { Write-Host "  FAIL $name" -ForegroundColor Red; $script:failures++ }
}
function Say($m) { Write-Host $m }

foreach ($f in @($exe, $agentExe)) {
    if (-not (Test-Path $f)) {
        Write-TestAssertedNothing -Label 'REMOTE-RESTORE-PAGE-FIRST' -Reason "not found: $f (build with: zig build -Dapp-runtime=win32 -Doptimize=Debug)"
    }
}
Assert-GhozttyIsolatedBuild -Exe $exe | Out-Null
Assert-GhozttyIsolatedAgent -Exe $agentExe | Out-Null

$retryVar = 'GHOZTTY_TEST_AGENT_RETRY_MS'
$relayVars = @('GHOSTTY_RELAY_BASE', 'GHOSTTY_RELAY_TOKEN', 'GHOSTTY_ACCOUNT_STORE')
$saved = @{}
foreach ($n in @('LOCALAPPDATA', 'GHOSTTY_LOCAL_AGENT_BIN', 'GHOZTTY_PIPE_SUFFIX', 'GHOZTTY_AGENT_INSTANCE', $retryVar) + $relayVars) {
    $saved[$n] = [Environment]::GetEnvironmentVariable($n, 'Process')
}
function Set-Env([string]$name, $value) { [Environment]::SetEnvironmentVariable($name, $value, 'Process') }

$near = Set-GhozttyTestAgentLineage -Tag 'rpnear' -Quiet
$far = New-GhozttyAgentLineageName -Tag 'rpfar'
[void](Register-AgentRunKeyTeardown -Instance $far)
$env:GHOZTTY_PIPE_SUFFIX = "-rpfirst$PID"
$root = Join-Path $env:TEMP "ghoztty-remote-page-$PID"
$nearBin = Join-Path $root 'nearbin'
$nearAgent = Join-Path $nearBin 'ghoztty-agent.exe'
$dev = 'dev-far'
$notice = 'Session helper unreachable'

# Processes running out of this run's own folder: the near agent and its shell
# holders, which the repo-path kill cannot see.
function Stop-NearAgent {
    # cleanslate-exempt: an agent copy in this run's own temp folder; the shared
    # kill refuses any path outside the repo, and this one matches that folder only.
    foreach ($p in @(Get-CimInstance Win32_Process -Filter "Name LIKE 'ghoztty-agent%'" |
            Where-Object { $_.ExecutablePath -and $_.ExecutablePath.StartsWith($nearBin, 'OrdinalIgnoreCase') })) {
        Stop-Process -Id $p.ProcessId -Force -ErrorAction SilentlyContinue
    }
}
function Stop-App($app) {
    Stop-Process -Id $app.Pid -Force -ErrorAction SilentlyContinue
    Wait-Process -Id $app.Pid -Timeout 10 -ErrorAction SilentlyContinue
}
# Quoted, not cast: an EMPTY file reads as nothing at all, which [string] leaves null.
function Out-Text([string]$f) { if (Test-Path $f) { return "$(Get-Content $f -Raw)" } return '' }
function Wait-Until([scriptblock]$test, [int]$timeoutSec) {
    $deadline = (Get-Date).AddSeconds($timeoutSec)
    do {
        if (& $test) { return $true }
        Start-Sleep -Milliseconds 250
    } while ((Get-Date) -lt $deadline)
    return $false
}
function Invoke-Cli([string[]]$argv, [int]$timeoutSec = 30) {
    $r = Invoke-OnTestDesktop -Exe $exe -Arguments $argv -TimeoutSec $timeoutSec
    if ($r.TimedOut -or $r.ExitCode -ne 0) { return '' }
    return [string]$r.Output
}
# Every terminal on screen: {window, id, sid, banner}. A page has no session.
function Get-Terms {
    $out = New-Object System.Collections.ArrayList
    try { $doc = (Invoke-Cli @('+list', '--json')) | ConvertFrom-Json } catch { return , @() }
    if ($null -ne $doc.data) { $doc = $doc.data }
    $walk = {
        param($node, $window)
        if ($null -eq $node) { return }
        if ($node.type -eq 'split') { & $walk $node.left $window; & $walk $node.right $window; return }
        if ($node.type -eq 'leaf' -and $node.terminal -and $node.terminal.session_id) {
            $t = $node.terminal
            [void]$out.Add([pscustomobject]@{
                window = $window; id = [string]$t.id; sid = [string]$t.session_id; banner = [string]$t.banner })
        }
    }
    foreach ($w in @($doc.windows)) { foreach ($t in @($w.tabs)) { & $walk $t.splits ([string]$w.target) } }
    return , @($out.ToArray())
}
function Show-Terms($terms) {
    return (@($terms | ForEach-Object {
                "$($_.window)/$($_.sid.Substring(0, [Math]::Min(8, $_.sid.Length)))$(if ($_.banner.Contains($notice)) { '/NOTICE' })" }) -join ' ')
}
function Get-Sids($terms) { return , @($terms | ForEach-Object { $_.sid }) }

# The saved layout names both sessions of the lineage in force.
function Wait-Saved($terms) {
    $file = Get-GhozttySessionLayoutPath -Root $root
    return (Wait-Until {
            $text = Out-Text $file
            @($terms | Where-Object { -not $text.Contains($_.sid) }).Count -eq 0
        } 20)
}
# window-1 (terminal) and `$view` (page | terminal). Returns the two terminals.
function New-Layout([string]$view) {
    [void](Invoke-Cli @('+new-window', "--target=$view", "--view=$page"))
    [void](Invoke-Cli @('+split', "--target=$view", '--direction=right'))
    $script:terms = @()
    [void](Wait-Until { $script:terms = Get-Terms; $script:terms.Count -ge 2 } 25)
    return , $script:terms
}

Start-TestForegroundWatch
$td = New-TestDesktop
$bridge = $null
$relay = $null
try {
    New-Item -ItemType Directory -Force $nearBin | Out-Null
    Copy-Item $agentExe $nearAgent
    $page = Join-Path $root 'page.md'
    [IO.File]::WriteAllText($page, "# T4671`n")
    Set-Env 'LOCALAPPDATA' $root
    # A retry every 300 ms instead of 2-30 s; only the near app's outage uses it.
    Set-Env $retryVar '300'

    Say '== the far machine: a terminal window, and one that starts with a page'
    Set-Env 'GHOZTTY_AGENT_INSTANCE' $far
    Set-Env 'GHOSTTY_LOCAL_AGENT_BIN' $agentExe
    New-Item -ItemType Directory -Force (Get-GhozttyAgentStateDir -Root $root) | Out-Null
    # persistence: on (default) - the far agent must hold this app's layouts.
    $farApp = Start-OnTestDesktop -Exe $exe -StdErr (Join-Path $root 'far.log')
    [void](Wait-TestWindow -ProcessId $farApp.Pid -Class 'GhozttyWindow')
    $farTerms = New-Layout 'farview'
    $farSids = Get-Sids $farTerms
    $store = Join-Path (Get-GhozttyAgentStateDir -Root $root) 'layouts.json'
    $held = Wait-Until { $t = Out-Text $store; @($farSids | Where-Object { -not $t.Contains($_) }).Count -eq 0 } 25
    Assert "S1 the far agent holds both windows' layouts ($(Show-Terms $farTerms))" ($farTerms.Count -eq 2 -and $held)
    Stop-App $farApp

    $bridgePort = Resolve-TestPort -Name 'bridge' -Port 0
    $relayPort = Resolve-TestPort -Name 'relay' -Port 0
    $relayLog = Join-Path $root 'relay.log'
    $bridge = Start-PipeBridge -Port $bridgePort -PipeName (Get-LocalAgentPipeName -Instance $far) -LogPath (Join-Path $root 'bridge.log')
    $relay = Start-FakeRelay -Port $relayPort -AgentPort $bridgePort -LogPath $relayLog `
        -DevicesJson ('{"devices":[{"id":"' + $dev + '","name":"Far","hostname":"far.local","online":true}]}')

    Say '== this machine: the same two shapes, restored by a relaunch'
    Set-Env 'GHOZTTY_AGENT_INSTANCE' $near
    Set-Env 'GHOSTTY_LOCAL_AGENT_BIN' $nearAgent
    New-Item -ItemType Directory -Force (Get-GhozttyAgentStateDir -Root $root) | Out-Null
    # persistence: on (default) - its windows are the ones the relaunch restores.
    $first = Start-OnTestDesktop -Exe $exe -StdErr (Join-Path $root 'near-first.log')
    [void](Wait-TestWindow -ProcessId $first.Pid -Class 'GhozttyWindow')
    $nearTerms = New-Layout 'nearview'
    $nearSids = Get-Sids $nearTerms
    $savedOk = Wait-Saved $nearTerms
    Stop-App $first
    Set-Env 'GHOSTTY_RELAY_BASE' "http://127.0.0.1:$relayPort"
    Set-Env 'GHOSTTY_RELAY_TOKEN' 'faketoken-t4671'
    Set-Env 'GHOSTTY_ACCOUNT_STORE' (Join-Path $root 'account.dat')
    $log = Join-Path $root 'near.log'
    # persistence: on (default) - restoring the first launch's windows is the point.
    try { $app = Start-OnTestDesktop -Exe $exe -StdErr $log }
    finally { foreach ($n in $relayVars) { Set-Env $n $saved[$n] } }
    $script:now = @()
    $back = Wait-Until { $script:now = Get-Terms; $s = Get-Sids $script:now
        @($nearSids | Where-Object { $s -notcontains $_ }).Count -eq 0 } 30
    Assert "S2 both local windows came back on their sessions ($(Show-Terms $script:now))" ($nearTerms.Count -eq 2 -and $savedOk -and $back)

    Say '== Restore All on the far machine''s row'
    $top = [IntPtr](Wait-TestWindow -ProcessId $app.Pid -Class 'GhozttyWindow')
    $surface = Get-TestChildWindow -Window $top -Class 'GhozttyTerminal'
    $chooser = [IntPtr]::Zero
    foreach ($try in 1..3) {
        if (Send-TestKeys -Window $top -Target $surface -Modifiers ctrl, shift -Key N) {
            $chooser = Wait-TestWindow -ProcessId $app.Pid -Class 'GhozttyMachineChooser' -TimeoutMs 4000
            if ($chooser -ne [IntPtr]::Zero) { break }
        }
    }
    if ($chooser -eq [IntPtr]::Zero) { throw 'setup: the machine chooser did not open' }
    [void](Wait-Until { (Out-Text $log) -match 'chooser roster: (loaded|fetch failed) .*target=local' } 10)
    Send-TestControlKey -Control $chooser -Key Down | Out-Null
    $listed = Wait-Until { (Out-Text $log) -match "chooser roster: loaded \d+ session.*device=$dev" } 15
    $script:btn = [IntPtr]::Zero
    [void](Wait-Until { $script:btn = ConvertTo-TestHwnd (Get-ChooserRestoreAllButton -Chooser $chooser)
            $script:btn -ne [IntPtr]::Zero -and (Test-TestWindowVisible -Window $script:btn) } 8)
    $filter = Get-TestChildWindow -Window $chooser -Class 'Edit'
    $focused = Focus-ChooserControl -Chooser $chooser -From $filter -To $script:btn -Quiet
    Send-TestKeys -Window $chooser -Target $script:btn -Key Return | Out-Null
    $rebuilt = Wait-Until { (Out-Text $log) -match 'restore all: rebuilt 2 window' } 30
    Assert 'S3 the far machine''s two windows were rebuilt through the relay' ($listed -and $focused -and $rebuilt -and
        (Out-Text $relayLog) -match "CONNECT device=$dev")

    $all = @($nearSids + $farSids)
    $ok = Wait-Until { $script:now = Get-Terms; $s = Get-Sids $script:now
        $s.Count -eq 4 -and @($all | Where-Object { $s -notcontains $_ }).Count -eq 0 } 20
    Assert "A1 four terminals, each on its own machine's session ($(Show-Terms $script:now))" $ok
    # The far terminal that shares its window with a page: farview's.
    $farSide = @($farTerms | Where-Object { $_.window -eq 'farview' } | ForEach-Object { $_.sid })
    $farPage = @($script:now | Where-Object { $farSide -contains $_.sid }) | Select-Object -First 1
    if ($null -eq $farPage) { throw 'setup: the far window that starts with a page is not on screen' }

    Say '== this machine''s agent goes away for good'
    # Renamed BEFORE it ends: the app replaces a dead agent within a second.
    Move-Item $nearAgent "$nearAgent.gone"
    # cleanslate-exempt: ending this one agent IS the outage under test; it runs
    # from this run's own temp folder, which the shared kill refuses.
    $managers = @(Get-CimInstance Win32_Process -Filter "Name LIKE 'ghoztty-agent%'" |
        Where-Object { $_.ExecutablePath -and $_.ExecutablePath.StartsWith($nearBin, 'OrdinalIgnoreCase') -and
            $_.CommandLine -notlike '*--pty-host*' -and
            (Test-GhozttyAgentLineageOwned -CommandLine $_.CommandLine -Instance $near) })
    foreach ($m in $managers) { Stop-Process -Id $m.ProcessId -Force -ErrorAction SilentlyContinue }
    $gaveUp = Wait-Until { (Out-Text $log) -match 'GAVE UP after \d+ retries' } 60
    Assert "B1 the app ran its retries out and gave up on the local agent ($($managers.Count) ended)" ($managers.Count -eq 1 -and $gaveUp)

    $script:now = Get-Terms
    $told = @($script:now | Where-Object { $_.banner.Contains($notice) } | ForEach-Object { $_.sid })
    Assert "B2 both local terminals say so, the page-first window's included ($(Show-Terms $script:now))" (
        @($nearSids | Where-Object { $told -contains $_ }).Count -eq 2)
    Assert 'B3 neither terminal from the other machine does' (
        @($script:now | Where-Object { $farSids -contains $_.sid }).Count -eq 2 -and
        @($farSids | Where-Object { $told -contains $_ }).Count -eq 0)
    $count = if ((Out-Text $log) -match '(\d+) pane\(s\) are frozen') { [int]$Matches[1] } else { -1 }
    Assert "B4 the app counted two frozen panes ($count)" ($count -eq 2)

    Assert 'C1 the far window that starts with a page still answers input' (
        Test-PaneLive -Exe $exe -Target $farPage.id -Tmp $root -Tag 'FAR')
    [void](Invoke-Cli @('+split', "--pane=$($farPage.id)", '--name=farnew', '--direction=down'))
    $script:fresh = $null
    [void](Wait-Until { $script:fresh = @((Get-Terms) | Where-Object { $all -notcontains $_.sid }) | Select-Object -First 1
            $null -ne $script:fresh } 20)
    Set-Env 'GHOZTTY_AGENT_INSTANCE' $far
    try { $farRoster = Invoke-Cli @('+sessions', '--json') } finally { Set-Env 'GHOZTTY_AGENT_INSTANCE' $near }
    Assert 'C2 a split opened there during the outage is a session of the far agent' (
        $null -ne $script:fresh -and $script:fresh.window -eq $farPage.window -and $farRoster.Contains($script:fresh.sid))
    Assert 'C3 and it answers input' (Test-PaneLive -Exe $exe -Target 'farnew' -Tmp $root -Tag 'NEW')

    Complete-TestBody
} finally {
    if ($bridge) { Stop-PipeBridge $bridge }
    if ($relay) { Stop-FakeRelay $relay }
    foreach ($l in @($far, $near)) {
        Set-Env 'GHOZTTY_AGENT_INSTANCE' $l
        [void](Stop-RepoGhoztty -Exe $exe -ScopeToLineage -SettleMs 300 -TimeoutMs 15000)
    }
    Stop-NearAgent
    if ($td) { Remove-TestDesktop | Out-Null }
    foreach ($n in $saved.Keys) { Set-Env $n $saved[$n] }
    if ($KeepState) { Say "  state kept: $root" }
    else { Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue }
}

# --- stamp (T783): only a full run of the tree's own build may write it -------
if ($script:failures -eq 0 -and -not $ExePath) {
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $repo 'scripts\guard-due.ps1') `
        update -Guard remote-restore-page-first -Repo $repo 2>&1 | ForEach-Object { "  $_" }
}

Write-TestVerdict -Label 'REMOTE-RESTORE-PAGE-FIRST' -Pass $script:passes -Fail $script:failures
