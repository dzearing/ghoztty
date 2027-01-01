# T4626: offline by default. -Preflight uses only a background test desktop
# to create the fixture and exercise real sidebar clicks/timing (no WGC).
# -Live is input-desktop WGC; D104 gate is mandatory and has no override.
#   powershell -NoProfile -File test/win32/switch-exposure.ps1 -NoStamp
#   powershell -NoProfile -File test/win32/switch-exposure.ps1 -Preflight -NoStamp
#   powershell -NoProfile -File test/win32/switch-exposure.ps1 -Live -Placement restored
#   powershell -NoProfile -File test/win32/switch-exposure.ps1 -Live -Placement maximized
#   powershell -NoProfile -File test/win32/switch-exposure.ps1 -Live -CutControl
# T4675 controls, each removing one suspect (either mode):
#   -Variant noshrink    hidden panes keep their swap chain buffers
#   -Variant redirected  the window keeps its redirection surface
param([switch]$Live, [switch]$Preflight, [switch]$NoStamp, [switch]$CutControl,
    [ValidateSet('restored','maximized')][string]$Placement = 'restored',
    [ValidateSet('fade','cut','noshrink','redirected')][string]$Variant = 'fade',
    [int]$WarmClicks = 10,
    # -Live: save every frame of the first N switches, to look at by eye.
    [int]$KeepFilms = 0)
