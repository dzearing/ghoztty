# T4147 acceptance: a quit-to-install whose teardown hangs still ends, so the
# update installs and the app comes back.
#
# THE DEFECT. T4144 bounded the one teardown hang seen in the field (the IPC
# drain). But App.terminate joins and waits on a dozen other things - config
# watchers, the frame clock, every window's viewers and WebView2, the agent
# link - and any one of them hanging left the same half-quit: windows up, IPC
# dead, the applier giving up after two minutes, nothing installed and nothing
# reopened.
#
# THE FIX (src/apprt/win32/quit_deadline.zig + App.zig armQuitDeadline): a quit
# that the applier (or the restart's relaunch guard) is waiting on arms ONE
# deadline over all of teardown. Teardown marks each stage as it goes; past
# quit_deadline.budget_ms (30 s) the watchdog logs the stage it is stuck in and
# ends the process.
#
# HOW IT IS REPRODUCED. The Debug seam GHOZTTY_TEST_TEARDOWN_STALL=<stage>
# parks teardown in that stage forever. `windows` is the stage the summary
# names first (viewer/WebView2 teardown) and is NOT the IPC drain, so T4144's
# bound cannot be what frees it. The auto-install path is driven exactly as
# update-auto-apply.ps1 drives it: a copy of the build in a scratch install
# directory, a file:// feed, a fake package, GHOZTTY_UPDATE_MSI_CODE=0 so the
# applier acts on "msiexec succeeded" without running it.
#
# Sections:
#   A  stalled in `windows`: the deadline ends the quit (not before ~30 s, well
#      inside the applier's 2 min), names the stage, and the applier reopens
#   B  NEGATIVE CONTROL: the same stall with GHOZTTY_TEST_QUIT_DEADLINE_OFF=1
#      is still alive at 50 s - the half-quit this task exists to end
#   C  a healthy auto-install arms the deadline and exits long before it, and
#      the deadline never fires on it
#   D  stalled in `agent_link` (after every window is gone): the same rescue,
#      and the log names that stage instead
#   E  T4371: an ORDINARY quit (last window closed, no update) stalled in
#      `config_watch` is ended by the deadline too; E2 the deadline-off
#      control is still half-quit; E3 a healthy plain quit never meets it
# persistence: on throughout - a running app only installs itself silently
# with persistence on (update_auto_apply.decide), which is the user's shape.
param([string]$ExePath)

. (Join-Path $PSScriptRoot 'lib\CleanSlate.ps1')
$env:GHOZTTY_NO_STARTUP_ESCAPE = '1'
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'lib\Isolation.ps1')
. (Join-Path $PSScriptRoot 'lib\TestDesktop.ps1')
. (Join-Path $PSScriptRoot 'lib\TestScore.ps1')
[void](Set-GhozttyTestIsolation -Tag 't4147' -ReleaseSandbox)
$repo = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
$exe = Join-Path $repo 'zig-out\bin\ghoztty.exe'
if ($ExePath) { $exe = $ExePath }
if (-not (Test-Path $exe)) { Write-Host "SETUP FAIL: $exe missing (zig build first)"; exit 1 }
Assert-GhozttyIsolatedBuild -Exe $exe | Out-Null

. (Join-Path $PSScriptRoot 'lib\ApplierSandbox.ps1')
trap { Restore-RepoBuild -ExePath $exe; break }

$td = New-TestDesktop

$script:pass = 0
$script:fail = 0
function Assert([bool]$cond, [string]$label) {
    if ($cond) { $script:pass++; Write-Host "PASS  $label" }
    else { $script:fail++; Write-Host "FAIL  $label" -ForegroundColor Red }
}

# The deadline, from src\apprt\win32\quit_deadline.zig budget_ms.
$budgetMs = 30000
# The applier's wait, update_apply.max_app_wait_ms.
$applierWaitMs = 120000

