# @parallel-unsafe - its synchronous strip capture failed beside three other
# workers and passed alone (due sweep 2026-11-30, T3968's turn).
# T2109 acceptance: a pane tucked into a stack shows as a titled strip, the
# strip is named by the pane's banner title (live on +set-banner), and a click
# on the strip brings that pane on show and focuses it.
#
# THE CLAIM. T2108 made a row that cannot fit at 300 DIP a pane show a run and
# TUCK the rest - hidden, with nothing painted where they were. The window now
# paints each tucked pane's strip (`Window.paintStackStrips`, Mac
# `PaneStackTabView`): the pane's own background darkened (Mac's 35% toward
# black at 82% on a dark theme, `pane_stack_strip.stripRgb`) down the card's
# leading edge, with the pane's name along it - the banner's title first
# (`pane_sidebar.paneLabel`, T2085).
#
# Layout: P | (s1 | (s2 | s3)) at 760 DIP wide, the T2108 shape: two on show,
# two tucked.
#
# Claims:
#   C0) T3981: the default run is on the composition chrome (the window logs
#       its host ready), so D1-D9 read the desk visual T3954 made the default;
#       -GdiChrome is the opt-out leg and must build no host
#   D1) every tucked pane's leading edge is painted in the strip colour the
#       default background (#282c34) gives, a band at least 8 DIP wide; its
#       leading corners are the card's rounded curve in the elevated style and
#       square in the flat one, its trailing corner square in both (T2121)
#       T2160: with -Glass (glass panes on, the elevated style) the strip is
#       laid over the tucked card's glass sheet, so the desk tints it: each
#       strip reads the colour the desk beside it predicts, and the opaque
#       colour would not be. T2505: that colour is the card's glass alone -
#       no dark fill over it - so a blade is the same material as the pane.
#       T2519: likewise the elevated leg without glass reads the card's own
#       fill (#282c34), not the flat style's darkened bar
#   D7) T2121: hovering a strip lightens its card's scrim - 45% to 20% - so the
#       strip reads the lighter colour, and goes back when the pointer leaves.
#       On glass (T2505) the strip keeps its glass and only the ink changes;
#       T2519: so does an opaque card's (elevated leg), which is its fill
#   D2) the strip's label follows the banner title: a long `## ...` title set
#       with +set-banner runs further down the strip than a short one
#   D9) T2988: the label follows the pane's OWN title too (banner cleared): a
#       long title set from inside the pane (cmd `title`, an OSC 0) runs
#       further down the strip than a short one, and back. That title change
#       now repaints the strip's rect alone. D9 guards "the strip still
#       follows the title"; it does NOT prove the narrowed repaint carries
#       it - with that repaint removed D9 still passes (the busy light of the
#       command that set the title also reaches the strip). D11 does.
#   D11) T3118: an agent's spinner in that tucked pane (one program retitling
#       it every 100 ms, no command starting) repaints the window on its own
#       (paint probe: >= 8 WM_PAINTs in 4 s, no capture in between) and none
#       of those paints reaches the caption (<= 1 caption-painter run). Both
#       halves bite (2026-12-09): with T2988's strip invalidation removed, 0
#       paints; with the pre-T2988 whole-window invalidation, 36 caption runs
#       for 36 paints. Not in the -Glass leg (its strip shows the banner).
#   D3) a click on a tucked pane's strip brings that pane on show (its window
#       visible), keeps two on show, and focuses it (+list --json)
#   D4) T2120: a strip pressed and dragged over the middle of a card on show
#       does nothing - same tree order, same focus (a press that travelled is
#       not the D3 click)
#   D5) T2120: a strip dropped in a gap between two other items of its row
#       moves the pane there (tree order from +list), same HWND
#   D10) T2996: across D1-D9's repaints the window made its two strip faces
#       once (log: strip label face made hwnd=...), not on every strip paint
#   D6) T2120: a strip dropped at the screen's right edge opens a window of
#       its own over the right half of the work area, holding that pane
#   D8) T2282 (Mac 8aedaae61, `aStripWithABannerIsTheSameGlassTopToBottom`),
#       -Glass only: a tucked pane that carries a banner shows no banner card
#       over its strip, and the strip is the same glass where the card would
#       be as further down - each row reads the glass strip the desk beside
#       it predicts. A glass pane's sheet is thinner under its banner card
#       (T2255); left behind on a strip, that patch was a pale rectangle at
#       its top. On Windows the thinned sheet lives only inside the banner's
#       own popup, so it goes wherever the banner goes. The positive control
#       after D3: the same pane brought on show shows its banner popup again,
#       so the class filter can see one. T2334: on the composition path
#       (T2559, `banner path visual=true`) the card is the pane's own visual
#       and its popup stays hidden; the window capture cannot see that visual,
#       so there the control is the log line plus "no popup on show".
#
# The elevated leg pins `macos-pane-glass=false` (its default is on), so it
# keeps checking the opaque colour; -Glass is the glass leg (T2160).
#
# -NegativeControl inverts D1 to "the leading edge is NOT the strip colour" -
# the answer before T2109, when nothing was painted there - and MUST fail.
#
# Hermetic: per-run LOCALAPPDATA, per-run agent binary override, a private IPC
# pipe suffix, and it only ever kills ghoztty processes launched from this
# repo's zig-out. Runs on the BACKGROUND test desktop.
#
#   powershell -NoProfile -File test\win32\pane-stack-strip.ps1
#   powershell -NoProfile -File test\win32\pane-stack-strip.ps1 -PaneStyle elevated
#   powershell -NoProfile -File test\win32\pane-stack-strip.ps1 -Glass
#   powershell -NoProfile -File test\win32\pane-stack-strip.ps1 -GdiChrome
param(
    [string]$ExePath,
    [string]$AgentExe,
    [switch]$NegativeControl,
    [ValidateSet('flat', 'elevated')][string]$PaneStyle = 'flat',
    [switch]$Glass,
    # T3981: the GDI chrome leg (GHOZTTY_COMP_CHROME=0, the opt-out). The
    # default run leaves the knob unset, so it reads the composition desk.
    [switch]$GdiChrome,
    [switch]$Interactive,
    # T2988, opt-in and report-only: D11's spinner keeps running for this many
    # seconds more and the app's CPU over that run is printed - an A/B between
    # two builds' -ExePath. Process CPU is too noisy at this size to tell the
    # two apart (T3118); D11's paint counts are the oracle, this is colour.
    [int]$SpinnerCpuSeconds = 0
)

. (Join-Path $PSScriptRoot 'lib\CleanSlate.ps1')
$ErrorActionPreference = 'Continue'
$repo = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
$exe = Join-Path $repo 'zig-out\bin\ghoztty.exe'
if ($ExePath) { $exe = $ExePath }
$agent = Join-Path $repo 'zig-out\bin\ghoztty-agent.exe'
if ($AgentExe) { $agent = $AgentExe }

$script:pass = 0
$script:fail = 0
$root = Join-Path $env:TEMP "ghoztty-pane-stack-strip-$PID"

. (Join-Path $PSScriptRoot 'lib\TestDesktop.ps1')
. (Join-Path $PSScriptRoot 'lib\BuildMode.ps1')
. (Join-Path $PSScriptRoot 'lib\TestScore.ps1')
. (Join-Path $PSScriptRoot 'lib\ChromeGeometry.ps1')
. (Join-Path $PSScriptRoot 'lib\HoverCapture.ps1')

function Assert([bool]$cond, [string]$label) {
    if ($cond) { $script:pass++; Write-Host "PASS  $label" }
    else { $script:fail++; Write-Host "FAIL  $label" -ForegroundColor Red }
}
function Say($m) { Write-Host $m }

function Stop-RepoInstances { [void](Stop-RepoGhoztty -Exe $exe -SettleMs 700) }

# Glass panes exist only in the elevated style (`Window.paneGlass`).
if ($Glass) { $PaneStyle = 'elevated' }
$appArgs = @('--config-default-files=false', '--session-persistence=false', "--macos-pane-style=$PaneStyle", "--macos-pane-glass=$(([string][bool]$Glass).ToLower())")

function Start-App {
    $app = Start-OnTestDesktop -Exe $exe -Arguments $appArgs
    if ((Wait-TestWindow -ProcessId $app.Pid -Class 'GhozttyWindow') -eq [IntPtr]::Zero) {
        Write-TestAssertedNothing -Reason 'the app never opened a GhozttyWindow'
    }
    return $app
}

function Get-Panes([IntPtr]$top) {
    return @(Get-TestChildWindows -Window $top -Class 'GhozttyTerminal' | Sort-Object Left)
}
function Get-VisiblePanes([IntPtr]$top) {
    return @(Get-Panes $top | Where-Object Visible)
}
function Wait-Shown([IntPtr]$top, [int]$n, [int]$timeoutSec = 20) {
    $deadline = (Get-Date).AddSeconds($timeoutSec)
    do {
        $v = @(Get-VisiblePanes $top)
        if ($v.Count -eq $n) { return $v }
        Start-Sleep -Milliseconds 300
    } while ((Get-Date) -lt $deadline)
    return @(Get-VisiblePanes $top)
}
function Format-Cols($cols) {
    return (($cols | ForEach-Object { "$($_.Left)-$($_.Right)$(if (-not $_.Visible) { '(hidden)' })" }) -join ' | ')
}

