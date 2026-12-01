# T24 acceptance: the Windows update check (notify-only win-v* channel).
#
# The check lives in src/apprt/win32/App.zig + update_check.zig: on launch,
# channel builds (-Dwindows-update-check) fetch the GitHub releases list,
# scan for the newest `win-v*` tag, and show a tray balloon when it is
# newer than the running build. Dev builds never check; the
# GHOZTTY_UPDATE_URL env override force-enables the check (and bypasses
# the 1h throttle) so this script can drive a plain Debug build against
# canned file:// feeds (WinINet handles file:// URLs) plus one real-network
# smoke against the published channel.
#
# Scenarios (each = one GUI launch, stderr captured; Debug builds use the
# console subsystem so std.log lands on stderr):
#   1. feed win-v9.9.9 among Mac tags -> "update available" + balloon log
#   2. feed with Mac tags only        -> "no win-v release found"
#   3. feed win-v0.0.1 (older)        -> "up to date"
#   4. no env override -> flavor-dependent (probed via `+version`'s
#      "update check: on/off" line): dev builds must stay silent (gate);
#      channel builds (-Dwindows-update-check, e.g. a published release's
#      exe) must check the real channel.
#   5. real GitHub channel            -> check completes against the live
#      releases list (available or up-to-date, whichever matches HEAD's
#      version vs the published win-v tag)
#   6. the check REPEATS on a timer (T1171): a release published while the
#      app is running is found without a restart, and the version already
#      offered is not re-announced on every tick
#   7. a MANUAL check ALWAYS answers (T1563): over a release the automatic
#      check has already offered and is actively suppressing, asking again
#      offers it rather than saying nothing
#   8. the manual answer survives a DEAD TRAY (T1565): with every
#      notification made to fail, a manual check still puts its answer on
#      screen - in a window, which is where the person who clicked is looking
#   9. a manual check that finds NOTHING says so in that same window - "up
#      to date" is an answer, and silence is what T1563 was
#  10. an offer OUTLIVES the process that made it (T1673): a balloon is
#      missable, so the offer is written to disk and restored at the next
#      launch with no check at all - and re-offering the same version keeps
#      the original staleness clock rather than walking the badge back to
#      green
#  11. the affordance RETIRES when the build catches up: a record naming a
#      version this build has overtaken is dropped at launch, which is also
#      what cleans up after a successful install
#  12. a corrupt record costs the affordance and nothing else
#  13. an AUTOMATIC offer survives a DEAD TRAY (T1566): the balloon is
#      swallowed, and the menu affordance and the on-disk offer go up anyway,
#      so the next launch still says an update is waiting
#  14. the badge's colour ESCALATES on a window nobody touches (T1674): a
#      suppressed re-check repaints, so crossing the two-day line mid-run turns
#      the dot amber with no input at all
#  15. "Later" DEFERS, it does not dismiss (T1232): a real click on the offer
#      dialog's Later leaves the menu dot, the "Install Update" row and the
#      on-disk offer in place, and the next launch still shows it waiting
#  16. a REFUSED fetch is a failed check, never "up to date" (T3991): a 403
#      rate-limit and a 500 served over loopback http each make a manual check
#      say it could not check (and why), while a 200 on the same path still
#      offers (positive control) and a 200 without win-v still says up to date
param([string]$ExePath)

# T351: the shared reset/kill helpers (Stop-RepoGhoztty). Dot-sourced HERE, ahead
# of any isolation setup, because it drops an inherited $GHOZTTY_IPC_SOCKET - a
# test never wants the caller pane's endpoint.
. (Join-Path $PSScriptRoot 'lib\CleanSlate.ps1')
# T675: suppress the app's startup job self-escape - this harness tracks the
# pids it launches, and a pane-launched app would otherwise hand its work to
# a respawned twin mid-test.
$env:GHOZTTY_NO_STARTUP_ESCAPE = '1'
$ErrorActionPreference = 'Stop'
# T680: one private IPC endpoint for the whole run, claimed before anything
# launches or dials. This replaces the old per-scenario set/remove of
# GHOZTTY_PIPE_SUFFIX, which left gaps and reused a fixed name across runs.
. (Join-Path $PSScriptRoot 'lib\Isolation.ps1')
# T1241: every GUI launch below goes to the background test desktop.
. (Join-Path $PSScriptRoot 'lib\TestDesktop.ps1')
# T1511: the shared scorer. The dot-source is what ARMS the run, so the child
# process that writes this harness's guard stamp below refuses to write one
# over a run that unwound before its end.
. (Join-Path $PSScriptRoot 'lib\TestScore.ps1')
[void](Set-GhozttyTestIsolation -Tag 't24')
$repo = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
$exe = Join-Path $repo 'zig-out\bin\ghoztty.exe'
if ($ExePath) { $exe = $ExePath }
if (-not (Test-Path $exe)) { Write-Host "SETUP FAIL: $exe missing (zig build first)"; exit 1 }
# T1033: a private pipe suffix moves the APP endpoint only - the agent pipe and
# the state files stay build-mode derived - so the exe about to be launched is
# checked for the -debug lineage before the first launch, not assumed.
Assert-GhozttyIsolatedBuild -Exe $exe | Out-Null

$script:pass = 0
$script:fail = 0
function Assert([bool]$cond, [string]$label) {
    if ($cond) { $script:pass++; Write-Host "PASS  $label" }
    else { $script:fail++; Write-Host "FAIL  $label" -ForegroundColor Red }
}

function Kill-RepoInstances {
    # T351: one shared, path-exact kill (lib\CleanSlate.ps1) instead of a private
    # copy - the filter this replaced also matched a detached instance running from
    # zig-out-release (T53b), and every copy answered "does the agent go too" alone.
    [void](Stop-RepoGhoztty -Exe $exe -AppOnly -SettleMs 500)
}

