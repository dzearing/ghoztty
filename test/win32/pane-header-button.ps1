# @parallel-unsafe - the same hover-capture pixel probes as chrome-button.ps1,
# which read unchanged frames beside other workers (T4550).
# The pane header's buttons are the shared chrome button (T4551).
#
# T4549 made the tab strip's buttons one component (`chrome_button.zig` +
# `chrome_button_paint.zig`) and T4550 put the sidebar on it. The user's report
# also named the pane header: "the header buttons (info icon is BRIGHT WHITE
# while others are a grey color, info doesn't have round corners)". The (i) was
# its own painter - a SQUARE hover, and full text white while the banner
# showed - and the ..., maximize and close went through the caption's painter.
# This checks every header button now comes out as one button.
#
# What is probed, off real pixels, per button of the lower pane's header
# ((i), ..., maximize, close), in the same frame:
#   - REST: no fill - the square's fill edge and corner read as the band.
#   - HOVER: a fill lit by the SAME step off the band for every button
#     (the (i) included), ROUNDED (the 4 DIP radius cuts the inset corner
#     away) and inset in the square.
#   - SIZE: the lit fill spans the compact 20 DIP square less the inset - the
#     size the banner's chevron paints too (BannerOverlay's unit test pins the
#     chevron to the same variant).
#   - ONE INK: the (i)'s mark rests in the SAME grey as its neighbours' and
#     keeps it on hover - it is never the bright primary text any more, with
#     the banner shown or not.
#
# Run in the GDI chrome and the composited chrome, at 1.0 and 1.5 scale (the
# debug build's WM_APP_TEST_DPICHANGED, T1579): four launches.
#
# ORACLE: the background test desktop and the app's own capture-hover
# (lib\HoverCapture.ps1); button centres from the header's documented layout
# (pane-header.ps1: close at right-20, maximize right-46, ... right-72, (i)
# right-98 DIP; band 30 DIP above the pane).
#
# NEGATIVE CONTROL: -NegativeControl asserts the (i) is FILLED at rest, which a
# correct build never does, so that run must end red.
#
#   powershell -NoProfile -File test\win32\pane-header-button.ps1
param(
    [string]$ExePath,
    [switch]$Interactive,
    [switch]$NegativeControl,
    # Run one pass only: 'gdi@1' / 'comp@1.5' etc. (diagnosis).
    [string]$Only
)

. (Join-Path $PSScriptRoot 'lib\CleanSlate.ps1')
$ErrorActionPreference = 'Continue'
$repo = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
$exe = Join-Path $repo 'zig-out\bin\ghoztty.exe'
if (-not (Test-Path $exe)) { $exe = 'D:\git\ghoztty\zig-out\bin\ghoztty.exe' }
if ($ExePath) { $exe = $ExePath }
$env:GHOZTTY_PIPE_SUFFIX = "-phbtn$PID"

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

# A screen point's channel sum in a capture, or -1 off it.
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
# The lit span along row $sy through a fill whose edge reads $lum (a mark over
# the fill is brighter on this dark theme, so it does not break the span).
function Get-Span($shot, [int]$cx, [int]$sy, [int]$lum, [int]$limit) {
    $l = $cx; $r = $cx
    while ($l -gt $cx - $limit -and (Get-Lum $shot ($l - 1) $sy) -ge $lum - 3) { $l-- }
    while ($r -lt $cx + $limit -and (Get-Lum $shot ($r + 1) $sy) -ge $lum - 3) { $r++ }
    return ($r - $l + 1)
}
function Wait-Until([scriptblock]$Cond, [int]$Ms = 5000) {
    $deadline = (Get-Date).AddMilliseconds($Ms)
    do { if (& $Cond) { return $true }; Start-Sleep -Milliseconds 200 } while ((Get-Date) -lt $deadline)
    return $false
}
function Get-PaneBoxes([IntPtr]$top) {
    $c = Get-TestWindowRect -Window $top -Client
    $all = @(Get-TestChildWindows -Window $top -Class 'GhozttyTerminal' | Where-Object Visible | ForEach-Object {
            [pscustomobject]@{ Left = $_.Left; Top = $_.Top; Width = $_.Width; Height = $_.Height }
        })
    return , @($all | Sort-Object Top)
}