# ---------------------------------------------------------------- fixtures
$work = Join-Path $env:TEMP "ghoztty-t4147-$PID"
Remove-Item -Recurse -Force $work -ErrorAction SilentlyContinue
New-Item -ItemType Directory -Force $work | Out-Null

$sandbox = New-ApplierSandbox -Exe $exe -Root $work
$appExe = $sandbox.Exe
$agentSrc = Join-Path (Split-Path $exe -Parent) 'ghoztty-agent.exe'
if (Test-Path $agentSrc) { Copy-Item $agentSrc (Join-Path $sandbox.Dir 'ghoztty-agent.exe') -Force }

$staging = Join-Path $env:LOCALAPPDATA 'ghoztty\updates-debug'
$attemptFile = Join-Path $env:LOCALAPPDATA 'ghoztty\update-auto-apply-debug.txt'
$offerFile = Join-Path $env:LOCALAPPDATA 'ghoztty\update-offer-debug.txt'

$assetDir = Join-Path $work 'download\win-v9.9.9'
New-Item -ItemType Directory -Force $assetDir | Out-Null
$msiPath = Join-Path $assetDir 'Ghoztty-9.9.9-x64.msi'
$bytes = New-Object byte[] 8192
[Array]::Copy([byte[]](0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1), $bytes, 8)
[IO.File]::WriteAllBytes($msiPath, $bytes)
$msiUrl = 'file:///' + ($msiPath -replace '\\', '/')
$feedPath = Join-Path $work 'feed.json'
[IO.File]::WriteAllText($feedPath, '[{"tag_name":"win-v9.9.9","assets":[{"browser_download_url":"' + $msiUrl + '"}]}]')
$feedUrl = 'file:///' + ($feedPath -replace '\\', '/')

function Reset-UpdateState {
    [void](Stop-ApplierSandbox -Sandbox $sandbox)
    # The applier itself runs out of the staging directory; a negative control
    # leaves one waiting on the app it was armed for.
    if (Test-Path $staging) { [void](Stop-HarnessGhoztty -Root $staging -SettleMs 300) }
    foreach ($f in @($attemptFile, $offerFile, (Join-Path $env:LOCALAPPDATA 'ghoztty\update_check_at'))) {
        Remove-Item $f -Force -ErrorAction SilentlyContinue
    }
    if (Test-Path $staging) { Remove-Item -Recurse -Force $staging -ErrorAction SilentlyContinue }
}

