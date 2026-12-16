# Shared helpers for identifying the go.md loop's Claude session and deciding
# how to resume it (tracker T138).
#
# Dot-source it:
#   . (Join-Path $PSScriptRoot 'loop-session.ps1')
#
# Why this exists: `upgrade-ghoztty-windows.ps1` used to assume that killing
# ghoztty.exe kills the Claude session running inside it. Session persistence
# (T89) ended that - the agent owns the PTY and is deliberately never killed,
# so the session SURVIVES the upgrade and the relaunched app re-attaches it.
# Relaunching `claude --continue` on top of that produces a SECOND session on
# the same transcript, and both pick the same task (user-hit 2026-07-28).
#
# So the resume decision needs one fact: is the Claude that launched the
# upgrade still alive afterwards? These helpers answer that without guessing
# from pane trees (a local-agent pane reports pid 0 / empty working_directory
# in `+list --json`, see T98) and without confusing the loop's session with any
# OTHER Claude the user has open.
#
# NOTE: `go-loop-lock.ps1` dot-sources these too, as of T168 - it used to carry
# its own copy of the pid/stamp resolution. There is now exactly ONE
# implementation of "which claude owns this loop session, and is it still the
# same process?", so a fix to it cannot leave the lock and the upgrade making
# opposite calls about the same session. Anything added here loads into the
# LOCK's process as well: keep this file free of top-level side effects.

# Byte-exact native invocation (T279). Every consumer of this file hands
# generated text - a resume command with a quoted prompt, a window label - to
# `ghoztty.exe`, and PowerShell 5.1's own command-line builder corrupts that
# text silently. Loaded here so there is one copy for the upgrade, the
# watchdog and the lock alike; it defines functions only.
. (Join-Path $PSScriptRoot 'lib\NativeArgv.ps1')

# --- process identity -------------------------------------------------------

# Name + start time of a pid, or $null if it is gone. The start time is what
# makes a later liveness check honest: pids are recycled, so "pid 1234 exists"
# is not "the process I recorded is still running".
function Get-LoopProcStamp {
    param([int]$ProcId)
    if ($ProcId -le 0) { return $null }
    $p = Get-Process -Id $ProcId -ErrorAction SilentlyContinue
    if (-not $p) { return $null }
    $start = $null
    try { $start = $p.StartTime } catch { $start = $null }
    return [pscustomobject]@{ Pid = $ProcId; Name = $p.ProcessName; Start = $start }
}

# The claude process that owns the calling session:
#   1. an explicit pid (tests, and callers that already know it)
#   2. $env:CLAUDE_PID - set by Claude Code in every tool shell, and inherited
#      by a Start-Process'd detached script, which is exactly our case
#   3. our own ancestry - the fallback for a shell that lost the env var
# Returns 0 when there is no Claude above us (a hand-run upgrade), which is a
# real answer: nothing survived the kill, so relaunching is correct.
function Resolve-LoopClaudePid {
    param([int]$Explicit = 0)
    if ($Explicit -gt 0) { return $Explicit }
    if ($env:CLAUDE_PID) {
        $envPid = 0
        [void][int]::TryParse($env:CLAUDE_PID, [ref]$envPid)
        $stamp = Get-LoopProcStamp $envPid
        if ($stamp -and $stamp.Name -like 'claude*') { return $envPid }
    }
    $walk = $PID
    $child = $null
    for ($i = 0; $i -lt 8 -and $walk -gt 0; $i++) {
        $proc = Get-CimInstance Win32_Process -Filter "ProcessId=$walk" -ErrorAction SilentlyContinue
        if (-not $proc) { break }
        # An ancestor is OLDER than its child. A younger process at the parent
        # pid is a stranger that reused a dead ancestor's pid (T1840/T1867);
        # climbing through it could name somebody else's claude as ours.
        if ($null -ne $child -and $null -ne $proc.CreationDate -and $null -ne $child.CreationDate -and
            $proc.CreationDate -gt $child.CreationDate) { break }
        if ($proc.Name -like 'claude*') { return [int]$proc.ProcessId }
        $child = $proc
        $walk = [int]$proc.ParentProcessId
    }
    return 0
}

# Is the process we stamped earlier still the same live process?
function Test-LoopProcAlive {
    param($Stamp)
    if (-not $Stamp) { return $false }
    $now = Get-LoopProcStamp ([int]$Stamp.Pid)
    if (-not $now) { return $false }
    if ($Stamp.Name -and $now.Name -ne $Stamp.Name) { return $false }
    if ($Stamp.Start -and $now.Start) {
        if ([math]::Abs(($now.Start - $Stamp.Start).TotalSeconds) -gt 2) { return $false }
    }
    return $true
}

# --- `+sessions --json` -----------------------------------------------------

# Parse whatever `ghoztty +sessions --json` printed into session objects.
#
# The upgrade script used to read this line-by-line, expecting one JSON object
# per line (which is what docs/claude/cli.md describes). The command actually prints a
# pretty-printed ARRAY, so every line failed to parse and the pre-kill probe
# reported "0 sessions" on a box with four live ones - which is why the
# sessions-survive assert had been silently skipping since T89h.
#
# Accepts: pretty array, single object, NDJSON, empty, and leading non-JSON
# noise (a warning line ahead of the payload). Returns @() on anything else
# rather than throwing - this is a diagnostic probe, not a gate.
function ConvertFrom-GhozttySessionsJson {
    param([string]$Text)
    if (-not $Text) { return @() }
    $trimmed = $Text.Trim()
    if (-not $trimmed) { return @() }

    # Whole-payload parse first: handles the real (array) shape and a single
    # object. Skip any leading noise before the first '[' or '{'.
    $start = ($trimmed.IndexOfAny([char[]]@('[', '{')))
    if ($start -ge 0) {
        try {
            $parsed = $trimmed.Substring($start) | ConvertFrom-Json
            if ($null -ne $parsed) { return @($parsed) }
        } catch {}
    }

    # NDJSON fallback: one complete object per line.
    $out = @()
    foreach ($line in ($trimmed -split "`r?`n")) {
        $l = $line.Trim()
        if (-not $l.StartsWith('{')) { continue }
        try { $out += ($l | ConvertFrom-Json) } catch {}
    }
    return @($out)
}

function Get-GhozttySessionIds {
    param([string]$Text)
    return @(ConvertFrom-GhozttySessionsJson $Text |
        Where-Object { $_ -and $_.PSObject.Properties.Name -contains 'id' -and $_.id } |
        ForEach-Object { [string]$_.id })
}

# --- the resume decision ----------------------------------------------------

# Pure: given what we know after the swap, how should the loop be resumed?
#
#   'none'     -> caller asked for no resume
#   'reuse'    -> the launching Claude outlived the kill; type the prompt into
#                 its pane instead of starting a second one
#   'relaunch' -> nothing survived (or the caller forced it); open a window
#                 running the resume command, the pre-T138 behavior
function Resolve-LoopResumeAction {
    param(
        [bool]$NoResume = $false,
        [bool]$ClaudeAlive = $false,
        [bool]$ForceRelaunch = $false,
        # T531: how many running release apps the swap killed. -NoResume
        # suppresses the resume TYPING only - if the swap took the user's
        # terminal down, it must come back regardless. On 2026-08-06 09:19 the
        # two meanings were one flag: a -NoResume delivery killed 2 release
        # processes, logged "UPGRADE OK (no-resume)", and the user's terminal
        # was simply gone.
        [int]$KilledApps = 0
    )
    if ($NoResume) {
        if ($KilledApps -gt 0) { return 'restart-only' }
        return 'none'
    }
    if ($ForceRelaunch) { return 'relaunch' }
    if ($ClaudeAlive) { return 'reuse' }
    return 'relaunch'
}

# Pure: is the loop STALLED, judged by the clock that only a completed turn can
# move (T1319)?
#
# T1290 gave the health LINE this clock and left the watchdog - the only thing
# that actually recovers an unattended loop - deciding by transcript age. On
# 2026-09-04 the two disagreed in the worst direction: the observer was right
# (`DOWN ... turn_age=2h 32m`) and the actor was wrong (`healthy: ...
# age=31.51m (by=transcript)`), because the transcript's 31 minutes measured the
# keystrokes that typed `/rc` into the composer and never sent it.
#
# Two arms, because one is not enough:
#   - $StaleMinutes: no turn has completed in this long, whatever the pane is
#     doing. This is the backstop and it is deliberately generous - the caller
#     still has to prove the pane is not producing output before it acts.
#   - $SuspectMinutes + a non-empty composer: a pane holding text nobody
#     submitted, with no turn completed since, is a stalled turn and not a
#     working one. That is what makes the 2026-09-04 shape catchable in tens of
#     minutes rather than hours - a half-typed command is perfect camouflage
#     precisely because typing it refreshes the signal the watchdog trusted.
#   - $SuspectMinutes + an IDLE pane (T1370): a Claude Code TUI with nothing in
#     flight, with no turn completed since, is a stalled turn too - and it is
#     the commoner shape, because a truncated turn leaves the composer EMPTY.
#     On 2026-09-05 an API transport error ended turn 136 mid-sentence; the
#     composer arm looked, correctly found nothing, and the loop sat dead for
#     1h07m under the 180m backstop until a human noticed.
#
# What the composer is holding, whitespace-normalized; '' when it holds nothing.
#
# One definition, used by both the stall verdict and the submit gate, so the
# two can never disagree about whether a composer is empty - a disagreement
# would mean the watchdog nudging a composer the gate had already called sent.
function Get-LoopComposerText([AllowEmptyString()][string]$Text) {
    if (-not $Text) { return '' }
    return ($Text -replace '\s+', ' ').Trim()
}

function Test-LoopComposerPending([AllowEmptyString()][string]$Text) {
    return [bool](Get-LoopComposerText $Text)
}

# WHERE the composer's text came from, as far as plain text can say (T1712).
#
#   ''            nothing there
#   'command'     a slash command (`/reset-context ...`, `/clear`) - what a
#                 turn's own close-out or a supervisor nudge types
#   'continuation' the reset continuation, which always names go.md
#                 (`read go.md and go`) - typed by the reset helper
#   'suggestion'  anything else: text this loop never types
#
# The 'keep going' / 'commit and push it' / 'run the due guards and commit'
# that sat in the loop's composer on every idle stall since 2026-09-04 is Claude
# Code's PROMPT SUGGESTION: after a turn ends the TUI draws a greyed predicted
# next prompt in the empty composer (`~/.claude.json` has
# `tengu_prompt_suggestion: true`; the binary carries the suggestion state and a
# "Showing fewer prompt suggestions" back-off after 20 unused in a row, and this
# box's `promptSuggestionUnusedStreak` reads 21 - every one ignored, because
# nobody is at the loop's keyboard to take one). `+read` returns text without
# SGR, so the grey is gone before this file sees it; origin is the only thing
# left to classify on. A person typing prose into the loop's pane reads as
# 'suggestion' too - the label is the likely source, not a proof, and the stall
# arms treat every kind alike, so a misread changes a log word, never a verdict.
function Get-LoopComposerKind([AllowEmptyString()][string]$Text) {
    $t = Get-LoopComposerText $Text
    if (-not $t) { return '' }
    if ($t.StartsWith('/')) { return 'command' }
    if ($t -match '(?i)\bgo\.md\b') { return 'continuation' }
    return 'suggestion'
}

