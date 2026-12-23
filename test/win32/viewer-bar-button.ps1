# @parallel-unsafe - hover-capture pixel probes, the same shape as
# pane-header-button.ps1, which read unchanged frames beside other workers.
# The viewer's nav bar and find card buttons are the shared chrome button (T4557).
#
# T4549-T4551 put the tab strip, the sidebar and the pane header on one button
# component (`chrome_button.zig` + `chrome_button_paint.zig`). The user's
# report, 2026-12-22: "All of these should be the same component". The viewer's
# nav bar (back / forward / reload / ...), its find card (previous / next /
# close) and the contents card's filter clear were still their own painters:
# each computed its own hover fill, and the nav bar and find card painted every
# enabled glyph in the bright PRIMARY text colour where every other chrome
# button rests in the secondary grey.
#
# What is probed, off real pixels, in a markdown viewer pane:
#   NAV BAR - every inked slot of the leading cluster:
#     - REST: no fill - the square's fill edge and corner read as the band.
#     - HOVER: an enabled button lights a fill ROUNDED by the 4 DIP radius,
#       inset in its square, spanning the standard 28 DIP square less the
#       2 DIP inset; its glyph keeps the rest colour; every enabled button
#       lights the SAME step off the band.
#     - DISABLED: back/forward on a fresh page never light, and their glyph
#       rests dimmer than the enabled ones (the component's 40% toward the
#       surface), so at least one lit and one unlit slot are required.
#     - ONE INK: every enabled glyph rests in the same grey.
#   FIND CARD (ctrl+F, empty query) - previous/next disabled, close enabled:
#     - no fill at rest on any of the three; close lights rounded, inset, the
#       standard size, keeping its ink; previous/next do not light; their ink
#       rests dimmer than close's.
#   The filter clear in the diff contents card is the compact variant of the
#   same call; it is covered by the button-component audit (no fill code left
#   in viewer_toc_paint.zig) rather than a pixel pass here.
#
# Run in the GDI chrome and the composited chrome, with the debug build's
# WM_APP_TEST_DPICHANGED (T1579) asked for 1.0 and 1.5: four launches. The scale
# the geometry uses is READ off the bar (36 DIP tall), because the viewer bars
# follow the desktop's real DPI and not that test message - on this box every
# pass measures 1.25 (T4557).
#
# ORACLE: the background test desktop, Get-TestWindowPixels -Sync of the bar
# and card windows for REST, and the app's own capture-hover
# (lib\HoverCapture.ps1) sent to the bar / card window for HOVER. Geometry from
# the layouts: nav slots at pad 4 + i * (28 + 4) DIP, top (36 - 28) / 2
# (viewer-narrow-pane.ps1's own numbers); find buttons from the card's right
# edge inward, pad_h 8, gap 4, pad_v 6 (viewer_find.zig `layout`).
#
# NEGATIVE CONTROL: -NegativeControl asserts a DISABLED nav button lights on
# hover, which a correct build never does, so that run must end red.
#
#   powershell -NoProfile -File test\win32\viewer-bar-button.ps1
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
$env:GHOZTTY_PIPE_SUFFIX = "-vbbtn$PID"

. (Join-Path $PSScriptRoot 'lib\BuildMode.ps1')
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

