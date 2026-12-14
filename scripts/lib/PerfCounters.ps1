# T3059 / T3302: parse the app's GHOZTTY_PERF counter lines into busy.perf.
# Moved out of scripts\perf-baseline.ps1 (T3302) so the parser is pure and
# testable: test\win32\perf-baseline-reader.ps1 section J feeds it log text.
# ASCII-only by design.

# T3059 (PA-C02): the app's own GHOZTTY_PERF counters over a span, parsed from
# the log text it wrote during that span. Every counter line is a rate over a
# window of >= 1 s, emitted only while its thread is doing work, so:
#   pty / agent_feed - only the busy pane produces output; mean over windows
#   queue_render     - per stream handler (target=); the busiest target's mean;
#                      notifies_per_s on the same line (T3061) is the wakeups
#                      actually posted after coalescing (null before T3061)
#   fps              - per pane (pane=); the pane with the most windows
#   wakeups          - per renderer thread, unlabelled; the MEDIAN, so the
#                      idle anchor pane's occasional window does not drag it
# bytes_per_batch is total bytes over total batches across the pty windows.
function Get-PerfCounters([string]$Text) {
    $lines = @(($Text -split "`r?`n") | Where-Object { $_ -match '\bperf ' })
    $mean = { param($xs) if (@($xs).Count) { [math]::Round((@($xs) | Measure-Object -Average).Average, 1) } else { $null } }
    $median = {
        param($xs)
        $s = @(@($xs) | Sort-Object)
        if (-not $s.Count) { return $null }
        if ($s.Count % 2) { return [double]$s[[int][math]::Floor($s.Count / 2)] }
        return [math]::Round(([double]$s[$s.Count / 2 - 1] + [double]$s[$s.Count / 2]) / 2, 1)
    }
    $pty = @(foreach ($l in $lines) {
            # coalesce_waits_per_s (PA-C22/T3302): the reader's coalescing waits
            # (T3060); absent from a pre-T3060 build.
            if ($l -match 'perf pty reads_per_s=(\d+) batches_per_s=(\d+) kb_per_s=(\d+)(?: coalesce_waits_per_s=(\d+))?') {
                [pscustomobject]@{ reads = [double]$Matches[1]; batches = [double]$Matches[2]; kb = [double]$Matches[3]; waits = $(if ($Matches[4]) { [double]$Matches[4] } else { $null }) }
            }
        })
    $feed = @(foreach ($l in $lines) {
            if ($l -match 'perf agent_feed kb_per_s=(\d+) slices_per_s=(\d+) feeds_per_s=(\d+) parse_ms_per_s=(\d+) lock_ms_per_s=(\d+) work_ms_per_s=(\d+) yield_ms_per_s=(\d+)') {
                [pscustomobject]@{ kb = [double]$Matches[1]; slices = [double]$Matches[2]; feeds = [double]$Matches[3]; parse = [double]$Matches[4]; lock = [double]$Matches[5]; work = [double]$Matches[6]; yield = [double]$Matches[7] }
            }
        })
    $qr = @(foreach ($l in $lines) {
            # notifies_per_s (T3061): the wakeups actually posted after coalescing;
            # absent from a pre-T3061 build, which posted one per request.
            if ($l -match 'perf queue_render_per_s=(\d+) target=(\S+)(?: notifies_per_s=(\d+))?') { [pscustomobject]@{ v = [double]$Matches[1]; k = $Matches[2]; n = $(if ($Matches[3]) { [double]$Matches[3] } else { $null }) } }
        })
    $fps = @(foreach ($l in $lines) {
            if ($l -match 'perf pane=(\S+) fps=(\d+) max_gap_ms=(\d+)') { [pscustomobject]@{ k = $Matches[1]; v = [double]$Matches[2]; gap = [double]$Matches[3] } }
        })
    $wk = @(foreach ($l in $lines) { if ($l -match 'perf wakeups_per_s=(\d+)') { [double]$Matches[1] } })

    $qrTop = @($qr | Group-Object k | Sort-Object { ($_.Group | Measure-Object v -Sum).Sum } -Descending | Select-Object -First 1)
    $fpsTop = @($fps | Group-Object k | Sort-Object Count -Descending | Select-Object -First 1)
    $batchSum = ($pty | Measure-Object batches -Sum).Sum
    $o = [ordered]@{
        method = 'GHOZTTY_PERF=1 in the app''s environment; the app''s own 1 s counter lines written over the busy span (Debug: stderr; release: the sandbox ghoztty.log) - pty reader (termio/Exec.zig), agent_feed (termio/Remote.zig, persistence on), queue_render (termio/stream_handler.zig), renderer wakeups (renderer/Thread.zig), fps (renderer/OpenGL.zig). Rates are the mean over the windows the busy pane produced; wakeups is the median over all renderer threads'' windows; bytes_per_batch is total bytes / total batches'
        windows = [ordered]@{ pty = $pty.Count; agent_feed = $feed.Count; queue_render = $qr.Count; fps = $fps.Count; wakeups = $wk.Count }
        reads_per_s = & $mean ($pty | ForEach-Object { $_.reads })
        batches_per_s = & $mean ($pty | ForEach-Object { $_.batches })
        pty_kb_per_s = & $mean ($pty | ForEach-Object { $_.kb })
        coalesce_waits_per_s = $(if (@($pty | Where-Object { $null -ne $_.waits }).Count) { & $mean ($pty | Where-Object { $null -ne $_.waits } | ForEach-Object { $_.waits }) } else { $null })
        bytes_per_batch = $(if ($batchSum -gt 0) { [math]::Round((($pty | Measure-Object kb -Sum).Sum * 1024) / $batchSum, 0) } else { $null })
        queue_render_per_s = $(if ($qrTop.Count) { & $mean ($qrTop[0].Group | ForEach-Object { $_.v }) } else { $null })
        render_notifies_per_s = $(if ($qrTop.Count -and @($qrTop[0].Group | Where-Object { $null -ne $_.n }).Count) { & $mean ($qrTop[0].Group | Where-Object { $null -ne $_.n } | ForEach-Object { $_.n }) } else { $null })
        renderer_wakeups_per_s = & $median $wk
        fps = $(if ($fpsTop.Count) { & $mean ($fpsTop[0].Group | ForEach-Object { $_.v }) } else { $null })
        fps_max_gap_ms = $(if ($fpsTop.Count) { ($fpsTop[0].Group | Measure-Object gap -Maximum).Maximum } else { $null })
    }
    if ($feed.Count) {
        $o.agent_feed = [ordered]@{
            kb_per_s = & $mean ($feed | ForEach-Object { $_.kb })
            slices_per_s = & $mean ($feed | ForEach-Object { $_.slices })
            feeds_per_s = & $mean ($feed | ForEach-Object { $_.feeds })
            parse_ms_per_s = & $mean ($feed | ForEach-Object { $_.parse })
            lock_ms_per_s = & $mean ($feed | ForEach-Object { $_.lock })
            work_ms_per_s = & $mean ($feed | ForEach-Object { $_.work })
            yield_ms_per_s = & $mean ($feed | ForEach-Object { $_.yield })
        }
    }
    if (-not $lines.Count) { $o.reason = 'no GHOZTTY_PERF line was logged over the span' }
    return $o
}
