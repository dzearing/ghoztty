# T4277 acceptance: a pane dragged by its header onto ANOTHER pane's header
# becomes a tab there (Mac 165beb1d47, `PaneDropTarget.tab`).
#
# THE GAP. Before T4277 a header was part of its pane to a drop: releasing a
# dragged pane on another pane's header split or swapped with it (the header
# sits in the window's top edge band, so it even spanned the pane across the
# whole window). Mac makes it a tab of that place, which is the main way tabs
# get made there.
#
# ORACLE. Geometry and IDENTITY, not pixels. Every terminal pane is a child
# HWND. A tab behind the one on show stays mounted at the place's frame but
# hidden (T4303), so "it became a tab" is: ONE terminal on show, spanning
# both panes' old room, and it is the SAME HWND as the dragged pane - and the
# other pane's HWND still exists, hidden (a tab, not a closed pane). The slot
# (T4315, Mac `PaneHeaderTabSlot`) is painted by the header itself, so it is
# read from the app's `pane header slot settled` line: where the slot and the
# strip's first tab came to rest, in client coordinates - a tab-sized slot in
# the target header's band, and no `GhozttyDropHighlight` caret popup.
#
# The drag is driven by POSTED mouse messages (down / move / up), as every
# GUI script here is: the app runs on a background desktop where injected
# input does not exist, and the drag reads its points out of lparam and holds
# the capture itself, so the posted sequence is the real code path.
#
# Claims, over one app run (two terminals side by side, L | R):
#   B) dragged over its OWN header, a lone pane shows no slot, and a release
#      there changes nothing (Mac: dropped back where it is, nothing happens)
#   A) dragged over R's header it opens a slot the size of L's tab beside R's
#      title (shown as a tab); left of the title the slot moves before it and
#      the title slides right; off the header the slot closes (T4315). Back on
#      the header and released, L becomes a tab of R's place: one terminal
#      on show (L's own HWND) across the whole row, R alive and hidden behind
#      it, and the app logs the tab drop
#
# T4314 then takes the tabs back out, each by ITSELF (Mac 5110ac99e6,
# 673cf8a39f: a tab is a drag source of its own and drags out like any pane):
#   C) a click on either tab of the place puts THAT tab on show - the hidden
#      one included, so a press on it is a click and not only a drag - which
#      also maps each tab's position in the strip to its terminal
#   D) the tab on show, dragged by its tab: over its own place's center no
#      preview (that is where it already is), over its own place's right edge
#      a preview (the place is named by the tab that takes over, Mac
#      `PaneDragSession.heir`), the dragged tab logged dimmed in its strip,
#      and released there it lands beside the place on the right, the other
#      tab on show on the left - a tab of the place it just left
#   E) the tab BEHIND, dragged by its tab out to the place's left edge: the
#      place keeps showing the other tab while it is carried, and released
#      it lands on the left with the other tab on show beside it
#
# T4320 (Mac 165beb1d47 `noteGlide`/`carriedPlaces`): the drop in A GLIDES.
#   G) the app plans a tab-drop glide carrying one place, and L's card - read
#      frame by frame from the debug build's `stack trace place` lines
#      (GHOZTTY_STACK_TRACE), so the oracle does not depend on whether the
#      compositor or the window moves it - starts in R's place (the place L
#      now shows in, carried from where it was drawn), is placed by the
#      glide on two or more frames, and only ever closes on its slot. Before
#      T4320 the drop re-laid the window out at once: no glide was planned
#      and L never left its own spot.
#
# -NegativeControl inverts claim A to "R is still on show beside L" - the
# pre-T4277 behaviour - and MUST fail.
#
# Runs on the BACKGROUND test desktop and never takes the user's foreground -
# asserted at the end. Only touches ghoztty processes running from this
# repo's zig-out*.
#
#   powershell -NoProfile -File test\win32\pane-tab-drop.ps1
param([string]$ExePath, [switch]$NegativeControl, [switch]$Interactive)

. (Join-Path $PSScriptRoot 'lib\CleanSlate.ps1')
$ErrorActionPreference = 'Stop'
$repo = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
$exe = Join-Path $repo 'zig-out\bin\ghoztty.exe'
if (-not (Test-Path $exe)) { $exe = 'D:\git\ghoztty\zig-out\bin\ghoztty.exe' }
if ($ExePath) { $exe = $ExePath }
$env:GHOZTTY_PIPE_SUFFIX = "-ptd$PID"
$errlog = Join-Path $env:TEMP "ghoztty-pane-tab-drop-stderr-$PID.log"
# Claim G reads each frame's card placements from the stack trace (T4320).
$savedTrace = $env:GHOZTTY_STACK_TRACE
$env:GHOZTTY_STACK_TRACE = '1'

