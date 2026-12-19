# T4305 acceptance: `+split --tab` adds a pane TAB to the anchor's place, and
# `+list --json` reports `tab_group` / `tab_index` / `tab_active` (Mac
# 1a796976b1). It is also the first route that makes a tab on a RUNNING app
# from a script, so it carries the on-box half of T4303 (layout: a tab behind
# the one on show is hidden at the SAME frame; a focus shows it; closing the
# shown tab shows the one before it; a stash leaves the other on show) and
# of T4304 (the header draws a strip of tabs).
#
# @parallel-unsafe - beside three other workers its frame-identity claims
# (A/C/D/E "at the place's same frame") read a pane mid-relayout and fail 7
# of 35; alone it is ALL PASS (acceptance-parallel 2026-12-18, T3485 turn).
#
# THE GAP. Before T4305 a Windows CLI answered `+split: unknown flag --tab`
# while `+split --help` documented it, and `+list --json` never carried the
# three tab fields, so nothing outside the app could make or see a tab.
#
# ORACLE. The CLI's reply text and `+list --json` (Mac's names and types),
# plus geometry and IDENTITY of the terminal child HWNDs, never pixels. A
# switch between tabs must move nothing: every terminal's rect is the
# place's rect before and after (T4303 "switching moves no pixel").
#
# Claims, over one app run (one terminal P to start):
#   A) `+split --tab --name=t1` (no --focus) exits 0 and replies
#      "created tab 't1' ... it is a tab behind the one on show (pass --focus
#      to show it)"; P stays the one terminal on show, at its old rect; t1's
#      HWND exists, hidden, at that SAME rect
#   B) `+list --json`: P is tab_group 0 / tab_index 0 / tab_active true, t1 is
#      0 / 1 / false; and the header logs a strip of two tabs (T4304)
#   C) `+split --tab --focus --name=t2` replies "created tab 't2'" with no
#      "behind" clause, and t2 is the one on show at the same rect; its index
#      is right after the tab that was on show (P 0, t2 1, t1 2)
#   D) `+split --name=t1 --focus` (the idempotent focus) puts t1 on show, at
#      the same rect, with no other terminal on show (T4303 focus-shows)
#   E) `+close --target=t1 --force` on the shown tab shows the tab before it
#      (t2), still at the same rect
#   F) `+stash --target=t2` leaves P on show as a plain pane: one terminal
#      left in the place, and +list carries no tab fields at all
#   G) an untabbed pane never carried the fields (P before claim A)
#
# -NegativeControl inverts claim A's reply check to "the reply says pane, not
# tab" - the pre-T4305 shape - and MUST fail.
#
# Runs on the BACKGROUND test desktop and never takes the user's foreground -
# asserted at the end. Only touches ghoztty processes running from this
# repo's zig-out*.
#
#   powershell -NoProfile -File test\win32\pane-tab-split.ps1
param([string]$ExePath, [switch]$NegativeControl, [switch]$Interactive)

. (Join-Path $PSScriptRoot 'lib\CleanSlate.ps1')
$ErrorActionPreference = 'Stop'
$repo = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
$exe = Join-Path $repo 'zig-out\bin\ghoztty.exe'
if (-not (Test-Path $exe)) { $exe = 'D:\git\ghoztty\zig-out\bin\ghoztty.exe' }
if ($ExePath) { $exe = $ExePath }
$env:GHOZTTY_PIPE_SUFFIX = "-pts$PID"
$errlog = Join-Path $env:TEMP "ghoztty-pane-tab-split-stderr-$PID.log"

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

function Get-Term([IntPtr]$top, [int64]$hwnd) {
    foreach ($t in (Get-Terms $top)) { if ($t.Hwnd -eq $hwnd) { return $t } }
    return $null
}

