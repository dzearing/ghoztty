# T4273 acceptance: every pane wears a HEADER (Mac v1.58.0 `PaneHeaderBar`,
# e7db2f5264), on by default behind `macos-pane-header`.
#
# THE GAP. Mac puts a 30pt band on top of every pane card: the pane's kind
# glyph, its name with the directory dim beside it, and a close button. The
# band is real layout space, it is the pane's drag handle, a click on it
# focuses the pane and its close button closes the pane like Ctrl+Shift+W.
# Before T4273 the Windows panes had no header outside rearrange mode.
#
# ORACLE. Geometry and focus, not pixels (the rearrange-header.ps1 choice):
# a header that takes real layout space is a pane child window whose top moved
# DOWN by the band and whose height shrank by the same number - a band merely
# painted over the terminal moves nothing and reads here as a failure. The
# comparison baseline is a second launch with `--macos-pane-header=false`, the
# same window size and the same split, so every pixel of movement is the
# header's.
#
# Claims:
#   A) with the header on (the DEFAULT - no flag passed), EVERY pane sits
#      lower than with it off, by the same amount
#   B) that amount is the 30 DIP band at this monitor's scale
#   C) each pane keeps its width and loses exactly the band off its height
#   D) rearrange mode grows no second header over it: entering the mode
#      moves no pane (Mac: "with the header on, rearrange mode needs no header
#      of its own")
#   E) a click (press and release, no travel) on the UPPER pane's header
#      focuses that pane - the caret was in the lower one, which the split
#      created
#   F) a press on the LOWER pane's close button closes that pane, and only it
#   G) T4274 (Mac bdcded341a): a banner set on a pane with the header on is
#      HIDDEN - the pane does not move, and the (i) logs the change as unseen
#   H) a click on that pane's (i) shows it: the pane moves down by a band,
#      the dot is cleared, and the toggle resized the terminal through the
#      collapse path (one glide, logged `banner shown=true`)
#   I) a second click on (i) hides it again: the pane is back where it was
#   J) a banner CHANGED while hidden marks the (i) unseen again
#   K) T4275 (Mac 7c9274449f): a local HTML page's header names it by its
#      <title>, its file dim beside it, and wears its <link rel=icon>; the
#      viewer (nav bar on top) sits UNDER the header band
#   L) an untitled HTML page: its file, the folder dim (home as ~), the glyph
#   M) a markdown page: its file and folder, never the template's <title>
#   N) a website: its <title>, host:port dim, and /favicon.ico as its icon
#   O) T4540 (Mac fdde386cd7): a press on the maximize button of the pane the
#      caret is NOT in puts THAT pane in hero mode - it is the one visible
#      pane, at least as large as both were - and the hero chord restores
#      both panes where they were
#   P) T4542 (Mac fdde386cd7 `HeroPaneHeader`): the hero pane wears its own
#      header - it sits a header band below the hero's top, exactly where the
#      grid's upper pane sat - its (i) shows the banner over the hero (the
#      terminal moves down) and hides it again, and its restore button (the
#      maximize's place) puts both panes back where they were
#   Q) T4542: the hero header's close closes the hero pane, the other pane
#      becomes the hero, and the window survives
#
# -NegativeControl launches the "header on" run with `--macos-pane-header=false`
# too, so claim A must fail; it is how a run proves the oracle discriminates.
#
# Runs on the BACKGROUND test desktop, so it never takes the user's
# foreground - asserted at the end, not assumed. Only touches ghoztty
# processes running from this repo's zig-out*.
#
#   powershell -NoProfile -File test\win32\pane-header.ps1
param([string]$ExePath, [switch]$NegativeControl, [switch]$Interactive)

. (Join-Path $PSScriptRoot 'lib\CleanSlate.ps1')
$ErrorActionPreference = 'Stop'
$repo = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
$exe = Join-Path $repo 'zig-out\bin\ghoztty.exe'
if (-not (Test-Path $exe)) { $exe = 'D:\git\ghoztty\zig-out\bin\ghoztty.exe' }
if ($ExePath) { $exe = $ExePath }
$env:GHOZTTY_PIPE_SUFFIX = "-phdr$PID"
$errlog = Join-Path $env:TEMP "ghoztty-pane-header-stderr-$PID.log"

. (Join-Path $PSScriptRoot 'lib\BuildMode.ps1')
Assert-GhozttyIsolatedBuild -Exe $exe | Out-Null
. (Join-Path $PSScriptRoot 'lib\TestDesktop.ps1')
. (Join-Path $PSScriptRoot 'lib\TestScore.ps1')
. (Join-Path $PSScriptRoot 'lib\FreePort.ps1')

$script:pass = 0
$script:fail = 0
function Assert([bool]$cond, [string]$label) {
    if ($cond) { $script:pass++; Write-Host "PASS  $label" }
    else { $script:fail++; Write-Host "FAIL  $label" -ForegroundColor Red }
}

