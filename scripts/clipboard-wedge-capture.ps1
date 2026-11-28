<#
.SYNOPSIS
Catch the next clipboard wedge in the act: who holds it, and whether the
user's own copy/paste is affected (T2719).

.DESCRIPTION
On 2026-10-27 every OpenClipboard on this box answered ERROR_ACCESS_DENIED (5)
for about 22 hours with no window named as holding it. T2346 taught the tests
to SKIP on that shape (`holder=held_unnamed`) instead of failing, but nobody
could find the holder: none of the seven shapes measured on 2026-11-05
reproduces a refusal with no window named. The only way to learn what it is,
is to look while it is happening.

Three modes:

  probe            classify the clipboard right now and print one line
                   (`CLIPBOARD free|this_process|other_process|held_unnamed|
                   desktop_locked|unknown ...`). Exit 0 always.
  capture          probe; when the verdict is `held_unnamed` (or -Force),
                   write a snapshot JSON to -OutDir. Exit 0 always.
  scan -LogPath X  capture only if log X carries `holder=held_unnamed` - the
                   token the zig clipboard skips print. floor-lane.ps1 runs
                   this over every lane log, so the wedge is captured by the
                   lane that first trips over it. Exit 0 always.

A snapshot holds the open/owner/viewer windows, the sequence number, the input
desktop's name, a USER-PATH probe (an OpenClipboard with a real hidden window,
the same call Notepad's Ctrl+C makes, retried for a second), every process
with its start time, session and parent, and every process holding a
WindowStation handle (the clipboard lives on the window station; read from
NtQuerySystemInformation's handle table, since handle.exe is not on this box).

What it deliberately does NOT do: a real Ctrl+C/Ctrl+V in Notepad. That opens
a window on the user's desktop and focuses it, which go.md forbids. The
user-path probe answers the same question without a window: Notepad's copy is
that exact OpenClipboard(hwnd) call, so if it is refused, theirs is too.

Captures are rate-limited (-MinIntervalMinutes, default 30): a wedge that lasts
22 hours is worth a few dozen snapshots, not one per lane.

Never refuses, never fails a lane: every error is printed and swallowed.

.PARAMETER Mode
probe | capture | scan.

.PARAMETER LogPath
scan: the lane log to read.

.PARAMETER OutDir
Where snapshots go. Default %LOCALAPPDATA%\ghoztty\clipboard-wedge.

.PARAMETER Force
capture: write a snapshot whatever the verdict (a positive control).

.PARAMETER MinIntervalMinutes
Skip a capture when the newest snapshot in -OutDir is younger than this.
0 disables the limit.

.PARAMETER VerdictOverride
TEST ONLY (test\win32\clipboard-wedge-capture.ps1): act as if the probe had
answered this verdict. The wedge cannot be built on purpose, so this is how the
capture and rate-limit paths are exercised. The snapshot records it.

Dot-sourcing the script defines its functions and runs nothing.
#>
[CmdletBinding()]
param(
    [Parameter(Position = 0)]
    [ValidateSet('probe', 'capture', 'scan')]
    [string]$Mode = 'probe',
    [string]$LogPath,
    [string]$OutDir = (Join-Path $env:LOCALAPPDATA 'ghoztty\clipboard-wedge'),
    [switch]$Force,
    [int]$MinIntervalMinutes = 30,
    [string]$VerdictOverride
)

$ErrorActionPreference = 'Stop'

$src = @'
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Text;

public static class GhzClipWedge {
    [DllImport("user32.dll", SetLastError = true)] static extern bool OpenClipboard(IntPtr hwnd);
    [DllImport("user32.dll", SetLastError = true)] static extern bool CloseClipboard();
    [DllImport("user32.dll")] static extern IntPtr GetOpenClipboardWindow();
    [DllImport("user32.dll")] static extern IntPtr GetClipboardOwner();
    [DllImport("user32.dll")] static extern IntPtr GetClipboardViewer();
    [DllImport("user32.dll")] static extern uint GetClipboardSequenceNumber();
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr hwnd, out uint pid);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetClassNameW(IntPtr hwnd, StringBuilder sb, int n);
    [DllImport("user32.dll", SetLastError = true)] static extern IntPtr OpenInputDesktop(uint flags, bool inherit, uint access);
    [DllImport("user32.dll")] static extern bool CloseDesktop(IntPtr h);
    [DllImport("user32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
    static extern bool GetUserObjectInformationW(IntPtr h, int index, StringBuilder buf, int len, out int needed);
    [DllImport("user32.dll")] public static extern IntPtr GetProcessWindowStation();
    [DllImport("user32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
    static extern IntPtr CreateWindowExW(uint ex, string cls, string name, uint style, int x, int y, int w, int h,
        IntPtr parent, IntPtr menu, IntPtr inst, IntPtr param);
    [DllImport("user32.dll")] static extern bool DestroyWindow(IntPtr hwnd);
    [DllImport("ntdll.dll")] static extern int NtQuerySystemInformation(int cls, IntPtr buf, int len, out int ret);
    [DllImport("kernel32.dll")] static extern uint GetCurrentProcessId();

    const uint DESKTOP_READOBJECTS = 0x0001;
    const int UOI_NAME = 2;
    static readonly IntPtr HWND_MESSAGE = new IntPtr(-3);

    public class Window { public long Hwnd; public uint Pid; public string Class; }
    public class Probe {
        public bool OpenOk; public int LastError; public string InputDesktop; public int InputDesktopError;
        public Window Open; public Window Owner; public Window Viewer; public uint Sequence;
    }

    static Window Describe(IntPtr h) {
        if (h == IntPtr.Zero) return null;
        uint pid; GetWindowThreadProcessId(h, out pid);
        var sb = new StringBuilder(256); GetClassNameW(h, sb, sb.Capacity);
        return new Window { Hwnd = h.ToInt64(), Pid = pid, Class = sb.ToString() };
    }

    public static string InputDesktopName(out int err) {
        err = 0;
        IntPtr d = OpenInputDesktop(0, false, DESKTOP_READOBJECTS);
        if (d == IntPtr.Zero) { err = Marshal.GetLastWin32Error(); return null; }
        try {
            var sb = new StringBuilder(128); int n;
            return GetUserObjectInformationW(d, UOI_NAME, sb, sb.Capacity * 2, out n) ? sb.ToString() : null;
        } finally { CloseDesktop(d); }
    }

    // The same probe clipboard_open.holder() makes: who is named, then one
    // open with no window (which excludes nobody, so it never blocks anyone).
    public static Probe Run() {
        var p = new Probe();
        p.Open = Describe(GetOpenClipboardWindow());
        p.Owner = Describe(GetClipboardOwner());
        p.Viewer = Describe(GetClipboardViewer());
        p.Sequence = GetClipboardSequenceNumber();
        if (p.Open == null) {
            p.OpenOk = OpenClipboard(IntPtr.Zero);
            p.LastError = p.OpenOk ? 0 : Marshal.GetLastWin32Error();
            if (p.OpenOk) CloseClipboard();
        }
        int e; p.InputDesktop = InputDesktopName(out e); p.InputDesktopError = e;
        return p;
    }

    // The user's path: an OpenClipboard with a REAL window, the call a
    // Ctrl+C in Notepad makes. A message-only window, so nothing is shown.
    public static int[] UserPath(int attempts, int sleepMs) {
        IntPtr w = CreateWindowExW(0, "STATIC", "ghoztty-clip-wedge", 0, 0, 0, 0, 0, HWND_MESSAGE, IntPtr.Zero, IntPtr.Zero, IntPtr.Zero);
        var errs = new List<int>();
        try {
            for (int i = 0; i < attempts; i++) {
                if (OpenClipboard(w)) { CloseClipboard(); errs.Add(0); break; }
                errs.Add(Marshal.GetLastWin32Error());
                System.Threading.Thread.Sleep(sleepMs);
            }
        } finally { if (w != IntPtr.Zero) DestroyWindow(w); }
        return errs.ToArray();
    }

    // Every process holding a handle of the WindowStation type. The type index
    // is learned from this process's own window-station handle, so no object
    // names have to be queried (that needs handle duplication and can hang).
    // Returns pid -> count; typeIndex is -1 when our own handle was not found.
    public static Dictionary<uint, int> WinstaHolders(out int typeIndex, out int status) {
        typeIndex = -1; status = 0;
        var result = new Dictionary<uint, int>();
        long mine = GetProcessWindowStation().ToInt64();
        uint me = GetCurrentProcessId();
        int len = 1 << 22; IntPtr buf = IntPtr.Zero;
        try {
            for (int i = 0; i < 8; i++) {
                buf = Marshal.AllocHGlobal(len); int ret;
                status = NtQuerySystemInformation(64, buf, len, out ret); // SystemExtendedHandleInformation
                if (status == unchecked((int)0xC0000004)) { Marshal.FreeHGlobal(buf); buf = IntPtr.Zero; len = Math.Max(len * 2, ret + 65536); continue; }
                break;
            }
            if (buf == IntPtr.Zero || status != 0) return result;
            long count = Marshal.ReadIntPtr(buf).ToInt64();
            int entry = IntPtr.Size == 8 ? 40 : 28;
            int head = IntPtr.Size * 2;
            // SYSTEM_HANDLE_TABLE_ENTRY_INFO_EX: Object, UniqueProcessId, HandleValue,
            // GrantedAccess(u32), CreatorBackTraceIndex(u16), ObjectTypeIndex(u16), HandleAttributes(u32), Reserved(u32)
            int ps = IntPtr.Size;
            for (long k = 0; k < count && typeIndex < 0; k++) {
                IntPtr e = new IntPtr(buf.ToInt64() + head + k * entry);
                if ((uint)Marshal.ReadIntPtr(e, ps).ToInt64() != me) continue;
                if (Marshal.ReadIntPtr(e, ps * 2).ToInt64() != mine) continue;
                typeIndex = (ushort)Marshal.ReadInt16(e, ps * 3 + 6);
            }
            if (typeIndex < 0) return result;
            for (long k = 0; k < count; k++) {
                IntPtr e = new IntPtr(buf.ToInt64() + head + k * entry);
                if ((ushort)Marshal.ReadInt16(e, ps * 3 + 6) != typeIndex) continue;
                uint pid = (uint)Marshal.ReadIntPtr(e, ps).ToInt64();
                int c; result.TryGetValue(pid, out c); result[pid] = c + 1;
            }
            return result;
        } finally { if (buf != IntPtr.Zero) Marshal.FreeHGlobal(buf); }
    }
}
'@

function Initialize-ClipWedge {
    if (-not ('GhzClipWedge' -as [type])) { Add-Type -TypeDefinition $src -Language CSharp }
}

# The same verdict as clipboard_open.classifyWindowless + isLockedInputDesktop.
function Get-ClipboardVerdict {
    param($Probe)
    if ($Probe.Open) {
        if ($Probe.Open.Pid -eq 0) { return 'unknown' }
        if ($Probe.Open.Pid -eq $PID) { return 'this_process' }
        return 'other_process'
    }
    if ($Probe.OpenOk) { return 'free' }
    if ($Probe.LastError -ne 5) { return 'unknown' }
    $locked = if ($null -eq $Probe.InputDesktop) { $Probe.InputDesktopError -eq 5 } else { $Probe.InputDesktop -ieq 'Winlogon' }
    if ($locked) { return 'desktop_locked' }
    return 'held_unnamed'
}

function Format-Window { param($W) if (-not $W) { return 'none' } ; "0x{0:X} pid={1} class={2}" -f $W.Hwnd, $W.Pid, $W.Class }

function Get-ProbeLine {
    param($Probe, [string]$Verdict)
    "CLIPBOARD $Verdict (open_ok=$($Probe.OpenOk) last_error=$($Probe.LastError) open_window=$(Format-Window $Probe.Open) owner=$(Format-Window $Probe.Owner) input_desktop=$(if ($Probe.InputDesktop) { $Probe.InputDesktop } else { "unreadable($($Probe.InputDesktopError))" }) seq=$($Probe.Sequence))"
}

function Save-Snapshot {
    param($Probe, [string]$Verdict, [string]$Trigger)
    $userPath = @([GhzClipWedge]::UserPath(5, 250))
    $typeIndex = 0; $status = 0
    $holders = [GhzClipWedge]::WinstaHolders([ref]$typeIndex, [ref]$status)
    $procs = @(Get-CimInstance Win32_Process -OperationTimeoutSec 20 -ErrorAction SilentlyContinue |
        Select-Object ProcessId, ParentProcessId, Name, SessionId, CreationDate, ExecutablePath |
        Sort-Object CreationDate -Descending)
    $byPid = @{}; foreach ($p in $procs) { $byPid[[uint32]$p.ProcessId] = $p }
    $winsta = @(foreach ($k in $holders.Keys) {
        $p = $byPid[[uint32]$k]
        [ordered]@{ pid = $k; handles = $holders[$k]; name = $(if ($p) { $p.Name } else { $null }); session = $(if ($p) { $p.SessionId } else { $null }) }
    }) | Sort-Object { $_.pid }
    $mySession = (Get-Process -Id $PID).SessionId
    $snap = [ordered]@{
        at              = (Get-Date).ToString('o')
        trigger         = $Trigger
        verdict         = $Verdict
        probe           = $Probe
        user_path       = [ordered]@{
            attempts     = $userPath
            affected     = (@($userPath | Where-Object { $_ -eq 0 }).Count -eq 0)
            note         = 'OpenClipboard(real hidden window) = the call a Ctrl+C in Notepad makes; no real keystrokes (go.md NEVER PULL FOCUS)'
        }
        session         = $mySession
        winsta_type     = $typeIndex
        winsta_status   = ('0x{0:X8}' -f $status)
        winsta_holders  = $winsta
        processes       = @($procs | ForEach-Object {
            [ordered]@{ pid = $_.ProcessId; ppid = $_.ParentProcessId; name = $_.Name; session = $_.SessionId
                started = $(if ($_.CreationDate) { $_.CreationDate.ToString('o') } else { $null }); path = $_.ExecutablePath }
        })
    }
    New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
    $file = Join-Path $OutDir ("wedge-{0}-{1}.json" -f (Get-Date -Format 'yyyyMMdd-HHmmss'), $PID)
    $json = $snap | ConvertTo-Json -Depth 6
    [System.IO.File]::WriteAllText($file, $json, (New-Object System.Text.UTF8Encoding($false)))
    $affected = if ($snap.user_path.affected) { "USER AFFECTED (a real-window open was refused $($userPath.Count)x: $($userPath -join ','))" } else { 'user path ok' }
    Write-Host "CLIPBOARD WEDGE CAPTURED: $file ($affected; $(@($winsta).Count) winsta holders, $($procs.Count) processes)"
    return $file
}

function Test-RateLimited {
    if ($MinIntervalMinutes -le 0 -or -not (Test-Path $OutDir)) { return $false }
    $newest = Get-ChildItem $OutDir -Filter 'wedge-*.json' -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending | Select-Object -First 1
    if (-not $newest) { return $false }
    $age = ((Get-Date) - $newest.LastWriteTime).TotalMinutes
    if ($age -lt $MinIntervalMinutes) {
        Write-Host ("CLIPBOARD WEDGE capture skipped: the newest snapshot ({0}) is {1:N0} min old, under -MinIntervalMinutes {2}" -f $newest.Name, $age, $MinIntervalMinutes)
        return $true
    }
    return $false
}

if ($MyInvocation.InvocationName -eq '.') { return }

try {
    Initialize-ClipWedge
    if ($Mode -eq 'scan') {
        if (-not $LogPath -or -not (Test-Path -LiteralPath $LogPath)) { Write-Host "CLIPBOARD WEDGE scan: no log at '$LogPath'"; exit 0 }
        $hit = Select-String -LiteralPath $LogPath -Pattern 'holder=held_unnamed' -SimpleMatch -List -ErrorAction SilentlyContinue
        if (-not $hit) { exit 0 }
        Write-Host "CLIPBOARD WEDGE seen in $LogPath (line $($hit.LineNumber)): capturing"
    }
    $probe = [GhzClipWedge]::Run()
    $verdict = Get-ClipboardVerdict -Probe $probe
    if ($VerdictOverride) { Write-Host "CLIPBOARD verdict overridden for a test: $verdict -> $VerdictOverride"; $verdict = $VerdictOverride }
    Write-Host (Get-ProbeLine -Probe $probe -Verdict $verdict)
    if ($Mode -eq 'probe') { exit 0 }
    $want = $Force -or $verdict -eq 'held_unnamed'
    if (-not $want) {
        Write-Host "CLIPBOARD WEDGE not captured: the verdict is '$verdict' now (only held_unnamed is the unexplained wedge; -Force captures anyway)"
        exit 0
    }
    if (-not $Force -and (Test-RateLimited)) { exit 0 }
    $trigger = if ($Mode -eq 'scan') { "scan:$LogPath" } elseif ($Force) { 'capture -Force' } else { 'capture' }
    if ($VerdictOverride) { $trigger += " (verdict override: $VerdictOverride)" }
    $null = Save-Snapshot -Probe $probe -Verdict $verdict -Trigger $trigger
} catch {
    Write-Host "CLIPBOARD WEDGE capture error (ignored): $($_.Exception.Message)"
}
exit 0
