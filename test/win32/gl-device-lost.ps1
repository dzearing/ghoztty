# Lost graphics device acceptance (tracker T1690).
#
# THE DEFECT: on 2026-09-20 Windows Update replaced the NVIDIA display driver
# under a running Ghoztty and every window vanished at once - the renderer's
# OpenGL context was a plain `wglCreateContext` one, which has no contract at
# all for a device reset, and the driver took the process down with it. The
# sessions survived in the agent; the terminal the user was looking at did not.
#
# THE CONTRACT this asserts:
#
#   1. Contexts are created ROBUST (`WGL_ARB_create_context_robustness`, lose
#      context on reset) on a driver that offers it, which is what turns a
#      device reset from undefined behaviour into a status the renderer can read.
#   2. When a pane's device is lost, the app does not exit: the pane throws its
#      context away, builds a new one on the same window, rebuilds its GPU
#      resources, and DRAWS AGAIN - asserted on the pane's real pixels, read
#      back through the renderer (`capture-pane`, lib\PaneCapture.ps1), not on a
#      log line alone. A rebuild that produced a context but lost the glyph
#      atlas or the shaders would show up here as a flat or wrong capture.
#   3. A device that stays unusable for a while (a driver being REPLACED leaves
#      the machine on the basic display adapter) is retried on a backoff until
#      it comes back, and the app stays up throughout.
#   4. The negative control: with nothing simulated, a healthy device is NEVER
#      reported lost. The reset-status check runs every frame; a false positive
#      would rebuild every pane in a loop.
#
# A real driver reset is not something to do to a box a user is sitting at, so
# the loss is SIMULATED through two DEBUG-ONLY seams in `src/renderer/OpenGL.zig`
# (never compiled into a release build):
#   GHOZTTY_GL_SIMULATE_RESET_AFTER=<n>       report the context lost after n frames
#   GHOZTTY_GL_SIMULATE_REBUILD_FAILURES=<k>  the first k rebuild attempts fail
#   GHOZTTY_GL_SIMULATE_RESET_SETTLE_MS=<ms>  the dead context reports the reset
#                                             for that long (T2891, arm F)
#   GHOZTTY_GL_SIMULATE_REBUILD_OOM=<k>       the first k rebuilds come up out of
#                                             memory (T2891, arm F)
#   GHOZTTY_GL_SIMULATE_LATE_FAULT=<k>        the first k rebuilds see a driver
#                                             fault on their first frame (T4040,
#                                             arm G)
#   GHOZTTY_GL_SIMULATE_RESET_STALL_MS=<ms>   one pane's glFinish hangs this long
#                                             before the loss (T4680, arm I)
# Only the DETECTION is simulated. The rebuild is the shipping one: the live
# context is really deleted and a new one really created, so what the capture
# proves is that a pane draws from a brand-new context.
#
# Runs on a BACKGROUND Win32 desktop (lib\TestDesktop.ps1), hermetically:
# private IPC endpoint, per-arm $env:LOCALAPPDATA, and it only ever kills
# ghoztty processes launched from the repo zig-out.
#
#   powershell -NoProfile -File test\win32\gl-device-lost.ps1

param(
    [string]$Exe = 'D:\git\ghoztty\zig-out\bin\ghoztty.exe',
    [switch]$Interactive
)

$ErrorActionPreference = 'Continue'
Set-StrictMode -Off

. (Join-Path $PSScriptRoot 'lib\CleanSlate.ps1')
. (Join-Path $PSScriptRoot 'lib\Isolation.ps1')
. (Join-Path $PSScriptRoot 'lib\TestDesktop.ps1')
. (Join-Path $PSScriptRoot 'lib\PaneCapture.ps1')
. (Join-Path $PSScriptRoot 'lib\HarnessLeak.ps1')
. (Join-Path $PSScriptRoot 'lib\TestScore.ps1')

$script:passes = 0
$script:failures = 0
function Assert($name, $cond) {
    if ($cond) { "  PASS $name"; $script:passes++ }
    else { "  FAIL $name"; $script:failures++ }
}

if (-not (Test-Path $Exe)) { "SETUP FAIL: $Exe not found - build it first"; exit 2 }

$root = Join-Path $env:TEMP "ghoztty-gl-device-lost-$PID"
$savedLocalAppData = $env:LOCALAPPDATA
$savedResetAfter = $env:GHOZTTY_GL_SIMULATE_RESET_AFTER
$savedRebuildFailures = $env:GHOZTTY_GL_SIMULATE_REBUILD_FAILURES
# The window presenter arms' knobs (T2616): unset for A-C, set by D-E.
# GHOZTTY_COMP_PRESENT rides with them (T2795): the composition present is
# the default now and wins over GHOZTTY_WINDOW_PRESENTER, so D-E turn it off
# or the presenter they test is never made.
$presenterKnobs = 'GHOZTTY_WINDOW_PRESENTER', 'GHOZTTY_PRESENTER_PROBE', 'GHOZTTY_GL_SIMULATE_PRESENTER_RESET_AFTER', 'GHOZTTY_COMP_PRESENT'
$savedPresenterKnobs = @{}
# Arm F's, G's and I's knobs (T2891, T4040, T4680): unset everywhere else.
$t2891Knobs = 'GHOZTTY_GL_SIMULATE_RESET_SETTLE_MS', 'GHOZTTY_GL_SIMULATE_REBUILD_OOM', 'GHOZTTY_GL_SIMULATE_LATE_FAULT', 'GHOZTTY_GL_SIMULATE_RESET_STALL_MS'
$savedT2891Knobs = @{}
foreach ($k in $t2891Knobs) {
    $savedT2891Knobs[$k] = [Environment]::GetEnvironmentVariable($k, 'Process')
    [Environment]::SetEnvironmentVariable($k, $null, 'Process')
}
foreach ($k in $presenterKnobs) {
    $savedPresenterKnobs[$k] = [Environment]::GetEnvironmentVariable($k, 'Process')
    [Environment]::SetEnvironmentVariable($k, $null, 'Process')
}