. (Join-Path $PSScriptRoot 'lib\BuildMode.ps1')
Assert-GhozttyIsolatedBuild -Exe $exe | Out-Null
. (Join-Path $PSScriptRoot 'lib\TestDesktop.ps1')
. (Join-Path $PSScriptRoot 'lib\TestScore.ps1')

$script:pass = 0
$script:fail = 0
function Assert([bool]$cond, [string]$label) {
    if ($cond) { $script:pass++; Write-Host "PASS  $label" }
    else { $script:fail++; Write-Host "FAIL  $label" -ForegroundColor Red }
}

function Stop-RepoInstances {
    [void](Stop-RepoGhoztty -Exe $exe -SettleMs 800)
}

function Get-Terms([IntPtr]$top) {
    return , @(Get-TestChildWindows -Window $top -Class 'GhozttyTerminal' | ForEach-Object {
            [pscustomobject]@{
                Hwnd = [int64]$_.Hwnd
                Visible = [bool]$_.Visible
                Left = $_.Left; Top = $_.Top
                Width = $_.Width; Height = $_.Height
            }
        } | Sort-Object Left)
}

function Get-Shown([IntPtr]$top) {
    return , @((Get-Terms $top) | Where-Object Visible)
}

function Get-PreviewRect([int]$AppPid) {
    $w = @(Get-TestWindows -ProcessId $AppPid -Class 'GhozttyDropHighlight' | Where-Object Visible)
    if ($w.Count -eq 0) { return $null }
    $p = $w[0]
    [pscustomobject]@{ Left = $p.Left; Top = $p.Top; Width = $p.Width; Height = $p.Height }
}

function Wait-Cond([scriptblock]$Cond, [int]$TimeoutMs = 4000) {
    $deadline = (Get-Date).AddMilliseconds($TimeoutMs)
    do {
        if (& $Cond) { return $true }
        Start-Sleep -Milliseconds 50
    } while ((Get-Date) -lt $deadline)
    return [bool](& $Cond)
}

function Get-LogCount([string]$pattern) {
    if (-not (Test-Path $errlog)) { return 0 }
    return @(Select-String -Path $errlog -Pattern $pattern -ErrorAction SilentlyContinue).Count
}

# The app publishes the pointer a live drag asked for as this window property
# (T1536); non-zero means the press became a drag.
if (-not ('PaneTabDropProp' -as [type])) {
    Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;
public static class PaneTabDropProp {
    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    public static extern IntPtr GetPropW(IntPtr hWnd, string lpString);
}
"@
}
function Get-DragCursorProp([IntPtr]$top) {
    return [int64][PaneTabDropProp]::GetPropW($top, 'GhozttyDragCursor')
}

# The tab strip of the one tabbed header on show, as the app last painted it
# (T4304's oracle line), on screen: the strip's two ends, split into two equal tabs -
# both terminals run the same shell in the same folder, so their titles and
# therefore their tabs are the same width. Null before any strip of two.
function Get-TabCenters {
    if (-not (Test-Path $errlog)) { return $null }
    $m = @(Select-String -Path $errlog -Pattern 'pane header tabs n=2 first_left=(-?\d+) last_right=(-?\d+)' -ErrorAction SilentlyContinue)
    if ($m.Count -eq 0) { return $null }
    $g = $m[$m.Count - 1].Matches[0].Groups
    # The log is in client coordinates; every point here is a screen one.
    $ox = (Get-TestWindowRect -Window $top -Client).Left
    $l = [int]$g[1].Value + $ox
    $r = [int]$g[2].Value + $ox
    return , @([int]($l + ($r - $l) / 4), [int]($l + 3 * ($r - $l) / 4))
}

