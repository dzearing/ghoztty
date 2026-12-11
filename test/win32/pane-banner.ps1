# @timing-sensitive - its collapse/expand checks sample animation frames (T149/T833/T677/T2252), and box load from scripts beside it left 0 intermediate frames on T2756's due run while it passed alone, so it runs with nothing beside it (scripts/acceptance-parallel.ps1, T1960) - and since it went red that way even running alone under another lane's load, 6f2 retries a starved toggle pair (T2923).
# T35/T91 acceptance: sticky pane banner — `+set-banner` IPC, OSC 7778,
# banner overlay strip on the glass, `+list` additive `banner` field, the
# ctrl+shift+b "Set Pane Banner" editor dialog, and the T91 markdown
# parity blocks (headings, rules, tables, native checkboxes, collapse).
#
# T217 batch 8: runs on the BACKGROUND test desktop (lib\TestDesktop.ps1), so
# it never steals the user's foreground.
#
# Oracles:
#   - `+list --json` panes carry an additive `banner` field with the raw
#     markdown source when set (absent otherwise).
#   - A visible GhozttyBannerOverlay popup is glued ABOVE the pane (its
#     bottom meets the pane HWND's top — T101: the strip band is reserved
#     by the window layout, so the grid starts below the banner, never
#     under it) and spans the pane width; its height grows with `\n` line
#     breaks (capped at 10 display lines). Setting/clearing/collapsing a
#     banner moves the pane top by exactly the strip height.
#   - A pixel probe inside the strip reads the card wash rather than the dark
#     pane background while the banner is up (proves the strip reaches the
#     glass, not just the data model).
#   - T131 (glass card): the banner is a FLOATING CARD, not a full-width
#     strip. The band's own corners read the pane background EXACTLY (the
#     card is inset by a uniform margin and nothing behind the band bleeds
#     through — that see-through was the "text scrolls behind the banner"
#     report), the card interior is the Mac wash `white @ 6%` over the pane
#     background, an elevation shadow darkens the band just under the card,
#     and the popup is fully OPAQUE.
#   - A heading is taller than a plain line; an `---` rule line is thinner
#     than a text line; a pipe table renders 3 display rows from 4 source
#     lines (the separator row never renders).
#   - A checked task-list box paints real green pixels (native box), not
#     a plaintext glyph.
#   - A multi-line banner collapses to a first-line sliver on click and
#     expands back on a second click — and every animated frame of BOTH
#     directions is really painted, so an expand never leaves a stale
#     half-open card sitting in the band (T833).
#   - T165 (link affordance): a link's underline is DOTTED at rest and goes
#     SOLID under the pointer (measured as ink-over-span on the rule's own
#     row, so it needs no pixel constant); a right-click on a link opens the
#     Mac-parity action menu with the left-click default as its first row;
#     and Ctrl+click really opens a viewer side pane, read back from
#     `+list --json` rather than from a pixel.
#   - T758 (the cwd follows the pane): ONE banner carrying a dot-relative
#     path, clicked from two different directories, opens the file in the
#     directory the pane is in NOW — and an absolute one is byte-identical
#     across the same `cd`, without even re-parsing.
#   - OSC 7778 emitted from inside the pane round-trips into +list.
#   - The editor dialog (GhozttyBannerDialog) opens on ctrl+shift+b, is modal
#     over its window, arrives prefilled and selected, commits on ctrl+enter,
#     cancels on Escape.
#
# CAPTURE, on the test desktop: every pixel probe here reads the BANNER
# OVERLAY's own GDI chrome, which is the half of the CAPTURE LIMIT that
# migrates — PrintWindow returns the real painted card (measured: 64 distinct
# colors, card wash 30,30,34, band corner 16,16,20, shadow 12,12,15). None of
# them touch the OpenGL terminal surface, which would come back a flat fill.
# Each capture is still guarded with Get-TestDistinctColors: a window captured
# mid-paint is solid black, and black satisfies a "was anything drawn?" probe
# while proving nothing (T216).
#
# OPACITY, on the test desktop: the pre-migration oracle for "the card is
# fully opaque" was `composited screen pixel == own-DC pixel`, and there is no
# screen composite off the input desktop to compare against. It is replaced by
# the attribute that DECIDES the composite — GetLayeredWindowAttributes must
# report alpha 255 with LWA_ALPHA and no colour key — plus the unchanged
# band-corner probe, which is what a translucent strip actually failed.
# Relabelling a single capture as "composited == own" instead would have been
# a vacuous assertion (T217 batch 3).
#
# Only touches ghoztty processes running from this repo's zig-out*.
param(
    [string]$ExePath,
    [switch]$NegativeControl,
    [switch]$Interactive
)

# T351: the shared reset/kill helpers (Stop-RepoGhoztty). Dot-sourced HERE, ahead
# of any isolation setup, because it drops an inherited $GHOZTTY_IPC_SOCKET - a
# test never wants the caller pane's endpoint.
. (Join-Path $PSScriptRoot 'lib\CleanSlate.ps1')
$ErrorActionPreference = 'Continue'
$repo = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
$exe = Join-Path $repo 'zig-out\bin\ghoztty.exe'
if (-not (Test-Path $exe)) { $exe = 'D:\git\ghoztty\zig-out\bin\ghoztty.exe' }
if ($ExePath) { $exe = $ExePath }

# Isolate the IPC endpoint (inherited through CreateProcessW): an instance
# answering the shared pipe would let another run's windows into this one.
$env:GHOZTTY_PIPE_SUFFIX = "-bntest$PID"

# T2747: sections 1-12 measure the banner POPUP (GhozttyBannerOverlay) - its
# rect, its own GDI pixels through PrintWindow, messages sent to its HWND. On
# the composition present (GHOZTTY_COMP_PRESENT, T2514 makes it the default)
# the card is a child visual of the pane and the popup stays hidden, so every
# one of those probes reads "overlay not found" (measured 2026-11-06: 38 red,
# each one a missing popup, none a wrong card). The popup is still a shipped
# path - the fallback on any machine without GL/D3D interop (Mesa, WARP,
# Remote Desktop) - so the body pins it explicitly, and section 13 runs the
# same banner on the composition path, where the card's oracles are the
# app's own log lines (no capture route reaches a composition visual off the
# input desktop). comp-present.ps1 H/J/K cover that path's geometry, hover
# and clicks.
$env:GHOZTTY_COMP_PRESENT = '0'

. (Join-Path $PSScriptRoot 'lib\TestDesktop.ps1')
. (Join-Path $PSScriptRoot 'lib\TestScore.ps1')
# T782: byte-exact argv - the OSC 7778 one-liners below carry embedded quotes.
. (Join-Path $repo 'scripts\lib\NativeArgv.ps1')

$script:pass = 0
$script:fail = 0
$script:skipped = 0
$script:negReached = $false

# Write-Host, not the pipeline: a helper that asserts must never also return a
# value, or its return silently becomes an array (T217 batch 5).
#
# T2923: while `$script:trial` holds a list, an assertion is RECORDED there
# instead of counted - the collapse/expand section (6f2) runs a trial pass
# whose verdicts are replayed only if every one of them held.
$script:trial = $null
function Assert([bool]$cond, [string]$label) {
    if ($null -ne $script:trial) { [void]$script:trial.Add([pscustomobject]@{ Cond = $cond; Label = $label }); return }
    if ($cond) { $script:pass++; Write-Host "PASS  $label" }
    else { $script:fail++; Write-Host "FAIL  $label" -ForegroundColor Red }
}

# A section that could not run. Counted, not just printed: the guard stamp
# below is only written by a run that covered the WHOLE harness, and a skip
# that is invisible to the counter is exactly how a stamp gets written over
# code nothing measured.
function Note-Skip([string]$label) {
    $script:skipped++
    Write-Host "SKIP  $label"
}

function Stop-RepoInstances {
    # T351: one shared, path-exact kill (lib\CleanSlate.ps1) instead of a private
    # copy - the filter this replaced also matched a detached instance running from
    # zig-out-release (T53b), and every copy answered "does the agent go too" alone.
    [void](Stop-RepoGhoztty -Exe $exe -AppOnly -SettleMs 500)
}

function Get-Win($target) {
    $json = (& $exe +list --json 2>$null | Out-String).Trim()
    if (-not $json) { return $null }
    $data = ($json | ConvertFrom-Json).data
    foreach ($w in $data.windows) {
        if ($target -like 'id:*') { if ($w.id -eq $target.Substring(3)) { return $w } }
        elseif ($w.target -eq $target) { return $w }
    }
    return $null
}

function Get-Leaves($node) {
    if ($node.type -eq 'leaf') { return @($node.terminal) }
    return @(Get-Leaves $node.left) + @(Get-Leaves $node.right)
}

# Poll for a pane banner: window $target, leaf index $i, expected exact
# value (or 'NONE' for absent). Returns the observed value or '(absent)'.
function Wait-Banner($target, [int]$i, [string]$expect) {
    for ($t = 0; $t -lt 25; $t++) {
        $w = Get-Win $target
        if ($w) {
            $leaves = @(Get-Leaves $w.tabs[0].splits)
            if ($leaves.Count -gt $i) {
                $b = $leaves[$i].banner
                if ($expect -eq 'NONE' -and -not $b) { return '(absent)' }
                if ($b -ceq $expect) { return $b }
            }
        }
        Start-Sleep -Milliseconds 200
    }
    $w = Get-Win $target
    if ($w) {
        $leaves = @(Get-Leaves $w.tabs[0].splits)
        if ($leaves.Count -gt $i -and $leaves[$i].banner) { return $leaves[$i].banner }
    }
    return '(absent)'
}

# Live pane rect #$i of window $top, sorted top-then-left so the index is
# geometric (0 = topmost pane), or $null.
function Get-Pane([IntPtr]$top, [int]$i = 0) {
    $panes = @(Get-TestChildWindows -Window $top -Class 'GhozttyTerminal' |
        Where-Object { $_.Visible } | Sort-Object Top, Left)
    if ($panes.Count -le $i) { return $null }
    return $panes[$i]
}

# The banner overlay glued ABOVE live pane #$i (same left edge; overlay
# BOTTOM meets the pane's current top — T101 reserves the strip band above
# the terminal, so the grid starts below the banner, never under it), or
# $null. Queries the pane fresh: the pane top moves as strips come and go.
function Get-Overlay([int]$procId, [IntPtr]$top, [int]$i = 0) {
    $p = Get-Pane $top $i
    if (-not $p) { return $null }
    foreach ($o in @(Get-TestWindows -ProcessId $procId -Class 'GhozttyBannerOverlay')) {
        if ([math]::Abs($o.Left - $p.Left) -le 2 -and
            [math]::Abs($o.Bottom - $p.Top) -le 2) { return $o }
    }
    return $null
}

# The CARD's strip height (card + margins) for overlay $Overlay (T2707). The
# window is the band, rounded up to whole grid rows so the pane's last row
# holds still, and the rows that adds are pane background under the card - so
# anything measuring the card's content reads the app's own oracle
# (`banner strip hwnd= natural= band=`), never the window height. Falls back to
# the window height when the log has no line for it (a release build), which
# is the pre-T2707 meaning and passes or fails exactly as before.
function Get-StripNatural($Overlay) {
    $want = [int64]$Overlay.Hwnd
    for ($t = 0; $t -lt 10; $t++) {
        $hit = $null
        foreach ($l in @(Get-Content $errlog -ErrorAction SilentlyContinue)) {
            if ($l -match 'banner strip hwnd=(\d+) natural=(\d+) band=(\d+)' -and [int64]$Matches[1] -eq $want) {
                $hit = [pscustomobject]@{ Natural = [int]$Matches[2]; Band = [int]$Matches[3] }
            }
        }
        # The line for the band on screen: a stale one would describe a
        # previous banner.
        if ($hit -and $hit.Band -eq $Overlay.Height) { return $hit.Natural }
        Start-Sleep -Milliseconds 100
    }
    return $Overlay.Height
}

# The T377 chevron-column probe's geometry, derived from the overlay window
# itself: where the chevron's box starts, the clear gap it reserves, and the
# first content row's band. One definition, because the pre-frame and the
# settled frame (section 6h) have to be measured with the same ruler.
function Get-T377Geometry($Overlay) {
    $hwnd = [IntPtr]$Overlay.Hwnd
    $scale = (Get-TestWindowDpi -Window $hwnd) / 96.0
    $side = Get-TestChromeDip -Dip 28.0 -Scale $scale
    $margin = Get-TestChromeDip -Dip 12.0 -Scale $scale
    $pad = Get-TestChromeDip -Dip 12.0 -Scale $scale
    $line = Get-TestChromeDip -Dip 20.0 -Scale $scale
    $gap = Get-TestChromeDip -Dip 4.0 -Scale $scale
    $rowTop = $margin + $pad
    return [pscustomobject]@{
        Line       = $line
        Gap        = $gap
        RowTop     = $rowTop
        ChevronL   = $Overlay.Width - $margin - $side
        # The reference column sits in the card's own padding, so it reads the
        # empty card rather than any content.
        RefX       = $margin + [int][Math]::Truncate($pad / 2)
        ContentL   = $margin + $pad
        # The row band, minus a few rows of antialias slack at each end.
        YLo        = $rowTop + 3
        YHi        = $rowTop + $line - 3
    }
}

# What the first content row of the card holds: how far right the text got,
# how much ink crossed into the chevron's reserved gap, and a signature of
# WHICH pixels were inked - which is how the caller tells a repainted frame
# from the one the previous banner left behind (T787).
#
# "Ink" = a pixel that differs from its OWN row's empty-card color. Reading the
# reference per row is what makes this immune to the card's vertical sheen ramp.
function Measure-T377Band($Shot, $Geometry) {
    $g = $Geometry
    $gapInk = 0
    $firstGapPx = ''
    $rightMost = -1
    $sig = 0
    for ($py = $g.YLo; $py -le $g.YHi; $py++) {
        $ref = $Shot.Bitmap.GetPixel($g.RefX, $py)
        # The clear gap, minus one column of antialias slack at each end.
        for ($px = ($g.ChevronL - $g.Gap + 1); $px -lt $g.ChevronL; $px++) {
            $c = $Shot.Bitmap.GetPixel($px, $py)
            if ([Math]::Abs([int]$c.R - [int]$ref.R) -gt 12) {
                $gapInk++
                if ($firstGapPx -eq '') { $firstGapPx = "($px,$py)=$($c.R),$($c.G),$($c.B) vs $($ref.R),$($ref.G),$($ref.B)" }
            }
        }
        # ...and how far right the text actually got, so this cannot pass just
        # because the line came up empty.
        for ($px = $g.ContentL; $px -lt ($g.ChevronL - $g.Gap); $px++) {
            $c = $Shot.Bitmap.GetPixel($px, $py)
            if ([Math]::Abs([int]$c.R - [int]$ref.R) -gt 12) {
                if ($px -gt $rightMost) { $rightMost = $px }
                $sig = ($sig * 31 + $px * 7 + $py) % 2147483647
            }
        }
    }
    return [pscustomobject]@{
        GapInk     = $gapInk
        FirstGapPx = $firstGapPx
        RightMost  = $rightMost
        Signature  = $sig
    }
}

# Capture the overlay and hand back the shot plus its own distinct-color count,
# so every probe below can score the guard as its own assertion.
# The banner popup's own WM_PAINTs so far (T4046): one `paint-probe
# surface=banner n=<k>` line per paint under GHOZTTY_PAINT_PROBE. A
# WM_PRINTCLIENT capture never adds one (paint_probe.zig), which is the point.
function Get-BannerPaints {
    if (-not (Test-Path $errlog)) { return 0 }
    return @(Select-String -Path $errlog -Pattern 'paint-probe surface=banner n=' -ErrorAction SilentlyContinue).Count
}

function Get-OverlayShot($overlay) {
    $shot = Get-TestWindowPixels -Window ([IntPtr]$overlay.Hwnd) -Sync
    return @{ Shot = $shot; Colors = (Get-TestDistinctColors -Shot $shot -Whole -Inset 2) }
}

# A pixel in OVERLAY-window coordinates as "r,g,b" (the capture is already in
# window coordinates, so this is the direct read the own-DC probe used to be).
function Get-ShotPx($shot, [int]$x, [int]$y) {
    if ($x -lt 0 -or $y -lt 0 -or $x -ge $shot.Width -or $y -ge $shot.Height) { return '' }
    $c = $shot.Bitmap.GetPixel($x, $y)
    return "$($c.R),$($c.G),$($c.B)"
}

# Item strings of a LIVE popup menu, by position; separators come back as
# "---". Takes a menu HANDLE, so it is not desktop-bound and runs from this
# process — window enumeration is the desktop-bound half, and that already goes
# through the harness (the context-menu.ps1 pattern, T165).
Add-Type @'
using System;
using System.Collections.Generic;
using System.Text;
using System.Runtime.InteropServices;
public class BannerMenuRead {
    [DllImport("user32.dll")] public static extern int GetMenuItemCount(IntPtr menu);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetMenuStringW(IntPtr menu, uint idItem, StringBuilder sb, int max, uint flags);
    [DllImport("user32.dll")] public static extern uint GetMenuState(IntPtr menu, uint id, uint flags);

    public static string[] Items(IntPtr menu) {
        if (menu == IntPtr.Zero) return new string[0];
        int n = GetMenuItemCount(menu);
        var items = new List<string>();
        for (uint i = 0; i < (uint)n; i++) {
            uint state = GetMenuState(menu, i, 0x400); // MF_BYPOSITION
            if ((state & 0x800) != 0) { items.Add("---"); continue; } // MF_SEPARATOR
            var sb = new StringBuilder(128);
            GetMenuStringW(menu, i, sb, 128, 0x400);
            items.Add(sb.ToString());
        }
        return items.ToArray();
    }
}
'@

# Clearly-green pixels (the native checked-box stroke) in a window-coordinate
# rect of the capture.
function Measure-ShotGreen($shot, [int]$x0, [int]$y0, [int]$x1, [int]$y1) {
    if ($x1 -gt $shot.Width) { $x1 = $shot.Width }
    if ($y1 -gt $shot.Height) { $y1 = $shot.Height }
    $hits = 0
    for ($y = $y0; $y -lt $y1; $y++) {
        for ($x = $x0; $x -lt $x1; $x++) {
            $c = $shot.Bitmap.GetPixel($x, $y)
            if (($c.G - $c.R) -gt 60 -and ($c.G - $c.B) -gt 60) { $hits++ }
        }
    }
    return $hits
}

