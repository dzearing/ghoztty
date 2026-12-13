# @timing-sensitive - the T2285 section double-clicks a divider; beside other
# workers the second click missed the double-click window (2026-12-09, T3124:
# widths unchanged 621/682/943), and the same run passed alone.
# T73 acceptance: split divider lines honor `split-divider-color`.
# T2285 acceptance (T495 section): double-clicking either divider of a three-pane
# row gives all three panes the same width (Mac 6362115c8), not 50/25/25.
# T2125 acceptance (run 2 tail; replaced T94's ~9 DIP grab band): the flat
# gutter is Mac's 6 DIP with the 2 DIP line down its middle, and the divider
# takes the mouse in that gutter and nowhere else - the panes keep the hit on
# their own edge pixels, and a press one pixel inside a pane does not resize.
# T2130 acceptance (run 2 tail): a divider drag whose capture is lost mid-drag
# (WM_CANCELMODE) ends there; later button-less moves do not resize.
# T155 acceptance (tail): exactly ONE divider line, centred in a clean gutter,
# after drags and after repeated small window resizes.
# T734 acceptance (T155 section): the CROSS-PANE scan T228 had to retire - a
# full scanline across both panes crosses the divider color once - restored on
# the composited capture T778 built.
# T233 acceptance (run 2 tail): the band is 2 DIP (never one physical pixel),
# and hover/drag is a COLOR change - asserted as a pair of probes that must
# read differently in the two states, not as a cursor shape.
# T251 acceptance (own run): a deliberately terrible `split-divider-color`
# (#0a0a0a on a black terminal) still paints a band that clears the design
# system's 3:1 chrome floor, in BOTH the rest and the hovered state - measured
# as WCAG contrast against the pane background, not as "some other color".
#
# T252 acceptance (run 1): the live re-color is asserted by TWO oracles, and
# the second one is why the section changed. The pixel proves the new color
# reached the capture; it does not prove OUR code asked for it - measured
# 2026-08-11, deleting onConfigChange's repaint outright left the pixel
# assertion passing. The debug-log oracle names `refreshAllDividerBands` and
# the number of bands it invalidated, so the assertion fails on a build with
# its subject removed.
#
# T765 acceptance (run 1): WHY that pixel assertion survived, measured
# 2026-09-15 - and it is not what T252 wrote down. T252 inferred "something
# else in the reload path invalidates the client area". Nothing in the reload
# path does: instrumenting every step of `onConfigChange` leaves the update
# region EMPTY at entry and after each step, and the one invalidation the
# reload makes is the divider band, consumed by `UpdateWindow` in the same
# call. The full-client repaint belongs to THIS SCRIPT: `Get-TestWindowPixels
# -Sync` is a `PrintWindow`, and a `PrintWindow` paints the whole client from
# current state before handing over the bitmap. Every pixel probe here
# repaints the thing it is about to photograph, which is why a probe taken
# after a state change cannot tell "the product asked for this repaint" from
# "the product would paint this if asked" - the general rule, and what to do
# instead, is in `docs/claude/testing.md`.
#
# So the third oracle below pins the corrected claim rather than the old one:
# the reload leaves NO update region behind. Its control is the divider-band
# line from the same reload - a reload that invalidated nothing at all would
# be a broken measurement, not a pass.
#
# paintDividerNode previously hardcoded a 0x808080 pen; it now uses the
# config color (COLORREF from Config.Color RGB), falling back to a color
# DERIVED from the terminal background when none is set (T581), and
# Window.onConfigChange invalidates the divider bands so a config
# reload re-colors live (T252: invalidate + WM_PAINT, not the GetDC shortcut -
# a color change goes through the paint cycle, see win32-design-system.md 5b).
#
# Two GUI launches (hermetic: --config-default-files=false):
#   run 1 (config file with split-divider-color = ff0000):
#         split -> a red divider pixel exists in the gap between panes;
#         then rewrite the config file to 0000ff and send ctrl+shift+,
#         (reload_config) -> the divider re-colors blue live.
#   run 2 (no color set): divider is the DERIVED fallback (T581) - the
#         terminal background darkened per Mac's formula, then lifted to the
#         3:1 chrome floor. On this harness's black terminal that lands at
#         90,89,89 (rest) and 115,114,114 (hovered); both numbers are pinned by
#         the split_geometry.zig unit tests, which own the arithmetic.
#
# T218 (batch 3): runs on a BACKGROUND Win32 desktop
# (test/win32/lib/TestDesktop.ps1), so it never takes the user's foreground -
# asserted at the end, not assumed. The private DivDrv driver is gone. Three
# mechanisms changed, and the middle one changed what this script can claim:
#
#   PIXELS. GetPixel on the composited screen is dead off the input desktop;
#   every strip now comes from PrintWindow on the TOP-LEVEL window. That suits
#   this test unusually well: the divider is GDI-painted by the parent (the
#   surviving half of the CAPTURE LIMIT), while the OpenGL panes come back as
#   a flat white fill - so a pane can no longer contribute a false
#   divider-colored pixel to a run count. It also retires the old
#   `Pane-IsOnScreen` control: a window capture cannot be occluded by another
#   window, so "is this probe looking at us?" is now "did the capture have real
#   content at all", which Get-TestDistinctColors answers.
#
#   THE CURSOR - AND THE ONE ASSERTION THAT DID NOT MIGRATE. T94's four
#   "SIZENS cursor across the band" assertions are GONE, replaced by four
#   WM_NCHITTEST probes. Measured here 2026-07-31, and it corrects the harness
#   header's old claim: `SetCursorPos` FAILS on a background desktop (it
#   requires the caller's desktop to be the input desktop) and `GetCursorPos`
#   returns -1,-1 there. The product's Window.zig WM_SETCURSOR handler is
#   coordinate-driven - WM_SETCURSOR carries no coordinates, so it must read
#   GetCursorPos - and with no readable cursor it falls straight through to
#   DefWindowProc. Measured: WM_SETCURSOR returns 0 at every point on the band.
#   Faking a cursor position is not available, so the cursor SHAPE is simply
#   not observable here.
#   What replaces it asserts strictly more about the geometry: SendMessage
#   WM_NCHITTEST to the PANE at each of the same four points and read the
#   product's own answer - HTTRANSPARENT (-1) across the band, HTCLIENT (1) at
#   the pane center. That IS the fall-through the cursor feedback rode on, read
#   at the source rather than inferred from a glyph. The band's AXIS (the
#   vertical/horizontal choice that picked SIZENS over SIZEWE) stays covered by
#   the drags, which move along it, and by the T155 section running both axes.
#   The literal glyph is not observable here and never will be.
#   T228 recovered it OFF the box instead of weakening anything on it: the
#   layout -> cursor decision is now `split_geometry.dividerCursor`, a named
#   pure function with unit tests in every lane, and `Window.zig` asserts its
#   IDC numbers against `w32.IDC_SIZEWE`/`IDC_SIZENS` in the win32 lane. What
#   is left untested is `LoadCursorW` + `SetCursor` themselves.
#
#   THE DRAG. Real SendInput drags are gone; a drag is a posted
#   down / moves / up on the TOP-LEVEL window, which is where the OS routes a
#   band click after the pane answers HTTRANSPARENT. updateDividerDrag reads the
#   coordinates out of the WM_MOUSEMOVE lparam and does not consult MK_LBUTTON
#   or the cursor, so a posted drag is the same input it would have got.
#
# -NegativeControl inverts run 1's red-divider assertion and MUST fail.
#
# Only touches ghoztty processes running from this repo's zig-out*.
#   powershell -NoProfile -File test\win32\split-divider.ps1
param([string]$ExePath, [switch]$NegativeControl, [switch]$Interactive)

# T351: the shared reset/kill helpers (Stop-RepoGhoztty). Dot-sourced HERE, ahead
# of any isolation setup, because it drops an inherited $GHOZTTY_IPC_SOCKET - a
# test never wants the caller pane's endpoint.
. (Join-Path $PSScriptRoot 'lib\CleanSlate.ps1')
$ErrorActionPreference = 'Stop'
$repo = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
$exe = Join-Path $repo 'zig-out\bin\ghoztty.exe'
if (-not (Test-Path $exe)) { $exe = 'D:\git\ghoztty\zig-out\bin\ghoztty.exe' }
if ($ExePath) { $exe = $ExePath }

# Isolate the IPC endpoint unconditionally - inherited by the app through
# CreateProcessW and by every `& $exe +...` below.
$env:GHOZTTY_PIPE_SUFFIX = "-dividertest$PID"
$errlog = Join-Path $env:TEMP 'ghoztty-split-divider-stderr.log'
$conf = Join-Path $env:TEMP 'ghoztty-split-divider-test.conf'

. (Join-Path $PSScriptRoot 'lib\TestDesktop.ps1')
# T778/T734: the composited window capture that gives the cross-pane scan back.
. (Join-Path $PSScriptRoot 'lib\PaneCapture.ps1')
. (Join-Path $PSScriptRoot 'lib\WindowComposite.ps1')

# T1511: the shared scorer, which is also what ARMS the run - a body that
# unwinds before `Complete-TestBody` may not print a pass and may not stamp.
. (Join-Path $PSScriptRoot 'lib\TestScore.ps1')

$WM_NCHITTEST = 0x0084
$WM_CANCELMODE = 0x001F
$HTTRANSPARENT = -1
$HTCLIENT = 1

$script:pass = 0
$script:fail = 0
$script:skipped = 0
function Assert([bool]$cond, [string]$label) {
    if ($cond) { $script:pass++; Write-Host "PASS  $label" }
    else { $script:fail++; Write-Host "FAIL  $label" -ForegroundColor Red }
}

function Kill-RepoInstances {
    # T351: one shared, path-exact kill (lib\CleanSlate.ps1) instead of a private
    # copy - the filter this replaced also matched a detached instance running from
    # zig-out-release (T53b), and every copy answered "does the agent go too" alone.
    [void](Stop-RepoGhoztty -Exe $exe -AppOnly -SettleMs 500)
}

function Get-Panes([IntPtr]$top) {
    @(Get-TestChildWindows -Window $top -Class 'GhozttyTerminal' | Where-Object Visible)
}

# split_geometry.bandPx mirrored in PowerShell (T233): 2 DIP, never below 2
# physical px. [math]::Round is BANKER'S rounding in .NET while Zig's @round
# is half-away-from-zero, and 125% DPI lands exactly on the midpoint
# (2 * 120/96 = 2.5) - so the naive form would expect 2px where the product
# paints 3 and fail against a healthy build at the scale the user runs.
function Get-ExpectedBandPx([int]$dpi) {
    [math]::Max([int][math]::Round(2.0 * $dpi / 96.0, [MidpointRounding]::AwayFromZero), 2)
}

# split_geometry.flatGutterPx mirrored (T2125): Mac's 6 pt flat gutter, the
# band's line down its middle, never less than a pixel of gutter either side.
function Get-ExpectedGutterPx([int]$dpi) {
    [math]::Max([int][math]::Round(6.0 * $dpi / 96.0, [MidpointRounding]::AwayFromZero), (Get-ExpectedBandPx $dpi) + 2)
}

# True if r,g,b matches the target within tolerance.
function Pixel-Matches([string]$px, [int]$tr, [int]$tg, [int]$tb, [int]$tol = 40) {
    $c = $px -split ','
    ([math]::Abs([int]$c[0] - $tr) -le $tol) -and
    ([math]::Abs([int]$c[1] - $tg) -le $tol) -and
    ([math]::Abs([int]$c[2] - $tb) -le $tol)
}

# A line of "r,g,b" from a PrintWindow capture of the TOP-LEVEL window, in
# SCREEN coordinates so the existing probe math is unchanged. -Horizontal
# scans x from $A to $B at row $Fixed; otherwise y from $A to $B at column
# $Fixed.
#
# Returns $null when the capture held no real content (mid-paint, or a window
# that never painted). That is the replacement for the old screen-pixel
# control: an empty capture must read as "this probe is meaningless", never as
# "the product drew no divider".
function Get-TestStrip {
    param(
        [Parameter(Mandatory = $true)][IntPtr]$Window,
        [Parameter(Mandatory = $true)][int]$Fixed,
        [Parameter(Mandatory = $true)][int]$A,
        [Parameter(Mandatory = $true)][int]$B,
        [switch]$Horizontal
    )
    $many = Get-TestStrips -Window $Window -Fixed @($Fixed) -A $A -B $B -Horizontal:$Horizontal
    if ($null -eq $many) { return $null }
    return ,$many[0]
}

