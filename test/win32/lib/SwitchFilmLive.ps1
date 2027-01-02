# T4626 - only dot-sourced after scripts/night-window.ps1 check has opened D104.
# input-desktop-helper: Live branch captures the input desktop via WGC and clicks real sidebar rows; preflight stays on the background test desktop.
# input-desktop-entry: Invoke-SwitchFilmLive unless -Preflight -- WGC monitor film and interactive sidebar clicks only after D104.
# Every desktop/window/input/capture operation stays inside this opt-in path.
. (Join-Path $PSScriptRoot 'CleanSlate.ps1')
. (Join-Path $PSScriptRoot 'TestDesktop.ps1')
. (Join-Path $PSScriptRoot 'PaneCapture.ps1')
. (Join-Path $PSScriptRoot 'BuildMode.ps1')
. (Join-Path $PSScriptRoot 'InputClock.ps1')
. (Join-Path $PSScriptRoot 'UserPresence.ps1')
. (Join-Path $PSScriptRoot 'SwitchBurstLive.ps1')

function Assert-SwitchFilmApp($App) {
    if (-not $App -or -not $App.Process -or $App.Process.HasExited) { throw 'app crashed or exited during switch film' }
}
function Invoke-SwitchFilmIpc([string]$Action, [string[]]$Arguments) {
    $r = Invoke-GhozttyIpc -Action $Action -Arguments $Arguments
    if (-not $r -or -not $r.success) { throw "switch fixture IPC failed: $Action $($Arguments -join ' ')" }
    return $r
}
function Get-SwitchFilmNarrowCount {
    $list = Invoke-SwitchFilmIpc 'list' @()
    $windows = @($list.data.windows | Where-Object { $_.target -eq 't4626-narrow' })
    if ($windows.Count -ne 1) { throw "NARROW workspace missing from +list (found $($windows.Count))" }
    $leaves = [System.Collections.ArrayList]::new()
    $walk = {
        param($node)
        if ($null -eq $node) { return }
        if ($node.type -eq 'leaf') { [void]$leaves.Add($node.terminal) }
        elseif ($node.type -eq 'split') { & $walk $node.left; & $walk $node.right }
    }
    foreach ($tab in @($windows[0].tabs)) { & $walk $tab.splits }
    $minimized = @($leaves | Where-Object { $_.minimized -eq $true }).Count
    $visible = @($leaves | Where-Object { $_.minimized -ne $true -and $_.stashed -ne $true }).Count
    if ($minimized -lt 1 -or $visible -lt 1) {
        throw "NARROW not folded: minimized=$minimized visible=$visible leaves=$($leaves.Count)"
    }
    return $minimized
}
function Get-SwitchFilmLogLine([string]$Path, [string]$Pattern) {
    $deadline = (Get-Date).AddSeconds(4)
    do {
        $lines = @(Get-Content -LiteralPath $Path -ErrorAction SilentlyContinue)
        $last = @($lines | Where-Object { $_ -match $Pattern } | Select-Object -Last 1)
        if ($last.Count) { return [string]$last[0] }
        Start-Sleep -Milliseconds 60
    } while ((Get-Date) -lt $deadline)
    throw "missing switch fixture log line: $Pattern"
}
# powershell.exe is DPI-unaware: Screen.Bounds and a Form's place come scaled,
# while the capture and the window's own bounds are physical pixels. At 125% a
# maximized window then outgrew its backing. Run what places either in a
# per-monitor-aware thread context.
function Invoke-SwitchFilmPhysical([scriptblock]$Do) {
    if (-not ('T4626Dpi' -as [type])) {
        Add-Type -TypeDefinition 'using System; using System.Runtime.InteropServices; public static class T4626Dpi { [DllImport("user32.dll")] public static extern IntPtr SetThreadDpiAwarenessContext(IntPtr c); [DllImport("user32.dll")] public static extern int GetSystemMetrics(int i); }'
    }
    $old = [T4626Dpi]::SetThreadDpiAwarenessContext([IntPtr](-4))
    try { & $Do } finally { if ($old -ne [IntPtr]::Zero) { [void][T4626Dpi]::SetThreadDpiAwarenessContext($old) } }
}
function New-SwitchFilmBackdrop([int]$X, [int]$Y, [int]$W, [int]$H) {
    Add-Type -AssemblyName System.Windows.Forms
    Add-Type -AssemblyName System.Drawing
    $bitmap = New-Object Drawing.Bitmap 8,1
    for ($stripeX = 0; $stripeX -lt 8; $stripeX++) {
        $bitmap.SetPixel($stripeX,0, $(if ($stripeX -lt 4) { [Drawing.Color]::Lime } else { [Drawing.Color]::Magenta }))
    }
    $form = New-Object Windows.Forms.Form
    $form.FormBorderStyle = [Windows.Forms.FormBorderStyle]::None
    $form.StartPosition = [Windows.Forms.FormStartPosition]::Manual
    $form.Location = New-Object Drawing.Point $X,$Y
    $form.Size = New-Object Drawing.Size $W,$H
    $form.BackgroundImage = $bitmap
    $form.BackgroundImageLayout = [Windows.Forms.ImageLayout]::Tile
    $form.ShowInTaskbar = $false
    $form.Show()
    return [pscustomobject]@{ Form=$form; Bitmap=$bitmap }
}
function Save-SwitchFilmBadFrames($Film, $Result, [string]$Dir) {
    # Up to six PNGs: neighbours of the first incoherent frame and of the
    # first stripe reveal, when those are different frames.
    $saved = @{}
    foreach ($center in @($Result.FirstBad, $Result.FirstExposure)) {
        if ($null -eq $center) { continue }
        $first = [int]$center
        for ($n = [math]::Max(0,$first-1); $n -le [math]::Min($Film.Kept.Count-1,$first+1); $n++) {
            if ($saved.ContainsKey($n)) { continue }
            [void]([GfcSession]::WritePng($Film.Kept[$n], (Join-Path $Dir "frame-$n.png")))
            $saved[$n] = $true
        }
    }
}
function Invoke-SwitchFilmLive([string]$Repo, [string]$Placement, [int]$WarmClicks,
    [ValidateSet('fade','cut','noshrink','redirected')][string]$Variant = 'fade', [switch]$Preflight, [int]$KeepFilms = 0,
    # T4691: film fast A/B/A bursts at these paces instead of single switches.
    [int[]]$BurstGapMs = @(), [int]$BurstClicks = 10) {
    $exe = Join-Path $Repo 'zig-out\bin\ghoztty.exe'
    [void](Assert-GhozttyIsolatedBuild -Exe $exe -Announce)
    if ($WarmClicks -lt 10) { throw 'ten warm A/B switches required' }
    $env:GHOZTTY_PIPE_SUFFIX = "-t4626-$PID"
    $env:ZIG_GLOBAL_CACHE_DIR = 'D:\zig-global-cache'
    $CutControl = $Variant -eq 'cut'
    if ($CutControl) { $env:GHOZTTY_TEST_PANE_CUT = '1' }
    else { Remove-Item Env:GHOZTTY_TEST_PANE_CUT -ErrorAction SilentlyContinue }
    # T4675: one suspect removed per variant, in this isolated app only.
    if ($Variant -eq 'noshrink') { $env:GHOZTTY_HIDDEN_SWAP_SHRINK = '0' }
    else { Remove-Item Env:GHOZTTY_HIDDEN_SWAP_SHRINK -ErrorAction SilentlyContinue }
    if ($Variant -eq 'redirected') { $env:GHOZTTY_COMP_NOREDIR = '0' }
    else { Remove-Item Env:GHOZTTY_COMP_NOREDIR -ErrorAction SilentlyContinue }
    if ($Preflight -and $env:GHOZTTY_TEST_INTERACTIVE -eq '1') { throw 'preflight requires a background test desktop' }
    $out = Join-Path $Repo ("temp\scratch\T4626-{0}-{1}-{2}" -f $PID,$Placement, $(if ($Preflight) { "$Variant-preflight" } else { $Variant }))
    [void](New-Item -ItemType Directory -Force -Path $out)
    $log = Join-Path $out 'app.log'
    $backdrop = $null; $app = $null; $td = $null; $capture = $null; $ownInputUnsafe = $false
    if (-not $Preflight) { Start-OwnInputClock }
    try {
        # Primary monitor, physical pixels. Restored is bounded; maximized
        # covers the monitor. A single source rect is used by ALL controls.
        Add-Type -AssemblyName System.Windows.Forms, System.Drawing
        $screen = Invoke-SwitchFilmPhysical { New-Object Drawing.Rectangle 0,0,([T4626Dpi]::GetSystemMetrics(0)),([T4626Dpi]::GetSystemMetrics(1)) }
        if ($Placement -eq 'maximized') {
            $x = $screen.X; $y = $screen.Y; $w = $screen.Width; $h = $screen.Height
        } else {
            $x = $screen.X + 40; $y = $screen.Y + 40
            $w = [math]::Min(1500,$screen.Width-80); $h = [math]::Min(950,$screen.Height-80)
        }
        if ($w -lt 600 -or $h -lt 200) { throw 'monitor cannot hold switch capture' }
        # A 4K frame is 32 MB and a switch's film runs past 30 of them.
        $budget = if ($Placement -eq 'maximized') { 2GB } else { 1GB }
        if (-not $Preflight -and [math]::Floor($budget / ([double]$w*$h*4)) -lt 20) {
            throw 'full-window capture exceeds bounded frame budget; cannot certify coverage'
        }
        if (-not $Preflight) {
            # Backing extends beyond a restored window's nonclient inset;
            # after launch crop this control to the app's actual DWM bounds.
            $margin = if ($Placement -eq 'restored') { 16 } else { 0 }
            $bx = $x - $margin; $by = $y - $margin
            $bw = $w + 2*$margin; $bh = $h + 2*$margin
            $backdrop = Invoke-SwitchFilmPhysical { New-SwitchFilmBackdrop $bx $by $bw $bh }
            $backdrop.Form.Refresh()
            [Windows.Forms.Application]::DoEvents()
            $capture = Start-FrameCapture -X $bx -Y $by -W $bw -H $bh -KeepFrames 2 -SampleEvery 0 -QueueBytes 1GB -Duplication
            $deadline = (Get-Date).AddSeconds(3)
            while ($capture.Stats.Captured -lt 2 -and (Get-Date) -lt $deadline) {
                [Windows.Forms.Application]::DoEvents()
                Start-Sleep -Milliseconds 10
            }
            $bareFilm = Stop-FrameCapture -Session $capture
            $capture.Dispose(); $capture = $null
            if ($bareFilm.Stats.Captured -lt 2 -or $bareFilm.Kept.Count -lt 2) { throw 'incomplete backing control' }
            $back = $bareFilm.Kept[$bareFilm.Kept.Count-1]
        }
        # One shared single-window fixture; private config/endpoint and debug
        # process only. A and B have different splits; VIEW has an offline
        # markdown pane. NARROW gets more right-side panes than fit at 225 DIP;
        # the post-switch +list check certifies that a blade actually folded.
        $td = New-TestDesktop -Interactive:(!$Preflight)
        $app = Start-OnTestDesktop -Exe $exe -Arguments @('--config-default-files=false','--macos-window-mode=single',
            '--session-persistence=false','--macos-pane-sidebar=expanded') -StdErr $log
        Assert-SwitchFilmApp $app
        $top = Wait-TestWindow -ProcessId $app.Pid -Class 'GhozttyWindow'
        if ($top -eq [IntPtr]::Zero) { throw 'app did not create shared window' }
        if ($Placement -eq 'maximized') {
            Add-Type -TypeDefinition 'using System; using System.Runtime.InteropServices; public static class T4626Win { [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr h, int mode); }' -ErrorAction SilentlyContinue
            [void][T4626Win]::ShowWindow($top,3)
        } else { if (-not (Set-TestWindowPos -Window $top -X $x -Y $y -Width $w -Height $h)) { throw 'cannot position shared window' } }
        # settle: let the 300 ms resize debounce finish before measuring the bounds used to create the parked workspaces.
        Start-Sleep -Milliseconds 400
        $actual = if ($Preflight) {
            $r = Get-TestWindowRect -Window $top
            @($r.Left,$r.Top,$r.Width,$r.Height)
        } else { Get-FrameCaptureWindowRect $top }
        if ($actual[2] -lt 600 -or $actual[3] -lt 200) { throw 'invalid shared-window geometry' }
        # Whole 4K frames read back too slowly: the first maximized film lost 3
        # to 16 a switch. The top band holds the chrome, the sidebar and a part
        # of every pane column, at a size the capture keeps up with.
        if (-not $Preflight -and $Placement -eq 'maximized') { $actual[3] = [math]::Min($actual[3], 480) }
        if (-not $Preflight) {
            $back = Get-SwitchFilmCrop $back ($actual[0]-$bx) ($actual[1]-$by) $actual[2] $actual[3]
            $bareFilm = $null
        }
        $x = $actual[0]; $y = $actual[1]; $w = $actual[2]; $h = $actual[3]
        [void](Invoke-SwitchFilmIpc 'new-window' @('--target=t4626-a','--title=SWITCH-A','--focus'))
        [void](Invoke-SwitchFilmIpc 'split' @('--target=t4626-a','--direction=right','--name=t4626-a2'))
        [void](Invoke-SwitchFilmIpc 'new-window' @('--target=t4626-b','--title=SWITCH-B','--command=cmd /K ping -n 2 127.0.0.1'))
        [void](Invoke-SwitchFilmIpc 'split' @('--target=t4626-b','--direction=down','--name=t4626-b2'))
        [void](Invoke-SwitchFilmIpc 'new-window' @('--target=t4626-view','--title=SWITCH-VIEW'))
        $view = Join-Path $out 'viewer.md'
        [IO.File]::WriteAllText($view,"# Switch film viewer`n`nOffline viewer content for this fixture.`n")
        [void](Invoke-SwitchFilmIpc 'split' @('--target=t4626-view','--direction=right',"--view=$view"))
        [void](Invoke-SwitchFilmIpc 'new-window' @('--target=t4626-narrow','--title=SWITCH-NARROW'))
        $dpi = [int](Get-TestWindowDpi -Window $top)
        if ($dpi -le 0) { $dpi = 96 }
        # One more pane than even the full measured window can hold at 225 DIP
        # per blade; the sidebar leaves still less room for the pane grid.
        $narrowPanes = [math]::Min(20, [math]::Floor(($w * 96.0 / $dpi) / 225) + 2)
        for ($pane = 2; $pane -le $narrowPanes; $pane++) {
            $args = @('--target=t4626-narrow','--direction=right',"--name=t4626-narrow$pane")
            if ($pane -gt 2) { $args += "--pane=t4626-narrow$($pane-1)" }
            [void](Invoke-SwitchFilmIpc 'split' $args)
        }
        $ws = Invoke-SwitchFilmIpc 'workspaces' @('--op=state')
        if ($ws.data.windows_with_hwnd -ne 1 -or $ws.data.active -ne 't4626-a') { throw 'shared single-window fixture not ready' }
        $sb = @(Get-TestChildWindows -Window $top -Class 'GhozttyPaneSidebar' | Where-Object Visible | Select-Object -First 1)
        if ($sb.Count -ne 1) { throw 'shared sidebar missing' }
        $line = Get-SwitchFilmLogLine $log 'pane sidebar (outline|rows) mode=expanded'
        if ($line -notmatch 'pane sidebar outline mode=expanded') {
            if ($line -notmatch ' scope=(-?\d+),(-?\d+)') { throw 'all-windows sidebar scope missing' }
            if (-not (Send-TestMouse -Window $top -Target ([IntPtr]$sb[0].Hwnd) -X ($sb[0].Left+[int]$Matches[1]) -Y ($sb[0].Top+[int]$Matches[2]))) { throw 'cannot set all-windows scope' }
        }
        [void](Get-SwitchFilmLogLine $log 'pane sidebar outline mode=expanded')
        if (-not $Preflight) { Save-OwnInputLedger }
        # B's live output ends before the first film: text that scrolls in the
        # middle of one is in neither endpoint and reads as a blank pane.
        $deadline = (Get-Date).AddSeconds(20)
        while ((Invoke-SwitchFilmIpc 'read' @('--name=t4626-b') | ConvertTo-Json -Depth 6) -notmatch 'Average = ') {
            if ((Get-Date) -gt $deadline) { throw 'the live pane never finished its output' }
            Start-Sleep -Milliseconds 250
        }
        $regions = Get-SwitchFilmRegions $w $h ([int]$sb[0].Width)
        if ($BurstGapMs.Count) {
            $ctx = [pscustomobject]@{ App=$app; Top=$top; Sidebar=[IntPtr]$sb[0].Hwnd; Desktop=$td; Log=$log; Out=$out
                X=$x; Y=$y; W=$w; H=$h; Regions=$regions; Back=$(if ($Preflight) { $null } else { $back }); Budget=2GB }
            $bursts = @(if ($Preflight) { Invoke-SwitchBurst $ctx $BurstGapMs $BurstClicks -Preflight }
                # input-desktop-call: the live half of this file's own D104-gated entry.
                else { Invoke-SwitchBurst $ctx $BurstGapMs $BurstClicks })
            $unproven = Get-SwitchFilmVariantFault $Variant @(Get-Content -LiteralPath $log)
            if ($unproven) { throw "variant $Variant did not take effect: $unproven" }
            Write-Host "SWITCH BURST ($Variant): evidence $out"
            return $bursts
        }
        $reports = [System.Collections.ArrayList]::new()
        # A film with a hole proves nothing about the frame it lost, so warm
        # switches go on until -WarmClicks of them were filmed whole (10 more at
        # most). A retake never forgives: an exposure or a blank pane in ANY film,
        # whole or not, fails the run.
        $plan = @(Get-SwitchFilmSchedule $(if ($Preflight) { $WarmClicks } else { $WarmClicks + 10 }))
        for ($i = 0; $i -lt $plan.Count; $i++) {
            Assert-SwitchFilmApp $app
            if (-not $Preflight -and @($reports | Where-Object { $_.Stage -eq 'repeat' -and $_.Whole }).Count -ge $WarmClicks) { break }
            $target = $plan[$i].Target
            $state = Invoke-SwitchFilmIpc 'workspaces' @('--op=state')
            $leaving = [string]$state.data.active
            $want = "t4626-$($target.ToLowerInvariant())"
            if ($leaving -eq $want -or $state.data.windows_with_hwnd -ne 1) { throw "no switch at click $i ($leaving -> $want)" }
            $groups = Get-SwitchFilmLogLine $log 'pane sidebar all-windows groups='
            $outline = Get-SwitchFilmLogLine $log 'pane sidebar outline mode=expanded'
            $point = Get-SwitchFilmClick $groups $outline "SWITCH-$target"
            # Log IO must not extend the WGC film or consume its frame budget.
            $timingBefore = @(Get-Content -LiteralPath $log -ErrorAction SilentlyContinue | Where-Object { $_ -match 'workspace switch timing click_to_commit_us=' }).Count
            $fadesBefore = @(Get-Content -LiteralPath $log -ErrorAction SilentlyContinue | Where-Object { $_ -match 'workspace pane cross-fade started' }).Count
            $endedBefore = @(Get-Content -LiteralPath $log -ErrorAction SilentlyContinue | Where-Object { $_ -match 'workspace pane cross-fade ended' }).Count
            $sweptBefore = Get-SwitchFilmLateLayouts (Get-Content -LiteralPath $log -ErrorAction SilentlyContinue)
            if (-not $Preflight) {
                # Carry the test's preceding click without treating it as a
                # person's return; any newer human input still closes the gate.
                $presence = Get-UserPresence -CarryOwnInput
                if ($presence.Present) { $ownInputUnsafe = $true; throw "user returned before live click $i ($($presence.Reason))" }
            }
            # Keep WGC running across the before rest, click and after rest.
            if (-not $Preflight) {
                # At 4K this retains at most 64 full frames (~2 GiB). Capture
                # a short rest/click/rest span; ordinary cadence is outside it.
                $keep = [math]::Min(128,[math]::Floor($budget / ([double]$w*$h*4)))
                if ($keep -lt 20) { throw 'full-window capture exceeds bounded frame budget; cannot certify coverage' }
                $capture = Start-FrameCapture -X $x -Y $y -W $w -H $h -KeepFrames $keep -SampleEvery 0 -QueueBytes 1GB -Buffers 16 -Duplication # a busy GPU lost frames with fewer
                Start-Sleep -Milliseconds 40
            }
            Assert-SwitchFilmApp $app
            if (-not $Preflight) {
                $presence = Get-UserPresence -CarryOwnInput
                if ($presence.Present) { $ownInputUnsafe = $true; throw "user returned during capture before click $i ($($presence.Reason))" }
            }
            $clickQpc = [GfcClock]::Now()
            if (-not (Send-TestMouse -Window $top -Target ([IntPtr]$sb[0].Hwnd) -X ($sb[0].Left+$point.X) -Y ($sb[0].Top+$point.Y))) { throw "click $i not delivered" }
            $deadline = (Get-Date).AddSeconds(3)
            do {
                Assert-SwitchFilmApp $app
                $now = Invoke-SwitchFilmIpc 'workspaces' @('--op=state')
                if ([string]$now.data.active -eq $want) { break }
                Start-Sleep -Milliseconds 25
            } while ((Get-Date) -lt $deadline)
            if ([string]$now.data.active -ne $want -or $now.data.windows_with_hwnd -ne 1) { throw "no switch at click $i (wanted $want)" }
            if (-not $Preflight) {
                # To the end of the fade, however slow a first visit is.
                do {
                    Start-Sleep -Milliseconds 40
                    $ended = @(Get-Content -LiteralPath $log -ErrorAction SilentlyContinue | Where-Object { $_ -match 'workspace pane cross-fade ended' }).Count
                } while (-not $CutControl -and $ended -le $endedBefore -and (Get-Date) -lt $deadline)
            }
            Start-Sleep -Milliseconds $(if ($Preflight) { 400 } else { 150 })
            if (-not $Preflight) {
                $film = Stop-FrameCapture -Session $capture
                $ddaQpc = $capture.DdaPresentQpc.ToArray(); $ddaAccum = $capture.DdaAccum.ToArray()
                $capture.Dispose(); $capture = $null
                Save-OwnInputLedger
            }
            Assert-SwitchFilmApp $app
            $narrowMinimized = $null
            if ($want -eq 't4626-narrow') { $narrowMinimized = Get-SwitchFilmNarrowCount }
            $allTiming = @(Get-Content -LiteralPath $log -ErrorAction SilentlyContinue | Where-Object { $_ -match 'workspace switch timing click_to_commit_us=' })
            if ($allTiming.Count -le $timingBefore) { throw "no click-to-present timing logged at switch $i" }
            $timing = [string]$allTiming[$allTiming.Count-1]
            $late = (Get-SwitchFilmLateLayouts (Get-Content -LiteralPath $log -ErrorAction SilentlyContinue)) - $sweptBefore
            if ($Preflight) {
                $fadeNow = @(Get-Content -LiteralPath $log -ErrorAction SilentlyContinue | Where-Object { $_ -match 'workspace pane cross-fade started' }).Count
                if ($CutControl -and $fadeNow -ne $fadesBefore) { throw "pane-cut control started a fade at switch $i" }
                if (-not $CutControl -and $fadeNow -le $fadesBefore) { throw "no pane cross-fade started at switch $i" }
                $report = [pscustomobject]@{ Switch=$i; Stage=$plan[$i].Stage; From=$leaving; To=$want;
                    Geometry=$point; Timing=$timing; NarrowMinimized=$narrowMinimized; LateLayouts=$late; Clean=$true }
                [void]$reports.Add($report)
                $report | ConvertTo-Json -Depth 5 -Compress | Add-Content -Encoding ascii (Join-Path $out 'switches.jsonl')
                Write-Host "PREFLIGHT $i $leaving->$want $($point.Kind)=$($point.X),$($point.Y) narrow-minimized=$narrowMinimized $timing"
                continue
            }
            if ($film.Stats.Captured -lt 3 -or $film.Stats.Captured -ne $film.Kept.Count) { throw "incomplete capture at click $i" }
            if (-not $film.Stats.CursorDisabled -or $film.Stats.RefreshHz -le 0 -or
                $film.Stats.DdaPresents -le 0 -or $film.Stats.DdaAccessLost -or
                $film.Stats.DdaNote -or $film.Stats.Errors.Count -gt 0) {
                throw "capture fidelity unknown at click $i (cursor=$($film.Stats.CursorDisabled) hz=$($film.Stats.RefreshHz) dda=$($film.Stats.DdaPresents) lost=$($film.Stats.DdaAccessLost) note=$($film.Stats.DdaNote) errors=$($film.Stats.Errors -join ';'))"
            }
            $endpoints = Get-SwitchFilmEndpoints $film $clickQpc
            $score = Measure-SwitchFilm $film $back $endpoints.Before $endpoints.After $regions -Partial
            $hole = Get-SwitchFilmIncomplete $film $clickQpc
            $ink = Measure-SwitchInk $film $endpoints.Before $endpoints.After $regions -StopQpc $film.Stats.StopQpc
            $swlog = @(Get-Content -LiteralPath $log -ErrorAction SilentlyContinue | Where-Object { $_ -match 'workspace pane cross-fade started' })
            if ($CutControl -and $swlog.Count -ne $fadesBefore) { throw "pane-cut control started a fade at switch $i" }
            if (-not $CutControl -and $swlog.Count -le $fadesBefore) { throw "no pane cross-fade started at switch $i" }
            $report = [pscustomobject]@{ Switch=$i; Stage=$plan[$i].Stage; From=$leaving; To=$want;
                ClickQpc=$clickQpc; Frames=$score.Frames; Counts=$score.Counts; FirstBad=$score.FirstBad;
                Affected=$score.Affected; ExposedFrames=$score.ExposureFrames;
                FirstExposed=$score.FirstExposure; ExposedRegions=$score.ExposureAffected;
                Captured=$film.Stats.Captured; SlotGaps=$film.Stats.SlotGaps;
                QueueDropped=$film.Stats.QueueDropped; DdaSkipped=$(if ($film.Account) { $film.Account.Skipped } else { -1 });
                # When each missed frame was due, ms from the click, beside the film's own ends.
                Accounting="$($film.Account)"; SkippedMs=@($film.Account.SkippedQpc | ForEach-Object { [math]::Round(($_ - $clickQpc) * 1000.0 / [GfcClock]::Frequency, 1) });
                FrameMs=@($film.Kept | ForEach-Object { [math]::Round(($_.Qpc - $clickQpc) * 1000.0 / [GfcClock]::Frequency, 1) });
                # The raw stamps the accounting paired, in ticks from the click, so a
                # skip can be re-judged from the kept film (T4675).
                SlotTicks=@($film.Timeline | ForEach-Object { $_.Qpc - $clickQpc }); ArrivalTicks=@($film.Timeline | ForEach-Object { $_.ArrivalQpc - $clickQpc });
                DdaTicks=@($ddaQpc | ForEach-Object { $_ - $clickQpc }); DdaAccum=$ddaAccum; StartTicks=($film.Stats.StartQpc - $clickQpc); StopTicks=($film.Stats.StopQpc - $clickQpc);
                StopMs=[math]::Round(($film.Stats.StopQpc - $clickQpc) * 1000.0 / [GfcClock]::Frequency, 1);
                DdaPresents=$film.Stats.DdaPresents; RefreshHz=$film.Stats.RefreshHz;
                FadeStarted=($swlog.Count-$fadesBefore); Timing=$timing; NarrowMinimized=$narrowMinimized; LateLayouts=$late; Clean=$score.Clean;
                BlankFrames=@($ink.Blank | ForEach-Object { "$($_.Index):$($_.Region):$($_.Share)" }); LowestInk=$ink.Lowest; InkRegions=$ink.Measured; Settled=$ink.Settled;
                Whole=(-not $hole -and -not $film.Stats.QueueDropped -and $ink.Settled);
                Incomplete=$hole; BadFrames=@($score.Bad | ForEach-Object { "$($_.Index):$([math]::Round($_.Alpha,2)):$($_.Regions -join '+')" }) }
            [void]$reports.Add($report)
            $report | ConvertTo-Json -Depth 5 -Compress | Add-Content -Encoding ascii (Join-Path $out 'switches.jsonl')
            if ($i -lt $KeepFilms) {
                $filmDir = Join-Path $out "film-$i"
                [void](New-Item -ItemType Directory -Force -Path $filmDir)
                foreach ($f in $film.Kept) { [void]([GfcSession]::WritePng($f, (Join-Path $filmDir ('{0:D3}.png' -f $f.Index)))) }
            }
            if (-not $score.Clean) {
                $badDir = Join-Path $out "switch-$i"
                [void](New-Item -ItemType Directory -Force -Path $badDir)
                Save-SwitchFilmBadFrames $film $score $badDir
            }
            Write-Host "SWITCH $i $($plan[$i].Stage) $leaving->$want frames=$($score.Frames) old=$($score.Counts.Old) blend=$($score.Counts.Blend) new=$($score.Counts.New) bad=$($score.Counts.Bad) first=$($score.FirstBad) regions=$($score.Affected -join ',') exposed=$($score.ExposureFrames) first-exposed=$($score.FirstExposure) exposed-regions=$($score.ExposureAffected -join ',') blank=$($ink.Blank.Count) lowest-ink=$($ink.Lowest)/$($ink.Measured) settled=$($ink.Settled) skipped=$($report.DdaSkipped) gaps=$($film.Stats.SlotGaps) narrow-minimized=$narrowMinimized"
            if ($hole) { Write-Host "INCOMPLETE switch ${i}: $hole" }
            if ($null -ne $score.FirstBad) { Write-Host "BAD FRAME switch $i frame $($score.FirstBad): $($score.Affected -join ',') (evidence $badDir)" }
            $score = $null; $endpoints = $null; $film = $null
        }
        $fades = @(Get-Content -LiteralPath $log | Where-Object { $_ -match 'workspace pane cross-fade started' })
        if ($CutControl -and $fades.Count -ne 0) { throw "pane-cut control actually started $($fades.Count) fades" }
        if (-not $CutControl -and $fades.Count -lt $reports.Count) { throw "only $($fades.Count) pane fades started for $($reports.Count) switches" }
        $unproven = Get-SwitchFilmVariantFault $Variant @(Get-Content -LiteralPath $log)
        if ($unproven) { throw "variant $Variant did not take effect: $unproven" }
        if (-not $Preflight) {
            $worst = @($reports | Sort-Object -Property ExposedFrames -Descending | Select-Object -First 1)[0]
            Write-Host "WORST EXPOSURE switch=$($worst.Switch) exposed-frames=$($worst.ExposedFrames) first=$($worst.FirstExposed) regions=$($worst.ExposedRegions -join ',')"
        }
        Write-Host "SWITCH FILM ($Variant): $($reports.Count) switch(es), $($fades.Count) actual fades, evidence $out"
        return $reports.ToArray()
    } finally {
        if ($capture) { try { [void](Stop-FrameCapture -Session $capture) } catch {}; $capture.Dispose() }
        if (-not $Preflight -and -not $ownInputUnsafe) { Save-OwnInputLedger }
        if ($app) { [void](Stop-RepoGhoztty -Exe $exe -AppOnly) }
        if ($backdrop) { $backdrop.Form.Dispose(); $backdrop.Bitmap.Dispose() }
        if ($td) { Remove-TestDesktop }
        Remove-Item Env:GHOZTTY_TEST_PANE_CUT -ErrorAction SilentlyContinue
        Remove-Item Env:GHOZTTY_HIDDEN_SWAP_SHRINK -ErrorAction SilentlyContinue
        Remove-Item Env:GHOZTTY_COMP_NOREDIR -ErrorAction SilentlyContinue
    }
}
