# T2291 acceptance: collapsing or expanding the pane sidebar glides (Mac
# 543489bca). On Mac the grid's cards glide over from where they were, each
# terminal resized once after the motion, while the sidebar's width animates
# on the same curve and the rail and panel crossfade in it. It used to snap.
#
# Layout: the first pane P, then `+split right` -> s1, flat pane style, a
# window wide enough for the panel. Both motions are stretched so a sample can
# land mid-glide: the column to 2 s (`GHOZTTY_SIDEBAR_COLUMN_MS`), the grid's
# glide to about the same (`GHOZTTY_STACK_SLIDE_MS`). What it checks:
#
#   1. At rest: the 76 DIP rail, the grid right after it.
#   2. The toggle expands: part-way through, the column is wider than the rail
#      and narrower than the panel, and s1 is on its way over - right of where
#      it was, short of where it goes - at the width it had (its terminal is
#      not resized mid-glide). The log names both motions. Once over: the
#      panel's width, s1 at its new slot and new width.
#   3. The toggle collapses: the same in reverse - the column part-way between
#      panel and rail, s1 on its way back at the width it had.
#   4. ctrl+shift+s hides the sidebar: the grid still glides over (log), and
#      the column itself just goes - Mac's hidden mode has no column to animate.
#   2/3 also: the gutter between the column's edge and the grid's first pane
#      is the same mid-glide as at rest (T2406, Mac 7e2d0a9da: the column
#      follows the grid's glide, one motion). And each draws the frame it
#      goes to once (`drawn=1` on its landing, T2403), composing every frame
#      after from that - drawn every frame, the glide dropped frames at 120 Hz.
#   5. T2401: the rail's edge pulled out, then pushed back in, with pointer
#      moves flooding in for longer than the glide (the user's drag): each
#      step its glide takes is painted (frames= vs steps=). The user's own
#      log read frames=0 for every collapse - the repaint never came.
#   6. T2417 (Mac 7e2d0a9da): with five panes, P is a blade at the grid's
#      leading edge; expanding moves that edge, and the blade is drawn at 2+
#      places on the way (`stack strip glide` oracle) while P's pane stays
#      hidden. It used to jump the whole shift in one frame.
#
# Runs on a BACKGROUND desktop (lib\TestDesktop.ps1) and never takes the
# user's foreground - asserted by the foreground watcher, not assumed.
# -NegativeControl runs with both motions at 0 ms (a snap) and MUST fail.
#
#   7. -Tree (T2827): in the composition pane tree the column's glide is the
#      compositor's - the log names its declaration, and the column's window
#      holds one width the whole way (the rail's: an expand leaves it, a
#      collapse shrinks it at once) while a visual over it draws the glide,
#      landing at the new width. Sections 2-6 are the stepped glide's and are
#      not run there. -Tree with GHOZTTY_GLIDE_DECLARE=0 is its negative
#      control and MUST fail.
#   8. -Tree -OwnClock (T2856): the column eases on its own clock, not the grid's
#      glide (GHOZTTY_DEBUG_SIDEBAR_COLUMN_OWN_CLOCK=1) - and that glide is the
#      compositor's too: declared motion=ease, held under the visual, landed
#      declared. Under GHOZTTY_GLIDE_DECLARE=0 it MUST fail.
#
#   2/3 also (T4410, Mac 5d120b9f1d): each pane header follows its card
#      through the glide - laid again at the card's place on the way, not
#      left where the glide started until it landed (with every pane declared
#      to the compositor the glide's ticks went quiet and laid nothing), and
#      across the card as drawn, not the wider pane held under it (expanding).
#      Oracle: the debug `pane header glide band= card= pane=` line.
#      -HeaderQuietControl (GHOZTTY_TEST_HEADER_QUIET=1, the glide quiet
#      under the headers again) is its negative control and MUST fail.
#
#   powershell -NoProfile -File test\win32\pane-sidebar-glide.ps1 [-Tree [-OwnClock]] [-HeaderQuietControl]
# @timing-sensitive
param(
    # This checkout's build, wherever it sits (T2860): lane B's tree grades
    # lane B's exe on a direct run instead of being refused by the T1996 guard.
    [string]$Exe = (Join-Path (Split-Path -Parent (Split-Path -Parent $PSScriptRoot)) 'zig-out\bin\ghoztty.exe'),
    [switch]$NegativeControl,
    [switch]$Interactive,
    [switch]$Tree,
    [switch]$OwnClock,
    [switch]$HeaderQuietControl
)

$ErrorActionPreference = 'Continue'
$script:failures = 0
$script:passes = 0
$tmp = Join-Path $env:TEMP "ghoztty-t2291-$PID"
New-Item -ItemType Directory -Force $tmp | Out-Null
. (Join-Path $PSScriptRoot 'lib\TestScore.ps1')

function Assert($name, $cond) {
    if ($cond) { "  PASS $name"; $script:passes++ } else { "  FAIL $name"; $script:failures++ }
}
. (Join-Path $PSScriptRoot 'lib\CleanSlate.ps1')
. (Join-Path $PSScriptRoot 'lib\Isolation.ps1')
[void](Set-GhozttyTestIsolation -Tag 't2291')
. (Join-Path $PSScriptRoot 'lib\TestDesktop.ps1')
. (Join-Path $PSScriptRoot 'lib\ChromeGeometry.ps1')