function List-Json { (& $exe +list --json 2>$null | Out-String) | ConvertFrom-Json }
function Walk-Focused($node) {
    if ($null -eq $node) { return $null }
    if ($node.type -eq 'leaf') {
        if ($node.terminal.focused) { return $node.terminal.name }
        return $null
    }
    $l = Walk-Focused $node.left
    if ($null -ne $l) { return $l }
    return Walk-Focused $node.right
}
function Focused-Pane-Name {
    $j = List-Json
    foreach ($tab in @($j.data.windows[0].tabs | ForEach-Object { $_ })) {
        if (-not $tab.selected) { continue }
        return (Walk-Focused $tab.splits)
    }
    return $null
}

# Mac's strip over a pane of background `bg`, as `pane_stack_strip.stripRgb`
# resolves it: 35% toward black (dark theme), laid at 82% over the pane under
# the card's scrim - black at 45%, lightened to 20% while the strip is hovered
# (T2121). Rounded half away from zero, as Zig's @round is.
function Get-ExpectedStrip([int[]]$bg, [switch]$Hovered) {
    $scrim = if ($Hovered) { 0.2 } else { 0.45 }
    $aw = [MidpointRounding]::AwayFromZero
    return @($bg | ForEach-Object {
        $base = [math]::Round($_ * 0.65, $aw)
        $under = [math]::Round($_ * (1 - $scrim), $aw)
        [int][math]::Round($under * 0.18 + $base * 0.82, $aw)
    })
}
# T2160: the strip on a glass pane over desk pixel `desk`, as
# `pane_stack_strip.GlassLut` resolves it - the tucked card's sheet, which is
# every pane's since T2281 (`GLASS_TINT` 40% of the background over the desk,
# in linear light, quantised to 4096 steps as `pane_elevation.mixChannel` is;
# T2086's thinner, faded unfocused sheet is gone with Mac 9da9618f8) and
# nothing over it: since T2505 a glass strip is its card's glass, as Mac's
# card-style strip is (`isFilled` false), so hovering changes only the ink.
# Each channel alone.
function ConvertTo-Linear([double]$c) {
    $c = $c / 255.0
    if ($c -le 0.04045) { return $c / 12.92 }
    return [math]::Pow(($c + 0.055) / 1.055, 2.4)
}
function ConvertTo-Srgb([double]$l) {
    $aw = [MidpointRounding]::AwayFromZero
    # Double literals: [math]::Max(0, $l) binds the Int32 overload and
    # truncates the light to 0.
    $l = [math]::Round([math]::Min(1.0, [math]::Max(0.0, $l)) * 4095, $aw) / 4095
    $c = if ($l -le 0.0031308) { $l * 12.92 } else { 1.055 * [math]::Pow($l, 1 / 2.4) - 0.055 }
    return [int][math]::Round([math]::Min(1.0, [math]::Max(0.0, $c)) * 255, $aw)
}
function Get-ExpectedGlassStrip([int[]]$bg, $desk, [switch]$Hovered) {
    if ($null -eq $desk) { return $null }
    $t = 0.4
    $d = @([int]$desk.R, [int]$desk.G, [int]$desk.B)
    $out = @()
    for ($i = 0; $i -lt 3; $i++) {
        $out += ConvertTo-Srgb ((ConvertTo-Linear $d[$i]) * (1 - $t) + (ConvertTo-Linear $bg[$i]) * $t)
    }
    return $out
}
# The desk beside tucked pane `$p` at row `$y`: in the gap before its strip.
function Get-DeskBeside($shot, $p, [int]$y) {
    return Get-TestPixel -Shot $shot -X ($p.Left - [int][math]::Floor(4 * $script:scale)) -Y $y
}
# The desk straight above tucked pane `$p` at column `$x`, in the grid margin
# over its strip (T2505). Since the strip became the card's glass the desk
# carries 60% into it, so the sample must lie over the same column: beside
# it lands on the strip behind, a different glass pixel altogether.
function Get-DeskAbove($shot, $p, [int]$x) {
    return Get-TestPixel -Shot $shot -X $x -Y ($p.Top - [int][math]::Floor(4 * $script:scale))
}

function Test-Near($c, [int[]]$rgb, [int]$tol = 4) {
    if ($null -eq $c) { return $false }
    return ([math]::Abs($c.R - $rgb[0]) -le $tol -and [math]::Abs($c.G - $rgb[1]) -le $tol -and [math]::Abs($c.B - $rgb[2]) -le $tol)
}

function Get-Shot([IntPtr]$top) {
    if ($GdiChrome) { return Get-TestWindowPixels -Window $top -Sync }
    $r = 'T3981: on the composition chrome (the default since T3954) the strip is drawn into the desk visual, which a synchronous capture (a forced WM_PAINT into a memory DC) never sees'
    Close-TestWindowPixels -Shot (Get-TestWindowPixels -Window $top -TornReason $r)
    # settle: a DWM copy can land mid-commit, so the second read, a few frames later, is the one kept (D9's shape)
    Start-Sleep -Milliseconds 200
    return Get-TestWindowPixels -Window $top -TornReason $r
}

# The strip of tucked pane `$p` in `$shot`: its width along a row near the top
# of the card (above where any label is), and the strip colour there. The row
# is read from past the leading corner's curve (`$script:cornerPx`, the card
# radius in the elevated style, T2121), so the desk showing round it is not
# taken for the strip's end.
#
# On glass (T2160) the strip is within a few levels of the desk's dark top,
# so the width is read on a row near the strip's foot instead, where the desk
# beyond it is far off the strip colour; the colour is still the top row's.
#
# `$Stop` is the leading edge of the strip in front (T2334): the strips of
# one stack are the same colour in the opaque style, so a walk that is not
# stopped there runs on down the next strip and reads two as one.
function Measure-Strip($shot, $p, [int]$Stop = [int]::MaxValue) {
    $end = [math]::Min([int]$p.Right, $Stop)
    $y = $p.Top + 4
    $x0 = $p.Left + $script:cornerPx + 2
    $c0 = Get-TestPixel -Shot $shot -X $x0 -Y $y
    # T2505: a glass strip is the desk's own light at 60%, so on any one row
    # the desk past it can read within the walk's tolerance; a real edge
    # stops a walk on every row, so on glass the shorter of two is the strip.
    $rows = if ($Glass) { @($y, ($p.Bottom - $script:cornerPx - 4)) } else { @($y) }
    $w = 0
    foreach ($wy in $rows) {
        $cw = Get-TestPixel -Shot $shot -X $x0 -Y $wy
        if ($null -eq $cw) { continue }
        $rgb = @([int]$cw.R, [int]$cw.G, [int]$cw.B)
        $x = $x0
        while ($x -lt $end -and (Test-Near (Get-TestPixel -Shot $shot -X $x -Y $wy) $rgb 6)) { $x++ }
        $rw = $x - $p.Left
        if ($w -eq 0 -or $rw -lt $w) { $w = $rw }
    }
    return [pscustomobject]@{ Color = $c0; Width = $w }
}

# The colour of the strip of tucked pane `$p` mid-way down it, beside the
# label (which runs down the strip's middle): the pixel 3 px in from its
# trailing edge.
function Get-StripMid($shot, $p, [int]$width) {
    return Get-TestPixel -Shot $shot -X ($p.Left + $width - 3) -Y ($p.Top + [int](($p.Bottom - $p.Top) / 2))
}
function Format-Rgb($c) {
    if ($null -eq $c) { return 'off-capture' }
    return 'rgb({0},{1},{2})' -f $c.R, $c.G, $c.B
}

# How far down the strip its label runs: the rows (first to last) holding a
# pixel well away from the strip colour, within the strip's band.
function Measure-Ink($shot, $p, [int]$width, [int[]]$strip) {
    $first = -1; $last = -1
    for ($y = $p.Top; $y -lt $p.Bottom; $y++) {
        for ($x = $p.Left + 1; $x -lt ($p.Left + $width - 1); $x++) {
            $c = Get-TestPixel -Shot $shot -X $x -Y $y
            if ($null -eq $c) { continue }
            $d = [math]::Abs($c.R - $strip[0]) + [math]::Abs($c.G - $strip[1]) + [math]::Abs($c.B - $strip[2])
            if ($d -gt 90) {
                if ($first -lt 0) { $first = $y }
                $last = $y
                break
            }
        }
    }
    if ($first -lt 0) { return 0 }
    return $last - $first + 1
}

