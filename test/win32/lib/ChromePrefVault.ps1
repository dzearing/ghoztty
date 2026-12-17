# ChromePrefVault.ps1 - T2726. A GUI run on the user's real LOCALAPPDATA starts
# from the design defaults for every remembered chrome preference, and puts the
# user's own debug preferences back when it exits.
#
# THE DEFECT. The debug build remembers chrome tastes in small files under
# %LOCALAPPDATA%\ghoztty\*-debug (the TOC card width, the pane sidebar's
# flags and order, the diff style, panel frames, the palette history, ...).
# A worker of scripts\acceptance-parallel.ps1 has a private LOCALAPPDATA, so a
# pooled run never sees them. Everything else does: a script run by hand, the
# runner's main / exclusive / serial phases and its alone-confirm re-runs, and
# both lanes' turns, all on the same per-user folder. So one run's drag or
# toggle became the next run's "default": on 2026-11-05 a 360 DIP card width a
# run left on 2026-10-27 had kept viewer-narrow-pane.ps1 section A red for nine
# days (T2380), measuring box history instead of the build.
#
# THE FIX. Loading lib\TestDesktop.ps1 (the one helper every app launch goes
# through - desktop-launch-audit.ps1 holds that) calls
# Initialize-TestChromePrefVault. When this process's LOCALAPPDATA IS the real
# per-user folder it:
#
#   1. snapshots the preference files below into a VAULT
#      (%LOCALAPPDATA%\ghoztty\test-chrome-vault), once per set of concurrent
#      runs - a second run that arrives while the first holds the vault adds
#      itself as a holder and does not re-snapshot the first run's resets;
#   2. deletes the `reset` class, so the app starts from its design defaults
#      exactly the way it does in a worker;
#   3. arms a PowerShell.Exiting teardown that, when the LAST live holder
#      leaves, copies the user's originals back and removes files that were
#      not there before.
#
# A run that was killed cannot run its teardown; the next run that finds the
# vault with no live holder restores those originals FIRST, then snapshots. A
# holder is a pid plus its process start time, so a reused pid is not mistaken
# for the run that wrote it.
#
# WHAT IS NOT IN IT, AND WHY IT IS CHECKED. The `-debug` names the app derives
# that are not chrome preferences (session layout, agent state, update and
# relaunch markers, logs) are the subject of their own clean-slate rules, so
# they are `exempt` here with a reason. Every `-debug` name literal in
# src\apprt\win32\*.zig must be classified in $ChromePrefVaultTable:
# Get-ChromePrefVaultFindings fails an unclassified one (a new preference that
# would otherwise leak run to run unseen) and a stale row (one whose literal is
# gone). test\win32\chrome-pref-vault.ps1 runs it, as a harness-floor member.

Set-StrictMode -Off

