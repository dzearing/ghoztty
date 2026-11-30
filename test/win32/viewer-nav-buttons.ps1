# Viewer nav-bar buttons: tooltips (T639) and Reveal in File Explorer (T1802).
#
# Was viewer-worktree.ps1 (T633) until T3962 deleted the worktree provenance and
# the feedback button it proved (Mac 51905d81f); what is left is the part of it
# that is still product:
#
#   - the address field shows the file's path.
#   - no button registers a feedback tooltip (the button is gone, T3961).
#   - a pane showing a local file carries the Reveal in File Explorer button,
#     pointed at that file and placed after Home; a browser pane has none
#     (T1802).
#   - EVERY present button has a tooltip whose tool rect is its HIT box, and an
#     absent one has no tool at all (T639). Before it, one button of six
#     explained itself; the strings themselves are unit-tested in the none lane
#     (`viewer_nav_layout.label`), so what is left to prove on the box is the
#     registration -- which buttons got a tool, and where it sits.
#
# ORACLE, and why it is the log. The nav bar is native owner-painted chrome
# inside a WebView2-hosting child window, and this runs on the BACKGROUND test
# desktop where CopyFromScreen and SendInput are dead (T233). Nothing out here
# can see a painted button. So the bar states its tooltips (`viewer nav tips`)
# and the pane its Reveal target (`viewer reveal`) in their own stderr, from
# the code paths that hand the bar its buttons.
#
# POSITIVE CONTROLS: every "no button" assertion is paired with a "button" one
# in the same run and against the same app, so a green-and-empty run (the T216
# lesson) is impossible.
#
# Only touches ghoztty processes running from this repo's zig-out*.
#
#   powershell -NoProfile -File test\win32\viewer-nav-buttons.ps1
param(
    [string]$ExePath,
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

# Isolate the IPC endpoint (inherited through CreateProcessW).
$env:GHOZTTY_PIPE_SUFFIX = "-wttest$PID"

. (Join-Path $PSScriptRoot 'lib\TestDesktop.ps1')
# T271/T1768: the shared scorer arms the run, so the guard stamp at the end
# is refused when the body unwound or asserted nothing.
. (Join-Path $PSScriptRoot 'lib\TestScore.ps1')

$script:pass = 0
$script:fail = 0

function Assert([bool]$cond, [string]$label) {
    if ($cond) { $script:pass++; Write-Host "PASS  $label" }
    else { $script:fail++; Write-Host "FAIL  $label" -ForegroundColor Red }
}

function Stop-RepoInstances {
    # T351: one shared, path-exact kill (lib\CleanSlate.ps1) instead of a private
    # copy - the filter this replaced also matched a detached instance running from
    # zig-out-release (T53b), and every copy answered "does the agent go too" alone.
    [void](Stop-RepoGhoztty -Exe $exe -AppOnly -SettleMs 500)
}

function Invoke-Verb([string[]]$VerbArgs) {
    $out = (& $exe @VerbArgs 2>&1 | ForEach-Object { $_.ToString() } | Out-String)
    return [pscustomobject]@{ Code = $LASTEXITCODE; Out = $out }
}

function Get-Data {
    $json = (& $exe +list --json 2>$null | Out-String).Trim()
    if (-not $json) { return $null }
    return ($json | ConvertFrom-Json).data
}

function Get-Leaves($node) {
    if ($node.type -eq 'leaf') { return @($node.terminal) }
    return @(Get-Leaves $node.left) + @(Get-Leaves $node.right)
}

function Get-Win($target) {
    $data = Get-Data
    if (-not $data) { return $null }
    foreach ($w in $data.windows) { if ($w.target -eq $target) { return $w } }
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

# The pane id of a single-pane viewer window, which is the key every log line
# is scoped by. Ids are what the log prints, so nothing here has to guess which
# window a line belongs to.
function Get-OnlyPaneId($target) {
    $w = Get-Win $target
    if (-not $w) { return $null }
    $leaves = @(Get-Leaves $w.tabs[0].splits)
    if ($leaves.Count -ne 1) { return $null }
    return $leaves[0].id
}

# The pane's nav-bar tooltips, from the same stderr oracle and for the same
# reason (T639): owner-painted chrome on a desktop nothing can screenshot. The
# bar logs one line per CHANGE, so the newest describes the strip as it stands.
# Each present button reports both its painted square and the rect its tooltip
# tool was registered with, which is what lets this check the tip follows the
# forgiving HIT box rather than merely existing.
function Get-NavTips($errlog, $paneId) {
    if (-not (Test-Path $errlog)) { return $null }
    if (-not $paneId) { return $null }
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

# The bar syncs its tips from `place`, which follows the pane's own bounds, so
# this waits for the answer rather than sampling once.
function Wait-NavTips($errlog, $paneId) {
    for ($t = 0; $t -lt 40; $t++) {
        $tips = Get-NavTips $errlog $paneId
        if ($tips -and $tips.ContainsKey('back')) { return $tips }
        Start-Sleep -Milliseconds 250
    }
    return (Get-NavTips $errlog $paneId)
}

# A tool rect must COVER its painted square and be strictly bigger than it: the
# design system's hit box exceeds the paint, and a tip that used the paint
# would go quiet in exactly the margin a click still lands in.
function Test-TipIsHitBox($tip) {
    if (-not $tip) { return $false }
    $p = $tip.Paint
    $h = $tip.Tool
    if ($h[0] -gt $p[0] -or $h[1] -gt $p[1] -or $h[2] -lt $p[2] -or $h[3] -lt $p[3]) { return $false }
    return (($h[2] - $h[0]) -gt ($p[2] - $p[0])) -and (($h[3] - $h[1]) -gt ($p[3] - $p[1]))
}

# The pane's LAST reported Reveal in File Explorer state (T1802), from the same
# stderr oracle: `pushRevealFile` logs the file the bar's Reveal button points
# at, or `hidden`, from the exact code path that hands the bar its button.
function Get-RevealState($errlog, $paneId) {
    if (-not (Test-Path $errlog)) { return $null }
    if (-not $paneId) { return $null }
    $hit = $null
    foreach ($line in (Get-Content $errlog -ErrorAction SilentlyContinue)) {
        if ($line -match "viewer reveal pane=$([regex]::Escape($paneId)) button=(\w+) file=(.+)$") {
            $hit = [pscustomobject]@{ Shown = ($Matches[1] -eq 'shown'); File = $Matches[2].Trim() }
        }
    }
    return $hit
}

function Wait-RevealState($errlog, $paneId, [bool]$Shown) {
    for ($t = 0; $t -lt 40; $t++) {
        $s = Get-RevealState $errlog $paneId
        if ($s -and $s.Shown -eq $Shown) { return $s }
        Start-Sleep -Milliseconds 250
    }
    return (Get-RevealState $errlog $paneId)
}

$viewFile = Join-Path $repo 'README.md'
$blank = 'about:blank'
$outside = $env:TEMP

Stop-RepoInstances
Start-TestForegroundWatch
$td = New-TestDesktop -Interactive:$Interactive

try {
    $errlog = Join-Path $env:TEMP "ghoztty-viewer-nav-buttons-stderr-$PID.log"
    Remove-Item $errlog -ErrorAction SilentlyContinue
    $app = Start-OnTestDesktop -Exe $exe -StdErr $errlog -Arguments @('--session-persistence=false')
    Start-Sleep -Seconds 3
    if ($app.Process -and $app.Process.HasExited) { Write-Host 'SETUP FAIL: GUI died at launch'; exit 1 }
    $appPid = $app.Pid
    if ((Wait-TestWindow -ProcessId $appPid -Class 'GhozttyWindow') -eq [IntPtr]::Zero) {
        Write-Host 'SETUP FAIL: no GhozttyWindow'; exit 1
    }

    # --- 1. a file pane ------------------------------------------------------
    $r = Invoke-Verb @('+new-window', '--target=wtfile', "--view=$viewFile")
    Assert ($r.Code -eq 0) "+new-window --view=<file in repo> exits 0 (got $($r.Code))"
    Assert ($null -ne (Wait-Win 'wtfile')) 'the file viewer window exists'
    $filePane = Get-OnlyPaneId 'wtfile'
    Assert ($null -ne $filePane) "the file viewer window has exactly one pane (id '$filePane')"

    # --- 2. the address field shows the file's path --------------------------
    # The field is a real EDIT, read with WM_GETTEXT (T175: a cross-process
    # GetWindowTextW reads a cache the app never writes). Waited for: the bar
    # is filled once the page has loaded.
    $addrs = @()
    for ($t = 0; $t -lt 20; $t++) {
        $addrs = @()
        foreach ($top in @(Get-TestWindows -ProcessId $appPid -Class 'GhozttyWindow')) {
            foreach ($h in @(Get-TestChildWindows -Window ([IntPtr]$top.Hwnd) -Class 'GhozttyViewer')) {
                foreach ($nb in @(Get-TestChildWindows -Window ([IntPtr]$h.Hwnd) -Class 'GhozttyViewerNav')) {
                    foreach ($ed in @(Get-TestChildWindows -Window ([IntPtr]$nb.Hwnd) -Class 'Edit')) {
                        $addrs += (Get-TestControlText ([IntPtr]$ed.Hwnd))
                    }
                }
            }
        }
        if (@($addrs | Where-Object { $_ -eq $viewFile }).Count -ge 1) { break }
        Start-Sleep -Milliseconds 250
    }
    Assert (@($addrs | Where-Object { $_ -eq $viewFile }).Count -ge 1) `
        "the address field shows the file's path (got '$($addrs -join "','")')"

    # --- 2b. every present button carries a tooltip (T639) -------------------
    # The defect: back/forward/reload/home were silent icons. The positive
    # control for the "absent buttons have no tool" half is right here in the
    # same reading.
    $tips = Wait-NavTips $errlog $filePane
    Assert ($null -ne $tips) 'the file pane reported its nav-bar tooltips'
    foreach ($b in @('back', 'forward', 'reload', 'home')) {
        Assert ($tips -and $tips.ContainsKey($b)) "the '$b' button has a tooltip"
        Assert ($tips -and (Test-TipIsHitBox $tips[$b])) `
            "...whose tool rect is '$b's hit box, not its paint"
    }
    # T3961 (Mac 51905d81f): the feedback button is gone, even on a file in a
    # repository, so it registers no tool. The positive control is the four
    # buttons above, read from the same line.
    Assert ($tips -and -not $tips.ContainsKey('feedback')) `
        'a file pane in a repository registers no feedback tooltip (T3961)'
    # The contents toggle exists only in the COMPACT card layout; a full-width
    # window is not one, so its absence here is the "no tool for an absent
    # button" case rather than a missing label.
    Assert ($tips -and -not $tips.ContainsKey('contents')) `
        'a button the strip is not showing has no tooltip tool at all'

    # --- 2c. a local file gets the Reveal in File Explorer button (T1802) ----
    # Presence, target and tooltip only. It is deliberately NOT clicked here:
    # explorer.exe hands the request to the user's own shell, which would open
    # a window on the interactive desktop. What a click asks Explorer for, and
    # the deleted-file fallback, are unit-tested through the pane's link sink.
    $rv = Wait-RevealState $errlog $filePane $true
    Assert ($rv -and $rv.Shown) "a file pane SHOWS the Reveal button (state '$($rv.Shown)')"
    Assert ($rv -and $rv.File -eq $viewFile) `
        "...pointed at the file it is showing (got '$($rv.File)', want '$viewFile')"
    Assert ($tips -and $tips.ContainsKey('reveal')) 'the Reveal button has a tooltip'
    Assert ($tips -and (Test-TipIsHitBox $tips['reveal'])) "...whose tool rect is its hit box"
    Assert ($tips -and $tips.ContainsKey('home') -and $tips.ContainsKey('reveal') -and
        ($tips['reveal'].Paint[0] -gt $tips['home'].Paint[2])) `
        'the Reveal button sits after Home on the strip'

    # --- 4. a browser pane ---------------------------------------------------
    $r = Invoke-Verb @('+new-window', '--target=wtweb', "--view=$blank", "--working-directory=$outside")
    Assert ($r.Code -eq 0) "+new-window --view=$blank --working-directory=<no repo> exits 0 (got $($r.Code))"
    Assert ($null -ne (Wait-Win 'wtweb')) 'the no-repo viewer window exists'
    $webPane = Get-OnlyPaneId 'wtweb'
    Assert ($null -ne $webPane) "the no-repo viewer window has exactly one pane (id '$webPane')"
    # No feedback tooltip (T639/T3961), while the buttons that ARE on the strip
    # still have theirs -- the negative and its control in one reading.
    $webTips = Wait-NavTips $errlog $webPane
    Assert ($null -ne $webTips) 'the no-repo pane reported its nav-bar tooltips'
    Assert ($webTips -and -not $webTips.ContainsKey('feedback')) `
        'the absent feedback button registers no tooltip tool'
    foreach ($b in @('back', 'forward', 'reload', 'home')) {
        Assert ($webTips -and $webTips.ContainsKey($b)) `
            "...while '$b' still has one on the same bar"
    }
    # A browser pane has no file to reveal (T1802): no button, so no tool --
    # the negative to section 2c's positive control, on a pane that reported.
    Assert ($webTips -and -not $webTips.ContainsKey('reveal')) `
        'a browser pane has NO Reveal button tooltip tool'
    $rv = Get-RevealState $errlog $webPane
    Assert (-not ($rv -and $rv.Shown)) 'a browser pane never reported a shown Reveal button'

    # --- 5. a file OUTSIDE any repo still gets Reveal -------------------------
    $outsideFile = Join-Path $outside 'ghoztty-wt-probe.md'
    Set-Content -Path $outsideFile -Value "# probe`n" -Encoding utf8
    $r = Invoke-Verb @('+new-window', '--target=wtout', "--view=$outsideFile", "--working-directory=$repo")
    Assert ($r.Code -eq 0) "+new-window --view=<file outside any repo> exits 0 (got $($r.Code))"
    Assert ($null -ne (Wait-Win 'wtout')) 'the outside-file viewer window exists'
    $outPane = Get-OnlyPaneId 'wtout'
    # Reveal is about the FILE, not the repository: it is there for a file in
    # no working tree too, pointed at that file (T1802).
    $rv = Wait-RevealState $errlog $outPane $true
    Assert ($rv -and $rv.Shown -and $rv.File -eq $outsideFile) `
        "a file outside any repo still gets the Reveal button, at that file (got '$($rv.File)')"

    # --- 6. app survived all of it ------------------------------------------
    Assert (-not ($app.Process -and $app.Process.HasExited)) 'GUI process alive after all scenarios'
    Assert (-not (Test-TestDesktopLeak -ProcessId $appPid)) 'GUI never became visible on the interactive desktop'
    # The try's last statement (body-complete-audit D1): an unwind above skips
    # it, so the verdict reads DID NOT FINISH instead of green.
    Complete-TestBody
} finally {
    Remove-TestDesktop
    Stop-RepoInstances
    Remove-Item $errlog -Force -ErrorAction SilentlyContinue
    Remove-Item (Join-Path $env:TEMP 'ghoztty-wt-probe.md') -Force -ErrorAction SilentlyContinue
}

$fgSeen = @(Stop-TestForegroundWatch)
$leaked = @(Get-TestLaunchedPids | Where-Object { $fgSeen -contains $_ })
Assert ($leaked.Count -eq 0) "no test-desktop app ever became foreground on the interactive desktop (saw $($leaked -join ','))"

Write-Host ''
if ($script:fail -eq 0) {
    # A clean green run stamps the covered files (T783/T1768); red stays due.
    $gdRepo = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $gdRepo 'scripts\guard-due.ps1') `
        update -Guard viewer-nav-buttons -Repo $gdRepo 2>&1 | ForEach-Object { "  $_" }
}
Write-TestVerdict -Label 'VIEWER NAV BUTTONS' -Pass $script:pass -Fail $script:fail
