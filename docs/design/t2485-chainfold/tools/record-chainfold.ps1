<#
  T2485 recorder. test\win32\chainfold.ps1 -Live runs it and scores the run
  with test\win32\lib\ChainFoldOracle.ps1 (criteria a-d). Launches a sandboxed RELEASE build with N side-by-side
  panes, drags the first divider right with the real pointer so the panes to
  its right chain-collapse, and writes EVERY composed frame of the window rect
  as PNG plus a timeline.json. Gated on nobody being at the box.

  powershell -NoProfile -File docs\design\t2485-chainfold\tools\record-chainfold.ps1 -Exe <ghoztty.exe> -Out <dir> [-Panes 6] [-WinW 1600] [-WinH 800] [-DragPanes 3.4] [-DragMs 1600] [-Expand]
#>
param(
    [Parameter(Mandatory = $true)][string]$Exe,
    [Parameter(Mandatory = $true)][string]$Out,
    [int]$Panes = 6,
    [int]$WinW = 1600, [int]$WinH = 800,   # DIP
    [double]$DragPanes = 3.4,              # how many pane widths the grip travels
    [int]$DragMs = 1600,
    [string]$Style = '',
    [string]$StdErr = '',                  # keep the app's log (debug build + GHOZTTY_LOG=debug)
    [int]$SampleEvery = 1,                 # 1 = a PNG of every frame; large = timing only (the PNG writer loads the box)
    [switch]$Expand,                       # T2462: film the unfold (an unrecorded fold drag first, then the drag back)
    [int]$QueueGB = 3                      # frames waiting for the PNG writer; a near-full-monitor frame is ~31 MB, so 3 GB holds ~96 and the rest drop
)
$ErrorActionPreference = 'Stop'
$t2485Lib = Join-Path $PSScriptRoot '..\..\..\..\test\win32\lib'
. (Join-Path $t2485Lib 'Isolation.ps1')
. (Join-Path $t2485Lib 'FrameLabDriver.ps1')
. (Join-Path $t2485Lib 'FrameLabInput.ps1')

Import-FrameLabDriver; Import-FrameCapture; Import-FrameLabInput

# -CarryOwnInput (T2633): the previous run's own drag is not a person.
$p = Get-UserPresence -CarryOwnInput
if ($p.Present) { "SKIP user present: $($p.Reason)"; exit 3 }
Start-OwnInputClock

Set-GhozttyTestIsolation -Tag t2485 -ReleaseSandbox | Out-Null
$null = New-Item -ItemType Directory -Force -Path $Out
$frames = Join-Path $Out 'frames'
$null = New-Item -ItemType Directory -Force -Path $frames
$conf = Join-Path $Out 'config'
$lines = @('confirm-close-surface = false', 'undo-timeout = 0', 'window-save-state = never')
if ($Style) { $lines += "macos-pane-style = $Style" }
[IO.File]::WriteAllText($conf, (($lines -join "`n") + "`n"))

# A pane that shows text and then idles: a numbered column of lines.
function PaneArgv([int]$i) {
    $cmd = "1..60 | % { 'pane $i  line ' + `$_ + '  the quick brown fox jumps over the lazy dog' }; Start-Sleep 600"
    return @('powershell', '-NoProfile', '-Command', $cmd)
}

$env:GHOZTTY_NO_STARTUP_ESCAPE = '1'
# Start-Process -ArgumentList does not quote its elements, so pane 1's
# -Command text was re-tokenized and its shell printed a parse error in every
# film until 2026-12-02 (T2462); quote any element with a space in it.
$argv = @('--config-default-files=false', '--session-persistence=false', "--config-file=$conf", '-e') + (PaneArgv 1) |
    ForEach-Object { if ("$_" -match '\s') { '"' + $_ + '"' } else { $_ } }
