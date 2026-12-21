<#
.SYNOPSIS
  DOM-level acceptance test for the task dashboard PAGE (T565).

.DESCRIPTION
  test\win32\task-dashboard.ps1 covers the dashboard's HTTP surface, and the
  page's inline script is checked to PARSE - but nothing exercised the 74k of
  JS behind its buttons. A broken control was found by a human clicking it.

  This drives the real page in a real browser, against a stub server, and
  asserts what the clicks actually did:

    - the shell loads, renders, and reports no error;
    - the two-step unblock (T564) ARMS on the first click - posting nothing -
      and only the second click puts the task back in the queue;
    - an armed watch gets the other control (Reopen anyway, not primary);
    - a stale in-progress row resets to to-do;
    - a decision resolves with the option that was clicked, and refuses to
      resolve when neither an option nor a note was given;
    - a loop blocked by something only the user can fix (a spend limit) puts a
      bar across the top of the page with no interaction, naming the reason and
      when it clears - and that bar goes away by itself once the payload says
      the block has lifted (T1484);
    - the tasks table filters, opens a task dialog, and closes it again;
    - the data and digest views render without throwing.

  Why a stub server rather than the real one: the unblock and reset buttons
  POST to /api/status, which REWRITES REAL TASK FILES, and the real payload has
  no guaranteed blocked task, armed watch, stale row or open decision to click.
  The stub (test\win32\lib\dashboard-stub-server.js) serves the real page bytes
  and a payload captured from the real builder (`--once`) with those four
  shapes injected, records POSTs instead of performing them, and hands the
  recording back over /api/_posted. Nothing in the repo is written.

  The page itself is never edited: the stub appends one <script> tag loading
  test\win32\lib\dashboard-dom-selftest.js, so a green run is evidence about
  the shipped page rather than about test code living inside it.

  -NegativeControl is the demonstration that this harness can score red: it
  serves the page with the two-step guard disarmed, and the run MUST fail.

  No GUI, no desktop, no ghoztty processes - node + headless Edge only.
  ASCII-only by design (PS 5.1 on this box mangles non-ASCII on rewrite).
#>
[CmdletBinding()]
param(
    [int]$Port = 0,
    [switch]$NegativeControl
)

$ErrorActionPreference = 'Stop'
$Repo = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
. (Join-Path $PSScriptRoot 'lib\TestScore.ps1')
. (Join-Path $PSScriptRoot 'lib\FreePort.ps1')

$script:pass = 0
$script:fail = 0
$script:skipped = 0
function Assert([string]$label, [bool]$cond, [string]$detail = '') {
    if ($cond) { $script:pass++; Write-Host "  PASS $label" }
    else {
        $script:fail++
        Write-Host "  FAIL $label$(if ($detail) { ' -- ' + $detail })"
    }
}

$node = Get-Command node -ErrorAction SilentlyContinue
if (-not $node) {
    Write-TestAssertedNothing -Reason 'node is not installed on this box, so the dashboard page cannot be served'
}
$edge = @(
    "${env:ProgramFiles(x86)}\Microsoft\Edge\Application\msedge.exe",
    "$env:ProgramFiles\Microsoft\Edge\Application\msedge.exe"
) | Where-Object { $_ -and (Test-Path $_) } | Select-Object -First 1
if (-not $edge) {
    Write-TestAssertedNothing -Reason 'Edge is not installed on this box, so the page cannot be driven in a real browser'
}

$dash   = Join-Path $Repo 'scripts\task-dashboard.js'
$page   = Join-Path $Repo 'scripts\task-dashboard.page.html'
$stub   = Join-Path $PSScriptRoot 'lib\dashboard-stub-server.js'
$driver = Join-Path $PSScriptRoot 'lib\dashboard-dom-selftest.js'
foreach ($f in @($dash, $page, $stub, $driver)) {
    if (-not (Test-Path $f)) { Write-TestAssertedNothing -Reason "missing $f" }
}

# --- draw a port the OS just handed out -------------------------------------
# Drawn, never scanned out of a fixed range (T1991): this script and
# task-dashboard.ps1 both used to take the first free port in 7861-7880, so
# side by side in the acceptance pool one answered the other's requests.
$Port = Resolve-TestPort -Name 'stub' -Port $Port
$Base = "http://127.0.0.1:$Port"

function Get-Http([string]$url, [int]$timeoutSec = 30) {
    try {
        $r = Invoke-WebRequest -UseBasicParsing -Uri $url -TimeoutSec $timeoutSec
        return [pscustomobject]@{ Status = [int]$r.StatusCode; Body = [string]$r.Content }
    } catch [System.Net.WebException] {
        $resp = $_.Exception.Response
        if ($null -eq $resp) { return [pscustomobject]@{ Status = -1; Body = $_.Exception.Message } }
        $sr = New-Object System.IO.StreamReader ($resp.GetResponseStream())
        $body = $sr.ReadToEnd(); $sr.Close()
        return [pscustomobject]@{ Status = [int]$resp.StatusCode; Body = $body }
    }
}

