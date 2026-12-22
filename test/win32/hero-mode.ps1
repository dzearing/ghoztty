# Hero-mode TRUE-port oracle (T58 design / T59a acceptance; supersedes the
# T19 static-stand-in oracle).
#
# Drives REAL key chords into the debug build and asserts the T58 layout.
# PHASE 1 (2 panes - both tiles fit on-screen): snapshot pipeline oracle:
#   with a busy loop running in the HIDDEN pane, the debug log shows
#   "hero snap committed" lines and the owner-painted carousel region's
#   pixels CHANGE between shots (thumbnails refreshing from hidden-pane
#   renderer captures).
# PHASE 2 (3 panes): layout + interaction:
#   1. ctrl+shift+space: exactly ONE visible pane (the hero) at ~75%
#      width / full height on the left; every OTHER leaf HIDDEN
#      (IsWindowVisible false) and sized EXACTLY like the hero rect (T58:
#      all leaves stay hero-sized so selection swaps need no reflow); the
#      carousel column contains NO child HWNDs (it is owner-painted).
#   2. ctrl+alt+down moves the selection: a different leaf becomes the
#      single visible pane, at the same hero rect.
#   3. Click a carousel tile: selects that leaf (mouse-up inside tile).
#   3b. ctrl+shift+down/up ALSO navigates (T61: swap_split is intercepted
#       in hero mode instead of silently swapping the hidden tree).
#   4. ctrl+shift+space again restores the exact tree geometry.
#   5. Palette path (T57): ctrl+shift+p -> "hero" -> Enter produces the
#      same hero layout.
# PHASE 3 (T59b - interactions & motion):
#   6. Click-swap ANIMATES: mid-slide every hero HWND is hidden (the
#      region owner-paints sliding snapshots); skipped when the OS
#      reduced-motion setting disables client-area animations.
#   7. Hover + wheel reach the carousel (debug-log oracles); with 5 tiles
#      the strip overflows and the wheel offset is nonzero.
#   8. The divider MARK is design-system compliant (T250): bandPx wide (the
#      same 2 DIP as a split divider), painted with the run's
#      `split-divider-color`, and it changes color under the pointer.
#   9. Divider drag narrows the hero (all leaves re-sized to the new hero
#      rect); double-clicking the divider resets the ratio to 0.25.
#  10. T2130: a divider drag whose capture is lost mid-drag ends there - the
#      button-less moves after it do not go on resizing the hero.
#
# T218 batch 6: migrated onto the BACKGROUND test desktop
# (test/win32/lib/TestDesktop.ps1), so the run never takes the user's
# foreground - asserted here, not assumed.
#
# WHY THE CAROUSEL PIXEL ORACLE STILL WORKS AND THE PANE ONE DOES NOT. The
# harness's CAPTURE LIMIT is about the OpenGL terminal surface, which
# PrintWindow returns as a flat fill. The carousel is the other half: it has NO
# child HWNDs, HeroCarousel.paint draws it into the PARENT window's DC inside
# BeginPaint/EndPaint, and every thumbnail refresh goes through InvalidateRect
# (Window.zig, WM_APP_HERO_SNAP) - so what the capture reads is a repaint from
# current state rather than whatever was last drawn there. (This used to say
# "unlike a GetDC paint", citing T233. T252 re-measured that: a GetDC paint IS
# visible to PrintWindow(PW_RENDERFULLCONTENT); what it is not is reproducible,
# which is the actual rule - win32-design-system.md 5b.) The thumbnails themselves are
# renderer output: the pane's own renderer thread captures its GL content into
# a DIB (Surface.heroSnap*) and the GUI thread blits it with GDI. So a changing
# carousel is direct evidence that the hidden panes are really rendering.
#
# WHAT T214 DROPPED HERE, AND WHAT BROUGHT IT BACK. The two
# `Get-PaneColorCount` probes that PrintWindow'd a GhozttyTerminal child and
# required >= 8 distinct colors ("hero pane renders content") were dropped
# rather than weakened: that probe reads the flat fill and would score green
# against a pane that renders nothing, exactly the trap the harness header
# warns about. T275 built the fifth route T214 named - the app handing out its
# OWN renderer's pixels through the debug-only `capture-pane` IPC action, which
# is the same readback these very thumbnails come from - so both probes are
# back in phase 1, asserted on the pane's real glass and on the HIDDEN pane
# specifically. The carousel signature stays: it is the same claim measured on
# the GDI side of the boundary, and two independent oracles for hero mode's
# central promise is not one too many.
#
# A positive control (ctrl+k, T55) runs first so an injection failure is
# distinguishable from a hero regression. Only touches ghoztty processes
# running from this repo's zig-out*.
#
# -NegativeControl flips the toggle-off claim to "the tree came back MUTATED",
# which MUST fail: that geometry is only restored intact after the whole phase-2
# chain (toggle on -> nav -> tile click -> ctrl+shift nav -> toggle off) ran,
# and it is also T61's no-tree-mutation oracle.
#
# WHERE THE SCREENSHOTS GO, AND WHAT THE COMMITTED ONE IS FOR (T1128). This script used to
# end by writing `artifacts\hero-mode-t59b.png` unconditionally - a TRACKED
# path - so every ordinary run left the working tree dirty. The go-loop reads a
# dirty tree at claim time as stranded work from a dead turn, so a routine
# acceptance run manufactured a false report for the next one, and 13 commits
# of that file are accidents rather than decisions.
#
# That artifact is DOCUMENTATION, not a reference: T59b.md and
# windows-parity-details.md cite it as the screenshot of the layout this script
# proves. It is not compared against, and it cannot be: since the migration to
# the background test desktop the hero pane's terminal glass comes back as a
# flat fill (the CAPTURE LIMIT above), so a pixel diff against a committed
# picture would be permanently red for the desktop rather than for the app.
# Deleting it instead would break two live citations.
#
# So: every run writes its shots to -ShotDir ($TEMP by default), and only
# -UpdateBaseline refreshes the committed copy. What replaces the missing
# comparison is a floor - Get-TestCaptureContent scores each shot, and a
# capture that has collapsed to near-uniform FAILS the run instead of being
# saved silently, which is the check the 133921 -> 41165 byte drop went past.
#
# -ExePath: test a different build. Release builds emit no debug log, so
# log-based assertions auto-skip (geometry is the verdict).
#
# -ShotDir: where the window shots this run takes are written (default $TEMP).
# -UpdateBaseline: ALSO refresh the committed screenshot in artifacts\. Nothing
# in git is written without it - see WHERE THE SCREENSHOTS GO above.
param([string]$ExePath, [switch]$NegativeControl, [switch]$Interactive,
      [string]$ShotDir, [switch]$UpdateBaseline)

# T351: the shared reset/kill helpers (Stop-RepoGhoztty). Dot-sourced HERE, ahead
# of any isolation setup, because it drops an inherited $GHOZTTY_IPC_SOCKET - a
# test never wants the caller pane's endpoint.
. (Join-Path $PSScriptRoot 'lib\CleanSlate.ps1')
. (Join-Path $PSScriptRoot 'lib\TestScore.ps1')   # T271/T1768: arms the run, so the stamp below is refused for a body that unwound or asserted nothing
$ErrorActionPreference = 'Stop'
$repo = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
$exe = Join-Path $repo 'zig-out\bin\ghoztty.exe'
if (-not (Test-Path $exe)) { $exe = 'D:\git\ghoztty\zig-out\bin\ghoztty.exe' }
if ($ExePath) { $exe = $ExePath }
# Always isolated, not just under -ExePath: the fixtures below are built with
# +split/+send-keys, and both ends inherit this (the CLI from this shell, the
# GUI through the harness's CreateProcessW).
$env:GHOZTTY_PIPE_SUFFIX = "-herotest$PID"
$errlog = Join-Path $env:TEMP 'ghoztty-hero-mode-stderr.log'
Remove-Item $errlog -ErrorAction SilentlyContinue
if (-not $ShotDir) { $ShotDir = $env:TEMP }
New-Item -ItemType Directory -Force $ShotDir | Out-Null

. (Join-Path $PSScriptRoot 'lib\TestDesktop.ps1')
. (Join-Path $PSScriptRoot 'lib\PaneCapture.ps1')

$script:pass = 0
$script:fail = 0
function Assert([bool]$cond, [string]$label) {
    if ($cond) { $script:pass++; Write-Host "PASS  $label" }
    else { $script:fail++; Write-Host "FAIL  $label" -ForegroundColor Red }
}

# The app's own reduced-motion gate (SPI_GETCLIENTAREAANIMATION): when the
# user disabled client-area animations, hero swaps are instant and the
# mid-slide oracle must be skipped. A user-profile setting, not a desktop
# one, so it reads the same here as in the app.
Add-Type @'
using System;
using System.Runtime.InteropServices;
public class HeroAnim {
    [DllImport("user32.dll")] static extern bool SystemParametersInfoW(uint action, uint p, out int v, uint winini);
    public static bool Enabled() {
        int v;
        if (!SystemParametersInfoW(0x1042, 0, out v, 0)) return true;
        return v != 0;
    }
}
'@

function Kill-RepoInstances {
    # T351: one shared, path-exact kill (lib\CleanSlate.ps1) instead of a private
    # copy - the filter this replaced also matched a detached instance running from
    # zig-out-release (T53b), and every copy answered "does the agent go too" alone.
    [void](Stop-RepoGhoztty -Exe $exe -AppOnly -SettleMs 500)
}

# ---- geometry helpers ------------------------------------------------------