$td = New-TestDesktop

$feedDir = Join-Path $env:TEMP 'ghoztty-t24-feeds'
New-Item -ItemType Directory -Force $feedDir | Out-Null

# Canned GitHub /releases list bodies (newest-first, compact JSON like the
# real API). Mac tags must be skipped by the scanner.
$feedNewer = '[{"tag_name":"v1.17.0","name":"mac"},{"tag_name":"win-v9.9.9","name":"win"},{"tag_name":"win-v1.0.0"}]'
$feedMacOnly = '[{"tag_name":"v1.17.0"},{"tag_name":"v1.16.2"},{"tag_name":"v1.16.1"}]'
$feedOlder = '[{"tag_name":"v1.17.0"},{"tag_name":"win-v0.0.1"}]'

# Launch the GUI with an optional GHOZTTY_UPDATE_URL, capture stderr for
# $waitSecs, kill it, return the stderr text.
function Run-Scenario([string]$label, [string]$updateUrl, [int]$waitSecs = 8) {
    Kill-RepoInstances
    $errFile = Join-Path $env:TEMP "ghoztty-t24-$label.err.txt"
    Remove-Item $errFile -ErrorAction SilentlyContinue
    if ($updateUrl) { $env:GHOZTTY_UPDATE_URL = $updateUrl }
    else { Remove-Item Env:GHOZTTY_UPDATE_URL -ErrorAction SilentlyContinue }
    # The private pipe (Set-GhozttyTestIsolation, top of file) means the
    # launch can't forward to a live instance and exit.
    try {
        # One retry on early exit: a launch racing a just-killed prior
        # instance occasionally dies during startup.
        $proc = $null
        foreach ($attempt in 1, 2) {
            # persistence: off. Each scenario launches and kills the GUI, so with
            # it on every later scenario restores the windows the earlier ones
            # left - and the update banner would be looked for in a pane this
            # run never opened (T158).
            # T1241: on the TEST desktop, so a scenario that launches the GUI
            # five times does not throw five windows across the user's screen.
            # -StdErr is the same capture -RedirectStandardError was: the app's
            # log is what every Assert below reads.
            $app = Start-OnTestDesktop -Exe $exe -Arguments @('--session-persistence=false') -StdErr $errFile
            $proc = $app.Process
            $deadline = (Get-Date).AddSeconds($waitSecs)
            while ((Get-Date) -lt $deadline -and -not $proc.HasExited) { Start-Sleep -Milliseconds 500 }
            if (-not $proc.HasExited) { break }
            Write-Host "NOTE ($label): GUI exited early (attempt $attempt)"
            Start-Sleep -Seconds 2
        }
        if ($proc.HasExited) {
            Write-Host "SETUP FAIL ($label): GUI exited early twice (code $($proc.ExitCode))"
            exit 1
        }
        Stop-Process -Id $proc.Id -Force -ErrorAction SilentlyContinue
        Start-Sleep -Milliseconds 500
    } finally {
        Remove-Item Env:GHOZTTY_UPDATE_URL -ErrorAction SilentlyContinue
    }
    if (Test-Path $errFile) { return [IO.File]::ReadAllText($errFile) }
    return ''
}

function New-Feed([string]$name, [string]$json) {
    $path = Join-Path $feedDir $name
    [IO.File]::WriteAllText($path, $json)
    return 'file:///' + ($path -replace '\\', '/')
}

# -- 1. newer win-v release -> update available + balloon ----------------
$log1 = Run-Scenario 'newer' (New-Feed 'newer.json' $feedNewer)
Assert ($log1 -match 'update available \(automatic\): current=\S+ latest=win-v9\.9\.9') 'newer: "update available" logged with win-v9.9.9'
Assert ($log1 -match 'showing update balloon for win-v9\.9\.9') 'newer: balloon shown on GUI thread'
Assert ($log1 -notmatch 'update check failed') 'newer: no fetch failure'

# -- 2. no win-v tags in the feed ----------------------------------------
$log2 = Run-Scenario 'maconly' (New-Feed 'maconly.json' $feedMacOnly)
Assert ($log2 -match 'no win-v release found') 'mac-only: scanner reports no win-v release'
Assert ($log2 -notmatch 'update available') 'mac-only: no update offered'
Assert ($log2 -notmatch 'showing update balloon') 'mac-only: no balloon'

# -- 3. older win-v release -> up to date --------------------------------
$log3 = Run-Scenario 'older' (New-Feed 'older.json' $feedOlder)
Assert ($log3 -match 'update check \(automatic\): up to date \(current=\S+ latest=win-v0\.0\.1\)') 'older: up-to-date logged'
Assert ($log3 -notmatch 'showing update balloon') 'older: no balloon'

