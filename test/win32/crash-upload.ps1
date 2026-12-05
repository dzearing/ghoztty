<#
T4090 - crash reports leave the machine: `ghoztty +crash-report --send`.

THE DEFECT. The Windows crash filter (T1355/T2244) writes <stamp>-<pid>.txt
and .dmp into the crash directory, and nothing ever read them anywhere but on
the box that crashed. A crash on any other machine was invisible.

THE FIX, and what this script guards (src/crash/upload.zig, the --send half
of src/cli/crash_report.zig): `+crash-report --send` uploads every report
not yet sent to a Sentry-compatible collector named by a DSN (`--dsn`, else
$GHOZTTY_CRASH_DSN), marks each one that went up with `<stem>.sent`, and
leaves the rest pending. The collector here is a loopback fake that speaks
the two Sentry endpoints the client uses, so nothing leaves this box.

Sections:
  A. no collector configured: nothing is sent, exit 3, every pending report
     is named, and no marker appears - a report is never silently dropped
  B. a send: one multipart POST to /api/<project>/minidump/ carrying the dump
     as upload_file_minidump, the text report as an attachment, the release
     from the report's OWN build line and its build mode; a .sent marker
     records the collector's reply; exit 0
  C. a second send finds nothing to send and opens no connection
  D. the listing marks the sent report and hides the marker file
  E. a collector that answers 500: exit 1, FAILED named, no marker - then a
     healthy collector takes the same report
  F. a text report whose dump was skipped is named as skipped and stays
     pending
  G. a macOS envelope goes to /envelope/ as itself
  H. a DSN that is not a DSN is refused, exit 1, nothing sent

Isolation: XDG_STATE_HOME points the crash directory at a throwaway folder;
only the CLI verb runs (no app window); the fake listens on loopback only.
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

$stateRoot = Join-Path $env:TEMP "ghoztty-t4090-$PID"
$crashDir = Join-Path $stateRoot 'ghostty\crash'
if (Test-Path $stateRoot) { Remove-Item -Recurse -Force $stateRoot }
New-Item -ItemType Directory -Force $crashDir | Out-Null
$savedState = $env:XDG_STATE_HOME
$savedDsn = $env:GHOZTTY_CRASH_DSN
$env:XDG_STATE_HOME = $stateRoot
Remove-Item Env:\GHOZTTY_CRASH_DSN -ErrorAction SilentlyContinue

$script:pass = 0
$script:fail = 0
function Assert([bool]$cond, [string]$label) {
    if ($cond) { $script:pass++; Write-Host "PASS  $label" }
    else { $script:fail++; Write-Host "FAIL  $label" -ForegroundColor Red }
}

$latin1 = [System.Text.Encoding]::GetEncoding(28591)

# A planted Windows report: a fake minidump (MDMP signature + a marker) and a
# text report in windows_report.format's shape.
function New-PlantedReport([string]$Stem, [string]$Build = '9.9.9', [switch]$NoDump) {
    $txt = "Ghoztty crash report`r`nbuild=$Build`r`nmode=ReleaseFast`r`ntime=2026-12-05T00:00:00.000Z`r`npid=1`r`nthread=2`r`ncode=0xC0000005 (access violation)`r`naddress=0x1000`r`nmodule=unknown`r`ndump=$Stem.dmp`r`n"
    [System.IO.File]::WriteAllText((Join-Path $crashDir "$Stem.txt"), $txt, $latin1)
    if (-not $NoDump) {
        $bytes = $latin1.GetBytes("MDMP" + [char]0x93 + [char]0xA7 + [char]0 + [char]0 + "DUMP-MARKER-$Stem" + [char]0xFF + [char]0)
        [System.IO.File]::WriteAllBytes((Join-Path $crashDir "$Stem.dmp"), $bytes)
    }
}

