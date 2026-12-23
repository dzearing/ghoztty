# NightWindow (T3952) - is D104's 12am-4am window open for an input-desktop run?
#
# THE DEFECT THIS EXISTS FOR. go.md's NEVER PULL FOCUS rule forbids the loop to
# start an `@input-desktop-exception` run (frame-lab -Live, divider-ghost -Live,
# chainfold -Live, the WGC blade captures, translucent-window ...), because
# five quiet minutes is not absence: on 2026-10-28 frame-lab swept the pointer
# while the user was reading. D104 (resolved 2026-11-26) gave the loop one
# opening - "only when you say go", with the note "after 12 am and before 4am".
# Nothing read the hour, so on 2026-11-29 the no-park-on-user triage closed
# finished P0 cures (T2419, T2610, T2416) whose only step left was such a run.
#
# THE WINDOW IS OPEN only when ALL of these hold:
#   lane a        exactly one lane drives the real pointer; two lanes running
#                 live captures at once would photograph each other's windows.
#   00:00-04:00   local time, D104's note; and at least -MinutesNeeded left
#                 before 04:00, so a run is not started into the close.
#   user absent   lib\UserPresence.ps1's verdict (recent input, a fullscreen or
#                 D3D app, presentation mode) - the hour is permission, not
#                 evidence that nobody is there.
#   display lit   a sleeping monitor composes nothing, so a capture would
#                 photograph black and prove nothing (T2645). At night it is
#                 always asleep, so Get-NightWindow -Wake wakes it (T4204).
#   unlocked      the lock screen composes none of our windows (T4204).
#   gpu free      no other program holds the 3D engine (lib\GpuBusy.ps1,
#                 T4412): on 2026-12-17 ComfyUI at ~90% made every resize film
#                 of the night score bad whatever build it ran. Ahead of the
#                 display rule, so a busy night is never woken for nothing.
#
# A park that waits on this window is written `blocked(night window: <the live
# step>)`. `parity-tasks.ps1 next -Claim` re-queues it while the window is
# open, and only then; every live script still runs its own Assert-UserAbsent
# gate, and a turn re-asks `scripts\night-window.ps1 check` before each one.
#
# Test hooks: GHOZTTY_NIGHT_WINDOW_NOW (a local time, e.g. 2026-11-30T01:30)
# stands in for the clock; GHOZTTY_TEST_FORCE_USER_PRESENCE and
# GHOZTTY_TEST_FORCE_DISPLAY_STATE are UserPresence.ps1's own. Resolve-NightWindow
# is the pure decision, so every rule is exercised without a clock or a screen.
#
# Deliberately sets no StrictMode: dot-sourced into other scripts.

$script:NightWindowStartHour = 0
$script:NightWindowEndHour = 4
$script:NightWindowParkRx = '^blocked\(night window\b'

function Get-NightWindowParkPattern { return $script:NightWindowParkRx }

<#
The pure decision. Returns { Open, Reason, MinutesLeft, OpensAt }.
  -Now            the local time being judged
  -Lane           this loop lane ('a', 'b', 'l', ...)
  -Present        UserPresence's verdict; -PresenceReason its words
  -Display        'on' | 'off' | 'dimmed' | 'unknown' ('unknown' passes, as in T2645)
  -MinutesNeeded  refuse to open with less than this left before 04:00
  -Locked         the session is locked (T4204): closed, and never woken
  -GpuBusy        lib\GpuBusy.ps1's reason when another program holds the 3D
                  engine (T4412): closed as 'gpu', and never woken
