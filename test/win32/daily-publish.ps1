# The end-of-day publish decides correctly, and refuses to publish when it
# cannot (T1220).
#
# WHAT THIS GUARDS. Since decision D85 the ONLY way this repo's work reaches the
# user's terminal is a published win-v release, and `scripts\daily-publish.ps1`
# is what makes that happen without anybody typing a command. Three things about
# it are silent when they rot:
#
#   - the DUE decision. Too eager and the loop spends its evening running
#     ten-minute ReleaseFast builds; too shy and the day's fixes never ship, and
#     the only symptom is a user who says "still broken" about a fix that landed
#     yesterday - which is exactly the failure T525 was filed for.
#   - the VERSION scheme. A version that collides with an existing release
#     fails loudly, but a version that quietly walks the wrong axis (squatting
#     on a Mac minor the Mac seat has not released) shows up weeks later.
#   - the SKIP paths. Docker down and `gh` unauthenticated must be skips with a
#     named reason that leave the watermark alone, never failures that stall the
#     turn and never silent no-ops.
#
# The old `morning-refresh.ps1` had a harness that covered exactly these three
# shapes for the swap it drove; it was retired with the swap (T1218). This is
# what covers the publish that replaced it.
#
# Sections:
#
#   A  the due decision, all arms, with no clock and no watermark file.
#   B  the version scheme, over injected release-tag sets.
#   C  the preconditions, each one named in the reason when it is missing.
#   D  the watermark reader: this script's JSON, the older bare date, garbage.
#   E  live -Check: decides out loud, stamps nothing, publishes nothing.
#   F  live SKIP paths: Docker down does not stop a publish (the whole of
#      T1292), an unpushed HEAD is a skip with the reason named, exit 0,
#      watermark untouched, publish script never invoked - and the retired
#      on-box packaging path (-Local, T1328) cannot be reached at all.
#   G  live -NoPublish: stamps the day and reports the tag it would publish.
#   H  a real publish run stamps `tagged`, not `published`: CI has not built the
#      tag yet, and claiming otherwise is what hid a three-day outage.
#   I  the tag publisher's refusals (bad version, a version already tagged) and
#      its dry-run happy path.
#   J  the on-demand request (T1294): it gets through the one-per-day rule, and
#      nothing else does.
#   K  the request reader, including the shapes that must NOT read as a request.
#   L  the 2026-09-03 shape end to end: publish at T, fix at T+90m, shipped the
#      same day - and the ordinary cadence unchanged around it.
#   M  -Status: what shipped, and what has landed since.
#   P  the stranded threshold (T1588), both sides of it, pure.
#   Q  the stranded threshold end to end: under it nothing moves; at it the
#      request is filed and honoured through the ordinary request path.
#   X  a Mac release with no Windows half (T3170), every arm, pure.
#   Y  the same end to end over a fixture tag list: a newer Mac release files
#      the request and publishes that version; level lines file nothing.
#   U  manual pre-release checks (T1451): an owed check is named in the publish
#      log and in -Status, never stops a publish, and a recorded pass clears it.
#
# Hermetic: a sandbox watermark under %TEMP%, a fake `docker`/`gh` on PATH, and
# a sentinel publish script that records if it was ever run. No Docker, no
# network, no build, nothing published.
#
#   powershell -NoProfile -File test\win32\daily-publish.ps1
#   powershell -NoProfile -File test\win32\daily-publish.ps1 -NegativeControl
param(
    [string]$Repo = 'D:\git\ghoztty',
    # Score every assertion inverted: the proof this harness can go red.
    [switch]$NegativeControl
)

$ErrorActionPreference = 'Continue'
. (Join-Path $PSScriptRoot 'lib\TestScore.ps1')
$script:failures = 0
$script:passes = 0

function Assert($name, $cond) {
    if ($NegativeControl) { $cond = -not $cond }
    if ($cond) { "  PASS $name"; $script:passes++ } else { "  FAIL $name"; $script:failures++ }
}
function AssertEq($name, $expected, $actual) {
    Assert "$name (expected '$expected', got '$actual')" ($expected -eq $actual)
}
function AssertMatch($name, $pattern, $text) {
    Assert "$name (pattern '$pattern')" ([bool]($text -match $pattern))
}

$publishDecider = Join-Path $Repo 'scripts\daily-publish.ps1'
if (-not (Test-Path -LiteralPath $publishDecider -PathType Leaf)) {
    "FATAL: missing $publishDecider - the end-of-day publish this harness guards is gone"
    "1 FAILURE(S)"
    exit 1
}

$env:GHOZTTY_DAILY_PUBLISH_DOTSOURCE = '1'
# Dot-sourcing runs the script's param block in THIS scope, so its `$Repo`
# (empty by default since T1984: the script resolves it from where it lives)
# would overwrite this harness's. Keep ours across the load.
$harnessRepo = $Repo
try { . $publishDecider } finally {
    Remove-Item Env:\GHOZTTY_DAILY_PUBLISH_DOTSOURCE -ErrorAction SilentlyContinue
    $Repo = $harnessRepo
}

# ---- A. the due decision -------------------------------------------------
"== A. due decision =="
$evening = [datetime]'2026-09-01T18:30:00'
$morning = [datetime]'2026-09-01T09:00:00'

# The catch-up rule (T1292) reads the last publish's INSTANT, so an ordinary
# morning push - yesterday evening's publish still recent - is the arm that has
# to stay quiet.
$a1 = Test-DailyPublishDue -Now $morning -LastDate '2026-08-31' -LastAt '2026-08-31T18:00:00' -HourLocal 17
Assert 'A1 a push before the cutoff hour is not due' (-not $a1.Due)
AssertMatch 'A1 and says why' 'the day''s work is not done yet' $a1.Why

$a2 = Test-DailyPublishDue -Now $evening -LastDate '' -HourLocal 17
Assert 'A2 the first push after the cutoff, never published, is due' $a2.Due
AssertEq 'A2 today is the local date' '2026-09-01' $a2.Today

$a3 = Test-DailyPublishDue -Now $evening -LastDate '2026-09-01' -HourLocal 17
Assert 'A3 a second push the same evening is not due' (-not $a3.Due)
AssertMatch 'A3 and says so' 'already published today' $a3.Why

$a4 = Test-DailyPublishDue -Now $evening -LastDate '2026-08-31' -HourLocal 17
Assert 'A4 yesterday''s watermark does not block today' $a4.Due

$a5 = Test-DailyPublishDue -Now $morning -LastDate '2026-08-20' -HourLocal 17 -Force
Assert 'A5 -Force overrides both the hour and the watermark' $a5.Due

$a6 = Test-DailyPublishDue -Now $evening -LastDate '2027-01-01' -HourLocal 17
Assert 'A6 a watermark from the future does not wedge the publish forever' $a6.Due

$a7 = Test-DailyPublishDue -Now ([datetime]'2026-09-01T17:00:00') -LastDate '' -HourLocal 17
Assert 'A7 the cutoff hour itself counts as due' $a7.Due

# ---- A8..A12. the catch-up rule (T1292) ----------------------------------
#
# 2026-09-02: the loop's last push was 14:28 and it then stalled, so 17:00 never
# arrived while anything was running and the day shipped nothing - silently. The
# evening hour assumes a workday this loop does not have. These arms are the
# rule that makes "work ships within a day" true rather than aspirational, and
# the FIRST one is the case that used to be missed.
$a8 = Test-DailyPublishDue -Now $morning -LastDate '2026-08-30' -LastAt '2026-08-30T18:00:00' -HourLocal 17
Assert 'A8 a morning push after a day that stalled before 17:00 IS due' $a8.Due
AssertMatch 'A8 and says it is catching up' 'catch-up' $a8.Why

$a9 = Test-DailyPublishDue -Now $morning -LastDate '' -HourLocal 17
Assert 'A9 nothing ever published does not wait for the evening' $a9.Due
AssertMatch 'A9 and says so' 'nothing has ever been published' $a9.Why

$a10 = Test-DailyPublishDue -Now $morning -LastDate '2026-09-01' -LastAt '2026-09-01T02:00:00' -HourLocal 17
Assert 'A10 the one-per-day rule still wins over the catch-up rule' (-not $a10.Due)
AssertMatch 'A10 and says which' 'already published today' $a10.Why

# An old bare-date watermark has no instant; the fallback is that date at the
# cutoff hour, so it ages into the catch-up rule the same way.
$a11 = Test-DailyPublishDue -Now $morning -LastDate '2026-08-25' -HourLocal 17
Assert 'A11 a bare-date watermark still ages into a catch-up publish' $a11.Due

$a12 = Test-DailyPublishDue -Now $morning -LastDate '2026-08-25' -HourLocal 17 -StaleHours 0
Assert 'A12 -StaleHours 0 restores the pure evening gate' (-not $a12.Due)

# ---- N. a failed attempt does not consume the day (T1369) ----------------
#
# The 2026-09-05 shape: win-v1.36.13 was tagged at 09:27, its Release (Windows)
# run died, the fix for it landed an hour later on the same branch, and the day
# answered `already published today` until midnight over a day that had shipped
# nothing at all.
"== N. a failed attempt does not consume the day (T1369) =="
$tagged = [datetime]'2026-09-05T09:27:00'
$fixIn = [datetime]'2026-09-05T11:01:00'

$n1 = Test-DailyPublishDue -Now $fixIn -LastDate '2026-09-05' -LastAt '2026-09-05T09:27:00' -HourLocal 17 `
    -LastResult 'failed' -LastTag 'win-v1.36.13' -Attempts 1 `
    -HeadCommit 'ef67291' -LastCommit 'd234ae0'
Assert 'N1 a day whose publish FAILED is due again once the head has moved' $n1.Due
AssertMatch 'N1 and says it is a retry' 'retry' $n1.Why
AssertMatch 'N1 naming the tag that did not land' 'win-v1\.36\.13' $n1.Why

# The bound that keeps a red branch from minting a tag per push.
$n2 = Test-DailyPublishDue -Now $fixIn -LastDate '2026-09-05' -LastAt '2026-09-05T09:27:00' -HourLocal 17 `
    -LastResult 'failed' -LastTag 'win-v1.36.13' -Attempts 1 `
    -HeadCommit 'd234ae0' -LastCommit 'd234ae0'
Assert 'N2 an unmoved head is not a retry - the same tree fails the same way' (-not $n2.Due)
AssertMatch 'N2 and says why' 'nothing has landed since' $n2.Why

$n3 = Test-DailyPublishDue -Now $fixIn -LastDate '2026-09-05' -LastAt '2026-09-05T09:27:00' -HourLocal 17 `
    -LastResult 'failed' -LastTag 'win-v1.36.15' -Attempts 3 -MaxAttemptsPerDay 3 `
    -HeadCommit 'ef67291' -LastCommit 'd234ae0'
Assert 'N3 the daily cap stops a branch that is simply red' (-not $n3.Due)
AssertMatch 'N3 and names the cap' 'cap 3' $n3.Why

# A publish that landed is untouched by any of this.
$n4 = Test-DailyPublishDue -Now $fixIn -LastDate '2026-09-05' -LastAt '2026-09-05T09:27:00' -HourLocal 17 `
    -LastResult 'published' -Attempts 1 -HeadCommit 'ef67291' -LastCommit 'd234ae0'
Assert 'N4 a published day is still one-a-day' (-not $n4.Due)
AssertMatch 'N4 and reads as it always did' 'already published today' $n4.Why

# `tagged` is a promise CI has not answered yet, NOT a failure: retrying it
# would cut a second tag while the first one is still building.
$n5 = Test-DailyPublishDue -Now $tagged.AddMinutes(4) -LastDate '2026-09-05' -LastAt '2026-09-05T09:27:00' -HourLocal 17 `
    -LastResult 'tagged' -Attempts 1 -HeadCommit 'ef67291' -LastCommit 'd234ae0'
Assert 'N5 a tag still building is not retried' (-not $n5.Due)

# A run that died between the stamp and the publish left `attempting`, which is
# a day that shipped nothing just as much as `failed` is.
$n6 = Test-DailyPublishDue -Now $fixIn -LastDate '2026-09-05' -LastAt '2026-09-05T09:27:00' -HourLocal 17 `
    -LastResult 'attempting' -Attempts 1 -HeadCommit 'ef67291' -LastCommit 'd234ae0'
Assert 'N6 a crashed attempt is retried too' $n6.Due

# And the retry does not wait for the evening: the failure is already today's.
$n7 = Test-DailyPublishDue -Now ([datetime]'2026-09-05T09:40:00') -LastDate '2026-09-05' -LastAt '2026-09-05T08:00:00' `
    -HourLocal 17 -LastResult 'failed' -Attempts 1 -HeadCommit 'ef67291' -LastCommit 'd234ae0'
Assert 'N7 a morning retry does not wait for 17:00' $n7.Due

