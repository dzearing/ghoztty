# job-teardown acceptance (T1517): a harness's cleanup finishes in bounded
# time, and no relay job in this suite can park where a stop cannot reach it.
#
#   powershell -NoProfile -File test\win32\job-teardown.ps1
#
# Non-interactive. Launches no Ghoztty and touches no user state: the subject is
# the HARNESS, so this runs small fixtures of its own on loopback ports and then
# reads .ps1 text.
#
# WHY IT EXISTS. `relay-account.ps1` reached its LAST assertion and then stopped
# dead in its top-level `finally`: 25+ minutes with the output file frozen and
# the process at 4.64 seconds of CPU, killed by hand in the end. Everything the
# run measured was thrown away, because a run that never returns has no verdict
# and no exit code - and on this box it held the per-user pipe against every
# script queued behind it. A wedged harness is worse than a red one: red is an
# answer.
#
# A: the mechanism is real - `Stop-Job` against a job parked in a blocking
#    `AcceptTcpClient()` does not return, and `Stop-JobBounded` ends the same
#    job anyway, inside its cap.
# B: the shipped shape - a `Pending()`-polling relay job - stops promptly and is
#    reaped.
# C: the give-up path is bounded and SAYS SO rather than blocking, which is the
#    only honest behaviour when nothing can be killed by pid.
# D: the sweep - no `Start-Job` body in test\win32 blocks in `AcceptTcpClient()`
#    without a `Pending()` guard.
# E: the shared fake relay (T1519) - a bridge parked mid-frame in Read-Exact is
#    ended by pid well inside its socket read timeout; FakeAgentRelay and
#    PipeBridge carry the same pid plumbing.
# F: the sweep - no helper in test\win32\lib stops a job with a bare Stop-Job.
# G: a job's log read while the job appends to it (T1520) - the `Add-Content`
#    writer really does collide with the harness's reads, and the suite's
#    shape (AppendAllText + Read-SharedLog) loses no read and no line.
# H: the sweep - no `Start-Job` body in test\win32 appends with `Add-Content`
#    or `Out-File -Append`.
# I: a fake-server job whose harness is killed without a teardown ends itself
#    (T2850) - negative control without the watch, then the watch alone, then
#    FakeAgentRelay and PipeBridge as shipped.
#
# `-TeethCheck` proves sections D, F and H can go red at all: it plants violators in
# temp copies of the swept text and passes only if the assertions turn over.
param([switch]$TeethCheck)

$ErrorActionPreference = 'Continue'

. (Join-Path $PSScriptRoot 'lib\TestScore.ps1')
. (Join-Path $PSScriptRoot 'lib\JobTeardown.ps1')

$script:failures = 0
$script:passes = 0
$Repo = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path

function Assert($name, $cond) {
    if ($cond) { "  PASS $name"; $script:passes++ } else { "  FAIL $name"; $script:failures++ }
}

$tmp = Join-Path $env:TEMP "ghoztty-job-teardown-$PID"
New-Item -ItemType Directory -Force $tmp | Out-Null

# A free loopback port, taken fresh each time so a re-run cannot collide with a
# listener the previous run leaked.
function Get-FreePort {
    $l = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Loopback, 0)
    $l.Start(); $p = $l.LocalEndpoint.Port; $l.Stop(); return $p
}

# Start a listener job in one of the two shapes, writing its pid where the
# teardown helper looks for it.
#   blocking - the defect: parked inside AcceptTcpClient()
#   polling  - the fix: Pending() + Start-Sleep, interruptible every 25ms
function Start-Listener([ValidateSet('blocking', 'polling')][string]$Shape, [int]$Port, [string]$PidFile) {
    Remove-Item $PidFile -ErrorAction SilentlyContinue
    $job = Start-Job -ScriptBlock {
        param($port, $pidFile, $shape)
        Set-Content -Path $pidFile -Value $PID
        $l = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Loopback, $port)
        $l.Start()
        try {
            while ($true) {
                if ($shape -eq 'polling' -and -not $l.Pending()) { Start-Sleep -Milliseconds 25; continue }
                $c = $l.AcceptTcpClient()
                $c.Close()
            }
        } finally { $l.Stop() }
    } -ArgumentList $Port, $PidFile, $Shape
    # Wait for the pid file: until the job is actually running its body, a
    # teardown measurement is timing the scheduler, not the stop.
    foreach ($i in 1..100) {
        if (Test-Path $PidFile) { break }
        Start-Sleep -Milliseconds 100
    }
    return $job
}

