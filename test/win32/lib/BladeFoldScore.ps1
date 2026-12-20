<#
.SYNOPSIS
  The per-frame scorer for test\win32\blade-fold-film.ps1 (T4443): what every
  composed frame of a blade fold + unfold drag must show.

.DESCRIPTION
  A tracked port of temp\t2419\bars2.py, the scorer the T2419 family (T4440,
  T4441, T4442) was proven with on the night films of 2026-12-19. Before this
  it lived only as a gitignored one-off on one box.

  Per frame, inside the scored strip (X0..X1 of the capture):

    Bands   three row bands - the tab row, the upper body, the lower body
            (default rows 55-70, 150-200, 380-440). Each band's rows are
            averaged per column and a column is BAR when the mean is the
            divider accent: the drag tint (169,77,193) or the resting hover
            tint (~95,60,120) - r > 80, b > 100, b - g > 45, r - g > 25.
            A frame is OK only when every band holds exactly ONE bar run and
            the runs start within 3 px of each other: a bar painted only part
            of the way down the window is a bad frame, not a pass.
    Dark    columns of the dark band (default rows 300-330) whose mean is
            near-black (every channel under 26): the strip a moved pane's
            child window shows where nothing painted (T4436 / T4441). Any
            dark column makes the frame bad.
    Barless no bar run in ANY band: the frame T4442's release blink shows and
            T4440's drag dropout shows.

  Each scored frame is put in the drag phase its time falls in, from the
  recorder's meta.json: 'fold' (mouse-down to the last fold move), 'release'
  (the hold, the release and the settle), 'unfold' (the drag back open).

  Pure pixel arithmetic over PNGs, so section A of the harness proves it on
  frames whose truth is known, anywhere, with no app and no capture.
  ASCII-only by design (PS 5.1 on this box mangles non-ASCII on rewrite).
#>

function Import-BladeFoldScore {
    if ('BladeFoldScore' -as [type]) { return }
    Add-Type -ReferencedAssemblies System.Drawing -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.Drawing;
using System.Drawing.Imaging;
using System.Runtime.InteropServices;
public sealed class BfRun {
    public int X, W;
    public BfRun(int x, int w) { X = x; W = w; }
    public override string ToString() { return "(" + X + "," + W + ")"; }
}
public sealed class BfFrame {
    public int Index;
    public double Ms;
    public string Phase = "";
    public List<BfRun>[] Bands;
    public int Dark;
    public bool Ok, Barless;
    public string Describe() {
        var parts = new List<string>();
        for (int i = 0; i < Bands.Length; i++) {
            var s = new List<string>();
            foreach (var r in Bands[i]) s.Add(r.ToString());
            parts.Add("b" + i + "[" + string.Join(" ", s.ToArray()) + "]");
        }
        if (Dark > 0) parts.Add("dark=" + Dark);
        return "f" + Index + " " + Ms.ToString("0.0") + "ms " + Phase + " " + string.Join(" ", parts.ToArray());
    }
}
public static class BladeFoldScore {
    // 0xRRGGBB per pixel, row-major.
    public static int[] Load(string path, out int w, out int h) {
        using (var bmp = new Bitmap(path)) {
            w = bmp.Width; h = bmp.Height;
            var d = bmp.LockBits(new Rectangle(0, 0, w, h), ImageLockMode.ReadOnly, PixelFormat.Format32bppArgb);
            try {
                var px = new int[w * h];
                for (int y = 0; y < h; y++)
                    Marshal.Copy(IntPtr.Add(d.Scan0, y * d.Stride), px, y * w, w);
                for (int i = 0; i < px.Length; i++) px[i] &= 0xFFFFFF;
                return px;
            } finally { bmp.UnlockBits(d); }
        }
    }
    static void ColumnMean(int[] px, int w, int h, int y0, int y1, int x, out double r, out double g, out double b) {
        r = g = b = 0; int n = 0;
        for (int y = Math.Max(0, y0); y < Math.Min(h, y1); y++) {
            int p = px[y * w + x];
            r += (p >> 16) & 0xFF; g += (p >> 8) & 0xFF; b += p & 0xFF; n++;
        }
        if (n > 0) { r /= n; g /= n; b /= n; }
    }
    public static bool IsBar(double r, double g, double b) {
        return r > 80 && b > 100 && b - g > 45 && r - g > 25;
    }
    public static List<BfRun> Runs(int[] px, int w, int h, int y0, int y1, int x0, int x1) {
        var runs = new List<BfRun>();
        int lo = Math.Max(0, x0), hi = Math.Min(w, x1);
        int start = -1;
        for (int x = lo; x < hi; x++) {
            double r, g, b; ColumnMean(px, w, h, y0, y1, x, out r, out g, out b);
            bool bar = IsBar(r, g, b);
            if (bar && start < 0) start = x;
            if (!bar && start >= 0) { runs.Add(new BfRun(start, x - start)); start = -1; }
        }
        if (start >= 0) runs.Add(new BfRun(start, hi - start));
        return runs;
    }
    public static int DarkColumns(int[] px, int w, int h, int y0, int y1, int x0, int x1) {
        int n = 0;
        for (int x = Math.Max(0, x0); x < Math.Min(w, x1); x++) {
            double r, g, b; ColumnMean(px, w, h, y0, y1, x, out r, out g, out b);
            if (Math.Max(r, Math.Max(g, b)) < 26) n++;
        }
        return n;
    }
    public static BfFrame Score(int[] px, int w, int h, int x0, int x1, int[] bandY0, int[] bandY1, int darkY0, int darkY1) {
        var f = new BfFrame();
        f.Bands = new List<BfRun>[bandY0.Length];
        bool ok = true, barless = true;
        int minX = int.MaxValue, maxX = int.MinValue;
        for (int i = 0; i < bandY0.Length; i++) {
            f.Bands[i] = Runs(px, w, h, bandY0[i], bandY1[i], x0, x1);
            if (f.Bands[i].Count != 1) ok = false;
            if (f.Bands[i].Count > 0) {
                barless = false;
                minX = Math.Min(minX, f.Bands[i][0].X); maxX = Math.Max(maxX, f.Bands[i][0].X);
            }
        }
        if (ok && maxX - minX > 3) ok = false;
        f.Dark = DarkColumns(px, w, h, darkY0, darkY1, x0, x1);
        if (f.Dark > 0) ok = false;
        f.Ok = ok; f.Barless = barless;
        return f;
    }
}
'@
}

