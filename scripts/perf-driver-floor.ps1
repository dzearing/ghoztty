# T3119: the GPU driver's own idle wakeup floor, measured without the app.
#
# A bare child process creates ONE hardware D3D11 device (-Mode d3d) or ONE
# current WGL context on a hidden window (-Mode gl), then sleeps. The parent
# splits the child's context switches by the module each thread started in,
# with the same SystemProcessInformation reader perf-baseline.ps1 uses (its
# PerfSnap class is lifted from that file, so the two cannot drift).
#
# Why it exists: perf-baseline -Phase idle attributes most of the app's idle
# wakeups to nvwgf2umx.dll / nvoglv64.dll threads. Whatever this control
# shows with NO app code at all is the driver's floor per device/context, and
# only the app's excess over it is ours to chase. On the T3119 box (NVIDIA):
#   d3d  one nvwgf2umx.dll thread at ~64/s (the 15.6 ms system tick)
#   gl   one nvoglv64.dll thread at ~10/s
#
# Nothing is shown and nothing takes focus: the GL window is never made
# visible. Exit 0 always; the numbers are the output.
#
# USAGE
#   powershell -NoProfile -File scripts\perf-driver-floor.ps1 -Mode d3d
#   powershell -NoProfile -File scripts\perf-driver-floor.ps1 -Mode gl -SpanSeconds 60
param([switch]$Child, [ValidateSet('d3d', 'gl')][string]$Mode = 'd3d', [int]$HoldSeconds = 60, [int]$SettleSeconds = 8, [int]$SpanSeconds = 30)
$Repo = Split-Path -Parent $PSScriptRoot

if ($Child) {
    Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class D3DCtl {
    [DllImport("d3d11.dll")] public static extern int D3D11CreateDevice(IntPtr adapter, int driverType, IntPtr software, uint flags, IntPtr levels, uint numLevels, uint sdk, out IntPtr device, out int level, out IntPtr ctx);
}
'@
    if ($Mode -eq 'gl') {
        Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class GLCtl {
    [StructLayout(LayoutKind.Sequential)] public struct PFD { public ushort nSize, nVersion; public uint dwFlags; public byte iPixelType, cColorBits, r, rs, g, gs, b, bs, a, as_, cAccumBits, ar, ag, ab, aa, cDepthBits, cStencilBits, cAuxBuffers, iLayerType, bReserved; public uint dwLayerMask, dwVisibleMask, dwDamageMask; }
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern IntPtr CreateWindowExW(uint ex, string cls, string name, uint style, int x, int y, int w, int h, IntPtr parent, IntPtr menu, IntPtr inst, IntPtr param);
    [DllImport("user32.dll")] public static extern IntPtr GetDC(IntPtr h);
    [DllImport("gdi32.dll")] public static extern int ChoosePixelFormat(IntPtr dc, ref PFD p);
    [DllImport("gdi32.dll")] public static extern bool SetPixelFormat(IntPtr dc, int f, ref PFD p);
    [DllImport("opengl32.dll")] public static extern IntPtr wglCreateContext(IntPtr dc);
    [DllImport("opengl32.dll")] public static extern bool wglMakeCurrent(IntPtr dc, IntPtr ctx);
    public static string Make() {
        IntPtr h = CreateWindowExW(0, "STATIC", "t3119", 0, 0, 0, 64, 64, IntPtr.Zero, IntPtr.Zero, IntPtr.Zero, IntPtr.Zero);
        IntPtr dc = GetDC(h);
        var p = new PFD(); p.nSize = (ushort)Marshal.SizeOf(typeof(PFD)); p.nVersion = 1; p.dwFlags = 0x4 | 0x20 | 0x1; p.cColorBits = 32; p.cDepthBits = 24;
        int f = ChoosePixelFormat(dc, ref p); bool s = SetPixelFormat(dc, f, ref p);
        IntPtr c = wglCreateContext(dc); bool m = wglMakeCurrent(dc, c);
        return "hwnd=" + h + " fmt=" + f + " set=" + s + " ctx=" + c + " current=" + m;
    }
}
'@
        [Console]::Out.WriteLine("CHILD gl " + [GLCtl]::Make()); [Console]::Out.Flush()
    } else {
    $dev = [IntPtr]::Zero; $ctx = [IntPtr]::Zero; $lvl = 0
    $hr = [D3DCtl]::D3D11CreateDevice([IntPtr]::Zero, 1, [IntPtr]::Zero, 0x20, [IntPtr]::Zero, 0, 7, [ref]$dev, [ref]$lvl, [ref]$ctx)
    [Console]::Out.WriteLine(("CHILD hr=0x{0:X8} level=0x{1:X}" -f $hr, $lvl)); [Console]::Out.Flush()
    }
    Start-Sleep -Seconds $HoldSeconds
    exit 0
}

