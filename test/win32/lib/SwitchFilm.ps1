# T4626: shared geometry, click plan and whole-frame scorer.
function Get-SwitchFilmCrop($Frame, [int]$OffsetX, [int]$OffsetY, [int]$W, [int]$H) {
    if ($OffsetX -lt 0 -or $OffsetY -lt 0 -or $W -le 0 -or $H -le 0 -or
        $OffsetX + $W -gt $Frame.W -or $OffsetY + $H -gt $Frame.H) { throw 'backing does not cover shared window' }
    $px = New-Object int[] ($W * $H)
    for ($row = 0; $row -lt $H; $row++) { [array]::Copy($Frame.Px,($OffsetY+$row)*$Frame.W+$OffsetX,$px,$row*$W,$W) }
    return [pscustomobject]@{ Index=0; W=$W; H=$H; Px=$px }
}

function Get-SwitchFilmSchedule([int]$WarmClicks) {
    if ($WarmClicks -lt 10) { throw 'ten warm switches are required' }
    foreach ($target in @('B','VIEW','NARROW','A')) {
        [pscustomobject]@{ Stage='first'; Target=$target }
    }
    for ($i = 0; $i -lt $WarmClicks; $i++) {
        [pscustomobject]@{ Stage='repeat'; Target=if ($i % 2 -eq 0) { 'B' } else { 'A' } }
    }
}

# A click must lie strictly between two displayed compositions, not just
# between two queued frames that were superseded before the next refresh.
function Get-SwitchFilmEndpoints($Film, [long]$ClickQpc) {
    $usable = @($Film.Kept | Where-Object { -not $Film.Timeline[$_.Index].Superseded })
    if ($usable.Count -lt 3 -or $ClickQpc -le [long]$usable[0].Qpc -or
        $ClickQpc -ge [long]$usable[$usable.Count-1].Qpc) {
        throw 'incomplete click coverage: no displayed frame on both sides of click'
    }
    return [pscustomobject]@{ Before=$usable[0]; After=$usable[$usable.Count-1] }
}

function Get-SwitchFilmRegions([int]$W, [int]$H, [int]$SidebarWidth) {
    if ($W -lt 600 -or $H -lt 200 -or $SidebarWidth -lt 100 -or $SidebarWidth -gt $W / 2) {
        throw 'invalid switch capture geometry'
    }
    $bodyY = 32
    $bodyH = $H - $bodyY
    $half = [int][math]::Floor(($W - $SidebarWidth) / 2)
    return @{ chrome=@(0,0,$W,$bodyY); sidebar=@(0,$bodyY,$SidebarWidth,$bodyH);
        pane=@($SidebarWidth,$bodyY,$half,$bodyH);
        paneRight=@(($SidebarWidth + $half),$bodyY,($W - $SidebarWidth - $half),$bodyH) }
}

# Same 'groups' and 'outline' emitted by single-window-mode section K.
# A click is valid only if its target group, head/row and coordinates are
# observed in the same current sidebar, never guessed from a previous switch.
function Get-SwitchFilmClick([string]$Groups, [string]$Outline, [string]$Title, [switch]$Pane) {
    if ($Groups -notmatch ' order=(.*)$') { throw 'missing all-windows group order' }
    $order = @($Matches[1] -split '\|')
    $group = -1
    for ($i = 0; $i -lt $order.Count; $i++) { if ($order[$i] -eq $Title) { $group = $i; break } }
    if ($group -lt 0 -or $Outline -notmatch 'mode=expanded') {
        throw "missing expanded all-windows target $Title"
    }
    if ($Pane) { $pattern = " items=\S*?g${group}[gs]@(-?\d+),(-?\d+)" }
    else { $pattern = " heads=\S*?W${group}@(-?\d+),(-?\d+)" }
    if ($Outline -notmatch $pattern) { throw "missing visible click point for $Title" }
    return [pscustomobject]@{ Group=$group; X=[int]$Matches[1]; Y=[int]$Matches[2]; Kind=if ($Pane) { 'pane' } else { 'header' } }
}

