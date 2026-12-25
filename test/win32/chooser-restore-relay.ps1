# @parallel-unsafe - its relaunch restore probes the far session with a 5 s
# timeout and missed its 20 s window beside another GUI script on a loaded box
# (T3390 sweep, 2026-12-25), while passing alone.
#
# T3390 acceptance: the machine chooser's contextual Restore. When the record
# of relay windows left open at quit (T3352, `relay_manifest.zig`) still holds a
# window for a machine - because the launch restore could not reach it - the
# chooser's primary button on that machine reads "Restore" instead of
# "New Window", and pressing it re-attaches exactly that machine's recorded
# windows. Mac: `MachineChooserView.swift` restorableCount(for:) /
# primaryButtonTitle / activate, `AppDelegate` `.restoreRemote`.
#
# THE FIXTURE. A real remote agent behind lib\FakeRelay.ps1. App A opens a relay
# window with `+new-remote-window --name=X`, the record gains its session id,
# and app A goes away without closing it (the shape of a quit). App B launches
# while the relay refuses every connect (`-TripFile`), so its launch restore
# cannot dial and KEEPS the entry - the "machine was offline at launch" case
# this button exists for. The trip is then lifted.
#
# WHAT IS ASSERTED
#   A  the record holds X with a session id, and app B's launch restore kept it
#      (dial failed) rather than reopening or dropping it
#   B  the chooser's primary button reads "New Window" on the Local row and
#      "Restore" on the relay machine's row (read with WM_GETTEXT)
#   C  pressing it re-attaches the recorded session under the name X, exactly
#      one window, and dismisses the chooser
#   D  reopened, the same machine's button reads "New Window" again: the window
#      it would restore is open now, so there is nothing left to offer
#
# NEGATIVE CONTROL: -NegativeControl asserts the device row reads "New Window"
# in B, which is the pre-T3390 behaviour, and MUST fail.
#
#   powershell -NoProfile -File test\win32\chooser-restore-relay.ps1
#
# Only touches ghoztty processes running from this repo's zig-out.
param(
    [string]$Exe = 'D:\git\ghoztty\zig-out\bin\ghoztty.exe',
    [int]$AgentPort = 0,
    [int]$RelayPort = 0,
    [switch]$NegativeControl
)

. (Join-Path $PSScriptRoot 'lib\CleanSlate.ps1')
. (Join-Path $PSScriptRoot 'lib\FreePort.ps1')
$AgentPort = Resolve-TestPort -Name 'agent' -Port $AgentPort
$RelayPort = Resolve-TestPort -Name 'relay' -Port $RelayPort

$ErrorActionPreference = 'Continue'
$repo = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
if (-not (Test-Path $Exe)) { $Exe = Join-Path $repo 'zig-out\bin\ghoztty.exe' }
$agentExe = Join-Path (Split-Path $Exe -Parent) 'ghoztty-agent.exe'

$env:GHOZTTY_PIPE_SUFFIX = "-t3390$PID"

. (Join-Path $PSScriptRoot 'lib\TestDesktop.ps1')
. (Join-Path $PSScriptRoot 'lib\FakeRelay.ps1')
. (Join-Path $PSScriptRoot 'lib\ChooserControls.ps1')
. (Join-Path $PSScriptRoot 'lib\TestScore.ps1')
. (Join-Path $PSScriptRoot 'lib\BuildMode.ps1')
. (Join-Path $PSScriptRoot 'lib\AgentLineage.ps1')

$script:pass = 0
$script:fail = 0
$script:skipped = 0
function Assert($cond, $name) {
    if ($cond) { Write-Host "  PASS $name"; $script:pass++ }
    else { Write-Host "  FAIL $name" -ForegroundColor Red; $script:fail++ }
}

function Count-LogLines($path, $pattern) {
    if (-not (Test-Path $path)) { return 0 }
    return @(Select-String -Path $path -Pattern $pattern -ErrorAction SilentlyContinue).Count
}

function Wait-LogCount($path, $pattern, $want, $timeoutMs) {
    $waited = 0
    while ($waited -lt $timeoutMs) {
        if ((Count-LogLines $path $pattern) -ge $want) { return $true }
        Start-Sleep -Milliseconds 200
        $waited += 200
    }
    return $false
}

function Get-Record {
    if (-not (Test-Path $recordFile)) { return @() }
    try {
        $j = Get-Content -Raw $recordFile | ConvertFrom-Json
    } catch { return @() }
    return @($j.windows | ForEach-Object { $_ })
}

function Wait-Record([scriptblock]$cond, [int]$timeoutMs) {
    $waited = 0
    while ($waited -lt $timeoutMs) {
        $r = Get-Record
        if (& $cond $r) { return $r }
        Start-Sleep -Milliseconds 200
        $waited += 200
    }
    return Get-Record
}