function Test-SameRect($a, $b) {
    return ($null -ne $a) -and ($null -ne $b) -and $a.Left -eq $b.Left -and $a.Top -eq $b.Top -and
    $a.Width -eq $b.Width -and $a.Height -eq $b.Height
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

# Every leaf object in `+list --json`: anything carrying both `id` and `pid`.
function Get-Leaves {
    $raw = (& $exe +list --json | Out-String).Trim()
    if (-not $raw) { return , @() }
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
    try { & $walk ($raw | ConvertFrom-Json) } catch { return , @() }
    return , $out.ToArray()
}
function Get-LeafByName($leaves, [string]$name) {
    foreach ($l in $leaves) { if ([string]$l.name -eq $name) { return $l } }
    return $null
}
function Get-LeafById($leaves, [string]$id) {
    foreach ($l in $leaves) { if ([string]$l.id -eq $id) { return $l } }
    return $null
}
function Test-HasTab($leaf) {
    if ($null -eq $leaf) { return $false }
    $n = @($leaf.PSObject.Properties.Name)
    return ($n -contains 'tab_group') -or ($n -contains 'tab_index') -or ($n -contains 'tab_active')
}
function Test-Tab($leaf, [int]$group, [int]$index, [bool]$active) {
    if (-not (Test-HasTab $leaf)) { return $false }
    return ([int]$leaf.tab_group -eq $group) -and ([int]$leaf.tab_index -eq $index) -and
    ($leaf.tab_active -is [bool]) -and ([bool]$leaf.tab_active -eq $active)
}
function Show-Leaves($leaves) {
    foreach ($l in $leaves) {
        $t = if (Test-HasTab $l) { "tab_group=$($l.tab_group) tab_index=$($l.tab_index) tab_active=$($l.tab_active)" } else { '(no tab fields)' }
        Write-Host ("      leaf name={0} {1}" -f $l.name, $t)
    }
}

function Invoke-Cli([string[]]$cliArgs) {
    # The reply is stdout; stderr is left alone (a redirected native call under
    # Stop turns any stderr line into a terminating error).
    $out = (& $exe @cliArgs | Out-String).Trim()
    return [pscustomobject]@{ Exit = $LASTEXITCODE; Text = $out }
}

Stop-RepoInstances
Remove-Item (Get-GhozttySessionLayoutPath -Root $env:LOCALAPPDATA) -Force -ErrorAction SilentlyContinue
Remove-Item $errlog -ErrorAction SilentlyContinue

Start-TestForegroundWatch
$td = New-TestDesktop -Interactive:$Interactive

try {
    if ($NegativeControl) {
        Write-Host 'NEGATIVE CONTROL: claim A''s reply is inverted to "says pane, not tab" - this run MUST fail'
    }

    $app = Start-OnTestDesktop -Exe $exe -StdErr $errlog -Arguments @(
        '--config-default-files=false', '--macos-pane-style=flat', '--macos-pane-header=true',
        '--session-persistence=false')
    $appPid = [int]$app.Pid
    Start-Sleep -Seconds 3  # settle: a launch that dies does so in its first seconds; checked just below
    if ($app.Process -and $app.Process.HasExited) { Write-TestAssertedNothing -Reason 'GUI died at launch' }
    $top = Wait-TestWindow -ProcessId $appPid -Class 'GhozttyWindow'
    if ($top -eq [IntPtr]::Zero) { Write-TestAssertedNothing -Reason 'top window not found' }
    Set-TestWindowSize -Window $top -Width 1200 -Height 800 | Out-Null
    Start-Sleep -Milliseconds 600  # settle: the resize relays the window before the first read

    $first = Get-Shown $top
    if ($first.Count -ne 1) { Write-TestAssertedNothing -Reason "the app opened $($first.Count) terminals on show, not one" }
    $P = $first[0]
    $leaves0 = Get-Leaves
    if ($leaves0.Count -ne 1) { Write-TestAssertedNothing -Reason "+list --json listed $($leaves0.Count) panes, not one" }
    $pId0 = [string]$leaves0[0].id
    Write-Host ("      P hwnd={0} at {1},{2} {3}x{4} id={5}" -f $P.Hwnd, $P.Left, $P.Top, $P.Width, $P.Height, $pId0)

    # G) an untabbed pane carries none of the three fields
    Assert (-not (Test-HasTab $leaves0[0])) 'G: an untabbed pane has no tab_group / tab_index / tab_active'

    # ---------------------------------------------------------------
    # A) +split --tab, no --focus: behind the tab on show, same frame
    # ---------------------------------------------------------------
    $stripAt = Get-LogCount 'pane header tabs n=2'
    $r = Invoke-Cli @('+split', '--tab', '--name=t1')
    Write-Host "      reply: $($r.Text)"
    Assert ($r.Exit -eq 0) "A: +split --tab exits 0 (exit $($r.Exit))"
    if ($NegativeControl) {
        Assert ($r.Text -match "^created pane 't1'") 'A (inverted): the reply calls it a pane'
    } else {
        Assert ($r.Text -match "^created tab 't1' \(") 'A: the reply calls it a tab, by name'
        Assert ($r.Text.EndsWith('; it is a tab behind the one on show (pass --focus to show it)')) 'A: the reply says it is behind the tab on show'
    }
    [void](Wait-Cond { (Get-Terms $top).Count -eq 2 } 6000)
    Start-Sleep -Milliseconds 600  # settle: an ABSENCE of movement is the claim, so the layout gets time to move something
    $all = Get-Terms $top
    $shown = Get-Shown $top
    $t1 = @($all | Where-Object { $_.Hwnd -ne $P.Hwnd })
    Assert ($all.Count -eq 2) "A: two terminals exist ($($all.Count))"
    Assert ($shown.Count -eq 1 -and $shown[0].Hwnd -eq $P.Hwnd) 'A: P is still the one terminal on show'
    Assert ((Test-SameRect $shown[0] $P)) 'A: P did not move or resize'
    Assert ($t1.Count -eq 1 -and -not $t1[0].Visible) 'A: t1 exists, hidden'
    Assert ($t1.Count -eq 1 -and (Test-SameRect $t1[0] $P)) ("A: t1 is mounted at the place's own frame ({0})" -f $(if ($t1.Count) { "$($t1[0].Left),$($t1[0].Top) $($t1[0].Width)x$($t1[0].Height)" } else { 'none' }))
    $t1Hwnd = if ($t1.Count) { $t1[0].Hwnd } else { 0 }

    # ---------------------------------------------------------------
    # B) +list --json and the header strip
    # ---------------------------------------------------------------
    $leaves = Get-Leaves
    Show-Leaves $leaves
    $lp = Get-LeafById $leaves $pId0
    $l1 = Get-LeafByName $leaves 't1'
    Assert (Test-Tab $lp 0 0 $true) 'B: P is tab_group 0, tab_index 0, tab_active true'
    Assert (Test-Tab $l1 0 1 $false) 'B: t1 is tab_group 0, tab_index 1, tab_active false'
    [void](Wait-Cond { (Get-LogCount 'pane header tabs n=2') -gt $stripAt } 3000)
    Assert ((Get-LogCount 'pane header tabs n=2') -gt $stripAt) 'B: the header painted a strip of two tabs (T4304)'

    # ---------------------------------------------------------------
    # C) +split --tab --focus: on show, after the tab that was on show
    # ---------------------------------------------------------------
    $r = Invoke-Cli @('+split', '--tab', '--focus', '--name=t2')
    Write-Host "      reply: $($r.Text)"
    Assert ($r.Exit -eq 0) "C: +split --tab --focus exits 0 (exit $($r.Exit))"
    Assert ($r.Text -match "^created tab 't2' \(" -and $r.Text -notmatch 'behind') 'C: the reply names the tab and no "behind" clause'
    [void](Wait-Cond { (Get-Terms $top).Count -eq 3 } 6000)
    [void](Wait-Cond { $s = Get-Shown $top; $s.Count -eq 1 -and $s[0].Hwnd -ne $P.Hwnd -and $s[0].Hwnd -ne $t1Hwnd } 3000)
    Start-Sleep -Milliseconds 400  # settle: an ABSENCE of movement is the claim
    $shown = Get-Shown $top
    $t2Hwnd = if ($shown.Count -eq 1) { $shown[0].Hwnd } else { 0 }
    Assert ($shown.Count -eq 1 -and $t2Hwnd -ne $P.Hwnd -and $t2Hwnd -ne $t1Hwnd) 'C: t2 is the one terminal on show'
    Assert ($shown.Count -eq 1 -and (Test-SameRect $shown[0] $P)) 'C: at the place''s same frame'
    Assert ((Test-SameRect (Get-Term $top $P.Hwnd) $P)) 'C: P, now hidden, kept its frame'
    $leaves = Get-Leaves
    Show-Leaves $leaves
    Assert (Test-Tab (Get-LeafById $leaves $pId0) 0 0 $false) 'C: P is index 0, not active'
    Assert (Test-Tab (Get-LeafByName $leaves 't2') 0 1 $true) 'C: t2 is index 1 (right after the tab on show), active'
    Assert (Test-Tab (Get-LeafByName $leaves 't1') 0 2 $false) 'C: t1 moved to index 2, not active'

    # ---------------------------------------------------------------
    # D) a focus on the hidden tab shows it, moving nothing
    # ---------------------------------------------------------------
    $r = Invoke-Cli @('+split', '--name=t1', '--focus')
    Write-Host "      reply: $($r.Text)"
    Assert ($r.Exit -eq 0) "D: the idempotent +split --name=t1 --focus exits 0 (exit $($r.Exit))"
    [void](Wait-Cond { $s = Get-Shown $top; $s.Count -eq 1 -and $s[0].Hwnd -eq $t1Hwnd } 3000)
    Start-Sleep -Milliseconds 400  # settle: an ABSENCE of movement is the claim
    $shown = Get-Shown $top
    Assert ($shown.Count -eq 1 -and $shown[0].Hwnd -eq $t1Hwnd) 'D: t1 is now the one terminal on show'
    Assert ($shown.Count -eq 1 -and (Test-SameRect $shown[0] $P)) 'D: at the place''s same frame'
    $moved = @((Get-Terms $top) | Where-Object { -not (Test-SameRect $_ $P) })
    Assert ($moved.Count -eq 0) "D: no terminal left the place's frame ($($moved.Count) moved)"
    Assert (Test-Tab (Get-LeafByName (Get-Leaves) 't1') 0 2 $true) 'D: +list says t1 is the tab on show'

    # ---------------------------------------------------------------
    # E) closing the shown tab shows the one before it
    # ---------------------------------------------------------------
    $r = Invoke-Cli @('+close', '--target=t1', '--force')
    Write-Host "      reply: $($r.Text)"
    Assert ($r.Exit -eq 0) "E: +close --force on the shown tab exits 0 (exit $($r.Exit))"
    [void](Wait-Cond { (Get-Terms $top).Count -eq 2 } 6000)
    [void](Wait-Cond { $s = Get-Shown $top; $s.Count -eq 1 -and $s[0].Hwnd -eq $t2Hwnd } 3000)
    $shown = Get-Shown $top
    Assert ($shown.Count -eq 1 -and $shown[0].Hwnd -eq $t2Hwnd) 'E: t2, the tab before it, is on show'
    Assert ($shown.Count -eq 1 -and (Test-SameRect $shown[0] $P)) 'E: at the place''s same frame'
    $leaves = Get-Leaves
    Assert (Test-Tab (Get-LeafById $leaves $pId0) 0 0 $false) 'E: +list: P index 0, not active'
    Assert (Test-Tab (Get-LeafByName $leaves 't2') 0 1 $true) 'E: +list: t2 index 1, active'

    # ---------------------------------------------------------------
    # F) stashing the shown tab leaves the other on show, untabbed
    # ---------------------------------------------------------------
    $r = Invoke-Cli @('+stash', '--target=t2')
    Write-Host "      reply: $($r.Text)"
    Assert ($r.Exit -eq 0) "F: +stash on the shown tab exits 0 (exit $($r.Exit))"
    [void](Wait-Cond { $s = Get-Shown $top; $s.Count -eq 1 -and $s[0].Hwnd -eq $P.Hwnd } 3000)
    $shown = Get-Shown $top
    Assert ($shown.Count -eq 1 -and $shown[0].Hwnd -eq $P.Hwnd) 'F: P is on show'
    $leaves = Get-Leaves
    Show-Leaves $leaves
    $tabbed = @($leaves | Where-Object { Test-HasTab $_ })
    Assert ($tabbed.Count -eq 0) "F: no pane carries tab fields once the group has one member left ($($tabbed.Count))"

    Complete-TestBody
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
        update -Guard pane-tab-split -Repo $repo 2>&1 | ForEach-Object { "  $_" }
}

Write-Host ''
Write-TestVerdict -Label 'T4305 PANE TAB SPLIT' -Pass $script:pass -Fail $script:fail
