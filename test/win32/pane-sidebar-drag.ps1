# @parallel-unsafe - section K carries a stashed pane into a SECOND window and
# reads its handle there; beside other workers that window's relayout lags the
# read (red in the T4314 sweep, green alone: 136 assertions).
# T1844 acceptance: panes drag INTO and OUT OF the pane sidebar on Windows
# (Mac 597a193cc, docs/design/pane-sidebar.md "Drop resolution"). The sidebar
# is a new drop target (`.stash`) and its rows a new drag source on the one
# pane-drag machinery the rearrange drags already use.
#
# THE DEFECT. T1828 landed the sidebar as a list: a click focuses or restores,
# a row's button stashes or restores. Nothing dragged. A row could not be
# picked up, and the sidebar was not a target, so a pane could not be dragged
# into the stash, out of it into the grid, or into another window's stash.
#
# ORACLE. Pane STATE and IDENTITY, not pixels: `+list --json` says which panes
# are stashed, the child terminal HWNDs say which panes are on screen and in
# which window (the same handle, so the shell came with it), the drop preview
# is a real top-level window (`GhozttyDropHighlight`) whose rect is compared
# against the sidebar column, and the app's own log names the stash index a
# drop landed at. The drags are POSTED mouse messages, as in every rearrange
# script: the press and the first travelled move go to the sidebar (the row
# is the drag source), and once the drag is live the window holds the capture,
# so every later move and the release go to the window in its client space.
#
# Layout: P, then `+split right` s1 and s2 - three panes, the mini rail up.
#   A) dragging s2's rail tile onto the rail STASHES it: the empty "Drop to
#      stash" slot (nothing was stashed) LIGHTS ITSELF - T2358, Mac
#      `PaneSidebarEmptyStashSlot` `isHot`: accent outline and wash, logged as
#      `pane sidebar tray hot=1` - with no preview window over it, and the
#      release stashes s2 with the grid down to two
#   B) with s1 stashed too, dragging s1's tile below s2's REORDERS the stash:
#      s1 lands at index 1, both still stashed
#   C) dragging the last pane on screen onto the sidebar is REFUSED: no
#      preview, the tray does not light, and nothing is stashed. Before it,
#      hovering P's tile tints P (the positive control); once P is picked up
#      every hover is held (`pane hover held=true`) and a hover posted at P's
#      tile mid-drag tints nothing (T2424, Mac 6bd2962eb: nothing hovers
#      mid-drag); the release lets go (`held=false`)
#   D) Escape mid-drag CANCELS a drag that started from the sidebar (no
#      rearrange mode): the preview goes and the pane stays stashed
#
# T2303 (Mac e77422577 / 0a547522d): the sidebar is TWO lists split at the
# tray's hairline, and a row's drag is a LIST drag, held to its own sidebar.
#   E) a stashed tile dragged above the hairline - and released over the GRID,
#      level with the list - comes back out of the tray at that place in the
#      list: the same HWND is back on screen, and the list now reads s2, P
#   F) a grid tile dragged up the list REORDERS THE LIST ONLY: the list reads
#      P, s2 again, and the grid's screen order has not moved
#   G) a tile released over ANOTHER window stays in its own window's list:
#      the pane is still this window's child, and that window is untouched
#
# T2316: the GRAB HANDLE is the drag that still reaches another window's rail
# (`beginGrabHandleDrag` -> `.sidebar_order` / `.stash` with a dest window).
#   H) s1's handle dragged onto window B's list, above B's own tile: the same
#      HWND is now B's child on screen, and B's list reads s1, B's pane
#      (`pane drop joined another window's list index=0`)
#   I) s2's handle dragged onto B's empty tray well: the same HWND is now B's
#      child, stashed (`pane drop stashed into another window index=0`)
#
# T2319: the same motion in the EXPANDED panel. B's toggle opens its panel
# (list s1, B's pane; tray s2), and the rows are scored from the panel's own
# geometry line rather than the rail's tile arithmetic.
#   J) B's pane's row dragged above s1's: the slide opens the gap at 0, the
#      held row follows the pointer up the panel, the release settles it, and
#      B's list reads B's pane, s1 - nothing stashed or restored
#   K) s2's tray row dragged above the first list row: the list opens a gap
#      at 0, the held row follows, and the release brings s2 back on screen at
#      the list's top (`placed in list index=0 restored=true`)
# Mid-drag captures of the panel: t2319-*.png.
#
# T2304 (Mac e77422577 / 543489bca): a drop into the list or a non-empty tray
# is shown by the rows SLIDING to open a gap there, not by a caret - so B and
# D-G assert no preview window, and the app's `pane sidebar drag slide` line
# names the gap (source and target in the list + header + tray sequence). The
# dragged tile IS the tile: `pane sidebar row held top=` follows the pointer
# up and down the rail, and a release logs the glide to where it landed
# (`row settle from=` ... `row settled`). Mid-drag captures of the rail are
# saved as evidence (t2304-*.png).
#
# T2803: the rows making room and the held tile are the COMPOSITOR's. In F,
# mid-drag, the log shows the tree up (`reorder comp on`), the held tile on
# it (`reorder comp held`), the slide declared (`reorder comp slide`) and
# the reorder clock never stepping it (no `reorder clock off frames=`); let
# go, the drag comes off the tree (`reorder comp off slides=N`, N >= 1).
# -ReorderStepped is the control (GHOZTTY_DEBUG_SIDEBAR_REORDER_STEPPED=1):
# nothing on the tree, the clock repaints the slide (frames >= 5).
# T2848: let go, the held tile SETTLES on the tree as well - the lift's fade
# (`reorder comp settle fade`) and the glide to where it landed (`reorder
# comp settle glide`) are each declared, the settle logs `comp=1`, and the
# reorder clock runs for none of F, release included. Stepped, `comp=0` and
# the clock repaints the settle.
#
# Runs on a BACKGROUND desktop (lib\TestDesktop.ps1) and never takes the
# user's foreground - asserted by the foreground watcher, not assumed.
# -NegativeControl expects claim A's release NOT to stash and MUST fail.
#
#   powershell -NoProfile -File test\win32\pane-sidebar-drag.ps1
param(
    [string]$Exe = 'D:\git\ghoztty\zig-out\bin\ghoztty.exe',
    [switch]$NegativeControl,
    [switch]$ReorderStepped,
    [switch]$Interactive
)

$ErrorActionPreference = 'Continue'
$script:failures = 0
$script:passes = 0
$tmp = Join-Path $env:TEMP "ghoztty-t1844-$PID"
New-Item -ItemType Directory -Force $tmp | Out-Null

function Assert($name, $cond) {
    if ($cond) { "  PASS $name"; $script:passes++ } else { "  FAIL $name"; $script:failures++ }
}
. (Join-Path $PSScriptRoot 'lib\CleanSlate.ps1')
. (Join-Path $PSScriptRoot 'lib\Isolation.ps1')
[void](Set-GhozttyTestIsolation -Tag 't1844')
. (Join-Path $PSScriptRoot 'lib\TestDesktop.ps1')
. (Join-Path $PSScriptRoot 'lib\ChromeGeometry.ps1')
Add-Type -AssemblyName System.Drawing

$Cli = [System.IO.Path]::ChangeExtension($Exe, '.com')
if (-not (Test-Path $Cli)) { $Cli = $Exe }

function Invoke-Cli([string]$CliArgs) {
    cmd /c "`"$Cli`" $CliArgs > `"$tmp\out.txt`" 2> `"$tmp\err.txt`"" | Out-Null
    return $LASTEXITCODE
}
function Get-CliOut { (Get-Content "$tmp\out.txt" -Raw -ErrorAction SilentlyContinue) }
function Get-CliErr { (Get-Content "$tmp\err.txt" -Raw -ErrorAction SilentlyContinue) }

# Every leaf object in `+list --json`: anything carrying both `id` and `pid`.
function Get-Leaves {
    [void](Invoke-Cli '+list --json')
    $raw = Get-CliOut
    if ([string]::IsNullOrWhiteSpace($raw)) { return @() }
    $out = New-Object System.Collections.ArrayList
    $walk = $null
    $walk = {
        param($o)
        if ($null -eq $o) { return }
        if ($o -is [System.Array]) { foreach ($x in $o) { & $walk $x }; return }
        if ($o -is [System.Management.Automation.PSCustomObject]) {
            $names = @($o.PSObject.Properties.Name)
            if (($names -contains 'id') -and ($names -contains 'pid')) { [void]$out.Add($o) }
            foreach ($p in $o.PSObject.Properties) { & $walk $p.Value }
        }
    }
    try { & $walk ($raw | ConvertFrom-Json) } catch { return @() }
    return , $out.ToArray()
}
function Test-StashedId([string]$Id) {
    foreach ($l in (Get-Leaves)) {
        if ($l.id -eq $Id -or $l.name -eq $Id) {
            return ($l.PSObject.Properties.Name -contains 'stashed') -and ($l.stashed -eq $true)
        }
    }
    return $false
}
function Wait-Stashed([string]$Id, [bool]$Want, [int]$Ms = 4000) {
    $deadline = (Get-Date).AddMilliseconds($Ms)
    do {
        if ((Test-StashedId $Id) -eq $Want) { return $true }
        Start-Sleep -Milliseconds 200
    } while ((Get-Date) -lt $deadline)
    return $false
}

