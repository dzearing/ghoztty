# T4567 acceptance: a program's zero-distance keep-awake nudge is not a person.
#
# Unreal Editor sends a zero-distance SendInput mouse move every 50 s. Because
# GetLastInputInfo counts it, lib\UserPresence.ps1 read "input 44s ago" all
# night on 2026-12-23 and D104's night window never opened with nobody at the
# box. lib\InputClock.ps1 is a passive raw-input listener that labels those
# ticks; UserPresence discounts GetLastInputInfo only when the clock labelled
# that exact tick machine input.
#
# Arms:
#   A. The classification (pure): only an injected (no device), relative,
#      button-less, zero-movement mouse event is machine input. A key, a click,
#      a 1 px move, a real device and an absolute move are a person.
#   B. The tick resolution (pure, constructed clocks): the last input is
#      discounted to the clock's human tick only when it IS the machine tick and
#      a person came strictly earlier; a person at the same instant, a person
#      after, a stale heartbeat, a rebooted tick counter, no clock, and the
#      49.7-day wrap all keep GetLastInputInfo's reading.
#   C. The verdicts (pure): Resolve-UserPresence names the deciding signal; a
#      present-on-input night check with no running clock is its own kind
#      (present-unverified), and a night lost to it is flagged, while a night
#      lost to a verified person is not.
#   D. -Live only (declared in lib\TestDesktop.ps1; a sweep never passes it, and
#      Assert-UserAbsent ends the run while somebody is at the box): this script hosts its OWN clock (private file and
#      mutex), sends a zero-distance move - the injector - and Get-UserPresence
#      names it as ignored machine input and does not use its tick; the
#      positive control, a 1 px move and back (real-input shaped), is counted
#      as a person. With the clock file gone the same present verdict is
#      Unverified. A second Start is a no-op, and Stop ends the thread.
#
# D moves the real pointer by one pixel and straight back; it opens no window
# and takes no focus. The pure run stamps guard input-clock; a green -Live run
# stamps input-clock-live.
#
#   powershell -NoProfile -File test\win32\input-clock.ps1 [-Live]
param([switch]$Live)

$ErrorActionPreference = 'Continue'
. (Join-Path $PSScriptRoot 'lib\TestScore.ps1')

$script:failures = 0
$script:passes = 0
$script:skipped = 0
$script:liveOptOut = 0
function Assert($name, $cond) {
    if ($cond) { Write-Host "  PASS $name"; $script:passes++ }
    else { Write-Host "  FAIL $name" -ForegroundColor Red; $script:failures++ }
}
function Say($m) { Write-Host $m }

if ($Live) {
    # Before any override below: the gate asks the BOX's own input clock.
    . (Join-Path $PSScriptRoot 'lib\UserPresence.ps1')
    Assert-UserAbsent -CarryOwnInput
}

$saved = @{ CLK = $env:GHOZTTY_TEST_INPUT_CLOCK; MTX = $env:GHOZTTY_TEST_INPUT_CLOCK_MUTEX; FORCE = $env:GHOZTTY_TEST_FORCE_USER_PRESENCE; THR = $env:GHOZTTY_TEST_PRESENCE_IDLE_SECONDS }
$clockPath = Join-Path ([IO.Path]::GetTempPath()) "ghoztty-input-clock-test-$PID.json"
$env:GHOZTTY_TEST_INPUT_CLOCK = $clockPath
$env:GHOZTTY_TEST_INPUT_CLOCK_MUTEX = "Local\GhozttyInputClockTest$PID"
Remove-Item Env:GHOZTTY_TEST_FORCE_USER_PRESENCE -ErrorAction SilentlyContinue

. (Join-Path $PSScriptRoot 'lib\UserPresence.ps1')
. (Join-Path $PSScriptRoot '..\..\scripts\lib\NightWindow.ps1')