#>
function Resolve-NightWindow {
    param(
        [datetime]$Now,
        [string]$Lane = 'a',
        [bool]$Present = $false,
        [string]$PresenceReason = '',
        [string]$Display = 'unknown',
        [int]$MinutesNeeded = 15,
        [bool]$Locked = $false,
        [string]$GpuBusy = '',
        # T4567: present on recent input alone while the input clock was not
        # running, so the input may have been a program's keep-awake nudge.
        [bool]$PresenceUnverified = $false
    )
    $start = $Now.Date.AddHours($script:NightWindowStartHour)
    $end = $Now.Date.AddHours($script:NightWindowEndHour)
    $opensAt = if ($Now -lt $start) { $start } elseif ($Now -lt $end) { $start } else { $start.AddDays(1) }
    $left = [math]::Floor(($end - $Now).TotalMinutes)
    # Kind (T4178) is the reason in one word, so a night's record can be
    # tallied: open | lane | hours | too-late | present | present-unverified
    # (T4567) | locked | gpu | display;
    # Get-NightWindow -Wake adds woke (open) and wake-failed (T4204).
    $mk = {
        param($o, $k, $r)
        [pscustomobject]@{ Open = $o; Kind = $k; Reason = $r; MinutesLeft = $(if ($Now -ge $start -and $Now -lt $end) { [int]$left } else { 0 }); OpensAt = $opensAt }
    }
    if ($Lane -and $Lane -ne 'a') {
        return & $mk $false 'lane' ("lane {0}: only lane a runs input-desktop work, so two lanes never drive the pointer at once" -f $Lane)
    }
    if ($Now -lt $start -or $Now -ge $end) {
        $wait = $opensAt - $Now
        return & $mk $false 'hours' ("outside D104's window (00:00-04:00 local; it is {0:HH:mm}, opens in {1}h{2:D2}m)" -f $Now, [int][math]::Floor($wait.TotalHours), $wait.Minutes)
    }
    if ($left -lt $MinutesNeeded) {
        return & $mk $false 'too-late' ("D104's window closes at 04:00, {0} min from now - too little time to start a live run (needs {1})" -f [int]$left, $MinutesNeeded)
    }
    if ($Present) {
        $why = if ($PresenceReason) { $PresenceReason } else { 'somebody is using this box' }
        # A separate kind, so a night lost to it is not "the window working"
        # (Get-NightWindowSummary flags every kind but present and gpu).
        if ($PresenceUnverified) {
            return & $mk $false 'present-unverified' ("inside D104's window, and input says present, but nothing could tell a person from a program: {0}" -f $why)
        }
        return & $mk $false 'present' ("inside D104's window, but the user is present: {0}" -f $why)
    }
    if ($Locked) {
        return & $mk $false 'locked' "inside D104's window and the box is idle, but the session is locked - the lock screen composes none of our windows, and the loop never unlocks it"
    }
    if ($GpuBusy) {
        return & $mk $false 'gpu' ("inside D104's window and the box is idle, but {0}" -f $GpuBusy)
    }
    if ($Display -in @('off', 'dimmed')) {
        return & $mk $false 'display' ("inside D104's window and the box is idle, but the display is {0} - a capture would photograph black" -f $Display)
    }
    return & $mk $true 'open' ("D104's window, {0} min left; user absent ({1}); display {2}" -f [int]$left, $PresenceReason, $Display)
}

# The clock, honouring GHOZTTY_NIGHT_WINDOW_NOW.
function Get-NightWindowNow {
    $raw = [string]$env:GHOZTTY_NIGHT_WINDOW_NOW
    if ($raw) {
        $t = [datetime]::MinValue
        if ([datetime]::TryParse($raw, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::AssumeLocal, [ref]$t)) { return $t }
    }
    return (Get-Date)
}