try {

# ============================================================================
"== A: Stop-Job cannot stop a job parked in AcceptTcpClient(); Stop-JobBounded can"
# ============================================================================
# The bare Stop-Job is measured in a CHILD powershell, because measuring it in
# this one is precisely the hang under test - the child can be abandoned, this
# process cannot.
$fixture = Join-Path $tmp 'stopjob-fixture.ps1'
Set-Content -Encoding ASCII -Path $fixture -Value @'
param([int]$Port)
$j = Start-Job -ScriptBlock {
    param($port)
    $l = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Loopback, $port)
    $l.Start()
    while ($true) { $c = $l.AcceptTcpClient(); $c.Close() }
} -ArgumentList $Port
Start-Sleep -Seconds 3
"state=$($j.State)"
Stop-Job $j -ErrorAction SilentlyContinue
"stop-job returned"
'@
$fxOut = Join-Path $tmp 'stopjob-fixture.out'
$fxPort = Get-FreePort
$p = Start-Process powershell -PassThru -WindowStyle Hidden -RedirectStandardOutput $fxOut `
    -ArgumentList '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $fixture, '-Port', $fxPort
$null = $p.Handle   # cache it or ExitCode reads empty later (the T217 trap)
$exited = $p.WaitForExit(12000)
if (-not $exited) { $p.Kill(); $null = $p.WaitForExit(5000) }
$fxText = if (Test-Path $fxOut) { Get-Content $fxOut -Raw } else { '' }
Assert "A the fixture's job really was running (negative control)" ($fxText -match 'state=Running')
Assert "A a bare Stop-Job never returns over a blocking accept" (
    -not $exited -and $fxText -notmatch 'stop-job returned')
# The fixture's own job child outlives the killed fixture, so end it by the
# port it is holding - this audit must not leak the listener it just
# demonstrated.
Get-NetTCPConnection -State Listen -LocalPort $fxPort -ErrorAction SilentlyContinue |
    ForEach-Object { Stop-Process -Id $_.OwningProcess -Force -ErrorAction SilentlyContinue }

$portA = Get-FreePort
$pidA = Join-Path $tmp 'a.pid'
$jobA = Start-Listener -Shape blocking -Port $portA -PidFile $pidA
Assert "A the blocking fixture job started and recorded its pid" (
    $jobA.State -eq 'Running' -and (Test-Path $pidA))
$sw = [Diagnostics.Stopwatch]::StartNew()
$okA = Stop-JobBounded -Job $jobA -PidFile $pidA -TimeoutSec 10 -Label 'blocking fixture'
$sw.Stop()
Assert "A Stop-JobBounded ends the blocking job it could not politely stop" $okA
Assert "A and does it inside the cap (took $([math]::Round($sw.Elapsed.TotalSeconds, 1))s)" (
    $sw.Elapsed.TotalSeconds -lt 10)
Assert "A the job is reaped, not merely stopped" (
    $null -eq (Get-Job -Id $jobA.Id -ErrorAction SilentlyContinue))

# ============================================================================
""
"== B: the shipped shape - a Pending() polling relay - stops promptly"
# ============================================================================
$portB = Get-FreePort
$pidB = Join-Path $tmp 'b.pid'
$jobB = Start-Listener -Shape polling -Port $portB -PidFile $pidB
Assert "B the polling fixture job started" ($jobB.State -eq 'Running')
$sw = [Diagnostics.Stopwatch]::StartNew()
$okB = Stop-JobBounded -Job $jobB -PidFile $pidB -TimeoutSec 10 -Label 'polling fixture'
$sw.Stop()
Assert "B Stop-JobBounded reports success" $okB
Assert "B teardown took under 5s (took $([math]::Round($sw.Elapsed.TotalSeconds, 1))s)" (
    $sw.Elapsed.TotalSeconds -lt 5)
$portFree = $false
foreach ($i in 1..20) {
    try {
        $probe = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Loopback, $portB)
        $probe.Start(); $probe.Stop(); $portFree = $true; break
    } catch { Start-Sleep -Milliseconds 100 }
}
Assert "B the listener really went away - its port binds again" $portFree

# ============================================================================
""
"== C: with no pid to kill, teardown gives up OUT LOUD instead of blocking"
# ============================================================================
$portC = Get-FreePort
$pidC = Join-Path $tmp 'c.pid'
$jobC = Start-Listener -Shape blocking -Port $portC -PidFile $pidC
$realPid = [int](Get-Content $pidC)
# Take the pid away: the state where nothing recorded one, and the only stop
# left is the blocking one this helper refuses to make.
Remove-Item $pidC -ErrorAction SilentlyContinue
$sw = [Diagnostics.Stopwatch]::StartNew()
$outC = @(Stop-JobBounded -Job $jobC -PidFile $pidC -TimeoutSec 10 -Label 'pidless fixture' 6>&1)
$sw.Stop()
$saidSo = ($outC -join ' ') -match 'cannot end it in bounded time'
$verdictC = @($outC | Where-Object { $_ -is [bool] })
Assert "C it returns false rather than claiming the job is gone" (
    $verdictC.Count -eq 1 -and $verdictC[0] -eq $false)
Assert "C it names what it left behind" $saidSo
Assert "C and it returns immediately (took $([math]::Round($sw.Elapsed.TotalSeconds, 1))s)" (
    $sw.Elapsed.TotalSeconds -lt 5)
Stop-Process -Id $realPid -Force -ErrorAction SilentlyContinue
Start-Sleep -Milliseconds 500
Remove-Job $jobC -Force -ErrorAction SilentlyContinue

# ============================================================================
""
"== D: no Start-Job body in test\win32 blocks in AcceptTcpClient()"
# ============================================================================
# Text, not behaviour: the point is that the NEXT fake relay somebody writes
# cannot reintroduce the wedge and stay green until a run happens to hang.
function Get-BlockingAcceptFindings([string]$Text) {
    $findings = @()
    # A job body starts at `Start-Job` and, for this rule's purposes, ends at
    # the `-ArgumentList` that closes the call (every site in the suite writes
    # it that way) or at the end of the text.
    $starts = [regex]::Matches($Text, 'Start-Job')
    foreach ($m in $starts) {
        $rest = $Text.Substring($m.Index)
        $end = [regex]::Match($rest, '(?m)^\s*\}\s*-ArgumentList')
        $body = if ($end.Success) { $rest.Substring(0, $end.Index) } else { $rest }
        if ($body -match 'AcceptTcpClient\(\)' -and $body -notmatch 'Pending\(\)') {
            $findings += @{ Index = $m.Index }
        }
    }
    return , @($findings)
}

$swept = @(Get-ChildItem (Join-Path $Repo 'test\win32') -Recurse -Filter *.ps1 -File)
$offenders = @()
foreach ($f in $swept) {
    # This audit's own fixture text is the defect ON PURPOSE.
    if ($f.FullName -eq $PSCommandPath) { continue }
    $text = Get-Content $f.FullName -Raw
    if ((Get-BlockingAcceptFindings $text).Count -gt 0) {
        $offenders += $f.FullName.Substring($Repo.Length + 1)
    }
}
if ($TeethCheck) {
    # A green sweep whose red path nobody has seen is the claim this file
    # exists to distrust: plant the violator and require the analyzer to find
    # it.
    $planted = @'
$j = Start-Job -ScriptBlock {
    param($port)
    $l = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Loopback, $port)
    $l.Start()
    while ($true) { $c = $l.AcceptTcpClient(); $c.Close() }
} -ArgumentList $port
'@
    Assert "D TEETH the analyzer flags a planted blocking accept" (
        (Get-BlockingAcceptFindings $planted).Count -eq 1)
    $guarded = $planted -replace 'while \(\$true\) \{', 'while ($true) { if (-not $l.Pending()) { Start-Sleep -Milliseconds 25; continue }'
    Assert "D TEETH and does not flag the same job once it polls" (
        (Get-BlockingAcceptFindings $guarded).Count -eq 0)
} else {
    Assert "D the sweep actually read the suite (negative control)" ($swept.Count -gt 50)
    if ($offenders.Count -gt 0) { $offenders | ForEach-Object { "       $_" } }
    Assert "D no harness parks a job in a bare AcceptTcpClient()" ($offenders.Count -eq 0)
}

# ============================================================================
""
"== E: the shared fake relay stops by pid with a bridge parked mid-frame (T1519)"
# ============================================================================
# The second blocking call. FakeRelay's bridge reads a client frame through
# Read-Exact, which sits in a synchronous stream.Read until the peer finishes a
# frame it committed to. Here the peer commits to one (one header byte of two)
# and stalls. Each read is capped by the socket's 5 s ReadTimeout, so a bare
# Stop-Job would come back after ~5 s per queued read; ending it by pid does
# not wait on the read at all - the < 3 s bound below is what tells the two
# apart.
. (Join-Path $PSScriptRoot 'lib\FakeRelay.ps1')
$agentPortE = Get-FreePort
$agentL = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Loopback, $agentPortE)
$agentL.Start()   # never accepted: the backlog completes the relay's dial
$relayPortE = Get-FreePort
$logE = Join-Path $tmp 'relay-e.log'
$relayE = Start-FakeRelay -Port $relayPortE -AgentPort $agentPortE -DevicesJson '{"devices":[]}' -LogPath $logE
$pidFileE = "$($relayE.FakeRelayPidFile)"
Assert "E the relay job records its pid as its first statement" (
    $pidFileE -and (Test-Path $pidFileE) -and ("$(Get-Content $pidFileE)".Trim() -match '^\d+$'))
$relayPidE = if ($pidFileE -and (Test-Path $pidFileE)) { [int]"$(Get-Content $pidFileE)".Trim() } else { 0 }

$wsE = [System.Net.Sockets.TcpClient]::new('127.0.0.1', $relayPortE)
$nsE = $wsE.GetStream()
$nsE.ReadTimeout = 5000
$req = "GET /v1/client/connect?device=dev-e HTTP/1.1`r`nHost: 127.0.0.1`r`nUpgrade: websocket`r`n" +
"Connection: Upgrade`r`nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==`r`nSec-WebSocket-Version: 13`r`n`r`n"
$rb = [Text.Encoding]::ASCII.GetBytes($req)
$nsE.Write($rb, 0, $rb.Length); $nsE.Flush()
$respE = ''
$bufE = New-Object byte[] 1024
try { $n = $nsE.Read($bufE, 0, $bufE.Length); if ($n -gt 0) { $respE = [Text.Encoding]::ASCII.GetString($bufE, 0, $n) } } catch {}
Assert "E the upgrade went through - a real bridge is up (negative control)" (
    $respE -match '^HTTP/1.1 101' -and ((Get-FakeRelayLog $logE) -join "`n") -match 'BRIDGE up device=dev-e')

