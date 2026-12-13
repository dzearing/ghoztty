# On-screen oracle for the pane hover tint fading on the compositor (tracker
# T2797, the on-screen half of T2762).
#
# On a pane that presents through the composition swap chain, the tint a pane
# takes while its sidebar row is under the pointer is a child visual of the
# pane, and its fade (120 ms easeOut in, 200 ms out) is declared to
# DirectComposition once; DWM steps it at the display's refresh.
# test\win32\pane-sidebar-hue.ps1 proves the declaration from the log, on the
# background test desktop, which DWM never composes. What it cannot see is
# whether the picture actually moves on every refresh. This script films it.
#
# Same technique as bell-fade-onscreen.ps1 (T2469) and focus-glow-onscreen.ps1
# (T2627): the app runs as a GHOST window on the input desktop
# (GHOZTTY_DEBUG_GHOST=bottom, debug builds only: never activated, bottom of
# the z-order), so the person at the desk sees nothing, and
# ghoztty-comp-spike.exe --film-hwnd records every frame DWM composes of it.
# The window is split once and the sidebar starts expanded; a WM_MOUSEMOVE is
# POSTED to the right pane's sidebar row. No real pointer moves.
#
# A posted hover on a window the cursor is not over is answered by a
# WM_MOUSELEAVE within a frame, which would fade the tint straight back out.
# GHOZTTY_DEBUG_SIDEBAR_LEAVE_DELAY_MS (debug builds, T2797) defers that leave
# by -HoldMs, so each film holds the whole fade in, a plateau, then the whole
# fade out. GHOZTTY_DEBUG_HOVER_TINT_FADE_STALL_MS blocks the window's thread
# for the stall the moment each fade starts - the stand-in for a busy UI
# thread.
#
# Every pane runs a shell that clears the screen and hides its cursor, so the
# only thing that changes in the right pane is the tint. Each frame is scored
# by its distance from the first frame over the right 40% of the window (the
# hovered pane; the sidebar row's own highlight is on the left and is not
# counted): a layer at level L is lerp(pane, tint, L) per pixel, so the score
# is the fade's level times a constant. Each fade is scored on its own:
#
#   advance  = changed frames / refreshes the fade spanned   (>= 0.98)
#   max hold = the most refreshes one value stayed on screen   (<= 1)
#   max jump = the largest single change, as a share of the fade, against
#              the curve's own first-refresh step (+10 points, and < 50%)
#
# Arms (both GHOZTTY_COMP_PRESENT=1), at every stall in -StallMs (0, 50, 500):
#   - declared: the shipped path. Both fades advance on every refresh through
#               the stall and take about their own length.
#   - stepped:  GHOZTTY_DEBUG_HOVER_TINT_FADE_STEPPED=1 - the same visual's
#               fade stepped on the UI thread, the pre-T2762 way. Control: at
#               a stall of 100 ms or more it must FREEZE and snap (a jump of
#               at least half a fade).
#
#   powershell -NoProfile -File scripts\hover-tint-fade-onscreen.ps1
#   powershell -NoProfile -File scripts\hover-tint-fade-onscreen.ps1 -StallMs 500
#   powershell -NoProfile -File scripts\hover-tint-fade-onscreen.ps1 -NegativeControl   # must go red
#
# -NegativeControl drops every other changed frame from the 'declared' films
# before they are scored (a fade at half the refresh rate): the advance and
# hold checks must fail.
#
# Films go under the repo's temp\ by default (not %TEMP%): a 120 Hz film is a
# few hundred full-window bitmaps, and they are deleted after scoring unless
# -KeepFrames.

param(
    [string]$Exe = (Join-Path $PSScriptRoot '..\zig-out\bin\ghoztty.exe'),
    [string]$Spike = (Join-Path $PSScriptRoot '..\zig-out\bin\ghoztty-comp-spike.exe'),
    [string[]]$Arms = @('declared', 'stepped'),
    [int[]]$StallMs = @(0, 50, 500),
    [int]$HoldMs = 900,
    [string]$OutDir,
    [switch]$KeepFrames,
    [switch]$Trace,
    [switch]$NegativeControl
)