$Cli = [System.IO.Path]::ChangeExtension($Exe, '.com')
if (-not (Test-Path $Cli)) { $Cli = $Exe }

function Invoke-Cli([string]$CliArgs) {
    cmd /c "`"$Cli`" $CliArgs > `"$tmp\out.txt`" 2> `"$tmp\err.txt`"" | Out-Null
    return $LASTEXITCODE
}

function Get-Panes($top) { @(Get-TestChildWindows -Window $top -Class 'GhozttyTerminal') }
function Get-Sidebar($top) { @(Get-TestChildWindows -Window $top -Class 'GhozttyPaneSidebar') | Select-Object -First 1 }
function Get-Pane($top, $h) { Get-Panes $top | Where-Object { $_.Hwnd -eq $h } | Select-Object -First 1 }
function Px([double]$Dip) { Get-TestChromeDip -Dip $Dip -Scale $script:scale }
# The expanded column (T2290): the rail's card at the panel's width, in the
# rail's own 12 DIP insets (flat style).
function PanelColumn([double]$Dip) { (Px 12) + (Px $Dip) + (Px 12) }
# The collapse/expand toggle (T2289): the same pixels in both modes.
function Get-ToggleCenter($sb) {
    $margin = Px 12; $card = Px 52; $tile = Px 28
    $inset = [int][math]::Truncate(($card - $tile) / 2)
    return @{ X = $sb.Left + $margin + $inset + [int]($tile / 2); Y = $sb.Top + $margin + $inset + [int]($tile / 2) }
}
# The expanded panel's edge band is the last grab width inside the column.
function Get-PanelEdgeX($sb) { $sb.Right - 2 }
function Click($top, $target, $pt) {
    return Send-TestMouse -Window $top -Target ([IntPtr]$target) -X $pt.X -Y $pt.Y -Action click
}
# Pointer moves posted back to back with the button held, alternating
# between two client x's, for `ms`, at 500 Hz - a gaming mouse's rate, and
# faster than the app drains them under the drag's layout, which is what
# kept the user's repaint from ever coming. Returns how many the queue
# accepted.
Add-Type -TypeDefinition @'
using System;
using System.Diagnostics;
using System.Runtime.InteropServices;
public static class T2401Flood {
    [DllImport("user32.dll")] static extern bool PostMessageW(IntPtr h, uint m, IntPtr w, IntPtr l);
    public static int Run(IntPtr h, int x1, int x2, int y, int ms) {
        var sw = Stopwatch.StartNew();
        int n = 0;
        long next = 0;
        while (sw.ElapsedMilliseconds < ms) {
            long t = sw.ElapsedTicks * 1000000L / Stopwatch.Frequency;
            if (t < next) continue;
            next = t + 2000;
            int x = (n % 2 == 0) ? x1 : x2;
            if (PostMessageW(h, 0x0200, (IntPtr)1, (IntPtr)(((y & 0xFFFF) << 16) | (x & 0xFFFF)))) n++;
        }
        return n;
    }
    // T2729: moves walking steadily from x1 to x2 over `ms` - a pull that keeps
    // going outward, so every move asks for a wider panel than the last.
    public static int Ramp(IntPtr h, int x1, int x2, int y, int ms) {
        var sw = Stopwatch.StartNew();
        int n = 0;
        long next = 0;
        while (sw.ElapsedMilliseconds < ms) {
            long t = sw.ElapsedTicks * 1000000L / Stopwatch.Frequency;
            if (t < next) continue;
            next = t + 2000;
            int x = x1 + (int)((long)(x2 - x1) * sw.ElapsedMilliseconds / ms);
            if (PostMessageW(h, 0x0200, (IntPtr)1, (IntPtr)(((y & 0xFFFF) << 16) | (x & 0xFFFF)))) n++;
        }
        return n;
    }
}
'@
# The log since `$From` once a column glide there has landed and the drag has
# let go (or `$Ms` ran out): the posted moves drain after the flood, so a
# fixed sleep reads too early.
#
# T2846: the drain is the app's, and posted moves are never coalesced the way
# a real mouse's are, so on a slow day 1300 of them took longer than 15 s. The
# push then pressed while the PULL was still being dragged: its own lines fell
# after the budget and the pull's late `edge drag end` was read as the push's.
# So the budget is generous, `$script:GlideWaitMs` says how long the drain
# took, and the caller asserts the drag let go before starting another one.
function Wait-GlideDone([int]$From, [int]$Ms) {
    $sw = [Diagnostics.Stopwatch]::StartNew()
    do {
        $l = New-LogLines $From
        $landed = @($l | Where-Object { $_ -match 'column glide done' }).Count -ge 1
        $let = @($l | Where-Object { $_ -match 'edge drag end' }).Count -ge 1
        if ($landed -and $let) {
            $script:GlideWaitMs = $sw.ElapsedMilliseconds
            Start-Sleep -Milliseconds 300; return New-LogLines $From
        }
        Start-Sleep -Milliseconds 200
    } while ($sw.ElapsedMilliseconds -lt $Ms)
    $script:GlideWaitMs = -1
    return New-LogLines $From
}
# T2406 (Mac 7e2d0a9da): the gutter between the column's drawn edge and the
# grid's leading pane, sampled six times mid-glide, against `$Rest` (at rest).
# One motion holds it at every frame; two easings side by side (the column on
# its own curve) drift tens of pixels apart. A sample can fall between the
# grid's step and the column's in one tick, so five of six must hold (2 px).
# T2420: each sample reads the two rects by handle, back to back, with the
# column read on BOTH sides of the pane: the app moves the grid first and the
# column after it in the same step, so a read landing inside that step sees
# the grid new and the column old. The second column read sees it caught up;
# a column on its own easing is tens of pixels off on both. Before this the
# two reads were each a whole child-window enumeration, and under a sweep's
# load the glide moved 3 px between them (gaps 0,3,0,0,3,1).
function Get-GutterSamples($top, $lead, [int]$Rest) {
    $gaps = @()
    $sbH = [IntPtr](Get-Sidebar $top).Hwnd
    $pH = [IntPtr]$lead
    for ($i = 0; $i -lt 6; $i++) {
        $c1 = Get-TestWindowRect -Window $sbH
        $p = Get-TestWindowRect -Window $pH
        $c2 = Get-TestWindowRect -Window $sbH
        if ($c1.Width -gt 0 -and $p.Width -gt 0) {
            $g1 = $p.Left - $c1.Right; $g2 = $p.Left - $c2.Right
            $gaps += $(if ([math]::Abs($g2 - $Rest) -lt [math]::Abs($g1 - $Rest)) { $g2 } else { $g1 })
        }
        Start-Sleep -Milliseconds 40
    }
    $held = @($gaps | Where-Object { [math]::Abs($_ - $Rest) -le 2 }).Count
    [pscustomobject]@{ Held = ($held -ge 5); Text = "gaps $($gaps -join ',') vs $Rest at rest, $held of 6 held" }
}

