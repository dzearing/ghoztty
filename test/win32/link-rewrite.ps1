# T4687 acceptance: a printed URL rewritten IN PLACE under a resting pointer.
#
# A TUI redraws the same cells with a different address. Page, row and column
# are unchanged, so nothing about the pointer's position says the target moved.
# The rule under test: no click may open an address that disagrees with the
# hover bubble on show when the button went down. The first click on a stale
# bubble refreshes it and opens nothing; the next click opens what it now says.
#
#   C  control: an unchanged link opens on the first click, and a sub-cell
#      move over it keeps the bubble
#   A  rewritten, no motion at all: click 1 opens nothing, click 2 the new URL
#   B  rewritten, then one pixel of motion: the bubble follows, click 1 opens
#   D  rewritten, then right-click: the bubble agrees with the link menu
#   E  rewritten to prose: nothing opens and the bubble goes away
#
# Raw posted messages on purpose: Send-TestMouse puts a WM_MOUSEMOVE ahead of
# every button, which is exactly the motion section A must not have.
#
# Launches go to the Debug recorder (GHOZTTY_TEST_OPEN_URL_LOG), never a
# browser. Runs on a BACKGROUND desktop and uses no clipboard.
# Run it against an older Debug build with -Exe to see A and B red.
#   powershell -NoProfile -File test\win32\link-rewrite.ps1
param([string]$Exe, [switch]$Interactive)

. (Join-Path $PSScriptRoot 'lib\CleanSlate.ps1')
$ErrorActionPreference = 'Stop'
$repo = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
$defaultExe = Join-Path $repo 'zig-out\bin\ghoztty.exe'
if (-not $Exe) { $Exe = $defaultExe }
if (-not [System.IO.Path]::IsPathRooted($Exe)) { $Exe = Join-Path $repo $Exe }

. (Join-Path $PSScriptRoot 'lib\TestDesktop.ps1')
. (Join-Path $PSScriptRoot 'lib\TestScore.ps1')
. (Join-Path $PSScriptRoot 'lib\BuildMode.ps1')
[void](Assert-GhozttyIsolatedBuild -Exe $Exe)
if ((Get-GhozttyBuildMode -Exe $Exe) -ne 'Debug') { throw 'Link clicks require the Debug URL recorder' }

$env:GHOZTTY_PIPE_SUFFIX = "-linkrw$PID"
$work = Join-Path $env:TEMP "ghoztty-linkrw-$PID"
New-Item -ItemType Directory -Force -Path $work | Out-Null
$env:GHOZTTY_TEST_OPEN_URL_LOG = Join-Path $work 'opens.log'
$errlog = Join-Path $work 'stderr.log'
$lineFile = Join-Path $work 'line.txt'
$painter = Join-Path $work 'paint.ps1'

$script:pass = 0
$script:fail = 0
function Assert([bool]$cond, [string]$label) {
    if ($cond) { $script:pass++; Write-Host "PASS  $label" }
    else { $script:fail++; Write-Host "FAIL  $label" -ForegroundColor Red }
}

function Wait-Until([scriptblock]$Test, [int]$Ms = 5000) {
    $deadline = (Get-Date).AddMilliseconds($Ms)
    do {
        if (& $Test) { return $true }
        Start-Sleep -Milliseconds 50
    } while ((Get-Date) -lt $deadline)
    return $false
}