$ErrorActionPreference = 'Continue'
Set-StrictMode -Off

$testLib = Join-Path $PSScriptRoot '..\test\win32\lib'
. (Join-Path $testLib 'CleanSlate.ps1')
. (Join-Path $testLib 'Isolation.ps1')
. (Join-Path $testLib 'TestDesktop.ps1')
. (Join-Path $testLib 'OccludedDisplay.ps1')   # T2650: a film of an occluded display is skipped, never scored
Add-Type -AssemblyName System.Drawing

$script:passes = 0
$script:failures = 0
function Assert($name, $cond) {
    if ($cond) { "  PASS $name"; $script:passes++ }
    else { "  FAIL $name"; $script:failures++ }
}

$Exe = [System.IO.Path]::GetFullPath($Exe)
$Spike = [System.IO.Path]::GetFullPath($Spike)
if (-not (Test-Path $Exe)) { "SETUP FAIL: $Exe not found - build it first"; exit 2 }
if (-not (Test-Path $Spike)) { "SETUP FAIL: $Spike not found - zig build comp-spike -Dapp-runtime=win32 -Doptimize=Debug"; exit 2 }

. (Join-Path $PSScriptRoot 'lib\ScratchDir.ps1')
$OutDir = Resolve-ProbeOutDir -RepoPath (Join-Path $PSScriptRoot '..') -Name 'hover-tint-film' -OutDir $OutDir
New-Item -ItemType Directory -Force $OutDir | Out-Null
$OutDir = [System.IO.Path]::GetFullPath($OutDir)
$savedLocalAppData = $env:LOCALAPPDATA
$knobs = 'GHOZTTY_COMP_PRESENT', 'GHOZTTY_DEBUG_GHOST', 'GHOZTTY_TEST_NO_OCCLUSION', 'GHOZTTY_DEBUG_HOVER_TINT_FADE_STALL_MS',
    'GHOZTTY_DEBUG_HOVER_TINT_FADE_STEPPED', 'GHOZTTY_DEBUG_SIDEBAR_LEAVE_DELAY_MS'
$saved = @{}
foreach ($k in $knobs) { $saved[$k] = [Environment]::GetEnvironmentVariable($k) }

