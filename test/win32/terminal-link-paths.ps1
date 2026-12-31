# T757 acceptance: a Windows path printed into a pane is a LINK.
#
# The fix is one shared-core regex (`src/config/url.zig`), asserted
# exhaustively in the `none` lane. What that lane cannot answer is whether the
# terminal surface on this box actually finds a Windows path in its own screen
# contents and treats it as a link, which is the thing the user complained
# about. This script asks the running app.
#
# THE ORACLE is a ctrl+RIGHT-click, which SELECTS rather than opens. A
# right-press with the default `right-click-action = context-menu` runs
# `linkAtPos` and, when it finds a link, selects exactly that link (else the
# plain word) before showing the menu - so the selection it leaves behind is
# the terminal's own answer to "what link is here", readable through ctrl+c
# and the clipboard. Nothing is launched, which a left-click would do.
#
# Keep Ctrl as a compatibility check. T4677 also exercises unmodified clicks
# and drag selection against the Debug shell recorder.
#
# Column 0 is what makes the answer unambiguous. `:` is a word boundary
# (Config.SelectionWordChars) and `\`, `/` and `.` are not, so clicking the
# `Q` of `Q:\Users\...`:
#
#   * with link detection  -> the whole path, `Q:\Users\David\clip.mp4`
#   * without it (word)    -> the single character `Q`
#
# Those cannot be confused, and section C is the control that proves the
# difference is link detection and not a fat word: the same click at the same
# column on `Z: not a path here` must come back as the lone `Z`.
#
# UNC (`\\server\share\a.txt`) is deliberately NOT probed here. It carries no
# word-boundary character, so word-select and link-select return the same
# string and the assertion would pass on a build with no Windows branch at
# all. It is covered by `test "url regex"` in the none lane.
#
# Runs on a BACKGROUND desktop (test/win32/lib/TestDesktop.ps1) - it never
# takes the user's foreground, asserted at the end rather than assumed.
#
# -NegativeControl flips section A to assert the path is NOT selected whole,
# and MUST fail.
#
# Only touches ghoztty processes running from this repo's zig-out.
#   powershell -NoProfile -File test\win32\terminal-link-paths.ps1
param([string]$Exe, [switch]$NegativeControl, [switch]$Interactive)

# T351: the shared reset/kill helpers (Stop-RepoGhoztty). Dot-sourced HERE, ahead
# of any isolation setup, because it drops an inherited $GHOZTTY_IPC_SOCKET - a
# test never wants the caller pane's endpoint.
. (Join-Path $PSScriptRoot 'lib\CleanSlate.ps1')
$ErrorActionPreference = 'Stop'
$repo = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
if (-not $Exe) { $Exe = Join-Path $repo 'zig-out\bin\ghoztty.exe' }

. (Join-Path $PSScriptRoot 'lib\TestDesktop.ps1')
. (Join-Path $PSScriptRoot 'lib\PaneCapture.ps1')
. (Join-Path $PSScriptRoot 'lib\TestScore.ps1')
. (Join-Path $PSScriptRoot 'lib\BuildMode.ps1')
[void](Assert-GhozttyIsolatedBuild -Exe $Exe)
if ((Get-GhozttyBuildMode -Exe $Exe) -ne 'Debug') { throw 'Link clicks require the Debug URL recorder' }
$env:GHOZTTY_TEST_OPEN_URL_LOG = Join-Path $env:TEMP "ghoztty-linkpath-$PID-$([guid]::NewGuid()).log"

# Isolate the IPC endpoint: inherited by the app through CreateProcessW and by
# every `& $Exe +...` below, so this run cannot drive the user's terminal.
$env:GHOZTTY_PIPE_SUFFIX = "-linkpath$PID"
$errlog = Join-Path $env:TEMP 'ghoztty-linkpath-stderr.log'
Remove-Item $errlog -ErrorAction SilentlyContinue

$script:pass = 0
$script:fail = 0
function Assert([bool]$cond, [string]$label) {
    if ($cond) { $script:pass++; Write-Host "PASS  $label" }
    else { $script:fail++; Write-Host "FAIL  $label" -ForegroundColor Red }
}

function Wait-LinkOpen([int]$previous) {
    for ($t = 0; $t -lt 60; $t++) {
        $recorded = @(Get-Content -LiteralPath $env:GHOZTTY_TEST_OPEN_URL_LOG -ErrorAction SilentlyContinue)
        if ($recorded.Count -gt $previous) { break }
        Start-Sleep -Milliseconds 50
    }
    return $recorded
}

