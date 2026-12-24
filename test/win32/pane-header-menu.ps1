# T4280 acceptance: the pane header's ... button and a right-click on the
# header open ONE menu of pane commands (Mac `PaneHeaderCommands.menu`,
# e7db2f5264), each labelled with the chord the config gives its action.
#
# THE GAP. Mac's header carries a ... between the title and the close button,
# and a right-click anywhere on the band opens the same menu. Before T4280 the
# Windows header had no ... and a right-click on it did nothing.
#
# ORACLE. The popup menu itself (class #32768), read through MN_GETHMENU:
# its rows, their order, which are grayed, and the chord after the tab - plus
# what a chosen row DID to the layout (pane windows), never pixels.
#
# Claims:
#   A) a right-click on the LOWER pane's header opens a menu reading, in Mac's
#      order: Rename Pane... | Set Banner... | Pane Color... | SEP | Split
#      Left | Split Up (T4572: a new pane opens before this one) | Minimize to Blade (enabled: the lower pane ends its run - T4281) | Hero
#      Mode | Move to New Window | Stash Pane | SEP | Copy Pane ID | Clear
#      Scrollback | SEP | Close Pane
#   B) rows with an action carry its chord (Close Pane's ends in W), rows with
#      none carry no chord (Pane Color, Copy Pane ID)
#   C) Escape dismisses it and nothing changed
#   D) a PRESS on the lower pane's ... opens the same menu, and the release
#      that follows does not dismiss it (a menu button drops on the press)
#   E) its Split Up splits THAT pane: three panes, the new one ABOVE the lower
#      pane and below the upper one, which is untouched (T4572)
#   F) the upper pane's menu Close Pane closes the upper pane, and only it
#
# -NegativeControl right-clicks the lower pane's BODY instead of its header,
# where the terminal's own context menu opens: claim A MUST fail.
#
# Runs on the BACKGROUND test desktop, so it never takes the user's
# foreground - asserted at the end, not assumed. Only touches ghoztty
# processes running from this repo's zig-out*.
#
#   powershell -NoProfile -File test\win32\pane-header-menu.ps1

param([string]$ExePath, [switch]$NegativeControl, [switch]$Interactive)

. (Join-Path $PSScriptRoot 'lib\CleanSlate.ps1')
$ErrorActionPreference = 'Stop'
$repo = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
$exe = Join-Path $repo 'zig-out\bin\ghoztty.exe'
if (-not (Test-Path $exe)) { $exe = 'D:\git\ghoztty\zig-out\bin\ghoztty.exe' }
if ($ExePath) { $exe = $ExePath }
$env:GHOZTTY_PIPE_SUFFIX = "-phmenu$PID"
$errlog = Join-Path $env:TEMP "ghoztty-pane-header-menu-stderr-$PID.log"

. (Join-Path $PSScriptRoot 'lib\BuildMode.ps1')
Assert-GhozttyIsolatedBuild -Exe $exe | Out-Null
. (Join-Path $PSScriptRoot 'lib\TestDesktop.ps1')
. (Join-Path $PSScriptRoot 'lib\TestScore.ps1')

Add-Type @'
using System;
using System.Text;
using System.Runtime.InteropServices;
public class PhMenuRead {
    [DllImport("user32.dll")] public static extern int GetMenuItemCount(IntPtr menu);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetMenuStringW(IntPtr menu, uint id, StringBuilder sb, int max, uint flags);
    [DllImport("user32.dll")] public static extern uint GetMenuState(IntPtr menu, uint id, uint flags);
    // One entry per item: "SEP", or the caption ("~" first when grayed), the
    // tab before a chord shown as " / ".
    public static string[] Items(IntPtr menu) {
        if (menu == IntPtr.Zero) return new string[0];
        int n = GetMenuItemCount(menu);
        if (n < 0) n = 0;
        var outp = new string[n];
        for (uint i = 0; i < (uint)n; i++) {
            uint state = GetMenuState(menu, i, 0x400); // MF_BYPOSITION
            if ((state & 0x800) != 0) { outp[i] = "SEP"; continue; } // MF_SEPARATOR
            var sb = new StringBuilder(256);
            GetMenuStringW(menu, i, sb, 256, 0x400);
            outp[i] = (((state & 0x1) != 0) ? "~" : "") + sb.ToString().Replace("\t", " / ");
        }
        return outp;
    }
}
'@

