# T2892 acceptance: a launch whose forward goes UNANSWERED takes the endpoint
# over once its owner is gone, instead of exiting behind it.
#
# The live case (2026-11-10): the installed release crashed, Windows relaunched
# it (T2839), and the relaunch found the pipe still held by the crashed process
# - alive under Windows Error Reporting while the dump was written. It
# forwarded its window into a process that would never answer, logged
# forward-failed and exited. No terminal for 42 minutes.
#
# A FAKE OWNER stands in for the dying instance: a separate process that
# creates the endpoint's pipe instances and never reads or answers on them,
# exactly what a suspended / dying server looks like from the client side (a
# connect succeeds, the reply never comes).
#
#   O1. DYING owner (holds the pipe a few seconds, then exits): the launch stays
#       alive, logs that the forward went unanswered and NAMES the owner's pid
#       (read off the pipe itself), then takes the endpoint over once the owner
#       is gone - its own window exists and `+list` is answered by it.
#   O2. HUNG owner (never exits), with the wait shortened by the debug seam
#       GHOZTTY_ORPHAN_WAIT_MS: the launch gives up and exits, logging that the
#       endpoint never came free, and the exit ledger says forward-unanswered.
#   O3. HEALTHY owner (a real app): a second launch forwards and exits exactly
#       as before - ledger reason=forwarded, and no takeover was attempted.
#
# T4372 - the launch is never silent. O1/O2 above run with
# GHOZTTY_HUNG_PROMPT=wait (the T2892 path, which unattended relaunches keep);
# the arms below run the default, which ASKS, and with the 30 s default IPC
# bound so the timing claim is the real one:
#   O4. HUNG owner: a "Ghoztty is not responding" prompt is on screen within a
#       few seconds of the launch (not after 30 + 30 + 120 s), names the owner's
#       pid, and Cancel ends the launch (ledger hung-owner-cancelled) with the
#       owner untouched.
#   O5. HUNG owner that is NOT Ghoztty (powershell.exe holding the pipe): End is
#       refused - the owner survives, the launch says why ("is not Ghoztty") and
#       exits with ledger hung-owner-refused.
#   O6. HUNG owner whose image IS ghoztty.exe (a renamed copy of powershell):
#       End ends it and the launch becomes the app - its own window, and +list
#       answered by it.
#   O7. DYING owner: the prompt goes away by itself when the owner exits, and
#       the launch becomes the app without anybody answering it.
#
# -NegativeControl runs O1 with a zero wait, which is the pre-fix behavior
# (give up at once), and O4 in `wait` mode (the pre-T4372 silence): both must
# then score red, proving the arms can fail.
#
# House rules (T218): background desktop only, never the user's foreground,
# path-exact process handling (only this repo's zig-out ghoztty), private pipe
# suffix and LOCALAPPDATA, session persistence off (no agent needed).
#
#   powershell -NoProfile -File test\win32\orphan-endpoint.ps1
param(
    [string]$Exe,
    [switch]$NegativeControl,
    [switch]$Interactive
)
$ErrorActionPreference = 'Continue'
$repo = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
if (-not $Exe) { $Exe = Join-Path $repo 'zig-out\bin\ghoztty.exe' }

# Isolate the IPC endpoint before any CLI call.
$suffix = "-t2892o$PID"
$env:GHOZTTY_PIPE_SUFFIX = $suffix
$pipeName = "ghoztty$suffix-$env:USERNAME"

. (Join-Path $PSScriptRoot 'lib\TestDesktop.ps1')
. (Join-Path $PSScriptRoot 'lib\CleanSlate.ps1')
. (Join-Path $PSScriptRoot 'lib\TestScore.ps1')

$script:pass = 0
$script:fail = 0
function Assert([bool]$cond, [string]$label) {
    if ($cond) { $script:pass++; Write-Host "PASS  $label" }
    else { $script:fail++; Write-Host "FAIL  $label" -ForegroundColor Red }
}

