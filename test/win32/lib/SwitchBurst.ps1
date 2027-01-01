# T4691: several fast A/B/A workspace clicks in ONE film, scored offline.
# SwitchFilm.ps1 scores one switch between its own two rests. In a burst a
# click lands while the previous fade is still up, so there is no rest between
# clicks to score against. What still holds, and what this file uses:
#   - an interrupted fade snaps to, or fades between, the same two pictures, so
#     every frame stays between the two RESTS photographed before the burst and
#     the stripe (SwitchExposure) and blank-pane (SwitchInk) oracles apply;
#   - clicks alternate, so only a click on B's row can move the picture toward
#     B. A click is ANSWERED when it does so before the next click on that row.
# On a busy box the app can answer later than that; -CommitMs (its own logged
# click-to-commit time per click) moves each click's answer window to match.
# Interval k runs from click k to click k+1 (the last one to the film's end);
# -1 is the rest before the first click. Every fault names its interval.
# Dot-source after SwitchExposure, SwitchFilm and SwitchInk.

# The targets of a burst that starts at rest on A: B, A, B, ...
function Get-SwitchBurstTargets([int]$Clicks) {
    if ($Clicks -lt 3) { throw 'a burst needs at least three clicks (A/B/A)' }
    for ($i = 0; $i -lt $Clicks; $i++) { if ($i % 2) { 'A' } else { 'B' } }
}

# The pace the clicks really kept, from their own stamps. A burst that fell
# behind never tested the interruption it was asked for.
function Get-SwitchBurstCadence([long[]]$ClickQpc, [double]$GapMs, [double]$ToleranceMs = 0) {
    if ($ClickQpc.Count -lt 3 -or $GapMs -le 0) { throw 'a burst needs at least three clicks and a pace' }
    if ($ToleranceMs -le 0) { $ToleranceMs = [math]::Max(8, 0.15 * $GapMs) }
    $gaps = @(for ($i = 1; $i -lt $ClickQpc.Count; $i++) { [math]::Round(($ClickQpc[$i] - $ClickQpc[$i-1]) * 1000.0 / [GfcClock]::Frequency, 1) })
    # Off = the CLICK that came early or late.
    $off = @(for ($i = 0; $i -lt $gaps.Count; $i++) { if ([math]::Abs($gaps[$i] - $GapMs) -gt $ToleranceMs) { $i + 1 } })
    return [pscustomobject]@{ Kept=($off.Count -eq 0); GapMs=$GapMs; ToleranceMs=$ToleranceMs; Gaps=$gaps; Off=$off }
}

function Get-SwitchBurstInterval([long[]]$ClickQpc, [long]$Qpc) {
    $k = -1
    for ($i = 0; $i -lt $ClickQpc.Count; $i++) { if ($ClickQpc[$i] -le $Qpc) { $k = $i } }
    return $k
}

# How far each displayed frame is from A's rest (0) to B's (1), panes only.
function Get-SwitchBurstBlend($Film, $RestA, $RestB, [hashtable]$Regions) {
    $panes = @($Regions.Keys | Where-Object { $_ -like 'pane*' } | Sort-Object)
    for ($i = 0; $i -lt $Film.Kept.Count; $i++) {
        if ($Film.Timeline[$i].Superseded) { continue }
        $sum = 0.0; $n = 0
        foreach ($name in $panes) {
            $delta = 0
            $alpha = [SwitchFilmPixel]::Fit($RestA.Px, $RestB.Px, $Film.Kept[$i].Px, $RestA.W, $RestA.H, [int[]]$Regions[$name], [ref]$delta)
            if (-not [double]::IsNaN($alpha)) { $sum += $alpha; $n++ }
        }
        if ($n -eq 0) { throw 'the two rests look alike in every pane: no click can be scored' }
        [pscustomobject]@{ Index=$i; Qpc=[long]$Film.Timeline[$i].Qpc; B=$sum/$n }
    }
}

