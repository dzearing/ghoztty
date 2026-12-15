# T4077 acceptance: a viewer's page is created as a composition-hosted web
# view whose visual hangs in the window's pane layer, and the host window
# forwards the mouse to it. Since T4081 that is the DEFAULT: the "knob on"
# arms (A, M on) run with GHOZTTY_VIEWER_COMP unset, the screen-reader and
# re-host arms set it to 1, and the "knob off" controls (C, M off) set it to
# 0, the opt-out.
#
# What is asserted:
#
#   A. knob ON: the pane says it is creating on the composition path and that
#      the page is hosted in the window's composition tree - the second line
#      only after `put_RootVisualTarget` accepted the container from the
#      window's own DirectComposition device, which is the spike's first
#      question - and never that it fell back to a child window. The page
#      loads (its document and its stylesheet are served), so the controller
#      the composition object answers for drives navigation as before.
#   B. a left click and a wheel turn sent to the HOST window over the page
#      reach the page: its script fetches clicked.txt / wheeled.txt. With no
#      web view window of its own, nothing else can deliver them.
#   C. NEGATIVE CONTROL, knob OFF, same page, same messages: no composition
#      line, and neither fetch - the HWND-hosted page has its own window, so a
#      message to the host never reaches it. This is what makes B mean
#      "forwarded" rather than "the page saw a click somehow".
#   D. (T4078) knob ON: the nav band's paint goes up as a visual in front of
#      the page's container, and every `viewer comp place` line - one
#      placeCompPage - put the band at the page container's offset and made
#      at most ONE device commit (0 under a held batch): band and page cannot
#      reach the screen apart.
#   E. (T4078) a terminal split in on the viewer's left moves the page's
#      container, and the band moves with it in the same commit at every step;
#      a narrower window re-uploads the band at its new width.
#   F. (T4078) focusing the address field cuts the live EDIT's rect out of the
#      band visual (the pane layer composes over child windows, so the EDIT
#      would be under it), and the blur closes the hole again.
#   Knob OFF (C) drives the same edit and resize: no band line at all.
#   H. (T4080, T4092) accessibility. WebView2's provider for a composition-
#      hosted page is empty (runtime 158, T4080's card), so a viewer created
#      while a screen reader is running is window-hosted (D112). Arm SR: knob
#      ON plus GHOZTTY_TEST_SCREEN_READER=1 (the hook standing in for
#      SPI_GETSCREENREADER): the pane says a screen reader made it a child
#      window, nothing goes into the composition tree, and a UI Automation
#      client (the raw-view walk a screen reader makes, lib\UiaProbe.ps1)
#      finds the page's text under the viewer host and from the top-level
#      window. Knob OFF (C) is the reference: the same walk finds the same
#      text, the host never answers for it, and no screen-reader line. Arm A
#      (knob on, no screen reader) still walks the composition page and
#      prints the result as INFO, never scored: the day it reads FOUND, the
#      runtime carries the page and T4092's fallback can retire.
#   J. (T4099) a screen reader starting or stopping under an OPEN viewer,
#      knob ON: opened with the stand-in screen reader off (the Debug-only
#      GHOZTTY_TEST_SCREEN_READER_FILE, read at every ask) the page is in the
#      composition tree; a setting change that flips nothing rebuilds
#      nothing; the page is wheeled down, the file flips to "1" and the
#      top-level window gets WM_SETTINGCHANGE(SPI_SETSCREENREADER): the pane
#      re-hosts as a child window at the address it was showing and the
#      offset it was at, the page is served again, comes back at that offset,
#      and a UI Automation walk finds its text. Flipping back to "0" re-hosts
#      it into the composition tree the same way.
#   I. (T4084) the viewer's own cards over the page, knob ON: the pane layer
#      composes over every child window, so an open find card would be under
#      the page. Opening it (the pane's ctrl+F accelerator) hangs a live mirror
#      of the host's surface in front of the page's container, shown as ONE
#      piece at exactly the card window's rect; Escape closes the card and
#      the mirror shows nothing. Knob OFF (C): the same open and close, no
#      mirror line at all. Placed by placeCompPage, so D's one-commit check
#      covers the mirror too. (T4094) The piece rounds where the card's
#      window does: its four corner radii are equal and non-zero, and they
#      are the radius of the window's REAL region - read back with
#      GetWindowRgn, the first point on the card's diagonal the region keeps
#      sits where a circle of that radius puts it, R(1 - 1/sqrt 2), within
#      2 px. Whether the mirror's PIXELS are the card is a film of the real
#      screen (night window), not this script.
#   K. (T4086) knob ON, elevated pane style (the default): the window path
#      hands the viewer the card shape it cuts into the host's region, and
#      the page's container is clipped through a rounded clip object with the
#      card's corner radius (`viewer comp clip ... bottom_radius=R object=true`)
#      - still so at rest after the split and the resize - and the band and
#      card mirror riding it share that clip without a failed step. Knob OFF:
#      no page clip or shape line at all. Whether the corners' PIXELS are
#      round is a film of the real screen (night window), not this script.
#   L. (T4151) knob ON: a composition-hosted web view is SIZED by its Bounds
#      and POSITIONED by the visual it hangs on, so the page hangs from a
#      visual of its own inside the container, offset to the Bounds' origin.
#      Every `viewer comp page ... drawn_top=D` line has D equal to the
#      Bounds' top, which is below the band (> 0). Before the fix the page
#      drew from the host's top, under the band, a band's height short of
#      the bottom. Knob OFF: no such line. Whether the PIXELS start under the
#      band is a film of the real screen (night window), not this script.
#      The click oracle: two fixed strips at known page rows (0-30, 40-80);
#      a click at host y = Bounds top + 60 hits the lower one and not the
#      top, and one at top + 10 hits the top one.
#   N. (T4152) knob ON: a page the drag has grown shows past its old edge
#      until the web view catches up, and what showed there was the host's
#      own surface - unpainted black once the card mirror made it a layer.
#      A `viewer comp backdrop pane=P rgb=0x.. top=T` line goes up behind the
#      ready page, and the last one at rest (after the find card opened and
#      closed) is still shown, from the page's top. Knob OFF: none. That the
#      strip reads as page is the night film (divider-flicker -Live -FindCard).
#   M. (T4095) the compact contents card's slide, knob ON: a markdown doc
#      with headings in a window narrower than the gutter layout shows the
#      nav bar's contents toggle (its `viewer nav tips` line names a
#      `contents:` tool). A click on it (WM_LBUTTONDOWN/UP to the nav bar at
#      the tool rect's centre) slides the card open on the compositor, and the
#      slide hangs in the window's PANE layer (`viewer toc slide on compositor
#      ... to=1 ... layer=pane`), in front of the page, with a `contents slide
#      visual up in front of the page's container` line, no `contents slide
#      visual failed`, and `viewer toc slide done ... to=1 ...
#      compositor=true`. Before the fix it hung on the host's own target,
#      which composes UNDER the pane layer, so the slide ran under the page.
#      Knob OFF: the same click slides on the host's target (`layer=host`)
#      and no contents slide visual line at all. No slide line in either arm
#      is a FAIL. Whether the PIXELS show the card over the page is a film of
#      the real screen (night window), not this script.
#   G. (T4079) the rest of the page's input, knob ON: a horizontal wheel
#      (WM_MOUSEHWHEEL, screen point) reaches the page as a wheel with a
#      deltaX; a right click reaches it as a `contextmenu` event; moving onto
#      an element with its own cursor raises the page's CursorChanged on the
#      host; and the host window registered an OLE drop target that forwards
#      to the page. Knob OFF (C): none of the four.
#
# NOT asserted here (T4079): a real OLE drag, and real touch or pen input.
# Both need the input desktop (DoDragDrop polls the physical buttons, and
# InjectSyntheticPointerInput goes to the input queue), which this script
# never touches; the forwarding arithmetic is in viewer_comp.zig's tests and
# the slot layouts in webview2_iface.zig's.
#
# The divider-drag film itself (`divider-flicker.ps1 -Live`, knob on) is the
# night-window acceptance on the T4078/T4081 cards, not this script.
#
# ORACLE: the log, as in viewer-html.ps1 - this runs on the background test
# desktop, where nothing can see a rendered page. `viewer page pane=<id>
# served=<rel>` is written for every request the page makes.
#
# NOT asserted: that the page moves in the same frame as the divider bar.
# That is a film of the real screen (divider-flicker.ps1 -Live with the knob
# on, D104's night window), recorded on the task card.
#
# Only touches ghoztty processes running from this repo's zig-out*.
#
#   powershell -NoProfile -File test\win32\viewer-comp.ps1
param(
    [string]$ExePath,
    [switch]$Interactive
)

. (Join-Path $PSScriptRoot 'lib\CleanSlate.ps1')
$ErrorActionPreference = 'Continue'
$repo = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
$exe = Join-Path $repo 'zig-out\bin\ghoztty.exe'
if (-not (Test-Path $exe)) { $exe = 'D:\git\ghoztty\zig-out\bin\ghoztty.exe' }
if ($ExePath) { $exe = $ExePath }

$env:GHOZTTY_PIPE_SUFFIX = "-viewercomp$PID"

. (Join-Path $PSScriptRoot 'lib\TestDesktop.ps1')
. (Join-Path $PSScriptRoot 'lib\TestScore.ps1')
. (Join-Path $PSScriptRoot 'lib\UiaProbe.ps1')

$script:pass = 0
$script:fail = 0
$script:skipped = 0

function Assert([bool]$cond, [string]$label) {
    if ($cond) { $script:pass++; Write-Host "PASS  $label" }
    else { $script:fail++; Write-Host "FAIL  $label" -ForegroundColor Red }
}

function Stop-RepoInstances {
    [void](Stop-RepoGhoztty -Exe $exe -AppOnly -SettleMs 500)
}

function Get-Data {
    $json = (& $exe +list --json 2>$null | Out-String).Trim()
    if (-not $json) { return $null }
    return ($json | ConvertFrom-Json).data
}

