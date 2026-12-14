# T3293 acceptance: the tab strip's leading slot holds still while a window
# comes up.
#
#   powershell -NoProfile -File test\win32\tab-lead-slot.ps1
#
# The report (2026-11-20, found under T1591): with one tab and
# --window-show-tab-bar=always, a synchronous capture of the leading slot (the
# rounded square left of the first tab) flipped, a second or two after launch,
# between the dark empty square and a light grey panel carrying the app icon
# and the start of the window title.
#
# What that panel was (re-measured 2026-12-14): DefWindowProc's CLASSIC
# caption. PrintWindow with no flags sends WM_PRINT with PRF_NONCLIENT, and
# the window keeps WS_CAPTION in its style although WM_NCCALCSIZE hands the
# caption band to the client area (T254, handleNcCalcSize in Window.zig). The
# unthemed non-client pass therefore paints a light classic caption - icon,
# then the title text - across the band, and the client paint lands on top of
# it. Wherever the client paint leaves the band empty, the classic caption
# shows through in the CAPTURE. DWM never shows it: on screen the band is the
# client's. Since T3954 the band is a composition visual, so in a synchronous
# capture the classic caption fills the whole strip (light pixels in the
# slot, every frame); in the 2026-11 GDI chrome the strip painted over it
# except where a paint had not landed yet, which is the flip the report saw.
#
# So the oracle reads what the user sees: the composed frame
# (Get-TestChromePixels). Every capture across the first ~6 s of a launch must
# show the same slot (per-pixel), and the slot must be dark (no classic
# caption, no light panel). Positive control: the first tab's own title box
# does light in the same capture, so a black or missing frame cannot pass
# "dark slot". Three launches, because the report flipped in two of three.
#
# -GdiChrome runs the same assertions with GHOZTTY_COMP_CHROME=0 (the chrome
# painted into the window's own DC, the 2026-11 shape). It never stamps.
#
# -NegativeControl reads the composition-chrome window with the SYNCHRONOUS
# capture instead, which shows the classic caption in the slot; the "slot is
# dark" assertion MUST go red. It proves the oracle can see the light panel.
#
# Only touches ghoztty processes from this repo's zig-out.
param([string]$ExePath, [switch]$NegativeControl, [switch]$GdiChrome,
    [int]$Launches = 3, [int]$Frames = 8, [int]$GapMs = 700)

. (Join-Path $PSScriptRoot 'lib\CleanSlate.ps1')
. (Join-Path $PSScriptRoot 'lib\TestScore.ps1')
$ErrorActionPreference = 'Stop'
$repo = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
$exe = Join-Path $repo 'zig-out\bin\ghoztty.exe'
if ($ExePath) { $exe = $ExePath }
$env:GHOZTTY_PIPE_SUFFIX = "-leadslottest$PID"
if ($GdiChrome) { $env:GHOZTTY_COMP_CHROME = '0' } else { Remove-Item Env:GHOZTTY_COMP_CHROME -ErrorAction SilentlyContinue }

. (Join-Path $PSScriptRoot 'lib\TestDesktop.ps1')
. (Join-Path $PSScriptRoot 'lib\ChromeGeometry.ps1')

$script:pass = 0
$script:fail = 0
function Assert([bool]$cond, [string]$label) {
    if ($cond) { $script:pass++; Write-Host "PASS  $label" }
    else { $script:fail++; Write-Host "FAIL  $label" -ForegroundColor Red }
}
function Kill-RepoInstances { [void](Stop-RepoGhoztty -Exe $exe -AppOnly -SettleMs 500) }

function Get-Luma($c) { return 0.299 * $c.R + 0.587 * $c.G + 0.114 * $c.B }

# Per-pixel luma of a client-px rect, row-major, from one capture.
function Read-Region($shot, $cr, [int]$x0, [int]$y0, [int]$x1, [int]$y1) {
    $out = New-Object 'System.Collections.Generic.List[double]'
    for ($y = $y0; $y -lt $y1; $y++) {
        for ($x = $x0; $x -lt $x1; $x++) {
            $bx = $cr.Left + $x - $shot.Left; $by = $cr.Top + $y - $shot.Top
            if ($bx -lt 0 -or $by -lt 0 -or $bx -ge $shot.Width -or $by -ge $shot.Height) { $out.Add(-1); continue }
            $out.Add((Get-Luma $shot.Bitmap.GetPixel($bx, $by)))
        }
    }
    return , $out.ToArray()
}

function Capture($top) {
    if ($NegativeControl) {
        # comp-capture-audit: the negative control reads the SYNCHRONOUS capture on purpose - it is the one that shows the classic caption in the slot, so the dark-slot assertion must go red
        return Get-TestWindowPixels -Window $top -Sync -AllowUniform
    }
    return Get-TestChromePixels -Window $top -AllowUniform
}