# Commit to a frame and stall: FIN|binary, then nothing. The relay sees data,
# enters Read-Exact for 2 bytes, and parks on the second.
$nsE.WriteByte(0x82); $nsE.Flush()
Start-Sleep -Milliseconds 400
Assert "E the relay job is still Running with the bridge mid-frame" ($relayE.State -eq 'Running')

$sw = [Diagnostics.Stopwatch]::StartNew()
$outE = @(Stop-FakeRelay $relayE)
$sw.Stop()
$tookE = [math]::Round($sw.Elapsed.TotalSeconds, 1)
Assert "E Stop-FakeRelay ends it well inside the read timeout (took ${tookE}s)" ($sw.Elapsed.TotalSeconds -lt 3)
Assert "E Stop-FakeRelay emits nothing on the pipeline (nine call sites invoke it bare)" ($outE.Count -eq 0)
Assert "E the relay's process is gone" (
    $relayPidE -gt 0 -and $null -eq (Get-Process -Id $relayPidE -ErrorAction SilentlyContinue))
Assert "E the job is reaped and its pid file removed" (
    $null -eq (Get-Job -Id $relayE.Id -ErrorAction SilentlyContinue) -and -not (Test-Path $pidFileE))
try { $wsE.Close() } catch {}
$agentL.Stop()