function Get-OnlyPaneId($target) {
    for ($t = 0; $t -lt 25; $t++) {
        $data = Get-Data
        if ($data) {
            foreach ($w in $data.windows) {
                if ($w.target -eq $target) {
                    $s = $w.tabs[0].splits
                    if ($s.type -eq 'leaf') { return $s.terminal.id }
                }
            }
        }
        Start-Sleep -Milliseconds 200
    }
    return $null
}

function Get-Served($errlog, $paneId, [string]$Rel) {
    if (-not (Test-Path $errlog) -or -not $paneId) { return 0 }
    $pat = "viewer page pane=$([regex]::Escape($paneId)) served=$([regex]::Escape($Rel)) "
    return @(Get-Content $errlog -ErrorAction SilentlyContinue | Where-Object { $_ -match $pat }).Count
}

function Wait-Served($errlog, $paneId, [string]$Rel, [int]$Seconds = 15) {
    for ($t = 0; $t -lt ($Seconds * 4); $t++) {
        $n = Get-Served $errlog $paneId $Rel
        if ($n -ge 1) { return $n }
        Start-Sleep -Milliseconds 250
    }
    return (Get-Served $errlog $paneId $Rel)
}

function Test-LogLine($errlog, [string]$Pattern) {
    if (-not (Test-Path $errlog)) { return $false }
    return [bool](Get-Content $errlog -ErrorAction SilentlyContinue | Where-Object { $_ -match $Pattern } | Select-Object -First 1)
}

# The log's lines from line $From on (T4078: each step reads only what it caused).
function Get-LogLines($errlog, [int]$From = 0) {
    if (-not (Test-Path $errlog)) { return @() }
    $all = @(Get-Content $errlog -ErrorAction SilentlyContinue)
    if ($From -ge $all.Count) { return @() }
    return @($all[$From..($all.Count - 1)])
}

function Get-LogCount($errlog) {
    if (-not (Test-Path $errlog)) { return 0 }
    return @(Get-Content $errlog -ErrorAction SilentlyContinue).Count
}

function Wait-LogLine($errlog, [int]$From, [string]$Pattern, [int]$Seconds = 8) {
    for ($t = 0; $t -lt ($Seconds * 4); $t++) {
        if (@(Get-LogLines $errlog $From | Where-Object { $_ -match $Pattern }).Count -ge 1) { return $true }
        Start-Sleep -Milliseconds 250
    }
    return $false
}

# `viewer comp place` debug lines (T4078): where the page's container and the
# band visual were put by ONE placeCompPage, and how many device commits that
# call made (0 under a held batch, 1 otherwise; 2+ would mean the band and the
# page went up apart).
function Get-PlaceLines($errlog, $paneId, [int]$From = 0) {
    $pat = "viewer comp place pane=$([regex]::Escape($paneId)) page=(-?\d+),(-?\d+) band=(-?\d+),(-?\d+) band_size=(\d+)x(\d+) host=(\d+)x(\d+) shown=(\w+) hole=(\w+) commits=(\d+)"
    return @(Get-LogLines $errlog $From | ForEach-Object {
        if ($_ -match $pat) {
            [pscustomobject]@{
                PageX = [int]$Matches[1]; PageY = [int]$Matches[2]
                BandX = [int]$Matches[3]; BandY = [int]$Matches[4]
                BandW = [int]$Matches[5]; BandH = [int]$Matches[6]
                HostW = [int]$Matches[7]; HostH = [int]$Matches[8]
                Shown = ($Matches[9] -eq 'true'); Hole = ($Matches[10] -eq 'true')
                Commits = [int]$Matches[11]
            }
        }
    })
}

function Get-UploadWidths($errlog, $paneId, [int]$From = 0) {
    $pat = "viewer band upload pane=$([regex]::Escape($paneId)) size=(\d+)x(\d+) "
    return @(Get-LogLines $errlog $From | ForEach-Object { if ($_ -match $pat) { [int]$Matches[1] } })
}

$WM_COMMAND = 0x0111
$EN_KILLFOCUS = 0x0200
$WM_APP_VIEWER_FOCUS_ADDRESS = 0x8000 + 22
# T4084: a matched chord, as the page's accelerator handler posts it (wparam
# the vkey, lparam the input.Mods bits: ctrl is bit 1).
$WM_APP_VIEWER_ACCEL = 0x8000 + 21

