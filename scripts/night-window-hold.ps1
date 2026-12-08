<#
.SYNOPSIS
Hold the display on for D104's night window while its lease lasts (T4204).

.DESCRIPTION
Started by scripts\lib\NightWindow.ps1 (Set-NightWindowHold) when the night
window reads open - never by hand. Holds ES_CONTINUOUS | ES_DISPLAY_REQUIRED |
ES_SYSTEM_REQUIRED on its own thread, so the monitor the gate woke stays lit
between live scripts, and re-reads -LeaseFile every few seconds. It exits, and
with it the request, when the lease file is gone (`night-window.ps1 release`),
unreadable, or past its `until` (which the writer never sets past 04:00, and a
lease further out than the 30-min cap is refused). The display then
sleeps again on its normal power-plan timer.

One instance per user session (a named mutex); a second start exits at once.
Writes nothing but a short log beside the lease file.
#>
param(
    [Parameter(Mandatory = $true)][string]$LeaseFile,
    [int]$PollSeconds = 5
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'lib\NightWindow.ps1')

$log = [System.IO.Path]::ChangeExtension($LeaseFile, '.log')
function Write-HoldLog([string]$m) {
    try { [System.IO.File]::AppendAllText($log, ('{0:yyyy-MM-ddTHH:mm:ss} pid={1} {2}' -f (Get-Date), $PID, $m) + "`n") } catch { }
}

$created = $false
$mutex = New-Object System.Threading.Mutex($true, $script:NightWindowHoldMutex, [ref]$created)
if (-not $created) { Write-HoldLog 'another holder is running - exiting'; $mutex.Dispose(); exit 0 }

$why = 'unknown'
try {
    $null = [GhozttyNightWake]::SetThreadExecutionState([uint32]2147483651)   # 0x80000003
    Write-HoldLog 'holding the display on'
    while ($true) {
        $now = Get-Date
        if (-not (Test-Path -LiteralPath $LeaseFile)) { $why = 'lease released'; break }
        $until = $null
        try {
            $rec = [System.IO.File]::ReadAllText($LeaseFile) | ConvertFrom-Json
            $t = [datetime]::MinValue
            if ([datetime]::TryParse([string]$rec.until, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::AssumeLocal, [ref]$t)) { $until = $t }
        } catch { }
        if (-not $until) { $why = 'lease unreadable'; break }
        if ($now -ge $until) { $why = ('lease ran out at {0:HH:mm}' -f $until); break }
        # The writer caps a lease at 30 min and at 04:00; anything further out
        # was not written by it, and is not obeyed.
        if (($until - $now).TotalMinutes -gt ($script:NightWindowHoldMinutes + 5)) { $why = ('lease runs to {0:HH:mm}, past the {1}-min cap' -f $until, $script:NightWindowHoldMinutes); break }
        Start-Sleep -Seconds $PollSeconds
    }
} catch {
    $why = "threw: $($_.Exception.Message)"
} finally {
    try { $null = [GhozttyNightWake]::SetThreadExecutionState([uint32]2147483648) } catch { }   # ES_CONTINUOUS alone clears it
    Write-HoldLog "released ($why)"
    try { $mutex.ReleaseMutex() } catch { }
    $mutex.Dispose()
}
exit 0
