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
    # Kind (T4178) is the reason in one word, so a night's record can be
    # tallied: open | lane | hours | too-late | present | display.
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
        return & $mk $false 'present' ("inside D104's window, but the user is present: {0}" -f $why)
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
    param([string]$Lane, [string]$Repo, [int]$MinutesNeeded = 15, [string]$Source = 'probe', [string[]]$Parked = @())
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
        $w = Resolve-NightWindow -Now $now -Lane $Lane -Present ([bool]$p.Present) -PresenceReason $p.Reason -Display $display -MinutesNeeded $MinutesNeeded
    }
    Write-NightWindowVerdict -Verdict $w -Now $now -Lane $Lane -Source $Source -Parked $Parked -Repo $Repo
    return $w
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
        FirstOpen   = $first
        LastOpen    = $last
        OpenMinutes = $span
        Kinds       = $kinds
        Dominant    = $dominant
        Example     = $example
        # Only 'present' is the window working as designed; any other closed
        # night with parks waiting is a loop-side or box-side cause to look at.
        Flag        = ($parked.Count -gt 0 -and $state -in @('lost', 'no-checks') -and -not ($state -eq 'lost' -and $kinds.Count -eq 1 -and $kinds.Contains('present')))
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
            return ('Night window {0}: OPEN - {1} of {2} checks read open between {3:HH:mm} and {4:HH:mm} (~{5} min), {6} of them before a live script; {7}.' -f $d, $S.Opens, $S.Checks, $S.FirstOpen, $S.LastOpen, $S.OpenMinutes, $S.LiveChecks, $parks)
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
