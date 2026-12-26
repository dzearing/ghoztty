<#
.SYNOPSIS
  Acceptance test for scripts\lib\WebViewLane.ps1 and floor-lane.ps1's
  between-lane WebView2 settle (T592).

.DESCRIPTION
  Two of the four floor lanes stand up a REAL WebView2 environment, and
  `-Lane all` used to start the next lane the instant the previous one exited.
  Three times in two days that produced a red floor that was not red code: the
  incoming lane asked for an environment while the outgoing lane's browser tree
  was still tearing down and got hr=0x80004005 for it. Each occurrence cost a
  turn, and a gate that goes red for a scheduling artifact teaches the loop to
  re-run its own floor instead of reading it.

  The behavior under test is three things: WHICH msedgewebview2.exe processes
  belong to a test lane (the browser AND the renderer/GPU children, which carry
  the private profile but not the embedder's exe name), that the wrapper WAITS
  for them rather than returning on Stop-Process, and that a wait which runs out
  is SAID rather than swallowed -- so the next red lane can be read against it.

  Everything runs against a FIXTURE: a private copy of cmd.exe named
  msedgewebview2.exe (the CIM filter matches on the image name, so the fixture
  has to carry it) blocking on a `waitfor` signal that never arrives, with the
  marker under test trailing after a `rem`. That is how the fixture's command
  line carries `ghoztty-wv2test-` or `--webview-exe-name=` without running a
  browser -- a marker cannot go in waitfor's own signal name, which rejects `-`
  and `=`. Nothing here can touch a real WebView2: the user's own viewer panes
  run under `--webview-exe-name=ghoztty.exe` and their own profile, and arm 3 is
  the proof that a process carrying neither test marker is left alone.

  Arms 1-3 are identity, 4-6 the wait (fast, slow, and the give-up), 7 the
  wording, 8 the sweep, 9 the profile-directory prune (9b: under the build
  TEMP the tests were given too, T4614), 10-11 the wiring in
  floor-lane.ps1, 12 end-to-end through a real lane run.

  Arms 13-18 are the acceptance-run half (T678): a lane can also start into a
  repo-built debug Ghoztty's viewer panes, which carry NEITHER test marker --
  `viewer-panes.ps1` alone stands up seventeen of them. They cover the
  debug-profile identity, the release profile being untouchable (that is the
  user's own terminal), those panes never being claimed by the KILLING sweep,
  and the wait being asked for by the lane that starts behind them.

  Arms 19-24 are WHOSE run a host belongs to (T1649). Both markers arms 1-2
  test are shared by every concurrent run, and since the idle soak daemon
  (T841) overlaps a turn on purpose, a round ending its lane killed the browser
  processes the turn's lane was driving -- T1648's cross-kill on a second
  resource. Ownership is now the build root of the test binary the profile pid
  names. Arm 20 is the negative control: two live owners carrying the real
  shared name out of two roots, with the UNSCOPED rule required to still claim
  the foreign one, so the arm proves the bug reproduces rather than that the
  new code is quiet. Arm 22 runs the real sweep over that staging and requires
  the other run's host to be alive afterwards.

  Arms 25-31 are the acceptance-script half (T1477): Start-OnTestDesktop waits,
  before every ghoztty GUI launch, for an ORPHANED browser tree on this run's
  own debug profile -- the previous script's viewer panes still tearing down.
  Live owners and other workers' profiles never hold it; the release profile is
  refused outright; the wait is bounded and says so.

  Prints a single ALL PASS / N FAILURE(S) line, like every other script here.

  ASCII-only by design (PS 5.1 on this box mangles non-ASCII on rewrite).
#>
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'

$RepoRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
. (Join-Path $RepoRoot 'scripts\lib\WebViewLane.ps1')
. (Join-Path $PSScriptRoot 'lib\TestScore.ps1')

$script:Failures = 0
$script:Passes = 0
function Check {
    param([string]$Name, [bool]$Ok, [string]$Detail = '')
    if ($Ok) { Write-Host ("PASS  {0}" -f $Name); $script:Passes++ }
    else {
        Write-Host ("FAIL  {0}{1}" -f $Name, $(if ($Detail) { " - $Detail" } else { '' }))
        $script:Failures++
    }
}

$Sandbox = Join-Path $env:TEMP ("wv2-settle-test-{0}" -f $PID)
if (Test-Path $Sandbox) { Remove-Item $Sandbox -Recurse -Force }
New-Item -ItemType Directory -Path $Sandbox -Force | Out-Null

# The fixture has to BE msedgewebview2.exe: Get-WebViewLaneHost asks CIM for
# that image name, and a test that matched some other name would be testing a
# different function than the one that ships.
$Fixture = Join-Path $Sandbox 'msedgewebview2.exe'
Copy-Item -LiteralPath "$env:SystemRoot\System32\cmd.exe" -Destination $Fixture -Force

# A test-binary name that cannot collide with a real lane's.
$FakeExe = 'ghoztty-wv2settle-fixture.exe'
$Started = @()
$script:FixtureSeq = 0

function Start-Fixture {
    # The marker rides in a trailing `rem`, which is the only place it can go:
    # waitfor's signal name rejects '-' and '=', and those are exactly the
    # characters both markers are made of.
    param([string]$Marker)
    # A signal name per fixture: two `waitfor` processes blocking on the same
    # name is a shape that does not reliably stay blocked, and a fixture that
    # exits early turns an identity arm into a mystery.
    $script:FixtureSeq++
    $signal = "GhozttyWv2SettleFixture$($script:FixtureSeq)"
    $p = Start-Process -FilePath $Fixture `
        -ArgumentList '/c', "waitfor /t 600 $signal > nul & rem $Marker" `
        -PassThru -WindowStyle Hidden
    $null = $p.Handle
    $script:Started += $p
    for ($i = 0; $i -lt 50; $i++) {
        $seen = Get-CimInstance Win32_Process -Filter "ProcessId=$($p.Id)" -ErrorAction SilentlyContinue
        if ($seen -and $seen.CommandLine) { break }
        Start-Sleep -Milliseconds 100
    }
    return $p
}

function Stop-Fixture {
    # /T: the fixture is a shell with a blocked `waitfor` under it, and killing
    # only the shell would leave that child on the box for ten minutes.
    # Launched rather than called: a native exe's stderr becomes a terminating
    # NativeCommandError under $ErrorActionPreference='Stop' in PS 5.1, and
    # "the process is already gone" is the normal case here, not a failure.
    param($Proc)
    Start-Process -FilePath 'taskkill.exe' -ArgumentList '/T', '/F', '/PID', $Proc.Id `
        -Wait -WindowStyle Hidden -ErrorAction SilentlyContinue
}

try {
    # -- 1: the profile marker, which is what the whole browser TREE carries
    $fx1 = Start-Fixture -Marker 'ghoztty-wv2test-999999'
    $seen = @(Get-WebViewLaneHost -ExeNames @($FakeExe))
    Check 'a process carrying the private test profile is found' `
        (@($seen | Where-Object { $_.ProcessId -eq $fx1.Id }).Count -eq 1) "found $($seen.Count)"

    # -- 2: the embedder marker, which only the browser process carries
    $fx2 = Start-Fixture -Marker "--webview-exe-name=$FakeExe"
    $seen = @(Get-WebViewLaneHost -ExeNames @($FakeExe))
    Check 'a browser process named by its embedder exe is found' `
        (@($seen | Where-Object { $_.ProcessId -eq $fx2.Id }).Count -eq 1) "found $($seen.Count)"
    Stop-Fixture $fx1
    Stop-Fixture $fx2

    # -- 3: THE RULE. An msedgewebview2 carrying neither marker is somebody
    # else's -- the user's own viewer panes are exactly this shape, and a sweep
    # that took them would close the panes they are reading this in.
    $fx3 = Start-Fixture -Marker 'GhozttyWv2SettleUnrelated'
    $seen = @(Get-WebViewLaneHost -ExeNames @($FakeExe))
    Check 'an unmarked WebView2 process is NOT claimed by the lane' `
        (@($seen | Where-Object { $_.ProcessId -eq $fx3.Id }).Count -eq 0) "found $($seen.Count)"
    Stop-Fixture $fx3

    # -- 4: nothing to wait for costs nothing, which is the normal case on every
    # lane boundary and the reason this can be unconditional. The fixtures above
    # are down, and arm 3's unmarked one has to be too -- the profile marker is
    # matched whatever exe names are passed, by design: it is what the browser's
    # own crashpad handler carries INSTEAD of the embedder name.
    $fast = Wait-WebViewLaneSettle -ExeNames @($FakeExe) -TimeoutSeconds 5
    Check 'a settle with nothing to wait for returns settled and immediate' `
        ($fast.Settled -and $fast.WaitedMs -lt 400) "settled=$($fast.Settled) waited=$($fast.WaitedMs)ms"
    # T4614: "immediate" is measured in polls, not wall time -- the first
    # process query alone ran 650-2300ms on a pegged box and was reported as a
    # wait for a teardown that never happened.
    Check 'and it never polled (nothing there on the first look is no wait)' `
        ($fast.Polls -eq 0 -and $fast.WaitedMs -eq 0) "polls=$($fast.Polls) waited=$($fast.WaitedMs)ms"

    # -- 5: it actually WAITS. The fixture dies on its own a moment from now;
    # a settle that returned on the Stop-Process (the old shape) would come back
    # before that and report zero wait.
    $fx4 = Start-Fixture -Marker 'ghoztty-wv2test-888888'
    $killer = Start-Job -ScriptBlock {
        param($TargetPid)
        Start-Sleep -Milliseconds 1500
        Start-Process -FilePath 'taskkill.exe' -ArgumentList '/T', '/F', '/PID', $TargetPid -Wait -WindowStyle Hidden -ErrorAction SilentlyContinue
    } -ArgumentList $fx4.Id
    $slow = Wait-WebViewLaneSettle -ExeNames @($FakeExe) -TimeoutSeconds 30
    Receive-Job $killer -Wait -AutoRemoveJob -ErrorAction SilentlyContinue | Out-Null
    Check 'a settle blocks until the browser process is really gone' `
        ($slow.Settled -and $slow.WaitedMs -ge 1000) "settled=$($slow.Settled) waited=$($slow.WaitedMs)ms"

    # -- 6: the give-up. A wait that runs out must RETURN, not throw and not
    # hang: a lane that refuses to start is worse than one that starts noisy.
    $fx5 = Start-Fixture -Marker 'ghoztty-wv2test-777777'
    $giveUp = Wait-WebViewLaneSettle -ExeNames @($FakeExe) -TimeoutSeconds 1
    Check 'a settle that runs out reports unsettled with a count' `
        ((-not $giveUp.Settled) -and $giveUp.Remaining -ge 1) `
        "settled=$($giveUp.Settled) remaining=$($giveUp.Remaining)"

    # -- 7: the wording. Silence is the normal case and has to stay silent, or
    # the line that matters drowns in the ones that do not.
    Check 'an instant settle prints nothing at all' `
        ((Format-WebViewSettle -Settle $fast) -eq '') (Format-WebViewSettle -Settle $fast)
    $slowLine = Format-WebViewSettle -Settle $slow -Lane 'agent'
    Check 'a real wait is reported with the lane and the duration' `
        ($slowLine -match 'LANE agent' -and $slowLine -match 'waited \d+ms') $slowLine
    $badLine = Format-WebViewSettle -Settle $giveUp -Lane 'win32'
    Check 'a give-up names T592 so the next red lane can be read against it' `
        ($badLine -match 'NOT SETTLED' -and $badLine -match 'T592') $badLine

    # -- 8: the sweep kills AND waits. fx5 is still up from arm 6.
    $swept = Invoke-WebViewLaneSweep -ExeNames @($FakeExe) -TimeoutSeconds 30
    Check 'the sweep reports what it killed' ($swept.Killed -ge 1) "killed=$($swept.Killed)"
    Check 'the sweep does not return until they are gone' `
        ($swept.Settled -and $swept.Remaining -eq 0) `
        "settled=$($swept.Settled) remaining=$($swept.Remaining)"
    Check 'the swept processes really are gone' `
        (@(Get-WebViewLaneHost -ExeNames @($FakeExe)).Count -eq 0)

    # -- 9: the profile prune. A live owner's profile is never touched, which is
    # what keeps a concurrent run's browser from being pulled out from under it.
    $profRoot = Join-Path $Sandbox 'profiles'
    New-Item -ItemType Directory -Path $profRoot -Force | Out-Null
    $deadDir = Join-Path $profRoot 'ghoztty-wv2test-999999'
    $liveDir = Join-Path $profRoot "ghoztty-wv2test-$PID"
    New-Item -ItemType Directory -Path $deadDir -Force | Out-Null
    New-Item -ItemType Directory -Path $liveDir -Force | Out-Null
    $removed = Remove-WebViewLaneProfile -Root $profRoot
    Check 'the profile of a dead test binary is removed' `
        ((-not (Test-Path $deadDir)) -and $removed -ge 1) "removed=$removed"
    Check 'the profile of a LIVE test binary is left alone' (Test-Path $liveDir)

    # -- 9b: the sweep looks in EVERY temp the lane gave its tests (T4614). The
    # test binaries run under floor-lane's build TEMP, not this process's
    # $env:TEMP, and the sweep only ever looked in the latter: 802 dead
    # profiles (29.9 GB) piled up in D:\zig-build-temp. Negative control
    # first: the default sweep must NOT reach a build-temp profile, or the arm
    # is not reproducing the bug.
    $buildRoot = Join-Path $Sandbox 'zig-build-temp'
    New-Item -ItemType Directory -Path $buildRoot -Force | Out-Null
    $btDead = Join-Path $buildRoot 'ghoztty-wv2test-999997'
    $btLive = Join-Path $buildRoot "ghoztty-wv2test-$PID"
    New-Item -ItemType Directory -Path $btDead -Force | Out-Null
    New-Item -ItemType Directory -Path $btLive -Force | Out-Null
    $null = Invoke-WebViewLaneSweep -ExeNames @($FakeExe) -TimeoutSeconds 5
    Check 'without -ProfileRoots a build-temp profile is never reached (the T4614 bug)' (Test-Path $btDead)
    $btSweep = Invoke-WebViewLaneSweep -ExeNames @($FakeExe) -TimeoutSeconds 5 -ProfileRoots @($env:TEMP, $buildRoot, $buildRoot)
    Check 'with the build temp named, its dead-owner profile is removed' `
        ((-not (Test-Path $btDead)) -and $btSweep.ProfilesRemoved -ge 1) "removed=$($btSweep.ProfilesRemoved)"
    Check 'and a LIVE owner''s profile under the build temp survives' (Test-Path $btLive)

    # -- 9c: a REUSED pid is not an owner (T4614). 13 profiles back to
    # 2026-09-27 survived every sweep because unrelated processes had drawn
    # their pids. The pure rule first, then the real thing: a profile named
    # for THIS process but created before it started.
    $made = Get-Date '2026-12-01T10:00:00'
    Check 'an owner that started before its profile is live' `
        (Test-WebViewProfileOwnerLive -OwnerPid 5 -ProfileCreated $made -StartTimeOf { param($p) $made.AddSeconds(-3) }) ''
    Check 'an owner pid that started AFTER the profile is a reused pid, so gone' `
        (-not (Test-WebViewProfileOwnerLive -OwnerPid 5 -ProfileCreated $made -StartTimeOf { param($p) $made.AddDays(10) })) ''
    Check 'and no such process at all is gone' `
        (-not (Test-WebViewProfileOwnerLive -OwnerPid 5 -ProfileCreated $made -StartTimeOf { param($p) $null })) ''
    $reused = Join-Path $buildRoot "ghoztty-wv2test-$PID"
    (Get-Item $reused).CreationTime = (Get-Process -Id $PID).StartTime.AddDays(-30)
    $reusedSweep = Remove-WebViewLaneProfile -Root $buildRoot
    Check 'a profile whose pid now belongs to a younger process is removed' `
        ((-not (Test-Path $reused)) -and $reusedSweep -ge 1) "removed=$reusedSweep"
    Check 'while arm 9''s just-minted live-owner profile still survives' (Test-Path $liveDir)

    # -- 10-11: the wiring in floor-lane.ps1
    $floor = Join-Path $RepoRoot 'scripts\floor-lane.ps1'
    $src = Get-Content -LiteralPath $floor -Raw
    Check 'floor-lane dot-sources the library' ($src -match 'lib.WebViewLane\.ps1')
    Check 'a lane settles BEFORE it starts, not only after it ends' `
        ($src -match 'Wait-WebViewLaneSettle -ExeNames \$TEST_EXE_NAMES') $null
    Check 'the end-of-lane sweep goes through the waiting version' `
        ($src -match 'Invoke-WebViewLaneSweep -ExeNames \$TEST_EXE_NAMES') $null
    # The settle must not be able to become a silent one: the give-up line is
    # the only thing that explains a red lane behind it.
    Check 'the lane prints whatever the settle had to say' `
        ($src -match 'Format-WebViewSettle -Settle \$settle') $null

    # -- 12: end to end. A lane run with a marked process up, killed while the
    # lane is waiting, must actually report the wait.
    $fx6 = Start-Fixture -Marker 'ghoztty-wv2test-666666'
    $killer2 = Start-Job -ScriptBlock {
        param($TargetPid)
        Start-Sleep -Milliseconds 2000
        Start-Process -FilePath 'taskkill.exe' -ArgumentList '/T', '/F', '/PID', $TargetPid -Wait -WindowStyle Hidden -ErrorAction SilentlyContinue
    } -ArgumentList $fx6.Id
    $out = & powershell -NoProfile -ExecutionPolicy Bypass -File $floor `
        -Command 'cmd /c exit 0' -MinFreeGB 0 -MinCommitFreeGB 0 `
        -ExtraTestExeNames $FakeExe -WebViewSettleSeconds 30 -SampleSeconds 1 2>&1 |
        ForEach-Object { $_.ToString() } | Out-String
    Receive-Job $killer2 -Wait -AutoRemoveJob -ErrorAction SilentlyContinue | Out-Null
    Check 'a real lane run waits for the marked process and says so' `
        ($out -match 'waited \d+ms for the previous lane') $out
    Check 'and the lane still reaches its verdict' ($out -match 'LANE command ') $out

    # -- 13-18: the OTHER thing a lane starts into (T678). An acceptance script
    # opens viewer panes in a repo-built debug Ghoztty and kills it on the way
    # out; that browser tree carries neither test marker, so the settle above
    # saw nothing to wait for in exactly the back-to-back case it exists for.
    $devMarker = '--user-data-dir=C:\Users\David\AppData\Local\ghoztty\EBWebView-debug\EBWebView'

    # -- 13: a debug-profile tree is claimed, whatever state its app is in.
    # The liveness refinement this arm originally asserted was measured and
    # thrown out: an acceptance script's app and its whole browser tree vanish
    # inside one 250ms sample, so "orphaned" is never observed and a wait keyed
    # on it would have been a no-op.
    $fx7 = Start-Fixture -Marker $devMarker
    $seen = @(Get-WebViewAppDebugHost)
    Check 'a debug-profile WebView2 process is claimed as an app viewer pane' `
        (@($seen | Where-Object { $_.ProcessId -eq $fx7.Id }).Count -eq 1) "found $($seen.Count)"

    # -- 14: THE RULE, again. The release profile has no `-debug`, and that is
    # the user's own terminal reading this -- it must not be waited on, ever.
    $fx8 = Start-Fixture -Marker '--user-data-dir=C:\Users\David\AppData\Local\ghoztty\EBWebView\EBWebView'
    $seen = @(Get-WebViewAppDebugHost)
    Check 'a RELEASE-profile WebView2 process is never claimed' `
        (@($seen | Where-Object { $_.ProcessId -eq $fx8.Id }).Count -eq 0) "found $($seen.Count)"
    Stop-Fixture $fx8

    # -- 15: and neither profile marker makes an app viewer pane a LANE host --
    # the sweep kills those, and killing a viewer pane is the one thing this
    # file exists to never do.
    $laneSeen = @(Get-WebViewLaneHost -ExeNames @($FakeExe))
    Check 'an app viewer pane is never a lane host (the sweep would kill it)' `
        (@($laneSeen | Where-Object { $_.ProcessId -eq $fx7.Id }).Count -eq 0) "found $($laneSeen.Count)"

    # -- 16: the wait only looks for viewer panes when it is asked to. The
    # end-of-lane sweep KILLS what it finds, so it must never see these.
    $laneOnly = Wait-WebViewLaneSettle -ExeNames @($FakeExe) -TimeoutSeconds 1
    Check 'a lane-only settle ignores an acceptance run entirely' `
        ($laneOnly.Settled -and $laneOnly.WaitedMs -lt 400) `
        "settled=$($laneOnly.Settled) waited=$($laneOnly.WaitedMs)ms"

    # -- 17: and it DOES wait when it is. fx7 is still up.
    $withApp = Wait-WebViewLaneSettle -ExeNames @($FakeExe) -TimeoutSeconds 1 -IncludeAppTeardown
    Check 'a pre-lane settle waits for an acceptance run teardown' `
        ((-not $withApp.Settled) -and $withApp.RemainingApp -ge 1) `
        "settled=$($withApp.Settled) app=$($withApp.RemainingApp)"
    $appLine = Format-WebViewSettle -Settle $withApp -Lane 'win32'
    Check 'and a give-up over one names T678, not the lane-boundary story' `
        ($appLine -match 'NOT SETTLED' -and $appLine -match 'acceptance run' -and $appLine -match 'T678') $appLine
    Stop-Fixture $fx7

    # -- 18: the wiring. A lane must ask for the viewer-pane wait, or arms
    # 13-17 are a library nothing calls.
    Check 'floor-lane asks for the acceptance-run teardown wait' `
        ($src -match 'Wait-WebViewLaneSettle -ExeNames \$TEST_EXE_NAMES[^\r\n]*-IncludeAppTeardown') $null
    Check 'the end-of-lane sweep still does NOT (it kills what it finds)' `
        ($src -notmatch 'Invoke-WebViewLaneSweep[^\r\n]*-IncludeAppTeardown') $null

    # -- 19-24: WHOSE run owns the host (T1649). Both markers arms 1-2 test are
    # shared by every concurrent run -- the profile PREFIX is a constant, the
    # exe name is the same ghostty-test.exe -- so the sweep, which KILLS what it
    # finds, reached the browser processes another run's tests were driving.
    # Same cross-kill as T1648 on a second resource, same separator: the build
    # root of the test binary that owns the host.

    # -- 19: the ownership record itself.
    Check 'the owning test binary is read off the private profile' `
        ((Get-WebViewHostOwnerPid -CommandLine 'x --user-data-dir=D:\t\ghoztty-wv2test-4242\ghoztty\EBWebView') -eq 4242) ''
    Check 'a host with no profile falls back to its creator' `
        ((Get-WebViewHostOwnerPid -CommandLine '--webview-exe-name=ghostty-test.exe' -ParentProcessId 77) -eq 77) ''
    Check 'and a host that says nothing at all owns nobody' `
        ((Get-WebViewHostOwnerPid -CommandLine 'nothing here') -eq 0) ''

    # Two owners carrying the SHARED test-binary name out of two build roots --
    # the real collision, staged live.
    $MineDir = Join-Path $Sandbox 'mine-cache'
    $ForeignDir = Join-Path $Sandbox 'foreign-cache'
    New-Item -ItemType Directory -Path $MineDir -Force | Out-Null
    New-Item -ItemType Directory -Path $ForeignDir -Force | Out-Null
    $SharedName = 'ghostty-test.exe'
    Copy-Item -LiteralPath "$env:SystemRoot\System32\waitfor.exe" -Destination (Join-Path $MineDir $SharedName) -Force
    Copy-Item -LiteralPath "$env:SystemRoot\System32\waitfor.exe" -Destination (Join-Path $ForeignDir $SharedName) -Force
    # persistence: not a terminal launch - renamed copies of waitfor.exe, so
    # there is no session state and no flag to pass.
    $ownerMine = Start-Process -FilePath (Join-Path $MineDir $SharedName) `
        -ArgumentList '/t', '600', 'GhozttyWv2OwnerMine' -PassThru -WindowStyle Hidden `
        -RedirectStandardError (Join-Path $Sandbox 'owner-mine.err')
    $null = $ownerMine.Handle
    $script:Started += $ownerMine
    $ownerForeign = Start-Process -FilePath (Join-Path $ForeignDir $SharedName) `
        -ArgumentList '/t', '600', 'GhozttyWv2OwnerForeign' -PassThru -WindowStyle Hidden `
        -RedirectStandardError (Join-Path $Sandbox 'owner-foreign.err')
    $null = $ownerForeign.Handle
    $script:Started += $ownerForeign

    $hostMine = Start-Fixture -Marker "ghoztty-wv2test-$($ownerMine.Id)"
    $hostForeign = Start-Fixture -Marker "ghoztty-wv2test-$($ownerForeign.Id)"
    # An orphan: a profile pid nothing is running under any more. It belongs to
    # no live run, and reaping it is what the sweep is FOR.
    $hostOrphan = Start-Fixture -Marker 'ghoztty-wv2test-999998'

    # -- 20: THE NEGATIVE CONTROL. Unscoped -- the rule as it stood before
    # T1649 -- claims the other run's host, which is what made the cross-kill
    # possible. The arm fails if the bug is not reproducible.
    $unscoped = @((Split-WebViewHostByOwner -Hosts (Get-WebViewLaneHost -ExeNames @($FakeExe)) -Roots @()).Mine)
    Check 'without build-root scoping the other run''s host IS claimed (the T1649 bug)' `
        (@($unscoped | Where-Object { $_.ProcessId -eq $hostForeign.Id }).Count -eq 1) "claimed $($unscoped.Count)"

    $scoped = Split-WebViewHostByOwner -Hosts (Get-WebViewLaneHost -ExeNames @($FakeExe)) -Roots @($MineDir)
    Check 'a host owned by another run''s test binary is not this run''s' `
        (@(@($scoped.Mine) | Where-Object { $_.ProcessId -eq $hostForeign.Id }).Count -eq 0) `
        "mine=$(@($scoped.Mine).Count)"
    Check 'and it is REPORTED as foreign rather than silently dropped' `
        (@(@($scoped.Foreign) | Where-Object { $_.ProcessId -eq $hostForeign.Id }).Count -eq 1) `
        "foreign=$(@($scoped.Foreign).Count)"
    Check 'this run''s own host is still claimed' `
        (@(@($scoped.Mine) | Where-Object { $_.ProcessId -eq $hostMine.Id }).Count -eq 1) ''
    Check 'an orphaned host - owner long gone - is still this run''s to reap' `
        (@(@($scoped.Mine) | Where-Object { $_.ProcessId -eq $hostOrphan.Id }).Count -eq 1) ''

    # -- 21: the settle. A concurrent run's LIVE browser tree must not hold this
    # lane at the gate for the whole deadline and then be reported as a teardown
    # that never happened.
    # The orphan goes first: it is owned by nobody, so it counts for EVERY run
    # and would mask what these two arms are measuring.
    Stop-Fixture $hostOrphan
    for ($i = 0; $i -lt 50; $i++) {
        if (-not (Get-Process -Id $hostOrphan.Id -ErrorAction SilentlyContinue)) { break }
        Start-Sleep -Milliseconds 100
    }
    $asForeignRun = Wait-WebViewLaneSettle -ExeNames @($FakeExe) -TimeoutSeconds 1 -Roots @($ForeignDir)
    Check 'a settle DOES wait for the hosts its own run owns' `
        ((-not $asForeignRun.Settled) -and $asForeignRun.Remaining -ge 1) `
        "settled=$($asForeignRun.Settled) remaining=$($asForeignRun.Remaining)"
    $mineOnlyRoot = Join-Path $Sandbox 'nobody-cache'
    New-Item -ItemType Directory -Path $mineOnlyRoot -Force | Out-Null
    $noneOfMine = Wait-WebViewLaneSettle -ExeNames @($FakeExe) -TimeoutSeconds 5 -Roots @($mineOnlyRoot)
    Check 'a run that owns none of the live hosts settles immediately' `
        ($noneOfMine.Settled -and $noneOfMine.WaitedMs -lt 1000) `
        "settled=$($noneOfMine.Settled) waited=$($noneOfMine.WaitedMs)ms"

    # -- 22: the sweep, which is the half that KILLS. Scoped to this run's root
    # it takes its own host and leaves the other run's browser tree running.
    $scopedSweep = Invoke-WebViewLaneSweep -ExeNames @($FakeExe) -TimeoutSeconds 30 -Roots @($MineDir)
    Check 'the scoped sweep killed this run''s host' `
        ($null -eq (Get-Process -Id $hostMine.Id -ErrorAction SilentlyContinue)) ''
    Check 'THE CROSS-KILL: the other run''s host survived the sweep' `
        ($null -ne (Get-Process -Id $hostForeign.Id -ErrorAction SilentlyContinue)) ''
    Check 'and the sweep says whose host it left alone' `
        (@(@($scopedSweep.Foreign) | Where-Object { $_.ProcessId -eq $hostForeign.Id }).Count -eq 1) `
        "foreign=$(@($scopedSweep.Foreign).Count)"
    Stop-Fixture $hostForeign

    # -- 23-24: the wiring. The library is only a fix if the lane asks for it.
    Check 'floor-lane derives its build roots BEFORE the pre-lane settle' `
        ($src -match '(?s)\$laneRoots = @\(Get-LaneBuildRoot.*Wait-WebViewLaneSettle') $null
    Check 'the pre-lane settle is scoped to this run' `
        ($src -match 'Wait-WebViewLaneSettle[^\r\n]*-Roots \$laneRoots') $null
    Check 'the end-of-lane sweep is scoped to this run' `
        ($src -match 'Invoke-WebViewLaneSweep -ExeNames \$TEST_EXE_NAMES[^\r\n]*-Roots \$Roots') $null
    Check 'and the lane names the host it left to its owner' `
        ($src -match 'WEBVIEW HOST IGNORED') $null
    Check 'the end-of-lane sweep prunes profiles under the build temp too (T4614)' `
        ($src -match '\$profileRoots = @\(\$env:TEMP, \$script:buildTemp\)' -and
            $src -match 'Invoke-WebViewLaneSweep -ExeNames \$TEST_EXE_NAMES[^\r\n]*-ProfileRoots \$profileRoots') $null

    # -- 25-31: the ACCEPTANCE-SCRIPT half (T1477). A viewer script's app dies
    # at the end of the script and the next script's app asks for the same
    # debug profile. Start-OnTestDesktop now waits for an ORPHANED browser tree
    # on THIS run's profile -- not a live one (a script's own first window, or
    # WebView2 legitimately sharing a browser), and not another worker's.

    # -- 25: the pure rule, over a synthetic process table.
    $t0 = Get-Date '2026-11-11T10:00:00'
    $R = 'C:\w1\ghoztty\EBWebView-debug'
    $tbl = @(
        [pscustomobject]@{ ProcessId = 60;  ParentProcessId = 1;   CreationDate = $t0;              CommandLine = 'ghoztty.exe' }
        [pscustomobject]@{ ProcessId = 70;  ParentProcessId = 1;   CreationDate = $t0.AddMinutes(9); CommandLine = 'reused.exe' }
        # orphaned tree: owner 50 is gone; the child is parented by the browser
        [pscustomobject]@{ ProcessId = 100; ParentProcessId = 50;  CreationDate = $t0.AddMinutes(1); CommandLine = "msedgewebview2.exe --user-data-dir=`"$R\EBWebView`"" }
        [pscustomobject]@{ ProcessId = 101; ParentProcessId = 100; CreationDate = $t0.AddMinutes(1); CommandLine = "msedgewebview2.exe --type=renderer --user-data-dir=`"$R\EBWebView`"" }
        # live owner 60, started before its browser
        [pscustomobject]@{ ProcessId = 200; ParentProcessId = 60;  CreationDate = $t0.AddMinutes(2); CommandLine = "msedgewebview2.exe --user-data-dir=`"$R\EBWebView`"" }
        # owner pid 70 is alive but started AFTER the browser: a reused pid
        [pscustomobject]@{ ProcessId = 300; ParentProcessId = 70;  CreationDate = $t0.AddMinutes(3); CommandLine = "msedgewebview2.exe --user-data-dir=`"$R\EBWebView`"" }
        # another worker's profile, orphaned: never this run's to wait for
        [pscustomobject]@{ ProcessId = 400; ParentProcessId = 51;  CreationDate = $t0.AddMinutes(1); CommandLine = 'msedgewebview2.exe --user-data-dir="C:\w2\ghoztty\EBWebView-debug\EBWebView"' }
    )
    $orph = @(Select-WebViewProfileOrphan -Processes $tbl -ProfileRoot $R | ForEach-Object { $_.ProcessId } | Sort-Object)
    Check 'an orphaned viewer tree on this profile is selected, children included' `
        (($orph -contains 100) -and ($orph -contains 101)) "selected: $($orph -join ',')"
    Check 'a tree whose app is still alive is not (a live window is not a teardown)' `
        ($orph -notcontains 200) "selected: $($orph -join ',')"
    Check 'an owner pid reused since the browser started counts as gone' `
        ($orph -contains 300) "selected: $($orph -join ',')"
    Check 'another worker''s profile is never this run''s to wait for' `
        ($orph -notcontains 400) "selected: $($orph -join ',')"
    $threw = $false
    try { $null = Select-WebViewProfileOrphan -Processes $tbl -ProfileRoot 'C:\w1\ghoztty\EBWebView' } catch { $threw = $true }
    Check 'THE RULE: the release profile (the user''s terminal) is refused outright' $threw ''
    Check 'the profile root is the debug one under the given LOCALAPPDATA' `
        ((Get-WebViewAppProfileRoot -LocalAppData 'C:\w1\') -eq $R) (Get-WebViewAppProfileRoot -LocalAppData 'C:\w1\')

    # Live: an orphan is a fixture whose launcher has exited. The launcher is a
    # throwaway powershell that starts the fixture and returns.
    $Lad = Join-Path $Sandbox 'lad'
    $ProfRoot = Get-WebViewAppProfileRoot -LocalAppData $Lad
    $OtherRoot = Get-WebViewAppProfileRoot -LocalAppData (Join-Path $Sandbox 'lad-other')
    $launcher = Join-Path $Sandbox 'orphan-launcher.ps1'
    Set-Content -LiteralPath $launcher -Encoding ASCII -Value @'
param([string]$Fixture, [string]$Signal, [string]$Marker)
$null = Start-Process -FilePath $Fixture -ArgumentList '/c', "waitfor /t 600 $Signal > nul & rem $Marker" -WindowStyle Hidden -PassThru
'@
    function Start-OrphanFixture {
        param([string]$Marker)
        $script:FixtureSeq++
        $signal = "GhozttyWv2SettleFixture$($script:FixtureSeq)"
        & powershell -NoProfile -ExecutionPolicy Bypass -File $launcher -Fixture $Fixture -Signal $signal -Marker $Marker | Out-Null
        for ($i = 0; $i -lt 50; $i++) {
            $seen = @(Get-CimInstance Win32_Process -Filter "Name='msedgewebview2.exe'" -ErrorAction SilentlyContinue |
                    Where-Object { $_.CommandLine -and $_.CommandLine -like "*$signal *" })
            if ($seen.Count -gt 0) {
                $o = [pscustomobject]@{ Id = [int]$seen[0].ProcessId }
                $script:Started += $o
                return $o
            }
            Start-Sleep -Milliseconds 100
        }
        throw "orphan fixture $signal never appeared"
    }

    # -- 26: a clear profile costs nothing and prints nothing.
    $clear = Wait-WebViewProfileSettle -ProfileRoot $ProfRoot -TimeoutSeconds 5
    Check 'a launch onto a clear profile does not wait' `
        ($clear.Settled -and -not $clear.Waited -and $clear.WaitedMs -lt 1500) "settled=$($clear.Settled) waited=$($clear.WaitedMs)ms"
    Check 'and says nothing' ((Format-WebViewProfileSettle -Settle $clear) -eq '') (Format-WebViewProfileSettle -Settle $clear)

    # -- 27: a LIVE owner on this profile (this harness is its parent) is not
    # waited for, and neither is an orphan on another worker's profile.
    $live = Start-Fixture -Marker "--user-data-dir=$ProfRoot\EBWebView"
    $foreignOrphan = Start-OrphanFixture -Marker "--user-data-dir=$OtherRoot\EBWebView"
    $notMine = Wait-WebViewProfileSettle -ProfileRoot $ProfRoot -TimeoutSeconds 5
    Check 'a live app''s browser and another worker''s orphan do not hold the launch' `
        ($notMine.Settled -and -not $notMine.Waited) "settled=$($notMine.Settled) remaining=$($notMine.Remaining)"
    Stop-Fixture $live
    Stop-Fixture $foreignOrphan

    # -- 28: the give-up. An orphan that never exits is waited for, bounded,
    # and the line names it.
    $stuck = Start-OrphanFixture -Marker "--user-data-dir=$ProfRoot\EBWebView"
    $gaveUp = Wait-WebViewProfileSettle -ProfileRoot $ProfRoot -TimeoutSeconds 1
    Check 'an orphan on this profile is waited for, and the wait is bounded' `
        ((-not $gaveUp.Settled) -and $gaveUp.Remaining -ge 1 -and $gaveUp.WaitedMs -lt 5000) `
        "settled=$($gaveUp.Settled) remaining=$($gaveUp.Remaining) waited=$($gaveUp.WaitedMs)ms"
    $gaveLine = Format-WebViewProfileSettle -Settle $gaveUp
    Check 'a give-up SAYS so, naming the profile and T1477' `
        ($gaveLine -match 'PROFILE NOT SETTLED' -and $gaveLine -match 'T1477' -and
            $gaveLine.Contains($ProfRoot)) $gaveLine

    # -- 29: it really WAITS: the orphan exits a moment from now.
    $killer3 = Start-Job -ScriptBlock {
        param($TargetPid)
        Start-Sleep -Milliseconds 1500
        Start-Process -FilePath 'taskkill.exe' -ArgumentList '/T', '/F', '/PID', $TargetPid -Wait -WindowStyle Hidden -ErrorAction SilentlyContinue
    } -ArgumentList $stuck.Id
    $waited = Wait-WebViewProfileSettle -ProfileRoot $ProfRoot -TimeoutSeconds 30
    Receive-Job $killer3 -Wait -AutoRemoveJob -ErrorAction SilentlyContinue | Out-Null
    Check 'a launch blocks until the previous tree is really gone' `
        ($waited.Settled -and $waited.Waited -and $waited.WaitedMs -ge 1000) `
        "settled=$($waited.Settled) waited=$($waited.WaitedMs)ms"
    $waitLine = Format-WebViewProfileSettle -Settle $waited
    Check 'and the wait is visible in the launching script''s output' `
        ($waitLine -match 'waited \d+ms' -and $waitLine -match 'T1477') $waitLine

    # -- 30-31: the wiring. Start-OnTestDesktop is the one launcher every GUI
    # script goes through; the settle is only a fix if it is called there,
    # and only for an app launch (a +verb client hosts no viewer).
    $tdSrc = Get-Content -LiteralPath (Join-Path $PSScriptRoot 'lib\TestDesktop.ps1') -Raw
    $startFn = [regex]::Match($tdSrc, '(?s)function Start-OnTestDesktop \{.*?\n\}').Value
    Check 'Start-OnTestDesktop runs the profile settle and prints its line' `
        ($startFn -match 'Wait-WebViewProfileSettle -ProfileRoot' -and $startFn -match 'Format-WebViewProfileSettle') $null
    Check 'the settle runs BEFORE the process is started' `
        ($startFn.IndexOf('Wait-WebViewProfileSettle') -ge 0 -and
            $startFn.IndexOf('Wait-WebViewProfileSettle') -lt $startFn.IndexOf('.StartProcess(')) $null
    Check 'a +verb client launch is exempt' `
        ($startFn -match "(?s)StartsWith\('\+'\).{0,200}Get-WebViewAppProfileRoot") $null
    Check 'TestDesktop loads the shared library rather than a copy' `
        ($tdSrc -match 'scripts\\lib\\WebViewLane\.ps1') $null

    Complete-TestBody  # T1039: the run reached the end of its body
}
finally {
    foreach ($p in $Started) { try { Stop-Fixture $p } catch {} }
    # A fixture the SWEEP killed took only its shell; the blocked `waitfor`
    # under it is orphaned and would sit on the box for ten minutes. It is
    # named after this harness, so nothing else can be caught by this.
    foreach ($w in @(Get-CimInstance Win32_Process -Filter "Name='waitfor.exe'" -ErrorAction SilentlyContinue)) {
        if ($w.CommandLine -and $w.CommandLine -like '*GhozttyWv2SettleFixture*') {
            try { Stop-Process -Id $w.ProcessId -Force -ErrorAction SilentlyContinue } catch {}
        }
    }
    if (Test-Path $Sandbox) { Remove-Item $Sandbox -Recurse -Force -ErrorAction SilentlyContinue }
}

if ($script:Failures -eq 0) {
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $RepoRoot 'scripts\guard-due.ps1') `
        update -Guard webview-settle -Repo $RepoRoot 2>&1 | ForEach-Object { "  $_" }
}

Write-Host ''
Write-TestVerdict -Pass $script:Passes -Fail $script:Failures
