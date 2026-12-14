<#
.SYNOPSIS
  Acceptance test for scripts\perf-baseline.ps1's CPU reader and its idle-CPU
  compare (T3111).

.DESCRIPTION
  Two defects hid a "7x idle CPU regression" for three baselines:

  1. The reader summed offsets 0x20 + 0x28 of the SystemProcessInformation
     record as "user + kernel". 0x20 is CreateTime, a constant, so every
     cpu_pct was user time only. Section A proves the old offset really is
     CreateTime on this box (negative control: the bug was real), then runs
     the script's own -SelfTest, which checks the fixed reader against
     Get-Process. A4 (T3231) checks the -AppEnv reader that proves each
     A/B knob reached the launched app.
  2. -Compare judged idle CPU with the busy floor (+-0.5 points), so
     0.03% -> 0.21% passed as "within tolerance". Section B feeds it
     baseline-1 against baseline-3 and requires release idle CPU to come out
     OUT under the idle_cpu_pct family; baseline-2 against baseline-3 (the
     same 0.21 twice) is the control that must stay ok, and busy CPU must keep
     the wide family.
  Section C is synthetic JSON for the T3111 leaves (cpu_cycle_pct and the
  agent's idle_cpu_cycle_pct), so the new metrics are judged as idle CPU too.
  Section G (T3080) covers the busy repeats: the median and spread fold in
  scripts\lib\PerfRunSummary.ps1, a compare that widens busy CPU to the
  measured run spread (and a negative control without one), the single-run
  note, and the missing-metric count that once printed "191 of 11".
  Section J (T3302) covers both busy paths: the counter parser in
  scripts\lib\PerfCounters.ps1 (coalesce_waits_per_s, agent_feed), busy_agent
  scored against itself, a pre-T3302 -BusyPersistence document re-keyed to
  busy_agent (negative control: the same number as a persistence-off row is
  OUT), and a path only one document measured named as BUSY PATH.
  Section H (T3116) is the display gate: a forced-dark display refuses the
  run with exit 3 before anything launches.
  Section I (T3242) is the cross-session rule: absolute idle CPU from two
  sessions prints XSESS and is not scored (the same 11-15 bytes read 0.50%
  then and 0.69-0.74% on 11-18), same-session documents still are, and the
  idle reference arm's head/ref ratios are scored across sessions unless the
  two documents pinned different reference exes. Plus -ReferenceExe's
  refusals and -PrintExe naming it.

  Pure logic: no exe, no window, no agent. ASCII-only by design.

  powershell -NoProfile -File test\win32\perf-baseline-reader.ps1
#>
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$script:passes = 0
$script:failures = 0
function Assert($name, $cond, $detail = '') {
    if ($cond) { "  PASS $name"; $script:passes++ }
    else { "  FAIL $name$(if ($detail) { " -- $detail" })"; $script:failures++ }
}

. (Join-Path $PSScriptRoot 'lib\TestScore.ps1')
$repo = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$pb = Join-Path $repo 'scripts\perf-baseline.ps1'
$audit = Join-Path $repo 'docs\design\perf-audit'
$work = Join-Path $env:TEMP "perf-baseline-reader-$PID"
New-Item -ItemType Directory -Force $work | Out-Null

function Invoke-Pb([string[]]$PbArgs) {
    $out = & powershell -NoProfile -ExecutionPolicy Bypass -File $pb @PbArgs 2>&1 | ForEach-Object { "$_" }
    return [pscustomobject]@{ Exit = $LASTEXITCODE; Lines = @($out) }
}
function Get-Row($Lines, [string]$Metric) {
    return @($Lines | Where-Object { $_ -match ('^(ok|OUT)\s+' + [regex]::Escape($Metric) + '\s') }) | Select-Object -First 1
}
# T3242: a row printed but not scored (XSESS: cross-session absolute idle
# CPU; XREF: ratios against different reference exes).
function Get-XRow($Lines, [string]$Metric) {
    return @($Lines | Where-Object { $_ -match ('^(XSESS|XREF)\s+' + [regex]::Escape($Metric) + '\s') }) | Select-Object -First 1
}

try {
    # --- A. the reader ---------------------------------------------------
    ''
    '-- A. the CPU-time reader'
    if (-not ('T3111Spi' -as [type])) {
        Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class T3111Spi {
    [DllImport("ntdll.dll")] static extern int NtQuerySystemInformation(int cls, IntPtr buf, int len, out int ret);
    public static long ReadAt(int pid, int off) {
        int len = 8 << 20;
        for (int tries = 0; tries < 4; tries++, len *= 2) {
            IntPtr buf = Marshal.AllocHGlobal(len);
            try {
                int ret;
                int st = NtQuerySystemInformation(5, buf, len, out ret);
                if ((uint)st == 0xC0000004u) continue;
                if (st != 0) return -1;
                long p = buf.ToInt64();
                while (true) {
                    if (Marshal.ReadIntPtr(new IntPtr(p + 0x50)).ToInt64() == pid) return Marshal.ReadInt64(new IntPtr(p + off));
                    int next = Marshal.ReadInt32(new IntPtr(p));
                    if (next == 0) return -1;
                    p += next;
                }
            } finally { Marshal.FreeHGlobal(buf); }
        }
        return -1;
    }
}
'@
    }
    # Negative control: the offset the old reader took as kernel time is the
    # process's creation FILETIME. If this ever stops being true the record
    # layout changed and the reader must be re-derived, not kept green.
    $at20 = [T3111Spi]::ReadAt($PID, 0x20)
    $start = (Get-Process -Id $PID).StartTime.ToFileTime()
    Assert 'A1 offset 0x20 is CreateTime (the old reader counted it as kernel time)' ([math]::Abs($at20 - $start) -lt 10000000) "0x20=$at20 StartTime=$start"
    $st = Invoke-Pb @('-SelfTest')
    $st.Lines | ForEach-Object { "     $_" }
    Assert 'A2 perf-baseline -SelfTest exits 0' ($st.Exit -eq 0) "exit $($st.Exit)"
    Assert 'A3 its user, kernel, total and cycle lines all read ok' `
        (@($st.Lines | Where-Object { $_ -match '^SELFTEST (user|kernel|total|cycles) .* ok$' }).Count -eq 4) ''
    # T3231: the -AppEnv reader reads a child's own environment block - a
    # knob set before the spawn is seen, and a name never set reads absent
    # (the negative control: a reader that echoed the parent would pass the
    # first half and fail nothing).
    Assert 'A4 the -AppEnv reader sees an inherited knob and no phantom one' `
        (@($st.Lines | Where-Object { $_ -match '^SELFTEST appenv set=t3231-\d+ unset=<absent> ok$' }).Count -eq 1) ''

    # --- B. compare: baseline-1 vs baseline-3 -----------------------------
    ''
    '-- B. -Compare judges idle CPU on its own floor'
    # The baselines were measured on different days, so since T3242 their
    # absolute idle rows are XSESS (not scored) - but the verdict they WOULD
    # get is still printed, on the idle family's own floor, which is what
    # this section proves.
    $b13 = Invoke-Pb @('-Compare', "$audit\baseline-1.json,$audit\baseline-3.json")
    $row = Get-XRow $b13.Lines 'release.idle.cpu_pct'
    Assert 'B1 baseline-1 vs baseline-3: release idle CPU 0.03 -> 0.21 would be OUT on the idle floor' ($row -match '^XSESS\s.*idle_cpu_pct; not scored across sessions, would be OUT\)$') "row: $row"
    Assert 'B2 and the compare exits 1' ($b13.Exit -eq 1) "exit $($b13.Exit)"
    $b23 = Invoke-Pb @('-Compare', "$audit\baseline-2.json,$audit\baseline-3.json")
    $row = Get-XRow $b23.Lines 'release.idle.cpu_pct'
    Assert 'B3 control: baseline-2 vs baseline-3 (0.21 both) would be ok' ($row -match '^XSESS\s.*idle_cpu_pct; not scored across sessions, would be ok\)$') "row: $row"
    $row = Get-Row $b23.Lines 'release.busy.cpu_pct'
    Assert 'B4 busy CPU keeps the wide cpu_pct family' ($row -match '\(\+-\S+ cpu_pct\)$') "row: $row"

    # --- C. the T3111 leaves ----------------------------------------------
    ''
    '-- C. new idle leaves are judged as idle CPU'
    $mk = {
        param($cyc, $agentCyc, $busy)
        [ordered]@{ schema = 'ghoztty-perf-baseline/1'; builds = [ordered]@{ release = [ordered]@{
            idle = [ordered]@{ cpu_pct = 0.2; cpu_cycle_pct = $cyc }
            busy = [ordered]@{ cpu_pct = $busy }
            agent = [ordered]@{ idle_cpu_cycle_pct = $agentCyc } } } } | ConvertTo-Json -Depth 6
    }
    $fa = Join-Path $work 'a.json'; $fb = Join-Path $work 'b.json'
    (& $mk 0.10 0.02 20.0) | Set-Content -Path $fa -Encoding ascii
    (& $mk 0.30 0.20 25.0) | Set-Content -Path $fb -Encoding ascii
    $syn = Invoke-Pb @('-Compare', "$fa,$fb")
    $syn.Lines | Where-Object { $_ -match '^(ok|OUT)' } | ForEach-Object { "     $_" }
    Assert 'C1 idle cpu_cycle_pct 0.10 -> 0.30 is OUT' ((Get-Row $syn.Lines 'release.idle.cpu_cycle_pct') -match '^OUT\s.*idle_cpu_pct\)$') ''
    Assert 'C2 agent idle_cpu_cycle_pct 0.02 -> 0.20 is OUT' ((Get-Row $syn.Lines 'release.agent.idle_cpu_cycle_pct') -match '^OUT\s.*idle_cpu_pct\)$') ''
    Assert 'C3 busy 20 -> 25 is within the wide floor' ((Get-Row $syn.Lines 'release.busy.cpu_pct') -match '^ok\s') ''

    # --- D. the descendant walk refuses a recycled parent pid (T3235) ----
    # A process whose parent exited keeps the dead pid as ParentProcessId; once
    # Windows hands that pid to a process in the tree, the stranger looked like
    # its child (one agent sample: a 2.6 GB "session child").
    ''
    '-- D. descendant walk vs a recycled parent pid'
    . (Join-Path $PSScriptRoot 'lib\ProcessMemory.ps1')
    $t0 = Get-Date '2026-11-18T12:00:00'
    $row = { param($id, $pp, $born, $mb) [pscustomobject]@{ ProcessId = $id; ParentProcessId = $pp; CreationDate = $born; Name = "p$id"; PrivatePageCount = $mb * 1MB } }
    $rows = @(
        (& $row 100 1 $t0 10),
        (& $row 200 100 $t0.AddSeconds(1) 12),          # a real child
        (& $row 300 200 $t0.AddSeconds(2) 5),           # a real grandchild
        (& $row 400 200 $t0.AddHours(-1) 2600),         # older than 200: its parent was a dead process that once had pid 200
        (& $row 500 400 $t0.AddSeconds(3) 7),           # the stranger's own child
        (& $row 600 100 $null 1)                        # no creation time: kept, as before
    )
    # Control: the fixture really carries the trap a parent-pid walk falls into.
    Assert 'D0 control: two rows name 200 as parent' (@($rows | Where-Object { $_.ParentProcessId -eq 200 }).Count -eq 2) ''
    # Select-Descendants returns its array whole (`return ,`), so assign it
    # before enumerating: piped straight on, it is ONE item.
    $d1 = Select-Descendants $rows 100
    $got = @($d1 | ForEach-Object { [int]$_.ProcessId } | Sort-Object)
    Assert 'D1 descendants are 200, 300, 600 only' (($got -join ',') -eq '200,300,600') "got $($got -join ',')"
    $got2 = Select-Descendants $rows 400
    Assert 'D2 the stranger still owns its own child' ($got2.Count -eq 1 -and [int]$got2[0].ProcessId -eq 500) "got $($got2.Count)"
    $none = Select-Descendants $rows 999
    Assert 'D3 a pid with no children has none' ($none.Count -eq 0) "got $($none.Count)"

    # E (T3880): -Exe is honoured. `$exe` and `$Exe` are one variable in
    # PowerShell, and the script assigned the default build path before it
    # read the parameter, so every -Exe A/B measured zig-out-release twice.
    # -PrintExe resolves and exits before anything launches.
    $pb = Join-Path $repo 'scripts\perf-baseline.ps1'
    $want = Join-Path $work 'zig-out-t3880\bin\ghoztty.exe'
    $o1 = (& powershell -NoProfile -ExecutionPolicy Bypass -File $pb -Build Release -Exe $want -PrintExe 2>&1 | ForEach-Object { "$_" } | Out-String)
    Assert 'E1 -Exe names the exe the run measures' ($o1 -match [regex]::Escape("PERF BASELINE EXE: $want")) $o1.Trim()
    $o2 = (& powershell -NoProfile -ExecutionPolicy Bypass -File $pb -Build Release -PrintExe 2>&1 | ForEach-Object { "$_" } | Out-String)
    $def = Join-Path $repo 'zig-out-release\bin\ghoztty.exe'
    Assert 'E2 no -Exe keeps the build tree default' ($o2 -match [regex]::Escape("PERF BASELINE EXE: $def")) $o2.Trim()
    $o3 = (& powershell -NoProfile -ExecutionPolicy Bypass -File $pb -Build Debug -Exe 'C:\Users\x\ghoztty.exe' -PrintExe 2>&1 | ForEach-Object { "$_" } | Out-String)
    Assert 'E3 an -Exe outside a zig-out tree is still refused' ($o3 -match 'must be a zig-out') $o3.Trim()

    # --- F. viewer growth across the T3169 control-tab change (T3881) -----
    # baseline-5's viewer.open.growth carries the control tab's driver arena
    # (~40 MB) that baseline-4's never had; scored straight it read as a
    # 6 -> 50 MB regression. A pre-control document is scored against the
    # later one's growth_vs_warm, and only then.
    ''
    '-- F. viewer open growth vs the T3169 control tab'
    $b45 = Invoke-Pb @('-Compare', "$audit\baseline-4.json,$audit\baseline-5.json")
    $row = Get-Row $b45.Lines 'release.viewer.open.growth.private_mb'
    Assert 'F1 baseline-4 vs baseline-5: release viewer growth 6.0 vs growth_vs_warm 10.4 is ok' ($row -match '^ok\s.*\s10\.40\s.*vs b\.growth_vs_warm\)$') "row: $row"
    Assert 'F2 and the compare says the definition changed' (@($b45.Lines | Where-Object { $_ -like 'DEFINITION CHANGED release.viewer.open.growth*' }).Count -eq 1) ''
    $mkv = {
        param([bool]$control, $growth, $warm)
        $v = [ordered]@{ open = [ordered]@{ growth = [ordered]@{ private_mb = $growth } } }
        if ($null -ne $warm) { $v.open.growth_vs_warm = [ordered]@{ private_mb = $warm } }
        if ($control) { $v.control = [ordered]@{ leak = [ordered]@{ private_mb = 40.0 } } }
        [ordered]@{ schema = 'ghoztty-perf-baseline/1'; builds = [ordered]@{ release = [ordered]@{ viewer = $v } } } | ConvertTo-Json -Depth 8
    }
    $va = Join-Path $work 'va.json'; $vb = Join-Path $work 'vb.json'
    # Negative control: a real regression past the control tab still goes OUT.
    (& $mkv $false 6.0 $null) | Set-Content -Path $va -Encoding ascii
    (& $mkv $true 70.0 30.0) | Set-Content -Path $vb -Encoding ascii
    $neg = Invoke-Pb @('-Compare', "$va,$vb")
    Assert 'F3 negative control: growth_vs_warm 6 -> 30 MB is OUT' ((Get-Row $neg.Lines 'release.viewer.open.growth.private_mb') -match '^OUT\s.*vs b\.growth_vs_warm\)$') ''
    # Both documents carry the control tab: growth is scored against growth.
    (& $mkv $true 50.0 10.0) | Set-Content -Path $va -Encoding ascii
    (& $mkv $true 52.0 11.0) | Set-Content -Path $vb -Encoding ascii
    $same = Invoke-Pb @('-Compare', "$va,$vb")
    $row = Get-Row $same.Lines 'release.viewer.open.growth.private_mb'
    Assert 'F4 both post-T3169: growth is scored against growth, untagged' ($row -match '^ok\s.*\s52\.00\s.*mb\)$') "row: $row"
    Assert 'F5 and no definition note' (@($same.Lines | Where-Object { $_ -like 'DEFINITION CHANGED*' }).Count -eq 0) ''
    # T3174: a fourth viewer (the heavy live page) changes every viewer row's
    # workload; a 3-viewer document against a 4-viewer one says so, and two
    # documents with the same count do not.
    $mkn = {
        param($n)
        $v = [ordered]@{ open = [ordered]@{ viewers = $n; growth = [ordered]@{ private_mb = 50.0 }; growth_vs_warm = [ordered]@{ private_mb = 10.0 } }; control = [ordered]@{ leak = [ordered]@{ private_mb = 40.0 } } }
        [ordered]@{ schema = 'ghoztty-perf-baseline/1'; builds = [ordered]@{ release = [ordered]@{ viewer = $v } } } | ConvertTo-Json -Depth 8
    }
    (& $mkn 3) | Set-Content -Path $va -Encoding ascii
    (& $mkn 4) | Set-Content -Path $vb -Encoding ascii
    $n34 = Invoke-Pb @('-Compare', "$va,$vb")
    Assert 'F6 3 viewers vs 4: the compare says the viewer workload changed' (@($n34.Lines | Where-Object { $_ -like 'DEFINITION CHANGED release.viewer: a opened 3 viewers and b 4*' }).Count -eq 1) "lines: $(@($n34.Lines | Where-Object { $_ -like 'DEFINITION*' }) -join ' | ')"
    (& $mkn 4) | Set-Content -Path $va -Encoding ascii
    $n44 = Invoke-Pb @('-Compare', "$va,$vb")
    Assert 'F7 control: 4 viewers vs 4 carries no definition note' (@($n44.Lines | Where-Object { $_ -like 'DEFINITION CHANGED*' }).Count -eq 0) ''

    # --- G. busy repeats: median, spread, and a compare that uses them (T3080)
    # One release build read 27.9 s then 13.7 s of busy CPU (T2971), and
    # 8.89 / 10.20 / 13.36 s in one morning (T3880): a single draw cannot
    # carry a +-30% tolerance. The busy span now runs N times and records the
    # median with the spread beside it, and -Compare judges against that.
    ''
    '-- G. busy repeats (T3080)'
    . (Join-Path $repo 'scripts\lib\PerfRunSummary.ps1')
    $runs = @(
        [pscustomobject]@{ run = 1; cpu_s = 8.89;  wall_s = 25.4 },
        [pscustomobject]@{ run = 2; cpu_s = 13.36; wall_s = 27.0 },
        [pscustomobject]@{ run = 3; cpu_s = 10.20; wall_s = 25.2 })
    $s = Get-PerfRunSummary $runs @('cpu_s', 'wall_s') 'cpu_s'
    Assert 'G1 median cpu_s of the T3880 base runs is 10.20' ($s.Medians.cpu_s -eq 10.2) "got $($s.Medians.cpu_s)"
    Assert 'G2 the representative run is the median one (run 3)' ($runs[$s.MedianRun].run -eq 3) "got run $($runs[$s.MedianRun].run)"
    Assert 'G3 spread is (13.36 - 8.89) / 10.20 = 43.8%' ($s.Spread.cpu_s_spread_pct -eq 43.8 -and $s.Spread.cpu_s_min -eq 8.89 -and $s.Spread.cpu_s_max -eq 13.36) "got $($s.Spread.cpu_s_spread_pct) [$($s.Spread.cpu_s_min)..$($s.Spread.cpu_s_max)]"
    Assert 'G4 an even count takes the mean of the middle two' ((Get-PerfMedian @(1.0, 2.0, 4.0, 9.0)) -eq 3.0) ''
    Assert 'G5 one run has no spread' ($null -eq (Get-PerfSpreadPct @(5.0))) ''

    $mkb = {
        param($cpu, $reps, $spread, [bool]$idle)
        $busy = [ordered]@{ cpu_s = $cpu }
        if ($null -ne $reps) { $busy.repeats = $reps }
        if ($null -ne $spread) { $busy.spread = [ordered]@{ runs = $reps; cpu_s_min = 1.0; cpu_s_spread_pct = $spread } }
        $r = [ordered]@{ busy = $busy }
        if ($idle) { $r.idle = [ordered]@{ cpu_pct = 0.2; threads = 30 } }
        [ordered]@{ schema = 'ghoztty-perf-baseline/1'; builds = [ordered]@{ release = $r } } | ConvertTo-Json -Depth 6
    }
    $ga = Join-Path $work 'ga.json'; $gb = Join-Path $work 'gb.json'
    # 10.0 -> 13.5 s is +35%: outside the seconds family's 30%, inside a
    # measured 44% run spread.
    (& $mkb 10.0 3 44.0 $false) | Set-Content -Path $ga -Encoding ascii
    (& $mkb 13.5 3 40.0 $false) | Set-Content -Path $gb -Encoding ascii
    $g = Invoke-Pb @('-Compare', "$ga,$gb")
    $row = Get-Row $g.Lines 'release.busy.cpu_s'
    Assert 'G6 a +35% median inside a 44% run spread is ok, tagged with the spread' ($row -match '^ok\s.*run spread 44%\)$') "row: $row"
    Assert 'G7 the spread leaves are not scored as metrics' (@($g.Lines | Where-Object { $_ -match '\.spread\.' -and $_ -match '^(ok|OUT|MISSING)' }).Count -eq 0) ''
    Assert 'G8 a median-of-3 pair prints no single-run note' (@($g.Lines | Where-Object { $_ -like 'SINGLE-RUN BUSY*' }).Count -eq 0) ''
    # Negative control: the same +35% with no measured spread is OUT.
    (& $mkb 10.0 3 $null $false) | Set-Content -Path $ga -Encoding ascii
    (& $mkb 13.5 3 $null $false) | Set-Content -Path $gb -Encoding ascii
    $g = Invoke-Pb @('-Compare', "$ga,$gb")
    Assert 'G9 negative control: +35% with no spread is OUT on the seconds family' ((Get-Row $g.Lines 'release.busy.cpu_s') -match '^OUT\s.*seconds\)$') ''
    # A pre-T3080 document (no repeats) is named as a single draw.
    (& $mkb 10.0 $null $null $false) | Set-Content -Path $ga -Encoding ascii
    $g = Invoke-Pb @('-Compare', "$ga,$gb")
    Assert 'G10 a single-run busy document is named' (@($g.Lines | Where-Object { $_ -like 'SINGLE-RUN BUSY a: release.busy is 1 run(s)*' }).Count -eq 1) (($g.Lines | Where-Object { $_ -like 'SINGLE-RUN*' }) -join ' | ')
    # The "191 of 11 metrics" count: a's metrics b never measured are counted
    # as missing, not added to the OUT count over a total that excludes them.
    (& $mkb 10.0 3 $null $true) | Set-Content -Path $ga -Encoding ascii
    (& $mkb 10.5 3 $null $false) | Set-Content -Path $gb -Encoding ascii
    $g = Invoke-Pb @('-Compare', "$ga,$gb")
    $last = @($g.Lines | Where-Object { $_ -like 'COMPARE *' }) | Select-Object -Last 1
    Assert 'G11 a busy-only b against a fuller a reports the missing count apart' ($last -eq "COMPARE OUT OF TOLERANCE: 2 of a's metrics missing from b; all 1 compared metrics within tolerance") "got: $last"
    Assert 'G12 and still exits 1' ($g.Exit -eq 1) "exit $($g.Exit)"
    $b15 = Invoke-Pb @('-Compare', "$audit\baseline-1.json,$audit\baseline-5.json")
    $last = @($b15.Lines | Where-Object { $_ -like 'COMPARE *' }) | Select-Object -Last 1
    $m = [regex]::Match("$last", '(\d+) of (\d+) metrics out')
    Assert 'G13 on real baselines the OUT count never exceeds the total' (-not $m.Success -or [int]$m.Groups[1].Value -le [int]$m.Groups[2].Value) "got: $last"

    # --- J. both busy paths (T3302, PA-C22) ----------------------------
    # The busy phase used to measure the persistence-off (Exec) path only,
    # while the default pane takes output through the session agent. It now
    # writes busy/resize AND busy_agent/resize_agent; -Compare must score
    # each path against itself, and an old -BusyPersistence document (agent
    # run under busy) must not be scored against a persistence-off row.
    ''
    '-- J. both busy paths (T3302)'
    . (Join-Path $repo 'scripts\lib\PerfCounters.ps1')
    $pc = Get-PerfCounters (@(
            'info(io_exec): perf pty reads_per_s=600 batches_per_s=640 kb_per_s=2800 coalesce_waits_per_s=300',
            'info(io_exec): perf pty reads_per_s=700 batches_per_s=660 kb_per_s=3000 coalesce_waits_per_s=500',
            'info(remote): perf agent_feed kb_per_s=2900 slices_per_s=2900 feeds_per_s=6 parse_ms_per_s=500 lock_ms_per_s=620 work_ms_per_s=700 yield_ms_per_s=3'
        ) -join "`n")
    Assert 'J1 coalesce_waits_per_s is parsed (mean of 300 and 500)' ($pc.coalesce_waits_per_s -eq 400) "got $($pc.coalesce_waits_per_s)"
    Assert 'J2 agent_feed slices and lock ms are parsed' ($pc.agent_feed.slices_per_s -eq 2900 -and $pc.agent_feed.lock_ms_per_s -eq 620) "got $($pc.agent_feed.slices_per_s)/$($pc.agent_feed.lock_ms_per_s)"
    $pcOld = Get-PerfCounters 'info(io_exec): perf pty reads_per_s=600 batches_per_s=640 kb_per_s=2800'
    Assert 'J3 a pre-T3060 pty line still parses, coalesce_waits null' ($pcOld.reads_per_s -eq 600 -and $null -eq $pcOld.coalesce_waits_per_s) "reads $($pcOld.reads_per_s) waits '$($pcOld.coalesce_waits_per_s)'"
    $pbText = Get-Content -Raw $pb
    Assert 'J4 -BusyPath defaults to both' ($pbText -match "\[ValidateSet\('both', 'exec', 'agent'\)\]\[string\]\`$BusyPath = 'both'") ''

    # Synthetic documents: busy = persistence off, busy_agent = on.
    $mkj = {
        param($busy, $busyAgent, [bool]$legacy)
        $r = [ordered]@{}
        if ($null -ne $busy) { $r.busy = [ordered]@{ cpu_s = $busy; repeats = 3; persistence = $legacy; perf = [ordered]@{ batches_per_s = 600 } } }
        if ($null -ne $busyAgent) { $r.busy_agent = [ordered]@{ cpu_s = $busyAgent; repeats = 3; persistence = $true; perf = [ordered]@{ agent_feed = [ordered]@{ slices_per_s = 2900; lock_ms_per_s = 620 } } } }
        [ordered]@{ schema = 'ghoztty-perf-baseline/1'; builds = [ordered]@{ release = $r } } | ConvertTo-Json -Depth 8
    }
    $ja = Join-Path $work 'ja.json'; $jb = Join-Path $work 'jb.json'
    # Each path scored against itself: exec 4.0 -> 4.1, agent 12.0 -> 12.5.
    (& $mkj 4.0 12.0 $false) | Set-Content -Path $ja -Encoding ascii
    (& $mkj 4.1 12.5 $false) | Set-Content -Path $jb -Encoding ascii
    $j = Invoke-Pb @('-Compare', "$ja,$jb")
    Assert 'J5 busy_agent.cpu_s is scored as seconds' ((Get-Row $j.Lines 'release.busy_agent.cpu_s') -match '^ok\s.*seconds\)$') "row: $(Get-Row $j.Lines 'release.busy_agent.cpu_s')"
    Assert 'J6 busy_agent.perf.agent_feed.lock_ms_per_s is scored as a perf rate' ((Get-Row $j.Lines 'release.busy_agent.perf.agent_feed.lock_ms_per_s') -match 'perf_rate\)$') ''
    Assert 'J7 both paths present: within tolerance, exit 0' ($j.Exit -eq 0) "exit $($j.Exit)"
    # A legacy -BusyPersistence document (agent run under busy, persistence
    # true, 12.0) against a new both-path document: its busy is the agent
    # path and must be scored against busy_agent (12.5), not busy (4.1).
    (& $mkj 12.0 $null $true) | Set-Content -Path $ja -Encoding ascii
    $j = Invoke-Pb @('-Compare', "$ja,$jb")
    Assert 'J8 a legacy persistence-on busy is scored as busy_agent' ((Get-Row $j.Lines 'release.busy_agent.cpu_s') -match '^ok\s+release\.busy_agent\.cpu_s\s+12\.00\s+12\.50') "row: $(Get-Row $j.Lines 'release.busy_agent.cpu_s')"
    Assert 'J9 and not against the persistence-off busy row' (-not (Get-Row $j.Lines 'release.busy.cpu_s')) "row: $(Get-Row $j.Lines 'release.busy.cpu_s')"
    Assert 'J10 the re-keying is named' (@($j.Lines | Where-Object { $_ -like 'DEFINITION CHANGED a release.busy: measured with the pre-T3302 -BusyPersistence*' }).Count -eq 1) (($j.Lines | Where-Object { $_ -like 'DEFINITION*' }) -join ' | ')
    Assert 'J11 b''s persistence-off busy, which a never measured, is named' (@($j.Lines | Where-Object { $_ -like 'BUSY PATH release.busy: only b measured it*' }).Count -eq 1) (($j.Lines | Where-Object { $_ -like 'BUSY PATH*' }) -join ' | ')
    # Negative control: the same 12.0 marked persistence-off is the Exec row,
    # and 12.0 -> 4.1 is OUT - the re-keying is what kept J8 ok.
    (& $mkj 12.0 $null $false) | Set-Content -Path $ja -Encoding ascii
    $j = Invoke-Pb @('-Compare', "$ja,$jb")
    Assert 'J12 negative control: a persistence-off 12.0 against 4.1 is OUT' ((Get-Row $j.Lines 'release.busy.cpu_s') -match '^OUT\s') "row: $(Get-Row $j.Lines 'release.busy.cpu_s')"
    Assert 'J13 negative control: no re-keying is claimed' (@($j.Lines | Where-Object { $_ -like 'DEFINITION CHANGED*busy*' }).Count -eq 0) ''
    # A new both-path a against an exec-only b: busy_agent rows are MISSING.
    (& $mkj 4.0 12.0 $false) | Set-Content -Path $ja -Encoding ascii
    (& $mkj 4.1 $null $false) | Set-Content -Path $jb -Encoding ascii
    $j = Invoke-Pb @('-Compare', "$ja,$jb")
    Assert 'J14 an agent path b never measured is MISSING and named' ((@($j.Lines | Where-Object { $_ -match '^MISSING\s+release\.busy_agent\.cpu_s' }).Count -eq 1) -and (@($j.Lines | Where-Object { $_ -like 'BUSY PATH release.busy_agent: only a measured it*' }).Count -eq 1) -and $j.Exit -eq 1) "exit $($j.Exit)"
    # The run-spread widening (T3080) reaches busy_agent too.
    $sa = [ordered]@{ schema = 'ghoztty-perf-baseline/1'; builds = [ordered]@{ release = [ordered]@{ busy_agent = [ordered]@{ cpu_s = 10.0; repeats = 3; spread = [ordered]@{ cpu_s_spread_pct = 44.0 } } } } }
    $sa | ConvertTo-Json -Depth 8 | Set-Content -Path $ja -Encoding ascii
    $sa.builds.release.busy_agent.cpu_s = 13.5
    $sa | ConvertTo-Json -Depth 8 | Set-Content -Path $jb -Encoding ascii
    $j = Invoke-Pb @('-Compare', "$ja,$jb")
    Assert 'J15 busy_agent carries its run spread as the tolerance' ((Get-Row $j.Lines 'release.busy_agent.cpu_s') -match '^ok\s.*run spread 44%\)$') "row: $(Get-Row $j.Lines 'release.busy_agent.cpu_s')"
    $sa.builds.release.busy_agent.repeats = 1
    $sa | ConvertTo-Json -Depth 8 | Set-Content -Path $jb -Encoding ascii
    $j = Invoke-Pb @('-Compare', "$ja,$jb")
    Assert 'J16 a single-run busy_agent is named' (@($j.Lines | Where-Object { $_ -like 'SINGLE-RUN BUSY b: release.busy_agent is 1 run(s)*' }).Count -eq 1) (($j.Lines | Where-Object { $_ -like 'SINGLE-RUN*' }) -join ' | ')

    # --- H. the display gate (T3116) ------------------------------------
    # With the monitor asleep the GL driver spin-waits on occluded presents:
    # 54.6% resize CPU lit vs 343% dark, same binary. A dark display must
    # refuse the run before anything launches (exit 3), for one build and for
    # Both; -PrintExe stays open so section E works on a dark box.
    ''
    '-- H. the display gate'
    $saved = $env:GHOZTTY_TEST_FORCE_DISPLAY_STATE
    try {
        foreach ($state in @('off', 'dimmed')) {
            $env:GHOZTTY_TEST_FORCE_DISPLAY_STATE = $state
            $sw = [Diagnostics.Stopwatch]::StartNew()
            $h = Invoke-Pb @('-Build', 'Release', '-Phase', 'idle', '-Out', (Join-Path $work "h-$state.json"))
            $sw.Stop()
            Assert "H1 a $state display refuses a one-build run with exit 3" ($h.Exit -eq 3) "exit $($h.Exit): $(($h.Lines | Select-Object -Last 2) -join ' | ')"
            Assert "H2 and says why, naming the state" (@($h.Lines | Where-Object { $_ -like "PERF BASELINE REFUSED: the display is $state*" }).Count -eq 1) ''
            Assert "H3 and launched nothing (no result file, under 30 s)" (-not (Test-Path (Join-Path $work "h-$state.json")) -and $sw.Elapsed.TotalSeconds -lt 30) "$([int]$sw.Elapsed.TotalSeconds)s"
        }
        $env:GHOZTTY_TEST_FORCE_DISPLAY_STATE = 'off'
        $hb = Invoke-Pb @('-Build', 'Both', '-Phase', 'idle', '-Out', (Join-Path $work 'h-both.json'))
        Assert 'H4 -Build Both is refused at the parent too' ($hb.Exit -eq 3 -and -not (Test-Path (Join-Path $work 'h-both.json'))) "exit $($hb.Exit)"
        $hp = Invoke-Pb @('-Build', 'Release', '-PrintExe')
        Assert 'H5 -PrintExe still answers on a dark display' ($hp.Exit -eq 0 -and @($hp.Lines | Where-Object { $_ -like 'PERF BASELINE EXE: *' }).Count -eq 1) "exit $($hp.Exit)"
        # Control: a lit display passes the gate (-PrintExe is the only way
        # past it that launches nothing, so prove the gate's 'on' arm by
        # source: the refusal set is exactly off + dimmed).
        $src = Get-Content -Raw $pb
        Assert 'H6 control: only off and dimmed are dark' ($src -match "\`$script:DisplayDark = @\('off', 'dimmed'\)") ''
        Assert 'H7 a run that went dark mid-way is flagged in its result' ($src -match '\$result\.display\.error = ') ''
    } finally {
        if ($null -eq $saved) { Remove-Item env:GHOZTTY_TEST_FORCE_DISPLAY_STATE -ErrorAction SilentlyContinue } else { $env:GHOZTTY_TEST_FORCE_DISPLAY_STATE = $saved }
    }

    # --- I. cross-session idle and the reference arm (T3242) ------------
    ''
    '-- I. cross-session idle CPU and the reference arm'
    $mki = {
        param($gen, $boot, $cyc, $ratio, $sha, $wr = 1.0, $hs = $null, $rs = $null)
        $idle = [ordered]@{ cpu_pct = 0.6; cpu_cycle_pct = $cyc; wakeups_per_s = 40.0 }
        if ($null -ne $ratio) {
            $idle.vs_reference = [ordered]@{ reference_sha256 = $sha; head_cycle_pct = $cyc; ref_cycle_pct = 0.5; head_wakeups_per_s = 40.0; ref_wakeups_per_s = 40.0; cycle_ratio = $ratio; wakeups_ratio = $wr }
            if ($null -ne $hs) { $idle.vs_reference.spread = [ordered]@{ head_cycle_spread_pct = $hs; ref_cycle_spread_pct = $rs } }
        }
        $d = [ordered]@{ schema = 'ghoztty-perf-baseline/1'; generated = $gen }
        if ($boot) { $d.boot_time = $boot }
        $d.builds = [ordered]@{ release = [ordered]@{ idle = $idle; busy = [ordered]@{ cpu_pct = 20.0 } } }
        $d | ConvertTo-Json -Depth 8
    }
    $ia = Join-Path $work 'ia.json'; $ib = Join-Path $work 'ib.json'
    $d0 = '2026-11-15T22:00:00-08:00'
    # Same session (30 min apart, same boot): absolute idle is scored as before.
    (& $mki $d0 'B1' 0.50 $null $null) | Set-Content -Path $ia -Encoding ascii
    (& $mki '2026-11-15T22:30:00-08:00' 'B1' 0.80 $null $null) | Set-Content -Path $ib -Encoding ascii
    $i = Invoke-Pb @('-Compare', "$ia,$ib")
    Assert 'I1 control: same session, idle cycle 0.50 -> 0.80 is scored OUT' ((Get-Row $i.Lines 'release.idle.cpu_cycle_pct') -match '^OUT\s.*idle_cpu_pct\)$') ''
    Assert 'I2 and exits 1 with no CROSS-SESSION line' ($i.Exit -eq 1 -and @($i.Lines | Where-Object { $_ -like 'CROSS-SESSION*' }).Count -eq 0) "exit $($i.Exit)"
    # Three days apart, no reference arm: the same rise is XSESS, not OUT.
    (& $mki '2026-11-18T22:00:00-08:00' 'B1' 0.80 $null $null) | Set-Content -Path $ib -Encoding ascii
    $i = Invoke-Pb @('-Compare', "$ia,$ib")
    $i.Lines | Where-Object { $_ -match '^(ok|OUT|XSESS|XREF|CROSS|REFERENCE|COMPARE)' } | ForEach-Object { "     $_" }
    Assert 'I3 three days apart: idle cycle 0.50 -> 0.80 is XSESS (would be OUT), not scored' ((Get-XRow $i.Lines 'release.idle.cpu_cycle_pct') -match 'would be OUT\)$' -and -not (Get-Row $i.Lines 'release.idle.cpu_cycle_pct')) ''
    Assert 'I4 busy CPU on the same pair is still scored' ((Get-Row $i.Lines 'release.busy.cpu_pct') -match '^ok\s') ''
    Assert 'I5 the CROSS-SESSION line counts the rows and asks for -ReferenceExe' (@($i.Lines | Where-Object { $_ -match '^CROSS-SESSION .*\(generated 72\.0 h apart\): 2 absolute idle CPU row\(s\) not scored.*-ReferenceExe' }).Count -eq 1) ''
    Assert 'I6 nothing else out: the compare exits 0' ($i.Exit -eq 0) "exit $($i.Exit)"
    # Within the hours but a different boot: still another session.
    (& $mki '2026-11-15T22:30:00-08:00' 'B2' 0.80 $null $null) | Set-Content -Path $ib -Encoding ascii
    $i = Invoke-Pb @('-Compare', "$ia,$ib")
    Assert 'I7 30 min apart on a different boot is XSESS too' ((Get-XRow $i.Lines 'release.idle.cpu_cycle_pct') -and @($i.Lines | Where-Object { $_ -like 'CROSS-SESSION*(different boots)*' }).Count -eq 1) ''
    # Both carry the reference arm (same pinned exe): the ratios are scored.
    (& $mki $d0 'B1' 0.50 1.02 'aaaa') | Set-Content -Path $ia -Encoding ascii
    (& $mki '2026-11-18T22:00:00-08:00' 'B2' 0.74 1.05 'aaaa') | Set-Content -Path $ib -Encoding ascii
    $i = Invoke-Pb @('-Compare', "$ia,$ib")
    $i.Lines | Where-Object { $_ -match '^(ok|OUT|XSESS|XREF|CROSS|REFERENCE|COMPARE)' } | ForEach-Object { "     $_" }
    Assert 'I8 the T3234 shape: drift 0.50 -> 0.74 but ratio 1.02 -> 1.05 is ok on ref_ratio' ((Get-Row $i.Lines 'release.idle.vs_reference.cycle_ratio') -match '^ok\s.*ref_ratio\)$' -and $i.Exit -eq 0) "exit $($i.Exit)"
    Assert 'I9 the reference medians are not rows of their own' (-not @($i.Lines | Where-Object { $_ -match 'vs_reference\.(head|ref)_' }).Count) ''
    Assert 'I10 the CROSS-SESSION line says the ratios are scored instead' (@($i.Lines | Where-Object { $_ -match '^CROSS-SESSION .*reference-arm ratio row\(s\) above are scored instead' }).Count -eq 1) ''
    # Negative control: a real regression shows in the ratio across sessions.
    (& $mki '2026-11-18T22:00:00-08:00' 'B2' 0.74 1.40 'aaaa') | Set-Content -Path $ib -Encoding ascii
    $i = Invoke-Pb @('-Compare', "$ia,$ib")
    Assert 'I11 negative control: ratio 1.02 -> 1.40 is OUT across sessions' ((Get-Row $i.Lines 'release.idle.vs_reference.cycle_ratio') -match '^OUT\s' -and $i.Exit -eq 1) "exit $($i.Exit)"
    # Different reference exes: ratios on different scales are not scored.
    (& $mki '2026-11-18T22:00:00-08:00' 'B2' 0.74 1.40 'bbbb') | Set-Content -Path $ib -Encoding ascii
    $i = Invoke-Pb @('-Compare', "$ia,$ib")
    Assert 'I12 a different reference exe makes the ratio XREF and says so' ((Get-XRow $i.Lines 'release.idle.vs_reference.cycle_ratio') -match '^XREF\s' -and @($i.Lines | Where-Object { $_ -like 'REFERENCE DIFFERS release.idle.vs_reference*aaaa vs bbbb*' }).Count -eq 1) ''
    # The arms' own spread widens the ratio tolerance (the T3080 rule): the
    # live 2026-12-13 pair read 1.06 then 1.52 for the SAME two binaries, with
    # one ref round at 0.09% beside 0.69%.
    (& $mki $d0 'B1' 0.50 1.06 'aaaa' 1.0 26.0 10.0) | Set-Content -Path $ia -Encoding ascii
    (& $mki '2026-11-18T22:00:00-08:00' 'B2' 0.59 1.52 'aaaa' 1.0 33.0 154.0) | Set-Content -Path $ib -Encoding ascii
    $i = Invoke-Pb @('-Compare', "$ia,$ib")
    $row = Get-Row $i.Lines 'release.idle.vs_reference.cycle_ratio'
    Assert 'I20 measured arm spread (33+154%) widens the ratio tolerance: 1.06 -> 1.52 is ok, tagged' ($row -match '^ok\s.*ref_ratio arm spread 187%\)$') "row: $row"
    Assert 'I21 and the noisy arm is named' (@($i.Lines | Where-Object { $_ -like 'NOISY ARM b: release.idle.vs_reference.spread.ref_cycle_spread_pct = 154%*' }).Count -eq 1) ''
    Assert 'I22 a quiet arm is not named' (@($i.Lines | Where-Object { $_ -like 'NOISY ARM a:*' }).Count -eq 0) ''
    # Negative control: tight arms keep the 0.15 floor, so the same move is OUT.
    (& $mki $d0 'B1' 0.50 1.06 'aaaa' 1.0 5.0 5.0) | Set-Content -Path $ia -Encoding ascii
    (& $mki '2026-11-18T22:00:00-08:00' 'B2' 0.59 1.52 'aaaa' 1.0 6.0 4.0) | Set-Content -Path $ib -Encoding ascii
    $i = Invoke-Pb @('-Compare', "$ia,$ib")
    Assert 'I23 negative control: quiet arms (<=10%) leave 1.06 -> 1.52 OUT on the floor' ((Get-Row $i.Lines 'release.idle.vs_reference.cycle_ratio') -match '^OUT\s.*\(\+-0\.15 ref_ratio\)$') "row: $(Get-Row $i.Lines 'release.idle.vs_reference.cycle_ratio')"
    # Real documents: the same 11-15 binary on 11-15 and on 11-18 is two
    # sessions; T3234's own interleaved pair is one.
    $r = Invoke-Pb @('-Compare', "$audit\t3111\base-1.json,$audit\t3234\old-base-1.json")
    Assert 'I13 real: the same bytes on 11-15 vs 11-18 are XSESS' (@($r.Lines | Where-Object { $_ -match '^XSESS\s+release\.idle\.cpu_cycle_pct\s' }).Count -eq 1) ''
    $r = Invoke-Pb @('-Compare', "$audit\t3234\old-base-1.json,$audit\t3234\old-head-1.json")
    Assert 'I14 real control: T3234''s interleaved pair (1 min apart) is scored' ((Get-Row $r.Lines 'release.idle.cpu_cycle_pct') -and -not @($r.Lines | Where-Object { $_ -like 'XSESS*' -or $_ -like 'CROSS-SESSION*' }).Count) ''
    # -ReferenceExe's refusals, and -PrintExe naming it (nothing launches).
    $refIn = Join-Path $repo 'zig-out-t3242ref\bin\ghoztty.exe'
    $p = Invoke-Pb @('-Build', 'Release', '-ReferenceExe', $refIn, '-PrintExe')
    Assert 'I15 -PrintExe names the reference exe' ($p.Exit -eq 0 -and @($p.Lines | Where-Object { $_ -eq "PERF BASELINE REFERENCE EXE: $refIn" }).Count -eq 1) "exit $($p.Exit): $($p.Lines -join ' | ')"
    $p = Invoke-Pb @('-Build', 'Both', '-ReferenceExe', $refIn, '-PrintExe')
    Assert 'I16 -ReferenceExe with -Build Both is refused' ($p.Exit -eq 2 -and ($p.Lines -join ' ') -match '-ReferenceExe needs -Build Debug or -Build Release') "exit $($p.Exit)"
    $p = Invoke-Pb @('-Build', 'Release', '-ReferenceExe', 'C:\Users\x\ghoztty.exe', '-PrintExe')
    Assert 'I17 a reference outside a zig-out tree is refused' ($p.Exit -eq 2 -and ($p.Lines -join ' ') -match 'must be a zig-out') "exit $($p.Exit)"
    $p = Invoke-Pb @('-Build', 'Release', '-ReferenceExe', (Join-Path $work 'zig-out-x\bin\ghoztty.exe'), '-PrintExe')
    Assert 'I18 a zig-out tree outside this repo is refused (T3880 cleanup scope)' ($p.Exit -eq 2 -and ($p.Lines -join ' ') -match 'must sit inside this repo') "exit $($p.Exit)"
    $p = Invoke-Pb @('-Build', 'Release', '-ReferenceExe', (Join-Path $repo 'zig-out-release\bin\ghoztty.exe'), '-PrintExe')
    Assert 'I19 the measured exe as its own reference is refused' ($p.Exit -eq 2 -and ($p.Lines -join ' ') -match 'is the measured exe itself') "exit $($p.Exit)"

    Complete-TestBody
}
finally {
    Remove-Item -Recurse -Force $work -ErrorAction SilentlyContinue
}

if ($script:failures -eq 0) {
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $repo 'scripts\guard-due.ps1') `
        update -Guard perf-baseline-reader -Repo $repo 2>&1 | ForEach-Object { "  $_" }
}

''
Write-TestVerdict -Label 'T3111 PERF-BASELINE READER' -Pass $script:passes -Fail $script:failures
