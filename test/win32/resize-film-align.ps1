# T4511 acceptance: scripts\resize-film-align.ps1 reads each drag's step events
# from inside that drag's own film, not from an earlier drag in the same trace.
#
#   A. Constructed film, never a live run: a fixture dir holds one drag's
#      frames.txt and a stderr.txt whose trace has the SAME window width twice,
#      once from an earlier drag ~5 s before the film and once inside it. The
#      aligner must report the in-film step's leads (single-digit ms), not the
#      earlier drag's (~5,000 ms) - the misread that hid T4511's signature.
#   B. -LeadMs is honoured: a lead window wide enough to take the earlier drag
#      back in reads the old stamps again, so the window is what decides.
#
#   C. A constructed 20-frame film (bitmaps drawn here) with 19 bad frames:
#      every one reads BAD. The score used to list only the first 15, so the
#      aligner read every later bad frame as clean (T4511, 2026-12-22).
#   D. A constructed film whose frames sit at the settled geometry but carry a
#      black strip beside the page: the scorer must count them as black
#      flashes. It counted only the flat window background (T4511).
#
#   -NegativeControl adds one inverted assertion a healthy tree MUST fail, so
#   the run ends with exactly one failure.
#
# Non-interactive. Launches nothing that shows a window (the aligner's
# -ScoreOnly pass finds no frames and scores nothing).
[CmdletBinding(PositionalBinding = $false)]
param([switch]$NegativeControl)

$ErrorActionPreference = 'Continue'
$repo = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
$align = Join-Path $repo 'scripts\resize-film-align.ps1'

. (Join-Path $PSScriptRoot 'lib\TestScore.ps1')

$script:fail = 0
$script:pass = 0
function Assert([bool]$cond, [string]$label) {
    if ($cond) { $script:pass++; Write-Host "PASS  $label" }
    else { $script:fail++; Write-Host "FAIL  $label" }
}

$dir = Join-Path $env:TEMP ("t4511-align-fixture-" + $PID)

function Invoke-Align([int]$LeadMs) {
    $a = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $align, '-Dir', $dir, '-Drag', 'right-grow')
    if ($LeadMs -gt 0) { $a += @('-LeadMs', "$LeadMs") }
    $out = & powershell @a 2>&1 | ForEach-Object { $_.ToString() }
    return , @($out)
}

# The `size` lead of the row for film frame $i, in ms, or $null.
function Get-SizeLead([string[]]$rows, [int]$i) {
    foreach ($r in $rows) {
        if ($r -match ('^\s*' + $i + ' w=\d+ .*?size\s*([-\d,\.]+)')) { return [double]($Matches[1] -replace ',', '') }
    }
    return $null
}