Kill-RepoInstances
Start-TestForegroundWatch
$td = New-TestDesktop
if ($NegativeControl) { Write-Host 'NEGATIVE CONTROL: synchronous capture of the composition chrome - the dark-slot assertion MUST fail' }
if ($GdiChrome) { Write-Host 'GDI CHROME LEG: GHOZTTY_COMP_CHROME=0 - this run never stamps' }

try {
    for ($L = 1; $L -le $Launches; $L++) {
        Kill-RepoInstances
        $app = Start-OnTestDesktop -Exe $exe -Arguments @(
            '--config-default-files=false', '--background=#000000',
            '--window-show-tab-bar=always', '--session-persistence=false')
        $top = Wait-TestWindow -ProcessId $app.Pid -Class 'GhozttyWindow'
        if ($top -eq [IntPtr]::Zero) { Write-Host "SETUP FAIL: launch $L showed no window"; exit 1 }
        $t0 = Get-Date
        $reg = Get-TestStripRegions -Window $top -Exe $exe
        Assert ($null -ne $reg) "launch ${L}: the app reports its tab strip (+list --json chrome.tab_strip)"
        if ($null -eq $reg) { continue }
        $tab = @($reg.Tabs | Where-Object { $null -ne $_ }) | Select-Object -First 1
        Assert ($null -ne $tab -and $tab.Left -gt 8) "launch ${L}: the first tab leaves a leading slot (tab0.left=$($tab.Left))"
        if ($null -eq $tab) { continue }
        $cr = Get-TestWindowRect -Window $top -Client
        $sy0 = $reg.Band.Top; $sy1 = $reg.Band.Bottom
        $ref = $null; $worstDiff = 0; $worstLight = 0; $minTabLight = [int]::MaxValue; $n = 0
        for ($f = 0; $f -lt $Frames; $f++) {
            $shot = Capture $top
            try {
                $slot = Read-Region $shot $cr 0 $sy0 $tab.Left $sy1
                $label = Read-Region $shot $cr ($tab.Left + 8) $sy0 ([math]::Min($tab.Right, $tab.Left + 120)) $sy1
            } finally { Close-TestWindowPixels $shot }
            $light = @($slot | Where-Object { $_ -gt 140 }).Count
            $tabLight = @($label | Where-Object { $_ -gt 140 }).Count
            if ($light -gt $worstLight) { $worstLight = $light }
            if ($tabLight -lt $minTabLight) { $minTabLight = $tabLight }
            if ($null -eq $ref) { $ref = $slot }
            else {
                $d = 0
                for ($i = 0; $i -lt $slot.Length; $i++) { if ([math]::Abs($slot[$i] - $ref[$i]) -gt 24) { $d++ } }
                if ($d -gt $worstDiff) { $worstDiff = $d }
            }
            $n++
            Start-Sleep -Milliseconds $GapMs
        }
        $span = [int]((Get-Date) - $t0).TotalMilliseconds
        $px = $ref.Length
        Assert ($span -ge 5000) "launch ${L}: the captures span the first 5 s ($n frames over ${span}ms)"
        Assert ($minTabLight -gt 20) "launch ${L}: positive control - the first tab's title lights in every capture (min light=$minTabLight)"
        Assert ($worstDiff -le [math]::Max(4, [int]($px / 100))) "launch ${L}: the leading slot reads the same in every capture (worst per-pixel diff=$worstDiff of $px px)"
        Assert ($worstLight -eq 0) "launch ${L}: the leading slot is dark - no light panel or classic caption in it (worst light=$worstLight of $px px)"
        Assert (-not ($app.Process -and $app.Process.HasExited)) "launch ${L}: no crash"
        Stop-Process -Id $app.Pid -Force -ErrorAction SilentlyContinue
    }
    Complete-TestBody
} finally {
    Remove-TestDesktop
    Kill-RepoInstances
}

$fgSeen = @(Stop-TestForegroundWatch)
$launched = @(Get-TestLaunchedPids)
Assert ($fgSeen.Count -gt 0) 'the foreground watcher actually sampled (negative control)'
$leaked = @($launched | Where-Object { $fgSeen -contains $_ })
Assert ($leaked.Count -eq 0) 'no test-desktop app ever became foreground on the interactive desktop'

Write-Host ''
if ($script:fail -eq 0 -and -not $NegativeControl -and -not $GdiChrome) {
    $ErrorActionPreference = 'Continue'
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $repo 'scripts\guard-due.ps1') `
        update -Guard tab-lead-slot -Repo $repo 2>&1 | ForEach-Object { "  $_" }
}
Write-TestVerdict -Label 'T3293 TAB LEAD SLOT' -Pass $script:pass -Fail $script:fail
