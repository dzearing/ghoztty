# T4675: pure offline scorer for a short, fixed-geometry monitor crop. Behind
# the app use vertical stripes, alternating 4 physical pixels of #00ff00 and
# 4 of #ff00ff. Keep viewer fixtures free of that pattern. Use the same crop
# for a bare-backing control and both settled endpoints, with no cursor or
# scaling. Each reference is a GfcFrame. $film is Stop-FrameCapture's result
# (-KeepFrames large enough for ALL frames; e.g. 180 at 120 Hz for 1 s;
# crop to a shallow strip spanning the window to bound RAM). Example:
#   $regions = @{ chrome=@(160,12,160,12); sidebar=@(12,90,80,60); pane=@(300,90,500,60) }
#   $r = Measure-SwitchExposure $film $bare $leaving $arriving $regions
#   $r.Hits | Format-Table Index,Region,X,Y
# Regions are crop-relative x,y,width,height; add e.g. paneRight for a split.
# Throws on incomplete evidence. Clean means no *extra stripe exposure* in
# these regions, not proof of capture fidelity, a switch, or correct content.
# Separately inspect click coverage, blank/stale pixels and DDA accounting.

if (-not ('SwitchStripeProbe' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.Collections.Generic;

public sealed class SwitchStripeProbe {
    readonly int stride;
    struct Edge { public int i, sign, left, right; }
    readonly List<Edge> edges = new List<Edge>();

    // Green versus magenta, -255..255. Ignore alpha in the monitor image.
    static int Chroma(int p) {
        return ((p >> 8) & 255) - (((p >> 16) & 255) + (p & 255)) / 2;
    }
    int Patch(int[] px, int i) {
        return (Chroma(px[i]) + Chroma(px[i+1]) + Chroma(px[i+stride]) + Chroma(px[i+stride+1])) / 4;
    }
    public SwitchStripeProbe(int w, int h, int[] box, int[] bare, int[] a, int[] b) {
        stride = w;
        if (box.Length != 4 || box[0] < 0 || box[1] < 0 || box[2] < 4 || box[3] < 2 ||
            box[0] > w - box[2] || box[1] > h - box[3]) throw new ArgumentException("invalid region");
        // At each stripe boundary, take a 2x2 patch on BOTH sides. Require
        // opposite signs so a solid green page never looks like the backing.
        for (int y = box[1]; y+1 < box[1]+box[3]; y++) {
            for (int x = box[0]; x+3 < box[0]+box[2]; x++) {
                int i = y*w+x, sign = Math.Sign(Patch(bare,i));
                if (sign*Patch(bare,i) < 200 || -sign*Patch(bare,i+2) < 200) continue;
                // At least 64 of the backing hue itself: an opposite pattern
                // fading to neutral is not the backing coming through.
                int left = Math.Max(0, Math.Max(sign*Patch(a,i), sign*Patch(b,i)));
                int right = Math.Max(0, Math.Max(-sign*Patch(a,i+2), -sign*Patch(b,i+2)));
                // No contrast headroom at this edge (e.g. saturated glyph).
                if (left > 136 || right > 136) continue;
                edges.Add(new Edge {i=i, sign=sign, left=left, right=right});
            }
        }
        if (edges.Count == 0) throw new ArgumentException("no usable stripe control in region");
    }
    public int FirstHit(int[] px) {
        foreach (var e in edges) {
            // A normal crossfade is bounded by the two rests. Require an
            // additional quarter-scale of signed chroma on BOTH sides.
            if (e.sign*Patch(px,e.i) >= e.left+64 && -e.sign*Patch(px,e.i+2) >= e.right+64)
                return e.i;
        }
        return -1;
    }
}
'@
}

function Measure-SwitchExposure($Film, $Backing, $Before, $After, [hashtable]$Regions) {
    Set-StrictMode -Version Latest
    $s = $Film.Stats
    if ($s.Captured -lt 3 -or $s.Captured -ne $Film.Kept.Count -or $s.Scored -ne $s.Captured -or
        $s.Captured -ne $Film.Timeline.Count -or
        $s.QueueDropped -or $s.FrameErrors -or $s.ScorerErrors -or $s.PoolRecreated -or $s.SlotGaps -or
        ($Film.Account -and $Film.Account.Skipped)) { throw 'incomplete switch capture' }
    $w = $Backing.W; $h = $Backing.H
    foreach ($f in $Backing,$Before,$After) {
        if ($f.W -ne $w -or $f.H -ne $h -or $f.Px.Length -ne $w*$h) { throw 'invalid control crop' }
    }
    foreach ($key in 'pane','sidebar','chrome') {
        if (-not $Regions.ContainsKey($key)) { throw "missing region: $key" }
    }
    $probes = @{}
    foreach ($key in $Regions.Keys) {
        $probes[$key] = [SwitchStripeProbe]::new($w,$h,$Regions[$key],$Backing.Px,$Before.Px,$After.Px)
    }
    $usable = 0
    $hits = @(for ($index = 0; $index -lt $s.Captured; $index++) {
        $f = $Film.Kept[$index]
        $meta = $Film.Timeline[$index]
        if ($f.Index -ne $index -or $meta.Index -ne $index) { throw "unexpected index at $index" }
        # Only the last composition for a refresh could have been displayed.
        if ($meta.Superseded) { continue }
        $usable++
        if ($f.W -ne $w -or $f.H -ne $h -or $f.Px.Length -ne $w*$h) { throw "invalid crop at $index" }
        foreach ($key in $probes.Keys) {
            $i = $probes[$key].FirstHit($f.Px)
            if ($i -ge 0) {
                [pscustomobject]@{Index=$index; Region=$key; X=$i % $w; Y=[math]::Floor($i/$w)}
            }
        }
    })
    if ($usable -lt 3) { throw 'incomplete switch capture: fewer than three usable frames' }
    return [pscustomobject]@{Clean=($hits.Count -eq 0); Frames=$usable; Hits=$hits}
}