# The row's items as a strip drag sees them (T2120, `Window.bladeGeometry`),
# in tree order: a pane on show is its card, a tucked one its strip. Lead and
# Trail are the item's left and right edges, in screen pixels.
function Get-StripRow([IntPtr]$top, $nameOf) {
    $panes = @(Get-Panes $top)
    $shot = Get-Shot $top
    try {
        $order = Get-LeafOrder
        $out = @()
        foreach ($n in $order) {
            $p = @($panes | Where-Object { $nameOf[$_.Hwnd] -eq $n })[0]
            if ($null -eq $p) { continue }
            $w = if ($p.Visible) { $p.Right - $p.Left } else { (Measure-Strip $shot $p).Width }
            $out += [pscustomobject]@{
                Name = $n; Hwnd = $p.Hwnd; Visible = $p.Visible
                Left = $p.Left; Top = $p.Top; Right = $p.Right; Bottom = $p.Bottom
                StripW = $w; Lead = $p.Left; Trail = $p.Left + $w
            }
        }
        # T2918: two tucked strips side by side are one run of strip colour,
        # so the walk above reads them as ONE strip twice as wide, and a press
        # at its middle lands on the NEXT strip's leading edge (D6 dragged s3
        # while it meant s2). An item ends where the next one begins.
        for ($i = 0; $i -lt $out.Count - 1; $i++) {
            if ($out[$i].Trail -gt $out[$i + 1].Lead) {
                $out[$i].StripW = $out[$i + 1].Lead - $out[$i].Lead
                $out[$i].Trail = $out[$i + 1].Lead
            }
        }
        return $out
    } finally { Close-TestWindowPixels -Shot $shot }
}

# The selected tab's panes in tree order, by name ('P' for the first one).
function Get-LeafOrder {
    $j = List-Json
    foreach ($tab in @($j.data.windows[0].tabs | ForEach-Object { $_ })) {
        if (-not $tab.selected) { continue }
        $acc = New-Object System.Collections.ArrayList
        Add-Leaves $tab.splits $acc
        return @($acc)
    }
    return @()
}
function Add-Leaves($node, $acc) {
    if ($null -eq $node) { return }
    if ($node.type -eq 'leaf') {
        # The first pane was never named, so +list names it by its id.
        $n = [string]$node.terminal.name
        [void]$acc.Add($(if ($n -in @('s1', 's2', 's3')) { $n } else { 'P' }))
        return
    }
    Add-Leaves $node.left $acc
    Add-Leaves $node.right $acc
}

# The title +list gives pane `$name`, searched through a window's tabs.
function Find-LeafTitle($win, [string]$name) {
    foreach ($tab in @($win.tabs | ForEach-Object { $_ })) {
        $r = Find-LeafTitleIn $tab.splits $name
        if ($null -ne $r) { return $r }
    }
    return $null
}
function Find-LeafTitleIn($node, [string]$name) {
    if ($null -eq $node) { return $null }
    if ($node.type -eq 'leaf') {
        if ([string]$node.terminal.name -eq $name) { return [string]$node.terminal.title }
        return $null
    }
    $l = Find-LeafTitleIn $node.left $name
    if ($null -ne $l) { return $l }
    return Find-LeafTitleIn $node.right $name
}

# Press at (x0, y0), travel in steps to (x1, y1), release there.
function Drag-Strip([IntPtr]$top, [int]$x0, [int]$y0, [int]$x1, [int]$y1) {
    [void](Send-TestMouse -Window $top -Target $top -X $x0 -Y $y0 -Action down -HoldMs 0)
    Start-Sleep -Milliseconds 120
    for ($s = 1; $s -le 8; $s++) {
        $x = [int]($x0 + ($x1 - $x0) * $s / 8)
        $y = [int]($y0 + ($y1 - $y0) * $s / 8)
        [void](Send-TestMouse -Window $top -Target $top -X $x -Y $y -Action move -HoldMs 0)
        Start-Sleep -Milliseconds 60
    }
    Start-Sleep -Milliseconds 150
    [void](Send-TestMouse -Window $top -Target $top -X $x1 -Y $y1 -Action up -HoldMs 0)
    Start-Sleep -Milliseconds 900
}

# -----------------------------------------------------------------------------

$savedLocalAppData = $env:LOCALAPPDATA
$savedAgentBin = $env:GHOSTTY_LOCAL_AGENT_BIN
$savedPipe = $env:GHOZTTY_PIPE_SUFFIX
$env:GHOZTTY_PIPE_SUFFIX = "-stackstrip$PID"
# T3954: the composition chrome host is the default, and with it the strip is
# drawn into the desk VISUAL, which the synchronous capture (a forced WM_PAINT
# into a memory DC) never sees. T3981: so the default run leaves the knob
# UNSET and reads what DWM composes - Get-Shot's full-content capture, read
# twice, and capture-hover --composed for D7 - and C0 asserts the host was
# really built. -GdiChrome is the opt-out leg (GHOZTTY_COMP_CHROME=0), read
# with the synchronous capture as before.
$savedCompChrome = $env:GHOZTTY_COMP_CHROME
if ($GdiChrome) { $env:GHOZTTY_COMP_CHROME = '0' } else { Remove-Item env:GHOZTTY_COMP_CHROME -ErrorAction SilentlyContinue }

Stop-RepoInstances
New-Item -ItemType Directory -Force $root | Out-Null
$tmp = Join-Path $root 'app'
New-Item -ItemType Directory -Force (Get-GhozttyAgentStateDir -Root $tmp) | Out-Null
$env:LOCALAPPDATA = $tmp
$env:GHOSTTY_LOCAL_AGENT_BIN = $agent
# D11 (T3118) counts the window's own WM_PAINTs and caption-painter runs from
# the paint-probe lines in the app's debug log (src\apprt\win32\paint_probe.zig).
$savedPaintProbe = $env:GHOZTTY_PAINT_PROBE
$env:GHOZTTY_PAINT_PROBE = '1'

Reset-TestBody
Start-TestForegroundWatch
$td = New-TestDesktop -Interactive:$Interactive

