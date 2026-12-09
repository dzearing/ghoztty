# T3090 acceptance: a font atlas grown by a burst of CJK output gives its
# memory back once the burst is over.
#
# WHY. A font grid's atlases only ever grew (doubling on AtlasFull) and nothing
# made them smaller: `Atlas.clear` kept the allocation. One burst of CJK or
# emoji output left the grid - and the GPU texture every frame of every pane
# keeps of it - at its peak for the session (audit-1 PA-R07, the half T2973
# did not fix). Now `SharedGrid.trimAtlases` empties an atlas back to its
# initial 512x512 once it has gone a quiet period (60 s) without growing; the
# glyphs still on screen are rendered into it again on the next frame, and
# each renderer reallocates its textures down to the new size.
#
# HOW. One window, a named cmd pane split into it, on the test desktop.
# Sample GPU memory (dedicated + shared, the "GPU Process Memory" counters)
# and private bytes, `type` a file that walks every CJK unified ideograph
# (U+4E00..U+9FFF) -Passes times, sample again, clear the screen, wait out the
# quiet period, then nudge a frame (the trim runs on one) and sample a third
# time. Every sample is taken while the pane is drawing (see Get-HotSample).
# The bar is one grayscale atlas of the difference the trim made, read from
# its log line (2048 -> 512 is 3.75 MB).
#
#   A0  the burst grows the app's GPU memory by at least the bar
#   A1  after the quiet period GPU memory comes back by at least the bar (the
#       renderer's textures reallocated down to the trimmed atlas)
#   A2  (reported only) private bytes after the quiet period; ~9 MB comes back
#       without any trim, more than the atlas's CPU copy, so it cannot judge
#   A3  the app log names the trim ("trimmed text atlas <big>->512"), so the
#       drop is the trim and not some other release
#   B1  no segfault or panic in the app log
#   B2  the GUI never showed on the interactive desktop
#
# Only touches ghoztty processes running from this repo's zig-out*.
#   powershell -NoProfile -File test\win32\atlas-trim.ps1
#
# A large font and many passes: the renderer only rasterizes the glyphs on
# screen when a frame lands, and a fast `type` of one pass scrolls past most of
# them, so one pass at the default size grows the atlas once (512 -> 1024) and
# the memory it takes is lost in the noise of the meter (2026-12-08).
#
# -NegativeControl takes the last sample 5 s after the burst instead of after
# the quiet period, before any trim is due: A1 and A3 MUST go red, which proves the
# meter sees the trim rather than some other release.
param([string]$ExePath, [int]$QuietSeconds = 75, [int]$FontSize = 24, [int]$Passes = 20, [switch]$NegativeControl, [switch]$Interactive)
if ($NegativeControl) { $QuietSeconds = 5 }

. (Join-Path $PSScriptRoot 'lib\CleanSlate.ps1')
$ErrorActionPreference = 'Stop'
$repo = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
$exe = Join-Path $repo 'zig-out\bin\ghoztty.exe'
if (-not (Test-Path $exe)) { $exe = 'D:\git\ghoztty\zig-out\bin\ghoztty.exe' }
if ($ExePath) { $exe = $ExePath }

$env:GHOZTTY_PIPE_SUFFIX = "-atlastrim$PID"
$work = Join-Path $env:TEMP "ghoztty-atlas-trim-$PID"
New-Item -ItemType Directory -Force -Path $work | Out-Null
$errlog = Join-Path $work 'app.log'

. (Join-Path $PSScriptRoot 'lib\TestDesktop.ps1')
. (Join-Path $PSScriptRoot 'lib\ProcessMemory.ps1')
. (Join-Path $PSScriptRoot 'lib\NativeTolerant.ps1')

# T1511: arms the run, so an unwound body neither prints a pass nor stamps.
. (Join-Path $PSScriptRoot 'lib\TestScore.ps1')

$script:pass = 0
$script:fail = 0
$script:skipped = 0
function Assert([bool]$cond, [string]$label) {
    if ($cond) { $script:pass++; Write-Host "PASS  $label" }
    else { $script:fail++; Write-Host "FAIL  $label" -ForegroundColor Red }
}

function Invoke-Verb([string[]]$VerbArgs) {
    $out = Invoke-Tolerant { @(& $exe @VerbArgs 2>&1 | ForEach-Object { "$_" }) -join "`n" }
    return [pscustomobject]@{ Code = $LASTEXITCODE; Text = $out.Trim() }
}

function Send-Line([string]$Target, [string[]]$Tokens) {
    $r = Invoke-Verb (@('+send-keys', "--target=$Target") + $Tokens + @('Enter'))
    if ($r.Code -ne 0) { throw "+send-keys failed: $($r.Text)" }
}

