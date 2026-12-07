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
  I. a dump the send cannot parse is never sent (T4102)
  P. T4107 - the relay is a collector: the real relay binary, built from
     relay/ with CRASH_INGEST_KEY set, takes the real client's send on a
     loopback port, stores dump + text + meta under the id it replies with,
     and refuses a wrong key (the report stays pending)

T4103 - the same reports go up on their own, from the NEXT launch (the app on
the background test desktop, a crash planted in a private exit ledger):
  J. crash-reports = always, after a crash: the launch sends the pending
     report in the background - the fake gets the same minidump POST - and
     marks it sent
  K. crash-reports = never: the launch decides nothing, opens no connection
  L. crash-reports = ask (the default): the launch asks - the crash balloon
     says "Click to send the crash report." - and sends nothing unanswered
  M. ask, answered Don't Send: a .declined marker, nothing sent, and a later
     `always` launch still never sends that report
  N. ask, answered Always Send: crash-reports = always lands in the config
     file and the report goes up
  O. always after a CLEAN exit still sends what is pending (the retry path)
The dialog itself is answered through the Debug-only GHOZTTY_CRASH_ASK_ANSWER
seam, so no input desktop is needed.

T4113 - Report a Problem (Help menu / palette), the user-initiated send:
  Q. the debug-only `report-problem` IPC seam (what the note dialog's Send
     ends in) writes a kind=feedback report with the note and no dump, and
     sends it - to the ENVELOPE endpoint, as an event tagged
     report_kind=feedback whose message is the note, with the text report
     and log tail attached and no account name anywhere - together with a
     crash report that was still pending; with no collector the report is
     kept, named in the log, and a later `+crash-report --send` carries it

T4102 also rides on B: the planted dump is a real minimal minidump, and what
arrives has the "screen" text outside every module zeroed, the in-module code
bytes intact, the account name overwritten in the UTF-16 module path and
replaced by <user> in the text report and the log tail (the third
attachment), while the files on disk keep what was written.

Isolation: XDG_STATE_HOME points the crash directory at a throwaway folder;
A-I run only the CLI verb, J-O run the app on the background test desktop
with a private LOCALAPPDATA and XDG_CONFIG_HOME; the fake listens on
loopback only.
#>
# @log-sink-literal - the planted <stem>.log fixture copies the crash filter's section header, which names the sink literally; nothing reads a real log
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
# T4103's launches: a private LOCALAPPDATA (the exit ledger that says "the run
# before this one crashed", and the config backups) and a private config home
# (where "Always Send" writes crash-reports = always), so no other debug
# launch on the box can clear the planted crash and nothing touches a real
# config.
$savedLocalAppData = $env:LOCALAPPDATA
$savedConfigHome = $env:XDG_CONFIG_HOME
$env:LOCALAPPDATA = Join-Path $stateRoot 'localappdata'
$env:XDG_CONFIG_HOME = Join-Path $stateRoot 'config'
New-Item -ItemType Directory -Force (Join-Path $env:LOCALAPPDATA 'ghoztty'), (Join-Path $env:XDG_CONFIG_HOME 'ghostty') | Out-Null
$ledgerPath = Join-Path $env:LOCALAPPDATA 'ghoztty\exit-log-debug.txt'
$configPath = Join-Path $env:XDG_CONFIG_HOME 'ghostty\config-debug.ghostty'
# Its own app pipe, so a launch never joins another debug instance on the box.
$savedPipeSuffix = $env:GHOZTTY_PIPE_SUFFIX
$env:GHOZTTY_PIPE_SUFFIX = "-t4103send$PID"
. (Join-Path $PSScriptRoot 'lib\CleanSlate.ps1')
. (Join-Path $PSScriptRoot 'lib\TestDesktop.ps1')
. (Join-Path $PSScriptRoot 'lib\PaneCapture.ps1')

$script:pass = 0
$script:fail = 0
$script:skipped = 0
function Assert([bool]$cond, [string]$label) {
    if ($cond) { $script:pass++; Write-Host "PASS  $label" }
    else { $script:fail++; Write-Host "FAIL  $label" -ForegroundColor Red }
}

$latin1 = [System.Text.Encoding]::GetEncoding(28591)