# Where the last header drop slot came to rest (T4315's oracle line), on
# screen: the slot, and the first tab of the strip it slid aside. Null before
# any slot settled.
function Get-SlotSettled {
    if (-not (Test-Path $errlog)) { return $null }
    $m = @(Select-String -Path $errlog -Pattern 'pane header slot settled index=(\d+) tabs=(\d+) slot_left=(-?\d+) slot_right=(-?\d+) slot_top=(-?\d+) slot_bottom=(-?\d+) first_tab_left=(-?\d+) first_tab_right=(-?\d+)' -ErrorAction SilentlyContinue)
    if ($m.Count -eq 0) { return $null }
    $g = $m[$m.Count - 1].Matches[0].Groups
    $c = Get-TestWindowRect -Window $top -Client
    return [pscustomobject]@{
        Count = $m.Count
        Index = [int]$g[1].Value; Tabs = [int]$g[2].Value
        Left = [int]$g[3].Value + $c.Left; Right = [int]$g[4].Value + $c.Left
        Top = [int]$g[5].Value + $c.Top; Bottom = [int]$g[6].Value + $c.Top
        TabLeft = [int]$g[7].Value + $c.Left; TabRight = [int]$g[8].Value + $c.Left
    }
}

# Every `stack trace place` line for pane window $Hwnd from log line $From on:
# where the layout put it (src=grid|slide|held) and its card, client pixels.
function Get-Placements([int64]$Hwnd, [int]$From = 0) {
    if (-not (Test-Path $errlog)) { return , @() }
    $hex = '{0:x}' -f $Hwnd
    $pat = "stack trace place hwnd=$hex grid=\S+ tucked=\w+ src=(\w+) rect=(-?\d+),(-?\d+)\+(\d+)x(\d+) card=(-?\d+|-)"
    return , @(Select-String -Path $errlog -Pattern $pat -ErrorAction SilentlyContinue |
            Where-Object { $_.LineNumber -gt $From } | ForEach-Object {
                $g = $_.Matches[0].Groups
                [pscustomobject]@{
                    Src = $g[1].Value
                    Left = [int]$g[2].Value; Width = [int]$g[4].Value
                    CardLeft = if ($g[6].Value -eq '-') { $null } else { [int]$g[6].Value }
                }
            })
}

function Get-LogLines {
    if (-not (Test-Path $errlog)) { return 0 }
    return @(Get-Content $errlog -ErrorAction SilentlyContinue).Count
}

function Get-SlotSettledCount {
    return Get-LogCount 'pane header slot settled index='
}

# Click the strip at $x on the header band $y: down and up in place, which
# the app reads as a click on that tab.
function Send-TabClick([int]$x, [int]$y) {
    $ok = Send-TestMouse -Window $top -Target $top -X $x -Y $y -Action down
    $ok = (Send-TestMouse -Window $top -Target $top -X $x -Y $y -Action up) -and $ok
    return $ok
}

# Which terminal each tab of the strip is: click each and read which one is
# on show. A hash of tab index (0, 1) -> HWND, plus the centers it used.
function Get-TabMap([int]$hy) {
    $c = Get-TabCenters
    if ($null -eq $c) { return $null }
    $map = @{ Centers = $c }
    foreach ($k in 0, 1) {
        [void](Send-TabClick $c[$k] $hy)
        Start-Sleep -Milliseconds 400  # settle: a tab switch is a show/hide, read once it has landed
        $s = Get-Shown $top
        $map[$k] = if ($s.Count -eq 1) { $s[0].Hwnd } else { 0 }
    }
    return $map
}

Stop-RepoInstances
Remove-Item (Get-GhozttySessionLayoutPath -Root $env:LOCALAPPDATA) -Force -ErrorAction SilentlyContinue
Remove-Item $errlog -ErrorAction SilentlyContinue

Start-TestForegroundWatch
$td = New-TestDesktop -Interactive:$Interactive