# An old-format watermark records no outcome. It must read as a day that
# published, or every historical day would re-publish.
$n8 = Test-DailyPublishDue -Now $fixIn -LastDate '2026-09-05' -HourLocal 17 `
    -LastResult '' -HeadCommit 'ef67291' -LastCommit 'd234ae0'
Assert 'N8 an outcome-less watermark is not treated as a failure' (-not $n8.Due)

# -MaxAttemptsPerDay 1 restores the pre-T1369 behaviour exactly.
$n9 = Test-DailyPublishDue -Now $fixIn -LastDate '2026-09-05' -LastAt '2026-09-05T09:27:00' -HourLocal 17 `
    -LastResult 'failed' -Attempts 1 -MaxAttemptsPerDay 1 -HeadCommit 'ef67291' -LastCommit 'd234ae0'
Assert 'N9 -MaxAttemptsPerDay 1 restores one-attempt-consumes-the-day' (-not $n9.Due)

# T1968: the count is of RETRIES. Only an unlanded same-day attempt carries it.
AssertEq 'N10 a new day starts at attempt 1' 1 (Get-PublishAttemptNumber -Today '2026-09-06' -LastDate '2026-09-05' -LastResult 'failed' -LastAttempts 2)
AssertEq 'N11 a retry after a failure is the next attempt' 2 (Get-PublishAttemptNumber -Today '2026-09-05' -LastDate '2026-09-05' -LastResult 'failed' -LastAttempts 1)
AssertEq 'N12 a retry after a crashed attempt is the next attempt' 3 (Get-PublishAttemptNumber -Today '2026-09-05' -LastDate '2026-09-05' -LastResult 'attempting' -LastAttempts 2)
AssertEq 'N13 a publish after a LANDED release starts a fresh chain' 1 (Get-PublishAttemptNumber -Today '2026-09-05' -LastDate '2026-09-05' -LastResult 'published' -LastAttempts 4)
AssertEq 'N14 a publish after a tag still building starts a fresh chain' 1 (Get-PublishAttemptNumber -Today '2026-09-05' -LastDate '2026-09-05' -LastResult 'tagged' -LastAttempts 3)
AssertEq 'N15 no watermark at all is attempt 1' 1 (Get-PublishAttemptNumber -Today '2026-09-05')

# ---- B. the version scheme ----------------------------------------------
"== B. version scheme =="
$b1 = Resolve-DailyPublishVersion -Tags @()
AssertEq 'B1 no tags at all yields no version' '' $b1.Version
AssertMatch 'B1 and names what to do instead' 'by hand' $b1.Why

$b2 = Resolve-DailyPublishVersion -Tags @('v1.34.0', 'v1.33.0')
AssertEq 'B2 a Mac line with no Windows release publishes that line' '1.34.0' $b2.Version

$b3 = Resolve-DailyPublishVersion -Tags @('v1.34.0', 'win-v1.34.0')
AssertEq 'B3 a Windows release already on the Mac line walks the patch' '1.34.1' $b3.Version

$b4 = Resolve-DailyPublishVersion -Tags @('v1.34.0', 'win-v1.34.0', 'win-v1.34.1', 'win-v1.34.2')
AssertEq 'B4 the walk continues from the NEWEST Windows release' '1.34.3' $b4.Version

$b5 = Resolve-DailyPublishVersion -Tags @('v1.37.0', 'win-v1.36.3')
AssertEq 'B5 a new Mac release pulls the base up instead of walking' '1.37.0' $b5.Version
AssertMatch 'B5 and says why' 'Mac line moved' $b5.Why

$b6 = Resolve-DailyPublishVersion -Tags @('v1.34.0', 'win-v1.36.0')
AssertEq 'B6 Windows ahead of the Mac line keeps walking its own patch' '1.36.1' $b6.Version

$b7 = Resolve-DailyPublishVersion -Tags @('v1.34.0', 'win-v1.34.0', 'nightly', 'v1.2', 'win-v', '', $null, 'v1.9.0-dev')
AssertEq 'B7 non-release tags are ignored rather than skewing the walk' '1.34.1' $b7.Version

$b8 = Resolve-DailyPublishVersion -Tags @('v1.9.0', 'v1.10.0', 'win-v1.9.0')
AssertEq 'B8 versions are compared numerically, not lexically' '1.10.0' $b8.Version

$b9 = Resolve-DailyPublishVersion -Tags @('win-v1.36.0')
AssertEq 'B9 Windows releases with no Mac tag still walk' '1.36.1' $b9.Version

# The property that matters most: whatever it picks is not already released.
$existing = @('v1.34.0', 'win-v1.34.0', 'win-v1.34.1', 'win-v1.35.0')
$bA = Resolve-DailyPublishVersion -Tags $existing
Assert 'B10 the chosen version is never one that already has a release' (
    $existing -notcontains "win-v$($bA.Version)" -and $existing -notcontains "v$($bA.Version)"
)

# ---- C. preconditions ----------------------------------------------------
#
# One precondition is left, and it is the one the loop arranges for itself: the
# commit must be on the remote, because CI builds the tag. Docker and gh were
# preconditions of the on-box packaging path, retired in T1328 - and asking for
# Docker every evening on a box where it is deliberately down is what shipped
# nothing for three days (T1292). C6 is the receipt that they cannot come back
# as a parameter somebody passes by habit.
"== C. preconditions =="
$c1 = Test-PublishPreconditions -HeadPushed $true
Assert 'C1 a pushed HEAD is a go' $c1.Ok
AssertEq 'C1 with no reason to name' '' $c1.Reason

$c4 = Test-PublishPreconditions -HeadPushed $false
Assert 'C4 an unpushed HEAD blocks the publish' (-not $c4.Ok)
AssertMatch 'C4 and is named' 'remote branch' $c4.Reason

$c6Params = @((Get-Command Test-PublishPreconditions).Parameters.Keys)
Assert 'C6 Docker and gh are not preconditions at all any more (T1292/T1328)' (
    ($c6Params -notcontains 'DockerUp') -and ($c6Params -notcontains 'GhAuthenticated') -and ($c6Params -notcontains 'Mode')
)

# ---- D. the watermark reader --------------------------------------------
"== D. watermark reader =="
$d1 = Read-PublishWatermark -Text '{"date":"2026-09-01","tag":"win-v1.36.1","commit":"abc1234","result":"published"}'
AssertEq 'D1 JSON date' '2026-09-01' $d1.Date
AssertEq 'D1 JSON tag' 'win-v1.36.1' $d1.Tag
AssertEq 'D1 JSON result' 'published' $d1.Result

$d1b = Read-PublishWatermark -Text '{"date":"2026-09-01","at":"2026-09-01T18:04:11-07:00","tag":"win-v1.36.1","commit":"abc1234","result":"tagged"}'
AssertEq 'D1b the instant the catch-up rule measures from' '2026-09-01T18:04:11-07:00' $d1b.At
AssertEq 'D1b and the unconfirmed outcome a pushed tag starts at' 'tagged' $d1b.Result

$d2 = Read-PublishWatermark -Text "2026-08-31`n"
AssertEq 'D2 an older bare-date watermark still blocks a second publish' '2026-08-31' $d2.Date
AssertEq 'D2 and carries no instant, so the date-at-cutoff fallback is used' '' $d2.At

$d3 = Read-PublishWatermark -Text 'not a watermark'
AssertEq 'D3 garbage reads as never published' '' $d3.Date

$d4 = Read-PublishWatermark -Text ''
AssertEq 'D4 an empty watermark reads as never published' '' $d4.Date

$d5 = Read-PublishWatermark -Text '{ this is not json'
AssertEq 'D5 truncated JSON reads as never published rather than throwing' '' $d5.Date

# T1369: the attempt count, and what a watermark written before it counts as.
$d6 = Read-PublishWatermark -Text '{"date":"2026-09-05","at":"2026-09-05T09:27:00-07:00","tag":"win-v1.36.13","commit":"d234ae0","result":"failed","attempts":2}'
AssertEq 'D6 the day''s attempt count is read back' 2 $d6.Attempts
AssertEq 'D6 with the outcome the retry rule keys on' 'failed' $d6.Result

$d7 = Read-PublishWatermark -Text '{"date":"2026-09-01","tag":"win-v1.36.1","result":"published"}'
AssertEq 'D7 a pre-T1369 watermark counts as the one attempt it was' 1 $d7.Attempts

# ---- J. the on-demand request (T1294) ------------------------------------
#
# The 2026-09-03 shape, as a decision: the day has published, the fix the user
# is waiting on lands ninety minutes later, and the old rule answered "already
# published today" until tomorrow. J1 is that exact input.
"== J. on-demand request =="
$publishedAt = [datetime]'2026-09-03T09:28:00'
$fixLanded = $publishedAt.AddMinutes(90)

$j0 = Test-DailyPublishDue -Now $fixLanded -LastDate '2026-09-03' -LastAt '2026-09-03T09:28:00' -HourLocal 17 `
    -HeadCommit '65da707' -LastCommit 'aaa1111'
Assert 'J0 without a request, a fix landing after the day''s publish still waits' (-not $j0.Due)

$j1 = Test-DailyPublishDue -Now $fixLanded -LastDate '2026-09-03' -LastAt '2026-09-03T09:28:00' -HourLocal 17 `
    -Requested -RequestReason 'T1291: the installer dies silently on a same-version install' `
    -HeadCommit '65da707' -LastCommit 'aaa1111'
Assert 'J1 a requested publish ships the same day, past the one-per-day rule' $j1.Due
AssertMatch 'J1 and quotes who is waiting' 'T1291' $j1.Why

# The noise guard: the request is the ONLY thing that gets through the date, and
# a turn that files none is unchanged in every arm.
$j2 = Test-DailyPublishDue -Now ([datetime]'2026-09-03T18:30:00') -LastDate '2026-09-03' -LastAt '2026-09-03T09:28:00' -HourLocal 17
Assert 'J2 an ordinary evening push after today''s publish is still one-a-day' (-not $j2.Due)
AssertMatch 'J2 and now says how to ask for a second one' '-Request' $j2.Why

# "Ship it" must never be able to mint an empty release.
$j3 = Test-DailyPublishDue -Now $fixLanded -LastDate '2026-09-03' -LastAt '2026-09-03T09:28:00' -HourLocal 17 `
    -Requested -RequestReason 'nothing actually landed' -HeadCommit 'aaa1111' -LastCommit 'aaa1111'
Assert 'J3 a request with nothing behind it is not due' (-not $j3.Due)
Assert 'J3 and asks for the request to be cleared rather than left to re-fire' $j3.ClearRequest
AssertMatch 'J3 saying why' 'nothing has landed since' $j3.Why

# A request from before the day's own publish must not re-fire afterwards: the
# publish consumes it, and if the file survives, the commit check is the backstop.
$j4 = Test-DailyPublishDue -Now $fixLanded -LastDate '' -HourLocal 17 -Requested -RequestReason 'first ever'
Assert 'J4 a request with no watermark at all publishes' $j4.Due

$j5 = Test-DailyPublishDue -Now ([datetime]'2026-09-03T09:00:00') -LastDate '2026-09-03' -LastAt '2026-09-03T08:00:00' -HourLocal 17 `
    -Requested -RequestReason 'morning ask' -HeadCommit 'bbb2222' -LastCommit 'aaa1111'
Assert 'J5 the request does not wait for the evening hour either' $j5.Due

# ---- J6..J8. a request the last release already carries (T1689) ----------
#
# The 2026-09-20 shape: the release went out at 6aaba1724, the user-report close
# filed its request at that same commit twelve seconds later, and HEAD then
# moved by two tracker commits. HEAD != the watermark, so the J3 guard missed it.
$j6 = Test-DailyPublishDue -Now ([datetime]'2026-09-23T10:00:00') -LastDate '2026-09-20' -LastAt '2026-09-20T12:34:22' `
    -HourLocal 17 -Requested -RequestReason 'T1684: a user report' -HeadCommit 'ccc3333' -LastCommit '6aaba17' `
    -LastTag 'win-v1.36.33' -RequestSatisfied -RequestCommit '6aaba17'
Assert 'J6 a request the last release already carries is not due' (-not $j6.Due)
Assert 'J6 and is cleared rather than left to re-fire' $j6.ClearRequest
AssertMatch 'J6 naming the release that carried it' 'win-v1\.36\.33 already carries it' $j6.Why
$j7 = Test-DailyPublishDue -Now ([datetime]'2026-09-23T10:00:00') -LastDate '2026-09-20' -LastAt '2026-09-20T12:34:22' `
    -HourLocal 17 -Requested -RequestReason 'T1690: a newer fix' -HeadCommit 'ccc3333' -LastCommit '6aaba17' `
    -LastTag 'win-v1.36.33' -RequestCommit 'ccc3333'
Assert 'J7 positive control: a request newer than the release still publishes' $j7.Due
$j8 = Test-DailyPublishDue -Now ([datetime]'2026-09-23T10:00:00') -LastDate '2026-09-20' -HourLocal 17 `
    -RequestSatisfied -HeadCommit 'ccc3333' -LastCommit '6aaba17'
Assert 'J8 satisfied without a request at all changes nothing (still the catch-up rule)' ($j8.Why -notmatch 'already carries')