# The two siblings with the same shape get the same teardown; a start/stop
# smoke proves their pid plumbing is wired (no agent or pipe is needed - both
# dial only when a client arrives).
. (Join-Path $PSScriptRoot 'lib\FakeAgentRelay.ps1')
. (Join-Path $PSScriptRoot 'lib\PipeBridge.ps1')
$farE = Start-FakeAgentRelay -PortFile (Join-Path $tmp 'far-e.ports') -LogPath (Join-Path $tmp 'far-e.log')
$farPid = "$($farE.RelayPidFile)"
Assert "E FakeAgentRelay records its pid" ($farPid -and (Test-Path $farPid))
$sw = [Diagnostics.Stopwatch]::StartNew()
$outF = @(Stop-FakeAgentRelay $farE)
$sw.Stop()
Assert "E Stop-FakeAgentRelay reaps it, quietly, in bounded time (took $([math]::Round($sw.Elapsed.TotalSeconds, 1))s)" (
    $outF.Count -eq 0 -and $sw.Elapsed.TotalSeconds -lt 5 -and
    $null -eq (Get-Job -Id $farE.Id -ErrorAction SilentlyContinue))
$pbE = Start-PipeBridge -Port (Get-FreePort) -PipeName "ghoztty-job-teardown-none-$PID" -LogPath (Join-Path $tmp 'pb-e.log')
$pbPid = "$($pbE.BridgePidFile)"
Assert "E PipeBridge records its pid" ($pbPid -and (Test-Path $pbPid))
$sw = [Diagnostics.Stopwatch]::StartNew()
$outP = @(Stop-PipeBridge $pbE)
$sw.Stop()
Assert "E Stop-PipeBridge reaps it, quietly, in bounded time (took $([math]::Round($sw.Elapsed.TotalSeconds, 1))s)" (
    $outP.Count -eq 0 -and $sw.Elapsed.TotalSeconds -lt 5 -and
    $null -eq (Get-Job -Id $pbE.Id -ErrorAction SilentlyContinue))