# Wait until the pane's screen shows $Text (a prompt, a command's output).
function Wait-Screen([string]$Target, [string]$Text, [int]$TimeoutSec = 20) {
    $deadline = (Get-Date).AddSeconds($TimeoutSec)
    while ((Get-Date) -lt $deadline) {
        $r = Invoke-Verb @('+read', "--name=$Target", '--lines=10')
        if ($r.Code -eq 0 -and $r.Text.Contains($Text)) { return }
        Start-Sleep -Milliseconds 250
    }
    throw "pane $Target never showed '$Text' in $TimeoutSec s"
}

# A sample taken while the pane is drawing: a few frames, then read at once.
# A pane that stops drawing gives its atlas textures back after 3 s (T3103),
# so a settled sample would miss them whatever their size; this one sees the
# textures at the size the atlas has now. GpuMB is dedicated + shared.
function Get-HotSample([int]$ProcessId, [string]$Target, [string]$Label) {
    for ($i = 0; $i -lt 3; $i++) {
        Send-Line $Target @('echo', 'Space', "frame$i")
        # settle: frames paced apart so each lands as its own present (the renderer's frames are the subject)
        Start-Sleep -Milliseconds 300
    }
    $s = Get-Sample $ProcessId $Label
    $gpu = if ($null -ne $s.GpuDedMB) { [double]$s.GpuDedMB + [double]$s.GpuShMB } else { $null }
    $s | Add-Member -NotePropertyName GpuMB -NotePropertyValue $gpu -Force
    return $s
}

# Every CJK unified ideograph, 40 to a line (80 columns), the whole block
# -Passes times. Only the glyphs on screen when a frame lands are rendered, and
# one pass scrolls by in a handful of frames; each further pass lands its
# frames on different lines, so the atlas sees thousands of distinct glyphs.
$big = Join-Path $work 'cjk.txt'
$sb = New-Object Text.StringBuilder
$col = 0
for ($cp = 0x4E00; $cp -le 0x9FFF; $cp++) {
    [void]$sb.Append([char]$cp)
    $col++
    if ($col -eq 40) { [void]$sb.Append("`r`n"); $col = 0 }
}
[void]$sb.Append("`r`n")
$block = $sb.ToString()
[IO.File]::WriteAllText($big, ($block * $Passes), (New-Object Text.UTF8Encoding($false)))
$marker = Join-Path $work 'burst.done'

[void](Stop-RepoGhoztty -Exe $exe -AppOnly -SettleMs 500)
Start-TestForegroundWatch
[void](New-TestDesktop -Interactive:$Interactive)

