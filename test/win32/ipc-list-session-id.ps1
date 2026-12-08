# T332 acceptance: +list --json reports which agent session a pane is bound to.
#
#   powershell -NoProfile -File test\win32\ipc-list-session-id.ps1
#
# Covers: a session-persistence pane's leaf carries a `session_id` that matches
# an alive+attached row in `+sessions --json` (the pane<->session join, which
# used to live only inside the app); a viewer leaf omits the field entirely
# (additive - old parsers and non-persistent panes see the shape they always
# did). Only ever touches ghoztty processes running from the repo zig-out.
param(
    [string]$Exe = 'D:\git\ghoztty\zig-out\bin\ghoztty.exe'
)

$ErrorActionPreference = 'Continue'
$script:failures = 0
$script:passes = 0
$tmp = Join-Path $env:TEMP "ghoztty-ipc-t332-$PID"
New-Item -ItemType Directory -Force $tmp | Out-Null

function Assert($name, $cond) {
    # T900: the PASS arm counts too. It did not until the shared scorer arrived
    # here, and a verdict that reads `$script:failures -eq 0` as ALL PASS is the
    # T271 defect verbatim - a run whose fixture died before the first assertion
    # scored green with nothing measured.
    if ($cond) { "  PASS $name"; $script:passes++ } else { "  FAIL $name"; $script:failures++ }
}

. (Join-Path $PSScriptRoot 'lib\CleanSlate.ps1')
. (Join-Path $PSScriptRoot 'lib\Isolation.ps1')
[void](Set-GhozttyTestIsolation -Tag 't332')

# T1240: the CLI runs ON THE TEST DESKTOP, not on the user's. `+new-window` is
# the one verb that auto-launches the app, and the window it spawns lands on the
# desktop of the process that spawned it - so this script used to throw a window
# across whatever the user was reading. `Invoke-OnTestDesktop` is `& $Exe` with a
# desktop named in the STARTUPINFO; nothing else about the assertions changed.
. (Join-Path $PSScriptRoot 'lib\TestDesktop.ps1')

function Stop-DebugGhoztty {
    Reset-GhozttyTestState -Exe $Exe -SettleMs 1000 | Out-Null
}

# Every CLI call in this file goes through here. It returns { ExitCode, Output,
# Pid, TimedOut }; the child's stdout and stderr are captured to a file by the
# harness, which is also what the old `cmd /c ... > file` dance was for - a
# GUI-subsystem exe writes zero bytes to a PowerShell `>` redirect (T245).
function Ghoz([string[]]$GhozArgs) {
    return Invoke-OnTestDesktop -Exe $Exe -Arguments $GhozArgs
}

function Get-ListJson {
    try { (Ghoz @('+list', '--json')).Output | ConvertFrom-Json } catch { $null }
}

function Get-SessionsJson {
    try { (Ghoz @('+sessions', '--json')).Output | ConvertFrom-Json } catch { $null }
}

# Flatten a splits node into its terminal-leaf objects.
function Get-Leaves($node) {
    if ($null -eq $node) { return @() }
    if ($node.type -eq 'leaf') { return @($node.terminal) }
    $out = @()
    $out += Get-Leaves $node.left
    $out += Get-Leaves $node.right
    return $out
}

function Get-WindowLeaves([string]$Target) {
    $json = Get-ListJson
    if ($null -eq $json) { return @() }
    $win = $json.data.windows | Where-Object { $_.target -eq $Target }
    if ($null -eq $win) { return @() }
    $out = @()
    foreach ($tab in $win.tabs) { $out += Get-Leaves $tab.splits }
    return $out
}

# T900: a RED run's transcript is copied somewhere the next re-run cannot
# truncate, and the verdict line names it. See lib\Transcript.ps1.
. (Join-Path $PSScriptRoot 'lib\Transcript.ps1')
$transcript = New-TestTranscript -Name 'ipc-t332'

$td = New-TestDesktop

