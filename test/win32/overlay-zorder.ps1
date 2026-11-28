# T142 acceptance: the layered overlays defend their z-order.
#
# Every win32 overlay (banner strip, dim overlay, themed scrollbar, resize
# overlay) is a WS_POPUP owned by the pane/window it decorates, so Windows
# keeps it above its OWNER for free - and says nothing about the windows in
# between. Two ways it ends up over other applications, both permanent
# because every reposition used to pass SWP_NOZORDER:
#   1. a stray WS_EX_TOPMOST (we never set it; a T131 verification probe did
#      and never put it back - the filed cause of this task);
#   2. simply being SHOWN while its window is not in front, since
#      SWP_SHOWWINDOW lifts a popup to the top of the non-topmost band.
# Either way the user sees "windows in the background have banners that
# overlap windows in the foreground".
#
# T224/T272: runs on the BACKGROUND test desktop (lib\TestDesktop.ps1), so it
# never steals the user's foreground.
#
# ACTIVATION, on the test desktop. The whole oracle used to be expressed
# against GetForegroundWindow, and a background desktop has NO foreground
# window - it returns 0 for every window. The stand-in is the ACTIVE window
# (GetGUIThreadInfo.hwndActive, `Get-TestActiveWindow`), and T224 MEASURED
# that it is faithful for this claim before a line was ported:
#
#   - Focus-TestWindow really does raise the window inside the non-topmost
#     band, exactly as a real activation does. With oz2 active the indices
#     read ov=2 A=4 B=1; activating oz1 instead reads A above B. Reproduced
#     across two runs.
#   - It really does deliver WM_ACTIVATE to the app: an injected stray
#     topmost heals on activation alone, with no layout event, and the only
#     caller of Window.healOverlayZOrders in the whole tree is the
#     WM_ACTIVATE handler (Window.zig). So section D is portable, not
#     approximated.
#   - Its BOOLEAN RETURN is not the activation oracle. Called without
#     -Child it returns False on a ghoztty window, because the app moves
#     keyboard focus to the GhozttyTerminal child, so GetFocus() is never the
#     top-level. Gating an abort on that return (which is what the old
#     GrabForeground gate became) would have aborted every run with no
#     verdict. This script gates on Get-TestActiveWindow instead.
#
# WHAT DOES NOT REPRODUCE HERE, named rather than quietly weakened:
#
#   - The SANDWICH is no longer the section-B repro. Measured: topmosting the
#     overlay also raises its OWNER to the top of the band, unopposed on a
#     desktop where no window holds the foreground, so nothing foreign lands
#     between the overlay and its owner - Sandwich reads "0:" in the healthy
#     AND the injected state. It stays as a healthy-state invariant (A/C);
#     the defect is caught by the two measures that DID discriminate: the
#     overlay's z-index against the ACTIVE window (healthy 2 > 1, injected
#     0 < 4) and WindowFromPoint over the banner band (healthy: oz2's
#     terminal; injected: GhozttyBannerOverlay). Both statements hold on the
#     interactive desktop too, so -Interactive scores the same assertions.
#   - The SWP_SHOWWINDOW LIFT - section A's original discovery - does not
#     reproduce off the input desktop. Measured: hiding the overlay and
#     re-showing it with SWP_SHOWWINDOW|SWP_NOZORDER (the product's own
#     flags) put it back at the SAME index, still below the active window,
#     where on the input desktop it went to the top of the band. So section A
#     is a healthy-state baseline here and nothing more; the stray-bit half
#     is what carries the repro.
#
# No pixels: WindowFromPoint respects z-order and sees layered popups, which
# is what "is the banner in front here?" needs, and there is no composited
# screen off the input desktop to sample anyway (CAPTURE LIMIT).
#
# Oracles (z-order is read as an index into the EnumWindows top-down
# enumeration, so "above" and "below" are measured, not inferred):
#   A. healthy: the banner overlay has no topmost bit, sits above its own
#      window, and sits BELOW the active window.
#   B. negative control: SetWindowPos(overlay, HWND_TOPMOST) reproduces the
#      filed report - the same overlay now indexes above the active window
#      and WindowFromPoint says the banner is what you see there.
#      (The app runs with GHOZTTY_TEST_NO_OCCLUSION=1 so that nothing but C
#      and D can heal it first - see the launch, T2300.)
#   C. a reposition heals it: bit gone, still above its own window, nothing
#      foreign sandwiched.
#   D. so does an activation change (WM_ACTIVATE), which is when the defect
#      is actually noticed - a window nobody resizes would stay broken.
#   E. a LEGITIMATE topmost owner (toggle_window_float_on_top, the quick
#      terminal) is preserved: Windows propagates the bit to owned popups,
#      and healing must not strip it or the banner would hide behind its own
#      window. This is the case that makes the fix owner-RELATIVE.
#   F. the same healing reaches the dim overlay and the scrollbar popup,
#      which share the helper.
#   G. (T180) so does the hovered-URL bubble, which T142 skipped as
#      "short-lived" - only its visibility is; the HWND outlives every hover.
#   H. (T180) the quick terminal, which topmosts ITSELF, keeps both its own
#      band and the propagated bit on its owned popup across a heal.
#   I. (T721) the find bar and the command palette - the two ACTIVATABLE
#      popups - are the end of the list, not the next entries on it: they
#      dismiss themselves the moment activation leaves them, with or without a
#      stray topmost bit, so neither T142 case can reach them and the heal
#      would be dead code. Measured, because "it probably cannot happen" is
#      what left them unchecked for a month.
#
# Only touches ghoztty processes running from this repo's zig-out.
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
$env:GHOZTTY_PIPE_SUFFIX = "-oztest$PID"

# T2747: this harness's subject is POPUP z-order, and its probe is the banner
# popup. On the composition present (GHOZTTY_COMP_PRESENT, the default once
# T2514 flips it) the banner is a visual inside the pane - no popup exists,
# so nothing of the banner's can float over another application and the
# setup reads "no banner overlay". The popup is still shipped (the fallback
# on a machine without GL/D3D interop), so pin it; comp-present.ps1 K2/K3
# assert the composition path shows no banner popup at all.
$env:GHOZTTY_COMP_PRESENT = '0'

