<#
.SYNOPSIS
  Query and create Windows-parity tasks stored one-file-per-task under
  docs/design/windows-parity-tasks/.

.DESCRIPTION
  Replaces the single-file state table. Each task is <id>.md with YAML
  frontmatter (id, title, order, deps, status, commits, seat, priority) plus a Summary
  and optional Details body. One file per task means two agents can add and
  edit tasks concurrently without touching the same file.

  SEATS (T344). A task's `seat:` says which box can actually do it: `win` (the
  Windows box, and the default when the field is absent), `mac` (needs a macOS
  build/run), or `any`. `next` and `list` filter on it so the Windows loop is
  never handed a task whose validation starts "Mac regression build" - which is
  a permanent stall, since `next` is a pure function of the files.

  ASCII-only by design (PS 5.1 on this box mangles non-ASCII on rewrite).

  EVERY STATUS CHANGE IS JOURNALED (T564). `set-status` appends the transition
  ("status: blocked(...) -> todo") to the task's own `## Progress log`, with
  `-SourceNote` naming whoever asked for it. A status flip is what puts work in
  the queue and takes it out, and it used to be the one edit that left no trace:
  on 2026-08-07 a one-click reopen of T443's armed watch was indistinguishable
  from an evidence-backed one, and it also discarded the `blocked(reason)` text.
  The note preserves the old status verbatim, reason included. `-NoNote` opts a
  bulk normalisation pass out; nothing else should.

  AND IT IS ALWAYS ATTRIBUTED (T861). Omitting `-SourceNote` no longer means an
  anonymous line: the journal falls back to a source synthesized from the user,
  the parent process and the working directory ("by cli: David, from pwsh, in
  ghoztty"). The CLI was the last writer that could edit the queue and leave a
  whodunit behind; a reopen that cost the following turn its opening minutes is
  why that matters. The fallback is attribution, not evidence - the un-block
  gate below still demands a real `-SourceNote`.

  UN-BLOCKING NEEDS EVIDENCE (T892). Moving a task OUT of `blocked(...)` is the
  transition that puts work back in front of the loop, and it asserts something
  nobody checked: that the park condition is now satisfied. `set-status`
  therefore refuses that transition without `-SourceNote` saying what was
  checked, and prints the task's `unblock:` text so the caller sees the
  condition they are claiming. Every other transition is untouched.

  IS THIS TASK STILL TRUE? (T404). A todo is a claim about the code made on the
  day it was filed, and nothing re-checked it: T98 was handed out fourteen days
  after T41 had already fixed its defect at the source. `next` now prints the
  filing date and any commits that have touched the files the task itself names
  since, and `stale-scan` asks the same question of the whole queue - ranked by
  a later commit having NAMED the task by id, then oldest first. Both are
  prompts to verify, never verdicts.

  AND IS IT ALREADY FILED? (T651). `new` used to allocate an id and write a
  file with no lookup of any kind, so the same defect could be filed three
  times - the T400 stale-debounce flake went in as T615, then T643, then T649
  on consecutive days, each by a turn that had just watched the lane go red and
  had no cheap way to ask "is this known?". `new` now NAMES existing tasks
  whose titles look like the one being filed, before it writes anything, and
  `similar` asks that question on its own. It warns and never blocks: a false
  positive that refused to file would lose a mid-turn report, which is worse
  than a duplicate.

  AND IS IT STILL THE SIZE IT SAYS? (T1474). A card can be right about the
  defect and wrong about the job: T676 found `hero-nav.ps1:464-465` moved to
  `:488-489`, "the one other file" become one of three, and "roughly twenty
  sites" grown to 55. `next` now prints a ROT: line for every quoted
  `path:line` whose lines moved or changed since the card quoted them, and for
  every count/uniqueness claim over a directory that has changed since it was
  written; `rot-scan` sweeps the queue for the daily triage. Reports, never
  gates (scripts\lib\CardRot.ps1).

  AND DOES ITS OWN CHECK ALREADY PASS? (T1560). The two signals above cannot
  see a sibling task that fixed the same defect without naming it: T719's whole
  Summary was one sweep whose clean run IS done, T744 fixed it two days later,
  and it sat open 34 days because nothing ever ran the sweep. A card may now
  carry `verify: "<command>"` - one read-only, fast PowerShell command line,
  run from the repo root, exit 0 = satisfied. `next` runs it for the card it
  hands out and says ALREADY SATISFIED on a pass; `stale-scan` runs every open
  card's and leads with the passes. The one verdict among these prompts, and
  still never a gate: a timeout (-VerifyTimeout, 60s) or an error is reported,
  and the pick goes on (scripts\lib\TaskVerify.ps1).

  TWO LANES, ONE QUEUE (T1981). A second loop LANE runs in its own worktree,
  and both used to decide from their own copy of the task files - so both
  claimed the head of the queue and both minted the same next id. The facts
  they must agree on now live in scripts\lib\LoopLedger.ps1's ledger outside
  every worktree: `next` skips (and never RESUMEs) a task another live lane
  holds, `-Claim` is an atomic check-and-set there, and `new` allocates past
  the ledger's high-water mark. `ledger` prints it. GHOZTTY_LOOP_LEDGER=off
  turns it off; a -TaskDir fixture run leaves it off unless
  GHOZTTY_LOOP_LEDGER names a ledger, so no harness ever writes the real one.

.EXAMPLE
  scripts\parity-tasks.ps1 list -Status todo
  scripts\parity-tasks.ps1 stale-scan -Top 40
  scripts\parity-tasks.ps1 next
  scripts\parity-tasks.ps1 next -Seat mac
  scripts\parity-tasks.ps1 show T144
  scripts\parity-tasks.ps1 new -Title "Fix the thing" -Deps T73,T94 -Tags fix,polish
  scripts\parity-tasks.ps1 new -Title "The installer dies" -UserReport -Tags fix
  scripts\parity-tasks.ps1 new -Title "No pane still writes X" -Verify "if (git grep -q 'X') { exit 1 }"   # T1560
  scripts\parity-tasks.ps1 set-priority T144 -Priority P0 -UserReport
  scripts\parity-tasks.ps1 note T144 -Text "caption_layout re-pinned; next: slab fills"
  scripts\parity-tasks.ps1 set-order T377 -Order 2
  scripts\parity-tasks.ps1 set-order T500 -Order 2.5   # inject without renumbering
  scripts\parity-tasks.ps1 set-tags T503 -Tags infra,docs
  scripts\parity-tasks.ps1 set-tags T503 -Tags polish -Add
  scripts\parity-tasks.ps1 guard-ack T1164 -Guard suite-run   # T1165: one red guard, owned
  scripts\parity-tasks.ps1 similar -Title "the viewer pane flakes on a cold cache"
  scripts\parity-tasks.ps1 similar -All -Top 10   # T1454: duplicate clusters across the open backlog
  scripts\parity-tasks.ps1 rot-scan               # T1474: open cards whose quoted lines/counts rotted
  scripts\parity-tasks.ps1 rot-scan T1047,T736 -At c03cb4913^   # what it would have said then
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true, Position = 0)]
    [ValidateSet('list', 'next', 'show', 'new', 'set-status', 'set-priority', 'set-order', 'set-tags', 'note', 'ack-stranded', 'guard-ack', 'stale-scan', 'rot-scan', 'similar', 'validate', 'ledger')]
    [string]$Command,

    [Parameter(Position = 1)]
    [string]$Id,

    [string]$Status,

    # Category tags, for reading the tracker at a glance: which tasks are
    # user-facing vs perf vs test-only. `new -Tags fix,polish` writes them;
    # the dashboard shows them on activity cards and in the task detail view.
    # Vocabulary is closed (see $ValidTags) so the same idea cannot be spelled
    # three ways.
    [string[]]$Tags,

    # `set-tags -Add` unions with what the task already carries instead of
    # replacing it, which is the shape triage wants when it recognises one more
    # thing a task is about. Without it `set-tags` writes exactly what you
    # passed, which is the shape a correction wants.
    [switch]$Add,

    # `note` appends one timestamped line to the task's `## Progress log`.
    # The loop journals meaningful steps there (claimed, built, validated,
    # surprises) so a turn that dies mid-task leaves a trail the next turn can
    # resume from instead of a bare "in-progress" and a pile of uncommitted
    # files.
    [string]$Text,

    # Optional session/conversation id stamped into progress notes, so a stale
    # task can be traced back to the conversation that was working it.
    [string]$Session,

    # P0 severe (crash, hang, data loss, a broken feature) | P1 feature work and
    # UX polish | P2 infra and nice-to-have | P3 reviewed and deliberately last.
    # `next` picks P0 before P1 before P2 before P3, which is the whole point of
    # the field: without it the loop worked in id order and shipped whatever had
    # been logged most recently.
    [ValidateSet('P0', 'P1', 'P2', 'P3')]
    [string]$Priority,
    # The work queue's sort key: lowest goes first. Fractional on purpose, so a
    # task can be injected between two others without renumbering the tracker.
    # Absent means unordered, which sorts last.
    [Nullable[double]]$Order,
    [string[]]$Deps,
    [string]$Title,
    [string]$Summary,
    [string]$Commit,

    # Which box can do the work: win (default) | mac | linux | any. `list`/`next`
    # treat it as a filter, `new` writes it into the created file. `linux` is the
    # Linux/WSL port (docs/design/linux-port.md): a Windows `next` never hands
    # one out, since its validation needs a Linux build.
    [ValidateSet('win', 'mac', 'linux', 'any', 'all')]
    [string]$Seat,

    # `next -Claim` marks the task it hands out `in-progress` in the same
    # breath. go.md asked the loop to run `next` and then a separate
    # `set-status`, and a turn that skipped the second command left the
    # dashboard unable to name what was being worked on - which is what the
    # user saw on 2026-08-04 ("why is the loop status not getting updated").
    # Picking a task and claiming it are one act; making them one command is
    # the only version that cannot be half-done. Off by default so `next`
    # stays a read-only question.
    [switch]$Claim,

    # Who or what asked for a `set-status`, in words a reader will understand
    # ("dashboard: Mark unblocked", "daily triage sweep"). It is appended to the
    # transition's progress-log entry. Optional for most transitions, because
    # the transition is journaled either way - this only says whose hand was on
    # it. REQUIRED when a `set-status` moves a task out of `blocked(...)`, where
    # the flip claims a park condition is satisfied and the note is the only
    # place that claim can be checked (T892).
    [string]$SourceNote,

    # Suppress the progress-log entry `set-status` writes. Exists for a bulk
    # normalisation pass that would otherwise stamp a note into two hundred
    # files; it is NOT for ordinary use, because a status flip with no receipt
    # is the exact defect T564 fixed. It is also the bulk hatch past T892's
    # un-block gate, and prints that it was used when it takes it.
    [switch]$NoNote,

    # T1315. This task exists because a USER told us about it - a report in
    # the terminal, a screenshot, "it did the thing again". `new -UserReport`
    # writes `user-report: true` into the file, `set-priority -UserReport`
    # adds it to a task triage discovers came from one, and `set-status done`
    # on such a task files the publish request itself (T1294) so the fix
    # actually reaches the person who reported it instead of waiting for the
    # next daily release. The flag is the whole mechanism: without it, "ask
    # for a release" is a step a turn has to REMEMBER, and the failure mode of
    # forgetting is the user re-reporting a bug we already fixed.
    [switch]$UserReport,

    # Escape hatch so the acceptance script can drive a fixture directory
    # instead of the real tracker (same idea as GHOSTTY_HOST_DEFAULTS).
    [string]$TaskDir,

    # `validate` also asks scripts\guard-due.ps1 whether an acceptance harness
    # has gone unrun since the code it covers changed (T783) - this is the
    # pre-commit gate every turn runs, so it is where that question has teeth.
    # The hatch is for the genuinely stuck case (a harness that cannot run on
    # this box at all); it PRINTS that it was used, so a commit made under it
    # can be explained rather than silently excused.
    [switch]$NoGuardDue,

    # `guard-ack <Tid> -Guard <name>` (T1165): the ONE guard being handed to
    # that task. The narrow alternative to -NoGuardDue for a harness that runs
    # fine and is genuinely red for a defect already filed.
    [string]$Guard,

    # `validate` also asks scripts\git-commit-guard.ps1 whether this branch is
    # ahead of its upstream (T1057) - a commit that never left the box is
    # invisible to the other seat and dies with the box. Same hatch shape as
    # -NoGuardDue, for the genuinely stuck case (no network), and it PRINTS
    # that it was used.
    [switch]$NoPushCheck,

    # `validate` also asks scripts\ci-status.ps1 what the build machine
    # concluded about the commit this branch is sitting on (T1219) - the loop
    # pushes every turn and, until this gate, never read the answer. Same hatch
    # shape as the two above, and it exists because a run can be red for a
    # reason that is not this turn's (a flaky runner, a red commit somebody
    # else pushed, no network); it PRINTS that it was used.
    [switch]$NoCiCheck,

    # `new` warns when an existing task's title looks like the one being filed
    # (T651), and `similar` asks that question on its own. The threshold is a
    # cosine over idf-weighted title tokens; it is exposed so the acceptance
    # script can probe either side of the line, not because a turn should tune
    # it. `-NoSimilarCheck` is for a caller that knows it is filing a
    # deliberate near-twin (a split's children, a mac/win pair) and does not
    # want the noise - it never blocks either way.
    [Nullable[double]]$MinScore,
    [switch]$NoSimilarCheck,

    # `similar -All` (T1454) scores every OPEN task against every other and
    # reports the duplicate clusters, biggest first - the backlog-wide version
    # of the filing-time check. `-Top` caps how many clusters print.
    [switch]$All,

    # `stale-scan` prints the N most-suspect todos (T404). The whole queue is
    # 400+ files, and a sweep that dumps all of them is a re-derivation rather
    # than a report.
    [int]$Top = 25,

    # `rot-scan -At <rev>` (T1474) reads every card, and the code it quotes, as
    # they stood at that revision: "what would this have said the day T676
    # swept?" is how the check is proved against the cards it was built from.
    [string]$At,

    # T1560. A card's `verify:` check - one read-only command whose exit 0
    # means the card is already satisfied - is run by `next` for the card it
    # hands out and by `stale-scan` for every open card. The timeout is what
    # holds a check to "fast"; `-NoVerify` asks the question without running
    # anything (a fixture run, a box where the checks cannot run).
    [int]$VerifyTimeout = 60,
    [switch]$NoVerify,
    # `new -Verify "<command>"` writes the card's `verify:` line at filing.
    [string]$Verify
)

$ErrorActionPreference = 'Stop'

$RepoRoot = Split-Path -Parent $PSScriptRoot
# Whether the CALLER named a task directory, remembered before the default
# fills the parameter in. `validate` needs the distinction: a fixture run is
# somebody testing this script, the default is the loop's pre-commit gate.
$TaskDirGiven = [bool]$TaskDir
if (-not $TaskDir) {
    $TaskDir = Join-Path $RepoRoot 'docs\design\windows-parity-tasks'
}

if (-not (Test-Path $TaskDir)) {
    throw "Task directory not found: $TaskDir"
}

# The cross-lane claim ledger (T1981). Off for a -TaskDir fixture run unless
# the caller names a ledger: a harness claiming fixture T3 must never make the
# real loop skip the real T3.
. (Join-Path $PSScriptRoot 'lib\LoopLedger.ps1')
$LedgerOn = [bool](Get-LedgerPath) -and -not ($TaskDirGiven -and -not $env:GHOZTTY_LOOP_LEDGER)
# The worktree's lane LETTER (a, b, ...), which a task's `lane:` field names.
# Not Get-ThisLane: the ledger's lane name can be a full worktree path.
. (Join-Path $PSScriptRoot 'lib\LoopLane.ps1')
# Card rot (T1474): quoted line refs and counts re-checked against the code.
. (Join-Path $PSScriptRoot 'lib\CardRot.ps1')
# A card's own `verify:` check (T1560).
. (Join-Path $PSScriptRoot 'lib\TaskVerify.ps1')
$script:ThisLaneId = $null
function Get-ThisLaneId {
    if (-not $script:ThisLaneId) { $script:ThisLaneId = Get-LoopLaneId -Repo $RepoRoot }
    return $script:ThisLaneId
}
function Test-LaneMatch {
    param([string]$TaskLane)
    return (-not $TaskLane) -or ($TaskLane -eq (Get-ThisLaneId))
}
$script:ThisLane = $null
function Get-ThisLane {
    if (-not $script:ThisLane) { $script:ThisLane = Get-LedgerLane -Root $RepoRoot }
    return $script:ThisLane
}

# The seat a file with no `seat:` field belongs to. Absent means win, so the
# field is optional forever and every pre-T344 task file keeps working.
$DefaultSeat = 'win'
$ValidSeats = @('win', 'mac', 'linux', 'any')

# The seat THIS worktree's selector works when -Seat is not given: the lane's
# (LoopLane.ps1 Get-LoopLaneSeat - lane 'l' is the Linux lane, every other lane
# is `win`). Distinct from $DefaultSeat, which is what a task file with no
# `seat:` field MEANS and stays `win` in every lane.
function Get-ThisSeat { return (Get-LoopLaneSeat (Get-ThisLaneId)) }

# The priority a `new` task gets when none is given. P1 is "feature work and
# polish", which is what most parity tasks are; something severe or something
# merely nice gets said out loud with -Priority.
#
# P3 is "reviewed, real, and deliberately behind everything else" (T345). It
# exists because that sentence had no spelling: an absent priority sorts last
# too, but it MEANS "nobody has looked at this", which is the opposite claim,
# and `order:` cannot say it either - an unplaced task ranks MaxValue, so any
# number you write pulls the task AHEAD of every unordered one in its band.
# Two authors independently wrote `priority: "P3"` anyway (T499, T551) and it
# was silently blanked to untriaged, which is why an out-of-set value is now a
# validate failure rather than a quiet normalisation.
$DefaultPriority = 'P1'
$ValidPriorities = @('P0', 'P1', 'P2', 'P3')

# The milestone the convergence number counts (go.md step 0.6). Inside a
# priority band its members sort ahead of everything else (T1722): `next` used
# to rank a band by `order:` and then id alone, so on 2026-09-23 the loop closed
# 35 tasks, 8 of them M1, while 43 M1 P2s waited behind 350 older non-M1 P2s.
# Keep in step with the dashboard's convergence card (task-dashboard.js).
$CurrentMilestone = 'M1'

# The closed tag vocabulary. feature/fix/polish are the user-facing bands;
# perf/test/infra/docs/security are the internal ones. Closed on purpose:
# an open vocabulary grows "tests", "testing" and "test-quality" for one idea,
# and then no filter matches all three.
$ValidTags = @('feature', 'fix', 'polish', 'perf', 'test', 'infra', 'docs', 'security')

# ---------------------------------------------------------------- parsing ---

function ConvertFrom-Frontmatter {
    param([string]$Path)

    $text = [System.IO.File]::ReadAllText($Path)
    if ($text -notmatch '(?s)^---\r?\n(.*?)\r?\n---') { return $null }
    $fm = $Matches[1]

    $get = {
        param($key)
        if ($fm -match "(?m)^$key`:\s*(.*)$") { return $Matches[1].Trim() }
        return ''
    }

    $parseList = {
        param($raw)
        if ([string]::IsNullOrWhiteSpace($raw) -or $raw -eq '[]' -or $raw -eq 'null') { return @() }
        try { return @($raw | ConvertFrom-Json) } catch { return @() }
    }

    $unquote = {
        param($raw)
        if ([string]::IsNullOrWhiteSpace($raw) -or $raw -eq 'null') { return '' }
        try { return [string]($raw | ConvertFrom-Json) } catch { return $raw.Trim('"') }
    }

    # `order:` is a bare number, not a quoted string, so it parses on its own.
    # Anything unparseable is treated as absent rather than as 0 — a typo must
    # not silently promote a task to the head of the queue.
    $parseOrder = {
        param($raw)
        if ([string]::IsNullOrWhiteSpace($raw) -or $raw -eq 'null') { return $null }
        $d = 0.0
        if ([double]::TryParse($raw.Trim(), [ref]$d)) { return $d }
        return $null
    }

    $seat = & $unquote (& $get 'seat')
    if (-not $seat) { $seat = $DefaultSeat }

    # Absent priority means untriaged. It sorts AFTER every band rather than
    # defaulting to the middle: a task nobody has ranked should not outrank one
    # somebody deliberately called P2.
    #
    # An out-of-set value still reads as untriaged for sorting - a garbled band
    # must not seize a queue position - but the RAW text is kept so `validate`
    # can name it. Before T345 the blanking was the whole story, so `P3` looked
    # exactly like a task nobody had triaged and nothing ever said otherwise.
    $priorityRaw = & $unquote (& $get 'priority')
    $priority = $priorityRaw
    if ($priority -notin $ValidPriorities) { $priority = '' }

    [PSCustomObject]@{
        Id           = & $get 'id'
        Title        = & $unquote (& $get 'title')
        Order        = & $parseOrder (& $get 'order')
        Deps         = & $parseList (& $get 'deps')
        Status       = & $unquote (& $get 'status')
        Commits      = & $parseList (& $get 'commits')
        Seat         = $seat
        Priority     = $priority
        PriorityRaw  = $priorityRaw
        TriageReason = & $unquote (& $get 'triage-reason')
        Tags         = & $parseList (& $get 'tags')
        Milestone    = & $unquote (& $get 'milestone')
        # What has to be TRUE before this task comes back into the queue, in the
        # parker's own words (the dashboard has rendered it on blocked cards
        # since T564's follow-ups). `set-status` reads it so an un-block can
        # restate the condition the caller is claiming is satisfied - see T892.
        Unblock      = & $unquote (& $get 'unblock')
        # T1315. Did a USER report this? A closed user report is not done from
        # where they are standing until the fix has SHIPPED, so `set-status
        # done` on one files a publish request and `validate` fails a closed
        # one that never did. Absent means no, which keeps the field optional
        # forever and every pre-T1315 file valid.
        UserReport   = ((& $unquote (& $get 'user-report')) -match '^(?i:true)$')
        # The one loop LANE that can do this task (`lane: "a"`), for work a
        # lane-scoped script refuses anywhere else - delivery, publishing.
        # Absent means any lane. Before it, T2174 (deliver; lane b exits 6) was
        # the head of lane b's queue, and handing it back to `todo` as its own
        # Validation said to just made the next `next -Claim` hand it out again.
        Lane         = (& $unquote (& $get 'lane')).ToLowerInvariant()
        # T3073. A parked task's own way back into the queue: a date
        # (`requeue-after: "YYYY-MM-DD"`) and/or a count of closed tasks
        # (`requeue-when-closed: {"count": 10, "of": ["T1", "T5-T9"]}`). Kept
        # RAW here; Get-RequeueTrigger reads them and `validate` names a
        # malformed one, so a typo can never quietly park a task forever.
        RequeueAfterRaw  = & $unquote (& $get 'requeue-after')
        RequeueClosedRaw = (& $get 'requeue-when-closed')
        # T1560. The card's own definition of done as ONE runnable read-only
        # command (exit 0 = already satisfied). HasVerify is kept so `validate`
        # can tell "absent" from "present and empty".
        Verify       = & $unquote (& $get 'verify')
        HasVerify    = [bool]($fm -match '(?m)^verify:')
        Path         = $Path
    }
}

# Append one timestamped entry to the task's `## Progress log`, creating the
# section (at the end of the file) if it does not exist yet. Entries go at the
# END of the section so the log reads top-down chronologically.
# Every task-file write goes through here (T2521). `WriteAllText` truncates the
# file before it writes, so a writer killed in between leaves a 0-byte task
# file - which is exactly what a `| Select-Object -First 1` on this script's
# output did to T2380 on 2026-10-30 (the pipeline stop kills the child). The
# text goes to a sibling temp file first and replaces the task file in one
# rename, so a kill at any point leaves either the old file or the new one.
# T2720: the names the task folder may hold. `T<n>.md` with an optional split
# suffix (T89d1, T111a), the README, and the folder's own .gitignore (which
# keeps a writer's `*.tmp` out of a pathspec commit of this folder).
function Test-TaskFolderName {
    param([string]$Name)
    return ($Name -cmatch '^T[0-9]+[a-z0-9]*\.md$' -or $Name -ceq 'README.md' -or $Name -ceq '.gitignore')
}

function Write-TaskFileText {
    param([string]$Path, [string]$Text)
    $tmp = "$Path.$PID.tmp"
    # T2720: the `finally` below cleans up after a write that FAILS, but not
    # after a writer that is KILLED between the temp write and the swap (the
    # T2380 pipeline-stop shape) - and on 2026-11-04 that leftover was
    # committed. So each write first sweeps this file's temps whose writer
    # process is gone. A live pid's temp is left alone: it may be mid-write.
    $dir = Split-Path -Parent $Path
    $leaf = Split-Path -Leaf $Path
    foreach ($old in @(Get-ChildItem -LiteralPath $dir -Filter "$leaf.*.tmp" -Force -ErrorAction SilentlyContinue)) {
        $m = [regex]::Match($old.Name, '\.(\d+)\.tmp$')
        if (-not $m.Success -or [int]$m.Groups[1].Value -eq $PID) { continue }
        if ($null -eq (Get-Process -Id ([int]$m.Groups[1].Value) -ErrorAction SilentlyContinue)) {
            Remove-Item -LiteralPath $old.FullName -Force -ErrorAction SilentlyContinue
        }
    }
    # [NullString]::Value, not $null: PS 5.1 passes $null to a .NET string
    # parameter as "", which Replace rejects as an illegal backup path.
    try {
        [System.IO.File]::WriteAllText($tmp, $Text, (New-Object System.Text.UTF8Encoding $false))
        # Fault injection for the acceptance harness: die with the new text
        # written and the swap not yet made - the point a truncating write had
        # already emptied the task file.
        if ($env:GHOZTTY_TASKS_FAULT -eq 'edit') { throw 'injected edit failure (GHOZTTY_TASKS_FAULT=edit)' }
        if (Test-Path -LiteralPath $Path) { [System.IO.File]::Replace($tmp, $Path, [NullString]::Value) }
        else { [System.IO.File]::Move($tmp, $Path) }
    }
    finally {
        if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue }
    }
}

