# T1850 acceptance: the pane sidebar in the elevated pane style (Mac main
# 91ba7c08c + 557e4f978). Mac runs the window's gradient desk UNDER the
# sidebar: the expanded panel is translucent over it with no rule against the
# grid, and the mini rail takes the panes' own 10 DIP margin leading, top and
# bottom and none trailing - the grid's margin is the gap on that side - so
# the gutters either side of the rail are equal.
#
# What is asserted, and how (a PrintWindow of the top-level window, which
# carries the sidebar's own GDI paint; the OpenGL panes come back flat):
#
#   1. RAIL GEOMETRY. The column is 10 + 52 DIP (Mac 62), and the first pane
#      starts one grid margin (plus the card's rim) after it: the rail's card
#      is flush with the column, so rail-to-pane equals edge-to-rail.
#   2. THE DESK UNDER THE RAIL. The rail's leading inset is the ocean desk,
#      not the terminal background; the card itself is the card material, not
#      the desk; and just inside the column's trailing edge the colour meets
#      the grid margin beside it without a seam.
#   3. THE EXPANDED CARD (T2290, Mac 0a547522d + 351868cb5). Expanded is the
#      rail's own card at the panel's width, in the same insets: the column is
#      10 + 240 DIP, its leading margin is the desk as the rail's is, and the
#      card is an UNFOCUSED PANE's - its empty lower part lets the desk show
#      through (blue over red on a black terminal), and just inside its
#      trailing edge it is exactly a pane's glass sheet over the desk in the
#      margin beside it (40% terminal background, no wash).
#   4. The toggle (T2289: on the same pixels in the panel's header as on the
#      rail) collapses it back to the 62 DIP rail.
#   5. GLASS (T1887; T2290, Mac 351868cb5). With glass panes on (the
#      default) the rail's card is an unfocused pane's glass sheet: the desk
#      under 40% terminal background (step 2 checks it against the desk at the
#      same height). A second launch with --macos-pane-glass=false keeps the
#      opaque card: the rail is card material, not the desk. (The hover-open
#      card's own glass sections went with it in T2289.)
#   7. BESIDE THE TAB STRIP (T1900, Mac 3ac40dc8b). With glass panes and the
#      strip showing, the sidebar's column runs the window's height: it starts
#      at the client's top, its card running up beside the tabs, and the strip
#      starts at the column's edge (the published band, not a re-derivation).
#      The tabs sit one 10 DIP gap above the panes. Up there the column only
#      draws - WM_NCHITTEST on it is HTTRANSPARENT and the window answers
#      HTCAPTION, so the stretch drags the window - while the rail's toggle,
#      now a strip's height lower, still expands; the strip follows the
#      expanded card's column.
#      Solid panes keep the column under the chrome and the strip full width.
#   8. THE SHADOW ON THE GRID MARGIN (T1894). The card is flush with the
#      column, which cannot paint past its edge, so the window's desk paint
#      casts the card's trailing shadow: at mid-height the margin between the
#      sidebar's card and the pane's is symmetric (checked in steps 2, 3 and 6
#      too), and on a light theme as well.
#   9. TRANSLUCENT (T1905). At background-opacity 0.5 the rail's slice of the
#      desk paints at half strength (premultiplied), exactly as the grid's
#      desk does (pane-elevation.ps1 run 1b2), while its solid card reads the
#      same as on the window toggled opaque.
#
# Runs on a BACKGROUND desktop (lib\TestDesktop.ps1) and never takes the
# user's foreground - asserted by the foreground watcher, not assumed.
# -NegativeControl expects the flat style's 76 DIP rail in step 1 and MUST
# fail.
#
#   powershell -NoProfile -File test\win32\pane-sidebar-elevated.ps1
param(
    [string]$Exe = 'D:\git\ghoztty\zig-out\bin\ghoztty.exe',
    [switch]$NegativeControl,
    [switch]$Interactive
)

$ErrorActionPreference = 'Continue'
$script:failures = 0
$script:passes = 0
$tmp = Join-Path $env:TEMP "ghoztty-t1850-$PID"
New-Item -ItemType Directory -Force $tmp | Out-Null

