# T4117 acceptance (T4088 step 1): the side-by-side install's stable launcher.
#
# The launcher is installed at <root>\ghoztty.exe, ghoztty.com and
# ghoztty-agent.exe and runs <root>\app-<v>\<its own name>, where <v> is what
# <root>\current.json names, or the newest app-* folder holding that name
# when current.json is missing, garbled or stale. An update will write a new
# app-<v> folder and flip current.json; nothing a shortcut, the URL handler,
# the Run entry or PATH points at ever changes.
#
# Covers, against a sandbox root under %TEMP% (never an install location):
#   1. The two launcher images exist and their PE subsystems are right for
#      the build mode (the .com is always console).
#   2. Folder choice: current.json wins (including the rollback shape, an
#      OLDER folder); a BOM-prefixed current.json still reads; a missing,
#      garbled, or path-traversing current.json, or one naming a folder that
#      is gone or half-extracted, falls back to the newest RUNNABLE folder,
#      ordered numerically (1.0.10 above 1.0.9).
#   3. The command line arrives byte for byte: the fake app is a cmd.exe copy
#      that echoes %CMDCMDLINE%, so its output IS the command line the child
#      received - target path and tail.
#   4. The exit code is the child's, under both product names (.com and the
#      GUI-named .exe), and stdout/stderr redirection reaches the child.
#   5. No runnable version: a distinct exit code (0x4C41) and a message on
#      stderr that names the root, instead of a silent nothing.
#   6. The real thing: ghoztty.com +version through the launcher prints what
#      the build prints directly, exit 0.
#   7. Ctrl+C (T4156). A compiled driver runs in its OWN windowless console
#      (so the event can never reach this runner or a sweep beside it),
#      clears any inherited ignore-^C flag, starts the launcher, and sends
#      CTRL_C_EVENT to every process on that console:
#      a. a child that only waits dies of it, and the launcher returns
#         STATUS_CONTROL_C_EXIT; the child's own ConsoleFlags (read from its
#         PEB) show no inherited ignore flag - the launcher installs a
#         handler, never SetConsoleCtrlHandler(null, TRUE) (T84);
#      b. negative control: a driver that DOES set the ignore flag before
#         starting the launcher is seen by both checks (the child reads the
#         flag and survives), so a launcher that regressed to the null
#         handler would turn (a) red;
#      c. a child that handles Ctrl+C and exits 42 a moment later: the
#         launcher swallowed its own copy, kept waiting, and returns 42;
#      d. the real CLI: ghoztty.com +list through the launcher, against a
#         fake server that accepts the connection and never answers, ends on
#         Ctrl+C in seconds, not at the 30s IPC timeout.
#
# No window is opened and no instance is started; +version answers without a
# server, and section 7's server is the test's own private pipe. Safe to run
# beside a live session.
#
#   powershell -NoProfile -File test\win32\sbs-launcher.ps1
param(
    [string]$Bin = 'D:\git\ghoztty\zig-out\bin'
)

$ErrorActionPreference = 'Continue'
$script:failures = 0
$script:passes = 0
function Assert($name, $cond) {
    if ($cond) { "  PASS $name"; $script:passes++ } else { "  FAIL $name"; $script:failures++ }
}
. (Join-Path $PSScriptRoot 'lib\TestScore.ps1')

$Exe = Join-Path $Bin 'ghoztty.exe'
$Com = Join-Path $Bin 'ghoztty.com'
$LauncherGui = Join-Path $Bin 'ghoztty-launcher.exe'
$LauncherCon = Join-Path $Bin 'ghoztty-launcher.com'

. (Join-Path $PSScriptRoot 'lib\BuildMode.ps1')
Assert-GhozttyIsolatedBuild -Exe $Exe | Out-Null

foreach ($p in @($LauncherGui, $LauncherCon, $Com)) {
    if (-not (Test-Path $p)) {
        "SETUP FAIL: $p not found - build with zig build -Dapp-runtime=win32 -Doptimize=Debug"
        exit 1
    }
}