$root = Join-Path $env:TEMP "ghoztty-orphan-endpoint-$PID"
New-Item -ItemType Directory -Force $root | Out-Null
$savedLocalAppData = $env:LOCALAPPDATA
$savedTimeout = $env:GHOZTTY_IPC_TIMEOUT_MS
$savedWait = $env:GHOZTTY_ORPHAN_WAIT_MS
$savedPrompt = $env:GHOZTTY_HANDOFF_PROMPT
$savedHung = $env:GHOZTTY_HUNG_PROMPT
$psExe = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'

function Stop-TestProcs { [void](Stop-RepoGhoztty -Exe $Exe -SettleMs 700) }

function Out-Text($f) { if (Test-Path $f) { Get-Content $f -Raw } else { '' } }

function Wait-PidGone([int]$procId, [int]$timeoutSec = 20) {
    $deadline = (Get-Date).AddSeconds($timeoutSec)
    while ((Get-Date) -lt $deadline) {
        if ($null -eq (Get-Process -Id $procId -ErrorAction SilentlyContinue)) { return $true }
        Start-Sleep -Milliseconds 250
    }
    return $false
}

function Wait-LogLine([string]$file, [string]$pattern, [int]$timeoutSec = 10) {
    $deadline = (Get-Date).AddSeconds($timeoutSec)
    while ((Get-Date) -lt $deadline) {
        $hit = Select-String -LiteralPath $file -Pattern $pattern -ErrorAction SilentlyContinue | Select-Object -Last 1
        if ($hit) { return $hit.Line }
        Start-Sleep -Milliseconds 250
    }
    return $null
}

function Ledger-Reason([int]$procId) {
    $f = Join-Path $env:LOCALAPPDATA 'ghoztty\exit-log-debug.txt'
    $hit = Select-String -LiteralPath $f -Pattern "pid=$procId event=exit reason=(\S+)" -ErrorAction SilentlyContinue | Select-Object -Last 1
    if ($hit) { return $hit.Matches[0].Groups[1].Value }
    return ''
}

# The fake owner: creates eight instances of the endpoint pipe and never reads,
# writes or disconnects. HoldMs < 0 holds until killed.
$ownerScript = Join-Path $root 'fake-owner.ps1'
@'
param([string]$Name, [int]$HoldMs, [string]$Ready)
$servers = @()
for ($i = 0; $i -lt 8; $i++) {
    $servers += New-Object System.IO.Pipes.NamedPipeServerStream($Name,
        [System.IO.Pipes.PipeDirection]::InOut, 8,
        [System.IO.Pipes.PipeTransmissionMode]::Byte,
        [System.IO.Pipes.PipeOptions]::Asynchronous)
}
Set-Content -LiteralPath $Ready -Value $PID -Encoding ascii
if ($HoldMs -lt 0) { while ($true) { Start-Sleep -Seconds 1 } }
Start-Sleep -Milliseconds $HoldMs
'@ | Set-Content -LiteralPath $ownerScript -Encoding ascii

function Start-FakeOwner([int]$holdMs, [string]$tag) {
    $ready = Join-Path $root "owner-$tag.ready"
    Remove-Item -LiteralPath $ready -ErrorAction SilentlyContinue
    $o = Start-OnTestDesktop -Exe $psExe -Arguments @('-NoProfile', '-ExecutionPolicy', 'Bypass',
        '-File', $ownerScript, '-Name', $pipeName, '-HoldMs', "$holdMs", '-Ready', $ready) `
        -StdErr (Join-Path $root "owner-$tag.err.txt")
    $deadline = (Get-Date).AddSeconds(15)
    while ((Get-Date) -lt $deadline -and -not (Test-Path $ready)) { Start-Sleep -Milliseconds 100 }
    if (-not (Test-Path $ready)) { throw "fake owner $tag never created the pipe" }
    return [int]$o.Pid
}

# A fake owner whose IMAGE is ghoztty.exe (T4372 O6): the end path only ever
# touches a Ghoztty app image, so the only way to drive it against a fake is to
# give the fake that name. A copy of powershell.exe runs fine from anywhere.
function Start-FakeGhozttyOwner([string]$tag) {
    $dir = Join-Path $root "fake-$tag"
    New-Item -ItemType Directory -Force $dir | Out-Null
    $img = Join-Path $dir 'ghoztty.exe'
    Copy-Item -LiteralPath $psExe -Destination $img -Force
    $ready = Join-Path $root "owner-$tag.ready"
    Remove-Item -LiteralPath $ready -ErrorAction SilentlyContinue
    # Started THROUGH a stock powershell parent: the harness refuses to launch
    # any ghoztty.exe that is not an isolated debug build (BuildMode.ps1), and
    # this one is not a Ghoztty at all. The child inherits the test desktop.
    # The ready file carries the CHILD's pid (the owner script writes $PID).
    $cmd = "& '$img' -NoProfile -ExecutionPolicy Bypass -File '$ownerScript' -Name '$pipeName' -HoldMs -1 -Ready '$ready'"
    [void](Start-OnTestDesktop -Exe $psExe -Arguments @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-Command', $cmd) `
        -StdErr (Join-Path $root "owner-$tag.err.txt"))
    $deadline = (Get-Date).AddSeconds(15)
    while ((Get-Date) -lt $deadline -and -not (Test-Path $ready)) { Start-Sleep -Milliseconds 100 }
    if (-not (Test-Path $ready)) { throw "fake ghoztty owner $tag never created the pipe" }
    $childPid = [int]((Get-Content -LiteralPath $ready -Raw).Trim())
    $path = (Get-CimInstance Win32_Process -Filter "ProcessId=$childPid" -ErrorAction SilentlyContinue).ExecutablePath
    if ($path -ne $img) { throw "fake ghoztty owner $tag is not running from $img (got '$path')" }
    return $childPid
}

