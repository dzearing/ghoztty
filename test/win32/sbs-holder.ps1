# T4120 acceptance: under the side-by-side install a session's PTY holder runs
# from a frozen image in <root>\holder\ that no update ever replaces, so an
# update leaves the user's shells untouched and the old version folder free.
#
# WHY. The holder (`ghoztty-agent.exe --pty-host`, T905) is the process that
# keeps a shell alive across an agent restart. Until T4120 it ran from the
# agent's own image, which under the side-by-side layout (T4088) is
# <root>\app-<v>\ghoztty-agent.exe: every live session pinned its version folder
# for as long as it lived, so the folder an update retires could never be
# removed, and anything that touched that folder touched a running holder.
#
# WHAT IT LAYS OUT. A sandbox root OUTSIDE the checkout:
#
#     <root>\ghoztty-agent.exe       the T4117 launcher (the side-by-side marker)
#     <root>\current.json            {"version":"9.9.9"}
#     <root>\app-9.9.9\ghoztty-agent.exe    this build's agent
#
# The app under test is zig-out's, with GHOSTTY_LOCAL_AGENT_BIN naming the
# agent in the version folder - the agent is the subject, and it is the one
# that decides where its holders run from.
#
# Sections:
#   A  WITH the launcher: the session's holder runs from
#      <root>\holder\ghoztty-pty-host-<proto>-<digest>.exe (A4), a byte-for-byte
#      copy of the agent (A5), with no temp copy left behind (A6), and the
#      pane's shell is the holder's child (A7).
#   B  An UPDATE: app-9.9.10 (different bytes) becomes current, the app and agent
#      are killed. With only the shell's holder still running, the whole
#      app-9.9.9 folder can be DELETED (B1) - the property this task exists
#      for - and the holder and shell live on (B2, B3). The relaunched app's
#      agent runs from app-9.9.10 (B4) and the pane re-attaches with its shell
#      pid unchanged (B5) to the same holder (B6). The first frozen image was
#      not touched (B7), and a NEW session gets a second frozen image keyed by
#      the new build's content (B8, B9).
#   C  CONTROL, the launcher removed: the same agent's holder runs from its own
#      app-<v> image (C1) and no holder folder is created (C2). This proves the
#      probe can see the other answer, so a green A is not a blind read.
#
# ORACLE. Process image paths (Win32_Process.ExecutablePath), the agent's own
# sessions.json, file hashes, and `+list --json` - never the agent's log.
#
# isolation: debug build only. A private IPC pipe suffix, a private agent
# lineage, the redirected Run key (Set-GhozttyTestIsolation), and a per-section
# LOCALAPPDATA. Every process is killed by PID or by an image path under this
# run's sandbox, so nothing reaches zig-out's other users or an installed
# Ghoztty. Every window is on the test desktop.
#
#   powershell -NoProfile -File test\win32\sbs-holder.ps1

param(
    [string]$Exe = '',
    [string]$AgentExe = '',
    [string]$LauncherExe = ''
)

$repo = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$bin = Join-Path $repo 'zig-out\bin'
if (-not $Exe) { $Exe = Join-Path $bin 'ghoztty.exe' }
if (-not $AgentExe) { $AgentExe = Join-Path $bin 'ghoztty-agent.exe' }
if (-not $LauncherExe) { $LauncherExe = Join-Path $bin 'ghoztty-launcher.exe' }

. (Join-Path $PSScriptRoot 'lib\CleanSlate.ps1')
. (Join-Path $PSScriptRoot 'lib\TestDesktop.ps1')
[void](Set-GhozttyTestAgentLineage -Tag 'sbshold')
$env:GHOZTTY_NO_STARTUP_ESCAPE = '1'
. (Join-Path $PSScriptRoot 'lib\Isolation.ps1')
[void](Set-GhozttyTestIsolation -Tag 'sbshold')
. (Join-Path $PSScriptRoot 'lib\TestScore.ps1')
. (Join-Path $PSScriptRoot 'lib\BuildMode.ps1')

