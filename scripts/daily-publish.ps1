# The end-of-day Windows publish (tracker T1220).
#
# THE PROBLEM. Decision D85 (2026-08-31) settled who owns the user's terminal:
# "the terminal should only ever run something that was actually published".
# T1218 then removed the morning swap that used to push repo bits straight into
# the installed app. That was the right call and it came with a promise: the
# loop PUBLISHES at the end of a day's work, so today's fixes still reach the
# user today, through the ordinary in-app updater. Without this script that
# promise is a sentence in a task file: the work lands on the branch and sits
# there until somebody types a publish command by hand.
#
# THE TRIGGER is the same shape as the retired morning refresh's, moved to the
# other end of the day: a real signal (the loop's task-boundary push) rather
# than a clock alone, at most once per local day, with a durable watermark. A
# clock alone would fire into whatever half-finished tree happened to be checked
# out; a task-boundary push is the loop saying "this commit is good". The hour
# is the EVENING (17:00 local by default) rather than the morning, because the
# point is that a fix which landed today ships today - a morning publish would
# always be shipping yesterday.
#
# AND A CATCH-UP RULE, because the evening hour assumes a workday this loop does
# not have (T1292). On 2026-09-02 the loop's last push was at 14:28 and it then
# stalled: 17:00 never arrived while anything was running, so the day published
# nothing and said nothing. A wall-clock gate inside a process with no schedule
# is a coin flip. So a publish is ALSO due at the first task-boundary push once
# -StaleHours (24 by default) have passed since the last one, whatever the hour.
# The evening rule still shapes a normal day; the catch-up rule is what makes
# "work ships within a day" true rather than aspirational, and it is what fires
# on the morning after a day that died early.
#
# WHAT IT DOES, once a day: run scripts\publish-windows-tag.ps1, which puts the
# win-v<Version> tag on HEAD and pushes it to origin. The Release (Windows)
# workflow then builds the MSI + portable ZIP on ubuntu-latest and creates the
# release. The installed terminal's update check scans for the newest win-v tag,
# so that release IS the delivery.
#
# WHY A TAG PUSH AND NOT A LOCAL BUILD (T1292). Until 2026-09-03 this ran
# scripts\publish-windows-release.ps1, which packages the MSI with wixl inside
# the msitools Docker image. wixl does not run on Windows, so that path requires
# Docker Desktop - and Docker Desktop is deliberately kept down on this box (its
# WSL2 backend once took 28 GB and buried the machine), which is exactly why
# every script here says starting it is the user's call. The result was a
# publish that asked every evening for a precondition it was structurally
# forbidden to satisfy: it wrote a polite SKIP into a temp log and shipped
# nothing, for three days, while nineteen tasks closed. A step whose failure mode
# is "nothing happens" is the worst kind, so the dependency is gone rather than
# excused. The old path itself was retired in T1328: a release has exactly one
# definition, the tag build in .github/workflows/release-windows.yml, and there
# is no on-box packaging route left to drift from it.
#
# AND AN ON-DEMAND RULE, because one publish per day strands everything that
# lands after it (T1294). On 2026-09-03 the day's release went out at 09:28, the
# fix for the installer bug the user had just reported landed at 11:01, and the
# 18:19 run answered `NOT DUE: already published today` - so the user downloaded
# the same broken installer a second time and reported the same bug again, with
# 24 commits sitting behind that date. The daily cadence is the FLOOR (work ships
# at least once a day), not the CEILING. So a turn that lands something somebody
# is waiting for records a request:
#
#   powershell -NoProfile -File scripts\daily-publish.ps1 -Request ^
#       -Reason "T1291: the installer dies silently on a same-version install"
#
# which publishes nothing itself - the next task-boundary run, seconds later in
# the loop and after the commit is pushed, sees it and publishes despite the
# date. The noise guard survives intact, because an ordinary turn files no
# request and still gets exactly one release a day. A request with nothing behind
# it (HEAD is already the published commit) is cleared rather than honoured, so
# "ship it" can never mint an empty release.
#
# AND A SIZE RULE, because both of those requests are keyed on somebody having
# reported something (T1588). A busy morning with no report behind it banked 37
# commits behind a release that had already gone out. So a gap of
# -StrandedThreshold commits behind a PUBLISHED release files the same request
# itself, reason `stranded threshold: ...`, and the next lines treat it exactly
# like a hand-filed one. Still not publish-per-commit: the threshold is half a
# working day.
#
# AND A PARITY RULE (T3170). When the Mac seat publishes vX.Y.Z and no
# win-vX.Y.Z exists, fork-ci's release-parity job is red on every push until a
# Windows release catches up. So that state files the same kind of request,
# reason `mac release vX.Y.Z has no win-vX.Y.Z`, and the version scheme below
# publishes vX.Y.Z itself. Only after a release that LANDED: a tag in flight or
# a failed day belongs to the rules that already own it. -NoMacReleaseRequest
# turns it off.
#
# WHAT IT NEVER DOES: touch the installed app. See scripts\install-ownership.ps1
# and decision D85. Publishing is the only delivery path this repo has.
#
# SKIPS ARE NOT FAILURES. What a publish needs that this loop cannot arrange is
# now down to one thing: HEAD must already be on the remote (it always is, since
# the commit guard pushes). A missing precondition is a SKIP with the
# reason named in the log, the watermark is NOT consumed (so a later push the
# same day can still publish), and the loop carries on. The one thing that must
# never happen is a publish attempt stalling the turn.
#
# A SKIP IS ALSO NOT INVISIBLE ANY MORE. `publish=` on
# scripts\go-loop-health.ps1 reads the watermark and reports ok / due /
# stale-<n>d / failed / never, and degrades the run when nothing has shipped for
# a day. That is the same shape as `digest=` (T1223) and it exists for the same
# reason: the three-day outage had to be noticed by the user.
#
# HOW THE CALLER USES IT (go.md step 6.5):
#
#   powershell -NoProfile -File scripts\daily-publish.ps1
#
#   exit 0  -> not due, or skipped with a named reason. Finish the turn.
#   exit 10 -> published (tag printed). Finish the turn.
#   exit 1  -> it was due and the publish failed. Nothing was released; finish
#              the turn normally so a bad publish cannot stall the loop.
#
# And two calls that publish nothing at all:
#
#   -Request -Reason "<why>"  record that work is waiting; the next run ships it.
#   -Status                   what shipped, and every commit that has landed
#                             since - the digest's stranded-work line.
#
# VERSION SCHEME (the thing this script decides, so nobody has to remember it).
# A Windows release is `win-v<X.Y.Z>`; the Mac releases are `v<X.Y.Z>` in the
# same repo. The daily publish takes the Mac line as its base and walks the
# PATCH:
#
#   base = the newest vX.Y.Z Mac release tag
#   if there is no win-v release at or above `base` -> publish base itself
#   otherwise -> publish the newest win-v version with its patch + 1
#
# So a Mac v1.37.0 is followed by win-v1.37.0, then win-v1.37.1, win-v1.37.2 ...
# one per publishing day, until the next Mac release pulls the base up again.
# The consequences that matter: the version the user sees says which Mac line
# their Windows build corresponds to; the daily walk never squats on a Mac minor
# the Mac seat has not released yet; MSI upgrade ordering stays monotonic; and
# the chosen version can never collide with an existing release, because it is
# derived from the set of releases that exist. `publish-windows-tag.ps1`
# refuses an existing tag as a second line of defence.
#
# WATERMARK. %LOCALAPPDATA%\ghoztty\daily-publish, one JSON object recording the
# local date, the instant, the tag, the commit and the outcome of the last
# publish. The date is what the due decision reads; the instant is what the
# catch-up rule measures; the rest is what the morning digest and the health
# line read to answer "is what I am running the work I read about yesterday?". A
# plain yyyy-MM-dd line is still accepted, so an older watermark is not a reason
# to publish twice, and a watermark with no `at` falls back to its date at the
# cutoff hour.
#
# THE TAG IS NOT THE RELEASE, so the watermark records `tagged` and the NEXT run
# confirms it. CI builds for ten minutes after the push, and a run that goes red
# leaves a tag with no release behind it - which used to be indistinguishable
# from a successful publish. Every invocation re-checks a `tagged` watermark
# against `gh release view` and rewrites it to `published` or `failed`, so the
# health line tells the truth about what actually shipped rather than about what
# was attempted.
#
# AND A FAILED ATTEMPT DOES NOT CONSUME THE DAY (T1369). Knowing an attempt
# failed was worth nothing while the DUE calculation still read only the date:
# on 2026-09-05 win-v1.36.13 was tagged, its Release (Windows) run died on
# T1364's wixl sequencing bug, the fix landed an hour later on the same branch,
# and every run for the rest of the day answered `already published today` over
# a day that had shipped nothing at all. So a watermark whose outcome is
# `failed` (or `attempting`, which is a run that died mid-publish) is NOT a
# publish, and the next task-boundary push publishes the branch as it now
# stands. Two bounds keep that from becoming a tag per push on a branch that is
# simply red: the head must have MOVED since the attempt that did not land - a
# retry over the same tree would fail the same way - and a day may make at most
# -MaxAttemptsPerDay attempts. The failed tag is left where it is; the retry
# walks to the next patch, because a tag naming a commit is not a lie, it is
# just a build nobody could make.
#
# AND A HOLD (2027-01-01). Releases need the user's approval, and a note in a
# continuation prompt did not enforce that: the loop ran step 6.5 out of habit
# and tagged win-v1.60.24. While <WatermarkPath>-hold exists, a due publish is a
# SKIP (exit 0) that stamps nothing and keeps any request. -Force does not pass
# it. -Approved passes it for one run and leaves it in place; only a session the
# user has just told to publish may use that.
#
# Acceptance: test\win32\daily-publish.ps1
[CmdletBinding(PositionalBinding = $false)]
param(
    # Resolved in the body: the worktree this copy lives in (T1984). The literal
    # 'D:\git\ghoztty' it used to default to made lane B's step 6.5 publish lane
    # A's checkout.
    [string]$Repo,
    [string]$WatermarkPath = (Join-Path $env:LOCALAPPDATA 'ghoztty\daily-publish'),
    # Local hour on/after which a task-boundary push counts as "end of the day's
    # work". 17, so the day's fixes are published while the day is still today.
    [int]$HourLocal = 17,
    # The catch-up rule: however early in the day it is, a publish is due once
    # this many hours have passed since the last one. 24, so a day whose loop
    # stalled before the evening ships its work the next morning instead of
    # never. 0 disables it and restores the pure evening gate.
    [int]$StaleHours = 24,
    # T1369. How many publish ATTEMPTS a single local day may make. A day's first
    # attempt failing is the normal case this exists for (the tag is cut, CI
    # cannot build it, and the fix is usually already on the branch); a branch
    # that is red all afternoon must not mint a tag per push, so the retry is
    # bounded by this and by the head having moved. 1 restores the pre-T1369
    # "one attempt consumes the day" behaviour.
    [int]$MaxAttemptsPerDay = 3,
    # T1588. How many commits may pile up behind a PUBLISHED release before the
    # gap itself files a publish request, the way a user report does (T1315).
    # 30, because the loop lands roughly 50 commits on a working day - each task
    # is a work commit plus its tracker close - so 30 is about half a day's work,
    # or fifteen finished tasks nobody can install. A normal day stays under it
    # and still cuts one release; a heavy day crosses it once, around midday,
    # and cuts a second instead of banking the morning until the evening (on
    # 2026-09-25 the gap had reached 37 by 13:00). Lower and the user is offered
    # an update every couple of hours; higher and it only ever fires on the days
    # the evening publish would have caught anyway. 0 disables it.
    [int]$StrandedThreshold = 30,
    # T3170. Turns off the rule that files a request when a Mac vX.Y.Z release
    # has no win-vX.Y.Z. For a harness section whose subject is something else
    # and must not depend on what the live repo's release lines say today.
    [switch]$NoMacReleaseRequest,
    # Test seam (T3170): a file of release tags, one per line, that stands in for
    # `gh release list` plus the local tags - for both the Mac-release rule and
    # the version chosen. Empty = ask gh and git.
    [string]$ReleaseTagsFile = '',
    # Test seam. Empty = now.
    [string]$Now = '',
    # Decide and print, change nothing, publish nothing.
    [switch]$Check,
    # Ignore the watermark (still stamps it). For a deliberate second publish.
    [switch]$Force,
    # The user has approved THIS release, in their own words: pass the hold once.
    [switch]$Approved,
    # Test seam: go as far as the publish and report what WOULD have run.
    [switch]$NoPublish,
    # Passed through to the publish script (everything but the release itself).
    # Still stamps, so a dry run consumes the day deliberately.
    [switch]$DryRun,
    # Test seam: behave as if HEAD were not on the remote, so the one live SKIP
    # a publish has left (T1328) can be exercised without an unpushed commit.
    [switch]$AssumeUnpushed,
    # Test seam: -1 (default) measures how far HEAD is behind its upstream; 0 or
    # more stands in for that count, so a harness run from a checkout that is
    # behind still exercises the decider (and the behind SKIP can be proven).
    [int]$AssumeBehind = -1,
    # Empty = publish-windows-tag.ps1. There is no on-box packaging mode any
    # more (T1328): -Local and publish-windows-release.ps1 were retired so that
    # a release has exactly one definition, the CI tag build.
    [string]$PublishScript = '',
    # T1294. Record that work is WAITING on a publish, and stop. Nothing is
    # published by this call: the next task-boundary run (go.md step 6.5, which
    # in the loop is seconds later, after the commit has been pushed) sees the
    # request and publishes even though the day already has a release.
    [switch]$Request,
    # Why the request was made - a task id and a sentence. It is what the log,
    # the health line and the morning digest quote.
    [string]$Reason = '',
    # T1689. The commit that carries the work being waited on. Empty = HEAD.
    # A user-report close passes the fix's own sha, so a release that already
    # contains it reads the request as satisfied instead of cutting another
    # release over the tracker commits that landed after it.
    [string]$AtCommit = '',
    # Where a pending request lives. Defaults beside the watermark.
    [string]$RequestPath = '',
    # Report what shipped and what has landed since, and change nothing. This is
    # what the digest's "what is stranded" line reads.
    [switch]$Status,
    # T1312. Skip the second-opinion scanner readback that runs once, when a
    # tagged release is confirmed real. It is advisory either way; this is for a
    # run that must not touch the network beyond gh.
    [switch]$NoScanCheck,
    # T1076. Skip the readback of the release's MSI and ZIP that runs beside the
    # scan. Advisory either way; this is for a run that must not download.
    [switch]$NoAssetCheck,
    # T1451. The record of manual pre-release checks (the IME checklist needs a
    # box this loop does not have). Empty = the repo's
    # docs\design\windows-parity-manual-checks.json. What it says is OWED is
    # named in the publish log and in -Status; it never blocks a publish.
    [string]$ManualChecksPath = '',
    # T1726. Where this run's log lines go. Empty = $env:GHOZTTY_DAILY_PUBLISH_LOG,
    # else - when -WatermarkPath or -RequestPath points at a fixture - a file
    # beside that fixture, else the real %TEMP%\ghoztty-daily-publish.log. Every
    # harness that drives this script passes a fixture watermark or request
    # path, and before this they all appended to the real log: a postmortem read
    # 'REQUESTED: T1: the installer dies silently' and 'REQUEST FAILED ...
    # gate-negatives-*\not-a-dir\req' as the loop's own history.
    [string]$LogPath = ''
)

