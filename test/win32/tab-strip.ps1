# T202 acceptance: the tab strip's geometry, shape and selection idiom.
#
# The strip used to hand the LAST tab all the remaining width, so a single tab
# spanned the whole window - which flung the close button to the far edge,
# jammed the "+" against the tab, and stretched the selected-tab accent into a
# full-width blue rule under the strip. That rule is gone: a tab NEVER takes
# the remainder. The selected tab is a rounded-top chiclet filled with the
# CONTENT background (WinUI TabView's selection cue - no underline), the "+"
# travels with the last tab and the "=" menu button stays pinned right, with a
# real gap between the groups.
#
# T235 replaced the other half of that rule. A tab used to be its equal share
# of the strip clamped to [60, 200] DIP, and the 200 truncated titles while
# most of the strip sat empty (". Fix background p..." on a wide window). A tab
# is now its OWN CONTENT's width, floored at 60 DIP and capped at 50% OF THE
# TAB RUN - a proportion of the container, not a DIP constant - and falls back
# to the equal share only when the preferred widths do not all fit. So this
# script derives its expectations from the MEASURED tab and the measured run;
# the only place 200 DIP still appears is section 7, as the retired constant a
# long title must now be allowed to exceed.
# Measured target: docs/design/win32-tab-strip.md. Geometry: tab_strip_layout.zig.
#
# One hermetic GUI launch (--config-default-files=false, black background,
# --window-show-tab-bar=always so a SINGLE tab still shows the strip - the
# configuration the user screenshotted):
#   1. DPI scale from the window itself -> every DIP constant, including the
#      caption band T254 moved into the client area; the strip's height is then
#      the REMAINDER between that band and the pane child's top, so a wrong
#      caption offset fails loudly instead of skewing every measurement (T256).
#   2. A scanline near the BOTTOM of the strip (below the title baseline) is
#      pure content-black inside the selected chiclet and bar-gray outside it,
#      so one row of pixels yields the selected tab's exact extent.
#   3. That extent is the oracle for tab COUNT too: the selected chiclet's
#      left edge is strip_pad + (index * tab_w), so a click that creates a tab
#      moves it right by exactly one tab width, and a click that creates
#      nothing leaves it put.
#
# T218: migrated onto the BACKGROUND test desktop (test/win32/lib/TestDesktop.ps1),
# so it never takes the user's foreground - asserted here, not assumed. This
# script was already captured with PrintWindow, which is exactly the capture
# path that survives off the input desktop (the tab strip is GDI-painted
# CHROME - the half of the CAPTURE LIMIT that migrates), so the pixel oracle is
# unchanged. T941 moved it to the SYNCHRONOUS form (-Sync): the window paints
# the strip into the harness's DC before the call returns, instead of the
# harness reading whatever DWM had composited by then. What T218 changed:
#
#   * Clicks are POSTED at the TOP-LEVEL window, which is what paints and
#     hit-tests the strip. SetCursorPos + mouse_event is refused off the input
#     desktop.
#   * ctrl+t goes through Send-TestKeys, re-resolving the focused surface every
#     time: each new tab is a NEW GhozttyTerminal child, and a chord posted at
#     the previous one is silently dropped (T218 batch 1).
#   * The cursor parking is gone. It existed so no tab painted a hover fill,
#     and a background desktop has no pointer over the window at all.
#   * The menu window is found with Get-TestWindow (desktop-scoped), not
#     FindWindowW, which searches the caller's desktop and would never see it.
#   * Every capture is guarded by Get-TestDistinctColors: a window captured
#     mid-paint comes back solid black, and solid black reads as "the chiclet
#     spans everything" AND "no accent pixels anywhere" - one false FAIL and
#     one false PASS from the same bad frame.
#
# T209 added the APPEARANCE layer these geometry assertions never had -
# section 2e (the glyphs sit on one frame, each centered in its square),
# section 4b (the tab silhouette: inactive surface, gap, gradient rim, flare,
# antialiasing) and section 4c (the close "x" hot-tracks and acts where it
# paints). Both source-level controls were WIDENED to cover them, because both
# were claiming more than they did: T204_NEUTERED left every glyph exactly
# where the shipped build puts it (`glyphCentered()` was consumed by nobody),
# and T206_NEUTERED left the flare and the antialiasing on.
#
#   * T204_NEUTERED (icon_button.zig) - centering fails; expect section 2b's
#     "+ left and bottom gaps" to fail WITH it, since that gap is measured
#     from the mark and the control is what moves the mark.
#   * T206_NEUTERED (tab_shape.zig) - the four section-4b shape assertions
#     fail; nothing in 1-3 or 5-7 does.
#
# NEGATIVE CONTROL: -NegativeControl inverts the single-tab-width assertion
# (asserts the tab DOES span the client width) and MUST fail. The deeper
# source-level control still stands for the geometry claims: flip T202_NEUTERED
# in src/apprt/win32/tab_strip_layout.zig to `true`, rebuild
# `-Dapp-runtime=win32`, re-run - the single-tab-width, the 50%-of-the-run cap
# and the last-tab->"+" gap assertions must fail; the accent-rule and
# click/hit-test assertions must not. (T235 changed WHAT bounds a tab's width,
# not the neuter: the neuter restores "last tab takes the remainder", which is
# still the rule the cap assertions catch.)
#
# Only touches ghoztty processes running from this repo's zig-out.
# -DebugMarker re-enables the win32 debug chrome marker (an amber tab bar)
# after the harness disables it. T363: every claim this script makes about
# a chrome color is scored against a pixel of the SAME surface, never
# against a literal channel range, so an amber bar has to pass exactly the
# way the dark one does. That is the run which proves it - a switch rather
# than a hand edit, so the proof is repeatable.
param([string]$ExePath, [switch]$NegativeControl, [switch]$Interactive, [switch]$DebugMarker)

# T351: the shared reset/kill helpers (Stop-RepoGhoztty). Dot-sourced HERE, ahead
# of any isolation setup, because it drops an inherited $GHOZTTY_IPC_SOCKET - a
# test never wants the caller pane's endpoint.
. (Join-Path $PSScriptRoot 'lib\CleanSlate.ps1')
$ErrorActionPreference = 'Stop'
$repo = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
$exe = Join-Path $repo 'zig-out\bin\ghoztty.exe'
if (-not (Test-Path $exe)) { $exe = 'D:\git\ghoztty\zig-out\bin\ghoztty.exe' }
if ($ExePath) { $exe = $ExePath }
$env:GHOZTTY_PIPE_SUFFIX = "-tabstriptest$PID"

. (Join-Path $PSScriptRoot 'lib\TestDesktop.ps1')
. (Join-Path $PSScriptRoot 'lib\TestScore.ps1')

# After the dot-source, the way chrome-theme.ps1 does it: TestDesktop.ps1 sets
# GHOZTTY_DEBUG_MARKER=0 at load, and this is the opt-out.
if ($DebugMarker) { $env:GHOZTTY_DEBUG_MARKER = '1'; Write-Host 'INFO  debug chrome marker ENABLED (-DebugMarker)' }

$script:pass = 0
$script:skipped = 0
$script:fail = 0
function Assert([bool]$cond, [string]$label) {
    if ($cond) { $script:pass++; Write-Host "PASS  $label" }
    else { $script:fail++; Write-Host "FAIL  $label" -ForegroundColor Red }
}

# A claim about chrome CONTRAST - how far a wash steps away from the bar it is
# a fraction of. Those are claims about the SHIPPED chrome, and the debug marker
# tints the bar, so every wash over it steps less far (Window.zig,
# debugMarkerEnabled). T43 answered that by turning the marker off for the whole
# suite; T363 keeps the switch for the opposite question - is every MEASUREMENT
# derived? - and skips the four claims whose subject the marker legitimately
# changes, so a -DebugMarker run is green exactly when the answer is yes.
function Assert-Wash([bool]$cond, [string]$label) {
    if ($DebugMarker) {
        Write-Host "SKIP  $label - the marker tints the bar and every chrome wash is a fraction of it (T43)"; $script:skipped++
        return
    }
    Assert $cond $label
}

function Kill-RepoInstances {
    # T351: one shared, path-exact kill (lib\CleanSlate.ps1) instead of a private
    # copy - the filter this replaced also matched a detached instance running from
    # zig-out-release (T53b), and every copy answered "does the agent go too" alone.
    [void](Stop-RepoGhoztty -Exe $exe -AppOnly -SettleMs 500)
}

# Launch, then wait for the window itself (T2180) rather than sleeping 4s and
# hoping: Wait-TestWindow is already the bounded predicate, and a GUI that dies
# at launch is named on the way out instead of after the sleep.
function Wait-LaunchedTop($app, [string]$what) {
    $h = Wait-TestWindow -ProcessId $app.Pid -Class 'GhozttyWindow'
    if ($h -eq [IntPtr]::Zero) {
        if ($app.Process -and $app.Process.HasExited) { Write-Host "SETUP FAIL: $what GUI died at launch"; exit 1 }
        Write-Host "SETUP FAIL: $what top window not found within 20s"; exit 1
    }
    return $h
}

# Resize, then wait for the LAYOUT the resize produces (T2180), not 1200ms: the
# window rect reads the requested size, the terminal pane under the strip has
# moved off its pre-resize rect (unless the window was already that size), and
# that rect has held for $QuietMs. Every geometry read below - the chrome
# metrics, the strip height off the pane's top - is taken from that rect.
function Resize-AndSettle([IntPtr]$Window, [int]$Width, [int]$Height, [int]$QuietMs = 300, [int]$TimeoutMs = 8000) {
    $paneKey = {
        $p = @(Get-TestChildWindows -Window $Window -Class 'GhozttyTerminal' | Where-Object Visible)
        if ($p.Count -lt 1) { return '' }
        "$($p[0].Left),$($p[0].Top),$($p[0].Right),$($p[0].Bottom)"
    }
    $wr0 = Get-TestWindowRect -Window $Window
    $already = ($wr0.Width -eq $Width -and $wr0.Height -eq $Height)
    $before = & $paneKey
    [void](Set-TestWindowSize -Window $Window -Width $Width -Height $Height)
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $last = $null; $since = 0; $wr = $wr0; $cur = ''
    do {
        $wr = Get-TestWindowRect -Window $Window
        $cur = & $paneKey
        $sized = ($wr.Width -eq $Width -and $wr.Height -eq $Height)
        $moved = ($cur -ne '' -and ($already -or $cur -ne $before))
        if ($sized -and $moved) {
            if ($cur -ne $last) { $last = $cur; $since = $sw.ElapsedMilliseconds }
            elseif (($sw.ElapsedMilliseconds - $since) -ge $QuietMs) {
                return "window ${Width}x${Height}, pane $cur held ${QuietMs}ms after $($sw.ElapsedMilliseconds)ms"
            }
        } else { $last = $null }
        Start-Sleep -Milliseconds 50
    } while ($sw.ElapsedMilliseconds -lt $TimeoutMs)
    Write-Host "SETUP FAIL: resize to ${Width}x${Height} never settled in ${TimeoutMs}ms (window $($wr.Width)x$($wr.Height); pane before '$before', now '$cur')"
    exit 1
}

Kill-RepoInstances
Start-TestForegroundWatch
$td = New-TestDesktop -Interactive:$Interactive
if ($NegativeControl) {
    Write-Host 'NEGATIVE CONTROL: asserts a single tab DOES span the client width - this run MUST fail'
}