# One auto-install launch. Returns the log, whether the app exited on its own
# inside $WatchSecs, how long that took, and how many sandbox processes there
# were afterwards (the applier's relaunch is one of them).
function Invoke-Case {
    param(
        [string]$Label,
        [hashtable]$Env = @{},
        [int]$WatchSecs = 60
    )
    $errFile = Join-Path $work "$Label.err.txt"
    Remove-Item $errFile -ErrorAction SilentlyContinue
    $all = @{
        GHOZTTY_UPDATE_URL                = $feedUrl
        GHOZTTY_UPDATE_AUTO_APPLY         = '1'
        GHOZTTY_UPDATE_AUTO_APPLY_TICK_MS = '1000'
        GHOZTTY_UPDATE_MSI_CODE           = '0'
        GHOZTTY_UPDATE_FULLSCREEN         = '2'
        GHOZTTY_UPDATE_IDLE_MS            = '600000'
        GHOZTTY_TEST_TEARDOWN_STALL       = $null
        GHOZTTY_TEST_QUIT_DEADLINE_OFF    = $null
    }
    foreach ($k in $Env.Keys) { $all[$k] = $Env[$k] }
    $saved = @{}
    foreach ($k in $all.Keys) {
        $saved[$k] = [Environment]::GetEnvironmentVariable($k, 'Process')
        if ($null -eq $all[$k]) { [Environment]::SetEnvironmentVariable($k, $null, 'Process') }
        else { [Environment]::SetEnvironmentVariable($k, [string]$all[$k], 'Process') }
    }
    $exited = $false
    $quitMs = -1
    try {
        $app = Start-OnTestDesktop -Exe $appExe -Arguments @('--session-persistence=true') -StdErr $errFile
        $deadline = (Get-Date).AddSeconds($WatchSecs)
        $armedAt = $null
        # Time the quit from the moment the applier was armed (the log line),
        # which is when the deadline starts - not from launch.
        while ((Get-Date) -lt $deadline) {
            if ($app.Process.WaitForExit(250)) { $exited = $true; break }
            if (-not $armedAt -and (Test-Path $errFile)) {
                $t = ''
                # The app holds its stderr open for writing: a plain
                # ReadAllText is refused, so open it sharing read AND write.
                try {
                    $fs = [IO.File]::Open($errFile, 'Open', 'Read', 'ReadWrite')
                    try { $t = (New-Object IO.StreamReader($fs)).ReadToEnd() } finally { $fs.Dispose() }
                } catch {}
                if ($t -match 'applier armed, quitting to install') { $armedAt = Get-Date }
            }
        }
        if ($exited -and $armedAt) { $quitMs = [int]((Get-Date) - $armedAt).TotalMilliseconds }
        elseif ($exited -and (Test-Path $errFile) -and ([IO.File]::ReadAllText($errFile) -match 'applier armed, quitting to install')) {
            # Armed and gone between two polls: the whole quit took at most one
            # poll interval.
            $quitMs = 250
        }
        if (-not $exited) { try { $app.Process.Kill() } catch {} }
    } finally {
        foreach ($k in $saved.Keys) { [Environment]::SetEnvironmentVariable($k, $saved[$k], 'Process') }
    }
    # The applier waits for the app, then relaunches it out of the sandbox:
    # wait for that relaunch to appear (bounded) rather than a fixed nap.
    $sandboxDir = $sandbox.Dir
    $relaunchBy = (Get-Date).AddSeconds(15)
    while ((Get-Date) -lt $relaunchBy) {
        $up = @(Get-CimInstance Win32_Process -Filter "Name='ghoztty.exe'" -ErrorAction SilentlyContinue |
            Where-Object { $_.ExecutablePath -and $_.ExecutablePath.StartsWith($sandboxDir, [StringComparison]::OrdinalIgnoreCase) -and $_.ProcessId -ne $app.Pid })
        if ($up.Count -gt 0) { break }
        [void][System.Threading.Thread]::CurrentThread.Join(250)
    }
    $left = [int](Stop-ApplierSandbox -Sandbox $sandbox)
    $log = if (Test-Path $errFile) { [IO.File]::ReadAllText($errFile) } else { '' }
    return [pscustomobject]@{ Log = $log; Exited = $exited; QuitMs = $quitMs; Left = $left }
}

$installed = 'installing win-v9\.9\.9 automatically'
$fired = 'quit deadline: teardown still in stage='

# -- A. stalled among the windows: the deadline ends it ---------------------
Reset-UpdateState
$a = Invoke-Case -Label 'stall-windows' -Env @{ GHOZTTY_TEST_TEARDOWN_STALL = 'windows' } -WatchSecs 75
Assert ($a.Log -match $installed) 'A: setup - the update started installing itself'
Assert ($a.Log -match 'quit deadline: armed for quit-to-install \(auto\)') 'A: the quit-to-install armed the deadline'
Assert ($a.Log -match 'TEST SEAM - stalling teardown in stage=windows') 'A: setup - teardown really parked in the windows stage'
Assert $a.Exited "A: the app exited anyway (quit took $($a.QuitMs) ms)"
Assert (($a.QuitMs -ge ($budgetMs - 2000)) -and ($a.QuitMs -le ($budgetMs + 15000))) "A: it was the deadline that ended it ($($a.QuitMs) ms, budget $budgetMs ms)"
Assert (($a.QuitMs -gt 0) -and ($a.QuitMs -lt ($applierWaitMs / 2))) "A: with most of the applier's $applierWaitMs ms wait still to run"
Assert ($a.Log -match "${fired}windows after $budgetMs ms \(layout flushed=true\)") 'A: the log names the stuck stage and that the layout was already written'
Assert ($a.Left -ge 1) "A: the applier installed and reopened the app ($($a.Left) sandbox process(es) found)"