# ============================================================================
""
"== F: no shared test library stops a job with a bare Stop-Job"
# ============================================================================
# Text: the next helper someone writes in lib\ inherits Stop-JobBounded or goes
# red here. Comment lines are skipped; JobTeardown.ps1 is where the rule lives.
function Get-BareStopJobLines([string]$Text) {
    return , @(($Text -split "`r?`n") | Where-Object {
            $_ -notmatch '^\s*#' -and $_ -match '\bStop-Job\b(?!Bounded)'
        })
}
$libs = @(Get-ChildItem (Join-Path $Repo 'test\win32\lib') -Filter *.ps1 -File |
    Where-Object { $_.Name -ne 'JobTeardown.ps1' })
$bare = @()
foreach ($f in $libs) {
    foreach ($line in (Get-BareStopJobLines (Get-Content $f.FullName -Raw))) { $bare += "$($f.Name): $($line.Trim())" }
}
if ($TeethCheck) {
    Assert "F TEETH the analyzer flags a planted bare Stop-Job" (
        (Get-BareStopJobLines "function X {`n    Stop-Job `$Job -ErrorAction SilentlyContinue`n}").Count -eq 1)
    Assert "F TEETH and ignores comments and Stop-JobBounded" (
        (Get-BareStopJobLines "# never a bare Stop-Job`n`$null = Stop-JobBounded -Job `$j").Count -eq 0)
} else {
    Assert "F the sweep actually read the libraries (negative control)" ($libs.Count -gt 10)
    if ($bare.Count -gt 0) { $bare | ForEach-Object { "       $_" } }
    Assert "F no test\win32\lib helper calls a bare Stop-Job" ($bare.Count -eq 0)
}

