# T1950 acceptance: scripts\rdp-perf-probe.ps1 measures what it says it does.
#
# The probe is the instrument the user runs inside a Remote Desktop / Cloud PC
# session to say where Ghoztty's cost goes there. It is only worth anything if
# its numbers are real, and its first draft already broke once on a CLI flag
# (`+send-keys --name=` is not a flag, so every echo sample timed out and the
# report printed `0/12` without complaint). So this runs it end to end against
# the debug build, with the software path FORCED the way the Cloud PC reaches
# it (GHOZTTY_GL_FORCE_VERSION=1.1 + GALLIUM_DRIVER=d3d12 +
# LIBGL_ALWAYS_SOFTWARE=1, i.e. Mesa d3d12 on WARP), and asserts:
#
#   SNAPSHOT. Part 1 finds the instance this script launched, measures its CPU,
#   names opengl32.dll among its loaded modules, counts its 1 window / 1 pane
#   over the instance's pipe, and reads the console session as NOT remote
#   (SM_REMOTESESSION is 0 here; a real remote session is T1256's, which this
#   box cannot originate).
#
#   MEASURED. Part 2 produces a row for both modes with every echo sample
#   answered, the renderer's own low-power line under each, and the cap
#   VISIBLE through the probe: the unfocused spinner presents at <= 6 fps
#   under `auto` and at >= 8 under `off`. A probe that measured the wrong pane,
#   or measured nothing, cannot pass that.
#
#   CLEAN. The probe's instances are gone afterwards, and none of them ever
#   became foreground on the interactive desktop (-TestDesktop puts them on a
#   background desktop).
#
# -NegativeControl asserts the spinner is NOT capped under `auto`, and MUST fail.
#
# BOX STATE (T2783). When a spinner row goes red (`off` under its threshold, or
# `auto` at 0), the script prints what the box was doing over the probe run:
# system-wide CPU load, the busiest processes, the power plan and AC/battery
# state, the other ghoztty.exe processes and the foreground app. On 2026-11-04
# the off row read 3-3.7 fps for a build that reads 10 since, and nothing was
# left to say why. Report-only: it never changes a verdict. -OffThreshold
# raises the off bar to force that red on purpose (the block's own check).
#
#   powershell -NoProfile -File test\win32\rdp-perf-probe.ps1
param([string]$ExePath, [switch]$NegativeControl, [double]$OffThreshold = 8)

. (Join-Path $PSScriptRoot 'lib\CleanSlate.ps1')
$ErrorActionPreference = 'Stop'
$repo = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
$exe = Join-Path $repo 'zig-out\bin\ghoztty.exe'
if ($ExePath) { $exe = $ExePath }
$probe = Join-Path $repo 'scripts\rdp-perf-probe.ps1'

$env:GHOZTTY_PIPE_SUFFIX = "-rdpprobe-t$PID"

. (Join-Path $PSScriptRoot 'lib\TestDesktop.ps1')
. (Join-Path $PSScriptRoot 'lib\TestScore.ps1')

$script:pass = 0
$script:fail = 0
$script:skipped = 0
function Assert([bool]$cond, [string]$label) {
    if ($cond) { $script:pass++; Write-Host "PASS  $label" }
    else { $script:fail++; Write-Host "FAIL  $label" -ForegroundColor Red }
}

function Set-SoftwarePath([bool]$on) {
    if ($on) {
        $env:GHOZTTY_GL_FORCE_VERSION = '1.1'
        $env:GALLIUM_DRIVER = 'd3d12'
        $env:LIBGL_ALWAYS_SOFTWARE = '1'
    } else {
        Remove-Item Env:\GHOZTTY_GL_FORCE_VERSION, Env:\GALLIUM_DRIVER, Env:\LIBGL_ALWAYS_SOFTWARE -ErrorAction SilentlyContinue
    }
}

function Get-RepoAppPids {
    @(Get-CimInstance Win32_Process -Filter "Name = 'ghoztty.exe'" | Where-Object { $_.ExecutablePath -eq $exe } | ForEach-Object { [int]$_.ProcessId })
}