function Invoke-Pass([bool]$Gdi, [int]$Dpi) {
    $tag = "$(if ($Gdi) { 'gdi' } else { 'comp' })@$([Math]::Round($Dpi / 96.0, 2))"
    Write-Host "== $tag"
    Stop-RepoInstances
    if ($Gdi) { $env:GHOZTTY_COMP_CHROME = '0' } else { Remove-Item Env:GHOZTTY_COMP_CHROME -ErrorAction SilentlyContinue }
    $errlog = Join-Path $env:TEMP "ghoztty-phbtn-stderr-$PID.log"
    Remove-Item $errlog -ErrorAction SilentlyContinue
    $app = Start-OnTestDesktop -Exe $exe -StdErr $errlog -Arguments @(
        '--config-default-files=false', '--background=#000000', '--window-show-tab-bar=always',
        '--macos-pane-style=flat', '--session-persistence=false', '--confirm-close-surface=false')
    try {
        $top = Wait-TestWindow -ProcessId $app.Pid -Class 'GhozttyWindow'
        if ($top -eq [IntPtr]::Zero) { Assert $false "$tag setup: top window found"; return }
        [void](Set-TestWindowSize -Window $top -Width 1400 -Height 800)
        $dpi0 = [int](Get-TestWindowDpi -Window $top)
        if ($dpi0 -ne $Dpi) {
            $WM_APP_TEST_DPICHANGED = 0x8000 + 38
            [void](Send-TestRawMessage -Window ([IntPtr]$top) -Message $WM_APP_TEST_DPICHANGED -WParam ([IntPtr]$Dpi) -LParam ([IntPtr]0))
        }
        $scale = $Dpi / 96.0
        $px = { param([double]$d) Get-TestChromeDip -Dip $d -Scale $scale }
        $inset = & $px 2.0
        $radius = & $px 4.0
        $side = & $px 20.0
        # Composed in BOTH passes: the header's hover repaint goes straight to
        # the window DC (`repaintRearrangeHeaders`), which DWM composes and a
        # PrintWindow repaint does not see.
        $composed = $true

        & $exe +split --direction=down --name=phbtn | Out-Null
        [void](Wait-Until { (Get-PaneBoxes $top).Count -eq 2 } 6000)
        # A banner on the lower pane gives its header the (i).
        & $exe +set-banner --target=phbtn "**T4551** the (i) is a chrome button" | Out-Null
        [void](Wait-Until { @(Get-Content $errlog -ErrorAction SilentlyContinue | Where-Object { $_ -match 'pane header info ' }).Count -gt 0 } 6000)
        # The header's band follows the scale change once relayout lands: two
        # reads of the pane boxes that agree.
        $script:prev = ''
        [void](Wait-Until { $b = Get-PaneBoxes $top; $k = ($b | ForEach-Object { "$($_.Top),$($_.Height)" }) -join ';'; $same = ($k -eq $script:prev -and $b.Count -eq 2); $script:prev = $k; $same } 6000)
        $boxes = Get-PaneBoxes $top
        Assert ($boxes.Count -eq 2) "$tag setup: two panes (got $($boxes.Count))"
        if ($boxes.Count -ne 2) { return }
        $lower = $boxes[1]
        $cy = $lower.Top - (& $px 15.0)
        $right = $lower.Left + $lower.Width
        $buttons = @(
            @{ Name = '(i)'; Cx = $right - (& $px 98.0) },
            @{ Name = '...'; Cx = $right - (& $px 72.0) },
            @{ Name = 'maximize'; Cx = $right - (& $px 46.0) },
            @{ Name = 'close'; Cx = $right - (& $px 20.0) })
        # Parked: the middle of the lower header's title, where no button is -
        # the header is hovered (as when a pointer reaches a button) but no
        # button is.
        $parkX = $lower.Left + [int]($lower.Width / 3)
        $steps = @(); $inks = @(); $spans = @()
        foreach ($b in $buttons) {
            $half = [int][Math]::Truncate($side / 2)
            $cx = $b.Cx
            $sL = $cx - $half; $sT = $cy - $half; $sR = $sL + $side; $sB = $sT + $side
            $rest = Get-TestHoverCapture -Hwnd $top -Composed:$composed -X $parkX -Y $cy
            Assert ($null -ne $rest) "$tag $($b.Name): a rest capture was taken ($(Get-LastHoverCaptureError))"
            if ($null -eq $rest) { continue }
            $surface = Get-Lum $rest ($sL - 1) ($sT + $inset + 1)
            $ex = $sL + $inset + $radius
            $restEdge = Get-Lum $rest $ex ($sT + $inset + 1)
            $restCorner = Get-Lum $rest ($sL + $inset) ($sT + $inset)
            $ink = Get-MaxLum $rest ($sL + $inset) ($sT + $inset) ($sR - $inset) ($sB - $inset)
            Write-Host "INFO  $tag $($b.Name) rest: surface=$surface edge=$restEdge corner=$restCorner ink=$ink"
            if ($NegativeControl -and $b.Name -eq '(i)') {
                Assert ($restEdge -ge $surface + 8) "NEGATIVE CONTROL: the (i) is filled at rest (edge=$restEdge surface=$surface)"
            }
            Assert ([Math]::Abs($restEdge - $surface) -le 6 -and [Math]::Abs($restCorner - $surface) -le 6) `
                "$tag $($b.Name): no fill at rest (edge=$restEdge corner=$restCorner surface=$surface)"
            Assert ($ink -ge $surface + 40) "$tag $($b.Name): a mark is drawn inside the square (ink=$ink surface=$surface)"
            $inks += ($ink - $surface)

            $hot = Get-TestHoverCapture -Hwnd $top -Composed:$composed -X $cx -Y $cy
            Assert ($null -ne $hot -and $hot.Changed) "$tag $($b.Name): the hover capture is a frame the move changed ($(Get-LastHoverCaptureError))"
            if ($null -eq $hot) { Close-TestHoverCapture $rest; continue }
            $hsurf = Get-Lum $hot ($sL - 1) ($sT + $inset + 1)
            $edge = Get-Lum $hot $ex ($sT + $inset + 1)
            $cut = Get-Lum $hot ($sL + $inset) ($sT + $inset)
            $outer = Get-Lum $hot $sL $sT
            $span = Get-Span $hot $cx ($sT + $inset + $radius) $edge $side
            $hotInk = Get-MaxLum $hot ($sL + $inset) ($sT + $inset) ($sR - $inset) ($sB - $inset)
            $step = $edge - $hsurf
            Write-Host "INFO  $tag $($b.Name) hover: surface=$hsurf edge=$edge step=$step cut-corner=$cut outer=$outer span=$span ink=$hotInk"
            Assert ($step -ge 8) "$tag $($b.Name): hover lights a fill (step=$step)"
            Assert ($cut -lt $edge - 5) "$tag $($b.Name): the fill is ROUNDED - the radius cuts its corner away (corner=$cut edge=$edge)"
            Assert ([Math]::Abs($outer - $hsurf) -le 6) "$tag $($b.Name): the fill is inset in the square (outer=$outer surface=$hsurf)"
            $want = $side - 2 * $inset
            Assert ([Math]::Abs($span - $want) -le 1) "$tag $($b.Name): the fill is the compact button's size (span=$span want=$want)"
            Assert ([Math]::Abs($hotInk - $ink) -le 12) "$tag $($b.Name): the mark keeps its rest colour on hover (rest=$ink hover=$hotInk)"
            $steps += $step; $spans += $span
            Close-TestHoverCapture $rest; Close-TestHoverCapture $hot
        }
        if ($steps.Count -eq $buttons.Count) {
            $spread = ($steps | Measure-Object -Maximum).Maximum - ($steps | Measure-Object -Minimum).Minimum
            Assert ($spread -le 6) "$tag every header button lights the SAME fill step (steps: $($steps -join ', '))"
        }
        # One ink. Measured as each mark's brightest pixel: the (i)'s letter is
        # crisp text and reaches its full ink, where a drawn glyph's antialiased
        # strokes may fall a little short of it - so the (i) is held to within
        # 10 a channel of its brightest neighbour. The report's bright-white (i)
        # sat about 90 a channel above them.
        if ($inks.Count -eq $buttons.Count) {
            $info = $inks[0]
            $nbr = ($inks[1..($inks.Count - 1)] | Measure-Object -Maximum).Maximum
            Assert ($info -le $nbr + 30) "$tag the (i) rests in the SAME grey as its neighbours, never brighter (ink steps: $($inks -join ', '))"
            Assert ($info -ge $nbr - 60) "$tag the (i) is not dimmer than its neighbours either (ink steps: $($inks -join ', '))"
        }
        Assert (-not ($app.Process -and $app.Process.HasExited)) "$tag GUI process alive after every probe"
        Assert (-not (Test-TestDesktopLeak -ProcessId $app.Pid)) "$tag GUI never became visible on the interactive desktop"
    } finally {
        Stop-RepoInstances
        Remove-Item $errlog -Force -ErrorAction SilentlyContinue
    }
}

Stop-RepoInstances
Start-TestForegroundWatch
$td = New-TestDesktop -Interactive:$Interactive
if ($NegativeControl) { Write-Host 'NEGATIVE CONTROL: asserts the (i) is FILLED at rest - this run MUST fail' }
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
}

$fgSeen = @(Stop-TestForegroundWatch)
$leaked = @(Get-TestLaunchedPids | Where-Object { $fgSeen -contains $_ })
Assert ($leaked.Count -eq 0) "no test-desktop app ever became foreground on the interactive desktop (saw $($leaked -join ','))"

Write-Host ''
if ($script:fail -eq 0 -and -not $NegativeControl -and -not $Only) {
    $gdRepo = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $gdRepo 'scripts\guard-due.ps1') `
        update -Guard pane-header-button -Repo $gdRepo 2>&1 | ForEach-Object { "  $_" }
}
Write-TestVerdict -Label 'PANE HEADER BUTTON' -Pass $script:pass -Fail $script:fail