# A planted Windows report: a fake minidump (MDMP signature + a marker) and a
# text report in windows_report.format's shape.
#
# T4102: the dump is a real (minimal) minidump, because the send now redacts
# it and refuses one it cannot parse. One module - ghoztty.exe under the
# user's own profile path, named as UTF-16 the way dbghelp writes it - and two
# captured memory ranges: code bytes INSIDE the module (kept as they are) and
# a range outside every module holding "screen" text (zeroed by the send).
$user = $env:USERNAME
function New-PlantedReport([string]$Stem, [string]$Build = '9.9.9', [switch]$NoDump, [switch]$WithLog) {
    $txt = "Ghoztty crash report`r`nbuild=$Build`r`nmode=ReleaseFast`r`ntime=2026-12-05T00:00:00.000Z`r`npid=1`r`nthread=2`r`ncode=0xC0000005 (access violation)`r`naddress=0x1000`r`nmodule=C:\Users\$user\AppData\Local\Programs\Ghoztty\ghoztty.exe+0x1000`r`ndump=$Stem.dmp`r`n"
    if ($WithLog) { $txt += "log=$Stem.log`r`n" }
    [System.IO.File]::WriteAllText((Join-Path $crashDir "$Stem.txt"), $txt, $latin1)
    if ($WithLog) {
        $log = "== ghoztty.log (last 120 bytes) ==`r`ninfo(ipc): listening on \\.\pipe\ghoztty-$user`r`nLOG-TAIL-$Stem`r`n== exit-log.txt (40 bytes) ==`r`npid=1 event=crash code=0xC0000005`r`n"
        [System.IO.File]::WriteAllText((Join-Path $crashDir "$Stem.log"), $log, $latin1)
    }
    if (-not $NoDump) {
        $b = New-Object byte[] 1024
        function Put32([int]$o, [uint32]$v) { [BitConverter]::GetBytes($v).CopyTo($b, $o) }
        function Put64([int]$o, [uint64]$v) { [BitConverter]::GetBytes($v).CopyTo($b, $o) }
        $base = [uint64]140694538682368   # 0x7FF600000000
        $latin1.GetBytes("MDMP").CopyTo($b, 0)
        $b[4] = 0x93; $b[5] = 0xA7
        Put32 8 2; Put32 12 32
        Put32 32 4; Put32 36 112; Put32 40 64      # ModuleListStream
        Put32 44 5; Put32 48 36; Put32 52 176      # MemoryListStream
        Put32 64 1; Put64 68 $base; Put32 76 1048576; Put32 88 400
        Put32 176 2
        Put64 180 ([uint64]2130303778816); Put32 188 32; Put32 192 256   # heap 0x1F000000000
        Put64 196 ($base + 4096); Put32 204 32; Put32 208 300            # code inside the module
        $latin1.GetBytes(('SCREEN-SECRET-' + $Stem).PadRight(32, 'x').Substring(0, 32)).CopyTo($b, 256)
        $latin1.GetBytes(("DUMP-MARKER-$Stem").PadRight(32, 'y').Substring(0, 32)).CopyTo($b, 300)
        $path = "C:\Users\$user\AppData\Local\Programs\Ghoztty\ghoztty.exe"
        Put32 400 ($path.Length * 2)
        [System.Text.Encoding]::Unicode.GetBytes($path).CopyTo($b, 404)
        [System.IO.File]::WriteAllBytes((Join-Path $crashDir "$Stem.dmp"), $b)
    }
}
function U16([string]$s) { ($s.ToCharArray() | ForEach-Object { [string]$_ + [char]0 }) -join '' }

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
            [void]$requests.Add((Receive-Request -Listener $Listener -Status $Status -Reply $Reply))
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

# Accepts ONE pending connection on $Listener, answers it with HTTP $Status
# and $Reply, and returns what was asked (method, target, headers, body as
# latin-1). Shared by the CLI sections and the app-launch ones (T4103).
function Receive-Request($Listener, [int]$Status = 200, [string]$Reply = '{"id":"fakeevent0001"}') {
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
                $req = [pscustomobject]@{
                    Method  = $first[0]
                    Target  = $first[1]
                    Headers = ($lines | Select-Object -Skip 1) -join "`n"
                    Body    = if ($headerEnd -ge 0) { $all.Substring($headerEnd + 4) } else { '' }
                }
                $replyBytes = $latin1.GetBytes($Reply)
                $resp = "HTTP/1.1 $Status X`r`nContent-Type: application/json`r`nContent-Length: $($replyBytes.Length)`r`nConnection: close`r`n`r`n"
                $rb = $latin1.GetBytes($resp)
                $ns.Write($rb, 0, $rb.Length)
                $ns.Write($replyBytes, 0, $replyBytes.Length)
                $ns.Flush()
            } finally { $client.Close() }
            return $req
}

