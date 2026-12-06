<#
T4104 - a hang leaves a report, and it travels the crash-report path tagged hang.

THE DEFECT. A hang - the GUI thread stops pumping, the window goes white and
Windows paints "(Not Responding)" - left evidence only on the dev box, where
the T48 freeze watchdog (scripts\watchdog-ghoztty-windows.ps1) polls the
installed app from outside and writes a full-memory dump into the repo. On
every other machine a hang left nothing in the crash folder, so
`+crash-report --send` (T4090) and the launch-time send (T4103) had nothing to
carry, and a collector could not tell a hang from a crash.

THE FIX, and what this script guards: an in-process watchdog thread
(src\apprt\win32\hang_watchdog.zig) probes the GUI thread once a second and,
after the threshold (src\crash\hang_detect.zig), writes <stamp>-<pid>.txt with
kind=hang, a redacted minidump with no exception record, and the log tail into
the crash folder (crash.windows.writeHangReport). The upload reads the kind=
line and tags the event sentry[tags][report_kind]=hang.

Sections:
  A. a sandbox Debug build whose GUI thread is wedged on purpose (the
     GHOZTTY_TEST_WEDGE_GUI_MS seam, threshold lowered with
     GHOZTTY_HANG_WATCHDOG_MS) writes exactly one hang report while it is
     stuck, logs the recovery, and is still running afterwards - a hang
     report is not a crash
  B. the report: kind=hang, the GUI thread named main, hung_s past the
     threshold, the dump and log beside it; the dump is a minidump with a
     thread list and NO exception stream, and carries no text that was on
     the terminal's screen (a marker the pane printed)
  C. `+crash-report --send` against a loopback fake collector: one minidump
     POST tagged report_kind=hang, carrying the kind=hang report, marked sent
  D. negative control: the same dump under a crash report (no kind= line, as
     every report before T4104 was) is tagged report_kind=crash
  E. no false positive: a launch that is never wedged writes no report
  F. GHOZTTY_HANG_WATCHDOG_MS=0 turns the watchdog off: wedged, still no
     report, and the log says it is off

Isolation: XDG_STATE_HOME points the crash directory at a throwaway folder; a
private LOCALAPPDATA, XDG_CONFIG_HOME and pipe suffix; the app runs on the
background test desktop; the fake collector listens on loopback only.
#>
param([string]$ExePath)

$ErrorActionPreference = 'Continue'
$repo = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
$exe = Join-Path $repo 'zig-out\bin\ghoztty.exe'
if ($ExePath) { $exe = $ExePath }
$com = Join-Path (Split-Path $exe -Parent) 'ghoztty.com'
$cli = if (Test-Path $com) { $com } else { $exe }

. (Join-Path $PSScriptRoot 'lib\TestScore.ps1')
. (Join-Path $PSScriptRoot 'lib\BuildMode.ps1')
[void](Assert-GhozttyIsolatedBuild -Exe $exe)

$stateRoot = Join-Path $env:TEMP "ghoztty-t4104-$PID"
$crashDir = Join-Path $stateRoot 'ghostty\crash'
if (Test-Path $stateRoot) { Remove-Item -Recurse -Force $stateRoot }
New-Item -ItemType Directory -Force $crashDir | Out-Null
$saved = @{}
foreach ($v in 'XDG_STATE_HOME', 'LOCALAPPDATA', 'XDG_CONFIG_HOME', 'GHOZTTY_PIPE_SUFFIX', 'GHOZTTY_CRASH_DSN',
    'GHOZTTY_HANG_WATCHDOG_MS', 'GHOZTTY_TEST_WEDGE_GUI_MS') {
    $saved[$v] = [Environment]::GetEnvironmentVariable($v, 'Process')
}
$env:XDG_STATE_HOME = $stateRoot
$env:LOCALAPPDATA = Join-Path $stateRoot 'localappdata'
$env:XDG_CONFIG_HOME = Join-Path $stateRoot 'config'
$env:GHOZTTY_PIPE_SUFFIX = "-t4104hang$PID"
Remove-Item Env:\GHOZTTY_CRASH_DSN, Env:\GHOZTTY_HANG_WATCHDOG_MS, Env:\GHOZTTY_TEST_WEDGE_GUI_MS -ErrorAction SilentlyContinue
New-Item -ItemType Directory -Force (Join-Path $env:LOCALAPPDATA 'ghoztty'), (Join-Path $env:XDG_CONFIG_HOME 'ghostty') | Out-Null
. (Join-Path $PSScriptRoot 'lib\CleanSlate.ps1')
. (Join-Path $PSScriptRoot 'lib\TestDesktop.ps1')