# Every GhozttyTerminal child of $top, HIDDEN ONES INCLUDED, in the top
# window's CLIENT coordinates (what the T58 layout claims are written in) plus
# the SCREEN coordinates every posted mouse event needs. The harness returns
# screen rects, so the client origin is subtracted here rather than in each
# caller.
#
# Returned with a unary comma: PowerShell unrolls an array on return, so a
# one-element result would arrive as a scalar whose .Count is $null - and
# `$null -eq 1` is a quiet FAIL, not an error (it cost this migration its
# first run).
function Get-Panes([IntPtr]$top) {
    $c = Get-TestWindowRect -Window $top -Client
    return , @(Get-TestChildWindows -Window $top -Class 'GhozttyTerminal' | ForEach-Object {
        [pscustomobject]@{
            Hwnd = $_.Hwnd; Visible = $_.Visible
            Left = $_.Left - $c.Left; Top = $_.Top - $c.Top
            Right = $_.Right - $c.Left; Bottom = $_.Bottom - $c.Top
            Width = $_.Width; Height = $_.Height
        }
    })
}

function Get-ClientSize([IntPtr]$top) {
    $c = Get-TestWindowRect -Window $top -Client
    return @($c.Width, $c.Height)
}

# Client point of $top -> screen point, for the posted mouse events.
function To-Screen([IntPtr]$top, [int]$x, [int]$y) {
    $c = Get-TestWindowRect -Window $top -Client
    # Parenthesised on purpose: in a PowerShell array literal the comma binds
    # tighter than `+`, so @($a + $x, $b + $y) is $a + ($x, $b) + $y.
    return @(($c.Left + $x), ($c.Top + $y))
}

function Get-Visible($panes) { return , @($panes | Where-Object Visible) }

function Rects-Equal($a, $b) {
    if ($a.Count -ne $b.Count) { return $false }
    $am = @{}; $a | ForEach-Object { $am[$_.Hwnd] = "$($_.Left),$($_.Top),$($_.Right),$($_.Bottom),$($_.Visible)" }
    foreach ($p in $b) {
        if ($am[$p.Hwnd] -ne "$($p.Left),$($p.Top),$($p.Right),$($p.Bottom),$($p.Visible)") { return $false }
    }
    return $true
}
function Same-Rect($a, $b) {
    return ($a.Left -eq $b.Left) -and ($a.Top -eq $b.Top) -and
           ($a.Right -eq $b.Right) -and ($a.Bottom -eq $b.Bottom)
}

# Assert the T58 hero layout and return @{Hero=<pane>; Ok=<bool>}.
function Assert-HeroLayout($panes, $client, [string]$label) {
    $visible = Get-Visible $panes
    $hidden = @($panes | Where-Object { -not $_.Visible })
    $ok = ($visible.Count -eq 1)
    Assert $ok "$label - exactly one visible pane (got $($visible.Count))"
    if (-not $ok) { return @{ Hero = $null; Ok = $false } }
    $hero = $visible[0]
    # The ratio is of the pane GRID, not the client: the pane sidebar's rail
    # (Mac's 68 DIP) sits left of the grid, so the grid starts at
    # $script:GridLeft, measured from the pre-hero layout (T2013).
    $gridW = $client[0] - $script:GridLeft
    $geom = ($hero.Width -ge [int](0.6 * $gridW)) -and
            ($hero.Width -le [int](0.85 * $gridW)) -and
            (($hero.Height + $script:HeroHeaderPx) -ge [int](0.9 * $client[1])) -and
            ($hero.Left -le ($script:GridLeft + 2))
    Assert $geom "$label - hero fills ~75% width / full height on the left of the grid (w=$($hero.Width) of grid $gridW, h=$($hero.Height) of $($client[1]), left=$($hero.Left) grid-left=$($script:GridLeft))"
    $allHeroSized = $true
    foreach ($p in $hidden) { if (-not (Same-Rect $p $hero)) { $allHeroSized = $false } }
    Assert $allHeroSized "$label - all hidden leaves sized exactly like the hero rect (T58: no reflow on swap)"
    return @{ Hero = $hero; Ok = ($geom -and $allHeroSized) }
}

# ---- input helpers ---------------------------------------------------------

# A chord at a terminal surface, then time for the binding to land. Ghoztty
# defers SetFocus through a posted message (T48), so the settle is what makes
# the caller's sample post-binding.
function Send-HeroChord([IntPtr]$top, [IntPtr]$target, [string[]]$mods, [string]$key, [int]$settleMs = 700) {
    $ok = Send-TestKeys -Window $top -Target $target -Modifiers $mods -Key $key
    Start-Sleep -Milliseconds $settleMs
    return $ok
}

# The single visible pane's HWND (hero mode), or Zero.
function Get-HeroHwnd([IntPtr]$top) {
    $v = Get-Visible (Get-Panes $top)
    if ($v.Count -eq 1) { return [IntPtr]$v[0].Hwnd }
    return [IntPtr]::Zero
}

# ---- capture helpers -------------------------------------------------------

# Where hero_math.zig puts carousel tile `$index` while tile `$selected` is the
# centered one (tileLayout + stripTop + tileRect, mirrored), in CLIENT
# coordinates of the top window. Also returns the carousel's left side padding
# - the outer 6% of the column that no tile reaches - as a static-chrome strip.
# $hero is the hero pane's Get-Panes row; the column runs from one rim + the
# divider right of it to the glass margin.
function Get-HeroTileRect([IntPtr]$top, $hero, $client, [int]$selected, [int]$index) {
    $dpi = Get-TestWindowDpi -Window $top
    $rim = Get-HeroRimPx $dpi
    $margin = Get-HeroMarginPx $dpi
    $colLeft = $hero.Right + $rim + 8
    $hdr = Get-HeroHeaderPx $dpi
    $colTop = $hero.Top - $rim - $hdr
    $colW = $client[0] - $margin - $colLeft
    $colH = $client[1] - $margin - $colTop
    $ar = $hero.Width / [double]($hero.Height + $hdr)
    $tw = 0.88 * $colW; $th = $tw / $ar
    if ($th -gt 0.7 * $colH) { $th = 0.7 * $colH; $tw = $th * $ar; if ($tw -gt 0.88 * $colW) { $tw = 0.88 * $colW; $th = $tw / $ar } }
    $tw = [int][math]::Round($tw); $th = [int][math]::Round($th)
    $gap = [math]::Max([int][math]::Round(8.0 * $dpi / 96.0, [MidpointRounding]::AwayFromZero), 1)
    $top0 = $colTop + [math]::Truncate($colH / 2) - ($selected * ($th + $gap) + [math]::Truncate($th / 2))
    $x = $colLeft + [math]::Truncate(($colW - $tw) / 2)
    $y = $top0 + $index * ($th + $gap)
    return @{
        Tile = @{ Left = $x; Top = $y; Right = $x + $tw; Bottom = $y + $th }
        Pad  = @{ Left = $colLeft + 1; Top = $colTop + 40; Right = $x - 2; Bottom = $colTop + $colH - 40 }
    }
}

# Sampled pixel signatures of client-coordinate rects of the top window, all
# read off ONE synchronous capture so they describe the same frame. Each rect
# is inset by $insetPct of its size on every side, so the mirrored geometry's
# rounding and a tile's border / hover treatment never land in the sample.
# Returns one @{ Sig = <hash>; Colors = <distinct colors>; Sampled = <n> } per
# rect - a flat fill must never satisfy a pixel oracle (T216), so the caller
# scores Colors as its own assertion. Screen coordinates are resolved to the
# capture's own coordinates once, then the grid is read straight off the bitmap
# (a per-pixel Get-TestPixel over this many points is minutes, not seconds).
function Get-RectSignatures([IntPtr]$top, $rects, [double]$insetPct = 0.12, [int]$step = 4) {
    $shot = Get-TestChromePixels -Window $top
    try {
        $origin = To-Screen $top 0 0
        $dx = $origin[0] - $shot.Left; $dy = $origin[1] - $shot.Top
        $out = @()
        foreach ($r in $rects) {
            $ix = [int](($r.Right - $r.Left) * $insetPct); $iy = [int](($r.Bottom - $r.Top) * $insetPct)
            $x0 = [math]::Max(0, $r.Left + $ix + $dx); $x1 = [math]::Min($shot.Width - 1, $r.Right - $ix + $dx)
            $y0 = [math]::Max(0, $r.Top + $iy + $dy); $y1 = [math]::Min($shot.Height - 1, $r.Bottom - $iy + $dy)
            $sb = New-Object System.Text.StringBuilder
            $seen = @{}
            $n = 0
            for ($y = $y0; $y -lt $y1; $y += $step) {
                for ($x = $x0; $x -lt $x1; $x += $step) {
                    $c = $shot.Bitmap.GetPixel($x, $y).ToArgb()
                    [void]$sb.Append($c).Append(',')
                    $seen[$c] = 1
                    $n++
                }
            }
            $out += , @{ Sig = $sb.ToString().GetHashCode(); Colors = $seen.Count; Sampled = $n }
        }
        return , $out
    } finally { Close-TestWindowPixels $shot }
}