function Invoke-Cli([string]$argLine, [string]$outName) {
    $out = Join-Path $tmp "$outName.txt"
    cmd /c "`"$Exe`" $argLine > `"$out`" 2>&1"
    $script:lastOut = (Get-Content -Raw $out -ErrorAction SilentlyContinue)
    return $LASTEXITCODE
}

function Start-App([string]$log) {
    $env:GHOSTTY_RELAY_BASE = "http://127.0.0.1:$RelayPort"
    $env:GHOSTTY_RELAY_TOKEN = $TOKEN
    $env:GHOSTTY_ACCOUNT_STORE = (Join-Path $tmp 'account.dat')
    $a = Start-OnTestDesktop -Exe $Exe `
        -Arguments @('--window-width=100', '--window-height=30', '--session-persistence=false') `
        -StdErr $log
    foreach ($k in 'GHOSTTY_RELAY_BASE', 'GHOSTTY_RELAY_TOKEN', 'GHOSTTY_ACCOUNT_STORE') {
        Remove-Item "env:$k" -ErrorAction SilentlyContinue
    }
    return $a
}

function Open-Chooser($top, $surface, $appPid) {
    foreach ($try in 1..3) {
        if (Send-TestKeys -Window $top -Target $surface -Modifiers ctrl, shift -Key N) {
            $c = Wait-TestWindow -ProcessId $appPid -Class 'GhozttyMachineChooser' -TimeoutMs 4000
            if ($c -ne [IntPtr]::Zero) { return $c }
        }
    }
    return [IntPtr]::Zero
}

# The primary button's caption, read with WM_GETTEXT (never GetWindowTextW,
# which reads a cross-process cache the app never updates).
function Get-PrimaryText($chooser) {
    $b = Get-ChooserPrimaryButton -Chooser $chooser
    if ($null -eq $b) { return $null }
    return Get-TestControlText -Control ([IntPtr]$b.Hwnd)
}

# Wait for the caption to settle on $want (the detail pane re-captions on the
# selection change, and the device row's directory fetch may land a beat later).
function Wait-PrimaryText($chooser, $want, $timeoutMs) {
    $waited = 0
    $t = Get-PrimaryText $chooser
    while ($waited -lt $timeoutMs -and $t -ne $want) {
        Start-Sleep -Milliseconds 200
        $waited += 200
        $t = Get-PrimaryText $chooser
    }
    return $t
}

# Move the machine list onto the relay device's row (the Local row is first).
function Select-DeviceRow($chooser) {
    $list = Get-ChooserList -Chooser $chooser
    $waited = 0
    while ($waited -lt 10000) {
        $n = if ($list) { [int](Invoke-TestMessage -Window ([IntPtr]$list.Hwnd) -Message 0x018B) } else { 0 } # LB_GETCOUNT
        if ($n -ge 2) { break }
        Start-Sleep -Milliseconds 250
        $waited += 250
    }
    # Wait for the selection itself to land on row 1 (LB_GETCURSEL), so a
    # caption read after this is the device row's and never the Local row's.
    Send-TestControlKey -Control $chooser -Key Down | Out-Null
    $waited = 0
    while ($list -and $waited -lt 5000 -and
        [int](Invoke-TestMessage -Window ([IntPtr]$list.Hwnd) -Message 0x0188) -ne 1) {
        Start-Sleep -Milliseconds 200
        $waited += 200
    }
}

$TOKEN = 'faketoken-t3390'
$DEV = 'dev-t3390'
$NAME = 'ChooserRestore'
$devicesJson = '{"devices":[{"id":"' + $DEV + '","name":"T3390Remote","online":true}]}'

$errlog1 = Join-Path $env:TEMP "ghoztty-t3390-stderr1-$PID.log"
$errlog2 = Join-Path $env:TEMP "ghoztty-t3390-stderr2-$PID.log"
$relaylog = Join-Path $env:TEMP "ghoztty-t3390-relay-$PID.log"
$agentlog = Join-Path $env:TEMP "ghoztty-t3390-agent-$PID.log"
$tmp = Join-Path $env:TEMP "ghoztty-t3390-$PID"
New-Item -ItemType Directory -Force $tmp | Out-Null
$tripFile = Join-Path $tmp 'relay-down'
$savedLineage = Get-GhozttyAgentLineage
$lineage = Set-GhozttyTestAgentLineage -Tag 'crr' -Quiet
$recordFile = Join-Path $env:LOCALAPPDATA "ghoztty\remote-windows-debug-$lineage.json"
$recordBackup = Join-Path $tmp 'remote-windows-debug.json.bak'
$hadRecord = Test-Path $recordFile
if ($hadRecord) { Move-Item $recordFile $recordBackup -Force }
Remove-Item $errlog1, $errlog2, $relaylog -ErrorAction SilentlyContinue