# Several parallel strips out of ONE capture (T228). Sampling the band at more
# than one point along its LENGTH is what tells a full-length band from one
# painted only where the last drag happened to repaint - but a capture per
# point would be three chances to read an empty window and three more SKIP
# sites. One PrintWindow, N strips, one emptiness verdict for all of them.
function Get-TestStrips {
    param(
        [Parameter(Mandatory = $true)][IntPtr]$Window,
        [Parameter(Mandatory = $true)][int[]]$Fixed,
        [Parameter(Mandatory = $true)][int]$A,
        [Parameter(Mandatory = $true)][int]$B,
        [switch]$Horizontal,
        # An already-taken capture to read instead of taking a fresh one - how
        # a HOVERED frame gets probed (T282), since a hover cannot be held
        # across two calls out here. Not disposed: the caller owns it.
        $Shot
    )
    $shot = if ($Shot) { $Shot } else { Get-TestChromePixels -Window $Window }
    try {
        if ((Get-TestDistinctColors -Shot $shot -Whole) -lt 8) { return $null }
        $strips = New-Object System.Collections.Generic.List[object]
        foreach ($f in $Fixed) {
            $out = New-Object System.Collections.Generic.List[string]
            for ($i = $A; $i -le $B; $i++) {
                $c = if ($Horizontal) { Get-TestPixel -Shot $shot -X $i -Y $f }
                     else { Get-TestPixel -Shot $shot -X $f -Y $i }
                if ($null -eq $c) { $out.Add('-1,-1,-1') } else { $out.Add("$($c.R),$($c.G),$($c.B)") }
            }
            $strips.Add($out.ToArray())
        }
        # Unary comma: a bare array return UNROLLS, so a one-element request
        # would hand the caller its first PIXEL instead of its strip.
        return ,$strips.ToArray()
    } finally {
        if (-not $Shot) { Close-TestWindowPixels $shot }
    }
}

# Sample the divider gap (between the top pane's bottom and the bottom pane's
# top) at 3 x-positions; true if any pixel matches the target color. The line
# is 1-2 px wide inside a ~5-7 px never-erased gap, so we look for ANY matching
# pixel, not all.
function Divider-HasColor([IntPtr]$top, $A, $B, [int]$tr, [int]$tg, [int]$tb, [int]$tol = 40) {
    $y0 = $A.Bottom - 2
    $y1 = $B.Top + 2
    foreach ($fx in @(0.3, 0.5, 0.7)) {
        $x = [int]($A.Left + ($A.Right - $A.Left) * $fx)
        $strip = Get-TestStrip -Window $top -Fixed $x -A $y0 -B $y1
        if ($null -eq $strip) { continue }
        foreach ($px in $strip) {
            if (Pixel-Matches $px $tr $tg $tb $tol) { return $true }
        }
    }
    return $false
}

# The parent-visible gap between the two pane rects: its pixel strips and its
# width. Win32 rects are half-open, so pane A owns rows up to Bottom-1 and the
# gap is [A.Bottom .. B.Top-1]. Strip is $null if the capture held no content.
#
# `Strips` crosses the gap at three points ALONG the band (20% / 50% / 80% of
# the pane's cross-axis extent), out of one capture; `Strip` is the middle one,
# which is the single point every probe here used before T228. `A`/`B` are the
# two pane rects, for the tiling assertion in the T155 section.
function Get-GapStrip([IntPtr]$top, [string]$axis, $shot = $null) {
    $panes = @(Get-Panes $top)
    if ($panes.Count -ne 2) { return $null }
    if ($axis -eq 'down') {
        $pa = $panes | Sort-Object Top | Select-Object -First 1
        $pb = $panes | Sort-Object Top | Select-Object -Last 1
        $lo = $pa.Bottom; $hi = $pb.Top - 1
        $at = @(0.2, 0.5, 0.8) | ForEach-Object { [int]($pa.Left + ($pa.Right - $pa.Left) * $_) }
        $horiz = $false
    } else {
        $pa = $panes | Sort-Object Left | Select-Object -First 1
        $pb = $panes | Sort-Object Left | Select-Object -Last 1
        $lo = $pa.Right; $hi = $pb.Left - 1
        $at = @(0.2, 0.5, 0.8) | ForEach-Object { [int]($pa.Top + ($pa.Bottom - $pa.Top) * $_) }
        $horiz = $true
    }
    # No parent-visible gap at all (panes abutting or overlapping) is a
    # RESULT, not a missing measurement: it fails `gap == bandPx` below. Keep
    # it out of the empty-capture skip path it used to share.
    if ($hi -lt $lo) {
        $empty = New-Object object[] 3
        for ($k = 0; $k -lt 3; $k++) { $empty[$k] = @() }
        return [pscustomobject]@{ Strip = @(); Strips = $empty; Gap = ($hi - $lo + 1); A = $pa; B = $pb }
    }
    $strips = Get-TestStrips -Window $top -Fixed $at -A $lo -B $hi -Horizontal:$horiz -Shot $shot
    $mid = if ($null -eq $strips) { $null } else { $strips[1] }
    return [pscustomobject]@{
        Strip = $mid; Strips = $strips; Gap = ($hi - $lo + 1); A = $pa; B = $pb
    }
}

function Dump-Strip([IntPtr]$top, $A, $B, [string]$label) {
    $x = [int](($A.Left + $A.Right) / 2)
    $strip = Get-TestStrip -Window $top -Fixed $x -A ($A.Bottom - 2) -B ($B.Top + 2)
    Write-Host "DEBUG $label strip at x=${x}: $($strip -join ' | ')"
}

# The pane's own WM_NCHITTEST answer at a SCREEN point (lparam is screen
# coordinates for this message). -1 = HTTRANSPARENT, i.e. "this hit belongs to
# the parent's divider band, not to me".
function Get-PaneHitTest([IntPtr]$pane, [int]$x, [int]$y) {
    $lp = [IntPtr](($y -shl 16) -bor ($x -band 0xFFFF))
    return (Invoke-TestMessage -Window $pane -Message ([uint32]$WM_NCHITTEST) -WParam ([IntPtr]0) -LParam $lp)
}

# Posted divider drag along one axis. The down/up land on the TOP-LEVEL window
# because that is where the OS routes a band click once the pane answers
# HTTRANSPARENT (asserted separately).
function Invoke-DividerDrag {
    param(
        [Parameter(Mandatory = $true)][IntPtr]$Top,
        [Parameter(Mandatory = $true)][int]$X0,
        [Parameter(Mandatory = $true)][int]$Y0,
        [Parameter(Mandatory = $true)][int]$X1,
        [Parameter(Mandatory = $true)][int]$Y1,
        [int]$Steps = 8
    )
    [void](Send-TestMouse -Window $Top -Target $Top -X $X0 -Y $Y0 -Action down)
    for ($i = 1; $i -le $Steps; $i++) {
        $x = [int]($X0 + ($X1 - $X0) * $i / $Steps)
        $y = [int]($Y0 + ($Y1 - $Y0) * $i / $Steps)
        [void](Send-TestMouse -Window $Top -Target $Top -X $x -Y $y -Action move)
    }
    [void](Send-TestMouse -Window $Top -Target $Top -X $X1 -Y $Y1 -Action up)
    Start-Sleep -Milliseconds 250
}