# Prove which row is actually under the pointer after a viewport change.
# +read alone sees the tail, even when the terminal is scrolled up.
function Wait-VisibleLink([string]$expected) {
    for ($t = 0; $t -lt 30; $t++) {
        $dx = if ($t % 2) { 4 } else { 30 }
        [void](Send-TestMouse -Window $script:top -Target $surface -X ($pr.Left + $dx) -Y ($pr.Top + $y) -Action move)
        foreach ($bubble in @(Get-TestWindows -ProcessId $app.Pid -Class '*')) {
            if ($bubble.Visible -and $bubble.Class -eq 'Static' -and
                (Get-TestControlText -Control ([IntPtr]$bubble.Hwnd)) -ieq $expected) { return $true }
        }
        Start-Sleep -Milliseconds 100
    }
    return $false
}

function Get-ActiveSurface {
    $h = [IntPtr](Get-TestFocusedWindow -Window $script:top)
    if ($h -eq [IntPtr]::Zero -or (Get-TestWindowClass -Window $h) -ne 'GhozttyTerminal') {
        $h = Get-TestChildWindow -Window $script:top -Class 'GhozttyTerminal'
    }
    return $h
}

# Fill EVERY row of the screen with one line, so a probe row lands on it. `cls`
# first: without it the rows above are whatever the shell's startup printed.
#
# ONE shell command emits all `count` copies (T916). Sending `echo <text>`
# `count` times instead - which is what this did until 2026-09-20 - leaves the
# screen as a repeating THREE-row block (the echoed command line, its output,
# a blank), and only one row in three carries the text. A fixed-pitch walk
# down that screen is an aliasing problem: with `-Rows 8` the probe pitch is
# about 2.1 rows against a 3-row period, and which phase each probe lands on
# depends on where the content happened to stop. That is why T802's section E
# could see nothing but prompt rows over 8 probes, and why the same points
# answered differently across two passes - a probe that finds no selection
# sends `^C` through to the shell, which prints a prompt and scrolls the
# screen under the next one. With every row holding the text, no probe can
# miss and nothing scrolls.
#
# `for /l` is cmd.exe, which is the shell this app launches by default
# (IpcHandlers.zig: `command-shell` orelse "cmd.exe") and the one `cls` above
# already assumes. `@echo` keeps the loop body off the screen. If that default
# ever moves, the transport control below fails loudly rather than quietly
# going back to a striped screen.
#
# The command goes through `--keys-file=`, not as a positional argument, for
# the reason docs/claude/cli.md gives: a positional is checked for key notation and
# then for escape sequences, and `Q:\Users\...` is full of backslashes that
# are not escapes it knows. The first draft of this script sent it as a
# positional and the pane received `Q:UsersDavidclip.mp4` - three assertions
# red against a build whose regex was correct.
function Write-Lines([string]$text, [int]$count = 40, [switch]$Append) {
    if (-not $Append) { & $Exe +send-keys --target=$script:pane "cls" Enter | Out-Null }
    Start-Sleep -Milliseconds 700
    $keys = Join-Path $env:TEMP 'ghoztty-linkpath-keys.txt'
    [System.IO.File]::WriteAllText($keys, "for /l %i in (1,1,$count) do @echo $text",
        (New-Object System.Text.UTF8Encoding($false)))
    & $Exe +send-keys --target=$script:pane "--keys-file=$keys" Enter | Out-Null
    Start-Sleep -Seconds 2
    Remove-Item $keys -ErrorAction SilentlyContinue
    # Transport control: what the pane HOLDS, before anything is asserted
    # about what it selects. Stronger than "the text is in there somewhere" -
    # the fill is only useful if it really filled, so every one of the last
    # four content rows must BE the text.
    $tail = @((& $Exe +read --name=$script:pane --lines=8) -split "`r?`n" |
        ForEach-Object { $_.TrimEnd() } | Where-Object { $_ -ne '' })
    $body = @($tail | Where-Object { $_ -ne $text })
    return ($tail.Count - $body.Count) -ge 4
}

