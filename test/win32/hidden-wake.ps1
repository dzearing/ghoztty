# T3298 acceptance: output to a pane that is not drawing does not wake its
# renderer once per output batch.
#
# Every output batch a pane parses asks its renderer thread to draw. T3061
# coalesced those requests behind one flag: a request notifies only when the
# flag is clear, and the renderer cleared it at the top of EVERY wakeup. A
# pane that is not drawing - hidden (minimized, a background tab), or holding
# output for its pace cap (T3761: another window, 20 fps) - is woken, builds
# nothing, and returns; the next batch found the flag clear and woke it
# again. A background flood woke the thread once per batch for nothing.
# Since T3298 the flag is cleared only when a frame is actually built.
#
# The oracle is the app's own count (GHOZTTY_PERF=1): once a second, per
# pane, `perf queue_render_per_s=<requests> target=<pane> notifies_per_s=<n>`
# - n is the wakeups the requests actually posted after coalescing. The
# measured pane floods (a powershell loop writing lines with no sleep), so
# requests stay in the thousands a second throughout.
#
#   A1  shown, another window in use: the pane is paced (20 fps), and the
#       wakeups posted stay near the pace (<= 40/s) while requests run in the
#       hundreds or more. Before T3298 every wakeup that only armed the pace
#       timer posted, so n tracked the batch rate.
#   B1  minimized (the renderer is told it is hidden): requests continue and
#       the wakeups posted drop to ~0 (mean <= 1/s). Before T3298, one per
#       batch.
#   B2  (T4349) the window stays minimized past 40 s while the pane floods:
#       long enough that the renderer mailbox, which nothing drained while
#       hidden, used to fill and freeze the window on restore.
#   C2  restored: the window answers a bounded +list (<= 15 s) naming the
#       pane - the GUI thread did not park on a full renderer mailbox.
#   C1  restored: wakeups resume (mean >= 1/s) - the flag left set while
#       hidden was cleared by the frame the reveal built. A flag that never
#       cleared would be a pane that stopped repainting (T40).
#
# Runs on a BACKGROUND desktop (lib\TestDesktop.ps1); nothing takes the
# user's foreground - asserted by the foreground watcher, not assumed.
#
# -NegativeControl leaves the window shown where B minimizes it: B1 MUST fail.
#
#   powershell -NoProfile -File test\win32\hidden-wake.ps1

param([string]$ExePath, [switch]$NegativeControl, [switch]$Interactive)

. (Join-Path $PSScriptRoot 'lib\CleanSlate.ps1')
$ErrorActionPreference = 'Stop'
$repo = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
$exe = Join-Path $repo 'zig-out\bin\ghoztty.exe'
if ($ExePath) { $exe = $ExePath }
$cli = [System.IO.Path]::ChangeExtension($exe, '.com')
if (-not (Test-Path $cli)) { $cli = $exe }

$env:GHOZTTY_PIPE_SUFFIX = "-hidwake$PID"
$tmp = Join-Path $env:TEMP "ghoztty-t3298-$PID"
New-Item -ItemType Directory -Force $tmp | Out-Null
$counter = Join-Path $tmp 'n.txt'
$flood = Join-Path $tmp 'flood.ps1'
$errlog = Join-Path $tmp 'app-stderr.log'

. (Join-Path $PSScriptRoot 'lib\TestDesktop.ps1')
. (Join-Path $PSScriptRoot 'lib\TestScore.ps1')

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

function Get-FloodN {
    try { return [int]([System.IO.File]::ReadAllText($counter).Trim()) } catch { return -1 }
}

# Every `perf queue_render_per_s` sample in the app log, in order.
function Get-QueueSamples {
    $out = New-Object System.Collections.Generic.List[object]
    if (-not (Test-Path $errlog)) { return $out }
    $lines = @()
    try {
        $fs = [System.IO.File]::Open($errlog, 'Open', 'Read', 'ReadWrite')
        try { $lines = (New-Object System.IO.StreamReader($fs)).ReadToEnd() -split "`r?`n" } finally { $fs.Dispose() }
    } catch { return $out }
    foreach ($l in $lines) {
        if ($l -match 'perf queue_render_per_s=(\d+) target=(\S+) notifies_per_s=(\d+)') {
            $out.Add([pscustomobject]@{ Q = [double]$Matches[1]; Target = $Matches[2]; N = [double]$Matches[3] })
        }
    }
    return $out
}

