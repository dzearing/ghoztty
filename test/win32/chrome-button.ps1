# @parallel-unsafe - its hover captures read a frame the move never changed
# (10 red rows) beside three other workers on 2026-12-22 and passed alone
# (T4550's due sweep): the strip probes are pixel-timing under box load.
# The one shared chrome button (T4549): the tab strip's "+", its shell-list
# chevron, its menu button and the selected tab's close "x" are all painted by
# `chrome_button_paint.paint`, so they come out as ONE button.
#
# The user's report, 2026-12-22: "All of your buttons are different sizes,
# different hover effects, completely inconsistent. They sometimes have round
# corners, sometimes not, sometimes they have a different foreground color,
# sometimes they don't have a background color on hover."
#
# What is probed, per button, off real pixels:
#   - REST: no fill. The painted square's corners and its fill edge read as the
#     surface under it, and a glyph is drawn inside it.
#   - HOVER: a rounded fill. The fill's top edge is lit, the inset corner the
#     4 DIP radius cuts away is not, and the square's own corner stays the
#     surface (the fill is inset, never the hit box).
#   - ONE INK: the glyph's brightest pixel is the same on hover as at rest (a
#     hover is a fill, never a recolour - the close "x" used to turn red), and
#     the same on every strip button (none brighter than its neighbours).
#   - ONE FILL: every strip button lights the same fill colour on hover.
#
# ORACLE: this runs on the background test desktop, where CopyFromScreen and
# SendInput are dead (T233), so every frame is the app's own capture-hover
# (lib\HoverCapture.ps1): it moves the pointer, repaints and photographs on one
# GUI-thread stack, so the hover cannot be drained before the paint.
#
# NEGATIVE CONTROL: -NegativeControl asserts the "+" is FILLED at rest, which a
# correct build never does, so that run must end red.
#
# Only touches ghoztty processes running from this repo's zig-out*.
#
#   powershell -NoProfile -File test\win32\chrome-button.ps1
param(
    [string]$ExePath,
    [switch]$Interactive,
    [switch]$NegativeControl
)

. (Join-Path $PSScriptRoot 'lib\CleanSlate.ps1')
$ErrorActionPreference = 'Continue'
$repo = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
$exe = Join-Path $repo 'zig-out\bin\ghoztty.exe'
if (-not (Test-Path $exe)) { $exe = 'D:\git\ghoztty\zig-out\bin\ghoztty.exe' }
if ($ExePath) { $exe = $ExePath }
$env:GHOZTTY_PIPE_SUFFIX = "-chromebtn$PID"

. (Join-Path $PSScriptRoot 'lib\TestDesktop.ps1')
. (Join-Path $PSScriptRoot 'lib\TestScore.ps1')

$script:pass = 0
$script:fail = 0
function Assert([bool]$cond, [string]$label) {
    if ($cond) { $script:pass++; Write-Host "PASS  $label" }
    else { $script:fail++; Write-Host "FAIL  $label" -ForegroundColor Red }
}

function Stop-RepoInstances {
    [void](Stop-RepoGhoztty -Exe $exe -AppOnly -SettleMs 500)
}

# A pixel's brightest channel sum, or -1 off the bitmap.
function Get-Lum($shot, [int]$x, [int]$y) {
    if ($null -eq $shot) { return -1 }
    if ($x -lt 0 -or $y -lt 0 -or $x -ge $shot.Bitmap.Width -or $y -ge $shot.Bitmap.Height) { return -1 }
    $p = $shot.Bitmap.GetPixel($x, $y)
    return ([int]$p.R + [int]$p.G + [int]$p.B)
}

# The brightest pixel inside a window-relative box: the glyph's ink.
function Get-MaxLum($shot, [int]$l, [int]$t, [int]$r, [int]$b) {
    $max = -1
    for ($y = $t; $y -lt $b; $y++) {
        for ($x = $l; $x -lt $r; $x++) {
            $v = Get-Lum $shot $x $y
            if ($v -gt $max) { $max = $v }
        }
    }
    return $max
}

Stop-RepoInstances
Start-TestForegroundWatch
$td = New-TestDesktop -Interactive:$Interactive
if ($NegativeControl) {
    Write-Host 'NEGATIVE CONTROL: asserts the + is FILLED at rest - this run MUST fail'
}