# ---- K. the request reader ----------------------------------------------
"== K. request reader =="
$k1 = Read-PublishRequest -Text '{"at":"2026-09-03T11:05:00-07:00","reason":"T1291 installer","commit":"65da707"}'
Assert 'K1 a JSON request reads as pending' $k1.Requested
AssertEq 'K1 with its reason' 'T1291 installer' $k1.Reason
AssertEq 'K1 and the commit it was filed at' '65da707' $k1.Commit

$k2 = Read-PublishRequest -Text ''
Assert 'K2 no file reads as no request' (-not $k2.Requested)

$k3 = Read-PublishRequest -Text '   '
Assert 'K3 an empty file reads as no request, not an unexplained release' (-not $k3.Requested)

$k4 = Read-PublishRequest -Text '{ truncated'
Assert 'K4 truncated JSON reads as no request rather than throwing' (-not $k4.Requested)

$k5 = Read-PublishRequest -Text "ship the installer fix`n"
Assert 'K5 a bare line typed by hand is still honoured' $k5.Requested
AssertEq 'K5 as its reason' 'ship the installer fix' $k5.Reason

# ---- P. the stranded threshold (T1588) -----------------------------------
"== P. the stranded threshold =="
$p1 = Test-StrandedThreshold -Count 37 -Threshold 30 -LastResult 'published' -LastTag 'win-v1.36.37'
Assert 'P1 a gap at or above the threshold files a request' $p1.File
AssertMatch 'P1 naming the threshold as the reason' 'stranded threshold: 37 commits .*win-v1\.36\.37 \(threshold 30\)' $p1.Reason
Assert 'P2 exactly AT the threshold files too' (Test-StrandedThreshold -Count 30 -Threshold 30 -LastResult 'published').File
$p3 = Test-StrandedThreshold -Count 29 -Threshold 30 -LastResult 'published'
Assert 'P3 one under the threshold changes nothing - an ordinary day still cuts one release' (-not $p3.File)
Assert 'P4 a release still building on CI is not raced by a second tag' (-not (Test-StrandedThreshold -Count 99 -Threshold 30 -LastResult 'tagged').File)
Assert 'P5 a failed day is the retry rule''s, not this one''s' (-not (Test-StrandedThreshold -Count 99 -Threshold 30 -LastResult 'failed').File)
Assert 'P6 a standing request needs no second one' (-not (Test-StrandedThreshold -Count 99 -Threshold 30 -LastResult 'published' -RequestPending).File)
Assert 'P7 an unmeasurable count files nothing' (-not (Test-StrandedThreshold -Count -1 -Threshold 30 -LastResult 'published').File)
Assert 'P8 threshold 0 disables it' (-not (Test-StrandedThreshold -Count 999 -Threshold 0 -LastResult 'published').File)
# The default is a named, reasoned constant rather than a number at a call site.
$tp = (Get-Command -Name (Join-Path $Repo 'scripts\daily-publish.ps1')).Parameters['StrandedThreshold']
Assert 'P9 the threshold is a named parameter of the publish script' ($null -ne $tp)
AssertMatch 'P9 whose default is written down with its reasoning' '\[int\]\$StrandedThreshold = \d+' ([IO.File]::ReadAllText($publishDecider))

# ---- X. a Mac release with no Windows half (T3170) -----------------------
"== X. the mac release rule =="
$x1 = Test-MacReleaseAhead -Tags @('v1.55.0', 'v1.54.0', 'win-v1.54.12') -LastResult 'published'
Assert 'X1 a Mac release newer than every win-v release files a request' $x1.File
AssertMatch 'X1 naming the Mac release in the reason' '^mac release v1\.55\.0 has no win-v1\.55\.0 \(newest Windows release: win-v1\.54\.12\)' $x1.Reason
Assert 'X2 level lines file nothing (the negative control)' (-not (Test-MacReleaseAhead -Tags @('v1.55.0', 'win-v1.55.0') -LastResult 'published').File)
Assert 'X3 a Windows patch walk past the Mac line files nothing' (-not (Test-MacReleaseAhead -Tags @('v1.55.0', 'win-v1.55.7') -LastResult 'published').File)
Assert 'X4 a tag still building on CI is not raced' (-not (Test-MacReleaseAhead -Tags @('v1.56.0', 'win-v1.55.7') -LastResult 'tagged').File)
Assert 'X5 a failed day is the retry rule''s (its cap must hold)' (-not (Test-MacReleaseAhead -Tags @('v1.56.0', 'win-v1.55.7') -LastResult 'failed').File)
Assert 'X6 a standing request needs no second one' (-not (Test-MacReleaseAhead -Tags @('v1.56.0', 'win-v1.55.7') -LastResult 'published' -RequestPending).File)
Assert 'X7 no Mac release at all files nothing' (-not (Test-MacReleaseAhead -Tags @('win-v1.55.7', 'tip', 'v1.56') -LastResult 'published').File)
Assert 'X8 compares numerically, not as text (v1.10.0 > win-v1.9.4)' (Test-MacReleaseAhead -Tags @('v1.10.0', 'win-v1.9.4') -LastResult 'published').File
Assert 'X9 -Disabled turns it off' (-not (Test-MacReleaseAhead -Tags @('v1.56.0', 'win-v1.55.7') -LastResult 'published' -Disabled).File)

# ---- LG. which log a run writes (T1726) ----------------------------------
#
# Every harness that drives the decider points -WatermarkPath or -RequestPath at
# a fixture, and before T1726 all of them appended to the REAL publish log - a
# postmortem read 'REQUESTED: T1: the installer dies silently' as history.
"== LG. the log path =="
$lgTemp = 'C:\t'
$lgReal = Join-Path $lgTemp 'ghoztty-daily-publish.log'
AssertEq 'LG1 a real run (nothing overridden) logs to the real log' $lgReal (Resolve-DailyPublishLog -Bound @{} -TempDir $lgTemp)
AssertEq 'LG2 a fixture watermark logs beside it' 'C:\fx\wm.log' (Resolve-DailyPublishLog -Bound @{ WatermarkPath = 1 } -WatermarkPath 'C:\fx\wm' -TempDir $lgTemp)
AssertEq 'LG3 a fixture request alone logs beside it' 'C:\fx\req.log' (Resolve-DailyPublishLog -Bound @{ RequestPath = 1 } -RequestPath 'C:\fx\req' -TempDir $lgTemp)
AssertEq 'LG4 GHOZTTY_DAILY_PUBLISH_LOG beats the fixture rule' 'C:\e.log' (Resolve-DailyPublishLog -EnvLog 'C:\e.log' -Bound @{ RequestPath = 1 } -RequestPath 'C:\fx\req' -TempDir $lgTemp)
AssertEq 'LG5 an explicit -LogPath beats everything' 'C:\l.log' (Resolve-DailyPublishLog -LogPath 'C:\l.log' -EnvLog 'C:\e.log' -Bound @{ WatermarkPath = 1 } -WatermarkPath 'C:\fx\wm' -TempDir $lgTemp)
AssertEq 'LG6 a default-valued watermark that was not passed is not a fixture' $lgReal (Resolve-DailyPublishLog -Bound @{} -WatermarkPath 'C:\real\daily-publish' -TempDir $lgTemp)

