# T4378 acceptance: a pane sidebar row's icon sits on the middle of its
# title's letters, not above them.
#
# The user's report (win-v1.58.9, "All in one window", ALL WINDOWS 3): a
# window row's icon "drifts upward, sometimes above its title text". Measured,
# it never moved: the text was drawn centred on its whole line box
# (DrawText DT_VCENTER), and Segoe UI's deep descent leaves the letters 1 to 3
# px below that box's middle, while the icon is centred on it. A title with
# tall letters hid it and one without ("gamma") showed it, hence "sometimes".
# The fix lifts a row's text by the font's measured drop
# (pane_sidebar.opticalDrop, unit-tested) so the letters' middle - halfway
# between the capitals' and the lower case's - lands on the icon's middle.
#
# Layout: single-window mode (`macos-window-mode = single`, the user's mode),
# three workspaces titled "HHHH HHH" (capitals only), "xxxx xxx" (lower case
# with no tall letter) and the first window, the sidebar expanded in its
# all-windows outline: one folded window head per workspace.
#
# In the sidebar's own pixels (synchronous WM_PRINTCLIENT), for the two
# probe heads: the icon's ink middle, the capitals' ink middle and the lower
# case's ink middle. The letters' middle - the mean of the two titles' ink
# middles - is within 1 px of the icon's, in every state the report names:
#
#   1. at rest;
#   2. while a workspace is busy (its row sheens);
#   3. after three rounds of switching the shared window between workspaces;
#   4. after the window is resized;
#   5. with the pointer on the capitals row (its count gives way to buttons).
#
# And the icon never moves between states (the "drift" the user saw was the
# title changing, not the icon).
#
# NOT covered: the busy sheen's compositor copy of the row (T2844) - a
# background desktop cannot photograph the composition tree. It is drawn by
# the same painter into an offscreen DC, so it carries the same lift.
#
# Runs on a BACKGROUND desktop (lib\TestDesktop.ps1) and never takes the
# user's foreground - asserted by the foreground watcher, not assumed.
# -NegativeControl sets GHOZTTY_DEBUG_SIDEBAR_NO_TEXT_LIFT=1 (the pre-T4378
# paint) and MUST fail.
#
#   powershell -NoProfile -File test\win32\pane-sidebar-icon-align.ps1
param(
    [string]$Exe = 'D:\git\ghoztty\zig-out\bin\ghoztty.exe',
    [switch]$NegativeControl,
    [switch]$Interactive
)

$ErrorActionPreference = 'Continue'
$script:failures = 0
$script:passes = 0
$tmp = Join-Path $env:TEMP "ghoztty-t4378-$PID"
New-Item -ItemType Directory -Force $tmp | Out-Null

function Assert($name, $cond) {
    if ($cond) { "  PASS $name"; $script:passes++ } else { "  FAIL $name"; $script:failures++ }
}
. (Join-Path $PSScriptRoot 'lib\CleanSlate.ps1')
. (Join-Path $PSScriptRoot 'lib\Isolation.ps1')
[void](Set-GhozttyTestIsolation -Tag 't4378')
. (Join-Path $PSScriptRoot 'lib\TestDesktop.ps1')
. (Join-Path $PSScriptRoot 'lib\ChromeGeometry.ps1')
Add-Type -AssemblyName System.Drawing

$Cli = [System.IO.Path]::ChangeExtension($Exe, '.com')
if (-not (Test-Path $Cli)) { $Cli = $Exe }

function Invoke-AlignCli([string]$CliArgs) {
    cmd /c "`"$Cli`" $CliArgs > `"$tmp\out.txt`" 2> `"$tmp\err.txt`"" | Out-Null
    return $LASTEXITCODE
}
function Get-AlignCliErr { (Get-Content "$tmp\err.txt" -Raw -ErrorAction SilentlyContinue) }
function Px([double]$Dip) { Get-TestChromeDip -Dip $Dip -Scale $script:scale }
function Get-LastLogLine([string]$Pattern) {
    @(Get-Content $script:errlog -ErrorAction SilentlyContinue | Where-Object { $_ -match $Pattern }) | Select-Object -Last 1
}
function Get-AlignSidebar($top) {
    @(Get-TestChildWindows -Window $top -Class 'GhozttyPaneSidebar' | Where-Object Visible) | Select-Object -First 1
}
function Wait-AlignUntil([scriptblock]$Cond, [int]$Ms = 5000) {
    $deadline = (Get-Date).AddMilliseconds($Ms)
    do { if (& $Cond) { return $true }; Start-Sleep -Milliseconds 150 } while ((Get-Date) -lt $deadline)
    return $false
}