# The phrase a stall line uses for that text: what it is, then the text itself.
function Format-LoopComposerQuote([AllowEmptyString()][string]$Text) {
    $t = Get-LoopComposerText $Text
    if ($t.Length -gt 60) { $t = $t.Substring(0, 60) + '...' }
    if ((Get-LoopComposerKind $Text) -eq 'suggestion') {
        return "text this loop never types - most likely Claude Code's greyed prompt suggestion, not input: '$t'"
    }
    return "unsent text: '$t'"
}

# Returns @{ Stalled; Clock; Why } - Clock names WHICH arm decided, so a wrong
# call is readable in the log afterwards instead of being one word, `healthy`.
function Resolve-LoopStallVerdict {
    param(
        [double]$TurnAgeMinutes = 0,
        [int]$StaleMinutes = 180,
        [int]$SuspectMinutes = 45,
        [AllowEmptyString()][string]$ComposerText = '',
        # The bar for the composer arm when the pane also reports IDLE. Far
        # lower than $SuspectMinutes because idle removes the one innocent
        # explanation (a message queued against a running turn). Generous
        # enough that a turn boundary in flight is never mistaken for a wedge.
        [int]$ComposerIdleMinutes = 15,
        # 'working' | 'idle' | 'unknown' from Get-PaneWorkingState. The default
        # is the blind one: a caller that cannot say must not be read as having
        # said 'idle'.
        [ValidateSet('working', 'idle', 'unknown')][string]$PaneState = 'unknown',
        # Background tasks the session launched and has not yet been notified
        # about (Get-LoopPendingBackgroundTasks). Any at all means the session
        # is idle ON PURPOSE: its turn ended waiting for a <task-notification>.
        [int]$BackgroundPending = 0
    )
    $age = if ([double]::IsInfinity($TurnAgeMinutes) -or [double]::IsNaN($TurnAgeMinutes)) {
        'an unknown time'
    } else { '{0:N1}m' -f $TurnAgeMinutes }

    if ($TurnAgeMinutes -gt $StaleMinutes) {
        return @{ Stalled = $true; Clock = 'turn'
                  Why = "no turn has completed for $age (limit ${StaleMinutes}m)" }
    }
    # A SESSION WAITING ON ITS OWN BACKGROUND TASK IS NOT STALLED (T1711).
    #
    # Every arm below reads an idle pane as evidence, and a turn that launched a
    # 15-minute harness with run_in_background and went quiet for the
    # notification IS an idle pane - with Claude Code's prompt suggestion (a
    # plain-text 'keep going' this probe cannot tell from typing; T1712
    # confirmed the source, see Get-LoopComposerKind) sitting in the composer. 2026-09-23: two turns in a row were nudged at ~19m that way; the
    # nudge wiped the wait and the harness result landed in a dead session.
    # Only the backstop above may overrule an outstanding task, so one that
    # never reports back still cannot hold the loop longer than $StaleMinutes.
    if ($BackgroundPending -gt 0) {
        return @{ Stalled = $false; Clock = 'none'
                  Why = "waiting on $BackgroundPending background task(s) of its own" }
    }
    $pending = Get-LoopComposerText $ComposerText
    $quote = Format-LoopComposerQuote $ComposerText
    # AN IDLE SESSION WITH UNSENT TEXT IS NEVER LEGITIMATE (user, 2026-09-06).
    #
    # The 45m bar exists because the composer arm alone cannot tell a wedge from
    # a message QUEUED against a running turn - and queuing is fine, so the arm
    # waits long enough that queuing has stopped being a believable story. But
    # when the pane also reports IDLE, there is no turn to have queued against:
    # text is sitting in the composer with nothing running to consume it, and
    # more waiting cannot make that any more true.
    #
    # Measured 2026-09-06: four wedges, all `composer=pending session=idle`,
    # caught at 58.8, 59.3, 60.0 and 61.6 minutes - every one of them sat there
    # from about the five-minute mark, so the 45m bar was pure latency. ~3.7
    # hours of loop time in one day. The text matched no script, no nudge and
    # no transcript because it was Claude Code's prompt suggestion (T1712,
    # Get-LoopComposerKind): the session simply went idle with no turn running,
    # and the suggestion is what an idle composer looks like. So this arm is
    # right for that reason - idle with nothing in flight is the stall - and
    # the line says 'suggestion' rather than blaming a phantom typist.
    #
    # 'unknown' deliberately does NOT qualify: a probe that could not classify
    # the pane must not be read as having said idle (T1370).
    if ($pending -and $PaneState -eq 'idle' -and $TurnAgeMinutes -gt $ComposerIdleMinutes) {
        return @{ Stalled = $true; Clock = 'composer-idle'
                  Why = ("the session is IDLE after $age with no completed turn - nothing is " +
                         "running - and the composer holds $quote") }
    }
    # ...AND A WORKING SESSION WITH QUEUED TEXT IS NOT A WEDGE (user, 2026-09-07).
    #
    # The other half of the same rule, and this one has teeth: the nudge WIPES
    # the composer before typing, so a false positive here does not merely waste
    # a nudge, it DESTROYS whatever was queued.
    #
    # Measured 2026-09-07:
    #   16:24:08 healthy: composer=pending session=working  <- 'keep going', queued
    #   16:29:09 STALLED(by=composer) ... composer=pending session=working
    #   16:29:29   wiped composer  <- 'keep going' gone, never run
    # The arm fired on a session that was actively working, on text that was
    # queued exactly as queuing is meant to work, purely because 45 minutes had
    # passed. The bar was always a proxy for "queuing has stopped being a
    # believable story"; `session=working` says outright that it still is.
    #
    # 'unknown' still qualifies - a probe that cannot classify the pane must not
    # be read as having said working, the mirror of the idle rule above. A turn
    # genuinely wedged while the pane insists it is working is left to the 180m
    # backstop, which is what a backstop is for.
    if ($TurnAgeMinutes -gt $SuspectMinutes -and $pending -and $PaneState -ne 'working') {
        return @{ Stalled = $true; Clock = 'composer'
                  Why = ("no turn has completed after $age and the composer holds $quote") }
    }
    if ($TurnAgeMinutes -gt $SuspectMinutes -and $PaneState -eq 'idle') {
        return @{ Stalled = $true; Clock = 'idle'
                  Why = ("the session is idle - nothing in flight - after $age " +
                         'with no completed turn') }
    }
    return @{ Stalled = $false; Clock = 'none'; Why = '' }
}

# --- the external blocker (T1483) -------------------------------------------
#
# WHY. Between 2026-09-09 09:46 and 2026-09-12 01:11 the loop did no work for
# 63.5 hours. The watchdog detected the stall correctly 716 times and nudged the
# pane 180 times, and every single nudge was answered inside a second by:
#
#   "You've hit your monthly spend limit - raise it at claude.ai/settings/usage
#    - your weekly limit resets Sep 12, 1am (America/Los_Angeles)"
#
# The loop came back at 01:11 because the quota reset at 01:00, not because the
# 180th nudge differed from the 179th. Nothing was wedged; the session was
# BLOCKED by something outside this box, and no supervisor here can type its way
# past that. The defect is that neither supervisor could SAY so: the watchdog
# logged `STALLED(by=turn)` 716 times with no reason attached, and the health
# line's note sent the reader to the pane - which nobody was standing in front
# of for three days.
#
# The answer was machine-readable the whole time. Claude Code writes each such
# reply into the session transcript with `isApiErrorMessage: true`, and a quota
# rejection carries `quotaLimits.status = "rejected"` and a `resetsAt` epoch. So
# the classifier reads the transcript the lock already names, and both
# supervisors report the blocker instead of narrating the symptom.
#
# Pure half, so the whole thing is testable without a live session: hand it the
# transcript's parsed entries, oldest first.
#
# Returns @{ Blocked; Kind; Why; ResetsAt; Source; NeedsUser }. Kind is
# 'usage-limit' (a quota the user can raise or wait out), 'login' (the session's
# sign-in expired or was refused - see below), 'api-error' (transport, 5xx,
# overload - transient and worth retrying), or 'none'.
#
# NeedsUser separates the blockers that lift on their own from the one that
# never does (T2097). A quota resets at a known instant and a 529 passes; an
# expired login waits for a human to type /login, and on 2026-10-18..20 both
# lanes sat 2.5 days on 'Login expired - Please run /login' while the watchdog
# nudged the pane 171 times and told nobody. A NeedsUser blocker is the one a
# supervisor must stop typing at and start telling the user about.
function Resolve-LoopBlockerFromEntries {
    param(
        [object[]]$Entries = @(),
        [AllowEmptyString()][string]$PaneTail = ''
    )
    $none = @{ Blocked = $false; Kind = 'none'; Why = ''; ResetsAt = ''; Source = 'none'; NeedsUser = $false }

    # Only the session's MOST RECENT answer counts. An error from four turns ago
    # is history: the loop demonstrably recovered from it, and treating it as a
    # live blocker would park the supervisor over a session that is working.
    $last = $null
    for ($i = $Entries.Count - 1; $i -ge 0; $i--) {
        $e = $Entries[$i]
        if ($null -eq $e) { continue }
        if ([string]$e.type -eq 'assistant') { $last = $e; break }
    }
    if ($last -and $last.isApiErrorMessage) {
        $text = Get-LoopEntryText $last
        $v = Resolve-LoopBlockerText $text
        $v.Source = 'transcript'
        # The structured field beats the prose, the same way the epoch below
        # does: Claude Code stamps a refused sign-in `"error":
        # "authentication_failed"`, and that survives a reworded message.
        $err = ''
        try { $err = [string]$last.error } catch { $err = '' }
        if ($err -match '^authentication') { $v.Kind = 'login'; $v.NeedsUser = $true }
        # The epoch beats the prose: the message says "Sep 12, 1am" in the
        # user's words, `quotaLimits.resetsAt` says it in seconds and is what a
        # caller can compare against a clock.
        $resets = $null
        try { $resets = $last.quotaLimits.resetsAt } catch { $resets = $null }
        if ($resets) {
            try {
                $v.ResetsAt = ([datetimeoffset]::FromUnixTimeSeconds([int64]$resets)).LocalDateTime.ToString('yyyy-MM-dd HH:mm')
            } catch { }
        }
        return $v
    }

    # The fallback for a transcript that cannot be read at all - a lock written
    # before the field existed, a session whose file has been rotated. The pane
    # is where the same text is VISIBLE, so a supervisor that can see the screen
    # is never blind just because the file moved.
    if ($PaneTail) {
        $v = Resolve-LoopBlockerText $PaneTail -RequireMatch
        if ($v.Blocked) { $v.Source = 'pane'; return $v }
    }
    return $none
}