# split_geometry.bandPx / hero_math's grab band, mirrored in PowerShell (T250).
# [math]::Round is BANKER'S rounding in .NET while Zig's @round is
# half-away-from-zero, and 125% DPI lands exactly on 2 * 1.25 = 2.5 - so the
# naive form expects 2px where the product paints 3 and fails a healthy build
# at the scale most users run.
function Get-ExpectedMarkPx([int]$dpi) {
    [math]::Max([int][math]::Round(2.0 * $dpi / 96.0, [MidpointRounding]::AwayFromZero), 2)
}
function Get-ExpectedGrabPx([int]$dpi) {
    [math]::Max([int][math]::Round(6.0 * $dpi / 96.0, [MidpointRounding]::AwayFromZero), 2)
}
# How far the divider's GRAB zone reaches into the hero pane (T1422): the
# band's center minus `split_geometry.grabHalfPx` (4.5 DIP, floor 4), measured
# from the hero pane's right edge - the same zone a split divider has.
function Get-ExpectedGrabIntoHeroPx([int]$dpi) {
    $half = [math]::Max([int][math]::Round(4.5 * $dpi / 96.0, [MidpointRounding]::AwayFromZero), 4)
    $half - [math]::Floor((Get-ExpectedGrabPx $dpi) / 2)
}
# Glass panes, the default this run launches with (T2104): the hero is a
# card inside the elevated margin, and its child window sits one rim inside
# that card - so the divider starts a rim right of the child, and the
# carousel column stops at the margin rather than at the client edge.
function Get-HeroRimPx([int]$dpi) { [math]::Max([int][math]::Ceiling(0.5 * $dpi / 96.0), 1) }
# The hero pane wears its pane header (T4542, on by default): a 30 DIP band
# over the hero card, above the pane's child window.
function Get-HeroHeaderPx([int]$dpi) { [int][math]::Round(30.0 * $dpi / 96.0, [MidpointRounding]::AwayFromZero) }
function Get-HeroMarginPx([int]$dpi) {
    [math]::Max([int][math]::Round(10.0 * $dpi / 96.0, [MidpointRounding]::AwayFromZero), 1)
}
$WM_NCHITTEST = 0x0084
$WM_CANCELMODE = 0x001F
$HTTRANSPARENT = -1
$HTCLIENT = 1
# The pane's own WM_NCHITTEST answer at a SCREEN point (lparam is screen
# coordinates for this message).
function Get-PaneHitTest([IntPtr]$pane, [int]$x, [int]$y) {
    $lp = [IntPtr](($y -shl 16) -bor ($x -band 0xFFFF))
    return (Invoke-TestMessage -Window $pane -Message ([uint32]$WM_NCHITTEST) -WParam ([IntPtr]0) -LParam $lp)
}

# A horizontal line of "r,g,b" straight across the hero divider band, read off
# a PrintWindow capture of the TOP-LEVEL window - which is exactly where
# HeroCarousel.paint's output lands (see the header: no child HWNDs, painted
# into the parent DC inside BeginPaint/EndPaint). $hero is a client-coordinate
# pane rect; the strip spans a few px either side of the band so a mark that
# drifted off the band still shows up rather than being cropped out of the
# probe. Returns $null when the capture held no real content, so an empty
# capture reads as "this probe is meaningless" and never as "no divider".
# -Shot takes an ALREADY-CAPTURED frame (T786), which is how the hovered
# capture gets read with the same math: Get-TestHoverCapture returns the same
# { Bitmap, Width, Height, Left, Top } shape Get-TestWindowPixels does, so only
# the ownership of the bitmap differs - a caller-supplied shot is NOT disposed
# here, because the caller still wants to read Hit/Changed off it.
function Get-HeroDividerStrip([IntPtr]$top, $hero, [int]$grab, [int]$pad = 4, $Shot = $null) {
    $shot = if ($null -ne $Shot) { $Shot } else { Get-TestChromePixels -Window $top }
    if ($null -eq $shot) { return $null }
    try {
        if ((Get-TestDistinctColors -Shot $shot -Whole) -lt 8) { return $null }
        $midY = [int](($hero.Top + $hero.Bottom) / 2)
        $s = To-Screen $top ($hero.Right - $pad) $midY
        $x0 = [int]($s[0] - $shot.Left)
        $y = [int]($s[1] - $shot.Top)
        if ($y -lt 0 -or $y -ge $shot.Height) { return $null }
        $out = New-Object System.Collections.Generic.List[string]
        for ($i = 0; $i -lt ($grab + 2 * $pad); $i++) {
            $x = $x0 + $i
            if ($x -lt 0 -or $x -ge $shot.Width) { $out.Add('-1,-1,-1'); continue }
            $c = $shot.Bitmap.GetPixel($x, $y)
            $out.Add("$($c.R),$($c.G),$($c.B)")
        }
        return , $out.ToArray()
    } finally { if ($null -eq $Shot) { Close-TestWindowPixels $shot } }
}

function Pixel-Matches([string]$px, [int]$tr, [int]$tg, [int]$tb, [int]$tol = 12) {
    $c = $px -split ','
    ([math]::Abs([int]$c[0] - $tr) -le $tol) -and
    ([math]::Abs([int]$c[1] - $tg) -le $tol) -and
    ([math]::Abs([int]$c[2] - $tb) -le $tol)
}

# Longest run of consecutive pixels matching the target, and where it starts.
function Get-ColorRun([string[]]$strip, [int]$tr, [int]$tg, [int]$tb) {
    $best = 0; $bestAt = -1; $run = 0; $at = -1
    for ($i = 0; $i -lt $strip.Count; $i++) {
        if (Pixel-Matches $strip[$i] $tr $tg $tb) {
            if ($run -eq 0) { $at = $i }
            $run++
            if ($run -gt $best) { $best = $run; $bestAt = $at }
        } else { $run = 0 }
    }
    return @{ Length = $best; Start = $bestAt }
}

# Saves the shot and RETURNS what is in it, so the caller can assert a floor.
# A near-uniform capture is still written - a picture of the failure is the
# most useful thing to have when this goes red - but it is written where the
# run's own output goes, never over the committed screenshot.
function Save-WindowShot([IntPtr]$top, [string]$path) {
    $shot = Get-TestChromePixels -Window $top
    try {
        $shot.Bitmap.Save($path, [System.Drawing.Imaging.ImageFormat]::Png)
        return (Get-TestCaptureContent -Shot $shot -Whole)
    } finally { Close-TestWindowPixels $shot }
}

# THE FLOOR, in one place so the assertion and the baseline gate cannot drift
# apart. Re-derived on this box 2026-10-24 under the density-bounded grid
# (T1286): the carousel shot scores 727 distinct / 0.60 top share, the T59b
# shot 1038 / 0.11, the committed screenshot 151 / 0.57 (2026-09-02's
# count-bounded grid read 23 / 0.60 and 87 / 0.57). A dead capture is 1 / 1.0.
# The floor is set to separate those, not to police the known surface limit.
$script:shotFloorDistinct = 8
$script:shotFloorTopShare = 0.90
function Test-ShotHasContent($content) {
    return ($content.Distinct -ge $script:shotFloorDistinct -and
            $content.TopShare -le $script:shotFloorTopShare)
}

