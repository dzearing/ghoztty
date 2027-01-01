# T4670 acceptance: the session process is replaced WHILE a launch is bringing
# the saved windows back, and no window goes missing and no shell is lost.
#
# In the user's terms: open Ghoztty at the moment its background process is being
# updated (or has just died), ask it for one more window, and every saved window
# still comes back with its own running shell.
#
# WHAT WENT WRONG
#
# The launch restore picks its link to the local agent and reads the list of
# sessions ONCE, then answers queued requests (`gui_pump`) before it builds each
# window. A `+new-window` answered there can find the agent dead and replace it
# on the spot, and the restore went on with the old link and the old list: the
# first window was refused (`StaleLocalAgentConnection`) and left for the next
# launch, and one that starts with a page put its terminal on the dead link.
#
# HOW THE SWAP IS FORCED
#
# GHOZTTY_RESTORE_YIELD_STALL_MS (Debug builds only) holds the launch still just
# before its first yield. Inside that gap this script ends the agent MANAGER -
# the shells live in their own holder processes and survive it - and queues one
# `+new-window`. What the restore does next is the thing under test.
#
#   T. The front window starts with a terminal. Every saved session comes back
#      on the successor with its id and its shell pid, after one fresh roster.
#   V. The same, with a front window that starts with a PAGE beside a terminal.
#   H. Control: the same stall and the same request with the agent left alone.
#      Nothing is asked twice.
#   M. No successor can start. Nothing is opened in place of the saved windows
#      and nothing is dropped; when an agent turns up, the SAME app brings them
#      back once each, shells intact.
#   O. A second app instance is showing the saved windows. After the swap its
#      sessions briefly look unheld, and they must stay with it.
#
# Hermetic: a per-run LOCALAPPDATA, IPC endpoint and agent lineage; only this
# run's own processes are ever stopped. Everything is on the test desktop.
#
#   powershell -NoProfile -File test\win32\restore-agent-swap.ps1 [-Case T,V]
param(
    [string]$ExePath,
    [string[]]$Case = @('T', 'V', 'H', 'M', 'O'),
    [switch]$KeepState
)

# T351: dot-sourced first - it drops an inherited $GHOZTTY_IPC_SOCKET.
. (Join-Path $PSScriptRoot 'lib\CleanSlate.ps1')
. (Join-Path $PSScriptRoot 'lib\TestDesktop.ps1')
. (Join-Path $PSScriptRoot 'lib\TestScore.ps1')
. (Join-Path $PSScriptRoot 'lib\PaneLiveness.ps1')
. (Join-Path $PSScriptRoot 'lib\BuildMode.ps1')
$ErrorActionPreference = 'Continue'

$repo = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
$exe = Join-Path $repo 'zig-out\bin\ghoztty.exe'
if ($ExePath) { $exe = $ExePath }
$agentExe = Join-Path (Split-Path $exe -Parent) 'ghoztty-agent.exe'
$Case = @($Case | ForEach-Object { $_ -split ',' } | ForEach-Object { $_.Trim().ToUpper() } | Where-Object { $_ })

$script:passes = 0
$script:failures = 0
function Assert([string]$name, [bool]$cond) {
    if ($cond) { Write-Host "  PASS $name"; $script:passes++ }
    else { Write-Host "  FAIL $name" -ForegroundColor Red; $script:failures++ }
}
function Say($m) { Write-Host $m }

foreach ($f in @($exe, $agentExe)) {
    if (-not (Test-Path $f)) {
        Write-TestAssertedNothing -Label 'RESTORE-AGENT-SWAP' -Reason "not found: $f (build with: zig build -Dapp-runtime=win32 -Doptimize=Debug)"
    }
}
Assert-GhozttyIsolatedBuild -Exe $exe | Out-Null
Assert-GhozttyIsolatedAgent -Exe $agentExe | Out-Null

$stallMs = 5000
$stallVar = 'GHOZTTY_RESTORE_YIELD_STALL_MS'
$marker = 'TEST SEAM holding'
$freshRoster = 'the local agent was replaced mid-restore'

$saved = @{}
foreach ($n in @('LOCALAPPDATA', 'GHOSTTY_LOCAL_AGENT_BIN', 'GHOZTTY_PIPE_SUFFIX', 'GHOZTTY_AGENT_INSTANCE', $stallVar)) {
    $saved[$n] = [Environment]::GetEnvironmentVariable($n, 'Process')
}
function Set-Env([string]$name, $value) { [Environment]::SetEnvironmentVariable($name, $value, 'Process') }