<#
Probe the box and decide. -Lane defaults to this checkout's loop lane.
Presence is only probed inside the hours (outside them the answer is already
no, and the probe costs a window walk). Returns Resolve-NightWindow's object.
#>
function Get-NightWindow {
    param([string]$Lane, [string]$Repo, [int]$MinutesNeeded = 15, [string]$Source = 'probe', [string[]]$Parked = @(), [switch]$Wake)
    if (-not $Repo) { $Repo = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent }
    if (-not $Lane) {
        try {
            . (Join-Path $PSScriptRoot 'LoopLane.ps1')
            $Lane = Get-LoopLaneId -Repo $Repo
        } catch { $Lane = 'a' }
    }
    $now = Get-NightWindowNow
    $w = Resolve-NightWindow -Now $now -Lane $Lane -Present $false -Display 'on' -MinutesNeeded $MinutesNeeded
    if ($w.Open) {
        . (Join-Path $Repo 'test\win32\lib\UserPresence.ps1')
        $p = Get-UserPresence -CarryOwnInput
        $display = 'unknown'
        try { $display = Get-DisplayState } catch { }
        $locked = $false
        if (-not $p.Present) { $locked = Test-NightWindowSessionLocked }
        # T4412: another program on the 3D engine voids every film. Probed only
        # when nothing ahead of it already closes the window (it costs ~2 s);
        # under the other test hooks with no GPU hook it reads free, so those
        # sections never sample the real counter.
        $gpu = ''
        if (-not $p.Present -and -not $locked -and ([string]$env:GHOZTTY_TEST_GPU_LOAD -or -not (Test-NightWindowTestHooks))) {
            . (Join-Path $PSScriptRoot 'GpuBusy.ps1')
            $g = Get-GpuBusy
            if ($g.Busy) { $gpu = $g.Reason }
        }
        $w = Resolve-NightWindow -Now $now -Lane $Lane -Present ([bool]$p.Present) -PresenceReason $p.Reason -Display $display -MinutesNeeded $MinutesNeeded -Locked $locked -GpuBusy $gpu -PresenceUnverified ([bool]$p.Unverified)
        # T4204: at night the monitor is asleep, so `display` closed every
        # check of 2026-12-07 and -08. D104 already lets the loop open windows
        # and move the pointer in this slot, which wakes a monitor anyway, so
        # the gate wakes it itself rather than parking 36 cards on it.
        if ($Wake -and -not $w.Open -and $w.Kind -eq 'display') {
            $wk = Invoke-NightWindowWake
            if ($wk -and $wk.Ok) {
                $w2 = Resolve-NightWindow -Now $now -Lane $Lane -Present $false -PresenceReason $p.Reason -Display $wk.Display -MinutesNeeded $MinutesNeeded
                if ($w2.Open) {
                    $w2.Kind = 'woke'
                    $w2.Reason = ("the display was {0}; woke it ({1}) - {2}" -f $display, $wk.How, $w2.Reason)
                    $w = $w2
                }
            } elseif ($wk) {
                $w.Kind = 'wake-failed'
                $w.Reason = ("inside D104's window and the box is idle, but the display is {0} and waking it failed: {1}" -f $display, $wk.How)
            }
        }
        if ($Wake -and $w.Open) {
            $until = Set-NightWindowHold -Repo $Repo -Now $now -Lane $Lane
            if ($until) { $w.Reason = ("{0}; display held on until {1:HH:mm} (night-window.ps1 release ends it)" -f $w.Reason, $until) }
        }
    }
    Write-NightWindowVerdict -Verdict $w -Now $now -Lane $Lane -Source $Source -Parked $Parked -Repo $Repo
    return $w
}

# ---------------------------------------------------------------------------
# Waking and holding the display (T4204).
#
# Test hooks, so no harness ever moves the real pointer or spawns a holder:
#   GHOZTTY_TEST_NIGHT_WAKE=on|off|locked  stands in for the wake (on = it
#       worked, off = the display stayed dark) and for the lock probe.
#   GHOZTTY_TEST_FORCE_DISPLAY_STATE set with no wake hook: no wake is tried
#       at all (the reading is fake, so a real wake could not change it), and
#       the lock probe reads unlocked - the T3952/T4178 sections' behaviour.
#   GHOZTTY_NIGHT_WINDOW_HOLD_FILE  the lease file; under any hook or a faked
#       clock no holder process is started, the lease is only written.
# ---------------------------------------------------------------------------