# The "not responding" prompt (a GhozttyConfirmDialog) and what it says.
function Wait-HungPrompt([int]$procId, [int]$timeoutMs) {
    return (Wait-TestWindow -ProcessId $procId -Class 'GhozttyConfirmDialog' -TimeoutMs $timeoutMs)
}
function Get-DialogText([IntPtr]$dlg) {
    $parts = @(Get-TestChildWindows -Window $dlg -Class '*' | ForEach-Object { Get-TestControlText -Control ([IntPtr]$_.Hwnd) })
    return (($parts | Where-Object { $_ }) -join ' | ')
}
function Click-DialogButton([IntPtr]$dlg, [string]$label) {
    $btn = @(Get-TestChildWindows -Window $dlg -Class 'Button') |
        Where-Object { (Get-TestControlText -Control ([IntPtr]$_.Hwnd)) -eq $label } | Select-Object -First 1
    if (-not $btn) { return $false }
    Send-TestControlClick -Control ([IntPtr]$btn.Hwnd) | Out-Null
    return $true
}

function Launch-App([string]$tag) {
    $err = Join-Path $root "app-$tag.err.txt"
    $a = Start-OnTestDesktop -Exe $Exe -Arguments @('--session-persistence=false', "--title=t2892$tag") -StdErr $err
    return @{ Pid = [int]$a.Pid; Err = $err }
}

Stop-TestProcs
Start-TestForegroundWatch
$td = New-TestDesktop -Interactive:$Interactive
$ownerPids = New-Object System.Collections.ArrayList

