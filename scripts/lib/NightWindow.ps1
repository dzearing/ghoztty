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
#                 photograph black and prove nothing (T2645).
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
#>
function Resolve-NightWindow {
    param(
        [datetime]$Now,
        [string]$Lane = 'a',
        [bool]$Present = $false,
        [string]$PresenceReason = '',
        [string]$Display = 'unknown',
        [int]$MinutesNeeded = 15
    )
    $start = $Now.Date.AddHours($script:NightWindowStartHour)
    $end = $Now.Date.AddHours($script:NightWindowEndHour)
    $opensAt = if ($Now -lt $start) { $start } elseif ($Now -lt $end) { $start } else { $start.AddDays(1) }
    $left = [math]::Floor(($end - $Now).TotalMinutes)
    $mk = {
        param($o, $r)
        [pscustomobject]@{ Open = $o; Reason = $r; MinutesLeft = $(if ($Now -ge $start -and $Now -lt $end) { [int]$left } else { 0 }); OpensAt = $opensAt }
    }
    if ($Lane -and $Lane -ne 'a') {
        return & $mk $false ("lane {0}: only lane a runs input-desktop work, so two lanes never drive the pointer at once" -f $Lane)
    }
    if ($Now -lt $start -or $Now -ge $end) {
        $wait = $opensAt - $Now
        return & $mk $false ("outside D104's window (00:00-04:00 local; it is {0:HH:mm}, opens in {1}h{2:D2}m)" -f $Now, [int][math]::Floor($wait.TotalHours), $wait.Minutes)
    }
    if ($left -lt $MinutesNeeded) {
        return & $mk $false ("D104's window closes at 04:00, {0} min from now - too little time to start a live run (needs {1})" -f [int]$left, $MinutesNeeded)
    }
    if ($Present) {
        $why = if ($PresenceReason) { $PresenceReason } else { 'somebody is using this box' }
        return & $mk $false ("inside D104's window, but the user is present: {0}" -f $why)
    }
    if ($Display -in @('off', 'dimmed')) {
        return & $mk $false ("inside D104's window and the box is idle, but the display is {0} - a capture would photograph black" -f $Display)
    }
    return & $mk $true ("D104's window, {0} min left; user absent ({1}); display {2}" -f [int]$left, $PresenceReason, $Display)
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
    param([string]$Lane, [string]$Repo, [int]$MinutesNeeded = 15)
    if (-not $Repo) { $Repo = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent }
    if (-not $Lane) {
        try {
            . (Join-Path $PSScriptRoot 'LoopLane.ps1')
            $Lane = Get-LoopLaneId -Repo $Repo
        } catch { $Lane = 'a' }
    }
    $now = Get-NightWindowNow
    $pre = Resolve-NightWindow -Now $now -Lane $Lane -Present $false -Display 'on' -MinutesNeeded $MinutesNeeded
    if (-not $pre.Open) { return $pre }
    . (Join-Path $Repo 'test\win32\lib\UserPresence.ps1')
    $p = Get-UserPresence -CarryOwnInput
    $display = 'unknown'
    try { $display = Get-DisplayState } catch { }
    return (Resolve-NightWindow -Now $now -Lane $Lane -Present ([bool]$p.Present) -PresenceReason $p.Reason -Display $display -MinutesNeeded $MinutesNeeded)
}
