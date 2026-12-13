# On-screen oracle for the desk on the chrome compositor (tracker T2509).
#
# With GHOZTTY_COMP_CHROME=1 the window stops blitting the desk (the gradient,
# every card's shadow, corners and rim) into its own pixels and uploads it into
# the chrome host's bottom composition visual instead. The window's pixels
# under that visual are then never painted, so the only way the desk can be on
# screen in that arm is through the visual - which is what makes a pixel match
# against the GDI desk a proof rather than a coincidence.
#
# Same filming technique as comp-chrome-onscreen.ps1 (T2508): a GHOST window
# on the input desktop (GHOZTTY_DEBUG_GHOST=bottom: opaque, never activates,
# bottom of the z-order), one whole frame taken with Windows.Graphics.Capture
# by ghoztty-comp-spike.exe --grab-hwnd. Each arm builds the same window: a
# named window split in two, both panes cleared, cursor blink off.
#
# Arms:
#   - gdi:    knob off. The reference picture.
#   - visual: knob on. The log says the desk visual attached and took uploads;
#             the frame matches gdi's to within rounding.
#   - fill:   knob on with the debug test fill (the desk stays GDI under a
#             magenta visual). Only used by -NegativeControl, which scores it
#             as the visual arm: the match must then FAIL, or the comparison
#             cannot tell a desk from no desk.
#   - freeze: knob on with GHOZTTY_COMP_CHROME_CAPTION_FREEZE (the caption
#             visual drops every dirty-rect upload). Only used by
#             -NegativeControl, which scores its PRESSED frame as the visual
#             arm's: the caption match must then FAIL, or a band that stopped
#             updating after its first upload would pass.
#
# The caption band (T2543): with the desk on the compositor the caption and
# tab bar paint into a mirror and go up as a visual above the desk, so the
# window's own band is never painted either. Each arm is grabbed twice: at
# rest, and after a posted WM_NCLBUTTONDOWN on the minimize button (a press
# survives the pointer being elsewhere, unlike a hover) - the pressed slab is
# a dirty-rect upload, and its frame must match GDI's too, band rows included.
#
# The tab strip and a hover (T2547): every arm's window carries TWO tabs, so
# the band holds a tab strip - opened by a posted F9 (bound to new_tab; no CLI
# verb opens a tab) and stepped back to the split tab with F8, posted straight
# at a pane so nothing takes the foreground. And between the rest and the
# press grabs a third frame is taken with maximize HOVERED: a posted
# WM_NCMOUSEMOVE that GHOZTTY_COMP_CHROME_HOLD_HOVER keeps latched through the
# leave the real cursor sends (without it the hovered band is never painted at
# all). The hover is a dirty-rect upload too, so the freeze arm must miss it.
#
# The translucent pair (T2541): the same window at --background-opacity=0.8
# (blur off). There the desk goes up premultiplied over window pixels cleared
# under it, and the caption band stays GDI.
#   - tgdi:    knob off, translucent. The reference.
#   - tvisual: knob on, translucent. The log says the desk visual attached
#              premultiplied and cleared the window under it; the frame
#              matches tgdi's. WGC films the window alone, so the backdrop
#              behind it is no variable: what is compared is the window's
#              own composite.
#   - tfill:   the test fill over a translucent window, scored as tvisual
#              under -NegativeControl.
#
#   powershell -NoProfile -File scripts\comp-desk-onscreen.ps1
#   powershell -NoProfile -File scripts\comp-desk-onscreen.ps1 -NegativeControl   # must go red

param(
    [string]$Exe = (Join-Path $PSScriptRoot '..\zig-out\bin\ghoztty.exe'),
    [string]$Spike = (Join-Path $PSScriptRoot '..\zig-out\bin\ghoztty-comp-spike.exe'),
    [string]$OutDir,
    # Pixels whose largest channel differs by more than this count as differing.
    [int]$Tolerance = 12,
    # The share of the frame allowed to differ (cursor, text rasterisation).
    [double]$MaxDiffShare = 0.002,
    [switch]$NegativeControl
)

$ErrorActionPreference = 'Continue'
Set-StrictMode -Off
$Exe = [IO.Path]::GetFullPath($Exe)
$Spike = [IO.Path]::GetFullPath($Spike)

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