try {
    $env:LOCALAPPDATA = $root
    # A frozen owner holds a connection for the whole exchange timeout; keep
    # each one short so the arms measure the takeover, not the 30s default.
    $env:GHOZTTY_IPC_TIMEOUT_MS = '1500'
    Remove-Item Env:\GHOZTTY_HANDOFF_PROMPT -ErrorAction SilentlyContinue
    # O1/O2 measure the T2892 silent wait, which unattended relaunches keep.
    $env:GHOZTTY_HUNG_PROMPT = 'wait'

    # ---- O1: a dying owner -------------------------------------------------
    Write-Host '== O1: owner holds the pipe without answering, then exits'
    if ($NegativeControl) { $env:GHOZTTY_ORPHAN_WAIT_MS = '0' } else { Remove-Item Env:\GHOZTTY_ORPHAN_WAIT_MS -ErrorAction SilentlyContinue }
    $owner = Start-FakeOwner 6000 'o1'
    [void]$ownerPids.Add($owner)
    $a = Launch-App 'o1'
    $line = Wait-LogLine $a.Err 'forward unanswered: the endpoint.s owner' 15
    Assert ($null -ne $line) 'O1 the launch logged that its forward went unanswered'
    Assert ($line -match "pid=$owner\b") "O1 the log names the pipe's real owner (pid=$owner), read off the pipe"
    Assert (Wait-PidGone $owner 20) 'O1 (setup) the fake owner exited'
    $took = Wait-LogLine $a.Err 'endpoint came free; this launch is now the app' 15
    Assert ($null -ne $took) 'O1 the launch took the endpoint over once the owner was gone'
    Assert ($null -ne (Get-Process -Id $a.Pid -ErrorAction SilentlyContinue)) 'O1 the launch is still running (it did not exit behind the owner)'
    $win = Wait-TestWindow -ProcessId $a.Pid -TimeoutMs 15000
    Assert ($null -ne $win -and [int64]$win -ne 0) 'O1 the launch has a window of its own'
    $list = (& $Exe +list --json 2>$null | Out-String)
    Assert ($list -match 't2892o1') 'O1 +list on the endpoint is answered by the launch (its window is listed)'
    Stop-TestProcs

    # ---- O2: a hung owner --------------------------------------------------
    Write-Host '== O2: owner holds the pipe without answering and never exits'
    $env:GHOZTTY_ORPHAN_WAIT_MS = '3000'
    $owner2 = Start-FakeOwner -1 'o2'
    [void]$ownerPids.Add($owner2)
    $b = Launch-App 'o2'
    Assert (Wait-PidGone $b.Pid 30) 'O2 the launch gave up and exited (a hung owner is not waited on forever)'
    Assert ($null -ne (Wait-LogLine $b.Err 'endpoint never came free' 5)) 'O2 the give-up was logged'
    Assert ((Ledger-Reason $b.Pid) -eq 'forward-unanswered') "O2 the exit ledger says forward-unanswered (got '$(Ledger-Reason $b.Pid)')"
    Stop-Process -Id $owner2 -Force -ErrorAction SilentlyContinue
    [void](Wait-PidGone $owner2 10)
    Remove-Item Env:\GHOZTTY_ORPHAN_WAIT_MS -ErrorAction SilentlyContinue

    # ---- O3: a healthy owner -----------------------------------------------
    Write-Host '== O3: a real app owns the endpoint; a second launch forwards as before'
    $env:GHOZTTY_IPC_TIMEOUT_MS = '15000'
    $env:GHOZTTY_HANDOFF_PROMPT = 'join'
    $first = Launch-App 'o3a'
    $deadline = (Get-Date).AddSeconds(30); $up = $false
    while ((Get-Date) -lt $deadline) {
        if ((& $Exe +list --json 2>$null | Out-String) -match 't2892o3a') { $up = $true; break }
        Start-Sleep -Milliseconds 500
    }
    Assert $up 'O3 (setup) the first app is up and answering'
    $second = Launch-App 'o3b'
    Assert (Wait-PidGone $second.Pid 30) 'O3 the second launch exited after forwarding'
    Assert ((Ledger-Reason $second.Pid) -eq 'forwarded') "O3 the exit ledger says forwarded (got '$(Ledger-Reason $second.Pid)')"
    Assert (-not ((Out-Text $second.Err) -match 'forward unanswered')) 'O3 no takeover was attempted against a healthy owner'
    Assert ($null -ne (Get-Process -Id $first.Pid -ErrorAction SilentlyContinue)) 'O3 the first app is untouched'
    Stop-TestProcs

    # ---- T4372: the launch is never silent ---------------------------------
    # The real bound (30 s per exchange), so "within a few seconds" is measured
    # against the wait a user actually got.
    Remove-Item Env:\GHOZTTY_IPC_TIMEOUT_MS -ErrorAction SilentlyContinue
    Remove-Item Env:\GHOZTTY_HANDOFF_PROMPT -ErrorAction SilentlyContinue
    Remove-Item Env:\GHOZTTY_ORPHAN_WAIT_MS -ErrorAction SilentlyContinue
    if ($NegativeControl) { $env:GHOZTTY_HUNG_PROMPT = 'wait' } else { Remove-Item Env:\GHOZTTY_HUNG_PROMPT -ErrorAction SilentlyContinue }

    Write-Host '== O4: hung owner - the launch says so within seconds; Cancel leaves it alone'
    $owner4 = Start-FakeOwner -1 'o4'
    [void]$ownerPids.Add($owner4)
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $c = Launch-App 'o4'
    $dlg = Wait-HungPrompt $c.Pid 10000
    $sw.Stop()
    $shown = ($dlg -ne [IntPtr]::Zero -and $null -ne $dlg)
    Assert $shown "O4 a prompt is on screen within 10 s of the launch (took $([int]$sw.ElapsedMilliseconds) ms; the pre-fix launch showed nothing for 3 min)"
    if ($shown) {
        $title = Get-TestWindowText -Window $dlg
        $text = Get-DialogText $dlg
        Assert ($title -eq 'Ghoztty is not responding') "O4 the prompt says Ghoztty is not responding (title '$title')"
        Assert ($text -match "process $owner4\b") "O4 the prompt names the stuck process (pid $owner4) - got: $text"
        Assert ($text -match 'End It and Start Fresh') 'O4 the prompt offers to end it and start fresh'
        Assert (Click-DialogButton $dlg 'Cancel') 'O4 (setup) Cancel was clicked'
        Assert (Wait-PidGone $c.Pid 15) 'O4 Cancel ends the launch'
        Assert ((Ledger-Reason $c.Pid) -eq 'hung-owner-cancelled') "O4 the exit ledger says hung-owner-cancelled (got '$(Ledger-Reason $c.Pid)')"
    }
    Assert ($null -ne (Get-Process -Id $owner4 -ErrorAction SilentlyContinue)) 'O4 the stuck owner was left alone'

    Write-Host '== O5: End is refused when the process holding the pipe is not Ghoztty'
    $d = Launch-App 'o5'
    $dlg = Wait-HungPrompt $d.Pid 10000
    if ($dlg -ne [IntPtr]::Zero -and $null -ne $dlg) {
        Assert (Click-DialogButton $dlg 'End It and Start Fresh') 'O5 (setup) End was clicked'
        $deadline = (Get-Date).AddSeconds(10); $notice = [IntPtr]::Zero
        while ((Get-Date) -lt $deadline) {
            $w = Get-TestWindow -ProcessId $d.Pid -Class 'GhozttyConfirmDialog'
            if ($w -and $w -ne [IntPtr]::Zero -and $w -ne $dlg -and (Get-TestWindowText -Window $w) -eq 'Ghoztty could not start') { $notice = $w; break }
            Start-Sleep -Milliseconds 200
        }
        Assert ($notice -ne [IntPtr]::Zero) 'O5 the launch says it could not start'
        if ($notice -ne [IntPtr]::Zero) {
            $nt = Get-DialogText $notice
            Assert ($nt -match 'is not Ghoztty') "O5 ...and why: the holder is not Ghoztty - got: $nt"
            [void](Click-DialogButton $notice 'OK')
        }
        Assert (Wait-PidGone $d.Pid 15) 'O5 the launch exits after the notice'
        Assert ((Ledger-Reason $d.Pid) -eq 'hung-owner-refused') "O5 the exit ledger says hung-owner-refused (got '$(Ledger-Reason $d.Pid)')"
    } else {
        Assert $false 'O5 (setup) the prompt appeared'
    }
    Assert ($null -ne (Get-Process -Id $owner4 -ErrorAction SilentlyContinue)) 'O5 the non-Ghoztty holder survived the End'
    Stop-Process -Id $owner4 -Force -ErrorAction SilentlyContinue
    [void](Wait-PidGone $owner4 10)

    Write-Host '== O6: End ends a stuck Ghoztty and the launch becomes the app'
    $owner6 = Start-FakeGhozttyOwner 'o6'
    [void]$ownerPids.Add($owner6)
    $e = Launch-App 'o6'
    $dlg = Wait-HungPrompt $e.Pid 10000
    if ($dlg -ne [IntPtr]::Zero -and $null -ne $dlg) {
        Assert (Click-DialogButton $dlg 'End It and Start Fresh') 'O6 (setup) End was clicked'
        Assert (Wait-PidGone $owner6 15) 'O6 the stuck Ghoztty was ended'
        Assert ($null -ne (Wait-LogLine $e.Err 'this launch is now the app' 15)) 'O6 the launch took the endpoint over'
        $win = Wait-TestWindow -ProcessId $e.Pid -TimeoutMs 15000
        Assert ($null -ne $win -and [int64]$win -ne 0) 'O6 the launch has a window of its own'
        $list = (& $Exe +list --json 2>$null | Out-String)
        Assert ($list -match 't2892o6') 'O6 +list on the endpoint is answered by the launch'
    } else {
        Assert $false 'O6 (setup) the prompt appeared'
    }
    Stop-TestProcs

    Write-Host '== O7: the prompt goes away by itself when the owner exits'
    $owner7 = Start-FakeOwner 9000 'o7'
    [void]$ownerPids.Add($owner7)
    $f = Launch-App 'o7'
    $dlg = Wait-HungPrompt $f.Pid 10000
    Assert ($dlg -ne [IntPtr]::Zero -and $null -ne $dlg) 'O7 the prompt appeared while the owner held on'
    Assert (Wait-PidGone $owner7 20) 'O7 (setup) the owner exited'
    $win = Wait-TestWindow -ProcessId $f.Pid -TimeoutMs 15000
    Assert ($null -ne $win -and [int64]$win -ne 0) 'O7 the launch became the app with nobody answering the prompt'
    $left = Get-TestWindow -ProcessId $f.Pid -Class 'GhozttyConfirmDialog'
    Assert (-not $left -or $left -eq [IntPtr]::Zero) 'O7 the prompt is gone'
} catch {
    $script:fail++
    Write-Host "FAIL  script terminated: $($_.Exception.Message)" -ForegroundColor Red
    Write-Host "      at $($_.InvocationInfo.ScriptLineNumber): $($_.InvocationInfo.Line.Trim())"
} finally {
    foreach ($o in $ownerPids) { Stop-Process -Id $o -Force -ErrorAction SilentlyContinue }
    Remove-TestDesktop
    Stop-TestProcs
    $env:LOCALAPPDATA = $savedLocalAppData
    if ($null -ne $savedTimeout) { $env:GHOZTTY_IPC_TIMEOUT_MS = $savedTimeout } else { Remove-Item Env:\GHOZTTY_IPC_TIMEOUT_MS -ErrorAction SilentlyContinue }
    if ($null -ne $savedWait) { $env:GHOZTTY_ORPHAN_WAIT_MS = $savedWait } else { Remove-Item Env:\GHOZTTY_ORPHAN_WAIT_MS -ErrorAction SilentlyContinue }
    if ($null -ne $savedPrompt) { $env:GHOZTTY_HANDOFF_PROMPT = $savedPrompt } else { Remove-Item Env:\GHOZTTY_HANDOFF_PROMPT -ErrorAction SilentlyContinue }
    if ($null -ne $savedHung) { $env:GHOZTTY_HUNG_PROMPT = $savedHung } else { Remove-Item Env:\GHOZTTY_HUNG_PROMPT -ErrorAction SilentlyContinue }
}