$ErrorActionPreference = 'Continue'
$script:failures = 0
$script:passes = 0

function Assert($name, $cond, $detail = '') {
    if ($cond) { $script:passes++; "  PASS $name" }
    else { $script:failures++; "  FAIL $name$(if ($detail) { " - $detail" })" }
}

foreach ($f in @($Exe, $AgentExe, $LauncherExe)) {
    if (-not (Test-Path $f)) {
        "  FAIL missing build output: $f (zig build -Dapp-runtime=win32 -Doptimize=Debug)"
        Write-TestVerdict -Pass 0 -Fail 1
        exit 1
    }
}
Assert-GhozttyIsolatedBuild -Exe $Exe | Out-Null

$runKey = Get-GhozttyRunKeyPath
Assert-RunKeyRedirected
$valueName = 'GhozttyAgent-debug'
if (Get-GhozttyAgentLineage) { $valueName = "GhozttyAgent-debug-$(Get-GhozttyAgentLineage)" }
function Get-RunValue {
    try { (Get-ItemProperty -Path $runKey -Name $valueName -ErrorAction Stop).$valueName } catch { $null }
}

$savedRun = Get-RunValue
$savedLocalAppData = $env:LOCALAPPDATA
$savedAutostart = $env:GHOZTTY_AGENT_AUTOSTART
$savedAgentBin = $env:GHOSTTY_LOCAL_AGENT_BIN
$savedPipe = $env:GHOZTTY_PIPE_SUFFIX
$savedSocket = $env:GHOZTTY_IPC_SOCKET

$work = Join-Path $env:TEMP "ghoztty-sbshold-$PID"
$sbsRoot = Join-Path $work 'Ghoztty'
$holderDir = Join-Path $sbsRoot 'holder'
$app1 = Join-Path $sbsRoot 'app-9.9.9'
$app2 = Join-Path $sbsRoot 'app-9.9.10'
$agent1 = Join-Path $app1 'ghoztty-agent.exe'
$agent2 = Join-Path $app2 'ghoztty-agent.exe'

New-Item -ItemType Directory -Force $app1 | Out-Null
Copy-Item $AgentExe $agent1 -Force
Copy-Item $LauncherExe (Join-Path $sbsRoot 'ghoztty-agent.exe') -Force
[System.IO.File]::WriteAllText((Join-Path $sbsRoot 'current.json'), '{"version":"9.9.9"}')

# --- helpers -----------------------------------------------------------------

function Ghoz([string[]]$argv, [int]$timeoutSec = 15) {
    return Invoke-OnTestDesktop -Exe $Exe -Arguments $argv -TimeoutSec $timeoutSec
}

function Test-Alive([int]$procId) {
    if ($procId -le 0) { return $false }
    return $null -ne (Get-Process -Id $procId -ErrorAction SilentlyContinue)
}

function Get-Proc([int]$procId) {
    if ($procId -le 0) { return $null }
    return Get-CimInstance Win32_Process -Filter "ProcessId=$procId" -ErrorAction SilentlyContinue | Select-Object -First 1
}

# Everything this run started from its sandbox: agents, holders (whatever their
# image is called) and their shells' holders. Matched on the sandbox path.
function Get-SandboxProcs {
    return , @(Get-CimInstance Win32_Process -ErrorAction SilentlyContinue |
        Where-Object { $_.ExecutablePath -and $_.ExecutablePath.StartsWith($work, 'OrdinalIgnoreCase') })
}

function Get-SandboxAgents {
    return , @((Get-SandboxProcs) | Where-Object {
        $_.Name -ieq 'ghoztty-agent.exe' -and $_.CommandLine -notmatch '--pty-host' })
}

# A holder is any process running in `--pty-host` mode, from any image.
function Get-HolderProcs {
    return , @(Get-CimInstance Win32_Process -ErrorAction SilentlyContinue |
        Where-Object { $_.CommandLine -and $_.CommandLine -match '--pty-host' -and
            $_.ExecutablePath -and $_.ExecutablePath.StartsWith($work, 'OrdinalIgnoreCase') })
}

