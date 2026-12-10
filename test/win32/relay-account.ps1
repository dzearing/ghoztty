# Relay account acceptance (T21a store, T93 brokered model, T141 GUI move).
# Renamed from ipc-relay-login.ps1: there is no +relay-login verb any more.
#
#   powershell -NoProfile -File test\win32\relay-account.ps1
#
# T141 moved sign-in/sign-out out of the CLI and into the machine chooser's
# account row (the Mac has never had a CLI verb for it). So this script proves:
#
#   1. the CLI verbs are GONE - +relay-login / +relay-logout are rejected and
#      no longer appear in +help. This is the deliverable, so it is asserted
#      first and it is a hard failure, not a warning.
#   2. GUI sign-in end to end: ctrl+shift+n opens the chooser, its account
#      button reads "Sign in with Google...", clicking it starts the brokered
#      flow (PKCE + loopback), the harness plays the browser, the code is
#      exchanged at the RELAY, a DPAPI account.dat appears, and the row flips
#      to the signed-in email + "Sign Out" WITHOUT reopening the chooser.
#   3. GUI sign-out on the same row: POST /oauth/signout with the session
#      bearer, account.dat removed, button back to "Sign in with Google...".
#   4. sign-in against a dead relay: the flow fails, the chooser stays up and
#      says so, and no account is written.
#   5. legacy pre-T93 store: the GUI account tier treats it as signed out, and
#      says so WITHOUT naming a CLI verb.
#   6. renew + rotation: a near-expiry stored session is renewed at the STORED
#      relay (Bearer = old token) and the rotated token is persisted.
#   6b. T3167: a renewal against a relay that STALLS runs off the GUI thread -
#      +list keeps answering in under a second while the +new-remote-window is
#      still waiting on the renew, and when the stalled renew finally fails with
#      no env token the verb still says "not signed in" without dialing.
#   7. account tier E2E: with a fresh session, +new-remote-window WITHOUT
#      --token dials a live relay+agent (needs go + ghoztty-agent).
#   7b. T713: signing out CLOSES that account-backed window, leaves a local
#      window untouched, and refuses a fresh relay dial until sign-in. Runs
#      inside 7's live relay+agent, which is the only environment on this box
#      where an account-backed window can exist at all. And the far session
#      DETACHED rather than ended (T1554): the far agent's own LIST_SESSIONS,
#      read through the chooser's `live=` count, still shows it running after
#      a re-sign-in, against a `+close`d control session that does not.
#   8. a build with NO Google client id - which is what SHIPS - offers no
#      sign-in button at all, says so in the row, and puts the remedy in the
#      hint (T747). Sections 2-4 all set GHOSTTY_GOOGLE_CLIENT_ID, which is how
#      a dead button shipped past a green suite; this one launches with
#      GHOZTTY_RELAY_NO_CLIENT_ID instead, so it measures the shipped state on
#      any seat - configured or not (T918) - and ends with the configured
#      relaunch as its control.
#   11. with a chooser open in TWO windows, a sign-in and a sign-out made from
#      the SECOND window's chooser relabel BOTH account rows (T1552; the result
#      used to reach only the first window's chooser, so the one clicked kept
#      saying "Sign in with Google").
#
# Sections 5-7 SEED the account store directly (a DPAPI blob in the current
# shape) instead of re-driving the GUI: what they exercise is the reader/renew
# tier, and keeping the chord grabs to sections 2-4 keeps the script fast and
# deterministic.
#
# T217: runs on a BACKGROUND Win32 desktop (test/win32/lib/TestDesktop.ps1), so
# it never takes the user's foreground - asserted at the end, not assumed. The
# private win32 driver (AcctDrv) this script used to carry is gone. Three notes
# on what the migration changed beyond the mechanics:
#
#   * the chooser sections no longer SKIP. They used to bail out whenever the
#     foreground grab lost its race ("those sections need the foreground; they
#     SKIP, never fail"), which quietly took the whole GUI half of this script
#     out of a run. On the test desktop the chord always lands, so a chooser
#     that does not open is now a hard SETUP FAIL.
#   * the account button is still activated with Send-TestControlClick
#     (BM_CLICK) rather than a synthetic mouse click, for the original reason:
#     it keeps the assertions about the ROW - its label flipping, its enabled
#     state - independent of whether a click landed on the right pixel.
#   * sections 5-7 used to let `+new-window` AUTO-SPAWN the GUI, which puts a
#     window on the user's desktop. They launch it on the test desktop now.
#
# T171 hardened three things after one unreproducible failure whose text was
# lost - a run that produced 30 assertions out of a full 53 and then simply
# stopped, with no SKIP line to explain it:
#
#   * PORTS ARE PER-RUN, not fixed numbers. Each fake relay (and the live relay
#     in section 7) gets a port the OS just handed out, and the port is asserted
#     FREE immediately before it is bound.
#   * A fake relay is up when it ANSWERS ITS OWN NONCE, not when a TCP connect
#     succeeds. A connect also succeeds against a dying listener from the
#     previous run and against any unrelated process holding the port.
#   * A TERMINATING error is an assertion failure with its message and line,
#     not a silent end of run - and a failing run KEEPS its temp directory
#     (both GUIs' stderr, every CLI's stdout, both hit logs) and prints the
#     path. Losing that evidence is what made the original failure a mystery.
#
# Self-contained and non-interactive. A raw-TCP "fake relay" serves the
# brokered endpoints (POST /oauth/exchange | /oauth/renew | /oauth/signout) and
# logs every hit; the account store is redirected to a temp path
# (GHOSTTY_ACCOUNT_STORE) so the box's real account is never touched. Only ever
# touches ghoztty processes running from the repo zig-out.
param(
    [string]$Exe = 'D:\git\ghoztty\zig-out\bin\ghoztty.exe',
    [string]$AgentExe = 'D:\git\ghoztty\zig-out\bin\ghoztty-agent.exe',
    [string]$RelaySrc = 'D:\git\ghoztty\relay',
    # 0 = pick a port nobody holds, per run (see Get-FreePort). These used to be
    # fixed numbers, which is a latent trap: two runs back to back can meet on
    # the same port while the previous run's listener is still dying, and then
    # "something is listening" is true of a socket that will never answer.
    [int]$FakeAPort = 0,
    [int]$FakeBPort = 0,
    [int]$RelayPort = 0,
    [switch]$NegativeControl,
    [switch]$Interactive
)

# T351: the shared reset/kill helpers (Stop-RepoGhoztty). Dot-sourced HERE, ahead
# of any isolation setup, because it drops an inherited $GHOZTTY_IPC_SOCKET - a
# test never wants the caller pane's endpoint.
. (Join-Path $PSScriptRoot 'lib\CleanSlate.ps1')

$ErrorActionPreference = 'Continue'
Add-Type -AssemblyName System.Security
# Isolate the IPC endpoint (inherited through CreateProcessW by the GUI, and
# through the environment by every Run-Cli): an instance answering the shared
# pipe would answer this run's +list about somebody else's windows.
$env:GHOZTTY_PIPE_SUFFIX = "-relayacct$PID"

. (Join-Path $PSScriptRoot 'lib\TestDesktop.ps1')
# Bounded teardown for the fake-relay jobs (T1517): this script's `finally`
# used to sit in `Stop-Job` forever, so a run that had finished all of its work
# never printed a verdict.
. (Join-Path $PSScriptRoot 'lib\JobTeardown.ps1')
. (Join-Path $PSScriptRoot 'lib\SharedLog.ps1')

# Every fake relay started by this run, so teardown reaps them by construction
# rather than by a hand-kept list of variables that the next section forgets to
# extend.
$script:relayJobs = New-Object System.Collections.ArrayList

# T1511: arms the run, so an unwound body neither prints a pass nor stamps.
. (Join-Path $PSScriptRoot 'lib\TestScore.ps1')

$script:failures = 0
$script:passes = 0
$script:skipped = 0
$script:negReached = $false
$tmp = Join-Path $env:TEMP "ghoztty-relay-acct-$PID"
New-Item -ItemType Directory -Force $tmp | Out-Null
New-Item -ItemType Directory -Force "$tmp\state" | Out-Null

# A port nobody holds: bind an ephemeral one and let it go. A port that WAS free
# a moment ago beats a guessed number - the fixed 47921/47922/47912 could still
# be held (or be in TIME_WAIT) from the previous run of this very script, which
# is hypothesis 1 of T171.
function Get-FreePort {
    $l = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Loopback, 0)
    $l.Start()
    $p = $l.LocalEndpoint.Port
    $l.Stop()
    return $p
}

# Is this port bindable RIGHT NOW? Asserted before each fake relay starts, so a
# port that is still held fails loudly here instead of turning into a fake relay
# that never came up and a section that mysteriously produces no assertions.
function Test-PortFree([int]$port) {
    try {
        $l = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Loopback, $port)
        $l.Start(); $l.Stop()
        return $true
    } catch { return $false }
}

if ($FakeAPort -eq 0) { $FakeAPort = Get-FreePort }
if ($FakeBPort -eq 0) { $FakeBPort = Get-FreePort }
if ($RelayPort -eq 0) { $RelayPort = Get-FreePort }
$StallPort = Get-FreePort

$AccountStore = "$tmp\account.dat"
# The device credential and the pending-revocation record (T1424) live side by
# side; the product derives the second from the first's directory, so pointing
# GHOSTTY_RELAY_ENV at the temp dir carries both out of the box's real state.
$RelayEnvPath = "$tmp\relay.env"
$PendingRevoke = "$tmp\pending-revoke.json"
# T1425: the suspended-enrollment record lives in the same directory, for the
# same reason - one GHOSTTY_RELAY_ENV carries the whole set into this sandbox.
$SuspendRec = "$tmp\suspended-enrollment.json"
$FakeABase = "http://127.0.0.1:$FakeAPort"
$FakeBBase = "http://127.0.0.1:$FakeBPort"
$RelayBase = "http://127.0.0.1:$RelayPort"
$SessTok = 'sess-e2e-1'
# Unique per run: what a fake relay echoes back so the harness can tell its own
# listener from any other process that has the port (T171).
$ProbeNonce = "n$PID-$(Get-Random -Minimum 100000 -Maximum 999999)"
$RenewedTok = 'sess-e2e-renewed'
$HitsA = "$tmp\hits-a.log"
$HitsB = "$tmp\hits-b.log"
# The signed-out button label, built with an explicit U+2026 so this file stays
# ASCII (the app renders a real ellipsis, matching the Mac's "Sign in with
# Google...").
$SignInLabel = "Sign in with Google$([char]0x2026)"

# Write-Host, not the pipeline: a helper that both asserts and RETURNS a value
# would otherwise hand its caller @('  PASS ...', $value) (the T217 batch-5
# trap), and Launch-Gui below does exactly that.
function Assert($name, $cond) {
    if ($cond) { Write-Host "  PASS $name"; $script:passes++ }
    else { Write-Host "  FAIL $name" -ForegroundColor Red; $script:failures++ }
}

function Get-Out($outfile) {
    if (Test-Path "$tmp\$outfile") { Get-Content "$tmp\$outfile" -Raw } else { '' }
}

# The relay job APPENDS to this file from another process. A read that landed
# while the old `Add-Content` writer held it threw "the file is being used by
# another process", which under `$ErrorActionPreference = 'Continue'` returned
# nothing and turned a hit that IS in the log into a FAIL - the bogus "FAIL
# signing back in RE-ENROLLED this machine (T1425)" T1517 was filed from. The
# writer now appends with AppendAllText and the read goes through the suite's
# one share-tolerant reader, which throws rather than return an empty log
# (lib\SharedLog.ps1, T1520).
function Get-Hits($hitsFile) { Read-SharedLog -Path $hitsFile -Raw }