$fgSeen = @(Stop-TestForegroundWatch)
Write-Host "foreground pids seen on the interactive desktop: $($fgSeen -join ' ')"
if (-not $Interactive -and $env:GHOZTTY_TEST_INTERACTIVE -ne '1') {
    $launched = @(Get-TestLaunchedPids)
    Assert ($fgSeen.Count -gt 0) 'the foreground watcher actually sampled (negative control)'
    $leaked = @($launched | Where-Object { $fgSeen -contains $_ })
    Assert ($leaked.Count -eq 0) 'no process of this run ever became foreground on the interactive desktop'
}

Complete-TestBody

Write-Host ''
if ($NegativeControl) {
    Write-Host "NEGATIVE CONTROL: O1 ran with a zero wait (the pre-fix give-up) and O4 in wait mode (the pre-T4372 silence); both must score red."
    Write-TestVerdict -Pass $script:pass -Fail $script:fail -Label 'ORPHAN ENDPOINT (negative control)'
    exit
}
if ($script:fail -eq 0) {
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $repo 'scripts\guard-due.ps1') `
        update -Guard orphan-endpoint -Repo $repo 2>&1 | ForEach-Object { "  $_" }
}
Write-TestVerdict -Pass $script:pass -Fail $script:fail -Label 'ORPHAN ENDPOINT'
