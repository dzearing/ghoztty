# @timing-sensitive - it measures wall-clock cost per mouse move, so it runs with nothing beside it (scripts/acceptance-parallel.ps1, T1960).
# T3226 acceptance: what one mouse move COSTS the GUI thread over a pane
# holding a single 1 MB unbroken line - T3064's criterion 2.
#
# THE DEFECT T3064 FIXED. Every WM_MOUSEMOVE reaches the core's
# `cursorPosCallback`, which asked `linkAtPin` whether a link sits under the
# pointer. Before T3064 that selected the WHOLE soft-wrapped line under the
# pointer (no cap on the soft-wrap walk), stringified it with a pin per byte
# and ran the link regexes - on the GUI thread, holding the renderer mutex -
# every time the pointer crossed a cell, and even with no modifier held, when
# the default link (ctrl-hover) can never match. A 1 MB line of minified JSON
# or base64 made every mouse twitch cost megabytes of work while IO and render
# waited. T3064 returns before any of that when no link allows the held
# modifiers, and caps the walk at 32 rows each side when one does.
#
# THE MEASUREMENT. WM_MOUSEMOVE is SENT (SendMessageTimeout, through the test
# desktop's worker) to the pane's GhozttyTerminal window, alternating between
# two points two cells apart on a row of the long line, so every move crosses
# a cell and none is dropped as a same-cell repeat. A sent message returns
# only after the pane's window procedure has handled it, so the round trip is
# the GUI-thread time of that move plus a fixed marshalling cost. The fixed
# cost is measured, not assumed: the SAME moves over a pane holding a SHORT
# line (section C, the control) price everything except the line-length
# dependent work. The number this task exists for is the difference.
#
# Measured from outside rather than by an in-app counter on purpose: the
# pre-T3064 build has no counter, and the before/after comparison is the
# point. Run it against that build with -Exe (a Debug build of ccc103ce7^, the
# commit before T3064) and section A goes red - that red is the evidence the
# section discriminates; the numbers it prints are the "before".
#
# Sections:
#   T  transport: the pane really holds one logical line of >= 1 MB, read back
#      through +read (which rejoins soft-wrapped rows, docs/claude/cli.md)
#   C  control: per-move cost over a short line; every send succeeded
#   A  the move over the 1 MB line costs no more than the control
#      (median <= 3x control + 2 ms); every send succeeded
#
# NOT COVERED: moves with ctrl held (the one case that still matches, capped
# at 65 rows by T3064). The pane reads modifiers with GetKeyState, which a
# posted or sent message cannot fake across processes (a real key press would
# need the input desktop). The cap is pinned by `Screen: selectLine max_rows
# bounds a 1 MB unbroken line` in the none lane.
#
# Runs on a BACKGROUND desktop (test/win32/lib/TestDesktop.ps1) - it never
# takes the user's foreground, asserted at the end rather than assumed.
#
# -NegativeControl asserts the pre-T3064 shape (the long line costs MORE than
# 3x the control + 2 ms) and MUST fail on a fixed build.
#
# Only touches ghoztty processes running from this repo's zig-out*.
#   powershell -NoProfile -File test\win32\link-hover-cost.ps1
#   powershell -NoProfile -File test\win32\link-hover-cost.ps1 -Exe zig-out-t3226base\bin\ghoztty.exe
param([string]$Exe, [switch]$NegativeControl, [switch]$Interactive,
    [int]$LineBytes = 1048576, [int]$ControlMoves = 60, [int]$LongMoves = 40)

# T351: the shared reset/kill helpers (Stop-RepoGhoztty). Dot-sourced HERE, ahead
# of any isolation setup, because it drops an inherited $GHOZTTY_IPC_SOCKET - a
# test never wants the caller pane's endpoint.
. (Join-Path $PSScriptRoot 'lib\CleanSlate.ps1')
$ErrorActionPreference = 'Stop'
$repo = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
if (-not $Exe) { $Exe = Join-Path $repo 'zig-out\bin\ghoztty.exe' }
if (-not [System.IO.Path]::IsPathRooted($Exe)) { $Exe = Join-Path $repo $Exe }