try {
    $errlog = Join-Path $env:TEMP "ghoztty-chromebtn-stderr-$PID.log"
    Remove-Item $errlog -ErrorAction SilentlyContinue
    # Black background and the flat pane style, as tab-strip.ps1 pins them: the
    # strip is measured against a solid bar, with no glass or gradient behind.
    $app = Start-OnTestDesktop -Exe $exe -StdErr $errlog -Arguments @(
        '--config-default-files=false',
        '--background=#000000',
        '--window-show-tab-bar=always',
        '--macos-pane-style=flat',
        '--session-persistence=false'
    )
    $top = Wait-TestWindow -ProcessId $app.Pid -Class 'GhozttyWindow'
    if ($top -eq [IntPtr]::Zero) { Write-Host 'SETUP FAIL: top window not found'; exit 1 }
    [void](Set-TestWindowSize -Window $top -Width 1400 -Height 800)

    # The strip's own published rects (T231), once it has laid out buttons.
    $reg = $null
    for ($i = 0; $i -lt 40; $i++) {
        $reg = Get-TestStripRegions -Window $top -Exe $exe
        if ($null -ne $reg -and $null -ne $reg.NewTab -and @($reg.Tabs | Where-Object { $null -ne $_ }).Count -ge 1) { break }
        Start-Sleep -Milliseconds 200
    }
    if ($null -eq $reg -or $null -eq $reg.NewTab) { Write-Host 'SETUP FAIL: the strip never published a + rect'; exit 1 }
    $m = Get-TestChromeMetrics -Window $top -StripVisible $true
    $scale = $m.Scale
    $sq = $m.BtnPaint
    $inset = Get-TestChromeDip -Dip 2.0 -Scale $scale
    $radius = Get-TestChromeDip -Dip 4.0 -Scale $scale
    Write-Host "INFO  scale=$scale painted=$sq inset=$inset radius=$radius"

    # Window-relative (bitmap) and screen coordinates of a strip-space point.
    $bx = { param([int]$x) $m.OffX + $x }
    $by = { param([int]$y) $m.StripTop + $y }
    $sx = { param([int]$x) $m.ClientLeft + $x }
    $sy = { param([int]$y) $m.ClientTop + $m.StripTopClient + $y }

    # The painted square centred in a site box: icon_button.targetBox.
    function Get-Square($hit) {
        $side = [Math]::Min($sq, [Math]::Min($hit.Width, $hit.Height))
        $cx = [int][Math]::Truncate(($hit.Left + $hit.Right) / 2)
        $cy = [int][Math]::Truncate(($hit.Top + $hit.Bottom) / 2)
        $half = [int][Math]::Truncate($side / 2)
        return [pscustomobject]@{ Left = $cx - $half; Top = $cy - $half; Right = $cx - $half + $side; Bottom = $cy - $half + $side; Cx = $cx; Cy = $cy }
    }

    $buttons = @()
    $buttons += [pscustomobject]@{ Name = '+'; Sq = (Get-Square $reg.NewTab); Strip = $true }
    if ($null -ne $reg.NewTabMenu) { $buttons += [pscustomobject]@{ Name = 'shell chevron'; Sq = (Get-Square $reg.NewTabMenu); Strip = $true } }
    if ($null -ne $reg.Menu) { $buttons += [pscustomobject]@{ Name = 'menu'; Sq = (Get-Square $reg.Menu); Strip = $true } }
    # The selected tab's close: the tab's right end, `sm` in, the square the
    # strip lays (tab_strip_layout.closeRect), on the tab's own surface.
    $tab = @($reg.Tabs | Where-Object { $null -ne $_ })[0]
    $closeHit = [pscustomobject]@{
        Left = $tab.Right - $m.PadSm - $sq - $m.BtnPad; Right = $tab.Right - $m.PadSm + $m.BtnPad
        Top = $reg.NewTab.Top; Bottom = $reg.NewTab.Bottom
        Width = $sq + 2 * $m.BtnPad; Height = $reg.NewTab.Height
    }
    $buttons += [pscustomobject]@{ Name = 'tab close'; Sq = (Get-Square $closeHit); Strip = $false }
    Write-Host "INFO  buttons: $(@($buttons | ForEach-Object { "$($_.Name)@$($_.Sq.Left),$($_.Sq.Top)" }) -join '; ')"
    Assert (@($buttons | Where-Object Strip).Count -ge 2) "positive control: the strip publishes at least two of its own buttons (+, chevron, menu) beside the tab close (got $(@($buttons | Where-Object Strip).Count))"

    $composed = -not (Test-TestCompChromeOptedOut)
    # Rest: the pointer parked on the tab's title, well clear of every button.
    $rest = Get-TestHoverCapture -Hwnd $top -Composed:$composed -X (& $sx ($tab.Left + 8)) -Y (& $sy $tab.CenterY)
    Assert ($null -ne $rest) "a rest capture was taken ($(Get-LastHoverCaptureError))"

    $restInk = @{}
    $hotFill = @{}
    foreach ($b in $buttons) {
        $s = $b.Sq
        $pL = & $bx $s.Left; $pT = & $by $s.Top; $pR = & $bx $s.Right; $pB = & $by $s.Bottom
        $cxB = & $bx $s.Cx
        $surface = Get-Lum $rest ($pL - 1) ($pT + [int]($sq / 2))
        $restEdge = Get-Lum $rest $cxB ($pT + $inset + 1)
        $restCorner = Get-Lum $rest $pL $pT
        $ink = Get-MaxLum $rest ($pL + $inset) ($pT + $inset) ($pR - $inset) ($pB - $inset)
        $restInk[$b.Name] = $ink
        Write-Host "INFO  $($b.Name) rest: surface=$surface edge=$restEdge corner=$restCorner ink=$ink"
        if ($NegativeControl -and $b.Name -eq '+') {
            Assert ($restEdge -ge $surface + 8) "NEGATIVE CONTROL: the + is filled at rest (edge=$restEdge surface=$surface)"
        }
        Assert ([Math]::Abs($restEdge - $surface) -le 3 -and [Math]::Abs($restCorner - $surface) -le 3) `
            "$($b.Name): no fill at rest - its square reads as the surface under it (edge=$restEdge corner=$restCorner surface=$surface)"
        Assert ($ink -ge $surface + 60) "$($b.Name): a glyph is drawn inside the square (ink=$ink surface=$surface)"

        $hot = Get-TestHoverCapture -Hwnd $top -Composed:$composed -X (& $sx $s.Cx) -Y (& $sy $s.Cy)
        Assert ($null -ne $hot -and $hot.Changed) "$($b.Name): the hover capture is a frame the move changed ($(Get-LastHoverCaptureError))"
        $edge = Get-Lum $hot $cxB ($pT + $inset + 1)
        $cut = Get-Lum $hot ($pL + $inset) ($pT + $inset)
        $outer = Get-Lum $hot $pL $pT
        $hotInk = Get-MaxLum $hot ($pL + $inset) ($pT + $inset) ($pR - $inset) ($pB - $inset)
        $hotFill[$b.Name] = $edge
        Write-Host "INFO  $($b.Name) hover: edge=$edge cut-corner=$cut outer=$outer ink=$hotInk"
        Assert ($edge -ge $surface + 8) "$($b.Name): hover lights a fill (edge=$edge surface=$surface)"
        Assert ($cut -lt $edge - 5) "$($b.Name): the fill is ROUNDED - the radius cuts its corner away (corner=$cut edge=$edge)"
        Assert ([Math]::Abs($outer - $surface) -le 3) "$($b.Name): the fill is inset in the square, not the hit box (outer=$outer surface=$surface)"
        Assert ([Math]::Abs($hotInk - $ink) -le 12) "$($b.Name): the glyph keeps its rest colour on hover - a fill, never a recolour (rest=$ink hover=$hotInk)"
        Close-TestHoverCapture $hot
    }
    Close-TestHoverCapture $rest

    # One ink and one fill across the strip's own buttons (same surface).
    $stripNames = @($buttons | Where-Object Strip | ForEach-Object { $_.Name })
    $inks = @($stripNames | ForEach-Object { $restInk[$_] })
    $fills = @($stripNames | ForEach-Object { $hotFill[$_] })
    $inkSpread = ($inks | Measure-Object -Maximum).Maximum - ($inks | Measure-Object -Minimum).Minimum
    $fillSpread = ($fills | Measure-Object -Maximum).Maximum - ($fills | Measure-Object -Minimum).Minimum
    Assert ($inkSpread -le 16) "every strip button rests in ONE glyph colour - none brighter than its neighbours (inks: $($inks -join ', '))"
    Assert ($fillSpread -le 3) "every strip button lights ONE hover fill (fills: $($fills -join ', '))"

    Assert (-not ($app.Process -and $app.Process.HasExited)) 'GUI process alive after every probe'
    Assert (-not (Test-TestDesktopLeak -ProcessId $app.Pid)) 'GUI never became visible on the interactive desktop'
    Complete-TestBody
} finally {
    Remove-TestDesktop
    Stop-RepoInstances
    Remove-Item $errlog -Force -ErrorAction SilentlyContinue
}

$fgSeen = @(Stop-TestForegroundWatch)
$leaked = @(Get-TestLaunchedPids | Where-Object { $fgSeen -contains $_ })
Assert ($leaked.Count -eq 0) "no test-desktop app ever became foreground on the interactive desktop (saw $($leaked -join ','))"

Write-Host ''
if ($script:fail -eq 0 -and -not $NegativeControl) {
    $gdRepo = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $gdRepo 'scripts\guard-due.ps1') `
        update -Guard chrome-button -Repo $gdRepo 2>&1 | ForEach-Object { "  $_" }
}
Write-TestVerdict -Label 'CHROME BUTTON' -Pass $script:pass -Fail $script:fail