# The text -> verdict half, shared by both sources above. Separate so the
# patterns have exactly one home: the pane and the transcript carry the same
# sentence, and two copies of these regexes would eventually disagree.
function Resolve-LoopBlockerText {
    param([AllowEmptyString()][string]$Text = '', [switch]$RequireMatch)
    $t = ($Text -replace '\s+', ' ').Trim()
    # Login first: the sign-in sentence never mentions a limit, but a quota
    # sentence could one day mention signing in, and the answer to "who clears
    # this" must not depend on the order of two alternations.
    $login = 'login expired|run /login|not logged in|invalid api key|oauth token (has )?(expired|been revoked)|authentication_failed'
    $quota = 'spend limit|usage limit|rate limit|limit reached|hit your .*limit|quota'
    $kind = if ($t -match $login) { 'login' }
            elseif ($t -match $quota) { 'usage-limit' }
            elseif ($RequireMatch) { 'none' }
            else { 'api-error' }
    if ($kind -eq 'none') { return @{ Blocked = $false; Kind = 'none'; Why = ''; ResetsAt = ''; Source = 'none'; NeedsUser = $false } }
    $why = $t
    if ($why.Length -gt 200) { $why = $why.Substring(0, 200) + '...' }
    $resets = ''
    $m = [regex]::Match($t, 'resets?\s+(?:at\s+)?([^.;]{3,60})', 'IgnoreCase')
    if ($m.Success) { $resets = $m.Groups[1].Value.Trim() }
    return @{ Blocked = $true; Kind = $kind; Why = $why; ResetsAt = $resets; Source = 'text'
              NeedsUser = ($kind -eq 'login') }
}

# What the USER has to do about a NeedsUser blocker, in one sentence (T2097).
# One home for it, so the toast, the watchdog log, the health note and the
# dashboard card cannot each tell them something different.
function Get-LoopBlockerRemedy {
    param([string]$Kind, [string]$WindowMarker = '[go-loop]')
    switch ($Kind) {
        'login' { return "sign in again: type /login in the $WindowMarker window - the loop picks up on its own once it is signed in" }
        default { return '' }
    }
}

# Pure: should a NeedsUser blocker raise an alert now (T2097)? Once per
# distinct blocker - the key is the turn plus the blocker text, so the same
# expiry inside the same unmoved turn is told once - and again after
# -RepeatHours, because a toast dismissed at 3am is not a toast read.
function Test-LoopUserAlertDue {
    param($State, [string]$Key, [double]$RepeatHours = 12, [datetime]$Now = (Get-Date))
    if (-not $State) { return $true }
    $names = $State.PSObject.Properties.Name
    if (-not ($names -contains 'user_alert_key') -or [string]$State.user_alert_key -ne $Key) { return $true }
    if (-not ($names -contains 'user_alert_at') -or -not $State.user_alert_at) { return $true }
    try {
        $at = [datetime]::Parse([string]$State.user_alert_at, [Globalization.CultureInfo]::InvariantCulture,
            [Globalization.DateTimeStyles]::RoundtripKind)
    } catch { return $true }
    return (($Now - $at).TotalHours -ge $RepeatHours)
}

# WHEN to retry a quota, rather than whether (T1485). A usage limit names the
# instant it clears (`quotaLimits.resetsAt`, rendered by the resolver above as
# 'yyyy-MM-dd HH:mm' local), and on 2026-09-09..12 the watchdog typed into the
# pane every 20 minutes for 63 hours anyway - 180 nudges that could only fail -
# and then came back eleven minutes AFTER the reset, because the next 20-minute
# slot happened to fall there. This turns the known instant into the schedule.
#
# Pure, so the decision is testable without a clock or a session. Returns
# @{ Mode; Until; Why }:
#   'hold'    - the quota clears in the future: do not re-enter yet. Until is
#               the reset instant plus -MarginMinutes, the moment to try.
#   'retry'   - the reset instant has passed and nothing has been tried since:
#               re-enter NOW, without waiting out -RearmMinutes.
#   'cadence' - none of that applies; the ordinary -RearmMinutes rule decides.
#
# Everything uncertain lands on 'cadence', which is the behaviour before this
# function existed: not a quota (an api-error has no reset and retrying IS the
# remedy), a reset that is missing, unparseable (the prose fallback, "Sep 12,
# 1am", is for humans and is not parsed here) or already past with a try since.
# And a hold is never absolute: once -FloorHours have passed since the last
# re-entry, the cadence runs anyway, because a quota message can be wrong and
# a supervisor that trusts it forever is one that can be parked forever.
function Resolve-LoopQuotaHold {
    param(
        $Blocker,
        $LastActionAt = $null,
        [datetime]$Now = (Get-Date),
        [double]$MarginMinutes = 2,
        [double]$FloorHours = 6
    )
    $cadence = { param($why) @{ Mode = 'cadence'; Until = $null; Why = $why } }
    if (-not $Blocker -or -not $Blocker.Blocked) { return (& $cadence 'not blocked') }
    if ([string]$Blocker.Kind -ne 'usage-limit') { return (& $cadence "not a quota ($($Blocker.Kind))") }
    $raw = [string]$Blocker.ResetsAt
    if (-not $raw) { return (& $cadence 'the quota names no reset instant') }
    $reset = [datetime]::MinValue
    if (-not [datetime]::TryParseExact($raw, 'yyyy-MM-dd HH:mm', [Globalization.CultureInfo]::InvariantCulture,
            [Globalization.DateTimeStyles]::AssumeLocal, [ref]$reset)) {
        return (& $cadence "the reset '$raw' is not a machine-readable instant")
    }
    $until = $reset.AddMinutes($MarginMinutes)
    $last = $null
    if ($LastActionAt -is [datetime]) { $last = $LastActionAt }
    elseif ($LastActionAt) {
        try {
            $last = [datetime]::Parse([string]$LastActionAt, [Globalization.CultureInfo]::InvariantCulture,
                [Globalization.DateTimeStyles]::RoundtripKind)
            if ($last.Kind -eq [DateTimeKind]::Utc) { $last = $last.ToLocalTime() }
        } catch { $last = $null }
    }
    if ($Now -lt $until) {
        if ($last -and ($Now - $last).TotalHours -lt $FloorHours) {
            return @{ Mode = 'hold'; Until = $until; Why = "the quota clears $raw" }
        }
        return (& $cadence ("the quota says it clears $raw, but ${FloorHours}h have passed since the last " +
                            're-entry - retrying anyway in case the message is wrong'))
    }
    if (-not $last -or $last -lt $until) {
        return @{ Mode = 'retry'; Until = $until; Why = "the quota cleared at $raw and nothing has been tried since" }
    }
    return (& $cadence "the quota cleared at $raw and a re-entry has already been made since")
}

# The text of a transcript entry, whichever shape its content takes. Claude Code
# writes `message.content` as a string for some entries and an array of typed
# blocks for others; an error message is the array shape.
function Get-LoopEntryText {
    param($Entry)
    if ($null -eq $Entry) { return '' }
    $c = $null
    try { $c = $Entry.message.content } catch { return '' }
    if ($null -eq $c) { return '' }
    if ($c -is [string]) { return $c }
    $parts = @()
    foreach ($b in @($c)) {
        if ($null -eq $b) { continue }
        if ($b -is [string]) { $parts += $b; continue }
        if ($b.PSObject.Properties.Name -contains 'text' -and $b.text) { $parts += [string]$b.text }
    }
    return ($parts -join ' ')
}

# The IO half: the last $Count entries of a Claude Code transcript, oldest
# first. A file that cannot be read answers with nothing rather than throwing -
# a supervisor must never die because a log line was half-written under it.
function Read-LoopTranscriptTail {
    param([string]$Path, [int]$Count = 40)
    if (-not $Path -or -not (Test-Path -LiteralPath $Path)) { return @() }
    $lines = @()
    # -Encoding UTF8 is not optional: the transcript is UTF-8 and PS 5.1 reads
    # the ANSI codepage by default, which mojibakes the very punctuation the
    # quota message is written with.
    try { $lines = @(Get-Content -LiteralPath $Path -Tail $Count -Encoding UTF8 -ErrorAction Stop) } catch { return @() }
    $out = @()
    foreach ($l in $lines) {
        if (-not $l -or -not $l.Trim()) { continue }
        try { $out += ($l | ConvertFrom-Json) } catch { }
    }
    return $out
}

# --- background tasks the session is waiting on (T1711) ---------------------
#
# Pure: the ids of background tasks a transcript launched and never heard back
# about. Claude Code records the launch in the tool result's `toolUseResult` -
# `"backgroundTaskId":"<id>"` for a backgrounded Bash/PowerShell command,
# `"isAsync":true ... "agentId":"<id>"` for a background agent - and the end as
# a `<task-notification>` naming `<task-id><id></task-id>`, whatever its status
# (completed, failed, killed).
#
# Matched on the RAW line, never a parsed one, for two reasons: PS 5.1's
# ConvertFrom-Json over a multi-megabyte transcript every tick is seconds of
# CPU, and a raw match can tell a real key from a quoted one. A transcript that
# merely QUOTES a launch (a turn grepping an older transcript, like the one that
# found this) carries it inside a JSON string, where the quotes are escaped
# (\"backgroundTaskId\"), so the unescaped pattern cannot match it. A quoted
# NOTIFICATION does match, and that is the safe direction: it can only clear a
# wait, which hands the decision back to the arms that were there before.
function Get-LoopPendingBackgroundTasksFromLines {
    param([AllowEmptyCollection()][string[]]$Lines = @())
    $launched = New-Object System.Collections.Generic.List[string]
    $done = New-Object 'System.Collections.Generic.HashSet[string]'
    foreach ($l in $Lines) {
        if (-not $l) { continue }
        if ($l.IndexOf('<task-id>') -ge 0) {
            foreach ($m in [regex]::Matches($l, '<task-id>([A-Za-z0-9_-]+)</task-id>')) {
                [void]$done.Add($m.Groups[1].Value)
            }
        }
        if ($l.IndexOf('"backgroundTaskId":"') -ge 0) {
            foreach ($m in [regex]::Matches($l, '"backgroundTaskId":"([A-Za-z0-9_-]+)"')) {
                $launched.Add($m.Groups[1].Value)
            }
        }
        if ($l.IndexOf('"isAsync":true') -ge 0) {
            $m = [regex]::Match($l, '"agentId":"([A-Za-z0-9_-]+)"')
            if ($m.Success) { $launched.Add($m.Groups[1].Value) }
        }
    }
    $pending = @()
    foreach ($id in $launched) {
        if (-not $done.Contains($id) -and $pending -notcontains $id) { $pending += $id }
    }
    return $pending
}