$ErrorActionPreference = 'Continue'

# ---- the decisions, pure -------------------------------------------------
#
# Separated from every side effect so the acceptance test can drive each arm
# without a clock, a watermark file, Docker, GitHub, or a ten-minute build.

function Test-DailyPublishDue {
    param(
        [Parameter(Mandatory)][datetime]$Now,
        # The watermark's date, or '' / $null when there is no watermark.
        [string]$LastDate = '',
        # The watermark's instant, for the catch-up rule. Empty falls back to
        # LastDate at the cutoff hour, which is when an old-format watermark's
        # publish would have happened.
        [string]$LastAt = '',
        [int]$HourLocal = 17,
        [int]$StaleHours = 24,
        # T1294: a pending "somebody is waiting on this" request, and the two
        # commits that say whether honouring it would ship anything at all.
        [string]$RequestReason = '',
        [string]$HeadCommit = '',
        [string]$LastCommit = '',
        # T1369: what the day's last attempt actually came to, so a `failed` one
        # does not read as a day that shipped. '' for an old-format watermark,
        # which is treated as landed - a watermark that predates the outcome
        # field cannot be re-litigated, and guessing "failed" there would
        # re-publish every historical day.
        [string]$LastResult = '',
        [string]$LastTag = '',
        # How many attempts this day has already made, and the cap.
        [int]$Attempts = 0,
        [int]$MaxAttemptsPerDay = 3,
        [switch]$Requested,
        # T1689: the last PUBLISHED release already contains the commit the
        # request was filed at. The caller decides it (git ancestry); this
        # function only acts on it.
        [switch]$RequestSatisfied,
        [string]$RequestCommit = '',
        [switch]$Force
    )
    $today = $Now.ToString('yyyy-MM-dd')
    $last = if ($LastDate) { $LastDate.Trim() } else { '' }
    function Verdict([bool]$due, [string]$why, [bool]$clear = $false) {
        return [pscustomobject]@{ Due = $due; Today = $today; Why = $why; ClearRequest = $clear }
    }
    if ($Force) {
        return Verdict $true "forced (last=$(if ($last) { $last } else { 'never' }))"
    }
    # T1294, and it is ordered ABOVE the one-per-day rule deliberately: that rule
    # is what stranded the fix, so the request is the one thing allowed through
    # it. Everything below is unchanged for a turn that filed no request.
    if ($Requested -or $RequestReason) {
        $why = if ($RequestReason) { $RequestReason } else { '(no reason recorded)' }
        if ($HeadCommit -and $LastCommit -and $HeadCommit -eq $LastCommit) {
            return Verdict $false "a publish was requested ($why) but nothing has landed since $LastCommit - clearing the request rather than minting an empty release" $true
        }
        # T1689: on 2026-09-20 a user-report close filed its request twelve
        # seconds AFTER the release that carried the fix had gone out, and the
        # next boundary would have tagged a release over two tracker commits.
        # Head has moved, but not past anything anybody was waiting on.
        if ($RequestSatisfied) {
            $rel = if ($LastTag) { $LastTag } else { "the release at $LastCommit" }
            $at = if ($RequestCommit) { " at $RequestCommit" } else { '' }
            return Verdict $false "a publish was requested ($why)$at but $rel already carries it - clearing the request as satisfied rather than minting a release with nothing waiting in it" $true
        }
        return Verdict $true "requested: $why"
    }
    # Ordered before the hour check on purpose: one publish per local day is the
    # invariant BOTH rules below sit under, so neither can double-publish.
    if ($last -eq $today) {
        # T1369, and it is the ONE hole in the one-per-day rule that is not a
        # request: a day whose attempt did not become a release has not
        # published, and reading only the date made those two states identical.
        # On 2026-09-05 win-v1.36.13 was tagged, its build failed, the fix
        # landed an hour later, and every run for the rest of the day answered
        # "already published today" over a day that had shipped nothing.
        $unlanded = @('failed', 'attempting')
        if ($unlanded -contains $LastResult) {
            $what = if ($LastTag) { "today's publish ($LastTag)" } else { "today's publish" }
            if ($HeadCommit -and $LastCommit -and $HeadCommit -eq $LastCommit) {
                return Verdict $false "$what did not land, but nothing has landed since $LastCommit - a retry would build the same tree, so fix the build first"
            }
            if ($MaxAttemptsPerDay -gt 0 -and $Attempts -ge $MaxAttemptsPerDay) {
                return Verdict $false "$what did not land and $Attempts attempt(s) have already been made today (cap $MaxAttemptsPerDay) - a branch this red needs a person, not another tag"
            }
            return Verdict $true ("retry: $what did not land and the head has moved since " +
                "$(if ($LastCommit) { $LastCommit } else { 'it' }) - publishing the branch as it now stands (attempt $($Attempts + 1) of $MaxAttemptsPerDay today)")
        }
        return Verdict $false "already published today ($today) - if work is waiting on a release, record it with -Request -Reason '<why>'"
    }
    if ($Now.Hour -lt $HourLocal) {
        # The evening rule has not fired. The catch-up rule (T1292) is what keeps
        # a day that stalled before 17:00 from shipping nothing at all: measure
        # from the last publish, not from the clock.
        if ($StaleHours -le 0) {
            return Verdict $false "before ${HourLocal}:00 local (it is $($Now.ToString('HH:mm'))) - the day's work is not done yet"
        }
        $lastInstant = $null
        if ($LastAt) { try { $lastInstant = [datetime]::Parse($LastAt) } catch { $lastInstant = $null } }
        if ($null -eq $lastInstant -and $last -match '^\d{4}-\d{2}-\d{2}$') {
            try { $lastInstant = ([datetime]::ParseExact($last, 'yyyy-MM-dd', $null)).AddHours($HourLocal) } catch { $lastInstant = $null }
        }
        if ($null -eq $lastInstant) {
            return Verdict $true "nothing has ever been published - not waiting for ${HourLocal}:00 to ship the first one"
        }
        $hours = ($Now - $lastInstant).TotalHours
        if ($hours -ge $StaleHours) {
            return Verdict $true "catch-up: $([math]::Round($hours))h since the last publish ($last) and it is only $($Now.ToString('HH:mm')) - a day that stalled before ${HourLocal}:00 still ships"
        }
        return Verdict $false "before ${HourLocal}:00 local (it is $($Now.ToString('HH:mm'))) - the day's work is not done yet, and the last publish was only $([math]::Round($hours))h ago"
    }
    # A watermark from the FUTURE is not a reason to refuse forever (a clock
    # change, a restored profile). It is also not today, so it does not block.
    return Verdict $true "first task-boundary push at/after ${HourLocal}:00 today (last publish: $(if ($last) { $last } else { 'never' }))"
}