# File   - the src\apprt\win32 module that spells the literal (leaf name)
# Literal- the string literal as it appears in that module's non-test code
# Class  - reset    : deleted at run start, restored at the last exit
#          preserve : not reset (resetting would change what a launch shows),
#                     but snapshotted and restored, so a run cannot leave it moved
#          exempt   : not a chrome preference; another rule owns it
# Names  - for reset/preserve: the file names under <LOCALAPPDATA>\ghoztty it
#          produces (a `*` wildcard for a per-window family)
$script:ChromePrefVaultTable = @(
    # --- reset: remembered chrome tastes --------------------------------------
    [pscustomobject]@{ File = 'viewer_prefs.zig'; Literal = '-debug'; Class = 'reset'; Names = @('viewer_sidepanel_width-debug', 'viewer_diff_style-debug'); Why = 'TOC card width and diff style (T2380 was the card width)' }
    [pscustomobject]@{ File = 'pane_sidebar_prefs.zig'; Literal = 'pane_sidebar-debug'; Class = 'reset'; Names = @('pane_sidebar-debug'); Why = 'pane sidebar expanded/hidden/width flags' }
    [pscustomobject]@{ File = 'pane_sidebar_window_order.zig'; Literal = 'pane_sidebar_order-debug'; Class = 'reset'; Names = @('pane_sidebar_order-debug'); Why = 'all-windows sidebar order' }
    [pscustomobject]@{ File = 'window_memory.zig'; Literal = 'window_placement-debug'; Class = 'reset'; Names = @('window_placement-debug'); Why = 'last window size and maximized flag (T267 also clears it per launch)' }
    [pscustomobject]@{ File = 'panel_frame_memory.zig'; Literal = '-debug'; Class = 'reset'; Names = @('*-frame-debug'); Why = 'remembered panel frames (shortcut guide, ...)' }
    [pscustomobject]@{ File = 'chooser_session_sort.zig'; Literal = 'chooser_session_sort-debug'; Class = 'reset'; Names = @('chooser_session_sort-debug'); Why = 'machine chooser session sort' }
    [pscustomobject]@{ File = 'ShortcutGuideWindow.zig'; Literal = 'shortcut-guide-unbound-debug'; Class = 'reset'; Names = @('shortcut-guide-unbound-debug'); Why = 'shortcut guide "show unbound" toggle' }
    [pscustomobject]@{ File = 'app_notices.zig'; Literal = 'palette-history-debug.json'; Class = 'reset'; Names = @('palette-history-debug.json'); Why = 'command palette recents, which reorder its rows' }
    # --- preserve: snapshot and restore, never reset ---------------------------
    [pscustomobject]@{ File = 'whats_new_seen.zig'; Literal = 'whats-new-seen-debug'; Class = 'preserve'; Names = @('whats-new-seen-debug'); Why = 'absent reads as "every note is new", which would change what a launch shows' }
    # --- exempt: not chrome preferences ----------------------------------------
    [pscustomobject]@{ File = 'ShortcutGuideWindow.zig'; Literal = 'ghoztty-shortcuts-debug.html'; Class = 'exempt'; Names = @(); Why = 'a %TEMP% render of the guide, rewritten every open' }
    [pscustomobject]@{ File = 'app_agent_upgrade.zig'; Literal = '-debug'; Class = 'exempt'; Names = @(); Why = 'the agent-upgrade defer marker suffix, relaunch state' }
    [pscustomobject]@{ File = 'app_update_check.zig'; Literal = 'update-offer-debug.txt'; Class = 'exempt'; Names = @(); Why = 'update offer state; update harnesses own it' }
    [pscustomobject]@{ File = 'app_update_apply.zig'; Literal = 'update-auto-apply-debug.txt'; Class = 'exempt'; Names = @(); Why = 'update auto-apply state; update harnesses own it' }
    [pscustomobject]@{ File = 'app_notices.zig'; Literal = 'orphan-notify-debug.json'; Class = 'exempt'; Names = @(); Why = 'session orphan notice state; persistence harnesses own it' }
    [pscustomobject]@{ File = 'LocalAgent.zig'; Literal = 'GhozttyAgent-debug'; Class = 'exempt'; Names = @(); Why = 'agent Run-key value name (HarnessLeak.ps1)' }
    [pscustomobject]@{ File = 'LocalAgent.zig'; Literal = 'local-agent-debug'; Class = 'exempt'; Names = @(); Why = 'agent state dir; CleanSlate and the agent lineage own it' }
    [pscustomobject]@{ File = 'LocalAgent.zig'; Literal = '-debug'; Class = 'exempt'; Names = @(); Why = 'agent lineage suffix' }
    [pscustomobject]@{ File = 'setup_sbs.zig'; Literal = 'GhozttyAgent-debug'; Class = 'exempt'; Names = @(); Why = 'the Run value the side-by-side uninstall removes when it names its root (T4157)' }
    [pscustomobject]@{ File = 'setup_sbs.zig'; Literal = 'ghoztty-debug'; Class = 'exempt'; Names = @(); Why = 'the protocol class the side-by-side uninstall removes when it names its root (T4157)' }
    [pscustomobject]@{ File = 'PathInstaller.zig'; Literal = 'PathEntry-debug';Class = 'exempt'; Names = @(); Why = 'HKCU registry value, not a file' }
    [pscustomobject]@{ File = 'exit_reason.zig'; Literal = 'exit-log-debug.txt'; Class = 'exempt'; Names = @(); Why = 'a log' }
    [pscustomobject]@{ File = 'host_defaults.zig'; Literal = 'host_defaults-debug.json'; Class = 'exempt'; Names = @(); Why = 'per-host remote defaults; remote harnesses own it' }
    [pscustomobject]@{ File = 'machine_cache.zig'; Literal = 'machines-debug.json'; Class = 'exempt'; Names = @(); Why = 'machine cache; remote harnesses own it' }
    [pscustomobject]@{ File = 'relaunch_guard.zig'; Literal = 'agent-refresh-debug.marker'; Class = 'exempt'; Names = @(); Why = 'relaunch marker' }
    [pscustomobject]@{ File = 'relaunch_guard.zig'; Literal = 'app-restart-debug.marker'; Class = 'exempt'; Names = @(); Why = 'relaunch marker' }
    [pscustomobject]@{ File = 'relaunch_guard.zig'; Literal = 'update-relaunch-debug.marker'; Class = 'exempt'; Names = @(); Why = 'relaunch marker (side-by-side update, T4155)' }
    [pscustomobject]@{ File = 'relay_manifest.zig'; Literal = 'remote-windows-debug'; Class = 'exempt'; Names = @(); Why = 'remote window manifest; session state' }
    [pscustomobject]@{ File = 'session_layout.zig'; Literal = 'session-layout-debug'; Class = 'exempt'; Names = @(); Why = 'session layout; every GUI script clears it (T131)' }
    [pscustomobject]@{ File = 'setup_main.zig'; Literal = 'setup-debug'; Class = 'exempt'; Names = @(); Why = 'installer setup state' }
    [pscustomobject]@{ File = 'update_apply.zig'; Literal = 'update-failed-debug'; Class = 'exempt'; Names = @(); Why = 'update failure marker' }
    [pscustomobject]@{ File = 'update_install.zig'; Literal = 'updates-debug'; Class = 'exempt'; Names = @(); Why = 'update download dir' }
    [pscustomobject]@{ File = 'update_reopen.zig'; Literal = 'update-reopen-debug'; Class = 'exempt'; Names = @(); Why = 'update reopen marker' }
    [pscustomobject]@{ File = 'webview2_paths.zig'; Literal = '-debug'; Class = 'exempt'; Names = @(); Why = 'WebView2 profile dir; WebViewLane settles it' }
)
# This file's own path, captured at dot-source time for the exit teardown.
$script:ChromePrefVaultLib = $PSCommandPath