# -- 4. no env override: dev builds gated, channel builds check ----------
# Probe the exe flavor from its own `+version` output (the private pipe means
# the "Running Instance" query finds nothing and only the CLI's own build
# section prints).
$verOut = Join-Path $env:TEMP 'ghoztty-t24-version.txt'
# persistence: n/a - a CLI invocation, which opens no window.
$vr = Invoke-OnTestDesktop -Exe $exe -Arguments @('+version') -TimeoutSec 15
if ($vr.TimedOut) { Write-Host 'SETUP FAIL: +version hung'; exit 1 }
[IO.File]::WriteAllText($verOut, $vr.Output)
$verText = $vr.Output
$isChannel = $verText -match 'update check: on \(win-v channel\)'
# The "off" reason is not fixed text: T1217 added "off (not the installed
# release)" beside the older "off (dev build)", and this probe went on
# demanding the older wording - which is why the whole scenario had been
# SETUP FAILing against a perfectly good zig-out build. Only the on/off
# verdict matters here; the parenthetical is the reason, not the answer.
if (-not $isChannel -and $verText -notmatch 'update check: off \(') {
    Write-Host 'SETUP FAIL: +version printed no "update check" line'; exit 1
}
# Channel builds throttle automatic checks to one per hour via this
# timestamp file; clear it so the scenario is deterministic.
Remove-Item (Join-Path $env:LOCALAPPDATA 'ghoztty\update_check_at') -ErrorAction SilentlyContinue
$log4 = Run-Scenario 'gated' ''
if ($isChannel) {
    Assert ($log4 -match 'update available \(|update check \(\w+\): up to date') 'no-override: channel build checks the real channel'
    Assert ($log4 -notmatch 'update check failed') 'no-override: channel check succeeded'
} else {
    Assert ($log4 -notmatch 'update available|up to date|no win-v release|update check failed') 'no-override: dev build never checks'
}

# -- 5. real channel smoke ------------------------------------------------
$log5 = Run-Scenario 'live' 'https://api.github.com/repos/dzearing/ghoztty/releases?per_page=30' 12
$liveOk = ($log5 -match 'update available \(\w+\): current=\S+ latest=win-v') -or
          ($log5 -match 'update check \(\w+\): up to date \(current=\S+ latest=win-v') -or
          ($log5 -match 'no win-v release found')
Assert $liveOk 'live: check completes against the real GitHub channel'
Assert ($log5 -notmatch 'update check failed') 'live: fetch + parse succeeded'
# Once win-v1.4.1+ is published the scanner must actually find it:
Assert ($log5 -match 'latest=win-v\d') 'live: a published win-v release was found'

# -- 6. the check REPEATS while the app runs (T1171) ---------------------
# The automatic check used to run once, at launch: a release published while
# a window was open reached it only on the next restart. It now re-asks on a
# timer, and the same version is offered ONCE - a deferred update must not
# re-balloon (and must not re-download) every tick.
#
# GHOZTTY_UPDATE_RECHECK_MS (Debug builds only) shortens the ten-minute
# cadence so a second tick is observable; the feed file is rewritten under the
# running app to publish a newer release mid-session.
$recheckFeed = Join-Path $feedDir 'recheck.json'
[IO.File]::WriteAllText($recheckFeed, $feedNewer)
$recheckUrl = 'file:///' + ($recheckFeed -replace '\\', '/')
Kill-RepoInstances
$errFile6 = Join-Path $env:TEMP 'ghoztty-t24-recheck.err.txt'
Remove-Item $errFile6 -ErrorAction SilentlyContinue
$env:GHOZTTY_UPDATE_URL = $recheckUrl
$env:GHOZTTY_UPDATE_RECHECK_MS = '3000'
$log6 = ''
try {
    $app6 = Start-OnTestDesktop -Exe $exe -Arguments @('--session-persistence=false') -StdErr $errFile6
    $proc6 = $app6.Process
    # Two ticks at the launch version: the first re-check must find win-v9.9.9
    # again and stay quiet about it.
    Start-Sleep -Seconds 9
    if ($proc6.HasExited) {
        Write-Host "SETUP FAIL (recheck): GUI exited early (code $($proc6.ExitCode))"; exit 1
    }
    # Publish a newer release under the running app.
    [IO.File]::WriteAllText($recheckFeed, '[{"tag_name":"win-v9.9.10"},{"tag_name":"win-v9.9.9"}]')
    Start-Sleep -Seconds 9
    Stop-Process -Id $proc6.Id -Force -ErrorAction SilentlyContinue
    Start-Sleep -Milliseconds 500
} finally {
    Remove-Item Env:GHOZTTY_UPDATE_URL -ErrorAction SilentlyContinue
    Remove-Item Env:GHOZTTY_UPDATE_RECHECK_MS -ErrorAction SilentlyContinue
}
if (Test-Path $errFile6) { $log6 = [IO.File]::ReadAllText($errFile6) }
Assert ($log6 -match 'showing update balloon for win-v9\.9\.9') 'recheck: launch check offers win-v9.9.9'
Assert ($log6 -match 'win-v9\.9\.9 already offered; not re-notifying') 'recheck: the check ran again and stayed quiet about the same version'
Assert (([regex]::Matches($log6, 'showing update balloon for win-v9\.9\.9')).Count -eq 1) 'recheck: the deferred version is offered exactly once'
Assert ($log6 -match 'update available \(automatic\): current=\S+ latest=win-v9\.9\.10') 'recheck: a release published mid-session is found without a restart'
Assert ($log6 -match 'showing update balloon for win-v9\.9\.10') 'recheck: the newer release raises a fresh notification'