function Assert($name, $cond) {
    if ($cond) { "  PASS $name"; $script:passes++ } else { "  FAIL $name"; $script:failures++ }
}
. (Join-Path $PSScriptRoot 'lib\CleanSlate.ps1')
. (Join-Path $PSScriptRoot 'lib\Isolation.ps1')
[void](Set-GhozttyTestIsolation -Tag 't1850')
. (Join-Path $PSScriptRoot 'lib\TestDesktop.ps1')
. (Join-Path $PSScriptRoot 'lib\ChromeGeometry.ps1')
. (Join-Path $PSScriptRoot 'lib\PaintWait.ps1')
Add-Type -AssemblyName System.Drawing

function Get-Panes($top) { @(Get-TestChildWindows -Window $top -Class 'GhozttyTerminal' | Where-Object Visible) }
function Get-Sidebar($top) { @(Get-TestChildWindows -Window $top -Class 'GhozttyPaneSidebar') | Select-Object -First 1 }
# Zig's @round is half-away-from-zero; .NET's default is banker's.
function Px([double]$Dip) { [int][math]::Round($Dip * $script:scale, [MidpointRounding]::AwayFromZero) }
# pane_elevation.zig: the margin/gap, and the card's rim inset.
function Get-MarginPx { [math]::Max((Px 10), 1) }
function Get-InsetPx { [math]::Max([int][math]::Ceiling(0.5 * $script:scale), 1) }
# The expanded column (T2290): the rail's card at the panel's width in the
# rail's insets - the panes' margin leading, none trailing.
function Get-PanelColumnPx([double]$Dip) { (Get-MarginPx) + (Px $Dip) }
# A pane's glass sheet over one desk pixel on the black terminal
# (pane_elevation.glassMix): 40% black mixed in LINEAR light, so the desk keeps
# 60% of its linear value - not of its sRGB one.
function Get-PaneSheet($desk) {
    if ($null -eq $desk) { return $null }
    $f = {
        param($v)
        $c = $v / 255.0
        $lin = if ($c -le 0.04045) { $c / 12.92 } else { [math]::Pow(($c + 0.055) / 1.055, 2.4) }
        $lin *= 0.6
        $out = if ($lin -le 0.0031308) { $lin * 12.92 } else { 1.055 * [math]::Pow($lin, 1 / 2.4) - 0.055 }
        [int][math]::Round($out * 255)
    }
    return [pscustomobject]@{ R = (& $f $desk.R); G = (& $f $desk.G); B = (& $f $desk.B) }
}

# The ocean desk on a dark theme: dark, blue above red, and neither the black
# terminal nor a neutral gray (pane-elevation.ps1's oracle).
function Test-DeskPixel($c) {
    if ($null -eq $c) { return $false }
    $sum = $c.R + $c.G + $c.B
    return ($c.B -gt $c.R + 12) -and ($sum -gt 45) -and ($sum -lt 3 * 140)
}
function Get-ColorDistance($a, $b) {
    return [math]::Abs($a.R - $b.R) + [math]::Abs($a.G - $b.G) + [math]::Abs($a.B - $b.B)
}
function Fmt($c) { if ($null -eq $c) { 'null' } else { "$($c.R),$($c.G),$($c.B)" } }

# T1894: the sidebar's card casts its shadow onto the grid margin the way the
# pane's card beside it does. Both are the same card painter's shadow, so at
# mid-height the margin is symmetric: the pixel j out from the sidebar's card
# matches the pixel j out from the pane's. Clipped at the column's edge, the
# side next to the sidebar is the bare desk under only the pane's faint tail.
function Test-MarginShadow($shot, $sb, [string]$Label) {
    $m = Get-MarginPx
    $y = [int](($sb.Top + $sb.Bottom) / 2)
    $worst = 0
    foreach ($j in 0, 1) {
        $nearCard = Get-TestPixel -Shot $shot -X ($sb.Right + $j) -Y $y
        $nearPane = Get-TestPixel -Shot $shot -X ($sb.Right + $m - 1 - $j) -Y $y
        # Brightness, not colour distance: the desk's hue drifts a unit or two
        # across the margin on its own; the shadow is what darkens it. Clipped
        # (before T1894) the card's side reads 5-26 brighter; cast, 0-2.
        $d = if ($null -ne $nearCard -and $null -ne $nearPane) {
            [math]::Abs(($nearCard.R + $nearCard.G + $nearCard.B) - ($nearPane.R + $nearPane.G + $nearPane.B))
        } else { 999 }
        "  ${Label}: margin $j px from the card=$(Fmt $nearCard), $j px from the pane=$(Fmt $nearPane) (brightness gap $d)"
        $worst = [math]::Max($worst, $d)
    }
    Assert "${Label}: the card's shadow falls on the grid margin as the pane's does (worst brightness gap $worst)" ($worst -le 3)
}

