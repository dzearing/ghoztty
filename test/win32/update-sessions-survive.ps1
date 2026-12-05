# T4101 acceptance: after an in-app update, EVERY session comes back - the
# long-lived full-screen program the user was working in included.
#
# THE REPORT (user, 2026-12-04): "upon update, agent sessions seem to resume
# EXCEPT the primary claude session. Why just one fails is weird." T4089 gave
# the restore one log line per pane, so the next field occurrence names the
# pane and the reason. This is the other half: reproduce the user's shape
# through the REAL update path and test each hypothesis T4089 filed.
#
# THE SHAPE, built the way a user's box looks on the morning of an update:
#   * two windows; the startup window holds two plain shells (s1 | s2)
#   * a second window `wnode`, focused LAST so the relaunch restores it first,
#     holding the two shapes a "main Claude session" takes on this box:
#       s3  a shell the user typed `node tui.js` into (Claude Code started
#           from a prompt: node is a GRANDCHILD of the holder)
#       s4  a pane whose COMMAND is node (the go-loop's own main session is a
#           commanded session: argv is a .cmd running `claude`)
#     both are full-screen: the TUI enters the alternate screen, puts stdin in
#     raw mode, redraws every second, and writes every key it receives to a
#     file - so "the input is bound" is measured by the program, not by a
#     picture of it
#   * the update itself is a real one between two DIFFERENT published
#     releases (OldTag -> NewTag) under a throwaway product identity: the app
#     stages the newer package from a canned feed, the applier is armed on the
#     live pid, the app is closed the installer's way, msiexec upgrades the
#     product, the applier relaunches - and because the agent binary changed,
#     the running agent hands itself off to the new build (T907) with the
#     holders still serving
#
# THE HYPOTHESES (T4089), and the assert that answers each:
#   (a) the session is in-process (no holder_pipe), so the agent restart at
#       update kills it                                -> B8 holder_pipe per session
#   (b) its holder runs from INSTALLDIR and msiexec / the Restart Manager
#       closes it                                      -> G1 every holder pid survives
#   (c) the last-focused window restores first and races the agent handoff
#                                                      -> G3 per-pane verdicts, G4 order
#   (d) node's process tree is killed by a job          -> G2 both node pids survive
#   (e) the alternate screen comes back but the input is not re-bound
#                                                      -> G6/G7 the TUIs receive keys
# and again AFTER the agent hands off to the new build (section I), since the
# handoff can land after the relaunched app has already attached.
#
# preflight: none - the binaries come out of PUBLISHED MSIs, so they are
# release builds by definition and `Assert-GhozttyIsolatedBuild` would refuse
# them. Isolation is `-ReleaseSandbox` (own pipe, own agent lineage, own
# LOCALAPPDATA) plus a throwaway product identity in its own directory, which
# section H measures against the user's install on every run. Same contract as
# test\win32\update-graceful.ps1, whose sections A-F this follows.
#
# persistence: ON by design - sessions surviving the update is the subject.
# Every launch runs under the per-run sandbox LOCALAPPDATA.
#
# isolation: full - private pipe suffix, private agent lineage, per-run
# LOCALAPPDATA, and a product identity that is not the user's.
#
#   powershell -NoProfile -File test\win32\update-sessions-survive.ps1

param(
    [string]$Identity = 'GhozttyT4101Test',
    # Two REAL consecutive releases. Both carry the installer-close code
    # (T1204) and the self-handoff (T907); NewTag carries T4089's per-pane
    # restore lines, which section G reads.
    [string]$OldTag = 'win-v1.57.15',
    [string]$NewTag = 'win-v1.57.16',
    [int]$HandoffWaitSec = 240,
    [switch]$Interactive,
    [switch]$KeepInstall
)
$ErrorActionPreference = 'Continue'
Set-StrictMode -Off

$realLocalAppData = $env:LOCALAPPDATA

. (Join-Path $PSScriptRoot 'lib\CleanSlate.ps1')
$env:GHOZTTY_NO_STARTUP_ESCAPE = '1'
. (Join-Path $PSScriptRoot 'lib\Isolation.ps1')
. (Join-Path $PSScriptRoot 'lib\TestDesktop.ps1')
. (Join-Path $PSScriptRoot 'lib\PaneLiveness.ps1')
. (Join-Path $PSScriptRoot 'lib\ThrowawayProduct.ps1')
. (Join-Path $PSScriptRoot 'lib\UserInstallSentinel.ps1')
. (Join-Path $PSScriptRoot 'lib\TestScore.ps1')

[void](Set-GhozttyTestIsolation -Tag 't4101' -ReleaseSandbox)
$env:GHOZTTY_TEST_ALLOW_RELEASE = '1'
$env:GHOZTTY_URL_SCHEME = 'off'