function Stop-RepoInstances {
    [void](Stop-RepoGhoztty -Exe $exe -SettleMs 800)
}

# Every terminal leaf of the top window, in the window's CLIENT coordinates,
# ordered top-down so the same pane is index 0 in every sample. Unary comma:
# a one-element array would otherwise unroll to a scalar.
function Get-PaneBoxes([IntPtr]$top) {
    $c = Get-TestWindowRect -Window $top -Client
    $all = @(Get-TestChildWindows -Window $top -Class 'GhozttyTerminal' |
        Where-Object Visible | ForEach-Object {
            [pscustomobject]@{
                Hwnd = [int64]$_.Hwnd
                Left = $_.Left - $c.Left; Top = $_.Top - $c.Top
                Width = $_.Width; Height = $_.Height
            }
        })
    return , @($all | Sort-Object Top)
}

function Wait-PaneCount([IntPtr]$top, [int]$Count, [double]$Seconds = 6) {
    $deadline = (Get-Date).AddSeconds($Seconds)
    $boxes = @()
    while ((Get-Date) -lt $deadline) {
        $boxes = Get-PaneBoxes $top
        if ($boxes.Count -eq $Count) { return , $boxes }
        Start-Sleep -Milliseconds 200
    }
    return , $boxes
}

# One launch: a 1400x900 window split down into two panes. Returns the app, its
# top window and the settled pane boxes.
function Start-Run([bool]$HeaderOn) {
    $argv = @(
        '--config-default-files=false',
        '--session-persistence=false',
        '--window-show-tab-bar=always',
        '--confirm-close-surface=false',
        '--keybind=ctrl+shift+f9=toggle_rearrange_mode')
    # The header run passes NO flag: on is the default, and the default is
    # what the claim is about.
    if (-not $HeaderOn) { $argv += '--macos-pane-header=false' }
    $sp = @{ Exe = $exe; Arguments = $argv }
    if (-not $ExePath) { $sp.StdErr = $errlog }
    $app = Start-OnTestDesktop @sp
    # The window wait below is the launch handshake; no fixed sleep here.
    if ($app.Process -and $app.Process.HasExited) { Write-TestAssertedNothing -Reason 'GUI died at launch' }
    $top = Wait-TestWindow -ProcessId ([int]$app.Pid) -Class 'GhozttyWindow'
    if ($top -eq [IntPtr]::Zero) { Write-TestAssertedNothing -Reason 'top window not found' }
    Set-TestWindowSize -Window $top -Width 1400 -Height 900 | Out-Null
    Start-Sleep -Milliseconds 500  # settle: the resize relayout lands on the app loop, unobservable from here before the split
    & $exe +split --direction=down --name=phlower | Out-Null
    $boxes = Wait-PaneCount $top 2
    Start-Sleep -Milliseconds 600  # settle: the second pane exists; its placement pass is what the boxes below read
    $boxes = Get-PaneBoxes $top
    return [pscustomobject]@{ App = $app; Top = $top; Boxes = $boxes }
}

Stop-RepoInstances
Remove-Item (Get-GhozttySessionLayoutPath -Root $env:LOCALAPPDATA) -Force -ErrorAction SilentlyContinue
Remove-Item $errlog -ErrorAction SilentlyContinue

Start-TestForegroundWatch
$td = New-TestDesktop -Interactive:$Interactive

