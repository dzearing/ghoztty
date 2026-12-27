# @parallel-unsafe - red beside other scripts and green alone on 2026-12-27 (T4634 due run), so it runs one at a time beside the workers (scripts/acceptance-parallel.ps1, T1960).
# T3126 acceptance: a pane the user minimized into a blade is still a blade
# after a relaunch (Mac a7fe3e9f8, `aRestoredWindowKeepsItsBlades`).
#
# THE CLAIM. Until T3126 the win32 session layout carried no stack state at
# all: a relaunch laid every row out side by side again wherever it fit, and
# the caret went to whichever pane the rebuild happened to make last. Each tab
# now saves the rows the user collapsed and its focus history
# (`Tab.pane_stack`, panes by leaf position in screen order), re-saves when a
# collapse changes, and a restore takes both back before the window is shown
# and puts the caret in a pane on show - never a blade.
#
# Layout: P | (s1 | (s2 | s3)) in a window 1500 DIP wide, where all four fit
# side by side - so anything minimized after the relaunch was minimized by the
# saved state, not by want of room. Leaf positions: P=0 s1=1 s2=2 s3=3.
#
# A collapse is made by dragging a stack grip, which no script here can do
# without the input desktop, so the collapse is written into the manifest
# between a kill and a relaunch - the manifest is restore's own input, and
# this is the exact shape the app writes (`pane_stack_state.Persisted`).
#
#   A) the row saved collapsed to s1 (start 1, count 1) comes back with s1
#      alone on show, the other three minimized (`+list` and the pane HWNDs
#      agree), and s1 holding the caret (the history says s1 was focused)
#   B) the app re-saved the window itself: the manifest still carries the
#      collapse, written by the app (a marker key the patch planted inside it
#      is gone - the writer drops what it does not know)
#   C) relaunched from the app's OWN manifest, every blade is a blade again
#   D) a history whose newest pane is a blade (s3) still puts the caret on a
#      pane on show (s1): focusing the blade would have brought it back out
#   E) T3177 (Mac dd77885aa): the agent dies under that window and the app
#      recovers it in place - every terminal a fresh surface - and every blade
#      is still a blade, the caret still on s1
#   F) T3204 (Mac `switchingBackDoesNotReplayTheStack`): in single-window
#      mode, with the history naming the blade s3 first, a switch to another
#      workspace and back leaves the row exactly as it was - s1 the only pane
#      on show in every sample of the shared window, the caret on s1, no
#      stack glide and no blade brought out by focus in the app's log
#   H) T4578 (Mac 9bc4487641): a row saved with blades in its MIDDLE (s1, s2
#      tucked between P and s3) comes back with them as blades, and the
#      app re-saves `tucked`; run between C and D, which then read the row
#      as C left it
#   G) T3210: a `+split --focus` aimed into the PARKED workspace's collapsed
#      row puts that workspace back on show with the new pane on show and
#      holding the caret; the split's parked layout already brought it out,
#      so the adopt turn keeps the caret there (moved_off_strip=false)
#
# -NegativeControl leaves the collapse OUT of the manifest: claim A must then
# fail (every pane on show), proving the harness can tell the difference.
#
# Hermetic: per-run LOCALAPPDATA, per-run agent binary override, a private IPC
# pipe suffix, and it only ever kills ghoztty processes launched from this
# repo's zig-out. Runs on the BACKGROUND test desktop.
#
#   powershell -NoProfile -File test\win32\session-blades.ps1
param(
    [string]$ExePath,
    [string]$AgentExe,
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
$root = Join-Path $env:TEMP "ghoztty-session-blades-$PID"

. (Join-Path $PSScriptRoot 'lib\TestDesktop.ps1')
. (Join-Path $PSScriptRoot 'lib\BuildMode.ps1')
. (Join-Path $PSScriptRoot 'lib\TestScore.ps1')
. (Join-Path $PSScriptRoot 'lib\ChromeGeometry.ps1')
. (Join-Path $PSScriptRoot 'lib\PaneCapture.ps1')   # Invoke-GhozttyIpc (section F)

function Assert([bool]$cond, [string]$label) {
    if ($cond) { $script:pass++; Write-Host "PASS  $label" }
    else { $script:fail++; Write-Host "FAIL  $label" -ForegroundColor Red }
}
function Say($m) { Write-Host $m }

function Stop-RepoInstances { [void](Stop-RepoGhoztty -Exe $exe -SettleMs 700) }

# Persistence ON: the manifest restore path is the subject.
$appArgs = @('--config-default-files=false', '--session-persistence=true', '--macos-pane-style=flat')

function Start-App([string]$StdErr) {
    $app = if ($StdErr) { Start-OnTestDesktop -Exe $exe -Arguments $appArgs -KeepWindowPlacement -StdErr $StdErr }
    else { Start-OnTestDesktop -Exe $exe -Arguments $appArgs -KeepWindowPlacement }
    $t = Wait-TestWindow -ProcessId $app.Pid -Class 'GhozttyWindow'
    if ($t -eq [IntPtr]::Zero) { Write-TestAssertedNothing -Reason 'the app never opened a GhozttyWindow' }
    $script:app = $app
    $script:top = $t
}

function Stop-App {
    if ($script:app) { Stop-Process -Id $script:app.Pid -Force -ErrorAction SilentlyContinue }
    Start-Sleep -Milliseconds 800
}

function Get-VisiblePanes([IntPtr]$top) {
    return @(Get-TestChildWindows -Window $top -Class 'GhozttyTerminal' | Where-Object Visible)
}

# Wait until exactly `$n` pane HWNDs are visible.
function Wait-Shown([IntPtr]$top, [int]$n, [int]$timeoutSec = 20) {
    $deadline = (Get-Date).AddSeconds($timeoutSec)
    do {
        $v = @(Get-VisiblePanes $top)
        if ($v.Count -eq $n) { return $v }
        Start-Sleep -Milliseconds 300
    } while ((Get-Date) -lt $deadline)
    return @(Get-VisiblePanes $top)
}

# Every terminal leaf `+list --json` reports, as Name / Focused / Minimized.
function Get-ListLeaves {
    $raw = (& $exe +list --json 2>$null) -join "`n"
    $out = New-Object System.Collections.ArrayList
    try { $doc = $raw | ConvertFrom-Json } catch { return }
    $walk = {
        param($node)
        if ($null -eq $node) { return }
        if ($node.type -eq 'leaf') {
            $t = $node.terminal
            [void]$out.Add([pscustomobject]@{ Name = [string]$t.name; Focused = [bool]$t.focused; Minimized = ($t.minimized -eq $true) })
        } else {
            & $walk $node.left
            & $walk $node.right
        }
    }
    $doc.data.windows | ForEach-Object { $_.tabs | ForEach-Object { & $walk $_.splits } }
    return $out.ToArray()
}

# The restored window, read until it reports four panes (a restore re-attaches
# its sessions one by one).
function Wait-ListLeaves([int]$timeoutSec = 20) {
    $deadline = (Get-Date).AddSeconds($timeoutSec)
    do {
        $leaves = @(Get-ListLeaves)
        if ($leaves.Count -eq 4) { return $leaves }
        Start-Sleep -Milliseconds 400
    } while ((Get-Date) -lt $deadline)
    return @(Get-ListLeaves)
}

function Format-Leaves($leaves) {
    return (($leaves | ForEach-Object { "$(if ($_.Name) { $_.Name } else { 'P' })$(if ($_.Minimized) { '[min]' })$(if ($_.Focused) { '*' })" }) -join ' ')
}

# s1 alone on show, the other three blades, and s1 holding the caret.
function Assert-Blades([string]$claim) {
    $shown = @(Wait-Shown $script:top 1)
    $leaves = @(Wait-ListLeaves)
    Say ("      +list: {0}; {1} pane HWND(s) visible" -f (Format-Leaves $leaves), $shown.Count)
    Assert ($leaves.Count -eq 4) "${claim}: the window came back with four panes (got $($leaves.Count))"
    $min = @($leaves | Where-Object Minimized)
    Assert ($min.Count -eq 3) "${claim}: three panes come back minimized into blades (got $($min.Count))"
    $s1 = @($leaves | Where-Object { $_.Name -eq 's1' })
    Assert ($s1.Count -eq 1 -and -not $s1[0].Minimized) "${claim}: s1 is the pane on show"
    Assert ($s1.Count -eq 1 -and $s1[0].Focused) "${claim}: s1 holds the caret"
    Assert (@($min | Where-Object Focused).Count -eq 0) "${claim}: no blade holds the caret"
    Assert ($shown.Count -eq 1) "${claim}: exactly one pane HWND is on show (got $($shown.Count))"
}

function Read-Manifest { if (Test-Path $script:manifest) { [System.IO.File]::ReadAllText($script:manifest) } else { '' } }
function Write-Manifest([string]$text) {
    # No BOM: the JSON parser rejects one, and restore would silently fall
    # back to a fresh window (session-restore-maximized.ps1 measured it).
    [System.IO.File]::WriteAllText($script:manifest, $text, (New-Object System.Text.UTF8Encoding $false))
}

# -----------------------------------------------------------------------------

$savedLocalAppData = $env:LOCALAPPDATA
$savedAgentBin = $env:GHOSTTY_LOCAL_AGENT_BIN
$savedPipe = $env:GHOZTTY_PIPE_SUFFIX
$env:GHOZTTY_PIPE_SUFFIX = "-sessionblades$PID"

Stop-RepoInstances
New-Item -ItemType Directory -Force $root | Out-Null
$tmp = Join-Path $root 'app'
New-Item -ItemType Directory -Force (Get-GhozttyAgentStateDir -Root $tmp) | Out-Null
$script:manifest = Get-GhozttySessionLayoutPath -Root $tmp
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
        Say 'NEGATIVE CONTROL: the collapse is left out of the manifest - claim A MUST fail'
    }

    # ---- setup: P | (s1 | (s2 | s3)), 1500 DIP wide, persisted ---------------
    Say '== setup: P | (s1 | (s2 | s3))'
    Start-App
    Start-Sleep -Milliseconds 800
    $dpi = [int](Get-TestWindowDpi -Window $top)
    for ($i = 0; $i -lt 10; $i++) {
        Start-Sleep -Milliseconds 400
        $again = [int](Get-TestWindowDpi -Window $top)
        if ($again -eq $dpi) { break }
        $dpi = $again
    }
    if ($dpi -le 0) { $dpi = 96 }
    $scale = $dpi / 96.0
    [void](Set-TestWindowPos -Window $top -X 0 -Y 0 -Width (Get-TestChromeDip -Dip 1500 -Scale $scale) -Height (Get-TestChromeDip -Dip 700 -Scale $scale))
    Start-Sleep -Seconds 2
    & $exe +split --direction=right --name=s1 | Out-Null
    Start-Sleep -Milliseconds 800
    & $exe +split --pane=s1 --direction=right --name=s2 | Out-Null
    Start-Sleep -Milliseconds 800
    & $exe +split --pane=s2 --direction=right --name=s3 | Out-Null
    $c4 = @(Wait-Shown $top 4)
    if ($c4.Count -ne 4) { Write-TestAssertedNothing -Reason "four panes never came up on show at 1500 DIP (got $($c4.Count))" }
    $before = @(Wait-ListLeaves)
    Say ("      +list before: {0}" -f (Format-Leaves $before))
    Assert (@($before | Where-Object Minimized).Count -eq 0) 'setup: all four fit side by side at 1500 DIP - nothing minimized by want of room'

    # The manifest holds four attached panes before the kill.
    $deadline = (Get-Date).AddSeconds(20)
    do {
        Start-Sleep -Milliseconds 400
        $text = Read-Manifest
        $sids = ([regex]::Matches($text, '"session_id"\s*:\s*"[0-9a-f]{32}"')).Count
    } while ($sids -lt 4 -and (Get-Date) -lt $deadline)
    if ($sids -lt 4) { Write-TestAssertedNothing -Reason "the manifest never recorded four attached panes (got $sids)" }
    Stop-App

    # ---- A: the collapse comes back -------------------------------------------
    Say '== A: a row saved collapsed to s1'
    $text = Read-Manifest
    $tabs = ([regex]::Matches($text, '"active"\s*:\s*true')).Count
    if ($tabs -ne 1) { Write-TestAssertedNothing -Reason "expected one active tab in the manifest (got $tabs)" }
    $stack = '"pane_stack":{"rows":[{"leaves":[0,1,2,3],"start":1,"count":1}],"recency":[1,0],"t3126_marker":1}'
    # The app already writes a `pane_stack` for a tab with a focus history (no
    # rows yet): REPLACE it. A second key fails the whole manifest with
    # DuplicateField and restore silently falls back to the agent's copy
    # (measured while writing this script).
    $existing = '"pane_stack"\s*:\s*\{\s*"rows"\s*:\s*\[\s*\]\s*,\s*"recency"\s*:\s*\[[^\]]*\]\s*\}'
    if ($NegativeControl) {
        $text = [regex]::Replace($text, (',\s*' + $existing), '')
    } elseif ($text -match $existing) {
        $text = [regex]::Replace($text, $existing, $stack)
    } else {
        $text = [regex]::Replace($text, '"active"\s*:\s*true', ('"active":true,' + $stack))
    }
    Assert (([regex]::Matches($text, '"pane_stack"')).Count -eq $(if ($NegativeControl) { 0 } else { 1 })) 'A setup: the manifest carries exactly the stack state this section means'
    Write-Manifest $text
    Assert (([System.IO.File]::ReadAllBytes($script:manifest))[0] -eq 0x7B) 'A setup: patched manifest starts with { (no BOM)'
    Start-App
    Assert-Blades 'A'

    # ---- B: the app saved it again itself -------------------------------------
    Say '== B: the app re-saves the collapse'
    $deadline = (Get-Date).AddSeconds(15)
    do {
        Start-Sleep -Milliseconds 400
        $saved = Read-Manifest
    } while ($saved -match 't3126_marker' -and (Get-Date) -lt $deadline)
    Assert ($saved -notmatch 't3126_marker') 'B: the app rewrote the manifest (the planted marker is gone)'
    Assert ($saved -match '"pane_stack"\s*:\s*\{\s*"rows"\s*:\s*\[\s*\{\s*"leaves"\s*:\s*\[\s*0\s*,\s*1\s*,\s*2\s*,\s*3\s*\]\s*,\s*"start"\s*:\s*1\s*,\s*"count"\s*:\s*1') `
        'B: the rewrite carries the collapse: leaves 0-3, start 1, count 1'
    Assert ($saved -match '"recency"\s*:\s*\[\s*1\b') 'B: ...and the focus history, s1 first'
    Stop-App

    # ---- C: from the app's own manifest ---------------------------------------
    Say '== C: relaunched from what the app wrote'
    Start-App
    Assert-Blades 'C'
    Stop-App

    # ---- H: blades in the MIDDLE of the row come back (T4578) -----------------
    # Mac 9bc4487641 `aRestoredRowKeepsItsMidRowBlades`: the whole row's hull
    # on show (start 0, count 4) with s1 and s2 tucked between P and s3. Before
    # T4578 the row saved only its hull, so the middle blades came back open.
    # The row is put back as C left it afterwards, so D onward read the same.
    if ($NegativeControl) {
        Say '== H: skipped under -NegativeControl (the manifest has no row to tuck)'
    } else {
        Say '== H: a row saved with two mid-row blades (s1, s2)'
        $text = Read-Manifest
        $rowC = '"start"\s*:\s*1\s*,\s*"count"\s*:\s*1'
        $patched = [regex]::Replace($text, $rowC, '"start":0,"count":4,"tucked":[1,2],"t4578_marker":1')
        $patched = [regex]::Replace($patched, '"recency"\s*:\s*\[[^\]]*\]', '"recency":[0,3]')
        Assert ($patched -match '"tucked":\[1,2\]') 'H setup: the row patched to its hull with s1 and s2 tucked'
        Write-Manifest $patched
        Start-App
        $shown = @(Wait-Shown $script:top 2)
        $leaves = @(Wait-ListLeaves)
        Say ("      +list: {0}; {1} pane HWND(s) visible" -f (Format-Leaves $leaves), $shown.Count)
        $byName = @{}; foreach ($l in $leaves) { $byName[$l.Name] = $l }
        Assert ($leaves.Count -eq 4) "H: the window came back with four panes (got $($leaves.Count))"
        Assert ($byName['s1'] -and $byName['s1'].Minimized -and $byName['s2'] -and $byName['s2'].Minimized) 'H: s1 and s2 come back as blades in the middle of the row'
        Assert ($byName['s3'] -and -not $byName['s3'].Minimized) 'H: s3, at the row end, is on show'
        Assert (@($leaves | Where-Object Minimized).Count -eq 2) "H: exactly two blades (got $(@($leaves | Where-Object Minimized).Count))"
        Assert ($shown.Count -eq 2) "H: two pane HWNDs on show (got $($shown.Count))"
        Assert (@($leaves | Where-Object { $_.Minimized -and $_.Focused }).Count -eq 0) 'H: no blade holds the caret'
        $deadline = (Get-Date).AddSeconds(15)
        do {
            Start-Sleep -Milliseconds 400
            $saved = Read-Manifest
        } while ($saved -match 't4578_marker' -and (Get-Date) -lt $deadline)
        Assert ($saved -notmatch 't4578_marker') 'H: the app rewrote the manifest (the planted marker is gone)'
        Assert ($saved -match '"start"\s*:\s*0\s*,\s*"count"\s*:\s*4\s*,\s*"tucked"\s*:\s*\[\s*1\s*,\s*2\s*\]') 'H: the rewrite still carries the mid-row blades (tucked [1,2])'
        Stop-App
        $text = Read-Manifest
        $restored = [regex]::Replace($text, '"start"\s*:\s*0\s*,\s*"count"\s*:\s*4\s*,\s*"tucked"\s*:\s*\[[^\]]*\]', '"start":1,"count":1')
        $restored = [regex]::Replace($restored, '"recency"\s*:\s*\[[^\]]*\]', '"recency":[1,0]')
        Assert ($restored -match '"start":1,"count":1') 'H teardown: the row is put back as C left it'
        Write-Manifest $restored
    }

    # ---- D: a blade newest in the history never takes the caret ----------------
    Say '== D: the history names a blade (s3) first'
    $text = Read-Manifest
    $patched = [regex]::Replace($text, '"recency"\s*:\s*\[[^\]]*\]', '"recency":[3,1]')
    Assert ($patched -ne $text) 'D setup: the history patched to s3, then s1'
    Write-Manifest $patched
    Start-App
    Assert-Blades 'D'
    $leaves = @(Get-ListLeaves)
    $s3 = @($leaves | Where-Object { $_.Name -eq 's3' })
    Assert ($s3.Count -eq 1 -and $s3[0].Minimized -and -not $s3[0].Focused) 'D: s3 stays a blade, without the caret'
    Stop-App

    # ---- E: an in-place recovery keeps every blade (T3177) ---------------------
    # Mac dd77885aa: "in-place recovery keeps the window's collapses and focuses
    # a pane on show". The recovery swaps every terminal for a fresh surface,
    # and the stack state names panes by surface, so before T3177 the row came
    # back side by side. Kill ONLY this run's agent (its command line names this
    # run's state dir - never the user's, never another test's) and read the
    # window again once the app logs the rebuild.
    Say '== E: the agent dies under a collapsed row; the window recovers in place'
    $appLog = Join-Path $root 'app-e.err'
    Start-App -StdErr $appLog
    Assert-Blades 'E setup'
    # cleanslate-exempt: kills only THIS run's agent, matched by the run's state dir on its command line, to make the app recover in place
    $agents = @(Get-CimInstance Win32_Process -Filter "Name='ghoztty-agent.exe'" |
        Where-Object { $_.CommandLine -like "*$tmp*" })
    Assert ($agents.Count -eq 1) "E setup: exactly one agent belongs to this run (got $($agents.Count))"
    $mark = if (Test-Path $appLog) { (Get-Item $appLog).Length } else { 0 }
    foreach ($a in $agents) { Stop-Process -Id $a.ProcessId -Force -ErrorAction SilentlyContinue }
    # The rebuild frees the old surfaces between `re-dialed` and `rebuilt`
    # (agent-recovery.ps1's T2876 oracle): four `surface closed` lines there are
    # the proof the panes really were replaced, so E is not vacuous.
    $closed = -1
    $deadline = (Get-Date).AddSeconds(45)
    do {
        Start-Sleep -Milliseconds 300
        $t = ''
        try {
            $fs = [System.IO.File]::Open($appLog, 'Open', 'Read', 'ReadWrite')
            try { [void]$fs.Seek($mark, 'Begin'); $t = (New-Object System.IO.StreamReader($fs)).ReadToEnd() } finally { $fs.Dispose() }
        } catch { }
        $iDial = $t.IndexOf('in-place recovery: re-dialed')
        $iDone = if ($iDial -ge 0) { $t.IndexOf('in-place recovery: rebuilt', $iDial) } else { -1 }
        if ($iDone -ge 0) { $closed = ([regex]::Matches($t.Substring($iDial, $iDone - $iDial), 'surface closed')).Count }
    } while ($closed -lt 0 -and (Get-Date) -lt $deadline)
    Assert ($closed -ge 4) "E: the recovery rebuilt the window in place, replacing all four terminals (surfaces closed: $closed)"
    Start-Sleep -Milliseconds 1500
    Assert-Blades 'E'
    Stop-App

    # ---- F: single-window mode - a switch away and back replays nothing (T3204)
    # Mac `switchingBackDoesNotReplayTheStack`: a workspace whose row has
    # blades comes back on show exactly as it was left - the same panes on
    # show, no glide. The adopt turn (T3194, Window.adoptWindow) puts the
    # caret on the tab's focused pane before its first layout and never on a
    # blade (`caretPaneOnShow`); laid out with the caret on a blade, the tab
    # featured that blade's run and the row replayed out and back in. The
    # history is patched to name a blade (s3) first again, the shape that can
    # leave a strip as the tab's focused pane.
    Say '== F: single-window mode - a switch away and back keeps every blade'
    $text = Read-Manifest
    $patched = [regex]::Replace($text, '"recency"\s*:\s*\[[^\]]*\]', '"recency":[3,1]')
    Assert ($patched -match '"recency":\[3,1\]') 'F setup: the history names the blade s3 first'
    Write-Manifest $patched
    $appLog = Join-Path $root 'app-f.err'
    $savedArgs = $appArgs
    $appArgs = $appArgs + @('--macos-window-mode=single')
    try { Start-App -StdErr $appLog } finally { $appArgs = $savedArgs }
    $ws = Invoke-GhozttyIpc -Action 'workspaces' -Arguments @('--op=state')
    $homeWs = if ($ws) { [string]$ws.data.active } else { '' }
    Assert ($ws -and $ws.data.mode -eq 'single' -and $homeWs) "F setup: the app runs in single-window mode (mode='$(if ($ws) { $ws.data.mode })', on show='$homeWs')"
    Assert-Blades 'F setup'
    $s1Hwnd = @(Get-VisiblePanes $top)[0].Hwnd

    # Away: a second workspace takes the one window.
    $r = Invoke-GhozttyIpc -Action 'new-window' -Arguments @('--target=blades-away', '--focus')
    Assert ($r -and $r.success) 'F: +new-window --target=blades-away --focus succeeds'
    $deadline = (Get-Date).AddSeconds(10)
    do {
        Start-Sleep -Milliseconds 300
        $ws = Invoke-GhozttyIpc -Action 'workspaces' -Arguments @('--op=state')
        $away = @(Get-VisiblePanes $top)
    } while ((Get-Date) -lt $deadline -and -not ($ws -and [string]$ws.data.active -eq 'blades-away' -and $away.Count -eq 1 -and $away[0].Hwnd -ne $s1Hwnd))
    Assert ($ws -and [string]$ws.data.active -eq 'blades-away') "F: the second workspace is on show (active='$(if ($ws) { $ws.data.active })')"
    Assert ($away.Count -eq 1 -and $away[0].Hwnd -ne $s1Hwnd) "F: the shared window shows only its pane ($($away.Count) visible)"
    Start-Sleep -Milliseconds 800

    # Back, watching the window the whole way: every sample of the shared
    # window's visible panes, and the app log from the switch on.
    $mark = if (Test-Path $appLog) { (Get-Item $appLog).Length } else { 0 }
    $r = Invoke-GhozttyIpc -Action 'workspaces' -Arguments @('--op=show', "--target=$homeWs")
    Assert ($r -and [string]$r.data.active -eq $homeWs) "F: $homeWs is back on show (active='$(if ($r) { $r.data.active })')"
    $samples = 0; $maxShown = 0; $seenS1 = $false; $others = 0
    $until = (Get-Date).AddMilliseconds(1500)
    while ((Get-Date) -lt $until) {
        $v = @(Get-VisiblePanes $top)
        $samples++
        if (@($v | Where-Object { $_.Hwnd -eq $s1Hwnd }).Count -gt 0) { $seenS1 = $true }
        if ($seenS1) {
            if ($v.Count -gt $maxShown) { $maxShown = $v.Count }
            $others += @($v | Where-Object { $_.Hwnd -ne $s1Hwnd }).Count
        }
        Start-Sleep -Milliseconds 15
    }
    Say "      $samples samples over 1.5 s; most panes on show at once after s1 came back: $maxShown"
    Assert ($seenS1 -and $maxShown -eq 1 -and $others -eq 0) "F: from the moment s1 came back, s1 was the only pane on show - no blade slid out (max $maxShown, $others stray sighting(s))"
    $t = ''
    try {
        $fs = [System.IO.File]::Open($appLog, 'Open', 'Read', 'ReadWrite')
        try { [void]$fs.Seek($mark, 'Begin'); $t = (New-Object System.IO.StreamReader($fs)).ReadToEnd() } finally { $fs.Dispose() }
    } catch { }
    $caret = [regex]::Match($t, 'workspace adopt caret pane=\S* moved_off_strip=(true|false)')
    Assert $caret.Success "F: the adopt turn placed the caret ($(if ($caret.Success) { $caret.Value } else { 'no caret line' }))"
    $glides = ([regex]::Matches($t, 'stack glide landing timer')).Count
    Assert ($glides -eq 0) "F: no stack glide ran on the way back (glides landed: $glides)"
    $outByFocus = ([regex]::Matches($t, 'stacked pane brought on show by focus')).Count
    Assert ($outByFocus -eq 0) "F: no blade was brought on show by focus ($outByFocus)"
    # +list names every workspace in single-window mode: close the parked one
    # in place, then the row reads exactly as it did before the switch.
    $r = Invoke-GhozttyIpc -Action 'close' -Arguments @('--target=blades-away')
    Assert ($r -and $r.success) 'F: +close --target=blades-away (parked) succeeds'
    Start-Sleep -Milliseconds 800
    Assert-Blades 'F'

    # ---- G: the adopt turn moves the caret off a blade (T3210) ----------------
    # F's restore already corrects the history, so its adopt turn logs
    # moved_off_strip=false. T3210 looked for a path that leaves a blade as a
    # parked workspace's focused pane at the hand-off, and this is the closest
    # one: a focused split aimed INTO the parked workspace's collapsed row
    # makes the new pane the tab's focused pane while it is parked, and
    # `--focus` then puts the workspace on show (IpcHandlers.focusTarget: the
    # switch first, the pane after). Measured: the split's own layout of the
    # parked workspace notes that focus and brings s4 on show, so the adopt
    # turn finds it on show and keeps it (moved_off_strip=false). Every path
    # that moves a parked workspace's focused pane lays it out, so the adopt
    # correction is a guard no live path reaches; its choice is unit-tested
    # in pane_stack_state.zig ("a caret handed back to a folded strip goes to
    # the pane on show"). This section holds the outcome: the workspace comes
    # back with s4 on show holding the caret, and no blade holds it.
    Say '== G: a focused split into the parked row - the adopt turn moves the caret off the blade'
    $r = Invoke-GhozttyIpc -Action 'new-window' -Arguments @('--target=blades-away2', '--focus')
    Assert ($r -and $r.success) 'G setup: +new-window --target=blades-away2 --focus succeeds'
    $deadline = (Get-Date).AddSeconds(10)
    do {
        Start-Sleep -Milliseconds 300
        $ws = Invoke-GhozttyIpc -Action 'workspaces' -Arguments @('--op=state')
    } while ((Get-Date) -lt $deadline -and -not ($ws -and [string]$ws.data.active -eq 'blades-away2'))
    Assert ($ws -and [string]$ws.data.active -eq 'blades-away2') "G setup: the second workspace is on show, $homeWs parked (active='$(if ($ws) { $ws.data.active })')"
    $mark = if (Test-Path $appLog) { (Get-Item $appLog).Length } else { 0 }
    $r = Invoke-GhozttyIpc -Action 'split' -Arguments @('--pane=s2', '--direction=right', '--name=s4', '--focus')
    Assert ($r -and $r.success) 'G: +split --pane=s2 --name=s4 --focus into the parked row succeeds'
    $deadline = (Get-Date).AddSeconds(10)
    do {
        Start-Sleep -Milliseconds 300
        $ws = Invoke-GhozttyIpc -Action 'workspaces' -Arguments @('--op=state')
        $leaves = @(Get-ListLeaves)
        $s4 = @($leaves | Where-Object { $_.Name -eq 's4' })
    } while ((Get-Date) -lt $deadline -and -not ($ws -and [string]$ws.data.active -eq $homeWs -and $s4.Count -eq 1 -and $s4[0].Focused))
    Say ("      +list: {0}" -f (Format-Leaves $leaves))
    Assert ($ws -and [string]$ws.data.active -eq $homeWs) "G: --focus put $homeWs back on show (active='$(if ($ws) { $ws.data.active })')"
    $t = ''
    try {
        $fs = [System.IO.File]::Open($appLog, 'Open', 'Read', 'ReadWrite')
        try { [void]$fs.Seek($mark, 'Begin'); $t = (New-Object System.IO.StreamReader($fs)).ReadToEnd() } finally { $fs.Dispose() }
    } catch { }
    $made = [regex]::Match($t, 'IPC \+split: .* pane=(\S+) name=s4 ')
    Assert $made.Success "G: the app logged the split that made s4 ($(if ($made.Success) { $made.Groups[1].Value } else { 'no +split line' }))"
    $caret = [regex]::Match($t, 'workspace adopt caret pane=(\S*) moved_off_strip=(true|false)')
    $s4Id = if ($made.Success) { $made.Groups[1].Value } else { '?' }
    Assert ($caret.Success -and $caret.Groups[1].Value -eq $s4Id -and $caret.Groups[2].Value -eq 'false') `
        "G: the adopt turn kept the caret on s4 - the split's parked layout had already brought it on show ($(if ($caret.Success) { $caret.Value } else { 'no caret line' }))"
    Assert ($s4.Count -eq 1 -and $s4[0].Focused -and -not $s4[0].Minimized) "G: the deliberate focus that followed brought s4 on show with the caret"
    Assert (@($leaves | Where-Object { $_.Minimized -and $_.Focused }).Count -eq 0) 'G: no blade holds the caret'
    Stop-App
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

if ($script:fail -eq 0 -and -not $NegativeControl) {
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $repo 'scripts\guard-due.ps1') `
        update -Guard session-blades -Repo $repo 2>&1 | ForEach-Object { Say "  $_" }
}

Say ''
Write-TestVerdict -Label 'T3126 SESSION BLADES' -Pass $script:pass -Fail $script:fail -MinPass 66
