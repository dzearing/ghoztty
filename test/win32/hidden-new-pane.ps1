# @timing-sensitive
# T2914 acceptance: a pane added to a window nobody can see starts hidden, and
# no pane of that window draws until the window shows.
#
# WHY. Mac 68a8344f0 starts a terminal added to a hidden window hidden
# (surfaceTreeDidChange -> updateSeen), so it never allocates render targets
# it will not draw into. On Windows every layout pass - and a +split is one -
# marked every pane of the window visible again, and the visibility poll
# (T1951, every 250 ms) hid them on its next tick: up to a quarter second of
# frames nobody saw, with the existing panes taking their released targets
# back (T2474) and giving them up again. `PaneView.setVisible` now holds a
# hidden window's panes, and a window shown by restore, activation or a
# close-undo re-asks at once instead of waiting for the poll.
#
# HOW. One anchor window and one measured window with a pane in it. The
# renderer logs 'redrawing after a hidden release' on the first frame a
# released pane draws again, which is exactly the frame a layout pass in a
# hidden window used to cause.
#
#   A1  minimized: a +split into the window redraws no pane while it stays
#       minimized (a guard: a minimized window's layout already bailed on its
#       0x0 client, so this held before T2914 too)
#   A2  and releases at most one target (the new pane's own) - the existing
#       pane is not handed its target back to give it up again
#   A3  restored: the new pane draws, with the text sent to it while hidden
#   A4  and the restore redraws (the positive control: the meter sees redraws)
#   B0  covered by a window of EXACTLY its frame, the window counts as hidden
#       (Mac's AppKit pitfall in 68a8344f0; ours unions the cover rects)
#   B1  covered: a +split redraws no pane while it stays covered (THE
#       defect: with the hold disabled - `occlusion.paneShows` returning
#       `wanted` - B1 read 2 redraw lines and B2 3 releases, 2026-11-11)
#   B2  and releases at most the new pane's target
#   B3  uncovered: the new pane draws, with its text
#   B4  and the reveal redraws (positive control)
#   C0  ctrl+shift+enter zooms one of the three panes
#   C1  six programmatic resize steps of the zoomed window neither redraw
#       nor release the panes behind the zoom (T2982: every SIZE_RESTORED
#       re-asked occlusion and re-showed them)
#   C2  unzoom brings all three back
#   D0  ctrl+shift+space enters hero mode
#   D1  covering the window logs the heartbeat held, uncovering unheld
#   D2  covered, the 150 ms hero heartbeat asks for no snapshot (T2982: it
#       stopped only for a minimized window)
#   D3  on view again, it asks (positive control on the request meter)
#   E1  every window minimized: the 250 ms visibility poll parks (T2991:
#       it used to tick four times a second for the life of the process)
#   E2  no poll tick fires while parked (the tick counts on the park and
#       resume lines match)
#   E3  restoring one window resumes the poll and its pane draws
#   E4  and the restore redraws (positive control)
#   X1  no segfault or panic; X2 the GUI never reached the interactive desktop
#
# Only touches ghoztty processes running from this repo's zig-out*.
#   powershell -NoProfile -File test\win32\hidden-new-pane.ps1
param([string]$ExePath, [switch]$Interactive)

. (Join-Path $PSScriptRoot 'lib\CleanSlate.ps1')
$ErrorActionPreference = 'Stop'
$repo = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
$exe = Join-Path $repo 'zig-out\bin\ghoztty.exe'
if (-not (Test-Path $exe)) { $exe = 'D:\git\ghoztty\zig-out\bin\ghoztty.exe' }
if ($ExePath) { $exe = $ExePath }

$env:GHOZTTY_PIPE_SUFFIX = "-hidnewpane$PID"
$errlog = Join-Path $env:TEMP "ghoztty-hidden-new-pane-$PID.log"
. (Join-Path $PSScriptRoot 'lib\TestDesktop.ps1')
. (Join-Path $PSScriptRoot 'lib\PaneCapture.ps1')

# T1511: arms the run, so an unwound body neither prints a pass nor stamps.
. (Join-Path $PSScriptRoot 'lib\TestScore.ps1')

$script:pass = 0
$script:fail = 0
function Assert([bool]$cond, [string]$label) {
    if ($cond) { $script:pass++; Write-Host "PASS  $label" }
    else { $script:fail++; Write-Host "FAIL  $label" -ForegroundColor Red }
}