# --- is an un-notified task still RUNNING? (T2717) ---------------------------
#
# WHY. "Launched and never notified" is not the same as "still running". Four
# times on 2026-11-04/05 a lane sat idle 1.5-2.5h with `bg=1..3`, and the tasks
# the transcript counted as pending had no process left on the box: the
# notification had been lost, so T1711's waiver held the loop until the 180m
# backstop. The pending list was even cumulative across turns (a task from
# T2704's turn still counted under T2386's).
#
# The evidence that answers it is the task's own output file. Claude Code writes
# each backgrounded command to `%TEMP%\claude\<project>\<session>\tasks\<id>.output`
# and HOLDS IT OPEN FOR WRITING until the command ends (measured 2026-11-07: a
# 0-byte `sleep 90` reads HELD for its whole life, and every finished task's
# file opens deny-write freely). The files persist after the task, so a dead
# task's file is still there to be found. The session dir is the Claude
# PROCESS's first session, not the transcript's, so the probe searches every
# session dir rather than deriving one.
#
# Returns 'live' (a writer still holds the file), 'dead' (the file exists and
# nobody is writing it - the task ended, whatever the transcript says) or
# 'unknown' (no file: a background agent, or a layout this probe does not
# know). Only 'dead' is acted on, so an unknown keeps the T1711 waiver exactly
# as it was - the probe can only ever give a stalled loop back, never take a
# genuine wait away.
function Get-LoopBackgroundTaskOutputFile {
    param([string]$Id, [string]$TasksRoot = '')
    if (-not $Id) { return '' }
    if (-not $TasksRoot) { $TasksRoot = Join-Path $env:TEMP 'claude' }
    if (-not [System.IO.Directory]::Exists($TasksRoot)) { return '' }
    try {
        foreach ($proj in [System.IO.Directory]::GetDirectories($TasksRoot)) {
            foreach ($sess in [System.IO.Directory]::GetDirectories($proj)) {
                $p = [System.IO.Path]::Combine($sess, 'tasks', "$Id.output")
                if ([System.IO.File]::Exists($p)) { return $p }
            }
        }
    } catch { }
    return ''
}

function Test-LoopBackgroundTaskLive {
    param([string]$Id, [string]$TasksRoot = '')
    $p = Get-LoopBackgroundTaskOutputFile -Id $Id -TasksRoot $TasksRoot
    if (-not $p) { return 'unknown' }
    try {
        # FileShare.Read = deny every other writer. It fails exactly when a
        # writer already holds the file - the running task.
        $s = [System.IO.File]::Open($p, 'Open', 'Read', 'Read')
        $s.Dispose()
        return 'dead'
    } catch [System.IO.FileNotFoundException] {
        return 'unknown'
    } catch [System.IO.DirectoryNotFoundException] {
        return 'unknown'
    } catch {
        return 'live'
    }
}

# --- a HELD file can still be a finished task (T2805) -------------------------
#
# WHY. T2717's probe trusts "a writer holds the output file" to mean "the command
# is running". Three stalls on 2026-11-07/08 (lane b T2765, lane a T2767 and
# T2798) sat 2-2.5h at `bg=1 bgdead=0` over sweeps that had FINISHED: the
# result files were complete, and the file was held by the PowerShell tool host
# - no child, 0.25s of CPU, never exiting - and by one more process. That one is
# the cause. It was an orphaned Start-Job worker (`powershell.exe -Version 5.1
# -s -NoLogo -NoProfile`, its parent gone): a test library's fake relay job
# whose script died without Stop-Job. Job workers inherit every inheritable
# handle in the parent, so it held the host's output file AND the write end of
# the pipe the host reads its native command's output from. The host never
# sees EOF, never exits, and Claude Code never sends the notification. Measured
# 2026-11-08: 62 such orphans on the box since 2026-11-03; killing one (58340)
# made its host exit within 4s and the lost notification arrived.
#
# So a held file is judged by WHO holds it (Restart Manager names the
# processes). It is 'hung' - finished, whatever the lock says - only when:
#   - at least one holder is an ORPHAN (parent gone, or its pid reused by a
#     younger process), which is the leak's signature; and
#   - the holders that are NOT orphans are at most two (the tool's wrapper and
#     its shell host: a native command still running makes a third), have no
#     live child of their own other than conhost or each other, and used no CPU
#     across a one-second sample.
# Anything unread or ambiguous stays 'live', so this can only ever give a
# stalled loop back - the T2717 rule - never take a genuine wait away.

function Initialize-LoopRmProbe {
    if ('LoopRmProbe' -as [type]) { return }
    Add-Type -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
public static class LoopRmProbe {
    [StructLayout(LayoutKind.Sequential)]
    struct RM_UNIQUE_PROCESS { public int dwProcessId; public System.Runtime.InteropServices.ComTypes.FILETIME ProcessStartTime; }
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    struct RM_PROCESS_INFO {
        public RM_UNIQUE_PROCESS Process;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 256)] public string strAppName;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 64)] public string strServiceShortName;
        public int ApplicationType; public uint AppStatus; public uint TSSessionId;
        [MarshalAs(UnmanagedType.Bool)] public bool bRestartable;
    }
    [DllImport("rstrtmgr.dll", CharSet = CharSet.Unicode)] static extern int RmStartSession(out uint h, int f, string key);
    [DllImport("rstrtmgr.dll")] static extern int RmEndSession(uint h);
    [DllImport("rstrtmgr.dll", CharSet = CharSet.Unicode)] static extern int RmRegisterResources(uint h, uint nf, string[] files, uint na, IntPtr apps, uint ns, string[] svcs);
    [DllImport("rstrtmgr.dll")] static extern int RmGetList(uint h, out uint needed, ref uint n, [In, Out] RM_PROCESS_INFO[] info, ref uint reasons);
    // The pids holding a file open, or null when Restart Manager cannot say.
    public static int[] Holders(string path) {
        uint h;
        if (RmStartSession(out h, 0, Guid.NewGuid().ToString()) != 0) return null;
        try {
            if (RmRegisterResources(h, 1, new[] { path }, 0, IntPtr.Zero, 0, null) != 0) return null;
            uint needed = 0, n = 0, reasons = 0;
            int r = RmGetList(h, out needed, ref n, null, ref reasons);
            var res = new List<int>();
            if (r == 234) {
                var info = new RM_PROCESS_INFO[needed]; n = needed;
                if (RmGetList(h, out needed, ref n, info, ref reasons) != 0) return null;
                for (int i = 0; i < n; i++) res.Add(info[i].Process.dwProcessId);
            } else if (r != 0) return null;
            return res.ToArray();
        } finally { RmEndSession(h); }
    }
}
'@
}

function Get-LoopFileHolderPids {
    param([string]$Path)
    if (-not $Path) { return $null }
    try { Initialize-LoopRmProbe; return [LoopRmProbe]::Holders($Path) } catch { return $null }
}

# Every process on the box as @{ Pid; Parent; Name; CommandLine; Created }, from
# ONE query, so parent/child and orphan judgements all read the same instant.
function Get-LoopProcTable {
    $out = @()
    foreach ($p in @(Get-CimInstance Win32_Process -ErrorAction Stop)) {
        $out += @{ Pid = [int]$p.ProcessId; Parent = [int]$p.ParentProcessId; Name = [string]$p.Name
                   CommandLine = [string]$p.CommandLine; Created = $p.CreationDate }
    }
    return $out
}

function ConvertTo-LoopProcIndex([object[]]$Procs) {
    $byPid = @{}
    foreach ($p in $Procs) { if ($p) { $byPid[[int]$p.Pid] = $p } }
    return $byPid
}

# An orphan: its parent is gone, or the pid now names a process YOUNGER than it
# (pid reuse), which is the same thing.
function Test-LoopProcOrphan {
    param($Proc, [hashtable]$ByPid)
    $parent = $ByPid[[int]$Proc.Parent]
    if (-not $parent) { return $true }
    if ($parent.Created -and $Proc.Created -and $parent.Created -gt $Proc.Created) { return $true }
    return $false
}

# The decision, pure (no IO), so the guard can score every arm of it.
# Returns @{ Hung; Why; Orphans (pids) }.
function Resolve-LoopHeldTaskHung {
    param([AllowEmptyCollection()][int[]]$HolderPids = @(),
          [AllowEmptyCollection()][object[]]$Procs = @(),
          [hashtable]$CpuDeltaMs = @{})
    $byPid = ConvertTo-LoopProcIndex $Procs
    $orphans = @(); $owned = @()
    foreach ($h in $HolderPids) {
        $p = $byPid[[int]$h]
        if (-not $p) { continue }   # exited between the two reads
        if (Test-LoopProcOrphan -Proc $p -ByPid $byPid) { $orphans += $p } else { $owned += $p }
    }
    $orphanPids = @($orphans | ForEach-Object { $_.Pid })
    if ($orphans.Count -eq 0) { return @{ Hung = $false; Why = 'no orphaned holder'; Orphans = @() } }
    if ($owned.Count -gt 2) {
        return @{ Hung = $false; Why = "$($owned.Count) live holders - the command still has a process tree"; Orphans = $orphanPids }
    }
    $ownedPids = @($owned | ForEach-Object { $_.Pid })
    foreach ($o in $owned) {
        foreach ($k in $Procs) {
            if (-not $k -or [int]$k.Parent -ne [int]$o.Pid) { continue }
            if ($o.Created -and $k.Created -and $k.Created -lt $o.Created) { continue }   # pid reuse, not a child
            if ($k.Name -eq 'conhost.exe' -or $ownedPids -contains $k.Pid) { continue }
            return @{ Hung = $false; Why = "holder $($o.Pid) still has a live child $($k.Pid) ($($k.Name))"; Orphans = $orphanPids }
        }
    }
    foreach ($o in $owned) {
        if (-not $CpuDeltaMs.ContainsKey([int]$o.Pid)) {
            return @{ Hung = $false; Why = "holder $($o.Pid) CPU unread"; Orphans = $orphanPids }
        }
        if ([double]$CpuDeltaMs[[int]$o.Pid] -gt 0) {
            return @{ Hung = $false; Why = "holder $($o.Pid) is still using CPU"; Orphans = $orphanPids }
        }
    }
    return @{ Hung = $true; Why = "held only by an idle childless host and orphan(s) $($orphanPids -join ',')"; Orphans = $orphanPids }
}