# ============================================================================
""
"== G: a job's log, read while the job appends to it (T1520)"
# ============================================================================
# The race T1517 tripped over, run for real: a job appends a line every ~10 ms
# for 2.5 s while this process reads the file as fast as it can. Measured when
# this was written: the Add-Content writer failed 97% of concurrent reads and
# dropped 240 of its own lines; AppendAllText failed none and dropped none.
. (Join-Path $PSScriptRoot 'lib\SharedLog.ps1')
function Invoke-LogRace([ValidateSet('add-content', 'append')][string]$Writer, [string]$Path) {
    Remove-Item $Path -ErrorAction SilentlyContinue
    $job = Start-Job -ScriptBlock {
        param($path, $writer)
        $ok = 0; $failed = 0
        $end = (Get-Date).AddMilliseconds(2500)
        while ((Get-Date) -lt $end) {
            $line = "hit $ok"
            try {
                # The DEFECT on purpose in the add-content arm; section H
                # exempts this file for exactly that reason.
                if ($writer -eq 'add-content') { Add-Content -Path $path -Value $line -ErrorAction Stop }
                else { [IO.File]::AppendAllText($path, "$line`r`n") }
                $ok++
            } catch { $failed++ }
            Start-Sleep -Milliseconds 10
        }
        "$ok $failed"
    } -ArgumentList $Path, $Writer
    $r = @{ Reads = 0; GetContentFail = 0; SharedFail = 0 }
    while ($job.State -eq 'Running' -or $job.State -eq 'NotStarted') {
        $r.Reads++
        try { $null = Get-Content $Path -ErrorAction Stop } catch [Management.Automation.ItemNotFoundException] {} catch { $r.GetContentFail++ }
        try { $null = @(Read-SharedLog -Path $Path -TimeoutMs 250) } catch { $r.SharedFail++ }
        if ($r.Reads -gt 100000) { break }
    }
    $null = Wait-Job $job -Timeout 15
    $parts = "$(Receive-Job $job)".Trim() -split ' '
    Remove-Job $job -Force -ErrorAction SilentlyContinue
    $r.Wrote = [int]$parts[0]
    $r.WriteFail = [int]$parts[1]
    $r.ReadBack = @(Read-SharedLog -Path $Path).Count
    return $r
}
$bad = Invoke-LogRace -Writer 'add-content' -Path (Join-Path $tmp 'race-add.log')
"  add-content writer: $($bad.Reads) reads, Get-Content failed $($bad.GetContentFail), writer dropped $($bad.WriteFail)"
Assert "G the race is real: an Add-Content writer collides with the harness (reads failed or lines dropped)" (
    $bad.Reads -gt 20 -and ($bad.GetContentFail + $bad.WriteFail) -gt 0)
$good = Invoke-LogRace -Writer 'append' -Path (Join-Path $tmp 'race-append.log')
"  AppendAllText writer: $($good.Reads) reads, Get-Content failed $($good.GetContentFail), Read-SharedLog failed $($good.SharedFail), writer dropped $($good.WriteFail), wrote $($good.Wrote), read back $($good.ReadBack)"
Assert "G the race ran: the AppendAllText arm wrote and read concurrently (negative control)" (
    $good.Reads -gt 20 -and $good.Wrote -gt 50)
Assert "G with AppendAllText no Get-Content read and no Read-SharedLog read failed" (
    $good.GetContentFail -eq 0 -and $good.SharedFail -eq 0)
Assert "G with AppendAllText the writer dropped no line, and every line it wrote reads back" (
    $good.WriteFail -eq 0 -and $good.ReadBack -eq $good.Wrote)
$missing = Join-Path $tmp 'never-written.log'
Assert "G Read-SharedLog on a log never written is empty, not an error (lines: 0, -Raw: '')" (
    @(Read-SharedLog -Path $missing).Count -eq 0 -and (Read-SharedLog -Path $missing -Raw) -eq '')
# Held with no sharing at all - the one state it cannot read - it must THROW: an
# empty result is what scored the phantom product FAIL.
$lockPath = Join-Path $tmp 'locked.log'
[IO.File]::WriteAllText($lockPath, "hit`r`n")
$lockFs = New-Object IO.FileStream($lockPath, [IO.FileMode]::Open, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None)
$threw = $false
$sw = [Diagnostics.Stopwatch]::StartNew()
try { $null = Read-SharedLog -Path $lockPath -TimeoutMs 300 } catch { $threw = "$_" -match 'harness error' }
$sw.Stop()
$lockFs.Dispose()
Assert "G Read-SharedLog THROWS a harness error, in bounded time, on a log it cannot read (took $($sw.ElapsedMilliseconds)ms)" (
    $threw -and $sw.ElapsedMilliseconds -lt 3000)
Assert "G and reads that same log once it is released" ((@(Read-SharedLog -Path $lockPath)) -join '|' -eq 'hit')

