# T3288 acceptance: the About box's labelled rows paint right in BOTH themes.
# Non-interactive; exits nonzero on any failure. Only touches ghoztty
# processes from zig-out.
#
# T1556 gave ConfirmDialog an `Options.rows` band - a right-aligned label
# STATIC and a read-only value EDIT per row - and the About box uses it.
# ipc-version.ps1 section 3 reads every row back and asserts the columns line
# up, but never looks at a pixel. A read-only EDIT takes its colors from
# WM_CTLCOLORSTATIC (`ConfirmDialog.isRowValue` -> `p.secondary` on `p.bg`);
# nothing proved it does not paint as a white well on a dark dialog, or in the
# body color instead of the secondary one.
#
# Covers, once with `--window-theme=light` and once with `--window-theme=dark`:
#   1. The dialog surface is on the theme's side of light/dark (the leg took).
#   2. Every value cell's background IS the dialog surface (its dominant
#      color, measured over the cell's own rect).
#   3. Every value cell's ink peaks at the panel SECONDARY color derived from
#      that surface (lib\ColorMath.ps1 mirrors panel_theme.zig), not the body
#      color - and every label's ink peaks at the body color, which is the
#      in-script positive control that the peak measure can tell them apart.
#   4. The oracle bites: the same scorer run on a copy of the real capture
#      with each value cell planted with the default EDIT background
#      (COLOR_WINDOW, or COLOR_3DFACE where that would match the surface) and
#      with the value ink recolored to the body color must say FAIL.
#
# -NegativeControl scores the PLANTED capture as if it were the real one, so
# the run MUST fail.
#
# Child controls are not reliably part of their parent's capture (T1404: about
# one -Sync capture in four to ten misses a child's paint), so the probe
# recaptures until every label and value cell shows ink, and judges that one.
#
# Runs on a BACKGROUND Win32 desktop (lib\TestDesktop.ps1); never takes the
# user's foreground - asserted at the end, not assumed.
#
#   powershell -NoProfile -File test\win32\about-rows-theme.ps1
param(
    [string]$Exe = 'D:\git\ghoztty\zig-out\bin\ghoztty.exe',
    [string]$Repo = 'D:\git\ghoztty',
    [switch]$NegativeControl,
    [switch]$Interactive
)

$ErrorActionPreference = 'Continue'

# T1511: the shared scorer; the dot-source arms the run.
. (Join-Path $PSScriptRoot 'lib\TestScore.ps1')

$script:failures = 0
$script:passes = 0
$script:skipped = 0
$env:GHOZTTY_PIPE_SUFFIX = "-aboutrowstest$PID"

. (Join-Path $PSScriptRoot 'lib\TestDesktop.ps1')
. (Join-Path $PSScriptRoot 'lib\ColorMath.ps1')
. (Join-Path $PSScriptRoot 'lib\CleanSlate.ps1')
Add-Type -AssemblyName System.Drawing

if (-not ('T3288.SysColor' -as [type])) {
    Add-Type -Namespace T3288 -Name SysColor -MemberDefinition @'
[DllImport("user32.dll")] public static extern uint GetSysColor(int nIndex);
[DllImport("user32.dll")] public static extern bool IsWindow(System.IntPtr hWnd);
'@
}

function Assert($name, $cond) {
    if ($cond) { "  PASS $name"; $script:passes++ } else { "  FAIL $name"; $script:failures++ }
}

function Stop-DebugGhoztty {
    Reset-GhozttyTestState -Exe $Exe -SettleMs 1000 | Out-Null
}

# A COLORREF (0x00BBGGRR) as @(r, g, b).
function ConvertFrom-ColorRef([uint32]$Ref) {
    return , @([int]($Ref -band 0xFF), [int](($Ref -shr 8) -band 0xFF), [int](($Ref -shr 16) -band 0xFF))
}

function Get-RgbDistance([int[]]$A, [int[]]$B) {
    return [math]::Max([math]::Abs($A[0] - $B[0]), [math]::Max([math]::Abs($A[1] - $B[1]), [math]::Abs($A[2] - $B[2])))
}

# Luminance on the 0-255 scale (ColorMath's Get-Lum601 answers 0-1).
function Get-Lum255([int]$r, [int]$g, [int]$b) { return 255.0 * (Get-Lum601 $r $g $b) }

function Get-PixelLum($c) { return (Get-Lum255 $c.R $c.G $c.B) }