# CPU used by each pid across one sample window, in ms. A pid that cannot be read
# at either end is left out, which the decision reads as "not hung".
function Get-LoopCpuDeltaMs {
    param([int[]]$Pids = @(), [int]$SampleMs = 1000)
    $first = @{}
    foreach ($id in ($Pids | Select-Object -Unique)) {
        try { $first[[int]$id] = (Get-Process -Id $id -ErrorAction Stop).TotalProcessorTime.TotalMilliseconds } catch { }
    }
    if ($first.Count -eq 0) { return @{} }
    Start-Sleep -Milliseconds $SampleMs
    $out = @{}
    foreach ($id in @($first.Keys)) {
        try { $out[[int]$id] = (Get-Process -Id $id -ErrorAction Stop).TotalProcessorTime.TotalMilliseconds - $first[$id] } catch { }
    }
    return $out
}

# Re-judge the 'live' records in place: 'hung' when Resolve-LoopHeldTaskHung
# says so. One process table and ONE CPU sample for the whole batch, so a long
# list of held tasks costs one second, not one each.
function Update-LoopHungTaskStates {
    param([object[]]$Records = @(), [string]$TasksRoot = '', [int]$SampleMs = 1000)
    $live = @($Records | Where-Object { $_ -and $_.State -eq 'live' })
    if ($live.Count -eq 0) { return }
    $procs = Get-LoopProcTable
    $byPid = ConvertTo-LoopProcIndex $procs
    $holders = @{}
    $sample = @()
    foreach ($r in $live) {
        $pids = Get-LoopFileHolderPids -Path (Get-LoopBackgroundTaskOutputFile -Id $r.Id -TasksRoot $TasksRoot)
        if ($null -eq $pids) { continue }
        $holders[$r.Id] = @($pids)
        $hasOrphan = $false
        foreach ($h in $pids) {
            $p = $byPid[[int]$h]
            if ($p -and (Test-LoopProcOrphan -Proc $p -ByPid $byPid)) { $hasOrphan = $true }
        }
        # Only a file with an orphaned holder can be hung; skip the sample otherwise.
        if ($hasOrphan) { foreach ($h in $pids) { $sample += [int]$h } }
    }
    if ($sample.Count -eq 0) { return }
    $cpu = Get-LoopCpuDeltaMs -Pids $sample -SampleMs $SampleMs
    foreach ($r in $live) {
        if (-not $holders.ContainsKey($r.Id)) { continue }
        $v = Resolve-LoopHeldTaskHung -HolderPids $holders[$r.Id] -Procs $procs -CpuDeltaMs $cpu
        if ($v.Hung) { $r.State = 'hung'; $r.Orphans = $v.Orphans; $r.Why = $v.Why }
    }
}

# --- the leak itself: orphaned Start-Job workers (T2805) ---------------------
#
# A Start-Job worker is `powershell.exe ... -s -NoLogo -NoProfile`, talking to
# its parent over pipes. With the parent gone it can do nothing for anyone, and
# what it still holds - inherited handles - is what wedges a tool host forever.
# So the watchdog reaps them. Never a worker whose parent is alive, never one
# younger than -MinAgeSeconds (a parent that is mid-spawn), and the kill
# re-checks the start time so a recycled pid is never hit.
function Test-LoopJobWorkerCommandLine([string]$CommandLine) {
    return [bool]($CommandLine -match '(?i)\s-s\s+-NoLogo\s+-NoProfile\s*$')
}

function Get-LoopOrphanJobWorkers {
    param([AllowEmptyCollection()][object[]]$Procs = $null, [int]$MinAgeSeconds = 120, [datetime]$Now = (Get-Date))
    if ($null -eq $Procs) { $Procs = Get-LoopProcTable }
    $byPid = ConvertTo-LoopProcIndex $Procs
    $out = @()
    foreach ($p in $Procs) {
        if (-not $p -or $p.Name -notmatch '^(?i)(powershell|pwsh)\.exe$') { continue }
        if (-not (Test-LoopJobWorkerCommandLine $p.CommandLine)) { continue }
        if ($p.Created -and ($Now - $p.Created).TotalSeconds -lt $MinAgeSeconds) { continue }
        if (Test-LoopProcOrphan -Proc $p -ByPid $byPid) { $out += $p }
    }
    return $out
}

# Kills them; returns the pids it killed.
function Stop-LoopOrphanJobWorkers {
    param([int]$MinAgeSeconds = 120)
    $killed = @()
    foreach ($w in @(Get-LoopOrphanJobWorkers -MinAgeSeconds $MinAgeSeconds)) {
        try {
            $gp = Get-Process -Id $w.Pid -ErrorAction Stop
            if ($w.Created -and [math]::Abs(($gp.StartTime - $w.Created).TotalSeconds) -gt 2) { continue }
            Stop-Process -Id $w.Pid -Force -ErrorAction Stop
            $killed += $w.Pid
        } catch { }
    }
    return $killed
}

# Every un-notified task with its liveness: @{ Id; State }. State is 'live',
# 'dead', 'unknown' or (T2805) 'hung' - held, but only by leaked handles.
function Get-LoopBackgroundTaskStates {
    param([string]$TranscriptPath = '', [string]$TasksRoot = '', [switch]$NoHungCheck)
    $out = @()
    foreach ($id in @(Get-LoopUnnotifiedBackgroundTasks -TranscriptPath $TranscriptPath)) {
        if (-not $id) { continue }
        $out += @{ Id = $id; State = (Test-LoopBackgroundTaskLive -Id $id -TasksRoot $TasksRoot) }
    }
    if (-not $NoHungCheck) {
        try { Update-LoopHungTaskStates -Records $out -TasksRoot $TasksRoot } catch { }
    }
    return $out
}

# The transcript half. Opened share-everything because Claude Code is appending
# to the file while this reads it; a transcript that cannot be read answers
# "none pending", which leaves the stall arms exactly as they were before T1711.
function Get-LoopUnnotifiedBackgroundTasks {
    param([string]$TranscriptPath = '')
    if (-not $TranscriptPath -or -not (Test-Path -LiteralPath $TranscriptPath)) { return }
    $lines = @()
    try {
        $fs = [System.IO.File]::Open($TranscriptPath, 'Open', 'Read', 'ReadWrite, Delete')
        try {
            $sr = New-Object System.IO.StreamReader($fs, [System.Text.Encoding]::UTF8)
            $lines = $sr.ReadToEnd() -split "`n"
        } finally { $fs.Dispose() }
    } catch { return }
    return (Get-LoopPendingBackgroundTasksFromLines -Lines $lines)
}

# What both supervisors call: the tasks the session is GENUINELY waiting on -
# un-notified AND not proven finished (T2717). A task whose output file nobody
# is writing any more ended long ago, and waiting for its notification is the
# 1.5-2h stall this exists to close.
function Get-LoopPendingBackgroundTasks {
    param([string]$TranscriptPath = '', [string]$TasksRoot = '')
    return (Select-LoopPendingBackgroundTaskIds -States @(Get-LoopBackgroundTaskStates -TranscriptPath $TranscriptPath -TasksRoot $TasksRoot))
}

# The selection half, pure, so a caller holding one Get-LoopBackgroundTaskStates
# snapshot can ask "which of these still hold the waiver?" without taking a
# second one (T3346: the guard's AI20b took its own snapshot a second after
# AI20's, and on a loaded box the two can judge the same host differently - a
# single CPU tick or an unread holder list reads 'live', the safe direction).
function Select-LoopPendingBackgroundTaskIds {
    param([AllowEmptyCollection()][object[]]$States = @())
    $live = @()
    foreach ($t in $States) {
        if ($t -and $t.State -ne 'dead' -and $t.State -ne 'hung') { $live += $t.Id }
    }
    return $live
}

# What both supervisors call. Transcript first, pane as the fallback.
function Resolve-LoopBlocker {
    param(
        [string]$TranscriptPath = '',
        [AllowEmptyString()][string]$PaneTail = '',
        [int]$Count = 40
    )
    return (Resolve-LoopBlockerFromEntries `
        -Entries (Read-LoopTranscriptTail -Path $TranscriptPath -Count $Count) `
        -PaneTail $PaneTail)
}

# --- the repetition clock (T1483) -------------------------------------------
#
# A re-entry is only worth taking if the LAST one achieved something, and until
# 2026-09-12 nothing asked. The watchdog's `last_action_at` says when it last
# typed; these say whether any of it worked. The key is the TURN an action was
# aimed at, so the count resets the instant a turn completes and climbs only
# while one and the same turn refuses to move - which is how 180 re-entries
# inside a single turn become a number instead of 951 log lines.
function Get-LoopTurnKey($Lock) {
    if (-not $Lock) { return 'none' }
    if (($Lock.PSObject.Properties.Name -contains 'turn_started') -and $Lock.turn_started) {
        return "started=$([string]$Lock.turn_started)"
    }
    return "turn=$([string]$Lock.turn)"
}

# Pure: what the watchdog's persisted state says about THIS turn. A state that
# names a different turn counts as zero rather than as history, which is the
# whole point of keying it.
function Get-LoopIneffectiveCount($State, [string]$TurnKey) {
    if (-not $State) { return 0 }
    if (-not ($State.PSObject.Properties.Name -contains 'recovery_turn_key')) { return 0 }
    if ([string]$State.recovery_turn_key -ne $TurnKey) { return 0 }
    try { return [int]$State.recovery_ineffective } catch { return 0 }
}

