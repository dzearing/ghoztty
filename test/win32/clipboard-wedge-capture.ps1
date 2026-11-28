<#
.SYNOPSIS
  Acceptance test for scripts\clipboard-wedge-capture.ps1 (T2719).

.DESCRIPTION
  The 2026-10-27 clipboard wedge (OpenClipboard -> 5 for every process, no
  window named) has never been reproduced on purpose, so the capture that
  waits for it can only be proved in pieces:

    A. Get-ClipboardVerdict - the classification, mirrored from
       clipboard_open.classifyWindowless / isLockedInputDesktop, over
       fabricated probes (no clipboard touched).
    B. probe against the live clipboard answers one CLIPBOARD line.
    C. scan over a clean log does nothing at all (negative control: a lane
       with no wedge must not pay for a snapshot or print a line).
    D. scan over a log carrying `holder=held_unnamed` on a clipboard that is
       NOT wedged says so and writes nothing.
    E. A REAL hold by another process (a child with a message-only window,
       never shown): probe names it other_process with the child's pid, and a
       forced capture reads the user path as AFFECTED - so that field can go
       red - and lists the holder among the processes.
    F. With the verdict overridden to held_unnamed: scan captures, a second
       scan inside -MinIntervalMinutes is rate-limited, 0 lifts the limit.
    G. floor-lane.ps1 runs the scan over each lane log.

  No ghoztty exe, no window on any desktop. It holds the clipboard for a few
  seconds in E, under the shared clipboard-test mutex every clipboard test
  takes (T2353), so no other lane's test reads that hold as its own failure.
  ASCII-only by design.

  powershell -NoProfile -File test\win32\clipboard-wedge-capture.ps1
#>
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'

$script:passes = 0
$script:failures = 0
function Assert($name, $cond, $detail = '') {
    if ($cond) {
        "  PASS $name"
        $script:passes++
    } else {
        "  FAIL $name$(if ($detail) { " -- $detail" })"
        $script:failures++
    }
}

. (Join-Path $PSScriptRoot 'lib\TestScore.ps1')
$repo = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$capture = Join-Path $repo 'scripts\clipboard-wedge-capture.ps1'
. $capture

$work = Join-Path $env:TEMP ("t2719-wedge-{0}-{1}" -f $PID, (Get-Date -Format 'HHmmssfff'))
New-Item -ItemType Directory -Force -Path $work | Out-Null
$mutex = $null
$holder = $null

function Invoke-Capture {
    param([string[]]$CaptureArgs)
    $out = & powershell -NoProfile -ExecutionPolicy Bypass -File $capture @CaptureArgs 2>&1 | ForEach-Object { "$_" }
    return [pscustomobject]@{ Exit = $LASTEXITCODE; Text = ($out -join "`n") }
}
function Get-Snapshots([string]$Dir) { return @(Get-ChildItem $Dir -Filter 'wedge-*.json' -ErrorAction SilentlyContinue) }