# A WINDOW-LOCAL point's channel sum in a capture, or -1 off it.
function Get-Lum($shot, [int]$x, [int]$y) {
    if ($null -eq $shot) { return -1 }
    if ($x -lt 0 -or $y -lt 0 -or $x -ge $shot.Bitmap.Width -or $y -ge $shot.Bitmap.Height) { return -1 }
    $p = $shot.Bitmap.GetPixel($x, $y)
    return ([int]$p.R + [int]$p.G + [int]$p.B)
}
function Get-MaxLum($shot, [int]$l, [int]$t, [int]$r, [int]$b) {
    $max = -1
    for ($y = $t; $y -lt $b; $y++) { for ($x = $l; $x -lt $r; $x++) { $v = Get-Lum $shot $x $y; if ($v -gt $max) { $max = $v } } }
    return $max
}
function Get-Span($shot, [int]$cx, [int]$y, [int]$lum, [int]$limit) {
    $l = $cx; $r = $cx
    while ($l -gt $cx - $limit -and (Get-Lum $shot ($l - 1) $y) -ge $lum - 3) { $l-- }
    while ($r -lt $cx + $limit -and (Get-Lum $shot ($r + 1) $y) -ge $lum - 3) { $r++ }
    return ($r - $l + 1)
}
function Wait-Until([scriptblock]$Cond, [int]$Ms = 5000) {
    $deadline = (Get-Date).AddMilliseconds($Ms)
    do { if (& $Cond) { return $true }; Start-Sleep -Milliseconds 200 } while ((Get-Date) -lt $deadline)
    return $false
}
# Wait until two synchronous captures of a window, a poll apart, are pixel-
# identical on a sampled grid - the window has stopped repainting.
function Get-WindowKey([IntPtr]$hwnd) {
    $s = $null
    try { $s = Get-TestWindowPixels -Window $hwnd -Sync -AllowUniform } catch { return '' }
    if ($null -eq $s) { return '' }
    try {
        $sb = New-Object System.Text.StringBuilder
        for ($y = 0; $y -lt $s.Bitmap.Height; $y += 3) { for ($x = 0; $x -lt $s.Bitmap.Width; $x += 3) { [void]$sb.Append($s.Bitmap.GetPixel($x, $y).ToArgb()) } }
        return $sb.ToString()
    } finally { Close-TestWindowPixels -Shot $s }
}
function Wait-Stable([IntPtr]$hwnd, [int]$Ms) {
    $script:wk = $null
    return (Wait-Until { $k = Get-WindowKey $hwnd; $same = ($k -ne '' -and $k -eq $script:wk); $script:wk = $k; $same } $Ms)
}
function Get-NavBar([IntPtr]$top) {
    foreach ($h in @(Get-TestChildWindows -Window $top -Class 'GhozttyViewer')) {
        foreach ($b in @(Get-TestChildWindows -Window ([IntPtr][int64]$h.Hwnd) -Class 'GhozttyViewerNav')) {
            if ($b.Width -gt 0 -and $b.Height -gt 0) { return [IntPtr][int64]$b.Hwnd }
        }
    }
    return [IntPtr]::Zero
}
function Get-FindCard([IntPtr]$top) {
    foreach ($h in @(Get-TestChildWindows -Window $top -Class 'GhozttyViewerFind')) {
        if ($h.Visible) { return [IntPtr][int64]$h.Hwnd }
    }
    return [IntPtr]::Zero
}
function Get-ChromeWidget([IntPtr]$top) {
    foreach ($h in @(Get-TestChildWindows -Window $top -Class 'GhozttyViewer')) {
        if (-not $h.Visible) { continue }
        $kids = @(Get-TestChildWindows -Window ([IntPtr][int64]$h.Hwnd) -Class '*')
        $widget = @($kids | Where-Object { ($_.Class -eq 'Chrome_WidgetWin_1' -or ($env:GHOZTTY_VIEWER_COMP -notmatch '^\s*(0|false|off)\s*$' -and $_.Class -eq 'Chrome_WidgetWin_0' -and $_.Width -eq 0)) })
        if ($widget.Count -ge 1) { return [pscustomobject]@{ Host = [IntPtr][int64]$h.Hwnd; Widget = [IntPtr][int64]$widget[0].Hwnd } }
    }
    return $null
}