$script:pass = 0
$script:fail = 0
$script:skipped = 0
function Assert([bool]$cond, [string]$label) {
    if ($cond) { $script:pass++; Write-Host "PASS  $label" }
    else { $script:fail++; Write-Host "FAIL  $label" -ForegroundColor Red }
}

$latin1 = [System.Text.Encoding]::GetEncoding(28591)
# What the pane prints. The command line carries `HANG-!M!-SECRET` (delayed
# expansion: cmd expands %M% before the set on the same line runs), so only
# the SCREEN ever holds the expanded text.
$screenMarker = 'HANG-MARK-SECRET'

function Get-Reports { @(Get-ChildItem -LiteralPath $crashDir -Filter '*.txt' -ErrorAction SilentlyContinue) }

# Launch the app on the test desktop with the given watchdog threshold and
# wedge, wait until $Until matches the log (or $Seconds pass), and return the
# log text and whether the process was still running at the end.
function Invoke-HangLaunch([string]$Tag, [string]$Threshold, [string]$Wedge, [string]$Until, [int]$Seconds = 30, [switch]$ReadScreen) {
    $screen = ''
    if ($Threshold) { $env:GHOZTTY_HANG_WATCHDOG_MS = $Threshold } else { Remove-Item Env:\GHOZTTY_HANG_WATCHDOG_MS -ErrorAction SilentlyContinue }
    if ($Wedge) { $env:GHOZTTY_TEST_WEDGE_GUI_MS = $Wedge } else { Remove-Item Env:\GHOZTTY_TEST_WEDGE_GUI_MS -ErrorAction SilentlyContinue }
    $errFile = Join-Path $stateRoot "launch-$Tag.err"
    $alive = $false
    try {
        $h = Start-OnTestDesktop -Exe $exe -StdErr $errFile -Arguments @(
            '--background=#101014', '--session-persistence=false', '--crash-reports=never',
            '-e', 'cmd.exe', '/d', '/v:on', '/k', 'set M=MARK& echo HANG-!M!-SECRET')
        if ($h.Process) { $null = $h.Process.Handle }
        $deadline = (Get-Date).AddSeconds($Seconds)
        while ((Get-Date) -lt $deadline) {
            if ($Until -and (Test-Path -LiteralPath $errFile)) {
                $text = Get-Content -LiteralPath $errFile -Raw -ErrorAction SilentlyContinue
                if ($text -match $Until) { break }
            }
            Start-Sleep -Milliseconds 200
        }
        if ($h.Process) { $alive = -not $h.Process.HasExited }
        if ($ReadScreen) { $screen = Read-AllPanes }
    } finally {
        [void](Stop-RepoGhoztty -Exe $exe -SettleMs 500)
        Remove-Item Env:\GHOZTTY_HANG_WATCHDOG_MS, Env:\GHOZTTY_TEST_WEDGE_GUI_MS -ErrorAction SilentlyContinue
    }
    $log = if (Test-Path -LiteralPath $errFile) { Get-Content -LiteralPath $errFile -Raw } else { '' }
    return [pscustomobject]@{ Log = $log; Alive = $alive; Screen = $screen }
}

# The minidump's stream types (MINIDUMP_HEADER at 0: NumberOfStreams at 8,
# StreamDirectoryRva at 12; each directory entry is 12 bytes, type first).
function Get-DumpStreams([byte[]]$b) {
    if ($b.Length -lt 32 -or $latin1.GetString($b, 0, 4) -ne 'MDMP') { return $null }
    $n = [BitConverter]::ToUInt32($b, 8)
    $rva = [BitConverter]::ToUInt32($b, 12)
    $types = @()
    for ($i = 0; $i -lt $n; $i++) {
        $o = $rva + 12 * $i
        if ($o + 12 -gt $b.Length) { break }
        $types += [BitConverter]::ToUInt32($b, $o)
    }
    return , $types
}

