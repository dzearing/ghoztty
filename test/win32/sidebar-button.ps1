# @parallel-unsafe - the same hover-capture pixel probes as chrome-button.ps1,
# which read unchanged frames beside other workers (T4550).
# The sidebar's buttons are the shared chrome button (T4550).
#
# T4549 made the tab strip's "+", chevron, menu and tab close one component
# (`chrome_button.zig` + `chrome_button_paint.zig`). The user's report named the
# sidebar's buttons too - "the left nav buttons (new window), 'show only this
# windows panes'" - which each had a painter of their own: the header's "+",
# the all-windows toggle and the collapse toggle drew their mark in the PRIMARY
# text colour beside grey neighbours, and a row's / header's hover buttons were
# a CIRCLE washed over the row even at rest, with a mark that brightened on
# hover. This checks they now come out as the strip's button.
#
# What is probed, off real pixels, per button, against the tab strip's "+" in
# the same frame:
#   - REST: no fill - the square's fill edge and corner read as the surface.
#     (The circle's wash made a row button's edge read lit at rest.)
#   - HOVER: a fill whose top edge is lit by the SAME step off its surface as
#     the strip "+"'s, ROUNDED (the 4 DIP radius cuts the inset corner away)
#     and inset in the square (its outer corner stays the surface).
#   - SIZE: the lit fill spans the variant's painted square less the inset on
#     each side: the strip "+"'s own span for the standard buttons (header,
#     toggle, rail +), 20 DIP less the inset for the compact row buttons.
#   - ONE INK: the mark keeps its rest colour on hover, and every sidebar
#     button rests in one mark colour, grey - never brighter than the strip
#     "+"'s step off its own surface by more than the surfaces explain.
#
# Run in the GDI chrome and the composited chrome, at 1.0 and 1.5 scale (the
# debug build's WM_APP_TEST_DPICHANGED, T1579): four launches.
#
# ORACLE: the background test desktop, the app's own capture-hover
# (lib\HoverCapture.ps1), button centres from the app's `pane sidebar rows`
# line - a background desktop cannot be photographed for geometry.
#
# NEGATIVE CONTROL: -NegativeControl asserts the header x is FILLED at rest,
# which a correct build never does, so that run must end red.
#
#   powershell -NoProfile -File test\win32\sidebar-button.ps1
param(
    [string]$ExePath,
    [switch]$Interactive,
    [switch]$NegativeControl,
    # Run one pass only: 'gdi' or 'comp', at scale 1.0 or 1.5 (diagnosis).
    [string]$Only
)

. (Join-Path $PSScriptRoot 'lib\CleanSlate.ps1')
$ErrorActionPreference = 'Continue'
$repo = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
$exe = Join-Path $repo 'zig-out\bin\ghoztty.exe'
if (-not (Test-Path $exe)) { $exe = 'D:\git\ghoztty\zig-out\bin\ghoztty.exe' }
if ($ExePath) { $exe = $ExePath }
$env:GHOZTTY_PIPE_SUFFIX = "-sidebarbtn$PID"

. (Join-Path $PSScriptRoot 'lib\TestDesktop.ps1')
. (Join-Path $PSScriptRoot 'lib\ChromeGeometry.ps1')
. (Join-Path $PSScriptRoot 'lib\TestScore.ps1')
Add-Type -AssemblyName System.Drawing

$script:pass = 0
$script:fail = 0
function Assert([bool]$cond, [string]$label) {
    if ($cond) { $script:pass++; Write-Host "PASS  $label" }
    else { $script:fail++; Write-Host "FAIL  $label" -ForegroundColor Red }
}

function Stop-RepoInstances { [void](Stop-RepoGhoztty -Exe $exe -AppOnly -SettleMs 500) }

