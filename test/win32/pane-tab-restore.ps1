# T4306 acceptance: pane TABS survive an app restart - the same groups, the
# same tab order, the same tab on show, every member re-attached to its
# session.
#
# THE CLAIM. T4303/T4305 brought pane tabs (several panes sharing one place,
# one on show) to Windows, but the session manifest did not record them, so
# after a restart every member came back laid out side by side. T4306 writes
# a per-leaf `pane_tab` ({group, index, active?}, Mac 1a796976b1
# `Leaf.paneTab`) and the restore re-groups the rebuilt panes after the stash.
#
# Layout: P, then `+split right` -> s1, then two tabs on s1's place:
# `+split --pane=s1 --tab --name=t1` (behind s1) and
# `+split --pane=s1 --tab --focus --name=t2` (on show, right after s1). So the
# right half is one place holding s1, t2, t1 in that order with t2 on show.
#
# Claims:
#   A) before the quit, the manifest records s1 {group 0, index 0}, t2
#      {0, 1, active}, t1 {0, 2}, and P with no pane_tab
#   B) after a kill + relaunch (the agent keeps the sessions), +list --json
#      reports the same tab_group / tab_index / tab_active for s1, t2, t1, and
#      none for P
#   C) exactly two pane HWNDs are on screen (P and the tab on show), and the
#      two tabs behind it are hidden at the place's size
#   D) the relaunch rewrites the manifest with the SAME groups (the restored
#      live state, read back), and every pane re-attached its session
#   E) the restored group is live: `+split --name=t1 --focus` puts t1 on show
#      and the hidden tab is a LIVE terminal
#
# -NegativeControl inverts claim B for t2 to "t2 is not a tab after the
# restart" - the answer a manifest without pane_tab gives - and MUST fail.
#
# Hermetic: per-run LOCALAPPDATA, per-run agent binary override, a private IPC
# pipe suffix, and it only ever kills ghoztty processes launched from this
# repo's zig-out. Runs on the BACKGROUND test desktop.
#
#   powershell -NoProfile -File test\win32\pane-tab-restore.ps1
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
$root = Join-Path $env:TEMP "ghoztty-pane-tab-restore-$PID"

. (Join-Path $PSScriptRoot 'lib\TestDesktop.ps1')
. (Join-Path $PSScriptRoot 'lib\PaneLiveness.ps1')
. (Join-Path $PSScriptRoot 'lib\BuildMode.ps1')
. (Join-Path $PSScriptRoot 'lib\TestScore.ps1')

function Assert([bool]$cond, [string]$label) {
    if ($cond) { $script:pass++; Write-Host "PASS  $label" }
    else { $script:fail++; Write-Host "FAIL  $label" -ForegroundColor Red }
}
function Say($m) { Write-Host $m }

function Stop-RepoInstances { [void](Stop-RepoGhoztty -Exe $exe -SettleMs 700) }
function Stop-AppOnly { [void](Stop-RepoGhoztty -Exe $exe -AppOnly -SettleMs 900) }

# The pane header is pinned on: a tab group's strip lives in it.
$appArgs = @('--config-default-files=false', '--macos-pane-header=true')

function Start-App {
    # persistence: on (default) - the first launch records the manifest in a
    # throwaway $env:LOCALAPPDATA and the relaunch restores it; that restore IS
    # the claim, so the flag would erase the fixture.
    $app = Start-OnTestDesktop -Exe $exe -Arguments $appArgs
    if ((Wait-TestWindow -ProcessId $app.Pid -Class 'GhozttyWindow') -eq [IntPtr]::Zero) {
        Write-TestAssertedNothing -Reason 'the app never opened a GhozttyWindow'
    }
    return $app
}

# ---- live state (+list --json) -----------------------------------------------