# Runs the CLI with $CliArgs while serving every connection it makes on
# $Listener (when given) with HTTP $Status and $Reply. Returns the exit code,
# stdout, and every request seen (method, target, headers, body as latin-1).
function Invoke-Send([string[]]$CliArgs, $Listener = $null, [int]$Status = 200, [string]$Reply = '{"id":"fakeevent0001"}') {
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
        if ($Listener -and $Listener.Pending()) {
            $client = $Listener.AcceptTcpClient()
            try {
                $client.ReceiveTimeout = 10000
                $ns = $client.GetStream()
                $buf = New-Object System.IO.MemoryStream
                $chunk = New-Object byte[] 65536
                $headerEnd = -1
                $need = -1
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
                $head = if ($headerEnd -ge 0) { $all.Substring(0, $headerEnd) } else { $all }
                $lines = $head -split "`r`n"
                $first = $lines[0] -split ' '
                [void]$requests.Add([pscustomobject]@{
                    Method  = $first[0]
                    Target  = $first[1]
                    Headers = ($lines | Select-Object -Skip 1) -join "`n"
                    Body    = if ($headerEnd -ge 0) { $all.Substring($headerEnd + 4) } else { '' }
                })
                $replyBytes = $latin1.GetBytes($Reply)
                $resp = "HTTP/1.1 $Status X`r`nContent-Type: application/json`r`nContent-Length: $($replyBytes.Length)`r`nConnection: close`r`n`r`n"
                $rb = $latin1.GetBytes($resp)
                $ns.Write($rb, 0, $rb.Length)
                $ns.Write($replyBytes, 0, $replyBytes.Length)
                $ns.Flush()
            } finally { $client.Close() }
            continue
        }
        if ($p.HasExited) { break }
        Start-Sleep -Milliseconds 50
    }
    if (-not $p.HasExited) { try { $p.Kill() } catch {} ; Write-Host "  (cli timed out)" }
    $p.WaitForExit()
    return [pscustomobject]@{
        Code     = $p.ExitCode
        Out      = $outTask.Result
        Err      = $errTask.Result
        Requests = @($requests)
    }
}

$listener = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Loopback, 0)
$listener.Start()
$port = ($listener.LocalEndpoint).Port
$dsn = "http://testkey@127.0.0.1:$port/42"