try {
    if ($NegativeControl) {
        Write-Host 'NEGATIVE CONTROL: claim A is inverted to "R is still on show beside L" - this run MUST fail'
    }

    $app = Start-OnTestDesktop -Exe $exe -StdErr $errlog -Arguments @(
        '--config-default-files=false', '--macos-pane-style=flat',
        '--session-persistence=false')
    $appPid = [int]$app.Pid
    Start-Sleep -Seconds 3  # settle: a launch that dies does so in its first seconds; checked just below
    if ($app.Process -and $app.Process.HasExited) { Write-TestAssertedNothing -Reason 'GUI died at launch' }
    $top = Wait-TestWindow -ProcessId $appPid -Class 'GhozttyWindow'
    if ($top -eq [IntPtr]::Zero) { Write-TestAssertedNothing -Reason 'top window not found' }
    Set-TestWindowSize -Window $top -Width 1400 -Height 900 | Out-Null
    Start-Sleep -Milliseconds 500  # settle: the resize relays the window before the split lands in it
    & $exe +split --direction=right | Out-Null
    [void](Wait-Cond { (Get-Shown $top).Count -eq 2 } 6000)
    Start-Sleep -Milliseconds 800  # settle: the split's glide ends before the boxes are read
    $before = Get-Shown $top
    if ($before.Count -ne 2) { Write-TestAssertedNothing -Reason "the split put $($before.Count) terminals on show, not two" }
    $L = $before[0]
    $R = $before[1]
    $scale = (Get-TestWindowDpi -Window $top) / 96.0
    $inBand = (Get-TestChromeDip -Dip 8 -Scale $scale)        # 8 DIP above a pane's top is inside its header
    $hy = $L.Top - $inBand
    $gx = $L.Left + (Get-TestChromeDip -Dip 60 -Scale $scale)  # on L's title, clear of the header's buttons
    Write-Host ("      L hwnd={0} at {1},{2} {3}x{4}; R hwnd={5} at {6},{7} {8}x{9}" -f `
            $L.Hwnd, $L.Left, $L.Top, $L.Width, $L.Height, $R.Hwnd, $R.Left, $R.Top, $R.Width, $R.Height)

    # ---------------------------------------------------------------
    # B) over its own header: no slot, and a release changes nothing
    # ---------------------------------------------------------------
    Assert (Send-TestMouse -Window $top -Target $top -X $gx -Y $hy -Action down) 'B: press on L''s header delivered'
    $ownX = $L.Left + [int]($L.Width * 0.45)
    Assert (Send-TestMouse -Window $top -Target $top -X $ownX -Y $hy -Action move) 'B: travel along L''s own header delivered'
    [void](Wait-Cond { (Get-DragCursorProp $top) -ne 0 })
    Assert ((Get-DragCursorProp $top) -ne 0) 'B: the header drag is live'
    Start-Sleep -Milliseconds 400  # settle: an ABSENCE is the claim, so this waits out the time a preview takes to appear
    Assert ($null -eq (Get-PreviewRect $appPid)) 'B: a lone pane over its own header shows no slot'
    Assert ((Get-LogCount 'pane header slot opens') -eq 0) 'B: and its header opens no slot either (T4315)'
    [void](Send-TestMouse -Window $top -Target $top -X $ownX -Y $hy -Action up)
    Start-Sleep -Milliseconds 800  # settle: a no-op release must still be given time to move something, or "nothing moved" proves nothing
    $afterB = Get-Shown $top
    Assert ($afterB.Count -eq 2 -and $afterB[0].Hwnd -eq $L.Hwnd -and $afterB[1].Hwnd -eq $R.Hwnd) 'B: and the release there leaves both panes on show, in place'

    # ---------------------------------------------------------------
    # A) over R's header: a slot, then L becomes a tab of R's place
    # ---------------------------------------------------------------
    $tx = $R.Left + [int]($R.Width * 0.6)
    $dropsAt = Get-LogCount 'pane dropped on a header became a tab'
    Assert (Send-TestMouse -Window $top -Target $top -X $gx -Y $hy -Action down) 'A: press on L''s header delivered'
    Assert (Send-TestMouse -Window $top -Target $top -X ($gx + (Get-TestChromeDip -Dip 40 -Scale $scale)) -Y $hy -Action move) 'A: travel past the threshold delivered'
    Start-Sleep -Milliseconds 250  # settle: the travelled move starts the drag before the jump to the other header, as a hand would
    $settledAt = Get-SlotSettledCount
    Assert (Send-TestMouse -Window $top -Target $top -X $tx -Y $hy -Action move) 'A: move onto R''s header delivered'
    # T4315 (Mac `PaneHeaderTabSlot`): the header ITSELF opens a slot the size
    # of the tab L will be, beside R's title shown as a tab - no caret popup.
    [void](Wait-Cond { (Get-SlotSettledCount) -gt $settledAt } 3000)
    $sl = Get-SlotSettled
    Assert ((Get-SlotSettledCount) -gt $settledAt) 'A: over another pane''s header a slot opens in it and comes to rest'
    Assert ($null -eq (Get-PreviewRect $appPid)) 'A: no caret popup - the header shows the slot'
    if ($sl) {
        Write-Host ("      slot index={0} at {1}..{2} x {3}..{4}; R's title tab {5}..{6}" -f $sl.Index, $sl.Left, $sl.Right, $sl.Top, $sl.Bottom, $sl.TabLeft, $sl.TabRight)
        Assert ($sl.Left -ge $R.Left -and $sl.Right -le ($R.Left + $R.Width)) 'A: the slot is in R''s header, not L''s'
        Assert ($sl.Top -ge ($R.Top - (Get-TestChromeDip -Dip 48 -Scale $scale)) -and $sl.Bottom -le ($R.Top + (Get-TestChromeDip -Dip 4 -Scale $scale))) 'A: the slot lies in the header band, not over the pane''s body'
        $slotW = $sl.Right - $sl.Left
        Assert ($slotW -gt (Get-TestChromeDip -Dip 40 -Scale $scale) -and $slotW -le (Get-TestChromeDip -Dip 201 -Scale $scale)) "A: the slot is a tab's size - glyph, title, dot and close room - not a caret (width $slotW)"
        Assert ($sl.Tabs -eq 1 -and $sl.Index -eq 1 -and $sl.Left -ge $sl.TabRight) 'A: right of R''s title the slot opens AFTER it, R''s title shown as a tab'

        # Left of the title's middle: the slot moves before it, and the title
        # slides right to make the room (0.2s).
        $settledAt = Get-SlotSettledCount
        $lx = $sl.TabLeft + (Get-TestChromeDip -Dip 6 -Scale $scale)
        [void](Send-TestMouse -Window $top -Target $top -X $lx -Y $hy -Action move)
        [void](Wait-Cond { (Get-SlotSettledCount) -gt $settledAt } 3000)
        $s0 = Get-SlotSettled
        Assert ($s0.Count -gt $sl.Count -and $s0.Index -eq 0) 'A: left of the title the slot moves to index 0'
        Assert ($s0.Index -eq 0 -and $s0.TabLeft -ge $s0.Right -and $s0.TabLeft -gt $sl.TabLeft) "A: and R's title slid right to make room ($($sl.TabLeft) -> $($s0.TabLeft))"

        # Off the header into R's body: the slot closes.
        $closedAt = Get-LogCount 'pane header slot closed'
        [void](Send-TestMouse -Window $top -Target $top -X ($R.Left + [int]($R.Width / 2)) -Y ($R.Top + [int]($R.Height / 2)) -Action move)
        [void](Wait-Cond { (Get-LogCount 'pane header slot closed') -gt $closedAt } 3000)
        Assert ((Get-LogCount 'pane header slot closed') -gt $closedAt) 'A: off the header, the slot closes'

        # Back onto the header, right of the title, for the drop.
        $settledAt = Get-SlotSettledCount
        [void](Send-TestMouse -Window $top -Target $top -X $tx -Y $hy -Action move)
        [void](Wait-Cond { (Get-SlotSettledCount) -gt $settledAt } 3000)
    }
    # Where R was laid out before the drop, in client pixels (claim G).
    $rGrid = @((Get-Placements $R.Hwnd) | Where-Object { $_.Src -eq 'grid' })
    $lGrid = @((Get-Placements $L.Hwnd) | Where-Object { $_.Src -eq 'grid' })
    $glidesAt = Get-LogCount 'tab drop glide: cards=\d+ carried=1'
    $dropLine = Get-LogLines
    [void](Send-TestMouse -Window $top -Target $top -X $tx -Y $hy -Action up)
    [void](Wait-Cond { (Get-Shown $top).Count -eq 1 } 4000)
    Start-Sleep -Milliseconds 800  # settle: the place's glide (T4320, about 0.3 s) ends before the box is read
    $all = Get-Terms $top
    $shown = Get-Shown $top
    Write-Host ("      after: {0} terminals, {1} on show" -f $all.Count, $shown.Count)
    if ($NegativeControl) {
        Assert ($shown.Count -eq 2) 'A (inverted): R is still on show beside L'
    } else {
        Assert ($shown.Count -eq 1) 'A: one terminal on show in the place'
        Assert ($shown.Count -ge 1 -and $shown[0].Hwnd -eq $L.Hwnd) 'A: it is L, the dragged pane, on show - the same HWND'
        if ($shown.Count -ge 1) {
            Assert ($shown[0].Width -ge ($L.Width + $R.Width - (Get-TestChromeDip -Dip 40 -Scale $scale))) "A: the place spans both panes' old room (width $($shown[0].Width))"
        }
        $rNow = @($all | Where-Object { $_.Hwnd -eq $R.Hwnd })
        Assert ($all.Count -eq 2 -and $rNow.Count -eq 1) 'A: R is still alive - both terminals exist'
        Assert ($rNow.Count -eq 1 -and -not $rNow[0].Visible) 'A: R is hidden behind L, a tab, not closed'
        Assert ((Get-LogCount 'pane dropped on a header became a tab') -gt $dropsAt) 'A: the app logged the tab drop'

        # -----------------------------------------------------------
        # G) the drop glides, L's card carried from R's place (T4320)
        # -----------------------------------------------------------
        Assert ((Get-LogCount 'tab drop glide: cards=\d+ carried=1') -gt $glidesAt) 'G: the drop planned a glide carrying one place'
        $lAfter = Get-Placements $L.Hwnd $dropLine  # an array already (`return ,`): @() would nest it
        $slid = @($lAfter | Where-Object { $_.Src -eq 'slide' -and $null -ne $_.CardLeft })
        $rLeft = if ($rGrid.Count) { $rGrid[-1].Left } else { $null }
        $lLeft = if ($lGrid.Count) { $lGrid[-1].Left } else { $null }
        $endLeft = if ($lAfter.Count) { $lAfter[-1].Left } else { $null }
        Write-Host ("      G: R was at x={0}, L at x={1}; L's card on the way: {2}; settled at x={3}" -f `
                $rLeft, $lLeft, (($slid | ForEach-Object { $_.CardLeft }) -join ','), $endLeft)
        Assert ($slid.Count -ge 2) "G: the glide placed L's card on $($slid.Count) frames (need 2+): it glides, it does not jump"
        # Frames the compositor stepped are not laid out, so not in the trace:
        # the glide's landing report counts both kinds.
        $land = @(Select-String -Path $errlog -Pattern 'stack glide landing timer laid=(\d+) quiet=(\d+)' -ErrorAction SilentlyContinue |
                Where-Object { $_.LineNumber -gt $dropLine })
        $ticks = if ($land.Count) { [int]$land[0].Matches[0].Groups[1].Value + [int]$land[0].Matches[0].Groups[2].Value } else { 0 }
        Assert ($ticks -ge 3) "G: and the glide landed after $ticks ticks (need 3+), not in one step"
        if ($slid.Count -ge 1 -and $null -ne $rLeft -and $null -ne $lLeft) {
            $mid = [int](($rLeft + $lLeft) / 2)
            Assert ($slid[0].CardLeft -gt $mid) "G: L's card starts in R's place, where the place was drawn (x=$($slid[0].CardLeft), past the midpoint $mid) - not at its own old spot"
        } else {
            Assert $false 'G: R''s and L''s laid-out places before the drop were read from the trace'
        }
        $mono = $true
        for ($i = 1; $i -lt $slid.Count; $i++) { if ($slid[$i].CardLeft -gt $slid[$i - 1].CardLeft) { $mono = $false } }
        Assert ($slid.Count -ge 2 -and $mono) 'G: every frame the card closes on its slot, never back'
        Assert ($null -ne $endLeft -and $null -ne $lLeft -and [math]::Abs($endLeft - $lLeft) -le 2) "G: and it lands at the place's left edge (x=$endLeft)"

        $place = $shown[0]
        $py = $place.Top - $inBand
        $midY = $place.Top + [int]($place.Height / 2)

        # -----------------------------------------------------------
        # C) a click on a tab puts it on show, the hidden one too
        # -----------------------------------------------------------
        [void](Wait-Cond { $null -ne (Get-TabCenters) } 3000)
        $map = Get-TabMap $py
        Assert ($null -ne $map) 'C: the header painted a strip of two tabs'
        if ($map) {
            Write-Host ("      tabs at x={0},{1}: tab0 hwnd={2} tab1 hwnd={3}" -f $map.Centers[0], $map.Centers[1], $map[0], $map[1])
            Assert ($map[0] -ne 0 -and $map[1] -ne 0 -and $map[0] -ne $map[1]) 'C: each tab, clicked, puts a different terminal on show - a click on the tab behind shows it'
            Assert ((@($map[0], $map[1]) -contains $L.Hwnd) -and (@($map[0], $map[1]) -contains $R.Hwnd)) 'C: the two tabs are L and R'
        }

        # -----------------------------------------------------------
        # D) the tab on show drags out of its own place
        # -----------------------------------------------------------
        if ($map -and $map[0] -ne $map[1]) {
            # tab1 was clicked last, so it is on show and tab0 is its heir.
            $S = $map[1]; $H = $map[0]
            $sx = $map.Centers[1]
            $dimAt = Get-LogCount 'dimmed=[0-9A-Fa-f]{8}-'
            $outAt = Get-LogCount 'pane tab drop did not move'
            Assert (Send-TestMouse -Window $top -Target $top -X $sx -Y $py -Action down) 'D: press on the shown tab delivered'
            Assert (Send-TestMouse -Window $top -Target $top -X $sx -Y ($py + (Get-TestChromeDip -Dip 40 -Scale $scale)) -Action move) 'D: travel past the threshold delivered'
            Start-Sleep -Milliseconds 250  # settle: the travelled move starts the drag, as a hand would
            [void](Wait-Cond { (Get-DragCursorProp $top) -ne 0 })
            Assert ((Get-DragCursorProp $top) -ne 0) 'D: the tab drag is live'
            $cx = $place.Left + [int]($place.Width / 2)
            Assert (Send-TestMouse -Window $top -Target $top -X $cx -Y $midY -Action move) 'D: move over its own place''s center delivered'
            Start-Sleep -Milliseconds 400  # settle: an ABSENCE is the claim, so this waits out the time a preview takes to appear
            Assert ($null -eq (Get-PreviewRect $appPid)) 'D: over its own place''s center nothing is previewed'
            [void](Wait-Cond { (Get-LogCount 'dimmed=[0-9A-Fa-f]{8}-') -gt $dimAt } 2000)
            Assert ((Get-LogCount 'dimmed=[0-9A-Fa-f]{8}-') -gt $dimAt) 'D: the dragged tab stays in its strip, painted dimmed'
            $ex = $place.Left + $place.Width - (Get-TestChromeDip -Dip 70 -Scale $scale)
            Assert (Send-TestMouse -Window $top -Target $top -X $ex -Y $midY -Action move) 'D: move to its own place''s right edge delivered'
            [void](Wait-Cond { $null -ne (Get-PreviewRect $appPid) } 3000)
            $pv = Get-PreviewRect $appPid
            Assert ($null -ne $pv) 'D: at its own place''s edge a split is previewed (the place is the other tab''s now)'
            if ($pv) {
                Write-Host ("      preview at {0},{1} {2}x{3}" -f $pv.Left, $pv.Top, $pv.Width, $pv.Height)
                Assert ($pv.Left -ge ($place.Left + [int]($place.Width / 3))) 'D: the preview is on the place''s right side'
            }
            [void](Send-TestMouse -Window $top -Target $top -X $ex -Y $midY -Action up)
            [void](Wait-Cond { (Get-Shown $top).Count -eq 2 } 4000)
            Start-Sleep -Milliseconds 500  # settle: the split's glide ends before the boxes are read
            $d = Get-Shown $top
            Write-Host ("      after D: {0} on show: {1}" -f $d.Count, (($d | ForEach-Object { "$($_.Hwnd)@$($_.Left)" }) -join ' '))
            Assert ($d.Count -eq 2) 'D: two terminals on show'
            Assert ($d.Count -eq 2 -and $d[1].Hwnd -eq $S -and $d[0].Hwnd -eq $H) 'D: the dragged tab is on the right, the tab it left on show on the left'
            Assert ((Get-Terms $top).Count -eq 2) 'D: nothing closed'
            Assert ((Get-LogCount 'pane tab drop did not move') -eq $outAt) 'D: the drop moved (no tab marks restored)'

            # -------------------------------------------------------
            # E) the tab behind drags out by itself
            # -------------------------------------------------------
            # Make the two a place again: the right pane's header onto the
            # left pane's, as A did. The dropped pane is on show.
            if ($d.Count -eq 2) {
                $LL = $d[0]; $RR = $d[1]
                $ry = $RR.Top - $inBand
                $rgx = $RR.Left + (Get-TestChromeDip -Dip 60 -Scale $scale)
                [void](Send-TestMouse -Window $top -Target $top -X $rgx -Y $ry -Action down)
                [void](Send-TestMouse -Window $top -Target $top -X ($rgx + (Get-TestChromeDip -Dip 40 -Scale $scale)) -Y $ry -Action move)
                Start-Sleep -Milliseconds 250  # settle: the travelled move starts the drag
                [void](Send-TestMouse -Window $top -Target $top -X ($LL.Left + [int]($LL.Width * 0.6)) -Y ($LL.Top - $inBand) -Action move)
                Start-Sleep -Milliseconds 300  # settle: the header target resolves before the release
                [void](Send-TestMouse -Window $top -Target $top -X ($LL.Left + [int]($LL.Width * 0.6)) -Y ($LL.Top - $inBand) -Action up)
                [void](Wait-Cond { (Get-Shown $top).Count -eq 1 } 4000)
                Start-Sleep -Milliseconds 600  # settle: the place's glide ends and the strip repaints
                $again = Get-Shown $top
                Assert ($again.Count -eq 1) 'E: the two are one place again'
                if ($again.Count -eq 1) {
                    $place = $again[0]
                    $py = $place.Top - $inBand
                    $midY = $place.Top + [int]($place.Height / 2)
                    $map2 = Get-TabMap $py
                    if ($map2 -and $map2[0] -ne $map2[1] -and $map2[0] -ne 0 -and $map2[1] -ne 0) {
                        # tab1 is on show; drag tab0, the hidden one.
                        $vis = $map2[1]; $hid = $map2[0]
                        $hx = $map2.Centers[0]
                        $dimAt = Get-LogCount 'dimmed=[0-9A-Fa-f]{8}-'
                        Assert (Send-TestMouse -Window $top -Target $top -X $hx -Y $py -Action down) 'E: press on the hidden tab delivered'
                        Assert (Send-TestMouse -Window $top -Target $top -X $hx -Y ($py + (Get-TestChromeDip -Dip 40 -Scale $scale)) -Action move) 'E: travel past the threshold delivered'
                        Start-Sleep -Milliseconds 250  # settle: the travelled move starts the drag
                        [void](Wait-Cond { (Get-DragCursorProp $top) -ne 0 })
                        Assert ((Get-DragCursorProp $top) -ne 0) 'E: a press on the hidden tab starts a drag'
                        $s2 = Get-Shown $top
                        Assert ($s2.Count -eq 1 -and $s2[0].Hwnd -eq $vis) 'E: while it is carried, the place still shows the other tab'
                        [void](Wait-Cond { (Get-LogCount 'dimmed=[0-9A-Fa-f]{8}-') -gt $dimAt } 2000)
                        Assert ((Get-LogCount 'dimmed=[0-9A-Fa-f]{8}-') -gt $dimAt) 'E: the hidden tab, carried, is painted dimmed in its strip'
                        $lx = $place.Left + (Get-TestChromeDip -Dip 70 -Scale $scale)
                        [void](Send-TestMouse -Window $top -Target $top -X $lx -Y $midY -Action move)
                        [void](Wait-Cond { $null -ne (Get-PreviewRect $appPid) } 3000)
                        Assert ($null -ne (Get-PreviewRect $appPid)) 'E: at the place''s left edge a split is previewed'
                        [void](Send-TestMouse -Window $top -Target $top -X $lx -Y $midY -Action up)
                        [void](Wait-Cond { (Get-Shown $top).Count -eq 2 } 4000)
                        Start-Sleep -Milliseconds 500  # settle: the split's glide ends before the boxes are read
                        $e = Get-Shown $top
                        Write-Host ("      after E: {0} on show: {1}" -f $e.Count, (($e | ForEach-Object { "$($_.Hwnd)@$($_.Left)" }) -join ' '))
                        Assert ($e.Count -eq 2 -and $e[0].Hwnd -eq $hid -and $e[1].Hwnd -eq $vis) 'E: the hidden tab lands on the left, the other on show beside it'
                    } else {
                        Assert $false 'E: the re-made place has a strip of two tabs, each a different terminal'
                    }
                }
            }
        }
    }

    Complete-TestBody
} finally {
    if ($td) { Remove-TestDesktop -Desktop $td }
    Stop-RepoInstances
    if ($null -ne $savedTrace) { $env:GHOZTTY_STACK_TRACE = $savedTrace }
    else { Remove-Item env:GHOZTTY_STACK_TRACE -ErrorAction SilentlyContinue }
}

$fgSeen = @(Stop-TestForegroundWatch)
Write-Host "foreground pids seen on the interactive desktop: $($fgSeen -join ' ')"
$launched = @(Get-TestLaunchedPids)
$leaked = @($fgSeen | Where-Object { $launched -contains $_ })
Assert ($fgSeen.Count -gt 0) 'the foreground watcher actually sampled (negative control)'
Assert ($leaked.Count -eq 0) 'no test-desktop app ever became foreground on the interactive desktop'

if ($script:fail -eq 0 -and -not $NegativeControl) {
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $repo 'scripts\guard-due.ps1') `
        update -Guard pane-tab-drop -Repo $repo 2>&1 | ForEach-Object { "  $_" }
}

Write-Host ''
Write-TestVerdict -Label 'T4277/T4314 PANE TAB DROP' -Pass $script:pass -Fail $script:fail
