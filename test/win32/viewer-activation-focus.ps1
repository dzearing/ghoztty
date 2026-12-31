# T4657: one click into an HTML input after the terminal loses activation.
# @parallel-unsafe - a cold WebView2 page can miss the readiness deadline under worker contention.
# Background-desktop approximation: posted mouse messages cannot cause OS
# WM_MOUSEACTIVATE; Set-TestActiveWindow restores the app BEFORE the click.
# The paired WM_SETFOCUS and click posts exercise the pending restore order.
# Typing follows GetGUIThreadInfo, with no post-click focus setter. The chord
# helper reasserts that HWND only after a separate unmodified-focus check.
# This does not certify a physical activation click on the input desktop.
param([string]$ExePath)
. (Join-Path $PSScriptRoot 'lib\CleanSlate.ps1')
. (Join-Path $PSScriptRoot 'lib\TestDesktop.ps1')
. (Join-Path $PSScriptRoot 'lib\ChromeGeometry.ps1')
. (Join-Path $PSScriptRoot 'lib\BuildMode.ps1')
. (Join-Path $PSScriptRoot 'lib\FreePort.ps1')
. (Join-Path $PSScriptRoot 'lib\TestScore.ps1')
$ErrorActionPreference = 'Continue'
$repo = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
$exe = if ($ExePath) { $ExePath } else { Join-Path $repo 'zig-out\bin\ghoztty.exe' }
$script:pass = 0; $script:fail = 0
function Assert([bool]$ok, [string]$label) {
    if ($ok) { $script:pass++; Write-Host "PASS  $label" }
    else { $script:fail++; Write-Host "FAIL  $label" }
}
function Wait-For([scriptblock]$condition, [int]$ms = 5000) {
    $end = (Get-Date).AddMilliseconds($ms)
    do { if (& $condition) { return $true }; Start-Sleep -Milliseconds 100 } while ((Get-Date) -lt $end)
    return [bool](& $condition)
}
function Leaves($node) {
    if ($null -eq $node) { return @() }
    if ($node.type -eq 'leaf') { return @($node.terminal) }
    $left = @(Leaves $node.left); $right = @(Leaves $node.right)
    return ($left + $right)
}
function State {
    $json = (& $exe +list --json 2>$null | Out-String) | ConvertFrom-Json
    return @(Leaves $json.data.windows[0].tabs[0].splits)
}
function FocusedName {
    $one = @(State | Where-Object { $_.focused })
    if ($one.Count -ne 1) { return "($($one.Count) focused)" }
    return [string]$one[0].name
}
function Click([IntPtr]$top, $target, [int]$x, [int]$y) {
    return (Send-TestMouse -Window $top -Target ([IntPtr][int64]$target.Hwnd) -X $x -Y $y -Action click)
}
function Press-AtActualFocus([IntPtr]$top, [char]$letter) {
    $actual = [IntPtr][int64](Get-TestFocusedWindow -Window $top)
    if ($actual -eq [IntPtr]::Zero) { return $false }
    $cls = Get-TestWindowClass -Window $actual
    if ($cls -like 'Chrome_WidgetWin_*') {
        # Chromium translates a physical keydown itself. A bare posted WM_CHAR
        # to its zero-sized composition HWND reports success but never edits
        # the page; unlike Send-TestViewerChord, this does NOT call SetFocus.
        $scan = switch ([string]$letter) { 'q' { 0x10 } 'z' { 0x2C } default { return $false } }
        $vk = [int][char]([char]::ToUpperInvariant($letter))
        $down = Send-TestRawMessage -Window $actual -Message 0x100 -WParam ([IntPtr]$vk) -LParam ([IntPtr][long](1 -bor ($scan -shl 16)))
        $up = Send-TestRawMessage -Window $actual -Message 0x101 -WParam ([IntPtr]$vk) -LParam ([IntPtr][long]([long]3221225473 -bor ($scan -shl 16)))
        return ($down -and $up)
    }
    # WM_CHAR reaches a terminal's win32 input handler without TranslateMessage.
    return (Send-TestRawMessage -Window $actual -Message 0x102 -WParam ([IntPtr][int][char]$letter))
}
Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class T4657Burst {
    [DllImport("user32.dll", SetLastError=true)]
    static extern bool PostMessageW(IntPtr hwnd, uint msg, IntPtr wp, IntPtr lp);
    public static bool RestoreAndClick(IntPtr top, IntPtr host, int x, int y) {
        IntPtr xy = (IntPtr)((y << 16) | (x & 0xffff));
        return PostMessageW(top, 7, IntPtr.Zero, IntPtr.Zero) &&
            PostMessageW(host, 0x201, (IntPtr)1, xy) &&
            PostMessageW(host, 0x202, IntPtr.Zero, xy);
    }
}
'@
function Click-AwayAndBack([IntPtr]$top, $target, [int]$x, [int]$y) {
    if (-not (Clear-TestActiveWindow -Window $top)) { return $false }
    if ([int64](Get-TestFocusedWindow -Window $top) -ne 0) { return $false }
    # First activate the window. The additional WM_SETFOCUS immediately before
    # the host click makes its deferred restore compete with that click; all
    # three posts are made in ONE call, without a settle between the posts.
    if (-not (Set-TestActiveWindow -Window $top)) { return $false }
    $r = Get-TestWindowRect -Window ([IntPtr][int64]$target.Hwnd) -Client
    return [T4657Burst]::RestoreAndClick($top, [IntPtr][int64]$target.Hwnd, ($x - $r.Left), ($y - $r.Top))
}
$savedPipe = $env:GHOZTTY_PIPE_SUFFIX
$savedData = $env:LOCALAPPDATA
$root = Join-Path $env:TEMP "ghoztty-t4657-$PID"
$env:GHOZTTY_PIPE_SUFFIX = "-t4657-$PID"
$env:LOCALAPPDATA = Join-Path $root 'app'
$env:GHOZTTY_DEBUG_MARKER = '0'
$script:launches = @()
Reset-TestBody
Start-TestForegroundWatch
try {
    [void](Assert-GhozttyIsolatedBuild -Exe $exe)
    New-Item -ItemType Directory -Force $root | Out-Null
    $port = Resolve-TestPort -Name 'T4657 HTML input page'
    $script:pageJob = Start-Job -ScriptBlock {
        param($port)
        $html = '<!doctype html><html><head><title>typed=none</title></head><body style="margin:0"><input id="target" style="position:absolute;inset:0;width:100vw;height:100vh;box-sizing:border-box;font-size:24px"><script>var f=document.getElementById("target");function receipt(){document.title="typed="+f.value+";focus="+(document.activeElement===f?"target":document.activeElement.tagName)}f.addEventListener("focus",receipt);f.addEventListener("blur",receipt);f.addEventListener("input",receipt)</script></body></html>'
        $payload = [Text.Encoding]::UTF8.GetBytes($html)
        $header = [Text.Encoding]::UTF8.GetBytes("HTTP/1.1 200 OK`r`nContent-Type: text/html`r`nCache-Control: no-store`r`nContent-Length: $($payload.Length)`r`nConnection: close`r`n`r`n")
        $listener = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback, $port)
        $listener.Start()
        while ($true) {
            if (-not $listener.Pending()) { Start-Sleep -Milliseconds 25; continue }
            $client = $listener.AcceptTcpClient()
            try {
                $stream = $client.GetStream()
                $stream.ReadTimeout = 1500
                $buf = New-Object byte[] 8192
                $n = 0
                while ($n -lt $buf.Length) {
                    $count = $stream.Read($buf, $n, $buf.Length - $n)
                    if ($count -eq 0) { break }
                    $n += $count
                    if ([Text.Encoding]::ASCII.GetString($buf, 0, $n).Contains("`r`n`r`n")) { break }
                }
                $stream.Write($header, 0, $header.Length)
                $stream.Write($payload, 0, $payload.Length)
                $stream.Flush()
            } catch {}
            $client.Close()
        }
    } -ArgumentList $port
    if (-not (Wait-For {
        $socket = New-Object Net.Sockets.TcpClient
        try { $socket.Connect([Net.IPAddress]::Loopback, $port); return $true }
        catch { return $false }
        finally { $socket.Close() }
    } 6000)) { Write-TestAssertedNothing -Reason "fixture HTTP server never listened (job $($script:pageJob.State))" }
    $td = New-TestDesktop
    $app = Start-OnTestDesktop -Exe $exe -Arguments @('--config-default-files=false','--session-persistence=false','--confirm-close-surface=true','--undo-timeout=0')
    $top = Wait-TestWindow -ProcessId $app.Pid -Class 'GhozttyWindow'
    if ($top -eq [IntPtr]::Zero) { Write-TestAssertedNothing -Reason 'no test-desktop GhozttyWindow' }
    Assert (-not (Test-TestDesktopLeak -ProcessId $app.Pid)) 'app stays off the user desktop'
    & $exe +split --direction=right --name=view "--view=http://127.0.0.1:$port/" | Out-Null
    if (-not (Wait-For { @(State).Count -eq 2 } 10000)) { Write-TestAssertedNothing -Reason 'split did not appear' }
    $term = @(Get-TestChildWindows -Window $top -Class 'GhozttyTerminal' | Where-Object Visible)[0]
    $hostPane = @(Get-TestChildWindows -Window $top -Class 'GhozttyViewer' | Where-Object Visible)[0]
    if (-not $term -or -not $hostPane) { Write-TestAssertedNothing -Reason 'split HWNDs are missing' }
    $chrome = $null
    for ($i = 0; $i -lt 50 -and -not $chrome; $i++) {
        $allChrome = @(Get-TestChildWindows -Window ([IntPtr][int64]$hostPane.Hwnd) -Class '*' |
            Where-Object { $_.Class -like 'Chrome_WidgetWin_*' })
        $chrome = @($allChrome | Where-Object { $_.Class -eq 'Chrome_WidgetWin_0' -or ($_.Visible -and $_.Width -gt 100) })[0]
        if (-not $chrome) { Start-Sleep -Milliseconds 200 }
    }
    if (-not $chrome) { Write-TestAssertedNothing -Reason "viewer Chromium child is missing; found $($allChrome | Out-String)" }
    $termX = $term.Left + [int]($term.Width / 2); $termY = $term.Top + [int]($term.Height / 2)
    $cx = $hostPane.Left + [int]($hostPane.Width / 2); $cy = $hostPane.Top + [int]($hostPane.Height * 0.35) + 20
    Assert (Click $top $term $termX $termY) 'control: click on terminal delivered'
    if (-not (Wait-For { (FocusedName) -ne 'view' })) { Write-TestAssertedNothing -Reason 'terminal did not take initial focus' }
    $termName = FocusedName
    Write-Host "      initial model=$termName focus=$(Get-TestWindowClass -Window ([IntPtr][int64](Get-TestFocusedWindow -Window $top))) chrome=$($chrome.Hwnd)"
    $base = (& $exe +read "--name=$termName" --lines=20 2>$null | Out-String)
    Assert ($base -notmatch 'T4657') 'terminal receipt marker absent before typing control'
    foreach ($c in 'T4657'.ToCharArray()) { Assert (Press-AtActualFocus $top $c) "control: typed $c at actual terminal focus" }
    Assert (Wait-For { ((& $exe +read "--name=$termName" --lines=20 2>$null | Out-String) -match 'T4657') }) 'control: terminal +read received typed marker'
    if ($script:fail -gt 0) { Write-TestAssertedNothing -Reason 'typing or +read control failed; cannot score viewer non-delivery' }
    # The page is ready only when its document title has crossed the real
    # DocumentTitleChanged -> +list path. This is not an input assertion.
    Write-Host "      leaves: $((@(State) | ForEach-Object { $_.name + '=' + $_.title }) -join ', ')"
    $ready = Wait-For { @((State) | Where-Object { $_.name -eq 'view' -and $_.title -eq 'typed=none' }).Count -eq 1 } 10000
    if (-not $ready) {
        # On a cold WebView2 startup the first navigation can race the HTTP
        # fixture. Reload once, before any input is tested; never infer a
        # product result from a page that did not render its initial title.
        Write-Host "      initial page not ready; fixture job=$($script:pageJob.State), reloading viewer once"
        & $exe +reload --target=view | Out-Null
        $ready = Wait-For { @((State) | Where-Object { $_.name -eq 'view' -and $_.title -eq 'typed=none' }).Count -eq 1 } 12000
    }
    if (-not $ready) { Write-TestAssertedNothing -Reason "HTML page never loaded; leaves $((@(State) | ForEach-Object { $_.name + '=' + $_.title }) -join ', ')" }
    Assert (Click-AwayAndBack $top $hostPane $cx $cy) 'one composition-host input click queued after restore'
    Assert (Wait-For { @((State) | Where-Object { $_.name -eq 'view' -and $_.title -eq 'typed=;focus=target' }).Count -eq 1 } 1500) 'one click focused the HTML input itself'
    $immediateModel = FocusedName
    $immediateFocus = [int64](Get-TestFocusedWindow -Window $top)
    Write-Host "      immediate: model=$immediateModel focus=$immediateFocus class=$(Get-TestWindowClass -Window ([IntPtr]$immediateFocus)); page=$(@((State) | Where-Object name -eq 'view')[0].title)"
    Assert ((Get-TestWindowClass -Window ([IntPtr]$immediateFocus)) -like 'Chrome_WidgetWin_*') 'immediate keyboard focus is inside the viewer, not terminal'
    Assert (Press-AtActualFocus $top 'q') 'typed q at the actual GUI-thread focus, not the nominated viewer'
    Assert (Wait-For { @((State) | Where-Object { $_.name -eq 'view' -and $_.title -eq 'typed=q;focus=target' }).Count -eq 1 } 3500) "immediate q reached HTML input (model $immediateModel)"
    Assert ((FocusedName) -eq 'view') 'immediate pane model selects viewer'
    $beforeTerminal = (& $exe +read "--name=$termName" --lines=20 2>$null | Out-String)
    Assert ($beforeTerminal -match 'T4657' -and $beforeTerminal -notmatch 'T4657q') 'terminal kept receipt marker but not immediate q'
    Start-Sleep -Milliseconds 1200 # settle: sample again after a fixed quiet interval to catch a late focus steal
    $late = FocusedName; $lateFocus = [int64](Get-TestFocusedWindow -Window $top)
    Write-Host "      delayed: model=$late focus=$lateFocus class=$(Get-TestWindowClass -Window ([IntPtr]$lateFocus)); page=$(@((State) | Where-Object name -eq 'view')[0].title)"
    Assert ((Get-TestWindowClass -Window ([IntPtr]$lateFocus)) -like 'Chrome_WidgetWin_*') 'delayed keyboard focus is inside viewer'
    Assert (Press-AtActualFocus $top 'z') 'typed z at the delayed actual GUI-thread focus'
    Assert (Wait-For { @((State) | Where-Object { $_.name -eq 'view' -and $_.title -eq 'typed=qz;focus=target' }).Count -eq 1 } 3500) "delayed z reached HTML input (model $late)"
    Assert ($late -eq 'view') 'delayed model still selects viewer'
    $afterTerminal = (& $exe +read "--name=$termName" --lines=20 2>$null | Out-String)
    Assert ($afterTerminal -match 'T4657' -and $afterTerminal -notmatch 'T4657q' -and $afterTerminal -notmatch 'T4657z') 'terminal kept receipt marker but no q or z'
    # Reverse control: one click back into the terminal after the same
    # deactivation. The receipt is a new typed character at the actual HWND,
    # not an IPC +send-keys aimed directly at the terminal.
    Assert (Click-AwayAndBack $top $term $termX $termY) 'reverse: one terminal click queued after deactivation'
    Assert (Wait-For { (FocusedName) -eq $termName -and
        (Get-TestWindowClass -Window ([IntPtr][int64](Get-TestFocusedWindow -Window $top))) -eq 'GhozttyTerminal' }) 'reverse: model and keyboard focus both return to terminal'
    Assert (Press-AtActualFocus $top 'v') 'reverse: typed at actual terminal keyboard focus'
    Assert (Wait-For { ((& $exe +read "--name=$termName" --lines=20 2>$null | Out-String) -match 'T4657[^\r\n]*v') }) 'reverse: terminal +read receives post-click key'
    # T4662: the native address field is a separate focus route from the HTML
    # input. The EDIT must retain both keyboard focus and its full selection
    # while +list moves its selected-pane bit off the terminal sibling.
    $nav = @(Get-TestChildWindows -Window ([IntPtr][int64]$hostPane.Hwnd) -Class 'GhozttyViewerNav' | Where-Object Visible)[0]
    $edit = if ($nav) { @(Get-TestChildWindows -Window ([IntPtr][int64]$nav.Hwnd) -Class 'Edit')[0] } else { $null }
    if (-not $edit) { Write-TestAssertedNothing -Reason 'viewer native address EDIT is missing' }
    $navX = $nav.Left + [int]($nav.Width / 2)
    $navY = $nav.Top + [int]($nav.Height / 2)
    function AddressSelection {
        $packed = [int64](Invoke-TestMessage -Window ([IntPtr][int64]$edit.Hwnd) -Message 0x00B0)
        return @(($packed -band 0xffff), (($packed -shr 16) -band 0xffff))
    }
    foreach ($deactivated in @($true, $false)) {
        $mode = if ($deactivated) { 'deactivated' } else { 'already active' }
        Assert (Click $top $term $termX $termY) "address $mode`: terminal setup click"
        Assert (Wait-For { (FocusedName) -eq $termName }) "address $mode`: terminal selected before address click"
        $clicked = if ($deactivated) { Click-AwayAndBack $top $nav $navX $navY } else { Click $top $nav $navX $navY }
        Assert $clicked "address $mode`: native field clicked without clicking page"
        Assert (Wait-For { [int64](Get-TestFocusedWindow -Window $top) -eq [int64]$edit.Hwnd }) "address $mode`: EDIT owns actual keyboard focus"
        $selText = [string](Get-TestControlText -Control ([IntPtr][int64]$edit.Hwnd))
        $sel = @(AddressSelection)
        Assert ($selText.Length -gt 0 -and $sel[0] -eq 0 -and $sel[1] -eq $selText.Length) "address $mode`: full address remains selected ($($sel[0])..$($sel[1]) of $($selText.Length))"
        Assert (Wait-For { (FocusedName) -eq 'view' }) "address $mode`: +list selects viewer while EDIT has focus"
        $pageBeforeType = [string](@(State | Where-Object name -eq 'view')[0].title)
        Assert ($pageBeforeType -match '^typed=qz;focus=') "address $mode`: HTML input has nonempty typed=qz receipt before EDIT typing"
        Assert (Press-AtActualFocus $top 'q') "address $mode`: type q at actual EDIT focus"
        Assert (Wait-For { (Get-TestControlText -Control ([IntPtr][int64]$edit.Hwnd)) -eq 'q' }) "address $mode`: selection replaced in EDIT"
        $pageAfterType = [string](@(State | Where-Object name -eq 'view')[0].title)
        Assert ($pageAfterType -match '^typed=qz;focus=' -and $pageAfterType -eq $pageBeforeType) "address $mode`: HTML input kept its nonempty receipt without q"
        $terminalAfterType = (& $exe +read "--name=$termName" --lines=20 2>$null | Out-String)
        Assert ($terminalAfterType -match 'T4657[^\r\n]*v' -and $terminalAfterType -notmatch 'T4657[^\r\n]*vq') "address $mode`: terminal kept T4657v without q"
        Assert (Send-TestKeys -Window $top -Target ([IntPtr][int64]$edit.Hwnd) -Key Escape) "address $mode`: Escape at EDIT"
        Assert (Wait-For { (Get-TestControlText -Control ([IntPtr][int64]$edit.Hwnd)) -eq $selText }) "address $mode`: Escape restored the address"
        Assert ((FocusedName) -eq 'view') "address $mode`: Escape leaves viewer selected"
        Assert (Click $top $term $termX $termY) "address $mode`: reverse terminal click"
        Assert (Wait-For { (FocusedName) -eq $termName -and
            (Get-TestWindowClass -Window ([IntPtr][int64](Get-TestFocusedWindow -Window $top))) -eq 'GhozttyTerminal' }) "address $mode`: terminal model and keyboard focus restored"
    }
    # Keyboard route from viewer content: Ctrl+L must also select the pane
    # without stealing focus back from the EDIT it opened.
    Assert (Click $top $hostPane $cx $cy) 'address keyboard: viewer content clicked'
    Assert (Wait-For { (FocusedName) -eq 'view' }) 'address keyboard: viewer selected before Ctrl+L'
    $contentFocus = [IntPtr][int64](Get-TestFocusedWindow -Window $top)
    Assert (Send-TestViewerChord -Window $top -Target $contentFocus -Modifiers @('ctrl') -Key L) 'address keyboard: Ctrl+L delivered to viewer'
    Assert (Wait-For { [int64](Get-TestFocusedWindow -Window $top) -eq [int64]$edit.Hwnd }) 'address keyboard: Ctrl+L focused EDIT'
    $keyboardSel = @(AddressSelection)
    $keyboardText = [string](Get-TestControlText -Control ([IntPtr][int64]$edit.Hwnd))
    Assert ($keyboardText.Length -gt 0 -and $keyboardSel[0] -eq 0 -and $keyboardSel[1] -eq $keyboardText.Length -and (FocusedName) -eq 'view') 'address keyboard: selection and viewer model survive Ctrl+L'
    Assert (Click $top $term $termX $termY) 'address keyboard: return to terminal'
    Assert (Wait-For { (FocusedName) -eq $termName }) 'address keyboard: terminal selected again'
    # Header is drawn in the top-level client's band immediately above the
    # viewer host. Aim at the label third, not the close or maximize buttons.
    $dpi = [int](Get-TestWindowDpi -Window $top)
    if ($dpi -le 0) { $dpi = 96 }
    $hx = $hostPane.Left + [int]($hostPane.Width / 3)
    $hy = $hostPane.Top - (Get-TestChromeDip -Dip 15 -Scale ($dpi / 96.0))
    Assert (Click-AwayAndBack $top ([pscustomobject]@{ Hwnd = [int64]$top }) $hx $hy) 'header: one viewer header click after deactivation'
    $headerFocus = Wait-For { (FocusedName) -eq 'view' -and
        ((Get-TestWindowClass -Window ([IntPtr][int64](Get-TestFocusedWindow -Window $top))) -like 'Chrome_WidgetWin_*' -or
         (Get-TestWindowClass -Window ([IntPtr][int64](Get-TestFocusedWindow -Window $top))) -eq 'GhozttyViewer') }
    Assert $headerFocus 'header: model and keyboard focus agree on viewer, not terminal'
    Assert (Click-AwayAndBack $top $term $termX $termY) 'close setup: terminal focused last before viewer'
    Assert (Wait-For { (FocusedName) -eq $termName }) 'close setup: model selects terminal before viewer activation'
    # Separate activation for the close shortcut: inspect the unmodified GUI
    # focus first. The existing cross-process chord helper calls SetFocus on its
    # target, so this CTRL+W leg is explicitly RE-TARGETED chord verification,
    # not proof that input-desktop Ctrl+W routes from untouched focus.
    Assert (Click-AwayAndBack $top $hostPane $cx $cy) 'close leg: one viewer click after a fresh deactivation'
    $chromeReady = Wait-For { (FocusedName) -eq 'view' -and
        (Get-TestWindowClass -Window ([IntPtr][int64](Get-TestFocusedWindow -Window $top))) -like 'Chrome_WidgetWin_*' }
    Assert $chromeReady 'close leg: unmodified GUI focus and pane model agree on viewer before Ctrl+W'
    if ($chromeReady) {
        $actual = [IntPtr][int64](Get-TestFocusedWindow -Window $top)
        Assert (Send-TestViewerChord -Window $top -Target $actual -Modifiers @('ctrl') -Key W) 'close leg: re-targeted Ctrl+W delivered at verified viewer HWND'
        Assert (Wait-For { @(State).Count -eq 1 -and (FocusedName) -eq $termName } 7000) 'close leg: Ctrl+W removed viewer, not terminal'
        $survives = (& $exe +read "--name=$termName" --lines=20 2>$null | Out-String)
        Assert ($survives -match 'T4657' -and $survives -match 'T4657[^\r\n]*v') 'close leg: terminal remains readable with its typed receipt'
        Assert (@(Get-TestWindows -ProcessId $app.Pid -Class 'GhozttyConfirmDialog').Count -eq 0) 'close leg: no process-close confirmation appeared'
        # A retained transcript alone would also pass after the shell exited.
        Assert (Press-AtActualFocus $top 'k') 'close leg: typed at the remaining keyboard target'
        Assert (Wait-For { ((& $exe +read "--name=$termName" --lines=20 2>$null | Out-String) -match 'T4657vk') }) 'close leg: same shell still echoes new input'
    }
    Complete-TestBody
} catch {
    $script:fail++
    Write-Host "FAIL  run interrupted: $($_.Exception.Message) at line $($_.InvocationInfo.ScriptLineNumber)"
} finally {
    $script:launches = @(Get-TestLaunchedPids)
    if ($script:pageJob) { Stop-Job $script:pageJob -ErrorAction SilentlyContinue; Remove-Job $script:pageJob -Force -ErrorAction SilentlyContinue }
    Remove-TestDesktop
    [void](Stop-RepoGhoztty -Exe $exe -SettleMs 700)
    $env:LOCALAPPDATA = $savedData
    $env:GHOZTTY_PIPE_SUFFIX = $savedPipe
}
$seen = @(Stop-TestForegroundWatch)
Assert ($seen.Count -gt 0) 'foreground watcher sampled the user desktop'
Assert (@($script:launches | Where-Object { $seen -contains $_ }).Count -eq 0) 'no test app appeared foreground on user desktop'
if ($script:fail -eq 0) {
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $repo 'scripts\guard-due.ps1') `
        update -Guard viewer-activation-focus -Repo $repo 2>&1 | ForEach-Object { Write-Host "  $_" }
}
Write-TestVerdict -Label 'T4657 VIEWER ACTIVATION FOCUS' -Pass $script:pass -Fail $script:fail
