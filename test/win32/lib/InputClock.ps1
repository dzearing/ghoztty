# InputClock (T4567) - when did a PERSON last touch this box?
#
# THE DEFECT THIS EXISTS FOR. lib\UserPresence.ps1 reads GetLastInputInfo,
# and GetLastInputInfo counts every input event, injected ones included. Unreal
# Editor's PreventScreenSaver sends a zero-distance SendInput mouse move every
# 50 s, so on the night of 2026-12-23 all three night-window checks read "input
# 0s/43s/44s ago" and the window never opened with nobody at the box. The same
# input holds the installed app's idle auto-install off for as long as Unreal
# runs (T4566, which must share this design).
#
# WHAT WAS MEASURED (2026-12-23, scratch rawprobe.ps1): a passive raw-input
# sink (RIDEV_INPUTSINK on a message-only window, keyboard + mouse) DOES receive
# a zero-distance injected move, as a mouse event with hDevice 0, no button
# flags, relative, lLastX = lLastY = 0, and GetMessageTime() for that WM_INPUT
# equals GetLastInputInfo's dwTime to the millisecond. A 1 px injected move
# arrives the same way with dx = 1. A real device always carries its handle.
#
# So the clock is a listener, not a hook: it sits in nobody's input chain and
# adds no latency to the user's input or to a game's. It runs on a background
# thread of a long-lived process (the go-loop watchdog hosts it,
# Start-InputClock is idempotent), and writes what it saw to a small file:
#
#   { pid, startTick, heartbeatTick, heartbeatUtc, lastHumanTick,
#     lastMachineTick, machineCount, humanCount, shape }
#
# THE ONE CLASSIFICATION. Machine input is a mouse event with no device handle
# (injected), no button or wheel flags, relative, and zero movement - the
# shape of a keep-awake nudge. Everything else is a person, exactly as
# GetLastInputInfo already treats it: a key, a click, any movement, a KVM's
# injected moves, and this repo's own test input (which the own-input ledger in
# UserPresence.ps1 accounts for separately).
#
# THE ONE USE. Resolve-HumanInputTick discounts GetLastInputInfo's reading ONLY
# when the clock positively labelled that exact tick as machine input; then the
# last input is the clock's lastHumanTick instead. Any other case - no clock, a
# stale heartbeat, a reboot, an input class the clock never saw - keeps
# GetLastInputInfo's reading, so a fault here can only make the box read
# "present" (the safe side), never "absent" over a person.
#
# GHOZTTY_TEST_INPUT_CLOCK moves the file and GHOZTTY_TEST_INPUT_CLOCK_MUTEX the
# single-host mutex (the acceptance check runs its own clock beside the live one).
#
# Deliberately sets no StrictMode: dot-sourced INTO suite scripts.