function Start-Gui([string]$label, [string[]]$extraArgs, [bool]$control) {
    Kill-RepoInstances
    if ($control) { Remove-Item $errlog -ErrorAction SilentlyContinue }
    $sp = @{ Exe = $exe; Arguments = $extraArgs }
    if ($control) { $sp.StdErr = $errlog }
    $app = Start-OnTestDesktop @sp
    Start-Sleep -Seconds 3
    if ($app.Process -and $app.Process.HasExited) { Write-Host "SETUP FAIL ($label): GUI died at launch"; exit 1 }
    $top = Wait-TestWindow -ProcessId $app.Pid -Class 'GhozttyWindow'
    if ($top -eq [IntPtr]::Zero) { Write-Host "SETUP FAIL ($label): top window not found"; exit 1 }
    Assert (-not (Test-TestDesktopLeak -ProcessId $app.Pid)) `
        "$label window is NOT enumerable on the interactive desktop"
    & $exe +split --direction=down | Out-Null
    Start-Sleep -Milliseconds 800
    $panes = @(Get-Panes $top)
    Assert ($panes.Count -eq 2) "$label setup: 2 visible panes"
    if ($panes.Count -ne 2) { Stop-Process -Id $app.Pid -Force -ErrorAction SilentlyContinue; exit 1 }
    [void](Focus-TestWindow -Window $top -Child ([IntPtr]($panes[0].Hwnd)))
    Start-Sleep -Milliseconds 200
    [pscustomobject]@{ App = $app; Top = $top; Panes = $panes }
}

# Common args: hermetic config, no dim overlays near the gap, black terminal,
# and no session manifest to restore into the next launch (T131).
# T1831: this script's subject is the FLAT style's divider line; the default
# is now elevated (a real gap, no line), which pane-elevation.ps1 covers.
# T4313: pane headers are on by default since T4273, and a header sits between
# the gutter and the lower pane's terminal - this script measures the gutter
# from the terminal windows' rects, so it pins the header off (as
# pane-grab-handle.ps1 does). The header-on default is its own T4313 section.
$common = @('--config-default-files=false', '--background=#000000', '--macos-pane-style=flat',
    '--unfocused-split-opacity=1', '--session-persistence=false', '--macos-pane-header=false')

Kill-RepoInstances

# Watch the user's desktop for the whole run: nothing we launch may ever take
# foreground there. That is the complaint the test desktop exists to fix.
Start-TestForegroundWatch
$td = New-TestDesktop -Interactive:$Interactive
$launched = @()

try {

# ---------------------------------------------------------------------------
# Run 1: config file sets red; live reload re-colors to blue.
# ---------------------------------------------------------------------------
Set-Content -Path $conf -Value 'split-divider-color = ff0000' -Encoding Ascii
$g = Start-Gui 'red' ($common + "--config-file=$conf") $true
$launched += $script:GhozttyTestDesktopPids
$app = $g.App; $top = $g.Top
$A = $g.Panes | Sort-Object Top | Select-Object -First 1   # top pane
$B = $g.Panes | Sort-Object Top | Select-Object -Last 1    # bottom pane (focused)

# -NegativeControl flips this to "the red divider is NOT there", so a passing
# run would mean the pixel probe reads the same answer either way.
$hasRed = Divider-HasColor $top $A $B 255 0 0
if ($NegativeControl) {
    Write-Host 'NEGATIVE CONTROL: asserting the red divider is ABSENT - this run MUST fail'
    Assert (-not $hasRed) 'red: divider gap has NO red pixel (negative control)'
} else {
    Assert $hasRed 'red: divider gap has a red pixel (split-divider-color honored)'
}
if (-not $hasRed) { Dump-Strip $top $A $B 'red' }
Assert (-not (Divider-HasColor $top $A $B 128 128 128)) 'red: hardcoded gray divider is gone'

# Positive control: ctrl+k reaches binding dispatch (debug log only).
[void](Send-TestKeys -Window $top -Target ([IntPtr]$B.Hwnd) -Modifiers ctrl -Key K)
Start-Sleep -Milliseconds 400
$debugLogging = $false
if (Test-Path $errlog) {
    if (-not (Select-String -Path $errlog -Pattern 'clear_screen' -Quiet)) {
        Write-Host 'ABORT: positive control failed (clear_screen never dispatched) - injection broken, not a T73 verdict'
        Stop-Process -Id $app.Pid -Force -ErrorAction SilentlyContinue; exit 1
    }
    # Same line doubles as the "log.debug survives in this build" probe, which
    # the T252 log oracle below needs: without it, a debug build that stopped
    # emitting its marker is indistinguishable from a release build that never
    # could, and the oracle would pass by falling into its degraded branch.
    $debugLogging = $true
    Write-Host 'OK    positive control: injection reaches bindings (clear_screen dispatched)'
} else {
    Write-Host 'OK    positive control degraded: no debug log (release build), chord delivery only'
}

# Rewrite the config file, reload with ctrl+shift+, and poll for cyan.
#
# CYAN, not the blue this used to use (T251). Pure blue is 2.44:1 against this
# black background - under the 3:1 chrome floor the product now enforces at
# paint time - so the painted band is a LIGHTENED blue and an exact-color probe
# would read a floor doing its job as a broken reload. Cyan is 16.7:1 and is
# painted verbatim, so this assertion keeps testing what it is named for: that
# a config reload re-colors the divider live. The floor itself is asserted in
# its own section below, against a color chosen to trip it.
Set-Content -Path $conf -Value 'split-divider-color = 00ffff' -Encoding Ascii
# Dropped before the chord so the log oracle below cannot read a leftover.
if (Test-Path $errlog) { Clear-Content $errlog -ErrorAction SilentlyContinue }
Assert (Send-TestKeys -Window $top -Target ([IntPtr]$B.Hwnd) -Modifiers ctrl, shift -Key comma) `
    'red->cyan: reload chord delivered'
$cyan = $false
for ($t = 0; $t -lt 25; $t++) {
    if (Divider-HasColor $top $A $B 0 255 255) { $cyan = $true; break }
    Start-Sleep -Milliseconds 200
}
Assert $cyan 'red->cyan: config reload re-colored the divider live'
if (-not $cyan) { Dump-Strip $top $A $B 'red->cyan' }

# THE PIXEL ABOVE PROVES THE COLOR, NOT THE CALLER (T252). Measured
# 2026-08-11 across three builds: with onConfigChange's divider repaint
# deleted outright, the cyan assertion still passed, so the band was being
# repainted by something that was not the reload. (T765 named it: this
# script's own `PrintWindow` capture - see the header.) An assertion that
# passes on a build with its subject removed is not testing its subject, so
# the second half is the debug-log oracle (the hero-mode.ps1 idiom):
# `refreshAllDividerBands` names itself and how many bands it asked to
# repaint. Degrades to a note on a release build, where log.debug is compiled
# out - the pixel half still stands there.
if ($debugLogging) {
    $bandLog = @(Select-String -Path $errlog -Pattern 'divider bands invalidated count=(\d+)' `
            -ErrorAction SilentlyContinue)
    $bands = if ($bandLog.Count -gt 0) { [int]$bandLog[-1].Matches[0].Groups[1].Value } else { -1 }
    Assert ($bands -gt 0) `
        "red->cyan: the reload itself asked for the repaint (refreshAllDividerBands invalidated $bands band(s))"

    # T765: and the reload asked for THAT and nothing more. The band is
    # invalidated and painted inside `refreshAllDividerBands`, so by the end of
    # the reload the window owes no repaint at all. A future step that starts
    # dirtying the whole client - a full-window repaint on every reload - turns
    # this red and names itself; nothing else in the suite would notice, because
    # every pixel probe here repaints the client itself.
    #
    # The band count above is this assertion's in-band control: it is the same
    # reload proving it DID invalidate something, so an empty region here cannot
    # be read as "the reload never ran" or "the log line went missing".
    $updLog = @(Select-String -Path $errlog `
            -Pattern 'config reload left update region any=(\d+) l=(-?\d+) t=(-?\d+) r=(-?\d+) b=(-?\d+)' `
            -ErrorAction SilentlyContinue)
    if ($updLog.Count -eq 0) {
        Assert $false 'red->cyan: the reload reported what it left dirty (T765 log line missing)'
    } else {
        $m = $updLog[-1].Matches[0].Groups
        $any = [int]$m[1].Value
        $rect = "$($m[2].Value),$($m[3].Value),$($m[4].Value),$($m[5].Value)"
        Assert ($any -eq 0) `
            "red->cyan: the reload left NO client area dirty behind it (any=$any rect=$rect)"
    }

    # T1590: and it did that work ONCE. The core sends one config_change per
    # surface plus one for the app; the window rebuild used to run for every
    # one of them, so this two-pane window logged the update-region line three
    # times for one chord. One window, one app-scoped pass, one line. The band
    # count above is the control here too: the reload demonstrably ran.
    $passes = @(Select-String -Path $errlog -Pattern 'config_change applied app-wide' `
            -ErrorAction SilentlyContinue).Count
    Assert ($updLog.Count -eq 1 -and $passes -eq 1) `
        "red->cyan: one reload rebuilt the window once (update-region lines=$($updLog.Count), app-wide passes=$passes, panes=2)"
} else {
    Write-Host 'OK    log oracle degraded: no debug log (release build), pixel half only'
}

Assert (-not ($app.Process -and $app.Process.HasExited)) 'red: no crash'
Stop-Process -Id $app.Pid -Force -ErrorAction SilentlyContinue

# ---------------------------------------------------------------------------
# Run 2: no color set -> the fallback DERIVED from the terminal background
# (T581), not a fixed gray. Mac's `splitDividerColor` darkens the background
# (40% on a dark one), and on this harness's `--background=#000000` that is
# still black - so what reaches the pixel is the 3:1 floor lifting it off the
# background, 90,89,89. The exact value is asserted in the unit tests
# ("fallbackColor: derived from black or white, the PAINTED divider still
# clears 3:1"); here it is the observable proof that the derivation, not the
# old 0x808080 literal, is what the window paints.
#
# Captures stderr ($true) so the T233 section below can read the divider-hover
# debug oracle - a posted hover cannot survive to a pixel capture here.
# ---------------------------------------------------------------------------
$g = Start-Gui 'default' $common $true
$launched += $script:GhozttyTestDesktopPids
$app = $g.App; $top = $g.Top
$A = $g.Panes | Sort-Object Top | Select-Object -First 1
$B = $g.Panes | Sort-Object Top | Select-Object -Last 1

# Tolerance 6, not the default 40: the retired 0x808080 literal is 38 away
# from the derived value, so a loose match would pass on a build that never
# changed.
Assert (Divider-HasColor $top $A $B 90 89 89 6) 'default: divider gap has the derived fallback pixel'
if (-not (Divider-HasColor $top $A $B 90 89 89 6)) { Dump-Strip $top $A $B 'default' }
Assert (-not (Divider-HasColor $top $A $B 128 128 128 6)) 'default: the fixed 0x808080 fallback is gone (T581)'

# ---------------------------------------------------------------------------
# T2125 (Mac 2811a3043), replacing T94's grab band: the divider takes the
# mouse in its GUTTER and nowhere else. T94 reached ~4.5 DIP into each pane
# and made the panes fall through (HTTRANSPARENT) there; Mac then moved every
# resizer into a real 6 pt gutter, so a click just inside a pane's edge is the
# pane's. Asserted at both ends of the gutter and one pixel past each:
#   * the pane keeps the hit (HTCLIENT) on its own edge pixel and at its
#     center - nothing falls through any more;
#   * a press on the gutter's first and last pixel drags the divider;
#   * a press one pixel inside either pane does NOT (posted to the top-level
#     window, so it is the window's own hit test that refuses it).
# ---------------------------------------------------------------------------
function Get-DividerLine([IntPtr]$top) {
    $panes = @(Get-Panes $top)
    $pa = $panes | Sort-Object Top | Select-Object -First 1
    $pb = $panes | Sort-Object Top | Select-Object -Last 1
    [pscustomobject]@{
        A = $pa; B = $pb
        X = [int](($pa.Left + $pa.Right) / 2)
        Y = [int](($pa.Bottom + $pb.Top) / 2)
    }
}

$d = Get-DividerLine $top
# Pane rects are edge-exclusive, so the gutter is rows A.Bottom .. B.Top-1.
$gFirst = $d.A.Bottom; $gLast = $d.B.Top - 1
Assert ($gLast -ge $gFirst) "T2125: there is a gutter between the panes (rows $gFirst..$gLast)"
Assert ((Get-PaneHitTest ([IntPtr]$d.B.Hwnd) $d.X $d.B.Top) -eq $HTCLIENT) `
    'T2125: the lower pane keeps the hit on its own top pixel (no fall-through)'
Assert ((Get-PaneHitTest ([IntPtr]$d.A.Hwnd) $d.X ($d.A.Bottom - 1)) -eq $HTCLIENT) `
    'T2125: the upper pane keeps the hit on its own bottom pixel (no fall-through)'
Assert ((Get-PaneHitTest ([IntPtr]$d.B.Hwnd) $d.X ([int](($d.B.Top + $d.B.Bottom) / 2))) -eq $HTCLIENT) `
    'T2125: the pane keeps the hit at its center'

# A press one pixel inside either pane is the pane's: the divider stays put.
$before = $d.Y
Invoke-DividerDrag -Top $top -X0 $d.X -Y0 $d.B.Top -X1 $d.X -Y1 ($d.B.Top + 80)
$d = Get-DividerLine $top
Assert ([math]::Abs($d.Y - $before) -le 1) "T2125: a press just inside the lower pane does not resize (line $before -> $($d.Y))"
$before = $d.Y
Invoke-DividerDrag -Top $top -X0 $d.X -Y0 ($d.A.Bottom - 1) -X1 $d.X -Y1 ($d.A.Bottom - 81)
$d = Get-DividerLine $top
Assert ([math]::Abs($d.Y - $before) -le 1) "T2125: a press just inside the upper pane does not resize (line $before -> $($d.Y))"

# A press on the gutter's last pixel: the divider follows the mouse down.
$before = $d.Y
$gLast = $d.B.Top - 1
Invoke-DividerDrag -Top $top -X0 $d.X -Y0 $gLast -X1 $d.X -Y1 ($gLast + 80)
$d = Get-DividerLine $top
Assert ($d.Y -gt $before + 40) "T2125: a drag from the gutter's last pixel resized (line $before -> $($d.Y))"

# A press on the (moved) gutter's first pixel: the divider follows it up.
$before = $d.Y
$gFirst = $d.A.Bottom
Invoke-DividerDrag -Top $top -X0 $d.X -Y0 $gFirst -X1 $d.X -Y1 ($gFirst - 80)
$d = Get-DividerLine $top
Assert ($d.Y -lt $before - 40) "T2125: a drag from the gutter's first pixel resized (line $before -> $($d.Y))"

# T2130: a drag whose capture is taken away (Alt+Tab, a system dialog, a menu)
# never sees its button-up. WM_CANCELMODE is what Windows itself sends to
# abandon a mode - DefWindowProc releases the capture, which delivers
# WM_CAPTURECHANGED - so it is the real interruption, not a stand-in for it.
# Before the fix the drag stayed armed and the button-less moves after it went
# on resizing. Control: the mid-drag move DID resize, so a frozen line is the
# cancel's doing and not a drag that never started.
$before = $d.Y
$gLast = $d.B.Top - 1
[void](Send-TestMouse -Window $top -Target $top -X $d.X -Y $gLast -Action down)
[void](Send-TestMouse -Window $top -Target $top -X $d.X -Y ($gLast + 40) -Action move)
Start-Sleep -Milliseconds 250
$mid = (Get-DividerLine $top).Y
Assert ($mid -gt $before + 20) "T2130 control: the drag resized before the capture was lost (line $before -> $mid)"
[void](Invoke-TestMessage -Window $top -Message ([uint32]$WM_CANCELMODE) -WParam ([IntPtr]0) -LParam ([IntPtr]0))
Start-Sleep -Milliseconds 150
[void](Send-TestMouse -Window $top -Target $top -X $d.X -Y ($gLast + 120) -Action move)
[void](Send-TestMouse -Window $top -Target $top -X $d.X -Y ($gLast + 140) -Action move)
Start-Sleep -Milliseconds 250
$d = Get-DividerLine $top
Assert ([math]::Abs($d.Y - $mid) -le 1) "T2130: moves after the capture was lost leave the divider where it was (line $mid -> $($d.Y))"
# No up was owed, but a stray one must land as nothing.
[void](Send-TestMouse -Window $top -Target $top -X $d.X -Y ($gLast + 140) -Action up)
Start-Sleep -Milliseconds 150

# ---------------------------------------------------------------------------
# T233: the band is 2 DIP, and HOVER IS A COLOR CHANGE, not just a cursor.
#
# The user, 2026-07-31: "I think the splitter lines should be 2px and have a
# hover color that emphasizes it." Before this the divider was 1 DIP - one
# physical pixel at both 100% and 125%, the two scales most users run - and
# hovering it changed only the mouse cursor, which tells nobody who is looking
# at the divider and shows up on no screenshot.
#
# A POSTED WM_MOUSEMOVE CANNOT HOLD A HOVER HERE, and that shapes the oracle.
# Measured 2026-07-31 with a debug log on both sides: a posted move at the band
# DOES set the state - the log reads `divider hover=0` - and then the OS posts
# WM_MOUSELEAVE within one frame and it reads `divider hover=null` again,
# because TrackMouseEvent watches the REAL cursor and there is none over the
# window (SetCursorPos fails off the input desktop; see the header). The band
# is back to rest before the first capture 60ms later. That is a harness
# limit, not a product defect: on a real desktop the leave arrives when the
# real pointer leaves, which is exactly the un-hover.
#
# So the claim is proved in three ways, which since T282 include the direct
# one:
#
#   * THE HOVERED COLOR - by pixels, in the hovered frame itself
#     (`Get-TestHoverCapture`, T282). The app hit-tests, sends the move,
#     repaints and captures on ONE GUI-thread stack, and a posted message is
#     only ever drained by the message loop - which is never reached in the
#     middle - so the leave described above cannot land between the move and
#     the paint. This is the assertion the two below stood in for.
#   * THE COLOR UNDER A DRAG - by pixels, mid-drag. A drag holds the same
#     `hot` state through the same paint (`paintDividers` computes ONE hot
#     color and uses it for hover and drag alike), and `dragging_split` does
#     not depend on the cursor, so it survives the leave. Kept: "the band
#     stays lit while being dragged" is its own claim (design system §5), not
#     a workaround any more.
#   * THE TRIGGER - by the debug-log oracle (the hero-mode.ps1 idiom): a move
#     onto the band sets the state and a move off it clears it. Degrades to a
#     skip on a release build, where log.debug is compiled out.
#
# Tolerance is 6, not the 40 used for "is it red or blue" - the two states are
# 25/channel apart by design, so a loose tolerance would call them equal and
# pass on a build with no hover at all.
# ---------------------------------------------------------------------------
$REST_G = 90            # derived fallback, floored to 3:1 on --background=#000000 (T581)
$HOT_G = 115            # + HOVER_DELTA (25), the dark-theme direction
$TOL = 6

# True if any pixel of the parent-visible gap matches; $null if the capture
# held no content (same "meaningless probe" contract as Get-TestStrip).
function Gap-Has([IntPtr]$top, [int]$v, $shot = $null) {
    $gap = Get-GapStrip $top 'down' $shot
    if ($null -eq $gap -or $null -eq $gap.Strip) { return $null }
    foreach ($px in $gap.Strip) { if (Pixel-Matches $px $v $v $v $TOL) { return $true } }
    return $false
}

$dpiNow = Get-TestWindowDpi -Window $top
$expBand = Get-ExpectedBandPx $dpiNow
$expGutter = Get-ExpectedGutterPx $dpiNow
$gapNow = Get-GapStrip $top 'down'
if ($null -eq $gapNow) {
    Assert $false 'T233: could not measure the divider gap'
} else {
    # T2125: the gap is the 6 DIP gutter; the 2 DIP band is the line in it.
    Assert ($gapNow.Gap -eq $expGutter) `
        "T2125: the gutter is 6 DIP ($dpiNow dpi -> ${expGutter}px expected, got $($gapNow.Gap)px)"
    if ($null -ne $gapNow.Strip) {
        $lineW = @($gapNow.Strip | Where-Object { Pixel-Matches $_ $REST_G $REST_G $REST_G $TOL }).Count
        Assert ($lineW -eq $expBand) `
            "T233: the visible line is 2 DIP ($dpiNow dpi -> ${expBand}px expected, got ${lineW}px)"
        Assert ($lineW -ge 2) `
            "T233: the line is never a single physical pixel (got ${lineW}px at $dpiNow dpi)"
    } else {
        Write-Host "SKIP T233 line width: empty capture"; $script:skipped++
    }
}

$d = Get-DividerLine $top
$paneCenterY = [int](($d.B.Top + $d.B.Bottom) / 2)

# T2253 (Mac a81db68f9 + 5e4f30144): a hovered or dragged gutter shows a 4 DIP
# accent bar down its middle - half strength on hover, full while dragged -
# that covers the 2 DIP line, and never stays lit after release. The colour is
# the system accent held to the 3:1 floor against the terminal, which the
# script reads from the app's own debug line rather than re-deriving the
# floor (chrome_theme.zig's sweep owns that arithmetic; gutter_bar.zig's unit
# tests own the blend). Over the hot line a half-strength bar is the midpoint.
function Get-BarRgb([string]$strength) {
    if (-not (Test-Path $errlog)) { return $null }
    $m = @(Select-String -Path $errlog -Pattern "gutter bar divider $strength rgb=(\d+),(\d+),(\d+)" -ErrorAction SilentlyContinue)
    if ($m.Count -eq 0) { return $null }
    $g2 = $m[-1].Matches[0].Groups
    return @([int]$g2[1].Value, [int]$g2[2].Value, [int]$g2[3].Value)
}
function Gap-HasRgb([IntPtr]$top, [int[]]$rgb, $shot = $null) {
    $gap = Get-GapStrip $top 'down' $shot
    if ($null -eq $gap -or $null -eq $gap.Strip) { return $null }
    foreach ($px in $gap.Strip) { if (Pixel-Matches $px $rgb[0] $rgb[1] $rgb[2] $TOL) { return $true } }
    return $false
}
function Mix-Half([int[]]$rgb, [int]$under) {
    return @($rgb | ForEach-Object { [int][math]::Round($under + ($_ - $under) * 0.5) })
}

# Rest: pointer parked deep inside a pane, far outside the grab band.
[void](Send-TestMouse -Window $top -Target $top -X $d.X -Y $paneCenterY -Action move)
Start-Sleep -Milliseconds 300
$restIsRest = Gap-Has $top $REST_G
$restIsHot = Gap-Has $top $HOT_G
if ($null -eq $restIsRest -or $null -eq $restIsHot) {
    Write-Host 'SKIP T233 (rest): empty capture - pixel probe would be meaningless'; $script:skipped++
} else {
    Assert ($restIsRest -eq $true) 'T233 rest: the un-hovered band is the configured gray'
    Assert ($restIsHot -eq $false) 'T233 rest: the un-hovered band is NOT the hover gray'
}

# Hover TRIGGER: a move onto the band sets the hot state, a move off it drops
# it. Read from the debug log, because the state cannot survive to a capture
# (see above). The marker is dropped between the two probes so the second
# reading cannot be the first one's leftovers.
$hoverLogged = $null
if (Test-Path $errlog) {
    Clear-Content $errlog -ErrorAction SilentlyContinue
    [void](Send-TestMouse -Window $top -Target $top -X $d.X -Y $d.Y -Action move)
    Start-Sleep -Milliseconds 300
    $onBand = @(Select-String -Path $errlog -Pattern 'divider hover=\d' -ErrorAction SilentlyContinue)
    $offBand = @(Select-String -Path $errlog -Pattern 'divider hover=null' -ErrorAction SilentlyContinue)
    $hoverLogged = ($onBand.Count -gt 0)
    if ($hoverLogged) {
        Assert ($onBand.Count -gt 0) 'T233 hover: a move onto the band sets the hot state'
        Assert ($offBand.Count -gt 0) 'T233 hover: leaving the band drops it back to rest'
    }
}
if (-not $hoverLogged) {
    Write-Host 'SKIP T233 hover trigger: no debug log (release build) - the drag pixels below still cover the color'; $script:skipped++
}

# THE HOVER COLOR ITSELF, in pixels (T282). The drag below proves the same
# `hot` color through a state that survives a leave, which is real evidence but
# is not the gesture the user described. `Get-TestHoverCapture` has the app
# paint and capture the frame with the band hovered, on one GUI-thread stack
# the message loop is never reached in the middle of, so the posted
# WM_MOUSELEAVE cannot get in between the move and the paint.
$hoverShot = Get-TestHoverCapture -Hwnd $top -Composed:(-not (Test-TestCompChromeOptedOut)) -X $d.X -Y $d.Y
$hoverBar = Get-BarRgb 'hover'
$hoverIsHot = if ($null -eq $hoverBar) { $null } else { Gap-HasRgb $top (Mix-Half $hoverBar $HOT_G) $hoverShot }
$hoverIsRest = Gap-Has $top $REST_G $hoverShot
# T946: the app also says whether the move altered a single pixel of the frame
# (T845). Reading the gray alone infers "the hover took" from how the band
# looks, which a capture of the wrong instant satisfies whenever the band
# happens to be the right color; `changed` is the app's own before/after.
$hoverChanged = if ($hoverShot) { [bool]$hoverShot.Changed } else { $null }
Close-TestHoverCapture $hoverShot
if ($null -eq $hoverIsHot -or $null -eq $hoverIsRest) {
    Write-Host "SKIP T233 (hover color): no usable hovered capture ($(Get-LastHoverCaptureError))"; $script:skipped++
} else {
    Assert ($hoverChanged -eq $true) "T946 hover: the hovered capture is a frame the move CHANGED (changed=$hoverChanged)"
    Assert ($hoverIsHot -eq $true) "T2253 hover: the hovered gutter shows the accent bar at half strength over the hot line (bar $($hoverBar -join ','), changed=$hoverChanged)"
    Assert ($hoverIsRest -eq $false) "T233 hover: ...and no longer the rest gray (changed=$hoverChanged)"
}

# A drag is a HELD hover (design system section 5): the mark must not drop
# back to rest at the moment it is grabbed. Down on the band, one move, and
# read the band mid-drag.
[void](Send-TestMouse -Window $top -Target $top -X $d.X -Y $d.Y -Action down)
[void](Send-TestMouse -Window $top -Target $top -X $d.X -Y ($d.Y + 20) -Action move)
Start-Sleep -Milliseconds 250
$dragBar = Get-BarRgb 'drag'
$dragIsHot = if ($null -eq $dragBar) { $null } else { Gap-HasRgb $top $dragBar }
[void](Send-TestMouse -Window $top -Target $top -X $d.X -Y ($d.Y + 20) -Action up)
Start-Sleep -Milliseconds 250
if ($null -eq $dragIsHot) { Write-Host 'SKIP T2253 (drag): empty capture or no debug log'; $script:skipped++ }
else { Assert ($dragIsHot -eq $true) "T2253 drag: the dragged gutter shows the accent bar at full strength (bar $($dragBar -join ','))" }

# T2253 release (Mac 5e4f30144): let go, and the bar goes out with the drag.
# Off the input desktop there is no readable cursor, so the re-asked hover is
# "over nothing" - exactly the pointer-already-left case the Mac fix is about:
# nothing may keep it lit. Read with the pointer not moved since the release.
if ($null -ne $dragBar) {
    $relLit = Gap-HasRgb $top $dragBar
    $relHalf = Gap-HasRgb $top (Mix-Half $dragBar $HOT_G)
    $relLog = @(Select-String -Path $errlog -Pattern 'divider drag released hover=null' -ErrorAction SilentlyContinue)
    if ($null -eq $relLit) { Write-Host 'SKIP T2253 (release): empty capture'; $script:skipped++ }
    else {
        Assert ($relLit -eq $false -and $relHalf -eq $false) 'T2253 release: no bar is left lit after the drag lets go'
        Assert ($relLog.Count -gt 0) 'T2253 release: the drag end re-asked the hover and found the pointer off the gutter'
    }
}

# And back to rest once the pointer leaves it again.
[void](Send-TestMouse -Window $top -Target $top -X $d.X -Y $paneCenterY -Action move)
Start-Sleep -Milliseconds 300
$backIsRest = Gap-Has $top $REST_G
$backIsHot = Gap-Has $top $HOT_G
if ($null -eq $backIsRest -or $null -eq $backIsHot) {
    Write-Host 'SKIP T233 (un-hover): empty capture'; $script:skipped++
} else {
    Assert ($backIsRest -eq $true) 'T233 un-hover: the band returns to the rest gray'
    Assert ($backIsHot -eq $false) 'T233 un-hover: the hover shade is gone'
    if ($null -ne $dragBar) {
        Assert ((Gap-HasRgb $top $dragBar) -eq $false) 'T2253 un-hover: no accent bar at rest'
    }
}

Assert (-not ($app.Process -and $app.Process.HasExited)) 'default: no crash'
Stop-Process -Id $app.Pid -Force -ErrorAction SilentlyContinue

# ---------------------------------------------------------------------------
# T251: a deliberately terrible `split-divider-color` still paints a band you
# can see - and so does its hover.
#
# `split-divider-color` is an unconstrained user color and nothing used to
# check it against the pane background, so `#0a0a0a` on a black terminal was an
# invisible divider (1.10:1) whose T233 hover shade (#232323) was invisible too
# (1.42:1). The control disappeared and its feedback went with it. The product
# now applies the design system's 3:1 chrome floor (section 2.3/5) at PAINT
# time - the config value itself is untouched, so it round-trips - which is a
# deliberate divergence from Mac, where the raw value is filled as-is.
#
# The oracle is the measured band pixel, scored the same way the floor is
# defined: WCAG contrast against the pane background, which here is #000000.
# That is stronger than "is it some other color" - it is the actual rule.
# Tolerance is not a factor: the band is a GDI solid fill of one brush color.
# ---------------------------------------------------------------------------
function Get-WcagLuminance([int]$r, [int]$g, [int]$b) {
    $lin = @(0.0, 0.0, 0.0)
    $ch = @($r, $g, $b)
    for ($i = 0; $i -lt 3; $i++) {
        $v = $ch[$i] / 255.0
        $lin[$i] = if ($v -le 0.04045) { $v / 12.92 } else { [math]::Pow(($v + 0.055) / 1.055, 2.4) }
    }
    return 0.2126 * $lin[0] + 0.7152 * $lin[1] + 0.0722 * $lin[2]
}
function Get-WcagContrast([string]$px, [int]$br, [int]$bg2, [int]$bb) {
    $c = $px -split ','
    $l1 = Get-WcagLuminance ([int]$c[0]) ([int]$c[1]) ([int]$c[2])
    $l2 = Get-WcagLuminance $br $bg2 $bb
    $hi = [math]::Max($l1, $l2); $lo = [math]::Min($l1, $l2)
    return ($hi + 0.05) / ($lo + 0.05)
}
# The best contrast any pixel of the divider gap reaches against black, plus
# the pixel that reached it. $null if the capture held no content.
function Get-BandContrast([IntPtr]$top) {
    $gap = Get-GapStrip $top 'down'
    if ($null -eq $gap -or $null -eq $gap.Strip) { return $null }
    $best = 0.0; $bestPx = ''
    foreach ($px in $gap.Strip) {
        $r = Get-WcagContrast $px 0 0 0
        if ($r -gt $best) { $best = $r; $bestPx = $px }
    }
    return [pscustomobject]@{ Ratio = $best; Pixel = $bestPx }
}

# ---------------------------------------------------------------------------
# T4313: the SHIPPING default wears pane headers (T4273), and every run above
# pins them off because it measures the gutter from the terminal windows'
# rects - with a header on, the lower pane's 30 DIP header sits between the
# gutter and its terminal, so A.Bottom..B.Top is gutter + header (46 px at
# 120 dpi read as a 46 px "gutter" in the 2026-12-12 sweep). This run keeps the
# default and asserts what the user gets with it: the gap is exactly one gutter
# plus one header band, and a drag from either end of the REAL gutter (the
# rows above the header) still resizes. The divider's position is read from
# the upper pane's bottom edge, which only a resize moves.
# ---------------------------------------------------------------------------
$hdrArgs = @($common | Where-Object { $_ -ne '--macos-pane-header=false' })
Assert ($hdrArgs.Count -eq $common.Count - 1) 'T4313 setup: the header-on run drops exactly the header pin'
$gh = Start-Gui 'header-on' $hdrArgs $false
$launched += $script:GhozttyTestDesktopPids
$topH = $gh.Top
$dpiH = Get-TestWindowDpi -Window $topH
$expGH = Get-ExpectedGutterPx $dpiH
$bandH = [int][math]::Round(30.0 * ($dpiH / 96.0), [MidpointRounding]::AwayFromZero)
$dh = Get-DividerLine $topH
$gapH = $dh.B.Top - $dh.A.Bottom
Assert ([math]::Abs($gapH - ($expGH + $bandH)) -le 1) `
    "T4313 header on: the terminals are one gutter ($expGH px) plus one 30 DIP header ($bandH px) apart at $dpiH dpi (got $gapH px)"
# The gutter's last pixel is the row just above the lower pane's header.
$beforeH = $dh.A.Bottom
$hLast = $dh.B.Top - $bandH - 1
Invoke-DividerDrag -Top $topH -X0 $dh.X -Y0 $hLast -X1 $dh.X -Y1 ($hLast + 80)
$dh = Get-DividerLine $topH
Assert ($dh.A.Bottom -gt $beforeH + 40) "T4313 header on: a drag from the gutter's last pixel resized (upper pane bottom $beforeH -> $($dh.A.Bottom))"
$beforeH = $dh.A.Bottom
Invoke-DividerDrag -Top $topH -X0 $dh.X -Y0 $dh.A.Bottom -X1 $dh.X -Y1 ($dh.A.Bottom - 80)
$dh = Get-DividerLine $topH
Assert ($dh.A.Bottom -lt $beforeH - 40) "T4313 header on: a drag from the gutter's first pixel resized (upper pane bottom $beforeH -> $($dh.A.Bottom))"
Stop-Process -Id $gh.App.Pid -Force -ErrorAction SilentlyContinue

Kill-RepoInstances
$g251 = Start-Gui 'floor' ($common + @('--split-divider-color=0a0a0a')) $false
$launched += $script:GhozttyTestDesktopPids
$app251 = $g251.App; $top251 = $g251.Top

$rest251 = Get-BandContrast $top251
if ($null -eq $rest251) {
    Write-Host 'SKIP T251 (rest): empty capture - pixel probe would be meaningless'; $script:skipped++
} else {
    Assert ($rest251.Ratio -ge 3.0) `
        "T251 rest: a #0a0a0a divider on a black terminal still clears 3:1 (got $([math]::Round($rest251.Ratio,2)):1 at pixel $($rest251.Pixel))"
    # And it is not the color a floor-blind build would paint: #0a0a0a is
    # 1.10:1, so this is the same claim stated as the defect.
    Assert (-not (Pixel-Matches $rest251.Pixel 10 10 10 6)) `
        "T251 rest: the band is NOT the raw unreadable #0a0a0a (pixel $($rest251.Pixel))"
}

# The hover/drag state has to clear the floor too - a rest color that is legible
# whose hover shade is not is the same defect one frame later. Read mid-DRAG,
# for the reason the T233 section spells out: a posted move cannot hold a hover
# on a background desktop, while `dragging_split` does not consult the cursor.
$d251 = Get-DividerLine $top251
[void](Send-TestMouse -Window $top251 -Target $top251 -X $d251.X -Y $d251.Y -Action down)
[void](Send-TestMouse -Window $top251 -Target $top251 -X $d251.X -Y ($d251.Y + 20) -Action move)
Start-Sleep -Milliseconds 250
$hot251 = Get-BandContrast $top251
[void](Send-TestMouse -Window $top251 -Target $top251 -X $d251.X -Y ($d251.Y + 20) -Action up)
Start-Sleep -Milliseconds 250
if ($null -eq $hot251 -or $null -eq $rest251) {
    Write-Host 'SKIP T251 (drag): empty capture'; $script:skipped++
} else {
    Assert ($hot251.Ratio -ge 3.0) `
        "T251 drag: the hovered band clears 3:1 too (got $([math]::Round($hot251.Ratio,2)):1 at pixel $($hot251.Pixel))"
    Assert ($hot251.Pixel -ne $rest251.Pixel) `
        "T251 drag: the hover is still a visible change (rest $($rest251.Pixel) -> hot $($hot251.Pixel))"
}

Assert (-not ($app251.Process -and $app251.Process.HasExited)) 'T251: no crash'
Stop-Process -Id $app251.Pid -Force -ErrorAction SilentlyContinue

# ---------------------------------------------------------------------------
# T155: the visible gap between panes is ONE solid divider band.
#
# The old code left a ~5 DIP gap between the panes and stroked a hairline
# down the middle of it, while the parent's WM_ERASEBKGND painted nothing -
# so every ratio change stroked a NEW line and left the OLD one on screen.
# The user's screenshot showed two parallel verticals and a 3-line stack.
#
# THE ORACLE CHANGED SHAPE IN THE MIGRATION, and this is the second thing in
# this script that a background desktop cannot express. The old version
# scanned a full scanline ACROSS both panes and counted runs, on the premise
# that a stale line under a pane has been overpainted by that pane and so
# cannot be counted. That premise is a COMPOSITED-SCREEN fact, and there is no
# composite here: measured 2026-07-31, a PrintWindow capture keeps every
# intermediate line a drag ever painted (3 drags -> 13 runs), because the GL
# child does not overpaint the parent's backing store in that render. A
# full-window repaint does not clear them either. Scored that way the test
# fails against a healthy product, for pixels no user can see.
#
# So the scan is now confined to what IS parent-visible: the strip between the
# two pane rects. That still states the fix exactly, and arguably better:
#
#   * the gap must BE the band (pane rects abut it) - `gap == bandPx`, which
#     is the geometry half and needs no pixels at all. The pre-fix ~5 DIP gap
#     fails this outright.
#   * every pixel of that gap must be divider-colored, in ONE run. A hairline
#     stroked down the middle of a wider gap reads as a run narrower than the
#     gap; a surviving stale line inside the gap reads as a second run. Those
#     are the two shapes of the reported bug.
#
# What is NOT covered any more is a stale line that ends up UNDER a pane. On
# screen the pane covers it, so it is invisible - which is why it was only ever
# a proxy - but it was a proxy with margin.
#
# T228 re-measured that margin and put back the half a background desktop CAN
# express. The other half is not recoverable and, on the evidence, is not a
# defect to recover: a healthy product genuinely leaves those pixels in the
# parent's backing store (the parent never erases, and only ever repaints the
# band region), which is exactly why the capture showed 13 runs against a
# working build. Scoring them needs a composite the parent is not part of.
# So the two additions here are the parts that stand on their own:
#
#   * the band is solid at THREE points along its length, not one. The old
#     scan crossed the band once; a band painted only where the last drag
#     repainted it reads as solid at the midpoint.
#   * the panes tile the split across the other axis, so the gap is the ONLY
#     parent-visible strip there is. That is the invariant that makes an
#     under-pane stale line unreachable on screen, measured on the live layout
#     instead of assumed - `split_geometry`'s `axis()` tests assert the same
#     tiling in pure arithmetic, and this asserts the layout code that uses it.
#
# The pixel-perfect version wanted a COMPOSITED capture, and T275 did not supply
# one: route 0 (`capture-pane`) has one pane's renderer read back its own
# offscreen target, so it answers "what is this pane showing" exactly and can
# say nothing about the strip of PARENT between two panes.
#
# T778 SUPPLIES IT, and the wide scan is back (`Measure-CrossPaneRuns` below).
# `lib\WindowComposite.ps1` draws the parent capture and then each pane's own
# capture over its own rect - the placement comes from the capture response
# (`x`/`y`/`client_width`/`client_height`), so nothing here restates the split
# layout. In that image a stale line UNDER a pane is covered by that pane's
# glass exactly as it is on screen, and one in the parent-visible gap survives.
# Measured on box 2026-09-14, the same scanline after three drags: 12 runs on
# the raw parent capture (T228's number, against a HEALTHY build), 1 on the
# composite. Both halves of the old oracle are therefore expressible again -
# the geometry half stayed, and this is the pixel half.
#
# Green is used so no earlier run's red/blue can be mistaken for a band.
# ---------------------------------------------------------------------------
function Count-ColorRuns([string[]]$strip, [int]$tr, [int]$tg, [int]$tb) {
    $runs = 0; $inRun = $false
    foreach ($px in $strip) {
        if (Pixel-Matches $px $tr $tg $tb) {
            if (-not $inRun) { $runs++; $inRun = $true }
        } else { $inRun = $false }
    }
    return $runs
}
function Dump-Green([string[]]$strip, [string]$label) {
    $hits = @()
    for ($i = 0; $i -lt $strip.Count; $i++) { if (Pixel-Matches $strip[$i] 0 255 0) { $hits += $i } }
    Write-Host "  DEBUG ($label) divider-colored offsets: $($hits -join ',')"
}
function Max-RunLength([string[]]$strip, [int]$tr, [int]$tg, [int]$tb) {
    $best = 0; $cur = 0
    foreach ($px in $strip) {
        if (Pixel-Matches $px $tr $tg $tb) { $cur++; if ($cur -gt $best) { $best = $cur } }
        else { $cur = 0 }
    }
    return $best
}

# "one divider line down the middle of a clean gutter" at every point the gap
# was crossed, not only at the midpoint (T228; T2125 made the gutter wider
# than the line). Each crossing must hold ONE green run exactly `$band` wide,
# no more than a pixel off centre, and every other pixel of the gutter must be
# the terminal background (black here) - a stale line from an earlier ratio is
# a second run or a non-background pixel. Returns the per-crossing detail for
# the assertion label, and $false in $ok if ANY crossing is wrong.
function Measure-GapLine($gap, [int]$band) {
    $ok = $true; $detail = @()
    for ($i = 0; $i -lt $gap.Strips.Count; $i++) {
        $s = @($gap.Strips[$i])
        $r = Count-ColorRuns $s 0 255 0
        $w = Max-RunLength $s 0 255 0
        $first = -1
        for ($k = 0; $k -lt $s.Count; $k++) { if (Pixel-Matches $s[$k] 0 255 0) { $first = $k; break } }
        $after = $s.Count - $first - $w
        $other = 0
        foreach ($px in $s) { if (-not (Pixel-Matches $px 0 255 0) -and -not (Pixel-Matches $px 0 0 0 12)) { $other++ } }
        $centred = ($first -ge 1) -and ($after -ge 1) -and ([math]::Abs($first - $after) -le 1)
        if ($r -ne 1 -or $w -ne $band -or -not $centred -or $other -ne 0) { $ok = $false }
        $detail += "runs $r line $w/$band at $first of $($s.Count), stray $other"
    }
    return [pscustomobject]@{ Ok = $ok; Detail = ($detail -join '; ') }
}

# The panes span the SAME cross-axis extent, so the only parent-visible pixels
# inside their union are the gap itself (T228). Half of the retired cross-pane
# scan restated as geometry: a background desktop cannot say what a stale line
# UNDER a pane looks like, but it can say there is nowhere else for one to be
# visible. Together with `gap == bandPx` that IS split_geometry's tiling
# invariant, measured on the live layout rather than in pure arithmetic.
# THE CROSS-PANE SCAN, restored (T228 retired it, T778 made it expressible,
# T734 is the card for exactly this): a full scanline ACROSS both panes and the
# gap between them, on a COMPOSITED capture, must cross the divider color once.
# A stale line left under a pane is covered by that pane's glass in the
# composite exactly as the pane covers it on screen, so a second run is a line
# the user would actually see.
#
# Returns { Ok, Runs, Raw, Detail }; $null when no composite could be taken,
# which is a SKIP rather than a verdict - a missing capture must never read as
# "the product drew no divider" (the same rule Get-TestStrips follows).
# `Raw` is the same scan on the un-composited parent capture, carried for the
# assertion label: it is the number T228 measured, and printing it beside the
# scored one is what keeps the difference between them honest.
function Measure-CrossPaneRuns([IntPtr]$top, [string]$axis, $barRgb = $null) {
    $shot = Get-TestWindowComposite -Window $top -Exe $exe
    if ($null -eq $shot) { return $null }
    try {
        if ($shot.Panes.Count -ne 2) { return $null }
        if ($axis -eq 'down') {
            $pa = $shot.Panes | Sort-Object Top | Select-Object -First 1
            $pb = $shot.Panes | Sort-Object Top | Select-Object -Last 1
            $fixed = [int]($pa.Left + $pa.Width / 2)
            $lo = $pa.Top + 2; $hi = $pb.Top + $pb.Height - 2
            $horiz = $false
        } else {
            $pa = $shot.Panes | Sort-Object Left | Select-Object -First 1
            $pb = $shot.Panes | Sort-Object Left | Select-Object -Last 1
            $fixed = [int]($pa.Top + $pa.Height / 2)
            $lo = $pa.Left + 2; $hi = $pb.Left + $pb.Width - 2
            $horiz = $true
        }
        $strip = Read-ShotLine $shot $fixed $lo $hi $horiz
        $runs = Count-ColorRuns $strip 0 255 0
        $raw = $null; $rawColors = ''
        $rawShot = Get-TestChromePixels -Window $top -AllowUniform
        try {
            $rawLine = Read-ShotLine $rawShot $fixed $lo $hi $horiz
            $raw = Count-ColorRuns $rawLine 0 255 0
            # T2253: mid-drag the line is under the gutter's accent bar, so
            # what a drag frame leaves behind in the parent is a bar, not a
            # green line - count those too.
            if ($null -ne $barRgb) { $raw += Count-ColorRuns $rawLine $barRgb[0] $barRgb[1] $barRgb[2] }
            # What the raw line was made of, for a control that reads too few
            # runs (T4004): a line of one colour is a capture that saw nothing.
            $rawColors = (@($rawLine | Group-Object | Sort-Object Count -Descending | Select-Object -First 6 |
                ForEach-Object { "$($_.Name)x$($_.Count)" }) -join ' ')
        }
        finally { Close-TestWindowPixels $rawShot }
        return [pscustomobject]@{
            Ok = ($runs -eq 1); Runs = $runs; Raw = $raw; RawColors = $rawColors
            # T4004: on the composition chrome the "raw" read is the composed
            # chrome capture (the parent's GDI surface no longer holds the
            # desk), so name which surface the second count came from.
            Detail = "runs $runs across $lo..$hi; the same scan on the $(if (Test-TestCompChromeOptedOut) { 'un-composited parent surface' } else { 'composed chrome capture' }): $raw"
        }
    } finally { Close-TestWindowComposite $shot }
}

# One line of "r,g,b" out of an already-taken shot, in SCREEN coordinates. The
# strip helpers above take their own capture; this reads one the caller owns,
# which is what a composite is.
function Read-ShotLine($shot, [int]$fixed, [int]$a, [int]$b, [bool]$horizontal) {
    $out = New-Object System.Collections.Generic.List[string]
    for ($i = $a; $i -le $b; $i++) {
        $c = if ($horizontal) { Get-TestPixel -Shot $shot -X $i -Y $fixed }
             else { Get-TestPixel -Shot $shot -X $fixed -Y $i }
        if ($null -eq $c) { $out.Add('-1,-1,-1') } else { $out.Add("$($c.R),$($c.G),$($c.B)") }
    }
    return $out.ToArray()
}

function Test-PanesTile($gap, [string]$axis) {
    if ($axis -eq 'down') {
        return ($gap.A.Left -eq $gap.B.Left) -and ($gap.A.Right -eq $gap.B.Right)
    }
    return ($gap.A.Top -eq $gap.B.Top) -and ($gap.A.Bottom -eq $gap.B.Bottom)
}

# (Get-GapStrip moved up to the helper block: the T233 section in run 2 uses
# it too, and PowerShell resolves functions at call time in file order.)

# One GUI per axis: a single split each, so a run count of 1 is unambiguous.
#
# -KeepVacated launches with GHOZTTY_KEEP_VACATED_GUTTERS, the measurement knob
# that puts the pre-T2418 paint model back: the window no longer clears the
# gutters a drag left, so the old lines stay in its surface under the panes.
function Start-T155Gui([string]$direction, [switch]$KeepVacated) {
    Kill-RepoInstances
    # The debug log names the drag bar's colour (T2253), which the raw
    # control in Measure-CrossPaneRuns counts beside the green lines.
    Remove-Item $errlog -ErrorAction SilentlyContinue
    if ($KeepVacated) { $env:GHOZTTY_KEEP_VACATED_GUTTERS = '1' }
    try { $a = Start-OnTestDesktop -Exe $exe -Arguments ($common + @('--split-divider-color=00ff00')) -StdErr $errlog }
    finally { Remove-Item Env:\GHOZTTY_KEEP_VACATED_GUTTERS -ErrorAction SilentlyContinue }
    Start-Sleep -Seconds 3
    if ($a.Process -and $a.Process.HasExited) { return $null }
    $t = Wait-TestWindow -ProcessId $a.Pid -Class 'GhozttyWindow'
    if ($t -eq [IntPtr]::Zero) { Stop-Process -Id $a.Pid -Force -ErrorAction SilentlyContinue; return $null }
    & $exe +split --direction=$direction | Out-Null
    Start-Sleep -Milliseconds 900
    [pscustomobject]@{ App = $a; Top = $t }
}

foreach ($axis in @('down', 'right')) {
    $g = Start-T155Gui $axis
    if ($null -eq $g) { Write-Host "SKIP T155/$axis : GUI did not come up"; $script:skipped++; continue }
    $launched += $script:GhozttyTestDesktopPids
    $top = $g.Top
    $bandPx = Get-ExpectedBandPx (Get-TestWindowDpi -Window $top)
    $gutterPx = Get-ExpectedGutterPx (Get-TestWindowDpi -Window $top)
    $panes = @(Get-Panes $top)
    if ($panes.Count -ne 2) {
        Assert $false "T155/$axis setup: 2 visible panes (got $($panes.Count))"
        Stop-Process -Id $g.App.Pid -Force -ErrorAction SilentlyContinue
        continue
    }

    # Three drags, each landing somewhere new. Every one of them used to
    # leave its old line behind.
    #
    # In two steps each (T2253): a dragged gutter now shows its accent bar
    # over the line, so a drag frame leaves a BAR behind in the parent, and
    # the bar's glow repaints ~9 DIP either side of the gutter every frame -
    # the default 8-step drag (7.5 px a step) blurred each stale bar into the
    # next one's glow. Steps of 20+ px leave whole bars for T734's
    # un-composited control (below) to count, and change nothing the
    # composited claims score.
    foreach ($delta in 60, -40, 70) {
        $panes = @(Get-Panes $top)
        if ($axis -eq 'down') {
            $pa = $panes | Sort-Object Top | Select-Object -First 1
            $pb = $panes | Sort-Object Top | Select-Object -Last 1
            $lineY = [int](($pa.Bottom + $pb.Top) / 2)
            $x = [int](($pa.Left + $pa.Right) / 2)
            Invoke-DividerDrag -Top $top -X0 $x -Y0 $lineY -X1 $x -Y1 ($lineY + $delta) -Steps 2
        } else {
            $pa = $panes | Sort-Object Left | Select-Object -First 1
            $pb = $panes | Sort-Object Left | Select-Object -Last 1
            $lineX = [int](($pa.Right + $pb.Left) / 2)
            $y = [int](($pa.Top + $pa.Bottom) / 2)
            Invoke-DividerDrag -Top $top -X0 $lineX -Y0 $y -X1 ($lineX + $delta) -Y1 $y -Steps 2
        }
        Start-Sleep -Milliseconds 300
    }

    Start-Sleep -Milliseconds 400
    $gap = Get-GapStrip $top $axis
    if ($null -eq $gap -or $null -eq $gap.Strip) {
        Write-Host "SKIP T155/$axis (after drags): empty capture - pixel probe would be meaningless"; $script:skipped++
        Stop-Process -Id $g.App.Pid -Force -ErrorAction SilentlyContinue
        continue
    }
    Assert ($gap.Gap -eq $gutterPx) `
        "T155/$axis : the visible gap IS the 6 DIP gutter after 3 drags (${gutterPx}px expected, got $($gap.Gap)px)"
    $runs = Count-ColorRuns $gap.Strip 0 255 0
    $width = Max-RunLength $gap.Strip 0 255 0
    Assert ($runs -eq 1 -and $width -eq $bandPx) `
        "T155/$axis : the gap holds ONE divider line after 3 drags (runs $runs, line ${width}/${bandPx}px)"
    if ($runs -ne 1 -or $width -ne $bandPx) { Dump-Green $gap.Strip 'drags' }

    # T228: the same claim at 20% and 80% of the band's LENGTH, not only at its
    # midpoint. A line painted just where the last drag repainted it, or one
    # that stops short at a nested split, reads as right at the middle; and
    # (T2125) the rest of the gutter is clean background, not an old line.
    $solid = Measure-GapLine $gap $bandPx
    Assert $solid.Ok "T155/$axis : one centred line in a clean gutter ALONG its length after 3 drags ($($solid.Detail))"

    # T734: the wide scan, back on a composited capture (T778). This is the
    # half a background desktop could not express between 2026-07-31 and now -
    # a stale line UNDER a pane, scored where the pane covers it exactly as it
    # does on screen.
    $wide = Measure-CrossPaneRuns $top $axis (Get-BarRgb 'drag')
    if ($null -eq $wide) {
        Write-Host "SKIP T734/$axis (after drags): no composite ($(Get-LastCompositeError))"; $script:skipped++
    } else {
        Assert $wide.Ok `
            "T734/$axis : ONE divider band on a scanline across BOTH panes after 3 drags ($($wide.Detail))"
        # And since T2418 the parent itself keeps none: each layout pass fills
        # the gutters the last one painted, so the identical scan on the
        # UN-composited parent capture counts one too. A line left there is
        # what showed through a pane whose frame lagged its new size - the
        # user's "copies of the sizer" - so it is a claim, not a curiosity.
        # The counter's positive control is the -KeepVacated launch below.
        Assert ($wide.Raw -eq 1) `
            "T734/$axis : the window's own surface keeps no stale lines under the panes either ($($wide.Raw) runs on the chrome capture; T2418)"
    }
    Assert (Test-PanesTile $gap $axis) `
        ("T155/$axis : the panes tile the split across the other axis, so the gap is the only " +
         "parent-visible strip (A $($gap.A.Left),$($gap.A.Top),$($gap.A.Right),$($gap.A.Bottom) " +
         "B $($gap.B.Left),$($gap.B.Top),$($gap.B.Right),$($gap.B.Bottom))")

    # THE case that actually reproduces the user's report. Drags alone do
    # NOT: a big ratio change moves the line clear of the old gap, so the
    # growing pane covers the stale pixels and the count stays at 1 even on
    # a broken build (measured 2026-07-29 - the first version of this
    # oracle passed pre-fix, which is why this sub-case exists). Repeated
    # SMALL window resizes are the trigger: each drifts the split position
    # by ~2px, less than the old 5 DIP gap, so the previous line survived
    # inside it. Pre-fix this reports 2 runs; post-fix, 1.
    foreach ($i in 1..3) {
        if ($axis -eq 'down') { [void](Set-TestWindowSize -Window $top -Width 0 -Height -4 -Grow) }
        else { [void](Set-TestWindowSize -Window $top -Width -4 -Height 0 -Grow) }
        Start-Sleep -Milliseconds 300
    }
    Start-Sleep -Milliseconds 400
    $gap = Get-GapStrip $top $axis
    if ($null -eq $gap -or $null -eq $gap.Strip) {
        Write-Host "SKIP T155/$axis (after resizes): empty capture"; $script:skipped++
        Stop-Process -Id $g.App.Pid -Force -ErrorAction SilentlyContinue
        continue
    }
    Assert ($gap.Gap -eq $gutterPx) `
        "T155/$axis : the gap is STILL the gutter after 3 small window resizes (${gutterPx}px expected, got $($gap.Gap)px)"
    $runs2 = Count-ColorRuns $gap.Strip 0 255 0
    $width2 = Max-RunLength $gap.Strip 0 255 0
    Assert ($runs2 -eq 1 -and $width2 -eq $bandPx) `
        "T155/$axis : the gap STILL holds one line after resizes (runs $runs2, line ${width2}/${bandPx}px)"
    if ($runs2 -ne 1 -or $width2 -ne $bandPx) { Dump-Green $gap.Strip 'resizes' }
    $solid2 = Measure-GapLine $gap $bandPx
    Assert $solid2.Ok `
        "T155/$axis : STILL one centred line in a clean gutter along its length after resizes ($($solid2.Detail))"

    # The resize case is the one that actually reproduced the user's report -
    # each resize drifts the split by ~2px, so the previous line survives
    # INSIDE the old gap - which makes it the case the wide scan was worth
    # recovering for (T734).
    $wide2 = Measure-CrossPaneRuns $top $axis
    if ($null -eq $wide2) {
        Write-Host "SKIP T734/$axis (after resizes): no composite ($(Get-LastCompositeError))"; $script:skipped++
    } else {
        Assert $wide2.Ok `
            "T734/$axis : STILL one band across BOTH panes after 3 small window resizes ($($wide2.Detail))"
    }

    Assert (-not ($g.App.Process -and $g.App.Process.HasExited)) "T155/$axis : no crash"
    Stop-Process -Id $g.App.Pid -Force -ErrorAction SilentlyContinue
}

