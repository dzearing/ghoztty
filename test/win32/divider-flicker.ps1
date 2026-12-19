<#
.SYNOPSIS
  T2476 acceptance - a divider drag never flashes: no black strip, no frame
  where the dragged bar is gone, no banner biting a block out of it - with a
  banner set and an HTML viewer in the layout, at 1, 4 and 9 panes, for both
  divider orientations.

.DESCRIPTION
  The regression guard for the P0 user report T2400 ("dragging a divider
  flashes black areas") and its sibling T2414 (the banner ate a block of the
  pink bar on every step). Each of their fixes was proven only by a probe in
  an ignored temp folder; this is those probes made permanent.

  Without -Live it proves the SCORER (lib\DividerFlickerScore.ps1) on frames
  whose truth is known, so a live verdict means what it says:

    A. a clean frame - two panes, a banner, an accent bar running through the
       banner rows - scores nothing;
    B. each planted defect is counted by its own reading and by no other: a
       black strip, a bar flooded with background on the mid row, a banner
       painted over the bar on its rows, and the same bar-gone check on a
       horizontal divider (where the bite reading does not apply);
    C. the address-bar-vs-page edge reading: a page shifted against its nav by
       one drag step is one mismatched frame, a lost edge is counted apart;
    D. the counts: travel is read from where the bar starts, and the worst
       lists name capture indexes;
    E. the occluded-display gate (T2645): an app log carrying FrameClock's
       0xC01E0006 (STATUS_GRAPHICS_PRESENT_OCCLUDED) clock failure is found,
       even while the app holds the log open, and the line it matches is
       still the one FrameClock.zig writes.
    H. why Lc's control runs on the popup path (T4301): on the shipped path
       the banner is a layer UNDER its pane's visual in the window's tree,
       which panePlace clips to the pane, so a stale banner is cut at the
       same edge as the terminal beside it in the same commit - it can hide
       the bar on every row or on none, never on the banner rows alone. A
       bite is only possible where the banner is a popup of its own, so
       -Control bite turns the composition present off as well; H pins both
       halves of that argument to the source. H6 (2026-12-18) closes the
       popup path too: a shown banner is a card held banner_card.MARGIN
       inside its pane, so -Control bite's Lx is a report, not a gate.
    I. the film-to-trace join (T4302): a frame's compose QPC is named by the
       last divider-drag pass stamp before it (pass / place / paint / commit
       / after), and the per-phase mismatched/clean counts add up; the stamps
       it reads are still the ones Window.zig writes. A -Live run under
       GHOZTTY_RESIZE_TRACE=log prints that join per vertical cell and writes
       join.csv beside edges.csv.

    J. a drag path another process's window covers (T4328): the skip line
       names the point, pid, process, class and title; the lab's own window
       and popups are no skip; the live loop probes before it presses.

  A live cell whose app logged that line ran on a display that was asleep or
  locked: its terminal never presented, so it photographs black with a strip
  wherever it grows. Such a cell is SKIPPED by name, never scored - on
  2026-11-02 that state read as a ~250-dark-frame regression in every cell.
  So is a cell whose drag path (press point, middle, far end) lies under
  another process's window (T4328): the film photographs the screen, and on
  2026-12-13 a Windows Security firewall prompt over the 9-pane horizontal
  path read as "the bar travelled 0 px" three times while the app's own log
  had the panes resizing all through the drag.

  -Live photographs the REAL app with WGC (lib\FrameCapture.ps1) during a
  POSTED drag - no injected input, the window never activated - for every cell
  of the matrix: panes 1 (a terminal and a viewer), 4 and 9 (a grid whose
  bottom-right pane is the viewer), times a vertical divider (the viewer's
  left edge) and a horizontal one (its top edge). The pane across the divider
  and the first pane carry a banner; in vertical cells the header's (i) is
  pressed so the one beside the bar is SHOWN (since T4274 a banner hides
  under the pinned-on header, and Lc read header rows until T4301). Per
  cell, over every composed frame:

    La no DARK frame (near-black pixels over the pressed frame's count + 300);
    Lb no BAR-GONE frame (the accent bar absent from the mid line);
    Lc no BITTEN frame, vertical cells (a banner row not accent where the
       mid row is, beyond the pressed frame's own count) whose shape is a
       banner over the bar; a TORN bar (banner rows a step behind, T2648)
       and a GHOST of the old bar (T2651) are counted apart (T2647; B5-B7
       prove the split) and failed under Lc since both tasks closed on
       zero in the 2026-12-19 night films;
    Ld the drag happened: the bar travelled at least half the planned
       amplitude, and at least 20 frames were scored;
    Le no NAV-VS-PAGE frame, vertical cells with the viewer: the address
       bar's edge and the page's edge more than 2 px apart. On the GDI chrome
       the page led every GDI pixel by 1-2 compositor frames per drag tick
       (T2400's 2026-10-29 log, ~125 mismatched frames a drag); this was
       REPORTED only until the composition chrome became the default (T2360's
       last step, T3954), and is failed since T2400's 2026-11-30 turn.

  -Control turns the matching assertion around - the defect MUST be seen in
  at least one cell where it can appear - so each scored defect has a
  negative control:

    -Control gutters  GHOZTTY_CLEAR_WHOLE_GUTTERS=1 (pre-T2400 gutter clear)
                      -> BAR-GONE frames
    -Control bite     GHOZTTY_OVERLAYS_AFTER_BANDS=1 (pre-T2414 popup order)
                      with GHOZTTY_COMP_PRESENT=0, the path where the banner
                      is still a popup (T4301; section H says why the
                      composed banner cannot bite) -> BITTEN frames,
                      REPORTED only since 2026-12-18: the shown banner is
                      an inset card no late popup can push over the bar (H6)
    -Control banner   -Exe of a build with BannerOverlay.T2400_NEUTERED=true
                      (SLWA banner resize) -> DARK frames
    -Control gdi      GHOZTTY_COMP_CHROME=0 (the pre-T3954 GDI chrome)
                      -> NAV-VS-PAGE frames
    -Control cards    with -FindCard: GHOZTTY_TEST_NO_CARD_MIRROR=1 (debug
                      builds; the pre-T4084 cards under the page)
                      -> frames with the find card hidden

  -FindCard (T4084) runs the viewer composition-hosted (GHOZTTY_VIEWER_COMP=1)
  with its find card open and a query typed, and in vertical cells adds:

    Lf0 the pressed frame shows the card over the page (its middle row is not
        page fill, and the card rect holds text-many colours);
    Lf  on EVERY captured frame of the drag, that row past the bar's farthest
        reach is at least 60% card (lib\DividerFlickerScore.ps1 DfCardScorer;
        synthetic section G proves the reader). Never stamps.

  -Live captures the input desktop, so it is an @input-desktop-exception
  script: it runs only when lib\UserPresence.ps1 reads nobody at the box
  (SKIP ALL otherwise) and never in a sweep. A green synthetic run stamps the
  `divider-flicker` guard; a green full-matrix -Live run with no control
  stamps the advisory `divider-flicker-live` one; nothing else stamps.

  ASCII-only by design (PS 5.1 on this box mangles non-ASCII on rewrite).

  powershell -NoProfile -File test\win32\divider-flicker.ps1
  powershell -NoProfile -File test\win32\divider-flicker.ps1 -Live [-Panes 4] [-Orientation vertical]
  powershell -NoProfile -File test\win32\divider-flicker.ps1 -Live -Control gutters
#>
[CmdletBinding()]
param(
    [switch]$Live,
    [ValidateSet('none', 'gutters', 'bite', 'banner', 'gdi', 'cards')][string]$Control = 'none',
    [string]$Exe = '',
    [int[]]$Panes = @(1, 4, 9),
    [ValidateSet('vertical', 'horizontal')][string[]]$Orientation = @('vertical', 'horizontal'),
    [int]$Ticks = 60,
    [int]$TickMs = 8,
    # T2414's own scene: the far pane is a terminal (with its own banner), not
    # a viewer. Never stamps.
    [switch]$NoViewer,
    # -Live only: write every Nth captured frame as a PNG (0 = only failing frames).
    [int]$SampleEvery = 0,
    # T4084: the viewer page composition-hosted (GHOZTTY_VIEWER_COMP=1) with
    # its find card open and a query typed; vertical cells also score Lf, the
    # card on the screen over the page on every frame. Never stamps.
    [switch]$FindCard
)

# T351: drops an inherited $GHOZTTY_IPC_SOCKET before anything else runs.
. (Join-Path $PSScriptRoot 'lib\CleanSlate.ps1')
$ErrorActionPreference = 'Stop'
$repo = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)

$script:passes = 0
$script:failures = 0
$script:skipped = 0
function Assert($name, $cond, $detail = '') {
    if ($cond) {
        "  PASS $name"
        $script:passes++
    } else {
        "  FAIL $name$(if ($detail) { " -- $detail" })"
        $script:failures++
    }
}

. (Join-Path $PSScriptRoot 'lib\TestScore.ps1')
. (Join-Path $PSScriptRoot 'lib\FrameLabDriver.ps1')
Import-FrameLabDriver
Import-FrameCapture
. (Join-Path $PSScriptRoot 'lib\DividerFlickerScore.ps1')
. (Join-Path $PSScriptRoot 'lib\OccludedDisplay.ps1')   # T2645's gate, shared since T2650
Import-DividerFlickerScore

# ---- the synthetic world ----------------------------------------------------
# 200x120. Left pane x0-97, right pane x104-199, the accent bar x98-103 the
# full height. A banner band y8-20 on the left pane; the bar runs through it.
$W = 200; $H = 120
$Bg = 0x2A3A50; $PaneL = 0x283040; $PaneR = 0x303844; $Banner = 0x405868; $Accent = 0xE05090
$Nav = 0xD0D0D8; $Page = 0xE8E0C0
# Each -Control's environment for the live app (T4301): '1' turns a pre-fix
# path ON, '0' turns a default-on composition path OFF. The bite control's
# popup order reaches the screen only where the banner IS a popup, which on
# the shipped composition present it is not (section H), so it turns that
# present off too.
function Get-DividerFlickerControlEnv([string]$Control) {
    switch ($Control) {
        'gutters' { return @{ GHOZTTY_CLEAR_WHOLE_GUTTERS = '1' } }
        'bite' { return @{ GHOZTTY_OVERLAYS_AFTER_BANDS = '1'; GHOZTTY_COMP_PRESENT = '0' } }
        'gdi' { return @{ GHOZTTY_COMP_CHROME = '0' } }
        'cards' { return @{ GHOZTTY_TEST_NO_CARD_MIRROR = '1' } }
        default { return @{} }
    }
}

function New-SynthFrame([long]$Index) {
    $f = New-Object GfcFrame
    $f.Index = $Index; $f.W = $W; $f.H = $H; $f.Px = New-Object int[] ($W * $H)
    for ($y = 0; $y -lt $H; $y++) {
        for ($x = 0; $x -lt $W; $x++) {
            $c = $(if ($x -lt 98) { $PaneL } elseif ($x -lt 104) { $Accent } else { $PaneR })
            if ($x -lt 98 -and $y -ge 8 -and $y -lt 20) { $c = $Banner }
            $f.Px[$y * $W + $x] = $c
        }
    }
    return $f
}
function Set-SynthRect($f, [int]$Left, [int]$Top, [int]$RW, [int]$RH, [int]$Color) {
    for ($y = $Top; $y -lt $Top + $RH; $y++) { for ($x = $Left; $x -lt $Left + $RW; $x++) { $f.Px[$y * $f.W + $x] = $Color } }
}
function New-SynthScorer([switch]$Transposed) {
    $s = New-Object DfScorer
    $s.Accent = $Accent; $s.Transposed = [bool]$Transposed
    $s.Line = 60; $s.Lo = 60; $s.Hi = 140
    if (-not $Transposed) { $s.BannerLines = [int[]]@(10, 16) }
    $base = New-SynthFrame 0
    $s.DarkThreshold = [DfScorer]::CountDark($base, $s.Level) + 300
    $s.BiteBase = ($s.Read($base))[3]
    return $s
}

try {
    if (-not $Live) {
        # ---- A. a clean frame scores nothing ----------------------------------
        'A. a clean frame: two panes, a banner, the bar running through it'
        $s = New-SynthScorer
        $r = $s.Read((New-SynthFrame 1))
        Assert 'A1 no dark pixel, a 6 px bar on the mid row starting at x98, no bite' (
            $r[0] -eq 0 -and $r[1] -eq 6 -and $r[2] -eq 98 -and $r[3] -eq 0) "read=$($r -join ',')"
        [void]$s.Score((New-SynthFrame 1))
        $c = Get-DividerFlickerCounts -Scorer $s
        Assert 'A2 its counts are all zero and no edge reading was armed' (
            $c.Frames -eq 1 -and $c.DarkFrames -eq 0 -and $c.BarGoneFrames -eq 0 -and $c.BittenFrames -eq 0 -and $null -eq $c.EdgeMismatch) ($c | ConvertTo-Json -Compress)

        # ---- B. each plant, counted by its own reading only -------------------
        ''
        'B. planted defects: each counted by its own reading and by no other'
        $s = New-SynthScorer
        $f = New-SynthFrame 2; Set-SynthRect $f 110 40 40 20 0x000000; [void]$s.Score($f)
        $f = New-SynthFrame 3; Set-SynthRect $f 110 40 10 10 0x000000; [void]$s.Score($f)
        $c = Get-DividerFlickerCounts -Scorer $s
        Assert 'B1 an 800 px black strip is one DARK frame (#2); a 100 px speck under the slack is not' (
            $c.DarkFrames -eq 1 -and $c.DarkWorst[0] -eq '#2=800' -and $c.BarGoneFrames -eq 0 -and $c.BittenFrames -eq 0) ($c | ConvertTo-Json -Compress)
        $s = New-SynthScorer
        $f = New-SynthFrame 4; Set-SynthRect $f 98 0 6 $H $Bg; [void]$s.Score($f)
        $c = Get-DividerFlickerCounts -Scorer $s
        Assert 'B2 the bar flooded with flat background is one BAR-GONE frame and not a bite or a dark frame' (
            $c.BarGoneFrames -eq 1 -and $c.BarGoneWorst[0] -eq '#4' -and $c.BittenFrames -eq 0 -and $c.DarkFrames -eq 0) ($c | ConvertTo-Json -Compress)
        $s = New-SynthScorer
        $f = New-SynthFrame 5; Set-SynthRect $f 98 8 6 12 $Banner; [void]$s.Score($f)
        $c = Get-DividerFlickerCounts -Scorer $s
        Assert 'B3 a banner painted over the bar on its rows is one BITTEN frame (6 px x 2 rows) with the bar still present, and neither torn nor a ghost' (
            $c.BittenFrames -eq 1 -and $c.BittenWorst[0] -eq '#5=12' -and $c.BarGoneFrames -eq 0 -and $c.TornFrames -eq 0 -and $c.GhostFrames -eq 0) ($c | ConvertTo-Json -Compress)
        # T2647: the two shapes that satisfy the bite reading without a banner
        # over the bar. TORN (T2648): below the banner the bar has stepped to
        # x104, on the banner rows it is still whole at x98.
        $s = New-SynthScorer
        $f = New-SynthFrame 8
        Set-SynthRect $f 98 0 6 8 $PaneL; Set-SynthRect $f 98 20 6 ($H - 20) $PaneL
        Set-SynthRect $f 104 0 6 8 $Accent; Set-SynthRect $f 104 20 6 ($H - 20) $Accent
        [void]$s.Score($f)
        $c = Get-DividerFlickerCounts -Scorer $s
        Assert 'B5 the bar a step behind on the banner rows (whole at x98, x104 below) is one TORN frame and not a bite or a ghost' (
            $c.TornFrames -eq 1 -and $c.TornWorst[0] -eq '#8=12' -and $c.BittenFrames -eq 0 -and $c.GhostFrames -eq 0 -and $c.BarGoneFrames -eq 0) ($c | ConvertTo-Json -Compress)
        # GHOST (T2651): the bar is at x104 everywhere, the left banner has
        # grown over x98-103, and below it the grown terminal still shows a
        # 2 px sliver of the old bar at x98-99.
        $s = New-SynthScorer
        $f = New-SynthFrame 9
        Set-SynthRect $f 100 0 4 $H $PaneL; Set-SynthRect $f 98 8 6 12 $Banner
        Set-SynthRect $f 104 0 6 $H $Accent
        [void]$s.Score($f)
        $c = Get-DividerFlickerCounts -Scorer $s
        Assert 'B6 a 2 px sliver of the old bar beside the moved bar, below a right banner row, is one GHOST frame and not a bite or torn' (
            $c.GhostFrames -eq 1 -and $c.GhostWorst[0] -eq '#9=4' -and $c.BittenFrames -eq 0 -and $c.TornFrames -eq 0) ($c | ConvertTo-Json -Compress)
        # Discrimination edges: a banner row that keeps only a 3 px stub of the
        # bar at the old x is a bite (the strip covers most of it), and a torn
        # shape on ONE banner row of two is a bite too.
        $s = New-SynthScorer
        $f = New-SynthFrame 10; Set-SynthRect $f 98 8 6 12 $Banner; Set-SynthRect $f 98 8 3 12 $Accent; [void]$s.Score($f)
        $f = New-SynthFrame 11
        Set-SynthRect $f 98 0 6 8 $PaneL; Set-SynthRect $f 98 13 6 ($H - 13) $PaneL
        Set-SynthRect $f 104 0 6 8 $Accent; Set-SynthRect $f 104 13 6 ($H - 13) $Accent
        [void]$s.Score($f)
        $c = Get-DividerFlickerCounts -Scorer $s
        Assert 'B7 a 3 px stub of the bar, and a tear on only one banner row, are both BITES' (
            $c.BittenFrames -eq 2 -and $c.TornFrames -eq 0 -and $c.GhostFrames -eq 0) ($c | ConvertTo-Json -Compress)
        # A horizontal divider: transpose the world by reading the mid line as
        # a column. The bar is rows 98-103 across the full width.
        $t = New-SynthScorer -Transposed
        $f = New-Object GfcFrame; $f.Index = 6; $f.W = $H; $f.H = $W; $f.Px = New-Object int[] ($W * $H)
        for ($y = 0; $y -lt $W; $y++) { for ($x = 0; $x -lt $H; $x++) { $f.Px[$y * $H + $x] = $(if ($y -ge 98 -and $y -lt 104) { $Accent } else { $PaneL }) } }
        $r = $t.Read($f)
        $g = New-Object GfcFrame; $g.Index = 7; $g.W = $H; $g.H = $W; $g.Px = [int[]]$f.Px.Clone()
        for ($y = 98; $y -lt 104; $y++) { for ($x = 0; $x -lt $H; $x++) { $g.Px[$y * $H + $x] = $Bg } }
        [void]$t.Score($f); [void]$t.Score($g)
        $c = Get-DividerFlickerCounts -Scorer $t
        Assert 'B4 a horizontal divider: the bar is read down the column (6 px from y98), and flooding it is one BAR-GONE frame (#7)' (
            $r[1] -eq 6 -and $r[2] -eq 98 -and $c.BarGoneFrames -eq 1 -and $c.BarGoneWorst[0] -eq '#7' -and $c.BittenFrames -eq 0) "read=$($r -join ',') $($c | ConvertTo-Json -Compress)"

        # ---- C. the nav-vs-page edge reading ------------------------------------
        ''
        'C. the address bar and the page: their offset is watched, not their position'
        $s = New-SynthScorer
        $s.EdgeRows = [int[]]@(30, 80); $s.EdgeColors = [int[]]@($Nav, $Page); $s.EdgeX0 = 100; $s.EdgeX1 = 200
        $edge = { param([long]$ix, [int]$navX, [int]$pageX)
            $f = New-SynthFrame $ix
            if ($navX -ge 0) { Set-SynthRect $f $navX 26 (200 - $navX) 8 $Nav }
            if ($pageX -ge 0) { Set-SynthRect $f $pageX 40 (200 - $pageX) 60 $Page }
            [void]$s.Score($f) }
        & $edge 10 120 120; & $edge 11 126 126; & $edge 12 132 126; & $edge 13 138 138; & $edge 14 -1 144
        $c = Get-DividerFlickerCounts -Scorer $s
        Assert 'C1 moving together is no mismatch; the page one 6 px step behind its nav is one (#12); a lost nav is counted apart' (
            $c.EdgeMismatch -eq 1 -and $c.EdgeWorst[0] -eq '#12:nav=132,page=126' -and $c.EdgeLost -eq 1) ($c | ConvertTo-Json -Compress)
        # T2400: the scan starts at the frame's divider bar. Across the bar, a
        # neighbour card in the nav's colour (the 9-pane cell's window gradient)
        # must not read as the address bar's edge.
        $s = New-SynthScorer
        $s.EdgeRows = [int[]]@(30, 80); $s.EdgeColors = [int[]]@($Nav, $Page); $s.EdgeX0 = 60; $s.EdgeX1 = 200
        $f = New-SynthFrame 15; Set-SynthRect $f 120 26 80 8 $Nav; Set-SynthRect $f 120 40 80 60 $Page; [void]$s.Score($f)
        $f = New-SynthFrame 16; Set-SynthRect $f 120 26 80 8 $Nav; Set-SynthRect $f 120 40 80 60 $Page; Set-SynthRect $f 70 26 20 8 $Nav; [void]$s.Score($f)
        $c = Get-DividerFlickerCounts -Scorer $s
        Assert 'C2 a nav-coloured patch left of the divider bar is not the address bar edge (no mismatch, nothing lost)' (
            $c.EdgeMismatch -eq 0 -and $c.EdgeLost -eq 0 -and $s.Edges[1][0] -eq 120) ($c | ConvertTo-Json -Compress)
        # T2400: a lone pixel of the bar's glow in the nav's colour, 3 px before
        # the nav, is not its edge either: the edge is the start of a 4 px run.
        $s = New-SynthScorer
        $s.EdgeRows = [int[]]@(30, 80); $s.EdgeColors = [int[]]@($Nav, $Page); $s.EdgeX0 = 60; $s.EdgeX1 = 200
        $f = New-SynthFrame 17; Set-SynthRect $f 120 26 80 8 $Nav; Set-SynthRect $f 120 40 80 60 $Page; [void]$s.Score($f)
        $f = New-SynthFrame 18; Set-SynthRect $f 120 26 80 8 $Nav; Set-SynthRect $f 120 40 80 60 $Page; Set-SynthRect $f 117 26 1 8 $Nav; [void]$s.Score($f)
        $c = Get-DividerFlickerCounts -Scorer $s
        Assert 'C3 a 1 px nav-coloured glow pixel 3 px before the address bar is not its edge (no mismatch)' (
            $c.EdgeMismatch -eq 0 -and $c.EdgeLost -eq 0 -and $s.Edges[1][0] -eq 120) ($c | ConvertTo-Json -Compress)

        # ---- D. travel and the worst lists ------------------------------------
        ''
        'D. the counts: the drag is proven by how far the bar travelled'
        $s = New-SynthScorer
        foreach ($k in 0..4) {
            $f = New-SynthFrame (20 + $k)
            $f.Qpc = 5000 + 167 * $k
            Set-SynthRect $f 98 0 6 $H $PaneL
            Set-SynthRect $f (98 + 6 * $k) 0 6 $H $Accent
            [void]$s.Score($f)
        }
        $c = Get-DividerFlickerCounts -Scorer $s
        Assert 'D1 a bar stepping 6 px on each of five frames travelled 24 px, and nothing else was counted' (
            $c.Travel -eq 24 -and $c.Frames -eq 5 -and $c.DarkFrames + $c.BarGoneFrames + $c.BittenFrames + $c.TornFrames + $c.GhostFrames -eq 0) ($c | ConvertTo-Json -Compress)
        # T4302: edges.csv's qpc column is each frame's own compose time, in step with Index.
        Assert 'D3 each scored frame keeps its compose QPC beside its index' (
            $s.Qpc.Count -eq 5 -and $s.Qpc[0] -eq 5000 -and $s.Qpc[4] -eq 5668 -and $s.Index[4] -eq 24) "qpc=$($s.Qpc -join ',')"
        $s.Clear()
        Assert 'D2 Clear empties every reading, so one scorer can arm a second drag' ($s.Index.Count -eq 0 -and $s.Edges.Count -eq 0 -and $s.Qpc.Count -eq 0)

        # ---- E. the occluded-display gate (T2645) -------------------------------
        ''
        'E. a run the compositor called occluded is named, never scored'
        $tmp = Join-Path ([IO.Path]::GetTempPath()) "dvflick-occl-$PID"
        $null = New-Item -ItemType Directory -Force -Path $tmp
        try {
            $lit = Join-Path $tmp 'lit.log'; $dim = Join-Path $tmp 'dim.log'
            [IO.File]::WriteAllText($lit, "info: ghoztty build optimize=Debug`nwarning(config): no default shell found, will default to using cmd`n")
            [IO.File]::WriteAllText($dim, "info: ghoztty build optimize=Debug`nwarning(frame_clock): compositor clock wait failed (c01e0006); falling back to a timer`n")
            Assert 'E1 a lit run reads not-occluded; a missing log reads not-occluded' (
                $null -eq (Get-OccludedDisplayLine -LogPath $lit) -and $null -eq (Get-OccludedDisplayLine -LogPath (Join-Path $tmp 'none.log')))
            # The app holds its stderr open while the harness reads it.
            $hold = [IO.File]::Open($dim, 'Open', 'ReadWrite', 'ReadWrite')
            try { $got = Get-OccludedDisplayLine -LogPath $dim } finally { $hold.Dispose() }
            Assert 'E2 the 0xC01E0006 clock failure is found, in a log the app still holds open' ($got -match 'c01e0006') "got=$got"
            # The gate matches the app's own words: a reworded log line would
            # silently score occluded runs again.
            # T2650: matched on the format string's fixed prefix, so a new tail
            # (T2724 added the period and the retry) does not blind it.
            Assert 'E3 FrameClock.zig still logs the line the gate matches' (Test-OccludedDisplaySource -Repo $repo)
            # T2650: the shared forms every live capture harness calls.
            $sk = Get-OccludedDisplaySkip -LogPath $dim -What 'drag fold'
            Assert 'E4 the per-cell SKIP line names the unit and quotes the app; a lit log gives none' (
                $sk -match '^  SKIP drag fold: the display was occluded' -and $sk -match 'c01e0006' -and
                $null -eq (Get-OccludedDisplaySkip -LogPath $lit -What 'x')) "got=$sk"
            # The whole-run form exits its script, so it runs in a child.
            $lib = Join-Path $PSScriptRoot 'lib\OccludedDisplay.ps1'
            $armDim = Join-Path $tmp 'run-dim\arm-b'; $armLit = Join-Path $tmp 'run-lit\arm-a'
            $null = New-Item -ItemType Directory -Force -Path $armDim, $armLit
            Copy-Item -LiteralPath $lit -Destination (Join-Path $armLit 'stderr.txt')
            Copy-Item -LiteralPath $dim -Destination (Join-Path $armDim 'stderr.txt')
            $probe = Join-Path $tmp 'probe.ps1'
            [IO.File]::WriteAllText($probe, "param(`$Root)`n. '$lib'`nExit-IfOccludedDisplay -Root `$Root`n'VERDICT ALL PASS'`nexit 0`n")
            $outLit = @(& powershell -NoProfile -ExecutionPolicy Bypass -File $probe -Root (Join-Path $tmp 'run-lit') 2>&1 | ForEach-Object { "$_" })
            $outDim = @(& powershell -NoProfile -ExecutionPolicy Bypass -File $probe -Root (Join-Path $tmp 'run-dim') 2>&1 | ForEach-Object { "$_" })
            Assert 'E5 a whole run with every arm lit falls through to its own verdict' (($outLit -join '|') -match 'VERDICT ALL PASS' -and ($outLit -join '|') -notmatch 'SKIP ALL') ($outLit -join ' | ')
            Assert 'E6 one occluded arm turns the whole run into SKIP ALL naming its log, before any verdict' (
                $outDim[0] -match '^SKIP ALL: the display was occluded' -and ($outDim -join '|') -match 'arm-b' -and ($outDim -join '|') -cnotmatch 'VERDICT ALL PASS') ($outDim -join ' | ')
        } finally { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }

        # ---- F. a cell's app is gone before the next one starts (T4014) -------
        ''
        'F. ending a cell waits for its app to exit, so the next launch is not killed by its teardown'
        $psi = New-Object System.Diagnostics.ProcessStartInfo -Property @{
            FileName = "$env:SystemRoot\System32\ping.exe"; Arguments = '-n 60 127.0.0.1'
            UseShellExecute = $false; CreateNoWindow = $true }
        $victim = [System.Diagnostics.Process]::Start($psi)
        $null = $victim.Handle
        try {
            $gone = Stop-FrameLabApp -ProcessId $victim.Id
            Assert 'F1 Stop-FrameLabApp returns $true only once the process has exited' ($gone -and $victim.HasExited) "gone=$gone exited=$($victim.HasExited)"
        } finally { if (-not $victim.HasExited) { try { $victim.Kill() } catch { } } }
        Assert 'F2 a pid that is not running reads as gone, and does not throw' (Stop-FrameLabApp -ProcessId $victim.Id)
        $src = (Get-Content -Raw -LiteralPath $PSCommandPath) + (Get-Content -Raw -LiteralPath (Join-Path $PSScriptRoot 'lib\FrameLabDriver.ps1'))
        $bare = [regex]::Matches($src, '(?m)^[^#\r\n]*Stop-Process -Id \$(proc\.Id|l\.Pid)\b')
        Assert 'F3 neither the L cell teardown nor the frame-lab driver ends a cell with a bare Stop-Process' (
            $bare.Count -eq 0 -and $src -match 'Stop-FrameLabApp -ProcessId \$proc\.Id' -and $src -match 'Stop-FrameLabApp -ProcessId \$l\.Pid') (($bare | ForEach-Object { $_.Value.Trim() }) -join ' | ')

        # ---- G. the find-card reader (T4084) ----------------------------------
        ''
        'G. the find-card reader: a card over the page reads as most of its span, a card under it as none'
        $g = New-Object DfCardScorer
        $g.Row = 40; $g.X0 = 120; $g.X1 = 179; $g.Page = $Page
        $fp = New-SynthFrame 1
        for ($x = 104; $x -lt 200; $x++) { $fp.Px[40 * $W + $x] = $Page }
        $fc = New-SynthFrame 2
        for ($x = 104; $x -lt 200; $x++) { $fc.Px[40 * $W + $x] = $Page }
        for ($x = 130; $x -lt 175; $x++) { $fc.Px[40 * $W + $x] = $(if ($x -eq 150) { 0xFFFFFF } else { 0x303844 }) }
        Assert 'G1 a page-only row reads no card' ($g.Read($fp) -eq 0) "got=$($g.Read($fp))"
        Assert 'G2 a card across 45 of the 60 px reads 45, and is not flagged' ($g.Read($fc) -eq 45 -and -not $g.Score($fc)) "got=$($g.Read($fc))"
        Assert 'G3 the card under the page is flagged' ($g.Score($fp) -and $g.Visible.Count -eq 2 -and $g.Visible[1] -eq 0)

        # ---- H. why the bite control runs on the popup path (T4301) -------------
        ''
        'H. a composed banner shares its pane''s clip, so the bite control runs where the banner is a popup'
        $surf = Get-Content -Raw -LiteralPath (Join-Path $repo 'src\apprt\win32\Surface.zig')
        $host_ = Get-Content -Raw -LiteralPath (Join-Path $repo 'src\apprt\win32\chrome_comp.zig')
        $win = Get-Content -Raw -LiteralPath (Join-Path $repo 'src\apprt\win32\Window.zig')
        # The overlays (the banner among them) hang under the adopted pane
        # visual: the slot is published with that visual as its root.
        Assert 'H1 the pane''s overlay slot is published with the adopted pane visual as its root' (
            $surf -match '(?s)self\.tree_visual = vis;.{0,1200}?self\.comp_overlay_slot\.publish\(\.\{[^}]*\.root = vis \}') ''
        # ...and that visual is the one panePlace clips to the pane's rect.
        Assert 'H2 panePlace clips the pane visual itself (its children, the banner, are cut at the same edge)' (
            $host_ -match '(?s)pub fn panePlace\(self: \*Host, vis: Obj,.{0,1000}?self\.paneClip\(vis, c,') ''
        $ctl = Get-DividerFlickerControlEnv -Control 'bite'
        Assert 'H3 -Control bite turns the composition present off, so the banner is a popup the order knob reaches' (
            $ctl['GHOZTTY_OVERLAYS_AFTER_BANDS'] -eq '1' -and $ctl['GHOZTTY_COMP_PRESENT'] -eq '0' -and $ctl.Count -eq 2) (($ctl.GetEnumerator() | ForEach-Object { "$($_.Key)=$($_.Value)" }) -join ' ')
        Assert 'H4 the app still reads both knobs the bite control sets' (
            $win -match 'hasNonEmptyEnvVarConstant\("GHOZTTY_OVERLAYS_AFTER_BANDS"\)' -and
            (Get-Content -Raw -LiteralPath (Join-Path $repo 'src\renderer\gl_comp_present.zig')) -match 'env_knob = "GHOZTTY_COMP_PRESENT"') ''
        $none = Get-DividerFlickerControlEnv -Control 'none'
        Assert 'H5 a run with no control sets no knob' ($none.Count -eq 0) ''
        # T4301, 2026-12-18: even on the popup path the bite cannot be made
        # any more. A SHOWN banner (T4274: the film presses the header's (i))
        # is a card held MARGIN DIP inside its band on both sides, so its
        # visible edge stays MARGIN DIP plus half the gutter from the bar; a
        # popup placed a drag step late (7-8 px a tick) never reaches it.
        # Three -Control bite films that night read bitten=0 with the scored
        # rows inside the card. Lx under bite is therefore a report, not a
        # gate, while this margin holds; H6 goes red when it stops holding.
        $cardSrc = Get-Content -Raw -LiteralPath (Join-Path $repo 'src\apprt\win32\banner_card.zig')
        $bo = Get-Content -Raw -LiteralPath (Join-Path $repo 'src\apprt\win32\BannerOverlay.zig')
        $m = [regex]::Match($cardSrc, 'pub const MARGIN: f32 = ([0-9.]+);')
        Assert 'H6 a shown banner is a card held at least 8 DIP inside its band (banner_card.MARGIN), out of a late step''s reach of the bar' (
            $m.Success -and [double]$m.Groups[1].Value -ge 8 -and $bo -match 'const MARGIN: f32 = card\.MARGIN;') "MARGIN=$($m.Groups[1].Value)"

        # ---- I. the film-to-trace join (T4302) ----------------------------------
        ''
        'I. each frame is named by the release phase it composed in'
        # Two passes on a 10 MHz clock: batch 1000, moves 2000, placed 2500,
        # painted 3000, commit 3500; the second 10000 later.
        $tr = foreach ($b in 0, 10000) {
            foreach ($p in @(@('batch-begin', 1000), @('frame-moves', 2000), @('frame-moves-placed', 2500), @('frame-moves-painted', 3000), @('frame-commit', 3500))) {
                "info(win32): resize trace $($p[0]) qpc=$($b + $p[1]) w=1500"
            }
        }
        $tr = @('info(win32): resize trace msg=0x200 qpc=1500 w=1500') + $tr
        $fr_ = @(
            [pscustomobject]@{ frame = 1; nav = 100; page = 100; qpc = 500 }     # before any pass
            [pscustomobject]@{ frame = 2; nav = 106; page = 100; qpc = 2200 }    # place, mismatched
            [pscustomobject]@{ frame = 3; nav = 106; page = 106; qpc = 2700 }    # paint, clean
            [pscustomobject]@{ frame = 4; nav = 112; page = 106; qpc = 3200 }    # commit, mismatched
            [pscustomobject]@{ frame = 5; nav = 112; page = 112; qpc = 5500 }    # after, 0.2 ms past commit
            [pscustomobject]@{ frame = 6; nav = -1; page = 112; qpc = 12100 }    # lost edge: not joined
            [pscustomobject]@{ frame = 7; nav = 118; page = 118; qpc = 11500 })  # pass, clean
        $jn = Get-DividerFrameTraceJoin -Frames $fr_ -TraceLines $tr -Frequency 10000000
        $ph = ($jn.Rows | Sort-Object Frame | ForEach-Object { "$($_.Frame):$($_.Phase):$([int]$_.Mismatch)" }) -join ' '
        Assert 'I1 every frame with both edges gets the phase of the last pass stamp before it (a lost edge is left out)' (
            $ph -eq '1:before:0 2:place:1 3:paint:0 4:commit:1 5:after:0 7:pass:0' -and $jn.Stamps -eq 10) "got=$ph stamps=$($jn.Stamps)"
        $sm = ($jn.Summary | ForEach-Object { "$($_.Phase)=$($_.Mismatched)/$($_.Clean)" }) -join ' '
        Assert 'I2 the summary counts mismatched and clean frames per phase' ($sm -eq 'before=0/1 pass=0/1 place=1/0 paint=0/1 commit=1/0 after=0/1') "got=$sm"
        Assert 'I3 an after frame says how long past its commit it composed' ((@($jn.Rows | Where-Object { $_.Frame -eq 5 })[0].AfterMs) -eq 0.2) ''
        # The join reads the stamps the app writes: renamed stamps would leave
        # every frame in 'before'.
        # Window.zig and the window_*.zig files split out of it (T3475 moved
        # batch-begin to window_layout.zig).
        $winSrc = (@(Join-Path $repo 'src\apprt\win32\Window.zig') + @(Get-ChildItem -LiteralPath (Join-Path $repo 'src\apprt\win32') -Filter 'window_*.zig' | ForEach-Object { $_.FullName }) | ForEach-Object { Get-Content -Raw -LiteralPath $_ }) -join "`n"
        $miss = @('batch-begin', 'frame-moves', 'frame-moves-placed', 'frame-moves-painted', 'frame-commit' | Where-Object { $winSrc -notmatch ('resizeTrace\("' + [regex]::Escape($_) + '"') })
        Assert 'I4 Window.zig (and its window_*.zig splits) still stamp every phase the join reads' ($miss.Count -eq 0) "missing: $($miss -join ', ')"
        # A log read with -split ends in an empty line; the live join crashed on
        # exactly that on 2026-12-13 (T4302).
        $jnE = $null; $jeErr = ''
        try { $jnE = Get-DividerFrameTraceJoin -Frames $fr_ -TraceLines (@($tr) + @('', '')) -Frequency 10000000 } catch { $jeErr = $_.Exception.Message }
        Assert 'I5 blank trace lines (a log''s trailing newline) are skipped, not refused' ($null -ne $jnE -and $jnE.Stamps -eq 10) "err=$jeErr"

        # ---- J. a press point another window covers (T4328) ---------------------
        ''
        'J. a press point another process''s window covers is a named SKIP, not a drag that never moved'
        $own = Get-FrameLabForeignPressSkip -OwnPid 4242 -Owner '4242|GhozttyWindow|C:\Users\x [DEBUG]' -X 10 -Y 20 -What 'Ld 9h'
        Assert 'J1 the lab''s own window at the press point is no skip' ($null -eq $own) "got=$own"
        $pop = Get-FrameLabForeignPressSkip -OwnPid 4242 -Owner '4242|GhozttyBannerOverlay|' -X 10 -Y 20 -What 'Ld 9h'
        Assert 'J2 one of the lab''s own popups there is no skip either (same process)' ($null -eq $pop) "got=$pop"
        # The 2026-12-13 shape: a firewall consent prompt over the press point.
        $fw = Get-FrameLabForeignPressSkip -OwnPid 4242 -Owner '777|Windows.UI.Core.CoreWindow|Windows Security' -X 1555 -Y 748 -What 'La/Lb/Lc/Ld 9-pane horizontal' -ProcessName 'ShellExperienceHost'
        Assert 'J3 another process''s window there is a SKIP naming the cell, the point, the pid, process, class and title' (
            $fw -match '^  SKIP La/Lb/Lc/Ld 9-pane horizontal: ' -and $fw -match '\(1555,748\)' -and $fw -match 'pid 777 ShellExperienceHost' -and
            $fw -match "class 'Windows\.UI\.Core\.CoreWindow'" -and $fw -match "title 'Windows Security'") "got=$fw"
        $nil = Get-FrameLabForeignPressSkip -OwnPid 4242 -Owner '0||' -X 1 -Y 2 -What 'Ld x'
        Assert 'J4 no window at all there is a SKIP too' ($nil -match 'covered by no window at all') "got=$nil"
        $real = @([GflWin]::OwnerAt(0, 0) -split '\|', 3)
        Assert 'J5 the live probe answers pid|class|title for a real screen point' ($real.Count -eq 3 -and $real[0] -match '^\d+$') "got=$($real -join '|')"
        # The probe has to run BEFORE the press, and its skip has to leave the cell.
        $liveSrc = Get-Content -Raw -LiteralPath $PSCommandPath
        # LastIndexOf: this assertion's own literals come earlier in the file.
        $iProbe = $liveSrc.LastIndexOf('[GflWin]::OwnerAt($qx, $qy)'); $iPress = $liveSrc.LastIndexOf('-X $px -Y $py -Action down')
        Assert 'J6 the live loop asks who owns the drag path before it presses' ($iProbe -gt 0 -and $iPress -gt $iProbe) "probe=$iProbe press=$iPress"
    } else {
        # ---- L. the real app, photographed --------------------------------------
        # Captures the input desktop: nobody may be at the box.
        . (Join-Path $PSScriptRoot 'lib\UserPresence.ps1')
        Assert-UserAbsent -CarryOwnInput
        . (Join-Path $PSScriptRoot 'lib\Isolation.ps1')
        . (Join-Path $PSScriptRoot 'lib\TestDesktop.ps1')
        . (Join-Path $PSScriptRoot 'lib\ChromeGeometry.ps1')
        [void](Set-GhozttyTestIsolation -Tag 'dvflick' -Quiet)
        if (-not $Exe) { $Exe = Join-Path $repo 'zig-out\bin\ghoztty.exe' }
        if (-not (Test-Path $Exe)) { throw "no app at $Exe" }
        # T350: a release-lineage exe would drive the user's own endpoints.
        . (Join-Path $PSScriptRoot 'lib\BuildMode.ps1')
        Assert-GhozttyIsolatedBuild -Exe $Exe -Announce | Out-Null  # T4329
        if ($Control -eq 'banner' -and -not $PSBoundParameters.ContainsKey('Exe')) {
            throw '-Control banner needs -Exe <a build with BannerOverlay.T2400_NEUTERED = true>; the default zig-out build ships it false'
        }
        if ($Control -eq 'cards' -and -not $FindCard) { throw '-Control cards needs -FindCard (it withholds the find card''s mirror)' }
        # Each control's environment: '1' turns a pre-fix path ON, '0' turns a
        # default-on composition path OFF. The bite control needs both (T4301):
        # its popup order only reaches the screen where the banner IS a popup.
        $knobs = Get-DividerFlickerControlEnv -Control $Control
        $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
        $outRoot = Join-Path $repo "temp\divider-flicker\$stamp-$Control"
        $null = New-Item -ItemType Directory -Force -Path $outRoot
        $html = Join-Path $outRoot 'page.html'
        # T4084: with the find card open, the page's text starts below the
        # card's row, so the row reads only page fill where no card shows.
        $pad = $(if ($FindCard) { 'padding-top:220px;' } else { '' })
        [IO.File]::WriteAllText($html, "<!doctype html><html><body style=`"background:#e8e0c0;color:#806020;font:20px sans-serif;$pad`"><h1>viewer</h1><p>T2476 divider-flicker page</p></body></html>")
        "L. live: control=$Control exe=$Exe out=$outRoot"
        $seen = @{ dark = 0; gone = 0; bite = 0; biteCells = 0; edge = 0; edgeCells = 0; occluded = 0; covered = 0; lit = 0; hidden = 0; cardCells = 0 }
        # The input desktop's handle, for the POSTED mouse messages only.
        [void](New-TestDesktop -Interactive)

        foreach ($n in $Panes) {
            foreach ($o in $Orientation) {
                $cell = "$n-pane $o"
                ''
                "  -- $cell"
                $out = Join-Path $outRoot "$n-$o"
                $null = New-Item -ItemType Directory -Force -Path $out
                $conf = Join-Path $out 'config'
                [IO.File]::WriteAllText($conf, "background = #2a3a50`nconfirm-close-surface = false`nmacos-pane-header = true`n")
                $prof = Join-Path $out 'profile'; $null = New-Item -ItemType Directory -Force (Join-Path $prof 'ghoztty')
                $errlog = Join-Path $out 'app-stderr.log'
                $savedLad = $env:LOCALAPPDATA
                $savedKnobs = @{}; foreach ($k in $knobs.Keys) { $savedKnobs[$k] = [Environment]::GetEnvironmentVariable($k) }
                $savedComp = $env:GHOZTTY_VIEWER_COMP
                $env:LOCALAPPDATA = $prof; $env:GHOZTTY_NO_STARTUP_ESCAPE = '1'
                if ($FindCard) { $env:GHOZTTY_VIEWER_COMP = '1' }
                foreach ($k in $knobs.Keys) { [Environment]::SetEnvironmentVariable($k, $knobs[$k]) }
                try { $proc = Start-Process -FilePath $Exe -ArgumentList @('--config-default-files=false', '--session-persistence=false', "--config-file=$conf") -PassThru -RedirectStandardError $errlog }
                finally {
                    $env:LOCALAPPDATA = $savedLad
                    $env:GHOZTTY_VIEWER_COMP = $savedComp
                    foreach ($k in $savedKnobs.Keys) { [Environment]::SetEnvironmentVariable($k, $savedKnobs[$k]) }
                }
                # Cache the handle now, or ExitCode reads empty once it is reaped.
                try { $null = $proc.Handle } catch { }
                try {
                    $top = [IntPtr]::Zero
                    for ($i = 0; $i -lt 100 -and $top -eq [IntPtr]::Zero; $i++) { Start-Sleep -Milliseconds 200; $top = [GflWin]::FindTop($proc.Id, 'GhozttyWindow') }
                    if ($top -eq [IntPtr]::Zero) {
                        # T4014: say whether it died (and how) or is still starting.
                        $why = $(if ($proc.HasExited) { 'the app exited 0x{0:X8}' -f $proc.ExitCode } else { 'the app is alive and windowless' })
                        Assert "L0 $cell the window appeared" $false "$why; stderr: $errlog"; continue
                    }
                    $scale = [GflWin]::WindowDpi($top) / 96.0
                    $wa = [GflWin]::WorkArea($top)
                    $ww = [math]::Min((Get-TestChromeDip 1500 $scale), $wa[2] - (Get-TestChromeDip 160 $scale))
                    $wh = [math]::Min((Get-TestChromeDip 900 $scale), $wa[3] - (Get-TestChromeDip 120 $scale))
                    [void][GflWin]::Place($top, $wa[0] + (Get-TestChromeDip 80 $scale), $wa[1] + (Get-TestChromeDip 60 $scale), $ww, $wh)
                    Start-Sleep -Seconds 2
                    $first = Get-FrameLabFirstPaneId $Exe $top
                    if (-not $first) { Assert "L0 $cell +list named the first pane" $false; continue }
                    $problems = @()
                    $across = $first.PaneId
                    if ($n -eq 1) {
                        $dir = $(if ($o -eq 'vertical') { 'right' } else { 'down' })
                        $argv = @('+split', "--target=$($first.PaneId)", "--direction=$dir", '--name=view')
                        if (-not $NoViewer) { $argv += "--view=$html" }
                        $r = Invoke-FrameLabCli $Exe $argv
                        if ($r -match '(?i)error|unknown|not found') { $problems += "+split view: $r" }
                        $far = 'view'
                    } else {
                        $plan = Get-FrameLabGridPlan $n
                        foreach ($sp in $plan.Splits) {
                            $from = $(if ($sp.From -eq 'p1') { $first.PaneId } else { $sp.From })
                            $argv = @('+split', "--target=$from", "--direction=$($sp.Direction)", "--name=$($sp.Name)")
                            if ($sp.Index -eq $n -and -not $NoViewer) { $argv += "--view=$html" }
                            $r = Invoke-FrameLabCli $Exe $argv
                            if ($r -match '(?i)error|unknown|not found') { $problems += "+split $($sp.Name): $r" }
                            Start-Sleep -Milliseconds 250
                        }
                        $json = $plan.Layout.Replace('"p1"', '"' + $first.PaneId + '"')
                        $r = Invoke-FrameLabCli $Exe @('+rearrange', "--target=$($first.PaneId)", ('--layout=' + $json.Replace('"', '\"')))
                        if ($r -match '(?i)error|unknown|not found|invalid') { $problems += "+rearrange: $r" }
                        # The pane across the dragged divider from the viewer (pN):
                        # left of it for a vertical divider, above it for a horizontal.
                        $k = $plan.K
                        $across = $(if ($o -eq 'vertical') { "p$($n - 1)" } else { "p$($n - $k)" })
                        $far = "p$n"
                    }
                    if ($NoViewer) {
                        $r = Invoke-FrameLabCli $Exe @('+set-banner', "--target=$far", '**Far pane** a banner on the other side of the bar')
                        if ($r -match '(?i)error|unknown|not found') { $problems += "+set-banner ${far}: $r" }
                    }
                    $r = Invoke-FrameLabCli $Exe @('+set-banner', "--target=$($first.PaneId)", '**Build status** all green - a banner to watch during the drag')
                    if ($r -match '(?i)error|unknown|not found') { $problems += "+set-banner p1: $r" }
                    if ($across -ne $first.PaneId) {
                        $r = Invoke-FrameLabCli $Exe @('+set-banner', "--target=$across", '**Across the divider** a second banner beside the bar')
                        if ($r -match '(?i)error|unknown|not found') { $problems += "+set-banner ${across}: $r" }
                    }
                    Assert "L0 $cell the layout was built (splits, viewer, banners)" ($problems.Count -eq 0) ($problems -join ' | ')
                    if ($problems.Count) { continue }
                    Start-Sleep -Seconds 3

                    $fr = [GflWin]::Frame($top)
                    $terms = @([GflWin]::Children($top, 'GhozttyTerminal') | ForEach-Object { ConvertFrom-FrameLabChildRect $_ })
                    $view = @([GflWin]::Children($top, 'GhozttyViewer') | ForEach-Object { ConvertFrom-FrameLabChildRect $_ })[0]
                    $nav = @([GflWin]::Children($top, 'GhozttyViewerNav') | ForEach-Object { ConvertFrom-FrameLabChildRect $_ })[0]
                    if ($NoViewer) {
                        # The far pane stands where the viewer would: bottom-right.
                        $sorted = @($terms | Sort-Object { $_.X + $_.W + $_.Y + $_.H } -Descending)
                        $view = $sorted[0]; $terms = @($sorted | Select-Object -Skip 1); $nav = $null
                    }
                    # A grid's bottom-right pane IS the viewer; one pane gets a viewer beside it.
                    $wantTerms = $(if ($n -eq 1) { 1 } else { $n - 1 })
                    if (-not $view -or $terms.Count -ne $wantTerms) { Assert "L0 $cell found $wantTerms terminal(s) and the viewer" $false "terms=$($terms.Count) viewer=$([bool]$view)"; continue }
                    $vTop = $(if ($nav) { [math]::Min($view.Y, $nav.Y) } else { $view.Y })
                    # T4084: open the find card (the pane's ctrl+F accelerator)
                    # and type a query, then read where the card sits.
                    $cardR = $null
                    if ($FindCard -and -not $NoViewer -and $o -eq 'vertical') {
                        $vh = [IntPtr][int64]$view.Hwnd
                        $card = [IntPtr]::Zero
                        if ($vh -ne [IntPtr]::Zero) {
                            [void](Invoke-TestMessage -Window $vh -Message (0x8000 + 21) -WParam ([IntPtr]0x46) -LParam ([IntPtr]2))
                            for ($i = 0; $i -lt 30 -and $card -eq [IntPtr]::Zero; $i++) {
                                Start-Sleep -Milliseconds 100
                                $c1 = Get-TestChildWindow -Window $vh -Class 'GhozttyViewerFind'
                                if ($c1) { $card = [IntPtr]$c1 }
                            }
                        }
                        if ($card -eq [IntPtr]::Zero) { Assert "Lf0 $cell ctrl+F opened the find card" $false "viewer host=$vh"; continue }
                        $ed = @(Get-TestChildWindows -Window $card -Class 'Edit')
                        if ($ed.Count) { [void](Send-TestControlText -Control ([IntPtr][int64]$ed[0].Hwnd) -Text 'divider') }
                        Start-Sleep -Milliseconds 600
                        $cr = Get-TestWindowRect -Window $card
                        $cardR = [pscustomobject]@{ X = $cr.Left; Y = $cr.Top; W = $cr.Width; H = $cr.Height }
                        "  find card at ($($cardR.X),$($cardR.Y)) $($cardR.W)x$($cardR.H), query typed: $($ed.Count -gt 0)"
                    }
                    # The neighbour across the divider: the nearest terminal on the
                    # far side that overlaps the viewer's middle.
                    if ($o -eq 'vertical') {
                        $my = [int]($vTop + ($view.Y + $view.H - $vTop) / 2)
                        $nb = @($terms | Where-Object { $_.X + $_.W -le $view.X + 2 -and $_.Y -le $my -and $_.Y + $_.H -ge $my } | Sort-Object { $_.X + $_.W } -Descending)[0]
                        if (-not $nb) { Assert "L0 $cell a terminal sits left of the viewer" $false; continue }
                        # T4301: since T4274 a banner hides under the pane
                        # header (pinned on above) until the header's (i)
                        # shows it, so the rows Lc/Lx read held header and no
                        # banner at all - bitten=0 whatever the knob. Show the
                        # banner beside the bar: (i) centre = pane right - 72
                        # DIP, header middle (pane-header.ps1 claim H).
                        $shownBefore = @(Select-String -Path $errlog -Pattern 'pane banner shown=true' -ErrorAction SilentlyContinue).Count
                        $iw = $nb.W - (Get-TestChromeDip 72 $scale); $ih = Get-TestChromeDip 15 $scale
                        # click-coord: $nb is a GflWin child rect (screen space) via ConvertFrom-FrameLabChildRect
                        [void](Send-TestMouse -Window $top -Target $top -X ($nb.X + $iw) -Y ($nb.Y - $ih) -Action down -HoldMs 0)
                        # click-coord: the same (i) point, released
                        [void](Send-TestMouse -Window $top -Target $top -X ($nb.X + $iw) -Y ($nb.Y - $ih) -Action up -HoldMs 0)
                        Start-Sleep -Milliseconds 1500
                        $shownNow = @(Select-String -Path $errlog -Pattern 'pane banner shown=true' -ErrorAction SilentlyContinue).Count
                        Assert "L0 $cell the banner beside the bar is shown (its header (i) pressed)" ($shownNow -gt $shownBefore) "press at ($ix,$iy); log: $errlog"
                        $terms = @([GflWin]::Children($top, 'GhozttyTerminal') | ForEach-Object { ConvertFrom-FrameLabChildRect $_ })
                        if ($NoViewer) { $terms = @($terms | Where-Object { $_.Hwnd -ne $view.Hwnd }) }
                        $nb = @($terms | Where-Object { $_.X + $_.W -le $view.X + 2 -and $_.Y -le $my -and $_.Y + $_.H -ge $my } | Sort-Object { $_.X + $_.W } -Descending)[0]
                        if (-not $nb) { Assert "L0 $cell a terminal sits left of the viewer after the banner showed" $false; continue }
                        $px = [int](($nb.X + $nb.W + $view.X) / 2); $py = [int]($nb.Y + $nb.H / 2)
                        $room = [math]::Min($nb.W, $view.W)
                    } else {
                        $mx = [int]($view.X + $view.W / 2)
                        $nb = @($terms | Where-Object { $_.Y + $_.H -le $vTop + 2 -and $_.X -le $mx -and $_.X + $_.W -ge $mx } | Sort-Object { $_.Y + $_.H } -Descending)[0]
                        if (-not $nb) { Assert "L0 $cell a terminal sits above the viewer" $false; continue }
                        # The far pane's 30pt header (T4273; pinned on in the
                        # config above) sits between the gutter and the viewer's
                        # nav/page: the gutter ends where that header begins.
                        # Without this the press landed on the header and
                        # started a pane MOVE (T2672, 2026-12-12 night run).
                        $hdr = Get-TestChromeDip 30 $scale
                        $px = $mx; $py = [int](($nb.Y + $nb.H + $vTop - $hdr) / 2)
                        $room = [math]::Min($nb.H, $view.Y + $view.H - $vTop)
                    }
                    # Into the viewer by at most 35% of the smaller neighbour, so no
                    # pane reaches its minimum and folds (that is chainfold.ps1's).
                    $amp = [int][math]::Min(180 * $scale, 0.35 * $room)
                    $step = [math]::Max(1, [int]($amp / ($Ticks / 2)))
                    $amp = $step * [int]($Ticks / 2)

                    # T4328: the scorer reads the bar along the press point's
                    # line, from a photograph of the SCREEN, so a newer topmost
                    # window (a firewall prompt) over that line is what the
                    # film sees instead of the bar. On 2026-12-13 the app's log
                    # had the panes resizing all through the drag while the
                    # film read "travelled 0 px" - a verdict about the box.
                    # Probe the press point, the middle and the far end.
                    $foreign = $null
                    foreach ($f in 0, [int]($amp / 2), $amp) {
                        $qx = $px; $qy = $py
                        if ($o -eq 'vertical') { $qx += $f } else { $qy += $f }
                        $owner = [GflWin]::OwnerAt($qx, $qy)
                        $opid = 0; [void][int]::TryParse(("$owner" -split '\|')[0], [ref]$opid)
                        $oname = $(if ($opid -and $opid -ne $proc.Id) { (Get-Process -Id $opid -ErrorAction SilentlyContinue).ProcessName } else { '' })
                        $foreign = Get-FrameLabForeignPressSkip -OwnPid $proc.Id -Owner $owner -X $qx -Y $qy -What "La/Lb/Lc/Ld $cell" -ProcessName $oname
                        if ($foreign) { break }
                    }
                    if ($foreign) {
                        $foreign
                        $script:skipped++; $seen.covered++
                        continue
                    }
                    # click-coord: $px/$py are midpoints of GflWin child rects (GetWindowRect, screen space) via ConvertFrom-FrameLabChildRect
                    [void](Send-TestMouse -Window $top -Target $top -X $px -Y $py -Action down -HoldMs 0)
                    Start-Sleep -Milliseconds 300
                    $s0 = Start-FrameCapture -X $fr[0] -Y $fr[1] -W $fr[2] -H $fr[3] -SampleEvery 0 -KeepFrames 1
                    Start-Sleep -Milliseconds 300
                    $r0 = Stop-FrameCapture -Session $s0; $s0.Dispose()
                    $k0 = $r0.Kept[0]
                    [void][GfcSession]::WritePng($k0, (Join-Path $out 'pressed.png'))
                    $sc = New-Object DfScorer
                    $lx = $px - $fr[0]; $ly = $py - $fr[1]
                    $sc.Transposed = ($o -eq 'horizontal')
                    $sc.Line = $(if ($sc.Transposed) { $lx } else { $ly })
                    $c0 = $(if ($sc.Transposed) { $ly } else { $lx })
                    $sc.Lo = $c0 - (Get-TestChromeDip 12 $scale); $sc.Hi = $c0 + $amp + (Get-TestChromeDip 12 $scale)
                    $sc.Accent = $k0.Px[$ly * $k0.W + $lx] -band 0xFFFFFF
                    $sc.DarkThreshold = [DfScorer]::CountDark($k0, $sc.Level) + 300
                    if (-not $sc.Transposed) {
                        # The banner rows of the pane across the divider: just above its terminal.
                        $t0 = $nb.Y - $fr[1]
                        $sc.BannerLines = [int[]]@(($t0 - (Get-TestChromeDip 6 $scale)), ($t0 - (Get-TestChromeDip 16 $scale)))
                        # T4301: a SHOWN banner is a card inset in the band
                        # above the terminal, not a strip flush with it, so
                        # the rows 6/16 DIP above the grid miss it. Where the
                        # card is its own popup (the -Control bite path), read
                        # the card's middle rows instead.
                        $card = @(Get-TestWindows -ProcessId $proc.Id -Class 'GhozttyBannerOverlay' | Where-Object { $_.Bottom -le $nb.Y + 2 -and $_.Right -gt $nb.X -and $_.Left -lt $nb.X + $nb.W } | Sort-Object Bottom -Descending)[0]
                        if ($card -and $card.Height -gt 4) {
                            $sc.BannerLines = [int[]]@(($card.Top - $fr[1] + [int]($card.Height / 3)), ($card.Top - $fr[1] + [int](2 * $card.Height / 3)))
                            "  banner card at ($($card.Left),$($card.Top)) $($card.Width)x$($card.Height); terminal top $($nb.Y); rows $($sc.BannerLines -join ',')"
                        }
                        if ($nav) {
                            # T2400: the address bar's MIDDLE row. Its top row
                            # (nav.Y + 4 DIP) crosses the neighbour card's
                            # anti-aliased corner rim, which reads within EdgeTol
                            # of the nav colour and gave a false edge left of the bar.
                            $ny = [int]($nav.Y + $nav.H / 2) - $fr[1]
                            # T2400: the page row sits in the page's bottom fifth,
                            # below its text. Half-way down, the small 9-pane viewer's
                            # row ran through the <p> line, so the "edge" was the
                            # first glyph (17 px in at rest) and every frame read
                            # as a split.
                            $pyy = [int]($view.Y + $view.H * 0.8) - $fr[1]
                            $vx = $view.X - $fr[0]
                            $sc.EdgeRows = [int[]]@($ny, $pyy)
                            $sc.EdgeColors = [int[]]@(($k0.Px[$ny * $k0.W + $vx + 30] -band 0xFFFFFF), ($k0.Px[$pyy * $k0.W + $vx + 30] -band 0xFFFFFF))
                            $sc.EdgeX0 = [math]::Max(0, $vx - 80); $sc.EdgeX1 = $vx + $amp + 80
                            # T2400: the nav and page are flat fills, so match them
                            # tightly; the neighbour pane's banner-box rim (374757)
                            # sits within 10 of the nav (314054).
                            $sc.EdgeTol = 3
                        }
                    }
                    $pr = $sc.Read($k0)
                    $sc.BiteBase = $pr[3]
                    $bg = 0x2A3A50
                    "  pressed: accent {0:X6} at ({1},{2}), bar run {3} from {4}, dark {5}, bite base {6}, amp {7} px in {8} px steps" -f $sc.Accent, $lx, $ly, $pr[1], $pr[2], $pr[0], $pr[3], $amp, $step
                    Assert "L0 $cell the pressed bar is seen on the mid line in a colour that is not the background" (
                        $pr[1] -gt 0 -and -not [DfScorer]::Near($sc.Accent, $bg, 12)) ("run=$($pr[1]) accent={0:X6}" -f $sc.Accent)

                    $cs = $null
                    if ($cardR) {
                        # The card's middle row, from past the bar's farthest
                        # reach to the card's right edge, read against the
                        # page's own fill (sampled below the card).
                        $cs = New-Object DfCardScorer
                        $cs.Row = [int]($cardR.Y + $cardR.H / 2) - $fr[1]
                        $cs.X0 = [math]::Max($cardR.X, $view.X + $amp + (Get-TestChromeDip 24 $scale)) - $fr[0]
                        $cs.X1 = $cardR.X + $cardR.W - 1 - $fr[0]
                        $pgy = [int]($view.Y + $view.H * 0.8) - $fr[1]
                        $cs.Page = $k0.Px[$pgy * $k0.W + ($cardR.X + [int]($cardR.W / 2) - $fr[0])] -band 0xFFFFFF
                        $cs.Inner = $sc.AsScorer()
                        $v0 = $cs.Read($k0)
                        $ccol = @{}
                        for ($yy = $cardR.Y - $fr[1]; $yy -lt $cardR.Y + $cardR.H - $fr[1]; $yy++) {
                            for ($xx = $cardR.X - $fr[0]; $xx -lt $cardR.X + $cardR.W - $fr[0]; $xx++) { $ccol[$k0.Px[$yy * $k0.W + $xx] -band 0xFFFFFF] = 1 }
                        }
                        "  find card row {0}, x {1}..{2} (span {3}), page {4:X6}: pressed frame reads {5} card px, {6} distinct colours in the card rect" -f $cs.Row, $cs.X0, $cs.X1, $cs.Span, $cs.Page, $v0, $ccol.Count
                        if ($Control -ne 'cards') {
                            Assert "Lf0 $cell the pressed frame shows the find card over the page (its row, and text in it)" (
                                $cs.Span -ge 40 -and $v0 * 10 -ge $cs.Span * 6 -and $ccol.Count -ge 6) "span=$($cs.Span) visible=$v0 colours=$($ccol.Count)"
                        }
                    }
                    $png = Join-Path $out 'frames'; $null = New-Item -ItemType Directory -Force $png
                    $s = Start-FrameCapture -X $fr[0] -Y $fr[1] -W $fr[2] -H $fr[3] -SampleEvery $SampleEvery -PngDir $png -Scorer $(if ($cs) { $cs.AsScorer() } else { $sc.AsScorer() })
                    Start-Sleep -Milliseconds 300
                    for ($t = 1; $t -le $Ticks; $t++) {
                        $off = $(if ($t -le $Ticks / 2) { $t } else { $Ticks - $t }) * $step
                        $mvx = $px; $mvy = $py
                        if ($o -eq 'vertical') { $mvx += $off } else { $mvy += $off }
                        # click-coord: the pressed screen point ($px/$py, child-rect midpoints) plus a pixel offset
                        [void](Send-TestMouse -Window $top -Target $top -X $mvx -Y $mvy -Action move -HoldMs 0)
                        Start-Sleep -Milliseconds $TickMs
                    }
                    Start-Sleep -Milliseconds 200
                    $res = Stop-FrameCapture -Session $s; $s.Dispose()
                    # click-coord: the pressed screen point again, released
                    [void](Send-TestMouse -Window $top -Target $top -X $px -Y $py -Action up -HoldMs 0)
                    $c = Get-DividerFlickerCounts -Scorer $sc
                    $edge = $(if ($null -eq $c.EdgeMismatch) { 'n/a' } else { "$($c.EdgeMismatch) mismatched >2px, $($c.EdgeLost) lost; first: $($c.EdgeWorst -join ' ')" })
                    "  captured=$($res.Stats.Captured) scored=$($c.Frames) travel=$($c.Travel)px dark=$($c.DarkFrames) (max $($c.DarkMax), threshold $($sc.DarkThreshold)) bar-gone=$($c.BarGoneFrames) bitten=$($c.BittenFrames) torn=$($c.TornFrames) ghost=$($c.GhostFrames) png=$($res.Stats.PngWritten)"
                    "  nav vs page: $edge"
                    if ($null -ne $c.EdgeMismatch) {
                        # T2400: the offset histogram (nav - page, px -> frames), so a
                        # bad first-frame baseline reads apart from a real lead.
                        $hist = @($sc.Edges | Where-Object { $_[0] -ge 0 -and $_[1] -ge 0 } | ForEach-Object { $_[0] - $_[1] } | Group-Object | Sort-Object Count -Descending | Select-Object -First 8 | ForEach-Object { "$($_.Name):$($_.Count)" })
                        "  nav-page offsets (px:frames): $($hist -join ' ')"
                        # T4302: qpc is the frame's compose time, on the clock a
                        # GHOZTTY_RESIZE_TRACE=log run stamps the app's passes on.
                        $rows = for ($q = 0; $q -lt $sc.Edges.Count; $q++) { "$($sc.Index[$q]),$($sc.Edges[$q][0]),$($sc.Edges[$q][1]),$($sc.BarAt[$q]),$($sc.Qpc[$q])" }
                        [IO.File]::WriteAllLines((Join-Path $out 'edges.csv'), [string[]](@('frame,nav,page,bar,qpc') + $rows))
                        # T4302: under GHOZTTY_RESIZE_TRACE=log the app has
                        # already written this drag's pass stamps; say which
                        # release phase each mismatched frame composed in.
                        if ($env:GHOZTTY_RESIZE_TRACE -eq 'log') {
                            $tl = @()
                            try {
                                $fs = [IO.File]::Open($errlog, 'Open', 'Read', 'ReadWrite')
                                try { $tl = (New-Object IO.StreamReader($fs)).ReadToEnd() -split "`r?`n" } finally { $fs.Dispose() }
                            } catch { }
                            $jn = Get-DividerFrameTraceJoin -Frames @(Import-Csv (Join-Path $out 'edges.csv')) -TraceLines $tl -Frequency ([Diagnostics.Stopwatch]::Frequency)
                            "  release join (T4302, $($jn.Stamps) stamps): " + (@($jn.Summary | ForEach-Object { "$($_.Phase) $($_.Mismatched)/$($_.Clean)" }) -join ', ') + ' (mismatched/clean frames by the phase they composed in)'
                            $jn.Rows | Export-Csv -NoTypeInformation -LiteralPath (Join-Path $out 'join.csv')
                        }
                    }
                    if (-not $sc.Transposed) {
                        # T2647: shapes the bite reading also sees, counted apart;
                        # failed under Lc since T2648 / T2651 closed.
                        "  torn bar (T2648): $($c.TornFrames); first: $($c.TornWorst -join ' ')"
                        "  ghost bar (T2651): $($c.GhostFrames); first: $($c.GhostWorst -join ' ')"
                    }
                    $seen.dark += $c.DarkFrames; $seen.gone += $c.BarGoneFrames
                    if (-not $sc.Transposed -and $sc.BannerLines.Length) { $seen.bite += $c.BittenFrames; $seen.biteCells++ }
                    if ($null -ne $c.EdgeMismatch) { $seen.edge += $c.EdgeMismatch; $seen.edgeCells++ }

                    # T2645: a display the compositor called occluded (asleep,
                    # locked) shows a terminal that never presented - every pixel
                    # verdict of this cell would be about the box, not the app.
                    $occl = Get-OccludedDisplaySkip -LogPath $errlog -What "La/Lb/Lc/Ld $cell"
                    if ($occl) {
                        $occl
                        $script:skipped++; $seen.occluded++
                        continue
                    }
                    $seen.lit++
                    Assert "Ld $cell the drag happened: $($c.Frames) frames scored, the bar travelled $($c.Travel) of $amp px" (
                        $c.Frames -ge 20 -and $c.Travel -ge [int]($amp / 2)) ''
                    if ($Control -ne 'banner') {
                        Assert "La $cell no DARK frame" ($c.DarkFrames -eq 0) ($c.DarkWorst -join ' ')
                    }
                    if ($Control -ne 'gutters') {
                        Assert "Lb $cell no BAR-GONE frame" ($c.BarGoneFrames -eq 0) ($c.BarGoneWorst -join ' ')
                    }
                    if ($Control -ne 'bite' -and -not $sc.Transposed) {
                        Assert "Lc $cell no BITTEN frame" ($c.BittenFrames -eq 0) ($c.BittenWorst -join ' ')
                        # T2651: the torn and ghost shapes were reported apart
                        # while T2648 / T2651 owned them; both closed on zero
                        # in night films (2026-12-19), so they fail from here.
                        Assert "Lc $cell no TORN frame (banner rows a step behind the bar, T2648)" ($c.TornFrames -eq 0) ($c.TornWorst -join ' ')
                        Assert "Lc $cell no GHOST frame (the old bar left in the grown columns, T2651)" ($c.GhostFrames -eq 0) ($c.GhostWorst -join ' ')
                    }
                    if ($cs) {
                        $hid = @(for ($q = 0; $q -lt $cs.Visible.Count; $q++) { if ($cs.Visible[$q] * 10 -lt $cs.Span * 6) { "$($cs.Index[$q]):$($cs.Visible[$q])" } })
                        "  find card: $($cs.Visible.Count) frames, hidden on $($hid.Count) (min $(($cs.Visible | Measure-Object -Minimum).Minimum) of $($cs.Span) px)"
                        $seen.hidden += $hid.Count; $seen.cardCells++
                        if ($Control -ne 'cards') {
                            Assert "Lf $cell the find card is on the screen over the page on every frame of the drag" (
                                $cs.Visible.Count -ge 20 -and $hid.Count -eq 0) "frames=$($cs.Visible.Count) hidden=$($hid.Count); first: $(($hid | Select-Object -First 6) -join ' ')"
                        }
                    }
                    if ($Control -ne 'gdi' -and $null -ne $c.EdgeMismatch) {
                        Assert "Le $cell no NAV-VS-PAGE frame (address bar and page edges within 2 px)" (
                            $c.EdgeMismatch -eq 0) "mismatched=$($c.EdgeMismatch) lost=$($c.EdgeLost); first: $($c.EdgeWorst -join ' ')"
                    }
                } finally {
                    # T4014: wait for it to be GONE - the next cell's launch
                    # in a dying console's shadow is killed by a Ctrl-C exit.
                    if (-not (Stop-FrameLabApp -ProcessId $proc.Id)) { "  WARNING: the $cell app outlived its kill by 10 s" }
                }
            }
        }

        # The negative control: its defect must be seen somewhere it can appear.
        ''
        if ($Control -ne 'none' -and $seen.lit -eq 0) {
            "  SKIP Lx: no cell was photographed (occluded display: $($seen.occluded), press point covered by another window: $($seen.covered)), so the control's defect could not be"
            $script:skipped++
        } else { switch ($Control) {
            'gutters' { Assert 'Lx the whole-gutter clear (GHOZTTY_CLEAR_WHOLE_GUTTERS) is seen: BAR-GONE frames' ($seen.gone -gt 0) "bar-gone=$($seen.gone)" }
            'bite' {
                if ($seen.biteCells -eq 0) { "  SKIP Lx: no vertical cell with a banner ran, so the bite cannot appear"; $script:skipped++ }
                # RETIRED as a gate (T4301): a shown banner is a card held
                # banner_card.MARGIN inside its pane (H6), so no late popup
                # reaches the bar; reported so a bite that comes back is seen.
                else { "  REPORT Lx (retired, T4301 - H6): the banner popups placed after the bands bit the bar in $($seen.bite) frame(s) over $($seen.biteCells) cell(s); a bite here means the card margin no longer protects the bar - file it" }
            }
            'banner' { Assert 'Lx the SLWA banner resize (T2400_NEUTERED build) is seen: DARK frames' ($seen.dark -gt 0) "dark=$($seen.dark)" }
            'cards' {
                if ($seen.cardCells -eq 0) { "  SKIP Lx: no vertical cell with a find card ran"; $script:skipped++ }
                else { Assert 'Lx the withheld card mirror (GHOZTTY_TEST_NO_CARD_MIRROR) is seen: frames with the find card under the page' ($seen.hidden -gt 0) "hidden=$($seen.hidden) over $($seen.cardCells) cell(s)" }
            }
            'gdi' {
                if ($seen.edgeCells -eq 0) { "  SKIP Lx: no vertical cell with a viewer ran, so the nav-vs-page split cannot appear"; $script:skipped++ }
                else { Assert 'Lx the GDI chrome (GHOZTTY_COMP_CHROME=0) is seen: NAV-VS-PAGE frames' ($seen.edge -gt 0) "mismatched=$($seen.edge) over $($seen.edgeCells) cell(s)" }
            }
        } }
    }

    Complete-TestBody
}
finally { }

# T783: a green synthetic run stamps the scorer's guard; a green FULL-matrix
# live run with no control stamps the advisory live guard. Red, skipped, a
# control or a partial matrix stays due.
if ($script:failures -eq 0 -and $script:skipped -eq 0) {
    if (-not $Live) {
        & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $repo 'scripts\guard-due.ps1') `
            update -Guard divider-flicker -Repo $repo 2>&1 | ForEach-Object { "  $_" }
    } elseif ($Control -eq 'none' -and -not $NoViewer -and -not $FindCard -and @($Panes).Count -eq 3 -and @($Orientation).Count -eq 2 -and -not $PSBoundParameters.ContainsKey('Exe')) {
        & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $repo 'scripts\guard-due.ps1') `
            update -Guard divider-flicker-live -Repo $repo 2>&1 | ForEach-Object { "  $_" }
    }
}

''
Write-TestVerdict -Label 'T2476 DIVIDER FLICKER' -Pass $script:passes -Fail $script:failures -Skipped $script:skipped