# The dialog's own surface: the dominant color of the rows band, skipping every
# child window's rect, so a label or a value cell can never vote for it.
function Get-DialogSurface {
    param($Bitmap, $Shot, $Dialog, $Children, [int]$BandTop, [int]$BandBottom)
    $hist = @{}
    for ($y = $BandTop; $y -lt $BandBottom; $y += 2) {
        for ($x = $Dialog.Left + 8; $x -lt $Dialog.Right - 8; $x += 3) {
            $inChild = $false
            foreach ($c in $Children) {
                if ($x -ge $c.Left -and $x -lt $c.Right -and $y -ge $c.Top -and $y -lt $c.Bottom) { $inChild = $true; break }
            }
            if ($inChild) { continue }
            $lx = $x - $Shot.Left; $ly = $y - $Shot.Top
            if ($lx -lt 0 -or $ly -lt 0 -or $lx -ge $Bitmap.Width -or $ly -ge $Bitmap.Height) { continue }
            $k = $Bitmap.GetPixel($lx, $ly).ToArgb()
            if ($hist.ContainsKey($k)) { $hist[$k]++ } else { $hist[$k] = 1 }
        }
    }
    if ($hist.Count -eq 0) { return $null }
    $top = ($hist.GetEnumerator() | Sort-Object Value -Descending | Select-Object -First 1).Key
    $c = [System.Drawing.Color]::FromArgb($top)
    return , @([int]$c.R, [int]$c.G, [int]$c.B)
}

# One control's rect, scored: its dominant color, the share of it that is the
# surface, and its ink - the pixels well off the surface - with the peak
# luminance distance a glyph reaches.
function Measure-Cell {
    param($Bitmap, $Shot, $Rect, [int[]]$Surface)
    $surfLum = Get-Lum255 $Surface[0] $Surface[1] $Surface[2]
    $hist = @{}
    $n = 0; $onSurface = 0; $ink = 0; $peak = 0.0
    for ($y = $Rect.Top; $y -lt $Rect.Bottom; $y++) {
        for ($x = $Rect.Left; $x -lt $Rect.Right; $x++) {
            $lx = $x - $Shot.Left; $ly = $y - $Shot.Top
            if ($lx -lt 0 -or $ly -lt 0 -or $lx -ge $Bitmap.Width -or $ly -ge $Bitmap.Height) { continue }
            $c = $Bitmap.GetPixel($lx, $ly)
            $n++
            $k = $c.ToArgb()
            if ($hist.ContainsKey($k)) { $hist[$k]++ } else { $hist[$k] = 1 }
            if ((Get-RgbDistance @([int]$c.R, [int]$c.G, [int]$c.B) $Surface) -le 3) { $onSurface++ }
            $d = [math]::Abs((Get-PixelLum $c) - $surfLum)
            if ($d -gt 12) { $ink++ }
            if ($d -gt $peak) { $peak = $d }
        }
    }
    $dom = $null
    if ($hist.Count -gt 0) {
        $c = [System.Drawing.Color]::FromArgb(($hist.GetEnumerator() | Sort-Object Value -Descending | Select-Object -First 1).Key)
        $dom = @([int]$c.R, [int]$c.G, [int]$c.B)
    }
    return [pscustomobject]@{
        Pixels = $n; Dominant = $dom
        SurfaceShare = $(if ($n) { [double]$onSurface / $n } else { 0.0 })
        Ink = $ink; Peak = $peak
    }
}

# The verdict for one capture: every value cell on the surface and in the
# secondary color, every label in the body color. Returns one line per
# finding; an empty list is a pass.
function Get-RowPaintFindings {
    param($Bitmap, $Shot, $Rows, [int[]]$Surface)
    $surfLum = Get-Lum255 $Surface[0] $Surface[1] $Surface[2]
    $text = Get-PanelText $Surface
    $sec = Get-PanelSecondary $Surface
    $dText = [math]::Abs((Get-Lum255 $text[0] $text[1] $text[2]) - $surfLum)
    $dSec = [math]::Abs((Get-Lum255 $sec[0] $sec[1] $sec[2]) - $surfLum)
    $findings = @()
    foreach ($r in $Rows) {
        $v = Measure-Cell -Bitmap $Bitmap -Shot $Shot -Rect $r.Value -Surface $Surface
        $l = Measure-Cell -Bitmap $Bitmap -Shot $Shot -Rect $r.Label -Surface $Surface
        $r.LastValue = $v; $r.LastLabel = $l
        if ($null -eq $v.Dominant -or (Get-RgbDistance $v.Dominant $Surface) -gt 3) {
            $findings += "row '$($r.Name)': value cell background is ($($v.Dominant -join ',')), not the surface ($($Surface -join ','))"
        }
        if ($v.Ink -lt 4) {
            $findings += "row '$($r.Name)': value cell has no ink ($($v.Ink) px)"
        } elseif ([math]::Abs($v.Peak - $dSec) -ge [math]::Abs($v.Peak - $dText)) {
            $findings += ("row '$($r.Name)': value ink peaks at lum distance {0:N1}, nearer the body color ({1:N1}) than the secondary ({2:N1})" -f $v.Peak, $dText, $dSec)
        }
        if ($l.Ink -ge 4 -and [math]::Abs($l.Peak - $dText) -ge [math]::Abs($l.Peak - $dSec)) {
            $findings += ("row '$($r.Name)': label ink peaks at lum distance {0:N1}, nearer the secondary ({1:N1}) than the body color ({2:N1})" -f $l.Peak, $dSec, $dText)
        }
    }
    return , $findings
}

