# T4691: the live half of SwitchBurst.ps1 - runs inside Invoke-SwitchFilmLive's
# fixture, which owns the D104 gate, the app, the backdrop and the teardown.
# input-desktop-helper: on the live path the poster sends real mouse input to the sidebar row it clicks; preflight posts to the background test desktop only.
# input-desktop-entry: Invoke-SwitchBurst unless -Preflight -- one continuous WGC film of fast sidebar clicks, only after D104.
. (Join-Path $PSScriptRoot 'SwitchBurst.ps1')

# Send-TestMouse settles for 60 ms or more around every click, longer than the
# 50 ms fade a burst has to interrupt. This posts the same move/press/release to
# the same sidebar on a clock: release k is due at start + k * gap, and the
# stamp is taken as the release goes out, because the release is what switches.
# On the input desktop it is real input, not posted messages: the pointer has to
# travel, and Windows keeps no order between a posted press and the real move
# that follows it. The first night film had the app see a press on A and then
# the pointer over B - a drag of the row, which ate the next six clicks.
if (-not ('SwitchBurstPoster' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Threading;
public static class SwitchBurstPoster {
    [StructLayout(LayoutKind.Sequential)] struct POINT { public int x, y; }
    [DllImport("user32.dll", SetLastError=true, CharSet=CharSet.Unicode)] static extern IntPtr OpenDesktopW(string name, uint flags, bool inherit, uint access);
    [DllImport("user32.dll", SetLastError=true)] static extern bool SetThreadDesktop(IntPtr desk);
    [DllImport("user32.dll")] static extern bool CloseDesktop(IntPtr desk);
    [DllImport("user32.dll")] static extern IntPtr SetThreadDpiAwarenessContext(IntPtr c);
    [DllImport("user32.dll", SetLastError=true)] static extern bool PostMessageW(IntPtr h, uint msg, IntPtr wp, IntPtr lp);
    [DllImport("user32.dll")] static extern bool ScreenToClient(IntPtr h, ref POINT p);
    [DllImport("user32.dll")] static extern bool SetCursorPos(int x, int y);
    [DllImport("user32.dll")] static extern bool GetCursorPos(out POINT p);
    [StructLayout(LayoutKind.Sequential)] struct MOUSEINPUT { public int dx, dy; public uint data, flags, time; public IntPtr extra; }
    [StructLayout(LayoutKind.Sequential)] struct INPUT { public uint type; public MOUSEINPUT mi; }
    [DllImport("user32.dll", SetLastError=true)] static extern uint SendInput(uint n, INPUT[] inputs, int size);
    [DllImport("user32.dll")] static extern IntPtr WindowFromPoint(POINT p);
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
    [DllImport("winmm.dll")] static extern uint timeBeginPeriod(uint ms);
    [DllImport("winmm.dll")] static extern uint timeEndPeriod(uint ms);
    const int PressMs = 20; // press to release; the row arms on the press. Real input can take 16 ms to send (a mouse hook), which must not delay the release.

    static bool Button(uint flags) {
        INPUT[] one = new INPUT[1]; // type 0 = mouse
        one[0].mi.flags = flags;
        return SendInput(1, one, Marshal.SizeOf(typeof(INPUT))) == 1;
    }
    static uint Owner(IntPtr h) { uint pid = 0; if (h != IntPtr.Zero) GetWindowThreadProcessId(h, out pid); return pid; }

    static void Until(long due) {
        for (;;) {
            long left = (due - Stopwatch.GetTimestamp()) * 1000 / Stopwatch.Frequency;
            if (left <= 0 && Stopwatch.GetTimestamp() >= due) return;
            if (left > 2) Thread.Sleep((int)left - 2); else Thread.SpinWait(200);
        }
    }
    // desktop: the test desktop's name, or empty for the input desktop, where
    // the real pointer goes along - and a pointer found anywhere else means a
    // person has the mouse, so the burst stops there. So does a click that
    // would land in another program's window.
    public static long[] Run(string desktop, IntPtr target, int[] xs, int[] ys, int gapMs) {
        bool input = string.IsNullOrEmpty(desktop); // PowerShell passes $null as ""
        long[] stamps = new long[xs.Length];
        Exception error = null;
        Thread t = new Thread(delegate() {
            IntPtr desk = IntPtr.Zero;
            bool held = false; // never leave the real button down
            timeBeginPeriod(1);
            try {
                if (!input) {
                    desk = OpenDesktopW(desktop, 0, false, 0x10000000);
                    if (desk == IntPtr.Zero || !SetThreadDesktop(desk)) throw new InvalidOperationException("burst cannot reach the test desktop: " + Marshal.GetLastWin32Error());
                }
                SetThreadDpiAwarenessContext(new IntPtr(-4));
                long tick = Stopwatch.Frequency / 1000, first = Stopwatch.GetTimestamp() + 20 * tick;
                for (int i = 0; i < xs.Length; i++) {
                    long due = first + i * gapMs * tick;
                    Until(due - PressMs * tick);
                    if (input) {
                        POINT at;
                        if (i > 0 && GetCursorPos(out at) && (Math.Abs(at.x - xs[i-1]) > 2 || Math.Abs(at.y - ys[i-1]) > 2))
                            throw new InvalidOperationException("user returned: the pointer moved before burst click " + i);
                        SetCursorPos(xs[i], ys[i]);
                    }
                    POINT p; p.x = xs[i]; p.y = ys[i];
                    ScreenToClient(target, ref p);
                    IntPtr lp = (IntPtr)((p.y << 16) | (p.x & 0xFFFF));
                    bool ok;
                    if (input) {
                        POINT s; s.x = xs[i]; s.y = ys[i];
                        if (Owner(WindowFromPoint(s)) != Owner(target)) throw new InvalidOperationException("another program covers the sidebar at burst click " + i);
                        ok = held = Button(0x0002);
                    } else ok = PostMessageW(target, 0x0200, IntPtr.Zero, lp) && PostMessageW(target, 0x0201, (IntPtr)1, lp);
                    Until(due);
                    stamps[i] = Stopwatch.GetTimestamp();
                    bool up = input ? Button(0x0004) : PostMessageW(target, 0x0202, IntPtr.Zero, lp);
                    if (up) held = false;
                    if (!up || !ok) throw new InvalidOperationException("burst click " + i + " not delivered: " + Marshal.GetLastWin32Error());
                }
            } catch (Exception e) { error = e; }
            finally { if (held) Button(0x0004); timeEndPeriod(1); }
            // The desktop handle can only go once its thread has: see below.
            deskToClose = desk;
        });
        t.IsBackground = true; t.Priority = ThreadPriority.Highest;
        t.Start(); t.Join();
        if (deskToClose != IntPtr.Zero) { CloseDesktop(deskToClose); deskToClose = IntPtr.Zero; }
        if (error != null) throw error;
        return stamps;
    }
    static IntPtr deskToClose = IntPtr.Zero;
}
'@
}

function Get-SwitchBurstLog([string]$Log) {
    $lines = @(Get-Content -LiteralPath $Log -ErrorAction SilentlyContinue)
    return [pscustomobject]@{
        Switches=@($lines | Where-Object { $_ -match 'workspace switch timing click_to_commit_us=' })
        Started=@($lines | Where-Object { $_ -match 'workspace pane cross-fade started' }).Count
        Ended=@($lines | Where-Object { $_ -match 'workspace pane cross-fade ended' }).Count
        Folds=@($lines | Where-Object { $_ -match 'pane sidebar (un)?fold$' }).Count
        Superseded=@($lines | Where-Object { $_ -match 'workspace pane cross-fade ended why=superseded' }).Count
    }
}

# Where the two rows are NOW, in screen pixels. Looked up before every click: a
# click on the row of the workspace already on show folds or unfolds it, which
# moves the rows below - what happens when a burst outruns the app.
function Get-SwitchBurstPoints($Ctx) {
    $groups = Get-SwitchFilmLogLine $Ctx.Log 'pane sidebar all-windows groups='
    $outline = Get-SwitchFilmLogLine $Ctx.Log 'pane sidebar outline mode=expanded'
    $side = Get-TestWindowRect -Window $Ctx.Sidebar
    $points = @{}
    foreach ($t in 'A','B') {
        $p = Get-SwitchFilmClick $groups $outline "SWITCH-$t"
        $points[$t] = [pscustomobject]@{ X=$side.Left + $p.X; Y=$side.Top + $p.Y }
    }
    return $points
}

# Until the app has made -Switches switches and no fade is up, or it will not.
# Log only: a film may still be running, and it has room for just so many frames.
function Wait-SwitchBurstLog($Ctx, [int]$Switches, [double]$Seconds = 4) {
    $deadline = (Get-Date).AddSeconds($Seconds)
    do {
        Assert-SwitchFilmApp $Ctx.App
        $seen = Get-SwitchBurstLog $Ctx.Log
        if ($seen.Switches.Count -ge $Switches -and $seen.Ended -ge $seen.Started) { break }
        Start-Sleep -Milliseconds 30
    } while ((Get-Date) -lt $deadline)
    return $seen
}
function Get-SwitchBurstLanding($Seen, [string]$Want) {
    $state = Invoke-SwitchFilmIpc 'workspaces' @('--op=state')
    return [pscustomobject]@{ Log=$Seen; OnTarget=([string]$state.data.active -eq $Want -and $state.data.windows_with_hwnd -eq 1); Active=[string]$state.data.active }
}

# One click at an ordinary pace, then the picture it comes to rest on. The
# pointer stays on the row, as it does in the burst.
function Get-SwitchBurstRest($Ctx, [string]$Target, [switch]$Preflight) {
    $before = Get-SwitchBurstLog $Ctx.Log
    $point = (Get-SwitchBurstPoints $Ctx)[$Target]
    if ($Preflight) {
        if (-not (Send-TestMouse -Window $Ctx.Top -Target $Ctx.Sidebar -X $point.X -Y $point.Y)) { throw "rest click on $Target not delivered" }
    } else {
        # The same real click the burst sends, so both rests are photographed
        # with the window as active as the burst will find it.
        $presence = Get-UserPresence -CarryOwnInput
        if ($presence.Present) { throw "user returned before a rest click ($($presence.Reason))" }
        [void][SwitchBurstPoster]::Run('', $Ctx.Sidebar, [int[]]@($point.X), [int[]]@($point.Y), 100)
        Save-OwnInputLedger
    }
    $rest = Get-SwitchBurstLanding (Wait-SwitchBurstLog $Ctx ($before.Switches.Count + 1)) "t4626-$($Target.ToLowerInvariant())"
    if (-not $rest.OnTarget) { throw "no rest on ${Target}: $($rest.Active) is on show" }
    if ($Preflight) { return $null }
    # settle: the scrollbar and hover finish their own short fades after the switch.
    Start-Sleep -Milliseconds 300
    $session = Start-FrameCapture -X $Ctx.X -Y $Ctx.Y -W $Ctx.W -H $Ctx.H -KeepFrames 8 -SampleEvery 0 -QueueBytes 1GB
    try {
        Wait-SwitchBurstFrames $session 3
        $film = Stop-FrameCapture -Session $session
        if ($film.Kept.Count -lt 3) { throw "no picture of $Target at rest" }
        return $film.Kept[$film.Kept.Count-1]
    } finally { $session.Dispose() }
}
function Wait-SwitchBurstFrames($Session, [int]$Frames) {
    $deadline = (Get-Date).AddSeconds(3)
    while ($Session.Stats.Captured -lt $Frames) {
        if ((Get-Date) -gt $deadline) { throw 'the recorder delivered no frames' }
        Start-Sleep -Milliseconds 5
    }
}

# $Ctx: App, Top, Sidebar (hwnd), Log, Out, X/Y/W/H,
# Regions, Back, Budget. One report per take. Nothing between the first click
# and the last reads a log, asks the app anything or restarts the recorder.
# One hitch on a busy box makes the app merge two clicks or the film lose a
# frame, so a pace gets up to three takes to get one Sound one. A retake never
# forgives: the caller fails on an exposed or blank frame in ANY take.
function Invoke-SwitchBurst($Ctx, [int[]]$GapMs, [int]$Clicks, [switch]$Preflight) {
    $targets = @(Get-SwitchBurstTargets $Clicks)
    $want = "t4626-$($targets[$Clicks-1].ToLowerInvariant())"
    # The first visits build each workspace; a burst is about the switch alone.
    foreach ($t in 'B','A') { [void](Get-SwitchBurstRest $Ctx $t -Preflight) }
    foreach ($gap in $GapMs) { for ($take = 1; $take -le 3; $take++) {
        $restB = Get-SwitchBurstRest $Ctx 'B' -Preflight:$Preflight
        $restA = Get-SwitchBurstRest $Ctx 'A' -Preflight:$Preflight
        $before = Get-SwitchBurstLog $Ctx.Log
        $rows = Get-SwitchBurstPoints $Ctx
        $points = @($targets | ForEach-Object { $rows[$_] })
        $session = $null; $patience = 4.0
        try {
            if (-not $Preflight) {
                $presence = Get-UserPresence -CarryOwnInput
                if ($presence.Present) { throw "user returned before a burst ($($presence.Reason))" }
                # Room for the whole burst and its tail at the real refresh rate.
                $keep = [int][math]::Floor($Ctx.Budget / ([double]$Ctx.W * $Ctx.H * 4))
                $session = Start-FrameCapture -X $Ctx.X -Y $Ctx.Y -W $Ctx.W -H $Ctx.H -KeepFrames $keep -SampleEvery 0 -QueueBytes 1GB -Buffers 16 -Duplication
                $need = [int][math]::Ceiling(($Clicks * $gap + 600) * $session.Stats.RefreshHz / 1000.0)
                if ($session.Stats.RefreshHz -le 0 -or $keep -lt $need) { throw "a $Clicks-click burst needs $need frames, the budget holds $keep" }
                # Lost clicks are this take's verdict, not a reason to film past the budget.
                $patience = [math]::Min($patience, $keep / [double]$session.Stats.RefreshHz - $Clicks * $gap / 1000.0 - 0.4)
                Wait-SwitchBurstFrames $session 4
            }
            $desktop = if ($Preflight) { $Ctx.Desktop.Name } else { '' }
            $stamps = [SwitchBurstPoster]::Run($desktop, $Ctx.Sidebar, [int[]]@($points.X), [int[]]@($points.Y), $gap)
            $seen = Wait-SwitchBurstLog $Ctx ($before.Switches.Count + $Clicks) $patience
            if (-not $Preflight) {
                # settle: 50 ms of the final rest is what the scorer asks to see.
                Start-Sleep -Milliseconds 120
                $film = Stop-FrameCapture -Session $session
                $session.Dispose(); $session = $null
                Save-OwnInputLedger
            }
            $rest = Get-SwitchBurstLanding $seen $want
        } finally { if ($session) { try { [void](Stop-FrameCapture -Session $session) } catch {}; $session.Dispose() } }
        $mine = @($rest.Log.Switches | Select-Object -Skip $before.Switches.Count)
        $commitMs = @($mine | ForEach-Object { if ($_ -match 'click_to_commit_us=(\d+)') { [math]::Round([int]$Matches[1] / 1000.0, 1) } })
        $pace = Get-SwitchBurstCadence $stamps $gap
        $now = Get-SwitchBurstPoints $Ctx
        # A group can open and close again inside one burst, so its ends are not enough.
        $held = $rest.Log.Folds -eq $before.Folds -and $now.A.Y -eq $rows.A.Y -and $now.B.Y -eq $rows.B.Y
        $report = [ordered]@{ GapMs=$gap; Take=$take; Clicks=$Clicks; Gaps=$pace.Gaps; OnPace=$pace.Kept; Switches=$mine.Count; OnTarget=$rest.OnTarget; RowsHeld=$held
            CommitMs=$commitMs; Interrupted=($rest.Log.Superseded - $before.Superseded) }
        if (-not $Preflight) {
            $s = $film.Stats
            if (-not $s.CursorDisabled -or $s.DdaPresents -le 0 -or $s.DdaAccessLost -or $s.DdaNote -or $s.Errors.Count) {
                throw "capture fidelity unknown in the $gap ms burst (cursor=$($s.CursorDisabled) dda=$($s.DdaPresents) lost=$($s.DdaAccessLost) note=$($s.DdaNote) errors=$($s.Errors -join ';'))"
            }
            $r = Measure-SwitchBurst $film $Ctx.Back $restA $restB $Ctx.Regions $stamps $gap -CommitMs $(if ($commitMs.Count -eq $Clicks) { $commitMs } else { @() })
            foreach ($name in 'Clean','Whole','Incomplete','Settled','Frames','ExposedFrames','RestExposed','BlankFrames','RestBlank','LowestInk','InkRegions','Missed','WorstClick','WorstExposed','Intervals','Blend') { $report[$name] = $r.$name }
            $report['Captured'] = $s.Captured; $report['SlotGaps'] = $s.SlotGaps; $report['QueueDropped'] = $s.QueueDropped; $report['RefreshHz'] = $s.RefreshHz; $report['Accounting'] = "$($film.Account)"
            $bad = @($r.Intervals | ForEach-Object { $_.Exposed; $_.Blank } | Sort-Object -Unique | Select-Object -First 12)
            if ($bad.Count) {
                $dir = Join-Path $Ctx.Out "burst-$gap-$take"
                [void](New-Item -ItemType Directory -Force -Path $dir)
                foreach ($n in $bad) { [void]([GfcSession]::WritePng($film.Kept[$n], (Join-Path $dir "frame-$n.png"))) }
            }
            foreach ($i in $r.Intervals) { Write-Host "  click $($i.Click) -> $($i.Target) gap=$($i.GapMs) frames=$($i.Frames) exposed=$($i.Exposed.Count) blank=$($i.Blank.Count) lost=$($i.Lost) $($i.Answer) after=$($i.AnswerMs)" }
            Write-Host "BURST $gap ms: exposed=$($r.ExposedFrames) worst-click=$($r.WorstClick):$($r.WorstExposed) blank=$($r.BlankFrames) whole=$($r.Whole) settled=$($r.Settled) $($report['Accounting'])"
            $film = $null
        }
        $report['Sound'] = $pace.Kept -and $mine.Count -eq $Clicks -and $rest.OnTarget -and $held -and
            ($Preflight -or ($r.Whole -and $r.Settled -and $r.Missed.Count -eq 0))
        $report = [pscustomobject]$report
        $report | ConvertTo-Json -Depth 5 -Compress | Add-Content -Encoding ascii (Join-Path $Ctx.Out 'bursts.jsonl')
        Write-Host "BURST $gap ms take ${take}: sound=$($report.Sound) $Clicks clicks, real gaps $($pace.Gaps -join '/') ms, $($mine.Count) switches, $($report.Interrupted) fades superseded, commits after $($commitMs -join '/') ms"
        $report
        if ($report.Sound) { break }
    } }
}