# The window heads in the latest outline, top to bottom, each with its
# window icon's center, labelled from the `all-windows groups=` order.
function Get-AlignHeads {
    $line = Get-LastLogLine 'pane sidebar outline '
    $order = Get-LastLogLine 'pane sidebar all-windows groups='
    if (-not $line -or -not $order -or $order -notmatch 'order=(.*)$') { return @() }
    $names = @($Matches[1] -split '\|')
    $heads = @()
    if ($line -match 'heads=(\S*)') {
        foreach ($h in ($Matches[1] -split ';' | Where-Object { $_ })) {
            if ($h -match '^([PWU])(\d+)@(-?\d+),(-?\d+)$') { $heads += , @{ Kind = $Matches[1]; Group = [int]$Matches[2]; Y = [int]$Matches[4]; IX = $null; IY = $null; Name = '' } }
        }
    }
    if ($line -match ' hicon=(\S*)') {
        $k = 0
        foreach ($c in ($Matches[1] -split ';' | Where-Object { $_ })) {
            if ($k -lt $heads.Count -and $c -ne '-') { $xy = $c -split ','; $heads[$k].IX = [int]$xy[0]; $heads[$k].IY = [int]$xy[1] }
            $k++
        }
    }
    # `order=` lists the groups as drawn (no project here, so every head is
    # a window's): the k-th window head from the top is its k-th name.
    $win = @($heads | Where-Object { $_.Kind -eq 'W' } | Sort-Object { $_.Y })
    for ($k = 0; $k -lt $win.Count -and $k -lt $names.Count; $k++) { $win[$k].Name = $names[$k] }
    return @($win | Where-Object { $null -ne $_.IX })
}

# The rows of ink between $x0 and $x1 within the head's band: pixels far
# (> 60 summed channels) from the row's own fill, sampled past the band's
# right end. Returns top, bottom and middle; middle $null when no ink.
function Get-InkBand($bmp, [int]$x0, [int]$x1, [int]$y0, [int]$y1, [int]$bgX) {
    $bg = $bmp.GetPixel([math]::Min($bmp.Width - 1, $bgX), [math]::Max(0, $y0 + 1))
    $top = -1; $bot = -1
    for ($y = [math]::Max(0, $y0); $y -lt [math]::Min($bmp.Height, $y1); $y++) {
        for ($x = [math]::Max(0, $x0); $x -lt [math]::Min($bmp.Width, $x1); $x++) {
            $p = $bmp.GetPixel($x, $y)
            if (([math]::Abs($p.R - $bg.R) + [math]::Abs($p.G - $bg.G) + [math]::Abs($p.B - $bg.B)) -gt 60) {
                if ($top -lt 0) { $top = $y }
                $bot = $y
                break
            }
        }
    }
    $mid = $null
    if ($top -ge 0) { $mid = ($top + $bot) / 2.0 }
    return @{ Top = $top; Bot = $bot; Mid = $mid }
}