# One request from the fake collector, answered 200.
function Receive-Request($Listener) {
    $client = $Listener.AcceptTcpClient()
    try {
        $client.ReceiveTimeout = 10000
        $ns = $client.GetStream()
        $buf = New-Object System.IO.MemoryStream
        $chunk = New-Object byte[] 65536
        $headerEnd = -1; $need = -1
        while ($true) {
            $n = $ns.Read($chunk, 0, $chunk.Length)
            if ($n -le 0) { break }
            $buf.Write($chunk, 0, $n)
            $all = $latin1.GetString($buf.ToArray())
            if ($headerEnd -lt 0) {
                $headerEnd = $all.IndexOf("`r`n`r`n")
                if ($headerEnd -ge 0) {
                    $need = 0
                    if ($all.Substring(0, $headerEnd) -match '(?im)^content-length:\s*(\d+)') { $need = [int]$Matches[1] }
                }
            }
            if ($headerEnd -ge 0 -and ($buf.Length - ($headerEnd + 4)) -ge $need) { break }
        }
        $all = $latin1.GetString($buf.ToArray())
        $first = ($all.Substring(0, [Math]::Max(0, $all.IndexOf("`r`n"))) -split ' ')
        $req = [pscustomobject]@{
            Target = if ($first.Count -ge 2) { $first[1] } else { '' }
            Body   = if ($headerEnd -ge 0) { $all.Substring($headerEnd + 4) } else { '' }
        }
        $reply = $latin1.GetBytes('{"id":"fakehang0001"}')
        $rb = $latin1.GetBytes("HTTP/1.1 200 OK`r`nContent-Type: application/json`r`nContent-Length: $($reply.Length)`r`nConnection: close`r`n`r`n")
        $ns.Write($rb, 0, $rb.Length); $ns.Write($reply, 0, $reply.Length); $ns.Flush()
    } finally { $client.Close() }
    return $req
}

# `ghoztty +crash-report --send --dsn=...`, serving every request it makes.
function Invoke-Send($Listener, [string]$Dsn) {
    return Invoke-Cli -Listener $Listener -CliArgs @('+crash-report', '--send', "--dsn=$Dsn")
}

# What the launched app's panes show: every pane id `+list --json` names,
# each read back with `+read`.
function Read-AllPanes {
    $list = (Invoke-Cli -CliArgs @('+list', '--json')).Out
    if ($env:T4104_DEBUG) { Write-Host "  +list: $list" }
    $ids =@([regex]::Matches("$list", '"id"\s*:\s*"([0-9A-Fa-f-]{36})"') | ForEach-Object { $_.Groups[1].Value } | Select-Object -Unique)
    $all = ''
    foreach ($id in $ids) { $all += (Invoke-Cli -CliArgs @('+read', "--name=$id", '--lines=40')).Out }
    return ($all -replace "`0", '')
}

function Invoke-Cli([string[]]$CliArgs, $Listener = $null) {
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $cli
    $psi.Arguments = ($CliArgs | ForEach-Object { '"' + $_ + '"' }) -join ' '
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.CreateNoWindow = $true
    $p = [System.Diagnostics.Process]::Start($psi)
    $null = $p.Handle
    $outTask = $p.StandardOutput.ReadToEndAsync()
    $errTask = $p.StandardError.ReadToEndAsync()
    $requests = New-Object System.Collections.ArrayList
    $deadline = (Get-Date).AddSeconds(60)
    while ((Get-Date) -lt $deadline) {
        if ($Listener -and $Listener.Pending()) { [void]$requests.Add((Receive-Request -Listener $Listener)); continue }
        if ($p.HasExited) { break }
        Start-Sleep -Milliseconds 50
    }
    if (-not $p.HasExited) { try { $p.Kill() } catch {} ; Write-Host '  (cli timed out)' }
    $p.WaitForExit()
    [void]$errTask.Result
    return [pscustomobject]@{ Code = $p.ExitCode; Out = $outTask.Result; Requests = @($requests) }
}

function Get-TagValue([string]$Body, [string]$Name) {
    if ($Body -match ('name="' + [regex]::Escape($Name) + '"\r\n\r\n([^\r\n]*)')) { return $Matches[1] }
    return $null
}