# -- 7. a MANUAL check always answers, even about a deferred version (T1563)
# The user was eleven releases behind, asked "Check for Updates", and was told
# there was nothing. The hourly check had found the release, judged it newer,
# and stayed quiet because it had already offered it once - and the manual arm
# went down the same branch and returned with nothing on screen.
#
# The arm a user reaches (Help > Check for Updates...) is behind
# TrackPopupMenuEx, which needs real input the background test desktop cannot
# give, so GHOZTTY_UPDATE_MANUAL_MS (Debug builds only) fires exactly one
# manual check on a timer. Everything after that point is the user's path.
#
# One launch stages the whole state: the launch check offers win-v9.9.9 (so
# that version is now "already offered"), two automatic re-checks must stay
# quiet about it (T1171 preserved), and the manual check that follows must
# offer it again.
$manualFeed = Join-Path $feedDir 'manual.json'
[IO.File]::WriteAllText($manualFeed, $feedNewer)
$manualUrl = 'file:///' + ($manualFeed -replace '\\', '/')
Kill-RepoInstances
$errFile7 = Join-Path $env:TEMP 'ghoztty-t24-manual.err.txt'
Remove-Item $errFile7 -ErrorAction SilentlyContinue
$env:GHOZTTY_UPDATE_URL = $manualUrl
$env:GHOZTTY_UPDATE_RECHECK_MS = '3000'
$env:GHOZTTY_UPDATE_MANUAL_MS = '9000'
$log7 = ''
try {
    $app7 = Start-OnTestDesktop -Exe $exe -Arguments @('--session-persistence=false') -StdErr $errFile7
    $proc7 = $app7.Process
    # 9s of automatic ticks, then the scripted manual check, then room for it
    # to fetch a file:// feed and post its balloon.
    Start-Sleep -Seconds 15
    if ($proc7.HasExited) {
        Write-Host "SETUP FAIL (manual): GUI exited early (code $($proc7.ExitCode))"; exit 1
    }
    Stop-Process -Id $proc7.Id -Force -ErrorAction SilentlyContinue
    Start-Sleep -Milliseconds 500
} finally {
    Remove-Item Env:GHOZTTY_UPDATE_URL -ErrorAction SilentlyContinue
    Remove-Item Env:GHOZTTY_UPDATE_RECHECK_MS -ErrorAction SilentlyContinue
    Remove-Item Env:GHOZTTY_UPDATE_MANUAL_MS -ErrorAction SilentlyContinue
}
if (Test-Path $errFile7) { $log7 = [IO.File]::ReadAllText($errFile7) }

# The state the incident needed: offered once, then re-checked and suppressed.
Assert ($log7 -match 'showing update balloon for win-v9\.9\.9') 'manual: the launch check offered win-v9.9.9 first'
Assert ($log7 -match 'win-v9\.9\.9 already offered; not re-notifying') 'manual: the automatic re-check then suppressed it (T1171 preserved)'
Assert ($log7 -match 'scripted manual update check') 'manual: the scripted manual check fired'
# The assertion this whole scenario exists for, and it is deliberately about
# what the USER gets rather than what the check found: "update available
# (manual)" is logged BEFORE the notify decision, so it stays true even when
# the answer is then swallowed - which is exactly the confusion the incident
# turned on. What must be true is that a balloon follows the ask.
$manualOffer = 'update available \(manual\): current=\S+ latest=win-v9\.9\.9'
Assert ($log7 -match $manualOffer) 'manual: the manual check reached the release the automatic one is suppressing'
$afterAsk = ($log7 -split 'scripted manual update check')[-1]
# T1565: the answer to a question the user ASKED lands in a window, not in a
# balloon Windows is free to swallow. So what must follow the ask is the
# dialog, and the balloon count must NOT move - the automatic arm is the only
# thing that still uses the tray.
Assert ($afterAsk -match 'showing update dialog for win-v9\.9\.9 \(manual\)') 'manual: asking over an already-offered release OFFERS it - a window follows the ask'
Assert ($afterAsk -match 'update answer dialog:') 'manual: the offer is a dialog the user can act on'
Assert (([regex]::Matches($log7, 'showing update balloon for win-v9\.9\.9')).Count -eq 1) 'manual: the manual answer did not go to the tray (the launch balloon is the only one)'
Assert ($log7 -notmatch 'with nothing to show') 'manual: no manual check ended without an answer'
# Negative control for that assertion (T1133): the same regex, over the run
# above that never asked. It must find nothing there - otherwise the assert
# would be passing on text any run emits, and could not have caught T1563.
Assert ($log6 -notmatch $manualOffer) 'manual (negative control): the manual-offer assertion is red when nobody asked'
Assert (([regex]::Matches($log6, 'showing update balloon for win-v9\.9\.9')).Count -eq 1) 'manual (negative control): an unasked deferred version is still offered exactly once'


# -- 8. the answer survives a tray that refuses it (T1565) ------------------
# The half T1563 left open: everything a manual check had to say went through
# Shell_NotifyIconW, which is allowed to fail or be ignored - Focus Assist, a
# full-screen app, a shell that refused the icon ("NIM_SETVERSION failed for
# tray uid=2" is logged on this very box). "No update" and "the answer was
# thrown away" then look identical from where the user sits.
#
# GHOZTTY_TRAY_FAIL (Debug only) makes every notification fail, which is the
# demonstration: with the tray dead, a manual check must still put its answer
# on screen.
Kill-RepoInstances
$errFile8 = Join-Path $env:TEMP 'ghoztty-t24-traydead.err.txt'
Remove-Item $errFile8 -ErrorAction SilentlyContinue
$env:GHOZTTY_UPDATE_URL = $manualUrl
$env:GHOZTTY_UPDATE_MANUAL_MS = '4000'
$env:GHOZTTY_TRAY_FAIL = '1'
$log8 = ''
try {
    $app8 = Start-OnTestDesktop -Exe $exe -Arguments @('--session-persistence=false') -StdErr $errFile8
    $proc8 = $app8.Process
    Start-Sleep -Seconds 12
    if ($proc8.HasExited) {
        Write-Host "SETUP FAIL (traydead): GUI exited early (code $($proc8.ExitCode))"; exit 1
    }
    Stop-Process -Id $proc8.Id -Force -ErrorAction SilentlyContinue
    Start-Sleep -Milliseconds 500
} finally {
    Remove-Item Env:GHOZTTY_UPDATE_URL -ErrorAction SilentlyContinue
    Remove-Item Env:GHOZTTY_UPDATE_MANUAL_MS -ErrorAction SilentlyContinue
    Remove-Item Env:GHOZTTY_TRAY_FAIL -ErrorAction SilentlyContinue
}
if (Test-Path $errFile8) { $log8 = [IO.File]::ReadAllText($errFile8) }