function Invoke-Verb([string[]]$VerbArgs) {
    $out = @(& $exe @VerbArgs 2>&1 | ForEach-Object { "$_" }) -join "`n"
    return [pscustomobject]@{ Code = $LASTEXITCODE; Text = $out.Trim() }
}

# Lines in the app's log that match, counted (the log is the app's stderr).
function Get-LogCount([string]$Pattern) {
    if (-not (Test-Path $errlog)) { return 0 }
    return @(Select-String -Path $errlog -Pattern $Pattern -SimpleMatch -ErrorAction SilentlyContinue).Count
}

$REL = 'released hidden render targets'
$DRW = 'redrawing after a hidden release'

# Does the pane draw text? A capture with more than two colours is text on a
# background; a pane that never drew captures as nothing or as one colour.
function Test-PaneDraws([string]$Pane, [int]$TimeoutSec = 8) {
    $deadline = (Get-Date).AddSeconds($TimeoutSec)
    $why = ''
    do {
        $shot = Get-TestPaneCapture -Target $Pane
        if ($shot) {
            $n = Get-TestPaneColorCount -Shot $shot
            Close-TestPaneCapture $shot
            if ($n -gt 2) { return [pscustomobject]@{ Ok = $true; Why = "$n colours" } }
            $why = "$n colours"
        } else {
            $why = Get-LastPaneCaptureError
        }
        Start-Sleep -Milliseconds 500
    } while ((Get-Date) -lt $deadline)
    return [pscustomobject]@{ Ok = $false; Why = $why }
}

# Split a pane off $Anchor while its window is hidden, send it text, and
# return what the log says happened meanwhile.
function Invoke-HiddenSplit([string]$Anchor, [string]$Name, [string]$Dir) {
    $rel0 = Get-LogCount $REL
    $drw0 = Get-LogCount $DRW
    $r = Invoke-Verb @('+split', "--pane=$Anchor", "--name=$Name", "--direction=$Dir")
    if ($r.Code -ne 0) { throw "+split $Name failed: $($r.Text)" }
    [void](Invoke-Verb @('+send-keys', "--target=$Name", "echo hidden-new-pane $Name`r"))
    # Many visibility polls (250 ms each), and time for a shell to start.
    Start-Sleep -Seconds 3
    return [pscustomobject]@{
        Released = (Get-LogCount $REL) - $rel0
        Redrawn  = (Get-LogCount $DRW) - $drw0
    }
}

[void](Stop-RepoGhoztty -Exe $exe -AppOnly -SettleMs 500)
Start-TestForegroundWatch
[void](New-TestDesktop -Interactive:$Interactive)