$lineage = Set-GhozttyTestAgentLineage -Tag 'rswap' -Quiet
$pipe = "-rswap$PID"
$env:GHOZTTY_PIPE_SUFFIX = $pipe
$root = Join-Path $env:TEMP "ghoztty-restore-swap-$PID"

function Stop-All { [void](Stop-RepoGhoztty -Exe $exe -ScopeToLineage -SettleMs 500 -TimeoutMs 15000) }
function Test-Alive([int]$procId) {
    return ($procId -gt 0) -and ($null -ne (Get-Process -Id $procId -ErrorAction SilentlyContinue))
}
function Stop-One([int]$procId) {
    Stop-Process -Id $procId -Force -ErrorAction SilentlyContinue
    Wait-Process -Id $procId -Timeout 10 -ErrorAction SilentlyContinue
}
# Quoted, not cast: an EMPTY file reads as nothing at all, which [string] leaves null.
function Out-Text([string]$f) { if (Test-Path $f) { return "$(Get-Content $f -Raw)" } return '' }
function Count-Of([string]$text, [string]$what) { return ([regex]::Matches($text, [regex]::Escape($what))).Count }

# This run's agent MANAGER (never a `--pty-host` holder, never another lineage's).
function Get-Managers {
    return , @(Get-CimInstance Win32_Process -Filter "Name='ghoztty-agent.exe'" |
        Where-Object { $_.ExecutablePath -eq $agentExe -and $_.CommandLine -notlike '*--pty-host*' -and
            (Test-GhozttyAgentLineageOwned -CommandLine $_.CommandLine -Instance $lineage) })
}

function Invoke-Cli([string[]]$argv, [int]$timeoutSec = 20) {
    $r = Invoke-OnTestDesktop -Exe $exe -Arguments $argv -TimeoutSec $timeoutSec
    if ($r.TimedOut -or $r.ExitCode -ne 0) { return '' }
    return [string]$r.Output
}
# Every pane on screen: {window, name, pid, sid}. `sid` is '' for a page.
function Get-Panes {
    $out = New-Object System.Collections.ArrayList
    try { $doc = (Invoke-Cli @('+list', '--json')) | ConvertFrom-Json } catch { return , @() }
    $walk = {
        param($node, $window)
        if ($null -eq $node) { return }
        if ($node -is [System.Array]) { foreach ($n in $node) { & $walk $n $window }; return }
        if ($node -isnot [System.Management.Automation.PSCustomObject]) { return }
        $names = $node.PSObject.Properties.Name
        if ($names -contains 'target' -and $node.target) { $window = [string]$node.target }
        if ($names -contains 'session_id') {
            [void]$out.Add([pscustomobject]@{
                window = $window; name = [string]$node.name; pid = [int]$node.pid; sid = [string]$node.session_id })
        }
        foreach ($p in $node.PSObject.Properties) {
            if ($p.Value -is [System.Array] -or $p.Value -is [System.Management.Automation.PSCustomObject]) {
                & $walk $p.Value $window
            }
        }
    }
    & $walk $doc ''
    return , @($out.ToArray())
}
function Show-Panes($panes) {
    return (@($panes | ForEach-Object { "$($_.window)/$($_.pid)/$(if ($_.sid) { $_.sid.Substring(0, [Math]::Min(8, $_.sid.Length)) } else { '-' })" }) -join ' ')
}
# The panes of `$want` that are on screen with the same session AND shell pid.
function Get-Kept($want, $panes) {
    return , @($want | Where-Object {
            $w = $_
            @($panes | Where-Object { $_.window -eq $w.window -and $_.sid -eq $w.sid -and $_.pid -eq $w.pid }).Count -eq 1
        })
}
function Wait-Kept($want, [int]$timeoutSec) {
    $deadline = (Get-Date).AddSeconds($timeoutSec)
    do {
        $panes = Get-Panes
        if ((Get-Kept $want $panes).Count -eq $want.Count) { break }
        Start-Sleep -Milliseconds 400
    } while ((Get-Date) -lt $deadline)
    return , $panes
}
function Wait-Log([string]$log, [string]$text, [int]$timeoutSec) {
    $deadline = (Get-Date).AddSeconds($timeoutSec)
    while ((Get-Date) -lt $deadline) {
        if ((Out-Text $log).Contains($text)) { return $true }
        Start-Sleep -Milliseconds 100
    }
    return $false
}
# Retried with a fresh token: a probe typed while panes are being swapped after
# an agent change is typed into a surface about to go (agent-handoff.ps1).
function Test-PaneAnswers([string]$target, [string]$tag) {
    for ($i = 1; $i -le 3; $i++) {
        if (Test-PaneLive -Exe $exe -Target $target -Tmp $script:tmp -Tag "$tag$i" -TimeoutSec 12) { return $true }
    }
    return $false
}

Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class GhozttySwapNative {
    [DllImport("ntdll.dll")] static extern int NtSuspendProcess(IntPtr h);
    [DllImport("ntdll.dll")] static extern int NtResumeProcess(IntPtr h);
    [DllImport("kernel32.dll")] static extern IntPtr OpenProcess(int access, bool inherit, int pid);
    [DllImport("kernel32.dll")] static extern bool CloseHandle(IntPtr h);
    public static int SetSuspended(int pid, bool suspended) {
        IntPtr h = OpenProcess(0x0800, false, pid);
        if (h == IntPtr.Zero) return -1;
        int rc = suspended ? NtSuspendProcess(h) : NtResumeProcess(h);
        CloseHandle(h);
        return rc;
    }
}
'@