function Assert-ShotHasContent($content, [string]$label) {
    Assert (Test-ShotHasContent $content) `
        ("$label is a picture of a window ($($content.Distinct) distinct colors " +
         "of $($content.Sampled) sampled, top color $([math]::Round($content.TopShare * 100))%; " +
         "floor $script:shotFloorDistinct / $([math]::Round($script:shotFloorTopShare * 100))%)")
}

# ---------------------------------------------------------------------------

Kill-RepoInstances
Remove-Item (Get-GhozttySessionLayoutPath -Root $env:LOCALAPPDATA) -Force -ErrorAction SilentlyContinue

# Watch the user's desktop for the whole run: nothing we launch may ever take
# foreground there. That is the complaint the test desktop exists to fix.
Start-TestForegroundWatch
$td = New-TestDesktop -Interactive:$Interactive
$launched = @()

try {

# --- Setup: fresh debug instance with a 3-pane layout ------------------------
# session-persistence=false: a persisted session survives the force-kills this
# script brackets itself with, and the panes would re-attach LAST run's shells
# (T248).
# split-divider-color is set here for the T250 probe in phase 3: the hero
# divider must honor the SAME config key the split divider next to it does, and
# a distinctive orange is the only way to tell "honored the config" apart from
# "happened to paint a gray". It clears the 3:1 chrome floor against the
# darkened carousel band, so `dividerPaint` paints it verbatim.
# --macos-hero-carousel-ratio=0.25 pins the share every ratio below is written
# against: since T3131 (Mac 997b26535) the default carousel is a fixed 130 DIPs
# instead, which hero-carousel-ratio.ps1 measures; the ratio key still wins.
$app = Start-OnTestDesktop -Exe $exe -StdErr $errlog -Arguments @(
    '--config-default-files=false', '--session-persistence=false',
    '--split-divider-color=c86400', '--macos-hero-carousel-ratio=0.25')
$gpid = [int]$app.Pid
$launched += $gpid
Start-Sleep -Seconds 3
if ($app.Process -and $app.Process.HasExited) { Write-Host 'SETUP FAIL: GUI died at launch'; exit 1 }
$top = Wait-TestWindow -ProcessId $gpid -Class 'GhozttyWindow'
if ($top -eq [IntPtr]::Zero) { Write-Host 'SETUP FAIL: top window not found'; exit 1 }
# Control the window this script's conditions are ratios OF (T267). Most T58
# layout assertions are ratios of the client size and survive any placement;
# the ABSOLUTE ones underneath do not - the divider drag moves a fixed 150 px
# and then requires the hero to have narrowed by >= 100, and the carousel
# pixel signature samples from y = 40 to Height - 10. On a small or maximized
# window those change meaning.
Set-TestWindowSize -Window $top -Width 1400 -Height 900 | Out-Null
Start-Sleep -Milliseconds 500
Assert (-not (Test-TestDesktopLeak -ProcessId $gpid)) `
    'GUI is NOT enumerable on the interactive desktop'

# Two panes first: pane A (markers) + herob running a BUSY LOOP so its
# thumbnail keeps changing while the pane is hidden (snapshot oracle runs
# in this 2-pane phase - with only two tiles both are fully on-screen;
# with three, the busy tile can land below the window since the strip
# centers the SELECTED tile, Mac behavior). The 3rd pane is added later
# for the geometry/nav/click phase.
$listJson = & $exe +list --json | ConvertFrom-Json
$win = $listJson.data.windows[0].target
& $exe +send-keys --target=$win "echo HERO_PANE_A_MARKER" Enter | Out-Null
& $exe +split --direction=down --name=herob | Out-Null
Start-Sleep -Milliseconds 800
# Busy output that works in cmd AND PowerShell panes: one line per second.
& $exe +send-keys --target=herob "ping -t 127.0.0.1" Enter | Out-Null
Start-Sleep -Milliseconds 1200

$pair = Get-Panes $top
$client = Get-ClientSize $top
Assert ($pair.Count -eq 2) "setup: 2 panes exist (got $($pair.Count))"
$leaf0 = ($pair | Sort-Object Top, Left | Select-Object -First 1)
# Left edge of the pane grid (right of the pane sidebar's rail), from the
# normal layout before hero mode is on.
$script:GridLeft = [int](@($pair | ForEach-Object { $_.Left }) | Measure-Object -Minimum).Minimum
$script:HeroHeaderPx = Get-HeroHeaderPx (Get-TestWindowDpi -Window $top)
Assert ($script:GridLeft -lt [int](0.2 * $client[0])) "setup: pane grid starts near the left edge (grid-left=$($script:GridLeft))"
$leaf0Hwnd = [IntPtr]$leaf0.Hwnd

# --- Positive control: ctrl+k reaches binding dispatch (T55/T47-proven) ------
$haveLog = (Test-Path $errlog)
$r = Send-HeroChord $top $leaf0Hwnd @('ctrl') 'K' 400
if (-not $r) { Write-Host 'ABORT: control chord not sent'; exit 1 }
if ($haveLog) {
    if (-not (Select-String -Path $errlog -Pattern 'mailbox message=clear_screen' -Quiet)) {
        Write-Host 'ABORT: positive control failed (clear_screen never dispatched) - injection broken, not a hero verdict'
        exit 1
    }
    Write-Host 'OK    positive control: injection reaches bindings (clear_screen dispatched)'
} else {
    Write-Host 'OK    positive control degraded: no debug log (release build), chord delivery only'
}

# --- Phase 1 (2 panes): snapshot pipeline oracle ------------------------------
$r = Send-HeroChord $top $leaf0Hwnd @('ctrl', 'shift') 'Space' 900
Assert $r 'hero toggle chord delivered'
Assert (-not ($app.Process -and $app.Process.HasExited)) 'no crash after hero toggle'
if ($haveLog) {
    Assert ((Select-String -Path $errlog -Pattern 'toggle_hero_mode' -Quiet)) 'toggle_hero_mode binding dispatched (log)'
}
$hero1 = Get-Panes $top
$res1 = Assert-HeroLayout $hero1 $client 'hero on (2 panes)'
$big1 = $res1.Hero
if ($null -eq $big1) { Write-Host 'ABORT: no hero pane'; exit 1 }

if ($haveLog) {
    $snapDeadline = [DateTime]::Now.AddSeconds(5)
    $snapSeen = $false
    while (-not $snapSeen -and [DateTime]::Now -lt $snapDeadline) {
        $snapSeen = (Select-String -Path $errlog -Pattern 'hero snap committed' -Quiet)
        if (-not $snapSeen) { Start-Sleep -Milliseconds 300 }
    }
    Assert $snapSeen 'renderer committed hero snapshots (debug log)'
}
# The busy ping in HIDDEN pane "herob" adds a line every ~1s; with two
# tiles both are fully on-screen, so the hidden pane's OWN tile must change
# within a few refresh cycles (T2210). Scored on that tile's rect alone:
# the whole column also holds the hero's own tile, whose live snapshot a
# blinking cursor refreshes on its own schedule, so a column hash could
# change while the hidden pane's tile never did. The carousel's side padding
# - chrome with nothing live in it - is read from the SAME frames as the
# control: a change there means the frame moved, not that a tile refreshed.
# Tree order is [leaf 0, herob] and the hero seeded from leaf 0, so the
# centered tile is index 0 and herob's is index 1, one step below it.
$geo1 = Get-HeroTileRect $top $big1 $client 0 1
$hidRect = $geo1.Tile
Assert (($hidRect.Top -ge 0) -and ($hidRect.Bottom -le $client[1]) -and ($hidRect.Right -le $client[0])) `
    "hidden pane's carousel tile lies inside the window (tile=$($hidRect.Left),$($hidRect.Top)-$($hidRect.Right),$($hidRect.Bottom))"
$sig1 = Get-RectSignatures $top @($hidRect, $geo1.Pad)
Assert ($sig1[0].Colors -ge 4) "hidden pane's tile capture holds real content ($($sig1[0].Colors) distinct colors, floor 4)"
Assert ($sig1[1].Sampled -gt 0) "carousel side-padding control was sampled ($($sig1[1].Sampled) points)"
$sigChanged = $false
$padMoved = 0
$prev = $sig1
for ($t = 0; $t -lt 5 -and -not $sigChanged; $t++) {
    Start-Sleep -Milliseconds 1500
    $sig2 = Get-RectSignatures $top @($hidRect, $geo1.Pad)
    if ($prev[1].Sig -ne $sig2[1].Sig) { $padMoved++ }
    elseif ($prev[0].Sig -ne $sig2[0].Sig) { $sigChanged = $true }
    $prev = $sig2
}
Write-Host "INFO  hidden-tile refresh: changed=$sigChanged pad-control-moved=$padMoved"
Assert $sigChanged "the HIDDEN pane's own carousel tile visibly updates while a busy TUI runs in it, with the static side padding unchanged across the same frames (pad moved in $padMoved pairs)"

# --- Phase 1a (T3144): the carousel re-captures without re-allocating --------
# Hero mode re-captures every tile every 150 ms. Each capture used to free the
# pane's snapshot landing buffer once its pixels reached the tile's DIB, so the
# next one allocated it again, for as long as the carousel was up (negative
# control on this box: 13 allocations in the 2 s window below; 0 with the fix). The buffer is now kept while the capture repeats
# and given back when hero mode ends. Scored from the debug log: over a quiet
# 2 s window (no input, so the heartbeat captures at full cadence - the tile
# change just above proves it is capturing) the `snap buffer alloc` count may
# move by a size change or two, never by one per capture.
if ($haveLog) {
    $allocBefore = @(Select-String -Path $errlog -Pattern 'snap buffer alloc').Count
    Start-Sleep -Milliseconds 2000   # settle: a fixed measurement window - the count of allocations ACROSS it is the verdict, there is no condition to wait for
    $allocAfter = @(Select-String -Path $errlog -Pattern 'snap buffer alloc').Count
    $allocDelta = $allocAfter - $allocBefore
    Write-Host "INFO  snapshot landing buffer allocations over 2 s of carousel: $allocDelta (before=$allocBefore)"
    Assert ($allocBefore -ge 1) "the landing-buffer allocation oracle is wired: hero mode's first captures logged 'snap buffer alloc' ($allocBefore)"
    Assert ($allocDelta -le 2) "hero mode keeps each tile's landing buffer between its 150 ms captures (T3144): $allocDelta allocations in 2 s (the per-capture shape measured 13)"
}

# --- Phase 1b (T1423): interaction in the HERO pane pauses thumbnail capture --
# A capture is a synchronous GPU readback on the pane's own renderer thread
# (and, for a viewer, a full-page paint in the browser process), so one landing
# on the hero pane mid-gesture is a dropped frame. The pacing holds every
# capture while the user drives the window and takes a trailing one when it
# settles. What is scored is the COUNT of captures asked for, from the
# window's own counters in the debug log, not a picture: `requests=` on the
# paused line and on the resumed line must match (nothing was asked for during
# the gesture), the resumed line must report declined heartbeats, and a later
# pause must show the counter moved again (captures resumed while quiet).
# The gesture is a wheel posted to the HERO PANE's own window - the event the
# carousel never sees, which is the Mac bug's exact shape - so a tap that only
# watched the carousel would leave this red.
if ($haveLog) {
    function Get-HeroPacingLines {
        return @(Select-String -Path $errlog -Pattern 'hero snap (paused \(interaction\)|resumed declined=\d+) requests=\d+' |
            ForEach-Object { $_.Line })
    }
    function Invoke-HeroGesture([int]$count) {
        $hx = [int]($big1.Left + 40); $hy = [int]($big1.Top + 40)
        for ($g = 0; $g -lt $count; $g++) {
            $d = if ($g % 2 -eq 0) { 120 } else { -120 }
            [void](Send-TestMouse -Window $top -Target ([IntPtr]$big1.Hwnd) -X $hx -Y $hy -Action wheel -Delta $d)
            Start-Sleep -Milliseconds 90
        }
    }
    $mark = @(Get-HeroPacingLines).Count
    Invoke-HeroGesture 16
    Start-Sleep -Milliseconds 900
    $new = @(Get-HeroPacingLines | Select-Object -Skip $mark)
    $pausedLine = @($new | Where-Object { $_ -match 'paused' }) | Select-Object -First 1
    $resumedLine = @($new | Where-Object { $_ -match 'resumed' }) | Select-Object -Last 1
    Assert ($null -ne $pausedLine) 'pacing: a wheel in the hero pane paused thumbnail capture (log)'
    Assert ($null -ne $resumedLine) 'pacing: capture resumed once the gesture settled (log)'
    if ($pausedLine -and $resumedLine) {
        $reqPaused = [int]([regex]::Match($pausedLine, 'requests=(\d+)').Groups[1].Value)
        $reqResumed = [int]([regex]::Match($resumedLine, 'requests=(\d+)').Groups[1].Value)
        $declined = [int]([regex]::Match($resumedLine, 'declined=(\d+)').Groups[1].Value)
        Assert ($reqResumed -eq $reqPaused) `
            "pacing: no capture was asked for during the gesture (requests $reqPaused -> $reqResumed)"
        Assert ($declined -ge 5) `
            "pacing: the heartbeat kept ticking through the gesture and declined ($declined ticks, floor 5)"
        # Quiet for well over the terminal cadence, then a second gesture: its
        # paused line proves captures were asked for in between.
        Start-Sleep -Milliseconds 1500
        $mark2 = @(Get-HeroPacingLines).Count
        Invoke-HeroGesture 4
        Start-Sleep -Milliseconds 700
        $paused2 = @(Get-HeroPacingLines | Select-Object -Skip $mark2 | Where-Object { $_ -match 'paused' }) |
            Select-Object -First 1
        $reqPaused2 = if ($paused2) { [int]([regex]::Match($paused2, 'requests=(\d+)').Groups[1].Value) } else { -1 }
        Assert ($reqPaused2 -gt $reqResumed) `
            "pacing: captures resumed while quiet (requests $reqResumed -> $reqPaused2 before the next gesture)"
    }
} else {
    Write-Host 'SKIP  pacing (T1423): release build, no debug log to count captures from'
    $script:skipped++
}
Assert-ShotHasContent (Save-WindowShot $top (Join-Path $ShotDir 'ghoztty-hero-snap.png')) `
    'the phase-1 carousel shot'

# The two `Get-PaneColorCount` probes T214 dropped, RESTORED (T275) - now
# against the pane's own pixels rather than a PrintWindow flat fill. The claim
# is the one hero mode is built on: a pane keeps rendering while it is HIDDEN,
# which is why its carousel thumbnail is worth looking at.
$heroShot = Get-TestPaneCapture -Target $win
Assert ($null -ne $heroShot -and (Get-TestPaneColorCount -Shot $heroShot) -ge 8) `
    "hero pane renders content ($(if ($heroShot) { "$(Get-TestPaneColorCount -Shot $heroShot) distinct colors" } else { Get-LastPaneCaptureError }))"