& {

Stop-DebugGhoztty
Assert-GhozttyPrivateEndpoint -Exe $Exe

"== 1: a persistent pane's leaf reports its agent session id"
$r = Ghoz @('+new-window', '--target=t332w')
Assert "new-window exit 0" ($r.ExitCode -eq 0)

# Poll: the id is published once the app<->agent OPEN handshake resolves, which
# on a cold agent spawn (Defender scanning the fresh exe) can take a while.
$sid = $null
$deadline = (Get-Date).AddSeconds(30)
do {
    $leaves = Get-WindowLeaves 't332w'
    $term = $leaves | Where-Object { $_.type -eq 'terminal' } | Select-Object -First 1
    if ($term -and $term.PSObject.Properties['session_id'] -and $term.session_id) {
        $sid = $term.session_id
        break
    }
    Start-Sleep -Milliseconds 500
} while ((Get-Date) -lt $deadline)
Assert-GhozttyIsolated -Exe $Exe
Assert "terminal leaf carries a non-empty session_id" ($null -ne $sid -and $sid.Length -gt 0)

"== 2: the id joins against +sessions --json (alive, attached)"
$row = $null
if ($sid) {
    $sessions = Get-SessionsJson
    $row = $sessions | Where-Object { $_.id -eq $sid }
}
Assert "+sessions has a row with that id" ($null -ne $row)
Assert "row is alive" ($row -and $row.alive -eq $true)
Assert "row is attached" ($row -and $row.attached -eq $true)

"== 3: a viewer leaf omits the field"
$r = Ghoz @('+split', '--target=t332w', '--name=t332view', '--view=D:\git\ghoztty\README.md')
Assert "split --view exit 0" ($r.ExitCode -eq 0)
$viewer = $null
$deadline = (Get-Date).AddSeconds(15)
do {
    $leaves = Get-WindowLeaves 't332w'
    $viewer = $leaves | Where-Object { $_.type -eq 'viewer' } | Select-Object -First 1
    if ($viewer) { break }
    Start-Sleep -Milliseconds 500
} while ((Get-Date) -lt $deadline)
Assert "viewer pane listed" ($null -ne $viewer)
Assert "viewer has no session_id property" (
    $viewer -and ($null -eq $viewer.PSObject.Properties['session_id']))

[void](Ghoz @('+close', '--target=t332w'))

# T1612: the contract is that `+new-window` / `+split` answer once their new
# pane's agent session is bound, so ONE `+list --json` straight after the verb
# reads the `session_id` - no poll. Before the fix the verb answered as soon as
# the window existed and the OPEN landed 250-774 ms later: 11 cold starts in 15
# read no id on the first query. Every round here starts COLD (app and agent
# both killed, so `+new-window` launches the app and the app spawns the agent),
# which is the shape that measured the race - a warm agent hides it. Five
# rounds at the old 11/15 miss rate pass by luck with p ~ (4/15)^5 ~ 0.1%.
$rounds = 5
# T3024 (section 5): remember where the app log ends, so only this run's
# held-reply lines are counted.
$appLog = Get-GhozttyAppLogPath -Exe $Exe
$appLogStart = if (Test-Path $appLog) { (Get-Content $appLog).Count } else { 0 }
for ($i = 1; $i -le $rounds; $i++) {
    "== 4.${i}: cold start - one +list read right after +new-window and +split"
    Stop-DebugGhoztty
    # The launch itself (first verb): whatever path the app takes to open its
    # first window, the id must be readable when the verb returns.
    $r = Ghoz @('+new-window', "--target=t1612a$i")
    Assert "4.$i launching +new-window exit 0" ($r.ExitCode -eq 0)
    $a = @(Get-WindowLeaves "t1612a$i" | Where-Object { $_.type -eq 'terminal' })
    Assert "4.$i the launch window's pane has a session_id on the first read" (
        $a.Count -ge 1 -and -not [string]::IsNullOrEmpty($a[0].session_id))

    # A second window into the now-running app: the IPC handler path, with the
    # agent connection only just established.
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $r = Ghoz @('+new-window', "--target=t1612b$i", '--command=echo t1612')
    $sw.Stop()
    Assert "4.$i +new-window exit 0" ($r.ExitCode -eq 0)
    $b = @(Get-WindowLeaves "t1612b$i" | Where-Object { $_.type -eq 'terminal' })
    Assert "4.$i +new-window's pane has a session_id on the first read (no poll)" (
        $b.Count -ge 1 -and -not [string]::IsNullOrEmpty($b[0].session_id))
    # Bounded: the wait is capped at 3 s (`ipc_session_await.budget_ms`), so a
    # verb that takes much longer is the wait misbehaving, not the agent.
    Assert "4.$i +new-window answered within its bound ($($sw.ElapsedMilliseconds) ms)" (
        $sw.ElapsedMilliseconds -lt 8000)

    $r = Ghoz @('+split', "--target=t1612b$i", "--name=t1612s$i", '--direction=right')
    Assert "4.$i +split exit 0" ($r.ExitCode -eq 0)
    $s = @(Get-WindowLeaves "t1612b$i" | Where-Object { $_.name -eq "t1612s$i" })
    Assert "4.$i +split's new pane has a session_id on the first read (no poll)" (
        $s.Count -ge 1 -and -not [string]::IsNullOrEmpty($s[0].session_id))
    if ($s.Count -ge 1 -and $b.Count -ge 1) {
        Assert "4.$i ... and it is its own session, not the parent's" (
            $s[0].session_id -ne $b[0].session_id)
    }
}

# T3024: the wait above used to re-ask the GUI thread every 15 ms (up to 200
# times per verb). It now sleeps until a bring-up settles, so each held reply
# logs how many GUI checks it took: one when the pane was already bound, two
# when it bound during the wait, plus one per unrelated pane settling meanwhile.
# Five ~250-774 ms cold waits at the old 15 ms poll would log 15-50 checks each.
"== 5: the held reply checks the GUI thread a handful of times, not every 15 ms"
$waitLines = @()
if (Test-Path $appLog) {
    $appLogLines = @(Get-Content $appLog)
    # A rotation mid-run leaves a shorter live file: read all of it then.
    if ($appLogLines.Count -lt $appLogStart) { $appLogStart = 0 }
    $waitLines = @($appLogLines | Select-Object -Skip $appLogStart |
            Select-String -Pattern 'IPC session wait: settled after (\d+) check')
}
Assert "5 the app logged its held-reply waits ($($waitLines.Count) line(s) in $appLog)" (
    $waitLines.Count -ge 1)
$checkCounts = @($waitLines | ForEach-Object { [int]$_.Matches[0].Groups[1].Value })
$maxChecks = ($checkCounts | Measure-Object -Maximum).Maximum
"  checks per held reply: $($checkCounts -join ', ')"
Assert "5 no held reply took more than 4 GUI checks (max $maxChecks)" (
    $checkCounts.Count -ge 1 -and $maxChecks -le 4)

"== teardown"
Stop-DebugGhoztty
Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue
Remove-TestDesktop | Out-Null

} 2>&1 | Tee-Object -FilePath $transcript

""
# T900: the verdict now goes through the shared scorer (T271/T1039) as well as
# the transcript keeper - this script used to hand-roll `ALL PASS`/`exit 0`, so
# a run that asserted nothing scored green.
Complete-TestBody  # T1039: the run reached the end of its body
if ($script:failures -eq 0) {
    # A clean green run stamps the covered files (T783/T1768); red stays due.
    $repo = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $repo 'scripts\guard-due.ps1') `
        update -Guard ipc-list-session-id -Repo $repo 2>&1 | ForEach-Object { "  $_" }
}
exit (Complete-TestTranscript -Name 'ipc-t332' -Path $transcript `
        -Label 'T332 ACCEPTANCE' -Pass $script:passes -Fail $script:failures).Code
