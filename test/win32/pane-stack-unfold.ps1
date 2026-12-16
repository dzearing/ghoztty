# T2187 acceptance: unfolding a folded pane SLIDES it into view - nothing
# covers it on the way in.
#
# THE CLAIM. T2102 slid the cards when a stack's run changed, and held every
# pane that changes size at its OLD size until the slide ended (so no terminal
# is resized mid-slide). When a fold comes undone the run GROWS: the pane
# beside the returning one shrinks to make room, and held at its old, wider
# size it lay over the returning pane's whole path. Pane windows clip their
# siblings, so the returning pane was hidden for the entire slide and appeared
# in one frame at the end - the user's "the expand is instant, not smooth like
# on mac". Mac gives a shrinking card its new size at once and holds only its
# content (`PaneCardView.apply`); Windows now cuts the held pane window to its
# new card with a window region for the slide.
#
# Layout: P | s1 | s2 across a 1500 DIP window; the root divider is dragged
# right and released past the fold point, so s2 folds into a strip at the
# row's right edge (the stack-collapse-drag.ps1 gesture). The slide is
# stretched to 2 s (`GHOZTTY_STACK_SLIDE_MS`) so the sampler sees it.
#
# Claims, after a click on s2's strip:
#   U1) s2 is seen at two or more positions strictly between its strip and its
#       slot: it slides
#   U2) in every sample with s2 on show mid-slide, the strip of s2 just inside
#       its leading edge is covered by NO other pane: no other pane window
#       holds that point inside its region (a window with no region is all
#       region). And there were such samples to judge.
#   U3) it settles: three on show, s2 among them
#   U4) carried (T2458): a terminal opens out of its strip presized - its
#       pane is placed at its slot's size while hidden and the card is drawn
#       by its face from the frame it drew at that size. Its live window is
#       off show on every carried frame, the content's strength only rises,
#       and the terminal is resized 0 times from the first frame of the motion
#       through landing a live pane. Read from the debug build's `stack unfold
#       carried` / `stack unfold landed` oracle lines. Carried, U1 reads the
#       card where the oracle draws it, and U2 holds by construction: the
#       card is the face, a popup above every pane window, so no pane can
#       cover it - U2 then asserts the face is what shows the card.
#   U5) (T4017) s2 runs a program, so its presize takes the IO thread's
#       debounced resize pace, and still every carried frame that lands was
#       drawn with its grid reflowed to its size (the renderer's `exact
#       snapshot landed drawn=CxR want=CxR` line) - so the text does not
#       re-wrap after the glide lands. -GridControl puts the pre-T4017 shape
#       back (debug knob GHOZTTY_TEST_EXACT_ANY_GRID) and MUST fail U5.
#   U6) (T4385) a neighbour that WIDENS on the unfold glides at the width it
#       lands at: no sample shows it on its way at its old width, so its text
#       never re-wraps after the glide lands (Mac holds a gliding card's
#       content at the larger of its two sizes). -HoldControl puts the
#       pre-T4385 shape back (debug knob GHOZTTY_TEST_GLIDE_HOLD_FROM: every
#       card held at the size it slid from) and MUST fail U6.
#
# -NegativeControl judges U2 by the pane WINDOWS alone, ignoring their
# regions - the pre-T2187 answer, where a held pane showed all of itself - and
# MUST fail.
#
# Hermetic: per-run LOCALAPPDATA, per-run agent binary override, a private IPC
# pipe suffix, and it only ever kills ghoztty processes launched from this
# repo's zig-out. Runs on the BACKGROUND test desktop.
#
#   powershell -NoProfile -File test\win32\pane-stack-unfold.ps1
# -Tree (T2777) runs the app in the composition pane tree
# (GHOZTTY_COMP_PRESENT + GHOZTTY_COMP_CHROME + GHOZTTY_COMP_PANE_TREE). The
# opening card's face is then a picture in the window's own tree, in a layer
# over every pane visual, instead of the GhozttyStripFace popup: carried, U2
# reads it from the app's `strip face visual shown|hidden` lines and requires
# that the popup is never on show. GHOZTTY_FACE_COMP=0 set by the caller
# keeps the face on its popup and MUST fail that U2.
param(
    [string]$ExePath,
    [string]$AgentExe,
    [switch]$NegativeControl,
    [switch]$Tree,
    [switch]$GridControl,
    [switch]$HoldControl,
    [ValidateSet('flat', 'elevated')][string]$PaneStyle = 'flat',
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
$root = Join-Path $env:TEMP "ghoztty-pane-stack-unfold-$PID"
$script:errlog = Join-Path $root 'app-stderr.log'
$slideMs = 2000

. (Join-Path $PSScriptRoot 'lib\TestDesktop.ps1')
. (Join-Path $PSScriptRoot 'lib\BuildMode.ps1')
. (Join-Path $PSScriptRoot 'lib\TestScore.ps1')
. (Join-Path $PSScriptRoot 'lib\ChromeGeometry.ps1')

function Assert([bool]$cond, [string]$label) {
    if ($cond) { $script:pass++; Write-Host "PASS  $label" }
    else { $script:fail++; Write-Host "FAIL  $label" -ForegroundColor Red }
}
function Say($m) { Write-Host $m }

function Stop-RepoInstances { [void](Stop-RepoGhoztty -Exe $exe -SettleMs 700) }

$appArgs = @('--config-default-files=false', '--session-persistence=false', "--macos-pane-style=$PaneStyle")

function Start-App {
    $app = Start-OnTestDesktop -Exe $exe -Arguments $appArgs -StdErr $script:errlog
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

# Move the held pointer to screen x in a few steps, then settle.
function Move-To([IntPtr]$top, [int]$fromX, [int]$toX, [int]$y) {
    $steps = 6
    for ($i = 1; $i -le $steps; $i++) {
        $x = [int]($fromX + ($toX - $fromX) * $i / $steps)
        [void](Send-TestMouse -Window $top -Target $top -X $x -Y $y -Action move -HoldMs 0)
        Start-Sleep -Milliseconds 60
    }
    Start-Sleep -Milliseconds 400
}

# Whether pane window $q shows screen point ($x, $y): inside its rect and,
# when it has a region, inside that. -NegativeControl ignores the region.
function Test-Shows($q, [int]$x, [int]$y) {
    if ($x -lt $q.Left -or $x -ge $q.Right -or $y -lt $q.Top -or $y -ge $q.Bottom) { return $false }
    if ($NegativeControl) { return $true }
    $hits = Get-TestWindowRegionHits -Window ([IntPtr]$q.Hwnd) -Points @(($x - $q.Left), ($y - $q.Top))
    if ($null -eq $hits) { return $true }
    return [bool]$hits[0]
}

# The face's visual in the window's tree (T2777, -Tree) from line $from on.
function Get-FaceVisual([int]$from) {
    $lines = @(Get-Content -Path $script:errlog -ErrorAction SilentlyContinue)
    $o = [pscustomobject]@{ Shown = 0; Hidden = 0; Failed = 0 }
    for ($i = $from; $i -lt $lines.Count; $i++) {
        if ($lines[$i] -match 'strip face visual shown') { $o.Shown++ }
        elseif ($lines[$i] -match 'strip face visual hidden') { $o.Hidden++ }
        elseif ($lines[$i] -match 'strip face visual failed|strip face moved to its popup') { $o.Failed++ }
    }
    return $o
}
function Get-LogLength { return @(Get-Content -Path $script:errlog -ErrorAction SilentlyContinue).Count }
# The `stack unfold carried content_alpha=N card=L,W live=0|1 frame=0|1
# resizes=N` oracle lines (T2458) from line $from on.
function Get-Opening([int]$from) {
    $lines = @(Get-Content -Path $script:errlog -ErrorAction SilentlyContinue)
    $out = @()
    for ($i = $from; $i -lt $lines.Count; $i++) {
        if ($lines[$i] -match 'stack unfold carried content_alpha=(\d+) card=(-?\d+),(\d+) live=(\d) frame=(\d) resizes=(\d+)') {
            $out += [pscustomobject]@{ Alpha = [int]$Matches[1]; Left = [int]$Matches[2]; Width = [int]$Matches[3]; Live = [int]$Matches[4]; Frame = [int]$Matches[5]; Resizes = [int]$Matches[6] }
        }
    }
    return $out
}
# The renderer's `exact snapshot landed drawn=CxR want=CxR` oracle lines
# (T4017): the grid each carried frame was drawn with, and its size's.
function Get-Exact([int]$from) {
    $lines = @(Get-Content -Path $script:errlog -ErrorAction SilentlyContinue)
    $out = @()
    for ($i = $from; $i -lt $lines.Count; $i++) {
        if ($lines[$i] -match 'exact snapshot landed drawn=(\d+)x(\d+) want=(\d+)x(\d+)') {
            $out += [pscustomobject]@{ DC = [int]$Matches[1]; DR = [int]$Matches[2]; WC = [int]$Matches[3]; WR = [int]$Matches[4] }
        }
    }
    return $out
}
# The `stack unfold landed resizes=N live=0|1` oracle lines (T2458).
function Get-Landed([int]$from) {
    $lines = @(Get-Content -Path $script:errlog -ErrorAction SilentlyContinue)
    $out = @()
    for ($i = $from; $i -lt $lines.Count; $i++) {
        if ($lines[$i] -match 'stack unfold landed resizes=(\d+) live=(\d)') {
            $out += [pscustomobject]@{ Resizes = [int]$Matches[1]; Live = [int]$Matches[2] }
        }
    }
    return $out
}

# -----------------------------------------------------------------------------

$savedLocalAppData = $env:LOCALAPPDATA
$savedAgentBin = $env:GHOSTTY_LOCAL_AGENT_BIN
$savedPipe = $env:GHOZTTY_PIPE_SUFFIX
$savedSlide = $env:GHOZTTY_STACK_SLIDE_MS
# -GridControl (T4017): the debug build takes the first frame drawn at the
# opening size whatever grid it holds, as before T4017. U5 MUST fail.
$savedGrid = $env:GHOZTTY_TEST_EXACT_ANY_GRID
if ($GridControl) { $env:GHOZTTY_TEST_EXACT_ANY_GRID = '1' }
# -HoldControl (T4385): every gliding card held at the size it slid from, as
# before T4385. U6 MUST fail.
$savedHold = $env:GHOZTTY_TEST_GLIDE_HOLD_FROM
if ($HoldControl) { $env:GHOZTTY_TEST_GLIDE_HOLD_FROM = '1' }
$env:GHOZTTY_PIPE_SUFFIX = "-stackunfold$PID"
$env:GHOZTTY_STACK_SLIDE_MS = "$slideMs"
# -Tree (T2777): the composition pane tree, restored on the way out.
$treeKnobs = @('GHOZTTY_COMP_PRESENT', 'GHOZTTY_COMP_CHROME', 'GHOZTTY_COMP_PANE_TREE')
$savedTree = @{}
foreach ($k in $treeKnobs) { $savedTree[$k] = [Environment]::GetEnvironmentVariable($k) }
if ($Tree) { foreach ($k in $treeKnobs) { [Environment]::SetEnvironmentVariable($k, '1') } }

Stop-RepoInstances
New-Item -ItemType Directory -Force $root | Out-Null
$tmp = Join-Path $root 'app'
New-Item -ItemType Directory -Force (Get-GhozttyAgentStateDir -Root $tmp) | Out-Null
$env:LOCALAPPDATA = $tmp
$env:GHOSTTY_LOCAL_AGENT_BIN = $agent

Reset-TestBody
Start-TestForegroundWatch
$td = New-TestDesktop -Interactive:$Interactive

try {
    Assert (Test-Path $exe) 'ghoztty exe exists in zig-out'
    Assert (Test-Path $agent) 'ghoztty-agent exe exists in zig-out'
    [void](Assert-GhozttyIsolatedBuild -Exe $exe)
    if ($HoldControl) {
        Say 'HOLD CONTROL: every gliding card is held at the size it slid from - U6 MUST fail'
    }
    if ($GridControl) {
        Say 'GRID CONTROL: an opening card carries the first frame at its size, reflowed or not - U5 MUST fail'
    }
    if ($NegativeControl) {
        Say 'NEGATIVE CONTROL: U2 is judged by the pane windows alone (regions ignored) - this run MUST fail'
    }

    # ---- setup: P | s1 | s2, then fold s2 ------------------------------------
    Say "== setup: P | s1 | s2, 1500 DIP wide, slide $slideMs ms"
    $app = Start-App
    $top = Wait-TestWindow -ProcessId $app.Pid -Class 'GhozttyWindow'
    Start-Sleep -Milliseconds 800
    $dpi = [int](Get-TestWindowDpi -Window $top)
    if ($dpi -le 0) { $dpi = 96 }
    $scale = $dpi / 96.0
    [void](Set-TestWindowPos -Window $top -X 0 -Y 0 -Width (Get-TestChromeDip -Dip 1500 -Scale $scale) -Height (Get-TestChromeDip -Dip 700 -Scale $scale))
    Start-Sleep -Seconds 2
    & $exe +split --direction=right --name=s1 | Out-Null
    Start-Sleep -Milliseconds 800
    & $exe +split --pane=s1 --direction=right --name=s2 | Out-Null
    $c3 = @(Wait-Shown $top 3)
    if ($c3.Count -ne 3) { Write-TestAssertedNothing -Reason "three columns never came up (got $($c3.Count))" }
    # T4017: s2 runs a program, off its prompt, so its resizes take the IO
    # thread's debounce - the film's case, where the carried frame kept the
    # fold-time wrap. A pane at its prompt reflows at once and hid it.
    & $exe +send-keys --target=s2 'ping -n 600 127.0.0.1' Enter | Out-Null
    # Wait until ping is actually running (its replies are on screen), not a
    # fixed 1.5 s: the case needs s2 off its prompt before the fold.
    $pingDeadline = (Get-Date).AddSeconds(15)
    do {
        Start-Sleep -Milliseconds 200
        $s2Text = (& $exe +read --name=s2 --lines=10 2>$null | Out-String)
    } until ($s2Text -match 'Reply from|Pinging' -or (Get-Date) -gt $pingDeadline)
    Start-Sleep -Milliseconds 600
    $c3 = @(Get-VisiblePanes $top)
    Say ("      dpi {0}; columns: {1}" -f $dpi, (Format-Cols $c3))
    $s2 = $c3[2]
    $x0 = [int](($c3[0].Right + $c3[1].Left) / 2)
    $y = [int](($c3[0].Top + $c3[0].Bottom) / 2)
    # T2295: the fold point is where s1 and s2 stop fitting at their minimums
    # (225 DIP since T2284) - the row less two minimums and a gutter. The old
    # 1000/1500 of the row left both above 225 DIP, so nothing folded. Derived
    # from the minimum, as stack-fold-slide.ps1 does, not as a row fraction.
    $minDip = 225
    $gutter = $c3[1].Left - $c3[0].Right
    $foldAt = $c3[2].Right - 2 * (Get-TestChromeDip -Dip $minDip -Scale $scale) - $gutter
    $xFold = [int]($foldAt + (Get-TestChromeDip -Dip 100 -Scale $scale))

    Say '== fold s2: drag the root divider past the fold point and release'
    [void](Send-TestMouse -Window $top -Target $top -X $x0 -Y $y -Action down -HoldMs 0)
    Start-Sleep -Milliseconds 150
    Move-To $top $x0 $xFold $y
    [void](Send-TestMouse -Window $top -Target $top -X $xFold -Y $y -Action up -HoldMs 0)
    Start-Sleep -Milliseconds ($slideMs + 800)
    $folded = @(Get-Panes $top)
    Say ("      folded: {0}" -f (Format-Cols $folded))
    $me = @($folded | Where-Object { $_.Hwnd -eq $s2.Hwnd })
    if ($me.Count -ne 1 -or $me[0].Visible -or @($folded | Where-Object Visible).Count -ne 2) {
        Write-TestAssertedNothing -Reason 's2 never folded into a strip (two on show, s2 hidden)'
    }
    $p = $me[0]
    $startLeft = $p.Left

    # ---- the click on s2's strip, then sample until the motion is over ------
    Say '== click s2''s strip and watch'
    $minStrip = [int][math]::Floor(8 * $scale)
    $logClick = Get-LogLength
    [void](Send-TestMouse -Window $top -X ($p.Left + [int]($minStrip / 2)) -Y $y)
    $samples = New-Object System.Collections.Generic.List[object]
    $sw = [Diagnostics.Stopwatch]::StartNew()
    while ($sw.ElapsedMilliseconds -lt ($slideMs + 1200)) {
        $snap = @(Get-Panes $top)
        # Judge the cover NOW, while the regions are the ones of this frame.
        $mine = @($snap | Where-Object { $_.Hwnd -eq $p.Hwnd })
        $covered = $null
        if ($mine.Count -eq 1 -and $mine[0].Visible) {
            $px = $mine[0].Left + (Get-TestChromeDip -Dip 4 -Scale $scale)
            $covered = @($snap | Where-Object { $_.Hwnd -ne $p.Hwnd -and $_.Visible -and (Test-Shows $_ $px $y) }).Count -gt 0
        }
        $faces = @(Get-TestWindows -ProcessId $app.Pid -Class 'GhozttyStripFace' | Where-Object Visible).Count
        $samples.Add([pscustomobject]@{ Ms = $sw.ElapsedMilliseconds; Panes = $snap; Covered = $covered; Faces = $faces })
        Start-Sleep -Milliseconds 15
    }
    Start-Sleep -Milliseconds 300
    $after = @(Get-Panes $top)
    $meAfter = @($after | Where-Object { $_.Hwnd -eq $p.Hwnd })
    $endLeft = if ($meAfter.Count -eq 1) { $meAfter[0].Left } else { $startLeft }
    Say ("      {0} samples; s2 went {1} -> {2}; settled: {3}" -f $samples.Count, $startLeft, $endLeft, (Format-Cols $after))

    # ---- U1: it slid --------------------------------------------------------
    $lo = [math]::Min($startLeft, $endLeft)
    $hi = [math]::Max($startLeft, $endLeft)
    $between = @{}
    $judged = 0
    $coveredAt = @()
    foreach ($s in $samples) {
        $q = @($s.Panes | Where-Object { $_.Hwnd -eq $p.Hwnd })
        if ($q.Count -ne 1 -or -not $q[0].Visible) { continue }
        if ($q[0].Left -le $lo -or $q[0].Left -ge $hi) { continue }
        $between[[int]$q[0].Left] = $true
        $judged++
        if ($s.Covered) { $coveredAt += "$($s.Ms)ms@$($q[0].Left)" }
    }
    # Carried (T2458): the card is the face, drawn where the oracle says.
    $opening = @(Get-Opening $logClick)
    $landed = @(Get-Landed $logClick)
    $carriedMode = $opening.Count -ge 2 -and -not $NegativeControl
    $openAt = @($opening | Where-Object { $_.Left -gt $lo -and $_.Left -lt $hi } | ForEach-Object Left)
    foreach ($l in $openAt) { $between[[int]$l] = $true }
    Say ("      positions strictly between: {0} ({1} carried frames)" -f (($between.Keys | Sort-Object) -join ', '), $opening.Count)
    Assert ($hi - $lo -gt (Get-TestChromeDip -Dip 40 -Scale $scale)) "U1: s2 moves a real distance ($lo..$hi px)"
    Assert ($between.Count -ge 2) "U1: s2's card is seen at $($between.Count) positions on the way (need 2+; $($openAt.Count) carried): it slides"

    # ---- U2: nothing covers it on the way -----------------------------------
    if ($coveredAt.Count -gt 0) { Say ("      covered at: {0}" -f ($coveredAt -join ', ')) }
    if ($carriedMode) {
        # The face is a popup above every pane window: nothing can cover it.
        $faceSeen = @($samples | Where-Object { $_.Faces -gt 0 }).Count
        if ($Tree) {
            # In the tree the face is a visual in the layer over every pane's.
            $fv = Get-FaceVisual $logClick
            Say ("      face visual: shown {0}, hidden {1}, failed {2}; popup on show in {3} samples" -f $fv.Shown, $fv.Hidden, $fv.Failed, $faceSeen)
            Assert ($fv.Shown -ge 1 -and $fv.Failed -eq 0 -and $faceSeen -eq 0) "U2: carried, s2's card is drawn by its face in the window's tree ($($fv.Shown) up, $($fv.Failed) fell back), over every pane visual, never on its popup ($faceSeen samples)"
            Assert ($fv.Shown -eq $fv.Hidden) "U2: the face's visual is down once s2 has landed (up $($fv.Shown), down $($fv.Hidden))"
        } else {
            Assert ($faceSeen -ge 2) "U2: carried, s2's card is drawn by its face on $faceSeen samples (need 2+), which no pane window can cover"
        }
        Assert ($coveredAt.Count -eq 0) "U2: no other pane covers s2's leading edge in any of $judged live mid-slide samples ($($coveredAt.Count) covered)"
    } else {
        Assert ($judged -ge 2) "U2: precondition - $judged mid-slide samples to judge (need 2+)"
        Assert ($judged -ge 2 -and $coveredAt.Count -eq 0) "U2: no other pane covers s2's leading edge in any of $judged mid-slide samples ($($coveredAt.Count) covered)"
    }

    # ---- U4: presized and carried, never resized on the way (T2458) ---------
    if (-not $NegativeControl) {
        Say ("      opening carried: {0}" -f (($opening | ForEach-Object { '{0}@{1}{2}' -f $_.Alpha, $_.Width, $(if ($_.Frame) { '' } else { '-' }) }) -join ' > '))
        $openLive = @($opening | Where-Object { $_.Live -eq 1 }).Count
        $early = @($opening | Where-Object { $_.Frame -eq 0 -and $_.Alpha -gt 0 }).Count
        $withFrame = @($opening | Where-Object { $_.Frame -eq 1 }).Count
        $openFall = 0
        for ($i = 1; $i -lt $opening.Count; $i++) { $openFall = [math]::Max($openFall, $opening[$i - 1].Alpha - $opening[$i].Alpha) }
        $openResized = @($opening | Where-Object { $_.Resizes -ne 0 }).Count
        Assert ($opening.Count -ge 2 -and $openLive -eq 0) "U4: s2's live window is off show on every carried frame ($openLive of $($opening.Count))"
        Assert ($early -eq 0 -and $withFrame -ge 1) "U4: no content before the frame at the new size lands ($early early), and it lands ($withFrame frames carry it)"
        Assert ($opening.Count -ge 2 -and $openFall -eq 0) "U4: the carried content's strength never falls (largest fall $openFall)"
        Assert ($openResized -eq 0) "U4: s2's terminal is resized 0 times once the motion has started ($openResized frames saw a resize)"
        $land = if ($landed.Count -gt 0) { $landed[-1] } else { $null }
        $landSays = if ($land) { "resizes=$($land.Resizes) live=$($land.Live)" } else { 'no landed line' }
        Assert ($null -ne $land -and $land.Resizes -eq 0 -and $land.Live -eq 1) "U4: s2 lands a live pane with 0 resizes since the motion started ($landSays)"
    }

    # ---- U5: the carried frame is drawn with its new grid (T4017) ----------
    # s2 is off its prompt, so its presize takes the debounced pace; the
    # frame its card carries must still show the text reflowed to the size
    # it was drawn at, or the text re-wraps after the glide lands.
    $exactLines = @(Get-Exact $logClick)
    $debounced = @(Get-Content -Path $script:errlog -ErrorAction SilentlyContinue | Select-Object -Skip $logClick | Where-Object { $_ -match 'resize pace=debounce' }).Count
    $exactSays = ($exactLines | ForEach-Object { '{0}x{1}/{2}x{3}' -f $_.DC, $_.DR, $_.WC, $_.WR }) -join ' '
    Say ("      exact frames landed (drawn/want): {0}; debounced resizes: {1}" -f $(if ($exactSays) { $exactSays } else { 'none' }), $debounced)
    Assert ($debounced -ge 1) "U5: a busy pane took the debounced resize pace on the unfold ($debounced lines) - the case under test"
    $stale = @($exactLines | Where-Object { $_.DC -ne $_.WC -or $_.DR -ne $_.WR })
    Assert ($exactLines.Count -ge 1 -and $stale.Count -eq 0) "U5: every carried frame that landed shows its grid reflowed to its size ($($stale.Count) of $($exactLines.Count) stale: $exactSays)"

    # ---- U6: a neighbour that grows glides at its final size (T4385) -------
    # Mac holds a gliding card's content at the larger of its start and end
    # sizes, so a pane that widens takes its new width as the glide STARTS
    # and lands with nothing left to re-wrap. Held at its old width, it was
    # resized only when the glide landed - the same moment s2 goes live - and
    # its text re-wrapped after the motion (the 4K film's 100-200 ms). Judged
    # on time, since a neighbour may widen in place: the first sample at its
    # final width comes at least a quarter of the slide before s2 lands live.
    $grew = @()
    foreach ($q0 in @($folded | Where-Object { $_.Visible -and $_.Hwnd -ne $p.Hwnd })) {
        $q1 = @($after | Where-Object { $_.Hwnd -eq $q0.Hwnd -and $_.Visible })
        if ($q1.Count -ne 1) { continue }
        $w0 = $q0.Right - $q0.Left
        $w1 = $q1[0].Right - $q1[0].Left
        if ($w1 -gt $w0 + 2) { $grew += [pscustomobject]@{ Hwnd = $q0.Hwnd; W0 = $w0; W1 = $w1 } }
    }
    $liveAt = $null
    foreach ($s in $samples) {
        if (@($s.Panes | Where-Object { $_.Hwnd -eq $p.Hwnd -and $_.Visible }).Count -eq 1) { $liveAt = $s.Ms; break }
    }
    $margin = [int]($slideMs / 4)
    $late = @()
    $growSays = @()
    foreach ($g in $grew) {
        $at = $null
        foreach ($s in $samples) {
            $q = @($s.Panes | Where-Object { $_.Hwnd -eq $g.Hwnd -and $_.Visible })
            if ($q.Count -eq 1 -and ($q[0].Right - $q[0].Left) -ge $g.W1 - 2) { $at = $s.Ms; break }
        }
        $growSays += ('{0}->{1} at {2}ms' -f $g.W0, $g.W1, $(if ($null -ne $at) { $at } else { 'never' }))
        if ($null -eq $at -or $null -eq $liveAt -or $at -gt $liveAt - $margin) { $late += $g }
    }
    Say ("      growing neighbours: {0}; s2 live at {1}ms; margin {2}ms" -f ($growSays -join ', '), $(if ($null -ne $liveAt) { $liveAt } else { 'never' }), $margin)
    Assert ($grew.Count -ge 1) "U6: precondition - a neighbour widens on the unfold ($($grew.Count))"
    Assert ($null -ne $liveAt) "U6: precondition - s2 is seen landing live"
    Assert ($grew.Count -ge 1 -and $late.Count -eq 0) "U6: every growing neighbour takes its final width as the glide starts, $margin ms+ before s2 lands - nothing re-wraps after the motion ($($late.Count) of $($grew.Count) late: $($growSays -join ', '))"

    # ---- U3: settled --------------------------------------------------------
    $shown = @($after | Where-Object Visible)
    Assert ($shown.Count -eq 3) "U3: three on show after the unfold ($($shown.Count))"
    Assert ($meAfter.Count -eq 1 -and $meAfter[0].Visible) 'U3: s2 is on show'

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
    foreach ($k in $treeKnobs) { [Environment]::SetEnvironmentVariable($k, $savedTree[$k]) }
    if ($null -ne $savedSlide) { $env:GHOZTTY_STACK_SLIDE_MS = $savedSlide }
    else { Remove-Item env:GHOZTTY_STACK_SLIDE_MS -ErrorAction SilentlyContinue }
    if ($null -ne $savedGrid) { $env:GHOZTTY_TEST_EXACT_ANY_GRID = $savedGrid }
    else { Remove-Item env:GHOZTTY_TEST_EXACT_ANY_GRID -ErrorAction SilentlyContinue }
    if ($null -ne $savedHold) { $env:GHOZTTY_TEST_GLIDE_HOLD_FROM = $savedHold }
    else { Remove-Item env:GHOZTTY_TEST_GLIDE_HOLD_FROM -ErrorAction SilentlyContinue }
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

if ($script:fail -eq 0 -and -not $NegativeControl -and -not $GridControl -and -not $HoldControl -and $PaneStyle -eq 'flat') {
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $repo 'scripts\guard-due.ps1') `
        update -Guard pane-stack-unfold -Repo $repo 2>&1 | ForEach-Object { Say "  $_" }
}

Say ''
Write-TestVerdict -Label 'T2187 PANE STACK UNFOLD' -Pass $script:pass -Fail $script:fail