try {
    $launchArgs = @('--config-default-files=false', '--session-persistence=false', '--confirm-close-surface=false')
    $app = Start-OnTestDesktop -Exe $exe -StdErr $errlog -Arguments $launchArgs
    $appPid = $app.Pid
    $anchor = Wait-TestWindow -ProcessId $appPid -Class 'GhozttyWindow' -TimeoutMs 20000
    if ($anchor -eq [IntPtr]::Zero) { throw 'no window appeared' }
    Start-Sleep -Seconds 2

    $r = Invoke-Verb @('+new-window', '--target=hnpwin', '--name=hnp1')
    $top = [IntPtr]::Zero
    $deadline = (Get-Date).AddSeconds(20)
    while ($top -eq [IntPtr]::Zero -and (Get-Date) -lt $deadline) {
        foreach ($w in @(Get-TestWindows -ProcessId $appPid -Class 'GhozttyWindow')) {
            if ([int64]$w.Hwnd -ne [int64]$anchor) { $top = [IntPtr][int64]$w.Hwnd }
        }
        if ($top -eq [IntPtr]::Zero) { Start-Sleep -Milliseconds 250 }
    }
    if ($top -eq [IntPtr]::Zero) { throw "the measured window did not open ($($r.Text))" }
    # Side by side, never overlapping, so only the section's own hiding hides.
    $wa = Get-TestWorkArea
    $mw = [math]::Min(1100, [int]($wa.Width * 0.6))
    # Tall enough that a pane split down is never tucked by the stacked
    # layout (a tucked pane draws nothing, hidden window or not).
    $mh = $wa.Height - 40
    Write-Host "  work area $($wa.Width)x$($wa.Height), measured window ${mw}x$mh"
    [void](Set-TestWindowPos -Window $top -X ($wa.Left + 10) -Y ($wa.Top + 10) -Width $mw -Height $mh)
    $ax = $wa.Left + $mw + 30
    $aw = [math]::Min(420, $wa.Width - $mw - 40)
    [void](Set-TestWindowPos -Window $anchor -X $ax -Y ($wa.Top + 10) -Width $aw -Height 300)
    [void](Invoke-Verb @('+send-keys', '--target=hnp1', "echo hidden-new-pane hnp1`r"))
    Start-Sleep -Seconds 3
    $d = Test-PaneDraws 'hnp1'
    if (-not $d.Ok) { throw "setup: the measured window's first pane does not draw ($($d.Why))" }

    # ---- A: minimized --------------------------------------------------------
    Write-Host '== A: a +split into a minimized window'
    [void](Send-TestSysCommand -Window $top -Command minimize)
    Start-Sleep -Seconds 2
    $a = Invoke-HiddenSplit 'hnp1' 'hnp2' 'right'
    Write-Host "  while minimized: released=$($a.Released) redrawn=$($a.Redrawn)"
    Assert ($a.Redrawn -eq 0) "A1 minimized: the split redraws no pane ($($a.Redrawn) redraw lines)"
    Assert ($a.Released -le 1) "A2 and releases at most the new pane's target ($($a.Released) release lines)"
    $drwA = Get-LogCount $DRW
    [void](Send-TestSysCommand -Window $top -Command restore)
    $d = Test-PaneDraws 'hnp2'
    Assert $d.Ok "A3 restored: the new pane draws its text ($($d.Why))"
    Assert ((Get-LogCount $DRW) -gt $drwA) "A4 the restore redraws (positive control: $((Get-LogCount $DRW) - $drwA) lines)"

    # ---- B: covered by a window of exactly its frame -------------------------
    Write-Host '== B: a +split into a window covered by one of exactly its frame'
    $rel0 = Get-LogCount $REL
    # --focus: a window opened with it is the top of the z-order, so it covers.
    $r = Invoke-Verb @('+new-window', '--target=hnpcov', '--name=hnpc', '--focus')
    if ($r.Code -ne 0) { throw "the covering window did not open: $($r.Text)" }
    $cov = [IntPtr]::Zero
    $deadline = (Get-Date).AddSeconds(20)
    while ($cov -eq [IntPtr]::Zero -and (Get-Date) -lt $deadline) {
        foreach ($w in @(Get-TestWindows -ProcessId $appPid -Class 'GhozttyWindow')) {
            if ([int64]$w.Hwnd -ne [int64]$anchor -and [int64]$w.Hwnd -ne [int64]$top) { $cov = [IntPtr][int64]$w.Hwnd }
        }
        if ($cov -eq [IntPtr]::Zero) { Start-Sleep -Milliseconds 250 }
    }
    if ($cov -eq [IntPtr]::Zero) { throw 'the covering window did not appear' }
    $m = @(Get-TestWindows -ProcessId $appPid -Class 'GhozttyWindow') | Where-Object { [int64]$_.Hwnd -eq [int64]$top } | Select-Object -First 1
    [void](Set-TestWindowPos -Window $cov -X $m.Left -Y $m.Top -Width $m.Width -Height $m.Height)
    Start-Sleep -Seconds 2
    $c = @(Get-TestWindows -ProcessId $appPid -Class 'GhozttyWindow') | Where-Object { [int64]$_.Hwnd -eq [int64]$cov } | Select-Object -First 1
    Write-Host "  measured $($m.Left),$($m.Top)-$($m.Right),$($m.Bottom)  cover $($c.Left),$($c.Top)-$($c.Right),$($c.Bottom)"
    Write-Host ("  z: cover={0} measured={1}" -f (Get-TestZIndex -Window $cov), (Get-TestZIndex -Window $top))
    $exact = ($c.Left -eq $m.Left -and $c.Top -eq $m.Top -and $c.Right -eq $m.Right -and $c.Bottom -eq $m.Bottom)
    $covRel = (Get-LogCount $REL) - $rel0
    Assert ($exact -and $covRel -ge 2) "B0 a window behind one of exactly its frame counts as hidden (exact=$exact, $covRel release lines for its 2 panes)"
    $b = Invoke-HiddenSplit 'hnp1' 'hnp3' 'down'
    Write-Host "  while covered: released=$($b.Released) redrawn=$($b.Redrawn)"
    Assert ($b.Redrawn -eq 0) "B1 covered: the split redraws no pane ($($b.Redrawn) redraw lines)"
    Assert ($b.Released -le 1) "B2 and releases at most the new pane's target ($($b.Released) release lines)"
    $drwB = Get-LogCount $DRW
    [void](Set-TestWindowPos -Window $cov -X $ax -Y ($wa.Top + 330) -Width $aw -Height 200)
    # Uncovering sends the window nothing: the visibility poll (250 ms) is
    # what reveals it, and a capture asked of a pane still hidden is never
    # answered. Give the poll a few ticks first.
    Start-Sleep -Seconds 1
    $d = Test-PaneDraws 'hnp3'
    Assert $d.Ok "B3 uncovered: the new pane draws its text ($($d.Why))"
    if (-not $d.Ok) {
        foreach ($p in 'hnp1', 'hnp2') { Write-Host "  diag $p draws: $((Test-PaneDraws $p 3).Why)" }
        Write-Host "  diag list: $((Invoke-Verb @('+list', '--json')).Text)"
    }
    Assert ((Get-LogCount $DRW) -gt $drwB) "B4 the reveal redraws (positive control: $((Get-LogCount $DRW) - $drwB) lines)"

    # ---- C: resizing a zoomed window on view (T2982) -------------------------
    # SIZE_RESTORED fires for every programmatic resize step; the occlusion
    # re-ask it ran used to re-show the panes behind the zoom on each step,
    # which drew them again and released them again.
    Write-Host '== C: resize steps of a zoomed window on view'
    # The measured window's visible pane count, once it reads $Want or the
    # timeout runs out (then whatever it last read).
    function Wait-VisiblePanes([int]$Want, [int]$TimeoutMs = 5000) {
        $deadline = (Get-Date).AddMilliseconds($TimeoutMs)
        do {
            $n = @(Get-TestChildWindows -Window $top -Class 'GhozttyTerminal' | Where-Object Visible).Count
            if ($n -eq $Want) { return $n }
            Start-Sleep -Milliseconds 100
        } while ((Get-Date) -lt $deadline)
        return $n
    }
    $vis = @(Get-TestChildWindows -Window $top -Class 'GhozttyTerminal' | Where-Object Visible)
    if ($vis.Count -lt 3) { throw "setup C: expected 3 visible panes, saw $($vis.Count)" }
    [void](Send-TestKeys -Window $top -Target ([IntPtr][int64]$vis[0].Hwnd) -Modifiers @('ctrl', 'shift') -Key 'Enter')
    $zv = Wait-VisiblePanes 1
    Start-Sleep -Milliseconds 500   # settle: quiet interval - the zoom's own release lines land before the count is taken
    Assert ($zv -eq 1) "C0 zoomed: one pane on view ($zv)"
    $rel0 = Get-LogCount $REL
    $drw0 = Get-LogCount $DRW
    $m = @(Get-TestWindows -ProcessId $appPid -Class 'GhozttyWindow') | Where-Object { [int64]$_.Hwnd -eq [int64]$top } | Select-Object -First 1
    foreach ($i in 1..6) {
        [void](Set-TestWindowPos -Window $top -X $m.Left -Y $m.Top -Width ($m.Width - 16 * $i) -Height ($m.Height - 8 * $i))
        Start-Sleep -Milliseconds 300
    }
    Start-Sleep -Milliseconds 800   # settle: a fixed window - the red case is the count moving after the last step, so it waits the span
    $cRel = (Get-LogCount $REL) - $rel0
    $cDrw = (Get-LogCount $DRW) - $drw0
    Write-Host "  six resize steps: released=$cRel redrawn=$cDrw"
    Assert ($cDrw -eq 0 -and $cRel -eq 0) "C1 the steps neither redraw nor release the panes behind the zoom ($cDrw redraw, $cRel release lines)"
    [void](Set-TestWindowPos -Window $top -X $m.Left -Y $m.Top -Width $m.Width -Height $m.Height)
    [void](Send-TestKeys -Window $top -Target ([IntPtr][int64]$vis[0].Hwnd) -Modifiers @('ctrl', 'shift') -Key 'Enter')
    $uv = Wait-VisiblePanes 3
    Assert ($uv -eq 3) "C2 unzoomed: all three panes on view again ($uv)"

    # ---- D: hero mode in a covered window takes no snapshots (T2982) ---------
    Write-Host '== D: the hero heartbeat in a covered window'
    # The heartbeat's held/unheld lines carry its running request count, so
    # the requests made while covered are the difference between the two.
    function Get-HeldLines {
        if (-not (Test-Path $errlog)) { return @() }
        return @(Select-String -Path $errlog -Pattern 'hero snap (held|unheld) .*requests=(\d+)' -ErrorAction SilentlyContinue |
            ForEach-Object { [pscustomobject]@{ Kind = $_.Matches[0].Groups[1].Value; Requests = [int64]$_.Matches[0].Groups[2].Value } })
    }
    function Set-Covered([bool]$On) {
        if ($On) {
            $mm = @(Get-TestWindows -ProcessId $appPid -Class 'GhozttyWindow') | Where-Object { [int64]$_.Hwnd -eq [int64]$top } | Select-Object -First 1
            [void](Set-TestWindowPos -Window $cov -X $mm.Left -Y $mm.Top -Width $mm.Width -Height $mm.Height)
            # The hero chord brought the measured window to the front. Raise
            # the cover the way B opened it: focusing a named window that
            # exists brings it to the top. (A topmost pin does not hold - the
            # app clears an injected one, T142.)
            # It answers "already exists; focused it" on stderr, which this
            # script's Stop preference would otherwise turn into a throw.
            try { [void](Invoke-Verb @('+new-window', '--target=hnpcov', '--focus')) } catch { }
            $zc = Get-TestZIndex -Window $cov; $zm = Get-TestZIndex -Window $top
            if ($zc -lt 0 -or $zc -ge $zm) { Write-Host "  diag cover not above measured after focus (z cover=$zc measured=$zm)" }
        } else {
            [void](Set-TestWindowPos -Window $cov -X $ax -Y ($wa.Top + 330) -Width $aw -Height 200)
        }
        Start-Sleep -Milliseconds 1500   # settle: the product's timers are the subject - several visibility polls (250 ms) and hero heartbeats (150 ms)
    }
    [void](Send-TestKeys -Window $top -Target ([IntPtr][int64]$vis[0].Hwnd) -Modifiers @('ctrl', 'shift') -Key 'Space')
    $hv = Wait-VisiblePanes 1
    Assert ($hv -eq 1) "D0 hero mode: one pane on view, the rest in the carousel ($hv)"
    $h0 = @(Get-HeldLines).Count
    function Get-LogLineCount { if (Test-Path $errlog) { @(Get-Content $errlog).Count } else { 0 } }
    $marks = [ordered]@{ start = (Get-LogLineCount) }
    Set-Covered $true
    Start-Sleep -Milliseconds 1500   # settle: a fixed window - ten heartbeats that must ask for nothing
    $marks['covered1'] = Get-LogLineCount
    Set-Covered $false
    Start-Sleep -Milliseconds 1500   # settle: a fixed window - ten heartbeats that may ask (the D3 control)
    $marks['shown1'] = Get-LogLineCount
    Set-Covered $true
    $marks['covered2'] = Get-LogLineCount
    Set-Covered $false
    $marks['shown2'] = Get-LogLineCount
    $new = @(Get-HeldLines | Select-Object -Skip $h0)
    Write-Host "  held/unheld lines: $(($new | ForEach-Object { "$($_.Kind)=$($_.Requests)" }) -join ' ')"
    $ok = $new.Count -ge 4 -and $new[0].Kind -eq 'held' -and $new[1].Kind -eq 'unheld' -and $new[2].Kind -eq 'held'
    Assert $ok "D1 covering the window holds the hero heartbeat, uncovering lets it go (held, unheld, held: $($new.Count) lines)"
    if (-not $ok) {
        Write-Host "  diag phase ends (log line): $(($marks.GetEnumerator() | ForEach-Object { "$($_.Key)=$($_.Value)" }) -join ' ')"
        Select-String -Path $errlog -Pattern 'hero snap (held|unheld|paused|resumed)|window (hidden|revealed)|toggle_hero' |
            Where-Object { $_.LineNumber -gt $marks['start'] - 200 } | ForEach-Object { Write-Host "  diag $($_.LineNumber): $($_.Line)" }
    }
    if ($ok) {
        Assert ($new[1].Requests -eq $new[0].Requests) "D2 covered, the heartbeat asks for no snapshot ($($new[1].Requests - $new[0].Requests) requests over ~3 s)"
        Assert ($new[2].Requests -gt $new[1].Requests) "D3 on view, it asks again (positive control: $($new[2].Requests - $new[1].Requests) requests)"
    }

    # ---- E: every window minimized parks the visibility poll (T2991) --------
    # The 250 ms poll used to tick for the life of the process. With every
    # window minimized its answer cannot change until a restore, so it stops;
    # the park and resume lines carry the running tick count, so the ticks
    # delivered while parked are their difference.
    Write-Host '== E: the visibility poll with every window minimized'
    function Get-PollLines {
        if (-not (Test-Path $errlog)) { return @() }
        return @(Select-String -Path $errlog -Pattern 'visibility poll (parked|resumed).*ticks=(\d+)' -ErrorAction SilentlyContinue |
            ForEach-Object { [pscustomobject]@{ Kind = $_.Matches[0].Groups[1].Value; Ticks = [int64]$_.Matches[0].Groups[2].Value; Line = $_.Line } })
    }
    [void](Send-TestKeys -Window $top -Target ([IntPtr][int64]$vis[0].Hwnd) -Modifiers @('ctrl', 'shift') -Key 'Space')   # leave hero mode
    [void](Wait-VisiblePanes 3)
    $p0 = @(Get-PollLines).Count
    $all = @(Get-TestWindows -ProcessId $appPid -Class 'GhozttyWindow')
    foreach ($w in $all) { [void](Send-TestSysCommand -Window ([IntPtr][int64]$w.Hwnd) -Command minimize) }
    Start-Sleep -Milliseconds 2500   # settle: a fixed window - ten poll periods that must deliver no tick
    $parked = @(Get-PollLines | Select-Object -Skip $p0)
    $drwE = Get-LogCount $DRW
    [void](Send-TestSysCommand -Window $top -Command restore)
    $d = Test-PaneDraws 'hnp1'
    Start-Sleep -Milliseconds 1000   # settle: a fixed window - four poll periods that must tick (the E4 control)
    $after = @(Get-PollLines | Select-Object -Skip $p0)
    Write-Host "  $($all.Count) windows minimized; poll lines: $(($after | ForEach-Object { "$($_.Kind)=$($_.Ticks)" }) -join ' ')"
    $okE = $parked.Count -ge 1 -and $parked[-1].Kind -eq 'parked'
    Assert $okE "E1 every window minimized: the visibility poll parks ($($parked.Count) lines while minimized)"
    $res = @($after | Where-Object Kind -eq 'resumed')
    if ($okE -and $res.Count -ge 1) {
        Assert ($res[0].Ticks -eq $parked[-1].Ticks) "E2 no poll tick fires while parked ($($res[0].Ticks - $parked[-1].Ticks) ticks over ~2.5 s)"
        Assert $d.Ok "E3 restored: the poll resumes and the pane draws ($($d.Why); $($res[0].Line.Trim()))"
    } else {
        Assert $false "E2/E3 the restore resumes the poll (no resumed line after the park)"
    }
    Assert ((Get-LogCount $DRW) -gt $drwE) "E4 the restore redraws (positive control: $((Get-LogCount $DRW) - $drwE) lines)"
    foreach ($w in $all) { if ([int64]$w.Hwnd -ne [int64]$top) { [void](Send-TestSysCommand -Window ([IntPtr][int64]$w.Hwnd) -Command restore) } }

    $crashed = (Test-Path $errlog) -and (Select-String -Path $errlog -Pattern 'Segmentation fault|panic' -Quiet)
    Assert (-not $crashed) 'X1 no segfault or panic in the app log'
    Assert (-not (Test-TestDesktopLeak -ProcessId $appPid)) 'X2 GUI never became visible on the interactive desktop'
} catch {
    $script:fail++
    Write-Host "FAIL  aborted: $($_.Exception.Message)" -ForegroundColor Red
} finally {
    [void](Stop-RepoGhoztty -Exe $exe -AppOnly -SettleMs 500)
    Remove-TestDesktop
}

$fgSeen = @(Stop-TestForegroundWatch)
$leaked = @(Get-TestLaunchedPids | Where-Object { $fgSeen -contains $_ })
Assert ($leaked.Count -eq 0) "no test-desktop app ever became foreground on the interactive desktop (saw $($leaked -join ','))"

Complete-TestBody  # T1039/T1511: before the stamp, which is a child process reading this run's state
if ($script:fail -eq 0) {
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $repo 'scripts\guard-due.ps1') `
        update -Guard hidden-new-pane -Repo $repo 2>&1 | ForEach-Object { "  $_" }
}
Write-TestVerdict -Pass $script:pass -Fail $script:fail -Label 'HIDDEN-NEW-PANE'