# Parent: borrow PerfSnap from perf-baseline (the class source between the
# Add-Type markers) so the reader is byte-identical.
$src = Get-Content (Join-Path $Repo 'scripts\perf-baseline.ps1') -Raw
$m = [regex]::Match($src, "if \(-not \('PerfSnap' -as \[type\]\)\) \{\s*Add-Type -TypeDefinition @'(?<cs>.*?)'@", 'Singleline')
Add-Type -TypeDefinition $m.Groups['cs'].Value

$childOut = Join-Path $env:TEMP "perf-driver-floor-$Mode-$PID.txt"
$p = Start-Process powershell -ArgumentList @('-NoProfile', '-File', $PSCommandPath, '-Child', '-Mode', $Mode, '-HoldSeconds', ($SettleSeconds + $SpanSeconds + 10)) -PassThru -WindowStyle Hidden -RedirectStandardOutput $childOut
Start-Sleep -Seconds $SettleSeconds
function Snap($id) { $r = [PerfSnap]::Threads($id); $h = @{}; for ($i = 0; $i -lt $r.Length; $i += 2) { $h[[long]$r[$i]] = [long]$r[$i + 1] }; $h }
$a = Snap $p.Id
Start-Sleep -Seconds $SpanSeconds
$b = Snap $p.Id
$mods = (Get-Process -Id $p.Id).Modules | ForEach-Object { [pscustomobject]@{ Name = $_.ModuleName; Base = $_.BaseAddress.ToInt64(); End = $_.BaseAddress.ToInt64() + $_.ModuleMemorySize } }
$rows = foreach ($tid in $b.Keys) {
    if (-not $a.ContainsKey($tid)) { continue }
    $d = $b[$tid] - $a[$tid]
    $desc = [PerfSnap]::Describe([uint32]$tid)
    $mod = '?'
    if ($desc) { $addr = [long]$desc[1]; $hit = $mods | Where-Object { $addr -ge $_.Base -and $addr -lt $_.End } | Select-Object -First 1; if ($hit) { $mod = $hit.Name } }
    [pscustomobject]@{ Tid = $tid; Module = $mod; PerSec = [math]::Round($d / $SpanSeconds, 2) }
}
if (Test-Path $childOut) { Get-Content $childOut }
"mode=$Mode span=${SpanSeconds}s threads=$($b.Count) total_wakeups_per_s=$([math]::Round((($rows | Measure-Object PerSec -Sum).Sum), 1))"
$rows | Group-Object Module | ForEach-Object { [pscustomobject]@{ Module = $_.Name; Threads = $_.Count; PerSec = [math]::Round((($_.Group | Measure-Object PerSec -Sum).Sum), 2) } } | Sort-Object PerSec -Descending | Format-Table -AutoSize | Out-String
$rows | Sort-Object PerSec -Descending | Select-Object -First 6 | Format-Table -AutoSize | Out-String
$p.WaitForExit(30000) | Out-Null
Remove-Item $childOut -ErrorAction SilentlyContinue
exit 0