try {
    $launchArgs = @('--config-default-files=false', '--session-persistence=false', '--confirm-close-surface=false', '--command=cmd.exe', "--font-size=$FontSize")
    $app = Start-OnTestDesktop -Exe $exe -StdErr $errlog -Arguments $launchArgs
    $appPid = $app.Pid
    $top = Wait-TestWindow -ProcessId $appPid -Class 'GhozttyWindow' -TimeoutMs 20000
    if ($top -eq [IntPtr]::Zero) { throw 'no window appeared' }
    [void](Set-TestWindowPos -Window $top -X 20 -Y 20 -Width 1200 -Height 800)
    # A named pane to type into; the window's first pane stays beside it on
    # the same font grid.
    $r = Invoke-Verb @('+split', '--name=atlastrim', '--direction=right', '--command=cmd.exe')
    if ($r.Code -ne 0) { throw "+split failed: $($r.Text)" }
    $pane = 'atlastrim'
    Wait-Screen $pane '>'

    Send-Line $pane @('chcp', 'Space', '65001')
    Wait-Screen $pane '65001'
    $before = Get-HotSample $appPid $pane 'before burst'

    Send-Line $pane @('type', 'Space', $big, 'Space', '&', 'Space', 'echo', 'Space', "done>$marker")
    $deadline = (Get-Date).AddSeconds(120)
    while (-not (Test-Path $marker) -and (Get-Date) -lt $deadline) { Start-Sleep -Milliseconds 250 }
    if (-not (Test-Path $marker)) { throw 'the CJK burst never finished (no marker in 120 s)' }
    # settle: the burst's last frames present before the screen is read
    Start-Sleep -Seconds 2
    # What the burst left on screen, for a reader of the log (a code page
    # mix-up prints mojibake, which is a handful of glyphs, not thousands).
    $encWas = [Console]::OutputEncoding
    [Console]::OutputEncoding = New-Object Text.UTF8Encoding($false)
    try { $screen = Invoke-Verb @('+read', "--name=$pane", '--lines=20') } finally { [Console]::OutputEncoding = $encWas }
    $tail = @($screen.Text -split "`n" | Where-Object { $_.Trim() } | Select-Object -Last 2)
    $cjk = '[' + [char]0x4E00 + '-' + [char]0x9FFF + ']'
    $ideographs = ([regex]::Matches($screen.Text, $cjk)).Count
    Write-Host "screen after the burst: $ideographs CJK ideographs; last lines: $($tail -join ' | ')"
    $burst = Get-HotSample $appPid $pane 'after burst'

    # Off the screen, so nothing visible holds a CJK glyph; then the quiet
    # period, then a few frames for the trim to run on and for each frame of
    # the swap chain to take its smaller texture.
    Send-Line $pane @('cls')
    Write-Host "waiting $QuietSeconds s for the atlas to go quiet..."
    # settle: the product's own quiet-period timer (AtlasTrim.quiet_ms_min, 60 s) is the subject
    Start-Sleep -Seconds $QuietSeconds
    # The first frame after the quiet period runs the trim; the hot sample's
    # frames then give every frame of the swap chain its smaller texture.
    Send-Line $pane @('echo', 'Space', 'nudge')
    Wait-Screen $pane 'nudge'
    $after = Get-HotSample $appPid $pane 'after quiet'

    @($before, $burst, $after) | Format-Table Label, GpuMB, GpuDedMB, GpuShMB, PrivMB, Handles -AutoSize | Out-String | Write-Host

    $log = if (Test-Path $errlog) { Get-Content -LiteralPath $errlog -Raw -ErrorAction SilentlyContinue } else { '' }
    if ($null -eq $log) { $log = '' }
    $m = [regex]::Match($log, 'trimmed text atlas (\d+)->(\d+)')
    $trimLine = $m.Value
    # The bar: one grayscale atlas (1 byte a pixel) of the difference the trim
    # made. The burst's own growth is no bar - it also holds the scrollback
    # and the driver's pools, which the trim never touches. Under the negative
    # control there is no trim line, and the bar is the smallest trim there is.
    $big = 2048; $small = 512
    if ($m.Success) { $big = [int]$m.Groups[1].Value; $small = [int]$m.Groups[2].Value }
    $barMB = [math]::Round((([double]$big * $big) - ([double]$small * $small)) / 1MB, 2)
    Write-Host "bar: one ${big}x${big} -> ${small}x${small} grayscale atlas of difference = $barMB MB"

    if ($null -eq $before.GpuMB) {
        $script:skipped++
        Write-Host 'SKIP  A0/A1 the GPU Process Memory counters are not readable on this box'
    } else {
        $took = $burst.GpuMB - $before.GpuMB
        Assert ($took -ge $barMB) "A0 the CJK burst grows GPU memory by at least the bar (took $([math]::Round($took,1)) MB)"
        $back = $burst.GpuMB - $after.GpuMB
        Assert ($back -ge $barMB) "A1 the trimmed atlas's textures give GPU memory back (gave back $([math]::Round($back,1)) MB, bar $barMB)"
    }
    # Reported, not asserted: private bytes fall ~9 MB after the burst with no
    # trim at all (the negative control, 2026-12-08), which drowns the atlas's
    # CPU copy at this size.
    $backPriv = [double]$burst.PrivMB - [double]$after.PrivMB
    Write-Host "INFO  A2 private bytes came back by $([math]::Round($backPriv,1)) MB (the atlas's CPU copy is $barMB MB of it; ~9 MB comes back without a trim)"
    Assert ([bool]$trimLine) "A3 the app log names the trim ($(if ($trimLine) { $trimLine } else { 'no ''trimmed text atlas'' line' }))"

    $crashed = $log -match 'Segmentation fault|panic'
    Assert (-not $crashed) 'B1 no segfault or panic in the app log'
    Assert (-not (Test-TestDesktopLeak -ProcessId $appPid)) 'B2 GUI never became visible on the interactive desktop'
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

if ($NegativeControl) {
    if ($script:fail -gt 0) { Write-Host "NEGATIVE CONTROL OK: $($script:fail) assert(s) went red with the sample taken before the trim was due"; exit 0 }
    Write-Host 'NEGATIVE CONTROL FAILED: nothing went red before the trim was due' -ForegroundColor Red
    exit 1
}
Complete-TestBody  # T1039/T1511: before the stamp, which is a child process reading this run's state
if ($script:fail -eq 0) {
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $repo 'scripts\guard-due.ps1') `
        update -Guard atlas-trim -Repo $repo 2>&1 | ForEach-Object { "  $_" }
}
Write-TestVerdict -Pass $script:pass -Fail $script:fail -Skipped $script:skipped -Label 'ATLAS-TRIM'
