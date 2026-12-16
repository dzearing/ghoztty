# T4384 acceptance: a pane header that moves - a divider drag, a blade
# gliding open - lays its title ONCE per frame, never over its own last one.
#
# THE DEFECT. In the elevated (card) style with the desk on the compositor,
# the headers are GDI painters over the desk's OVERLAY (T2544): each pass
# paints a copy of what is on screen and what differs from the desk goes up.
# A glass header lays no fill of its own, so its title is drawn straight over
# whatever the overlay still holds there. The overlay was erased under the
# headers only on a changed-only desk paint (T2835); a whole desk paint erased
# its own clip, and under a divider drag or a blade glide that clip starts
# BELOW the header row. Every pass then drew each title over the last one -
# the night film of T4017 (2026-12-16) showed the opening pane's and its
# neighbour's titles smeared into an unreadable double-struck band for the
# whole glide, and a bolder-than-normal title once it landed.
#
# ORACLE. `GHOZTTY_TEST_OVERLAY_CHECK=1` (debug knob, Window.zig
# `overlayCheck`): every overlay pass is painted a second time over nothing
# but the desk, and the app logs `overlay check stale=<n>` - the pixels the
# real pass left different from that clean rendering. Any non-zero count is
# old ink carried into the frame.
#
# Layout: P | s1 | s2 across a 1500 DIP window, elevated style, the desk and
# the panes on the compositor (GHOZTTY_COMP_PRESENT/CHROME/PANE_TREE). The
# root divider is dragged right past the fold point, so s2 folds into a blade;
# then a click on the blade glides it open. The glide is stretched to 2 s
# (GHOZTTY_STACK_SLIDE_MS) so it spans many passes.
#
# Claims:
#   H1) the overlay route ran: the overlay visual attached, and overlay passes
#       were checked during the drag (3+) and during the glide (3+)
#   H2) every overlay pass during the divider drag and the fold reports
#       stale=0
#   H3) every overlay pass while the blade glides open reports stale=0
#
# -NegativeControl sets GHOZTTY_HEADER_RESEND_OFF=1, which takes the header
# erase away, so H2 and H3 MUST fail.
#
# Runs on the BACKGROUND test desktop; only touches ghoztty processes running
# from this repo's zig-out*.
#
#   powershell -NoProfile -File test\win32\header-overlay-smear.ps1
param([string]$ExePath, [string]$AgentExe, [switch]$NegativeControl, [switch]$Interactive)

. (Join-Path $PSScriptRoot 'lib\CleanSlate.ps1')
$ErrorActionPreference = 'Continue'
$repo = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
$exe = Join-Path $repo 'zig-out\bin\ghoztty.exe'
if ($ExePath) { $exe = $ExePath }
$agent = Join-Path $repo 'zig-out\bin\ghoztty-agent.exe'
if ($AgentExe) { $agent = $AgentExe }

$script:pass = 0
$script:fail = 0
$root = Join-Path $env:TEMP "ghoztty-header-overlay-smear-$PID"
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

$appArgs = @('--config-default-files=false', '--session-persistence=false', '--macos-pane-style=elevated')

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
function Move-To([IntPtr]$top, [int]$fromX, [int]$toX, [int]$y) {
    $steps = 6
    for ($i = 1; $i -le $steps; $i++) {
        $x = [int]($fromX + ($toX - $fromX) * $i / $steps)
        [void](Send-TestMouse -Window $top -Target $top -X $x -Y $y -Action move -HoldMs 0)
        Start-Sleep -Milliseconds 60  # settle: the drag's moves paced apart so each is its own layout pass, which the oracle checks
    }
    Start-Sleep -Milliseconds 400  # settle: the last move's layout pass and its header paint, before the release
}
# Poll until $cond holds or $timeoutMs passes; returns whether it held.
function Wait-Until([scriptblock]$cond, [int]$timeoutMs = 15000) {
    $deadline = (Get-Date).AddMilliseconds($timeoutMs)
    do {
        if (& $cond) { return $true }
        Start-Sleep -Milliseconds 100
    } while ((Get-Date) -lt $deadline)
    return [bool](& $cond)
}
function Get-LogLines { return @(Get-Content -Path $script:errlog -ErrorAction SilentlyContinue) }

