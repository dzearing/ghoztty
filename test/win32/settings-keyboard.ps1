# T2678 acceptance: the Settings window is reachable from the keyboard. Mac's
# SwiftUI form gives Tab through every field, the doc (info) button, Reset and
# each chip's remove button; the Windows window draws its own controls, so it
# walks them itself (src/apprt/win32/settings_kbfocus*.zig):
#
#   A  Tab from Search enters the list at its first control; Shift+Tab from
#      there goes back to Search.
#   B  Tab walks one row in reading order: info, then Reset (shown because the
#      keyboard is on the row, not only on hover), then the value field, which
#      Tab EDITS as a click would; Tab out of it commits nothing unchanged.
#   C  Shift+Tab walks the same row backwards.
#   D  Space/Enter act as the click does: Space on info opens and closes the
#      row's documentation, Enter on Reset removes the line from the file, and
#      the next Tab carries on from where the vanished Reset was.
#   E  Esc on a focused control returns to Search and leaves the window open.
#   F  On All Settings (every schema key), forty Tabs walk past the first
#      screen: the list scrolls, and every focused control is wholly in view.
#
# THE ORACLE is the `settings` seam's state (focus, kb, reset_shown, doc,
# editing, scroll) plus the config file itself. The seam's `--op=key` goes
# through the window's own key path (`SettingsWindow.pressKey`), the one
# WM_KEYDOWN calls; real SendInput is dead on the background test desktop.
#
# Runs on the BACKGROUND test desktop (lib\TestDesktop.ps1).
# -NegativeControl inverts F's in-view claim - that run MUST fail.
# Only touches ghoztty processes running from this repo's zig-out*.
param([string]$ExePath, [switch]$NegativeControl, [switch]$Interactive)

. (Join-Path $PSScriptRoot 'lib\CleanSlate.ps1')
$ErrorActionPreference = 'Stop'
$repo = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
$exe = Join-Path $repo 'zig-out\bin\ghoztty.exe'
if (-not (Test-Path $exe)) { $exe = 'D:\git\ghoztty\zig-out\bin\ghoztty.exe' }
if ($ExePath) { $exe = $ExePath }
$env:GHOZTTY_PIPE_SUFFIX = "-setkb$PID"

. (Join-Path $PSScriptRoot 'lib\TestDesktop.ps1')
. (Join-Path $PSScriptRoot 'lib\PaneCapture.ps1')   # Invoke-GhozttyIpc
. (Join-Path $PSScriptRoot 'lib\TestScore.ps1')
. (Join-Path $PSScriptRoot 'lib\BuildMode.ps1')
. (Join-Path $PSScriptRoot 'lib\AgentLineage.ps1')

[void](Assert-GhozttyIsolatedBuild -Exe $exe)

$script:pass = 0
$script:fail = 0
$script:skipped = 0
$script:negReached = $false

function Assert([bool]$cond, [string]$label) {
    if ($cond) { $script:pass++; Write-Host "PASS  $label" }
    else { $script:fail++; Write-Host "FAIL  $label" -ForegroundColor Red }
}

function Kill-RepoInstances {
    [void](Stop-RepoGhoztty -Exe $exe -AppOnly -SettleMs 500)
}

function Invoke-Settings([string[]]$ipcArgs) {
    return Invoke-GhozttyIpc -Action 'settings' -Arguments $ipcArgs
}

function Press([string]$key) {
    return Invoke-Settings @('--op=key', "--value=$key")
}

# "kind:key:index" of the focused control, or 'search' / 'none'.
function Get-KbId($s) {
    if ($null -eq $s -or -not $s.success) { return 'none' }
    $k = $s.data.kb
    if ($null -eq $k) { return [string]$s.data.focus }
    return ('{0}:{1}:{2}' -f $k.kind, $k.key, $k.index)
}

function Read-Config {
    if (-not (Test-Path $cfgFile)) { return '' }
    return [System.IO.File]::ReadAllText($cfgFile)
}

$work = Join-Path $env:TEMP "ghoztty-setkb-$PID"
$cfgHome = Join-Path $work 'xdg'
$cfgDir = Join-Path $cfgHome 'ghostty'
$cfgFile = Join-Path $cfgDir 'config-debug.ghostty'
$backupDir = Join-Path $work 'backups'
New-Item -ItemType Directory -Force -Path $cfgDir | Out-Null
# One key set in the file, so its row has a Reset to reach.
[System.IO.File]::WriteAllText($cfgFile, "scrollback-limit = 20000`n")