function Start-App([string]$log) {
    # persistence: on (default) - every second launch restores the first one's
    # sessions; each case has a LOCALAPPDATA of its own.
    return (Start-OnTestDesktop -Exe $exe -StdErr $log)
}

# Record a layout: window-1 (terminal), `swapterm` (terminal) and, when asked,
# `swapview` (a page with a terminal beside it). `$front` is focused last, so it
# is the window the restore builds first. Returns the terminal panes to keep.
function New-Layout([string]$name, [string]$front, [switch]$WithPage) {
    Stop-All
    $script:tmp = Join-Path $root $name
    New-Item -ItemType Directory -Force $script:tmp | Out-Null
    Set-Env 'LOCALAPPDATA' $script:tmp
    Set-Env 'GHOSTTY_LOCAL_AGENT_BIN' $agentExe
    Set-Env $stallVar $null
    New-Item -ItemType Directory -Force (Get-GhozttyAgentStateDir -Root $script:tmp) | Out-Null

    $app = Start-App (Join-Path $script:tmp 'first.log')
    [void](Wait-TestWindow -ProcessId $app.Pid -Class 'GhozttyWindow')
    [void](Invoke-Cli @('+new-window', '--target=swapterm') 30)
    $names = @('window-1', 'swapterm')
    if ($WithPage) {
        $page = Join-Path $script:tmp 'page.md'
        [IO.File]::WriteAllText($page, "# T4670`n")
        [void](Invoke-Cli @('+new-window', '--target=swapview', "--view=$page") 30)
        [void](Invoke-Cli @('+split', '--target=swapview', '--name=swapside', '--direction=right') 30)
        $names += 'swapview'
    }
    # Focus is what orders the restore; naming a live window focuses it.
    [void](Invoke-Cli @('+new-window', "--target=$front", '--focus') 30)

    $deadline = (Get-Date).AddSeconds(30)
    do {
        $terms = @((Get-Panes) | Where-Object { $_.sid -and $_.pid -gt 0 })
        if ($terms.Count -ge $names.Count) { break }
        Start-Sleep -Milliseconds 400
    } while ((Get-Date) -lt $deadline)
    # The manifest is written on a debounce: wait for every session to be in it
    # and for the front mark to sit on the window this case needs in front.
    $file = Get-GhozttySessionLayoutPath -Root $script:tmp
    $recorded = $false
    while (-not $recorded -and (Get-Date) -lt $deadline) {
        Start-Sleep -Milliseconds 300
        $text = Out-Text $file
        try { $doc = $text | ConvertFrom-Json } catch { continue }
        $lead = @(@($doc.windows) | Where-Object { $_.frontmost -eq $true } | ForEach-Object { [string]$_.ipc_name })
        $recorded = @($terms | Where-Object { -not $text.Contains($_.sid) }).Count -eq 0 -and $lead -contains $front
    }
    $script:managerPid = 0
    $m = Get-Managers
    if ($m.Count -eq 1) { $script:managerPid = [int]$m[0].ProcessId; $script:managerCmd = [string]$m[0].CommandLine }
    Assert "${name}1 the layout is saved with '$front' in front ($(Show-Panes $terms))" (
        $terms.Count -eq $names.Count -and $recorded -and $script:managerPid -gt 0)
    return [pscustomobject]@{ App = $app; Terms = $terms; Names = $names }
}