try {
    ''
    '-- A. classification (fabricated probes)'
    $v = Get-ClipboardVerdict ([pscustomobject]@{ Open = $null; OpenOk = $true; LastError = 0 })
    Assert 'A1 an open that succeeds is free' ($v -eq 'free') $v
    $v = Get-ClipboardVerdict ([pscustomobject]@{ Open = $null; OpenOk = $false; LastError = 5; InputDesktop = 'Default'; InputDesktopError = 0 })
    Assert 'A2 refused, no window, unlocked desktop = held_unnamed (the wedge)' ($v -eq 'held_unnamed') $v
    $v = Get-ClipboardVerdict ([pscustomobject]@{ Open = $null; OpenOk = $false; LastError = 5; InputDesktop = 'Winlogon'; InputDesktopError = 0 })
    Assert 'A3 refused while the input desktop is Winlogon = desktop_locked' ($v -eq 'desktop_locked') $v
    $v = Get-ClipboardVerdict ([pscustomobject]@{ Open = $null; OpenOk = $false; LastError = 5; InputDesktop = $null; InputDesktopError = 5 })
    Assert 'A4 refused and the input desktop unopenable (5) = desktop_locked' ($v -eq 'desktop_locked') $v
    $v = Get-ClipboardVerdict ([pscustomobject]@{ Open = $null; OpenOk = $false; LastError = 5; InputDesktop = $null; InputDesktopError = 1400 })
    Assert 'A5 any other desktop-open failure does not widen to locked' ($v -eq 'held_unnamed') $v
    $v = Get-ClipboardVerdict ([pscustomobject]@{ Open = $null; OpenOk = $false; LastError = 1418; InputDesktop = 'Default' })
    Assert 'A6 a failure that is not a refusal is unknown, never excused' ($v -eq 'unknown') $v
    $v = Get-ClipboardVerdict ([pscustomobject]@{ Open = [pscustomobject]@{ Pid = $PID }; OpenOk = $false })
    Assert 'A7 a named window of this process is this_process' ($v -eq 'this_process') $v
    $v = Get-ClipboardVerdict ([pscustomobject]@{ Open = [pscustomobject]@{ Pid = 4 }; OpenOk = $false })
    Assert 'A8 a named window of another process is other_process' ($v -eq 'other_process') $v

    # The clipboard is about to be probed and, in E, held: take the turn every
    # clipboard test takes (T2353) so another lane's oracle cannot land on it.
    $mutex = New-Object System.Threading.Mutex($false, 'Local\ghoztty-viewer-clipboard-test')
    $got = $false
    try { $got = $mutex.WaitOne(120000) } catch [System.Threading.AbandonedMutexException] { $got = $true }
    Assert 'A9 the shared clipboard-test turn was taken' $got 'another clipboard test held it for 120s'

    ''
    '-- B. live probe'
    $r = Invoke-Capture @('probe')
    "  $($r.Text)"
    Assert 'B1 probe exits 0' ($r.Exit -eq 0) "exit $($r.Exit)"
    Assert 'B2 probe answers one CLIPBOARD line with every field' ($r.Text -match '^CLIPBOARD (free|this_process|other_process|held_unnamed|desktop_locked|unknown) \(open_ok=\S+ last_error=\d+ open_window=.* owner=.* input_desktop=\S+ seq=\d+\)$') $r.Text
    $liveFree = $r.Text -match '^CLIPBOARD free '

    ''
    '-- C. scan over a clean log (negative control)'
    $clean = Join-Path $work 'clean.log'
    Set-Content -Path $clean -Value @('test 1/3 ok', 'copy[x] clipboard oracle stepped aside: held by another process (holder=other_process pid=9)') -Encoding ASCII
    $dirC = Join-Path $work 'C'
    $r = Invoke-Capture @('scan', '-LogPath', $clean, '-OutDir', $dirC)
    Assert 'C1 exits 0' ($r.Exit -eq 0) "exit $($r.Exit)"
    Assert 'C2 prints nothing' ([string]::IsNullOrWhiteSpace($r.Text)) $r.Text
    Assert 'C3 writes no snapshot' (@(Get-Snapshots $dirC).Count -eq 0) ''
    $r = Invoke-Capture @('scan', '-LogPath', (Join-Path $work 'missing.log'), '-OutDir', $dirC)
    Assert 'C4 a missing log is a line, not a throw' ($r.Exit -eq 0 -and $r.Text -match 'no log at') $r.Text

    ''
    '-- D. the token on a clipboard that is not wedged'
    $wedged = Join-Path $work 'wedged.log'
    Set-Content -Path $wedged -Value @('ok', 'warning: clipboard round trip stepped aside: the clipboard open is refused with no holding window named (holder=held_unnamed pid=0 image='''' last_error=5)') -Encoding ASCII
    $dirD = Join-Path $work 'D'
    $r = Invoke-Capture @('scan', '-LogPath', $wedged, '-OutDir', $dirD)
    Assert 'D1 the token is seen and its line named' ($r.Text -match 'CLIPBOARD WEDGE seen in .*\(line 2\)') $r.Text
    if ($liveFree) {
        Assert 'D2 a free clipboard is not captured, and it says why' ($r.Text -match "not captured: the verdict is 'free'") $r.Text
        Assert 'D3 no snapshot' (@(Get-Snapshots $dirD).Count -eq 0) ''
    } else {
        "  NOTE D2/D3 not scored: the live clipboard is not free right now ($($r.Text -split "`n" | Select-Object -Index 1))"
    }

    ''
    '-- E. a real hold by another process'
    $ready = Join-Path $work 'held.txt'
    $stop = Join-Path $work 'stop.txt'
    $holdScript = Join-Path $work 'hold.ps1'
    Set-Content -Path $holdScript -Encoding ASCII -Value @"
Add-Type -TypeDefinition @'
using System; using System.Runtime.InteropServices;
public static class H {
  [DllImport("user32.dll", SetLastError=true, CharSet=CharSet.Unicode)] public static extern IntPtr CreateWindowExW(uint e, string c, string n, uint s, int x, int y, int w, int h, IntPtr p, IntPtr m, IntPtr i, IntPtr a);
  [DllImport("user32.dll", SetLastError=true)] public static extern bool OpenClipboard(IntPtr h);
  [DllImport("user32.dll")] public static extern bool CloseClipboard();
  [DllImport("user32.dll")] public static extern bool DestroyWindow(IntPtr h);
}
'@
`$w = [H]::CreateWindowExW(0, 'STATIC', 'ghoztty-t2719-holder', 0, 0, 0, 0, 0, [IntPtr](-3), [IntPtr]::Zero, [IntPtr]::Zero, [IntPtr]::Zero)
if (-not [H]::OpenClipboard(`$w)) { Set-Content -Path '$ready' -Value "FAILED `$([Runtime.InteropServices.Marshal]::GetLastWin32Error())"; exit 1 }
Set-Content -Path '$ready' -Value "HELD `$PID"
`$deadline = (Get-Date).AddSeconds(60)
while (-not (Test-Path '$stop') -and (Get-Date) -lt `$deadline) { Start-Sleep -Milliseconds 100 }
[H]::CloseClipboard() | Out-Null; [H]::DestroyWindow(`$w) | Out-Null
"@
    $holder = Start-Process powershell -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $holdScript) -WindowStyle Hidden -PassThru
    $null = $holder.Handle
    $deadline = (Get-Date).AddSeconds(30)
    while (-not (Test-Path $ready) -and (Get-Date) -lt $deadline -and -not $holder.HasExited) { Start-Sleep -Milliseconds 100 }
    $readyText = if (Test-Path $ready) { (Get-Content $ready -Raw).Trim() } else { '' }
    Assert 'E1 the child took the clipboard' ($readyText -match '^HELD (\d+)$') "child said '$readyText'"
    $heldPid = if ($readyText -match '^HELD (\d+)$') { [int]$Matches[1] } else { -1 }
    if ($heldPid -gt 0) {
        $r = Invoke-Capture @('probe')
        "  $($r.Text)"
        Assert 'E2 probe names other_process' ($r.Text -match '^CLIPBOARD other_process ') $r.Text
        Assert 'E3 ...and the holding pid' ($r.Text -match "open_window=0x[0-9A-F]+ pid=$heldPid ") $r.Text
        $dirE = Join-Path $work 'E'
        $r = Invoke-Capture @('capture', '-OutDir', $dirE)
        Assert 'E4 an unforced capture of a NAMED holder writes nothing (only the unexplained wedge is captured)' (@(Get-Snapshots $dirE).Count -eq 0 -and $r.Text -match "verdict is 'other_process'") $r.Text
        $r = Invoke-Capture @('capture', '-Force', '-OutDir', $dirE)
        Assert 'E5 a forced capture writes one snapshot' (@(Get-Snapshots $dirE).Count -eq 1) $r.Text
        Assert 'E6 ...and says the user is affected' ($r.Text -match 'USER AFFECTED') $r.Text
        $snapFile = Get-Snapshots $dirE | Select-Object -First 1
        if ($snapFile) {
            $j = Get-Content $snapFile.FullName -Raw | ConvertFrom-Json
            Assert 'E7 snapshot verdict is other_process' ($j.verdict -eq 'other_process') $j.verdict
            Assert 'E8 user_path.affected is true with 5 refusals' ($j.user_path.affected -eq $true -and @($j.user_path.attempts).Count -eq 5 -and -not (@($j.user_path.attempts) -contains 0)) ($j.user_path.attempts -join ',')
            Assert 'E9 the holder is in the process list' (@($j.processes | Where-Object { $_.pid -eq $heldPid }).Count -eq 1) ''
            Assert 'E10 the window-station table was read' ($j.winsta_type -ge 0 -and $j.winsta_status -eq '0x00000000' -and @($j.winsta_holders).Count -gt 1) "type=$($j.winsta_type) status=$($j.winsta_status) n=$(@($j.winsta_holders).Count)"
            Assert 'E11 ...and the holder holds a window-station handle' (@($j.winsta_holders | Where-Object { $_.pid -eq $heldPid }).Count -eq 1) ''
            Assert 'E12 the snapshot names the open window' ($j.probe.Open.Pid -eq $heldPid) ''
        }
    }
    Set-Content -Path $stop -Value 'stop'
    if ($holder -and -not $holder.WaitForExit(15000)) { Stop-Process -Id $holder.Id -Force -ErrorAction SilentlyContinue }
    $r = Invoke-Capture @('probe')
    Assert 'E13 releasing the hold frees the clipboard again' ($r.Text -match '^CLIPBOARD (free|desktop_locked) ') $r.Text
    $mutex.ReleaseMutex(); $mutex.Dispose(); $mutex = $null

    ''
    '-- F. capture and rate limit (verdict overridden: the wedge cannot be built)'
    $dirF = Join-Path $work 'F'
    $r = Invoke-Capture @('scan', '-LogPath', $wedged, '-OutDir', $dirF, '-VerdictOverride', 'held_unnamed')
    Assert 'F1 the wedge token is captured' (@(Get-Snapshots $dirF).Count -eq 1 -and $r.Text -match 'CLIPBOARD WEDGE CAPTURED: ') $r.Text
    $j = Get-Content (Get-Snapshots $dirF | Select-Object -First 1).FullName -Raw | ConvertFrom-Json
    Assert 'F2 the snapshot records the override and the log it came from' ($j.trigger -match 'verdict override: held_unnamed' -and $j.trigger -match 'wedged\.log') $j.trigger
    Assert 'F3 the snapshot carries processes and a user-path verdict' (@($j.processes).Count -gt 10 -and $null -ne $j.user_path.affected) ''
    $r = Invoke-Capture @('scan', '-LogPath', $wedged, '-OutDir', $dirF, '-VerdictOverride', 'held_unnamed')
    Assert 'F4 a second scan inside 30 min is rate-limited' (@(Get-Snapshots $dirF).Count -eq 1 -and $r.Text -match 'capture skipped: the newest snapshot') $r.Text
    $r = Invoke-Capture @('scan', '-LogPath', $wedged, '-OutDir', $dirF, '-VerdictOverride', 'held_unnamed', '-MinIntervalMinutes', '0')
    Assert 'F5 -MinIntervalMinutes 0 lifts the limit' (@(Get-Snapshots $dirF).Count -eq 2) $r.Text

    ''
    '-- G. wiring'
    $fl = Get-Content (Join-Path $repo 'scripts\floor-lane.ps1') -Raw
    Assert 'G1 floor-lane.ps1 scans every lane log' ($fl -match "clipboard-wedge-capture\.ps1'" -and $fl -match '& \$wedgeCapture scan -LogPath \$log') ''

    Complete-TestBody
}
finally {
    if ($holder -and -not $holder.HasExited) { Stop-Process -Id $holder.Id -Force -ErrorAction SilentlyContinue }
    if ($mutex) { try { $mutex.ReleaseMutex() } catch {} ; $mutex.Dispose() }
    Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue
}

if ($script:failures -eq 0) {
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $repo 'scripts\guard-due.ps1') `
        update -Guard clipboard-wedge-capture -Repo $repo 2>&1 | ForEach-Object { "  $_" }
}

''
Write-TestVerdict -Label 'T2719 CLIPBOARD-WEDGE-CAPTURE' -Pass $script:passes -Fail $script:failures
