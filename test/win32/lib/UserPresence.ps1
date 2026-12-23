# UserPresence (T1794) - is a person using this box right now?
#
# THE DEFECT THIS EXISTS FOR. The declared input-desktop exceptions in
# lib\TestDesktop.ps1 (translucent-window, background-blur, rdp-session, ...)
# can only run on the user's real screen. `Assert-TestDesktopCapability
# -Interactive` asked whether that screen COULD be used and never whether
# somebody WAS using it. On 2026-09-27 two of them ran over the user's
# fullscreen game: their windows drew on top of it, took its keystrokes, and
# the captures measured the game instead of the terminal. A run that disrupts
# the user and measures the wrong thing is worse than no run.
#
# So before anything is started on the input desktop, a script asks this
# predicate, and when somebody is present it SKIPS with the reason named. It
# never waits for the user to leave and never fails: the user being at their
# own machine is not a defect.
#
# THE SIGNALS (any one means present):
#
#   recent input     GetLastInputInfo: keyboard or mouse input within the last
#                    GHOZTTY_TEST_PRESENCE_IDLE_SECONDS (default 300). It does
#                    NOT see a gamepad, which is why the next two exist.
#                    It DOES see a program's zero-distance keep-awake nudge
#                    (Unreal Editor, every 50 s), so lib\InputClock.ps1 labels
#                    those ticks and they are discounted (T4567); a present
#                    verdict on input with no running clock is `Unverified`.
#   busy shell state SHQueryUserNotificationState - the shell's own "do not
#                    disturb this user" answer: a fullscreen app (BUSY), an
#                    exclusive Direct3D game (RUNNING_D3D_FULL_SCREEN),
#                    presentation mode, or a fullscreen store app (APP).
#   fullscreen fg    The foreground window covers its whole monitor and is not
#                    the desktop shell. A borderless-windowed game reports none
#                    of the shell states above, and this catches it.
#
# A foreground window owned by a process from THIS repo (a zig-out test build
# left maximized by an earlier script) is not a person, so it does not count
# for the two fullscreen signals. Exclusive D3D and presentation mode still do.
#
# THE DEMONSTRATION THAT IT CAN FIRE, AND THE CONTROL THAT IT DOES NOT ALWAYS.
# `GHOZTTY_TEST_FORCE_USER_PRESENCE=present|absent` overrides the probe.
# `present` drives the skip path without needing a person or a fullscreen
# window; `absent` is the negative control that shows the gate is not a blanket
# skip. test-desktop-harness.ps1's presence section is the only thing that
# may set it. `Resolve-UserPresence` is the pure decision, so every signal is
# exercised against constructed inputs there too, without touching the screen.
#
# Deliberately sets no StrictMode: dot-sourced INTO suite scripts.