# A copy of the capture with every value cell's background planted with
# $Plant and, when $InkTo is given, its ink recolored to it - the two failures
# this probe exists to catch, built from real pixels.
function New-PlantedBitmap {
    param($Bitmap, $Shot, $Rows, [int[]]$Surface, [int[]]$Plant, [int[]]$InkTo)
    $copy = New-Object System.Drawing.Bitmap $Bitmap
    $surfLum = Get-Lum255 $Surface[0] $Surface[1] $Surface[2]
    foreach ($r in $Rows) {
        for ($y = $r.Value.Top; $y -lt $r.Value.Bottom; $y++) {
            for ($x = $r.Value.Left; $x -lt $r.Value.Right; $x++) {
                $lx = $x - $Shot.Left; $ly = $y - $Shot.Top
                if ($lx -lt 0 -or $ly -lt 0 -or $lx -ge $copy.Width -or $ly -ge $copy.Height) { continue }
                $c = $copy.GetPixel($lx, $ly)
                $isInk = [math]::Abs((Get-PixelLum $c) - $surfLum) -gt 12
                if (-not $isInk -and $Plant) {
                    $copy.SetPixel($lx, $ly, [System.Drawing.Color]::FromArgb($Plant[0], $Plant[1], $Plant[2]))
                } elseif ($isInk -and $InkTo) {
                    $copy.SetPixel($lx, $ly, [System.Drawing.Color]::FromArgb($InkTo[0], $InkTo[1], $InkTo[2]))
                }
            }
        }
    }
    return $copy
}

# Open the About box through the palette, the way a user does.
function Open-AboutBox {
    param($App, [IntPtr]$Window)
    $surface = Get-TestChildWindow -Window $Window -Class 'GhozttyTerminal'
    if ($surface -eq [IntPtr]::Zero) { return [IntPtr]::Zero }
    $popup = [IntPtr]::Zero
    foreach ($try in 1..3) {
        if (-not (Send-TestKeys -Window $Window -Target $surface -Modifiers ctrl,shift -Key P)) { continue }
        $popup = Wait-TestWindow -ProcessId $App.Pid -Class 'GhozttyCommandPalette' -TimeoutMs 5000
        if ($popup -ne [IntPtr]::Zero) { break }
    }
    if ($popup -eq [IntPtr]::Zero) { return [IntPtr]::Zero }
    $edit = Find-TestWindowEx -Parent $popup -Class 'EDIT'
    if ($edit -eq [IntPtr]::Zero) { return [IntPtr]::Zero }
    Send-TestControlText -Control $edit -Text 'about' | Out-Null
    Send-TestControlKey -Control $edit -Key Enter | Out-Null
    return (Wait-TestWindow -ProcessId $App.Pid -Class 'GhozttyConfirmDialog' -TimeoutMs 5000)
}