# $Film: Stop-FrameCapture's result, every frame kept. $ClickQpc: one stamp per
# click, taken as it was sent. $RestA/$RestB: the same crop, same geometry, at
# rest on each workspace. Throws when nothing can be judged; otherwise Clean is
# true only for a whole film in which every click was answered on pace.
function Measure-SwitchBurst($Film, $Backing, $RestA, $RestB, [hashtable]$Regions, [long[]]$ClickQpc, [double]$GapMs, [double]$Move = 0.25, [double[]]$CommitMs = @()) {
    $targets = @(Get-SwitchBurstTargets $ClickQpc.Count)
    $cadence = Get-SwitchBurstCadence $ClickQpc $GapMs
    if ($CommitMs.Count -and $CommitMs.Count -ne $ClickQpc.Count) { throw 'one commit time per click, or none' }
    # No frame can show a switch before its commit; a refresh of slack for the slot grid.
    $acts = [long[]]@(for ($i = 0; $i -lt $ClickQpc.Count; $i++) { $ClickQpc[$i] + [long]($(if ($CommitMs.Count) { [math]::Max(0, $CommitMs[$i] - 8) } else { 0 }) * [GfcClock]::Frequency / 1000) })
    for ($i = 1; $i -lt $ClickQpc.Count; $i++) { if ($ClickQpc[$i] -le $ClickQpc[$i-1]) { throw 'click stamps out of order' } }
    $exposure = Measure-SwitchExposure $Film $Backing $RestA $RestB $Regions -Partial
    $blend = @(Get-SwitchBurstBlend $Film $RestA $RestB $Regions)
    if ($blend[0].Qpc -ge $ClickQpc[0] -or $blend[$blend.Count-1].Qpc -le $ClickQpc[$ClickQpc.Count-1]) {
        throw 'incomplete click coverage: no displayed frame on both sides of the burst'
    }
    if ($blend[0].B -gt 0.08) { throw 'the burst did not start at rest on A' }
    $endsOnB = $targets[$targets.Count-1] -eq 'B'
    $last = $blend[$blend.Count-1].B
    $ink = if ($endsOnB) { Measure-SwitchInk $Film $RestA $RestB $Regions -StopQpc $Film.Stats.StopQpc }
           else { Measure-SwitchInk $Film $RestB $RestA $Regions -StopQpc $Film.Stats.StopQpc }
    $settled = $(if ($endsOnB) { $last -ge 0.92 } else { $last -le 0.08 }) -and $ink.Settled

    $intervals = @(for ($k = 0; $k -lt $targets.Count; $k++) {
        [pscustomobject]@{ Click=$k; Target=$targets[$k]; GapMs=$(if ($k) { $cadence.Gaps[$k-1] } else { $null });
            Frames=0; Exposed=@(); ExposedRegions=@(); Blank=@(); Lost=0; Answer='missed'; AnswerMs=$null; Peak=0.0 }
    })
    $put = { param([long]$q) Get-SwitchBurstInterval $ClickQpc $q }
    foreach ($b in $blend) { $k = & $put $b.Qpc; if ($k -ge 0) { $intervals[$k].Frames++ } }
    $restExposed = 0
    foreach ($g in @($exposure.Hits | Group-Object Index)) {
        $index = [int]$g.Name; $k = & $put $Film.Timeline[$index].Qpc
        if ($k -lt 0) { $restExposed++; continue }
        $intervals[$k].Exposed += $index
        $intervals[$k].ExposedRegions = @($intervals[$k].ExposedRegions + @($g.Group.Region) | Sort-Object -Unique)
    }
    $restBlank = 0
    foreach ($g in @($ink.Blank | Group-Object Index)) {
        $index = [int]$g.Name; $k = & $put $Film.Timeline[$index].Qpc
        if ($k -lt 0) { $restBlank++ } else { $intervals[$k].Blank += $index }
    }

    # A click is answered by a climb toward its target, low point first, in the
    # frames before the next click on the same row acts.
    for ($k = 0; $k -lt $targets.Count; $k++) {
        $until = if ($k + 2 -lt $targets.Count) { $acts[$k+2] } else { [long]::MaxValue }
        $low = 2.0; $first = $null
        foreach ($b in $blend) {
            if ($b.Qpc -lt $acts[$k] -or $b.Qpc -ge $until) { continue }
            $p = if ($targets[$k] -eq 'B') { $b.B } else { 1 - $b.B }
            if ($null -eq $first) { $first = $p }
            $low = [math]::Min($low, $p)
            $intervals[$k].Peak = [math]::Round([math]::Max($intervals[$k].Peak, $p - $low), 2)
            if ($p - $low -ge $Move -and $intervals[$k].Answer -ne 'answered') {
                $intervals[$k].Answer = 'answered'
                $intervals[$k].AnswerMs = [math]::Round(($b.Qpc - $ClickQpc[$k]) * 1000.0 / [GfcClock]::Frequency, 1)
            }
        }
        # Its workspace was up throughout: an EARLIER click was the one lost.
        if ($intervals[$k].Answer -eq 'missed' -and $low -ge 0.92) { $intervals[$k].Answer = 'already-there' }
    }

    # Lost frames. SwitchExposure's rule says whether the film has a hole; here
    # each one is put in its interval, and one without a time counts in all.
    $hole = Get-SwitchFilmIncomplete $Film $ClickQpc[0]
    if ($hole) {
        $times = @()
        if ($Film.Account -and $Film.Account.Skipped) {
            if ($Film.Account.PSObject.Properties['SkippedQpc'] -and $Film.Account.SkippedQpc.Count -eq $Film.Account.Skipped) {
                $end = [long]$Film.Timeline[$Film.Timeline.Count-1].ArrivalQpc
                $times = @($Film.Account.SkippedQpc | Where-Object { $_ -ge $ClickQpc[0] -and $_ -le $end })
            }
        } elseif ($Film.Stats.RefreshHz -gt 0) {
            $period = [long]([GfcClock]::Frequency / $Film.Stats.RefreshHz)
            for ($i = 1; $i -lt $Film.Timeline.Count; $i++) {
                $from = [long]$Film.Timeline[$i-1].Qpc
                $n = [int][math]::Round(([long]$Film.Timeline[$i].Qpc - $from) / [double]$period)
                for ($m = 1; $m -lt $n; $m++) { if ($from + $m * $period -ge $ClickQpc[0]) { $times += $from + $m * $period } }
            }
        }
        if ($times.Count) { foreach ($t in $times) { $intervals[(& $put $t)].Lost++ } }
        else { foreach ($i in $intervals) { $i.Lost = -1 } }
    }

    $worst = @($intervals | Sort-Object { $_.Exposed.Count } -Descending)[0]
    $missed = @($intervals | Where-Object { $_.Answer -ne 'answered' } | ForEach-Object { $_.Click })
    $exposed = $exposure.Hits | Select-Object -ExpandProperty Index -Unique | Measure-Object | ForEach-Object Count
    $blank = $ink.Blank | Select-Object -ExpandProperty Index -Unique | Measure-Object | ForEach-Object Count
    return [pscustomobject]@{
        Clean=($exposed -eq 0 -and $blank -eq 0 -and $missed.Count -eq 0 -and $cadence.Kept -and -not $hole -and $settled)
        Whole=(-not $hole); Incomplete=$hole; Settled=$settled; Cadence=$cadence; Frames=$exposure.Frames
        ExposedFrames=$exposed; RestExposed=$restExposed; BlankFrames=$blank; RestBlank=$restBlank
        LowestInk=$ink.Lowest; InkRegions=$ink.Measured
        Missed=$missed; Intervals=$intervals; WorstClick=$(if ($worst.Exposed.Count) { $worst.Click } else { $null }); WorstExposed=$worst.Exposed.Count
        Blend=@($blend | ForEach-Object { [math]::Round($_.B, 2) })
    }
}