# --- BOX STATE (T2783) -------------------------------------------------------
if (-not ('RdpProbeBox' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class RdpProbeBox {
    [DllImport("kernel32.dll")] static extern bool GetSystemTimes(out long idle, out long kernel, out long user);
    [DllImport("user32.dll")] static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
    public static long[] Times() { long i, k, u; GetSystemTimes(out i, out k, out u); return new long[] { i, k, u }; }
    public static int ForegroundPid() { uint p = 0; IntPtr h = GetForegroundWindow(); if (h == IntPtr.Zero) return 0; GetWindowThreadProcessId(h, out p); return (int)p; }
}
'@
}

function Get-ForegroundLabel {
    $fp = [RdpProbeBox]::ForegroundPid()
    if ($fp -eq 0) { return 'none (no foreground window)' }
    $p = Get-Process -Id $fp -ErrorAction SilentlyContinue
    if ($p) { return "$($p.ProcessName) (pid $fp)" }
    return "pid $fp (gone)"
}

function Get-OtherGhozttyLabel([int[]]$exclude) {
    $others = @(Get-CimInstance Win32_Process -Filter "Name = 'ghoztty.exe'" | Where-Object { $exclude -notcontains [int]$_.ProcessId })
    if ($others.Count -eq 0) { return '0' }
    $list = ($others | ForEach-Object { "pid $($_.ProcessId) $($_.ExecutablePath)" }) -join '; '
    return "$($others.Count): $list"
}

# Take one snapshot at the start of the probe run; Get-BoxStateReport reads the
# deltas against it at the end. Cheap enough to run on every run, green or red.
function Start-BoxStateWindow([int[]]$exclude) {
    $cpu = @{}
    foreach ($p in Get-Process -ErrorAction SilentlyContinue) {
        try { $cpu[$p.Id] = @{ Name = $p.ProcessName; Ms = $p.TotalProcessorTime.TotalMilliseconds } } catch { }
    }
    [pscustomobject]@{
        At = [DateTime]::UtcNow; Times = [RdpProbeBox]::Times(); Cpu = $cpu
        Foreground = (Get-ForegroundLabel); Others = (Get-OtherGhozttyLabel $exclude)
    }
}

function Get-BoxStateReport($start, [int[]]$exclude) {
    $lines = @()
    $secs = ([DateTime]::UtcNow - $start.At).TotalSeconds
    $t1 = [RdpProbeBox]::Times()
    $idle = $t1[0] - $start.Times[0]
    $total = ($t1[1] - $start.Times[1]) + ($t1[2] - $start.Times[2])   # kernel time includes idle
    $load = if ($total -gt 0) { [math]::Round(100.0 * ($total - $idle) / $total, 1) } else { -1 }
    $lines += ('system CPU over the probe run ({0:0} s): {1}% busy across {2} logical processors' -f $secs, $load, [Environment]::ProcessorCount)
    $busiest = @()
    foreach ($p in Get-Process -ErrorAction SilentlyContinue) {
        if ($p.Id -eq 0) { continue }   # Idle
        $was = $start.Cpu[$p.Id]
        $ms = 0.0
        try { $ms = $p.TotalProcessorTime.TotalMilliseconds } catch { continue }
        $delta = if ($was) { $ms - $was.Ms } else { $ms }
        if ($delta -gt 0) { $busiest += [pscustomobject]@{ Name = $p.ProcessName; Pid = $p.Id; Cores = $delta / 1000.0 / [math]::Max($secs, 0.001) } }
    }
    $top = @($busiest | Sort-Object Cores -Descending | Select-Object -First 5 | ForEach-Object { '{0} (pid {1}) {2:0.00} cores' -f $_.Name, $_.Pid, $_.Cores })
    $lines += "busiest processes: $($top -join '; ')"
    $scheme = (& powercfg /getactivescheme | Out-String).Trim()
    if (-not $scheme) { $scheme = 'unknown (powercfg answered nothing)' }
    $lines += "power plan: $scheme"
    $bat = @(Get-CimInstance Win32_Battery -ErrorAction SilentlyContinue)
    if ($bat.Count -eq 0) { $lines += 'power source: AC (no battery present)' }
    else {
        $b = $bat[0]
        $src = if ($b.BatteryStatus -eq 1) { 'battery (discharging)' } else { "AC (battery status $($b.BatteryStatus))" }
        $lines += "power source: $src, charge $($b.EstimatedChargeRemaining)%"
    }
    $lines += "other ghoztty.exe at start: $($start.Others)"
    $lines += "other ghoztty.exe now: $(Get-OtherGhozttyLabel $exclude)"
    $lines += "foreground at start: $($start.Foreground); now: $(Get-ForegroundLabel)"
    return ,$lines
}

[void](Stop-RepoGhoztty -Exe $exe -AppOnly -SettleMs 500)
Start-TestForegroundWatch
$td = New-TestDesktop
$out = Join-Path $env:TEMP "ghoztty-rdpprobe-t$PID.md"
$probePids = @()

try {
    Set-SoftwarePath $true
    # persistence: off - --session-persistence=false; the snapshot counts this
    # instance's windows and panes, so a restored layout would change the count.
    $app = Start-OnTestDesktop -Exe $exe -Arguments @('--config-default-files=false', '--session-persistence=false', '--command=cmd.exe')
    Start-Sleep -Seconds 3
    if ($app.Process -and $app.Process.HasExited) { Write-Host 'SETUP FAIL: GUI died at launch'; exit 1 }

    $boxStart = Start-BoxStateWindow @($app.Pid)
    $console = & powershell -NoProfile -ExecutionPolicy Bypass -File $probe -Exe $exe -Seconds 6 -Measure -TestDesktop -Out $out 2>&1 | ForEach-Object { "$_" } | Out-String
    $boxLines = Get-BoxStateReport $boxStart @($app.Pid)
    $probeExit = $LASTEXITCODE
    Assert ($probeExit -eq 0) "the probe exits 0 (exit $probeExit)"
    Assert (Test-Path $out) 'the probe wrote its report'
    $r = if (Test-Path $out) { [IO.File]::ReadAllText($out) } else { '' }

    # --- SNAPSHOT -----------------------------------------------------------
    Assert ($r -match 'remote session: no \(console\)') 'snapshot: the console session reads as not remote'
    Assert ($r -match 'display adapter: \S') 'snapshot: the display adapters are named'
    $sec = ''
    $mSec = [regex]::Match($r, "(?s)### pid $($app.Pid)\r?\n(.*?)(?=\r?\n###|\r?\n## )")
    if ($mSec.Success) { $sec = $mSec.Groups[1].Value }
    Assert ($sec -ne '') "snapshot: the launched instance (pid $($app.Pid)) has a section"
    Assert ($sec -match 'CPU over \d+ s: \*\*[\d.]+ cores\*\*; threads \d+') 'snapshot: its CPU and thread count are measured'
    Assert ($sec -match '(?i)GL/D3D module: .*opengl32\.dll') 'snapshot: opengl32.dll is among its loaded modules'
    Assert ($sec -match '(?i)GL/D3D module: .*\\gl\\opengl32\.dll \(bundled Mesa\)') 'snapshot: the bundled Mesa (gl\opengl32.dll) is loaded, and labelled, on the forced software path'
    Assert ($r -match 'windows: 1, panes: 1 ') 'snapshot: 1 window / 1 pane counted over the instance pipe'

    # --- MEASURED -----------------------------------------------------------
    $rows = @{}
    foreach ($m in [regex]::Matches($r, '(?m)^\| (off|auto) \| ([^|]+)\| ([^|]+)\| ([^|]+)\| ([^|]+)\| ([^|]+)\| ([^|]+)\| ([^|]+)\| ([^|]+)\| ([^|]+)\| ([^|]+)\|')) {
        $rows[$m.Groups[1].Value] = [pscustomobject]@{
            Cores = $m.Groups[2].Value.Trim(); SpinFps = $m.Groups[4].Value.Trim(); EchoMed = $m.Groups[8].Value.Trim(); Samples = $m.Groups[10].Value.Trim()
        }
    }
    foreach ($mode in 'off', 'auto') {
        $row = $rows[$mode]
        Assert ($null -ne $row) "measured: a row for low-power=$mode"
        if ($row) {
            Write-Host "      $mode : cores $($row.Cores), spinner $($row.SpinFps) fps, echo median $($row.EchoMed) ms, $($row.Samples)"
            Assert ($row.Samples -eq '12/12') "measured ($mode): every echo sample answered ($($row.Samples))"
            Assert ($row.EchoMed -match '^[\d.]+$') "measured ($mode): an echo median is a number ($($row.EchoMed))"
        }
    }
    Assert ($r -match '\[off\] warning\(low_power\): low-power rendering pinned off') 'measured (off): the instance logs low-power pinned off'
    Assert ($r -match '\[auto\] info\(low_power\): low-power rendering on: renderer="[^"]*Basic Render Driver') 'measured (auto): the instance logs low-power on with the WARP renderer'
    if ($rows['off'] -and $rows['auto']) {
        $off = 0.0; $auto = 0.0
        [void][double]::TryParse($rows['off'].SpinFps, [ref]$off)
        [void][double]::TryParse($rows['auto'].SpinFps, [ref]$auto)
        Assert ($off -ge $OffThreshold) "measured (off): the unfocused spinner presents at full rate ($off fps >= $OffThreshold)"
        if (($off -lt $OffThreshold) -or ($auto -le 0)) {
            # T2783: a starved renderer is read beside what starved it, never alone.
            Write-Host "BOX STATE (spinner row red: off $off fps, auto $auto fps):"
            foreach ($l in $boxLines) { Write-Host "      $l" }
        }
        if ($NegativeControl) {
            Write-Host 'NEGATIVE CONTROL: asserting the spinner is NOT capped under auto - this run MUST fail'
            Assert ($auto -ge 8) "measured (auto): the spinner runs at full rate (negative control)"
        } else {
            Assert (($auto -gt 0) -and ($auto -le 6)) "measured (auto): the cap is visible through the probe ($auto fps <= 6)"
        }
    }

    # --- CLEAN --------------------------------------------------------------
    $probePids = @([regex]::Matches($r, 'instance pid (\d+)') | ForEach-Object { [int]$_.Groups[1].Value })
    Assert ($probePids.Count -eq 2) "clean: the report names both measured instances ($($probePids.Count))"
    $alive = @(Get-RepoAppPids | Where-Object { $probePids -contains $_ })
    Assert ($alive.Count -eq 0) "clean: the probe's instances are gone afterwards (alive: $($alive -join ','))"
    Assert (-not ($app.Process -and $app.Process.HasExited)) 'clean: the probe left this script''s own instance running (it stops only its own)'
    if ($script:fail -gt 0) { Write-Host ($console -split "`n" | Select-Object -Last 25 | Out-String) }
} catch {
    $script:fail++
    Write-Host "FAIL  the run terminated: $($_.Exception.Message)" -ForegroundColor Red
    Write-Host "      at $($_.InvocationInfo.ScriptLineNumber): $($_.InvocationInfo.Line.Trim())"
} finally {
    Remove-TestDesktop
    [void](Stop-RepoGhoztty -Exe $exe -AppOnly -SettleMs 500)
    Set-SoftwarePath $false
    Remove-Item $out -ErrorAction SilentlyContinue
}

$fgSeen = @(Stop-TestForegroundWatch)
$launched = @(@(Get-TestLaunchedPids) + $probePids | Select-Object -Unique)
Assert ($fgSeen.Count -gt 0) 'the foreground watcher actually sampled (negative control)'
$leaked = @($launched | Where-Object { $fgSeen -contains $_ })
Assert ($leaked.Count -eq 0) 'no instance (this script''s or the probe''s) ever became foreground on the interactive desktop'

Complete-TestBody
if ($script:fail -eq 0 -and -not $NegativeControl -and -not $PSBoundParameters.ContainsKey('OffThreshold')) {
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $repo 'scripts\guard-due.ps1') `
        update -Guard rdp-perf-probe -Repo $repo 2>&1 | ForEach-Object { "  $_" }
}

Write-Host ''
Write-TestVerdict -Pass $script:pass -Fail $script:fail -Skipped $script:skipped -Label 'RDP PERF PROBE ACCEPTANCE'
