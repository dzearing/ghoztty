# On-screen oracle for the viewer contents card's compositor slide (tracker
# T2800, the on-screen half of T2764).
#
# In a narrow viewer the contents card is an overlay that slides in from the
# content's left edge when the nav bar's contents button is pressed, and back
# out on the next press. Since T2764 the slide (150 ms, ease-out cubic) is
# declared to DirectComposition once and DWM steps it at the display's
# refresh; the card's own window waits hidden at its resting place and is
# handed back when the slide ends. ViewerPane.zig's host-floor test proves the
# PATH (compositor=true, declared, no failures, the window hidden mid-slide)
# on the background test desktop, which DWM never composes. What it cannot see
# is whether the picture actually moves on every refresh, and whether the
# hand-back shows a blank or a doubled card for a frame. This script films it.
#
# Same technique as hover-tint-fade-onscreen.ps1 (T2797), bell-fade-onscreen.ps1
# (T2469) and focus-glow-onscreen.ps1 (T2627): the app runs as a GHOST window
# on the input desktop (GHOZTTY_DEBUG_GHOST=bottom, debug builds only: never
# activated, bottom of the z-order), so the person at the desk sees nothing,
# and ghoztty-comp-spike.exe --film-hwnd records every frame DWM composes of
# it. The window is split once with a markdown viewer on the right, narrow
# enough for the compact contents card; a WM_LBUTTONDOWN/UP is POSTED to the
# nav bar's contents button (its rect read from the bar's own tooltip log).
# No real pointer moves. GHOZTTY_DEBUG_TOC_SLIDE_STALL_MS blocks the window's
# thread for the stall the moment each slide starts - the stand-in for a busy
# UI thread.
#
# Each frame is scored against the LAST frame of the film (the page at rest,
# the card gone): over the viewer's half of the window, below its nav bar, the
# columns that differ are the card. The card comes in from the left edge, so
# the RIGHTMOST differing column is its right edge, which is the slide's x
# plus a constant. Each slide is scored on its own:
#
#   advance  = changed frames / refreshes the slide spanned   (>= 0.98)
#   max hold = the most refreshes one position stayed on screen (<= 1)
#   max jump = the largest single move, as a share of the slide, against the
#              curve's own largest step at this refresh (+10 points, < 50%)
#   hand-back = every frame between the two slides shows the card where it
#              came to rest, at its full width: no blank frame, no doubled card
#
# Arms (both GHOZTTY_COMP_PRESENT=1), at every stall in -StallMs (0, 50, 500):
#   - declared: the shipped path. Both slides advance on every refresh through
#               the stall and take about their own 150 ms.
#   - stepped:  GHOZTTY_DEBUG_TOC_SLIDE_STEPPED=1 - the same card stepped on
#               the UI thread, the pre-T2764 way. Control: at a stall of 50 ms
#               or more the slide in must FREEZE and snap (a jump of at least
#               half the slide).
#
#   powershell -NoProfile -File scripts\toc-slide-onscreen.ps1
#   powershell -NoProfile -File scripts\toc-slide-onscreen.ps1 -StallMs 500
#   powershell -NoProfile -File scripts\toc-slide-onscreen.ps1 -NegativeControl   # must go red
#
# -NegativeControl drops every other changed frame from the 'declared' films
# before they are scored (a slide at half the refresh rate): the advance and
# hold checks must fail.
#
# Films go under the repo's temp\ by default (not %TEMP%): a 120 Hz film is a
# few hundred full-window bitmaps, and they are deleted after scoring unless
# -KeepFrames.

param(
    [string]$Exe = (Join-Path $PSScriptRoot '..\zig-out\bin\ghoztty.exe'),
    [string]$Spike = (Join-Path $PSScriptRoot '..\zig-out\bin\ghoztty-comp-spike.exe'),
    [string[]]$Arms = @('declared', 'stepped'),
    [int[]]$StallMs = @(0, 50, 500),
    [int]$HoldMs = 700,
    [string]$OutDir,
    [switch]$KeepFrames,
    [switch]$Trace,
    [switch]$NegativeControl
)

$ErrorActionPreference = 'Continue'
Set-StrictMode -Off

