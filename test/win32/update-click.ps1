# T4415 acceptance: an Update click ALWAYS ends in something the user can see,
# and the log names which thing it was.
#
# The user report: "clicking update does not update when we have things
# running. it just sits there and nothing happens." The log held not one line
# from any of those clicks. The "Install and Restart" confirmation hung off the
# app's FIRST window, not the one clicked, and the dialog centers on its owner:
# with several windows open and the first one minimized, the question opened
# at the minimized window's parking spot (-32000,-32000), off every screen,
# while the window the user was looking at stayed enabled and silent. A second
# click then stacked a second invisible modal on the first.
#
# Sections:
#   A. a staged update, three windows open, the FIRST one minimized
#   B. the click raises exactly one confirm, ON SCREEN, owned by a window that
#      is not minimized, and logs `update-click: confirm shown`
#   C. a second click while it is open raises no second dialog and logs
#      `update-click: confirm already open`
#   D. "Later" closes it and the app records the deferral
#
# It reuses update-consent.ps1's fixture: a fake feed offering win-v9.9.9 with
# an 8 KB MSI-signed package, pre-downloaded by the default `auto-update =
# download` policy, the app running out of an applier sandbox copy on a
# BACKGROUND desktop. Nothing here presses "Install and Restart" (that path is
# update-consent.ps1 section D), so no applier runs.
#
# -NegativeControl skips the click in section B, so there is no dialog and no
# `update-click:` line - the shape of the reported bug - and the run MUST go red.
#
#   powershell -NoProfile -File test\win32\update-click.ps1
param(
    [string]$Exe,
    [switch]$NegativeControl,
    [switch]$Interactive
)
$ErrorActionPreference = 'Continue'
$repo = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
if (-not $Exe) { $Exe = Join-Path $repo 'zig-out\bin\ghoztty.exe' }
if (-not (Test-Path $Exe)) { Write-Host "SETUP FAIL: $Exe missing (zig build first)"; exit 1 }

. (Join-Path $PSScriptRoot 'lib\CleanSlate.ps1')
$env:GHOZTTY_NO_STARTUP_ESCAPE = '1'
. (Join-Path $PSScriptRoot 'lib\Isolation.ps1')
. (Join-Path $PSScriptRoot 'lib\TestDesktop.ps1')
. (Join-Path $PSScriptRoot 'lib\TestScore.ps1')
. (Join-Path $PSScriptRoot 'lib\ApplierSandbox.ps1')
[void](Set-GhozttyTestIsolation -Tag 't4415')
Assert-GhozttyIsolatedBuild -Exe $Exe | Out-Null

$script:pass = 0
$script:fail = 0
function Assert([bool]$cond, [string]$label) {
    if ($cond) { $script:pass++; Write-Host "PASS  $label" }
    else { $script:fail++; Write-Host "FAIL  $label" -ForegroundColor Red }
}

trap { Restore-RepoBuild -ExePath $Exe; break }

# ------------------------------------------------------------------ fixtures

$work = Join-Path $env:TEMP "ghoztty-t4415-$PID"
Remove-Item -Recurse -Force $work -ErrorAction SilentlyContinue
New-Item -ItemType Directory -Force $work | Out-Null

$staging = Join-Path $env:LOCALAPPDATA 'ghoztty\updates-debug'
$stagedMsi = Join-Path $staging 'Ghoztty-9.9.9-x64.msi'

$assetDir = Join-Path $work 'download\win-v9.9.9'
New-Item -ItemType Directory -Force $assetDir | Out-Null
$msiPath = Join-Path $assetDir 'Ghoztty-9.9.9-x64.msi'
$bytes = New-Object byte[] 8192
[Array]::Copy([byte[]](0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1), $bytes, 8)
[IO.File]::WriteAllBytes($msiPath, $bytes)
$msiUrl = 'file:///' + ($msiPath -replace '\\', '/')
$feedPath = Join-Path $work 'feed.json'
[IO.File]::WriteAllText($feedPath,
    '[{"tag_name":"v1.17.0","assets":[]},' +
    '{"tag_name":"win-v9.9.9","assets":[{"browser_download_url":"' + $msiUrl + '"}]}]')