$errlog = Join-Path $env:TEMP 'ghoztty-settings-keyboard-stderr.log'
$script:launched = @()
$app = $null

[void](Set-GhozttyTestAgentLineage -Tag 'setkb' -Quiet)
Kill-RepoInstances
Start-TestForegroundWatch
$td = New-TestDesktop -Interactive:$Interactive

try {
    if ($NegativeControl) {
        Write-Host "NEGATIVE CONTROL: section F asserts a focused control OUT of view - this run MUST fail"
    }
    Remove-Item $errlog -ErrorAction SilentlyContinue
    $env:XDG_CONFIG_HOME = $cfgHome
    $env:GHOZTTY_SETTINGS_BACKUP_DIR = $backupDir
    $env:GHOZTTY_UPDATE_URL = 'http://127.0.0.1:9/releases'
    try {
        $sp = @{
            Exe       = $exe
            Arguments = @('--session-persistence=false', '--background=#101014')
        }
        if (-not $ExePath) { $sp.StdErr = $errlog }
        $app = Start-OnTestDesktop @sp
    } finally {
        Remove-Item Env:XDG_CONFIG_HOME -ErrorAction SilentlyContinue
        Remove-Item Env:GHOZTTY_SETTINGS_BACKUP_DIR -ErrorAction SilentlyContinue
    }
    # No settle sleep: Wait-TestWindow below polls for the window itself.
    if (-not $app -or ($app.Process -and $app.Process.HasExited)) {
        Write-TestAssertedNothing -Reason 'GUI did not come up' -Label 'settings-keyboard'
        exit 1
    }
    $script:launched += $script:GhozttyTestDesktopPids
    $top = Wait-TestWindow -ProcessId $app.Pid -Class 'GhozttyWindow'
    if ($top -eq [IntPtr]::Zero) {
        Write-TestAssertedNothing -Reason 'no terminal window appeared' -Label 'settings-keyboard'
        exit 1
    }
    $s = Invoke-Settings @('--op=action')
    if ($null -eq $s -or -not $s.success) {
        Write-TestAssertedNothing -Reason 'the settings IPC action never answered' -Label 'settings-keyboard'
        exit 1
    }

    # The one row under test: All Settings narrowed to scrollback-limit.
    $s = Invoke-Settings @('--op=state', '--page=advanced', '--filter=all', '--query=scrollback-limit')
    $rows = @($s.data.rows | ForEach-Object { [string]$_.key })
    Assert ($rows -contains 'scrollback-limit') "setup: the search lists scrollback-limit (rows: $($rows -join ', '))"
    Assert ([string]$s.data.focus -eq 'search' -and $null -eq $s.data.kb) "setup: focus starts in Search with no control focused (focus=$($s.data.focus))"
    Assert (@($s.data.reset_shown).Count -eq 0) "setup: no Reset is painted before hover or keyboard (shown: $(@($s.data.reset_shown) -join ','))"

    # =====================================================================
    # A / B: Tab enters the list and walks one row in reading order.
    # =====================================================================
    $t1 = Press 'tab'
    $id1 = Get-KbId $t1
    Assert ($id1 -eq 'info:scrollback-limit:0') "A: Tab from Search lands on the first control, the row's info button (got $id1)"
    Assert ([string]$t1.data.focus -eq 'control') "A: ...which holds the keyboard as a control, not a text field (focus=$($t1.data.focus))"
    Assert ([bool]$t1.data.kb.painted) 'A: ...and is painted (its focus ring is drawn over it)'
    Assert (@($t1.data.reset_shown) -contains 'scrollback-limit') "B: with the keyboard on the row, its Reset is shown (shown: $(@($t1.data.reset_shown) -join ','))"

    $t2 = Press 'tab'
    $id2 = Get-KbId $t2
    Assert ($id2 -eq 'reset:scrollback-limit:0') "B: the next Tab reaches Reset (got $id2)"

    $before = Read-Config
    $t3 = Press 'tab'
    $id3 = Get-KbId $t3
    Assert ($id3 -eq 'field:scrollback-limit:0') "B: the next Tab reaches the value field (got $id3)"
    Assert ([string]$t3.data.focus -eq 'field' -and [string]$t3.data.editing -eq 'scrollback-limit') "B: ...and edits it, as a click does (focus=$($t3.data.focus), editing=$($t3.data.editing))"

    $t4 = Press 'tab'
    Assert ($null -eq $t4.data.editing) "B: Tab out of the field ends the edit (editing=$($t4.data.editing))"
    Assert ((Read-Config) -eq $before) 'B: ...and leaving it unchanged writes nothing to the file'
    $id4 = Get-KbId $t4
    Assert ($id4 -ne $id3) "B: ...and focus moves on (got $id4)"

    # =====================================================================
    # C: Shift+Tab walks back to Search.
    # =====================================================================
    $back = @()
    for ($i = 0; $i -lt 6; $i++) {
        $b = Press 'shift-tab'
        $back += (Get-KbId $b)
        if ((Get-KbId $b) -eq 'search') { break }
    }
    $iField = [array]::IndexOf($back, 'field:scrollback-limit:0')
    $iReset = [array]::IndexOf($back, 'reset:scrollback-limit:0')
    $iInfo = [array]::IndexOf($back, 'info:scrollback-limit:0')
    Assert ($iField -ge 0 -and $iReset -gt $iField -and $iInfo -gt $iReset) "C: Shift+Tab walks the row backwards: field, Reset, info ($($back -join ' > '))"
    Assert ($back[-1] -eq 'search') "C: ...and off the first control, back to Search ($($back[-1]))"
    $sb = Invoke-Settings @('--op=state')
    Assert ([string]$sb.data.editing -eq '' -or $null -eq $sb.data.editing) 'C: walking back through the field leaves nothing being edited'

    # =====================================================================
    # D: Space / Enter act as the click does.
    # =====================================================================
    $d1 = Press 'tab'
    Assert ((Get-KbId $d1) -eq 'info:scrollback-limit:0') "D: (on info again: $(Get-KbId $d1))"
    $d2 = Press 'space'
    Assert ([string]$d2.data.doc -eq 'scrollback-limit') "D: Space on info opens the row's documentation (doc=$($d2.data.doc))"
    Assert ((Get-KbId $d2) -eq 'info:scrollback-limit:0') 'D: ...and keeps the keyboard on info'
    $d3 = Press 'space'
    Assert ($null -eq $d3.data.doc -or [string]$d3.data.doc -eq '') "D: Space again closes it (doc=$($d3.data.doc))"

    $d4 = Press 'tab'
    Assert ((Get-KbId $d4) -eq 'reset:scrollback-limit:0') "D: (on Reset: $(Get-KbId $d4))"
    $d5 = Press 'enter'
    $after = Read-Config
    Assert ($after -notmatch '(?m)^\s*scrollback-limit\s*=') "D: Enter on Reset removes the line from the file (file: $($after.Trim()))"
    Assert (@($d5.data.reset_shown) -notcontains 'scrollback-limit') 'D: ...and the Reset is gone, the key being back at its default'
    $d6 = Press 'tab'
    $id6 = Get-KbId $d6
    Assert ($id6 -eq 'field:scrollback-limit:0') "D: the next Tab carries on from where Reset was, to the field (got $id6)"

    # =====================================================================
    # E: Esc on a control returns to Search; the window stays.
    # =====================================================================
    # From the field, back one: the row's info (its Reset went with the reset).
    $e0 = Press 'shift-tab'
    Assert ([string]$e0.data.focus -eq 'control') "E: (a control has focus: $(Get-KbId $e0))"
    $e1 = Press 'escape'
    Assert ($e1 -and $e1.success -and [bool]$e1.data.open) 'E: Esc on a focused control leaves the window open'
    Assert ([string]$e1.data.focus -eq 'search' -and $null -eq $e1.data.kb) "E: ...and returns the keyboard to Search (focus=$($e1.data.focus))"

    # =====================================================================
    # F: on the full list, Tab scrolls past the first screen and keeps the
    # focused control in view.
    # =====================================================================
    $f0 = Invoke-Settings @('--op=state', '--page=advanced', '--filter=all', '--query=')
    Assert (@($f0.data.rows).Count -gt 100) "F: All Settings lists every key ($(@($f0.data.rows).Count))"
    $scroll0 = [int]$f0.data.scroll
    $keys = @{}
    $outOfView = @()
    $maxScroll = $scroll0
    for ($i = 0; $i -lt 40; $i++) {
        $f = Press 'tab'
        if ($null -eq $f -or -not $f.success) { $outOfView += "tab$i=no answer"; break }
        if ($null -ne $f.data.kb) {
            $keys[[string]$f.data.kb.key] = 1
            if (-not [bool]$f.data.kb.in_view) { $outOfView += (Get-KbId $f) }
        }
        if ([int]$f.data.scroll -gt $maxScroll) { $maxScroll = [int]$f.data.scroll }
    }
    Assert ($maxScroll -gt $scroll0) "F: forty Tabs scroll the list (scroll $scroll0 -> $maxScroll)"
    Assert ($keys.Count -ge 8) "F: ...walking through many rows ($($keys.Count) distinct keys)"
    if ($NegativeControl) {
        $script:negReached = $true
        Assert ($outOfView.Count -gt 0) 'F (NEGATIVE CONTROL): some focused control was out of view'
    } else {
        Assert ($outOfView.Count -eq 0) "F: every focused control was wholly in view ($($outOfView -join ', '))"
    }
    $f9 = Press 'escape'
    Assert ([string]$f9.data.focus -eq 'search') 'F: Esc returns to Search'

    # =====================================================================
    # G: Appearance > Theme's Use (T2700) carries a row's accessories, so
    # the keyboard reaches them too: Tab onto its (i) shows its Reset, and
    # the next Tab lands on it.
    # =====================================================================
    [void](Invoke-Settings @('--op=set', '--key=theme', '--value=Catppuccin Latte'))
    $g0 = Invoke-Settings @('--op=state', '--page=appearance', '--query=')
    Assert ([string]$g0.data.focus -eq 'search' -and @($g0.data.reset_shown) -notcontains 'theme') "G: on Appearance, Use shows no Reset before hover or keyboard (shown: $(@($g0.data.reset_shown) -join ','))"
    $gi = $null
    for ($i = 0; $i -lt 60; $i++) {
        $g = Press 'tab'
        if ($null -eq $g -or -not $g.success) { break }
        if ((Get-KbId $g) -eq 'info:theme:0') { $gi = $g; break }
    }
    Assert ($null -ne $gi) 'G: Tab reaches the (i) beside Use'
    Assert ($null -ne $gi -and @($gi.data.reset_shown) -contains 'theme') "G: with the keyboard on it, Use's Reset is shown (shown: $(if ($gi) { @($gi.data.reset_shown) -join ',' }))"
    $g2 = Press 'tab'
    Assert ((Get-KbId $g2) -eq 'reset:theme:0') "G: the next Tab reaches Reset (got $(Get-KbId $g2))"
    $g3 = Press 'space'
    Assert ($null -eq ((Read-Config) | Select-String -Pattern '(?m)^theme\s*=')) 'G: Space on Reset takes the theme out of the file'
    [void](Press 'escape')

    [void](Invoke-Settings @('--op=close'))
    Assert (-not ($app.Process -and $app.Process.HasExited)) 'no crash'
    Complete-TestBody
} catch {
    Write-Host "ERROR $_" -ForegroundColor Red
    $script:fail++
} finally {
    if ($app) { Stop-Process -Id $app.Pid -Force -ErrorAction SilentlyContinue }
    Remove-TestDesktop
    Kill-RepoInstances
    Remove-Item $work -Recurse -Force -ErrorAction SilentlyContinue
}

$fgSeen = @(Stop-TestForegroundWatch)
Write-Host "foreground pids seen on the interactive desktop: $($fgSeen -join ' ')"
if (-not $Interactive -and $env:GHOZTTY_TEST_INTERACTIVE -ne '1') {
    $script:launched = @($script:launched | Select-Object -Unique)
    Assert ($fgSeen.Count -gt 0) 'the foreground watcher actually sampled (negative control)'
    $leaked = @($script:launched | Where-Object { $fgSeen -contains $_ })
    Assert ($leaked.Count -eq 0) "no test-desktop app ever became foreground on the interactive desktop (saw $($leaked -join ','))"
}

if ($NegativeControl -and -not $script:negReached) {
    Assert $false 'NEGATIVE CONTROL never reached its inverted assertion'
}

# --- stamp (T783) ---------------------------------------------------------
if ($script:fail -eq 0 -and -not $NegativeControl) {
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $repo 'scripts\guard-due.ps1') `
        update -Guard settings-keyboard -Repo $repo 2>&1 | ForEach-Object { Write-Host "  $_" }
}

Write-TestVerdict -Pass $script:pass -Fail $script:fail -Skipped $script:skipped -Label 'settings-keyboard'