# The collapse/expand toggle (pane_sidebar.zig toggleRect) with the elevated
# insets: the rail's first item, and the panel header's first item on the
# same pixels (T2289).
function Get-ToggleCenter($sb) {
    $m = Get-MarginPx; $card = Px 52; $tile = Px 28
    $inset = [int][math]::Truncate(($card - $tile) / 2)
    return @{ X = $sb.Left + $m + $inset + [int]($tile / 2); Y = $sb.Top + $m + $inset + [int]($tile / 2) }
}
function Click($top, $target, $pt) {
    return Send-TestMouse -Window $top -Target ([IntPtr]$target) -X $pt.X -Y $pt.Y -Action click
}
# The column once it has LANDED near `$Want`: within a pixel and the same
# width on two reads in a row (T2406). The column follows the grid's glide,
# whose follower spends frames a pixel short of its place, so the first read
# within a pixel can be mid-glide - and every edge measured from it stale.
function Wait-SidebarWidth($top, [int]$Want, [int]$Ms = 4000) {
    $deadline = (Get-Date).AddMilliseconds($Ms)
    $last = $null
    do {
        $sb = Get-Sidebar $top
        if ($null -ne $sb -and [math]::Abs($sb.Width - $Want) -le 1) {
            if ($null -ne $last -and $last.Width -eq $sb.Width -and $last.Right -eq $sb.Right) { return $sb }
            $last = $sb
        } else { $last = $null }
        Start-Sleep -Milliseconds 200
    } while ((Get-Date) -lt $deadline)
    return (Get-Sidebar $top)
}
# A PrintWindow of the top-level window; $null (with the reason) when the
# capture came back empty.
function Get-Shot($top, [string]$Name) {
    $shot = Get-TestChromePixels -Window $top
    $distinct = Get-TestDistinctColors -Shot $shot -Whole
    if ($distinct -lt 4) {
        Close-TestWindowPixels $shot
        "  capture for $Name came back empty ($distinct colors)"
        return $null
    }
    try { $shot.Bitmap.Save((Join-Path $env:TEMP "t1850-$Name.png"), [System.Drawing.Imaging.ImageFormat]::Png) } catch { }
    return $shot
}

. (Join-Path $PSScriptRoot 'lib\Transcript.ps1')
$transcript = New-TestTranscript -Name 't1850'

Start-TestForegroundWatch
$td = New-TestDesktop -Interactive:$Interactive
$launched = @()
$script:reachedEnd = $false
$script:scale = 1.0