$repo = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
$work = Join-Path $env:TEMP 'ghoztty-t4101'
New-Item -ItemType Directory -Force $work | Out-Null
$run = Join-Path $work "run-$PID"
New-Item -ItemType Directory -Force $run | Out-Null

$oldVer = $OldTag -replace '^win-v', ''
$newVer = $NewTag -replace '^win-v', ''
$installDir = Get-ThrowawayInstallDir -RealLocalAppData $realLocalAppData -Identity $Identity
$userInstallDir = Get-ThrowawayUserInstallDir -RealLocalAppData $realLocalAppData
$stagingDir = Join-Path $env:LOCALAPPDATA 'ghoztty\updates'
$testExe = Join-Path $installDir 'ghoztty.exe'
$cli = $testExe

$script:pass = 0
$script:fail = 0
$script:skip = 0
function Assert([bool]$cond, [string]$label) {
    if ($cond) { $script:pass++; Write-Host "PASS  $label" }
    else { $script:fail++; Write-Host "FAIL  $label" -ForegroundColor Red }
}
function Skip([string]$label) { $script:skip++; Write-Host "SKIP  $label" -ForegroundColor Yellow }

$WM_QUERYENDSESSION = 0x0011
$WM_ENDSESSION = 0x0016
$ENDSESSION_CLOSEAPP = 1

# --- helpers ---------------------------------------------------------------

$script:cliSeq = 0
# One CLI verb through cmd.exe with a bounded wait; returns @{Code; Out}.
function Invoke-Cli([string]$ArgsLine, [int]$TimeoutSec = 20) {
    $script:cliSeq++
    $out = Join-Path $run "cli-$($script:cliSeq).txt"
    $code = Invoke-LivenessCli $cli $ArgsLine $out $TimeoutSec
    $txt = ''
    if (Test-Path $out) { try { $txt = [IO.File]::ReadAllText($out) } catch { $txt = '' } }
    return @{ Code = $code; Out = $txt }
}

# Every terminal pane the app lists: name, pane id, session id, window id.
function Get-ListedPanes {
    $raw = Get-GhozttyListRaw -Exe $cli
    $panes = @()
    $j = $null
    try { $j = $raw | ConvertFrom-Json } catch { return $panes }
    $wins = if ($null -ne $j.data) { $j.data.windows } else { $j.windows }
    foreach ($w in @($wins | ForEach-Object { $_ })) {
        foreach ($t in @($w.tabs | ForEach-Object { $_ })) {
            foreach ($p in @(Get-SplitLeaves $t.splits)) {
                if (-not $p) { continue }
                $panes += [pscustomobject]@{
                    Name    = "$($p.name)"
                    Id      = "$($p.id)"
                    Session = "$($p.session_id)"
                    Window  = "$($w.name)"
                }
            }
        }
    }
    return $panes
}

# The terminals of a +list --json split tree (leaf.terminal; viewers carry none).
function Get-SplitLeaves($node) {
    if ($null -eq $node) { return @() }
    if ($node.type -eq 'leaf') { if ($node.terminal) { return @($node.terminal) } else { return @() } }
    if ($node.type -eq 'split') { return @(Get-SplitLeaves $node.left) + @(Get-SplitLeaves $node.right) }
    return @()
}

function Find-PaneBySession([object[]]$Panes, [string]$Sid) {
    foreach ($p in $Panes) { if ($p.Session -eq $Sid) { return $p } }
    return $null
}

function Wait-PaneSession([string]$Name, [int]$TimeoutSec = 30) {
    $deadline = (Get-Date).AddSeconds($TimeoutSec)
    while ((Get-Date) -lt $deadline) {
        foreach ($p in @(Get-ListedPanes)) {
            if ($p.Name -eq $Name -and $p.Session -and $p.Session -ne 'null') { return $p }
        }
        Start-Sleep -Milliseconds 500
    }
    return $null
}

function Get-SessionsFile {
    $root = Join-Path $env:LOCALAPPDATA 'ghoztty'
    $hit = @(Get-ChildItem $root -Recurse -Filter 'sessions.json' -File -ErrorAction SilentlyContinue |
            Where-Object { $_.DirectoryName -like '*local-agent*' })
    if ($hit.Count -gt 0) { return $hit[0].FullName }
    return $null
}

function Get-SessionRecords {
    $f = Get-SessionsFile
    $map = @{}
    if (-not $f) { return $map }
    $j = $null
    try { $j = [IO.File]::ReadAllText($f) | ConvertFrom-Json } catch { return $map }
    foreach ($s in @($j.sessions | ForEach-Object { $_ })) {
        if ($s -and $s.id) { $map["$($s.id)"] = $s }
    }
    return $map
}

function Test-PidAlive([int]$Id) {
    if ($Id -le 0) { return $false }
    $p = Get-Process -Id $Id -ErrorAction SilentlyContinue
    return ($null -ne $p -and -not $p.HasExited)
}