# +version answers without a server, but claim a private per-PID endpoint
# anyway so no instance (the user's or a test's) could ever answer.
. (Join-Path $PSScriptRoot 'lib\Isolation.ps1')
[void](Set-GhozttyTestIsolation -Tag 't4117sbs')

$root = Join-Path $env:TEMP "ghoztty-sbs-launcher-$PID"
$cmdExe = Join-Path $env:SystemRoot 'System32\cmd.exe'
$launchFailed = 0x4C41

function Get-PeSubsystem($path) {
    $b = [IO.File]::ReadAllBytes($path)
    $lfanew = [BitConverter]::ToUInt32($b, 0x3C)
    return [BitConverter]::ToUInt16($b, $lfanew + 4 + 20 + 68)
}

# Run with an EXACT command-line tail (ProcessStartInfo.Arguments is used
# verbatim), capturing both streams and the exit code.
function Invoke-Exact([string]$File, [string]$Arguments) {
    $psi = New-Object Diagnostics.ProcessStartInfo
    $psi.FileName = $File
    $psi.Arguments = $Arguments
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.CreateNoWindow = $true
    $p = [Diagnostics.Process]::Start($psi)
    $out = $p.StandardOutput.ReadToEndAsync()
    $err = $p.StandardError.ReadToEndAsync()
    if (-not $p.WaitForExit(30000)) {
        try { $p.Kill() } catch {}
        return [pscustomobject]@{ Out = ''; Err = 'TIMEOUT'; Code = -1 }
    }
    $p.WaitForExit()
    return [pscustomobject]@{ Out = $out.Result.TrimEnd("`r", "`n"); Err = $err.Result.TrimEnd("`r", "`n"); Code = $p.ExitCode }
}

function Set-Current([string]$Text, [switch]$Bom) {
    $path = Join-Path $root 'current.json'
    if ($null -eq $Text) { Remove-Item $path -Force -ErrorAction SilentlyContinue; return }
    [IO.File]::WriteAllText($path, $Text, (New-Object Text.UTF8Encoding ([bool]$Bom)))
}

function New-FakeApp([string]$Version, [string]$Name = 'ghoztty.com') {
    $d = Join-Path $root "app-$Version"
    New-Item -ItemType Directory -Force $d | Out-Null
    Copy-Item $cmdExe (Join-Path $d $Name) -Force
}

# Which folder ran, read from the child's own command line.
function Get-RanVersion([string]$Launcher) {
    $r = Invoke-Exact $Launcher '/c echo %CMDCMDLINE%'
    if ($r.Out -match '\\app-([^\\]+)\\[^\\"]+"') { return $Matches[1] }
    return "none(code=$($r.Code) out=$($r.Out) err=$($r.Err))"
}

# Section 7's one image, two roles. "--driver" runs in the windowless console
# Invoke-Exact gives it (its own, never this runner's), starts the launcher,
# and sends CTRL_C_EVENT to that console. Without it, it is the PROBE: the app
# the launcher starts, which reports its inherited ConsoleFlags (bit 0 = the
# ignore-^C flag, RTL_USER_PROCESS_PARAMETERS) before it does anything else.
$script:CtrlCSource = @'
using System;
using System.Diagnostics;
using System.IO;
using System.IO.Pipes;
using System.Runtime.InteropServices;
using System.Threading;

public static class CtrlCProbe {
    delegate bool CtrlHandler(uint type);
    [DllImport("kernel32.dll", SetLastError = true)]
    static extern bool SetConsoleCtrlHandler(CtrlHandler h, bool add);
    [DllImport("kernel32.dll", SetLastError = true)]
    static extern bool GenerateConsoleCtrlEvent(uint ev, uint group);
    [StructLayout(LayoutKind.Sequential)]
    struct PBI { public IntPtr ExitStatus; public IntPtr Peb; public IntPtr Affinity; public IntPtr Priority; public IntPtr Pid; public IntPtr ParentPid; }
    [DllImport("ntdll.dll")]
    static extern int NtQueryInformationProcess(IntPtr h, int cls, ref PBI pbi, int len, out int ret);

    static CtrlHandler swallow = delegate(uint t) { return true; };
    static volatile bool caught = false;