if (-not ('GhozttyInputClock' -as [type])) {
Add-Type @'
using System;
using System.IO;
using System.Runtime.InteropServices;
using System.Threading;

public class GhozttyInputClock {
    delegate IntPtr WndProc(IntPtr h, uint m, IntPtr w, IntPtr l);
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    struct WNDCLASSEX { public uint cbSize; public uint style; public WndProc lpfnWndProc; public int cbClsExtra; public int cbWndExtra; public IntPtr hInstance; public IntPtr hIcon; public IntPtr hCursor; public IntPtr hbrBackground; public string lpszMenuName; public string lpszClassName; public IntPtr hIconSm; }
    [StructLayout(LayoutKind.Sequential)] struct RAWINPUTDEVICE { public ushort usUsagePage; public ushort usUsage; public uint dwFlags; public IntPtr hwndTarget; }
    [StructLayout(LayoutKind.Sequential)] struct MSG { public IntPtr hwnd; public uint message; public IntPtr wParam; public IntPtr lParam; public uint time; public int x; public int y; }
    [StructLayout(LayoutKind.Sequential)] struct LASTINPUTINFO { public uint cbSize; public uint dwTime; }

    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern ushort RegisterClassEx(ref WNDCLASSEX c);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern IntPtr CreateWindowEx(uint ex, string cls, string name, uint style, int x, int y, int w, int h, IntPtr parent, IntPtr menu, IntPtr inst, IntPtr param);
    [DllImport("user32.dll")] static extern bool DestroyWindow(IntPtr h);
    [DllImport("user32.dll")] static extern IntPtr DefWindowProc(IntPtr h, uint m, IntPtr w, IntPtr l);
    [DllImport("user32.dll")] static extern bool RegisterRawInputDevices(RAWINPUTDEVICE[] d, uint n, uint size);
    [DllImport("user32.dll")] static extern uint GetRawInputData(IntPtr h, uint cmd, IntPtr data, ref uint size, uint header);
    [DllImport("user32.dll")] static extern int GetMessage(out MSG m, IntPtr h, uint min, uint max);
    [DllImport("user32.dll")] static extern bool TranslateMessage(ref MSG m);
    [DllImport("user32.dll")] static extern IntPtr DispatchMessage(ref MSG m);
    [DllImport("user32.dll")] static extern bool PostThreadMessage(uint tid, uint m, IntPtr w, IntPtr l);
    [DllImport("user32.dll")] static extern IntPtr SetTimer(IntPtr h, IntPtr id, uint ms, IntPtr fn);
    [DllImport("user32.dll")] static extern int GetMessageTime();
    [DllImport("user32.dll")] static extern bool GetLastInputInfo(ref LASTINPUTINFO l);
    [DllImport("kernel32.dll")] static extern uint GetTickCount();
    [DllImport("kernel32.dll")] static extern uint GetCurrentThreadId();

    const uint WM_INPUT = 0x00FF, WM_TIMER = 0x0113, WM_QUIT = 0x0012;
    public const string Shape = "zero-distance injected mouse move";

    static readonly object gate = new object();
    static Thread thread;
    static uint threadId;
    static WndProc keepProc;
    static string path;
    static uint startTick, lastHumanTick, lastMachineTick, lastWriteTick, machineCount, humanCount;
    static bool lastWriteMachine;
    public static string Status = "not started";

    // The classification, pure so the acceptance check can drive it. type is
    // RAWINPUTHEADER.dwType (0 mouse, 1 keyboard); flags RAWMOUSE.usFlags
    // (bit 0 = absolute); buttons RAWMOUSE.usButtonFlags (clicks and wheel).
    public static bool IsMachine(int type, long device, int flags, int buttons, int dx, int dy) {
        return type == 0 && device == 0 && (flags & 1) == 0 && buttons == 0 && dx == 0 && dy == 0;
    }

    static uint Glii() {
        LASTINPUTINFO l = new LASTINPUTINFO(); l.cbSize = (uint)Marshal.SizeOf(typeof(LASTINPUTINFO));
        return GetLastInputInfo(ref l) ? l.dwTime : GetTickCount();
    }

    // Idempotent: a live clock thread is left alone. Returns the status.
    public static string Start(string clockPath, string mutexName) {
        lock (gate) {
            if (thread != null && thread.IsAlive) return Status;
            path = clockPath;
            string m = mutexName;
            Status = "starting";
            thread = new Thread(delegate() { Run(m); });
            thread.IsBackground = true;
            thread.Name = "ghoztty-input-clock";
            thread.Start();
        }
        for (int i = 0; i < 80 && Status == "starting"; i++) Thread.Sleep(25);
        return Status;
    }

    public static void Stop() {
        Thread t; uint id;
        lock (gate) { t = thread; id = threadId; }
        if (t == null || !t.IsAlive) return;
        PostThreadMessage(id, WM_QUIT, IntPtr.Zero, IntPtr.Zero);
        t.Join(3000);
    }

    static void Run(string mutexName) {
        Mutex mutex = null;
        bool owned = false;
        try {
            mutex = new Mutex(false, mutexName);
            try { owned = mutex.WaitOne(0); } catch (AbandonedMutexException) { owned = true; }
            if (!owned) { Status = "held by another process"; return; }
            threadId = GetCurrentThreadId();
            keepProc = Proc;
            WNDCLASSEX c = new WNDCLASSEX();
            c.cbSize = (uint)Marshal.SizeOf(typeof(WNDCLASSEX));
            c.lpfnWndProc = keepProc;
            c.lpszClassName = "GhozttyInputClock" + System.Diagnostics.Process.GetCurrentProcess().Id;
            RegisterClassEx(ref c);
            IntPtr hwnd = CreateWindowEx(0, c.lpszClassName, "", 0, 0, 0, 0, 0, new IntPtr(-3) /* HWND_MESSAGE */, IntPtr.Zero, IntPtr.Zero, IntPtr.Zero);
            if (hwnd == IntPtr.Zero) { Status = "no window"; return; }
            RAWINPUTDEVICE[] d = new RAWINPUTDEVICE[2];
            d[0].usUsagePage = 1; d[0].usUsage = 2; d[0].dwFlags = 0x100 /* RIDEV_INPUTSINK */; d[0].hwndTarget = hwnd;
            d[1].usUsagePage = 1; d[1].usUsage = 6; d[1].dwFlags = 0x100; d[1].hwndTarget = hwnd;
            if (!RegisterRawInputDevices(d, 2, (uint)Marshal.SizeOf(typeof(RAWINPUTDEVICE)))) { Status = "raw input refused"; DestroyWindow(hwnd); return; }
            // Until the clock sees a person, the last input before it started
            // stands in for one: never later than the truth, so never "absent".
            startTick = GetTickCount();
            lastHumanTick = Glii();
            lastMachineTick = 0; machineCount = 0; humanCount = 0;
            SetTimer(hwnd, new IntPtr(1), 15000, IntPtr.Zero);
            Status = "running";
            Write(false);
            MSG msg;
            while (GetMessage(out msg, IntPtr.Zero, 0, 0) > 0) {
                if (msg.message == WM_TIMER) { Write(lastWriteMachine); continue; }
                TranslateMessage(ref msg);
                DispatchMessage(ref msg);
            }
            DestroyWindow(hwnd);
            Status = "stopped";
        } catch (Exception e) {
            Status = "failed: " + e.Message;
        } finally {
            if (owned) { try { mutex.ReleaseMutex(); } catch { } }
            if (mutex != null) mutex.Dispose();
        }
    }

    static IntPtr Proc(IntPtr h, uint m, IntPtr w, IntPtr l) {
        if (m == WM_INPUT) {
            try { OnInput(l, (uint)GetMessageTime()); } catch { }
        }
        return DefWindowProc(h, m, w, l);
    }

    static void OnInput(IntPtr hraw, uint tick) {
        uint header = (uint)(8 + 2 * IntPtr.Size);
        uint size = 0;
        GetRawInputData(hraw, 0x10000003 /* RID_INPUT */, IntPtr.Zero, ref size, header);
        if (size == 0 || size > 4096) return;
        IntPtr buf = Marshal.AllocHGlobal((int)size);
        try {
            if (GetRawInputData(hraw, 0x10000003, buf, ref size, header) != size) return;
            int type = Marshal.ReadInt32(buf, 0);
            long dev = Marshal.ReadIntPtr(buf, 8).ToInt64();
            int flags = 0, buttons = 0, dx = 1, dy = 1;
            if (type == 0) {
                flags = (ushort)Marshal.ReadInt16(buf, (int)header);
                buttons = (ushort)Marshal.ReadInt16(buf, (int)header + 4);
                dx = Marshal.ReadInt32(buf, (int)header + 12);
                dy = Marshal.ReadInt32(buf, (int)header + 16);
            }
            if (IsMachine(type, dev, flags, buttons, dx, dy)) {
                lastMachineTick = tick; machineCount++;
                Write(true);
            } else {
                lastHumanTick = tick; humanCount++;
                // At most one write a second for a person, but always the
                // first one after machine input, so the file never holds a
                // machine tick as the latest event once a person is back.
                if (lastWriteMachine || unchecked(GetTickCount() - lastWriteTick) >= 1000) Write(false);
            }
        } finally { Marshal.FreeHGlobal(buf); }
    }

    static void Write(bool machine) {
        uint now = GetTickCount();
        lastWriteTick = now;
        lastWriteMachine = machine;
        string json = "{\"pid\":" + System.Diagnostics.Process.GetCurrentProcess().Id +
            ",\"startTick\":" + startTick +
            ",\"heartbeatTick\":" + now +
            ",\"heartbeatUtc\":\"" + DateTime.UtcNow.ToString("o") + "\"" +
            ",\"lastHumanTick\":" + lastHumanTick +
            ",\"lastMachineTick\":" + lastMachineTick +
            ",\"machineCount\":" + machineCount +
            ",\"humanCount\":" + humanCount +
            ",\"shape\":\"" + Shape + "\"}";
        try {
            string tmp = path + ".tmp";
            File.WriteAllText(tmp, json);
            if (File.Exists(path)) File.Replace(tmp, path, null); else File.Move(tmp, path);
        } catch {
            try { File.WriteAllText(path, json); } catch { }
        }
    }
}
'@
}