Reset-TestBody
try {
    $s1 = '20261205T010101Z-111'
    New-PlantedReport -Stem $s1 -Build '1.57.8'

    # ---------------------------------------------------------------- A
    $r = Invoke-Send -CliArgs @('+crash-report', '--send') -Listener $listener
    Assert ($r.Code -eq 3) "A: no collector configured exits 3 (got $($r.Code))"
    Assert ($r.Out -match 'NOT CONFIGURED') "A: says NOT CONFIGURED"
    Assert ($r.Out -match [regex]::Escape("pending $s1")) "A: names the report it left pending"
    Assert ($r.Requests.Count -eq 0) "A: opened no connection ($($r.Requests.Count))"
    Assert (-not (Test-Path (Join-Path $crashDir "$s1.sent"))) "A: wrote no sent marker"

    # ---------------------------------------------------------------- B
    $r = Invoke-Send -CliArgs @('+crash-report', '--send', "--dsn=$dsn") -Listener $listener
    Assert ($r.Code -eq 0) "B: a send to a healthy collector exits 0 (got $($r.Code); out: $($r.Out.Trim()) $($r.Err.Trim()))"
    Assert ($r.Requests.Count -eq 1) "B: exactly one request ($($r.Requests.Count))"
    if ($r.Requests.Count -ge 1) {
        $q = $r.Requests[0]
        Assert ($q.Method -eq 'POST' -and $q.Target -eq '/api/42/minidump/?sentry_key=testkey') "B: POST to the minidump endpoint with the public key ($($q.Method) $($q.Target))"
        Assert ($q.Headers -match '(?im)^content-type:\s*multipart/form-data; boundary=ghoztty-[0-9a-f]{32}\s*$') "B: multipart with a random boundary"
        Assert ($q.Body -match 'name="upload_file_minidump"; filename="20261205T010101Z-111\.dmp"') "B: the dump is upload_file_minidump"
        Assert ($q.Body.Contains("MDMP" + [char]0x93 + [char]0xA7) -and $q.Body.Contains("DUMP-MARKER-$s1" + [char]0xFF)) "B: the dump bytes arrive unaltered"
        Assert ($q.Body -match 'name="report"; filename="20261205T010101Z-111\.txt"' -and $q.Body.Contains("code=0xC0000005 (access violation)")) "B: the text report rides along as an attachment"
        Assert ($q.Body.Contains("name=`"sentry[release]`"`r`n`r`nghoztty-windows@1.57.8`r`n")) "B: the release is the crashed build's (1.57.8), not the sender's"
        Assert ($q.Body.Contains("name=`"sentry[tags][build_mode]`"`r`n`r`nReleaseFast`r`n")) "B: the build mode is tagged"
        Assert ($q.Body.Contains("name=`"sentry[tags][report_kind]`"`r`n`r`ncrash`r`n")) "B: tagged as a crash"
    }
    $marker = Join-Path $crashDir "$s1.sent"
    Assert ((Test-Path $marker) -and ((Get-Content $marker -Raw) -match 'status=200' ) -and ((Get-Content $marker -Raw) -match 'fakeevent0001')) "B: the sent marker records the collector's reply"
    Assert ($r.Out -match "sent $s1") "B: names what it sent"

    # ---------------------------------------------------------------- C
    $r = Invoke-Send -CliArgs @('+crash-report', '--send', "--dsn=$dsn") -Listener $listener
    Assert ($r.Code -eq 0 -and $r.Out -match 'nothing to send') "C: a second send has nothing to send (exit $($r.Code))"
    Assert ($r.Requests.Count -eq 0) "C: and opens no connection ($($r.Requests.Count))"

    # ---------------------------------------------------------------- D
    $listing = (& $cli '+crash-report' 2>$null | Out-String)
    Assert ($listing -match [regex]::Escape("$s1.dmp") + ' \([^)]*, sent\)') "D: the listing marks the sent dump"
    Assert ($listing -notmatch [regex]::Escape("$s1.sent")) "D: the marker file is not listed as a report"

    # ---------------------------------------------------------------- E
    $s2 = '20261205T020202Z-222'
    New-PlantedReport -Stem $s2
    $r = Invoke-Send -CliArgs @('+crash-report', '--send', "--dsn=$dsn") -Listener $listener -Status 500 -Reply 'boom'
    Assert ($r.Code -eq 1) "E: a 500 from the collector exits 1 (got $($r.Code))"
    Assert ($r.Out -match "FAILED ${s2}: collector answered HTTP 500") "E: names the failure"
    Assert (-not (Test-Path (Join-Path $crashDir "$s2.sent"))) "E: no marker for a failed send"
    $env:GHOZTTY_CRASH_DSN = $dsn
    $r = Invoke-Send -CliArgs @('+crash-report', '--send') -Listener $listener
    Remove-Item Env:\GHOZTTY_CRASH_DSN -ErrorAction SilentlyContinue
    Assert ($r.Code -eq 0 -and (Test-Path (Join-Path $crashDir "$s2.sent"))) "E: the retry (DSN from GHOZTTY_CRASH_DSN) sends it (exit $($r.Code))"
    Assert ($r.Requests.Count -eq 1 -and $r.Requests[0].Body.Contains("ghoztty-windows@9.9.9")) "E: only the pending report went up"

    # ---------------------------------------------------------------- F
    $s3 = '20261205T030303Z-333'
    New-PlantedReport -Stem $s3 -NoDump
    $r = Invoke-Send -CliArgs @('+crash-report', '--send', "--dsn=$dsn") -Listener $listener
    Assert ($r.Out -match "skipped ${s3}: no minidump") "F: a dump-less report is named as skipped"
    Assert ($r.Requests.Count -eq 0 -and -not (Test-Path (Join-Path $crashDir "$s3.sent"))) "F: and stays pending, unsent"
    Remove-Item (Join-Path $crashDir "$s3.txt")

    # ---------------------------------------------------------------- G
    $env1 = '{"event_id":"0123456789abcdef0123456789abcdef"}' + "`n" + '{"type":"event"}' + "`n" + '{"level":"fatal"}' + "`n"
    [System.IO.File]::WriteAllText((Join-Path $crashDir 'mac-uuid-1.ghosttycrash'), $env1, $latin1)
    $r = Invoke-Send -CliArgs @('+crash-report', '--send', "--dsn=$dsn") -Listener $listener
    Assert ($r.Code -eq 0 -and $r.Requests.Count -eq 1) "G: the envelope is sent (exit $($r.Code), $($r.Requests.Count) request(s))"
    if ($r.Requests.Count -ge 1) {
        $q = $r.Requests[0]
        Assert ($q.Target -eq '/api/42/envelope/?sentry_key=testkey') "G: to the envelope endpoint ($($q.Target))"
        Assert ($q.Headers -match '(?im)^content-type:\s*application/x-sentry-envelope') "G: as application/x-sentry-envelope"
        Assert ($q.Body -eq $env1) "G: byte for byte as written"
    }
    Assert (Test-Path (Join-Path $crashDir 'mac-uuid-1.sent')) "G: marked sent"

    # ---------------------------------------------------------------- H
    New-PlantedReport -Stem '20261205T040404Z-444'
    $r = Invoke-Send -CliArgs @('+crash-report', '--send', '--dsn=not-a-dsn') -Listener $listener
    Assert ($r.Code -eq 1 -and $r.Out -match 'not a valid Sentry DSN') "H: an invalid DSN is refused (exit $($r.Code))"
    Assert ($r.Requests.Count -eq 0) "H: nothing was sent"

    Complete-TestBody
} finally {
    $listener.Stop()
    $env:XDG_STATE_HOME = $savedState
    if ($null -ne $savedDsn) { $env:GHOZTTY_CRASH_DSN = $savedDsn }
    Remove-Item -Recurse -Force $stateRoot -ErrorAction SilentlyContinue
}

# --- stamp (T783) ----------------------------------------------------------
if ($script:fail -eq 0 -and (Test-TestBodyComplete)) {
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot '..\..\scripts\guard-due.ps1') `
        update -Guard crash-upload -Repo (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path 2>&1 |
        ForEach-Object { Write-Host "  $_" }
}

Write-Host ''
Write-TestVerdict -Pass $script:pass -Fail $script:fail -Label 'crash-upload' -MinPass 25
