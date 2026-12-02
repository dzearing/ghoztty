# What one ghoztty process is holding right now, for the leak meters
# (T2473 window-close-memory.ps1, T2494 pane-close-memory.ps1).
#
# Get-Sample reads, for the app process: private bytes, kernel handles, GDI
# and USER objects, threads, and GPU dedicated + shared memory (the "GPU
# Process Memory" counter set); and for every DESCENDANT of it (pane shells,
# conhost/OpenConsole, the WebView2 browser and its renderers) their count and
# private bytes - a pane whose shell or viewer process outlived it leaks there
# and not in the app. Both meters share this so they cannot measure two
# different things under one name.
#
# Dot-source it; it defines functions and one Add-Type, nothing else (plus
# lib\ProcessTable.ps1, whose bounded WMI query Get-Descendants uses).

. (Join-Path $PSScriptRoot 'ProcessTable.ps1')

if (-not ('WcmDrv' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class WcmDrv {
    [DllImport("user32.dll")] public static extern uint GetGuiResources(IntPtr hProcess, uint uiFlags);
}
'@
}

# T2500: which KINDS of kernel handle a process holds, so a handle-count leak
# names its type (Event, Thread, Section, File, ...) instead of a bare number.
# One SystemExtendedHandleInformation snapshot, filtered by pid; type names
# from ObjectTypesInformation. Nothing is opened or duplicated.
if (-not ('WcmHandles' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
public static class WcmHandles {
    [DllImport("ntdll.dll")] static extern int NtQuerySystemInformation(int cls, IntPtr buf, int len, out int ret);
    [DllImport("ntdll.dll")] static extern int NtQueryObject(IntPtr h, int cls, IntPtr buf, int len, out int ret);
    static Dictionary<int, string> names;
    static IntPtr Query(Func<IntPtr, int, int> call) {
        int len = 1 << 20;
        for (int tries = 0; tries < 8; tries++) {
            IntPtr buf = Marshal.AllocHGlobal(len);
            int st = call(buf, len);
            if (st == 0) return buf;
            Marshal.FreeHGlobal(buf);
            if ((uint)st != 0xC0000004u) return IntPtr.Zero; // not LENGTH_MISMATCH
            len *= 2;
        }
        return IntPtr.Zero;
    }
    static Dictionary<int, string> TypeNames() {
        if (names != null) return names;
        var d = new Dictionary<int, string>();
        int ret = 0;
        IntPtr buf = Query((b, l) => NtQueryObject(IntPtr.Zero, 3, b, l, out ret));
        if (buf == IntPtr.Zero) return d;
        try {
            int n = Marshal.ReadInt32(buf);
            long p = buf.ToInt64() + IntPtr.Size;
            for (int i = 0; i < n; i++) {
                ushort slen = (ushort)Marshal.ReadInt16(new IntPtr(p));
                ushort smax = (ushort)Marshal.ReadInt16(new IntPtr(p + 2));
                IntPtr sbuf = Marshal.ReadIntPtr(new IntPtr(p + 8));
                int idx = Marshal.ReadByte(new IntPtr(p + 0x5a));
                d[idx] = Marshal.PtrToStringUni(sbuf, slen / 2);
                p += 0x68 + smax;
                p = (p + IntPtr.Size - 1) & ~((long)IntPtr.Size - 1);
            }
        } finally { Marshal.FreeHGlobal(buf); }
        names = d;
        return d;
    }
    public static Dictionary<string, int> Census(int pid) {
        var counts = new Dictionary<string, int>();
        var tn = TypeNames();
        int ret = 0;
        IntPtr buf = Query((b, l) => NtQuerySystemInformation(64, b, l, out ret));
        if (buf == IntPtr.Zero) return counts;
        try {
            long n = Marshal.ReadIntPtr(buf).ToInt64();
            long p = buf.ToInt64() + 2 * IntPtr.Size;
            int stride = 3 * IntPtr.Size + 16;
            for (long i = 0; i < n; i++, p += stride) {
                long owner = Marshal.ReadIntPtr(new IntPtr(p + IntPtr.Size)).ToInt64();
                if (owner != pid) continue;
                int ti = (ushort)Marshal.ReadInt16(new IntPtr(p + 3 * IntPtr.Size + 6));
                string name;
                if (!tn.TryGetValue(ti, out name)) name = "type" + ti;
                int c;
                counts.TryGetValue(name, out c);
                counts[name] = c + 1;
            }
        } finally { Marshal.FreeHGlobal(buf); }
        return counts;
    }
}
'@
}

# Handle counts by type for one process, as a hashtable name -> count.
function Get-HandleTypes([int]$ProcessId) {
    $h = @{}
    foreach ($kv in [WcmHandles]::Census($ProcessId).GetEnumerator()) { $h[$kv.Key] = $kv.Value }
    return $h
}

# "Event +12, Thread -1" - only the types whose count moved, biggest first.
function Format-HandleDelta([hashtable]$Before, [hashtable]$After) {
    $keys = @($Before.Keys) + @($After.Keys) | Sort-Object -Unique
    $rows = foreach ($k in $keys) {
        $d = [int]$After[$k] - [int]$Before[$k]
        if ($d -ne 0) { [pscustomobject]@{ Name = $k; Delta = $d } }
    }
    $parts = @($rows | Sort-Object { -[math]::Abs($_.Delta) } | ForEach-Object { '{0} {1:+0;-0}' -f $_.Name, $_.Delta })
    if ($parts.Count -eq 0) { return '(no change)' }
    return $parts -join ', '
}

# Every process whose parent chain reaches $RootPid (the root itself excluded).
#
# A process whose parent exited keeps the dead parent's pid as its
# ParentProcessId, and Windows recycles pids, so an unrelated process can name a
# pid that now belongs to somebody in this tree. Such a "child" was born BEFORE
# the process it names as parent, and is skipped (T3235: one agent sample
# counted a 2.6 GB stranger as a session's child, per_session_child_private_mb
# 2671). A row with no creation time is kept, as before.
#
# T2024: PrivatePageCount is not in the kernel table (Get-OsProcess), so this
# stays on WMI - bounded, and a stalled provider host throws 'WMI did not
# answer' into the meter instead of a sample that silently counts no children.
function Get-Descendants([int]$RootPid) {
    $all = @(Get-BoundedCimProcess -Property ProcessId, ParentProcessId, Name, PrivatePageCount, CreationDate)
    return , (Select-Descendants $all $RootPid)
}
# The walk, over rows carrying ProcessId / ParentProcessId / CreationDate (a
# Win32_Process list, or synthetic rows in a test). Unrolled-safe array.
function Select-Descendants($All, [int]$RootPid) {
    $all = @($All | Where-Object { $null -ne $_ })
    $kids = @{}
    $born = @{}
    foreach ($p in $all) {
        $pp = [int]$p.ParentProcessId
        if (-not $kids.ContainsKey($pp)) { $kids[$pp] = New-Object System.Collections.ArrayList }
        [void]$kids[$pp].Add($p)
        if ($null -ne $p.CreationDate) { $born[[int]$p.ProcessId] = [datetime]$p.CreationDate }
    }
    $out = New-Object System.Collections.ArrayList
    $queue = New-Object System.Collections.Queue
    $queue.Enqueue($RootPid)
    while ($queue.Count -gt 0) {
        $cur = [int]$queue.Dequeue()
        if (-not $kids.ContainsKey($cur)) { continue }
        foreach ($c in $kids[$cur]) {
            # A recycled pid can name a process older than its "parent"; the
            # chain only ever walks down, and the app's own pid is never a child.
            if ([int]$c.ProcessId -eq $RootPid) { continue }
            if ($born.ContainsKey($cur) -and $null -ne $c.CreationDate -and [datetime]$c.CreationDate -lt $born[$cur]) { continue }
            [void]$out.Add($c)
            $queue.Enqueue([int]$c.ProcessId)
        }
    }
    return , $out.ToArray()
}

# GPU memory charged to one process, in bytes: the sum over every adapter
# instance of the "GPU Process Memory" set. $null when the counter set is not
# readable (no WDDM 2 driver, counters disabled) - the GPU asserts then SKIP.
function Get-GpuBytes([int]$ProcessId) {
    try {
        $s = Get-Counter -Counter @(
            "\GPU Process Memory(pid_${ProcessId}_*)\Dedicated Usage",
            "\GPU Process Memory(pid_${ProcessId}_*)\Shared Usage") -ErrorAction Stop
    } catch { return $null }
    $ded = 0.0; $sh = 0.0
    foreach ($c in $s.CounterSamples) {
        if ($c.Path -like '*dedicated usage') { $ded += $c.CookedValue } else { $sh += $c.CookedValue }
    }
    return [pscustomobject]@{ Dedicated = $ded; Shared = $sh }
}

function Get-Sample([int]$ProcessId, [string]$Label) {
    $p = Get-Process -Id $ProcessId -ErrorAction Stop
    $p.Refresh()
    $desc = Get-Descendants $ProcessId
    $descPriv = 0.0
    foreach ($d in $desc) { $descPriv += [double]$d.PrivatePageCount }
    $gpu = Get-GpuBytes $ProcessId
    return [pscustomobject]@{
        Label    = $Label
        PrivMB   = [math]::Round($p.PrivateMemorySize64 / 1MB, 1)
        Handles  = $p.HandleCount
        Gdi      = [int][WcmDrv]::GetGuiResources($p.Handle, 0)
        User     = [int][WcmDrv]::GetGuiResources($p.Handle, 1)
        Threads  = $p.Threads.Count
        GpuDedMB = $(if ($gpu) { [math]::Round($gpu.Dedicated / 1MB, 1) } else { $null })
        GpuShMB  = $(if ($gpu) { [math]::Round($gpu.Shared / 1MB, 1) } else { $null })
        Procs    = $desc.Count
        ProcMB   = [math]::Round($descPriv / 1MB, 1)
        ProcNames = (($desc | ForEach-Object { $_.Name } | Sort-Object) -join ',')
    }
}

# After a close: wait for the descendant count and the thread count to stop
# moving (pane shells exiting, renderer/IO threads joining, the WebView2
# renderer going away), bounded. Returns the settled sample.
function Wait-Settled([int]$ProcessId, [string]$Label, [int]$TimeoutSec = 30) {
    $deadline = (Get-Date).AddSeconds($TimeoutSec)
    $prev = $null
    $stable = 0
    do {
        Start-Sleep -Milliseconds 1000
        $s = Get-Sample $ProcessId $Label
        if ($prev -and $s.Procs -eq $prev.Procs -and $s.Threads -eq $prev.Threads -and $s.Handles -eq $prev.Handles) {
            $stable++
            if ($stable -ge 2) { return $s }
        } else { $stable = 0 }
        $prev = $s
    } while ((Get-Date) -lt $deadline)
    return $prev
}

# T2518: the per-cycle growth a leak meter judges, from the settled samples
# baseline, after 1 .. after N (one per measured cycle, in order).
#
# The MEDIAN of the N consecutive deltas, not (end - baseline) / N. A leak
# grows EVERY cycle, so it moves the median by its full size. What does not
# grow every cycle arrives as a few large steps - the GPU driver's bounded
# upload-pool fill landing inside the measured cycles under box load, or a heap
# trim (one run read 292.1 -> 281.8 -> 287.3 -> 293.3 MB on consecutive cycles
# with nothing leaking) - and a step moves the endpoint mean by step / N but
# leaves the median where it is. That is why the old mean straddled its 1 MB
# budget: 0.97-1.53 MB a window under load, 0.11 alone over 20 cycles.
#
# The median is taken over TWO-cycle growth, halved (T4009/T3901): the deltas
# v[i+1] - v[i-1] over every overlapping pair of cycles. A heap that trims and
# regrows on alternate cycles reads +2.5, -2.4, +2.5, -2.7 ... one cycle at a
# time, and with five of each sign the one-cycle median lands BETWEEN the two
# modes - tab A1 read 1.20 MB (mean 0.07) on 2026-12-01 with nothing leaking.
# Paired, the alternation cancels; a leak still reads its full size, since
# what grows every cycle grows by twice as much over two, and a one-off step
# still moves only the two pairs it sits in. `Deltas` stays per cycle, for
# the report line.
#
# Returns Median and Mean (MB a cycle) so a meter can assert the median against
# the budget and still hold the mean to a gross ceiling: a leak that lands only
# on some cycles (20 MB every 4th) has a median of 0 and a mean of 5.
# $Field is the sample property to read, or a scriptblock over one sample.
function Get-LeakRate([object[]]$Samples, $Field) {
    $vals = @($Samples | ForEach-Object { if ($Field -is [scriptblock]) { [double](& $Field $_) } else { [double]$_.$Field } })
    if ($vals.Count -lt 2) { return [pscustomobject]@{ Median = $null; Mean = $null; Deltas = @() } }
    $deltas = @(for ($i = 1; $i -lt $vals.Count; $i++) { $vals[$i] - $vals[$i - 1] })
    $paired = if ($vals.Count -ge 3) { @(for ($i = 2; $i -lt $vals.Count; $i++) { ($vals[$i] - $vals[$i - 2]) / 2 }) } else { $deltas }
    $sorted = @($paired | Sort-Object)
    $m = $sorted.Count
    $median = if ($m % 2) { $sorted[($m - 1) / 2] } else { ($sorted[$m / 2 - 1] + $sorted[$m / 2]) / 2 }
    return [pscustomobject]@{
        Median = [math]::Round($median, 2)
        Mean   = [math]::Round(($vals[-1] - $vals[0]) / $deltas.Count, 2)
        Deltas = $deltas
    }
}