if (-not ('GhozttyUserPresence' -as [type])) {
Add-Type @'
using System;
using System.Runtime.InteropServices;
using System.Text;

public class GhozttyUserPresence {
    [StructLayout(LayoutKind.Sequential)]
    struct LASTINPUTINFO { public uint cbSize; public uint dwTime; }
    [StructLayout(LayoutKind.Sequential)]
    public struct RECT { public int Left, Top, Right, Bottom; }
    [StructLayout(LayoutKind.Sequential)]
    struct MONITORINFO { public uint cbSize; public RECT rcMonitor; public RECT rcWork; public uint dwFlags; }

    [DllImport("user32.dll")] static extern bool GetLastInputInfo(ref LASTINPUTINFO lii);
    [DllImport("kernel32.dll")] static extern uint GetTickCount();
    [DllImport("user32.dll")] static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] static extern bool GetWindowRect(IntPtr h, out RECT r);
    [DllImport("user32.dll")] static extern IntPtr MonitorFromWindow(IntPtr h, uint flags);
    [DllImport("user32.dll")] static extern bool GetMonitorInfo(IntPtr m, ref MONITORINFO mi);
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetClassName(IntPtr h, StringBuilder sb, int max);
    [DllImport("shell32.dll")] static extern int SHQueryUserNotificationState(out int state);

    // Milliseconds since the last keyboard/mouse input in this session.
    // Unsigned subtraction, so the 49.7-day tick wrap reads correctly.
    public static long IdleMs() {
        LASTINPUTINFO lii = new LASTINPUTINFO();
        lii.cbSize = (uint)Marshal.SizeOf(typeof(LASTINPUTINFO));
        if (!GetLastInputInfo(ref lii)) return -1;
        return (long)unchecked(GetTickCount() - lii.dwTime);
    }

    // GetLastInputInfo's tick (0 when the call fails) and the tick now (T2633).
    public static uint LastInputTick() {
        LASTINPUTINFO lii = new LASTINPUTINFO();
        lii.cbSize = (uint)Marshal.SizeOf(typeof(LASTINPUTINFO));
        return GetLastInputInfo(ref lii) ? lii.dwTime : 0;
    }
    public static uint TickNow() { return GetTickCount(); }

    // QUERY_USER_NOTIFICATION_STATE, or 0 when the call fails.
    public static int NotificationState() {
        int s;
        return SHQueryUserNotificationState(out s) == 0 ? s : 0;
    }

    public static IntPtr Foreground() { return GetForegroundWindow(); }

    public static uint WindowPid(IntPtr h) { uint pid; GetWindowThreadProcessId(h, out pid); return pid; }

    public static string WindowClass(IntPtr h) {
        StringBuilder sb = new StringBuilder(256);
        GetClassName(h, sb, sb.Capacity);
        return sb.ToString();
    }

    // Does the window cover the whole of the monitor it is on?
    public static bool CoversMonitor(IntPtr h) {
        RECT r;
        if (h == IntPtr.Zero || !GetWindowRect(h, out r)) return false;
        IntPtr mon = MonitorFromWindow(h, 2 /* MONITOR_DEFAULTTONEAREST */);
        MONITORINFO mi = new MONITORINFO();
        mi.cbSize = (uint)Marshal.SizeOf(typeof(MONITORINFO));
        if (mon == IntPtr.Zero || !GetMonitorInfo(mon, ref mi)) return false;
        return r.Left <= mi.rcMonitor.Left && r.Top <= mi.rcMonitor.Top &&
               r.Right >= mi.rcMonitor.Right && r.Bottom >= mi.rcMonitor.Bottom;
    }

    // GUID_CONSOLE_DISPLAY_STATE (T2645): 0 off, 1 on, 2 dimmed, -1 unknown.
    // Subscribing delivers the current value at once on a pool thread, so no
    // window or message loop is needed.
    [StructLayout(LayoutKind.Sequential)]
    struct SubscribeParams { public PowerCallback Fn; public IntPtr Context; }
    public delegate uint PowerCallback(IntPtr context, uint type, IntPtr setting);
    [DllImport("powrprof.dll")] static extern uint PowerSettingRegisterNotification(ref Guid g, uint flags, ref SubscribeParams p, out IntPtr h);
    [DllImport("powrprof.dll")] static extern uint PowerSettingUnregisterNotification(IntPtr h);

    public static int DisplayState(int timeoutMs) {
        int state = -1;
        System.Threading.ManualResetEvent got = new System.Threading.ManualResetEvent(false);
        PowerCallback fn = delegate(IntPtr ctx, uint type, IntPtr setting) {
            // PBT_POWERSETTINGCHANGE; POWERBROADCAST_SETTING = GUID(16), DataLength(4), Data
            if (type == 0x8013 && setting != IntPtr.Zero) {
                state = Marshal.ReadInt32(setting, 20);
                got.Set();
            }
            return 0;
        };
        Guid g = new Guid("6fe69556-704a-47a0-8f24-c28d936fda47");
        SubscribeParams p = new SubscribeParams();
        p.Fn = fn; p.Context = IntPtr.Zero;
        IntPtr h;
        if (PowerSettingRegisterNotification(ref g, 2 /* DEVICE_NOTIFY_CALLBACK */, ref p, out h) != 0) return -1;
        got.WaitOne(timeoutMs);
        PowerSettingUnregisterNotification(h);
        GC.KeepAlive(fn);
        return state;
    }
}
'@
}

# T4567: GetLastInputInfo counts a program's zero-distance keep-awake nudge as
# a person; the input clock labels those ticks so they can be discounted.
. (Join-Path $PSScriptRoot 'InputClock.ps1')

# Window classes that cover a monitor without being an app in use: the
# desktop itself and the taskbar.
$script:GhozttyPresenceShellClasses = @('Progman', 'WorkerW', 'Shell_TrayWnd', 'Shell_SecondaryTrayWnd')

function Get-UserPresenceIdleThreshold {
    $raw = $env:GHOZTTY_TEST_PRESENCE_IDLE_SECONDS
    $n = 0
    if ($raw -and [int]::TryParse($raw, [ref]$n) -and $n -ge 0) { return $n }
    return 300
}