function Get-Panes($top) { @(Get-TestChildWindows -Window $top -Class 'GhozttyTerminal') }
function Get-VisiblePanes($top) { @(Get-TestChildWindows -Window $top -Class 'GhozttyTerminal' | Where-Object Visible) }
function Get-Sidebar($top) { @(Get-TestChildWindows -Window $top -Class 'GhozttyPaneSidebar') | Select-Object -First 1 }
function Px([double]$Dip) { Get-TestChromeDip -Dip $Dip -Scale $script:scale }
function Test-Child($top, [int64]$Hwnd) {
    foreach ($p in (Get-Panes $top)) { if ([int64]$p.Hwnd -eq $Hwnd) { return $true } }
    return $false
}
function Test-VisibleChild($top, [int64]$Hwnd) {
    foreach ($p in (Get-VisiblePanes $top)) { if ([int64]$p.Hwnd -eq $Hwnd) { return $true } }
    return $false
}

# The rail's tile centers, from pane_sidebar.zig's numbers (layoutMini) - the
# same model pane-sidebar.ps1 scores its clicks with.
function Get-TileCenter($sb, [int]$Index, [int]$GridCount) {
    # T2279/T2311: a tile is a row's pill (Mac's 41 DIP row less its 4 DIP
    # gap), starting the toggle's clearance and a half gap below the toggle.
    $margin = Px 12; $card = Px 52; $btn = Px 28; $group = Px 8
    $half = [math]::Max([int][math]::Round(2 * $script:scale, [MidpointRounding]::AwayFromZero), 1); $gap = 2 * $half; $pill = (Px 41) - $gap
    $inset = [int][math]::Truncate(($card - $btn) / 2)
    $y = $margin + $inset + $btn + $inset + $half
    # T2324: this window's + slot heads the tiles, the header's height - a
    # font metric no arithmetic here has. The app logs the slot's center
    # (`radd=`), which sits half the slot below the header band; every
    # window's rail lays it out alike, so any rail's line will do.
    $line = @(Get-Content $script:errlog -ErrorAction SilentlyContinue | Where-Object { $_ -match 'pane sidebar rows mode=mini .* radd=\d+,(\d+)' }) | Select-Object -Last 1
    if ($line -and $line -match ' radd=\d+,(\d+)') { $y += 2 * ([int]$Matches[1] - ($margin + $inset + $btn + $inset)) }
    for ($i = 0; $i -lt $Index; $i++) {
        $y += $pill + $gap
        if (($i + 1) -eq $GridCount -and $GridCount -gt 0) { $y += $group - $gap }
    }
    return @{ X = $sb.Left + $margin + [int]($card / 2); Y = $sb.Top + $y + [int]($pill / 2) }
}

# The visible drop preview's screen rect, or $null when none is up.
function Get-PreviewRect([int]$AppPid) {
    $w = @(Get-TestWindows -ProcessId $AppPid -Class 'GhozttyDropHighlight' | Where-Object Visible)
    if ($w.Count -eq 0) { return $null }
    $p = $w[0]
    return [pscustomobject]@{ Left = $p.Left; Top = $p.Top; Right = $p.Left + $p.Width; Bottom = $p.Top + $p.Height }
}