if (-not (Test-Path $Exe)) { "SETUP FAIL: $Exe not found - build it first"; exit 2 }
if (-not (Test-Path $Spike)) { "SETUP FAIL: $Spike not found - zig build comp-spike -Doptimize=Debug"; exit 2 }

. (Join-Path $PSScriptRoot 'lib\ScratchDir.ps1')
$OutDir = Resolve-ProbeOutDir -RepoPath (Join-Path $PSScriptRoot '..') -Name 'comp-desk-onscreen' -OutDir $OutDir
New-Item -ItemType Directory -Force $OutDir | Out-Null
$savedLocalAppData = $env:LOCALAPPDATA
$knobs = 'GHOZTTY_COMP_CHROME', 'GHOZTTY_COMP_CHROME_TEST_FILL', 'GHOZTTY_COMP_CHROME_CAPTION_FREEZE', 'GHOZTTY_COMP_CHROME_HOLD_HOVER', 'GHOZTTY_DEBUG_GHOST', 'GHOZTTY_TEST_NO_OCCLUSION'
$saved = @{}
foreach ($k in $knobs) { $saved[$k] = [Environment]::GetEnvironmentVariable($k) }

Add-Type -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
public static class DeskGhost {
    public delegate bool EnumProc(IntPtr h, IntPtr l);
    [DllImport("user32.dll")] public static extern bool EnumWindows(EnumProc cb, IntPtr l);
    [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetClassName(IntPtr h, System.Text.StringBuilder s, int n);
    [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr h);
    [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] public static extern bool PostMessage(IntPtr h, uint msg, IntPtr w, IntPtr l);
    [DllImport("user32.dll")] public static extern bool EnumChildWindows(IntPtr p, EnumProc cb, IntPtr l);
    // Visible descendants of `parent` of class `cls`: the panes.
    public static IntPtr[] Children(IntPtr parent, string cls) {
        var list = new List<IntPtr>();
        EnumChildWindows(parent, (h, l) => {
            var sb = new System.Text.StringBuilder(64);
            GetClassName(h, sb, 64);
            if (sb.ToString() == cls && IsWindowVisible(h)) list.Add(h);
            return true;
        }, IntPtr.Zero);
        return list.ToArray();
    }
    // A bare key (no modifiers) posted down then up at `h`: WM_KEYDOWN and
    // WM_KEYUP with the scan code and the up transition bits.
    public static void PostKey(IntPtr h, int vk, int scan) {
        long down = 1L | ((long)scan << 16);
        long up = down | (1L << 30) | (1L << 31);
        PostMessage(h, 0x100, (IntPtr)vk, (IntPtr)down);
        PostMessage(h, 0x101, (IntPtr)vk, (IntPtr)up);
    }
    // Rows [0, rows) only: the caption band.
    public static int DiffRows(byte[] a, byte[] b, int w, int rows, int stride, int tol) {
        return Diff(a, b, w, rows, stride, tol);
    }
    public static IntPtr[] TopLevel(uint pid, string cls) {
        var list = new List<IntPtr>();
        EnumWindows((h, l) => {
            uint p; GetWindowThreadProcessId(h, out p);
            if (p == pid && IsWindowVisible(h)) {
                var sb = new System.Text.StringBuilder(64);
                GetClassName(h, sb, 64);
                if (sb.ToString() == cls) list.Add(h);
            }
            return true;
        }, IntPtr.Zero);
        return list.ToArray();
    }
    // Pixels whose largest channel differs by more than tol.
    public static int Diff(byte[] a, byte[] b, int w, int h, int stride, int tol) {
        int n = 0;
        for (int y = 0; y < h; y++) for (int x = 0, o = y * stride; x < w; x++, o += 4) {
            int d = Math.Max(Math.Abs(a[o] - b[o]), Math.Max(Math.Abs(a[o + 1] - b[o + 1]), Math.Abs(a[o + 2] - b[o + 2])));
            if (d > tol) n++;
        }
        return n;
    }
    // Near-black pixels: what never-painted window pixels read as.
    public static int Black(byte[] b, int w, int h, int stride) {
        int n = 0;
        for (int y = 0; y < h; y++) for (int x = 0, o = y * stride; x < w; x++, o += 4)
            if (b[o] + b[o + 1] + b[o + 2] <= 6) n++;
        return n;
    }
}
'@

function Get-Pixels($path) {
    $bmp = New-Object System.Drawing.Bitmap $path
    $rect = New-Object System.Drawing.Rectangle(0, 0, $bmp.Width, $bmp.Height)
    $data = $bmp.LockBits($rect, [System.Drawing.Imaging.ImageLockMode]::ReadOnly, [System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
    $bytes = New-Object byte[] ($data.Stride * $bmp.Height)
    [System.Runtime.InteropServices.Marshal]::Copy($data.Scan0, $bytes, 0, $bytes.Length)
    $o = [pscustomobject]@{ W = $bmp.Width; H = $bmp.Height; Stride = $data.Stride; B = $bytes }
    $bmp.UnlockBits($data); $bmp.Dispose()
    return $o
}

function Read-Text($path) {
    if (Test-Path $path) { return [string](Get-Content $path -Raw -ErrorAction SilentlyContinue) }
    return ''
}

# The named window's tab count, from +list --json; -1 when it cannot be read.
# Through cmd's redirect, as about-links.ps1 does: a PowerShell capture of the
# exe by its explicit path can come back empty.
function Get-DeskTabCount {
    $tmp = Join-Path $OutDir 'list.json'
    Remove-Item $tmp -ErrorAction SilentlyContinue
    cmd /c "`"$Exe`" +list --json > `"$tmp`" 2>nul" | Out-Null
    $raw = Read-Text $tmp
    try { $j = $raw | ConvertFrom-Json } catch { return -1 }
    $wins = @($j.data.windows | ForEach-Object { $_ })
    $w = $wins | Where-Object { $_.target -eq 'desk' } | Select-Object -First 1
    if (-not $w) { return -1 }
    return @($w.tabs | ForEach-Object { $_ }).Count
}

# One WGC frame of $hwnd into $dir\$name.bmp; returns the pixels or $null.
function Get-Grab($hwnd, $dir, $name, $label) {
    $path = Join-Path $dir "$name.bmp"
    $errPath = Join-Path $dir "$name.txt"
    $gp = Start-Process -FilePath $Spike -ArgumentList @("--grab-hwnd=$([int64]$hwnd)", "--out=`"$path`"") `
        -NoNewWindow -PassThru -RedirectStandardError $errPath
    [void]$gp.WaitForExit(15000)
    $out = (Read-Text $errPath).Trim()
    "  ${label}: $out" | Write-Host
    if ($out -match '^GRAB ok' -and (Test-Path $path)) { return Get-Pixels $path }
    return $null
}

function Wait-Log($path, $pattern, $timeoutMs) {
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    while ($sw.ElapsedMilliseconds -lt $timeoutMs) {
        if ((Read-Text $path) -match $pattern) { return $true }
        Start-Sleep -Milliseconds 200
    }
    return $false
}

$arms = @('gdi', 'visual', 'tgdi', 'tvisual')
if ($NegativeControl) { $arms += 'fill', 'freeze', 'tfill' }

[void](Stop-RepoGhoztty -Exe $Exe -SettleMs 600)
[void](Set-GhozttyTestIsolation -Tag 'deskonscreen')
Assert-GhozttyIsolatedBuild -Exe $Exe | Out-Null
Register-RepoBuildTeardown -Exe $Exe | Out-Null
$td = New-TestDesktop -Interactive

$grabs = @{}
$presses = @{}
$hovers = @{}
$logs = @{}
$script:bandH = 0
$script:bandH0 = 0
try {
    foreach ($arm in $arms) {
        "== arm '$arm'"
        [void](Stop-RepoGhoztty -Exe $Exe -SettleMs 600)
        $dir = Join-Path $OutDir $arm
        New-Item -ItemType Directory -Force $dir | Out-Null
        $env:LOCALAPPDATA = $dir
        $env:GHOZTTY_DEBUG_GHOST = 'bottom'
        $env:GHOZTTY_TEST_NO_OCCLUSION = '1'
        # Every arm holds the hover, the reference included (T2547).
        $env:GHOZTTY_COMP_CHROME_HOLD_HOVER = '1'
        Remove-Item env:GHOZTTY_COMP_CHROME, env:GHOZTTY_COMP_CHROME_TEST_FILL, env:GHOZTTY_COMP_CHROME_CAPTION_FREEZE -ErrorAction SilentlyContinue
        $translucent = $arm.StartsWith('t')
        if ($arm -ne 'gdi' -and $arm -ne 'tgdi') { $env:GHOZTTY_COMP_CHROME = '1' } else { $env:GHOZTTY_COMP_CHROME = '0' }  # T3954: off is the explicit opt-out now
        if ($arm -eq 'fill' -or $arm -eq 'tfill') { $env:GHOZTTY_COMP_CHROME_TEST_FILL = '1' }
        if ($arm -eq 'freeze') { $env:GHOZTTY_COMP_CHROME_CAPTION_FREEZE = '1' }
        $err = Join-Path $dir 'stderr.txt'
        $logs[$arm] = $err
        $appArgs = @(
            '--config-default-files=false', '--session-persistence=false',
            '--window-width=110', '--window-height=30', '--background=#101418',
            '--cursor-style-blink=false', '--title=t2509-desk',
            '--keybind=f9=new_tab', '--keybind=f8=previous_tab')
        if ($translucent) { $appArgs += '--background-opacity=0.8', '--background-blur=false' }
        $app = Start-OnTestDesktop -Exe $Exe -Arguments $appArgs -StdErr $err
        $top = $null
        for ($t = 0; $t -lt 100 -and -not $top; $t++) {
            $w = @([DeskGhost]::TopLevel([uint32]$app.Pid, 'GhozttyWindow'))
            if ($w.Count -gt 0) { $top = $w[0] } else { Start-Sleep -Milliseconds 200 }
        }
        Assert "$arm.0 the ghost window came up" ($null -ne $top)
        if (-not $top) { continue }
        & $Exe +new-window '--target=desk' 2>$null | Out-Null
        $hw = $null
        for ($t = 0; $t -lt 50 -and -not $hw; $t++) {
            $hw = @([DeskGhost]::TopLevel([uint32]$app.Pid, 'GhozttyWindow') | Where-Object { $_ -ne $top }) | Select-Object -First 1
            if (-not $hw) { Start-Sleep -Milliseconds 200 }
        }
        Assert "$arm.1 the named window came up" ($null -ne $hw)
        if (-not $hw) { continue }
        & $Exe +split '--target=desk' '--direction=right' '--name=desk-right' 2>$null | Out-Null
        Start-Sleep -Milliseconds 1500
        foreach ($p in 'desk', 'desk-right') { & $Exe +send-keys "--target=$p" 'cls' Enter 2>$null | Out-Null }
        Start-Sleep -Milliseconds 2000

        # The second tab (T2547): F9 (new_tab) posted at a pane, then F8
        # (previous_tab) back to the split, so the band carries a tab strip
        # and the panes are the two cleared ones. VK_F9 0x78 scan 0x43,
        # VK_F8 0x77 scan 0x42.
        $panes = @([DeskGhost]::Children($hw, 'GhozttyTerminal'))
        if ($panes.Count -gt 0) { [DeskGhost]::PostKey($panes[0], 0x78, 0x43) }
        $tabs = -1
        for ($t = 0; $t -lt 25; $t++) {
            $tabs = Get-DeskTabCount
            if ($tabs -ge 2) { break }
            Start-Sleep -Milliseconds 200
        }
        Assert "$arm.T1 a second tab opened ($tabs tab(s))" ($tabs -eq 2)
        Start-Sleep -Milliseconds 1500
        $panes = @([DeskGhost]::Children($hw, 'GhozttyTerminal'))
        if ($panes.Count -gt 0) { [DeskGhost]::PostKey($panes[0], 0x77, 0x42) }
        $back = $false
        for ($t = 0; $t -lt 25 -and -not $back; $t++) {
            Start-Sleep -Milliseconds 200
            $back = (@([DeskGhost]::Children($hw, 'GhozttyTerminal')).Count -eq 2)
        }
        Assert "$arm.T2 back on the split tab (two panes showing)" $back
        Start-Sleep -Milliseconds 1500

        if ($arm -eq 'visual' -or $arm -eq 'freeze') {
            Assert "$arm.2 the desk visual attached" (Wait-Log $err 'chrome desk visual attached' 10000)
            Assert "$arm.3 the desk never fell back to GDI" ((Read-Text $err) -notmatch 'chrome desk visual (failed|detached)')
            Assert "$arm.3c the caption visual attached above it" (Wait-Log $err 'chrome caption visual attached' 10000)
            Assert "$arm.3d the caption never fell back to GDI" ((Read-Text $err) -notmatch 'chrome caption visual (failed|detached)')
            if ((Read-Text $err) -match 'chrome caption visual attached: (\d+)x(\d+)') { $script:bandH = [int]$Matches[2]; $script:bandH0 = $script:bandH }
            # The tab strip can resize the band after it attached: the last
            # surface size wins (T2547).
            $sizes = @([regex]::Matches((Read-Text $err), 'chrome caption surface: (\d+)x(\d+)'))
            if ($sizes.Count -gt 0) { $script:bandH = [int]$sizes[$sizes.Count - 1].Groups[2].Value }
        } elseif ($arm -eq 'tvisual') {
            Assert "$arm.2 the desk visual attached on the translucent window" (Wait-Log $err 'chrome desk visual attached' 10000)
            Assert "$arm.3 its surface is premultiplied" (Wait-Log $err 'chrome desk visual alpha: premultiplied' 5000)
            Assert "$arm.3b the window's own pixels under it were cleared" (Wait-Log $err 'chrome desk visual over a translucent window: cleared' 5000)
            Assert "$arm.3c the desk never fell back to GDI" ((Read-Text $err) -notmatch 'chrome desk visual (failed|detached)')
            Assert "$arm.3d the window is translucent" ((Read-Text $err) -match 'window translucent=true')
        } elseif ($arm -eq 'fill' -or $arm -eq 'tfill') {
            Assert "$arm.2 the test fill is up (the desk stays GDI under it)" (Wait-Log $err 'chrome composition test fill attached' 10000)
        } else {
            Assert "$arm.2 knob off: no chrome host" ((Read-Text $err) -notmatch 'chrome composition')
        }

        $fgPid = [uint32]0
        [void][DeskGhost]::GetWindowThreadProcessId([DeskGhost]::GetForegroundWindow(), [ref]$fgPid)
        Assert "$arm.F the ghost never took the foreground (fg pid $fgPid)" ($fgPid -ne [uint32]$app.Pid)

        $bmpPath = Join-Path $dir 'grab.bmp'
        $grabErr = Join-Path $dir 'grab.txt'
        $gp = Start-Process -FilePath $Spike -ArgumentList @("--grab-hwnd=$([int64]$hw)", "--out=`"$bmpPath`"") `
            -NoNewWindow -PassThru -RedirectStandardError $grabErr
        [void]$gp.WaitForExit(15000)
        $grabOut = (Read-Text $grabErr).Trim()
        "  $grabOut"
        Assert "$arm.4 WGC grabbed a frame of the ghost" ($grabOut -match '^GRAB ok' -and (Test-Path $bmpPath))
        if (Test-Path $bmpPath) { $grabs[$arm] = Get-Pixels $bmpPath }
        # The translucent pair's caption band stays GDI: no press to score.
        if ($translucent) { continue }

        # The hover (T2547): WM_NCMOUSEMOVE (0xA0) with HTMAXBUTTON (9),
        # latched by GHOZTTY_COMP_CHROME_HOLD_HOVER through the leave.
        [void][DeskGhost]::PostMessage($hw, 0xA0, [IntPtr]9, [IntPtr]::Zero)
        Start-Sleep -Milliseconds 1200
        $h = Get-Grab $hw $dir 'hover' 'hover'
        Assert "$arm.H WGC grabbed the hovered frame" ($null -ne $h)
        if ($h) { $hovers[$arm] = $h }

        # The press: WM_NCLBUTTONDOWN (0xA1) with HTMINBUTTON (8). Never
        # released, so the slab stays pressed for the grab.
        [void][DeskGhost]::PostMessage($hw, 0xA1, [IntPtr]8, [IntPtr]::Zero)
        Start-Sleep -Milliseconds 1200
        $pressPath = Join-Path $dir 'press.bmp'
        $pressErr = Join-Path $dir 'press.txt'
        $gp = Start-Process -FilePath $Spike -ArgumentList @("--grab-hwnd=$([int64]$hw)", "--out=`"$pressPath`"") `
            -NoNewWindow -PassThru -RedirectStandardError $pressErr
        [void]$gp.WaitForExit(15000)
        $pressOut = (Read-Text $pressErr).Trim()
        "  press: $pressOut"
        Assert "$arm.5 WGC grabbed the pressed frame" ($pressOut -match '^GRAB ok' -and (Test-Path $pressPath))
        if (Test-Path $pressPath) { $presses[$arm] = Get-Pixels $pressPath }
    }
} finally {
    foreach ($k in $knobs) {
        if ($null -ne $saved[$k]) { Set-Item "env:$k" $saved[$k] } else { Remove-Item "env:$k" -ErrorAction SilentlyContinue }
    }
    [void](Stop-RepoGhoztty -Exe $Exe -SettleMs 600)
    Remove-TestDesktop | Out-Null
    $env:LOCALAPPDATA = $savedLocalAppData
}

# Score: the visual arm's frame (the fill arm's under -NegativeControl)
# against the GDI reference.
$ref = $grabs['gdi']
$src = if ($NegativeControl) { 'fill' } else { 'visual' }
$g = $grabs[$src]
if (-not $ref -or -not $g) {
    Assert "match.0 both frames to compare" $false
} elseif ($ref.W -ne $g.W -or $ref.H -ne $g.H) {
    Assert "match.0 the frames are the same size ($($ref.W)x$($ref.H) vs $($g.W)x$($g.H))" $false
} else {
    $total = $g.W * $g.H
    $diff = [DeskGhost]::Diff($ref.B, $g.B, $g.W, $g.H, $g.Stride, $Tolerance)
    $blackRef = [DeskGhost]::Black($ref.B, $ref.W, $ref.H, $ref.Stride)
    $black = [DeskGhost]::Black($g.B, $g.W, $g.H, $g.Stride)
    "  $src vs gdi: $($g.W)x$($g.H) differing=$diff ($('{0:P2}' -f ($diff / [double]$total))) black=$black (gdi $blackRef)"
    Assert "match.1 the $src frame's desk matches the GDI desk (<= $('{0:P1}' -f $MaxDiffShare) differ by > $Tolerance)" ($diff -le $total * $MaxDiffShare)
    Assert "match.2 no never-painted (black) pixels beyond the GDI frame's" ($black -le $blackRef + $total * 0.001)
}

# The caption band at rest and pressed (T2543): the pressed frame is the
# visual arm's (the freeze arm's under -NegativeControl).
$psrc = if ($NegativeControl) { 'freeze' } else { 'visual' }
$pref = $presses['gdi']
$pg = $presses[$psrc]
Assert "band.0 the caption band's height came from the log ($script:bandH rows)" ($script:bandH -gt 0)
# The second tab's strip resizes the band after it attached: the scored rows
# are the grown band, so the strip is inside the match (T2547).
Assert "band.S the tab strip grew the band ($script:bandH0 -> $script:bandH rows)" ($script:bandH -gt $script:bandH0)
if ($pref -and $ref -and $script:bandH -gt 0 -and $pref.W -eq $ref.W -and $pref.H -eq $ref.H) {
    # Positive control: the press is visible at all in the GDI picture.
    $moved = [DeskGhost]::DiffRows($ref.B, $pref.B, $ref.W, $script:bandH, $ref.Stride, $Tolerance)
    "  gdi rest vs pressed band: differing=$moved"
    Assert "band.1 the press changes the GDI caption band (positive control)" ($moved -gt 20)
}
if ($ref -and $g -and $script:bandH -gt 0 -and $ref.W -eq $g.W -and $ref.H -eq $g.H) {
    $bd = [DeskGhost]::DiffRows($ref.B, $g.B, $g.W, $script:bandH, $g.Stride, $Tolerance)
    "  $src vs gdi band at rest: differing=$bd of $($g.W * $script:bandH)"
    Assert "band.2 the $src caption band at rest matches GDI's" ($bd -le $g.W * $script:bandH * $MaxDiffShare)
}
if (-not $pref -or -not $pg) {
    Assert "press.0 both pressed frames to compare" $false
} elseif ($pref.W -ne $pg.W -or $pref.H -ne $pg.H) {
    Assert "press.0 the pressed frames are the same size" $false
} else {
    $ptotal = $pg.W * $pg.H
    $pd = [DeskGhost]::Diff($pref.B, $pg.B, $pg.W, $pg.H, $pg.Stride, $Tolerance)
    "  $psrc vs gdi pressed: differing=$pd ($('{0:P2}' -f ($pd / [double]$ptotal)))"
    Assert "press.1 the $psrc pressed frame matches GDI's" ($pd -le $ptotal * $MaxDiffShare)
    if ($script:bandH -gt 0) {
        $pbd = [DeskGhost]::DiffRows($pref.B, $pg.B, $pg.W, $script:bandH, $pg.Stride, $Tolerance)
        "  $psrc vs gdi pressed band: differing=$pbd of $($pg.W * $script:bandH)"
        Assert "press.2 the $psrc pressed caption band matches GDI's (a dirty-rect upload)" ($pbd -le $pg.W * $script:bandH * $MaxDiffShare)
    }
}
# The hovered band (T2547), scored like the press: the visual arm's (the freeze
# arm's under -NegativeControl) against GDI's, after a positive control that
# the hover reached the GDI picture at all.
$href = $hovers['gdi']
$hg = $hovers[$psrc]
if ($href -and $ref -and $script:bandH -gt 0 -and $href.W -eq $ref.W -and $href.H -eq $ref.H) {
    $hmoved = [DeskGhost]::DiffRows($ref.B, $href.B, $ref.W, $script:bandH, $ref.Stride, $Tolerance)
    "  gdi rest vs hovered band: differing=$hmoved"
    Assert "hover.0 the held hover changes the GDI caption band (positive control)" ($hmoved -gt 20)
}
if (-not $href -or -not $hg) {
    Assert "hover.0b both hovered frames to compare" $false
} elseif ($href.W -ne $hg.W -or $href.H -ne $hg.H) {
    Assert "hover.0b the hovered frames are the same size" $false
} else {
    $htotal = $hg.W * $hg.H
    $hd = [DeskGhost]::Diff($href.B, $hg.B, $hg.W, $hg.H, $hg.Stride, $Tolerance)
    "  $psrc vs gdi hovered: differing=$hd ($('{0:P2}' -f ($hd / [double]$htotal)))"
    Assert "hover.1 the $psrc hovered frame matches GDI's" ($hd -le $htotal * $MaxDiffShare)
    if ($script:bandH -gt 0) {
        $hbd = [DeskGhost]::DiffRows($href.B, $hg.B, $hg.W, $script:bandH, $hg.Stride, $Tolerance)
        "  $psrc vs gdi hovered band: differing=$hbd of $($hg.W * $script:bandH)"
        Assert "hover.2 the $psrc hovered caption band matches GDI's (a dirty-rect upload)" ($hbd -le $hg.W * $script:bandH * $MaxDiffShare)
    }
}
# The translucent pair (T2541): tvisual (tfill under -NegativeControl) against
# tgdi, after a positive control that the opacity reached the picture at all.
$tref = $grabs['tgdi']
$tsrc = if ($NegativeControl) { 'tfill' } else { 'tvisual' }
$tg = $grabs[$tsrc]
if ($ref -and $tref -and $ref.W -eq $tref.W -and $ref.H -eq $tref.H) {
    $op = [DeskGhost]::Diff($ref.B, $tref.B, $ref.W, $ref.H, $ref.Stride, $Tolerance)
    "  tgdi vs gdi (the opacity's own effect): differing=$op"
    Assert "tmatch.0 the translucent GDI frame differs from the opaque one (positive control)" ($op -gt $ref.W * $ref.H * 0.05)
}
if (-not $tref -or -not $tg) {
    Assert "tmatch.0b both translucent frames to compare" $false
} elseif ($tref.W -ne $tg.W -or $tref.H -ne $tg.H) {
    Assert "tmatch.0b the translucent frames are the same size ($($tref.W)x$($tref.H) vs $($tg.W)x$($tg.H))" $false
} else {
    $ttotal = $tg.W * $tg.H
    $tdiff = [DeskGhost]::Diff($tref.B, $tg.B, $tg.W, $tg.H, $tg.Stride, $Tolerance)
    "  $tsrc vs tgdi: $($tg.W)x$($tg.H) differing=$tdiff ($('{0:P2}' -f ($tdiff / [double]$ttotal)))"
    Assert "tmatch.1 the $tsrc frame's translucent desk matches the GDI one" ($tdiff -le $ttotal * $MaxDiffShare)
}
"  grabs kept in $OutDir"
Exit-IfOccludedDisplay -Root $OutDir
if ($script:failures -eq 0) { "ALL PASS ($script:passes)"; exit 0 }
"$script:failures FAILURE(S), $script:passes pass"
exit 1