<#
The pure decision. Every input is a plain value, so the harness can construct
each case without a person, a game, or a window.

  -IdleSeconds        seconds since the last input (negative = unknown)
  -IdleThreshold      input newer than this many seconds means present
  -NotificationState  SHQueryUserNotificationState value (0 = unknown)
  -ForegroundFullscreen  the foreground window covers its monitor and is not the shell
  -ForegroundOurs     the foreground window belongs to a process from this repo

Returns { Present, Reason }.
#>
function Resolve-UserPresence {
    param(
        [double]$IdleSeconds = -1,
        [int]$IdleThreshold = 300,
        [int]$NotificationState = 0,
        [bool]$ForegroundFullscreen = $false,
        [bool]$ForegroundOurs = $false,
        [string]$ForegroundDescription = ''
    )
    # Signal (T4567) names which signal decided: session | shell | fullscreen | input | none.
    $mk = { param($p, $r, $s) [pscustomobject]@{ Present = $p; Reason = $r; Signal = $s } }

    # Exclusive D3D and presentation mode are about the session, not one
    # window, so they count even when our own window is in front.
    switch ($NotificationState) {
        3 { return & $mk $true 'a fullscreen Direct3D app (a game) owns the display' 'session' }
        4 { return & $mk $true 'the box is in presentation mode' 'session' }
    }
    if (-not $ForegroundOurs) {
        switch ($NotificationState) {
            2 { return & $mk $true 'the shell reports a fullscreen app in use' 'shell' }
            7 { return & $mk $true 'the shell reports a fullscreen store app in use' 'shell' }
        }
        if ($ForegroundFullscreen) {
            $what = if ($ForegroundDescription) { " ($ForegroundDescription)" } else { '' }
            return & $mk $true "the foreground window covers its whole monitor$what" 'fullscreen'
        }
    }
    if ($IdleSeconds -ge 0 -and $IdleSeconds -lt $IdleThreshold) {
        return & $mk $true ("keyboard/mouse input {0:N0}s ago (threshold {1}s)" -f $IdleSeconds, $IdleThreshold) 'input'
    }
    $idleText = if ($IdleSeconds -ge 0) { '{0:N0}s' -f $IdleSeconds } else { 'unknown' }
    return & $mk $false "no recent input (idle $idleText), no fullscreen app in the foreground" 'none'
}

# The repo root, so a test build in the foreground is recognised as ours.
$script:GhozttyPresenceRepo = Split-Path (Split-Path (Split-Path $PSScriptRoot -Parent) -Parent) -Parent