try {
    Say "A. classification"
    Assert 'A1 injected zero-distance relative move is machine' ([GhozttyInputClock]::IsMachine(0, 0, 0, 0, 0, 0))
    Assert 'A2 a 1 px injected move is a person' (-not [GhozttyInputClock]::IsMachine(0, 0, 0, 0, 1, 0))
    Assert 'A3 a zero move from a real device is a person' (-not [GhozttyInputClock]::IsMachine(0, 0x1234, 0, 0, 0, 0))
    Assert 'A4 an injected click with no movement is a person' (-not [GhozttyInputClock]::IsMachine(0, 0, 0, 1, 0, 0))
    Assert 'A5 an injected absolute move is a person' (-not [GhozttyInputClock]::IsMachine(0, 0, 1, 0, 0, 0))
    Assert 'A6 a key is a person' (-not [GhozttyInputClock]::IsMachine(1, 0, 0, 0, 0, 0))

    Say "B. tick resolution"
    $utc = [datetime]'2026-12-23T02:00:00Z'
    $now = [uint32]1000000
    function New-Clock([uint32]$hb, [datetime]$hbUtc, [uint32]$human, [uint32]$machine) {
        [pscustomobject]@{ heartbeatTick = $hb; heartbeatUtc = $hbUtc.ToString('o'); lastHumanTick = $human; lastMachineTick = $machine; machineCount = 7; shape = [GhozttyInputClock]::Shape }
    }
    $ok = New-Clock ($now - 5000) $utc.AddSeconds(-5) ($now - 900000) ($now - 2000)
    $r = Resolve-HumanInputTick -Clock $null -LastInputTick ($now - 2000) -NowTick $now -NowUtc $utc
    Assert 'B1 no clock: absent, GetLastInputInfo stands' ($r.State -eq 'absent' -and $r.Tick -eq ($now - 2000) -and -not $r.Machine)
    $r = Resolve-HumanInputTick -Clock $ok -LastInputTick ($now - 2000) -NowTick $now -NowUtc $utc
    Assert 'B2 the last input IS the machine tick: discounted to the person' ($r.State -eq 'running' -and $r.Machine -and $r.Tick -eq ($now - 900000) -and $r.MachineCount -eq 7)
    $r = Resolve-HumanInputTick -Clock $ok -LastInputTick ($now - 1950) -NowTick $now -NowUtc $utc
    Assert 'B3 within the slack of the machine tick still counts as it' ($r.Machine)
    $r = Resolve-HumanInputTick -Clock $ok -LastInputTick ($now - 500) -NowTick $now -NowUtc $utc
    Assert 'B4 a later input the clock did not label machine stands' (-not $r.Machine -and $r.Tick -eq ($now - 500))
    $same = New-Clock ($now - 5000) $utc.AddSeconds(-5) ($now - 2030) ($now - 2000)
    $r = Resolve-HumanInputTick -Clock $same -LastInputTick ($now - 2000) -NowTick $now -NowUtc $utc
    Assert 'B5 a person at the same instant wins' (-not $r.Machine -and $r.Tick -eq ($now - 2000))
    $stale = New-Clock ($now - 120000) $utc.AddSeconds(-120) ($now - 900000) ($now - 2000)
    $r = Resolve-HumanInputTick -Clock $stale -LastInputTick ($now - 2000) -NowTick $now -NowUtc $utc
    Assert 'B6 a stale heartbeat discounts nothing' ($r.State -eq 'stale' -and -not $r.Machine -and $r.Tick -eq ($now - 2000))
    $reboot = New-Clock ($now + 400000) $utc.AddSeconds(-5) ($now - 900000) ($now - 2000)
    $r = Resolve-HumanInputTick -Clock $reboot -LastInputTick ($now - 2000) -NowTick $now -NowUtc $utc
    Assert 'B7 tick and wall clocks disagree (reboot): stale' ($r.State -eq 'stale' -and -not $r.Machine)
    $none = New-Clock ($now - 5000) $utc.AddSeconds(-5) ($now - 900000) 0
    $r = Resolve-HumanInputTick -Clock $none -LastInputTick ($now - 2000) -NowTick $now -NowUtc $utc
    Assert 'B8 a running clock that never saw machine input changes nothing' ($r.State -eq 'running' -and -not $r.Machine -and $r.MachineAgo -eq -1)
    $wn = [uint32]1500
    $wrap = New-Clock ([uint32]4294967000) $utc.AddSeconds(-1.796) ([uint32]4294000000) ([uint32]1000)
    $r = Resolve-HumanInputTick -Clock $wrap -LastInputTick ([uint32]1000) -NowTick $wn -NowUtc $utc
    Assert 'B9 across the 49.7-day wrap: still discounted to the person' ($r.State -eq 'running' -and $r.Machine -and $r.Tick -eq [uint32]4294000000)
    $broken = [pscustomobject]@{ heartbeatTick = 'x' }
    $r = Resolve-HumanInputTick -Clock $broken -LastInputTick ($now - 2000) -NowTick $now -NowUtc $utc
    Assert 'B10 an unreadable clock is absent' ($r.State -eq 'absent' -and -not $r.Machine)

    Say "C. verdicts"
    $p = Resolve-UserPresence -IdleSeconds 10 -IdleThreshold 300
    Assert 'C1 present on input names the input signal' ($p.Present -and $p.Signal -eq 'input')
    $p = Resolve-UserPresence -IdleSeconds 900 -IdleThreshold 300 -NotificationState 3
    Assert 'C2 a fullscreen D3D game names the session signal' ($p.Present -and $p.Signal -eq 'session')
    $p = Resolve-UserPresence -IdleSeconds 900 -IdleThreshold 300
    Assert 'C3 absent names no signal' (-not $p.Present -and $p.Signal -eq 'none')
    $night = [datetime]'2026-12-23T01:00:00'
    $w = Resolve-NightWindow -Now $night -Lane 'a' -Present $true -PresenceReason 'keyboard/mouse input 44s ago' -Display 'on' -PresenceUnverified $true
    Assert 'C4 present on unverified input is its own kind' (-not $w.Open -and $w.Kind -eq 'present-unverified')
    $w = Resolve-NightWindow -Now $night -Lane 'a' -Present $true -PresenceReason 'keyboard/mouse input 44s ago' -Display 'on'
    Assert 'C5 verified presence stays present' (-not $w.Open -and $w.Kind -eq 'present')
    $w = Resolve-NightWindow -Now $night -Lane 'a' -Present $false -Display 'on' -PresenceUnverified $true
    Assert 'C6 absent opens whatever the flag says' ($w.Open)
    $mkRec = { param($k) [pscustomobject]@{ At = $night; lane = 'a'; open = $false; kind = $k; reason = "r $k"; parked = @('T1') } }
    $s = Get-NightWindowSummary -Records @((& $mkRec 'present-unverified'), (& $mkRec 'present-unverified')) -Night $night.Date
    Assert 'C7 a night lost to unverified input is flagged' ($s.State -eq 'lost' -and $s.Flag -and $s.Dominant -eq 'present-unverified')
    $s = Get-NightWindowSummary -Records @((& $mkRec 'present'), (& $mkRec 'present')) -Night $night.Date
    Assert 'C8 a night lost to a verified person is not flagged' ($s.State -eq 'lost' -and -not $s.Flag)

    Say "D. live injector (input desktop)"
    if (-not $Live) {
        # D sends input on the user's real desktop, so it is opt-in (-Live),
        # like frame-lab's live sections: this skip is the design.
        Say "  SKIP D (live) - pass -Live to run it; a sweep never does"
        $script:skipped++
        $script:liveOptOut = 1
    } else {
    Add-Type @'
using System; using System.Runtime.InteropServices;
public class InputClockTestInject {
    [StructLayout(LayoutKind.Sequential)] struct MI { public int dx; public int dy; public uint data; public uint flags; public uint time; public IntPtr extra; }
    [StructLayout(LayoutKind.Sequential)] struct IN { public uint type; public MI mi; }
    [DllImport("user32.dll")] static extern uint SendInput(uint n, IN[] i, int size);
    public static uint Move(int dx, int dy) { IN[] i = new IN[1]; i[0].type = 0; i[0].mi.dx = dx; i[0].mi.dy = dy; i[0].mi.flags = 1; return SendInput(1, i, Marshal.SizeOf(typeof(IN))); }
}
'@
    $st = Start-InputClock
    Assert 'D0 the clock starts on its private mutex' ($st -eq 'running')
    $st2 = Start-InputClock
    Assert 'D0b a second Start is a no-op' ($st2 -eq 'running')
    $env:GHOZTTY_TEST_PRESENCE_IDLE_SECONDS = '86400'   # every reading is "present on input": the subject is WHICH tick it used
    $live = $false; $zero = $null; $tickZero = 0
    foreach ($try in 1..6) {
        Start-Sleep -Milliseconds 300
        $before = [GhozttyUserPresence]::LastInputTick()
        [void][InputClockTestInject]::Move(0, 0)
        Start-Sleep -Milliseconds 250
        $tickZero = [GhozttyUserPresence]::LastInputTick()
        if ($tickZero -eq $before) { continue }   # SendInput reached no input desktop
        $hc = Get-HumanInputTick -LastInputTick $tickZero -NowTick ([GhozttyUserPresence]::TickNow())
        $zero = Get-UserPresence
        if ([GhozttyUserPresence]::LastInputTick() -eq $tickZero) { $live = $true; break }   # nobody moved meanwhile
    }
    if (-not $live) {
        Say "  SKIP D: SendInput does not reach this desktop, or the box never went quiet for half a second (a person is using it)"
        $script:skipped++
    } else {
        Assert 'D1 the zero move is labelled machine input at its own tick' ($hc.State -eq 'running' -and $hc.Machine -and $hc.Tick -ne $tickZero)
        Assert 'D2 Get-UserPresence names the ignored machine input' ($zero.MachineInput -like "$([GhozttyInputClock]::Shape)*" -and $zero.Reason -like '*ignored machine input*')
        Assert 'D3 a verified reading is not Unverified' ($zero.Clock -eq 'running' -and -not $zero.Unverified)
        $ctl = $null; $done = $false
        foreach ($try in 1..6) {
            [void][InputClockTestInject]::Move(1, 0); Start-Sleep -Milliseconds 40; [void][InputClockTestInject]::Move(-1, 0)
            Start-Sleep -Milliseconds 250
            $t1 = [GhozttyUserPresence]::LastInputTick()
            $hc1 = Get-HumanInputTick -LastInputTick $t1 -NowTick ([GhozttyUserPresence]::TickNow())
            $ctl = Get-UserPresence
            if ([GhozttyUserPresence]::LastInputTick() -eq $t1) { $done = $true; break }
        }
        Assert 'D4 positive control: a 1 px move is a person, its tick stands' ($done -and -not $hc1.Machine -and $hc1.Tick -eq $t1 -and -not $ctl.MachineInput)
        [GhozttyInputClock]::Stop()
        Assert 'D5 Stop ends the clock thread' ([GhozttyInputClock]::Status -eq 'stopped')
        Remove-Item -LiteralPath $clockPath -ErrorAction SilentlyContinue
        [void][InputClockTestInject]::Move(0, 0)
        # settle: the injected move reaches GetLastInputInfo before presence reads it (nothing here posts a completion)
        Start-Sleep -Milliseconds 250
        $nc = Get-UserPresence
        Assert 'D6 with no clock, present on input is Unverified and says why' ($nc.Present -and $nc.Clock -eq 'absent' -and $nc.Unverified -and $nc.Reason -like '*cannot be told from a person*')
    }
    }
} catch {
    Write-Host "  FAIL the run unwound: $($_.Exception.Message)" -ForegroundColor Red
    $script:failures++
} finally {
    try { [GhozttyInputClock]::Stop() } catch { }
    Remove-Item -LiteralPath $clockPath, "$clockPath.tmp" -ErrorAction SilentlyContinue
    foreach ($k in @(@('CLK', 'GHOZTTY_TEST_INPUT_CLOCK'), @('MTX', 'GHOZTTY_TEST_INPUT_CLOCK_MUTEX'), @('FORCE', 'GHOZTTY_TEST_FORCE_USER_PRESENCE'), @('THR', 'GHOZTTY_TEST_PRESENCE_IDLE_SECONDS'))) {
        if ($null -ne $saved[$k[0]]) { Set-Item -Path "Env:$($k[1])" -Value $saved[$k[0]] } else { Remove-Item -Path "Env:$($k[1])" -ErrorAction SilentlyContinue }
    }
}

Complete-TestBody
$repoRoot = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
# The pure guard stamps over D's designed skip; only the live guard needs D.
if ($script:failures -eq 0 -and ($script:skipped - $script:liveOptOut) -eq 0) {
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $repoRoot 'scripts\guard-due.ps1') `
        update -Guard input-clock -Repo $repoRoot 2>&1 | ForEach-Object { Write-Host "  $_" }
}
if ($Live -and $script:failures -eq 0 -and $script:skipped -eq 0) {
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $repoRoot 'scripts\guard-due.ps1') `
        update -Guard input-clock-live -Repo $repoRoot 2>&1 | ForEach-Object { Write-Host "  $_" }
}

Say ""
Write-TestVerdict -Pass $script:passes -Fail $script:failures -Skipped $script:skipped -Label 'INPUT-CLOCK'