function Get-ProcInfo([int]$Id) {
    return Get-CimInstance Win32_Process -Filter "ProcessId=$Id" -ErrorAction SilentlyContinue
}

# Parent chain of a pid, as "name(pid) <- name(pid) ...", for the record.
function Get-Ancestry([int]$Id) {
    $parts = @()
    $cur = $Id
    for ($i = 0; $i -lt 6 -and $cur -gt 0; $i++) {
        $pi = Get-ProcInfo $cur
        if (-not $pi) { $parts += "?($cur)"; break }
        $parts += "$($pi.Name)($cur)"
        $cur = [int]$pi.ParentProcessId
    }
    return ($parts -join ' <- ')
}

# Every log file under the sandbox's ghoztty dir, concatenated (the app log
# and every agent log; a missing one contributes nothing).
function Get-SandboxLogText {
    $root = Join-Path $env:LOCALAPPDATA 'ghoztty'
    $sb = New-Object System.Text.StringBuilder
    foreach ($f in @(Get-ChildItem $root -Recurse -Filter '*.log' -File -ErrorAction SilentlyContinue)) {
        try {
            $fs = [IO.File]::Open($f.FullName, 'Open', 'Read', 'ReadWrite,Delete')
            $sr = New-Object IO.StreamReader($fs)
            [void]$sb.AppendLine($sr.ReadToEnd())
            $sr.Close()
        } catch {}
    }
    return $sb.ToString()
}

function Read-KeysFile([string]$Path) {
    if (-not (Test-Path $Path)) { return '' }
    try { return ([IO.File]::ReadAllText($Path)).Trim() } catch { return '' }
}

# Type $Text into a TUI pane and wait for the TUI itself to record it.
function Test-TuiInput([string]$Target, [string]$KeysPath, [string]$Text, [int]$TimeoutSec = 20) {
    [void](Invoke-Cli "+send-keys --target=$Target $Text")
    $deadline = (Get-Date).AddSeconds($TimeoutSec)
    while ((Get-Date) -lt $deadline) {
        if ((Read-KeysFile $KeysPath) -like "*$Text*") { return $true }
        Start-Sleep -Milliseconds 400
    }
    return $false
}

function Test-TuiFrame([string]$Target, [string]$Tag) {
    $r = Invoke-Cli "+read --name=$Target --lines=60"
    return ($r.Code -eq 0 -and $r.Out -match "TUIFRAME-$Tag")
}