    static int ConsoleFlags() {
        PBI pbi = new PBI(); int ret;
        if (NtQueryInformationProcess(Process.GetCurrentProcess().Handle, 0, ref pbi, Marshal.SizeOf(pbi), out ret) != 0) return -1;
        bool x64 = IntPtr.Size == 8;
        IntPtr pp = Marshal.ReadIntPtr(pbi.Peb, x64 ? 0x20 : 0x10);
        return Marshal.ReadInt32(pp, x64 ? 0x18 : 0x14);
    }

    public static int Main(string[] args) {
        if (args.Length >= 4 && args[0] == "--driver") return Driver(args);
        return Probe();
    }

    static int Probe() {
        int flags = ConsoleFlags();
        string mode = Environment.GetEnvironmentVariable("T4156_PROBE_MODE") ?? "wait";
        string outp = Environment.GetEnvironmentVariable("T4156_PROBE_OUT");
        if (mode == "catch") Console.CancelKeyPress += delegate(object s, ConsoleCancelEventArgs e) { e.Cancel = true; caught = true; };
        File.WriteAllText(outp, "pid=" + Process.GetCurrentProcess().Id + " flags=" + flags + "\nready\n");
        if (mode == "catch") {
            for (int i = 0; i < 200 && !caught; i++) Thread.Sleep(100);
            File.AppendAllText(outp, caught ? "caught\n" : "never-caught\n");
            Thread.Sleep(1500);
            return 42;
        }
        Thread.Sleep(20000);
        File.AppendAllText(outp, "survived\n");
        return 0;
    }

    static int Driver(string[] args) {
        string launcher = args[1]; bool ignore = args[2] == "1"; string probeOut = args[3];
        string pipe = args.Length > 4 ? args[4] : "";
        string rest = args.Length > 5 ? string.Join(" ", args, 5, args.Length - 5) : "";
        // Whatever this console inherited, start clean (T84): then either
        // reproduce the bug on purpose (the negative control) or survive the
        // event with a handler, the way the launcher does.
        SetConsoleCtrlHandler(null, false);
        if (ignore) SetConsoleCtrlHandler(null, true); else SetConsoleCtrlHandler(swallow, true);

        NamedPipeServerStream server = null;
        IAsyncResult accept = null;
        if (pipe.Length > 0) {
            server = new NamedPipeServerStream(pipe, PipeDirection.InOut, 1, PipeTransmissionMode.Byte, PipeOptions.Asynchronous);
            accept = server.BeginWaitForConnection(null, null);
        }
        ProcessStartInfo psi = new ProcessStartInfo(launcher, rest);
        psi.UseShellExecute = false;
        Process p = Process.Start(psi);

        bool ready = false; int probePid = 0;
        Stopwatch wait = Stopwatch.StartNew();
        while (!ready && wait.ElapsedMilliseconds < 15000 && !p.HasExited) {
            if (accept != null) {
                ready = accept.AsyncWaitHandle.WaitOne(100);
            } else {
                try {
                    string t = File.Exists(probeOut) ? File.ReadAllText(probeOut) : "";
                    if (t.Contains("ready")) {
                        ready = true;
                        int at = t.IndexOf("pid=");
                        if (at >= 0) int.TryParse(t.Substring(at + 4).Split(' ')[0], out probePid);
                    }
                } catch (IOException) { }
                if (!ready) Thread.Sleep(100);
            }
        }
        // Let the CLI finish writing its request and block on the reply.
        if (ready) Thread.Sleep(500);
        Stopwatch sw = Stopwatch.StartNew();
        GenerateConsoleCtrlEvent(0, 0);
        bool exited = p.WaitForExit(6000);
        long ms = sw.ElapsedMilliseconds;
        string code = exited ? p.ExitCode.ToString() : "none";
        if (!exited) {
            if (probePid != 0) { try { Process.GetProcessById(probePid).Kill(); } catch { } }
            try { p.Kill(); } catch { }
        }
        if (server != null) server.Dispose();
        Console.WriteLine("RESULT exit=" + code + " ms=" + ms + " connected=" + ready + " timedout=" + (!exited) + " sent=1");
        return 0;
    }
}
'@