. (Join-Path $PSScriptRoot 'lib\TestDesktop.ps1')
. (Join-Path $PSScriptRoot 'lib\TestScore.ps1')

$script:pass = 0
$script:fail = 0
$script:negReached = $false
$script:skipped = 0

# Write-Host, not the pipeline: a helper that asserts must never also return a
# value, or its return silently becomes an array (T217 batch 5).
function Assert([bool]$cond, [string]$label) {
    if ($cond) { $script:pass++; Write-Host "PASS  $label" }
    else { $script:fail++; Write-Host "FAIL  $label" -ForegroundColor Red }
}

# A section that could not be set up. Counted, not just printed (T721): a green
# run STAMPS the overlay-zorder guard, and a stamp written by a run that skipped
# half its sections records coverage nobody got. Every SKIP here goes through
# this, and the stamp at the bottom refuses when the count is not zero.
function Skip([string]$label) {
    $script:skipped++
    Write-Host $label
}

# The AGENT too (T248): +new-window --target= is idempotent against a
# PERSISTED session, and killing ghoztty.exe does not remove one, so from the
# second run onward a surviving agent would hand this run last run's windows.
function Stop-RepoInstances {
    # T351: one shared, path-exact kill (lib\CleanSlate.ps1) instead of a private
    # copy - the filter this replaced also matched a detached instance running from
    # zig-out-release (T53b), and every copy answered "does the agent go too" alone.
    [void](Stop-RepoGhoztty -Exe $exe -SettleMs 800)
}

function Get-Win($target) {
    $json = (& $exe +list --json 2>$null | Out-String).Trim()
    if (-not $json) { return $null }
    foreach ($w in ($json | ConvertFrom-Json).data.windows) {
        if ($w.target -eq $target) { return $w }
    }
    return $null
}
function Wait-Win($target) {
    for ($t = 0; $t -lt 25; $t++) {
        $w = Get-Win $target
        if ($w) { return $w }
        Start-Sleep -Milliseconds 200
    }
    return $null
}

function Test-Topmost([IntPtr]$h) {
    return ((Get-TestWindowStyle -Window $h -ExStyle) -band 0x8) -ne 0
}

# Activate a window and WAIT for the app's queue to agree. The return value of
# Focus-TestWindow is about the FOCUSED hwnd (which the app moves to the pane
# child), so activation is read back from GetGUIThreadInfo instead - see the
# ACTIVATION note above.
function Set-Active([IntPtr]$top, [IntPtr]$pane) {
    Focus-TestWindow -Window $top -Child $pane | Out-Null
    for ($t = 0; $t -lt 20; $t++) {
        if ((Get-TestActiveWindow -Window $top) -eq [int64]$top) { return $true }
        Start-Sleep -Milliseconds 100
    }
    return $false
}

# Press the bound toggle_window_float_on_top until the window's band actually
# agrees with $want, and say whether it got there (T607).
#
# One press is not a reliable request on this desktop. There is no foreground
# window here at all, and in that state `SetWindowPos(HWND_TOPMOST)` returns
# TRUE with `GetLastError()==0` and leaves WS_EX_TOPMOST clear - the T277
# measurement. `win32.setTopmost` answers that by reading the ex-style back and
# retrying, but all three of its attempts are one instant with no message pump
# between them, so a press issued right after an activation change can lose all
# three; a press a moment later lands. Measured under T607: with two windows and
# a banner up, the press straight after this script's B/C/D churn did not pin,
# and the very next press did.
#
# Repeating the press is safe because the action is not a stored flag: it reads
# the live ex-style and asks for the band the window is NOT in (App.zig), so a
# press that did nothing is re-requested rather than undone.
function Set-Float([IntPtr]$top, [IntPtr]$pane, [bool]$want, [int]$presses = 4) {
    for ($p = 0; $p -lt $presses; $p++) {
        if ((Test-Topmost $top) -eq $want) { return $true }
        Set-Active $top $pane | Out-Null
        Send-TestKeys -Window $top -Target $pane -Key F9 -Modifiers ctrl, shift | Out-Null
        for ($t = 0; $t -lt 12; $t++) {
            Start-Sleep -Milliseconds 200
            if ((Test-Topmost $top) -eq $want) { return $true }
        }
    }
    return ((Test-Topmost $top) -eq $want)
}

# Who is visibly on top at the middle of the banner card, as
# "<hwnd>:<rootHwnd>:<class>".
function Get-FrontAt($rect) {
    $x = [int](($rect.Left + $rect.Right) / 2)
    $y = [int](($rect.Top + $rect.Bottom) / 2)
    return Get-TestWindowAt -X $x -Y $y
}
function Test-FrontIsOverlay([string]$front, [int64]$overlay) {
    return (($front -split ':')[0] -eq $overlay.ToString())
}

Stop-RepoInstances
Start-TestForegroundWatch
$td = New-TestDesktop -Interactive:$Interactive

