# T4515 acceptance: a web page that polls its server keeps polling after the
# pane is put to sleep and woken again - minimized, the session locked, and
# with a request still in flight when the page goes to sleep.
#
# Why: the user's status page "did not load" after days in a side pane. The
# investigation (T4515) found the app's half healthy - a pane nobody could see
# had simply never started (T3036), and started the moment it was shown - and
# this script is the standing proof of the other half: a page that WAS running
# and was hidden long enough to be suspended (T3035, 30 s) comes back polling.
# A page's fetch chain that stalls across a suspend would read exactly like
# that report, and nothing measured it before.
#
# Layout: an anchor window (cmd.exe), a server window (a loopback HTTP server in
# a pane of the app under test) and the MEASURED window, one website pane whose
# page fetches /api once a second and writes "poll-N" into its title; +list
# --json reports that title, so an advancing N is the whole round trip. The
# server appends one line per /api request to a hits file, and can be told to
# HOLD the next /api request for 45 s (the request in flight across a sleep).
#
#   A1  shown: the page polls (the positive control for every arm below)
#   B1  minimized past the suspend delay: the page was suspended (TrySuspend)
#   B2  ...and really slept: no /api request in 3 s
#   B3  restored: the poll runs again within 15 s
#   C1  the session locked past the delay: the page was suspended again
#   C2  ...and no /api request in 3 s
#   C3  unlocked: the poll runs again
#   D1  a request held by the server when the window is minimized, answered
#       while the page sleeps: the server really held it and let it go
#   D2  restored: the poll runs again
#   E1  the same with the session lock: unlocked, the poll runs again
#
# Runs on a BACKGROUND desktop (lib\TestDesktop.ps1); nothing takes the
# user's foreground - asserted by the foreground watcher, not assumed.
#
# -NegativeControl never restores the window in B: B3 MUST fail.
#
#   powershell -NoProfile -File test\win32\viewer-poll-resume.ps1
param([string]$ExePath, [switch]$NegativeControl, [switch]$Interactive)

. (Join-Path $PSScriptRoot 'lib\CleanSlate.ps1')
$ErrorActionPreference = 'Stop'
$repo = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
$exe = Join-Path $repo 'zig-out\bin\ghoztty.exe'
if ($ExePath) { $exe = $ExePath }
$cli = [System.IO.Path]::ChangeExtension($exe, '.com')
if (-not (Test-Path $cli)) { $cli = $exe }

$env:GHOZTTY_PIPE_SUFFIX = "-pollres$PID"
$tmp = Join-Path $env:TEMP "ghoztty-t4515-$PID"
New-Item -ItemType Directory -Force $tmp | Out-Null
$portFile = Join-Path $tmp 'port.txt'
$server = Join-Path $tmp 'server.ps1'
$hits = Join-Path $tmp 'hits.txt'
$hold = Join-Path $tmp 'hold.flag'
$holdLog = "$hits.hold"
$errlog = Join-Path $tmp 'app-stderr.log'

. (Join-Path $PSScriptRoot 'lib\TestDesktop.ps1')
. (Join-Path $PSScriptRoot 'lib\TestScore.ps1')
Add-Type -Namespace T4515 -Name Post -MemberDefinition @'
[DllImport("user32.dll")] public static extern bool PostMessageW(System.IntPtr h, uint m, System.IntPtr w, System.IntPtr l);
'@

$script:pass = 0
$script:fail = 0
$script:skipped = 0
function Assert([bool]$cond, [string]$label) {
    if ($cond) { $script:pass++; Write-Host "PASS  $label" }
    else { $script:fail++; Write-Host "FAIL  $label" -ForegroundColor Red }
}