# POSITIVE CONTROL for the T734 counter (T2418). The scan has to be seen
# counting MORE than one somewhere, or a counter wedged at 1 - or a composite
# that is somehow only the divider - would score every claim above green
# forever. Until T2418 the parent's own surface was that control: it never
# erased, so the same three drags left 11-13 lines in it. It erases now, so
# the knob puts the old paint model back for one launch, and the scan on its
# un-composited capture must find the lines again - which also shows the
# T2418 fill is what took them away.
#
# On the GDI chrome (T4004). The knob is a paint-model switch for the window's
# GDI surface: it leaves the old lines in the parent's backing store. On the
# composition chrome (the default since T3954) the desk is a composition
# visual, so the only capture that sees the chrome is the composed one - and
# that one shows the panes covering the stale lines, exactly as the screen
# does, so the control could never fire (it read 1 run). The control's
# question is "can this counter count more than one?", and only the surface
# the knob acts on can answer it, so this one launch - and its measurement,
# which follows the same variable through Get-TestChromePixels - opts the
# chrome out. The scored claims above stay on the default chrome.
$priorCompChrome = $env:GHOZTTY_COMP_CHROME
$env:GHOZTTY_COMP_CHROME = '0'
try {
$g = Start-T155Gui 'right' -KeepVacated
if ($null -eq $g) {
    Write-Host "SKIP T734 control: GUI did not come up"; $script:skipped++
} else {
    $launched += $script:GhozttyTestDesktopPids
    if (@(Get-Panes $g.Top).Count -ne 2) {
        Assert $false "T734 control setup: 2 visible panes"
    } else {
        # The same three rightward drags as the loop above.
        foreach ($delta in 60, -40, 70) {
            $panes = @(Get-Panes $g.Top)
            $pa = $panes | Sort-Object Left | Select-Object -First 1
            $pb = $panes | Sort-Object Left | Select-Object -Last 1
            $lineX = [int](($pa.Right + $pb.Left) / 2)
            $y = [int](($pa.Top + $pa.Bottom) / 2)
            Invoke-DividerDrag -Top $g.Top -X0 $lineX -Y0 $y -X1 ($lineX + $delta) -Y1 $y -Steps 2
            Start-Sleep -Milliseconds 300
        }
        Start-Sleep -Milliseconds 400
        $ctl = Measure-CrossPaneRuns $g.Top 'right' (Get-BarRgb 'drag')
        if ($null -eq $ctl) {
            Write-Host "SKIP T734 control: no composite ($(Get-LastCompositeError))"; $script:skipped++
        } else {
            Assert ($ctl.Raw -gt 1) `
                "T734 control: with GHOZTTY_KEEP_VACATED_GUTTERS (GDI chrome) the same scan un-composited counts the stale lines ($($ctl.Raw) runs) - the counter can say more than one"
            if ($ctl.Raw -le 1) { Write-Host "  DEBUG T734 control raw line colours: $($ctl.RawColors)" }
        }
    }
    Stop-Process -Id $g.App.Pid -Force -ErrorAction SilentlyContinue
}
} finally {
    if ($null -eq $priorCompChrome) { Remove-Item Env:\GHOZTTY_COMP_CHROME -ErrorAction SilentlyContinue }
    else { $env:GHOZTTY_COMP_CHROME = $priorCompChrome }
}

# ---------------------------------------------------------------------------
# T495: in a 3-COLUMN layout the SECOND divider tracks the pointer 1:1.
#
# The bug: startDividerDrag captured surfaceRect() as the drag's reference
# frame, which is correct only for the ROOT split. The second divider's ratio
# belongs to the nested right-hand split, so the first motion tick mapped the
# pointer against the full width (~0.667 as the nested ratio), teleporting the
# divider from 2/3*W to ~0.778*W (~200px on the user's window), and every
# later move kept that offset - the divider sat well right of the pointer for
# the whole drag. Fixed by capturing the dragged NODE's own region
# (Window.splitRegionRect) and mapping via split_geometry.dragRatio.
#
# Oracle: pane rects, not pixels - the divider position IS the boundary
# between the panes on either side of it, and a teleport moves that boundary
# ~10% of the window width instead of the distance the pointer traveled.
# ---------------------------------------------------------------------------
Kill-RepoInstances
# T1129 binds the divider actions onto plain ctrl+shift+alt chords for this
# run, so (a)-(c) below test what `resize_split` DOES independently of which
# chord reaches it. The SHIPPING chords are super-modified - super+ctrl+shift+
# arrow moves a divider, super+ctrl+[ / ] walks focus - and section T1149 at
# the end presses exactly those. (T1149 was filed believing a faked VK_LWIN
# never resolves off the input desktop; the 2026-08-23 probe had pressed
# win+ctrl+arrow and win+alt+arrow, neither of which is bound on Windows. With
# the real defaults the harness carries `super` fine.)
$kb = @('--keybind=ctrl+shift+alt+right=resize_split:right,10',
    '--keybind=ctrl+shift+alt+left=resize_split:left,10',
    '--keybind=ctrl+shift+alt+up=goto_split:left')
$a495 = Start-OnTestDesktop -Exe $exe -Arguments ($common + $kb)
Start-Sleep -Seconds 3
if ($a495.Process -and $a495.Process.HasExited) {
    Write-Host 'SKIP T495: GUI did not come up'; $script:skipped++
} else {
    $launched += $script:GhozttyTestDesktopPids
    $t495 = Wait-TestWindow -ProcessId $a495.Pid -Class 'GhozttyWindow'
    if ($t495 -eq [IntPtr]::Zero) {
        Write-Host 'SKIP T495: top window not found'; $script:skipped++
        Stop-Process -Id $a495.Pid -Force -ErrorAction SilentlyContinue
    } else {
        # Two right-splits: +split splits the FOCUSED pane, and each split
        # focuses its new (right) pane, so this builds exactly the T495 tree:
        # split[p1, split[p2, p3]] - three side-by-side columns.
        #
        # Wide on purpose (T1842): T533 drags the first divider +120px toward
        # a second divider that holds still, and at the default width - less
        # the pane sidebar's 68 DIP column since T1828 - the middle pane hit
        # its minimum width 22px short of the target, which read as the drag
        # not tracking.
        # Sized in DIP since T2108: a pane now stops at 300 DIP, and 1500 px is
        # only 1200 DIP at 125% - the drags below pushed the middle pane into
        # that minimum, which moves its neighbour on purpose. The middle pane
        # is a quarter of the row (split[p1, split[p2, p3]]) and the drags take
        # ~130 DIP from it, so 1900 DIP keeps it near 320 DIP at the far end.
        $s495 = [double](Get-TestWindowDpi -Window $t495) / 96.0
        if ($s495 -le 0) { $s495 = 1.0 }
        [void](Set-TestWindowSize -Window $t495 -Width ([int][Math]::Round(1900 * $s495, [MidpointRounding]::AwayFromZero)) -Height ([int][Math]::Round(700 * $s495, [MidpointRounding]::AwayFromZero)))
        Start-Sleep -Milliseconds 600
        & $exe +split --direction=right | Out-Null
        Start-Sleep -Milliseconds 800
        & $exe +split --direction=right | Out-Null
        Start-Sleep -Milliseconds 800
        $panes495 = @(Get-Panes $t495)
        Assert ($panes495.Count -eq 3) "T495 setup: 3 visible panes (got $($panes495.Count))"
        if ($panes495.Count -eq 3) {
            function Get-SecondDividerX([IntPtr]$top) {
                $p = @(Get-Panes $top | Sort-Object Left)
                if ($p.Count -ne 3) { return $null }
                [pscustomobject]@{
                    X = [int](($p[1].Right + $p[2].Left) / 2)
                    Y = [int](($p[1].Top + $p[1].Bottom) / 2)
                    FirstX = [int](($p[0].Right + $p[1].Left) / 2)
                }
            }

            $d0 = Get-SecondDividerX $t495
            # A grabbed divider that has NOT moved must stay exactly where it
            # was: pre-fix, the very first motion tick teleported it ~10% of
            # the window width rightward even with the pointer motionless.
            Invoke-DividerDrag -Top $t495 -X0 $d0.X -Y0 $d0.Y -X1 $d0.X -Y1 $d0.Y -Steps 3
            $d1 = Get-SecondDividerX $t495
            Assert ($null -ne $d1 -and [math]::Abs($d1.X - $d0.X) -le 6) `
                "T495: a grabbed-but-unmoved second divider stays put ($($d0.X) -> $($d1.X))"

            # Drag +100px right: the divider must land where the pointer was
            # released, not 100px right of a teleported position.
            $target = $d1.X + 100
            Invoke-DividerDrag -Top $t495 -X0 $d1.X -Y0 $d1.Y -X1 $target -Y1 $d1.Y
            $d2 = Get-SecondDividerX $t495
            Assert ($null -ne $d2 -and [math]::Abs($d2.X - $target) -le 20) `
                "T495: second divider tracks a +100px drag (wanted ~$target, got $($d2.X))"

            # And back left, so the tracking is not a one-direction fluke.
            $target2 = $d2.X - 80
            Invoke-DividerDrag -Top $t495 -X0 $d2.X -Y0 $d2.Y -X1 $target2 -Y1 $d2.Y
            $d3 = Get-SecondDividerX $t495
            Assert ($null -ne $d3 -and [math]::Abs($d3.X - $target2) -le 20) `
                "T495: second divider tracks a -80px drag (wanted ~$target2, got $($d3.X))"

            # Root-divider regression: the FIRST divider still tracks too.
            $f0 = (Get-SecondDividerX $t495).FirstX
            $ftarget = $f0 + 60
            Invoke-DividerDrag -Top $t495 -X0 $f0 -Y0 $d0.Y -X1 $ftarget -Y1 $d0.Y
            $f1 = (Get-SecondDividerX $t495).FirstX
            Assert ([math]::Abs($f1 - $ftarget) -le 20) `
                "T495: first (root) divider still tracks (+60px: wanted ~$ftarget, got $f1)"

            # ---------------------------------------------------------------
            # T533: dragging the FIRST divider moves ONLY the first divider.
            #
            # The user's report, 2026-08-06, right after confirming T495:
            # "resizing the 1st sizer moves the 2nd sizer. I expect ... only
            # the 2 panels being sized are [affected]." The root ratio is the
            # boundary between p1 and the whole right SUBTREE, so leaving the
            # nested ratio alone slides divider 2 by half of whatever divider 1
            # travels. It now holds its absolute x, and p3 keeps its width.
            #
            # Oracle: pane rects again. The drag is deliberately large (+120px)
            # so the uncompensated answer (~60px of slide) is nowhere near the
            # few pixels of f16/DPI rounding this allows.
            # ---------------------------------------------------------------
            $b0 = Get-SecondDividerX $t495
            $p3w0 = (@(Get-Panes $t495 | Sort-Object Left)[2]).Right - (@(Get-Panes $t495 | Sort-Object Left)[2]).Left
            $btarget = $b0.FirstX + 120
            Invoke-DividerDrag -Top $t495 -X0 $b0.FirstX -Y0 $b0.Y -X1 $btarget -Y1 $b0.Y
            $b1 = Get-SecondDividerX $t495
            $p3w1 = (@(Get-Panes $t495 | Sort-Object Left)[2]).Right - (@(Get-Panes $t495 | Sort-Object Left)[2]).Left
            # Control first: if the first divider did not actually move, the
            # assertions below would pass on a build that does nothing at all.
            Assert ([math]::Abs($b1.FirstX - $btarget) -le 20) `
                "T533 control: first divider tracked the +120px drag (wanted ~$btarget, got $($b1.FirstX))"
            Assert ([math]::Abs($b1.X - $b0.X) -le 6) `
                "T533: second divider held its position while the first was dragged ($($b0.X) -> $($b1.X))"
            Assert ([math]::Abs($p3w1 - $p3w0) -le 6) `
                "T533: the far pane kept its width ($p3w0 -> $p3w1)"

            # And back the other way, so the hold is not a one-direction fluke
            # — and so the reversibility the pure module asserts is measured on
            # the real thing too.
            $btarget2 = $b1.FirstX - 120
            Invoke-DividerDrag -Top $t495 -X0 $b1.FirstX -Y0 $b0.Y -X1 $btarget2 -Y1 $b0.Y
            $b2 = Get-SecondDividerX $t495
            Assert ([math]::Abs($b2.FirstX - $btarget2) -le 20) `
                "T533 control: first divider tracked the -120px drag (wanted ~$btarget2, got $($b2.FirstX))"
            Assert ([math]::Abs($b2.X - $b0.X) -le 6) `
                "T533: second divider still held after dragging back ($($b0.X) -> $($b2.X))"

            # ---------------------------------------------------------------
            # T1129: the KEYBOARD is the same gesture as the drag.
            #
            # `resize_split` (Move Divider / super+ctrl+shift+arrow) used to go through
            # SplitTree.resize, which applies a ratio DELTA to the nearest
            # matching split - so it carried both defects the mouse path had
            # already had fixed: a nested divider teleported (T495's shape,
            # because the delta is measured against the whole grid while the
            # ratio is relative to the node's own region) and moving divider 1
            # slid divider 2 along with it (T533's shape). Same solver now.
            #
            # Oracle: pane rects again, and each half leads with a control so
            # a build that ignores the key cannot pass by doing nothing.
            # ---------------------------------------------------------------
            $panesK = @(Get-Panes $t495 | Sort-Object Left | ForEach-Object { [IntPtr]$_.Hwnd })
            $step = 10   # commands.DIVIDER_STEP, in pixels

            # (a) The nested divider, from the pane that owns it (focus is on
            # the rightmost pane: +split focuses what it creates). One press
            # must move it ONE step right - the teleport went ~170px LEFT.
            $k0 = Get-SecondDividerX $t495
            [void](Send-TestKeys -Window $t495 -Target $panesK[2] -Modifiers ctrl, shift, alt -Key right)
            Start-Sleep -Milliseconds 250
            $k1 = Get-SecondDividerX $t495
            Assert ($null -ne $k1 -and ($k1.X - $k0.X) -gt 0) `
                "T1129 control: a resize_split:right press moved the nested divider at all ($($k0.X) -> $($k1.X))"
            Assert ($null -ne $k1 -and [math]::Abs(($k1.X - $k0.X) - $step) -le 6) `
                "T1129: one keyboard step moves the nested divider one step, not a leap (wanted ~$step, got $($k1.X - $k0.X))"

            # (b) Walk focus to the leftmost pane (goto_split:left twice) and
            # move divider 1 ten steps: divider 2 must hold its absolute x and
            # the far pane must keep its width, exactly as under a mouse drag.
            [void](Send-TestKeys -Window $t495 -Target $panesK[2] -Modifiers ctrl, shift, alt -Key up)
            Start-Sleep -Milliseconds 200
            [void](Send-TestKeys -Window $t495 -Target $panesK[1] -Modifiers ctrl, shift, alt -Key up)
            Start-Sleep -Milliseconds 200

            $m0 = Get-SecondDividerX $t495
            $far0 = (@(Get-Panes $t495 | Sort-Object Left)[2])
            $farW0 = $far0.Right - $far0.Left
            for ($i = 0; $i -lt 10; $i++) {
                [void](Send-TestKeys -Window $t495 -Target $panesK[0] -Modifiers ctrl, shift, alt -Key right)
            }
            Start-Sleep -Milliseconds 300
            $m1 = Get-SecondDividerX $t495
            $far1 = (@(Get-Panes $t495 | Sort-Object Left)[2])
            $farW1 = $far1.Right - $far1.Left
            $want = $m0.FirstX + (10 * $step)
            Assert ($null -ne $m1 -and [math]::Abs($m1.FirstX - $want) -le 20) `
                "T1129 control: ten keyboard steps moved the first divider ~$(10 * $step)px (wanted ~$want, got $($m1.FirstX))"
            Assert ($null -ne $m1 -and [math]::Abs($m1.X - $m0.X) -le 6) `
                "T1129: the second divider held while the first was moved by keyboard ($($m0.X) -> $($m1.X))"
            Assert ([math]::Abs($farW1 - $farW0) -le 6) `
                "T1129: the far pane kept its width under a keyboard move ($farW0 -> $farW1)"

            # (c) And the run is reversible: ten steps back lands where it
            # began. Each press replays the whole run against the layout as it
            # was when the run started, so this is the property that fails if
            # the gesture silently restarts (an f16 ratio re-derived per press
            # drifts tens of pixels over a held key).
            for ($i = 0; $i -lt 10; $i++) {
                [void](Send-TestKeys -Window $t495 -Target $panesK[0] -Modifiers ctrl, shift, alt -Key left)
            }
            Start-Sleep -Milliseconds 300
            $m2 = Get-SecondDividerX $t495
            Assert ($null -ne $m2 -and [math]::Abs($m2.FirstX - $m0.FirstX) -le 6) `
                "T1129: ten steps out and ten back returns the first divider to its pixel ($($m0.FirstX) -> $($m2.FirstX))"
            Assert ($null -ne $m2 -and [math]::Abs($m2.X - $m0.X) -le 6) `
                "T1129: and the second divider is still where it started ($($m0.X) -> $($m2.X))"

            # ---------------------------------------------------------------
            # T1149: the SHIPPING Windows-key chords, not a rebinding of them.
            #
            # (a)-(c) drive the actions through ctrl+shift+alt stand-ins. This
            # presses the defaults `+list-keybinds --default` prints on Windows
            # - super+ctrl+shift+arrow for resize_split and super+ctrl+[ / ]
            # for goto_split previous/next - so a regression in how `super`
            # reaches the binding lookup (or in the defaults themselves) fails
            # here. The --keybind lines above ADD to the defaults, they do not
            # clear them.
            # ---------------------------------------------------------------
            $w0 = Get-SecondDividerX $t495
            [void](Send-TestKeys -Window $t495 -Target $panesK[0] -Modifiers ctrl, shift, win -Key right)
            Start-Sleep -Milliseconds 250
            $w1 = Get-SecondDividerX $t495
            Assert ($null -ne $w1 -and [math]::Abs(($w1.FirstX - $w0.FirstX) - $step) -le 6) `
                "T1149: the default super+ctrl+shift+right moves the first divider one step (wanted ~$step, got $($w1.FirstX - $w0.FirstX))"
            [void](Send-TestKeys -Window $t495 -Target $panesK[0] -Modifiers ctrl, shift, win -Key left)
            Start-Sleep -Milliseconds 250
            $w2 = Get-SecondDividerX $t495
            Assert ($null -ne $w2 -and [math]::Abs($w2.FirstX - $w0.FirstX) -le 6) `
                "T1149: and super+ctrl+shift+left moves it back ($($w0.FirstX) -> $($w2.FirstX))"

            # goto_split:next from the leftmost pane lands focus on the middle
            # one. Control first: the harness itself focuses the target pane
            # before posting, so a press that does nothing reads back pane 0.
            [void](Send-TestKeys -Window $t495 -Target $panesK[0] -Modifiers ctrl, win -Key rbracket)
            $fNext = [IntPtr]::Zero
            for ($i = 0; $i -lt 20; $i++) {
                $fNext = Get-TestFocusedWindow -Window $t495
                if ($fNext -eq $panesK[1]) { break }
                Start-Sleep -Milliseconds 100
            }
            Assert ($fNext -eq $panesK[1]) `
                "T1149: the default super+ctrl+] moves focus to the next pane (focused=$fNext, want=$($panesK[1]))"
            [void](Send-TestKeys -Window $t495 -Target $panesK[1] -Modifiers ctrl, win -Key lbracket)
            $fPrev = [IntPtr]::Zero
            for ($i = 0; $i -lt 20; $i++) {
                $fPrev = Get-TestFocusedWindow -Window $t495
                if ($fPrev -eq $panesK[0]) { break }
                Start-Sleep -Milliseconds 100
            }
            Assert ($fPrev -eq $panesK[0]) `
                "T1149: the default super+ctrl+[ moves focus back to the previous pane (focused=$fPrev, want=$($panesK[0]))"

            # ---------------------------------------------------------------
            # T2285 (Mac 6362115c8): double-clicking a divider evens out every
            # pane in its direction. It used to set only the clicked split to
            # 0.5, and this row is split[p1, split[p2, p3]], so a double-click
            # on the second divider left p1 at half the row (50/25/25).
            #
            # Control first: the row is made visibly uneven by a drag, so a
            # double-click that does nothing cannot pass as "already even".
            # ---------------------------------------------------------------
            function Get-PaneWidths([IntPtr]$top) {
                @(Get-Panes $top | Sort-Object Left | ForEach-Object { $_.Right - $_.Left })
            }
            $e0 = Get-SecondDividerX $t495
            Invoke-DividerDrag -Top $t495 -X0 $e0.X -Y0 $e0.Y -X1 ($e0.X + 150) -Y1 $e0.Y
            $ew0 = @(Get-PaneWidths $t495)
            $espread0 = ($ew0 | Measure-Object -Maximum -Minimum)
            Assert ($ew0.Count -eq 3 -and ($espread0.Maximum - $espread0.Minimum) -gt 100) `
                "T2285 control: the row is uneven before the double-click (widths $($ew0 -join '/'))"
            $e1 = Get-SecondDividerX $t495
            [void](Send-TestMouse -Window $t495 -Target $t495 -X $e1.X -Y $e1.Y -Action doubleclick)
            Start-Sleep -Milliseconds 400
            $ew1 = @(Get-PaneWidths $t495)
            $espread1 = ($ew1 | Measure-Object -Maximum -Minimum)
            Assert ($ew1.Count -eq 3 -and ($espread1.Maximum - $espread1.Minimum) -le 8) `
                "T2285: double-clicking the second divider gives all three panes the same width (widths $($ew0 -join '/') -> $($ew1 -join '/'))"

            # The first divider is the same gesture: uneven it again, then
            # double-click it.
            $e2 = Get-SecondDividerX $t495
            Invoke-DividerDrag -Top $t495 -X0 $e2.FirstX -Y0 $e2.Y -X1 ($e2.FirstX - 120) -Y1 $e2.Y
            $ew2 = @(Get-PaneWidths $t495)
            $espread2 = ($ew2 | Measure-Object -Maximum -Minimum)
            Assert ($ew2.Count -eq 3 -and ($espread2.Maximum - $espread2.Minimum) -gt 80) `
                "T2285 control: the first-divider drag made the row uneven again (widths $($ew2 -join '/'))"
            $e3 = Get-SecondDividerX $t495
            [void](Send-TestMouse -Window $t495 -Target $t495 -X $e3.FirstX -Y $e3.Y -Action doubleclick)
            Start-Sleep -Milliseconds 400
            $ew3 = @(Get-PaneWidths $t495)
            $espread3 = ($ew3 | Measure-Object -Maximum -Minimum)
            Assert ($ew3.Count -eq 3 -and ($espread3.Maximum - $espread3.Minimum) -le 8) `
                "T2285: double-clicking the first divider evens the row too (widths $($ew2 -join '/') -> $($ew3 -join '/'))"

            Assert (-not ($a495.Process -and $a495.Process.HasExited)) 'T495: no crash'
        }
        Stop-Process -Id $a495.Pid -Force -ErrorAction SilentlyContinue
    }
}

} catch {
    # T1511: the leak checks below are part of this run too, so this try cannot
    # END in `Complete-TestBody`. It SCORES its own throw instead - the other
    # half of the same rule: an unwind here can no longer reach a green verdict.
    $script:fail++
    Write-Host "FAIL  the run terminated: $($_.Exception.Message)" -ForegroundColor Red
    Write-Host "      at $($_.InvocationInfo.ScriptLineNumber): $($_.InvocationInfo.Line.Trim())"
} finally {
    Remove-TestDesktop
    Kill-RepoInstances
    Remove-Item $conf -ErrorAction SilentlyContinue
}

$fgSeen = @(Stop-TestForegroundWatch)
Write-Host "foreground pids seen on the interactive desktop: $($fgSeen -join ' ')"
if (-not $Interactive -and $env:GHOZTTY_TEST_INTERACTIVE -ne '1') {
    $launched = @($launched | Select-Object -Unique)
    Assert ($fgSeen.Count -gt 0) 'the foreground watcher actually sampled (negative control)'
    $leaked = @($launched | Where-Object { $fgSeen -contains $_ })
    Assert ($leaked.Count -eq 0) 'no test-desktop app ever became foreground on the interactive desktop'
}

# A green run stamps the covered files (T783/T581) so guard-due can answer "has
# this harness been run against the code as it now stands?" - the divider's
# color arithmetic lives in split_geometry.zig and this is the only thing that
# photographs it. Red leaves the stamp alone: red stays due.
Complete-TestBody  # T1039: before the stamp, which is a child process reading this run's state
if ($script:fail -eq 0 -and -not $NegativeControl) {
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $repo 'scripts\guard-due.ps1') `
        update -Guard split-divider -Repo $repo 2>&1 | ForEach-Object { "  $_" }
}

Write-Host ''
Write-TestVerdict -Pass $script:pass -Fail $script:fail -Skipped $script:skipped -Label 'SPLIT DIVIDER ACCEPTANCE'