function Get-ChromePrefVaultTable { return $script:ChromePrefVaultTable }

<#
Every `-debug` string literal in the non-test, non-comment code of the given
zig files. Zig's top-level `test "..." {` blocks end at a `}` in column 0
(zig fmt), which is what the skip keys on.
#>
function Get-ChromePrefDebugLiterals {
    param([Parameter(Mandatory = $true)][string]$SrcDir)
    $out = New-Object System.Collections.ArrayList
    foreach ($f in @(Get-ChildItem -LiteralPath $SrcDir -Filter '*.zig' -File)) {
        $lines = [System.IO.File]::ReadAllLines($f.FullName)
        $inTest = $false
        for ($i = 0; $i -lt $lines.Length; $i++) {
            $l = $lines[$i]
            if ($inTest) { if ($l -match '^\}') { $inTest = $false }; continue }
            if ($l -match '^test\s+"') { $inTest = $true; continue }
            if ($l -match '^\s*//') { continue }
            foreach ($m in [regex]::Matches($l, '"([^"\\]*-debug[^"\\]*)"')) {
                [void]$out.Add([pscustomobject]@{ File = $f.Name; Literal = $m.Groups[1].Value; Line = $i + 1 })
            }
        }
    }
    return $out.ToArray()
}

<#
Findings: `unclassified` - a literal no row names (file + literal), and
`stale` - a row whose literal its file no longer spells.
#>
function Get-ChromePrefVaultFindings {
    param(
        [Parameter(Mandatory = $true)][string]$SrcDir,
        $Table = $script:ChromePrefVaultTable
    )
    $lits = @(Get-ChromePrefDebugLiterals -SrcDir $SrcDir)
    $known = @{}
    foreach ($r in @($Table)) { $known["$($r.File)|$($r.Literal)"] = $r }
    $seen = @{}
    $out = New-Object System.Collections.ArrayList
    foreach ($x in $lits) {
        $k = "$($x.File)|$($x.Literal)"
        $seen[$k] = $true
        if (-not $known.ContainsKey($k)) {
            [void]$out.Add([pscustomobject]@{ Kind = 'unclassified'; File = $x.File; Literal = $x.Literal; Line = $x.Line })
        }
    }
    foreach ($k in @($known.Keys)) {
        if (-not $seen.ContainsKey($k)) {
            $r = $known[$k]
            [void]$out.Add([pscustomobject]@{ Kind = 'stale'; File = $r.File; Literal = $r.Literal; Line = 0 })
        }
    }
    return $out.ToArray()
}