function Stop-Everything {
    # cleanslate-exempt for the sandbox half: the shared kill is path-exact and
    # refuses an exe outside the repo, and this harness's agents and holders live
    # deliberately outside it. The app half IS the shared kill.
    [void](Stop-RepoGhoztty -Exe $Exe -ScopeToLineage -SettleMs 500)
    (Get-SandboxProcs) | ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
    $deadline = (Get-Date).AddSeconds(10)
    while ((Get-Date) -lt $deadline -and (Get-SandboxProcs).Count -gt 0) { Start-Sleep -Milliseconds 200 }
}

function Wait-Agent([string]$image, [int]$timeoutSec = 40) {
    $deadline = (Get-Date).AddSeconds($timeoutSec)
    while ((Get-Date) -lt $deadline) {
        $a = @((Get-SandboxAgents) | Where-Object { $_.ExecutablePath -ieq $image })
        if ($a.Count -gt 0) { return $a[0] }
        Start-Sleep -Milliseconds 400
    }
    return $null
}

# The holder records the agent wrote, as (holder_pid -> session record).
function Get-HolderRecords([string]$stateRoot) {
    $out = @{}
    $files = @(Get-ChildItem -Path $stateRoot -Filter 'sessions.json' -Recurse -File -ErrorAction SilentlyContinue)
    foreach ($f in $files) {
        try { $meta = Get-Content -LiteralPath $f.FullName -Raw -ErrorAction Stop | ConvertFrom-Json } catch { continue }
        foreach ($s in @($meta.sessions)) {
            if ($s -and $s.PSObject.Properties.Name -contains 'holder_pid' -and [int]$s.holder_pid -gt 0) {
                $out[[int]$s.holder_pid] = $s
            }
        }
    }
    return $out
}

function Wait-HolderRecords([string]$stateRoot, [int]$count, [int]$timeoutSec = 40) {
    $deadline = (Get-Date).AddSeconds($timeoutSec)
    $r = @{}
    while ((Get-Date) -lt $deadline) {
        $r = Get-HolderRecords $stateRoot
        if ($r.Count -ge $count) { return $r }
        Start-Sleep -Milliseconds 500
    }
    return $r
}

# Every pane shell pid the APP reports, from `+list --json`.
function Get-PanePids {
    $json = (Ghoz @('+list', '--json')).Output
    $pids = @()
    if (-not $json) { return , $pids }
    try { $tree = $json | ConvertFrom-Json } catch { return , $pids }
    $root = if ($tree.PSObject.Properties.Name -contains 'data') { $tree.data } else { $tree }
    foreach ($w in @($root.windows)) {
        foreach ($t in @($w.tabs)) {
            $stack = New-Object System.Collections.Stack
            $stack.Push($t.splits)
            while ($stack.Count -gt 0) {
                $n = $stack.Pop()
                if ($null -eq $n) { continue }
                if ($n.type -eq 'leaf') {
                    if ($n.terminal -and [int]$n.terminal.pid -gt 0) { $pids += [int]$n.terminal.pid }
                } else {
                    if ($n.right) { $stack.Push($n.right) }
                    if ($n.left) { $stack.Push($n.left) }
                }
            }
        }
    }
    return , $pids
}

function Wait-PanePid([int]$want, [int]$timeoutSec = 60) {
    $deadline = (Get-Date).AddSeconds($timeoutSec)
    $seen = @()
    while ((Get-Date) -lt $deadline) {
        $seen = Get-PanePids
        if ($seen -contains $want) { return $seen }
        Start-Sleep -Milliseconds 500
    }
    return $seen
}

# The layout write is debounced (T1663): wait until the manifest names the
# window before a kill, or the relaunch has nothing to restore.
function Wait-LayoutNames([string]$target, [int]$timeoutSec = 20) {
    $deadline = (Get-Date).AddSeconds($timeoutSec)
    while ((Get-Date) -lt $deadline) {
        $path = Get-DebugSessionLayoutPath
        if ($path -and (Test-Path $path)) {
            try {
                $doc = (Get-Content $path -Raw -ErrorAction Stop) | ConvertFrom-Json
                foreach ($w in @($doc.windows)) { if ([string]$w.ipc_name -eq $target) { return $true } }
            } catch {}
        }
        Start-Sleep -Milliseconds 250
    }
    return $false
}