# -- B. NEGATIVE CONTROL: no deadline, same stall --------------------------
Reset-UpdateState
$b = Invoke-Case -Label 'stall-nodeadline' -Env @{ GHOZTTY_TEST_TEARDOWN_STALL = 'windows'; GHOZTTY_TEST_QUIT_DEADLINE_OFF = '1' } -WatchSecs 50
Assert ($b.Log -match 'TEST SEAM - stalling teardown in stage=windows') 'B: setup - the same stall was reached'
Assert ($b.Log -match 'TEST SEAM - no deadline armed') 'B: setup - no deadline was armed'
Assert (-not $b.Exited) 'B: without the deadline the app is still half-quit at 50 s (the defect)'
Assert ($b.Log -notmatch [regex]::Escape($fired)) 'B: and nothing fired'

# -- C. a healthy install never meets the deadline -------------------------
Reset-UpdateState
$c = Invoke-Case -Label 'healthy' -WatchSecs 40
Assert ($c.Log -match 'quit deadline: armed for quit-to-install \(auto\)') 'C: the deadline was armed'
Assert ($c.Exited -and $c.QuitMs -ge 0 -and $c.QuitMs -lt 15000) "C: the app exited on its own long before it ($($c.QuitMs) ms)"
Assert ($c.Log -notmatch [regex]::Escape($fired)) 'C: the deadline never fired on a healthy quit'
Assert ($c.Left -ge 1) "C: and was reopened ($($c.Left) sandbox process(es) found)"

# -- D. stalled after the windows are gone: same rescue, other stage --------
Reset-UpdateState
$d = Invoke-Case -Label 'stall-agent' -Env @{ GHOZTTY_TEST_TEARDOWN_STALL = 'agent_link' } -WatchSecs 75
Assert ($d.Log -match 'TEST SEAM - stalling teardown in stage=agent_link') 'D: setup - teardown parked at the agent link'
Assert ($d.Exited -and $d.QuitMs -ge ($budgetMs - 2000)) "D: the deadline ended it ($($d.QuitMs) ms)"
Assert ($d.Log -match "${fired}agent_link after $budgetMs ms") 'D: and the log names agent_link'
Assert ($d.Left -ge 1) "D: the applier reopened the app ($($d.Left) sandbox process(es) found)"

# -- E. an ORDINARY quit (T4371): the last window closed, no update -------
# The field shape behind T4369: a plain quit hung in teardown kept the IPC
# endpoint forever, and every later launch forwarded into it and exited with
# no window until a reboot. Every quit now arms the deadline. E2 is the
# negative control: the same stall with the deadline off is still alive.
function Invoke-PlainQuit {
    param([string]$Label, [hashtable]$Env, [int]$WatchSecs)
    $errFile = Join-Path $work "$Label.err.txt"
    Remove-Item $errFile -ErrorAction SilentlyContinue
    $saved = @{}
    foreach ($k in $Env.Keys) {
        $saved[$k] = [Environment]::GetEnvironmentVariable($k, 'Process')
        [Environment]::SetEnvironmentVariable($k, [string]$Env[$k], 'Process')
    }
    $exited = $false; $quitMs = -1; $closed = $false
    try {
        $app = Start-OnTestDesktop -Exe $appExe -Arguments @('--session-persistence=false', '--confirm-close-surface=false', '--quit-after-last-window-closed=true') -StdErr $errFile
        $win = Wait-TestWindow -ProcessId $app.Pid -TimeoutMs 30000
        if ($win -and $win -ne [IntPtr]::Zero) {
            [void][System.Threading.Thread]::CurrentThread.Join(1500)
            $closed = [bool](Send-TestWindowClose -Window $win)
            $t0 = Get-Date
            if ($app.Process.WaitForExit($WatchSecs * 1000)) { $exited = $true; $quitMs = [int]((Get-Date) - $t0).TotalMilliseconds }
        }
        if (-not $exited) { try { $app.Process.Kill() } catch {} }
    } finally {
        foreach ($k in $saved.Keys) { [Environment]::SetEnvironmentVariable($k, $saved[$k], 'Process') }
    }
    [void](Stop-ApplierSandbox -Sandbox $sandbox)
    $log = if (Test-Path $errFile) { [IO.File]::ReadAllText($errFile) } else { '' }
    return [pscustomobject]@{ Log = $log; Exited = $exited; QuitMs = $quitMs; Closed = $closed }
}