# ============================================================================
""
"== H: no Start-Job body in test\win32 appends with Add-Content (T1520)"
# ============================================================================
# Text: the next fake server somebody writes appends with AppendAllText or goes
# red here. Comment text is ignored (a line's `#` and everything after it).
function Get-JobAppendFindings([string]$Text) {
    $findings = @()
    foreach ($m in [regex]::Matches($Text, 'Start-Job')) {
        $rest = $Text.Substring($m.Index)
        $end = [regex]::Match($rest, '(?m)^\s*\}\s*-ArgumentList')
        $body = if ($end.Success) { $rest.Substring(0, $end.Index) } else { $rest }
        foreach ($line in ($body -split "`r?`n")) {
            $code = ($line -split '#', 2)[0]
            if ($code -match '\bAdd-Content\b' -or $code -match '\bOut-File\b.*-Append\b') { $findings += $line.Trim() }
        }
    }
    return , @($findings)
}
$appendOffenders = @()
foreach ($f in $swept) {
    # Section G's add-content arm is the defect ON PURPOSE.
    if ($f.FullName -eq $PSCommandPath) { continue }
    foreach ($hit in (Get-JobAppendFindings (Get-Content $f.FullName -Raw))) {
        $appendOffenders += "$($f.FullName.Substring($Repo.Length + 1)): $hit"
    }
}
if ($TeethCheck) {
    $plantedH = @'
$j = Start-Job -ScriptBlock {
    param($hits)
    Add-Content -Path $hits -Value 'GET /x'
} -ArgumentList $hits
'@
    Assert "H TEETH the analyzer flags a planted Add-Content in a job body" (
        (Get-JobAppendFindings $plantedH).Count -eq 1)
    Assert "H TEETH and flags Out-File -Append the same way" (
        (Get-JobAppendFindings ($plantedH -replace "Add-Content -Path \`$hits -Value 'GET /x'", "'GET /x' | Out-File -FilePath `$hits -Append")).Count -eq 1)
    $fixedH = $plantedH -replace "Add-Content -Path \`$hits -Value 'GET /x'", "[IO.File]::AppendAllText(`$hits, ""GET /x``r``n"")  # never Add-Content here"
    Assert "H TEETH and does not flag AppendAllText, nor Add-Content named in a comment" (
        (Get-JobAppendFindings $fixedH).Count -eq 0)
    Assert "H TEETH and does not flag an Add-Content OUTSIDE any job body" (
        (Get-JobAppendFindings "Add-Content -Path `$ledger -Value 'x'`n`$j = Start-Job -ScriptBlock { 1 } -ArgumentList 1").Count -eq 0)
} else {
    if ($appendOffenders.Count -gt 0) { $appendOffenders | ForEach-Object { "       $_" } }
    Assert "H no harness job appends to its log with Add-Content or Out-File -Append" ($appendOffenders.Count -eq 0)
}

# ============================================================================
""
"== I: a fake-server job whose harness is killed ends itself (T2850)"
# ============================================================================
# The orphan shape: a harness killed from outside never reaches its teardown,
# and its Start-Job worker - parked in a socket call - outlives it (section A's
# fixture shows the same). 62 of them, each holding a 127.0.0.1 socket, piled
# up 2026-11-03..08. Each fixture below is a CHILD powershell that starts a
# job and then sleeps; this process kills the child outright and watches the
# worker. `bare` is the negative control (no watch: the worker survives),
# `watched` is the same blocking job with Get-JobParentWatchScript, and the two
# real libs prove the watch is wired into the shipped fake servers.
$fixtureI = Join-Path $tmp 'orphan-fixture.ps1'
Set-Content -Encoding ASCII -Path $fixtureI -Value @'
param([string]$Mode, [string]$Lib, [string]$Dir, [int]$Port)
. (Join-Path $Lib 'JobTeardown.ps1')
$log = Join-Path $Dir 'w.log'
switch ($Mode) {
    'agentrelay' {
        . (Join-Path $Lib 'FakeAgentRelay.ps1')
        $null = Start-FakeAgentRelay -PortFile (Join-Path $Dir 'ports.txt') -LogPath $log
    }
    'pipebridge' {
        . (Join-Path $Lib 'PipeBridge.ps1')
        $null = Start-PipeBridge -Port $Port -PipeName "ghoztty-t2850-nobody-$PID" -LogPath $log
    }
    default {
        $watch = if ($Mode -eq 'watched') { Get-JobParentWatchScript } else { '' }
        $null = Start-Job -ScriptBlock {
            param($port, $pidFile, $parentWatch, $parentPid)
            Set-Content -Path $pidFile -Value $PID
            if ($parentWatch) { & ([ScriptBlock]::Create($parentWatch)) $parentPid }
            $l = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Loopback, $port)
            $l.Start()
            while ($true) { $c = $l.AcceptTcpClient(); $c.Close() }
        } -ArgumentList $Port, "$log.pid", $watch, $PID
    }
}
Start-Sleep -Seconds 600
'@

