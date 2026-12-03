# Machine chooser: a live CPU/memory reading on every visible machine row
# (tracker T2900, the connection half of T1440).
#
# Ctrl+Shift+N lists the machines a window can open on. Since T2900 each row's
# dimmed subline grows `CPU 12% - 3.2 GB / 16.0 GB` (middle dots, really) after its hostname while the
# picker is open: a PROBE (its own dialed connection) per visible relay row, the
# SELECTED machine's reading on the chooser's pooled connection, and an
# in-process sampler for Local. What can go wrong is ownership and churn, so
# that is what this script measures:
#
#   A  the chooser opens and lists our relay's devices (setup control)
#   B  the Local row shows a live reading from the in-process sampler
#   C  a reachable machine's row shows a live reading, through a probe that
#      dialed the relay (the relay's request log is the independent witness)
#   D  a machine that REFUSES the dial keeps its plain subline, backs off
#      instead of re-dialing, and typing in the filter (which retires its
#      probe slot and makes a new one) does NOT reset that backoff
#   E  a machine the directory calls OFFLINE is never dialed at all
#   F  SELECTING the reachable machine moves its reading onto the pooled
#      connection: its probe's own link closes, the relay sees exactly ONE new
#      connect (the pool's), the reading is live again, and the app holds ONE
#      socket to the relay
#   G  closing the chooser with dials still IN FLIGHT frees every connection
#      when they land: the app holds no socket to the relay afterwards, counted
#      from the kernel's TCP table (as activity-monitor-remote.ps1 H7 does)
#
# THE FIXTURE. `lib\FakeRelay.ps1` serves the device directory and bridges
# `/v1/client/connect` to a real `ghoztty-agent --listen` on loopback - the
# "other machine". The app runs with persistence off and every repo agent
# killed, and nothing else opens a relay connection, so every socket to the
# relay's port is the chooser's.
#
# THE ORACLE. Rows are owner-drawn, so there is no text to read back: the
# chooser logs `chooser load: row key=<id|local> text="<subline>"` once each
# time a row's drawn subline CHANGES (`refreshLoadRows`), which is a derivation
# of what drawRow paints, plus one line per probe transition.
#
# NEGATIVE CONTROL. `-NegativeControl` trips the relay before the chooser
# opens, so every connect answers 502, and inverts C: the reachable machine
# must NOT show a reading. Without it, "the row showed CPU" could ride on
# something other than the probe.
#
# Runs on a BACKGROUND Win32 desktop and never takes the user's foreground.
#
#   powershell -NoProfile -File test\win32\chooser-load.ps1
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

$env:GHOZTTY_PIPE_SUFFIX = "-t2900$PID"

. (Join-Path $PSScriptRoot 'lib\TestDesktop.ps1')
. (Join-Path $PSScriptRoot 'lib\FakeRelay.ps1')
. (Join-Path $PSScriptRoot 'lib\ChooserControls.ps1')
. (Join-Path $PSScriptRoot 'lib\TestScore.ps1')

$script:pass = 0
$script:fail = 0
function Assert($cond, $name) {
    if ($cond) { Write-Host "  PASS $name"; $script:pass++ }
    else { Write-Host "  FAIL $name" -ForegroundColor Red; $script:fail++ }
}

function Stop-RepoProcesses {
    [void](Stop-RepoGhoztty -Exe $Exe -SettleMs 500)
}

function Wait-LogLine($path, $pattern, $timeoutMs) {
    $waited = 0
    while ($waited -lt $timeoutMs) {
        if (Test-Path $path) {
            $m = Select-String -Path $path -Pattern $pattern -ErrorAction SilentlyContinue
            if ($m) { return $m[-1].Line }
        }
        Start-Sleep -Milliseconds 200
        $waited += 200
    }
    return $null
}

function Count-LogLines($path, $pattern) {
    if (-not (Test-Path $path)) { return 0 }
    return @(Select-String -Path $path -Pattern $pattern -ErrorAction SilentlyContinue).Count
}