Write-Host "dashboard DOM acceptance (T565) on port $Port$(if ($NegativeControl) { ' [NEGATIVE CONTROL]' })"

$work    = Join-Path $env:TEMP "dashboard-dom-$PID"
$dataJson = Join-Path $work 'payload.json'
$domFile  = Join-Path $work 'dom.html'
$profile  = Join-Path $work 'edge-profile'
New-Item -ItemType Directory -Force -Path $work | Out-Null

$srv = $null
try {
    # --- the fixture comes from the REAL payload builder --------------------
    # `--once` prints the same object /api/data serves, so the stub cannot be
    # serving a hand-written shape that has drifted from the real one.
    # The builder narrates a cold history cache on stderr ("building history
    # from N commits"). Under 'Stop', PS 5.1 turns that first line into a
    # terminating error that kills node BEFORE it writes the cache - so the
    # next run is just as cold, and the harness stayed red for good once more
    # than 20 tracker commits had landed since the cache was last written.
    $eap = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
    try { $payload = & $node.Source $dash --once 2>$null } finally { $ErrorActionPreference = $eap }
    $payloadText = ($payload -join "`n")
    Assert 'A1 the real builder produced a payload' `
        ($LASTEXITCODE -eq 0 -and $payloadText.Length -gt 1000) "exit=$LASTEXITCODE len=$($payloadText.Length)"
    if ($payloadText.Length -le 1000) { throw 'ABORT: no payload to serve; nothing else can be measured' }
    [System.IO.File]::WriteAllText($dataJson, $payloadText)

    # T1322: the builder carries `user-report: true` through as userReport, one
    # for one with the task files - the page's chip and filter read nothing else.
    $taskDir = Join-Path $Repo 'docs\design\windows-parity-tasks'
    $flagged = @(Get-ChildItem -Path $taskDir -Filter 'T*.md' | Where-Object {
        [System.IO.File]::ReadAllText($_.FullName) -match '(?m)^user-report:\s*true\s*$'
    }).Count
    $carried = & $node.Source -e "const d=JSON.parse(require('fs').readFileSync(process.argv[1],'utf8'));console.log(d.tasks.filter(t=>t.userReport===true).length)" $dataJson
    Assert 'A4 every task file marked user-report reaches the payload as one' `
        ($flagged -gt 0 -and [int]"$carried" -eq $flagged) "files=$flagged payload=$carried"

    # --- serve it -----------------------------------------------------------
    $stubArgs = @('"' + $stub + '"', '--page', '"' + $page + '"', '--driver', '"' + $driver + '"',
                  '--data', '"' + $dataJson + '"', '--port', $Port)
    if ($NegativeControl) { $stubArgs += @('--break', 'two-step') }
    # stderr: n/a - this starts node (the dashboard stub server), not ghoztty.
    $srv = Start-Process -FilePath $node.Source -ArgumentList ($stubArgs -join ' ') `
        -WorkingDirectory $Repo -WindowStyle Hidden -PassThru

    $up = $false
    foreach ($i in 1..40) {
        $r = Get-Http "$Base/api/data" 5
        if ($r.Status -eq 200) { $up = $true; break }
        Start-Sleep -Milliseconds 250
    }
    Assert 'A2 the stub serves the fixture within 10s' $up
    if (-not $up) { throw 'ABORT: stub never came up' }

    $html = (Get-Http "$Base/").Body
    Assert 'A3 the served page is the real page with the driver appended' `
        ($html -match 'function blockedCard\(' -and $html -match 'selftest-dom\.js')

    # --- drive it in a real browser -----------------------------------------
    # --dump-dom prints the DOM after the virtual time budget, which is how the
    # driver's verdict gets back here. A click path is not something an HTTP
    # probe can see; this can.
    & cmd /c "`"$edge`" --headless=new --disable-gpu --hide-scrollbars --no-first-run --user-data-dir=`"$profile`" --virtual-time-budget=30000 --dump-dom `"$Base/`" > `"$domFile`" 2>nul"
    # The launcher can return while a browser process it handed the run to is
    # still writing the redirected dump (seen 2026-12-21, T4515: every run,
    # HEAD included, died reading a dom.html "used by another process"). Wait
    # for THIS run's browser processes - the ones on its own profile dir - to
    # exit, then for the file to open, before reading it.
    $edgeWait = [Diagnostics.Stopwatch]::StartNew()
    while ($edgeWait.Elapsed.TotalSeconds -lt 90) {
        $live = @(Get-CimInstance Win32_Process -Filter "Name='msedge.exe'" -ErrorAction SilentlyContinue |
            Where-Object { $_.CommandLine -and $_.CommandLine.Contains($profile) })
        if ($live.Count -eq 0) { break }
        Start-Sleep -Milliseconds 500
    }
    $dom = ''
    while ((Test-Path $domFile) -and $edgeWait.Elapsed.TotalSeconds -lt 100) {
        try { $dom = [System.IO.File]::ReadAllText($domFile); break } catch { Start-Sleep -Milliseconds 500 }
    }

    $verdict = ([regex]::Match($dom, 'T565-DOM-SELFTEST [^<]*')).Value.Trim()
    Assert 'B1 the in-browser driver ran to a verdict' ($verdict -ne '') `
        'no verdict in the dumped DOM - the driver never finished'

    # Every check is reported individually, so a red run names the control that
    # broke rather than only the count.
    $checks = [regex]::Matches($dom, 'CHECK (PASS|FAIL) ([^<]*)')
    Assert 'B2 the driver reported its checks' ($checks.Count -ge 25) "got $($checks.Count)"
    foreach ($m in $checks) {
        $ok = $m.Groups[1].Value -eq 'PASS'
        Assert ("B* " + $m.Groups[2].Value.Trim()) $ok
    }

    # --- the clicks produced real requests, not just DOM text ---------------
    # Read back out of the recorder rather than trusting the page's own account
    # of itself: this is the half of the evidence the browser cannot fake.
    $postedRaw = (Get-Http "$Base/api/_posted").Body
    # PS 5.1's ConvertFrom-Json hands a JSON array back as ONE object, so @()
    # around it counts 1 no matter how many records there are. The extra
    # ForEach-Object is what unrolls it.
    $posts = @()
    try { $posts = @($postedRaw | ConvertFrom-Json | ForEach-Object { $_ }) } catch {}
    Assert 'C1 exactly the three intended requests were made' ($posts.Count -eq 3) `
        "got $($posts.Count): $postedRaw"
    $status = @($posts | Where-Object { $_.url -eq '/api/status' })
    $resolve = @($posts | Where-Object { $_.url -eq '/api/resolve' })
    Assert 'C2 two status flips, both to to-do' `
        ($status.Count -eq 2 -and @($status | Where-Object { $_.body.status -eq 'todo' }).Count -eq 2) `
        "got $($status.Count)"
    Assert 'C3 the unblock named the blocked task' `
        (@($status | Where-Object { $_.body.id -eq 'TX901' }).Count -eq 1)
    Assert 'C4 the reset named the stale task' `
        (@($status | Where-Object { $_.body.id -eq 'TX903' }).Count -eq 1)
    Assert 'C5 the decision resolved with the option that was clicked' `
        ($resolve.Count -eq 1 -and $resolve[0].body.id -eq 'DX90' -and $resolve[0].body.answer -eq 'fade') `
        $postedRaw
} catch {
    $script:fail++
    Write-Host "  FAIL suite aborted: $($_.Exception.Message)"
} finally {
    if ($srv -and -not $srv.HasExited) { Stop-Process -Id $srv.Id -Force -ErrorAction SilentlyContinue }
    Remove-Item $work -Recurse -Force -ErrorAction SilentlyContinue
}

if ($NegativeControl) {
    # The control passes when the run FAILED: a harness that stays green with
    # the two-step guard disarmed is not measuring the two-step guard.
    $caught = $script:fail -gt 0
    Write-Host ''
    Write-Host "NEGATIVE CONTROL: $($script:fail) failure(s) with the two-step guard disarmed"
    Complete-TestBody
    if ($caught) {
        Write-TestVerdict -Label 'T565 DASHBOARD DOM (negative control)' -Pass 1 -Fail 0 -Skipped 0
    } else {
        Write-TestVerdict -Label 'T565 DASHBOARD DOM (negative control)' -Pass 0 -Fail 1 -Skipped 0
    }
    return
}

# --- stamp (T783) -----------------------------------------------------------
Complete-TestBody
if ($script:fail -eq 0) {
    if ($script:skipped -gt 0) {
        "  stamp NOT updated: $($script:skipped) section(s) skipped, so this run did not cover the whole harness"
    } else {
        & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $Repo 'scripts\guard-due.ps1') `
            update -Guard dashboard-dom -Repo $Repo 2>&1 | ForEach-Object { "  $_" }
    }
}

Write-TestVerdict -Label 'T565 DASHBOARD DOM' -Pass $script:pass -Fail $script:fail -Skipped $script:skipped