$proc = if ($StdErr) { Start-Process -FilePath $Exe -ArgumentList $argv -PassThru -RedirectStandardError $StdErr } else { Start-Process -FilePath $Exe -ArgumentList $argv -PassThru }
try {
    $top = [IntPtr]::Zero
    $deadline = (Get-Date).AddSeconds(20)
    while ($top -eq [IntPtr]::Zero -and (Get-Date) -lt $deadline) { Start-Sleep -Milliseconds 200; $top = [GflWin]::FindTop($proc.Id, 'GhozttyWindow') }
    if ($top -eq [IntPtr]::Zero) { throw 'window never appeared' }
    $scale = [GflWin]::WindowDpi($top) / 96.0
    $work = [GflWin]::WorkArea($top)
    $w = [math]::Min([int]($WinW * $scale), $work[2] - 40)
    $h = [math]::Min([int]($WinH * $scale), $work[3] - 40)
    [void][GflWin]::Place($top, $work[0] + 20, $work[1] + 20, $w, $h)
    Start-Sleep -Milliseconds 600

    $first = Get-FrameLabFirstPaneId $Exe $top
    if (-not $first) { throw '+list did not name the first pane' }
    $prev = $first.PaneId
    for ($i = 2; $i -le $Panes; $i++) {
        $o = Invoke-FrameLabCli $Exe (@('+split', "--target=$prev", '--direction=right', "--name=p$i", '-e') + (PaneArgv $i))
        if ($o -match '(?i)error|unknown|not found') { throw "+split p${i}: $o" }
        $prev = "p$i"
        Start-Sleep -Milliseconds 300
    }
    # Equal widths.
    $names = @($first.PaneId) + @(2..$Panes | ForEach-Object { "p$_" })
    $chain = $null
    $chain = { param([object[]]$N) if ($N.Count -eq 1) { return [ordered]@{ pane = $N[0] } }; return [ordered]@{ direction = 'horizontal'; ratio = [math]::Round(100.0 / $N.Count, 4); left = [ordered]@{ pane = $N[0] }; right = (& $chain @($N | Select-Object -Skip 1)) } }
    $json = (& $chain $names) | ConvertTo-Json -Depth 30 -Compress
    $o = Invoke-FrameLabCli $Exe @('+rearrange', "--target=$($first.PaneId)", ('--layout=' + $json.Replace('"', '\"')))
    if ($o -match '(?i)error|invalid') { throw "+rearrange: $o" }
    Start-Sleep -Milliseconds 2500

    # T4026 (2026-12-16): the one topmost Place above can silently not hold
    # (a SetWindowPos band change reports success it did not make - the app's
    # own setTopmost documents it, T277/T3609). On win-v1.58.17 at 4K the
    # window sat under the user's maximized window through the whole fold
    # prelude, so the drag went to that window. Re-seat it now, and read the
    # topmost bit back before any input is played.
    if (-not ('T4026Band' -as [type])) {
        Add-Type -TypeDefinition @'
using System; using System.Runtime.InteropServices;
public static class T4026Band {
    [DllImport("user32.dll")] static extern int GetWindowLong(IntPtr h, int i);
    public static bool Topmost(IntPtr h) { return (GetWindowLong(h, -20) & 0x8) != 0; }
    [StructLayout(LayoutKind.Sequential)] public struct P { public int X, Y; }
    [DllImport("user32.dll")] static extern IntPtr WindowFromPhysicalPoint(P p);
    [DllImport("user32.dll")] static extern IntPtr GetAncestor(IntPtr h, uint f);
    [DllImport("user32.dll")] static extern IntPtr SetThreadDpiAwarenessContext(IntPtr c);
    // Per-monitor aware, as T2485Hit below (T2462): physical in, root out.
    public static long RootAt(int x, int y) {
        var old = SetThreadDpiAwarenessContext(new IntPtr(-4));
        try { var p = new P(); p.X = x; p.Y = y; return GetAncestor(WindowFromPhysicalPoint(p), 2).ToInt64(); }
        finally { if (old != IntPtr.Zero) SetThreadDpiAwarenessContext(old); }
    }
    // What the app's own setTopmost names as the blocker (T3609): an owned
    // window carrying WS_EX_TOPMOST while its owner does not.
    delegate bool EnumProc(IntPtr h, IntPtr l);
    [DllImport("user32.dll")] static extern bool EnumWindows(EnumProc f, IntPtr l);
    [DllImport("user32.dll")] static extern IntPtr GetWindow(IntPtr h, uint c);
    [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr h);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetClassName(IntPtr h, System.Text.StringBuilder s, int n);
    public static string TopmostOwned(IntPtr owner) {
        var found = new System.Collections.Generic.List<string>();
        EnumWindows((h, l) => {
            if (GetWindow(h, 4) != owner) return true;
            int ex = GetWindowLong(h, -20);
            if ((ex & 0x8) == 0) return true;
            var c = new System.Text.StringBuilder(128); GetClassName(h, c, 128);
            found.Add(c.ToString() + "/0x" + h.ToInt64().ToString("x") + "/ex=0x" + ex.ToString("x") + (IsWindowVisible(h) ? "/visible" : "/hidden"));
            return true;
        }, IntPtr.Zero);
        return found.Count == 0 ? "none" : string.Join(", ", found);
    }
}
'@
    }
    $seated = $false
    for ($i = 0; $i -lt 10 -and -not $seated; $i++) {
        [void][GflWin]::Place($top, $work[0] + 20, $work[1] + 20, $w, $h)
        Start-Sleep -Milliseconds 100
        $seated = [T4026Band]::Topmost($top)
    }
    if (-not $seated) { "SKIP the test window would not stay topmost after 10 tries; any press would land on whatever is over it (owned windows already topmost: $([T4026Band]::TopmostOwned($top)))"; exit 3 }
    Start-Sleep -Milliseconds 400

    $fr = [GflWin]::Frame($top)
    $rects = @([GflWin]::Children($top, 'GhozttyTerminal') | ForEach-Object { ConvertFrom-FrameLabChildRect $_ } | Sort-Object X)
    if ($rects.Count -ne $Panes) { throw "$($rects.Count) panes on show, want $Panes" }
    $gx = [int](($rects[0].X + $rects[0].W + $rects[1].X) / 2)
    $gy = [int]($rects[0].Y + $rects[0].H / 2)
    $paneW = $rects[1].W
    $tx = [int]($gx + $DragPanes * ($paneW + ($rects[1].X - $rects[0].X - $rects[0].W)))
    $tx = [math]::Min($tx, $fr[0] + $fr[2] - 20)

    $geo = [ordered]@{ scale = $scale; window = $fr; panes = $rects; grip = @($gx, $gy); target = @($tx, $gy); dragMs = $DragMs; exe = $Exe }
    [IO.File]::WriteAllText((Join-Path $Out 'geometry.json'), ($geo | ConvertTo-Json -Depth 6))

    # -Expand (T2462): film a blade EXPANDING instead (T2457's blade -> pane).
    # An unrecorded fold drag goes first; the recorded input is then one click
    # on the first blade, so the oracle's end states are "folded" and "that
    # blade opened". A click has no pointer motion, so criterion d is vacuous
    # here; a, b and c score the glide open.
    if ($Expand) {
        # The prelude presses too: only on our own window (T4026).
        $preRoot = [T4026Band]::RootAt($gx, $gy)
        if ($preRoot -ne ([IntPtr]$top).ToInt64()) { "SKIP covered before the fold prelude: window $preRoot, not the test window $(([IntPtr]$top).ToInt64()), is at the grip $gx,$gy"; exit 3 }
        $pre = New-FrameLabPath 1000
        # T4026 (2026-12-16): a test window that never got the foreground at
        # launch (another app held it) saw no divider drag at all at 4K, so
        # the fold never happened and the blade point fell off the window.
        # One click on pane 1's body first makes it the active window.
        $p1x = [int]($rects[0].X + $rects[0].W / 2)
        [void]$pre.MoveTo($p1x, $gy); [void]$pre.Hold(150); [void]$pre.Press(); [void]$pre.Hold(60); [void]$pre.Release(); [void]$pre.Hold(400)
        [void]$pre.MoveTo($gx, $gy); [void]$pre.Hold(200); [void]$pre.Press(); [void]$pre.Hold(150)
        [void]$pre.Line($tx, $gy, $DragMs); [void]$pre.Hold(400); [void]$pre.Release(); [void]$pre.Hold(200)
        $preRun = Invoke-FrameLabInput -Path ($pre.Build()) -Presence (Get-UserPresence -CarryOwnInput)
        if ($preRun.Skipped -or $preRun.AbortReason) { "SKIP fold prelude not played: $($preRun.SkipReason)$($preRun.AbortReason)"; exit 3 }
        Save-OwnInputLedger
        # The fold drag loses the window its topmost slot (a maximized window
        # under it covered the blades on 2026-12-02); put it back, same rect.
        [void][GflWin]::Place($top, $work[0] + 20, $work[1] + 20, $w, $h)
        Start-Sleep -Milliseconds 1500
        $folded = @([GflWin]::Children($top, 'GhozttyTerminal') | ForEach-Object { ConvertFrom-FrameLabChildRect $_ } | Sort-Object X)
        # The open panes keep a full-height child; a folded one does not show
        # one. The first blade is the strip just right of the last open pane.
        $open = @($folded | Where-Object { $_.W -gt (60 * $scale) })
        $edge = ($open | ForEach-Object { $_.X + $_.W } | Measure-Object -Maximum).Maximum
        $bx = [int]($edge + 24 * $scale)
        $geo.folded = $folded; $geo.blade = @($bx, $gy); $geo.expand = $true
        $geo.grip = @($bx, $gy); $geo.target = @($bx, $gy)
        [IO.File]::WriteAllText((Join-Path $Out 'geometry.json'), ($geo | ConvertTo-Json -Depth 6))
        # T4026: a prelude that folded nothing used to surface as "covered"
        # (the blade point lands past the window's right edge); say what
        # happened instead.
        if ($open.Count -ge $Panes) {
            "SKIP fold prelude folded nothing: $($open.Count) of $Panes panes still open after the drag $gx,$gy -> $tx,$gy (sent=$($preRun.Sent)/$($preRun.Planned) aborted=$($preRun.Aborted) released-by-player=$($preRun.ButtonReleased) achievedHz=$([math]::Round($preRun.AchievedHz)) lagSends=$($preRun.LagSends))"
            exit 3
        }
        $gx = $bx; $tx = $bx
    }

    $pb = New-FrameLabPath 1000
    if ($Expand) {
        [void]$pb.MoveTo($gx, $gy); [void]$pb.Hold(300); [void]$pb.Press(); [void]$pb.Hold(60); [void]$pb.Release(); [void]$pb.Hold(1200)
    } else {
        [void]$pb.MoveTo($gx, $gy); [void]$pb.Hold(200); [void]$pb.Press(); [void]$pb.Hold(150)
        [void]$pb.Line($tx, $gy, $DragMs); [void]$pb.Hold(900); [void]$pb.Release(); [void]$pb.Hold(400)
    }
    $path = $pb.Build()

    # run23 (2026-10-30): another window sat over the test window, so the
    # capture recorded it and the press landed in it. Press only on our own.
    if (-not ('T2485Hit' -as [type])) {
        Add-Type -TypeDefinition @'
using System; using System.Runtime.InteropServices;
public static class T2485Hit {
    [StructLayout(LayoutKind.Sequential)] public struct P { public int X, Y; }
    [DllImport("user32.dll")] static extern IntPtr WindowFromPhysicalPoint(P p);
    [DllImport("user32.dll")] static extern IntPtr GetAncestor(IntPtr h, uint f);
    // WindowFromPhysicalPoint is a no-op since Windows 8.1: in this DPI-unaware
    // process it read physical x as logical, so on a 125% monitor every point
    // right of x/1.25 hit whatever sat behind (T2462, 2026-12-02). Hit-test
    // per-monitor aware instead, where physical is what WindowFromPoint takes.
    [DllImport("user32.dll")] static extern IntPtr SetThreadDpiAwarenessContext(IntPtr c);
    static IntPtr At(int x, int y) {
        var old = SetThreadDpiAwarenessContext(new IntPtr(-4));
        try { var p = new P(); p.X = x; p.Y = y; return WindowFromPhysicalPoint(p); }
        finally { if (old != IntPtr.Zero) SetThreadDpiAwarenessContext(old); }
    }
    public static long RootAt(int x, int y) { return GetAncestor(At(x, y), 2).ToInt64(); }
    // A blade's face is an owned popup of the window (T2462 -Expand).
    public static long OwnerAt(int x, int y) { return GetAncestor(At(x, y), 3).ToInt64(); }
}
'@
    }
    foreach ($pt in @(@($gx, $gy), @($tx, $gy))) {
        $root = $(if ($Expand) { [T2485Hit]::OwnerAt($pt[0], $pt[1]) } else { [T2485Hit]::RootAt($pt[0], $pt[1]) })
        if ($root -ne ([IntPtr]$top).ToInt64()) { "SKIP covered: window $root, not the test window $(([IntPtr]$top).ToInt64()), is at $($pt[0]),$($pt[1]) (at the window's centre: $([T2485Hit]::RootAt($fr[0] + [int]($fr[2] / 2), $pt[1]))); sweep: $((0..19 | ForEach-Object { $sx = $fr[0] + [int]($fr[2] * $_ / 20); "$sx=$(if ([T2485Hit]::RootAt($sx, $pt[1]) -eq ([IntPtr]$top).ToInt64()) { 'T' } else { 'x' })" }) -join ' ')"; exit 3 }
    }

    $s = Start-FrameCapture -X $fr[0] -Y $fr[1] -W $fr[2] -H $fr[3] -PngDir $frames -SampleEvery $SampleEvery -QueueBytes ([long]$QueueGB * 1GB)
    Start-Sleep -Milliseconds 400
    $played = Invoke-FrameLabInput -Path $path -Presence (Get-UserPresence -CarryOwnInput)
    # Leave the next run the tick of this drag, so it is not read as a person.
    if (-not $played.Skipped -and $played.AbortReason -ne 'user-input' -and $played.Sent -gt 0) { Save-OwnInputLedger }
    Start-Sleep -Milliseconds 1200
    $res = Stop-FrameCapture -Session $s
    if ($s -is [IDisposable]) { $s.Dispose() }
    if ($played.Skipped) { "SKIP input not sent: $($played.SkipReason)"; exit 3 }

    $F = [GliClock]::Frequency
    $tl = @($res.Timeline | ForEach-Object { [ordered]@{ i = $_.Index; qpc = $_.Qpc; png = $_.Png; sup = $_.Superseded } })
    $stamps = @($played.Stamps | ForEach-Object { [ordered]@{ qpc = $_.SentQpc; x = $_.X; y = $_.Y; flags = [int]$_.Flags } })
    $meta = [ordered]@{ freq = $F; aborted = $played.AbortReason; sent = $played.Sent; stats = $res.Stats; timeline = $tl; stamps = $stamps }
    [IO.File]::WriteAllText((Join-Path $Out 'timeline.json'), ($meta | ConvertTo-Json -Depth 6))
    "RECORDED frames=$($tl.Count) sent=$($played.Sent) abort='$($played.AbortReason)' dropped=$($res.Stats.QueueDropped) gaps=$($res.Stats.SlotGaps) out=$Out"
} finally {
    try { Stop-Process -Id $proc.Id -Force -ErrorAction Stop } catch { }
}