# T1588: whether the size of the gap is itself a reason to publish. Every other
# early publish is keyed on somebody having REPORTED a problem (-Request by hand,
# or the request a user-report close files); nothing was keyed on how much work
# was sitting behind the release, which reached 37 commits one morning. When this
# says File, the caller writes an ordinary request, so everything downstream -
# honouring it, consuming the watermark, clearing it - is the request path that
# already exists, not a second one.
function Test-StrandedThreshold {
    param(
        # Commits since the last publish's commit; -1 when it cannot be measured.
        [int]$Count = -1,
        [int]$Threshold = 30,
        # The watermark's outcome and tag.
        [string]$LastResult = '',
        [string]$LastTag = '',
        # A request already standing needs no second one.
        [switch]$RequestPending
    )
    function Answer([bool]$file, [string]$why) { return [pscustomobject]@{ File = $file; Reason = $why } }
    if ($Threshold -le 0) { return Answer $false 'stranded threshold disabled' }
    if ($RequestPending) { return Answer $false 'a publish request is already pending' }
    # Only a release that EXISTS strands anything. `tagged` is still building on
    # CI - a second tag on top of it would race the first - and `failed` /
    # `attempting` are owned by the T1369 retry rule, which already publishes on
    # the next push that moved the head.
    if ($LastResult -ne 'published') {
        return Answer $false "the last publish is '$(if ($LastResult) { $LastResult } else { 'unknown' })', not published - the other rules own that state"
    }
    if ($Count -lt 0) { return Answer $false 'the stranded count could not be measured' }
    if ($Count -lt $Threshold) { return Answer $false "$Count commit(s) stranded, under the threshold of $Threshold" }
    return Answer $true "stranded threshold: $Count commits have landed since $(if ($LastTag) { $LastTag } else { 'the last release' }) (threshold $Threshold)"
}