try {
New-Item -ItemType Directory -Force -Path (Join-Path $dir 'right-grow') | Out-Null
# Film: QPC ticks at 10 MHz. Frames 0-1 at 1036 wide, frame 2 the first at 1048.
[IO.File]::WriteAllLines((Join-Path $dir 'right-grow\frames.txt'), [string[]]@(
    '0 100000000 1036 792',
    '1 100083333 1036 792',
    '2 100166666 1048 792'
))
# Trace: the same widths (1052 / 1064 = film + 16) from an earlier drag 5 s
# before the film, then this drag's own steps.
[IO.File]::WriteAllLines((Join-Path $dir 'stderr.txt'), [string[]]@(
    'info(win32): resize trace nccalc qpc=50000000 w=1064',
    'info(win32): resize trace msg=0x5 qpc=50001000 w=1064',
    'info(win32): resize trace present hwnd=1 qpc=50002000 size=1x1',
    'info(win32): resize trace nccalc qpc=99950000 w=1052',
    'info(win32): resize trace msg=0x5 qpc=99960000 w=1052',
    'info(win32): resize trace present hwnd=1 qpc=99970000 size=1x1',
    'info(win32): resize trace nccalc qpc=100100000 w=1064',
    'info(win32): resize trace msg=0x5 qpc=100110000 w=1064',
    'info(win32): resize trace present hwnd=1 qpc=100120000 size=1x1'
))

Write-Host '--- A. the drag reads its own steps ---'
$rows = Invoke-Align 0
$lead = Get-SizeLead $rows 2
Assert ($null -ne $lead) "the aligner prints a row for the first frame at the new width ($($rows -join ' | '))"
Assert ($null -ne $lead -and [math]::Abs($lead - 5.7) -lt 0.2) "frame 2's WM_SIZE lead is the in-film step's 5.7 ms (got $lead)"
$lead0 = Get-SizeLead $rows 0
Assert ($null -ne $lead0 -and [math]::Abs($lead0 - 4.0) -lt 0.2) "frame 0's WM_SIZE lead is the 4.0 ms step just before the film (got $lead0)"

Write-Host '--- B. -LeadMs decides the window ---'
$wide = Invoke-Align 60000
$leadWide = Get-SizeLead $wide 2
Assert ($null -ne $leadWide -and $leadWide -gt 4000) "a 60 s lead window takes the earlier drag back in (~5,016 ms; got $leadWide)"

Write-Host '--- C. every bad frame is reported, not the first 15 ---'
# 20 constructed frames (bitmaps, never a capture): the last is the settled
# reference (bar exactly over the page); the 19 before it have the bar 6 px
# wider than the page. Every one of the 19 must read BAD. Before the fix the
# score listed 15 and the aligner read the rest as clean (T4511, 2026-12-22).
Add-Type -AssemblyName System.Drawing
$dirC = Join-Path $env:TEMP ("t4511-align-fixtureC-" + $PID)
$script:dirCRef = $dirC
New-Item -ItemType Directory -Force -Path (Join-Path $dirC 'right-grow') | Out-Null
function New-FixtureFrame([string]$path, [int]$barExtra) {
    $bmp = New-Object System.Drawing.Bitmap 200, 100
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    try {
        $g.Clear([System.Drawing.Color]::FromArgb(0x14, 0x43, 0x43))
        $g.FillRectangle((New-Object System.Drawing.SolidBrush ([System.Drawing.Color]::FromArgb(0x1a, 0x6e, 0x32))), 10, 10, 50, 85)
        $g.FillRectangle((New-Object System.Drawing.SolidBrush ([System.Drawing.Color]::FromArgb(0x28, 0x97, 0x2a))), 70, 20, 110 + $barExtra, 10)
        $g.FillRectangle((New-Object System.Drawing.SolidBrush ([System.Drawing.Color]::FromArgb(0xff, 0x00, 0xff))), 70, 30, 110, 65)
    } finally { $g.Dispose() }
    $bmp.Save($path, [System.Drawing.Imaging.ImageFormat]::Bmp)
    $bmp.Dispose()
}
$fl = @()
for ($i = 0; $i -lt 20; $i++) {
    New-FixtureFrame (Join-Path $dirC ('right-grow\f{0:d4}.bmp' -f $i)) $(if ($i -lt 19) { 6 } else { 0 })
    $fl += ('{0} {1} {2} 792' -f $i, (100000000 + $i * 83333), (1036 + 12 * $i))
}
[IO.File]::WriteAllLines((Join-Path $dirC 'right-grow\frames.txt'), [string[]]$fl)
$tr = @()
for ($i = 0; $i -lt 20; $i++) { $tr += ('info(win32): resize trace nccalc qpc={0} w={1}' -f (99990000 + $i * 83333), (1052 + 12 * $i)) }
[IO.File]::WriteAllLines((Join-Path $dirC 'stderr.txt'), [string[]]$tr)
$rowsC = @(& powershell -NoProfile -ExecutionPolicy Bypass -File $align -Dir $dirC -Drag right-grow 2>&1 | ForEach-Object { $_.ToString() })
$badC = @($rowsC | Where-Object { $_ -match 'BAD' }).Count
$okLast = @($rowsC | Where-Object { $_ -match '^\s*19 w=' -and $_ -match '\bok\s*$' }).Count
Assert ($badC -eq 19) "all 19 bad frames of a 20-frame film read BAD, not the first 15 (got $badC)"
Assert ($okLast -eq 1) "the settled frame reads ok ($($rowsC | Select-Object -Last 1))"

Write-Host '--- D. a black strip beside the page scores as a flash ---'
# 6 constructed frames at ONE geometry (bar exactly over the page, so every
# distance the scorer measured before T4511 reads clean); frames 0-4 carry a
# 6 px black strip on the desk beside the page, the settled frame 5 does not.
# The scorer counted only the flat window background (20a020), so these read
# clean - while the night films' black gaps and edge strips are what the user
# sees (T4511, 2026-12-22).
$dirD = Join-Path $env:TEMP ("t4511-align-fixtureD-" + $PID)
$script:dirDRef = $dirD
New-Item -ItemType Directory -Force -Path (Join-Path $dirD 'right-grow') | Out-Null
for ($i = 0; $i -lt 6; $i++) {
    $p = Join-Path $dirD ('right-grow\f{0:d4}.bmp' -f $i)
    New-FixtureFrame $p 0
    if ($i -lt 5) {
        $bmp = New-Object System.Drawing.Bitmap $p
        $copy = New-Object System.Drawing.Bitmap $bmp
        $bmp.Dispose()
        $g = [System.Drawing.Graphics]::FromImage($copy)
        try { $g.FillRectangle([System.Drawing.Brushes]::Black, 182, 30, 6, 65) } finally { $g.Dispose() }
        $copy.Save($p, [System.Drawing.Imaging.ImageFormat]::Bmp)
        $copy.Dispose()
    }
}
$score = Join-Path $repo 'scripts\resize-sync-onscreen.ps1'
$rowsD = @(& powershell -NoProfile -ExecutionPolicy Bypass -File $score -ScoreOnly -OutDir $dirD -Drags right-grow 2>&1 | ForEach-Object { $_.ToString() })
$sumD = @($rowsD | Where-Object { $_ -match 'frames=\d+' }) | Select-Object -First 1
$blackD = if ($sumD -match '\bblack=(\d+)') { [int]$Matches[1] } else { -1 }
$badD = if ($sumD -match '\bbad=(\d+)') { [int]$Matches[1] } else { -1 }
Assert ($blackD -eq 5) "the 5 frames with a black strip count as black flashes (got $blackD; $sumD)"
Assert ($badD -eq 5) "and as bad frames, though their geometry is settled (got $badD)"
Assert (@($rowsD | Where-Object { $_ -match 'FAIL right-grow\.4b' }).Count -eq 1) 'the black-strip assertion (4b) fails the film'

if ($NegativeControl) {
    Assert ($null -ne $lead -and $lead -gt 4000) 'NEGATIVE CONTROL: the default window must not read the earlier drag (this must FAIL)'
}

Complete-TestBody  # T1039: the run reached the end of its body
} finally {
    if (Test-Path $dir) { Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue }
    if ($script:dirCRef -and (Test-Path $script:dirCRef)) { Remove-Item -LiteralPath $script:dirCRef -Recurse -Force -ErrorAction SilentlyContinue }
    if ($script:dirDRef -and (Test-Path $script:dirDRef)) { Remove-Item -LiteralPath $script:dirDRef -Recurse -Force -ErrorAction SilentlyContinue }
}

# --- stamp (T783) -----------------------------------------------------------
if ($script:fail -eq 0 -and -not $NegativeControl) {
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $repo 'scripts\guard-due.ps1') `
        update -Guard resize-film-align -Repo $repo | ForEach-Object { "  $_" }
}

Write-Host ''
Write-TestVerdict -Pass $script:pass -Fail $script:fail -Label 'RESIZE-FILM-ALIGN' -MinPass 9