# A screen point's brightest-channel sum in a capture, or -1 off it.
function Get-Lum($shot, [int]$sx, [int]$sy) {
    if ($null -eq $shot) { return -1 }
    $x = $sx - $shot.Left; $y = $sy - $shot.Top
    if ($x -lt 0 -or $y -lt 0 -or $x -ge $shot.Bitmap.Width -or $y -ge $shot.Bitmap.Height) { return -1 }
    $p = $shot.Bitmap.GetPixel($x, $y)
    return ([int]$p.R + [int]$p.G + [int]$p.B)
}
function Get-MaxLum($shot, [int]$l, [int]$t, [int]$r, [int]$b) {
    $max = -1
    for ($y = $t; $y -lt $b; $y++) { for ($x = $l; $x -lt $r; $x++) { $v = Get-Lum $shot $x $y; if ($v -gt $max) { $max = $v } } }
    return $max
}
# The lit span along screen row $sy through a fill whose edge reads $lum: from
# $cx outward while the pixel stays within 3 of it.
# A mark drawn over the fill is brighter than it (dark theme: this script pins
# a black background), so the span counts every pixel at least as bright as the
# fill edge - the mark does not break it.
function Get-Span($shot, [int]$cx, [int]$sy, [int]$lum, [int]$limit) {
    $l = $cx; $r = $cx
    while ($l -gt $cx - $limit -and (Get-Lum $shot ($l - 1) $sy) -ge $lum - 3) { $l-- }
    while ($r -lt $cx + $limit -and (Get-Lum $shot ($r + 1) $sy) -ge $lum - 3) { $r++ }
    return ($r - $l + 1)
}

$script:errlog = $null
function Get-RowsLine { @(Get-Content $script:errlog -ErrorAction SilentlyContinue | Where-Object { $_ -match 'pane sidebar rows ' }) | Select-Object -Last 1 }
function Get-Pt([string]$line, [string]$key) {
    if ($line -match "(?:^|[ ;])$key=(-?\d+),(-?\d+)") { return @{ X = [int]$Matches[1]; Y = [int]$Matches[2] } }
    return $null
}
function Wait-Until([scriptblock]$Cond, [int]$Ms = 5000) {
    $deadline = (Get-Date).AddMilliseconds($Ms)
    do { if (& $Cond) { return $true }; Start-Sleep -Milliseconds 200 } while ((Get-Date) -lt $deadline)
    return $false
}
function Get-Sidebar($top) { @(Get-TestChildWindows -Window $top -Class 'GhozttyPaneSidebar') | Select-Object -First 1 }