# ---- live sections -------------------------------------------------------
#
# A sandbox with a fake `docker`/`gh` ahead of the real ones on PATH, and a
# sentinel publish script that writes a file if it is ever run.
$sandbox = Join-Path ([IO.Path]::GetTempPath()) ("daily-publish-" + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $sandbox | Out-Null
$binDir = Join-Path $sandbox 'bin'
New-Item -ItemType Directory -Path $binDir | Out-Null
$watermark = Join-Path $sandbox 'watermark'
$ranMarker = Join-Path $sandbox 'publish-ran.txt'
$fakePublish = Join-Path $sandbox 'fake-publish.ps1'
Set-Content -LiteralPath $fakePublish -Encoding ASCII -Value @"
param([string]`$Version = '', [switch]`$DryRun)
Set-Content -LiteralPath '$ranMarker' -Value `$Version
exit 0
"@

function Set-FakeTool([string]$name, [int]$code) {
    Set-Content -LiteralPath (Join-Path $binDir "$name.cmd") -Encoding ASCII -Value @"
@echo off
exit /b $code
"@
}

$requestFile = Join-Path $sandbox 'watermark-request'

function Invoke-Decider([string[]]$Extra, [int]$DockerCode, [int]$GhCode, [string]$At = '2026-09-01T18:30:00') {
    Set-FakeTool 'docker' $DockerCode
    Set-FakeTool 'gh' $GhCode
    # STDOUT ONLY (T883): the assertions below read this capture as text, and a
    # merged capture is where a host-formatted line gets into a text oracle. The
    # decider says everything it says on stdout, so stderr is left where it is
    # rather than redirected into the same file.
    $out = Join-Path $sandbox 'out.txt'
    $prevPath = $env:PATH
    $env:PATH = "$binDir;$prevPath"
    # Speak as lane a (T1076). Since T1984 every other lane's decider stops at
    # LANE REFUSED before any of the logic these sections test, so run from
    # lane b's tree this harness went 7-red and its guard could never be
    # re-stamped there. Safe because every outward act is a stand-in: the
    # publisher is $fakePublish, gh and docker are fakes, the watermark is the
    # sandbox's. The refusal itself is loop-lanes.ps1's to prove.
    $prevLane = $env:GHOZTTY_LOOP_LANE
    $env:GHOZTTY_LOOP_LANE = 'a'
    try {
        $psArgs = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $publishDecider,
            '-Repo', $Repo, '-WatermarkPath', $watermark, '-PublishScript', $fakePublish,
            '-RequestPath', $requestFile,
            '-Now', $At, '-HourLocal', '17') + $Extra
        # The box's checkout may be behind origin (a lane pushed); that SKIP is
        # section R's to prove, so every other arm runs as if up to date.
        if ($Extra -notcontains '-AssumeBehind') { $psArgs += @('-AssumeBehind', '0') }
        # The Mac-release rule (T3170) reads the LIVE repo's release lines, which
        # move whenever the Mac seat publishes. Section Y owns it, with a fixture
        # tag list; every other section must not change verdict on a Mac release.
        if ($Extra -notcontains '-ReleaseTagsFile') { $psArgs += @('-NoMacReleaseRequest') }
        & powershell @psArgs > $out
        $code = $LASTEXITCODE
    } finally { $env:PATH = $prevPath; $env:GHOZTTY_LOOP_LANE = $prevLane }
    return [pscustomobject]@{ Exit = $code; Text = (Get-Content -Raw -LiteralPath $out) }
}

try {
    "== E. live -Check =="
    $e = Invoke-Decider -Extra @('-Check') -DockerCode 0 -GhCode 0
    AssertEq 'E1 a due -Check reports it and exits 10' 10 $e.Exit
    AssertMatch 'E2 naming the tag it would publish' 'win-v\d+\.\d+\.\d+' $e.Text
    Assert 'E3 and stamps nothing' (-not (Test-Path -LiteralPath $watermark))
    Assert 'E4 and runs no publish' (-not (Test-Path -LiteralPath $ranMarker))

    "== F. live skips =="
    # The T1292 arm, and the one that matters most: with Docker down - which is
    # its permanent state on this box - the default publish RUNS. For three days
    # it did not, and the only evidence was a SKIP line in a temp log.
    $f0 = Invoke-Decider -Extra @('-NoPublish') -DockerCode 1 -GhCode 0
    AssertEq 'F0 Docker down no longer stops the default publish' 10 $f0.Exit
    Assert 'F0 and nothing in the log calls Docker a reason to skip' ($f0.Text -notmatch 'SKIP.*Docker')
    Remove-Item -LiteralPath $watermark -Force -ErrorAction SilentlyContinue

    $f1 = Invoke-Decider -Extra @('-AssumeUnpushed') -DockerCode 0 -GhCode 0
    AssertEq 'F1 an unpushed HEAD is a skip, not a failure' 0 $f1.Exit
    AssertMatch 'F1 with the reason named in the log' 'SKIP.*remote branch' $f1.Text
    Assert 'F1 and the watermark untouched, so a later push can publish' (-not (Test-Path -LiteralPath $watermark))
    Assert 'F1 and nothing published' (-not (Test-Path -LiteralPath $ranMarker))

    # T1328: the on-box packaging path is gone, not merely defaulted away from.
    # A habit-typed -Local must fail to bind rather than quietly tag a release.
    $f2 = Invoke-Decider -Extra @('-Local') -DockerCode 0 -GhCode 0
    Assert 'F2 -Local is no longer a parameter: the call is refused' ($f2.Exit -ne 0 -and $f2.Exit -ne 10)
    Assert 'F2 and the watermark untouched' (-not (Test-Path -LiteralPath $watermark))
    Assert 'F2 and nothing published' (-not (Test-Path -LiteralPath $ranMarker))
    Assert 'F2 and the retired publisher is not in the tree to be reached by hand' (
        -not (Test-Path -LiteralPath (Join-Path $Repo 'scripts\publish-windows-release.ps1')))

    "== HD. a hold stops a due publish until the user approves =="
    $holdFile = "$watermark-hold"
    $unheld = Invoke-Decider -Extra @('-Check') -DockerCode 0 -GhCode 0
    AssertEq 'HD0 control: the same run without a hold is due' 10 $unheld.Exit
    Set-Content -LiteralPath $holdFile -Encoding ASCII -Value 'held'
    [void](Invoke-Decider -Extra @('-Request', '-Reason', 'T1: waiting') -DockerCode 0 -GhCode 0)
    foreach ($arm in @(@('plain', @()), @('-Force', @('-Force')))) {
        $hd = Invoke-Decider -Extra $arm[1] -DockerCode 0 -GhCode 0
        AssertEq "HD1 held ($($arm[0])): a skip, so the turn goes on" 0 $hd.Exit
        AssertMatch "HD2 held ($($arm[0])): the log says why" 'SKIP: HELD' $hd.Text
        Assert "HD3 held ($($arm[0])): nothing published or stamped" (-not (Test-Path -LiteralPath $ranMarker) -and -not (Test-Path -LiteralPath $watermark))
        Assert "HD4 held ($($arm[0])): the request is kept" (Test-Path -LiteralPath $requestFile)
    }
    $hd = Invoke-Decider -Extra @('-Approved', '-NoPublish') -DockerCode 0 -GhCode 0
    AssertEq 'HD5 an approved run goes through' 10 $hd.Exit
    Assert 'HD6 and the hold stays for the next one' (Test-Path -LiteralPath $holdFile)
    Remove-Item -LiteralPath $holdFile, $watermark, $requestFile -Force -ErrorAction SilentlyContinue

    "== G. live -NoPublish =="
    $g = Invoke-Decider -Extra @('-NoPublish') -DockerCode 0 -GhCode 0
    AssertEq 'G1 a due publish reports 10' 10 $g.Exit
    Assert 'G2 and stamps the day' (Test-Path -LiteralPath $watermark)
    $stamped = Read-PublishWatermark -Text ([IO.File]::ReadAllText($watermark))
    AssertEq 'G3 with today''s local date' '2026-09-01' $stamped.Date
    AssertMatch 'G4 and the tag it chose' '^win-v\d+\.\d+\.\d+$' $stamped.Tag
    Assert 'G5 and the commit being released' ([bool]$stamped.Commit)

    $g2 = Invoke-Decider -Extra @() -DockerCode 0 -GhCode 0
    AssertEq 'G6 the stamp makes a second push the same evening a no-op' 0 $g2.Exit
    AssertMatch 'G6 saying it already published today' 'already published today' $g2.Text
    Assert 'G7 and the publish script was never run' (-not (Test-Path -LiteralPath $ranMarker))

    "== H. a pushed tag is not yet a release =="
    # The publish succeeded here means "the tag went out". CI still has to build
    # it, and a red release run leaves a tag with no release behind - which used
    # to be indistinguishable from a good publish, and is what let the health
    # line say everything was fine while nothing had shipped.
    Remove-Item -LiteralPath $watermark -Force -ErrorAction SilentlyContinue
    $h = Invoke-Decider -Extra @() -DockerCode 1 -GhCode 0
    AssertEq 'H1 a real publish run reports 10' 10 $h.Exit
    Assert 'H2 and the publish script actually ran, with Docker down' (Test-Path -LiteralPath $ranMarker)
    $hStamp = Read-PublishWatermark -Text ([IO.File]::ReadAllText($watermark))
    AssertEq 'H3 the outcome is tagged, not published - CI has not built it yet' 'tagged' $hStamp.Result
    AssertMatch 'H4 and the instant is recorded for the catch-up rule' '^\d{4}-\d{2}-\d{2}T' $hStamp.At
    AssertMatch 'H5 and the log says a tag went out rather than a release' 'TAGGED' $h.Text

    "== I. the tag publisher's refusals =="
    # publish-windows-tag.ps1 is the whole publish now, so its refusals are the
    # last thing between a bad version and a release nobody can install.
    $tagScript = Join-Path $Repo 'scripts\publish-windows-tag.ps1'
    Assert 'I0 the tag publisher exists' (Test-Path -LiteralPath $tagScript -PathType Leaf)
    function Invoke-TagPublisher([string[]]$TagArgs) {
        $out = Join-Path $sandbox 'tag-out.txt'
        & powershell -NoProfile -ExecutionPolicy Bypass -File $tagScript @TagArgs > $out 2>&1
        return [pscustomobject]@{ Exit = $LASTEXITCODE; Text = (Get-Content -Raw -LiteralPath $out) }
    }
    $i1 = Invoke-TagPublisher @('-Version', '1.36', '-DryRun')
    AssertEq 'I1 a malformed version is refused' 1 $i1.Exit
    AssertMatch 'I1 and says what it wanted' 'X\.Y\.Z' $i1.Text

    # A version that already has a tag must never be re-pushed: the push would be
    # rejected as a non-fast-forward and read as a mysterious publish failure.
    $existing = @(git -C $Repo tag --list 'win-v[0-9]*.[0-9]*.[0-9]*')
    Assert 'I2 the repo has at least one published win-v tag to refuse' ($existing.Count -gt 0)
    $taken = if ($existing.Count) { ($existing[-1] -replace '^win-v', '') } else { '1.0.0' }
    $i2 = Invoke-TagPublisher @('-Version', $taken, '-DryRun')
    AssertEq 'I2 a version that is already tagged is refused' 1 $i2.Exit
    AssertMatch 'I2 and says so' 'already exists' $i2.Text

    # The happy path, as far as it can be taken without pushing: a fresh version
    # gets all the way to the push and stops there.
    $i3 = Invoke-TagPublisher @('-Version', '99.99.99', '-DryRun')
    AssertEq 'I3 a fresh version reaches the push and stops under -DryRun' 0 $i3.Exit
    AssertMatch 'I3 naming the tag it would push' 'win-v99\.99\.99' $i3.Text
    Assert 'I4 and no tag was created by a dry run' (
        -not (@(git -C $Repo tag --list 'win-v99.99.99')).Count
    )
    # T1444: the publisher authors the version's release notes before it tags,
    # and a dry run says what it would write without writing it.
    AssertMatch 'I5 a dry run reports the notes it would author' 'NOTES (DRY RUN|EXIST|RANGE)' $i3.Text
    Assert 'I5 and writes no notes file into the repo' (
        -not (Test-Path -LiteralPath (Join-Path $Repo 'release-notes\client\99.99.99.json')))

    "== L. the 2026-09-03 shape, end to end =="
    # Publish at T; a fix the user is waiting on lands at T+90m; it must be able
    # to reach a release the same day, without anybody cutting a tag by hand.
    # Every step below is the real script, with a sentinel publisher.
    Remove-Item -LiteralPath $watermark, $ranMarker, $requestFile -Force -ErrorAction SilentlyContinue
    $l1 = Invoke-Decider -Extra @() -DockerCode 1 -GhCode 0 -At '2026-09-03T09:28:00'
    AssertEq 'L1 the day publishes as usual' 10 $l1.Exit
    Assert 'L1 and the publisher ran' (Test-Path -LiteralPath $ranMarker)
    $l1Tag = (Read-PublishWatermark -Text ([IO.File]::ReadAllText($watermark))).Tag
    Remove-Item -LiteralPath $ranMarker -Force -ErrorAction SilentlyContinue
    # The morning publish went out at an EARLIER commit than the one the fix
    # lands on - that is the whole scenario, and the sandbox's HEAD does not move
    # on its own, so the watermark is rewritten to say so.
    $l1Wm = [IO.File]::ReadAllText($watermark) -replace '"commit":"[^"]*"', "`"commit`":`"$((git -C $Repo rev-parse --short HEAD~1).Trim())`""
    [IO.File]::WriteAllText($watermark, $l1Wm)

    # 11:01 - the fix lands. Old behaviour, and the bug this task is about.
    $l2 = Invoke-Decider -Extra @() -DockerCode 1 -GhCode 0 -At '2026-09-03T11:01:00'
    AssertEq 'L2 without a request the fix is stranded until tomorrow' 0 $l2.Exit
    AssertMatch 'L2 exactly as it read on the day' 'already published today' $l2.Text
    Assert 'L2 and nothing was published' (-not (Test-Path -LiteralPath $ranMarker))

    # The turn that landed the fix records that somebody is waiting on it.
    $l3 = Invoke-Decider -Extra @('-Request', '-Reason', 'T1291: the installer dies silently on a same-version install') `
        -DockerCode 1 -GhCode 0 -At '2026-09-03T11:02:00'
    AssertEq 'L3 recording a request exits 0' 0 $l3.Exit
    Assert 'L3 and writes the request' (Test-Path -LiteralPath $requestFile)
    Assert 'L3 and publishes nothing by itself' (-not (Test-Path -LiteralPath $ranMarker))

    $l3b = Invoke-Decider -Extra @('-Request') -DockerCode 1 -GhCode 0 -At '2026-09-03T11:02:00'
    AssertEq 'L3b a request with no reason is refused - an unexplained release is noise' 1 $l3b.Exit

    # The next task-boundary push, minutes later. This is the whole task.
    $l4 = Invoke-Decider -Extra @() -DockerCode 1 -GhCode 0 -At '2026-09-03T11:03:00'
    AssertEq 'L4 the next push ships it the SAME DAY' 10 $l4.Exit
    Assert 'L4 and the publisher ran a second time today' (Test-Path -LiteralPath $ranMarker)
    AssertMatch 'L4 naming who was waiting' 'requested: T1291' $l4.Text
    # The second publish of a day must not re-use the morning's version. The
    # sentinel publisher creates no tag, so assert the property on the version
    # scheme directly, over the tag set the real publisher would have left
    # behind (publish-windows-tag.ps1 creates the tag locally before pushing it).
    $l5 = Resolve-DailyPublishVersion -Tags (@(git -C $Repo tag --list 'v[0-9]*.[0-9]*.[0-9]*') +
        @(git -C $Repo tag --list 'win-v[0-9]*.[0-9]*.[0-9]*') + @($l1Tag))
    Assert "L5 the second publish of a day walks past the morning's tag ($l1Tag)" ("win-v$($l5.Version)" -ne $l1Tag)
    Assert 'L6 and the request is consumed, so it cannot re-fire every push' (-not (Test-Path -LiteralPath $requestFile))
    Remove-Item -LiteralPath $ranMarker -Force -ErrorAction SilentlyContinue

    # And the cadence is exactly as it was for a turn that asks for nothing.
    $l7 = Invoke-Decider -Extra @() -DockerCode 1 -GhCode 0 -At '2026-09-03T18:30:00'
    AssertEq 'L7 the default cadence is unchanged - no publish-per-commit' 0 $l7.Exit
    Assert 'L7 and nothing else was published' (-not (Test-Path -LiteralPath $ranMarker))

    # A request left standing with nothing behind it clears itself rather than
    # minting an empty release on the next push.
    Set-Content -LiteralPath $requestFile -Encoding ascii -Value '{"at":"2026-09-03T19:00:00-07:00","reason":"nothing landed","commit":"deadbee"}'
    $l8 = Invoke-Decider -Extra @() -DockerCode 1 -GhCode 0 -At '2026-09-03T19:01:00'
    AssertEq 'L8 a request with nothing behind it publishes nothing' 0 $l8.Exit
    AssertMatch 'L8 and says why' 'nothing has landed since' $l8.Text
    Assert 'L8 and clears itself' (-not (Test-Path -LiteralPath $requestFile))
    Assert 'L8 and no empty release was minted' (-not (Test-Path -LiteralPath $ranMarker))

    "== M. -Status names what is stranded =="
    $m = Invoke-Decider -Extra @('-Status') -DockerCode 1 -GhCode 0 -At '2026-09-03T19:05:00'
    AssertEq 'M1 -Status exits 0' 0 $m.Exit
    AssertMatch 'M2 and names the last publish' 'LAST PUBLISH' $m.Text
    AssertMatch 'M3 and answers the stranded question' 'STRANDED' $m.Text
    Assert 'M4 and publishes nothing' (-not (Test-Path -LiteralPath $ranMarker))

    "== O. the 2026-09-05 shape, end to end (T1369) =="
    # The day's publish is tagged, its build fails, the fix lands an hour later.
    # Every step is the real script, with a sentinel publisher.
    Remove-Item -LiteralPath $watermark, $ranMarker, $requestFile -Force -ErrorAction SilentlyContinue
    $o1 = Invoke-Decider -Extra @() -DockerCode 1 -GhCode 0 -At '2026-09-05T09:27:00'
    AssertEq 'O1 the day publishes as usual' 10 $o1.Exit
    $o1Mark = Read-PublishWatermark -Text ([IO.File]::ReadAllText($watermark))
    AssertEq 'O1 and it is the day''s first attempt' 1 $o1Mark.Attempts
    Remove-Item -LiteralPath $ranMarker -Force -ErrorAction SilentlyContinue

    # CI could not build the tag, and the reconciliation pass recorded that. The
    # tag went out at an earlier commit than the fix, which is the whole shape.
    $o1Wm = [IO.File]::ReadAllText($watermark) -replace '"result":"[^"]*"', '"result":"failed"'
    $o1Wm = $o1Wm -replace '"commit":"[^"]*"', "`"commit`":`"$((git -C $Repo rev-parse --short HEAD~1).Trim())`""
    [IO.File]::WriteAllText($watermark, $o1Wm)

    $o2 = Invoke-Decider -Extra @() -DockerCode 1 -GhCode 0 -At '2026-09-05T11:01:00'
    AssertEq 'O2 the next push retries the failed day, with no request and no -Force' 10 $o2.Exit
    Assert 'O2 and the publisher actually ran again' (Test-Path -LiteralPath $ranMarker)
    AssertMatch 'O2 saying it is a retry' 'retry' $o2.Text
    $o2Mark = Read-PublishWatermark -Text ([IO.File]::ReadAllText($watermark))
    AssertEq 'O2 and the day''s attempt count advanced' 2 $o2Mark.Attempts
    # The failed tag is left alone rather than re-pointed, so the retry has to
    # walk past it. The sentinel publisher creates no tag, so the property is
    # asserted on the version scheme over the tag set the real publisher would
    # have left behind - the same shape as L5.
    $o3 = Resolve-DailyPublishVersion -Tags (@(git -C $Repo tag --list 'v[0-9]*.[0-9]*.[0-9]*') +
        @(git -C $Repo tag --list 'win-v[0-9]*.[0-9]*.[0-9]*') + @($o1Mark.Tag))
    Assert "O3 the retry walks past the tag that did not land ($($o1Mark.Tag))" ("win-v$($o3.Version)" -ne $o1Mark.Tag)
    Remove-Item -LiteralPath $ranMarker -Force -ErrorAction SilentlyContinue

    # A retry over an unmoved tree publishes nothing: the same tree fails the
    # same way, and this is what keeps a red branch from tagging every push.
    [IO.File]::WriteAllText($watermark, ([IO.File]::ReadAllText($watermark) -replace '"result":"[^"]*"', '"result":"failed"'))
    $o4 = Invoke-Decider -Extra @() -DockerCode 1 -GhCode 0 -At '2026-09-05T11:20:00'
    AssertEq 'O4 a failed day with an unmoved head publishes nothing' 0 $o4.Exit
    AssertMatch 'O4 and says why' 'nothing has landed since' $o4.Text
    Assert 'O4 and no second tag was minted' (-not (Test-Path -LiteralPath $ranMarker))

    # And a day that DID publish is unchanged: no retry, no extra release.
    [IO.File]::WriteAllText($watermark, ([IO.File]::ReadAllText($watermark) -replace '"result":"[^"]*"', '"result":"published"'))
    $o5 = Invoke-Decider -Extra @() -DockerCode 1 -GhCode 0 -At '2026-09-05T18:30:00'
    AssertEq 'O5 a published day is still one-a-day' 0 $o5.Exit
    AssertMatch 'O5 reading exactly as it always did' 'already published today' $o5.Text
    Assert 'O5 and nothing was published' (-not (Test-Path -LiteralPath $ranMarker))

    # T1968, the 2026-10-15 shape: four requested releases all LANDED that day,
    # and the count read 'attempt 4 of 3'. A fifth request publishes, and its
    # stamp must start a fresh chain - so when THAT tag then fails, it still
    # gets the retry the cap exists to allow.
    $prevC = (git -C $Repo rev-parse --short HEAD~1).Trim()
    [IO.File]::WriteAllText($watermark, "{`"date`":`"2026-09-05`",`"at`":`"2026-09-05T15:00:00-07:00`",`"tag`":`"win-v1.36.20`",`"commit`":`"$prevC`",`"result`":`"published`",`"attempts`":4}`n")
    Set-Content -LiteralPath $requestFile -Encoding ascii -Value '{"at":"2026-09-05T18:00:00-07:00","reason":"T1968 fifth request","commit":"deadbee"}'
    $o6 = Invoke-Decider -Extra @() -DockerCode 1 -GhCode 0 -At '2026-09-05T18:40:00'
    AssertEq 'O6 a request after four landed releases publishes' 10 $o6.Exit
    $o6Mark = Read-PublishWatermark -Text ([IO.File]::ReadAllText($watermark))
    AssertEq 'O6 and is counted as attempt 1, not 5 - landed releases are not retries' 1 $o6Mark.Attempts
    Remove-Item -LiteralPath $ranMarker, $requestFile -Force -ErrorAction SilentlyContinue

    # Its build fails and a fix lands (the watermark is pointed one commit back,
    # since the sandbox HEAD does not move).
    $o7Wm = [IO.File]::ReadAllText($watermark) -replace '"result":"[^"]*"', '"result":"failed"'
    $o7Wm = $o7Wm -replace '"commit":"[^"]*"', "`"commit`":`"$prevC`""
    [IO.File]::WriteAllText($watermark, $o7Wm)
    $o7 = Invoke-Decider -Extra @() -DockerCode 1 -GhCode 0 -At '2026-09-05T19:10:00'
    AssertEq 'O7 the day''s FIRST failure still gets its retry' 10 $o7.Exit
    AssertMatch 'O7 as attempt 2 of the cap' 'attempt 2 of 3' $o7.Text
    $o7Mark = Read-PublishWatermark -Text ([IO.File]::ReadAllText($watermark))
    AssertEq 'O7 and the retry chain advanced to 2' 2 $o7Mark.Attempts
    Remove-Item -LiteralPath $ranMarker -Force -ErrorAction SilentlyContinue

    "== Q. the stranded threshold, end to end (T1588) =="
    # Yesterday's release is published; the branch has moved on. The sandbox
    # HEAD does not move, so the watermark is pointed back N commits instead,
    # and the threshold is passed small so the arm does not depend on how long
    # the repo's history is.
    Remove-Item -LiteralPath $ranMarker, $requestFile -Force -ErrorAction SilentlyContinue
    function Set-PublishedAt([string]$rev) {
        $c = (git -C $Repo rev-parse --short $rev).Trim()
        [IO.File]::WriteAllText($watermark, "{`"date`":`"2026-09-24`",`"at`":`"2026-09-24T14:43:26-07:00`",`"tag`":`"win-v1.36.37`",`"commit`":`"$c`",`"result`":`"published`",`"attempts`":1}`n")
    }
    # The decider counts `git log since..HEAD`, which spans every commit a merge
    # brought in, so HEAD~3 is NOT three stranded commits after a main merge
    # (2026-10-29: HEAD~2 was 8, and Q1 went red on history, not on code). The
    # threshold is set from the same count the decider will see.
    $n3 = @(git -C $Repo log --oneline 'HEAD~3..HEAD').Count
    # Under: HEAD~2 stranded, threshold one past that, mid-morning. Nothing may happen.
    Set-PublishedAt 'HEAD~2'
    $under = @(git -C $Repo log --oneline 'HEAD~2..HEAD').Count + 1
    $q1 = Invoke-Decider -Extra @('-StrandedThreshold', "$under") -DockerCode 1 -GhCode 0 -At '2026-09-25T10:00:00'
    AssertEq 'Q1 a boundary under the threshold publishes nothing' 0 $q1.Exit
    Assert 'Q1 and files no request' (-not (Test-Path -LiteralPath $requestFile))
    Assert 'Q1 and runs no publish' (-not (Test-Path -LiteralPath $ranMarker))
    Assert 'Q1 and does not mention the threshold' ($q1.Text -notmatch 'stranded threshold')

    # -Check at the threshold decides out loud and writes nothing.
    Set-PublishedAt 'HEAD~3'
    $q2 = Invoke-Decider -Extra @('-StrandedThreshold', "$n3", '-Check') -DockerCode 1 -GhCode 0 -At '2026-09-25T10:00:00'
    AssertEq 'Q2 -Check at the threshold says it would publish' 10 $q2.Exit
    AssertMatch 'Q2 naming the threshold' "requested: stranded threshold: $n3 commits" $q2.Text
    Assert 'Q2 and writes no request' (-not (Test-Path -LiteralPath $requestFile))

    # At the threshold, for real: the request is filed and honoured in one run.
    $q3 = Invoke-Decider -Extra @('-StrandedThreshold', "$n3") -DockerCode 1 -GhCode 0 -At '2026-09-25T10:00:00'
    AssertEq 'Q3 a boundary at the threshold publishes' 10 $q3.Exit
    Assert 'Q3 and the publisher ran' (Test-Path -LiteralPath $ranMarker)
    AssertMatch 'Q3 with the threshold named as what fired it' 'REQUESTED: stranded threshold' $q3.Text
    AssertMatch 'Q3 through the ordinary requested path' 'DUE: requested: stranded threshold' $q3.Text
    Assert 'Q3 and the request was consumed like any other' (-not (Test-Path -LiteralPath $requestFile))
    $q3Mark = Read-PublishWatermark -Text ([IO.File]::ReadAllText($watermark))
    AssertEq 'Q3 and the watermark now names today' '2026-09-25' $q3Mark.Date
    AssertEq 'Q3 at the head it published' ((git -C $Repo rev-parse --short HEAD).Trim()) $q3Mark.Commit
    Remove-Item -LiteralPath $ranMarker -Force -ErrorAction SilentlyContinue

    # A request the threshold filed that hit a SKIP is left standing, exactly
    # like a hand-filed one, so the next push still ships it.
    Set-PublishedAt 'HEAD~3'
    $q4 = Invoke-Decider -Extra @('-StrandedThreshold', "$n3", '-AssumeUnpushed') -DockerCode 0 -GhCode 0 -At '2026-09-25T10:00:00'
    AssertEq 'Q4 a threshold publish that cannot run is a skip' 0 $q4.Exit
    Assert 'Q4 and the request survives for the next push' (Test-Path -LiteralPath $requestFile)
    Assert 'Q4 and nothing was published' (-not (Test-Path -LiteralPath $ranMarker))

    "== Y. a Mac release with no Windows half, end to end (T3170) =="
    # 2026-11-15/16: v1.55.0 and then v1.55.1 went out on the Mac seat, and
    # fork-ci's release-parity job was red until a turn typed -Request by hand.
    # A fixture tag list stands in for gh + local tags, so the live repo's
    # release lines cannot move this verdict. Mid-morning and under the
    # threshold, so nothing but the Mac rule can make it due.
    Remove-Item -LiteralPath $ranMarker, $requestFile -Force -ErrorAction SilentlyContinue
    $tagsAhead = Join-Path $sandbox 'tags-ahead.txt'
    $tagsLevel = Join-Path $sandbox 'tags-level.txt'
    Set-Content -LiteralPath $tagsAhead -Encoding ASCII -Value @('v1.55.1', 'v1.56.0', 'win-v1.55.7', 'win-v1.55.6')
    Set-Content -LiteralPath $tagsLevel -Encoding ASCII -Value @('v1.55.1', 'v1.56.0', 'win-v1.56.0', 'win-v1.55.7')

    Set-PublishedAt 'HEAD~1'
    $y1 = Invoke-Decider -Extra @('-ReleaseTagsFile', $tagsLevel, '-StrandedThreshold', '0') -DockerCode 1 -GhCode 0 -At '2026-09-25T10:00:00'
    AssertEq 'Y1 level Mac and Windows lines: nothing is due (negative control)' 0 $y1.Exit
    Assert 'Y1 and no request is written' (-not (Test-Path -LiteralPath $requestFile))
    Assert 'Y1 and no publish ran' (-not (Test-Path -LiteralPath $ranMarker))
    Assert 'Y1 and the Mac rule says nothing' ($y1.Text -notmatch 'mac release')

    $y2 = Invoke-Decider -Extra @('-ReleaseTagsFile', $tagsAhead, '-StrandedThreshold', '0', '-Check') -DockerCode 1 -GhCode 0 -At '2026-09-25T10:00:00'
    AssertEq 'Y2 -Check with a newer Mac release says it would publish' 10 $y2.Exit
    AssertMatch 'Y2 naming the Mac release as the reason' 'requested: mac release v1\.56\.0 has no win-v1\.56\.0' $y2.Text
    AssertMatch 'Y2 and the version is the Mac release itself' 'publishing win-v1\.56\.0 ' $y2.Text
    Assert 'Y2 and writes no request' (-not (Test-Path -LiteralPath $requestFile))

    $y3 = Invoke-Decider -Extra @('-ReleaseTagsFile', $tagsAhead, '-StrandedThreshold', '0') -DockerCode 1 -GhCode 0 -At '2026-09-25T10:00:00'
    AssertEq 'Y3 a newer Mac release publishes at the boundary' 10 $y3.Exit
    AssertMatch 'Y3 with the Mac release named as what fired it' 'REQUESTED: mac release v1\.56\.0 has no win-v1\.56\.0' $y3.Text
    AssertMatch 'Y3 through the ordinary requested path' 'DUE: requested: mac release' $y3.Text
    Assert 'Y3 and the publisher ran' (Test-Path -LiteralPath $ranMarker)
    AssertEq 'Y3 for the Mac version' '1.56.0' $(if (Test-Path -LiteralPath $ranMarker) { (Get-Content -LiteralPath $ranMarker -Raw).Trim() } else { '' })
    Assert 'Y3 and the request was consumed' (-not (Test-Path -LiteralPath $requestFile))
    Remove-Item -LiteralPath $ranMarker -Force -ErrorAction SilentlyContinue

    # The win-v tag is pushed and CI is building it (`tagged`): the gap is still
    # visible in the tag list a moment longer, and must not cut a second tag.
    $y4 = Invoke-Decider -Extra @('-ReleaseTagsFile', $tagsAhead, '-StrandedThreshold', '0', '-NoScanCheck', '-NoAssetCheck') -DockerCode 1 -GhCode 1 -At '2026-09-25T10:05:00'
    Assert 'Y4 a tag in flight is not raced by a second one' (-not (Test-Path -LiteralPath $ranMarker))
    Assert 'Y4 and no request is written' (-not (Test-Path -LiteralPath $requestFile))

    # -NoMacReleaseRequest is the hatch, and it is the whole hatch.
    Set-PublishedAt 'HEAD~1'
    $y5 = Invoke-Decider -Extra @('-ReleaseTagsFile', $tagsAhead, '-StrandedThreshold', '0', '-NoMacReleaseRequest') -DockerCode 1 -GhCode 0 -At '2026-09-25T10:00:00'
    AssertEq 'Y5 -NoMacReleaseRequest turns the rule off' 0 $y5.Exit
    Assert 'Y5 and nothing ran' (-not (Test-Path -LiteralPath $ranMarker))

    "== R. a checkout behind its upstream decides nothing (2026-10-29) =="
    # The controller's checkout had not pulled lane B's T2442 push: HEAD equalled
    # the watermark, so a user-waiting request read "nothing has landed" and was
    # CLEARED. Behind must be a SKIP that keeps the request.
    Remove-Item -LiteralPath $ranMarker, $requestFile -Force -ErrorAction SilentlyContinue
    Set-PublishedAt 'HEAD'
    [IO.File]::WriteAllText($requestFile, "{`"at`":`"2026-09-25T10:00:00-07:00`",`"reason`":`"user waiting`",`"commit`":`"x`"}`n")
    $r1 = Invoke-Decider -Extra @('-AssumeBehind', '2') -DockerCode 0 -GhCode 0 -At '2026-09-25T10:00:00'
    AssertEq 'R1 behind is a skip' 0 $r1.Exit
    AssertMatch 'R1 naming why' 'SKIP: this checkout is 2 commit\(s\) behind' $r1.Text
    Assert 'R1 and the request survives' (Test-Path -LiteralPath $requestFile)
    Assert 'R1 and nothing was published' (-not (Test-Path -LiteralPath $ranMarker))
    # The same state up to date is the "nothing has landed" clear it used to hit.
    $r2 = Invoke-Decider -Extra @() -DockerCode 0 -GhCode 0 -At '2026-09-25T10:00:00'
    AssertMatch 'R2 up to date, the same request reads nothing landed' 'nothing has landed' $r2.Text
    Remove-Item -LiteralPath $requestFile -Force -ErrorAction SilentlyContinue

    "== V. a request the last release already carries (T1689) =="
    # 2026-09-20: the release went out at the fix, the user-report close filed its
    # request at that same fix seconds later, and HEAD moved on by tracker commits
    # alone. The sandbox HEAD does not move, so the release is placed at HEAD~2.
    Remove-Item -LiteralPath $ranMarker, $requestFile -Force -ErrorAction SilentlyContinue
    Set-PublishedAt 'HEAD~2'
    $fixAt = (git -C $Repo rev-parse --short HEAD~2).Trim()
    $t0 = Invoke-Decider -Extra @('-Request', '-Reason', 'T1684: a user report', '-AtCommit', 'HEAD~2') -DockerCode 0 -GhCode 0 -At '2026-09-25T10:00:00'
    AssertEq 'V0 a request at an explicit commit is recorded' 0 $t0.Exit
    $t0Req = Read-PublishRequest -Text ([IO.File]::ReadAllText($requestFile))
    AssertEq 'V0 at that commit, not at HEAD' $fixAt $t0Req.Commit
    $t1 = Invoke-Decider -Extra @('-StrandedThreshold', '0') -DockerCode 0 -GhCode 0 -At '2026-09-25T10:00:00'
    AssertEq 'V1 the next boundary publishes nothing' 0 $t1.Exit
    AssertMatch 'V1 saying the release already carries it' 'win-v1\.36\.37 already carries it' $t1.Text
    Assert 'V1 and the publish script was NOT called' (-not (Test-Path -LiteralPath $ranMarker))
    Assert 'V1 and the request is cleared, so it cannot re-fire' (-not (Test-Path -LiteralPath $requestFile))

    # Positive control: the same release, a request at a commit it does NOT carry.
    $t2w = Invoke-Decider -Extra @('-Request', '-Reason', 'T1690: a newer fix') -DockerCode 0 -GhCode 0 -At '2026-09-25T10:05:00'
    AssertEq 'V2 a request at HEAD is recorded' 0 $t2w.Exit
    $t2 = Invoke-Decider -Extra @('-StrandedThreshold', '0') -DockerCode 0 -GhCode 0 -At '2026-09-25T10:06:00'
    AssertEq 'V2 a request newer than the release still publishes' 10 $t2.Exit
    Assert 'V2 and the publisher ran' (Test-Path -LiteralPath $ranMarker)
    Remove-Item -LiteralPath $ranMarker, $requestFile -Force -ErrorAction SilentlyContinue

    # An -AtCommit that does not resolve falls back to HEAD - the direction that
    # still publishes for whoever is waiting.
    Set-PublishedAt 'HEAD~2'
    $t3 = Invoke-Decider -Extra @('-Request', '-Reason', 'bad sha', '-AtCommit', 'not-a-commit-xyz') -DockerCode 0 -GhCode 0 -At '2026-09-25T10:10:00'
    AssertEq 'V3 an unresolvable -AtCommit still records the request' 0 $t3.Exit
    AssertEq 'V3 at HEAD' ((git -C $Repo rev-parse --short HEAD).Trim()) (Read-PublishRequest -Text ([IO.File]::ReadAllText($requestFile))).Commit
    Remove-Item -LiteralPath $requestFile -Force -ErrorAction SilentlyContinue

    # And the close is what passes the fix's sha (parity-tasks.ps1 set-status).
    AssertMatch 'V4 a user-report close records its request at the fix commit' "'-AtCommit', \`$fixSha" ([IO.File]::ReadAllText((Join-Path $Repo 'scripts\parity-tasks.ps1')))

    "== S. release notes for the version being published (T1444) =="
    # What's New reads release-notes\{client,agent}\<version>.json, embedded at
    # build time. Nothing wrote one for a win-v version, so every release showed
    # the notes the Mac line last left. The author writes them from the
    # user-facing task commits since the previous win-v tag.
    $authorScript = Join-Path $Repo 'scripts\release-notes-author.ps1'
    Assert 'S0 the notes author exists' (Test-Path -LiteralPath $authorScript -PathType Leaf)
    $env:GHOZTTY_RELEASE_NOTES_DOTSOURCE = '1'
    try { . $authorScript -Version '0.0.0' } finally { Remove-Item Env:\GHOZTTY_RELEASE_NOTES_DOTSOURCE -ErrorAction SilentlyContinue; $Repo = $harnessRepo }
    $tagsOf = Get-TaskFileTags "---`nid: T1`ntags: [`"Fix`", `"polish`"]`n---"
    AssertEq 'S1 task tags are read from the frontmatter' 'fix,polish' ($tagsOf -join ',')
    AssertEq 'S2 a feature outranks a fix for its section' 'feature' (Get-ReleaseNoteKind @('fix', 'feature'))
    AssertEq 'S2 test/infra/docs work is not user-facing' '' (Get-ReleaseNoteKind @('test', 'infra', 'docs'))
    AssertEq 'S3 a subject loses its task reference and gains a full stop' 'Signing back in works offline.' (ConvertTo-ReleaseNoteText 'Signing back in works offline (T1428, part 1)')
    $fakeTags = { param($t) switch ($t) { 'T1' { @('fix') } 'T2' { @('test') } 'T3' { @('feature') } default { @() } } }
    $sItems = @(Select-ReleaseNoteItems -TagLookup $fakeTags -Commits @(
            [pscustomobject]@{ Subject = 'The pill says offline when it is (T1)'; Files = @('src/apprt/win32/Pill.zig') },
            [pscustomobject]@{ Subject = 'chore(tracker): record T1''s commit'; Files = @('docs/x.md') },
            [pscustomobject]@{ Subject = 'A harness proves the pill (T2)'; Files = @('test/win32/pill.ps1') },
            [pscustomobject]@{ Subject = 'Sessions survive an agent upgrade (T3)'; Files = @('src/remote/agent/main.zig') },
            [pscustomobject]@{ Subject = 'No task reference here'; Files = @('src/a.zig') }))
    AssertEq 'S4 only user-facing task commits become items' 2 $sItems.Count
    AssertEq 'S4 a client change is client-scoped' 'client' $sItems[0].Scope
    AssertEq 'S4 a src\remote change is agent-scoped' 'agent' $sItems[1].Scope
    # T3819: only Windows work, one item per task, no test-only or bookkeeping
    # commits. A seat:linux fix, a test-only commit naming a Windows fix task, a
    # Stamp commit, a WIP commit and the Windows fix itself -> only the fix.
    $fakeTasks = { param($t) switch ($t) {
            'T10' { [pscustomobject]@{ Tags = @('fix'); Seat = 'win'; Commits = @('cccc333') } }
            'T11' { [pscustomobject]@{ Tags = @('fix'); Seat = 'linux'; Commits = @() } }
            'T12' { [pscustomobject]@{ Tags = @('feature'); Seat = 'mac'; Commits = @() } }
            'T13' { [pscustomobject]@{ Tags = @('feature'); Seat = 'any'; Commits = @() } }
            default { [pscustomobject]@{ Tags = @(); Seat = ''; Commits = @() } } } }
    $t3819Commits = @(
        [pscustomobject]@{ Sha = 'aaaa111'; Subject = 'On Linux the pill draws (T11)'; Files = @('src/apprt/gtk/Pill.zig') },
        [pscustomobject]@{ Sha = 'bbbb222'; Subject = 'The pill draws, first cut (T10, WIP)'; Files = @('src/apprt/win32/Pill.zig') },
        [pscustomobject]@{ Sha = 'cccc333'; Subject = 'The pill shows offline when it is (T10)'; Files = @('src/apprt/win32/Pill.zig') },
        [pscustomobject]@{ Sha = 'dddd444'; Subject = 'pill.sh reloads its config (T10)'; Files = @('test/linux/pill.sh') },
        [pscustomobject]@{ Sha = 'eeee555'; Subject = 'Stamp the pill audit green (T10)'; Files = @('src/apprt/win32/Pill.zig') },
        [pscustomobject]@{ Sha = 'ffff666'; Subject = 'File the user''s pill reports (T10)'; Files = @('docs/design/windows-parity-tasks/T10.md') },
        [pscustomobject]@{ Sha = '99997777'; Subject = 'On the Mac the dock badge counts (T12)'; Files = @('macos/Sources/Badge.swift') },
        [pscustomobject]@{ Sha = '88886666'; Subject = 'The palette lists shells (T13)'; Files = @('src/apprt/win32/Palette.zig') })
    # Positive control: the pre-T3819 rule (any non-chore commit naming a
    # user-facing task) takes all 8 of these; the filter must be what removes them.
    $oldRule = @($t3819Commits | Where-Object { $_.Subject -match '\((T\d+)[^)]*\)\s*$' -and (Get-ReleaseNoteKind -Tags @((& $fakeTasks $Matches[1]).Tags)) })
    AssertEq 'S4b positive control: the old rule lists all 8 commits' 8 $oldRule.Count
    $wItems = @(Select-ReleaseNoteItems -TaskLookup $fakeTasks -Commits $t3819Commits)
    AssertEq 'S4b only Windows tasks, one item each' 'T10|T13' (@($wItems | ForEach-Object { $_.Task }) -join '|')
    AssertEq 'S4b the task''s item is its recorded commit, not its WIP or test commit' 'The pill shows offline when it is.' $wItems[0].Text
    Assert 'S4b no Linux, Mac, stamp, filing or test-script line' (-not @($wItems | Where-Object { $_.Text -match 'Linux|Mac|Stamp|File|pill\.sh' }).Count)
    AssertEq 'S4b a commit touching only test/, docs/ or src/apprt/gtk/ is invisible' 'False|False|True' ((@('test/linux/x.sh', 'docs/a.md'), @('src/apprt/gtk/A.zig'), @('src/apprt/win32/A.zig', 'test/x.ps1') | ForEach-Object { Test-ReleaseNoteVisibleFiles $_ }) -join '|')
    AssertEq 'S4b seat and commits are read from the frontmatter' 'linux|abc1234,def5678' ((Get-TaskFileSeat "---`nseat: `"linux`"`n---") + '|' + ((Get-TaskFileCommits "---`ncommits: [`"abc1234`", `"DEF5678`"]`n---") -join ','))
    # A range holding only Linux work is still the stated nothing-to-say outcome.
    $linuxOnly = @(Select-ReleaseNoteItems -TaskLookup $fakeTasks -Commits @($t3819Commits[0]))
    AssertEq 'S4b a Linux-only range yields no Windows items' 0 $linuxOnly.Count
    AssertMatch 'S4b and writes the plain nothing-new line' 'No user-visible changes' ((ConvertTo-ReleaseNotesJson -Version '1.2.5' -Items $linuxOnly) | ConvertFrom-Json).sections[0].items[0].text
    $doc = ConvertTo-ReleaseNotesJson -Version '1.2.3' -Items @([pscustomobject]@{ Scope = 'client'; Kind = 'fix'; Text = 'A "quoted" fix\path.'; Task = 'T1' })
    $parsed = $doc | ConvertFrom-Json
    AssertEq 'S5 the document is JSON keyed by its version' '1.2.3' $parsed.version
    AssertEq 'S5 with the item under its section, escaped intact' 'Fixes|A "quoted" fix\path.' "$($parsed.sections[0].title)|$($parsed.sections[0].items[0].text)"
    $empty = (ConvertTo-ReleaseNotesJson -Version '1.2.4' -Items @()) | ConvertFrom-Json
    AssertMatch 'S6 nothing to say is a stated line, not an empty document' 'No user-visible changes' $empty.sections[0].items[0].text

    # Live, in a scratch repo: a tag, then one fix, one test task, one chore.
    $nr = Join-Path $sandbox 'notes-repo'
    New-Item -ItemType Directory -Path (Join-Path $nr 'docs\design\windows-parity-tasks') -Force | Out-Null
    function NGit { & git -C $nr -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false @args 2>&1 | Out-Null }
    NGit init -q
    [IO.File]::WriteAllText((Join-Path $nr 'docs\design\windows-parity-tasks\T7.md'), "---`nid: T7`ntags: [`"fix`"]`n---`n")
    [IO.File]::WriteAllText((Join-Path $nr 'docs\design\windows-parity-tasks\T8.md'), "---`nid: T8`ntags: [`"test`"]`n---`n")
    NGit add -A; NGit commit -q -m 'base'
    NGit tag win-v1.0.0
    [IO.File]::WriteAllText((Join-Path $nr 'a.txt'), 'a'); NGit add -A; NGit commit -q -m 'The tab strip no longer flickers on resize (T7)'
    [IO.File]::WriteAllText((Join-Path $nr 'b.txt'), 'b'); NGit add -A; NGit commit -q -m 'A harness measures the flicker (T8)'
    [IO.File]::WriteAllText((Join-Path $nr 'c.txt'), 'c'); NGit add -A; NGit commit -q -m 'chore(tracker): record T7''s commit'
    function Invoke-Author([string[]]$A) {
        $o = Join-Path $sandbox 'author-out.txt'
        & powershell -NoProfile -ExecutionPolicy Bypass -File $authorScript -Repo $nr @A > $o 2>&1
        return [pscustomobject]@{ Exit = $LASTEXITCODE; Text = (Get-Content -Raw -LiteralPath $o) }
    }
    $s7 = Invoke-Author @('-Version', '1.0.1', '-DryRun')
    AssertEq 'S7 a dry run exits 0' 0 $s7.Exit
    Assert 'S7 and writes nothing' (-not (Test-Path -LiteralPath (Join-Path $nr 'release-notes\windows\client\1.0.1.json')))
    # T3171: the Mac's own notes for the SAME version sit in the shared
    # directory. They are not this seat's and must not suppress its file.
    New-Item -ItemType Directory -Path (Join-Path $nr 'release-notes\client') -Force | Out-Null
    $macNotes = '{"version":"1.0.1","sections":[{"title":"New","items":[{"text":"Single-window mode on the Mac."}]}]}'
    [IO.File]::WriteAllText((Join-Path $nr 'release-notes\client\1.0.1.json'), $macNotes)
    $s8 = Invoke-Author @('-Version', '1.0.1')
    AssertEq 'S8 a run over closed work exits 0' 0 $s8.Exit
    AssertMatch 'S8 measuring from the previous win-v tag' 'NOTES RANGE: win-v1\.0\.0\.\.HEAD - 3 commit' $s8.Text
    AssertMatch 'S8 and names the file it wrote for the caller to commit' 'NOTES-PATH release-notes/windows/client/1\.0\.1\.json' $s8.Text
    Assert 'S8 a Mac file for the same version does not read as NOTES EXIST (T3171)' ($s8.Text -notmatch 'NOTES EXIST')
    AssertEq 'S8 and the Mac file is left exactly as it was' $macNotes ([IO.File]::ReadAllText((Join-Path $nr 'release-notes\client\1.0.1.json')))
    $n1 = [IO.File]::ReadAllText((Join-Path $nr 'release-notes\windows\client\1.0.1.json')) | ConvertFrom-Json
    AssertEq 'S8 keyed by the version being tagged' '1.0.1' $n1.version
    AssertEq 'S8 carrying the fix and nothing else' 'The tab strip no longer flickers on resize.' (@($n1.sections | ForEach-Object { $_.items } | ForEach-Object { $_.text }) -join '|')
    Assert 'S8 and no agent file when the agent did not change' (-not (Test-Path -LiteralPath (Join-Path $nr 'release-notes\windows\agent\1.0.1.json')))
    $s9 = Invoke-Author @('-Version', '1.0.1')
    AssertMatch 'S9 an existing file is left alone (hand-written notes win)' 'NOTES EXIST' $s9.Text
    Assert 'S9 and names nothing to commit' ($s9.Text -notmatch 'NOTES-PATH')
    NGit tag win-v1.0.1
    [IO.File]::WriteAllText((Join-Path $nr 'd.txt'), 'd'); NGit add -A; NGit commit -q -m 'A harness measures more (T8)'
    $s10 = Invoke-Author @('-Version', '1.0.2')
    AssertMatch 'S10 a range with nothing user-facing is a stated outcome' 'NOTES NOTHING TO SAY: release-notes/windows/client/1\.0\.2\.json' $s10.Text
    $n2 = [IO.File]::ReadAllText((Join-Path $nr 'release-notes\windows\client\1.0.2.json')) | ConvertFrom-Json
    AssertMatch 'S10 and the file exists, saying so' 'No user-visible changes' $n2.sections[0].items[0].text
    $s11 = Invoke-Author @('-Version', '1.0')
    AssertEq 'S11 a malformed version is refused' 1 $s11.Exit

    # T3171: a Mac release and a Windows publish of the SAME version, each on
    # its own branch, merge without a conflict - the shape of every merge of
    # origin/main into this branch, and of the trunk after the cutover.
    NGit add -A; NGit commit -q -m 'notes so far'
    $winBranch = (& git -C $nr rev-parse --abbrev-ref HEAD 2>$null | Out-String).Trim()
    NGit checkout -q -b mac-release
    [IO.File]::WriteAllText((Join-Path $nr 'release-notes\client\1.0.3.json'), '{"version":"1.0.3","sections":[{"title":"New","items":[{"text":"Mac notes."}]}]}')
    NGit add -A; NGit commit -q -m 'Mac release notes 1.0.3'
    NGit checkout -q $winBranch
    $s12 = Invoke-Author @('-Version', '1.0.3')
    AssertMatch 'S12 the Windows publish of the same version writes its own file' 'NOTES-PATH release-notes/windows/client/1\.0\.3\.json' $s12.Text
    NGit add -A; NGit commit -q -m 'Windows release notes 1.0.3'
    NGit merge -q --no-edit mac-release
    $s12Merge = $LASTEXITCODE
    AssertEq 'S12 and the two seats'' notes merge without a conflict' 0 $s12Merge
    Assert 'S12 both files survive the merge' ((Test-Path -LiteralPath (Join-Path $nr 'release-notes\client\1.0.3.json')) -and (Test-Path -LiteralPath (Join-Path $nr 'release-notes\windows\client\1.0.3.json')))
    if ($s12Merge -ne 0) { NGit merge --abort }
    # Positive control: the pre-T3171 layout, both seats writing the shared
    # file for one version, is an add/add conflict.
    NGit checkout -q -b mac-old
    [IO.File]::WriteAllText((Join-Path $nr 'release-notes\client\1.0.4.json'), '{"version":"1.0.4","by":"mac"}')
    NGit add -A; NGit commit -q -m 'Mac 1.0.4'
    NGit checkout -q $winBranch
    [IO.File]::WriteAllText((Join-Path $nr 'release-notes\client\1.0.4.json'), '{"version":"1.0.4","by":"win"}')
    NGit add -A; NGit commit -q -m 'Windows 1.0.4, old layout'
    NGit merge -q --no-edit mac-old
    AssertEq 'S12 positive control: both seats writing the shared file conflicts' 1 $LASTEXITCODE
    NGit merge --abort

    "== T. a publish without its notes says so in the publish log (T1444) =="
    Remove-Item -LiteralPath $watermark, $ranMarker, $requestFile -Force -ErrorAction SilentlyContinue
    $savedFake = [IO.File]::ReadAllText($fakePublish)
    try {
        Set-Content -LiteralPath $fakePublish -Encoding ASCII -Value @"
param([string]`$Version = '', [switch]`$DryRun)
Set-Content -LiteralPath '$ranMarker' -Value `$Version
Write-Host 'NOTES NOT SHIPPED: the notes commit did not reach origin'
Write-Host "== pushed win-v`$Version (abcdef1) to origin =="
exit 0
"@
        $t1 = Invoke-Decider -Extra @() -DockerCode 1 -GhCode 0 -At '2026-09-26T18:00:00'
        AssertEq 'T1 the publish still goes out without notes' 10 $t1.Exit
        AssertMatch 'T1 and the publish log names the gap' '\d{2}:\d{2}:\d{2} NOTES NOT SHIPPED' $t1.Text
        $tMark = Read-PublishWatermark -Text ([IO.File]::ReadAllText($watermark))
        AssertEq 'T2 the watermark records the commit that was TAGGED, not HEAD' 'abcdef1' $tMark.Commit
    } finally {
        [IO.File]::WriteAllText($fakePublish, $savedFake)
    }

    "== U. manual pre-release checks are named, never a gate (T1451) =="
    # The IME checklist needs a Microsoft IME, which this box deliberately does
    # not have, and nothing asked anyone to run it. Now a release line OWES it
    # until a pass is recorded, and the owed line is printed where a person
    # reads: the publish log as a release is cut, and -Status (the digest's
    # source). It must never hold a publish back.
    . (Join-Path $Repo 'scripts\lib\ManualChecks.ps1')
    AssertEq 'U1 a win-v tag maps to its release line' '1.37' (Get-ReleaseLine 'win-v1.37.12')
    AssertEq 'U1 a Mac tag maps to the same line' '1.37' (Get-ReleaseLine 'v1.37.0')
    AssertEq 'U1 anything else is no line' '' (Get-ReleaseLine 'nightly')
    $uRuns = @(ConvertFrom-ManualCheckText '{"runs":[{"check":"ime","line":"1.37","date":"2026-11-01","result":"fail","note":"T9"},{"check":"ime","line":"1.36","date":"2026-10-01","result":"pass","note":""}]}')
    AssertEq 'U2 the record reads every run' 2 $uRuns.Count
    Assert 'U3 a FAIL does not discharge its line, and an older line''s pass does not carry forward' (Get-ManualCheckVerdict -Runs $uRuns -Check 'ime' -Line '1.37').Owed
    Assert 'U4 a pass on the line discharges it' (-not (Get-ManualCheckVerdict -Runs $uRuns -Check 'ime' -Line '1.36').Owed)
    AssertEq 'U5 an unreadable record is no runs - owed, the safe direction' 0 @(ConvertFrom-ManualCheckText '{not json').Count
    foreach ($c in (Get-ManualCheckCatalog)) {
        Assert "U6 the $($c.Name) checklist the reminder points at exists" (Test-Path -LiteralPath (Join-Path $Repo $c.Doc) -PathType Leaf)
    }
    $repoRecord = Get-ManualCheckDefaultPath $Repo
    $repoRecordOk = $false
    try { $null = [IO.File]::ReadAllText($repoRecord) | ConvertFrom-Json; $repoRecordOk = $true } catch { }
    Assert 'U6 the committed record file exists and parses' $repoRecordOk

    $mc = Join-Path $sandbox 'manual-checks.json'
    $manualCli = Join-Path $Repo 'scripts\manual-check.ps1'
    Remove-Item -LiteralPath $watermark, $ranMarker, $requestFile, $mc -Force -ErrorAction SilentlyContinue
    $u7 = Invoke-Decider -Extra @('-Check', '-ManualChecksPath', $mc) -DockerCode 0 -GhCode 0
    AssertEq 'U7 a due -Check with the check owed still says it would publish' 10 $u7.Exit
    AssertMatch 'U7 and the publish log names the checklist and that it is deferred' 'MANUAL CHECK OWED: ime .*windows-parity-ime-manual\.md.*Deferred - it never blocks a publish' $u7.Text
    $uLine = if ($u7.Text -match 'recorded for the (\d+\.\d+) line') { $Matches[1] } else { '' }
    AssertMatch "U7 for the line of the version being published ($uLine)" ('win-v' + [regex]::Escape($uLine) + '\.\d+') $u7.Text

    # The real run, not a check: owed, and the publisher still runs.
    $u8 = Invoke-Decider -Extra @('-ManualChecksPath', $mc) -DockerCode 1 -GhCode 0
    AssertEq 'U8 an owed check does not stop a real publish' 10 $u8.Exit
    Assert 'U8 the publisher ran' (Test-Path -LiteralPath $ranMarker)
    AssertMatch 'U8 and its log carried the reminder' 'MANUAL CHECK OWED: ime' $u8.Text
    Remove-Item -LiteralPath $ranMarker -Force -ErrorAction SilentlyContinue

    # -Status is what the morning digest pastes from.
    $u9 = Invoke-Decider -Extra @('-Status', '-ManualChecksPath', $mc) -DockerCode 0 -GhCode 0
    AssertEq 'U9 -Status exits 0' 0 $u9.Exit
    AssertMatch 'U9 and names the owed check for the release it reports' "MANUAL CHECK OWED: ime .*the $([regex]::Escape($uLine)) line" $u9.Text

    # Refusals write nothing.
    $u10 = & powershell -NoProfile -ExecutionPolicy Bypass -File $manualCli record -Check ime -Result fail -Version $uLine -Path $mc
    AssertEq 'U10 a FAIL with no -Note naming its task is refused' 1 $LASTEXITCODE
    $u10b = & powershell -NoProfile -ExecutionPolicy Bypass -File $manualCli record -Check nope -Result pass -Version $uLine -Path $mc
    AssertEq 'U10 an unknown check is refused' 1 $LASTEXITCODE
    Assert 'U10 and neither refusal wrote the record' (-not (Test-Path -LiteralPath $mc))

    # Recording a pass for the line discharges it, in both places.
    $u11 = & powershell -NoProfile -ExecutionPolicy Bypass -File $manualCli record -Check ime -Result pass -Version $uLine -Path $mc -Date '2026-09-01' -Note 'harness'
    AssertEq 'U11 record exits 0' 0 $LASTEXITCODE
    AssertMatch 'U11 and says what it recorded' "RECORDED: ime PASS for the $([regex]::Escape($uLine)) line" ($u11 -join "`n")
    $u12 = Invoke-Decider -Extra @('-Status', '-ManualChecksPath', $mc) -DockerCode 0 -GhCode 0
    AssertMatch 'U12 -Status now reads the line as passed' "MANUAL CHECK OK: ime passed for the $([regex]::Escape($uLine)) line on 2026-09-01" $u12.Text
    Assert 'U12 and owes nothing' ($u12.Text -notmatch 'MANUAL CHECK OWED')

    "== W. a failed notes commit names its reason and retries once (T2908) =="
    # 2026-11-10: win-v1.54.11's notes commit failed (guard exit 6) and the
    # publish log said nothing more - the guard's lines went to a detached
    # console. Driven against a sandbox repo with a bare remote and a stand-in
    # guard, so nothing here touches this repo or origin.
    . (Join-Path $Repo 'scripts\lib\ReleaseNotesCommit.ps1')
    $wr = Join-Path $sandbox 'notes-repo'
    $wb = Join-Path $sandbox 'notes-remote.git'
    & git init -q --bare $wb 2>&1 | Out-Null
    & git init -q $wr 2>&1 | Out-Null
    function WGit { & git -C $wr -c user.email=t@t -c user.name=t @args 2>&1 | Out-Null }
    [IO.File]::WriteAllText((Join-Path $wr 'a.txt'), 'a')
    WGit add -A; WGit commit -q -m base; WGit remote add origin $wb; WGit push -q origin HEAD:refs/heads/main
    WGit fetch -q origin
    $wBase = (& git -C $wr rev-parse HEAD).Trim()
    $wCount = Join-Path $sandbox 'w-guard-count.txt'
    $wGuard = Join-Path $sandbox 'w-guard.ps1'
    $wMsg = Join-Path $sandbox 'w-msg.txt'
    function Write-WGuard([string]$Body) {
        Set-Content -LiteralPath $wGuard -Encoding ASCII -Value @"
param([string]`$Verb, [string]`$Repo, [string]`$Paths, [string]`$MessageFile)
`$n = 0; if (Test-Path -LiteralPath '$wCount') { `$n = [int](Get-Content -LiteralPath '$wCount') }
`$n++; Set-Content -LiteralPath '$wCount' -Value `$n
if (-not (Test-Path -LiteralPath `$MessageFile)) { 'ERROR message file missing'; exit 2 }
$Body
"@
    }
    # W1: always fails with no commit -> retried once, reason in the lines.
    Write-WGuard @"
'staging notes'
'ERROR git add failed:'
'fatal: Unable to create index.lock: File exists.'
exit 6
"@
    Remove-Item -LiteralPath $wCount -ErrorAction SilentlyContinue
    'msg' | Set-Content -LiteralPath $wMsg
    $w1 = Invoke-ReleaseNotesCommit -Repo $wr -Guard $wGuard -Paths @('n.json') -MessageFile $wMsg -BaseHash $wBase -RetryDelaySeconds 0
    $w1Text = $w1.Lines -join "`n"
    Assert 'W1 a guard that never commits is not shipped' (-not $w1.Shipped)
    AssertEq 'W1 and was tried exactly twice' 2 $w1.Attempts
    AssertEq 'W1 the stand-in guard really ran twice' '2' ((Get-Content -LiteralPath $wCount) -join '')
    AssertEq 'W1 the tag falls back to the pushed base' $wBase $w1.Hash
    AssertMatch 'W1 the retry is named, with the reason' 'NOTES RETRY: guard exit 6 with no commit made \(fatal: Unable to create index\.lock' $w1Text
    AssertMatch 'W1 the guard''s error lines are carried as NOTES lines' '(?m)^NOTES GUARD: fatal: Unable to create index\.lock' $w1Text
    Assert 'W1 and every line is one daily-publish logs' (@($w1.Lines | Where-Object { $_ -notmatch '^NOTES ' }).Count -eq 0)

    # W2: fails once, then commits and pushes -> shipped on the retry.
    Write-WGuard @"
if (`$n -eq 1) { 'ERROR the commit hold is held by another session'; exit 6 }
[IO.File]::WriteAllText((Join-Path `$Repo 'n.json'), '{}')
& git -C `$Repo -c user.email=t@t -c user.name=t add n.json 2>&1 | Out-Null
& git -C `$Repo -c user.email=t@t -c user.name=t commit -q -F `$MessageFile 2>&1 | Out-Null
& git -C `$Repo push -q origin HEAD:refs/heads/main 2>&1 | Out-Null
& git -C `$Repo fetch -q origin 2>&1 | Out-Null
Remove-Item -LiteralPath `$MessageFile
exit 0
"@
    Remove-Item -LiteralPath $wCount -ErrorAction SilentlyContinue
    'msg' | Set-Content -LiteralPath $wMsg
    $w2 = Invoke-ReleaseNotesCommit -Repo $wr -Guard $wGuard -Paths @('n.json') -MessageFile $wMsg -BaseHash $wBase -RetryDelaySeconds 0
    Assert 'W2 a transient failure ships on the retry' $w2.Shipped
    AssertEq 'W2 after two attempts' 2 $w2.Attempts
    Assert 'W2 the tag goes on the new notes commit' ($w2.Hash -and $w2.Hash -ne $wBase)
    AssertMatch 'W2 the retry is still named' 'NOTES RETRY: guard exit 6' ($w2.Lines -join "`n")
    Assert 'W2 and no failure tail is reported' (($w2.Lines -join "`n") -notmatch 'NOTES GUARD')

    # W3: commits but the push fails -> NOT retried (a second commit would only
    # say "no commit was created"), and named.
    $w3Base = (& git -C $wr rev-parse HEAD).Trim()
    Write-WGuard @"
[IO.File]::WriteAllText((Join-Path `$Repo 'n2.json'), '{}')
& git -C `$Repo -c user.email=t@t -c user.name=t add n2.json 2>&1 | Out-Null
& git -C `$Repo -c user.email=t@t -c user.name=t commit -q -F `$MessageFile 2>&1 | Out-Null
'ERROR push failed:'
'! [rejected] HEAD -> main (fetch first)'
exit 6
"@
    Remove-Item -LiteralPath $wCount -ErrorAction SilentlyContinue
    'msg' | Set-Content -LiteralPath $wMsg
    $w3 = Invoke-ReleaseNotesCommit -Repo $wr -Guard $wGuard -Paths @('n2.json') -MessageFile $wMsg -BaseHash $w3Base -RetryDelaySeconds 0
    Assert 'W3 a commit whose push failed is not shipped' (-not $w3.Shipped)
    AssertEq 'W3 and is not retried' 1 $w3.Attempts
    AssertEq 'W3 the tag stays on the pushed base' $w3Base $w3.Hash
    AssertMatch 'W3 the push rejection is in the NOTES lines' '(?m)^NOTES GUARD: ! \[rejected\]' ($w3.Lines -join "`n")

    # W4: the publish log carries those lines (daily-publish logs ^NOTES).
    $savedFakeW = [IO.File]::ReadAllText($fakePublish)
    try {
        Remove-Item -LiteralPath $watermark, $ranMarker, $requestFile -Force -ErrorAction SilentlyContinue
        Set-Content -LiteralPath $fakePublish -Encoding ASCII -Value @"
param([string]`$Version = '', [switch]`$DryRun)
Set-Content -LiteralPath '$ranMarker' -Value `$Version
Write-Host 'NOTES NOT SHIPPED: the notes commit did not reach origin (guard exit 6, 2 attempt(s))'
Write-Host 'NOTES GUARD: fatal: Unable to create index.lock: File exists.'
Write-Host "== pushed win-v`$Version (abcdef1) to origin =="
exit 0
"@
        $w4 = Invoke-Decider -Extra @() -DockerCode 1 -GhCode 0 -At '2026-09-26T18:00:00'
        AssertEq 'W4 the publish still goes out' 10 $w4.Exit
        AssertMatch 'W4 and the publish log names the guard''s reason' '\d{2}:\d{2}:\d{2} NOTES GUARD: fatal: Unable to create index\.lock' $w4.Text
    } finally {
        [IO.File]::WriteAllText($fakePublish, $savedFakeW)
    }

    # LG7/LG8 score the whole harness run from both sides: every decider run
    # above passed this sandbox's watermark, so the fixture log holds their
    # lines and the real log holds none naming the sandbox. A path, not a line
    # count: lane a's real publish runs keep writing the real log meanwhile.
    "== LG. live: this run's lines stayed out of the real log =="
    # A reason no real run could ever log, so its absence from the real log is
    # evidence and not luck (the pre-T1726 decider wrote it there verbatim).
    $lgTag = 'T1726-fixture-' + [guid]::NewGuid().ToString('N').Substring(0, 12)
    $null = Invoke-Decider -Extra @('-Request', '-Reason', $lgTag) -DockerCode 0 -GhCode 0
    Remove-Item -LiteralPath $requestFile -Force -ErrorAction SilentlyContinue
    $lgFixtureLog = $watermark + '.log'
    Assert 'LG7a the fixture log carries the tagged request line' (
        (Test-Path -LiteralPath $lgFixtureLog) -and ((Get-Content -LiteralPath $lgFixtureLog -Raw).Contains($lgTag)))
    Assert 'LG7 the fixture log beside the sandbox watermark holds this run''s lines' (
        (Test-Path -LiteralPath $lgFixtureLog) -and ((Get-Content -LiteralPath $lgFixtureLog -Raw) -match 'NOT DUE|SKIP|PUBLISH'))
    $lgRealLog = Join-Path $env:TEMP 'ghoztty-daily-publish.log'
    $lgRealText = ''
    if (Test-Path -LiteralPath $lgRealLog) {
        $fs = [IO.File]::Open($lgRealLog, 'Open', 'Read', 'ReadWrite')
        try { $lgRealText = (New-Object IO.StreamReader($fs)).ReadToEnd() } finally { $fs.Dispose() }
    }
    Assert "LG8 and the real $lgRealLog names nothing from this sandbox" (
        $lgRealText.IndexOf($lgTag, [StringComparison]::Ordinal) -lt 0 -and
        $lgRealText.IndexOf((Split-Path -Leaf $sandbox), [StringComparison]::OrdinalIgnoreCase) -lt 0)
    Complete-TestBody
} finally {
    Remove-Item -LiteralPath $sandbox -Recurse -Force -ErrorAction SilentlyContinue
}

# A clean green run stamps the files this harness covers (T783). The negative
# control scores its checks inverted, so it never stamps.
if ($script:failures -eq 0 -and -not $NegativeControl) {
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $Repo 'scripts\guard-due.ps1') `
        update -Guard daily-publish -Repo $Repo 2>&1 | ForEach-Object { "  $_" }
}

""
Write-TestVerdict -Label 'T1220 ACCEPTANCE' -Pass $script:passes -Fail $script:failures