# Probe one button square (window-local sL/sT, side $side) of window $hwnd at
# rest (from $rest) and hovered. Returns its numbers; asserts nothing.
#
# The LIT FILL is read as the pixels the hover changed inside the square (more
# than 2 a channel-sum), not as one sampled edge against an assumed surface:
# the nav bar paints a glass band (a blurred, tinted slice of the page) whose
# brightness drifts across the bar, so "the surface" is only exact at the
# button's own pixels, in the rest frame. The surface is the square's top row,
# which is inside the square and outside the inset fill.
function Measure-Button($hwnd, $rest, [int]$sL, [int]$sT, [int]$side, [int]$inset, [int]$radius) {
    $wr = Get-TestWindowRect -Window $hwnd
    $sR = $sL + $side; $sB = $sT + $side
    $cx = $sL + [int][Math]::Truncate($side / 2); $cy = $sT + [int][Math]::Truncate($side / 2)
    $ex = $sL + $inset + $radius
    $o = [ordered]@{
        Surface = (Get-Lum $rest $ex $sT)
        RestEdge = (Get-Lum $rest $ex ($sT + $inset + 1))
        RestCorner = (Get-Lum $rest ($sL + $inset) ($sT + $inset))
        Ink = (Get-MaxLum $rest ($sL + $inset) ($sT + $inset) ($sR - $inset) ($sB - $inset))
        Hot = $false; Step = 0; W = 0; H = 0; InsetL = 0; InsetT = 0; Rounded = $false
        HotInk = 0; Err = ''; Changed = $null
    }
    $hot = Get-TestHoverCapture -Hwnd $hwnd -X ($wr.Left + $cx) -Y ($wr.Top + $cy)
    if ($null -eq $hot) { $o.Err = (Get-LastHoverCaptureError); return [pscustomobject]$o }
    $o.Changed = $hot.Changed
    try {
        $minX = 99999; $minY = 99999; $maxX = -1; $maxY = -1
        for ($y = $sT - 2; $y -lt $sB + 2; $y++) {
            for ($x = $sL - 2; $x -lt $sR + 2; $x++) {
                $a = Get-Lum $rest $x $y; $b = Get-Lum $hot $x $y
                if ($a -ge 0 -and $b -ge 0 -and [Math]::Abs($a - $b) -gt 2) {
                    if ($x -lt $minX) { $minX = $x }; if ($x -gt $maxX) { $maxX = $x }
                    if ($y -lt $minY) { $minY = $y }; if ($y -gt $maxY) { $maxY = $y }
                }
            }
        }
        if ($maxX -ge 0) {
            $o.W = $maxX - $minX + 1; $o.H = $maxY - $minY + 1
            $o.InsetL = $minX - $sL; $o.InsetT = $minY - $sT
            $o.Step = (Get-Lum $hot $ex ($sT + $inset + 1)) - $o.RestEdge
            # Rounded: the fill's bounding corner did NOT change, while the top
            # edge a radius in from it did.
            $cornerD = [Math]::Abs((Get-Lum $hot $minX $minY) - (Get-Lum $rest $minX $minY))
            $edgeD = [Math]::Abs((Get-Lum $hot ($minX + $radius + 1) $minY) - (Get-Lum $rest ($minX + $radius + 1) $minY))
            $o.Rounded = ($cornerD -le 2 -and $edgeD -gt 2)
            $o.Hot = ($o.Changed -and $o.W -ge $side - 2 * $inset - 1)
        }
        $o.HotInk = Get-MaxLum $hot ($sL + $inset) ($sT + $inset) ($sR - $inset) ($sB - $inset)
    } finally { Close-TestHoverCapture $hot }
    return [pscustomobject]$o
}