try {
    if ($NegativeControl) {
        Write-Host 'NEGATIVE CONTROL: the "header on" run is launched with the header OFF - claim A MUST fail'
    }

    # --- Baseline: the header off ----------------------------------------
    $off = Start-Run -HeaderOn $false
    Assert ($off.Boxes.Count -eq 2) "setup: two panes with the header off (got $($off.Boxes.Count))"
    if ($off.Boxes.Count -ne 2) { Write-TestAssertedNothing -Reason 'the split never produced two panes' }
    foreach ($p in $off.Boxes) { Write-Host "      off: top=$($p.Top) h=$($p.Height) w=$($p.Width)" }
    $dpi = Get-TestWindowDpi -Window $off.Top
    $expected = [int][math]::Round(30.0 * ($dpi / 96.0), [MidpointRounding]::AwayFromZero)
    Write-Host "      monitor dpi = $dpi, expected header band = $expected px"
    Stop-RepoInstances

    # --- The header on (the default) ---------------------------------------
    $on = Start-Run -HeaderOn (-not $NegativeControl)
    $app = $on.App
    $top = $on.Top
    Assert ($on.Boxes.Count -eq 2) "setup: two panes with the header on (got $($on.Boxes.Count))"
    if ($on.Boxes.Count -ne 2) { Write-TestAssertedNothing -Reason 'the split never produced two panes' }
    foreach ($p in $on.Boxes) { Write-Host "      on:  top=$($p.Top) h=$($p.Height) w=$($p.Width)" }
    Assert (-not (Test-TestDesktopLeak -ProcessId ([int]$app.Pid))) 'GUI is NOT enumerable on the interactive desktop'

    # --- Claims A-C: the band is real layout space -------------------------
    $deltas = @()
    for ($i = 0; $i -lt 2; $i++) { $deltas += ($on.Boxes[$i].Top - $off.Boxes[$i].Top) }
    Assert (($deltas | Where-Object { $_ -le 0 }).Count -eq 0) `
        "A: EVERY pane sits lower for its own header - deltas $($deltas -join ', ') px"
    Assert (($deltas | Select-Object -Unique).Count -eq 1) 'A: by the SAME amount in each pane'
    $d0 = [int]$deltas[0]
    Assert ([math]::Abs($d0 - $expected) -le 1) "B: the band is the 30 DIP header - measured $d0 px, expected $expected px"
    for ($i = 0; $i -lt 2; $i++) {
        Assert ($on.Boxes[$i].Width -eq $off.Boxes[$i].Width) "C: pane $i keeps its width ($($off.Boxes[$i].Width) px)"
        $lost = $off.Boxes[$i].Height - $on.Boxes[$i].Height
        Assert ([math]::Abs($lost - $d0) -le 1) "C: pane $i lost exactly the band off its height ($lost px)"
    }
    if ($NegativeControl) { throw 'negative control: claim A has been scored; stopping' }

    # --- Claim D: rearrange mode adds no second header ---------------------
    $focused = [IntPtr](Get-TestFocusedWindow -Window $top)
    Assert (Send-TestKeys -Window $top -Target $focused -Modifiers ctrl, shift -Key F9) 'D: ctrl+shift+f9 (toggle_rearrange_mode) delivered'
    Start-Sleep -Milliseconds 1200  # settle: claim D asserts NOTHING moved, so there is no change to poll for
    $mode = Get-PaneBoxes $top
    $moved = $false
    for ($i = 0; $i -lt [math]::Min(2, $mode.Count); $i++) {
        if ($mode[$i].Top -ne $on.Boxes[$i].Top -or $mode[$i].Height -ne $on.Boxes[$i].Height) { $moved = $true }
    }
    Assert ($mode.Count -eq 2 -and -not $moved) 'D: entering rearrange mode moves no pane - the pane header is its header'
    $focused = [IntPtr](Get-TestFocusedWindow -Window $top)
    [void](Send-TestKeys -Window $top -Target $focused -Key Escape)
    Start-Sleep -Milliseconds 800  # settle: leaving the mode moves nothing either (claim D), nothing to poll

    # --- Claim E: a click on the UNFOCUSED pane's header focuses it --------
    # Whichever pane the caret is not in: where the split leaves the caret on
    # the test desktop is not this claim's business.
    $upper = $on.Boxes[0]
    $lower = $on.Boxes[1]
    $before = [int64](Get-TestFocusedWindow -Window $top)
    Write-Host "      focused before: $before (upper=$($upper.Hwnd) lower=$($lower.Hwnd))"
    Assert ($before -eq $upper.Hwnd -or $before -eq $lower.Hwnd) 'E: setup - the caret is in one of the two panes'
    $other = if ($before -eq $upper.Hwnd) { $lower } else { $upper }
    # Send-TestMouse takes SCREEN points; the boxes are client-relative.
    $cr = Get-TestWindowRect -Window $top -Client
    $hx = $cr.Left + $other.Left + [int]($other.Width / 3)
    $hy = $cr.Top + $other.Top - [int]($d0 / 2)
    Assert (Send-TestMouse -Window $top -Target $top -X $hx -Y $hy -Action down) 'E: press on the other pane''s header delivered'
    Assert (Send-TestMouse -Window $top -Target $top -X $hx -Y $hy -Action up) 'E: release delivered'
    $got = 0
    for ($t = 0; $t -lt 20; $t++) {
        $got = [int64](Get-TestFocusedWindow -Window $top)
        if ($got -eq $other.Hwnd) { break }
        Start-Sleep -Milliseconds 100
    }
    Assert ($got -eq $other.Hwnd) "E: the click focused the pane whose header it hit (focused=$got)"
    $still = Get-PaneBoxes $top
    Assert ($still.Count -eq 2 -and $still[0].Top -eq $upper.Top -and $still[1].Top -eq $lower.Top) `
        'E: a click is not a drag - no pane moved'

    # --- Claims G-J (T4274): the banner hides under the header, (i) shows it --
    $scale = $dpi / 96.0
    function Get-Lower { $b = Get-PaneBoxes $top; return ($b | Where-Object { $_.Hwnd -eq $lower.Hwnd } | Select-Object -First 1) }
    function Get-LogCount([string]$pattern) {
        if (-not (Test-Path $errlog)) { return 0 }
        return @(Select-String -Path $errlog -Pattern $pattern).Count
    }
    function Wait-LowerTop([scriptblock]$ok, [double]$Seconds = 4) {
        $deadline = (Get-Date).AddSeconds($Seconds)
        do {
            $l = Get-Lower
            if ($l -and (& $ok $l)) { return $l }
            Start-Sleep -Milliseconds 100
        } while ((Get-Date) -lt $deadline)
        return (Get-Lower)
    }
    $base = Get-Lower
    & $exe +set-banner --target=phlower "**T4274** hidden under the header" | Out-Null
    Start-Sleep -Milliseconds 900  # settle: claim G asserts the pane did NOT move, so there is no change to poll for
    $g = Get-Lower
    Assert ($g -and $g.Top -eq $base.Top -and $g.Height -eq $base.Height) "G: a banner set under the header reserves no band (top $($base.Top) -> $($g.Top))"
    Assert ((Get-LogCount 'pane header info shown=false unseen=true') -gt 0) 'G: the (i) is painted, marked unseen (the dot)'
    # The (i) sits one gap left of the ... (T4280), which sits one gap left of
    # the maximize (T4540), one gap left of the close button (Mac: (i), ...,
    # maximize, x): centre at right - 10 - 20 - 6 - 20 - 6 - 20 - 6 - 10 DIP.
    $ix = $cr.Left + $lower.Left + $lower.Width - [int][math]::Round(98 * $scale, [MidpointRounding]::AwayFromZero)
    $iy = $cr.Top + $lower.Top - [int]($d0 / 2)
    $glides = Get-LogCount 'banner glide begin'
    $bandsBefore = Get-LogCount 'pane grid band settled band=[1-9]'
    Assert (Send-TestMouse -Window $top -Target $top -X $ix -Y $iy -Action down) 'H: press on the lower (i) delivered'
    Assert (Send-TestMouse -Window $top -Target $top -X $ix -Y $iy -Action up) 'H: release delivered'
    # Where the band goes depends on the present path: the pane window moves
    # down by it, or (composition, T2566) spans it and its GRID moves down
    # (`pane grid band settled band=<n>`). Either is real layout space.
    $deadline = (Get-Date).AddSeconds(4)
    do {
        $h = Get-Lower
        $gridMoved = (Get-LogCount 'pane grid band settled band=[1-9]') -gt $bandsBefore
        if ($gridMoved -or ($h -and $h.Top -gt $base.Top)) { break }
        Start-Sleep -Milliseconds 100
    } while ((Get-Date) -lt $deadline)
    Assert ($h -and ($h.Top -gt $base.Top -or $gridMoved)) "H: (i) shows the banner - the terminal moved down by its band (window top $($base.Top) -> $($h.Top), grid band moved=$gridMoved)"
    if ($h) { Assert (($base.Top + $base.Height) -eq ($h.Top + $h.Height)) 'H: and gave up only its top - the bottom edge held' }
    Assert (((Get-LogCount 'banner glide begin') - $glides) -eq 1) 'H: the terminal was resized ONCE, behind one frozen-frame glide'
    Assert ((Get-LogCount 'banner shown=true from=0') -gt 0) 'H: the toggle went through the overlay from a hidden card'
    Assert ((Get-LogCount 'pane banner shown=true') -gt 0) 'H: the pane records it shown'
    Assert ((Get-LogCount 'pane header info shown=true unseen=false') -gt 0) 'H: showing it cleared the dot'
    Write-Host "      glides begun by the show: $((Get-LogCount 'banner glide begin') - $glides)"
    $zeros = Get-LogCount 'pane grid band settled band=0$'
    Assert (Send-TestMouse -Window $top -Target $top -X $ix -Y $iy -Action down) 'I: second press on (i) delivered'
    Assert (Send-TestMouse -Window $top -Target $top -X $ix -Y $iy -Action up) 'I: release delivered'
    $i2 = Wait-LowerTop { param($l) $l.Top -eq $base.Top -and (-not $gridMoved -or (Get-LogCount 'pane grid band settled band=0$') -gt $zeros) }
    Assert ($i2 -and $i2.Top -eq $base.Top -and $i2.Height -eq $base.Height) "I: a second (i) hides it - the pane is back (top $($i2.Top))"
    if ($gridMoved) { Assert ((Get-LogCount 'pane grid band settled band=0$') -gt $zeros) 'I: and its grid band is given back (band=0)' }
    $unseen = Get-LogCount 'pane header info shown=false unseen=true'
    & $exe +set-banner --target=phlower "**T4274** changed while hidden" | Out-Null
    $deadline = (Get-Date).AddSeconds(3)
    while ((Get-LogCount 'pane header info shown=false unseen=true') -le $unseen -and (Get-Date) -lt $deadline) { Start-Sleep -Milliseconds 100 }
    Assert ((Get-LogCount 'pane header info shown=false unseen=true') -gt $unseen) 'J: a banner changed while hidden marks the (i) unseen again'
    $j = Get-Lower
    Assert ($j -and $j.Top -eq $base.Top) 'J: and still reserves no band'

    # --- Claim O (T4540): maximize puts ITS pane in hero mode -------------
    # The pane the caret is NOT in, so the claim tells "this pane" apart from
    # "the focused pane". The maximize sits one gap left of the close: centre
    # at right - 10 - 20 - 6 - 10 DIP.
    $grid = Get-PaneBoxes $top
    $caret = [int64](Get-TestFocusedWindow -Window $top)
    $target = $grid | Where-Object { $_.Hwnd -ne $caret } | Select-Object -First 1
    Assert ($grid.Count -eq 2 -and $null -ne $target) "O: setup - two panes, one without the caret (caret=$caret)"
    if ($target) {
        $mx = $cr.Left + $target.Left + $target.Width - [int][math]::Round(46 * $scale, [MidpointRounding]::AwayFromZero)
        $my = $cr.Top + $target.Top - [int]($d0 / 2)
        $maxes = Get-LogCount 'pane header maximize hero=true'
        Assert (Send-TestMouse -Window $top -Target $top -X $mx -Y $my -Action down) 'O: press on the maximize delivered'
        Assert (Send-TestMouse -Window $top -Target $top -X $mx -Y $my -Action up) 'O: release delivered'
        $hero = Wait-PaneCount $top 1
        Assert ((Get-LogCount 'pane header maximize hero=true') -gt $maxes) 'O: the press went to the header''s maximize (logged hero=true)'
        Assert ($hero.Count -eq 1 -and $hero[0].Hwnd -eq $target.Hwnd) "O: the pane whose button it was is the one visible hero pane (visible=$($hero.Count))"
        if ($hero.Count -eq 1) { Assert ($hero[0].Height -ge $target.Height) 'O: and it is shown large' }
        $heroHwnd = if ($hero.Count -eq 1) { [IntPtr]$hero[0].Hwnd } else { [IntPtr]$target.Hwnd }
        Assert (Send-TestKeys -Window $top -Target $heroHwnd -Modifiers ctrl, shift -Key Space) 'O: hero chord delivered'
        $back = Wait-PaneCount $top 2
        Assert ($back.Count -eq 2 -and $back[0].Top -eq $grid[0].Top -and $back[1].Top -eq $grid[1].Top -and $back[1].Height -eq $grid[1].Height) `
            'O: leaving hero puts both panes back where they were'
    }

    # --- Claim P (T4542): the hero pane wears its own header ------------------
    # Hero on the LOWER pane (it carries the hidden banner from G-J). Its top
    # is the grid's upper pane's top: the same slot top, rim and header band.
    # Without the header it would sit a whole band higher.
    $grid = Get-PaneBoxes $top
    $pl = $grid | Where-Object { $_.Hwnd -eq $lower.Hwnd } | Select-Object -First 1
    Assert ($grid.Count -eq 2 -and $null -ne $pl) 'P: setup - both panes back in the grid'
    if ($pl) {
        $mx = $cr.Left + $pl.Left + $pl.Width - [int][math]::Round(46 * $scale, [MidpointRounding]::AwayFromZero)
        $my = $cr.Top + $pl.Top - [int]($d0 / 2)
        Assert (Send-TestMouse -Window $top -Target $top -X $mx -Y $my -Action down) 'P: press on the lower maximize delivered'
        Assert (Send-TestMouse -Window $top -Target $top -X $mx -Y $my -Action up) 'P: release delivered'
        $hp = Wait-PaneCount $top 1
        Assert ($hp.Count -eq 1 -and $hp[0].Hwnd -eq $lower.Hwnd) "P: the lower pane is the hero (visible=$($hp.Count))"
        if ($hp.Count -eq 1) {
            $h0 = $hp[0]
            Write-Host "      hero: top=$($h0.Top) h=$($h0.Height) w=$($h0.Width); grid upper top=$($grid[0].Top)"
            Assert ($h0.Top -eq $grid[0].Top) "P: the hero sits under its own header band, where the grid's upper pane sat (hero top $($h0.Top), upper top $($grid[0].Top), band $d0)"
            # The hero header's (i): right - 98 DIP, as in the grid.
            $hx = $cr.Left + $h0.Left + $h0.Width - [int][math]::Round(98 * $scale, [MidpointRounding]::AwayFromZero)
            $hy = $cr.Top + $h0.Top - [int]($d0 / 2)
            $bandsBefore = Get-LogCount 'pane grid band settled band=[1-9]'
            $shows = Get-LogCount 'pane banner shown=true'
            Assert (Send-TestMouse -Window $top -Target $top -X $hx -Y $hy -Action down) 'P: press on the hero (i) delivered'
            Assert (Send-TestMouse -Window $top -Target $top -X $hx -Y $hy -Action up) 'P: release delivered'
            $deadline = (Get-Date).AddSeconds(4)
            do {
                $hsAll = Get-PaneBoxes $top; $hs = if ($hsAll.Count -gt 0) { $hsAll[0] } else { $null }
                $gridMoved = (Get-LogCount 'pane grid band settled band=[1-9]') -gt $bandsBefore
                if ($gridMoved -or ($hs -and $hs.Top -gt $h0.Top)) { break }
                Start-Sleep -Milliseconds 100
            } while ((Get-Date) -lt $deadline)
            Assert ((Get-LogCount 'pane banner shown=true') -gt $shows) 'P: the hero header''s (i) shows the hero''s banner'
            Assert ($hs -and ($hs.Top -gt $h0.Top -or $gridMoved)) "P: and the hero terminal moved down by its band (top $($h0.Top) -> $($hs.Top), grid band moved=$gridMoved)"
            $zeros = Get-LogCount 'pane grid band settled band=0$'
            Assert (Send-TestMouse -Window $top -Target $top -X $hx -Y $hy -Action down) 'P: second press on the hero (i) delivered'
            Assert (Send-TestMouse -Window $top -Target $top -X $hx -Y $hy -Action up) 'P: release delivered'
            $deadline = (Get-Date).AddSeconds(4)
            do {
                $hbAll = Get-PaneBoxes $top; $hb = if ($hbAll.Count -gt 0) { $hbAll[0] } else { $null }
                if ($hb -and $hb.Top -eq $h0.Top -and (-not $gridMoved -or (Get-LogCount 'pane grid band settled band=0$') -gt $zeros)) { break }
                Start-Sleep -Milliseconds 100
            } while ((Get-Date) -lt $deadline)
            Assert ($hb -and $hb.Top -eq $h0.Top -and $hb.Height -eq $h0.Height) "P: a second (i) hides it - the hero is back under its header (top $($hb.Top))"
            # The restore: the maximize's place on the hero header.
            $rx = $cr.Left + $h0.Left + $h0.Width - [int][math]::Round(46 * $scale, [MidpointRounding]::AwayFromZero)
            $restores = Get-LogCount 'pane header maximize hero=false'
            Assert (Send-TestMouse -Window $top -Target $top -X $rx -Y $hy -Action down) 'P: press on the hero header''s restore delivered'
            Assert (Send-TestMouse -Window $top -Target $top -X $rx -Y $hy -Action up) 'P: release delivered'
            $back = Wait-PaneCount $top 2
            Assert ((Get-LogCount 'pane header maximize hero=false') -gt $restores) 'P: the press went to the hero header''s restore (logged hero=false)'
            Assert ($back.Count -eq 2 -and $back[0].Top -eq $grid[0].Top -and $back[1].Top -eq $grid[1].Top -and $back[1].Height -eq $grid[1].Height) `
                'P: the hero header''s restore puts both panes back where they were'
        }
    }

    # --- Claim F: the lower pane's close button closes it ------------------
    $cx = $cr.Left + $lower.Left + $lower.Width - [int][math]::Round(20 * $scale, [MidpointRounding]::AwayFromZero)
    $cy = $cr.Top + $lower.Top - [int]($d0 / 2)
    Assert (Send-TestMouse -Window $top -Target $top -X $cx -Y $cy -Action down) 'F: press on the lower close button delivered'
    Assert (Send-TestMouse -Window $top -Target $top -X $cx -Y $cy -Action up) 'F: release delivered'
    $left = Wait-PaneCount $top 1
    Assert ($left.Count -eq 1) "F: one pane left (got $($left.Count))"
    if ($left.Count -eq 1) { Assert ($left[0].Hwnd -eq $upper.Hwnd) 'F: the one left is the UPPER pane - the close hit its own pane' }
    Assert (-not ($app.Process -and $app.Process.HasExited)) 'F: the window survives closing one of two panes'

    # --- Claim Q (T4542): the hero header's close ---------------------------
    & $exe +split --direction=down --name=phq | Out-Null
    $q = Wait-PaneCount $top 2
    Assert ($q.Count -eq 2) "Q: setup - a second pane again (got $($q.Count))"
    if ($q.Count -eq 2) {
        $qn = $q[1]
        $qx = $cr.Left + $qn.Left + $qn.Width - [int][math]::Round(46 * $scale, [MidpointRounding]::AwayFromZero)
        $qy = $cr.Top + $qn.Top - [int]($d0 / 2)
        Assert (Send-TestMouse -Window $top -Target $top -X $qx -Y $qy -Action down) 'Q: press on the new pane''s maximize delivered'
        Assert (Send-TestMouse -Window $top -Target $top -X $qx -Y $qy -Action up) 'Q: release delivered'
        $qh = Wait-PaneCount $top 1
        Assert ($qh.Count -eq 1 -and $qh[0].Hwnd -eq $qn.Hwnd) "Q: the new pane is the hero (visible=$($qh.Count))"
        if ($qh.Count -eq 1) {
            $h1 = $qh[0]
            $kx = $cr.Left + $h1.Left + $h1.Width - [int][math]::Round(20 * $scale, [MidpointRounding]::AwayFromZero)
            $ky = $cr.Top + $h1.Top - [int]($d0 / 2)
            Assert (Send-TestMouse -Window $top -Target $top -X $kx -Y $ky -Action down) 'Q: press on the hero header''s close delivered'
            Assert (Send-TestMouse -Window $top -Target $top -X $kx -Y $ky -Action up) 'Q: release delivered'
            $deadline = (Get-Date).AddSeconds(6)
            do {
                $qa = Get-PaneBoxes $top
                if ($qa.Count -eq 1 -and $qa[0].Hwnd -eq $upper.Hwnd) { break }
                Start-Sleep -Milliseconds 200
            } while ((Get-Date) -lt $deadline)
            Assert ($qa.Count -eq 1 -and $qa[0].Hwnd -eq $upper.Hwnd) "Q: the hero pane closed and the other pane is the one on show (visible=$($qa.Count))"
            Assert (-not ($app.Process -and $app.Process.HasExited)) 'Q: the window survives closing the hero pane'
            # Leave hero (it stays on over one pane, T3131) for K-N.
            Assert (Send-TestKeys -Window $top -Target ([IntPtr]$upper.Hwnd) -Modifiers ctrl, shift -Key Space) 'Q: hero chord delivered'
            Start-Sleep -Milliseconds 600  # settle: one pane either way, nothing to poll for
        }
    }

    # --- Claims K-N (T4275, Mac 7c9274449f): what a viewer's header says -----
    # Oracle: the header logs what it painted, once per change, for viewers -
    # `pane header viewer pane=<id> title="..." dim="..." icon=favicon|glyph`
    # (owner-painted chrome on the test desktop cannot be screenshotted).
    $site = Join-Path $env:TEMP "ghoztty-t4275-$PID"
    New-Item -ItemType Directory -Force $site | Out-Null
    Add-Type -AssemblyName System.Drawing
    $bmp = New-Object System.Drawing.Bitmap 32, 32
    $gfx = [System.Drawing.Graphics]::FromImage($bmp)
    $gfx.Clear([System.Drawing.Color]::FromArgb(255, 220, 40, 40))
    $gfx.Dispose()
    $iconPath = Join-Path $site 'icon.png'
    $bmp.Save($iconPath, [System.Drawing.Imaging.ImageFormat]::Png)
    $bmp.Dispose()
    $iconBytes = [IO.File]::ReadAllBytes($iconPath)
    [IO.File]::WriteAllText((Join-Path $site 'page.html'),
        '<!doctype html><html><head><title>T4275 Titled Page</title><link rel="icon" href="icon.png"></head><body>titled</body></html>')
    [IO.File]::WriteAllText((Join-Path $site 'bare.html'), '<!doctype html><html><body>no title here</body></html>')
    [IO.File]::WriteAllText((Join-Path $site 'notes.md'), "# Notes`n`nA template page.`n")
    $leaf = Split-Path $site -Leaf
    function Wait-HeaderLine([string]$pattern, [double]$Seconds = 12) {
        $deadline = (Get-Date).AddSeconds($Seconds)
        do {
            if (Test-Path $errlog) {
                $m = @(Select-String -Path $errlog -Pattern $pattern | Select-Object -Last 1)
                if ($m.Count -gt 0) { return $m[0].Line }
            }
            Start-Sleep -Milliseconds 200
        } while ((Get-Date) -lt $deadline)
        return $null
    }
    function Show-HeaderLines([string]$tag) {
        if (Test-Path $errlog) {
            Select-String -Path $errlog -Pattern 'pane header viewer' | Select-Object -Last 4 | ForEach-Object { Write-Host "      [$tag] $($_.Line.Trim())" }
        }
    }

    # K: a local HTML page with a <title> and a <link rel=icon>.
    & $exe +split --direction=right --name=t4275a "--view=$(Join-Path $site 'page.html')" | Out-Null
    $k = Wait-HeaderLine 'pane header viewer .*title="T4275 Titled Page" dim="page\.html" icon=favicon'
    if (-not $k) { Show-HeaderLines 'K' }
    Assert ([bool]$k) 'K: a titled HTML page is named by its <title>, its file dim beside it, and wears its favicon'

    # L: an HTML page without a title: its file, the folder dim, the glyph.
    & $exe +split --direction=down --name=t4275b "--view=$(Join-Path $site 'bare.html')" | Out-Null
    $l = Wait-HeaderLine ('pane header viewer .*title="bare\.html" dim="[^"]*' + [regex]::Escape($leaf) + '" icon=glyph')
    if (-not $l) { Show-HeaderLines 'L' }
    Assert ([bool]$l) 'L: an untitled HTML page is named by its file with its folder dim, and keeps the kind glyph'
    if ($l -and $site.StartsWith($env:USERPROFILE, [StringComparison]::OrdinalIgnoreCase)) {
        Assert ($l -match 'dim="~') 'L: the folder shows home as ~'
    }

    # M: a template page (markdown): its file, the folder dim, the glyph.
    & $exe +split --direction=down --name=t4275c "--view=$(Join-Path $site 'notes.md')" | Out-Null
    $m = Wait-HeaderLine ('pane header viewer .*title="notes\.md" dim="[^"]*' + [regex]::Escape($leaf) + '" icon=glyph')
    if (-not $m) { Show-HeaderLines 'M' }
    Assert ([bool]$m) 'M: a markdown page is named by its file with its folder dim, never by the template''s <title>'

    # N: a website: its <title>, the host:port dim, and /favicon.ico when the
    # page declares no icon (Mac `refreshPageIdentity`'s fallback).
    $port = Resolve-TestPort -Name 't4275 page server'
    $srv = Start-Job -ScriptBlock {
        param($port, $icon)
        $page = [Text.Encoding]::UTF8.GetBytes('<!doctype html><html><head><title>T4275 Website</title></head><body>site</body></html>')
        $listener = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Loopback, $port)
        $listener.Start()
        while ($true) {
            if (-not $listener.Pending()) { Start-Sleep -Milliseconds 25; continue }
            $client = $listener.AcceptTcpClient()
            try {
                $stream = $client.GetStream()
                Start-Sleep -Milliseconds 50
                $buf = New-Object byte[] 8192
                $req = ''
                while ($stream.DataAvailable) {
                    $n = $stream.Read($buf, 0, $buf.Length)
                    if ($n -le 0) { break }
                    $req += [Text.Encoding]::UTF8.GetString($buf, 0, $n)
                }
                $line = ($req -split "`r`n")[0]
                if ($line -match '^GET /favicon\.ico ') { $body = $icon; $type = 'image/png'; $status = '200 OK' }
                elseif ($line -match '^GET / ') { $body = $page; $type = 'text/html'; $status = '200 OK' }
                else { $body = [byte[]]@(); $type = 'text/plain'; $status = '404 Not Found' }
                $head = [Text.Encoding]::ASCII.GetBytes("HTTP/1.1 $status`r`nContent-Type: $type`r`nContent-Length: $($body.Length)`r`nConnection: close`r`n`r`n")
                $out = [byte[]]($head + $body)
                $stream.Write($out, 0, $out.Length)
                $stream.Flush()
            } catch {}
            $client.Close()
        }
    } -ArgumentList $port, $iconBytes
    try {
        & $exe +split --direction=down --name=t4275d "--view=http://127.0.0.1:$port/" | Out-Null
        $n = Wait-HeaderLine ('pane header viewer .*title="T4275 Website" dim="127\.0\.0\.1:' + $port + '" icon=favicon') 20
        if (-not $n) { Show-HeaderLines 'N' }
        Assert ([bool]$n) "N: a website is named by its <title> with host:port dim, and wears /favicon.ico"
    } finally {
        Stop-Job $srv -ErrorAction SilentlyContinue
        Remove-Job $srv -Force -ErrorAction SilentlyContinue
    }
    # The nav bar stays a second row: the viewer's own window starts BELOW the
    # header band, never under it (Mac: "the nav bar is a second row under the
    # header").
    $vb = @(Get-TestChildWindows -Window $top -Class 'GhozttyViewer' | Where-Object Visible)
    Assert ($vb.Count -gt 0) 'K: setup - the viewer windows are found'
    if ($vb.Count -gt 0) {
        $crv = Get-TestWindowRect -Window $top -Client
        $vTop = ($vb | ForEach-Object { $_.Top - $crv.Top } | Measure-Object -Minimum).Minimum
        Assert ($vTop -ge $d0) "K: the viewer (its nav bar on top) sits under its header band (top $vTop >= band $d0)"
    }

    Complete-TestBody
} catch {
    if (-not ($NegativeControl -and "$_" -like 'negative control*')) { throw }
} finally {
    if ($td) { Remove-TestDesktop -Desktop $td }
    Stop-RepoInstances
}

$fgSeen = @(Stop-TestForegroundWatch)
Write-Host "foreground pids seen on the interactive desktop: $($fgSeen -join ' ')"
$launched = @(Get-TestLaunchedPids)
$leaked = @($fgSeen | Where-Object { $launched -contains $_ })
Assert ($fgSeen.Count -gt 0) 'the foreground watcher actually sampled (negative control)'
Assert ($leaked.Count -eq 0) 'no test-desktop app ever became foreground on the interactive desktop'

if ($script:fail -eq 0 -and -not $NegativeControl) {
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $repo 'scripts\guard-due.ps1') `
        update -Guard pane-header -Repo $repo 2>&1 | ForEach-Object { "  $_" }
}

Write-Host ''
Write-TestVerdict -Label 'T4273 PANE HEADER' -Pass $script:pass -Fail $script:fail