# One state's measurement: for the capitals head and the lower-case head,
# the icon's ink middle and the title's. $null when either head is missing.
function Get-AlignState([string]$Label, $top) {
    $script:alignNote = "  (${Label}: not measured)"
    $sb = Get-AlignSidebar $top
    if ($null -eq $sb) { return $null }
    $heads = @(Get-AlignHeads)
    $cap = $heads | Where-Object { $_.Name -eq 'HHHH HHH' } | Select-Object -First 1
    $low = $heads | Where-Object { $_.Name -eq 'xxxx xxx' } | Select-Object -First 1
    if ($null -eq $cap -or $null -eq $low) { $script:alignNote = "  (${Label}: probe heads not in the outline: $(@($heads | ForEach-Object { $_.Name }) -join '|'))"; return $null }
    $shot = Get-TestWindowPixels -Window ([IntPtr]$sb.Hwnd) -Sync -AllowUniform
    if ($null -eq $shot) { $script:alignNote = "  (${Label}: no capture)"; return $null }
    $bmp = $shot.Bitmap
    $half = Px 14
    $iw = Px 8
    $out = @{}
    foreach ($pair in @(@('Cap', $cap), @('Low', $low))) {
        $h = $pair[1]
        $bgX = $h.IX + (Px 150)
        $icon = Get-InkBand $bmp ($h.IX - $iw) ($h.IX + $iw) ($h.Y - $half) ($h.Y + $half) $bgX
        # The title only: from past the icon's gap to short of the count.
        $text = Get-InkBand $bmp ($h.IX + (Px 16)) ($h.IX + (Px 70)) ($h.Y - $half) ($h.Y + $half) $bgX
        $out[$pair[0]] = @{ Icon = $icon; Text = $text; IconY = $h.IY }
    }
    $null = $bmp.Save((Join-Path $tmp "$Label.png"))
    $null = Close-TestWindowPixels -Shot $shot
    $c = $out['Cap']; $l = $out['Low']
    if ($null -eq $c.Icon.Mid -or $null -eq $c.Text.Mid -or $null -eq $l.Icon.Mid -or $null -eq $l.Text.Mid) {
        $script:alignNote = "  (${Label}: an ink band was empty: cap icon=$($c.Icon.Mid) text=$($c.Text.Mid) low icon=$($l.Icon.Mid) text=$($l.Text.Mid))"
        return $null
    }
    # Each row's letters' middle relative to its own icon's middle; the mean
    # of the two is the mixed-case title's.
    $capOff = $c.Text.Mid - $c.Icon.Mid
    $lowOff = $l.Text.Mid - $l.Icon.Mid
    $r = @{
        Label = $Label; CapOff = $capOff; LowOff = $lowOff; Letters = ($capOff + $lowOff) / 2.0
        CapIcon = "$($c.Icon.Top)-$($c.Icon.Bot)"; LowIcon = "$($l.Icon.Top)-$($l.Icon.Bot)"
        CapText = "$($c.Text.Top)-$($c.Text.Bot)"; LowText = "$($l.Text.Top)-$($l.Text.Bot)"
    }
    $script:alignNote = "  (${Label}: caps icon $($r.CapIcon) text $($r.CapText) off $capOff; lower icon $($r.LowIcon) text $($r.LowText) off $lowOff; letters' middle $($r.Letters) px from the icon's)"
    return $r
}

function Assert-Aligned($s, [string]$what) {
    if (-not ($s -is [hashtable]) -or -not ($s.Letters -is [double])) { Assert "${what}: measured" $false; return }
    Assert "${what}: the letters' middle is within 1 px of the icon's ($($s.Letters))" ([math]::Abs($s.Letters) -le 1.0)
}

. (Join-Path $PSScriptRoot 'lib\Transcript.ps1')
$transcript = New-TestTranscript -Name 't4378'

Start-TestForegroundWatch
$td = New-TestDesktop -Interactive:$Interactive
$launched = @()
$script:reachedEnd = $false
$script:scale = 1.0

