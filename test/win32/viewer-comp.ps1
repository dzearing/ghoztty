# T4077 acceptance: with GHOZTTY_VIEWER_COMP=1 a viewer's page is created as a
# composition-hosted web view whose visual hangs in the window's pane layer,
# and the host window forwards the mouse to it.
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
<script>
document.addEventListener("mousedown", function () { fetch("clicked.txt"); });
document.addEventListener("wheel", function () { fetch("wheeled.txt"); }, { passive: true });
fetch("ready.txt");
</script>
</body></html>
'@
Set-Content -LiteralPath (Join-Path $site 'app.css') -Value 'h1 { color: #b30000; }' -Encoding UTF8
Set-Content -LiteralPath (Join-Path $site 'clicked.txt') -Value 'ok' -Encoding UTF8
Set-Content -LiteralPath (Join-Path $site 'wheeled.txt') -Value 'ok' -Encoding UTF8
Set-Content -LiteralPath (Join-Path $site 'ready.txt') -Value 'ok' -Encoding UTF8

$WM_MOUSEMOVE = 0x0200
$WM_LBUTTONDOWN = 0x0201
$WM_LBUTTONUP = 0x0202
$WM_MOUSEWHEEL = 0x020A

# Run one app with the knob as given, open the page, send the host window a
# click and a wheel over the page. Returns what the log shows.
function Invoke-Arm([string]$Knob, [string]$Tag) {
    Stop-RepoInstances
    if ($Knob) { $env:GHOZTTY_VIEWER_COMP = $Knob } else { Remove-Item Env:GHOZTTY_VIEWER_COMP -ErrorAction SilentlyContinue }
    $errlog = Join-Path $env:TEMP "ghoztty-viewer-comp-$Tag-$PID.log"
    Remove-Item $errlog -ErrorAction SilentlyContinue
    $app = Start-OnTestDesktop -Exe $exe -StdErr $errlog -Arguments @('--session-persistence=false')
    Remove-Item Env:GHOZTTY_VIEWER_COMP -ErrorAction SilentlyContinue
    $res = [ordered]@{ Errlog = $errlog; Pane = $null; Doc = 0; Css = 0; Ready = 0; Click = 0; Wheel = 0; Host = [IntPtr]::Zero; Alive = $false }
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
        # The wheel's point is in SCREEN coordinates.
        $wr = Get-TestWindowRect -Window $res.Host
        $sx = $wr.Left + $x; $sy = $wr.Top + $y
        $wlp = [IntPtr]((($sy -band 0xFFFF) -shl 16) -bor ($sx -band 0xFFFF))
        $wwp = [IntPtr](((-120 -band 0xFFFF)) -shl 16)
        [void](Invoke-TestMessage -Window $res.Host -Message $WM_MOUSEWHEEL -WParam $wwp -LParam $wlp)
        $res.Wheel = Wait-Served $errlog $res.Pane 'wheeled.txt' 6
    }
    $res.Alive = -not ($app.Process -and $app.Process.HasExited)
    $res.Leak = Test-TestDesktopLeak -ProcessId $appPid
    Stop-RepoInstances
    return [pscustomobject]$res
}

Stop-RepoInstances
Start-TestForegroundWatch
$td = New-TestDesktop -Interactive:$Interactive

try {
    # --- A + B: the knob on --------------------------------------------------
    $on = Invoke-Arm -Knob '1' -Tag 'on'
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
    Assert $on.Alive 'knob on: the app survived'
    Assert (-not $on.Leak) 'knob on: the app never became visible on the interactive desktop'

    # --- C: the control, knob off --------------------------------------------
    $off = Invoke-Arm -Knob '' -Tag 'off'
    Assert ($off.Doc -ge 1) "knob off: the same page loads ($($off.Doc))"
    Assert ($off.Ready -ge 1) "knob off: the page's script ran, so silence below is not a dead page (ready.txt x$($off.Ready))"
    Assert ($off.Host -ne [IntPtr]::Zero) 'knob off: the viewer host window was found'
    Assert (-not (Test-LogLine $off.Errlog 'composition tree')) 'knob off: no composition line (the default is the child-window page)'
    Assert ($off.Click -eq 0) "knob off: the same click to the host never reaches the page (clicked.txt x$($off.Click))"
    Assert ($off.Wheel -eq 0) "knob off: ...nor the wheel (wheeled.txt x$($off.Wheel))"
    Assert $off.Alive 'knob off: the app survived'
    Complete-TestBody
} finally {
    Remove-Item Env:GHOZTTY_VIEWER_COMP -ErrorAction SilentlyContinue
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
Write-TestVerdict -Label 'T4077 ACCEPTANCE' -Pass $script:pass -Fail $script:fail -Skipped $script:skipped