Assert ($log8 -match 'tray balloon suppressed by GHOZTTY_TRAY_FAIL') 'traydead: the tray path really is failing for this run'
Assert ($log8 -match 'scripted manual update check') 'traydead: the scripted manual check fired'
$afterAsk8 = ($log8 -split 'scripted manual update check')[-1]
Assert ($afterAsk8 -match 'showing update dialog for win-v9\.9\.9 \(manual\)') 'traydead: the user who asked still gets the offer, in a window'
Assert ($afterAsk8 -match 'update answer dialog:') 'traydead: the answer reached a surface the shell cannot refuse'
# Negative control (T1133): the injection is off in scenario 7, so the line
# this scenario turns on must be absent there - otherwise it proves nothing.
Assert ($log7 -notmatch 'tray balloon suppressed by GHOZTTY_TRAY_FAIL') 'traydead (negative control): notifications are NOT suppressed without the injection'


# -- 9. "you are up to date" is an answer, and it lands in a window too -----
# The other half of a manual check's answers (T1565). Nothing is found, which
# is precisely the outcome the T1563 incident made indistinguishable from
# silence - so it has to be said where the person who clicked is looking.
$env:GHOZTTY_UPDATE_MANUAL_MS = '4000'
try {
    $log9 = Run-Scenario 'uptodate' (New-Feed 'uptodate.json' $feedOlder) 12
} finally {
    Remove-Item Env:GHOZTTY_UPDATE_MANUAL_MS -ErrorAction SilentlyContinue
}
Assert ($log9 -match 'scripted manual update check') 'uptodate: the scripted manual check fired'
$afterAsk9 = ($log9 -split 'scripted manual update check')[-1]
Assert ($afterAsk9 -match 'update check \(manual\): up to date') 'uptodate: the manual check concluded there is nothing newer'
Assert ($afterAsk9 -match 'update answer dialog: Ghoztty is up to date') 'uptodate: the user who asked is TOLD so, in a window'
Assert ($log9 -notmatch 'with nothing to show') 'uptodate: the check did not end without an answer'

# -- 10. an offer OUTLIVES the process that made it (T1673) ---------------
# The defect: the box's installed build was eighteen releases and fourteen
# days behind with two verified packages already staged, because the only
# affordance was a balloon and a balloon is missable by construction. Every
# hourly check afterwards logged "already offered; not re-notifying", and
# nothing in the window ever said an update was waiting.
#
# The fix's durable half is a record the app writes when it offers and reads
# at launch, so the affordance is up before the first network call and the
# escalation ladder measures from the FIRST time the user was told rather
# than from this process's start. This scenario drives it end to end: offer,
# restart, restore.
$offerPath = Join-Path $env:LOCALAPPDATA 'ghoztty\update-offer-debug.txt'
Remove-Item $offerPath -ErrorAction SilentlyContinue

$log10a = Run-Scenario 'persist-offer' (New-Feed 'persist.json' $feedNewer)
Assert ($log10a -match 'showing update balloon for win-v9\.9\.9') 'persist: the offer was made'
Assert (Test-Path $offerPath) 'persist: the offer was WRITTEN to disk, not only to a balloon'
$rec10 = if (Test-Path $offerPath) { [IO.File]::ReadAllText($offerPath) } else { '' }
Assert ($rec10 -match '(?m)^version=9\.9\.9\s*$') 'persist: the record names the offered version'
Assert ($rec10 -match '(?m)^first_offered_ms=\d{10,}\s*$') 'persist: the record carries the clock the escalation measures from'
$first10 = if ($rec10 -match '(?m)^first_offered_ms=(\d+)') { [int64]$Matches[1] } else { 0 }

# Restart with NO feed at all: what the app says now can only have come from
# the record, which is the whole point - on the user's box the check had
# succeeded eighteen times and they still saw nothing.
$log10b = Run-Scenario 'persist-restore' ''
Assert ($log10b -match 'restored pending update offer win-v9\.9\.9') 'persist: a fresh launch restores the offer with no check at all'

# ...and the staleness clock does NOT restart. A daily re-offer that reset it
# would leave a user a month behind wearing the same fresh-green dot, which is
# the reported defect wearing a new coat of paint.
$log10c = Run-Scenario 'persist-reoffer' (New-Feed 'persist2.json' $feedNewer)
$rec10c = if (Test-Path $offerPath) { [IO.File]::ReadAllText($offerPath) } else { '' }
$first10c = if ($rec10c -match '(?m)^first_offered_ms=(\d+)') { [int64]$Matches[1] } else { -1 }
Assert ($log10c -match 'restored pending update offer win-v9\.9\.9') 'persist: the re-offer run started from the stored offer'
Assert ($first10c -eq $first10) 'persist: re-offering the same version keeps the ORIGINAL clock'

# -- 11. the affordance retires when the build catches up (T1673) ---------
# The only honest reason for the dot to disappear is that the install landed.
# A record naming a version this build is no longer behind is dropped at
# launch - which is also what cleans up after a successful update, with no
# extra bookkeeping in the apply path (which cannot report back: it replaces
# the exe and the process is gone).
[IO.File]::WriteAllText($offerPath, "version=0.0.1`nfirst_offered_ms=1700000000000`n")
$log11 = Run-Scenario 'persist-retire' ''
Assert ($log11 -match 'update offer for win-v0\.0\.1 is no longer pending') 'retire: a record this build has overtaken is recognised'
Assert (-not (Test-Path $offerPath)) 'retire: and the record is deleted rather than left to nag forever'
Assert ($log11 -notmatch 'restored pending update offer') 'retire: nothing is restored from it'