function Get-FrozenImages {
    if (-not (Test-Path $holderDir)) { return , @() }
    return , @(Get-ChildItem -LiteralPath $holderDir -File -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -match '^ghoztty-pty-host-\d+-[0-9a-f]{16}\.exe$' })
}

function Start-Section([string]$label, [string]$agentBin) {
    $state = Join-Path $work "state-$label"
    New-Item -ItemType Directory -Force (Get-GhozttyAgentStateDir -Root $state) | Out-Null
    $env:LOCALAPPDATA = $state
    $env:GHOSTTY_LOCAL_AGENT_BIN = $agentBin
    return $state
}

function Start-App([string]$label) {
    # persistence: on, EXPLICITLY - B kills and relaunches, and the relaunch
    # re-attaching the pane is half of what it measures.
    $p = Start-OnTestDesktop -Exe $Exe -Arguments @('--session-persistence=true', "--title=t4120-$label")
    $deadline = (Get-Date).AddSeconds(40)
    while ((Get-Date) -lt $deadline) {
        if (-not (Test-Alive $p.Pid)) { break }
        if ((Ghoz @('+list')).Output -match '\S') { return $p }
        Start-Sleep -Milliseconds 500
    }
    return $p
}

$env:GHOZTTY_AGENT_AUTOSTART = 'gate'
$env:GHOZTTY_PIPE_SUFFIX = "-t4120-$PID"
Remove-Item env:GHOZTTY_IPC_SOCKET -ErrorAction SilentlyContinue
Stop-Everything
$td = New-TestDesktop