# The page under test: a click and a wheel each fetch a file the page host
# logs, so the request IS the evidence that the event reached the page.
$site = Join-Path $env:TEMP ('ghoztty-t4077-site-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
New-Item -ItemType Directory -Path $site | Out-Null
$indexPath = Join-Path $site 'index.html'
Set-Content -LiteralPath $indexPath -Encoding UTF8 -Value @'
<!doctype html>
<html><head><meta charset="utf-8"><title>T4077 page</title>
<link rel="stylesheet" href="app.css"></head>
<body style="margin:0;height:3000px">
<h1>T4077 composition page</h1>
<p>Accessible marker paragraph T4080</p>
<div id="xh" style="position:fixed;left:0;top:30%;width:60px;height:40%;cursor:crosshair"></div>
<div id="toprow" style="position:fixed;left:0;right:0;top:0;height:30px"></div>
<div id="belowrow" style="position:fixed;left:0;right:0;top:40px;height:40px"></div>
<script>
document.addEventListener("mousedown", function () { fetch("clicked.txt"); });
// T4151: two strips at known page rows, so a click's host y says which it hit.
document.getElementById("toprow").addEventListener("mousedown", function () { fetch("toprow.txt"); });
document.getElementById("belowrow").addEventListener("mousedown", function () { fetch("belowrow.txt"); });
document.addEventListener("wheel", function (e) {
  fetch("wheeled.txt");
  if (e.deltaX !== 0) fetch("hwheeled.txt");
}, { passive: true });
document.addEventListener("contextmenu", function (e) { e.preventDefault(); fetch("ctxmenu.txt"); });
// T4099: the page has come to rest scrolled down (arm J waits on it).
document.addEventListener("scrollend", function () { if (window.scrollY >= 300) fetch("scrolled.txt"); });
fetch("ready.txt");
</script>
</body></html>
'@
Set-Content -LiteralPath (Join-Path $site 'app.css') -Value 'h1 { color: #b30000; }' -Encoding UTF8
Set-Content -LiteralPath (Join-Path $site 'clicked.txt') -Value 'ok' -Encoding UTF8
Set-Content -LiteralPath (Join-Path $site 'toprow.txt') -Value 'ok' -Encoding UTF8
Set-Content -LiteralPath (Join-Path $site 'belowrow.txt') -Value 'ok' -Encoding UTF8
Set-Content -LiteralPath (Join-Path $site 'wheeled.txt') -Value 'ok' -Encoding UTF8
Set-Content -LiteralPath (Join-Path $site 'ready.txt') -Value 'ok' -Encoding UTF8
Set-Content -LiteralPath (Join-Path $site 'hwheeled.txt') -Value 'ok' -Encoding UTF8
Set-Content -LiteralPath (Join-Path $site 'ctxmenu.txt') -Value 'ok' -Encoding UTF8
Set-Content -LiteralPath (Join-Path $site 'scrolled.txt') -Value 'ok' -Encoding UTF8
# T4099: a page that moves itself on, so the re-host arm can tell the address
# the pane is SHOWING from the one it was opened with.
$startPath = Join-Path $site 'start.html'
Set-Content -LiteralPath $startPath -Encoding UTF8 -Value '<!doctype html><meta charset="utf-8"><script>location.replace("index.html?moved=1");</script>'

$WM_MOUSEMOVE = 0x0200
$WM_LBUTTONDOWN = 0x0201
$WM_LBUTTONUP = 0x0202
$WM_MOUSEWHEEL = 0x020A
$WM_RBUTTONDOWN = 0x0204
$WM_RBUTTONUP = 0x0205
$WM_MOUSEHWHEEL = 0x020E

# Run one app with the knob as given, open the page, send the host window a
# click and a wheel over the page. Returns what the log shows.
function Invoke-Arm([string]$Knob, [string]$Tag, [switch]$Split, [switch]$ScreenReader) {
    Stop-RepoInstances
    if ($Knob) { $env:GHOZTTY_VIEWER_COMP = $Knob } else { Remove-Item Env:GHOZTTY_VIEWER_COMP -ErrorAction SilentlyContinue }
    if ($ScreenReader) { $env:GHOZTTY_TEST_SCREEN_READER = '1' } else { Remove-Item Env:GHOZTTY_TEST_SCREEN_READER -ErrorAction SilentlyContinue }
    $errlog = Join-Path $env:TEMP "ghoztty-viewer-comp-$Tag-$PID.log"
    Remove-Item $errlog -ErrorAction SilentlyContinue
    $app = Start-OnTestDesktop -Exe $exe -StdErr $errlog -Arguments @('--session-persistence=false')
    Remove-Item Env:GHOZTTY_VIEWER_COMP -ErrorAction SilentlyContinue
    Remove-Item Env:GHOZTTY_TEST_SCREEN_READER -ErrorAction SilentlyContinue
    $res = [ordered]@{ Errlog = $errlog; Pane = $null; Doc = 0; Css = 0; Ready = 0; Click = 0; Wheel = 0; Host = [IntPtr]::Zero; Alive = $false
        BandUp = $false; HoleOn = $false; HolePlaced = 0; Nav = $false; HoleOff = $false; UnholedPlaced = 0
        HWheel = 0; CtxMenu = 0; CursorChanged = $false; DropTarget = $false
        RowTop = $null; RowMissTop = 0; RowMissBelow = 0; RowHitTop = 0
        Uia = $null; UiaTop = $null
        CardsUp = $false; CardsOne = $false; Card = $null; Pieces = @(); CardsNone = $false
        XBefore = $null; SplitPlaces = @(); WBefore = $null; ResizeWidths = @(); ResizePlaces = @(); AllPlaces = @() }
    $appPid = $app.Pid
    if ((Wait-TestWindow -ProcessId $appPid -Class 'GhozttyWindow') -eq [IntPtr]::Zero) {
        Write-Host "SETUP FAIL ($Tag): no GhozttyWindow"; return [pscustomobject]$res
    }
    $target = "t4077$Tag"
    $null = & $exe +new-window "--target=$target" "--view=$indexPath" 2>$null
    $res.Pane = Get-OnlyPaneId $target
    $res.Doc = Wait-Served $errlog $res.Pane 'index.html' 20
    $res.Css = Wait-Served $errlog $res.Pane 'app.css'
    # The viewer host window of the new window.
    $top = [IntPtr]::Zero
    foreach ($w in @(Get-TestWindows -ProcessId $appPid -Class 'GhozttyWindow')) {
        $v = Get-TestChildWindow -Window ([IntPtr]$w.Hwnd) -Class 'GhozttyViewer'
        if ($v -and $v -ne [IntPtr]::Zero) { $top = [IntPtr]$w.Hwnd; $res.Host = [IntPtr]$v; break }
    }
    if ($res.Host -ne [IntPtr]::Zero) {
        # The page's script has registered its listeners once it asks for ready.txt.
        $res.Ready = Wait-Served $errlog $res.Pane 'ready.txt'
        $rc = Get-TestWindowRect -Window $res.Host -Client
        $x = [int]($rc.Width / 2); $y = [int]($rc.Height / 2)
        $lp = [IntPtr](($y -shl 16) -bor $x)
        [void](Invoke-TestMessage -Window $res.Host -Message $WM_MOUSEMOVE -LParam $lp)
        [void](Invoke-TestMessage -Window $res.Host -Message $WM_LBUTTONDOWN -WParam ([IntPtr]1) -LParam $lp)
        [void](Invoke-TestMessage -Window $res.Host -Message $WM_LBUTTONUP -LParam $lp)
        $res.Click = Wait-Served $errlog $res.Pane 'clicked.txt' 6
        # --- T4151: a click lands on the page row drawn under it ---------
        # The page is drawn from its Bounds' top (the band's height down the
        # host); a click at host y = top+60 is page row 60 (the lower strip),
        # one at top+10 is page row 10 (the top strip). Input measured from
        # the host's top instead would put both 45 px off.
        $rowPat = 'viewer comp page host={0} top=(\d+) ' -f [int64]$res.Host
        foreach ($ln in @(Get-LogLines $errlog)) { if ($ln -match $rowPat) { $res.RowTop = [int]$Matches[1] } }
        if ($null -ne $res.RowTop) {
            $mlp = [IntPtr]((($res.RowTop + 60) -shl 16) -bor $x)
            [void](Invoke-TestMessage -Window $res.Host -Message $WM_MOUSEMOVE -LParam $mlp)
            [void](Invoke-TestMessage -Window $res.Host -Message $WM_LBUTTONDOWN -WParam ([IntPtr]1) -LParam $mlp)
            [void](Invoke-TestMessage -Window $res.Host -Message $WM_LBUTTONUP -LParam $mlp)
            $res.RowMissBelow = Wait-Served $errlog $res.Pane 'belowrow.txt' 6
            $res.RowMissTop = Get-Served $errlog $res.Pane 'toprow.txt'
            $hlp = [IntPtr]((($res.RowTop + 10) -shl 16) -bor $x)
            [void](Invoke-TestMessage -Window $res.Host -Message $WM_MOUSEMOVE -LParam $hlp)
            [void](Invoke-TestMessage -Window $res.Host -Message $WM_LBUTTONDOWN -WParam ([IntPtr]1) -LParam $hlp)
            [void](Invoke-TestMessage -Window $res.Host -Message $WM_LBUTTONUP -LParam $hlp)
            $res.RowHitTop = Wait-Served $errlog $res.Pane 'toprow.txt' 6
        }
        # The wheel's point is in SCREEN coordinates.
        $wr = Get-TestWindowRect -Window $res.Host
        $sx = $wr.Left + $x; $sy = $wr.Top + $y
        $wlp = [IntPtr]((($sy -band 0xFFFF) -shl 16) -bor ($sx -band 0xFFFF))
        $wwp = [IntPtr](((-120 -band 0xFFFF)) -shl 16)
        [void](Invoke-TestMessage -Window $res.Host -Message $WM_MOUSEWHEEL -WParam $wwp -LParam $wlp)
        $res.Wheel = Wait-Served $errlog $res.Pane 'wheeled.txt' 6

        # --- T4079: the rest of the page's input ----------------------------
        $wwp = [IntPtr]((120 -band 0xFFFF) -shl 16)
        [void](Invoke-TestMessage -Window $res.Host -Message $WM_MOUSEHWHEEL -WParam $wwp -LParam $wlp)
        $res.HWheel = Wait-Served $errlog $res.Pane 'hwheeled.txt' 6
        [void](Invoke-TestMessage -Window $res.Host -Message $WM_RBUTTONDOWN -WParam ([IntPtr]2) -LParam $lp)
        [void](Invoke-TestMessage -Window $res.Host -Message $WM_RBUTTONUP -LParam $lp)
        $res.CtxMenu = Wait-Served $errlog $res.Pane 'ctxmenu.txt' 6
        # Onto the crosshair strip at the page's left edge: the page's cursor
        # changes, and the host hears it.
        # T4326: on the background desktop the real cursor is never over the
        # host, so TrackMouseEvent posts WM_MOUSELEAVE straight after every
        # move and the host forwards it. When the page takes that leave before
        # it has resolved the crosshair, its cursor never changes and no event
        # fires - a race only synthetic input can lose, measured green and red
        # on the same build. So the move is offered up to four times, each
        # starting from the page's middle; a page that never raises the event
        # is red on every attempt.
        $cursorPat = "viewer pane $([regex]::Escape($res.Pane)): page cursor changed"
        $res.CursorAttempts = 0
        for ($a = 0; $a -lt 4 -and -not $res.CursorChanged; $a++) {
            $res.CursorAttempts = $a + 1
            if ($a -gt 0) { [void](Invoke-TestMessage -Window $res.Host -Message $WM_MOUSEMOVE -LParam $lp); Start-Sleep -Milliseconds 300 }
            $mark = Get-LogCount $errlog
            $clp = [IntPtr](($y -shl 16) -bor 20)
            [void](Invoke-TestMessage -Window $res.Host -Message $WM_MOUSEMOVE -LParam $clp)
            [void](Invoke-TestMessage -Window $res.Host -Message $WM_MOUSEMOVE -LParam ([IntPtr](($y -shl 16) -bor 24)))
            $res.CursorChanged = Wait-LogLine $errlog $mark $cursorPat 3
        }
        $res.DropTarget = Test-LogLine $errlog "viewer pane $([regex]::Escape($res.Pane)): drop target registered for the composition-hosted page"

        # --- T4080: the page reachable by UI Automation through the host -----
        $res.Uia = Find-UiaName -Window $res.Host -Desktop $td -Needle 'Accessible marker paragraph T4080' -Seconds 15
        $res.UiaTop = Find-UiaName -Window $top -Desktop $td -Needle 'Accessible marker paragraph T4080' -Seconds 5

        # --- T4078: the address band as a visual in front of the page ------
        $res.BandUp = Wait-LogLine $errlog 0 "viewer pane $([regex]::Escape($res.Pane)): address band visual up in front of the page's container" 8
        # The edit: the field takes the caret (the palette's own message), then
        # loses it (the EDIT's EN_KILLFOCUS to its bar, as a real blur sends).
        $mark = Get-LogCount $errlog
        [void](Invoke-TestMessage -Window $res.Host -Message $WM_APP_VIEWER_FOCUS_ADDRESS)
        $res.HoleOn = Wait-LogLine $errlog $mark 'address band cuts the field out for the edit' 4
        $res.HolePlaced = 0
        for ($t = 0; $t -lt 16 -and $res.HolePlaced -lt 1; $t++) {
            $res.HolePlaced = @(Get-PlaceLines $errlog $res.Pane $mark | Where-Object { $_.Hole }).Count
            if ($res.HolePlaced -lt 1) { Start-Sleep -Milliseconds 250 }
        }
        $nav = Get-TestChildWindow -Window $res.Host -Class 'GhozttyViewerNav' -AllowHidden
        $res.Nav = ($nav -and $nav -ne [IntPtr]::Zero)
        $mark = Get-LogCount $errlog
        if ($res.Nav) {
            $wp = [IntPtr](($EN_KILLFOCUS -shl 16) -bor 1)
            [void](Invoke-TestMessage -Window ([IntPtr]$nav) -Message $WM_COMMAND -WParam $wp)
        }
        $res.HoleOff = Wait-LogLine $errlog $mark 'address band whole again after the edit' 4
        $res.UnholedPlaced = 0
        for ($t = 0; $t -lt 16 -and $res.UnholedPlaced -lt 1; $t++) {
            $res.UnholedPlaced = @(Get-PlaceLines $errlog $res.Pane $mark | Where-Object { -not $_.Hole }).Count
            if ($res.UnholedPlaced -lt 1) { Start-Sleep -Milliseconds 250 }
        }

        # --- T4084: the find card over the page ----------------------------
        $mark = Get-LogCount $errlog
        [void](Invoke-TestMessage -Window $res.Host -Message $WM_APP_VIEWER_ACCEL -WParam ([IntPtr]0x46) -LParam ([IntPtr]2))
        $res.CardsUp = Wait-LogLine $errlog $mark "viewer pane $([regex]::Escape($res.Pane)): card mirror up in front of the page's container" 6
        $res.CardsOne = Wait-LogLine $errlog $mark "viewer pane $([regex]::Escape($res.Pane)): 1 card\(s\) shown over the page" 6
        $card = Get-TestChildWindow -Window $res.Host -Class 'GhozttyViewerFind'
        if ($card -and $card -ne [IntPtr]::Zero) {
            $cr = Get-TestWindowRect -Window ([IntPtr]$card)
            $hr = Get-TestWindowRect -Window $res.Host
            $res.Card = '{0},{1},{2},{3}' -f ($cr.Left - $hr.Left), ($cr.Top - $hr.Top), ($cr.Left - $hr.Left + $cr.Width), ($cr.Top - $hr.Top + $cr.Height)
            # T4094: where the card window's real region first keeps a point
            # on its top-left diagonal (window coordinates).
            $diag = [int[]]@(0..40 | ForEach-Object { $_; $_ })
            # No region at all (square corners) comes back empty: no inset.
            $hits = @(Get-TestWindowRegionHits -Window ([IntPtr]$card) -Points $diag)
            for ($k = 0; $k -lt $hits.Count; $k++) { if ($hits[$k]) { $res.RegionInset = $k; break } }
        }
        $res.Pieces = @(Get-LogLines $errlog $mark | ForEach-Object {
                if ($_ -match "viewer card piece pane=$([regex]::Escape($res.Pane)) rect=(-?\d+,-?\d+,-?\d+,-?\d+)") { $Matches[1] }
            })
        $res.PieceRadii = @(Get-LogLines $errlog $mark | ForEach-Object {
                if ($_ -match "viewer card piece pane=$([regex]::Escape($res.Pane)) rect=\S+ radii=([\d.]+),([\d.]+),([\d.]+),([\d.]+)") {
                    , @([double]$Matches[1], [double]$Matches[2], [double]$Matches[3], [double]$Matches[4])
                }
            })
        $mark = Get-LogCount $errlog
        [void](Invoke-TestMessage -Window $res.Host -Message $WM_APP_VIEWER_ACCEL -WParam ([IntPtr]0x1B) -LParam ([IntPtr]0))
        $res.CardsNone = Wait-LogLine $errlog $mark "viewer pane $([regex]::Escape($res.Pane)): 0 card\(s\) shown over the page" 6

        # A divider move: a terminal split in on the viewer's left pushes the
        # host (and so the page's container) right.
        $before = @(Get-PlaceLines $errlog $res.Pane 0)
        $res.XBefore = if ($before.Count) { $before[-1].PageX } else { $null }
        if ($Split) {
            $mark = Get-LogCount $errlog
            $null = & $exe +split --direction=left "--target=$target" 2>$null
            for ($t = 0; $t -lt 40; $t++) {
                $after = @(Get-PlaceLines $errlog $res.Pane $mark)
                if (@($after | Where-Object { $_.PageX -ne $res.XBefore }).Count -ge 1) { break }
                Start-Sleep -Milliseconds 250
            }
            # Quiet: the layout settles over several placements; wait until
            # two polls in a row see no new one.
            $n = -1
            for ($t = 0; $t -lt 20; $t++) {
                $c = @(Get-PlaceLines $errlog $res.Pane $mark).Count
                if ($c -eq $n) { break }
                $n = $c
                Start-Sleep -Milliseconds 250
            }
            $res.SplitPlaces = @(Get-PlaceLines $errlog $res.Pane $mark)
        }
        # A resize: the window 120 px narrower, so the band is repainted at a
        # new width and uploaded.
        $mark = Get-LogCount $errlog
        $widthsBefore = @(Get-UploadWidths $errlog $res.Pane 0)
        $res.WBefore = if ($widthsBefore.Count) { $widthsBefore[-1] } else { $null }
        [void](Set-TestWindowSize -Window $top -Width -120 -Height 0 -Grow)
        # Wait for the band to be uploaded at a new width, then for the
        # placements to go quiet.
        for ($t = 0; $t -lt 40; $t++) {
            if (@(Get-UploadWidths $errlog $res.Pane $mark | Where-Object { $_ -ne $res.WBefore }).Count -ge 1) { break }
            Start-Sleep -Milliseconds 250
        }
        $n = -1
        for ($t = 0; $t -lt 20; $t++) {
            $c = @(Get-PlaceLines $errlog $res.Pane $mark).Count
            if ($c -eq $n) { break }
            $n = $c
            Start-Sleep -Milliseconds 250
        }
        $res.ResizeWidths = @(Get-UploadWidths $errlog $res.Pane $mark)
        $res.ResizePlaces = @(Get-PlaceLines $errlog $res.Pane $mark)
        $res.AllPlaces = @(Get-PlaceLines $errlog $res.Pane 0)
    }
    $res.Alive = -not ($app.Process -and $app.Process.HasExited)
    $res.Leak = Test-TestDesktopLeak -ProcessId $appPid
    Stop-RepoInstances
    return [pscustomobject]$res
}

# --- J (T4099): a screen reader starting and stopping under an open viewer ---
# Knob ON, the stand-in screen reader OFF at open (a file the Debug build reads
# at every ask, GHOZTTY_TEST_SCREEN_READER_FILE). The page is scrolled, then the
# file flips to "1" and the top-level window is sent the WM_SETTINGCHANGE
# (SPI_SETSCREENREADER) a real screen reader raises. Then back to "0".
$WM_SETTINGCHANGE = 0x001A
$SPI_SETSCREENREADER = 0x0047
function Send-ScreenReaderChange([IntPtr]$Top) {
    [void](Invoke-TestMessage -Window $Top -Message $WM_SETTINGCHANGE -WParam ([IntPtr]$SPI_SETSCREENREADER))
}

function Invoke-RehostArm {
    Stop-RepoInstances
    $flag = Join-Path $env:TEMP "ghoztty-t4099-sr-$PID.txt"
    [IO.File]::WriteAllText($flag, '0')
    $env:GHOZTTY_VIEWER_COMP = '1'
    $env:GHOZTTY_TEST_SCREEN_READER_FILE = $flag
    $errlog = Join-Path $env:TEMP "ghoztty-viewer-comp-rehost-$PID.log"
    Remove-Item $errlog -ErrorAction SilentlyContinue
    $app = Start-OnTestDesktop -Exe $exe -StdErr $errlog -Arguments @('--session-persistence=false')
    Remove-Item Env:GHOZTTY_VIEWER_COMP -ErrorAction SilentlyContinue
    Remove-Item Env:GHOZTTY_TEST_SCREEN_READER_FILE -ErrorAction SilentlyContinue
    $res = [ordered]@{ Errlog = $errlog; Pane = $null; ComposedAtOpen = $false; Host = [IntPtr]::Zero; Scrolled = 0
        Quiet = $false; ToWindow = $null; WindowLine = $false; DocAfterOn = 0; Restored = $null; Uia = $null
        ToComp = $null; CompAgain = $false; DocAfterOff = 0; RestoredOff = $null; Alive = $false; Leak = $false }
    $appPid = $app.Pid
    try {
        if ((Wait-TestWindow -ProcessId $appPid -Class 'GhozttyWindow') -eq [IntPtr]::Zero) {
            Write-Host 'SETUP FAIL (rehost): no GhozttyWindow'; return [pscustomobject]$res
        }
        $target = 't4099rehost'
        $null = & $exe +new-window "--target=$target" "--view=$startPath" 2>$null
        $res.Pane = Get-OnlyPaneId $target
        $paneRx = [regex]::Escape([string]$res.Pane)
        [void](Wait-Served $errlog $res.Pane 'ready.txt' 20)
        $res.ComposedAtOpen = Test-LogLine $errlog 'page hosted in the window''s composition tree'
        $top = [IntPtr]::Zero
        foreach ($w in @(Get-TestWindows -ProcessId $appPid -Class 'GhozttyWindow')) {
            $v = Get-TestChildWindow -Window ([IntPtr]$w.Hwnd) -Class 'GhozttyViewer'
            if ($v -and $v -ne [IntPtr]::Zero) { $top = [IntPtr]$w.Hwnd; $res.Host = [IntPtr]$v; break }
        }
        if ($res.Host -eq [IntPtr]::Zero) { return [pscustomobject]$res }

        # A setting change with no screen-reader flip rebuilds nothing.
        $mark = Get-LogCount $errlog
        Send-ScreenReaderChange $top
        $res.Quiet = -not (Wait-LogLine $errlog $mark "viewer pane ${paneRx}: hosting .* re-hosting" 2)

        # Scroll the composition page down: wheel turns to the host, which
        # forwards them (arm A proves the forwarding).
        $rc = Get-TestWindowRect -Window $res.Host -Client
        $wr = Get-TestWindowRect -Window $res.Host
        $sx = $wr.Left + [int]($rc.Width / 2); $sy = $wr.Top + [int]($rc.Height / 2)
        $wlp = [IntPtr]((($sy -band 0xFFFF) -shl 16) -bor ($sx -band 0xFFFF))
        $wwp = [IntPtr](((-120 -band 0xFFFF)) -shl 16)
        for ($i = 0; $i -lt 4; $i++) { [void](Invoke-TestMessage -Window $res.Host -Message $WM_MOUSEWHEEL -WParam $wwp -LParam $wlp) }
        # The page says when its scroll has come to rest past 300 px.
        $res.Scrolled = Wait-Served $errlog $res.Pane 'scrolled.txt' 10

        # The screen reader starts.
        $docBefore = Get-Served $errlog $res.Pane 'index.html'
        $mark = Get-LogCount $errlog
        [IO.File]::WriteAllText($flag, '1')
        Send-ScreenReaderChange $top
        if (Wait-LogLine $errlog $mark "viewer pane ${paneRx}: re-hosting as window_screen_reader url=\S+ scroll=-?\d+,-?\d+" 10) {
            $line = @(Get-LogLines $errlog $mark | Where-Object { $_ -match "viewer pane ${paneRx}: re-hosting as window_screen_reader url=(\S+) scroll=(-?\d+),(-?\d+)" })[0]
            [void]($line -match 'url=(\S+) scroll=(-?\d+),(-?\d+)')
            $res.ToWindow = [pscustomobject]@{ Url = $Matches[1]; X = [int]$Matches[2]; Y = [int]$Matches[3] }
        }
        $res.WindowLine = Wait-LogLine $errlog $mark "viewer pane ${paneRx}: a screen reader is running; the page is a child window" 10
        for ($t = 0; $t -lt 60 -and (Get-Served $errlog $res.Pane 'index.html') -le $docBefore; $t++) { Start-Sleep -Milliseconds 250 }
        $res.DocAfterOn = (Get-Served $errlog $res.Pane 'index.html') - $docBefore
        if (Wait-LogLine $errlog $mark "viewer pane ${paneRx}: re-hosted page is at " 10) {
            $l = @(Get-LogLines $errlog $mark | Where-Object { $_ -match "viewer pane ${paneRx}: re-hosted page is at \[(-?[\d.]+),(-?[\d.]+)\]" })
            if ($l.Count) { [void]($l[0] -match '\[(-?[\d.]+),(-?[\d.]+)\]'); $res.Restored = [int][double]$Matches[2] }
        }
        $res.Uia = Find-UiaName -Window $res.Host -Desktop $td -Needle 'Accessible marker paragraph T4080' -Seconds 15

        # And stops again: back into the composition tree.
        $docBefore = Get-Served $errlog $res.Pane 'index.html'
        $mark = Get-LogCount $errlog
        [IO.File]::WriteAllText($flag, '0')
        Send-ScreenReaderChange $top
        if (Wait-LogLine $errlog $mark "viewer pane ${paneRx}: re-hosting as composition url=\S+ scroll=-?\d+,-?\d+" 10) {
            $line = @(Get-LogLines $errlog $mark | Where-Object { $_ -match "viewer pane ${paneRx}: re-hosting as composition url=(\S+) scroll=(-?\d+),(-?\d+)" })[0]
            [void]($line -match 'url=(\S+) scroll=(-?\d+),(-?\d+)')
            $res.ToComp = [pscustomobject]@{ Url = $Matches[1]; X = [int]$Matches[2]; Y = [int]$Matches[3] }
        }
        $res.CompAgain = Wait-LogLine $errlog $mark 'page hosted in the window''s composition tree' 10
        for ($t = 0; $t -lt 60 -and (Get-Served $errlog $res.Pane 'index.html') -le $docBefore; $t++) { Start-Sleep -Milliseconds 250 }
        $res.DocAfterOff = (Get-Served $errlog $res.Pane 'index.html') - $docBefore
        if (Wait-LogLine $errlog $mark "viewer pane ${paneRx}: re-hosted page is at " 10) {
            $l = @(Get-LogLines $errlog $mark | Where-Object { $_ -match "viewer pane ${paneRx}: re-hosted page is at \[(-?[\d.]+),(-?[\d.]+)\]" })
            if ($l.Count) { [void]($l[0] -match '\[(-?[\d.]+),(-?[\d.]+)\]'); $res.RestoredOff = [int][double]$Matches[2] }
        }
    } finally {
        $res.Alive = -not ($app.Process -and $app.Process.HasExited)
        $res.Leak = Test-TestDesktopLeak -ProcessId $appPid
        Stop-RepoInstances
        Remove-Item $flag -ErrorAction SilentlyContinue
    }
    return [pscustomobject]$res
}

# --- M (T4095): the compact contents card's slide in front of the page ------
# A markdown doc with headings in a narrow window shows the compact contents
# toggle on the nav bar; clicking it slides the card in on the compositor.
$tocMdPath = Join-Path $site 'toc.md'
$tocBody = 'Body text for the contents card slide. ' * 12
$tocLines = New-Object System.Collections.Generic.List[string]
$tocLines.Add('# T4095 contents slide'); $tocLines.Add(''); $tocLines.Add($tocBody); $tocLines.Add('')
foreach ($n in 1..6) {
    $tocLines.Add("## Section $n"); $tocLines.Add(''); $tocLines.Add($tocBody); $tocLines.Add('')
    $tocLines.Add("### Detail $n"); $tocLines.Add(''); $tocLines.Add($tocBody); $tocLines.Add('')
}
[IO.File]::WriteAllText($tocMdPath, ($tocLines -join "`n"))

# The pane's LAST nav-bar tooltip line, parsed as viewer-nav-buttons.ps1 does
# (rects in nav-bar client pixels).
function Get-NavTips($errlog, $paneId) {
    if (-not (Test-Path $errlog) -or -not $paneId) { return $null }
    $tail = $null
    foreach ($line in (Get-Content $errlog -ErrorAction SilentlyContinue)) {
        if ($line -match "viewer nav tips pane=$([regex]::Escape($paneId))(.*)$") { $tail = $Matches[1] }
    }
    if ($null -eq $tail) { return $null }
    $tips = @{}
    $rx = '(\w+):paint=(-?\d+),(-?\d+),(-?\d+),(-?\d+):tool=(-?\d+),(-?\d+),(-?\d+),(-?\d+)'
    foreach ($m in [regex]::Matches($tail, $rx)) {
        $g = $m.Groups
        $tips[$g[1].Value] = [pscustomobject]@{
            Paint = @([int]$g[2].Value, [int]$g[3].Value, [int]$g[4].Value, [int]$g[5].Value)
            Tool  = @([int]$g[6].Value, [int]$g[7].Value, [int]$g[8].Value, [int]$g[9].Value)
        }
    }
    return $tips
}

# T3308: the viewer host's own contents-card host logs what its final
# Release() of the DComp device left, once per slide (T3040 builds and drops
# it around every slide).
$tocTeardownLine = 'viewer toc composition host torn down: dcomp_refs_left=\d+'
$tocTeardownLeak = 'viewer toc composition host torn down: dcomp_refs_left=[1-9]'

function Get-ProcGpuMb([int]$ProcId) {
    $paths = @("\GPU Process Memory(pid_$($ProcId)_*)\Dedicated Usage", "\GPU Process Memory(pid_$($ProcId)_*)\Shared Usage")
    try { $s = (Get-Counter -Counter $paths -ErrorAction Stop).CounterSamples } catch { return -1 }
    return [math]::Round((($s | Measure-Object -Property CookedValue -Sum).Sum) / 1MB, 1)
}

function Invoke-TocSlideArm([string]$Knob, [string]$Tag, [int]$RoundTrips = 0) {
    Stop-RepoInstances
    if ($Knob) { $env:GHOZTTY_VIEWER_COMP = $Knob } else { Remove-Item Env:GHOZTTY_VIEWER_COMP -ErrorAction SilentlyContinue }
    $errlog = Join-Path $env:TEMP "ghoztty-viewer-comp-toc$Tag-$PID.log"
    Remove-Item $errlog -ErrorAction SilentlyContinue
    $app = Start-OnTestDesktop -Exe $exe -StdErr $errlog -Arguments @('--session-persistence=false')
    Remove-Item Env:GHOZTTY_VIEWER_COMP -ErrorAction SilentlyContinue
    $res = [ordered]@{ Errlog = $errlog; Pane = $null; Host = [IntPtr]::Zero; Nav = [IntPtr]::Zero; Contents = $null
        Mark = 0; Slide = $null; SlideLines = @(); VisualUp = $false; VisualAny = $false; VisualFailed = $false; Done = $false
        Alive = $false; Leak = $false; Trips = 0; Teardowns = 0; TeardownLeaks = 0; GpuBefore = -1; GpuAfter = -1 }
    $appPid = $app.Pid
    try {
        if ((Wait-TestWindow -ProcessId $appPid -Class 'GhozttyWindow') -eq [IntPtr]::Zero) {
            Write-Host "SETUP FAIL (toc $Tag): no GhozttyWindow"; return [pscustomobject]$res
        }
        $target = "t4095toc$Tag"
        $null = & $exe +new-window "--target=$target" "--view=$tocMdPath" 2>$null
        $res.Pane = Get-OnlyPaneId $target
        $top = [IntPtr]::Zero
        for ($t = 0; $t -lt 40 -and $res.Host -eq [IntPtr]::Zero; $t++) {
            foreach ($w in @(Get-TestWindows -ProcessId $appPid -Class 'GhozttyWindow')) {
                $v = Get-TestChildWindow -Window ([IntPtr]$w.Hwnd) -Class 'GhozttyViewer'
                if ($v -and $v -ne [IntPtr]::Zero) { $top = [IntPtr]$w.Hwnd; $res.Host = [IntPtr]$v; break }
            }
            if ($res.Host -eq [IntPtr]::Zero) { Start-Sleep -Milliseconds 250 }
        }
        if ($res.Host -eq [IntPtr]::Zero -or -not $res.Pane) { return [pscustomobject]$res }
        # Narrow: well under the 720 DIP gutter threshold, so the card is compact.
        [void](Set-TestWindowSize -Window $top -Width 560 -Height 700)
        for ($t = 0; $t -lt 60; $t++) {
            $tips = Get-NavTips $errlog $res.Pane
            if ($tips -and $tips.ContainsKey('contents')) { $res.Contents = $tips['contents']; break }
            Start-Sleep -Milliseconds 250
        }
        if ($null -eq $res.Contents) { return [pscustomobject]$res }
        $nav = Get-TestChildWindow -Window $res.Host -Class 'GhozttyViewerNav' -AllowHidden
        if (-not $nav -or $nav -eq [IntPtr]::Zero) { return [pscustomobject]$res }
        $res.Nav = [IntPtr]$nav
        $tool = $res.Contents.Tool
        $x = [int](($tool[0] + $tool[2]) / 2); $y = [int](($tool[1] + $tool[3]) / 2)
        $lp = [IntPtr](($y -shl 16) -bor $x)
        $res.Mark = Get-LogCount $errlog
        [void](Invoke-TestMessage -Window $res.Nav -Message $WM_MOUSEMOVE -LParam $lp)
        [void](Invoke-TestMessage -Window $res.Nav -Message $WM_LBUTTONDOWN -WParam ([IntPtr]1) -LParam $lp)
        [void](Invoke-TestMessage -Window $res.Nav -Message $WM_LBUTTONUP -LParam $lp)
        $paneRx = [regex]::Escape([string]$res.Pane)
        $slidePat = "viewer toc slide on compositor pane=$paneRx from=\S+ to=(\d+) ms=\d+ x=\S+ retarget=(true|false) layer=(\w+)"
        [void](Wait-LogLine $errlog $res.Mark $slidePat 8)
        $res.Done = Wait-LogLine $errlog $res.Mark "viewer toc slide done pane=$paneRx to=1 ms=\d+ compositor=true ui_steps=0" 8
        $after = @(Get-LogLines $errlog $res.Mark)
        $res.SlideLines = @($after | ForEach-Object {
                if ($_ -match $slidePat) { [pscustomobject]@{ To = [int]$Matches[1]; Layer = $Matches[3] } }
            })
        $res.Slide = @($res.SlideLines | Where-Object { $_.To -eq 1 }) | Select-Object -First 1
        $res.VisualUp = [bool](@($after | Where-Object { $_ -match "viewer pane ${paneRx}: contents slide visual up in front of the page's container \(T4095\) \d+x\d+" }).Count)
        $res.VisualAny = [bool](@(Get-LogLines $errlog 0 | Where-Object { $_ -match 'contents slide visual' }).Count)
        $res.VisualFailed = [bool](@(Get-LogLines $errlog 0 | Where-Object { $_ -match 'contents slide visual failed' }).Count)
        # T3308: slide the card shut and open again, each slide building and
        # tearing down the host's own compositor host, and read what every
        # teardown left on the device, and the process's GPU memory across.
        if ($RoundTrips -gt 0 -and $res.Done) {
            $res.GpuBefore = Get-ProcGpuMb $appPid
            for ($i = 0; $i -lt $RoundTrips; $i++) {
                $ok = $true
                foreach ($to in @(0, 1)) {
                    $mk = Get-LogCount $errlog
                    [void](Invoke-TestMessage -Window $res.Nav -Message $WM_MOUSEMOVE -LParam $lp)
                    [void](Invoke-TestMessage -Window $res.Nav -Message $WM_LBUTTONDOWN -WParam ([IntPtr]1) -LParam $lp)
                    [void](Invoke-TestMessage -Window $res.Nav -Message $WM_LBUTTONUP -LParam $lp)
                    if (-not (Wait-LogLine $errlog $mk "viewer toc slide done pane=$paneRx to=$to ms=\d+ compositor=true" 8)) { $ok = $false; break }
                }
                if (-not $ok) { break }
                $res.Trips++
            }
            $res.GpuAfter = Get-ProcGpuMb $appPid
        }
        $res.Teardowns = @(Get-LogLines $errlog 0 | Where-Object { $_ -match $tocTeardownLine }).Count
        $res.TeardownLeaks = @(Get-LogLines $errlog 0 | Where-Object { $_ -match $tocTeardownLeak }).Count
    } finally {
        $res.Alive = -not ($app.Process -and $app.Process.HasExited)
        $res.Leak = Test-TestDesktopLeak -ProcessId $appPid
        Stop-RepoInstances
    }
    return [pscustomobject]$res
}

Stop-RepoInstances
Start-TestForegroundWatch
$td = New-TestDesktop -Interactive:$Interactive

try {
    # --- A + B: the default (knob unset, T4081) -------------------------------
    $on = Invoke-Arm -Knob '' -Tag 'on' -Split
    Assert ($null -ne $on.Pane) 'knob on: the viewer window has one pane'
    Assert (Test-LogLine $on.Errlog 'web view creating in the window''s composition tree') `
        'knob on: the web view was asked for as a composition controller'
    Assert (Test-LogLine $on.Errlog 'page hosted in the window''s composition tree') `
        'knob on: put_RootVisualTarget took the window device''s container (the page is in the pane layer)'
    Assert (Test-LogLine $on.Errlog 'viewer page container adopted into the window tree') `
        '...a container the host made in its pane layer'
    Assert (-not (Test-LogLine $on.Errlog 'the page is a child window')) `
        'knob on: no fall-back to the child-window page'
    Assert ($on.Doc -ge 1) "knob on: the page document was served ($($on.Doc))"
    Assert ($on.Css -ge 1) "knob on: ...and its stylesheet, so the page parsed and ran ($($on.Css))"
    Assert ($on.Ready -ge 1) "knob on: the page's script ran (ready.txt x$($on.Ready))"
    Assert ($on.Host -ne [IntPtr]::Zero) 'knob on: the viewer host window was found'
    Assert ($on.Click -ge 1) "knob on: a click sent to the HOST window reached the page (clicked.txt x$($on.Click))"
    Assert ($on.Wheel -ge 1) "knob on: ...and a wheel turn (wheeled.txt x$($on.Wheel))"

    # --- G (T4079): the rest of the page's input ----------------------------
    Assert ($on.HWheel -ge 1) "knob on: a horizontal wheel reached the page with a deltaX (hwheeled.txt x$($on.HWheel))"
    Assert ($on.CtxMenu -ge 1) "knob on: a right click reached the page as a contextmenu event (ctxmenu.txt x$($on.CtxMenu))"
    Assert $on.CursorChanged 'knob on: moving onto an element with its own cursor raised the page''s CursorChanged on the host'
    Assert $on.DropTarget 'knob on: the host window registered a drop target forwarding to the page'
    Assert (-not (Test-LogLine $on.Errlog 'no drag and drop on the page')) '...and no drag-and-drop step failed'

    # --- H, informational (T4092): does the runtime carry the page yet? ----
    $carried = ($on.Uia -and $on.Uia.Found)
    $uiaDetail = if ($on.Uia) { $on.Uia.Detail } else { 'no walk' }
    if ($carried) {
        Write-Host "INFO  knob on, no screen reader: the composition page IS read by a UI Automation walk ($uiaDetail) - the runtime now carries the page, so T4092's screen-reader fallback can retire"
    } else {
        Write-Host "INFO  knob on, no screen reader: the composition page is NOT read by a UI Automation walk ($uiaDetail) - expected on runtime 158; arm SR's fallback covers it"
    }
    Assert (-not (Test-LogLine $on.Errlog 'a screen reader is running')) 'knob on, no screen reader: the pane did not take the screen-reader fallback'

    # --- D-F (T4078): the address band as a visual in front of the page ----
    Assert $on.BandUp 'knob on: the nav band''s paint went up as a visual in front of the page''s container (T4078)'
    Assert (-not (Test-LogLine $on.Errlog 'address band visual failed')) 'knob on: ...and no band step fell back to GDI'
    $places = @($on.AllPlaces)
    $live = @($places | Where-Object { $_.BandW -gt 0 })
    Assert ($live.Count -ge 1) "knob on: the page's placement carried the band ($($live.Count) of $($places.Count) places with a live band)"
    $apart = @($live | Where-Object { $_.BandX -ne $_.PageX -or $_.BandY -ne $_.PageY })
    Assert ($apart.Count -eq 0) "knob on: every placement put the band at the page container's offset ($($apart.Count) apart)"
    $split2 = @($live | Where-Object { $_.Commits -gt 1 })
    Assert ($split2.Count -eq 0) "knob on: every placement went up in at most ONE commit, band and page together ($($split2.Count) took more; commits seen: $((@($live | ForEach-Object { $_.Commits }) | Sort-Object -Unique) -join ','))"
    $past = @($live | Where-Object { $_.BandW -gt $_.HostW -or $_.BandH -gt $_.HostH })
    Assert ($past.Count -eq 0) "knob on: the band never showed past its host's client, even placed before its repaint ($($past.Count) past)"
    # E: a divider move and a resize.
    $moved = @($on.SplitPlaces | Where-Object { $_.BandW -gt 0 -and $_.PageX -ne $on.XBefore })
    Assert ($moved.Count -ge 1) "knob on: a terminal split in on the left moved the page's container (x $($on.XBefore) -> $((@($moved | ForEach-Object { $_.PageX }) | Sort-Object -Unique) -join ','))"
    Assert (@($moved | Where-Object { $_.BandX -ne $_.PageX -or $_.Commits -gt 1 }).Count -eq 0) `
        '...and the band moved with it, in the same commit, at every step'
    $newW = @($on.ResizeWidths | Where-Object { $_ -ne $on.WBefore })
    Assert ($newW.Count -ge 1) "knob on: a narrower window re-uploaded the band at its new width ($($on.WBefore) -> $(($on.ResizeWidths | Sort-Object -Unique) -join ','))"
    Assert (@($on.ResizePlaces | Where-Object { $_.BandW -gt 0 -and ($_.BandX -ne $_.PageX -or $_.Commits -gt 1) }).Count -eq 0) `
        "...and the resize's placements kept band and page together ($(@($on.ResizePlaces).Count) places)"
    # F: the edit cut-out.
    Assert $on.HoleOn 'knob on: focusing the address field cut its rect out of the band visual (the live EDIT shows through)'
    Assert ($on.HolePlaced -ge 1) "...placed with the hole ($($on.HolePlaced) placements)"
    Assert $on.Nav 'knob on: the nav bar window was found'
    Assert $on.HoleOff 'knob on: the blur closed the hole again'
    Assert ($on.UnholedPlaced -ge 1) "...placed whole ($($on.UnholedPlaced) placements)"

    # --- I (T4084): the viewer's own cards over the page -------------------
    Assert $on.CardsUp 'knob on: opening the find card hung the card mirror in front of the page''s container'
    Assert (-not (Test-LogLine $on.Errlog 'card mirror failed')) '...and no mirror step failed'
    Assert $on.CardsOne 'knob on: ...showing one card over the page'
    Assert ($null -ne $on.Card) 'knob on: the find card window was found'
    Assert (@($on.Pieces).Count -ge 1 -and @($on.Pieces | Where-Object { $_ -ne $on.Card }).Count -eq 0) `
        "knob on: the mirror's piece is exactly the card window's rect (card $($on.Card); pieces $(@($on.Pieces) -join ' / '))"
    # T4094: the piece rounds at the radius the card's window region does.
    $radii = @($on.PieceRadii)
    $rad = if ($radii.Count -ge 1) { $radii[-1] } else { $null }
    $evenRound = ($null -ne $rad) -and ($rad[0] -gt 0) -and (@($rad | Where-Object { $_ -ne $rad[0] }).Count -eq 0)
    Assert $evenRound "knob on: the mirror's piece rounds all four corners at one non-zero radius (radii $(if ($rad) { $rad -join ',' } else { 'none logged' }))"
    $want = if ($evenRound) { $rad[0] * (1 - 1 / [math]::Sqrt(2)) } else { $null }
    Assert ($evenRound -and $null -ne $on.RegionInset -and [math]::Abs($on.RegionInset - $want) -le 2) `
        "knob on: ...and that radius is the card window's region's: the region's diagonal inset is $($on.RegionInset) px, a radius-$(if ($rad) { $rad[0] } else { '?' }) corner puts it at $(if ($null -ne $want) { '{0:N1}' -f $want } else { '?' })"
    Assert $on.CardsNone 'knob on: Escape closed the card and the mirror shows nothing over the page'

    # --- K (T4086): the page takes the pane card's rounded corners ----------
    $clipPat = 'viewer comp clip pane={0} right=(\d+) bottom=(\d+) top_radius=([\d.]+) bottom_radius=([\d.]+) object=(true|false)' -f [regex]::Escape([string]$on.Pane)
    $clips = @(Get-LogLines $on.Errlog | ForEach-Object { if ($_ -match $clipPat) { [pscustomobject]@{ R = [int]$Matches[1]; B = [int]$Matches[2]; Top = [double]$Matches[3]; Bot = [double]$Matches[4]; Obj = ($Matches[5] -eq 'true') } } })
    $shownClips = @($clips | Where-Object { $_.R -gt 0 -and $_.B -gt 0 })
    $roundClips = @($shownClips | Where-Object { $_.Bot -gt 0 -and $_.Obj })
    Assert ($roundClips.Count -ge 1) "knob on: the page's container was clipped through a rounded clip object with the card's corner radius ($($roundClips.Count) of $($shownClips.Count) shown placements; radii $((@($roundClips | ForEach-Object { "$($_.Top)/$($_.Bot)" }) | Sort-Object -Unique) -join ','))"
    $lastClip = if ($shownClips.Count -gt 0) { $shownClips[-1] } else { $null }
    Assert ($null -ne $lastClip -and $lastClip.Bot -gt 0) "knob on: ...and the page at rest, after the split and the resize, still has its rounded corners (last: $(if ($lastClip) { "$($lastClip.R)x$($lastClip.B) r=$($lastClip.Top)/$($lastClip.Bot)" } else { 'none' }))"
    Assert (Test-LogLine $on.Errlog ('viewer comp shape pane={0} \d+,\d+-\d+,\d+ radius=[1-9]' -f [regex]::Escape([string]$on.Pane))) `
        'knob on: the window path handed the viewer the card shape it cut into the host''s region'
    Assert (-not (Test-LogLine $on.Errlog 'rider''s clip (write )?failed|viewer page place failed')) `
        'knob on: the band and card mirror took the page''s rounded clip with it (no clip step failed)'

    # --- L (T4151): the page is drawn under the band, not behind it ---------
    $drawnPat = 'viewer comp page host={0} top=(\d+) left=(-?\d+) bottom=(\d+) drawn_top=(-?\d+)' -f [int64]$on.Host
    $drawn = @(Get-LogLines $on.Errlog | ForEach-Object { if ($_ -match $drawnPat) { [pscustomobject]@{ Top = [int]$Matches[1]; Bottom = [int]$Matches[3]; Drawn = [int]$Matches[4] } } })
    $banded = @($drawn | Where-Object { $_.Top -gt 0 })
    Assert ($banded.Count -ge 1) "knob on: the page's bounds start below the address band ($($banded.Count) of $($drawn.Count) placements; tops $((@($drawn | ForEach-Object { $_.Top }) | Sort-Object -Unique) -join ','))"
    $offBand = @($drawn | Where-Object { $_.Drawn -ne $_.Top })
    Assert ($drawn.Count -ge 1 -and $offBand.Count -eq 0) "knob on: every placement drew the page's visual at its bounds' top, so it starts under the band and reaches the host's bottom ($($offBand.Count) of $($drawn.Count) apart$(if ($offBand.Count) { ': top/drawn ' + ((@($offBand | ForEach-Object { "$($_.Top)/$($_.Drawn)" }) | Sort-Object -Unique) -join ',') }))"
    Assert (-not (Test-LogLine $on.Errlog 'page visual (offset )?failed')) 'knob on: ...and no page-visual step failed'
    Assert ($null -ne $on.RowTop -and $on.RowTop -gt 0) "knob on: the page's bounds top was read for the click oracle (top=$($on.RowTop))"
    Assert ($on.RowMissBelow -ge 1 -and $on.RowMissTop -eq 0) "knob on: a click at host y=top+60 landed on page row 60 (the lower strip), not the top strip (belowrow.txt x$($on.RowMissBelow), toprow.txt x$($on.RowMissTop))"
    Assert ($on.RowHitTop -ge 1) "knob on: ...and one at host y=top+10 on page row 10 (the top strip; toprow.txt x$($on.RowHitTop)), so input and the drawn page share one origin"

    # --- N (T4152): the page's colour is laid behind the page ---------------
    $bdPat = 'viewer comp backdrop pane={0} (?:rgb=0x([0-9a-f]{{6}}) top=(-?\d+)|none)' -f [regex]::Escape([string]$on.Pane)
    $bd = @(Get-LogLines $on.Errlog | ForEach-Object { if ($_ -match $bdPat) { [pscustomobject]@{ Rgb = $Matches[1]; Top = $(if ($Matches[2]) { [int]$Matches[2] } else { $null }) } } })
    $bdShown = @($bd | Where-Object { $_.Rgb })
    Assert ($bdShown.Count -ge 1) "knob on: a backdrop in the page's colour went up behind the ready page ($($bdShown.Count) of $($bd.Count) backdrop lines; $((@($bdShown | ForEach-Object { "0x$($_.Rgb)@$($_.Top)" }) | Sort-Object -Unique) -join ','))"
    $lastTop = if ($banded.Count) { $banded[-1].Top } else { $null }
    $lastBd = if ($bd.Count) { $bd[-1] } else { $null }
    Assert ($null -ne $lastBd -and $lastBd.Rgb -and $lastBd.Top -eq $lastTop) "knob on: ...still up at rest after the find card opened and closed, from the page's top under the band (last: $(if ($lastBd) { if ($lastBd.Rgb) { "0x$($lastBd.Rgb) top=$($lastBd.Top)" } else { 'none' } } else { 'no line' }), page top $lastTop)"
    Assert (-not (Test-LogLine $on.Errlog 'page backdrop failed')) 'knob on: ...and no backdrop step failed'

    Assert $on.Alive 'knob on: the app survived'
    Assert (-not $on.Leak) 'knob on: the app never became visible on the interactive desktop'

    # --- H (T4092): a screen reader running, knob on -----------------------
    $sr = Invoke-Arm -Knob '1' -Tag 'sr' -ScreenReader
    Assert ($null -ne $sr.Pane) 'screen reader: the viewer window has one pane'
    $srPat = 'viewer pane {0}: a screen reader is running; the page is a child window so it stays readable' -f [regex]::Escape([string]$sr.Pane)
    Assert (Test-LogLine $sr.Errlog $srPat) 'screen reader: the pane chose the child-window page because a screen reader is running (T4092)'
    Assert (-not (Test-LogLine $sr.Errlog 'composition tree')) 'screen reader: nothing went into the window''s composition tree, knob on notwithstanding'
    Assert ($sr.Doc -ge 1) "screen reader: the page loads ($($sr.Doc))"
    Assert ($sr.Ready -ge 1) "screen reader: the page's script ran (ready.txt x$($sr.Ready))"
    Assert ($sr.Uia -and $sr.Uia.Found) "screen reader: a UI Automation walk of the viewer host finds the page's text ($(if ($sr.Uia) { $sr.Uia.Detail }))"
    Assert ($sr.UiaTop -and $sr.UiaTop.Found) "screen reader: ...and from the top-level window, as a screen reader walks it ($(if ($sr.UiaTop) { $sr.UiaTop.Detail }))"
    Assert (-not (Test-LogLine $sr.Errlog 'UI Automation (root is|override answered)')) 'screen reader: the host never answers for the page (its child window does)'
    Assert $sr.Alive 'screen reader: the app survived'

    # --- J (T4099): the screen reader starts, then stops, under an open page --
    $rh = Invoke-RehostArm
    # Opened as start.html, which moved itself on: the CURRENT address.
    $indexUrlPat = '^https?://\S+/index\.html\?moved=1$'
    Assert ($null -ne $rh.Pane) 're-host: the viewer window has one pane'
    Assert $rh.ComposedAtOpen 're-host: opened with no screen reader, the page went into the composition tree'
    Assert $rh.Quiet 're-host: a setting change that did not flip the screen reader rebuilt nothing'
    Assert ($rh.Scrolled -ge 1) "re-host: the wheel turns brought the page to rest scrolled down (scrolled.txt x$($rh.Scrolled))"
    Assert ($null -ne $rh.ToWindow) "re-host: the screen reader starting re-hosted the open page as a child window$(if ($rh.ToWindow) { " (url=$($rh.ToWindow.Url) scroll=$($rh.ToWindow.X),$($rh.ToWindow.Y))" })"
    Assert ($rh.ToWindow -and $rh.ToWindow.Url -match $indexUrlPat) "re-host: ...going back to the address the page was showing, not the one it opened with ($(if ($rh.ToWindow) { $rh.ToWindow.Url }))"
    Assert ($rh.ToWindow -and $rh.ToWindow.Y -gt 0) "re-host: ...with the scroll offset the page had been wheeled to ($(if ($rh.ToWindow) { $rh.ToWindow.Y }))"
    Assert $rh.WindowLine 're-host: the rebuilt web view chose the child-window page because a screen reader is running'
    Assert ($rh.DocAfterOn -ge 1) "re-host: the same page was served again ($($rh.DocAfterOn))"
    Assert ($rh.ToWindow -and $null -ne $rh.Restored -and [math]::Abs($rh.Restored - $rh.ToWindow.Y) -le 1) "re-host: the rebuilt page is back at its scroll offset (at $($rh.Restored), wanted $(if ($rh.ToWindow) { $rh.ToWindow.Y }))"
    Assert ($rh.Uia -and $rh.Uia.Found) "re-host: a UI Automation walk of the viewer host now finds the page's text ($(if ($rh.Uia) { $rh.Uia.Detail }))"
    Assert ($null -ne $rh.ToComp) "re-host: the screen reader stopping re-hosted the page back into the composition tree$(if ($rh.ToComp) { " (url=$($rh.ToComp.Url) scroll=$($rh.ToComp.X),$($rh.ToComp.Y))" })"
    Assert $rh.CompAgain 're-host: ...and put_RootVisualTarget took the container again'
    Assert ($rh.DocAfterOff -ge 1) "re-host: the page was served again on the way back ($($rh.DocAfterOff))"
    Assert ($rh.ToComp -and $rh.ToComp.Y -gt 0 -and $null -ne $rh.RestoredOff -and [math]::Abs($rh.RestoredOff - $rh.ToComp.Y) -le 1) "re-host: ...and is back at its scroll offset (at $($rh.RestoredOff), wanted $(if ($rh.ToComp) { $rh.ToComp.Y }))"
    Assert $rh.Alive 're-host: the app survived both rebuilds'
    Assert (-not $rh.Leak) 're-host: the app never became visible on the interactive desktop'

    # --- C: the control, GHOZTTY_VIEWER_COMP=0 (the opt-out) -------------------
    $off = Invoke-Arm -Knob '0' -Tag 'off'
    Assert ($off.Doc -ge 1) "knob off: the same page loads ($($off.Doc))"
    Assert ($off.Ready -ge 1) "knob off: the page's script ran, so silence below is not a dead page (ready.txt x$($off.Ready))"
    Assert ($off.Host -ne [IntPtr]::Zero) 'knob off: the viewer host window was found'
    Assert (-not (Test-LogLine $off.Errlog 'composition tree')) 'knob off: no composition line (=0 opts out to the child-window page)'
    Assert (Test-LogLine $off.Errlog 'GHOZTTY_VIEWER_COMP opts this viewer out') 'knob off: the pane says the knob opted it out (T4081)'
    Assert (-not (Test-LogLine $on.Errlog 'opts this viewer out')) 'default: no opt-out line with the knob unset (T4081: composition is the default)'
    Assert ($off.Click -eq 0) "knob off: the same click to the host never reaches the page (clicked.txt x$($off.Click))"
    Assert ($off.Wheel -eq 0) "knob off: ...nor the wheel (wheeled.txt x$($off.Wheel))"
    Assert ($off.HWheel -eq 0) "knob off: ...nor the horizontal wheel (hwheeled.txt x$($off.HWheel))"
    Assert ($off.CtxMenu -eq 0) "knob off: ...nor the right click (ctxmenu.txt x$($off.CtxMenu))"
    Assert (-not $off.CursorChanged) 'knob off: no CursorChanged on the host (the child-window page sets its own)'
    Assert (-not $off.DropTarget) 'knob off: no host drop target (the child-window page registers its own)'
    Assert ($off.Nav) 'knob off: the nav bar window was found (the same edit was driven)'
    Assert (-not (Test-LogLine $off.Errlog 'address band')) 'knob off: no band visual, no cut-out after the same edit and resize (the band stays GDI)'
    Assert (@($off.AllPlaces).Count -eq 0) 'knob off: no composition placement at all'
    Assert (-not (Test-LogLine $off.Errlog 'viewer comp (clip|shape)')) 'knob off: no page clip and no page shape (the host''s window region alone rounds the child-window page, T4086)'
    Assert (-not (Test-LogLine $off.Errlog 'viewer comp page host=')) 'knob off: no page visual placed (the child-window page is positioned by its bounds, T4151)'
    Assert (-not (Test-LogLine $off.Errlog 'viewer comp backdrop')) 'knob off: no backdrop (the child-window page lags over the host''s own grown-strip paint, T2654/T4152)'
    Assert ($off.Uia -and $off.Uia.Found) "knob off (reference): the same walk finds the page's text through its child window ($(if ($off.Uia) { $off.Uia.Detail }))"
    Assert (-not (Test-LogLine $off.Errlog 'UI Automation (root is|override answered)')) 'knob off: the host never answers for the page (its child window does)'
    Assert (-not (Test-LogLine $off.Errlog 'a screen reader is running')) 'knob off: no screen-reader line (the knob decides first)'
    Assert ($null -ne $off.Card) 'knob off: the same find card opened (the same open and close was driven)'
    Assert (-not (Test-LogLine $off.Errlog 'card mirror|card\(s\) shown over the page')) 'knob off: no card mirror (the cards are child windows over a child-window page)'
    Assert $off.Alive 'knob off: the app survived'

    # --- M (T4095): the contents card slides in front of the page -----------
    foreach ($arm in @(@{ Knob = ''; Tag = 'on'; Name = 'knob on' }, @{ Knob = '0'; Tag = 'off'; Name = 'knob off' })) {
        $m = Invoke-TocSlideArm -Knob $arm.Knob -Tag $arm.Tag -RoundTrips $(if ($arm.Knob -eq '0') { 10 } else { 0 })
        $nm = $arm.Name
        Assert ($null -ne $m.Pane -and $m.Host -ne [IntPtr]::Zero) "contents slide, ${nm}: the markdown viewer window and its host were found"
        Assert ($null -ne $m.Contents) "contents slide, ${nm}: the narrow window shows the compact contents toggle on the nav bar$(if ($m.Contents) { " (tool $($m.Contents.Tool -join ','))" })"
        Assert ($m.Nav -ne [IntPtr]::Zero) "contents slide, ${nm}: the nav bar window was found"
        Assert ($null -ne $m.Slide) "contents slide, ${nm}: clicking the toggle slid the card open on the compositor (to=1; slide lines: $((@($m.SlideLines | ForEach-Object { "to=$($_.To) layer=$($_.Layer)" })) -join ' / '))"
        if ($arm.Knob -ne '0') {
            Assert ($m.Slide -and $m.Slide.Layer -eq 'pane') "contents slide, ${nm}: the slide hangs in the window's pane layer, in front of the page (layer=$(if ($m.Slide) { $m.Slide.Layer }))"
            Assert $m.VisualUp "contents slide, ${nm}: the contents slide visual went up in front of the page's container"
            Assert (-not $m.VisualFailed) "contents slide, ${nm}: ...and no slide-visual step failed"
            Assert $m.Done "contents slide, ${nm}: the slide finished open on the compositor (done to=1 compositor=true)"
        } else {
            Assert ($m.Slide -and $m.Slide.Layer -eq 'host') "contents slide, ${nm}: the slide hangs on the viewer host's own target (layer=$(if ($m.Slide) { $m.Slide.Layer }))"
            Assert (-not $m.VisualAny) "contents slide, ${nm}: no contents slide visual in the pane layer (no page there to be in front of)"
            # T3308: every slide builds the host's own compositor host and
            # drops it at the end (T3040). A teardown that left its released
            # visuals pending would hold the device (refs > 0) and pile up
            # surfaces; 21 slides at ~1 MB a card would read 20+ MB.
            Assert ($m.Trips -eq 10) "contents slide, ${nm}: the card slid shut and open again 10 times on the compositor ($($m.Trips) round trips)"
            Assert ($m.Teardowns -ge 21 -and $m.TeardownLeaks -eq 0) "contents slide, ${nm}: every slide's compositor host teardown left the DComp device with no references ($($m.Teardowns) teardowns, $($m.TeardownLeaks) with refs left)"
            Write-Host "  contents slide, ${nm}: gpu before=$($m.GpuBefore) MB after=$($m.GpuAfter) MB over $($m.Teardowns) teardowns"
            Assert ($m.GpuBefore -ge 0 -and $m.GpuAfter -ge 0 -and ($m.GpuAfter - $m.GpuBefore) -lt 15) "contents slide, ${nm}: the process's GPU memory did not pile up over the slides (before=$($m.GpuBefore) MB after=$($m.GpuAfter) MB)"
        }
        Assert $m.Alive "contents slide, ${nm}: the app survived"
        Assert (-not $m.Leak) "contents slide, ${nm}: the app never became visible on the interactive desktop"
    }
    Complete-TestBody
} finally {
    Remove-Item Env:GHOZTTY_VIEWER_COMP -ErrorAction SilentlyContinue
    Remove-Item Env:GHOZTTY_TEST_SCREEN_READER -ErrorAction SilentlyContinue
    Remove-TestDesktop
    Stop-RepoInstances
    Remove-Item $site -Recurse -Force -ErrorAction SilentlyContinue
}

$fgSeen = @(Stop-TestForegroundWatch)
$leaked = @(Get-TestLaunchedPids | Where-Object { $fgSeen -contains $_ })
Assert ($leaked.Count -eq 0) "no test-desktop app ever became foreground on the interactive desktop (saw $($leaked -join ','))"

Write-Host ''
if ($script:fail -eq 0 -and $script:skipped -eq 0) {
    $gdRepo = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $gdRepo 'scripts\guard-due.ps1') `
        update -Guard viewer-comp -Repo $gdRepo 2>&1 | ForEach-Object { "  $_" }
}
Write-TestVerdict -Label 'T4077+T4078+T4079+T4080+T4086+T4092+T4099+T4151+T4152+T4095 ACCEPTANCE' -Pass $script:pass -Fail $script:fail -Skipped $script:skipped