$feedUrl = 'file:///' + ($feedPath -replace '\\', '/')

# WM_APP_TRAY = WM_APP+3; uID 2 is the update balloon; the click event is
# NIN_BALLOONUSERCLICK (see update-consent.ps1).
$WM_APP_TRAY = 0x8003
$NIN_BALLOONUSERCLICK = 0x0405
$UID_UPDATE = 2

$script:appLog = Join-Path $work 'app.log'
function Get-AppLog { if (Test-Path $script:appLog) { [string](Get-Content -LiteralPath $script:appLog -Raw -ErrorAction SilentlyContinue) } else { '' } }
function Wait-Log([string]$Pattern, [int]$TimeoutMs = 20000) {
    for ($t = 0; $t -lt $TimeoutMs; $t += 250) {
        if ((Get-AppLog) -match $Pattern) { return $true }
        Start-Sleep -Milliseconds 250
    }
    return $false
}
function Get-Dialogs { return @(Get-TestWindows -ProcessId $script:appPid -Class 'GhozttyConfirmDialog') }
function Wait-Dialog([int]$TimeoutMs = 10000) {
    for ($t = 0; $t -lt $TimeoutMs; $t += 200) {
        $d = @(Get-Dialogs)
        if ($d.Count -gt 0) { return [IntPtr]$d[0].Hwnd }
        Start-Sleep -Milliseconds 200
    }
    return [IntPtr]::Zero
}
function Wait-NoDialog([int]$TimeoutMs = 5000) {
    for ($t = 0; $t -lt $TimeoutMs; $t += 200) {
        if (@(Get-Dialogs).Count -eq 0) { return $true }
        Start-Sleep -Milliseconds 200
    }
    return $false
}
function Get-DialogButton([IntPtr]$Dialog, [string]$Label) {
    return @(Get-TestChildWindows -Window $Dialog -Class 'Button') |
        Where-Object { (Get-TestControlText -Control ([IntPtr]$_.Hwnd)) -eq $Label } |
        Select-Object -First 1
}
function Send-BalloonClick {
    return (Send-TestRawMessage -Window $script:msgWnd -Message ([uint32]$WM_APP_TRAY) `
            -WParam ([IntPtr]$UID_UPDATE) -LParam ([IntPtr]$NIN_BALLOONUSERCLICK))
}
function Wait-WindowCount([int]$N, [int]$TimeoutMs = 20000) {
    for ($t = 0; $t -lt $TimeoutMs; $t += 250) {
        if (@(Get-TestWindows -ProcessId $script:appPid).Count -ge $N) { return $true }
        Start-Sleep -Milliseconds 250
    }
    return $false
}
# Minimized = WS_MINIMIZE (0x20000000) in the style. Asked of Windows, not read
# off the rect: on the interactive desktop a minimized window parks at
# (-32000,-32000), on a shell-less background desktop at the bottom-left
# corner - either way, centering a dialog on it puts the dialog off screen.
function Test-Minimized([IntPtr]$h) { return (([int64](Get-TestWindowStyle -Window $h)) -band 0x20000000) -ne 0 }
function Test-Parked($r) { return ($r.Left -le -30000 -or $r.Top -le -30000) }

# ------------------------------------------------------------------- driver

[void](Stop-RepoGhoztty -Exe $Exe -AppOnly -SettleMs 500)
if (Test-Path $staging) { Remove-Item -Recurse -Force $staging -ErrorAction SilentlyContinue }
Remove-Item (Join-Path $env:LOCALAPPDATA 'ghoztty\update_check_at') -ErrorAction SilentlyContinue
$sandbox = New-ApplierSandbox -Exe $Exe -Root $work

Start-TestForegroundWatch
$td = New-TestDesktop -Interactive:$Interactive

try {

$env:GHOZTTY_UPDATE_URL = $feedUrl
$env:GHOZTTY_UPDATE_MSI_CODE = '0'
Remove-Item Env:GHOZTTY_UPDATE_AUTO_APPLY -ErrorAction SilentlyContinue

# ---------------------- A: staged update, three windows, the first minimized
Write-Host '== A: a staged update with three windows open and the first one minimized'
$script:app = Start-OnTestDesktop -Exe $sandbox.Exe -Arguments @('--session-persistence=false') -StdErr $script:appLog
$script:appPid = $script:app.Pid
Assert (Wait-WindowCount 1) 'the first window opened'
$first = @(Get-TestWindows -ProcessId $script:appPid)
$firstHwnd = if ($first.Count -gt 0) { [IntPtr]$first[0].Hwnd } else { [IntPtr]::Zero }
Assert (Wait-Log 'update staged for win-v9\.9\.9') 'the package was pre-downloaded and staged'
Assert (Wait-Log 'showing update balloon for win-v9\.9\.9') 'the update balloon was shown'
$script:msgWnd = Find-TestMessageWindow -ProcessId $script:appPid
Assert ($script:msgWnd -ne [IntPtr]::Zero) "the app's message-only window was found"

foreach ($n in @('t4415w2', 't4415w3')) {
    $r = Invoke-OnTestDesktop -Exe $Exe -Arguments @('+new-window', "--name=$n") -TimeoutSec 20
    Assert ((-not $r.TimedOut) -and $r.ExitCode -eq 0) "+new-window --name=$n answered (exit $($r.ExitCode))"
}
Assert (Wait-WindowCount 3) 'three windows are open'
if ($firstHwnd -ne [IntPtr]::Zero) {
    [void](Send-TestSysCommand -Window $firstHwnd -Command minimize)
    for ($t = 0; $t -lt 5000 -and -not (Test-Minimized $firstHwnd); $t += 100) { Start-Sleep -Milliseconds 100 }
}
Assert ($firstHwnd -ne [IntPtr]::Zero -and (Test-Minimized $firstHwnd)) 'the first window is minimized'
Assert (@(Get-Dialogs).Count -eq 0) 'no dialog is open before the click'

# ------------------------------------------- B: the click shows the confirm
Write-Host '== B: the click raises one confirm, on screen, on a shown window'
if ($NegativeControl) {
    Write-Host 'NEGATIVE CONTROL: no click - no dialog and no update-click line; this run MUST fail'
} else {
    Assert (Send-BalloonClick) 'the click was delivered'
}
$dlg = Wait-Dialog
Assert ($dlg -ne [IntPtr]::Zero) 'the click raised a confirm dialog'
Assert (Wait-Log 'update-click: confirm shown' 5000) 'the log names the outcome: update-click: confirm shown'
if ($dlg -ne [IntPtr]::Zero) {
    $dr = Get-TestWindowRect -Window $dlg
    Assert (-not (Test-Parked $dr)) "the dialog is on screen, not at the minimized window's parking spot (rect $($dr.Left),$($dr.Top))"
    $wa = Get-TestWorkArea
    $cx = [int](($dr.Left + $dr.Right) / 2); $cy = [int](($dr.Top + $dr.Bottom) / 2)
    Assert ($cx -ge $wa.Left -and $cx -le $wa.Right -and $cy -ge $wa.Top -and $cy -le $wa.Bottom) "the dialog's center ($cx,$cy) is inside the work area"
    $owner = [IntPtr](Get-TestWindowOwner -Window $dlg)
    Assert ($owner -ne [IntPtr]::Zero) 'the dialog has an owner window'
    if ($owner -ne [IntPtr]::Zero) {
        $or = Get-TestWindowRect -Window $owner
        Assert (-not (Test-Minimized $owner) -and -not (Test-Parked $or)) "its owner is a shown, not minimized, window (rect $($or.Left),$($or.Top))"
        Assert ($owner -ne $firstHwnd) 'its owner is not the minimized first window the old code always picked'
        Assert (-not (Test-TestWindowEnabled -Window $owner)) 'the owner is disabled while the question is open (it is modal to the window it is on)'
    }
    Assert ($null -ne (Get-DialogButton $dlg 'Install and Restart')) 'it is the Install and Restart confirmation'
}

# ------------------------------------- C: a second click raises no second one
Write-Host '== C: a second click while it is open'
if (-not $NegativeControl) { Assert (Send-BalloonClick) 'the second click was delivered' }
Assert (Wait-Log 'update-click: confirm already open' 5000) 'the log names it: update-click: confirm already open'
# settle: proving an ABSENCE - a second dialog would appear within this window
Start-Sleep -Milliseconds 800
Assert (@(Get-Dialogs).Count -eq 1) "exactly one confirm dialog is open (got $(@(Get-Dialogs).Count))"

# --------------------------------------------------------- D: Later closes it
Write-Host '== D: Later closes it'
$later = if ($dlg -ne [IntPtr]::Zero) { Get-DialogButton $dlg 'Later' } else { $null }
if ($later) { [void](Send-TestControlClick -Control ([IntPtr]$later.Hwnd)) }
Assert (Wait-NoDialog) 'the dialog closed on Later'
Assert (Wait-Log 'update: user deferred win-v9\.9\.9' 5000) 'the app recorded the deferral'
Assert ((Get-AppLog) -notmatch 'update apply: ARMED') 'nothing was armed'
Assert (-not $script:app.Process.HasExited) 'the terminal is still running'
Assert (Test-Path $stagedMsi) 'the package is still staged'

Complete-TestBody

} catch {
    $script:fail++
    Write-Host "FAIL  the run terminated: $($_.Exception.Message)" -ForegroundColor Red
    Write-Host "      at $($_.InvocationInfo.ScriptLineNumber): $($_.InvocationInfo.Line.Trim())"
} finally {
    Write-Host '== teardown'
    Remove-Item Env:GHOZTTY_UPDATE_URL -ErrorAction SilentlyContinue
    Remove-Item Env:GHOZTTY_UPDATE_MSI_CODE -ErrorAction SilentlyContinue
    Restore-ApplierSandboxEnv -Sandbox $sandbox
    $script:launched = @(Get-TestLaunchedPids)
    [void](Stop-ApplierSandbox -Sandbox $sandbox)
    Remove-TestDesktop
    [void](Stop-RepoGhoztty -Exe $Exe -AppOnly -SettleMs 500)
    Restore-RepoBuild -ExePath $Exe
    if (Test-Path $staging) { Remove-Item -Recurse -Force $staging -ErrorAction SilentlyContinue }
}

$fgSeen = @(Stop-TestForegroundWatch)
if (-not $Interactive -and $env:GHOZTTY_TEST_INTERACTIVE -ne '1') {
    Assert ($fgSeen.Count -gt 0) 'the foreground watcher actually sampled (negative control)'
    $leaked = @($script:launched | Where-Object { $fgSeen -contains $_ })
    Assert ($leaked.Count -eq 0) 'no app this run started ever became foreground on the interactive desktop'
}

Write-Host ''
if ($script:fail -eq 0) { Remove-Item -Recurse -Force $work -ErrorAction SilentlyContinue }
else { Write-Host "logs kept in $work" }

if ($script:fail -eq 0 -and -not $NegativeControl) {
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot '..\..\scripts\guard-due.ps1') `
        update -Guard update-click -Repo $repo 2>&1 |
        ForEach-Object { Write-Host "  $_" }
}

Write-TestVerdict -Pass $script:pass -Fail $script:fail