$listener = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Loopback, 0)
$listener.Start()
$dsn = "http://testkey@127.0.0.1:$(($listener.LocalEndpoint).Port)/42"

Reset-TestBody
try {
    Stop-RepoGhoztty -Exe $exe -SettleMs 500 | Out-Null
    $td = New-TestDesktop
    Start-TestForegroundWatch
    try {
        # ------------------------------------------------------------ E
        # First, so A's report cannot be mistaken for a false positive.
        $e = Invoke-HangLaunch -Tag 'E' -Threshold '3000' -Wedge '' -Until '' -Seconds 9
        Assert ($e.Log -match 'hang-watchdog: watching the GUI thread threshold_ms=3000') 'E: the watchdog is running in the unwedged launch'
        Assert (@(Get-Reports).Count -eq 0) "E: nine seconds of a healthy GUI thread write no report ($(@(Get-Reports).Count))"
        Assert ($e.Log -notmatch 'not answering') 'E: and log no hang'

        # ------------------------------------------------------------ F
        $f = Invoke-HangLaunch -Tag 'F' -Threshold '0' -Wedge '6000' -Until 'test wedge released' -Seconds 25
        Assert ($f.Log -match 'hang-watchdog: off') 'F: GHOZTTY_HANG_WATCHDOG_MS=0 turns the watchdog off'
        Assert ($f.Log -match 'test wedge stalling the GUI thread 6000ms' -and $f.Log -match 'test wedge released') 'F: the GUI thread really was wedged'
        Assert (@(Get-Reports).Count -eq 0) "F: and no report was written ($(@(Get-Reports).Count))"

        # ------------------------------------------------------------ A
        $a = Invoke-HangLaunch -Tag 'A' -Threshold '3000' -Wedge '8000' -Until 'GUI thread answering again' -Seconds 40 -ReadScreen
        Assert ($a.Log -match 'test wedge stalling the GUI thread 8000ms') 'A: the GUI thread was wedged'
        Assert ($a.Log -match 'hang-watchdog: GUI thread not answering for (\d+)ms; report written=true') "A: the watchdog wrote a report while it was stuck"
        $hungLogged = if ($a.Log -match 'not answering for (\d+)ms') { [int]$Matches[1] } else { 0 }
        Assert ($hungLogged -ge 3000 -and $hungLogged -lt 8000) "A: after the threshold, before the wedge let go ($hungLogged ms)"
        Assert ($a.Log -match 'hang-watchdog: GUI thread answering again after \d+ms') 'A: and logged the recovery'
        Assert (([regex]::Matches($a.Log, 'not answering for')).Count -eq 1) 'A: one episode, one report'
        Assert $a.Alive 'A: the app was still running after the hang (a hang report is not a crash)'

        # ------------------------------------------------------------ B
        $reports = @(Get-Reports)
        Assert ($reports.Count -eq 1) "B: exactly one report in the crash folder ($($reports.Count))"
        $stem = if ($reports.Count -ge 1) { $reports[0].BaseName } else { 'none' }
        $txt = if ($reports.Count -ge 1) { Get-Content -LiteralPath $reports[0].FullName -Raw } else { '' }
        Assert ($txt -match '^Ghoztty hang report\r\nkind=hang\r\n') 'B: the report opens "Ghoztty hang report" / kind=hang'
        Assert ($txt -match '(?m)^thread_kind=main\r?$') 'B: it names the GUI (main) thread'
        $hs = if ($txt -match '(?m)^hung_s=(\d+)\.\d+') { [int]$Matches[1] } else { -1 }
        Assert ($hs -ge 3) "B: hung_s is past the threshold ($hs)"
        Assert ($txt -notmatch '(?m)^code=' -and $txt -notmatch '(?m)^module=') 'B: no exception code or module lines'
        Assert ($txt -match "(?m)^dump=$([regex]::Escape($stem)).dmp\r?$") 'B: the dump is named beside it'
        Assert ($txt -match "(?m)^log=$([regex]::Escape($stem)).log\r?$" -and (Test-Path (Join-Path $crashDir "$stem.log"))) 'B: and the log tail'
        $dumpPath = Join-Path $crashDir "$stem.dmp"
        $dump = if (Test-Path $dumpPath) { [System.IO.File]::ReadAllBytes($dumpPath) } else { [byte[]]@() }
        $streams = Get-DumpStreams $dump
        Assert ($null -ne $streams) "B: the dump is a minidump ($($dump.Length) bytes)"
        Assert ($streams -contains 3) 'B: with a thread list (every stack, the stuck one included)'
        Assert (-not ($streams -contains 6)) 'B: and no exception stream (nothing crashed)'
        $dumpText = $latin1.GetString($dump)
        $u16 = [System.Text.Encoding]::Unicode.GetString($dump)
        Assert ($a.Screen.Contains($screenMarker)) "B: the marker was on the pane's screen (positive control for the next check)"
        if (-not $a.Screen.Contains($screenMarker)) { Write-Host "  screen read back: [$(($a.Screen -replace '\s+', ' ').Trim())]" }
        Assert ($dumpText.IndexOf($screenMarker) -lt 0 -and $u16.IndexOf($screenMarker) -lt 0) "B: and it is nowhere in the dump"

        # ------------------------------------------------------------ C
        $r = Invoke-Send -Listener $listener -Dsn $dsn
        Assert ($r.Code -eq 0) "C: the send exits 0 ($($r.Code))"
        Assert ($r.Requests.Count -eq 1) "C: one request ($($r.Requests.Count))"
        if ($r.Requests.Count -ge 1) {
            $q = $r.Requests[0]
            Assert ($q.Target -eq '/api/42/minidump/?sentry_key=testkey') "C: to the minidump endpoint ($($q.Target))"
            Assert ((Get-TagValue $q.Body 'sentry[tags][report_kind]') -eq 'hang') "C: tagged report_kind=hang ($(Get-TagValue $q.Body 'sentry[tags][report_kind]'))"
            Assert ($q.Body -match 'name="upload_file_minidump"' -and $q.Body -match 'kind=hang') 'C: carrying the dump and the kind=hang report'
        }
        Assert (Test-Path (Join-Path $crashDir "$stem.sent")) 'C: marked sent'

        # ------------------------------------------------------------ D
        if (Test-Path $dumpPath) {
            $sd = '20261205T121212Z-4104'
            Copy-Item $dumpPath (Join-Path $crashDir "$sd.dmp")
            $crashTxt = "Ghoztty crash report`r`nbuild=9.9.9`r`nmode=ReleaseFast`r`ntime=t`r`npid=1`r`nthread=2`r`ncode=0xC0000005 (access violation)`r`naddress=0x1000`r`nmodule=unknown`r`ndump=$sd.dmp`r`n"
            [System.IO.File]::WriteAllText((Join-Path $crashDir "$sd.txt"), $crashTxt, $latin1)
            $r = Invoke-Send -Listener $listener -Dsn $dsn
            $tag = if ($r.Requests.Count -ge 1) { Get-TagValue $r.Requests[0].Body 'sentry[tags][report_kind]' } else { $null }
            Assert ($r.Requests.Count -eq 1 -and $tag -eq 'crash') "D: a report with no kind= line is tagged report_kind=crash ($tag)"
        } else {
            Assert $false 'D: needs the dump from A'
        }
    } finally {
        Stop-TestForegroundWatch | Out-Null
        Remove-TestDesktop
    }

    Complete-TestBody
} finally {
    $listener.Stop()
    foreach ($k in $saved.Keys) {
        if ($null -ne $saved[$k]) { [Environment]::SetEnvironmentVariable($k, $saved[$k], 'Process') }
        else { Remove-Item "Env:\$k" -ErrorAction SilentlyContinue }
    }
    Remove-Item -Recurse -Force $stateRoot -ErrorAction SilentlyContinue
}

# --- stamp (T783) ----------------------------------------------------------
if ($script:fail -eq 0 -and (Test-TestBodyComplete)) {
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot '..\..\scripts\guard-due.ps1') `
        update -Guard crash-hang -Repo (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path 2>&1 |
        ForEach-Object { Write-Host "  $_" }
}

Write-Host ''
Write-TestVerdict -Pass $script:pass -Fail $script:fail -Skipped $script:skipped -Label 'crash-hang' -MinPass 31
