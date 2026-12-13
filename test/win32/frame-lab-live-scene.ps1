<#
.SYNOPSIS
  Acceptance test for test\win32\lib\FrameLabLiveScene.ps1 (T2397) - the frame
  lab's per-cell live scene: the backdrop behind the app, the scorer's edges
  and cards derived from a cell's geometry, the still-frame calibration, and
  the bridge from the scorer's records to the cell's numbers.

.DESCRIPTION
  The live run photographs the real app; this proves everything between the
  geometry the launcher measures and the cell's verdict against frames whose
  truth is known. They are rendered from the same geometry the spec is built
  from - a window on the backdrop, panes in a ratio split (so an inner divider
  moves when the window does), an optional sidebar - and each drag is
  rendered frame by frame through the catalogue's own gesture.

  Sections:

    A. the backdrop colour: the default is clear of every card colour and
       every colour a card must never use; a colour that is not (T2394's
       synthetic 0x10F010, a card's own Bg) is refused, and says why;
    B. the spec from geometry: which edges exist, which side of each card
       rides which edge, for 1/2/4/9 panes, a sidebar, and the grabbed
       divider; every catalogued interaction has a scene (T2727);
    C. calibrate and score a drag: frame-right (1 pane), frame-corner (4
       panes, inner dividers moving), divider (2 panes), sidebar-edge (a
       sidebar) - every clean frame clean, every tracked edge where it was
       drawn, a planted stale frame found on exactly its frame;
    D. refusals: no backdrop, a divider drawn in a card's colour, and a scene
       refusal through Invoke-FrameLabCell reads incomplete with nothing
       played;
    E. the score bridge: superseded frames not counted, a bleed frame named,
       the motion measured on the pointer's clock with the still-frame delta
       folded into the grab offset;
    F. the backdrop window itself, on the background test desktop: shown
       directly below the window it backs, never activated, never topmost,
       painting exactly its colour. Nothing reaches the user's desktop;
    G. window-moving cells (T2398): caption-dblclick and maximize-button
       calibrated on a restored AND a maximized still (no border, a shorter
       caption; T4296: its padding bounded by the maximized pane rects, so
       a padding-coloured window background is not read as padding), a
       maximize/restore scored frame by frame with a stale
       maximized frame planted; aero-snap dragged onto the work area's edge,
       snapped and dragged off with every divider carried; the refusals (no
       maximized still, a "maximized" still that is not, a window that starts
       against the edge) and the never-maximized run read as a miss.
    H. trigger cells (T2727): banner tracks the target pane's top up its
       padding column - on, off, a stale grid and a banner painted over an
       unmoved pane both caught; hero, tab-switch and split-close scored
       against one calibrated state per pane set, a frame matching no state
       failing, and the refusals (no state, a state that is the start's, a
       padding-coloured chrome above the banner pane, no target) plus the
       run whose pane set never changed read as a miss.
    I. a restored Windows 11 window (T4287): rounded corners that clip the
       last pane's corner and a DWM shadow that darkens the backdrop around
       the window - every edge located at the frame, not the shadow's end,
       the clipped corner excused, and a drag over it clean; the negative
       controls (no shade allowance, no corner mask) refuse the still frame
       the way the 2026-12-11 live run did.
    J. a held divider (T4289): a padded 8 px gutter with a rest line,
       repainted while held (a fade frame, then the accent and its fringe
       filling the gutter, the fringe on either side) - located at the same
       centre on every frame, never inside a card, and a blank gutter LOC
       rather than a position past the gap; the negative controls (no mark,
       no pane limit) reproduce the live run's LOC and the B6 it would have.
    K. content narrower than its pane (T4290): the sidebar edge is still
       found when a grown pane's content has not caught up.
    L. D105's held grid (T4293): under a divider drag both cards keep their
       grid - cut off by a shrinking pane, inset in a growing one - and pass
       on it; a rest of 300 ms with the grid still held is a B2, the reflow
       becomes the new held grid, and a grid that is neither (260 px off, or
       one column off where it shows) is a B2; the hold off reproduces the
       live run's B2s, and a mark 3 px off its gutter still passes.
    M. a framed sidebar (T4299): the elevated/glass sidebar card, a
       gradient with a border of a different colour on every scan row -
       the edge is tracked through the padding beside it (still, drag,
       content narrower than its pane), and the scan for the probed border
       colour reproduces the live run's "not located".
    N. elevated and glass pane cards (T4325): each pane a card with a 1 px
       border outside its rect and rounded bottom corners over a gradient,
       and glass padding tinted by position - both calibrate (each card
       masking its own two bottom corners, the glass padding read as many
       tints), a divider drag over each scores clean, a torn patch beside the
       mask is still B6, and the negative controls (no corner mask; the
       padding as the one probed colour) reproduce the live run's B6.

  ASCII-only by design (PS 5.1 on this box mangles non-ASCII on rewrite).

  powershell -NoProfile -File test\win32\frame-lab-live-scene.ps1
#>
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'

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
. (Join-Path $PSScriptRoot 'lib\FrameLabCatalogue.ps1')
. (Join-Path $PSScriptRoot 'lib\FrameLabLiveScene.ps1')
Import-FrameLabScene

# ---- the synthetic world (screen coordinates, physical px) -----------------
$Backdrop = $script:FrameLabBackdropColor
$Chrome = 0x484848
$DivCol = 0x808080
$SbBg = 0x303848
$SbEdge = 0x9090B0
$Pad = 0x282C34
$BannerCol = 0x6A5A30
$CellW = 9; $CellH = 19; $PadPx = 4; $DivW = 2; $TabH = 30
$WinX = 250; $WinY = 140
$Monitor = @{ X = 0; Y = 0; W = 3000; H = 2000 }

# Pane rects for a world: a Cols x Rows ratio split of the content area (the
# window less its tab strip, its sidebar and a 1 px border right and bottom);
# -DivAt pins the first column's right edge (a divider drag). -WX/-WY put the
# window elsewhere (it moves as a whole), -Border 0 is a maximized window's
# missing border and -Tab its caption height (T2398).
# -Banner N pushes the first pane's top down N px under a banner, and
# -IndexBase shifts the card indices (another tab's cards, T2727).
function Get-World([int]$W, [int]$H, [int]$Cols = 1, [int]$Rows = 1, [int]$SbW = 0, [int]$DivAt = -1, [int]$WX = $WinX, [int]$WY = $WinY, [int]$Border = 1, [int]$Tab = $TabH, [int]$Banner = 0, [int]$IndexBase = 0) {
    $x0 = $WX + $SbW; $y0 = $WY + $Tab; $x1 = $WX + $W - $Border; $y1 = $WY + $H - $Border
    $cs = @(); $ce = @()
    for ($i = 0; $i -lt $Cols; $i++) {
        $cs += $x0 + [math]::Floor($i * ($x1 - $x0 + $DivW) / $Cols)
        $ce += $x0 + [math]::Floor(($i + 1) * ($x1 - $x0 + $DivW) / $Cols) - $DivW
    }
    if ($DivAt -ge 0) { $ce[0] = $DivAt; if ($Cols -gt 1) { $cs[1] = $DivAt + $DivW } }
    $rs = @(); $re = @()
    for ($j = 0; $j -lt $Rows; $j++) {
        $rs += $y0 + [math]::Floor($j * ($y1 - $y0 + $DivW) / $Rows)
        $re += $y0 + [math]::Floor(($j + 1) * ($y1 - $y0 + $DivW) / $Rows) - $DivW
    }
    $panes = @()
    $n = 0
    for ($j = 0; $j -lt $Rows; $j++) { for ($i = 0; $i -lt $Cols; $i++) {
        $n++
        $panes += [pscustomobject]@{ Name = "P$n"; Index = $n + $IndexBase; X = $cs[$i]; Y = $rs[$j]; W = $ce[$i] - $cs[$i]; H = $re[$j] - $rs[$j] }
    } }
    $bn = $null
    if ($Banner -gt 0) {
        $p1 = $panes[0]
        $bn = [pscustomobject]@{ X = $p1.X; Y = $p1.Y; W = $p1.W; H = $Banner }
        $p1.Y += $Banner; $p1.H -= $Banner
    }
    [pscustomobject]@{ W = $W; H = $H; WX = $WX; WY = $WY; SbW = $SbW; X0 = $x0; Y0 = $y0; X1 = $x1; Y1 = $y1; Panes = $panes; DivX = $ce[0]; Banner = $bn }
}

function Get-WorldGeometry($World, $Mon = $Monitor, [string]$Target = '') {
    $g = @{
        Window = @{ X = $World.WX; Y = $World.WY; W = $World.W; H = $World.H }
        Monitor = $Mon
        Caption = $World.WY + 10
        Panes = @($World.Panes | ForEach-Object { @{ Name = $_.Name; Index = $_.Index; X = $_.X; Y = $_.Y; W = $_.W; H = $_.H } })
    }
    if ($World.Panes.Count -gt 1) { $g.Divider = @{ X = $World.DivX; Y0 = $World.Y0; Y1 = $World.Y1 } }
    if ($World.SbW -gt 0) { $g.Sidebar = @{ EdgeX = $World.X0; Y0 = $World.Y0; Y1 = $World.Y1 } }
    if ($Target) { $g.Target = $Target }
    if ($script:Restored) { $g.Scale = $script:Restored.Scale }
    return $g
}

# T4287: what a RESTORED Windows 11 window looks like over the backdrop - the
# state every live cell starts in. Set $script:Restored = @{ Scale; Radius;
# Shade; Spread = @(L, T, R, B) } and every world frame gets it: the window's
# corners clipped to an arc (an anti-aliased pixel on it), and a shadow that
# darkens the backdrop to Shade x at the frame, fading out over Spread px on
# each side - the shape the live run's still frames show (25-75 px, 0.41x).
$script:Restored = $null
$script:SbFramed = $false   # T4299: section M's elevated/glass sidebar
function Get-ShadeK([int]$X, [int]$Y, $World) {
    $r = $script:Restored
    $x0 = $World.WX; $y0 = $World.WY; $x1 = $World.WX + $World.W; $y1 = $World.WY + $World.H
    $dark = 1.0 - $r.Shade
    $ax = 1.0; $ay = 1.0
    if ($X -lt $x0) { $ax = [math]::Max(0, 1 - ($x0 - $X) / $r.Spread[0]) } elseif ($X -ge $x1) { $ax = [math]::Max(0, 1 - ($X - $x1 + 1) / $r.Spread[2]) }
    if ($Y -lt $y0) { $ay = [math]::Max(0, 1 - ($y0 - $Y) / $r.Spread[1]) } elseif ($Y -ge $y1) { $ay = [math]::Max(0, 1 - ($Y - $y1 + 1) / $r.Spread[3]) }
    return 1.0 - $dark * $ax * $ay
}
function Get-ShadeColor([double]$K) {
    $c = 0
    foreach ($sh in 16, 8, 0) { $c = $c -bor ([int][math]::Round((($Backdrop -shr $sh) -band 255) * $K) -shl $sh) }
    return $c
}
function Add-RestoredChrome($F, $World, $Cap) {
    $r = $script:Restored
    $ox = -$Cap.X; $oy = -$Cap.Y
    $x0 = $World.WX; $y0 = $World.WY; $x1 = $World.WX + $World.W; $y1 = $World.WY + $World.H
    $s = $r.Spread
    # The shadow, on every backdrop pixel within its spread of the window.
    for ($y = [math]::Max(0, $y0 - $s[1] + $oy); $y -lt [math]::Min($F.H, $y1 + $s[3] + $oy); $y++) {
        for ($x = [math]::Max(0, $x0 - $s[0] + $ox); $x -lt [math]::Min($F.W, $x1 + $s[2] + $ox); $x++) {
            $sx = $x - $ox; $sy = $y - $oy
            if ($sx -ge $x0 -and $sx -lt $x1 -and $sy -ge $y0 -and $sy -lt $y1) { continue }
            $F.Set($x, $y, (Get-ShadeColor (Get-ShadeK $sx $sy $World)))
        }
    }
    # The corners: outside the arc is the shadow, the arc's own pixel a blend.
    $rad = $r.Radius
    foreach ($c in @(@($x0, $y0, 1, 1), @(($x1 - 1), $y0, -1, 1), @($x0, ($y1 - 1), 1, -1), @(($x1 - 1), ($y1 - 1), -1, -1))) {
        $cx = $c[0] + $c[2] * $rad; $cy = $c[1] + $c[3] * $rad
        for ($i = 0; $i -le $rad; $i++) { for ($j = 0; $j -le $rad; $j++) {
            $sx = $c[0] + $c[2] * $i; $sy = $c[1] + $c[3] * $j
            $d = [math]::Sqrt(($sx - $cx) * ($sx - $cx) + ($sy - $cy) * ($sy - $cy))
            if ($d -le $rad - 1) { continue }
            $sc = Get-ShadeColor $r.Shade
            $fx = $sx + $ox; $fy = $sy + $oy
            if ($fx -lt 0 -or $fy -lt 0 -or $fx -ge $F.W -or $fy -ge $F.H) { continue }
            if ($d -gt $rad) { $F.Set($fx, $fy, $sc) }
            else {
                $o = $F.At($fx, $fy); $m = 0
                foreach ($sh in 16, 8, 0) { $m = $m -bor ([int]((((($o -shr $sh) -band 255) + (($sc -shr $sh) -band 255)) / 2)) -shl $sh) }
                $F.Set($fx, $fy, $m)
            }
        } }
    }
}

# One card into frame $f at the pane's rect (screen) offset by the capture;
# -Grid sizes the GRID for another rect (a stale frame).
function Draw-Card($f, $cap, $pane, [int]$Index, $Grid) {
    if (-not $Grid) { $Grid = $pane }
    $c = Get-FrameLabCardColors -Index $Index
    $px = $pane.X - $cap.X; $py = $pane.Y - $cap.Y
    if ($script:PaneTheme -eq 'glass') { Fill-GlassPadding $f $cap $pane }
    else { $f.Fill((New-ScoreBox $px $py ($px + $pane.W) ($py + $pane.H)), $Pad) }
    $cols = [math]::Floor(($Grid.W - 2 * $PadPx) / $CellW)
    $rows = [math]::Floor(($Grid.H - 2 * $PadPx) / $CellH)
    $gx = $px + $PadPx; $gy = $py + $PadPx
    $gw = $cols * $CellW; $gh = $rows * $CellH
    $f.Fill((New-ScoreBox $gx $gy ($gx + $gw) ($gy + $gh)), $c.Ring)
    $f.Fill((New-ScoreBox ($gx + $CellW) ($gy + $CellH) ($gx + $gw - $CellW) ($gy + $gh - $CellH)), $c.Bg)
    $s = Get-FrameLabGlyphScale -Cols $cols -Rows $rows -Scale 2
    if ($s -gt 0) {
        $mask = $script:FrameLabDigits[[string]$Index]
        for ($mr = 0; $mr -lt 5; $mr++) { for ($mc = 0; $mc -lt 3; $mc++) {
            if ($mask[$mr][$mc] -ne '#') { continue }
            $x = $gx + ($script:FrameLabGlyphCol + $mc * 2 * $s) * $CellW
            $y = $gy + ($script:FrameLabGlyphRow + $mr * $s) * $CellH
            $f.Fill((New-ScoreBox $x $y ($x + 2 * $s * $CellW) ($y + $s * $CellH)), $c.Glyph)
        } }
    }
    if ($script:PaneTheme) { Add-PaneCardChrome $f $cap $pane }
}

# T4325: the elevated and glass pane cards (section N). Each pane is a card
# with a 1 px border just outside its rect (left, right, bottom; the chrome is
# above it) and rounded bottom corners: outside the arc the window background
# behind the card - a gradient - shows inside the pane rect, and the arc's
# edge is the border blended into it (the 2026-12-12 still: 0x3D4148 over
# 0x1F3748..0x152D40). Glass also tints the padding by screen position
# (Fill-GlassPadding; 0x1D2731..0x20364A on the still).
$script:PaneTheme = ''
$CardBorder = 0x3D4148
$CardRadius = 10
function Get-CardBehind([int]$X, [int]$Y) { 0x152F42 + 0x010101 * ((($X + $Y) % 24 + 24) % 24) }
function Get-GlassTint([int]$X, [int]$Y) {
    $k = [math]::Min(30, [math]::Max(0, [math]::Floor(($X - $WinX) / 64) + [math]::Floor(($Y - $WinY) / 32)))
    ((0x1D + [math]::Floor($k / 8)) -shl 16) -bor ((0x26 + $k) -shl 8) -bor (0x31 + [math]::Floor(3 * $k / 4))
}
function Fill-GlassPadding($f, $cap, $pane) {
    for ($by = [math]::Floor(($pane.Y - $WinY) / 32) * 32 + $WinY; $by -lt $pane.Y + $pane.H; $by += 32) {
        for ($bx = [math]::Floor(($pane.X - $WinX) / 64) * 64 + $WinX; $bx -lt $pane.X + $pane.W; $bx += 64) {
            $x0 = [math]::Max($bx, $pane.X); $y0 = [math]::Max($by, $pane.Y)
            $x1 = [math]::Min($bx + 64, $pane.X + $pane.W); $y1 = [math]::Min($by + 32, $pane.Y + $pane.H)
            $f.Fill((New-ScoreBox ($x0 - $cap.X) ($y0 - $cap.Y) ($x1 - $cap.X) ($y1 - $cap.Y)), (Get-GlassTint $x0 $y0))
        }
    }
}
function Get-Mix([int]$A, [int]$B) {
    $m = 0
    foreach ($sh in 16, 8, 0) { $m = $m -bor ([int][math]::Floor(((($A -shr $sh) -band 255) + (($B -shr $sh) -band 255)) / 2) -shl $sh) }
    return $m
}
function Add-PaneCardChrome($f, $cap, $pane) {
    $ox = -$cap.X; $oy = -$cap.Y
    $l = $pane.X - 1; $r = $pane.X + $pane.W; $b = $pane.Y + $pane.H
    $f.Fill((New-ScoreBox ($l + $ox) ($pane.Y + $oy) ($l + 1 + $ox) ($b + 1 + $oy)), $CardBorder)
    $f.Fill((New-ScoreBox ($r + $ox) ($pane.Y + $oy) ($r + 1 + $ox) ($b + 1 + $oy)), $CardBorder)
    $f.Fill((New-ScoreBox ($l + $ox) ($b + $oy) ($r + 1 + $ox) ($b + 1 + $oy)), $CardBorder)
    $rad = $CardRadius
    foreach ($cn in @(@(($l + $rad), 1), @(($r - $rad), -1))) {
        $cx = $cn[0]; $sx = $cn[1]; $cy = $b - $rad
        for ($i = 0; $i -le $rad; $i++) { for ($j = 0; $j -le $rad; $j++) {
            $x = $cx - $sx * $i; $y = $cy + $j
            $d = [math]::Sqrt($i * $i + $j * $j)
            $behind = Get-CardBehind $x $y
            if ($d -gt $rad + 0.5) { $f.Set($x + $ox, $y + $oy, $behind) }
            elseif ($d -gt $rad - 0.5) { $f.Set($x + $ox, $y + $oy, (Get-Mix $CardBorder $behind)) }
            elseif ($d -gt $rad - 1.5) { $f.Set($x + $ox, $y + $oy, $CardBorder) }
        } }
    }
}

# A whole frame of the capture rect. -Plant: B2 (grids sized for -Prev) /
# NoBackdrop / DivIsCard (the dividers drawn in card 1's Bg) / BannerOver
# (this world's banner painted over -Prev's panes, which never moved) /
# PadChrome (the chrome painted in the padding colour).
function New-WorldFrame($World, $Cap, [string]$Plant = '', $Prev) {
    $f = New-Object FsFrame ([int]$Cap.W), ([int]$Cap.H)
    $f.Fill((New-ScoreBox 0 0 $Cap.W $Cap.H), $(if ($Plant -eq 'NoBackdrop') { $Chrome } else { $Backdrop }))
    $ox = -$Cap.X; $oy = -$Cap.Y
    $f.Fill((New-ScoreBox ($World.WX + $ox) ($World.WY + $oy) ($World.WX + $World.W + $ox) ($World.WY + $World.H + $oy)), $(if ($Plant -eq 'PadChrome') { $Pad } else { $Chrome }))
    $dc = $(if ($Plant -eq 'DivIsCard') { (Get-FrameLabCardColors -Index 1).Bg } else { $DivCol })
    $f.Fill((New-ScoreBox ($World.X0 + $ox) ($World.Y0 + $oy) ($World.X1 + $ox) ($World.Y1 + $oy)), $dc)
    if ($World.SbW -gt 0) {
        $f.Fill((New-ScoreBox ($World.WX + $ox) ($World.Y0 + $oy) ($World.X0 - 2 + $ox) ($World.Y1 + $oy)), $SbBg)
        $f.Fill((New-ScoreBox ($World.X0 - 2 + $ox) ($World.Y0 + $oy) ($World.X0 + $ox) ($World.Y1 + $oy)), $SbEdge)
        # T4299: the elevated/glass sidebar - a card of its own, a gradient
        # across its width, its 1 px right border a different colour in each
        # third of its height (the live still: 0x3D4148, 0x725E2F, 0x31353D
        # on the three scan rows), right against the pane.
        if ($script:SbFramed) {
            for ($x = $World.WX; $x -lt $World.X0 - 1; $x++) {
                $k = ($x - $World.WX) % 24
                $f.Fill((New-ScoreBox ($x + $ox) ($World.Y0 + $oy) ($x + 1 + $ox) ($World.Y1 + $oy)), (0x152F42 + 0x010101 * $k))
            }
            $third = [math]::Floor(($World.Y1 - $World.Y0) / 3)
            $bc = @(0x3D4148, 0x725E2F, 0x31353D)
            for ($j = 0; $j -lt 3; $j++) {
                $ya = $World.Y0 + $j * $third; $yb = $(if ($j -eq 2) { $World.Y1 } else { $ya + $third })
                $f.Fill((New-ScoreBox ($World.X0 - 1 + $ox) ($ya + $oy) ($World.X0 + $ox) ($yb + $oy)), $bc[$j])
            }
        }
    }
    $drawn = $(if ($Plant -eq 'BannerOver' -and $Prev) { $Prev } else { $World })
    for ($i = 0; $i -lt $drawn.Panes.Count; $i++) {
        $p = $drawn.Panes[$i]
        $grid = $(if ($Plant -eq 'B2' -and $Prev) { $Prev.Panes[$i] } else { $null })
        Draw-Card $f $Cap $p $p.Index $grid
    }
    if ($World.Banner) {
        $b = $World.Banner
        $f.Fill((New-ScoreBox ($b.X + $ox) ($b.Y + $oy) ($b.X + $b.W + $ox) ($b.Y + $b.H + $oy)), $BannerCol)
    }
    if ($script:Restored -and $Plant -ne 'NoBackdrop') { Add-RestoredChrome $f $World $Cap }
    return $f
}

# Build the spec + scene for an interaction at world $w0 (the still frame).
function New-TestCell([string]$Interaction, $W0, [hashtable]$GArgs = @{}) {
    $geo = Get-WorldGeometry $W0
    $g = Get-FrameLabGesture -Name $Interaction -Geometry $geo @GArgs
    $spec = New-FrameLabCellSceneSpec -Interaction $Interaction -Geometry $geo -CaptureRect $g.CaptureRect
    $still = New-WorldFrame $W0 $g.CaptureRect
    $scene = New-FrameLabCellScene -Spec $spec -Still $still -Flash @($Chrome)
    [pscustomobject]@{ Geometry = $geo; Gesture = $g; Spec = $spec; Scene = $scene; Cap = $g.CaptureRect }
}

function Get-Anchors($Spec, [string]$Card) { (@($Spec.Cards | Where-Object { $_.Name -eq $Card })[0].Anchor | ForEach-Object { if ($_) { $_ } else { '-' } }) -join ' ' }

# Score a drag: $worlds frame by frame; returns the records and every
# frame whose tracked edges are not where each was drawn.
function Invoke-TestDrag($T, $Worlds, [hashtable]$Plants = @{}, [scriptblock]$Want) {
    $sc = $T.Scene.Scorer
    $recs = @(); $bad = @()
    for ($i = 0; $i -lt $Worlds.Count; $i++) {
        $p = $(if ($Plants.ContainsKey($i)) { $Plants[$i] } else { '' })
        $f = New-WorldFrame $Worlds[$i] $T.Cap $p $Worlds[[math]::Max(0, $i - 1)]
        $r = $sc.ScoreFrame($f, $i, [long]$i * 83333)
        $recs += $r
        foreach ($kv in (& $Want $Worlds[$i]).GetEnumerator()) {
            $k = $sc.EdgeIndex($kv.Key)
            if ($r.Edges[$k] -ne $kv.Value) { $bad += "#${i} $($kv.Key)=$($r.Edges[$k]) want $($kv.Value)" }
        }
    }
    $dirty = @(for ($i = 0; $i -lt $recs.Count; $i++) { if (-not $Plants.ContainsKey($i) -and $recs[$i].Failing) { "#${i}: $(($recs[$i].Findings | Select-Object -First 2) -join '; ')" } })
    [pscustomobject]@{ Records = $recs; EdgeBad = $bad; Dirty = $dirty }
}

try {
    # ---- A. the backdrop colour --------------------------------------------
    'A. the backdrop colour'
    $why = Test-FrameLabBackdropColor -Other @($Chrome, $DivCol)
    Assert ('A1 the default backdrop 0x{0:X6} is at least 32 from every card colour, every forbidden colour and the scene''s chrome' -f $Backdrop) ($why.Count -eq 0) ($why -join '; ')
    $why = Test-FrameLabBackdropColor -Color 0x10F010
    Assert 'A2 negative control: T2394''s synthetic 0x10F010 is refused - 16 from card 4''s ring' ($why.Count -gt 0 -and ($why -join ' ') -match 'card 4 Ring') ($why -join '; ')
    $why = Test-FrameLabBackdropColor -Color (Get-FrameLabCardColors -Index 3).Bg
    Assert 'A3 negative control: a card''s own Bg is refused, naming the card' ($why.Count -gt 0 -and ($why -join ' ') -match 'card 3 Bg') ($why -join '; ')

    # ---- B. the spec from geometry -----------------------------------------
    ''
    'B. which edges exist, and which side rides which'
    $w1 = Get-World 900 600
    $t = New-TestCell 'frame-right' $w1
    $names = ($t.Spec.Edges.Name | Sort-Object) -join ','
    Assert 'B1 frame-right, 1 pane: only window-right exists (no backdrop below a capture that ends at the window''s bottom), and the card''s R rides it' (
        $names -eq 'window-right' -and (Get-Anchors $t.Spec 'P1') -eq '- - window-right -' -and $t.Spec.Unsupported.Count -eq 0) "edges=$names anchors=$(Get-Anchors $t.Spec 'P1')"

    $w4 = Get-World 1000 700 2 2
    $t4 = New-TestCell 'frame-corner' $w4
    $names = ($t4.Spec.Edges.Name | Sort-Object) -join ','
    $a = @('P1', 'P2', 'P3', 'P4' | ForEach-Object { "$_=$(Get-Anchors $t4.Spec $_)" }) -join ' | '
    Assert 'B2 frame-corner, 2x2: both window edges plus a divider edge per pane with a right or lower neighbour, every inner side riding one' (
        $names -eq 'h:P1,h:P2,v:P1,v:P3,window-bottom,window-right' -and
        $a -eq 'P1=- - v:P1 h:P1 | P2=v:P1 - window-right h:P2 | P3=- h:P1 v:P3 window-bottom | P4=v:P3 h:P2 window-right window-bottom') "edges=$names | $a"

    $w2 = Get-World 1000 600 2 1
    $t2 = New-TestCell 'divider' $w2
    $names = ($t2.Spec.Edges.Name | Sort-Object) -join ','
    Assert 'B3 divider, 2 panes: the grabbed divider is named ''divider'' (the gesture''s Track), and no window edge exists in a capture that is the window' (
        $names -eq 'divider' -and (Get-Anchors $t2.Spec 'P1') -eq '- - divider -' -and (Get-Anchors $t2.Spec 'P2') -eq 'divider - - -' -and $t2.Gesture.Track -eq 'divider') "edges=$names P1=$(Get-Anchors $t2.Spec 'P1') P2=$(Get-Anchors $t2.Spec 'P2')"

    $ws = Get-World 900 600 1 1 160
    $tsb = New-TestCell 'sidebar-edge' $ws
    $names = ($tsb.Spec.Edges.Name | Sort-Object) -join ','
    Assert 'B4 sidebar-edge: the sidebar edge exists and the first column''s L rides it' (
        $names -eq 'sidebar-edge' -and (Get-Anchors $tsb.Spec 'P1') -eq 'sidebar-edge - - -') "edges=$names P1=$(Get-Anchors $tsb.Spec 'P1')"

    $w9 = Get-World 1200 900 3 3
    $t9 = New-TestCell 'frame-bottom' $w9
    $nv = @($t9.Spec.Edges | Where-Object { $_.Name -like 'v:*' }).Count; $nh = @($t9.Spec.Edges | Where-Object { $_.Name -like 'h:*' }).Count
    Assert 'B5 frame-bottom, 3x3: six vertical and six horizontal divider edges, window-bottom and no window-right' (
        $nv -eq 6 -and $nh -eq 6 -and @($t9.Spec.Edges.Name) -contains 'window-bottom' -and @($t9.Spec.Edges.Name) -notcontains 'window-right') "v=$nv h=$nh edges=$($t9.Spec.Edges.Name -join ',')"

    # T2727: every catalogued interaction has a scene - none is refused as
    # "not modelled" - and a name that is not catalogued still is.
    $cat = @(Get-FrameLabInteractions | ForEach-Object { $_.Name })
    $none = @($cat | Where-Object { $_ -notin $script:FrameLabSceneSupported })
    $geo = Get-WorldGeometry $w1 $Monitor 'P1'
    $msgs = @(foreach ($n in $cat) {
        $sp = New-FrameLabCellSceneSpec -Interaction $n -Geometry $geo -CaptureRect $t.Cap
        $u = @($sp.Unsupported | Where-Object { $_ -match 'not modelled' })
        if ($u.Count) { "${n}: $($u -join '; ')" }
    })
    $bogus = New-FrameLabCellSceneSpec -Interaction 'no-such-gesture' -Geometry $geo -CaptureRect $t.Cap
    Assert "B6 the Unsupported list is empty for the catalogue: all $($cat.Count) interactions have a scene, and an uncatalogued name is still refused" (
        $cat.Count -ge 13 -and $none.Count -eq 0 -and $msgs.Count -eq 0 -and ($bogus.Unsupported -join ' ') -match 'not modelled') "unscened=$($none -join ',') $($msgs -join ' | ') bogus=$($bogus.Unsupported -join ';')"

    # ---- C. calibrate and score a drag --------------------------------------
    ''
    'C. calibration on the still frame, then the drag frame by frame'
    Assert 'C1 every cell above calibrates on its still frame (1, 2x2, divider, sidebar, 3x3)' (
        $t.Scene.Ok -and $t4.Scene.Ok -and $t2.Scene.Ok -and $tsb.Scene.Ok -and $t9.Scene.Ok) (
        "1:$($t.Scene.Reasons -join ';') 4:$($t4.Scene.Reasons -join ';') 2:$($t2.Scene.Reasons -join ';') sb:$($tsb.Scene.Reasons -join ';') 9:$($t9.Scene.Reasons -join ';')")
    $c1 = $t.Scene.Scorer.Cards[0]
    Assert 'C2 calibration measured the cell size and padding the cards were drawn with, and the border between pane and window edge (-1)' (
        $c1.CellW -eq $CellW -and $c1.CellH -eq $CellH -and $c1.PadL -eq $PadPx -and $c1.Offset[2] -eq -1) "cell $($c1.CellW)x$($c1.CellH) pad $($c1.PadL) offsets $($c1.Offset -join ',')"

    if ($t.Scene.Ok) {
        $worlds = @(0..20 | ForEach-Object { Get-World (900 + 12 * $_) 600 })
        $d = Invoke-TestDrag $t $worlds @{ 9 = 'B2' } { param($w) @{ 'window-right' = $w.W } }
        $on = @(for ($i = 0; $i -lt $d.Records.Count; $i++) { if ($d.Records[$i].Failing) { $i } })
        Assert 'C3 frame-right drag, 1 pane: 20 clean frames clean, window-right where drawn on all 21, the stale frame (#9) the only failing one, as B2' (
            $d.Dirty.Count -eq 0 -and $d.EdgeBad.Count -eq 0 -and ($on -join ',') -eq '9' -and $d.Records[9].Classes() -match 'B2') "dirty=$($d.Dirty -join ' | ') edges=$($d.EdgeBad | Select-Object -First 3) failing=$($on -join ',') #9=$($d.Records[9].Classes())"
    }
    if ($t4.Scene.Ok) {
        $worlds = @(0..16 | ForEach-Object { Get-World (1000 + 15 * $_) (700 + 15 * $_) 2 2 })
        $d = Invoke-TestDrag $t4 $worlds @{} { param($w) @{ 'window-right' = $w.W; 'window-bottom' = $w.H; 'v:P1' = $w.Panes[0].X + $w.Panes[0].W - $t4.Cap.X } }
        Assert 'C4 frame-corner drag, 2x2: the inner dividers move with the window, and every frame still scores clean with every edge where drawn' (
            $d.Dirty.Count -eq 0 -and $d.EdgeBad.Count -eq 0 -and ($worlds[16].DivX - $worlds[0].DivX) -gt 50) "moved=$($worlds[16].DivX - $worlds[0].DivX) dirty=$($d.Dirty | Select-Object -First 2) edges=$($d.EdgeBad | Select-Object -First 3)"
    }
    if ($t2.Scene.Ok) {
        $x0 = $w2.DivX
        $worlds = @(0..12 | ForEach-Object { Get-World 1000 600 2 1 0 ($x0 + 20 * $_) })
        $d = Invoke-TestDrag $t2 $worlds @{} { param($w) @{ 'divider' = $w.DivX - $t2.Cap.X } }
        Assert 'C5 divider drag, 2 panes: both cards follow the divider and every frame scores clean' ($d.Dirty.Count -eq 0 -and $d.EdgeBad.Count -eq 0) "dirty=$($d.Dirty | Select-Object -First 2) edges=$($d.EdgeBad | Select-Object -First 3)"
    }
    if ($tsb.Scene.Ok) {
        $worlds = @(0..12 | ForEach-Object { Get-World 900 600 1 1 (160 + 20 * $_) })
        $d = Invoke-TestDrag $tsb $worlds @{} { param($w) @{ 'sidebar-edge' = $w.X0 - $tsb.Cap.X } }
        Assert 'C6 sidebar-edge drag: the pane follows the sidebar edge and every frame scores clean' ($d.Dirty.Count -eq 0 -and $d.EdgeBad.Count -eq 0) "dirty=$($d.Dirty | Select-Object -First 2) edges=$($d.EdgeBad | Select-Object -First 3)"
    }

    # ---- D. refusals --------------------------------------------------------
    ''
    'D. a scene that cannot be read is refused, and the cell reads incomplete'
    $geo = Get-WorldGeometry $w1
    $g = Get-FrameLabGesture -Name 'frame-right' -Geometry $geo
    $sp = New-FrameLabCellSceneSpec -Interaction 'frame-right' -Geometry $geo -CaptureRect $g.CaptureRect
    $r = New-FrameLabCellScene -Spec $sp -Still (New-WorldFrame $w1 $g.CaptureRect 'NoBackdrop')
    Assert 'D1 the backdrop missing: calibration refuses, naming window-right as not located' (
        -not $r.Ok -and -not $r.Scorer -and ($r.Reasons -join ' ') -match 'window-right not located') ($r.Reasons -join '; ')

    $geo2 = Get-WorldGeometry $w2
    $g2 = Get-FrameLabGesture -Name 'divider' -Geometry $geo2
    $sp2 = New-FrameLabCellSceneSpec -Interaction 'divider' -Geometry $geo2 -CaptureRect $g2.CaptureRect
    $r = New-FrameLabCellScene -Spec $sp2 -Still (New-WorldFrame $w2 $g2.CaptureRect 'DivIsCard')
    Assert 'D2 a divider drawn in a card''s colour is refused before any scan is trusted' (-not $r.Ok -and ($r.Reasons -join ' ') -match 'divider: its colour .* is a card colour') ($r.Reasons -join '; ')

    $played = New-Object System.Collections.ArrayList
    $drv = @{
        Presence = { [pscustomobject]@{ Present = $false; Reason = '' } }
        Launch = { param($Cell) @{ Geometry = (Get-WorldGeometry $w1); Close = { } } }
        Scene = { param($Cell, $L, $G)
            $s = New-FrameLabCellSceneSpec -Interaction $Cell.Interaction -Geometry $L.Geometry -CaptureRect $G.CaptureRect
            New-FrameLabCellScene -Spec $s -Still (New-WorldFrame $w1 $G.CaptureRect 'NoBackdrop') }
        StartCapture = { param($Rect, $Dup, $Scorer) [void]$played.Add('capture'); 1 }
        StopCapture = { param($S) @{ Stats = @{ SlotGaps = 0 }; Account = $null; Timeline = @() } }
        Play = { param($P) [void]$played.Add('play'); [pscustomobject]@{ Skipped = $false; Aborted = $false } }
        Score = { param($C, $F, $G, $P, $S) @{ BleedFrames = 0; MotionMisses = @() } }
    }
    $cell = @(Get-FrameLabMatrix -Interaction frame-right -Panes 1 -Theme flat -Dpi 100 -Sidebar hidden -StallMs 0)[0]
    $res = Invoke-FrameLabCell -Cell $cell -Driver $drv
    Assert 'D3 through Invoke-FrameLabCell: the refusal is the verdict - incomplete, its reasons prefixed scene: - and nothing was captured or played' (
        $res.Verdict.Verdict -eq 'incomplete' -and ($res.Verdict.Reasons -join ' ') -match '^scene: .*window-right' -and $played.Count -eq 0) "verdict=$($res.Verdict.Verdict) reasons=$($res.Verdict.Reasons -join '; ') played=$($played -join ',')"

    $seen = New-Object System.Collections.ArrayList
    $drv.Scene = { param($Cell, $L, $G) [pscustomobject]@{ Ok = $true; Scorer = 'the-scorer'; Reasons = @(); Delta = @{} } }
    $drv.StartCapture = { param($Rect, $Dup, $Scorer) [void]$seen.Add("dup=$Dup scorer=$Scorer"); 1 }
    $drv.StopCapture = { param($S) @{ Stats = @{ SlotGaps = 0 }; Account = [pscustomobject]@{ Skipped = 0 }; Timeline = @() } }
    $drv.Score = { param($C, $F, $G, $P, $S) [void]$seen.Add("score scene=$($S.Scorer)"); @{ BleedFrames = 0; MotionMisses = @() } }
    $res = Invoke-FrameLabCell -Cell $cell -Driver $drv
    Assert 'D4 an Ok scene: its scorer rides the measurement capture only, and Score is handed the scene' (
        $res.Verdict.Verdict -eq 'pass' -and ($seen -join ' | ') -eq 'dup=False scorer=the-scorer | score scene=the-scorer | dup=True scorer=') "verdict=$($res.Verdict.Verdict) seen=$($seen -join ' | ')"

    # ---- E. the score bridge -----------------------------------------------
    ''
    'E. from the scorer''s records to the cell''s numbers'
    $F = 10000000; $hz = 120; $per = [long]($F / $hz)
    $t = New-TestCell 'frame-right' $w1
    $sc = $t.Scene.Scorer
    $g = $t.Gesture
    # Pointer stamps on the capture clock: the path as planned, sent on time.
    $base = 50 * $F
    $stamps = @($g.Path | ForEach-Object { [pscustomobject]@{ SentQpc = $base + $_.OffsetTicks; X = $_.X; Y = $_.Y } })
    $played = [pscustomobject]@{ Stamps = $stamps; Skipped = $false; Aborted = $false }
    # One frame per refresh across the whole path, the window's right edge at
    # the pointer minus the grab (a perfect follower), one stale frame, and a
    # superseded frame that bleeds and must not count.
    $end = $stamps[-1].SentQpc
    $timeline = @(); $k = 0; $si = 0
    $grabX = $stamps[0].X - ($WinX + 900)
    for ($q = $base; $q -le $end; $q += $per) {
        while ($si + 1 -lt $stamps.Count -and $stamps[$si + 1].SentQpc -le $q) { $si++ }
        $wpx = $stamps[$si].X - $grabX - $WinX
        $plant = $(if ($k -eq 40) { 'B2' } elseif ($k -eq 41) { 'NoBackdrop' } else { '' })
        $prevW = Get-World ([math]::Max(900, $wpx - 30)) 600
        $fr = New-WorldFrame (Get-World $wpx 600) $t.Cap $plant $prevW
        [void]$sc.ScoreFrame($fr, $k, $q)
        $timeline += [pscustomobject]@{ Index = $k; Superseded = ($k -eq 41) }
        $k++
    }
    $capture = [pscustomobject]@{ Stats = [pscustomobject]@{ QpcFrequency = $F; RefreshHz = $hz }; Timeline = $timeline }
    $s = Get-FrameLabSceneScore -Scorer $sc -Capture $capture -Gesture $g -Played $played -Delta $t.Scene.Delta
    Assert "E1 bleed: of $k frames the stale one (#40) is the only bleed frame counted - the superseded one (#41, no backdrop) is never on screen" (
        $s.BleedFrames -eq 1 -and $s.Frames[0].Index -eq 40 -and $s.Frames[0].Classes -match 'B2' -and $s.Scored -eq ($k - 1)) "bleed=$($s.BleedFrames) frames=$(@($s.Frames | ForEach-Object { "$($_.Index):$($_.Classes)" }) -join ',') scored=$($s.Scored)"
    $m = $s.Motion
    Assert 'E2 motion: measured on the pointer''s clock, a perfect follower advances on every due refresh and meets every target' (
        $null -ne $m -and $m.Due -gt 50 -and $s.MotionMisses.Count -eq 0) "$(if ($m) { "due=$($m.Due) adv=$($m.AdvanceRate) stall=$($m.LongestStall) lagp95=$($m.LagP95) rev=$($m.Reversals)" }) misses=$($s.MotionMisses -join '; ')"
    Assert 'E3 the still-frame delta for window-right (the pane''s border) is what the geometry and the backdrop scan disagree by: 0' (
        $t.Scene.Delta['window-right'] -eq 0) "delta=$($t.Scene.Delta['window-right'])"
    $gb = $g.PSObject.Copy(); $gb.Axis = 'none'
    $s2 = Get-FrameLabSceneScore -Scorer $sc -Capture $capture -Gesture $gb -Played $played
    Assert 'E4 a bleed-only gesture gets bleed and no motion' ($null -eq $s2.Motion -and $s2.BleedFrames -eq 1 -and $s2.MotionMisses.Count -eq 0) "motion=$($s2.Motion) bleed=$($s2.BleedFrames)"

    # ---- F. the backdrop window, on the test desktop -------------------------
    ''
    'F. the backdrop window (background test desktop: nothing reaches the user)'
    . (Join-Path $PSScriptRoot 'lib\TestDesktop.ps1')
    $td = New-TestDesktop
    $app = $null; $bd = $null
    try {
        $app = Show-FrameLabBackdrop -Rect @{ X = 300; Y = 200; W = 400; H = 300 } -Color 0x2060A0 -Desktop $td.Name
        $bd = Show-FrameLabBackdrop -Rect @{ X = 250; Y = 150; W = 700; H = 450 } -Below $app.Hwnd -Desktop $td.Name
        $ex = [GflBackdrop]::ExStyle($bd.Hwnd)
        $rect = [GflBackdrop]::Rect($bd.Hwnd) -join ','
        Assert 'F1 it is a visible borderless popup at exactly the rect asked for' (
            [GflBackdrop]::Visible($bd.Hwnd) -and (([GflBackdrop]::Style($bd.Hwnd) -band 0x80000000) -ne 0) -and $rect -eq '250,150,700,450') "visible=$([GflBackdrop]::Visible($bd.Hwnd)) rect=$rect"
        Assert 'F2 never activated, never topmost, not in the taskbar (WS_EX_NOACTIVATE + TOOLWINDOW, no TOPMOST)' (
            ($ex -band 0x08000000) -and ($ex -band 0x80) -and -not ($ex -band 0x8)) ('exstyle=0x{0:X8}' -f $ex)
        Assert 'F3 it sits directly below the window it backs' ([GflBackdrop]::Below($app.Hwnd) -eq $bd.Hwnd) "below(app)=$([GflBackdrop]::Below($app.Hwnd)) backdrop=$($bd.Hwnd)"
        $pxs = @($bd.PrintPixel(0, 0), $bd.PrintPixel(350, 225), $bd.PrintPixel(699, 449)) | ForEach-Object { '0x{0:X6}' -f $_ }
        Assert ('F4 it paints exactly its colour (0x{0:X6}) corner to corner' -f $Backdrop) (@($pxs | Where-Object { $_ -ne ('0x{0:X6}' -f $Backdrop) }).Count -eq 0) ($pxs -join ',')
        $h = $bd.Hwnd
        $bd.Dispose(); $bd = $null
        Assert 'F5 Dispose closes it' (-not [GflBackdrop]::Visible($h)) ''
    } finally {
        if ($bd) { $bd.Dispose() }
        if ($app) { $app.Dispose() }
        Remove-TestDesktop
    }

    # ---- G. window-moving cells (T2398) ---------------------------------------
    ''
    'G. caption-dblclick / aero-snap / maximize-button: the window moves as a whole'
    $MonG = @{ X = 0; Y = 0; W = 1400; H = 900 }
    function New-MovingCell([string]$Interaction, $W0, $WMax, [switch]$MaxIsRestored) {
        $geo = Get-WorldGeometry $W0 $MonG
        if ($Interaction -eq 'maximize-button') {
            # A trigger: the plan, not a pointer path, says what is captured.
            $geo.MaximizeButton = @{ X = $W0.WX + $W0.W - 69; Y = $W0.WY + 10 }
            $g = Get-FrameLabTrigger -Name $Interaction -Geometry $geo
        } else { $g = Get-FrameLabGesture -Name $Interaction -Geometry $geo }
        $spec = New-FrameLabCellSceneSpec -Interaction $Interaction -Geometry $geo -CaptureRect $g.CaptureRect
        $a = @{ Spec = $spec; Still = (New-WorldFrame $W0 $g.CaptureRect); Flash = @($Chrome) }
        if ($WMax) { $a.MaximizedStill = New-WorldFrame $WMax $g.CaptureRect }
        if ($MaxIsRestored) { $a.MaximizedStill = New-WorldFrame $W0 $g.CaptureRect }
        [pscustomobject]@{ Geometry = $geo; Gesture = $g; Spec = $spec; Scene = (New-FrameLabCellScene @a); Cap = $g.CaptureRect }
    }
    $wantWin = { param($w) $h = @{ 'window-left' = $w.WX; 'window-top' = $w.WY; 'window-right' = $w.WX + $w.W; 'window-bottom' = $w.WY + $w.H }
        if ($w.Panes.Count -gt 1) { $h['v:P1'] = $w.Panes[0].X + $w.Panes[0].W }
        $h }
    $r2 = Get-World 800 500 2 1
    # Maximized: the whole work area, no border, and a caption 4 px shorter.
    $m2 = Get-World 1400 900 2 1 -WX 0 -WY 0 -Border 0 -Tab ($TabH - 4)
    $tc = New-MovingCell 'caption-dblclick' $r2 $m2
    $names = ($tc.Spec.Edges.Name | Sort-Object) -join ','
    $opens = (@($tc.Spec.Edges | Where-Object { $_.Open }).Name | Sort-Object) -join ','
    $dv = @($tc.Spec.Edges | Where-Object { $_.Name -eq 'v:P1' })[0]
    Assert 'G1 the spec: all four window edges, every one Open; the divider carried over the window''s left..right / top..bottom; every card side that touches no divider rides its window edge; the cell maximizes' (
        $names -eq 'v:P1,window-bottom,window-left,window-right,window-top' -and $opens -eq 'window-bottom,window-left,window-right,window-top' -and
        "$($dv.CarryX)/$($dv.CarryX2)/$($dv.CarryY)/$($dv.CarryY2)" -eq 'window-left/window-right/window-top/window-bottom' -and
        (Get-Anchors $tc.Spec 'P1') -eq 'window-left window-top v:P1 window-bottom' -and (Get-Anchors $tc.Spec 'P2') -eq 'v:P1 window-top window-right window-bottom' -and
        $tc.Spec.Maximizes -and $tc.Spec.Unsupported.Count -eq 0 -and "$($tc.Cap.X),$($tc.Cap.Y),$($tc.Cap.W),$($tc.Cap.H)" -eq '0,0,1400,900') (
        "edges=$names open=$opens carry=$($dv.CarryX)/$($dv.CarryX2)/$($dv.CarryY)/$($dv.CarryY2) P1=$(Get-Anchors $tc.Spec 'P1') P2=$(Get-Anchors $tc.Spec 'P2') unsup=$($tc.Spec.Unsupported -join ';')")
    $c1 = $(if ($tc.Scene.Ok) { $tc.Scene.Scorer.Cards[0] })
    Assert 'G2 calibrated on both stills: the maximized offsets lose the border (bottom -1 -> 0) and the 4 px of caption (top 30 -> 26)' (
        $tc.Scene.Ok -and $tc.Scene.Scorer.MaxCalibrated -and $c1.Offset[3] -eq -1 -and $c1.OffsetMax[3] -eq 0 -and $c1.Offset[1] -eq $TabH -and $c1.OffsetMax[1] -eq ($TabH - 4)) (
        "ok=$($tc.Scene.Ok) reasons=$($tc.Scene.Reasons -join '; ') $(if ($c1) { "off=$($c1.Offset -join ',') max=$($c1.OffsetMax -join ',')" })")
    if ($tc.Scene.Ok) {
        $worlds = @($r2, $r2, $m2, $m2, $m2, $m2, $r2, $r2)
        $d = Invoke-TestDrag $tc $worlds @{ 2 = 'B2' } $wantWin
        $on = @(for ($i = 0; $i -lt $d.Records.Count; $i++) { if ($d.Records[$i].Failing) { $i } })
        $mx = @(for ($i = 0; $i -lt $d.Records.Count; $i++) { if ($d.Records[$i].Maximized) { $i } })
        Assert 'G3 maximize and restore: every frame clean but the planted stale one (#2, the maximized window still drawing the restored grid, B2), every edge where drawn, frames 2-5 read maximized and no other' (
            $d.Dirty.Count -eq 0 -and $d.EdgeBad.Count -eq 0 -and ($on -join ',') -eq '2' -and $d.Records[2].Classes() -match 'B2' -and ($mx -join ',') -eq '2,3,4,5') (
            "dirty=$($d.Dirty | Select-Object -First 2) edges=$($d.EdgeBad | Select-Object -First 3) failing=$($on -join ',') #2=$($d.Records[2].Classes()) maximized=$($mx -join ',')")
        $timeline = @(0..7 | ForEach-Object { [pscustomobject]@{ Index = $_; Superseded = $false } })
        $capture = [pscustomobject]@{ Stats = [pscustomobject]@{ QpcFrequency = 10000000; RefreshHz = 120 }; Timeline = $timeline }
        $s = Get-FrameLabSceneScore -Scorer $tc.Scene.Scorer -Capture $capture -Gesture $tc.Gesture -ExpectMaximized
        Assert 'G4 the score bridge counts the maximized frames (4) and a run that did maximize is no miss' ($s.MaximizedFrames -eq 4 -and $s.MotionMisses.Count -eq 0 -and $s.BleedFrames -eq 1) "maxed=$($s.MaximizedFrames) misses=$($s.MotionMisses -join ';') bleed=$($s.BleedFrames)"
    }
    $tq = New-MovingCell 'caption-dblclick' $r2 $m2
    if ($tq.Scene.Ok) {
        foreach ($i in 0..3) { [void]$tq.Scene.Scorer.ScoreFrame((New-WorldFrame $r2 $tq.Cap), $i, [long]$i * 83333) }
        $timeline = @(0..3 | ForEach-Object { [pscustomobject]@{ Index = $_; Superseded = $false } })
        $capture = [pscustomobject]@{ Stats = [pscustomobject]@{ QpcFrequency = 10000000; RefreshHz = 120 }; Timeline = $timeline }
        $s = Get-FrameLabSceneScore -Scorer $tq.Scene.Scorer -Capture $capture -Gesture $tq.Gesture -ExpectMaximized
        Assert 'G5 negative control: a maximizing run whose window never maximized is a miss (it fails), not a clean pass over a window that sat still' (
            $s.MaximizedFrames -eq 0 -and $s.BleedFrames -eq 0 -and ($s.MotionMisses -join ' ') -match 'never showed maximized') "maxed=$($s.MaximizedFrames) misses=$($s.MotionMisses -join ';')"
    } else { Assert 'G5 the second caption-dblclick cell calibrates' $false ($tq.Scene.Reasons -join '; ') }

    $r4 = Get-World 800 500 2 2
    $ta = New-MovingCell 'aero-snap' $r4 $null
    Assert 'G6 aero-snap calibrates on the restored still alone (it never maximizes)' ($ta.Scene.Ok -and -not $ta.Spec.Maximizes) ($ta.Scene.Reasons -join '; ')
    if ($ta.Scene.Ok) {
        $worlds = @(250, 200, 150, 100, 50, 0 | ForEach-Object { Get-World 800 500 2 2 -WX $_ })
        $worlds += Get-World 700 900 2 2 -WX 0 -WY 0
        $worlds += Get-World 800 500 2 2 -WX 300
        $d = Invoke-TestDrag $ta $worlds @{} $wantWin
        $mx = @($d.Records | Where-Object { $_.Maximized }).Count
        Assert 'G7 aero-snap: dragged left onto the work area''s edge, snapped (left half, full height, border kept) and dragged off - every frame clean, every edge where drawn, none maximized' (
            $d.Dirty.Count -eq 0 -and $d.EdgeBad.Count -eq 0 -and $mx -eq 0) "dirty=$($d.Dirty | Select-Object -First 2) edges=$($d.EdgeBad | Select-Object -First 3) maximized=$mx"
        # T4291: what the gesture films now - a window WITH a sidebar, grabbed
        # beside it (24 px in), pulled until the pointer is on the edge, so
        # the window overhangs the capture by the grab offset; then snapped
        # (released there) and dragged back off. The sidebar edge never
        # leaves the capture, so it is located on every frame - the old grab
        # (the caption's right third) put it 860 px off and LOC'd 23 frames.
        $rs = Get-World 800 500 1 1 -SbW 200
        $ts = New-MovingCell 'aero-snap' $rs $null
        if ($ts.Scene.Ok) {
            $sw = @(250, 120, 0, -24 | ForEach-Object { Get-World 800 500 1 1 -SbW 200 -WX $_ })
            $sw += Get-World 700 900 1 1 -SbW 200 -WX 0 -WY 0
            $sw += Get-World 800 500 1 1 -SbW 200 -WX 300
            $wantSb = { param($w) @{ 'window-left' = [math]::Max(0, $w.WX); 'window-top' = $w.WY; 'window-right' = $w.WX + $w.W; 'window-bottom' = $w.WY + $w.H; 'sidebar-edge' = $w.X0 } }
            $d = Invoke-TestDrag $ts $sw @{} $wantSb
            Assert 'G7b aero-snap with a sidebar: the window overhanging the left edge by the grab offset, then snapped and dragged off - every frame clean, the sidebar edge located where drawn on every frame (window-left on the boundary while it overhangs)' (
                $d.Dirty.Count -eq 0 -and $d.EdgeBad.Count -eq 0) "dirty=$($d.Dirty | Select-Object -First 2) edges=$($d.EdgeBad | Select-Object -First 3)"
            $old = $ts.Scene.Scorer.ScoreFrame((New-WorldFrame (Get-World 800 500 1 1 -SbW 200 -WX -700) $ts.Cap), 98, 0)
            Assert 'G7c negative control: the old grab''s overhang (the window 700 px off the edge, its sidebar edge with it) fails as LOC on the sidebar edge - the 2026-12-11 run''s 23 frames' (
                $old.Failing -and @($old.Findings | Where-Object { $_.Cls -eq 'LOC' -and $_.Target -match 'sidebar-edge' }).Count -ge 1) "failing=$($old.Failing) $($old.Classes())"
        } else { Assert 'G7b the sidebar aero-snap cell calibrates' $false ($ts.Scene.Reasons -join '; ') }
        $fr = $ta.Scene.Scorer.ScoreFrame((New-WorldFrame $m2 $ta.Cap), 99, 0)
        Assert 'G8 a maximized frame in a scene with no maximized calibration fails as LOC naming why, never scored against the restored offsets as if clean' (
            $fr.Failing -and $fr.Maximized -and (@($fr.Findings | Where-Object { $_.Cls -eq 'LOC' -and $_.Detail -match 'no maximized still' }).Count -eq 1)) "failing=$($fr.Failing) max=$($fr.Maximized) $($fr.Classes())"
    }

    $tn = New-MovingCell 'maximize-button' $r2 $null
    $tr = New-MovingCell 'caption-dblclick' $r2 $null -MaxIsRestored
    Assert 'G9 refusals: a maximizing cell with no maximized still, and one whose "maximized" still shows the restored window, are both refused, saying why' (
        -not $tn.Scene.Ok -and ($tn.Scene.Reasons -join ' ') -match 'no maximized still frame was given' -and
        -not $tr.Scene.Ok -and ($tr.Scene.Reasons -join ' ') -match 'does not show a maximized window') "none: $($tn.Scene.Reasons -join '; ') | restored: $($tr.Scene.Reasons -join '; ')"
    # T4296: the 2026-12-12 live run - the maximized window's own background
    # is the padding's colour (the sidebar gutter there), so the padding grown
    # unbounded ran into it and read 18 px against the restored 3. The
    # maximized pane rects bound it, as the restored still's Limit does.
    $geoP = Get-WorldGeometry $r2 $MonG
    $gP = Get-FrameLabGesture -Name 'caption-dblclick' -Geometry $geoP
    $specP = New-FrameLabCellSceneSpec -Interaction 'caption-dblclick' -Geometry $geoP -CaptureRect $gP.CaptureRect
    $aP = @{ Spec = $specP; Still = (New-WorldFrame $r2 $gP.CaptureRect); Flash = @($Chrome); MaximizedStill = (New-WorldFrame $m2 $gP.CaptureRect 'PadChrome') }
    $mPanes = @($m2.Panes | ForEach-Object { [pscustomobject]@{ Index = $_.Index; X = $_.X; Y = $_.Y; W = $_.W; H = $_.H } })
    $mWide = @($m2.Panes | ForEach-Object { [pscustomobject]@{ Index = $_.Index; X = $_.X; Y = $_.Y - 6; W = $_.W; H = $_.H + 6 } })
    $pUn = New-FrameLabCellScene @aP
    $pOk = New-FrameLabCellScene @aP -MaximizedPanes $mPanes
    $pWide = New-FrameLabCellScene @aP -MaximizedPanes $mWide
    Assert 'G11 the maximized still drawn on a padding-coloured window: unbounded, the padding reads into the window (refused, the live run''s reason); bounded by the maximized panes it calibrates' (
        -not $pUn.Ok -and ($pUn.Reasons -join ' ') -match 'maximized still frame''s padding is' -and $pOk.Ok -and $pOk.Scorer.MaxCalibrated) (
        "unbounded: ok=$($pUn.Ok) $($pUn.Reasons -join '; ') | bounded: ok=$($pOk.Ok) $($pOk.Reasons -join '; ')")
    Assert 'G12 negative control: maximized pane rects 6 px taller than drawn (a real padding change) still refuse on the padding' (
        -not $pWide.Ok -and ($pWide.Reasons -join ' ') -match 'maximized still frame''s padding is') "ok=$($pWide.Ok) $($pWide.Reasons -join '; ')"
    $pMiss = New-FrameLabCellScene @aP -MaximizedPanes @($mPanes[0])
    Assert 'G13 a card with no maximized pane among those given is refused by name' (
        -not $pMiss.Ok -and ($pMiss.Reasons -join ' ') -match 'card P2: no pane with its index among the maximized panes') ($pMiss.Reasons -join '; ')

    $edge = Get-World 800 500 1 1 -WX 0
    $geo = Get-WorldGeometry $edge $MonG
    $g = Get-FrameLabGesture -Name 'caption-dblclick' -Geometry $geo
    $sp = New-FrameLabCellSceneSpec -Interaction 'caption-dblclick' -Geometry $geo -CaptureRect $g.CaptureRect
    Assert 'G10 a window-moving cell whose window starts against the work area''s edge is Unsupported (no backdrop to tell it from a snapped one)' (
        ($sp.Unsupported -join ' ') -match 'backdrop on every side.*left') ($sp.Unsupported -join '; ')

    # ---- H. trigger cells (T2727) ---------------------------------------------
    ''
    'H. banner (pane-top) and the pane-set triggers (hero, tab-switch, split-close)'
    function New-TriggerCell([string]$Interaction, $W0, [object[]]$StateWorlds = @(), [string]$Target = 'P1', [string]$StillPlant = '', [switch]$NoTarget) {
        $geo = Get-WorldGeometry $W0 $Monitor $(if ($NoTarget) { '' } else { $Target })
        $pg = $geo.Clone(); $pg.Target = $Target
        $plan = Get-FrameLabTrigger -Name $Interaction -Geometry $pg
        $spec = New-FrameLabCellSceneSpec -Interaction $Interaction -Geometry $geo -CaptureRect $plan.CaptureRect
        $states = @(for ($i = 0; $i -lt $StateWorlds.Count; $i++) {
            @{ Name = "s$($i + 1)"; Geometry = (Get-WorldGeometry $StateWorlds[$i]); Still = (New-WorldFrame $StateWorlds[$i] $plan.CaptureRect) }
        })
        $scene = New-FrameLabCellScene -Spec $spec -Still (New-WorldFrame $W0 $plan.CaptureRect $StillPlant) -Flash @($Chrome) -States $states
        [pscustomobject]@{ Geometry = $geo; Gesture = $plan; Spec = $spec; Scene = $scene; Cap = $plan.CaptureRect }
    }
    function Get-Failing($d) { @(for ($i = 0; $i -lt $d.Records.Count; $i++) { if ($d.Records[$i].Failing) { $i } }) -join ',' }
    function Get-States($d) { @($d.Records | ForEach-Object { $_.State }) -join '' }
    function Get-Bridge($T, [int]$N, [switch]$States) {
        $timeline = @(0..($N - 1) | ForEach-Object { [pscustomobject]@{ Index = $_; Superseded = $false } })
        $capture = [pscustomobject]@{ Stats = [pscustomobject]@{ QpcFrequency = 10000000; RefreshHz = 120 }; Timeline = $timeline }
        Get-FrameLabSceneScore -Scorer $T.Scene.Scorer -Capture $capture -Gesture ([pscustomobject]@{ Axis = 'none'; Track = '' }) -ExpectStates:$States
    }

    # Banner: two panes side by side, the banner on the left one.
    $b0 = Get-World 1000 600 2 1
    $tb = New-TriggerCell 'banner' $b0
    $pt = @($tb.Spec.Edges | Where-Object { $_.Name -eq 'pane-top' })
    Assert 'H1 banner spec: a pane-top edge on the target pane, scanned UP (From below To), the target''s T riding it and the other pane''s T fixed; the plan tracks pane-top' (
        $pt.Count -eq 1 -and -not $pt[0].Vertical -and $pt[0].From -gt $pt[0].To -and (Get-Anchors $tb.Spec 'P1') -eq '- pane-top v:P1 -' -and (Get-Anchors $tb.Spec 'P2') -eq 'v:P1 - - -' -and $tb.Gesture.Track -eq 'pane-top' -and $tb.Spec.Unsupported.Count -eq 0) (
        "pane-top=$($pt.Count) P1=$(Get-Anchors $tb.Spec 'P1') P2=$(Get-Anchors $tb.Spec 'P2') track=$($tb.Gesture.Track) unsup=$($tb.Spec.Unsupported -join ';')")
    $ptl = $(if ($tb.Scene.Ok) { $tb.Scene.Scorer.Edges[$tb.Scene.Scorer.EdgeIndex('pane-top')].Lines })
    Assert 'H2 banner calibrates on its still frame: pane-top located where the geometry puts it, its scan lines spread across the pane''s padding column' (
        $tb.Scene.Ok -and $tb.Scene.Delta['pane-top'] -eq 0 -and @($ptl | Where-Object { $_ -lt $b0.Panes[0].X - $tb.Cap.X -or $_ -ge $b0.Panes[0].X - $tb.Cap.X + $PadPx }).Count -eq 0 -and @($ptl | Select-Object -Unique).Count -gt 1) (
        "ok=$($tb.Scene.Ok) reasons=$($tb.Scene.Reasons -join '; ') delta=$($tb.Scene.Delta['pane-top']) lines=$($ptl -join ',')")
    if ($tb.Scene.Ok) {
        $on = Get-World 1000 600 2 1 -Banner 36
        $worlds = @($b0, $b0, $on, $on, $on, $on, $b0, $b0)
        $d = Invoke-TestDrag $tb $worlds @{} { param($w) @{ 'pane-top' = $w.Panes[0].Y - $tb.Cap.Y } }
        Assert 'H3 banner on and off: every frame clean, pane-top where drawn on all 8 (pushed 36 px down while the banner shows)' (
            $d.Dirty.Count -eq 0 -and $d.EdgeBad.Count -eq 0 -and (Get-Failing $d) -eq '') "dirty=$($d.Dirty | Select-Object -First 2) edges=$($d.EdgeBad | Select-Object -First 3)"
        $worlds = @($b0, $b0, $on, $on, $b0, $on, $on, $b0)
        $d = Invoke-TestDrag $tb $worlds @{ 2 = 'B2'; 5 = 'BannerOver' } { param($w) @{} }
        Assert 'H4 stale frames caught on exactly their frames: #2 the banner pane still drawing the full-height grid, #5 a banner painted over a pane that never moved' (
            $d.Dirty.Count -eq 0 -and (Get-Failing $d) -eq '2,5') "failing=$(Get-Failing $d) #2=$($d.Records[2].Classes()) #5=$($d.Records[5].Classes()) dirty=$($d.Dirty | Select-Object -First 2)"
    }
    $tpc = New-TriggerCell 'banner' $b0 -StillPlant 'PadChrome'
    $tnt = New-TriggerCell 'banner' $b0 -NoTarget
    Assert 'H5 banner refusals: chrome above the pane in its padding colour (nothing would stop the scan), and a geometry with no target pane' (
        -not $tpc.Scene.Ok -and ($tpc.Scene.Reasons -join ' ') -match 'pane-top: the chrome above the pane .* is its padding colour' -and
        ($tnt.Spec.Unsupported -join ' ') -match 'needs Geometry.Target' -and -not $tnt.Scene.Ok) "padchrome: $($tpc.Scene.Reasons -join '; ') | notarget: $($tnt.Spec.Unsupported -join '; ')"

    # Hero: two panes, then the first alone filling the window, then back.
    $h0 = Get-World 1000 600 2 1
    $h1 = Get-World 1000 600 1 1
    $th = New-TriggerCell 'hero' $h0 @($h1)
    Assert 'H6 hero calibrates the start (2 panes) and one state (the hero pane alone), and the spec says it changes the pane set' (
        $th.Scene.Ok -and $th.Spec.PaneSet -and $th.Scene.PaneSet -and $th.Scene.Scorer.States.Count -eq 1 -and $th.Scene.Scorer.States[0].StateName -eq 's1') "ok=$($th.Scene.Ok) reasons=$($th.Scene.Reasons -join '; ')"
    if ($th.Scene.Ok) {
        $three = Get-World 1000 600 3 1
        $worlds = @($h0, $h0, $h1, $h1, $h1, $h1, $h0, $three, $h0)
        $d = Invoke-TestDrag $th $worlds @{ 2 = 'B2' } { param($w) @{} }
        Assert 'H7 hero in and out: every frame clean but #2 (the hero pane still drawing its half-width grid) and #7 (a pane set that is neither state); frames 3-5 matched the hero state, the rest the start' (
            $d.Dirty.Count -eq 1 -and (Get-Failing $d) -eq '2,7' -and (Get-States $d).Substring(3, 3) -eq '111' -and (Get-States $d).Substring(0, 2) -eq '00' -and (Get-States $d)[6] -eq '0' -and (Get-States $d)[8] -eq '0') (
            "failing=$(Get-Failing $d) states=$(Get-States $d) dirty=$($d.Dirty -join ' | ')")
        $s = Get-Bridge $th $worlds.Count -States
        Assert 'H8 the score bridge: two bleed frames, three frames passed as the hero state, and a run that changed pane set is no miss' ($s.BleedFrames -eq 2 -and $s.StateFrames -eq 3 -and $s.MotionMisses.Count -eq 0) "bleed=$($s.BleedFrames) states=$($s.StateFrames) misses=$($s.MotionMisses -join ';')"
    }

    # Tab-switch: the second tab shows another card; a third card is no state.
    $t0 = Get-World 900 600
    $t1 = Get-World 900 600 -IndexBase 4
    $tt = New-TriggerCell 'tab-switch' $t0 @($t1)
    if ($tt.Scene.Ok) {
        $worlds = @($t0, $t1, $t1, (Get-World 900 600 -IndexBase 2), $t0)
        $d = Invoke-TestDrag $tt $worlds @{} { param($w) @{} }
        Assert 'H9 tab-switch: the start and the second tab (card 5) both pass, each as its own state; a frame of a third card (3) matches no state and fails' (
            (Get-Failing $d) -eq '3' -and (Get-States $d).Substring(0, 3) -eq '011' -and (Get-States $d)[4] -eq '0') "failing=$(Get-Failing $d) states=$(Get-States $d)"
    } else { Assert 'H9 tab-switch calibrates' $false ($tt.Scene.Reasons -join '; ') }

    # Split-close: one pane, split right, closed again.
    $s0 = Get-World 1000 600
    $s1 = Get-World 1000 600 2 1
    $ts = New-TriggerCell 'split-close' $s0 @($s1)
    if ($ts.Scene.Ok) {
        $worlds = @($s0, $s1, $s1, $s1, $s0, $s0)
        $d = Invoke-TestDrag $ts $worlds @{ 1 = 'B2' } { param($w) @{} }
        Assert 'H10 split-close: split and closed, every frame clean but #1 (the split pane still drawing its full-width grid); frames 2-3 matched the split state' (
            (Get-Failing $d) -eq '1' -and (Get-States $d).Substring(2, 2) -eq '11' -and (Get-States $d).Substring(4) -eq '00') "failing=$(Get-Failing $d) states=$(Get-States $d) #1=$($d.Records[1].Classes())"
        $ts2 = New-TriggerCell 'split-close' $s0 @($s1)
        foreach ($i in 0..3) { [void]$ts2.Scene.Scorer.ScoreFrame((New-WorldFrame $s0 $ts2.Cap), $i, [long]$i * 83333) }
        $s = Get-Bridge $ts2 4 -States
        Assert 'H11 negative control: a pane-set run whose pane set never changed is a miss, not a clean pass over a window that sat still' (
            $s.StateFrames -eq 0 -and $s.BleedFrames -eq 0 -and ($s.MotionMisses -join ' ') -match 'no scored frame showed another pane set') "states=$($s.StateFrames) misses=$($s.MotionMisses -join ';')"
    } else { Assert 'H10 split-close calibrates' $false ($ts.Scene.Reasons -join '; ') }

    # T2784: the live driver scores a trigger's tracked edge on its FIRE
    # stamps (there is no pointer path), with positions back in screen px.
    $tb2 = New-TriggerCell 'banner' $b0
    if ($tb2.Scene.Ok) {
        $on = Get-World 1000 600 2 1 -Banner 36
        $ws = @($b0, $b0, $b0, $on, $on, $on, $on, $on, $on, $b0, $b0, $b0)
        for ($i = 0; $i -lt $ws.Count; $i++) { [void]$tb2.Scene.Scorer.ScoreFrame((New-WorldFrame $ws[$i] $tb2.Cap), $i, [long]$i * 83333) }
        $timeline = @(0..($ws.Count - 1) | ForEach-Object { [pscustomobject]@{ Index = $_; Superseded = $false } })
        $capture = [pscustomobject]@{ Stats = [pscustomobject]@{ QpcFrequency = 10000000; RefreshHz = 120 }; Timeline = $timeline }
        $st = { param([int]$i, [long]$q) [pscustomobject]@{ Index = $i; Action = 'ipc'; FireQpc = $q; StartQpc = $q; DoneQpc = $q } }
        $fired = [pscustomobject]@{ Frequency = 10000000; Stamps = @((& $st 0 (2 * 83333 + 1000)), (& $st 1 (8 * 83333 + 1000))) }
        $sb = Get-FrameLabSceneScore -Scorer $tb2.Scene.Scorer -Capture $capture -Gesture $tb2.Gesture -Played $fired -Delta $tb2.Scene.Delta
        # The same frames under a plan WITH a glide are held to the targets: a
        # 36 px jump that holds for six refreshes is no eased glide.
        $gl = $tb2.Gesture.PSObject.Copy()
        $py = [double]$b0.Panes[0].Y
        $gl.Glides = @([pscustomobject]@{ Step = 0; FromPx = $py; ToPx = $py + 36; Ms = 240.0; Curve = @(0.2, 0.8, 0.2, 1.0) }, [pscustomobject]@{ Step = 1; FromPx = $py + 36; ToPx = $py; Ms = 240.0; Curve = @(0.2, 0.8, 0.2, 1.0) })
        $sg = Get-FrameLabSceneScore -Scorer $tb2.Scene.Scorer -Capture $capture -Gesture $gl -Played $fired -Delta $tb2.Scene.Delta
        Assert 'H13b positive control: a trigger plan with a glide is held to the smoothness targets, so a jump that holds reads as a miss' (
            @($sg.MotionMisses).Count -gt 0 -and $sg.Motion.MaxCurveDev -gt 0) "misses=$($sg.MotionMisses -join ';') curveDev=$($sg.Motion.MaxCurveDev)"
        $half = [pscustomobject]@{ Frequency = 10000000; Stamps = @((& $st 0 (2 * 83333))) }
        $sh = Get-FrameLabSceneScore -Scorer $tb2.Scene.Scorer -Capture $capture -Gesture $tb2.Gesture -Played $half -Delta $tb2.Scene.Delta
        Assert 'H13 a trigger''s tracked edge is measured on its fire stamps: banner on/off gives a motion over every frame, none unlocated, its two jumps the only advances, and no miss (a jump is not held to the glide targets, T2824); negative control: one of two steps fired is a miss, never a motion' (
            $null -ne $sb.Motion -and $sb.Motion.Unlocated -eq 0 -and @($sb.MotionMisses).Count -eq 0 -and $sb.BleedFrames -eq 0 -and $sb.Motion.Advanced -eq 2 -and
            $null -eq $sh.Motion -and ($sh.MotionMisses -join ' ') -match '1 of 2 trigger step\(s\) fired') (
            "motion=$($null -ne $sb.Motion) unlocated=$($sb.Motion.Unlocated) misses=$($sb.MotionMisses -join ';') bleed=$($sb.BleedFrames) | half=$($sh.MotionMisses -join ';')")
    } else { Assert 'H13 banner calibrates for the fire-stamp bridge' $false ($tb2.Scene.Reasons -join '; ') }

    # T2784: the live launcher addresses pane 1 by its pane id, so the banner's
    # Geometry.Target is that id and the pane carries it as Target.
    $gid = Get-WorldGeometry $b0 $Monitor 'pane-42'
    $gid.Panes[0].Target = 'pane-42'
    $spid = New-FrameLabCellSceneSpec -Interaction banner -Geometry $gid -CaptureRect (Get-FrameLabTrigger -Name banner -Geometry $gid).CaptureRect
    $gno = Get-WorldGeometry $b0 $Monitor 'pane-43'
    $gno.Panes[0].Target = 'pane-42'
    $spno = New-FrameLabCellSceneSpec -Interaction banner -Geometry $gno -CaptureRect (Get-FrameLabTrigger -Name banner -Geometry $gno).CaptureRect
    Assert 'H14 a banner Target that is a pane id finds the pane carrying it; one no pane carries is refused' (
        @($spid.Unsupported).Count -eq 0 -and @($spid.Edges | Where-Object { $_.Name -eq 'pane-top' }).Count -eq 1 -and
        ($spno.Unsupported -join ' ') -match "target 'pane-43' is not one of the geometry's panes") "id: $($spid.Unsupported -join ';') | none: $($spno.Unsupported -join ';')"

    # ---- I. a restored Windows 11 window (T4287) ---------------------------
    ''
    'I. a restored window: rounded corners and the DWM shadow'
    # The live run's numbers (2026-12-11, 125%): an 8 DIP corner is 10 px,
    # the shadow 0.41x at the frame, ~34 px right, ~75 below, ~22 above.
    $script:Restored = @{ Scale = 1.25; Radius = 10; Shade = 0.41; Spread = @(34, 22, 34, 75) }
    # Measured off the live still (cell003): the darkest shadow pixel, one
    # half way out, the window's border over the shadow, and the backdrop.
    $shadeHits = @(0x1A4F35, 0x2C8458, 0x3FBC7D | Where-Object { [GfsSceneScorer]::Shaded($_, $Backdrop, $script:FrameLabShadowMinShade, 8) }).Count
    $shadeMiss = @(0x47765E, 0x3F5E4E, 0x282C34, $Chrome, 0x080808 | Where-Object { [GfsSceneScorer]::Shaded($_, $Backdrop, $script:FrameLabShadowMinShade, 8) }).Count
    Assert 'I1 a shadow pixel off the live still frame (0.41x, 0.69x, 0.98x of the backdrop) reads as backdrop; the window''s border over the shadow, the pane''s padding, the chrome and near-black do not' (
        $shadeHits -eq 3 -and $shadeMiss -eq 0) "hits=$shadeHits of 3, false hits=$shadeMiss of 5"

    $wr = Get-World 900 600 1 1 200
    $tr = New-TestCell 'frame-corner' $wr
    $cr = $tr.Spec.Cards[0]
    Assert 'I2 the spec: the one pane''s card sits in the window''s bottom-right corner only (WinCorners 8), at the 125% radius plus two (12)' (
        $cr.WinCorners -eq 8 -and $cr.WinRadius -eq 12) "corners=$($cr.WinCorners) radius=$($cr.WinRadius)"
    Assert 'I3 frame-corner, 1 pane + sidebar, restored: calibrates, window-right and window-bottom located AT the frame (delta 0), not where the shadow ends' (
        $tr.Scene.Ok -and $tr.Scene.Delta['window-right'] -eq 0 -and $tr.Scene.Delta['window-bottom'] -eq 0) "ok=$($tr.Scene.Ok) delta r=$($tr.Scene.Delta['window-right']) b=$($tr.Scene.Delta['window-bottom']) $($tr.Scene.Reasons -join '; ')"
    $w4r = Get-World 1000 700 2 2
    $t4r = New-TestCell 'frame-corner' $w4r
    $corners = ($t4r.Spec.Cards | ForEach-Object { "$($_.Name)=$($_.WinCorners)" }) -join ' '
    Assert 'I4 2x2, no sidebar: only the bottom row''s outer corners are masked (P3 bottom-left, P4 bottom-right), and it calibrates' (
        $corners -eq 'P1=0 P2=0 P3=4 P4=8' -and $t4r.Scene.Ok) "corners=$corners $($t4r.Scene.Reasons -join '; ')"
    if ($tr.Scene.Ok) {
        $worlds = @(0..12 | ForEach-Object { Get-World (900 + 14 * $_) (600 + 9 * $_) 1 1 200 })
        $d = Invoke-TestDrag $tr $worlds @{ 6 = 'B2' } { param($w) @{ 'window-right' = $w.W; 'window-bottom' = $w.H } }
        $on = @(for ($i = 0; $i -lt $d.Records.Count; $i++) { if ($d.Records[$i].Failing) { $i } })
        Assert 'I5 a frame-corner drag of the restored window: every frame clean but the planted stale one (#6, B2), both window edges where drawn on all 13 - the shadow and the corner ride along' (
            $d.Dirty.Count -eq 0 -and $d.EdgeBad.Count -eq 0 -and ($on -join ',') -eq '6' -and $d.Records[6].Classes() -match 'B2') "dirty=$($d.Dirty | Select-Object -First 2) edges=$($d.EdgeBad | Select-Object -First 3) failing=$($on -join ',')"
    }
    # Negative controls: the two halves of the fix, each taken away, refuse
    # the still frame the way the live run did.
    $keep = $script:FrameLabShadowMinShade
    $script:FrameLabShadowMinShade = 0
    try { $tn1 = New-TestCell 'frame-corner' $wr } finally { $script:FrameLabShadowMinShade = $keep }
    Assert 'I6 negative control: with no shade allowance the scan stops in the shadow - window-right and window-bottom located past the frame, and the still frame refused' (
        -not $tn1.Scene.Ok -and ($tn1.Scene.Reasons -join ' ') -match 'edge window-right located at .* from where the geometry puts it' -and ($tn1.Scene.Reasons -join ' ') -match 'edge window-bottom located at') ($tn1.Scene.Reasons -join '; ')
    $keep = $script:FrameLabWindowCornerDip
    $script:FrameLabWindowCornerDip = 0
    try { $tn2 = New-TestCell 'frame-corner' $wr } finally { $script:FrameLabWindowCornerDip = $keep }
    $tn2cards = ($tn2.Spec.Cards | ForEach-Object { $_.WinRadius }) -join ','
    $script:Restored = $null
    $sp0 = (New-TestCell 'frame-corner' $wr).Spec
    Assert 'I7 negative control: with no corner mask the clipped corner is garbage (B6 at the bottom-right) and the still frame refused - and an unrestored geometry (no Scale) still masks at 100% (radius 10)' (
        -not $tn2.Scene.Ok -and ($tn2.Scene.Reasons -join ' ') -match 'B6 P1: colour outside the scene palette' -and $sp0.Cards[0].WinRadius -eq 10) "radius=$tn2cards unrestored=$($sp0.Cards[0].WinRadius) $($tn2.Scene.Reasons -join '; ')"

    $tn = New-TriggerCell 'hero' $h0
    $tsame = New-TriggerCell 'hero' $h0 @($h0)
    Assert 'H12 pane-set refusals: no state still at all, and a "state" that is the pane set the run starts on, both refused saying why' (
        -not $tn.Scene.Ok -and ($tn.Scene.Reasons -join ' ') -match 'no still frame of the other pane set' -and
        -not $tsame.Scene.Ok -and ($tsame.Scene.Reasons -join ' ') -match 'state s1: .*not another pane set') "none: $($tn.Scene.Reasons -join '; ') | same: $($tsame.Scene.Reasons -join '; ')"

    # ---- J. a held divider (T4289) ---------------------------------------------
    ''
    'J. a held divider: the real app repaints the gutter it drags'
    # The live run's shape (2026-12-11, cell006): an 8 px gutter of the pane
    # padding colour with a 3 px rest line in it; held, the WHOLE gutter is
    # painted - a 3 px fringe and the 5 px accent, the fringe on either side -
    # after a fade frame, and twice the app left the gutter blank.
    $keepDiv = $DivW
    $DivW = 8
    try { $wj = Get-World 1000 600 2 1 } finally { $DivW = $keepDiv }
    $gj = Get-WorldGeometry $wj
    $capJ = (Get-FrameLabGesture -Name divider -Geometry $gj).CaptureRect
    $gut = @{
        rest  = @(-1, -1, $DivCol, $DivCol, $DivCol, -1, -1, -1)
        fade  = @(0x3F324D, 0x693D7B, 0x9A6EAB, 0x9A6EAB, 0x9A6EAB, 0x693D7B, 0x3F324D, 0x393047)
        left  = @(0x563866, 0x4A355A, 0x563866, 0xA94DC1, 0xA94DC1, 0xA94DC1, 0xA94DC1, 0xA94DC1)
        split = @(0x563866, 0xA94DC1, 0xA94DC1, 0xA94DC1, 0xA94DC1, 0xA94DC1, 0x563866, 0x4A355A)
        blank = @(-1, -1, -1, -1, -1, -1, -1, -1)
    }
    # One frame of world $w with its gutter painted as $Mode.
    $heldFrame = {
        param($w, [string]$Mode)
        $f = New-WorldFrame $w $capJ
        $gx = $w.DivX - $capJ.X; $y0 = $w.Y0 - $capJ.Y; $y1 = $w.Y1 - $capJ.Y
        $cols = $gut[$Mode]
        for ($i = 0; $i -lt 8; $i++) { $f.Fill((New-ScoreBox ($gx + $i) $y0 ($gx + $i + 1) $y1), $(if ($cols[$i] -lt 0) { $Pad } else { $cols[$i] })) }
        return $f
    }
    # The cell, calibrated on a rest-line still (New-TestCell's still has no gutter).
    $newHeldCell = {
        $spec = New-FrameLabCellSceneSpec -Interaction divider -Geometry $gj -CaptureRect $capJ
        [pscustomobject]@{ Spec = $spec; Scene = (New-FrameLabCellScene -Spec $spec -Still (& $heldFrame $wj 'rest') -Flash @($Chrome)); Cap = $capJ }
    }
    $tj = & $newHeldCell
    $js = $tj.Scene.Scorer
    $jk = $(if ($js) { $js.EdgeIndex('divider') } else { -1 })
    Assert 'J1 a padded gutter with a rest line: the divider is located as a MARK on the gap colour, at the rest line''s centre (gutter + 3), and the cards stop at their panes (P1 right offset -3)' (
        $tj.Scene.Ok -and $jk -ge 0 -and $js.Edges[$jk].Ground -eq $Pad -and $tj.Scene.Delta['divider'] -eq 0 -and $js.Cards[0].Offset[2] -eq -3) (
        "ok=$($tj.Scene.Ok) $($tj.Scene.Reasons -join '; ') ground=$(if ($jk -ge 0) { '0x{0:X6}' -f $js.Edges[$jk].Ground }) delta=$($tj.Scene.Delta['divider']) off=$(if ($js) { $js.Cards[0].Offset -join ',' })")
    if ($tj.Scene.Ok) {
        $modes = @('rest', 'rest', 'fade', 'left', 'split', 'left', 'split', 'blank', 'left', 'split', 'left', 'split')
        $recs = @(); $bad = @(); $dirty = @()
        for ($k = 0; $k -lt $modes.Count; $k++) {
            $DivW = 8
            try { $w = Get-World 1000 600 2 1 0 ($wj.DivX + 15 * $k) } finally { $DivW = $keepDiv }
            $r = $js.ScoreFrame((& $heldFrame $w $modes[$k]), $k, [long]$k * 83333)
            $recs += $r
            $want = $w.DivX - $capJ.X + 3
            if ($modes[$k] -ne 'blank') {
                if ($r.Edges[$jk] -ne $want) { $bad += "#$k $($modes[$k]) divider=$($r.Edges[$jk]) want $want" }
                if ($r.Failing) { $dirty += "#$k $($modes[$k]): $(($r.Findings | Select-Object -First 2) -join '; ')" }
            }
        }
        Assert 'J2 a drag rest -> fade -> held (the fringe on either side): the divider at the gutter + 3 on every frame - no jump at the grab - and every frame clean (the held gutter never lands in a card)' (
            $bad.Count -eq 0 -and $dirty.Count -eq 0) "edges=$($bad | Select-Object -First 3) dirty=$($dirty | Select-Object -First 2)"
        Assert 'J3 a blank gutter (no divider painted) is LOC - not located - never a position found past the gap in the next pane' (
            [double]::IsNaN($recs[7].Edges[$jk]) -and $recs[7].Classes() -eq 'LOC') "divider=$($recs[7].Edges[$jk]) classes=$($recs[7].Classes())"

        # Negative controls: each half of the fix taken away.
        $held = & $heldFrame $wj 'left'
        $js.Edges[$jk].Ground = -1
        try { $p = $js.LocateAll($held)[$jk] } finally { $js.Edges[$jk].Ground = $Pad }
        Assert 'J4 negative control: scanned for the rest colour (no mark), the held divider is not found at all - the 2026-12-11 live run''s 268 of 268 LOC' ([double]::IsNaN($p)) "divider=$p"
        $tn = & $newHeldCell
        foreach ($c in $tn.Scene.Scorer.Cards) { $c.Limit = New-Object FsBox }
        $cwhy = @($tn.Scene.Scorer.Calibrate((& $heldFrame $wj 'rest')))
        $m = 0
        $rn = $tn.Scene.Scorer.Evaluate((& $heldFrame $wj 'split'), [ref]$m)
        Assert 'J5 negative control: with no pane limit the cards grow through the gap''s padding to the rest line, and the held gutter lands in them (B6)' (
            $cwhy.Count -eq 0 -and $rn.Failing -and $rn.Classes() -match 'B6') "calibrate=$($cwhy -join '; ') classes=$($rn.Classes())"
    }

    # ---- K. content narrower than its pane (T4290) -----------------------------
    ''
    'K. the sidebar edge is found when the content has not caught up with a growing pane'
    # The real app (2026-12-12 live run, cell007): the sidebar's edge colour
    # is the window background, which is also the pane's padding - and a pane
    # that grew under a sidebar drag shows its program's old, narrower grid
    # with background past it. The scan starts inside the still frame's card,
    # which is now that strip.
    # Its padding is 3 px, as the real app's is (the still's ring-left is the
    # edge, within ExpectTol of the pane's left).
    $keepEdge = $SbEdge; $keepPad = $PadPx
    $SbEdge = $Pad; $PadPx = 3
    try {
        $wk = Get-World 900 600 1 1 200
        $tk = New-TestCell 'sidebar-edge' $wk
        $ks = $tk.Scene.Scorer
        $kk = $(if ($ks) { $ks.EdgeIndex('sidebar-edge') } else { -1 })
        Assert 'K1 a sidebar edge in the padding colour calibrates, scanned with SkipLead' ($tk.Scene.Ok -and $kk -ge 0 -and $ks.Edges[$kk].SkipLead) "ok=$($tk.Scene.Ok) $($tk.Scene.Reasons -join '; ') k=$kk"
        if ($tk.Scene.Ok) {
            # The sidebar narrows 0..60 px, the content keeps the still's grid
            # (Plant B2 against the still world): a strip of padding colour
            # up to 60 px wide past the content's right ring.
            $bad = @(); $far = 0
            foreach ($k in 0..6) {
                $w = Get-World 900 600 1 1 (200 - 10 * $k)
                $f = New-WorldFrame $w $tk.Cap 'B2' $wk
                $got = $ks.LocateAll($f)[$kk]
                $want = $w.X0 + $PadPx - $tk.Cap.X
                if ($got -ne $want) { $bad += "#$k sidebar-edge=$got want $want" }
                if ($k -eq 6) {
                    $ks.Edges[$kk].SkipLead = $false
                    try { $far = $ks.LocateAll($f)[$kk] - $want } finally { $ks.Edges[$kk].SkipLead = $true }
                }
            }
            Assert 'K2 the content 0-60 px narrower than its pane: the edge is the content''s left ring on every frame (the stale size is the card''s B2 to score, not a 730 px jump of the edge)' ($bad.Count -eq 0) ($bad | Select-Object -First 3)
            Assert 'K3 negative control: without SkipLead the scan stops in the strip past the content - hundreds of px right of the edge, the 2026-12-11 run''s 730 px steps' ($far -gt 300) "offset=$far"
        }
    } finally { $SbEdge = $keepEdge; $PadPx = $keepPad }

    # ---- L. D105's held grid (T4293) -------------------------------------------
    ''
    'L. a divider drag holds both grids until a rest (D105)'
    # The live run's shape (2026-12-11, cell006): dragged left, P1 keeps its
    # pre-drag grid cut off by its shrinking pane and P2 keeps its grid inset
    # in its growing one - drawn from each pane's top-left - until the
    # divider rests 150 ms or is released, when both reflow once.
    $DivW = 8
    try {
        $wl = @(0..12 | ForEach-Object { Get-World 1000 600 2 1 0 ($wj.DivX - 15 * $_) })
        $wOther = Get-World 1000 600 2 1 0 ($wj.DivX - 260)
    } finally { $DivW = $keepDiv }
    # World $w with each card's grid sized for $g's panes (its own when $null),
    # the gutter painted held.
    $gridFrame = {
        param($w, $g, [string]$Mode = 'left')
        $f = $(if ($g) { New-WorldFrame $w $capJ 'B2' $g } else { New-WorldFrame $w $capJ })
        $gx = $w.DivX - $capJ.X; $y0 = $w.Y0 - $capJ.Y; $y1 = $w.Y1 - $capJ.Y
        $cols = $gut[$Mode]
        for ($i = 0; $i -lt 8; $i++) { $f.Fill((New-ScoreBox ($gx + $i) $y0 ($gx + $i + 1) $y1), $(if ($cols[$i] -lt 0) { $Pad } else { $cols[$i] })) }
        return $f
    }
    $tl = & $newHeldCell
    $ls = $tl.Scene.Scorer
    Assert 'L1 a divider cell holds its grids (HoldGrid), seeded with the still frame''s; a frame-right cell does not' (
        $tl.Scene.Ok -and $ls.HoldGrid -and $ls.Cards[0].HeldCols -gt 0 -and $ls.Cards[0].HeldCols -eq [GfsSceneScorer]::ColsFor($ls.Cards[0], $ls.Cards[0].Still) -and $t.Scene.Ok -and -not $t.Scene.Scorer.HoldGrid) (
        "ok=$($tl.Scene.Ok) $($tl.Scene.Reasons -join '; ') hold=$($ls.HoldGrid) held=$(if ($ls) { $ls.Cards[0].HeldCols }) frame-right hold=$($t.Scene.Scorer.HoldGrid)")
    if ($tl.Scene.Ok) {
        $q = 0L; $tick = 83333L
        $score = { param($i, $f, [long]$at) $ls.ScoreFrame($f, $i, $at) }
        $dirty = @(); $heldN = 0
        # 0-1 at rest on their own grids, 2-8 dragged with the still's grid held.
        for ($k = 0; $k -le 8; $k++) {
            if ($k -lt 2) { $f = & $gridFrame $wl[0] $null 'rest' } else { $f = & $gridFrame $wl[$k] $wl[0] 'left' }
            $r = & $score $k $f ($k * $tick)
            if ($r.Failing) { $dirty += "#$k $(($r.Findings | Select-Object -First 2) -join '; ')" }
            if ($k -ge 2 -and $r.Held -eq 2) { $heldN++ }
            if ($k -eq 8) { $cut = $wl[8].Panes[0].W -lt $wl[0].Panes[0].W; $inset = $wl[8].Panes[1].W -gt $wl[0].Panes[1].W + 2 * $CellW }
        }
        Assert 'L2 dragged left with both grids held - P1''s cut off by its shrinking pane, P2''s inset in its growing one - every frame is clean and both cards pass on the held grid' (
            $dirty.Count -eq 0 -and $heldN -eq 7 -and $cut -and $inset) "dirty=$($dirty | Select-Object -First 2) held=$heldN of 7 cut=$cut inset=$inset"
        # The divider rests: still held 100 ms in, a B2 at 300 ms (the reflow
        # never came), then the reflow - and from there THAT grid is held.
        $q8 = 8 * $tick
        $r9 = & $score 9 (& $gridFrame $wl[8] $wl[0]) ($q8 + 1000000)
        $r10 = & $score 10 (& $gridFrame $wl[8] $wl[0]) ($q8 + 3000000)
        Assert 'L3 resting: the held grid is clean 100 ms after the divider stopped, and a B2 naming the rest at 300 ms (the reflow is due at 150 ms)' (
            -not $r9.Failing -and $r10.Failing -and $r10.Classes() -eq 'B2' -and (($r10.Findings | ForEach-Object { $_.Detail }) -join ' ') -match 'after every edge stopped') "r9=$($r9.Classes()) r10=$($r10.Classes()) $(($r10.Findings | Select-Object -First 1) -join '')"
        $r11 = & $score 11 (& $gridFrame $wl[8] $null) ($q8 + 3100000)
        $r12 = & $score 12 (& $gridFrame $wl[9] $wl[8]) ($q8 + 3200000)
        $r13 = & $score 13 (& $gridFrame $wl[9] $wl[0]) ($q8 + 3300000)
        Assert 'L4 the reflow at the rest is clean and becomes the held grid: dragged on, that grid passes held, and the pre-rest grid it replaced is a B2' (
            -not $r11.Failing -and $r11.Held -eq 0 -and -not $r12.Failing -and $r12.Held -eq 2 -and $r13.Failing -and $r13.Classes() -match 'B2') "r11=$($r11.Classes())/$($r11.Held) r12=$($r12.Classes())/$($r12.Held) r13=$($r13.Classes())"
        $r14 = & $score 14 (& $gridFrame $wl[10] $wOther) ($q8 + 3400000)
        $p14 = @($r14.Findings | Where-Object { $_.Cls -eq 'B2' } | ForEach-Object { $_.Target } | Sort-Object -Unique)
        Assert 'L5 a grid that is neither the held one nor the pane''s (sized for a pane 260 px off) is a B2 on both cards' (
            $r14.Failing -and ($p14 -join ',') -eq 'P1,P2' -and $r14.Held -eq 0) "classes=$($r14.Classes()) b2=$($p14 -join ',') held=$($r14.Held)"
        # One column off the held grid: P1's (cut by its pane either way)
        # cannot show it, but P2's inset ring is a column short - a B2.
        $DivW = 8
        try { $wOne = Get-World 1000 600 2 1 0 ($wl[8].DivX + $CellW) } finally { $DivW = $keepDiv }
        $r15 = & $score 15 (& $gridFrame $wl[10] $wOne) ($q8 + 3500000)
        $p15 = @($r15.Findings | Where-Object { $_.Cls -eq 'B2' } | ForEach-Object { $_.Target } | Sort-Object -Unique)
        Assert 'L5b a grid ONE column off the held one is a B2 where the pane lets it show (P2''s inset ring, a cell short)' (
            ($p15 -join ',') -eq 'P2') "classes=$($r15.Classes()) b2=$($p15 -join ',') held=$($r15.Held)"

        # Negative control: no hold - the held frames read the 2026-12-11 B2s.
        $tn = & $newHeldCell
        $tn.Scene.Scorer.HoldGrid = $false
        $nb = 0
        for ($k = 2; $k -le 8; $k++) {
            $r = $tn.Scene.Scorer.ScoreFrame((& $gridFrame $wl[$k] $wl[0]), $k, $k * $tick)
            if ($r.Failing -and $r.Classes() -match 'B2') { $nb++ }
        }
        Assert 'L6 negative control: with the hold off, every held frame is a B2 - the live run''s 257 of 274' ($nb -eq 7) "b2 frames=$nb of 7"
        # And the mark a few px off its gutter (T4294's short accent): held
        # cards placed loosely, sized exactly - still clean, still held.
        $tm = & $newHeldCell
        $ms = $tm.Scene.Scorer
        [void]$ms.ScoreFrame((& $gridFrame $wl[0] $null 'rest'), 0, 0)
        $fm = & $gridFrame $wl[4] $wl[0] 'blank'
        $gx = $wl[4].DivX - $capJ.X; $y0 = $wl[4].Y0 - $capJ.Y; $y1 = $wl[4].Y1 - $capJ.Y
        $fm.Fill((New-ScoreBox ($gx + 6) $y0 ($gx + 8) $y1), 0xA94DC1)
        $rm = $ms.ScoreFrame($fm, 4, 4 * $tick)
        $mk = $ms.EdgeIndex('divider')
        Assert 'L7 the held mark painted at the gutter''s far end (located 3-4 px off its centre): both held cards still pass, sized exactly' (
            -not $rm.Failing -and $rm.Held -eq 2 -and [math]::Abs($rm.Edges[$mk] - ($wl[4].DivX - $capJ.X + 3)) -ge 3) "classes=$($rm.Classes()) held=$($rm.Held) divider=$($rm.Edges[$mk]) gutter+3=$($wl[4].DivX - $capJ.X + 3) $(($rm.Findings | Select-Object -First 2) -join '; ')"

        # The 2026-12-12 live run: the first px of the drag shrink P1 by a
        # column's worth of slack while its held grid still FITS - it scores
        # flush against the pane's one-column-smaller grid. The grid held
        # from there is the one its ring shows, not the pane's.
        $tw = & $newHeldCell
        $ws = $tw.Scene.Scorer
        $p1W = $wj.Panes[0].W
        $shrink = (($p1W - 2 * $PadPx) % $CellW) + 2
        $DivW = 8
        try { $wa = Get-World 1000 600 2 1 0 ($wj.DivX - $shrink); $wb = Get-World 1000 600 2 1 0 ($wj.DivX - 40) } finally { $DivW = $keepDiv }
        [void]$ws.ScoreFrame((& $gridFrame $wj $null 'rest'), 0, 0)
        $ra = $ws.ScoreFrame((& $gridFrame $wa $wj 'left'), 1, $tick)
        $heldA = $ws.Cards[0].HeldCols
        $rb = $ws.ScoreFrame((& $gridFrame $wb $wj 'left'), 2, 2 * $tick)
        $paneA = [GfsSceneScorer]::ColsFor($ws.Cards[0], (New-Object FsBox 0, 0, ($p1W - $shrink), 100))
        Assert 'L8 a held grid that still fits a pane one column narrower stays held (the grid its ring shows), and the drag on from there is clean' (
            -not $ra.Failing -and $heldA -eq $ws.Cards[0].HeldCols -and $heldA -ne $paneA -and -not $rb.Failing -and $rb.Held -ge 1) "ra=$($ra.Classes()) held=$heldA paneCols=$paneA rb=$($rb.Classes())/$($rb.Held) $(($rb.Findings | Select-Object -First 2) -join '; ')"
    }

    # ---- M. a framed sidebar (T4299) ----------------------------------------
    ''
    'M. the elevated and glass themes: the sidebar is a card with a border of many colours'
    # The 2026-12-12 live run (cell002/cell003): left of the first pane is the
    # sidebar card's 1 px border, a different colour on each scan row, over a
    # gradient - and the window background (the padding) between it and the
    # card. A scan for the colour probed left of the pane found it on one row
    # of three: 'edge sidebar-edge not located on the still frame'.
    $script:SbFramed = $true
    try {
        $wm = Get-World 900 600 2 1 160
        $tmc = New-TestCell 'divider' $wm
        $mcs = $tmc.Scene.Scorer
        $mk = $(if ($mcs) { $mcs.EdgeIndex('sidebar-edge') } else { -1 })
        Assert 'M1 a divider cell beside a framed sidebar calibrates, its sidebar edge scanned Through the padding (the padding colour, not the border)' (
            $tmc.Scene.Ok -and $mk -ge 0 -and $mcs.Edges[$mk].Through -and $mcs.Edges[$mk].Color -eq $Pad -and $tmc.Scene.Delta['sidebar-edge'] -eq 0) (
            "ok=$($tmc.Scene.Ok) $($tmc.Scene.Reasons -join '; ') k=$mk through=$(if ($mk -ge 0) { $mcs.Edges[$mk].Through }) delta=$($tmc.Scene.Delta['sidebar-edge'])")
        $tms = New-TestCell 'sidebar-edge' (Get-World 900 600 1 1 160)
        Assert 'M2 a sidebar-edge cell beside a framed sidebar calibrates too' ($tms.Scene.Ok) ($tms.Scene.Reasons -join '; ')
        if ($tms.Scene.Ok) {
            $worlds = @(0..12 | ForEach-Object { Get-World 900 600 1 1 (160 + 20 * $_) })
            $d = Invoke-TestDrag $tms $worlds @{} { param($w) @{ 'sidebar-edge' = $w.X0 - $tms.Cap.X } }
            Assert 'M3 sidebar-edge drag beside a framed sidebar: the edge is where it was drawn on every frame, and every frame scores clean' ($d.Dirty.Count -eq 0 -and $d.EdgeBad.Count -eq 0) "dirty=$($d.Dirty | Select-Object -First 2) edges=$($d.EdgeBad | Select-Object -First 3)"
            # The content narrower than its pane mid-drag (T4290's strip): the
            # scan crosses the strip first, then the card, then the padding.
            $ks = $tms.Scene.Scorer; $kk = $ks.EdgeIndex('sidebar-edge')
            $w0 = $worlds[0]; $bad = @()
            foreach ($k in 1..6) {
                $w = Get-World 900 600 1 1 (160 - 10 * $k)
                $got = $ks.LocateAll((New-WorldFrame $w $tms.Cap 'B2' $w0))[$kk]
                if ($got -ne $w.X0 - $tms.Cap.X) { $bad += "#$k sidebar-edge=$got want $($w.X0 - $tms.Cap.X)" }
            }
            Assert 'M4 the content 10-60 px narrower than its growing pane: the edge is still the pane''s left on every frame' ($bad.Count -eq 0) ($bad | Select-Object -First 3)
        }
        # Negative control: the scan the live run had - stop at the colour
        # probed left of the pane - finds the border on one row of three.
        $neg = 'no scorer'
        if ($mcs -and $mk -ge 0) {
            $e = $mcs.Edges[$mk]; $keepC = $e.Color
            $e.Through = $false; $e.SkipLead = $true
            $e.Color = (New-WorldFrame $wm $tmc.Cap).At($wm.X0 - 1 - $tmc.Cap.X, [int](($wm.Y0 + $wm.Y1) / 2) - $tmc.Cap.Y)
            try { $neg = $mcs.LocateAll((New-WorldFrame $wm $tmc.Cap))[$mk] }
            finally { $e.Through = $true; $e.SkipLead = $false; $e.Color = $keepC }
        }
        Assert 'M5 negative control: scanned for the border colour probed left of the pane, the edge is not located - the live run''s refusal' ($neg -is [double] -and [double]::IsNaN($neg)) "located=$neg"
    } finally { $script:SbFramed = $false }

    # ---- N. elevated and glass pane cards (T4325) ------------------------------
    ''
    'N. the elevated and glass themes: each pane is a card with rounded bottom corners, and glass tints the padding'
    # The 2026-12-12 live run, one layer past T4299: calibration stopped on B6
    # - 25-50 px per pane at the elevated cards' bottom corners, and up to
    # 1071 px of glass padding whose tint is not the one colour probed at the
    # pane's top-left.
    $script:PaneTheme = 'elevated'
    try {
        $wn = Get-World 1000 600 2 1
        $tn = New-TestCell 'divider' $wn
        $ns = $tn.Scene.Scorer
        $rads = $(if ($ns) { @($ns.Cards | ForEach-Object { "$($_.Name)=$($_.Radius)/$($_.RadiusCorners)+win$($_.WinCorners)" }) -join ' ' })
        # A card's corner in one of the window's is the window mask's (T4287),
        # so the card's own mask takes the inner bottom corner and the two
        # together cover both - and never a top corner.
        $badCorners = { param($cs) @($cs | Where-Object { $_.Radius -lt $CardRadius -or $_.Radius -gt $CardRadius + 4 -or ($_.RadiusCorners -band 3) -ne 0 -or (($_.RadiusCorners -bor $_.WinCorners) -band 12) -ne 12 -or ($_.RadiusCorners -band $_.WinCorners) -ne 0 }).Count }
        Assert 'N1 elevated: a divider cell calibrates, each card masking its own bottom corners (radius 10-14; the window''s corner left to the window mask) and no top one' (
            $tn.Scene.Ok -and (& $badCorners $ns.Cards) -eq 0) (
            "ok=$($tn.Scene.Ok) $($tn.Scene.Reasons -join '; ') cards=$rads")
        if ($tn.Scene.Ok) {
            $x0 = $wn.DivX
            $worlds = @(0..12 | ForEach-Object { Get-World 1000 600 2 1 0 ($x0 + 20 * $_) })
            $d = Invoke-TestDrag $tn $worlds @{} { param($w) @{ 'divider' = $w.DivX - $tn.Cap.X } }
            Assert 'N2 elevated divider drag: the rounded corners ride their cards and every frame scores clean, the divider where drawn' ($d.Dirty.Count -eq 0 -and $d.EdgeBad.Count -eq 0) "dirty=$($d.Dirty | Select-Object -First 2) edges=$($d.EdgeBad | Select-Object -First 3)"
            # Positive control: the mask excuses the arc and nothing else - a
            # torn patch in the padding beside it is still garbage.
            $fg = New-WorldFrame $wn $tn.Cap
            $p1 = $wn.Panes[0]
            $fg.Fill((New-ScoreBox ($p1.X + 1 - $tn.Cap.X) ($p1.Y + 200 - $tn.Cap.Y) ($p1.X + 3 - $tn.Cap.X) ($p1.Y + 203 - $tn.Cap.Y)), 0x000000)
            $rg = $ns.ScoreFrame($fg, 900, 900 * 83333)
            Assert 'N3 positive control: a torn patch in the padding beside the masked corners is still B6' ($rg.Failing -and $rg.Classes() -match 'B6') "classes=$($rg.Classes())"
            # Negative control: without the corner mask the still frame reads
            # B6 at every card's bottom corners - the live run's refusal.
            $keep = @($ns.Cards | ForEach-Object { $_.Radius })
            try {
                foreach ($c in $ns.Cards) { $c.Radius = 0 }
                $ns.ResetHold()
                $rn = $ns.ScoreFrame((New-WorldFrame $wn $tn.Cap), 901, 901 * 83333)
            } finally { for ($i = 0; $i -lt $ns.Cards.Count; $i++) { $ns.Cards[$i].Radius = $keep[$i] }; $ns.ResetHold() }
            $b6 = @($rn.Findings | Where-Object { $_.Cls -eq 'B6' })
            Assert 'N4 negative control: with no corner mask, every card reads B6 at its bottom corners' (
                $b6.Count -eq $ns.Cards.Count -and @($b6 | Where-Object { $_.At.Y1 -lt $wn.Panes[0].Y + $wn.Panes[0].H - $tn.Cap.Y - $CardRadius - 2 }).Count -eq 0) (
                "B6=$($b6.Count) of $($ns.Cards.Count): $(($b6 | Select-Object -First 2) -join '; ')")
        }

        $script:PaneTheme = 'glass'
        $tg = New-TestCell 'divider' $wn
        $gs = $tg.Scene.Scorer
        Assert 'N5 glass: a divider cell calibrates, the padding read as many tints rather than one' (
            $tg.Scene.Ok -and @($gs.Cards | Where-Object { $_.Extra.Count -lt 4 }).Count -eq 0 -and (& $badCorners $gs.Cards) -eq 0) (
            "ok=$($tg.Scene.Ok) $($tg.Scene.Reasons -join '; ') extra=$(if ($gs) { @($gs.Cards | ForEach-Object { $_.Extra.Count }) -join ',' })")
        if ($tg.Scene.Ok) {
            $x0 = $wn.DivX
            $worlds = @(0..12 | ForEach-Object { Get-World 1000 600 2 1 0 ($x0 + 20 * $_) })
            $d = Invoke-TestDrag $tg $worlds @{} { param($w) @{ 'divider' = $w.DivX - $tg.Cap.X } }
            Assert 'N6 glass divider drag: each pane shows the tint of where it moved to, and every frame scores clean' ($d.Dirty.Count -eq 0 -and $d.EdgeBad.Count -eq 0) "dirty=$($d.Dirty | Select-Object -First 2) edges=$($d.EdgeBad | Select-Object -First 3)"
            # Negative control: the padding as the one colour probed at each
            # pane's top-left - the scene the live run had.
            $keep = @($gs.Cards | ForEach-Object { , $_.Extra })
            try {
                foreach ($c in $gs.Cards) { $c.Extra = [int[]]@($c.Extra[0]) }
                $gs.ResetHold()
                $rn = $gs.ScoreFrame((New-WorldFrame $wn $tg.Cap), 902, 902 * 83333)
            } finally { for ($i = 0; $i -lt $gs.Cards.Count; $i++) { $gs.Cards[$i].Extra = $keep[$i] }; $gs.ResetHold() }
            $b6 = @($rn.Findings | Where-Object { $_.Cls -eq 'B6' })
            Assert 'N7 negative control: the padding read as one probed colour, the tinted padding is B6 - the live run''s refusal' ($b6.Count -ge 1) "B6=$($b6.Count): $(($rn.Findings | Select-Object -First 2) -join '; ')"
        }
    } finally { $script:PaneTheme = '' }

    Complete-TestBody
}
finally { }

# A green run stamps the covered files (T783); red or skipped stays due.
if ($script:failures -eq 0 -and $script:skipped -eq 0) {
    $repo = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $repo 'scripts\guard-due.ps1') `
        update -Guard frame-lab-live-scene -Repo $repo 2>&1 | ForEach-Object { "  $_" }
}

''
Write-TestVerdict -Label 'T2397 FRAME-LAB-LIVE-SCENE' -Pass $script:passes -Fail $script:failures -Skipped $script:skipped