function Invoke-Cli([string]$CliArgs) {
    cmd /c "`"$cli`" $CliArgs > `"$tmp\out.txt`" 2> `"$tmp\err.txt`"" | Out-Null
    return $LASTEXITCODE
}
function Get-CliOut { "$(Get-Content "$tmp\out.txt" -Raw -ErrorAction SilentlyContinue)".Trim() }
function Get-CliErr { "$(Get-Content "$tmp\err.txt" -Raw -ErrorAction SilentlyContinue)".Trim() }
function Get-Leaves($node) {
    if ($null -eq $node) { return @() }
    if ($node.type -eq 'leaf') { return @($node.terminal) }
    return @(Get-Leaves $node.left) + @(Get-Leaves $node.right)
}
function Get-PageTitle {
    if ((Invoke-Cli '+list --json') -ne 0) { return '' }
    $json = Get-CliOut
    if (-not $json) { return '' }
    foreach ($w in @(($json | ConvertFrom-Json).data.windows)) {
        foreach ($t in @($w.tabs)) {
            foreach ($leaf in @(Get-Leaves $t.splits)) { if ($leaf.name -eq 'prw') { return [string]$leaf.title } }
        }
    }
    return ''
}
# The page's poll count, from its title ("poll-N"), or -1.
function Get-Polls { if ((Get-PageTitle) -match 'poll-(\d+)') { return [int]$Matches[1] }; return -1 }
function Get-Hits { if (Test-Path $hits) { return @(Get-Content $hits).Count }; return 0 }
# Wait for the count to pass $From by at least 3 (three round trips, not one
# late title). Returns the last count read.
function Wait-PollsPast([int]$From, [int]$Seconds = 15) {
    $deadline = (Get-Date).AddSeconds($Seconds)
    $n = -1
    while ((Get-Date) -lt $deadline) {
        $n = Get-Polls
        if ($n -ge $From + 3) { return $n }
        Start-Sleep -Milliseconds 500
    }
    return $n
}
function Get-LogCount([string]$Pattern) {
    if (-not (Test-Path $errlog)) { return 0 }
    $raw = [string](@(Get-Content $errlog -Raw -ErrorAction SilentlyContinue) -join "`n")
    return @([regex]::Matches($raw, $Pattern)).Count
}
# WM_WTSSESSION_CHANGE, as Windows sends it on lock (7) and unlock (8).
function Send-SessionLock([bool]$Locked) {
    $code = if ($Locked) { 7 } else { 8 }
    [void][T4515.Post]::PostMessageW($top, 0x02B1, [IntPtr]$code, [IntPtr]::Zero)
}
function Start-Hold {
    Remove-Item $holdLog -ErrorAction SilentlyContinue
    New-Item -ItemType File $hold -Force | Out-Null
    $deadline = (Get-Date).AddSeconds(10)
    while (-not (Test-Path $holdLog) -and (Get-Date) -lt $deadline) { Start-Sleep -Milliseconds 100 }
    return (Test-Path $holdLog)
}

$serverBody = @'
param([string]$PortFile, [string]$Hits, [string]$Hold)
$page = '<!doctype html><html><head><meta charset="utf-8"><title>loaded</title></head>' +
    '<body style="background:#123;color:#fff"><p>T4515 poll counter</p><script>' +
    'var n=0;function poll(){fetch("/api",{cache:"no-store"}).then(function(r){return r.text();})' +
    '.then(function(){n++;document.title="poll-"+n;}).catch(function(){})' +
    '.finally(function(){setTimeout(poll,1000);});}poll();</script></body></html>'
$l = New-Object System.Net.Sockets.TcpListener ([System.Net.IPAddress]::Loopback), 0
$l.Start()
[System.IO.File]::WriteAllText($PortFile, "$($l.LocalEndpoint.Port)")
while ($true) {
    $c = $l.AcceptTcpClient()
    try {
        $s = $c.GetStream()
        $buf = New-Object byte[] 8192
        $req = ''
        $deadline = (Get-Date).AddSeconds(3)
        while (-not $req.Contains("`r`n`r`n") -and (Get-Date) -lt $deadline) {
            if (-not $s.DataAvailable) { Start-Sleep -Milliseconds 20; continue }
            $k = $s.Read($buf, 0, $buf.Length)
            if ($k -le 0) { break }
            $req += [System.Text.Encoding]::ASCII.GetString($buf, 0, $k)
        }
        if ($req -match '^GET /api') {
            [System.IO.File]::AppendAllText($Hits, (Get-Date).ToString('HH:mm:ss.fff') + "`r`n")
            if (Test-Path $Hold) {
                Remove-Item $Hold
                [System.IO.File]::AppendAllText($Hits + '.hold', "holding`r`n")
                Start-Sleep -Seconds 45
                [System.IO.File]::AppendAllText($Hits + '.hold', "released`r`n")
            }
            $body = [System.Text.Encoding]::UTF8.GetBytes('{"ok":1}'); $ct = 'application/json'
        } elseif ($req -match '^GET ') {
            $body = [System.Text.Encoding]::UTF8.GetBytes($page); $ct = 'text/html; charset=utf-8'
        } else { continue }
        $hdr = [System.Text.Encoding]::ASCII.GetBytes("HTTP/1.1 200 OK`r`nContent-Type: $ct`r`nContent-Length: $($body.Length)`r`nCache-Control: no-store`r`nConnection: close`r`n`r`n")
        $s.Write($hdr, 0, $hdr.Length)
        $s.Write($body, 0, $body.Length)
        $s.Flush()
    } catch { } finally { $c.Close() }
}
'@