Add-Type -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
public static class HtWin {
    public delegate bool EnumProc(IntPtr h, IntPtr l);
    [DllImport("user32.dll")] public static extern bool EnumWindows(EnumProc cb, IntPtr l);
    [DllImport("user32.dll")] public static extern bool EnumChildWindows(IntPtr parent, EnumProc cb, IntPtr l);
    [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetClassName(IntPtr h, System.Text.StringBuilder s, int n);
    [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr h);
    [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] public static extern bool PostMessage(IntPtr h, uint msg, IntPtr w, IntPtr l);
    static string Cls(IntPtr h) { var sb = new System.Text.StringBuilder(64); GetClassName(h, sb, 64); return sb.ToString(); }
    public static IntPtr[] TopLevel(uint pid, string cls) {
        var list = new List<IntPtr>();
        EnumWindows((h, l) => {
            uint p; GetWindowThreadProcessId(h, out p);
            if (p == pid && IsWindowVisible(h) && Cls(h) == cls) list.Add(h);
            return true;
        }, IntPtr.Zero);
        return list.ToArray();
    }
    public static IntPtr[] Children(IntPtr parent, string cls) {
        var list = new List<IntPtr>();
        EnumChildWindows(parent, (h, l) => { if (Cls(h) == cls) list.Add(h); return true; }, IntPtr.Zero);
        return list.ToArray();
    }
    public static bool Move(IntPtr h, int x, int y) {
        return PostMessage(h, 0x0200, IntPtr.Zero, (IntPtr)(((y & 0xFFFF) << 16) | (x & 0xFFFF)));
    }
}
public static class HtScore {
    // Sum over B, G and R of |a - b| for x in [x0, w): linear in a layer's
    // level over the pane.
    public static long Dist(byte[] a, byte[] b, int stride, int x0, int w, int h) {
        long sum = 0;
        for (int y = 0; y < h; y++) {
            int row = y * stride;
            for (int x = x0; x < w; x++) {
                int i = row + x * 4;
                sum += Math.Abs(a[i] - b[i]) + Math.Abs(a[i + 1] - b[i + 1]) + Math.Abs(a[i + 2] - b[i + 2]);
            }
        }
        return sum;
    }
}
'@

function Read-Text($path) {
    if (Test-Path $path) { return [string](Get-Content $path -Raw -ErrorAction SilentlyContinue) }
    return ''
}
function Read-From($path, $from) {
    $s = Read-Text $path
    if ($s.Length -le $from) { return '' }
    return $s.Substring($from)
}
function Wait-LogFrom($path, $from, $pattern, $ms) {
    $deadline = (Get-Date).AddMilliseconds($ms)
    do {
        if ((Read-From $path $from) -match $pattern) { return $true }
        Start-Sleep -Milliseconds 100
    } while ((Get-Date) -lt $deadline)
    return $false
}

function Get-Pixels($path) {
    $bmp = New-Object System.Drawing.Bitmap $path
    try {
        $rect = New-Object System.Drawing.Rectangle(0, 0, $bmp.Width, $bmp.Height)
        $data = $bmp.LockBits($rect, [System.Drawing.Imaging.ImageLockMode]::ReadOnly, [System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
        $bytes = New-Object byte[] ($data.Stride * $bmp.Height)
        [System.Runtime.InteropServices.Marshal]::Copy($data.Scan0, $bytes, 0, $bytes.Length)
        $o = [pscustomobject]@{ W = $bmp.Width; H = $bmp.Height; Stride = $data.Stride; B = $bytes }
        $bmp.UnlockBits($data)
        return $o
    } finally { $bmp.Dispose() }
}

# pane_hue.zig's easeOut: the cubic Bezier (0,0) (0.58,1), y at time t.
function Get-EaseOut([double]$t) {
    if ($t -le 0) { return 0.0 }
    if ($t -ge 1) { return 1.0 }
    $lo = 0.0; $hi = 1.0
    for ($i = 0; $i -lt 40; $i++) {
        $m = ($lo + $hi) / 2; $v = 1 - $m
        if ((3 * $v * $m * $m * 0.58 + $m * $m * $m) -lt $t) { $lo = $m } else { $hi = $m }
    }
    $u = ($lo + $hi) / 2; $v = 1 - $u
    return 3 * $v * $u * $u + $u * $u * $u
}

# One fade inside the film: rows[$from..] going from level $a toward level $b.
# Returns $null when the film never reaches $b; else the fade's numbers and
# the index it ended on.
function Measure-Fade($rows, [int]$from, [long]$a, [long]$b, [double]$period, [bool]$thin) {
    $span = [Math]::Abs($b - $a)
    $tol = [Math]::Max(1, [long]($span / 100))
    $first = -1; $last = -1
    for ($i = $from; $i -lt $rows.Count; $i++) {
        if ($first -lt 0 -and [Math]::Abs($rows[$i].Y - $a) -gt $tol) { $first = $i }
        if ($first -ge 0 -and [Math]::Abs($rows[$i].Y - $b) -le $tol) { $last = $i; break }
    }
    if ($first -lt 0 -or $last -lt $first) { return $null }
    $steps = New-Object System.Collections.Generic.List[object]
    $steps.Add($rows[$first])
    for ($i = $first + 1; $i -le $last; $i++) {
        if ([Math]::Abs($rows[$i].Y - $steps[$steps.Count - 1].Y) -gt 0) { $steps.Add($rows[$i]) }
    }
    if ($thin) {
        $kept = New-Object System.Collections.Generic.List[object]
        for ($i = 0; $i -lt $steps.Count; $i++) { if ($i % 2 -eq 0 -or $i -eq $steps.Count - 1) { $kept.Add($steps[$i]) } }
        $steps = $kept
    }
    $refreshes = [Math]::Max(1, [Math]::Round(($steps[$steps.Count - 1].T - $steps[0].T) / $period))
    $hold = 0
    for ($i = 1; $i -lt $steps.Count; $i++) { $hold = [Math]::Max($hold, [Math]::Round(($steps[$i].T - $steps[$i - 1].T) / $period)) }
    # The first visible value counts as a jump from the value before it.
    $jump = [Math]::Abs($steps[0].Y - $a)
    for ($i = 1; $i -lt $steps.Count; $i++) { $jump = [Math]::Max($jump, [Math]::Abs($steps[$i].Y - $steps[$i - 1].Y)) }
    $advance = if ($steps.Count -gt 1) { ($steps.Count - 1) / $refreshes } else { 0 }
    return [pscustomobject]@{
        Advance = $advance; Hold = $hold; JumpPct = 100.0 * $jump / $span; Ms = $steps[$steps.Count - 1].T - $steps[0].T
        Values = $steps.Count; Refreshes = $refreshes; End = $last
        Trace = (($steps | ForEach-Object { '{0:f0}' -f (100.0 * [Math]::Abs($_.Y - $a) / $span) }) -join ' ')
    }
}

# Score one film. Fills $script:fades with In and Out (either may be $null)
# and the display period.
function Score-Film($label, $dir, [bool]$thin) {
    $script:fades = $null
    $list = @(Get-Content (Join-Path $dir 'frames.txt') | Where-Object { $_ -match '^\d' })
    if ($list.Count -lt 3) { Assert "$label.4 enough frames ($($list.Count))" $false; return }
    # The reference is the LAST frame - the pane at rest, the tint gone. The
    # film writes a frame only when DWM composes one, so its first frame is
    # already the fade's first step, never the picture before it.
    $ref = Get-Pixels (Join-Path $dir ('f{0:d4}.bmp' -f [int](($list[$list.Count - 1] -split ' ')[0])))
    $x0 = [int]($ref.W * 0.6)
    $bad = 0
    $rows = @(foreach ($line in $list) {
        $p = $line -split ' '
        $px = Get-Pixels (Join-Path $dir ('f{0:d4}.bmp' -f [int]$p[0]))
        if ($px.W -ne $ref.W -or $px.H -ne $ref.H) { $bad++; continue }
        [pscustomobject]@{ I = [int]$p[0]; T = [double]$p[1] / 10000.0; Y = [long][HtScore]::Dist($ref.B, $px.B, $px.Stride, $x0, $px.W, $px.H) }
    })
    Assert "$label.4 every frame is the window's size ($($ref.W)x$($ref.H), $bad off)" ($bad -eq 0)
    if ($Trace) { $rows | ForEach-Object { "    f$($_.I) t=$('{0:f1}' -f ($_.T - $rows[0].T)) dist=$($_.Y)" } }
    $gaps = @(for ($i = 1; $i -lt $rows.Count; $i++) { $rows[$i].T - $rows[$i - 1].T }) | Where-Object { $_ -gt 3 } | Sort-Object
    $period = if ($gaps.Count -gt 0) { [double]$gaps[0] } else { 8.333 }
    $base = $rows[$rows.Count - 1].Y
    $peak = ($rows | Measure-Object -Property Y -Maximum).Maximum
    $span = [Math]::Abs($peak - $base)
    "  frames=$($rows.Count) period_ms=$('{0:f3}' -f $period) span=$span end=$($rows[$rows.Count - 1].Y)"
    $seen = $span -gt 20000
    Assert "$label.5 the film saw the pane take the tint (span $span)" $seen
    if (-not $seen) {
        $rows | Select-Object -First 60 | ForEach-Object { "    f$($_.I) t=$('{0:f1}' -f ($_.T - $rows[0].T)) dist=$($_.Y)" }
        return
    }
    $in = Measure-Fade $rows 0 $base $peak $period $thin
    $out = if ($in) { Measure-Fade $rows ($in.End + 1) $peak $base $period $thin } else { $null }
    foreach ($f in @(@('in', $in), @('out', $out))) {
        if ($f[1]) { "  fade $($f[0]): values=$($f[1].Values) over $('{0:f1}' -f $f[1].Ms) ms = $($f[1].Refreshes) refreshes; advance=$('{0:f3}' -f $f[1].Advance) max_hold=$($f[1].Hold) max_jump=$('{0:f1}' -f $f[1].JumpPct)%"; if ($f[1].Values -le 40) { "    $($f[1].Trace)" } }
    }
    $script:fades = [pscustomobject]@{ In = $in; Out = $out; Period = $period }
}

[void](Stop-RepoGhoztty -Exe $Exe -SettleMs 600)
[void](Set-GhozttyTestIsolation -Tag 'tintfilm')
Assert-GhozttyIsolatedBuild -Exe $Exe | Out-Null
Register-RepoBuildTeardown -Exe $Exe | Out-Null
# The input desktop, on purpose: DWM composes nothing else. Every window the
# app makes is a ghost, so nothing is shown and nothing is activated.
$td = New-TestDesktop -Interactive

$shell = Join-Path $OutDir 'quiet.ps1'
Set-Content -Path $shell -Encoding ascii -Value @'
Clear-Host
[Console]::CursorVisible = $false
Start-Sleep -Seconds 3600
'@
# The command goes onto a native argv below (+split), where PowerShell 5.1
# does not escape an embedded double quote, so it carries none: the path is
# refused instead when it holds a space or a quote.
if ($shell -match '[\s"]') { throw "hover-tint film: -OutDir must not contain a space or a quote ($shell)" }
$cmd = "powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -File $shell"

try {
    foreach ($stall in $StallMs) {
    foreach ($arm in $Arms) {
        $label = "$arm@$stall"
        "== $label (GHOZTTY_COMP_PRESENT=1, GHOZTTY_DEBUG_HOVER_TINT_FADE_STEPPED=$(if ($arm -eq 'stepped') { '1' } else { 'unset' }), stall $stall ms, hold $HoldMs ms)"
        [void](Stop-RepoGhoztty -Exe $Exe -SettleMs 600)
        $dir = Join-Path $OutDir "$arm-$stall"
        if (Test-Path $dir) { Get-ChildItem $dir -File -Recurse | ForEach-Object { Remove-Item $_.FullName } }
        New-Item -ItemType Directory -Force $dir | Out-Null
        $env:LOCALAPPDATA = $dir
        $env:GHOZTTY_DEBUG_GHOST = 'bottom'
        # A ghost sits under the user's windows, so the app would park its
        # renderer as occluded (T1951) after the first frame.
        $env:GHOZTTY_TEST_NO_OCCLUSION = '1'
        $env:GHOZTTY_DEBUG_HOVER_TINT_FADE_STALL_MS = "$stall"
        $env:GHOZTTY_DEBUG_SIDEBAR_LEAVE_DELAY_MS = "$HoldMs"
        $env:GHOZTTY_COMP_PRESENT = '1'
        if ($arm -eq 'stepped') { $env:GHOZTTY_DEBUG_HOVER_TINT_FADE_STEPPED = '1' } else { Remove-Item env:GHOZTTY_DEBUG_HOVER_TINT_FADE_STEPPED -ErrorAction SilentlyContinue }
        $err = Join-Path $dir 'stderr.txt'
        $app = Start-OnTestDesktop -Exe $Exe -Arguments @(
            '--config-default-files=false', '--session-persistence=false',
            '--window-width=100', '--window-height=30', '--background=#101418',
            '--cursor-style-blink=false', '--unfocused-split-opacity=1',
            '--macos-pane-sidebar=expanded',
            "--command=$cmd", "--title=t2797-$label") -StdErr $err
        $top = $null
        for ($t = 0; $t -lt 100 -and -not $top; $t++) {
            $w = @([HtWin]::TopLevel([uint32]$app.Pid, 'GhozttyWindow'))
            if ($w.Count -gt 0) { $top = $w[0] } else { Start-Sleep -Milliseconds 200 }
        }
        Assert "$label.0 the ghost window came up" ($null -ne $top)
        if (-not $top) { continue }
        Start-Sleep -Milliseconds 1500
        # argv-audit: $cmd is a fixed command with no double quote and no trailing backslash (its path is refused above if it holds a space or quote), so it survives a native argv
        & $Exe +split '--direction=right' "--name=ht$arm$stall" "--command=$cmd" 2>$null | Out-Null
        Assert "$label.1 the panes publish their overlay trees" (Wait-LogFrom $err 0 'pane overlay tree published' 15000)
        # The split and the sidebar's relayout glide out; the shells clear and
        # hide their cursors.
        Start-Sleep -Milliseconds 2500
        $sb = @([HtWin]::Children($top, 'GhozttyPaneSidebar')) | Select-Object -First 1
        $rowsLine = @((Read-Text $err) -split "`n" | Where-Object { $_ -match 'pane sidebar rows ' }) | Select-Object -Last 1
        $items = @()
        if ($rowsLine -match 'mode=(\w+) heads=\S* items=(\S*) ') {
            $mode = $Matches[1]
            foreach ($i in ($Matches[2] -split ';' | Where-Object { $_ })) {
                if ($i -match '^g\d+([gs])@(-?\d+),(-?\d+)#(\S+)$') { $items += , @{ X = [int]$Matches[2]; Y = [int]$Matches[3] } }
            }
        }
        $items = @($items | Sort-Object { $_.Y })
        Assert "$label.2 the sidebar is up and lists both panes (mode $mode, $($items.Count) rows, hwnd $sb)" ($null -ne $sb -and $items.Count -ge 2)
        if ($null -eq $sb -or $items.Count -lt 2) { continue }
        # The new pane (right) is the last row.
        $row = $items[$items.Count - 1]
        $mark = (Read-Text $err).Length

        $fdir = Join-Path $dir 'film'
        $filmErr = Join-Path $dir 'film.txt'
        $filmMs = 1600 + 2 * $stall + $HoldMs
        $fp = Start-Process -FilePath $Spike -ArgumentList @("--film-hwnd=$([int64]$top)", "--film-dir=`"$fdir`"", "--film-ms=$filmMs") `
            -NoNewWindow -PassThru -RedirectStandardError $filmErr
        $ready = $false
        for ($t = 0; $t -lt 100 -and -not $ready; $t++) { $ready = Test-Path (Join-Path $fdir 'ready'); if (-not $ready) { Start-Sleep -Milliseconds 50 } }
        Assert "$label.3 the film started" $ready
        Start-Sleep -Milliseconds 300
        # A posted move over the right pane's row: no real pointer moves.
        [void][HtWin]::Move($sb, $row.X, $row.Y)
        [void]$fp.WaitForExit(60000)
        $filmOut = (Read-Text $filmErr).Trim()
        "  $filmOut"
        Assert "$label.3a the film finished" ($filmOut -match '^FILM ok')
        Assert "$label.3b the hover handed the right pane its tint, as a visual (log)" (Wait-LogFrom $err $mark 'hover tint shown as visual rgb=' 2000)
        Assert "$label.3c the leave was held $HoldMs ms and then let go (log)" (Wait-LogFrom $err $mark "pane sidebar leave deferred ms=$($HoldMs)[\s\S]*pane sidebar deferred leave fired" 3000)
        $comp = if ($arm -eq 'declared') { 'compositor=true ui_steps=0' } else { 'compositor=false ui_steps=[1-9]' }
        Assert "$label.3d the fade in took the $arm path (log)" (Wait-LogFrom $err $mark "hover tint fade done alpha=255 ms=\d+ $comp" 3000)
        Assert "$label.3e ... and so did the fade out (log)" (Wait-LogFrom $err $mark "hover tint fade done alpha=0 ms=\d+ $comp" 3000)
        if ($stall -gt 0) { Assert "$label.3f the UI thread stalled $stall ms as each fade began (log)" (Wait-LogFrom $err $mark "hover tint debug stall ms=$($stall)[\s\S]*hover tint debug stall ms=$($stall)" 1000) }

        Score-Film $label $fdir ($NegativeControl -and $arm -eq 'declared')
        $f = $script:fades
        if ($f) {
            $expected = @{ in = 120; out = 200 }
            foreach ($which in @('in', 'out')) {
                $r = if ($which -eq 'in') { $f.In } else { $f.Out }
                if ($arm -eq 'declared') {
                    Assert "$label.6$which the film saw the whole fade $which" ($null -ne $r)
                    if (-not $r) { continue }
                    # The curve's own largest step at this refresh: its first.
                    $curve = 100.0 * (Get-EaseOut ($f.Period / $expected[$which]))
                    $cap = [Math]::Min(49.0, $curve + 10)
                    Assert "$label.7$which the compositor fade advanced on every refresh (advance $('{0:f3}' -f $r.Advance) >= 0.98)" ($r.Advance -ge 0.98)
                    Assert "$label.8$which ... and no value was held past one refresh (max hold $($r.Hold))" ($r.Hold -le 1)
                    Assert "$label.9$which ... and it took about the fade's $($expected[$which]) ms ($('{0:f0}' -f $r.Ms) ms), not the stall's length" ($r.Ms -lt $expected[$which] + 100)
                    Assert "$label.10$which ... and moved in small steps (max jump $('{0:f1}' -f $r.JumpPct)% <= $('{0:f1}' -f $cap)%, the curve's first step $('{0:f1}' -f $curve)%)" ($r.JumpPct -le $cap)
                } elseif ($stall -ge 100) {
                    # A frozen fade snaps: the film sees one or two values.
                    $snapped = ($null -eq $r) -or ($r.JumpPct -ge 50)
                    $j = if ($r) { '{0:f1}%' -f $r.JumpPct } else { 'no fade frames' }
                    Assert "$label.6$which control: the stepped fade $which froze through the stall and snapped (max jump $j >= 50%)" $snapped
                }
            }
        }

        $fgPid = [uint32]0
        [void][HtWin]::GetWindowThreadProcessId([HtWin]::GetForegroundWindow(), [ref]$fgPid)
        Assert "$label.F the ghost never took the foreground (fg pid $fgPid)" ($fgPid -ne [uint32]$app.Pid)
        if (-not $KeepFrames) { Get-ChildItem $fdir -Filter 'f*.bmp' -ErrorAction SilentlyContinue | ForEach-Object { Remove-Item $_.FullName } }
    }
    }
} finally {
    foreach ($k in $knobs) {
        if ($null -ne $saved[$k]) { Set-Item "env:$k" $saved[$k] } else { Remove-Item "env:$k" -ErrorAction SilentlyContinue }
    }
    [void](Stop-RepoGhoztty -Exe $Exe -SettleMs 600)
    Remove-TestDesktop | Out-Null
    $env:LOCALAPPDATA = $savedLocalAppData
}

"  films kept in $OutDir"
Exit-IfOccludedDisplay -Root $OutDir
if ($script:failures -eq 0) { "ALL PASS ($script:passes)"; exit 0 }
"$script:failures FAILURE(S), $script:passes pass"
exit 1