try {
    # ------------------------------------------------------------------ A
    "A: side-by-side root WITH its launcher - the holder runs from a frozen image"
    $stateA = Start-Section 'a' $agent1
    $appA = Start-App 'a'
    $r = Ghoz @('+new-window', '--target=t4120')
    Assert 'A1 premise: the app is up and opened the t4120 window' ($r.ExitCode -eq 0) "exit $($r.ExitCode): $($r.Output)"
    $agentA = Wait-Agent $agent1
    Assert 'A2 the agent runs from the app-9.9.9 version folder' ($null -ne $agentA) `
        "agents: $(((Get-SandboxAgents) | ForEach-Object { $_.ExecutablePath }) -join ', ')"
    $recsA = Wait-HolderRecords $stateA 2
    Assert 'A3 the agent recorded a holder for each session (2)' ($recsA.Count -ge 2) "got $($recsA.Count)"

    $images = Get-FrozenImages
    $imageA = if ($images.Count -ge 1) { $images[0].FullName } else { '' }
    $holderImages = @($recsA.Keys | ForEach-Object { (Get-Proc $_).ExecutablePath })
    "  holder dir: $((@(Get-ChildItem -LiteralPath $holderDir -ErrorAction SilentlyContinue) | ForEach-Object Name) -join ', ')"
    "  holder images: $($holderImages -join ', ')"
    Assert 'A4 every holder runs from <root>\holder\ghoztty-pty-host-<proto>-<digest>.exe' (
        $images.Count -eq 1 -and $holderImages.Count -ge 2 -and
        @($holderImages | Where-Object { $_ -ine $imageA }).Count -eq 0
    ) "frozen=$($images.Count) images=$($holderImages -join ', ')"
    Assert 'A5 the frozen image is a byte-for-byte copy of the agent' (
        $imageA -and (Get-FileHash $imageA).Hash -eq (Get-FileHash $agent1).Hash)
    $tmps = @(Get-ChildItem -LiteralPath $holderDir -Filter '*.tmp' -ErrorAction SilentlyContinue)
    Assert 'A6 no temp copy is left in the holder folder' ($tmps.Count -eq 0) "$($tmps.Name -join ', ')"

    $panes = Get-PanePids
    $holderOf = @{}
    foreach ($pp in $panes) { $pr = Get-Proc $pp; if ($pr) { $holderOf[$pp] = [int]$pr.ParentProcessId } }
    Assert 'A7 every pane shell is a child of a frozen-image holder' (
        $panes.Count -ge 2 -and
        @($panes | Where-Object { -not $recsA.ContainsKey($holderOf[$_]) }).Count -eq 0
    ) "panes=$($panes -join ',') parents=$(($panes | ForEach-Object { $holderOf[$_] }) -join ',') holders=$($recsA.Keys -join ',')"

    # ------------------------------------------------------------------ B
    "B: an update to app-9.9.10 - the old version folder is free, the shells carry on"
    $imageAWrite = if ($imageA) { (Get-Item $imageA).LastWriteTimeUtc } else { $null }
    $imageAHash = if ($imageA) { (Get-FileHash $imageA).Hash } else { '' }
    [void](Wait-LayoutNames 't4120')

    # The new build: the same agent with different bytes (PE overlay data), so
    # its content digest - and therefore its frozen image - differs.
    New-Item -ItemType Directory -Force $app2 | Out-Null
    Copy-Item $AgentExe $agent2 -Force
    $fs = [System.IO.File]::Open($agent2, 'Append')
    try { $tag = [System.Text.Encoding]::ASCII.GetBytes("T4120-update-$PID"); $fs.Write($tag, 0, $tag.Length) } finally { $fs.Dispose() }
    [System.IO.File]::WriteAllText((Join-Path $sbsRoot 'current.json'), '{"version":"9.9.10"}')

    Stop-Process -Id $appA.Pid -Force -ErrorAction SilentlyContinue
    if ($agentA) { Stop-Process -Id ([int]$agentA.ProcessId) -Force -ErrorAction SilentlyContinue }
    $deadline = (Get-Date).AddSeconds(10)
    while ((Get-Date) -lt $deadline -and ((Test-Alive $appA.Pid) -or ($agentA -and (Test-Alive ([int]$agentA.ProcessId))))) {
        Start-Sleep -Milliseconds 200
    }

    $removed = $false; $removeErr = ''
    try { Remove-Item -LiteralPath $app1 -Recurse -Force -ErrorAction Stop; $removed = -not (Test-Path $app1) }
    catch { $removeErr = $_.Exception.Message }
    Assert 'B1 with sessions still live, the old app-9.9.9 folder can be deleted' $removed $removeErr
    Assert 'B2 every holder survived the update' (
        $recsA.Count -ge 2 -and @($recsA.Keys | Where-Object { -not (Test-Alive $_) }).Count -eq 0)
    Assert 'B3 every pane shell survived the update' (
        $panes.Count -ge 2 -and @($panes | Where-Object { -not (Test-Alive $_) }).Count -eq 0)

    $env:LOCALAPPDATA = $stateA
    $env:GHOSTTY_LOCAL_AGENT_BIN = $agent2
    $appB = Start-App 'b'
    $agentB = Wait-Agent $agent2
    Assert 'B4 the relaunched app''s agent runs from app-9.9.10' ($null -ne $agentB)
    $seen = @()
    foreach ($pp in $panes) { $seen = Wait-PanePid $pp 60 }
    Assert 'B5 every pane re-attached with its shell pid unchanged' (
        $panes.Count -ge 2 -and @($panes | Where-Object { $seen -notcontains $_ }).Count -eq 0
    ) "before=$($panes -join ',') after=$($seen -join ',')"
    $recsB = Get-HolderRecords $stateA
    Assert 'B6 the new agent kept the same holders (same pids, still alive)' (
        $recsA.Count -ge 2 -and
        @($recsA.Keys | Where-Object { -not $recsB.ContainsKey($_) -or -not (Test-Alive $_) }).Count -eq 0
    ) "before=$($recsA.Keys -join ',') after=$($recsB.Keys -join ',')"
    Assert 'B7 the first frozen image was not touched by the update' (
        $imageA -and (Test-Path $imageA) -and
        (Get-Item $imageA).LastWriteTimeUtc -eq $imageAWrite -and (Get-FileHash $imageA).Hash -eq $imageAHash)

    $r = Ghoz @('+new-window', '--target=t4120-new')
    $recsB2 = Wait-HolderRecords $stateA ($recsB.Count + 1)
    $newPids = @($recsB2.Keys | Where-Object { -not $recsA.ContainsKey($_) })
    $newImage = if ($newPids.Count -ge 1) { (Get-Proc $newPids[0]).ExecutablePath } else { '' }
    $imagesB = Get-FrozenImages
    "  new holder image: $newImage"
    Assert 'B8 a new session after the update runs from the new build''s own frozen image' (
        $r.ExitCode -eq 0 -and $newImage -and $newImage -ine $imageA -and
        $newImage.StartsWith($holderDir, 'OrdinalIgnoreCase') -and
        (Get-FileHash $newImage).Hash -eq (Get-FileHash $agent2).Hash
    ) "exit=$($r.ExitCode) image=$newImage"
    Assert 'B9 the holder folder now holds exactly the two builds'' images' ($imagesB.Count -eq 2) `
        "$($imagesB.Name -join ', ')"

    # ------------------------------------------------------------------ C
    "C: CONTROL - the same root with the launcher removed"
    Stop-Everything
    Remove-Item -LiteralPath (Join-Path $sbsRoot 'ghoztty-agent.exe') -Force -ErrorAction SilentlyContinue
    Remove-Item -LiteralPath $holderDir -Recurse -Force -ErrorAction SilentlyContinue
    $stateC = Start-Section 'c' $agent2
    $appC = Start-App 'c'
    $recsC = Wait-HolderRecords $stateC 1
    $imgC = @($recsC.Keys | ForEach-Object { (Get-Proc $_).ExecutablePath })
    "  holder images: $($imgC -join ', ')"
    Assert 'C1 without a launcher the holder runs from the agent''s own app-9.9.10 image' (
        $imgC.Count -ge 1 -and @($imgC | Where-Object { $_ -ine $agent2 }).Count -eq 0
    ) "got: $($imgC -join ', ')"
    Assert 'C2 without a launcher no holder folder is created' (-not (Test-Path $holderDir))
}
catch {
    # An unwind is a red run, never a quiet one that still reaches a verdict.
    "  FAIL the body ran to its end - $_"
    $script:failures++
}
finally {
    Stop-Everything
    Remove-TestDesktop | Out-Null
    Remove-ItemProperty -Path $runKey -Name $valueName -ErrorAction SilentlyContinue
    if ($null -ne $savedRun) { Set-ItemProperty -Path $runKey -Name $valueName -Value $savedRun }
    $env:LOCALAPPDATA = $savedLocalAppData
    if ($null -ne $savedAutostart) { $env:GHOZTTY_AGENT_AUTOSTART = $savedAutostart }
    else { Remove-Item env:GHOZTTY_AGENT_AUTOSTART -ErrorAction SilentlyContinue }
    if ($null -ne $savedAgentBin) { $env:GHOSTTY_LOCAL_AGENT_BIN = $savedAgentBin }
    else { Remove-Item env:GHOSTTY_LOCAL_AGENT_BIN -ErrorAction SilentlyContinue }
    if ($null -ne $savedPipe) { $env:GHOZTTY_PIPE_SUFFIX = $savedPipe }
    else { Remove-Item env:GHOZTTY_PIPE_SUFFIX -ErrorAction SilentlyContinue }
    if ($null -ne $savedSocket) { $env:GHOZTTY_IPC_SOCKET = $savedSocket }
    Remove-Item -Recurse -Force $work -ErrorAction SilentlyContinue
}

Complete-TestBody
if ($script:failures -eq 0) {
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $repo 'scripts\guard-due.ps1') `
        update -Guard sbs-holder -Repo $repo 2>&1 | ForEach-Object { "  $_" }
}

""
Write-TestVerdict -Pass $script:passes -Fail $script:failures