if ($heroShot) { Close-TestPaneCapture $heroShot }

$hiddenShot = Get-TestPaneCapture -Target 'herob'
Assert ($null -ne $hiddenShot -and (Get-TestPaneColorCount -Shot $hiddenShot) -ge 8) `
    "HIDDEN pane renders content ($(if ($hiddenShot) { "$(Get-TestPaneColorCount -Shot $hiddenShot) distinct colors" } else { Get-LastPaneCaptureError }))"
if ($hiddenShot) { Close-TestPaneCapture $hiddenShot }

# Toggle off and add the third pane for the geometry/nav/click phase.
$r = Send-HeroChord $top ([IntPtr]$big1.Hwnd) @('ctrl', 'shift') 'Space'
Assert $r 'phase-1 un-toggle delivered'
& $exe +split --direction=down --name=heroc | Out-Null
Start-Sleep -Milliseconds 800
& $exe +send-keys --target=heroc "echo HERO_PANE_C_MARKER" Enter | Out-Null
Start-Sleep -Milliseconds 800

$tree = Get-Panes $top
Assert ($tree.Count -eq 3) "setup: 3 panes exist (got $($tree.Count))"
Assert ((Get-Visible $tree).Count -eq 3) 'setup: all 3 panes visible in tree layout'
if ($tree.Count -ne 3) { Write-Host 'ABORT: 3-pane fixture not built'; exit 1 }

# --- Phase 2 (3 panes): layout, nav, click, restore ---------------------------
# Focus + toggle from leaf 0 again (the previous hero).
$r = Send-HeroChord $top $leaf0Hwnd @('ctrl', 'shift') 'Space' 900
Assert $r 'hero re-toggle chord delivered'
$hero = Get-Panes $top
Assert ($hero.Count -eq 3) "hero: still 3 panes (got $($hero.Count))"
$res = Assert-HeroLayout $hero $client 'hero on (3 panes)'
$big = $res.Hero
if ($null -eq $big) { Write-Host 'ABORT: no hero pane'; exit 1 }
Assert ($big.Hwnd -eq $leaf0.Hwnd) 'hero seeds from the focused pane (leaf 0 is the hero)'
$ratio = ($client[0] - $big.Right) / [double]($client[0] - $script:GridLeft)
Assert ([Math]::Abs($ratio - 0.25) -lt 0.06) ("carousel column is ~25% of the pane grid's width (got {0:P1})" -f $ratio)

# The carousel column owns no child HWNDs - it is owner-painted (T58). Every
# leaf sits in the hero rect, so nothing may extend into the column.
$inColumn = @($hero | Where-Object { $_.Right -gt ($big.Right + 4) })
Assert ($inColumn.Count -eq 0) "carousel column contains no child HWNDs (got $($inColumn.Count))"

# --- Navigate: ctrl+alt+down/up moves the hero selection ---------------------
# The carousel strip is ordered by TREE ITERATION ORDER, and prev/next
# clamp at the ends (Mac parity) - the focused pane is NOT necessarily
# first in that order, so pressing "down" from the last tile is a correct
# no-op (this burned a session on 2026-07-16: heroSelect logged
# `req=3 clamped=2 cur=2`). Try down first, then up.
foreach ($k in 'Down', 'Up') {
    $r = Send-HeroChord $top ([IntPtr]$big.Hwnd) @('ctrl', 'alt') $k
    if ($k -eq 'Down') { Assert $r 'hero nav chord delivered' }
    $cand = Get-Visible (Get-Panes $top)
    if ($cand.Count -eq 1 -and $cand[0].Hwnd -ne $big.Hwnd) { break }
}
$hero2 = Get-Panes $top
$res2 = Assert-HeroLayout $hero2 $client 'hero nav'
$big2 = $res2.Hero
Assert (($null -ne $big2) -and ($big2.Hwnd -ne $big.Hwnd)) 'ctrl+alt+down/up moved the hero (visible pane changed)'

# --- Click a carousel tile selects it (mouse-up inside the tile) -------------
# Tile geometry mirror of hero_math.zig: carousel column right of the
# divider; thumb w = 88% of column, h = w/AR capped at 70% of column
# height; selected tile centered. Clicking one tile-step ABOVE the center
# selects the previous leaf.
if ($null -ne $big2) {
    $dpiC = Get-TestWindowDpi -Window $top
    $rimC = Get-HeroRimPx $dpiC
    $marginC = Get-HeroMarginPx $dpiC
    $carouselLeft = $big2.Right + $rimC + 8
    $carouselW = $client[0] - $marginC - $carouselLeft
    $carouselH = $client[1] - $marginC - ($big2.Top - $rimC)
    $ar = $big2.Width / [double]$big2.Height
    $thumbW = [int](0.88 * $carouselW)
    $thumbH = [int]($thumbW / $ar)
    if ($thumbH -gt [int](0.7 * $carouselH)) { $thumbH = [int](0.7 * $carouselH) }
    $cx = $carouselLeft + [int]($carouselW / 2)
    $cy = ($big2.Top - $rimC) + [int]($carouselH / 2) - ($thumbH + 8)
    $s = To-Screen $top $cx $cy
    # Posted at the TOP-LEVEL window: the carousel has no child HWND of its
    # own, so that is the window a real click there would be routed to.
    [void](Send-TestMouse -Window $top -Target $top -X $s[0] -Y $s[1])
    Start-Sleep -Milliseconds 700
    $vis3 = Get-Visible (Get-Panes $top)
    Assert (($vis3.Count -eq 1) -and ($vis3[0].Hwnd -ne $big2.Hwnd)) 'clicking a carousel tile swaps it into the hero'
}

# --- Navigate: ctrl+shift+down/up ALSO moves the selection (T61) --------------
# ctrl+shift+arrows is bound to swap_split; in hero mode that used to
# spatially SWAP panes in the hidden tree (user report 2026-07-16: the
# selection chased the swapped pane to a surprise tile, and toggle-off
# restored a mutated layout). Hero now intercepts it as prev/next
# navigation. The toggle-off "geometry restored exactly" assertion below
# doubles as the no-tree-mutation oracle: Rects-Equal is per-HWND, so a
# real swap surviving these chords would fail it.
$visCS = Get-Visible (Get-Panes $top)
if ($visCS.Count -eq 1) {
    $bigCS = $visCS[0]
    $movedCS = $false
    foreach ($k in 'Down', 'Up') {
        $r = Send-HeroChord $top ([IntPtr]$bigCS.Hwnd) @('ctrl', 'shift') $k
        if ($k -eq 'Down') { Assert $r 'ctrl+shift nav chord delivered' }
        $cand = Get-Visible (Get-Panes $top)
        if ($cand.Count -eq 1 -and $cand[0].Hwnd -ne $bigCS.Hwnd) { $movedCS = $true; break }
    }
    Assert $movedCS 'ctrl+shift+down/up moves the hero selection (swap_split intercepted, T61)'
} else {
    Assert $false "ctrl+shift nav precondition: exactly one visible pane (got $($visCS.Count))"
}

# --- Toggle hero mode off: exact tree geometry restored -----------------------
$curHero = Get-HeroHwnd $top
if ($curHero -eq [IntPtr]::Zero) { $curHero = $leaf0Hwnd }
$relBase = @(Get-Content -Path $errlog -ErrorAction SilentlyContinue).Count
$r = Send-HeroChord $top $curHero @('ctrl', 'shift') 'Space'
Assert $r 'hero un-toggle chord delivered'
Assert (-not ($app.Process -and $app.Process.HasExited)) 'no crash after hero un-toggle'
$after = Get-Panes $top
Assert ((Get-Visible $after).Count -eq 3) 'all 3 panes visible again after toggle-off'
$restored = Rects-Equal $tree $after
if ($NegativeControl) {
    Write-Host 'NEGATIVE CONTROL: the toggle-off is expected to return a MUTATED tree - this run MUST fail'
    Assert (-not $restored) 'tree geometry restored exactly after toggle-off'
} else {
    Assert $restored 'tree geometry restored exactly after toggle-off'
}
# T3001: the carousel's thumbnails are given back when hero mode ends, rather
# than held by every pane until it closes.
if ($haveLog) {
    Start-Sleep -Milliseconds 300
    $relLines = @(Get-Content -Path $errlog -ErrorAction SilentlyContinue | Select-Object -Skip $relBase |
            Where-Object { $_ -match 'pane snapshot released hwnd=\S+ buffer=\d+ dib=(\d+)' -and [int64]$Matches[1] -gt 0 })
    Assert ($relLines.Count -ge 1) "hero off: the carousel thumbnails are given back ($($relLines.Count) panes released theirs)"
}

# --- Palette path: ctrl+shift+p, type "hero", Enter toggles hero mode --------
# The old script wrapped this in a SKIP branch for a lost foreground grab;
# posted input cannot abort, so the section always runs now (T218 batch 1).
$treeNow = Get-Panes $top
$r = Send-HeroChord $top $leaf0Hwnd @('ctrl', 'shift') 'P' 400
Assert $r 'palette chord delivered'
$popup = [IntPtr]::Zero
for ($t = 0; $t -lt 50 -and $popup -eq [IntPtr]::Zero; $t++) {
    Start-Sleep -Milliseconds 100
    $popup = Get-TestWindow -ProcessId $gpid -Class 'GhozttyCommandPalette'
}
Assert ($popup -ne [IntPtr]::Zero) 'palette popup opened via ctrl+shift+p'
if ($popup -ne [IntPtr]::Zero) {
    $palEdit = Find-TestWindowEx -Parent $popup -Class 'EDIT'
    Assert ($palEdit -ne [IntPtr]::Zero) 'palette search edit found'
    if ($palEdit -ne [IntPtr]::Zero) {
        # A standard EDIT needs WM_CHAR, which nothing generates for a posted
        # key - Send-TestControlText is the harness path for that.
        [void](Send-TestControlText -Control $palEdit -Text 'hero')
        Start-Sleep -Milliseconds 250
        [void](Send-TestControlKey -Control $palEdit -Key Enter)
        Start-Sleep -Milliseconds 900
        Assert (-not ($app.Process -and $app.Process.HasExited)) 'no crash after palette hero toggle'
        $heroP = Get-Panes $top
        $resP = Assert-HeroLayout $heroP $client 'palette hero'
        # Restore via the keybind for symmetric teardown.
        if ($null -ne $resP.Hero) {
            [void](Send-HeroChord $top ([IntPtr]$resP.Hero.Hwnd) @('ctrl', 'shift') 'Space')
            $afterP = Get-Panes $top
            Assert (Rects-Equal $treeNow $afterP) 'tree geometry restored after palette round-trip'
        }
    }
}

# --- Phase 3 (T59b): interactions & motion ------------------------------------
# Wheel scroll, divider drag + double-click reset, hover chrome, and the
# selection slide (mid-slide every hero HWND is hidden while the region
# owner-paints sliding snapshots). Posted mouse messages are deterministic:
# the WndProc branches only read message coords.
$r = Send-HeroChord $top $leaf0Hwnd @('ctrl', 'shift') 'Space' 1300
Assert $r 'phase-3 hero toggle delivered'
$hero4 = Get-Panes $top
$res4 = Assert-HeroLayout $hero4 $client 'phase-3 hero on'
$big4 = $res4.Hero

if ($null -ne $big4) {
    # Shared tile geometry (mirror of hero_math.zig, as in the click test).
    $dpiC = Get-TestWindowDpi -Window $top
    $rimC = Get-HeroRimPx $dpiC
    $marginC = Get-HeroMarginPx $dpiC
    $carouselLeft = $big4.Right + $rimC + 8
    $carouselW = $client[0] - $marginC - $carouselLeft
    $carouselH = $client[1] - $marginC - ($big4.Top - $rimC)
    $ar = $big4.Width / [double]$big4.Height
    $thumbW = [int](0.88 * $carouselW)
    $thumbH = [int]($thumbW / $ar)
    if ($thumbH -gt [int](0.7 * $carouselH)) { $thumbH = [int](0.7 * $carouselH) }
    $ccx = $carouselLeft + [int]($carouselW / 2)
    $ccy = ($big4.Top - $rimC) + [int]($carouselH / 2)
    $ccs = To-Screen $top $ccx $ccy

    # (a) Animated click-swap: poll for the mid-slide state (0 visible
    # panes) right after the selecting mouse-up. Selection is clamped at
    # the strip ends, so try one tile below center, then one above.
    if ([HeroAnim]::Enabled()) {
        $midSlideSeen = $false
        $swapped = $false
        foreach ($step in 1, -1) {
            $cy = $ccy + $step * ($thumbH + 8)
            $s = To-Screen $top $ccx $cy
            [void](Send-TestMouse -Window $top -Target $top -X $s[0] -Y $s[1] -HoldMs 10)
            for ($t = 0; $t -lt 12; $t++) {
                Start-Sleep -Milliseconds 30
                $mid = Get-Visible (Get-Panes $top)
                if ($mid.Count -eq 0) { $midSlideSeen = $true }
            }
            Start-Sleep -Milliseconds 500
            $now = Get-Visible (Get-Panes $top)
            if ($now.Count -eq 1 -and $now[0].Hwnd -ne $big4.Hwnd) { $swapped = $true; break }
        }
        Assert $midSlideSeen 'selection slide: mid-slide state seen (all hero HWNDs hidden, region owner-painted)'
        Assert $swapped 'selection slide: click-swap completed (new hero visible after the slide)'
    } else {
        Write-Host 'SKIP  slide oracle: OS client-area animations disabled (reduced motion)'
        $script:skipped++
    }

    # (b) Hover chrome. TWO claims, and they are different questions: the
    # debug line says the STATE changed (which is all a background desktop
    # could ever observe before T282), and the hovered capture says the state
    # reached the PAINT.
    [void](Send-TestMouse -Window $top -Target $top -X $ccs[0] -Y $ccs[1] -Action move)
    Start-Sleep -Milliseconds 250
    if ($haveLog) {
        Assert ((Select-String -Path $errlog -Pattern 'hero hover tile=' -Quiet)) 'hover: carousel tile hover tracked (log)'
    }

    # The painted half (T786). `Get-TestHoverCapture` has the app hit-test,
    # SEND the move, repaint and PrintWindow on one GUI-thread stack, so the
    # WM_MOUSELEAVE that TrackMouseEvent makes the OS post - the real cursor is
    # not here - cannot be drained between the move and the paint.
    #
    # Probed at a NEIGHBOUR of the centered tile, never at the centered one:
    # `paintTile` keys the hover treatment (snapshot alpha 153 instead of 89, a
    # softer-accent border instead of the band boundary) on `hovered and not
    # selected`, and the selected tile is the one `stripTop` centers. Hovering
    # it is supposed to paint nothing, so it is the wrong probe for "does hover
    # paint" and would read as a broken build.
    #
    # WHICH neighbour exists depends on where (a)'s click-swap left the
    # selection, so both are probed and the claim is that a neighbouring tile
    # lights - with the carousel's own side padding as the dead-space control.
    # That control is the point: a capture that silently came back un-hovered
    # (T845) looks exactly like a tile that never lit, and `Changed` is the
    # app's own before/after answer rather than a difference inferred from two
    # separately-taken frames.
    #
    # And `Changed` is the ONLY honest oracle here, which is why this arm reads
    # no pixels. The two frames it compares are taken microseconds apart on one
    # GUI-thread stack with no pump between them, so nothing else in the window
    # can move; a tile's own thumbnail cannot, either. Comparing two
    # SEPARATELY-taken captures would not have that property - these tiles are
    # live pane snapshots and a blinking cursor refreshes them on its own
    # schedule, so "these pixels differ" would be true of a build whose hover
    # paints nothing, and "these pixels match" true of one whose hover works.
    # The divider strip below can be read as pixels for the opposite reason: it
    # is chrome with a known rest color, so the claim is what the mark IS, not
    # that it differs from another frame.
    if (-not (Test-HoverCaptureAvailable)) {
        Write-Host 'SKIP  tile hover paint: this build has no capture-hover seam (ReleaseFast)'
        $script:skipped++
    } else {
        # x inside the carousel column but left of every tile: tiles are 88% of
        # the column, centered, so the outer 6% is band and nothing hit-tests
        # there.
        $deadS = To-Screen $top ($carouselLeft + 3) $ccy
        $deadShot = Get-TestHoverCapture -Hwnd $top -Composed:(-not (Test-TestCompChromeOptedOut)) -X $deadS[0] -Y $deadS[1]
        $lit = @()
        foreach ($step in 1, -1) {
            $ns = To-Screen $top $ccx ($ccy + $step * ($thumbH + 8))
            $nShot = Get-TestHoverCapture -Hwnd $top -Composed:(-not (Test-TestCompChromeOptedOut)) -X $ns[0] -Y $ns[1]
            if ($null -ne $nShot) {
                if ($nShot.Changed) { $lit += $step }
                Close-TestHoverCapture $nShot
            }
        }
        Write-Host ("INFO  tile hover: neighbours that lit = $(if($lit.Count){$lit -join ','}else{'none'}); " +
                    "deadspace changed=$(if($deadShot){$deadShot.Changed}) at $(Format-TestHoverChangedRect $deadShot)")
        Assert ($lit.Count -gt 0) `
            "hover: a neighbouring carousel tile PAINTS its hover treatment (lit: $(if($lit.Count){$lit -join ','}else{'none'}); $(Get-LastHoverCaptureError))"
        Assert ($null -ne $deadShot -and -not $deadShot.Changed) `
            "...and the carousel's side padding paints nothing, so that change is a tile's (changed=$(if($deadShot){$deadShot.Changed}))"
        Close-TestHoverCapture $deadShot
    }

    # (c) Wheel over the carousel is consumed by the strip (3 tiles fit ->
    # scroll clamps to 0 but the path logs). The harness packs WM_MOUSEWHEEL's
    # lparam in SCREEN coordinates, which is what that message carries.
    [void](Send-TestMouse -Window $top -Target $top -X $ccs[0] -Y $ccs[1] -Action wheel -Delta -120)
    Start-Sleep -Milliseconds 250
    if ($haveLog) {
        Assert ((Select-String -Path $errlog -Pattern 'hero wheel scroll=' -Quiet)) 'wheel: carousel consumed the wheel (log)'
    }

    # (d) With 5 tiles the strip always overflows -> wheel scroll is
    # nonzero. Splitting while hero is active must keep the hero layout.
    & $exe +split --direction=down --name=herod | Out-Null
    Start-Sleep -Milliseconds 500
    & $exe +split --direction=down --name=heroe | Out-Null
    Start-Sleep -Milliseconds 800
    $five = Get-Panes $top
    Assert ($five.Count -eq 5) "phase-3 setup: 5 panes exist (got $($five.Count))"
    $res5 = Assert-HeroLayout $five $client 'hero layout holds after splits while active'
    $big5 = $res5.Hero
    if ($null -ne $big5 -and $haveLog) {
        [void](Send-TestMouse -Window $top -Target $top -X $ccs[0] -Y $ccs[1] -Action wheel -Delta -120)
        Start-Sleep -Milliseconds 250
        $scrollLines = @(Select-String -Path $errlog -Pattern 'hero wheel scroll=(-?\d+)')
        $lastScroll = if ($scrollLines.Count -gt 0) { [int]$scrollLines[-1].Matches[0].Groups[1].Value } else { 0 }
        Assert ($lastScroll -ne 0) "wheel: overflowing strip scrolled (offset $lastScroll)"
    }

    # (e0) The divider MARK itself (T250), read off a PrintWindow capture:
    #   * it is `split_geometry.bandPx` wide - the same 2 DIP the split divider
    #     next to it is. It used to compute its own 1 DIP, which rounds to a
    #     single physical pixel at 100% and 125%, so one window showed two
    #     dividers of two widths.
    #   * it is the user's `split-divider-color` (the orange this run launched
    #     with), not a color derived from the band. A themed divider was themed
    #     on one side of the window and not the other.
    #   * it CHANGES under the pointer, so the grab affordance still reads.
    # Runs before (e), which moves the divider.
    if ($null -ne $big5) {
        $dpi = Get-TestWindowDpi -Window $top
        $markPx = Get-ExpectedMarkPx $dpi
        $grabPx = Get-ExpectedGrabPx $dpi
        $midY0 = [int](($big5.Top + $big5.Bottom) / 2)

        # Pointer parked well inside the hero pane: divider at REST.
        $sAway = To-Screen $top ([int]($big5.Left + $big5.Width / 2)) $midY0
        [void](Send-TestMouse -Window $top -Target $top -X $sAway[0] -Y $sAway[1] -Action move)
        Start-Sleep -Milliseconds 250
        $rest = Get-HeroDividerStrip $top $big5 $grabPx
        Assert ($null -ne $rest) 'divider mark: capture held real content'
        if ($null -ne $rest) {
            $run = Get-ColorRun $rest 200 100 0
            Assert ($run.Length -gt 0) `
                "divider mark: painted with split-divider-color c86400 (strip: $($rest -join ' '))"
            Assert ($run.Length -eq $markPx) `
                "divider mark: ${markPx}px wide at ${dpi} dpi (got $($run.Length))"

            # HOT: the same strip while the band is under the pointer. Hero
            # mode paints the accent here (Mac parity, HeroModeView.swift:117)
            # while hovered OR dragged, and both are asserted below.
            #
            # The HOVER used to be unprobeable and the drag stood in for it: a
            # posted WM_MOUSEMOVE cannot hold a hover on the background test
            # desktop - TrackMouseEvent watches the real cursor, so
            # WM_MOUSELEAVE wipes the state within a frame (T233's lesson) and
            # WM_PAINT, the queue's lowest-priority message, is drained after
            # it - while a posted button-down holds. So the script asserted the
            # drag and inferred the hover from "the two states paint
            # identically", which is a claim about the source, not a
            # measurement: `hero_divider_hover` could stop reaching the paint
            # entirely and `hero_divider_drag` would keep this green.
            #
            # T282's `Get-TestHoverCapture` closes that: the app hit-tests,
            # SENDS the move, repaints and captures on ONE GUI-thread stack the
            # message loop is never reached in the middle of, so the leave
            # cannot interleave (T786 migrated this site).
            $sOn = To-Screen $top ([int]($big5.Right + $grabPx / 2)) $midY0
            [void](Send-TestMouse -Window $top -Target $top -X $sOn[0] -Y $sOn[1] -Action move)
            Start-Sleep -Milliseconds 150
            if ($haveLog) {
                $hv = @(Select-String -Path $errlog -Pattern 'hero divider hover=true')
                Assert ($hv.Count -gt 0) 'divider hover: the pointer lit the divider (log)'
            }
            if (-not (Test-HoverCaptureAvailable)) {
                Write-Host 'SKIP  divider hover paint: this build has no capture-hover seam (ReleaseFast)'
                $script:skipped++
            } else {
                $hovShot = Get-TestHoverCapture -Hwnd $top -Composed:(-not (Test-TestCompChromeOptedOut)) -X $sOn[0] -Y $sOn[1]
                # Dead-space control: the middle of the hero pane, which lights
                # nothing. T845's failure - a capture that came back
                # un-hovered - is indistinguishable from a divider that never
                # lit, so the app's own before/after answer is asserted on both
                # sides instead of being inferred from two pixel readings.
                $coldShot = Get-TestHoverCapture -Hwnd $top -Composed:(-not (Test-TestCompChromeOptedOut)) -X $sAway[0] -Y $sAway[1]
                $hovStrip = Get-HeroDividerStrip $top $big5 $grabPx -Shot $hovShot
                Write-Host ("INFO  divider hover: changed=$(if($hovShot){$hovShot.Changed})/$(if($coldShot){$coldShot.Changed}) " +
                            "strip=$(if($hovStrip){$hovStrip -join ' '})")
                Assert ($null -ne $hovShot -and $hovShot.Changed) `
                    "T845: hovering the divider paints a DIFFERENT frame from the un-hovered one (changed=$(if($hovShot){$hovShot.Changed}); $(Get-LastHoverCaptureError))"
                Assert ($null -ne $coldShot -and -not $coldShot.Changed) `
                    "...and hovering the middle of the hero pane paints nothing, so that change is the divider's (changed=$(if($coldShot){$coldShot.Changed}) at $(Format-TestHoverChangedRect $coldShot))"
                if ($null -eq $hovStrip) {
                    Assert $false 'divider hovered: capture held real content'
                } else {
                    $stillRestH = $false
                    for ($i = $run.Start; $i -lt ($run.Start + $run.Length); $i++) {
                        if (Pixel-Matches $hovStrip[$i] 200 100 0) { $stillRestH = $true }
                    }
                    Assert (-not $stillRestH) `
                        "divider hovered: the mark left split-divider-color for the accent (hover strip: $($hovStrip -join ' '))"
                }
                Close-TestHoverCapture $hovShot
                Close-TestHoverCapture $coldShot
            }
            [void](Send-TestMouse -Window $top -Target $top -X $sOn[0] -Y $sOn[1] -Action down)
            Start-Sleep -Milliseconds 300
            $hot = Get-HeroDividerStrip $top $big5 $grabPx
            [void](Send-TestMouse -Window $top -Target $top -X $sOn[0] -Y $sOn[1] -Action up)
            Start-Sleep -Milliseconds 300
            if ($null -eq $hot) {
                Assert $false 'divider grabbed: capture held real content'
            } else {
                $stillRest = $false
                for ($i = $run.Start; $i -lt ($run.Start + $run.Length); $i++) {
                    if (Pixel-Matches $hot[$i] 200 100 0) { $stillRest = $true }
                }
                Assert (-not $stillRest) `
                    "divider grabbed: the mark changed color (hot strip: $($hot -join ' '))"
            }
            # Back to rest, so (e)'s drag starts from the state it expects.
            [void](Send-TestMouse -Window $top -Target $top -X $sAway[0] -Y $sAway[1] -Action move)
            Start-Sleep -Milliseconds 150
        }
    }

    # (d2) The divider's GRAB zone is wider than its band (T1422, Mac
    # 83e6359be): it reaches into the hero pane, and the hero pane answers
    # HTTRANSPARENT there so the press reaches the window that owns the drag.
    # Just past the zone, and deep inside, the pane keeps its own clicks.
    if ($null -ne $big5) {
        $dpiG = Get-TestWindowDpi -Window $top
        # Measured from the card's edge; the child starts a rim inside it.
        $into = (Get-ExpectedGrabIntoHeroPx $dpiG) - (Get-HeroRimPx $dpiG)
        $midYG = [int](($big5.Top + $big5.Bottom) / 2)
        Assert ($into -ge 1) "grab zone: reaches ${into}px into the hero pane at ${dpiG} dpi"
        $sIn = To-Screen $top ($big5.Right - $into) $midYG
        $sOut = To-Screen $top ($big5.Right - $into - 1) $midYG
        $sDeep = To-Screen $top ([int]($big5.Left + $big5.Width / 2)) $midYG
        $heroH = [IntPtr]$big5.Hwnd
        Assert ((Get-PaneHitTest $heroH $sIn[0] $sIn[1]) -eq $HTTRANSPARENT) `
            'T1422: the hero pane falls through (HTTRANSPARENT) inside the divider grab zone'
        Assert ((Get-PaneHitTest $heroH $sOut[0] $sOut[1]) -eq $HTCLIENT) `
            'T1422: one pixel past the grab zone the hero pane keeps its click (HTCLIENT)'
        Assert ((Get-PaneHitTest $heroH $sDeep[0] $sDeep[1]) -eq $HTCLIENT) `
            'T1422: the middle of the hero pane keeps its click (HTCLIENT)'
    }

    # (e) Divider drag: press in the divider GRAB zone - inside the hero pane's
    # rect, off the drawn band entirely (T1422: before it, only the band was
    # grabbable) - drag 150px left, release. The per-tab ratio grows and every
    # leaf lands on the new hero rect, and the divider moves by the pointer's
    # 150px rather than snapping its center to where it was grabbed.
    # heroUpdateDividerDrag reads the WM_MOUSEMOVE lparam only - no MK_LBUTTON,
    # no cursor - so a posted down / moves / up is the same input a real drag
    # delivers, and the two moves straddle the 80ms leaf-resize throttle.
    if ($null -ne $big5) {
        $midY = [int](($big5.Top + $big5.Bottom) / 2)
        $dpiD = Get-TestWindowDpi -Window $top
        $divX = $big5.Right - ((Get-ExpectedGrabIntoHeroPx $dpiD) - (Get-HeroRimPx $dpiD))
        $dragX = $divX - 150
        $sDown = To-Screen $top $divX $midY
        $sMove = To-Screen $top $dragX $midY
        [void](Send-TestMouse -Window $top -Target $top -X $sDown[0] -Y $sDown[1] -Action down)
        Start-Sleep -Milliseconds 60
        [void](Send-TestMouse -Window $top -Target $top -X $sMove[0] -Y $sMove[1] -Action move)
        Start-Sleep -Milliseconds 150
        [void](Send-TestMouse -Window $top -Target $top -X $sMove[0] -Y $sMove[1] -Action move)
        Start-Sleep -Milliseconds 120
        [void](Send-TestMouse -Window $top -Target $top -X $sMove[0] -Y $sMove[1] -Action up)
        Start-Sleep -Milliseconds 500
        $dragged = Get-Panes $top
        $visD = Get-Visible $dragged
        Assert ($visD.Count -eq 1) 'divider drag: still exactly one visible pane'
        if ($visD.Count -eq 1) {
            $heroD = $visD[0]
            Assert ($heroD.Width -le ($big5.Width - 100)) "divider drag: hero narrowed (was $($big5.Width), now $($heroD.Width))"
            $moved = $big5.Width - $heroD.Width
            Assert ([math]::Abs($moved - 150) -le 2) `
                "T1422: an off-line grab moves the divider with the pointer, no snap (moved ${moved}px for a 150px drag)"
            $hiddenD = @($dragged | Where-Object { -not $_.Visible })
            $allSized = ($hiddenD.Count -gt 0) -and -not ($hiddenD | Where-Object { -not (Same-Rect $_ $heroD) })
            Assert $allSized 'divider drag: all hidden leaves re-sized to the new hero rect'

            # (f) Double-click the (moved) divider: ratio resets to the
            # default 0.25 -> the standard hero layout assertions hold again.
            # GhozttyWindow IS CS_DBLCLKS, so the harness posts the real
            # down/up/DBLCLK/up the OS would deliver here.
            $sDbl = To-Screen $top ($heroD.Right + 3) $midY
            [void](Send-TestMouse -Window $top -Target $top -X $sDbl[0] -Y $sDbl[1] -Action doubleclick)
            Start-Sleep -Milliseconds 500
            $reset = Get-Panes $top
            $resR = Assert-HeroLayout $reset $client 'divider double-click resets the ratio'

            # (g) T2130: a drag whose capture is taken away (WM_CANCELMODE -
            # what Windows sends for Alt+Tab or a system dialog - releases it)
            # ends where it stands. Before the fix it stayed armed and the
            # button-less moves after it went on narrowing the hero.
            $heroG = Get-Visible (Get-Panes $top)
            if ($heroG.Count -eq 1) {
                $w0 = $heroG[0].Width
                $sG = To-Screen $top $divX $midY
                [void](Send-TestMouse -Window $top -Target $top -X $sG[0] -Y $sG[1] -Action down)
                Start-Sleep -Milliseconds 60
                $sG1 = To-Screen $top ($divX - 100) $midY
                [void](Send-TestMouse -Window $top -Target $top -X $sG1[0] -Y $sG1[1] -Action move)
                Start-Sleep -Milliseconds 150
                [void](Invoke-TestMessage -Window $top -Message ([uint32]$WM_CANCELMODE) -WParam ([IntPtr]0) -LParam ([IntPtr]0))
                Start-Sleep -Milliseconds 300
                $w1 = (Get-Visible (Get-Panes $top))[0].Width
                Assert ($w1 -le ($w0 - 60)) "T2130 control: the hero drag narrowed the hero before the capture was lost ($w0 -> $w1)"
                $sG2 = To-Screen $top ($divX - 250) $midY
                [void](Send-TestMouse -Window $top -Target $top -X $sG2[0] -Y $sG2[1] -Action move)
                Start-Sleep -Milliseconds 150
                [void](Send-TestMouse -Window $top -Target $top -X $sG2[0] -Y $sG2[1] -Action move)
                Start-Sleep -Milliseconds 300
                $w2 = (Get-Visible (Get-Panes $top))[0].Width
                Assert ([math]::Abs($w2 - $w1) -le 2) "T2130: moves after the capture was lost leave the hero divider where it was ($w1 -> $w2)"
                [void](Send-TestMouse -Window $top -Target $top -X $sG2[0] -Y $sG2[1] -Action up)
                Start-Sleep -Milliseconds 150
            } else {
                Assert $false "T2130 setup: exactly one visible pane before the capture-loss drag (got $($heroG.Count))"
            }
        }
    }

    # The run's own copy, always. The committed one in artifacts\ only under
    # -UpdateBaseline (T1128) - see WHERE THE SCREENSHOTS GO in the header.
    $shotPath = Join-Path $ShotDir 'hero-mode-t59b.png'
    $t59bShot = Save-WindowShot $top $shotPath
    Write-Host "T59b window shot: $shotPath"
    Assert-ShotHasContent $t59bShot 'the T59b window shot'
    if ($UpdateBaseline) {
        if (Test-ShotHasContent $t59bShot) {
            $artifacts = Join-Path $PSScriptRoot 'artifacts'
            New-Item -ItemType Directory -Force $artifacts | Out-Null
            Copy-Item $shotPath (Join-Path $artifacts 'hero-mode-t59b.png') -Force
            Write-Host 'baseline updated: test\win32\artifacts\hero-mode-t59b.png'
        } else {
            Write-Host 'baseline NOT updated: this capture is near-uniform' -ForegroundColor Red
        }
    }
}