# --- the full-screen program ----------------------------------------------
# Alternate screen, raw stdin, a redraw every second, every received key
# appended to <out>.keys, its own pid in <out>.pid. Exits only when killed.
$tuiJs = Join-Path $run 'tui.js'
[IO.File]::WriteAllText($tuiJs, @'
const fs = require('fs');
const out = process.argv[2];
const tag = process.argv[3] || 'X';
fs.writeFileSync(out + '.pid', String(process.pid));
let keys = '';
let n = 0;
process.stdout.write('\x1b[?1049h\x1b[2J\x1b[H');
const draw = () => process.stdout.write('\x1b[H\x1b[2KTUIFRAME-' + tag + ' n=' + (n++) + ' keys=' + keys);
if (process.stdin.isTTY) process.stdin.setRawMode(true);
process.stdin.resume();
process.stdin.on('data', d => {
  keys += d.toString().replace(/[^A-Za-z0-9]/g, '');
  fs.writeFileSync(out + '.keys', keys);
  draw();
});
process.stdin.on('end', () => fs.writeFileSync(out + '.eof', String(Date.now())));
setInterval(draw, 1000);
draw();
'@)
$node = (Get-Command node -ErrorAction SilentlyContinue).Source
$typedOut = Join-Path $run 'typed'
$cmdOut = Join-Path $run 'cmd'

$pathBefore = Get-UserPathEntryCount
$runStarted = Get-Date
$userSnapBefore = Get-UserInstallSnapshot -Dir $userInstallDir

# ===================================================== A. packages (preflight)
Write-Host "`n-- A. throwaway packages from $OldTag and $NewTag --"

if (-not $node) {
    Write-TestAssertedNothing -Reason 'node.exe is not on PATH; the full-screen sessions are node programs' `
        -Label 'update-sessions-survive'
}

$msiOld = Get-ThrowawayPackage -Tag $OldTag -Version $oldVer -Work $work -Identity $Identity -Repo $repo
$msiNew = Get-ThrowawayPackage -Tag $NewTag -Version $newVer -Work $work -Identity $Identity -Repo $repo
if (-not $msiOld -or -not $msiNew) {
    Write-TestAssertedNothing -Reason "could not obtain the published packages ($OldTag, $NewTag)" `
        -Label 'update-sessions-survive'
}
$upOld = Get-MsiProperty -Msi $msiOld -Name 'UpgradeCode'
$upNew = Get-MsiProperty -Msi $msiNew -Name 'UpgradeCode'
Assert ($upOld -eq $upNew -and $upOld -ne '') 'A1 both packages share one throwaway UpgradeCode'
Assert ($upOld -ne '{5EB02044-7F06-498B-B7A9-7EFD65486CFB}') "A2 that UpgradeCode is NOT the shipping product's"
$prodOld = Get-MsiProperty -Msi $msiOld -Name 'ProductVersion'
$prodNew = Get-MsiProperty -Msi $msiNew -Name 'ProductVersion'
# Two builds of one day can share a ProductVersion (yy.m.dNN is the build DAY
# plus a counter); then the older one is re-registered one step down, which is
# what Windows Installer decides the upgrade on. The payloads stay distinct.
if (-not ([version]$prodOld -lt [version]$prodNew)) {
    $pv = [version]$prodNew
    $lower = "$($pv.Major).$($pv.Minor).$([Math]::Max(0, $pv.Build - 1))"
    Write-Host "  $OldTag registers as $prodOld, not below $prodNew - re-registering it as $lower"
    $msiOld = Get-ThrowawayPackage -Tag $OldTag -Version $oldVer -Work $work -Identity $Identity -Repo $repo `
        -AsProductVersion $lower
    $prodOld = Get-MsiProperty -Msi $msiOld -Name 'ProductVersion'
}
Assert ([version]$prodOld -lt [version]$prodNew) "A3 the older release registers BELOW the newer ($prodOld -> $prodNew)"

$reach = @()
foreach ($m in @($msiOld, $msiNew)) {
    foreach ($r in @(Get-PackageUserProductReach -Msi $m)) { $reach += "$(Split-Path $m -Leaf): $r" }
}
Assert ($reach.Count -eq 0) "A4 neither package can reach the user's installed Ghoztty$(if ($reach.Count) { ' - ' + ($reach -join '; ') })"
if ($reach.Count -gt 0) {
    Write-Host "`nREFUSED: no msiexec was run - the packages are not a throwaway identity." -ForegroundColor Red
    Write-TestVerdict -Pass $script:pass -Fail $script:fail -Skipped $script:skip -Label 'update-sessions-survive'
    exit 1
}

$td = New-TestDesktop -Interactive:$Interactive
$appProc = $null
$applier = Join-Path $stagingDir 'ghoztty-updater.exe'

try {
    # ================================== B. install the older one, build the shape
    Write-Host "`n-- B. install $OldTag for real and open four sessions on it --"
    Stop-ThrowawayInstances -InstallDir $installDir -RealLocalAppData $realLocalAppData
    Remove-ThrowawayProduct -Identity $Identity -InstallDir $installDir -RealLocalAppData $realLocalAppData

    $p = Start-Process msiexec.exe -ArgumentList @('/i', "`"$msiOld`"", '/qn', '/norestart',
        'LAUNCHAPP=0', '/l*v', "`"$(Join-Path $run 'install-old.log')`"") -Wait -PassThru
    $null = $p.Handle
    Assert ($p.ExitCode -eq 0) "B1 msiexec installed $OldTag (exit $($p.ExitCode))"
    $com = Join-Path $installDir 'ghoztty.com'
    if (Test-Path $com) { $cli = $com }
    $verInstalled = Get-ThrowawayExeVersion -Exe $testExe
    Assert ($verInstalled -eq $oldVer) "B2 the installed terminal reports $oldVer (got '$verInstalled')"

    if (Test-Path $stagingDir) { Remove-Item $stagingDir -Recurse -Force -ErrorAction SilentlyContinue }
    $assetDir = Join-Path $work "download\$NewTag"
    New-Item -ItemType Directory -Force $assetDir | Out-Null
    $assetMsi = Join-Path $assetDir "Ghoztty-$newVer-x64.msi"
    Copy-Item $msiNew $assetMsi -Force
    $assetUrl = 'file:///' + ($assetMsi -replace '\\', '/')
    $feedPath = Join-Path $run 'feed.json'
    [IO.File]::WriteAllText($feedPath,
        '[{"tag_name":"v1.0.0","assets":[]},' +
        '{"tag_name":"' + $NewTag + '","assets":[{"browser_download_url":"' + $assetUrl + '"}]}]')

    $env:GHOZTTY_UPDATE_URL = 'file:///' + ($feedPath -replace '\\', '/')
    $env:GHOZTTY_UPDATE_RECHECK_MS = '10000'
    $app = $null
    $sids = @{}
    $holders = @{}
    $nodePids = @{}
    try {
        $app = Start-OnTestDesktop -Exe $testExe -Arguments @()
        $appProc = $app.Process
        if ($appProc) { $null = $appProc.Handle }
        $win = Wait-TestWindow -ProcessId $app.Pid -Class 'GhozttyWindow' -TimeoutMs 60000
        Assert ($win -ne [IntPtr]::Zero) 'B3 the installed terminal came up with a window'

        # s1: the startup pane, named so it can be addressed.
        $first = $null
        for ($i = 0; $i -lt 60 -and -not $first; $i++) {
            $ps = @(Get-ListedPanes | Where-Object { $_.Session -and $_.Session -ne 'null' })
            if ($ps.Count -gt 0) { $first = $ps[0] } else { Start-Sleep -Seconds 1 }
        }
        if ($first) { $sids['s1'] = $first.Session; $s1Target = $first.Name }
        [void](Invoke-Cli "+split --target=$s1Target --direction=right --name=t4101s2")
        $s2 = Wait-PaneSession 't4101s2'
        if ($s2) { $sids['s2'] = $s2.Session }
        # The node window, opened LAST and focused, so it is the last-focused
        # window the relaunch restores first (hypothesis c).
        [void](Invoke-Cli "+new-window --target=wnode --name=t4101s3 --focus")
        $s3 = Wait-PaneSession 't4101s3'
        if ($s3) { $sids['s3'] = $s3.Session }
        [void](Invoke-Cli "+split --target=t4101s3 --direction=right --name=t4101s4 --focus -e `"$node`" `"$tuiJs`" `"$cmdOut`" CMD")
        $s4 = Wait-PaneSession 't4101s4'
        if ($s4) { $sids['s4'] = $s4.Session }
        Assert ($sids.Count -eq 4) "B4 four sessions are open: $(($sids.GetEnumerator() | Sort-Object Name | ForEach-Object { "$($_.Name)=$($_.Value)" }) -join ' ')"

        # s3: Claude Code's shape - typed at a shell prompt.
        # Bare `node`, the way a user types it: the full path has a space in it
        # that +send-keys' own quoting does not carry to the shell. Forward
        # slashes: +send-keys reads `\t` / `\r` in text as Tab / Return, and the
        # paths here hold both (`\tui.js`, `\run-<pid>`).
        $tuiFwd = $tuiJs -replace '\\', '/'
        $typedFwd = $typedOut -replace '\\', '/'
        [void](Invoke-Cli "+send-keys --target=t4101s3 node Space $tuiFwd Space $typedFwd Space TYPED Enter")
        for ($i = 0; $i -lt 40; $i++) {
            if ((Test-Path "$typedOut.pid") -and (Test-Path "$cmdOut.pid")) { break }
            Start-Sleep -Milliseconds 500
        }
        foreach ($k in @(@('typed', $typedOut), @('cmd', $cmdOut))) {
            $pidTxt = Read-KeysFile "$($k[1]).pid"
            $nodePids[$k[0]] = if ($pidTxt -match '^\d+$') { [int]$pidTxt } else { 0 }
        }
        Assert (Test-PidAlive $nodePids['typed']) "B5 s3: node typed at the shell prompt is running (pid $($nodePids['typed']); $(Get-Ancestry $nodePids['typed']))"
        Assert (Test-PidAlive $nodePids['cmd']) "B6 s4: node as the pane's command is running (pid $($nodePids['cmd']); $(Get-Ancestry $nodePids['cmd']))"

        # The controls for G: each TUI is on screen and receives keys NOW.
        Assert ((Test-TuiFrame 't4101s3' 'TYPED') -and (Test-TuiFrame 't4101s4' 'CMD')) 'B7 both full-screen programs are drawing in their panes'
        $inTyped = Test-TuiInput 't4101s3' "$typedOut.keys" 'pre1'
        $inCmd = Test-TuiInput 't4101s4' "$cmdOut.keys" 'pre2'
        Assert ($inTyped -and $inCmd) "B8 and both receive typed keys before the update (typed=$inTyped cmd=$inCmd)"

        # Hypothesis (a): every session is holder-backed on disk.
        $recs = @{}
        for ($i = 0; $i -lt 30; $i++) {
            $recs = Get-SessionRecords
            $have = 0
            foreach ($sid in $sids.Values) { if ($recs.ContainsKey($sid) -and $recs[$sid].holder_pipe) { $have++ } }
            if ($have -eq $sids.Count) { break }
            Start-Sleep -Seconds 1
        }
        $inProc = @()
        foreach ($k in $sids.Keys) {
            $r = $recs[$sids[$k]]
            if ($r -and $r.holder_pipe) { $holders[$k] = [int]$r.holder_pid } else { $inProc += $k }
        }
        Assert ($sids.Count -eq 4 -and $inProc.Count -eq 0) "B9 (a) every session is holder-backed in sessions.json (in-process: $(if ($inProc.Count) { $inProc -join ',' } else { 'none' }))"
        foreach ($k in ($holders.Keys | Sort-Object)) {
            $hp = Get-ProcInfo $holders[$k]
            Write-Host "  $k holder pid $($holders[$k]) image $(if ($hp) { $hp.ExecutablePath } else { '?' })"
        }

        # ==================================== C. the app stages the update
        Write-Host "`n-- C. the app is offered $NewTag and stages its package --"
        $staged = $null
        for ($i = 0; $i -lt 120; $i++) {
            Start-Sleep -Seconds 1
            if (Test-Path $stagingDir) {
                $hit = @(Get-ChildItem $stagingDir -Filter '*.msi' -File -ErrorAction SilentlyContinue)
                if ($hit.Count -gt 0) { $staged = $hit[0].FullName; break }
            }
        }
        Assert ($null -ne $staged) "C1 the app downloaded and staged a package into $stagingDir"
    } finally {
        Remove-Item Env:GHOZTTY_UPDATE_URL -ErrorAction SilentlyContinue
        Remove-Item Env:GHOZTTY_UPDATE_RECHECK_MS -ErrorAction SilentlyContinue
    }

    if ($staged) {
        $stagedReach = @(Get-PackageUserProductReach -Msi $staged)
        Assert ($stagedReach.Count -eq 0) "C2 the staged package cannot reach the user's installed Ghoztty"
        if ($stagedReach.Count -gt 0) { $staged = $null }
    }

    # ============================================================ D. the update
    Write-Host "`n-- D. arm on the live app, close it the installer's way, install --"
    if (-not $staged) {
        Skip 'D  nothing was staged, so there is no update to apply'
    } else {
        Copy-Item $testExe $applier -Force
        $logMark = (Get-SandboxLogText).Length
        $env:GHOZTTY_UPDATE_APPLY = "$($app.Pid)|$staged|$testExe"
        $ap = $null
        try { $ap = Start-OnTestDesktop -Exe $applier -Arguments @() }
        finally { Remove-Item Env:GHOZTTY_UPDATE_APPLY -ErrorAction SilentlyContinue }
        $apProc = if ($ap) { $ap.Process } else { $null }
        if ($apProc) { $null = $apProc.Handle }
        Assert ($null -ne $apProc) 'D1 the applier started'
        # The applier reports nothing a poll could wait on, and a close that
        # wins the race only makes the run fail D4, never pass it falsely.
        # settle: the applier must be parked on the app's pid before the close messages go out
        Start-Sleep -Seconds 3

        # The Restart Manager asks EVERY top-level window of the process.
        $wins = @(Get-TestWindows -ProcessId $app.Pid -Class 'GhozttyWindow' | ForEach-Object { [IntPtr]$_.Hwnd })
        $agreed = 0
        foreach ($w in $wins) {
            $agreed += [int](Invoke-TestMessage -Window $w -Message ([uint32]$WM_QUERYENDSESSION) `
                    -WParam ([IntPtr]::Zero) -LParam ([IntPtr]$ENDSESSION_CLOSEAPP))
        }
        Assert ($agreed -ne 0) "D2 the running terminal agrees to close for the update ($($wins.Count) window(s))"
        foreach ($w in $wins) {
            [void](Invoke-TestMessage -Window $w -Message ([uint32]$WM_ENDSESSION) `
                    -WParam ([IntPtr]1) -LParam ([IntPtr]$ENDSESSION_CLOSEAPP))
        }
        $appExited = $false
        if ($appProc) { $appExited = $appProc.WaitForExit(30000) }
        Assert $appExited 'D3 and it exits'
        $apExited = $false
        if ($apProc) { $apExited = $apProc.WaitForExit(600000) }
        $apCode = if ($apProc -and $apExited) { $apProc.ExitCode } else { -1 }
        Assert ($apCode -eq 0) "D4 msiexec upgraded the product and the terminal was relaunched (applier exit $apCode)"

        # ================================== E. the terminal came back, newer
        Write-Host "`n-- E. the terminal came back on $NewTag --"
        $back = @()
        for ($i = 0; $i -lt 60; $i++) {
            $back = @(Get-ThrowawayProcesses -InstallDir $installDir -Names @('ghoztty'))
            if ($back.Count -gt 0) { break }
            Start-Sleep -Seconds 1
        }
        Assert ($back.Count -ge 1) "E1 a terminal is running again without anybody starting one"
        $verAfter = Get-ThrowawayExeVersion -Exe $testExe
        Assert ($verAfter -eq $newVer) "E2 and it is $newVer (got '$verAfter')"

        # ================================== G. every session came back
        Write-Host "`n-- G. every session came back --"
        $deadHolders = @()
        foreach ($k in $holders.Keys) { if (-not (Test-PidAlive $holders[$k])) { $deadHolders += "$k($($holders[$k]))" } }
        Assert ($holders.Count -eq 4 -and $deadHolders.Count -eq 0) "G1 (b) every holder survived the install (dead: $(if ($deadHolders.Count) { $deadHolders -join ',' } else { 'none' }))"
        Assert ((Test-PidAlive $nodePids['typed']) -and (Test-PidAlive $nodePids['cmd'])) `
            "G2 (d) both node programs survived (typed $(Test-PidAlive $nodePids['typed']), cmd $(Test-PidAlive $nodePids['cmd']))"

        # The relaunched app's own account, one line per pane (T4089).
        $lines = @()
        for ($i = 0; $i -lt 60; $i++) {
            $txt = Get-SandboxLogText
            if ($txt.Length -gt $logMark) { $txt = $txt.Substring([Math]::Min($logMark, $txt.Length)) }
            $lines = @($txt -split "`r?`n" | Where-Object { $_ -match 'session-restore: pane ' })
            if ($lines.Count -ge $sids.Count) { break }
            Start-Sleep -Seconds 1
        }
        foreach ($l in $lines) { Write-Host "  $l" }
        $notLive = @()
        foreach ($k in ($sids.Keys | Sort-Object)) {
            $mine = @($lines | Where-Object { $_ -match [regex]::Escape("session=$($sids[$k])") })
            if ($mine.Count -eq 0 -or -not ($mine[-1] -match 're-attaching to the live session')) { $notLive += $k }
        }
        Assert ($sids.Count -eq 4 -and $notLive.Count -eq 0) "G3 (c) the restore re-attached every pane to its live session (not: $(if ($notLive.Count) { $notLive -join ',' } else { 'none' }))"
        $firstWin = ''
        if ((Get-SandboxLogText) -match "restored the last-focused window '([^']+)'") { $firstWin = $Matches[1] }
        Write-Host "  restored first: '$firstWin'"

        $after = @()
        for ($i = 0; $i -lt 30; $i++) {
            $after = @(Get-ListedPanes)
            $bound = 0
            foreach ($sid in $sids.Values) { if (Find-PaneBySession $after $sid) { $bound++ } }
            if ($bound -eq $sids.Count) { break }
            Start-Sleep -Seconds 1
        }
        $unbound = @()
        foreach ($k in ($sids.Keys | Sort-Object)) { if (-not (Find-PaneBySession $after $sids[$k])) { $unbound += $k } }
        Assert ($sids.Count -eq 4 -and $unbound.Count -eq 0) "G4 every session is bound to a pane in the reopened terminal (unbound: $(if ($unbound.Count) { $unbound -join ',' } else { 'none' }))"

        $t1 = Find-PaneBySession $after $sids['s1']
        $t2 = Find-PaneBySession $after $sids['s2']
        $live1 = $t1 -and (Test-PaneLive -Exe $cli -Target $t1.Id -Tmp $run -Tag 'G1')
        $live2 = $t2 -and (Test-PaneLive -Exe $cli -Target $t2.Id -Tmp $run -Tag 'G2')
        Assert ($live1 -and $live2) "G5 both plain shells answer (s1 $live1, s2 $live2)"

        $t3 = Find-PaneBySession $after $sids['s3']
        $t4 = Find-PaneBySession $after $sids['s4']
        $g6 = $t3 -and (Test-TuiInput $t3.Id "$typedOut.keys" 'post1')
        $g7 = $t4 -and (Test-TuiInput $t4.Id "$cmdOut.keys" 'post2')
        Assert $g6 "G6 (e) s3, the TYPED node program, receives keys after the update"
        Assert $g7 "G7 (e) s4, the COMMANDED node program, receives keys after the update"
        $f3 = $t3 -and (Test-TuiFrame $t3.Id 'TYPED')
        $f4 = $t4 -and (Test-TuiFrame $t4.Id 'CMD')
        Assert ($f3 -and $f4) "G8 both full-screen programs are still drawing in their panes (s3 $f3, s4 $f4)"

        # ================================== I. after the agent hands itself off
        Write-Host "`n-- I. the agent hands itself off to $NewTag; the sessions are still there --"
        $agentExe = Join-Path $installDir 'ghoztty-agent.exe'
        $handedOff = $false
        $adopted = @()
        $deadline = (Get-Date).AddSeconds($HandoffWaitSec)
        while ((Get-Date) -lt $deadline) {
            $txt = Get-SandboxLogText
            if ($txt.Length -gt $logMark) { $txt = $txt.Substring($logMark) }
            $adopted = @($sids.Keys | Where-Object { $txt -match ("session " + [regex]::Escape($sids[$_]) + ": adopted its holder") })
            if ($adopted.Count -eq $sids.Count) { $handedOff = $true; break }
            Start-Sleep -Seconds 3
        }
        $agents = @(Get-CimInstance Win32_Process -Filter "Name='ghoztty-agent.exe'" -ErrorAction SilentlyContinue |
                Where-Object { $_.ExecutablePath -eq $agentExe -and $_.CommandLine -notmatch '--pty-host' })
        Write-Host "  agents on the canonical image: $(($agents | ForEach-Object { $_.ProcessId }) -join ',')"
        Assert ($handedOff -and $sids.Count -eq 4) "I1 the agent that took over adopted every session's holder ($($adopted.Count) of $($sids.Count): $((@($adopted) | Sort-Object) -join ','))"
        $deadHolders = @()
        foreach ($k in $holders.Keys) { if (-not (Test-PidAlive $holders[$k])) { $deadHolders += "$k($($holders[$k]))" } }
        Assert ($holders.Count -eq 4 -and $deadHolders.Count -eq 0) "I2 every holder is still alive after the handoff (dead: $(if ($deadHolders.Count) { $deadHolders -join ',' } else { 'none' }))"
        Assert ((Test-PidAlive $nodePids['typed']) -and (Test-PidAlive $nodePids['cmd'])) 'I3 both node programs are still alive after the handoff'
        $after = @(Get-ListedPanes)
        $t3 = Find-PaneBySession $after $sids['s3']
        $t4 = Find-PaneBySession $after $sids['s4']
        $i4 = $t3 -and (Test-TuiInput $t3.Id "$typedOut.keys" 'hand1')
        $i5 = $t4 -and (Test-TuiInput $t4.Id "$cmdOut.keys" 'hand2')
        Assert ($i4 -and $i5) "I4 (e) both node programs still receive keys after the handoff (s3 $i4, s4 $i5)"
        $t1 = Find-PaneBySession $after $sids['s1']
        $live1 = $t1 -and (Test-PaneLive -Exe $cli -Target $t1.Id -Tmp $run -Tag 'I1')
        Assert $live1 'I5 and a plain shell still answers after the handoff'

        Stop-ThrowawayInstances -InstallDir $installDir -RealLocalAppData $realLocalAppData -AppOnly
    }

    Write-Host "`n-- H. nothing of the user's was touched --"
    Assert (Test-Path $userInstallDir) "H1 the user's Ghoztty install directory is still there"
    Complete-TestBody
} finally {
    Write-Host "`n-- cleanup --"
    # The sandbox is deleted with the run; its logs are the evidence a red arm
    # needs, so they are copied out first.
    $keep = Join-Path $run 'logs'
    New-Item -ItemType Directory -Force $keep | Out-Null
    foreach ($f in @(Get-ChildItem (Join-Path $env:LOCALAPPDATA 'ghoztty') -Recurse -Include '*.log', 'sessions.json' -File -ErrorAction SilentlyContinue)) {
        Copy-Item $f.FullName (Join-Path $keep ("$($f.Directory.Name)-$($f.Name)")) -Force -ErrorAction SilentlyContinue
    }
    Write-Host "  logs kept in $keep"
    Remove-TestDesktop
    foreach ($id in @($nodePids.Values)) { if ($id -gt 0) { Stop-Process -Id $id -Force -ErrorAction SilentlyContinue } }
    if (-not $KeepInstall) {
        Stop-ThrowawayInstances -InstallDir $installDir -RealLocalAppData $realLocalAppData
        Remove-ThrowawayProduct -Identity $Identity -InstallDir $installDir -RealLocalAppData $realLocalAppData
        $pathAfter = Get-UserPathEntryCount
        Assert ($pathAfter -eq $pathBefore) "H4 the user PATH is back to $pathBefore entries (got $pathAfter)"
        Assert (-not (Test-Path $installDir)) 'H5 the throwaway install directory is gone'
        Assert ((@(Get-ThrowawayUninstallEntries -Identity $Identity)).Count -eq 0) 'H6 no throwaway product left registered'
        Remove-Item $stagingDir -Recurse -Force -ErrorAction SilentlyContinue
    } else {
        Write-Host '  install kept (-KeepInstall)'
    }
    $userDiff = Compare-UserInstallSnapshot -Before $userSnapBefore -After (Get-UserInstallSnapshot -Dir $userInstallDir)
    if ($userDiff) { Write-Host "  user install changed:`n    $($userDiff -replace "`n", "`n    ")" -ForegroundColor Red }
    Assert (-not $userDiff) 'H2 the user''s install is byte-for-byte what it was'
    $userEvents = Get-UserProductInstallerEvents -Since $runStarted
    Assert (-not $userEvents) 'H3 Windows Installer logged nothing against the user''s product during the run'
}

if ($script:fail -eq 0 -and $script:skip -eq 0) {
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $repo 'scripts\guard-due.ps1') `
        update -Guard update-sessions-survive -Repo $repo 2>&1 |
        ForEach-Object { Write-Host "  $_" }
}

Write-Host ''
Write-TestVerdict -Pass $script:pass -Fail $script:fail -Skipped $script:skip -Label 'update-sessions-survive' -MinPass 25