[void](Stop-RepoGhoztty -Exe $Exe -SettleMs 600)
New-Item -ItemType Directory -Force $root | Out-Null

[void](Set-GhozttyTestIsolation -Tag 'gllost')
Assert-GhozttyIsolatedBuild -Exe $Exe | Out-Null

Register-RepoBuildTeardown -Exe $Exe | Out-Null
$td = New-TestDesktop -Interactive:$Interactive

function Get-Win($target) {
    $json = (& $Exe +list --json 2>$null | Out-String).Trim()
    if (-not $json) { return $null }
    try { $data = ($json | ConvertFrom-Json).data } catch { return $null }
    foreach ($w in $data.windows) { if ($w.target -eq $target) { return $w } }
    return $null
}

function Wait-Win($target) {
    for ($t = 0; $t -lt 50; $t++) {
        $w = Get-Win $target
        if ($w) { return $w }
        Start-Sleep -Milliseconds 200
    }
    return $null
}

function Read-Text($path) {
    if (Test-Path $path) { return [string](Get-Content $path -Raw -ErrorAction SilentlyContinue) }
    return ''
}

# Wait until $pattern appears in the captured stderr, or the timeout passes.
function Wait-Log($path, $pattern, $timeoutMs) {
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    while ($sw.ElapsedMilliseconds -lt $timeoutMs) {
        if ((Read-Text $path) -match $pattern) { return $true }
        Start-Sleep -Milliseconds 200
    }
    return $false
}

# Wait for a line a pane only writes once it has drawn a few frames. An idle
# window on a busy machine may not draw its next frame for a long time (T4680:
# arms A, D, H and I each went red that way), so type into every pane listed
# until the line is there.
# Only for the staged LOSS. Recovery is waited for without typing, so a pane that
# comes back only once someone types still fails.
function Wait-LogDrawing($path, $pattern, $timeoutMs) {
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    while ($sw.ElapsedMilliseconds -lt $timeoutMs) {
        if (Wait-Log $path $pattern 1000) { return $true }
        $ids = [regex]::Matches((& $Exe +list --json 2>$null | Out-String), '"id"\s*:\s*"([0-9A-Fa-f-]{36})"')
        foreach ($id in @($ids | ForEach-Object { $_.Groups[1].Value } | Select-Object -Unique)) {
            & $Exe +send-keys "--target=$id" 'echo draw-t4680' Enter 2>$null | Out-Null
        }
    }
    return ((Read-Text $path) -match $pattern)
}

function Wait-LogCount($path, $pattern, $count, $timeoutMs) {
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    while ($sw.ElapsedMilliseconds -lt $timeoutMs) {
        if ([regex]::Matches((Read-Text $path), $pattern).Count -ge $count) { return $true }
        Start-Sleep -Milliseconds 200
    }
    return $false
}

# The pane's rendered glass, retried: right after a rebuild there is no
# presented frame yet, and the capture answers "no frame" until there is.
function Wait-Capture($target) {
    for ($t = 0; $t -lt 40; $t++) {
        $shot = Get-TestPaneCapture -Target $target
        if ($shot) { return $shot }
        Start-Sleep -Milliseconds 250
    }
    return $null
}

# Everything logged after the first line matching $anchor.
function Get-LogAfter($text, $anchor) {
    $m = [regex]::Match($text, $anchor)
    if (-not $m.Success) { return '' }
    return $text.Substring($m.Index)
}

# Launch one app for an arm, open a tinted window in it and return both.
function Start-Arm($name, $tint) {
    [void](Stop-RepoGhoztty -Exe $Exe -SettleMs 600)
    $dir = Join-Path $root $name
    New-Item -ItemType Directory -Force $dir | Out-Null
    $env:LOCALAPPDATA = $dir
    $err = Join-Path $dir 'stderr.txt'
    $app = Start-OnTestDesktop -Exe $Exe -Arguments @(
        '--config-default-files=false', '--session-persistence=false',
        # Solid panes (T1833): A8/B6 read the pane's own tint, which a glass
        # pane (the default) mixes 40/60 with the window's gradient.
        '--macos-pane-glass=false',
        "--title=t1690-$name") -StdErr $err
    $top = Wait-TestWindow -ProcessId $app.Pid -Class 'GhozttyWindow' -TimeoutMs 30000
    $beforeTarget = [regex]::Matches((Read-Text $err), 'graphics device rebuilt after').Count
    $reply = (& $Exe +new-window "--target=lost$name" "--color=$tint" 2>&1 |
        ForEach-Object { $_.ToString() } | Out-String)
    # Only a known recovery refusal is retryable; an unrelated failure must
    # remain visible as a failed arm, not be papered over by waiting.
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $rebuilt = 0
    while ($reply -match 'graphics device recovering; retry the window after the reset settles' -and
        $sw.ElapsedMilliseconds -lt 45000) {
        $remaining = [Math]::Max(1, 45000 - [int]$sw.ElapsedMilliseconds)
        if (-not (Wait-LogCount $err 'graphics device rebuilt after|window presenter rebuilt its context after' ($rebuilt + 1) $remaining)) { break }
        $rebuilt = [regex]::Matches((Read-Text $err), 'graphics device rebuilt after|window presenter rebuilt its context after').Count
        $beforeTarget = [regex]::Matches((Read-Text $err), 'graphics device rebuilt after').Count
        $reply = (& $Exe +new-window "--target=lost$name" "--color=$tint" 2>&1 |
            ForEach-Object { $_.ToString() } | Out-String)
    }
    $win = if ($reply -notmatch 'graphics device recovering; retry the window after the reset settles' -and
        $reply -notmatch 'failed') { Wait-Win "lost$name" } else { $null }
    return [pscustomobject]@{ App = $app; Err = $err; Top = $top; Win = $win; Target = "lost$name"; Reply = $reply.Trim(); RebuildsBeforeTarget = $beforeTarget }
}