# One launch: $Gdi picks the chrome path, $Dpi the scale (96 or 144).
function Invoke-Pass([bool]$Gdi, [int]$Dpi) {
    $tag = "$(if ($Gdi) { 'gdi' } else { 'comp' }) @$([Math]::Round($Dpi / 96.0, 2))"
    Write-Host "== $tag"
    Stop-RepoInstances
    if ($Gdi) { $env:GHOZTTY_COMP_CHROME = '0' } else { Remove-Item Env:GHOZTTY_COMP_CHROME -ErrorAction SilentlyContinue }
    $script:errlog = Join-Path $env:TEMP "ghoztty-sidebarbtn-stderr-$PID.log"
    Remove-Item $script:errlog -ErrorAction SilentlyContinue
    $app = Start-OnTestDesktop -Exe $exe -StdErr $script:errlog -Arguments @(
        '--config-default-files=false', '--background=#000000', '--window-show-tab-bar=always',
        '--macos-pane-style=flat', '--session-persistence=false')
    try {
        $top = Wait-TestWindow -ProcessId $app.Pid -Class 'GhozttyWindow'
        if ($top -eq [IntPtr]::Zero) { Assert $false "$tag setup: top window found"; return }
        [void](Set-TestWindowSize -Window $top -Width 1400 -Height 800)
        # The box's own scale is whatever its monitor runs at (125% on the
        # loop's box), so the target is set explicitly whenever it differs.
        $dpi0 = [int](Get-TestWindowDpi -Window $top)
        if ($dpi0 -ne $Dpi) {
            $WM_APP_TEST_DPICHANGED = 0x8000 + 38
            [void](Send-TestRawMessage -Window ([IntPtr]$top) -Message $WM_APP_TEST_DPICHANGED -WParam ([IntPtr]$Dpi) -LParam ([IntPtr]0))
        }
        $scale = $Dpi / 96.0
        # The handshake: the sidebar re-measures its text at the new scale and
        # says so.
        $want = '{0:N2}' -f $scale
        [void](Wait-Until { $ml = @(Get-Content $script:errlog -ErrorAction SilentlyContinue | Where-Object { $_ -match 'pane sidebar text metrics' }) | Select-Object -Last 1; $ml -match "scale=$([regex]::Escape($want))" } 6000)
        $metricsLine = @(Get-Content $script:errlog -ErrorAction SilentlyContinue | Where-Object { $_ -match 'pane sidebar text metrics' }) | Select-Object -Last 1
        Write-Host "INFO  $tag window dpi $dpi0 -> $Dpi; sidebar: $(if ($metricsLine -match 'scale=(\S+)') { $Matches[1] } else { '?' })"
        $px = { param([double]$d) Get-TestChromeDip -Dip $d -Scale $scale }
        $inset = & $px 2.0
        $script:radius = & $px 4.0
        $composed = -not $Gdi

        # The strip's "+", the reference button, in screen coordinates.
        $reg = $null
        [void](Wait-Until { $script:reg = Get-TestStripRegions -Window $top -Exe $exe; $null -ne $script:reg -and $null -ne $script:reg.NewTab })
        $reg = $script:reg
        $m = Get-TestChromeMetrics -Window $top -StripVisible $true
        if ($null -eq $reg -or $null -eq $reg.NewTab) { Assert $false "$tag setup: the strip published its + rect"; return }
        $ref = @{
            Cx = $m.ClientLeft + [int][Math]::Truncate(($reg.NewTab.Left + $reg.NewTab.Right) / 2)
            Cy = $m.ClientTop + $m.StripTopClient + [int][Math]::Truncate(($reg.NewTab.Top + $reg.NewTab.Bottom) / 2)
        }
        $stdSide = & $px 28.0
        $cmpSide = & $px 20.0

        # Mini first: the toggle and the rail's +.
        [void](Wait-Until { $l = Get-RowsLine; $l -and $l -match 'mode=mini' -and (Get-Pt $l 'radd') })
        $line = Get-RowsLine
        $sb = Get-Sidebar $top
        Assert ($null -ne $sb -and $line -match 'mode=mini') "$tag setup: the sidebar's rail is up and logged its rows"
        if ($null -eq $sb -or -not $line) { return }
        $toScreen = { param($pt) @{ X = $sb.Left + $pt.X; Y = $sb.Top + $pt.Y } }

        $buttons = @()
        $t = Get-Pt $line 'toggle'; if ($t) { $buttons += @{ Name = 'rail toggle'; C = (& $toScreen $t); Side = $stdSide; Away = $null } }
        $ra = Get-Pt $line 'radd'; if ($ra) { $buttons += @{ Name = 'rail +'; C = (& $toScreen $ra); Side = $stdSide; Away = $null } }
        $script:refStep = $null
        Test-Buttons $tag $top $ref $stdSide $buttons $inset $composed $true

        # Expand: the toggle, header +, all-windows toggle, and this window's
        # header's hover x and + (the row button painter).
        $tc = & $toScreen $t
        [void](Send-TestMouse -Window $top -Target ([IntPtr]$sb.Hwnd) -X $tc.X -Y $tc.Y -Action move)
        # settle: the toggle takes a click only once it has seen the pointer arrive (pane-sidebar-actions.ps1's `At` shape)
        Start-Sleep -Milliseconds 120
        [void](Send-TestMouse -Window $top -Target ([IntPtr]$sb.Hwnd) -X $tc.X -Y $tc.Y -Button left -Action click)
        $rail = (& $px 76.0)
        [void](Wait-Until { $l = Get-RowsLine; $s2 = Get-Sidebar $top; $l -and $l -match 'mode=expanded' -and $s2.Width -gt $rail + 2 } 6000)
        # The glide has landed when two reads of the column agree.
        $script:lastW = -1
        [void](Wait-Until { $w2 = (Get-Sidebar $top).Width; $same = ($w2 -eq $script:lastW); $script:lastW = $w2; $same } 4000)
        $line = Get-RowsLine
        $sb = Get-Sidebar $top
        Assert ($line -match 'mode=expanded') "$tag setup: the toggle expanded the panel"
        if ($line -notmatch 'mode=expanded') { return }
        $head = $null
        if ($line -match 'heads=W\d+@(-?\d+),(-?\d+);') { $head = & $toScreen @{ X = [int]$Matches[1]; Y = [int]$Matches[2] } }
        $buttons = @()
        foreach ($k in @(@('toggle', 'toggle'), @('add', 'header +'), @('scope', 'all-windows'))) {
            $p = Get-Pt $line $k[0]; if ($p) { $buttons += @{ Name = $k[1]; C = (& $toScreen $p); Side = $stdSide; Away = $null } }
        }
        foreach ($k in @(@('hx', 'header x'), @('ha', 'header hover +'))) {
            $p = Get-Pt $line $k[0]; if ($p) { $buttons += @{ Name = $k[1]; C = (& $toScreen $p); Side = $cmpSide; Away = $head } }
        }
        Assert ($buttons.Count -ge 5 -and $null -ne $head) "$tag setup: the panel logged its toggle, +, all-windows, and its header's x and + (got $($buttons.Count))"
        Test-Buttons $tag $top $ref $stdSide $buttons $inset $composed $false
        Assert (-not ($app.Process -and $app.Process.HasExited)) "$tag GUI process alive after every probe"
        Assert (-not (Test-TestDesktopLeak -ProcessId $app.Pid)) "$tag GUI never became visible on the interactive desktop"
    } finally {
        Stop-RepoInstances
    }
}

