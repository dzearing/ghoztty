# T4675: offline controls only. No desktop, app, or capture session.
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'lib\TestScore.ps1')
. (Join-Path $PSScriptRoot 'lib\SwitchExposure.ps1')
. (Join-Path $PSScriptRoot 'lib\FrameCapture.ps1')
$script:passes = 0
$script:failures = 0
function Assert($name, $cond) {
    if ($cond) { "PASS $name"; $script:passes++ }
    else { "FAIL $name"; $script:failures++ }
}
function New-FixtureFrame([int]$index, [int]$even, [int]$odd) {
    $px = New-Object int[] (48 * 16)
    for ($i = 0; $i -lt $px.Length; $i++) {
        $px[$i] = if (($i -band 4) -eq 0) { $even } else { $odd }
    }
    return [pscustomobject]@{ Index=$index; W=48; H=16; Px=$px }
}
function Refused([scriptblock]$run, [string]$why) {
    try { & $run | Out-Null } catch { return "$_" -match $why }
    return $false
}
try {
    # Green/magenta stripes behind a normally translucent window. First and
    # last frames are independent rest samples. Include signed ARGB pixels.
    $back = New-FixtureFrame 0 0xff00ff00 0xffff00ff
    $a = New-FixtureFrame 0 0xff203020 0xff302030
    $mid = New-FixtureFrame 1 0xff506050 0xff605060
    $b = New-FixtureFrame 2 0xff809080 0xff908090
    $rect = @{ pane=@(32,0,16,16); sidebar=@(16,0,16,16); chrome=@(0,0,16,16) }
    $film = [pscustomobject]@{
        Stats=[pscustomobject]@{ Captured=3; Scored=3; QueueDropped=0; SlotGaps=0; FrameErrors=0; ScorerErrors=0; PoolRecreated=0 }
        Kept=@($a,$mid,$b); Account=$null
        Timeline=@(0..2 | ForEach-Object { [pscustomobject]@{ Index=$_; Superseded=$false } })
    }
    function Score { Measure-SwitchExposure -Film $film -Backing $back -Before $a -After $b -Regions $rect }
    $r = Score
    Assert 'a normal crossfade keeps its resting stripe contrast' ($r.Clean -and $r.Frames -eq 3)
    $film.Kept[1] = New-FixtureFrame 1 0xff00ff00 0xff00ff00
    Assert 'a solid green viewer does not match both stripes' (Score).Clean
    $film.Kept[1] = New-FixtureFrame 1 0xff00ff00 0xffff00ff
    $r = Score
    Assert 'one full exposure identifies all three regions' (-not $r.Clean -and $r.Hits.Count -eq 3)
    foreach ($key in $rect.Keys) {
        $p = New-FixtureFrame 1 0xff506050 0xff605060
        # Only 8x4 pixels for one frame, and only partly showing through.
        for ($y = 6; $y -lt 10; $y++) {
            $start = $y * 48 + $rect[$key][0]
            for ($x = 0; $x -lt 8; $x++) {
                $p.Px[$start+$x] = if ($x -lt 4) { 0xff28b028 } else { 0xffb028b0 }
            }
        }
        $film.Kept[1] = $p
        $r = Score
        Assert "a single partial $key exposure is localized" (-not $r.Clean -and $r.Hits.Count -eq 1 -and $r.Hits[0].Region -eq $key -and $r.Hits[0].Index -eq 1)
    }
    $film.Kept[1] = $mid
    $inverse = New-FixtureFrame 0 0xffff00ff 0xff00ff00
    $plain = New-FixtureFrame 1 0xff808080 0xff808080
    $inverseEnd = New-FixtureFrame 2 0xffff00ff 0xff00ff00
    $film.Kept = @($inverse,$plain,$inverseEnd)
    Assert 'losing opposite-colored stripes is not exposure' (Measure-SwitchExposure $film $back $inverse $inverse $rect).Clean
    $film.Kept = @($a,$mid,$b)
    $film.Account = [pscustomobject]@{ Skipped=1 }
    Assert 'a DDA skip disqualifies the film' (Refused { Score } 'incomplete')
    $film.Account.Skipped = 0
    $film.Stats.SlotGaps = 1
    Assert 'a missing refresh is inconclusive' (Refused { Score } 'incomplete')
    $film.Stats.SlotGaps = 0
    $film.Stats.Captured = 4
    Assert 'truncated kept frames cannot pass' (Refused { Score } 'incomplete')
    $film.Stats.Captured = 3
    $mid.Index = 2
    Assert 'a repeated index cannot mask a missing frame' (Refused { Score } 'index')
    $mid.Index = 1
    Assert 'no usable two-color control' (Refused { Measure-SwitchExposure $film $a $a $b $rect } 'control')
    Assert 'backing already visible at rest' (Refused { Measure-SwitchExposure $film $back $back $b $rect } 'control')
    Assert 'an omitted sidebar cannot pass' (Refused { Measure-SwitchExposure $film $back $a $b @{pane=$rect.pane; chrome=$rect.chrome} } 'sidebar')
    # Real offline worker and slot accounting. Supply the refresh rate that
    # a live capture gets from its monitor. Index 1 loses its slot to 2.
    Import-FrameCapture
    function New-WorkerFilm($replacement, [bool]$last) {
        $worker = Start-FrameCaptureWorker -W 48 -H 16 -SampleEvery 0 -KeepFrames 4
        try {
            $worker.Stats.RefreshHz = 120
            $period = [long]([GfcClock]::Frequency / 120)
            [void]$worker.Feed($a.Px, 0)
            [void]$worker.Feed($back.Px, $period)
            [void]$worker.Feed($replacement.Px, $period)
            if ($last) { [void]$worker.Feed($b.Px, 2*$period) }
            return Stop-FrameCapture -Session $worker
        } finally { $worker.Dispose() }
    }
    $film = New-WorkerFilm $mid $true
    $r = Score
    Assert 'a replaced exposure did not reach the display' ($film.Timeline[1].Superseded -and $r.Clean -and $r.Frames -eq 3)
    $film = New-WorkerFilm $back $true
    $r = Score
    Assert 'a displayed exposure retains its original index' (-not $r.Clean -and $r.Hits.Count -eq 3 -and $r.Hits[0].Index -eq 2)
    $film = New-WorkerFilm $mid $false
    Assert 'three captures but only two usable frames cannot pass' (Refused { Score } 'incomplete')
    Complete-TestBody
} finally { }
if ($script:failures -eq 0) {
    $repo = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
    & powershell -NoProfile -File (Join-Path $repo 'scripts\guard-due.ps1') update -Guard switch-exposure -Repo $repo
    if ($LASTEXITCODE -ne 0) { throw "switch-exposure stamp failed ($LASTEXITCODE)" }
}
Write-TestVerdict -Label 'T4675 SWITCH EXPOSURE' -Pass $script:passes -Fail $script:failures -Skipped 0