$script:pass = 0
$script:fail = 0
function Assert([bool]$cond, [string]$label) {
    if ($cond) { $script:pass++; Write-Host "PASS  $label" }
    else { $script:fail++; Write-Host "FAIL  $label" -ForegroundColor Red }
}

function Stop-RepoInstances {
    [void](Stop-RepoGhoztty -Exe $exe -SettleMs 800)
}

# Every terminal leaf of the top window, client coordinates, top-down.
function Get-PaneBoxes([IntPtr]$top) {
    $c = Get-TestWindowRect -Window $top -Client
    $all = @(Get-TestChildWindows -Window $top -Class 'GhozttyTerminal' |
        Where-Object Visible | ForEach-Object {
            [pscustomobject]@{
                Hwnd = [int64]$_.Hwnd
                Left = $_.Left - $c.Left; Top = $_.Top - $c.Top
                Width = $_.Width; Height = $_.Height
            }
        })
    return , @($all | Sort-Object Top)
}

function Wait-PaneCount([IntPtr]$top, [int]$Count, [double]$Seconds = 6) {
    $deadline = (Get-Date).AddSeconds($Seconds)
    $boxes = @()
    while ((Get-Date) -lt $deadline) {
        $boxes = Get-PaneBoxes $top
        if ($boxes.Count -eq $Count) { return , $boxes }
        Start-Sleep -Milliseconds 200
    }
    return , $boxes
}

function Get-LogCount([string]$pattern) {
    if (-not (Test-Path $errlog)) { return 0 }
    return @(Select-String -Path $errlog -Pattern $pattern).Count
}

function Get-MenuItems([IntPtr]$menuWnd) {
    $r = Invoke-TestMessage -Window $menuWnd -Message 0x01E1   # MN_GETHMENU
    if ($r -eq [long]::MinValue -or $r -eq 0) { return @() }
    return @([PhMenuRead]::Items([IntPtr]$r))
}
# Keys into the menu's modal loop: posted, so focus is never touched.
function Send-MenuKey([IntPtr]$w, [string]$key) {
    [void](Send-TestControlKey -Control $w -Key $key)
    Start-Sleep -Milliseconds 150  # settle: a posted key into the menu loop has no observable ack until the next one lands
}
function Test-MenuGone([int]$gpid, [int]$ms = 2000) {
    for ($t = 0; $t -lt $ms; $t += 50) {
        if ((Get-TestWindow -ProcessId $gpid -Class '#32768') -eq [IntPtr]::Zero) { return $true }
        Start-Sleep -Milliseconds 50
    }
    return $false
}
# Pick the $n-th command (1-based, separators not counted) with Down x n, Enter.
function Select-MenuItem([IntPtr]$top, [int]$n) {
    for ($k = 0; $k -lt $n; $k++) { Send-MenuKey $top 'Down' }
    Send-MenuKey $top 'Enter'
}
# A row's caption with its chord dropped.
function Get-Caption([string]$item) { return ($item -split ' / ')[0] }

$ell = [string][char]0x2026
$expected = @(
    "&Rename Pane$ell", "Set &Banner$ell", "Pane &Color$ell", 'SEP',
    'Spl&it Left', 'Split &Up', '&Minimize to Blade', 'H&ero Mode',
    'Move to &New Window', '&Stash Pane', 'SEP',
    'Copy &Pane ID', 'C&lear Scrollback', 'SEP', 'Cl&ose Pane')
# 1-based positions among the commands (separators skipped by the keyboard).
$posSplitUp = 5
$posClose = 12

Stop-RepoInstances
Remove-Item (Get-GhozttySessionLayoutPath -Root $env:LOCALAPPDATA) -Force -ErrorAction SilentlyContinue
Remove-Item $errlog -ErrorAction SilentlyContinue

Start-TestForegroundWatch
$td = New-TestDesktop -Interactive:$Interactive