function Get-InputClockPath {
    if ($env:GHOZTTY_TEST_INPUT_CLOCK) { return $env:GHOZTTY_TEST_INPUT_CLOCK }
    return (Join-Path ([IO.Path]::GetTempPath()) 'ghoztty-input-clock.json')
}

function Get-InputClockMutexName {
    if ($env:GHOZTTY_TEST_INPUT_CLOCK_MUTEX) { return $env:GHOZTTY_TEST_INPUT_CLOCK_MUTEX }
    return 'Local\GhozttyInputClock'
}

# Host the clock in THIS process (idempotent; one host per session by mutex).
# Returns the status: running | held by another process | <why not>.
function Start-InputClock {
    return [GhozttyInputClock]::Start((Get-InputClockPath), (Get-InputClockMutexName))
}

function Read-InputClock {
    $p = Get-InputClockPath
    if (-not (Test-Path -LiteralPath $p)) { return $null }
    try { return (Get-Content -LiteralPath $p -Raw -ErrorAction Stop | ConvertFrom-Json) } catch { return $null }
}

function Get-InputClockTickDelta([uint32]$To, [uint32]$From) {
    return [uint32](([int64]$To - [int64]$From + 4294967296) % 4294967296)
}

<#
The pure decision. -Clock is the parsed file (or $null); the rest are live
readings. Returns:
  State        running | stale | absent  (only 'running' can discount anything)
  Tick         the last input a PERSON made: -LastInputTick unless the clock
               labelled that very tick machine input, then its lastHumanTick
  Machine      true when -LastInputTick was machine input
  MachineAgo   seconds since the clock last saw machine input (-1 = never)
  MachineCount, Shape   for the record, so a reader can say what was ignored