$testLib = Join-Path $PSScriptRoot '..\test\win32\lib'
. (Join-Path $testLib 'CleanSlate.ps1')
. (Join-Path $testLib 'Isolation.ps1')
. (Join-Path $testLib 'TestDesktop.ps1')
. (Join-Path $testLib 'OccludedDisplay.ps1')   # T2650: a film of an occluded display is skipped, never scored
Add-Type -AssemblyName System.Drawing

$script:passes = 0
$script:failures = 0
function Assert($name, $cond) {
    if ($cond) { "  PASS $name"; $script:passes++ }
    else { "  FAIL $name"; $script:failures++ }
}

$Exe = [System.IO.Path]::GetFullPath($Exe)
$Spike = [System.IO.Path]::GetFullPath($Spike)
if (-not (Test-Path $Exe)) { "SETUP FAIL: $Exe not found - build it first"; exit 2 }
if (-not (Test-Path $Spike)) { "SETUP FAIL: $Spike not found - zig build comp-spike -Dapp-runtime=win32 -Doptimize=Debug"; exit 2 }

. (Join-Path $PSScriptRoot 'lib\ScratchDir.ps1')
$OutDir = Resolve-ProbeOutDir -RepoPath (Join-Path $PSScriptRoot '..') -Name 'toc-slide-film' -OutDir $OutDir
New-Item -ItemType Directory -Force $OutDir | Out-Null
$OutDir = [System.IO.Path]::GetFullPath($OutDir)
$savedLocalAppData = $env:LOCALAPPDATA
$knobs = 'GHOZTTY_COMP_PRESENT', 'GHOZTTY_DEBUG_GHOST', 'GHOZTTY_TEST_NO_OCCLUSION', 'GHOZTTY_DEBUG_TOC_SLIDE_STALL_MS',
    'GHOZTTY_DEBUG_TOC_SLIDE_STEPPED'
$saved = @{}
foreach ($k in $knobs) { $saved[$k] = [Environment]::GetEnvironmentVariable($k) }