# Probe each button against the strip's "+" ($ref). A button with an `Away`
# point is a hover button: it is drawn only while its header is hovered, so
# its rest is captured with the pointer on the header.
function Test-Buttons($tag, $top, $ref, $stdSide, $buttons, $inset, $composed, $first) {
    $radius = $script:radius
    # The reference, once per pass.
    if ($first -or $null -eq $script:refStep) {
        $half = [int][Math]::Truncate($stdSide / 2)
        $rest = Get-TestHoverCapture -Hwnd $top -Composed:$composed -X ($ref.Cx) -Y ($ref.Cy + 200)
        $hot = Get-TestHoverCapture -Hwnd $top -Composed:$composed -X $ref.Cx -Y $ref.Cy
        $sT = $ref.Cy - $half
        $surf = Get-Lum $rest ($ref.Cx - $half - 1) $ref.Cy
        $edge = Get-Lum $hot $ref.Cx ($sT + $inset + 1)
        $script:refStep = $edge - $surf
        $script:refSpan = Get-Span $hot $ref.Cx ($sT + $inset + $radius) $edge $stdSide
        $script:refInkStep = (Get-MaxLum $rest ($ref.Cx - $half + $inset) ($sT + $inset) ($ref.Cx + $half - $inset) ($sT + $stdSide - $inset)) - $surf
        Write-Host "INFO  $tag strip +: surface=$surf hover-step=$($script:refStep) span=$($script:refSpan) ink-step=$($script:refInkStep)"
        Close-TestHoverCapture $rest; Close-TestHoverCapture $hot
        Assert ($script:refStep -ge 8) "$tag positive control: the strip + lights a fill on hover (step=$($script:refStep))"
    }
    # The pointer move is SENT to the window the capture names and to no
    # child of it (ipc_hover.zig), so a sidebar button is captured against the
    # sidebar's own window. Parked: the column's bottom-left corner, where
    # nothing is.
    $sb = Get-Sidebar $top
    $sbw = [IntPtr]$sb.Hwnd
    $parkX = $sb.Left + 3; $parkY = $sb.Bottom - 3
    $inks = @(); $stdInks = @(); $cmpInks = @()
    foreach ($b in $buttons) {
        $side = $b.Side
        $half = [int][Math]::Truncate($side / 2)
        $cx = $b.C.X; $cy = $b.C.Y
        $sL = $cx - $half; $sT = $cy - $half; $sR = $sL + $side; $sB = $sT + $side
        $rest = if ($b.Away) { Get-TestHoverCapture -Hwnd $sbw -Composed:$composed -X $b.Away.X -Y $b.Away.Y } else { Get-TestHoverCapture -Hwnd $sbw -Composed:$composed -X $parkX -Y $parkY }
        Assert ($null -ne $rest) "$tag $($b.Name): a rest capture was taken ($(Get-LastHoverCaptureError))"
        if ($null -eq $rest) { continue }
        # The surface beside the square on the fill edge's own scanline: the
        # card's material shades top to bottom.
        $surface = Get-Lum $rest ($sL - 1) ($sT + $inset + 1)
        $restEdge = Get-Lum $rest $cx ($sT + $inset + 1)
        $restCorner = Get-Lum $rest ($sL + $inset) ($sT + $inset)
        $ink = Get-MaxLum $rest ($sL + $inset) ($sT + $inset) ($sR - $inset) ($sB - $inset)
        $inks += ($ink - $surface)
        if ($side -eq $stdSide) { $stdInks += ($ink - $surface) } else { $cmpInks += ($ink - $surface) }
        Write-Host "INFO  $tag $($b.Name) rest: surface=$surface edge=$restEdge corner=$restCorner ink=$ink"
        if ($NegativeControl -and $b.Name -eq 'header x') {
            Assert ($restEdge -ge $surface + 8) "NEGATIVE CONTROL: the header x is filled at rest (edge=$restEdge surface=$surface)"
        }
        # 6 = two levels a channel: the card's sheen shades its material
        # across a square by that much; a fill is ~45.
        Assert ([Math]::Abs($restEdge - $surface) -le 6 -and [Math]::Abs($restCorner - $surface) -le 6) `
            "$tag $($b.Name): no fill at rest - its square reads as the surface under it (edge=$restEdge corner=$restCorner surface=$surface)"
        Assert ($ink -ge $surface + 40) "$tag $($b.Name): a mark is drawn inside the square (ink=$ink surface=$surface)"

        $hot = Get-TestHoverCapture -Hwnd $sbw -Composed:$composed -X $cx -Y $cy
        Assert ($null -ne $hot -and $hot.Changed) "$tag $($b.Name): the hover capture is a frame the move changed ($(Get-LastHoverCaptureError))"
        if ($null -eq $hot) { Close-TestHoverCapture $rest; continue }
        $hsurf = Get-Lum $hot ($sL - 1) ($sT + $inset + 1)
        $edge = Get-Lum $hot $cx ($sT + $inset + 1)
        $cut = Get-Lum $hot ($sL + $inset) ($sT + $inset)
        $outer = Get-Lum $hot $sL $sT
        $span = Get-Span $hot $cx ($sT + $inset + $radius) $edge $side
        $hotInk = Get-MaxLum $hot ($sL + $inset) ($sT + $inset) ($sR - $inset) ($sB - $inset)
        $step = $edge - $hsurf
        if ($env:SIDEBAR_BUTTON_DEBUG) {
            for ($yy = $sT - 1; $yy -lt $sT + 7; $yy++) { Write-Host ("DBG {0,4}: {1}" -f ($yy - $sT), ((($sL - 1)..($sL + 7) | ForEach-Object { '{0,4}' -f (Get-Lum $hot $_ $yy) }) -join '')) }
        }
        Write-Host "INFO  $tag $($b.Name) hover: surface=$hsurf edge=$edge step=$step cut-corner=$cut outer=$outer span=$span ink=$hotInk"
        Assert ([Math]::Abs($step - $script:refStep) -le 6) "$tag $($b.Name): hover lights the strip +'s fill step off its surface (step=$step strip=$($script:refStep))"
        Assert ($cut -lt $edge - 5) "$tag $($b.Name): the fill is ROUNDED - the radius cuts its corner away (corner=$cut edge=$edge)"
        Assert ([Math]::Abs($outer - $hsurf) -le 6) "$tag $($b.Name): the fill is inset in the square, never a circle or the hit box (outer=$outer surface=$hsurf)"
        $want = if ($side -eq $stdSide) { $script:refSpan } else { $side - 2 * $inset }
        Assert ([Math]::Abs($span - $want) -le 1) "$tag $($b.Name): the fill is the $(if ($side -eq $stdSide) { "strip +'s" } else { 'compact' }) size (span=$span want=$want)"
        Assert ([Math]::Abs($hotInk - $ink) -le 12) "$tag $($b.Name): the mark keeps its rest colour on hover - a fill, never a recolour (rest=$ink hover=$hotInk)"
        Close-TestHoverCapture $rest; Close-TestHoverCapture $hot
    }
    # One ink. Measured as each mark's brightest pixel, which a thick mark
    # reaches and a compact button's 10 DIP font glyph does not (its strokes
    # are antialiased below full ink), so the standard buttons are held to one
    # value and no compact mark may be BRIGHTER than them - the report was a
    # mark in bright white beside grey ones.
    if ($stdInks.Count -ge 2) {
        $spread = ($stdInks | Measure-Object -Maximum).Maximum - ($stdInks | Measure-Object -Minimum).Minimum
        Assert ($spread -le 20) "$tag every standard sidebar button rests in ONE mark colour (ink steps: $($stdInks -join ', '))"
    }
    if ($stdInks.Count -ge 1 -and $cmpInks.Count -ge 1) {
        $stdMax = ($stdInks | Measure-Object -Maximum).Maximum
        $brightest = ($cmpInks | Measure-Object -Maximum).Maximum
        Assert ($brightest -le $stdMax + 12) "$tag no compact button's mark is brighter than the standard buttons' (compact: $($cmpInks -join ', '); standard max $stdMax)"
    }
    foreach ($s in $inks) {
        Assert ($s -le $script:refInkStep + 40) "$tag sidebar mark is the grey button ink, not the primary text (step=$s strip +=$($script:refInkStep))"
    }
}

Stop-RepoInstances
Start-TestForegroundWatch
$td = New-TestDesktop -Interactive:$Interactive
if ($NegativeControl) { Write-Host 'NEGATIVE CONTROL: asserts the header x is FILLED at rest - this run MUST fail' }
try {
    foreach ($gdi in @($true, $false)) {
        foreach ($dpi in @(96, 144)) {
            if ($Only -and $Only -ne "$(if ($gdi) { 'gdi' } else { 'comp' })@$([Math]::Round($dpi / 96.0, 2))") { continue }
            Invoke-Pass $gdi $dpi
        }
    }
    Complete-TestBody
} finally {
    Remove-TestDesktop
    Stop-RepoInstances
    Remove-Item Env:GHOZTTY_COMP_CHROME -ErrorAction SilentlyContinue
    if ($script:errlog) { Remove-Item $script:errlog -Force -ErrorAction SilentlyContinue }
}

$fgSeen = @(Stop-TestForegroundWatch)
$leaked = @(Get-TestLaunchedPids | Where-Object { $fgSeen -contains $_ })
Assert ($leaked.Count -eq 0) "no test-desktop app ever became foreground on the interactive desktop (saw $($leaked -join ','))"

Write-Host ''
if ($script:fail -eq 0 -and -not $NegativeControl -and -not $Only) {
    $gdRepo = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $gdRepo 'scripts\guard-due.ps1') `
        update -Guard sidebar-button -Repo $gdRepo 2>&1 | ForEach-Object { "  $_" }
}
Write-TestVerdict -Label 'SIDEBAR BUTTON' -Pass $script:pass -Fail $script:fail
