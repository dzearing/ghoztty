# T3232: what one more pane's GL rendering costs the NVIDIA driver in private
# memory, split into the DRAWABLE, the CONTEXT and the THREAD that binds it.
#
# Each mode is a fresh child process that sets a GL pixel format on N hidden
# (never shown) windows, draws three cleared frames into each, and reads its
# own private bytes after every window:
#   shared         ONE context, bound to each window in turn on ONE thread
#                  - the drawable alone
#   onethread      a context PER window, all created and bound on ONE thread
#                  - drawable + context
#   sharedthreads  ONE context, bound (then released) by a NEW long-lived
#                  thread per window - drawable + a GL-binding thread
#   percontext     a context per window, each made and held current by its own
#                  long-lived thread - today's app shape (renderer thread per
#                  pane, src/renderer/Thread.zig -> threadEnter)
# per_additional_window_mb is (private at window N - at window 1) / (N - 1), so
# the driver's one-time first-context setup is excluded.
#
# On the T3232 box (RTX 4090, driver 32.0.16.2114), N=10, two runs each:
#   shared 7.2-7.4 | onethread 10.2-10.4 | sharedthreads 33.3-33.6 | percontext 40.0-40.1
# so a context is ~3 MB and a thread that binds GL is ~26-30 MB (about one
# extra driver worker thread per binding thread: 29 -> 48 threads for 9 more
# binders). Fewer CONTEXTS buys ~3 MB a pane; fewer GL THREADS is the lever.
#
# Nothing is shown and nothing takes focus. Exit 0 always; the numbers are
# the output.
#
# USAGE
#   powershell -NoProfile -File scripts\perf-gl-thread-cost.ps1
#   powershell -NoProfile -File scripts\perf-gl-thread-cost.ps1 -Windows 5 -Modes shared,percontext
param(
    [string[]]$Modes = @('shared', 'onethread', 'sharedthreads', 'percontext'),
    [ValidateRange(2, 32)][int]$Windows = 10,
    [switch]$Child,
    [string]$Mode
)

if (-not $Child) {
    foreach ($m in @($Modes | ForEach-Object { $_ -split ',' } | Where-Object { $_ })) {
        $out = & powershell -NoProfile -ExecutionPolicy Bypass -File $PSCommandPath -Child -Mode $m -Windows $Windows 2>&1 | Out-String
        $line = ($out -split "`r?`n" | Where-Object { $_ -like 'RESULT *' } | Select-Object -Last 1)
        if (-not $line) { Write-Host "mode ${m}: NO RESULT"; Write-Host $out; continue }
        Write-Host $line
    }
    exit 0
}