#>
function Resolve-HumanInputTick {
    param($Clock, [uint32]$LastInputTick, [uint32]$NowTick, [datetime]$NowUtc,
          [int]$SlackMs = 100, [int]$MaxHeartbeatSeconds = 60, [int]$ClockSkewMs = 5000)
    $r = [pscustomobject]@{ State = 'absent'; Tick = $LastInputTick; Machine = $false; MachineAgo = -1; MachineCount = 0; Shape = '' }
    if ($null -eq $Clock) { return $r }
    try {
        $hbTick = [uint32]$Clock.heartbeatTick
        $hbRaw = $Clock.heartbeatUtc
        $hbUtc = if ($hbRaw -is [datetime]) { $hbRaw.ToUniversalTime() } else { [datetime]::Parse([string]$hbRaw, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::RoundtripKind).ToUniversalTime() }
        $human = [uint32]$Clock.lastHumanTick
        $machine = [uint32]$Clock.lastMachineTick
        $r.MachineCount = [int64]$Clock.machineCount
        $r.Shape = [string]$Clock.shape
    } catch { return $r }
    $r.State = 'stale'
    $wallAge = ($NowUtc.ToUniversalTime() - $hbUtc).TotalMilliseconds
    if ($wallAge -lt -$ClockSkewMs -or $wallAge -gt $MaxHeartbeatSeconds * 1000.0) { return $r }
    # The tick and wall clocks must agree on the heartbeat's age, or the tick
    # counter restarted (a reboot) and every tick in the file is meaningless.
    if ([math]::Abs((Get-InputClockTickDelta $NowTick $hbTick) - $wallAge) -gt $ClockSkewMs) { return $r }
    $r.State = 'running'
    if ($machine -ne 0) { $r.MachineAgo = (Get-InputClockTickDelta $NowTick $machine) / 1000.0 }
    if ($LastInputTick -eq 0 -or $machine -eq 0) { return $r }
    $near = Get-InputClockTickDelta $LastInputTick $machine
    $isMachine = ($near -le $SlackMs -or $near -ge (4294967296 - $SlackMs))
    # A person at the same instant wins: only a strictly earlier human tick
    # (beyond the slack, and not "after" by wraparound) is discounted to.
    $humanGap = Get-InputClockTickDelta $LastInputTick $human
    if ($isMachine -and $humanGap -gt $SlackMs -and $humanGap -lt 2147483648) {
        $r.Tick = $human
        $r.Machine = $true
    }
    return $r
}

# The live reading: GetLastInputInfo's tick, corrected by the clock.
function Get-HumanInputTick {
    param([uint32]$LastInputTick, [uint32]$NowTick)
    return (Resolve-HumanInputTick -Clock (Read-InputClock) -LastInputTick $LastInputTick -NowTick $NowTick -NowUtc ([datetime]::UtcNow))
}