# T3170: whether a Mac release with no Windows half is itself a reason to
# publish. fork-ci's release-parity job (scripts\check-release-parity.ps1) goes
# red the moment the Mac seat publishes vX.Y.Z before win-vX.Y.Z exists, and
# every validate on every lane then reads CI RED until a turn notices. It
# happened twice in a day (v1.55.0 -> T3140, v1.55.1 -> T3162), each cleared by a
# hand-typed -Request. The version scheme below already answers "publish base
# itself" in that state; nothing made the publish HAPPEN until the evening. Same
# shape as the stranded threshold: when this says File, the caller writes an
# ordinary request and the request path does the rest.
function Test-MacReleaseAhead {
    param(
        # Bare release tags in either family, as Resolve-DailyPublishVersion takes.
        [string[]]$Tags = @(),
        # The watermark's outcome: only a release that LANDED may be followed by
        # another tag. `tagged`/`attempting` are still in flight (a second tag
        # would race them) and `failed` is the T1369 retry rule's, whose
        # per-day cap a request would otherwise bypass on a branch that is red.
        [string]$LastResult = '',
        [switch]$RequestPending,
        [switch]$Disabled
    )
    function Answer([bool]$file, [string]$why) { return [pscustomobject]@{ File = $file; Reason = $why } }
    if ($Disabled) { return Answer $false 'mac release rule disabled' }
    if ($RequestPending) { return Answer $false 'a publish request is already pending' }
    function ToVer([string]$text) {
        if ($text -notmatch '^(\d+)\.(\d+)\.(\d+)$') { return $null }
        return [version]"$($Matches[1]).$($Matches[2]).$($Matches[3])"
    }
    $mac = $null; $win = $null
    foreach ($t in $Tags) {
        if ($null -eq $t) { continue }
        $t = "$t".Trim()
        if ($t -like 'win-v*') { $v = ToVer ($t.Substring(5)); if ($v -and ($null -eq $win -or $v -gt $win)) { $win = $v } }
        elseif ($t -like 'v*') { $v = ToVer ($t.Substring(1)); if ($v -and ($null -eq $mac -or $v -gt $mac)) { $mac = $v } }
    }
    if ($null -eq $mac) { return Answer $false 'no vX.Y.Z Mac release found' }
    if ($null -ne $win -and $win -ge $mac) { return Answer $false "the Windows line (win-v$win) is level with or ahead of the Mac line (v$mac)" }
    if ($LastResult -ne 'published') {
        return Answer $false "mac release v$mac has no win-v$mac, but the last publish is '$(if ($LastResult) { $LastResult } else { 'unknown' })', not published - the other rules own that state"
    }
    return Answer $true "mac release v$mac has no win-v$mac (newest Windows release: $(if ($win) { "win-v$win" } else { 'none' }))"
}

# The version scheme, from the set of release tags that exist. See the header.
# Accepts bare tags in either form ('v1.34.0', 'win-v1.36.0'); anything else is
# ignored, so a `gh release list` line or a stray tag cannot skew the answer.
function Resolve-DailyPublishVersion {
    param([string[]]$Tags = @())

    function ToVer([string]$text) {
        if ($text -notmatch '^(\d+)\.(\d+)\.(\d+)$') { return $null }
        return [pscustomobject]@{
            Major = [int]$Matches[1]; Minor = [int]$Matches[2]; Patch = [int]$Matches[3]
            Text  = $text
        }
    }
    function Cmp($a, $b) {
        if ($a.Major -ne $b.Major) { return $a.Major - $b.Major }
        if ($a.Minor -ne $b.Minor) { return $a.Minor - $b.Minor }
        return $a.Patch - $b.Patch
    }
    function Newest($list) {
        $best = $null
        foreach ($v in $list) { if ($null -eq $best -or (Cmp $v $best) -gt 0) { $best = $v } }
        return $best
    }

    $mac = @(); $win = @()
    foreach ($t in $Tags) {
        if ($null -eq $t) { continue }
        $t = $t.Trim()
        if ($t -like 'win-v*') { $v = ToVer ($t.Substring(5)); if ($v) { $win += $v } }
        elseif ($t -like 'v*') { $v = ToVer ($t.Substring(1)); if ($v) { $mac += $v } }
    }
    $macNewest = Newest $mac
    $winNewest = Newest $win

    if ($null -eq $macNewest -and $null -eq $winNewest) {
        return [pscustomobject]@{ Version = ''; Why = 'no vX.Y.Z or win-vX.Y.Z release tag found - pass -Version to publish-windows-tag.ps1 by hand' }
    }
    if ($null -eq $winNewest) {
        return [pscustomobject]@{ Version = $macNewest.Text; Why = "first Windows release for the Mac line v$($macNewest.Text)" }
    }
    if ($null -ne $macNewest -and (Cmp $macNewest $winNewest) -gt 0) {
        return [pscustomobject]@{ Version = $macNewest.Text; Why = "the Mac line moved to v$($macNewest.Text) (newest Windows release is win-v$($winNewest.Text))" }
    }
    $next = "$($winNewest.Major).$($winNewest.Minor).$($winNewest.Patch + 1)"
    return [pscustomobject]@{ Version = $next; Why = "daily patch walk on win-v$($winNewest.Text)" }
}

