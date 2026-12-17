# GpuBusy (T4412) - is another program holding the GPU's 3D engine?
#
# THE DEFECT THIS EXISTS FOR. On 2026-12-17 00:20-00:50 D104's night window
# read OPEN (user away, display lit) while the user's ComfyUI (python.exe) held
# the 3D engine at ~90%. Five ReleaseSafe resize films ran in it, a rebuild of
# a build that filmed 4-6 bad the night before among them, and every one scored
# 44-54 bad of ~50 frames: the terminal's own presents were starved, so the
# films measured the other program, not the build. Nothing asked.
#
# THE RULE: the 3D engine is busy when one process other than ours and the
# compositor averages more than the threshold (20%) over a short sample (two
# 1-second reads of '\GPU Engine(*engtype_3D)\Utilization Percentage', summed
# over that process's engines). The other program is only ever READ - never
# stopped, never touched; the film waits for another night.
#
# An unreadable counter is not busy (Probed = $false): the gate is evidence of
# contention, never a precondition the box has to prove.
#
# Test hook: GHOZTTY_TEST_GPU_LOAD stands in for the counter -
#   'none'                     nothing on the engine
#   'python.exe:91'            one process; 'a:30,b:5' several; an optional
#                              pid as 'python.exe@4242:91'
#
# Deliberately sets no StrictMode: dot-sourced into other scripts.

$script:GpuBusyThresholdPct = 20
# Ours and the compositor's: they are what a film measures, not contention.
$script:GpuBusyIgnoreNames = @('dwm', 'ghoztty', 'ghoztty-comp-spike', 'ghoztty-agent', 'idle')

<#
The pure decision. -Load is one object per process: { Name; Pid; Pct } with Pct
already averaged over the sample. Returns { Busy; Name; Pid; Pct; Reason } for
the heaviest process over the threshold, or Busy = $false.
#>
function Resolve-GpuBusy {
    param([object[]]$Load = @(), [double]$ThresholdPct = $script:GpuBusyThresholdPct, [string[]]$Ignore = $script:GpuBusyIgnoreNames)
    $ign = @($Ignore | ForEach-Object { ([string]$_).ToLowerInvariant() -replace '\.exe$', '' })
    $top = $null
    foreach ($l in @($Load)) {
        if (-not $l) { continue }
        $n = ([string]$l.Name).ToLowerInvariant() -replace '\.exe$', ''
        if ($n -and $ign -contains $n) { continue }
        if ([double]$l.Pct -le $ThresholdPct) { continue }
        if (-not $top -or [double]$l.Pct -gt [double]$top.Pct) { $top = $l }
    }
    if (-not $top) {
        return [pscustomobject]@{ Busy = $false; Name = $null; Pid = 0; Pct = 0; Reason = '' }
    }
    $name = [string]$top.Name
    if ($name -and $name -notmatch '\.exe$') { $name = "$name.exe" }
    if (-not $name) { $name = 'an unnamed process' }
    $pidTxt = if ([int]$top.Pid -gt 0) { " (pid $([int]$top.Pid))" } else { '' }
    $pct = [int][math]::Round([double]$top.Pct)
    return [pscustomobject]@{
        Busy   = $true
        Name   = $name
        Pid    = [int]$top.Pid
        Pct    = $pct
        Reason = ("gpu busy: {0}{1} holds the 3D engine at {2}% (over {3}%) - a film now would measure that program, not the build; it is never stopped, so this waits" -f $name, $pidTxt, $pct, [int]$ThresholdPct)
    }
}

<#
Per-process 3D-engine load, averaged over -Samples one-second reads. Returns
{ Probed; Load } - Probed is $false when the counter could not be read.
#>
function Get-GpuEngineLoad {
    param([int]$Samples = 2)
    $hook = [string]$env:GHOZTTY_TEST_GPU_LOAD
    if ($hook) {
        $load = New-Object System.Collections.Generic.List[object]
        if ($hook -ne 'none') {
            foreach ($part in ($hook -split ',')) {
                $m = [regex]::Match($part.Trim(), '^(?<n>[^:@]+)(?:@(?<p>\d+))?:(?<v>[\d.]+)$')
                if ($m.Success) {
                    $load.Add([pscustomobject]@{ Name = $m.Groups['n'].Value; Pid = $(if ($m.Groups['p'].Success) { [int]$m.Groups['p'].Value } else { 0 }); Pct = [double]$m.Groups['v'].Value })
                }
            }
        }
        return [pscustomobject]@{ Probed = $true; Load = $load.ToArray() }
    }
    try {
        $s = Get-Counter -Counter '\GPU Engine(*engtype_3D)\Utilization Percentage' -SampleInterval 1 -MaxSamples ([math]::Max(1, $Samples)) -ErrorAction Stop
    } catch {
        return [pscustomobject]@{ Probed = $false; Load = @() }
    }
    $sets = @($s)
    $byPid = @{}
    foreach ($set in $sets) {
        foreach ($c in $set.CounterSamples) {
            $m = [regex]::Match([string]$c.InstanceName, '^pid_(\d+)_')
            if (-not $m.Success) { continue }
            $p = [int]$m.Groups[1].Value
            if (-not $byPid.ContainsKey($p)) { $byPid[$p] = 0.0 }
            $byPid[$p] += [double]$c.CookedValue
        }
    }
    $n = [math]::Max(1, $sets.Count)
    $load = New-Object System.Collections.Generic.List[object]
    foreach ($p in $byPid.Keys) {
        $avg = $byPid[$p] / $n
        if ($avg -le 1) { continue }
        $name = $null
        try { $name = (Get-Process -Id $p -ErrorAction Stop).ProcessName } catch { }
        $load.Add([pscustomobject]@{ Name = $name; Pid = $p; Pct = $avg })
    }
    return [pscustomobject]@{ Probed = $true; Load = $load.ToArray() }
}

# Probe and decide. Adds Probed to Resolve-GpuBusy's object.
function Get-GpuBusy {
    param([int]$Samples = 2, [double]$ThresholdPct = $script:GpuBusyThresholdPct)
    $l = Get-GpuEngineLoad -Samples $Samples
    $v = Resolve-GpuBusy -Load $l.Load -ThresholdPct $ThresholdPct
    $v | Add-Member -NotePropertyName Probed -NotePropertyValue ([bool]$l.Probed) -Force
    return $v
}

<#
The film gate. Call it before a timing film starts (resize-sync-onscreen,
frame-lab -Live, divider-ghost -Live, chainfold -Live). Silent when the engine
is free; otherwise prints the suite's SKIP ALL shape and exits 0 - the run is
void, not red, and nothing about the other program is changed.
#>
function Assert-GpuIdle {
    $g = Get-GpuBusy
    if ($g.Busy) {
        Write-Host ("SKIP ALL: {0}. Timing films never run under another program's GPU load (T4412)." -f $g.Reason)
        exit 0
    }
}