# Pure: the state fields an OBSERVING tick writes about the blocker (T1487).
#
# The dashboard bar (T1484) and -Status read `recovery_blocked*`, and until this
# existed only a recovery ACTION wrote them - so the screen first learned of a
# block after the stall arms fired (45m+) plus the rearm hold-off, and an
# unblocked session kept its "blocked" record until a turn completed. The
# watchdog already classifies cheaply on a 5-minute poll; stamping the verdict
# on the tick that observed it makes the screen one poll behind, both ways.
#
# Blocked: the record names this turn and the blocker. The re-entry count is
# CARRIED, never bumped - an observation is not an ineffective re-entry, and
# the T1483 repetition clock must keep counting only what was typed.
# `recovery_blocked_since` is the first tick that saw THIS blocker in THIS turn,
# so "blocked since" survives every later tick re-stamping the same verdict.
# Unblocked: a standing record is cleared (kind/why/remedy too, so -Status and
# the health note never quote a lifted block). Returns $null when there is
# nothing to write - an unblocked tick over an unblocked record.
function Get-LoopBlockerStamp {
    param(
        $State,
        [string]$TurnKey,
        $Blocker,
        [string]$WindowMarker = '[go-loop]',
        [datetime]$Now = (Get-Date)
    )
    $names = @()
    if ($State) { $names = @($State.PSObject.Properties.Name) }
    $wasBlocked = ($names -contains 'recovery_blocked') -and [bool]$State.recovery_blocked
    if ($Blocker -and $Blocker.Blocked) {
        $kind = [string]$Blocker.Kind
        $why = [string]$Blocker.Why
        $since = $Now.ToString('o')
        if ($wasBlocked -and [string]$State.recovery_turn_key -eq $TurnKey -and
            [string]$State.recovery_blocked_kind -eq $kind -and [string]$State.recovery_blocked_why -eq $why -and
            ($names -contains 'recovery_blocked_since') -and $State.recovery_blocked_since) {
            $since = [string]$State.recovery_blocked_since
        }
        $needsUser = [bool]$Blocker.NeedsUser
        return [ordered]@{
            recovery_turn_key          = $TurnKey
            recovery_ineffective       = (Get-LoopIneffectiveCount -State $State -TurnKey $TurnKey)
            recovery_blocked           = $true
            recovery_blocked_kind      = $kind
            recovery_blocked_why       = $why
            recovery_blocked_resets_at = [string]$Blocker.ResetsAt
            recovery_blocked_since     = $since
            recovery_needs_user        = $needsUser
            recovery_remedy            = $(if ($needsUser) { Get-LoopBlockerRemedy -Kind $kind -WindowMarker $WindowMarker } else { '' })
        }
    }
    if (-not $wasBlocked) { return $null }
    return [ordered]@{
        recovery_blocked           = $false
        recovery_blocked_kind      = 'none'
        recovery_blocked_why       = ''
        recovery_blocked_resets_at = ''
        recovery_blocked_since     = ''
        recovery_needs_user        = $false
        recovery_remedy            = ''
        recovery_blocked_cleared_at = $Now.ToString('o')
    }
}

# The prompt to type into a surviving session, derived from the resume command
# so the two can never disagree: `claude ... --continue "read go.md and go"`
# resumes with exactly the text a reused session is sent.
function Resolve-LoopResumePrompt {
    param([string]$ResumeCommand, [string]$Explicit = '')
    if ($Explicit) { return $Explicit }
    if ($ResumeCommand) {
        $m = [regex]::Match($ResumeCommand, '"([^"]+)"\s*$')
        if ($m.Success) { return $m.Groups[1].Value }
    }
    return 'read go.md and go'
}

# --- typing text into a pane (tracker T210) ---------------------------------
#
# NEVER hand generated text to `+send-keys` as a positional argument.
# PowerShell 5.1 does not escape an embedded `"` when it builds a native command
# line, so an argument containing one reaches the child with its quotes
# stripped, re-tokenized and concatenated without separators, or broken outright
# - and `+send-keys` concatenates its positional arguments with NO separator, so
# a re-tokenized prompt arrives as run-together prose. Measured on box
# 2026-08-01: `/reset-context settle the "DWM/PrintWindow" question ...` arrived
# 2 chars short with both quotes gone; a prompt with several quoted runs exited
# 1; and a trailing `\` breaks the child's argv outright. LENGTH is not a factor
# - the transport is byte-exact at 1222, 2500, 5000 and 10000 characters.
#
# So: write the text to a file and pass `--keys-file=<path>`, which the CLI
# sends verbatim (src/cli/send_keys.zig). Same reasoning as T200's
# -ResumePromptFile, one hop further down the pipeline.

# A BOM-less UTF-8 file holding exactly $Text - no trailing newline, because
# `--keys-file` sends the bytes verbatim and a stray CR submits the prompt.
function New-LoopPromptFile {
    param(
        [Parameter(Mandatory = $true)][AllowEmptyString()][string]$Text,
        [string]$Tag = 'prompt'
    )
    $path = Join-Path $env:TEMP ("ghoztty-{0}-{1}-{2}.txt" -f $Tag, $PID, [guid]::NewGuid().ToString('N').Substring(0, 8))
    [IO.File]::WriteAllText($path, $Text, (New-Object System.Text.UTF8Encoding($false)))
    return $path
}

# Which binary to run for a CLI verb whose OUTPUT or EXIT CODE is read (T663).
#
# `ghoztty.exe` is a GUI-subsystem binary, and PowerShell decides whether to
# wait for a native command - and whether its stdout can be captured at all -
# from that subsystem field. So this, the shape every reader here used:
#
#     (& $exe +read "--name=$pane" --lines=40 2>$null) | Out-String
#
# returns ZERO bytes with an EMPTY $LASTEXITCODE, silently. Measured 2026-08-10
# against a live pane: 0 characters through ghoztty.exe, 2856 through its
# ghoztty.com sibling, same pane, same second. That one line is why the
# upgrade's arrival gate had never once seen a prompt come back - it was reading
# nothing at all, for every prompt, since the gate was written. `2>&1` happens
# to force the wait (PowerShell has to build a pipeline for the merge), which is
# why the send-keys calls next door worked and the readers did not; but it also
# merges stderr into the data, which a `--json` reader cannot carry.
#
# T245 shipped `ghoztty.com` for exactly this: the same binary with the
# optional-header Subsystem WORD flipped to console, installed as a REQUIRED
# sibling of `ghoztty.exe`. Prefer it whenever it is on disk. An install that
# predates T245 has none, and there the caller's own `2>&1` is the only thing
# that works - so the fallback is the .exe rather than a hard failure, and the
# call sites keep their `2>&1` on the paths that must survive an old install.
function Resolve-GhozttyCliExe {
    param([Parameter(Mandatory = $true)][AllowEmptyString()][string]$Exe)
    if (-not $Exe) { return $Exe }
    if ([System.IO.Path]::GetExtension($Exe) -ne '.exe') { return $Exe }
    $com = [System.IO.Path]::ChangeExtension($Exe, '.com')
    if (Test-Path -LiteralPath $com) { return $com }
    return $Exe
}

# Does THIS exe understand `--keys-file`? Ask it, never assume.
#
# The scripts run against whichever ghoztty is INSTALLED, which is routinely an
# older build than the repo - the watchdog especially, since it is a long-lived
# HKCU Run process. An exe that predates the flag treats `--keys-file=C:\...` as
# ordinary TEXT and types the path into the pane, which is the T241 failure
# exactly: a path lands in a Claude Code prompt box, exit 0, nothing re-enters.
# Measured 2026-08-01: the installed release at the moment this shipped
# (+96fbe40c7) did NOT support it, so the probe is load-bearing on day one, not
# a future-proofing gesture.
#
# `+send-keys --help` prints the action's doc comment and exits 0 without
# touching a pane, so it is a side-effect-free capability probe. Same rule as the
# app/agent HELLO handshake in CLAUDE.md: detect capability at RUNTIME, never at
# compile time, and degrade rather than corrupt.
$script:LoopKeysFileSupport = @{}
function Test-LoopKeysFileSupported {
    param([Parameter(Mandatory = $true)][string]$Exe)
    if ($script:LoopKeysFileSupport.ContainsKey($Exe)) { return $script:LoopKeysFileSupport[$Exe] }
    $ok = $false
    try {
        $help = (& $Exe +send-keys --help 2>&1 | Out-String)
        $ok = ($help -match 'keys-file')
    } catch { $ok = $false }
    $script:LoopKeysFileSupport[$Exe] = $ok
    return $ok
}