# What a publish needs before it is worth starting. That is one thing, and it is
# one the loop arranges for itself: the commit being released must already be on
# the remote, because CI builds the tag. Docker and gh were preconditions of the
# retired on-box packaging path (T1328) - keeping them in the set is what made
# this script structurally unable to ship (T1292), so they are gone with it.
function Test-PublishPreconditions {
    param(
        [bool]$HeadPushed
    )
    $missing = @()
    if (-not $HeadPushed) { $missing += 'HEAD is not on any remote branch - the release tag must point at a pushed commit' }
    return [pscustomobject]@{
        Ok     = ($missing.Count -eq 0)
        Reason = ($missing -join '; ')
    }
}

# Read a watermark that may be this script's JSON or the older single date line.
function Read-PublishWatermark {
    param([string]$Text = '')
    $empty = [pscustomobject]@{ Date = ''; At = ''; Tag = ''; Commit = ''; Result = ''; Attempts = 0 }
    if (-not $Text) { return $empty }
    $t = $Text.Trim()
    if ($t.StartsWith('{')) {
        try {
            $o = $t | ConvertFrom-Json
            # `attempts` arrived with T1369. A watermark written before it counts
            # as one attempt, which is what it was.
            $n = 0
            if ($null -ne $o.attempts) { try { $n = [int]$o.attempts } catch { $n = 0 } }
            if ($n -le 0 -and $o.date) { $n = 1 }
            return [pscustomobject]@{
                Date     = [string]$o.date
                At       = [string]$o.at
                Tag      = [string]$o.tag
                Commit   = [string]$o.commit
                Result   = [string]$o.result
                Attempts = $n
            }
        } catch { return $empty }
    }
    $first = ($t -split "`n")[0].Trim()
    if ($first -match '^\d{4}-\d{2}-\d{2}$') { return [pscustomobject]@{ Date = $first; At = ''; Tag = ''; Commit = ''; Result = ''; Attempts = 1 } }
    return $empty
}

# T1968. Which attempt the publish about to be stamped is. The count bounds
# RETRIES of a publish that did not land (-MaxAttemptsPerDay), so it only
# carries forward from a same-day attempt that is still unlanded (`failed`, or
# `attempting` from a run that died). Anything else before it - a release that
# landed, or a tag CI has not answered yet - starts a fresh chain at 1. Before
# this it counted every publish of the day, so four honoured requests read
# 'attempt 4 of 3' and the day's FIRST failure would have been refused its retry.
function Get-PublishAttemptNumber {
    param(
        [string]$Today,
        [string]$LastDate = '',
        [string]$LastResult = '',
        [int]$LastAttempts = 0
    )
    if (-not $LastDate -or $LastDate.Trim() -ne $Today) { return 1 }
    if (@('failed', 'attempting') -contains $LastResult) { return ([Math]::Max(0, $LastAttempts) + 1) }
    return 1
}

# A pending publish request (T1294). Same tolerance as the watermark reader: a
# file that is unreadable, truncated or not JSON reads as "no request", because
# the failure mode of believing garbage here is an unwanted release.
function Read-PublishRequest {
    param([string]$Text = '')
    $empty = [pscustomobject]@{ Requested = $false; At = ''; Reason = ''; Commit = '' }
    if (-not $Text) { return $empty }
    $t = $Text.Trim()
    if (-not $t) { return $empty }
    if ($t.StartsWith('{')) {
        try {
            $o = $t | ConvertFrom-Json
            return [pscustomobject]@{
                Requested = $true
                At        = [string]$o.at
                Reason    = [string]$o.reason
                Commit    = [string]$o.commit
            }
        } catch { return $empty }
    }
    # A bare line is a reason somebody echoed in by hand. Honour it.
    return [pscustomobject]@{ Requested = $true; At = ''; Reason = ($t -split "`n")[0].Trim(); Commit = '' }
}

# T1726: which file this run logs to. Pure, so the acceptance test scores it.
function Resolve-DailyPublishLog {
    param([string]$LogPath, [string]$EnvLog, $Bound, [string]$WatermarkPath,
        [string]$RequestPath, [string]$TempDir)
    if ($LogPath) { return $LogPath }
    if ($EnvLog) { return $EnvLog }
    # A fixture watermark or request is somebody testing this script: its log
    # belongs beside the fixture, never in the box's real supervision log.
    if ($Bound -and $Bound.ContainsKey('WatermarkPath') -and $WatermarkPath) { return ($WatermarkPath + '.log') }
    if ($Bound -and $Bound.ContainsKey('RequestPath') -and $RequestPath) { return ($RequestPath + '.log') }
    return (Join-Path $TempDir 'ghoztty-daily-publish.log')
}

# Dot-sourced by the acceptance test for the functions above; running it that
# way must publish nothing.
if ($env:GHOZTTY_DAILY_PUBLISH_DOTSOURCE -eq '1') { return }

# ---- side effects --------------------------------------------------------

if (-not $PublishScript) {
    $PublishScript = Join-Path $PSScriptRoot 'publish-windows-tag.ps1'
}

$log = Resolve-DailyPublishLog -LogPath $LogPath -EnvLog ([string]$env:GHOZTTY_DAILY_PUBLISH_LOG) `
    -Bound $PSBoundParameters -WatermarkPath $WatermarkPath -RequestPath $RequestPath -TempDir $env:TEMP
function Log($m) {
    $line = "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss') $m"
    # A fixture log can sit under a path a negative control made unwritable on
    # purpose (gate-negatives' not-a-dir); the console line still carries it.
    try { $line | Add-Content -LiteralPath $log -ErrorAction Stop } catch { }
    Write-Host $line
}

# Probe natives that talk on stderr without letting PS 5.1 turn their stderr
# into a terminating error.
function Invoke-Probe([scriptblock]$block) {
    $prev = $ErrorActionPreference
    $ErrorActionPreference = 'SilentlyContinue'
    try { & $block *> $null } finally { $ErrorActionPreference = $prev }
    return $LASTEXITCODE
}

# Rewrite an existing watermark with a new outcome, keeping everything else it
# recorded. Used by the confirmation pass above: the day, the tag and the commit
# are history, only the verdict moves.
function Write-Confirmed-Watermark {
    param([string]$Path, $Mark, [string]$Result)
    try {
        $json = [ordered]@{
            date     = $Mark.Date
            at       = $Mark.At
            tag      = $Mark.Tag
            commit   = $Mark.Commit
            result   = $Result
            attempts = [int]$Mark.Attempts
        } | ConvertTo-Json -Compress
        [IO.File]::WriteAllText($Path, "$json`n", (New-Object Text.UTF8Encoding($false)))
    } catch {
        Log "WARNING: could not update the watermark $Path ($($_.Exception.Message))"
    }
}

if (-not $Repo) { $Repo = Split-Path -Parent $PSScriptRoot }
Set-Location $Repo
# Assert-LoopLaneOwnsDelivery (T1984). Functions only.
. (Join-Path $PSScriptRoot 'lib\LoopLane.ps1')
# Get-ManualCheckLines (T1451). Functions only.
. (Join-Path $PSScriptRoot 'lib\ManualChecks.ps1')
if (-not $ManualChecksPath) { $ManualChecksPath = Get-ManualCheckDefaultPath $Repo }

# The manual checks a release line still owes (T1451), one log line each. Named
# at the two moments a person reads this log - a release being cut, and -Status
# (the morning digest's source) - and never a refusal: the check needs a box
# this loop does not have, so all it can do is be impossible to miss.
function Write-ManualCheckLog([string]$Version) {
    foreach ($l in (Get-ManualCheckLines -Runs @(Read-ManualCheckFile $ManualChecksPath) -Version $Version)) { Log $l }
}