# A drag that starts on a sidebar tile: the press and a move past the drag
# threshold go to the SIDEBAR (the row is the source and holds the press);
# from then on the window owns the capture, so the moves go to it, in its
# client space (-Client), wherever on screen they are.
function Start-TileDrag($top, $sb, $from) {
    $ok = Send-TestMouse -Window $top -Target ([IntPtr]$sb.Hwnd) -X $from.X -Y $from.Y -Action down -Client
    $ok = $ok -and (Send-TestMouse -Window $top -Target ([IntPtr]$sb.Hwnd) -X $from.X -Y ($from.Y + (Px 14)) -Action move -Client)
    Start-Sleep -Milliseconds 250
    return $ok
}
function Move-Drag($top, [int]$X, [int]$Y, [string]$Action) {
    return Send-TestMouse -Window $top -Target $top -X $X -Y $Y -Action $Action -Client
}
function Get-LogLines([int]$Skip, [string]$Pattern) {
    return @(Get-Content $script:errlog -ErrorAction SilentlyContinue | Select-Object -Skip $Skip | Where-Object { $_ -match $Pattern })
}
function Get-LogCount { @(Get-Content $script:errlog -ErrorAction SilentlyContinue).Count }
# Wait (bounded) for the app to log $Pattern since line $Skip (T2319): the
# app's own word that a step happened, rather than a guess at how long it takes.
function Wait-LogLine([int]$Skip, [string]$Pattern, [int]$Ms = 3000) {
    $deadline = (Get-Date).AddMilliseconds($Ms)
    do {
        if (@(Get-LogLines $Skip $Pattern).Count -ge 1) { return $true }
        Start-Sleep -Milliseconds 100
    } while ((Get-Date) -lt $deadline)
    return $false
}
# The last held-row top the rail drew since line $Skip (T2304), or $null.
function Get-HeldTop([int]$Skip) {
    $line = Get-LogLines $Skip 'pane sidebar row held top=' | Select-Object -Last 1
    if ($line -and $line -match 'held top=(-?\d+)') { return [int]$Matches[1] }
    return $null
}
# Evidence, not an oracle: the rail as it is drawn right now.
function Save-RailShot($sb, [string]$Name) {
    try {
        $shot = Get-TestWindowPixels -Window ([IntPtr]$sb.Hwnd) -Sync
        $png = Join-Path $env:TEMP $Name
        $shot.Bitmap.Save($png, [System.Drawing.Imaging.ImageFormat]::Png)
        Close-TestWindowPixels -Shot $shot
        "  (the rail mid-drag: $png)"
    } catch { "  (capture failed: $($_.Exception.Message))" }
}
# The sidebar's grid rows in LIST order, from its latest `pane sidebar rows`
# log line (T2303): pane ids, top to bottom. The list is the sidebar's own
# order, which the grid's layout cannot show.
function Get-ListOrder {
    $line = @(Get-Content $script:errlog -ErrorAction SilentlyContinue | Where-Object { $_ -match 'pane sidebar rows ' }) | Select-Object -Last 1
    if (-not $line -or $line -notmatch 'items=(\S*)') { return @() }
    $ids = @()
    foreach ($i in ($Matches[1] -split ';' | Where-Object { $_ })) {
        if ($i -match '^g\d+g@-?\d+,-?\d+#(\S+)$') { $ids += $Matches[1].ToUpperInvariant() }
    }
    return , $ids
}
# A named pane's id, from +list.
function Get-PaneId([string]$Name) {
    foreach ($l in (Get-Leaves)) { if ($l.name -eq $Name) { return ([string]$l.id).ToUpperInvariant() } }
    return $null
}
# The id of the leaf that is neither s1 nor s2 - the first pane, P.
function Get-FirstPaneId {
    foreach ($l in (Get-Leaves)) { if ($l.name -ne 's1' -and $l.name -ne 's2') { return ([string]$l.id).ToUpperInvariant() } }
    return $null
}
# Evidence for a red run: which named panes +list says are stashed.
function Show-State([string]$Label) {
    # Assigned, never piped: Get-Leaves returns a unary-comma array.
    $leaves = Get-Leaves
    $parts = @($leaves | ForEach-Object {
            $st = if (($_.PSObject.Properties.Name -contains 'stashed') -and $_.stashed -eq $true) { 'stashed' } else { 'shown' }
            '{0}={1}' -f $_.name, $st
        })
    $vis = @(Get-TestWindows -ProcessId $script:appPid -Class 'GhozttyWindow' | ForEach-Object {
            $w = $_.Hwnd
            '{0}:[{1}]' -f $w, ((@(Get-VisiblePanes ([IntPtr]$w) | ForEach-Object { $_.Hwnd })) -join ',')
        })
    '  ({0}: {1} | visible {2} | P={3} s1={4} s2={5})' -f $Label, ($parts -join ' '), ($vis -join ' '), $hP, $h1, $h2
}
# The rail whose `pane sidebar rows` line names pane $Id (T2316): two windows
# log rows into one stderr, and a pane id says whose line it is. Its grid ids
# (list order), stashed ids (tray order), and the empty tray's well center in
# rail coordinates ($null while something is stashed).
function Get-RailWith([string]$Id) {
    $line = @(Get-Content $script:errlog -ErrorAction SilentlyContinue | Where-Object { $_ -match 'pane sidebar rows ' -and $_.ToUpperInvariant().Contains("#$Id;") }) | Select-Object -Last 1
    # Mode and Toggle (T2319): which layout drew the line, and the toggle's
    # center; Rows: every shown row's center, in `items=` order (list, then
    # tray), in sidebar coordinates.
    $r = [pscustomobject]@{ List = @(); Tray = @(); Well = $null; Mode = $null; Toggle = $null; Rows = @() }
    if (-not $line) { return $r }
    if ($line -match 'pane sidebar rows mode=(\w+) ') { $r.Mode = $Matches[1] }
    if ($line -match ' toggle=(-?\d+),(-?\d+) ') { $r.Toggle = @{ X = [int]$Matches[1]; Y = [int]$Matches[2] } }
    if ($line -match ' tray=(-?\d+),(-?\d+) ') { $r.Well = @{ X = [int]$Matches[1]; Y = [int]$Matches[2] } }
    if ($line -notmatch 'items=(\S*)') { return $r }
    foreach ($i in ($Matches[1] -split ';' | Where-Object { $_ })) {
        if ($i -match '^g\d+([gs])@(-?\d+),(-?\d+)#(\S+)$') {
            $id = $Matches[4].ToUpperInvariant()
            if ($Matches[1] -eq 'g') { $r.List += $id } else { $r.Tray += $id }
            $r.Rows += [pscustomobject]@{ Id = $id; Sec = $Matches[1]; X = [int]$Matches[2]; Y = [int]$Matches[3] }
        }
    }
    return $r
}
# B's rail once it reads as $Want says (or as it last read, after 3s).
function Wait-Rail([string]$Id, [scriptblock]$Want) {
    $deadline = (Get-Date).AddMilliseconds(3000)
    do {
        $r = Get-RailWith $Id
        if (& $Want $r) { return $r }
        Start-Sleep -Milliseconds 150
    } while ((Get-Date) -lt $deadline)
    return $r
}
# A drag from a pane's GRAB HANDLE (T2316, as pane-grab-handle.ps1 E drives
# one): a move into the pane's top band raises the handle over it, the press
# goes to the handle, and the window carries the moves and the release to
# ($X, $Y) on screen - here, over another window's rail. Returns whether the
# handle came up and every message was delivered; why not in $script:dragNote.
function Invoke-HandleDrag($top, [int64]$PaneHwnd, [int]$X, [int]$Y) {
    $pane = @(Get-VisiblePanes $top | Where-Object { [int64]$_.Hwnd -eq $PaneHwnd }) | Select-Object -First 1
    $script:dragNote = $null
    if ($null -eq $pane) { $script:dragNote = "the pane $PaneHwnd is not on screen in its window"; return $false }
    $mid = $pane.Left + [int]($pane.Width / 2)
    [void](Send-TestMouse -Window $top -Target ([IntPtr]$PaneHwnd) -X ($pane.Left + (Px 100)) -Y ($pane.Top + (Px 10)) -Action move)
    # Wait for the handle to come up over this pane, rather than for a time.
    $h = $null
    $deadline = (Get-Date).AddMilliseconds(3000)
    do {
        $h = @(Get-TestWindows -ProcessId $script:appPid -Class 'GhozttyPaneGrabHandle' | Where-Object {
                $_.Visible -and [math]::Abs(($_.Left + [int]($_.Width / 2)) - $mid) -le 2 -and [math]::Abs($_.Top - $pane.Top) -le 2
            }) | Select-Object -First 1
        if ($null -ne $h) { break }
        Start-Sleep -Milliseconds 100
    } while ((Get-Date) -lt $deadline)
    if ($null -eq $h) { $script:dragNote = "no grab handle came up over pane $PaneHwnd"; return $false }
    $hx = $h.Left + [int]($h.Width / 2); $hy = $h.Top + [int]($h.Height / 2)
    $ok = Send-TestMouse -Window $top -Target ([IntPtr]$h.Hwnd) -X $hx -Y $hy -Action down
    $ok = $ok -and (Send-TestMouse -Window $top -Target $top -X $hx -Y ($hy + (Px 40)) -Action move)
    Start-Sleep -Milliseconds 200  # settle: the travelled move starts the drag before the jump to the target, as a hand's drag would
    $ok = $ok -and (Send-TestMouse -Window $top -Target $top -X $X -Y $Y -Action move)
    Start-Sleep -Milliseconds 400  # settle: a hand dwells over the target before letting go; the drop resolves on the move
    $logAt = Get-LogCount
    $ok = $ok -and (Send-TestMouse -Window $top -Target $top -X $X -Y $Y -Action up)
    # The release is over when the app logs what the drop did.
    $deadline = (Get-Date).AddMilliseconds(4000)
    while (@(Get-LogLines $logAt 'pane drop ').Count -eq 0 -and (Get-Date) -lt $deadline) { Start-Sleep -Milliseconds 100 }
    return $ok
}

. (Join-Path $PSScriptRoot 'lib\Transcript.ps1')
$transcript = New-TestTranscript -Name 't1844'

Start-TestForegroundWatch
$td = New-TestDesktop -Interactive:$Interactive
$launched = @()
$script:reachedEnd = $false
$script:scale = 1.0