# Each `column glide done` line's painted frames and steps (T2401).
function Get-GlideFrames([string[]]$Lines) {
    foreach ($l in $Lines) {
        if ($l -match 'column glide done .*frames=(\d+) steps=(\d+)') { [pscustomobject]@{ Frames = [int]$Matches[1]; Steps = [int]$Matches[2] } }
    }
}
function Format-GlideFrames($Done) { ($Done | ForEach-Object { "$($_.Frames) of $($_.Steps) steps" }) -join ', ' }
# How many times each landed glide drew the frame it goes to (T2403): once,
# when it starts, and then only composed - drawn every frame it cost more
# than a 120 Hz period. "none" when no landing names it.
function Get-GlideDrawn([string[]]$Lines) {
    $d = @(foreach ($l in $Lines) { if ($l -match 'column glide done .*drawn=(\d+)') { $Matches[1] } })
    if ($d.Count -eq 0) { return 'none' }
    return ($d -join ',')
}
# One glide landed, it moved more than once, and every step but the last
# (which lands it, and paints as the plain column) was put on screen.
function Test-GlidePainted($Done) {
    if (@($Done).Count -ne 1) { return $false }
    $d = @($Done)[0]
    return ($d.Steps -ge 2 -and $d.Frames -ge $d.Steps - 1)
}
# T4410: the pane headers' paints through one glide (`pane header glide`
# lines): how many distinct places the headers were laid at, whether every
# band lay across its card (2 px), and - where the card is narrower than the
# pane held under it - whether the band followed the card rather than the pane.
function Get-HeaderGlide([string[]]$Lines) {
    $rows = @(foreach ($l in $Lines) {
            if ($l -match 'pane header glide band=(-?\d+)\.\.(-?\d+) card=(-?\d+)\.\.(-?\d+) pane=(-?\d+)\.\.(-?\d+)') {
                [pscustomobject]@{ BL = [int]$Matches[1]; BR = [int]$Matches[2]; CL = [int]$Matches[3]; CR = [int]$Matches[4]; PL = [int]$Matches[5]; PR = [int]$Matches[6] }
            }
        })
    $spans = @($rows | Where-Object { [math]::Abs($_.BL - $_.CL) -le 2 -and [math]::Abs($_.BR - $_.CR) -le 2 }).Count
    $held = @($rows | Where-Object { ($_.PR - $_.PL) -gt ($_.CR - $_.CL) + 4 })
    $heldOk = @($held | Where-Object { ($_.BR - $_.BL) -lt ($_.PR - $_.PL) - 4 }).Count
    [pscustomobject]@{
        Paints = $rows.Count
        Places = @($rows | ForEach-Object { $_.BL } | Select-Object -Unique).Count
        Spans = ($rows.Count -gt 0 -and $spans -eq $rows.Count)
        Held = $held.Count
        HeldOk = ($held.Count -gt 0 -and $heldOk -eq $held.Count)
        Text = "$($rows.Count) paints at $(@($rows | ForEach-Object { $_.BL } | Select-Object -Unique).Count) places, $spans across their card, $heldOk of $($held.Count) over a wider held pane at the card's width"
    }
}
function New-LogLines([int]$From) { @(Get-Content $errlog -ErrorAction SilentlyContinue | Select-Object -Skip $From) }
function Get-LogCount { @(Get-Content $errlog -ErrorAction SilentlyContinue).Count }