# --- 0. every section label in this file is unique (T789) -------------------
#
# The labels are load-bearing prose: BannerOverlay.zig's negative-control doc
# comments, this file's own cross-references and half a dozen task files all
# name a section by its letter. Two blocks were both called `6g` for 35 days,
# so "the 6g assertions" pointed at two places and T283 had to disambiguate by
# naming a task instead. This scores the rule rather than trusting it - a
# duplicate introduced by the next section added here fails the run that
# introduces it, not the reader who trips over it a month later.
$labels = @(Select-String -Path $PSCommandPath -Pattern '^\s*#\s*---\s*([0-9]+[a-z0-9]*)\.' |
    ForEach-Object { $_.Matches[0].Groups[1].Value })
$dupes = @($labels | Group-Object | Where-Object { $_.Count -gt 1 } | ForEach-Object { $_.Name })
Assert ($dupes.Count -eq 0) "section labels are unique ($($labels.Count) sections; duplicates: $(if ($dupes.Count) { $dupes -join ',' } else { 'none' }))"

Stop-RepoInstances
Start-TestForegroundWatch
$td = New-TestDesktop -Interactive:$Interactive

try {
    # Pinned dark background so the card pixel oracles are stable, and session
    # persistence OFF so the run starts from a BLANK layout. Without that, the
    # previous run's layout restores — including its own `bw` window with the
    # `bp1` split still in it — and `+new-window --target=bw` idempotently
    # focuses that stale window instead of making a fresh one, so every banner
    # lands on the restored split's focused pane and pane 0 reads empty. That
    # made run 1 pass and runs 2..N fail identically (T131).
    # (`=false`, not `=off`: the CLI bool parser takes true/false only — `off`
    # is silently rejected and the default `true` stays in force.)
    # Launched onto the test desktop rather than by IPC auto-spawn, which would
    # put the GUI on the user's desktop — the whole thing being fixed.
    # stderr captured for 6f3's `banner chevron hover=` oracle (T209): the
    # chevron's hover cannot survive to a pixel capture on this desktop, so the
    # TRIGGER is read from the debug log. Empty on a release build, where
    # log.debug is compiled out - 6f3 then skips rather than lying.
    $errlog = Join-Path $env:TEMP 'ghoztty-pane-banner-stderr.log'
    Remove-Item $errlog -ErrorAction SilentlyContinue
    # Solid panes (`--macos-pane-glass=false`): every card oracle below is an
    # exact colour over the flat pane background, and on glass (the default)
    # the strip shows the desk instead (T1884). pane-elevation.ps1's glass
    # bands run measures that.
    # The paint probe (T4046) is read by section 2c; it only adds lines.
    $env:GHOZTTY_PAINT_PROBE = '1'
    # The pane header is pinned OFF (T4274): with it on, a banner hides under
    # the header until its (i) shows it, and this script's subject is the
    # banner itself (pane-header.ps1 G-J covers the hidden state).
    $app = Start-OnTestDesktop -Exe $exe -StdErr $errlog -Arguments @('--background=#101014', '--session-persistence=false', '--macos-pane-glass=false', '--macos-pane-header=false')
    Remove-Item Env:GHOZTTY_PAINT_PROBE -ErrorAction SilentlyContinue
    Start-Sleep -Seconds 3
    if ($app.Process -and $app.Process.HasExited) { Write-Host 'SETUP FAIL: GUI died at launch'; exit 1 }
    $appPid = $app.Pid
    if ((Wait-TestWindow -ProcessId $appPid -Class 'GhozttyWindow') -eq [IntPtr]::Zero) {
        Write-Host 'SETUP FAIL: no GhozttyWindow'; exit 1
    }
    Assert (-not (Test-TestDesktopLeak -ProcessId $appPid)) 'GUI is NOT enumerable on the interactive desktop'

    & $exe +new-window --target=bw | Out-Null
    $bwWin = $null
    for ($t = 0; $t -lt 25 -and -not $bwWin; $t++) {
        $bwWin = Get-Win 'bw'
        if (-not $bwWin) { Start-Sleep -Milliseconds 200 }
    }
    if (-not $bwWin) { Write-Host 'SETUP FAIL: bw window not registered'; exit 1 }
    # Window ids are the decimal HWND, so the glass probes target exactly the
    # window hosting the 'bw' pane (not the initial launch window).
    $top = [IntPtr]([int64]$bwWin.id)
    Assert ((Get-TestWindowClass -Window $top) -eq 'GhozttyWindow') 'the +list window id really is a GhozttyWindow'

    # Pre-banner pane snapshot for the T101 band asserts: the pane HWND must
    # shrink from the top by exactly the strip height once a banner is up.
    $panePre = $null
    for ($t = 0; $t -lt 20 -and -not $panePre; $t++) { $panePre = Get-Pane $top 0; if (-not $panePre) { Start-Sleep -Milliseconds 200 } }
    if (-not $panePre) { Write-Host 'SETUP FAIL: no pane HWND in bw'; exit 1 }

    # --- 1. +set-banner sets the model (additive +list field) -----------------
    & $exe +set-banner --target=bw "**PR #123** - ready [view](https://example.com/pr/123)" | Out-Null
    $b = Wait-Banner 'bw' 0 '**PR #123** - ready [view](https://example.com/pr/123)'
    Assert ($b -ceq '**PR #123** - ready [view](https://example.com/pr/123)') "+set-banner: +list reports banner source (got $b)"

    # --- 2. overlay strip on the glass: glued above the pane, full width ------
    $panes = @(Get-TestChildWindows -Window $top -Class 'GhozttyTerminal' | Where-Object { $_.Visible })
    Assert ($panes.Count -ge 1) "pane HWND found ($($panes.Count))"
    $ov = $null
    for ($t = 0; $t -lt 20 -and -not $ov; $t++) { $ov = Get-Overlay $appPid $top; if (-not $ov) { Start-Sleep -Milliseconds 200 } }
    Assert ($null -ne $ov) 'overlay visible and glued above the pane (bottom meets grid top)'
    $paneRect = Get-Pane $top 0
    $oneLineH = 0
    $oneLineBand = 0
    if ($ov) {
        # The CARD's strip (card + margins), and the band it fills: the band is
        # the strip rounded up to whole grid rows (T2707), so it is the window
        # height, and the strip comes from the app's own oracle.
        $oneLineH = Get-StripNatural $ov
        $oneLineBand = $ov.Height
        Assert ($ov.Width -eq $paneRect.Width) 'overlay spans the pane width'
        # Band = card (2x padding + one line) + 2x the card's outer margin
        # (T131), so the sane bound is looser than the pre-card strip's.
        Assert ($oneLineH -gt 0 -and $oneLineH -lt 120) "one-line band height sane ($oneLineH px)"
        Assert ($oneLineBand -ge $oneLineH) "T2707: the window fills the band, never less than the card's strip ($oneLineBand >= $oneLineH)"
    }

    # --- 2b. T101: the strip band is RESERVED — grid starts below the banner ---
    # The pane HWND top moved down by exactly the band (vs the pre-banner
    # snapshot) and the pane bottom is unchanged: the terminal genuinely
    # shrank into the band below the strip instead of being covered.
    if ($ov) {
        Assert (($paneRect.Top - $panePre.Top) -eq $oneLineBand) "pane top moved down by the band height ($($panePre.Top) -> $($paneRect.Top), band $oneLineBand)"
        Assert ($paneRect.Bottom -eq $panePre.Bottom) 'pane bottom unchanged (terminal shrank, not shifted)'
    } else { $script:fail += 2 }

    # --- 2c. T4046: a text change repaints the SHOWN card by itself -----------
    # Every pixel this file reads is a WM_PRINTCLIENT capture, which draws the
    # card from its CURRENT state on demand - so a text change that never asked
    # for a repaint would still photograph as the new text, and the screen
    # would keep the old one. The card's own WM_PAINTs are counted instead
    # (paint_probe surface=banner, under GHOZTTY_PAINT_PROBE), across the
    # change with no capture in between. The quiet comes first: a shown card
    # with nothing changing must not repaint on its own, or a count that moves
    # below could be that and not the change. Same-length text, so the band
    # keeps its height and no resize can repaint the card for the change.
    if ($ov) {
        # Let any paint the show queued land: the count holds across 300 ms.
        $bp0 = Get-BannerPaints
        for ($t = 0; $t -lt 20; $t++) {
            Start-Sleep -Milliseconds 300
            $bpN = Get-BannerPaints
            if ($bpN -eq $bp0) { break }
            $bp0 = $bpN
        }
        # settle: the claim IS an absence over a window - nothing changes, so there is no event to wait for
        Start-Sleep -Milliseconds 1500
        $bp1 = Get-BannerPaints
        # No floor on $bp0: the card's first frame is PRESENTED by the layout
        # pass (UpdateLayeredWindow, T2400) rather than painted, so a freshly
        # shown card has counted 0 WM_PAINTs (measured 2026-12-02).
        Assert ($bp1 -eq $bp0) "T4046: a shown card with nothing changing does not repaint on its own ($bp0 -> $bp1 over 1.5 s)"
        & $exe +set-banner --target=bw "**PR #123** - MERGED [view](https://example.com/pr/123)" | Out-Null
        $bc = Wait-Banner 'bw' 0 '**PR #123** - MERGED [view](https://example.com/pr/123)'
        $bp2 = $bp1
        for ($t = 0; $t -lt 20 -and $bp2 -le $bp1; $t++) { Start-Sleep -Milliseconds 100; $bp2 = Get-BannerPaints }
        Assert ($bp2 -gt $bp1) "T4046: a +set-banner on the shown card repaints it with no capture asking ($bp1 -> $bp2; model $bc)"
        $ovC = Get-Overlay $appPid $top
        Assert ($ovC -and $ovC.Height -eq $oneLineBand) "T4046: the change kept the band height, so no resize did that repaint ($(if ($ovC) { $ovC.Height }) == $oneLineBand)"
        # Section 3 onward reads the original text's card.
        & $exe +set-banner --target=bw "**PR #123** - ready [view](https://example.com/pr/123)" | Out-Null
        $null = Wait-Banner 'bw' 0 '**PR #123** - ready [view](https://example.com/pr/123)'
        # Section 3 photographs the restored text: wait for the card's repaint.
        $bp3 = Get-BannerPaints
        for ($t = 0; $t -lt 20 -and (Get-BannerPaints) -le $bp3; $t++) { Start-Sleep -Milliseconds 100 }
    } else { $script:fail += 3 }

    # --- 3. T131 glass card: floating, opaque, exact wash fill ---------------
    # The band is the pane background with a rounded card floating a uniform
    # margin inside it. Oracles are pinned to #101014: the card fill is Mac's
    # `white @ 6%` composite = rgb(30,30,34), the band is rgb(16,16,20).
    if ($ov) {
        # The move is kept from the pre-migration script — not to park the
        # window away from other windows (there is no screen composite here to
        # pollute) but because it exercises reposition tracking: WM_MOVE ->
        # updatePaneBanners re-glues the strip.
        Set-TestWindowPos -Window $top -X 100 -Y 100 | Out-Null
        Start-Sleep -Milliseconds 900
        $paneRect = Get-Pane $top 0
        $ov = Get-Overlay $appPid $top
        Assert ($null -ne $ov) 'overlay re-glued above the pane after a window move'
        if ($ov) {
            $cap = Get-OverlayShot $ov
            $shot = $cap.Shot
            try {
                Assert ($cap.Colors -ge 8) "the overlay capture holds real content ($($cap.Colors) distinct colors)"
                # Sample low in the card, where neither specular ramp is in play
                # (the sheen has faded, the bottom darkening starts at 75%).
                $cardY = [int]($oneLineH * 0.72)
                $sx = [int]($ov.Width * 0.9)
                $stripPx = Get-ShotPx $shot $sx $cardY
                $sp = $stripPx -split ','
                $okBand = ($sp.Count -eq 3) -and
                    ([math]::Abs([int]$sp[0] - 30) -le 3) -and
                    ([math]::Abs([int]$sp[1] - 30) -le 3) -and
                    ([math]::Abs([int]$sp[2] - 34) -le 3)
                # -NegativeControl inverts THIS one: it is the pixel oracle, so
                # inverting it proves the capture path really discriminates
                # rather than returning something every threshold accepts.
                $script:negReached = $true
                if ($NegativeControl) { $okBand = -not $okBand }
                Assert $okBand "composited card is the white@6% wash (got $stripPx, want ~30,30,34)"

                # The band's left margin is OUTSIDE the card: it must read the
                # pane background EXACTLY. A translucent overlay (the pre-T131
                # strip) leaks whatever is behind the band through here — that
                # is the "text scrolls behind the banner" bug. Sampled halfway
                # down rather than at the very corner: in the elevated style the
                # strip is the top of a rounded card and its corner is cut away
                # (T1851), so (2,2) is no longer the strip's pixel at all.
                $cornerPx = Get-ShotPx $shot 2 ([int]($oneLineH * 0.5))
                Assert ($cornerPx -eq '16,16,20') "band corner is the pane background, and the card is inset by a margin (got $cornerPx)"

                # Opacity, without a screen composite to compare against: the
                # popup is layered, and what made composited == own-DC in the
                # first place is alpha 255 with nothing keyed out.
                # Since T2400 the card is PRESENTED (UpdateLayeredWindow), and
                # a presented window has no SLWA attributes to read: the blend
                # it was handed is reported by the app instead, and must be
                # constant alpha 255 with no per-pixel alpha. Either mode
                # passes; neither passing is the failure.
                $la = Get-TestLayeredAttrs -Window ([IntPtr]$ov.Hwnd)
                $slwaOpaque = $la.Ok -and $la.Alpha -eq 255 -and ($la.Flags -band 2) -ne 0 -and ($la.Flags -band 1) -eq 0
                $presentLine = @(Select-String -Path $errlog -Pattern 'banner present w=\d+ h=\d+ alpha=(\d+) per_pixel=(\d+)' -ErrorAction SilentlyContinue | Select-Object -Last 1)
                $presentOpaque = (-not $la.Ok) -and $presentLine.Count -eq 1 -and
                    $presentLine[0].Matches[0].Groups[1].Value -eq '255' -and $presentLine[0].Matches[0].Groups[2].Value -eq '0'
                $presentSeen = if ($presentLine.Count) { $presentLine[0].Line.Trim() } else { 'none' }
                Assert ($slwaOpaque -or $presentOpaque) `
                    "card is fully opaque: layered alpha 255 with no colour key, or presented at constant alpha 255 with no per-pixel alpha (slwa ok=$($la.Ok) alpha=$($la.Alpha) flags=$($la.Flags); last present: $presentSeen)"

                # Elevation shadow: somewhere in the bottom margin the band is
                # DARKER than the bare pane background (the margin is DPI-scaled,
                # so scan it rather than pinning one row).
                $darkest = 999
                $shadowPx = ''
                for ($dy = 2; $dy -le 14; $dy++) {
                    $s = Get-ShotPx $shot ([int]($ov.Width / 2)) ($oneLineH - $dy)
                    $parts = $s -split ','
                    if ($parts.Count -ne 3) { continue }
                    $sum = [int]$parts[0] + [int]$parts[1] + [int]$parts[2]
                    if ($sum -lt $darkest) { $darkest = $sum; $shadowPx = $s }
                }
                Assert ($darkest -lt 52) "elevation shadow darkens the band under the card (darkest $shadowPx vs bg 16,16,20)"

                # T1900: inside an elevated pane the card's corner is concentric
                # with the pane's - Mac's max(4, 11 - 12) = 4 DIP, not the shared
                # 14. Along the bottom-left corner's diagonal, 3 px in is already
                # card at 4 DIP (it would still be cut away at 14, which needs
                # ~5 px at 100%), while the very corner pixel is still cut away
                # (the corner is rounded, not square).
                $bs = (Get-TestWindowDpi -Window ([IntPtr]$ov.Hwnd)) / 96.0
                $bm = Get-TestChromeDip -Dip 12.0 -Scale $bs
                $cy = $oneLineH - $bm - 1
                $sumAt = { param($x, $y) $q = (Get-ShotPx $shot $x $y) -split ','; if ($q.Count -ne 3) { -1 } else { [int]$q[0] + [int]$q[1] + [int]$q[2] } }
                $inSum = & $sumAt ($bm + 3) ($cy - 3)
                $tipSum = & $sumAt $bm $cy
                "      card corner: 3px in sum=$inSum, corner pixel sum=$tipSum (bg 52)"
                Assert ($inSum -gt 67) "T1900: the card's corner is Mac's tight nested 4 DIP - card 3 px in along the diagonal (sum $inSum)"
                Assert ($tipSum -ge 0 -and $tipSum -lt $inSum - 10) "T1900: and still rounded - the corner pixel itself is cut away (sum $tipSum)"
            } finally { Close-TestWindowPixels -Shot $shot }
        } else {
            $script:fail += 7
        }
    } else {
        $script:fail += 6
    }

    # --- 4. multi-line: \n grows the strip; 10-line display cap ---------------
    & $exe +set-banner --target=bw "line1\nline2\nline3" | Out-Null
    $b = Wait-Banner 'bw' 0 "line1`nline2`nline3"
    Assert ($b -ceq "line1`nline2`nline3") 'multi-line: +list carries real newlines'
    $ov3 = Get-Overlay $appPid $top
    $threeLineH = 0
    if ($ov3) { $threeLineH = Get-StripNatural $ov3 }
    Assert ($threeLineH -gt $oneLineH + 10) "3-line strip taller than 1-line ($oneLineH -> $threeLineH px)"

    # 12 source lines must clamp to 10 display lines: between 9 and 10 lines'
    # height (a 2-line pair adds $twoLines px = 2 * (line height + block gap)).
    & $exe +set-banner --target=bw "a\nb\nc\nd\ne\nf\ng\nh\ni\nj\nk\nl" | Out-Null
    Start-Sleep -Milliseconds 800
    $ovCap = Get-Overlay $appPid $top
    $capH = 0
    $capBand = 0
    if ($ovCap) { $capH = Get-StripNatural $ovCap; $capBand = $ovCap.Height }
    $twoLines = $threeLineH - $oneLineH
    Assert ($capH -gt ($oneLineH + 4 * $twoLines) -and $capH -le ($oneLineH + 4.5 * $twoLines + 8)) "12-line source capped at 10 display lines ($capH px)"

    # --- 5. --clear removes model + glass, reverts the pixel ------------------
    $paneWithCap = Get-Pane $top 0   # capped banner still up (T101)
    & $exe +set-banner --target=bw --clear | Out-Null
    $b = Wait-Banner 'bw' 0 'NONE'
    Assert ($b -eq '(absent)') '--clear: banner absent from +list'
    Start-Sleep -Milliseconds 500
    Assert ($null -eq (Get-Overlay $appPid $top)) '--clear: overlay gone'
    Assert ((@(Get-TestWindows -ProcessId $appPid -Class 'GhozttyBannerOverlay')).Count -eq 0) '--clear: no overlay windows remain on the glass'
    # T101: the vacated strip band went back to the terminal.
    $paneCleared = Get-Pane $top 0
    Assert (($paneWithCap.Top - $paneCleared.Top) -eq $capBand) "--clear: grid grew back by the band height ($capBand px)"

    # --- 6. empty text equals clear; clearing when clear succeeds -------------
    & $exe +set-banner --target=bw "again" | Out-Null
    $null = Wait-Banner 'bw' 0 'again'
    & $exe +set-banner --target=bw "" | Out-Null
    $b = Wait-Banner 'bw' 0 'NONE'
    Assert ($b -eq '(absent)') 'empty text clears'
    & $exe +set-banner --target=bw --clear | Out-Null
    Assert ($LASTEXITCODE -eq 0) 'clearing an already-clear banner succeeds'

    # --- 6b. T91: heading renders taller than a plain text line ----------------
    & $exe +set-banner --target=bw "# Big title" | Out-Null
    $null = Wait-Banner 'bw' 0 '# Big title'
    $ovHead = Get-Overlay $appPid $top
    $headH = 0
    if ($ovHead) { $headH = Get-StripNatural $ovHead }
    Assert ($headH -gt ($oneLineH + 4)) "h1 heading strip taller than plain line ($oneLineH -> $headH px)"

    # --- 6c. T91: --- thematic break renders as a thin rule row ----------------
    # text + rule + text sits between a 2-line and a 3-line text banner: the
    # rule row is a 1px line, thinner than a text line.
    & $exe +set-banner --target=bw "top\n---\nbottom" | Out-Null
    $null = Wait-Banner 'bw' 0 "top`n---`nbottom"
    $ovR = Get-Overlay $appPid $top
    $hrH = 0
    if ($ovR) { $hrH = Get-StripNatural $ovR }
    $twoLineH = $oneLineH + [int]($twoLines / 2)
    Assert ($hrH -gt $twoLineH -and $hrH -lt $threeLineH) "hr row is thinner than a text row ($twoLineH < $hrH < $threeLineH)"

    # --- 6d. T91: pipe table renders (separator row dropped) -------------------
    & $exe +set-banner --target=bw "| Job | State |\n|---|---:|\n| lint | ok |\n| tests | **3 failed** |" | Out-Null
    $null = Wait-Banner 'bw' 0 "| Job | State |`n|---|---:|`n| lint | ok |`n| tests | **3 failed** |"
    $ovT = Get-Overlay $appPid $top
    $tblH = 0
    if ($ovT) { $tblH = $ovT.Height }
    # 4 source lines -> 3 display rows (header + 2 body; separator dropped):
    # taller than 2 text lines, no taller than ~3 text lines + header divider.
    Assert ($tblH -gt $twoLineH -and $tblH -le ($threeLineH + 10)) "table: 4 source lines render 3 rows ($tblH px)"
    Assert (-not ($app.Process -and $app.Process.HasExited)) 'table banner: GUI alive after paint'

    # --- 6e. T91: checked task-list box paints native green --------------------
    & $exe +set-banner --target=bw "[x] done\n[ ] todo" | Out-Null
    $null = Wait-Banner 'bw' 0 "[x] done`n[ ] todo"
    Start-Sleep -Milliseconds 400
    $ovC = Get-Overlay $appPid $top
    if ($ovC) {
        $capC = Get-OverlayShot $ovC
        try {
            Assert ($capC.Colors -ge 8) "the checkbox capture holds real content ($($capC.Colors) distinct colors)"
            # First list row's marker gutter sits just inside the card's 12dip
            # padding, which is itself one 12dip card margin in from the band edge
            # (T131) — so scan from the band origin out past both.
            $green = Measure-ShotGreen $capC.Shot 5 5 80 80
            Assert ($green -ge 3) "checked box paints green check pixels ($green found)"
        } finally { Close-TestWindowPixels -Shot $capC.Shot }
    } else {
        $script:fail += 2
        Write-Host 'FAIL  checkbox overlay not found' -ForegroundColor Red
    }

    # --- 6f. T91: multi-line banner collapses on click, expands on click -------
    & $exe +set-banner --target=bw "head\nrow2\nrow3" | Out-Null
    $null = Wait-Banner 'bw' 0 "head`nrow2`nrow3"
    Start-Sleep -Milliseconds 400
    $ovE = Get-Overlay $appPid $top
    if ($ovE) {
        $expandH = $ovE.Height
        $paneExp = Get-Pane $top 0
        $ovHwnd = [IntPtr]$ovE.Hwnd
        $midX = $ovE.Left + [int]($ovE.Width / 2)
        Send-TestMouse -Window $top -Target $ovHwnd -X $midX -Y ($ovE.Top + [int]($oneLineH / 2)) | Out-Null
        $collapseH = $expandH
        for ($t = 0; $t -lt 20; $t++) {
            Start-Sleep -Milliseconds 150
            $ov2 = Get-Overlay $appPid $top
            if ($ov2) { $collapseH = $ov2.Height }
            if ($collapseH -lt $expandH) { break }
        }
        Assert ($collapseH -lt ($expandH - 20) -and $collapseH -gt 20) "click collapses the banner ($expandH -> $collapseH px)"
        # T101: the terminal band grew by exactly the collapsed delta (the
        # Get-Overlay matcher already proves the strip re-glued above the
        # moved pane top; this pins the magnitude).
        $paneCol = Get-Pane $top 0
        Assert (($paneExp.Top - $paneCol.Top) -eq ($expandH - $collapseH)) "collapse gave the band back to the grid ($expandH -> $collapseH strip, pane top $($paneExp.Top) -> $($paneCol.Top))"
        $ovCol = Get-Overlay $appPid $top
        if ($ovCol) {
            Send-TestMouse -Window $top -Target ([IntPtr]$ovCol.Hwnd) -X $midX -Y ($ovCol.Top + [int]($collapseH / 2)) | Out-Null
        }
        $reH = $collapseH
        for ($t = 0; $t -lt 20; $t++) {
            Start-Sleep -Milliseconds 150
            $ov2 = Get-Overlay $appPid $top
            if ($ov2) { $reH = $ov2.Height }
            if ($reH -eq $expandH) { break }
        }
        Assert ($reH -eq $expandH) "second click expands back ($collapseH -> $reH px)"
    } else {
        $script:fail += 3
        Write-Host 'FAIL  collapse overlay not found' -ForegroundColor Red
    }

    # --- 6f2. T149: the CARD animates the collapse; the terminal snaps --------
    #
    # Mac (89465f320) resizes the card with an easeInOut(0.18) while the
    # terminal inset moves to its settled height in ONE step - it drives that
    # inset off a hidden, animation-free copy of the content precisely so the
    # Metal surface never chases intermediate frames. win32 snapped BOTH, so a
    # collapse was a jump cut with no sense of where the content went.
    #
    # The frames cannot be captured: 180ms of card heights do not survive to a
    # PrintWindow on the background desktop, and each one re-glues the popup.
    # So the motion is read from the debug oracle the same way the chevron's
    # TRIGGER is in 6f3 - `banner collapse from=/to=` once per toggle, `banner
    # collapse h=` once per painted frame - while the SETTLED geometry is
    # asserted from the windows themselves.
    #
    # "The terminal moved once" is carried by the toggle line being logged
    # exactly ONCE per click: the relayout that moves the grid is issued with
    # it, and `stripHeight()` (what the layout reserves) never consults the
    # animation, so the eleven frames after it move only this popup.
    & $exe +set-banner --target=bw "anim1\nanim2\nanim3\nanim4" | Out-Null
    $null = Wait-Banner 'bw' 0 "anim1`nanim2`nanim3`nanim4"
    Start-Sleep -Milliseconds 500
    $ovA = Get-Overlay $appPid $top
    if (-not $ovA -or -not (Test-Path $errlog)) {
        Note-Skip 'T149 collapse animation: no overlay or no debug oracle (release build?)'
    } else {
        # Read the log window a toggle produced: the single from=/to= line and
        # every painted frame after it, in order.
        function Get-AnimFrames {
            $from = $null; $to = $null; $toggles = 0
            $frames = @(); $paints = @(); $buffered = @(); $alphas = @()
            foreach ($l in @(Get-Content $errlog -ErrorAction SilentlyContinue)) {
                if ($l -match 'banner body alpha=(\d+)') { $alphas += [int]$Matches[1] }
                if ($l -match 'banner collapse from=(-?\d+) to=(-?\d+)') {
                    $toggles++
                    $from = [int]$Matches[1]; $to = [int]$Matches[2]
                } elseif ($l -match 'banner collapse h=(-?\d+)') {
                    $frames += [int]$Matches[1]
                } elseif ($l -match 'banner paint h=(-?\d+)') {
                    $paints += [int]$Matches[1]
                    # T1344: the same line says whether that frame was
                    # assembled offscreen. -1 is "the build did not say",
                    # which is a pre-T1344 binary and is a FAILURE below,
                    # not a skip - the flicker it describes is silent.
                    if ($l -match 'buffered=(\d+)') { $buffered += [int]$Matches[1] }
                    else { $buffered += -1 }
                }
            }
            return [pscustomobject]@{ From = $from; To = $to; Toggles = $toggles; Frames = $frames; Paints = $paints; Buffered = $buffered; Alphas = $alphas }
        }

        $animMid = $ovA.Left + [int]($ovA.Width / 2)
        $animExpandH = $ovA.Height
        # T2923: every check below samples a 180ms, clock-driven animation.
        # When the box is loaded (another lane's build, a sweep) the UI thread
        # can be starved for the whole of it: the first tick then lands with
        # the card already at its target (frames=64,64,64 / frames=152) and the
        # glide's 50ms terminal capture gives up, so the frame checks go red
        # while the product did what it should - drop frames, keep the clock.
        # It went red that way with the row running EXCLUSIVE, so scheduling
        # alone cannot cure it. So the collapse+expand pair runs as a TRIAL
        # (verdicts recorded, not counted) and is toggled again when any of
        # them missed; the last attempt is asserted for real. A build whose
        # animation is gone misses on every attempt, so it still goes red -
        # the retries cost a defect time, never its verdict.
        $animAttempts = 3
        for ($animAttempt = 1; $animAttempt -le $animAttempts; $animAttempt++) {
        # Assigned in the branches, not through an `if` expression: an EMPTY
        # list returned from one unrolls to $null and the trial never starts.
        if ($animAttempt -lt $animAttempts) { $script:trial = [System.Collections.ArrayList]::new() } else { $script:trial = $null }
        if ($animAttempt -gt 1) {
            # A starved attempt still toggled twice, so the card should be
            # expanded again; if a click went missing, put it back first.
            $ovR = Get-Overlay $appPid $top
            if ($ovR -and $ovR.Height -lt $animExpandH) {
                Send-TestMouse -Window $top -Target ([IntPtr]$ovR.Hwnd) `
                    -X $animMid -Y ($ovR.Top + [int]($oneLineH / 2)) | Out-Null
                Start-Sleep -Milliseconds 1000
            }
        }
        foreach ($dir in @('collapse', 'expand')) {
            Clear-Content $errlog -ErrorAction SilentlyContinue
            $ovNow = Get-Overlay $appPid $top
            if (-not $ovNow) { Assert $false "T149 ($dir): overlay missing before the toggle"; continue }
            # Click the card's FIRST line: reachable in both states (the
            # collapsed card is only a first-line sliver) and clear of the
            # chevron column at mid-width.
            Send-TestMouse -Window $top -Target ([IntPtr]$ovNow.Hwnd) `
                -X $animMid -Y ($ovNow.Top + [int]($oneLineH / 2)) | Out-Null
            Start-Sleep -Milliseconds 700   # 180ms of animation, generously
            # T2923: ...and under load, until the glide that went up has come
            # down (its end line is what the T2252 checks read), up to 3s more.
            for ($animW = 0; $animW -lt 20; $animW++) {
                $wl = @(Get-Content $errlog -ErrorAction SilentlyContinue)
                if (-not ($wl -match 'banner glide begin') -or ($wl -match 'banner glide end')) { break }
                Start-Sleep -Milliseconds 150
            }

            $a = Get-AnimFrames
            # No toggle line at all means no debug logging at all - a release
            # build. It is NOT the signal for "the animation is gone": the
            # toggle is logged whether or not frames follow it, precisely so
            # a build that stopped animating fails the frame assertions below
            # instead of skipping past them.
            if ($a.Toggles -eq 0) {
                Note-Skip "T149 ($dir): no `"banner collapse`" oracle in the log (release build?)"
                break
            }
            Write-Host "INFO  T149 $dir : from=$($a.From) to=$($a.To) toggles=$($a.Toggles) frames=$($a.Frames -join ',')"

            Assert ($a.Toggles -eq 1) `
                "T149 ($dir): ONE animation per click - the grid is relaid out once, not per frame (toggles=$($a.Toggles))"
            if ($dir -eq 'collapse') {
                Assert ($a.To -lt $a.From) "T149 (collapse): the card is headed shorter ($($a.From) -> $($a.To))"
            } else {
                Assert ($a.To -gt $a.From) "T149 (expand): the card is headed taller ($($a.From) -> $($a.To))"
            }

            # The frames themselves: real intermediate heights, in order,
            # ending exactly on the settled height. A card that jump-cut would
            # log one frame, already at the target.
            $lo = [Math]::Min($a.From, $a.To); $hi = [Math]::Max($a.From, $a.To)
            $between = @($a.Frames | Where-Object { $_ -gt $lo -and $_ -lt $hi } | Sort-Object -Unique)
            Assert ($between.Count -ge 3) `
                "T149 ($dir): the card passes through real intermediate heights ($($between.Count) distinct, between $lo and $hi)"

            $ordered = $true
            for ($k = 1; $k -lt $a.Frames.Count; $k++) {
                if ($a.To -lt $a.From) { if ($a.Frames[$k] -gt $a.Frames[$k - 1]) { $ordered = $false } }
                else { if ($a.Frames[$k] -lt $a.Frames[$k - 1]) { $ordered = $false } }
            }
            Assert ($ordered -and $a.Frames.Count -gt 0) `
                "T149 ($dir): the frames only ever move toward the target - no bounce, no overshoot"
            Assert ($a.Frames[-1] -eq $a.To) `
                "T149 ($dir): the last frame lands EXACTLY on the settled height ($($a.Frames[-1]) = $($a.To))"

            # T2252 (Mac a81db68f9): the resize is never SEEN. A frozen copy of
            # the terminal's last frame goes up before the layout pass, the
            # grid is resized once (flushed, not debounced) behind it, the
            # copy glides with the card by the inset change plus the grid's
            # own row shift, and it comes down only after the card has stopped
            # and the terminal has redrawn at its new size. The copy's pixels
            # cannot be captured on the background desktop any more than the
            # card's frames can, so the sequence is read from the oracle.
            $g = $null; $gEnd = $null; $gBeginAt = -1; $resizeAt = @()
            $lines = @(Get-Content $errlog -ErrorAction SilentlyContinue)
            $glideBegins = 0
            for ($k = 0; $k -lt $lines.Count; $k++) {
                if ($lines[$k] -match 'banner glide begin delta=(-?\d+) shift=(-?\d+) inset=(-?\d+)->(-?\d+)') {
                    $glideBegins++; $gBeginAt = $k
                    $g = [pscustomobject]@{ Delta = [int]$Matches[1]; Shift = [int]$Matches[2]; Old = [int]$Matches[3]; New = [int]$Matches[4] }
                } elseif ($lines[$k] -match 'banner glide end reason=(\w+(?:-\w+)?) ms=(\d+) frames=(\d+)') {
                    $gEnd = [pscustomobject]@{ Reason = $Matches[1]; Ms = [int]$Matches[2]; Frames = [int]$Matches[3] }
                } elseif ($lines[$k] -match 'resize applied cols=') {
                    $resizeAt += $k
                }
            }
            Write-Host "INFO  T2252 $dir : begins=$glideBegins glide=$(if ($g) { "$($g.Delta) (inset $($g.Old)->$($g.New) shift $($g.Shift))" }) end=$(if ($gEnd) { "$($gEnd.Reason) $($gEnd.Ms)ms frames=$($gEnd.Frames)" }) resizes=$($resizeAt.Count)"
            Assert ($glideBegins -eq 1) "T2252 ($dir): ONE frozen copy goes up per click (begins=$glideBegins)"
            if ($g) {
                Assert ($g.Delta -eq ($g.New - $g.Old + $g.Shift)) `
                    "T2252 ($dir): the copy travels the inset change plus the grid's row shift ($($g.Delta) = $($g.New) - $($g.Old) + $($g.Shift))"
                if ($dir -eq 'collapse') { Assert ($g.New -lt $g.Old) "T2252 (collapse): the band it glides over is shrinking ($($g.Old) -> $($g.New))" }
                else { Assert ($g.New -gt $g.Old) "T2252 (expand): the band it glides over is growing ($($g.Old) -> $($g.New))" }
            }
            Assert ($resizeAt.Count -eq 1) "T2252 ($dir): the grid is resized exactly ONCE for the toggle (resizes=$($resizeAt.Count))"
            Assert ($gBeginAt -ge 0 -and $resizeAt.Count -ge 1 -and $resizeAt[0] -gt $gBeginAt) `
                "T2252 ($dir): the copy is up BEFORE the grid resizes, so the reflow happens out of sight"
            Assert ($null -ne $gEnd -and $gEnd.Reason -eq 'landed') `
                "T2252 ($dir): the copy comes down because the terminal redrew at its new size, not on the cap (reason=$(if ($gEnd) { $gEnd.Reason }))"
            if ($gEnd) {
                Assert ($gEnd.Ms -ge 180 -and $gEnd.Ms -lt 500) `
                    "T2252 ($dir): the copy rides the whole card animation and no longer than the cap ($($gEnd.Ms)ms)"
                Assert ($gEnd.Frames -ge 1) "T2252 ($dir): the live terminal presented a frame behind the copy ($($gEnd.Frames))"
            }

            # T833: and every one of those frames REACHED THE SCREEN. The
            # frames above are what the heartbeat wanted; `banner paint h=` is
            # what a WM_PAINT actually drew. They agreed in the collapse
            # direction for free - the popup shrinks per frame, and a window
            # resize invalidates - and never in the expand direction, where the
            # band is reserved at its settled height in one step and the window
            # then never changes size again. The user's report is exactly that
            # gap: "collapse, then expand, and the card stays stale".
            Write-Host "INFO  T833 $dir : paints=$($a.Paints -join ',')"
            $painted = @($a.Paints | Where-Object { $_ -gt $lo -and $_ -lt $hi } | Sort-Object -Unique)
            Assert ($painted.Count -ge 3) `
                "T833 ($dir): the intermediate frames are PAINTED, not just ticked ($($painted.Count) distinct heights on screen)"
            Assert ($a.Paints.Count -gt 0 -and $a.Paints[-1] -eq $a.To) `
                "T833 ($dir): the card ends up painted at its settled height ($($a.Paints[-1]) = $($a.To)) - no stale card left over"

            # T1344: ...and each of those frames was assembled OFFSCREEN and
            # put on the window in one blit. This is the direction the user's
            # "when i expand/contract banners, they flicker" points: a frame
            # drawn in stages on the window itself lets the compositor show a
            # bare band of pane background where the card should be, ~11 times
            # per toggle. `buffered=` is read from the DC the stages were
            # handed (WindowFromDC), so a 0 here is the real thing, not a flag.
            $unbuffered = @($a.Buffered | Where-Object { $_ -ne 1 })
            Assert ($a.Buffered.Count -gt 0 -and $unbuffered.Count -eq 0) `
                "T1344 ($dir): every animation frame is assembled offscreen ($($a.Buffered.Count) frames, $($unbuffered.Count) drawn straight on the window)"

            # T677: the BODY dissolves while the card travels, instead of
            # being uncovered by the moving edge at full strength. Mac hides
            # the body behind an `if !collapsed`, so SwiftUI cross-fades it
            # under the same easing that moves the card; win32 had the motion
            # and the soft cut edge but never changed the text's opacity.
            #
            # Read from `banner body alpha=`, one line per painted frame, the
            # same shape `banner collapse h=` uses for the height - the fade
            # is a per-frame number, so it is asserted as one rather than
            # eyeballed. A settled paint logs 255, which is why the animated
            # run is the sequence with the trailing 255s stripped off.
            Write-Host "INFO  T677 $dir : alphas=$($a.Alphas -join ',')"
            $run = @($a.Alphas)
            # T2923: by count, not by `$run[0..($run.Count - 2)]` - on a
            # 1-element run that range is 0..-1, which is TWO elements, so a
            # body that never faded (alphas all 255) looped here forever.
            $keep = $run.Count
            while ($keep -gt 0 -and $run[$keep - 1] -eq 255) { $keep-- }
            $run = @(if ($keep -gt 0) { $run[0..($keep - 1)] })
            if ($dir -eq 'expand') {
                # An expand's own last frame IS 255, so stripping ate it -
                # put the sequence back and let monotonicity carry the claim.
                $run = @($a.Alphas)
            }
            $partial = @($run | Where-Object { $_ -gt 0 -and $_ -lt 255 } | Sort-Object -Unique)
            Assert ($partial.Count -ge 3) `
                "T677 ($dir): the body passes through real partial opacity ($($partial.Count) distinct values between 0 and 255)"

            $fadeOrdered = $true
            for ($k = 1; $k -lt $run.Count; $k++) {
                if ($dir -eq 'collapse') { if ($run[$k] -gt $run[$k - 1]) { $fadeOrdered = $false } }
                else { if ($run[$k] -lt $run[$k - 1]) { $fadeOrdered = $false } }
            }
            Assert ($fadeOrdered -and $run.Count -gt 0) `
                "T677 ($dir): the fade only ever moves one way - no flicker back toward the state it left"

            # And it finishes: a body that settles a step short of solid is
            # permanently washed out, which is the same defect T149 guards
            # against for the card's height.
            Assert ($a.Alphas.Count -gt 0 -and $a.Alphas[-1] -eq 255) `
                "T677 ($dir): the settled banner is painted at full strength ($($a.Alphas[-1]) of 255)"
            if ($dir -eq 'collapse') {
                Assert ($run.Count -gt 0 -and $run[-1] -le 32) `
                    "T677 (collapse): the body is all but gone by the time the card closes over it ($($run[-1]) of 255)"
            }

            # ...and once it settles the popup is glued back over the pane at
            # the band the layout reserved, which is what Get-Overlay matches
            # on (overlay bottom == pane top).
            $ovEnd = $null
            for ($t = 0; $t -lt 15; $t++) {
                $ovEnd = Get-Overlay $appPid $top
                if ($ovEnd) { break }
                Start-Sleep -Milliseconds 150
            }
            Assert ($null -ne $ovEnd) "T149 ($dir): the settled card is re-glued above the pane"
            if ($ovEnd) {
                if ($dir -eq 'collapse') {
                    Assert ($ovEnd.Height -lt $animExpandH) `
                        "T149 (collapse): the band really shrank ($animExpandH -> $($ovEnd.Height) px)"
                } else {
                    Assert ($ovEnd.Height -eq $animExpandH) `
                        "T149 (expand): the band came back to its full height ($($ovEnd.Height) px)"
                }
            }
        }
        $animTrial = $script:trial
        $script:trial = $null
        if ($null -eq $animTrial) { break }   # the last attempt asserted for real
        $animMissed = @($animTrial | Where-Object { -not $_.Cond })
        if ($animMissed.Count -eq 0) {
            foreach ($animE in $animTrial) { Assert $animE.Cond $animE.Label }
            if ($animAttempt -gt 1) { Write-Host "INFO  T2923 the toggle pair held on attempt $animAttempt of $animAttempts" }
            break
        }
        Write-Host "INFO  T2923 attempt $animAttempt of ${animAttempts}: $($animMissed.Count) frame-sampled check(s) missed (first: $($animMissed[0].Label)) - the UI thread was starved; toggling again"
        }
    }

    # --- 6f3. T209 / T204: the chevron is an ICON BUTTON, and hot-tracks -----
    #
    # The user's report named it directly: "why doesn't the chevron in the
    # banner have a similar hover?" Pre-T204 it had no hover state at all - no
    # `hover_chevron`, no `TrackMouseEvent`, no fill - so it gave no feedback
    # that it was a button.
    #
    # Same split as tab-strip.ps1's 4c. The TRIGGER is asserted from the debug
    # oracle - a posted WM_MOUSEMOVE cannot HOLD a hover here (TrackMouseEvent
    # watches a real cursor that is not there, so WM_MOUSELEAVE is posted a
    # frame later), which is also why the un-hover is read from the same log
    # window as the hover.
    #
    # The FILL used to be probed best-effort and SKIPPED when the race was
    # lost, which was always: WM_PAINT is the lowest-priority message in the
    # queue, so the posted leave is drained before the paint the move dirtied
    # and the hovered frame was never painted at all. T282 replaced that race
    # with `Get-TestHoverCapture`, where the app hit-tests, sends the move,
    # repaints and captures on ONE GUI-thread stack that the message loop is
    # never reached in the middle of.
    & $exe +set-banner --target=bw "chev1\nchev2\nchev3" | Out-Null
    $null = Wait-Banner 'bw' 0 "chev1`nchev2`nchev3"
    Start-Sleep -Milliseconds 500
    $ovC = Get-Overlay $appPid $top
    if (-not $ovC) {
        $script:fail += 1
        Write-Host 'FAIL  chevron overlay not found' -ForegroundColor Red
    } else {
        # `BannerOverlay.chevronBox`, in the overlay's own client space: the
        # shared 28 DIP square, one card MARGIN in from the right, centered on
        # the card's first content line.
        $ovHwnd2 = [IntPtr]$ovC.Hwnd
        $bScale = (Get-TestWindowDpi -Window $ovHwnd2) / 96.0
        $side   = Get-TestChromeDip -Dip 28.0 -Scale $bScale
        $margin = Get-TestChromeDip -Dip 12.0 -Scale $bScale
        $pad    = Get-TestChromeDip -Dip 12.0 -Scale $bScale
        $lineH  = Get-TestChromeDip -Dip 20.0 -Scale $bScale
        $chCy   = $margin + $pad + [int][Math]::Truncate($lineH / 2)
        $chL    = $ovC.Width - $margin - $side
        $chCx   = $chL + [int][Math]::Truncate($side / 2)
        Write-Host "INFO  chevron box: left=$chL cy=$chCy side=$side (overlay $($ovC.Width)x$($ovC.Height))"

        $chevLogged = $false
        if (Test-Path $errlog) {
            # ONE window over both moves, deliberately. Clearing the log
            # between them loses the un-hover: on this desktop WM_MOUSELEAVE
            # arrives a frame after the move (there is no real pointer to
            # leave with), so the `false` is already written - and then the
            # second move finds the state ALREADY false, changes nothing, and
            # logs nothing. What is being asserted is the state machine's
            # shape: it goes lit, and it comes back, in that order.
            Clear-Content $errlog -ErrorAction SilentlyContinue
            Send-TestMouse -Window $top -Target $ovHwnd2 -X ($ovC.Left + $chCx) -Y ($ovC.Top + $chCy) -Action move | Out-Null
            Start-Sleep -Milliseconds 300
            Send-TestMouse -Window $top -Target $ovHwnd2 -X ($ovC.Left + $margin + 4) -Y ($ovC.Top + $chCy) -Action move | Out-Null
            Start-Sleep -Milliseconds 300
            $chevLines = @(Select-String -Path $errlog -Pattern 'banner chevron hover=(true|false)' -ErrorAction SilentlyContinue |
                           ForEach-Object { $_.Matches[0].Groups[1].Value })
            $chevLogged = ($chevLines -contains 'true')
            if ($chevLogged) {
                Write-Host "INFO  chevron hover log: $($chevLines -join ',')"
                Assert ($chevLines[0] -eq 'true') `
                    'T204: the banner chevron hot-tracks - a move onto it sets hover'
                Assert ($chevLines -contains 'false') `
                    'T204: ...and it un-hovers again rather than latching lit'
            }
        }
        if (-not $chevLogged) {
            Note-Skip 'T209 chevron trigger: no debug oracle in the log (release build?)'
        }

        # The FILL. `fillRegion` insets the square by 2 DIP and rounds it by 4,
        # so the fill's top edge at the square's horizontal center is lit and
        # its top-left CORNER pixel is cut away - the same two probes
        # tab-strip.ps1 uses, which is what distinguishes a rounded fill from a
        # square one.
        #
        # T282 ended the race this used to run (see the section header). The
        # hovered frame is captured by the APP, on one GUI-thread stack, so the
        # posted WM_MOUSELEAVE cannot be drained between the move and the paint.
        # A second probe of the SAME square from a capture hovered elsewhere on
        # the card is what says the fill followed the hover rather than being
        # there all along.
        #
        # T571: the same rule is also asserted WITHOUT a desktop, in the zig
        # lane - `banner overlay: the chevron's fill lights on hover and is
        # rounded` in BannerOverlay.zig paints one overlay twice into a memory
        # DC with only `hover_chevron` different, so the color and the rounded
        # corner are arithmetic there. What is left here is the half only a
        # real window can answer: that a POINTER over the real chevron reaches
        # that paint. If these probes ever go red, read the zig test first - a
        # green one there and a red one here means the pixels are right and the
        # hit test or the capture is not.
        $inset = Get-TestChromeDip -Dip 2.0 -Scale $bScale
        $chTop = $chCy - [int][Math]::Truncate($side / 2)
        function Probe-Chev($shot) {
            if ($null -eq $shot) { return $null }
            if ((Get-TestDistinctColors -Shot $shot -Whole) -lt 8) { return $null }
            $e = $shot.Bitmap.GetPixel($chCx, $chTop + $inset + 1)
            $c = $shot.Bitmap.GetPixel($chL + $inset, $chTop + $inset)
            return [pscustomobject]@{ Edge = [int]$e.R; Corner = [int]$c.R }
        }
        # The REST frame is taken the way the hot one is (T1372): the app parks
        # the pointer on the card's left edge and photographs it on one stack,
        # where a posted move and a flat 250ms sleep used to bet that the move
        # had been drained before the capture.
        $restShot = Get-TestHoverCapture -Hwnd $ovHwnd2 -X ($ovC.Left + $margin + 4) -Y ($ovC.Top + $chCy)
        $chRest = Probe-Chev $restShot
        Close-TestHoverCapture $restShot

        $hotShot  = Get-TestHoverCapture -Hwnd $ovHwnd2 -X ($ovC.Left + $chCx) -Y ($ovC.Top + $chCy)
        $elseShot = Get-TestHoverCapture -Hwnd $ovHwnd2 -X ($ovC.Left + $margin + 4) -Y ($ovC.Top + $chCy)
        $chHot  = Probe-Chev $hotShot
        $chCold = Probe-Chev $elseShot
        Write-Host ("INFO  chevron fill: rest=$(if($chRest){$chRest.Edge}) hot=$(if($chHot){$chHot.Edge}) " +
                    "otherhover=$(if($chCold){$chCold.Edge}) changed=$(if($hotShot){$hotShot.Changed})/$(if($elseShot){$elseShot.Changed}) " +
                    "hit=$(if($hotShot){$hotShot.Hit})")
        # T845: the app photographed the overlay before the move as well, so
        # "the hover took" is a fact rather than an inference from two probes.
        # This is the assertion that names the T845 failure instead of leaving
        # it to look like a chevron that does not light: a capture which came
        # back un-hovered says changed=False here, and the pixel assertions
        # below then have a cause printed next to them.
        Assert ($null -ne $hotShot -and $hotShot.Changed) `
            "T845: the hovered capture of the chevron is a DIFFERENT frame from the un-hovered one (changed=$(if($hotShot){$hotShot.Changed}))"
        Assert ($null -ne $elseShot -and -not $elseShot.Changed) `
            "T845: ...and hovering the card's left edge changes nothing, so the chevron's fill is the chevron's (changed=$(if($elseShot){$elseShot.Changed}))"
        Assert ($null -ne $chHot -and $null -ne $chRest -and $chHot.Edge -ge ($chRest.Edge + 6)) `
            "T204: hovering the chevron lights a fill (rest=$(if($chRest){$chRest.Edge}) hot=$(if($chHot){$chHot.Edge}); $(Get-LastHoverCaptureError))"
        Assert ($null -ne $chHot -and $chHot.Corner -lt ($chHot.Edge - 4)) `
            "T204: that fill is ROUNDED - its corner is cut away (corner=$(if($chHot){$chHot.Corner}) edge=$(if($chHot){$chHot.Edge}))"
        Assert ($null -ne $chCold -and $null -ne $chRest -and $chCold.Edge -lt ($chRest.Edge + 6)) `
            "T204: ...and the fill follows the pointer - the chevron is dark while the card's left edge is hovered (edge=$(if($chCold){$chCold.Edge}))"
        Close-TestHoverCapture $hotShot
        Close-TestHoverCapture $elseShot

        # T845: the same capture, twelve times over. The three assertions above
        # take ONE hovered frame each, and that is how a capture which was right
        # nine times in ten passed as a working seam for weeks: `capture-hover`
        # went through PrintWindow(PW_RENDERFULLCONTENT), a DWM copy of the
        # composited surface, and THIS overlay is layered - the exact case T835
        # measured tearing on. About one run in twenty, the picture predated the
        # hover, the two fill assertions read hot == rest, and pane-banner.ps1
        # went red on a build with nothing wrong with it. The seam now paints
        # the frame itself under WM_PRINTCLIENT; what says so is that every one
        # of these reads the SAME lit value, not that one of them did.
        $chN = 12
        $chEdges = @()
        $chUnreadable = 0
        $chUnchanged = 0
        for ($i = 0; $i -lt $chN; $i++) {
            $s = Get-TestHoverCapture -Hwnd $ovHwnd2 -X ($ovC.Left + $chCx) -Y ($ovC.Top + $chCy)
            $p = Probe-Chev $s
            if ($null -eq $p) { $chUnreadable++ } else { $chEdges += $p.Edge }
            if ($s -and -not $s.Changed) { $chUnchanged++ }
            if ($s) { Close-TestHoverCapture $s }
        }
        $chDistinct = @($chEdges | Sort-Object -Unique)
        Write-Host "INFO  chevron repeat: $chN captures, edges $($chDistinct -join '/') (rest=$(if($chRest){$chRest.Edge})), $chUnreadable unreadable, $chUnchanged unchanged"
        Assert ($chUnreadable -eq 0 -and $chEdges.Count -eq $chN) `
            "T845: $chN back-to-back hovered captures of the chevron all came back readable ($chUnreadable unreadable)"
        Assert ($chUnchanged -eq 0) `
            "T845: ...and every one of them is a frame the move actually changed ($chUnchanged came back identical to the un-hovered one)"
        Assert ($null -ne $chRest -and $chEdges.Count -gt 0 -and -not ($chEdges | Where-Object { $_ -lt ($chRest.Edge + 6) })) `
            "T845: ...and the fill is lit in EVERY one of them, not most (edges $($chDistinct -join '/') vs rest=$(if($chRest){$chRest.Edge}))"
        Assert ($chDistinct.Count -eq 1) `
            "T845: ...and they all read the SAME value, so the capture is the overlay's own paint and not a DWM copy of it (distinct: $($chDistinct -join '/'))"
    }

    & $exe +set-banner --target=bw --clear | Out-Null
    $null = Wait-Banner 'bw' 0 'NONE'

    # --- 6f4. T2707: the pane's LAST row holds still as the banner toggles ----
    #
    # Mac db09fe480 (`theLastRowRestsWhereItWas`). The grid fills from the top,
    # so a band above the terminal that took PART of a row moved the last row:
    # a prompt or an agent's input box resting on the pane's bottom line sat a
    # few px lower or higher with every banner height. The band is now a whole
    # number of rows, so the last row ends at the same screen y with no
    # banner, expanded, collapsed and expanded again - to the pixel.
    #
    # Read from the app's own debug oracle (`pane grid last row hwnd= bottom=`,
    # the last row's bottom in the pane window's client px, logged on every
    # grid resize) plus the pane window's screen top: the terminal's pixels
    # are the OpenGL surface, which a capture on this desktop cannot read.
    function Get-LastRowY([IntPtr]$paneHwnd, [int]$paneTop) {
        $want = [int64]$paneHwnd
        $hit = $null
        foreach ($l in @(Get-Content $errlog -ErrorAction SilentlyContinue)) {
            if ($l -match 'pane grid last row hwnd=(\d+) bottom=(\d+)' -and [int64]$Matches[1] -eq $want) {
                $hit = [int]$Matches[2]
            }
        }
        if ($null -eq $hit) { return $null }
        return $paneTop + $hit
    }
    Start-Sleep -Milliseconds 500
    $p0 = Get-Pane $top 0
    $plainY = if ($p0) { Get-LastRowY ([IntPtr]$p0.Hwnd) $p0.Top } else { $null }
    if ($null -eq $plainY) {
        Note-Skip 'T2707: no `"pane grid last row`" oracle in the log (release build?)'
    } else {
        Write-Host "INFO  T2707 plain: last row ends at y=$plainY"
        $t2707 = @(
            "## Collapse me\n| a | b |\n|---|---|\n| 1 | 2 |\n| 3 | 4 |\n| 5 | 6 |",
            "## A longer one\n| **Goal** | one |\n|---|---|\n| **Status** | two |\n| **Prompt** | three |\n| **Last** | four |",
            "just a line\nand a second"
        )
        $n = 0
        foreach ($text in $t2707) {
            $n++
            # argv-audit: $text is one of the three literal markdown banners in $t2707 above (no quotes, no spaces at the ends).
            & $exe +set-banner --target=bw $text | Out-Null
            Start-Sleep -Milliseconds 800
            $ovT = Get-Overlay $appPid $top
            $pE = Get-Pane $top 0
            if (-not $ovT -or -not $pE) { Assert $false "T2707 banner $n : overlay or pane missing"; continue }
            $expY = Get-LastRowY ([IntPtr]$pE.Hwnd) $pE.Top
            $band = $pE.Top - $p0.Top
            # Collapse: click the card's first line (clear of the chevron column).
            Send-TestMouse -Window $top -Target ([IntPtr]$ovT.Hwnd) `
                -X ($ovT.Left + [int]($ovT.Width / 2)) -Y ($ovT.Top + [int]($oneLineH / 2)) | Out-Null
            Start-Sleep -Milliseconds 800
            $pC = Get-Pane $top 0
            $colY = if ($pC) { Get-LastRowY ([IntPtr]$pC.Hwnd) $pC.Top } else { $null }
            $bandC = if ($pC) { $pC.Top - $p0.Top } else { $null }
            $ovC = Get-Overlay $appPid $top
            if ($ovC) {
                Send-TestMouse -Window $top -Target ([IntPtr]$ovC.Hwnd) `
                    -X ($ovC.Left + [int]($ovC.Width / 2)) -Y ($ovC.Top + [int]($oneLineH / 2)) | Out-Null
            }
            Start-Sleep -Milliseconds 800
            $pA = Get-Pane $top 0
            $againY = if ($pA) { Get-LastRowY ([IntPtr]$pA.Hwnd) $pA.Top } else { $null }
            Write-Host "INFO  T2707 banner $n : band expanded=$band collapsed=$bandC; last row expanded=$expY collapsed=$colY again=$againY (plain $plainY)"
            Assert ($bandC -lt $band) "T2707 banner $n : the click really collapsed it (band $band -> $bandC)"
            Assert ($expY -eq $plainY) "T2707 banner $n expanded: the last row ends where it does with no banner ($expY vs $plainY)"
            Assert ($colY -eq $plainY) "T2707 banner $n collapsed: the last row ends where it does with no banner ($colY vs $plainY)"
            Assert ($againY -eq $plainY) "T2707 banner $n expanded again: the last row ends where it does with no banner ($againY vs $plainY)"
        }
        & $exe +set-banner --target=bw --clear | Out-Null
        $null = Wait-Banner 'bw' 0 'NONE'
        Start-Sleep -Milliseconds 500
        $pX = Get-Pane $top 0
        $clearY = if ($pX) { Get-LastRowY ([IntPtr]$pX.Hwnd) $pX.Top } else { $null }
        Assert ($clearY -eq $plainY) "T2707 cleared: the last row is back where it was ($clearY vs $plainY)"
    }

    # --- 6g. T123: table columns size to the PANE, not a fixed 360pt cap -------
    # The banner used to size every table column at min(natural, 360px), so a
    # value wider than 360 wrapped on a pane with hundreds of px to spare, and
    # narrowing the pane never rewrapped it. Every oracle here is the BAND
    # HEIGHT, which is the number of display rows the table produced — a
    # self-relative measure that needs no pixel constants.
    $oneRow = [int]($twoLines / 2)   # one text row incl. its row gap
    # Wide value: naturally ~2x the old 360px cap, but comfortably inside a
    # 1400px pane. Short value: the same table with a one-word value.
    $longVal = 'ready to merge after the final review pass lands on main'
    $tblLong = "| Goal | Value |\n|---|---|\n| ship | $longVal |"
    $tblShort = "| Goal | Value |\n|---|---|\n| ship | ok |"
    function Get-BandH([string]$text) {
        # argv-audit: $text is this helper's parameter and every caller passes literal markdown (the tables and repeated sentences above).
        & $exe +set-banner --target=bw $text | Out-Null
        $null = Wait-Banner 'bw' 0 ($text -replace '\\n', "`n")
        Start-Sleep -Milliseconds 700
        $o = Get-Overlay $appPid $top
        if (-not $o) { return 0 }
        return $o.Height
    }

    # Wide pane: the long value must NOT wrap - it fits, so it gets its natural
    # width and the table is the same height as the short-value one.
    Set-TestWindowPos -Window $top -X 100 -Y 100 -Width 1400 -Height 700 | Out-Null
    Start-Sleep -Milliseconds 900
    $wideShortH = Get-BandH $tblShort
    $wideLongH = Get-BandH $tblLong
    $paneWide = Get-Pane $top 0
    $wideW = $paneWide.Width
    Assert ($wideShortH -gt 0 -and $wideLongH -gt 0) "wide pane: banner measured ($wideShortH / $wideLongH px)"
    Assert ($wideLongH -eq $wideShortH) "wide pane: a >360px value does not wrap (short $wideShortH == long $wideLongH px)"

    # Narrow pane: the SAME banner must reflow - more rows, taller band. Before
    # the fix the columns were pinned at 360px and this height never moved.
    Set-TestWindowPos -Window $top -X 100 -Y 100 -Width 520 -Height 700 | Out-Null
    Start-Sleep -Milliseconds 900
    $narrowLongH = Get-BandH $tblLong
    $paneNarrow = Get-Pane $top 0
    $narrowW = $paneNarrow.Width
    Assert ($narrowW -lt $wideW - 500) "the pane really shrank ($wideW -> $narrowW px): the banner is no minimum width"
    Assert ($narrowLongH -gt $wideLongH) "narrow pane: the table reflowed taller ($wideLongH -> $narrowLongH px)"
    # A wrapped line INSIDE a cell adds the bare line height, while $oneRow is
    # a line height plus the 8/20 inter-block gap - so a real extra display
    # line is always more than 60% of $oneRow, at any DPI. That separates a
    # genuine rewrap from a rounding wobble without hard-coding pixels.
    Assert (($narrowLongH - $wideLongH) -ge [int]($oneRow * 0.6)) "narrow pane: reflow added a whole display line (+$($narrowLongH - $wideLongH) px, row ~$oneRow px)"

    # A long UNBROKEN token has no space to wrap at, so it must break
    # mid-string; before the fix it took one over-wide line and clipped.
    $blob = 'A' * 90
    $narrowBlobH = Get-BandH "| K | V |\n|---|---|\n| x | $blob |"
    Assert ($narrowBlobH -gt ($wideShortH + $oneRow - 4)) "narrow pane: a 90-char unbroken token breaks mid-string ($narrowBlobH px vs 1-row $wideShortH px)"

    # A cell is capped at 3 display lines: 4x the text must not make the band
    # any taller than 2x did.
    $sentence = 'the quick brown fox jumps over the lazy dog and keeps on running '
    $cap2 = Get-BandH ("| K | V |\n|---|---|\n| x | " + ($sentence * 2).Trim() + " |")
    $cap8 = Get-BandH ("| K | V |\n|---|---|\n| x | " + ($sentence * 8).Trim() + " |")
    Assert ($cap8 -eq $cap2) "cell capped at 3 wrapped lines: 4x the text is the same height ($cap2 vs $cap8 px)"
    # 3 lines instead of 1 is +2 display lines, each smaller than $oneRow.
    Assert ($cap8 -le ($wideShortH + 2 * $oneRow)) "capped cell stays within header + 3 lines ($cap8 px, 1-row $wideShortH px, row ~$oneRow px)"
    Assert (-not ($app.Process -and $app.Process.HasExited)) 'reflow section: GUI alive'

    # --- 6g2. T745: the value column really USES the width it was given -------
    # Every oracle in 6g is a band HEIGHT, and a regression that granted the
    # value column only half the pane would still satisfy all of them - the long
    # value would simply wrap one line later, which "the table reflowed taller"
    # cannot tell from a correct layout. What was REPORTED (2026-08-11, with a
    # screenshot) is horizontal: a two-column banner table whose long cell
    # stopped near the halfway mark of a ~1900px pane with the rest of the row
    # empty. So this measures the text's own right edge against the content
    # column's, which is the only assertion here that a 50% cap would fail.
    #
    # The banner is the exact shape the report came from: an EMPTY header row
    # (which is how a label/value banner keeps its label column narrow), so no
    # header text and no divider are drawn - every ink pixel inside the card is
    # cell text, and nothing spans the width for free.
    Set-TestWindowPos -Window $top -X 100 -Y 100 -Width 1400 -Height 700 | Out-Null
    Start-Sleep -Milliseconds 900

    # Rightmost ink column inside [x0, x1), measured against the card wash (the
    # most common color in the capture - text is always the minority).
    function Measure-InkRight($shot, [int]$x0, [int]$x1) {
        $counts = @{}
        for ($y = 0; $y -lt $shot.Height; $y += 2) {
            for ($x = $x0; $x -lt $x1; $x += 2) {
                $c = $shot.Bitmap.GetPixel($x, $y)
                $k = "$($c.R),$($c.G),$($c.B)"
                $counts[$k] = 1 + $counts[$k]
            }
        }
        $bg = ($counts.GetEnumerator() | Sort-Object Value -Descending | Select-Object -First 1).Key.Split(',')
        $br = [int]$bg[0]; $bgn = [int]$bg[1]; $bb = [int]$bg[2]
        # Scan each row from the RIGHT and stop at the first ink: only a pixel
        # further right than the best so far can move the answer.
        $max = -1
        for ($y = 0; $y -lt $shot.Height; $y++) {
            $lo = [math]::Max($x0, $max + 1)
            for ($x = $x1 - 1; $x -ge $lo; $x--) {
                $c = $shot.Bitmap.GetPixel($x, $y)
                # 200, not a hair over the wash: the card also carries soft
                # full-width paint (the collapse fade, the elevation shadow)
                # that a low threshold reads as ink at every x, which would
                # make this probe unfailable. Body text is ~500 away from the
                # wash summed over RGB; those gradients are tens.
                if (([math]::Abs($c.R - $br) + [math]::Abs($c.G - $bgn) + [math]::Abs($c.B - $bb)) -gt 200) {
                    $max = $x; break
                }
            }
        }
        return $max
    }

    # 4x the sentence is ~2x the content width at 1400px, so the value overflows
    # and its FIRST wrapped line has to fill the row. Short words on purpose:
    # a greedy wrap then leaves only one word of slack at the line end.
    $t745Val = ($sentence * 4).Trim()
    $t745Tbl = "|  |  |\n|---|---|\n| **Prompt** | $t745Val |\n| **Status** | ok |"
    $t745Exp = "|  |  |`n|---|---|`n| **Prompt** | $t745Val |`n| **Status** | ok |"

    # MANY renders, not one (T835). A single measurement here passed on a build
    # whose captures put this same row's ink anywhere between 27% and 97% - the
    # DWM capture path returns torn frames, so one sample proves nothing about
    # the next one. The loop re-renders from a DIFFERENT banner each round, so
    # each round is a real relayout rather than a re-read of one surface, and
    # EVERY round has to be full width.
    $t745Rounds = 8
    $t745Used = @()
    $t745Colors = @()
    $t745Ov = $null
    foreach ($round in 1..$t745Rounds) {
        & $exe +set-banner --target=bw "filler one\nfiller two" | Out-Null
        $null = Wait-Banner 'bw' 0 "filler one`nfiller two"
        Start-Sleep -Milliseconds 400
        # argv-audit: $t745Tbl is a markdown table built from the literal $sentence.
        & $exe +set-banner --target=bw $t745Tbl | Out-Null
        $null = Wait-Banner 'bw' 0 $t745Exp
        Start-Sleep -Milliseconds 600
        # The overlay is re-positioned around each banner change, so a round can
        # land in the gap where it does not yet sit against the pane. Wait for it
        # rather than skipping the round: a skipped round is a round that was
        # never measured, and this assertion's whole point is that all 8 were.
        $ov745 = $null
        for ($w745 = 0; $w745 -lt 20 -and -not $ov745; $w745++) {
            $ov745 = Get-Overlay $appPid $top
            if (-not $ov745) { Start-Sleep -Milliseconds 150 }
        }
        if (-not $ov745) { continue }
        $t745Ov = $ov745
        $s745 = (Get-TestWindowDpi -Window ([IntPtr]$ov745.Hwnd)) / 96.0
        $mg745 = Get-TestChromeDip -Dip 12.0 -Scale $s745   # card margin
        $pd745 = Get-TestChromeDip -Dip 12.0 -Scale $s745   # card padding
        $sd745 = Get-TestChromeDip -Dip 28.0 -Scale $s745   # chevron button side
        $gp745 = Get-TestChromeDip -Dip 4.0 -Scale $s745    # content/chevron gap
        # banner_layout.contentWidth, restated: content runs from margin+padding
        # to the chevron column's left edge, less the design-system gap.
        $cLeft = $mg745 + $pd745
        $cRight = $ov745.Width - $mg745 - $sd745 - $gp745
        # -Sync: through the overlay's own WM_PRINTCLIENT, so the bitmap is the
        # frame the app painted. Without it this measurement is a coin flip.
        $shot745 = Get-TestWindowPixels -Window ([IntPtr]$ov745.Hwnd) -Sync
        $t745Colors += (Get-TestDistinctColors -Shot $shot745 -Whole -Inset 2)
        $inkR = Measure-InkRight $shot745 $cLeft $cRight
        Close-TestWindowPixels $shot745
        $span = $cRight - $cLeft
        $t745Used += if ($span -gt 0) { [math]::Round(100.0 * ($inkR - $cLeft) / $span, 1) } else { 0 }
    }
    Assert ($null -ne $t745Ov) 'T745: overlay up for the width probe'
    Assert ($t745Used.Count -eq $t745Rounds) "T745: all $t745Rounds renders measured ($($t745Used.Count))"
    $minColors = ($t745Colors | Measure-Object -Minimum).Minimum
    Assert ($t745Used.Count -eq $t745Rounds -and $minColors -ge 8) `
        "T745: the card really painted on every render (min $minColors distinct colors)"
    # 85%: the only slack a greedy wrap can leave at the end of a full line
    # is the word that did not fit, and these are short words. A column
    # capped at half the pane - the reported symptom, and what the pre-T123
    # 360px cap does at this width - lands near 50 and fails.
    $worst = ($t745Used | Measure-Object -Minimum).Minimum
    Assert ($t745Used.Count -eq $t745Rounds -and $worst -ge 85.0) `
        "T745/T835: the value column uses the pane width on EVERY render (worst $worst% of ${t745Rounds}: $($t745Used -join ', '))"
    Assert (-not ($app.Process -and $app.Process.HasExited)) 'T745 width probe: GUI alive'

    # --- 6h. T377: EVERY block wraps, caps at 3 lines, clears the chevron -----
    # Table cells were the only thing that wrapped: `wrapTokens` had exactly one
    # call site. A paragraph, a heading and a list row were each drawn with one
    # `drawInlineLine` at a fixed line height, so they ran off the card edge and
    # under the collapse chevron - the user's two screenshots (2026-08-02,
    # 2026-08-04). Same oracle as 6g: the BAND HEIGHT, which is the number of
    # display rows the content produced.
    Set-TestWindowPos -Window $top -X 100 -Y 100 -Width 760 -Height 700 | Out-Null
    Start-Sleep -Milliseconds 900

    # Short words on purpose: a greedy wrap then leaves only a few px of slack
    # at each line end, which the chevron-column probe below depends on.
    $para2 = ($sentence * 2).Trim()
    $wrapOne = Get-BandH 'wrap me'
    $wrapTwo = Get-BandH $para2
    Assert ($wrapOne -gt 0 -and $wrapTwo -gt 0) "wrap: bands measured ($wrapOne / $wrapTwo px)"
    Assert (($wrapTwo - $wrapOne) -ge [int]($oneRow * 0.6)) `
        "T377: a plain paragraph wraps instead of clipping (+$($wrapTwo - $wrapOne) px, row ~$oneRow px)"

    # ...and is capped at 3 display lines, like a table cell: 12x the text is
    # no taller than 8x, and both stay within one line plus two.
    $wrap8 = Get-BandH ($sentence * 8).Trim()
    $wrap12 = Get-BandH ($sentence * 12).Trim()
    Assert ($wrap12 -eq $wrap8) "T377: a paragraph caps at 3 wrapped lines (8x $wrap8 == 12x $wrap12 px)"
    Assert ($wrap8 -le ($wrapOne + 2 * $oneRow)) `
        "T377: the capped paragraph stays within 3 lines ($wrap8 px, 1-line $wrapOne px, row ~$oneRow px)"

    # A heading wraps in ITS font (the tokenizer used to measure every run in
    # the base font, which breaks a heading at the wrong words).
    $headOne = Get-BandH '# head'
    $headTwo = Get-BandH ('# ' + $para2)
    Assert (($headTwo - $headOne) -ge [int]($oneRow * 0.6)) `
        "T377: a heading wraps (+$($headTwo - $headOne) px, row ~$oneRow px)"

    # List rows wrap too - bullet AND checkbox. The leading "-" would bind as a
    # flag on the CLI, so both forms carry a one-line prefix block; that prefix
    # is in the baseline as well, so the delta is the wrap and nothing else.
    $bulOne = Get-BandH "list:\n- item"
    $bulTwo = Get-BandH ("list:\n- " + $para2)
    Assert (($bulTwo - $bulOne) -ge [int]($oneRow * 0.6)) `
        "T377: a bullet list row wraps (+$($bulTwo - $bulOne) px, row ~$oneRow px)"
    # A task-list row used to be pinned to one line on the grounds that its
    # native checkbox cannot reflow. The checkbox is the item's MARKER, drawn in
    # the shared gutter - the content beside it wraps like any other row.
    $chkOne = Get-BandH "list:\n- [x] item"
    $chkTwo = Get-BandH ("list:\n- [x] " + $para2)
    Assert (($chkTwo - $chkOne) -ge [int]($oneRow * 0.6)) `
        "T377: a checkbox list row wraps, keeping its box in the gutter (+$($chkTwo - $chkOne) px)"

    # The chevron owns the whole right strip: NOTHING may paint into the clear
    # gap left of its box. Pre-fix the content column ran to one card PADDING
    # (12 DIP) from the band edge, which is 20 DIP inside the chevron's own
    # column - so text crossed this gap on every long line.
    # It measures a SETTLED frame, not merely a frame (T787). On 2026-08-12 a
    # neutered run read `rightmost ink 196` here where every other run reads
    # ~640 - a first line broken at ~180px, which is the shape of a card
    # photographed before the new banner's content had been laid out at the
    # pane's width, not of a content column that stops short. A fixed sleep
    # cannot tell those two frames apart, so the probe now keeps capturing
    # until the reading is BOTH different from the frame the PREVIOUS banner
    # left on screen and identical across two consecutive captures, and fails
    # with the whole sequence of readings when it never settles. The retry
    # settles the FRAME, never the verdict: a genuinely short column or a
    # genuinely inked gap reads the same on every capture, so it settles
    # immediately and still fails.
    $ovPre = Get-Overlay $appPid $top
    $preBand = $null
    if ($ovPre) {
        $g0 = Get-T377Geometry -Overlay $ovPre
        $shot0 = Get-TestWindowPixels -Window ([IntPtr]$ovPre.Hwnd) -Sync
        try {
            if ((Get-TestDistinctColors -Shot $shot0 -Whole) -ge 8) {
                $preBand = Measure-T377Band -Shot $shot0 -Geometry $g0
            }
        } finally { Close-TestWindowPixels -Shot $shot0 }
    }

    # argv-audit: $para2 is the literal $sentence repeated twice.
    & $exe +set-banner --target=bw "$para2\ntail" | Out-Null
    $null = Wait-Banner 'bw' 0 "$para2`ntail"
    Start-Sleep -Milliseconds 300
    $ovW = Get-Overlay $appPid $top
    if (-not $ovW) {
        $script:fail += 2
        Write-Host 'FAIL  T377 chevron-column probe: no overlay' -ForegroundColor Red
    } else {
        $g = Get-T377Geometry -Overlay $ovW
        # A recreated or resized overlay makes the pre-frame's pixels a
        # different picture, so the freshness half of the settle is dropped
        # rather than compared against the wrong bitmap.
        if ($preBand -and ($ovPre.Hwnd -ne $ovW.Hwnd -or $ovPre.Width -ne $ovW.Width)) { $preBand = $null }
        Write-Host ("INFO  T377 probe: chevronL=$($g.ChevronL) gap=$($g.Gap) " +
            "row=$($g.RowTop)..$($g.RowTop + $g.Line) ref=$($g.RefX) " +
            "(overlay $($ovW.Width)x$($ovW.Height))")

        $band = $null
        $prev = $null
        $seq = @()
        $stall = 'the reading never stopped changing'
        for ($att = 1; $att -le 8; $att++) {
            $shotW = Get-TestWindowPixels -Window ([IntPtr]$ovW.Hwnd) -Sync
            try {
                if ((Get-TestDistinctColors -Shot $shotW -Whole) -lt 8) {
                    $seq += 'blank'
                    $prev = $null
                    $stall = 'the capture held no content'
                } else {
                    $m = Measure-T377Band -Shot $shotW -Geometry $g
                    $seq += "$($m.RightMost)/$($m.GapInk)"
                    $fresh = (-not $preBand) -or ($m.Signature -ne $preBand.Signature)
                    if (-not $fresh) {
                        $stall = 'every frame was still the PREVIOUS banner'
                    } elseif ($prev -and $prev.Signature -eq $m.Signature) {
                        $band = $m
                        break
                    }
                    $prev = $m
                }
            } finally { Close-TestWindowPixels -Shot $shotW }
            Start-Sleep -Milliseconds 250
        }
        if (-not $band) {
            $script:fail += 2
            Write-Host ("FAIL  T377 chevron-column probe: no settled frame in $($seq.Count) captures " +
                "- $stall (rightmost/gapInk: $($seq -join ' '))") -ForegroundColor Red
        } else {
            Write-Host ("INFO  T377 probe: gapInk=$($band.GapInk) rightmostInk=$($band.RightMost) " +
                "$($band.FirstGapPx) [settled after $($seq.Count): $($seq -join ' ')]")
            Assert ($band.RightMost -ge ($g.ChevronL - $g.Gap - 5 * $g.Line)) `
                "T377: the wrapped line really fills the content column (rightmost ink $($band.RightMost), column ends $($g.ChevronL - $g.Gap))"
            Assert ($band.GapInk -eq 0) `
                "T377: nothing paints into the chevron's reserved column ($($band.GapInk) ink px$(if($band.FirstGapPx){" first $($band.FirstGapPx)"}))"
        }
    }
    Assert (-not ($app.Process -and $app.Process.HasExited)) 'T377 section: GUI alive'

    & $exe +set-banner --target=bw --clear | Out-Null
    $null = Wait-Banner 'bw' 0 'NONE'
    Set-TestWindowPos -Window $top -X 100 -Y 100 -Width 1100 -Height 700 | Out-Null
    Start-Sleep -Milliseconds 900

    # --- 6i. T165: banner links have a hover affordance and an action menu ----
    # Mac parity (BannerText + BannerLinkOpener): a link's underline is DOTTED
    # at rest and SOLID while the pointer is over it, and a right-click opens
    # the action menu whose FIRST row is by contract the left-click default.
    #
    # Oracles, in order of how much they can be trusted on this desktop:
    #   * the rule itself, from the overlay's own capture. The link label is
    #     ALL CAPS on purpose - no descender can put glyph ink on the
    #     underline row and turn a dotted rule into a "solid" one.
    #   * the hover STATE, from the `banner link hover=` debug line, the same
    #     deal as 6f's chevron: hover cannot survive to a capture here, so the
    #     trigger is read from the log and the pixels are probed separately.
    #   * the MENU, read live out of the tracking popup with MN_GETHMENU.
    #   * Ctrl+click, end to end: the pane count in `+list --json` goes up and
    #     the new pane is a VIEWER. That is the whole modifier scheme's payoff
    #     and it needs no pixels at all.
    $linkLabel = 'LINKLINKLINK'
    & $exe +set-banner --target=bw "[$linkLabel](about:blank)" | Out-Null
    $null = Wait-Banner 'bw' 0 "[$linkLabel](about:blank)"
    Start-Sleep -Milliseconds 700
    $ovL = Get-Overlay $appPid $top
    if (-not $ovL) {
        $script:fail += 1
        Write-Host 'FAIL  T165: no banner overlay for the link banner' -ForegroundColor Red
    } else {
        $lHwnd = [IntPtr]$ovL.Hwnd
        $lScale = (Get-TestWindowDpi -Window $lHwnd) / 96.0
        $lMargin = Get-TestChromeDip -Dip 12.0 -Scale $lScale
        $lPad = Get-TestChromeDip -Dip 12.0 -Scale $lScale
        $lLine = Get-TestChromeDip -Dip 20.0 -Scale $lScale
        # A single-line banner is NOT collapsible, so there is no chevron and
        # content starts at one margin + one padding, on the first text row.
        $lx = $lMargin + $lPad
        $ly = $lMargin + $lPad + [int][Math]::Truncate($lLine / 2)
        Write-Host "INFO  T165 link box: x=$lx rowCy=$ly (overlay $($ovL.Width)x$($ovL.Height) scale=$lScale)"

        # Link-colored ink: link_fg is a blue (RGB 90,160,255 on dark), the
        # card wash is a near-neutral grey, so B-R separates them with room to
        # spare and needs no absolute constant.
        function Measure-LinkRows($shot) {
            $rows = @{}
            for ($py = 0; $py -lt $shot.Height; $py++) {
                $n = 0; $lo = -1; $hi = -1
                for ($px = 0; $px -lt $shot.Width; $px++) {
                    $c = $shot.Bitmap.GetPixel($px, $py)
                    if (([int]$c.B - [int]$c.R) -gt 40) {
                        $n++
                        if ($lo -lt 0) { $lo = $px }
                        $hi = $px
                    }
                }
                if ($n -gt 0) { $rows[$py] = [pscustomobject]@{ N = $n; Lo = $lo; Hi = $hi } }
            }
            return $rows
        }
        # The underline is the BOTTOM-most link-colored row: it sits at the
        # foot of the text box, under every (capital) glyph.
        function Measure-RuleRow($s) {
            if ($null -eq $s) { return $null }
            if ((Get-TestDistinctColors -Shot $s -Whole) -lt 8) { return $null }
            $rows = Measure-LinkRows $s
            if ($rows.Count -eq 0) { return $null }
            $last = ($rows.Keys | Sort-Object)[-1]
            return $rows[$last]
        }
        function Get-RuleRow {
            $s = Get-TestWindowPixels -Window $lHwnd -Sync
            try { return Measure-RuleRow $s } finally { Close-TestWindowPixels -Shot $s }
        }

        # Park the pointer away from the link first, so "at rest" really is.
        Send-TestMouse -Window $top -Target $lHwnd -X ($ovL.Left + $ovL.Width - $lMargin - 2) -Y ($ovL.Top + $ly) -Action move | Out-Null
        Start-Sleep -Milliseconds 250
        $rest = Get-RuleRow
        if ($null -eq $rest) {
            $script:fail += 2
            Write-Host 'FAIL  T165: no link-colored ink in the overlay capture at all' -ForegroundColor Red
        } else {
            $span = $rest.Hi - $rest.Lo + 1
            Write-Host "INFO  T165 rest rule: ink=$($rest.N) span=$span ($($rest.Lo)..$($rest.Hi))"
            Assert ($span -gt 4 * $lScale) `
                "T165: a link carries an underline rule at rest (span $span px)"
            # DOTTED, not solid: the rule's own ink covers well under its span.
            # The pattern is 1 on / 2 off, so a solid rule would score ~1.0 and
            # this discriminates at any DPI.
            Assert ($rest.N -le [int]($span * 0.6)) `
                "T165: that rule is DOTTED at rest, not solid ($($rest.N) ink px over a $span px span)"
            # (No second -NegativeControl inversion here: the pair of
            # assertions above and the solid-on-hover one below already
            # discriminate in BOTH directions, which is what a negative
            # control buys. The script's one inverted assertion stays the band
            # oracle in section 3.)

            # Hover: the state machine, from the debug log.
            $linkLogged = $false
            if (Test-Path $errlog) {
                Clear-Content $errlog -ErrorAction SilentlyContinue
                Send-TestMouse -Window $top -Target $lHwnd -X ($ovL.Left + $lx + 2) -Y ($ovL.Top + $ly) -Action move | Out-Null
                Start-Sleep -Milliseconds 300
                Send-TestMouse -Window $top -Target $lHwnd -X ($ovL.Left + $ovL.Width - $lMargin - 2) -Y ($ovL.Top + $ly) -Action move | Out-Null
                Start-Sleep -Milliseconds 300
                $lLines = @(Select-String -Path $errlog -Pattern 'banner link hover=(true|false)' -ErrorAction SilentlyContinue |
                            ForEach-Object { $_.Matches[0].Groups[1].Value })
                $linkLogged = ($lLines -contains 'true')
                if ($linkLogged) {
                    Write-Host "INFO  T165 link hover log: $($lLines -join ',')"
                    Assert ($lLines[0] -eq 'true') 'T165: moving onto a link sets the hover'
                    Assert ($lLines -contains 'false') 'T165: ...and moving off clears it rather than latching'
                }
            }
            if (-not $linkLogged) {
                Note-Skip 'T165 hover trigger: no debug oracle in the log (release build?)'
            }

            # ...and the RULE going solid. This used to race the un-hover and
            # SKIP when it lost, which was always - see 6f. T282's hovered-frame
            # capture ends that: the app paints the frame with the link hovered
            # on one GUI-thread stack, so the leave cannot be drained first.
            # (The zig test "banner overlay: a link's underline is dotted at
            # rest and solid on hover" still asserts the same transition against
            # a DIB with only `hover_link` different; this is that claim on the
            # real, composited overlay.)
            $hotShot = Get-TestHoverCapture -Hwnd $lHwnd -X ($ovL.Left + $lx + 2) -Y ($ovL.Top + $ly)
            $hot = Measure-RuleRow $hotShot
            Close-TestHoverCapture $hotShot
            Write-Host "INFO  T165 hot rule: ink=$(if($hot){$hot.N}) span=$(if($hot){$hot.Hi - $hot.Lo + 1})"
            Assert ($null -ne $hot -and $hot.N -gt $rest.N) `
                "T165: hovering fills the rule in ($($rest.N) -> $(if($hot){$hot.N}) ink px; $(Get-LastHoverCaptureError))"
            Assert ($null -ne $hot -and $hot.N -gt [int]($span * 0.8)) `
                "T165: ...to a SOLID rule, not merely a denser dotted one ($(if($hot){$hot.N}) ink px over a $span px span)"
        }

        # The action menu. Right-click ON the link opens it; right-click on
        # empty card does NOT (the banner has no menu of its own).
        Send-TestMouse -Window $top -Target $lHwnd -X ($ovL.Left + $lx + 2) -Y ($ovL.Top + $ly) `
            -Button right -Action up | Out-Null
        $menu = Wait-TestPopupMenu -ProcessId $appPid -TimeoutMs 4000
        Assert ($menu -ne [IntPtr]::Zero) 'T165: right-clicking a banner link opens a menu'
        if ($menu -ne [IntPtr]::Zero) {
            $r = Invoke-TestMessage -Window $menu -Message 0x01E1  # MN_GETHMENU
            $items = if ($r -eq [long]::MinValue -or $r -eq 0) { @() } else { [BannerMenuRead]::Items([IntPtr]$r) }
            Write-Host "      link menu items: $($items -join ' | ')"
            $expected = @(
                'Open in Default Browser', '---',
                'Open in Side Pane', 'Open in New Window', '---',
                'Copy Link'
            )
            Assert (($items -join '|') -eq ($expected -join '|')) `
                'T165: the web-link menu carries exactly the Mac-parity rows, in order'
            Assert ($items[0] -eq 'Open in Default Browser') `
                'T165: the first row IS the left-click default (menu contract)'
            # Dismiss without choosing: nothing here should actually launch a
            # browser on the user's box. WM_CANCELMODE goes to the window that
            # OWNS the menu — the SURFACE, since a WS_EX_NOACTIVATE overlay
            # cannot own a menu that takes the keyboard. Sent to the overlay
            # instead it is a no-op, the GUI thread stays parked inside
            # TrackPopupMenuEx, and every input-driven section after this one
            # fails for reasons that have nothing to do with what it tests —
            # which is why the dismissal is ASSERTED and not assumed.
            $paneForCancel = Get-Pane $top 0
            if ($paneForCancel) {
                [void](Invoke-TestMessage -Window ([IntPtr]$paneForCancel.Hwnd) -Message 0x001F)  # WM_CANCELMODE
            }
            $gone = $false
            for ($t = 0; $t -lt 40; $t++) {
                if ((Get-TestWindow -ProcessId $appPid -Class '#32768') -eq [IntPtr]::Zero) { $gone = $true; break }
                Start-Sleep -Milliseconds 50
            }
            Assert $gone 'T165: the link menu dismisses without choosing a row'
        }

        # Ctrl+click opens a VIEWER side pane - the modifier scheme, end to
        # end, with `+list --json` as the oracle rather than a pixel.
        $before = @(Get-Leaves (Get-Win 'bw').tabs[0].splits).Count
        Send-TestMouse -Window $top -Target $lHwnd -X ($ovL.Left + $lx + 2) -Y ($ovL.Top + $ly) `
            -Action up -Modifiers ctrl | Out-Null
        $after = $before
        $viewers = 0
        for ($t = 0; $t -lt 25; $t++) {
            Start-Sleep -Milliseconds 200
            $w = Get-Win 'bw'
            if (-not $w) { continue }
            $leaves = @(Get-Leaves $w.tabs[0].splits)
            $after = $leaves.Count
            $viewers = @($leaves | Where-Object { $_.type -eq 'viewer' }).Count
            if ($viewers -ge 1) { break }
        }
        Write-Host "INFO  T165 ctrl+click: panes $before -> $after, viewers=$viewers"
        Assert ($after -eq $before + 1) "T165: Ctrl+click on a link splits a new pane ($before -> $after)"
        Assert ($viewers -ge 1) 'T165: ...and that pane is a VIEWER, pointed at the link'
        # Put the window back to one pane for the sections that follow.
        $w = Get-Win 'bw'
        if ($w) {
            foreach ($leaf in @(Get-Leaves $w.tabs[0].splits)) {
                if ($leaf.type -eq 'viewer') {
                    # Each object stringified before Out-String (T526).
                    $co = (& $exe +close --target=$($leaf.id) 2>&1 | ForEach-Object { $_.ToString() } | Out-String).Trim()
                    Write-Host "INFO  T165 +close $($leaf.id): exit=$LASTEXITCODE '$co'"
                }
            }
        }
        Start-Sleep -Milliseconds 800
        $w = Get-Win 'bw'
        $left = if ($w) { @(Get-Leaves $w.tabs[0].splits | Where-Object { $_.type -eq 'viewer' }).Count } else { -1 }
        Assert ($left -eq 0) "T165: +close by leaf id takes the viewer away again (viewers left: $left)"
    }
    Assert (-not ($app.Process -and $app.Process.HasExited)) 'T165 section: GUI alive'
    & $exe +set-banner --target=bw --clear | Out-Null
    $null = Wait-Banner 'bw' 0 'NONE'

    # --- 6j. T539: a BARE path in banner text is a link -----------------------
    # The user's report: a path printed into a banner by a tool did nothing
    # when clicked, because only [label](target) ever became a link here -
    # win32 had no autolink pass at all. Mac autolinks bare paths and URLs;
    # this is that pass, with the Windows-native spellings added.
    #
    # Three oracles, all of them BINARY and none of which launches anything
    # on the user's box:
    #   * the right-click MENU: a menu opens at all only over a link, and its
    #     first row is by contract the left-click default - so "Reveal in
    #     File Explorer" IS the promise that a plain click reveals the file
    #     rather than opening it.
    #   * Ctrl+click, end to end: a viewer pane pointed at that exact path,
    #     which proves the TARGET carried the whole path, backslashes and all.
    #   * the negative control, the other direction: the same text with its
    #     drive prefix removed opens NO menu at the same spot. The sigil IS
    #     the signal, and prose must never sprout links.
    #
    # Deliberately NOT a pixel count of link-colored ink, which is what this
    # section tried first: ClearType fringes put a few blue-dominant pixels
    # on the edge of every glyph, so plain text scored 393 "link" px against
    # a real link's 2413 and the two could not be told apart by a threshold
    # that would survive a font or theme change. 6i's rule-row oracle is the
    # one that works in pixels, and it is already asserted there.
    $t539Path = Join-Path $env:TEMP 'ghoztty-t539-target.md'
    Set-Content -LiteralPath $t539Path -Value '# T539 target' -Encoding ascii
    & $exe +set-banner --target=bw $t539Path | Out-Null
    $null = Wait-Banner 'bw' 0 $t539Path
    Start-Sleep -Milliseconds 700
    $ovA = Get-Overlay $appPid $top
    if (-not $ovA) {
        $script:fail += 1
        Write-Host 'FAIL  T539: no banner overlay for the bare-path banner' -ForegroundColor Red
    } else {
        $aHwnd = [IntPtr]$ovA.Hwnd
        $aScale = (Get-TestWindowDpi -Window $aHwnd) / 96.0
        $aPad = (Get-TestChromeDip -Dip 12.0 -Scale $aScale) * 2
        $aLine = Get-TestChromeDip -Dip 20.0 -Scale $aScale
        $ay = $aPad + [int][Math]::Truncate($aLine / 2)

        Write-Host "INFO  T539 overlay $($ovA.Width)x$($ovA.Height) scale=$aScale, probing at x=$($aPad + 2) y=$ay"

        # The menu says what a plain click would do. A FILE link leads with
        # Reveal - which is the whole of what T539 asked for.
        Send-TestMouse -Window $top -Target $aHwnd -X ($ovA.Left + $aPad + 2) -Y ($ovA.Top + $ay) `
            -Button right -Action up | Out-Null
        $menuA = Wait-TestPopupMenu -ProcessId $appPid -TimeoutMs 4000
        Assert ($menuA -ne [IntPtr]::Zero) 'T539: right-clicking the autolinked path opens a menu'
        if ($menuA -ne [IntPtr]::Zero) {
            $r = Invoke-TestMessage -Window $menuA -Message 0x01E1  # MN_GETHMENU
            $itemsA = if ($r -eq [long]::MinValue -or $r -eq 0) { @() } else { [BannerMenuRead]::Items([IntPtr]$r) }
            Write-Host "      T539 menu items: $($itemsA -join ' | ')"
            Assert ($itemsA.Count -gt 0 -and $itemsA[0] -eq 'Reveal in File Explorer') `
                'T539: ...and it is a FILE menu, so a plain click reveals in Explorer'
            Assert ($itemsA -contains 'Copy Path') 'T539: the file menu offers Copy Path'
            $paneForCancel = Get-Pane $top 0
            if ($paneForCancel) {
                [void](Invoke-TestMessage -Window ([IntPtr]$paneForCancel.Hwnd) -Message 0x001F)  # WM_CANCELMODE
            }
            $goneA = $false
            for ($t = 0; $t -lt 40; $t++) {
                if ((Get-TestWindow -ProcessId $appPid -Class '#32768') -eq [IntPtr]::Zero) { $goneA = $true; break }
                Start-Sleep -Milliseconds 50
            }
            Assert $goneA 'T539: the file menu dismisses without choosing a row'
        }

        # Ctrl+click: a viewer pane pointed at the path itself.
        $beforeA = @(Get-Leaves (Get-Win 'bw').tabs[0].splits).Count
        Send-TestMouse -Window $top -Target $aHwnd -X ($ovA.Left + $aPad + 2) -Y ($ovA.Top + $ay) `
            -Action up -Modifiers ctrl | Out-Null
        $viewerUrl = $null
        for ($t = 0; $t -lt 25; $t++) {
            Start-Sleep -Milliseconds 200
            $w = Get-Win 'bw'
            if (-not $w) { continue }
            $v = @(Get-Leaves $w.tabs[0].splits | Where-Object { $_.type -eq 'viewer' })
            if ($v.Count -ge 1) { $viewerUrl = $v[0].url; break }
        }
        Write-Host "INFO  T539 ctrl+click viewer url: $viewerUrl (panes were $beforeA)"
        Assert ($null -ne $viewerUrl) 'T539: Ctrl+click on the autolinked path opens a viewer pane'
        Assert ($viewerUrl -and ($viewerUrl -replace '/', '\') -eq $t539Path) `
            "T539: ...pointed at the whole path (got '$viewerUrl')"
        $w = Get-Win 'bw'
        if ($w) {
            foreach ($leaf in @(Get-Leaves $w.tabs[0].splits)) {
                if ($leaf.type -eq 'viewer') { & $exe +close --target=$($leaf.id) | Out-Null }
            }
        }
        Start-Sleep -Milliseconds 800

        # Negative control: the SAME path with its drive prefix removed is
        # not a link, so the same right-click lands on prose and no menu
        # opens. Same text, same pixel, one sigil of difference.
        $t539Plain = $t539Path.Substring(3)
        # argv-audit: $t539Plain is the TEMP path above with its drive prefix removed.
        & $exe +set-banner --target=bw $t539Plain | Out-Null
        $null = Wait-Banner 'bw' 0 $t539Plain
        Start-Sleep -Milliseconds 700
        Send-TestMouse -Window $top -Target $aHwnd -X ($ovA.Left + $aPad + 2) -Y ($ovA.Top + $ay) `
            -Button right -Action up | Out-Null
        $menuP = Wait-TestPopupMenu -ProcessId $appPid -TimeoutMs 2500
        Assert ($menuP -eq [IntPtr]::Zero) `
            'T539: the same path with no drive prefix stays prose (no link menu)'
        if ($menuP -ne [IntPtr]::Zero) {
            $paneForCancel = Get-Pane $top 0
            if ($paneForCancel) {
                [void](Invoke-TestMessage -Window ([IntPtr]$paneForCancel.Hwnd) -Message 0x001F)
            }
            Start-Sleep -Milliseconds 400
        }
    }
    Remove-Item -LiteralPath $t539Path -ErrorAction SilentlyContinue
    Assert (-not ($app.Process -and $app.Process.HasExited)) 'T539 section: GUI alive'
    & $exe +set-banner --target=bw --clear | Out-Null
    $null = Wait-Banner 'bw' 0 'NONE'

    # --- 6k. T758: a dot-relative autolink follows the pane's `cd` -------------
    # T539 resolved `.\…` at the moment the banner text was SET and froze that
    # answer into the link. Mac's banner parser takes the pane's cwd on every
    # render pass, so the same text means the new directory the moment the
    # pane `cd`s. This section is that difference, end to end: ONE banner, set
    # once, clicked twice, from two different directories.
    #
    # The oracle is 6j's — the Ctrl+click viewer url, read back from
    # `+list --json` — because it is the only one that reports the TARGET
    # rather than the ink, and the ink never changes here: the link's text is
    # what the user typed both times.
    #
    # The pane's shell is cmd.exe, which reports no OSC 7 at all, so this also
    # exercises the harder half (the OS-level cwd read) rather than the
    # shell-integration path that a pwsh pane would take.
    $t758A = Join-Path $env:TEMP 'ghoztty-t758-a'
    $t758B = Join-Path $env:TEMP 'ghoztty-t758-b'
    New-Item -ItemType Directory -Force -Path $t758A | Out-Null
    New-Item -ItemType Directory -Force -Path $t758B | Out-Null
    Set-Content -LiteralPath (Join-Path $t758A 't758.md') -Value '# T758 in A' -Encoding ascii
    Set-Content -LiteralPath (Join-Path $t758B 't758.md') -Value '# T758 in B' -Encoding ascii

    # Poll `+list` until the pane reports the directory we just cd'd it into.
    function Wait-PaneCwd([string]$target, [int]$i, [string]$want) {
        for ($t = 0; $t -lt 30; $t++) {
            $w = Get-Win $target
            if ($w) {
                $leaves = @(Get-Leaves $w.tabs[0].splits)
                if ($leaves.Count -gt $i) {
                    $p = $leaves[$i].working_directory
                    if ($p -and ((($p -replace '/', '\').TrimEnd('\')) -ieq $want)) { return $true }
                }
            }
            Start-Sleep -Milliseconds 300
        }
        return $false
    }
    # Ctrl+click the banner's first line and return the viewer pane's url,
    # then close the viewer so the next click starts from one pane again.
    function Invoke-BannerCtrlClick($ov) {
        $ovH = [IntPtr]$ov.Hwnd
        $sc = (Get-TestWindowDpi -Window $ovH) / 96.0
        $pad = (Get-TestChromeDip -Dip 12.0 -Scale $sc) * 2
        $ln = Get-TestChromeDip -Dip 20.0 -Scale $sc
        Send-TestMouse -Window $top -Target $ovH -X ($ov.Left + $pad + 2) `
            -Y ($ov.Top + $pad + [int][Math]::Truncate($ln / 2)) -Action up -Modifiers ctrl | Out-Null
        $url = $null
        for ($t = 0; $t -lt 25; $t++) {
            Start-Sleep -Milliseconds 200
            $w = Get-Win 'bw'
            if (-not $w) { continue }
            $v = @(Get-Leaves $w.tabs[0].splits | Where-Object { $_.type -eq 'viewer' })
            if ($v.Count -ge 1) { $url = $v[0].url; break }
        }
        $w = Get-Win 'bw'
        if ($w) {
            foreach ($leaf in @(Get-Leaves $w.tabs[0].splits)) {
                if ($leaf.type -eq 'viewer') { & $exe +close --target=$($leaf.id) | Out-Null }
            }
        }
        Start-Sleep -Milliseconds 800
        return $url
    }

    # Address the pane by its own id, not by the window: 6j left a viewer pane
    # open and closed again, and "the window's focused pane" is not reliably
    # pane 0 after that.
    # `pushd`, not `cd`: the pane starts on the repo's drive and the scratch
    # directories are on the system one, and bare `cd` in cmd.exe changes the
    # directory WITHOUT changing the drive — it prints nothing and moves
    # nowhere. `pushd` crosses drives in cmd and in PowerShell alike.
    $t758Pane = @(Get-Leaves (Get-Win 'bw').tabs[0].splits)[0].id
    & $exe +send-keys --target=$t758Pane "pushd $t758A" Enter 2>&1 | Out-Null
    $inA = Wait-PaneCwd 'bw' 0 $t758A
    Write-Host "INFO  T758 pane $t758Pane cwd: $(@(Get-Leaves (Get-Win 'bw').tabs[0].splits)[0].working_directory) (wanted $t758A)"
    if (-not $inA) {
        # What the shell actually did with the line, which is the difference
        # between "the feature is broken" and "the pane never moved".
        foreach ($ln in @(& $exe +read --name=$t758Pane --lines=6 2>&1)) { Write-Host "INFO  T758 pane text | $ln" }
    }
    Assert $inA 'T758: the pane reports directory A after a cd'
    if (-not $inA) {
        Note-Skip 'T758: the pane never moved, so the re-resolve cannot be measured'
    } else {
        & $exe +set-banner --target=bw '.\t758.md' | Out-Null
        $null = Wait-Banner 'bw' 0 '.\t758.md'
        Start-Sleep -Milliseconds 700
        $ovR = $null
        for ($t = 0; $t -lt 20 -and -not $ovR; $t++) { $ovR = Get-Overlay $appPid $top; if (-not $ovR) { Start-Sleep -Milliseconds 200 } }
        if (-not $ovR) {
            $script:fail += 1
            Write-Host 'FAIL  T758: no banner overlay for the relative-path banner' -ForegroundColor Red
        } else {
            $urlA = Invoke-BannerCtrlClick $ovR
            Write-Host "INFO  T758 ctrl+click in A: $urlA"
            Assert ($urlA -and (($urlA -replace '/', '\') -ieq (Join-Path $t758A 't758.md'))) `
                "T758: the relative link resolves against the directory the pane is in (got '$urlA')"

            # The move. Same banner, untouched: only the pane's directory
            # changes, and the link has to change with it.
            Clear-Content $errlog -ErrorAction SilentlyContinue
            & $exe +send-keys --target=$t758Pane "pushd $t758B" Enter 2>&1 | Out-Null
            $inB = Wait-PaneCwd 'bw' 0 $t758B
            Assert $inB 'T758: the pane reports directory B after the second cd'
            $bannerStill = Wait-Banner 'bw' 0 '.\t758.md'
            Assert ($bannerStill -ceq '.\t758.md') "T758: ...and the banner TEXT is untouched by the cd (got '$bannerStill')"
            $urlB = Invoke-BannerCtrlClick $ovR
            Write-Host "INFO  T758 ctrl+click in B: $urlB"
            Assert ($urlB -and (($urlB -replace '/', '\') -ieq (Join-Path $t758B 't758.md'))) `
                "T758: the SAME banner text now points into the new directory (got '$urlB')"
            # The re-parse itself, from the log. `banner paint` is the probe
            # for whether the debug oracle exists at all — log.debug is
            # compiled out of a release build, and an absent line must read as
            # "not measured" rather than as "it did not happen".
            $t758Oracle = @(Select-String -Path $errlog -Pattern 'banner paint ' -ErrorAction SilentlyContinue).Count -gt 0
            if ($t758Oracle) {
                $reLines = @(Select-String -Path $errlog -Pattern 'banner cwd re-resolve' -ErrorAction SilentlyContinue).Count
                Assert ($reLines -gt 0) 'T758: ...because the banner re-parsed against the new cwd'
            }

            # The other direction: a banner with nothing relative in it cannot
            # mean anywhere else, so a cd must neither move its link nor make
            # it re-parse.
            $absPath = Join-Path $t758A 't758.md'
            & $exe +set-banner --target=bw $absPath | Out-Null
            $null = Wait-Banner 'bw' 0 $absPath
            Start-Sleep -Milliseconds 700
            Clear-Content $errlog -ErrorAction SilentlyContinue
            & $exe +send-keys --target=$t758Pane "pushd $t758A" Enter 2>&1 | Out-Null
            $null = Wait-PaneCwd 'bw' 0 $t758A
            $urlAbs = Invoke-BannerCtrlClick $ovR
            Write-Host "INFO  T758 ctrl+click on the absolute path after a cd: $urlAbs"
            Assert ($urlAbs -and (($urlAbs -replace '/', '\') -ieq $absPath)) `
                "T758: an absolute link is byte-identical after a cd (got '$urlAbs')"
            if ($t758Oracle) {
                $reAbs = @(Select-String -Path $errlog -Pattern 'banner cwd re-resolve' -ErrorAction SilentlyContinue).Count
                Assert ($reAbs -eq 0) `
                    'T758: ...and a banner with no relative link never re-parses on a cd'
            } else {
                Note-Skip 'T758 re-parse trigger: no debug oracle in the log (release build?)'
            }
        }
    }
    Remove-Item -LiteralPath $t758A -Recurse -Force -ErrorAction SilentlyContinue
    Remove-Item -LiteralPath $t758B -Recurse -Force -ErrorAction SilentlyContinue
    Assert (-not ($app.Process -and $app.Process.HasExited)) 'T758 section: GUI alive'
    & $exe +set-banner --target=bw --clear | Out-Null
    $null = Wait-Banner 'bw' 0 'NONE'

    # --- 7. per-pane: named split pane gets its own banner ---------------------
    # `--focus` (T1797): this section is about the FOCUSED pane being the split.
    & $exe +split --target=bw --name=bp1 --direction=down --focus | Out-Null
    Start-Sleep -Seconds 1
    & $exe +set-banner --target=bp1 "split banner" | Out-Null
    $b = Wait-Banner 'bw' 1 'split banner'
    Assert ($b -ceq 'split banner') "pane target: split pane banner set (got $b)"
    # T101: the strip band reserves the top of the SPLIT pane's slot too
    # (geometric pane index 1 = the lower pane of the down-split).
    $ovS = $null
    for ($t = 0; $t -lt 15 -and -not $ovS; $t++) { $ovS = Get-Overlay $appPid $top 1; if (-not $ovS) { Start-Sleep -Milliseconds 200 } }
    Assert ($null -ne $ovS) 'split pane: strip glued above the split pane (T101 band inside a split slot)'
    $b = Wait-Banner 'bw' 0 'NONE'
    Assert ($b -eq '(absent)') 'pane target: first pane untouched'

    # window target applies to the window's focused pane (the new split).
    & $exe +set-banner --target=bw "focused pane banner" | Out-Null
    $b = Wait-Banner 'bw' 1 'focused pane banner'
    Assert ($b -ceq 'focused pane banner') "window target hits the focused pane (got $b)"
    & $exe +set-banner --target=bp1 --clear | Out-Null

    # --- 7b. T2261: an UNFOCUSED pane's frozen copy stays under its dim -------
    # Mac stacks the unfocused-split dim over everything in the pane, the
    # frozen terminal included (SurfaceView's ZStack). The copy used to be
    # seated directly under the card, which put it ABOVE a dim the card
    # covers, so toggling an unfocused pane's banner showed the pane undimmed
    # for the length of the glide. The copy is up ~200ms and cannot be
    # photographed on the background desktop, so the order is read from the
    # app's own measurement taken the moment the copy is seated.
    $w7b = Get-Win 'bw'
    $p7b = @(Get-Leaves $w7b.tabs[0].splits)[0]
    & $exe +set-banner "--target=$($p7b.id)" "dimA\ndimB\ndimC" | Out-Null
    $null = Wait-Banner 'bw' 0 "dimA`ndimB`ndimC"
    Start-Sleep -Milliseconds 500
    $ov7b = Get-Overlay $appPid $top 0
    $dim7b = @(Get-TestWindows -ProcessId $appPid -Class 'GhozttyDimOverlay' | Where-Object { $_.Visible })
    Assert ($null -ne $ov7b) 'T2261: the unfocused pane carries a banner card'
    Assert ($dim7b.Count -ge 1) "T2261: the unfocused pane is dimmed ($($dim7b.Count) dim overlay(s) visible)"
    if ($ov7b -and $dim7b.Count -ge 1 -and (Test-Path $errlog)) {
        foreach ($dir in @('collapse', 'expand')) {
            Clear-Content $errlog -ErrorAction SilentlyContinue
            $ovNow = Get-Overlay $appPid $top 0
            if (-not $ovNow) { Assert $false "T2261 ($dir): overlay missing before the toggle"; continue }
            Send-TestMouse -Window $top -Target ([IntPtr]$ovNow.Hwnd) `
                -X ($ovNow.Left + [int]($ovNow.Width / 2)) -Y ($ovNow.Top + [int]($oneLineH / 2)) | Out-Null
            Start-Sleep -Milliseconds 700
            $seat = @(Select-String -Path $errlog -Pattern 'banner glide dim=(\w+)' -ErrorAction SilentlyContinue |
                ForEach-Object { $_.Matches[0].Groups[1].Value })
            Write-Host "INFO  T2261 $dir : dim=$($seat -join ',')"
            Assert ($seat.Count -eq 1) "T2261 ($dir): one frozen copy went up for the unfocused pane ($($seat.Count))"
            Assert ($seat.Count -eq 1 -and $seat[0] -eq 'over') `
                "T2261 ($dir): the pane's dim is stacked OVER the frozen copy, so the pane stays dimmed through the glide (dim=$($seat -join ','))"
            $dimAfter = @(Get-TestWindows -ProcessId $appPid -Class 'GhozttyDimOverlay' | Where-Object { $_.Visible })
            Assert ($dimAfter.Count -ge 1) `
                "T2261 ($dir): the toggle left the pane unfocused, so its dim stayed up ($($dimAfter.Count) visible)"
        }
    }
    & $exe +set-banner "--target=$($p7b.id)" --clear | Out-Null
    $null = Wait-Banner 'bw' 0 'NONE'

    # --- 7c. T2308: an UNFOCUSED pane's dim covers its banner too ------------
    # Mac's unfocused-split dim is the last layer of the pane, over the
    # terminal and the banner alike (SurfaceView's ZStack). Windows' wash used
    # to cover the terminal's window only, and the banner strip - in the band
    # the layout reserves ABOVE that window - stayed at full brightness, its
    # card stacked over the dim besides (T2261's negative control measured
    # dim=under). The background desktop cannot photograph a composite, so
    # the two halves of "the banner is dimmed" are read as geometry (the wash
    # spans the strip's band) and z-order (EnumWindows lists top-to-bottom:
    # the wash is above the strip). Negative control:
    # DimOverlay.T2308_NEUTERED = true turns exactly the band-top and the
    # stacking rows red (measured 2026-10-27: 2 FAILURE(S), 179 passed; dim
    # top 237 against strip top 154, z index dim=1 strip=0).
    & $exe +set-banner "--target=$($p7b.id)" "dim covers me" | Out-Null
    $null = Wait-Banner 'bw' 0 'dim covers me'
    Start-Sleep -Milliseconds 500
    $ov7c = Get-Overlay $appPid $top 0
    Assert ($null -ne $ov7c) 'T2308: the unfocused pane carries a banner strip'
    if ($ov7c) {
        $z7c = @(Get-TestWindows -ProcessId $appPid -Class '*')
        $dim7c = @($z7c | Where-Object {
                $_.Class -eq 'GhozttyDimOverlay' -and $_.Visible -and
                [math]::Abs($_.Left - $ov7c.Left) -le 2 -and
                $_.Bottom -gt $ov7c.Bottom })
        Assert ($dim7c.Count -eq 1) "T2308: one dim wash over the unfocused pane ($($dim7c.Count))"
        if ($dim7c.Count -eq 1) {
            $d = $dim7c[0]
            Write-Host "INFO  T2308 strip=($($ov7c.Left),$($ov7c.Top))-($($ov7c.Right),$($ov7c.Bottom)) dim=($($d.Left),$($d.Top))-($($d.Right),$($d.Bottom))"
            Assert ([math]::Abs($d.Top - $ov7c.Top) -le 1) `
                "T2308: the wash starts at the top of the banner band, so the strip is dimmed (dim top $($d.Top), strip top $($ov7c.Top))"
            Assert ([math]::Abs($d.Right - $ov7c.Right) -le 2) `
                "T2308: the wash spans the strip's full width (dim right $($d.Right), strip right $($ov7c.Right))"
            $iDim = [array]::IndexOf(@($z7c | ForEach-Object { $_.Hwnd }), $d.Hwnd)
            $iOv = [array]::IndexOf(@($z7c | ForEach-Object { $_.Hwnd }), $ov7c.Hwnd)
            Assert ($iDim -ge 0 -and $iOv -ge 0 -and $iDim -lt $iOv) `
                "T2308: the wash is stacked OVER the banner strip (z index dim=$iDim strip=$iOv)"
        }
    }
    & $exe +set-banner "--target=$($p7b.id)" --clear | Out-Null
    $null = Wait-Banner 'bw' 0 'NONE'

    # --- 8. markdown link renders (overlay still paints with styles) ----------
    # (Rendering correctness is pinned by the banner_markdown unit tests; here
    # we only prove a styled multi-run banner paints without crashing.)
    & $exe +set-banner --target=bw "**b** *i* __u__ ``c`` [l](https://x.io)" | Out-Null
    Start-Sleep -Milliseconds 800
    Assert (-not ($app.Process -and $app.Process.HasExited)) 'styled banner: GUI alive after paint'
    & $exe +set-banner --target=bw --clear | Out-Null


    # --- 9. OSC 7778 round-trip from inside the pane ---------------------------
    # Spaces in the payload are built with [char]32: PS 5.1 mangles embedded
    # quotes when spawning natives, splitting spaced args, and +send-keys
    # concatenates positionals without separators.
    $oscSet = "powershell -NoProfile -Command `"[console]::Write([char]27+']7778;osc'+[char]32+'banner'+[char]32+'works'+[char]7)`""
    # T782: NOT `& $exe ... $oscSet ...` - this payload carries two `"`,
    # which PowerShell 5.1 copies through unescaped.
    $null = Invoke-NativeExact -FilePath $exe -Arguments @(
        '+send-keys', '--target=bp1', $oscSet, 'Enter')
    $b = Wait-Banner 'bw' 1 'osc banner works'
    Assert ($b -ceq 'osc banner works') "OSC 7778 sets the banner (got $b)"
    $oscClear = "powershell -NoProfile -Command `"[console]::Write([char]27+']7778;'+[char]7)`""
    # T782: NOT `& $exe ... $oscClear ...` - this payload carries two `"`,
    # which PowerShell 5.1 copies through unescaped.
    $null = Invoke-NativeExact -FilePath $exe -Arguments @(
        '+send-keys', '--target=bp1', $oscClear, 'Enter')
    $b = Wait-Banner 'bw' 1 'NONE'
    Assert ($b -eq '(absent)') 'OSC 7778 empty text clears'

    # --- 10. unknown target errors ---------------------------------------------
    & $exe +set-banner --target=nosuch "x" 2>$null | Out-Null
    Assert ($LASTEXITCODE -ne 0) 'unknown target: nonzero exit'

    # --- 11. editor dialog: ctrl+shift+b opens, ctrl+enter commits, esc cancels
    # Pre-migration this section sat behind `if (foreground grab failed) { SKIP
    # }`, so a busy box scored it without running it. On the test desktop the
    # chord always lands, so a chooser that does not open is a real failure.
    & $exe +set-banner --target=bw "prefill" | Out-Null
    $null = Wait-Banner 'bw' 1 'prefill'  # focused pane is still bp1's slot
    # The chord goes to the pane the APP considers active: GhozttyWindow hands
    # WM_KEYDOWN to DefWindowProc and only forwards FOCUS to that pane, so a
    # posted key aimed at the window itself is silently dropped (T217 batch 3).
    Focus-TestWindow -Window $top | Out-Null
    $focused = [IntPtr](Get-TestFocusedWindow -Window $top)
    Assert ((Get-TestWindowClass -Window $focused) -eq 'GhozttyTerminal') 'the window forwarded focus to a terminal surface'
    Send-TestKeys -Window $top -Target $focused -Modifiers ctrl, shift -Key B | Out-Null
    $dlg = Wait-TestWindow -ProcessId $appPid -Class 'GhozttyBannerDialog' -TimeoutMs 4000
    Assert ($dlg -ne [IntPtr]::Zero) 'ctrl+shift+b opens the banner editor'
    if ($dlg -ne [IntPtr]::Zero) {
        # The editor is modal over its window (EnableWindow(owner, 0)), and a
        # disabled owner is the only cross-process-safe form of that claim.
        Assert (-not (Test-TestWindowEnabled -Window $top)) 'the owner window is disabled while the editor is up'
        $edit = Get-TestChildWindow -Window $dlg -Class 'Edit'
        Assert ($edit -ne [IntPtr]::Zero) 'the editor has an EDIT control'
        # GetWindowTextW is cross-process cached and reads stale; WM_GETTEXT is
        # what actually asks the control (T217 batch 2).
        Assert ((Get-TestControlText -Control $edit) -eq 'prefill') "the editor opens prefilled with the current banner (got '$(Get-TestControlText -Control $edit)')"

        # Prefill is select-all (EM_SETSEL 0,-1); typing 'x' replaces it, which
        # is the assertion. Ctrl+Enter saves — sent as a real chord so the
        # dialog's GetKeyState(VK_CONTROL) sees ctrl on the shared input queue
        # (a posted modifier alone does not reach it).
        Send-TestControlText -Control $edit -Text 'x' | Out-Null
        Start-Sleep -Milliseconds 150
        Send-TestKeys -Window $dlg -Target $edit -Modifiers ctrl -Key Enter | Out-Null
        $b = Wait-Banner 'bw' 1 'x'
        Assert ($b -ceq 'x') "editor commit: typing replaced the selected prefill (got $b)"
        Assert ((@(Get-TestWindows -ProcessId $appPid -Class 'GhozttyBannerDialog')).Count -eq 0) 'editor closed after commit'
        Assert (Test-TestWindowEnabled -Window $top) 'the owner window is enabled again after the editor closes'

        # Escape cancels without applying.
        Focus-TestWindow -Window $top | Out-Null
        $focused = [IntPtr](Get-TestFocusedWindow -Window $top)
        Send-TestKeys -Window $top -Target $focused -Modifiers ctrl, shift -Key B | Out-Null
        $dlg2 = Wait-TestWindow -ProcessId $appPid -Class 'GhozttyBannerDialog' -TimeoutMs 4000
        Assert ($dlg2 -ne [IntPtr]::Zero) 'ctrl+shift+b reopens the editor'
        if ($dlg2 -ne [IntPtr]::Zero) {
            $edit2 = Get-TestChildWindow -Window $dlg2 -Class 'Edit'
            Send-TestControlText -Control $edit2 -Text 'y' | Out-Null
            Start-Sleep -Milliseconds 150
            Send-TestKeys -Window $dlg2 -Target $edit2 -Key Escape | Out-Null
            Start-Sleep -Milliseconds 400
            $b = Wait-Banner 'bw' 1 'x'
            Assert ($b -ceq 'x') "editor cancel: banner unchanged (got $b)"
            Assert ((@(Get-TestWindows -ProcessId $appPid -Class 'GhozttyBannerDialog')).Count -eq 0) 'editor closed after cancel'
        } else { $script:fail += 2 }
    } else {
        $script:fail += 8
    }

    # --- 12. app alive, +list responsive ---------------------------------------
    Assert (-not ($app.Process -and $app.Process.HasExited)) 'GUI process alive after all scenarios'
    $json = (& $exe +list --json 2>$null | Out-String).Trim()
    Assert ($json -match '"success":true') '+list still responds'
    Assert (-not (Test-TestDesktopLeak -ProcessId $appPid)) 'GUI never became visible on the interactive desktop'

    # --- 13. the same banner on the composition path (T2747) -------------------
    # A fresh instance with the composition present explicitly on (explicit
    # wins over the default either way, so this section means the same before
    # and after T2514's flip). The card is a visual inside the pane: no popup
    # may show, and its layout is read from the app's own lines - `banner
    # strip ... natural=` is the card's height (logged on both paths, only
    # when it changes), `banner paint h=` a frame rendered for it.
    Stop-RepoInstances
    $env:GHOZTTY_COMP_PRESENT = '1'
    $vlog = Join-Path $env:TEMP 'ghoztty-pane-banner-visual-stderr.log'
    Remove-Item $vlog -ErrorAction SilentlyContinue
    $vapp = Start-OnTestDesktop -Exe $exe -StdErr $vlog -Arguments @('--background=#101014', '--session-persistence=false', '--macos-pane-glass=false', '--macos-pane-header=false')
    $env:GHOZTTY_COMP_PRESENT = '0'
    Start-Sleep -Seconds 3
    $vPid = $vapp.Pid
    & $exe +new-window --target=bv | Out-Null
    $bvWin = $null
    for ($t = 0; $t -lt 25 -and -not $bvWin; $t++) {
        $bvWin = Get-Win 'bv'
        if (-not $bvWin) { Start-Sleep -Milliseconds 200 }
    }
    # The app holds its stderr open for writing: read it shared.
    $vText = {
        if (-not (Test-Path $vlog)) { return '' }
        $fs = [IO.File]::Open($vlog, 'Open', 'Read', 'ReadWrite')
        try { return (New-Object IO.StreamReader($fs)).ReadToEnd() } finally { $fs.Dispose() }
    }
    $vCount = { param($pat) [regex]::Matches((& $vText), $pat).Count }
    if (-not $bvWin -or ((& $vText) -match 'composition present unavailable')) {
        # A machine with no interop runs the popup path, which sections 1-12
        # already measured; there is no composition path here to measure.
        Note-Skip "13: no composition path on this machine (window=$([bool]$bvWin))"
    } else {
        # Set a banner and wait for the frame it produced; returns the card's
        # natural height from the last strip line (the line is only written
        # when the height changes, so an equal height keeps the previous one).
        $vSet = {
            param([string]$text)
            $paints = & $vCount 'banner paint h='
            # argv-audit: $text is this helper's parameter and every caller passes literal markdown (rows, a heading, a table - no quotes, no spaces at the ends).
            & $exe +set-banner --target=bv $text | Out-Null
            for ($t = 0; $t -lt 30; $t++) {
                Start-Sleep -Milliseconds 150
                if ((& $vCount 'banner paint h=') -gt $paints) { break }
            }
            Start-Sleep -Milliseconds 300
            $m = [regex]::Matches((& $vText), 'banner strip hwnd=\d+ natural=(\d+) band=\d+') | Select-Object -Last 1
            if ($m) { return [int]$m.Groups[1].Value }
            return 0
        }
        $h1 = & $vSet 'one line'
        $vis = @(Get-TestWindows -ProcessId $vPid -Class 'GhozttyBannerOverlay' | Where-Object Visible)
        Assert ((& $vCount 'banner path visual=true') -ge 1) '13: the banner took the composition path (log: banner path visual=true)'
        Assert ((& $vCount 'banner shown as visual w=\d+ h=\d+') -ge 1) '13: the card was rendered and shown as a visual (log)'
        Assert ($vis.Count -eq 0) "13: no banner popup is visible on the composition path ($($vis.Count))"
        $h3 = & $vSet 'line one\nline two\nline three'
        Assert ($h3 -gt $h1 -and $h1 -gt 0) "13: a 3-line card is taller than a 1-line card ($h1 -> $h3 px)"
        $h10 = & $vSet ((1..10 | ForEach-Object { "row $_" }) -join '\n')
        $h12 = & $vSet ((1..12 | ForEach-Object { "row $_" }) -join '\n')
        Assert ($h10 -gt $h3 -and $h12 -eq $h10) "13: a 12-line source is capped at the 10-line card ($h3 / $h10 / $h12 px)"
        $hPlain = & $vSet 'plain line'
        $hHead = & $vSet '# Heading line'
        Assert ($hHead -gt $hPlain -and $hPlain -gt 0) "13: an h1 heading card is taller than a plain one ($hPlain -> $hHead px)"
        $hTable = & $vSet '| a | b |\n|---|---|\n| 1 | 2 |\n| 3 | 4 |'
        Assert ($hTable -gt $hPlain -and $hTable -lt $h10) "13: a 4-line table renders as a multi-row card ($hPlain < $hTable < $h10 px)"
        # A second pane: the unfocused one keeps its own card on the visual path.
        $shownBefore = & $vCount 'banner shown as visual w=\d+ h=\d+'
        & $exe +split --target=bv --name=bv2 --direction=down --focus | Out-Null
        Start-Sleep -Milliseconds 800
        & $exe +set-banner --target=bv2 'second pane card' | Out-Null
        $two = $false
        for ($t = 0; $t -lt 30 -and -not $two; $t++) {
            Start-Sleep -Milliseconds 150
            $two = (& $vCount 'banner shown as visual w=\d+ h=\d+') -gt $shownBefore
        }
        $bvSplit = Get-Win 'bv'
        $vLeaves = if ($bvSplit) { @(Get-Leaves $bvSplit.tabs[0].splits) } else { @() }
        $vBanners = @($vLeaves | Where-Object { $_.banner })
        $vis = @(Get-TestWindows -ProcessId $vPid -Class 'GhozttyBannerOverlay' | Where-Object Visible)
        Assert ($two -and $vBanners.Count -eq 2 -and $vis.Count -eq 0) `
            "13: split - the new pane's card is a visual too and the unfocused pane keeps its banner (shown=$two banners=$($vBanners.Count) popups=$($vis.Count))"
        & $exe +set-banner --target=bv2 --clear | Out-Null
        $cleared = Wait-Banner 'bv' 1 'NONE'
        Assert ($cleared -eq '(absent)') "13: --clear on the composition path removes the banner (got $cleared)"
        $vErr = @((& $vText) -split "`n" | Where-Object { $_ -match 'panic|banner visual upload failed' })
        Assert ($vErr.Count -eq 0) "13: no panic and no failed visual upload ($($vErr -join ' | '))"
        Assert (-not ($vapp.Process -and $vapp.Process.HasExited)) '13: GUI process alive after the composition-path banners'
    }
} catch {
    # T1511: the foreground-leak check below is part of this run too, so this
    # try cannot END in `Complete-TestBody`. It SCORES its own throw instead -
    # the other half of the same rule: an unwind here can no longer reach a
    # green verdict.
    $script:fail++
    Write-Host "FAIL  the run terminated: $($_.Exception.Message)" -ForegroundColor Red
    Write-Host "      at $($_.InvocationInfo.ScriptLineNumber): $($_.InvocationInfo.Line.Trim())"
} finally {
    Remove-TestDesktop
    Stop-RepoInstances
}

# The user's actual complaint, asserted rather than assumed. Runs AFTER the
# cleanup, so it reads the surviving all-pids list — the live one is emptied by
# Remove-TestDesktop and would score against nothing (T217 batch 3).
$fgSeen = @(Stop-TestForegroundWatch)
$leaked = @(Get-TestLaunchedPids | Where-Object { $fgSeen -contains $_ })
Assert ($leaked.Count -eq 0) "no test-desktop app ever became foreground on the interactive desktop (saw $($leaked -join ','))"

# A -NegativeControl run that never reached the inverted assertion proves
# nothing, and would otherwise report a clean pass.
if ($NegativeControl -and -not $script:negReached) {
    Assert $false 'NEGATIVE CONTROL never reached its inverted assertion'
}

Complete-TestBody  # T1039: the last statement of the body an unwind can skip

# --- stamp (T783, row added by T835) --------------------------------------
# A green run RECORDS the content of every banner source it covers, so
# scripts\guard-due.ps1 can answer "has anything run this harness against the
# code as it now stands?". The banner's regressions are HORIZONTAL - a value
# column that stops halfway is invisible to every band-height oracle in this
# file - so these pixel probes are the only thing that can see them, and
# nothing else tied a BannerOverlay edit to running them.
# Stamped only on a CLEAN sweep: a run with skipped sections proved less than
# the whole harness claims. A red run leaves the stamp alone on purpose.
if ($script:fail -eq 0 -and -not $NegativeControl) {
    if ($script:skipped -gt 0) {
        Write-Host "  stamp NOT updated: $script:skipped section(s) skipped, so this run did not cover the whole harness"
    } else {
        & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $repo 'scripts\guard-due.ps1') `
            update -Guard pane-banner -Repo $repo 2>&1 | ForEach-Object { Write-Host "  $_" }
    }
}

Write-Host ''
Write-TestVerdict -Pass $script:pass -Fail $script:fail -Skipped $script:skipped