# --- the vault ----------------------------------------------------------------

function Get-ChromePrefVaultDir {
    param([Parameter(Mandatory = $true)][string]$LocalAppData)
    return (Join-Path $LocalAppData 'ghoztty\test-chrome-vault')
}

# The preference files of the given classes that exist now, plus (for a
# non-wildcard name) the path it WOULD have, flagged by Exists.
function Get-ChromePrefPaths {
    param(
        [Parameter(Mandatory = $true)][string]$LocalAppData,
        [string[]]$Class = @('reset', 'preserve')
    )
    $dir = Join-Path $LocalAppData 'ghoztty'
    $out = New-Object System.Collections.ArrayList
    $seen = @{}
    foreach ($r in @($script:ChromePrefVaultTable | Where-Object { $Class -contains $_.Class })) {
        foreach ($n in @($r.Names)) {
            if ($n -match '\*') {
                if (Test-Path -LiteralPath $dir) {
                    foreach ($f in @(Get-ChildItem -LiteralPath $dir -Filter $n -File -ErrorAction SilentlyContinue)) {
                        if (-not $seen.ContainsKey($f.Name)) { $seen[$f.Name] = $true; [void]$out.Add([pscustomobject]@{ Name = $f.Name; Path = $f.FullName; Class = $r.Class; Pattern = $n }) }
                    }
                }
            } elseif (-not $seen.ContainsKey($n)) {
                $seen[$n] = $true
                [void]$out.Add([pscustomobject]@{ Name = $n; Path = (Join-Path $dir $n); Class = $r.Class; Pattern = $n })
            }
        }
    }
    return $out.ToArray()
}

function Get-ChromePrefProcessStamp {
    param([int]$ProcessId)
    try {
        $p = [System.Diagnostics.Process]::GetProcessById($ProcessId)
        return [string]$p.StartTime.ToUniversalTime().Ticks
    } catch { return $null }
}

# Live holders, with the dead ones' files removed. A holder file is
# `holders\<pid>` holding that process's start-time stamp.
function Get-ChromePrefVaultHolders {
    param([Parameter(Mandatory = $true)][string]$VaultDir)
    $hd = Join-Path $VaultDir 'holders'
    $live = New-Object System.Collections.ArrayList
    if (-not (Test-Path -LiteralPath $hd)) { return $live.ToArray() }
    foreach ($h in @(Get-ChildItem -LiteralPath $hd -File -ErrorAction SilentlyContinue)) {
        $want = ''
        try { $want = ([System.IO.File]::ReadAllText($h.FullName)).Trim() } catch { $want = '' }
        $id = 0
        $now = $null
        if ([int]::TryParse($h.Name, [ref]$id)) { $now = Get-ChromePrefProcessStamp -ProcessId $id }
        if ($now -and $want -and $now -eq $want) { [void]$live.Add($id) }
        else { Remove-Item -LiteralPath $h.FullName -Force -ErrorAction SilentlyContinue }
    }
    return $live.ToArray()
}