# exposure oracle. All coordinates are crop-relative physical pixels.
if (-not ('SwitchFilmPixel' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.Collections.Generic;
public static class SwitchFilmPixel {
    public static int DifferenceAt(int[] oldPx, int[] newPx, int[] px, int w, int[] box, double alpha) {
        int max = 0;
        for (int y = box[1]; y < box[1] + box[3]; y++)
            for (int x = box[0]; x < box[0] + box[2]; x++) {
                int i = y * w + x;
                for (int shift = 0; shift <= 16; shift += 8) {
                    double want = Channel(oldPx[i], shift) + alpha *
                        (Channel(newPx[i], shift) - Channel(oldPx[i], shift));
                    max = Math.Max(max, (int)Math.Round(Math.Abs(Channel(px[i], shift) - want)));
                }
            }
        return max;
    }
    static int Channel(int p, int shift) { return (p >> shift) & 255; }
    public static double Fit(int[] oldPx, int[] newPx, int[] px, int w, int h,
                             int[] box, out int maxDifference) {
        if (box == null || box.Length != 4 || box[0] < 0 || box[1] < 0 ||
            box[2] < 4 || box[3] < 2 || box[0] + box[2] > w || box[1] + box[3] > h)
            throw new ArgumentException("invalid region");
        double top = 0, bottom = 0;
        for (int y = box[1]; y < box[1] + box[3]; y++)
            for (int x = box[0]; x < box[0] + box[2]; x++) {
                int i = y * w + x;
                for (int shift = 0; shift <= 16; shift += 8) {
                    int a = Channel(oldPx[i], shift), d = Channel(newPx[i], shift) - a;
                    top += d * (Channel(px[i], shift) - a); bottom += d * d;
                }
            }
        // Static chrome/rows remain checked against their unchanged endpoint.
        // NaN means no alpha is measurable here; changing panes must supply it.
        if (bottom < 32.0 * 32.0 * 3) {
            maxDifference = 0;
            for (int y = box[1]; y < box[1] + box[3]; y++)
                for (int x = box[0]; x < box[0] + box[2]; x++) {
                    int i = y * w + x;
                    for (int shift = 0; shift <= 16; shift += 8)
                        maxDifference = Math.Max(maxDifference, Math.Abs(Channel(px[i], shift) - Channel(oldPx[i], shift)));
                }
            return double.NaN;
        }
        double alpha = Math.Max(0, Math.Min(1, top / bottom));
        maxDifference = 0;
        for (int y = box[1]; y < box[1] + box[3]; y++)
            for (int x = box[0]; x < box[0] + box[2]; x++) {
                int i = y * w + x;
                for (int shift = 0; shift <= 16; shift += 8) {
                    double want = Channel(oldPx[i], shift) + alpha *
                        (Channel(newPx[i], shift) - Channel(oldPx[i], shift));
                    maxDifference = Math.Max(maxDifference,
                        (int)Math.Round(Math.Abs(Channel(px[i], shift) - want)));
                }
            }
        return alpha;
    }
}
'@
}

# T4626: times a workspace on show put its folded panes in a new order. During
# a switch that is a jump the user sees: the first visit came up in one layout
# and moved to another a few frames into the fade. Settled before the show it
# logs another line, which is not counted.
function Get-SwitchFilmLateLayouts([string[]]$Lines) {
    return @($Lines | Where-Object { $_ -match 'stacked row swept: panes that gave way moved' }).Count
}

function Measure-SwitchFilm($Film, $Backing, $Before, $After, [hashtable]$Regions, [switch]$Partial) {
    # The existing detector owns capture-accounting, stripe controls and
    # per-region background visibility. It throws rather than blessing gaps.
    $exposure = Measure-SwitchExposure $Film $Backing $Before $After $Regions -Partial:$Partial
    $w = $Before.W; $h = $Before.H
    $counts = [ordered]@{ Old=0; Blend=0; New=0; Bad=0 }
    $bad = [System.Collections.ArrayList]::new()
    $lastAlpha = -1.0
    $seenNew = $false
    for ($index = 0; $index -lt $Film.Kept.Count; $index++) {
        if ($Film.Timeline[$index].Superseded) { continue }
        $frame = $Film.Kept[$index]
        $alphas = @{}
        $affected = [System.Collections.ArrayList]::new()
        foreach ($region in @($Regions.Keys | Sort-Object)) {
            $delta = 0
            $alpha = [SwitchFilmPixel]::Fit($Before.Px, $After.Px, $frame.Px, $w, $h,
                [int[]]$Regions[$region], [ref]$delta)
            $alphas[$region] = $alpha
            if ($delta -gt 24) { [void]$affected.Add($region) }
        }
        $changing = @($alphas.Keys | Where-Object { -not [double]::IsNaN($alphas[$_]) })
        if (@($changing | Where-Object { $_ -eq 'pane' -or $_ -eq 'paneRight' }).Count -eq 0) {
            throw 'indistinguishable pane endpoints: no switch can be certified'
        }
        $mean = (@($changing | ForEach-Object { $alphas[$_] }) | Measure-Object -Average).Average
        foreach ($region in $changing) {
            if ([SwitchFilmPixel]::DifferenceAt($Before.Px,$After.Px,$frame.Px,$w,[int[]]$Regions[$region],$mean) -gt 24) {
                if (-not $affected.Contains($region)) { [void]$affected.Add($region) }
            }
        }
        if ($mean + 0.12 -lt $lastAlpha -or ($seenNew -and $mean -lt 0.88)) {
            foreach ($region in $alphas.Keys) { if (-not $affected.Contains($region)) { [void]$affected.Add($region) } }
        }
        $lastAlpha = [math]::Max($lastAlpha, $mean)
        $stripes = @($exposure.Hits | Where-Object { $_.Index -eq $index })
        foreach ($hit in $stripes) { if (-not $affected.Contains($hit.Region)) { [void]$affected.Add($hit.Region) } }
        if ($affected.Count) {
            $counts.Bad++
            [void]$bad.Add([pscustomobject]@{ Index=$index; Regions=@($affected | Sort-Object -Unique); Alpha=$mean; Exposure=$stripes })
        } elseif ($mean -le 0.08) { $counts.Old++ }
        elseif ($mean -ge 0.92) { $counts.New++; $seenNew = $true }
        else { $counts.Blend++ }
    }
    if ($counts.Old -lt 1 -or $counts.New -lt 1) { throw 'no switch: old and new settled frames required' }
    $stripeFrames = @($exposure.Hits | Select-Object -ExpandProperty Index -Unique)
    $firstStripe = if ($stripeFrames.Count) { $stripeFrames[0] } else { $null }
    return [pscustomobject]@{
        Clean=($bad.Count -eq 0 -and -not $exposure.Incomplete); Incomplete=$exposure.Incomplete; Frames=$exposure.Frames; Counts=$counts
        FirstBad=if ($bad.Count) { $bad[0].Index } else { $null }
        Affected=if ($bad.Count) { @($bad[0].Regions) } else { @() }
        ExposureFrames=$stripeFrames.Count; FirstExposure=$firstStripe
        ExposureAffected=if ($stripeFrames.Count) { @($exposure.Hits | Where-Object { $_.Index -eq $firstStripe } | ForEach-Object { $_.Region }) } else { @() }
        Bad=@($bad); Exposure=$exposure
    }
}

# T4675: what the app's own log must say for a film to count as its variant.
# Returns why it does not, or $null. Every variant differs from 'fade' in one
# thing only, so the rest is held to the normal film's state.
function Get-SwitchFilmVariantFault([string]$Variant, [string[]]$Log) {
    $shrunk = @($Log | Where-Object { $_ -match "hidden pane's swap chain shrunk from" }).Count
    $hidden = @($Log | Where-Object { $_ -match 'released hidden render targets' }).Count
    $noSurface = @($Log | Where-Object { $_ -match 'window created with no redirection surface' }).Count
    if ($hidden -eq 0) { return 'no pane was hidden and released' }
    if ($Variant -eq 'noshrink') {
        if ($shrunk -gt 0) { return "$shrunk hidden pane(s) still shrank" }
    } elseif ($shrunk -eq 0) { return 'no hidden pane shrank' }
    if ($Variant -eq 'redirected') {
        if ($noSurface -gt 0) { return 'the window has no redirection surface' }
    } elseif ($noSurface -eq 0) { return 'the window kept its redirection surface' }
    return $null
}