try {
    # -----------------------------------------------------------------------
    # Launch. Black background so "content background" is unmistakable in
    # pixels: the selected chiclet is (0,0,0) and the strip around it is
    # (20,20,20).
    # -----------------------------------------------------------------------
    # stderr is captured so section 4c can read the `tab hover ...` debug
    # oracle: a posted hover cannot survive to a pixel capture on this desktop
    # (T233), so the TRIGGER is read from the log and the FILL is probed with a
    # positive control. Empty on a release build, where log.debug is compiled
    # out - that section then skips rather than lying.
    $errlog = Join-Path $env:TEMP 'ghoztty-tabstrip-stderr.log'
    Remove-Item $errlog -ErrorAction SilentlyContinue
    # Pinned to the flat pane style (T1900, after T1886 pinned caption-bar and
    # chrome-merged-row the same way): this script measures the strip against
    # a solid bar and the pane directly under the strip. The elevated default
    # puts a 10 DIP margin under the strip, a gradient behind it and, with
    # glass, the pane sidebar beside it - pane-sidebar-elevated.ps1 section 7
    # owns that layout.
    $app = Start-OnTestDesktop -Exe $exe -StdErr $errlog -Arguments @(
        '--config-default-files=false',
        '--background=#000000',
        '--window-show-tab-bar=always',
        '--macos-pane-style=flat',
        '--session-persistence=false'
    )
    $top = Wait-LaunchedTop $app 'tab-strip'

    # SIZE THE WINDOW. Not cosmetic and not optional (T205): every condition
    # this script sets up is a RATIO of the tab run - "two tabs still get their
    # preferred width", "enough tabs to force a shrink" - and the run is
    # `clientW - 225` at this DPI. Left to the app's default the window came up
    # at 782 client px, the run was 557, and three preferred tabs (281 each) no
    # longer fit: three assertions went red against a correct build.
    #
    # It only surfaced now because the script never set a size and was silently
    # inheriting whatever `window_placement-debug` (T85) remembered from the
    # last GUI script that ran - so its conditions depended on RUN ORDER. That
    # is the same class of hazard as T248's target reuse; see T267.
    Write-Host "INFO  resize: $(Resize-AndSettle -Window $top -Width 1400 -Height 800)"

    Assert (-not (Test-TestDesktopLeak -ProcessId $app.Pid)) `
        'the window is NOT enumerable on the interactive desktop'

    # T254/T256: the strip no longer begins at client y = 0. The caption band is
    # client area now, so the pane's top is caption + strip, and every y below
    # is measured from `$m.StripTop` rather than from the client's own top.
    #
    # T257: this used to be ~20 lines of private DIP arithmetic, which is how
    # T254 cost this script 7 failures and T235 cost menu-bar.ps1 4 more. It is
    # one call now, and T205 - which moves the strip INTO the caption row -
    # edits lib\ChromeGeometry.ps1, not this script. The metrics come from the
    # window's own DPI by the same construction the layout modules use, so
    # nothing here is a fixed pixel count.
    # -StripVisible $true: this window launches --window-show-tab-bar=always, so
    # since T205 its strip lives IN the caption row and starts at client y = 0.
    $m = Get-TestChromeMetrics -Window $top -StripVisible $true
    $clientX = $m.ClientLeft; $clientY = $m.ClientTop; $clientW = $m.ClientW
    # Window-relative client origin, which is what the capture's bitmap uses.
    $offX = $m.OffX
    $offY = $m.OffY
    $scale = $m.Scale
    $sm    = $m.PadSm
    $sq    = $m.BtnPaint
    $capH  = $m.CaptionH

    $panes = @(Get-TestChildWindows -Window $top -Class 'GhozttyTerminal' | Where-Object Visible)
    if ($panes.Count -ne 1) { Write-Host "SETUP FAIL: expected 1 visible pane, got $($panes.Count)"; exit 1 }
    # MEASURED off the pane's own top, deliberately - the derived `$m.BarH` is
    # what it is checked AGAINST. Comparing a measurement to its construction is
    # the positive control for both numbers at once: a wrong `$capH` shows up
    # here as a wrong `$barH`. (Reading both from the helper would assert the
    # helper against itself and prove nothing.)
    # T205: `StripTopClient`, not `$capH` - merged, the caption band IS the
    # strip's row, so subtracting the band height would land below the strip.
    $barH = $panes[0].Top - $clientY - $m.StripTopClient
    # Window-relative y of the strip's FIRST row, which is what the capture's
    # bitmap is indexed by.
    $stripTop = $m.StripTop
    Assert ($barH -eq $m.BarH) `
        "positive control: the tab bar is visible IN the caption row (stripTop=$($m.StripTopClient) capH=$capH barH=$barH, expected $($m.BarH))"
    if ($barH -le 0) { exit 1 }

    if (-not (Focus-TestWindow -Window $top -Child ([IntPtr]$panes[0].Hwnd))) {
        Write-Host 'SETUP FAIL: could not focus the GUI'; exit 1
    }

    # Everything below is derived from `$scale` above, so it holds at any DPI
    # (see docs/design/win32-design-system.md and docs/design/win32-tab-strip.md).
    # The RETIRED fixed cap (T202's max_tab_w). Kept only so section 7 can
    # assert a long title is no longer pinned to it.
    $maxTabWOld = Get-TestChromeDip -Dip 200.0 -Scale $scale
    # The PAINTED square, which is what every gap is measured against (T232).
    # The hit box is this plus btnPad a side, and is deliberately invisible.
    $btnPaint = $m.BtnPaint
    $btnPad   = $m.BtnPad
    $btnW    = $m.BtnW
    $gap     = $m.Gap
    # Where the first tab starts: the strip's left inset, measured from the
    # pane sidebar's edge when it runs up beside the strip (T1900).
    $padL    = $m.RunLeft
    $padR    = $m.PadR   # the strip is inset the SAME at both ends
    $minTabW = $m.MinTabW
    # A tab's SLOT includes the inter-tab gap; the drawn chiclet gives it up
    # (tab_strip_layout.zig: drawn_w = this_w - tab_gap), so a chiclet always
    # measures one gap narrower than the slot it sits in. Comparing a measured
    # chiclet against a slot width - which is what this script did before T218 -
    # is off by exactly one gap and fails against a correct strip.
    $tabGap  = $m.TabGap
    # The tab RUN: the client width less both insets and the "+"/"=" band. This
    # is tab_strip_layout.runWidth, and the proportional cap is half of it, so
    # the script and the layout module have to mean the same run.
    $runW    = $m.RunW
    $capW    = $m.TabCap
    Write-Host "INFO  scale=$scale clientW=$clientW runW=$runW cap=$capW (retired maxTabW=$maxTabWOld) btnW=$btnW gap=$gap pad=$padL"

    # --- Pixel helpers -----------------------------------------------------
    # A scanline 2px above the strip's bottom: below the title/close baseline,
    # and inside the chiclet at full width (its rounding is on the TOP corners
    # only). Coordinates below are CLIENT-relative x plus the window-relative
    # client origin, i.e. exactly the pre-migration math.
    function Get-Shot {
        for ($t = 0; $t -lt 20; $t++) {
            $s = Get-TestChromePixels -Window $top
            if ((Get-TestDistinctColors -Shot $s -Whole) -ge 8) { return $s }
            Close-TestWindowPixels $s
            Start-Sleep -Milliseconds 150
        }
        throw 'Get-Shot: the window never captured with real content (flat fill only)'
    }

    # T363: a pixel is "lit" when it is a GLYPH rather than the surface behind
    # it, so the floor is derived from the BAR's own pixel - sampled just left
    # of the "+"'s painted limit, the strip that can belong to no tab and no
    # button (the same reference Get-TestTabExtents uses). The literal it
    # replaces (sum < 150) only asked the right question while the bar happened
    # to be a dark grey: with the debug chrome marker live the bar itself reads
    # as lit, and every mark extent measured off it spans the whole slot. The
    # margin is the same 90 levels that literal carried over a (20,20,20) bar,
    # so nothing about the shipped chrome moves.
    function Lit-Floor($shot) {
        $bar = $shot.Bitmap.GetPixel($offX + $m.RunRight - 2, $stripTop + $barH - 2)
        return ([int]$bar.R + [int]$bar.G + [int]$bar.B) + 90
    }

    # The LONGEST dark run on the scanline, not the first one. The chiclet's
    # rounded left edge antialiases to a dark pixel, a lighter pixel or two,
    # then the fill - so "first dark pixel until the first light one" measured a
    # 1px-wide tab off the capture and failed four assertions against a
    # perfectly healthy strip. (On a screen grab that edge blended differently
    # and the old scan got away with it.) The fill is ~(3,3,3) against a
    # (20,20,20) bar here, hence the <10 threshold rather than pure black.
    function Selected-Extent($shot) {
        $y = $stripTop + $barH - 2
        $left = -1; $right = -1
        $runStart = -1
        for ($x = 0; $x -le $clientW; $x++) {
            $dark = $false
            if ($x -lt $clientW) {
                $p = $shot.Bitmap.GetPixel($offX + $x, $y)
                $dark = ($p.R -lt 10 -and $p.G -lt 10 -and $p.B -lt 10)
            }
            if ($dark) {
                if ($runStart -lt 0) { $runStart = $x }
            } elseif ($runStart -ge 0) {
                if (($x - $runStart) -gt ($right - $left)) { $left = $runStart; $right = $x }
                $runStart = -1
            }
        }
        return @($left, $right)
    }

    # A capture taken once the strip has STOPPED MOVING (T756).
    #
    # The run re-fits on its own schedule - the ratchet re-measures it
    # (T249/T737) and a tab widens to hold whatever title its shell just set
    # (T1396) - and a tab's shell sets its title in two steps: the launch
    # command first, the prompt's own title a beat later. So a capture taken a
    # FIXED sleep after a click can land on a transient width. That is what
    # `two tabs: each is still its own content's width (319 vs 171)` is: 2 of 10
    # runs, on a build with nothing wrong with it, and the "+" duly measured at
    # 531 rather than 383 - the strip really was that wide for a moment.
    #
    # Settling is an OBSERVABLE state, not a longer sleep. T756 first made it
    # two consecutive captures agreeing on the selected tab's extent
    # (`Settle-Shot`); T1585 retired that helper, because agreement between two
    # captures cannot tell a settled strip from a transient that held still for
    # 150ms (below). `Strip-Shot` replaced it: the app's layout goes quiet, and
    # the paint must then MATCH that layout. `$script:settleNote` records how it
    # went so an assertion built on the capture can say whether it ever did.
    # ...and the thing the pixels are waiting FOR, asked of the app rather than
    # guessed at (T756).
    #
    # A tab's width is a function of its TITLE, and a shell publishes its title
    # in two steps: the launch command, then the prompt's own, hundreds of ms
    # later. Both steps hold still for longer than a pixel settle's interval, so
    # "two captures agree" can and does settle on the transient - measured: the
    # `319 vs 171` red settled at 184..503 after two captures and the run still
    # re-fitted to 171 afterwards. The width assertions below are about tabs
    # whose titles MATCH, so the honest precondition is the app's own answer
    # about titles, not a longer sleep on the pixels.
    function Wait-TabTitles([int]$Count, [int]$TimeoutMs = 10000) {
        $sw = [System.Diagnostics.Stopwatch]::StartNew()
        $seen = '(never read)'
        while ($sw.ElapsedMilliseconds -lt $TimeoutMs) {
            $j = & $exe +list --json 2>$null | ConvertFrom-Json -ErrorAction SilentlyContinue
            if ($null -ne $j) {
                $w = @($j.data.windows | Where-Object { [int64]$_.id -eq [int64]$top })
                if ($w.Count -eq 1) {
                    $t = @(@($w[0].tabs) | ForEach-Object { [string]$_.title })
                    $seen = ($t -join ' | ')
                    if ($t.Count -eq $Count -and $t[0] -ne '' -and
                        @($t | Where-Object { $_ -ne $t[0] }).Count -eq 0) {
                        $script:titleNote = "$Count titles agree after $($sw.ElapsedMilliseconds)ms"
                        return $true
                    }
                }
            }
            Start-Sleep -Milliseconds 200
        }
        $script:titleNote = "TITLES NEVER AGREED in ${TimeoutMs}ms (last: $seen)"
        return $false
    }

    # THE APP'S OWN ANSWER TO "HAS THE STRIP STOPPED MOVING?" (T1585).
    #
    # Every measurement in this file that follows an action used to take it a
    # FIXED SLEEP later. T756 converted two of them; this is the rest. The
    # strip re-fits on its own schedule (the ratchet, T249/T737; a title
    # arriving from a shell, T1396), so the precondition for measuring it is a
    # state, and the app publishes every part of that state over +list --json:
    # the tab list, each tab's title, which one is selected, and the rects the
    # strip LAID OUT for them (T231 - the rects its own hit tests read).
    #
    # Quiet means all of those read identically for -QuietMs. That is still a
    # window of time, but it is a window of OBSERVED stillness that restarts on
    # any change, not a bet that a change has finished: a title that moves at
    # 400ms resets it rather than being photographed mid-flight. The narrower
    # predicates on top close the case a quiet window alone cannot (a transient
    # title that holds still): -Tabs (the count an action must have produced),
    # -TitlesAgree (every tab runs the same shell, so a tab still on its launch
    # title disagrees with one on its prompt title - T756's measured hole), and
    # -FirstTitle (a title this script set itself, so it is known exactly).
    #
    # Returns the last read: Ok, Note, Count, Titles, Rects, Selected (the
    # selected tab's published rect), NewTab.
    function Read-StripState {
        $old = $ErrorActionPreference
        $ErrorActionPreference = 'Continue'
        try { $raw = & $exe +list --json 2>$null | Out-String } finally { $ErrorActionPreference = $old }
        if (-not $raw -or -not $raw.Trim()) { return $null }
        $j = $raw | ConvertFrom-Json -ErrorAction SilentlyContinue
        if ($null -eq $j -or $null -eq $j.data) { return $null }
        $w = @($j.data.windows | Where-Object { [int64]$_.id -eq [int64]$top })
        if ($w.Count -ne 1) { return $null }
        $w = $w[0]
        $tabsJ = @($w.tabs)
        $strip = $null
        if ($w.PSObject.Properties.Name -contains 'chrome' -and $null -ne $w.chrome) { $strip = $w.chrome.tab_strip }
        $rects = @()
        $newTab = $null
        if ($null -ne $strip) {
            $rects = @(@($strip.tabs) | ForEach-Object { if ($null -ne $_) { ConvertTo-TestChromeRect $_ } else { $null } })
            if ($null -ne $strip.new_tab) { $newTab = ConvertTo-TestChromeRect $strip.new_tab }
        }
        $selIdx = -1
        for ($i = 0; $i -lt $tabsJ.Count; $i++) { if ($tabsJ[$i].selected) { $selIdx = $i } }
        $sel = $null
        if ($selIdx -ge 0 -and $selIdx -lt $rects.Count) { $sel = $rects[$selIdx] }
        $titles = @($tabsJ | ForEach-Object { [string]$_.title })
        $key = ($titles -join [string][char]1) + '|' + $selIdx + '|' +
            (@($rects | ForEach-Object { if ($null -ne $_) { "$($_.Left),$($_.Right)" } else { 'null' } }) -join ';') + '|' +
            $(if ($null -ne $newTab) { "$($newTab.Left),$($newTab.Right)" } else { 'null' })
        return [pscustomobject]@{
            Count = $tabsJ.Count; Titles = $titles; Rects = $rects; SelectedIndex = $selIdx
            Selected = $sel; NewTab = $newTab; Key = $key; Window = $w
        }
    }

    function Wait-StripQuiet([int]$Tabs = -1, [switch]$TitlesAgree, [string]$FirstTitle = '',
                             [int]$QuietMs = 700, [int]$TimeoutMs = 15000) {
        $sw = [System.Diagnostics.Stopwatch]::StartNew()
        $lastKey = $null
        $quietSince = 0
        $st = $null
        $why = 'never read'
        while ($sw.ElapsedMilliseconds -lt $TimeoutMs) {
            $st = Read-StripState
            if ($null -eq $st) {
                $why = 'the window is not in +list --json'; $lastKey = $null
            } else {
                $want = $true
                if ($Tabs -ge 0 -and $st.Count -ne $Tabs) { $want = $false; $why = "$($st.Count) tabs, want $Tabs" }
                elseif (@($st.Titles | Where-Object { $_ -eq '' }).Count -gt 0) { $want = $false; $why = 'a tab has no title yet' }
                elseif ($TitlesAgree -and @($st.Titles | Where-Object { $_ -ne $st.Titles[0] }).Count -gt 0) {
                    $want = $false; $why = "titles disagree ($($st.Titles -join ' | '))"
                }
                elseif ($FirstTitle -ne '' -and $st.Titles[0] -ne $FirstTitle) { $want = $false; $why = "tab 1 is '$($st.Titles[0])', want '$FirstTitle'" }
                elseif ($st.Rects.Count -ne $st.Count -or $null -eq $st.Selected) { $want = $false; $why = "the strip published $($st.Rects.Count) rects for $($st.Count) tabs" }
                if (-not $want) {
                    $lastKey = $null
                } elseif ($st.Key -ne $lastKey) {
                    $lastKey = $st.Key; $quietSince = $sw.ElapsedMilliseconds; $why = 'changed'
                } elseif (($sw.ElapsedMilliseconds - $quietSince) -ge $QuietMs) {
                    $script:quietNote = "strip quiet ($($st.Count) tabs, sel $($st.SelectedIndex) at $($st.Selected.Left)..$($st.Selected.Right)) after $($sw.ElapsedMilliseconds)ms"
                    $st | Add-Member -NotePropertyName Ok -NotePropertyValue $true -Force
                    $st | Add-Member -NotePropertyName Note -NotePropertyValue $script:quietNote -Force
                    return $st
                }
            }
            Start-Sleep -Milliseconds 120
        }
        $script:quietNote = "STRIP NEVER WENT QUIET in ${TimeoutMs}ms ($why)"
        if ($null -eq $st) { $st = [pscustomobject]@{ Count = -1; Titles = @(); Rects = @(); SelectedIndex = -1; Selected = $null; NewTab = $null; Key = ''; Window = $null } }
        $st | Add-Member -NotePropertyName Ok -NotePropertyValue $false -Force
        $st | Add-Member -NotePropertyName Note -NotePropertyValue $script:quietNote -Force
        return $st
    }

    # A capture of the strip the app says it laid out (T1585): the strip is
    # quiet first (above), and then the PAINT must show it - the selected
    # chiclet's measured extent lands on the selected tab's published rect, to
    # within what the paint may legitimately differ by (a pixel or two of
    # corner antialiasing inward, the selected tab's flare outward; the same
    # allowance section 4b's T231 assertions use). That replaces the retired
    # Settle-Shot's two-captures-agree as the gate, which was MEASURED to settle on a
    # transient (T756); agreeing with the app's layout cannot. A capture that
    # never matches is returned anyway, with the note saying so, so the
    # assertion it feeds reads red with the reason rather than throwing.
    function Strip-Shot([int]$Tabs = -1, [switch]$TitlesAgree, [string]$FirstTitle = '',
                        [int]$QuietMs = 700, [int]$Tries = 20) {
        $q = Wait-StripQuiet -Tabs $Tabs -TitlesAgree:$TitlesAgree -FirstTitle $FirstTitle -QuietMs $QuietMs
        $script:stripState = $q
        $tol = [int]$m.FlareR + 2
        $s = $null
        for ($i = 0; $i -lt $Tries; $i++) {
            if ($null -ne $s) { Close-TestWindowPixels $s }
            $s = Get-Shot
            if ($null -eq $q.Selected) { break }
            $e = Selected-Extent $s
            if ($e[0] -ge 0 -and [math]::Abs($e[0] - $q.Selected.Left) -le $tol -and
                [math]::Abs($e[1] - $q.Selected.Right) -le $tol) {
                $script:settleNote = "$($q.Note); paint matches the published rect at $($e[0])..$($e[1]) after $($i + 1) capture(s)"
                return $s
            }
            Start-Sleep -Milliseconds 100
        }
        $script:settleNote = "$($q.Note); PAINT NEVER MATCHED the published selected rect $(if ($q.Selected) { "$($q.Selected.Left)..$($q.Selected.Right)" } else { '(none)' }) after $Tries capture(s)"
        return $s
    }

    # A stderr debug line, polled for rather than slept for (T1585): a log line
    # is written on the GUI thread before the probe that caused it returns, so
    # its ARRIVAL is the event; the timeout only bounds a build that never
    # writes it.
    function Wait-LogLines([string]$Path, [string]$Pattern, [int]$TimeoutMs = 3000) {
        $sw = [System.Diagnostics.Stopwatch]::StartNew()
        do {
            $hit = @(Select-String -Path $Path -Pattern $Pattern -ErrorAction SilentlyContinue)
            if ($hit.Count -gt 0) { return $hit }
            Start-Sleep -Milliseconds 100
        } while ($sw.ElapsedMilliseconds -lt $TimeoutMs)
        return @()
    }

    # The app's tab count, waited on until it reaches -AtLeast (T1585). The
    # positive form of every "a click/keystroke opened a tab" check below.
    function Wait-TabCount([int]$AtLeast, [int]$TimeoutMs = 8000) {
        $sw = [System.Diagnostics.Stopwatch]::StartNew()
        $n = -1
        do {
            $st = Read-StripState
            if ($null -ne $st) { $n = $st.Count; if ($n -ge $AtLeast) { return $n } }
            Start-Sleep -Milliseconds 120
        } while ($sw.ElapsedMilliseconds -lt $TimeoutMs)
        return $n
    }

    # Tab index of the selected tab, read back out of its chiclet's left edge:
    # left = padL + index * tabW. The count oracle for every click below.
    function Selected-Index([int]$left, [int]$tabW) {
        if ($tabW -le 0) { return -1 }
        return [int][math]::Round(($left - $padL) / $tabW)
    }

    function Any-Accent-Blue($shot) {
        # The deleted underline was RGB(0x3D,0x8E,0xF8). Sweep the bottom 3 rows
        # of the whole strip: nothing anywhere may still be painting it.
        for ($dy = 1; $dy -le 3; $dy++) {
            $y = $stripTop + $barH - $dy
            for ($x = 0; $x -lt $clientW; $x += 2) {
                $p = $shot.Bitmap.GetPixel($offX + $x, $y)
                if ([math]::Abs($p.R - 0x3D) -le 24 -and [math]::Abs($p.G - 0x8E) -le 24 -and [math]::Abs($p.B - 0xF8) -le 24) { return $true }
            }
        }
        return $false
    }

    # A click on the strip, posted where a real one would land.
    #
    # -Client forces the CLIENT message even where the window hit-tests the
    # point as caption (T263). Section 6 needs that: it aims at the window's
    # last pixel column to prove the STRIP does not claim it, and in a merged
    # row that column belongs to the caption's close button - so a routed click
    # there would close the window instead of answering the question asked.
    function Strip-Click([int]$cx, [switch]$Client) {
        # No trailing sleep (T1585): every caller waits on the state its click
        # is supposed to produce - or, for a click that must produce nothing,
        # on the strip going quiet - instead of measuring 300ms later.
        [void](Send-TestMouse -Window $top -Target $top -X ($clientX + $cx) -Y ($clientY + $m.StripTopClient + [int]($barH / 2)) -Button left -Action click -Client:$Client)
    }

    # ctrl+t at the CURRENTLY focused surface: every new tab is a new child.
    # Returns once the APP lists the new tab (T1585), not 250ms later, so a
    # burst of these cannot outrun the window and coalesce.
    function New-Tab {
        $st = Read-StripState
        $before = if ($null -ne $st) { $st.Count } else { -1 }
        # Fallback oracle when +list cannot be read (T2180): every tab owns its
        # own terminal child, so the child count rising IS the new tab.
        $kids = @(Get-TestChildWindows -Window $top -Class 'GhozttyTerminal').Count
        $fw = Get-TestFocusedWindow -Window $top
        if ($fw -eq 0) {
            $vis = @(Get-TestChildWindows -Window $top -Class 'GhozttyTerminal' | Where-Object Visible)
            if ($vis.Count -gt 0) { $fw = $vis[0].Hwnd }
        }
        [void](Send-TestKeys -Window $top -Target ([IntPtr]$fw) -Modifiers ctrl -Key T)
        if ($before -ge 0) { [void](Wait-TabCount ($before + 1)) }
        else {
            $sw = [System.Diagnostics.Stopwatch]::StartNew()
            while (@(Get-TestChildWindows -Window $top -Class 'GhozttyTerminal').Count -le $kids -and $sw.ElapsedMilliseconds -lt 8000) {
                Start-Sleep -Milliseconds 100
            }
        }
    }

    # -----------------------------------------------------------------------
    # 1. A single tab does not span the client width
    # -----------------------------------------------------------------------
    # The first tab's width is its title's, and its shell publishes that title
    # in two steps - so this is measured off the strip the app says is quiet,
    # not 1200ms after a resize (T1585). Every width below is a ratio of it.
    $shot = Strip-Shot -Tabs 1
    Write-Host "INFO  single tab capture: $script:settleNote"
    $ext = Selected-Extent $shot
    $tabLeft = $ext[0]; $tabRight = $ext[1]
    $tabW = $tabRight - $tabLeft
    Write-Host "INFO  single tab: left=$tabLeft right=$tabRight w=$tabW"
    Assert ($tabLeft -ge 0) 'single tab: the selected chiclet is painted in the content background'
    if ($NegativeControl) {
        Assert ($tabW -ge ($clientW / 2)) "NEGATIVE CONTROL: single tab spans the client width (w=$tabW of $clientW)"
    } else {
        Assert ($tabW -gt 0 -and $tabW -lt ($clientW / 2)) "single tab: does NOT span the client width (w=$tabW of $clientW)"
    }
    # T235: the width is the title's, so the script cannot predict it - but it
    # is bounded on both sides, and those bounds are the rule.
    Assert ($tabW -le ($capW - $tabGap + 3)) `
        "single tab: never wider than 50% of the tab run ($tabW <= $capW - $tabGap)"
    Assert ($tabW -ge ($minTabW - $tabGap - 3)) `
        "single tab: never narrower than the floor ($tabW >= $minTabW - $tabGap)"
    Assert ([math]::Abs($tabLeft - $padL) -le 2) "single tab: starts at the strip's left inset ($tabLeft vs $padL)"
    # Slot pitch, which is what a tab INDEX is measured in below. Every tab in
    # this window runs the same shell in the same directory, so they all carry
    # the same title and the run is uniform - which is what lets a left edge be
    # read back as an index at all.
    $slotW = $tabW + $tabGap

    # -----------------------------------------------------------------------
    # 2. No full-width accent rule under the strip
    # -----------------------------------------------------------------------
    Assert (-not (Any-Accent-Blue $shot)) 'selection: the full-width blue accent rule is gone (no accent pixels in the strip)'
    # T363: score this against the bar itself, never against a literal channel
    # range. The claim is "this pixel belongs to the BAR, not to a tab and not
    # to an accent", so the oracle is a pixel that can belong to nothing else:
    # the strip just left of the "+"'s painted limit, which is what
    # Get-TestTabExtents already uses as its background reference. A range like
    # `R in 10..40` restated a color the app DERIVES (bar_wash over
    # --background) as a private absolute - it went red on an amber debug-marker
    # bar that was painting exactly what it was told to, and it also PASSED for
    # any coincidentally-dark tab fill, which is the direction it claimed to be
    # strong in.
    $midStripX = [int](($tabRight + $clientW - $padR - 2 * $btnPaint - $gap) / 2)
    $barRefX = $m.RunRight - 2
    $px    = $shot.Bitmap.GetPixel($offX + $midStripX, $stripTop + $barH - 2)
    $barPx = $shot.Bitmap.GetPixel($offX + $barRefX, $stripTop + $barH - 2)
    $barDelta = [math]::Max([math]::Abs([int]$px.R - $barPx.R),
                 [math]::Max([math]::Abs([int]$px.G - $barPx.G),
                             [math]::Abs([int]$px.B - $barPx.B)))
    Assert ($barDelta -le 8) ("strip: dead space right of the tab is bar background, not tab or accent " +
        "(($($px.R),$($px.G),$($px.B)) at x=$midStripX vs bar ($($barPx.R),$($barPx.G),$($barPx.B)) at x=$barRefX)")

    # -----------------------------------------------------------------------
    # 2c. T242: the selected chiclet's SEAM row carries no rim.
    #
    #     User report, 2026-07-31: "the active tab seems to have a horizontal
    #     line at the bottom, making it feel disconnected from the pane below."
    #     The whole selection idiom is that the chiclet MERGES into the pane, so
    #     a line across its baseline undoes section 2 above by another means.
    #     Cause: the rim was derived from the baseline-CLIPPED distance field,
    #     so it traced the clip - RIM_BOT (0.04) of white over a (0,0,0) fill is
    #     ~10 levels, across the tab's full width.
    #
    #     Oracle: the strip's LAST row inside the chiclet must be no brighter
    #     than an interior row of the same fill. Sampled at several x so a
    #     single stray pixel neither passes nor fails it.
    # -----------------------------------------------------------------------
    $seamY  = $stripTop + $barH - 1
    $innerY = $stripTop + $barH - 5
    $seamMax = 0; $innerMax = 0; $seamAt = -1
    for ($x = $tabLeft + 8; $x -lt $tabRight - 8; $x += 4) {
        $ps = $shot.Bitmap.GetPixel($offX + $x, $seamY)
        $pi = $shot.Bitmap.GetPixel($offX + $x, $innerY)
        $sl = [int]$ps.R + $ps.G + $ps.B
        $il = [int]$pi.R + $pi.G + $pi.B
        if ($sl -gt $seamMax) { $seamMax = $sl; $seamAt = $x }
        if ($il -gt $innerMax) { $innerMax = $il }
    }
    Write-Host "INFO  seam row: max=$seamMax (x=$seamAt) vs interior max=$innerMax"
    Assert ($seamMax -le ($innerMax + 6)) `
        "selection: the chiclet's seam row is the pane's own fill, not a rim (seam=$seamMax interior=$innerMax)"

    # -----------------------------------------------------------------------
    # 2b. T232, in pixels: the "+" glyph's own margins, and its symmetry.
    #
    #     The user's report was "the plus icon has a huge left gap and no
    #     bottom gap ... it looks like its left half of the horizontal line of
    #     the plus is shorter than the right half". Both are measurable off the
    #     capture, and both were true: at 125% the plus square sat 16 px from
    #     the tab and 1 px from the strip's bottom edge, and the mark itself
    #     was a pen stroke, whose trailing pixel `LineTo` drops.
    # -----------------------------------------------------------------------
    # Everything lit inside the "+"'s slot. The menu button is far to the
    # right, so a window this wide cannot catch it in the scan.
    $litFloor = Lit-Floor $shot
    $scanL = $tabRight + 1
    $scanR = [math]::Min($tabRight + $gap + $btnPaint + $gap, $clientW - 1)
    $mLeft = -1; $mRight = -1; $mTop = -1; $mBot = -1
    $rowW = @{}; $colH = @{}
    for ($x = $scanL; $x -le $scanR; $x++) {
        for ($y = 0; $y -lt $barH; $y++) {
            $p = $shot.Bitmap.GetPixel($offX + $x, $stripTop + $y)
            if (($p.R + $p.G + $p.B) -lt $litFloor) { continue }
            if ($mLeft -lt 0 -or $x -lt $mLeft) { $mLeft = $x }
            if ($x -gt $mRight) { $mRight = $x }
            if ($mTop -lt 0 -or $y -lt $mTop) { $mTop = $y }
            if ($y -gt $mBot) { $mBot = $y }
            if ($rowW.ContainsKey($y)) { $rowW[$y] += 1 } else { $rowW[$y] = 1 }
            if ($colH.ContainsKey($x)) { $colH[$x] += 1 } else { $colH[$x] = 1 }
        }
    }
    Assert ($mLeft -ge 0) 'plus glyph: found lit pixels in the + button slot (positive control for 2b)'
    if ($mLeft -ge 0) {
        $gapLeft = $mLeft - $tabRight       # tab's painted edge -> mark
        $gapBot  = $barH - 1 - $mBot        # mark -> strip's bottom edge
        $gapTop  = $mTop
        Write-Host "INFO  + glyph: x=$mLeft..$mRight y=$mTop..$mBot gapLeft=$gapLeft gapTop=$gapTop gapBot=$gapBot"
        Assert ($gapBot -ge 2) "plus: has a real BOTTOM gap, not 1px (gapBot=$gapBot)"
        # The headline number. Before T232 this pair was 26:11 for the mark and
        # 16:1 for the square it sits in.
        $lo = [math]::Min($gapLeft, $gapBot); $hi = [math]::Max($gapLeft, $gapBot)
        Assert ($hi -le [int]([math]::Ceiling($lo * 1.5))) `
            "plus: left and bottom gaps are within 1.5x of each other ($gapLeft vs $gapBot)"

        # Symmetry: the widest lit row is the "+"'s horizontal bar, the tallest
        # lit column its vertical bar. The two arms of the horizontal bar must
        # be the same length either side of the vertical bar.
        $barRow = ($rowW.GetEnumerator() | Sort-Object Value -Descending | Select-Object -First 1).Key
        $stemCol = ($colH.GetEnumerator() | Sort-Object Value -Descending | Select-Object -First 1).Key
        $hL = $clientW; $hR = -1
        for ($x = $scanL; $x -le $scanR; $x++) {
            $p = $shot.Bitmap.GetPixel($offX + $x, $stripTop + $barRow)
            if (($p.R + $p.G + $p.B) -lt $litFloor) { continue }
            if ($x -lt $hL) { $hL = $x }
            if ($x -gt $hR) { $hR = $x }
        }
        # The stem is `stroke_w` wide; take its whole extent so the two arms
        # are measured from the same object.
        $sL = $clientW; $sR = -1
        foreach ($k in $colH.Keys) { if ($colH[$k] -ge ($colH[$stemCol] - 1)) { if ($k -lt $sL) { $sL = $k }; if ($k -gt $sR) { $sR = $k } } }
        $armL = $sL - $hL
        $armR = $hR - $sR
        Write-Host "INFO  + arms: row=$barRow h=$hL..$hR stem=$sL..$sR armL=$armL armR=$armR"
        Assert ([math]::Abs($armL - $armR) -le 1) `
            "plus: the two halves of the horizontal bar are the same length (armL=$armL armR=$armR)"
    }

    # -----------------------------------------------------------------------
    # 2e. T209 / T204: the glyphs sit on ONE frame, each centered in its own
    #     square.
    #
    #     T204 shipped the shared button model with its geometry unit-tested
    #     in both lanes and NOTHING asserting that the PAINT uses it. That is
    #     the gap this closes: the pure tests pin `targetBox`, these pin that
    #     the marks actually land in it.
    #
    #     Two independent claims, and they fail for different reasons:
    #       * the "+" and the active tab's close "x" share a vertical center,
    #         which is what "one frame" means and what T205's merged row had
    #         to preserve;
    #       * each mark is centered on BOTH axes of its own painted square,
    #         which is what the user asked for ("centered icons").
    #
    #     NEGATIVE CONTROL: T204_NEUTERED in icon_button.zig makes
    #     `glyphTarget` leading-align every glyph, so the horizontal-centering
    #     assertions fail by ~(square - mark)/2 px while the vertical ones and
    #     everything in sections 1-7 stay green.
    # -----------------------------------------------------------------------
    # The close button's PAINTED square, from `Metrics.closeRect` +
    # `icon_button.targetBox` - the same two steps Window.zig takes. Its y is
    # exact (StripBtnTop is derived, not measured); its x rides on the measured
    # tab edge, hence the wider tolerance on the horizontal claim below.
    $closeHitL = $tabRight - $sm - $btnPaint - $btnPad
    $closeHitR = $tabRight - $sm + $btnPad
    $closeCx = [int][Math]::Truncate(($closeHitL + $closeHitR) / 2)
    $closeSqL = $closeCx - [int][Math]::Truncate($btnPaint / 2)
    $closeSqR = $closeSqL + $btnPaint
    $btnTop = $m.StripBtnTop
    $btnBot = $btnTop + $btnPaint

    # Lit pixels inside that square. The title's box stops `pad_sm` short of
    # the close button's painted left edge, so nothing in here is text.
    $xL = -1; $xR = -1; $xT = -1; $xB = -1
    for ($x = $closeSqL; $x -lt $closeSqR; $x++) {
        for ($y = $btnTop; $y -lt $btnBot; $y++) {
            $p = $shot.Bitmap.GetPixel($offX + $x, $stripTop + $y)
            if (($p.R + $p.G + $p.B) -lt $litFloor) { continue }
            if ($xL -lt 0 -or $x -lt $xL) { $xL = $x }
            if ($x -gt $xR) { $xR = $x }
            if ($xT -lt 0 -or $y -lt $xT) { $xT = $y }
            if ($y -gt $xB) { $xB = $y }
        }
    }
    Assert ($xL -ge 0) 'close x: the active tab paints a close glyph (positive control for 2e)'
    if ($xL -ge 0 -and $mLeft -ge 0) {
        # 1. ONE FRAME. Both centers are measured, so no derived x or y enters
        #    this at all - it is the purest form of the claim.
        $plusCy = ($mTop + $mBot) / 2.0
        $closeCy = ($xT + $xB) / 2.0
        Write-Host "INFO  glyph rows: + cy=$plusCy (y=$mTop..$mBot), x cy=$closeCy (y=$xT..$xB)"
        Assert ([math]::Abs($plusCy - $closeCy) -le 1.0) `
            "T204: the + and the close x share a vertical center ($plusCy vs $closeCy)"

        # 2. CENTERED IN ITS OWN SQUARE. Vertically the square is exact, so 1
        #    px. Horizontally both edges ride on the measured `$tabRight`,
        #    which reads ONE PIXEL SHORT by construction: the tab's last fill
        #    column carries the side rim, and the rim is brighter than the
        #    "is this the chiclet?" threshold. That 1 px moves the centering
        #    delta by 2, so the shipped build sits at +2 and the bound is 3.
        #    The neuter's leading alignment is ~13 px, so it is still nowhere
        #    near this bound.
        $closeDx = ($xL - $closeSqL) - (($closeSqR - 1) - $xR)
        $closeDy = ($xT - $btnTop) - (($btnBot - 1) - $xB)
        Write-Host "INFO  close x centering: dx=$closeDx dy=$closeDy (square x=$closeSqL..$closeSqR y=$btnTop..$btnBot)"
        Assert ([math]::Abs($closeDx) -le 3) "T204: the close x is centered horizontally in its square (dx=$closeDx)"
        Assert ([math]::Abs($closeDy) -le 1) "T204: the close x is centered vertically in its square (dy=$closeDy)"

        $plusSqL = $tabRight + $gap
        $plusSqR = $plusSqL + $btnPaint
        $plusDx = ($mLeft - $plusSqL) - (($plusSqR - 1) - $mRight)
        $plusDy = ($mTop - $btnTop) - (($btnBot - 1) - $mBot)
        Write-Host "INFO  + centering: dx=$plusDx dy=$plusDy (square x=$plusSqL..$plusSqR)"
        Assert ([math]::Abs($plusDx) -le 3) "T204: the + is centered horizontally in its square (dx=$plusDx)"
        Assert ([math]::Abs($plusDy) -le 1) "T204: the + is centered vertically in its square (dy=$plusDy)"
    }

    # -----------------------------------------------------------------------
    # 3. There is a real gap between the last tab and the "+", and clicking in
    #    that gap does nothing
    # -----------------------------------------------------------------------
    # A click that must change NOTHING has no event to wait for, so it waits for
    # the strip to be observed still instead (T1585) - a tab the click DID open
    # would restart that window and show up in the count, not be photographed
    # before it arrived.
    Strip-Click ($tabRight + [int]($gap / 2))
    Close-TestWindowPixels $shot; $shot = Strip-Shot
    $ext = Selected-Extent $shot
    Assert ($script:stripState.Count -eq 1) "gap: the app still lists ONE tab after a click in the gap ($script:settleNote)"
    Assert ((Selected-Index $ext[0] $slotW) -eq 0) 'gap: a click between the last tab and the + creates nothing (still 1 tab)'

    # -----------------------------------------------------------------------
    # 4. The "+" follows the last tab - and moves right when a tab is added
    # -----------------------------------------------------------------------
    # `$gap` past the tab's PAINTED right edge is the "+"'s painted left edge,
    # so half a painted square further right is its centre.
    $plusX = $tabRight + $gap + [int]($btnPaint / 2)
    Strip-Click $plusX
    # The new tab's shell sets its title twice (the launch command, then the
    # prompt's own), and the second one re-fits the run - so the width is read
    # once the APP says both titles agree, then from a settled capture, not
    # from a fixed sleep (T756).
    $titlesOk = Wait-TabTitles 2
    Assert $titlesOk "+ : the new tab's shell publishes the same title as the first ($script:titleNote)"
    Close-TestWindowPixels $shot; $shot = Strip-Shot -Tabs 2 -TitlesAgree
    $ext = Selected-Extent $shot
    $idx = Selected-Index $ext[0] $slotW
    Write-Host "INFO  after + click #1: left=$($ext[0]) right=$($ext[1]) index=$idx ($script:settleNote)"
    Assert ($idx -eq 1) "+ : clicking one gap past the last tab creates tab 2 (selected index=$idx)"
    # Two tabs of the same title still fit their preferred width, so neither
    # shrank: content sizing, not an equal share of whatever is left.
    Assert ([math]::Abs(($ext[1] - $ext[0]) - $tabW) -le 3) `
        "two tabs: each is still its own content's width ($($ext[1] - $ext[0]) vs $tabW; $script:settleNote; $script:titleNote)"

    # The second "+" is one tab width further right. If it had stayed pinned
    # where it was, this click would land on tab 2 and create nothing.
    $tabRight2 = $ext[1]
    $plusX2 = $tabRight2 + $gap + [int]($btnPaint / 2)
    Assert ($plusX2 -gt $plusX) "+ : moved right with the new tab ($plusX -> $plusX2)"
    Strip-Click $plusX2
    [void](Wait-TabTitles 3)
    Close-TestWindowPixels $shot; $shot = Strip-Shot -Tabs 3 -TitlesAgree
    $ext = Selected-Extent $shot
    $idx = Selected-Index $ext[0] $slotW
    Assert ($idx -eq 2) "+ : clicking at its NEW position creates tab 3 (selected index=$idx; $script:settleNote; $script:titleNote)"

    # -----------------------------------------------------------------------
    # 4b. T209 / T206: the tab SHAPE, in pixels.
    #
    #     T206 answered the user's report - "inactive tabs should be visible
    #     somewhat and tabs should have gaps in between ... the bottom corners
    #     of the selected tab should curve into the edge ... don't you see how
    #     the edge of the banner has this gradient highlight border? tabs
    #     should too" - with a per-pixel composite, unit-tested and eyeballed
    #     but never asserted on the box. Three tabs are open here, so there is
    #     an inactive tab, a gap, and a selected tab with open strip to its
    #     right, which is every condition the four claims need.
    #
    #     NEGATIVE CONTROL: T206_NEUTERED in tab_shape.zig restores the flat
    #     pre-T206 look - no inactive fill, no rim, no flare, hard edges - so
    #     all four fail together and sections 1-7 do not.
    # -----------------------------------------------------------------------
    # Quiet across ALL THREE tabs, not just the selected one (T1585): this
    # section scans every chiclet against its published rect.
    Close-TestWindowPixels $shot; $shot = Strip-Shot -Tabs 3 -TitlesAgree
    # MEASURED here on purpose, and it is the one place in this file that has to
    # be: the claim below is that an inactive tab PAINTS something, and only a
    # capture can say that. The published rects (T231) cannot - the app reports
    # a rect for a tab it laid out whether or not the paint made it visible -
    # so they are used as the ORACLE instead: a scan that disagrees with them is
    # finding the wrong runs, which is the failure mode that made this scan a
    # heuristic rather than a measurement.
    $tabs = @(Get-TestTabExtents -Window $top -Shot $shot -Metrics $m)
    Write-Host "INFO  shape: $($tabs.Count) tabs measured"
    $pub = @((Get-TestStripRegions -Window $top -Exe $exe).Tabs | Where-Object { $null -ne $_ })
    if ($tabs.Count -eq $pub.Count) {
        # Two different disagreements, and only one of them is a scan fault.
        # INSIDE the published rect means the scan could not see tab pixels that
        # are there. OUTSIDE means it found painted pixels the rect does not
        # cover - which for the SELECTED tab is the flare, real tab paint that
        # reaches `corner_bottom` past its own rect as it curves into the
        # baseline, and this scan row is 2px above that baseline. Before T679
        # the flare's outermost pixels were lightened by a brighter rim to
        # within ~2 levels of the strip and the scan simply lost them; the rim
        # now matches the banner card's, the tips read as tab, and the run is
        # legitimately 3px wider than the rect at 125%.
        $selIdx = $pub.Count - 1
        $worstIn = 0
        $worstOut = 0
        for ($i = 0; $i -lt $pub.Count; $i++) {
            Write-Host "INFO  shape: tab$i measured $($tabs[$i].Left)..$($tabs[$i].Right) published $($pub[$i].Left)..$($pub[$i].Right)"
            $worstIn = [Math]::Max($worstIn, [Math]::Max($tabs[$i].Left - $pub[$i].Left, $pub[$i].Right - $tabs[$i].Right))
            $out = [Math]::Max($pub[$i].Left - $tabs[$i].Left, $tabs[$i].Right - $pub[$i].Right)
            # The selected tab may run out as far as its flare reaches, plus a
            # pixel for that flare's antialiased tip; every other tab gets the
            # one pixel of corner antialiasing and nothing more.
            $allow = if ($i -eq $selIdx) { [int]$m.FlareR + 1 } else { 2 }
            $worstOut = [Math]::Max($worstOut, $out - $allow)
        }
        # 2px on the inward side: a chiclet's rounded corners antialias into the
        # strip, so the scan is shy by a pixel at each end. Anything past that is
        # the scan failing to find a tab that is painted.
        Assert ($worstIn -le 2) `
            "T231: the scan finds every chiclet the app publishes (worst ${worstIn}px inside a published rect)"
        # And nothing may run wider than the paint can reach: the flare on the
        # selected tab, a pixel of antialiasing on the others. Past that the scan
        # has locked onto something that is not a tab.
        Assert ($worstOut -le 0) `
            "T231: no measured chiclet runs wider than its paint can reach (worst ${worstOut}px past the allowance)"
    } else {
        Write-Host "INFO  shape: published $($pub.Count) tab rects vs $($tabs.Count) measured"
    }
    if ($tabs.Count -lt 3) {
        # Three tabs are open (section 4 proved it by index), so "fewer than
        # three are MEASURABLE" is not a setup problem - it is assertion 5
        # failing in its bluntest form: an unselected tab that paints nothing
        # is indistinguishable from the strip, which is the pre-T206 world and
        # what T206_NEUTERED restores. Named as such so the control reports the
        # claim rather than a shrug.
        Assert-Wash $false ("T206: an inactive tab is invisible against the strip - " +
                       "only $($tabs.Count) of 3 open tabs could be measured at all")
    }
    # NOT `else`. The inactive-surface claim above and the silhouette claims
    # below are independent, and the silhouette ones only need the SELECTED
    # tab - which is measurable in every world, including the one the neuter
    # restores. Running them under an `else` meant the control could only ever
    # show ONE of the four failing, which is precisely the "green because it
    # never got there" shape these assertions exist to avoid.
    if ($tabs.Count -ge 1) {
        $rowY   = $stripTop + $barH - 2      # below the title baseline, inside every chiclet
        $tabTop = $stripTop + $m.TabTopPad   # the tab's own top edge, where the rim is brightest
        $sel = $tabs[$tabs.Count - 1]        # section 4 left the LAST tab selected
        $stripBg = $shot.Bitmap.GetPixel($offX + $m.RunRight - 2, $rowY)
        $selFill = $shot.Bitmap.GetPixel($offX + $sel.Center, $rowY)
        Write-Host "INFO  shape: strip=$($stripBg.R) selected fill=$($selFill.R)"

        if ($tabs.Count -ge 3) {
            $ina = $tabs[0]
            $inaFill = $shot.Bitmap.GetPixel($offX + $ina.Center, $rowY)
            Write-Host "INFO  shape: inactive fill=$($inaFill.R)"

            # 5. AN INACTIVE TAB IS A SURFACE. Pre-T206 it painted nothing at
            #    all, so this delta was exactly zero and the strip read as one
            #    bar with text on it. INACTIVE_LIFT is 0.06 of white over the
            #    strip, ~14 levels on a (20,20,20) bar - so the floor is well
            #    clear of noise and well under the real value.
            $inaDelta = [math]::Abs([int]$inaFill.R - [int]$stripBg.R)
            Assert ($inaDelta -ge 6) `
                "T206: an inactive tab is visibly a surface, not bare strip (delta=$inaDelta)"
            # ...and it is NOT the selected tab's fill either, or the selection
            # cue would be gone in the other direction.
            Assert ([math]::Abs([int]$inaFill.R - [int]$selFill.R) -ge 6) `
                "T206: an inactive tab is distinguishable from the SELECTED tab ($($inaFill.R) vs $($selFill.R))"

            # 7. THE GAP between two adjacent tabs is `tab_gap` of strip.
            $gapW = $tabs[1].Left - $tabs[0].Right
            $gapMid = $shot.Bitmap.GetPixel($offX + $tabs[0].Right + [int]($gapW / 2), $rowY)
            Write-Host "INFO  shape: inter-tab gap=$gapW (tab_gap=$($m.TabGap)) mid=$($gapMid.R)"
            Assert ([math]::Abs($gapW - $m.TabGap) -le 2) `
                "T206: adjacent tabs are separated by tab_gap of strip ($gapW vs $($m.TabGap))"
            Assert ([math]::Abs([int]$gapMid.R - [int]$stripBg.R) -le 4) `
                "T206: the pixels in that gap ARE strip background ($($gapMid.R) vs $($stripBg.R))"
        }

        # 6. THE RIM, and that it is a GRADIENT rather than a border.
        #    `rimAlpha` lights the tab from banner_card's own overhead specular
        #    ellipse, evaluated over the TAB's rect (T679) - so the top edge is
        #    a bright hairline, the same rim near the baseline is nearly gone,
        #    and the alpha at any relative point is the one the banner card
        #    takes there. Measured as a max over a short scan so one
        #    antialiased pixel neither makes nor breaks it.
        function Max-Lum($shot, [int]$x0, [int]$x1, [int]$y) {
            $best = -1
            for ($x = $x0; $x -le $x1; $x++) {
                $p = $shot.Bitmap.GetPixel($offX + $x, $y)
                $l = [int]$p.R + $p.G + $p.B
                if ($l -gt $best) { $best = $l }
            }
            return $best
        }
        $selMidY = $stripTop + $m.TabTopPad + [int](($barH - $m.TabTopPad) / 2)
        # Two different pads, and they are not interchangeable. `$arcPad` steps
        # INboard past a top corner's arc so a scan reads the tab's flat part.
        # `$outPad` bounds how far OUTboard a scan may look, and it must stop
        # short of the "+"'s own HIT box, which begins `group_gap - btn_pad`
        # past the tab. A flare reaches `corner_bottom` (7 DIP) but only at
        # the very baseline - it is under 5 px out one row up - so the two
        # never actually collide, while a scan that overruns measures the +
        # button instead of the tab. That is not hypothetical: it fired under
        # the T204 negative control, where the "+" mark moves 13 px left into
        # exactly that band, and turned a healthy flare red.
        $arcPad = $m.CornerR + 4
        $outPad = [Math]::Max([Math]::Min($arcPad, $gap - $btnPad - 1), 4)
        # Top EDGE rim, sampled across the flat middle of the tab's top row -
        # away from both corner arcs.
        $topRim = Max-Lum $shot ($sel.Left + $arcPad) ($sel.Right - $arcPad) $tabTop
        $selFillLum = [int]$selFill.R + $selFill.G + $selFill.B
        $stripLum = [int]$stripBg.R + $stripBg.G + $stripBg.B
        Write-Host "INFO  rim: top edge=$topRim vs fill=$selFillLum strip=$stripLum"
        Assert ($topRim -gt ($selFillLum + 30) -and $topRim -gt ($stripLum + 30)) `
            "T206: the tab's top edge carries a rim brighter than both its fill and the strip (rim=$topRim fill=$selFillLum strip=$stripLum)"
        # The SAME rim, on the tab's right side, at half height and again just
        # above the baseline. Same edge, same construction - only `y` differs,
        # which is exactly what the gradient is a function of.
        # Scanned strictly INSIDE the tab's right edge. Past it is strip, and
        # the strip is brighter than the selected tab's fill plus a rim this
        # far down the gradient (T679 retuned the rim to the card's ellipse,
        # which is ~0.07 at half height where the old straight ramp was 0.16) -
        # so a scan that reaches outboard reads the strip on both rows and
        # reports a flat rim however the rim actually behaves.
        $sideHi = Max-Lum $shot ($sel.Right - 3) ($sel.Right - 1) $selMidY
        $sideLo = Max-Lum $shot ($sel.Right - 3) ($sel.Right - 1) ($stripTop + $barH - 3)
        Write-Host "INFO  rim gradient: side@mid=$sideHi side@baseline=$sideLo"
        Assert-Wash ($sideHi -ge ($sideLo + 12)) `
            "T206: the rim FADES down the tab - a gradient, not a border (mid=$sideHi baseline=$sideLo)"

        # 8. THE FLARE. The selected tab's foot curves OUT into the baseline,
        #    so its silhouette is wider at the last row than at its middle.
        #    Measured on the RIGHT side, which faces open strip: the left side
        #    faces a neighbour whose own edge would end the scan early.
        function Right-Edge($shot, [int]$from, [int]$to, [int]$y, $bg) {
            $last = $from - 1
            for ($x = $from; $x -le $to; $x++) {
                $p = $shot.Bitmap.GetPixel($offX + $x, $y)
                if ([math]::Abs([int]$p.R - [int]$bg.R) -gt 8) { $last = $x }
            }
            return $last
        }
        $edgeMid = Right-Edge $shot ($sel.Right - 2) ($sel.Right + $outPad) $selMidY $stripBg
        $edgeBot = Right-Edge $shot ($sel.Right - 2) ($sel.Right + $outPad) ($stripTop + $barH - 1) $stripBg
        Write-Host "INFO  flare: right edge mid=$edgeMid baseline=$edgeBot"
        Assert ($edgeBot -ge ($edgeMid + 3)) `
            "T206: the selected tab FLARES at its baseline ($edgeBot vs $edgeMid at mid-height)"

        # 9. ANTIALIASING on the top-left corner arc. Stated in the task as
        #    "at least one pixel that is neither strip nor fill"; asserted as a
        #    DISTINCT-VALUE COUNT instead, which is the same claim without the
        #    flakiness - the narrow band between fill and strip is ~0.17px wide
        #    in signed-distance terms, so whether a pixel lands in it is luck,
        #    while "how many different values does this corner take" is not.
        #    A GDI region gives exactly two (strip and fill); a hard-edged
        #    region WITH a rim would give three. The composite gives a ramp.
        $arc = @{}
        $arcOther = 0
        for ($x = $sel.Left; $x -le ($sel.Left + $arcPad); $x++) {
            for ($y = $tabTop; $y -le ($tabTop + $arcPad); $y++) {
                $p = $shot.Bitmap.GetPixel($offX + $x, $y)
                $arc[[int]$p.R] = $true
                if ([math]::Abs([int]$p.R - [int]$stripBg.R) -gt 3 -and
                    [math]::Abs([int]$p.R - [int]$selFill.R) -gt 3) { $arcOther++ }
            }
        }
        Write-Host "INFO  corner arc: $($arc.Count) distinct values, $arcOther neither-strip-nor-fill"
        Assert ($arc.Count -ge 5) `
            "T206: the top-left corner arc is ANTIALIASED, not a hard edge ($($arc.Count) distinct values)"
        Assert ($arcOther -ge 1) `
            "T206: the arc holds pixels that are neither strip nor fill ($arcOther)"
    }

    # -----------------------------------------------------------------------
    # 4c. T209 / T204: the close "x" is a real icon button - it lights a
    #     ROUNDED fill on hover, and it acts where it PAINTS.
    #
    #     Pre-T204 it was the odd one out: hover recolored the glyph red and
    #     lit nothing ("why doesn't the x to close a tab have a similar
    #     hover?"). The claim is still made in two halves, but both are
    #     assertions now - the FILL used to skip, because a POSTED move cannot
    #     survive to the paint it dirties on this desktop (T233/T209) and T282
    #     is what fixed that.
    #
    #       * THE TRIGGER - from the `tab hover ...` debug oracle: a move onto
    #         the close button's box sets close=true, a move onto the tab's
    #         title area clears it. That is the hit test agreeing with the
    #         paint geometry, which is assertion 4's other half.
    #       * THE FILL - by pixels, from a HOVERED capture (T282), with the "+"
    #         as the POSITIVE CONTROL: it has lit a fill since long before
    #         T204, so under T204_NEUTERED it must still pass while the "x"
    #         fails. Each capture is probed at BOTH squares, so a frame where
    #         everything is lit cannot pass either.
    # -----------------------------------------------------------------------
    Close-TestWindowPixels $shot; $shot = Strip-Shot -Tabs 3 -TitlesAgree
    $selNow = @(Get-TestTabExtents -Window $top -Shot $shot -Metrics $m)
    if ($selNow.Count -lt 1) {
        Assert $false 'T204 hover: no measurable tab to hover'
    } else {
        $t3 = $selNow[$selNow.Count - 1]
        $cHitL = $t3.Right - $sm - $btnPaint - $btnPad
        $cHitR = $t3.Right - $sm + $btnPad
        $cCx = [int][Math]::Truncate(($cHitL + $cHitR) / 2)
        $cSqL = $cCx - [int][Math]::Truncate($btnPaint / 2)
        $cSqT = $m.StripBtnTop
        $cCy = $cSqT + [int]($btnPaint / 2)
        $pSqL = $t3.Right + $gap
        $pCx = $pSqL + [int]($btnPaint / 2)
        $pCy = $cCy

        # --- the TRIGGER ----------------------------------------------------
        $hoverLogged = $false
        if (Test-Path $errlog) {
            Clear-Content $errlog -ErrorAction SilentlyContinue
            # Each move's debug line is POLLED for (T1585), not read 300ms later.
            [void](Send-TestMouse -Window $top -Target $top -X ($clientX + $cCx) -Y ($clientY + $m.StripTopClient + $cCy) -Action move)
            $onClose = @(Wait-LogLines $errlog 'tab hover .*close=true')
            $hoverLogged = ($onClose.Count -gt 0)
            if ($hoverLogged) {
                Assert ($onClose.Count -gt 0) 'T204 trigger: a move onto the close button sets close=true'
                Clear-Content $errlog -ErrorAction SilentlyContinue
                [void](Send-TestMouse -Window $top -Target $top -X ($clientX + $t3.Left + 6) -Y ($clientY + $m.StripTopClient + $cCy) -Action move)
                $offClose = @(Wait-LogLines $errlog 'tab hover .*close=false')
                Assert ($offClose.Count -gt 0) 'T204 trigger: a move onto the tab title clears it again'
                Clear-Content $errlog -ErrorAction SilentlyContinue
                [void](Send-TestMouse -Window $top -Target $top -X ($clientX + $pCx) -Y ($clientY + $m.StripTopClient + $pCy) -Action move)
                $onPlus = @(Wait-LogLines $errlog 'tab hover .*plus=true')
                Assert ($onPlus.Count -gt 0) 'T204 trigger: a move onto the + sets plus=true (the same hit-test path)'
            }
        }
        if (-not $hoverLogged) {
            Write-Host 'SKIP T204 hover trigger: no debug oracle in the log (release build?)'
            $script:skipped++
        }

        # --- the FILL, and that it is ROUNDED --------------------------------
        # `fillRegion` insets the painted square by `inset` (xs) and rounds it
        # by `corner_r`. Two probes per button: the fill's top EDGE at its
        # horizontal center (lit, and clear of the centered mark) and the
        # fill's top-left CORNER pixel (cut away by the radius, so it must
        # stay the un-lit background - that is what separates a rounded fill
        # from a square one).
        #
        # T282 ENDED THE RACE THIS SECTION USED TO RUN. A posted move cannot
        # survive to the paint it dirties here - the leave is posted within a
        # frame and WM_PAINT is the lowest-priority message in the queue, so
        # the leave is always drained first and the painted frame is the
        # un-hovered one. It is an ORDERING problem, not a timing one: 300
        # posted moves in bursts of 25, interleaved with captures, never once
        # caught a lit fill (T209), and this section skipped on that.
        # `Get-TestHoverCapture` has the APP do the whole probe on one GUI-thread
        # stack - hit test, SEND the move, RedrawWindow(RDW_UPDATENOW),
        # PrintWindow - which the message loop is never reached in the middle
        # of, so the leave cannot interleave. Same PrintWindow, same pixels,
        # same bitmap indices as the resting capture below; only the ordering
        # differs.
        $ibInset = Get-TestChromeDip -Dip 2.0 -Scale $scale
        function Probe-Fill($shot, $sqL, [int]$cx, [int]$y0) {
            if ($null -eq $shot) { return $null }
            if ((Get-TestDistinctColors -Shot $shot -Whole) -lt 8) { return $null }
            $e = $shot.Bitmap.GetPixel($offX + $cx, $stripTop + $y0 + $ibInset + 1)
            $c = $shot.Bitmap.GetPixel($offX + $sqL + $ibInset, $stripTop + $y0 + $ibInset)
            return [pscustomobject]@{ Edge = [int]$e.R; Corner = [int]$c.R }
        }
        # Rest readings first, with the pointer parked off both buttons - parked
        # and photographed by the app on one stack, like the hovered captures
        # below (T1372), where a posted move and a flat 250ms sleep used to bet
        # that the move had been drained before the capture.
        $restShot  = Get-TestHoverCapture -Hwnd $top -Composed:(-not (Test-TestCompChromeOptedOut)) -X ($clientX + $t3.Left + 6) -Y ($clientY + $m.StripTopClient + $cCy)
        $restClose = Probe-Fill $restShot $cSqL $cCx $cSqT
        $restPlus  = Probe-Fill $restShot $pSqL $pCx $cSqT
        Close-TestHoverCapture $restShot

        # One capture per hovered button. Each is probed at BOTH squares: the
        # hovered one must light and the other must not, which is what says the
        # capture is of the hover it named rather than of a frame where
        # everything is lit or nothing is.
        $shotPlus  = Get-TestHoverCapture -Hwnd $top -Composed:(-not (Test-TestCompChromeOptedOut)) -X ($clientX + $pCx) -Y ($clientY + $m.StripTopClient + $cCy)
        $shotClose = Get-TestHoverCapture -Hwnd $top -Composed:(-not (Test-TestCompChromeOptedOut)) -X ($clientX + $cCx) -Y ($clientY + $m.StripTopClient + $cCy)
        $hotPlus   = Probe-Fill $shotPlus  $pSqL $pCx $cSqT
        $hotClose  = Probe-Fill $shotClose $cSqL $cCx $cSqT
        $coldPlus  = Probe-Fill $shotClose $pSqL $pCx $cSqT
        Write-Host ("INFO  hover fill: + rest=$(if($restPlus){$restPlus.Edge}) hot=$(if($hotPlus){$hotPlus.Edge}); " +
                    "x rest=$(if($restClose){$restClose.Edge}) hot=$(if($hotClose){$hotClose.Edge}); " +
                    "changed=$(if($shotPlus){$shotPlus.Changed})/$(if($shotClose){$shotClose.Changed})")
        # T946: the fill probes compare against a separately-taken rest shot,
        # which a capture of the wrong instant satisfies whenever the button
        # happens to look right. `changed` is the app's own answer (T845): did
        # the move alter a single pixel of the frame it photographed. Both
        # buttons light a fill, so both must say yes - and the value is in the
        # label, so a red line says whether the control stayed dark (changed
        # true, fill missing) or the capture missed the hover (changed false).
        Assert ($null -ne $shotPlus -and $shotPlus.Changed) `
            "T946: the hovered capture of the + is a frame the move CHANGED (changed=$(if($shotPlus){$shotPlus.Changed}); $(Get-LastHoverCaptureError))"
        Assert ($null -ne $shotClose -and $shotClose.Changed) `
            "T946: the hovered capture of the close x is a frame the move CHANGED (changed=$(if($shotClose){$shotClose.Changed}))"
        # The "+" has lit a fill since long before T204, so it is the POSITIVE
        # CONTROL: under T204_NEUTERED it must still pass while the close "x"
        # below fails. That asymmetry is the whole claim of this section, and
        # the SKIP this section used to take is what hid it.
        Assert ($null -ne $hotPlus -and $null -ne $restPlus -and $hotPlus.Edge -ge ($restPlus.Edge + 8)) `
            "T204 positive control: hovering the + lights a FILL (rest=$(if($restPlus){$restPlus.Edge}) hot=$(if($hotPlus){$hotPlus.Edge}); $(Get-LastHoverCaptureError))"
        Assert ($null -ne $coldPlus -and $null -ne $restPlus -and $coldPlus.Edge -lt ($restPlus.Edge + 8)) `
            "T204: ...and only the hovered one - the + is dark while the x is hovered (edge=$(if($coldPlus){$coldPlus.Edge}))"
        Assert ($null -ne $hotClose -and $null -ne $restClose -and $hotClose.Edge -ge ($restClose.Edge + 8)) `
            "T204: hovering the close x lights a FILL, not just a red glyph (rest=$(if($restClose){$restClose.Edge}) hot=$(if($hotClose){$hotClose.Edge}))"
        Assert-Wash ($null -ne $hotClose -and $hotClose.Corner -lt ($hotClose.Edge - 5)) `
            "T204: that fill is ROUNDED - its corner is cut away (corner=$(if($hotClose){$hotClose.Corner}) edge=$(if($hotClose){$hotClose.Edge}))"
        Assert-Wash ($null -ne $hotPlus -and $hotPlus.Corner -lt ($hotPlus.Edge - 5)) `
            "T204: the +'s fill is rounded the same way (corner=$(if($hotPlus){$hotPlus.Corner}) edge=$(if($hotPlus){$hotPlus.Edge}))"
        Close-TestHoverCapture $shotPlus
        Close-TestHoverCapture $shotClose

        # --- CLICK-THROUGH at the PAINTED center (assertion 4) ---------------
        # The regression the shared square risks is paint and hit test drifting
        # apart. Section 4 already proved it for the "+"; this is the close
        # button, aimed at the center of the square the pixels above were read
        # from, not at a rect the script derived on its own terms.
        # The oracle is the app's OWN tab list, over IPC. The two obvious local
        # ones both lie in one direction or the other: the pane's child window
        # is torn down on a refcount and can outlive the click by seconds
        # (3 -> 3 against a tab that had already left the strip), and counting
        # painted chiclets is blind under T206_NEUTERED, where an unselected
        # tab paints nothing so the count is 1 before AND after. `+list --json`
        # is neither - it reports the tab array, which is what closing a tab
        # changes.
        #
        # And it reports WHICH tabs (T756). A bare count says "a tab closed",
        # which a click that missed its button and hit the NEIGHBOUR's satisfies
        # exactly as well as the one this arm is about - measured, not feared:
        # with the run re-fitted under it the carried point closed a different
        # tab and the count arm passed. So the target is identified by the
        # terminal ids under the tab the click is aimed at, and the claim is
        # that THOSE are the ids that left.
        function Tab-Window {
            $j = & $exe +list --json 2>$null | ConvertFrom-Json -ErrorAction SilentlyContinue
            if ($null -eq $j) { return $null }
            $w = @($j.data.windows | Where-Object { [int64]$_.id -eq [int64]$top })
            if ($w.Count -eq 0) { return $null }
            return $w[0]
        }
        function Leaf-Ids($node) {
            if ($null -eq $node) { return @() }
            if ($node.type -eq 'leaf') { return @([string]$node.terminal.id) }
            return @(@(Leaf-Ids $node.left) + @(Leaf-Ids $node.right))
        }
        function Tab-Ids($w) {
            if ($null -eq $w) { return @() }
            return @(@($w.tabs) | ForEach-Object { Leaf-Ids $_.splits })
        }
        # THE POINT IS RE-READ AT CLICK TIME, NOT CARRIED (T756). `$cCx` above
        # was computed from a capture taken before the trigger moves and the
        # two hover captures - about two seconds and half a dozen round trips
        # earlier - and the app's hit test reads `tab_rects`, which the strip
        # re-fits on its own schedule (a title arriving from a tab's shell
        # widens it, T1396; the ratchet re-fits the run, T249/T737). When that
        # happens in the gap, the carried point lands in the tab's TITLE area
        # (select, not close) or past the run's end (nothing at all), and the
        # arm reports `3 -> 3` against a build with nothing wrong with it. That
        # is the 2026-08-11 red whose re-run was ALL PASS.
        #
        # So: re-measure, and wait for the run to STOP MOVING first - two
        # consecutive captures agreeing on the last tab's right edge, which is
        # an observable settled state rather than a longer sleep. Never falling
        # still is itself a failure, not a reason to click anyway.
        #
        # Two env hatches make the gap reproducible, because a race nobody can
        # trigger on purpose cannot be shown to be fixed:
        #   GHOZTTY_T756_PERTURB=1  adds a tab here, so the run re-fits between
        #                           the pixel read and the click - the shape of
        #                           the flake, on demand.
        #   GHOZTTY_T756_STALE=1    clicks the CARRIED point anyway, i.e. the
        #                           pre-T756 arm. PERTURB alone must pass;
        #                           PERTURB+STALE must fail, which is what says
        #                           this de-flaking did not just weaken the arm.
        if ($env:GHOZTTY_T756_PERTURB -eq '1') {
            Write-Host 'INFO  T756 perturb: adding a tab so the strip re-fits before the click'
            New-Tab
        }
        # Titles first, then pixels: the run cannot be measured while a shell is
        # still publishing what its tab should say (T756) - and since T1585 the
        # pixels are not settled by "two captures agree", which T756 measured
        # settling on a transient, but by the painted last tab landing on the
        # rect the app laid out for it once the strip has gone quiet.
        $qClick = Wait-StripQuiet -TitlesAgree
        $tolClick = [int]$m.FlareR + 2
        $clickCx = -1
        $clickSettle = "never settled ($($qClick.Note))"
        $pubLast = if ($qClick.Rects.Count -gt 0) { $qClick.Rects[$qClick.Rects.Count - 1] } else { $null }
        for ($s = 0; $s -lt 20 -and $null -ne $pubLast; $s++) {
            $sSh = Get-Shot
            $sExt = @(Get-TestTabExtents -Window $top -Shot $sSh -Metrics $m)
            Close-TestWindowPixels $sSh
            if ($sExt.Count -lt 1) { Start-Sleep -Milliseconds 100; continue }
            $right = $sExt[$sExt.Count - 1].Right
            if ([math]::Abs($right - $pubLast.Right) -le $tolClick) {
                $hitL = $right - $sm - $btnPaint - $btnPad
                $hitR = $right - $sm + $btnPad
                $clickCx = [int][Math]::Truncate(($hitL + $hitR) / 2)
                $clickSettle = "painted right=$right matches published $($pubLast.Right) after $($s + 1) capture(s); $($qClick.Note)"
                break
            }
            Start-Sleep -Milliseconds 100
        }
        Write-Host "INFO  close-click target: cx=$clickCx (carried cx=$cCx) - $clickSettle"
        Assert ($clickCx -ge 0) `
            "T204: the tab run falls still so the close button can be aimed at it ($clickSettle)"
        # A run that never fell still has already scored red above; fall back to
        # the carried point so the click below lands in THIS window rather than
        # at a negative x on somebody else's.
        if ($clickCx -lt 0) { $clickCx = $cCx }
        if ($env:GHOZTTY_T756_STALE -eq '1') {
            Write-Host "INFO  T756 stale: clicking the CARRIED point ($cCx), i.e. the pre-T756 arm"
            $clickCx = $cCx
        }
        $wBefore = Tab-Window
        $beforeN = if ($null -eq $wBefore) { -1 } else { @($wBefore.tabs).Count }
        $targetIds = @()
        if ($beforeN -gt 0) { $targetIds = @(Leaf-Ids @($wBefore.tabs)[$beforeN - 1].splits) }
        [void](Send-TestMouse -Window $top -Target $top -X ($clientX + $clickCx) -Y ($clientY + $m.StripTopClient + $cCy) -Button left -Action click)
        $afterN = $beforeN
        $afterIds = $targetIds
        for ($i = 0; $i -lt 12; $i++) {
            Start-Sleep -Milliseconds 250
            $wAfter = Tab-Window
            if ($null -eq $wAfter) { continue }
            $afterN = @($wAfter.tabs).Count
            $afterIds = @(Tab-Ids $wAfter)
            if ($beforeN -gt 0 -and $afterN -lt $beforeN) { break }
        }
        $survivors = @($targetIds | Where-Object { $afterIds -contains $_ })
        Assert ($beforeN -gt 0 -and $afterN -ge 0 -and $afterN -lt $beforeN -and $targetIds.Count -gt 0 -and $survivors.Count -eq 0) `
            ("T204: a click at the close button's PAINTED center closes THAT tab " +
             "($beforeN -> $afterN tabs; target=$($targetIds -join ',') still-open=$($survivors -join ','))")
    }

    # -----------------------------------------------------------------------
    # 5. Many tabs shrink instead of running off the end of the strip
    # -----------------------------------------------------------------------
    # T235: "enough tabs" is derived from the MEASURED slot, not from a
    # constant. A content-sized tab can be far narrower than the retired 200
    # DIP cap, in which case ceil(clientW / 200) tabs would not fill the run at
    # all and this section would assert nothing.
    $want = [int][math]::Ceiling($runW / $slotW) + 4
    # The case with the MOST title traffic in the file: $want shells all
    # publishing twice. It used to be read 800ms after the last ctrl+t (T1585);
    # now every tab is listed (New-Tab waits for each), every title has agreed,
    # and the paint matches the layout, before anything is measured.
    $st5 = Read-StripState
    $n5 = if ($null -ne $st5) { $st5.Count } else { -1 }
    for ($i = 0; $i -lt $want; $i++) { New-Tab }
    Close-TestWindowPixels $shot; $shot = Strip-Shot -Tabs ($n5 + $want) -TitlesAgree
    $ext = Selected-Extent $shot
    $manyW = $ext[1] - $ext[0]
    Write-Host "INFO  many tabs: left=$($ext[0]) right=$($ext[1]) w=$manyW (preferred was $tabW; $script:settleNote)"
    Assert ($script:stripState.Ok) "many tabs: all $($n5 + $want) tabs are listed and their titles agree before measuring ($script:settleNote)"
    # Shrink only UNDER PRESSURE, and this is the pressure: the same title that
    # got its preferred width above now gets less.
    Assert ($manyW -gt 0 -and $manyW -lt $tabW) "many tabs: tab width shrank below its preferred width ($manyW < $tabW)"
    Assert ($manyW -ge ($minTabW - $tabGap - 3)) "many tabs: never below the floor ($manyW >= $minTabW - $tabGap)"
    # The run's own right limit, from the shared datum: one group gap short of
    # where the "+" may paint. Restating it as "clientW - padR - 2*btn - gap"
    # was a private copy of the button band, and it counted TWO buttons - which
    # stopped being true the moment T260 made the "=" conditional.
    $bandLeft = $m.RunRight - $gap
    Assert ($ext[1] -le $bandLeft) "many tabs: the tab run never reaches the button band ($($ext[1]) <= $bandLeft)"
    Assert (-not (Any-Accent-Blue $shot)) 'many tabs: still no accent rule anywhere in the strip'
    Close-TestWindowPixels $shot

    # -----------------------------------------------------------------------
    # 6. The right-anchored button is pinned to the right END OF THE STRIP -
    #    its PAINTED square inset by the same padding the first tab gets on the
    #    left, not flush against the window border ("the hamburger button has
    #    no gap between it and the border"). Its hit box is allowed to reach
    #    into that pad (T232: a forgiving click target is free precisely
    #    because it is invisible), so the miss is asserted at the outermost
    #    pixel column - past the hit box, which no amount of forgiveness may
    #    cross.
    #
    #    WHICH button that is depends on the window (T260). This one draws its
    #    own caption, so the caption's "..." hosts the menu and the strip's "="
    #    is not painted at all: the "+" inherits the slot, and section 5 has
    #    just filled the strip, so it is sitting at its limit. The assertion is
    #    therefore that the right-most square opens a TAB and NO menu - which
    #    is a stronger statement than the old one, because it fails both if the
    #    inset is wrong and if the retired "=" came back.
    # -----------------------------------------------------------------------
    #    Two oracles, because since T263 a click at that column is not even
    #    the strip's to decline: the merged row hands its right end to the
    #    caption, so the window itself routes it away as a non-client hit
    #    (asserted first, from the app's own WM_NCHITTEST). The click is then
    #    delivered in the CLIENT form on purpose - the message the strip's own
    #    handler reads - so "the hit box stops short of the border" is still
    #    measured against the strip rather than assumed from the routing.
    $edgeRoute = Get-TestMouseRoute -Window $top `
        -X ($clientX + $clientW - 1) -Y ($clientY + $m.StripTopClient + [int]($barH / 2))
    Assert $edgeRoute.NonClient `
        "right inset: the window's last column belongs to the caption, not the strip (hit $($edgeRoute.Code))"
    $st6 = Read-StripState
    Strip-Click ($clientW - 1) -Client
    # Nothing must happen, so wait for the strip to be observed still (T1585).
    # The oracle is the app's tab list: the pane child-window count this used
    # to compare still holds section 4c's closed tab, which can go away at any
    # moment and read as a change the click never made.
    $q6 = Wait-StripQuiet
    Assert ((Get-TestWindow -ProcessId $app.Pid -Class '#32768') -eq [IntPtr]::Zero) `
        'right inset: the strip does not run flush to the window border (a click at the edge opens nothing)'
    Assert ($null -ne $st6 -and $q6.Count -eq $st6.Count) `
        "right inset: ...and not a tab either - the hit box stops short of the border ($(if ($st6) { $st6.Count }) -> $($q6.Count) listed; $($q6.Note))"

    # -Client for the same reason as the edge probe above: the claim is about
    # what the STRIP does with that slot, and the merged row's right end is the
    # caption's button cluster - a routed click there would close the window
    # (it lands on HTCLOSE) rather than answer the question.
    Strip-Click ($clientW - $padR - [int]($btnPaint / 2)) -Client
    # A menu that must NOT open: the popup wait itself is the observation
    # window (it returns the moment one appears), so the flat 500ms that used
    # to precede it is folded into its timeout (T1585).
    $menu = Wait-TestPopupMenu -ProcessId $app.Pid -TimeoutMs 1700
    Assert ($menu -eq [IntPtr]::Zero) `
        'T260: the strip carries NO menu button on a window whose caption hosts the menu'
    if ($menu -ne [IntPtr]::Zero) {
        # Escape it back closed so teardown is clean. Send-TestControlKey posts
        # without touching focus; Send-TestKeys would SetFocus and dismiss it
        # by accident, which would score this assertion for free.
        [void](Send-TestControlKey -Control $menu -Key Escape)
        for ($k = 0; $k -lt 20 -and (Get-TestWindow -ProcessId $app.Pid -Class '#32768') -ne [IntPtr]::Zero; $k++) {
            Start-Sleep -Milliseconds 100
        }
    }

    # ...and the "+" is still there and still works, wherever the run left it.
    # PUBLISHED, not assumed at the limit: under pressure the tabs divide the run
    # evenly and the remainder can leave the "+" most of a tab short of its
    # limit. This used to measure the run off a capture and then re-apply the
    # layout's own `min(runRight + gap, plus_limit)` rule, which is the second
    # copy of a product rule that T231 exists to delete.
    # Waited on the app's own tab list (T1585), not 500ms of hope. The pane
    # child-window count this used to read is the oracle section 4c already
    # rejected: the tab section 4c closed still has its child window at this
    # point (measured: 13 listed, 14 panes), so the count says nothing.
    $listedNow = (Read-StripState).Count
    $plus = (Get-TestStripRegions -Window $top -Exe $exe).NewTab
    Assert ($null -ne $plus) 'the strip still reports a "+" with the run overrun by tabs'
    Strip-Click $plus.CenterX
    $listedAfter = Wait-TabCount ($listedNow + 1)
    Assert ($listedAfter -gt $listedNow) `
        "the `"+`" survives the strip being full and still opens a tab ($listedNow -> $listedAfter listed)"

    Assert (-not ($app.Process -and $app.Process.HasExited)) 'no crash'

    # -----------------------------------------------------------------------
    # 7. T235: a long title GROWS its tab instead of being ellipsized.
    #
    #    The user's report, in pixels: ". Fix background p..." truncated in a
    #    single tab on a wide window with most of the strip empty. Sections 1-6
    #    above cannot see this - every tab in that window carries the SAME
    #    shell-set title, so a fixed cap and a content-derived width are
    #    indistinguishable there. This needs two DIFFERENT titles in one window.
    #
    #    Fresh instance, tab 1 launched with `-e cmd.exe /K title <long token>`
    #    so its title is known and long. Then ctrl+t opens tab 2 on the default
    #    shell (a short title) and TAKES the selection - which is what makes
    #    both widths readable off one capture: the selected chiclet is the only
    #    thing the pixel oracle can measure directly, and tab 1's SLOT is
    #    exactly where tab 2's left edge starts.
    # -----------------------------------------------------------------------
    Kill-RepoInstances
    $longTitle = 'TabTitleLongEnoughToHaveBeenTruncatedByTheOldTwoHundredDipCap'
    # stderr again, for section 9's `tab strip freeze=...` oracle - the same
    # arrangement (and the same reason) as the first instance above.
    $errlog2 = Join-Path $env:TEMP 'ghoztty-tabstrip-stderr2.log'
    Remove-Item $errlog2 -ErrorAction SilentlyContinue
    $app2 = Start-OnTestDesktop -Exe $exe -StdErr $errlog2 -Arguments @(
        '--config-default-files=false',
        '--background=#000000',
        '--window-show-tab-bar=always',
        '--macos-pane-style=flat',
        '--session-persistence=false',
        '-e', 'cmd.exe', '/K', 'title', $longTitle
    )
    $top = Wait-LaunchedTop $app2 'long-title'
    # Same size as the first window, for the same reason (above).
    Write-Host "INFO  long-title resize: $(Resize-AndSettle -Window $top -Width 1400 -Height 800)"

    # Re-derive the geometry for THIS window: the pixel helpers above read
    # these script-scope variables at call time, so reassigning them re-points
    # them at the new instance.
    # Same datum as above, re-measured for THIS window (a different window can
    # be on a different monitor at a different DPI), from the one helper (T257).
    $m = Get-TestChromeMetrics -Window $top -StripVisible $true
    $clientX = $m.ClientLeft; $clientY = $m.ClientTop; $clientW = $m.ClientW
    $offX = $m.OffX
    $offY = $m.OffY
    $panes2 = @(Get-TestChildWindows -Window $top -Class 'GhozttyTerminal' | Where-Object Visible)
    if ($panes2.Count -lt 1) { Write-Host 'SETUP FAIL: long-title pane not found'; exit 1 }
    $scale = $m.Scale
    $sm    = $m.PadSm
    $sq    = $m.BtnPaint
    $capH  = $m.CaptionH
    $barH  = $panes2[0].Top - $clientY - $m.StripTopClient
    $stripTop = $m.StripTop
    $runW = $m.RunW
    $capW = $m.TabCap
    if (-not (Focus-TestWindow -Window $top -Child ([IntPtr]$panes2[0].Hwnd))) {
        Write-Host 'SETUP FAIL: could not focus the long-title GUI'; exit 1
    }

    # Tab 1's title is one this script chose, so it is waited for EXACTLY
    # (T1585) - cmd.exe shows "<path> - title ..." while the command runs.
    $shot = Strip-Shot -Tabs 1 -FirstTitle $longTitle
    Write-Host "INFO  long-title capture: $script:settleNote"
    $ext = Selected-Extent $shot
    $longW = $ext[1] - $ext[0]
    Write-Host "INFO  long title: left=$($ext[0]) right=$($ext[1]) w=$longW runW=$runW cap=$capW"
    Assert ($ext[0] -ge 0) 'long title: the selected chiclet is painted (positive control for section 7)'
    Assert ($longW -le ($capW - $tabGap + 3)) `
        "long title: still capped at 50% of the run ($longW <= $capW - $tabGap)"

    # Second tab, default shell, short title - and it takes the selection.
    Close-TestWindowPixels $shot
    # Tab 2's title is its shell's, so it cannot be predicted - and cannot be
    # agreed against tab 1's. A LONGER quiet window stands in for agreement
    # (T1585): the shell's two titles each hold still for a few hundred ms.
    New-Tab
    $shot = Strip-Shot -Tabs 2 -FirstTitle $longTitle -QuietMs 1500
    Write-Host "INFO  two-title capture: $script:settleNote"
    $ext2 = Selected-Extent $shot
    $shortW = $ext2[1] - $ext2[0]
    $longSlot = $ext2[0] - $padL
    Write-Host "INFO  short title: left=$($ext2[0]) right=$($ext2[1]) w=$shortW; long slot=$longSlot"
    # T1396: the widths alone cannot say WHY two tabs measure the same, and for
    # six weeks the answer was "the long title never reached the strip". Name
    # the strings the strip is actually sizing from, so the next failure here
    # is one line of reading rather than a bisect.
    $j7 = & $exe +list --json 2>$null | ConvertFrom-Json -ErrorAction SilentlyContinue
    if ($j7 -and $j7.data -and $j7.data.windows) {
        foreach ($w7 in $j7.data.windows) {
            foreach ($tb7 in $w7.tabs) { Write-Host "INFO  strip tab $($tb7.id): '$($tb7.title)'" }
            $ts7 = $w7.chrome.tab_strip
            if ($ts7) {
                foreach ($r7 in $ts7.tabs) { Write-Host "INFO  strip rect: left=$($r7.left) right=$($r7.right) w=$($r7.right - $r7.left)" }
            }
        }
    }
    Assert ($shortW -gt 0) 'two titles: the new short-titled tab is selected and measurable'
    # THE assertion. Under a fixed cap both tabs would be the same width; under
    # content sizing the long one is wider, and it is wider by roughly the
    # difference in the two titles.
    # T1396: "wider by any amount" was satisfiable by two tabs of IDENTICAL
    # width, because the slot carries the gap - so the assertion scored a pass
    # for six weeks over a strip where the long title never arrived at all. The
    # margin is on the WIDTHS, and it is a real one: these two titles differ by
    # ~47 characters, so anything under a handful of characters' worth of pixels
    # means the long title is not reaching the strip.
    $longWFromSlot = $longSlot - $tabGap
    Assert ($longWFromSlot -ge ($shortW + 60)) `
        "T235: the long-titled tab is substantially WIDER than the short-titled one (w=$longWFromSlot vs $shortW + 60)"
    Assert ([math]::Abs($longSlot - ($longW + $tabGap)) -le 3) `
        "T235: tab 2's left edge is exactly tab 1's slot ($longSlot vs $($longW + $tabGap))"
    # ... and it is allowed past the retired 200 DIP constant. Only checkable
    # when the proportional cap is the looser of the two; say so when it is not,
    # rather than scoring a pass that asserted nothing.
    if (($capW - $tabGap) -gt ($maxTabWOld - $tabGap)) {
        Assert ($longW -gt ($maxTabWOld - $tabGap)) `
            "T235: the long title is no longer pinned to the retired 200 DIP cap ($longW > $($maxTabWOld - $tabGap))"
    } else {
        Write-Host "INFO  skipped the retired-cap comparison: this window's 50% cap ($capW) is tighter than 200 DIP ($maxTabWOld)"
    }
    Close-TestWindowPixels $shot

    # -----------------------------------------------------------------------
    # 8. T249: a tab GROWS with its title and never narrows on its own.
    #
    # T235 made a tab's width its title's width, and a shell rewrites that
    # string per command with no configuration at all: cmd.exe retitles itself
    # "<cmd.exe path> - <command>" for the duration of every command and back
    # afterwards. Measured before the fix (3 tabs, this window size, 125%): one
    # ordinary `ping` moved tab 2 and the "+" +186 px on start and -186 px on
    # finish, and the point that had been tab 2's centre was, mid-command,
    # inside TAB 1 - a click there selects the wrong tab.
    #
    # The rule splits the motion by who caused it: the grow happens as the user
    # submits a command (and refusing it would ellipsize a title with strip to
    # spare, which is the whole of T235), the shrink fires minutes later
    # attributable to nothing. So the grow stays and the return trip goes.
    #
    # Rects come from the app's own published regions (T231), which are the
    # rects its hit tests read - so "did a click target move" is answered
    # exactly, not scanned for.
    # -----------------------------------------------------------------------
    $t8 = & $exe +list --json 2>$null | ConvertFrom-Json -ErrorAction SilentlyContinue
    $w8 = $t8.data.windows | Where-Object { [int64]$_.id -eq [int64]$top }
    $pane8 = $w8.tabs[0].splits.terminal.id
    function Set-Tab1Title([string]$t) {
        # argv-audit: $t is this helper's parameter and every caller passes a literal tab title.
        [void](& $exe +send-keys --target=$pane8 "title $t" Enter 2>$null)
        # The title is this script's own, so the app is asked for it exactly,
        # and then for the strip to fall still around it (T1585) - not 900ms.
        # echo-marker: the wait reads the TAB TITLE from +list --json, never the screen, and echoing "title $t" sets no title
        $q = Wait-StripQuiet -FirstTitle $t
        # A title that never arrives is a precondition failure, not a detail:
        # every arm below reads a width change as the title's doing (T1585).
        Assert $q.Ok "the title '$t' reached tab 1 and the strip fell still ($($q.Note))"
    }
    # A resize re-fits the run; the strip is read once it has gone quiet again.
    function Resize-AndSettle([int]$w) {
        Set-TestWindowSize -Window $top -Width $w -Height 800 | Out-Null
        [void](Wait-StripQuiet)
    }
    if (-not $pane8) {
        Write-Host 'SKIP  T249 grow-only: could not resolve tab 1 pane id from +list --json'
        $script:skipped++
    } else {
        # Start from a tab that is NOT already at the 50% cap: section 7 left
        # tab 1 pinned there, and a tab at the cap cannot grow, so the control
        # below would fail against a perfectly good ratchet. Shortening the
        # title deliberately does nothing on its own - that is the feature - so
        # a structural relayout re-fits it. A RESIZE is used for that here
        # rather than a third tab: it is the commonest structural event, and a
        # strip left near capacity would legitimately RELEASE the ratchet
        # mid-arm (which is correct behaviour and would read as a failure).
        Set-Tab1Title 'aa'
        Resize-AndSettle 1360
        $r0 = Get-TestStripRegions -Window $top -Exe $exe
        Set-Tab1Title 'a-title-long-enough-to-widen-a-tab-well-short-of-the-cap'
        $r1 = Get-TestStripRegions -Window $top -Exe $exe
        Write-Host ("INFO  T249 grow: t1w $($r0.Tabs[0].Width) -> $($r1.Tabs[0].Width), " +
                    "t2.left $($r0.Tabs[1].Left) -> $($r1.Tabs[1].Left), " +
                    "plus.left $($r0.NewTab.Left) -> $($r1.NewTab.Left)")
        # Teeth on the grow side: a longer title must still take the room, or
        # the two no-motion assertions below would pass against a frozen strip.
        Assert ($r1.Tabs[0].Width -gt $r0.Tabs[0].Width) `
            "T249 control: a longer title still WIDENS its tab ($($r0.Tabs[0].Width) -> $($r1.Tabs[0].Width))"
        Assert ($r1.Tabs[1].Left -gt $r0.Tabs[1].Left) `
            "T249 control: growing tab 1 still moves tab 2 right ($($r0.Tabs[1].Left) -> $($r1.Tabs[1].Left))"

        # THE assertion: the title goes back to something tiny and NOTHING moves.
        Set-Tab1Title 'x'
        $r2 = Get-TestStripRegions -Window $top -Exe $exe
        Write-Host ("INFO  T249 shrink: t1w $($r1.Tabs[0].Width) -> $($r2.Tabs[0].Width), " +
                    "t2.left $($r1.Tabs[1].Left) -> $($r2.Tabs[1].Left), " +
                    "plus.left $($r1.NewTab.Left) -> $($r2.NewTab.Left)")
        Assert ($r2.Tabs[0].Width -eq $r1.Tabs[0].Width) `
            "T249: a shorter title does NOT narrow the tab ($($r1.Tabs[0].Width) -> $($r2.Tabs[0].Width))"
        Assert ($r2.Tabs[1].Left -eq $r1.Tabs[1].Left) `
            "T249: tab 2 does not slide when tab 1's title shortens ($($r1.Tabs[1].Left) -> $($r2.Tabs[1].Left))"
        Assert ($r2.NewTab.Left -eq $r1.NewTab.Left) `
            "T249: the '+' does not walk when tab 1's title shortens ($($r1.NewTab.Left) -> $($r2.NewTab.Left))"

        # ... and the strip is not frozen: a structural relayout re-fits it, so
        # the ratchet cannot leave a tab permanently wide for a string nobody
        # can see. A resize is one; so are opening or closing a tab, reordering
        # one, and a DPI change.
        Resize-AndSettle 1400
        $r3 = Get-TestStripRegions -Window $top -Exe $exe
        Write-Host "INFO  T249 re-fit: t1w $($r2.Tabs[0].Width) -> $($r3.Tabs[0].Width) after a resize"
        Assert ($r3.Tabs[0].Width -lt $r2.Tabs[0].Width) `
            "T249: a structural relayout re-fits the ratcheted tab ($($r2.Tabs[0].Width) -> $($r3.Tabs[0].Width))"
    }

    # -----------------------------------------------------------------------
    # 9. T737: the strip cannot change width while the pointer is inside it.
    #
    # The residual T249 left behind. T249 deleted the SHRINK half of the
    # motion; the GROW half is still there by design (a title must never
    # ellipsize with strip to spare, which is T235), and it can still be
    # unattributable: a BACKGROUND tab whose command starts widens that tab and
    # slides every tab right of it. If a hand is already resting on one of
    # those, the click lands on the wrong tab.
    #
    # The rule: while the pointer is anywhere in the strip - over a tab, over
    # the empty run, over the buttons - the ratchet stops raising, so no width
    # can change under it. The deferred grow lands on the first paint after the
    # pointer leaves.
    #
    # WHAT IS ASSERTED WHERE, and why it is split. The RULE (a frozen grow
    # changes nothing, an unfrozen one still does, a fresh tab still gets its
    # width, the release still fires) is four unit tests at 1.0/1.25/1.5/2.0 in
    # tab_strip_layout.zig - pure geometry, no window. What cannot be asserted
    # from out here is the pair "a growth arrives WHILE the pointer is inside":
    # a posted WM_MOUSEMOVE is chased by WM_MOUSELEAVE within a frame on this
    # desktop (T233), so the freeze cannot be HELD across a title change
    # arriving from a pane. What this section proves instead is the WIRING -
    # that a real paint taken with the pointer in the strip runs the frozen
    # path, and one taken with the pointer in a pane does not - using
    # `capture-hover` (T282), which sends the move and paints on ONE GUI-thread
    # stack, so the leave cannot land in between.
    # -----------------------------------------------------------------------
    $r9 = Get-TestStripRegions -Window $top -Exe $exe
    if (-not $pane8 -or -not $r9 -or -not $r9.NewTab -or @($r9.Tabs).Count -lt 2) {
        Write-Host 'SKIP  T737 freeze: no strip regions / fewer than two tabs / no tab 1 pane to retitle'
        $script:skipped++
    } else {
        # --- 9a. the residual is REAL, measured rather than assumed ---------
        # A BACKGROUND tab (tab 1; section 7 left tab 2 selected) starts a
        # command, and every click target right of it moves. This is the hazard
        # the freeze exists to remove, and it is worth a number: if this moved
        # nothing, T737 would have been closable as observed-and-fine.
        $before = Get-TestStripRegions -Window $top -Exe $exe
        Set-Tab1Title 'a-background-command-that-makes-this-tab-much-wider-than-it-was'
        $after = Get-TestStripRegions -Window $top -Exe $exe
        $dT2   = $after.Tabs[1].Left - $before.Tabs[1].Left
        $dPlus = $after.NewTab.Left - $before.NewTab.Left
        Write-Host ("INFO  T737 residual: a BACKGROUND tab's title growing moved tab 2 by $dT2 px " +
                    "and the '+' by $dPlus px (unattributable motion under a resting pointer)")
        Assert ($dT2 -gt 0 -and $dPlus -gt 0) `
            "T737: the residual is real - a background tab's grow still slides its neighbours (t2 +$dT2, + +$dPlus)"

        # --- 9b. a paint with the pointer IN the strip is frozen ------------
        # The point is the empty run between the last tab and the "+": not a
        # tab, which is exactly the case `hover_tab` could not cover - the tab
        # you are ABOUT to click is not the one you are over.
        $lastTab = $after.Tabs[$after.Tabs.Count - 1]
        $gapMid  = [int][Math]::Truncate(($lastTab.Right + $after.NewTab.Left) / 2)
        if ($gapMid -le $lastTab.Right) { $gapMid = $after.NewTab.Left + 2 }
        $stripY  = $clientY + $m.StripTopClient + [int]($barH / 2)
        $freezeLogged = $false
        if (Test-Path $errlog2) {
            Clear-Content $errlog2 -ErrorAction SilentlyContinue
            $hov = Get-TestHoverCapture -Hwnd $top -Composed:(-not (Test-TestCompChromeOptedOut)) -X ($clientX + $gapMid) -Y $stripY
            $lines = @(Wait-LogLines $errlog2 'tab strip freeze=')
            $freezeLogged = ($lines.Count -gt 0)
            if (-not $hov) {
                Assert $false "T737: capture-hover over the strip run failed ($(Get-LastHoverCaptureError))"
            } elseif (-not $freezeLogged) {
                Write-Host 'SKIP  T737 freeze oracle: no `tab strip freeze=` line in the log (release build?)'
                $script:skipped++
            } else {
                $hot = @($lines | Where-Object { $_.Line -match 'freeze=1' })
                Assert ($hot.Count -gt 0) `
                    "T737: a paint taken with the pointer in the strip run runs the FROZEN path ($($lines.Count) strip paints, $($hot.Count) frozen)"
            }
            if ($hov) { Close-TestHoverCapture $hov }

            # --- 9c. the control: a pointer in a PANE freezes nothing -------
            # Teeth on 9b both ways: the same probe, one strip-height lower,
            # must log paints (so "no freeze=1" cannot pass against a build
            # that painted nothing) and none of them frozen.
            Clear-Content $errlog2 -ErrorAction SilentlyContinue
            $paneY = $clientY + $m.StripTopClient + $barH + 40
            $ctl = Get-TestHoverCapture -Hwnd $top -Composed:(-not (Test-TestCompChromeOptedOut)) -X ($clientX + $gapMid) -Y $paneY
            $ctlLines = @(Wait-LogLines $errlog2 'tab strip freeze=')
            if (-not $ctl) {
                Assert $false "T737 control: capture-hover over the pane failed ($(Get-LastHoverCaptureError))"
            } else {
                Assert ($ctlLines.Count -gt 0) `
                    'T737 control: the strip still repaints when the pointer is in a pane (negative control has teeth)'
                $ctlHot = @($ctlLines | Where-Object { $_.Line -match 'freeze=1' })
                Assert ($ctlHot.Count -eq 0) `
                    "T737 control: a pointer in a pane does NOT freeze the strip ($($ctlHot.Count) frozen paints)"
                Close-TestHoverCapture $ctl
            }
        } else {
            Write-Host 'SKIP  T737 freeze oracle: stderr was not captured for this instance'
            $script:skipped++
        }

        # --- 9d. nothing stays latched -------------------------------------
        # The freeze is a live pointer state, not a mode: once the pointer is
        # gone the strip is free again, and a further grow takes its room.
        $r9a = Get-TestStripRegions -Window $top -Exe $exe
        Set-Tab1Title 'a-background-command-that-makes-this-tab-much-wider-than-it-was-and-then-some-more'
        $r9b = Get-TestStripRegions -Window $top -Exe $exe
        Write-Host ("INFO  T737 unlatch: t1w $($r9a.Tabs[0].Width) -> $($r9b.Tabs[0].Width) after the probes")
        Assert ($r9b.Tabs[0].Width -ge $r9a.Tabs[0].Width) `
            "T737: the strip is not left frozen once the pointer is gone ($($r9a.Tabs[0].Width) -> $($r9b.Tabs[0].Width))"

        # --- 9e. T1576: a growth ARRIVING while the pointer is inside -------
        # The pair 9b could not hold: 9b's frozen paint had nothing arriving,
        # because a title sent from out here lands on a later GUI-thread turn,
        # after the leave. `capture-hover -Retitle` applies the title through
        # the OSC title path BETWEEN the move and the paint, so the strip paint
        # it photographs has the pointer inside AND a wider title waiting - and
        # must refuse it (`deferred` >= 1). Once the leave lands, the grow
        # takes its room (tab 2 slides right), which is T737's "the deferred
        # grow lands on the first paint after the pointer leaves".
        #
        # Each arm starts from a tab that is NOT at the 50% cap - 9d left tab 1
        # pinned near it, and a tab at the cap cannot grow, so the arm would
        # read deferred=0 against a perfectly good freeze. A short title alone
        # re-fits nothing (that is the T249 ratchet), so a resize re-fits it.
        $growTitle = 'a-title-long-enough-to-widen-a-tab-well-short-of-the-cap'
        # A DIFFERENT short title each time (T1585). 9e's grow is applied by the
        # probe straight to the app (the OSC path), behind the shell's back, so
        # the shell still believes its title is the 'aa' it set last - and a
        # second `title aa` changes nothing it can see, so it sends nothing. The
        # 900ms sleep this replaced never noticed: 9f then retitled a tab that
        # already WORE the grow title, so its "taken at once, nothing deferred"
        # control held for any build, frozen or not.
        $script:narrowN = 0
        function Reset-Tab1Narrow([int]$w) {
            $script:narrowN++
            Set-Tab1Title "a$($script:narrowN)"
            Resize-AndSettle $w
        }
        function Get-FreezeLines {
            @(Select-String -Path $errlog2 -Pattern 'tab strip freeze=(\d) deferred=(\d+)' -ErrorAction SilentlyContinue |
                ForEach-Object { [pscustomobject]@{ Freeze = [int]$_.Matches[0].Groups[1].Value; Deferred = [int]$_.Matches[0].Groups[2].Value } })
        }
        if (-not (Test-Path $errlog2) -or -not $freezeLogged) {
            Write-Host 'SKIP  T1576 arriving-grow arm: no freeze oracle in the log for this instance'
            $script:skipped++
        } else {
            Reset-Tab1Narrow 1360
            $e0 = Get-TestStripRegions -Window $top -Exe $exe
            $eLast = $e0.Tabs[$e0.Tabs.Count - 1]
            $eGap  = [int][Math]::Truncate(($eLast.Right + $e0.NewTab.Left) / 2)
            if ($eGap -le $eLast.Right) { $eGap = $e0.NewTab.Left + 2 }
            Clear-Content $errlog2 -ErrorAction SilentlyContinue
            $arr = Get-TestHoverCapture -Hwnd $top -Composed:(-not (Test-TestCompChromeOptedOut)) -X ($clientX + $eGap) -Y $stripY `
                -RetitleTarget $pane8 -Retitle $growTitle
            [void](Wait-LogLines $errlog2 'tab strip freeze=')
            $eLines = @(Get-FreezeLines)
            if (-not $arr) {
                Assert $false "T1576: capture-hover with a retitle over the strip run failed ($(Get-LastHoverCaptureError))"
            } else {
                Assert $arr.Retitled 'T1576: the probe applied the title change on the hover stack'
                $held = @($eLines | Where-Object { $_.Freeze -eq 1 -and $_.Deferred -ge 1 })
                Assert ($held.Count -gt 0) `
                    ("T1576: a growth arriving WHILE the pointer is in the strip is held back " +
                     "($($eLines.Count) strip paints, $($held.Count) frozen with a grow deferred)")
                Close-TestHoverCapture $arr
            }
            $e1 = Get-TestStripRegions -Window $top -Exe $exe
            Write-Host ("INFO  T1576 release: t1w $($e0.Tabs[0].Width) -> $($e1.Tabs[0].Width), " +
                        "t2.left $($e0.Tabs[1].Left) -> $($e1.Tabs[1].Left) once the pointer left")
            Assert ($e1.Tabs[1].Left -gt $e0.Tabs[1].Left) `
                "T1576: the held grow lands once the pointer leaves (t2.left $($e0.Tabs[1].Left) -> $($e1.Tabs[1].Left))"

            # --- 9f. the control: the same arriving grow, pointer in a PANE --
            # Teeth on 9e: with the pointer outside the strip the identical
            # title change must be taken at once (no paint frozen, none with a
            # grow deferred) - so 9e's deferred count is the freeze's doing and
            # not a property of the retitle path or of the cap.
            Reset-Tab1Narrow 1400
            Clear-Content $errlog2 -ErrorAction SilentlyContinue
            $ctlArr = Get-TestHoverCapture -Hwnd $top -Composed:(-not (Test-TestCompChromeOptedOut)) -X ($clientX + $eGap) -Y $paneY `
                -RetitleTarget $pane8 -Retitle $growTitle
            [void](Wait-LogLines $errlog2 'tab strip freeze=')
            $fLines = @(Get-FreezeLines)
            if (-not $ctlArr) {
                Assert $false "T1576 control: capture-hover with a retitle over the pane failed ($(Get-LastHoverCaptureError))"
            } else {
                Assert ($fLines.Count -gt 0) 'T1576 control: the strip repaints for the title change (negative control has teeth)'
                $fHeld = @($fLines | Where-Object { $_.Freeze -eq 1 -or $_.Deferred -ge 1 })
                Assert ($fHeld.Count -eq 0) `
                    "T1576 control: with the pointer in a pane the same grow is taken at once ($($fHeld.Count) frozen/deferred paints)"
                Close-TestHoverCapture $ctlArr
            }
        }
    }

    Assert (-not ($app2.Process -and $app2.Process.HasExited)) 'no crash (long-title instance)'
} catch {
    # T1511: the foreground-leak check below is part of this run too, so this
    # try cannot END in `Complete-TestBody`. It SCORES its own throw instead.
    Assert $false "the run threw and did not finish its sections: $($_.Exception.Message)"
} finally {
    Remove-TestDesktop
    Kill-RepoInstances
}