# Whether hex color $hex (rrggbb) is within 8 per channel of (R, G, B).
function Test-HexNear($hex, $R, $G, $B) {
    $v = [Convert]::ToInt32($hex, 16)
    return ([math]::Abs((($v -shr 16) -band 0xff) - $R) -le 8) -and
        ([math]::Abs((($v -shr 8) -band 0xff) - $G) -le 8) -and
        ([math]::Abs(($v -band 0xff) - $B) -le 8)
}

# The window presenter arms (D, E): the loss is detected where the arm stages
# it, the presenter rebuilds once per window and moves to generation 2, the
# pane rebuilds INTO it, and the presenter composes the rebuilt pane's frame.
function Test-PresenterRebuild($Arm, $Label, $LostLine, $PaneLostLine, $R, $G, $B) {
    $err = $Arm.Err
    Assert "${Label}1 the pane hands its frames to the window presenter" `
        (Wait-Log $err 'terminal pane hands its frames to the window presenter robust=true' 10000)
    Assert "${Label}2 the presenter heard of the loss" (Wait-LogDrawing $err $LostLine 20000)
    Assert "${Label}3 it rebuilt its own context first, into generation 2" `
        (Wait-Log $err 'window presenter rebuilt its context after 1 attempt\(s\) generation=2 robust=true' 20000)
    Assert "${Label}4 the pane's context went with it" (Wait-LogDrawing $err $PaneLostLine 20000)
    Assert "${Label}5 and the pane rejoined the presenter's new group" `
        (Wait-Log $err 'pane renderer rejoined the window presenter generation=2' 20000)

    & $Exe +send-keys "--target=$($Arm.Target)" 'echo rebuilt-t2616' Enter 2>$null | Out-Null
    Assert "${Label}6 the presenter composed a frame of the rebuilt pane" `
        (Wait-Log $err 'window presenter composed a pane frame panes=\d+ blitted=\d+ generation=2' 20000)
    Start-Sleep -Milliseconds 800

    Assert "${Label}7 the app is still running" ($Arm.App.Process -and -not $Arm.App.Process.HasExited)
    $shot = Wait-Capture $Arm.Target
    Assert "${Label}8 the rebuilt pane hands back a frame ($(Get-LastPaneCaptureError))" ($null -ne $shot)
    if ($shot) {
        $colors = Get-TestPaneColorCount -Shot $shot
        Assert "${Label}9 it draws text, not a flat fill ($colors distinct colors, >= 8)" ($colors -ge 8)
        Close-TestPaneCapture $shot
    }

    $text = Read-Text $err
    $after = Get-LogAfter $text 'window presenter rebuilt its context after'
    # The probe reads the presenter's BACK BUFFER at each pane's center: a
    # center carrying this pane's tint after the rebuild is a frame the new
    # pane context drew, blitted by the new presenter context.
    $centers = @([regex]::Matches($after, 'window presenter probe panes=\d+ centers=([0-9a-f,]+)') |
        ForEach-Object { $_.Groups[1].Value -split ',' } | Where-Object { $_ })
    $tinted = @($centers | Where-Object { Test-HexNear $_ $R $G $B })
    Assert "${Label}10 after the rebuild the presenter's back buffer shows the pane's tint ($($centers.Count) centers probed)" `
        ($tinted.Count -gt 0)
    # Against the presenters that were LOST, not every one made: an idle window
    # on a busy machine may never draw the frame its simulated loss waits for
    # (T4680: 1 run in 6, with or without that change).
    # Each loss is given its rebuild time; an extra rebuild still fails.
    $lostN = ([regex]::Matches((Read-Text $err), 'window presenter: graphics device lost')).Count
    [void](Wait-LogCount $err 'window presenter rebuilt its context after' $lostN 30000)
    $text = Read-Text $err
    $lostN = ([regex]::Matches($text, 'window presenter: graphics device lost')).Count
    $rebuilt = ([regex]::Matches($text, 'window presenter rebuilt its context after')).Count
    Assert "${Label}11 one rebuild per lost presenter, not one per report ($rebuilt rebuilt, $lostN lost)" `
        ($lostN -gt 0 -and $rebuilt -eq $lostN)
    Assert "${Label}12 no pane fell back to presenting itself" ($text -notmatch 'this pane presents itself')
    Assert "${Label}13 no OpenGL errors or failed draws after the rebuild" `
        ($after.Length -gt 0 -and $after -notmatch 'error\(opengl\)' -and $after -notmatch 'error drawing err=')
}

try {
    # ========================================================================
    "== A: a lost device is rebuilt in place and the pane draws again"
    # ========================================================================
    $env:GHOZTTY_GL_SIMULATE_RESET_AFTER = '3'
    Remove-Item env:GHOZTTY_GL_SIMULATE_REBUILD_FAILURES -ErrorAction SilentlyContinue
    $a = Start-Arm 'a' '#204080'
    Assert "A0 the arm's window came up" ($a.Top -ne [IntPtr]::Zero -and $null -ne $a.Win)

    Assert "A1 contexts are created robust on this driver" `
        (Wait-Log $a.Err 'GL context created robust=true' 10000)
    Assert "A2 the simulated loss was detected" `
        (Wait-LogDrawing $a.Err 'graphics device lost \(simulated' 20000)
    Assert "A3 and the device was rebuilt on the first attempt" `
        (Wait-Log $a.Err 'graphics device rebuilt after 1 attempt\(s\)' 20000)

    # Output after the rebuild, so the capture below is of a frame drawn
    # entirely in the new context rather than one left over from the old.
    & $Exe +send-keys "--target=$($a.Target)" 'echo rebuilt-t1690' Enter 2>$null | Out-Null
    Start-Sleep -Milliseconds 800

    $alive = $a.App.Process -and -not $a.App.Process.HasExited
    Assert "A4 the app is still running" $alive
    Assert "A5 and the window is still there" ($null -ne (Get-Win $a.Target))

    $shotA = Wait-Capture $a.Target
    Assert "A6 the rebuilt pane hands back a frame ($(Get-LastPaneCaptureError))" ($null -ne $shotA)
    if ($shotA) {
        $colors = Get-TestPaneColorCount -Shot $shotA
        # Glyphs antialiased over the tint: a rebuild that lost the atlas or
        # the text pipeline would capture as a flat fill.
        Assert "A7 it draws text, not a flat fill ($colors distinct colors, >= 8)" ($colors -ge 8)
        $dom = Get-TestPaneDominantColor -Shot $shotA
        Assert "A8 and it is this pane's glass, tint #204080 (dominant $dom)" `
            (Test-PaneColorNear -Color $dom -R 0x20 -G 0x40 -B 0x80)
        Close-TestPaneCapture $shotA
    }

    $textA = Read-Text $a.Err
    $afterA = Get-LogAfter $textA 'graphics device rebuilt'
    Assert "A9 the new context raised no OpenGL errors" `
        ($afterA.Length -gt 0 -and $afterA -notmatch 'error\(opengl\)')
    Assert "A10 and nothing reports a failed draw after the rebuild" `
        ($afterA -notmatch 'error drawing err=')

    # ========================================================================
    "== B: a device that stays unusable is retried until it comes back"
    # ========================================================================
    $env:GHOZTTY_GL_SIMULATE_RESET_AFTER = '3'
    $env:GHOZTTY_GL_SIMULATE_REBUILD_FAILURES = '3'
    $b = Start-Arm 'b' '#802040'
    Assert "B0 the arm's window came up" ($b.Top -ne [IntPtr]::Zero -and $null -ne $b.Win)

    Assert "B1 the loss was detected" `
        (Wait-LogDrawing $b.Err 'graphics device lost \(simulated' 20000)
    $textB = ''
    $rebuiltB = Wait-Log $b.Err 'graphics device rebuilt after 4 attempt\(s\)' 30000
    $textB = Read-Text $b.Err
    $failedB = ([regex]::Matches($textB, 'graphics device rebuild attempt \d+ failed')).Count
    Assert "B2 the failed attempts were retried, not abandoned ($failedB failure lines)" ($failedB -ge 3)
    if (-not $rebuiltB) { Write-Host "  B recovery trace: $([regex]::Matches($textB, 'graphics device (?:lost|rebuild attempt|rebuilt after)[^\r\n]+').Value -join ' | ')" }
    Assert "B3 and the fourth attempt rebuilt it (observed: $([regex]::Matches($textB, 'graphics device rebuilt after [^\r\n]+').Value -join '; '))" $rebuiltB
    Assert "B4 the app stayed up throughout" ($b.App.Process -and -not $b.App.Process.HasExited)

    $shotB = Wait-Capture $b.Target
    Assert "B5 the pane draws again ($(Get-LastPaneCaptureError))" ($null -ne $shotB)
    if ($shotB) {
        $domB = Get-TestPaneDominantColor -Shot $shotB
        Assert "B6 with its own tint #802040 (dominant $domB)" `
            (Test-PaneColorNear -Color $domB -R 0x80 -G 0x20 -B 0x40)
        Close-TestPaneCapture $shotB
    }

    # ========================================================================
    "== C: negative control - a healthy device is never reported lost"
    # ========================================================================
    Remove-Item env:GHOZTTY_GL_SIMULATE_RESET_AFTER -ErrorAction SilentlyContinue
    Remove-Item env:GHOZTTY_GL_SIMULATE_REBUILD_FAILURES -ErrorAction SilentlyContinue
    $c = Start-Arm 'c' '#206040'
    Assert "C0 the arm's window came up" ($c.Top -ne [IntPtr]::Zero -and $null -ne $c.Win)
    & $Exe +send-keys "--target=$($c.Target)" 'echo healthy-t1690' Enter 2>$null | Out-Null
    $shotC = Wait-Capture $c.Target
    Assert "C1 the pane draws ($(Get-LastPaneCaptureError))" ($null -ne $shotC)
    if ($shotC) { Close-TestPaneCapture $shotC }
    Start-Sleep -Seconds 2
    $textC = Read-Text $c.Err
    Assert "C2 contexts are robust here too" ($textC -match 'GL context created robust=true')
    Assert "C3 and with every frame checked, nothing was ever reported lost" `
        ($textC -notmatch 'graphics device lost')
    Assert "C4 and nothing waited on a reset that never happened" `
        ($textC -notmatch 'still resetting' -and $textC -notmatch 'not usable yet')
    Assert "C5 and no driver fault discarded a healthy context (T4040)" `
        ($textC -notmatch 'the driver reported a fault')
    Assert "C6 and no GPU trace was written (T4680)" ($textC -notmatch 'gpu trace:')

    # ========================================================================
    "== F: a reset still in progress is waited out; an out-of-memory rebuild is discarded (T2891)"
    # ========================================================================
    # The 2026-11-10 crash: the driver blamed our context (guilty), the pane
    # rebuilt 14ms later while the driver was still recovering, the rebuild's
    # buffers came back GL_OUT_OF_MEMORY, and the next draw died inside the
    # driver. Here the dead context keeps reporting the reset for 1.5s, and the
    # first rebuild after it comes up out of memory.
    $env:GHOZTTY_GL_SIMULATE_RESET_AFTER = '3'
    $env:GHOZTTY_GL_SIMULATE_RESET_SETTLE_MS = '1500'
    $env:GHOZTTY_GL_SIMULATE_REBUILD_OOM = '1'
    Remove-Item env:GHOZTTY_GL_SIMULATE_REBUILD_FAILURES -ErrorAction SilentlyContinue
    $f = Start-Arm 'f' '#406020'
    Assert "F0 the arm's window came up" ($f.Top -ne [IntPtr]::Zero -and $null -ne $f.Win)
    Assert "F1 the loss was detected" (Wait-LogDrawing $f.Err 'graphics device lost \(simulated' 20000)
    Assert "F2 the rebuild waited while the driver still reported the reset" `
        (Wait-Log $f.Err 'graphics device is still resetting \(guilty\); waiting for the driver' 20000)
    $rebuiltF = Wait-Log $f.Err 'graphics device rebuilt after 2 attempt\(s\) robust=true rebuilds=2' 30000
    $textF = Read-Text $f.Err
    $settled = [regex]::Match($textF, 'graphics device reset completed after (\d+)ms; rebuilding')
    $settledMs = if ($settled.Success) { [int]$settled.Groups[1].Value } else { -1 }
    Assert "F3 and rebuilt only once the reset reported itself complete ($settledMs ms, >= 1400)" ($settledMs -ge 1400)
    $iWait = $textF.IndexOf('still resetting')
    $iSettle = if ($settled.Success) { $settled.Index } else { -1 }
    $iFirstRebuild = $textF.IndexOf('graphics device rebuilt after')
    Assert "F4 no context was made before the reset completed" `
        ($iWait -ge 0 -and $iSettle -gt $iWait -and $iFirstRebuild -gt $iSettle)
    Assert "F5 the out-of-memory rebuild was discarded, not drawn into" `
        ($textF -match 'the rebuilt graphics device is not usable yet \(GL_OUT_OF_MEMORY \(simulated\)\); discarding it and retrying')
    if (-not $rebuiltF) { Write-Host "  F recovery trace: $([regex]::Matches($textF, 'graphics device (?:lost|rebuild attempt|rebuilt after|reset completed)[^\r\n]+').Value -join ' | ')" }
    Assert "F6 and the retry rebuilt it (observed: $([regex]::Matches($textF, 'graphics device rebuilt after [^\r\n]+').Value -join '; '))" $rebuiltF
    Assert "F7 the app stayed up throughout" ($f.App.Process -and -not $f.App.Process.HasExited)
    # The target is the second pane to lose its device: have it draw that loss.
    [void](Wait-LogDrawing $f.Err 'graphics device lost \(simulated[\s\S]*graphics device lost \(simulated' 20000)
    $fTargetRebuilt = Wait-LogCount $f.Err 'graphics device rebuilt after' ([Math]::Max(2, $f.RebuildsBeforeTarget + 1)) 30000
    & $Exe +send-keys "--target=$($f.Target)" 'echo rebuilt-t2891' Enter 2>$null | Out-Null
    $shotF = if ($fTargetRebuilt) { Wait-Capture $f.Target } else { $null }
    Assert "F8 the target pane rebuilt and draws again ($(Get-LastPaneCaptureError))" `
        ($fTargetRebuilt -and $null -ne $shotF)
    if ($shotF) {
        # The first capture can be the pane's untinted startup frame while
        # the brand-new context is still publishing its first full draw.
        $domF = Get-TestPaneDominantColor -Shot $shotF
        Close-TestPaneCapture $shotF
        for ($t = 0; $t -lt 8 -and -not (Test-PaneColorNear -Color $domF -R 0x40 -G 0x60 -B 0x20); $t++) {
            Start-Sleep -Milliseconds 250
            $shotF = Get-TestPaneCapture -Target $f.Target
            if ($shotF) {
                $domF = Get-TestPaneDominantColor -Shot $shotF
                Close-TestPaneCapture $shotF
            }
        }
        Assert "F9 with its own tint #406020 (dominant $domF)" `
            (Test-PaneColorNear -Color $domF -R 0x40 -G 0x60 -B 0x20)
    }
    # The arm has two panes (the launch window and the target), and each
    # loses its own device: one wait line per lost pane, not one per 100ms poll.
    $waitsF = ([regex]::Matches($textF, 'still resetting')).Count
    $lostF = ([regex]::Matches($textF, 'graphics device lost \(simulated')).Count
    Assert "F10 the wait was logged once per lost pane, not once per poll ($waitsF waits, $lostF losses)" `
        ($lostF -gt 0 -and $waitsF -eq $lostF)
    Remove-Item env:GHOZTTY_GL_SIMULATE_RESET_SETTLE_MS -ErrorAction SilentlyContinue
    Remove-Item env:GHOZTTY_GL_SIMULATE_REBUILD_OOM -ErrorAction SilentlyContinue

    # ========================================================================
    "== H: a new window cannot probe WGL while another pane's reset settles (T4676)"
    # The driver reports guilty in a different window. A fresh window must
    # refuse promptly rather than probing WGL or blocking the UI for four seconds.
    $env:GHOZTTY_GL_SIMULATE_RESET_AFTER = '3'
    $env:GHOZTTY_GL_SIMULATE_RESET_SETTLE_MS = '1500'
    [void](Stop-RepoGhoztty -Exe $Exe -SettleMs 600)
    $hDir = Join-Path $root 'h'
    New-Item -ItemType Directory -Force $hDir | Out-Null
    $env:LOCALAPPDATA = $hDir
    $hErr = Join-Path $hDir 'stderr.txt'
    $hApp = Start-OnTestDesktop -Exe $Exe -Arguments @(
        '--config-default-files=false', '--session-persistence=false',
        '--macos-pane-glass=false', '--title=t4676-h') -StdErr $hErr
    $hTop = Wait-TestWindow -ProcessId $hApp.Pid -Class 'GhozttyWindow' -TimeoutMs 30000
    Assert 'H0 the loss was published before opening the next window' `
        (Wait-LogDrawing $hErr 'graphics device lost \(simulated' 20000)
    $hClock = [System.Diagnostics.Stopwatch]::StartNew()
    $refusal = (& $Exe +new-window '--target=lostHnew' 2>&1 | ForEach-Object { $_.ToString() } | Out-String)
    $hClock.Stop()
    Assert 'H1 the new window is refused promptly with a retryable recovery message' `
        ($hClock.ElapsedMilliseconds -lt 2500 -and $refusal -match 'graphics device recovering; retry the window after the reset settles')
    Assert 'H2 the refused target has no orphaned window or name' ($null -eq (Get-Win 'lostHnew'))
    $responsive = [System.Diagnostics.Stopwatch]::StartNew()
    $listed = (& $Exe +list --json 2>$null | Out-String)
    $responsive.Stop()
    try { $treeH = $listed | ConvertFrom-Json } catch { $treeH = $null }
    $validWindows = @(if ($null -ne $treeH) { $treeH.data.windows | Where-Object { $null -ne $_.tabs -and @($_.tabs).Count -gt 0 } })
    Assert 'H3 an existing window remains in the responsive parsed listing' `
        ($hTop -ne [IntPtr]::Zero -and $validWindows.Count -eq 1 -and
            $responsive.ElapsedMilliseconds -lt 2500 -and -not $hApp.Process.HasExited)
    $hRebuilt = Wait-LogCount $hErr 'graphics device rebuilt after' 1 30000
    $retry = if ($hRebuilt) {
        (& $Exe +new-window '--target=lostHnew' 2>&1 | ForEach-Object { $_.ToString() } | Out-String)
    } else { 'no observed rebuild before retry deadline' }
    $reopened = if ($hRebuilt) { Wait-Win 'lostHnew' } else { $null }
    Assert "H4 the same name succeeds after observed recovery (reply: $($retry.Trim()))" `
        ($hRebuilt -and $retry -notmatch 'graphics device recovering|failed' -and $null -ne $reopened)
    Remove-Item env:GHOZTTY_GL_SIMULATE_RESET_SETTLE_MS -ErrorAction SilentlyContinue

    # ========================================================================
    "== G: a reset that reads complete at once still waits; a late driver fault discards the context (T4040)"
    # ========================================================================
    # The 2026-12-02 crash: `guilty`, the dead context read NO_ERROR 90ms
    # later, the rebuild came up clean, and a GL_OUT_OF_MEMORY arrived through
    # the debug callback on the first frame; the frames drawn after it ended
    # inside the driver. Here: a guilty loss that settles at once (0ms), and
    # one rebuild that sees a driver fault on its first frame.
    $floorMs = 4000
    $env:GHOZTTY_GL_SIMULATE_RESET_AFTER = '3'
    $env:GHOZTTY_GL_SIMULATE_RESET_SETTLE_MS = '0'
    $env:GHOZTTY_GL_SIMULATE_LATE_FAULT = '1'
    Remove-Item env:GHOZTTY_GL_SIMULATE_REBUILD_FAILURES -ErrorAction SilentlyContinue
    Remove-Item env:GHOZTTY_GL_SIMULATE_REBUILD_OOM -ErrorAction SilentlyContinue
    $g = Start-Arm 'g' '#604020'
    Assert "G0 the arm's window came up" ($g.Top -ne [IntPtr]::Zero -and $null -ne $g.Win)
    Assert "G1 the loss was detected" (Wait-LogDrawing $g.Err 'graphics device lost \(simulated' 20000)
    Assert "G2 the rebuild waited although the dead context read complete at once" `
        (Wait-Log $g.Err 'graphics device is still resetting \(guilty\); waiting for the driver' 20000)
    Assert "G3 the late driver fault discarded the rebuilt context" `
        (Wait-Log $g.Err 'graphics device lost \(the driver reported a fault \(\[1285\]\) after the rebuild\)' 30000)
    $rebuiltG = Wait-Log $g.Err 'rebuilds=2' 40000
    $textG = Read-Text $g.Err
    $settledG = @([regex]::Matches($textG, 'graphics device reset completed after (\d+)ms; rebuilding') |
        ForEach-Object { [int]$_.Groups[1].Value })
    $minG = if ($settledG.Count) { ($settledG | Measure-Object -Minimum).Minimum } else { -1 }
    Assert "G4 every rebuild waited out the floor ($($settledG.Count) settles, shortest $minG ms, >= $($floorMs - 100))" `
        ($settledG.Count -ge 2 -and $minG -ge ($floorMs - 100))
    $iFault = $textG.IndexOf('the driver reported a fault ([1285]) after the rebuild')
    $iFirst = $textG.IndexOf('graphics device rebuilt after')
    $iWaitAgain = if ($iFault -ge 0) { $textG.IndexOf('still resetting (unknown)', $iFault) } else { -1 }
    Assert "G5 the fault came after a rebuild, and the next rebuild waited the floor again" `
        ($iFirst -ge 0 -and $iFault -gt $iFirst -and $iWaitAgain -gt $iFault)
    Assert "G6 and the context was rebuilt again" $rebuiltG
    Assert "G7 the app stayed up throughout" ($g.App.Process -and -not $g.App.Process.HasExited)
    # The target is the second pane to lose its device: have it draw that loss.
    [void](Wait-LogDrawing $g.Err 'graphics device lost \(simulated[\s\S]*graphics device lost \(simulated' 20000)
    $gTargetRebuilt = Wait-LogCount $g.Err 'graphics device rebuilt after' ([Math]::Max(3, $g.RebuildsBeforeTarget + 1)) 40000
    & $Exe +send-keys "--target=$($g.Target)" 'echo rebuilt-t4040' Enter 2>$null | Out-Null
    $shotG = if ($gTargetRebuilt) { Wait-Capture $g.Target } else { $null }
    Assert "G8 the target pane rebuilt and draws again ($(Get-LastPaneCaptureError))" `
        ($gTargetRebuilt -and $null -ne $shotG)
    if ($shotG) {
        $domG = Get-TestPaneDominantColor -Shot $shotG
        Assert "G9 with its own tint #604020 (dominant $domG)" `
            (Test-PaneColorNear -Color $domG -R 0x60 -G 0x40 -B 0x20)
        Close-TestPaneCapture $shotG
    }
    Remove-Item env:GHOZTTY_GL_SIMULATE_RESET_SETTLE_MS -ErrorAction SilentlyContinue
    Remove-Item env:GHOZTTY_GL_SIMULATE_LATE_FAULT -ErrorAction SilentlyContinue

    # ========================================================================
    "== I: a lost device says which pane and which graphics call hung (T4680)"
    # ========================================================================
    # The 2026-12-30 resets: two logs ending in "graphics device lost (guilty)"
    # with no time and no pane on any line before it. Here one pane's glFinish
    # hangs for 1.2s and the device is then lost; the report has to name that
    # pane and that call, not just whoever noticed.
    # The hang is what loses the device; the frame count never gets there. One
    # window only: making a second one's GL context is a slow call of its own,
    # and would overlap the hang.
    $env:GHOZTTY_GL_SIMULATE_RESET_AFTER = '1000000'
    $env:GHOZTTY_GL_SIMULATE_RESET_STALL_MS = '1200'
    Remove-Item env:GHOZTTY_GL_SIMULATE_REBUILD_FAILURES -ErrorAction SilentlyContinue
    [void](Stop-RepoGhoztty -Exe $Exe -SettleMs 600)
    $iDir = Join-Path $root 'i'
    New-Item -ItemType Directory -Force $iDir | Out-Null
    $env:LOCALAPPDATA = $iDir
    $iErr = Join-Path $iDir 'stderr.txt'
    $i = [pscustomobject]@{ Err = $iErr; App = (Start-OnTestDesktop -Exe $Exe -Arguments @(
                '--config-default-files=false', '--session-persistence=false',
                '--macos-pane-glass=false', '--title=t4680-i') -StdErr $iErr) }
    $iTop = Wait-TestWindow -ProcessId $i.App.Pid -Class 'GhozttyWindow' -TimeoutMs 30000
    Assert "I0 the arm's window came up" ($iTop -ne [IntPtr]::Zero)
    Assert "I1 the loss wrote a trace" (Wait-LogDrawing $i.Err 'gpu trace: -?\d+us pane=\d+ finish begin' 20000)
    $textI = Read-Text $i.Err
    $lostI = [regex]::Match($textI, 'graphics device lost \(simulated[^\r\n]* pane=(\d+)')
    $headI = [regex]::Match($textI, 'gpu trace: device lost \(simulated[^)]*\)\) noticed by pane=(\d+) at (\d{4}-\d\d-\d\dT[\d:.]+Z) marks=(\d+) stalled=(\d+)')
    $firstI = [regex]::Match($textI, 'gpu trace: first stall pane=(\d+) op=(\w+) began=(\S+) ms=(\d+)')
    $hung = $lostI.Groups[1].Value
    Assert "I2 it is headed by the loss, the pane that noticed and a UTC time ($($headI.Value))" `
        ($headI.Success -and $headI.Groups[1].Value -eq $hung)
    Assert "I3 the time is now, to the minute, so it lines up with the System event log" `
        ($headI.Success -and [math]::Abs(([datetimeoffset]::Parse($headI.Groups[2].Value, [cultureinfo]::InvariantCulture) - [datetimeoffset]::UtcNow).TotalSeconds) -lt 60)
    Assert "I4 the first stall is the hung pane's glFinish ($($firstI.Value))" `
        ($firstI.Success -and $firstI.Groups[1].Value -eq $hung -and $firstI.Groups[2].Value -eq 'finish')
    Assert "I5 timed at no less than the hang (1200 ms)" ($firstI.Success -and [int]$firstI.Groups[4].Value -ge 1200)
    Assert "I6 the pane number is a real pane window's, as the rest of the log names it" `
        ($hung -and $textI -match "pane grid last row hwnd=$hung\b")
    $marksI = @([regex]::Matches($textI, 'gpu trace: (-?\d+)us pane=(\d+) (\w+) (begin|end)') | ForEach-Object { $_.Value })
    Assert "I7 the lead-up ends at the call that hung ($($marksI.Count) marks; last: $($marksI | Select-Object -Last 1))" `
        ($marksI.Count -gt 1 -and $marksI[-1] -eq "gpu trace: 0us pane=$hung finish begin")
    Assert "I8 and shows what that pane did before it" `
        (@($marksI | Where-Object { $_ -match "pane=$hung (chain|present) end" }).Count -gt 0)
    $rebuiltI = Wait-Log $i.Err 'graphics device rebuilt after 1 attempt\(s\)' 20000
    Assert "I9 the pane was rebuilt and the app stayed up" `
        ($rebuiltI -and $i.App.Process -and -not $i.App.Process.HasExited)
    Remove-Item env:GHOZTTY_GL_SIMULATE_RESET_STALL_MS -ErrorAction SilentlyContinue

    # ========================================================================
    # The window presenter path (T2616). A reset is lost for the whole share
    # group, so the presenter rebuilds its context first and bumps its
    # generation, and every pane rebuilds into the new group. Two arms: the
    # loss seen FIRST by a pane (which reports it), and seen first by the
    # presenter (whose pane only learns of it from the generation bump).
    # The probe reads each pane's center back out of the presenter's back
    # buffer, so "the presenter composes the REBUILT pane" is a pixel, not a
    # log line.
    # ========================================================================
    $env:GHOZTTY_WINDOW_PRESENTER = '1'
    $env:GHOZTTY_PRESENTER_PROBE = '1'
    $env:GHOZTTY_COMP_PRESENT = '0'

    "== D: presenter on, the loss seen first by a pane"
    $env:GHOZTTY_GL_SIMULATE_RESET_AFTER = '3'
    Remove-Item env:GHOZTTY_GL_SIMULATE_REBUILD_FAILURES -ErrorAction SilentlyContinue
    Remove-Item env:GHOZTTY_GL_SIMULATE_PRESENTER_RESET_AFTER -ErrorAction SilentlyContinue
    $d = Start-Arm 'd' '#204080'
    Assert "D0 the arm's window came up (reply: $($d.Reply))" ($d.Top -ne [IntPtr]::Zero -and $null -ne $d.Win)
    Test-PresenterRebuild -Arm $d -Label 'D' -LostLine 'window presenter: graphics device lost \(reported by a pane renderer\)' `
        -PaneLostLine 'graphics device lost \(simulated' -R 0x20 -G 0x40 -B 0x80

    "== E: presenter on, the loss seen first by the presenter"
    Remove-Item env:GHOZTTY_GL_SIMULATE_RESET_AFTER -ErrorAction SilentlyContinue
    $env:GHOZTTY_GL_SIMULATE_PRESENTER_RESET_AFTER = '5'
    $e = Start-Arm 'e' '#802040'
    Assert "E0 the arm's window came up" ($e.Top -ne [IntPtr]::Zero -and $null -ne $e.Win)
    Test-PresenterRebuild -Arm $e -Label 'E' -LostLine 'window presenter: graphics device lost \(simulated' `
        -PaneLostLine 'graphics device lost \(the window presenter rebuilt its context\)' -R 0x80 -G 0x20 -B 0x40
    Assert "E14 no pane reported a loss of its own (only the presenter's was simulated)" `
        ((Read-Text $e.Err) -notmatch 'reported by a pane renderer')

    [void](Stop-RepoGhoztty -Exe $Exe -SettleMs 600)

    # LAST statement of the top-level try (T1039).
    Complete-TestBody
} finally {
    if ($savedResetAfter) { $env:GHOZTTY_GL_SIMULATE_RESET_AFTER = $savedResetAfter }
    else { Remove-Item env:GHOZTTY_GL_SIMULATE_RESET_AFTER -ErrorAction SilentlyContinue }
    if ($savedRebuildFailures) { $env:GHOZTTY_GL_SIMULATE_REBUILD_FAILURES = $savedRebuildFailures }
    else { Remove-Item env:GHOZTTY_GL_SIMULATE_REBUILD_FAILURES -ErrorAction SilentlyContinue }
    foreach ($k in $t2891Knobs) { [Environment]::SetEnvironmentVariable($k, $savedT2891Knobs[$k], 'Process') }
    foreach ($k in $presenterKnobs) { [Environment]::SetEnvironmentVariable($k, $savedPresenterKnobs[$k], 'Process') }
    $env:LOCALAPPDATA = $savedLocalAppData
    Remove-TestDesktop
    [void](Stop-RepoGhoztty -Exe $Exe -SettleMs 600)
    # A red run keeps its app logs: the failed line alone cannot say which pane
    # never drew (T4680).
    if ($script:failures -gt 0) { "  app logs kept: $root" }
    else { Remove-Item -Recurse -Force $root -ErrorAction SilentlyContinue }
}

# --- stamp (T783) ----------------------------------------------------------
if ($script:failures -eq 0) {
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot '..\..\scripts\guard-due.ps1') `
        update -Guard gl-device-lost -Repo (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path 2>&1 |
        ForEach-Object { Write-Host "  $_" }
}

Write-Host ''
Write-TestVerdict -Pass $script:passes -Fail $script:failures -Label 'gl-device-lost' -MinPass 90