# The strip bars2.py scored on the 2026-12-19 films: a 1500x700 DIP window at
# the box's 150% scale, three columns, the fold happening right of x=900.
function Get-BladeFoldGeometry {
    param($Meta = $null)
    $g = [ordered]@{ X0 = 900; X1 = 1850; BandY0 = @(55, 150, 380); BandY1 = @(70, 200, 440); DarkY0 = 300; DarkY1 = 330; FromMs = 700; ToMs = 7000 }
    if ($null -ne $Meta -and $Meta.PSObject.Properties['Score'] -and $null -ne $Meta.Score) {
        foreach ($k in @($g.Keys)) {
            if ($Meta.Score.PSObject.Properties[$k] -and $null -ne $Meta.Score.$k) { $g[$k] = $Meta.Score.$k }
        }
    }
    return [pscustomobject]$g
}

function Measure-BladeFoldFrame {
    param([int[]]$Pixels, [int]$Width, [int]$Height, $Geometry = (Get-BladeFoldGeometry))
    Import-BladeFoldScore
    return [BladeFoldScore]::Score($Pixels, $Width, $Height, [int]$Geometry.X0, [int]$Geometry.X1,
        [int[]]@($Geometry.BandY0), [int[]]@($Geometry.BandY1), [int]$Geometry.DarkY0, [int]$Geometry.DarkY1)
}

function Get-BladeFoldPhase {
    param([double]$Ms, [double]$FoldMs, [double]$UnfoldMs)
    if ($Ms -lt $FoldMs) { return 'fold' }
    if ($Ms -lt $UnfoldMs) { return 'release' }
    return 'unfold'
}

<#
Score a recorder run directory: meta.json (T0, TFold, TUnfold, Freq, Timeline
of { Index, Qpc, Png }, optional Score geometry) plus the PNGs it names.
Returns the frames, the bad ones, and per-phase counts.
#>
function Invoke-BladeFoldScore {
    param([Parameter(Mandatory = $true)][string]$RunDir, $Geometry = $null)
    Import-BladeFoldScore
    $metaPath = Join-Path $RunDir 'meta.json'
    if (-not (Test-Path -LiteralPath $metaPath)) { throw "Invoke-BladeFoldScore: no meta.json in $RunDir" }
    $m = Get-Content -LiteralPath $metaPath -Raw | ConvertFrom-Json
    if ($null -eq $Geometry) { $Geometry = Get-BladeFoldGeometry -Meta $m }
    $t0 = [double]$m.T0; $freq = [double]$m.Freq
    $foldMs = ([double]$m.TFold - $t0) / $freq * 1000.0
    $unfoldMs = ([double]$m.TUnfold - $t0) / $freq * 1000.0
    $frames = New-Object System.Collections.Generic.List[object]
    $missing = 0
    foreach ($e in @($m.Timeline)) {
        if ($null -eq $e) { continue }
        $ms = ([double]$e.Qpc - $t0) / $freq * 1000.0
        if ($ms -lt [double]$Geometry.FromMs -or $ms -gt [double]$Geometry.ToMs) { continue }
        $png = [string]$e.Png
        if (-not [IO.Path]::IsPathRooted($png)) { $png = Join-Path $RunDir $png }
        if (-not $png -or -not (Test-Path -LiteralPath $png)) { $missing++; continue }
        $w = 0; $h = 0
        $px = [BladeFoldScore]::Load($png, [ref]$w, [ref]$h)
        $f = Measure-BladeFoldFrame -Pixels $px -Width $w -Height $h -Geometry $Geometry
        $f.Index = [int]$e.Index; $f.Ms = $ms
        $f.Phase = Get-BladeFoldPhase -Ms $ms -FoldMs $foldMs -UnfoldMs $unfoldMs
        $frames.Add($f)
    }
    $byPhase = [ordered]@{}
    foreach ($ph in 'fold', 'release', 'unfold') {
        $in = @($frames | Where-Object { $_.Phase -eq $ph })
        $byPhase[$ph] = [pscustomobject]@{
            Frames  = $in.Count
            Bad     = @($in | Where-Object { -not $_.Ok }).Count
            Barless = @($in | Where-Object { $_.Barless }).Count
            Dark    = @($in | Where-Object { $_.Dark -gt 0 }).Count
        }
    }
    $bad = @($frames | Where-Object { -not $_.Ok })
    $line = "frames $($frames.Count) bad $($bad.Count)" + (($byPhase.Keys | ForEach-Object {
        $p = $byPhase[$_]; " | $_ $($p.Frames) bad=$($p.Bad) barless=$($p.Barless) dark=$($p.Dark)" }) -join '')
    return [pscustomobject]@{
        RunDir = $RunDir; Frames = $frames.Count; Missing = $missing; Bad = $bad; ByPhase = $byPhase
        FoldMs = $foldMs; UnfoldMs = $unfoldMs; Geometry = $Geometry; Line = $line
    }
}