function Invoke-ThemeLeg {
    param([ValidateSet('light', 'dark')][string]$Theme)
    "== $Theme`: --window-theme=$Theme"
    Stop-DebugGhoztty
    $app = Start-OnTestDesktop -Exe $Exe -Arguments @('--session-persistence=false', "--window-theme=$Theme")
    $script:launched += $app.Pid
    $top = Wait-TestWindow -ProcessId $app.Pid -Class 'GhozttyWindow'
    Assert "[$Theme] window came up" ($top -ne [IntPtr]::Zero)
    if ($top -eq [IntPtr]::Zero) { return }
    # No settle here: Open-AboutBox retries the palette chord until the popup answers.
    $dlg = Open-AboutBox -App $app -Window $top
    Assert "[$Theme] About box opened" ($dlg -ne [IntPtr]::Zero)
    if ($dlg -eq [IntPtr]::Zero) { return }
    try {
        $dr = Get-TestWindowRect -Window $dlg
        $statics = @(Get-TestChildWindows -Window $dlg -Class 'Static')
        $values = @(Get-TestChildWindows -Window $dlg -Class 'Edit')
        $rows = @()
        foreach ($v in $values) {
            $lab = $statics | Where-Object { $_.Top -eq $v.Top -and $_.Right -le $v.Left } | Select-Object -First 1
            if ($null -eq $lab) { continue }
            $rows += [pscustomobject]@{
                Name = (Get-TestControlText -Control ([IntPtr]$lab.Hwnd))
                Label = $lab; Value = $v; LastValue = $null; LastLabel = $null
            }
        }
        Assert "[$Theme] the About box has its labelled rows ($($rows.Count))" ($rows.Count -ge 7)
        if ($rows.Count -eq 0) { return }
        $bandTop = ($rows | ForEach-Object { $_.Value.Top } | Measure-Object -Minimum).Minimum
        $bandBottom = ($rows | ForEach-Object { $_.Value.Bottom } | Measure-Object -Maximum).Maximum

        # T1404: recapture until every label and value cell shows ink.
        $shot = $null; $surface = $null; $complete = $false; $tries = 0
        for ($tries = 1; $tries -le 12; $tries++) {
            if ($shot) { Close-TestWindowPixels -Shot $shot }
            $shot = Get-TestWindowPixels -Window $dlg -Sync
            $surface = Get-DialogSurface -Bitmap $shot.Bitmap -Shot $shot -Dialog $dr -Children $shot.Children -BandTop $bandTop -BandBottom $bandBottom
            if ($null -eq $surface) { continue }
            $missing = @($rows | Where-Object {
                (Measure-Cell -Bitmap $shot.Bitmap -Shot $shot -Rect $_.Value -Surface $surface).Ink -lt 4 -or
                (Measure-Cell -Bitmap $shot.Bitmap -Shot $shot -Rect $_.Label -Surface $surface).Ink -lt 4 })
            if ($missing.Count -eq 0) { $complete = $true; break }
            Start-Sleep -Milliseconds 150
        }
        if (-not $complete -and $shot -and $surface) {
            $png = Join-Path $env:TEMP "about-rows-theme-$Theme-$PID.png"
            $shot.Bitmap.Save($png)
            "  last capture: $png (surface $($surface -join ','), shot $($shot.Left),$($shot.Top) $($shot.Width)x$($shot.Height), dialog $($dr.Left),$($dr.Top)-$($dr.Right),$($dr.Bottom))"
            foreach ($r in $rows) {
                $v = Measure-Cell -Bitmap $shot.Bitmap -Shot $shot -Rect $r.Value -Surface $surface
                $l = Measure-Cell -Bitmap $shot.Bitmap -Shot $shot -Rect $r.Label -Surface $surface
                "  row {0,-11} label [{1},{2}-{3},{4}] ink {5} | value [{6},{7}-{8},{9}] ink {10} dom ({11})" -f $r.Name,
                    $r.Label.Left, $r.Label.Top, $r.Label.Right, $r.Label.Bottom, $l.Ink,
                    $r.Value.Left, $r.Value.Top, $r.Value.Right, $r.Value.Bottom, $v.Ink, ($v.Dominant -join ',')
            }
        }
        Assert "[$Theme] a capture held every row's label and value paint (try $([math]::Min($tries, 12)) of 12)" $complete
        try {
            if (-not $complete) { return }
            $surfLum = Get-Lum255 $surface[0] $surface[1] $surface[2]
            "  surface ($($surface -join ',')) lum $([math]::Round($surfLum, 1)); body ($((Get-PanelText $surface) -join ',')); secondary ($((Get-PanelSecondary $surface) -join ','))"
            if ($Theme -eq 'light') {
                Assert "[$Theme] the dialog surface is light (lum $([math]::Round($surfLum)) > 128)" ($surfLum -gt 128)
            } else {
                Assert "[$Theme] the dialog surface is dark (lum $([math]::Round($surfLum)) < 128)" ($surfLum -lt 128)
            }

            # The oracle's teeth, built from THIS capture: the default EDIT
            # background planted under the value text, and the value text in
            # the body color.
            $plant = ConvertFrom-ColorRef ([T3288.SysColor]::GetSysColor(5))      # COLOR_WINDOW
            $plantName = 'COLOR_WINDOW'
            if ((Get-RgbDistance $plant $surface) -le 8) {
                $plant = ConvertFrom-ColorRef ([T3288.SysColor]::GetSysColor(15)) # COLOR_3DFACE
                $plantName = 'COLOR_3DFACE'
            }
            Assert "[$Theme] the planted default background ($plantName $($plant -join ',')) is distinguishable from the surface" ((Get-RgbDistance $plant $surface) -gt 8)
            $bgPlant = New-PlantedBitmap -Bitmap $shot.Bitmap -Shot $shot -Rows $rows -Surface $surface -Plant $plant
            $inkPlant = New-PlantedBitmap -Bitmap $shot.Bitmap -Shot $shot -Rows $rows -Surface $surface -InkTo (Get-PanelText $surface)
            try {
                $f = Get-RowPaintFindings -Bitmap $bgPlant -Shot $shot -Rows $rows -Surface $surface
                Assert "[$Theme] the probe FAILS value cells on the default EDIT background (negative control, $($f.Count) finding(s))" ($f.Count -ge $rows.Count)
                $f = Get-RowPaintFindings -Bitmap $inkPlant -Shot $shot -Rows $rows -Surface $surface
                Assert "[$Theme] the probe FAILS value text in the body color (negative control, $($f.Count) finding(s))" ($f.Count -ge $rows.Count)

                $judged = $shot.Bitmap
                if ($NegativeControl) {
                    Write-Host "NEGATIVE CONTROL: scoring the [$Theme] capture with the default EDIT background planted - this run MUST fail"
                    $judged = $bgPlant
                }
                $f = Get-RowPaintFindings -Bitmap $judged -Shot $shot -Rows $rows -Surface $surface
                foreach ($r in $rows) {
                    "  row {0,-11} value bg ({1}) surface-share {2:P0} ink {3} peak {4:N1} | label ink {5} peak {6:N1}" -f `
                        $r.Name, ($r.LastValue.Dominant -join ','), $r.LastValue.SurfaceShare, $r.LastValue.Ink, $r.LastValue.Peak, $r.LastLabel.Ink, $r.LastLabel.Peak
                }
                foreach ($line in $f) { "    $line" }
                Assert "[$Theme] every value cell sits on the dialog surface in the secondary color, every label in the body color" ($f.Count -eq 0)
            } finally {
                $bgPlant.Dispose(); $inkPlant.Dispose()
            }
        } finally {
            if ($shot) { Close-TestWindowPixels -Shot $shot }
        }
    } finally {
        Send-TestWindowClose -Window $dlg | Out-Null
        # Poll the dialog away rather than sleeping a guess.
        for ($i = 0; $i -lt 40 -and [T3288.SysColor]::IsWindow($dlg); $i++) { Start-Sleep -Milliseconds 50 }
        Assert "[$Theme] no crash after the About round-trip" (-not ($app.Process -and $app.Process.HasExited))
    }
}

Stop-DebugGhoztty
Start-TestForegroundWatch
$td = New-TestDesktop -Interactive:$Interactive
$script:launched = @()

try {
    Invoke-ThemeLeg -Theme light
    Invoke-ThemeLeg -Theme dark
    Complete-TestBody
} finally {
    Remove-TestDesktop
    Stop-DebugGhoztty
}

$fgSeen = @(Stop-TestForegroundWatch)
"foreground pids seen on the interactive desktop: $($fgSeen -join ' ')"
if (-not $Interactive -and $env:GHOZTTY_TEST_INTERACTIVE -ne '1') {
    $launchedPids = @($script:launched | Select-Object -Unique)
    Assert "the foreground watcher actually sampled (negative control)" ($fgSeen.Count -gt 0)
    $leaked = @($launchedPids | Where-Object { $fgSeen -contains $_ })
    Assert "no test-desktop app ever became foreground on the interactive desktop" ($leaked.Count -eq 0)
}

Assert "the script ran to the end (no section was skipped by an error)" (Test-TestBodyComplete)

if ($script:failures -eq 0 -and $script:skipped -eq 0 -and -not $NegativeControl) {
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $Repo 'scripts\guard-due.ps1') `
        update -Guard about-rows-theme -Repo $Repo 2>&1 | ForEach-Object { "  $_" }
}

""
Write-TestVerdict -Pass $script:passes -Fail $script:failures -Skipped ([int]$script:skipped) -Label 'T3288 ACCEPTANCE'
