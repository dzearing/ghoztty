<#
.SYNOPSIS
  The blade fold film (T4443): a three-pane blade fold and unfold, filmed
  frame by frame on a release build, scored for the divider bar and for black
  strips. The film every T2419-family card (T4440, T4441, T4442) closes on.

.DESCRIPTION
  Until T4443 this was temp\t3969\blade-cap.ps1 plus temp\t2419\bars2.py:
  gitignored one-offs that existed on one box, and that never recorded their
  own input - so after one film the night-window gate read the film's own
  drag as a person and closed (2026-12-19, the second T4440 cell: 'input 13s
  ago'). This is the tracked version, with the scorer in
  lib\BladeFoldScore.ps1 (a line-for-line port of bars2.py, matched against it
  frame for frame on the win-v1.58.24 film: 347 frames, the same 30 bad).

  Without -Live it proves the scorer and the recorder's shape, anywhere:

    A. synthetic frames whose truth is known: a whole bar in either tint is
       clean; no bar, a bar only part of the way down, two bars, bands out of
       line by more than 3 px, a near-black strip, and a bar outside the
       scored strip are each bad, for their own reason.
    B. the run-directory scorer end to end (meta.json + PNGs in temp): frames
       outside the time window are ignored, a missing PNG is counted, the
       recorded Score geometry is honoured, and each planted frame lands in
       its own drag phase (fold / release / unfold).
    C. the recorder's contract, read from its own source: it starts the
       own-input clock before it sends any input and saves the own-input
       ledger in a finally (T2633), so the next night-window check does not
       read the film's drag as a person; and the knob cells resolve.

  -Live (opt-in, never a sweep: it moves the real pointer on the input
  desktop) films each -Cells entry on -Exe, a ReleaseFast ghoztty.exe under the
  repo (temp\..., never the install; the shared kill refuses anything else),
  in the release sandbox, and asserts per cell: no bad frame in
  the fold drag (T4440), none at the release (T4442's bar-less blink), none
  on the unfold (T4441's dark strip). A red there is a finding about the APP,
  and a -Live run never stamps. It needs nobody at the box (SKIP ALL
  otherwise) and, unless -NoNightCheck, D104's night window open before EACH
  cell (scripts\night-window.ps1 check).

  Cells (environment knobs set for that film only): base, gutter0
  (GHOZTTY_DIVIDER_GUTTER_VISUAL=0), noredir0 (GHOZTTY_COMP_NOREDIR=0),
  floor0 (GHOZTTY_PANE_FLOOR=0), hold-moves / hold-desk / hold-off
  (GHOZTTY_GRIP_FRAME_HOLD=moves|desk|0), or any NAME=VALUE. -Repeat films
  each cell that many times (T4442 wants three in a row).

  ASCII-only by design (PS 5.1 on this box mangles non-ASCII on rewrite).

  powershell -NoProfile -File test\win32\blade-fold-film.ps1
  powershell -NoProfile -File test\win32\blade-fold-film.ps1 -Live -Exe temp\rel\bin\ghoztty.exe [-Cells base,floor0] [-Repeat 3]

  Re-score a film already on disk (a night run's directory, or an old temp
  film): . test\win32\lib\BladeFoldScore.ps1; (Invoke-BladeFoldScore -RunDir <dir>).Line
#>
[CmdletBinding()]
param(
    [switch]$Live,
    [string]$Exe = '',
    [string[]]$Cells = @('base'),
    [int]$Repeat = 1,
    [switch]$NoNightCheck,
    [int]$DragMs = 350,
    [int]$Steps = 24,
    [int]$CropH = 520
)

$ErrorActionPreference = 'Stop'

$script:passes = 0
$script:failures = 0
$script:skipped = 0
function Assert($name, $cond, $detail = '') {
    if ($cond) {
        "  PASS $name"
        $script:passes++
    } else {
        "  FAIL $name$(if ($detail) { " -- $detail" })"
        $script:failures++
    }
}

. (Join-Path $PSScriptRoot 'lib\TestScore.ps1')
. (Join-Path $PSScriptRoot 'lib\BladeFoldScore.ps1')
$repo = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)

# ---- the knob cells ---------------------------------------------------------
$script:BladeFoldKnobs = [ordered]@{
    'base'       = @{}
    'gutter0'    = @{ GHOZTTY_DIVIDER_GUTTER_VISUAL = '0' }
    'noredir0'   = @{ GHOZTTY_COMP_NOREDIR = '0' }
    'floor0'     = @{ GHOZTTY_PANE_FLOOR = '0' }
    'hold-moves' = @{ GHOZTTY_GRIP_FRAME_HOLD = 'moves' }
    'hold-desk'  = @{ GHOZTTY_GRIP_FRAME_HOLD = 'desk' }
    'hold-off'   = @{ GHOZTTY_GRIP_FRAME_HOLD = '0' }
}
function Resolve-BladeFoldCell([string]$Cell) {
    if ($script:BladeFoldKnobs.Contains($Cell)) { return $script:BladeFoldKnobs[$Cell] }
    if ($Cell -match '^(GHOZTTY_[A-Z0-9_]+)=(.*)$') { return @{ $Matches[1] = $Matches[2] } }
    throw "unknown blade-fold cell '$Cell' (known: $(@($script:BladeFoldKnobs.Keys) -join ', '), or GHOZTTY_NAME=VALUE)"
}

# ---- the recorder (live only) ----------------------------------------------
# Three panes side by side in a 1500x700 DIP window, the first divider dragged
# right until the third pane folds into a blade, held, released, then dragged
# back open. Every composed frame of the capture rect is written as a PNG, and
# meta.json carries the drag's timestamps and the scored geometry.
function Invoke-BladeFoldRecord {
    param([string]$Exe, [string]$Out, [int]$DragMs, [int]$Steps, [int]$CropH)
    # T2633: before anything is sent, remember when a PERSON last touched the
    # box, so the ledger saved below lets the next presence check carry it.
    Start-OwnInputClock
    New-Item -ItemType Directory -Force $Out | Out-Null
    $td = New-TestDesktop -Interactive
    $app = Start-OnTestDesktop -Exe $Exe -Arguments @('--config-default-files=false', '--session-persistence=false') -StdErr (Join-Path $Out 'app.log')
    try {
        $top = Wait-TestWindow -ProcessId $app.Pid -Class 'GhozttyWindow'
        if ($top -eq [IntPtr]::Zero) { return 'NOT RECORDED: no window' }
        $dpi = [int](Get-TestWindowDpi -Window $top); if ($dpi -le 0) { $dpi = 96 }
        $scale = $dpi / 96.0
        [void](Set-TestWindowPos -Window $top -X 40 -Y 40 -Width (Get-TestChromeDip -Dip 1500 -Scale $scale) -Height (Get-TestChromeDip -Dip 700 -Scale $scale))
        # settle: the resize lands and the first shell paints before the splits (the films were calibrated on this)
        Start-Sleep -Seconds 2
        & $Exe +split --direction=right --name=s1 | Out-Null
        & $Exe +split --pane=s1 --direction=right --name=s2 | Out-Null
        $deadline = (Get-Date).AddSeconds(15)
        do {
            $c = @(Get-TestChildWindows -Window $top -Class 'GhozttyTerminal' | Where-Object Visible | Sort-Object Left)
            if ($c.Count -eq 3) { break }
            Start-Sleep -Milliseconds 100
        } while ((Get-Date) -lt $deadline)
        # settle: the third shell paints its prompt, so the film starts on a still window
        Start-Sleep -Seconds 1
        "columns: " + (($c | ForEach-Object { "$($_.Left)-$($_.Right)" }) -join ' | ')
        if ($c.Count -ne 3) { return "NOT RECORDED: not 3 columns ($($c.Count))" }
        $x0 = [int](($c[0].Right + $c[1].Left) / 2)
        $y = [int](($c[0].Top + $c[0].Bottom) / 2)
        $gutter = $c[1].Left - $c[0].Right
        $foldAt = $c[2].Right - 2 * (Get-TestChromeDip -Dip 225 -Scale $scale) - $gutter
        $xFold = [int]($foldAt + (Get-TestChromeDip -Dip 120 -Scale $scale))
        $rr = Get-FrameCaptureWindowRect $top
        $r = [pscustomobject]@{ X = $rr[0]; Y = $rr[1]; W = $rr[2]; H = $rr[3] }
        "window rect: {0},{1} {2}x{3} dpi={7} x0={4} xFold={5} y={6}" -f $r.X, $r.Y, $r.W, $r.H, $x0, $xFold, $y, $dpi
        # The app heals a foreign WS_EX_TOPMOST (T142); take the foreground the T86 way.
        "raised: " + (Focus-TestWindow -Window $top)
        # settle: the activation repaint finishes before frame 0
        Start-Sleep -Milliseconds 500
        $cap = Start-FrameCapture -X $r.X -Y $r.Y -W $r.W -H ([Math]::Min($r.H, $CropH)) -PngDir $Out -SampleEvery 1 -QueueBytes 6GB
        # settle: still frames before mouse-down (the scorer's window opens at 700 ms)
        Start-Sleep -Milliseconds 400
        $t0 = [Diagnostics.Stopwatch]::GetTimestamp()
        [void](Send-TestMouse -Window $top -Target $top -X $x0 -Y $y -Action down -HoldMs 0)
        for ($i = 1; $i -le $Steps; $i++) {
            [void](Send-TestMouse -Window $top -Target $top -X ([int]($x0 + ($xFold - $x0) * $i / $Steps)) -Y $y -Action move -HoldMs 0)
            Start-Sleep -Milliseconds ([int]($DragMs / $Steps))
        }
        $tFold = [Diagnostics.Stopwatch]::GetTimestamp()
        # settle: the hold at the fold point - the fold glide runs under a held button (the subject)
        Start-Sleep -Milliseconds 900
        [void](Send-TestMouse -Window $top -Target $top -X $xFold -Y $y -Action up -HoldMs 0)
        # settle: the release and the drag-to-hover bar swap are filmed (T4442's subject)
        Start-Sleep -Milliseconds 700
        $c2 = @(Get-TestChildWindows -Window $top -Class 'GhozttyTerminal' | Where-Object Visible | Sort-Object Left)
        "after fold: " + (($c2 | ForEach-Object { "$($_.Left)-$($_.Right)" }) -join ' | ')
        $xb = [int]($c2[0].Right + $gutter / 2)
        $tUn = [Diagnostics.Stopwatch]::GetTimestamp()
        [void](Send-TestMouse -Window $top -Target $top -X $xb -Y $y -Action down -HoldMs 0)
        for ($i = 1; $i -le $Steps; $i++) {
            [void](Send-TestMouse -Window $top -Target $top -X ([int]($xb + ($x0 - $xb) * $i / $Steps)) -Y $y -Action move -HoldMs 0)
            Start-Sleep -Milliseconds ([int]($DragMs / $Steps))
        }
        # settle: the hold at the end of the unfold, button still down (the subject)
        Start-Sleep -Milliseconds 900
        [void](Send-TestMouse -Window $top -Target $top -X $x0 -Y $y -Action up -HoldMs 0)
        # settle: the unfold's release is filmed before the capture stops
        Start-Sleep -Milliseconds 700
        $res = Stop-FrameCapture -Session $cap
        $c3 = @(Get-TestChildWindows -Window $top -Class 'GhozttyTerminal' | Where-Object Visible | Sort-Object Left)
        "after unfold: " + (($c3 | ForEach-Object { "$($_.Left)-$($_.Right)" }) -join ' | ')
        $meta = [pscustomobject]@{
            T0 = $t0; TFold = $tFold; TUnfold = $tUn; Freq = [Diagnostics.Stopwatch]::Frequency
            Rect = $r; Dpi = $dpi; X0 = $x0; XFold = $xFold; Y = $y
            Score = (Get-BladeFoldGeometry)
            Stats = $res.Stats
            Timeline = @($res.Timeline | ForEach-Object { [pscustomobject]@{ Index = $_.Index; Qpc = $_.Qpc; Png = $_.Png; Superseded = $_.Superseded } })
        }
        $meta | ConvertTo-Json -Depth 5 | Set-Content -Encoding ascii (Join-Path $Out 'meta.json')
        "frames: $(@($res.Timeline).Count)"
        return 'RECORDED'
    } finally {
        # T2633/T4443: the film's own drag is not a person. Without this the
        # next cell's night-window check read 'input 13s ago' and closed.
        Save-OwnInputLedger
        try { [void](Stop-RepoGhoztty -Exe $Exe) } catch { "cleanup: $_" }
    }
}

# ---- synthetic frames -------------------------------------------------------
$Bg = 0x282C34; $Drag = 0xA94DC1; $Hover = 0x5F3C78; $Black = 0x181818; $Ink = 0xC8C8C8
function New-BfFrame([int]$W, [int]$H) { $px = New-Object int[] ($W * $H); for ($i = 0; $i -lt $px.Length; $i++) { $px[$i] = $Bg }; return , $px }
# PowerShell names are case-blind ($X is $x), so the loop variables differ.
function Set-BfRect($px, [int]$Stride, [int]$Left, [int]$Top, [int]$Wide, [int]$Tall, [int]$Color) {
    for ($row = $Top; $row -lt $Top + $Tall; $row++) { for ($col = $Left; $col -lt $Left + $Wide; $col++) { $px[$row * $Stride + $col] = $Color } }
}
function Save-BfPng($px, [int]$W, [int]$H, [string]$Path) {
    Add-Type -AssemblyName System.Drawing
    $bmp = New-Object Drawing.Bitmap($W, $H, [Drawing.Imaging.PixelFormat]::Format32bppArgb)
    try {
        $d = $bmp.LockBits((New-Object Drawing.Rectangle(0, 0, $W, $H)), [Drawing.Imaging.ImageLockMode]::WriteOnly, [Drawing.Imaging.PixelFormat]::Format32bppArgb)
        $argb = New-Object int[] ($px.Length)
        for ($i = 0; $i -lt $px.Length; $i++) { $argb[$i] = $px[$i] -bor -16777216 }
        [Runtime.InteropServices.Marshal]::Copy($argb, 0, $d.Scan0, $argb.Length)
        $bmp.UnlockBits($d)
        $bmp.Save($Path, [Drawing.Imaging.ImageFormat]::Png)
    } finally { $bmp.Dispose() }
}
function Format-Bf($f) { return $f.Describe() }

try {
    if (-not $Live) {
        # ---- A. synthetic frames, default geometry ---------------------------
        'A. synthetic frames at the film geometry (strip x 900-1850, bands 55-70 / 150-200 / 380-440, dark rows 300-330)'
        Import-BladeFoldScore
        $W = 1900; $H = 460; $G = Get-BladeFoldGeometry
        function Measure-Synth($px) { return Measure-BladeFoldFrame -Pixels $px -Width $W -Height $H -Geometry $G }

        $px = New-BfFrame $W $H; Set-BfRect $px $W 1300 0 5 $H $Drag
        $f = Measure-Synth $px
        Assert 'A1 a whole bar in the drag tint is clean: one run per band, no dark column' ($f.Ok -and -not $f.Barless -and $f.Dark -eq 0 -and @($f.Bands | Where-Object { $_.Count -eq 1 -and $_[0].X -eq 1300 -and $_[0].W -eq 5 }).Count -eq 3) (Format-Bf $f)

        $px = New-BfFrame $W $H; Set-BfRect $px $W 1300 0 5 $H $Hover
        $f = Measure-Synth $px
        Assert 'A2 a whole bar in the resting hover tint (~95,60,120) is clean too' ($f.Ok) (Format-Bf $f)

        $px = New-BfFrame $W $H
        $f = Measure-Synth $px
        Assert 'A3 no bar at all is a bad, BAR-LESS frame (T4442 release blink, T4440 drag dropout)' (-not $f.Ok -and $f.Barless) (Format-Bf $f)

        $px = New-BfFrame $W $H; Set-BfRect $px $W 1300 0 5 250 $Drag
        $f = Measure-Synth $px
        Assert 'A4 a bar painted only part of the way down is bad, and not bar-less' (-not $f.Ok -and -not $f.Barless -and $f.Bands[2].Count -eq 0) (Format-Bf $f)

        $px = New-BfFrame $W $H; Set-BfRect $px $W 1300 0 5 $H $Drag; Set-BfRect $px $W 1500 0 5 $H $Hover
        $f = Measure-Synth $px
        Assert 'A5 two bars (a stale bar left behind) is bad' (-not $f.Ok) (Format-Bf $f)

        $px = New-BfFrame $W $H; Set-BfRect $px $W 1300 0 5 300 $Drag; Set-BfRect $px $W 1305 300 5 ($H - 300) $Drag
        $f = Measure-Synth $px
        Assert 'A6 bands out of line by 5 px (a torn bar) is bad' (-not $f.Ok) (Format-Bf $f)
        $px = New-BfFrame $W $H; Set-BfRect $px $W 1300 0 5 300 $Drag; Set-BfRect $px $W 1302 300 5 ($H - 300) $Drag
        $f = Measure-Synth $px
        Assert 'A6b ...and out of line by 2 px is within the 3 px tolerance' ($f.Ok) (Format-Bf $f)

        $px = New-BfFrame $W $H; Set-BfRect $px $W 1300 0 5 $H $Drag; Set-BfRect $px $W 1600 280 19 ($H - 280) $Black
        $f = Measure-Synth $px
        Assert 'A7 a 19 px near-black strip in the body (T4441) is bad and counted 19 columns wide' (-not $f.Ok -and $f.Dark -eq 19) (Format-Bf $f)

        $px = New-BfFrame $W $H; Set-BfRect $px $W 1300 0 5 $H $Drag
        Set-BfRect $px $W 1100 0 3 $H $Ink; Set-BfRect $px $W 1700 0 6 $H 0x3C5AC8
        $f = Measure-Synth $px
        Assert 'A8 text-grey and blue columns are not bar: the frame stays clean' ($f.Ok) (Format-Bf $f)

        $px = New-BfFrame $W $H; Set-BfRect $px $W 850 0 5 $H $Drag
        $f = Measure-Synth $px
        Assert 'A9 a bar outside the scored strip is not seen (bar-less)' ($f.Barless) (Format-Bf $f)

        # ---- B. the run directory end to end -----------------------------
        ''
        'B. a run directory (meta.json + PNGs in temp) scored end to end'
        $dir = Join-Path ([IO.Path]::GetTempPath()) "t4443-bladefold-$PID"
        if (Test-Path -LiteralPath $dir) { Get-ChildItem -LiteralPath $dir -File | ForEach-Object { Remove-Item -LiteralPath $_.FullName -Force } }
        New-Item -ItemType Directory -Force $dir | Out-Null
        try {
            $bw = 400; $bh = 120
            $score = [ordered]@{ X0 = 50; X1 = 380; BandY0 = @(5, 30, 80); BandY1 = @(10, 50, 100); DarkY0 = 60; DarkY1 = 70; FromMs = 100; ToMs = 5000 }
            # ms, kind: clean | barless | dark
            $plan = @(@(50, 'barless'), @(200, 'clean'), @(300, 'barless'), @(1500, 'clean'), @(1600, 'barless'),
                      @(2500, 'dark'), @(2600, 'clean'), @(6000, 'barless'))
            $t0 = 100000; $tl = @(); $k = 0
            foreach ($p in $plan) {
                $px = New-BfFrame $bw $bh
                if ($p[1] -ne 'barless') { Set-BfRect $px $bw (100 + $k) 0 4 $bh $Drag }
                if ($p[1] -eq 'dark') { Set-BfRect $px $bw 250 55 12 ($bh - 55) $Black }
                $png = Join-Path $dir ('f{0:D6}.png' -f $k)
                Save-BfPng $px $bw $bh $png
                $tl += [ordered]@{ Index = $k; Qpc = $t0 + $p[0]; Png = $png; Superseded = $false }
                $k++
            }
            $tl += [ordered]@{ Index = $k; Qpc = $t0 + 2700; Png = (Join-Path $dir 'gone.png'); Superseded = $false }
            [ordered]@{ T0 = $t0; TFold = $t0 + 1000; TUnfold = $t0 + 2000; Freq = 1000; Score = $score; Timeline = $tl } |
                ConvertTo-Json -Depth 5 | Set-Content -Encoding ascii (Join-Path $dir 'meta.json')
            $r = Invoke-BladeFoldScore -RunDir $dir
            Assert 'B1 frames outside the time window are not scored, and a missing PNG is counted' ($r.Frames -eq 6 -and $r.Missing -eq 1) "frames=$($r.Frames) missing=$($r.Missing)"
            Assert 'B2 the recorded Score geometry is used (the 400x120 frames score at all)' ($r.Geometry.X1 -eq 380 -and @($r.Bad).Count -eq 3) "$($r.Line)"
            $ph = $r.ByPhase
            Assert 'B3 the fold drag: 2 frames, the bar-less one bad' ($ph['fold'].Frames -eq 2 -and $ph['fold'].Bad -eq 1 -and $ph['fold'].Barless -eq 1) "$($r.Line)"
            Assert 'B4 the release: 2 frames, the bar-less one bad (the T4442 shape)' ($ph['release'].Frames -eq 2 -and $ph['release'].Bad -eq 1 -and $ph['release'].Barless -eq 1) "$($r.Line)"
            Assert 'B5 the unfold: 2 frames, the dark strip bad (the T4441 shape)' ($ph['unfold'].Frames -eq 2 -and $ph['unfold'].Bad -eq 1 -and $ph['unfold'].Dark -eq 1) "$($r.Line)"
            Assert 'B6 a bad frame names its index, time and phase' ((@($r.Bad | ForEach-Object { $_.Describe() }) -join ';') -match 'f2 300\.0ms fold') (@($r.Bad | ForEach-Object { $_.Describe() }) -join '; ')
        } finally {
            Get-ChildItem -LiteralPath $dir -File -ErrorAction SilentlyContinue | ForEach-Object { Remove-Item -LiteralPath $_.FullName -Force }
            Remove-Item -LiteralPath $dir -Force -ErrorAction SilentlyContinue
        }

        # ---- C. the recorder's contract ----------------------------------
        ''
        'C. the recorder records its own input (T2633) and the knob cells resolve'
        $ast = [Management.Automation.Language.Parser]::ParseFile($PSCommandPath, [ref]$null, [ref]$null)
        $fn = $ast.Find({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Invoke-BladeFoldRecord' }, $true)
        $cmds = @($fn.FindAll({ param($n) $n -is [Management.Automation.Language.CommandAst] }, $true))
        $first = { param($name) @($cmds | Where-Object { $_.GetCommandName() -eq $name } | ForEach-Object { $_.Extent.StartOffset } | Sort-Object | Select-Object -First 1) }
        $clock = & $first 'Start-OwnInputClock'; $send = & $first 'Send-TestMouse'; $focus = & $first 'Focus-TestWindow'
        Assert 'C1 the own-input clock starts before the recorder sends any input' ($clock.Count -eq 1 -and $send.Count -eq 1 -and $focus.Count -eq 1 -and $clock[0] -lt $send[0] -and $clock[0] -lt $focus[0]) "clock=$clock send=$send focus=$focus"
        $tries = @($fn.FindAll({ param($n) $n -is [Management.Automation.Language.TryStatementAst] -and $null -ne $n.Finally }, $true))
        $saved = @($tries | Where-Object { @($_.Finally.FindAll({ param($n) $n -is [Management.Automation.Language.CommandAst] -and $n.GetCommandName() -eq 'Save-OwnInputLedger' }, $true)).Count -gt 0 })
        $sendsInside = @($saved | Where-Object { @($_.Body.FindAll({ param($n) $n -is [Management.Automation.Language.CommandAst] -and $n.GetCommandName() -eq 'Send-TestMouse' }, $true)).Count -gt 0 })
        Assert 'C2 the own-input ledger is saved in a finally that wraps every send' ($sendsInside.Count -ge 1) "finally-with-ledger=$($saved.Count) wrapping-sends=$($sendsInside.Count)"
        $floor = Resolve-BladeFoldCell 'floor0'; $custom = Resolve-BladeFoldCell 'GHOZTTY_FOO_BAR=moves'
        $bad = $null; try { [void](Resolve-BladeFoldCell 'nope') } catch { $bad = "$_" }
        Assert 'C3 named cells and NAME=VALUE cells resolve to their knob; an unknown cell is refused' (
            $floor['GHOZTTY_PANE_FLOOR'] -eq '0' -and (Resolve-BladeFoldCell 'base').Count -eq 0 -and $custom['GHOZTTY_FOO_BAR'] -eq 'moves' -and $bad -match 'unknown blade-fold cell') "floor=$($floor.Keys) custom=$($custom.Keys) bad=$bad"
    } else {
        # Moves the real pointer over the input desktop: opt-in, never a sweep.
        . (Join-Path $PSScriptRoot 'lib\UserPresence.ps1')
        # T2633: the previous -Live run's own drag is not a person.
        Assert-UserAbsent -CarryOwnInput
        # T4412: another program on the 3D engine voids every timing film.
        . (Join-Path $PSScriptRoot '..\..\scripts\lib\GpuBusy.ps1')
        Assert-GpuIdle
        if (-not $Exe -or -not (Test-Path $Exe)) { throw "-Live needs -Exe <a ReleaseFast ghoztty.exe under the repo, e.g. temp\rel\bin\ghoztty.exe>, got '$Exe'" }
        $Exe = (Resolve-Path $Exe).Path
        . (Join-Path $PSScriptRoot 'lib\CleanSlate.ps1')
        . (Join-Path $PSScriptRoot 'lib\TestDesktop.ps1')
        . (Join-Path $PSScriptRoot 'lib\BuildMode.ps1')
        . (Join-Path $PSScriptRoot 'lib\ChromeGeometry.ps1')
        . (Join-Path $PSScriptRoot 'lib\Isolation.ps1')
        . (Join-Path $PSScriptRoot 'lib\FrameCapture.ps1')
        . (Join-Path $PSScriptRoot 'lib\OccludedDisplay.ps1')
        Set-GhozttyTestIsolation -Tag bladefold -ReleaseSandbox
        $env:GHOZTTY_TEST_ALLOW_RELEASE = '1'
        $env:GHOSTTY_LOCAL_AGENT_BIN = Join-Path (Split-Path $Exe) 'ghoztty-agent.exe'
        $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
        # powershell -File hands '-Cells base,floor0' over as ONE string, so split it here (T4440).
        $Cells = @($Cells | ForEach-Object { $_ -split ',' } | ForEach-Object { $_.Trim() } | Where-Object { $_ })
        $runs = @(foreach ($c in $Cells) { for ($n = 1; $n -le [Math]::Max(1, $Repeat); $n++) { [pscustomobject]@{ Cell = $c; N = $n } } })
        $stop = $false
        foreach ($run in $runs) {
            $tag = if ($Repeat -gt 1) { "$($run.Cell)#$($run.N)" } else { $run.Cell }
            ''
            "L. $tag : blade fold + unfold on $Exe"
            if ($stop) { "  SKIP L ${tag}: an earlier cell stopped the run"; $script:skipped++; continue }
            $knobs = Resolve-BladeFoldCell $run.Cell
            if (-not $NoNightCheck) {
                $nw = & powershell -NoProfile -File (Join-Path $repo 'scripts\night-window.ps1') check 2>&1 | ForEach-Object { "$_" }
                if ($LASTEXITCODE -ne 0) { "  SKIP L ${tag}: $(@($nw) -join ' ')"; $script:skipped++; $stop = $true; continue }
            }
            $p = Get-UserPresence -CarryOwnInput
            if ($p.Present) { "  SKIP L ${tag}: somebody is using this box: $($p.Reason)"; $script:skipped++; $stop = $true; continue }
            $out = Join-Path $repo ("temp\blade-fold-film\$stamp-" + ($tag -replace '[^A-Za-z0-9_.-]', '_'))
            $prior = @{}
            foreach ($k in $knobs.Keys) { $prior[$k] = [Environment]::GetEnvironmentVariable($k); [Environment]::SetEnvironmentVariable($k, $knobs[$k]) }
            try {
                $rec = @(Invoke-BladeFoldRecord -Exe $Exe -Out $out -DragMs $DragMs -Steps $Steps -CropH $CropH)
            } finally {
                foreach ($k in $prior.Keys) { [Environment]::SetEnvironmentVariable($k, $prior[$k]) }
            }
            $rec | ForEach-Object { "  $_" }
            $occl = Get-OccludedDisplaySkip -LogPath (Join-Path $out 'app.log') -What "L $tag"
            if ($rec[-1] -ne 'RECORDED') {
                "  SKIP L ${tag}: the recorder did not record ($($rec[-1]))"; $script:skipped++
            } elseif ($occl) {
                $occl; $script:skipped++
            } else {
                $r = Invoke-BladeFoldScore -RunDir $out
                $r.Line | Set-Content -Encoding ascii (Join-Path $out 'score.txt')
                @($r.Bad | ForEach-Object { $_.Describe() }) | Add-Content -Encoding ascii (Join-Path $out 'score.txt')
                "  $($r.Line)  ($out)"
                $ph = $r.ByPhase
                $first = { param($phase) (@($r.Bad | Where-Object { $_.Phase -eq $phase } | Select-Object -First 6 | ForEach-Object { $_.Describe() }) -join '; ') }
                Assert "L ${tag} fold drag: the bar on every frame (T4440)" ($ph['fold'].Frames -gt 0 -and $ph['fold'].Bad -eq 0) (& $first 'fold')
                Assert "L ${tag} release: no bar-less or bad frame (T4442)" ($ph['release'].Frames -gt 0 -and $ph['release'].Bad -eq 0) (& $first 'release')
                Assert "L ${tag} unfold: no dark strip or bad frame (T4441)" ($ph['unfold'].Frames -gt 0 -and $ph['unfold'].Bad -eq 0) (& $first 'unfold')
            }
        }
    }

    Complete-TestBody
}
finally { }

# A green synthetic run stamps the covered files (T783); a live run never does,
# and red or skipped stays due.
if (-not $Live -and $script:failures -eq 0 -and $script:skipped -eq 0) {
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $repo 'scripts\guard-due.ps1') `
        update -Guard blade-fold-film -Repo $repo 2>&1 | ForEach-Object { "  $_" }
}

''
Write-TestVerdict -Label 'T4443 BLADE FOLD FILM' -Pass $script:passes -Fail $script:failures -Skipped $script:skipped