Reset-UpdateState
$e = Invoke-PlainQuit -Label 'plain-stall' -Env @{ GHOZTTY_TEST_TEARDOWN_STALL = 'config_watch' } -WatchSecs 60
Assert $e.Closed 'E: setup - the last window was sent WM_CLOSE'
Assert ($e.Log -match 'quit deadline: armed for quit;') 'E: a plain quit armed the deadline'
Assert ($e.Log -match 'TEST SEAM - stalling teardown in stage=config_watch') 'E: setup - teardown really parked in config_watch'
Assert (($e.QuitMs -ge ($budgetMs - 2000)) -and ($e.QuitMs -le ($budgetMs + 15000))) "E: the deadline ended the hung plain quit ($($e.QuitMs) ms, budget $budgetMs ms)"
Assert ($e.Log -match "${fired}config_watch after $budgetMs ms") 'E: and the log names the stuck stage'

Reset-UpdateState
$e2 = Invoke-PlainQuit -Label 'plain-nodeadline' -Env @{ GHOZTTY_TEST_TEARDOWN_STALL = 'config_watch'; GHOZTTY_TEST_QUIT_DEADLINE_OFF = '1' } -WatchSecs 45
Assert ($e2.Log -match 'TEST SEAM - no deadline armed for quit') 'E2: setup - the plain quit ran with the deadline off'
Assert (-not $e2.Exited) 'E2: NEGATIVE CONTROL - without the deadline the plain quit is still half-quit at 45 s (the T4369 wedge)'

Reset-UpdateState
$e3 = Invoke-PlainQuit -Label 'plain-healthy' -Env @{} -WatchSecs 30
Assert ($e3.Exited -and $e3.QuitMs -ge 0 -and $e3.QuitMs -lt 15000) "E3: a healthy plain quit exits long before the deadline ($($e3.QuitMs) ms)"
Assert ($e3.Log -notmatch [regex]::Escape($fired)) 'E3: and the deadline never fires on it'

Reset-UpdateState
[void](Stop-ApplierSandbox -Sandbox $sandbox)
$strays = @(Get-SidelinedBuild -ExePath $exe)
Assert ((Test-Path $exe) -and $strays.Count -eq 0) 'harness: the repo build is exactly where it was'
Restore-RepoBuild -ExePath $exe
Assert (Test-ApplierSandboxSchemeIntact -Sandbox $sandbox) "harness: the dev link handler still names what it named before ($(Get-DebugUrlSchemeCommand))"
Restore-ApplierSandboxEnv -Sandbox $sandbox
Remove-TestDesktop | Out-Null
Write-Host ''
if ($script:fail -eq 0) { Remove-Item -Recurse -Force $work -ErrorAction SilentlyContinue }
else { Write-Host "logs kept in $work" }

Complete-TestBody

# --- stamp (T783) ----------------------------------------------------------
if ($script:fail -eq 0) {
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot '..\..\scripts\guard-due.ps1') `
        update -Guard quit-deadline -Repo $repo 2>&1 |
        ForEach-Object { Write-Host "  $_" }
}

Write-TestVerdict -Pass $script:pass -Fail $script:fail -Label 'T4147 ACCEPTANCE'