. (Join-Path $PSScriptRoot 'lib\Transcript.ps1')
$transcript = New-TestTranscript -Name 't2291'

$glideMs = if ($NegativeControl) { 0 } else { 2000 }
$savedColumn = $env:GHOZTTY_SIDEBAR_COLUMN_MS
$savedSlide = $env:GHOZTTY_STACK_SLIDE_MS
$env:GHOZTTY_SIDEBAR_COLUMN_MS = "$glideMs"
$env:GHOZTTY_STACK_SLIDE_MS = "$glideMs"
# The own-clock arm (T2856): the column eases on its own clock, which in use
# comes only when no grid glide is planned; a debug knob puts it there.
$savedOwn = $env:GHOZTTY_DEBUG_SIDEBAR_COLUMN_OWN_CLOCK
if ($OwnClock) { $env:GHOZTTY_DEBUG_SIDEBAR_COLUMN_OWN_CLOCK = '1' }
if ($OwnClock -and -not $Tree) { "  -OwnClock is an arm of -Tree"; exit 2 }
$savedHeaderQuiet = $env:GHOZTTY_TEST_HEADER_QUIET
if ($HeaderQuietControl) { $env:GHOZTTY_TEST_HEADER_QUIET = '1' }
$follows = if ($OwnClock) { 'false' } else { 'true' }
$motion = if ($OwnClock) { 'ease' } else { 'follow' }
# The composition pane tree (T2827's arm): the window's chrome host, its pane
# layer and the presenter that puts the panes on it.
$treeVars = 'GHOZTTY_COMP_PRESENT', 'GHOZTTY_COMP_CHROME', 'GHOZTTY_COMP_PANE_TREE'
$savedTree = @{}
if ($Tree) {
    foreach ($v in $treeVars) { $savedTree[$v] = [Environment]::GetEnvironmentVariable($v); [Environment]::SetEnvironmentVariable($v, '1') }
}

Start-TestForegroundWatch
$td = New-TestDesktop -Interactive:$Interactive
$launched = @()
$script:reachedEnd = $false
$script:scale = 1.0