# ESTABLISHED sockets owned by the app to the relay's port, from the kernel's
# TCP table (T2819's reason: Get-NetTCPConnection can return nothing under load
# and that used to read as zero).
if (-not ('ClTcpTable' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class ClTcpTable {
    [DllImport("iphlpapi.dll")]
    static extern uint GetExtendedTcpTable(IntPtr table, ref int size, bool order, int af, int tableClass, uint reserved);
    const int TCP_TABLE_OWNER_PID_ALL = 5;
    const int MIB_TCP_STATE_ESTAB = 5;
    static int Port(int raw) { return ((raw & 0xFF) << 8) | ((raw >> 8) & 0xFF); }
    public static int CountEstablished(int pid, int remotePort) {
        return Count(2, pid, remotePort) + Count(23, pid, remotePort);
    }
    static int Count(int af, int pid, int remotePort) {
        int rowSize = af == 2 ? 24 : 56;
        int offRemotePort = af == 2 ? 16 : 44;
        int offState = af == 2 ? 0 : 48;
        int offPid = af == 2 ? 20 : 52;
        int size = 0;
        GetExtendedTcpTable(IntPtr.Zero, ref size, false, af, TCP_TABLE_OWNER_PID_ALL, 0);
        for (int attempt = 0; attempt < 8; attempt++) {
            size += 4096;
            IntPtr buf = Marshal.AllocHGlobal(size);
            try {
                uint rc = GetExtendedTcpTable(buf, ref size, false, af, TCP_TABLE_OWNER_PID_ALL, 0);
                if (rc == 122) continue;
                if (rc != 0) throw new System.ComponentModel.Win32Exception((int)rc);
                int n = Marshal.ReadInt32(buf);
                int hits = 0;
                for (int i = 0; i < n; i++) {
                    long row = buf.ToInt64() + 4 + (long)i * rowSize;
                    if (Marshal.ReadInt32(new IntPtr(row + offState)) != MIB_TCP_STATE_ESTAB) continue;
                    if (Marshal.ReadInt32(new IntPtr(row + offPid)) != pid) continue;
                    if (Port(Marshal.ReadInt32(new IntPtr(row + offRemotePort))) != remotePort) continue;
                    hits++;
                }
                return hits;
            } finally { Marshal.FreeHGlobal(buf); }
        }
        throw new InvalidOperationException("GetExtendedTcpTable kept growing past the buffer");
    }
}
'@
}
function Get-RelayConnCount {
    try { return [ClTcpTable]::CountEstablished([int]$script:app.Pid, $RelayPort) } catch {
        Write-Host "      TCP TABLE READ FAILED: $($_.Exception.Message)"
        return -1
    }
}
# Wait for the relay socket count to reach a value at or under $Want; the
# teardown is asynchronous (a dial landing, a reader thread joining).
function Wait-RelayConnsAtMost([int]$Want, [int]$TimeoutMs) {
    $n = Get-RelayConnCount
    $waited = 0
    while (($n -lt 0 -or $n -gt $Want) -and $waited -lt $TimeoutMs) {
        Start-Sleep -Milliseconds 250
        $waited += 250
        $n = Get-RelayConnCount
    }
    return $n
}
function Count-RelayConnects([string]$Device) {
    return @(Get-FakeRelayLog $relaylog | Select-String "CONNECT device=$Device\b").Count
}

function Open-Chooser {
    $c = [IntPtr]::Zero
    foreach ($try in 1..3) {
        if (Send-TestKeys -Window $top -Target $surface -Modifiers ctrl, shift -Key N) {
            $c = Wait-TestWindow -ProcessId $app.Pid -Class 'GhozttyMachineChooser' -TimeoutMs 4000
        }
        if ($c -ne [IntPtr]::Zero) { break }
    }
    return $c
}

$TOKEN = 'faketoken-t2900'
$DEV_OK = 'dev-remote'
$DEV_REFUSE = 'dev-refuse'
$DEV_ASLEEP = 'dev-asleep'
# Row order is the directory's order: Local, then these three.
$devicesJson = '{"devices":[' +
'{"id":"' + $DEV_OK + '","name":"E2E-Remote","hostname":"remote.local","online":true},' +
'{"id":"' + $DEV_REFUSE + '","name":"E2E-Refuse","hostname":"refuse.lan","online":true},' +
'{"id":"' + $DEV_ASLEEP + '","name":"E2E-Asleep","hostname":"asleep.local","online":false}]}'

$errlog = Join-Path $env:TEMP "ghoztty-t2900-stderr-$PID.log"
$relaylog = Join-Path $env:TEMP "ghoztty-t2900-relay-$PID.log"
$agentlog = Join-Path $env:TEMP "ghoztty-t2900-agent-$PID.log"
$tmp = Join-Path $env:TEMP "ghoztty-t2900-$PID"
New-Item -ItemType Directory -Force $tmp | Out-Null
Remove-Item $errlog -ErrorAction SilentlyContinue

Write-Host "T2900 chooser per-row load readings$(if ($NegativeControl) { ' (NEGATIVE CONTROL)' })"
Stop-RepoProcesses
New-TestDesktop | Out-Null

$script:agent = $null
$script:relay = $null
$script:app = $null
try {
    if (-not (Test-Path $agentExe)) { Write-Host "SETUP FAIL: no agent at $agentExe"; exit 1 }
    $env:GHOSTTY_AGENT_LOCK = Join-Path $tmp 'agent.lock'
    Assert-GhozttyIsolatedAgent -Exe $agentExe | Out-Null
    $script:agent = Start-Process -FilePath $agentExe `
        -ArgumentList '--listen', "127.0.0.1:$AgentPort", '--headless' -PassThru -WindowStyle Hidden `
        -RedirectStandardError $agentlog
    # Up when its port accepts a connection.
    $deadline = (Get-Date).AddSeconds(10)
    while ((Get-Date) -lt $deadline -and -not $script:agent.HasExited) {
        $probe = New-Object System.Net.Sockets.TcpClient
        try { $probe.Connect('127.0.0.1', $AgentPort); break } catch { Start-Sleep -Milliseconds 200 } finally { $probe.Dispose() }
    }
    if ($script:agent.HasExited) { Write-Host 'SETUP FAIL: remote agent died at launch'; exit 1 }
    Write-Host "  OK   remote agent pid=$($script:agent.Id) on 127.0.0.1:$AgentPort"

    $tripFile = Join-Path $tmp 'trip'
    $slowFile = Join-Path $tmp 'slow'
    Remove-Item $tripFile, $slowFile -ErrorAction SilentlyContinue
    if ($NegativeControl) { New-Item -ItemType File -Path $tripFile -Force | Out-Null }
    $script:relay = Start-FakeRelay -Port $RelayPort -AgentPort $AgentPort `
        -DevicesJson $devicesJson -LogPath $relaylog `
        -UnreachableDevice $DEV_REFUSE -TripFile $tripFile `
        -SlowConnectFile $slowFile -SlowConnectMs 4000
    if (-not (Select-String -Path $relaylog -Pattern 'LISTEN' -Quiet)) {
        Write-Host 'SETUP FAIL: fake relay never listened'; exit 1
    }
    Write-Host "  OK   fake relay on 127.0.0.1:$RelayPort"

    $env:GHOSTTY_RELAY_BASE = "http://127.0.0.1:$RelayPort"
    $env:GHOSTTY_RELAY_TOKEN = $TOKEN
    $env:GHOSTTY_ACCOUNT_STORE = (Join-Path $tmp 'account.dat')
    $script:app = Start-OnTestDesktop -Exe $Exe `
        -Arguments @('--window-width=100', '--window-height=30', '--session-persistence=false') `
        -StdErr $errlog
    $app = $script:app
    foreach ($k in 'GHOSTTY_RELAY_BASE', 'GHOSTTY_RELAY_TOKEN', 'GHOSTTY_ACCOUNT_STORE') {
        Remove-Item "env:$k" -ErrorAction SilentlyContinue
    }
    if ($app.Process -and $app.Process.HasExited) { Write-Host 'SETUP FAIL: GUI died at launch'; exit 1 }
    $top = Wait-TestWindow -ProcessId $app.Pid -Class 'GhozttyWindow'
    if ($top -eq [IntPtr]::Zero) { Write-Host 'SETUP FAIL: no top window'; exit 1 }
    $surface = Get-TestChildWindow -Window $top -Class 'GhozttyTerminal'
    if ($surface -eq [IntPtr]::Zero) { Write-Host 'SETUP FAIL: no pane'; exit 1 }
    Assert (-not (Test-TestDesktopLeak -ProcessId $app.Pid)) 'the window is NOT on the user''s desktop'
    $connsIdle = Wait-RelayConnsAtMost 0 5000
    Assert ($connsIdle -eq 0) "control: with no chooser open the app holds no socket to the relay (n=$connsIdle)"

    # --- A ---------------------------------------------------------------
    Write-Host ''
    Write-Host 'A. the chooser opens on our relay''s devices'
    $chooser = Open-Chooser
    Assert ($chooser -ne [IntPtr]::Zero) 'A ctrl+shift+n opens the chooser'
    if ($chooser -eq [IntPtr]::Zero) { Write-Host 'SETUP FAIL: no chooser'; exit 1 }
    $fetched = Wait-LogLine $errlog 'chooser directory: fetched 3 machine' 8000
    Assert ($null -ne $fetched) "A the live directory listed our 3 machines ($fetched)"

    # --- B ---------------------------------------------------------------
    Write-Host ''
    Write-Host 'B. the Local row reads this box from an in-process sampler'
    $localLine = Wait-LogLine $errlog 'chooser load: row key=local text="This machine \S+ CPU \d+% \S+ \d+\.\d GB / \d+\.\d GB"' 8000
    Assert ($null -ne $localLine) "B the Local row shows a live reading after its own subline ($localLine)"

    # --- C ---------------------------------------------------------------
    Write-Host ''
    Write-Host 'C. a reachable machine''s row reads its agent through a probe'
    $okPat = "chooser load: row key=$DEV_OK text=`"remote\.local \S+ CPU \d+% \S+ \d+\.\d GB / \d+\.\d GB`""
    if ($NegativeControl) {
        # The refusal is what every later probe would also get, so once it has
        # landed nothing can still paint a reading.
        $null = Wait-LogLine $errlog "chooser load: dial refused machine=$DEV_OK" 10000
        Assert ((Count-LogLines $errlog $okPat) -eq 0) `
            'NEGATIVE CONTROL: with the relay refusing every connect, the row shows NO reading'
        Assert ((Count-LogLines $errlog "chooser load: dial refused machine=$DEV_OK") -ge 1) `
            'NEGATIVE CONTROL: the probe to the tripped relay was refused, not left dialing'
    } else {
        $conn = Wait-LogLine $errlog "chooser load: probe connected machine=$DEV_OK" 10000
        Assert ($null -ne $conn) "C the probe to $DEV_OK connected"
        $okLine = Wait-LogLine $errlog $okPat 10000
        Assert ($null -ne $okLine) "C the row reads 'remote.local, CPU n%, x GB / y GB' ($okLine)"
        Assert ((Count-RelayConnects $DEV_OK) -ge 1) 'C the probe dialed THROUGH the relay (relay log CONNECT)'
        $connsProbing = Get-RelayConnCount
        Assert ($connsProbing -eq 1) "C the app holds exactly the probe's socket to the relay (n=$connsProbing)"
    }

    # --- D ---------------------------------------------------------------
    Write-Host ''
    Write-Host 'D. a machine that refuses the dial backs off, and the filter does not reset it'
    $refused = Wait-LogLine $errlog "chooser load: dial refused machine=$DEV_REFUSE attempts=1 next_in_ms=(\d+)" 10000
    $nextIn = -1
    if ($refused -match 'next_in_ms=(\d+)') { $nextIn = [int]$Matches[1] }
    Assert ($nextIn -ge 25000) "D the refusal is logged with a backoff deadline, not a retry (next_in_ms=$nextIn)"
    Assert ((Count-LogLines $errlog "chooser load: row key=$DEV_REFUSE ") -eq 0) `
        'D the refused row keeps its plain subline (no row-text change logged for it)'
    $dialsBefore = Count-LogLines $errlog "chooser load: probing machine=$DEV_REFUSE"
    $filter = Get-ChooserFilterField -Chooser $chooser
    if ($null -ne $filter) {
        $fh = [IntPtr]$filter.Hwnd
        # "ocal" keeps Local (still first, still selected - so no selection
        # churn) and remote.local, and leaves refuse.lan out: its probe slot is
        # retired. Backspace brings it back as a NEW slot, which must find the
        # machine's backoff still running.
        $slotsBefore = Count-LogLines $errlog "chooser load: probe slot opened machine=$DEV_REFUSE"
        [void](Send-TestControlText -Control $fh -Text 'ocal' -PerKeyMs 60)
        $retired = Wait-LogLine $errlog "chooser load: probe retired machine=$DEV_REFUSE" 4000
        Assert ($null -ne $retired) 'D control: filtering the refused row out retired its probe slot'
        [void](Send-TestControlText -Control $fh -Text ([string][char]8 * 4) -PerKeyMs 60)
        # The slot reopens in the same sync that would dial it if its backoff
        # had been reset, so its landing is the moment to count dials.
        $slotsAfter = $slotsBefore
        $deadline = (Get-Date).AddSeconds(6)
        while ($slotsAfter -le $slotsBefore -and (Get-Date) -lt $deadline) {
            Start-Sleep -Milliseconds 200
            $slotsAfter = Count-LogLines $errlog "chooser load: probe slot opened machine=$DEV_REFUSE"
        }
        Assert ($slotsAfter -gt $slotsBefore) `
            "D control: clearing the filter gave the refused row a NEW probe slot (slots $slotsBefore -> $slotsAfter)"
    }
    Assert ($null -ne $filter) 'D control: the filter field was found and typed into'
    $dialsAfter = Count-LogLines $errlog "chooser load: probing machine=$DEV_REFUSE"
    Assert ($dialsAfter -eq $dialsBefore -and $dialsBefore -eq 1) `
        "D filtering the refused row out and back in did not re-dial it (dials $dialsBefore -> $dialsAfter)"

    # --- E ---------------------------------------------------------------
    Write-Host ''
    Write-Host 'E. a machine the directory calls offline is never dialed'
    Assert ((Count-LogLines $errlog "chooser load: probing machine=$DEV_ASLEEP") -eq 0) `
        "E no probe for $DEV_ASLEEP (online=false)"
    Assert ((Count-RelayConnects $DEV_ASLEEP) -eq 0) "E the relay never saw a connect for $DEV_ASLEEP"

    # --- F ---------------------------------------------------------------
    if (-not $NegativeControl) {
        Write-Host ''
        Write-Host 'F. the SELECTED machine''s reading rides the pooled connection'
        $connectsBefore = Count-RelayConnects $DEV_OK
        $rowLinesBefore = Count-LogLines $errlog "chooser load: row key=$DEV_OK "
        Send-TestControlKey -Control $chooser -Key Down | Out-Null
        $rides = Wait-LogLine $errlog "chooser load: selected machine=$DEV_OK rides the pooled connection" 10000
        Assert ($null -ne $rides) 'F the selected machine subscribed on the pooled connection'
        $closed = Wait-LogLine $errlog "chooser load: probe link closed machine=$DEV_OK" 5000
        Assert ($null -ne $closed) "F the selected machine's own probe link was closed"
        # The probe's reading goes when its slot does, and the pooled one brings
        # it back: at least two more row-text changes, the last of them live.
        $deadline = (Get-Date).AddSeconds(10)
        $lastOk = $null
        while ((Get-Date) -lt $deadline) {
            $lines = @(Select-String -Path $errlog -Pattern "chooser load: row key=$DEV_OK " -ErrorAction SilentlyContinue)
            if ($lines.Count -ge $rowLinesBefore + 2 -and $lines[-1].Line -match 'CPU \d+%') { $lastOk = $lines[-1].Line; break }
            Start-Sleep -Milliseconds 250
        }
        Assert ($null -ne $lastOk) "F the selected row is live again on the pooled reading ($lastOk)"
        # Settled: the connect count stops moving (one quiet second).
        $connectsAfter = Count-RelayConnects $DEV_OK
        $deadline = (Get-Date).AddSeconds(8)
        do {
            $prev = $connectsAfter
            Start-Sleep -Milliseconds 1000
            $connectsAfter = Count-RelayConnects $DEV_OK
        } while ($connectsAfter -ne $prev -and (Get-Date) -lt $deadline)
        Assert (($connectsAfter - $connectsBefore) -eq 1) `
            "F selecting it cost exactly ONE new connect, the pool's ($connectsBefore -> $connectsAfter)"
        $connsSelected = Wait-RelayConnsAtMost 1 5000
        Assert ($connsSelected -eq 1) "F the app holds ONE socket to the relay, not a probe beside the pool (n=$connsSelected)"
    }

    # --- G ---------------------------------------------------------------
    Write-Host ''
    Write-Host 'G. closing the chooser frees every connection, in-flight dials included'
    Send-TestControlKey -Control $chooser -Key Escape | Out-Null
    $connsClosed = Wait-RelayConnsAtMost 0 8000
    Assert ($connsClosed -eq 0) "G closing the chooser left no socket to the relay (n=$connsClosed)"

    if (-not $NegativeControl) {
        # Slow the relay so the next probe dial is still IN FLIGHT when the
        # chooser goes away, then close it at once.
        New-Item -ItemType File -Path $slowFile -Force | Out-Null
        $landedBefore = Count-LogLines $errlog "chooser load: dial landed after its chooser closed machine=$DEV_OK"
        $probingBefore = Count-LogLines $errlog "chooser load: probing machine=$DEV_OK"
        $chooser2 = Open-Chooser
        Assert ($chooser2 -ne [IntPtr]::Zero) 'G control: the chooser reopened'
        $probing = $null
        $deadline = (Get-Date).AddSeconds(5)
        while ((Get-Date) -lt $deadline) {
            if ((Count-LogLines $errlog "chooser load: probing machine=$DEV_OK") -gt $probingBefore) { $probing = $true; break }
            Start-Sleep -Milliseconds 100
        }
        Assert ($probing) 'G control: a probe dial to the reachable machine started'
        Send-TestControlKey -Control $chooser2 -Key Escape | Out-Null
        $gone = -not (Test-TestWindowExists -Window $chooser2)
        $landed = $null
        $deadline = (Get-Date).AddSeconds(15)
        while ((Get-Date) -lt $deadline) {
            if ((Count-LogLines $errlog "chooser load: dial landed after its chooser closed machine=$DEV_OK") -gt $landedBefore) { $landed = $true; break }
            Start-Sleep -Milliseconds 250
        }
        Assert ($landed) "G the in-flight dial landed after its chooser closed and was freed (closed first: $gone)"
        $connsLate = Wait-RelayConnsAtMost 0 8000
        Assert ($connsLate -eq 0) "G ...and the connection it opened did not outlive it (n=$connsLate)"
        Remove-Item $slowFile -ErrorAction SilentlyContinue
    }

    Assert ($null -ne (Get-Process -Id $app.Pid -ErrorAction SilentlyContinue)) 'the app is still running'
    Assert (-not (Test-TestDesktopLeak -ProcessId $app.Pid)) 'the run never took the user''s foreground'
    Complete-TestBody
} finally {
    Stop-FakeRelay $script:relay
    if ($null -ne $script:agent) {
        Stop-Process -Id $script:agent.Id -Force -ErrorAction SilentlyContinue
    }
    Stop-RepoProcesses
    Remove-TestDesktop
    Remove-Item "env:GHOSTTY_AGENT_LOCK" -ErrorAction SilentlyContinue
}

if ($script:fail -eq 0 -and -not $NegativeControl) {
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $repo 'scripts\guard-due.ps1') `
        update -Guard chooser-load -Repo $repo 2>&1 |
        ForEach-Object { Write-Host "  $($_.ToString())" }
}

Write-Host ''
Write-TestVerdict -Pass $script:pass -Fail $script:fail -Label 'CHOOSER LOAD'