# Returns @{ Started; Exited; Seconds; WorkerPid } for one fixture mode.
function Invoke-OrphanFixture([string]$Mode, [int]$WaitSec) {
    $dir = Join-Path $tmp "i-$Mode"
    New-Item -ItemType Directory -Force $dir | Out-Null
    $pidFile = Join-Path $dir 'w.log.pid'
    $r = @{ Started = $false; Exited = $false; Seconds = -1; WorkerPid = 0 }
    $fx = Start-Process powershell -PassThru -WindowStyle Hidden -ArgumentList '-NoProfile', '-ExecutionPolicy', 'Bypass',
        '-File', $fixtureI, '-Mode', $Mode, '-Lib', (Join-Path $PSScriptRoot 'lib'), '-Dir', $dir, '-Port', (Get-FreePort)
    $null = $fx.Handle
    foreach ($i in 1..200) {
        if (Test-Path $pidFile) {
            $raw = "$(Get-Content $pidFile -ErrorAction SilentlyContinue)".Trim()
            if ($raw -match '^\d+$') { $r.WorkerPid = [int]$raw; break }
        }
        Start-Sleep -Milliseconds 100
    }
    if ($r.WorkerPid -eq 0) { try { $fx.Kill() } catch {}; return $r }
    # Let the job body get past its first statements, so the kill lands on a
    # worker that is running, not one still being scheduled.
    # settle: the job body exposes no ready signal past its pid file (the lib jobs are the subject and stay unchanged); the negative control needs the bare worker inside its accept before the kill
    Start-Sleep -Milliseconds 1500
    $r.Started = [bool](Get-Process -Id $r.WorkerPid -ErrorAction SilentlyContinue)
    try { $fx.Kill() } catch {}
    $null = $fx.WaitForExit(5000)
    $sw = [Diagnostics.Stopwatch]::StartNew()
    while ($sw.Elapsed.TotalSeconds -lt $WaitSec) {
        if (-not (Get-Process -Id $r.WorkerPid -ErrorAction SilentlyContinue)) { $r.Exited = $true; break }
        Start-Sleep -Milliseconds 100
    }
    $r.Seconds = [math]::Round($sw.Elapsed.TotalSeconds, 1)
    # This audit must not leak the orphan it just demonstrated.
    if (-not $r.Exited) { Stop-Process -Id $r.WorkerPid -Force -ErrorAction SilentlyContinue }
    return $r
}

$bareI = Invoke-OrphanFixture -Mode bare -WaitSec 8
Assert "I the bare fixture's worker was running before its harness died" $bareI.Started
Assert "I NEGATIVE CONTROL: without the watch the worker outlives its killed harness (8s)" (
    $bareI.Started -and -not $bareI.Exited)
foreach ($mode in 'watched', 'agentrelay', 'pipebridge') {
    $rI = Invoke-OrphanFixture -Mode $mode -WaitSec 10
    Assert "I $mode worker was running before its harness died" $rI.Started
    Assert "I $mode worker ends itself after its harness is killed (took $($rI.Seconds)s)" (
        $rI.Started -and $rI.Exited -and $rI.Seconds -lt 5)
}

Complete-TestBody  # T1039: the run reached the end of its body
} finally {
    Get-Job | Where-Object { $_.State -ne 'Running' } | Remove-Job -Force -ErrorAction SilentlyContinue
    if ($script:failures -eq 0) { Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue }
    else { "  logs kept: $tmp" }
}

# A clean green run stamps the covered files (T783) so scripts\guard-due.ps1 can
# answer "has this rule been checked against the suite as it now stands?".
# NOT under -TeethCheck: that run scores the analyzer against planted text and
# never observes the real suite.
if ($script:failures -eq 0 -and -not $TeethCheck) {
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $Repo 'scripts\guard-due.ps1') `
        update -Guard job-teardown -Repo $Repo 2>&1 | ForEach-Object { "  $_" }
}

""
Write-TestVerdict -Label 'T1517 JOB TEARDOWN' -Pass $script:passes -Fail $script:failures