# T4103: launch the app (background test desktop) with crash-reports =
# $Setting, after a planted crash when -AfterCrash, and serve the fake
# collector until the launch's sender says it is done (or, for a launch that
# decides not to send, for a settle window after the decision). Returns the
# decision line, the balloon line, every request, and the log text.
function Invoke-LaunchSend([string]$Tag, [string]$Setting, [switch]$AfterCrash, [string]$Answer = '') {
    if ($AfterCrash) {
        $ts = [DateTime]::UtcNow.ToString("yyyy-MM-ddTHH:mm:ss.fffZ")
        Add-Content -LiteralPath $ledgerPath -Value "$ts pid=4242 event=crash code=0xC0000005 addr=0x7ffb00001234" -Encoding ASCII
    }
    $env:GHOZTTY_CRASH_DSN = $dsn
    $env:GHOZTTY_CRASH_SEND_DELAY_MS = '200'
    if ($Answer) { $env:GHOZTTY_CRASH_ASK_ANSWER = $Answer } else { Remove-Item Env:\GHOZTTY_CRASH_ASK_ANSWER -ErrorAction SilentlyContinue }
    $errFile = Join-Path $stateRoot "launch-$Tag.err"
    $requests = New-Object System.Collections.ArrayList
    $decide = ''; $balloon = ''; $done = $false
    try {
        $h = Start-OnTestDesktop -Exe $exe -StdErr $errFile -Arguments @(
            '--background=#101014', '--session-persistence=false', "--crash-reports=$Setting")
        if ($h.Process) { $null = $h.Process.Handle }
        $deadline = (Get-Date).AddSeconds(45)
        $quietUntil = $null
        while ((Get-Date) -lt $deadline) {
            if ($listener.Pending()) { [void]$requests.Add((Receive-Request -Listener $listener)); continue }
            if (Test-Path -LiteralPath $errFile) {
                $text = Get-Content -LiteralPath $errFile -Raw -ErrorAction SilentlyContinue
                if (-not $decide -and $text -match '(crash-send: decide [^\r\n]*)') { $decide = $Matches[1] }
                if (-not $balloon -and $text -match '(crash-reopen: notice shown=[^\r\n]*)') { $balloon = $Matches[1] }
                if ($text -match 'crash-send: done ') { $done = $true }
            }
            if ($done) { break }
            # A launch that will not send: give a stray connection 3s to show up.
            if ($decide -and $decide -notmatch 'action=send' -and -not ($Answer -in @('send', 'always'))) {
                if (-not $quietUntil) { $quietUntil = (Get-Date).AddSeconds(3) }
                if ((Get-Date) -gt $quietUntil) { break }
            }
            Start-Sleep -Milliseconds 100
        }
    } finally {
        [void](Stop-RepoGhoztty -Exe $exe -SettleMs 500)
        Remove-Item Env:\GHOZTTY_CRASH_DSN, Env:\GHOZTTY_CRASH_SEND_DELAY_MS, Env:\GHOZTTY_CRASH_ASK_ANSWER -ErrorAction SilentlyContinue
    }
    $log = if (Test-Path -LiteralPath $errFile) { Get-Content -LiteralPath $errFile -Raw } else { '' }
    return [pscustomobject]@{ Decide = $decide; Balloon = $balloon; Done = $done; Requests = @($requests); Log = $log }
}