# Fill every row with a DISTINCT marker - `R1`, `R2`, ... - so the row a probe
# lands on is readable from the string it selects. This is what section W
# measures the walk with; every other section wants a uniform screen.
#
# `R<n>` has no word-boundary character in it, so column 0 selects the whole
# marker whether link detection fires or not - which is what makes it an
# honest ruler for the walk rather than a second link assertion.
function Write-NumberedLines([int]$count = 60) {
    & $Exe +send-keys --target=$script:pane "cls" Enter | Out-Null
    Start-Sleep -Milliseconds 700
    $keys = Join-Path $env:TEMP 'ghoztty-linkpath-keys.txt'
    [System.IO.File]::WriteAllText($keys, "for /l %i in (1,1,$count) do @echo R%i",
        (New-Object System.Text.UTF8Encoding($false)))
    & $Exe +send-keys --target=$script:pane "--keys-file=$keys" Enter | Out-Null
    Start-Sleep -Seconds 2
    Remove-Item $keys -ErrorAction SilentlyContinue
    $tail = (& $Exe +read --name=$script:pane --lines=4 | Out-String)
    return $tail.Contains("R$count")
}

# Right-click column 0 of some row and return what the terminal selected.
#
# A right-press is what the core answers with `linkAtPos` -> `setSelection`,
# falling back to `selectWord` (Surface.zig, right_click_action =
# context-menu), so the selection it leaves behind IS the link the terminal
# found - or the plain word, when it found none.
#
# The obvious gesture, a double-click, is asserted separately in sections D
# and E rather than used as this script's oracle. It reaches link detection
# too (with no modifier at all), but it USED to hand back the plain word: the
# button-up re-entered the core as a zero-distance drag and re-selected the
# word under the pointer, which is T802. Keeping the T757 oracle on the
# right-press keeps sections 0-C a verdict on the REGEX rather than on that.
#
# The row is probed rather than computed: mapping a row index to a client y
# needs the cell height, which nothing reports - so walk down the pane until
# one of the repeated lines answers. Bounded, and every answer is recorded so
# a caller can assert on the whole SET, not just on the one it hoped for.
function Get-Column0Selections([int]$Rows = 12) {
    $surface = Get-ActiveSurface
    $pr = Get-TestWindowRect -Window $surface -Client
    # x: a few pixels in from the pane's left edge is inside cell column 0 for
    # any cell width the font can produce at any of our scale factors.
    $x = $pr.Left + 4
    $seen = @()
    $script:lastWalk = @()
    for ($i = 1; $i -le $Rows; $i++) {
        $y = [int]($pr.Top + ($pr.Bottom - $pr.Top) * $i / ($Rows + 2))
        Set-Clipboard -Value 'T757_CLIP_SENTINEL'
        [void](Send-TestMouse -Window $script:top -Target $surface -X $x -Y $y `
            -Button right -Action down -Modifiers ctrl)
        Start-Sleep -Milliseconds 400
        # The menu's modal loop owns the GUI thread until it is cancelled, and
        # WM_CANCELMODE ends it without a keystroke (a key would risk
        # selection-clear-on-typing eating the very selection being measured).
        [void](Invoke-TestMessage -Window $surface -Message 0x001F)
        Start-Sleep -Milliseconds 250
        [void](Send-TestKeys -Window $script:top -Target $surface -Key C -Modifiers ctrl)
        Start-Sleep -Milliseconds 450
        $clip = (Get-Clipboard -Raw -ErrorAction SilentlyContinue) -join ''
        if ($null -eq $clip) { $clip = '' }
        $clip = $clip.TrimEnd("`r", "`n")
        $script:lastWalk += $clip
        if ($clip -ne 'T757_CLIP_SENTINEL' -and $clip -ne '') { $seen += $clip }
    }
    return , @($seen | Select-Object -Unique)
}

<#
Did the walk that just ran actually reach a content row on EVERY probe?

`$script:lastWalk` is the raw per-probe answer, before the de-duplication the
walks return - so a probe that found nothing is visible here as the sentinel
and a probe that found the wrong row is visible as its text. A probe that
selects nothing is the shape T916 is about: it means the pitch landed on a
blank or a prompt row, the `^C` that follows goes to the shell, and the screen
scrolls under the next probe.
#>
function Assert-WalkLanded([string]$expect, [string]$label) {
    $raw = @($script:lastWalk)
    $hits = @($raw | Where-Object { $_ -eq $expect })
    if ($hits.Count -ne $raw.Count) {
        $odd = @($raw | Where-Object { $_ -ne $expect } | Select-Object -Unique)
        Write-Host "  walk landed $($hits.Count)/$($raw.Count); other answers: $($odd -join ' | ')"
    }
    Assert ($raw.Count -gt 0 -and $hits.Count -eq $raw.Count) $label
}

<#
T802: the same probe driven by the gesture a USER makes - a plain
double-click, no modifier - and read the same way, through ctrl+c.

-Gesture atomic posts the OS's own double-click shape (move, down, up, down,
up in one burst), which is what a mouse delivers.

-Gesture jitter posts the four button messages as four separate calls, and
since Send-TestMouse puts a WM_MOUSEMOVE at the point ahead of every button
message, that lands a pointer event BETWEEN the second press and its release.
That is a trackpad double-tap wobbling inside the clicked cell, and it is the
half of T802 that lives in the shared core (`samePin`) rather than in the
win32 message pump: without the guard, the move alone re-selects the word and
the link selection the press made is gone before the release.

The FIRST release may now open the link. GHOZTTY_TEST_OPEN_URL_LOG is set
before launch so it cannot escape to a browser or the shell.
#>
function Get-Column0DoubleClickSelections {
    param(
        [ValidateSet('atomic', 'jitter')][string]$Gesture = 'atomic',
        [int]$Rows = 12
    )
    $surface = Get-ActiveSurface
    $pr = Get-TestWindowRect -Window $surface -Client
    $x = $pr.Left + 4
    $seen = @()
    $script:lastWalk = @()
    for ($i = 1; $i -le $Rows; $i++) {
        $y = [int]($pr.Top + ($pr.Bottom - $pr.Top) * $i / ($Rows + 2))
        Set-Clipboard -Value 'T802_CLIP_SENTINEL'
        if ($Gesture -eq 'atomic') {
            [void](Send-TestMouse -Window $script:top -Target $surface -X $x -Y $y `
                -Action doubleclick)
        } else {
            foreach ($act in @('down', 'up', 'down', 'up')) {
                [void](Send-TestMouse -Window $script:top -Target $surface -X $x -Y $y `
                    -Action $act)
            }
        }
        Start-Sleep -Milliseconds 300
        [void](Send-TestKeys -Window $script:top -Target $surface -Key C -Modifiers ctrl)
        Start-Sleep -Milliseconds 450
        $clip = (Get-Clipboard -Raw -ErrorAction SilentlyContinue) -join ''
        if ($null -eq $clip) { $clip = '' }
        $clip = $clip.TrimEnd("`r", "`n")
        $script:lastWalk += $clip
        if ($clip -ne 'T802_CLIP_SENTINEL' -and $clip -ne '') { $seen += $clip }
    }
    return , @($seen | Select-Object -Unique)
}

# The clipboard belongs to the window station, not the test desktop.
Add-Type -AssemblyName System.Windows.Forms
$savedClip = [System.Windows.Forms.Clipboard]::GetDataObject()
[void](Stop-RepoGhoztty -Exe $Exe -AppOnly -SettleMs 800)
Start-TestForegroundWatch
$td = New-TestDesktop -Interactive:$Interactive
$app = $null
$launched = @()

try {
    # persistence: --session-persistence=false so a previous run's manifest is
    # never restored over the single pane this script measures.
    # click-repeat-interval: the D/E double-clicks are POSTED, and four
    # marshalled posts can straddle the 500ms default well enough that the
    # second press counts as a fresh single click - which would fail sections
    # D/E for a timing reason that has nothing to do with what they assert.
    # The interval is the only thing widened; the gesture and the selection
    # logic under test are untouched by it.
    $app = Start-OnTestDesktop -Exe $Exe -StdErr $errlog -Arguments @(
        '--session-persistence=false',
        '--macos-window-mode=single',
        '--click-repeat-interval=3000'
    )
    $launched += $app.Pid
    Start-Sleep -Seconds 3
    if ($app.Process -and $app.Process.HasExited) {
        Write-TestAssertedNothing -Reason 'GUI died at launch'
    }
    $script:top = Wait-TestWindow -ProcessId $app.Pid -Class 'GhozttyWindow'
    if ($script:top -eq [IntPtr]::Zero) {
        Write-TestAssertedNothing -Reason 'top-level window never appeared'
    }
    Assert (-not (Test-TestDesktopLeak -ProcessId $app.Pid)) 'window is NOT enumerable on the interactive desktop'

    Focus-TestWindow -Window $script:top | Out-Null
    Start-Sleep -Milliseconds 600

    $lj = & $Exe +list --json | ConvertFrom-Json
    $splits = $lj.data.windows[0].tabs[0].splits
    $script:pane = if ($splits.type -eq 'leaf') { $splits.terminal.name } else { $splits.left.terminal.name }
    if ([string]::IsNullOrEmpty($script:pane)) {
        Write-TestAssertedNothing -Reason 'no pane name in +list --json'
    }

    # --- W: the walk really walks (T916) --------------------------------------
    # Every section below reads a SET of selections gathered by walking twelve
    # points down the pane, and every one of them is worthless if those twelve
    # points are really one row sampled twelve times. Nothing said otherwise
    # until now: the screens those sections probe hold the same string on every
    # content row, so a walk that had collapsed to one row would return exactly
    # what a healthy one returns.
    #
    # So measure it against a ruler. With `R1`..`R60` on the screen, one marker
    # per row, the walk's own answers say which rows it reached: they must be
    # many, in top-to-bottom order, and evenly spaced - which is the definition
    # of "probe i lands on row i".
    if (-not (Write-NumberedLines)) {
        Write-TestAssertedNothing -Reason 'the numbered fill never reached the pane'
    }
    [void](Get-Column0Selections)
    $walk = @($script:lastWalk)
    Write-Host "  walk ruler: $($walk -join ' ')"
    $nums = @($walk | ForEach-Object { if ($_ -match '^R(\d+)$') { [int]$Matches[1] } else { -1 } })
    Assert (@($nums | Where-Object { $_ -lt 0 }).Count -eq 0) `
        'W: every probe in the walk landed on a content row'
    Assert (@($nums | Select-Object -Unique).Count -ge 8) `
        'W: the walk reached at least 8 distinct rows (not one row sampled 12 times)'
    $descending = $false
    $steps = @()
    for ($i = 1; $i -lt $nums.Count; $i++) {
        if ($nums[$i] -lt $nums[$i - 1]) { $descending = $true }
        $steps += ($nums[$i] - $nums[$i - 1])
    }
    Assert (-not $descending) 'W: the walk runs top to bottom, never backwards'
    # An even pitch is what makes probe i a POSITION rather than a lucky hit.
    # The pitch is not a whole number of rows (twelve probes over fourteen
    # fourteenths of a pane about twenty-one rows tall is ~1.5), so consecutive
    # steps alternate between one row and two and the odd rounding repeat is
    # honest. What cannot happen on a healthy walk is a JUMP: a probe that
    # clamped, or a screen that scrolled under the walk, shows up as a step
    # bigger than two, and a walk that collapsed shows up as no traversal at
    # all.
    $maxStep = if ($steps.Count -gt 0) { ($steps | Measure-Object -Maximum).Maximum } else { 99 }
    $travel = $nums[$nums.Count - 1] - $nums[0]
    Write-Host "  walk row steps: $($steps -join ',') (max $maxStep, travelled $travel rows)"
    Assert ($maxStep -le 2) 'W: no probe jumped rows - the walk never clamps or scrolls under itself'
    Assert ($travel -ge 10) 'W: the walk traverses the pane, top row to bottom row'

    # --- 0: positive control - a plain URL selects whole ----------------------
    # If this fails, nothing below is a verdict on T757: it means link
    # detection itself is not reaching this build.
    $ctl = 'https://example.com/a'
    Assert (Write-Lines $ctl) "0: transport control - the pane really holds $ctl"
    $sel0 = Get-Column0Selections
    Write-Host "  column-0 selections seen: $($sel0 -join ' | ')"
    if (-not ($sel0 -contains $ctl)) {
        Write-Host 'ABORT: the link path does not select a plain URL whole -'
        Write-Host '       link detection is not reaching this build, so nothing below is a T757 verdict.'
    }
    Assert ($sel0 -contains $ctl) '0: positive control - ctrl+right-click selects a whole URL'
    Assert-WalkLanded $ctl '0: every probed row answered with the URL'

    # --- A: a backslash drive path selects whole ------------------------------
    $pathA = 'Q:\Users\David\clip.mp4'
    Assert (Write-Lines $pathA) "A: transport control - the pane really holds $pathA"
    $selA = Get-Column0Selections
    Write-Host "  column-0 selections seen: $($selA -join ' | ')"
    $wholeA = $selA -contains $pathA
    if ($NegativeControl) {
        Write-Host 'NEGATIVE CONTROL: asserting the drive path is NOT selected whole - this run MUST fail'
        Assert (-not $wholeA) "NEGATIVE CONTROL: $pathA is not link-selected"
    } else {
        Assert $wholeA "A: ctrl+right-click on column 0 selects the whole drive path ($pathA)"
    }
    # The un-linked answer must not ALSO be present from the same rows: it
    # would mean some rows detect the link and some do not.
    Assert (-not ($selA -contains 'Q')) 'A: no probed row fell back to the bare drive letter'
    if (-not $NegativeControl) { Assert-WalkLanded $pathA 'A: every probed row answered with the drive path' }

    # --- B: a drive path spelled with forward slashes -------------------------
    $pathB = 'R:/tools/run.bat'
    Assert (Write-Lines $pathB) "B: transport control - the pane really holds $pathB"
    $selB = Get-Column0Selections
    Write-Host "  column-0 selections seen: $($selB -join ' | ')"
    Assert ($selB -contains $pathB) "B: forward-slash drive path selects whole ($pathB)"
    Assert-WalkLanded $pathB 'B: every probed row answered with the drive path'

    # --- C: control - the same click on prose is a WORD, not a path -----------
    # Without this, A and B would pass on a build where a double-click simply
    # grabbed the whole non-boundary run.
    Assert (Write-Lines 'Z: not a path here') 'C: transport control - the pane really holds the prose line'
    $selC = Get-Column0Selections
    Write-Host "  column-0 selections seen: $($selC -join ' | ')"
    Assert ($selC -contains 'Z') 'C: control - column 0 of prose selects the single word'
    Assert (-not ($selC -contains 'Z: not a path here')) 'C: control - prose with a colon is not treated as a path'
    Assert-WalkLanded 'Z' 'C: every probed row answered with the bare word'

    $surface = Get-ActiveSurface
    $pr = Get-TestWindowRect -Window $surface -Client
    $y = [int]($pr.Height / 3)
    # Synchronous button messages: the negative assertion only runs after the
    # pane has processed the release, not merely after it was queued.
    $lp = [IntPtr](($y -shl 16) -bor 4)
    $down = Invoke-TestMessage -Window $surface -Message 0x201 -WParam ([IntPtr]1) -LParam $lp
    $up = Invoke-TestMessage -Window $surface -Message 0x202 -LParam $lp
    Assert ($down -ne [long]::MinValue -and $up -ne [long]::MinValue -and -not (Test-Path $env:GHOZTTY_TEST_OPEN_URL_LOG)) 'T4677: ordinary prose did not launch anything'

    # T4677: a quick click arrives with no preceding WM_MOUSEMOVE. Hover state
    # from a different row (or no hover at all) must not choose the destination.
    $target = 'http://127.0.0.1:1/first'
    Assert (Write-Lines "$target,") 'T4677: shell printed the URL followed by punctuation'
    $first = (Invoke-GhozttyIpc -Action workspaces -Arguments @('--op=state')).data.active
    if (-not $first) { throw 'Cannot identify the first workspace' }
    foreach ($name in 't4677-away', $first) {
        $r = Invoke-GhozttyIpc -Action new-window -Arguments @("--target=$name", '--focus')
        $ws = Invoke-GhozttyIpc -Action workspaces -Arguments @('--op=state')
        Assert ($r.success -and $ws.data.mode -eq 'single' -and $ws.data.active -eq $name) "T4677: workspace $name is on show"
    }
    # The controller changes before ConPTY finishes repainting. Keep the
    # ORIGINAL child HWND; never click a fallback child or prime hover here.
    # Short, hard-ended fixture lines map one-to-one to rows at the live tail.
    $ready = $false
    $deadline = (Get-Date).AddSeconds(8)
    do {
        $ws = Invoke-GhozttyIpc -Action workspaces -Arguments @('--op=state')
        $desk = $ws.data.workspaces | Where-Object { $_.name -eq $first }
        $rows = [int]$desk.rows
        if ($ws.data.active -eq $first -and $rows -gt 5 -and -not $desk.desk_fade.on -and $desk.cols -gt $target.Length) {
            $pr = Get-TestWindowRect -Window $surface -Client
            $y = [int]($pr.Height / 3)
            $row = [int][math]::Floor($rows / 3)
            $grid = @(& $Exe +read --name=$script:pane "--lines=$rows")
            # Check both neighbours too: pixel padding can shift the row by one.
            $ready = $pr.Height -gt 0 -and $grid.Count -eq $rows -and
                $grid[$row - 1].TrimEnd() -ceq "$target," -and $grid[$row].TrimEnd() -ceq "$target," -and
                $grid[$row + 1].TrimEnd() -ceq "$target," -and (Get-TestFocusedWindow -Window $script:top) -eq $surface
            if ($ready) { break }
        }
        Start-Sleep -Milliseconds 50
    } while ((Get-Date) -lt $deadline)
    if (-not $ready) { throw 'T4677: original terminal did not regain focus with the link in the clicked row' }
    $lp = [IntPtr](($y -shl 16) -bor 4)
    [void](Send-TestRawMessagePair -Window $surface -Message1 0x201 -WParam1 ([IntPtr]1) -LParam1 $lp -Message2 0x202 -LParam2 $lp)
    $hits = @()
    foreach ($n in 1,2) {
        $before = $hits.Count
        if ($n -eq 2) {
            [void](Send-TestMouse -Window $script:top -Target $surface -X ($pr.Left + 4) -Y ($pr.Top + $y + 45) -Modifiers ctrl)
        }
        $hits = @(Wait-LinkOpen $before)
        Assert ($hits.Count -eq ($before + 1) -and $hits[$before] -ceq $target) "T4677: click $n (plain then Ctrl) opens exactly once without the comma"
    }
    Set-Clipboard -Value 'T4677 sentinel'
    $row = $pr.Top + $y + 90
    foreach ($act in 'down','move','up') {
        $dx = if ($act -eq 'down') { 4 } else { 125 }
        [void](Send-TestMouse -Window $script:top -Target $surface -X ($pr.Left + $dx) -Y $row -Action $act)
    }
    [void](Send-TestKeys -Window $script:top -Target $surface -Key C -Modifiers ctrl)
    for ($t = 0; $t -lt 60; $t++) {
        $clip = Get-Clipboard -Raw -ErrorAction SilentlyContinue
        if ($clip -and $clip.TrimEnd() -ne 'T4677 sentinel') { break }
        Start-Sleep -Milliseconds 50
    }
    Assert ($clip -cmatch '^http' -and $target.StartsWith($clip) -and $clip.Length -lt $target.Length) 'T4677: dragging on a URL selects only the dragged text'
    $after = @(Get-Content -LiteralPath $env:GHOZTTY_TEST_OPEN_URL_LOG -ErrorAction SilentlyContinue)
    Assert ($after.Count -eq $hits.Count) 'T4677: dragging on a URL never launches it'

    # --- D/E: T802 - the user's own gesture, a plain double-click ------------
    # The regression signature is exact: `:` is a word boundary, so a build
    # that lets the release (D) or a mid-gesture pointer event (E) recompute
    # the selection hands back `https` instead of the whole URL.
    Assert (Write-Lines $ctl) "D: transport control - the pane really holds $ctl"

    $selD = Get-Column0DoubleClickSelections -Gesture atomic -Rows 8
    Write-Host "  double-click selections seen: $($selD -join ' | ')"
    Assert ($selD -contains $ctl) "D: a plain double-click selects the whole URL ($ctl)"
    Assert (-not ($selD -contains 'https')) 'D: no probed row came back with the bare word https'
    Assert-WalkLanded $ctl 'D: every probed row answered with the URL'

    # E asserted SHAPE rather than one exact string between T802 and T916,
    # because "row i held the URL" was not stable across two passes: on the
    # striped screen the old fill produced, a probe could land on a prompt or a
    # blank row, and a ctrl+c with no selection falls through to the shell,
    # which prints a prompt and scrolls the screen under the next probe. The
    # fill now puts the URL on every row and section W proves the walk reaches
    # them, so the exact string is assertable again - which is what the jitter
    # arm was always meant to say.
    $selE = Get-Column0DoubleClickSelections -Gesture jitter -Rows 8
    Write-Host "  double-click (jitter) selections seen: $($selE -join ' | ')"
    Assert ($selE -contains $ctl) "E: a double-click that wobbles inside the cell still selects the whole URL ($ctl)"
    Assert-WalkLanded $ctl 'E: every probed row answered with the URL'
    Assert (-not ($selE -contains 'https')) 'E: no probed row came back with the bare word https'
    Assert (-not ($selE -contains 'C')) 'E: no probed row came back with a bare drive letter'

    # --- F: the same gesture on a Windows path -------------------------------
    Assert (Write-Lines $pathA) "F: transport control - the pane really holds $pathA"
    $selF = Get-Column0DoubleClickSelections -Gesture atomic -Rows 8
    Write-Host "  double-click selections seen: $($selF -join ' | ')"
    Assert ($selF -contains $pathA) "F: a plain double-click selects the whole drive path ($pathA)"
    Assert (-not ($selF -contains 'Q')) 'F: no probed row fell back to the bare drive letter'
    Assert-WalkLanded $pathA 'F: every probed row answered with the drive path'

    # The same point sees a local document in history, not the URL now at
    # the bottom of the screen. This catches a hit test against active rows
    # instead of viewport rows. The file is inert even without an association.
    $doc = Join-Path $repo 'CLAUDE.md'
    Assert (Write-Lines $doc 80) 'T4677: shell printed a real local document path'
    $before = @(Get-Content $env:GHOZTTY_TEST_OPEN_URL_LOG -ErrorAction SilentlyContinue)
    [void](Send-TestMouse -Window $script:top -Target $surface -X ($pr.Left + 4) -Y ($pr.Top + $y))
    $opens = @(Wait-LinkOpen $before.Count)
    Assert ($opens.Count -eq ($before.Count + 1) -and $opens[-1] -ieq $doc) 'T4677: plain click opens the local document once'
    Assert (Write-Lines $target 28 -Append) 'T4677: different URL now occupies the bottom of the pane'
    Assert (Wait-VisibleLink $target) 'T4677: pointer sees the URL before scrolling'
    [void](Send-TestMouse -Window $script:top -Target $surface -X ($pr.Left + 4) -Y ($pr.Top + $y) -Action wheel -Delta 1200)
    Assert (Wait-VisibleLink $doc) 'T4677: same row now displays the document in scrollback'
    [void](Send-TestMouse -Window $script:top -Target $surface -X ($pr.Left + 35) -Y ($pr.Top + $y))
    $scrolled = @(Wait-LinkOpen $opens.Count)
    Assert ($scrolled.Count -eq ($opens.Count + 1) -and $scrolled[-1] -ieq $doc) 'T4677: after scrolling, click opens the visible path rather than the URL below it'
    # Resize a screen of soft-wrapped URLs; either half must still point at
    # the whole destination, not just the fragment on the new physical row.
    $long = $target + ('/segment' * 22)
    Assert (Write-Lines $long) 'T4677: long links reached the shell before reflow'
    [void](Set-TestWindowSize -Window $script:top -Width 130 -Grow)
    for ($t = 0; $t -lt 60; $t++) {
        $wide = Get-TestWindowRect -Window $surface -Client
        if ($wide.Width -gt $pr.Width) { break }
        Start-Sleep -Milliseconds 50
    }
    Assert ($wide.Width -gt $pr.Width) 'T4677: the terminal widened and reflowed'
    [void](Send-TestMouse -Window $script:top -Target $surface -X ($wide.Left + 4) -Y ($wide.Top + $y + 25))
    $reflow = @(Wait-LinkOpen $scrolled.Count)
    Assert ($reflow.Count -eq ($scrolled.Count + 1) -and $reflow[-1] -ceq $long) 'T4677: click after resize opens the whole long URL once'
    Assert (-not ($app.Process -and $app.Process.HasExited)) 'no crash'
    Complete-TestBody  # T1039: the run reached the end of its body
} finally {
    try {
        Remove-TestDesktop
        [void](Stop-RepoGhoztty -Exe $Exe -AppOnly -SettleMs 800)
    } finally {
        if ($null -ne $savedClip) { [System.Windows.Forms.Clipboard]::SetDataObject($savedClip, $true) }
        else { [System.Windows.Forms.Clipboard]::Clear() }
    }
}

$fgSeen = @(Stop-TestForegroundWatch)
if (-not $Interactive -and $env:GHOZTTY_TEST_INTERACTIVE -ne '1') {
    Assert ($fgSeen.Count -gt 0) 'the foreground watcher actually sampled (negative control)'
    $leaked = @($launched | Where-Object { $fgSeen -contains $_ })
    Assert ($leaked.Count -eq 0) 'no test-desktop app ever became foreground on the interactive desktop'
}

# --- stamp (T783) ----------------------------------------------------------
# A clean green run records the covered files so scripts\guard-due.ps1 can
# answer "has anyone run this harness against the code as it now stands?".
if ($script:fail -eq 0) {
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $repo 'scripts\guard-due.ps1') `
        update -Guard terminal-link-paths -Repo $repo 2>&1 | ForEach-Object { Write-Host "  $_" }
}

Write-Host ''
Write-TestVerdict -Pass $script:pass -Fail $script:fail