# Put the vaulted originals back: copy each snapshotted file home, and delete
# any preference file present now that the snapshot says was absent. Then drop
# the snapshot. Returns the number of files written or removed.
function Restore-ChromePrefOriginals {
    param(
        [Parameter(Mandatory = $true)][string]$LocalAppData,
        [Parameter(Mandatory = $true)][string]$VaultDir
    )
    $orig = Join-Path $VaultDir 'originals'
    $manifest = Join-Path $VaultDir 'manifest.txt'
    if (-not (Test-Path -LiteralPath $manifest)) { return 0 }
    $had = @{}
    foreach ($n in @([System.IO.File]::ReadAllLines($manifest))) { if ($n.Trim()) { $had[$n.Trim()] = $true } }
    $changed = 0
    $dir = Join-Path $LocalAppData 'ghoztty'
    foreach ($p in @(Get-ChromePrefPaths -LocalAppData $LocalAppData)) {
        if (-not $had.ContainsKey($p.Name) -and (Test-Path -LiteralPath $p.Path)) {
            Remove-Item -LiteralPath $p.Path -Force -ErrorAction SilentlyContinue
            $changed++
        }
    }
    foreach ($n in @($had.Keys)) {
        $src = Join-Path $orig $n
        if (Test-Path -LiteralPath $src) {
            Copy-Item -LiteralPath $src -Destination (Join-Path $dir $n) -Force
            $changed++
        }
    }
    Remove-Item -LiteralPath $orig -Recurse -Force -ErrorAction SilentlyContinue
    Remove-Item -LiteralPath $manifest -Force -ErrorAction SilentlyContinue
    return $changed
}

function Invoke-ChromePrefVaultLocked {
    param([Parameter(Mandatory = $true)][scriptblock]$Body, [string]$MutexName = 'Local\ghoztty-test-chrome-pref-vault')
    $m = New-Object System.Threading.Mutex($false, $MutexName)
    $got = $false
    try {
        try { $got = $m.WaitOne(15000) } catch [System.Threading.AbandonedMutexException] { $got = $true }
        if (-not $got) { throw "chrome-pref vault: could not take $MutexName within 15s" }
        return (& $Body)
    } finally {
        if ($got) { try { $m.ReleaseMutex() } catch { } }
        $m.Dispose()
    }
}

<#
Join the vault as holder $HolderPid: restore a dead run's originals, snapshot
when nobody live holds it, register, then reset the `reset` class. Returns
{ Snapshotted, Recovered, Reset, Holders }.
#>
function Enter-ChromePrefVault {
    param(
        [Parameter(Mandatory = $true)][string]$LocalAppData,
        [int]$HolderPid = $PID,
        [string]$MutexName = 'Local\ghoztty-test-chrome-pref-vault'
    )
    $vault = Get-ChromePrefVaultDir -LocalAppData $LocalAppData
    return (Invoke-ChromePrefVaultLocked -MutexName $MutexName -Body {
            [void](New-Item -ItemType Directory -Force -Path (Join-Path $vault 'holders'))
            $live = @(Get-ChromePrefVaultHolders -VaultDir $vault | Where-Object { $_ -ne $HolderPid })
            $recovered = 0
            $snap = $false
            if ($live.Count -eq 0) {
                $recovered = Restore-ChromePrefOriginals -LocalAppData $LocalAppData -VaultDir $vault
                $orig = Join-Path $vault 'originals'
                [void](New-Item -ItemType Directory -Force -Path $orig)
                $names = New-Object System.Collections.ArrayList
                foreach ($p in @(Get-ChromePrefPaths -LocalAppData $LocalAppData)) {
                    if (Test-Path -LiteralPath $p.Path) {
                        Copy-Item -LiteralPath $p.Path -Destination (Join-Path $orig $p.Name) -Force
                        [void]$names.Add($p.Name)
                    }
                }
                # The manifest is written LAST: its presence is what says the
                # snapshot is whole and may be restored.
                [System.IO.File]::WriteAllLines((Join-Path $vault 'manifest.txt'), [string[]]@($names))
                $snap = $true
            }
            $stamp = Get-ChromePrefProcessStamp -ProcessId $HolderPid
            [System.IO.File]::WriteAllText((Join-Path $vault "holders\$HolderPid"), [string]$stamp)
            $reset = 0
            foreach ($p in @(Get-ChromePrefPaths -LocalAppData $LocalAppData -Class 'reset')) {
                if (Test-Path -LiteralPath $p.Path) { Remove-Item -LiteralPath $p.Path -Force -ErrorAction SilentlyContinue; $reset++ }
            }
            [pscustomobject]@{ Snapshotted = $snap; Recovered = $recovered; Reset = $reset; Holders = ($live.Count + 1) }
        })
}