& {
try {
    [void](Stop-RepoGhoztty -Exe $Exe -AppOnly -SettleMs 500)
    Assert-GhozttyPrivateEndpoint -Exe $Exe
    # Flat panes, as pane-sidebar.ps1 runs: the tile model assumes the rail's
    # column starts at the client edge.
    $script:errlog = Join-Path $tmp 'app-stderr.log'
    if ($ReorderStepped) { $env:GHOZTTY_DEBUG_SIDEBAR_REORDER_STEPPED = '1' }
    try {
        $app = Start-OnTestDesktop -Exe $Exe -StdErr $script:errlog -Arguments @('--session-persistence=false', '--macos-pane-style=flat', '--macos-pane-header=false')
    } finally {
        Remove-Item Env:GHOZTTY_DEBUG_SIDEBAR_REORDER_STEPPED -ErrorAction SilentlyContinue
    }
    Start-Sleep -Seconds 3
    $top = Wait-TestWindow -ProcessId $app.Pid -Class 'GhozttyWindow'
    $script:appPid = $app.Pid
    if ($top -eq [IntPtr]::Zero) { "  SETUP FAIL: top window not found"; $script:failures++; return }
    Assert "window is NOT enumerable on the interactive desktop" (-not (Test-TestDesktopLeak -ProcessId $app.Pid))
    $dpi = Get-TestWindowDpi -Window $top
    if ($dpi -gt 0) { $script:scale = $dpi / 96.0 }
    "  (window dpi $dpi, scale $($script:scale))"
    [void](Set-TestWindowPos -Window $top -X 20 -Y 20 -Width (Px 1000) -Height (Px 700))
    Start-Sleep -Milliseconds 600

    $hP = (@(Get-Panes $top))[0].Hwnd
    [void](Invoke-Cli "+split --direction=right --name=s1")
    Start-Sleep -Milliseconds 900
    $h1 = (@(Get-Panes $top) | Where-Object { $_.Hwnd -ne $hP } | Select-Object -First 1).Hwnd
    # Split s1, not the focused pane (a CLI split leaves focus on P), so
    # the screen order is P | s1 | s2 - the order the tiles are scored in.
    [void](Invoke-Cli "+split --pane=s1 --direction=right --name=s2")
    Start-Sleep -Milliseconds 900
    $h2 = (@(Get-Panes $top) | Where-Object { $_.Hwnd -ne $hP -and $_.Hwnd -ne $h1 } | Select-Object -First 1).Hwnd
    Assert "setup: three visible panes" (@(Get-VisiblePanes $top).Count -eq 3 -and $h1 -and $h2)
    $byLeft = @(Get-VisiblePanes $top | Sort-Object Left | ForEach-Object { [int64]$_.Hwnd })
    Assert "setup: screen order is P | s1 | s2 (the tile order scored below)" ($byLeft.Count -eq 3 -and $byLeft[0] -eq [int64]$hP -and $byLeft[1] -eq [int64]$h1 -and $byLeft[2] -eq [int64]$h2)
    $sb = Get-Sidebar $top
    Assert "setup: the mini rail is up" ($null -ne $sb -and $sb.Visible -and [math]::Abs($sb.Width - (Px 76)) -le 1)
    if ($null -eq $sb) { return }
    # Grid panes are listed in SCREEN order: P, s1, s2.

    "== A: dragging s2's tile onto the rail stashes it"
    $logA = Get-LogCount
    $from = Get-TileCenter $sb 2 3
    $dropY = $sb.Top + [int]($sb.Height * 0.8)
    $dropX = $sb.Left + [int]($sb.Width / 2)
    Assert "A: press and travel on s2's tile delivered" (Start-TileDrag $top $sb $from)
    Assert "A: the row handed its pane to the window's drag (log)" (@(Get-LogLines $logA 'pane sidebar row drag start item=2 section=grid').Count -ge 1)
    Assert "A: move onto the rail delivered" (Move-Drag $top $dropX $dropY 'move')
    Start-Sleep -Milliseconds 400
    $pv = Get-PreviewRect $app.Pid
    if ($pv) { "  (preview $($pv.Left),$($pv.Top)-$($pv.Right),$($pv.Bottom); rail $($sb.Left)..$($sb.Left + $sb.Width))" }
    Assert "A: the empty drop slot lights itself (log: tray hot=1)" (@(Get-LogLines $logA 'pane sidebar tray hot=1').Count -ge 1)
    Assert "A: and no preview window covers it (T2358)" ($null -eq $pv)
    # Evidence, not an oracle: the rail mid-drag, showing the lit slot.
    try {
        $shot = Get-TestWindowPixels -Window ([IntPtr]$sb.Hwnd) -Sync
        $png = Join-Path $env:TEMP 't1844-drop-slot.png'
        $shot.Bitmap.Save($png, [System.Drawing.Imaging.ImageFormat]::Png)
        Close-TestWindowPixels -Shot $shot
        "  (the rail mid-drag: $png)"
    } catch { "  (capture failed: $($_.Exception.Message))" }
    Assert "A: release delivered" (Move-Drag $top $dropX $dropY 'up')
    Start-Sleep -Milliseconds 700
    Assert "A: the preview is gone after the release" ($null -eq (Get-PreviewRect $app.Pid))
    Assert "A: the slot goes dark with the drag (log: tray hot=0)" (@(Get-LogLines $logA 'pane sidebar tray hot=0').Count -ge 1)
    $stashedA = Wait-Stashed 's2' $true
    if ($NegativeControl) {
        Assert "NEGATIVE: s2 is NOT stashed by the drop (pre-T1844 behavior)" (-not $stashedA)
    } else {
        Assert "A: s2 is stashed (+list)" $stashedA
    }
    Assert "A: the grid is down to two panes, and s2's handle is still a child (still running)" (@(Get-VisiblePanes $top).Count -eq 2 -and (Test-Child $top $h2))
    Assert "A: the drop names index 0 (log)" (@(Get-LogLines $logA 'pane drop stashed index=0 ').Count -ge 1)

    Show-State "before B"
    "== B: dragging s1's tile below s2's reorders the stash"
    Assert "+stash s1 exit 0 ($(Get-CliErr))" ((Invoke-Cli "+stash --target=s1") -eq 0)
    Assert "B: s1 stashed" (Wait-Stashed 's1' $true)
    Start-Sleep -Milliseconds 500
    # Rail now: P (grid), then the stash newest first: s1, s2.
    $sb = Get-Sidebar $top
    $logB = Get-LogCount
    $from = Get-TileCenter $sb 1 1
    $below = Get-TileCenter $sb 2 1
    Assert "B: press and travel on s1's tile delivered" (Start-TileDrag $top $sb $from)
    Assert "B: move below s2's tile delivered" (Move-Drag $top $below.X ($below.Y + (Px 20)) 'move')
    Start-Sleep -Milliseconds 300
    # Rail: P, then the tray s1, s2. s1 (tray 0) below s2: the tray index 2
    # counts s1 itself, so of the sequence P | header | tray-without-s1 the
    # gap opens at 3.
    Assert "B: the tray opens a gap, no caret (log)" (@(Get-LogLines $logB 'pane sidebar drag slide source=2 target=3 list=1').Count -ge 1 -and $null -eq (Get-PreviewRect $app.Pid))
    Assert "B: release delivered" (Move-Drag $top $below.X ($below.Y + (Px 20)) 'up')
    Start-Sleep -Milliseconds 600
    $lineB = Get-LogLines $logB 'pane drop stashed index=' | Select-Object -Last 1
    "  $lineB"
    Assert "B: s1 landed at stash index 1, below s2 (log)" ($null -ne $lineB -and $lineB -match 'stash_index=1 stashed=2')
    Assert "B: both still stashed" ((Test-StashedId 's1') -and (Test-StashedId 's2'))

    Show-State "before C"
    "== C: the last pane on screen cannot be dragged into the stash"
    $logC = Get-LogCount
    $from = Get-TileCenter $sb 0 1
    # T2424 (Mac 6bd2962eb): the tile under the pointer tints its pane - the
    # positive control - and picking it up takes the tint off.
    Assert "C: hover over P's tile delivered" (Send-TestMouse -Window $top -Target ([IntPtr]$sb.Hwnd) -X $from.X -Y $from.Y -Action move -Client)
    Start-Sleep -Milliseconds 300
    Assert "C: hovering P's tile tints P (log: hover tint shown)" (@(Get-LogLines $logC 'hover tint shown ').Count -ge 1)
    Assert "C: press and travel on P's tile delivered" (Start-TileDrag $top $sb $from)
    Assert "C: move onto the rail delivered" (Move-Drag $top $dropX $dropY 'move')
    Start-Sleep -Milliseconds 300
    $heldAt = @(Get-Content $script:errlog -ErrorAction SilentlyContinue | Select-Object -Skip $logC | Select-String -Pattern 'pane hover held=true' | Select-Object -First 1)
    Assert "C: the drag holds every hover (log: pane hover held=true)" ($heldAt.Count -eq 1)
    if ($heldAt.Count -eq 1) {
        $afterHeld = $logC + $heldAt[0].LineNumber
        # A hover reaching the rail mid-drag (a re-read on activation does,
        # T2341) is the hover the hold must refuse: posted straight at P's
        # tile, it tinted P before T2424.
        Assert "C: a hover over P's tile mid-drag delivered" (Send-TestMouse -Window $top -Target ([IntPtr]$sb.Hwnd) -X $from.X -Y $from.Y -Action move -Client)
        Start-Sleep -Milliseconds 300
        $tinted = @(Get-LogLines $afterHeld 'pane sidebar hover tint index=').Count
        if ($NegativeControl) {
            Assert "NEGATIVE: the mid-drag hover tints P (pre-T2424 behavior)" ($tinted -ge 1)
        } else {
            Assert "C: no pane is tinted while it is carried, even hovered (log)" ($tinted -eq 0)
        }
    }
    # Evidence for a red run: the tint's and the hold's own lines.
    Get-LogLines $logC '(hover tint|pane hover held|row drag start)' | Select-Object -First 12 | ForEach-Object { "  | $_" }
    Assert "C: nothing is previewed for a refused stash" ($null -eq (Get-PreviewRect $app.Pid))
    Assert "C: and the tray does not light for it (log)" (@(Get-LogLines $logC 'pane sidebar tray hot=1').Count -eq 0)
    Assert "C: release delivered" (Move-Drag $top $dropX $dropY 'up')
    Start-Sleep -Milliseconds 500
    Assert "C: the release lets every hover go (log: pane hover held=false)" (@(Get-LogLines $logC 'pane hover held=false').Count -ge 1)
    Assert "C: P is still on screen" (Test-VisibleChild $top $hP)
    Assert "C: no stash happened (log)" (@(Get-LogLines $logC 'pane drop stashed').Count -eq 0)

    Show-State "before D"
    "== D: Escape mid-drag cancels a sidebar drag"
    $pBox = (@(Get-VisiblePanes $top))[0]
    $cx = $pBox.Left + [int]($pBox.Width / 2); $cy = $pBox.Top + [int]($pBox.Height / 2)
    $from = Get-TileCenter $sb 1 1
    $logD = Get-LogCount
    Assert "D: press and travel on a stashed tile delivered" (Start-TileDrag $top $sb $from)
    Assert "D: move onto P's center delivered" (Move-Drag $top $cx $cy 'move')
    Start-Sleep -Milliseconds 300
    # A list drag (T2303): over the grid, the pointer is held to the rail,
    # so the rail's rows make room for it there (T2304).
    Assert "D: the drag is live on the rail - the rows make room (log)" (@(Get-LogLines $logD 'pane sidebar drag slide source=2 ').Count -ge 1)
    $k = Send-TestKeys -Window $top -Target ([IntPtr]$hP) -Key Escape
    Start-Sleep -Milliseconds 400
    Assert "D: Escape delivered" $k
    Assert "D: Escape ended it - the held tile glides back (log)" (@(Get-LogLines $logD 'pane sidebar row settle from=').Count -ge 1)
    [void](Move-Drag $top $cx $cy 'up')
    Start-Sleep -Milliseconds 500
    Assert "D: nothing was restored - both still stashed" ((Test-StashedId 's1') -and (Test-StashedId 's2'))
    Assert "D: one pane on screen" (@(Get-VisiblePanes $top).Count -eq 1)

    Show-State "before E"
    "== E: a stashed tile dragged above the hairline comes back into the list, even released over the grid"
    $idP = Get-FirstPaneId
    $id2 = Get-PaneId 's2'
    Assert "setup: P's and s2's ids are known" ($idP -and $id2)
    $windowsBefore = @(Get-TestWindows -ProcessId $app.Pid -Class 'GhozttyWindow').Count
    # Stash order: s2 (top), s1. Tile 1 is s2; tile 0 is P, the only list row.
    $logE = Get-LogCount
    $from = Get-TileCenter $sb 1 1
    $pTile = Get-TileCenter $sb 0 1
    # Over P's pane, level with the top quarter of P's tile: above its middle,
    # so index 0 - and nowhere near the rail, which the drag must not need.
    $ex = $cx; $ey = $pTile.Y - (Px 9)
    Assert "E: press and travel on s2's tile delivered" (Start-TileDrag $top $sb $from)
    Assert "E: move over the grid, level with the list, delivered" (Move-Drag $top $ex $ey 'move')
    Start-Sleep -Milliseconds 300
    # s2 is tray row 0 under one list row (P): sequence index 2, landing at
    # the list's 0 - P and the header slide down to open the gap.
    Assert "E: the list opens a gap at 0 for the stashed tile, no caret (log)" (@(Get-LogLines $logE 'pane sidebar drag slide source=2 target=0 list=1').Count -ge 1 -and $null -eq (Get-PreviewRect $app.Pid))
    # The tile itself follows the pointer up the rail (in rail coordinates).
    $heldE = Get-HeldTop $logE
    $s2TileTop = $from.Y - $sb.Top
    "  (held top $heldE; s2's tile centre was $s2TileTop in the rail)"
    Assert "E: s2's tile is held above where it was, by the pointer (log)" ($null -ne $heldE -and $heldE -lt ($s2TileTop - (Px 20)))
    Save-RailShot $sb 't2304-held-from-tray.png'
    # T2849: the tray's header slides down with P - on the tree beside the
    # rows, so mid-drag the reorder clock has nothing left to step.
    $hdrE = @(Get-LogLines $logE 'pane sidebar reorder comp header size=(\d+)x(\d+)')
    $hdrSlideE = @(Get-LogLines $logE 'pane sidebar reorder comp slide key=1 ').Count
    $clockE = @(Get-LogLines $logE 'pane sidebar reorder clock off frames=' | ForEach-Object { if ($_ -match 'frames=(\d+)') { [int]$Matches[1] } })
    $clockEFrames = [int](($clockE | Measure-Object -Sum).Sum)
    "  (T2849 mid-drag: header on tree=$($hdrE.Count) header slides=$hdrSlideE clock runs=$($clockE.Count) frames=$clockEFrames)"
    if ($ReorderStepped) {
        Assert "E stepped: the tray header stayed the paint's (log)" ($hdrE.Count -eq 0 -and $hdrSlideE -eq 0)
        Assert "E stepped: the reorder clock repainted the slide (log)" ($clockEFrames -ge 5)
    } else {
        Assert "E: the tray header went on the tree and its slide was declared (log)" ($hdrE.Count -ge 1 -and $hdrSlideE -ge 1)
        Assert "E: the reorder clock never stepped the slide or the header (log)" ($clockE.Count -eq 0)
    }
    Assert "E: release delivered" (Move-Drag $top $ex $ey 'up')
    Start-Sleep -Milliseconds 700
    Assert "E: s2 is no longer stashed (+list)" (Wait-Stashed 's2' $false)
    Assert "E: the SAME handle is back on screen" (Test-VisibleChild $top $h2)
    Assert "E: two panes on screen, s1 still stashed" (@(Get-VisiblePanes $top).Count -eq 2 -and (Test-StashedId 's1'))
    Assert "E: the drop placed it in the list at 0, out of the tray (log)" (@(Get-LogLines $logE 'pane drop placed in list index=0 restored=true').Count -ge 1)
    Assert "E: the tile glided to its new place and was let back into the list (log)" (@(Get-LogLines $logE 'pane sidebar row settle from=').Count -ge 1 -and @(Get-LogLines $logE 'pane sidebar row settled').Count -ge 1)
    # T2425 (Mac 6bd2962eb): let go, the tile glides from where it was let go
    # straight to its new place - every frame between the two, never back
    # toward the place it left first.
    $linesE = @(Get-Content $script:errlog -ErrorAction SilentlyContinue | Select-Object -Skip $logE)
    $si = -1; $sFrom = $null; $sOrigin = $null; $gTo = $null; $tops = @(); $cg = @()
    for ($k = 0; $k -lt $linesE.Count; $k++) {
        if ($linesE[$k] -match 'pane sidebar row settle from=(-?\d+) origin=(-?\d+)') { $si = $k; $sFrom = [int]$Matches[1]; $sOrigin = [int]$Matches[2]; break }
    }
    if ($si -ge 0) {
        for ($k = $si + 1; $k -lt $linesE.Count; $k++) {
            if ($linesE[$k] -match 'pane sidebar row glide from=-?\d+ to=(-?\d+)') { $gTo = [int]$Matches[1] }
            if ($linesE[$k] -match 'pane sidebar row held top=(-?\d+)') { $tops += [int]$Matches[1] }
            # T2848: on the tree the glide is DECLARED, not painted frame by
            # frame - its endpoints are the frames to score.
            if ($linesE[$k] -match 'pane sidebar reorder comp settle glide from=(-?\d+) to=(-?\d+)') { $cg += ,@([int]$Matches[1], [int]$Matches[2]) }
            if ($linesE[$k] -match 'pane sidebar row settled') { break }
        }
    }
    $stray = @()
    $cgStray = @()
    if ($null -ne $sFrom -and $null -ne $gTo) {
        $lo = [math]::Min($sFrom, $gTo); $hi = [math]::Max($sFrom, $gTo)
        $stray = @($tops | Where-Object { $_ -lt $lo -or $_ -gt $hi })
        # Declared from where it was let go, to a place on the way to where
        # it landed - never toward where it left.
        $cgStray = @($cg | Where-Object { $_[0] -ne $sFrom -or $_[1] -lt $lo -or $_[1] -gt $hi })
    }
    "  (settle from=$sFrom origin=$sOrigin glide to=$gTo; $($tops.Count) frame(s), $($stray.Count) outside; $($cg.Count) declared glide(s), $($cgStray.Count) astray)"
    Assert "E: let go, the tile glides from the drop to its new place and never back toward where it left (log)" ($si -ge 0 -and $null -ne $gTo -and ($tops.Count + $cg.Count) -ge 1 -and $stray.Count -eq 0 -and $cgStray.Count -eq 0)
    $orderE = Get-ListOrder
    "  (list: $($orderE -join ', '))"
    Assert "E: the list reads s2, P" ($orderE.Count -eq 2 -and $orderE[0] -eq $id2 -and $orderE[1] -eq $idP)
    Assert "E: no window was made" (@(Get-TestWindows -ProcessId $app.Pid -Class 'GhozttyWindow').Count -eq $windowsBefore)

    Show-State "before F"
    "== F: a grid tile dragged up the list reorders the list, never the grid"
    $gridBefore = @(Get-VisiblePanes $top | Sort-Object Left | ForEach-Object { [int64]$_.Hwnd })
    $sb = Get-Sidebar $top
    $logF = Get-LogCount
    # Tiles: s2, P (the list), then s1 (the tray). Drag P above s2's middle.
    $from = Get-TileCenter $sb 1 2
    $s2Tile = Get-TileCenter $sb 0 2
    $fy = $s2Tile.Y - (Px 9)
    Assert "F: press and travel on P's tile delivered" (Start-TileDrag $top $sb $from)
    Assert "F: move above s2's tile delivered" (Move-Drag $top $s2Tile.X $fy 'move')
    Start-Sleep -Milliseconds 300
    Assert "F: the list opens a gap above s2 for P, no caret (log)" (@(Get-LogLines $logF 'pane sidebar drag slide source=1 target=0 list=2').Count -ge 1 -and $null -eq (Get-PreviewRect $app.Pid))
    $heldF = Get-HeldTop $logF
    Assert "F: P's tile is held up the rail, by the pointer (log)" ($null -ne $heldF -and $heldF -lt (($from.Y - $sb.Top) - (Px 20)))
    Save-RailShot $sb 't2304-held-in-list.png'
    # T2803: the slide and the held tile on the tree, not on the clock.
    $compOn = @(Get-LogLines $logF 'pane sidebar reorder comp on ').Count
    $compHeld = @(Get-LogLines $logF 'pane sidebar reorder comp held ').Count
    $slides = @(Get-LogLines $logF 'pane sidebar reorder comp slide ').Count
    $clock = @(Get-LogLines $logF 'pane sidebar reorder clock off frames=' | ForEach-Object { if ($_ -match 'frames=(\d+)') { [int]$Matches[1] } })
    $clockFrames = [int](($clock | Measure-Object -Sum).Sum)
    "  (T2803 mid-drag: comp on=$compOn held=$compHeld slides=$slides clock runs=$($clock.Count) frames=$clockFrames)"
    if ($ReorderStepped) {
        Assert "F stepped: nothing of the drag went on the tree (log)" ($compOn -eq 0 -and $compHeld -eq 0 -and $slides -eq 0)
        Assert "F stepped: the reorder clock repainted the slide frame by frame (log)" ($clockFrames -ge 5)
    } else {
        Assert "F: the drag went on the tree - its box and the held tile (log)" ($compOn -ge 1 -and $compHeld -ge 1)
        Assert "F: the slide was declared to the compositor (log)" ($slides -ge 1)
        # The captures are pictures of tiles: some of each covered, never
        # all of it solid (an empty matte, or one that kept its background).
        $caps = @(Get-LogLines $logF 'pane sidebar reorder comp (held|row) key=\w+ size=(\d+)x(\d+) any=(\d+) solid=(\d+)' | ForEach-Object {
            if ($_ -match 'size=(\d+)x(\d+) any=(\d+) solid=(\d+)') { [pscustomobject]@{ N = [int]$Matches[1] * [int]$Matches[2]; Any = [int]$Matches[3]; Solid = [int]$Matches[4] } }
        })
        "  (captures: $(($caps | ForEach-Object { '{0}/{1}/{2}' -f $_.Any, $_.Solid, $_.N }) -join ' '))"
        Assert "F: every capture holds a tile - partly covered, never a solid block (log)" ($caps.Count -ge 2 -and @($caps | Where-Object { $_.Any -eq 0 -or $_.Solid -ge $_.N }).Count -eq 0)
        Assert "F: the reorder clock never stepped the slide (log)" ($clock.Count -eq 0)
    }
    Assert "F: release delivered" (Move-Drag $top $s2Tile.X $fy 'up')
    Start-Sleep -Milliseconds 700
    Assert "F: the drop placed P in the list at 0 (log)" (@(Get-LogLines $logF 'pane drop placed in list index=0 restored=false').Count -ge 1)
    if (-not $ReorderStepped) {
        Assert "F: let go, the drag came off the tree (log)" (@(Get-LogLines $logF 'pane sidebar reorder comp off slides=[1-9]').Count -ge 1)
    }
    # T2848: the settle once let go - the lift fading and the glide to where
    # the tile landed - is the tree's too: declared once each, ended by its
    # own one-shot timer, and the reorder clock never runs for it. Stepped,
    # the clock repaints the settle frame by frame, as before.
    $settleF = @(Get-LogLines $logF 'pane sidebar row settle from=-?\d+ origin=-?\d+ comp=(\d)' | ForEach-Object { if ($_ -match 'comp=(\d)') { [int]$Matches[1] } })
    $fadeF = @(Get-LogLines $logF 'pane sidebar reorder comp settle fade ').Count
    $glideF = @(Get-LogLines $logF 'pane sidebar reorder comp settle glide from=').Count
    $settledF = @(Get-LogLines $logF 'pane sidebar row settled').Count
    $clockAll = @(Get-LogLines $logF 'pane sidebar reorder clock off frames=' | ForEach-Object { if ($_ -match 'frames=(\d+)') { [int]$Matches[1] } })
    $clockAllFrames = [int](($clockAll | Measure-Object -Sum).Sum)
    "  (T2848 settle: comp=$($settleF -join ',') fade=$fadeF glide=$glideF settled=$settledF clock runs=$($clockAll.Count) frames=$clockAllFrames)"
    if ($ReorderStepped) {
        Assert "F stepped: the settle was the paint's (log)" ($settleF.Count -ge 1 -and $settleF[0] -eq 0 -and $fadeF -eq 0 -and $glideF -eq 0)
        Assert "F stepped: the reorder clock repainted the settle (log)" ($clockAllFrames -ge 5 -and $settledF -ge 1)
    } else {
        Assert "F: let go, the held tile settled on the tree - its fade and its glide declared (log)" ($settleF.Count -ge 1 -and $settleF[0] -eq 1 -and $fadeF -ge 1 -and $glideF -ge 1)
        Assert "F: the tile was let back into the list (log)" ($settledF -ge 1)
        Assert "F: the reorder clock never ran, slide or settle (log)" ($clockAll.Count -eq 0)
    }
    $orderF = Get-ListOrder
    "  (list: $($orderF -join ', '))"
    if ($NegativeControl) {
        Assert "NEGATIVE: the list did NOT change (pre-T2303 behavior)" ($orderF.Count -eq 2 -and $orderF[0] -eq $id2)
    } else {
        Assert "F: the list reads P, s2" ($orderF.Count -eq 2 -and $orderF[0] -eq $idP -and $orderF[1] -eq $id2)
    }
    $gridAfter = @(Get-VisiblePanes $top | Sort-Object Left | ForEach-Object { [int64]$_.Hwnd })
    Assert "F: the grid's screen order did not move" (($gridBefore -join ',') -eq ($gridAfter -join ','))
    Assert "F: nothing was stashed (log)" (@(Get-LogLines $logF 'pane drop stashed').Count -eq 0)

    Show-State "before G"
    "== G: a tile released over ANOTHER window stays in its own window's list"
    $wasThere = @(Get-TestWindows -ProcessId $app.Pid -Class 'GhozttyWindow' | ForEach-Object { [int64]$_.Hwnd })
    [void](Invoke-Cli "+new-window")
    Start-Sleep -Milliseconds 2000
    $b = @(Get-TestWindows -ProcessId $app.Pid -Class 'GhozttyWindow' | Where-Object { $wasThere -notcontains [int64]$_.Hwnd }) | Select-Object -First 1
    Assert "G: a second window opened" ($null -ne $b)
    if ($null -eq $b) { return }
    $bTop = [IntPtr][int64]$b.Hwnd
    [void](Set-TestWindowPos -Window $bTop -X ((Px 1000) + 60) -Y 20 -Width (Px 800) -Height (Px 700))
    Start-Sleep -Milliseconds 900
    $bOwn = (@(Get-Panes $bTop))[0].Hwnd
    $bSb = Get-Sidebar $bTop
    Assert "G: the other window shows its rail" ($null -ne $bSb -and $bSb.Visible)
    if ($null -eq $bSb) { return }
    # Window A's tiles: P, s2 (the list), then s1. Drag s2's onto B's rail,
    # level with A's list top: the capture carries the moves there.
    $sb = Get-Sidebar $top
    $logG = Get-LogCount
    $from = Get-TileCenter $sb 1 2
    $first = Get-TileCenter $sb 0 2
    $gx = $bSb.Left + [int]($bSb.Width / 2); $gy = $first.Y - (Px 9)
    Assert "G: press and travel on s2's tile delivered" (Start-TileDrag $top $sb $from)
    Assert "G: move over the other window delivered" (Move-Drag $top $gx $gy 'move')
    Start-Sleep -Milliseconds 400
    Assert "G: the gap opens in THIS window's list (log)" (@(Get-LogLines $logG 'pane sidebar drag slide source=1 target=0 list=2').Count -ge 1 -and $null -eq (Get-PreviewRect $app.Pid))
    Assert "G: release delivered" (Move-Drag $top $gx $gy 'up')
    Start-Sleep -Milliseconds 1200
    Assert "G: s2's handle is still this window's child, on screen" (Test-VisibleChild $top $h2)
    Assert "G: and not the other window's" (-not (Test-Child $bTop $h2))
    Assert "G: the other window still shows only its own pane" (@(Get-VisiblePanes $bTop).Count -eq 1 -and (Test-VisibleChild $bTop $bOwn))
    Assert "G: the drop was a list place in this window (log)" (@(Get-LogLines $logG 'pane drop placed in list index=0 restored=false').Count -ge 1)
    Assert "G: nothing moved between windows (log)" (@(Get-LogLines $logG 'another window').Count -eq 0)

    # T2316: a pane's GRAB HANDLE is not a list drag, so it is not held to its
    # own sidebar - it is the way a pane reaches another window's rail now.
    Show-State "before H"
    "== H: a pane dragged by its grab handle onto ANOTHER window's list joins it there"
    $id1 = Get-PaneId 's1'
    # Assigned, never piped: Get-Leaves returns a unary-comma array, which a
    # pipe hands on as ONE object (every id joined into one string).
    $leavesH = Get-Leaves
    $idB = $null
    foreach ($l in $leavesH) {
        $u = ([string]$l.id).ToUpperInvariant()
        if ($u -ne $idP -and $u -ne $id1 -and $u -ne $id2) { $idB = $u; break }
    }
    Assert "H: every pane's id is known, the other window's own included" ($idP -and $id1 -and $id2 -and $idB)
    Assert "+restore s1 exit 0 ($(Get-CliErr))" ((Invoke-Cli "+restore --target=s1") -eq 0)
    Assert "H: s1 back on screen in this window" ((Wait-Stashed 's1' $false) -and (Test-VisibleChild $top $h1))
    $bSb = Get-Sidebar $bTop
    $railB = Get-RailWith $idB
    "  (other window before: list $($railB.List -join ', ') | tray $($railB.Tray -join ', '))"
    if ($railB.List.Count -eq 0) {
        # Evidence for a red run: whose rows lines there are.
        $rl = @(Get-Content $script:errlog -ErrorAction SilentlyContinue | Where-Object { $_ -match 'pane sidebar rows ' })
        "  ($($rl.Count) rows line(s); the latest two:)"
        $rl | Select-Object -Last 2 | ForEach-Object { "  | $(if ($_.Length -gt 300) { $_.Substring(0, 300) } else { $_ })" }
    }
    Assert "H: the other window's list holds only its own pane" ($railB.List.Count -eq 1 -and $railB.List[0] -eq $idB -and $railB.Tray.Count -eq 0)
    # Above the middle of B's one tile: B's list index 0.
    $bTile = Get-TileCenter $bSb 0 1
    $logH = Get-LogCount
    Assert "H: grab-handle drag of s1 onto the other window's list delivered" (Invoke-HandleDrag $top ([int64]$h1) $bTile.X ($bTile.Y - (Px 9)))
    if ($script:dragNote) { "  ($($script:dragNote))" }
    Get-LogLines $logH '(pane drop|row drag start|another window|cross-window)' | Select-Object -First 8 | ForEach-Object { "  | $_" }
    Assert "H: the drop joined the other window's list at 0 (log)" (@(Get-LogLines $logH "pane drop joined another window's list index=0").Count -ge 1)
    Assert "H: s1's SAME handle is now the other window's child, on screen" (Test-VisibleChild $bTop $h1)
    Assert "H: and no longer this window's" (-not (Test-Child $top $h1))
    Assert "H: s1 is not stashed (+list)" (-not (Test-StashedId 's1'))
    $railB = Wait-Rail $idB { param($r) $r.List.Count -eq 2 }
    "  (other window after H: list $($railB.List -join ', ') | tray $($railB.Tray -join ', '))"
    if ($NegativeControl) {
        Assert "NEGATIVE: s1 is NOT first in the other window's list (a drop that ignored the place)" (-not ($railB.List.Count -ge 1 -and $railB.List[0] -eq $id1))
    } else {
        Assert "H: the other window's list reads s1, then its own pane" ($railB.List.Count -eq 2 -and $railB.List[0] -eq $id1 -and $railB.List[1] -eq $idB)
    }
    Assert "H: this window keeps P and s2 on screen" ((Test-VisibleChild $top $hP) -and (Test-VisibleChild $top $h2))

    Show-State "before I"
    "== I: a pane dragged by its grab handle onto ANOTHER window's tray joins it stashed"
    $bSb = Get-Sidebar $bTop
    $railB = Get-RailWith $idB
    Assert "I: the other window's tray is empty, its well laid out (log)" ($null -ne $railB.Well)
    # Without the well, the tray's height on B's rail (A's claim A drop).
    if ($null -ne $railB.Well) { $wx = $bSb.Left + $railB.Well.X; $wy = $bSb.Top + $railB.Well.Y }
    else { $wx = $bSb.Left + [int]($bSb.Width / 2); $wy = $bSb.Top + [int]($bSb.Height * 0.8) }
    $logI = Get-LogCount
    Assert "I: grab-handle drag of s2 onto the other window's tray delivered" (Invoke-HandleDrag $top ([int64]$h2) $wx $wy)
    if ($script:dragNote) { "  ($($script:dragNote))" }
    Get-LogLines $logI '(pane drop|another window|cross-window)' | Select-Object -First 8 | ForEach-Object { "  | $_" }
    Assert "I: the drop stashed into the other window (log)" (@(Get-LogLines $logI 'pane drop stashed into another window index=0').Count -ge 1)
    Assert "I: s2 is stashed (+list)" (Wait-Stashed 's2' $true)
    Assert "I: s2's SAME handle is now the other window's child, off screen" ((Test-Child $bTop $h2) -and -not (Test-VisibleChild $bTop $h2))
    Assert "I: and no longer this window's" (-not (Test-Child $top $h2))
    $railB = Wait-Rail $idB { param($r) $r.Tray.Count -eq 1 }
    "  (other window after I: list $($railB.List -join ', ') | tray $($railB.Tray -join ', '))"
    Assert "I: the other window's tray holds s2, its list unchanged" ($railB.Tray.Count -eq 1 -and $railB.Tray[0] -eq $id2 -and $railB.List.Count -eq 2)
    Assert "I: this window keeps P on screen" (Test-VisibleChild $top $hP)

    # T2319: the T2304 motion runs in the EXPANDED panel too, and until here
    # only the rail was driven. The other window now holds the shape both
    # cases need - two list rows (s1, its own pane) and one stashed (s2) -
    # so its panel is expanded and driven, scored from the panel's own
    # geometry line (row centers in `items=`), since a panel row's height is
    # a font metric the rail's tile arithmetic does not have.
    Show-State "before J"
    "== J: in the EXPANDED panel, a list row dragged up the list slides the rows and reorders the list"
    $bSb = Get-Sidebar $bTop
    $railB = Get-RailWith $idB
    $tg = if ($null -ne $railB.Toggle) { @{ X = $bSb.Left + $railB.Toggle.X; Y = $bSb.Top + $railB.Toggle.Y } } else {
        $inset = [int][math]::Truncate(((Px 52) - (Px 28)) / 2)
        @{ X = $bSb.Left + (Px 12) + $inset + [int]((Px 28) / 2); Y = $bSb.Top + (Px 12) + $inset + [int]((Px 28) / 2) }
    }
    $logJ = Get-LogCount
    Assert "J: the toggle click on the other window's rail delivered" (Send-TestMouse -Window $bTop -Target ([IntPtr]$bSb.Hwnd) -X $tg.X -Y $tg.Y -Action click)
    $panelB = Wait-Rail $idB { param($r) $r.Mode -eq 'expanded' -and $r.Rows.Count -eq 3 }
    Start-Sleep -Milliseconds 600  # settle: the panel's open transition runs before its rows are where the line says
    $panelB = Get-RailWith $idB
    $bSb = Get-Sidebar $bTop
    "  (panel: mode $($panelB.Mode) width $($bSb.Width) | list $($panelB.List -join ', ') | tray $($panelB.Tray -join ', '))"
    Assert "J: the other window's sidebar is the expanded panel (log mode=expanded, wider than the rail)" ($panelB.Mode -eq 'expanded' -and $bSb.Width -gt (Px 150))
    Assert "J: the panel lists s1 then its own pane, s2 in the tray" ($panelB.List.Count -eq 2 -and $panelB.List[0] -eq $id1 -and $panelB.List[1] -eq $idB -and $panelB.Tray.Count -eq 1 -and $panelB.Tray[0] -eq $id2)
    if ($panelB.Mode -ne 'expanded' -or $panelB.Rows.Count -ne 3) { return }
    $rowH = $panelB.Rows[1].Y - $panelB.Rows[0].Y
    "  (panel rows at y $(($panelB.Rows | ForEach-Object { $_.Y }) -join ', '); pitch $rowH)"
    # Drag its own pane's row (list 1) above the middle of s1's (list 0).
    $from = @{ X = $bSb.Left + $panelB.Rows[1].X; Y = $bSb.Top + $panelB.Rows[1].Y }
    $jx = $bSb.Left + $panelB.Rows[0].X; $jy = $bSb.Top + $panelB.Rows[0].Y - (Px 9)
    Assert "J: press and travel on the panel row delivered" (Start-TileDrag $bTop $bSb $from)
    Assert "J: the row handed its pane to the window's drag (log)" (@(Get-LogLines $logJ 'pane sidebar row drag start item=1 section=grid').Count -ge 1)
    Assert "J: move above s1's row delivered" (Move-Drag $bTop $jx $jy 'move')
    [void](Wait-LogLine $logJ 'pane sidebar drag slide source=1 target=0 ')
    Get-LogLines $logJ 'pane sidebar drag slide ' | Select-Object -Last 3 | ForEach-Object { "  | $_" }
    Assert "J: the list opens a gap above s1, no caret (log)" (@(Get-LogLines $logJ 'pane sidebar drag slide source=1 target=0 list=2').Count -ge 1 -and $null -eq (Get-PreviewRect $app.Pid))
    $heldJ = Get-HeldTop $logJ
    "  (held top $heldJ; the row's centre was $($panelB.Rows[1].Y) in the panel)"
    Assert "J: the row is held up the panel, by the pointer (log)" ($null -ne $heldJ -and $heldJ -lt ($panelB.Rows[1].Y - (Px 20)))
    Save-RailShot $bSb 't2319-panel-held-in-list.png'
    Assert "J: release delivered" (Move-Drag $bTop $jx $jy 'up')
    [void](Wait-LogLine $logJ 'pane sidebar row settled')
    Assert "J: the row glided to its new place and was let back into the list (log)" (@(Get-LogLines $logJ 'pane sidebar row settle from=').Count -ge 1 -and @(Get-LogLines $logJ 'pane sidebar row settled').Count -ge 1)
    $panelB = Wait-Rail $idB { param($r) $r.List.Count -eq 2 -and $r.List[0] -eq $idB }
    "  (panel after J: list $($panelB.List -join ', ') | tray $($panelB.Tray -join ', '))"
    Assert "J: the panel's list reads its own pane, then s1" ($panelB.List.Count -eq 2 -and $panelB.List[0] -eq $idB -and $panelB.List[1] -eq $id1)
    Assert "J: nothing was stashed or restored (log)" (@(Get-LogLines $logJ 'pane drop stashed').Count -eq 0 -and @(Get-LogLines $logJ 'restored=true').Count -eq 0)
    Assert "J: s2 still stashed, the panel still expanded" ((Test-StashedId 's2') -and $panelB.Mode -eq 'expanded')

    Show-State "before K"
    "== K: in the EXPANDED panel, a stashed row dragged up into the list slides the list and comes back out"
    $panelB = Get-RailWith $idB
    $bSb = Get-Sidebar $bTop
    $logK = Get-LogCount
    # Rows: its own pane, s1 (the list), then s2 (the tray). s2 above the
    # middle of the first list row: list index 0.
    $from = @{ X = $bSb.Left + $panelB.Rows[2].X; Y = $bSb.Top + $panelB.Rows[2].Y }
    $kx = $bSb.Left + $panelB.Rows[0].X; $ky = $bSb.Top + $panelB.Rows[0].Y - (Px 9)
    Assert "K: press and travel on s2's tray row delivered" (Start-TileDrag $bTop $bSb $from)
    Assert "K: the tray row handed s2 to the window's drag (log)" (@(Get-LogLines $logK 'pane sidebar row drag start item=2 section=stashed').Count -ge 1)
    Assert "K: move above the first list row delivered" (Move-Drag $bTop $kx $ky 'move')
    [void](Wait-LogLine $logK 'pane sidebar drag slide source=3 target=0 ')
    Get-LogLines $logK 'pane sidebar drag slide ' | Select-Object -Last 3 | ForEach-Object { "  | $_" }
    # s2 is tray row 0 under two list rows: sequence index 3 (list 0-1, the
    # header 2), landing at the list's 0 - both rows and the header slide.
    Assert "K: the list opens a gap at 0 for the stashed row, no caret (log)" (@(Get-LogLines $logK 'pane sidebar drag slide source=3 target=0 list=2').Count -ge 1 -and $null -eq (Get-PreviewRect $app.Pid))
    $heldK = Get-HeldTop $logK
    "  (held top $heldK; s2's row centre was $($panelB.Rows[2].Y) in the panel)"
    Assert "K: s2's row is held above where it was, by the pointer (log)" ($null -ne $heldK -and $heldK -lt ($panelB.Rows[2].Y - (Px 20)))
    Save-RailShot $bSb 't2319-panel-held-from-tray.png'
    # T2849: in the panel the header carries its STASHED caption onto the tree.
    $hdrK = @(Get-LogLines $logK 'pane sidebar reorder comp header size=\d+x\d+ caption=1')
    $hdrCapK = @(Get-LogLines $logK 'pane sidebar reorder comp row key=1 size=(\d+)x(\d+) any=(\d+) solid=(\d+)' | ForEach-Object {
        if ($_ -match 'size=(\d+)x(\d+) any=(\d+) solid=(\d+)') { [pscustomobject]@{ N = [int]$Matches[1] * [int]$Matches[2]; Any = [int]$Matches[3]; Solid = [int]$Matches[4] } }
    })
    "  (T2849 panel header on tree with caption: $($hdrK.Count); capture $(($hdrCapK | ForEach-Object { '{0}/{1}/{2}' -f $_.Any, $_.Solid, $_.N }) -join ' '))"
    if (-not $ReorderStepped) {
        Assert "K: the tray header and its caption went on the tree (log)" ($hdrK.Count -ge 1)
        # A hairline and a caption: some of it covered, never a solid block.
        Assert "K: the header's capture holds its hairline and caption, not a block (log)" ($hdrCapK.Count -ge 1 -and @($hdrCapK | Where-Object { $_.Any -eq 0 -or $_.Solid -ge $_.N }).Count -eq 0)
    }
    Assert "K: release delivered" (Move-Drag $bTop $kx $ky 'up')
    [void](Wait-LogLine $logK 'pane sidebar row settled')
    Assert "K: s2 is no longer stashed (+list)" (Wait-Stashed 's2' $false)
    Assert "K: s2's SAME handle is on screen in the other window" (Test-VisibleChild $bTop $h2)
    Assert "K: the drop placed it in the list at 0, out of the tray (log)" (@(Get-LogLines $logK 'pane drop placed in list index=0 restored=true').Count -ge 1)
    Assert "K: the row glided to its new place and was let back into the list (log)" (@(Get-LogLines $logK 'pane sidebar row settle from=').Count -ge 1 -and @(Get-LogLines $logK 'pane sidebar row settled').Count -ge 1)
    $panelB = Wait-Rail $idB { param($r) $r.List.Count -eq 3 }
    "  (panel after K: list $($panelB.List -join ', ') | tray $($panelB.Tray -join ', '))"
    Assert "K: the panel's list reads s2, its own pane, s1, the tray empty" ($panelB.List.Count -eq 3 -and $panelB.List[0] -eq $id2 -and $panelB.List[1] -eq $idB -and $panelB.List[2] -eq $id1 -and $panelB.Tray.Count -eq 0)

    Show-State "end"
    Assert "no crash" (-not ($app.Process -and $app.Process.HasExited))
    $launched += $script:GhozttyTestDesktopPids
    $script:reachedEnd = $true
} catch {
    "  FAIL body threw: $($_.Exception.Message)"
    $script:failures++
} finally {
    Remove-TestDesktop
    [void](Stop-RepoGhoztty -Exe $Exe -AppOnly -SettleMs 500)
    # Evidence for a red run: the app's own log outlives the scratch folder.
    if ($script:failures -gt 0 -and $script:errlog) {
        $keep = Join-Path $env:TEMP "ghoztty-t1844-app-stderr-$PID.log"
        Copy-Item $script:errlog $keep -ErrorAction SilentlyContinue
        "  (app log kept: $keep)"
    }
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

Complete-TestBody  # T1039: the run reached the end of its body

if ($script:failures -eq 0 -and -not $NegativeControl -and -not $ReorderStepped) {
    $repo = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $repo 'scripts\guard-due.ps1') `
        update -Guard pane-sidebar-drag -Repo $repo 2>&1 | ForEach-Object { "  $_" }
}

""
exit (Complete-TestTranscript -Name 't1844' -Path $transcript `
        -Label 'T1844 ACCEPTANCE' -Pass $script:passes -Fail $script:failures).Code