# `-Freeze` also holds that other process still from the same moment on.
# Relaunch into the stall, and inside it end the manager (`-Swap`) and queue one
# `+new-window`. Returns the log path once the request was answered.
function Start-IntoSwap([string]$name, [switch]$Swap, [int]$Freeze = 0) {
    $log = Join-Path $script:tmp 'relaunch.log'
    Set-Env $stallVar "$stallMs"
    try { $app = Start-App $log } finally { Set-Env $stallVar $null }
    $held = Wait-Log $log $marker 40
    if ($Freeze) { [void][GhozttySwapNative]::SetSuspended($Freeze, $true) }
    if ($Swap) { Stop-One $script:managerPid }
    $still = -not ((Out-Text $log) -match 'session-restore: (restored|window )')
    $gone = -not (Test-Alive $script:managerPid)
    $answered = (Invoke-OnTestDesktop -Exe $exe -Arguments @('+new-window', '--target=swapprobe') -TimeoutSec 60)
    Assert "${name}2 the request landed inside the launch, with the agent $(if ($Swap) { 'gone' } else { 'untouched' })" (
        $held -and $still -and ($gone -eq [bool]$Swap) -and -not $answered.TimedOut -and $answered.ExitCode -eq 0)
    return [pscustomobject]@{ App = $app; Log = $log }
}

# One window per saved name, and every terminal on its own session and shell.
function Assert-AllBack([string]$name, $layout, $panes) {
    $kept = Get-Kept $layout.Terms $panes
    Assert "${name}3 every saved shell is back with its id and pid ($($kept.Count) of $($layout.Terms.Count); on screen: $(Show-Panes $panes))" (
        $layout.Terms.Count -ge 2 -and $kept.Count -eq $layout.Terms.Count -and
        @($layout.Terms | Where-Object { -not (Test-Alive $_.pid) }).Count -eq 0)
    $sids = @($panes | Where-Object { $_.sid } | ForEach-Object { $_.sid })
    $extra = @($panes | Where-Object { $_.sid -and $_.window -ne 'swapprobe' -and @($layout.Terms | ForEach-Object { $_.sid }) -notcontains $_.sid })
    Assert "${name}4 no window or shell came back twice ($($extra.Count) extra pane(s))" (
        $extra.Count -eq 0 -and $sids.Count -eq @($sids | Sort-Object -Unique).Count)
}

function Assert-Answers([string]$name, $layout) {
    $mute = @($layout.Terms | Where-Object { -not (Test-PaneAnswers $(if ($_.window -eq 'swapview') { 'swapside' } else { $_.window }) $name) } |
        ForEach-Object { $_.window })
    Assert "${name}5 every one of them answers fresh input (silent: $($mute -join ', '))" ($mute.Count -eq 0)
}