& {
try {
    [void](Stop-RepoGhoztty -Exe $Exe -AppOnly -SettleMs 500)
    Assert-GhozttyPrivateEndpoint -Exe $Exe
    $errlog = Join-Path $tmp 'app-stderr.log'
    # The default style is elevated; a black terminal makes the desk the only
    # blue thing in the window.
    $app = Start-OnTestDesktop -Exe $Exe -StdErr $errlog -Arguments @('--config-default-files=false', '--macos-pane-header=false',
        '--session-persistence=false', '--background=#000000', '--unfocused-split-opacity=1')
    Start-Sleep -Seconds 3
    $top = Wait-TestWindow -ProcessId $app.Pid -Class 'GhozttyWindow'
    if ($top -eq [IntPtr]::Zero) { "  SETUP FAIL: top window not found"; $script:failures++; return }
    Assert "window is NOT enumerable on the interactive desktop" (-not (Test-TestDesktopLeak -ProcessId $app.Pid))
    $dpi = Get-TestWindowDpi -Window $top
    if ($dpi -gt 0) { $script:scale = $dpi / 96.0 }
    $m = Get-MarginPx; $i = Get-InsetPx
    "  (window dpi $dpi, scale $($script:scale), margin $m, rim $i)"
    # Wide enough for the expanded panel (>= 720 DIP).
    [void](Set-TestWindowSize -Window $top -Width (Px 1100) -Height (Px 700))
    Start-Sleep -Milliseconds 800

    "== 1: the rail is 10 + 52 DIP, and the rail-to-pane gutter is the edge-to-rail one"
    $sb = Get-Sidebar $top
    Assert "a GhozttyPaneSidebar child exists and is visible" ($null -ne $sb -and $sb.Visible)
    if ($null -eq $sb) { return }
    $railW = (Get-MarginPx) + (Px 52)
    if ($NegativeControl) {
        "  NEGATIVE CONTROL: expecting the flat style's 76 DIP rail - this run MUST fail"
        $railW = Px 76
    }
    Assert "the rail column is Mac's elevated 62 DIP ($($sb.Width) vs $railW)" ([math]::Abs($sb.Width - $railW) -le 1)
    $panes = @(Get-Panes $top)
    Assert "setup: one visible pane ($($panes.Count))" ($panes.Count -eq 1)
    if ($panes.Count -lt 1) { return }
    $p = $panes[0]
    $gutter = $p.Left - $sb.Right - $i
    Assert "the pane starts one grid margin after the rail ($gutter vs $m)" ($gutter -eq $m)

    "== 2: the desk runs under the rail"
    $shot = Get-Shot $top 'rail'
    Assert "the window capture has content" ($null -ne $shot)
    if ($null -ne $shot) {
        try {
            $midY = [int](($sb.Top + $sb.Bottom) / 2)
            $lead = Get-TestPixel -Shot $shot -X ($sb.Left + [int][math]::Floor($m / 2)) -Y $midY
            $cardY = $sb.Bottom - (Px 60)
            $card = Get-TestPixel -Shot $shot -X ($sb.Left + $m + (Px 22)) -Y $cardY
            $deskAtCard = Get-TestPixel -Shot $shot -X ($sb.Left + [int][math]::Floor($m / 2)) -Y $cardY
            $y = $sb.Top + 2
            $inCol = Get-TestPixel -Shot $shot -X ($sb.Right - 2) -Y $y
            $inGrid = Get-TestPixel -Shot $shot -X ($sb.Right + 1) -Y $y
            "  leading inset=$(Fmt $lead) card=$(Fmt $card) column-edge=$(Fmt $inCol) grid-margin=$(Fmt $inGrid)"
            Assert "the rail's leading inset is the ocean desk, not the terminal background" (Test-DeskPixel $lead)
            # An unfocused pane's glass sheet (T2290, Mac 351868cb5): black at
            # pane_elevation.GLASS_TINT (40%) over the desk - and no wash.
            $want = Get-PaneSheet $deskAtCard
            $dg = if ($null -ne $want -and $null -ne $card) { Get-ColorDistance $card $want } else { 999 }
            "  desk beside the card=$(Fmt $deskAtCard) glass expected=$(Fmt $want) (distance $dg)"
            Assert "the rail's card is a pane's sheet: the desk under 40% terminal background, no wash (distance $dg)" ($dg -le 9)
            Assert "the desk shows through the rail's card (blue over red)" ($null -ne $card -and $card.B -ge $card.R + 6)
            Assert "the column's top inset is the desk too" (Test-DeskPixel $inCol)
            $d = Get-ColorDistance $inCol $inGrid
            Assert "the column meets the grid margin without a seam (distance $d)" ($d -le 24)
            Test-MarginShadow $shot $sb 'rail'
        } finally { Close-TestWindowPixels $shot }
    }

    "== 3: expanded, the rail's card is wider - an unfocused pane's card in the same insets"
    $r = Click $top $sb.Hwnd (Get-ToggleCenter $sb)
    Assert "toggle click delivered" $r
    $panelW = Get-PanelColumnPx 240
    $sb = Wait-SidebarWidth $top $panelW
    Assert "the expanded column is the 240 DIP card in the rail's insets ($($sb.Width) vs $panelW)" ($null -ne $sb -and [math]::Abs($sb.Width - $panelW) -le 1)
    Start-Sleep -Milliseconds 500
    $p = (@(Get-Panes $top))[0]
    $gutter = $p.Left - $sb.Right - $i
    Assert "the pane starts one grid margin after the panel ($gutter vs $m)" ($gutter -eq $m)
    $shot = Get-Shot $top 'panel'
    Assert "the window capture has content" ($null -ne $shot)
    if ($null -ne $shot) {
        try {
            $y = $sb.Bottom - (Px 24)
            $panel = Get-TestPixel -Shot $shot -X ($sb.Left + [int]($sb.Width / 2)) -Y $y
            $lead = Get-TestPixel -Shot $shot -X ($sb.Left + [int][math]::Floor($m / 2)) -Y $y
            $inner = Get-TestPixel -Shot $shot -X ($sb.Right - (Px 8)) -Y $y
            $desk = Get-TestPixel -Shot $shot -X ($sb.Right + 1) -Y $y
            "  card=$(Fmt $panel) leading-margin=$(Fmt $lead) inside-edge=$(Fmt $inner) margin-desk=$(Fmt $desk)"
            # The same margin the rail keeps from the window's edge: a card on
            # the desk, not a panel down the window's side.
            Assert "the expanded card's leading margin is the ocean desk, as the rail's is" (Test-DeskPixel $lead)
            Assert "the desk shows through the card (blue over red)" ($null -ne $panel -and $panel.B -ge $panel.R + 6)
            # An unfocused pane's glass sheet over the desk a few pixels away:
            # black at 40%, no wash (the old panel's 38% + 6% wash is gone).
            $want = Get-PaneSheet $desk
            $dg = if ($null -ne $want -and $null -ne $inner) { Get-ColorDistance $inner $want } else { 999 }
            "  pane sheet expected beside the desk=$(Fmt $want) (distance $dg)"
            Assert "the card is a pane's glass sheet: 40% terminal background over the desk, no wash (distance $dg)" ($dg -le 9)
            Test-MarginShadow $shot $sb 'expanded'
        } finally { Close-TestWindowPixels $shot }
    }

    "== 4: the toggle brings the 62 DIP rail back"
    [void](Click $top $sb.Hwnd (Get-ToggleCenter $sb))
    $sb = Wait-SidebarWidth $top $railW
    Assert "back to the rail ($($sb.Width))" ($null -ne $sb -and [math]::Abs($sb.Width - $railW) -le 1)

    Assert "no crash" (-not ($app.Process -and $app.Process.HasExited))
    [void](Stop-RepoGhoztty -Exe $Exe -AppOnly -SettleMs 500)

    "== 7: beside the tab strip the column runs the window's height (T1900)"
    $errlog3 = Join-Path $tmp 'app-stderr-strip.log'
    $app = Start-OnTestDesktop -Exe $Exe -StdErr $errlog3 -Arguments @('--config-default-files=false', '--macos-pane-header=false',
        '--session-persistence=false', '--background=#000000', '--unfocused-split-opacity=1',
        '--window-show-tab-bar=always')
    Start-Sleep -Seconds 3
    $top = Wait-TestWindow -ProcessId $app.Pid -Class 'GhozttyWindow'
    if ($top -eq [IntPtr]::Zero) { "  SETUP FAIL: strip top window not found"; $script:failures++; return }
    [void](Set-TestWindowSize -Window $top -Width (Px 1100) -Height (Px 700))
    Start-Sleep -Milliseconds 800
    $cr = Get-TestWindowRect -Window $top -Client
    $sb = Get-Sidebar $top
    $regions = Get-TestStripRegions -Window $top -Exe $Exe
    $p = (@(Get-Panes $top))[0]
    Assert "setup: a sidebar, a strip and a pane" ($null -ne $sb -and $null -ne $regions -and $null -ne $p)
    if ($null -eq $sb -or $null -eq $regions -or $null -eq $p) { return }
    $colRight = $sb.Right - $cr.Left
    $wantTop = $cr.Top
    if ($NegativeControl) { $wantTop = $cr.Top + $regions.Band.Bottom }
    "  column top=$($sb.Top - $cr.Top) right=$colRight; band left=$($regions.Band.Left) bottom=$($regions.Band.Bottom); first tab=$($regions.Tabs[0].Left)"
    Assert "the column starts at the client's top, beside the strip ($($sb.Top - $cr.Top))" ($sb.Top -eq $wantTop)
    Assert "the strip starts at the column's edge (band $($regions.Band.Left) vs $colRight + $(Px 4))" ($regions.Band.Left -eq $colRight + (Px 4))
    Assert "the first tab sits right of the column ($($regions.Tabs[0].Left) >= $colRight)" ($null -ne $regions.Tabs[0] -and $regions.Tabs[0].Left -ge $colRight)
    $gap = ($p.Top - $i) - ($cr.Top + $regions.Band.Bottom)
    Assert "the tabs sit one 10 DIP gap above the panes ($gap vs $m)" ($gap -eq $m)
    # The strip's row of the column: a drag handle, not a sidebar click.
    $hx = $sb.Left + [int]($sb.Width / 2); $hy = $cr.Top + [int]($regions.Band.Bottom / 2)
    $lp = [IntPtr](([int64]($hy -band 0xFFFF) -shl 16) -bor [int64]($hx -band 0xFFFF))
    $hitCol = [int](Invoke-TestMessage -Window ([IntPtr]$sb.Hwnd) -Message 0x0084 -LParam $lp)
    $hitWin = [int](Invoke-TestMessage -Window $top -Message 0x0084 -LParam $lp)
    Assert "the column is click-through beside the strip (HTTRANSPARENT, got $hitCol)" ($hitCol -eq -1)
    Assert "the window answers HTCAPTION there, so it drags (got $hitWin)" ($hitWin -eq 2)
    $shot = Get-Shot $top 'beside-strip'
    Assert "the strip window capture has content" ($null -ne $shot)
    if ($null -ne $shot) {
        try {
            # Halfway down the strip's row: the rail's card is there, with the
            # desk in the column's leading inset. Not section 2's 30% formula:
            # this high up the card's sheen lifts it, so the question is only
            # whether the card's material is drawn here at all - without the
            # reach this pixel is the strip's own glass, the desk a few pixels
            # from the inset sample.
            $card = Get-TestPixel -Shot $shot -X ($sb.Left + $m + (Px 22)) -Y $hy
            $lead = Get-TestPixel -Shot $shot -X ($sb.Left + [int][math]::Floor($m / 2)) -Y $hy
            $dg = if ($null -ne $lead -and $null -ne $card) { Get-ColorDistance $card $lead } else { 0 }
            "  beside the strip: leading inset=$(Fmt $lead) card=$(Fmt $card) (distance $dg)"
            Assert "the column's leading inset beside the strip is the desk" (Test-DeskPixel $lead)
            Assert "the rail's card runs up beside the strip: its glass, not the bare desk (distance $dg)" ($dg -ge 15 -and $card.B -ge $card.R + 6)
        } finally { Close-TestWindowPixels $shot }
    }
    # The toggle is a strip's height lower than in section 3, and still
    # expands.
    $reach = $regions.Band.Bottom
    $pin = Get-ToggleCenter $sb
    $pin.Y += $reach
    [void](Click $top $sb.Hwnd $pin)
    $sb = Wait-SidebarWidth $top (Get-PanelColumnPx 240)
    Assert "the rail's toggle, below the strip's row, still expands ($($sb.Width) vs $(Get-PanelColumnPx 240))" ($null -ne $sb -and [math]::Abs($sb.Width - (Get-PanelColumnPx 240)) -le 1)
    Start-Sleep -Milliseconds 500
    $regions = Get-TestStripRegions -Window $top -Exe $Exe
    $colRight = $sb.Right - $cr.Left
    Assert "the strip follows the expanded panel's edge (band $($regions.Band.Left) vs $colRight + $(Px 4))" ($null -ne $regions -and $regions.Band.Left -eq $colRight + (Px 4))
    Assert "no crash" (-not ($app.Process -and $app.Process.HasExited))
    [void](Stop-RepoGhoztty -Exe $Exe -AppOnly -SettleMs 500)

    "== 6: --macos-pane-glass=false keeps the opaque card"
    $errlog2 = Join-Path $tmp 'app-stderr-solid.log'
    $app = Start-OnTestDesktop -Exe $Exe -StdErr $errlog2 -Arguments @('--config-default-files=false', '--macos-pane-header=false',
        '--session-persistence=false', '--background=#000000', '--unfocused-split-opacity=1', '--macos-pane-glass=false',
        '--window-show-tab-bar=always')
    Start-Sleep -Seconds 3
    $top = Wait-TestWindow -ProcessId $app.Pid -Class 'GhozttyWindow'
    if ($top -eq [IntPtr]::Zero) { "  SETUP FAIL: second top window not found"; $script:failures++; return }
    [void](Set-TestWindowSize -Window $top -Width (Px 1100) -Height (Px 700))
    Start-Sleep -Milliseconds 800
    $sb = Get-Sidebar $top
    # T1900: solid panes keep the column under the chrome, the strip full width.
    $cr = Get-TestWindowRect -Window $top -Client
    $regions = Get-TestStripRegions -Window $top -Exe $Exe
    if ($null -ne $sb -and $null -ne $regions) {
        Assert "solid: the column starts under the strip ($($sb.Top - $cr.Top) vs $($regions.Band.Bottom))" ($sb.Top - $cr.Top -eq $regions.Band.Bottom)
        Assert "solid: the strip starts at the window's edge (band $($regions.Band.Left))" ($regions.Band.Left -eq (Px 4))
    } else { Assert "solid: a sidebar and a strip" $false }
    $shot = Get-Shot $top 'rail-solid'
    Assert "the solid window capture has content" ($null -ne $shot)
    if ($null -ne $shot -and $null -ne $sb) {
        try {
            $card = Get-TestPixel -Shot $shot -X ($sb.Left + (Get-MarginPx) + (Px 22)) -Y ($sb.Bottom - (Px 60))
            "  solid rail card=$(Fmt $card)"
            Assert "the rail's card is the card material, not the desk" (-not (Test-DeskPixel $card))
            Test-MarginShadow $shot $sb 'solid rail'
        } finally { Close-TestWindowPixels $shot }
    }
    # T2289: the toggle expands the solid window too, and the panel's header
    # toggle - on the same pixels - collapses it straight back to the rail.
    $railSolid = $sb.Width
    [void](Click $top $sb.Hwnd (Get-ToggleCenter $sb))
    $sb = Wait-SidebarWidth $top (Get-PanelColumnPx 240)
    Assert "solid: the toggle expands the panel ($($sb.Width) vs $(Get-PanelColumnPx 240))" ($null -ne $sb -and [math]::Abs($sb.Width - (Get-PanelColumnPx 240)) -le 1)
    Start-Sleep -Milliseconds 500
    [void](Click $top $sb.Hwnd (Get-ToggleCenter $sb))
    $sb = Wait-SidebarWidth $top $railSolid
    Assert "solid: the panel's toggle collapses it back to the rail ($($sb.Width) vs $railSolid)" ($null -ne $sb -and [math]::Abs($sb.Width - $railSolid) -le 1)

    Assert "no crash" (-not ($app.Process -and $app.Process.HasExited))
    [void](Stop-RepoGhoztty -Exe $Exe -AppOnly -SettleMs 500)

    "== 8: on a light theme the rail's shadow falls on the grid margin too (T1894)"
    $errlog4 = Join-Path $tmp 'app-stderr-light.log'
    $app = Start-OnTestDesktop -Exe $Exe -StdErr $errlog4 -Arguments @('--config-default-files=false', '--macos-pane-header=false',
        '--session-persistence=false', '--background=#ffffff', '--foreground=#000000', '--unfocused-split-opacity=1')
    Start-Sleep -Seconds 3
    $top = Wait-TestWindow -ProcessId $app.Pid -Class 'GhozttyWindow'
    if ($top -eq [IntPtr]::Zero) { "  SETUP FAIL: light top window not found"; $script:failures++; return }
    [void](Set-TestWindowSize -Window $top -Width (Px 1100) -Height (Px 700))
    Start-Sleep -Milliseconds 800
    $sb = Get-Sidebar $top
    $shot = Get-Shot $top 'rail-light'
    Assert "the light window capture has content" ($null -ne $shot -and $null -ne $sb)
    if ($null -ne $shot -and $null -ne $sb) {
        try { Test-MarginShadow $shot $sb 'light rail' } finally { Close-TestWindowPixels $shot }
    }

    Assert "no crash" (-not ($app.Process -and $app.Process.HasExited))
    $launched += $script:GhozttyTestDesktopPids
    [void](Stop-RepoGhoztty -Exe $Exe -AppOnly -SettleMs 500)

    "== 9: on a translucent window the rail's desk takes background-opacity, its card stays opaque (T1905)"
    # pane-elevation.ps1 run 1b2's shape: ONE window (every new window draws a
    # random desk variant), read translucent, toggled opaque, read again. Solid
    # panes, so the card is coverage 255 and must not move at all.
    $errlog5 = Join-Path $tmp 'app-stderr-translucent.log'
    $app = Start-OnTestDesktop -Exe $Exe -StdErr $errlog5 -Arguments @('--config-default-files=false', '--macos-pane-header=false',
        '--session-persistence=false', '--background=#000000', '--unfocused-split-opacity=1', '--macos-pane-glass=false',
        '--background-opacity=0.5', '--keybind=ctrl+alt+f8=toggle_background_opacity')
    Start-Sleep -Seconds 3
    $top = Wait-TestWindow -ProcessId $app.Pid -Class 'GhozttyWindow'
    if ($top -eq [IntPtr]::Zero) { "  SETUP FAIL: translucent top window not found"; $script:failures++; return }
    [void](Set-TestWindowSize -Window $top -Width (Px 1100) -Height (Px 700))
    Start-Sleep -Milliseconds 800
    $sb = Get-Sidebar $top
    $p = (@(Get-Panes $top))[0]
    Assert "translucent: a sidebar and a pane" ($null -ne $sb -and $null -ne $p)
    if ($null -eq $sb -or $null -eq $p) { return }
    $m = Get-MarginPx
    $ty = [int](($sb.Top + $sb.Bottom) / 2)
    $leadX = $sb.Left + [int][math]::Floor($m / 2)
    $cardX = $sb.Left + $m + (Px 22)
    $cardY = $sb.Bottom - (Px 60)
    function Read-Column($shot) {
        return @{ Lead = (Get-TestPixel -Shot $shot -X $leadX -Y $ty -ChildOk); Card = (Get-TestPixel -Shot $shot -X $cardX -Y $cardY -ChildOk) }
    }
    $shot = Get-TestChromePixels -Window $top
    try { $tr = Read-Column $shot; $shot.Bitmap.Save((Join-Path $env:TEMP 't1905-translucent.png'), [System.Drawing.Imaging.ImageFormat]::Png) } catch { } finally { Close-TestWindowPixels $shot }
    "  translucent: leading inset=$(Fmt $tr.Lead) card=$(Fmt $tr.Card)"
    Assert "translucent: toggle_background_opacity delivered" (Send-TestKeys -Window $top -Target ([IntPtr]$p.Hwnd) -Modifiers ctrl, alt -Key f8)
    $op = $null
    if ($null -ne $tr.Lead) {
        $trSum = $tr.Lead.R + $tr.Lead.G + $tr.Lead.B
        $w = Wait-TestPaint -Window $top -Chrome -KeepShot -Until {
            param($s)
            $c = Get-TestPixel -Shot $s -X $leadX -Y $ty -ChildOk
            ($null -ne $c) -and ([math]::Abs(($c.R + $c.G + $c.B) - $trSum) -gt 12)
        }
        try { $op = Read-Column $w.Shot } finally { Close-TestWindowPixels $w.Shot }
        "  toggled opaque after $($w.ElapsedMs)ms (met=$($w.Met)): leading inset=$(Fmt $op.Lead) card=$(Fmt $op.Card)"
    }
    if ($null -eq $tr.Lead -or $null -eq $op -or $null -eq $op.Lead -or $null -eq $tr.Card -or $null -eq $op.Card) {
        Assert "translucent: the column's pixels were on both captures" $false
    } else {
        Assert "translucent: toggled opaque, the rail's leading inset is the ocean desk" (Test-DeskPixel $op.Lead)
        $dev = [math]::Max([math]::Max([math]::Abs($tr.Lead.R - $op.Lead.R / 2), [math]::Abs($tr.Lead.G - $op.Lead.G / 2)), [math]::Abs($tr.Lead.B - $op.Lead.B / 2))
        Assert "translucent: the rail's desk is half the opaque desk, as the grid's is (max channel deviation $dev)" ($dev -le 3)
        $dc = Get-ColorDistance $tr.Card $op.Card
        Assert "translucent: the rail's card is the same opaque card either way (distance $dc)" ($dc -le 3)
    }
    Assert "no crash" (-not ($app.Process -and $app.Process.HasExited))
    $launched += $script:GhozttyTestDesktopPids
    $script:reachedEnd = $true
} catch {
    "  FAIL body threw: $($_.Exception.Message)"
    $script:failures++
} finally {
    Remove-TestDesktop
    [void](Stop-RepoGhoztty -Exe $Exe -AppOnly -SettleMs 500)
}

Assert "the body ran to its last section" ($script:reachedEnd -eq $true)
$fgSeen = @(Stop-TestForegroundWatch)
if (-not $Interactive -and $env:GHOZTTY_TEST_INTERACTIVE -ne '1') {
    $launched = @($launched | Select-Object -Unique)
    Assert "the foreground watcher actually sampled (negative control)" ($fgSeen.Count -gt 0)
    $leaked = @($launched | Where-Object { $fgSeen -contains $_ })
    Assert "no test-desktop app ever became foreground on the interactive desktop" ($leaked.Count -eq 0)
}
Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue

} 2>&1 | Tee-Object -FilePath $transcript

Complete-TestBody  # T1039: the run reached the end of its body

if ($script:failures -eq 0 -and -not $NegativeControl) {
    $repo = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $repo 'scripts\guard-due.ps1') `
        update -Guard pane-sidebar-elevated -Repo $repo 2>&1 | ForEach-Object { "  $_" }
}

""
exit (Complete-TestTranscript -Name 't1850' -Path $transcript `
        -Label 'T1850 ACCEPTANCE' -Pass $script:passes -Fail $script:failures).Code