try {
    New-Item -ItemType Directory -Force $root | Out-Null
    $l = Join-Path $root 'ghoztty.com'
    Copy-Item $LauncherCon $l -Force

    "== 1: the launcher images"
    Assert "ghoztty-launcher.com is a console image (3)" ((Get-PeSubsystem $LauncherCon) -eq 3)
    $mode = Get-GhozttyBuildMode -Exe $Exe
    $want = if ($mode -eq 'Debug') { 3 } else { 2 }
    Assert "ghoztty-launcher.exe subsystem matches a $mode build ($want)" ((Get-PeSubsystem $LauncherGui) -eq $want)

    "== 2: which folder runs"
    New-FakeApp '1.0.9'
    New-FakeApp '1.0.10'
    # An interrupted extract: newest folder, no exe in it.
    New-Item -ItemType Directory -Force (Join-Path $root 'app-2.0.0') | Out-Null
    # Not version folders at all; never candidates.
    New-Item -ItemType Directory -Force (Join-Path $root 'app-latest') | Out-Null
    Copy-Item $cmdExe (Join-Path $root 'app-latest\ghoztty.com') -Force
    New-Item -ItemType Directory -Force (Join-Path $root 'holder') | Out-Null

    Set-Current $null
    Assert "no current.json: the newest runnable folder, numerically (1.0.10)" ((Get-RanVersion $l) -eq '1.0.10')
    Set-Current '{"version":"1.0.9"}'
    Assert "current.json names an older folder: rollback runs it (1.0.9)" ((Get-RanVersion $l) -eq '1.0.9')
    Set-Current '{"version":"1.0.9"}' -Bom
    Assert "a BOM-prefixed current.json still reads (1.0.9)" ((Get-RanVersion $l) -eq '1.0.9')
    Set-Current '{"version":"1.0.9", "previous":"1.0.8"}'
    Assert "unknown fields are ignored (1.0.9)" ((Get-RanVersion $l) -eq '1.0.9')
    Set-Current '{"version":"2.0.0"}'
    Assert "current.json names a half-extracted folder: fall back (1.0.10)" ((Get-RanVersion $l) -eq '1.0.10')
    Set-Current '{"version":"9.9.9"}'
    Assert "current.json names a folder that is gone: fall back (1.0.10)" ((Get-RanVersion $l) -eq '1.0.10')
    Set-Current '{"version":"1.0'
    Assert "truncated current.json: fall back (1.0.10)" ((Get-RanVersion $l) -eq '1.0.10')
    Set-Current '{"version":"..\\app-1.0.9"}'
    Assert "a path in current.json is refused, not followed (1.0.10)" ((Get-RanVersion $l) -eq '1.0.10')
    Set-Current '{"version":"latest"}'
    Assert "a non-version name is refused (1.0.10)" ((Get-RanVersion $l) -eq '1.0.10')

    "== 3: the command line arrives byte for byte"
    Set-Current '{"version":"1.0.10"}'
    $tail = '/c echo %CMDCMDLINE%  "a b"  \"q\"  c\\ tail'
    $r = Invoke-Exact $l $tail
    $target = Join-Path $root 'app-1.0.10\ghoztty.com'
    $expect = '"' + $target + '" /c echo %CMDCMDLINE%  "a b"  \"q\"  c\\ tail'
    Assert "the child's command line is the target plus the tail, verbatim" ($r.Out.StartsWith($expect))
    if (-not $r.Out.StartsWith($expect)) { "    want: $expect"; "    got:  $($r.Out)" }

    "== 4: exit codes and streams"
    $r = Invoke-Exact $l '/c exit 7'
    Assert "the child's exit code comes back (7)" ($r.Code -eq 7)
    $r = Invoke-Exact $l '/c exit 0'
    Assert "and a zero stays zero" ($r.Code -eq 0)
    # Parenthesised so cmd's echo carries no trailing space before the
    # redirect.
    $r = Invoke-Exact $l '/c (echo to-stderr)1>&2'
    Assert "the child's stderr reaches the caller" ($r.Err -eq 'to-stderr')
    # The GUI image under the product exe name runs app-<v>\ghoztty.exe: the
    # name it was STARTED as picks the target, so one image serves every name.
    $lg = Join-Path $root 'ghoztty.exe'
    Copy-Item $LauncherGui $lg -Force
    New-FakeApp '1.0.10' 'ghoztty.exe'
    $r = Invoke-Exact $lg '/c echo %CMDCMDLINE% & exit 5'
    Assert "ghoztty.exe runs app-1.0.10\ghoztty.exe" ($r.Out -like ('"' + (Join-Path $root 'app-1.0.10\ghoztty.exe') + '"*'))
    Assert "and returns its exit code (5)" ($r.Code -eq 5)

    "== 5: nothing runnable is said out loud"
    $empty = Join-Path $root 'empty'
    New-Item -ItemType Directory -Force $empty | Out-Null
    $le = Join-Path $empty 'ghoztty.com'
    Copy-Item $LauncherCon $le -Force
    $r = Invoke-Exact $le '+version'
    Assert "exit code is the launcher's own (0x4C41), got $($r.Code)" ($r.Code -eq $launchFailed)
    Assert "stderr says no installed version was found" ($r.Err -match 'no installed version was found')
    Assert "and names the root it looked in" ($r.Err.Contains($empty))

    "== 6: the real CLI through the launcher"
    $real = Join-Path $root 'app-1.1.0'
    New-Item -ItemType Directory -Force $real | Out-Null
    Copy-Item $Com (Join-Path $real 'ghoztty.com') -Force
    Set-Current '{"version":"1.1.0"}'
    $via = Invoke-Exact $l '+version'
    $direct = Invoke-Exact $Com '+version'
    Assert "+version exits 0 through the launcher" ($via.Code -eq 0)
    Assert "+version prints what the build prints directly" (($via.Out.Length -gt 0) -and ($via.Out -eq $direct.Out))

    "== 7: Ctrl+C through the launcher (T4156)"
    $ctrlExe = Join-Path $root 'ctrlc-probe.exe'
    Add-Type -TypeDefinition $script:CtrlCSource -OutputAssembly $ctrlExe -OutputType ConsoleApplication
    # The probe IS the app: whatever the launcher starts as app-<v>\ghoztty.com.
    $probeDir = Join-Path $root 'app-3.0.0'
    New-Item -ItemType Directory -Force $probeDir | Out-Null
    Copy-Item $ctrlExe (Join-Path $probeDir 'ghoztty.com') -Force
    Set-Current '{"version":"3.0.0"}'
    $statusCtrlC = -1073741510   # STATUS_CONTROL_C_EXIT, 0xC000013A

    # One driver run; returns the RESULT fields plus what the probe recorded.
    function Invoke-CtrlC([string]$Mode, [switch]$Ignore, [string]$Pipe = '', [string]$LauncherArgs = 'probe') {
        $probeOut = Join-Path $root "probe-$Mode-$([int][bool]$Ignore).txt"
        Remove-Item $probeOut -Force -ErrorAction SilentlyContinue
        $env:T4156_PROBE_MODE = $Mode
        $env:T4156_PROBE_OUT = $probeOut
        $ign = if ($Ignore) { '1' } else { '0' }
        $r = Invoke-Exact $ctrlExe ('--driver "' + $l + '" ' + $ign + ' "' + $probeOut + '" "' + $Pipe + '" ' + $LauncherArgs)
        Remove-Item Env:\T4156_PROBE_MODE, Env:\T4156_PROBE_OUT -ErrorAction SilentlyContinue
        $f = @{}
        if ($r.Out -match 'RESULT (.*)$') {
            foreach ($kv in ($Matches[1] -split ' ')) { $p = $kv -split '=', 2; if ($p.Count -eq 2) { $f[$p[0]] = $p[1] } }
        }
        $probe = if (Test-Path $probeOut) { [IO.File]::ReadAllText($probeOut) } else { '' }
        return [pscustomobject]@{ F = $f; Probe = $probe; Raw = $r }
    }
    function Show-CtrlC($res) { "    driver: $($res.Raw.Out) | err: $($res.Raw.Err) | probe: $($res.Probe -replace "`r?`n", ' ')" }

    $a = Invoke-CtrlC 'wait'
    Assert "7a: the probe started and read its ConsoleFlags" ($a.Probe -match 'flags=(\d+)')
    $aFlags = if ($a.Probe -match 'flags=(\d+)') { [int]$Matches[1] } else { -1 }
    Assert "7a: the launcher's child did NOT inherit the ignore-^C flag (flags=$aFlags)" ($aFlags -ge 0 -and ($aFlags -band 1) -eq 0)
    Assert "7a: Ctrl+C ended the waiting child, and the launcher with it" ($a.F['timedout'] -eq 'False')
    Assert "7a: the launcher returned STATUS_CONTROL_C_EXIT (got $($a.F['exit']))" ($a.F['exit'] -eq "$statusCtrlC")
    Assert "7a: the child never reached the end of its wait" ($a.Probe -notmatch 'survived')
    if ($script:failures) { Show-CtrlC $a }

    $b = Invoke-CtrlC 'wait' -Ignore
    $bFlags = if ($b.Probe -match 'flags=(\d+)') { [int]$Matches[1] } else { -1 }
    Assert "7b (negative control): an ignore flag set above the launcher IS seen in the child (flags=$bFlags)" ($bFlags -ge 0 -and ($bFlags -band 1) -eq 1)
    Assert "7b (negative control): and the child survives the Ctrl+C" ($b.F['timedout'] -eq 'True')
    if ($bFlags -lt 0 -or ($bFlags -band 1) -ne 1 -or $b.F['timedout'] -ne 'True') { Show-CtrlC $b }

    $c = Invoke-CtrlC 'catch'
    Assert "7c: the child's own handler received the Ctrl+C" ($c.Probe -match 'caught')
    Assert "7c: the launcher outlived its own copy and returned the child's 42 (got $($c.F['exit']))" ($c.F['exit'] -eq '42')
    if ($c.F['exit'] -ne '42') { Show-CtrlC $c }

    # 7d: the real CLI. Its pipe is a private suffix the driver serves itself.
    New-Item -ItemType Directory -Force $real | Out-Null
    Set-Current '{"version":"1.1.0"}'
    $suffix = "-t4156ctrlc-$PID"
    $pipe = "ghoztty$suffix-$env:USERNAME"
    $savedSuffix = $env:GHOZTTY_PIPE_SUFFIX
    $env:GHOZTTY_PIPE_SUFFIX = $suffix
    try { $d = Invoke-CtrlC 'none' -Pipe $pipe -LauncherArgs '+list' }
    finally { $env:GHOZTTY_PIPE_SUFFIX = $savedSuffix }
    Assert "7d: +list through the launcher connected to the test's server" ($d.F['connected'] -eq 'True')
    Assert "7d: Ctrl+C ended it (no timeout)" ($d.F['timedout'] -eq 'False')
    $dMs = if ($d.F['ms']) { [int]$d.F['ms'] } else { 999999 }
    Assert "7d: in seconds, not at the 30s IPC bound (${dMs}ms after the Ctrl+C)" ($dMs -lt 10000)
    Assert "7d: the launcher returned STATUS_CONTROL_C_EXIT (got $($d.F['exit']))" ($d.F['exit'] -eq "$statusCtrlC")
    if ($d.F['exit'] -ne "$statusCtrlC") { Show-CtrlC $d }

    Complete-TestBody
} finally {
    Remove-Item -Recurse -Force $root -ErrorAction SilentlyContinue
    Remove-Item Env:\GHOZTTY_PIPE_SUFFIX -ErrorAction SilentlyContinue
}

""
if ($script:failures -eq 0) {
    $gdRepo = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $gdRepo 'scripts\guard-due.ps1') `
        update -Guard sbs-launcher -Repo $gdRepo 2>&1 | ForEach-Object { "  $_" }
}
Write-TestVerdict -Label 'T4117 ACCEPTANCE' -Pass $script:passes -Fail $script:failures