# T3975: the night window's requeue note, and the park it records so the
# card can be put back when the window closes with the run never started.
$script:NightRequeueMarker = 'night window open at claim time'
$script:NightRequeueParkTag = 'parked as: '

# The park to restore for a card the night window requeued, or $null. Only a
# card whose NEWEST progress-log entry is still the requeue note qualifies:
# any later entry (a claim, a note, a status change) means a turn took it up.
# The park comes from the note's `parked as:` tail; a note written before
# T3975 has none, so the last journaled `-> blocked(night window ...)`
# transition supplies it (parens balanced, since a park may nest them).
function Get-NightRequeuePark {
    param([string]$Path)
    $text = [System.IO.File]::ReadAllText($Path, [System.Text.Encoding]::UTF8)
    $m = [regex]::Match($text, '(?m)^## Progress log\s*$')
    if (-not $m.Success) { return $null }
    $log = $text.Substring($m.Index + $m.Length)
    $h = [regex]::Match($log, '(?m)^#{1,3} ')
    if ($h.Success) { $log = $log.Substring(0, $h.Index) }
    $entries = @($log -split "`r?`n" | Where-Object { $_ -match '^- ' })
    if ($entries.Count -eq 0) { return $null }
    $last = [string]$entries[$entries.Count - 1]
    if ($last.IndexOf($script:NightRequeueMarker) -lt 0) { return $null }
    $at = $last.LastIndexOf($script:NightRequeueParkTag)
    if ($at -ge 0) {
        $park = $last.Substring($at + $script:NightRequeueParkTag.Length).Trim()
        if ($park -match '^blocked\(night window\b') { return $park }
    }
    for ($i = $entries.Count - 2; $i -ge 0; $i--) {
        $e = [string]$entries[$i]
        $k = $e.LastIndexOf('-> blocked(night window')
        if ($k -lt 0) { continue }
        $s = $k + 3
        $depth = 0
        for ($j = $s; $j -lt $e.Length; $j++) {
            if ($e[$j] -eq '(') { $depth++ }
            elseif ($e[$j] -eq ')') { $depth--; if ($depth -eq 0) { return $e.Substring($s, $j - $s + 1) } }
        }
        return $null
    }
    return $null
}

function Add-ProgressNote {
    param([string]$Path, [string]$NoteText, [string]$SessionId)
    $stamp = (Get-Date).ToString('yyyy-MM-dd HH:mm')
    $who = if ($SessionId) { " [session $SessionId]" } else { '' }
    $entry = "- ${stamp}${who}: $NoteText"
    $text = [System.IO.File]::ReadAllText($Path, [System.Text.Encoding]::UTF8)
    $m = [regex]::Match($text, '(?m)^## Progress log\s*$')
    if ($m.Success) {
        # Insert before the next section heading, or at EOF.
        $after = $text.Substring($m.Index)
        $next = [regex]::Match($after.Substring($m.Length), '(?m)^#{1,3} ')
        $insertAt = if ($next.Success) { $m.Index + $m.Length + $next.Index } else { $text.Length }
        $head = $text.Substring(0, $insertAt).TrimEnd() + "`n"
        $tail = $text.Substring($insertAt)
        if ($next.Success) { $new = $head + $entry + "`n`n" + $tail.TrimStart("`r", "`n") }
        else { $new = $head + $entry + "`n" }
    }
    else {
        $new = $text.TrimEnd() + "`n`n## Progress log`n`n$entry`n"
    }
    Write-TaskFileText -Path $Path -Text $new
}

# Who is making this edit, when the caller did not say (T861). A bare
# NO PARKING ON THE USER (user, 2026-11-29: "there are far too many blocked
# items on the status page and i will never resolve them"). 84 tasks sat in
# `blocked(...)`, 60-odd of them waiting for the user to start an input-desktop
# film, sign in somewhere, run an elevated trace, reproduce a bug or install a
# release. None of them was ever going to move. A task whose remaining step
# needs a person is closed instead: `done` when what shipped is verified by
# what the loop CAN run, `skipped` with the unrun step named when it is not.
# A blocked task may wait only on an event, a date, or other tasks closing.
# Returns the matched phrase, or '' when the park is allowed.
function Get-UserParkReason {
    param([string]$Status, [string]$RawText = '')
    if ($Status -notmatch '^blocked') { return '' }
    if ($RawText -match '(?m)^blocked-on:\s*"?user\b') { return 'blocked-on: user' }
    $m = [regex]::Match($Status, "(?i)\b(needs?|waiting on|awaiting|wants)\b[^)]{0,80}?\b(the user|user's|user's|user to|a person|sign-?in|an? elevated|administrator|second machine)\b")
    if ($m.Success) { return $m.Value }
    $m = [regex]::Match($Status, '(?i)\b(waiting on|awaiting)\s+(the\s+)?user\b')
    if ($m.Success) { return $m.Value }
    return ''
}

# `set-status Tnnn -Status todo` from a shell used to journal an unattributed
# "status: a -> b": the dashboard names itself, the loop names its turn, and the
# CLI was the one path that left a whodunit. On 2026-08-15 exactly that shape
# reopened T443's armed watch and the next turn spent its opening minutes ruling
# out every other writer. Everything here is free to read - the user, the parent
# process, the directory the command was typed in - so the caller pays nothing
# for the receipt. This is journal attribution ONLY: the T892 un-block evidence
# gate still demands a real `-SourceNote`, because "David, from pwsh" is not a
# claim that a park condition was checked.
function Get-DefaultSourceNote {
    $parent = 'unknown'
    try {
        $ppid = (Get-CimInstance Win32_Process -Filter "ProcessId=$PID" -ErrorAction Stop).ParentProcessId
        if ($ppid) {
            $pp = Get-Process -Id $ppid -ErrorAction Stop
            if ($pp -and $pp.ProcessName) { $parent = $pp.ProcessName }
        }
    }
    catch { $parent = 'unknown' }

    $who = if ($env:USERNAME) { $env:USERNAME } else { 'unknown' }

    $where = ''
    try {
        $cwd = (Get-Location).Path
        if ($cwd) { $where = Split-Path -Leaf $cwd }
    }
    catch { $where = '' }

    if ($where) { "cli: {0}, from {1}, in {2}" -f $who, $parent, $where }
    else { "cli: {0}, from {1}" -f $who, $parent }
}

# Wrap a long free-text field to a readable width and indent every line, so a
# 900-character `unblock:` condition prints as a block a human can read instead
# of one console line that scrolls sideways. Returns a single multi-line string.
function Format-Indented {
    param([string]$Text, [string]$Indent = '    ', [int]$Width = 74)
    $out = @()
    foreach ($para in ($Text -split "`r?`n")) {
        $line = ''
        foreach ($word in ($para -split '\s+' | Where-Object { $_ -ne '' })) {
            if ($line -eq '') { $line = $word }
            elseif (($line.Length + 1 + $word.Length) -le $Width) { $line = "$line $word" }
            else { $out += ($Indent + $line); $line = $word }
        }
        $out += ($Indent + $line)
    }
    return ($out -join "`n")
}

# Split, trim and validate a -Tags argument (which `-File` invocation hands
# over as one comma-joined string, same as -Deps).
function Get-TagList {
    param([string[]]$Raw)
    $out = @()
    foreach ($t in $Raw) {
        foreach ($piece in ($t -split ',')) {
            $piece = $piece.Trim().ToLowerInvariant()
            if (-not $piece) { continue }
            if ($ValidTags -notcontains $piece) {
                throw "Unknown tag '$piece' (want one of: $($ValidTags -join ', '))"
            }
            $out += $piece
        }
    }
    return $out
}

# Sort key for `order:`. Unordered tasks sort after every ordered one, so
# adding a task never silently jumps the queue.
function Get-OrderRank {
    param($O)
    if ($null -eq $O) { return [double]::MaxValue }
    return [double]$O
}

# Sort key for a priority: P0 first, then P1, P2, the deliberately-parked P3,
# and untriaged last of all. Untriaged stays BEHIND P3 on purpose - "somebody
# looked and put this last" is a stronger claim than "nobody looked yet".
function Get-PriorityRank {
    param([string]$P)
    switch ($P) {
        'P0' { return 0 }
        'P1' { return 1 }
        'P2' { return 2 }
        'P3' { return 3 }
        default { return 9 }
    }
}

# Sort key for milestone membership: the current milestone's members first
# inside their priority band (T1722). It sits BELOW priority, never above it -
# an M1 P2 must not outrank a P1 somebody called more urgent - and ABOVE
# `order:`, so a hand-placed non-M1 task cannot hold the milestone back.
function Get-MilestoneRank {
    param([string]$M)
    if ($M -eq $CurrentMilestone) { return 0 }
    return 1
}