Add-Type -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
public static class TsWin {
    public delegate bool EnumProc(IntPtr h, IntPtr l);
    [DllImport("user32.dll")] public static extern bool EnumWindows(EnumProc cb, IntPtr l);
    [DllImport("user32.dll")] public static extern bool EnumChildWindows(IntPtr parent, EnumProc cb, IntPtr l);
    [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetClassName(IntPtr h, System.Text.StringBuilder s, int n);
    [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr h);
    [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] public static extern bool PostMessage(IntPtr h, uint msg, IntPtr w, IntPtr l);
    [StructLayout(LayoutKind.Sequential)] public struct RECT { public int L, T, R, B; }
    [StructLayout(LayoutKind.Sequential)] public struct POINT { public int X, Y; }
    [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h, out RECT r);
    [DllImport("user32.dll")] public static extern bool ClientToScreen(IntPtr h, ref POINT p);
    static string Cls(IntPtr h) { var sb = new System.Text.StringBuilder(64); GetClassName(h, sb, 64); return sb.ToString(); }
    public static IntPtr[] TopLevel(uint pid, string cls) {
        var list = new List<IntPtr>();
        EnumWindows((h, l) => {
            uint p; GetWindowThreadProcessId(h, out p);
            if (p == pid && IsWindowVisible(h) && Cls(h) == cls) list.Add(h);
            return true;
        }, IntPtr.Zero);
        return list.ToArray();
    }
    public static IntPtr[] Children(IntPtr parent, string cls) {
        var list = new List<IntPtr>();
        EnumChildWindows(parent, (h, l) => { if (Cls(h) == cls && IsWindowVisible(h)) list.Add(h); return true; }, IntPtr.Zero);
        return list.ToArray();
    }
    public static void Click(IntPtr h, int x, int y) {
        IntPtr lp = (IntPtr)(((y & 0xFFFF) << 16) | (x & 0xFFFF));
        PostMessage(h, 0x0201, (IntPtr)1, lp);   // WM_LBUTTONDOWN, MK_LBUTTON
        PostMessage(h, 0x0202, IntPtr.Zero, lp); // WM_LBUTTONUP
    }
}
public static class TsScore {
    // Mean |f - t| per sampled pixel between frame f and the landed card t
    // displaced s px to the left: frame column x shows card column x + s, over
    // the card's columns that are still right of the clip edge.
    static double Sad(byte[] f, byte[] t, int stride, int clip, int cardL, int cardW, int y0, int y1, int s) {
        int xa = Math.Max(clip, cardL - s), xb = cardL - s + cardW;
        if (xb - xa < 8) return double.MaxValue;
        long sum = 0; long n = 0;
        for (int y = y0; y < y1; y += 3) {
            int row = y * stride;
            for (int x = xa; x < xb; x += 2) {
                int i = row + x * 4, j = row + (x + s) * 4;
                sum += Math.Abs(f[i] - t[j]) + Math.Abs(f[i + 1] - t[j + 1]) + Math.Abs(f[i + 2] - t[j + 2]);
                n++;
            }
        }
        return (double)sum / n;
    }
    // Where the card is in frame f: the displacement s (0 = landed, cardW +
    // margin = gone) that best matches the landed card t, coarse then fine.
    // Returns { s, mean error * 100 } - a card that is not there at all
    // matches nowhere well, which the caller reads from the error.
    public static int[] Locate(byte[] f, byte[] t, int stride, int clip, int cardL, int cardW, int y0, int y1) {
        int maxS = cardL - clip + cardW - 8;
        int best = maxS; double bestE = double.MaxValue;
        for (int s = 0; s <= maxS; s += 4) { double e = Sad(f, t, stride, clip, cardL, cardW, y0, y1, s); if (e < bestE) { bestE = e; best = s; } }
        int c = best;
        for (int s = Math.Max(0, c - 4); s <= Math.Min(maxS, c + 4); s++) { double e = Sad(f, t, stride, clip, cardL, cardW, y0, y1, s); if (e < bestE) { bestE = e; best = s; } }
        return new int[] { best, (int)(bestE * 100) };
    }
}
'@

function Read-Text($path) {
    if (Test-Path $path) { return [string](Get-Content $path -Raw -ErrorAction SilentlyContinue) }
    return ''
}
function Read-From($path, $from) {
    $s = Read-Text $path
    if ($s.Length -le $from) { return '' }
    return $s.Substring($from)
}
function Wait-LogFrom($path, $from, $pattern, $ms) {
    $deadline = (Get-Date).AddMilliseconds($ms)
    do {
        if ((Read-From $path $from) -match $pattern) { return $true }
        Start-Sleep -Milliseconds 100
    } while ((Get-Date) -lt $deadline)
    return $false
}

function Get-Pixels($path) {
    $bmp = New-Object System.Drawing.Bitmap $path
    try {
        $rect = New-Object System.Drawing.Rectangle(0, 0, $bmp.Width, $bmp.Height)
        $data = $bmp.LockBits($rect, [System.Drawing.Imaging.ImageLockMode]::ReadOnly, [System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
        $bytes = New-Object byte[] ($data.Stride * $bmp.Height)
        [System.Runtime.InteropServices.Marshal]::Copy($data.Scan0, $bytes, 0, $bytes.Length)
        $o = [pscustomobject]@{ W = $bmp.Width; H = $bmp.Height; Stride = $data.Stride; B = $bytes }
        $bmp.UnlockBits($data)
        return $o
    } finally { $bmp.Dispose() }
}

# viewer_toc_layout.zig's slideEase: ease-out cubic, 1 - (1 - t)^3. The
# slide's largest single-refresh step, in either direction, is its value at
# one refresh.
function Get-SlideEase([double]$t) {
    if ($t -le 0) { return 0.0 }
    if ($t -ge 1) { return 1.0 }
    $v = 1 - $t
    return 1 - $v * $v * $v
}

# One slide inside the film: rows[$from..] going from edge $a toward edge $b.
# Returns $null when the film never reaches $b; else the slide's numbers and
# the indices it started and ended on.
function Measure-Slide($rows, [int]$from, [long]$a, [long]$b, [double]$period, [bool]$thin) {
    $span = [Math]::Abs($b - $a)
    $tol = [Math]::Max(2, [long]($span / 100))
    $first = -1; $last = -1
    for ($i = $from; $i -lt $rows.Count; $i++) {
        if ($first -lt 0 -and [Math]::Abs($rows[$i].Y - $a) -gt $tol) { $first = $i }
        if ($first -ge 0 -and [Math]::Abs($rows[$i].Y - $b) -le $tol) { $last = $i; break }
    }
    if ($first -lt 0 -or $last -lt $first) { return $null }
    $steps = New-Object System.Collections.Generic.List[object]
    $steps.Add($rows[$first])
    for ($i = $first + 1; $i -le $last; $i++) {
        if ([Math]::Abs($rows[$i].Y - $steps[$steps.Count - 1].Y) -gt 0) { $steps.Add($rows[$i]) }
    }
    if ($thin) {
        $kept = New-Object System.Collections.Generic.List[object]
        for ($i = 0; $i -lt $steps.Count; $i++) { if ($i % 2 -eq 0 -or $i -eq $steps.Count - 1) { $kept.Add($steps[$i]) } }
        $steps = $kept
    }
    $refreshes = [Math]::Max(1, [Math]::Round(($steps[$steps.Count - 1].T - $steps[0].T) / $period))
    $hold = 0
    for ($i = 1; $i -lt $steps.Count; $i++) { $hold = [Math]::Max($hold, [Math]::Round(($steps[$i].T - $steps[$i - 1].T) / $period)) }
    # The first visible position counts as a jump from the one before it.
    $jump = [Math]::Abs($steps[0].Y - $a)
    for ($i = 1; $i -lt $steps.Count; $i++) { $jump = [Math]::Max($jump, [Math]::Abs($steps[$i].Y - $steps[$i - 1].Y)) }
    $advance = if ($steps.Count -gt 1) { ($steps.Count - 1) / $refreshes } else { 0 }
    return [pscustomobject]@{
        Advance = $advance; Hold = $hold; JumpPct = 100.0 * $jump / $span; Ms = $steps[$steps.Count - 1].T - $steps[0].T
        Values = $steps.Count; Refreshes = $refreshes; Start = $first; End = $last
        Trace = (($steps | ForEach-Object { '{0:f0}' -f (100.0 * [Math]::Abs($_.Y - $a) / $span) }) -join ' ')
    }
}

# Score one film. Fills $script:slides with In, Out (either may be $null), the
# hand-back numbers and the display period. $geo is the landed card's place
# in the window (L, T, W, H) and the clip edge it slides in from.
function Score-Film($label, $dir, [bool]$thin, $geo) {
    $script:slides = $null
    $list = @(Get-Content (Join-Path $dir 'frames.txt') | Where-Object { $_ -match '^\d' })
    if ($list.Count -lt 3) { Assert "$label.4 enough frames ($($list.Count))" $false; return }
    $meta = @(foreach ($line in $list) { $p = $line -split ' '; [pscustomobject]@{ I = [int]$p[0]; T = [double]$p[1] / 10000.0 } })
    # The template is the LANDED card: the frame before the film's longest
    # quiet spell, which is the hold between the two slides (DWM composes
    # nothing while nothing moves). The film writes a frame only when DWM
    # composes one, so there is no frame of the page before the slide.
    $gi = 0; $gmax = -1.0
    for ($i = 0; $i -lt $meta.Count - 1; $i++) { $g = $meta[$i + 1].T - $meta[$i].T; if ($g -gt $gmax) { $gmax = $g; $gi = $i } }
    $tpl = Get-Pixels (Join-Path $dir ('f{0:d4}.bmp' -f $meta[$gi].I))
    $y0 = [Math]::Max(0, $geo.T + 40); $y1 = [Math]::Min($tpl.H, $geo.T + $geo.H - 8)
    "  template f$($meta[$gi].I) (held $('{0:f0}' -f $gmax) ms); card $($geo.W)px at x=$($geo.L) clip x=$($geo.Clip) rows $y0-$y1"
    $bad = 0
    $raw = @(foreach ($m in $meta) {
        $px = Get-Pixels (Join-Path $dir ('f{0:d4}.bmp' -f $m.I))
        if ($px.W -ne $tpl.W -or $px.H -ne $tpl.H) { $bad++; continue }
        $e = [TsScore]::Locate($px.B, $tpl.B, $px.Stride, $geo.Clip, $geo.L, $geo.W, $y0, $y1)
        [pscustomobject]@{ I = $m.I; T = $m.T; S = [int]$e[0]; Err = [int]$e[1] }
    })
    Assert "$label.4 every frame is the window's size ($($tpl.W)x$($tpl.H), $bad off)" ($bad -eq 0)
    # A card that is not on screen matches nowhere: its error is the page's,
    # far above a card's at any displacement. Calibrate on the film itself:
    # the last frame is the page with the card gone.
    $maxS = $geo.L - $geo.Clip + $geo.W - 8
    $goneErr = $raw[$raw.Count - 1].Err
    $cut = [Math]::Max(300, [int]($goneErr * 0.5))
    $rows = @(foreach ($r in $raw) {
        $present = $r.Err -lt $cut
        [pscustomobject]@{ I = $r.I; T = $r.T; Y = [long]$(if ($present) { $maxS - $r.S } else { 0 }); Err = $r.Err; Present = $present }
    })
    if ($Trace) { $rows | ForEach-Object { "    f$($_.I) t=$('{0:f1}' -f ($_.T - $rows[0].T)) x=$($_.Y) err=$($_.Err)$(if (-not $_.Present) { ' (no card)' })" } }
    $gaps = @(for ($i = 1; $i -lt $rows.Count; $i++) { $rows[$i].T - $rows[$i - 1].T }) | Where-Object { $_ -gt 3 } | Sort-Object
    $period = if ($gaps.Count -gt 0) { [double]$gaps[0] } else { 8.333 }
    $base = 0
    $peak = [long]$maxS
    $span = $peak
    "  frames=$($rows.Count) period_ms=$('{0:f3}' -f $period) travel=$span px gone_err=$goneErr cut=$cut"
    $seen = @($rows | Where-Object { $_.Y -ge $peak - 2 }).Count -gt 0
    Assert "$label.5 the film saw the card land" $seen
    if (-not $seen) {
        $rows | Select-Object -First 60 | ForEach-Object { "    f$($_.I) t=$('{0:f1}' -f ($_.T - $rows[0].T)) x=$($_.Y) err=$($_.Err)" }
        return
    }
    $in = Measure-Slide $rows 0 $base $peak $period $thin
    $out = if ($in) { Measure-Slide $rows ($in.End + 1) $peak $base $period $thin } else { $null }
    foreach ($s in @(@('in', $in), @('out', $out))) {
        if ($s[1]) { "  slide $($s[0]): positions=$($s[1].Values) over $('{0:f1}' -f $s[1].Ms) ms = $($s[1].Refreshes) refreshes; advance=$('{0:f3}' -f $s[1].Advance) max_hold=$($s[1].Hold) max_jump=$('{0:f1}' -f $s[1].JumpPct)%"; if ($s[1].Values -le 40) { "    $($s[1].Trace)" } }
    }
    # The hand-back: every frame from the end of the slide in to the start of
    # the slide out. The card's window comes up at its resting place and the
    # visual comes down after it, so each of those frames must show the card
    # where it landed (its right edge) at its landed width (the columns it
    # covers) - a blank frame loses both, a doubled card widens the second.
    $hand = $null
    if ($in -and $out) {
        # Landed means at the resting place AND matching the landed picture
        # closely: a blank frame has no card, and a doubled one (the window
        # up beside a visual that is not) no longer matches the template.
        $tolE = [Math]::Max(2, [long]($span / 100))
        $plateau = @($rows[$in.End..($out.Start - 1)])
        $errs = @($plateau | ForEach-Object { $_.Err } | Sort-Object)
        # A card still settling its last pixel scores ~300 against the
        # landed picture; a blank frame scores the page's (~2000+) and a
        # doubled card well above a settling one.
        $errCap = [Math]::Max(800, 3 * $errs[[int]($errs.Count / 2)])
        $off = @($plateau | Where-Object { -not $_.Present -or [Math]::Abs($_.Y - $peak) -gt $tolE -or $_.Err -gt $errCap })
        $hand = [pscustomobject]@{ Frames = $plateau.Count; Off = $off.Count
            Detail = (($off | Select-Object -First 6 | ForEach-Object { "f$($_.I):x=$($_.Y),err=$($_.Err)$(if (-not $_.Present) { ',no-card' })" }) -join ' ') }
        "  hand-back: $($hand.Frames) frame(s) between the slides, err cap $errCap, $($hand.Off) off $($hand.Detail)"
    }
    $script:slides = [pscustomobject]@{ In = $in; Out = $out; Hand = $hand; Period = $period }
}

[void](Stop-RepoGhoztty -Exe $Exe -SettleMs 600)
[void](Set-GhozttyTestIsolation -Tag 'tocfilm')
Assert-GhozttyIsolatedBuild -Exe $Exe | Out-Null
Register-RepoBuildTeardown -Exe $Exe | Out-Null
# The input desktop, on purpose: DWM composes nothing else. Every window the
# app makes is a ghost, so nothing is shown and nothing is activated.
$td = New-TestDesktop -Interactive

$shell = Join-Path $OutDir 'quiet.ps1'
Set-Content -Path $shell -Encoding ascii -Value @'
Clear-Host
[Console]::CursorVisible = $false
Start-Sleep -Seconds 3600
'@
# Many headings: that is what gives the viewer a contents card.
$doc = Join-Path $OutDir 'contents.md'
$md = New-Object System.Text.StringBuilder
[void]$md.AppendLine('# Contents slide film')
foreach ($n in 1..14) { [void]$md.AppendLine(''); [void]$md.AppendLine("## Section $n"); [void]$md.AppendLine(''); [void]$md.AppendLine("Paragraph $n of the film page.") }
Set-Content -Path $doc -Encoding ascii -Value $md.ToString()
# Both go onto a native argv below (+split), where PowerShell 5.1 does not
# escape an embedded double quote, so they carry none: the path is refused
# instead when it holds a space or a quote.
if ($OutDir -match '[\s"]') { throw "toc-slide film: -OutDir must not contain a space or a quote ($OutDir)" }
$cmd = "powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -File $shell"

try {
    foreach ($stall in $StallMs) {
    foreach ($arm in $Arms) {
        $label = "$arm@$stall"
        "== $label (GHOZTTY_COMP_PRESENT=1, GHOZTTY_DEBUG_TOC_SLIDE_STEPPED=$(if ($arm -eq 'stepped') { '1' } else { 'unset' }), stall $stall ms, hold $HoldMs ms)"
        [void](Stop-RepoGhoztty -Exe $Exe -SettleMs 600)
        $dir = Join-Path $OutDir "$arm-$stall"
        if (Test-Path $dir) { Get-ChildItem $dir -File -Recurse | ForEach-Object { Remove-Item $_.FullName } }
        New-Item -ItemType Directory -Force $dir | Out-Null
        $env:LOCALAPPDATA = $dir
        $env:GHOZTTY_DEBUG_GHOST = 'bottom'
        # A ghost sits under the user's windows, so the app would park its
        # renderer as occluded (T1951) after the first frame.
        $env:GHOZTTY_TEST_NO_OCCLUSION = '1'
        $env:GHOZTTY_DEBUG_TOC_SLIDE_STALL_MS = "$stall"
        $env:GHOZTTY_COMP_PRESENT = '1'
        if ($arm -eq 'stepped') { $env:GHOZTTY_DEBUG_TOC_SLIDE_STEPPED = '1' } else { Remove-Item env:GHOZTTY_DEBUG_TOC_SLIDE_STEPPED -ErrorAction SilentlyContinue }
        $err = Join-Path $dir 'stderr.txt'
        $app = Start-OnTestDesktop -Exe $Exe -Arguments @(
            '--config-default-files=false', '--session-persistence=false',
            '--window-width=110', '--window-height=32', '--background=#101418',
            '--cursor-style-blink=false', '--unfocused-split-opacity=1',
            "--command=$cmd", "--title=t2800-$label") -StdErr $err
        $top = $null
        for ($t = 0; $t -lt 100 -and -not $top; $t++) {
            $w = @([TsWin]::TopLevel([uint32]$app.Pid, 'GhozttyWindow'))
            if ($w.Count -gt 0) { $top = $w[0] } else { Start-Sleep -Milliseconds 200 }
        }
        Assert "$label.0 the ghost window came up" ($null -ne $top)
        if (-not $top) { continue }
        Start-Sleep -Milliseconds 1500
        # argv-audit: $doc is a fixed path with no double quote and no trailing backslash (the folder is refused above if it holds a space or quote), so it survives a native argv
        & $Exe +split '--direction=right' "--name=ts$arm$stall" "--view=$doc" 2>$null | Out-Null
        # The viewer's nav bar states its buttons' rects once it lays out; the
        # contents button is there only in the narrow (compact) layout.
        $navLine = $null
        $deadline = (Get-Date).AddSeconds(20)
        do {
            $navLine = @((Read-Text $err) -split "`n" | Where-Object { $_ -match 'viewer nav tips pane=\S+ .*contents:paint=' }) | Select-Object -Last 1
            if (-not $navLine) { Start-Sleep -Milliseconds 200 }
        } while (-not $navLine -and (Get-Date) -lt $deadline)
        Assert "$label.1 the viewer came up narrow, with a contents button in its nav bar" ($null -ne $navLine)
        if (-not $navLine) { continue }
        $null = $navLine -match 'contents:paint=[-\d,]+:tool=(-?\d+),(-?\d+),(-?\d+),(-?\d+)'
        $cx = [int](([int]$Matches[1] + [int]$Matches[3]) / 2); $cy = [int](([int]$Matches[2] + [int]$Matches[4]) / 2)
        $nav = @([TsWin]::Children($top, 'GhozttyViewerNav')) | Select-Object -First 1
        Assert "$label.2 the nav bar window is up (hwnd $nav), contents button at $cx,$cy" ($null -ne $nav)
        if ($null -eq $nav) { continue }
        $wr = New-Object TsWin+RECT
        [void][TsWin]::GetWindowRect($top, [ref]$wr)
        # The page renders and the shells clear and hide their cursors.
        Start-Sleep -Milliseconds 3000
        $mark = (Read-Text $err).Length

        $slideMs = 150 + $stall
        $fdir = Join-Path $dir 'film'
        $filmErr = Join-Path $dir 'film.txt'
        $filmMs = 300 + 2 * $slideMs + $HoldMs + 900
        $fp = Start-Process -FilePath $Spike -ArgumentList @("--film-hwnd=$([int64]$top)", "--film-dir=`"$fdir`"", "--film-ms=$filmMs") `
            -NoNewWindow -PassThru -RedirectStandardError $filmErr
        $ready = $false
        for ($t = 0; $t -lt 100 -and -not $ready; $t++) { $ready = Test-Path (Join-Path $fdir 'ready'); if (-not $ready) { Start-Sleep -Milliseconds 50 } }
        Assert "$label.3 the film started" $ready
        Start-Sleep -Milliseconds 300
        # Posted presses on the contents button: in, then out. No real pointer
        # moves.
        [TsWin]::Click($nav, $cx, $cy)
        Start-Sleep -Milliseconds ($slideMs + 250)
        # Landed: the card is its own window again, at its resting place. That
        # rect (and the slide's own x, from the log) is the score's geometry.
        $card = @([TsWin]::Children($top, 'GhozttyViewerTOC')) | Select-Object -First 1
        $cr = New-Object TsWin+RECT
        $geo = $null
        if ($card -and [TsWin]::GetWindowRect($card, [ref]$cr)) {
            $restX = 15
            if ((Read-From $err $mark) -match 'viewer toc slide on compositor pane=\S+ from=\S+ to=1 ms=\d+ x=(-?\d+)->(-?\d+)') { $restX = [int]$Matches[2] }
            $geo = [pscustomobject]@{ L = $cr.L - $wr.L; T = $cr.T - $wr.T; W = $cr.R - $cr.L; H = $cr.B - $cr.T; Clip = $cr.L - $wr.L - $restX }
        }
        Start-Sleep -Milliseconds ([Math]::Max(0, $HoldMs - 250))
        [TsWin]::Click($nav, $cx, $cy)
        [void]$fp.WaitForExit(60000)
        $filmOut = (Read-Text $filmErr).Trim()
        "  $filmOut"
        Assert "$label.3a the film finished" ($filmOut -match '^FILM ok')
        if ($arm -eq 'declared') {
            Assert "$label.3b the slide in went on the compositor (log)" (Wait-LogFrom $err $mark 'viewer toc slide on compositor pane=\S+ from=0\.000 to=1 ' 2000)
            Assert "$label.3c ... and ended handed back to its window, compositor=true ui_steps=0 (log)" (Wait-LogFrom $err $mark 'viewer toc slide done pane=\S+ to=1 ms=\d+ compositor=true ui_steps=0' 3000)
            Assert "$label.3d ... and so did the slide out (log)" (Wait-LogFrom $err $mark 'viewer toc slide done pane=\S+ to=0 ms=\d+ compositor=true ui_steps=0' 3000)
            Assert "$label.3e no slide fell back to stepping (log)" (-not ((Read-From $err $mark) -match 'viewer toc slide (compositor unavailable|could not go on the compositor)'))
        } else {
            Assert "$label.3b the slide in was stepped on the UI thread (log)" (Wait-LogFrom $err $mark 'viewer toc slide done pane=\S+ to=1 compositor=false ui_steps=[1-9]' 3000)
            Assert "$label.3d ... and so was the slide out (log)" (Wait-LogFrom $err $mark 'viewer toc slide done pane=\S+ to=0 compositor=false ui_steps=[1-9]' 3000)
        }
        if ($stall -gt 0) { Assert "$label.3f the UI thread stalled $stall ms as each slide began (log)" (Wait-LogFrom $err $mark "viewer toc slide debug stall ms=$($stall)[\s\S]*viewer toc slide debug stall ms=$($stall)" 1000) }

        Assert "$label.3g the landed card's window was found at rest (window $($wr.R - $wr.L)x$($wr.B - $wr.T); card $(if ($geo) { "$($geo.W)x$($geo.H) at $($geo.L),$($geo.T), clip x=$($geo.Clip)" } else { 'none' }))" ($null -ne $geo)
        if (-not $geo) { continue }
        Score-Film $label $fdir ($NegativeControl -and $arm -eq 'declared') $geo
        $s = $script:slides
        if ($s) {
            # The curve's own largest step at this refresh, in either direction.
            $curve = 100.0 * (Get-SlideEase ($s.Period / 150.0))
            $cap = [Math]::Min(49.0, $curve + 10)
            foreach ($which in @('in', 'out')) {
                $r = if ($which -eq 'in') { $s.In } else { $s.Out }
                if ($arm -eq 'declared') {
                    Assert "$label.6$which the film saw the whole slide $which" ($null -ne $r)
                    if (-not $r) { continue }
                    Assert "$label.7$which the compositor slide advanced on every refresh (advance $('{0:f3}' -f $r.Advance) >= 0.98)" ($r.Advance -ge 0.98)
                    Assert "$label.8$which ... and no position was held past one refresh (max hold $($r.Hold))" ($r.Hold -le 1)
                    Assert "$label.9$which ... and it took about the slide's 150 ms ($('{0:f0}' -f $r.Ms) ms), not the stall's length" ($r.Ms -lt 250)
                    Assert "$label.10$which ... and moved in small steps (max jump $('{0:f1}' -f $r.JumpPct)% <= $('{0:f1}' -f $cap)%, the curve's largest step $('{0:f1}' -f $curve)%)" ($r.JumpPct -le $cap)
                } elseif ($which -eq 'in' -and $stall -ge 50) {
                    # A frozen slide snaps: the film sees one or two positions.
                    # (Only the slide IN: ease-out leaves the start of a slide
                    # out so slow that a stall there costs no visible jump.)
                    $snapped = ($null -eq $r) -or ($r.JumpPct -ge 50)
                    $j = if ($r) { '{0:f1}%' -f $r.JumpPct } else { 'no slide frames' }
                    Assert "$label.6in control: the stepped slide in froze through the stall and snapped (max jump $j >= 50%)" $snapped
                }
            }
            if ($arm -eq 'declared') {
                Assert "$label.11 the film saw the hand-back between the slides" ($null -ne $s.Hand)
                if ($s.Hand) {
                    Assert "$label.12 the hand-back showed no blank or doubled card ($($s.Hand.Off) of $($s.Hand.Frames) frame(s) off the landed card)" ($s.Hand.Off -eq 0)
                }
            }
        }

        $fgPid = [uint32]0
        [void][TsWin]::GetWindowThreadProcessId([TsWin]::GetForegroundWindow(), [ref]$fgPid)
        Assert "$label.F the ghost never took the foreground (fg pid $fgPid)" ($fgPid -ne [uint32]$app.Pid)
        if (-not $KeepFrames) { Get-ChildItem $fdir -Filter 'f*.bmp' -ErrorAction SilentlyContinue | ForEach-Object { Remove-Item $_.FullName } }
    }
    }
} finally {
    foreach ($k in $knobs) {
        if ($null -ne $saved[$k]) { Set-Item "env:$k" $saved[$k] } else { Remove-Item "env:$k" -ErrorAction SilentlyContinue }
    }
    [void](Stop-RepoGhoztty -Exe $Exe -SettleMs 600)
    Remove-TestDesktop | Out-Null
    $env:LOCALAPPDATA = $savedLocalAppData
}

"  films kept in $OutDir"
Exit-IfOccludedDisplay -Root $OutDir
if ($script:failures -eq 0) { "ALL PASS ($script:passes)"; exit 0 }
"$script:failures FAILURE(S), $script:passes pass"
exit 1