# T4113: launch the app (crash-reports = never, so the launch sends nothing),
# wait for it to come up, file a problem report through the debug-only
# `report-problem` IPC seam - what the dialog's Send ends in - and serve the
# fake collector until the sender is done. -NoDsn launches with no collector.
function Invoke-ProblemReport([string]$Tag, [string]$Note, [switch]$NoDsn) {
    if ($NoDsn) { Remove-Item Env:\GHOZTTY_CRASH_DSN -ErrorAction SilentlyContinue } else { $env:GHOZTTY_CRASH_DSN = $dsn }
    $errFile = Join-Path $stateRoot "launch-$Tag.err"
    $requests = New-Object System.Collections.ArrayList
    $reply = $null; $replyText = ''
    try {
        $h = Start-OnTestDesktop -Exe $exe -StdErr $errFile -Arguments @(
            '--background=#101014', '--session-persistence=false', '--crash-reports=never')
        if ($h.Process) { $null = $h.Process.Handle }
        $deadline = (Get-Date).AddSeconds(30)
        while ((Get-Date) -lt $deadline) {
            $text = if (Test-Path -LiteralPath $errFile) { Get-Content -LiteralPath $errFile -Raw -ErrorAction SilentlyContinue } else { '' }
            if ($text -match 'crash-send: decide ') { break }
            Start-Sleep -Milliseconds 100
        }
        $deadline = (Get-Date).AddSeconds(20)
        while (-not $reply -and (Get-Date) -lt $deadline) {
            $reply = Invoke-GhozttyIpc -Action 'report-problem' -Arguments @("--note=$Note")
            if (-not $reply) { Start-Sleep -Milliseconds 250 }
        }
        if ($reply) { $replyText = ($reply | ConvertTo-Json -Compress -Depth 5) }
        $deadline = (Get-Date).AddSeconds(45)
        $quietUntil = (Get-Date).AddSeconds(3)
        while ((Get-Date) -lt $deadline) {
            if ($listener.Pending()) { [void]$requests.Add((Receive-Request -Listener $listener)); continue }
            $text = if (Test-Path -LiteralPath $errFile) { Get-Content -LiteralPath $errFile -Raw -ErrorAction SilentlyContinue } else { '' }
            if ($text -match 'crash-send: done ') { break }
            if ((-not $reply -or -not $reply.data.sending) -and (Get-Date) -gt $quietUntil) { break }
            Start-Sleep -Milliseconds 100
        }
    } finally {
        [void](Stop-RepoGhoztty -Exe $exe -SettleMs 500)
        Remove-Item Env:\GHOZTTY_CRASH_DSN -ErrorAction SilentlyContinue
    }
    $log = if (Test-Path -LiteralPath $errFile) { Get-Content -LiteralPath $errFile -Raw } else { '' }
    return [pscustomobject]@{ Reply = $reply; ReplyText = $replyText; Requests = @($requests); Log = $log }
}

$listener = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Loopback, 0)
$listener.Start()
$port = ($listener.LocalEndpoint).Port
$dsn = "http://testkey@127.0.0.1:$port/42"