[void](Stop-RepoGhoztty -Exe $exe -AppOnly -SettleMs 500)
Start-TestForegroundWatch
[void](New-TestDesktop -Interactive:$Interactive)

try {
    [System.IO.File]::WriteAllText($server, $serverBody)
    $app = Start-OnTestDesktop -Exe $exe -StdErr $errlog -Arguments @('--config-default-files=false',
        '--background=#000000', '--session-persistence=false', '--confirm-close-surface=false',
        '--command=cmd.exe')
    if ($app.Process -and $app.Process.HasExited) { Write-Host 'SETUP FAIL: GUI died at launch'; exit 1 }
    $anchor = Wait-TestWindow -ProcessId $app.Pid -Class 'GhozttyWindow'
    if ($anchor -eq [IntPtr]::Zero) { Write-Host 'SETUP FAIL: top window not found'; exit 1 }
    Assert (-not (Test-TestDesktopLeak -ProcessId $app.Pid)) 'window is NOT enumerable on the interactive desktop'

    $cmd = "powershell.exe -NoProfile -ExecutionPolicy Bypass -File `"$server`" `"$portFile`" `"$hits`" `"$hold`""
    Assert ((Invoke-Cli "+new-window --target=prs --name=prsp `"--command=$cmd`"") -eq 0) "setup: the server window ($(Get-CliErr))"
    $deadline = (Get-Date).AddSeconds(20)
    while (-not (Test-Path $portFile) -and (Get-Date) -lt $deadline) { Start-Sleep -Milliseconds 200 }
    $port = "$(Get-Content $portFile -Raw -ErrorAction SilentlyContinue)".Trim()
    if (-not $port) { throw 'the loopback server never reported a port' }

    $known = @(Get-TestWindows -ProcessId $app.Pid -Class 'GhozttyWindow' | ForEach-Object { [int64]$_.Hwnd })
    Assert ((Invoke-Cli "+new-window --target=pr --name=prw --view=http://127.0.0.1:$port/") -eq 0) "setup: the website window ($(Get-CliErr))"
    $top = [IntPtr]::Zero
    $deadline = (Get-Date).AddSeconds(20)
    while ($top -eq [IntPtr]::Zero -and (Get-Date) -lt $deadline) {
        foreach ($w in @(Get-TestWindows -ProcessId $app.Pid -Class 'GhozttyWindow')) {
            if ($known -notcontains [int64]$w.Hwnd) { $top = [IntPtr][int64]$w.Hwnd }
        }
        Start-Sleep -Milliseconds 250
    }
    if ($top -eq [IntPtr]::Zero) { throw 'the website window did not open' }

    Write-Host '== A: shown - the page polls'
    $n = Wait-PollsPast 0 30
    Assert ($n -ge 3) "A1 shown, the page polls its server (poll-$n)"
    if ($n -lt 3) { throw 'the page never polled; every arm below would be meaningless' }

    Write-Host '== B: minimized past the suspend delay, then restored'
    $sus0 = Get-LogCount 'TrySuspend suspended'
    [void](Send-TestSysCommand -Window $top -Command minimize)
    # settle: the pane must stay hidden past the 30 s suspend delay - the dwell IS the scenario
    Start-Sleep -Seconds 40
    Assert ((Get-LogCount 'TrySuspend suspended') -gt $sus0) 'B1 minimized 40 s, the page was suspended (TrySuspend)'
    # settle: a fixed window in which a sleeping page must make no request
    $h0 = Get-Hits; Start-Sleep -Seconds 3; $asleep = (Get-Hits) - $h0
    Assert ($asleep -eq 0) "B2 the suspended page made no request in 3 s (made $asleep)"
    $n0 = Get-Polls
    if (-not $NegativeControl) { [void](Send-TestSysCommand -Window $top -Command restore) }
    else { Write-Host '  (negative control: the window is never restored; B3 must fail)' }
    $n1 = Wait-PollsPast $n0
    Assert ($n1 -ge $n0 + 3) "B3 restored, the page polls again (poll-$n0 -> poll-$n1)"
    if ($NegativeControl) { [void](Send-TestSysCommand -Window $top -Command restore); [void](Wait-PollsPast (Get-Polls)) }

    Write-Host '== C: the session locked past the delay, then unlocked'
    $sus0 = Get-LogCount 'TrySuspend suspended'
    Send-SessionLock $true
    # settle: the pane must stay hidden past the 30 s suspend delay - the dwell IS the scenario
    Start-Sleep -Seconds 40
    Assert ((Get-LogCount 'TrySuspend suspended') -gt $sus0) 'C1 locked 40 s, the page was suspended'
    # settle: a fixed window in which a sleeping page must make no request
    $h0 = Get-Hits; Start-Sleep -Seconds 3; $asleep = (Get-Hits) - $h0
    Assert ($asleep -eq 0) "C2 the suspended page made no request in 3 s (made $asleep)"
    $n0 = Get-Polls
    Send-SessionLock $false
    $n1 = Wait-PollsPast $n0
    Assert ($n1 -ge $n0 + 3) "C3 unlocked, the page polls again (poll-$n0 -> poll-$n1)"

    Write-Host '== D: a request in flight when the window is minimized'
    $held = Start-Hold
    [void](Send-TestSysCommand -Window $top -Command minimize)
    # settle: past the suspend delay AND the server's 45 s hold, so the answer lands while the page sleeps
    Start-Sleep -Seconds 55
    $holdText = [string](@(Get-Content $holdLog -ErrorAction SilentlyContinue) -join ',')
    Assert ($held -and $holdText -eq 'holding,released') "D1 the server held a request across the sleep and answered it ($holdText)"
    $n0 = Get-Polls
    [void](Send-TestSysCommand -Window $top -Command restore)
    $n1 = Wait-PollsPast $n0 20
    Assert ($n1 -ge $n0 + 3) "D2 restored, the page polls again (poll-$n0 -> poll-$n1)"

    Write-Host '== E: a request in flight when the session locks'
    $held = Start-Hold
    Send-SessionLock $true
    # settle: past the suspend delay AND the server's 45 s hold, so the answer lands while the page sleeps
    Start-Sleep -Seconds 55
    $n0 = Get-Polls
    Send-SessionLock $false
    $n1 = Wait-PollsPast $n0 20
    Assert ($held -and $n1 -ge $n0 + 3) "E1 unlocked, the page polls again (poll-$n0 -> poll-$n1)"

    $crashed = (Test-Path $errlog) -and (Select-String -Path $errlog -Pattern 'Segmentation fault|panic' -Quiet)
    Assert (-not $crashed) 'no segfault or panic in the app log'
    Assert (-not (Test-TestDesktopLeak -ProcessId $app.Pid)) 'GUI never became visible on the interactive desktop'
} catch {
    $script:fail++
    Write-Host "FAIL  the run terminated: $($_.Exception.Message)" -ForegroundColor Red
    Write-Host "      at $($_.InvocationInfo.ScriptLineNumber): $($_.InvocationInfo.Line.Trim())"
} finally {
    [void](Stop-RepoGhoztty -Exe $exe -AppOnly -SettleMs 500)
    Remove-TestDesktop
    Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue
}

$fgSeen = @(Stop-TestForegroundWatch)
if (-not $Interactive -and $env:GHOZTTY_TEST_INTERACTIVE -ne '1') {
    $leaked = @(Get-TestLaunchedPids | Where-Object { $fgSeen -contains $_ })
    Assert ($fgSeen.Count -gt 0) 'the foreground watcher actually sampled (negative control)'
    Assert ($leaked.Count -eq 0) 'no test-desktop app ever became foreground on the interactive desktop'
}

Complete-TestBody
if ($script:fail -eq 0 -and $script:skipped -eq 0 -and -not $NegativeControl) {
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $repo 'scripts\guard-due.ps1') `
        update -Guard viewer-poll-resume -Repo $repo 2>&1 | ForEach-Object { "  $_" }
}

Write-Host ''
Write-TestVerdict -Pass $script:pass -Fail $script:fail -Skipped $script:skipped -Label 'VIEWER POLL RESUME ACCEPTANCE'