# The ONE named case where a file is genuinely impossible (tracker T280), and
# therefore the only place this escaper is allowed to be called from.
#
# `+send-keys` processes backslash escapes (\n, \t, \r, \e, \\) inside its
# POSITIONAL text arguments, so a Windows path is not safe to hand it raw:
# %TEMP% under a user called "tom" makes a shim path C:\Users\tom\... and the
# pane receives a TAB where \t was. Caught 2026-07-31 building the T241 negative
# control, whose own temp dir was ...\Temp\t241-negctl\ - the pane ran
# "C:\Users\David\AppData\Local\Temp241-negctl\fake-tui.cmd" and cmd said
# "cannot find the path". Doubling every backslash makes it arrive verbatim.
#
# T210's `--keys-file=` retired that problem at the transport instead: bytes go
# verbatim, no key notation and no escape processing, so nothing needs doubling.
# What it cannot retire is an exe that PREDATES the flag - and these scripts run
# against whichever ghoztty is INSTALLED, the watchdog especially (a long-lived
# HKCU Run process). That skew is the named case: argv is the only transport
# left, and on argv the escaping is still required.
#
# It is deliberately NOT exported as a call-site helper. Two transports for one
# kind of text is how a caller picks the unsafe one; callers ask
# New-LoopSendKeysText for the transport and it decides.
function ConvertTo-SendKeysLiteral {
    param([AllowEmptyString()][AllowNull()][string]$Text)
    if ($null -eq $Text) { return '' }
    return $Text.Replace('\', '\\')
}

# The `+send-keys` argument(s) that carry $Text to a pane: the safe transport
# when the exe has it, the old one when it does not. Returns Args (splat into the
# call), File (delete it afterwards; '' if none) and Degraded (true = the text is
# on argv, escaped rather than verbatim, and its quotes are at risk - say so in
# the log).
function New-LoopSendKeysText {
    param(
        [Parameter(Mandatory = $true)][string]$Exe,
        [Parameter(Mandatory = $true)][AllowEmptyString()][string]$Text,
        [string]$Tag = 'prompt'
    )
    if (Test-LoopKeysFileSupported -Exe $Exe) {
        $p = New-LoopPromptFile -Text $Text -Tag $Tag
        return @{ Args = @("--keys-file=$p"); File = $p; Degraded = $false }
    }
    return @{ Args = @((ConvertTo-SendKeysLiteral $Text)); File = ''; Degraded = $true }
}

# The `+send-keys` arguments that SUBMIT a prompt already sitting in a pane's
# composer (tracker T438).
#
# NOT `Enter` on its own, and the reason is the whole of T428: a bare CR is only
# unambiguously a keypress when the receiving TUI can see where pasted text
# ended. `+send-keys` states that boundary by framing a TEXT run as a bracketed
# paste (ESC[200~ ... ESC[201~) and writing the KEY run bare after it - but it
# can only do that when ONE call carries both runs. A boundary the CLI cannot
# see is a boundary it cannot encode.
#
# The upgrade's reuse path deliberately types the prompt, VERIFIES it arrived,
# and only then submits (T210: a half-arrived prompt becomes a chat message, and
# a post-submit check races /reset-context clearing the pane). So the prompt
# itself cannot ride along in the submitting call - and decision D4 ruled that a
# lone `--keys-file=` run stays unframed, so the typing call cannot frame itself
# either. The submitting call has to bring its own text run.
#
# One space is the smallest text that makes the call a mixed text+key send,
# which is what earns the frame. Every way it can go wrong is harmless:
#
#   * frame honoured    -> a space is appended, the CR is a keypress, submitted.
#   * pane has 2004 off -> ` ` `\r` unframed: exactly today's bytes plus a space.
#   * paste ignored     -> the verified prompt is submitted unchanged.
#
# Trailing whitespace means nothing to the session receiving the prompt, so
# nothing here can turn a verified prompt into a FRAGMENT. That is the property
# the alternatives lack: holding back the prompt's last character (gate the
# head, frame the tail) submits a truncated prompt if the tail is dropped, and
# backspace-then-retype eats a real character if the retype is.
function Get-LoopSubmitArgs {
    return @(' ', 'Enter')
}

# Did the prompt we typed actually get SUBMITTED? (tracker T562)
#
# `send-keys` exiting 0 means the bytes reached the pane. It does NOT mean the
# TUI acted on them, and every link in this chain used to stop at the exit
# code: on 2026-08-07 the loop sat all night at a full composer holding an
# unsubmitted `read go.md and go` while the delivery logs read OK, and the cure
# a human applied was one Enter.
#
# The only external evidence that a session took the prompt is MOTION. A Claude
# Code that is answering repaints - spinner, elapsed timer, streaming text -
# every second; an idle composer is static. That is the same property
# `--when-idle` is built on, so it is measured behaviour rather than a hope.
#
# Being ON SCREEN proves nothing either way, and mistaking it for proof is the
# actual defect: a composer holding an unsubmitted prompt looks exactly like a
# prompt that was just echoed. So a pane that will not move WHILE THE PROMPT IS
# STILL THERE is the suspect state, and it gets the submit pressed again,
# bounded, with every attempt reported to the caller.
#
# Two details are load-bearing:
#
#   * the baseline is taken AFTER a settle, because the paste painting is
#     itself motion and would read as the answer;
#   * the baseline is then FROZEN. Re-reading it after each press absorbs the
#     very repaint the press caused - the pane answers in milliseconds, the new
#     baseline already contains the answer, and the gate concludes "still not
#     moving" over a pane it just woke up. (Measured: it made every happy-path
#     run of test\win32\reset-context.ps1 fail.)
#
# I/O is injected so the decision is testable without a pane: -Read returns the
# pane tail, -Submit presses the submit again.
# MOTION IS A PROXY, AND A BACKGROUND SHELL FALSIFIES IT (user, 2026-09-06).
#
# The motion rule above assumes the only thing that can repaint the pane is a
# session answering the prompt. That is false whenever the loop left a
# background shell running - a build, a lane run, a watch. Such a pane repaints
# every second no matter what the composer holds, so the FIRST tick of the
# watch window reads as "the pane moved on its own" and the gate reports
# NUDGE SUBMITTED over a composer that was never submitted.
#
# Measured: 2026-09-06 08:21:37 logged "NUDGE SUBMITTED: the pane moved on its
# own" while `floor-lane.ps1` streamed output; at 08:26, 08:31 and 08:36 the
# watchdog still read `composer=pending` holding the same unsent text, and the
# turn had been dead for 76 minutes with the T1393 work uncommitted. A human
# pressed one Enter and it went. Exactly the failure T562 was written to catch,
# arriving through the one door T562's oracle does not watch.
#
# So when the caller can read the composer, the composer decides: empty is
# PROOF the prompt went, and text still sitting there is proof it did not,
# whatever the pixels are doing. Motion stays the rule only for callers with no
# composer reader, which is what `upgrade-ghoztty-windows.ps1` has.
function Wait-LoopSubmitted {
    param(
        [Parameter(Mandatory = $true)][scriptblock]$Read,
        [Parameter(Mandatory = $true)][scriptblock]$Submit,
        [AllowEmptyString()][string]$Text = '',
        [int]$SettleSeconds = 2,
        [int]$WatchSeconds = 6,
        [int]$MaxSubmits = 2,
        # Returns the pane's composer text, '' when empty. Optional: without it
        # the gate falls back to motion alone, which is the pre-2026-09-06
        # behavior.
        [scriptblock]$Composer = $null
    )
    if ($SettleSeconds -gt 0) { Start-Sleep -Seconds $SettleSeconds }
    $base = [string](& $Read)
    $onscreen = (Test-LoopPromptArrived -Tail $base -Text $Text)
    $attempts = 0
    while ($true) {
        for ($i = 0; $i -lt $WatchSeconds; $i++) {
            Start-Sleep -Seconds 1
            $cur = [string](& $Read)
            if (-not $onscreen) { $onscreen = (Test-LoopPromptArrived -Tail $cur -Text $Text) }
            if ($Composer) {
                # The direct question, asked before the proxy one.
                if (-not (Test-LoopComposerPending (& $Composer))) {
                    $why = if ($attempts) { "the composer emptied after $attempts extra submit(s)" } else { 'the composer emptied' }
                    return @{ Submitted = $true; Attempts = $attempts; Why = $why }
                }
                # Composer still holding text: whatever moved on screen was not
                # this prompt going in. Keep waiting, and keep pressing.
                continue
            }
            if ($cur -ne $base) {
                $why = if ($attempts) { "the pane moved after $attempts extra submit(s)" } else { 'the pane moved on its own' }
                return @{ Submitted = $true; Attempts = $attempts; Why = $why }
            }
        }
        # A composer-reading caller has already had its question answered every
        # second above; reaching here means the text is still sitting there.
        # "Nothing on screen" cannot excuse it - the prompt demonstrably landed,
        # it just never went - so go straight to pressing again.
        if ($Composer) {
            if ($attempts -ge $MaxSubmits) {
                return @{ Submitted = $false; Attempts = $attempts; Why = "the composer still holds the prompt after $attempts extra submit(s) - it is TYPED BUT NOT SUBMITTED" }
            }
            $attempts++
            & $Submit
            continue
        }
        # Nothing on screen and nothing moving means nothing landed - another
        # Enter cannot submit a prompt that was never typed, and pressing one
        # would only paper over the real failure.
        if (-not $onscreen) {
            return @{ Submitted = $false; Attempts = $attempts; Why = 'the pane never moved and the prompt is not on screen - nothing landed to submit' }
        }
        if ($attempts -ge $MaxSubmits) {
            return @{ Submitted = $false; Attempts = $attempts; Why = "the prompt is on screen but the pane never moved after $attempts extra submit(s) - it looks TYPED BUT NOT SUBMITTED" }
        }
        $attempts++
        & $Submit
    }
}

# Reduce a prompt (or a pane tail) to what the two can be compared on.
#
# A TUI wraps the prompt inside its input box, so the tail holds the same
# characters with newlines, box borders and a prompt marker injected - an exact
# IndexOf can never match a prompt longer than the pane is wide, which is why
# the old echo check "failed" routinely and was therefore written as a shrug
# instead of a gate. Both sides go through THIS function, so a prompt that
# itself contains `|` or `>` still matches.
#
# Box-drawing borders are matched by RANGE, never by literal glyph: PS 5.1
# mojibakes non-ASCII in a BOM-less script file (T241), so a literal box
# character in this source would not survive.
function Get-LoopPromptNeedle {
    param([Parameter(Mandatory = $true)][AllowEmptyString()][string]$Text)
    return (((($Text -replace '[^\x20-\x7E]', ' ') -replace '[|>]', ' ') -replace '\s+', ' ').Trim())
}

# Did $Text arrive in $Tail?
function Test-LoopPromptArrived {
    param(
        [AllowEmptyString()][string]$Tail,
        [Parameter(Mandatory = $true)][AllowEmptyString()][string]$Text
    )
    $needle = Get-LoopPromptNeedle $Text
    if (-not $needle) { return $false }
    if (-not $Tail) { return $false }
    return ((Get-LoopPromptNeedle $Tail).IndexOf($needle, [StringComparison]::OrdinalIgnoreCase) -ge 0)
}

# Wait until a pane is ready to RECEIVE typed input (tracker T439).
#
# Presence in `+list --json` is NOT readiness. A re-attached pane appears there
# the moment its surface exists, while the agent is still replaying the
# session's ring into it and the TUI has not repainted. The upgrade's reuse path
# used `+list` presence as its only gate and then typed - measured three times
# on 2026-08-03, each run logging "pane re-attached" 0-1s after the app was
# started and RESUME-REUSE FAIL 10-16s later. `--when-idle` does not cover this
# either: it returns as soon as two consecutive reads match, and a pane whose
# content has not been replayed yet reads as empty, unchanged and therefore
# perfectly "idle" (src/cli/send_keys.zig waitForIdle).
#
# Ready = the tail is NON-EMPTY and UNCHANGED across $StableReads consecutive
# reads. Non-empty rules out "nothing has been replayed yet" - the state that
# reads as most stable of all. Stability rules out a replay in flight.
#
# $ReadTail is injected so this is testable without a pane; it returns the
# pane's rendered tail (or throws / returns empty, which counts as not ready).
# The loop is bounded by POLL COUNT rather than a clock so a test can run it
# with -PollMs 0. Returns @{ Ready; Why; Polls; Tail }.
function Wait-LoopPaneReady {
    param(
        [Parameter(Mandatory = $true)][scriptblock]$ReadTail,
        [int]$MaxPolls = 60,
        [int]$StableReads = 3,
        [int]$PollMs = 700
    )
    $prev = $null
    $stable = 0
    $last = ''
    $sawText = $false
    $failed = 0
    $lastError = ''
    for ($i = 1; $i -le $MaxPolls; $i++) {
        $tail = ''
        try { $tail = [string](& $ReadTail) }
        catch { $tail = ''; $failed++; $lastError = $_.Exception.Message }
        if ($null -eq $tail) { $tail = '' }
        if ($tail -ne '') { $sawText = $true }
        $last = $tail
        # Compare through the same normalization the arrival gate uses, so a
        # repainting cursor or a shifting box border is not mistaken for the
        # replay still running.
        $norm = Get-LoopPromptNeedle $tail
        if (-not $norm) { $stable = 0 }
        elseif ($null -ne $prev -and $prev -eq $norm) { $stable++ }
        else { $stable = 1 }
        $prev = $norm
        if ($stable -ge $StableReads) {
            return @{
                Ready = $true; Why = "tail settled after $i read(s)"; Polls = $i; Tail = $tail
                SawText = $true; Reads = $i; Failures = $failed; LastError = $lastError
            }
        }
        if ($PollMs -gt 0) { Start-Sleep -Milliseconds $PollMs }
    }
    # T698: say which of the two things happened, because they are different
    # facts about different subjects. "The pane printed nothing" is a claim
    # about the PANE; "not one of N reads captured a byte" is a claim about the
    # READER, and it is the one that is true when the reader is broken - which
    # is what T663 turned out to be, after months of delivery logs saying the
    # first sentence. $sawText spans every read rather than only the last one,
    # so a pane that printed and then went quiet is no longer described as
    # having printed nothing either.
    $why = if ($sawText) { "tail never settled in $MaxPolls read(s)" }
    elseif ($failed -ge $MaxPolls) { "the pane could not be READ: every one of $MaxPolls read(s) failed ($lastError)" }
    elseif ($failed -gt 0) { "the pane could not be READ: $failed of $MaxPolls read(s) failed ($lastError) and the rest captured nothing" }
    else { "the pane could not be READ: not one of $MaxPolls read(s) captured a byte - that describes the reader, not the pane" }
    return @{
        Ready = $false; Why = $why; Polls = $MaxPolls; Tail = $last
        SawText = $sawText; Reads = $MaxPolls; Failures = $failed; LastError = $lastError
    }
}

# Type $Text into a pane and confirm it ARRIVED, retrying the whole cycle
# (tracker T439).
#
# The gate itself is T210's and is not negotiable: never submit text that was
# not read back intact, because a half-arrived prompt becomes a chat message and
# a leftover fragment concatenates with whatever is typed next. What T439 adds
# is that ONE missed cycle is not evidence the send is impossible - it is
# usually evidence the pane was not ready yet - so the cycle is retried, with
# the composer cleared in between so attempt N+1 cannot append to attempt N's
# fragment.
#
# All three effects are injected so this is testable without a pane:
#   $SendText  type the text; return $true when the send itself succeeded
#   $ReadTail  the pane's rendered tail
#   $Clear     clear the composer (Escape) between attempts and after a miss
# Returns @{ Arrived; Attempts; Reads; Why; Tail }. Submitting is the caller's
# job: this function deliberately never presses Enter.
function Send-LoopPromptVerified {
    param(
        [Parameter(Mandatory = $true)][scriptblock]$SendText,
        [Parameter(Mandatory = $true)][scriptblock]$ReadTail,
        [Parameter(Mandatory = $true)][scriptblock]$Clear,
        [Parameter(Mandatory = $true)][AllowEmptyString()][string]$Text,
        [int]$Attempts = 3,
        [int]$ReadsPerAttempt = 12,
        [int]$PollMs = 700,
        [scriptblock]$Log = $null
    )
    $say = { param($m) if ($Log) { & $Log $m } }
    $reads = 0
    $tail = ''
    # T698: the arrival gate reads through the same path the readiness gate
    # does, so it inherits the same ambiguity - "the prompt never read back
    # intact" is indistinguishable from "nothing ever read back at all". Track
    # it, and say which one happened when the run fails.
    $sawText = $false
    for ($a = 1; $a -le $Attempts; $a++) {
        if ($a -gt 1) {
            & $say "resume send: attempt $a of $Attempts (clearing the composer first)"
            try { [void](& $Clear) } catch { }
        }
        $sent = $false
        try { $sent = [bool](& $SendText) } catch { $sent = $false }
        if (-not $sent) {
            & $say "resume send: attempt $a - the send itself failed"
            continue
        }
        for ($i = 0; $i -lt $ReadsPerAttempt; $i++) {
            if ($PollMs -gt 0) { Start-Sleep -Milliseconds $PollMs }
            $reads++
            try { $tail = [string](& $ReadTail) } catch { $tail = '' }
            if ($null -eq $tail) { $tail = '' }
            if ($tail -ne '') { $sawText = $true }
            if (Test-LoopPromptArrived -Tail $tail -Text $Text) {
                return @{ Arrived = $true; Attempts = $a; Reads = $reads; Why = "arrived on attempt $a"; Tail = $tail; SawText = $true }
            }
        }
        & $say "resume send: attempt $a - the prompt did not read back intact after $ReadsPerAttempt read(s)"
    }
    # Leave nothing behind: an unverified fragment sitting in the composer is
    # what the watchdog's next nudge would concatenate onto.
    try { [void](& $Clear) } catch { }
    $why = if ($sawText) { "never read back intact in $Attempts attempt(s)" }
    else { "the pane could not be READ: not one of $reads read(s) captured a byte across $Attempts attempt(s) - that describes the reader, not the pane" }
    return @{ Arrived = $false; Attempts = $Attempts; Reads = $reads; Why = $why; Tail = $tail; SawText = $sawText }
}

# One BOUNDED `ghoztty +list --json` probe (tracker T187).
#
# Why this is not just `& $exe +list --json`: that call has no timeout of its
# own, and a client that connects to a bound-but-not-yet-accepting pipe can
# block. The upgrade script's readiness loop only checked its deadline BETWEEN
# calls, so one blocking probe swallowed the whole 60s window without the loop
# ever iterating - and the app was then reported as dead while it was running
# fine (2026-07-30: the loop stalled until a human pinged it). Running the CLI
# as a child with a hard wait is what makes a deadline mean what it says.
#
# Returns a hashtable: Json (the payload, or '') and Why (why not, for the log).
# Never throws.
function Invoke-GhozttyListJson {
    param(
        [Parameter(Mandatory = $true)][string]$Exe,
        [string]$WorkingDirectory = $PWD.Path,
        [int]$TimeoutSec = 10
    )
    $out = Join-Path $env:TEMP ("ghoztty-listprobe-{0}-{1}.json" -f $PID, [guid]::NewGuid().ToString('N').Substring(0, 8))
    try {
        $p = Start-Process -FilePath cmd.exe -WindowStyle Hidden -PassThru `
            -WorkingDirectory $WorkingDirectory `
            -ArgumentList "/c `"`"$Exe`" +list --json > `"$out`" 2>&1`""
        # Before any wait: touched later, ExitCode reads back EMPTY and this
        # probe reports "no windows" over a complete answer sitting in $out.
        # See test\win32\lib\ExitCodeAudit.ps1.
        $null = $p.Handle
        if (-not $p.WaitForExit($TimeoutSec * 1000)) {
            Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue
            return @{ Json = ''; Why = "+list hung past ${TimeoutSec}s" }
        }
        $t = if (Test-Path $out) { Get-Content $out -Raw } else { '' }
        if ($p.ExitCode -eq 0 -and $t -match '"windows"') { return @{ Json = $t; Why = '' } }
        $first = ($t -split "`r?`n" | Where-Object { $_.Trim() } | Select-Object -First 1)
        return @{ Json = ''; Why = "exit=$($p.ExitCode) out='$first'" }
    } catch {
        return @{ Json = ''; Why = "probe threw: $($_.Exception.Message)" }
    } finally {
        Remove-Item $out -Force -ErrorAction SilentlyContinue
    }
}

# --------------------------------------------------------------------------
# Graceful stop (user, 2026-08-23: "stop the task queue after the current one
# is complete and merged").
#
# The loop has no off switch. Closing the window does not stop it - the
# watchdog re-enters whenever the lock's heartbeat goes stale while open tasks
# remain, which is exactly what a closed window looks like. Killing the
# watchdog too stops it, but by amputation: it interrupts whatever turn is
# mid-build, leaves a claimed task in-progress and a dirty tree, and there is
# no record anywhere of why the loop went quiet.
#
# So the stop is a REQUEST, honoured at a turn boundary. A flag file says "no
# new turns"; the current turn runs to completion - build, test, commit, push -
# and the NEXT `claim` refuses. Three readers must agree or the loop comes
# back: `go-loop-exec.ps1 claim` (exit 4), `go-loop-watchdog.ps1` (skip the
# tick), and `go-loop-health.ps1` (report stopped, not down - otherwise the
# 2-hourly supervisor check reads a deliberate stop as a failure and revives
# it, which is the bug this is meant to prevent).
#
# The flag is a file and not a lock field on purpose: it must outlive the lock,
# survive the owner's death, and be greppable by a human who finds the loop
# quiet and wants to know why.
# --------------------------------------------------------------------------

function Get-LoopStopPath {
    # -Path wins over -Repo. Every other piece of loop state the acceptance
    # harness touches (LockPath, StatePath, TaskDir) is overridable, and this
    # one has to be too: the harness runs the watchdog against the REAL repo
    # with fixture paths for everything else, so a repo-derived stop file makes
    # every watchdog arm fail whenever a stop happens to be pending. That is
    # not a hypothetical - it is how this parameter got written.
    param([string]$Repo, [string]$Path)
    if ($Path) { return $Path }
    if (-not $Repo) { throw 'Get-LoopStopPath needs -Repo or -Path.' }
    Join-Path (Join-Path $Repo 'temp') 'go-loop.stop.json'
}

function Get-LoopStop {
    # Returns the stop request object, or $null when the loop is free to run.
    # NEVER throws: every caller is on the loop's critical path, and a stop
    # check that can fail is a stop check that can wedge the loop.
    param([string]$Repo, [string]$Path)
    $path = Get-LoopStopPath -Repo $Repo -Path $Path
    if (-not (Test-Path -LiteralPath $path)) { return $null }
    try {
        $raw = Get-Content -LiteralPath $path -Raw -ErrorAction Stop
        if (-not $raw -or -not $raw.Trim()) {
            # An empty or half-written file still means somebody asked to stop.
            # Honour it: the failure mode of a false stop is a quiet loop the
            # user can resume in one command; of a missed stop, a loop that
            # keeps taking tasks after being told not to.
            return [pscustomobject]@{ requested_at = ''; requested_by = 'unknown'; reason = '(stop file present but empty)' }
        }
        return ($raw | ConvertFrom-Json -ErrorAction Stop)
    } catch {
        return [pscustomobject]@{ requested_at = ''; requested_by = 'unknown'; reason = "(stop file unreadable: $($_.Exception.Message))" }
    }
}

function Set-LoopStop {
    param(
        [string]$Repo,
        [string]$Path,
        [string]$Reason = '',
        [string]$By = ''
    )
    if (-not $By) { $By = "$env:USERNAME@$env:COMPUTERNAME" }
    $path = Get-LoopStopPath -Repo $Repo -Path $Path
    $dir = Split-Path -Parent $path
    if ($dir -and -not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    $obj = [ordered]@{
        requested_at = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
        requested_by = $By
        reason       = $Reason
    }
    # -Encoding utf8 explicitly: Set-Content defaults to the ANSI codepage here
    # and this file is read back by ConvertFrom-Json.
    ($obj | ConvertTo-Json) | Set-Content -LiteralPath $path -Encoding utf8
    return $path
}

function Clear-LoopStop {
    param([string]$Repo, [string]$Path)
    $path = Get-LoopStopPath -Repo $Repo -Path $Path
    if (Test-Path -LiteralPath $path) { Remove-Item -LiteralPath $path -Force; return $true }
    return $false
}