# Rewrites the same 20 rows by absolute position: no scroll, no clear.
[System.IO.File]::WriteAllText($painter, @'
param([string]$File)
$e = [char]27; $old = $null
[Console]::Write("$e[2J$e[?25l")
while ($true) {
    $new = try { [System.IO.File]::ReadAllText($File) } catch { $old }
    if ($new -and $new -cne $old) {
        $out = ''
        foreach ($r in 1..20) { $out += "$e[$r;1H$new$e[K" }
        [Console]::Write($out)
        $old = $new
    }
    Start-Sleep -Milliseconds 40
}
'@)

function Set-Line([string]$text) {
    [System.IO.File]::WriteAllText($lineFile, $text)
    $ok = Wait-Until {
        $got = @((& $Exe +read --name=$script:pane --lines=100) | ForEach-Object { $_.TrimEnd() } | Where-Object { $_ })
        $got.Count -ge 15 -and @($got | Where-Object { $_ -cne $text }).Count -eq 0
    } 20000
    if (-not $ok) { throw "the pane never showed only '$text'" }
}

function Get-Opens { return , @(Get-Content -LiteralPath $env:GHOZTTY_TEST_OPEN_URL_LOG -ErrorAction SilentlyContinue) }

function Get-Bubble {
    foreach ($w in @(Get-TestWindows -ProcessId $app.Pid -Class '*')) {
        if ($w.Visible -and $w.Class -eq 'Static') { return (Get-TestControlText -Control ([IntPtr]$w.Hwnd)) }
    }
    return ''
}

function Get-Lp([int]$x) { return [IntPtr](($script:y -shl 16) -bor $x) }
# Synchronous, so the pane has handled the message when this returns.
function Send-Move([int]$x) { [void](Invoke-TestMessage -Window $surface -Message 0x200 -LParam (Get-Lp $x)) }
function Send-Click([int]$x) {
    [void](Invoke-TestMessage -Window $surface -Message 0x201 -WParam ([IntPtr]1) -LParam (Get-Lp $x))
    [void](Invoke-TestMessage -Window $surface -Message 0x202 -LParam (Get-Lp $x))
}

$script:sinceClick = [System.Diagnostics.Stopwatch]::StartNew()
# One click at a resting pointer. Returns what it opened ('' for nothing).
function Get-Opened([int]$x) {
    # Past click-repeat-interval (50 ms), or this press is a double-click.
    [void](Wait-Until { $script:sinceClick.ElapsedMilliseconds -gt 120 })
    $n = (Get-Opens).Count
    Send-Click $x
    $script:sinceClick.Restart()
    $o = Get-Opens
    $script:count = $o.Count - $n
    if ($script:count -gt 0) { return $o[-1] }
    return ''
}

[void](Stop-RepoGhoztty -Exe $Exe -AppOnly -SettleMs 300)
Start-TestForegroundWatch
[void](New-TestDesktop -Interactive:$Interactive)
$app = $null
$launched = @()

try {
    $app = Start-OnTestDesktop -Exe $Exe -StdErr $errlog -Arguments @(
        '--session-persistence=false', '--macos-window-mode=single', '--click-repeat-interval=50')
    $launched += $app.Pid
    $script:top = Wait-TestWindow -ProcessId $app.Pid -Class 'GhozttyWindow'
    if ($script:top -eq [IntPtr]::Zero) { Write-TestAssertedNothing -Reason 'top-level window never appeared' }
    Focus-TestWindow -Window $script:top | Out-Null
    [void](Wait-Until {
        $lj = & $Exe +list --json | ConvertFrom-Json
        if (-not $lj -or -not $lj.data.windows) { return $false }
        $s = $lj.data.windows[0].tabs[0].splits
        $script:pane = if ($s.type -eq 'leaf') { $s.terminal.name } else { $s.left.terminal.name }
        -not [string]::IsNullOrEmpty($script:pane)
    } 10000)
    if (-not $script:pane) { Write-TestAssertedNothing -Reason 'no pane name in +list --json' }
    $surface = Get-TestChildWindow -Window $script:top -Class 'GhozttyTerminal'

    # Same length everywhere, so the redraw touches only the last cells.
    $u = 'http://127.0.0.1:1/target-'
    [System.IO.File]::WriteAllText($lineFile, "${u}aa")
    $keys = Join-Path $work 'keys.txt'
    [System.IO.File]::WriteAllText($keys, "powershell -NoProfile -ExecutionPolicy Bypass -File `"$painter`" `"$lineFile`"")
    & $Exe +send-keys --target=$script:pane "--keys-file=$keys" Enter | Out-Null
    Set-Line "${u}aa"
    $pr = Get-TestWindowRect -Window $surface -Client
    $script:y = [int]($pr.Height / 3)

    # --- C: controls -------------------------------------------------------
    Send-Move 60
    Assert ((Get-Bubble) -ceq "${u}aa") 'C: hovering shows the printed address'
    Send-Move 61
    Assert ((Get-Bubble) -ceq "${u}aa") 'C: a sub-cell move over an unchanged link keeps the bubble'
    Assert ((Get-Opened 61) -ceq "${u}aa" -and $script:count -eq 1) 'C: one click opens an unchanged link once'

    # --- A: rewritten with no motion at all --------------------------------
    Set-Line "${u}bb"
    $shown = Get-Bubble
    $got = Get-Opened 61
    Write-Host "  bubble '$shown', click opened '$got'"
    Assert ($got -ceq '' -or $got -ceq $shown) 'A: a click never opens an address other than the one on show'
    Assert ((Get-Bubble) -ceq "${u}bb") 'A: that click brought the bubble up to date'
    if ($got -ceq '') {
        Assert ((Get-Opened 61) -ceq "${u}bb" -and $script:count -eq 1) 'A: the next click opens the new address once'
    }

    # --- B: rewritten, then one pixel of motion ----------------------------
    Set-Line "${u}cc"
    Send-Move 60
    $shown = Get-Bubble
    Assert ($shown -ceq "${u}cc") "B: a sub-cell move refreshes the bubble ('$shown')"
    $got = Get-Opened 60
    Assert ($got -ceq "${u}cc" -and $got -ceq $shown) "B: the first click then opens it ('$got')"

    # --- D: the link menu speaks for the same address ----------------------
    Set-Line "${u}dd"
    [void](Send-TestRawMessage -Window $surface -Message 0x204 -WParam ([IntPtr]2) -LParam (Get-Lp 60))
    $ok = Wait-Until { @(Get-TestWindows -ProcessId $app.Pid -Class '#32768').Count -gt 0 }
    Assert $ok 'D: the right-click opened a menu'
    Assert ((Get-Bubble) -ceq "${u}dd") 'D: the bubble shows the address the menu acts on'
    [void](Invoke-TestMessage -Window $surface -Message 0x001F)
    [void](Wait-Until { @(Get-TestWindows -ProcessId $app.Pid -Class '#32768').Count -eq 0 })

    # --- E: rewritten to prose ---------------------------------------------
    Set-Line 'just some ordinary words here'
    Assert ((Get-Opened 60) -ceq '') 'E: a click on what is now prose opens nothing'
    Assert ((Get-Bubble) -ceq '') 'E: and takes the old address off the screen'

    Assert (-not ($app.Process -and $app.Process.HasExited)) 'no crash'
    Complete-TestBody
} finally {
    Remove-TestDesktop
    [void](Stop-RepoGhoztty -Exe $Exe -AppOnly -SettleMs 300)
    Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue
}

$fgSeen = @(Stop-TestForegroundWatch)
if (-not $Interactive -and $env:GHOZTTY_TEST_INTERACTIVE -ne '1') {
    Assert ($fgSeen.Count -gt 0) 'the foreground watcher actually sampled (negative control)'
    Assert (@($launched | Where-Object { $fgSeen -contains $_ }).Count -eq 0) 'no test-desktop app ever became foreground on the interactive desktop'
}

# --- stamp (T783): only a clean run of this tree's own build counts ---------
if ($script:fail -eq 0 -and ((Resolve-Path $Exe).Path -ieq (Resolve-Path $defaultExe).Path)) {
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $repo 'scripts\guard-due.ps1') `
        update -Guard link-rewrite -Repo $repo 2>&1 | ForEach-Object { Write-Host "  $_" }
}

Write-Host ''
Write-TestVerdict -Pass $script:pass -Fail $script:fail