# Every leaf object in `+list --json`: anything carrying both `id` and `pid`.
function Get-Leaves {
    $raw = (& $exe +list --json 2>$null | Out-String).Trim()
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
function Get-LeafById($leaves, [string]$id) {
    foreach ($l in $leaves) { if ([string]$l.id -eq $id) { return $l } }
    return $null
}
function Get-LeafByName($leaves, [string]$name) {
    foreach ($l in $leaves) { if ([string]$l.name -eq $name) { return $l } }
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
function Show-Tab($leaf) {
    if (-not (Test-HasTab $leaf)) { return '(no tab fields)' }
    return "tab_group=$($leaf.tab_group) tab_index=$($leaf.tab_index) tab_active=$($leaf.tab_active)"
}
function Wait-Leaves([scriptblock]$pred, [int]$timeoutSec = 30) {
    $deadline = (Get-Date).AddSeconds($timeoutSec)
    do {
        $ls = Get-Leaves
        if (& $pred $ls) { return $ls }
        Start-Sleep -Milliseconds 400
    } while ((Get-Date) -lt $deadline)
    return (Get-Leaves)
}

function Get-Panes([IntPtr]$top) { @(Get-TestChildWindows -Window $top -Class 'GhozttyTerminal') }

# ---- manifest ----------------------------------------------------------------

function Manifest-Path { return (Get-GhozttySessionLayoutPath -Root $tmp) }

# pane id -> { Session, Tab } for every leaf ("g/i/a" or "" for none), or
# $null when unreadable.
function Read-ManifestPanes {
    $p = Manifest-Path
    if (-not (Test-Path $p)) { return $null }
    try { $m = Get-Content $p -Raw | ConvertFrom-Json } catch { return $null }
    $map = @{}
    foreach ($w in @($m.windows)) {
        foreach ($tab in @($w.tabs)) {
            foreach ($n in @($tab.nodes)) {
                if (-not $n.leaf -or -not $n.leaf.pane_id) { continue }
                $l = $n.leaf
                $t = ''
                if ($l.PSObject.Properties.Name -contains 'pane_tab' -and $null -ne $l.pane_tab) {
                    $act = ($l.pane_tab.PSObject.Properties.Name -contains 'active') -and ($l.pane_tab.active -eq $true)
                    $t = '{0}/{1}/{2}' -f [int]$l.pane_tab.group, [int]$l.pane_tab.index, $(if ($act) { 'a' } else { '-' })
                }
                $map[[string]$l.pane_id] = [pscustomobject]@{ Session = [string]$l.session_id; Tab = $t }
            }
        }
    }
    return $map
}

# Waits until the manifest records exactly `$want` (pane id -> "g/i/a" or "")
# with a session id on every listed pane.
function Wait-ManifestTabs([hashtable]$want, [int]$timeoutSec = 30, [datetime]$after = [datetime]::MinValue) {
    $deadline = (Get-Date).AddSeconds($timeoutSec)
    $last = $null
    do {
        $p = Manifest-Path
        if ((Test-Path $p) -and (Get-Item $p).LastWriteTimeUtc -gt $after) {
            $m = Read-ManifestPanes
            $last = $m
            if ($m -and $m.Count -eq $want.Count) {
                $ok = $true
                foreach ($k in $want.Keys) {
                    if (-not $m.ContainsKey($k) -or -not $m[$k].Session -or $m[$k].Tab -ne $want[$k]) { $ok = $false; break }
                }
                if ($ok) { return $m }
            }
        }
        Start-Sleep -Milliseconds 400
    } while ((Get-Date) -lt $deadline)
    if ($last) {
        foreach ($k in $last.Keys) { Say ("      manifest {0}: tab='{1}' session={2}" -f $k, $last[$k].Tab, $last[$k].Session) }
    }
    return $null
}

# -----------------------------------------------------------------------------

$savedLocalAppData = $env:LOCALAPPDATA
$savedAgentBin = $env:GHOSTTY_LOCAL_AGENT_BIN
$savedPipe = $env:GHOZTTY_PIPE_SUFFIX
$env:GHOZTTY_PIPE_SUFFIX = "-panetabrestore$PID"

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
        Say 'NEGATIVE CONTROL: claim B is inverted to "t2 is not a tab after the restart" - this run MUST fail'
    }

    # ---- setup: P | [s1, t2*, t1] -------------------------------------------
    Say '== setup: P | one place holding s1, t2 (on show), t1'
    $app = Start-App
    [void](Wait-Leaves { param($ls) $ls.Count -eq 1 } 30)
    & $exe +split --direction=right --name=s1 | Out-Null
    [void](Wait-Leaves { param($ls) $null -ne (Get-LeafByName $ls 's1') } 30)
    & $exe +split --pane=s1 --tab --name=t1 | Out-Null
    [void](Wait-Leaves { param($ls) $null -ne (Get-LeafByName $ls 't1') } 30)
    & $exe +split --pane=s1 --tab --focus --name=t2 | Out-Null
    $l0 = Wait-Leaves { param($ls) $ls.Count -eq 4 -and $null -ne (Get-LeafByName $ls 't2') } 30
    if ($l0.Count -ne 4) { Write-TestAssertedNothing -Reason "the four panes never came up (got $($l0.Count))" }
    $idS1 = [string](Get-LeafByName $l0 's1').id
    $idT1 = [string](Get-LeafByName $l0 't1').id
    $idT2 = [string](Get-LeafByName $l0 't2').id
    $idP = [string](@($l0 | Where-Object { @($idS1, $idT1, $idT2) -notcontains [string]$_.id })[0].id)
    Assert ($idP -and $idS1 -and $idT1 -and $idT2) "setup: four pane ids (P=$idP s1=$idS1 t1=$idT1 t2=$idT2)"
    foreach ($nm in 's1', 't2', 't1') { Say ("      before: {0} {1}" -f $nm, (Show-Tab (Get-LeafByName $l0 $nm))) }
    $setupOk = (Test-Tab (Get-LeafByName $l0 's1') 0 0 $false) -and (Test-Tab (Get-LeafByName $l0 't2') 0 1 $true) -and
        (Test-Tab (Get-LeafByName $l0 't1') 0 2 $false) -and -not (Test-HasTab (Get-LeafById $l0 $idP))
    Assert $setupOk 'setup: s1, t2 (on show), t1 share one place in that order before the quit'
    Assert (@($l0 | Where-Object { $_.minimized }).Count -eq 0) 'setup: nothing is minimized before the quit'
    if (-not $setupOk) { Write-TestAssertedNothing -Reason 'the tab group never formed as set up' }

    $want = @{ $idP = ''; $idS1 = '0/0/-'; $idT2 = '0/1/a'; $idT1 = '0/2/-' }
    $mQuit = Wait-ManifestTabs $want 40
    Assert ($null -ne $mQuit) 'A: the manifest records s1 0/0, t2 0/1 active, t1 0/2, and P with no pane_tab'
    if ($null -eq $mQuit) { Write-TestAssertedNothing -Reason 'the manifest never recorded the tab group' }
    $sessions = @{}
    foreach ($id in @($idP, $idS1, $idT1, $idT2)) { $sessions[$id] = $mQuit[$id].Session }
    $mtimeQuit = (Get-Item (Manifest-Path)).LastWriteTimeUtc

    # ---- restart ------------------------------------------------------------
    Say '== restart: kill the app (agent stays), relaunch'
    foreach ($r in $script:GhozttyTestDesktopLaunches) { if ($r.Pid -eq $app.Pid) { $r.Killed = $true } }
    Stop-AppOnly
    $app2 = Start-App
    $top = Wait-TestWindow -ProcessId $app2.Pid -Class 'GhozttyWindow'
    $lR = Wait-Leaves { param($ls) $ls.Count -eq 4 -and (Test-HasTab (Get-LeafById $ls $idT2)) } 60
    Assert ($lR.Count -eq 4) "restart: all four panes came back (got $($lR.Count))"
    # The restore applies the groups once the tab is whole; wait for the layout
    # pass that hides the two tabs behind the shown one (or give up and let
    # claim C say what it saw).
    $deadline = (Get-Date).AddSeconds(15)
    do {
        $ps = @(Get-Panes $top)
        if ($ps.Count -eq 4 -and @($ps | Where-Object Visible).Count -eq 2) { break }
        Start-Sleep -Milliseconds 300
    } while ((Get-Date) -lt $deadline)
    $lR = Get-Leaves
    $s1 = Get-LeafById $lR $idS1; $t1 = Get-LeafById $lR $idT1; $t2 = Get-LeafById $lR $idT2; $pL = Get-LeafById $lR $idP
    Say ("      after: s1 {0} | t2 {1} | t1 {2} | P {3}" -f (Show-Tab $s1), (Show-Tab $t2), (Show-Tab $t1), (Show-Tab $pL))
    if ($NegativeControl) {
        Assert (-not (Test-HasTab $t2)) 'NEGATIVE: t2 is not a tab after the restart'
    } else {
        Assert (Test-Tab $t2 0 1 $true) 'B: t2 is tab_group 0, tab_index 1, tab_active true after the restart'
    }
    Assert (Test-Tab $s1 0 0 $false) 'B: s1 is tab_group 0, tab_index 0, tab_active false'
    Assert (Test-Tab $t1 0 2 $false) 'B: t1 is tab_group 0, tab_index 2, tab_active false'
    Assert (-not (Test-HasTab $pL)) 'B: P is not a tab'
    # T4628: the restore splits the panes in one at a time, and the half-built
    # four-pane row used to fold P away to make room before the tabs regrouped.
    $mini = @($lR | Where-Object { $_.minimized } | ForEach-Object { $_.id })
    Assert ($null -ne $pL -and $mini.Count -eq 0) "B: nothing was minimized by the restart (minimized: $(if ($mini.Count) { $mini -join ' ' } else { 'none' }))"

    $panes = @(Get-Panes $top)
    $vis = @($panes | Where-Object Visible)
    $hidden = @($panes | Where-Object { -not $_.Visible })
    foreach ($w in $panes) {
        Say ("      pane hwnd {0}: visible={1} {2},{3} {4}x{5}" -f $w.Hwnd, $w.Visible, $w.Left, $w.Top, $w.Width, $w.Height)
    }
    Assert ($vis.Count -eq 2) "C: exactly two pane HWNDs are on screen, P and the tab on show (got $($vis.Count) of $($panes.Count))"
    if ($vis.Count -eq 2 -and $hidden.Count -eq 2) {
        $shown = @($vis | Sort-Object Left)[1]
        foreach ($h in $hidden) {
            Say ("      shown tab {0}x{1}; hidden tab {2}x{3}" -f $shown.Width, $shown.Height, $h.Width, $h.Height)
            Assert ([math]::Abs($h.Width - $shown.Width) -le 2 -and [math]::Abs($h.Height - $shown.Height) -le 2) `
                'C: a tab behind the shown one is hidden at the place''s size'
        }
    } else {
        Assert $false "C: two hidden tab HWNDs beside two visible panes (got $($hidden.Count) hidden)"
    }

    $mR = Wait-ManifestTabs $want 30 $mtimeQuit
    Assert ($null -ne $mR) 'D: the relaunch rewrote the manifest with the same tab group (s1 0/0, t2 0/1 active, t1 0/2)'
    if ($mR) {
        foreach ($id in @($idP, $idS1, $idT1, $idT2)) {
            Assert ($mR[$id].Session -eq $sessions[$id]) "D: pane $id re-attached its session ($($sessions[$id]))"
        }
    }

    Assert (Test-PaneLive -Exe $exe -Target $idT1 -Tmp $root -Tag 'HIDDENTAB') `
        'E: the hidden tab t1 is LIVE after the restart'
    & $exe +split --name=t1 --focus | Out-Null
    $lE = Wait-Leaves { param($ls) Test-Tab (Get-LeafById $ls $idT1) 0 2 $true } 10
    Assert (Test-Tab (Get-LeafById $lE $idT1) 0 2 $true) 'E: +split --name=t1 --focus puts t1 on show in the restored group'
    Assert (Test-Tab (Get-LeafById $lE $idT2) 0 1 $false) 'E: t2 goes behind it'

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
        update -Guard pane-tab-restore -Repo $repo 2>&1 | ForEach-Object { Say "  $_" }
}

Say ''
Write-TestVerdict -Label 'T4306 PANE TAB RESTORE' -Pass $script:pass -Fail $script:fail
