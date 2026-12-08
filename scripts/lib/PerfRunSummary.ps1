# T3080: fold N repeats of one perf-baseline span into the record a single
# run used to write - each scalar the MEDIAN over the runs - plus the spread
# that says how far one build's own runs scatter.
#
# Why a median of several: one release build read 27.9 s then 13.7 s of busy
# CPU for the same 64 MB (T2971), and 8.9 / 10.2 / 13.4 s in one morning
# (T3880). A single run cannot carry a +-30% tolerance, so an audit that
# compared single runs reported regressions that were not there.
#
# Pure logic, no exe: test\win32\perf-baseline-reader.ps1 section G drives it.

function Get-PerfMedian([double[]]$Values) {
    $v = @($Values | Where-Object { $null -ne $_ } | Sort-Object)
    if ($v.Count -eq 0) { return $null }
    $m = [int][math]::Floor($v.Count / 2)
    if ($v.Count % 2) { return [double]$v[$m] }
    return ([double]$v[$m - 1] + [double]$v[$m]) / 2.0
}

# Range over median, in percent: the run-to-run scatter of one build.
function Get-PerfSpreadPct([double[]]$Values) {
    $v = @($Values | Where-Object { $null -ne $_ })
    if ($v.Count -lt 2) { return $null }
    $med = Get-PerfMedian $v
    if (-not $med) { return $null }
    $mx = ($v | Measure-Object -Maximum).Maximum
    $mn = ($v | Measure-Object -Minimum).Minimum
    return [math]::Round(100.0 * ($mx - $mn) / [math]::Abs($med), 1)
}

# $Runs: an array of ordered dictionaries / objects, one per repeat, each
# holding the same scalar keys. $Keys: the scalars to fold into medians.
# Returns @{ Medians = ordered; MedianRun = index of the run whose $ByKey is
# the (lower) median; Spread = ordered }.
function Get-PerfRunSummary([object[]]$Runs, [string[]]$Keys, [string]$ByKey = 'cpu_s') {
    $runs = @($Runs | Where-Object { $null -ne $_ })
    $med = [ordered]@{}
    foreach ($k in $Keys) {
        $vals = @($runs | ForEach-Object { $_.$k } | Where-Object { $null -ne $_ } | ForEach-Object { [double]$_ })
        $m = Get-PerfMedian $vals
        $med[$k] = $(if ($null -eq $m) { $null } else { [math]::Round($m, 3) })
    }
    # The run that represents the set: the lower-middle by $ByKey, so its
    # attribution and counters describe a typical run, not an outlier.
    $order = @(0..($runs.Count - 1) | Sort-Object { [double]$runs[$_].$ByKey })
    $pick = if ($runs.Count) { $order[[int][math]::Floor(($runs.Count - 1) / 2)] } else { $null }
    $spread = [ordered]@{ runs = $runs.Count }
    foreach ($k in $Keys) {
        $vals = @($runs | ForEach-Object { $_.$k } | Where-Object { $null -ne $_ } | ForEach-Object { [double]$_ })
        if ($vals.Count -lt 1) { continue }
        $spread["${k}_min"] = [math]::Round(($vals | Measure-Object -Minimum).Minimum, 3)
        $spread["${k}_max"] = [math]::Round(($vals | Measure-Object -Maximum).Maximum, 3)
        $spread["${k}_spread_pct"] = Get-PerfSpreadPct $vals
    }
    return [pscustomobject]@{ Medians = $med; MedianRun = $pick; Spread = $spread }
}