& {
try {
    [void](Stop-RepoGhoztty -Exe $Exe -AppOnly -SettleMs 500)
    Assert-GhozttyPrivateEndpoint -Exe $Exe
    if ($NegativeControl) { "  NEGATIVE CONTROL: both motions at 0 ms (a snap) - this run MUST fail" }
    if ($HeaderQuietControl) { "  HEADER NEGATIVE CONTROL: the glide goes quiet under the pane headers (T4410) - this run MUST fail" }
    $errlog = Join-Path $tmp 'app-stderr.log'
    $app = Start-OnTestDesktop -Exe $Exe -StdErr $errlog -Arguments @('--session-persistence=false', '--macos-pane-style=flat')
    Start-Sleep -Seconds 3
    $top = Wait-TestWindow -ProcessId $app.Pid -Class 'GhozttyWindow'
    if ($top -eq [IntPtr]::Zero) { "  SETUP FAIL: top window not found"; $script:failures++; return }
    Assert "window is NOT enumerable on the interactive desktop" (-not (Test-TestDesktopLeak -ProcessId $app.Pid))
    $dpi = Get-TestWindowDpi -Window $top
    if ($dpi -gt 0) { $script:scale = $dpi / 96.0 }
    "  (window dpi $dpi, scale $($script:scale))"
    [void](Set-TestWindowSize -Window $top -Width (Px 1100) -Height (Px 700))
    Start-Sleep -Milliseconds 600

    $hP = (@(Get-Panes $top))[0].Hwnd
    [void](Invoke-Cli "+split --direction=right --name=s1")
    Start-Sleep -Milliseconds 900
    $h1 = (@(Get-Panes $top) | Where-Object { $_.Hwnd -ne $hP } | Select-Object -First 1).Hwnd
    Assert "setup: two visible panes" ((@(Get-Panes $top | Where-Object Visible)).Count -eq 2 -and $h1)

    "== 1: at rest, the rail and the grid beside it"
    $sb = Get-Sidebar $top
    Assert "the sidebar is up" ($null -ne $sb -and $sb.Visible)
    if ($null -eq $sb) { return }
    $railW = $sb.Width
    $panelW = PanelColumn 240
    Assert "it is the 76 DIP rail ($railW)" ([math]::Abs($railW - (Px 76)) -le 1)
    $s1Rail = Get-Pane $top $h1
    "  s1 at rest: left=$($s1Rail.Left) width=$($s1Rail.Width)"
    $gutter = (Get-Pane $top $hP).Left - $sb.Right
    "  the gutter between the column and P at rest: $gutter"

    if ($Tree) {
    "== 7: in the composition tree the column's glide is the compositor's (T2827; own clock=$([bool]$OwnClock), T2856)"
    foreach ($leg in @(
            @{ Name = 'expanding'; From = $railW; To = $panelW; Mode = 'expanded' },
            @{ Name = 'collapsing'; From = $panelW; To = $railW; Mode = 'mini' })) {
        $sb = Get-Sidebar $top
        $mark = Get-LogCount
        Assert "$($leg.Name): toggle click delivered" (Click $top $sb.Hwnd (Get-ToggleCenter $sb))
        Start-Sleep -Milliseconds 250
        $widths = @()
        for ($i = 0; $i -lt 6; $i++) {
            $c = Get-Sidebar $top
            if ($null -ne $c) { $widths += $c.Width }
            Start-Sleep -Milliseconds 120
        }
        Start-Sleep -Milliseconds 2400
        $new = New-LogLines $mark
        $new | Where-Object { $_ -match 'pane sidebar column (glide|declared|undeclared|redeclared)' } | ForEach-Object { "    log: $_" }
        $sb = Get-Sidebar $top
        Assert "$($leg.Name): the column's glide ran ($($leg.From) -> $($leg.To))" (@($new | Where-Object { $_ -match "pane sidebar column glide $($leg.Mode) from=$($leg.From) to=$($leg.To) .*follows_grid=$follows" }).Count -eq 1)
        Assert "...and was declared to the compositor, toward $($leg.To) (log)" (@($new | Where-Object { $_ -match "pane sidebar column declared from=\d+ to=$($leg.To) .*motion=$motion" }).Count -eq 1)
        Assert "...and its landing did not move (no undeclare)" (@($new | Where-Object { $_ -match 'pane sidebar column undeclared' }).Count -eq 0)
        # Held where it was when the glide was declared, or shrunk at once to
        # where it goes - the narrower: never wider than the visual's start.
        $declFrom = @($new | ForEach-Object { if ($_ -match 'pane sidebar column declared from=(\d+) ') { [int]$Matches[1] } }) | Select-Object -First 1
        $hold = if ($null -ne $declFrom) { [math]::Min($declFrom, $leg.To) } else { -1 }
        Assert "...the column's window held one width mid-glide, under the visual ($($widths -join ',') vs $hold, the narrower of $declFrom and $($leg.To))" ($widths.Count -eq 6 -and @($widths | Where-Object { $_ -ne $hold }).Count -eq 0)
        Assert "...it landed declared (log)" (@($new | Where-Object { $_ -match "pane sidebar column glide done width=$($leg.To) .*declared=true" }).Count -eq 1)
        Assert "...at its new width ($($sb.Width) vs $($leg.To))" ($null -ne $sb -and [math]::Abs($sb.Width - $leg.To) -le 1)
    }
    }
    if (-not $Tree) {
    "== 2: expanding glides"
    $mark = Get-LogCount
    Assert "toggle click delivered" (Click $top $sb.Hwnd (Get-ToggleCenter $sb))
    Start-Sleep -Milliseconds 350
    $midSb = Get-Sidebar $top
    $midS1 = Get-Pane $top $h1
    "  mid-glide: column=$($midSb.Width) s1 left=$($midS1.Left) width=$($midS1.Width)"
    Assert "part-way, the column is wider than the rail and narrower than the panel ($railW < $($midSb.Width) < $panelW)" ($midSb.Width -gt $railW + 1 -and $midSb.Width -lt $panelW - 1)
    $g = Get-GutterSamples $top $hP $gutter
    Assert "the column's edge follows the grid's, the gutter held mid-glide (T2406; $($g.Text))" ($g.Held)
    Start-Sleep -Milliseconds 2600
    $new = New-LogLines $mark
    $sb = Get-Sidebar $top
    $s1Panel = Get-Pane $top $h1
    "  landed: column=$($sb.Width) s1 left=$($s1Panel.Left) width=$($s1Panel.Width)"
    Assert "s1 was on its way over: right of where it was, short of where it went ($($s1Rail.Left) < $($midS1.Left) < $($s1Panel.Left))" ($midS1.Left -gt $s1Rail.Left -and $midS1.Left -lt $s1Panel.Left)
    Assert "...at the width it had, its terminal not resized mid-glide ($($midS1.Width) vs $($s1Rail.Width))" ($midS1.Width -eq $s1Rail.Width)
    Assert "once over, the column is the panel ($($sb.Width) vs $panelW)" ([math]::Abs($sb.Width - $panelW) -le 1)
    Assert "...and s1 took its narrower slot ($($s1Panel.Width) < $($s1Rail.Width))" ($s1Panel.Width -lt $s1Rail.Width)
    Assert "the log names the column's glide (rail -> panel)" (@($new | Where-Object { $_ -match "pane sidebar column glide expanded from=$railW to=$panelW ms=$glideMs" }).Count -eq 1)
    Assert "...and the grid's (both cards)" (@($new | Where-Object { $_ -match 'pane grid glides for the sidebar column: cards=2' }).Count -ge 1)
    Assert "...and the column's landing" (@($new | Where-Object { $_ -match "pane sidebar column glide done width=$panelW" }).Count -eq 1)
    Assert "...which drew the panel once, not once a frame (T2403; $(Get-GlideDrawn $new))" ((Get-GlideDrawn $new) -eq '1')
    $hg = Get-HeaderGlide $new
    Assert "the pane headers were laid again at their cards on the way, not held where the glide started (T4410; $($hg.Text))" ($hg.Places -ge 12)
    Assert "...each across its card as drawn (T4410)" ($hg.Spans)
    Assert "...and at the card's width over the wider pane held under it, not the pane's (T4410, Mac 5d120b9f1d)" ($hg.HeldOk)

    "== 3: collapsing glides back"
    $mark = Get-LogCount
    Assert "toggle click delivered" (Click $top $sb.Hwnd (Get-ToggleCenter $sb))
    Start-Sleep -Milliseconds 350
    $midSb = Get-Sidebar $top
    $midS1 = Get-Pane $top $h1
    "  mid-glide: column=$($midSb.Width) s1 left=$($midS1.Left) width=$($midS1.Width)"
    Assert "part-way, the column is narrower than the panel and wider than the rail ($railW < $($midSb.Width) < $panelW)" ($midSb.Width -gt $railW + 1 -and $midSb.Width -lt $panelW - 1)
    $g = Get-GutterSamples $top $hP $gutter
    Assert "the column's edge follows the grid's back, the gutter held mid-glide (T2406; $($g.Text))" ($g.Held)
    Start-Sleep -Milliseconds 2600
    $new = New-LogLines $mark
    $sb = Get-Sidebar $top
    $s1Back = Get-Pane $top $h1
    "  landed: column=$($sb.Width) s1 left=$($s1Back.Left) width=$($s1Back.Width)"
    Assert "s1 was on its way back: left of the panel's slot, right of the rail's ($($s1Back.Left) < $($midS1.Left) < $($s1Panel.Left))" ($midS1.Left -lt $s1Panel.Left -and $midS1.Left -gt $s1Back.Left)
    Assert "...at the width it had ($($midS1.Width) vs $($s1Panel.Width))" ($midS1.Width -eq $s1Panel.Width)
    Assert "once over, the rail again ($($sb.Width))" ([math]::Abs($sb.Width - $railW) -le 1)
    Assert "...and s1 back in its slot (left $($s1Back.Left) vs $($s1Rail.Left), width $($s1Back.Width) vs $($s1Rail.Width))" ($s1Back.Left -eq $s1Rail.Left -and $s1Back.Width -eq $s1Rail.Width)
    Assert "the log names the column's glide (panel -> rail)" (@($new | Where-Object { $_ -match "pane sidebar column glide mini from=$panelW to=$railW ms=$glideMs" }).Count -eq 1)
    Assert "...and the grid's" (@($new | Where-Object { $_ -match 'pane grid glides for the sidebar column: cards=2' }).Count -ge 1)
    Assert "...and drew the rail once, not once a frame (T2403; $(Get-GlideDrawn $new))" ((Get-GlideDrawn $new) -eq '1')
    $hg = Get-HeaderGlide $new
    Assert "the pane headers followed their cards back, laid on the way (T4410; $($hg.Text))" ($hg.Places -ge 12)
    Assert "...each across its card as drawn (T4410)" ($hg.Spans)

    "== 4: hiding glides the grid; the column just goes"
    $mark = Get-LogCount
    Assert "focus P for the chord" (Focus-TestWindow -Window $top -Child ([IntPtr]$hP))
    Assert "ctrl+shift+s delivered" (Send-TestKeys -Window $top -Target ([IntPtr]$hP) -Modifiers ctrl,shift -Key S)
    Start-Sleep -Milliseconds 2800
    $new = New-LogLines $mark
    $sb = Get-Sidebar $top
    Assert "the sidebar is hidden" ($null -eq $sb -or -not $sb.Visible)
    Assert "the grid glided over (log)" (@($new | Where-Object { $_ -match 'pane grid glides for the sidebar column: cards=2' }).Count -ge 1)
    Assert "...and no column glide ran (log)" (@($new | Where-Object { $_ -match 'pane sidebar column glide ' }).Count -eq 0)
    [void](Send-TestKeys -Window $top -Target ([IntPtr]$hP) -Modifiers ctrl,shift -Key S)
    Start-Sleep -Milliseconds 2800
    $sb = Get-Sidebar $top
    Assert "shown again, the rail" ($null -ne $sb -and $sb.Visible -and [math]::Abs($sb.Width - $railW) -le 1)
    $s1End = Get-Pane $top $h1
    Assert "...and s1 back in its slot (left $($s1End.Left) vs $($s1Rail.Left))" ($s1End.Left -eq $s1Rail.Left -and $s1End.Width -eq $s1Rail.Width)

    "== 5: an edge drag's glide is painted while the pointer keeps moving (T2401)"
    # The user's gesture: pull the rail's gutter out, keep moving, push it back
    # in. Their log had every collapse end with frames=0 - the moves kept the
    # queue busy, so the low-priority repaint never came. The moves are
    # flooded here for longer than the glide; each glide must report frames.
    $sb = Get-Sidebar $top
    $ey = $sb.Top + (Px 300)
    $ex = $sb.Right - (Px 6)
    $mark = Get-LogCount
    Assert "the rail's gutter took the press" (Send-TestMouse -Window $top -Target ([IntPtr]$sb.Hwnd) -X $ex -Y $ey -Action down)
    $cx = $ex - $sb.Left; $cy = $ey - $sb.Top
    $posted = [T2401Flood]::Run($sb.Hwnd, $cx + (Px 150), $cx + (Px 170), $cy, $glideMs + 600)
    [void](Send-TestMouse -Window $top -Target ([IntPtr]$sb.Hwnd) -X ($ex + (Px 170)) -Y $ey -Action up)
    $new = Wait-GlideDone $mark 45000
    "  pulled out under $posted posted moves (drained in $($script:GlideWaitMs) ms; -1 = not within 45 s)"
    $new | Where-Object { $_ -match 'column glide|expanded=' } | ForEach-Object { "    log: $_" }
    $done = @(Get-GlideFrames $new)
    Assert "the pull expanded it (log)" (@($new | Where-Object { $_ -match 'pane sidebar expanded=true cause=edge drag' }).Count -ge 1)
    Assert "...and every step its glide took was painted while the moves kept coming ($(Format-GlideFrames $done))" (Test-GlidePainted $done)
    # T2846: the push must not press until the pull has let go, or its lines
    # and the pull's interleave and the push is scored on the pull's release.
    Assert "...and the pull's drag let go before the push presses (log 'edge drag end')" (@($new | Where-Object { $_ -match 'edge drag end' }).Count -ge 1)
    $sb = Get-Sidebar $top
    $px = Get-PanelEdgeX $sb
    $mark = Get-LogCount
    Assert "the panel's edge took the press" (Send-TestMouse -Window $top -Target ([IntPtr]$sb.Hwnd) -X $px -Y $ey -Action down)
    $cx = $px - $sb.Left
    $posted = [T2401Flood]::Run($sb.Hwnd, $cx - (Px 130), $cx - (Px 140), $cy, $glideMs + 600)
    [void](Send-TestMouse -Window $top -Target ([IntPtr]$sb.Hwnd) -X ($px - (Px 140)) -Y $ey -Action up)
    $new = Wait-GlideDone $mark 45000
    "  pushed in under $posted posted moves (drained in $($script:GlideWaitMs) ms; -1 = not within 45 s)"
    $new | Where-Object { $_ -match 'column glide|expanded=' } | ForEach-Object { "    log: $_" }
    $done = @(Get-GlideFrames $new)
    Assert "the push tucked it into the rail (log)" (@($new | Where-Object { $_ -match 'pane sidebar expanded=false cause=edge drag' }).Count -ge 1)
    Assert "...and every step its glide took was painted while the moves kept coming ($(Format-GlideFrames $done))" (Test-GlidePainted $done)

    "== 5b: a pull that keeps going outward mid-glide redraws the panel a few times, not every move (T2729)"
    # Every move of this pull asks for a wider panel than the last, so the
    # frame the glide keeps is outgrown on every move unless it was drawn
    # with room to spare. Drawn per move, the glide paid a whole panel paint
    # on most of its frames.
    $sb = Get-Sidebar $top
    $ex = $sb.Right - (Px 6)
    $mark = Get-LogCount
    Assert "the rail's gutter took the press" (Send-TestMouse -Window $top -Target ([IntPtr]$sb.Hwnd) -X $ex -Y $ey -Action down)
    $cx = $ex - $sb.Left
    $posted = [T2401Flood]::Ramp($sb.Hwnd, $cx + (Px 150), $cx + (Px 330), $cy, $glideMs + 600)
    [void](Send-TestMouse -Window $top -Target ([IntPtr]$sb.Hwnd) -X ($ex + (Px 330)) -Y $ey -Action up)
    $new = Wait-GlideDone $mark 45000
    "  pulled out steadily under $posted posted moves (drained in $($script:GlideWaitMs) ms; -1 = not within 45 s)"
    $new | Where-Object { $_ -match 'column glide|expanded=' } | ForEach-Object { "    log: $_" }
    $done = @(Get-GlideFrames $new)
    $drawn = Get-GlideDrawn $new
    $paintMax = @(foreach ($l in $new) { if ($l -match 'column glide done .*paint_max_us=(\d+)') { [int]$Matches[1] } })
    "  drawn=$drawn paint_max_us=$($paintMax -join ',')"
    Assert "the steady pull expanded it (log)" (@($new | Where-Object { $_ -match 'pane sidebar expanded=true cause=edge drag' }).Count -ge 1)
    Assert "...every step of its glide was painted ($(Format-GlideFrames $done))" (Test-GlidePainted $done)
    Assert "...and the panel it glides to was drawn at most 4 times, not on every move (drawn=$drawn)" ($drawn -match '^\d+$' -and [int]$drawn -le 4)
    # Back to the rail, which the sections below start from.
    $sb = Get-Sidebar $top
    $px = Get-PanelEdgeX $sb
    $mark = Get-LogCount
    [void](Send-TestMouse -Window $top -Target ([IntPtr]$sb.Hwnd) -X $px -Y $ey -Action down)
    $cx = $px - $sb.Left
    [void][T2401Flood]::Run($sb.Hwnd, $cx - (Px 330), $cx - (Px 340), $cy, $glideMs + 600)
    [void](Send-TestMouse -Window $top -Target ([IntPtr]$sb.Hwnd) -X ($px - (Px 340)) -Y $ey -Action up)
    $new = Wait-GlideDone $mark 45000
    Assert "...and a push tucked it back into the rail (log)" (@($new | Where-Object { $_ -match 'pane sidebar expanded=false cause=edge drag' }).Count -ge 1)

    "== 6: a blade that stays a blade glides with the grid (T2417, Mac 7e2d0a9da)"
    # Five panes do not fit beside the rail, so P (the far end from the
    # focused newest pane) is tucked into a blade at the grid's leading edge.
    # Expanding moves that edge: the blade must pass through places between,
    # not jump, and P's pane must stay hidden behind it the whole way.
    $prev = 's1'
    foreach ($n in 's2', 's3', 's4') {
        [void](Invoke-Cli "+split --pane=$prev --direction=right --name=$n")
        Start-Sleep -Milliseconds 900
        $prev = $n
    }
    Start-Sleep -Milliseconds 600
    # Focus the far end, so the run sits there and the blade at the other.
    $last = @(Get-Panes $top | Sort-Object Left | Select-Object -Last 1)
    if ($last) { [void](Focus-TestWindow -Window $top -Child ([IntPtr]$last[0].Hwnd)) }
    Start-Sleep -Milliseconds 900
    "  panes: " + ((@(Get-Panes $top) | Sort-Object Left | ForEach-Object { "$(if ($_.Hwnd -eq $hP) {'P'} else {'s'})@$($_.Left)+$($_.Width)$(if (-not $_.Visible) {'(hidden)'})" }) -join ' ')
    $pRest = Get-Pane $top $hP
    $setupOk = ($null -ne $pRest -and -not $pRest.Visible)
    Assert "setup: with five panes beside the rail, P is tucked into a blade" $setupOk
    if ($setupOk) {
        $sb = Get-Sidebar $top
        $mark = Get-LogCount
        Assert "toggle click delivered" (Click $top $sb.Hwnd (Get-ToggleCenter $sb))
        $pSeen = 0
        $sw = [Diagnostics.Stopwatch]::StartNew()
        while ($sw.ElapsedMilliseconds -lt $glideMs + 800) {
            $p = Get-Pane $top $hP
            if ($p -and $p.Visible) { $pSeen++ }
            Start-Sleep -Milliseconds 40
        }
        $new = New-LogLines $mark
        $gl = @($new | Where-Object { $_ -match 'pane grid glides for the sidebar column: cards=\d+ strips=(\d+)' } | Select-Object -First 1)
        "  log: $gl"
        $lefts = @($new | ForEach-Object { if ($_ -match 'stack strip glide left=(-?\d+) ') { [int]$Matches[1] } } | Sort-Object -Unique)
        "  blade drawn at left: $($lefts -join ', ')"
        Assert "the grid's glide carries a moving blade (log strips>=1)" ($gl.Count -eq 1 -and $gl[0] -match 'strips=[1-9]')
        Assert "the blade is drawn at $($lefts.Count) places on its way (need 2+): it glides, not jumps" ($lefts.Count -ge 2)
        Assert "P's pane stays hidden behind its blade throughout ($pSeen samples on show)" ($pSeen -eq 0)
    }
    } # -not $Tree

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

if ($null -ne $savedColumn) { $env:GHOZTTY_SIDEBAR_COLUMN_MS = $savedColumn }
else { Remove-Item env:GHOZTTY_SIDEBAR_COLUMN_MS -ErrorAction SilentlyContinue }
if ($null -ne $savedSlide) { $env:GHOZTTY_STACK_SLIDE_MS = $savedSlide }
else { Remove-Item env:GHOZTTY_STACK_SLIDE_MS -ErrorAction SilentlyContinue }
foreach ($v in $savedTree.Keys) { [Environment]::SetEnvironmentVariable($v, $savedTree[$v]) }
[Environment]::SetEnvironmentVariable('GHOZTTY_DEBUG_SIDEBAR_COLUMN_OWN_CLOCK', $savedOwn)
[Environment]::SetEnvironmentVariable('GHOZTTY_TEST_HEADER_QUIET', $savedHeaderQuiet)

Complete-TestBody  # T1039: the run reached the end of its body

if ($script:failures -eq 0 -and -not $NegativeControl -and -not $Tree -and -not $HeaderQuietControl) {
    $repo = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $repo 'scripts\guard-due.ps1') `
        update -Guard pane-sidebar-glide -Repo $repo 2>&1 | ForEach-Object { "  $_" }
}

""
exit (Complete-TestTranscript -Name 't2291' -Path $transcript `
        -Label 'T2291 ACCEPTANCE' -Pass $script:passes -Fail $script:failures).Code