$N = $Windows
Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
using System.Threading;
using System.Diagnostics;
public static class GlProbe {
    [StructLayout(LayoutKind.Sequential)] public struct PFD {
        public ushort nSize, nVersion; public uint dwFlags; public byte iPixelType, cColorBits, cRedBits, cRedShift, cGreenBits, cGreenShift, cBlueBits, cBlueShift, cAlphaBits, cAlphaShift, cAccumBits, cAccumRedBits, cAccumGreenBits, cAccumBlueBits, cAccumAlphaBits, cDepthBits, cStencilBits, cAuxBuffers; public sbyte iLayerType; public byte bReserved; public uint dwLayerMask, dwVisibleMask, dwDamageMask; }
    [DllImport("user32.dll", CharSet=CharSet.Unicode)] static extern IntPtr CreateWindowExW(int ex, string cls, string name, uint style, int x, int y, int w, int h, IntPtr parent, IntPtr menu, IntPtr inst, IntPtr p);
    [DllImport("user32.dll")] static extern IntPtr GetDC(IntPtr h);
    [DllImport("gdi32.dll")] static extern int ChoosePixelFormat(IntPtr hdc, ref PFD p);
    [DllImport("gdi32.dll")] static extern bool SetPixelFormat(IntPtr hdc, int f, ref PFD p);
    [DllImport("gdi32.dll")] static extern bool SwapBuffers(IntPtr hdc);
    [DllImport("opengl32.dll")] static extern IntPtr wglCreateContext(IntPtr hdc);
    [DllImport("opengl32.dll")] static extern bool wglMakeCurrent(IntPtr hdc, IntPtr ctx);
    [DllImport("opengl32.dll")] static extern void glClearColor(float r, float g, float b, float a);
    [DllImport("opengl32.dll")] static extern void glClear(uint mask);
    [DllImport("opengl32.dll")] static extern void glFinish();
    [DllImport("opengl32.dll")] static extern void glViewport(int x, int y, int w, int h);
    public static IntPtr NewWindowDC() {
        // STATIC class: no registration needed; WS_POPUP, never shown.
        IntPtr h = CreateWindowExW(0x80 /*TOOLWINDOW*/, "STATIC", "t3232", 0x80000000 /*WS_POPUP*/, 0, 0, 800, 600, IntPtr.Zero, IntPtr.Zero, IntPtr.Zero, IntPtr.Zero);
        if (h == IntPtr.Zero) throw new Exception("CreateWindowEx failed");
        IntPtr dc = GetDC(h);
        PFD p = new PFD(); p.nSize = (ushort)Marshal.SizeOf(typeof(PFD)); p.nVersion = 1; p.dwFlags = 0x4 | 0x20 | 0x1; p.iPixelType = 0; p.cColorBits = 32; p.cAlphaBits = 8; p.cDepthBits = 0;
        int f = ChoosePixelFormat(dc, ref p);
        if (f == 0 || !SetPixelFormat(dc, f, ref p)) throw new Exception("pixel format failed");
        return dc;
    }
    public static void Draw(IntPtr dc) { glViewport(0, 0, 800, 600); glClearColor(0.1f, 0.2f, 0.3f, 1f); glClear(0x4000); SwapBuffers(dc); glFinish(); }
    public static double PrivMB() { var p = Process.GetCurrentProcess(); p.Refresh(); return p.PrivateMemorySize64 / 1048576.0; }
    public static IntPtr Create(IntPtr dc) { IntPtr c = wglCreateContext(dc); if (c == IntPtr.Zero) throw new Exception("wglCreateContext failed"); return c; }
    public static bool Bind(IntPtr dc, IntPtr c) { return wglMakeCurrent(dc, c); }
    // percontext: a thread per window that creates+binds its own context, draws 3 frames, then parks holding it current.
    static ManualResetEvent hold = new ManualResetEvent(false);
    public static void PerContext(IntPtr dc) {
        var ready = new ManualResetEvent(false); Exception err = null;
        var t = new Thread(() => { try { IntPtr c = Create(dc); if (!Bind(dc, c)) throw new Exception("bind failed"); for (int i = 0; i < 3; i++) Draw(dc); } catch (Exception e) { err = e; } ready.Set(); hold.WaitOne(); });
        t.IsBackground = true; t.Start(); ready.WaitOne(); if (err != null) throw err;
    }
    // sharedthreads: ONE context; a new long-lived thread per window binds it, draws, unbinds, parks.
    public static void ThreadBindShared(IntPtr dc, IntPtr ctx) {
        var ready = new ManualResetEvent(false); Exception err = null;
        var t = new Thread(() => { try { if (!Bind(dc, ctx)) throw new Exception("bind failed"); for (int i = 0; i < 3; i++) Draw(dc); Bind(IntPtr.Zero, IntPtr.Zero); } catch (Exception e) { err = e; } ready.Set(); hold.WaitOne(); });
        t.IsBackground = true; t.Start(); ready.WaitOne(); if (err != null) throw err;
    }
}
'@
$r = [System.Collections.ArrayList]::new()
$base = [GlProbe]::PrivMB()
$shared = [IntPtr]::Zero
for ($i = 1; $i -le $N; $i++) {
    $dc = [GlProbe]::NewWindowDC()
    if ($Mode -eq 'percontext') { [GlProbe]::PerContext($dc) }
    elseif ($Mode -eq 'sharedthreads') { if ($shared -eq [IntPtr]::Zero) { $shared = [GlProbe]::Create($dc) }; [GlProbe]::ThreadBindShared($dc, $shared) }
    elseif ($Mode -eq 'onethread') { $c = [GlProbe]::Create($dc); if (-not [GlProbe]::Bind($dc, $c)) { throw 'bind failed' }; for ($k = 0; $k -lt 3; $k++) { [GlProbe]::Draw($dc) } }
    else {
        if ($shared -eq [IntPtr]::Zero) { $shared = [GlProbe]::Create($dc) }
        if (-not [GlProbe]::Bind($dc, $shared)) { throw "bind $i failed" }
        for ($k = 0; $k -lt 3; $k++) { [GlProbe]::Draw($dc) }
    }
    Start-Sleep -Milliseconds 300
    $now = [GlProbe]::PrivMB()
    [void]$r.Add($now)
}
$per = ($r[$N - 1] - $r[0]) / ($N - 1)
"RESULT mode=$Mode windows=$N first_window_mb={0:N1} per_additional_window_mb={1:N2} threads={2}" -f ($r[0] - $base), $per, (Get-Process -Id $PID).Threads.Count
exit 0
