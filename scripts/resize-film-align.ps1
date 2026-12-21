# Line a resize-sync-onscreen.ps1 film up against the app's resize trace
# (T3968). For each film frame that shows a new window width it prints how
# long before that compose (ms; negative = after it) the step's WM_SIZE, its
# chrome commit (bands-flushed), the size pass's end and the next terminal
# present happened, plus the pre-layout's end, and the frame's score.
#
#   powershell -NoProfile -File scripts\resize-film-align.ps1 -Dir $env:TEMP\t2516-film-comp-33712 -Drag right-shrink
#
# -Offset is the window width minus the filmed width (the film crops the
# frame). Width matching picks the step's events by the `w=` the trace logs,
# among the events stamped inside this drag's own film (from -LeadMs before its
# first frame to its last frame), so a grow drag that revisits a shrink drag's
# widths in the same trace no longer reads the earlier drag's stamps (T4511:
# those read as ~5 s leads).
param([string]$Dir, [string]$Drag = 'right-shrink', [int]$Offset = 16, [int]$LeadMs = 1500)
# Line up each film frame's compose QPC with the resize trace of the step that
# produced its width. Prints, per first-frame-at-a-new-width, how long before the
# compose each stage of that step finished (ms; negative = after the compose).
$frames = Get-Content (Join-Path $Dir "$Drag\frames.txt") | Where-Object { $_ -match '^\d' } | ForEach-Object {
    $p = $_ -split ' '; [pscustomobject]@{ I = [int]$p[0]; Q = [int64]$p[1]; W = [int]$p[2] } }
$ev = New-Object System.Collections.ArrayList
$curW = 0
# This drag's span on the shared QPC clock (frames.txt and the trace both stamp
# QueryPerformanceCounter, 10 MHz here): a drag's steps all land inside it.
$spanLo = ($frames | Select-Object -First 1).Q - [int64]$LeadMs * 10000
$spanHi = ($frames | Select-Object -Last 1).Q
foreach ($l in [IO.File]::ReadLines((Join-Path $Dir 'stderr.txt'))) {
    if ($l -notmatch 'resize trace (\S+).*?qpc=(\d+)(?: w=(\d+))?') { continue }
    $k = $Matches[1]; $q = [int64]$Matches[2]
    if ($Matches[3]) { $curW = [int]$Matches[3] }
    if ($q -lt $spanLo -or $q -gt $spanHi) { continue }
    if ($k -match '^desk-(pre|glow|glass|under|enter)$') { continue }
    [void]$ev.Add([pscustomobject]@{ K = $k; Q = $q; W = $curW })
}
$score = & powershell -NoProfile -File (Join-Path $PSScriptRoot 'resize-sync-onscreen.ps1') -ScoreOnly -OutDir $Dir -Drags $Drag 2>$null
$bad = @{}
# A bad-frame line is `f0003 1048x792 <why>` since T4230 (`f0003 w=1048 <why>` before).
foreach ($s in $score) { if ($s -match '^\s+f(\d{4}) (?:w=\d+|\d+x\d+) (.*)$') { $bad[[int]$Matches[1]] = $Matches[2] } }
$prevW = -1
foreach ($f in $frames) {
    if ($f.W -ne $prevW) {
        $tw = $f.W + $Offset
        $stepEv = $ev | Where-Object { $_.W -eq $tw }
        $first = { param($k) ($stepEv | Where-Object { $_.K -eq $k } | Select-Object -First 1).Q }
        $last = { param($k) ($stepEv | Where-Object { $_.K -eq $k } | Select-Object -Last 1).Q }
        $nc = (& $first 'nccalc'); $sz = (& $first 'msg=0x5'); $se = (& $first 'size-end'); $bf = (& $first 'bands-flushed')
        # The first terminal present after this step's WM_SIZE.
        $pr = ($ev | Where-Object { $_.K -eq 'present' -and $_.Q -gt $sz } | Select-Object -First 1).Q
        $pe = ($ev | Where-Object { $_.K -eq 'prelayout-end' -and $_.Q -lt $sz } | Select-Object -Last 1).Q
        if ($pe -and ($sz - $pe) -gt 200000) { $pe = $null }
        $ms = { param($q) if ($q) { '{0,6:N1}' -f (($f.Q - $q) / 10000.0) } else { '     -' } }
        $tag = if ($bad.ContainsKey($f.I)) { 'BAD  ' + $bad[$f.I] } else { 'ok' }
        '{0,3} w={1} nccalc{2} size{3} flushed{4} sizeEnd{5} present{6} prelaidEnd{8}  {7}' -f $f.I, $f.W, (& $ms $nc), (& $ms $sz), (& $ms $bf), (& $ms $se), (& $ms $pr), $tag, (& $ms $pe)
    }
    elseif ($bad.ContainsKey($f.I)) { '{0,3} w={1} (repeat)  BAD {2}' -f $f.I, $f.W, $bad[$f.I] }
    $prevW = $f.W
}