if (-not ('GhozttyNightWake' -as [type])) {
Add-Type @'
using System;
using System.Runtime.InteropServices;
using System.Text;

public static class GhozttyNightWake {
    [DllImport("kernel32.dll")] public static extern uint SetThreadExecutionState(uint flags);
    [DllImport("user32.dll", SetLastError = true)] static extern IntPtr OpenInputDesktop(uint flags, bool inherit, uint access);
    [DllImport("user32.dll")] static extern bool CloseDesktop(IntPtr h);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern bool GetUserObjectInformation(IntPtr h, int index, StringBuilder sb, int len, out int needed);

    // The input desktop's name: "Default" when the session is unlocked,
    // "" when it cannot be opened (locked, or a secure desktop is up).
    public static string InputDesktopName() {
        IntPtr d = OpenInputDesktop(0, false, 0x0001 /* DESKTOP_READOBJECTS */);
        if (d == IntPtr.Zero) return "";
        try {
            StringBuilder sb = new StringBuilder(256);
            int needed;
            return GetUserObjectInformation(d, 2 /* UOI_NAME */, sb, sb.Capacity * 2, out needed) ? sb.ToString() : "";
        } finally { CloseDesktop(d); }
    }

    [StructLayout(LayoutKind.Sequential)]
    struct MOUSEINPUT { public int dx, dy; public uint mouseData, dwFlags, time; public IntPtr dwExtraInfo; }
    [StructLayout(LayoutKind.Sequential)]
    struct INPUT { public uint type; public MOUSEINPUT mi; }
    [DllImport("user32.dll", SetLastError = true)] static extern uint SendInput(uint n, INPUT[] inputs, int size);

    // One pixel right and back: real input (so the monitor wakes) that leaves
    // the pointer where it was. Returns how many events were injected.
    public static uint Nudge() {
        INPUT[] a = new INPUT[2];
        a[0].type = 0; a[0].mi.dx = 1;  a[0].mi.dwFlags = 0x0001 /* MOUSEEVENTF_MOVE */;
        a[1].type = 0; a[1].mi.dx = -1; a[1].mi.dwFlags = 0x0001;
        return SendInput(2, a, Marshal.SizeOf(typeof(INPUT)));
    }
}
'@
}

function Test-NightWindowTestHooks {
    return [bool]([string]$env:GHOZTTY_TEST_NIGHT_WAKE -or [string]$env:GHOZTTY_TEST_FORCE_DISPLAY_STATE -or [string]$env:GHOZTTY_NIGHT_WINDOW_NOW -or [string]$env:GHOZTTY_TEST_GPU_LOAD)
}

# Is the session locked? (T4204) A locked box composes none of our windows,
# so a capture would film the lock screen; the loop never unlocks it.
function Test-NightWindowSessionLocked {
    $hook = [string]$env:GHOZTTY_TEST_NIGHT_WAKE
    if ($hook) { return ($hook -eq 'locked') }
    if ([string]$env:GHOZTTY_TEST_FORCE_DISPLAY_STATE) { return $false }
    try { return ([GhozttyNightWake]::InputDesktopName() -ne 'Default') } catch { return $false }
}

<#
Wake a sleeping display. Returns { Ok, Display, How }, or $null when no wake
was tried (a harness forcing the display reading). The nudge is real input, so
it is written to UserPresence's own-input ledger: the next presence check, in
this process or the next, still sees the time since the PERSON last touched
the box, and the live script that follows does not read our nudge as a user.
#>
function Invoke-NightWindowWake {
    $hook = [string]$env:GHOZTTY_TEST_NIGHT_WAKE
    if ($hook -eq 'on') { return [pscustomobject]@{ Ok = $true; Display = 'on'; How = 'test hook' } }
    if ($hook) { return [pscustomobject]@{ Ok = $false; Display = 'off'; How = 'test hook: the display stayed off' } }
    if ([string]$env:GHOZTTY_TEST_FORCE_DISPLAY_STATE) { return $null }
    try {
        Start-OwnInputClock
        # ES_DISPLAY_REQUIRED | ES_SYSTEM_REQUIRED, one-shot: resets the idle
        # timers; the nudge is what turns a monitor that is already off back on.
        $null = [GhozttyNightWake]::SetThreadExecutionState(0x00000003)
        $sent = [GhozttyNightWake]::Nudge()
        Save-OwnInputLedger
        $state = 'unknown'
        foreach ($i in 1..16) {
            Start-Sleep -Milliseconds 500
            $state = Get-DisplayState
            if ($state -eq 'on') { break }
            if ($i -eq 8) { Start-OwnInputClock; $sent += [GhozttyNightWake]::Nudge(); Save-OwnInputLedger }
        }
        if ($state -eq 'on') {
            return [pscustomobject]@{ Ok = $true; Display = 'on'; How = ("{0} pointer nudge event(s) and a display-required request" -f $sent) }
        }
        return [pscustomobject]@{ Ok = $false; Display = $state; How = ("{0} nudge event(s) sent and the display still reads {1} after 8s" -f $sent, $state) }
    } catch {
        return [pscustomobject]@{ Ok = $false; Display = 'unknown'; How = ("the wake threw: {0}" -f $_.Exception.Message) }
    }
}