# Run the CLI with a hard timeout (a hung GUI must fail the script, not hang it).
function Run-Cli($argsLine, $outfile, $timeoutSec = 20) {
    $p = Start-Process -FilePath cmd.exe -WindowStyle Hidden -PassThru `
        -ArgumentList "/c `"`"$Exe`" $argsLine > `"$tmp\$outfile`" 2>&1`""
    $null = $p.Handle   # before any wait, or ExitCode reads empty (lib\ExitCodeAudit.ps1)
    if (-not $p.WaitForExit($timeoutSec * 1000)) {
        Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue
        return $null
    }
    return $p.ExitCode
}

function Stop-TestProcs {
    # T351: one shared, path-exact kill (lib\CleanSlate.ps1) for the app and its
    # sibling agent - the private copies each filtered differently. The extra
    # process below is this script's own litter, so it stays local.
    [void](Stop-RepoGhoztty -Exe $Exe -SettleMs 0)
    Get-CimInstance Win32_Process -Filter "Name='ghoztty-relay-acct-e2e.exe'" |
        ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
    Start-Sleep -Seconds 1
}

# --- chooser control lookup --------------------------------------------------
# WHICH CONTROL IS WHICH comes from lib\ChooserControls.ps1 (T294), which
# TestDesktop.ps1 already dot-sources: `Get-ChooserAccountButton` (the LIVE one
# of the account row's two controls - T311 gave it a bordered button for the
# signed-out state and an owner-drawn link for the signed-in one, and hides
# whichever this state does not use), `Get-ChooserAccountStatusText` and
# `Get-ChooserHintText`.
#
# This script used to own private copies. Its account lookup identified the
# button by EXCLUDING the labels it is not (`New Window`, `Open`, `Cancel`) -
# an exclusion list that grows silently, and T177's Activity had just made it a
# member short. The repair keyed on position instead; the lookup asks the app
# for the control's own id now, so neither a new neighbour nor a relabel can
# reach it - and the LABEL stays free to be what the assertions here are about.
#
# Control text still comes from WM_GETTEXT, never GetWindowTextW, which is
# cross-process cached and reads stale for a label the app just changed in
# place - exactly this script's claim.

# Is `$h` the chooser itself or one of its descendants? Replaces the driver's
# GetParent walk: EnumChildWindows (Get-TestChildWindows) is recursive, so the
# membership test is the same statement without a second mechanism.
function Test-InsideChooser([IntPtr]$chooser, [IntPtr]$h) {
    if ($h -eq [IntPtr]::Zero) { return $false }
    if ($h -eq $chooser) { return $true }
    foreach ($c in Get-TestChildWindows -Window $chooser -Class '*') {
        if (([IntPtr]$c.Hwnd) -eq $h) { return $true }
    }
    return $false
}

# Start a raw-TCP fake relay serving the brokered OAuth endpoints (avoids
# HttpListener's URL-ACL admin requirement). Routes on the request line, logs
# "<METHOD> <PATH>|auth=<bearer>" per hit, and answers:
#   POST /oauth/exchange    -> 200 {session_token: $tok,      expiry: now+$ttl}
#   POST /oauth/renew       -> 200 {session_token: $renewTok, expiry: now+3600}
#   POST /oauth/signout     -> 204
#   GET  /v1/client/devices -> 200 {devices:[...]}
#   anything else           -> 404
#
# It also answers GET /__probe/<nonce> with that same nonce, which is how the
# harness tells THIS run's listener from whatever else happens to accept on the
# port (T171). Probe hits are deliberately not written to $hitsFile - the hit log
# is evidence about the app's traffic, and a harness probe in it would be a
# second thing every "did the app call X" assertion has to reason around.
function Start-FakeRelay($port, $tok, $ttl, $renewTok, $hitsFile, $nonce) {
    $pidFile = "$hitsFile.pid"
    Remove-Item $pidFile -ErrorAction SilentlyContinue
    $job = Start-Job -ScriptBlock {
        param($port, $tok, $ttl, $renewTok, $hitsFile, $nonce, $pidFile)
        # First statement, before anything can block: the harness ends this job
        # by pid, which is the only teardown that is bounded no matter what the
        # loop below is parked in (T1517).
        Set-Content -Path $pidFile -Value $PID
        function Resp200($body) {
            $p = [Text.Encoding]::UTF8.GetBytes($body)
            $h = "HTTP/1.1 200 OK`r`nContent-Type: application/json`r`nContent-Length: $($p.Length)`r`nConnection: close`r`n`r`n"
            return ([Text.Encoding]::UTF8.GetBytes($h) + $p)
        }
        $listener = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Loopback, $port)
        $listener.Start()
        $r204 = [Text.Encoding]::UTF8.GetBytes("HTTP/1.1 204 No Content`r`nConnection: close`r`n`r`n")
        $r404 = [Text.Encoding]::UTF8.GetBytes("HTTP/1.1 404 Not Found`r`nContent-Length: 0`r`nConnection: close`r`n`r`n")
        while ($true) {
            # Pending() + Start-Sleep, never a bare AcceptTcpClient(): a job
            # parked in that synchronous call can never service a stop request,
            # so the harness's own teardown hung forever on it (T1517). Polling
            # keeps a pipeline-interruptible point in every pass of the loop.
            if (-not $listener.Pending()) { Start-Sleep -Milliseconds 25; continue }
            $client = $listener.AcceptTcpClient()
            try {
                $stream = $client.GetStream()
                Start-Sleep -Milliseconds 80
                $buf = New-Object byte[] 16384
                $req = ''
                while ($stream.DataAvailable) {
                    $n = $stream.Read($buf, 0, $buf.Length)
                    if ($n -le 0) { break }
                    $req += [Text.Encoding]::UTF8.GetString($buf, 0, $n)
                }
                $line = ($req -split "`r`n")[0]
                $auth = ''
                if ($req -match 'Authorization:\s*Bearer\s+(\S+)') { $auth = $matches[1] }
                $now = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
                # The nonce guard is not paranoia: the first cut of this forgot to
                # pass $nonce into the job, and an empty one turns the pattern
                # into "any /__probe/ path", i.e. a probe that answers itself.
                $isProbe = ($nonce -and ($line -match "^GET /__probe/$nonce"))
                if (-not $isProbe) {
                    # Retry: the harness reads this log while we append to it,
                    # and a dropped hit line reads downstream as the app never
                    # having made the call (T1517).
                    foreach ($try in 1..20) {
                        try { [IO.File]::AppendAllText($hitsFile, "$line|auth=$auth`r`n"); break }
                        catch { Start-Sleep -Milliseconds 25 }
                    }
                }
                if ($isProbe) {
                    $out = Resp200 "{`"probe`":`"$nonce`"}"
                } elseif ($line -match '^POST /oauth/exchange') {
                    $body = "{`"session_token`":`"$tok`",`"expiry`":$($now + $ttl),`"email`":`"e2e@example.com`",`"picture`":`"https://x/p.png`"}"
                    $out = Resp200 $body
                } elseif ($line -match '^POST /oauth/renew') {
                    $body = "{`"session_token`":`"$renewTok`",`"expiry`":$($now + 3600),`"email`":`"e2e@example.com`"}"
                    $out = Resp200 $body
                } elseif ($line -match '^POST /oauth/signout') {
                    $out = $r204
                } elseif ($line -match '^GET /v1/agent/whoami') {
                    # T1421/T1424: the device-token side of the relay - which
                    # account a device belongs to, and removing it.
                    $out = Resp200 '{"email":"e2e@example.com","device_id":"dev-e2e","name":"E2E-Box"}'
                } elseif ($line -match '^POST /v1/agent/deenroll') {
                    $out = $r204
                } elseif ($line -match '^POST /v1/client/devices') {
                    # T1425: the account-authenticated enroll. The relay hands
                    # the raw device token over exactly once, which is why the
                    # client has to persist it or lose it.
                    $out = Resp200 '{"id":"dev-e2e-restored","name":"E2E-Box","token":"dev-tok-restored"}'
                } elseif ($line -match '^GET /v1/client/devices') {
                    $out = Resp200 '{"devices":[{"id":"dev-e2e","name":"E2E-Box","hostname":"e2e.local","online":true}]}'
                } else {
                    $out = $r404
                }
                $stream.Write($out, 0, $out.Length)
                $stream.Flush()
            } catch {}
            $client.Close()
        }
    } -ArgumentList $port, $tok, $ttl, $renewTok, $hitsFile, $nonce, $pidFile
    $null = $script:relayJobs.Add(@{ Job = $job; PidFile = $pidFile; Label = "fake relay on $port" })
    return $job
}

# T3167: a relay that accepts and then says NOTHING for $stallSec seconds before
# hanging up - the shape of a slow or wedged relay mid-renew. Every accept is
# logged to $hitsFile so the harness can see the renew reached it.
function Start-StallRelay($port, $stallSec, $hitsFile) {
    $pidFile = "$hitsFile.pid"
    Remove-Item $pidFile -ErrorAction SilentlyContinue
    $job = Start-Job -ScriptBlock {
        param($port, $stallSec, $hitsFile, $pidFile)
        Set-Content -Path $pidFile -Value $PID
        $listener = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Loopback, $port)
        $listener.Start()
        while ($true) {
            if (-not $listener.Pending()) { Start-Sleep -Milliseconds 25; continue }
            $client = $listener.AcceptTcpClient()
            foreach ($try in 1..20) {
                try { [IO.File]::AppendAllText($hitsFile, "accept $([DateTime]::UtcNow.ToString('o'))`r`n"); break }
                catch { Start-Sleep -Milliseconds 25 }
            }
            Start-Sleep -Seconds $stallSec
            try { $client.Close() } catch {}
        }
    } -ArgumentList $port, $stallSec, $hitsFile, $pidFile
    $null = $script:relayJobs.Add(@{ Job = $job; PidFile = $pidFile; Label = "stall relay on $port" })
    return $job
}