Reset-TestBody
try {
    $s1 = '20261205T010101Z-111'
    New-PlantedReport -Stem $s1 -Build '1.57.8' -WithLog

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
        Assert ($q.Body.Contains("MDMP" + [char]0x93 + [char]0xA7) -and $q.Body.Contains("DUMP-MARKER-$s1")) "B: the dump arrives as a minidump, its in-module code bytes intact"
        Assert ($q.Body -match 'name="report"; filename="20261205T010101Z-111\.txt"' -and $q.Body.Contains("code=0xC0000005 (access violation)")) "B: the text report rides along as an attachment"
        # T4102: redaction and scrubbing, on the wire.
        Assert (-not $q.Body.Contains('SCREEN-SECRET')) 'B: text in captured memory outside every module is zeroed before sending (T4102)'
        Assert ($q.Body.Contains((U16 "C:\Users\$('_' * $user.Length)\AppData"))) 'B: the dump module path arrives with the account name overwritten in place (T4102)'
        Assert (-not $q.Body.Contains((U16 "\Users\$user\"))) "B: the account name ($user) is in no UTF-16 path of the dump (T4102)"
        Assert ($q.Body.Contains('module=C:\Users\<user>\AppData')) 'B: the text report names the module path as \Users\<user> (T4102)'
        Assert ($q.Body -match 'name="log"; filename="20261205T010101Z-111\.log"' -and $q.Body.Contains("LOG-TAIL-$s1")) 'B: the log tail rides along as a third attachment (T4102)'
        Assert ($q.Body.Contains('\\.\pipe\ghoztty-<user>')) 'B: the log tail names the pipe as ghoztty-<user> (T4102)'
        Assert ($q.Body -notmatch ('(?i)(?<![A-Za-z0-9_])' + [regex]::Escape($user) + '(?![A-Za-z0-9_])')) "B: the account name ($user) appears nowhere in the payload as a word (T4102)"
        Assert ($q.Body.Contains("name=`"sentry[release]`"`r`n`r`nghoztty-windows@1.57.8`r`n")) "B: the release is the crashed build's (1.57.8), not the sender's"
        Assert ($q.Body.Contains("name=`"sentry[tags][build_mode]`"`r`n`r`nReleaseFast`r`n")) "B: the build mode is tagged"
        Assert ($q.Body.Contains("name=`"sentry[tags][report_kind]`"`r`n`r`ncrash`r`n")) "B: tagged as a crash"
    }
    # The copies on disk are the user's own and keep the name and the text.
    Assert ((Get-Content (Join-Path $crashDir "$s1.txt") -Raw).Contains("\Users\$user\")) 'B: the report on disk is left as written (T4102)'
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
    Remove-Item (Join-Path $crashDir '20261205T040404Z-444.*')

    # ---------------------------------------------------------------- I
    # T4102: a dump the send cannot parse cannot be redacted, so it never
    # goes up - it is named and stays pending.
    $s5 = '20261205T050505Z-555'
    New-PlantedReport -Stem $s5
    $bad = [System.IO.File]::ReadAllBytes((Join-Path $crashDir "$s5.dmp"))
    [BitConverter]::GetBytes([uint32]1073741824).CopyTo($bad, 192)   # heap range rva far past the end
    [System.IO.File]::WriteAllBytes((Join-Path $crashDir "$s5.dmp"), $bad)
    $r = Invoke-Send -CliArgs @('+crash-report', '--send', "--dsn=$dsn") -Listener $listener
    Assert ($r.Out -match "skipped ${s5}: the minidump could not be redacted") "I: a dump that cannot be redacted is named as skipped (T4102) ($($r.Out.Trim()))"
    Assert ($r.Requests.Count -eq 0 -and -not (Test-Path (Join-Path $crashDir "$s5.sent"))) 'I: and is never sent (T4102)'
    Remove-Item (Join-Path $crashDir "$s5.*")

    # ---------------------------------------------------------------- P
    # T4107: the relay IS a collector. The real relay binary (built from
    # relay/ into the throwaway state root) with CRASH_INGEST_KEY set, on a
    # loopback port, receives the real client's send: 200, the reply's id in
    # the .sent marker, and the report on the relay's disk as minidump.dmp +
    # the text attachment + meta.json carrying the release field.
    $go = Get-Command go -ErrorAction SilentlyContinue
    if (-not $go) {
        $script:skipped++
        Write-Host 'SKIP  P: no Go toolchain on PATH, so the relay cannot be built here'
    } else {
        $relayExe = Join-Path $stateRoot 'relay-t4107.exe'
        Push-Location (Join-Path $repo 'relay')
        $buildOut = & $go.Source build -o $relayExe . 2>&1
        Pop-Location
        Assert (Test-Path $relayExe) "P: the relay builds ($buildOut)"
        $probe = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Loopback, 0)
        $probe.Start(); $rport = $probe.LocalEndpoint.Port; $probe.Stop()
        $relayState = Join-Path $stateRoot 'relay-state'
        $relayCrash = Join-Path $stateRoot 'relay-crash'
        New-Item -ItemType Directory -Force $relayState | Out-Null
        $envSaved = @{}
        $relayEnv = @{
            LISTEN_ADDR = "127.0.0.1:$rport"; METRICS_ADDR = 'off'; STATE_DIR = $relayState
            CRASH_INGEST_KEY = 'relaykey4107'; CRASH_INGEST_PROJECT = '7'; CRASH_DIR = $relayCrash
            DEV_AUTH = 'true'; DEV_CLIENT_TOKEN = 'unused-t4107'; DEV_EMAIL = 't4107@example.invalid'
        }
        foreach ($k in $relayEnv.Keys) { $envSaved[$k] = [Environment]::GetEnvironmentVariable($k); [Environment]::SetEnvironmentVariable($k, $relayEnv[$k]) }
        $relayLog = Join-Path $stateRoot 'relay-t4107.log'
        $relay = Start-Process -FilePath $relayExe -PassThru -WindowStyle Hidden -RedirectStandardError $relayLog -RedirectStandardOutput "$relayLog.out"
        $null = $relay.Handle
        foreach ($k in $relayEnv.Keys) { [Environment]::SetEnvironmentVariable($k, $envSaved[$k]) }
        try {
            $up = $false
            $deadline = (Get-Date).AddSeconds(30)
            while (-not $up -and (Get-Date) -lt $deadline -and -not $relay.HasExited) {
                try { $up = ((Invoke-WebRequest -UseBasicParsing -Uri "http://127.0.0.1:$rport/healthz" -TimeoutSec 2).StatusCode -eq 200) } catch { Start-Sleep -Milliseconds 200 }
            }
            Assert $up "P: the relay answers /healthz on loopback port $rport"
            if ($up) {
                $sp = '20261205T060606Z-666'
                New-PlantedReport -Stem $sp -Build '1.57.20'
                $r = Invoke-Send -CliArgs @('+crash-report', '--send', "--dsn=http://relaykey4107@127.0.0.1:$rport/7")
                Assert ($r.Code -eq 0 -and $r.Out -match "sent $sp") "P: the send to the relay succeeds (exit $($r.Code): $($r.Out.Trim()))"
                $marker = Join-Path $crashDir "$sp.sent"
                $mtext = if (Test-Path $marker) { Get-Content $marker -Raw } else { '' }
                $rid = if ($mtext -match '"id":"([0-9a-f]{32})"') { $Matches[1] } else { '' }
                Assert ($mtext -match 'status=200' -and $rid) "P: the .sent marker records the relay's event id ($($mtext.Trim() -replace '\s+', ' '))"
                $stored = @(Get-ChildItem -Directory -Path (Join-Path $relayCrash '*') -ErrorAction SilentlyContinue | ForEach-Object { Get-ChildItem -Directory $_.FullName } | Where-Object { $_.Name -eq $rid })
                Assert ($stored.Count -eq 1) "P: the relay stored the report under that id ($($stored.Count))"
                if ($stored.Count -eq 1) {
                    $dmp = Join-Path $stored[0].FullName 'minidump.dmp'
                    $head = if (Test-Path $dmp) { $latin1.GetString([System.IO.File]::ReadAllBytes($dmp), 0, 4) } else { '' }
                    Assert ($head -eq 'MDMP') "P: minidump.dmp is a minidump ($head)"
                    Assert (Test-Path (Join-Path $stored[0].FullName 'attachment-report.txt')) 'P: the text report arrived as an attachment'
                    $meta = Get-Content (Join-Path $stored[0].FullName 'meta.json') -Raw
                    Assert ($meta -match 'ghoztty-windows@1\.57\.20') 'P: meta.json carries the release the report names'
                }
                # Negative control: the wrong key is refused and nothing is marked.
                $sq = '20261205T070707Z-777'
                New-PlantedReport -Stem $sq
                $r = Invoke-Send -CliArgs @('+crash-report', '--send', "--dsn=http://wrongkey@127.0.0.1:$rport/7")
                Assert ($r.Code -eq 1 -and -not (Test-Path (Join-Path $crashDir "$sq.sent"))) "P: a wrong key is refused by the relay and the report stays pending (exit $($r.Code))"
                Remove-Item (Join-Path $crashDir "$sp.*"), (Join-Path $crashDir "$sq.*") -ErrorAction SilentlyContinue
            }
        } finally {
            if (-not $relay.HasExited) { try { $relay.Kill() } catch {} }
            $relay.WaitForExit(5000) | Out-Null
        }
    }

    # T4103 from here on: the launch sends. Every earlier report is sent or
    # gone, so each section plants exactly the one it is about.
    Stop-RepoGhoztty -Exe $exe -SettleMs 500 | Out-Null
    $td = New-TestDesktop
    Start-TestForegroundWatch
    try {
        # ------------------------------------------------------------ J
        $sj = '20261205T060606Z-666'
        New-PlantedReport -Stem $sj -Build '1.57.9'
        $j = Invoke-LaunchSend -Tag 'J' -Setting 'always' -AfterCrash
        Assert ($j.Decide -match 'setting=always crashed=true pending=1 configured=true action=send') "J: always after a crash decides to send ($($j.Decide))"
        Assert ($j.Requests.Count -eq 1) "J: the launch sent one request in the background ($($j.Requests.Count))"
        if ($j.Requests.Count -ge 1) {
            $q = $j.Requests[0]
            Assert ($q.Target -eq '/api/42/minidump/?sentry_key=testkey') "J: to the minidump endpoint ($($q.Target))"
            Assert ($q.Body -match 'name="upload_file_minidump"' -and $q.Body -match 'ghoztty-windows@1\.57\.9') 'J: the same minidump POST the manual send makes, with the crashed build as the release'
        }
        Assert ((Test-Path (Join-Path $crashDir "$sj.sent")) -and $j.Log -match "crash-send: sent $sj") 'J: marked sent and logged'
        Assert ($j.Log -match 'crash-send: done sent=1 failed=0') 'J: the sender finished clean'

        # ------------------------------------------------------------ K
        $sk = '20261205T070707Z-777'
        New-PlantedReport -Stem $sk
        $k = Invoke-LaunchSend -Tag 'K' -Setting 'never' -AfterCrash
        Assert ($k.Decide -match 'setting=never crashed=true pending=1 .*action=nothing') "K: never decides nothing ($($k.Decide))"
        Assert ($k.Requests.Count -eq 0 -and -not (Test-Path (Join-Path $crashDir "$sk.sent"))) 'K: and opens no connection'
        Assert ($k.Balloon -match 'Click to see the crash report\.') "K: the crash balloon still offers the report ($($k.Balloon))"

        # ------------------------------------------------------------ L
        $l = Invoke-LaunchSend -Tag 'L' -Setting 'ask' -AfterCrash
        Assert ($l.Decide -match 'setting=ask crashed=true pending=1 .*action=ask') "L: ask after a crash asks ($($l.Decide))"
        Assert ($l.Balloon -match 'body="It crashed a moment ago and was reopened\. Click to send the crash report\."') "L: the balloon offers the send ($($l.Balloon))"
        Assert ($l.Requests.Count -eq 0 -and -not (Test-Path (Join-Path $crashDir "$sk.sent"))) 'L: unanswered, nothing is sent'
        Assert (-not (Test-Path (Join-Path $crashDir "$sk.declined"))) 'L: and nothing is declined'

        # ------------------------------------------------------------ M
        $m = Invoke-LaunchSend -Tag 'M' -Setting 'ask' -AfterCrash -Answer 'decline'
        Assert ($m.Log -match "crash-send: declined $sk") "M: Don't Send declines the pending report"
        Assert ((Test-Path (Join-Path $crashDir "$sk.declined")) -and $m.Requests.Count -eq 0) 'M: a .declined marker, nothing sent'
        $m2 = Invoke-LaunchSend -Tag 'M2' -Setting 'always' -AfterCrash
        Assert ($m2.Decide -match 'setting=always crashed=true pending=0 .*action=nothing') "M: a later always launch does not count the declined report ($($m2.Decide))"
        Assert ($m2.Requests.Count -eq 0 -and -not (Test-Path (Join-Path $crashDir "$sk.sent"))) 'M: and never sends it'

        # ------------------------------------------------------------ N
        $sn = '20261205T080808Z-888'
        New-PlantedReport -Stem $sn
        $n = Invoke-LaunchSend -Tag 'N' -Setting 'ask' -AfterCrash -Answer 'always'
        $cfg = if (Test-Path $configPath) { Get-Content $configPath -Raw } else { '' }
        Assert ($cfg -match '(?m)^\s*crash-reports\s*=\s*always\s*$') "N: Always Send writes crash-reports = always to the config file"
        Assert ($n.Requests.Count -eq 1 -and (Test-Path (Join-Path $crashDir "$sn.sent"))) "N: and sends the report ($($n.Requests.Count) request(s))"

        # ------------------------------------------------------------ O
        $so = '20261205T090909Z-999'
        New-PlantedReport -Stem $so
        $o = Invoke-LaunchSend -Tag 'O' -Setting 'always'
        Assert ($o.Decide -match 'setting=always crashed=false pending=1 configured=true action=send') "O: always after a clean exit still sends what is pending ($($o.Decide))"
        Assert ($o.Requests.Count -eq 1 -and (Test-Path (Join-Path $crashDir "$so.sent"))) 'O: and it goes up'

        # ------------------------------------------------------------ Q
        # T4113: Report a Problem. crash-reports = never, so the launch itself
        # sends nothing and every request below is the report's own send.
        $sq = '20261205T101010Z-1010'
        New-PlantedReport -Stem $sq -Build '1.57.30'
        $user = $env:USERNAME
        $note = "the tab froze while $user was typing"
        $q = Invoke-ProblemReport -Tag 'Q' -Note $note
        Assert ($q.Reply -and $q.Reply.success) "Q: the report-problem seam answers success ($($q.ReplyText))"
        $qstem = if ($q.Reply -and $q.Reply.data) { [string]$q.Reply.data.stem } else { '' }
        Assert ($qstem -match '-report1$' -and $q.Reply.data.sending) "Q: a problem report was written and is sending (stem=$qstem)"
        $qtxt = Join-Path $crashDir "$qstem.txt"
        $qdisk = if ($qstem -and (Test-Path $qtxt)) { Get-Content -LiteralPath $qtxt -Raw } else { '' }
        Assert ($qdisk -match '(?m)^kind=feedback\r?$' -and $qdisk -match [regex]::Escape("note=$note")) 'Q: the report on disk says kind=feedback and keeps the note as typed'
        Assert (-not (Test-Path (Join-Path $crashDir "$qstem.dmp"))) 'Q: and has no dump'
        $env1 = @($q.Requests | Where-Object { $_.Target -eq '/api/42/envelope/?sentry_key=testkey' })
        $dmp1 = @($q.Requests | Where-Object { $_.Target -eq '/api/42/minidump/?sentry_key=testkey' })
        Assert ($env1.Count -eq 1) "Q: the problem report goes to the envelope endpoint ($($env1.Count) of $($q.Requests.Count) request(s))"
        Assert ($dmp1.Count -eq 1 -and $dmp1[0].Body -match 'ghoztty-windows@1\.57\.30') 'Q: the pending crash report goes up with it'
        if ($env1.Count -eq 1) {
            $b = $env1[0].Body
            Assert ($b -match '"type":"event"' -and $b -match '"report_kind":"feedback"') 'Q: as an event tagged report_kind=feedback'
            Assert ($b -match [regex]::Escape('"formatted":"the tab froze while <user> was typing"')) 'Q: the note is the event message, account name taken out'
            Assert ($b -match '"type":"attachment"' -and $b -match [regex]::Escape("`"filename`":`"$qstem.txt`"")) 'Q: the text report rides as an attachment'
            Assert ($b -match [regex]::Escape("`"filename`":`"$qstem.log`"") -and $b -match '== ') 'Q: and so does the log tail'
            Assert ($b -cnotmatch [regex]::Escape($user)) "Q: no account name anywhere in the payload"
        }
        Assert ((Test-Path (Join-Path $crashDir "$qstem.sent")) -and (Test-Path (Join-Path $crashDir "$sq.sent"))) 'Q: both are marked sent'
        Assert ($q.Log -match 'crash-send: done sent=2 failed=0') "Q: the sender finished clean"

        # No collector: the report is kept and named, nothing is sent.
        $q2 = Invoke-ProblemReport -Tag 'Q2' -Note '' -NoDsn
        $q2stem = if ($q2.Reply -and $q2.Reply.data) { [string]$q2.Reply.data.stem } else { '' }
        Assert ($q2stem -and -not $q2.Reply.data.sending) "Q: with no collector the report is saved and not sent (stem=$q2stem)"
        Assert ($q2.Requests.Count -eq 0 -and $q2stem -and (Test-Path (Join-Path $crashDir "$q2stem.txt")) -and -not (Test-Path (Join-Path $crashDir "$q2stem.sent"))) 'Q: no connection, the report stays pending'
        Assert ($q2.Log -match "crash-send: report a problem saved $([regex]::Escape($q2stem)); no collector configured") 'Q: and the log says why'
        # A blank note still files: the CLI send carries it under the fixed message.
        $r = Invoke-Send -CliArgs @('+crash-report', '--send', "--dsn=$dsn") -Listener $listener
        $env2 = @($r.Requests | Where-Object { $_.Target -like '/api/42/envelope/*' })
        Assert ($r.Code -eq 0 -and $env2.Count -eq 1 -and $env2[0].Body -match [regex]::Escape('"formatted":"Problem report (no note)"')) "Q: +crash-report --send sends a saved problem report too (exit $($r.Code))"
    } finally {
        Stop-TestForegroundWatch | Out-Null
        Remove-TestDesktop
    }

    Complete-TestBody
} finally {
    $listener.Stop()
    $env:XDG_STATE_HOME = $savedState
    $env:LOCALAPPDATA = $savedLocalAppData
    if ($null -ne $savedPipeSuffix) { $env:GHOZTTY_PIPE_SUFFIX = $savedPipeSuffix } else { Remove-Item Env:\GHOZTTY_PIPE_SUFFIX -ErrorAction SilentlyContinue }
    if ($null -ne $savedConfigHome) { $env:XDG_CONFIG_HOME = $savedConfigHome } else { Remove-Item Env:\XDG_CONFIG_HOME -ErrorAction SilentlyContinue }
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
Write-TestVerdict -Pass $script:pass -Fail $script:fail -Skipped $script:skipped -Label 'crash-upload' -MinPass 89