if (-not $RequestPath) { $RequestPath = "$WatermarkPath-request" }
function Read-RequestFile {
    return Read-PublishRequest -Text $(
        if (Test-Path -LiteralPath $RequestPath) { try { [IO.File]::ReadAllText($RequestPath) } catch { '' } } else { '' }
    )
}
$holdPath = "$WatermarkPath-hold"
function Clear-Request([string]$why) {
    if (Test-Path -LiteralPath $RequestPath) {
        try { Remove-Item -LiteralPath $RequestPath -Force } catch { Log "WARNING: could not clear the publish request $RequestPath ($($_.Exception.Message))" }
        if ($why) { Log $why }
    }
}

# What has landed since the release the user can actually install (T1294). The
# number the health line reports and the list the morning digest names, so a
# stranded fix is a thing somebody reads rather than a thing somebody hits.
#
# An object, not the bare array (T1588): a returned array unrolls, so an EMPTY
# list arrived as $null and read as "unknown" - a gap of zero reported as
# unmeasurable - and a one-line list arrived as a string. Known=$false is the
# only "unknown"; Lines is always an array.
# A request the script files for itself (the stranded threshold, a Mac release
# with no Windows half). Under -Check it is decided out loud and never written.
function Write-RequestFile([string]$Reason, [string]$Commit, [string]$What) {
    if ($Check) { return }
    try {
        $dir = Split-Path -Parent $RequestPath
        if ($dir -and -not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
        $json = [ordered]@{
            at     = $nowDt.ToString('yyyy-MM-ddTHH:mm:ssK')
            reason = $Reason
            commit = $Commit
        } | ConvertTo-Json -Compress
        [IO.File]::WriteAllText($RequestPath, "$json`n", (New-Object Text.UTF8Encoding($false)))
    } catch {
        Log "WARNING: could not write the $What request $RequestPath ($($_.Exception.Message))"
    }
}

# The release tags that exist, both families. gh is the authority (that is where
# a collision would live); local tags are unioned in so a missing fetch cannot
# make the version walk restart at an already-published number, and so a tag
# this box pushed that CI is still building counts as the Windows half. Asked
# once per run and reused. -ReleaseTagsFile replaces both sources (T3170).
$script:releaseTagsCache = $null
function Get-ReleaseTags {
    if ($null -ne $script:releaseTagsCache) { return $script:releaseTagsCache }
    $tags = @()
    if ($ReleaseTagsFile) {
        if (Test-Path -LiteralPath $ReleaseTagsFile) {
            $tags = @(Get-Content -LiteralPath $ReleaseTagsFile | ForEach-Object { "$_".Trim() } | Where-Object { $_ })
        }
    } else {
        $ghOut = & gh release list --repo dzearing/ghoztty --limit 100 2>$null
        if ($LASTEXITCODE -eq 0) {
            foreach ($line in @($ghOut)) {
                foreach ($field in ("$line" -split "`t")) {
                    $f = $field.Trim()
                    if ($f -match '^(win-)?v\d+\.\d+\.\d+$') { $tags += $f }
                }
            }
        }
        $tags += @(git tag --list 'v[0-9]*.[0-9]*.[0-9]*')
        $tags += @(git tag --list 'win-v[0-9]*.[0-9]*.[0-9]*')
    }
    $script:releaseTagsCache = $tags
    return $tags
}

function Get-StrandedCommits([string]$SinceCommit) {
    $unknown = [pscustomobject]@{ Known = $false; Lines = @() }
    if (-not $SinceCommit) { return $unknown }
    $ok = (Invoke-Probe { git cat-file -e "$SinceCommit^{commit}" }) -eq 0
    if (-not $ok) { return $unknown }
    $lines = @(& git log --oneline "$SinceCommit..HEAD" 2>$null)
    if ($LASTEXITCODE -ne 0) { return $unknown }
    return [pscustomobject]@{ Known = $true; Lines = @($lines | Where-Object { $_ }) }
}

# NOT `$now`: PowerShell variable names are case-insensitive, so that is the
# [string]$Now parameter, and assigning a DateTime to it converts straight back
# to a string. Every consumer that wanted a real DateTime then had to be lucky.
$nowDt = if ($Now) { [datetime]::Parse($Now) } else { Get-Date }
$mark = Read-PublishWatermark -Text $(
    if (Test-Path -LiteralPath $WatermarkPath) { try { [IO.File]::ReadAllText($WatermarkPath) } catch { '' } } else { '' }
)
$headHash = ''
try { $headHash = (& git rev-parse --short HEAD 2>$null).Trim() } catch { $headHash = '' }

# -Request records that work is waiting and stops. It deliberately does NOT
# publish here: the request is honoured by the next task-boundary run, which in
# the loop is step 6.5 seconds later, AFTER the commit guard has pushed - so the
# tag can never land on a commit the remote has not got.
if ($Request) {
    $reasonText = if ($Reason) { $Reason.Trim() } else { '' }
    if (-not $reasonText) {
        Log 'REQUEST REFUSED: -Request needs -Reason "<who is waiting, and for what>" - an unexplained release is noise'
        exit 1
    }
    $reqCommit = $headHash
    if ($AtCommit) {
        # Only a commit this checkout can resolve is recorded; anything else
        # falls back to HEAD, which can only make the request MORE likely to
        # publish - the safe direction for somebody who is waiting.
        $resolved = ''
        try { $resolved = "$(& git rev-parse --short --verify --quiet "$($AtCommit.Trim())^{commit}" 2>$null)".Trim() } catch { $resolved = '' }
        if ($resolved) { $reqCommit = $resolved }
        else { Log "NOTE: -AtCommit '$AtCommit' does not resolve here; recording the request at HEAD ($headHash)" }
    }
    try {
        $dir = Split-Path -Parent $RequestPath
        if ($dir -and -not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
        $json = [ordered]@{
            at     = $nowDt.ToString('yyyy-MM-ddTHH:mm:ssK')
            reason = $reasonText
            commit = $reqCommit
        } | ConvertTo-Json -Compress
        [IO.File]::WriteAllText($RequestPath, "$json`n", (New-Object Text.UTF8Encoding($false)))
    } catch {
        Log "REQUEST FAILED: could not write $RequestPath ($($_.Exception.Message))"
        exit 1
    }
    Log "REQUESTED: $reasonText - the next task-boundary publish ships it, whatever the day's watermark says."
    exit 0
}

if ($Status) {
    $req = Read-RequestFile
    Log "LAST PUBLISH: $(if ($mark.Date) { "$($mark.Date) $($mark.Tag) $($mark.Commit) ($($mark.Result), attempt $($mark.Attempts) of $MaxAttemptsPerDay that day)" } else { 'never' })"
    $stranded = Get-StrandedCommits $mark.Commit
    $strandedLines = @($stranded.Lines)
    if (-not $stranded.Known) {
        Log 'STRANDED: unknown (no published commit on this box to measure from)'
    } elseif ($strandedLines.Count -eq 0) {
        Log 'STRANDED: none - the release carries everything on this branch'
    } else {
        Log "STRANDED: $($strandedLines.Count) commit(s) have landed since $($mark.Tag) and are not in any release:"
        foreach ($line in $strandedLines) { Log "  $line" }
    }
    if (Test-Path -LiteralPath $holdPath) { Log "HELD: releases wait for the user's approval ($holdPath)" }
    if ($req.Requested) { Log "REQUEST PENDING: $($req.Reason) (recorded $($req.At))" }
    if ($mark.Tag) { Write-ManualCheckLog $mark.Tag }
    exit 0
}

# Lane A alone publishes (T1984). -Request and -Status above stay open to every
# lane - a request is box-wide, so lane B's user-report closes still reach the
# next release, which lane A's step 6.5 cuts. Everything from here on can tag,
# push or rewrite the watermark, so a second lane stops here, as a SKIP: exit 0,
# because step 6.5 must never stall a turn.
if (-not (Assert-LoopLaneOwnsDelivery -Repo $Repo -What 'publish')) {
    Log 'SKIP: this lane does not publish; lane a ships whatever lands on the branch, including this lane''s pushes'
    exit 0
}

# Confirm a tag from an earlier run actually became a release before deciding
# anything else. A pushed tag is a promise CI keeps ten minutes later, or does
# not: without this, a red release run reads exactly like a good publish for the
# rest of the day and the health line says `ok` about a release that does not
# exist. Cheap, and only when there is something to confirm.
if ($mark.Result -eq 'tagged' -and $mark.Tag) {
    $seen = (Invoke-Probe { gh release view $mark.Tag --repo dzearing/ghoztty --json tagName })
    if ($seen -eq 0) {
        $mark.Result = 'published'
        Write-Confirmed-Watermark -Path $WatermarkPath -Mark $mark -Result 'published'
        Log "CONFIRMED $($mark.Tag) is published."

        # And ask somebody other than Defender whether it is clean (T1312).
        # Every malware verdict this project has had came from one engine on one
        # machine; T1293 turns on whether that was a false positive, and the
        # answer decides between a website note and pulling the release. Once
        # per release, here, because this is the one place that knows a release
        # just became real. ADVISORY: the verdict is logged, never fatal -- a
        # scanner the box cannot reach must not be able to stall the loop.
        if (-not $NoScanCheck) {
            $scan = Join-Path $PSScriptRoot 'verify-release-clean.ps1'
            # Not -Quiet: the DETECTED branch quotes what came back, and a
            # verdict with the engines stripped out of it is the one thing that
            # arm must never log.
            $scanOut = & powershell -NoProfile -ExecutionPolicy Bypass -File $scan `
                -Tag $mark.Tag 2>&1
            switch ($LASTEXITCODE) {
                0 { Log "SCAN CLEAN: no engine flagged any asset of $($mark.Tag)." }
                2 { Log "SCAN UNKNOWN: $($mark.Tag) has assets no scanner has ever seen - that is not a clean verdict." }
                3 { Log "SCAN DETECTED: engines flagged assets of $($mark.Tag). $(($scanOut | Out-String).Trim())" }
                4 { Log "SCAN NOT ASKED: no second-opinion scanner available (no API key or no network)." }
                default { Log "SCAN ERROR: the scanner check could not run for $($mark.Tag)." }
            }
        }

        # And read back what GitHub is now SERVING (T1076): everything before
        # this proved what was built and copied locally, never the download
        # itself, so a broken asset was only found by whoever downloaded it.
        # Same shape as the scan: once per release, here, ADVISORY.
        if (-not $NoAssetCheck) {
            $readback = Join-Path $PSScriptRoot 'verify-release-assets.ps1'
            $assetOut = & powershell -NoProfile -ExecutionPolicy Bypass -File $readback `
                -Tag $mark.Tag 2>&1
            switch ($LASTEXITCODE) {
                0 { Log "ASSETS OK: $($mark.Tag)'s MSI and portable ZIP read back as one working build." }
                3 { Log "ASSETS BROKEN: $($mark.Tag) is serving a broken download. $((@($assetOut) | Where-Object { "$_" -match '^\s+- ' } | ForEach-Object { "$_".Trim() }) -join ' ')" }
                4 { Log "ASSETS NOT ASKED: could not fetch $($mark.Tag)'s assets back from GitHub." }
                default { Log "ASSETS ERROR: the asset readback could not run for $($mark.Tag)." }
            }
        }
    } elseif ((Invoke-Probe { gh auth status }) -eq 0) {
        # gh works and still cannot see the release. Give CI an hour before
        # calling it dead: the tag is normally pushed minutes before this runs.
        $tagAge = 999.0
        if ($mark.At) { try { $tagAge = ((Get-Date) - [datetime]::Parse($mark.At)).TotalHours } catch { } }
        if ($tagAge -ge 1) {
            $mark.Result = 'failed'
            Write-Confirmed-Watermark -Path $WatermarkPath -Mark $mark -Result 'failed'
            Log "PUBLISH DID NOT LAND: $($mark.Tag) was pushed $([math]::Round($tagAge))h ago and there is still no release. Check the Release (Windows) run for that tag."
        }
    }
}

$req = Read-RequestFile

# T1588: a gap this big files its own request, before the due decision reads the
# request, so the publish it triggers is the ordinary requested publish and says
# in the log that the threshold is what fired it. Under -Check the request is
# decided out loud and held in memory only - a check writes nothing.
if (-not $req.Requested) {
    $strandedNow = Get-StrandedCommits $mark.Commit
    $strandedNowLines = @($strandedNow.Lines)
    $t = Test-StrandedThreshold -Count $(if (-not $strandedNow.Known) { -1 } else { $strandedNowLines.Count }) `
        -Threshold $StrandedThreshold -LastResult $mark.Result -LastTag $mark.Tag
    if ($t.File) {
        Write-RequestFile -Reason $t.Reason -Commit $headHash -What 'threshold'
        Log "REQUESTED: $($t.Reason)"
        $req = [pscustomobject]@{ Requested = $true; At = $nowDt.ToString('yyyy-MM-ddTHH:mm:ssK'); Reason = $t.Reason; Commit = $headHash }
    }
}

# T3170: a Mac release with no Windows half files its own request, the same way
# and in the same place as the threshold above, so fork-ci's release-parity job
# is red for one task boundary rather than until somebody notices.
if (-not $req.Requested -and -not $NoMacReleaseRequest) {
    $m = Test-MacReleaseAhead -Tags (Get-ReleaseTags) -LastResult $mark.Result
    if ($m.File) {
        Write-RequestFile -Reason $m.Reason -Commit $headHash -What 'mac-release'
        Log "REQUESTED: $($m.Reason)"
        $req = [pscustomobject]@{ Requested = $true; At = $nowDt.ToString('yyyy-MM-ddTHH:mm:ssK'); Reason = $m.Reason; Commit = $headHash }
    } elseif ($m.Reason -match '^mac release') {
        # A gap the rule is deliberately leaving to another one is still worth a
        # line: it is the state fork-ci is red about.
        Log "NOTE: $($m.Reason)"
    }
}

# A checkout behind its upstream judges "nothing has landed" against a stale
# HEAD (2026-10-29: the controller's checkout had not pulled lane B's T2442 push,
# read HEAD == the watermark, and CLEARED the user-waiting request). Behind means
# this is the wrong place to decide anything: keep the request, say so, stop. No
# upstream (a test repo) or a failed fetch reads as not behind.
if ($AssumeBehind -ge 0) {
    $behind = $AssumeBehind
} else {
    $behind = 0
    try {
        & git fetch -q 2>$null | Out-Null
        $n = (& git rev-list --count 'HEAD..@{u}' 2>$null)
        if ($LASTEXITCODE -eq 0 -and "$n".Trim() -match '^\d+$') { $behind = [int]"$n".Trim() }
    } catch { $behind = 0 }
}
if ($behind -gt 0) {
    Log "SKIP: this checkout is $behind commit(s) behind its upstream - pull first; any publish request is kept"
    exit 0
}

# T1689: a request whose commit the last PUBLISHED release already contains has
# been honoured, whatever has landed since. Only `published` counts: a tag still
# building (`tagged`) can yet fail, and a failed one shipped nothing, so either
# keeps the request. A request with no commit (typed by hand) is never satisfied
# this way - it publishes, which is the safe direction.
$reqSatisfied = $false
if ($req.Requested -and $req.Commit -and $mark.Commit -and $mark.Result -eq 'published') {
    try {
        & git merge-base --is-ancestor $req.Commit $mark.Commit 2>$null | Out-Null
        $reqSatisfied = ($LASTEXITCODE -eq 0)
    } catch { $reqSatisfied = $false }
}

$d = Test-DailyPublishDue -Now $nowDt -LastDate $mark.Date -LastAt $mark.At `
    -HourLocal $HourLocal -StaleHours $StaleHours `
    -Requested:$req.Requested -RequestReason $req.Reason -HeadCommit $headHash -LastCommit $mark.Commit `
    -RequestSatisfied:$reqSatisfied -RequestCommit $req.Commit `
    -LastResult $mark.Result -LastTag $mark.Tag -Attempts $mark.Attempts -MaxAttemptsPerDay $MaxAttemptsPerDay `
    -Force:$Force
if (-not $d.Due) {
    if ($d.ClearRequest -and -not $Check) { Clear-Request '' }
    Log "NOT DUE: $($d.Why)"
    exit 0
}

if (-not $Approved -and (Test-Path -LiteralPath $holdPath)) {
    Log "SKIP: HELD - due ($($d.Why)) but releases wait for the user's approval ($holdPath). Nothing tagged, the request is kept. Finish the turn; do not pass -Approved unless the user has just said to publish."
    exit 0
}

# Preconditions BEFORE the watermark. A skip must not consume the day: a push
# an hour later should still get the work published tonight.
$headPushed = $false
try { $headPushed = [bool](@(git branch -r --contains HEAD 2>$null).Count) } catch { $headPushed = $false }
if ($AssumeUnpushed) { $headPushed = $false }

$pre = Test-PublishPreconditions -HeadPushed $headPushed
if (-not $pre.Ok) {
    Log "SKIP: due ($($d.Why)) but $($pre.Reason). Nothing published; the watermark is untouched, so a later push today can still publish."
    exit 0
}

# The version, from the releases that exist (Get-ReleaseTags says where from).
$v =Resolve-DailyPublishVersion -Tags (Get-ReleaseTags)
if (-not $v.Version) {
    Log "SKIP: due ($($d.Why)) but $($v.Why)"
    exit 0
}
$hash = (git rev-parse --short HEAD).Trim()
Log "DUE: $($d.Why); publishing win-v$($v.Version) at $hash ($($v.Why))"
Write-ManualCheckLog $v.Version

if ($Check) {
    Log 'CHECK ONLY: not stamping, not publishing'
    exit 10
}

# Stamp before the publish, the way the morning refresh did: a publish that
# fails and re-fires on every task-boundary push would spend the rest of the
# evening running ten-minute ReleaseFast builds. A SKIP above never gets here,
# so an absent precondition costs nothing.
#
# The count is what bounds that now (T1369) rather than the date alone: a day
# may attempt up to -MaxAttemptsPerDay times, and only while the head has moved
# since the attempt that did not land. The number carries across the unlanded
# attempts of one day and restarts with the date or with any publish that
# landed (T1968).
$attemptNo = Get-PublishAttemptNumber -Today $d.Today -LastDate $mark.Date -LastResult $mark.Result -LastAttempts $mark.Attempts
function Stamp([string]$result, [string]$tag) {
    try {
        $dir = Split-Path -Parent $WatermarkPath
        if ($dir -and -not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
        $json = [ordered]@{
            date     = $d.Today
            at       = $nowDt.ToString('yyyy-MM-ddTHH:mm:ssK')
            tag      = $tag
            commit   = $hash
            result   = $result
            attempts = $attemptNo
        } | ConvertTo-Json -Compress
        [IO.File]::WriteAllText($WatermarkPath, "$json`n", (New-Object Text.UTF8Encoding($false)))
        return $true
    } catch {
        Log "WARNING: could not stamp the watermark $WatermarkPath ($($_.Exception.Message))"
        return $false
    }
}

if (-not (Stamp 'attempting' "win-v$($v.Version)")) {
    Log 'refusing to publish, because an unstamped publish would re-fire on the next push'
    exit 1
}

# The request is consumed by the ATTEMPT, not by the success - same rule as the
# watermark, and for the same reason: a request that survived a failed publish
# would re-fire a ten-minute release run on every push for the rest of the day.
# A SKIP returns above this line, so an absent precondition still leaves the
# request standing for the next push.
Clear-Request "request honoured by win-v$($v.Version); cleared"

if ($NoPublish) {
    Log "NO-PUBLISH: would have run $PublishScript -Version $($v.Version)"
    Stamp 'no-publish' "win-v$($v.Version)" | Out-Null
    exit 10
}

if (-not (Test-Path -LiteralPath $PublishScript -PathType Leaf)) {
    Log "PUBLISH FAILED: $PublishScript not found"
    Stamp 'failed' "win-v$($v.Version)" | Out-Null
    exit 1
}

Log "running $PublishScript -Version $($v.Version)$(if ($DryRun) { ' -DryRun' })"
# Write-Host lines are captured (6>&1) so the release-notes verdict (T1444) can
# go into the publish log: a release that shipped without notes of its own has
# to say so in the place a skipped publish names its reason.
$pubOut = if ($DryRun) { & $PublishScript -Version $v.Version -DryRun 6>&1 2>&1 } else { & $PublishScript -Version $v.Version 6>&1 2>&1 }
$code = $LASTEXITCODE
foreach ($l in @($pubOut)) {
    $s = "$l"
    if ($s -match '^NOTES ') { Log $s } else { Write-Host $s }
}

if ($code -eq 0) {
    # The publisher commits the release notes before it tags (T1444), so the
    # tagged commit can be one past the HEAD this run started from. Record the
    # one that was tagged, or the stranded count would carry the notes commit.
    # Read from the publisher's own report rather than HEAD: a notes commit
    # whose push failed is HEAD and is NOT what the tag went on.
    foreach ($l in @($pubOut)) {
        if ("$l" -match '^== pushed win-v\S+ \(([0-9a-f]{7,})\)') { $hash = $Matches[1] }
    }
    # 'tagged' rather than 'published' in tag mode: the release exists once CI
    # finishes, and the confirmation pass at the top of the next run is what
    # turns this into 'published' or 'failed'. Claiming 'published' here is the
    # exact lie this task existed to remove.
    $result = if ($DryRun) { 'dry-run' } else { 'tagged' }
    Stamp $result "win-v$($v.Version)" | Out-Null
    if ($result -eq 'tagged') {
        Log "TAGGED win-v$($v.Version) ($hash). Release (Windows) builds it; the next run confirms the release exists."
    } else {
        Log "PUBLISHED win-v$($v.Version) ($hash). The installed terminal offers it at its next update check."
    }
    exit 10
}

Stamp 'failed' "win-v$($v.Version)" | Out-Null
Log "PUBLISH FAILED (exit $code): nothing was released. Finish the turn normally; the next publishing day tries again."
exit 1