# Wait until the fake relay ANSWERS - not merely until something accepts on the
# port (T171). A TCP connect succeeds against a listener that is being torn down
# and against any unrelated process that happened to grab the port; only the
# nonce coming back proves the thing behind it is this run's fake relay and that
# it is serving requests. Returns the failure reason so the assertion can say
# what it saw.
function Wait-FakeRelay($port, $nonce) {
    $why = 'never tried'
    foreach ($i in 1..20) {
        try {
            $r = Invoke-WebRequest -UseBasicParsing -TimeoutSec 3 `
                -Uri "http://127.0.0.1:$port/__probe/$nonce"
            if ($r.StatusCode -eq 200 -and $r.Content -match [regex]::Escape($nonce)) {
                return @{ Ok = $true; Why = '' }
            }
            $why = "answered $($r.StatusCode) without the nonce"
        } catch { $why = $_.Exception.Message }
        Start-Sleep -Milliseconds 250
    }
    return @{ Ok = $false; Why = $why }
}

# Launch a GUI ON THE TEST DESKTOP, wired to a fake relay + a temp account
# store, with the browser open suppressed so the harness plays the browser
# itself. Session persistence off so a restore cannot hand this run a previous
# run's window (the T131 lesson). Returns { App, Pid, Top, Surface }.
function Launch-Gui($relayBase, $errlog, [switch]$NoClientId) {
    Remove-Item $errlog -ErrorAction SilentlyContinue
    $env:GHOSTTY_ACCOUNT_STORE = $AccountStore
    $env:GHOSTTY_RELAY_BASE = $relayBase
    # Sign-out REVOKES this machine's device enrollment (T1421) and, when that
    # fails, arms a retry that keeps trying (T1424). Both read relay.env, so
    # every GUI here gets a per-run one: without this the script's sign-outs
    # would reach for the box's REAL enrollment and the real relay behind it.
    $env:GHOSTTY_RELAY_ENV = $RelayEnvPath
    # -NoClientId is section 8's whole subject: the SHIPPED build carries no
    # -Dgoogle-client-id, so this is the state every real user meets. Every
    # other launch here sets one, which is exactly why the unconfigured path
    # went unmeasured until T747.
    #
    # Removing GHOSTTY_GOOGLE_CLIENT_ID is not enough to reach that state on a
    # seat that followed the documented setup: repo-root google-client-id.txt
    # BAKES an id into this very build (src/build/Config.zig:580-589), and no
    # environment variable can unbake it - Windows cannot even hold a
    # present-but-empty variable. GHOZTTY_RELAY_NO_CLIENT_ID is the product's
    # own knob for exactly this (relay_signin.env_force_unconfigured, T918): it
    # makes resolveClientId find nothing, so the section measures the shipped
    # experience on every seat instead of skipping itself on the configured
    # ones - which is the hole T747 slipped through.
    if ($NoClientId) {
        Remove-Item env:GHOSTTY_GOOGLE_CLIENT_ID -ErrorAction SilentlyContinue
        $env:GHOZTTY_RELAY_NO_CLIENT_ID = '1'
    } else {
        $env:GHOSTTY_GOOGLE_CLIENT_ID = 'cid-e2e'
    }
    $env:GHOSTTY_OAUTH_AUTH_ENDPOINT = "$FakeABase/authorize"
    $env:GHOZTTY_ENROLL_NO_OPEN = '1'
    $app = Start-OnTestDesktop -Exe $Exe -Arguments @('--session-persistence=false') -StdErr $errlog
    foreach ($k in 'GHOSTTY_ACCOUNT_STORE', 'GHOSTTY_RELAY_BASE', 'GHOSTTY_GOOGLE_CLIENT_ID',
        'GHOZTTY_RELAY_NO_CLIENT_ID', 'GHOSTTY_RELAY_ENV',
        'GHOSTTY_OAUTH_AUTH_ENDPOINT', 'GHOZTTY_ENROLL_NO_OPEN') {
        Remove-Item "env:$k" -ErrorAction SilentlyContinue
    }
    Start-Sleep -Seconds 3
    if ($app.Process -and $app.Process.HasExited) { return $null }
    $top = Wait-TestWindow -ProcessId $app.Pid -Class 'GhozttyWindow'
    if ($top -eq [IntPtr]::Zero) { return $null }
    $surface = Get-TestChildWindow -Window $top -Class 'GhozttyTerminal'
    if ($surface -eq [IntPtr]::Zero) { return $null }
    return @{ App = $app; Pid = $app.Pid; Top = $top; Surface = $surface }
}

# Open the chooser with ctrl+shift+n. Returns the chooser HWND, or
# [IntPtr]::Zero - which on the test desktop means the product did not open it,
# not that the harness lost a foreground race.
function Open-Chooser($g) {
    if (-not (Send-TestKeys -Window $g.Top -Target $g.Surface -Modifiers ctrl, shift -Key N)) {
        return [IntPtr]::Zero
    }
    $chooser = Wait-TestWindow -ProcessId $g.Pid -Class 'GhozttyMachineChooser' -TimeoutMs 4000
    if ($chooser -ne [IntPtr]::Zero) { Start-Sleep -Milliseconds 400 }
    return $chooser
}

# Ask the far agent behind relay device $devId how many sessions it is RUNNING
# (T1554). Opens the chooser, walks the cursor down until that device's row has
# loaded a roster - which is a LIST_SESSIONS over the relay, answered by the far
# agent - and returns the new line's `live=` count (tombstones excluded), or -1
# when no roster for the device loaded. Only a line written AFTER this call
# began counts, so an earlier read can never answer for this one.
function Read-FarRosterLive($g, $errlog, $devId) {
    $pattern = "chooser roster: loaded \d+ session\(s\) live=(\d+) target=\S+ device=$([regex]::Escape($devId))(?: |\r|\n|$)"
    $c0 = Get-Content $errlog -Raw -ErrorAction SilentlyContinue
    $before = if ($c0) { [regex]::Matches($c0, $pattern).Count } else { 0 }
    $ch = Open-Chooser $g
    if ($ch -eq [IntPtr]::Zero) { return -1 }
    $live = -1
    foreach ($step in 1..4) {
        Send-TestControlKey -Control $ch -Key Down | Out-Null
        foreach ($i in 1..40) {
            Start-Sleep -Milliseconds 250
            $c = Get-Content $errlog -Raw -ErrorAction SilentlyContinue
            if (-not $c) { continue }
            $m = [regex]::Matches($c, $pattern)
            if ($m.Count -gt $before) { $live = [int]$m[$m.Count - 1].Groups[1].Value; break }
        }
        if ($live -ge 0) { break }
    }
    Send-TestControlKey -Control $ch -Key Escape | Out-Null
    Start-Sleep -Milliseconds 400
    return $live
}

# Play the browser: the GUI logs "open this URL to sign in: <url>" to stderr;
# parse the redirect_uri + state out of it and GET the redirect with a code.
# States this run has already answered. The helper below is called more than
# once against the SAME stderr log - a sign-out and a sign-in inside one GUI
# (section 10) - and the first cut took `-match`'s FIRST hit, which is the
# previous attempt's URL. That replays a redirect at a loopback port that has
# already closed: the request fails, the helper still returns true, and the
# sign-in it was supposed to complete simply never finishes. Every assertion
# after it then measures a GUI that is still sitting on a consent screen.
$script:answeredStates = @{}

function Complete-BrowserRedirect($errlog, $timeoutSec = 20) {
    $redir = $null; $state = $null
    foreach ($i in 1..($timeoutSec * 4)) {
        Start-Sleep -Milliseconds 250
        $c = Get-Content $errlog -Raw -ErrorAction SilentlyContinue
        if (-not $c) { continue }
        # Newest first, and never one already answered.
        $urls = [regex]::Matches($c, 'open this URL to sign in: (\S+)')
        for ($k = $urls.Count - 1; $k -ge 0; $k--) {
            $url = $urls[$k].Groups[1].Value
            $rd = $null; $st = $null
            if ($url -match 'redirect_uri=([^&\s]+)') { $rd = [uri]::UnescapeDataString($matches[1]) }
            if ($url -match 'state=([^&\s]+)') { $st = $matches[1] }
            if ($rd -and $st -and -not $script:answeredStates.ContainsKey($st)) {
                $redir = $rd; $state = $st; break
            }
        }
        if ($redir -and $state) { break }
    }
    if (-not ($redir -and $state)) { return $false }
    $script:answeredStates[$state] = $true
    try {
        Invoke-WebRequest -UseBasicParsing -TimeoutSec 5 `
            -Uri "$redir/?code=FAKECODE-123&state=$state" | Out-Null
    } catch {}
    return $true
}

# Wait for the Nth occurrence of a stderr line. A GUI that signs in, out and in
# again logs `sign_in ok` twice, and waiting for the pattern would be satisfied
# by the FIRST one - i.e. by something that happened before the action under
# test even started.
function Wait-StderrCount($errlog, $pattern, $count, $timeoutSec = 20) {
    foreach ($i in 1..($timeoutSec * 4)) {
        Start-Sleep -Milliseconds 250
        $e = Get-Content $errlog -Raw -ErrorAction SilentlyContinue
        if ($e -and ([regex]::Matches($e, $pattern)).Count -ge $count) { return $true }
    }
    return $false
}

# Wait for a stderr line to appear (the GUI's own account-flow telemetry).
function Wait-Stderr($errlog, $pattern, $timeoutSec = 15) {
    foreach ($i in 1..($timeoutSec * 4)) {
        Start-Sleep -Milliseconds 250
        $e = Get-Content $errlog -Raw -ErrorAction SilentlyContinue
        if ($e -and $e -match $pattern) { return $true }
    }
    return $false
}

# Seed the account store with a DPAPI blob in the CURRENT (T93) shape.
function Write-AccountStore($token, $ttlSeconds, $relayBase) {
    $exp = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds() + $ttlSeconds
    $json = "{`"session_token`":`"$token`",`"expiry`":$exp,`"email`":`"e2e@example.com`",`"relay_base`":`"$relayBase`"}"
    $enc = [Security.Cryptography.ProtectedData]::Protect(
        [Text.Encoding]::UTF8.GetBytes($json), $null, 'CurrentUser')
    [IO.File]::WriteAllBytes($AccountStore, $enc)
}

# Write a pre-T93 (direct-Google) account store: DPAPI-protected legacy JSON.
function Write-LegacyStore {
    $json = '{"client_id":"cid-old","client_secret":"sec-old","refresh_token":"rt-legacy","email":"legacy@example.com"}'
    $enc = [Security.Cryptography.ProtectedData]::Protect(
        [Text.Encoding]::UTF8.GetBytes($json), $null, 'CurrentUser')
    [IO.File]::WriteAllBytes($AccountStore, $enc)
}

if (-not (Test-Path $Exe)) { "SETUP FAIL: $Exe not found"; exit 1 }
$exeAge = (Get-Date) - (Get-Item $Exe).LastWriteTime
if ($exeAge.TotalHours -gt 6) {
    "  WARN $Exe is $([int]$exeAge.TotalHours)h old - rebuild before trusting a pass"
}

Stop-TestProcs
Get-Job | Remove-Job -Force -ErrorAction SilentlyContinue
# The CLI forwards its own GHOSTTY_RELAY_TOKEN as --token, which would bypass
# the account tier under test - make sure it is absent for the whole run.
$savedTok = $env:GHOSTTY_RELAY_TOKEN
Remove-Item env:GHOSTTY_RELAY_TOKEN -ErrorAction SilentlyContinue

Start-TestForegroundWatch
$td = New-TestDesktop -Interactive:$Interactive

try {
    "== 0: start the fake brokered relays"
    "  ports: A=$FakeAPort B=$FakeBPort relay=$RelayPort  logs: $tmp"
    Assert "fake relay A port $FakeAPort is free before we bind it" (Test-PortFree $FakeAPort)
    Assert "fake relay B port $FakeBPort is free before we bind it" (Test-PortFree $FakeBPort)
    $null = Start-FakeRelay $FakeAPort $SessTok 3600 $RenewedTok $HitsA $ProbeNonce
    $null = Start-FakeRelay $FakeBPort $SessTok 30 $RenewedTok $HitsB $ProbeNonce
    $upA = Wait-FakeRelay $FakeAPort $ProbeNonce
    if (-not $upA.Ok) { "  (relay A never answered: $($upA.Why))" }
    Assert "fake relay A answers its probe" $upA.Ok
    $upB = Wait-FakeRelay $FakeBPort $ProbeNonce
    if (-not $upB.Ok) { "  (relay B never answered: $($upB.Why))" }
    $fakeBUp = $upB.Ok
    Assert "fake relay B answers its probe" $fakeBUp

    "== 1: the +relay-login / +relay-logout CLI verbs are gone (T141)"
    $code = Run-Cli '+relay-login --no-browser' 'gone1.out' 10
    Assert "+relay-login rejected" ($code -ne 0 -and $null -ne $code)
    Assert "+relay-login is reported as unrecognized" (
        (Get-Out 'gone1.out') -match 'unknown|invalid|no such|[Uu]nrecognized|not a valid')
    $code = Run-Cli '+relay-logout' 'gone2.out' 10
    Assert "+relay-logout rejected" ($code -ne 0 -and $null -ne $code)
    $code = Run-Cli '+help' 'help.out' 15
    $help = Get-Out 'help.out'
    Assert "+help does not advertise relay-login" (-not ($help -match 'relay-login'))
    Assert "+help does not advertise relay-logout" (-not ($help -match 'relay-logout'))
    Assert "+help still lists new-remote-window (positive control)" ($help -match 'new-remote-window')

    "== 2/3: GUI sign-in then sign-out from the chooser's account row"
    $errlog = "$tmp\gui-a.stderr.log"
    Remove-Item $AccountStore -ErrorAction SilentlyContinue
    $g = Launch-Gui $FakeABase $errlog
    if (-not $g) { Write-Host 'SETUP FAIL: GUI did not come up for the sign-in section'; $script:failures++; exit 1 }
    Assert "sign-in GUI is NOT enumerable on the interactive desktop" (
        -not (Test-TestDesktopLeak -ProcessId $g.Pid))

    $chooser = Open-Chooser $g
    if ($chooser -eq [IntPtr]::Zero) { Write-Host 'SETUP FAIL: ctrl+shift+n opened no chooser'; $script:failures++; exit 1 }
    Assert "chooser opened" ($chooser -ne [IntPtr]::Zero)
    # A chooser is MODELESS over its own window since T712 (Mac `78a21daa8`):
    # the terminal behind it keeps working while you decide. Cross-process, the
    # owner's enabled state is the only checkable form of that, and the claim
    # here is the opposite of the one this line carried until T712.
    Assert "owner window stays enabled while the chooser is up (T712)" (
        Test-TestWindowEnabled -Window $g.Top)

    $btn = Get-ChooserAccountButton -Chooser $chooser
    Assert "account row has a button" ($null -ne $btn)
    Assert "signed-out label is the Google sign-in" ($null -ne $btn -and $btn.Text -eq $SignInLabel)
    # T316: the signed-out row is the button alone, Mac's composition. The state
    # is named by the button's caption and by the footer hint, never a third
    # time in the band. Hidden as well as blank, because a STATIC the app failed
    # to fill would also read as ''.
    $so = Get-ChooserStatic -Chooser $chooser -Edge top
    Assert "signed-out row shows no status sentence (T316)" (
        $null -ne $so -and $so.Text -eq '' -and -not $so.Visible)
    Assert "the state is still named, in the footer hint" (
        (Get-ChooserHintText -Chooser $chooser) -match 'Not signed in')

    if ($null -ne $btn) {
        Send-TestControlClick -Control $btn.Hwnd | Out-Null
        # The flow runs off the GUI thread, so the chooser must still be up (and
        # its button in a disabled pending state) while the "browser" is open. A
        # synchronous sign-in would fail this.
        Start-Sleep -Milliseconds 800
        Assert "chooser still up while signing in" (Test-TestWindowExists -Window $chooser)
        $busy = Get-ChooserAccountButton -Chooser $chooser
        Assert "button disabled while signing in" ($null -ne $busy -and -not $busy.Enabled)
        # Disabling the focused button would drop keyboard focus for the whole
        # dialog (WM_KEYDOWN then arrives with hwnd == NULL and Enter/Escape/Tab
        # stop being routed). The row must hand focus off before it disables the
        # button.
        $busyFocus = Get-TestFocusedWindow -Window $chooser
        Assert "keyboard focus stays inside the chooser while busy" (
            $busyFocus -ne [IntPtr]::Zero -and (Test-InsideChooser $chooser $busyFocus))

        Assert "browser redirect delivered" (Complete-BrowserRedirect $errlog)
        Assert "GUI reports sign_in ok" (Wait-Stderr $errlog 'relay account: sign_in ok')
        Assert "exchange hit the relay" ((Get-Hits $HitsA) -match 'POST /oauth/exchange')
        Assert "account.dat written" (Test-Path $AccountStore)
        $blob = if (Test-Path $AccountStore) { Get-Content $AccountStore -Raw } else { '' }
        Assert "account.dat is not plaintext" (-not ($blob -match 'session_token'))

        # The row updates IN PLACE - no reopen.
        Start-Sleep -Milliseconds 600
        $after = Get-ChooserAccountButton -Chooser $chooser
        # -NegativeControl inverts THIS one: "signing in through the chooser's
        # account row flips the row to signed-in, in place" is the claim T141
        # exists for, and it normally passes, so the control discriminates.
        $flipped = ($null -ne $after -and $after.Text -eq 'Sign Out')
        $script:negReached = $true
        if ($NegativeControl) {
            Assert "NEGATIVE CONTROL: button did NOT flip to 'Sign Out'" (-not $flipped)
        } else {
            Assert "button flipped to 'Sign Out'" $flipped
        }
        Assert "button re-enabled" ($null -ne $after -and $after.Enabled)
        Assert "status shows the signed-in email" ((Get-ChooserAccountStatusText -Chooser $chooser) -eq 'e2e@example.com')
        Assert "device list refetched after sign-in" ((Get-Hits $HitsA) -match 'GET /v1/client/devices')

        "  -- 3: sign out on the same row"
        if ($null -ne $after) {
            Send-TestControlClick -Control $after.Hwnd | Out-Null
            Assert "GUI reports sign_out ok" (Wait-Stderr $errlog 'relay account: sign_out ok')
            Assert "signout hit with the session bearer" (
                (Get-Hits $HitsA) -match [regex]::Escape("POST /oauth/signout HTTP/1.1|auth=$SessTok"))
            Assert "account.dat gone" (-not (Test-Path $AccountStore))
            Start-Sleep -Milliseconds 500
            $out = Get-ChooserAccountButton -Chooser $chooser
            Assert "button back to the Google sign-in" ($null -ne $out -and $out.Text -eq $SignInLabel)
            # And the email goes with it: back to the signed-out composition,
            # which is the button on its own (T316).
            $back = Get-ChooserStatic -Chooser $chooser -Edge top
            Assert "status sentence gone again after sign out (T316)" (
                $null -ne $back -and $back.Text -eq '' -and -not $back.Visible)
            Assert "hint says signed out" ((Get-ChooserHintText -Chooser $chooser) -match 'Signed out|Already signed out')
        }
    }

    # The chooser reads raw WM_KEYDOWN through App.run's routing (it is not a
    # standard #32770), so a POSTED Escape reaches it.
    Send-TestControlKey -Control $chooser -Key Escape | Out-Null
    Start-Sleep -Milliseconds 400
    Assert "Escape closed the chooser" (-not (Test-TestWindowExists -Window $chooser))
    Assert "owner window is enabled again once the chooser is gone" (
        Test-TestWindowEnabled -Window $g.Top)
    Assert "app survived the account flow" (-not ($g.App.Process -and $g.App.Process.HasExited))

    if ($g.App.Process -and -not $g.App.Process.HasExited) {
        Stop-Process -Id $g.Pid -Force -ErrorAction SilentlyContinue
    }
    Start-Sleep -Milliseconds 800

    "== 4: sign-in against a dead relay -> fails, no account, chooser says so"
    $errlog2 = "$tmp\gui-dead.stderr.log"
    Remove-Item $AccountStore -ErrorAction SilentlyContinue
    $g2 = Launch-Gui 'http://127.0.0.1:1' $errlog2
    if (-not $g2) { Write-Host 'SETUP FAIL: GUI did not come up for the dead-relay section'; $script:failures++; exit 1 }
    Assert "dead-relay GUI is NOT enumerable on the interactive desktop" (
        -not (Test-TestDesktopLeak -ProcessId $g2.Pid))
    $ch2 = Open-Chooser $g2
    Assert "chooser opened (dead relay)" ($ch2 -ne [IntPtr]::Zero)
    if ($ch2 -ne [IntPtr]::Zero) {
        $b2 = Get-ChooserAccountButton -Chooser $ch2
        if ($null -ne $b2) { Send-TestControlClick -Control $b2.Hwnd | Out-Null }
        Assert "browser redirect delivered (dead relay)" (Complete-BrowserRedirect $errlog2)
        Assert "GUI reports sign_in failed" (Wait-Stderr $errlog2 'relay account: sign_in failed')
        Assert "no account.dat after failed sign-in" (-not (Test-Path $AccountStore))
        Start-Sleep -Milliseconds 500
        Assert "chooser survived the failure" (Test-TestWindowExists -Window $ch2)
        Assert "the failure is reported in the chooser" ((Get-ChooserHintText -Chooser $ch2) -match "ouldn't|failed|not completed")
        $b2b = Get-ChooserAccountButton -Chooser $ch2
        Assert "button re-enabled after failure" (
            $null -ne $b2b -and $b2b.Enabled -and $b2b.Text -eq $SignInLabel)
    }
    Assert "app survived a failed sign-in" (-not ($g2.App.Process -and $g2.App.Process.HasExited))
    if ($g2.App.Process -and -not $g2.App.Process.HasExited) {
        Stop-Process -Id $g2.Pid -Force -ErrorAction SilentlyContinue
    }
    Start-Sleep -Milliseconds 800

    # Sections 5-7 are CLI/reader-tier claims, but they still need a GUI for
    # +new-window / +new-remote-window to land in. Launching it here (rather
    # than letting the CLI auto-spawn it) is what keeps the window off the
    # user's desktop - an auto-spawn inherits the CLI's desktop, not this one.
    "== 5: legacy pre-T93 store -> the GUI account tier treats it as signed out"
    Write-LegacyStore
    Assert "legacy store staged" (Test-Path $AccountStore)
    $env:GHOSTTY_ACCOUNT_STORE = $AccountStore
    # The GUI's relay base is section 7's LIVE relay (not up yet - sections 5
    # and 6 dial with an explicit --relay= and never consult it). It is what the
    # machine chooser lists devices from, and 7b reads the far agent's roster
    # through exactly that list (T1554); pointed at fake relay A, the chooser
    # listed A's canned device and could never reach the real one.
    $g3 = Launch-Gui $RelayBase "$tmp\gui-cli.stderr.log"
    if (-not $g3) { Write-Host 'SETUP FAIL: GUI did not come up for the CLI sections'; $script:failures++; exit 1 }
    Assert "CLI-section GUI is NOT enumerable on the interactive desktop" (
        -not (Test-TestDesktopLeak -ProcessId $g3.Pid))
    $env:GHOSTTY_ACCOUNT_STORE = $AccountStore
    $code = Run-Cli '+new-window --target=acctbase' 'acctbase.out'
    Assert "base window exit 0" ($code -eq 0)
    Start-Sleep -Seconds 2
    $code = Run-Cli "+new-remote-window --relay=$FakeABase --device=zzz" 'legacyopen.out' 30
    $legacyOut = Get-Out 'legacyopen.out'
    Assert "legacy account tier refuses" ($code -ne 0 -and $legacyOut -match 'not signed in')
    Assert "refusal points at the chooser, not a deleted CLI verb" (
        $legacyOut -match 'machine chooser' -and -not ($legacyOut -match 'relay-login'))

    "== 6: near-expiry stored session -> renewed at the stored relay, rotation persisted"
    if (-not $fakeBUp) {
        "  SKIP renew case (fake relay B did not start)"
        $script:skipped++
    } else {
        Write-AccountStore $SessTok 30 $FakeBBase
        # The dial itself fails (fake relay has no ws endpoint) - what matters is
        # that the GUI RENEWED first (Bearer = the old token) instead of refusing.
        $code = Run-Cli "+new-remote-window --relay=$FakeBBase --device=zzz" 'renewopen.out' 30
        Assert "renew hit with the old bearer" (
            (Get-Hits $HitsB) -match [regex]::Escape("POST /oauth/renew HTTP/1.1|auth=$SessTok"))
        Assert "dial proceeded past auth (not 'not signed in')" ((Get-Out 'renewopen.out') -match 'failed to reach zzz')
        $plain = ''
        try {
            $raw = [IO.File]::ReadAllBytes($AccountStore)
            $plain = [Text.Encoding]::UTF8.GetString(
                [Security.Cryptography.ProtectedData]::Unprotect($raw, $null, 'CurrentUser'))
        } catch {}
        Assert "rotated token persisted" ($plain -match [regex]::Escape($RenewedTok))
    }

    "== 6b: a renew against a STALLED relay does not freeze the GUI (T3167)"
    $HitsStall = "$tmp\hits-stall.log"
    Remove-Item $HitsStall -ErrorAction SilentlyContinue
    $null = Start-StallRelay $StallPort 8 $HitsStall
    $stallUp = $false
    foreach ($i in 1..40) {
        if (-not (Test-PortFree $StallPort)) { $stallUp = $true; break }
        Start-Sleep -Milliseconds 100
    }
    Assert "stall relay listening on $StallPort" $stallUp
    if ($stallUp) {
        # Near expiry, stored relay = the staller: the account tier must renew
        # there. No env token, so a failed renew leaves no fallback.
        Write-AccountStore $SessTok 30 "http://127.0.0.1:$StallPort"
        $savedEnvTok = $env:GHOSTTY_RELAY_TOKEN
        $env:GHOSTTY_RELAY_TOKEN = $null
        $rw = Start-Process -FilePath cmd.exe -WindowStyle Hidden -PassThru `
            -ArgumentList "/c `"`"$Exe`" +new-remote-window --relay=$FakeBBase --device=zzz > `"$tmp\stallopen.out`" 2>&1`""
        $null = $rw.Handle   # before any wait, or ExitCode reads empty
        # Wait until the renew is actually parked at the relay, so the probe
        # below measures the GUI DURING the stall (positive control: without
        # the accept, a fast +list proves nothing).
        $accepted = $false
        foreach ($i in 1..50) {
            if ((Get-Hits $HitsStall) -match 'accept') { $accepted = $true; break }
            Start-Sleep -Milliseconds 100
        }
        Assert "the renew reached the stalled relay (positive control)" $accepted
        $sw = [Diagnostics.Stopwatch]::StartNew()
        $listCode = Run-Cli '+list' 'stalllist.out' 10
        $sw.Stop()
        $stillWaiting = -not $rw.HasExited
        "  +list during the stalled renew: exit=$listCode in $($sw.ElapsedMilliseconds) ms (verb still waiting: $stillWaiting)"
        Assert "+list answered during the stalled renew" ($listCode -eq 0)
        Assert "+list answered in under 1 s while the renew stalls" ($sw.ElapsedMilliseconds -lt 1000)
        Assert "the +new-remote-window was still waiting on the renew at the probe" $stillWaiting
        if (-not $rw.WaitForExit(40000)) { Stop-Process -Id $rw.Id -Force -ErrorAction SilentlyContinue }
        $stallOut = Get-Out 'stallopen.out'
        Assert "a failed renew with no env token still refuses 'not signed in'" (
            $rw.ExitCode -ne 0 -and $stallOut -match 'not signed in: sign in from the machine chooser')
        Assert "...and never dialed (no 'failed to reach')" (-not ($stallOut -match 'failed to reach'))
        $env:GHOSTTY_RELAY_TOKEN = $savedEnvTok
    }

    "== 7: account tier -> +new-remote-window with NO --token (live relay+agent)"
    $haveGo = [bool](Get-Command go -ErrorAction SilentlyContinue)
    $haveAgent = Test-Path $AgentExe
    if (-not ($haveGo -and $haveAgent)) {
        "  SKIP account-tier open (need go + ghoztty-agent; go=$haveGo agent=$haveAgent)"
        $script:skipped++
    } else {
        Push-Location $RelaySrc
        & go build -o "$tmp\ghoztty-relay-acct-e2e.exe" . 2>&1 | Select-Object -Last 2
        $goExit = $LASTEXITCODE
        Pop-Location
        Assert "relay builds" ($goExit -eq 0)

        if ($goExit -eq 0) {
            # The relay's DEV_AUTH accepts a client bearer only if it exactly equals
            # DEV_CLIENT_TOKEN. The account tier presents the stored relay session
            # token, so set DEV_CLIENT_TOKEN to that same value - then the
            # account-tier bearer is accepted end to end.
            Assert "relay port $RelayPort is free before we bind it" (Test-PortFree $RelayPort)
            $env:LISTEN_ADDR = "127.0.0.1:$RelayPort"; $env:METRICS_ADDR = '127.0.0.1:0'
            $env:DEV_AUTH = 'true'; $env:DEV_CLIENT_TOKEN = $SessTok
            $env:DEV_EMAIL = 'dev@example.com'; $env:STATE_DIR = "$tmp\state"
            $relay = Start-Process -FilePath "$tmp\ghoztty-relay-acct-e2e.exe" -PassThru -WindowStyle Hidden
            foreach ($k in 'LISTEN_ADDR', 'METRICS_ADDR', 'DEV_AUTH', 'DEV_CLIENT_TOKEN', 'DEV_EMAIL', 'STATE_DIR') {
                Remove-Item "env:$k" -ErrorAction SilentlyContinue
            }
            $healthy = $false
            foreach ($i in 1..20) {
                try { if ((Invoke-WebRequest -UseBasicParsing -Uri "$RelayBase/healthz" -TimeoutSec 2).StatusCode -eq 200) { $healthy = $true; break } }
                catch { Start-Sleep -Milliseconds 500 }
            }
            Assert "relay healthy" $healthy

            $dev = $null
            try {
                $dev = Invoke-RestMethod -Method Post -Uri "$RelayBase/v1/client/devices" `
                    -Headers @{ Authorization = "Bearer $SessTok" } `
                    -ContentType 'application/json' -Body '{"name":"acct-e2e"}'
            } catch {}
            Assert "device enrolled" ($null -ne $dev -and $dev.id)

            if ($healthy -and $dev) {
                # A fresh (long expiry) stored session so the account tier serves
                # the cached token without a renew.
                Write-AccountStore $SessTok 3600 $RelayBase

                $env:GHOSTTY_DEVICE_TOKEN = $dev.token
                $env:GHOSTTY_AGENT_HEARTBEAT = "$tmp\agent.heartbeat"
                # T1036: the agent answers for its own endpoints before it is launched.
                Assert-GhozttyIsolatedAgent -Exe $AgentExe | Out-Null
                $agent = Start-Process -FilePath $AgentExe -PassThru -WindowStyle Hidden `
                    -ArgumentList "--relay=$RelayBase", "--headless"
                Remove-Item env:GHOSTTY_DEVICE_TOKEN -ErrorAction SilentlyContinue
                Remove-Item env:GHOSTTY_AGENT_HEARTBEAT -ErrorAction SilentlyContinue
                Start-Sleep -Seconds 3
                Assert "agent running" (-not $agent.HasExited)

                $code = Run-Cli "+new-remote-window --relay=$RelayBase --device=$($dev.id) --name=acctwin" 'acctopen.out' 30
                Assert "account-tier open exit 0 (no --token)" ($code -eq 0)
                Start-Sleep -Seconds 2
                $code = Run-Cli '+list' 'acctlist.out'
                Assert "account-tier window registered" ((Get-Out 'acctlist.out') -match '\[target: acctwin\]')

                # --- 7b (T713): sign-out takes the account's windows with it -
                # The defect this closes: sign-out revoked the relay session and
                # deleted the local store, and then left this window open and
                # still attached, rendering another machine's shells. A LOCAL
                # window is the control - nobody signed in to open it, so it must
                # survive untouched.
                $code = Run-Cli '+new-window --target=localctl' 'localctl.out'
                Assert "local control window opened" ($code -eq 0)
                Start-Sleep -Seconds 2

                # The far session must outlive the sign-out (T1554): sign-out
                # closes the account's windows with T1390's DetachPin, so the
                # shell keeps running on the other machine. The process table
                # cannot say so here - the agent's shells sit behind a PTY
                # holder that escapes the process tree, and `--relay` mode keeps
                # no roster on disk - so the oracle is the FAR AGENT ITSELF,
                # asked over the wire: the machine chooser's device row runs
                # LIST_SESSIONS through the relay and logs `live=`, the rows
                # that are running sessions rather than tombstones.
                #
                # The control is in the same run: a second account window that
                # `+close` ENDS (remote-disconnect.ps1 section D's contract).
                # Before the sign-out the roster must read exactly one live
                # session - acctwin's. A count of 2 would mean an ended session
                # still reads live, and then "1 live after the sign-out" could
                # not tell a detach from a kill.
                $code = Run-Cli "+new-remote-window --relay=$RelayBase --device=$($dev.id) --name=acctkill" 'acctkill.out' 30
                Assert "control: second account window opened" ($code -eq 0)
                Start-Sleep -Seconds 2
                # A close is UNDOABLE for a few seconds (CloseUndo.zig): the
                # pane is parked and its session stays live until the undo
                # expires. Read the roster before that and the ended session
                # still counts, which is what the first cut of this did (live=2).
                $undoPat = 'undo expired: \d+ close\(s\) finalized'
                $undoLog = Get-Content "$tmp\gui-cli.stderr.log" -Raw -ErrorAction SilentlyContinue
                $undoBefore = if ($undoLog) { [regex]::Matches($undoLog, $undoPat).Count } else { 0 }
                $code = Run-Cli '+close --target=acctkill' 'acctkillclose.out' 20
                Assert "control: +close of the second account window returned 0" ($code -eq 0)
                Assert "control: the closed window's undo window expired, so its session is really ended" (
                    Wait-StderrCount "$tmp\gui-cli.stderr.log" $undoPat ($undoBefore + 1) 30)
                Start-Sleep -Seconds 2

                $preLive = Read-FarRosterLive $g3 "$tmp\gui-cli.stderr.log" $dev.id
                Assert "before sign-out the far agent reports exactly 1 live session - the +close'd one is not live, acctwin's is (live=$preLive)" (
                    $preLive -eq 1)

                $ch3 = Open-Chooser $g3
                Assert "chooser opened for the sign-out" ($ch3 -ne [IntPtr]::Zero)
                if ($ch3 -ne [IntPtr]::Zero) {
                    $so = Get-ChooserAccountButton -Chooser $ch3
                    Assert "row offers Sign Out while signed in" (
                        $null -ne $so -and $so.Text -eq 'Sign Out')
                    if ($null -ne $so) { Send-TestControlClick -Control $so.Hwnd | Out-Null }
                    Assert "GUI reports sign_out ok (live relay)" (
                        Wait-Stderr "$tmp\gui-cli.stderr.log" 'relay account: sign_out ok' 25)
                    Assert "sign-out closed the account's window (T713)" (
                        Wait-Stderr "$tmp\gui-cli.stderr.log" 'relay sign-out: closed 1 account window' 15)

                    Start-Sleep -Seconds 2
                    Run-Cli '+list' 'signoutlist.out' | Out-Null
                    $afterList = Get-Out 'signoutlist.out'
                    Assert "the account's remote window is gone" (
                        -not ($afterList -match '\[target: acctwin\]'))
                    Assert "the local window survived the sign-out" (
                        $afterList -match '\[target: localctl\]')

                    # And the other half of the contract: nothing new may be
                    # dialed on the account once it is signed out.
                    $code = Run-Cli "+new-remote-window --relay=$RelayBase --device=$($dev.id)" 'signedoutopen.out' 30
                    Assert "a signed-out relay dial is refused" (
                        $code -ne 0 -and (Get-Out 'signedoutopen.out') -match 'not signed in')

                    Send-TestControlKey -Control $ch3 -Key Escape | Out-Null
                    Start-Sleep -Milliseconds 400

                    # T1554: the far session DETACHED rather than ended. Sign
                    # back in (the relay's dev bearer is still good; only the
                    # local store went away) and ask the far agent again.
                    Write-AccountStore $SessTok 3600 $RelayBase
                    $postLive = Read-FarRosterLive $g3 "$tmp\gui-cli.stderr.log" $dev.id
                    Assert "after sign-out the far agent still runs acctwin's session - detached, not ended (live=$postLive)" (
                        $postLive -eq 1)
                    Remove-Item $AccountStore -ErrorAction SilentlyContinue
                }
                Run-Cli '+close --target=localctl' 'localctlclose.out' | Out-Null

                Run-Cli '+close --target=acctwin' 'acctclose.out' | Out-Null
                if ($agent) { Stop-Process -Id $agent.Id -Force -ErrorAction SilentlyContinue }
            }
            if ($relay) { Stop-Process -Id $relay.Id -Force -ErrorAction SilentlyContinue }
        }
    }

    "== cleanup of the sections 5-7 GUI"
    Run-Cli '+close --target=acctbase' 'acctclosebase.out' | Out-Null
    # Ghoztty is single-instance per pipe: a second launch FORWARDS to the
    # running app and exits, so section 8 gets no GUI of its own until this one
    # is gone. Every other section here already stops its GUI before the next
    # launch; sections 5-7 kept theirs alive for the CLI to drive.
    if ($g3 -and $g3.App.Process -and -not $g3.App.Process.HasExited) {
        Stop-Process -Id $g3.Pid -Force -ErrorAction SilentlyContinue
    }
    Start-Sleep -Seconds 2

    "== 8: a build with NO client id offers no sign-in button at all (T747)"
    # The defect: the shipped build carries no -Dgoogle-client-id, so every
    # press of a perfectly healthy-looking "Sign in with Google..." button
    # failed instantly with NoClientId - no browser, no visible reason - and the
    # user read the whole relay path as broken. Mac has never had this hole
    # (MachineChooserView.swift:1148-1155 branches on RelayAccount.isConfigured
    # and draws a sentence instead of a button); win32 drew the button
    # unconditionally.
    #
    # The other seven sections all set GHOSTTY_GOOGLE_CLIENT_ID, which is how
    # this shipped untested. This one deliberately runs unconfigured - and the
    # configured relaunch at the end is its control: same build, same chooser,
    # one launch environment apart.
    #
    # This section used to SKIP itself when macos\google-client-id.txt existed,
    # which was wrong twice over (T918): it read only the legacy path while
    # Config.zig prefers the repo-root spelling that the Windows seat is told to
    # use, so a documented setup produced six phantom FAILs describing a state
    # the build could not be in; and even fixed, a skip would delete this
    # coverage on every seat that has sign-in configured - the exact population
    # that runs the rest of this suite, and the reason T747 shipped. Launch-Gui
    # -NoClientId now sets GHOZTTY_RELAY_NO_CLIENT_ID, so the unconfigured
    # experience is measured everywhere and there is nothing left to skip.
    $errlog8 = "$tmp\gui-noid.stderr.log"
    Remove-Item $AccountStore -ErrorAction SilentlyContinue
    $g8 = Launch-Gui $FakeABase $errlog8 -NoClientId
    if (-not $g8) {
        Write-Host 'SETUP FAIL: GUI did not come up for the unconfigured section'; $script:failures++
    } else {
        $ch8 = Open-Chooser $g8
        Assert "chooser opened (no client id)" ($ch8 -ne [IntPtr]::Zero)
        if ($ch8 -ne [IntPtr]::Zero) {
            $both = @(Get-ChooserAccountButton -Chooser $ch8 -IncludeHidden)
            Assert "both account controls exist (the row is built, not missing)" ($both.Count -eq 2)
            $shown = @($both | Where-Object { $_.Visible })
            Assert "no account control is visible - there is nothing to press" ($shown.Count -eq 0)

            $st8 = Get-ChooserAccountStatusText -Chooser $ch8
            Assert "the row says sign-in is not set up, not 'Not signed in'" (
                $st8 -eq "Google sign-in isn't set up in this build")

            $hint8 = Get-ChooserHintText -Chooser $ch8
            Assert "the hint names the env var that would fix it" ($hint8 -match 'GHOSTTY_GOOGLE_CLIENT_ID')
            Assert "the hint names the setup doc" ($hint8 -match 'relay-oidc-setup\.md')
            Assert "the hint does NOT point at a button that is not drawn" (
                -not ($hint8 -match 'use Sign in with Google above'))

            # A hidden BUTTON still answers BM_CLICK, so this reaches the
            # app's own guard rather than the widget's visibility: a flow
            # that can only fail must not be started at all.
            Send-TestControlClick -Control $both[0].Hwnd | Out-Null
            Start-Sleep -Milliseconds 1200
            $err8 = if (Test-Path $errlog8) { Get-Content $errlog8 -Raw } else { '' }
            Assert "clicking the hidden button starts no browser flow" (
                -not ($err8 -match 'open this URL to sign in'))
            Assert "and reports no sign-in failure either" (
                -not ($err8 -match 'relay account: sign_in failed'))
            Assert "no account written" (-not (Test-Path $AccountStore))
            Assert "chooser survived the click" (Test-TestWindowExists -Window $ch8)
        }
        Assert "app survived the unconfigured chooser" (-not ($g8.App.Process -and $g8.App.Process.HasExited))
        if ($g8.App.Process -and -not $g8.App.Process.HasExited) {
            Stop-Process -Id $g8.Pid -Force -ErrorAction SilentlyContinue
        }
        Start-Sleep -Milliseconds 800
    }

    # CONTROL: the identical launch WITH a client id must show the button.
    # Without this, "no button" would also pass against a chooser whose
    # account row failed to build at all - and it is now doing double duty as
    # the proof that GHOZTTY_RELAY_NO_CLIENT_ID, not a broken launch, is what
    # made the button disappear above.
    $errlog8b = "$tmp\gui-id.stderr.log"
    $g8b = Launch-Gui $FakeABase $errlog8b
    if (-not $g8b) {
        Write-Host 'SETUP FAIL: GUI did not come up for the configured control'; $script:failures++
    } else {
        $ch8b = Open-Chooser $g8b
        Assert "chooser opened (control: client id present)" ($ch8b -ne [IntPtr]::Zero)
        if ($ch8b -ne [IntPtr]::Zero) {
            $b8b = Get-ChooserAccountButton -Chooser $ch8b
            Assert "CONTROL: with a client id the sign-in button IS visible" (
                $null -ne $b8b -and $b8b.Text -eq $SignInLabel)
            # The delta the section is about: an unconfigured build REPLACES
            # the button with a sentence, a configured one shows the button and
            # no sentence at all (T316).
            $c8b = Get-ChooserStatic -Chooser $ch8b -Edge top
            Assert "CONTROL: and the row carries no sentence beside it (T316)" (
                $null -ne $c8b -and $c8b.Text -eq '' -and -not $c8b.Visible)
        }
        if ($g8b.App.Process -and -not $g8b.App.Process.HasExited) {
            Stop-Process -Id $g8b.Pid -Force -ErrorAction SilentlyContinue
        }
        Start-Sleep -Milliseconds 800
    }

    # =========================================================================
    # 9: "Sign Out Anyway" arms a revocation and FINISHES it later (T1424)
    #
    # T1421 made a sign-out that could not revoke this machine refuse to lie
    # about it: the account stays signed in and the chooser offers "Sign Out
    # Anyway". What it did not do is finish the job - the machine stayed
    # listed, reachable and streamable from every other computer on the account
    # until the user remembered to remove it by hand somewhere else. This
    # section is the proof that it now completes itself, in the three ways the
    # user can meet it: while the app keeps running, at the next launch, and
    # never at all once they have signed back in on this machine.
    #
    # The relay the revocation is aimed at is a port that is DEAD at sign-out
    # time and brought up afterwards - which is what "the network came back"
    # looks like from the app's side, and the only version of this test that
    # can tell an armed retry from a lucky first attempt.
    "== 9: a forced sign-out arms a pending revocation and completes it (T1424)"
    $RevokePort = Get-FreePort
    $RevokeBase = "http://127.0.0.1:$RevokePort"
    $HitsR = "$tmp\hits-revoke.log"
    $DeviceTok = 'dev-tok-e2e'
    Assert "the revocation relay's port $RevokePort is free (it must be DEAD at sign-out)" (
        Test-PortFree $RevokePort)

    Set-Content -Path $RelayEnvPath -Encoding ascii -Value @(
        "RELAY_BASE=$RevokeBase", "DEVICE_TOKEN=$DeviceTok")
    Remove-Item $PendingRevoke -ErrorAction SilentlyContinue
    Remove-Item $AccountStore -ErrorAction SilentlyContinue

    $errlog9 = "$tmp\gui-revoke.stderr.log"
    $g9 = Launch-Gui $FakeABase $errlog9
    if (-not $g9) {
        Write-Host 'SETUP FAIL: GUI did not come up for the pending-revocation section'
        $script:failures++
    } else {
        $ch9 = Open-Chooser $g9
        Assert "chooser opened (pending revocation)" ($ch9 -ne [IntPtr]::Zero)
        if ($ch9 -ne [IntPtr]::Zero) {
            $b9 = Get-ChooserAccountButton -Chooser $ch9
            if ($null -ne $b9) { Send-TestControlClick -Control $b9.Hwnd | Out-Null }
            Assert "browser redirect delivered (T1424 setup)" (Complete-BrowserRedirect $errlog9)
            Assert "signed in for the sign-out under test" (Wait-Stderr $errlog9 'relay account: sign_in ok')
            Start-Sleep -Milliseconds 600

            $out9 = Get-ChooserAccountButton -Chooser $ch9
            Assert "row offers Sign Out" ($null -ne $out9 -and $out9.Text -eq 'Sign Out')
            if ($null -ne $out9) {
                Send-TestControlClick -Control $out9.Hwnd | Out-Null

                # The revocation is aimed at a relay that is not there, so the
                # sign-out ABORTS (T1421) and raises the confirmation.
                $dlg = [IntPtr]::Zero
                foreach ($i in 1..60) {
                    Start-Sleep -Milliseconds 500
                    $dlg = Get-TestWindow -ProcessId $g9.Pid -Class 'GhozttyConfirmDialog'
                    if ($dlg -ne [IntPtr]::Zero) { break }
                }
                Assert "an unrevokable sign-out raises the confirmation (T1421)" ($dlg -ne [IntPtr]::Zero)
                Assert "the account is still signed in behind it" (Test-Path $AccountStore)

                if ($dlg -ne [IntPtr]::Zero) {
                    $dlgText = (Get-TestControls -Window $dlg -Class 'Static' |
                        ForEach-Object { $_.Text }) -join ' '
                    # The promise is the deliverable: the dialog no longer asks
                    # the user to remember a chore on another computer.
                    Assert "the dialog says the app keeps trying (T1424)" ($dlgText -match 'keeps trying')

                    $ok = @(Get-TestControls -Window $dlg -Class 'Button' |
                        Where-Object { $_.Id -eq 1 })
                    Assert "the dialog has a Sign Out Anyway button" ($ok.Count -eq 1)
                    if ($ok.Count -eq 1) {
                        Assert "and it is labelled for the choice it makes" (
                            $ok[0].Text -match 'Sign Out Anyway')
                        Send-TestControlClick -Control $ok[0].Hwnd | Out-Null

                        $armed = $false
                        foreach ($i in 1..40) {
                            Start-Sleep -Milliseconds 250
                            if (Test-Path $PendingRevoke) { $armed = $true; break }
                        }
                        Assert "the forced sign-out ARMED a pending revocation on disk" $armed

                        # T1426: the signed-out row now SAYS the machine is
                        # still connected, under the Sign In button, the way
                        # Mac's chooser does (f3b1e5fb5). "still removing it"
                        # is what tells it apart from the footer's sign-out
                        # sentence, which also says "still connected".
                        $noteSeen = $false; $st9 = $null
                        foreach ($i in 1..20) {
                            $st9 = Get-ChooserAccountStatusText -Chooser $ch9
                            if ($st9 -match 'still removing it') { $noteSeen = $true; break }
                            Start-Sleep -Milliseconds 250
                        }
                        if (-not $noteSeen) { "  (account row read: '$st9')" }
                        Assert "the signed-out row says the machine is still connected (T1426)" $noteSeen
                        Assert "and names the account it is still connected to (T1426)" (
                            $st9 -match 'still connected to e2e@example\.com')
                        if ($armed) {
                            $rec = Get-Content $PendingRevoke -Raw
                            Assert "the record carries the device credential the retry needs" (
                                $rec -match [regex]::Escape($DeviceTok))
                            Assert "the record names the relay to aim it at" (
                                $rec -match [regex]::Escape("127.0.0.1:$RevokePort"))
                        }
                        Assert "the account store IS gone - they did sign out" (
                            -not (Test-Path $AccountStore))
                        # The credential is kept on purpose: it is the only
                        # thing that can ever revoke this machine.
                        Assert "relay.env is kept as the retry's own record" (Test-Path $RelayEnvPath)

                        # The network comes back only NOW, after the record and
                        # relay.env have been read. The first attempt fires the
                        # moment the record is armed, so a relay that was up any
                        # earlier would let a test pass with no retry at all -
                        # and a relay started right after the click (as this
                        # used to) let that attempt succeed and SPEND the record
                        # while the lines above were still reading it: 2 of 9
                        # runs on 2026-11-20 read an empty record and a deleted
                        # relay.env (T1553). Starting it here means attempt 0
                        # always fails and the 5s/15s backoff retry is what
                        # lands, which the 60s wait below covers.
                        $null = Start-FakeRelay $RevokePort $SessTok 3600 $RenewedTok $HitsR $ProbeNonce

                        $upR = Wait-FakeRelay $RevokePort $ProbeNonce
                        if (-not $upR.Ok) { "  (revocation relay never answered: $($upR.Why))" }
                        Assert "the revocation relay is up now (the network came back)" $upR.Ok

                        # No relaunch: the app that armed it finishes it.
                        $done = $false
                        foreach ($i in 1..120) {
                            Start-Sleep -Milliseconds 500
                            if ((Get-Hits $HitsR) -match [regex]::Escape(
                                    "POST /v1/agent/deenroll HTTP/1.1|auth=$DeviceTok")) {
                                $done = $true; break
                            }
                        }
                        Assert "the retry de-enrolled this machine WITHOUT a relaunch (T1424)" $done
                        $cleared = $false
                        foreach ($i in 1..20) {
                            Start-Sleep -Milliseconds 250
                            if (-not (Test-Path $PendingRevoke)) { $cleared = $true; break }
                        }
                        Assert "a confirmed revocation clears the record" $cleared
                        Assert "and the local device credential goes with it" (
                            -not (Test-Path $RelayEnvPath))

                        # T1426: and the line goes with the record, in the same
                        # open dialog - nothing tells the chooser the retry
                        # finished, so this is its poll tick (5s) noticing.
                        $noteGone = $false; $st9e = $null
                        foreach ($i in 1..40) {
                            $st9e = Get-ChooserAccountStatusText -Chooser $ch9
                            if ($st9e -notmatch 'still removing it') { $noteGone = $true; break }
                            Start-Sleep -Milliseconds 250
                        }
                        if (-not $noteGone) { "  (account row still reads: '$st9e')" }
                        Assert "the still-connected line clears once the revocation lands (T1426)" $noteGone
                    }
                }
            }
        }
        if ($g9.App.Process -and -not $g9.App.Process.HasExited) {
            Stop-Process -Id $g9.Pid -Force -ErrorAction SilentlyContinue
        }
        Start-Sleep -Milliseconds 800
    }

    "  -- 9b: an armed revocation is retried at the next LAUNCH"
    # The other half of "while it is armed": the app that armed it may never
    # run again in that session - the user closes the lid, the box reboots -
    # and the machine must still come off the account at the next start.
    $DeviceTok2 = 'dev-tok-e2e-2'
    Set-Content -Path $RelayEnvPath -Encoding ascii -Value @(
        "RELAY_BASE=$RevokeBase", "DEVICE_TOKEN=$DeviceTok2")
    Set-Content -Path $PendingRevoke -Encoding ascii -Value (
        '{"relay_base":"' + $RevokeBase + '","device_token":"' + $DeviceTok2 +
        '","account_email":"e2e@example.com","armed_at":1}')
    Remove-Item $AccountStore -ErrorAction SilentlyContinue

    $errlog9b = "$tmp\gui-revoke-relaunch.stderr.log"
    $g9b = Launch-Gui $FakeABase $errlog9b
    if (-not $g9b) {
        Write-Host 'SETUP FAIL: GUI did not come up for the relaunch retry'; $script:failures++
    } else {
        $done2 = $false
        foreach ($i in 1..60) {
            Start-Sleep -Milliseconds 500
            if ((Get-Hits $HitsR) -match [regex]::Escape(
                    "POST /v1/agent/deenroll HTTP/1.1|auth=$DeviceTok2")) {
                $done2 = $true; break
            }
        }
        Assert "a launch with the relay reachable finishes the armed revocation" $done2
        $cleared2 = $false
        foreach ($i in 1..20) {
            Start-Sleep -Milliseconds 250
            if (-not (Test-Path $PendingRevoke)) { $cleared2 = $true; break }
        }
        Assert "and clears the record at launch too" $cleared2
        Assert "app survived the launch retry" (-not ($g9b.App.Process -and $g9b.App.Process.HasExited))
        if ($g9b.App.Process -and -not $g9b.App.Process.HasExited) {
            Stop-Process -Id $g9b.Pid -Force -ErrorAction SilentlyContinue
        }
        Start-Sleep -Milliseconds 800
    }

    "  -- 9c: signing back in CANCELS the revocation when the machine is still live"
    # Re-adopting the machine has to win, or the retry loop would revoke the
    # machine the user just signed back in on - the same shape as the Mac
    # seat's "signed back in and the machine was simply gone" (f3b1e5fb5).
    #
    # The two bases here are deliberately different, and it is the only way the
    # assertion is attributable. relay.env names the LIVE fake relay, so the
    # sign-in can probe the credential and find it alive; the armed record names
    # a DEAD port, so the background retry can never be the thing that clears
    # it. Only the sign-in can satisfy this.
    $DeadRevokePort = Get-FreePort
    $DeviceTok3 = 'dev-tok-e2e-3'
    Set-Content -Path $RelayEnvPath -Encoding ascii -Value @(
        "RELAY_BASE=$FakeABase", "DEVICE_TOKEN=$DeviceTok3")
    Set-Content -Path $PendingRevoke -Encoding ascii -Value (
        '{"relay_base":"http://127.0.0.1:' + $DeadRevokePort + '","device_token":"' +
        $DeviceTok3 + '","account_email":"e2e@example.com","armed_at":1}')
    Remove-Item $AccountStore -ErrorAction SilentlyContinue

    $errlog9c = "$tmp\gui-revoke-signin.stderr.log"
    $g9c = Launch-Gui $FakeABase $errlog9c
    if (-not $g9c) {
        Write-Host 'SETUP FAIL: GUI did not come up for the sign-in cancellation'; $script:failures++
    } else {
        Assert "the record is still armed before the sign-in (dead relay)" (Test-Path $PendingRevoke)
        $ch9c = Open-Chooser $g9c
        Assert "chooser opened (sign-in cancellation)" ($ch9c -ne [IntPtr]::Zero)
        if ($ch9c -ne [IntPtr]::Zero) {
            # T1426: a chooser OPENED over an armed record says so from its
            # first frame - the case where the sign-out happened in an earlier
            # run and this dialog never saw it.
            $st9c = Get-ChooserAccountStatusText -Chooser $ch9c
            if ($st9c -notmatch 'still removing it') { "  (account row read: '$st9c')" }
            Assert "a chooser opened over an owed revocation shows the line (T1426)" (
                $st9c -match 'still connected to e2e@example\.com .* still removing it')
            # And it is SET the way Mac sets it: a wrapped caption block capped
            # at 280 of the chooser's 840, beside the button - at body size on
            # one line the sentence is ~460 wide and pushed the selected
            # machine's name out of the band. Taller than the one-line button
            # means it wrapped; its left edge a fifth of the way in means the
            # identity (mark + name) still has room.
            $note9c = Get-ChooserStatic -Chooser $ch9c -Edge top
            $btn9c = Get-ChooserAccountButton -Chooser $ch9c
            $cr9c = Get-TestWindowRect -Window $ch9c -Client
            if ($null -ne $note9c -and $null -ne $btn9c) {
                "  (note $($note9c.Width)x$($note9c.Height) at $($note9c.Left); button h=$($btn9c.Height); chooser w=$($cr9c.Width))"
                Assert "the note wraps to a block taller than the one-line button (T1426)" (
                    $note9c.Height -gt $btn9c.Height)
                Assert "the note is capped near Mac's 280 of 840 (T1426)" (
                    $note9c.Width -le [int]($cr9c.Width * 0.34))
                $winR9c = Get-TestWindowRect -Window $ch9c
                Assert "the note leaves the machine's name its room (T1426)" (
                    ($note9c.Left - $winR9c.Left) -ge [int]($cr9c.Width * 0.2))
            } else {
                Assert "the note and the account button can both be found (T1426)" $false
            }
            $b9c = Get-ChooserAccountButton -Chooser $ch9c
            if ($null -ne $b9c) { Send-TestControlClick -Control $b9c.Hwnd | Out-Null }
            Assert "browser redirect delivered (9c)" (Complete-BrowserRedirect $errlog9c)
            Assert "signed back in on this machine" (Wait-Stderr $errlog9c 'relay account: sign_in ok')
            $cancelled = $false
            foreach ($i in 1..40) {
                Start-Sleep -Milliseconds 250
                if (-not (Test-Path $PendingRevoke)) { $cancelled = $true; break }
            }
            Assert "signing in cancelled the pending revocation" $cancelled
            Assert "and did NOT take the machine's credential with it" (Test-Path $RelayEnvPath)
            # Signed in, the row is the email again - Mac shows the line only
            # under Sign In, and there is nothing left owed anyway.
            $st9c2 = $null
            foreach ($i in 1..20) {
                $st9c2 = Get-ChooserAccountStatusText -Chooser $ch9c
                if ($st9c2 -eq 'e2e@example.com') { break }
                Start-Sleep -Milliseconds 250
            }
            Assert "signed back in, the row shows the email, not the line (T1426)" (
                $st9c2 -eq 'e2e@example.com')
        }
        if ($g9c.App.Process -and -not $g9c.App.Process.HasExited) {
            Stop-Process -Id $g9c.Pid -Force -ErrorAction SilentlyContinue
        }
        Start-Sleep -Milliseconds 800
    }

    "  -- 9d: an email match ALONE does not cancel a revocation (T1425)"
    # f3b1e5fb5's correction, and the reason 9c had to grow a live relay. A
    # revocation whose POST landed with its response lost is indistinguishable
    # from one that failed, so cancelling because the same address signed back
    # in can leave a dead token in relay.env, the machine off the account, and
    # nothing left to notice. Here the credential's own relay cannot be reached
    # at all, so the honest answer is "still don't know" - and the record must
    # survive the sign-in rather than be thrown away on the strength of the
    # email.
    $DeadCredPort = Get-FreePort
    $DeviceTok4 = 'dev-tok-e2e-4'
    Assert "the credential's relay port $DeadCredPort is dead for 9d" (Test-PortFree $DeadCredPort)
    Set-Content -Path $RelayEnvPath -Encoding ascii -Value @(
        "RELAY_BASE=http://127.0.0.1:$DeadCredPort", "DEVICE_TOKEN=$DeviceTok4")
    Set-Content -Path $PendingRevoke -Encoding ascii -Value (
        '{"relay_base":"http://127.0.0.1:' + $DeadCredPort + '","device_token":"' +
        $DeviceTok4 + '","account_email":"e2e@example.com","armed_at":1}')
    Remove-Item $AccountStore -ErrorAction SilentlyContinue

    $errlog9d = "$tmp\gui-revoke-unknown.stderr.log"
    $g9d = Launch-Gui $FakeABase $errlog9d
    if (-not $g9d) {
        Write-Host 'SETUP FAIL: GUI did not come up for the unanswerable case'; $script:failures++
    } else {
        $ch9d = Open-Chooser $g9d
        Assert "chooser opened (unanswerable credential)" ($ch9d -ne [IntPtr]::Zero)
        if ($ch9d -ne [IntPtr]::Zero) {
            $b9d = Get-ChooserAccountButton -Chooser $ch9d
            if ($null -ne $b9d) { Send-TestControlClick -Control $b9d.Hwnd | Out-Null }
            Assert "browser redirect delivered (9d)" (Complete-BrowserRedirect $errlog9d)
            Assert "signed back in (9d)" (Wait-Stderr $errlog9d 'relay account: sign_in ok')
            Start-Sleep -Seconds 3
            Assert "an unanswerable relay leaves the revocation ARMED" (Test-Path $PendingRevoke)
            Assert "and the credential is left where the retry can still use it" (
                Test-Path $RelayEnvPath)
        }
        if ($g9d.App.Process -and -not $g9d.App.Process.HasExited) {
            Stop-Process -Id $g9d.Pid -Force -ErrorAction SilentlyContinue
        }
        Start-Sleep -Milliseconds 800
    }

    Remove-Item $RelayEnvPath -ErrorAction SilentlyContinue
    Remove-Item $PendingRevoke -ErrorAction SilentlyContinue
    Remove-Item $SuspendRec -ErrorAction SilentlyContinue

    # 10: signing out SUSPENDS this machine; signing back in RESTORES it (T1425)
    #
    # T1421 made sign-out take the machine off the account, which is the half a
    # security review asks for. This is the half the user meets: their own
    # computer disappeared from the machine list on every other device they own
    # and did not come back when they signed in again. Sign-out was a one-way
    # door, and the way home - re-running browser enrollment by hand - is not a
    # thing most people know exists.
    "== 10: sign-out suspends the machine and signing back in restores it (T1425)"
    $DeviceTok10 = 'dev-tok-e2e-10'
    Set-Content -Path $RelayEnvPath -Encoding ascii -Value @(
        "RELAY_BASE=$FakeABase", "DEVICE_TOKEN=$DeviceTok10")
    Remove-Item $AccountStore -ErrorAction SilentlyContinue
    Remove-Item $SuspendRec -ErrorAction SilentlyContinue

    $errlog10 = "$tmp\gui-restore.stderr.log"
    $g10 = Launch-Gui $FakeABase $errlog10
    if (-not $g10) {
        Write-Host 'SETUP FAIL: GUI did not come up for the restore section'
        $script:failures++
    } else {
        $ch10 = Open-Chooser $g10
        Assert "chooser opened (suspend/restore)" ($ch10 -ne [IntPtr]::Zero)
        if ($ch10 -ne [IntPtr]::Zero) {
            $b10 = Get-ChooserAccountButton -Chooser $ch10
            if ($null -ne $b10) { Send-TestControlClick -Control $b10.Hwnd | Out-Null }
            Assert "browser redirect delivered (10 setup)" (Complete-BrowserRedirect $errlog10)
            Assert "signed in for the sign-out under test (10)" (
                Wait-Stderr $errlog10 'relay account: sign_in ok')
            Start-Sleep -Milliseconds 600

            $out10 = Get-ChooserAccountButton -Chooser $ch10
            Assert "row offers Sign Out (10)" ($null -ne $out10 -and $out10.Text -eq 'Sign Out')
            if ($null -ne $out10) {
                Send-TestControlClick -Control $out10.Hwnd | Out-Null

                # The relay is up, so this sign-out REVOKES rather than asking:
                # no confirmation dialog, the credential goes, and the machine
                # is off the account.
                $revoked = $false
                foreach ($i in 1..60) {
                    Start-Sleep -Milliseconds 250
                    if ((Get-Hits $HitsA) -match [regex]::Escape(
                            "POST /v1/agent/deenroll HTTP/1.1|auth=$DeviceTok10")) {
                        $revoked = $true; break
                    }
                }
                Assert "the sign-out revoked this machine (T1421 still holds)" $revoked
                Assert "and took the local credential with it" (-not (Test-Path $RelayEnvPath))

                $suspended = $false
                foreach ($i in 1..20) {
                    Start-Sleep -Milliseconds 250
                    if (Test-Path $SuspendRec) { $suspended = $true; break }
                }
                Assert "the sign-out SUSPENDED the enrollment rather than discarding it" $suspended
                if ($suspended) {
                    $rec10 = Get-Content $SuspendRec -Raw
                    # The name is what makes the machine come back as itself
                    # rather than as a stranger in the chooser.
                    Assert "the record keeps the machine's name" ($rec10 -match 'E2E-Box')
                    Assert "the record names the relay it was enrolled at" (
                        $rec10 -match [regex]::Escape("127.0.0.1:$FakeAPort"))
                    Assert "the record names the account that may restore it" (
                        $rec10 -match 'e2e@example.com')
                    # It describes a dead credential; it must not carry one.
                    Assert "the record carries NO credential" (
                        -not ($rec10 -match [regex]::Escape($DeviceTok10)))
                }

                # Sign back in on the SAME account: the machine comes back.
                $b10b = Get-ChooserAccountButton -Chooser $ch10
                Assert "row is back to Sign in (10)" (
                    $null -ne $b10b -and $b10b.Text -eq $SignInLabel)
                if ($null -ne $b10b) {
                    Send-TestControlClick -Control $b10b.Hwnd | Out-Null
                    Assert "browser redirect delivered (10 restore)" (
                        Complete-BrowserRedirect $errlog10)
                    Assert "signed back in on this machine (10)" (
                        Wait-StderrCount $errlog10 'relay account: sign_in ok' 2)

                    $reenrolled = $false
                    foreach ($i in 1..60) {
                        Start-Sleep -Milliseconds 250
                        if ((Get-Hits $HitsA) -match [regex]::Escape(
                                "POST /v1/client/devices HTTP/1.1|auth=$SessTok")) {
                            $reenrolled = $true; break
                        }
                    }
                    Assert "signing back in RE-ENROLLED this machine (T1425)" $reenrolled

                    $back = $false
                    foreach ($i in 1..40) {
                        Start-Sleep -Milliseconds 250
                        if (Test-Path $RelayEnvPath) { $back = $true; break }
                    }
                    Assert "relay.env is back, so the agent can dial again" $back
                    if ($back) {
                        $envBack = Get-Content $RelayEnvPath -Raw
                        # The FRESH credential, not the revoked one: the agent's
                        # watcher adopts this file within a tick, and the old
                        # token is dead server-side.
                        Assert "and it carries the FRESH device credential" (
                            $envBack -match 'dev-tok-restored')
                        Assert "not the revoked one" (
                            -not ($envBack -match [regex]::Escape($DeviceTok10)))
                    }
                    $cleared10 = $false
                    foreach ($i in 1..20) {
                        Start-Sleep -Milliseconds 250
                        if (-not (Test-Path $SuspendRec)) { $cleared10 = $true; break }
                    }
                    Assert "a redeemed suspension clears its record" $cleared10
                }
            }
        }
        if ($g10.App.Process -and -not $g10.App.Process.HasExited) {
            Stop-Process -Id $g10.Pid -Force -ErrorAction SilentlyContinue
        }
        Start-Sleep -Milliseconds 800
    }

    "  -- 10b: a restore that fails transiently is retried at the NEXT launch"
    # The failure direction is safe - the machine simply stays unenrolled - but
    # it must not be permanent. A machine that never comes back is not something
    # a user would think to fix by signing out and in again, so the record
    # survives the failure and every launch while signed in tries again.
    $RestorePort = Get-FreePort
    $RestoreBase = "http://127.0.0.1:$RestorePort"
    $HitsS = "$tmp\hits-restore.log"
    Assert "the restore relay's port $RestorePort is free (it must be DEAD first)" (
        Test-PortFree $RestorePort)
    Remove-Item $RelayEnvPath -ErrorAction SilentlyContinue
    Set-Content -Path $SuspendRec -Encoding ascii -Value (
        '{"relay_base":"' + $RestoreBase + '","machine_name":"E2E-Box",' +
        '"owner_email":"e2e@example.com","suspended_at":1}')
    Write-AccountStore $SessTok 3600 $RestoreBase

    $g10b = Launch-Gui $RestoreBase "$tmp\gui-restore-offline.stderr.log"
    if (-not $g10b) {
        Write-Host 'SETUP FAIL: GUI did not come up for the offline restore'; $script:failures++
    } else {
        Start-Sleep -Seconds 3
        Assert "an unreachable relay leaves the suspension ARMED" (Test-Path $SuspendRec)
        Assert "and enrolls nothing" (-not (Test-Path $RelayEnvPath))
        if ($g10b.App.Process -and -not $g10b.App.Process.HasExited) {
            Stop-Process -Id $g10b.Pid -Force -ErrorAction SilentlyContinue
        }
        Start-Sleep -Milliseconds 800
    }

    # The network comes back, and the next launch finishes the job with no
    # sign-out/sign-in cycle from the user.
    $null = Start-FakeRelay $RestorePort $SessTok 3600 $RenewedTok $HitsS $ProbeNonce
    $upS = Wait-FakeRelay $RestorePort $ProbeNonce
    if (-not $upS.Ok) { "  (restore relay never answered: $($upS.Why))" }
    Assert "the restore relay is up now (the network came back)" $upS.Ok

    $g10c = Launch-Gui $RestoreBase "$tmp\gui-restore-online.stderr.log"
    if (-not $g10c) {
        Write-Host 'SETUP FAIL: GUI did not come up for the launch retry'; $script:failures++
    } else {
        $late = $false
        foreach ($i in 1..60) {
            Start-Sleep -Milliseconds 500
            if ((Get-Hits $HitsS) -match [regex]::Escape(
                    "POST /v1/client/devices HTTP/1.1|auth=$SessTok")) {
                $late = $true; break
            }
        }
        Assert "the next launch restored the machine without a sign-out/in cycle" $late
        $backLate = $false
        foreach ($i in 1..40) {
            Start-Sleep -Milliseconds 250
            if ((Test-Path $RelayEnvPath) -and
                ((Get-Content $RelayEnvPath -Raw) -match 'dev-tok-restored')) {
                $backLate = $true; break
            }
        }
        Assert "and wrote the fresh credential for the agent to adopt" $backLate
        $cleared10b = $false
        foreach ($i in 1..20) {
            Start-Sleep -Milliseconds 250
            if (-not (Test-Path $SuspendRec)) { $cleared10b = $true; break }
        }
        Assert "the record is spent once it is redeemed" $cleared10b
        if ($g10c.App.Process -and -not $g10c.App.Process.HasExited) {
            Stop-Process -Id $g10c.Pid -Force -ErrorAction SilentlyContinue
        }
        Start-Sleep -Milliseconds 800
    }

    "  -- 10e: the SAME app restores the machine once the relay answers (T1428)"
    # 10b's relaunch is the backstop; this is the path a user actually walks.
    # They sign back in while the relay is unreachable, the restore fails, and
    # nobody thinks to quit and reopen Ghoztty to get their machine back. The
    # relay is DEAD when the app's first pass runs and is started only after
    # that pass has failed, so a single-pass restore cannot satisfy this - only
    # a retry inside the same process can.
    $LatePort = Get-FreePort
    $LateBase = "http://127.0.0.1:$LatePort"
    $HitsL = "$tmp\hits-restore-late.log"
    Assert "the late relay's port $LatePort is free (it must be DEAD at launch)" (
        Test-PortFree $LatePort)
    Remove-Item $RelayEnvPath -ErrorAction SilentlyContinue
    Set-Content -Path $SuspendRec -Encoding ascii -Value (
        '{"relay_base":"' + $LateBase + '","machine_name":"E2E-Box",' +
        '"owner_email":"e2e@example.com","suspended_at":1}')
    Write-AccountStore $SessTok 3600 $LateBase

    $errlog10e = "$tmp\gui-restore-late.stderr.log"
    $g10e = Launch-Gui $LateBase $errlog10e
    if (-not $g10e) {
        Write-Host 'SETUP FAIL: GUI did not come up for the in-process retry'; $script:failures++
    } else {
        # The first pass must have run and failed before the relay exists.
        Assert "the first restore pass failed against the dead relay" (
            Wait-Stderr $errlog10e 'could not restore this machine.s enrollment')
        Assert "and left the suspension armed" (Test-Path $SuspendRec)

        $null = Start-FakeRelay $LatePort $SessTok 3600 $RenewedTok $HitsL $ProbeNonce
        $upL = Wait-FakeRelay $LatePort $ProbeNonce
        if (-not $upL.Ok) { "  (late relay never answered: $($upL.Why))" }
        Assert "the late relay is up now (the network came back)" $upL.Ok

        # Backoff is 5s then 15s, so the second or third pass lands well
        # inside this window; the 10b relaunch path is not in play.
        $lateIn = $false
        foreach ($i in 1..90) {
            Start-Sleep -Milliseconds 500
            if ((Get-Hits $HitsL) -match [regex]::Escape(
                    "POST /v1/client/devices HTTP/1.1|auth=$SessTok")) {
                $lateIn = $true; break
            }
        }
        Assert "the running app restored the machine WITHOUT a relaunch (T1428)" $lateIn
        $backL = $false
        foreach ($i in 1..40) {
            Start-Sleep -Milliseconds 250
            if ((Test-Path $RelayEnvPath) -and
                ((Get-Content $RelayEnvPath -Raw) -match 'dev-tok-restored')) {
                $backL = $true; break
            }
        }
        Assert "and wrote the fresh credential (in-process retry)" $backL
        $clearedL = $false
        foreach ($i in 1..20) {
            Start-Sleep -Milliseconds 250
            if (-not (Test-Path $SuspendRec)) { $clearedL = $true; break }
        }
        Assert "and spent the record (in-process retry)" $clearedL
        Assert "the retry said it was retrying, not silently waiting" (
            (Get-Content $errlog10e -Raw) -match 'enrollment restore still owed outcome=enroll_failed')
        Assert "app survived the in-process retry" (
            -not ($g10e.App.Process -and $g10e.App.Process.HasExited))
        if ($g10e.App.Process -and -not $g10e.App.Process.HasExited) {
            Stop-Process -Id $g10e.Pid -Force -ErrorAction SilentlyContinue
        }
        Start-Sleep -Milliseconds 800
    }

    "  -- 10c: a DIFFERENT account never inherits the machine"
    # The record names its owner, and anybody else signing in drops it unread
    # rather than silently taking over the host.
    Remove-Item $RelayEnvPath -ErrorAction SilentlyContinue
    Set-Content -Path $SuspendRec -Encoding ascii -Value (
        '{"relay_base":"' + $RestoreBase + '","machine_name":"Somebody-Elses-Box",' +
        '"owner_email":"other@example.com","suspended_at":1}')
    Write-AccountStore $SessTok 3600 $RestoreBase
    $hitsBefore = (Get-Hits $HitsS)
    $g10d = Launch-Gui $RestoreBase "$tmp\gui-restore-other.stderr.log"
    if (-not $g10d) {
        Write-Host 'SETUP FAIL: GUI did not come up for the other-account case'; $script:failures++
    } else {
        $dropped = $false
        foreach ($i in 1..40) {
            Start-Sleep -Milliseconds 250
            if (-not (Test-Path $SuspendRec)) { $dropped = $true; break }
        }
        Assert "another account's suspension is dropped unread" $dropped
        Assert "and nothing is enrolled for it" (-not (Test-Path $RelayEnvPath))
        $enrollsBefore = ([regex]::Matches($hitsBefore, 'POST /v1/client/devices')).Count
        $enrollsAfter = ([regex]::Matches((Get-Hits $HitsS), 'POST /v1/client/devices')).Count
        Assert "no enroll was attempted for somebody else's machine" (
            $enrollsAfter -eq $enrollsBefore)
        if ($g10d.App.Process -and -not $g10d.App.Process.HasExited) {
            Stop-Process -Id $g10d.Pid -Force -ErrorAction SilentlyContinue
        }
        Start-Sleep -Milliseconds 800
    }

    Remove-Item $RelayEnvPath -ErrorAction SilentlyContinue
    Remove-Item $SuspendRec -ErrorAction SilentlyContinue
    Remove-Item $AccountStore -ErrorAction SilentlyContinue

    "== 11: two windows, two choosers - a sign-in from the SECOND reaches both (T1552)"
    # Before T1552 an account result went to the FIRST open chooser in window
    # order. Window 1 is first, so signing in from window 2's chooser updated
    # window 1 and left the chooser the user clicked on "Sign in with Google".
    $errlog11 = "$tmp\gui-two.stderr.log"
    Remove-Item $AccountStore -ErrorAction SilentlyContinue
    $g11 = Launch-Gui $FakeABase $errlog11
    if (-not $g11) {
        Write-Host 'SETUP FAIL: GUI did not come up for the two-chooser section'; $script:failures++
    } else {
        $null = Run-Cli '+new-window' 'two-newwin.out' 20
        $top2 = [IntPtr]::Zero
        foreach ($i in 1..40) {
            $top2 = Get-TestWindow -ProcessId $g11.Pid -Class 'GhozttyWindow' -Exclude $g11.Top
            if ($top2 -ne [IntPtr]::Zero) { break }
            Start-Sleep -Milliseconds 250
        }
        Assert "11 +new-window opened a second window" ($top2 -ne [IntPtr]::Zero)
        $chA = Open-Chooser $g11
        Assert "11 window 1's chooser opened" ($chA -ne [IntPtr]::Zero)
        $chB = [IntPtr]::Zero
        if ($top2 -ne [IntPtr]::Zero -and $chA -ne [IntPtr]::Zero) {
            $surf2 = Get-TestChildWindow -Window $top2 -Class 'GhozttyTerminal'
            if ($surf2 -ne [IntPtr]::Zero -and
                (Send-TestKeys -Window $top2 -Target $surf2 -Modifiers ctrl, shift -Key N)) {
                foreach ($i in 1..20) {
                    $chB = Get-TestWindow -ProcessId $g11.Pid -Class 'GhozttyMachineChooser' -Exclude $chA
                    if ($chB -ne [IntPtr]::Zero) { break }
                    Start-Sleep -Milliseconds 250
                }
                if ($chB -ne [IntPtr]::Zero) { Start-Sleep -Milliseconds 400 }
            }
        }
        Assert "11 window 2's chooser opened beside window 1's" (
            $chB -ne [IntPtr]::Zero -and (Test-TestWindowExists -Window $chA))
        $btnB = if ($chB -ne [IntPtr]::Zero) { Get-ChooserAccountButton -Chooser $chB } else { $null }
        Assert "11 both start signed out" (
            $null -ne $btnB -and $btnB.Text -eq $SignInLabel -and
            (Get-ChooserAccountButton -Chooser $chA).Text -eq $SignInLabel)
        if ($null -ne $btnB) {
            Send-TestControlClick -Control $btnB.Hwnd | Out-Null
            Start-Sleep -Milliseconds 800
            # The flow is app-wide, so window 1's button goes pending as well
            # rather than offering a click that would be ignored.
            $busyA = Get-ChooserAccountButton -Chooser $chA
            Assert "11 the OTHER chooser's button is pending too while signing in" (
                $null -ne $busyA -and -not $busyA.Enabled)
            Assert "11 browser redirect delivered" (Complete-BrowserRedirect $errlog11)
            Assert "11 GUI reports sign_in ok" (Wait-Stderr $errlog11 'relay account: sign_in ok')
            Start-Sleep -Milliseconds 800
            $afterB = Get-ChooserAccountButton -Chooser $chB
            $afterA = Get-ChooserAccountButton -Chooser $chA
            # The discriminating pair: pre-T1552 only window 1's flipped.
            Assert "11 the chooser that was CLICKED flipped to 'Sign Out'" (
                $null -ne $afterB -and $afterB.Text -eq 'Sign Out' -and $afterB.Enabled)
            Assert "11 the clicked chooser shows the signed-in email" (
                (Get-ChooserAccountStatusText -Chooser $chB) -eq 'e2e@example.com')
            Assert "11 the OTHER chooser flipped to 'Sign Out' as well" (
                $null -ne $afterA -and $afterA.Text -eq 'Sign Out' -and $afterA.Enabled)
            Assert "11 the OTHER chooser shows the signed-in email" (
                (Get-ChooserAccountStatusText -Chooser $chA) -eq 'e2e@example.com')

            "  -- 11b: sign out from the second chooser reaches both too"
            if ($null -ne $afterB) {
                Send-TestControlClick -Control $afterB.Hwnd | Out-Null
                Assert "11b GUI reports sign_out ok" (Wait-Stderr $errlog11 'relay account: sign_out ok')
                Start-Sleep -Milliseconds 600
                $outB = Get-ChooserAccountButton -Chooser $chB
                $outA = Get-ChooserAccountButton -Chooser $chA
                Assert "11b the clicked chooser is back to the Google sign-in" (
                    $null -ne $outB -and $outB.Text -eq $SignInLabel)
                Assert "11b the OTHER chooser is back to the Google sign-in" (
                    $null -ne $outA -and $outA.Text -eq $SignInLabel)
                Assert "11b the clicked chooser says signed out" (
                    (Get-ChooserHintText -Chooser $chB) -match 'Signed out|Already signed out')
            }
        }
        Assert "11 app survived two choosers" (-not ($g11.App.Process -and $g11.App.Process.HasExited))
        if ($g11.App.Process -and -not $g11.App.Process.HasExited) {
            Stop-Process -Id $g11.Pid -Force -ErrorAction SilentlyContinue
        }
        Start-Sleep -Milliseconds 800
    }
    Remove-Item $AccountStore -ErrorAction SilentlyContinue

} catch {
    # $ErrorActionPreference is Continue, so a NON-terminating error prints and
    # the run carries on - but a terminating one (a marshalling failure, a
    # web-request throw) used to end the run with the remaining sections simply
    # never producing assertions, and no line saying why. That is the shape T171
    # was filed over: assertions stop, no SKIP, nothing to read.
    Write-Host "  FAIL script terminated: $($_.Exception.Message)" -ForegroundColor Red
    Write-Host "       at $($_.InvocationInfo.ScriptLineNumber): $($_.InvocationInfo.Line.Trim())"
    $script:failures++
} finally {
    Remove-TestDesktop
    Remove-Item env:GHOSTTY_ACCOUNT_STORE -ErrorAction SilentlyContinue
    if ($null -ne $savedTok) { $env:GHOSTTY_RELAY_TOKEN = $savedTok }
    Stop-TestProcs
    # Bounded, and reported when it gives up (T1517). The old two-liner here -
    # `Stop-Job` then `Remove-Job -Force` over the four job variables - is what
    # hung the run: `Stop-Job` waits for a child that is parked in a blocking
    # accept to acknowledge, which it never does.
    foreach ($r in @($script:relayJobs)) {
        $null = Stop-JobBounded -Job $r.Job -PidFile $r.PidFile -TimeoutSec 10 -Label $r.Label
    }
    # A failing run keeps its evidence (both GUIs' stderr, every CLI's stdout,
    # both relays' hit logs). Deleting it was how T171's failure text was lost -
    # a tidy summary line is worth less than the run's own logs.
    if ($script:failures -eq 0) {
        Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue
    } else {
        Write-Host "  logs kept: $tmp"
    }
}

$fgSeen = @(Stop-TestForegroundWatch)
Write-Host "foreground pids seen on the interactive desktop: $($fgSeen -join ' ')"
if (-not $Interactive -and $env:GHOZTTY_TEST_INTERACTIVE -ne '1') {
    # Get-TestLaunchedPids, not the live pid list: Remove-TestDesktop has run by
    # now and emptied the live one, which would score this against nothing.
    $launched = @(Get-TestLaunchedPids)
    Assert "the foreground watcher actually sampled (negative control)" ($fgSeen.Count -gt 0)
    Assert "the run actually launched apps on the test desktop" ($launched.Count -gt 0)
    $leaked = @($launched | Where-Object { $fgSeen -contains $_ })
    Assert "no test-desktop app ever became foreground on the interactive desktop" ($leaked.Count -eq 0)
}

# A -NegativeControl run that never reached the inverted assertion proves
# nothing, so say so instead of exiting green.
if ($NegativeControl -and -not $script:negReached) {
    Assert "NEGATIVE CONTROL never reached its inverted assertion" $false
}

if ($script:skipped -gt 0) { "($($script:skipped) section(s) SKIPPED)" }

Complete-TestBody  # T1039/T1511: before the stamp, which is a child process reading this run's state

# --- stamp (T783/T316) ------------------------------------------------------
# A clean green run records the covered files so scripts\guard-due.ps1 can
# answer "has anyone run this harness against the code as it now stands?". This
# harness is the ONLY check on what the account row says in each of its four
# compositions, and until T316 nothing tied an edit of `RelayAccountRow.zig` to
# running it. A run with SKIPPED sections does not stamp: it left part of the
# subject unmeasured, so it cannot vouch for the code as it stands. A
# -NegativeControl run inverts an assertion and is likewise not evidence.
if ($script:failures -eq 0 -and $script:skipped -eq 0 -and -not $NegativeControl) {
    & powershell -NoProfile -ExecutionPolicy Bypass `
        -File (Join-Path $PSScriptRoot '..\..\scripts\guard-due.ps1') `
        update -Guard relay-account 2>&1 | ForEach-Object { Write-Host "  $_" }
}

Write-TestVerdict -Pass $script:passes -Fail $script:failures -Skipped $script:skipped -Label 'RELAY-ACCOUNT'