$fgSeen = @(Stop-TestForegroundWatch)
Write-Host "foreground pids seen on the interactive desktop: $($fgSeen -join ' ')"
if (-not $Interactive -and $env:GHOZTTY_TEST_INTERACTIVE -ne '1') {
    $launched = @(Get-TestLaunchedPids)
    Assert ($fgSeen.Count -gt 0) 'the foreground watcher actually sampled (negative control)'
    $leaked = @($launched | Where-Object { $fgSeen -contains $_ })
    Assert ($leaked.Count -eq 0) 'no test-desktop app ever became foreground on the interactive desktop'
}

Complete-TestBody  # T1039/T1511: before the stamp, which is a child process reading this run's state

# --- stamp (T783, row added by T1015) --------------------------------------
# This is the acceptance for lib\ChromeGeometry.ps1 as well as for the strip:
# it is the widest consumer of that file (the derived metrics, DIP rounding,
# the published regions and the measured extents), so an edit to the helper
# that stopped modelling the app would fail here first. Only a clean run with
# nothing skipped stamps, and a -NegativeControl run never does.
if ($script:fail -eq 0 -and -not $script:skipped -and -not $NegativeControl) {
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $repo 'scripts\guard-due.ps1') `
        update -Guard tab-strip -Repo $repo 2>&1 | ForEach-Object { Write-Host "  $_" }
}

Write-Host ''
Write-TestVerdict -Pass $script:pass -Fail $script:fail -Skipped $script:skipped -Label 'TAB-STRIP'