<#
Probe the box and decide. Honours GHOZTTY_TEST_FORCE_USER_PRESENCE.
-IdleSecondsOverride replaces the GetLastInputInfo reading (every other signal
is still probed): for a caller that knows the most recent input was its own
injected input (lib\FrameLabDriver.ps1, T2395), which GetLastInputInfo counts.
-CarryOwnInput does the same from the own-input ledger a previous test
PROCESS left (Save-OwnInputLedger, below): when the session's last input is
that run's own injected input, the idle is the time since the last person.
Returns { Present, Reason, Forced }.
#>
function Get-UserPresence {
    param([double]$IdleSecondsOverride = -1, [switch]$CarryOwnInput)
    $forced = $env:GHOZTTY_TEST_FORCE_USER_PRESENCE
    if ($forced -eq 'present') {
        return [pscustomobject]@{ Present = $true; Reason = 'forced present by GHOZTTY_TEST_FORCE_USER_PRESENCE'; Forced = $true }
    }
    if ($forced -eq 'absent') {
        return [pscustomobject]@{ Present = $false; Reason = 'forced absent by GHOZTTY_TEST_FORCE_USER_PRESENCE'; Forced = $true }
    }

    # T4567: the last input a PERSON made. Equal to GetLastInputInfo's unless
    # the input clock labelled that very tick a program's zero-distance nudge.
    $glii = [GhozttyUserPresence]::LastInputTick()
    $nowTick = [GhozttyUserPresence]::TickNow()
    $hc = Get-HumanInputTick -LastInputTick $glii -NowTick $nowTick
    $idle = if ($glii -ne 0) { (Get-TickDelta $nowTick $hc.Tick) / 1000.0 } else { -1 }
    if ($IdleSecondsOverride -ge 0) { $idle = $IdleSecondsOverride }
    $carried = $false
    if ($CarryOwnInput -and $IdleSecondsOverride -lt 0) {
        $c = Get-CarriedHumanIdle -LastInputTick $hc.Tick
        if ($c -ge 0) { $idle = $c; $carried = $true }
    }
    $quns = [GhozttyUserPresence]::NotificationState()

    $fg = [GhozttyUserPresence]::Foreground()
    $full = $false; $ours = $false; $desc = ''
    if ($fg -ne [IntPtr]::Zero) {
        $cls = [GhozttyUserPresence]::WindowClass($fg)
        $fgPid = [GhozttyUserPresence]::WindowPid($fg)
        $path = $null; $name = ''
        try {
            $proc = Get-Process -Id $fgPid -ErrorAction Stop
            $name = $proc.ProcessName
            $path = $proc.Path
        } catch { }
        if ($path -and $script:GhozttyPresenceRepo -and
            $path.StartsWith($script:GhozttyPresenceRepo, [StringComparison]::OrdinalIgnoreCase)) {
            $ours = $true
        }
        if ($script:GhozttyPresenceShellClasses -notcontains $cls) {
            $full = [GhozttyUserPresence]::CoversMonitor($fg)
        }
        $desc = "$name, class $cls"
    }

    $r = Resolve-UserPresence -IdleSeconds $idle -IdleThreshold (Get-UserPresenceIdleThreshold) `
        -NotificationState $quns -ForegroundFullscreen $full -ForegroundOurs $ours -ForegroundDescription $desc
    $reason = $(if ($carried) { "$($r.Reason) (the last input was a previous test run's own injected input)" } else { $r.Reason })
    # The record names what was ignored, so a night's line says why (T4567).
    $machineInput = ''
    if ($hc.Machine) {
        $machineInput = "{0}, {1:N0}s ago ({2} since the input clock started)" -f $hc.Shape, $hc.MachineAgo, $hc.MachineCount
        $reason = "$reason; ignored machine input: $machineInput"
    }
    # Present on the input signal alone, with no running clock to tell a
    # program's nudge from a person: the verdict may be a program (T4567).
    $unverified = ($r.Present -and $r.Signal -eq 'input' -and $IdleSecondsOverride -lt 0 -and -not $carried -and $hc.State -ne 'running')
    if ($unverified) { $reason = "$reason; the input clock is $($hc.State), so a program's input cannot be told from a person" }
    return [pscustomobject]@{ Present = $r.Present; Reason = $reason; Forced = $false; Signal = $r.Signal; Clock = $hc.State; MachineInput = $machineInput; Unverified = $unverified }
}

# ---- the own-input ledger (T2633) --------------------------------------------
#
# GetLastInputInfo counts injected input. A -Live script that drags the real
# pointer leaves the session's "last input" at its own drag, so the NEXT run -
# another process, seconds later - read "input 66s ago" and SKIP ALLed for five
# minutes with nobody at the box. FrameLabDriver solved this within one process
# (T2395); the ledger carries the same knowledge across processes:
#
#   Start-OwnInputClock   at the start of a run, before it sends anything:
#                         remembers when a PERSON last touched the box.
#   Save-OwnInputLedger   right after the run's own input ends: writes
#                         { ownTick, humanTick, writtenTick, writtenUtc }.
#   Get-UserPresence -CarryOwnInput
#                         when the last input is no later than ownTick, the
#                         idle is the time since humanTick - since the person.
#
# Input after ownTick is a person, and the ledger is ignored. So is a ledger
# older than 30 minutes or one whose tick and wall clocks disagree (a reboot
# reset the tick). GHOZTTY_TEST_OWN_INPUT_LEDGER moves the file (the harness).

function Get-OwnInputLedgerPath {
    if ($env:GHOZTTY_TEST_OWN_INPUT_LEDGER) { return $env:GHOZTTY_TEST_OWN_INPUT_LEDGER }
    return (Join-Path ([IO.Path]::GetTempPath()) 'ghoztty-own-input-ledger.json')
}

function Get-TickDelta([uint32]$To, [uint32]$From) {
    return [uint32](([int64]$To - [int64]$From + 4294967296) % 4294967296)
}

<#
The pure decision: seconds since a person last touched the box, carried
through the ledger, or -1 when the ledger does not apply. -Ledger is the parsed
file (or $null), the rest are the live readings.
#>
function Resolve-CarriedHumanIdle {
    param($Ledger, [uint32]$LastInputTick, [uint32]$NowTick, [datetime]$NowUtc,
          [int]$SlackMs = 250, [int]$MaxAgeSeconds = 1800, [int]$ClockSkewMs = 5000)
    if ($null -eq $Ledger -or $LastInputTick -eq 0) { return -1 }
    try {
        $own = [uint32]$Ledger.ownTick; $human = [uint32]$Ledger.humanTick; $wt = [uint32]$Ledger.writtenTick
        $wu = [datetime]::Parse([string]$Ledger.writtenUtc, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::RoundtripKind).ToUniversalTime()
    } catch { return -1 }
    if ($own -eq 0) { return -1 }
    $wallAge = ($NowUtc.ToUniversalTime() - $wu).TotalMilliseconds
    if ($wallAge -lt 0 -or $wallAge -gt $MaxAgeSeconds * 1000.0) { return -1 }
    if ([math]::Abs((Get-TickDelta $NowTick $wt) - $wallAge) -gt $ClockSkewMs) { return -1 }
    # Own when the last input is no later than ownTick + slack; a difference past
    # half the range is "before", not "4 billion ms after".
    $after = Get-TickDelta $LastInputTick $own
    if (-not ($after -le $SlackMs -or $after -ge 2147483648)) { return -1 }
    return (Get-TickDelta $NowTick $human) / 1000.0
}

function Read-OwnInputLedger {
    $path = Get-OwnInputLedgerPath
    if (-not (Test-Path -LiteralPath $path)) { return $null }
    try { return (Get-Content -LiteralPath $path -Raw -ErrorAction Stop | ConvertFrom-Json) } catch { return $null }
}

# -LastInputTick defaults to the input clock's human tick (T4567), so a
# program's nudge after a run's own input does not void the ledger.
function Get-CarriedHumanIdle {
    param([uint32]$LastInputTick = 0)
    $now = [GhozttyUserPresence]::TickNow()
    if ($LastInputTick -eq 0) { $LastInputTick = (Get-HumanInputTick -LastInputTick ([GhozttyUserPresence]::LastInputTick()) -NowTick $now).Tick }
    return (Resolve-CarriedHumanIdle -Ledger (Read-OwnInputLedger) -LastInputTick $LastInputTick `
        -NowTick $now -NowUtc ([datetime]::UtcNow))
}