# The try's last statement (body-complete-audit D1): an unwind above skips it,
# so the verdict reads DID NOT FINISH instead of green.
Complete-TestBody
} finally {
    Remove-TestDesktop
    Kill-RepoInstances
}

$fgSeen = @(Stop-TestForegroundWatch)
Write-Host "foreground pids seen on the interactive desktop: $($fgSeen -join ' ')"
if (-not $Interactive -and $env:GHOZTTY_TEST_INTERACTIVE -ne '1') {
    # Get-TestLaunchedPids, not the live list: this runs AFTER Remove-TestDesktop
    # has emptied that one, and comparing against an empty set is an assertion
    # that passes because it checked nothing.
    $launched = @(@($launched) + @(Get-TestLaunchedPids) | Select-Object -Unique)
    Assert ($fgSeen.Count -gt 0) 'the foreground watcher actually sampled (negative control)'
    $leaked = @($launched | Where-Object { $fgSeen -contains $_ })
    Assert ($leaked.Count -eq 0) 'no test-desktop app ever became foreground on the interactive desktop'
}

Write-Host ''
if ($script:fail -eq 0 -and -not $script:skipped -and -not $NegativeControl -and (Test-TestBodyComplete)) {
    # A clean green run stamps the covered files (T783/T1768); red, a skipped
    # section, an unwound body or a negative control stays due. Continue: under
    # Stop, a stderr line from the native call through 2>&1 would throw in
    # PowerShell 5.1.
    $ErrorActionPreference = 'Continue'
    $gdRepo = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $gdRepo 'scripts\guard-due.ps1') `
        update -Guard hero-mode -Repo $gdRepo 2>&1 | ForEach-Object { "  $_" }
}
Write-TestVerdict -Label 'HERO-MODE ACCEPTANCE' -Pass $script:pass -Fail $script:fail -Skipped ([int]$script:skipped)