# The `overlay check stale=N` oracle lines between two log line indexes.
function Get-Checks([int]$from, [int]$to) {
    $lines = @(Get-LogLines)
    $to = [math]::Min($to, $lines.Count)
    $out = @()
    for ($i = $from; $i -lt $to; $i++) {
        if ($lines[$i] -match 'overlay check stale=(\d+)(?: box=(\S+ \S+))?') {
            $out += [pscustomobject]@{ Stale = [int]$Matches[1]; Box = $Matches[2] }
        }
    }
    return $out
}
function Format-Stale($checks) {
    $bad = @($checks | Where-Object { $_.Stale -gt 0 })
    if ($bad.Count -eq 0) { return "$(@($checks).Count) pass(es), all stale=0" }
    $worst = ($bad | Sort-Object Stale -Descending | Select-Object -First 1)
    return "$($bad.Count) of $(@($checks).Count) pass(es) stale; worst $($worst.Stale) px at $($worst.Box)"
}

# -----------------------------------------------------------------------------

$savedLocalAppData = $env:LOCALAPPDATA
$savedAgentBin = $env:GHOSTTY_LOCAL_AGENT_BIN
$savedPipe = $env:GHOZTTY_PIPE_SUFFIX
$knobs = @('GHOZTTY_COMP_PRESENT', 'GHOZTTY_COMP_CHROME', 'GHOZTTY_COMP_PANE_TREE', 'GHOZTTY_STACK_SLIDE_MS', 'GHOZTTY_TEST_OVERLAY_CHECK', 'GHOZTTY_HEADER_RESEND_OFF')
$saved = @{}
foreach ($k in $knobs) { $saved[$k] = [Environment]::GetEnvironmentVariable($k) }
foreach ($k in @('GHOZTTY_COMP_PRESENT', 'GHOZTTY_COMP_CHROME', 'GHOZTTY_COMP_PANE_TREE', 'GHOZTTY_TEST_OVERLAY_CHECK')) {
    [Environment]::SetEnvironmentVariable($k, '1')
}
$env:GHOZTTY_STACK_SLIDE_MS = "$slideMs"
if ($NegativeControl) { $env:GHOZTTY_HEADER_RESEND_OFF = '1' }
else { Remove-Item env:GHOZTTY_HEADER_RESEND_OFF -ErrorAction SilentlyContinue }
$env:GHOZTTY_PIPE_SUFFIX = "-hdrsmear$PID"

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
    if ($NegativeControl) {
        Say 'NEGATIVE CONTROL: GHOZTTY_HEADER_RESEND_OFF=1 takes the header erase away - H2 and H3 MUST fail'
    }

    Say "== setup: P | s1 | s2, elevated, 1500 DIP wide, glide $slideMs ms"
    $app = Start-OnTestDesktop -Exe $exe -Arguments $appArgs -StdErr $script:errlog
    $top = Wait-TestWindow -ProcessId $app.Pid -Class 'GhozttyWindow'
    if ($top -eq [IntPtr]::Zero) { Write-TestAssertedNothing -Reason 'the app never opened a GhozttyWindow' }
    [void](Wait-Shown $top 1)
    $dpi = [int](Get-TestWindowDpi -Window $top)
    if ($dpi -le 0) { $dpi = 96 }
    $scale = $dpi / 96.0
    [void](Set-TestWindowPos -Window $top -X 0 -Y 0 -Width (Get-TestChromeDip -Dip 1500 -Scale $scale) -Height (Get-TestChromeDip -Dip 700 -Scale $scale))
    Start-Sleep -Milliseconds 800  # settle: the resize relayout lands on the app loop, unobservable from here before the split
    & $exe +split --direction=right --name=s1 | Out-Null
    [void](Wait-Shown $top 2)
    & $exe +split --pane=s1 --direction=right --name=s2 | Out-Null
    $c3 = @(Wait-Shown $top 3)
    if ($c3.Count -ne 3) { Write-TestAssertedNothing -Reason "three columns never came up (got $($c3.Count))" }
    Start-Sleep -Milliseconds 800  # settle: the split's placement pass and the header paint behind it
    $c3 = @(Get-VisiblePanes $top)
    $s2 = $c3[2]
    $x0 = [int](($c3[0].Right + $c3[1].Left) / 2)
    $y = [int](($c3[0].Top + $c3[0].Bottom) / 2)
    # The fold point, as pane-stack-unfold.ps1 derives it (T2295): the row
    # less two minimums (225 DIP) and a gutter.
    $gutter = $c3[1].Left - $c3[0].Right
    $foldAt = $c3[2].Right - 2 * (Get-TestChromeDip -Dip 225 -Scale $scale) - $gutter
    $xFold = [int]($foldAt + (Get-TestChromeDip -Dip 100 -Scale $scale))

    Say '== fold s2: drag the root divider past the fold point and release'
    $logDrag = @(Get-LogLines).Count
    [void](Send-TestMouse -Window $top -Target $top -X $x0 -Y $y -Action down -HoldMs 0)
    Start-Sleep -Milliseconds 150  # settle: the press arms the divider drag before the first move
    Move-To $top $x0 $xFold $y
    [void](Send-TestMouse -Window $top -Target $top -X $xFold -Y $y -Action up -HoldMs 0)
    [void](Wait-Until { $f = @(Get-Panes $top); @($f | Where-Object Visible).Count -eq 2 -and @($f | Where-Object { $_.Hwnd -eq $s2.Hwnd -and -not $_.Visible }).Count -eq 1 } ($slideMs + 6000))
    # The hidden pane window is placed at its blade at once; the fold glide
    # itself is drawn by the compositor and logs no end.
    Start-Sleep -Milliseconds ($slideMs + 800)  # settle: the fold glide runs GHOZTTY_STACK_SLIDE_MS and logs no landing; the click must come after it
    $folded = @(Get-Panes $top)
    $me = @($folded | Where-Object { $_.Hwnd -eq $s2.Hwnd })
    if ($me.Count -ne 1 -or $me[0].Visible -or @($folded | Where-Object Visible).Count -ne 2) {
        Write-TestAssertedNothing -Reason 's2 never folded into a blade (two on show, s2 hidden)'
    }
    $p = $me[0]

    Say '== click s2''s blade: it glides open'
    $logGlide = @(Get-LogLines).Count
    $minStrip = [int][math]::Floor(8 * $scale)
    [void](Send-TestMouse -Window $top -X ($p.Left + [int]($minStrip / 2)) -Y $y)
    [void](Wait-Until { @(Get-LogLines | Select-Object -Skip $logGlide | Where-Object { $_ -match 'stack unfold landed' }).Count -gt 0 } ($slideMs + 6000))
    Start-Sleep -Milliseconds 400  # settle: the landing's own layout pass and header paint, checked as part of the glide
    $after = @(Get-VisiblePanes $top)
    $logEnd = @(Get-LogLines).Count
    Say ("      on show after the glide: {0}" -f $after.Count)

    $lines = @(Get-LogLines)
    $attached = @($lines | Where-Object { $_ -match 'chrome overlay visual attached' }).Count
    $drag = @(Get-Checks $logDrag $logGlide)
    $glide = @(Get-Checks $logGlide $logEnd)
    $glided = @($lines[$logGlide..($logEnd - 1)] | Where-Object { $_ -match 'stack glide first tick' }).Count
    Say ("      drag:  {0}" -f (Format-Stale $drag))
    Say ("      glide: {0}" -f (Format-Stale $glide))

    Assert ($attached -gt 0) "H1: the desk's overlay visual attached ($attached)"
    Assert ($drag.Count -ge 3) "H1: overlay passes checked during the drag and the fold ($($drag.Count), need 3+)"
    Assert ($glided -gt 0 -and $glide.Count -ge 3) "H1: the blade glided open ($glided glide(s)) with overlay passes checked ($($glide.Count), need 3+)"
    Assert ($after.Count -eq 3) "H1: three on show after the glide ($($after.Count))"
    Assert ($drag.Count -gt 0 -and @($drag | Where-Object { $_.Stale -gt 0 }).Count -eq 0) "H2: no header ink carried between passes during the drag ($(Format-Stale $drag))"
    Assert ($glide.Count -gt 0 -and @($glide | Where-Object { $_.Stale -gt 0 }).Count -eq 0) "H3: no header ink carried between passes while the blade glides open ($(Format-Stale $glide))"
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
    foreach ($k in $knobs) { [Environment]::SetEnvironmentVariable($k, $saved[$k]) }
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

if ($script:fail -eq 0 -and -not $NegativeControl) {
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $repo 'scripts\guard-due.ps1') `
        update -Guard header-overlay-smear -Repo $repo 2>&1 | ForEach-Object { Say "  $_" }
}

Say ''
Write-TestVerdict -Label 'T4384 HEADER OVERLAY SMEAR' -Pass $script:pass -Fail $script:fail