# The samples for $Target logged during the next $Ms.
function Measure-Phase([string]$Target, [int]$Ms) {
    $before = @(Get-QueueSamples).Count
    # settle: the measurement window itself - the app logs one perf sample per second, so the phase is a span of wall time
    Start-Sleep -Milliseconds $Ms
    $all = @(Get-QueueSamples)
    $mine = @()
    for ($i = $before; $i -lt $all.Count; $i++) { if ($all[$i].Target -eq $Target) { $mine += $all[$i] } }
    $q = 0.0; $n = 0.0
    if ($mine.Count) {
        $q = ($mine | Measure-Object -Property Q -Average).Average
        $n = ($mine | Measure-Object -Property N -Average).Average
    }
    return [pscustomobject]@{ Count = $mine.Count; Q = [math]::Round($q, 1); N = [math]::Round($n, 1); Ns = (@($mine | ForEach-Object { $_.N }) -join ',') }
}

$floodBody = @'
param([string]$Counter)
$n = 0
$pad = 'x' * 60
$w = [Console]::Out
while ($true) {
    $n++
    $w.Write("flood-$n $pad`n")
    if (($n % 500) -eq 0) { $w.Flush(); try { [System.IO.File]::WriteAllText($Counter, "$n") } catch { } }
}
'@

[void](Stop-RepoGhoztty -Exe $exe -AppOnly -SettleMs 500)
Start-TestForegroundWatch
[void](New-TestDesktop -Interactive:$Interactive)
$env:GHOZTTY_PERF = '1'