. (Join-Path $PSScriptRoot 'lib\TestDesktop.ps1')
. (Join-Path $PSScriptRoot 'lib\TestScore.ps1')
. (Join-Path $PSScriptRoot 'lib\BuildMode.ps1')
[void](Assert-GhozttyIsolatedBuild -Exe $Exe)

# Isolate the IPC endpoint: inherited by the app through CreateProcessW and by
# every `& $Exe +...` below, so this run cannot drive the user's terminal.
$env:GHOZTTY_PIPE_SUFFIX = "-hovercost$PID"
$errlog = Join-Path $env:TEMP 'ghoztty-hovercost-stderr.log'
Remove-Item $errlog -ErrorAction SilentlyContinue
$work = Join-Path $env:TEMP "ghoztty-hovercost-$PID"
New-Item -ItemType Directory -Force -Path $work | Out-Null

$script:pass = 0
$script:fail = 0
function Assert([bool]$cond, [string]$label) {
    if ($cond) { $script:pass++; Write-Host "PASS  $label" }
    else { $script:fail++; Write-Host "FAIL  $label" -ForegroundColor Red }
}

# Type one cmd.exe command into the pane through --keys-file (a positional is
# parsed for key notation, and a path is full of backslashes).
function Send-Command([string]$text) {
    $keys = Join-Path $work 'keys.txt'
    [System.IO.File]::WriteAllText($keys, $text, (New-Object System.Text.UTF8Encoding($false)))
    & $Exe +send-keys --target=$script:pane "--keys-file=$keys" Enter | Out-Null
}

# The longest logical line among the pane's last few, in characters. +read
# joins soft-wrapped rows back into one line, so a 1 MB line that really sits
# in the grid (and in scrollback) reads back as ONE line of 1 MB.
function Get-LongestTailLine {
    $out = (& $Exe +read --name=$script:pane --lines=4 | Out-String)
    $max = 0
    foreach ($l in ($out -split "`r?`n")) { if ($l.TrimEnd().Length -gt $max) { $max = $l.TrimEnd().Length } }
    return $max
}

# Send $Count WM_MOUSEMOVEs to the pane, alternating between two points on
# the middle row, and time each round trip. The first $Warm are discarded
# (first-touch allocations, the TrackMouseEvent arm).
function Measure-Moves([IntPtr]$Surface, [int]$Count, [int]$Warm = 4) {
    $r = Get-TestWindowRect -Window $Surface -Client
    $y = [int]($r.Height / 2)
    $xa = [int]($r.Width / 3)
    $xb = $xa + 40   # 40 px: at least two cells at any font size this runs with
    $td = Resolve-TestDesktop $null
    $samples = New-Object System.Collections.Generic.List[double]
    $failed = 0
    $sw = New-Object System.Diagnostics.Stopwatch
    for ($i = 0; $i -lt ($Count + $Warm); $i++) {
        $x = if ($i % 2 -eq 0) { $xa } else { $xb }
        $lp = [IntPtr](($y -shl 16) -bor $x)
        $sw.Restart()
        $res = $td.MessageResult($Surface, [uint32]0x0200, [IntPtr]::Zero, $lp)
        $sw.Stop()
        if ($res -eq [long]::MinValue) { $failed++; continue }
        if ($i -ge $Warm) { $samples.Add($sw.Elapsed.TotalMilliseconds) }
    }
    $sorted = @($samples | Sort-Object)
    $n = $sorted.Count
    $median = if ($n -gt 0) { $sorted[[int][Math]::Floor($n / 2)] } else { -1 }
    $p90 = if ($n -gt 0) { $sorted[[Math]::Min($n - 1, [int][Math]::Floor($n * 0.9))] } else { -1 }
    $max = if ($n -gt 0) { $sorted[$n - 1] } else { -1 }
    return [pscustomobject]@{ N = $n; Failed = $failed; MedianMs = $median; P90Ms = $p90; MaxMs = $max }
}