# -- 12. a corrupt record costs the affordance, never the app (T1673) -----
# Fail-closed: the worst a damaged record may do is put the app back in the
# state it was in before any of this existed, with the hourly check still
# there to re-establish the offer.
[IO.File]::WriteAllText($offerPath, "version=1.2.3`nfirst_offered_ms=banana`n")
$log12 = Run-Scenario 'persist-corrupt' ''
Assert ($log12 -notmatch 'restored pending update offer') 'corrupt: an unparseable record restores nothing'
Assert ($log12 -notmatch 'panic|Unhandled exception') 'corrupt: and the app comes up regardless'
Remove-Item $offerPath -ErrorAction SilentlyContinue

# -- 13. an AUTOMATIC offer survives a tray that refuses it (T1566) --------
# Scenario 8 proved the MANUAL answer lands in a window when the tray is dead.
# The automatic arm deliberately stays a balloon - an unsolicited offer should
# not throw a modal at somebody mid-sentence - so what has to hold instead is
# that a swallowed balloon costs the user nothing: the menu dot and its
# "Install Update" row go up, and the offer is on disk for the next launch,
# with the balloon never having been seen at all.
$env:GHOZTTY_TRAY_FAIL = '1'
try {
    $log13a = Run-Scenario 'autotraydead' (New-Feed 'autotraydead.json' $feedNewer)
} finally {
    Remove-Item Env:GHOZTTY_TRAY_FAIL -ErrorAction SilentlyContinue
}
Assert ($log13a -match 'tray balloon suppressed by GHOZTTY_TRAY_FAIL') 'autotraydead: the balloon really was swallowed for this run'
Assert ($log13a -notmatch 'scripted manual update check') 'autotraydead: this is the AUTOMATIC arm - nobody asked'
Assert ($log13a -match 'update affordance up for win-v9\.9\.9') 'autotraydead: the in-app affordance went up with the balloon gone'
Assert (Test-Path $offerPath) 'autotraydead: the offer was written to disk, not only to the balloon that was swallowed'
# ...and it is still there tomorrow: a fresh launch, tray working, no feed.
$log13b = Run-Scenario 'autotraydead-restore' ''
Assert ($log13b -match 'restored pending update offer win-v9\.9\.9') 'autotraydead: the next launch still offers it with no check at all'
# Negative control (T1133): without an offer, no affordance line is logged,
# so the assertion above cannot be satisfied by a line that always prints.
Assert ($log3 -notmatch 'update affordance up') 'autotraydead (negative control): an up-to-date check raises no affordance'
Remove-Item $offerPath -ErrorAction SilentlyContinue

# -- 14. the escalation reaches a window NOBODY TOUCHES (T1674) ------------
# The badge's colour is decided at paint time, and the only thing that forced a
# paint on its own was a NEW offer. A re-check that finds the same version is
# suppressed (scenario 6), so an idle window could wear green for a day past the
# two-day amber line. The suppressed arm now repaints.
#
# Staged so the line is crossed MID-RUN with no input at all: the record says
# the offer went out two days ago less $marginMs, the launch check paints the
# badge green, and a suppressed re-check after the line must repaint it amber.
$marginMs = 9000
$staleAfterMs = [int64]2 * 24 * 60 * 60 * 1000
$first14 = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds() - $staleAfterMs + $marginMs
[IO.File]::WriteAllText($offerPath, "version=9.9.9`nfirst_offered_ms=$first14`n")
$env:GHOZTTY_UPDATE_RECHECK_MS = '3000'
try {
    $log14 = Run-Scenario 'idle-escalation' (New-Feed 'idle.json' $feedNewer) 20
} finally {
    Remove-Item Env:GHOZTTY_UPDATE_RECHECK_MS -ErrorAction SilentlyContinue
}
Assert ($log14 -match 'update badge painted available for win-v9\.9\.9') 'idle: the badge first went up green, inside the two-day line'
Assert ($log14 -match 'win-v9\.9\.9 already offered; not re-notifying') 'idle: the re-checks were the SUPPRESSED kind - nothing new was offered'
$refreshAt = $log14.IndexOf('update affordance refreshed for win-v9.9.9 (urgency=stale)')
$amberAt = $log14.IndexOf('update badge painted stale for win-v9.9.9')
Assert ($refreshAt -ge 0) 'idle: a suppressed re-check past the line refreshed the badge at the new rung'
Assert ($amberAt -gt $refreshAt -and $refreshAt -ge 0) 'idle: and the amber dot was PAINTED after that refresh, with nobody touching the window'
Assert (([regex]::Matches($log14, 'showing update balloon for win-v9\.9\.9')).Count -le 1) 'idle: the refresh repainted without re-announcing the offer'
Remove-Item $offerPath -ErrorAction SilentlyContinue