$script:NightWindowHoldMinutes = 30
$script:NightWindowHoldMutex = if ([string]$env:GHOZTTY_NIGHT_WINDOW_HOLD_MUTEX) { [string]$env:GHOZTTY_NIGHT_WINDOW_HOLD_MUTEX } else { 'Local\GhozttyNightWindowHold' }

function Get-NightWindowHoldPath {
    param([string]$Repo)
    $o = [string]$env:GHOZTTY_NIGHT_WINDOW_HOLD_FILE
    if ($o) { return $o }
    if ([string]$env:GHOZTTY_NIGHT_WINDOW_NOW) { return $null }
    if (-not $Repo) { $Repo = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent }
    return (Join-Path $Repo 'temp\night-window-hold.json')
}

function Test-NightWindowHolderRunning {
    $m = $null
    try {
        if ([System.Threading.Mutex]::TryOpenExisting($script:NightWindowHoldMutex, [ref]$m)) { $m.Dispose(); return $true }
    } catch { return $true }   # exists but not ours to open: something holds it
    return $false
}

<#
Keep the display lit while the live runs go (T4204): write a lease that ends
30 minutes from now (never past 04:00) and make sure a holder process is
running - scripts\night-window-hold.ps1, which holds ES_CONTINUOUS |
ES_DISPLAY_REQUIRED | ES_SYSTEM_REQUIRED until the lease runs out or is
removed, then exits, and the display sleeps again on its normal timer. Every
OPEN check renews the lease. Returns the lease end, or $null when none was
written.
#>
function Set-NightWindowHold {
    param([string]$Repo, [datetime]$Now, [string]$Lane = 'a')
    $path = Get-NightWindowHoldPath -Repo $Repo
    if (-not $path) { return $null }
    if (-not $Repo) { $Repo = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent }
    $end = $Now.Date.AddHours($script:NightWindowEndHour)
    $until = $Now.AddMinutes($script:NightWindowHoldMinutes)
    if ($until -gt $end) { $until = $end }
    try {
        $dir = Split-Path -Parent $path
        if ($dir -and -not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
        $rec = [ordered]@{ until = $until.ToString('yyyy-MM-ddTHH:mm:ss'); lane = $Lane; written = $Now.ToString('yyyy-MM-ddTHH:mm:ss'); pid = $PID }
        [System.IO.File]::WriteAllText($path, (ConvertTo-Json $rec -Compress), (New-Object System.Text.UTF8Encoding $false))
    } catch { return $null }
    if (-not (Test-NightWindowTestHooks) -and -not (Test-NightWindowHolderRunning)) {
        try { Start-NightWindowHolder -Repo $Repo -LeaseFile $path } catch { }
    }
    return $until
}

# Remove the lease; a running holder sees it gone within seconds and exits.
function Clear-NightWindowHold {
    param([string]$Repo)
    $path = Get-NightWindowHoldPath -Repo $Repo
    $had = [bool]($path -and (Test-Path -LiteralPath $path))
    if ($had) { Remove-Item -LiteralPath $path -Force -ErrorAction SilentlyContinue }
    return [pscustomobject]@{ Lease = $had; Holder = (Test-NightWindowHolderRunning) }
}

# Started the T1198 way: a one-shot VBS under wscript.exe, which has no
# console, so nothing flashes or takes focus (`Start-Process powershell
# -WindowStyle Hidden` does both).
function Start-NightWindowHolder {
    param([string]$Repo, [string]$LeaseFile)
    $script = Join-Path $Repo 'scripts\night-window-hold.ps1'
    $cmd = 'powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "{0}" -LeaseFile "{1}"' -f $script, $LeaseFile
    $dir = Join-Path $Repo 'temp'
    if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
    $vbs = Join-Path $dir 'night-window-hold.vbs'
    # VBS string literals escape a quote by doubling it. Built outside an
    # expandable string: a '""' inside "$(...)" collapses back to one quote.
    $vbsCmd = $cmd.Replace('"', '""')
    $body = @(
        "' GENERATED by scripts\lib\NightWindow.ps1 (T4204) - rewritten on every start.",
        'Option Explicit',
        'Dim shell',
        'Set shell = CreateObject("WScript.Shell")',
        ('shell.Run "' + $vbsCmd + '", 0, False')
    )
    [System.IO.File]::WriteAllText($vbs, (($body -join "`r`n") + "`r`n"), [System.Text.Encoding]::ASCII)
    Start-Process -FilePath 'wscript.exe' -ArgumentList @('//B', '//Nologo', "`"$vbs`"") | Out-Null
}

# ---------------------------------------------------------------------------
# The record (T4178). On 2026-12-07 lane a ran six turns between 00:05 and
# 04:00 while three P0 films sat `blocked(night window: ...)`, and nothing on
# disk said why the window read closed: the verdict went to each turn's console
# and nowhere else. Every verdict judged inside the hours (or open, which only
# happens inside them) is now appended to <repo>\temp\night-window.jsonl - one
# file per worktree, so per lane - with the time, lane, source (`next` at claim
# time, `check` before a live script), open/closed, Kind, reason and the parks
# it was judged for. Outside the hours the answer is the clock and is not
# worth a line.
#
# GHOZTTY_NIGHT_WINDOW_LOG names another file (tests); under a faked clock
# (GHOZTTY_NIGHT_WINDOW_NOW) with no such override nothing is written, so a
# harness can never put a 01:30 verdict into the real night's record.
# ---------------------------------------------------------------------------

function Get-NightWindowLogPath {
    param([string]$Repo)
    $o = [string]$env:GHOZTTY_NIGHT_WINDOW_LOG
    if ($o) { return $o }
    if ([string]$env:GHOZTTY_NIGHT_WINDOW_NOW) { return $null }
    if (-not $Repo) { $Repo = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent }
    return (Join-Path $Repo 'temp\night-window.jsonl')
}

function Test-NightWindowHours {
    param([datetime]$Now)
    return ($Now.Hour -ge $script:NightWindowStartHour -and $Now.Hour -lt $script:NightWindowEndHour)
}

function Write-NightWindowVerdict {
    param($Verdict, [datetime]$Now, [string]$Lane, [string]$Source = 'probe', [string[]]$Parked = @(), [string]$Repo)
    if (-not $Verdict) { return }
    if (-not $Verdict.Open -and -not (Test-NightWindowHours -Now $Now)) { return }
    $path = Get-NightWindowLogPath -Repo $Repo
    if (-not $path) { return }
    try {
        $dir = Split-Path -Parent $path
        if ($dir -and -not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
        $rec = [ordered]@{
            at          = $Now.ToString('yyyy-MM-ddTHH:mm:ss')
            lane        = [string]$Lane
            source      = [string]$Source
            open        = [bool]$Verdict.Open
            kind        = [string]$Verdict.Kind
            reason      = [string]$Verdict.Reason
            minutesLeft = [int]$Verdict.MinutesLeft
            parked      = @($Parked | Where-Object { $_ })
            pid         = $PID
        }
        $line = (ConvertTo-Json $rec -Compress) + "`n"
        $enc = New-Object System.Text.UTF8Encoding $false
        # Bounded: a few dozen lines a night; past 512 KB keep the newest 4000.
        if ((Test-Path -LiteralPath $path) -and (Get-Item -LiteralPath $path).Length -gt 512KB) {
            $keep = @([System.IO.File]::ReadAllLines($path, $enc) | Select-Object -Last 4000)
            [System.IO.File]::WriteAllText($path, (($keep -join "`n") + "`n"), $enc)
        }
        [System.IO.File]::AppendAllText($path, $line, $enc)
    } catch { }
}

function Read-NightWindowLog {
    param([string]$Path)
    if (-not $Path -or -not (Test-Path -LiteralPath $Path)) { return @() }
    $out = New-Object System.Collections.Generic.List[object]
    foreach ($l in [System.IO.File]::ReadAllLines($Path)) {
        if (-not $l.Trim()) { continue }
        try {
            $o = $l | ConvertFrom-Json
            $t = [datetime]::MinValue
            if (-not [datetime]::TryParse([string]$o.at, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::AssumeLocal, [ref]$t)) { continue }
            $o | Add-Member -NotePropertyName At -NotePropertyValue $t -Force
            $out.Add($o)
        } catch { }
    }
    return , $out.ToArray()
}

# The night a morning reader means: today's 00:00-04:00 once it has ended,
# else the one before.
function Get-NightWindowLastNight {
    param([datetime]$Now)
    if ($Now.Hour -ge $script:NightWindowEndHour) { return $Now.Date }
    return $Now.Date.AddDays(-1)
}

<#
One night's verdicts, summarised. Pure: -Records from Read-NightWindowLog.
-ParkedNow is the ids parked for the window right now (the fallback for a night
nobody asked about at all). State:
  opened     lane a read OPEN at least once
  lost       lane a asked and never read open (Dominant names the usual why)
  no-checks  nothing on lane a asked during the hours
  unrecorded no line for the night, and the record is younger than the night
Owed is true when parks existed (in the records, or -ParkedNow).
#>
function Get-NightWindowSummary {
    param([object[]]$Records = @(), [datetime]$Night, [string[]]$ParkedNow = @())
    $from = $Night.Date.AddHours($script:NightWindowStartHour)
    $to = $Night.Date.AddHours($script:NightWindowEndHour)
    $in = @($Records | Where-Object { $_.At -ge $from -and $_.At -lt $to })
    $a = @($in | Where-Object { [string]$_.lane -eq 'a' -or -not [string]$_.lane })
    $opens = @($a | Where-Object { $_.open })
    $closed = @($a | Where-Object { -not $_.open })
    $parked = @(@($in | ForEach-Object { @($_.parked) }) + @($ParkedNow) | Where-Object { $_ } | Sort-Object -Unique)
    $kinds = [ordered]@{}
    foreach ($c in $closed) { $k = [string]$c.kind; if (-not $k) { $k = 'closed' }; if ($kinds.Contains($k)) { $kinds[$k]++ } else { $kinds[$k] = 1 } }
    $dominant = $null; $example = $null
    if ($kinds.Count -gt 0) {
        $dominant = ($kinds.GetEnumerator() | Sort-Object Value -Descending | Select-Object -First 1).Key
        $example = [string](@($closed | Where-Object { [string]$_.kind -eq $dominant } | Select-Object -Last 1)[0].reason)
    }
    # A night with no lane-a line is `no-checks` only when the record already
    # existed before it; otherwise nobody can tell (the first night after this
    # landed, a fresh worktree): `unrecorded`, which flags nothing.
    $earliest = @($Records | Sort-Object At | Select-Object -First 1)
    $state = if ($opens.Count -gt 0) { 'opened' } elseif ($a.Count -gt 0) { 'lost' } elseif ($earliest.Count -and $earliest[0].At -lt $from) { 'no-checks' } else { 'unrecorded' }
    $first = $null; $last = $null; $span = 0
    if ($opens.Count -gt 0) {
        $first = ($opens | Sort-Object At | Select-Object -First 1).At
        $last = ($opens | Sort-Object At | Select-Object -Last 1).At
        $span = [int][math]::Round(($last - $first).TotalMinutes)
    }
    [pscustomobject]@{
        Night       = $Night.Date
        State       = $state
        Owed        = ($parked.Count -gt 0)
        Parked      = $parked
        Checks      = $a.Count
        OtherLanes  = ($in.Count - $a.Count)
        Opens       = $opens.Count
        LiveChecks  = @($opens | Where-Object { [string]$_.source -eq 'check' }).Count
        Woke        = @($opens | Where-Object { [string]$_.kind -eq 'woke' }).Count
        FirstOpen   = $first
        LastOpen    = $last
        OpenMinutes = $span
        Kinds       = $kinds
        Dominant    = $dominant
        Example     = $example
        # Only 'present' and 'gpu' (T4412: the user's own program on the GPU)
        # are the window working as designed; any other closed night with
        # parks waiting is a loop-side or box-side cause to look at.
        Flag        = ($parked.Count -gt 0 -and $state -in @('lost', 'no-checks') -and -not ($state -eq 'lost' -and @($kinds.Keys | Where-Object { $_ -notin @('present', 'gpu') }).Count -eq 0))
    }
}

# One plain sentence for the digest's Yesterday.
function Format-NightWindowSummary {
    param($S)
    $d = '{0:ddd yyyy-MM-dd}' -f $S.Night
    $ids = @($S.Parked | Select-Object -First 6)
    $more = if ($S.Parked.Count -gt $ids.Count) { ', ...' } else { '' }
    $parks = if ($S.Parked.Count) { ('{0} card(s) parked for it ({1}{2})' -f $S.Parked.Count, ($ids -join ', '), $more) } else { 'nothing parked for it' }
    switch ($S.State) {
        'opened' {
            $woke = if ($S.Woke) { (', {0} after waking the display' -f $S.Woke) } else { '' }
            return ('Night window {0}: OPEN - {1} of {2} checks read open between {3:HH:mm} and {4:HH:mm} (~{5} min), {6} of them before a live script{7}; {8}.' -f $d, $S.Opens, $S.Checks, $S.FirstOpen, $S.LastOpen, $S.OpenMinutes, $S.LiveChecks, $woke, $parks)
        }
        'lost' {
            $tally = (($S.Kinds.GetEnumerator() | ForEach-Object { '{0} x{1}' -f $_.Key, $_.Value }) -join ', ')
            return ('Night window {0}: NEVER OPENED - {1} checks, all closed ({2}); usually because {3}; {4}.' -f $d, $S.Checks, $tally, $S.Example, $parks)
        }
        'unrecorded' {
            return ('Night window {0}: UNKNOWN - the verdict record (T4178) did not exist yet that night; {1}.' -f $d, $parks)
        }
        default {
            return ('Night window {0}: NO CHECKS - nothing on lane a asked between 00:00 and 04:00 (no turn ran, or none had a night park to ask for); {1}.' -f $d, $parks)
        }
    }
}

# Cards parked as blocked(night window: ...) in a task directory.
function Get-NightWindowParked {
    param([string]$Dir)
    $rx = '(?m)^status:\s*"' + $script:NightWindowParkRx.TrimStart('^')
    $out = New-Object System.Collections.Generic.List[object]
    if (-not $Dir -or -not (Test-Path -LiteralPath $Dir)) { return , $out.ToArray() }
    foreach ($f in Get-ChildItem -LiteralPath $Dir -Filter 'T*.md') {
        $txt = [System.IO.File]::ReadAllText($f.FullName)
        if ($txt -match $rx) {
            $out.Add([pscustomobject]@{
                Id       = $f.BaseName
                Status   = [regex]::Match($txt, '(?m)^status:\s*"(.*)"\s*$').Groups[1].Value
                Priority = [regex]::Match($txt, '(?m)^priority:\s*"?([^"\r\n]*)"?\s*$').Groups[1].Value
            })
        }
    }
    return , $out.ToArray()
}