try {
    if ($NegativeControl) {
        Write-Host 'NEGATIVE CONTROL: right-clicking the pane BODY, not its header - claim A MUST fail'
    }
    $argv = @(
        '--config-default-files=false',
        '--session-persistence=false',
        '--window-show-tab-bar=always',
        '--confirm-close-surface=false')
    $sp = @{ Exe = $exe; Arguments = $argv }
    if (-not $ExePath) { $sp.StdErr = $errlog }
    $app = Start-OnTestDesktop @sp
    if ($app.Process -and $app.Process.HasExited) { Write-TestAssertedNothing -Reason 'GUI died at launch' }
    $gpid = [int]$app.Pid
    $top = Wait-TestWindow -ProcessId $gpid -Class 'GhozttyWindow'
    if ($top -eq [IntPtr]::Zero) { Write-TestAssertedNothing -Reason 'top window not found' }
    Set-TestWindowSize -Window $top -Width 1400 -Height 900 | Out-Null
    Start-Sleep -Milliseconds 500  # settle: the resize relayout lands on the app loop before the split
    & $exe +split --direction=down --name=phmlower | Out-Null
    $boxes = Wait-PaneCount $top 2
    Start-Sleep -Milliseconds 600  # settle: the second pane's placement pass is what the boxes read
    $boxes = Get-PaneBoxes $top
    Assert ($boxes.Count -eq 2) "setup: two panes (got $($boxes.Count))"
    if ($boxes.Count -ne 2) { Write-TestAssertedNothing -Reason 'the split never produced two panes' }
    Assert (-not (Test-TestDesktopLeak -ProcessId $gpid)) 'GUI is NOT enumerable on the interactive desktop'

    $upper = $boxes[0]
    $lower = $boxes[1]
    $scale = (Get-TestWindowDpi -Window $top) / 96.0
    $band = [int][math]::Round(30.0 * $scale, [MidpointRounding]::AwayFromZero)
    $cr = Get-TestWindowRect -Window $top -Client
    function Get-HeaderY($p) { return $cr.Top + $p.Top - [int]($band / 2) }
    # The ... sits one gap left of the maximize (T4540), one gap left of the
    # close: centre at right - 10 - 20 - 6 - 20 - 6 - 10 DIP.
    function Get-MoreX($p) { return $cr.Left + $p.Left + $p.Width - [int][math]::Round(72 * $scale, [MidpointRounding]::AwayFromZero) }

    # --- Claims A-C: a right-click on the header opens the menu ---------------
    $rx = $cr.Left + $lower.Left + [int]($lower.Width / 3)
    $ry = if ($NegativeControl) { $cr.Top + $lower.Top + [int]($lower.Height / 2) } else { Get-HeaderY $lower }
    $opens = Get-LogCount 'pane header menu open .*via=right-click'
    Assert (Send-TestMouse -Window $top -Target $top -X $rx -Y $ry -Button right -Action click) 'A: right-click on the lower header delivered'
    $popup = Wait-TestPopupMenu -ProcessId $gpid -TimeoutMs 2500
    $items = if ($popup -ne [IntPtr]::Zero) { @(Get-MenuItems $popup) } else { @() }
    Write-Host "      menu: $($items -join ' | ')"
    $captions = @($items | ForEach-Object { Get-Caption $_ })
    Assert ($items.Count -gt 0) 'A: a popup menu opened'
    Assert (($captions -join '|') -eq ($expected -join '|')) 'A: it reads Mac''s rows in Mac''s order, Minimize to Blade enabled at the run''s end'
    Assert ((Get-LogCount 'pane header menu open .*via=right-click items=15') -gt $opens) 'A: the app logged the header menu, not another one'
    $close = @($items | Where-Object { (Get-Caption $_) -eq 'Cl&ose Pane' }) | Select-Object -First 1
    Assert ("$close" -match ' / .*W$') "B: Close Pane carries its chord ($close)"
    $color = @($items | Where-Object { (Get-Caption $_) -eq "Pane &Color$ell" }) | Select-Object -First 1
    $copy = @($items | Where-Object { (Get-Caption $_) -eq 'Copy &Pane ID' }) | Select-Object -First 1
    Assert ($color -and $copy -and "$color" -notmatch ' / ' -and "$copy" -notmatch ' / ') 'B: rows with no action carry no chord'
    if ($NegativeControl) { throw 'negative control: claim A has been scored; stopping' }
    if ($popup -ne [IntPtr]::Zero) { Send-MenuKey $top 'Escape' }
    Assert (Test-MenuGone $gpid) 'C: Escape dismissed it'
    Assert ((Get-PaneBoxes $top).Count -eq 2) 'C: and nothing changed - still two panes'

    # --- Claims D-E: the ... button, and Split Up from it -------------------
    $mx = Get-MoreX $lower
    $my = Get-HeaderY $lower
    $opens = Get-LogCount 'pane header menu open .*via=button'
    Assert (Send-TestMouse -Window $top -Target $top -X $mx -Y $my -Action down) 'D: press on the lower ... delivered'
    $popup = Wait-TestPopupMenu -ProcessId $gpid -TimeoutMs 2500
    Assert ($popup -ne [IntPtr]::Zero) 'D: the press opened a menu'
    Assert ((Get-LogCount 'pane header menu open .*via=button items=15') -gt $opens) 'D: the header menu, from its button'
    [void](Send-TestMouse -Window $top -Target $top -X $mx -Y $my -Action up)
    Start-Sleep -Milliseconds 300  # settle: claim D asserts the menu did NOT close, so there is no change to poll for
    $still = Get-TestWindow -ProcessId $gpid -Class '#32768'
    Assert ($still -ne [IntPtr]::Zero) 'D: the release that follows the press leaves it open'
    $items = if ($still -ne [IntPtr]::Zero) { @(Get-MenuItems $still) } else { @() }
    Assert ((@($items | ForEach-Object { Get-Caption $_ }) -join '|') -eq ($expected -join '|')) 'D: the same rows as the right-click'
    $chosen = Get-LogCount 'pane header menu choice=split_up'
    if ($still -ne [IntPtr]::Zero) { Select-MenuItem $top $posSplitUp }
    Assert (Test-MenuGone $gpid) 'E: the menu closed on the choice'
    $three = Wait-PaneCount $top 3
    Assert ($three.Count -eq 3) "E: Split Up made a third pane (got $($three.Count))"
    Assert ((Get-LogCount 'pane header menu choice=split_up') -gt $chosen) 'E: through the header menu'
    # Which pane split, by order rather than size (a split may rebalance the
    # heights): Split Up on the lower pane puts the new one ABOVE it (upper,
    # new, lower); on the upper pane it would come first (new, upper, lower).
    $order = @($three | ForEach-Object { $_.Hwnd })
    Write-Host "      order top-down: $($order -join ', ') (upper=$($upper.Hwnd) lower=$($lower.Hwnd))"
    Assert ($order.Count -eq 3 -and $order[0] -eq $upper.Hwnd -and $order[2] -eq $lower.Hwnd -and $order[1] -ne $upper.Hwnd -and $order[1] -ne $lower.Hwnd) `
        'E: it split the LOWER pane upward - the new pane sits between, the upper one stays first'

    # --- Claim F: the upper pane's Close Pane closes the upper pane ------------
    $ux = $cr.Left + $upper.Left + [int]($upper.Width / 3)
    Assert (Send-TestMouse -Window $top -Target $top -X $ux -Y (Get-HeaderY $upper) -Button right -Action click) 'F: right-click on the upper header delivered'
    $popup = Wait-TestPopupMenu -ProcessId $gpid -TimeoutMs 2500
    Assert ($popup -ne [IntPtr]::Zero) 'F: its menu opened'
    if ($popup -ne [IntPtr]::Zero) { Select-MenuItem $top $posClose }
    Assert (Test-MenuGone $gpid) 'F: the menu closed on the choice'
    $two = Wait-PaneCount $top 2
    Assert ($two.Count -eq 2) "F: two panes left (got $($two.Count))"
    Assert (@($two | Where-Object { $_.Hwnd -eq $upper.Hwnd }).Count -eq 0) 'F: the one that closed is the UPPER pane'
    Assert (-not ($app.Process -and $app.Process.HasExited)) 'F: the window survives'

    Complete-TestBody
} catch {
    if (-not ($NegativeControl -and "$_" -like 'negative control*')) { throw }
} finally {
    if ($td) { Remove-TestDesktop -Desktop $td }
    Stop-RepoInstances
}

$fgSeen = @(Stop-TestForegroundWatch)
Write-Host "foreground pids seen on the interactive desktop: $($fgSeen -join ' ')"
$launched = @(Get-TestLaunchedPids)
$leaked = @($fgSeen | Where-Object { $launched -contains $_ })
Assert ($fgSeen.Count -gt 0) 'the foreground watcher actually sampled (negative control)'
Assert ($leaked.Count -eq 0) 'no test-desktop app ever became foreground on the interactive desktop'

if ($script:fail -eq 0 -and -not $NegativeControl) {
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $repo 'scripts\guard-due.ps1') `
        update -Guard pane-header-menu -Repo $repo 2>&1 | ForEach-Object { "  $_" }
}

Write-Host ''
Write-TestVerdict -Label 'T4280 PANE HEADER MENU' -Pass $script:pass -Fail $script:fail