# -- 15. "Later" is a deferral, not a dismissal (T1232) --------------------
# The offer dialog's Later button is the decline a user actually makes. If it
# put the offer away, the menu dot and its "Install Update" row would go with
# it, and somebody who said "not now" - or who never saw the balloon and only
# met the dialog through Check for Updates - would be back to needing a
# command name to find the update again. So: answer the dialog with a real
# click on Later, and the offer must still be up, still on disk, and still
# there at the next launch.
#
# The oracle is the app's own read-back of the state the dot, the menu row and
# the palette all read (`pendingUpdate()`), logged at the moment Later is
# taken: `affordance=up` or `affordance=gone`. Not a sentence that is true by
# construction - a Later that cleared the offer prints `gone`.
function Get-DialogButtons([IntPtr]$Dlg) {
    return @(Get-TestChildWindows -Window $Dlg -Class 'Button' | ForEach-Object {
        [pscustomobject]@{ Ctl = $_; Text = (Get-TestControlText -Control ([IntPtr]$_.Hwnd)) }
    })
}
function Wait-ErrLog([string]$path, [string]$pattern, [int]$timeoutMs) {
    $deadline = [DateTime]::UtcNow.AddMilliseconds($timeoutMs)
    while ([DateTime]::UtcNow -lt $deadline) {
        if (Test-Path $path) {
            # Shared read: the app still holds its stderr open for writing, and
            # ReadAllText's exclusive-read open fails against that.
            $t = ''
            try {
                $fs = [IO.File]::Open($path, 'Open', 'Read', 'ReadWrite')
                try { $t = (New-Object IO.StreamReader($fs)).ReadToEnd() } finally { $fs.Dispose() }
            } catch { $t = '' }
            if ($t -match $pattern) { return $true }
        }
        Start-Sleep -Milliseconds 250
    }
    return $false
}
Remove-Item $offerPath -ErrorAction SilentlyContinue
Kill-RepoInstances
$errFile15 = Join-Path $env:TEMP 'ghoztty-t24-later.err.txt'
Remove-Item $errFile15 -ErrorAction SilentlyContinue
$env:GHOZTTY_UPDATE_URL = $manualUrl
$env:GHOZTTY_UPDATE_MANUAL_MS = '4000'
$log15 = ''
$laterClicked = $false
$dlg15 = [IntPtr]::Zero
$laterBtn15 = $null
$alive15 = $false
try {
    $app15 = Start-OnTestDesktop -Exe $exe -Arguments @('--session-persistence=false') -StdErr $errFile15
    $proc15 = $app15.Process
    $dlg15 = Wait-TestWindow -ProcessId $proc15.Id -Class 'GhozttyConfirmDialog' -TimeoutMs 20000
    if ($dlg15 -ne [IntPtr]::Zero) {
        $buttons15 = Get-DialogButtons $dlg15
        Write-Host "  buttons: $(($buttons15 | ForEach-Object { $_.Text }) -join ' | ')"
        $laterBtn15 = $buttons15 | Where-Object { $_.Text -eq 'Later' } | Select-Object -First 1
        if ($laterBtn15) {
            $h15 = [IntPtr]$laterBtn15.Ctl.Hwnd
            $r15 = Get-TestWindowRect -Window $h15
            Send-TestMouse -Window $dlg15 -Target $h15 `
                -X ([int](($r15.Left + $r15.Right) / 2)) -Y ([int](($r15.Top + $r15.Bottom) / 2)) `
                -Button left -Action click | Out-Null
            $laterClicked = Wait-ErrLog $errFile15 'user deferred win-v9\.9\.9' 10000
        }
    }
    Start-Sleep -Milliseconds 800
    $alive15 = -not $proc15.HasExited
    Stop-Process -Id $proc15.Id -Force -ErrorAction SilentlyContinue
    Start-Sleep -Milliseconds 500
} finally {
    Remove-Item Env:GHOZTTY_UPDATE_URL -ErrorAction SilentlyContinue
    Remove-Item Env:GHOZTTY_UPDATE_MANUAL_MS -ErrorAction SilentlyContinue
}
if (Test-Path $errFile15) { $log15 = [IO.File]::ReadAllText($errFile15) }

Assert ($dlg15 -ne [IntPtr]::Zero) 'later: the offer dialog came up (positive control for the scripted check)'
Assert ($null -ne $laterBtn15) 'later: the offer dialog has a "Later" button'
Assert $alive15 'later: the app is still running after Later'
Assert $laterClicked 'later: the click reached the app as a deferral'
Assert ($log15 -match 'user deferred win-v9\.9\.9; affordance=up') 'later: after Later the dot and the "Install Update" row are still up'
Assert ($log15 -notmatch 'user dismissed the offer') 'later: Later did not take the dismiss path'
Assert (Test-Path $offerPath) 'later: the offer is still on disk after Later'
# ...and someone who declined it yesterday still finds it today, with no
# balloon and no check: a fresh launch with no feed restores it.
$log15b = Run-Scenario 'later-restore' ''
Assert ($log15b -match 'restored pending update offer win-v9\.9\.9') 'later: the next launch still shows the declined update waiting'
# Negative control (T1133): the run that left the dialog unanswered (scenario
# 7) never logs a deferral, so the assertion above is about the click.
Assert ($log7 -notmatch 'user deferred') 'later (negative control): no deferral is logged when nobody answers'
Remove-Item $offerPath -ErrorAction SilentlyContinue