Start-TestForegroundWatch
$td = New-TestDesktop
try {
    New-Item -ItemType Directory -Force $root | Out-Null

    if ($Case -contains 'T') {
        Say '== T: the agent is replaced before the first window; it starts with a terminal'
        $l = New-Layout 'T' 'swapterm'
        Stop-One $l.App.Pid
        $r = Start-IntoSwap 'T' -Swap
        Assert-AllBack 'T' $l (Wait-Kept $l.Terms 40)
        Assert-Answers 'T' $l
        $text = Out-Text $r.Log
        $ask = $text.IndexOf($freshRoster)
        $first = $text.IndexOf('session-restore: pane ')
        Assert "T6 one fresh roster, read before the first saved pane was placed ($(Count-Of $text $freshRoster))" (
            (Count-Of $text $freshRoster) -eq 1 -and $ask -ge 0 -and $first -gt $ask)
    }

    if ($Case -contains 'V') {
        Say '== V: the same, and the first window starts with a page'
        $l = New-Layout 'V' 'swapview' -WithPage
        Stop-One $l.App.Pid
        $r = Start-IntoSwap 'V' -Swap
        Assert-AllBack 'V' $l (Wait-Kept $l.Terms 40)
        Assert-Answers 'V' $l
    }

    if ($Case -contains 'H') {
        Say '== H: control - the same stall and request, the agent left alone'
        $l = New-Layout 'H' 'swapterm'
        Stop-One $l.App.Pid
        $r = Start-IntoSwap 'H'
        Assert-AllBack 'H' $l (Wait-Kept $l.Terms 40)
        Assert 'H6 the sessions were not asked about a second time' ((Count-Of (Out-Text $r.Log) $freshRoster) -eq 0)
    }

    if ($Case -contains 'M') {
        Say '== M: no successor can start, until one turns up later'
        $l = New-Layout 'M' 'swapterm'
        $cmd = $script:managerCmd
        Stop-One $l.App.Pid
        Set-Env 'GHOSTTY_LOCAL_AGENT_BIN' (Join-Path $root 'no-such-agent.exe')
        $r = Start-IntoSwap 'M' -Swap
        [void](Wait-Log $r.Log 'still need the local agent' 30)
        $panes = Get-Panes
        $early = @($panes | Where-Object { $l.Names -contains $_.window -and $_.window -ne 'window-1' })
        $manifest = Out-Text (Get-GhozttySessionLayoutPath -Root $script:tmp)
        $lost = @($l.Terms | Where-Object { -not $manifest.Contains($_.sid) })
        Assert "M3a nothing was opened in place of the saved windows, and all are still on file ($($early.Count) early, $($lost.Count) lost)" (
            $early.Count -eq 0 -and $lost.Count -eq 0)
        $tokens = @([regex]::Matches($cmd, '"([^"]*)"') | ForEach-Object { $_.Groups[1].Value })
        $late = Start-Process -FilePath $agentExe -PassThru -WindowStyle Hidden -ArgumentList $tokens[1..($tokens.Count - 1)] `
            -RedirectStandardOutput (Join-Path $script:tmp 'late.out') -RedirectStandardError (Join-Path $script:tmp 'late.err')
        $null = $late.Handle
        Assert-AllBack 'M' $l (Wait-Kept $l.Terms 60)
        Assert-Answers 'M' $l
        Assert 'M6 the same app brought them back' (Test-Alive $r.App.Pid)
    }

    if ($Case -contains 'O') {
        Say '== O: another running instance is showing the saved windows'
        $l = New-Layout 'O' 'swapterm'
        $env:GHOZTTY_PIPE_SUFFIX = "$pipe-b"
        try {
            # Frozen, so it cannot win the race back to its own sessions: the
            # second instance then always asks while they look free.
            $r = Start-IntoSwap 'O' -Swap -Freeze $l.App.Pid
            [void](Wait-Log $r.Log 'is open in another running instance' 30)
            # settle: nothing may happen here - a moment in which the second instance could still take a shell
            Start-Sleep -Seconds 2
            $there = Get-Panes
        } finally {
            $env:GHOZTTY_PIPE_SUFFIX = $pipe
            [void][GhozttySwapNative]::SetSuspended($l.App.Pid, $false)
        }
        $theirs = @($l.Terms | ForEach-Object { $_.sid })
        $taken = @($there | Where-Object { $_.sid -and $theirs -contains $_.sid })
        Assert "O3a the second instance took none of them (it shows: $(Show-Panes $there))" ($taken.Count -eq 0 -and $there.Count -ge 1)
        Assert 'O3b it knew they were in use' ((Out-Text $r.Log).Contains('is open in another running instance'))
        Assert-AllBack 'O' $l (Wait-Kept $l.Terms 40)
        Assert-Answers 'O' $l
    }

    Complete-TestBody
} finally {
    Stop-All
    if ($td) { Remove-TestDesktop | Out-Null }
    foreach ($n in $saved.Keys) { Set-Env $n $saved[$n] }
    if ($KeepState) { Say "  state kept: $root" }
    else { Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue }
}

# --- stamp (T783): only a full run of the tree's own build may write it -------
if ($script:failures -eq 0 -and $Case.Count -eq 5 -and -not $ExePath) {
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $repo 'scripts\guard-due.ps1') `
        update -Guard restore-agent-swap -Repo $repo 2>&1 | ForEach-Object { "  $_" }
}

Write-TestVerdict -Label 'RESTORE-AGENT-SWAP' -Pass $script:passes -Fail $script:failures