& {
try {
    [void](Stop-RepoGhoztty -Exe $Exe -AppOnly -SettleMs 500)
    Assert-GhozttyPrivateEndpoint -Exe $Exe
    if ($NegativeControl) {
        "  NEGATIVE CONTROL: GHOZTTY_DEBUG_SIDEBAR_NO_TEXT_LIFT=1 - the pre-T4378 paint; this run MUST fail"
        $env:GHOZTTY_DEBUG_SIDEBAR_NO_TEXT_LIFT = '1'
    } else { Remove-Item env:GHOZTTY_DEBUG_SIDEBAR_NO_TEXT_LIFT -ErrorAction SilentlyContinue }
    # The user's mode: one shared window, every workspace a head in the
    # sidebar's all-windows outline.
    $cfgHome = Join-Path $tmp 'xdg'
    New-Item -ItemType Directory -Force (Join-Path $cfgHome 'ghostty') | Out-Null
    [System.IO.File]::WriteAllText((Join-Path $cfgHome 'ghostty\config'), "macos-window-mode = single`n")
    $env:XDG_CONFIG_HOME = $cfgHome
    $script:errlog = Join-Path $tmp 'app-stderr.log'
    $app = Start-OnTestDesktop -Exe $Exe -StdErr $script:errlog -Arguments @('--session-persistence=false', '--background=#101014', '--macos-pane-header=false')
    $top = Wait-TestWindow -ProcessId $app.Pid -Class 'GhozttyWindow'
    if ($top -eq [IntPtr]::Zero) { "  SETUP FAIL: top window not found"; $script:failures++; return }
    $launched += $script:GhozttyTestDesktopPids
    Assert "window is NOT enumerable on the interactive desktop" (-not (Test-TestDesktopLeak -ProcessId $app.Pid))
    $dpi = Get-TestWindowDpi -Window $top
    if ($dpi -gt 0) { $script:scale = $dpi / 96.0 }
    "  (window dpi $dpi, scale $($script:scale))"
    [void](Set-TestWindowSize -Window $top -Width (Px 1100) -Height (Px 800))
    Start-Sleep -Milliseconds 600  # settle: the resize's layout pass and repaint, which log nothing to wait on

    Assert "setup: workspace HHHH HHH opened ($(Get-AlignCliErr))" ((Invoke-AlignCli "+new-window --target=wcap --name=cap1 --title=`"HHHH HHH`"") -eq 0)
    [void](Wait-AlignUntil { (Invoke-AlignCli '+list') -eq 0 -and (Get-Content "$tmp\out.txt" -Raw) -match 'wcap' })
    Assert "setup: workspace xxxx xxx opened ($(Get-AlignCliErr))" ((Invoke-AlignCli "+new-window --target=wlow --name=low1 --title=`"xxxx xxx`"") -eq 0)
    [void](Wait-AlignUntil { (Invoke-AlignCli '+list') -eq 0 -and (Get-Content "$tmp\out.txt" -Raw) -match 'wlow' })

    # Expand the rail (the toggle leads the card) when it opened collapsed.
    $sb = Get-AlignSidebar $top
    if ($null -eq $sb) { "  SETUP FAIL: no sidebar"; $script:failures++; return }
    if ($sb.Width -lt (Px 150)) {
        $margin = Px 12; $card = Px 52; $tile = Px 28
        $inset = [int][math]::Truncate(($card - $tile) / 2)
        $c = $margin + $inset + [int]($tile / 2)
        [void](Send-TestMouse -Window $top -Target ([IntPtr]$sb.Hwnd) -X ($sb.Left + $c) -Y ($sb.Top + $c) -Action click)
        [void](Wait-AlignUntil { $s = Get-AlignSidebar $top; $s -and $s.Width -ge (Px 150) })
        Start-Sleep -Milliseconds 700  # settle: the expand glide's last frames after the width is reached
    }
    # Then its all-windows scope (the user's ALL WINDOWS list): the button
    # at the header's trailing edge, on the toggle's row.
    if (-not (Get-LastLogLine 'pane sidebar scope all_windows=true')) {
        $sb = Get-AlignSidebar $top
        $margin = Px 12; $card = Px 52; $tile = Px 28
        $rowY = $margin + [int][math]::Truncate(($card - $tile) / 2) + [int]($tile / 2)
        [void](Send-TestMouse -Window $top -Target ([IntPtr]$sb.Hwnd) -X ($sb.Left + $sb.Width - (Px 4) - [int]((Px 28) / 2)) -Y ($sb.Top + $rowY) -Action click)
        [void](Wait-AlignUntil { $null -ne (Get-LastLogLine 'pane sidebar scope all_windows=true') })
        Start-Sleep -Milliseconds 900  # settle: the 0.3 s scope slide, so the capture is the settled list
    }
    $metrics = Get-LastLogLine 'pane sidebar text metrics '
    "  $metrics"
    Assert "setup: the sidebar is expanded" ($null -ne (Get-AlignSidebar $top) -and (Get-AlignSidebar $top).Width -ge (Px 150))
    Assert "setup: both probe workspaces head the all-windows outline" (Wait-AlignUntil { $h = @(Get-AlignHeads); @($h | Where-Object { $_.Name -eq 'HHHH HHH' -or $_.Name -eq 'xxxx xxx' }).Count -eq 2 })
    if (-not $NegativeControl) {
        Assert "the sidebar measured a lift for its title font (log: $metrics)" ($metrics -match 'title_drop=[1-9]')
    }

    "== 1: at rest"
    $rest = Get-AlignState 'rest' $top
    $script:alignNote
    Assert-Aligned $rest 'at rest'

    "== 2: a workspace busy (its row sheens)"
    Assert "setup: cap1 busy ($(Get-AlignCliErr))" ((Invoke-AlignCli "+set-state --target=cap1 --state=busy") -eq 0)
    Start-Sleep -Milliseconds 1200  # settle: the busy sheen fading in on the row before it is photographed
    $busy = Get-AlignState 'busy' $top
    $script:alignNote
    Assert-Aligned $busy 'busy'

    "== 3: three rounds of switching the shared window"
    $switched = @()
    foreach ($n in 1..3) {
        foreach ($w in @('wcap', 'wlow')) {
            [void](Invoke-AlignCli "+new-window --target=$w --focus")
            Start-Sleep -Milliseconds 900  # settle: the workspace hand-over's repaint of the shared window
        }
        $switched += , (Get-AlignState "switch$n" $top)
        $script:alignNote
    }
    for ($n = 0; $n -lt $switched.Count; $n++) { Assert-Aligned $switched[$n] "after switch round $($n + 1)" }

    "== 4: the window resized"
    [void](Set-TestWindowSize -Window $top -Width (Px 900) -Height (Px 700))
    Start-Sleep -Milliseconds 1200  # settle: the resize's layout pass and repaint, which log nothing to wait on
    $resized = Get-AlignState 'resized' $top
    $script:alignNote
    Assert-Aligned $resized 'after a resize'

    "== 5: the pointer on the capitals row"
    $sb = Get-AlignSidebar $top
    $capHead = @(Get-AlignHeads) | Where-Object { $_.Name -eq 'HHHH HHH' } | Select-Object -First 1
    if ($null -ne $capHead) {
        [void](Send-TestMouse -Window $top -Target ([IntPtr]$sb.Hwnd) -X ($sb.Left + $capHead.IX + (Px 40)) -Y ($sb.Top + $capHead.Y) -Action move)
        Start-Sleep -Milliseconds 500  # settle: the hover repaint (buttons replace the count)
    }
    $hover = Get-AlignState 'hover' $top
    $script:alignNote
    Assert-Aligned $hover 'under the pointer'

    "== 6: the icon itself never moved"
    $all = @(@($rest, $busy) + $switched + @($resized, $hover) | Where-Object { $_ -is [hashtable] })
    $icons = @($all | ForEach-Object { "$($_.CapIcon)/$($_.LowIcon)" } | Select-Object -Unique)
    Assert "every state drew both icons on the same rows ($($icons -join ' ; '))" ($all.Count -eq 7 -and $icons.Count -eq 1)

    Assert "no crash" (-not ($app.Process -and $app.Process.HasExited))
    $script:reachedEnd = $true
} catch {
    "  FAIL body threw: $($_.Exception.Message)"
    $script:failures++
} finally {
    Remove-Item env:GHOZTTY_DEBUG_SIDEBAR_NO_TEXT_LIFT, env:XDG_CONFIG_HOME -ErrorAction SilentlyContinue
    Remove-TestDesktop
    [void](Stop-RepoGhoztty -Exe $Exe -AppOnly -SettleMs 500)
}

Assert "the body ran to its last section" ($script:reachedEnd -eq $true)
$fgSeen = @(Stop-TestForegroundWatch)
if (-not $Interactive -and $env:GHOZTTY_TEST_INTERACTIVE -ne '1') {
    $launched = @($launched | Select-Object -Unique)
    Assert "the foreground watcher actually sampled (negative control)" ($fgSeen.Count -gt 0)
    $leaked = @($launched | Where-Object { $fgSeen -contains $_ })
    Assert "no test-desktop app ever became foreground on the interactive desktop" ($leaked.Count -eq 0)
}
if ($script:failures -eq 0) { Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue } else { "  (kept for evidence: $tmp)" }

} 2>&1 | Tee-Object -FilePath $transcript

Complete-TestBody  # T1039: the run reached the end of its body

if ($script:failures -eq 0 -and -not $NegativeControl) {
    $repo = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $repo 'scripts\guard-due.ps1') `
        update -Guard pane-sidebar-icon-align -Repo $repo 2>&1 | ForEach-Object { "  $_" }
}

""
exit (Complete-TestTranscript -Name 't4378' -Path $transcript `
        -Label 'T4378 ACCEPTANCE' -Pass $script:passes -Fail $script:failures).Code