# The queue order, in ONE place (T1722). `list` and `next` used to carry two
# copies of this sort with a comment asking that they stay identical; a list
# that disagrees with the selector is how a human "verifies" the queue and is
# shown something the loop will not do. Priority, then milestone, then order,
# then id - see the long note in `next`.
function Sort-TaskQueue {
    param([object[]]$Tasks)
    return @($Tasks | Sort-Object `
        @{ Expression = { Get-PriorityRank $_.Priority } }, `
        @{ Expression = { Get-MilestoneRank $_.Milestone } }, `
        @{ Expression = { Get-OrderRank $_.Order } }, `
        @{ Expression = { [int]([regex]::Match($_.Id, '\d+').Value) } }, `
        @{ Expression = { $_.Id } })
}

# A seat can work its own tasks plus the ones marked `any`. `all` is the
# no-filter escape hatch for a human reading the whole tracker.
function Test-SeatMatch {
    param([string]$TaskSeat, [string]$Wanted)
    if ($Wanted -eq 'all') { return $true }
    return ($TaskSeat -eq $Wanted -or $TaskSeat -eq 'any')
}

# T2478: the regex that says a park text names an input-desktop run - any
# script declared `@input-desktop-exception` in test\win32\lib\TestDesktop.ps1
# (parsed by ForegroundAudit, the same reader the foreground audit enforces),
# or the words "input desktop". If the declarations cannot be read, the phrase
# alone still holds, and a warning says the names were not checked.
function Get-InputDesktopParkPattern {
    $alts = @('\binput[- ]desktop\b')
    try {
        . (Join-Path $RepoRoot 'test\win32\lib\ForegroundAudit.ps1')
        $decl = @(Get-ForegroundAuditDeclarations -Path (Join-Path $RepoRoot 'test\win32\lib\TestDesktop.ps1') |
            Where-Object { -not $_.Malformed -and $_.Script })
        foreach ($d in $decl) {
            $name = Split-Path -Leaf $d.Script
            $alts += ('(?<![\w-])' + [regex]::Escape($name))
        }
        if ($decl.Count -eq 0) { Write-Host '      WARNING: no @input-desktop-exception declarations read; idle parks checked by phrase only' }
    }
    catch { Write-Host ("      WARNING: input-desktop exceptions not read ({0}); idle parks checked by phrase only" -f $_.Exception.Message) }
    return ('(?i)(' + ($alts -join '|') + ')')
}

function Get-AllTasks {
    $tasks = @()
    foreach ($f in Get-ChildItem -Path $TaskDir -Filter 'T*.md') {
        $t = ConvertFrom-Frontmatter -Path $f.FullName
        if ($null -ne $t -and $t.Id) { $tasks += $t }
    }
    # Sort numerically by the digits, then by any letter suffix (T89 < T89a < T90).
    return $tasks | Sort-Object `
        @{ Expression = { [int]([regex]::Match($_.Id, '\d+').Value) } }, `
        @{ Expression = { $_.Id } }
}

function Get-TaskId {
    param([string]$Raw)
    if ([string]::IsNullOrWhiteSpace($Raw)) { throw 'An id is required (e.g. T144).' }
    $v = $Raw.Trim()
    # Suffixed ids are real and load-bearing: T89a, and T89f2 (a split of a split).
    if ($v -notmatch '^[Tt]\d+[a-z]?\d*$') { throw "Not a task id: $Raw" }
    return 'T' + $v.Substring(1)
}

function Get-TaskPath {
    param([string]$TaskId)
    $p = Join-Path $TaskDir "$TaskId.md"
    if (-not (Test-Path $p)) { throw "No such task: $TaskId ($p)" }
    return $p
}

function Test-Done {
    param([string]$StatusValue)
    return ($StatusValue -match '^(done|skipped)')
}

# ------------------------------------------------- guard-acks at a close ---
# T2906. guard-due.ps1 keeps one ack file per guard, naming the open task that
# owns that guard's red, and expires it the moment that task closes. That is
# right for a fix, and wrong for a DUPLICATE close: the red is still owned,
# just by the survivor - and on 2026-11-10 closing T2438 as a duplicate of
# T2300 silently re-armed overlay-zorder, so the next validate would have
# refused a commit over a red that was still filed. These find the acks a card
# owns and carry them across.
function Get-GuardAckDir {
    # Same resolution as the guard-ack verb (GHOZTTY_GUARD_DUE_REPO wins), and
    # otherwise the sibling of the task dir - which is where guard-due.ps1
    # keeps them in the real tree, and lets a fixture carry its own.
    if ($env:GHOZTTY_GUARD_DUE_REPO) {
        return (Join-Path $env:GHOZTTY_GUARD_DUE_REPO 'docs\design\windows-parity-guard-acks')
    }
    return (Join-Path (Split-Path -Parent $TaskDir) 'windows-parity-guard-acks')
}

function Get-OwnedGuardAcks {
    param([string]$TaskId)
    $dir = Get-GuardAckDir
    if (-not (Test-Path -LiteralPath $dir)) { return @() }
    $owned = @()
    foreach ($f in @(Get-ChildItem -LiteralPath $dir -Filter '*.json' -File)) {
        try { $doc = [System.IO.File]::ReadAllText($f.FullName, [System.Text.Encoding]::UTF8) | ConvertFrom-Json }
        catch { continue }
        if ($doc -and [string]$doc.task -eq $TaskId) {
            $owned += [pscustomobject]@{ Path = $f.FullName; Guard = $(if ($doc.guard) { [string]$doc.guard } else { $f.BaseName }); Doc = $doc }
        }
    }
    return $owned
}

function Get-DuplicateSurvivor {
    # `skipped(duplicate of T2300)`, `skipped(a duplicate of T2300: ...)`.
    param([string]$StatusValue)
    $m = [regex]::Match($StatusValue, '^skipped\(\s*(?:a\s+)?duplicate\s+of\s+([Tt]\d+[a-z]?\d*)\b', 'IgnoreCase')
    if (-not $m.Success) { return $null }
    return ('T' + $m.Groups[1].Value.Substring(1))
}

# T3128. A sha is only a stable name for a commit once origin has it: until
# then the next push-rebase rewrites it. T3002's fix push failed (a dirty file
# blocked the rebase), the turn recorded the local sha with `-Commit`, and the
# next guard commit rebased the fix to a new sha - so the card named a commit
# that never reached origin. Returns 'remote' (some origin ref contains it),
# 'local-only' (it exists here and no origin ref does), or 'unknown' (not a
# commit this clone has, e.g. a Mac-seat sha not fetched yet, or a repo with no
# origin refs at all) - only 'local-only' is a refusal.
function Get-CommitRemoteState {
    # The repo is the one holding the task files (the same tree in real use; a
    # test's fixture inside a sandbox clone gets that clone). Not a repo at all
    # - a -TaskDir fixture under %TEMP% - is 'unknown'.
    param([string]$Sha, [string]$Repo)
    # PS 5.1 turns a native stderr line into a terminating error under the
    # script's 'Stop', even redirected to $null ("not a git repository").
    $ErrorActionPreference = 'Continue'
    # Output is captured whole, never piped into Select-Object -First: that
    # stops the native command and leaves $LASTEXITCODE at -1 (go.md).
    if (-not $Repo) {
        $top = @(& git -C $TaskDir rev-parse --show-toplevel 2>$null)
        if ($LASTEXITCODE -ne 0 -or $top.Count -eq 0) { return 'unknown' }
        $Repo = [string]$top[0]
    }
    $full = @(& git -C $Repo rev-parse --verify --quiet "$Sha^{commit}" 2>$null)
    if ($LASTEXITCODE -ne 0 -or $full.Count -eq 0) { return 'unknown' }
    $anyRemote = @(& git -C $Repo for-each-ref --count=1 --format='%(refname)' refs/remotes/origin 2>$null)
    if ($LASTEXITCODE -ne 0 -or $anyRemote.Count -eq 0) { return 'unknown' }
    $on = @(& git -C $Repo for-each-ref --count=1 --contains ([string]$full[0]) --format='%(refname)' refs/remotes/origin 2>$null)
    # A failed ask is not evidence of absence: only a clean, empty answer refuses.
    if ($LASTEXITCODE -ne 0) { return 'unknown' }
    if ($on.Count -gt 0) { return 'remote' }
    return 'local-only'
}

# ------------------------------------------------------ scaffold body ---
# T1758. `new` writes these two placeholders when it is not given the text,
# and until this check nothing noticed when they were never replaced: T1745-
# T1747 sat in the queue for a day as a title and nothing else. One copy of
# each string, so the writer and the checker cannot drift apart.
$ScaffoldSummary = 'TODO: describe the defect or gap, the evidence, the fix, and the validation.'
$ScaffoldCriteria = '- [ ] TODO: the observable checks that prove this is done, ticked with evidence of how each was validated.'
# The Summary gate covers every open card. Until T3363 it started at T3360,
# because failing the 50 older scaffold cards at once would have wedged every
# lane's commit; T3363 wrote the last of them on 2026-12-15 and removed the
# cutoff. Placeholder validation CRITERIA are still only counted (the
# SCAFFOLD CRITERIA BACKLOG line): a claimed card gets them written in step 1.

# The text of one `## <Heading>` section, trimmed; $null when there is none.
function Get-TaskSection {
    param([string]$Text, [string]$Heading)
    $m = [regex]::Match($Text, '(?ms)^## ' + [regex]::Escape($Heading) + '[ \t]*\r?\n(.*?)(?=^## |\z)')
    if (-not $m.Success) { return $null }
    return $m.Groups[1].Value.Trim()
}

# Which halves of a card body are still the `new` scaffold: @{ Summary; Criteria }.
function Get-ScaffoldState {
    param([string]$Text)
    $s = Get-TaskSection -Text $Text -Heading 'Summary'
    $c = Get-TaskSection -Text $Text -Heading 'Validation criteria'
    return @{
        Summary  = ($null -ne $s -and $s -eq $ScaffoldSummary)
        Criteria = ($null -ne $c -and $c -eq $ScaffoldCriteria)
    }
}

# --------------------------------------------------- re-queue triggers ---
# T3073. A `blocked(...)` task can say when it comes back on its own: after a
# DATE, or once COUNT of a named set of tasks are done. Before this the only
# automatic way back was the idle-box re-queue, so the perf re-audit cadence
# (T2957 step 4: "7 days, or 10 PA tasks closed, whichever is first") lived
# in a sentence the morning triage had to remember to read.
#
# Ids in `of` may be single (`T3016`) or an inclusive range (`T3016-T3024`),
# which is how the audit docs list them. Only `done` counts as closed: a
# `skipped(duplicate ...)` PA task fixed nothing, so it must not bring the
# re-audit forward.

# Parse `requeue-when-closed`. Returns @{ Count; Ids; Error } - Error is a
# sentence when the raw value is malformed, $null when it is absent or good.
function Read-RequeueClosed {
    param([string]$Raw)
    $res = @{ Count = 0; Ids = @(); Error = $null }
    if ([string]::IsNullOrWhiteSpace($Raw) -or $Raw -eq 'null') { return $res }
    $obj = $null
    try { $obj = $Raw | ConvertFrom-Json } catch { $res.Error = 'not JSON (want {"count": N, "of": ["T1", "T5-T9"]})'; return $res }
    if ($null -eq $obj -or $null -eq $obj.count -or $null -eq $obj.of) { $res.Error = 'needs both "count" and "of"'; return $res }
    $n = 0
    if (-not [int]::TryParse([string]$obj.count, [ref]$n) -or $n -lt 1) { $res.Error = ("count '{0}' is not a whole number of 1 or more" -f $obj.count); return $res }
    $ids = New-Object System.Collections.Generic.List[string]
    foreach ($e in @($obj.of)) {
        $s = ([string]$e).Trim()
        if ($s -match '^T(\d+)$') { $ids.Add($s); continue }
        if ($s -match '^T(\d+)-T(\d+)$' -and [int]$Matches[1] -le [int]$Matches[2]) {
            foreach ($k in ([int]$Matches[1])..([int]$Matches[2])) { $ids.Add("T$k") }
            continue
        }
        $res.Error = ("'{0}' in of is not a task id or an ascending range Ta-Tb" -f $s); return $res
    }
    if ($ids.Count -eq 0) { $res.Error = 'of is empty'; return $res }
    if ($n -gt $ids.Count) { $res.Error = ("count {0} is more than the {1} task(s) in of - it can never fire" -f $n, $ids.Count); return $res }
    $res.Count = $n
    $res.Ids = @($ids)
    return $res
}

# Parse `requeue-after`. Returns @{ Date; Error } with Date a [datetime] (the
# start of that local day) or $null.
function Read-RequeueAfter {
    param([string]$Raw)
    $res = @{ Date = $null; Error = $null }
    if ([string]::IsNullOrWhiteSpace($Raw)) { return $res }
    $d = [datetime]::MinValue
    if ($Raw -notmatch '^\d{4}-\d{2}-\d{2}$' -or -not [datetime]::TryParseExact($Raw, 'yyyy-MM-dd', [System.Globalization.CultureInfo]::InvariantCulture, [System.Globalization.DateTimeStyles]::None, [ref]$d)) {
        $res.Error = ("'{0}' is not a YYYY-MM-DD date" -f $Raw); return $res
    }
    $res.Date = $d
    return $res
}

# Which re-queue trigger, if any, has fired for task $T. Returns a sentence
# naming it (for the output and the progress note), or $null. $Today is the
# local date; GHOZTTY_TEST_TODAY overrides it so the acceptance can pin one.
function Get-RequeueTrigger {
    param($T, [hashtable]$ById, [datetime]$Today)
    $after = Read-RequeueAfter $T.RequeueAfterRaw
    if ($after.Date -and $Today.Date -ge $after.Date) {
        return ("requeue-after {0} reached (today is {1})" -f $after.Date.ToString('yyyy-MM-dd'), $Today.ToString('yyyy-MM-dd'))
    }
    $closed = Read-RequeueClosed $T.RequeueClosedRaw
    if ($closed.Count -gt 0) {
        $done = @($closed.Ids | Where-Object { $ById.ContainsKey($_) -and ([string]$ById[$_].Status) -match '^done' })
        if ($done.Count -ge $closed.Count) {
            return ("requeue-when-closed reached: {0} of {1} named tasks done, {2} needed ({3})" -f $done.Count, $closed.Ids.Count, $closed.Count, ($done -join ', '))
        }
    }
    return $null
}

function Get-RequeueToday {
    $raw = $env:GHOZTTY_TEST_TODAY
    $d = [datetime]::MinValue
    if ($raw -and [datetime]::TryParseExact($raw, 'yyyy-MM-dd', [System.Globalization.CultureInfo]::InvariantCulture, [System.Globalization.DateTimeStyles]::None, [ref]$d)) { return $d }
    return (Get-Date).Date
}

# A dependency on a `skipped(split -> Ta, Tb)` parent is really a dependency on
# ALL of its children: the parent's work moved into them, it did not end (T382).
# Splitting happens BEFORE the work, so the children always have higher ids than
# the tasks that depended on the parent - resolving the parent as "done" offered
# the dependent first, every time. A non-split skip (duplicate, obsolete,
# no-op) still satisfies as before: that work genuinely ended.
#
# The status string is the only place a split is recorded, and its formats vary
# in the wild ("split -> T372, T373", "split into T189 + T190",
# "split T111a/T111b", the T89b-T89i letter-range shorthand), so children are
# extracted as id tokens rather than by parsing one arrow style.
function Get-SplitChildren {
    param([string]$StatusValue)
    if ($StatusValue -notmatch '^skipped\(\s*split\b') { return @() }
    $ids = New-Object 'System.Collections.Generic.HashSet[string]'
    # Letter ranges expand first: "T89b-T89i" (hyphen, en or em dash - built
    # from [char] codes to keep this file ASCII-only) names every child from
    # b to i, not just its two endpoints.
    $dashClass = '[' + [char]0x2013 + [char]0x2014 + '-]'
    foreach ($m in [regex]::Matches($StatusValue, ('\b[Tt](\d+)([a-z])\s*' + $dashClass + '\s*[Tt]\1([a-z])\b'))) {
        $num = $m.Groups[1].Value
        $from = [int][char]$m.Groups[2].Value[0]
        $to = [int][char]$m.Groups[3].Value[0]
        for ($i = $from; $i -le $to; $i++) { [void]$ids.Add("T$num" + [char]$i) }
    }
    # Then every plain id token, whatever the separators and prose around it.
    foreach ($m in [regex]::Matches($StatusValue, '\b[Tt]\d+[a-z]?\d*\b')) {
        [void]$ids.Add('T' + $m.Value.Substring(1))
    }
    return @($ids)
}

# A dependency on a `skipped(duplicate -> X)` / `skipped(obsolete -> X)` /
# `skipped(superseded by X)` parent is really a dependency on X (T518). The
# work did not evaporate when the card was closed: it MOVED to the task the
# skip names, exactly as a split's work moves to its children, and a dependent
# that was waiting for it is still waiting. Before this, closing a card as a
# duplicate released everything downstream of it the moment the redirect was
# written - while the task that actually owed the work sat open.
#
# Unlike a split, a redirect has exactly ONE target, and the rest of the status
# is prose that routinely names OTHER ids ("duplicate of T1189, which already
# tracks the guard; T1063 and T1187 are two more of the same"). Harvesting every
# token the way Get-SplitChildren does would block on those bystanders, so only
# the FIRST id is taken - which is the redirect target in all 74 such statuses
# in the tracker today, whatever the phrasing ("of", "->", "by", ":").
function Get-RedirectTarget {
    param([string]$StatusValue)
    if ($StatusValue -notmatch '^skipped\(\s*(dup(licate)?|obsolete|supersede[ds])\b') { return @() }
    $m = [regex]::Match($StatusValue, '\b[Tt]\d+[a-z]?\d*\b')
    if (-not $m.Success) { return @() }     # "skipped(obsolete)" with no target: genuinely ended
    return @('T' + $m.Value.Substring(1))
}

# The still-open leaves a dependency resolves to; empty means satisfied. A
# todo/in-progress/blocked dep is its own open leaf; done is satisfied; skipped
# resolves through its split children or its redirect target, recursively (a
# split of a split is normal: T89f -> T89f1/T89f2, and so is a duplicate of a
# duplicate). Unknown ids are ignored - same rule as `next`
# has always applied to a dep with no file - and the visited set makes a
# malformed cycle terminate instead of recursing forever.
function Get-OpenDeps {
    param([string]$DepId, [hashtable]$ById, [hashtable]$Visited)
    if ($Visited.ContainsKey($DepId)) { return @() }
    $Visited[$DepId] = $true
    if (-not $ById.ContainsKey($DepId)) { return @() }
    $status = $ById[$DepId].Status
    if (-not (Test-Done $status)) { return @($DepId) }
    $open = @()
    foreach ($c in (Get-SplitChildren $status)) {
        $open += @(Get-OpenDeps -DepId $c -ById $ById -Visited $Visited)
    }
    foreach ($c in (Get-RedirectTarget $status)) {
        $open += @(Get-OpenDeps -DepId $c -ById $ById -Visited $Visited)
    }
    return $open
}

# T1133: dependency CYCLES. Nothing else in the tracker can see one. Each file
# in the ring reads perfectly well on its own; `next` skips every member of it
# for "unmet deps" forever, and that skip line is indistinguishable from the
# ordinary case of waiting on work that is genuinely still open. A ring is
# therefore a permanent, silent stall - which is exactly the class of failure
# this gate exists to make loud.
#
# Reported once per ring rather than once per member, keyed on the ring's
# member set, so a two-task cycle is one line and not two. A dep naming an id
# that does not exist is skipped here and owned by DANGLING DEP above.
#
# T2689: the walk follows the SAME edges `next` follows (Get-OpenDeps), not the
# literal `deps:` lists. An open task waits on its deps; a skipped task is not
# waited on at all - a dep on it resolves to its split children or its redirect
# target - so those are its edges; a done task resolves to nothing. Walking the
# literal lists missed the commonest real ring: a split child that depends on
# its own split parent (T2666, out of the queue for a day) has no literal edge
# back, because the parent's own deps are empty. It also reported rings among
# closed tasks, which can stall nothing.
function Get-ResolvedEdges {
    param([string]$Id, [hashtable]$ById)
    $status = $ById[$Id].Status
    if (-not (Test-Done $status)) { return @($ById[$Id].Deps) }
    return @(@(Get-SplitChildren $status) + @(Get-RedirectTarget $status))
}
function Invoke-DepWalk {
    param([string]$Id, [hashtable]$ById, [System.Collections.ArrayList]$Path)
    $script:dcColor[$Id] = 1        # 1 = on the current path, 2 = finished
    [void]$Path.Add($Id)
    foreach ($d in @(Get-ResolvedEdges -Id $Id -ById $ById)) {
        if (-not $d -or -not $ById.ContainsKey($d)) { continue }
        if ($script:dcColor[$d] -eq 1) {
            $at = $Path.IndexOf($d)
            if ($at -ge 0) {
                $ring = @($Path[$at..($Path.Count - 1)])
                $key = (@($ring | Sort-Object) -join '>')
                if (-not $script:dcSeen.ContainsKey($key)) {
                    $script:dcSeen[$key] = $true
                    $script:dcCycles = @($script:dcCycles) + , $ring
                }
            }
        }
        elseif ($script:dcColor[$d] -ne 2) {
            Invoke-DepWalk -Id $d -ById $ById -Path $Path
        }
    }
    $Path.RemoveAt($Path.Count - 1)
    $script:dcColor[$Id] = 2
}
function Get-DepCycles {
    param([hashtable]$ById)
    $script:dcColor = @{}
    $script:dcCycles = @()
    $script:dcSeen = @{}
    foreach ($id in @($ById.Keys | Sort-Object)) {
        if ($script:dcColor[$id] -eq 2) { continue }
        Invoke-DepWalk -Id $id -ById $ById -Path (New-Object System.Collections.ArrayList)
    }
    return @($script:dcCycles)
}

# ------------------------------------------------------------- staleness ---
#
# "Is this task still true?" (T404). A todo is a claim about the code made on
# the day it was filed, and nothing re-checks it: T98 was handed out 14 days
# after T41 had already fixed its defect at the source, and the loop spent a
# whole context discovering that. The expensive version of the same shape is a
# task a later fix only PARTLY repaired, where the next agent implements over
# work it never read.
#
# The signal is cheap and it belongs at PICK time, not after the build: how old
# the claim is, and whether anything has touched the files the task itself
# names since it was made. It is a prompt to verify, never a verdict - a task
# whose files moved may still be entirely open, and an untouched one may have
# been fixed somewhere else. `next` prints it for the one task it hands out;
# `stale-scan` prints it for the whole queue so a sweep is a report rather than
# a re-derivation.

# The path prefixes a task body can name that mean "code this task is about".
# Anchored on real top-level directories so ordinary prose ("the src of the
# problem") cannot match, and deliberately NOT including the tracker's own
# docs\design\windows-parity-tasks\ - every task names sibling task files, and
# counting the tracker's own churn would make every task look busy.
$StalePathPattern = '(?<![\w./\\-])((?:src|scripts|test|macos|dist|include|images)[\\/][\w.\\/-]*[\w])'

# T1382. A file named the way people actually write it in prose - bare,
# `pane-banner.ps1`, no directory - matched nothing above, so a card whose only
# mentions were bare reported "0 commit(s) since touched its files": T571 was
# handed out that way while its subject had been rewritten twice. A bare token
# resolves to the ONE tracked file carrying that basename, and to nothing when
# two or more do: a wrong path buys a confident wrong CHECK FIRST, which is
# worse than silence. The lookbehind keeps it from re-matching the tail of a
# path the pattern above already took.
$StaleBareNamePattern = '(?<![\w./\\-])(\w[\w.-]*\.(?:ps1|zig|swift|md|json))(?![\w-]|\.\w)'

# The tracker's own files never count, for the same reason the path pattern
# above leaves the task dir out: every card names sibling cards and the index,
# and their churn would make every task look busy.
$StaleBareNameExcluded = '^docs/design/windows-parity-(?:tasks|digests)(?:/|[^/]*\.md$)'

# basename (case-insensitive) -> repo-relative path, or $null when ambiguous.
# One `git ls-files` per repo root per run: stale-scan asks for every task.
$script:BareNameIndex = @{}
function Get-BareNameIndex {
    param([string]$Root)
    if ($script:BareNameIndex.ContainsKey($Root)) { return $script:BareNameIndex[$Root] }
    $index = New-Object 'System.Collections.Generic.Dictionary[string,object]' ([StringComparer]::OrdinalIgnoreCase)
    try {
        $files = @(& git -C $Root ls-files 2>$null)
        if ($LASTEXITCODE -ne 0) { $files = @() }
    } catch { $files = @() }
    foreach ($f in $files) {
        if (-not $f) { continue }
        if ($f -match $StaleBareNameExcluded) { continue }
        $name = $f.Substring($f.LastIndexOf('/') + 1)
        if ($index.ContainsKey($name)) { $index[$name] = $null } else { $index[$name] = $f }
    }
    $script:BareNameIndex[$Root] = $index
    return $index
}

function Get-RepoRootFor {
    param([string]$Path)
    # Resolved from the TASK DIR, not from $PSScriptRoot, so a fixture task dir
    # living outside any repo answers $null and the whole signal degrades to
    # silence instead of reporting this repo's history against fake tasks.
    try {
        $top = & git -C $Path rev-parse --show-toplevel 2>$null
        if ($LASTEXITCODE -ne 0 -or -not $top) { return $null }
        return ($top | Select-Object -First 1).Trim()
    } catch { return $null }
}

# Code paths a task file names, normalised to repo-relative forward slashes and
# filtered to the ones that actually exist. A path that no longer exists is
# dropped rather than reported: `git log -- <gone>` answers about its deletion,
# which is not the question.
function Get-TaskCodePaths {
    param([string]$Path, [string]$Root)
    if (-not $Root) { return @() }
    $text = [System.IO.File]::ReadAllText($Path)
    $seen = [ordered]@{}
    foreach ($m in [regex]::Matches($text, $StalePathPattern)) {
        $p = $m.Groups[1].Value -replace '\\', '/'
        $p = $p.TrimEnd('.', ',', ')', ':', ';')
        if (-not $p) { continue }
        if ($seen.Contains($p)) { continue }
        # FILES only, never directories. A task that names `test\win32\` names
        # an AREA, and every commit in the repo touches some area: the first
        # cut of this ranked by raw hit count and put seventeen tasks naming
        # `test\win32` at the top with 300+ "touches" each, which is a
        # restatement of how busy the repo is, not a signal about the task.
        if (-not (Test-Path -LiteralPath (Join-Path $Root $p) -PathType Leaf)) { continue }
        $seen[$p] = $true
    }
    $bare = [regex]::Matches($text, $StaleBareNamePattern)
    if ($bare.Count -gt 0) {
        $index = Get-BareNameIndex -Root $Root
        foreach ($m in $bare) {
            $hit = $null
            if (-not $index.TryGetValue($m.Groups[1].Value, [ref]$hit)) { continue }
            if (-not $hit) { continue }   # ambiguous basename: stay silent
            if ($seen.Contains($hit)) { continue }
            if (-not (Test-Path -LiteralPath (Join-Path $Root $hit) -PathType Leaf)) { continue }
            $seen[$hit] = $true
        }
    }
    return @($seen.Keys)
}

# The day the task was filed: the author date of the commit that ADDED its
# file. Falls back to the file's own mtime when git cannot answer (a task
# created this turn and not yet committed), which is the right answer for a
# fresh file and harmless for an old one.
function Get-TaskFiledDate {
    param([string]$Path, [string]$Root)
    if ($Root) {
        try {
            $lines = @(& git -C $Root log --diff-filter=A --format=%aI -- $Path 2>$null)
            if ($LASTEXITCODE -eq 0 -and $lines.Count -gt 0) {
                $last = $lines[-1]
                if ($last) { return [datetime]::Parse($last.Trim()) }
            }
        } catch { }
    }
    try { return (Get-Item $Path).LastWriteTime } catch { return $null }
}

# Commits since $Since that touched any of $Paths, newest first, as
# "<sha> <date> <subject>" strings.
function Get-TouchingCommits {
    param([string]$Root, [string[]]$Paths, [datetime]$Since, [int]$Limit = 3)
    if (-not $Root -or -not $Paths -or $Paths.Count -eq 0) { return @() }
    $sinceArg = '--since=' + $Since.ToString('yyyy-MM-ddTHH:mm:ss')
    try {
        $out = @(& git -C $Root log $sinceArg '--no-merges' '--format=%aI %h %as %s' '--' @Paths 2>$null)
        if ($LASTEXITCODE -ne 0) { return @() }
    } catch { return @() }
    # `--since` is inclusive to the second, so a commit made in the same second
    # as the filing one comes back with it. Git timestamps have no sub-second
    # resolution, so the boundary has to be re-applied here: strictly AFTER,
    # and a commit that IS the filing commit is not news about the task.
    $kept = @()
    foreach ($line in $out) {
        if (-not $line) { continue }
        $bits = $line.Split(' ', 2)
        $when = try { [datetime]::Parse($bits[0]) } catch { $null }
        if ($when -and $when -le $Since) { continue }
        $kept += $bits[1]
    }
    return @($kept)
}

# ------------------------------------------- identifiers a card names (T2236) ---
#
# A card often names the CODE it is about rather than a file: T1337 said
# "diff.js posts diffNavOverflow ... nothing under src/apprt/win32 handles
# it". Neither a file path nor a unique basename, so `next` reported "0
# commit(s) since touched its files" while 91cf69005 had added the handler 13
# days after filing. The question for such a card is "has any commit since
# added or removed that identifier?", which is git's pickaxe (`log -S`).
#
# What counts as an identifier, deliberately narrow (a common word buys a
# pickaxe hit on every commit, which is the hub-file trap again):
#   - a backticked single token (`diffNavOverflow`, `Get-StaleSignal`,
#     `open_failed`) of 6+ characters, no dots, slashes or spaces - so a
#     backticked path or command line is not one;
#   - a bare camelCase token of 8+ characters (diffNavOverflow);
#   - a bare snake_case token of 8+ characters (open_failed would be 11).
# Task ids never count. Anything present in more than $StaleIdentMaxFiles
# tracked code files at HEAD is too common to say anything and is dropped.
$StaleIdentBacktick = '`([A-Za-z_][\w-]{4,}\w)`'
$StaleIdentCamel = '(?<![\w`./\\-])([a-z][a-z0-9]*[A-Z][A-Za-z0-9]*)(?!\.?[\w/\\-])'
$StaleIdentSnake = '(?<![\w`./\\-])([a-z][a-z0-9]*(?:_[a-z0-9]+)+)(?!\.?[\w/\\-])'
$StaleIdentMaxFiles = 25
$StaleIdentMax = 6

# Where a pickaxe hit means "the code changed". The tracker's own docs are left
# out for the same reason the path signal leaves them out: the card itself, and
# every note about it, names the identifier.
$StaleCodeRoots = @('src', 'scripts', 'test', 'macos', 'pkg', 'include', 'dist', 'build.zig')

# The card text the identifiers are read from: title + body, without the
# frontmatter's other fields and without the `## Progress log`, which is the
# turns' own notes (a claim note naming the fix's identifier is not news).
function Get-TaskIdentifierText {
    param([string]$Text)
    $title = ''
    $body = $Text
    $fm = [regex]::Match($Text, '(?s)\A---\r?\n(.*?)\r?\n---\r?\n')
    if ($fm.Success) {
        $t = [regex]::Match($fm.Groups[1].Value, '(?m)^title:\s*(.*)$')
        if ($t.Success) { $title = $t.Groups[1].Value }
        $body = $Text.Substring($fm.Length)
    }
    $log = [regex]::Match($body, '(?m)^## Progress log\b')
    if ($log.Success) { $body = $body.Substring(0, $log.Index) }
    return ($title + "`n" + $body)
}

function Get-TaskCodeIdentifiers {
    param([string]$Path, [string]$Root)
    if (-not $Root) { return @() }
    $text = Get-TaskIdentifierText ([System.IO.File]::ReadAllText($Path))
    $seen = [ordered]@{}
    foreach ($pat in @($StaleIdentBacktick, $StaleIdentCamel, $StaleIdentSnake)) {
        foreach ($m in [regex]::Matches($text, $pat)) {
            $id = $m.Groups[1].Value
            if ($pat -ne $StaleIdentBacktick -and $id.Length -lt 8) { continue }
            if ($id -match '^T\d+[a-z]?$') { continue }
            if ($seen.Contains($id)) { continue }
            $seen[$id] = $true
        }
    }
    # A token that is a tracked file's stem (`chrome_reposition` for
    # chrome_reposition.zig) is a module name: the FILE signal already answers
    # for it, and its pickaxe hits every import shuffle (ten on T2238's card).
    $stems = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
    foreach ($name in (Get-BareNameIndex -Root $Root).Keys) {
        $dot = $name.LastIndexOf('.')
        if ($dot -gt 0) { [void]$stems.Add($name.Substring(0, $dot)) }
    }
    $kept = @()
    foreach ($id in $seen.Keys) {
        if ($kept.Count -ge $StaleIdentMax) { break }
        if ($stems.Contains($id)) { continue }
        try {
            $files = @(& git -C $Root grep -l -F -w -e $id '--' @StaleCodeRoots 2>$null)
        } catch { $files = @() }
        if ($files.Count -gt $StaleIdentMaxFiles) { continue }
        $kept += $id
    }
    return @($kept)
}

# Directories a card names (`src/apprt/win32`). They never count on their own -
# every commit touches some area, which is why Get-TaskCodePaths keeps files
# only - but they are the right SCOPE for the identifier search: a card about a
# message nothing under src/apprt/win32 handles is answered by a commit there,
# not by a test elsewhere that happens to spell the same name.
function Get-TaskCodeDirs {
    param([string]$Path, [string]$Root)
    if (-not $Root) { return @() }
    $text = [System.IO.File]::ReadAllText($Path)
    $seen = [ordered]@{}
    foreach ($m in [regex]::Matches($text, $StalePathPattern)) {
        $p = ($m.Groups[1].Value -replace '\\', '/').TrimEnd('.', ',', ')', ':', ';', '/')
        if (-not $p -or $seen.Contains($p)) { continue }
        if (-not (Test-Path -LiteralPath (Join-Path $Root $p) -PathType Container)) { continue }
        $seen[$p] = $true
    }
    return @($seen.Keys)
}

# Commits since $Since whose diff added or removed any of $Identifiers, in the
# same "<sha> <date> <subject>" shape Get-TouchingCommits returns. One git pass
# for all of them (an ERE alternation); identifiers are [\w-] only, so nothing
# in them needs escaping.
function Get-IdentifierCommits {
    param([string]$Root, [string[]]$Identifiers, [string[]]$Scope, [datetime]$Since)
    if (-not $Root -or -not $Identifiers -or $Identifiers.Count -eq 0) { return @() }
    if (-not $Scope -or $Scope.Count -eq 0) { $Scope = $StaleCodeRoots }
    $sinceArg = '--since=' + $Since.ToString('yyyy-MM-ddTHH:mm:ss')
    $pick = '-S' + ($Identifiers -join '|')
    try {
        $out = @(& git -C $Root log $sinceArg '--no-merges' '--pickaxe-regex' $pick '--format=%aI %h %as %s' '--' @Scope 2>$null)
        if ($LASTEXITCODE -ne 0) { return @() }
    } catch { return @() }
    $kept = @()
    foreach ($line in $out) {
        if (-not $line) { continue }
        $bits = $line.Split(' ', 2)
        $when = try { [datetime]::Parse($bits[0]) } catch { $null }
        if ($when -and $when -le $Since) { continue }
        $kept += $bits[1]
    }
    return @($kept)
}

# One line for `next`, or $null when there is nothing worth saying. Silence is
# the default on purpose: a task filed yesterday whose files nobody touched
# adds a line of noise to every pick for no information.
function Get-StaleSignal {
    param([string]$Path, [string]$Root)
    $filed = Get-TaskFiledDate -Path $Path -Root $Root
    if (-not $filed) { return $null }
    $ageDays = [int][math]::Floor(((Get-Date) - $filed).TotalDays)
    $paths = Get-TaskCodePaths -Path $Path -Root $Root
    $commits = @(Get-TouchingCommits -Root $Root -Paths $paths -Since $filed)
    # T2236: and the commits that added or removed an identifier the card names.
    $idents = @(Get-TaskCodeIdentifiers -Path $Path -Root $Root)
    $identCommits = @()
    if ($idents.Count -gt 0) {
        $dirs = @(Get-TaskCodeDirs -Path $Path -Root $Root)
        $identCommits = @(Get-IdentifierCommits -Root $Root -Identifiers $idents -Scope $dirs -Since $filed)
        foreach ($c in $identCommits) { if ($commits -notcontains $c) { $commits += $c } }
    }
    if ($ageDays -lt 7 -and $commits.Count -eq 0) { return $null }
    return [pscustomobject]@{
        AgeDays      = $ageDays
        Filed        = $filed
        Paths        = $paths
        Commits      = $commits
        Identifiers  = $idents
        IdentCommits = $identCommits
    }
}

# --------------------------------------------------- duplicate detection ---
#
# T651. `new` allocated an id and wrote a file with no lookup of any kind, so
# the same defect could be - and was - filed three times: the T400 stale-debounce
# flake went in as T615, then T643, then T649 on consecutive days, by three
# turns that had each just watched the lane go red and had no cheap way to ask
# "is this known?". Every duplicate inflates the backlog and buys somebody a
# fresh investigation of a problem that was already understood.
#
# The match is title-against-title, weighted by inverse document frequency over
# the tracker's own titles. Raw token overlap is useless here: `viewer`,
# `windows`, `pane` and `test` are in a large fraction of the backlog, so every
# filing would "match" everything. IDF makes those tokens weigh almost nothing
# and lets the distinctive ones - `stale-debounce`, `t400`, `conpty` - carry the
# score, which is exactly the shape of two reports of one defect.

# Words that carry no signal about WHICH defect a title describes. Deliberately
# short: idf already flattens the domain's own common words (`windows`, `test`),
# and a long hand-list is a second, staler copy of that.
$SimilarStopWords = @(
    'a', 'an', 'and', 'are', 'as', 'at', 'be', 'been', 'but', 'by', 'can', 'do',
    'does', 'for', 'from', 'had', 'has', 'have', 'in', 'into', 'is', 'it', 'its',
    'not', 'of', 'on', 'or', 'so', 'than', 'that', 'the', 'their', 'them',
    'then', 'there', 'they', 'this', 'to', 'was', 'were', 'when', 'which',
    'while', 'with', 'would'
)

# Title -> the set of distinctive tokens it contributes. Lowercased, split on
# anything that is not a letter or digit, stopwords dropped, and a trailing `s`
# stripped from longer tokens so `panes` and `pane` are one token. Bare numbers
# go: `3` says nothing, while `t400` and `win32` are exactly the identifiers
# that make two reports of one defect look alike, so alphanumerics stay.
function Get-TitleTokens {
    param([string]$Text)
    if ([string]::IsNullOrWhiteSpace($Text)) { return @() }
    $seen = @{}
    foreach ($raw in ($Text.ToLowerInvariant() -split '[^a-z0-9]+')) {
        if (-not $raw) { continue }
        if ($raw.Length -lt 2) { continue }
        if ($raw -match '^\d+$') { continue }
        if ($SimilarStopWords -contains $raw) { continue }
        $tok = $raw
        if ($tok.Length -gt 3 -and $tok.EndsWith('s') -and -not $tok.EndsWith('ss')) {
            $tok = $tok.Substring(0, $tok.Length - 1)
        }
        $seen[$tok] = $true
    }
    return @($seen.Keys)
}

# Cosine similarity between a candidate title and every existing task, over
# binary term vectors weighted by idf across the tracker's titles. Returns the
# top matches above $MinScore, best first.
#
# Warns, never blocks (goal 2 of T651): `new` is called by agents mid-turn and a
# false positive that refused to file would LOSE work, which is strictly worse
# than a duplicate. The caller prints and carries on.
function Get-SimilarTasks {
    param(
        [string]$Title,
        [object[]]$Tasks,
        [double]$MinScore = 0.42,
        [int]$Limit = 3,
        # Ids to leave out - the just-created file, when `new` scores after it
        # has already allocated.
        [string[]]$ExcludeIds = @()
    )

    $queryTokens = @(Get-TitleTokens $Title)
    if ($queryTokens.Count -eq 0) { return @() }

    # Document frequency over every title in the tracker, the query included:
    # the corpus is what makes a token common, and a fixed list could not know
    # that `viewer` became a common word here in August.
    $df = @{}
    $docs = @()
    foreach ($t in $Tasks) {
        if ($ExcludeIds -contains $t.Id) { continue }
        $toks = @(Get-TitleTokens $t.Title)
        if ($toks.Count -eq 0) { continue }
        $docs += [pscustomobject]@{ Task = $t; Tokens = $toks }
        foreach ($tok in $toks) { $df[$tok] = 1 + [int]$df[$tok] }
    }
    if ($docs.Count -eq 0) { return @() }
    $n = $docs.Count

    # ln((N+1)/(df+1)): a token in every title weighs ~0, one seen nowhere else
    # weighs the most, and nothing divides by zero for a word that is new here.
    $idf = {
        param($tok)
        [math]::Log(($n + 1) / (1.0 + [int]$df[$tok]))
    }

    $qNorm = 0.0
    foreach ($tok in $queryTokens) { $w = & $idf $tok; $qNorm += $w * $w }
    if ($qNorm -le 0) { return @() }
    $qNorm = [math]::Sqrt($qNorm)

    $scored = @()
    foreach ($d in $docs) {
        $dot = 0.0
        $dNorm = 0.0
        foreach ($tok in $d.Tokens) {
            $w = & $idf $tok
            $dNorm += $w * $w
            if ($queryTokens -contains $tok) { $dot += $w * $w }
        }
        if ($dot -le 0 -or $dNorm -le 0) { continue }
        $score = $dot / ($qNorm * [math]::Sqrt($dNorm))
        if ($score -lt $MinScore) { continue }
        # Most distinctive first, then alphabetical - the second key matters
        # because in a small corpus every token has the SAME idf, and an
        # arbitrary order there makes the reported evidence unreproducible.
        $shared = @($d.Tokens | Where-Object { $queryTokens -contains $_ } |
            Sort-Object -Property @{ Expression = { - (& $idf $_) } }, @{ Expression = { $_ } })
        $scored += [pscustomobject]@{
            Task   = $d.Task
            Score  = $score
            Shared = @($shared | Select-Object -First 4)
        }
    }

    # Best first, then oldest id - so a split's children and a mac/win pair,
    # which legitimately look alike, cannot push the ORIGINAL off the list.
    return @($scored |
        Sort-Object -Property @{ Expression = { - $_.Score } },
        @{ Expression = { [int]([regex]::Match($_.Task.Id, '\d+').Value) } } |
        Select-Object -First $Limit)
}

# The warning `new` prints, and the whole body of the `similar` verb. Names each
# candidate WITH its status, so a match on an already-closed duplicate reads as
# already known and already handled rather than as work to do again.
function Write-SimilarWarning {
    param([object[]]$Matches, [string]$Title)
    if (@($Matches).Count -eq 0) { return }
    Write-Host ("SIMILAR: {0} existing task(s) look like `"{1}`":" -f @($Matches).Count, $Title)
    foreach ($m in $Matches) {
        $status = if ($m.Task.Status) { $m.Task.Status } else { 'todo' }
        if ($status.Length -gt 32) { $status = $status.Substring(0, 29) + '...' }
        Write-Host ("  {0}  {1}  [{2}]" -f $m.Task.Id, $m.Task.Title, $status)
        Write-Host ("      match {0:N2} on: {1}" -f $m.Score, ($m.Shared -join ', '))
    }
    Write-Host "  If one of these is the same defect, close the duplicate rather than working it twice."
}

# T1454. Get-SimilarTasks answers "does anything look like THIS title?", which
# only holds the line at filing time - it says nothing about the duplicates
# already sitting in the queue, and the first probe found one defect filed eight
# times (T1453). This scores every OPEN task against every other with the same
# idf-weighted cosine and groups the pairs at or above the threshold into
# clusters (single linkage: two tasks are in one cluster when a chain of
# above-threshold pairs joins them), biggest first, so daily triage can work the
# backlog DOWN instead of only refusing to let it grow.
#
# Same scoring as Get-SimilarTasks on purpose: idf over EVERY title in the
# tracker (closed ones are what make a word common), cosine over binary vectors.
# A cluster here and a SIMILAR line from `new` must be the same judgement, or
# triage would argue with the filing-time check.
#
# Cost: pairs are only scored when they share a token (an inverted index over
# the open titles), so the work is the sum over tokens of postings^2 rather
# than open^2 - a few seconds over ~450 open titles at PowerShell speed.
function Get-SimilarClusters {
    param(
        [object[]]$Tasks,
        [double]$MinScore = 0.42,
        # Restrict which open tasks are clustered (`similar -All -Seat win`).
        # The idf corpus stays the whole tracker either way.
        [string]$WantSeat = 'all'
    )

    $df = @{}
    $open = New-Object System.Collections.Generic.List[object]
    foreach ($t in $Tasks) {
        $toks = @(Get-TitleTokens $t.Title)
        if ($toks.Count -eq 0) { continue }
        foreach ($tok in $toks) { $df[$tok] = 1 + [int]$df[$tok] }
        if (Test-Done $t.Status) { continue }
        if (-not (Test-SeatMatch $t.Seat $WantSeat)) { continue }
        $open.Add([pscustomobject]@{ Task = $t; Tokens = $toks })
    }
    $n = 0
    foreach ($t in $Tasks) { if (@(Get-TitleTokens $t.Title).Count -gt 0) { $n++ } }

    $result = [pscustomobject]@{ OpenCount = $open.Count; Clusters = @() }
    if ($open.Count -lt 2) { return $result }

    # Per-document weights and norms, and the inverted index, built once.
    $idf = @{}
    foreach ($k in $df.Keys) { $idf[$k] = [math]::Log(($n + 1) / (1.0 + [int]$df[$k])) }
    $norm = New-Object double[] $open.Count
    $post = @{}
    for ($i = 0; $i -lt $open.Count; $i++) {
        $s = 0.0
        foreach ($tok in $open[$i].Tokens) {
            $w = [double]$idf[$tok]; $s += $w * $w
            if (-not $post.ContainsKey($tok)) { $post[$tok] = New-Object System.Collections.Generic.List[int] }
            $post[$tok].Add($i)
        }
        $norm[$i] = [math]::Sqrt($s)
    }

    # Accumulate dot products only for pairs that share a token. Key i*N+j
    # (i<j) as a long, base = the open count, so the table is not a pile of formatted strings.
    $dots = New-Object 'System.Collections.Generic.Dictionary[long,double]'
    $pairBase = [long]$open.Count
    foreach ($tok in $post.Keys) {
        $list = $post[$tok]
        if ($list.Count -lt 2) { continue }
        $w = [double]$idf[$tok]; $w2 = $w * $w
        if ($w2 -le 0) { continue }
        for ($a = 0; $a -lt $list.Count; $a++) {
            for ($b = $a + 1; $b -lt $list.Count; $b++) {
                $key = [long]$list[$a] * $pairBase + [long]$list[$b]
                $cur = 0.0
                [void]$dots.TryGetValue($key, [ref]$cur)
                $dots[$key] = $cur + $w2
            }
        }
    }

    # Union-find over the pairs that clear the threshold.
    $parent = New-Object int[] $open.Count
    for ($i = 0; $i -lt $open.Count; $i++) { $parent[$i] = $i }
    $find = {
        param($x)
        while ($parent[$x] -ne $x) { $parent[$x] = $parent[$parent[$x]]; $x = $parent[$x] }
        return $x
    }
    $edges = New-Object System.Collections.Generic.List[object]
    foreach ($kv in $dots.GetEnumerator()) {
        $i = [int]([math]::Floor($kv.Key / $pairBase)); $j = [int]($kv.Key % $pairBase)
        if ($norm[$i] -le 0 -or $norm[$j] -le 0) { continue }
        # A mac task and a win task with the same title are the platform-
        # symmetry rule working (one card per seat), never a duplicate - on the
        # first real run they were three of the top eight clusters.
        $si = "$($open[$i].Task.Seat)"; $sj = "$($open[$j].Task.Seat)"
        if (-not $si) { $si = 'win' }; if (-not $sj) { $sj = 'win' }
        if ($si -ne $sj -and $si -ne 'any' -and $sj -ne 'any') { continue }
        $score = $kv.Value / ($norm[$i] * $norm[$j])
        if ($score -lt $MinScore) { continue }
        $edges.Add([pscustomobject]@{ I = $i; J = $j; Score = $score })
        $ri = & $find $i; $rj = & $find $j
        if ($ri -ne $rj) { $parent[$ri] = $rj }
    }
    if ($edges.Count -eq 0) { return $result }

    $idNum = { param($t) [int]([regex]::Match($t.Id, '\d+').Value) }
    $groups = @{}
    foreach ($e in $edges) {
        $r = & $find $e.I
        if (-not $groups.ContainsKey($r)) {
            $groups[$r] = [pscustomobject]@{ Members = @{}; Edges = New-Object System.Collections.Generic.List[object] }
        }
        $groups[$r].Members[$e.I] = $true
        $groups[$r].Members[$e.J] = $true
        $shared = @($open[$e.I].Tokens | Where-Object { $open[$e.J].Tokens -contains $_ } |
            Sort-Object -Property @{ Expression = { - [double]$idf[$_] } }, @{ Expression = { $_ } } |
            Select-Object -First 4)
        $groups[$r].Edges.Add([pscustomobject]@{
                A = $open[$e.I].Task; B = $open[$e.J].Task; Score = $e.Score; Shared = $shared
            })
    }

    $clusters = foreach ($g in $groups.Values) {
        $members = @($g.Members.Keys | ForEach-Object { $open[$_].Task } |
            Sort-Object -Property @{ Expression = { & $idNum $_ } }, @{ Expression = { $_.Id } })
        # Strongest evidence first; the oldest-id tiebreak keeps the report
        # reproducible run to run.
        $ev = @($g.Edges | Sort-Object -Property @{ Expression = { - $_.Score } },
            @{ Expression = { & $idNum $_.A } }, @{ Expression = { & $idNum $_.B } })
        [pscustomobject]@{ Members = $members; Edges = $ev; Top = $ev[0].Score }
    }
    # Biggest cluster first (the T1453 shape - one defect filed eight times - is
    # the most backlog to recover), then the strongest match, then oldest id.
    $result.Clusters = @($clusters | Sort-Object -Property @{ Expression = { - $_.Members.Count } },
        @{ Expression = { - $_.Top } }, @{ Expression = { & $idNum $_.Members[0] } })
    return $result
}

function Write-SimilarClusters {
    param([object]$Report, [double]$MinScore, [int]$Limit)
    $cs = @($Report.Clusters)
    if ($cs.Count -eq 0) {
        Write-Host ("NO SIMILAR CLUSTERS: none of the {0} open task(s) look like another at >= {1:N2}." -f $Report.OpenCount, $MinScore)
        return
    }
    $inClusters = 0
    foreach ($c in $cs) { $inClusters += $c.Members.Count }
    Write-Host ("SIMILAR CLUSTERS: {0} cluster(s) covering {1} of {2} open task(s) at >= {3:N2}, biggest first:" -f `
            $cs.Count, $inClusters, $Report.OpenCount, $MinScore)
    $k = 0
    foreach ($c in ($cs | Select-Object -First $Limit)) {
        $k++
        Write-Host ""
        Write-Host ("cluster {0}: {1} task(s), best match {2:N2}" -f $k, $c.Members.Count, $c.Top)
        foreach ($t in $c.Members) {
            $status = if ($t.Status) { $t.Status } else { 'todo' }
            if ($status.Length -gt 32) { $status = $status.Substring(0, 29) + '...' }
            $seatTag = if ($t.Seat -and $t.Seat -ne 'win') { " seat=$($t.Seat)" } else { '' }
            Write-Host ("  {0}  {1}  [{2}{3}]" -f $t.Id, $t.Title, $status, $seatTag)
        }
        foreach ($e in ($c.Edges | Select-Object -First 5)) {
            Write-Host ("      {0} ~ {1}  {2:N2} on: {3}" -f $e.A.Id, $e.B.Id, $e.Score, ($e.Shared -join ', '))
        }
        if ($c.Edges.Count -gt 5) { Write-Host ("      ... {0} more pair(s)" -f ($c.Edges.Count - 5)) }
    }
    if ($cs.Count -gt $Limit) {
        Write-Host ""
        Write-Host ("... {0} more cluster(s); -Top {1} to see them all." -f ($cs.Count - $Limit), $cs.Count)
    }
    Write-Host ""
    Write-Host "  A cluster is a prompt, not a verdict: a split's children look alike on purpose (mac/win pairs are never paired)."
    Write-Host "  Where two members ARE one defect, close the newer as skipped(duplicate of <older>)."
}

# --------------------------------------------------------------- commands ---

switch ($Command) {

    'list' {
        $tasks = Get-AllTasks
        # `list` shows everything unless asked otherwise: it is the human's
        # view of the tracker, where hiding rows by default would be a lie.
        $wantSeat = if ($Seat) { $Seat } else { 'all' }
        if ($Status) { $tasks = $tasks | Where-Object { $_.Status -like "$Status*" } }
        if ($Priority) { $tasks = $tasks | Where-Object { $_.Priority -eq $Priority } }
        $tasks = @($tasks | Where-Object { Test-SeatMatch $_.Seat $wantSeat })
        # Queue order, so `list` reads the same way `next` picks: the one
        # shared sort, Sort-TaskQueue.
        $tasks = Sort-TaskQueue $tasks
        # Rendered at a FIXED width, not the host's. Format-Table truncates to
        # the console window, and it does it silently: in a 62-column pane this
        # table stopped after Status, so Seat, Deps and Title - the three
        # columns a human filters on - simply were not there, and adding Ord
        # made it one column worse. `Out-String -Width` is the only lever that
        # detaches the layout from whatever pane the loop happens to run in.
        $rendered = $tasks | Select-Object `
            @{ N = 'Ord'; E = { if ($null -ne $_.Order) { $_.Order } else { '--' } } },
        Id,
        @{ N = 'Pri'; E = { if ($_.Priority) { $_.Priority } else { '--' } } },
        # The milestone is part of the queue order (T1722), so the list shows it.
        @{ N = 'MS'; E = { if ($_.Milestone) { $_.Milestone } else { '--' } } },
        # Capped like Title. A `skipped(<reason>)` status runs to 166 characters
        # here, and -AutoSize sizes the column to the longest VALUE, so one such
        # row shoved Title off the right edge of every other row. The head of a
        # status is the part that classifies it; the reason lives in the file.
        @{ N = 'Status'; E = { if ($_.Status.Length -gt 24) { $_.Status.Substring(0, 21) + '...' } else { $_.Status } } },
        Seat,
        @{ N = 'Deps'; E = { ($_.Deps -join ',') } },
        @{ N = 'Title'; E = { if ($_.Title.Length -gt 70) { $_.Title.Substring(0, 67) + '...' } else { $_.Title } } } |
        Format-Table -AutoSize | Out-String -Width 200
        Write-Host $rendered.TrimEnd()
        Write-Host ""
        Write-Host ("{0} task(s)." -f @($tasks).Count)
    }

    'next' {
        $tasks = Get-AllTasks
        $byId = @{}
        foreach ($t in $tasks) { $byId[$t.Id] = $t }

        # The selector runs on ONE box, so it defaults to that box's seat.
        $wantSeat = if ($Seat) { $Seat } else { Get-ThisSeat }

        # Scan the WHOLE list for the other seat's todos, not just the ones
        # ahead of the pick: the point of the line below is to show that the
        # other seat has a queue, and that answer must not depend on where in
        # the file order this seat's next task happens to sit.
        $otherSeat = @()
        $otherLane = @()
        foreach ($t in $tasks) {
            if ($t.Status -notmatch '^todo') { continue }
            if (-not (Test-SeatMatch $t.Seat $wantSeat)) {
                $otherSeat += ("{0}({1})" -f $t.Id, $t.Seat)
            }
            elseif (-not (Test-LaneMatch $t.Lane)) {
                $otherLane += ("{0}(lane {1})" -f $t.Id, $t.Lane)
            }
        }

        # PRIORITY FIRST, then order, then id (D55; user, 2026-08-12: "fix the
        # queuing and task recording to use priority for figuring out what to
        # prioritize!! This is critical").
        #
        # `priority:` is what the work is WORTH; `order:` is only the sequence
        # within a band. Sorting by order first inverted that, and it did it
        # invisibly, because an unplaced task ranks MaxValue: a P0 with no
        # `order:` sorted behind every positioned P2 on the board. On
        # 2026-08-11 that left three P0s the user had reported by hand sitting
        # `todo` for a full day while twenty-four P2 test-harness tasks closed
        # in front of them, and it took hand-sorting the queue on three
        # consecutive mornings to work around it.
        #
        # The consequence that makes this the right way round: a task filed
        # with nothing but a priority is placed correctly the moment it is
        # filed. Under the old rule it needed a hand-assigned position to be
        # reachable at all, so the queue only worked as well as the last person
        # who remembered to renumber it - and 70 open P1s carried no position.
        #
        # `order:` keeps its job inside the band: it is how triage sequences
        # the P0s against each other, and `set-order` still injects between two
        # of them without renumbering. What it can no longer do is outrank
        # importance. Id remains the last tiebreaker, so the ordering is total
        # and deterministic no matter how little is filled in.
        #
        # Milestone sits between priority and order (T1722). With the P0/P1
        # bands empty or blocked the loop works the P2 band, and by id that
        # put 350 older harness and tooling cards ahead of the 43 P2s the
        # convergence number counts: 35 closes on 2026-09-23, 8 of them M1.
        $ordered = Sort-TaskQueue $tasks

        # ONE agent works this queue at a time, so any task already marked
        # in-progress when a turn starts is a STALE claim: the turn that made
        # it either died mid-task (crash, reboot, reset) or forgot to close it
        # out. Handing out fresh work while that hangs would strand the
        # half-done work in the tree - two bluescreens on 2026-08-05 left
        # T496/T497 exactly there, in-progress with no agent and a pile of
        # uncommitted changes nobody was told about (user, 2026-08-05).
        # `next -Claim` therefore RESUMES the stale task instead of picking a
        # new one; plain `next` stays a read-only question and only reports.
        #
        # T1981: "one agent" is now one agent PER LANE. An in-progress task
        # another live lane holds in the ledger is not stale - somebody is on
        # it - so it is reported and never resumed, and the same goes for a
        # todo the other lane has already claimed but not yet pushed.
        $heldElsewhere = @{}
        if ($LedgerOn) {
            # T2033: end the reservations whose close has reached this lane (or
            # was pushed a TTL ago) before reading what is held. Warn, never
            # fail: a stale reservation only costs a skipped task.
            try {
                foreach ($line in @(Update-LedgerReservations -Lane (Get-ThisLane) -ViewDir $TaskDir)) { Write-Host ("ledger: {0}" -f $line) }
            }
            catch { Write-Host ("      WARNING: ledger reservations not updated: {0}" -f $_.Exception.Message) }
            $heldElsewhere = Get-LedgerOtherLaneClaims -Lane (Get-ThisLane)
        }
        # T3073: a parked task that carries its own trigger - a date, or a count
        # of named tasks done - comes back by itself once it fires, at its own
        # priority. Same shape as the idle re-queue below: the flip is written
        # only on -Claim (plain `next` stays read-only) and journals WHICH
        # trigger fired, so the turn that picks it up can see why it is back.
        # It runs ahead of the RESUME check, so a turn that resumes a stale
        # claim still brings a due task back instead of leaving it for later.
        # A `blocked(night window: ...)` park is NOT one of these, whatever
        # trigger it still carries: only D104's window brings it back (the
        # T3952 block below). On 2026-12-03 T2400 was re-parked for the window
        # at 07:03 once its T4015 trigger had been served, and the next claim
        # five minutes later handed it straight back out over the spent trigger
        # - a live-only card at 07:08, every claim of the day.
        $requeueToday = Get-RequeueToday
        foreach ($p in @($ordered | Where-Object { $_.Status -match '^blocked' -and $_.Status -notmatch '^blocked\(night window\b' -and ($_.RequeueAfterRaw -or $_.RequeueClosedRaw) -and (Test-SeatMatch $_.Seat $wantSeat) -and (Test-LaneMatch $_.Lane) -and -not $heldElsewhere.ContainsKey($_.Id) })) {
            $why = Get-RequeueTrigger -T $p -ById $byId -Today $requeueToday
            if (-not $why) { continue }
            Write-Host ("REQUEUED: {0} - {1}; back in the queue now" -f $p.Id, $why)
            $p.Status = 'todo'
            if ($Claim) {
                $pt = [System.IO.File]::ReadAllText($p.Path, [System.Text.Encoding]::UTF8)
                $pt = [regex]::Replace($pt, '(?m)^status:\s*.*$', 'status: "todo"', 1)
                Write-TaskFileText -Path $p.Path -Text $pt
                Add-ProgressNote -Path $p.Path -SessionId $Session -NoteText ("status: blocked -> todo by its own trigger: {0}" -f $why)
            }
        }

        $heldNames = @()
        $sayHeld = {
            param([string]$HeldId, $HeldClaim)
            if (Test-LedgerReleaseReservation $HeldClaim) {
                Write-Host ("RELEASED IN OTHER LANE: {0} (lane {1}, back to todo with a split or edits not in this worktree yet - pull)" -f $HeldId, $HeldClaim.lane)
            }
            elseif ($HeldClaim.closed) {
                Write-Host ("FINISHED IN OTHER LANE: {0} (lane {1}, {2}; not in this worktree yet - pull)" -f $HeldId, $HeldClaim.lane, $HeldClaim.closed)
            }
            else { Write-Host ("HELD BY OTHER LANE: {0} (lane {1})" -f $HeldId, $HeldClaim.lane) }
        }
        # T2038: the reservation above lasts a TTL past the push; past that, a
        # lane that never pulled still reads the task open. Its own upstream
        # ref (advanced by the other lane's push - worktrees share refs) says
        # otherwise, so ask it. Memoised: the same candidate can be met twice.
        $upClosed = @{}
        $behindNames = @()
        $closedUpstream = {
            param($Cand)
            if (-not $upClosed.ContainsKey($Cand.Id)) { $upClosed[$Cand.Id] = Get-LedgerUpstreamClose -Path $Cand.Path }
            $u = $upClosed[$Cand.Id]
            if ($null -eq $u) { return $false }
            Write-Host ("CLOSED UPSTREAM: {0} ({1} on {2}, {3} commit(s) this worktree has not pulled - pull)" -f $Cand.Id, $u.Status, $u.Upstream, $u.Behind)
            return $true
        }
        $inflight = @()
        foreach ($t in @($ordered | Where-Object { $_.Status -match '^in-progress' -and (Test-SeatMatch $_.Seat $wantSeat) -and (Test-LaneMatch $_.Lane) })) {
            if ($heldElsewhere.ContainsKey($t.Id)) { & $sayHeld $t.Id $heldElsewhere[$t.Id]; $heldNames += $t.Id; continue }
            if (& $closedUpstream $t) { $behindNames += $t.Id; continue }
            $inflight += $t
        }
        if ($inflight.Count -gt 0) {
            $t = $null
            if ($Claim) {
                # The resume goes through the ledger's check-and-set too: two
                # lanes that both see the same stale task must not both pick
                # it up. Losing the race just means trying the next one.
                foreach ($cand in $inflight) {
                    if ($LedgerOn) {
                        $r = Set-LedgerClaim -Id $cand.Id -Lane (Get-ThisLane) -Root $RepoRoot
                        if (-not $r.Claimed) { & $sayHeld $cand.Id $r.Holder; $heldNames += $cand.Id; continue }
                    }
                    $t = $cand
                    break
                }
            }
            if ($t) {
                $inflight = @($inflight | Where-Object { $_.Id -ne $t.Id })
                Write-Host ("RESUME: {0} - {1}" -f $t.Id, $t.Title)
                $pri = if ($t.Priority) { $t.Priority } else { 'untriaged' }
                $ord = if ($null -ne $t.Order) { $t.Order } else { 'unordered' }
                Write-Host ("      order={0} priority={1} seat={2} (stale in-progress; one agent runs at a time, so nobody is on it)" -f $ord, $pri, $t.Seat)
                Write-Host  "      Reassess before working: read its '## Progress log' and check git status/diff"
                Write-Host  "      for its files. Then either resume it as this turn's task, or record why not"
                Write-Host ("      (note {0} -Text ...) and set it back: set-status {0} -Status todo" -f $t.Id)
                if ($inflight.Count -gt 0) {
                    Write-Host ("      also in flight: " + (($inflight | ForEach-Object { $_.Id }) -join ', ') + " (next turns get these)")
                }
                Write-Host ("      file: docs/design/windows-parity-tasks/{0}.md" -f $t.Id)
                Add-ProgressNote -Path $t.Path -SessionId $Session -NoteText 'stale in-progress claim picked up by a new turn; reassessing from this log and git status before resuming.'
                exit 0
            }
            # With -Claim, reaching here means every in-flight task was lost
            # to another lane's claim (each already named above), so fresh
            # work is the right answer and there is nothing left to resume.
            if (-not $Claim) {
                Write-Host ("IN FLIGHT: " + (($inflight | ForEach-Object { $_.Id }) -join ', ') + " - in-progress with no agent on it; 'next -Claim' will resume it before offering new work.")
            }
        }

        # T3952: D104's night window. A park written `blocked(night window: ...)`
        # waits for an @input-desktop-exception run that D104 allows 12am-4am
        # (lane a, user absent, display lit - lib\NightWindow.ps1). While the
        # window is open it is todo again, at its own priority; the rest of the
        # day it is named and left. Unlike the idle parks below, naming an
        # exception script does not hold it: the window IS the permission.
        $nightRx = '^blocked\(night window\b'
        $nightParked = @($ordered | Where-Object { $_.Status -match $nightRx -and (Test-SeatMatch $_.Seat $wantSeat) -and (Test-LaneMatch $_.Lane) -and -not $heldElsewhere.ContainsKey($_.Id) })
        # T3975: the other direction. A card the window put back in the queue
        # and nobody has touched since (its newest log entry is still the
        # requeue note) is still only a live run; once the window is closed it
        # goes back on the shelf with the park it had. On 2026-11-30 T2648 and
        # T2651 were requeued at 00:02, not reached, and handed out at 03:49
        # with ten minutes of window left and nothing else to do.
        $nightRequeued = @($ordered | Where-Object { $_.Status -eq 'todo' -and (Test-SeatMatch $_.Seat $wantSeat) -and (Test-LaneMatch $_.Lane) -and -not $heldElsewhere.ContainsKey($_.Id) } | ForEach-Object {
            $park = Get-NightRequeuePark -Path $_.Path
            if ($park) { [pscustomobject]@{ Task = $_; Park = $park } }
        })
        if ($nightParked.Count -gt 0 -or $nightRequeued.Count -gt 0) {
            $night = $null
            try {
                . (Join-Path $RepoRoot 'scripts\lib\NightWindow.ps1')
                # T4204: -Claim wakes a sleeping display (plain `next` stays a
                # read-only question and never touches the box).
                $night = Get-NightWindow -Lane (Get-ThisLaneId) -Repo $RepoRoot -Source 'next' -Wake:$Claim -Parked @(@($nightParked | ForEach-Object { $_.Id }) + @($nightRequeued | ForEach-Object { $_.Task.Id }))
            }
            catch { Write-Host ("      WARNING: night window not checked: {0}" -f $_.Exception.Message) }
            if ($night -and $night.Open -and $nightParked.Count -gt 0) {
                Write-Host ("NIGHT WINDOW OPEN ({0}): {1} parked for D104's window - back in the queue now" -f $night.Reason, (($nightParked | ForEach-Object { $_.Id }) -join ', '))
                foreach ($p in $nightParked) {
                    $was = [string]$p.Status
                    $p.Status = 'todo'
                    if ($Claim) {
                        $pt = [System.IO.File]::ReadAllText($p.Path, [System.Text.Encoding]::UTF8)
                        $pt = [regex]::Replace($pt, '(?m)^status:\s*.*$', 'status: "todo"', 1)
                        Write-TaskFileText -Path $p.Path -Text $pt
                        Add-ProgressNote -Path $p.Path -SessionId $Session -NoteText ("{0} ({1}): back to todo for the live run. Run it NOW, asking scripts\night-window.ps1 check before EACH live script; if it says CLOSED, commit what ran and re-park as blocked(night window: <what is left>). {2}{3}" -f $script:NightRequeueMarker, $night.Reason, $script:NightRequeueParkTag, $was)
                    }
                }
            }
            elseif ($night -and -not $night.Open) {
                if ($nightRequeued.Count -gt 0) {
                    Write-Host ("NIGHT WINDOW CLOSED ({0}): {1} requeued for the window and never reached - back on the shelf" -f $night.Reason, (($nightRequeued | ForEach-Object { $_.Task.Id }) -join ', '))
                    foreach ($r in $nightRequeued) {
                        $r.Task.Status = $r.Park
                        if ($Claim) {
                            $pt = [System.IO.File]::ReadAllText($r.Task.Path, [System.Text.Encoding]::UTF8)
                            $json = ConvertTo-Json $r.Park -Compress
                            $pt = [regex]::Replace($pt, '(?m)^status:\s*.*$', { param($m) 'status: ' + $json }, 1)
                            Write-TaskFileText -Path $r.Task.Path -Text $pt
                            Add-ProgressNote -Path $r.Task.Path -SessionId $Session -NoteText ("night window closed at claim time ({0}) and the live run was never started: back to {1}" -f $night.Reason, $r.Park)
                        }
                    }
                    $nightParked = @($nightParked) + @($nightRequeued | ForEach-Object { $_.Task })
                }
                if ($nightParked.Count -gt 0) {
                    Write-Host ("      parked for the night window: {0} ({1})" -f (($nightParked | ForEach-Object { $_.Id }) -join ', '), $night.Reason)
                }
            }
        }

        # A task parked as blocked(needs the box idle / unlocked / user away) is
        # waiting on a condition nobody re-checked: on the night of 2026-10-28
        # the user slept 8 hours while T2418/T2395/T2396 sat parked and every
        # turn walked past them. So `next` asks the box itself. Absent now means
        # those tasks are todo again (at their own priority), with a note saying
        # why; the flip is written only on -Claim, so plain `next` stays a
        # read-only question. Presence is UserPresence.ps1's (lock screen,
        # input idle, fullscreen app); forced by GHOZTTY_TEST_FORCE_USER_PRESENCE.
        $idleRx = '^blocked\(needs[^)]*\b(idle|unlocked|user (is )?away|absent)\b'
        $idleParked = @($ordered | Where-Object { $_.Status -match $idleRx -and (Test-SeatMatch $_.Seat $wantSeat) -and (Test-LaneMatch $_.Lane) -and -not $heldElsewhere.ContainsKey($_.Id) })
        # An idle box never authorises an @input-desktop-exception run (T2478):
        # go.md's NEVER PULL FOCUS rule forbids the loop to start one at all,
        # and 2026-10-28 showed five quiet minutes is not absence (the user was
        # reading when frame-lab swept the cursor). A park whose status or
        # unblock names a declared exception script - the set
        # lib\TestDesktop.ps1 declares and ForegroundAudit enforces - or says
        # it needs the input desktop waits for the user, whatever its wording.
        if ($idleParked.Count -gt 0) {
            $inputDesktopRx = Get-InputDesktopParkPattern
            $userStarts = @($idleParked | Where-Object { (([string]$_.Status) + "`n" + ([string]$_.Unblock)) -match $inputDesktopRx })
            if ($userStarts.Count -gt 0) {
                Write-Host ("      parked for the user to start: {0} (an input-desktop run - an idle box does not authorise it, go.md NEVER PULL FOCUS)" -f (($userStarts | ForEach-Object { $_.Id }) -join ', '))
                $idleParked = @($idleParked | Where-Object { $userStarts -notcontains $_ })
            }
        }
        if ($idleParked.Count -gt 0) {
            $presence = $null
            try {
                . (Join-Path $RepoRoot 'test\win32\lib\UserPresence.ps1')
                $presence = Get-UserPresence
            }
            catch { Write-Host ("      WARNING: presence not checked: {0}" -f $_.Exception.Message) }
            # A park that names the display (a live capture run) also needs it
            # LIT (T2645): after hours idle the monitor sleeps, every present
            # is OCCLUDED, and the run photographs black - on 2026-11-02 that
            # re-queue cost a turn a build and a six-minute run that skipped
            # every cell. 'unknown' re-queues, as before this check existed.
            if ($presence -and -not $presence.Present) {
                $displayRx = '\bdisplay\b'
                if (@($idleParked | Where-Object { $_.Status -match $displayRx }).Count -gt 0) {
                    $display = 'unknown'
                    try { $display = Get-DisplayState } catch { }
                    if ($display -in @('off', 'dimmed')) {
                        $dark = @($idleParked | Where-Object { $_.Status -match $displayRx })
                        Write-Host ("      parked for a lit display: {0} (box idle, but the display is {1})" -f (($dark | ForEach-Object { $_.Id }) -join ', '), $display)
                        $idleParked = @($idleParked | Where-Object { $_.Status -notmatch $displayRx })
                    }
                }
            }
            if ($presence -and -not $presence.Present -and $idleParked.Count -gt 0) {
                Write-Host ("BOX IDLE ({0}): {1} parked for an idle box - back in the queue now" -f $presence.Reason, (($idleParked | ForEach-Object { $_.Id }) -join ', '))
                foreach ($p in $idleParked) {
                    $p.Status = 'todo'
                    if ($Claim) {
                        $pt = [System.IO.File]::ReadAllText($p.Path, [System.Text.Encoding]::UTF8)
                        $pt = [regex]::Replace($pt, '(?m)^status:\s*.*$', 'status: "todo"', 1)
                        Write-TaskFileText -Path $p.Path -Text $pt
                        Add-ProgressNote -Path $p.Path -SessionId $Session -NoteText ("box idle at claim time ({0}): back to todo for the parked live run. Run it NOW - the window closes when the user returns." -f $presence.Reason)
                    }
                }
            }
            elseif ($presence -and $presence.Present) {
                Write-Host ("      parked for an idle box: {0} (user present: {1})" -f (($idleParked | ForEach-Object { $_.Id }) -join ', '), $presence.Reason)
            }
        }

        $blocked = @()
        foreach ($t in $ordered) {
            if ($t.Status -notmatch '^todo') { continue }
            if (-not (Test-SeatMatch $t.Seat $wantSeat)) { continue }
            if (-not (Test-LaneMatch $t.Lane)) { continue }
            # T1981: another lane claimed this todo; its status flip just has
            # not reached this worktree yet.
            if ($heldElsewhere.ContainsKey($t.Id)) { & $sayHeld $t.Id $heldElsewhere[$t.Id]; $heldNames += $t.Id; continue }
            $unmet = @()
            foreach ($d in $t.Deps) {
                # Resolves through skipped(split ...) parents (T382): a dep is
                # met only when its transitive leaves are done. Unknown deps
                # are still ignored, not blocking - Get-OpenDeps owns that rule.
                $open = @(Get-OpenDeps -DepId $d -ById $byId -Visited @{})
                if ($open.Count -eq 0) { continue }
                # Name the real blockers: "T90d[open: T374+T375]" says the
                # split parent is waiting on those children, not on itself.
                if ($open.Count -eq 1 -and $open[0] -eq $d) { $unmet += $d }
                else { $unmet += ("{0}[open: {1}]" -f $d, ($open -join '+')) }
            }
            if ($unmet.Count -eq 0) {
                if (& $closedUpstream $t) { $behindNames += $t.Id; continue }
                # T1981: the claim is decided in the ledger BEFORE anything is
                # printed or written, as one atomic check-and-set. Two lanes
                # that both reached this task race here; the loser names the
                # winner and moves on to the next ready task.
                if ($Claim -and $LedgerOn) {
                    $r = Set-LedgerClaim -Id $t.Id -Lane (Get-ThisLane) -Root $RepoRoot
                    if (-not $r.Claimed) { & $sayHeld $t.Id $r.Holder; $heldNames += $t.Id; continue }
                }
                Write-Host ("NEXT: {0} - {1}" -f $t.Id, $t.Title)
                $pri = if ($t.Priority) { $t.Priority } else { 'untriaged' }
                $ord = if ($null -ne $t.Order) { $t.Order } else { 'unordered' }
                $ms = if ($t.Milestone) { $t.Milestone } else { 'none' }
                Write-Host ("      order={0} priority={1} milestone={2} deps={3} seat={4}" -f $ord, $pri, $ms, ($t.Deps -join ','), $t.Seat)
                if ($t.TriageReason) { Write-Host ("      why: {0}" -f $t.TriageReason) }
                Write-Host ("      file: docs/design/windows-parity-tasks/{0}.md" -f $t.Id)
                # "Is this still true?" asked BEFORE the build, not after it
                # (T404).
                $stale = Get-StaleSignal -Path $t.Path -Root (Get-RepoRootFor $TaskDir)
                if ($stale) {
                    Write-Host ("      filed {0} ({1}d ago); {2} commit(s) since touched its files" -f `
                            $stale.Filed.ToString('yyyy-MM-dd'), $stale.AgeDays, $stale.Commits.Count)
                    foreach ($c in ($stale.Commits | Select-Object -First 3)) { Write-Host ("        {0}" -f $c) }
                    if ($stale.IdentCommits.Count -gt 0) {
                        Write-Host ("      {0} of them added or removed an identifier the card names: {1}" -f `
                                $stale.IdentCommits.Count, ($stale.Identifiers -join ', '))
                    }
                    if ($stale.Commits.Count -gt 0) {
                        Write-Host "      CHECK FIRST: confirm the defect still reproduces - it may already be fixed."
                    }
                }
                # "Is it still the SIZE it says?" (T1474). Only asked when the
                # card's files moved or it is old enough to have rotted - the
                # same silence rule as above - and never allowed to stop a pick.
                if ($stale) {
                    $rot = @()
                    try {
                        $rotRoot = Get-RepoRootFor $TaskDir
                        if ($rotRoot) {
                            $rotRel = $t.Path.Substring($rotRoot.Length).TrimStart([char[]]@('\', '/'))
                            $rot = @(Get-CardRot -Root $rotRoot -CardRel $rotRel -Text ([System.IO.File]::ReadAllText($t.Path)))
                        }
                    } catch { $rot = @() }
                    foreach ($f in $rot) { Write-Host ("      ROT: {0} {1} - {2}" -f $f.Kind, $f.Ref, $f.Detail) }
                    if ($rot.Count -gt 0) {
                        Write-Host "      CHECK SCOPE: the card's quoted evidence has moved - re-measure before you plan the size of the job."
                    }
                }
                # "Does the card's OWN check already pass?" (T1560). Asked of
                # every card that carries one, stale or not: T719's fix landed
                # in a sibling task that never named it, so neither signal
                # above could see it. Never allowed to stop a pick.
                if ($t.Verify -and -not $NoVerify) {
                    $vRoot = Get-RepoRootFor $TaskDir
                    if (-not $vRoot) { $vRoot = $RepoRoot }
                    $v = Invoke-TaskVerify -Command $t.Verify -Root $vRoot -TimeoutSeconds $VerifyTimeout
                    Write-Host ("      VERIFY: {0} - {1}" -f (Format-TaskVerify -Result $v -TimeoutSeconds $VerifyTimeout), $t.Verify)
                    if ($v.Outcome -eq 'pass') {
                        Write-Host "      ALREADY SATISFIED: this card's own check is green - close it as already fixed, with the commit that fixed it."
                    } elseif ($v.Tail.Count -gt 0) {
                        foreach ($l in $v.Tail) { Write-Host ("        | {0}" -f $l) }
                    }
                }
                if ($Claim) {
                    $claimText = [System.IO.File]::ReadAllText($t.Path, [System.Text.Encoding]::UTF8)
                    $claimed = [regex]::Replace($claimText, '(?m)^status:\s*.*$', 'status: "in-progress"', 1)
                    Write-TaskFileText -Path $t.Path -Text $claimed
                    Write-Host ("      CLAIMED: {0} is now in-progress" -f $t.Id)
                    # The first progress-log entry. If this turn dies, the next
                    # one finds at least when the work started and by whom.
                    Add-ProgressNote -Path $t.Path -SessionId $Session -NoteText 'claimed; work starting.'
                }
                if ($blocked.Count -gt 0) {
                    Write-Host ""
                    Write-Host ("Skipped {0} earlier todo(s) with unmet deps: {1}" -f $blocked.Count, ($blocked -join ', '))
                }
                # Loud, never silent: a task filtered out by seat is somebody
                # else's queue, not a task that vanished.
                if ($otherSeat.Count -gt 0) {
                    Write-Host ("Skipped {0} todo(s) for another seat (this seat={1}): {2}" -f $otherSeat.Count, $wantSeat, ($otherSeat -join ', '))
                }
                if ($otherLane.Count -gt 0) {
                    Write-Host ("Skipped {0} todo(s) for another lane (this lane={1}): {2}" -f $otherLane.Count, (Get-ThisLaneId), ($otherLane -join ', '))
                }
                exit 0
            }
            $blocked += ("{0}(needs {1})" -f $t.Id, ($unmet -join ','))
        }
        Write-Host ("No ready task for seat={0}: every todo has unmet deps, is another seat's, or nothing is todo." -f $wantSeat)
        if ($blocked.Count -gt 0) { Write-Host ("Blocked: {0}" -f ($blocked -join ', ')) }
        if ($otherSeat.Count -gt 0) { Write-Host ("Other seat: {0}" -f ($otherSeat -join ', ')) }
        if ($otherLane.Count -gt 0) { Write-Host ("Other lane: {0}" -f ($otherLane -join ', ')) }
        if ($heldNames.Count -gt 0) { Write-Host ("Held by another lane: {0}" -f ($heldNames -join ', ')) }
        if ($behindNames.Count -gt 0) { Write-Host ("Closed upstream, not pulled here: {0} - pull" -f ($behindNames -join ', ')) }
        exit 1
    }

    'show' {
        $tid = Get-TaskId $Id
        Get-Content -Path (Get-TaskPath $tid) -Raw
    }

    'set-status' {
        $tid = Get-TaskId $Id
        if (-not $Status) { throw 'set-status requires -Status.' }
        $path = Get-TaskPath $tid
        $text = [System.IO.File]::ReadAllText($path)
        # Read the OLD status before overwriting it: the transition is what the
        # progress log records, and a `blocked(reason)` head is where the reason
        # lives. The dashboard's buttons write a bare `todo`, so without this
        # the reason is simply gone (T564).
        $before = ConvertFrom-Frontmatter -Path $path
        $was = if ($before) { [string]$before.Status } else { '' }

        # UN-BLOCKING NEEDS EVIDENCE (T892). Leaving a `blocked(...)` state is
        # the one transition that puts work back in front of the loop on the
        # strength of a claim nobody checked: the park recorded a condition,
        # and a bare `set-status <id> -Status todo` asserts it is met while
        # saying nothing about it. That happened twice on T443's armed watch
        # (2026-08-16 09:26, and D27's earlier reopen) and both times the next
        # turn spent its context re-verifying the same watch and re-parking it.
        # T564 made the transition visible; this makes it answerable. The gate
        # is only on the way OUT of blocked - a re-park, a claim, a close all
        # stay as cheap as they were.
        $isUnblock = ($was -match '^blocked') -and ($Status -notmatch '^blocked')
        if ($isUnblock) {
            if ($NoNote) {
                # Same shape as -NoGuardDue: the hatch stays open for a bulk
                # normalisation pass, and says out loud that it was used, so a
                # flip made under it can be explained rather than looking like
                # an evidence-backed one.
                Write-Host ("      WARNING: -NoNote bypassed the un-block evidence gate (T892) for {0}; no receipt was written." -f $tid)
            }
            elseif ([string]::IsNullOrWhiteSpace($SourceNote)) {
                $msg = @()
                $msg += ("{0}: un-blocking needs evidence. It is {1}, and moving it to '{2}' claims that park condition is satisfied." -f $tid, $was, $Status)
                if ($before -and $before.Unblock) {
                    $msg += '  Its unblock condition reads:'
                    $msg += (Format-Indented -Text $before.Unblock -Indent '    ')
                }
                else {
                    $msg += '  It records no `unblock:` condition, so say what you checked in your own words.'
                }
                $msg += ''
                $msg += ('  Re-run with -SourceNote "<what you checked and what it showed>", e.g.')
                $msg += ('    set-status {0} -Status {1} -SourceNote "powercfg PROCTHROTTLEMAX reads 99; boost is off"' -f $tid, $Status)
                $msg += '  (-NoNote is for a bulk normalisation pass only, and prints that it was used.)'
                # Printed rather than thrown: this message is several lines of
                # text a human is meant to READ, and a throw buries it under
                # PowerShell's exception furniture. Exit 2 keeps it distinct
                # from a plain usage error.
                $msg | ForEach-Object { Write-Host $_ }
                exit 2
            }
        }

        # T3128: record only shas origin already has. Refused before anything
        # is written; -NoPushCheck is the same hatch validate's push gate takes.
        if ($Commit) {
            $localOnly = @(("$Commit" -split '[,\s]+') | Where-Object { $_ } |
                Where-Object { (Get-CommitRemoteState -Sha $_) -eq 'local-only' })
            if ($localOnly.Count -gt 0) {
                if ($NoPushCheck) {
                    Write-Host ("      WARNING: -NoPushCheck recorded {0} for {1} though origin does not have it; a push-rebase will rewrite that sha (T3128)." -f ($localOnly -join ', '), $tid)
                }
                else {
                    Write-Host ("{0}: refused - commit {1} is not on origin yet, so the next push-rebase would give it a new sha and this card would name a commit that never reached origin (T3128)." -f $tid, ($localOnly -join ', '))
                    Write-Host '  Push it first, then record the sha the push prints (a rejected push rebases, and PUSHED names the new one):'
                    Write-Host '    powershell -NoProfile -File scripts\git-commit-guard.ps1 push'
                    Write-Host '  (-NoPushCheck records it anyway, for a commit deliberately left local, and says so.)'
                    exit 2
                }
            }
        }

        # No parking on the user (2026-11-29; Get-UserParkReason). Refused
        # before anything is written, so the card keeps its old status.
        $userPark = Get-UserParkReason -Status $Status -RawText $text
        if ($userPark) {
            Write-Host ("{0}: refused - a blocked task may not wait on the user ('{1}')." -f $tid, $userPark)
            Write-Host '  The user will not resolve parks (2026-11-29). Close it instead:'
            Write-Host ('    set-status {0} -Status done     when what shipped is verified by what the loop can run' -f $tid)
            Write-Host ('    set-status {0} -Status "skipped(needs-user, not run: <the step>)"  when it is not' -f $tid)
            Write-Host '  A blocked task may wait only on an event, a date (requeue-after) or other tasks (requeue-when-closed).'
            exit 2
        }

        # T2906: a close releases the guard-acks this card owns. A duplicate
        # close hands them to the survivor instead; everything is checked here,
        # before the card is written, so a refusal leaves both as they were.
        $ackCarry = @(); $ackSurvivor = $null; $ackSurvivorPath = $null
        $ackOwned = @()
        if ((Test-Done $Status) -and -not (Test-Done $was)) { $ackOwned = @(Get-OwnedGuardAcks -TaskId $tid) }
        if ($ackOwned.Count -gt 0) {
            $ackSurvivor = Get-DuplicateSurvivor $Status
            $names = ($ackOwned | ForEach-Object { $_.Guard }) -join ', '
            if ($ackSurvivor) {
                $why = $null
                $ackSurvivorPath = Join-Path $TaskDir "$ackSurvivor.md"
                if ($ackSurvivor -eq $tid) { $why = "it names $tid itself as the survivor" }
                elseif (-not (Test-Path -LiteralPath $ackSurvivorPath)) { $why = "there is no task $ackSurvivor" }
                else {
                    $sv = ConvertFrom-Frontmatter -Path $ackSurvivorPath
                    if ($sv -and (Test-Done ([string]$sv.Status))) { $why = "$ackSurvivor is closed ($($sv.Status)), so it cannot own a red" }
                }
                if ($why) {
                    Write-Host ("{0}: refused - it owns guard-ack(s) {1}, and the duplicate close cannot carry them: {2}." -f $tid, $names, $why)
                    Write-Host '  Closing it would expire the ack and re-arm the guard over a red that is still filed (T2906).'
                    Write-Host '  Name an open survivor, or hand each guard over first:'
                    foreach ($a in $ackOwned) { Write-Host ("    parity-tasks.ps1 guard-ack <open Tid> -Guard {0}" -f $a.Guard) }
                    exit 2
                }
                $ackCarry = $ackOwned
            }
            else {
                Write-Host ("      guard-ack released: {0} owned {1}; the guard reads DUE again until its harness runs green (an ack ends with its task)" -f $tid, $names)
            }
        }

        $json = ConvertTo-Json $Status -Compress
        $new = [regex]::Replace($text, '(?m)^status:\s*.*$', "status: $json", 1)
        if ($Commit) {
            $existing = if ($before) { $before.Commits } else { @() }
            $allCommits = @($existing) + @($Commit)
            $listJson = '[' + (($allCommits | ForEach-Object { ConvertTo-Json $_ -Compress }) -join ', ') + ']'
            $new = [regex]::Replace($new, '(?m)^commits:\s*.*$', "commits: $listJson", 1)
        }
        Write-TaskFileText -Path $path -Text $new
        Write-Host ("{0} -> {1}" -f $tid, $Status)

        # T1981: the ledger follows the status. in-progress is a claim; any
        # other status releases this lane's claim so the other lane can have
        # the task. Warn, never fail: the file write above is the record, and
        # a ledger hiccup must not turn a status flip into an error.
        if ($LedgerOn) {
            try {
                if ($Status -match '^in-progress') {
                    $r = Set-LedgerClaim -Id $tid -Lane (Get-ThisLane) -Root $RepoRoot
                    if (-not $r.Claimed) {
                        Write-Host ("      WARNING: HELD BY OTHER LANE: {0} (lane {1}) - the status is written, but the ledger still gives it to that lane until its claim is released or expires." -f $tid, $r.Holder.lane)
                    }
                }
                # GHOZTTY_LOOP_LEDGER_NO_RESERVE=1 restores the T1981
                # release-at-close, for the harness's negative control only.
                elseif ((Test-LedgerClosedStatus $Status) -and $env:GHOZTTY_LOOP_LEDGER_NO_RESERVE -ne '1') {
                    # T2033: done/skipped/blocked is NOT a release. The other
                    # worktree reads this task as todo until the close is
                    # pushed and pulled, so the ledger keeps it reserved until
                    # then (Update-LedgerReservations ends it).
                    $r = Set-LedgerReservation -Id $tid -Lane (Get-ThisLane) -Root $RepoRoot -Status $Status -Path $path
                    if ($r.Result -eq 'reserved') { Write-Host ("      ledger: {0} stays reserved to this lane until the close reaches the other lane (T2033)" -f $tid) }
                }
                else {
                    # T2386: back to todo after a SPLIT (or any edit to the task
                    # itself) is not a plain release. The other worktree reads
                    # the bare todo without the split until it is pushed and
                    # pulled, and would hand the whole scope out again - so the
                    # ledger holds it, exactly like a close, until the upstream
                    # copy is this one. A plain abandonment still releases.
                    $scope = $null
                    if ($Status -match '^todo' -and $env:GHOZTTY_LOOP_LEDGER_NO_RESERVE -ne '1') {
                        $scope = Get-LedgerReleaseScope -Id $tid -Path $path
                    }
                    if ($null -ne $scope -and $scope.Count -gt 0) {
                        $sha = Get-LedgerTextHash ([System.IO.File]::ReadAllText($path))
                        $r = Set-LedgerReservation -Id $tid -Lane (Get-ThisLane) -Root $RepoRoot -Status 'todo' -Path $path -Sha $sha
                        if ($r.Result -eq 'reserved') {
                            Write-Host ("      ledger: {0} stays reserved to this lane until the release reaches the other lane ({1}) (T2386)" -f $tid, ($scope -join '; '))
                        }
                    }
                    else {
                        $r = Clear-LedgerClaim -Id $tid -Lane (Get-ThisLane)
                        if ($r.Result -eq 'cleared') { Write-Host ("      ledger: released this lane's claim on {0}" -f $tid) }
                    }
                }
            }
            catch { Write-Host ("      WARNING: ledger not updated for {0}: {1}" -f $tid, $_.Exception.Message) }
        }

        # Journal the transition. A status change is the single most consequential
        # edit anyone makes to a task - it is what puts work into the queue and
        # takes it out - and until T564 it was the only edit that left no trace
        # at all. On 2026-08-07 that let a one-click reopen of T443's armed watch
        # look exactly like an evidence-backed one, and the loop spent a turn
        # re-deriving a park it had already recorded.
        if (-not $NoNote -and $was -ne $Status) {
            $from = if ($was) { $was } else { '(none)' }
            $line = "status: {0} -> {1}" -f $from, $Status
            # T861: never journal an unattributed transition. A caller who did
            # not name a source gets one synthesized from what the script can
            # see for free, so the line reads "(by cli: David, from pwsh, in
            # ghoztty)" rather than saying nothing at all.
            $by = if ($SourceNote) { $SourceNote } else { Get-DefaultSourceNote }
            $line += (" (by {0})" -f $by)
            if ($Commit) { $line += (" [commit {0}]" -f $Commit) }
            Add-ProgressNote -Path $path -SessionId $Session -NoteText $line
            Write-Host ("      journaled: {0}" -f $line)
        }

        # T2906: carry the acks checked above to the survivor, receipt on both.
        foreach ($a in $ackCarry) {
            $old = $a.Doc
            $oldReason = [string]$old.reason
            $doc = [ordered]@{
                guard       = $a.Guard
                task        = $ackSurvivor
                reason      = ("carried from {0} (closed as its duplicate){1}" -f $tid, $(if ($oldReason) { ": $oldReason" } else { '' }))
                at          = (Get-Date).ToString('yyyy-MM-ddTHH:mm:sszzz')
                carriedFrom = $tid
            }
            [System.IO.File]::WriteAllText($a.Path, ((ConvertTo-Json -InputObject $doc) -replace "`r`n", "`n") + "`n",
                (New-Object System.Text.UTF8Encoding($false)))
            Add-ProgressNote -Path $path -SessionId $Session -NoteText (
                "guard-ack '{0}' carried to {1}, the survivor of this duplicate close" -f $a.Guard, $ackSurvivor)
            Add-ProgressNote -Path $ackSurvivorPath -SessionId $Session -NoteText (
                "owns the red of acceptance guard '{0}' (guard-ack carried from {1}, closed as a duplicate of this card): validate passes on that guard while this task is open" -f $a.Guard, $tid)
            Write-Host ("      GUARD-ACK CARRIED: {0} {1} -> {2}; commit {3}" -f $a.Guard, $tid, $ackSurvivor, $a.Path)
        }

        # T1315: closing a task the USER reported asks for the release that
        # carries the fix, here, rather than leaving it as a step a turn has to
        # remember. T1294 made the same-day publish possible and left the
        # asking to discipline; on 2026-09-03 that cost the user a second
        # download of the same broken installer and a second report of a bug
        # already fixed. A closed user report is not done from where they are
        # standing until the fix has shipped, so the close and the request are
        # one act. The receipt goes in the progress log, and `validate` fails a
        # closed user report that has none - so a request that could not be
        # written is loud instead of silent.
        if ($Status -eq 'done' -and $before -and $before.UserReport) {
            $pubScript = Join-Path $PSScriptRoot 'daily-publish.ps1'
            $reason = "{0}: {1}" -f $tid, $(if ($before.Title) { $before.Title } else { 'a task the user reported' })
            # PS 5.1 hands a native exe each argument wrapped in quotes but does
            # NOT escape quotes inside it, so a title quoting an error message
            # ("error starting IO thread ...", T3251) split into stray positional
            # arguments and the request was never written. A reason is prose for
            # a log line: single quotes read the same, and a trailing backslash
            # (which would escape the closing quote) is dropped for the same reason.
            $reason = ($reason -replace '"', "'").TrimEnd('\')
            # A fixture task dir is somebody testing this script; it must not
            # write the real box's publish request. GHOZTTY_PUBLISH_REQUEST_PATH
            # is how the acceptance harness points the write at its own sandbox
            # and reads it back. Unset in every real run.
            $reqPath = [string]$env:GHOZTTY_PUBLISH_REQUEST_PATH
            if ($TaskDirGiven -and -not $reqPath) {
                Write-Host ("      (fixture task dir: no publish request filed for {0})" -f $tid)
            }
            elseif (-not (Test-Path -LiteralPath $pubScript)) {
                Write-Host ("PUBLISH REQUEST FAILED: {0} is a user report and {1} is missing - ask for the release by hand" -f $tid, $pubScript)
            }
            else {
                $reqArgs = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $pubScript, '-Request', '-Reason', $reason)
                if ($reqPath) { $reqArgs += @('-RequestPath', $reqPath) }
                # T1689: record the request at the FIX, not at HEAD. A close
                # runs after the fix is committed - often after the release that
                # carries it - and HEAD by then is a tracker commit, which made
                # the next boundary cut a release with nothing in it.
                $fixSha = if ($Commit) { (("$Commit" -split '[,\s]+') | Where-Object { $_ } | Select-Object -First 1) } else { '' }
                if ($fixSha) { $reqArgs += @('-AtCommit', $fixSha) }
                $reqOut = & powershell.exe @reqArgs 2>&1 | Out-String
                if ($LASTEXITCODE -eq 0) {
                    Add-ProgressNote -Path $path -SessionId $Session -NoteText ("publish request filed: {0}" -f $reason)
                    Write-Host ("PUBLISH REQUESTED: {0} - step 6.5's daily-publish run ships this fix today, whatever the day's watermark says" -f $reason)
                }
                else {
                    Write-Host ("PUBLISH REQUEST FAILED: {0} is a user report but the request was not recorded - run: daily-publish.ps1 -Request -Reason `"{1}`"" -f $tid, $reason)
                    foreach ($line in ($reqOut -split "`r?`n")) { if ($line.Trim()) { Write-Host ("  " + $line.TrimEnd()) } }
                }
            }
        }

        # Restate what the parker asked for, at the moment somebody says it is
        # satisfied (T892). The condition is written down precisely so it can be
        # checked, and the one place it was never shown was the command that
        # ends the wait - T857's is machine-checkable (`powercfg
        # PROCTHROTTLEMAX` must read 99) and the reopen that skipped it read 100.
        if ($isUnblock -and $before -and $before.Unblock) {
            Write-Host  "      unblock condition you are claiming is satisfied:"
            Write-Host (Format-Indented -Text $before.Unblock -Indent '        ')
        }
    }

    'set-order' {
        $tid = Get-TaskId $Id
        if ($null -eq $Order) { throw 'set-order requires -Order (a number; decimals are fine).' }
        $path = Get-TaskPath $tid
        $text = [System.IO.File]::ReadAllText($path, [System.Text.Encoding]::UTF8)
        # Invariant culture: a machine with a comma decimal separator would
        # otherwise write "order: 2,5", which reads back as absent.
        $num = ([double]$Order).ToString([System.Globalization.CultureInfo]::InvariantCulture)
        if ($text -match '(?m)^order:\s*.*$') {
            $new = [regex]::Replace($text, '(?m)^order:\s*.*$', "order: $num", 1)
        }
        else {
            $new = [regex]::Replace($text, '(?m)^(title:\s*.*)$', "`$1`norder: $num", 1)
        }
        Write-TaskFileText -Path $path -Text $new
        Write-Host ("{0} -> order {1}" -f $tid, $num)
    }

    # Tags were introduced by T502 on `new` alone, so the only way to give an
    # already-filed task a category was to hand-edit its frontmatter - which is
    # why several hundred tasks carried none and the dashboard's category
    # filter simply could not see them (T503). This is that missing verb: the
    # same closed vocabulary `new -Tags` validates against, applied to a task
    # that already exists.
    'set-tags' {
        $tid = Get-TaskId $Id
        $tagList = @(Get-TagList $Tags)
        if ($tagList.Count -eq 0) {
            throw "set-tags requires -Tags (one or more of: $($ValidTags -join ', '))."
        }
        $path = Get-TaskPath $tid
        $text = [System.IO.File]::ReadAllText($path, [System.Text.Encoding]::UTF8)

        # Read what is there now so the line this prints names the change
        # rather than only its result - a bulk backfill is read as a diff.
        $old = @()
        $om = [regex]::Match($text, '(?m)^tags:\s*\[(.*)\]\s*$')
        if ($om.Success) {
            foreach ($piece in ($om.Groups[1].Value -split ',')) {
                $piece = $piece.Trim().Trim('"').Trim()
                if ($piece) { $old += $piece }
            }
        }

        $final = @()
        if ($Add) { foreach ($t in $old) { if ($final -notcontains $t) { $final += $t } } }
        foreach ($t in $tagList) { if ($final -notcontains $t) { $final += $t } }

        $tagsJson = '[' + (($final | ForEach-Object { ConvertTo-Json $_ -Compress }) -join ', ') + ']'
        if ($om.Success) {
            $new = [regex]::Replace($text, '(?m)^tags:\s*\[.*\]\s*$', "tags: $tagsJson", 1)
        }
        elseif ($text -match '(?m)^tags:\s*.*$') {
            $new = [regex]::Replace($text, '(?m)^tags:\s*.*$', "tags: $tagsJson", 1)
        }
        elseif ($text -match '(?m)^priority:\s*.*$') {
            # Where `new` puts it, so a backfilled file is shaped like a fresh
            # one and a reader is not hunting for the field.
            $new = [regex]::Replace($text, '(?m)^(priority:\s*.*)$', "`$1`ntags: $tagsJson", 1)
        }
        elseif ($text -match '(?m)^seat:\s*.*$') {
            $new = [regex]::Replace($text, '(?m)^(seat:\s*.*)$', "`$1`ntags: $tagsJson", 1)
        }
        else {
            $new = [regex]::Replace($text, '(?m)^(status:\s*.*)$', "`$1`ntags: $tagsJson", 1)
        }
        if ($new -eq $text) {
            Write-Host ("{0} -> tags {1} (unchanged)" -f $tid, ($final -join ','))
            break
        }
        Write-TaskFileText -Path $path -Text $new
        $wasText = if ($old.Count) { $old -join ',' } else { 'none' }
        Write-Host ("{0} -> tags {1} (was {2})" -f $tid, ($final -join ','), $wasText)
    }

    'set-priority' {
        $tid = Get-TaskId $Id
        if (-not $Priority) { throw 'set-priority requires -Priority (P0|P1|P2|P3).' }
        $path = Get-TaskPath $tid
        $text = [System.IO.File]::ReadAllText($path, [System.Text.Encoding]::UTF8)
        # Read the OLD priority before overwriting it, so the journal below can
        # name what changed rather than only what it became.
        $oldPriority = 'untriaged'
        $om = [regex]::Match($text, '(?m)^priority:\s*"?(P\d)"?\s*$')
        if ($om.Success) { $oldPriority = $om.Groups[1].Value }
        $json = ConvertTo-Json $Priority -Compress
        if ($text -match '(?m)^priority:\s*.*$') {
            $new = [regex]::Replace($text, '(?m)^priority:\s*.*$', "priority: $json", 1)
        }
        else {
            # A file written before priorities existed has no line to replace,
            # so put one directly under status: where every triaged file has it.
            $new = [regex]::Replace($text, '(?m)^(status:\s*.*)$', "`$1`npriority: $json", 1)
        }
        if ($Summary) {
            $why = ConvertTo-Json $Summary -Compress
            if ($new -match '(?m)^triage-reason:\s*.*$') {
                $new = [regex]::Replace($new, '(?m)^triage-reason:\s*.*$', "triage-reason: $why", 1)
            }
            else {
                $new = [regex]::Replace($new, '(?m)^(priority:\s*.*)$', "`$1`ntriage-reason: $why", 1)
            }
        }
        # T1315: re-triage is where somebody realises a task came from a user
        # report - the report arrives as a sentence in the terminal and the
        # task gets filed from it minutes later, often by a different hand. The
        # flag is additive on purpose: this cannot un-set it, because "actually
        # nobody reported this" is not a thing triage discovers.
        $flagged = $false
        if ($UserReport -and $new -notmatch '(?m)^user-report:\s*true\s*$') {
            if ($new -match '(?m)^user-report:\s*.*$') {
                $new = [regex]::Replace($new, '(?m)^user-report:\s*.*$', 'user-report: true', 1)
            }
            else {
                $new = [regex]::Replace($new, '(?m)^(priority:\s*.*)$', "`$1`nuser-report: true", 1)
            }
            $flagged = $true
        }
        Write-TaskFileText -Path $path -Text $new
        if ($flagged) {
            Add-ProgressNote -Path $path -SessionId $Session -NoteText 'user-report: true (closing this task now asks for the release that carries the fix)'
            Write-Host ("      {0} is a user report: closing it will file a publish request" -f $tid)
        }
        # Journalled for the same reason `set-status` is (T564): since D55 the
        # priority IS the queue position, so re-prioritising a task moves what
        # the loop does next - and a re-triage that changed the head of the
        # queue used to leave no trace of what it displaced or why. Skipped when
        # nothing moved, so a bulk normalisation pass does not write 200 entries
        # saying P1 -> P1.
        if ($oldPriority -ne $Priority -and -not $NoNote) {
            $why = if ($SourceNote) { " ($SourceNote)" } elseif ($Summary) { " ($Summary)" } else { '' }
            Add-ProgressNote -Path $path -NoteText "priority: $oldPriority -> $Priority$why" -SessionId $Session
        }
        Write-Host ("{0} -> {1} (was {2})" -f $tid, $Priority, $oldPriority)
    }

    'new' {
        if (-not $Title) { throw 'new requires -Title.' }

        # Under `-File`, PowerShell hands `-Deps T01,T155` over as ONE string, so
        # split every element on commas rather than trusting the array binding.
        $depList = @()
        foreach ($d in $Deps) {
            foreach ($piece in ($d -split ',')) {
                $piece = $piece.Trim()
                if ($piece) { $depList += (Get-TaskId $piece) }
            }
        }
        $depsJson = '[]'
        if ($depList.Count -gt 0) {
            $depsJson = '[' + (($depList | ForEach-Object { ConvertTo-Json $_ -Compress }) -join ', ') + ']'
        }
        # A new task is UNORDERED unless told otherwise: it joins the tail of
        # the queue rather than silently landing wherever a default put it.
        $orderJson = 'null'
        if ($null -ne $Order) {
            $orderJson = ([double]$Order).ToString([System.Globalization.CultureInfo]::InvariantCulture)
        }

        # `all` is a filter, not a seat a task can hold.
        $seatValue = if ($Seat -and $Seat -ne 'all') { $Seat } else { $DefaultSeat }
        $priorityValue = if ($Priority) { $Priority } else { $DefaultPriority }

        $tagList = @(Get-TagList $Tags)
        $tagsJson = '[]'
        if ($tagList.Count -gt 0) {
            $tagsJson = '[' + (($tagList | ForEach-Object { ConvertTo-Json $_ -Compress }) -join ', ') + ']'
        }

        # Read the tracker ONCE: the max id and the duplicate check are both
        # questions about the same list.
        $existing = @(Get-AllTasks)

        # T651: say so BEFORE the file is written when an existing task looks
        # like this one. A warning, never a refusal - see Get-SimilarTasks.
        if (-not $NoSimilarCheck) {
            $simArgs = @{ Title = $Title; Tasks = $existing }
            if ($null -ne $MinScore) { $simArgs['MinScore'] = [double]$MinScore }
            Write-SimilarWarning -Matches (Get-SimilarTasks @simArgs) -Title $Title
        }

        # Allocate the next free id by CREATING the file atomically. A racing
        # agent that picked the same number loses the CreateNew and we retry,
        # so two sessions can never mint the same id.
        $max = 0
        foreach ($t in $existing) {
            $n = [int]([regex]::Match($t.Id, '\d+').Value)
            if ($n -gt $max) { $max = $n }
        }

        # T1981: the files on disk are only THIS worktree's view. Another lane
        # may already have minted ids past them that it has not pushed, so the
        # first candidate comes from the shared ledger, which reserves it
        # before the lock is released. CreateNew below still guards this
        # worktree's own races.
        $first = $max + 1
        if ($LedgerOn) { $first = Reserve-LedgerId -DiskMax $max }

        # T1053: the file is written WHOLE to a temp name first and then renamed
        # onto `T<n>.md`. A rename without replace fails when the target exists,
        # so it is the same atomic claim the old CreateNew made - but it only
        # ever lands a complete file. The old shape created `T<n>.md` empty and
        # then wrote into it, so a write that failed (on 2026-08-21, a full
        # disk) left a zero-byte corpse holding the id. The temp name starts
        # with a dot and is not `T*.md`, so nothing that lists tasks sees it.
        $tmp = Join-Path $TaskDir ('.new-{0}-{1}.tmp' -f $PID, [guid]::NewGuid().ToString('N'))
        $created = $null
        $writeError = $null
        $burned = $null
        for ($n = $first; $n -lt $first + 49; $n++) {
            $tid = "T$n"
            $path = Join-Path $TaskDir "$tid.md"
            if (Test-Path -LiteralPath $path) { continue }   # taken (possibly by the other agent, this second)
            try {
                $body = if ($Summary) { $Summary } else { $ScaffoldSummary }
                $lines = @(
                    '---'
                    "id: $tid"
                    ("title: " + (ConvertTo-Json $Title -Compress))
                    "order: $orderJson"
                    "deps: $depsJson"
                    'status: "todo"'
                    'commits: []'
                    ("seat: " + (ConvertTo-Json $seatValue -Compress))
                    ("priority: " + (ConvertTo-Json $priorityValue -Compress))
                    "tags: $tagsJson"
                )
                # Written only when true (T1315): an absent field already means
                # "not a user report", and stamping `user-report: false` into
                # every task file would make the one that matters harder to see.
                if ($UserReport) { $lines += 'user-report: true' }
                # T1560: a card whose done is one runnable command says so at
                # filing, so it can prove itself fixed the first time asked.
                # PS 5.1 writes ' as ' - valid JSON, unreadable on a card,
                # and a grep check is mostly single quotes.
                if ($Verify) { $lines += ("verify: " + ((ConvertTo-Json $Verify -Compress) -replace '\\u0027', "'")) }
                $lines += @(
                    '---'
                    ''
                    "# $tid - $Title"
                    ''
                    '## Summary'
                    ''
                    $body
                    ''
                    # Every task carries validation criteria from birth: the
                    # observable checks that prove it is done. The turn that
                    # lands it ticks them and records HOW each was verified.
                    '## Validation criteria'
                    ''
                    $ScaffoldCriteria
                    ''
                )
                $bytes = [System.Text.Encoding]::UTF8.GetBytes(($lines -join "`n"))
                $fs = [System.IO.File]::Open($tmp, [System.IO.FileMode]::Create, [System.IO.FileAccess]::Write)
                try {
                    $fs.Write($bytes, 0, $bytes.Length)
                    # Fault injection for the acceptance harness: fail AFTER
                    # some bytes are down, which is the full-disk shape.
                    if ($env:GHOZTTY_TASKS_FAULT -eq 'write') { throw 'injected write failure (GHOZTTY_TASKS_FAULT=write)' }
                    $fs.Flush($true)
                }
                finally {
                    $fs.Close()
                }
            }
            catch {
                $writeError = $_.Exception.Message; $burned = $tid
                break
            }
            try {
                [System.IO.File]::Move($tmp, $path)
            }
            catch {
                # Lost the race for this number: the other agent's rename landed
                # between our Test-Path and ours. Anything else is a real failure.
                if (Test-Path -LiteralPath $path) { continue }
                $writeError = $_.Exception.Message; $burned = $tid
                break
            }
            $created = $tid
            break
        }
        # Every failure above is caught, so this always runs; a temp left by
        # a failed write must not outlive the call.
        if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue }

        if ($writeError) {
            # Say which id was spent and that NOTHING was filed, so a turn
            # re-runs instead of assuming the task landed. The id stays a gap:
            # gaps are harmless, a half-written file is not.
            $gap = if ($LedgerOn) { ' It was reserved in the ledger, so it stays a gap.' } else { '' }
            throw ("NOT FILED: writing {0} failed ({1}). Nothing was filed and no {0}.md was left behind.{2} Fix the cause and run new again." -f $burned, $writeError, $gap)
        }
        if (-not $created) { throw 'Could not allocate a task id.' }
        # A CreateNew retry may have stepped past the reserved number; the
        # ledger must never hand out an id below one that now exists.
        if ($LedgerOn) {
            try { [void](Set-LedgerMaxIdAtLeast -N ([int]$created.Substring(1))) }
            catch { Write-Host ("      WARNING: ledger high-water mark not raised to {0}: {1}" -f $created, $_.Exception.Message) }
        }
        Write-Host ("created {0}: docs/design/windows-parity-tasks/{0}.md" -f $created)
        # T1758: validate refuses a card filed with the placeholder Summary, so
        # say it now, while the turn that knows what the card is about is here.
        if (-not $Summary) {
            Write-Host ("      note: {0}'s Summary is the TODO placeholder - write it (defect, evidence, fix, validation) before you commit; validate refuses it as SCAFFOLD SUMMARY" -f $created)
        }
    }

    # T651. The duplicate question asked on its own, so a turn can check
    # before it writes a title - and so the heuristic is testable without
    # creating a file every time.
    'rot-scan' {
        # T1474. The sweep version of the ROT: lines `next` prints: every open
        # card (this seat) whose quoted `path:line` has moved or changed since
        # the card quoted it, or whose count/uniqueness claim is about a
        # directory that has changed since. A REPORT for the daily triage -
        # exit 0 whatever it finds, because a card whose evidence moved is a
        # prompt to re-measure, never proof that it is wrong.
        #
        # `rot-scan T1047,T736` asks about named cards whatever their status;
        # `-At <rev>` reads the cards and the code as they stood at that
        # revision, which is how the check is proved against the cards T676
        # found by hand.
        $root = Get-RepoRootFor $TaskDir
        if (-not $root) {
            Write-Host "rot-scan: $TaskDir is not inside a git repository, so there is no history to ask."
            exit 1
        }
        # Ask git where the task dir sits in the repo rather than trimming the
        # root's length off the path: under a junction (an acceptance worker's
        # mirror) git reports the RESOLVED root while $TaskDir keeps the mirror
        # path, and the trim produced a garbage path that `git show` could not
        # find - every card read "no such card at <rev>" (T1661).
        $taskRel = ((& git -C $TaskDir rev-parse --show-prefix 2>$null | Select-Object -First 1) -as [string])
        $taskRel = ([string]$taskRel).Trim().TrimEnd('/') -replace '\\', '/'
        $rev = $null
        if ($At) {
            $rev = (& git -C $root rev-parse --verify --quiet ($At + '^{commit}') 2>$null | Select-Object -Last 1)
            if (-not $rev) { Write-Host "rot-scan: -At '$At' is not a commit."; exit 2 }
            $rev = $rev.Trim()
        }
        $wantSeat = if ($Seat) { $Seat } else { Get-ThisSeat }
        $named = @()
        if ($Id) { $named = @($Id -split '[,\s]+' | Where-Object { $_ }) }

        # Card id -> its text, at $rev or on disk.
        $cards = [ordered]@{}
        if ($named.Count -gt 0) {
            foreach ($n in $named) { $cards[$n] = $null }
        } elseif ($rev) {
            foreach ($f in @(& git -C $root ls-tree --name-only $rev ($taskRel + '/') 2>$null)) {
                $leaf = $f.Substring($f.LastIndexOf('/') + 1)
                if ($leaf -match '^(T\w+)\.md$') { $cards[$Matches[1]] = $null }
            }
        } else {
            foreach ($f in @(Get-ChildItem -LiteralPath $TaskDir -Filter 'T*.md' -File)) { $cards[$f.BaseName] = $null }
        }

        $scanned = 0; $flagged = 0; $total = 0
        foreach ($cid in @($cards.Keys)) {
            $rel = "$taskRel/$cid.md"
            $cardText = $null
            if ($rev) {
                # A card that did not exist at $rev is a git error, and git's
                # stderr under ErrorAction Stop would end the whole sweep.
                try {
                    $lines = @(& git -C $root show ($rev + ':' + $rel) 2>$null)
                    if ($LASTEXITCODE -eq 0) { $cardText = $lines -join "`n" }
                } catch { $cardText = $null }
            } else {
                $p = Join-Path $TaskDir "$cid.md"
                if (Test-Path -LiteralPath $p) { $cardText = [System.IO.File]::ReadAllText($p) }
            }
            if ($null -eq $cardText) {
                if ($named.Count -gt 0) { Write-Host ("{0,-7} (no such card{1})" -f $cid, $(if ($rev) { " at $At" } else { '' })) }
                continue
            }
            if ($named.Count -eq 0) {
                $st = if ($cardText -match '(?m)^status:\s*"?([^"\r\n]*)') { $Matches[1].Trim() } else { '' }
                if ($st -notmatch '^(todo|in-progress)') { continue }
                $se = if ($cardText -match '(?m)^seat:\s*"?(\w+)') { $Matches[1] } else { 'win' }
                if (-not (Test-SeatMatch $se $wantSeat)) { continue }
            }
            $scanned++
            $found = @(Get-CardRot -Root $root -CardRel $rel -Text $cardText -Rev $rev)
            if ($found.Count -eq 0) {
                if ($named.Count -gt 0) { Write-Host ("{0,-7} fresh" -f $cid) }
                continue
            }
            $flagged++; $total += $found.Count
            # Frontmatter titles are JSON-escaped (' for an apostrophe).
            $title = if ($cardText -match '(?m)^title:\s*"?(.*?)"?\s*$') { try { [regex]::Unescape($Matches[1]) } catch { $Matches[1] } } else { '' }
            Write-Host ("{0,-7} rot={1}  {2}" -f $cid, $found.Count, $title)
            foreach ($f in $found) { Write-Host ("     {0} {1} - {2}" -f $f.Kind, $f.Ref, $f.Detail) }
        }
        $where = if ($rev) { " at $At" } else { '' }
        Write-Host ("rot-scan: {0} card(s) read{1}; {2} carry evidence that has moved ({3} finding(s)). Each is a prompt to RE-MEASURE the card's scope, not a verdict." -f `
                $scanned, $where, $flagged, $total)
        exit 0
    }

    'similar' {
        # T1454: `-All` asks the backlog-wide question instead - every open task
        # against every other, grouped into clusters.
        if ($All) {
            $ms = if ($null -ne $MinScore) { [double]$MinScore } else { 0.42 }
            $wantSeat = if ($Seat) { $Seat } else { 'all' }
            $report = Get-SimilarClusters -Tasks @(Get-AllTasks) -MinScore $ms -WantSeat $wantSeat
            Write-SimilarClusters -Report $report -MinScore $ms -Limit $Top
            break
        }
        $wanted = if ($Title) { $Title } elseif ($Summary) { $Summary } else { '' }
        if (-not $wanted) { throw 'similar requires -Title (or -All for the whole backlog).' }
        $simArgs = @{ Title = $wanted; Tasks = @(Get-AllTasks) }
        if ($null -ne $MinScore) { $simArgs['MinScore'] = [double]$MinScore }
        # Default to the same short list `new` prints; -Top widens it when a
        # human is actually surveying rather than filing.
        if ($PSBoundParameters.ContainsKey('Top') -and $Top -gt 0) { $simArgs['Limit'] = $Top }
        $simMatches = @(Get-SimilarTasks @simArgs)
        if ($simMatches.Count -eq 0) {
            Write-Host ("NO SIMILAR: nothing in the tracker looks like `"{0}`"." -f $wanted)
        }
        else {
            Write-SimilarWarning -Matches $simMatches -Title $wanted
        }
    }

    'note' {
        $tid = Get-TaskId $Id
        if (-not $Text) { throw 'note requires -Text.' }
        $path = Get-TaskPath $tid
        Add-ProgressNote -Path $path -SessionId $Session -NoteText $Text
        Write-Host ("{0}: progress note added" -f $tid)
        # T1981: a note is the loop's heartbeat on its task, so it keeps this
        # lane's claim from ageing out. Silent when this lane holds nothing.
        if ($LedgerOn) {
            try { [void](Update-LedgerClaimTouch -Id $tid -Lane (Get-ThisLane)) }
            catch { Write-Host ("      WARNING: ledger heartbeat not written for {0}: {1}" -f $tid, $_.Exception.Message) }
        }
    }

    # T1981. What the cross-lane ledger says right now: the high-water mark,
    # and which lane holds which task. Read-only - it never prunes or writes.
    'ledger' {
        $lp = Get-LedgerPath
        if (-not $LedgerOn) {
            $why = if (-not $lp) { 'GHOZTTY_LOOP_LEDGER=off' } else { '-TaskDir fixture run with no GHOZTTY_LOOP_LEDGER' }
            Write-Host ("LEDGER OFF ({0}): next/new decide from this worktree's files alone." -f $why)
            break
        }
        $l = Read-Ledger
        $me = Get-ThisLane
        Write-Host ("ledger:    {0}" -f $lp)
        Write-Host ("this lane: {0}" -f $me)
        Write-Host ("maxId:     T{0}" -f $l.maxId)
        Write-Host ("ttl:       {0} min" -f (Get-LedgerTtlMinutes))
        $keys = @($l.claims.Keys | Sort-Object { [int]([regex]::Match($_, '\d+').Value) }, { $_ })
        if ($keys.Count -eq 0) { Write-Host 'claims:    none'; break }
        Write-Host ("claims:    {0}" -f $keys.Count)
        $now = (Get-Date).ToUniversalTime()
        foreach ($k in $keys) {
            $c = $l.claims[$k]
            $t = ConvertTo-LedgerTime $c.touched
            $age = if ($t) { '{0:N0}m ago' -f ($now - $t).TotalMinutes } else { 'unknown' }
            $state = if (Test-LedgerClaimLive -Claim $c -Now $now) { 'live' } else { 'EXPIRED' }
            $mine = if ($c.lane -eq $me) { ' [this lane]' } else { '' }
            # T2033: a reservation names the close it is holding the task for.
            # T2386: a release (back to todo after a split) says so.
            $kind = if (Test-LedgerReleaseReservation $c) { 'released' } else { 'reserved' }
            $res = if ($c.closed) { '  {0}({1}{2})' -f $kind, $c.closed, $(if ($c.pushedAt) { ', pushed' } else { ', unpushed' }) } else { '' }
            Write-Host ("  {0,-7} {1,-7} lane={2}{3}{4}  touched {5}  root={6}" -f $k, $state, $c.lane, $mine, $res, $age, $c.root)
        }
    }

    'ack-stranded' {
        # T847: hand the stranded paths snapshotted at claim time to an OPEN
        # task, so validate stops failing on them without the gate going quiet.
        # The handoff is journaled into the task, which is what makes it a
        # receipt rather than a mute: whoever picks the task up sees exactly
        # which paths it owes.
        $tid = Get-TaskId $Id
        $t = ConvertFrom-Frontmatter -Path (Get-TaskPath $tid)
        if ($null -eq $t) { throw "ack-stranded: cannot read $tid." }
        if (Test-Done $t.Status) { throw "ack-stranded: $tid is closed ($($t.Status)); the ack must name a task that will actually resolve the paths." }
        $strandedRepo = $RepoRoot
        if ($env:GHOZTTY_STRANDED_REPO) { $strandedRepo = $env:GHOZTTY_STRANDED_REPO }
        $strandedPath = Join-Path (Join-Path $strandedRepo 'temp') 'go-loop.stranded.json'
        if (-not (Test-Path -LiteralPath $strandedPath)) { throw "ack-stranded: no stranded-work snapshot at $strandedPath (nothing to acknowledge)." }
        $snap = Get-Content -LiteralPath $strandedPath -Raw | ConvertFrom-Json
        $snap | Add-Member -NotePropertyName ackTask -NotePropertyValue $tid -Force
        $snap | Add-Member -NotePropertyName ackPaths -NotePropertyValue @($snap.paths) -Force
        ($snap | ConvertTo-Json -Depth 4) | Out-File -FilePath $strandedPath -Encoding utf8
        Add-ProgressNote -Path (Get-TaskPath $tid) -SessionId $Session -NoteText (
            "took over stranded working-tree paths (dirty since before this turn's claim): " + (@($snap.paths) -join ', '))
        Write-Host ("{0} now owns {1} stranded path(s); validate passes while it stays open" -f $tid, @($snap.paths).Count)
    }

    'guard-ack' {
        # T1165: the guard-due twin of ack-stranded. guard-due.ps1 does the
        # refusing and writes the ack; this verb adds the receipt in the task,
        # so whoever picks the task up sees which guard is waiting on it.
        $tid = Get-TaskId $Id
        if (-not $Guard) { throw "guard-ack: name the one guard being handed to $tid (-Guard <name>)." }
        $dueScript = Join-Path $PSScriptRoot 'guard-due.ps1'
        $guardRepo = $RepoRoot
        if ($env:GHOZTTY_GUARD_DUE_REPO) { $guardRepo = $env:GHOZTTY_GUARD_DUE_REPO }
        $dueArgs = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $dueScript, 'ack', '-Repo', $guardRepo,
            '-Guard', $Guard, '-Task', $tid)
        if ($Summary) { $dueArgs += @('-Reason', $Summary) }
        $ackOut = @(& powershell @dueArgs 2>&1 | ForEach-Object { $_.ToString() })
        $ackCode = $LASTEXITCODE
        foreach ($line in $ackOut) { Write-Host $line }
        if ($ackCode -ne 0) { exit $ackCode }
        $taskPath = Join-Path (Join-Path $guardRepo 'docs\design\windows-parity-tasks') "$tid.md"
        Add-ProgressNote -Path $taskPath -SessionId $Session -NoteText (
            "owns the red of acceptance guard '$Guard' (guard-ack): validate passes on that guard while this task is open" +
            $(if ($Summary) { " - $Summary" } else { '' }))
    }

    'stale-scan' {
        # The sweep, as a report (T404). Ranks this seat's open todos by how
        # much the code they name has moved since they were filed, so "which of
        # these 400 claims about the code might already be false?" is one
        # command instead of four hundred greps.
        #
        # ONE git pass for the whole queue. Per-task `git log` calls were the
        # obvious shape and cost ~400 process spawns; this walks the history
        # once with --name-only and intersects in memory.
        $root = Get-RepoRootFor $TaskDir
        if (-not $root) {
            Write-Host "stale-scan: $TaskDir is not inside a git repository, so there is no history to ask."
            exit 1
        }
        $wantSeat = if ($Seat) { $Seat } else { Get-ThisSeat }
        $todos = @(Get-AllTasks | Where-Object {
                $_.Status -match '^todo' -and (Test-SeatMatch $_.Seat $wantSeat)
            })
        if ($todos.Count -eq 0) { Write-Host "stale-scan: no open todos for seat=$wantSeat."; exit 0 }

        # Every task's filed date in ONE pass. Per-task `git log` was the
        # obvious shape and made the scan unusable: 400 process spawns took
        # longer than reading the tasks by hand, which is the thing this
        # command exists to replace.
        $marker = '::C::'
        $taskRel = 'docs/design/windows-parity-tasks'
        $filedByFile = @{}
        $addLog = @(& git -C $root log --diff-filter=A '--name-only' ("--format=$marker%aI") '--' $taskRel 2>$null)
        $when = $null
        foreach ($line in $addLog) {
            if ($null -eq $line) { continue }
            if ($line.StartsWith($marker)) {
                $when = try { [datetime]::Parse($line.Substring($marker.Length)) } catch { $null }
                continue
            }
            $f = $line.Trim()
            if (-not $f -or -not $when) { continue }
            # Newest first, so the LAST write for a path is the commit that
            # first added it - the same rule Get-TaskFiledDate applies.
            $filedByFile[[System.IO.Path]::GetFileName($f)] = $when
        }

        $rows = @()
        $earliest = $null
        foreach ($t in $todos) {
            $filed = $filedByFile[[System.IO.Path]::GetFileName($t.Path)]
            if (-not $filed) { $filed = (Get-Item $t.Path).LastWriteTime }
            $paths = Get-TaskCodePaths -Path $t.Path -Root $root
            if ($filed -and (-not $earliest -or $filed -lt $earliest)) { $earliest = $filed }
            $exact = @{}
            foreach ($p in $paths) { $exact[$p] = $true }
            $rows += [pscustomobject]@{
                Task = $t; Filed = $filed; Paths = $paths; Exact = $exact
                Hits = @(); Mentions = @(); Cites = @()
            }
        }
        if (-not $earliest) { $earliest = (Get-Date).AddYears(-5) }

        # Inverted index: changed-file -> the rows that named it. The obvious
        # loop (every changed file against every row) is ~20k lines x 400 rows
        # and takes minutes in PS 5.1; this is one hash lookup per line.
        $byPath = @{}
        foreach ($r in $rows) {
            foreach ($p in $r.Exact.Keys) {
                if (-not $byPath.ContainsKey($p)) { $byPath[$p] = New-Object System.Collections.ArrayList }
                [void]$byPath[$p].Add($r)
            }
        }

        $log = @(& git -C $root log ('--since=' + $earliest.ToString('yyyy-MM-ddTHH:mm:ss')) `
                '--no-merges' '--name-only' ("--format=$marker%h %aI %as %s") 2>$null)
        $curSha = $null; $curWhen = $null; $curLine = $null
        foreach ($line in $log) {
            if ($null -eq $line) { continue }
            if ($line.StartsWith($marker)) {
                $rest = $line.Substring($marker.Length)
                $bits = $rest.Split(' ', 4)
                $curSha = $bits[0]
                $curWhen = try { [datetime]::Parse($bits[1]) } catch { $null }
                $curLine = "{0} {1} {2}" -f $bits[0], $bits[2], $bits[3]
                continue
            }
            if (-not $line.Trim()) { continue }
            if (-not $curWhen) { continue }
            $f = $line.Trim() -replace '\\', '/'
            if (-not $byPath.ContainsKey($f)) { continue }
            foreach ($r in $byPath[$f]) {
                if (-not $r.Filed -or $curWhen -le $r.Filed) { continue }
                if ($r.Hits -notcontains $curLine) { $r.Hits += $curLine }
            }
        }

        # The HIGH-PRECISION signal, and the reason the report is worth reading
        # at all (T404). A commit that NAMES an open task's id, made after that
        # task was filed, is somebody having already dealt with it - a
        # follow-up that fixed it in passing, a split that absorbed it, a
        # revert. `touched=` alone cannot carry the report: ranked by it, the
        # top of the list is whichever hub file the repo is busiest in
        # (seventeen guard-due tasks, because everyone edits guard-due.ps1),
        # which says nothing about any one task.
        #
        # A second pass rather than a wider format on the first: --name-only
        # and %b both emit bare lines after the header, and there is no way to
        # tell a body line from a path once they are mixed.
        #
        # Not every mention is somebody dealing with the task (T1308). Most
        # are a commit CITING it - "drag-perf is red (known T1854)", "filed
        # T2191", "triage reasons for T1680" - and counting those made the
        # signal noise: on 2026-10-24 T1854 led the report at named=123,
        # every one a guard-excuse line, and 45 of the 47 single-mention rows
        # were filings and triage. So a mention is NAMED (ranked) only when
        # the subject carries the id as its task tag - "... (T123)", the
        # house style for the task a commit did - or a close verb attaches to
        # the id itself: "card T6 was already fixed", "closes T6". Proximity, not
        # the line: a body paragraph is one line, and "already tracked as
        # T2060" or "a duplicate of T1412" (the survivor) sits beside a
        # "closed" that is about some other card. Everything else is
        # `cited=`: shown, not ranked.
        $survivor = '(?<!\b(duplicate|duplicates|copy|superseded by|replaced by)( of)?\s+)'
        $closeAfter = '\b[^.;:,()]{0,30}?\b(closed|fixed|done|superseded|absorbed|resolved|obsolete|skipped)\b'
        $closeBefore = '(?i)\b(closes|closed|closing|fixes|fixed|fixing|supersedes|absorbs|resolves|resolved)\s+(the\s+)?'
        $rowById = @{}
        foreach ($r in $rows) { $rowById[$r.Task.Id] = $r }
        $msgLog = @(& git -C $root log ('--since=' + $earliest.ToString('yyyy-MM-ddTHH:mm:ss')) `
                '--no-merges' ("--format=$marker%h %aI %as %s%n%b") 2>$null)
        $curWhen = $null; $curLine = $null; $curIds = $null; $inSubject = $false
        $flush = {
            if ($curLine -and $curIds) {
                foreach ($id in $curIds.Keys) {
                    $r = $rowById[$id]
                    if (-not $r -or -not $r.Filed -or $curWhen -le $r.Filed) { continue }
                    if ($curIds[$id]) {
                        if ($r.Mentions -notcontains $curLine) { $r.Mentions += $curLine }
                    } elseif ($r.Cites -notcontains $curLine) { $r.Cites += $curLine }
                }
            }
        }
        foreach ($line in $msgLog) {
            if ($null -eq $line) { continue }
            if ($line.StartsWith($marker)) {
                & $flush
                $rest = $line.Substring($marker.Length)
                $bits = $rest.Split(' ', 4)
                $curWhen = try { [datetime]::Parse($bits[1]) } catch { $null }
                $curLine = "{0} {1} {2}" -f $bits[0], $bits[2], $bits[3]
                $curIds = @{}
                $line = if ($bits.Count -ge 4) { $bits[3] } else { '' }
                $inSubject = $true
            }
            if (-not $curIds) { continue }
            foreach ($m in [regex]::Matches($line, '\bT\d+\b')) {
                $id = $m.Value
                $strong = ($line -match ('(?i)' + $survivor + '\b' + $id + $closeAfter)) -or
                    ($line -match ($closeBefore + $id + '\b')) -or
                    ($inSubject -and $line -match ('\([^()]*\b' + $id + '\b[^()]*\)\s*$'))
                $curIds[$id] = [bool]$curIds[$id] -or $strong
            }
            $inSubject = $false
        }
        & $flush

        $now = Get-Date
        # Mentions first, then oldest first. Age is the tiebreaker rather than
        # the hit count on purpose: among tasks nobody has named, the one whose
        # claim about the code is oldest is the one most likely to have gone
        # false, and hit count only measures how busy its files are.
        $ranked = @($rows | Where-Object { $_.Hits.Count -gt 0 -or $_.Mentions.Count -gt 0 -or $_.Cites.Count -gt 0 } | Sort-Object `
            @{ Expression = { $_.Mentions.Count }; Descending = $true }, `
            @{ Expression = { $_.Filed } })
        $named = @($ranked | Where-Object { $_.Mentions.Count -gt 0 }).Count
        $cited = @($ranked | Where-Object { $_.Mentions.Count -eq 0 -and $_.Cites.Count -gt 0 }).Count
        Write-Host ("stale-scan: {0} open todo(s) for seat={1}. {2} were NAMED by a later commit (its task tag, or a close verb on the id); {3} more only cited; {4} listed in all." -f `
                $todos.Count, $wantSeat, $named, $cited, $ranked.Count)
        Write-Host "Each line is a PROMPT TO VERIFY, not a verdict - the defect may still be entirely open."
        Write-Host ""

        # The one signal here that IS a verdict (T1560): a card whose own
        # `verify:` check now exits 0 is satisfied, whoever fixed it. Named-by
        # and touched-by cannot see a sibling task that fixed the same defect
        # without citing it - T719 sat 34 days that way - so these run first
        # and the passes lead the report.
        $withVerify = @($todos | Where-Object { $_.Verify })
        if ($withVerify.Count -gt 0) {
            if ($NoVerify) {
                Write-Host ("VERIFY: {0} open todo(s) carry their own check; not run (-NoVerify)." -f $withVerify.Count)
            } else {
                $vRows = @()
                foreach ($t in $withVerify) {
                    $vRows += [pscustomobject]@{ Task = $t; Result = (Invoke-TaskVerify -Command $t.Verify -Root $root -TimeoutSeconds $VerifyTimeout) }
                }
                $vPass = @($vRows | Where-Object { $_.Result.Outcome -eq 'pass' })
                Write-Host ("VERIFY: {0} open todo(s) carry their own check; {1} already pass." -f $vRows.Count, $vPass.Count)
                foreach ($v in @($vPass) + @($vRows | Where-Object { $_.Result.Outcome -ne 'pass' })) {
                    $tag = if ($v.Result.Outcome -eq 'pass') { 'ALREADY SATISFIED:' } else { 'open:' }
                    Write-Host ("{0,-7} {1,-18} {2}" -f $v.Task.Id, $tag, $v.Task.Title)
                    Write-Host ("     {0} - {1}" -f (Format-TaskVerify -Result $v.Result -TimeoutSeconds $VerifyTimeout), $v.Task.Verify)
                }
                if ($vPass.Count -gt 0) {
                    Write-Host "Close each ALREADY SATISFIED card as already fixed, with the commit that actually fixed it."
                }
            }
            Write-Host ""
        }

        foreach ($r in ($ranked | Select-Object -First $Top)) {
            $age = if ($r.Filed) { [int][math]::Floor(($now - $r.Filed).TotalDays) } else { 0 }
            $pri = if ($r.Task.Priority) { $r.Task.Priority } else { '--' }
            Write-Host ("{0,-7} {1}  age={2,4}d  named={3,2}  cited={4,3}  touched={5,3}  {6}" -f `
                    $r.Task.Id, $pri, $age, $r.Mentions.Count, $r.Cites.Count, $r.Hits.Count, $r.Task.Title)
            foreach ($h in ($r.Mentions | Select-Object -First 3)) { Write-Host ("     named by {0}" -f $h) }
        }
        if ($ranked.Count -gt $Top) {
            Write-Host ""
            Write-Host ("... {0} more; -Top {1} to see them all." -f ($ranked.Count - $Top), $ranked.Count)
        }
    }

    'validate' {
        $tasks = Get-AllTasks
        $byId = @{}
        $problems = 0
        $criteriaBacklogCount = 0

        foreach ($f in Get-ChildItem -Path $TaskDir -Filter 'T*.md') {
            # T1053: an empty file is not a malformed task, it is a `new` whose
            # write failed - name the cause so the remedy is obvious.
            if ($f.Length -eq 0 -or ($f.Length -lt 64 -and [string]::IsNullOrWhiteSpace([System.IO.File]::ReadAllText($f.FullName)))) {
                Write-Host ("EMPTY TASK FILE: {0} is empty - a failed 'new' left it behind; delete it or write the task into it" -f $f.Name); $problems++; continue
            }
            $t = ConvertFrom-Frontmatter -Path $f.FullName
            if ($null -eq $t) {
                Write-Host ("BAD FRONTMATTER: {0}" -f $f.Name); $problems++; continue
            }
            $expected = [System.IO.Path]::GetFileNameWithoutExtension($f.Name)
            if ($t.Id -ne $expected) {
                Write-Host ("ID MISMATCH: {0} declares id={1}" -f $f.Name, $t.Id); $problems++
            }
            if (-not $t.Title) { Write-Host ("NO TITLE: {0}" -f $f.Name); $problems++ }
            if (-not $t.Status) { Write-Host ("NO STATUS: {0}" -f $f.Name); $problems++ }
            $byId[$t.Id] = $t
        }

        # T2720: the task folder holds task files and nothing else. On
        # 2026-11-04 a killed writer's `T2691.md.44368.tmp` was carried into a
        # pathspec commit of this folder and sat committed for a day, because
        # every check here globbed `T*.md` and so could not see it. A stray
        # younger than two minutes may be another process's write in flight
        # (Write-TaskFileText, `new`), so it is named and not failed.
        # Files only: no writer leaves a directory behind.
        foreach ($f in Get-ChildItem -LiteralPath $TaskDir -Force -File) {
            if (Test-TaskFolderName $f.Name) { continue }
            $age = ((Get-Date) - $f.LastWriteTime).TotalSeconds
            if ($age -lt 120) {
                Write-Host ("STRAY TASK-FOLDER FILE (in flight): {0} is {1:N0}s old - a task write in progress; not failed" -f $f.Name, $age)
                continue
            }
            Write-Host ("STRAY TASK-FOLDER FILE: {0} is not a task file - a killed writer's leftover temp, or a misplaced file; delete it (git rm it if it was committed)" -f $f.Name); $problems++
        }

        foreach ($t in $tasks) {
            foreach ($d in $t.Deps) {
                if (-not $byId.ContainsKey($d)) {
                    Write-Host ("DANGLING DEP: {0} -> {1}" -f $t.Id, $d); $problems++
                }
                elseif ($t.Status -match '^(todo|in-progress)') {
                    # A dep satisfied only on paper - a skipped(split) parent
                    # whose children are still open - is the misroute T382
                    # exists to end, and a skipped(duplicate/obsolete -> X)
                    # parent whose X is still open is the same misroute by
                    # another name (T518). Named apart so the line says which
                    # mechanism is holding the dependent. Said out loud, but
                    # informational both ways: waiting on a split or on a
                    # redirect target is a legitimate queue state, not a broken
                    # file, so it must not fail the tracker.
                    if ((Test-Done $byId[$d].Status)) {
                        $open = @(Get-OpenDeps -DepId $d -ById $byId -Visited @{})
                        if ($open.Count -gt 0) {
                            if (@(Get-SplitChildren $byId[$d].Status).Count -gt 0) {
                                Write-Host ("SPLIT DEP: {0} -> {1} resolves through a split with open children: {2} (next will not offer {0} until they are done)" -f $t.Id, $d, ($open -join ', '))
                            }
                            else {
                                Write-Host ("REDIRECT DEP: {0} -> {1} resolves through a duplicate/obsolete redirect that is still open: {2} (next will not offer {0} until it is done)" -f $t.Id, $d, ($open -join ', '))
                            }
                        }
                    }
                }
            }
            # T1353: a redirect target with no task file. Get-OpenDeps ignores
            # an unknown id, so `skipped(duplicate of T9999)` - a typo, a
            # dropped digit - resolves to nothing and releases every dependent:
            # the misroute T518 closed, re-opened by a slip of the keyboard.
            # Only the target (the first id) is in scope; the prose after it
            # names other tasks freely and is nobody's business here.
            foreach ($rt in @(Get-RedirectTarget $t.Status)) {
                if (-not $byId.ContainsKey($rt)) {
                    Write-Host ("DANGLING REDIRECT: {0} is skipped as a redirect to {1}, which has no task file (its dependents would be released on a typo)" -f $t.Id, $rt); $problems++
                }
            }
            if ($t.Status -notmatch '^(todo|in-progress|done|blocked|skipped)') {
                Write-Host ("ODD STATUS: {0} = '{1}'" -f $t.Id, $t.Status); $problems++
            }
            # No parking on the user (2026-11-29): the set-status gate covers
            # the CLI; this covers a hand edit and the dashboard.
            if ($t.Status -match '^blocked') {
                $userPark = Get-UserParkReason -Status $t.Status -RawText ([System.IO.File]::ReadAllText($t.Path))
                if ($userPark) {
                    Write-Host ("USER PARK: {0} is blocked on the user ('{1}') - close it done or skipped(needs-user, not run: ...); the user does not resolve parks" -f $t.Id, $userPark); $problems++
                }
            }
            # A typo'd seat would hide the task from every seat's `next`, which
            # is exactly the silent stall this field exists to end.
            if ($ValidSeats -notcontains $t.Seat) {
                Write-Host ("ODD SEAT: {0} = '{1}' (want one of: {2})" -f $t.Id, $t.Seat, ($ValidSeats -join ', ')); $problems++
            }
            # T1560: a `verify:` line with no command is a card that LOOKS
            # self-checking and is never checked. Validate does not RUN it -
            # that is next's and stale-scan's job, and a pre-commit gate must
            # not depend on the state of whatever the check reads.
            if ($t.HasVerify -and [string]::IsNullOrWhiteSpace($t.Verify)) {
                Write-Host ("BAD VERIFY: {0} has a verify: line with no command (want a quoted one-line PowerShell command whose exit 0 means the card is satisfied)" -f $t.Id); $problems++
            }
            # T3073: a malformed re-queue trigger would park its task forever
            # without a word, and an id that does not exist can never close.
            if ($t.RequeueAfterRaw) {
                $ra = Read-RequeueAfter $t.RequeueAfterRaw
                if ($ra.Error) { Write-Host ("BAD REQUEUE-AFTER: {0} = {1}" -f $t.Id, $ra.Error); $problems++ }
            }
            if ($t.RequeueClosedRaw) {
                $rc = Read-RequeueClosed $t.RequeueClosedRaw
                if ($rc.Error) { Write-Host ("BAD REQUEUE-WHEN-CLOSED: {0} - {1}" -f $t.Id, $rc.Error); $problems++ }
                else {
                    $missing = @($rc.Ids | Where-Object { -not $byId.ContainsKey($_) })
                    if ($missing.Count -gt 0) {
                        Write-Host ("BAD REQUEUE-WHEN-CLOSED: {0} names task(s) with no file: {1} (they can never close)" -f $t.Id, ($missing -join ', ')); $problems++
                    }
                }
            }
            # Same silent stall for a lane: no worktree is lane 'lane-a'.
            if ($t.Lane -and $t.Lane -notmatch '^[a-z]$') {
                Write-Host ("ODD LANE: {0} = '{1}' (want a single lane letter, e.g. a)" -f $t.Id, $t.Lane); $problems++
            }
            # Priority is optional (untriaged is a real state), but a value
            # outside the set is not: it reads as untriaged, so a deliberate
            # ranking silently becomes "nobody looked at this" and the task
            # sorts behind every band. Two files carried `P3` for weeks that
            # way before T345 went looking (T499, T551).
            if ($t.PriorityRaw -and $ValidPriorities -notcontains $t.PriorityRaw) {
                Write-Host ("ODD PRIORITY: {0} = '{1}' (want one of: {2}) - it is being read as untriaged" -f $t.Id, $t.PriorityRaw, ($ValidPriorities -join ', ')); $problems++
            }
            # Tags are optional (the pre-tag tracker has none), but a tag
            # outside the vocabulary is a typo that no filter will ever match.
            foreach ($tag in $t.Tags) {
                if ($ValidTags -notcontains $tag) {
                    Write-Host ("ODD TAG: {0} = '{1}' (want one of: {2})" -f $t.Id, $tag, ($ValidTags -join ', ')); $problems++
                }
            }
            # An in-progress task with no progress log is unresumable if its
            # turn dies - which is the whole reason the log exists.
            if ($t.Status -match '^in-progress') {
                $bodyText = [System.IO.File]::ReadAllText($t.Path, [System.Text.Encoding]::UTF8)
                if ($bodyText -notmatch '(?m)^## Progress log\s*$') {
                    Write-Host ("NO PROGRESS LOG: {0} is in-progress with no '## Progress log' section (add one: parity-tasks.ps1 note {0} -Text ...)" -f $t.Id); $problems++
                }
            }
            # T1315: a closed USER REPORT that never asked for a release. The
            # receipt is written by `set-status done` itself, so in ordinary
            # operation this never fires; what it catches is the three ways the
            # asking can go missing - a status hand-edited in the file, a
            # request write that failed, and a task retro-flagged with
            # `set-priority -UserReport` after it was already closed. All three
            # end the same way from where the user sits: they reported a bug,
            # we fixed it, and no build they can install carries the fix.
            if ($t.UserReport -and $t.Status -eq 'done') {
                $bodyText = [System.IO.File]::ReadAllText($t.Path, [System.Text.Encoding]::UTF8)
                if ($bodyText -notmatch '(?mi)^-.*publish request') {
                    Write-Host ("UNSHIPPED USER REPORT: {0} is a closed user report with no publish request in its progress log - the reporter has no build carrying this fix" -f $t.Id)
                    Write-Host ("  (ask for it: scripts\daily-publish.ps1 -Request -Reason `"{0}: <what was fixed>`", then: parity-tasks.ps1 note {0} -Text `"publish request filed: ...`")" -f $t.Id)
                    $problems++
                }
            }
            # T1758: an open card whose body is still the `new` placeholder is
            # a title and nothing else, and the turn that claims it has to
            # rediscover what it is about. Every open card, whatever its id,
            # since T3363 cleared the pre-gate backlog.
            if (-not (Test-Done $t.Status)) {
                $bodyText = [System.IO.File]::ReadAllText($t.Path, [System.Text.Encoding]::UTF8)
                $sc = Get-ScaffoldState -Text $bodyText
                if ($sc.Summary) {
                    Write-Host ("SCAFFOLD SUMMARY: {0} is {1} and its Summary is still the TODO placeholder - write what the defect is, the evidence, the fix and how it will be validated" -f $t.Id, ($t.Status -replace '\(.*$', ''))
                    $problems++
                }
                if ($sc.Criteria) { $criteriaBacklogCount++ }
            }
        }

        # T1758/T3363: placeholder validation criteria, said out loud so the
        # triage can see the number move. Informational: step 1 writes them
        # for the card it claims.
        if ($criteriaBacklogCount -gt 0) {
            Write-Host ("SCAFFOLD CRITERIA BACKLOG: {0} open card(s) still have placeholder validation criteria (write them when you claim one)" -f $criteriaBacklogCount)
        }

        # T3721: the turn is about to end with the WSL VM it kept up still
        # held. Informational (the turn may have more Linux steps queued), and
        # the same line step 0's claim prints, so the next turn hears it too.
        try {
            . (Join-Path $RepoRoot 'scripts\lib\WslLease.ps1')
            $wslLease = Get-WslLeaseReport $RepoRoot
            if ($wslLease) { Write-Host $wslLease }
        } catch { }

        # A ring of tasks that wait on each other (T1133). Checked over the
        # whole graph rather than per task, because a cycle is a property of
        # the graph and no single file in it looks wrong.
        foreach ($ring in @(Get-DepCycles -ById $byId)) {
            $shown = @($ring) + @($ring)[0]
            Write-Host ("DEP CYCLE: {0} - nothing in this ring can ever be offered by next" -f ($shown -join ' -> ')); $problems++
            # T2689: name the closed link, since a skipped member's edge is not
            # in its deps: list and the ring otherwise reads as impossible.
            foreach ($m in @($ring)) {
                if (Test-Done $byId[$m].Status) {
                    Write-Host ("  {0} is {1}: a dep on it resolves to {2}, so the dependent waits on itself - drop that dep (or point it at what the split/redirect really waits on)" -f $m, $byId[$m].Status, ((@(Get-ResolvedEdges -Id $m -ById $byId)) -join ', '))
                }
            }
        }

        # An acceptance harness that has gone unrun since the code it covers
        # changed (T783). Reported apart from the task-file problems above
        # because it is a different kind of news - the tracker is fine, the
        # HARNESS is unmeasured - but it counts the same, because this is the
        # gate go.md runs before every commit and a warning nobody must act on
        # is what let the go-loop guard sit 26-red for a day.
        $dueScript = Join-Path $PSScriptRoot 'guard-due.ps1'
        if ($TaskDirGiven) {
            # A fixture run is somebody testing the tracker, not the loop's
            # pre-commit gate; it has no business failing over the repo's
            # harness stamps.
        }
        elseif ($NoGuardDue) {
            # T1189: name what is being excused. "SKIPPED" alone made the hatch
            # unreadable after the fact - a turn excusing a harness that cannot
            # run on this box at all and a turn excusing a harness that is RED
            # produced the identical line, which is how a routine override stops
            # carrying information. The check itself is local hashing, so asking
            # anyway costs nothing but the answer.
            Write-Host "GUARD DUE CHECK SKIPPED (-NoGuardDue): harness staleness was not enforced for this commit"
            if (Test-Path -LiteralPath $dueScript) {
                $guardRepo = $RepoRoot
                if ($env:GHOZTTY_GUARD_DUE_REPO) { $guardRepo = $env:GHOZTTY_GUARD_DUE_REPO }
                $skipOut = & powershell -NoProfile -ExecutionPolicy Bypass -File $dueScript check -Repo $guardRepo 2>&1 | Out-String
                $excused = @($skipOut -split "`r?`n" | Where-Object { $_ -match '^GUARD DUE' })
                if ($excused.Count -gt 0) {
                    foreach ($line in $excused) { Write-Host ("  excused: {0}" -f $line.Trim()) }
                    Write-Host "  (say which of these cannot run here, and why, in the commit body)"
                    # T1165: the hatch switches off EVERY row to excuse these.
                    Write-Host "  (a harness that runs and is red for a FILED defect wants the narrower tool, which leaves every other guard armed: parity-tasks.ps1 guard-ack <Tid> -Guard <name>)"
                } else {
                    Write-Host "  nothing was actually due - the hatch was not needed"
                }
            }
        }
        elseif (Test-Path -LiteralPath $dueScript) {
            # GHOZTTY_GUARD_DUE_REPO points the staleness question at a fixture
            # tree, so test\win32\guard-due.ps1 can measure that this gate has
            # teeth without renaming files in the real repo to make it fire.
            # Unset in every real run.
            $guardRepo = $RepoRoot
            if ($env:GHOZTTY_GUARD_DUE_REPO) { $guardRepo = $env:GHOZTTY_GUARD_DUE_REPO }
            $dueOut = & powershell -NoProfile -ExecutionPolicy Bypass -File $dueScript check -Repo $guardRepo 2>&1 | Out-String
            if ($LASTEXITCODE -ne 0) {
                foreach ($line in ($dueOut -split "`r?`n")) { if ($line.Trim()) { Write-Host $line } }
                Write-Host "  (an unrun harness is a problem here: run it, or fix what it catches, before committing)"
                Write-Host "  (red for a defect already filed? hand that one guard to its task: parity-tasks.ps1 guard-ack <Tid> -Guard <name>)"
                $problems++
            } else {
                # T1165: a pass that rests on an ack says so, so the commit it
                # gates can be read back as "red and owned", not "all green".
                foreach ($line in ($dueOut -split "`r?`n")) {
                    if ($line -match '^GUARD ACKED|^  owned by ') { Write-Host $line }
                }
            }
        }

        # T1231: a control character inside a repository text file. It is here
        # rather than in a lint nobody runs because the damage is INVISIBLE:
        # `zig-out\bin` written as `zig-out<0x08>in` reads as a typo to a human
        # and is a path that cannot exist to a script, and fifteen files sat in
        # that state - one of them scripts\guard-due.ps1's own coverage table,
        # where the broken path silently disabled a guard row. Skipped for
        # -TaskDir fixture runs for the same reason the guard-due check is -
        # unless GHOZTTY_CONTROL_CHAR_REPO is set, which is the harness pointing
        # this gate at a fixture tree so it can be driven RED without planting
        # damage in the real repo. Unset in every real run.
        if (-not $TaskDirGiven -or $env:GHOZTTY_CONTROL_CHAR_REPO) {
            $ccScript = Join-Path $PSScriptRoot 'control-char-scan.ps1'
            $ccRepo = $RepoRoot
            if ($env:GHOZTTY_CONTROL_CHAR_REPO) { $ccRepo = $env:GHOZTTY_CONTROL_CHAR_REPO }
            if (Test-Path -LiteralPath $ccScript) {
                $ccOut = & powershell -NoProfile -ExecutionPolicy Bypass -File $ccScript -Repo $ccRepo -Quiet 2>&1 | Out-String
                if ($LASTEXITCODE -eq 1) {
                    Write-Host "CONTROL CHARACTERS: a tracked text file holds a byte no text file should (T1231)"
                    foreach ($line in ($ccOut -split "`r?`n")) { if ($line.Trim()) { Write-Host ("  " + $line.TrimEnd()) } }
                    $problems++
                }
            }
        }

        # T1025: a doubled entry in a union-merged ledger. T957 put the log and
        # the feature-ideas ledger under git's union driver, which never
        # conflicts - so a rebase that replays an entry already in the file, or
        # one entry edited on both seats, comes out twice and nothing stops. This
        # is the "somebody looks at it" half the conflict used to provide. Same
        # fixture arrangement as the control-character check above:
        # GHOZTTY_LEDGER_DUPES_REPO points it at a fixture tree; unset in every
        # real run.
        if (-not $TaskDirGiven -or $env:GHOZTTY_LEDGER_DUPES_REPO) {
            $ldScript = Join-Path $PSScriptRoot 'ledger-dupes.ps1'
            $ldRepo = $RepoRoot
            if ($env:GHOZTTY_LEDGER_DUPES_REPO) { $ldRepo = $env:GHOZTTY_LEDGER_DUPES_REPO }
            if (Test-Path -LiteralPath $ldScript) {
                $ldOut = & powershell -NoProfile -ExecutionPolicy Bypass -File $ldScript -Repo $ldRepo -Quiet 2>&1 | Out-String
                if ($LASTEXITCODE -ne 0) {
                    Write-Host "DUPLICATED LEDGER ENTRY: a union-merged ledger holds the same entry twice (T1025)"
                    foreach ($line in ($ldOut -split "`r?`n")) { if ($line.Trim()) { Write-Host ("  " + $line.TrimEnd()) } }
                    Write-Host "  (ask it directly: scripts\ledger-dupes.ps1)"
                    $problems++
                }
            }
        }

        # T4393: a source file past its line ceiling. The pre-commit hook asks
        # this about staged files; this is the whole-tree answer, and the only
        # one that sees growth a merge from main or an upstream pull brought in
        # (a merge commit is exempt from the hook - it cannot be re-cut). Only
        # exit 1 is a finding: 2 means the check could not run, and a check that
        # cannot answer must not be what stops a turn. Same fixture arrangement
        # as the two checks above: GHOZTTY_FILE_SIZE_REPO points it at a fixture
        # tree; unset in every real run.
        if (-not $TaskDirGiven -or $env:GHOZTTY_FILE_SIZE_REPO) {
            $fsScript = Join-Path $PSScriptRoot 'file-size-ratchet.ps1'
            $fsRepo = $RepoRoot
            if ($env:GHOZTTY_FILE_SIZE_REPO) { $fsRepo = $env:GHOZTTY_FILE_SIZE_REPO }
            if (Test-Path -LiteralPath $fsScript) {
                $fsOut = & powershell -NoProfile -ExecutionPolicy Bypass -File $fsScript check -Repo $fsRepo -Quiet 2>&1 | Out-String
                if ($LASTEXITCODE -eq 1) {
                    Write-Host "OVERSIZED SOURCE FILE: a source file grew past its line ceiling (T4393)"
                    foreach ($line in ($fsOut -split "`r?`n")) { if ($line.Trim()) { Write-Host ("  " + $line.TrimEnd()) } }
                    $problems++
                }
            }
        }

        # T4552: a chrome button painting its own fill/hover instead of the
        # shared component, or the offender baseline moving the wrong way.
        # Same arrangement as the ratchet above: only exit 1 is a finding, and
        # GHOZTTY_BUTTON_PAINT_REPO points it at a fixture tree.
        if (-not $TaskDirGiven -or $env:GHOZTTY_BUTTON_PAINT_REPO) {
            $bpScript = Join-Path $PSScriptRoot 'button-paint-check.ps1'
            $bpRepo = $RepoRoot
            if ($env:GHOZTTY_BUTTON_PAINT_REPO) { $bpRepo = $env:GHOZTTY_BUTTON_PAINT_REPO }
            if (Test-Path -LiteralPath $bpScript) {
                $bpOut = & powershell -NoProfile -ExecutionPolicy Bypass -File $bpScript check -Repo $bpRepo -Quiet 2>&1 | Out-String
                if ($LASTEXITCODE -eq 1) {
                    Write-Host "HAND-PAINTED BUTTON: a button is painted outside the shared component, or its offender baseline moved the wrong way (T4552)"
                    foreach ($line in ($bpOut -split "`r?`n")) { if ($line.Trim()) { Write-Host ("  " + $line.TrimEnd()) } }
                    $problems++
                }
            }
        }

        # T566: the decisions filed beside these tasks. They had no gate of
        # their own, so a decision with no task link, a status outside
        # open/resolved, or an option list with no Pros/Cons was found only when
        # a human noticed the Activity feed rendering it wrong - and the reader
        # of that feed is the user we are asking to make the call. Relayed here
        # rather than left as a hand-run verb because this is the check every
        # tracker commit already passes through, and a decision is filed in the
        # same turn as the task it hangs off. Same fixture arrangement as the
        # two checks above: skipped for -TaskDir runs unless
        # GHOZTTY_DECISION_DIR points it at a fixture directory.
        if (-not $TaskDirGiven -or $env:GHOZTTY_DECISION_DIR) {
            $decScript = Join-Path $PSScriptRoot 'parity-decisions.ps1'
            if (Test-Path -LiteralPath $decScript) {
                $decArgs = @('validate', '-Quiet', '-TaskDir', $TaskDir)
                if ($env:GHOZTTY_DECISION_DIR) { $decArgs += @('-DecisionDir', $env:GHOZTTY_DECISION_DIR) }
                $decOut = & powershell -NoProfile -ExecutionPolicy Bypass -File $decScript @decArgs 2>&1 | Out-String
                if ($LASTEXITCODE -ne 0) {
                    Write-Host "DECISION PROBLEMS: a decision file is malformed and will render wrong in the Activity feed (T566)"
                    foreach ($line in ($decOut -split "`r?`n")) { if ($line.Trim()) { Write-Host ("  " + $line.TrimEnd()) } }
                    Write-Host "  (ask it directly: scripts\parity-decisions.ps1 validate)"
                    $problems++
                }
            }
        }

        # T847: stranded work - paths that were already dirty when this turn
        # claimed the loop (snapshotted by go-loop-exec.ps1 claim, which owns
        # the rationale). Failing here is what makes the claim-time report a
        # gate rather than a line nobody must act on: 2,600 lines of a dead
        # turn's work sat uncommitted for two days while validate passed every
        # commit that landed around it. Resolution is any of: commit the
        # stranded paths (their own commit), revert them, or hand them to a
        # filed task with `ack-stranded <Tid>` - the ack holds while that task
        # is open, so the loop keeps moving without the gate going quiet.
        # GHOZTTY_STRANDED_REPO points the check at a fixture tree for the
        # acceptance harness; unset in every real run. Skipped for -TaskDir
        # fixture runs for the same reason the guard-due check is - unless the
        # env override is set, which is the harness explicitly testing THIS
        # gate (a fixture task dir plus a fixture repo is the only way to
        # exercise the ack path without leaning on the real tracker's state).
        if (-not $TaskDirGiven -or $env:GHOZTTY_STRANDED_REPO) {
            $strandedRepo = $RepoRoot
            if ($env:GHOZTTY_STRANDED_REPO) { $strandedRepo = $env:GHOZTTY_STRANDED_REPO }
            $strandedPath = Join-Path (Join-Path $strandedRepo 'temp') 'go-loop.stranded.json'
            if (Test-Path -LiteralPath $strandedPath) {
                $snap = $null
                try { $snap = Get-Content -LiteralPath $strandedPath -Raw | ConvertFrom-Json } catch { }
                if ($snap -and $snap.paths) {
                    $nowDirty = @(& git -C $strandedRepo status --porcelain 2>$null |
                        Where-Object { $_ } | ForEach-Object { $_.Substring(3) })
                    $still = @($snap.paths | Where-Object { $nowDirty -contains $_ })
                    $ackPaths = @()
                    $ackId = [string]$snap.ackTask
                    if ($ackId -and $byId.ContainsKey($ackId) -and -not (Test-Done $byId[$ackId].Status)) {
                        $ackPaths = @($snap.ackPaths)
                    }
                    $unacked = @($still | Where-Object { $ackPaths -notcontains $_ })
                    if ($still.Count -eq 0) {
                        # All resolved; the snapshot has served its purpose.
                        Remove-Item -LiteralPath $strandedPath -Force -ErrorAction SilentlyContinue
                    } elseif ($unacked.Count -gt 0) {
                        Write-Host ("STRANDED WORK: {0} path(s) were already dirty when this turn claimed the loop and still are:" -f $unacked.Count)
                        foreach ($p in @($unacked | Select-Object -First 8)) { Write-Host ("  {0}" -f $p) }
                        if ($unacked.Count -gt 8) { Write-Host ("  ... and {0} more" -f ($unacked.Count - 8)) }
                        Write-Host "  (a dead turn's work must not strand again: commit it as its own change, revert it, or file a task for it and run: parity-tasks.ps1 ack-stranded <Tid>)"
                        $problems++
                    } else {
                        Write-Host ("STRANDED WORK ACKNOWLEDGED: {0} path(s) are {1}'s to resolve (not blocking while it is open)" -f $still.Count, $ackId)
                    }
                }
            }
        }

        # T1057: unpushed work. The rule ("push immediately after EVERY commit",
        # go.md step 4) predates this gate by two weeks and had to be restated
        # by the user on 2026-08-21, which is the tell that an honour-system
        # rule is not a rule. This is the same division of labour as the two
        # checks above - go-loop-exec.ps1's claim REPORTS it at the top of the
        # turn, and this gate, the one every commit passes through, FAILS on it
        # - so the loop cannot narrate a finished task over a commit that only
        # exists here. GHOZTTY_UNPUSHED_REPO points the question at a fixture
        # tree for the acceptance harness; unset in every real run.
        $pushScript = Join-Path $PSScriptRoot 'git-commit-guard.ps1'
        if ($TaskDirGiven -and -not $env:GHOZTTY_UNPUSHED_REPO) {
            # A fixture run is somebody testing the tracker, not the loop's
            # pre-commit gate (same reason as the guard-due check above).
        }
        elseif ($NoPushCheck) {
            Write-Host "PUSH CHECK SKIPPED (-NoPushCheck): nobody checked whether this branch is ahead of its upstream"
        }
        elseif (Test-Path -LiteralPath $pushScript) {
            $pushRepo = $RepoRoot
            if ($env:GHOZTTY_UNPUSHED_REPO) { $pushRepo = $env:GHOZTTY_UNPUSHED_REPO }
            $pushOut = & powershell -NoProfile -ExecutionPolicy Bypass -File $pushScript unpushed -Repo $pushRepo -Quiet 2>&1 | Out-String
            if ($LASTEXITCODE -ne 0) {
                foreach ($line in ($pushOut -split "`r?`n")) { if ($line.Trim()) { Write-Host $line } }
                $problems++
            }
        }

        # T1219: is the branch this commit is landing on actually building?
        # The loop pushes on every turn (the gate above makes sure of it) and a
        # build machine answers within minutes; nothing read that answer until
        # this line, so fork-ci sat red for ten hours on 2026-08-31 with the
        # failure that later killed a release. Reported by
        # go-loop-exec.ps1's claim at the top of the turn, FAILED ON here - the
        # same division of labour as stranded and unpushed work above. An
        # in-progress run is not a failure: every turn's own push is still
        # building at this point, and gating on it would stop the loop dead at
        # each boundary for no information. GHOZTTY_CI_RUNS_JSON /
        # GHOZTTY_CI_SHA point the question at a fixture payload for the
        # acceptance harness; unset in every real run.
        $ciScript = Join-Path $PSScriptRoot 'ci-status.ps1'
        if ($TaskDirGiven -and -not $env:GHOZTTY_CI_RUNS_JSON) {
            # A fixture run is somebody testing the tracker, not the loop's
            # pre-commit gate (same reason as the guard-due check above).
        }
        elseif ($NoCiCheck) {
            Write-Host "CI CHECK SKIPPED (-NoCiCheck): nobody checked whether the build machine is green on this branch"
        }
        elseif (Test-Path -LiteralPath $ciScript) {
            $ciOut = & powershell -NoProfile -ExecutionPolicy Bypass -File $ciScript check -Repo $RepoRoot -Quiet 2>&1 | Out-String
            if ($LASTEXITCODE -ne 0) {
                foreach ($line in ($ciOut -split "`r?`n")) { if ($line.Trim()) { Write-Host $line } }
                $problems++
            }
        }

        Write-Host ""
        if ($problems -eq 0) {
            Write-Host ("ALL PASS ({0} tasks)" -f @($tasks).Count)
            exit 0
        }
        Write-Host ("{0} PROBLEM(S) across {1} tasks" -f $problems, @($tasks).Count)
        exit 1
    }
}