# -- 16. a REFUSED fetch is a failed check, never "up to date" (T3991) ------
# User report 2026-12-01: "windows builds saying there are no new updates when
# indeed there is". The fetch never read the HTTP status, so GitHub's 403 "API
# rate limit exceeded" page was scanned like a releases list, held no win-v
# tag, and a manual check answered "Ghoztty is up to date". file:// cannot
# carry a status, so this scenario serves the feed over http from a loopback
# TcpListener (HttpListener needs an admin-registered URL ACL) with a canned
# status line and headers.
. (Join-Path $PSScriptRoot 'lib\FreePort.ps1')
$feedServerScript = {
    param($Port, $Head, $Body)
    $listener = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Loopback, [int]$Port)
    $listener.Start()
    try {
        while ($true) {
            $client = $listener.AcceptTcpClient()
            try {
                $stream = $client.GetStream()
                $buf = New-Object byte[] 8192
                $stream.ReadTimeout = 5000
                try { [void]$stream.Read($buf, 0, $buf.Length) } catch {}
                $bodyBytes = [Text.Encoding]::UTF8.GetBytes([string]$Body)
                $h = [string]$Head + "Content-Type: application/json`r`nContent-Length: $($bodyBytes.Length)`r`nConnection: close`r`n`r`n"
                $headBytes = [Text.Encoding]::ASCII.GetBytes($h)
                $stream.Write($headBytes, 0, $headBytes.Length)
                $stream.Write($bodyBytes, 0, $bodyBytes.Length)
                $stream.Flush()
            } catch {
            } finally {
                try { $client.Close() } catch {}
            }
        }
    } finally { $listener.Stop() }
}
function Invoke-HttpFeedScenario([string]$label, [string]$head, [string]$body) {
    $port = Get-FreePort
    $job = Start-Job -ScriptBlock $feedServerScript -ArgumentList $port, $head, $body
    # Wait for the listener to accept (a handshake, not a guess). The probe
    # connects and closes at once, which the server's read sees as an empty
    # request and answers into a closed socket.
    $bindDeadline = (Get-Date).AddSeconds(15)
    $up = $false
    while (-not $up -and (Get-Date) -lt $bindDeadline -and $job.State -eq 'Running') {
        $probe = New-Object System.Net.Sockets.TcpClient
        try { $probe.Connect('127.0.0.1', $port); $up = $true } catch { Start-Sleep -Milliseconds 100 } finally { $probe.Close() }
    }
    if (-not $up) { Write-Host "SETUP FAIL ($label): feed server never listened on port $port"; exit 1 }
    $env:GHOZTTY_UPDATE_MANUAL_MS = '4000'
    try {
        return (Run-Scenario $label "http://127.0.0.1:$port/releases" 12)
    } finally {
        Remove-Item Env:GHOZTTY_UPDATE_MANUAL_MS -ErrorAction SilentlyContinue
        Stop-Job $job -ErrorAction SilentlyContinue
        Remove-Job $job -Force -ErrorAction SilentlyContinue
    }
}
$resetAt = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds() + 1800
$rlHead = "HTTP/1.1 403 rate limit exceeded`r`nX-RateLimit-Limit: 60`r`nX-RateLimit-Remaining: 0`r`nX-RateLimit-Reset: $resetAt`r`n"
$rlBody = '{"message":"API rate limit exceeded for 127.0.0.1. (But here''s the good news: Authenticated requests get a higher rate limit.)","documentation_url":"https://docs.github.com/rest/overview/resources-in-the-rest-api#rate-limiting"}'
$log16a = Invoke-HttpFeedScenario 'ratelimit' $rlHead $rlBody
Assert ($log16a -match 'scripted manual update check') 'ratelimit: the scripted manual check fired'
$after16a = ($log16a -split 'scripted manual update check')[-1]
Assert ($after16a -match 'update check \(manual\) failed: HTTP 403 rate_limited=true retry_in=(29|30)m') 'ratelimit: the 403 is logged as a rate-limited failure with its reset time'
Assert ($after16a -notmatch 'up to date|no win-v release found') 'ratelimit: a refused fetch is NOT read as "up to date" (the reported defect)'
Assert ($after16a -match 'update answer dialog: Ghoztty could not check for updates: GitHub is limiting requests from this network\. Try again in about (29|30) minutes\.') 'ratelimit: the user who asked is told GitHub refused, and when to try again'

$log16b = Invoke-HttpFeedScenario 'http500' "HTTP/1.1 500 Internal Server Error`r`n" '<html>oops</html>'
$after16b = ($log16b -split 'scripted manual update check')[-1]
Assert ($log16b -match 'scripted manual update check') 'http500: the scripted manual check fired'
Assert ($after16b -match 'update check \(manual\) failed: HTTP 500 rate_limited=false') 'http500: a server error is a failed check'
Assert ($after16b -notmatch 'up to date|no win-v release found') 'http500: and is never "up to date"'
Assert ($after16b -match 'update answer dialog: Ghoztty could not check for updates: GitHub answered HTTP 500\.') 'http500: the answer names the status'

# Positive control (T1133): the SAME http path with a 200 and a newer win-v
# still offers - so the two reds above are about the status, not about http.
$log16c = Invoke-HttpFeedScenario 'http200' "HTTP/1.1 200 OK`r`n" $feedNewer
$after16c = ($log16c -split 'scripted manual update check')[-1]
Assert ($after16c -match 'showing update dialog for win-v9\.9\.9 \(manual\)') 'http200 (positive control): a 200 over the same http path still offers the release'
Assert ($log16c -notmatch 'failed: HTTP') 'http200 (positive control): a 200 is not reported as a refusal'
Remove-Item $offerPath -ErrorAction SilentlyContinue
# ...and a 200 with no win-v tag is still the honest "up to date".
$log16d = Invoke-HttpFeedScenario 'http200-maconly' "HTTP/1.1 200 OK`r`n" $feedMacOnly
$after16d = ($log16d -split 'scripted manual update check')[-1]
Assert ($after16d -match 'no win-v release found') 'http200-maconly: a 200 without win-v still reads as no release'
Assert ($after16d -match 'update answer dialog: Ghoztty is up to date') 'http200-maconly: and only that answers "up to date"'
Remove-Item $offerPath -ErrorAction SilentlyContinue


Kill-RepoInstances
Remove-TestDesktop | Out-Null
Write-Host ''
# --- stamp (T783) ----------------------------------------------------------
# Only a clean run stamps, so a red harness stays due - which is the whole
# point of the row this writes to: before T1171 nothing tied this script to
# the code it covers, and it sat SETUP FAILing on a renamed `+version` string.
Complete-TestBody
if ($script:fail -eq 0) {
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot '..\..\scripts\guard-due.ps1') `
        update -Guard update-check -Repo $repo 2>&1 |
        ForEach-Object { Write-Host "  $_" }
}

Write-TestVerdict -Pass $script:pass -Fail $script:fail
