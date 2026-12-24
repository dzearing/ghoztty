# T4579 acceptance: a pane the user minimized into a blade stays a blade until
# the user brings THAT pane out (Mac 9bc4487641, BladesStayPutTests).
#
# THE CLAIM. The user's report on the Mac: "I minimize a few panes into
# blades. Then when I click the farthest pane to expand, the blades inwards of
# it also expand." A row's shown run is no longer one contiguous span: a click
# on the farthest of three blades brings out only it, and the two between stay
# blades in the MIDDLE of the row, between the panes on show, in tree order.
# T4575-T4577 ported the pin, the layout and the gestures to win32; this is the
# outside-in proof with real clicks.
#
# ORACLE. The app's own model and the screen-reader tree, not pixels:
# `+list --json` reports each leaf's `minimized` (tucked) and `focused`; each
# blade's rectangle comes from the window's UI Automation provider (T2122,
# 'Tucked pane: <banner title>'), which is the band a click on it hits.
#
# Layout: A | B | C | D in a 1600x600 DIP window (each pane banner-titled
# bsp-A ... so its blade is named), the caret in D. Header double-clicks on
# A, then B, then C (each the run's leading end by then) fold three blades at
# the leading edge.
#   S) precondition: A, B, C minimized, D on show
#   1) a real click on A's blade: only A comes out - B and C stay minimized,
#      A takes the caret, and the B and C blades sit between A's card and D's
#   2) the window shrunk to 520 DIP: A (the caret) stays on show; grown back
#      to 1600: B and C again, and only them
#   3) the caret moved between the panes on show - a click in D, a click in
#      A, `+split --name=<d> --focus` - B and C stay blades through each
#   4) the window loses activation to a second window and gets it back: B and
#      C still blades (the activation is MEASURED on the GUI thread)
#   5) a click on C's blade (the middle one nearer D): C comes out alone and
#      takes the caret, B stays
#   6) a click on B's blade brings all four out; a double-click on C's header
#      (mid-row) makes C a blade between B and D; a click on it brings it back
#
# Both pane styles: the run loops over flat and elevated unless -PaneStyle
# names one.
#
# -NegativeControl inverts claim 1 to "B and C came out with A" and MUST fail.
#
# Hermetic: per-run LOCALAPPDATA, per-run agent binary override, a private IPC
# pipe suffix, and it only ever kills ghoztty processes launched from this
# repo's zig-out. Runs on the BACKGROUND test desktop.
#
#   powershell -NoProfile -File test\win32\blades-stay-put.ps1
param(
    [string]$ExePath,
    [string]$AgentExe,
    [ValidateSet('', 'flat', 'elevated')][string]$PaneStyle = '',
    [switch]$NegativeControl,
    [switch]$Interactive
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
$root = Join-Path $env:TEMP "ghoztty-blades-stay-put-$PID"

. (Join-Path $PSScriptRoot 'lib\TestDesktop.ps1')
. (Join-Path $PSScriptRoot 'lib\BuildMode.ps1')
. (Join-Path $PSScriptRoot 'lib\TestScore.ps1')
. (Join-Path $PSScriptRoot 'lib\ChromeGeometry.ps1')
. (Join-Path $PSScriptRoot 'lib\UiaProbe.ps1')

function Assert([bool]$cond, [string]$label) {
    if ($cond) { $script:pass++; Write-Host "PASS  $label" }
    else { $script:fail++; Write-Host "FAIL  $label" -ForegroundColor Red }
}
function Say($m) { Write-Host $m }

function Stop-RepoInstances { [void](Stop-RepoGhoztty -Exe $exe -SettleMs 700) }

function Px([double]$Dip) { Get-TestChromeDip -Dip $Dip -Scale $script:scale }

# A JSON field, or $null when the object does not carry it (strict mode).
function Get-Prop($o, [string]$n) {
    if ($null -eq $o) { return $null }
    $p = $o.PSObject.Properties[$n]
    if ($null -eq $p) { return $null }
    return $p.Value
}

# Every terminal leaf of the window the test drives, in tree order: Name,
# Focused, Minimized. Unary comma: a one-element array would otherwise unroll.
function Get-ListLeaves {
    $raw = (& $exe +list --json 2>$null) -join "`n"
    $out = New-Object System.Collections.ArrayList
    try { $doc = $raw | ConvertFrom-Json } catch { return , @() }
    $walk = $null
    $walk = {
        param($node)
        if ($null -eq $node) { return }
        if ((Get-Prop $node 'type') -eq 'leaf') {
            $t = Get-Prop $node 'terminal'
            [void]$out.Add([pscustomobject]@{
                    Name = [string](Get-Prop $t 'name'); Id = [string](Get-Prop $t 'id')
                    Focused = ((Get-Prop $t 'focused') -eq $true)
                    Minimized = ((Get-Prop $t 'minimized') -eq $true)
                })
            return
        }
        & $walk (Get-Prop $node 'left')
        & $walk (Get-Prop $node 'right')
    }
    # The window with the most panes: the one the test drives (claim 4's
    # second window holds one, and is listed FIRST while it is the active one).
    $best = @()
    foreach ($w in @((Get-Prop (Get-Prop $doc 'data') 'windows') | ForEach-Object { $_ })) {
        $out.Clear()
        foreach ($tab in @((Get-Prop $w 'tabs') | ForEach-Object { $_ })) {
            if ((Get-Prop $tab 'selected') -eq $true) { & $walk (Get-Prop $tab 'splits') }
        }
        if ($out.Count -gt $best.Count) { $best = $out.ToArray() }
    }
    return , $best
}
# The letters (A..D) of the minimized leaves, in tree order.
function Get-MinLetters {
    $l = Get-ListLeaves
    return (@($l | Where-Object Minimized | ForEach-Object { $script:letterOf[$_.Name] }) -join ',')
}
function Get-FocusedLetter {
    $l = Get-ListLeaves
    $f = @($l | Where-Object Focused)
    if ($f.Count -eq 0) { return '' }
    return [string]$script:letterOf[$f[0].Name]
}
function Wait-Min([string]$want, [double]$Seconds = 5) {
    $deadline = (Get-Date).AddSeconds($Seconds)
    do {
        $m = Get-MinLetters
        if ($m -eq $want) { return $m }
        Start-Sleep -Milliseconds 200
    } while ((Get-Date) -lt $deadline)
    return (Get-MinLetters)
}
function Wait-Focus([string]$want, [double]$Seconds = 4) {
    $deadline = (Get-Date).AddSeconds($Seconds)
    do {
        $f = Get-FocusedLetter
        if ($f -eq $want) { return $f }
        Start-Sleep -Milliseconds 200
    } while ((Get-Date) -lt $deadline)
    return (Get-FocusedLetter)
}
# Sample the minimized set for a while: a blade that comes out for a moment
# and folds again is still the defect. Returns the shapes seen that were not
# $want ('' when there were none).
function Watch-Min([string]$want, [double]$Seconds = 1.5) {
    $seen = @()
    $deadline = (Get-Date).AddSeconds($Seconds)
    do {
        $m = Get-MinLetters
        if ($m -ne $want) { $seen += "[$m]" }
        Start-Sleep -Milliseconds 250
    } while ((Get-Date) -lt $deadline)
    return (@($seen | Select-Object -Unique) -join ' ')
}

# The pane windows of the top window by letter.
function Get-PaneWindows([IntPtr]$top) {
    $wins = @(Get-TestChildWindows -Window $top -Class 'GhozttyTerminal')
    $map = @{}
    foreach ($w in $wins) {
        $l = $script:letterOfHwnd[[int64]$w.Hwnd]
        if ($l) { $map[$l] = $w }
    }
    return $map
}

# Each blade the screen-reader tree lists, by letter: X, Y, W, H (screen px)
# and its close button's rectangle, if it has one.
function Get-Blades([IntPtr]$top) {
    $dump = Get-UiaDump -Window $top -Desktop $script:td -DescendInto 'TuckedPaneStrip'
    $map = @{}
    if ($dump.Error) { Say "      (UIA: $($dump.Error))"; return $map }
    foreach ($c in @($dump.Children | Where-Object { $_.AutomationId -eq 'TuckedPaneStrip' })) {
        $m = [regex]::Match([string]$c.Name, 'bsp-([A-D])')
        if (-not $m.Success) { continue }
        $close = @($c.Kids | Where-Object { $_.AutomationId -eq 'TuckedPaneStripClose' } | Select-Object -First 1)
        $map[$m.Groups[1].Value] = [pscustomobject]@{
            X = $c.X; Y = $c.Y; W = $c.W; H = $c.H
            Close = $(if ($close.Count) { $close[0] } else { $null })
        }
    }
    return $map
}
function Format-Blades($b) {
    return ((@($b.Keys | Sort-Object) | ForEach-Object { "$_ x=$($b[$_].X)+$($b[$_].W)" }) -join '; ')
}

# A real click on a blade: its horizontal middle, at the middle of the stretch
# of it below its close button (Mac clickPoint: past the close, toward the
# title).
function Click-Blade([IntPtr]$top, [string]$letter) {
    $b = Get-Blades $top
    $s = $b[$letter]
    if ($null -eq $s) { Say "      (no blade for ${letter}: $(Format-Blades $b))"; return $false }
    $x = [int]($s.X + $s.W / 2)
    $y0 = $s.Y
    if ($s.Close) { $y0 = [math]::Max($y0, $s.Close.Y + $s.Close.H) }
    $y = [int](($y0 + $s.Y + $s.H) / 2)
    Say "      click ${letter}'s blade at $x,$y (blade $($s.X),$($s.Y) $($s.W)x$($s.H))"
    # click-coord: UIA BoundingRectangle (Get-UiaDump X/Y/W/H) is screen pixels
    return (Send-TestMouse -Window $top -Target $top -X $x -Y $y -Button left -Action click)
}
# A real click in a pane on show, in its body.
function Click-Body([IntPtr]$top, [string]$letter) {
    $w = (Get-PaneWindows $top)[$letter]
    if ($null -eq $w -or -not $w.Visible) { Say "      ($letter is not on show)"; return $false }
    $x = [int](($w.Left + $w.Right) / 2)
    $y = [int](($w.Top + $w.Bottom) / 2)
    return (Send-TestMouse -Window $top -Target ([IntPtr][int64]$w.Hwnd) -X $x -Y $y -Button left -Action click)
}
# A double-click on a pane's header band (pane-header-minimize.ps1's gesture).
function DoubleClick-Header([IntPtr]$top, [string]$letter) {
    $w = (Get-PaneWindows $top)[$letter]
    if ($null -eq $w -or -not $w.Visible) { Say "      ($letter is not on show)"; return $false }
    $band = [int][math]::Round(30.0 * $script:scale, [MidpointRounding]::AwayFromZero)
    $x = $w.Left + [int](($w.Right - $w.Left) / 3)
    $y = $w.Top - [int]($band / 2)
    return (Send-TestMouse -Window $top -Target $top -X $x -Y $y -Action doubleclick)
}
# True when the blades in $between lie between the card of $before and the
# card of $after, each starting at or after the one before it (screen px).
function Test-BladesBetween([IntPtr]$top, [string]$before, [string[]]$between, [string]$after) {
    $wins = Get-PaneWindows $top
    $blades = Get-Blades $top
    $a = $wins[$before]; $d = $wins[$after]
    if ($null -eq $a -or $null -eq $d -or -not $a.Visible -or -not $d.Visible) { return $false }
    $lastX = $a.Right - 1
    foreach ($l in $between) {
        $s = $blades[$l]
        if ($null -eq $s) { return $false }
        if ($s.X -lt $a.Right - 1 -or $s.X + $s.W -gt $d.Left + 1) { return $false }
        if ($s.X -lt $lastX) { return $false }
        $lastX = $s.X
    }
    return $true
}

# -----------------------------------------------------------------------------

function Invoke-Style([string]$style) {
    Say ''
    Say "######## pane style: $style"
    $tag = "[$style]"
    $appArgs = @('--config-default-files=false', '--session-persistence=false',
        '--window-show-tab-bar=always', '--confirm-close-surface=false',
        "--macos-pane-style=$style", '--macos-pane-glass=false')
    $app = Start-OnTestDesktop -Exe $exe -Arguments $appArgs -StdErr (Join-Path $root "app-stderr-$style.log")
    $first = Wait-TestWindow -ProcessId $app.Pid -Class 'GhozttyWindow'
    if ($first -eq [IntPtr]::Zero) { Write-TestAssertedNothing -Reason 'the app never opened a GhozttyWindow' }
    # settle: the launch window paints and its first pane registers with +list before its id is read
    Start-Sleep -Milliseconds 800
    # The rows live in a NAMED window, so claim 4 can raise it by name (the
    # launch window has none, and `--focus` on a pane does not reactivate its
    # window from another one of ours on the test desktop). The launch window
    # is closed by its one pane's id.
    $launchLeaves = Get-ListLeaves
    $launchId = if ($launchLeaves.Count -gt 0) { $launchLeaves[0].Id } else { $null }
    & $exe +new-window --target=bsp_main --focus 2>&1 | Out-Null
    $top = [IntPtr]::Zero
    $deadline = (Get-Date).AddSeconds(10)
    do {
        Start-Sleep -Milliseconds 250
        $tops = @(Get-TestWindows -ProcessId 0 -Class 'GhozttyWindow' | Where-Object { [int64]$_.Hwnd -ne [int64]$first })
        if ($tops.Count -gt 0) { $top = [IntPtr][int64]$tops[0].Hwnd }
    } while ($top -eq [IntPtr]::Zero -and (Get-Date) -lt $deadline)
    if ($top -eq [IntPtr]::Zero) { Write-TestAssertedNothing -Reason 'the bsp_main window never opened' }
    if ($launchId) { & $exe +close --target=$launchId 2>&1 | Out-Null }
    $deadline = (Get-Date).AddSeconds(6)
    while (@(Get-TestWindows -ProcessId 0 -Class 'GhozttyWindow').Count -gt 1 -and (Get-Date) -lt $deadline) { Start-Sleep -Milliseconds 250 }
    # settle: the launch window is gone; activation and layout settle onto bsp_main before it is resized
    Start-Sleep -Milliseconds 500
    $dpi = [int](Get-TestWindowDpi -Window $top)
    for ($i = 0; $i -lt 10; $i++) {
        Start-Sleep -Milliseconds 400
        $again = [int](Get-TestWindowDpi -Window $top)
        if ($again -eq $dpi) { break }
        $dpi = $again
    }
    if ($dpi -le 0) { $dpi = 96 }
    $script:scale = $dpi / 96.0
    [void](Set-TestWindowPos -Window $top -X 0 -Y 0 -Width (Px 1600) -Height (Px 600))
    # settle: the resize relayout lands on the app loop, unobservable from here before the first split
    Start-Sleep -Seconds 1

    # ---- setup: A | B | C | D, banner-titled ---------------------------------
    & $exe +split --target=bsp_main --direction=right --name=bsp_b | Out-Null
    # settle: the split lands before the next one names its pane with --pane
    Start-Sleep -Milliseconds 600
    & $exe +split --pane=bsp_b --direction=right --name=bsp_c | Out-Null
    # settle: the split lands before the next one names its pane with --pane
    Start-Sleep -Milliseconds 600
    & $exe +split --pane=bsp_c --direction=right --name=bsp_d | Out-Null
    $deadline = (Get-Date).AddSeconds(15)
    do {
        Start-Sleep -Milliseconds 300
        $leaves = Get-ListLeaves
        $wins = @(Get-TestChildWindows -Window $top -Class 'GhozttyTerminal' | Where-Object Visible)
    } while (($leaves.Count -ne 4 -or $wins.Count -ne 4) -and (Get-Date) -lt $deadline)
    if ($leaves.Count -ne 4 -or $wins.Count -ne 4) { Write-TestAssertedNothing -Reason "four panes never appeared (+list $($leaves.Count), windows $($wins.Count))" }
    # settle: four panes exist; their placement pass is what the left-edge sort below reads
    Start-Sleep -Milliseconds 800
    # Letters by tree order; the windows by their left edge while all four are
    # on show (the row's order is the tree's).
    $script:letterOf = @{}
    $script:letterOfHwnd = @{}
    $letters = @('A', 'B', 'C', 'D')
    $wins = @(Get-TestChildWindows -Window $top -Class 'GhozttyTerminal' | Where-Object Visible | Sort-Object Left)
    for ($i = 0; $i -lt 4; $i++) {
        $script:letterOf[$leaves[$i].Name] = $letters[$i]
        $script:letterOfHwnd[[int64]$wins[$i].Hwnd] = $letters[$i]
    }
    # Each pane's target: its name, or for the first pane (no --name) its id.
    $bName = @{}
    for ($i = 0; $i -lt 4; $i++) { $bName[$letters[$i]] = $(if ($leaves[$i].Name -and $leaves[$i].Name -ne $leaves[$i].Id) { $leaves[$i].Name } else { $leaves[$i].Id }) }
    Say ("      dpi {0}; tree order: {1}" -f $dpi, (($leaves | ForEach-Object { "$($script:letterOf[$_.Name])=$($_.Name)" }) -join ', '))
    # Each pane's banner names its blade.
    foreach ($l in $letters) {
        # argv-audit: a fixed ASCII title, no quote or trailing backslash - argv-safe
        & $exe +set-banner --target=$($bName[$l]) "## bsp-$l" 2>&1 | Out-Null
    }
    # settle: the banners reach the strip labels the screen-reader names are read from
    Start-Sleep -Milliseconds 600

    # The caret in D, then A, B, C folded at the leading edge.
    [void](Click-Body $top 'D')
    $f = Wait-Focus 'D'
    Assert ($f -eq 'D') "$tag S: D holds the caret ('$f')"
    $want = @()
    foreach ($l in @('A', 'B', 'C')) {
        [void](DoubleClick-Header $top $l)
        $want += $l
        $m = Wait-Min ($want -join ',') 5
        Start-Sleep -Milliseconds 500
        Say "      header double-click on $l -> minimized [$m]"
    }
    $mS = Get-MinLetters
    Assert ($mS -eq 'A,B,C') "$tag S: A, B and C are blades at the leading edge, D on show ([$mS])"
    if ($mS -ne 'A,B,C') { Write-TestAssertedNothing -Reason "the header double-clicks never folded three leading blades ([$mS])" }
    $blades = Get-Blades $top
    Say "      blades: $(Format-Blades $blades)"
    if ($blades.Count -ne 3) { Write-TestAssertedNothing -Reason "the screen-reader tree lists $($blades.Count) named blades, not 3" }

    # ---- 1: the farthest blade comes out alone -----------------------------
    Say "== $tag 1: a click on A's blade (the farthest)"
    Assert (Click-Blade $top 'A') "$tag 1: the click on A's blade was delivered"
    [void](Wait-Min 'B,C' 5)
    # settle: the model says B,C; the bring-out glide lands before the blades are measured and resampled
    Start-Sleep -Milliseconds 900
    $m1 = Get-MinLetters
    $f1 = Wait-Focus 'A'
    if ($NegativeControl) {
        Assert ($m1 -eq '') "$tag NEGATIVE: B and C came out with A ([$m1])"
    } else {
        Assert ($m1 -eq 'B,C') "$tag 1: only A came out - B and C are still blades ([$m1])"
    }
    Assert ($f1 -eq 'A') "$tag 1: the caret went to A ('$f1')"
    Say "      blades now: $(Format-Blades (Get-Blades $top))"
    Assert (Test-BladesBetween $top 'A' @('B', 'C') 'D') "$tag 1: the B and C blades sit between A's card and D's, in tree order"
    if ($m1 -ne 'B,C') { return }

    # ---- 2: shrink past a card and grow back --------------------------------
    Say "== $tag 2: the window shrunk to 520 DIP, then grown back to 1600"
    [void](Set-TestWindowPos -Window $top -X 0 -Y 0 -Width (Px 520) -Height (Px 600))
    # settle: the shrink relayout and its give-way glide land before the minimized set is read
    Start-Sleep -Milliseconds 1500
    $m2a = Get-MinLetters
    Say "      at 520 DIP: minimized [$m2a]"
    Assert ($m2a -notmatch 'A') "$tag 2: A, the pane with the caret, stays on show at 520 DIP ([$m2a])"
    [void](Set-TestWindowPos -Window $top -X 0 -Y 0 -Width (Px 1600) -Height (Px 600))
    [void](Wait-Min 'B,C' 5)
    # settle: the model is back to B,C; let any late relayout show itself before the final read
    Start-Sleep -Milliseconds 600
    $m2b = Get-MinLetters
    Assert ($m2b -eq 'B,C') "$tag 2: grown back, B and C are the blades again, and only them ([$m2b])"

    # ---- 3: the caret moves between the panes either side -------------------
    Say "== $tag 3: the caret to D, to A, then +split --focus on D"
    [void](Click-Body $top 'D')
    $f3a = Wait-Focus 'D'
    $s3a = Watch-Min 'B,C'
    Assert ($f3a -eq 'D' -and -not $s3a) "$tag 3: a click in D (caret '$f3a') leaves B and C blades (other shapes: $(if ($s3a) { $s3a } else { 'none' }))"
    [void](Click-Body $top 'A')
    $f3b = Wait-Focus 'A'
    $s3b = Watch-Min 'B,C'
    Assert ($f3b -eq 'A' -and -not $s3b) "$tag 3: a click in A (caret '$f3b') leaves B and C blades (other shapes: $(if ($s3b) { $s3b } else { 'none' }))"
    & $exe +split --name=$($bName['D']) --focus 2>&1 | Out-Null
    $f3c = Wait-Focus 'D'
    $s3c = Watch-Min 'B,C'
    Assert ($f3c -eq 'D' -and -not $s3c) "$tag 3: +split --name=<D> --focus (caret '$f3c') leaves B and C blades (other shapes: $(if ($s3c) { $s3c } else { 'none' }))"

    # ---- 4: the window loses activation and gets it back --------------------
    Say "== $tag 4: a second window takes activation, then the first gets it back"
    & $exe +new-window --name=bsp_other --focus 2>&1 | Out-Null
    $other = [IntPtr]::Zero
    $act = [IntPtr]::Zero
    $deadline = (Get-Date).AddSeconds(8)
    do {
        Start-Sleep -Milliseconds 250
        $tops = @(Get-TestWindows -ProcessId 0 -Class 'GhozttyWindow' | Where-Object { [int64]$_.Hwnd -ne [int64]$top })
        if ($tops.Count -gt 0) { $other = [IntPtr][int64]$tops[0].Hwnd }
        $act = Get-TestActiveWindow -Window $top
    } while (($other -eq [IntPtr]::Zero -or [int64]$act -ne [int64]$other) -and (Get-Date) -lt $deadline)
    Assert ($other -ne [IntPtr]::Zero -and [int64]$act -eq [int64]$other) "$tag 4: the second window is the active one (active $act, second $other)"
    $s4a = Watch-Min 'B,C' 1
    # The first window is raised again by name (Mac's test: the window made
    # key again; cli-focus-policy.ps1 claim K is the same raise).
    & $exe +new-window --target=bsp_main --focus 2>&1 | Out-Null
    $deadline = (Get-Date).AddSeconds(6)
    do {
        Start-Sleep -Milliseconds 250
        $act = Get-TestActiveWindow -Window $top
    } while ([int64]$act -ne [int64]$top -and (Get-Date) -lt $deadline)
    Assert ([int64]$act -eq [int64]$top) "$tag 4: the first window is active again (active $act)"
    $s4b = Watch-Min 'B,C'
    $m4 = Get-MinLetters
    Assert (-not $s4a -and -not $s4b -and $m4 -eq 'B,C') "$tag 4: B and C stayed blades through it ([$m4]; other shapes: $(if ($s4a -or $s4b) { "$s4a $s4b" } else { 'none' }))"

    # ---- 5: the middle blade nearer D comes out alone ------------------------
    Say "== $tag 5: a click on C's blade"
    Assert (Click-Blade $top 'C') "$tag 5: the click on C's blade was delivered"
    [void](Wait-Min 'B' 5)
    # settle: the model says B; the glide lands before the caret is read
    Start-Sleep -Milliseconds 700
    $m5 = Get-MinLetters
    $f5 = Wait-Focus 'C'
    Assert ($m5 -eq 'B') "$tag 5: C came out, B stays a blade ([$m5])"
    Assert ($f5 -eq 'C') "$tag 5: the caret went to C ('$f5')"

    # ---- 6: a mid-row header minimize ---------------------------------------
    Say "== $tag 6: B out, then a double-click on C's header"
    [void](Click-Blade $top 'B')
    [void](Wait-Min '' 5)
    # settle: the model says none; the glide lands before the header double-click aims at C
    Start-Sleep -Milliseconds 800
    $m6a = Get-MinLetters
    Assert ($m6a -eq '') "$tag 6: a click on B's blade brings all four out ([$m6a])"
    [void](DoubleClick-Header $top 'C')
    [void](Wait-Min 'C' 5)
    # settle: the model says C; the fold glide lands before the blade geometry is measured
    Start-Sleep -Milliseconds 800
    $m6b = Get-MinLetters
    Assert ($m6b -eq 'C') "$tag 6: the double-click on C's header made C, and only C, a blade ([$m6b])"
    Assert (Test-BladesBetween $top 'B' @('C') 'D') "$tag 6: C's blade sits between B's card and D's ($(Format-Blades (Get-Blades $top)))"
    $f6 = Get-FocusedLetter
    Assert ($f6 -ne 'C') "$tag 6: the caret left the blade ('$f6')"
    [void](Click-Blade $top 'C')
    $m6c = Wait-Min '' 5
    Assert ($m6c -eq '') "$tag 6: a click on C's blade brings it back ([$m6c])"
}

# -----------------------------------------------------------------------------

$savedLocalAppData = $env:LOCALAPPDATA
$savedAgentBin = $env:GHOSTTY_LOCAL_AGENT_BIN
$savedPipe = $env:GHOZTTY_PIPE_SUFFIX
$env:GHOZTTY_PIPE_SUFFIX = "-bladesput$PID"

Stop-RepoInstances
New-Item -ItemType Directory -Force $root | Out-Null
$tmp = Join-Path $root 'app'
New-Item -ItemType Directory -Force (Get-GhozttyAgentStateDir -Root $tmp) | Out-Null
$env:LOCALAPPDATA = $tmp
$env:GHOSTTY_LOCAL_AGENT_BIN = $agent

Reset-TestBody
Start-TestForegroundWatch
$script:td = New-TestDesktop -Interactive:$Interactive

try {
    Assert (Test-Path $exe) 'ghoztty exe exists in zig-out'
    Assert (Test-Path $agent) 'ghoztty-agent exe exists in zig-out'
    [void](Assert-GhozttyIsolatedBuild -Exe $exe)
    if ($NegativeControl) {
        Say 'NEGATIVE CONTROL: claim 1 is inverted to "B and C came out with A" - this run MUST fail'
    }
    $styles = if ($PaneStyle) { @($PaneStyle) } else { @('flat', 'elevated') }
    foreach ($st in $styles) {
        Invoke-Style $st
        Stop-RepoInstances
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

if ($script:fail -eq 0 -and -not $NegativeControl -and -not $PaneStyle) {
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $repo 'scripts\guard-due.ps1') `
        update -Guard blades-stay-put -Repo $repo 2>&1 | ForEach-Object { Say "  $_" }
}

Say ''
Write-TestVerdict -Label 'T4579 BLADES STAY PUT' -Pass $script:pass -Fail $script:fail