$ErrorActionPreference = 'Stop'
if ($Live -and $Preflight) { throw '-Live and -Preflight are mutually exclusive' }
if ($CutControl) {
    if ($Variant -notin @('fade','cut')) { throw '-CutControl and -Variant name different controls' }
    $Variant = 'cut'
}
if ($Live) {
    # D104 first: checking may wake a display, so no desktop, input, or app
    # action may occur above this point. The live driver checks user presence
    # again before each click; the D104 check is per live invocation.
    $repo = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
    $gate = & powershell -NoProfile -File (Join-Path $repo 'scripts\night-window.ps1') check 2>&1 | ForEach-Object { $_.ToString() }
    if ($LASTEXITCODE -ne 0 -or ($gate -join ' ') -notmatch 'NIGHT WINDOW OPEN:') {
        Write-Host "SKIP ALL: D104 night window closed ($($gate -join ' | '))"
        exit 2
    }
}
. (Join-Path $PSScriptRoot 'lib\TestScore.ps1')
. (Join-Path $PSScriptRoot 'lib\SwitchExposure.ps1')
. (Join-Path $PSScriptRoot 'lib\FrameCapture.ps1')
. (Join-Path $PSScriptRoot 'lib\SwitchFilm.ps1')
. (Join-Path $PSScriptRoot 'lib\SwitchInk.ps1')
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
    $partial = Measure-SwitchExposure -Film $film -Backing $back -Before $a -After $b -Regions $rect -Partial
    Assert 'a partial score of a film with lost frames is never clean' (-not $partial.Clean -and $partial.Hits.Count -eq 0 -and $partial.Incomplete -match 'never delivered')
    $film.Stats.SlotGaps = 1
    $film.Account = [pscustomobject]@{ Skipped=0; DdaPresents=3 }
    Assert 'a refresh nothing was composed for is not a lost frame' (Score).Clean
    $film.Account = [pscustomobject]@{ Skipped=0; DdaPresents=0 }
    Assert 'an accounting run that saw no presents excuses no gap' (Refused { Score } 'incomplete')
    $film.Account = [pscustomobject]@{ Skipped=0; DdaPresents=3 }
    $film.Kept[1] = New-FixtureFrame 1 0xff00ff00 0xffff00ff
    $partial = Measure-SwitchExposure -Film $film -Backing $back -Before $a -After $b -Regions $rect -Partial
    Assert 'an exposure beside an excused gap still fails' (-not $partial.Clean -and $partial.Hits.Count -eq 3 -and $null -eq $partial.Incomplete)
    $film.Kept[1] = $mid
    $film.Account = $null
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

    # T4626: exercise the actual capture worker and BOTH oracles with a
    # hand-checked switch. Three distinct spatial regions share one blend.
    $old = New-FixtureFrame 0 0xff303030 0xff303030
    $new = New-FixtureFrame 3 0xff909090 0xff909090
    $blend = New-FixtureFrame 1 0xff606060 0xff606060
    function Film-From([object[]]$frames) {
        $worker = Start-FrameCaptureWorker -W 48 -H 16 -SampleEvery 0 -KeepFrames 12
        try {
            $worker.Stats.RefreshHz = 120
            $period = [long]([GfcClock]::Frequency / 120)
            for ($i = 0; $i -lt $frames.Count; $i++) { [void]$worker.Feed($frames[$i].Px, $i * $period) }
            return Stop-FrameCapture -Session $worker
        } finally { $worker.Dispose() }
    }
    $good = Film-From @($old,$blend,$blend,$new)
    $r = Measure-SwitchFilm $good $back $old $new $rect
    Assert 'complete old/blend/new switch is clean in all regions' ($r.Clean -and $r.Frames -eq 4 -and $r.Counts.Old -eq 1 -and $r.Counts.Blend -eq 2 -and $r.Counts.New -eq 1)
    Assert 'no switch is refused, not scored clean' (Refused { Measure-SwitchFilm (Film-From @($old,$old,$old)) $back $old $new $rect } 'no switch')
    $exposed = Film-From @($old,$back,$new)
    $r = Measure-SwitchFilm $exposed $back $old $new $rect
    Assert 'one displayed backing frame fails all three regions' (-not $r.Clean -and $r.FirstBad -eq 1 -and @($r.Affected | Sort-Object) -join ',' -eq 'chrome,pane,sidebar')
    Assert 'one exposed frame is counted separately from incoherent blends' ($r.ExposureFrames -eq 1 -and $r.FirstExposure -eq 1 -and (@($r.ExposureAffected | Sort-Object) -join ',') -eq 'chrome,pane,sidebar')
    $partial = New-FixtureFrame 1 0xff606060 0xff606060
    for ($i = 0; $i -lt 16; $i++) { $partial.Px[$i * 48 + 33] = 0xff303030 }
    $r = Measure-SwitchFilm (Film-From @($old,$partial,$new)) $back $old $new $rect
    Assert 'one partially painted pane fails at its first frame' (-not $r.Clean -and $r.FirstBad -eq 1 -and $r.Affected -contains 'pane')
    $mismatch = New-FixtureFrame 1 0xff606060 0xff606060
    for ($i = 0; $i -lt 16; $i++) { for ($j = 16; $j -lt 32; $j++) { $mismatch.Px[$i * 48 + $j] = 0xff303030 } }
    $r = Measure-SwitchFilm (Film-From @($old,$mismatch,$new)) $back $old $new $rect
    Assert 'asynchronous sidebar is not a coherent blend' (-not $r.Clean -and $r.Affected -contains 'sidebar')
    $black = New-FixtureFrame 1 0xff000000 0xff000000
    Assert 'one blank frame is rejected' (-not (Measure-SwitchFilm (Film-From @($old,$black,$new)) $back $old $new $rect).Clean)
    $short = Film-From @($old,$blend,$new)
    $short.Stats.SlotGaps = 1
    Assert 'incomplete capture cannot certify a switch' (Refused { Measure-SwitchFilm $short $back $old $new $rect } 'incomplete')
    $short.Stats.SlotGaps = 0
    $short.Kept[1].W = 47
    Assert 'wrong-sized frame cannot certify a switch' (Refused { Measure-SwitchFilm $short $back $old $new $rect } 'invalid crop')
    $regions = Get-SwitchFilmRegions 900 600 200
    Assert 'chrome, sidebar and both split panes are covered by real geometry' ($regions.chrome[0] -eq 0 -and $regions.chrome[1] -eq 0 -and $regions.sidebar[1] -eq $regions.chrome[3] -and $regions.sidebar[0] -eq 0 -and $regions.pane[0] -eq 200 -and $regions.paneRight[0] -eq 550 -and $regions.paneRight[0] + $regions.paneRight[2] -eq 900 -and $regions.paneRight[1] + $regions.paneRight[3] -eq 600)
    Assert 'unusable capture geometry is refused' (Refused { Get-SwitchFilmRegions 200 100 90 } 'invalid')
    $groups = 'pane sidebar all-windows groups=3 order=SWITCH-A|SWITCH-B|SWITCH-VIEW'
    $outline = 'pane sidebar outline mode=expanded heads=W0@30,100;W1@30,140;W2@30,180; items=g1g@55,155;g2g@55,195; scope=-'
    $click = Get-SwitchFilmClick $groups $outline 'SWITCH-B'
    Assert 'sidebar header click uses the target group in the shared fixture' ($click.Kind -eq 'header' -and $click.X -eq 30 -and $click.Y -eq 140)
    $click = Get-SwitchFilmClick $groups $outline 'SWITCH-B' -Pane
    Assert 'sidebar pane click uses the matching unfolded row' ($click.Kind -eq 'pane' -and $click.X -eq 55 -and $click.Y -eq 155)
    Assert 'hidden pane row cannot be clicked using a guessed position' (Refused { Get-SwitchFilmClick $groups $outline 'SWITCH-A' -Pane } 'missing visible')
    Assert 'stale group order cannot be clicked' (Refused { Get-SwitchFilmClick $groups $outline 'UNKNOWN' } 'missing expanded')
    $plan = @(Get-SwitchFilmSchedule 10)
    Assert 'first visits cover both splits, viewer and narrow split' ($plan.Count -eq 14 -and (@($plan | Where-Object Stage -eq 'first').Target -join ',') -eq 'B,VIEW,NARROW,A')
    Assert 'ten repeat A/B clicks are scheduled without a rapid-burst claim' ((@($plan | Where-Object Stage -eq 'repeat').Target -join ',') -eq 'B,A,B,A,B,A,B,A,B,A')
    Assert 'too few warm switches cannot pass' (Refused { Get-SwitchFilmSchedule 2 } 'ten')
    $leading = Film-From @($old,$old,$blend,$new)
    $leading.Timeline[0].Superseded = $true
    $period = [long]([GfcClock]::Frequency / 120)
    $endpoints = Get-SwitchFilmEndpoints $leading ([long](1.5*$period))
    Assert 'first displayed endpoint skips a superseded queued frame' ($endpoints.Before.Index -eq 1 -and $endpoints.After.Index -eq 3 -and (Measure-SwitchFilm $leading $back $endpoints.Before $endpoints.After $rect).Clean)
    Assert 'click before the first displayed frame cannot certify coverage' (Refused { Get-SwitchFilmEndpoints $leading $period } 'incomplete click coverage')
    Assert 'click after the last displayed frame cannot certify coverage' (Refused { Get-SwitchFilmEndpoints $leading (3*$period) } 'incomplete click coverage')
    $unchanged = New-FixtureFrame 3 0xff909090 0xff909090
    for ($i = 0; $i -lt 16; $i++) { for ($j = 0; $j -lt 32; $j++) { $unchanged.Px[$i*48+$j] = $old.Px[$i*48+$j] } }
    $still = New-FixtureFrame 1 0xff606060 0xff606060
    for ($i = 0; $i -lt 16; $i++) { for ($j = 0; $j -lt 32; $j++) { $still.Px[$i*48+$j] = $old.Px[$i*48+$j] } }
    Assert 'unchanged chrome/sidebar remain checked while pane switches' (Measure-SwitchFilm (Film-From @($old,$still,$unchanged)) $back $old $unchanged $rect).Clean
    $still.Px[0] = 0xff000000
    Assert 'unchanged chrome still refuses a blank pixel' (-not (Measure-SwitchFilm (Film-From @($old,$still,$unchanged)) $back $old $unchanged $rect).Clean)
    Assert 'identical endpoints cannot manufacture a switch' (Refused { Measure-SwitchFilm (Film-From @($old,$old,$old)) $back $old $old $rect } 'indistinguishable|no switch')
    $blackEnd = New-FixtureFrame 0 0xff000000 0xff000000
    $whiteEnd = New-FixtureFrame 2 0xffffffff 0xffffffff
    $uneven = New-FixtureFrame 1 0xff000000 0xff000000
    for ($i = 0; $i -lt 16; $i++) { for ($j = 32; $j -lt 48; $j++) { $uneven.Px[$i*48+$j] = 0xff333333 } }
    $r = Measure-SwitchFilm (Film-From @($blackEnd,$uneven,$whiteEnd)) $back $blackEnd $whiteEnd $rect
    Assert 'different regional alphas require one common pixel blend, not individual fits' (-not $r.Clean -and $r.FirstBad -eq 1 -and $r.Affected -contains 'pane')
    $cropped = Get-SwitchFilmCrop $back 16 0 16 16
    Assert 'backing control is cropped at the actual measured window bounds' ($cropped.W -eq 16 -and $cropped.H -eq 16 -and $cropped.Px[0] -eq $back.Px[16])
    Assert 'backing too small for measured window fails closed' (Refused { Get-SwitchFilmCrop $back 40 0 16 16 } 'backing does not cover')
    # T4675: a skip at the film's edge is the recorder starting or stopping; one
    # between its frames is a hole.
    $film = Film-From @($old,$blend,$new)
    $t0 = [long]$film.Timeline[0].ArrivalQpc; $t1 = [long]$film.Timeline[2].ArrivalQpc
    $film.Account = [pscustomobject]@{ Skipped=2; DdaPresents=3; SkippedQpc=@(($t0-1),($t1+1)) }
    Assert 'frames lost before the first and after the last are not holes' ($null -eq (Get-SwitchFilmIncomplete $film))
    $film.Account = [pscustomobject]@{ Skipped=2; DdaPresents=3; SkippedQpc=@(($t0-1),$t0) }
    Assert 'a frame lost inside the film is a hole' ((Get-SwitchFilmIncomplete $film) -match 'saw 1 composed')
    Assert 'a frame lost before the click is no hole in the switch' ($null -eq (Get-SwitchFilmIncomplete $film ($t0+1)))
    $film.Account = [pscustomobject]@{ Skipped=1; DdaPresents=3; SkippedQpc=@($t1) }
    Assert 'a frame lost after the click is' ((Get-SwitchFilmIncomplete $film ($t0+1)) -match 'saw 1 composed')
    $film.Account = [pscustomobject]@{ Skipped=2; DdaPresents=3; SkippedQpc=@($t0-1) }
    Assert 'a skip with no time of its own counts as a hole' ((Get-SwitchFilmIncomplete $film) -match 'saw 2 composed')
    # T4675: blank panes. Old text in the left half of every cell, new in the right.
    function New-InkFrame([double]$oldW, [double]$newW) {
        $px = New-Object int[] (192 * 72); $v = [int[]]@((32+200*$oldW),(32+200*$newW))
        for ($i = 0; $i -lt $px.Length; $i++) { $c = $v[[int][math]::Floor(($i % 32) / 16)]; $px[$i] = -16777216 -bor ($c * 0x10101) }
        return [pscustomobject]@{ Index=0; W=192; H=72; Px=$px }
    }
    function Ink-Film([object[]]$frames) {
        $worker = Start-FrameCaptureWorker -W 192 -H 72 -SampleEvery 0 -KeepFrames 12
        try {
            $worker.Stats.RefreshHz = 120; $period = [long]([GfcClock]::Frequency / 120)
            for ($i = 0; $i -lt $frames.Count; $i++) { [void]$worker.Feed($frames[$i].Px, $i * $period) }
            return Stop-FrameCapture -Session $worker
        } finally { $worker.Dispose() }
    }
    $io = New-InkFrame 1 0; $in = New-InkFrame 0 1; $half = New-InkFrame 0.5 0.5; $none = New-InkFrame 0 0
    $inkRect = @{ pane=@(0,0,192,72) }
    $r = Measure-SwitchInk (Ink-Film @($io,$half,$in,$in)) $io $in $inkRect -SettleMs 1
    Assert 'a cross-fade is never blank' ($r.Blank.Count -eq 0 -and $r.Measured -eq 1 -and $r.Settled -and $r.Lowest -eq 1)
    $r = Measure-SwitchInk (Ink-Film @($io,$none,$in,$in)) $io $in $inkRect -SettleMs 1
    Assert 'one blank pane frame is caught, and named' ($r.Blank.Count -eq 1 -and $r.Blank[0].Index -eq 1 -and $r.Blank[0].Region -eq 'pane')
    $r = Measure-SwitchInk (Ink-Film @($io,$half,$half,$in)) $io $in $inkRect -SettleMs 10
    Assert 'a film that ends with the leaving picture still up is not settled' (-not $r.Settled)
    $r = Measure-SwitchInk (Ink-Film @($none,$none,$none)) $none $none $inkRect
    Assert 'panes with no text of their own measure nothing, and say so' ($r.Measured -eq 0)
    # T4675: a control whose knob did nothing must not pass as a comparison.
    $shrunk = "debug(gl_comp_present): hidden pane's swap chain shrunk from 900x600"
    $released = 'debug(generic_renderer): released hidden render targets'
    $noredir = 'info(win32): window created with no redirection surface (T2548)'
    Assert 'the normal film needs both the shrink and the no-surface window' ($null -eq (Get-SwitchFilmVariantFault 'fade' @($noredir,$released,$shrunk)))
    Assert 'a normal film without a shrink is refused' ((Get-SwitchFilmVariantFault 'fade' @($noredir,$released)) -match 'no hidden pane shrank')
    Assert 'a normal film on a redirected window is refused' ((Get-SwitchFilmVariantFault 'fade' @($released,$shrunk)) -match 'redirection surface')
    Assert 'the no-shrink control passes when panes hid and none shrank' ($null -eq (Get-SwitchFilmVariantFault 'noshrink' @($noredir,$released)))
    Assert 'the no-shrink control refuses a shrink' ((Get-SwitchFilmVariantFault 'noshrink' @($noredir,$released,$shrunk)) -match 'still shrank')
    Assert 'the no-shrink control refuses a run where no pane hid' ((Get-SwitchFilmVariantFault 'noshrink' @($noredir)) -match 'no pane was hidden')
    Assert 'the redirected control passes only with the surface kept' ($null -eq (Get-SwitchFilmVariantFault 'redirected' @($released,$shrunk)))
    Assert 'the redirected control refuses a no-surface window' ((Get-SwitchFilmVariantFault 'redirected' @($noredir,$released,$shrunk)) -match 'redirection surface')
    Complete-TestBody
} finally { }
if (($Live -or $Preflight) -and $script:failures -eq 0) {
    try {
        . (Join-Path $PSScriptRoot 'lib\SwitchFilmLive.ps1')
        $repo = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
        if ($Preflight) {
            $reports = @(Invoke-SwitchFilmLive -Repo $repo -Placement $Placement -WarmClicks $WarmClicks -Variant $Variant -Preflight)
        } else {
            # D104 was checked before entering this branch; prove absence again.
            Assert-UserAbsent -CarryOwnInput
            $reports = @(Invoke-SwitchFilmLive -Repo $repo -Placement $Placement -WarmClicks $WarmClicks -Variant $Variant -KeepFilms $KeepFilms)
        }
        $all = $reports.Count -eq (4 + $WarmClicks)
        if ($Preflight) {
            Assert 'every first and repeat switch completed' ($all -and @($reports | Where-Object { -not $_.Clean }).Count -eq 0)
        } else {
            # NOT the strict single-blend Clean: the sidebar's hover and the
            # header bars swap at the commit while the panes fade (T4622), so
            # no switch is ever one blend of the whole window. Its count stays
            # in the report; what the user must never see is asserted here.
            $all = $reports.Count -ge (4 + $WarmClicks)
            Assert 'every first visit was filmed whole: no frame lost between its ends, the leaving picture gone before the end' (@($reports | Where-Object { $_.Stage -eq 'first' -and $_.Whole }).Count -eq 4)
            Assert "$WarmClicks repeat switches were filmed whole" (@($reports | Where-Object { $_.Stage -eq 'repeat' -and $_.Whole }).Count -ge $WarmClicks)
            Assert 'no frame of any switch shows the desktop' ($all -and @($reports | Where-Object { $_.ExposedFrames }).Count -eq 0)
            Assert 'no frame of any switch shows a blank pane' ($all -and @($reports | Where-Object { $_.BlankFrames.Count }).Count -eq 0 -and @($reports | Where-Object { $_.InkRegions -gt 0 }).Count -eq $reports.Count)
        }
    } catch {
        Write-Host "FAIL switch film: $_"
        $script:failures++
    }
}
if (-not $Live -and -not $Preflight -and -not $NoStamp -and $script:failures -eq 0) {
    $repo = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
    & powershell -NoProfile -File (Join-Path $repo 'scripts\guard-due.ps1') update -Guard switch-exposure -Repo $repo
    if ($LASTEXITCODE -ne 0) { throw "switch-exposure stamp failed ($LASTEXITCODE)" }
}
Write-TestVerdict -Label 'T4675 SWITCH EXPOSURE' -Pass $script:passes -Fail $script:failures -Skipped 0
