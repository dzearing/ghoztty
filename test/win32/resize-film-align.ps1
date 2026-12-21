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

if ($NegativeControl) {
    Assert ($null -ne $lead -and $lead -gt 4000) 'NEGATIVE CONTROL: the default window must not read the earlier drag (this must FAIL)'
}

Complete-TestBody  # T1039: the run reached the end of its body
} finally {
    if (Test-Path $dir) { Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue }
}

# --- stamp (T783) -----------------------------------------------------------
if ($script:fail -eq 0 -and -not $NegativeControl) {
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $repo 'scripts\guard-due.ps1') `
        update -Guard resize-film-align -Repo $repo | ForEach-Object { "  $_" }
}

Write-Host ''
Write-TestVerdict -Pass $script:pass -Fail $script:fail -Label 'RESIZE-FILM-ALIGN' -MinPass 4