Write-Host 'T3390 the chooser offers Restore for relay windows the launch could not bring back'
Assert-GhozttyIsolatedBuild -Exe $Exe | Out-Null
[void](Stop-RepoGhoztty -Exe $Exe -SettleMs 500)
New-TestDesktop | Out-Null

$script:agent = $null
$script:relay = $null
$app = $null
try {
    if (-not (Test-Path $agentExe)) {
        Write-TestAssertedNothing -Reason "no agent binary at $agentExe"
    }
    $env:GHOSTTY_AGENT_LOCK = Join-Path $tmp 'agent.lock'
    Assert-GhozttyIsolatedAgent -Exe $agentExe | Out-Null
    $script:agent = Start-Process -FilePath $agentExe `
        -ArgumentList '--listen', "127.0.0.1:$AgentPort", '--headless' -PassThru -WindowStyle Hidden `
        -RedirectStandardError $agentlog
    $null = $script:agent.Handle
    # Wait for the agent's listener, not a fixed interval.
    $listening = $false
    $waited = 0
    while (-not $listening -and $waited -lt 10000 -and -not $script:agent.HasExited) {
        try {
            $c = [System.Net.Sockets.TcpClient]::new()
            $c.Connect('127.0.0.1', $AgentPort)
            $c.Close()
            $listening = $true
        } catch {
            Start-Sleep -Milliseconds 200
            $waited += 200
        }
    }
    if ($script:agent.HasExited -or -not $listening) {
        Write-TestAssertedNothing -Reason 'the remote agent died at launch'
    }
    $script:relay = Start-FakeRelay -Port $RelayPort -AgentPort $AgentPort `
        -DevicesJson $devicesJson -LogPath $relaylog -TripFile $tripFile
    if (-not (Select-String -Path $relaylog -Pattern 'LISTEN' -Quiet)) {
        Write-TestAssertedNothing -Reason 'the fake relay never listened'
    }
    Write-Host "  OK   remote agent pid=$($script:agent.Id), fake relay on 127.0.0.1:$RelayPort"

    # --- A: a recorded window the launch restore could not reach ------------
    Write-Host ''
    Write-Host 'A. a relay window left open at quit, kept by a launch that could not dial'
    $app = Start-App $errlog1
    $top = Wait-TestWindow -ProcessId $app.Pid -Class 'GhozttyWindow'
    if ($app.Process -and $app.Process.HasExited) {
        Write-TestAssertedNothing -Reason 'the GUI died at launch'
    }
    if ($top -eq [IntPtr]::Zero) { Write-TestAssertedNothing -Reason 'no top window' }
    $rc = Invoke-Cli "+new-remote-window --relay=http://127.0.0.1:$RelayPort --device=$DEV --token=$TOKEN --name=$NAME" 'open'
    Assert ($rc -eq 0) "A +new-remote-window --name=$NAME opened the window (exit $rc; $script:lastOut)"
    $rec = Wait-Record { param($r) @($r | Where-Object { $_.ipc_name -eq $NAME -and $_.session_id }).Count -ge 1 } 15000
    $mine = @($rec | Where-Object { $_.ipc_name -eq $NAME })
    $sid = if ($mine.Count -eq 1) { [string]$mine[0].session_id } else { '' }
    Assert ($sid.Length -gt 0) "A the record holds $NAME with its session id ($sid)"

    Stop-Process -Id $app.Pid -Force -ErrorAction SilentlyContinue
    Wait-Process -Id $app.Pid -Timeout 10 -ErrorAction SilentlyContinue
    New-Item -ItemType File -Path $tripFile -Force | Out-Null
    $app = Start-App $errlog2
    Assert (Wait-LogCount $errlog2 "relay window restore: dial failed device=$DEV .*keeping it" 1 20000) `
        'A the launch restore could not dial the machine and kept the window for later'
    Assert ((Count-LogLines $errlog2 'relay window restore: reattached') -eq 0) 'A and reopened nothing'
    if ($app.Process -and $app.Process.HasExited) {
        Write-TestAssertedNothing -Reason 'the GUI died at relaunch'
    }
    Remove-Item $tripFile -ErrorAction SilentlyContinue
    Assert (@(Get-Record | Where-Object { $_.session_id -eq $sid }).Count -eq 1) 'A the entry is still recorded'

    $top = Wait-TestWindow -ProcessId $app.Pid -Class 'GhozttyWindow'
    $surface = if ($top -ne [IntPtr]::Zero) { Get-TestChildWindow -Window $top -Class 'GhozttyTerminal' } else { [IntPtr]::Zero }
    if ($surface -eq [IntPtr]::Zero) { Write-TestAssertedNothing -Reason 'no terminal surface after relaunch' }

    # --- B: the button reads Restore on that machine --------------------------
    Write-Host ''
    Write-Host 'B. the primary button says what it will do'
    $chooser = Open-Chooser $top $surface $app.Pid
    Assert ($chooser -ne [IntPtr]::Zero) 'ctrl+shift+n opens the chooser'
    if ($chooser -eq [IntPtr]::Zero) { Write-TestAssertedNothing -Reason 'no chooser' }
    $t = Wait-PrimaryText $chooser 'New Window' 3000
    Assert ($t -eq 'New Window') "B the Local row's button reads 'New Window' (got '$t')"
    Select-DeviceRow $chooser
    if ($NegativeControl) {
        $t = Wait-PrimaryText $chooser 'New Window' 3000
        Assert ($t -eq 'New Window') "NEGATIVE CONTROL: the device row reads 'New Window' (must FAIL; got '$t')"
    } else {
        $t = Wait-PrimaryText $chooser 'Restore' 5000
        Assert ($t -eq 'Restore') "B the relay machine's button reads 'Restore' (got '$t')"
    }

    # --- C: pressing it re-attaches that machine's window ---------------------
    Write-Host ''
    Write-Host 'C. Restore re-attaches the recorded window'
    $btn = Get-ChooserPrimaryButton -Chooser $chooser
    Assert ($null -ne $btn) 'the primary button exists'
    if ($null -ne $btn) {
        Send-TestKeys -Window $chooser -Target ([IntPtr]$btn.Hwnd) -Key Return | Out-Null
    }
    Assert (Wait-LogCount $errlog2 "relay window restore: reattached device=$DEV session=$sid name=$NAME" 1 20000) `
        "C the window re-attached session $sid under the name $NAME"
    Assert (Wait-LogCount $errlog2 'relay window restore: 1 of 1 window\(s\) reopened' 1 5000) 'C exactly the one recorded window'
    $waited = 0
    while ($waited -lt 5000 -and (Test-TestWindowExists -Window $chooser)) { Start-Sleep -Milliseconds 200; $waited += 200 }
    Assert (-not (Test-TestWindowExists -Window $chooser)) 'C the chooser dismissed itself'
    $rc = Invoke-Cli '+list --json' 'list'
    $named = $false
    try {
        $j = $script:lastOut | ConvertFrom-Json
        foreach ($w in @($j.data.windows | ForEach-Object { $_ })) { if ($w.target -eq $NAME) { $named = $true } }
    } catch {}
    Assert $named "C +list --json finds a window named $NAME"

    # --- D: nothing left to restore -------------------------------------------
    Write-Host ''
    Write-Host 'D. with the window open again, the machine offers a new window'
    $top = Wait-TestWindow -ProcessId $app.Pid -Class 'GhozttyWindow'
    $chooser = Open-Chooser $top (Get-TestChildWindow -Window $top -Class 'GhozttyTerminal') $app.Pid
    Assert ($chooser -ne [IntPtr]::Zero) 'the chooser opens again'
    if ($chooser -ne [IntPtr]::Zero) {
        Select-DeviceRow $chooser
        $t = Wait-PrimaryText $chooser 'New Window' 3000
        Assert ($t -eq 'New Window') "D the relay machine's button reads 'New Window' again (got '$t')"
        Send-TestControlKey -Control $chooser -Key Escape | Out-Null
    }

    Assert (-not ($app.Process -and $app.Process.HasExited)) 'the app survived the whole run'
    Assert (-not (Test-TestDesktopLeak -ProcessId $app.Pid)) 'the run never took the user''s foreground'
    Complete-TestBody
} finally {
    Stop-FakeRelay $script:relay
    if ($null -ne $script:agent) {
        Stop-Process -Id $script:agent.Id -Force -ErrorAction SilentlyContinue
    }
    [void](Stop-RepoGhoztty -Exe $Exe -SettleMs 500)
    Remove-TestDesktop
    Remove-Item 'env:GHOSTTY_AGENT_LOCK' -ErrorAction SilentlyContinue
    Remove-Item $recordFile -ErrorAction SilentlyContinue
    if ($hadRecord) { Move-Item $recordBackup $recordFile -Force }
    Restore-GhozttyAgentLineage -Saved $savedLineage
}

# A clean green run stamps this harness's guard (T783).
if ($script:fail -eq 0 -and $script:skipped -eq 0 -and -not $NegativeControl) {
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $repo 'scripts\guard-due.ps1') `
        update -Guard chooser-restore-relay -Repo $repo 2>&1 | ForEach-Object { Write-Host "  $_" }
}

Write-Host ''
Write-TestVerdict -Pass $script:pass -Fail $script:fail -Skipped $script:skipped