function Format-Cost($m) {
    return ('n={0} median_ms={1:N3} p90_ms={2:N3} max_ms={3:N3} failed={4}' -f $m.N, $m.MedianMs, $m.P90Ms, $m.MaxMs, $m.Failed)
}

# One unbroken line: base64-ish characters, no spaces, no newline - the shape
# of minified JSON or an inline base64 blob. Built once per run.
$lineFile = Join-Path $work 'oneline.txt'
$alphabet = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/'
$sb = New-Object System.Text.StringBuilder $LineBytes
while ($sb.Length -lt $LineBytes) { [void]$sb.Append($alphabet) }
$sb.Length = $LineBytes
[System.IO.File]::WriteAllText($lineFile, $sb.ToString(), (New-Object System.Text.UTF8Encoding($false)))
$sb = $null

[void](Stop-RepoGhoztty -Exe $Exe -AppOnly -SettleMs 800)
Start-TestForegroundWatch
$td = New-TestDesktop -Interactive:$Interactive
$app = $null
$launched = @()

try {
    if ($NegativeControl) {
        Write-Host "NEGATIVE CONTROL: section A asserts the pre-T3064 cost (the long line costs more than the control) - this run MUST fail"
    }
    # persistence off so no previous manifest is restored over the one pane.
    # scrollback-limit 200 MB: the default 10 MB of page memory does not hold
    # a 1 MB line at ~80 columns (~13k rows), and a line trimmed at the top is
    # not the line this measures.
    $app = Start-OnTestDesktop -Exe $Exe -StdErr $errlog -Arguments @(
        '--session-persistence=false',
        '--scrollback-limit=200000000'
    )
    $launched += $app.Pid
    $script:top = Wait-TestWindow -ProcessId $app.Pid -Class 'GhozttyWindow'
    if ($app.Process -and $app.Process.HasExited) {
        Write-TestAssertedNothing -Reason 'GUI died at launch'
    }
    if ($script:top -eq [IntPtr]::Zero) {
        Write-TestAssertedNothing -Reason 'top-level window never appeared'
    }
    Assert (-not (Test-TestDesktopLeak -ProcessId $app.Pid)) 'window is NOT enumerable on the interactive desktop'

    $lj = & $Exe +list --json | ConvertFrom-Json
    $splits = $lj.data.windows[0].tabs[0].splits
    $script:pane = if ($splits.type -eq 'leaf') { $splits.terminal.name } else { $splits.left.terminal.name }
    if ([string]::IsNullOrEmpty($script:pane)) {
        Write-TestAssertedNothing -Reason 'no pane name in +list --json'
    }
    $surface = Get-TestChildWindow -Window $script:top -Class 'GhozttyTerminal'
    if ($surface -eq [IntPtr]::Zero) {
        Write-TestAssertedNothing -Reason 'no GhozttyTerminal child window'
    }

    # --- C: control - a screen of short lines -----------------------------
    # Every row a short line, so the pointer's row is short whatever row the
    # middle of the pane lands on.
    # `cls &` in the same command line: cmd runs them in order, so nothing
    # has to wait for the clear before the fill is typed.
    Send-Command 'cls & for /l %i in (1,1,80) do @echo short line %i'
    $filled = $false
    $deadline = (Get-Date).AddSeconds(30)
    while (-not $filled -and (Get-Date) -lt $deadline) {
        Start-Sleep -Milliseconds 250
        $filled = (& $Exe +read --name=$script:pane --lines=4 | Out-String).Contains('short line 80')
    }
    if (-not $filled) {
        Write-TestAssertedNothing -Reason 'the short-line fill never reached the pane'
    }
    $ctl = Measure-Moves -Surface $surface -Count $ControlMoves
    Write-Host "  control (short lines): $(Format-Cost $ctl)"
    Assert ($ctl.Failed -eq 0 -and $ctl.N -eq $ControlMoves) "C: every control move was handled ($($ctl.N) of $ControlMoves)"

    # --- T: transport - one 1 MB logical line in the pane -----------------
    Send-Command "cls & type `"$lineFile`""
    $longest = 0
    $deadline = (Get-Date).AddSeconds(90)
    while ((Get-Date) -lt $deadline) {
        Start-Sleep -Seconds 2
        $longest = Get-LongestTailLine
        if ($longest -ge $LineBytes) { break }
    }
    Write-Host "  longest logical line in the pane's tail: $longest chars"
    Assert ($longest -ge $LineBytes) "T: the pane holds one unbroken logical line of >= $LineBytes chars ($longest)"

    # --- A: the 1 MB line costs no more than the control ------------------
    $long = Measure-Moves -Surface $surface -Count $LongMoves
    Write-Host "  over the 1 MB line:    $(Format-Cost $long)"
    $bound = [Math]::Max(3 * $ctl.MedianMs, $ctl.MedianMs + 2.0)
    $extra = $long.MedianMs - $ctl.MedianMs
    Write-Host ('  HOVER COST line_bytes={0} control_median_ms={1:N3} long_median_ms={2:N3} extra_ms={3:N3} bound_ms={4:N3} exe={5}' -f `
        $LineBytes, $ctl.MedianMs, $long.MedianMs, $extra, $bound, $Exe)
    Assert ($long.Failed -eq 0 -and $long.N -eq $LongMoves) "A: every move over the long line was handled ($($long.N) of $LongMoves)"
    if ($NegativeControl) {
        Assert ($long.MedianMs -gt $bound) ('A (negative): the long line costs more than the bound ({0:N3} > {1:N3} ms)' -f $long.MedianMs, $bound)
    } else {
        Assert ($long.MedianMs -le $bound) ('A: a move over the 1 MB line costs no more than the control allows ({0:N3} <= {1:N3} ms)' -f $long.MedianMs, $bound)
    }

    Assert (-not ($app.Process -and $app.Process.HasExited)) 'no crash'
    Complete-TestBody  # T1039: the run reached the end of its body
} finally {
    if ($app -and $app.Pid) { Stop-Process -Id $app.Pid -Force -ErrorAction SilentlyContinue }
    Remove-TestDesktop
    [void](Stop-RepoGhoztty -Exe $Exe -AppOnly -SettleMs 800)
    Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue
}

$fgSeen = @(Stop-TestForegroundWatch)
if (-not $Interactive -and $env:GHOZTTY_TEST_INTERACTIVE -ne '1') {
    Assert ($fgSeen.Count -gt 0) 'the foreground watcher actually sampled (negative control)'
    $leaked = @($launched | Where-Object { $fgSeen -contains $_ })
    Assert ($leaked.Count -eq 0) 'no test-desktop app ever became foreground on the interactive desktop'
}

# --- stamp (T783) ----------------------------------------------------------
# A clean green run of the default build records the covered files so
# scripts\guard-due.ps1 can answer "has anyone run this harness against the
# code as it now stands?". A run against another exe (the pre-T3064 base)
# says nothing about this tree, so it never stamps.
$defaultExe = Join-Path $repo 'zig-out\bin\ghoztty.exe'
if ($script:fail -eq 0 -and -not $NegativeControl -and ((Resolve-Path $Exe).Path -ieq (Resolve-Path $defaultExe).Path)) {
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $repo 'scripts\guard-due.ps1') `
        update -Guard link-hover-cost -Repo $repo 2>&1 | ForEach-Object { Write-Host "  $_" }
}

Write-Host ''
Write-TestVerdict -Pass $script:pass -Fail $script:fail
