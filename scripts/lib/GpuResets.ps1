# The display driver's own resets, laid beside what was running (T4680).
#
# A driver reset takes every GPU client on the machine with it, and the app
# under test usually recovers, so a run can be green straight through one: on
# 2026-12-31 at 18:45:03 the NVIDIA driver reset in the middle of a green
# session-restore batch and nobody heard of it. The opposite mistake is as easy:
# an app that crashes just after a reset reads as an app defect.
#
# So a run reports the resets that happened during it, by name and time, next to
# the scripts that were running. It is a fact about the machine, never a
# verdict: Windows does not record which process the driver was serving, and
# this never fails a run. What the app itself saw is its own log's "gpu trace:"
# lines (src/renderer/gl_trace.zig), in the same UTC clock.

# nvlddmkm 153 is the engine reset, 13/14 the GPU exceptions beside one, and
# Display 4101 "the display driver stopped responding and has recovered".
$script:GpuResetSources = @('nvlddmkm', 'Display', 'amdkmdag', 'amduw23g', 'igfx', 'igfxn')
$script:GpuResetIds = @(13, 14, 153, 4101)

function Get-GpuResetEvents {
    <#
    .SYNOPSIS
      Driver reset events in [-Since, -Until], oldest first, as { Time; Source;
      Id }. Empty when there were none. Throws when the log cannot be read, so
      "could not look" is never mistaken for "nothing happened".
    #>
    param([Parameter(Mandatory)][datetime]$Since, [datetime]$Until = (Get-Date))
    try {
        $raw = @(Get-WinEvent -ErrorAction Stop -FilterHashtable @{
                LogName = 'System'; Id = $script:GpuResetIds; StartTime = $Since; EndTime = $Until
            })
    } catch {
        if ($_.FullyQualifiedErrorId -like 'NoMatchingEventsFound*') { return }
        throw
    }
    $raw | Where-Object { $script:GpuResetSources -contains $_.ProviderName } | Sort-Object TimeCreated |
        ForEach-Object { [pscustomobject]@{ Time = $_.TimeCreated; Source = $_.ProviderName; Id = $_.Id } }
}

function Join-GpuResetsToRuns {
    <#
    .SYNOPSIS
      One row per reset: { Time; Events; Running }. Events within a second of
      the one before belong to the same reset. Running names the scripts whose
      [Started, Ended] holds the reset's first event.
    #>
    param([object[]]$Events = @(), [object[]]$Runs = @())
    $groups = New-Object System.Collections.ArrayList
    $last = $null
    foreach ($e in @($Events | Where-Object { $null -ne $_ } | Sort-Object Time)) {
        if ($null -eq $last -or ($e.Time - $last).TotalSeconds -gt 1) {
            [void]$groups.Add((New-Object System.Collections.ArrayList))
        }
        [void]$groups[$groups.Count - 1].Add($e)
        $last = $e.Time
    }
    foreach ($g in $groups) {
        $at = $g[0].Time
        [pscustomobject]@{
            Time    = $at
            Events  = @($g | ForEach-Object { "$($_.Source) $($_.Id)" } | Select-Object -Unique)
            Running = @($Runs | Where-Object { $null -ne $_ -and $_.Started -le $at -and $_.Ended -ge $at } |
                    ForEach-Object { $_.Name } | Select-Object -Unique)
        }
    }
}

function Format-GpuReset {
    param([Parameter(Mandatory)]$Reset)
    $with = if (@($Reset.Running).Count -gt 0) { "while $($Reset.Running -join ', ') ran" } else { 'between scripts' }
    'GPU RESET (the driver''s, does not fail the run): {0} at {1}Z {2}' -f ($Reset.Events -join ', '),
    $Reset.Time.ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ss.fff'), $with
}