<#
Leave the vault. When no live holder remains, the originals go back and the
vault directory is removed. Returns { Restored (bool), Changed, Holders }.
#>
function Exit-ChromePrefVault {
    param(
        [Parameter(Mandatory = $true)][string]$LocalAppData,
        [int]$HolderPid = $PID,
        [string]$MutexName = 'Local\ghoztty-test-chrome-pref-vault'
    )
    $vault = Get-ChromePrefVaultDir -LocalAppData $LocalAppData
    if (-not (Test-Path -LiteralPath $vault)) { return [pscustomobject]@{ Restored = $false; Changed = 0; Holders = 0 } }
    return (Invoke-ChromePrefVaultLocked -MutexName $MutexName -Body {
            Remove-Item -LiteralPath (Join-Path $vault "holders\$HolderPid") -Force -ErrorAction SilentlyContinue
            $live = @(Get-ChromePrefVaultHolders -VaultDir $vault)
            if ($live.Count -gt 0) { return [pscustomobject]@{ Restored = $false; Changed = 0; Holders = $live.Count } }
            $changed = Restore-ChromePrefOriginals -LocalAppData $LocalAppData -VaultDir $vault
            Remove-Item -LiteralPath $vault -Recurse -Force -ErrorAction SilentlyContinue
            [pscustomobject]@{ Restored = $true; Changed = $changed; Holders = 0 }
        })
}

<#
Should this process vault? Exactly when LOCALAPPDATA is the real per-user
folder (a worker's private root, or a script's own sandbox, is already
hermetic). Pure, for the same reason as Test-TestConfigHomeNeeded.
#>
function Test-ChromePrefVaultNeeded {
    param([string]$LocalAppData, [string]$RealLocalAppData)
    if ([string]::IsNullOrEmpty($LocalAppData) -or [string]::IsNullOrEmpty($RealLocalAppData)) { return $false }
    $norm = { param($p) ([string]$p).Trim().TrimEnd('\', '/').ToLowerInvariant() }
    return ((& $norm $LocalAppData) -eq (& $norm $RealLocalAppData))
}

# Once per process, from lib\TestDesktop.ps1's load. Silent when not needed.
# GHOZTTY_TEST_CHROME_PREFS=keep skips it for a hand run that wants to keep
# what the user's debug app remembers.
function Initialize-TestChromePrefVault {
    if ($global:GhozttyChromePrefVaultArmed) { return }
    if ($env:GHOZTTY_TEST_CHROME_PREFS -eq 'keep') { return }
    $real = ''
    try { $real = [Environment]::GetFolderPath('LocalApplicationData') } catch { $real = '' }
    if (-not (Test-ChromePrefVaultNeeded -LocalAppData $env:LOCALAPPDATA -RealLocalAppData $real)) { return }
    $lad = $env:LOCALAPPDATA
    try {
        $r = Enter-ChromePrefVault -LocalAppData $lad
    } catch {
        Write-Host "chrome-pref vault: not armed ($($_.Exception.Message)) - this run reads whatever chrome preferences the last one left (T2726)"
        return
    }
    $global:GhozttyChromePrefVaultArmed = $lad
    if ($r.Reset -gt 0 -or $r.Recovered -gt 0) {
        Write-Host ("chrome-pref vault: {0} remembered chrome preference(s) reset to design defaults for this run{1}; restored at exit (T2726)" -f $r.Reset, $(if ($r.Recovered -gt 0) { ", after restoring $($r.Recovered) a killed run left" } else { '' }))
    }
    $lib = $script:ChromePrefVaultLib
    if (-not $lib) { $lib = Join-Path $PSScriptRoot 'ChromePrefVault.ps1' }
    $block = [scriptblock]::Create((
            "try {{ . '{0}'; [void](Exit-ChromePrefVault -LocalAppData '{1}' -HolderPid {2}) }} catch {{ }}" -f
            ($lib -replace "'", "''"), ($lad -replace "'", "''"), $PID))
    Register-EngineEvent -SourceIdentifier PowerShell.Exiting -Action $block | Out-Null
}
