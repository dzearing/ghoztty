<#
.SYNOPSIS
Is D104's 12am-4am window open for an input-desktop run right now? (T3952)

.DESCRIPTION
  check   (default) exit 0 and `NIGHT WINDOW OPEN: ...` when a turn may start an
          @input-desktop-exception run (frame-lab -Live, divider-ghost -Live,
          chainfold -Live, translucent-window, a WGC capture); exit 3 and
          `NIGHT WINDOW CLOSED: ...` with the reason otherwise. Inside the
          hours, with the user away and the display asleep, it WAKES the
          display (T4204) and holds it lit on a 30-minute lease that every
          open check renews; a locked session is never woken (kind locked).
  release end the display hold now (the lease also runs out by itself and
          never outlives 04:00). Run it after the night's last live script.
  parked  the tasks parked as `blocked(night window: ...)`, one per line.
  night   what the window did on one night (T4178), read from the verdict record
          every check writes to temp\night-window.jsonl: how many checks, how
          many read open and for how long, how many preceded a live script, and
          when it never opened, why. -Date picks the night (default: the night
          that most recently ended); -Format markdown is the digest's sentence
          for Yesterday. Exit 0 = it opened or nothing was parked for it;
          exit 1 = cards were parked and it never opened for a reason other
          than the user being at the box (the go-loop-health `night=` flag).

The rules are scripts\lib\NightWindow.ps1's: lane a only, 00:00-04:00 local with
-MinutesNeeded left, the user absent (lib\UserPresence.ps1) and the display lit.
A night turn asks `check` before EVERY live script, not once per turn: the
window can close under it (the user comes back, 04:00 arrives).
#>
param(
    [Parameter(Position = 0)][ValidateSet('check', 'parked', 'night', 'release')][string]$Command = 'check',
    [int]$MinutesNeeded = 15,
    [string]$Date,
    [ValidateSet('text', 'markdown')][string]$Format = 'text'
)
$ErrorActionPreference = 'Stop'
$repo = Split-Path $PSScriptRoot -Parent
. (Join-Path $PSScriptRoot 'lib\NightWindow.ps1')

$taskDir = if ($env:GHOZTTY_TASK_DIR) { $env:GHOZTTY_TASK_DIR } else { Join-Path $repo 'docs\design\windows-parity-tasks' }

switch ($Command) {
    'check' {
        $w = Get-NightWindow -Repo $repo -MinutesNeeded $MinutesNeeded -Source 'check' -Wake
        if ($w.Open) {
            Write-Host ("NIGHT WINDOW OPEN: {0}" -f $w.Reason)
            exit 0
        }
        Write-Host ("NIGHT WINDOW CLOSED: {0}" -f $w.Reason)
        exit 3
    }
    'release' {
        $r = Clear-NightWindowHold -Repo $repo
        if ($r.Lease) { Write-Host 'NIGHT WINDOW HOLD RELEASED: lease removed; the holder exits within seconds and the display sleeps on its normal timer' }
        else { Write-Host 'NIGHT WINDOW HOLD: no lease was held' }
        exit 0
    }
    'parked' {
        $parked = Get-NightWindowParked -Dir $taskDir
        foreach ($p in $parked) { Write-Host ("{0}  {1}" -f $p.Id, $p.Status) }
        Write-Host ("{0} task(s) parked for the night window" -f $parked.Count)
        exit 0
    }
    'night' {
        $night = if ($Date) { [datetime]::ParseExact($Date, 'yyyy-MM-dd', [Globalization.CultureInfo]::InvariantCulture) } else { Get-NightWindowLastNight -Now (Get-NightWindowNow) }
        $log = Get-NightWindowLogPath -Repo $repo
        if (-not $log) { $log = Join-Path $repo 'temp\night-window.jsonl' }
        $parkedNow = @((Get-NightWindowParked -Dir $taskDir) | ForEach-Object { $_.Id })
        $s = Get-NightWindowSummary -Records (Read-NightWindowLog -Path $log) -Night $night -ParkedNow $parkedNow
        $line = Format-NightWindowSummary $s
        if ($Format -eq 'markdown') {
            Write-Host ("- **{0}**" -f $line)
        } else {
            Write-Host $line
            Write-Host ("  record: {0}" -f $log)
            if ($s.OtherLanes) { Write-Host ("  {0} check(s) from other lanes, refused by lane as designed" -f $s.OtherLanes) }
        }
        if ($s.Flag) { exit 1 }
        exit 0
    }
}