try {
    Assert (Test-Path $exe) 'ghoztty exe exists in zig-out'
    Assert (Test-Path $agent) 'ghoztty-agent exe exists in zig-out'
    [void](Assert-GhozttyIsolatedBuild -Exe $exe)
    if ($NegativeControl) {
        Say 'NEGATIVE CONTROL: D1 is inverted to "the leading edge is NOT the strip colour" - this run MUST fail'
    }

    # ---- setup: P | (s1 | (s2 | s3)) at $rowDip DIP ---------------------------
    # T2295: re-derived from the 225 DIP pane minimum (T2284, Mac afc64dc53) -
    # two cards and two strips fit, three cards (675 DIP) do not. At the old
    # 900 three fit and nothing tucked.
    $rowDip = 760
    Say "== setup: P | (s1 | (s2 | s3)), $rowDip DIP wide"
    $app = Start-App
    $top = Wait-TestWindow -ProcessId $app.Pid -Class 'GhozttyWindow'
    # Two DPI readings in a row must agree (pane-stack-grid.ps1's reason).
    Start-Sleep -Milliseconds 800
    $dpi = [int](Get-TestWindowDpi -Window $top)
    for ($i = 0; $i -lt 10; $i++) {
        Start-Sleep -Milliseconds 400
        $again = [int](Get-TestWindowDpi -Window $top)
        if ($again -eq $dpi) { break }
        $dpi = $again
    }
    if ($dpi -le 0) { $dpi = 96 }
    $script:scale = $dpi / 96.0
    # The strip's leading-corner radius: the card's 11 DIP in the elevated
    # style (`pane_elevation.radiusPx`), square in the flat one.
    $script:cornerPx = if ($PaneStyle -eq 'elevated') { [int][math]::Round(11 * $script:scale, [MidpointRounding]::AwayFromZero) } else { 0 }
    [void](Set-TestWindowPos -Window $top -X 0 -Y 0 -Width (Get-TestChromeDip -Dip 1500 -Scale $script:scale) -Height (Get-TestChromeDip -Dip 700 -Scale $script:scale))
    Start-Sleep -Seconds 2
    & $exe +split --direction=right --name=s1 | Out-Null
    Start-Sleep -Milliseconds 800
    & $exe +split --pane=s1 --direction=right --name=s2 | Out-Null
    Start-Sleep -Milliseconds 800
    & $exe +split --pane=s2 --direction=right --name=s3 | Out-Null
    $c4 = @(Wait-Shown $top 4)
    if ($c4.Count -ne 4) { Write-TestAssertedNothing -Reason "four panes never came up on show (got $($c4.Count))" }
    # Tree order is left to right, and a tucked card keeps its slot's place.
    $names = @($null, 's1', 's2', 's3')
    # Off the screen's edges: a strip dragged within 12 DIP of one tiles to it
    # (D6), which D4 and D5 must not do by accident.
    [void](Set-TestWindowPos -Window $top -X 200 -Y 60 -Width (Get-TestChromeDip -Dip $rowDip -Scale $script:scale) -Height (Get-TestChromeDip -Dip 700 -Scale $script:scale))
    Start-Sleep -Milliseconds 800
    $shown = @(Wait-Shown $top 2)
    Start-Sleep -Milliseconds 600
    $all = @(Get-Panes $top)
    Say ("      dpi {0}; panes: {1}" -f $dpi, (Format-Cols $all))
    if ($shown.Count -ne 2 -or $all.Count -ne 4) { Write-TestAssertedNothing -Reason "the $rowDip DIP row never settled on two on show of four (got $($shown.Count) of $($all.Count))" }
    $tucked = @()
    for ($i = 0; $i -lt $all.Count; $i++) {
        if (-not $all[$i].Visible) { $tucked += [pscustomobject]@{ Pane = $all[$i]; Name = $names[$i] } }
    }

    # T3981: say which chrome this run's strips are on. The default leg must
    # really be the composition desk - were the default ever to flip back, it
    # would quietly test the GDI chrome twice - and -GdiChrome must not be.
    $hostLog = Join-Path $tmp 'ghoztty\ghoztty-debug.log'
    $hostReady = (Test-Path $hostLog) -and [bool](Select-String -Path $hostLog -Pattern 'chrome composition host ready' -SimpleMatch -Quiet)
    if ($GdiChrome) { Assert (-not $hostReady) 'C0: -GdiChrome - the window built no composition chrome host (GHOZTTY_COMP_CHROME=0)' }
    else { Assert $hostReady 'C0: the default chrome is the composition host - its desk is what the strips below are read from (log: chrome composition host ready)' }

    # ---- D1: every tucked pane shows its strip ---------------------------------
    Say '== D1: strips painted'
    # T2519: in the elevated style the strip is the card itself (Mac
    # `PaneStackTabFace.isFilled = !style.isCard`): the pane's own background,
    # no dark bar and no scrim over it. Only the flat style has a bar.
    $cardStrip = $PaneStyle -eq 'elevated'
    $expected = if ($cardStrip) { @(0x28, 0x2c, 0x34) } else { Get-ExpectedStrip @(0x28, 0x2c, 0x34) }
    $minW = [int][math]::Floor(8 * $script:scale)
    $shot = Get-Shot $top
    $strips = @{}
    try {
        foreach ($t in $tucked) {
            $front = @($tucked | Where-Object { $_.Pane.Left -gt $t.Pane.Left } | ForEach-Object { [int]$_.Pane.Left } | Sort-Object)
            $stop = if ($front.Count -gt 0) { $front[0] } else { [int]::MaxValue }
            $m = Measure-Strip $shot $t.Pane $stop
            $strips[$t.Pane.Hwnd] = $m
            $got = if ($m.Color) { 'rgb({0},{1},{2})' -f $m.Color.R, $m.Color.G, $m.Color.B } else { 'off-capture' }
            $isStrip = Test-Near $m.Color $expected
            # The colour this strip should read: on glass, its own (T2160).
            $ref = $expected
            if ($Glass -and -not $NegativeControl) {
                # T2160: over the sheet, so the desk beside it predicts it.
                $deskAt = Get-DeskAbove $shot $t.Pane ($t.Pane.Left + $script:cornerPx + 2)
                $glassExp = Get-ExpectedGlassStrip @(0x28, 0x2c, 0x34) $deskAt
                $apart = if ($glassExp) { [math]::Abs($glassExp[0] - $expected[0]) + [math]::Abs($glassExp[1] - $expected[1]) + [math]::Abs($glassExp[2] - $expected[2]) } else { 0 }
                Say ("      glass: desk beside {0} -> expected rgb({1}); opaque would be rgb({2}), {3} levels apart" -f (Format-Rgb $deskAt), ($glassExp -join ','), ($expected -join ','), $apart)
                Assert (Test-Near $m.Color $glassExp 1) ("D1: on glass the tucked pane at x={0} shows the strip over the sheet, rgb({1}) (got {2})" -f $t.Pane.Left, ($glassExp -join ','), $got)
                # The check can tell glass from opaque only where they differ.
                Assert ($apart -ge 4) "D1: the desk there puts the glass strip $apart levels from the opaque one (at least 4, or the check above proves nothing)"
                Assert (-not (Test-Near $m.Color $expected 1)) "D1: and it is not the opaque strip rgb($($expected -join ',')) ($got)"
                if ($glassExp) { $ref = $glassExp }
            } elseif ($NegativeControl) {
                Assert (-not $isStrip) "NEGATIVE: tucked pane at x=$($t.Pane.Left) is NOT the strip colour ($got)"
            } else {
                Assert $isStrip ("D1: tucked pane at x={0} shows the strip colour rgb({1}) (got {2})" -f $t.Pane.Left, ($expected -join ','), $got)
            }
            Assert ($m.Width -ge $minW) "D1: its strip is at least 8 DIP wide ($($m.Width) px, floor $minW px)"
            if ($NegativeControl) { continue }
            # T2121: the leading corners are the card's curve in the elevated
            # style - the desk shows at the very corner - and square in the
            # flat one; the trailing corner is square in both.
            $lead = Get-TestPixel -Shot $shot -X ($t.Pane.Left + 1) -Y ($t.Pane.Top + 1)
            $leadLow = Get-TestPixel -Shot $shot -X ($t.Pane.Left + 1) -Y ($t.Pane.Bottom - 2)
            $trail = Get-TestPixel -Shot $shot -X ($t.Pane.Left + $m.Width - 2) -Y ($t.Pane.Top + 1)
            if ($PaneStyle -eq 'elevated') {
                # Nearer the desk in the gap beside the strip than the strip:
                # the desk's dark top is only a few levels off the strip, so a
                # bare "not the strip colour" would be a coin toss there.
                $gapX = $t.Pane.Left - [int][math]::Floor(4 * $script:scale)
                $deskTop = Get-TestPixel -Shot $shot -X $gapX -Y ($t.Pane.Top + 1)
                $deskLow = Get-TestPixel -Shot $shot -X $gapX -Y ($t.Pane.Bottom - 2)
                $nearDesk = {
                    param($c, $desk)
                    if ($null -eq $c -or $null -eq $desk) { return $false }
                    $dd = [math]::Abs($c.R - $desk.R) + [math]::Abs($c.G - $desk.G) + [math]::Abs($c.B - $desk.B)
                    $ds = [math]::Abs($c.R - $ref[0]) + [math]::Abs($c.G - $ref[1]) + [math]::Abs($c.B - $ref[2])
                    return ($dd -lt $ds)
                }
                # A strip whose leading corner lies over the strip behind it
                # shows that strip there - the same colour opaque, the same
                # material on glass (T2505) - so the curve is read only over
                # open desk (T2334: the opaque leg read the strip behind as
                # its "desk" and failed on a curve it could not see).
                $overStrip = @($tucked | Where-Object { $_.Pane.Left -lt $t.Pane.Left -and $_.Pane.Left + $strips[$_.Pane.Hwnd].Width -ge $gapX }).Count -gt 0
                if ($overStrip) { Say ("      x={0}'s leading corner lies over the strip behind it; its curve is not readable" -f $t.Pane.Left) }
                else { Assert ((& $nearDesk $lead $deskTop) -and (& $nearDesk $leadLow $deskLow)) ("D1: its leading corners are rounded - the desk shows there (top {0} vs desk {1}, bottom {2} vs desk {3})" -f (Format-Rgb $lead), (Format-Rgb $deskTop), (Format-Rgb $leadLow), (Format-Rgb $deskLow)) }
            } else {
                Assert ((Test-Near $lead $expected) -and (Test-Near $leadLow $expected)) ("D1: its leading corners are square in the flat style (top {0}, bottom {1})" -f (Format-Rgb $lead), (Format-Rgb $leadLow))
            }
            # On glass the corner's own column predicts it (T2505): the desk
            # under it is not the desk under the colour sample.
            if ($Glass -and -not $NegativeControl) {
                $trailExp = Get-ExpectedGlassStrip @(0x28, 0x2c, 0x34) (Get-DeskAbove $shot $t.Pane ($t.Pane.Left + $m.Width - 2))
                if ($trailExp) { $ref = $trailExp }
            }
            # Square only where it reaches under the strip in front (T2283):
            # a strip with open desk past it ends in its card's own rounded
            # corner (T2505). In the elevated style that holds opaque as well
            # (T2334: the opaque leg demanded a square corner there and read
            # the desk's blue through the curve); the flat style has no curve.
            $tuckedUnder = $PaneStyle -ne 'elevated' -or @($tucked | Where-Object { $_.Pane.Left -gt $t.Pane.Left -and $_.Pane.Left -le $t.Pane.Left + $m.Width + 2 }).Count -gt 0
            if ($tuckedUnder) {
                Assert (Test-Near $trail $ref $(if ($Glass) { 2 } else { 4 })) "D1: its trailing corner is square ($(Format-Rgb $trail) vs rgb($($ref -join ',')))"
            } elseif (-not $Glass) {
                # Opaque, the strip is far off the desk's top, so the curve is
                # readable: the corner is nearer the desk just past it.
                $deskPast = Get-TestPixel -Shot $shot -X ($t.Pane.Left + $m.Width + [int][math]::Floor(4 * $script:scale)) -Y ($t.Pane.Top + 1)
                Assert (& $nearDesk $trail $deskPast) ("D1: with open desk past it, its trailing corner is its card's rounded one - the desk shows there ({0} vs desk {1})" -f (Format-Rgb $trail), (Format-Rgb $deskPast))
            } else {
                Say ("      glass: x={0} has open desk past it, so its trailing corner is its card's ({1})" -f $t.Pane.Left, (Format-Rgb $trail))
            }
        }
    } finally { Close-TestWindowPixels -Shot $shot }

    # ---- D7: hovering a strip lightens its card's scrim (T2121) ----------------
    if (-not $NegativeControl) {
        Say '== D7: strip hover'
        $h = $tucked[0]
        $hw = $strips[$h.Pane.Hwnd].Width
        # T2519: a card's strip keeps its fill under the pointer - only the
        # name's ink changes - so the flat bar is the only one that lightens.
        $hoverExp = if ($cardStrip) { $expected } else { Get-ExpectedStrip @(0x28, 0x2c, 0x34) -Hovered }
        $restExp = $expected
        $tol = 1
        $my = $h.Pane.Top + [int](($h.Pane.Bottom - $h.Pane.Top) / 2)
        # Elevated, the strip in front casts its blade shadow back over the
        # trailing side (T2307), so the sample sits just inside the leading
        # edge instead - past the rim, short of the name (T2334: the opaque leg
        # read the shadow, rgb(19,22,25), as a wrong strip colour).
        $sx = if ($PaneStyle -eq 'elevated') { $h.Pane.Left + [int][math]::Ceiling(4 * $script:scale) } else { $h.Pane.Left + $hw - 3 }
        $shot = Get-Shot $top
        try {
            $rest = if ($PaneStyle -eq 'elevated') { Get-TestPixel -Shot $shot -X $sx -Y $my } else { Get-StripMid $shot $h.Pane $hw }
            if ($Glass) {
                # T2505: just inside the leading edge - past its rim, short of
                # the name down the middle, clear of the front blade's shadow
                # on the trailing side, which the glass shows now.
                $rest = Get-TestPixel -Shot $shot -X $sx -Y $my
                # T2160: both read over the sheet on the desk at that row.
                $deskMid = Get-DeskBeside $shot $h.Pane ($h.Pane.Top + [int](($h.Pane.Bottom - $h.Pane.Top) / 2))
                $restExp = Get-ExpectedGlassStrip @(0x28, 0x2c, 0x34) $deskMid
                # T2505: the glass is the card's and hover leaves it be (Mac
                # lightens only the name's ink).
                $hoverExp = $restExp
                # The desk is read a corner's width off the sample and carries
                # 60% into the glass (T2505); the opaque strip is ~70 off.
                $tol = 3
            }
        } finally { Close-TestWindowPixels -Shot $shot }
        # A posted move cannot be photographed hovered off the input desktop
        # (the leave drains before the paint); `capture-hover` moves, paints
        # and photographs on one stack (T282).
        # T3981: on the composition desk the strip lives in a visual the GDI
        # repaint never sees, so the probe photographs what DWM composes.
        $hot = Get-TestHoverCapture -Hwnd $top -Composed:(-not $GdiChrome) -X ($h.Pane.Left + [int]($hw / 2)) -Y ($h.Pane.Top + [int](($h.Pane.Bottom - $h.Pane.Top) / 3))
        $lit = $null
        if ($hot) {
            $lit = $hot.Bitmap.GetPixel($sx - $hot.Left, $my - $hot.Top)
            Close-TestHoverCapture $hot
        }
        # Off every strip: over the first pane on show.
        $away = @($all | Where-Object Visible)[0]
        $cold = Get-TestHoverCapture -Hwnd $top -Composed:(-not $GdiChrome) -X ($away.Left + [int](($away.Right - $away.Left) / 2)) -Y ($away.Top + [int](($away.Bottom - $away.Top) / 2))
        $back = $null
        if ($cold) {
            $back = $cold.Bitmap.GetPixel($sx - $cold.Left, $my - $cold.Top)
            Close-TestHoverCapture $cold
        }
        if ($Glass) { Say ("      glass: desk beside the strip's middle {0}" -f (Format-Rgb $deskMid)) }
        Say ("      at rest {0}, hovered {1} (changed={5}), elsewhere {2}; expected rgb({3}) -> rgb({4}) {6}" -f (Format-Rgb $rest), (Format-Rgb $lit), (Format-Rgb $back), ($restExp -join ','), ($hoverExp -join ','), $(if ($hot) { $hot.Changed }), (Get-LastHoverCaptureError))
        Assert ($null -ne $hot -and $hot.Changed) "D7: hovering the strip changes the frame (changed=$(if ($hot) { $hot.Changed }))"
        if ($cardStrip -and -not $Glass) {
            Assert (Test-Near $rest $restExp $tol) "D7: at rest the card's strip is the card, rgb($($restExp -join ',')) ($(Format-Rgb $rest))"
            Assert (-not (Test-Near $rest (Get-ExpectedStrip @(0x28, 0x2c, 0x34)) 4)) "D7: and not the flat style's darkened bar ($(Format-Rgb $rest))"
            Assert (Test-Near $lit $restExp $tol) "D7: hovered, the card's strip keeps its fill - only the ink changes ($(Format-Rgb $lit))"
            Assert (Test-Near $back $restExp $tol) "D7: hovering a pane on show leaves the strip at rest ($(Format-Rgb $back))"
        } elseif ($Glass) {
            # T2505: D1 proves the glass value against a clean desk sample; the
            # desk beside this row lies in the blade's own outward shadow. What
            # D7 owns on glass is that hover leaves the glass as it is.
            $restRgb = if ($rest) { @([int]$rest.R, [int]$rest.G, [int]$rest.B) } else { @(-999, -999, -999) }
            Assert (-not (Test-Near $rest $expected 6)) "D7: at rest the strip is glass, not the opaque rgb($($expected -join ',')) ($(Format-Rgb $rest))"
            Assert (Test-Near $lit $restRgb 1) "D7: hovered, a glass strip keeps its glass ($(Format-Rgb $lit) vs at rest $(Format-Rgb $rest))"
            Assert (Test-Near $back $restRgb 1) "D7: hovering a pane on show leaves the strip at rest ($(Format-Rgb $back))"
        } else {
            Assert (Test-Near $rest $restExp $tol) "D7: at rest the strip is rgb($($restExp -join ',')) ($(Format-Rgb $rest))"
            Assert (Test-Near $lit $hoverExp $tol) "D7: hovered, it lightens to rgb($($hoverExp -join ',')) with its scrim ($(Format-Rgb $lit))"
            Assert ($null -ne $lit -and $null -ne $rest -and ($lit.R + $lit.G + $lit.B) -gt ($rest.R + $rest.G + $rest.B)) 'D7: the hovered strip is lighter than at rest'
            Assert (Test-Near $back $restExp $tol) "D7: hovering a pane on show leaves the strip at rest ($(Format-Rgb $back))"
        }
    }

    # ---- D2: the label follows the banner title --------------------------------
    Say '== D2: strip label from +set-banner'
    $named = @($tucked | Where-Object Name)
    if ($named.Count -eq 0) { Write-TestAssertedNothing -Reason 'no named pane was tucked' }
    $t = $named[0]
    $sw = $strips[$t.Pane.Hwnd].Width
    & $exe +set-banner --target=$($t.Name) '## Ab' 2>&1 | Out-Null
    Start-Sleep -Milliseconds 900
    $shot = Get-Shot $top
    try { $shortInk = Measure-Ink $shot $t.Pane $sw $expected } finally { Close-TestWindowPixels -Shot $shot }
    & $exe +set-banner --target=$($t.Name) '## Abcdefghijklmnopqrstuvwxyz banner title' 2>&1 | Out-Null
    Start-Sleep -Milliseconds 900
    $shot = Get-Shot $top
    try { $longInk = Measure-Ink $shot $t.Pane $sw $expected } finally { Close-TestWindowPixels -Shot $shot }
    Say "      $($t.Name): ink runs $shortInk px for '## Ab', $longInk px for the long title"
    Assert ($shortInk -gt 0) "D2: the short banner title is drawn on $($t.Name)'s strip ($shortInk px)"
    Assert ($longInk -gt ($shortInk + (Get-TestChromeDip -Dip 40 -Scale $script:scale))) "D2: the long banner title runs further down the strip ($longInk px vs $shortInk px)"

    # ---- D8: a strip with a banner is the same glass top to bottom (T2282) -----
    if ($Glass -and -not $NegativeControl) {
        Say '== D8: a tucked pane with a banner'
        $p8 = $t.Pane
        $cards = @(Get-TestWindows -ProcessId $app.Pid -Class 'GhozttyBannerOverlay' | Where-Object {
                $_.Right -gt $p8.Left -and $_.Left -lt ($p8.Left + $sw) -and $_.Bottom -gt $p8.Top -and $_.Top -lt $p8.Bottom })
        Assert ($cards.Count -eq 0) "D8: no banner card is on show over $($t.Name)'s strip ($($cards.Count))"
        # Mac's two rows, 30 and 150 points below the strip's top - where the
        # card sat, and well clear of it - read beside the label, and held to
        # each other as Mac's are: the strip may change down its length only
        # as much as the desk beside it does. A card or its thinned sheet
        # left on the strip is what moves the top row on its own.
        $x8 = $p8.Left + $sw - 3
        $shot = Get-Shot $top
        try {
            $rows8 = foreach ($dip in 30, 150) {
                $y8 = $p8.Top + (Get-TestChromeDip -Dip $dip -Scale $script:scale)
                [pscustomobject]@{ Dip = $dip; Got = (Get-TestPixel -Shot $shot -X $x8 -Y $y8); Desk = (Get-DeskBeside $shot $p8 $y8) }
            }
        } finally { Close-TestWindowPixels -Shot $shot }
        $a8 = $rows8[0]; $b8 = $rows8[1]
        Say ("      30 DIP down {0} (desk beside {1}); 150 DIP down {2} (desk beside {3})" -f (Format-Rgb $a8.Got), (Format-Rgb $a8.Desk), (Format-Rgb $b8.Got), (Format-Rgb $b8.Desk))
        $same8 = $false
        if ($a8.Got -and $b8.Got -and $a8.Desk -and $b8.Desk) {
            $same8 = $true
            foreach ($ch in 'R', 'G', 'B') {
                $ds = [math]::Abs([int]$a8.Got.$ch - [int]$b8.Got.$ch)
                $dd = [math]::Abs([int]$a8.Desk.$ch - [int]$b8.Desk.$ch)
                if ($ds -gt ($dd + 2)) { $same8 = $false }
            }
        }
        Assert $same8 ("D8: $($t.Name)'s strip is the same glass where its banner card was as 150 DIP down ({0} vs {1})" -f (Format-Rgb $a8.Got), (Format-Rgb $b8.Got))
    }

    # ---- D9: the label follows the pane's own title (T2988) --------------------
    # The banner path re-lays the window out; a program retitling its pane does
    # not, and since T2988 that title change repaints the strip's rect alone, and
    # only when the strip would read differently. With the banner cleared the
    # strip falls back to the title: a long one set from inside the pane must
    # run further down the strip than a short one, and a re-set of the same
    # title must leave the strip exactly as it was.
    if (-not $NegativeControl) {
        Say '== D9: strip label from the pane title'
        & $exe +set-banner --target=$($t.Name) --clear 2>&1 | Out-Null
        # The pane's shell is cmd (the Windows default; no config is read), and
        # its `title` builtin is a console retitle ConPTY sends on as OSC 0.
        function Set-PaneTitle([string]$title) {
            # $title is one of this leg's own ASCII literals, with no quotes in it.
            # argv-audit: a test-owned literal title typed into the pane as text
            & $exe +send-keys --target=$($t.Name) "title $title`r" 2>&1 | Out-Null
        }
        # What the window last PAINTED, not a fresh repaint: -Sync makes the
        # app draw itself into the photo and so reads the new title whether
        # or not the title change ever asked for a repaint - the defect this
        # leg exists to catch (with the T2988 invalidation removed, a -Sync
        # D9 still passed). The strip is static between reads, so the torn
        # capture's noise does not reach the ink length; two reads, the second
        # kept, outlast a capture landing mid-composition.
        function Get-ShotAsShown([IntPtr]$w) {
            $r = 'D9 reads the pixels the window last painted: a synchronous capture repaints and would hide a missing invalidation (T2988)'
            Close-TestWindowPixels -Shot (Get-TestWindowPixels -Window $w -TornReason $r)
            Start-Sleep -Milliseconds 200
            return Get-TestWindowPixels -Window $w -TornReason $r
        }
        Set-PaneTitle 'Ab'
        Start-Sleep -Milliseconds 1500
        $shot = Get-ShotAsShown $top
        try { $shortInk9 = Measure-Ink $shot $t.Pane $sw $expected } finally { Close-TestWindowPixels -Shot $shot }
        Set-PaneTitle 'Abcdefghijklmnopqrstuvwxyz pane title'
        Start-Sleep -Milliseconds 1500
        $shot = Get-ShotAsShown $top
        try { $longInk9 = Measure-Ink $shot $t.Pane $sw $expected } finally { Close-TestWindowPixels -Shot $shot }
        Say "      $($t.Name): ink runs $shortInk9 px for 'Ab', $longInk9 px for the long pane title"
        Assert ($shortInk9 -gt 0) "D9: the short pane title is drawn on $($t.Name)'s strip ($shortInk9 px)"
        Assert ($longInk9 -gt ($shortInk9 + (Get-TestChromeDip -Dip 40 -Scale $script:scale))) "D9: the long pane title runs further down the strip ($longInk9 px vs $shortInk9 px)"
        # And back: the strip shrinks again on a title change alone.
        Set-PaneTitle 'Ab'
        Start-Sleep -Milliseconds 1500
        $shot = Get-ShotAsShown $top
        try { $backInk9 = Measure-Ink $shot $t.Pane $sw $expected } finally { Close-TestWindowPixels -Shot $shot }
        Assert ([math]::Abs($backInk9 - $shortInk9) -le 2) "D9: back to the short title, the strip reads as it did ($backInk9 px vs $shortInk9 px)"
        # D9 cleared the banner D2 set; D3's D8 positive control looks for that
        # banner's card once the pane is on show, so put it back (T2334).
        # No wait: D3's click below settles, and its control polls for the path.
        if ($Glass) {
            & $exe +set-banner --target=$($t.Name) '## Abcdefghijklmnopqrstuvwxyz banner title' 2>&1 | Out-Null
        }
    }

    # ---- D11: a spinner in a folded pane repaints its strip alone (T3118) -------
    # D9 proves the strip follows the title; it cannot say WHICH repaint
    # carried it (with T2988's strip invalidation removed it still passed: the
    # busy light of the `title` command reached the strip too). Here one
    # long-running program retitles the tucked pane ten times a second - an
    # agent's spinner, with no command starting or ending - and the window's
    # own paints are counted from the paint probe over a stretch with no
    # capture in it (a composed capture is itself a WM_PAINT, T2894):
    #   - the window DOES repaint (the title change asked for it; with the
    #     invalidation removed this count is ~0), and
    #   - the caption painter does NOT run (it runs only when a paint's clip
    #     reaches the caption, T2987; with the pre-T2988 whole-window
    #     invalidation it ran once per window paint).
    # Not in the glass leg: D9 put the banner back there, and a strip showing a
    # banner title does not follow the pane's own, so it rightly never repaints.
    $runD11 = (-not $NegativeControl) -and (-not $Glass)
    if ($runD11 -or $SpinnerCpuSeconds -gt 0) {
        Say "== D11: $($t.Name) retitles every 100 ms (an agent's spinner)"
        # A file, not an inline -Command: cmd's and the CLI's quoting both sit
        # between here and the pane, and an inline loop never ran.
        $spinFile = Join-Path $root 'spinner.ps1'
        New-Item -ItemType Directory -Force $root | Out-Null
        Set-Content -Path $spinFile -Encoding ascii -Value @(
            '$f = @(''|'', ''/'', ''-'', ''+''); $i = 0',
            'while ($true) { [Console]::Title = $f[$i % 4] + '' working''; $i++; Start-Sleep -Milliseconds 100 }'
        )
        # Unquoted: $root is under TEMP with no spaces, and a quote inside a
        # native argument is what PowerShell 5.1 mangles (T279).
        $spin = "powershell -NoProfile -ExecutionPolicy Bypass -File $spinFile"
        # argv-audit: $spin is built two lines up from a literal and a Join-Path
        # under TEMP, with no quotes in it; typed into the pane as text.
        & $exe +send-keys --target=$($t.Name) "$spin`r" 2>&1 | Out-Null
        Start-Sleep -Seconds 3
        # The premise: the pane's title really is spinning.
        $seen = @{}
        for ($k = 0; $k -lt 6; $k++) {
            $seen[[string](Find-LeafTitle (List-Json).data.windows[0] $t.Name)] = 1
            Start-Sleep -Milliseconds 230
        }
        Say ("      titles seen: {0}" -f (($seen.Keys | Sort-Object) -join ' ; '))
        Assert ($seen.Count -ge 2) "D11: $($t.Name)'s title spins while it is measured ($($seen.Count) distinct)"
        if ($runD11) {
            $probeLog = Join-Path $tmp 'ghoztty\ghoztty-debug.log'
            function Get-ProbeCounts {
                $lines = @(Get-Content -Path $probeLog -ErrorAction SilentlyContinue)
                return [pscustomobject]@{
                    Window  = @($lines | Where-Object { $_ -match 'paint-probe surface=window n=' }).Count
                    Caption = @($lines | Where-Object { $_ -match 'chrome-painter name=caption n=' }).Count
                    TabBar  = @($lines | Where-Object { $_ -match 'chrome-painter name=strip n=' }).Count
                }
            }
            $spanSec = 4
            $c0 = Get-ProbeCounts
            # settle: a fixed measurement span - the paints counted ARE the result, so there is no condition to poll for
            Start-Sleep -Seconds $spanSec
            $c1 = Get-ProbeCounts
            $wp = $c1.Window - $c0.Window
            $cp = $c1.Caption - $c0.Caption
            $tp = $c1.TabBar - $c0.TabBar
            Say ("      over {0} s: {1} window paint(s), {2} caption painter run(s), {3} tab-bar painter run(s)" -f $spanSec, $wp, $cp, $tp)
            Assert ($wp -ge 8) "D11: the spinning title repaints the window on its own ($wp WM_PAINTs in $spanSec s; ~0 if the title change asks for no repaint)"
            Assert ($cp -le 1) "D11: and those repaints never reach the caption ($cp caption runs vs $wp paints; one per paint was the pre-T2988 whole-window repaint)"
        }
        if ($SpinnerCpuSeconds -gt 0) {
            $proc = Get-Process -Id $app.Pid
            $cpu0 = $proc.TotalProcessorTime.TotalMilliseconds
            $wall0 = [Diagnostics.Stopwatch]::StartNew()
            Start-Sleep -Seconds $SpinnerCpuSeconds
            $proc.Refresh()
            $cpuMs = $proc.TotalProcessorTime.TotalMilliseconds - $cpu0
            $pct = 100.0 * $cpuMs / $wall0.Elapsed.TotalMilliseconds
            Say ("SPINNER CPU: {0:N0} ms of CPU in {1:N1} s = {2:N1}% of one core (exe {3})" -f $cpuMs, $wall0.Elapsed.TotalSeconds, $pct, $exe)
        }
        & $exe +send-keys --target=$($t.Name) C-c 2>&1 | Out-Null
        Start-Sleep -Milliseconds 600
    }

    # ---- D10: one pair of strip faces, however often the strips repaint -------
    # T2996: D1-D9 repaint the strips dozens of times (hover in and out, every
    # banner and title change). The window keeps its two strip faces (across
    # and down) at one scale; before T2996 every strip paint made and deleted
    # both. The app logs each face it makes, with its window.
    Say '== D10: strip faces made once'
    $faceLog = Join-Path $tmp 'ghoztty\ghoztty-debug.log'
    $topHex = '0x{0:x}' -f [int64]$top
    $faces = @(Get-Content -Path $faceLog -ErrorAction SilentlyContinue | Where-Object { $_ -match "strip label face made hwnd=$topHex " })
    Say ("      {0} strip face(s) made for window {1} across D1-D9" -f $faces.Count, $topHex)
    Assert ($faces.Count -ge 1 -and $faces.Count -le 2) "D10: the window made its strip faces once (one across + one down) across every repaint of D1-D9, not per paint ($($faces.Count) made)"

    # ---- D3: a click on the strip brings the pane on show ----------------------
    Say '== D3: strip click'
    $p = $t.Pane
    $sx = $p.Left + [int]($sw / 2)
    $sy = $p.Top + [int](($p.Bottom - $p.Top) / 2)
    [void](Send-TestMouse -Window $top -X $sx -Y $sy)
    Start-Sleep -Milliseconds 900
    $after = @(Get-Panes $top)
    Say ("      panes: {0}" -f (Format-Cols $after))
    $me = @($after | Where-Object { $_.Hwnd -eq $p.Hwnd })
    Assert ($me.Count -eq 1 -and $me[0].Visible) "D3: the clicked pane ($($t.Name)) is on show"
    Assert (@($after | Where-Object Visible).Count -eq 2) "D3: still two on show ($(@($after | Where-Object Visible).Count))"
    $focused = Focused-Pane-Name
    Assert ($focused -eq $t.Name) "D3: the clicked pane has focus (+list says '$focused')"
    if ($Glass -and -not $NegativeControl) {
        # D8's positive control: on show, the pane's banner card is back.
        # Since T2559 the card can be drawn on the pane's own composition tree
        # (the app logs `banner path visual=true`), with its popup HIDDEN - and
        # the window capture does not hold that visual, so neither the popup
        # count nor the pixels can see the card there (T2334: both read "no
        # card" over one the log placed on show). On that path the oracle is
        # the log, as in stack-fold-slide.ps1 and comp-present.ps1; on the
        # popup path it is the popup and D8's two-row pixel comparison.
        $mine = @($after | Where-Object { $_.Hwnd -eq $p.Hwnd })[0]
        $everyCard = @(Get-TestWindows -ProcessId $app.Pid -Class 'GhozttyBannerOverlay' -AllowHidden)
        $shownCards = @($everyCard | Where-Object { $_.Visible -and $mine -and $_.Right -gt $mine.Left -and $_.Left -lt $mine.Right -and $_.Bottom -gt ($mine.Top - $_.Height) -and $_.Top -lt $mine.Bottom })
        $appLog = Join-Path $tmp 'ghoztty\ghoztty-debug.log'
        $bannerPath = $null
        foreach ($l in @(Get-Content -Path $appLog -ErrorAction SilentlyContinue)) {
            if ($l -match 'banner path visual=(true|false)') { $bannerPath = if ($Matches[1] -eq 'true') { 'visual' } else { 'popup' } }
        }
        Say ("      {0} on show at {1}-{2} x {3}-{4}; banner path {5}; banner popups: {6}" -f $t.Name, $mine.Left, $mine.Right, $mine.Top, $mine.Bottom, $(if ($bannerPath) { $bannerPath } else { 'never logged (popup)' }), $(if ($everyCard.Count) { ($everyCard | ForEach-Object { "{0}-{1} x {2}-{3}{4}" -f $_.Left, $_.Right, $_.Top, $_.Bottom, $(if (-not $_.Visible) { '(hidden)' }) }) -join ' | ' } else { 'none' }))
    }
    if ($Glass -and -not $NegativeControl -and $bannerPath -eq 'visual') {
        # The card is the pane's own visual: it is on show with the pane, and
        # no popup copy of it is left anywhere over the row.
        Assert (@($everyCard | Where-Object Visible).Count -eq 0) "D8: brought on show, $($t.Name)'s banner card is the pane's own visual (log: banner path visual=true) and no banner popup is on show ($(@($everyCard | Where-Object Visible).Count))"
    } elseif ($Glass -and -not $NegativeControl) {
        Assert ($shownCards.Count -eq 1) "D8: brought on show, $($t.Name)'s banner card is on show again as its popup ($($shownCards.Count)) - the D8 probe can see one"
        # Held to D8's own measure, not a raw distance: the glass carries the
        # desk's gradient, so the two rows of a strip with NO card already sit
        # ~14 levels apart. A card is a channel moving more than the desk
        # beside it does (+2), the exact test D8 passes a strip on.
        $hi = $null; $lo = $null; $dHi = $null; $dLo = $null; $over8 = 0
        # Polled: the card may come back a beat after the pane does.
        $cardsBy = (Get-Date).AddSeconds(4)
        do {
            $shot = Get-Shot $top
            try {
                $yHi = $mine.Top + (Get-TestChromeDip -Dip 30 -Scale $script:scale)
                $yLo = $mine.Top + (Get-TestChromeDip -Dip 150 -Scale $script:scale)
                $hi = Get-TestPixel -Shot $shot -X ($mine.Left + $sw - 3) -Y $yHi
                $lo = Get-TestPixel -Shot $shot -X ($mine.Left + $sw - 3) -Y $yLo
                $dHi = Get-DeskBeside $shot $mine $yHi
                $dLo = Get-DeskBeside $shot $mine $yLo
            } finally { Close-TestWindowPixels -Shot $shot }
            $over8 = 0
            if ($hi -and $lo -and $dHi -and $dLo) {
                foreach ($ch in 'R', 'G', 'B') {
                    $o = [math]::Abs([int]$hi.$ch - [int]$lo.$ch) - [math]::Abs([int]$dHi.$ch - [int]$dLo.$ch)
                    if ($o -gt $over8) { $over8 = $o }
                }
            }
            if ($over8 -gt 2) { break }
            Start-Sleep -Milliseconds 250
        } while ((Get-Date) -lt $cardsBy)
        Assert ($over8 -gt 2) ("D8: brought on show, {0}'s banner card is back - its rows move {1} levels past the desk beside them ({2} vs {3}; desk {4} vs {5}), so D8's comparison can see a card" -f $t.Name, $over8, (Format-Rgb $hi), (Format-Rgb $lo), (Format-Rgb $dHi), (Format-Rgb $dLo))
    }

    # ---- D4-D6: a strip is a drag source (T2120) -------------------------------
    # Every pane keeps its HWND across a rearrange, so the HWND names it; the
    # tree order is read back from +list.
    $nameOf = @{}
    for ($i = 0; $i -lt $all.Count; $i++) { $nameOf[$all[$i].Hwnd] = if ($names[$i]) { $names[$i] } else { 'P' } }
    $rows = Get-StripRow $top $nameOf
    $d = @($rows | Where-Object { -not $_.Visible })[0]
    if ($null -eq $d) { Write-TestAssertedNothing -Reason 'no pane was tucked after D3' }
    $order0 = Get-LeafOrder
    $focus0 = Focused-Pane-Name
    $midY = $d.Top + [int](($d.Bottom - $d.Top) / 2)
    $px = $d.Left + [int]($d.StripW / 2)
    Say ("      row: {0}; dragging {1}'s strip; tree {2}" -f (($rows | ForEach-Object { "$($_.Name)[$($_.Lead)-$($_.Trail)]" }) -join ' '), $d.Name, ($order0 -join ','))

    Say '== D4: a strip dropped over the middle of a card does nothing'
    $card = @($rows | Where-Object Visible)[0]
    Drag-Strip $top $px $midY ($card.Left + [int](($card.Right - $card.Left) / 2)) $midY
    $order4 = Get-LeafOrder
    Assert (($order4 -join ',') -eq ($order0 -join ',')) "D4: the tree order is unchanged ($($order4 -join ','))"
    Assert (@(Get-Panes $top).Count -eq 4) "D4: still four panes ($(@(Get-Panes $top).Count))"
    $focus4 = Focused-Pane-Name
    Assert ($focus4 -eq $focus0) "D4: a press that travelled is not a click - focus stays on '$focus0' ('$focus4')"

    Say '== D5: a strip dropped in a gap of its row moves there'
    # The slots are the gaps between the OTHER items, plus the two ends; the
    # one where the strip already is changes nothing. Take an inner gap that
    # is not that one.
    $others = @($rows | Where-Object { $_.Hwnd -ne $d.Hwnd })
    $own = [array]::IndexOf(@($rows | ForEach-Object { $_.Hwnd }), $d.Hwnd)
    $k = if ($own -ne 1) { 1 } else { 2 }
    $gapX = [int](($others[$k - 1].Left + $others[$k - 1].StripW + $others[$k].Left) / 2)
    $expect = @($others[0..($k - 1)] | ForEach-Object { $_.Name }) + @($d.Name) + @($others[$k..($others.Count - 1)] | ForEach-Object { $_.Name })
    Say ("      drop at x={0} (between {1} and {2}); expect {3}" -f $gapX, $others[$k - 1].Name, $others[$k].Name, ($expect -join ','))
    Drag-Strip $top $px $midY $gapX $midY
    $order5 = Get-LeafOrder
    Assert (($order5 -join ',') -eq ($expect -join ',')) "D5: $($d.Name) moved between $($others[$k - 1].Name) and $($others[$k].Name) (tree $($order5 -join ','))"
    $after5 = @(Get-Panes $top)
    Assert ($after5.Count -eq 4 -and @($after5 | Where-Object { $_.Hwnd -eq $d.Hwnd }).Count -eq 1) "D5: the same four panes, $($d.Name) still its own window ($($after5.Count))"

    Say '== D6: a strip dropped at a screen edge tiles a window of its own'
    $rows = Get-StripRow $top $nameOf
    $d = @($rows | Where-Object { -not $_.Visible })[0]
    if ($null -eq $d) { Write-TestAssertedNothing -Reason 'no pane was tucked after D5' }
    $wa = Get-TestWorkArea
    $midY = $d.Top + [int](($d.Bottom - $d.Top) / 2)
    $before6 = @(Get-Panes $top | ForEach-Object { $_.Hwnd })
    Say ("      row: {0}; dragging {1}'s strip; tree {2}" -f (($rows | ForEach-Object { "$($_.Name)[$($_.Lead)-$($_.Trail)$(if (-not $_.Visible) { ' tucked' })]" }) -join ' '), $d.Name, ((Get-LeafOrder) -join ','))
    Drag-Strip $top ($d.Left + [int]($d.StripW / 2)) $midY ($wa.Right - 3) $midY
    $deadline = (Get-Date).AddSeconds(8)
    do {
        $tops = @(Get-TestWindows -ProcessId $app.Pid -Class 'GhozttyWindow')
        if ($tops.Count -ge 2) { break }
        Start-Sleep -Milliseconds 300
    } while ((Get-Date) -lt $deadline)
    Assert ($tops.Count -eq 2) "D6: a second window opened ($($tops.Count))"
    $new = @($tops | Where-Object { $_.Hwnd -ne [int64]$top })[0]
    if ($new) {
        $half = $wa.Left + [int]($wa.Width / 2)
        Say ("      new window {0}-{1}; work area {2}-{3}" -f $new.Left, $new.Right, $wa.Left, $wa.Right)
        $tol = Get-TestChromeDip -Dip 12 -Scale $script:scale
        Assert ([math]::Abs($new.Left - $half) -le $tol -and [math]::Abs($new.Right - $wa.Right) -le $tol) "D6: it covers the right half of the screen ($($new.Left)-$($new.Right) vs $half-$($wa.Right))"
        $moved = @(Get-TestChildWindows -Window ([IntPtr]$new.Hwnd) -Class 'GhozttyTerminal')
        # Name what DID arrive: a pane that was already there (the wrong strip
        # was taken) reads differently from a terminal nobody had before (the
        # drop re-created the pane instead of moving it).
        $got = @($moved | ForEach-Object {
            $h = $_.Hwnd
            if ($nameOf.ContainsKey($h)) { $nameOf[$h] } elseif ($before6 -contains $h) { "unnamed $h" } else { "NEW $h" }
        }) -join ','
        Assert ($moved.Count -eq 1 -and $moved[0].Hwnd -eq $d.Hwnd) "D6: it holds the dragged pane $($d.Name), the same window ($($moved.Count): $got)"
        Assert (@(Get-Panes $top).Count -eq 3) "D6: three panes stay behind ($(@(Get-Panes $top).Count))"
    }

    Complete-TestBody
} catch {
    $script:fail++
    Say "FAIL  script terminated: $($_.Exception.Message)"
    Say "      at $($_.InvocationInfo.ScriptLineNumber): $($_.InvocationInfo.Line.Trim())"
} finally {
    Say '== cleanup'
    foreach ($r in @($script:GhozttyTestDesktopLaunches)) { if ($r) { $r.Killed = $true } }
    Remove-TestDesktop
    Stop-RepoInstances
    $env:LOCALAPPDATA = $savedLocalAppData
    if ($null -ne $savedAgentBin) { $env:GHOSTTY_LOCAL_AGENT_BIN = $savedAgentBin }
    else { Remove-Item env:GHOSTTY_LOCAL_AGENT_BIN -ErrorAction SilentlyContinue }
    $env:GHOZTTY_PIPE_SUFFIX = $savedPipe
    if ($null -ne $savedCompChrome) { $env:GHOZTTY_COMP_CHROME = $savedCompChrome }
    else { Remove-Item env:GHOZTTY_COMP_CHROME -ErrorAction SilentlyContinue }
    if ($null -ne $savedPaintProbe) { $env:GHOZTTY_PAINT_PROBE = $savedPaintProbe }
    else { Remove-Item env:GHOZTTY_PAINT_PROBE -ErrorAction SilentlyContinue }
    if ($script:fail -eq 0) { Remove-Item -Recurse -Force $root -ErrorAction SilentlyContinue }
    else { Say "artifacts preserved at $root" }
}

$fgSeen = @(Stop-TestForegroundWatch)
if (-not $Interactive -and $env:GHOZTTY_TEST_INTERACTIVE -ne '1') {
    $launched = @(Get-TestLaunchedPids)
    Assert ($fgSeen.Count -gt 0) 'Z1 the foreground watcher actually sampled (negative control)'
    $leaked = @($launched | Where-Object { $fgSeen -contains $_ })
    Assert ($leaked.Count -eq 0) 'Z2 no test-desktop app ever became foreground on the interactive desktop'
}

if ($script:fail -eq 0 -and -not $NegativeControl -and $PaneStyle -eq 'flat') {
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $repo 'scripts\guard-due.ps1') `
        update -Guard pane-stack-strip -Repo $repo 2>&1 | ForEach-Object { Say "  $_" }
}

Say ''
Write-TestVerdict -Label 'T2109 PANE STACK STRIP' -Pass $script:pass -Fail $script:fail