function Assert-Lit($tag, $name, $m, [int]$want, [int]$inset) {
    Assert ($m.Hot) "$tag ${name}: hover lights a fill (changed=$($m.Changed) lit=$($m.W)x$($m.H))"
    Assert ($m.Step -ge 8) "$tag ${name}: the fill is a visible step off the rest frame under it (step=$($m.Step))"
    Assert ($m.Rounded) "$tag ${name}: the fill is ROUNDED - the radius cuts its corner away"
    Assert ([Math]::Abs($m.InsetL - $inset) -le 1 -and [Math]::Abs($m.InsetT - $inset) -le 1) "$tag ${name}: the fill is inset in the square (inset=$($m.InsetL),$($m.InsetT) want=$inset)"
    Assert ([Math]::Abs($m.W - $want) -le 1 -and [Math]::Abs($m.H - $want) -le 1) "$tag ${name}: the fill is the standard button's size ($($m.W)x$($m.H) want=$want)"
    Assert ([Math]::Abs($m.HotInk - $m.Ink) -le 12) "$tag ${name}: the glyph keeps its rest colour on hover (rest=$($m.Ink) hover=$($m.HotInk))"
}
function Assert-Rest($tag, $name, $m) {
    Assert ([Math]::Abs($m.RestEdge - $m.Surface) -le 6 -and [Math]::Abs($m.RestCorner - $m.Surface) -le 6) `
        "$tag ${name}: no fill at rest (edge=$($m.RestEdge) corner=$($m.RestCorner) surface=$($m.Surface))"
}

$mdPath = Join-Path $env:TEMP "ghoztty-vbbtn-$PID.md"
[System.IO.File]::WriteAllText($mdPath, "# Viewer bar buttons`n`nOne page, so the nav bar and the find card have something to sit on.`n")

function Invoke-Pass([bool]$Gdi, [int]$Dpi) {
    $tag = "$(if ($Gdi) { 'gdi' } else { 'comp' })@$([Math]::Round($Dpi / 96.0, 2))"
    Write-Host "== $tag"
    Stop-RepoInstances
    if ($Gdi) { $env:GHOZTTY_COMP_CHROME = '0' } else { Remove-Item Env:GHOZTTY_COMP_CHROME -ErrorAction SilentlyContinue }
    $errlog = Join-Path $env:TEMP "ghoztty-vbbtn-stderr-$PID.log"
    Remove-Item $errlog -ErrorAction SilentlyContinue
    $app = Start-OnTestDesktop -Exe $exe -StdErr $errlog -Arguments @(
        '--config-default-files=false', '--background=#000000', '--session-persistence=false',
        '--confirm-close-surface=false')
    try {
        $first = Wait-TestWindow -ProcessId $app.Pid -Class 'GhozttyWindow'
        if ($first -eq [IntPtr]::Zero) { Assert $false "$tag setup: top window found"; return }
        $before = @(Get-TestWindows -ProcessId $app.Pid -Class 'GhozttyWindow' | ForEach-Object { $_.Hwnd })
        & $exe +new-window --target=vbbtn "--view=$mdPath" | Out-Null
        $script:top = [IntPtr]::Zero
        [void](Wait-Until { foreach ($w in @(Get-TestWindows -ProcessId $app.Pid -Class 'GhozttyWindow')) { if ($before -notcontains $w.Hwnd) { $script:top = [IntPtr][int64]$w.Hwnd } }; $script:top -ne [IntPtr]::Zero } 8000)
        $top = $script:top
        Assert ($top -ne [IntPtr]::Zero) "$tag setup: the viewer window opened"
        if ($top -eq [IntPtr]::Zero) { return }
        [void](Set-TestWindowSize -Window $top -Width 1200 -Height 800)
        if ([int](Get-TestWindowDpi -Window $top) -ne $Dpi) {
            $WM_APP_TEST_DPICHANGED = 0x8000 + 38
            [void](Send-TestRawMessage -Window ([IntPtr]$top) -Message $WM_APP_TEST_DPICHANGED -WParam ([IntPtr]$Dpi) -LParam ([IntPtr]0))
        }
        # --- NAV BAR -----------------------------------------------------
        # The scale the viewer actually paints at is read off the bar itself
        # (36 DIP tall), never assumed from the pass: the background desktop
        # may run at its own DPI, and the first draft of this harness measured
        # a 1.25 bar with 1.0 geometry and saw nothing light. Two equal reads
        # = the relayout after the scale change has landed.
        $script:bar = [IntPtr]::Zero; $script:h = -1
        [void](Wait-Until {
                $script:bar = Get-NavBar $top
                if ($script:bar -eq [IntPtr]::Zero) { return $false }
                $h = (Get-TestWindowRect -Window $script:bar).Height
                $same = ($h -eq $script:h); $script:h = $h; $same } 10000)
        $bar = $script:bar
        Assert ($bar -ne [IntPtr]::Zero) "$tag nav: the viewer's nav bar is shown"
        if ($bar -eq [IntPtr]::Zero) { return }
        # The page's first pushes (contents, history) repaint the bar: wait
        # until two captures of it, a poll apart, agree.
        [void](Wait-Stable $bar 8000)
        $scale = [Math]::Round((Get-TestWindowRect -Window $bar).Height / 36.0 * 4) / 4
        Write-Host "INFO  $tag the viewer paints at scale $scale (bar $((Get-TestWindowRect -Window $bar).Height) px)"
        Assert ($scale -ge 1.0) "$tag nav: the bar's height names a real scale ($scale)"
        $px = { param([double]$d) Get-TestChromeDip -Dip $d -Scale $scale }
        $inset = & $px 2.0; $radius = & $px 4.0; $side = & $px 28.0
        $want = $side - 2 * $inset + 1   # the region fill covers right/bottom inclusive
        $br = Get-TestWindowRect -Window $bar
        $fieldLeft = $br.Width
        foreach ($e in @(Get-TestChildWindows -Window $bar -Class 'Edit')) {
            $er = Get-TestWindowRect -Window ([IntPtr][int64]$e.Hwnd)
            if ($er.Width -gt 0) { $fieldLeft = [Math]::Min($fieldLeft, $er.Left - $br.Left) }
        }
        $pad = & $px 4.0
        $slot = $side + $pad
        $sT = [int][Math]::Round(((& $px 36.0) - $side) / 2)
        $rest = $null
        try { $rest = Get-TestWindowPixels -Window $bar -Sync -AllowUniform } catch { $rest = $null }
        Assert ($null -ne $rest) "$tag nav: a rest capture of the bar was taken"
        if ($null -eq $rest) { return }
        $lit = @(); $unlit = @()
        try {
            for ($i = 0; $pad + $i * $slot + $side -le $fieldLeft; $i++) {
                $sL = $pad + $i * $slot
                $m = Measure-Button $bar $rest $sL $sT $side $inset $radius
                if ($m.Ink -lt $m.Surface + 40) { continue }  # an empty slot
                Write-Host "INFO  $tag nav slot $i : surface=$($m.Surface) ink=$($m.Ink) step=$($m.Step) lit=$($m.W)x$($m.H) inset=$($m.InsetL),$($m.InsetT) rounded=$($m.Rounded) hotInk=$($m.HotInk) changed=$($m.Changed) $($m.Err)"
                Assert-Rest $tag "nav slot $i" $m
                if ($m.Hot) { $lit += , @($i, $m) } else { $unlit += , @($i, $m) }
            }
        } finally { Close-TestWindowPixels -Shot $rest }
        Assert ($lit.Count -ge 2) "$tag nav: at least two enabled buttons light on hover (lit $($lit.Count))"
        Assert ($unlit.Count -ge 1) "$tag nav: a fresh page's back button is disabled and never lights (unlit $($unlit.Count))"
        if ($NegativeControl -and $unlit.Count -ge 1) {
            Assert ($unlit[0][1].Hot) "NEGATIVE CONTROL: a disabled nav button lights on hover"
        }
        foreach ($p in $lit) { Assert-Lit $tag "nav slot $($p[0])" $p[1] $want $inset }
        if ($lit.Count -ge 2) {
            $steps = @($lit | ForEach-Object { $_[1].Step }); $inks = @($lit | ForEach-Object { $_[1].Ink })
            $sSpread = ($steps | Measure-Object -Maximum).Maximum - ($steps | Measure-Object -Minimum).Minimum
            $iSpread = ($inks | Measure-Object -Maximum).Maximum - ($inks | Measure-Object -Minimum).Minimum
            Assert ($sSpread -le 6) "$tag nav: every enabled button lights the SAME fill step (steps: $($steps -join ', '))"
            Assert ($iSpread -le 30) "$tag nav: every enabled glyph rests in ONE ink (inks: $($inks -join ', '))"
            $minLit = ($inks | Measure-Object -Minimum).Minimum
            foreach ($u in $unlit) {
                Assert ($u[1].Ink -lt $minLit - 15) "$tag nav slot $($u[0]): a disabled glyph rests dimmer than the enabled ones (disabled=$($u[1].Ink) enabled>=$minLit)"
            }
            # The component's rest ink is the SECONDARY grey: on this black
            # page it sits well below full white (765), where the old painter
            # drew enabled glyphs in the primary text colour.
            Assert ($minLit -lt 600) "$tag nav: enabled glyphs rest in the secondary grey, not bright primary text (ink=$minLit)"
        }

        # --- FIND CARD ---------------------------------------------------
        $chrome = $null
        [void](Wait-Until { $script:ch = Get-ChromeWidget $top; $null -ne $script:ch } 10000)
        $chrome = $script:ch
        Assert ($null -ne $chrome) "$tag find: found the page's input child"
        if ($null -eq $chrome) { return }
        # The chord is re-sent until the card exists: the page may not take keys
        # in the first moments after focus, and the card is the handshake.
        $script:card = [IntPtr]::Zero
        [void](Wait-Until {
                Focus-TestWindow -Window $top -Child $chrome.Host | Out-Null
                [void](Send-TestViewerChord -Window $top -Target $chrome.Widget -Modifiers ctrl -Key F)
                [void](Wait-Until { $script:card = Get-FindCard $top; $script:card -ne [IntPtr]::Zero } 1500)
                $script:card -ne [IntPtr]::Zero } 10000)
        $card = $script:card
        Assert ($card -ne [IntPtr]::Zero) "$tag find: ctrl+F opened the find card"
        if ($card -eq [IntPtr]::Zero) { return }
        [void](Wait-Stable $card 6000)
        $cr = Get-TestWindowRect -Window $card
        $padH = & $px 8.0; $gap = & $px 4.0; $padV = & $px 6.0
        $closeL = $cr.Width - $padH - $side
        $boxes = @(
            @{ Name = 'previous'; L = $closeL - 2 * ($side + $gap); Enabled = $false },
            @{ Name = 'next'; L = $closeL - ($side + $gap); Enabled = $false },
            @{ Name = 'close'; L = $closeL; Enabled = $true })
        $rest = $null
        try { $rest = Get-TestWindowPixels -Window $card -Sync } catch { $rest = $null }
        Assert ($null -ne $rest) "$tag find: a rest capture of the card was taken"
        if ($null -eq $rest) { return }
        $fm = @{}
        try {
            foreach ($b in $boxes) {
                $m = Measure-Button $card $rest $b.L $padV $side $inset $radius
                Write-Host "INFO  $tag find $($b.Name): surface=$($m.Surface) ink=$($m.Ink) step=$($m.Step) lit=$($m.W)x$($m.H) inset=$($m.InsetL),$($m.InsetT) rounded=$($m.Rounded) hotInk=$($m.HotInk) changed=$($m.Changed) $($m.Err)"
                Assert ($m.Ink -ge $m.Surface + 25) "$tag find $($b.Name): a glyph is drawn in its square (ink=$($m.Ink) surface=$($m.Surface))"
                Assert-Rest $tag "find $($b.Name)" $m
                $fm[$b.Name] = $m
            }
        } finally { Close-TestWindowPixels -Shot $rest }
        Assert-Lit $tag 'find close' $fm['close'] $want $inset
        foreach ($n in @('previous', 'next')) {
            Assert (-not $fm[$n].Hot) "$tag find ${n}: disabled with nothing found, it never lights (step=$($fm[$n].Step))"
            Assert ($fm[$n].Ink -lt $fm['close'].Ink - 15) "$tag find ${n}: its disabled glyph rests dimmer than close's (disabled=$($fm[$n].Ink) close=$($fm['close'].Ink))"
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
if ($NegativeControl) { Write-Host 'NEGATIVE CONTROL: asserts a disabled nav button LIGHTS on hover - this run MUST fail' }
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
    Remove-Item $mdPath -Force -ErrorAction SilentlyContinue
}

$fgSeen = @(Stop-TestForegroundWatch)
$leaked = @(Get-TestLaunchedPids | Where-Object { $fgSeen -contains $_ })
Assert ($leaked.Count -eq 0) "no test-desktop app ever became foreground on the interactive desktop (saw $($leaked -join ','))"

Write-Host ''
if ($script:fail -eq 0 -and -not $NegativeControl -and -not $Only) {
    $gdRepo = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $gdRepo 'scripts\guard-due.ps1') `
        update -Guard viewer-bar-button -Repo $gdRepo 2>&1 | ForEach-Object { "  $_" }
}
Write-TestVerdict -Label 'VIEWER BAR BUTTON' -Pass $script:pass -Fail $script:fail