$script:OwnInputHumanTick = $null

# Call at the start of a run, before it sends any input of its own.
function Start-OwnInputClock {
    $idle = Get-CarriedHumanIdle
    if ($idle -lt 0) {
        $g = [GhozttyUserPresence]::LastInputTick(); $n = [GhozttyUserPresence]::TickNow()
        $idle = $(if ($g -ne 0) { (Get-TickDelta $n (Get-HumanInputTick -LastInputTick $g -NowTick $n).Tick) / 1000.0 } else { -1 })
    }
    if ($idle -lt 0) { $script:OwnInputHumanTick = $null; return }
    $script:OwnInputHumanTick = [uint32](([int64][GhozttyUserPresence]::TickNow() - [int64][math]::Round($idle * 1000) + 4294967296) % 4294967296)
}

# Call right after the run's own input ends. A no-op without Start-OwnInputClock.
function Save-OwnInputLedger {
    if ($null -eq $script:OwnInputHumanTick) { return }
    $l = [ordered]@{
        ownTick = [GhozttyUserPresence]::LastInputTick(); humanTick = $script:OwnInputHumanTick
        writtenTick = [GhozttyUserPresence]::TickNow(); writtenUtc = [datetime]::UtcNow.ToString('o')
    }
    try { [IO.File]::WriteAllText((Get-OwnInputLedgerPath), ($l | ConvertTo-Json)) } catch { }
}

<#
Is the display lit? (T2645) 'on', 'off', 'dimmed' or 'unknown'. Separate from
presence on purpose: a display asleep after hours idle still means nobody is
here, but nothing on it presents (DWM reports every present OCCLUDED), so a
live capture run on it photographs black and proves nothing. A task parked
for "the display lit" waits on this as well as on Get-UserPresence.
Honours GHOZTTY_TEST_FORCE_DISPLAY_STATE=on|off|dimmed.
#>
function Get-DisplayState {
    $forced = $env:GHOZTTY_TEST_FORCE_DISPLAY_STATE
    if ($forced -in @('on', 'off', 'dimmed')) { return $forced }
    $s = -1
    try { $s = [GhozttyUserPresence]::DisplayState(1000) } catch { }
    switch ($s) { 0 { 'off' } 1 { 'on' } 2 { 'dimmed' } default { 'unknown' } }
}

<#
The gate. Call it before ANYTHING is started on the input desktop. Silent
when nobody is present; otherwise prints the suite's SKIP ALL shape (scored
as a skip by scripts\suite-run.ps1) and exits 0.
#>
function Assert-UserAbsent {
    param([switch]$CarryOwnInput)
    $p = Get-UserPresence -CarryOwnInput:$CarryOwnInput
    if ($p.Present) {
        Write-Host "SKIP ALL: user-absent is not available here - somebody is using this box: $($p.Reason). Input-desktop tests never run over the user."
        exit 0
    }
}