try {
    # Session persistence off so the run starts from a blank layout (T131).
    # (`=false`, not `=off`: the CLI bool parser takes true/false only.)
    # The float keybind is bound at launch: toggle_window_float_on_top has no
    # default binding, and section E needs the PRODUCT's own float, not an
    # injected one.
    #
    # T2300: the visibility poll is OFF for this app. With it on, section B's
    # injection heals itself before it can be read: topmosting the overlay
    # drags its covered owner up over the active window too, the poll (every
    # 250 ms, T1951) sees that window "revealed", and the reveal's layout pass
    # clears the stray bit through the very heal C exists to prove. Measured
    # 2026-11-25: WS_EX_TOPMOST set on the read straight after SetWindowPos,
    # gone 50 ms later, a scope=full heal logged in between. That made B red
    # and left C and D passing on a heal they never triggered. The env var is
    # read once at launch, so it covers every window this process opens.
    #
    # T2300: glass panes off, or F/dim has nothing to inject into. Glass panes
    # (the default since T2281) never dim, so with it on the split in F made
    # no dim wash and F/dim was a SKIP on every run - and a skipped section
    # keeps the guard from stamping even when everything else is green.
    $prevNoOcclusion = $env:GHOZTTY_TEST_NO_OCCLUSION
    $env:GHOZTTY_TEST_NO_OCCLUSION = '1'
    $app = Start-OnTestDesktop -Exe $exe -Arguments @(
        '--background=#101014',
        '--session-persistence=false',
        '--macos-pane-glass=false',
        '--keybind=ctrl+shift+f9=toggle_window_float_on_top',
        '--keybind=ctrl+shift+f10=toggle_quick_terminal')
    $env:GHOZTTY_TEST_NO_OCCLUSION = $prevNoOcclusion
    Start-Sleep -Seconds 3
    if ($app.Process -and $app.Process.HasExited) { Write-Host 'SETUP FAIL: GUI died at launch'; exit 1 }
    $appPid = $app.Pid
    if ((Wait-TestWindow -ProcessId $appPid -Class 'GhozttyWindow') -eq [IntPtr]::Zero) {
        Write-Host 'SETUP FAIL: no GhozttyWindow'; exit 1
    }
    Assert (-not (Test-TestDesktopLeak -ProcessId $appPid)) 'GUI is NOT enumerable on the interactive desktop'

    # -----------------------------------------------------------------------
    # Setup: two overlapping windows in one process. A carries a banner; B is
    # parked exactly on top of A so "B is active" also means "B covers A's
    # banner band", which is what makes the front-most control meaningful.
    # -----------------------------------------------------------------------
    & $exe +new-window --target=oz1 | Out-Null
    $winA = Wait-Win 'oz1'
    if (-not $winA) { Write-Host 'SETUP FAIL: oz1 not registered'; exit 1 }
    $A = [IntPtr]([int64]$winA.id)

    & $exe +new-window --target=oz2 | Out-Null
    $winB = Wait-Win 'oz2'
    if (-not $winB) { Write-Host 'SETUP FAIL: oz2 not registered'; exit 1 }
    $B = [IntPtr]([int64]$winB.id)

    Set-TestWindowPos -Window $A -X 120 -Y 120 -Width 900 -Height 600 | Out-Null
    Set-TestWindowPos -Window $B -X 120 -Y 120 -Width 900 -Height 600 | Out-Null
    Start-Sleep -Milliseconds 600

    $paneA = Get-TestChildWindow -Window $A -Class 'GhozttyTerminal'
    $paneB = Get-TestChildWindow -Window $B -Class 'GhozttyTerminal'
    if ($paneA -eq [IntPtr]::Zero -or $paneB -eq [IntPtr]::Zero) {
        Write-Host 'SETUP FAIL: no terminal child in oz1/oz2'; exit 1
    }

    & $exe +set-banner --target=oz1 '**T142** z-order probe' | Out-Null
    $ov = $null
    for ($t = 0; $t -lt 25 -and -not $ov; $t++) {
        $ov = @(Get-TestWindows -ProcessId $appPid -Class 'GhozttyBannerOverlay')[0]
        if (-not $ov) { Start-Sleep -Milliseconds 200 }
    }
    if (-not $ov) { Write-Host 'SETUP FAIL: no banner overlay for oz1'; exit 1 }
    $ovHwnd = [IntPtr]$ov.Hwnd

    Assert ((Get-TestWindowOwner -Window $ovHwnd) -eq [int64]$A) 'the banner overlay is OWNED by oz1 (the pin this whole task is about)'

    # Activate B - from here on, A is a BACKGROUND window.
    if (-not (Set-Active $B $paneB)) {
        Write-Host 'ABORT: could not activate oz2 - no z-order verdict possible'
        exit 1
    }
    Start-Sleep -Milliseconds 500

    # -----------------------------------------------------------------------
    # A. Healthy baseline.
    # -----------------------------------------------------------------------
    Assert (-not (Test-Topmost $ovHwnd)) 'A: banner overlay is not topmost to begin with'
    $zOv = Get-TestZIndex -Window $ovHwnd
    $zA = Get-TestZIndex -Window $A
    $zB = Get-TestZIndex -Window $B
    Assert ($zOv -ge 0 -and $zA -ge 0 -and $zB -ge 0) "A: all three windows are in the z-order (ov=$zOv A=$zA B=$zB)"
    Assert ($zOv -lt $zA) "A: overlay sits ABOVE its own window (ov=$zOv < A=$zA)"
    # The load-bearing new oracle (T224), so this is what -NegativeControl
    # inverts: if it cannot fail, the migration proved nothing.
    $belowActive = ($zOv -gt $zB)
    $script:negReached = $true
    if ($NegativeControl) { $belowActive = -not $belowActive }
    Assert $belowActive "A: overlay sits BELOW the active window (ov=$zOv > B=$zB)"
    $btw = Get-TestOverlaySandwich -Overlay $ovHwnd -Owner $A
    Assert ($btw -like '0:*') "A: nothing foreign is sandwiched between the overlay and its window ($btw)"

    # z-order control: the front-most window over A's banner band must be B,
    # not A's banner.
    $ovRect = Get-TestWindowRect -Window $ovHwnd
    $front = Get-FrontAt $ovRect
    $frontRootIsB = ((($front -split ':')[1]) -eq ([int64]$B).ToString())
    Assert (-not (Test-FrontIsOverlay $front ([int64]$ovHwnd))) "A: the banner is not the front-most window over its own band ($front)"
    if (-not $frontRootIsB) {
        Skip "SKIP front-most control: oz2 is not what covers the band ($front) - the front-most asserts are skipped"
    }

    # -----------------------------------------------------------------------
    # B. Reproduce the defect: a stray probe topmosts the overlay.
    # -----------------------------------------------------------------------
    Set-TestWindowTopmost -Window $ovHwnd -On $true | Out-Null
    Start-Sleep -Milliseconds 400
    Assert (Test-Topmost $ovHwnd) 'B: injection took (overlay now carries WS_EX_TOPMOST)'
    $zOv = Get-TestZIndex -Window $ovHwnd
    $zB = Get-TestZIndex -Window $B
    Assert ($zOv -lt $zB) "B: repro - the background window's banner now indexes ABOVE the active window (ov=$zOv < B=$zB)"
    if ($frontRootIsB) {
        $front = Get-FrontAt $ovRect
        Assert (Test-FrontIsOverlay $front ([int64]$ovHwnd)) "B: repro - the banner is now the front-most window over the active window ($front)"
    }

    # -----------------------------------------------------------------------
    # C. A reposition heals it. (Measured, not assumed: topmosting an owned
    # popup also raises its OWNER within the band, so B is no longer
    # guaranteed to be in front here - which is why the invariant is
    # expressed against A, and the "below the active window" statement is D's
    # job.)
    # -----------------------------------------------------------------------
    # Two lines, so the band height changes and a real layout pass runs.
    & $exe +set-banner --target=oz1 "**T142** z-order probe\nsecond line" | Out-Null
    $healed = $false
    for ($t = 0; $t -lt 25 -and -not $healed; $t++) {
        Start-Sleep -Milliseconds 200
        $healed = (-not (Test-Topmost $ovHwnd))
    }
    Assert $healed 'C: reposition cleared the stray WS_EX_TOPMOST'
    $zOv = Get-TestZIndex -Window $ovHwnd
    $zA = Get-TestZIndex -Window $A
    Assert ($zOv -lt $zA) "C: overlay still above its own window after healing (ov=$zOv < A=$zA)"
    $btw = Get-TestOverlaySandwich -Overlay $ovHwnd -Owner $A
    Assert ($btw -like '0:*') "C: the sandwiched window is gone - overlay seated back onto its own window ($btw)"

    # -----------------------------------------------------------------------
    # D. An activation change heals it too (no layout event at all) - this is
    # the moment the user notices, and a window nobody resizes needs it. The
    # heal is REACHABLE ONLY from the WM_ACTIVATE handler (verified: it is the
    # single caller of Window.healOverlayZOrders), so this assertion is also
    # the proof that the harness delivers a real activation.
    # -----------------------------------------------------------------------
    Set-TestWindowTopmost -Window $ovHwnd -On $true | Out-Null
    Start-Sleep -Milliseconds 300
    if (-not (Test-Topmost $ovHwnd)) {
        Skip 'SKIP D: injection did not stick (something repositioned in between)'
    } else {
        $okA = Set-Active $A $paneA
        Start-Sleep -Milliseconds 400
        $okB = Set-Active $B $paneB
        Start-Sleep -Milliseconds 600
        if (-not ($okA -and $okB)) {
            Skip 'SKIP D: activation switching failed - not a T142 verdict'
        } else {
            $healed2 = $false
            for ($t = 0; $t -lt 15 -and -not $healed2; $t++) {
                Start-Sleep -Milliseconds 200
                $healed2 = (-not (Test-Topmost $ovHwnd))
            }
            Assert $healed2 'D: window activation cleared the stray WS_EX_TOPMOST'
            $zOv = Get-TestZIndex -Window $ovHwnd
            $zB = Get-TestZIndex -Window $B
            Assert ($zOv -gt $zB) "D: overlay below the active window after activation heal (ov=$zOv > B=$zB)"
            $ovD = @(Get-TestWindows -ProcessId $appPid -Class 'GhozttyBannerOverlay')[0]
            if ($ovD -and $frontRootIsB) {
                $front = Get-FrontAt (Get-TestWindowRect -Window ([IntPtr]$ovD.Hwnd))
                Assert (-not (Test-FrontIsOverlay $front ([int64]$ovHwnd))) "D: the banner no longer shows over the active window ($front)"
            }
        }
    }

    # -----------------------------------------------------------------------
    # E. A LEGITIMATE topmost owner is preserved. toggle_window_float_on_top
    # and the quick terminal both topmost the WINDOW; Windows propagates the
    # bit to owned popups, so a heal that just cleared the bit would drop the
    # banner below its own floating window. The heal is owner-relative for
    # this reason.
    #
    # The float is taken through the PRODUCT'S OWN action (the bound
    # toggle_window_float_on_top, run from inside the pane), not by injecting
    # HWND_TOPMOST from the harness the way B does: it is the mechanism
    # section E actually claims to protect.
    #
    # ASSERTED AGAIN AS OF T607. This block was skipped for a month on the
    # reading that a second ghoztty window put the first into a state where
    # nothing could pin it, and that read was wrong: measured under T607, the
    # product's float DOES pin the first window with two windows up and a
    # banner on it. What actually fails is the SINGLE press after an
    # activation change - see Set-Float above for the mechanism and the
    # measurement. So the setup presses until the band changes, and the skip
    # below is now the honest "this environment would not let the state exist"
    # rather than a pointer at a product bug that is not there.
    # -----------------------------------------------------------------------
    if (-not (Set-Active $A $paneA)) {
        Skip 'SKIP E: could not activate oz1 to send it the float keybind'
    } else {
        $floated = Set-Float $A $paneA $true
        if (-not $floated) {
            Skip 'SKIP E: toggle_window_float_on_top never pinned the window across repeated presses - with no foreground window a band change can be refused outright (T277/T607), so the "legitimate topmost owner" case cannot be set up here'
        }
        if ($floated) {
            $propagated = Test-Topmost $ovHwnd
            Assert $propagated 'E: the float propagates to the owned overlay (positive control)'
            if ($propagated) {
                & $exe +set-banner --target=oz1 '**T142** floating owner' | Out-Null
                Start-Sleep -Milliseconds 1200
                Assert (Test-Topmost $ovHwnd) 'E: reposition PRESERVED the propagated topmost bit (float-on-top not broken)'
                $zOv = Get-TestZIndex -Window $ovHwnd
                $zA = Get-TestZIndex -Window $A
                Assert ($zOv -lt $zA) "E: floating window's overlay still above it (ov=$zOv < A=$zA)"
            }
            Assert (Set-Float $A $paneA $false) 'E: the toggle un-floats the window again'
            & $exe +set-banner --target=oz1 '**T142** grounded owner' | Out-Null
            $grounded = $false
            for ($t = 0; $t -lt 25 -and -not $grounded; $t++) {
                Start-Sleep -Milliseconds 200
                $grounded = (-not (Test-Topmost $ovHwnd))
            }
            Assert $grounded 'E: un-floating the owner leaves the overlay non-topmost again'
        }
    }

    # -----------------------------------------------------------------------
    # F. The dim overlay and the scrollbar popup share the helper.
    # -----------------------------------------------------------------------
    & $exe +split --target=oz1 --direction=down | Out-Null
    Start-Sleep -Milliseconds 1200
    $dim = @(Get-TestWindows -ProcessId $appPid -Class 'GhozttyDimOverlay')
    if ($dim.Count -lt 1) {
        Skip 'SKIP F/dim: no visible dim overlay (unfocused-split-opacity?)'
    } else {
        $dimHwnd = [IntPtr]$dim[0].Hwnd
        Set-TestWindowTopmost -Window $dimHwnd -On $true | Out-Null
        Start-Sleep -Milliseconds 200
        Assert (Test-Topmost $dimHwnd) 'F/dim: injection took'
        # A window resize re-shows every dim overlay through the layout path.
        Set-TestWindowPos -Window $A -X 120 -Y 120 -Width 880 -Height 580 | Out-Null
        $dimHealed = $false
        for ($t = 0; $t -lt 25 -and -not $dimHealed; $t++) {
            Start-Sleep -Milliseconds 200
            $dimHealed = (-not (Test-Topmost $dimHwnd))
        }
        Assert $dimHealed 'F/dim: reposition cleared the stray WS_EX_TOPMOST'
    }

    $sb = @(Get-TestWindows -ProcessId $appPid -Class 'GhozttyScrollbar' -AllowHidden)
    if ($sb.Count -lt 1) {
        Skip 'SKIP F/scrollbar: no scrollbar popup found'
    } else {
        $sbHwnd = [IntPtr]$sb[0].Hwnd
        Set-TestWindowTopmost -Window $sbHwnd -On $true | Out-Null
        Start-Sleep -Milliseconds 200
        Assert (Test-Topmost $sbHwnd) 'F/scrollbar: injection took'
        Set-TestWindowPos -Window $A -X 120 -Y 120 -Width 860 -Height 560 | Out-Null
        $sbHealed = $false
        for ($t = 0; $t -lt 25 -and -not $sbHealed; $t++) {
            Start-Sleep -Milliseconds 200
            $sbHealed = (-not (Test-Topmost $sbHwnd))
        }
        Assert $sbHealed 'F/scrollbar: reposition cleared the stray WS_EX_TOPMOST'
    }

    # -----------------------------------------------------------------------
    # G (T180). The hovered-URL bubble is on the list too.
    #
    # T142 skipped it as a "short-lived popup". Only its VISIBILITY is short:
    # the HWND is created on the first link hover and lives until the surface
    # is destroyed (Surface.deinit), so a stray topmost on it survives every
    # later hover - the same permanent defect sections B/C are about, on a
    # popup that appears over whatever the user is reading.
    #
    # Driving it needs a CTRL-HELD hover: both link paths in core
    # (`linkAtPos`) gate on ctrlOrSuper, and the win32 side reads the modifier
    # with GetKeyState - which is why this is posted through Send-TestMouse
    # (AttachThreadInput + SetKeyboardState), MEASURED to work here before the
    # section was written. The bubble is a STATIC popup owned by the window and
    # is identified by its TEXT being the URL, which is what tells it apart
    # from the resize overlay (also a STATIC popup, owned by the same window).
    # -----------------------------------------------------------------------
    # Its OWN window: section F split oz1, so "the focused pane of oz1" is no
    # longer $paneA and a send-keys against the window would print the URL
    # into the wrong pane.
    & $exe +new-window --target=oz3 | Out-Null
    $winC = Wait-Win 'oz3'
    $C = if ($winC) { [IntPtr]([int64]$winC.id) } else { [IntPtr]::Zero }
    $paneC = if ($C -ne [IntPtr]::Zero) { Get-TestChildWindow -Window $C -Class 'GhozttyTerminal' } else { [IntPtr]::Zero }
    if ($paneC -eq [IntPtr]::Zero) {
        Skip 'SKIP G: could not open oz3 for the hovered-URL bubble'
    } else {
    Set-TestWindowPos -Window $C -X 140 -Y 140 -Width 900 -Height 600 | Out-Null
    Start-Sleep -Milliseconds 600
    & $exe +send-keys --target=oz3 'echo https://example.com/t180-bubble' Enter | Out-Null
    Start-Sleep -Seconds 2
    $paneRect = Get-TestWindowRect -Window $paneC
    function Get-UrlBubble {
        foreach ($w in @(Get-TestWindows -ProcessId $appPid -Class 'Static' -AllowHidden)) {
            if ((Get-TestWindowText -Window ([IntPtr]$w.Hwnd)) -like 'http*') { return $w }
        }
        return $null
    }
    # Scan the pane for the printed URL: the cell the link sits in is not
    # something the harness can compute (font metrics, prompt length), so the
    # hover walks a coarse grid until the bubble appears.
    $hitX = 0; $hitY = 0
    $bubble = $null
    :hover for ($y = $paneRect.Top + 8; $y -lt $paneRect.Top + 300 -and -not $bubble; $y += 14) {
        for ($x = $paneRect.Left + 8; $x -lt $paneRect.Left + 420; $x += 24) {
            Send-TestMouse -Window $C -Target $paneC -X $x -Y $y -Action move -Modifiers ctrl | Out-Null
            # Not `$b`: PowerShell variables are case-INSENSITIVE, so that name
            # is the section-setup window `$B`, and writing it here silently
            # replaced a window handle with a bubble record for every later
            # section (T721 lost two arms to exactly that).
            $found = Get-UrlBubble
            if ($found) { $bubble = $found; $hitX = $x; $hitY = $y; break hover }
        }
    }
    if (-not $bubble) {
        Skip 'SKIP G: the ctrl-hover never raised the hovered-URL bubble - no T180 verdict'
    } else {
        $bubbleHwnd = [IntPtr]$bubble.Hwnd
        Assert ((Get-TestWindowOwner -Window $bubbleHwnd) -eq [int64]$C) 'G: the hovered-URL bubble is OWNED by oz3'
        Assert (-not (Test-Topmost $bubbleHwnd)) 'G: the bubble is not topmost to begin with'

        Set-TestWindowTopmost -Window $bubbleHwnd -On $true | Out-Null
        Start-Sleep -Milliseconds 300
        if (-not (Test-Topmost $bubbleHwnd)) {
            Skip 'SKIP G: injection did not stick on the bubble'
        } else {
            Assert $true 'G: injection took (bubble now carries WS_EX_TOPMOST)'
            # Off the link and back on: the core dedupes a hover that stays in
            # the same CELL, so leaving and returning is what guarantees a
            # fresh setMouseOverLink - the reposition this task adds the heal
            # to. (Moving off also clears the bubble, which is the hide path.)
            Send-TestMouse -Window $C -Target $paneC -X ($paneRect.Right - 24) -Y $hitY -Action move -Modifiers ctrl | Out-Null
            Start-Sleep -Milliseconds 300
            Send-TestMouse -Window $C -Target $paneC -X $hitX -Y $hitY -Action move -Modifiers ctrl | Out-Null
            $bubbleHealed = $false
            for ($t = 0; $t -lt 25 -and -not $bubbleHealed; $t++) {
                Start-Sleep -Milliseconds 200
                $bubbleHealed = (-not (Test-Topmost $bubbleHwnd))
            }
            Assert $bubbleHealed 'G: re-hovering the link cleared the stray WS_EX_TOPMOST on the bubble'
            $zBub = Get-TestZIndex -Window $bubbleHwnd
            $zC = Get-TestZIndex -Window $C
            Assert ($zBub -ge 0 -and $zBub -lt $zC) "G: the bubble is still above its own window after healing (bubble=$zBub < oz3=$zC)"
        }
    }
    }

    # -----------------------------------------------------------------------
    # H (T180). The quick terminal is the case the owner-RELATIVE rule exists
    # to protect, and section E cannot reach it when float-on-top is unwell.
    # The quick terminal topmosts ITSELF (QuickTerminal.animateIn ->
    # w32.setTopmost), Windows propagates the bit to its owned popups, and the
    # heal must leave BOTH alone: demoting an owned popup drags its owner out
    # of the topmost band with it, so a heal that "fixed" the propagated bit
    # would silently un-float the quick terminal.
    #
    # The scrollbar is the popup used here because every surface creates one -
    # no banner has to be set on a window +list may not name.
    # -----------------------------------------------------------------------
    $before = @(Get-TestWindows -ProcessId $appPid -Class 'GhozttyWindow' -AllowHidden | ForEach-Object { $_.Hwnd })
    if (-not (Set-Active $A $paneA)) {
        Skip 'SKIP H: could not activate oz1 to send it the quick-terminal keybind'
    } else {
        Send-TestKeys -Window $A -Target $paneA -Key F10 -Modifiers ctrl, shift | Out-Null
        $qt = [IntPtr]::Zero
        for ($t = 0; $t -lt 30 -and $qt -eq [IntPtr]::Zero; $t++) {
            Start-Sleep -Milliseconds 200
            foreach ($w in @(Get-TestWindows -ProcessId $appPid -Class 'GhozttyWindow' -AllowHidden)) {
                if ($before -notcontains $w.Hwnd) { $qt = [IntPtr]$w.Hwnd; break }
            }
        }
        if ($qt -eq [IntPtr]::Zero) {
            Skip 'SKIP H: the quick terminal never appeared'
        } elseif (-not (Test-Topmost $qt)) {
            Skip 'SKIP H: the quick terminal came up NON-topmost, so the "legitimate topmost owner" case cannot be set up here'
        } else {
            Assert $true 'H: the quick terminal is topmost (positive control)'
            $qtSb = $null
            for ($t = 0; $t -lt 25 -and -not $qtSb; $t++) {
                foreach ($w in @(Get-TestWindows -ProcessId $appPid -Class 'GhozttyScrollbar' -AllowHidden)) {
                    if ((Get-TestWindowOwner -Window ([IntPtr]$w.Hwnd)) -eq [int64]$qt) { $qtSb = $w; break }
                }
                if (-not $qtSb) { Start-Sleep -Milliseconds 200 }
            }
            if (-not $qtSb) {
                Skip 'SKIP H: the quick terminal has no owned scrollbar popup to heal'
            } else {
                $qtSbHwnd = [IntPtr]$qtSb.Hwnd
                $propagated = Test-Topmost $qtSbHwnd
                Assert $propagated 'H: the quick terminal float propagates to its owned popup (positive control)'
                if ($propagated) {
                    # A resize runs the layout path, which repositions the
                    # scrollbar - and therefore heals it.
                    $qtRect = Get-TestWindowRect -Window $qt
                    Set-TestWindowPos -Window $qt -X $qtRect.Left -Y $qtRect.Top `
                        -Width ($qtRect.Right - $qtRect.Left - 40) -Height ($qtRect.Bottom - $qtRect.Top) | Out-Null
                    Start-Sleep -Milliseconds 1200
                    Assert (Test-Topmost $qtSbHwnd) 'H: the heal PRESERVED the propagated topmost bit on the quick terminal popup'
                    Assert (Test-Topmost $qt) 'H: the quick terminal itself was never dragged out of the topmost band'
                }
            }
            Send-TestKeys -Window $A -Target $paneA -Key F10 -Modifiers ctrl, shift | Out-Null
            Start-Sleep -Milliseconds 800
        }
    }

    # -----------------------------------------------------------------------
    # I (T721). The two ACTIVATABLE popups - the find bar and the command
    # palette - and why they close the list rather than being the next two
    # entries on it.
    #
    # T180 enumerated every WS_POPUP under src/apprt/win32 and left these two
    # alone because they differ in KIND, not because anyone had checked them.
    # They are not overlays: they carry no WS_EX_NOACTIVATE, ShowWindow(SW_SHOW)
    # ACTIVATES them, and they put keyboard focus into their own EDIT child.
    # The claim measured here is that this makes both T142 cases unreachable on
    # them, so the heal would be dead code:
    #
    #   both popups DISMISS THEMSELVES the instant they stop being the active
    #   window - the palette on WM_ACTIVATE/WA_INACTIVE, the find bar on
    #   EN_KILLFOCUS of its edit (App.zig) - so neither can ever be a
    #   BACKGROUND window's popup, which is the whole shape of the report T142
    #   came from ("windows in the background have banners that overlap windows
    #   in the foreground").
    #
    # I2 is the teeth: the popup is asserted VISIBLE first (positive control),
    # activation is then moved to another window of the same app, and it is
    # asserted GONE. The day that dismiss regresses this pair goes red - and
    # that is exactly the day these two would start needing the heal.
    #
    # I3 asks the harder half with section B's stray WS_EX_TOPMOST injected on
    # an OPEN popup. A healed overlay clears the bit; these never do, and do not
    # have to, because the dismiss fires regardless - so the bit only ever sits
    # on a window nobody can see. The probe un-pins its own injection, since the
    # product is not going to, and a pin left for the harness restore is scored
    # as a leak.
    # -----------------------------------------------------------------------
    # Each popup has a window class of its own (T1375), so the kind IS the
    # class. This used to enumerate top-level GhozttyTerminal windows and tell
    # the two apart by the find bar's match-count STATIC, which was the only
    # handle available while both rode the terminal's class.
    function Get-SurfacePopup([int]$ownerPid, [IntPtr]$owner, [string]$kind) {
        $cls = if ($kind -eq 'search') { 'GhozttySearchBar' } else { 'GhozttyCommandPalette' }
        foreach ($w in @(Get-TestWindows -ProcessId $ownerPid -Class $cls -AllowHidden)) {
            $h = [IntPtr]$w.Hwnd
            if ((Get-TestWindowOwner -Window $h) -ne [int64]$owner) { continue }
            return $h
        }
        return [IntPtr]::Zero
    }
    function Open-SurfacePopup([IntPtr]$top, [IntPtr]$pane, [string]$key, [string]$kind) {
        foreach ($try in 1..3) {
            if (-not (Set-Active $top $pane)) { continue }
            Send-TestKeys -Window $top -Target $pane -Modifiers ctrl, shift -Key $key | Out-Null
            for ($t = 0; $t -lt 25; $t++) {
                Start-Sleep -Milliseconds 200
                $h = Get-SurfacePopup $appPid $top $kind
                if ($h -ne [IntPtr]::Zero -and (Test-TestWindowVisible -Window $h)) { return $h }
            }
        }
        return [IntPtr]::Zero
    }

    & $exe +new-window --target=oz4 | Out-Null
    $winD = Wait-Win 'oz4'
    $D = if ($winD) { [IntPtr]([int64]$winD.id) } else { [IntPtr]::Zero }
    $paneD = if ($D -ne [IntPtr]::Zero) { Get-TestChildWindow -Window $D -Class 'GhozttyTerminal' } else { [IntPtr]::Zero }
    # The window activation is moved TO, re-derived from +list rather than
    # reusing the setup's $B: the sections in between split and re-focus panes,
    # and a stale pane handle here would activate nothing.
    $winOther = Get-Win 'oz2'
    $other = if ($winOther) { [IntPtr]([int64]$winOther.id) } else { [IntPtr]::Zero }
    $paneOther = if ($other -ne [IntPtr]::Zero) { Get-TestChildWindow -Window $other -Class 'GhozttyTerminal' } else { [IntPtr]::Zero }
    if ($paneD -eq [IntPtr]::Zero -or $paneOther -eq [IntPtr]::Zero) {
        Skip 'SKIP I: could not set up oz4 + a second window for the activatable-popup verdict'
    } else {
        Set-TestWindowPos -Window $D -X 180 -Y 180 -Width 900 -Height 600 | Out-Null
        Start-Sleep -Milliseconds 600
        foreach ($p in @(
                @{ Name = 'find bar'; Key = 'F'; Kind = 'search' },
                @{ Name = 'command palette'; Key = 'P'; Kind = 'palette' }
            )) {
            # A throw in here is a FAIL, never a quiet skip. $ErrorActionPreference
            # is Continue for this whole script, so an unguarded binding error
            # inside the loop body prints to stderr, abandons every remaining arm
            # and still reports ALL PASS - which is what the first run of this
            # section did: it scored the find bar and never reached the palette.
            try {
                $popup = Open-SurfacePopup $D $paneD $p.Key $p.Kind
                if ($popup -eq [IntPtr]::Zero) {
                    Skip "SKIP I: the $($p.Name) never opened - no T721 verdict for it"
                } else {
                    # I1: the healthy baseline, the same three facts sections A
                    # and G assert about a real overlay.
                    Assert ((Get-TestWindowOwner -Window $popup) -eq [int64]$D) "I1: the $($p.Name) is OWNED by oz4"
                    Assert (-not (Test-Topmost $popup)) "I1: the $($p.Name) is not topmost when it opens"
                    $zPop = Get-TestZIndex -Window $popup
                    $zOwn = Get-TestZIndex -Window $D
                    Assert ($zPop -ge 0 -and $zPop -lt $zOwn) "I1: the $($p.Name) sits above its own window (popup=$zPop < oz4=$zOwn)"

                    # I2: visible while active, gone the moment another window
                    # takes activation. This is the property that makes the
                    # heal moot, and the pair is the teeth - the positive
                    # control first, so "gone" cannot pass by never appearing.
                    Assert (Test-TestWindowVisible -Window $popup) "I2: the $($p.Name) is visible while its window is active (positive control)"
                    Set-Active $other $paneOther | Out-Null
                    $gone = $false
                    for ($t = 0; $t -lt 25 -and -not $gone; $t++) {
                        Start-Sleep -Milliseconds 200
                        $gone = -not (Test-TestWindowVisible -Window $popup)
                    }
                    Assert $gone "I2: the $($p.Name) dismissed itself when activation moved to another window - it can never be a background window's popup, which is why it needs no heal"

                    # I3: the same question with section B's stray topmost bit
                    # on the popup.
                    #
                    # Injected while it is HIDDEN, which is where I2 just left
                    # it, and not while it is open: MEASURED here, four attempts
                    # apiece, SetWindowPos(HWND_TOPMOST) will not change the
                    # band of either popup while it is the ACTIVE window on this
                    # desktop - it reports success and the ex-style stays clear,
                    # the T277 shape. Hidden it takes first time. That is the
                    # truer version of the case anyway: the HWND outlives every
                    # open/close, so a bit set once persists into the next
                    # opening, which is exactly what made the hovered-URL bubble
                    # (section G) worth healing.
                    for ($i = 0; $i -lt 4 -and -not (Test-Topmost $popup); $i++) {
                        Set-TestWindowTopmost -Window $popup -On $true | Out-Null
                        Start-Sleep -Milliseconds 300
                    }
                    if (-not (Test-Topmost $popup)) {
                        Skip "SKIP I3: injection did not stick on the hidden $($p.Name)"
                    } else {
                        Assert $true "I3: injection took (the $($p.Name) now carries WS_EX_TOPMOST)"
                        $strayPopup = Open-SurfacePopup $D $paneD $p.Key $p.Kind
                        if ($strayPopup -ne $popup) {
                            Skip "SKIP I3: the $($p.Name) would not reopen carrying the injected bit"
                        } else {
                            Assert (Test-Topmost $popup) "I3: the $($p.Name) reopened still carrying the stray bit - nothing on the open path heals it (positive control)"
                            Set-Active $other $paneOther | Out-Null
                            $goneStray = $false
                            for ($t = 0; $t -lt 25 -and -not $goneStray; $t++) {
                                Start-Sleep -Milliseconds 200
                                $goneStray = -not (Test-TestWindowVisible -Window $popup)
                            }
                            Assert $goneStray "I3: a stray WS_EX_TOPMOST does not keep the $($p.Name) on screen - it dismissed anyway, so the bit only ever sits on a window nobody can see"
                        }
                    }
                    # The product does not heal these, by the verdict this
                    # section measures, so the probe puts its own pin back - a
                    # pin left to the harness restore is scored as a leak.
                    Set-TestWindowTopmost -Window $popup -On $false | Out-Null
                }
            } catch {
                Assert $false "I: the $($p.Name) arms threw instead of scoring: $_"
            }
        }
    }

    Assert (-not ($app.Process -and $app.Process.HasExited)) 'no crash'
    Assert (-not (Test-TestDesktopLeak -ProcessId $appPid)) 'GUI never became visible on the interactive desktop'
} catch {
    # T1511: the foreground-leak and stray-pin checks below are part of this run
    # too, so this try cannot END in `Complete-TestBody`. It SCORES its own throw.
    Assert $false "the run threw and did not finish its sections: $($_.Exception.Message)"
} finally {
    Remove-TestDesktop
    Stop-RepoInstances
}

# The user's actual complaint, asserted rather than assumed. Runs AFTER the
# cleanup, so it reads the surviving all-pids list - the live one is emptied by
# Remove-TestDesktop and would score against nothing (T217 batch 3).
$fgSeen = @(Stop-TestForegroundWatch)
$leaked = @(Get-TestLaunchedPids | Where-Object { $fgSeen -contains $_ })
Assert ($leaked.Count -eq 0) "no test-desktop app ever became foreground on the interactive desktop (saw $($leaked -join ','))"

# T179: this script is the repo's only WS_EX_TOPMOST injector, and a probe that
# pins a window and never puts it back is what manufactured T142's phantom bug.
# Every injection above is expected to be healed by the PRODUCT (sections C, D
# and F assert exactly that), so the restore in Remove-TestDesktop should have
# found nothing left to do. Anything it did have to un-pin is a window this run
# would have leaked. Read after the cleanup - the restore happens IN it.
$strayPins = @(Get-TestTopmostRestored)
Assert ($strayPins.Count -eq 0) "no probe left a window topmost (harness had to un-pin: $($strayPins -join ','))"

# A -NegativeControl run that never reached the inverted assertion proves
# nothing, and would otherwise report a clean pass.
if ($NegativeControl -and -not $script:negReached) {
    Assert $false 'NEGATIVE CONTROL never reached its inverted assertion'
}

Complete-TestBody  # T1039/T1511: before the stamp, which is a child process reading this run's state

# A clean green run stamps the covered files (T783/T721), so guard-due can
# answer "has this harness been run against the code as it now stands?" for
# `overlay_zorder.zig` - the module that decides what a stray topmost is, what
# counts as seated, and (T721) which popups are in the set at all - and
# `chrome_fanout.zig`, whose `healScope` decides how much of the heal a resize's
# reposition runs (T1415; the resize sections below are what drive it). Nothing tied
# the policy to its only on-box demonstration before, which is how the two
# activatable popups sat unchecked for a month.
#
# Red leaves the stamp alone, and so does a run that SKIPPED a section: half the
# oracles here need a setup that can fail on a background desktop (an injection
# that will not stick, a quick terminal that will not pin), and a stamp written
# over a run that never reached section G records coverage nobody got.
Write-Host ''
if ($script:fail -eq 0 -and $script:skipped -eq 0 -and -not $NegativeControl) {
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $repo 'scripts\guard-due.ps1') `
        update -Guard overlay-zorder -Repo $repo 2>&1 | ForEach-Object { "  $_" }
} elseif ($script:fail -eq 0 -and $script:skipped -gt 0) {
    Write-Host "  guard NOT stamped: $script:skipped section(s) skipped, so this run did not cover everything the guard claims"
}

Write-TestVerdict -Pass $script:pass -Fail $script:fail -Skipped $script:skipped -Label 'OVERLAY-ZORDER'