try {
    [System.IO.File]::WriteAllText($flood, $floodBody)
    $app = Start-OnTestDesktop -Exe $exe -StdErr $errlog -Arguments @('--config-default-files=false',
        '--background=#000000', '--session-persistence=false', '--confirm-close-surface=false')
    if ($app.Process -and $app.Process.HasExited) { Write-Host 'SETUP FAIL: GUI died at launch'; exit 1 }
    $anchor = Wait-TestWindow -ProcessId $app.Pid -Class 'GhozttyWindow'
    if ($anchor -eq [IntPtr]::Zero) { Write-Host 'SETUP FAIL: top window not found'; exit 1 }
    Assert (-not (Test-TestDesktopLeak -ProcessId $app.Pid)) 'window is NOT enumerable on the interactive desktop'

    $cmd = "powershell.exe -NoProfile -ExecutionPolicy Bypass -File `"$flood`" `"$counter`""
    Assert ((Invoke-Cli "+new-window --target=hw --name=hwp `"--command=$cmd`"") -eq 0) "setup: the measured window with the flood ($(Get-CliErr))"
    $top = [IntPtr]::Zero
    $deadline = (Get-Date).AddSeconds(20)
    while ($top -eq [IntPtr]::Zero -and (Get-Date) -lt $deadline) {
        foreach ($w in @(Get-TestWindows -ProcessId $app.Pid -Class 'GhozttyWindow')) {
            if ([int64]$w.Hwnd -ne [int64]$anchor) { $top = [IntPtr][int64]$w.Hwnd }
        }
        if ($top -eq [IntPtr]::Zero) { Start-Sleep -Milliseconds 250 }
    }
    if ($top -eq [IntPtr]::Zero) { throw 'the measured window did not open' }

    # Side by side and never overlapping, so only B hides the window. The
    # anchor is focused afterwards, so the measured window is "another
    # window, mostly on view": the background pace (T3761).
    $wa = Get-TestWorkArea
    $mw = [math]::Min(900, [int]($wa.Width * 0.5))
    [void](Set-TestWindowPos -Window $top -X ($wa.Left + 10) -Y ($wa.Top + 10) -Width $mw -Height 500)
    $ax = $wa.Left + $mw + 30
    $aw = [math]::Min(420, $wa.Width - $mw - 40)
    [void](Set-TestWindowPos -Window $anchor -X $ax -Y ($wa.Top + 10) -Width $aw -Height 300)
    [void](Invoke-Cli '+new-window --target=hwanchor --name=hwanchorp --focus')
    $deadline = (Get-Date).AddSeconds(20)
    while ((Get-FloodN) -lt 2000 -and (Get-Date) -lt $deadline) { Start-Sleep -Milliseconds 200 }
    if ((Get-FloodN) -lt 2000) { throw "the flood never ran (counter $(Get-FloodN))" }

    # The measured pane is the target with the most requests.
    $warm = Measure-Phase -Target '' -Ms 3000
    $byTarget = @(Get-QueueSamples | Group-Object Target | Sort-Object { ($_.Group | Measure-Object -Property Q -Sum).Sum } -Descending)
    if (-not $byTarget.Count) { throw 'no perf queue_render samples in the app log (GHOZTTY_PERF not honoured?)' }
    $target = $byTarget[0].Name
    Write-Host "  flooding pane: target=$target"

    Write-Host '== A: shown, another window in use - paced'
    $a = Measure-Phase -Target $target -Ms 5000
    Write-Host "  samples=$($a.Count) requests/s=$($a.Q) wakeups/s=$($a.N) [$($a.Ns)]"
    Assert ($a.Count -ge 3 -and $a.Q -ge 200) "A setup: the pane floods while shown ($($a.Q) requests/s >= 200 over $($a.Count) samples)"
    Assert ($a.N -le 40) "A1 shown and paced, wakeups posted stay near the pace ($($a.N)/s <= 40, against $($a.Q) requests/s)"

    Write-Host '== B: minimized - hidden'
    if (-not $NegativeControl) { [void](Send-TestSysCommand -Window $top -Command minimize) }
    else { Write-Host '  (negative control: the window was never minimized; B1 must fail)' }
    # settle: the per-second perf sample in flight straddles the minimize; let it close before the hidden window opens
    Start-Sleep -Milliseconds 1500
    $b =Measure-Phase -Target $target -Ms 6000
    Write-Host "  samples=$($b.Count) requests/s=$($b.Q) wakeups/s=$($b.N) [$($b.Ns)]"
    Assert ($b.Count -ge 3 -and $b.Q -ge 200) "B setup: the pane still floods while minimized ($($b.Q) requests/s >= 200 over $($b.Count) samples)"
    Assert ($b.N -le 1) "B1 minimized, wakeups posted drop to ~0 ($($b.N)/s <= 1, against $($b.Q) requests/s)"

    # T4349: stay hidden past 40 s in all. The flooding pane's cursor-blink
    # reset (one per 500 ms of output) used to fill the 64-slot renderer
    # mailbox in ~32 s once nothing woke the hidden renderer to drain it, and
    # the restore's `.visible` push then parked the GUI thread for good.
    # settle: the hidden span IS the condition under test - the mailbox fills with wall time, not with an event
    Start-Sleep -Seconds 36
    Assert ((Get-FloodN) -gt 0) "B2 setup: the pane flooded through 40+ s hidden (counter $(Get-FloodN))"

    Write-Host '== C: restored - wakeups resume, the pane catches up'
    if (-not $NegativeControl) { [void](Send-TestSysCommand -Window $top -Command restore) }
    # The window must still answer after the long hide (T4349): a CLI call
    # into it, bounded, rather than one that would hang the harness with it.
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    # persistence: a CLI invocation - it opens no window, so there is nothing to restore.
    $p = Start-Process -FilePath $cli -ArgumentList '+list' -NoNewWindow -PassThru `
        -RedirectStandardOutput "$tmp\c2out.txt" -RedirectStandardError "$tmp\c2err.txt"
    [void]$p.Handle
    $answered = $p.WaitForExit(15000)
    if (-not $answered) { try { $p.Kill() } catch { } }
    $listOut = "$(Get-Content "$tmp\c2out.txt" -Raw -ErrorAction SilentlyContinue)"
    Assert ($answered -and $listOut -match 'hwp') "C2 restored after 40+ s hidden, the window still answers +list in $($sw.ElapsedMilliseconds) ms (<= 15000) and lists the pane"
    # settle: the per-second perf sample in flight straddles the restore; let it close before the shown window opens
    Start-Sleep -Milliseconds 1000
    $c =Measure-Phase -Target $target -Ms 4000
    Write-Host "  samples=$($c.Count) requests/s=$($c.Q) wakeups/s=$($c.N) [$($c.Ns)]"
    Assert ($c.N -ge 1) "C1 restored, wakeups resume ($($c.N)/s >= 1): the flag held while hidden was cleared"

    $crashed = (Test-Path $errlog) -and (Select-String -Path $errlog -Pattern 'Segmentation fault|panic' -Quiet)
    Assert (-not $crashed) 'no segfault or panic in the app log'
    Assert (-not (Test-TestDesktopLeak -ProcessId $app.Pid)) 'GUI never became visible on the interactive desktop'
} catch {
    $script:fail++
    Write-Host "FAIL  the run terminated: $($_.Exception.Message)" -ForegroundColor Red
    Write-Host "      at $($_.InvocationInfo.ScriptLineNumber): $($_.InvocationInfo.Line.Trim())"
} finally {
    Remove-Item Env:GHOZTTY_PERF -ErrorAction SilentlyContinue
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
if ($script:fail -eq 0 -and -not $NegativeControl) {
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $repo 'scripts\guard-due.ps1') `
        update -Guard hidden-wake -Repo $repo 2>&1 | ForEach-Object { "  $_" }
}

Write-Host ''
Write-TestVerdict -Pass $script:pass -Fail $script:fail -Skipped $script:skipped -Label 'HIDDEN WAKE ACCEPTANCE'
