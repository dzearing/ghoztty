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
#
# THE SHAPES (T4110) - same sessions, same asserts, a different update:
#   ... -Apply Msiexec                       double-clicked MSI / winget
#   ... -OldTag win-v1.57.5                  a jump over many releases
#   ... -Busy                                programs streaming output
#   ... -ThenTag win-v1.57.17                two updates in a row, no reboot
# Section letters repeat per update round; round 2's labels carry "R2".

param(
    [string]$Identity = 'GhozttyT4101Test',
    # Two REAL consecutive releases. Both carry the installer-close code
    # (T1204) and the self-handoff (T907); NewTag carries T4089's per-pane
    # restore lines, which section G reads.
    [string]$OldTag = 'win-v1.57.15',
    [string]$NewTag = 'win-v1.57.16',
    # T4110: the update shapes T4101 did not drive, one parameter each.
    #   -Apply Msiexec  the double-clicked MSI / winget path: the app is
    #                   closed the Restart Manager's way, then msiexec /quiet
    #                   runs over the LIVE agent and holders, so the only thing
    #                   keeping them alive is the package's own PrepareInstallDir
    #                   custom action (install_prepare.zig) - not the in-app
    #                   applier's clearInstallDir. The user reopens the app.
    #   -OldTag far back  a jump over several releases: the holders were born
    #                   from an agent several generations older than the one
    #                   that adopts them.
    #   -Busy           both node programs stream screenfuls of output for the
    #                   whole update instead of a redraw a second.
    #   -ThenTag        a SECOND in-app update straight after the first, no
    #                   reboot: the holders now run out of the first update's
    #                   ghoztty-agent.exe.old-<stamp>, which the second
    #                   update's sweep must leave alone.
    [ValidateSet('InApp', 'Msiexec')][string]$Apply = 'InApp',
    [switch]$Busy,
    [string]$ThenTag = '',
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
const busy = process.argv[4] === 'busy';
fs.writeFileSync(out + '.pid', String(process.pid));
let keys = '';
let n = 0;
process.stdout.write('\x1b[?1049h\x1b[2J\x1b[H');
const draw = () => process.stdout.write('\x1b[H\x1b[2KTUIFRAME-' + tag + ' n=' + (n++) + ' keys=' + keys);
// -Busy (T4110): a screenful of fresh text every 20 ms, written below the
// frame line with absolute positioning. Every row stays inside the pane: a
// line wider than the pane wraps, and a wrap on the bottom row scrolls the
// alternate screen and takes the frame line with it.
if (busy) {
  let b = 0;
  setInterval(() => {
    const rows = Math.max(3, (process.stdout.rows || 24) - 1);
    const cols = Math.max(20, (process.stdout.columns || 80) - 2);
    let s = '';
    for (let r = 2; r <= rows; r++) s += '\x1b[' + r + ';1H\x1b[2K' + ('STREAM ' + (b++) + ' ' + 'x'.repeat(cols)).slice(0, cols);
    process.stdout.write(s);
    draw();
  }, 20);
}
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
$busyArg = if ($Busy) { ' busy' } else { '' }
$busyKeys = if ($Busy) { ' Space busy' } else { '' }
Write-Host "shape: apply=$Apply $OldTag -> $NewTag$(if ($ThenTag) { " -> $ThenTag" }) busy=$([bool]$Busy)"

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

$msiThen = $null
$thenVer = ''
if ($ThenTag) {
    $thenVer = $ThenTag -replace '^win-v', ''
    $msiThen = Get-ThrowawayPackage -Tag $ThenTag -Version $thenVer -Work $work -Identity $Identity -Repo $repo
    if (-not $msiThen) {
        Write-TestAssertedNothing -Reason "could not obtain the published package $ThenTag" -Label 'update-sessions-survive'
    }
    $prodThen = Get-MsiProperty -Msi $msiThen -Name 'ProductVersion'
    $upThen = Get-MsiProperty -Msi $msiThen -Name 'UpgradeCode'
    Assert ($upThen -eq $upNew) "A3b the third package ($ThenTag) shares the throwaway UpgradeCode"
    Assert ([version]$prodNew -lt [version]$prodThen) "A3c and registers ABOVE the second ($prodNew -> $prodThen)"
}

$reach = @()
foreach ($m in @(@($msiOld, $msiNew, $msiThen) | Where-Object { $_ })) {
    foreach ($r in @(Get-PackageUserProductReach -Msi $m)) { $reach += "$(Split-Path $m -Leaf): $r" }
}
Assert ($reach.Count -eq 0) "A4 neither package can reach the user's installed Ghoztty$(if ($reach.Count) { ' - ' + ($reach -join '; ') })"
if ($reach.Count -gt 0) {
    Write-Host "`nREFUSED: no msiexec was run - the packages are not a throwaway identity." -ForegroundColor Red
    Write-TestVerdict -Pass $script:pass -Fail $script:fail -Skipped $script:skip -Label 'update-sessions-survive'
    exit 1
}

# --- one update round (D, E, G, I) ------------------------------------------
# T4110: the update T4101 drove once, as a function, so a run can apply it
# through either installer path and twice in a row. Reads the session state
# the B section built ($sids, $holders, $nodePids, $typedOut, $cmdOut) from
# the script scope. Returns the relaunched app's process for a next round, or
# $null when the round could not get that far.
function Get-ThrowawayAppProcess {
    for ($i = 0; $i -lt 60; $i++) {
        foreach ($p in @(Get-ThrowawayProcesses -InstallDir $installDir -Names @('ghoztty'))) {
            $path = try { $p.Path } catch { '' }
            if ($path -notlike '*ghoztty.exe') { continue }
            $w = @(Get-TestWindows -ProcessId $p.Id -Class 'GhozttyWindow')
            if ($w.Count -gt 0) { return $p }
        }
        Start-Sleep -Seconds 1
    }
    return $null
}

function Invoke-UpdateRound {
    param(
        [string]$Round,            # '' for the first round, 'R2' for the second
        [object]$AppProc,          # the running app (System.Diagnostics.Process)
        [string]$Msi,              # the package this round installs
        [string]$Tag,
        [string]$Ver,
        [string]$Mode              # InApp | Msiexec
    )
    $pfx = if ($Round) { "$Round " } else { '' }
    $appPid = $AppProc.Id

    # ========================================================== D. the update
    $logMark = (Get-SandboxLogText).Length
    $holderImages = @{}
    foreach ($k in $holders.Keys) {
        $hp = Get-ProcInfo $holders[$k]
        $holderImages[$k] = if ($hp) { $hp.ExecutablePath } else { '?' }
    }
    Write-Host "  holders run from: $(($holderImages.Values | Sort-Object -Unique) -join '; ')"

    $ap = $null
    $apProc = $null
    if ($Mode -eq 'InApp') {
        Write-Host "`n-- ${pfx}D. arm on the live app, close it the installer's way, install $Tag --"
        Copy-Item $testExe $applier -Force
        $env:GHOZTTY_UPDATE_APPLY = "$appPid|$Msi|$testExe"
        try { $ap = Start-OnTestDesktop -Exe $applier -Arguments @() }
        finally { Remove-Item Env:GHOZTTY_UPDATE_APPLY -ErrorAction SilentlyContinue }
        $apProc = if ($ap) { $ap.Process } else { $null }
        if ($apProc) { $null = $apProc.Handle }
        Assert ($null -ne $apProc) "${pfx}D1 the applier started"
        # The applier reports nothing a poll could wait on, and a close that
        # wins the race only makes the run fail D4, never pass it falsely.
        # settle: the applier must be parked on the app's pid before the close messages go out
        Start-Sleep -Seconds 3
    } else {
        Write-Host "`n-- ${pfx}D. msiexec /quiet installs $Tag over the live agent and holders (winget / double-click) --"
    }

    # The Restart Manager asks EVERY top-level window of the process. In the
    # Msiexec shape this is the close the Restart Manager itself makes when a
    # package wants ghoztty.exe (T1204); it is sent here rather than left to
    # msiexec because a Restart Manager RESTART would bring the app back on the
    # user's desktop, which no harness may do. What the shape is about - the
    # agent and holders still running while msiexec writes their image - is
    # untouched by that: they have no window and nothing here closes them.
    $wins = @(Get-TestWindows -ProcessId $appPid -Class 'GhozttyWindow' | ForEach-Object { [IntPtr]$_.Hwnd })
    $agreed = 0
    foreach ($w in $wins) {
        $agreed += [int](Invoke-TestMessage -Window $w -Message ([uint32]$WM_QUERYENDSESSION) `
                -WParam ([IntPtr]::Zero) -LParam ([IntPtr]$ENDSESSION_CLOSEAPP))
    }
    Assert ($agreed -ne 0) "${pfx}D2 the running terminal agrees to close for the update ($($wins.Count) window(s))"
    foreach ($w in $wins) {
        [void](Invoke-TestMessage -Window $w -Message ([uint32]$WM_ENDSESSION) `
                -WParam ([IntPtr]1) -LParam ([IntPtr]$ENDSESSION_CLOSEAPP))
    }
    $appExited = $AppProc.WaitForExit(30000)
    Assert $appExited "${pfx}D3 and it exits"

    if ($Mode -eq 'InApp') {
        $apExited = $false
        if ($apProc) { $apExited = $apProc.WaitForExit(600000) }
        $apCode = if ($apProc -and $apExited) { $apProc.ExitCode } else { -1 }
        Assert ($apCode -eq 0) "${pfx}D4 msiexec upgraded the product and the terminal was relaunched (applier exit $apCode)"
    } else {
        $alive = @($holders.Keys | Where-Object { Test-PidAlive $holders[$_] })
        Write-Host "  before msiexec: $($alive.Count) of $($holders.Count) holders alive, agent image in place: $(Test-Path (Join-Path $installDir 'ghoztty-agent.exe'))"
        $mlog = Join-Path $run "install-$Ver.log"
        $mp = Start-Process msiexec.exe -ArgumentList @('/i', "`"$Msi`"", '/quiet', '/norestart',
            '/l*v', "`"$mlog`"") -Wait -PassThru
        $null = $mp.Handle
        Assert ($mp.ExitCode -eq 0) "${pfx}D4 msiexec /quiet upgraded the product over the live sessions without asking for a reboot (exit $($mp.ExitCode); 3010 = files in use)"
        $mtxt = ''
        if (Test-Path $mlog) { try { $mtxt = [IO.File]::ReadAllText($mlog, [Text.Encoding]::Unicode) } catch { $mtxt = '' } }
        Assert ($mtxt -match 'Doing action: PrepareInstallDir') "${pfx}D5 the package ran its PrepareInstallDir step (install_prepare) before InstallValidate"
        $rm = @($mtxt -split "`r?`n" | Where-Object { $_ -match 'RESTART MANAGER|RMShutdown|files in use|FilesInUse' } | Select-Object -First 12)
        foreach ($l in $rm) { Write-Host "  msi: $($l.Trim())" }
        $side = @(Get-ChildItem $installDir -Filter 'ghoztty-agent.exe.old-*' -File -ErrorAction SilentlyContinue)
        Assert ($side.Count -ge 1) "${pfx}D6 the live agent image was renamed aside, not closed ($(($side | ForEach-Object { $_.Name }) -join ', '))"
        # The user opens Ghoztty again (a /quiet install launches nothing).
        $relaunch = Start-OnTestDesktop -Exe $testExe -Arguments @()
        Assert ($null -ne $relaunch) "${pfx}D7 the user reopens the terminal after the install"
    }

    # ================================== E. the terminal came back, newer
    Write-Host "`n-- ${pfx}E. the terminal came back on $Tag --"
    $newApp = Get-ThrowawayAppProcess
    Assert ($null -ne $newApp) "${pfx}E1 a terminal is running again with a window"
    $verAfter = Get-ThrowawayExeVersion -Exe $testExe
    Assert ($verAfter -eq $Ver) "${pfx}E2 and it is $Ver (got '$verAfter')"

    # ================================== G. every session came back
    Write-Host "`n-- ${pfx}G. every session came back --"
    $deadHolders = @()
    foreach ($k in $holders.Keys) { if (-not (Test-PidAlive $holders[$k])) { $deadHolders += "$k($($holders[$k]))" } }
    Assert ($holders.Count -eq 4 -and $deadHolders.Count -eq 0) "${pfx}G1 (b) every holder survived the install (dead: $(if ($deadHolders.Count) { $deadHolders -join ',' } else { 'none' }))"
    Assert ((Test-PidAlive $nodePids['typed']) -and (Test-PidAlive $nodePids['cmd'])) `
        "${pfx}G2 (d) both node programs survived (typed $(Test-PidAlive $nodePids['typed']), cmd $(Test-PidAlive $nodePids['cmd']))"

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
    Assert ($sids.Count -eq 4 -and $notLive.Count -eq 0) "${pfx}G3 (c) the restore re-attached every pane to its live session (not: $(if ($notLive.Count) { $notLive -join ',' } else { 'none' }))"
    $firstWin = ''
    $tail = Get-SandboxLogText
    if ($tail.Length -gt $logMark) { $tail = $tail.Substring($logMark) }
    if ($tail -match "restored the last-focused window '([^']+)'") { $firstWin = $Matches[1] }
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
    Assert ($sids.Count -eq 4 -and $unbound.Count -eq 0) "${pfx}G4 every session is bound to a pane in the reopened terminal (unbound: $(if ($unbound.Count) { $unbound -join ',' } else { 'none' }))"

    $t1 = Find-PaneBySession $after $sids['s1']
    $t2 = Find-PaneBySession $after $sids['s2']
    $live1 = $t1 -and (Test-PaneLive -Exe $cli -Target $t1.Id -Tmp $run -Tag "${Round}G1")
    $live2 = $t2 -and (Test-PaneLive -Exe $cli -Target $t2.Id -Tmp $run -Tag "${Round}G2")
    Assert ($live1 -and $live2) "${pfx}G5 both plain shells answer (s1 $live1, s2 $live2)"

    $t3 = Find-PaneBySession $after $sids['s3']
    $t4 = Find-PaneBySession $after $sids['s4']
    $g6 = $t3 -and (Test-TuiInput $t3.Id "$typedOut.keys" "${Round}post1")
    $g7 = $t4 -and (Test-TuiInput $t4.Id "$cmdOut.keys" "${Round}post2")
    Assert $g6 "${pfx}G6 (e) s3, the TYPED node program, receives keys after the update"
    Assert $g7 "${pfx}G7 (e) s4, the COMMANDED node program, receives keys after the update"
    $f3 = $t3 -and (Test-TuiFrame $t3.Id 'TYPED')
    $f4 = $t4 -and (Test-TuiFrame $t4.Id 'CMD')
    Assert ($f3 -and $f4) "${pfx}G8 both full-screen programs are still drawing in their panes (s3 $f3, s4 $f4)"

    # ================================== I. after the agent hands itself off
    Write-Host "`n-- ${pfx}I. the agent hands itself off to $Tag; the sessions are still there --"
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
    Assert ($handedOff -and $sids.Count -eq 4) "${pfx}I1 the agent that took over adopted every session's holder ($($adopted.Count) of $($sids.Count): $((@($adopted) | Sort-Object) -join ','))"
    $deadHolders = @()
    foreach ($k in $holders.Keys) { if (-not (Test-PidAlive $holders[$k])) { $deadHolders += "$k($($holders[$k]))" } }
    Assert ($holders.Count -eq 4 -and $deadHolders.Count -eq 0) "${pfx}I2 every holder is still alive after the handoff (dead: $(if ($deadHolders.Count) { $deadHolders -join ',' } else { 'none' }))"
    Assert ((Test-PidAlive $nodePids['typed']) -and (Test-PidAlive $nodePids['cmd'])) "${pfx}I3 both node programs are still alive after the handoff"
    $after = @(Get-ListedPanes)
    $t3 = Find-PaneBySession $after $sids['s3']
    $t4 = Find-PaneBySession $after $sids['s4']
    $i4 = $t3 -and (Test-TuiInput $t3.Id "$typedOut.keys" "${Round}hand1")
    $i5 = $t4 -and (Test-TuiInput $t4.Id "$cmdOut.keys" "${Round}hand2")
    Assert ($i4 -and $i5) "${pfx}I4 (e) both node programs still receive keys after the handoff (s3 $i4, s4 $i5)"
    $t1 = Find-PaneBySession $after $sids['s1']
    $live1 = $t1 -and (Test-PaneLive -Exe $cli -Target $t1.Id -Tmp $run -Tag "${Round}I1")
    Assert $live1 "${pfx}I5 and a plain shell still answers after the handoff"

    return (Get-ThrowawayAppProcess)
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

    # The Msiexec shape offers the app nothing: msiexec is the parent there,
    # and a staged offer would only add an in-app path the shape is not.
    if ($Apply -eq 'InApp') {
        $env:GHOZTTY_UPDATE_URL = 'file:///' + ($feedPath -replace '\\', '/')
        $env:GHOZTTY_UPDATE_RECHECK_MS = '10000'
    }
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
        [void](Invoke-Cli "+split --target=t4101s3 --direction=right --name=t4101s4 --focus -e `"$node`" `"$tuiJs`" `"$cmdOut`" CMD$busyArg")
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
        [void](Invoke-Cli "+send-keys --target=t4101s3 node Space $tuiFwd Space $typedFwd Space TYPED$busyKeys Enter")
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
        if ($Apply -eq 'Msiexec') { Write-Host "  (Msiexec shape: nothing is staged; msiexec installs $NewTag's package directly)" }
        for ($i = 0; $i -lt 120 -and $Apply -eq 'InApp'; $i++) {
            Start-Sleep -Seconds 1
            if (Test-Path $stagingDir) {
                $hit = @(Get-ChildItem $stagingDir -Filter '*.msi' -File -ErrorAction SilentlyContinue)
                if ($hit.Count -gt 0) { $staged = $hit[0].FullName; break }
            }
        }
        if ($Apply -eq 'InApp') {
            Assert ($null -ne $staged) "C1 the app downloaded and staged a package into $stagingDir"
        }
    } finally {
        Remove-Item Env:GHOZTTY_UPDATE_URL -ErrorAction SilentlyContinue
        Remove-Item Env:GHOZTTY_UPDATE_RECHECK_MS -ErrorAction SilentlyContinue
    }

    if ($staged) {
        $stagedReach = @(Get-PackageUserProductReach -Msi $staged)
        Assert ($stagedReach.Count -eq 0) "C2 the staged package cannot reach the user's installed Ghoztty"
        if ($stagedReach.Count -gt 0) { $staged = $null }
    }

    # ========================================================= D-I. the update(s)
    if ($Apply -eq 'InApp' -and -not $staged) {
        Skip 'D  nothing was staged, so there is no update to apply'
    } elseif (-not $appProc) {
        Skip 'D  the app process was never captured, so there is nothing to close for the update'
    } else {
        $pkg = if ($Apply -eq 'InApp') { $staged } else { $msiNew }
        $r1 = @(Invoke-UpdateRound -Round '' -AppProc $appProc -Msi $pkg -Tag $NewTag -Ver $newVer -Mode $Apply)
        $next = @($r1 | Where-Object { $_ -is [System.Diagnostics.Process] }) | Select-Object -Last 1
        if ($ThenTag) {
            # Round 2: straight on, no reboot, through the in-app applier (the
            # path an app that was just updated takes for the next release).
            if (-not $next) {
                Skip "R2 the first update left no running terminal to update again to $ThenTag"
            } else {
                New-Item -ItemType Directory -Force $stagingDir | Out-Null
                $staged2 = Join-Path $stagingDir "Ghoztty-$thenVer-x64.msi"
                Copy-Item $msiThen $staged2 -Force
                $r2 = @(Invoke-UpdateRound -Round 'R2' -AppProc $next -Msi $staged2 -Tag $ThenTag -Ver $thenVer -Mode 'InApp')
                $sweep = @(Get-ChildItem $installDir -Filter 'ghoztty-agent.exe.old-*' -File -ErrorAction SilentlyContinue)
                Write-Host "  sidelined agent images after two updates: $(($sweep | ForEach-Object { $_.Name }) -join ', ')"
            }
        }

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
    # One guard row per installer path (T4110); the other shapes are variants
    # of the path they ride on.
    if ($Apply -eq 'Msiexec') {
        & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $repo 'scripts\guard-due.ps1') `
            update -Guard update-sessions-survive-msiexec -Repo $repo 2>&1 |
            ForEach-Object { Write-Host "  $_" }
    } else {
        & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $repo 'scripts\guard-due.ps1') `
            update -Guard update-sessions-survive -Repo $repo 2>&1 |
            ForEach-Object { Write-Host "  $_" }
    }
}

Write-Host ''
Write-TestVerdict -Pass $script:pass -Fail $script:fail -Skipped $script:skip -Label 'update-sessions-survive' -MinPass 25
