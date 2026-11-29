<#
.SYNOPSIS
Is D104's 12am-4am window open for an input-desktop run right now? (T3952)

.DESCRIPTION
  check   (default) exit 0 and `NIGHT WINDOW OPEN: ...` when a turn may start an
          @input-desktop-exception run (frame-lab -Live, divider-ghost -Live,
          chainfold -Live, translucent-window, a WGC capture); exit 3 and
          `NIGHT WINDOW CLOSED: ...` with the reason otherwise.
  parked  the tasks parked as `blocked(night window: ...)`, one per line.

The rules are scripts\lib\NightWindow.ps1's: lane a only, 00:00-04:00 local with
-MinutesNeeded left, the user absent (lib\UserPresence.ps1) and the display lit.
A night turn asks `check` before EVERY live script, not once per turn: the
window can close under it (the user comes back, 04:00 arrives).
#>
param(
    [Parameter(Position = 0)][ValidateSet('check', 'parked')][string]$Command = 'check',
    [int]$MinutesNeeded = 15
)
$ErrorActionPreference = 'Stop'
$repo = Split-Path $PSScriptRoot -Parent
. (Join-Path $PSScriptRoot 'lib\NightWindow.ps1')

switch ($Command) {
    'check' {
        $w = Get-NightWindow -Repo $repo -MinutesNeeded $MinutesNeeded
        if ($w.Open) {
            Write-Host ("NIGHT WINDOW OPEN: {0}" -f $w.Reason)
            exit 0
        }
        Write-Host ("NIGHT WINDOW CLOSED: {0}" -f $w.Reason)
        exit 3
    }
    'parked' {
        $dir = if ($env:GHOZTTY_TASK_DIR) { $env:GHOZTTY_TASK_DIR } else { Join-Path $repo 'docs\design\windows-parity-tasks' }
        $rx = '(?m)^status:\s*"' + (Get-NightWindowParkPattern).TrimStart('^')
        $n = 0
        foreach ($f in Get-ChildItem -LiteralPath $dir -Filter 'T*.md') {
            $txt = [System.IO.File]::ReadAllText($f.FullName)
            if ($txt -match $rx) {
                $st = [regex]::Match($txt, '(?m)^status:\s*"(.*)"\s*$').Groups[1].Value
                Write-Host ("{0}  {1}" -f $f.BaseName, $st)
                $n++
            }
        }
        Write-Host ("{0} task(s) parked for the night window" -f $n)
        exit 0
    }
}
