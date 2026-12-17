# parity-tasks seat acceptance (tracker T344): the loop's task selector must
# never hand this box a task only the other seat can do, and must never hide
# one silently.
#
# Sections:
#   A. Back-compat: a task file with no `seat:` field is `win`, and `next`
#      returns it. (Every pre-T344 file is in this shape.)
#   B. `next` skips a `mac` todo, returns the next eligible one, and NAMES what
#      it skipped and why.
#   C. `next -Seat mac` returns that same mac task - the other seat has a queue,
#      the task did not disappear.
#   D. `any` is returned to BOTH seats.
#   E. No ready task for this seat => exit 1, and the output still lists the
#      other seat's todos.
#   F. `list` shows every seat by default; `-Seat` filters it.
#   G. `validate` rejects a seat outside the set (a typo would hide a task from
#      every seat) and passes a good one.
#   H. `new -Seat mac` writes the field; `new` without it writes `win`.
#   I. Against the REAL tracker: `validate` ALL PASS, and `next` no longer
#      returns a Mac-seat task.
#   J. `next` orders by PRIORITY before id, and an untriaged task loses to a
#      deliberate P2. `set-priority` writes the field and the reason.
#   K. PRIORITY outranks `order:` (D55, user 2026-08-12). An unplaced P0 beats
#      every positioned lower-priority task - the 2026-08-11 incident, where
#      three hand-reported P0s carrying no `order:` ranked MaxValue and sat
#      behind ~200 positioned P2s for a day. `order:` still sequences INSIDE a
#      band: a decimal injects between two same-priority neighbours without
#      renumbering, and an unparseable order reads as absent rather than as 0.
#   K2. Triage can re-prioritise and that alone moves the queue head, with no
#      renumbering. `set-priority` journals the transition (naming the old
#      priority and the reason), writes `triage-reason:`, stays silent on a
#      no-op, and honours `-NoNote` for a bulk pass.
#   K3. The loop's own follow-ups (T345). Every turn files what it turned up, so
#      a follow-up always carries a HIGHER id than the task that produced it.
#      Inside one band the older id still goes first (equal worth is FIFO), and
#      a re-triage alone lifts a 1011-id-younger follow-up to the head with no
#      renumbering. Plus the P3 band: "reviewed and deliberately last" outranks
#      "nobody has looked yet", and a band outside the set is a validate
#      FAILURE rather than the silent blanking that hid `P3` in two real files.
#   K4. The milestone ranks inside a band (T1722). An M1 task goes ahead of an
#      older or hand-placed non-M1 task of the same priority, but never ahead
#      of a higher priority; `list` agrees with `next`, and `next` names the
#      milestone it picked on.
#   L. `next -Claim` marks the picked task in-progress in the same breath;
#      plain `next` stays a read-only question.
#   M. Stale in-progress resume (2026-08-05): one agent runs the queue, so a
#      task still in-progress when `next -Claim` runs is a stale claim and is
#      handed BACK (RESUME:) instead of new work; plain `next` only reports it
#      (IN FLIGHT:). `note` appends timestamped progress-log entries; a claim
#      seeds the log; `new -Tags` writes tags and validate rejects a bogus one;
#      an in-progress task with no progress log fails validate.
#   N. Status journaling (T564): every `set-status` appends the transition to
#      the task's own progress log, preserving the OLD status verbatim - which
#      is the only place a discarded `blocked(reason)` survives. `-SourceNote`
#      names who asked, a no-op writes nothing, and `-NoNote` is the bulk
#      escape hatch.
#   O. The same, end to end through the dashboard: a POST to `/api/status`
#      carrying the button's own label lands in the file as
#      "(by dashboard: <label>)". Runs a private node server on port 7913 with
#      GHOZTTY_TASK_DIR pointed at the fixture, so the real tracker and the
#      real dashboard on 7788 are never touched. Skipped if node is absent.
#   P. Un-blocking needs evidence (T892): moving a task OUT of `blocked(...)`
#      is refused without `-SourceNote`, restates the task's `unblock:`
#      condition both in the refusal and on the way through, and leaves the
#      file untouched when it refuses. `-NoNote` keeps the bulk pass and says
#      it took it. Every other transition - claim, close, re-park - is
#      unchanged.
#   Q. "Is this task still true?" (T404). A todo is a claim about the code made
#      on the day it was filed and nothing re-checks it, so `next` names the
#      filing date and any commits that have touched the files the task itself
#      names since, and `stale-scan` ranks the whole queue by the same
#      question - a later commit NAMING the task first, then oldest. Runs in a
#      throwaway git repo, because the signal is a question about history. A
#      task naming only a directory must not count (ranked by raw hit count the
#      first cut put every task naming `test\win32` on top), and outside a repo
#      the whole signal degrades to silence rather than guessing.
#   R. `set-tags` (T503). Tags arrived on `new` alone, so an already-filed task
#      could only be categorised by hand-editing frontmatter and the backlog
#      carried none - invisible to the dashboard's category filter. The verb
#      writes the field where `new` puts it, replaces by default so a
#      correction can remove a tag, unions under `-Add`, refuses an
#      out-of-vocabulary tag and an empty set without touching the file, and
#      the section closes by asserting the REAL tracker has no open task
#      without a category.
#   S. Duplicate detection (T651). The same defect was filed three times in two
#      days because `new` looked nothing up. Filing a near-duplicate title now
#      NAMES the existing task and files anyway (a refusal would lose work); a
#      title sharing only the backlog's common words stays silent, which is the
#      whole reason the match is idf-weighted rather than raw overlap; `similar`
#      asks the question without writing a file; and the closing check runs the
#      real 1400-title tracker.
#   T. The README field table (T1049). Every frontmatter key any real task file
#      carries must have a row in windows-parity-tasks\README.md, and no file
#      may carry a row marked Retired. A fixture with an invented field and a
#      retired one proves the check names both before it is trusted on the
#      real tracker.
#   U. A failed `new` leaves no corpse (T1053). With the write forced to fail
#      (GHOZTTY_TASKS_FAULT=write, and a directory that denies new files) no
#      T<n>.md and no temp file is left, and `new` names the id it burned;
#      `validate` calls a zero-byte task file a failed `new`; four concurrent
#      callers still get four distinct ids.
#   W. Card rot (T1474), in a throwaway repo: a quoted `file:line` whose lines
#      moved is MOVED (with where they went), one whose text is gone is
#      CHANGED, a count/uniqueness claim over a directory that changed since is
#      a CLAIM, a claim about one file or "the only thing" prose is not, and a
#      deliberately false ref is PAST END (the negative control). `next` prints
#      ROT: for the card it hands out and still hands it out; `-At` reads the
#      past. Then the real cards T676 swept, at c03cb4913^: the three rotted
#      ones found, the four accurate ones fresh.
#   X. A parked task's own re-queue trigger (T3073): a past `requeue-after`
#      date comes back as `todo` on `next -Claim` (journalled; plain `next`
#      writes nothing), a future one and the day before stay parked, the date
#      itself fires; `requeue-when-closed` fires at exactly N done and not at
#      N-1 (a skipped task does not count); `validate` names a bad date, an
#      unknown id, an unreachable count and a non-JSON value.
#   Y. A card's own `verify:` check (T1560), in a throwaway repo: `next` runs
#      the picked card's check - red while the defect stands, PASS + ALREADY
#      SATISFIED once an unrelated change removes it, the pick going on either
#      way; `stale-scan` runs every open card's (not a done one's), leads with
#      the passes, kills an overrun as TIMEOUT and reads an erroring check red;
#      `-NoVerify` runs nothing; `validate` names an empty verify line.
#
# Hermetic: sections A-H run against a fixture task dir under $env:TEMP via
# `-TaskDir`; docs\design\windows-parity-tasks\ is only ever READ (section I).
# No GUI, no foreground grab - safe on any desktop.
#
#   powershell -NoProfile -File test\win32\parity-tasks-seat.ps1
param(
    [string]$Repo = 'D:\git\ghoztty'
)

. (Join-Path $PSScriptRoot 'lib\FreePort.ps1')

$ErrorActionPreference = 'Continue'

# T1511: the shared scorer, and the dot-source is also what ARMS the run - a
# body that unwinds before `Complete-TestBody` may not print a pass, and the
# guard-stamping child below reads the same state and refuses to write.
. (Join-Path $PSScriptRoot 'lib\TestScore.ps1')

$script:failures = 0
$script:passes = 0
# Set when a section could not run at all (node absent). A run with a skipped
# section is green but not WHOLE, so it must not stamp the guard (T783's rule).
$script:skipped = $false

$taskScript = Join-Path $Repo 'scripts\parity-tasks.ps1'
$realDir = Join-Path $Repo 'docs\design\windows-parity-tasks'
$fixture = Join-Path $env:TEMP "ghoztty-parity-seat-$PID"

function Assert($name, $cond) {
    if ($cond) { "  PASS $name"; $script:passes++ } else { "  FAIL $name"; $script:failures++ }
}

# Run parity-tasks.ps1 against the fixture dir; return @{ Code; Out }.
function Task-Run {
    param([string[]]$CmdArgs, [string]$Dir = $fixture)
    $out = & powershell -NoProfile -File $taskScript @CmdArgs -TaskDir $Dir 2>&1 |
        ForEach-Object { $_.ToString() } | Out-String
    return @{ Code = $LASTEXITCODE; Out = $out }
}

# Write one fixture task file. $SeatLine is emitted verbatim, so passing ''
# reproduces a pre-T344 file (no seat field at all).
function New-FixtureTask {
    param(
        [string]$Id, [string]$Status = 'todo', [string]$SeatLine = '',
        [string]$Deps = '[]',
        # Emitted verbatim like $SeatLine, so '' reproduces a pre-priority file.
        [string]$PriorityLine = '',
        [string]$OrderLine = '',
        # Extra frontmatter lines, emitted verbatim after the fixed ones. Used
        # for fields only some tasks carry, e.g. `unblock:` on a parked task.
        [string[]]$ExtraLines = @(),
        # Real prose, for the sections whose subject IS the title (S). The
        # default keeps every other section's fixtures deliberately bland.
        [string]$Title = ''
    )
    $lines = @(
        '---'
        "id: $Id"
        ("title: " + (ConvertTo-Json ($(if ($Title) { $Title } else { "fixture $Id" })) -Compress))
        # `order:` and `priority:` are emitted only when asked, so the default
        # fixture is deliberately unordered and untriaged - the state most of
        # the tracker was in before the ranking pass, and the one the fallbacks
        # have to handle.
        "deps: $Deps"
        ("status: " + (ConvertTo-Json $Status -Compress))
        'commits: []'
    )
    if ($SeatLine) { $lines += $SeatLine }
    if ($PriorityLine) { $lines += $PriorityLine }
    if ($OrderLine) { $lines += $OrderLine }
    foreach ($extra in $ExtraLines) { if ($extra) { $lines += $extra } }
    $lines += @('---', '', "# $Id - fixture", '')
    $path = Join-Path $fixture "$Id.md"
    [System.IO.File]::WriteAllText($path, ($lines -join "`n"), (New-Object System.Text.UTF8Encoding $false))
}

function Reset-Fixture {
    if (Test-Path $fixture) { Remove-Item -Recurse -Force $fixture }
    New-Item -ItemType Directory -Force $fixture | Out-Null
}

Reset-Fixture

# --- A. a file with no seat field is win -------------------------------------
'A. default seat (no "seat:" field == win)'
New-FixtureTask -Id 'T1'                              # no seat line at all
New-FixtureTask -Id 'T2' -SeatLine 'seat: "mac"'
New-FixtureTask -Id 'T3' -SeatLine 'seat: "any"'

$r = Task-Run @('next')
Assert 'next exits 0' ($r.Code -eq 0)
Assert 'next returns the seat-less task T1' ($r.Out -match 'NEXT: T1\b')
Assert 'next reports the seat it resolved to' ($r.Out -match 'seat=win')

$r = Task-Run @('list')
Assert 'list shows a Seat column' ($r.Out -match 'Seat')
# Columns are Ord, Id, Pri, Status, Seat; unset shows '--' in both numeric ones.
Assert 'list reports T1 as win' ($r.Out -match '(?m)^\s*--\s+T1\s+--\s+--\s+todo\s+win\b')

# --- B. next skips mac, loudly ----------------------------------------------
""
"B. next skips a mac todo and names it"
& powershell -NoProfile -File $taskScript set-status T1 -Status done -TaskDir $fixture | Out-Null

$r = Task-Run @('next')
Assert 'next exits 0 with T2(mac) at the head' ($r.Code -eq 0)
Assert 'next skips T2 and returns T3' ($r.Out -match 'NEXT: T3\b')
Assert 'next says one todo was skipped for another seat' ($r.Out -match 'Skipped 1 todo\(s\) for another seat')
Assert 'next names T2 and its seat' ($r.Out -match 'T2\(mac\)')
Assert 'next does not silently drop it' ($r.Out -match 'this seat=win')

# --- C. the other seat has its own queue ------------------------------------
""
"C. next -Seat mac returns the mac task"
$r = Task-Run @('next', '-Seat', 'mac')
Assert 'next -Seat mac exits 0' ($r.Code -eq 0)
Assert 'next -Seat mac returns T2' ($r.Out -match 'NEXT: T2\b')
Assert 'next -Seat mac reports seat=mac' ($r.Out -match 'seat=mac')

# --- D. any belongs to both seats -------------------------------------------
""
'D. an "any" task is returned to both seats'
$r = Task-Run @('next', '-Seat', 'mac')
Assert 'mac seat skipped nothing of its own' ($r.Out -notmatch 'T3\(any\)')
& powershell -NoProfile -File $taskScript set-status T2 -Status done -TaskDir $fixture | Out-Null
$r = Task-Run @('next', '-Seat', 'mac')
Assert 'mac seat gets the any task when its own queue is empty' ($r.Out -match 'NEXT: T3\b')
$r = Task-Run @('next')
Assert 'win seat gets the same any task' ($r.Out -match 'NEXT: T3\b')

# --- E. nothing for this seat => exit 1, other seat still listed -------------
""
"E. no ready task for this seat"
Reset-Fixture
New-FixtureTask -Id 'T1' -SeatLine 'seat: "mac"'
New-FixtureTask -Id 'T2' -SeatLine 'seat: "mac"'

$r = Task-Run @('next')
Assert 'next exits 1 when only the other seat has work' ($r.Code -eq 1)
Assert 'the message names this seat' ($r.Out -match 'No ready task for seat=win')
Assert 'the other seat''s todos are still printed' ($r.Out -match 'Other seat:.*T1\(mac\).*T2\(mac\)')
$r = Task-Run @('next', '-Seat', 'mac')
Assert 'the mac seat still finds them' ($r.Out -match 'NEXT: T1\b')

# --- F. list filtering ------------------------------------------------------
""
"F. list -Seat filters, list alone does not"
Reset-Fixture
New-FixtureTask -Id 'T1'
New-FixtureTask -Id 'T2' -SeatLine 'seat: "mac"'
New-FixtureTask -Id 'T3' -SeatLine 'seat: "any"'

$r = Task-Run @('list')
Assert 'list defaults to every seat (3 tasks)' ($r.Out -match '3 task\(s\)')
$r = Task-Run @('list', '-Seat', 'win')
Assert 'list -Seat win yields win + any (2)' ($r.Out -match '2 task\(s\)')
Assert 'list -Seat win excludes T2' ($r.Out -notmatch '(?m)^T2\s')
$r = Task-Run @('list', '-Seat', 'mac')
Assert 'list -Seat mac yields mac + any (2)' ($r.Out -match '2 task\(s\)')
Assert 'list -Seat mac excludes T1' ($r.Out -notmatch '(?m)^T1\s')

# --- G. validate guards the field -------------------------------------------
""
"G. validate rejects a bogus seat"
$r = Task-Run @('validate')
Assert 'a clean fixture validates' ($r.Code -eq 0 -and $r.Out -match 'ALL PASS')

New-FixtureTask -Id 'T4' -SeatLine 'seat: "windows"'   # plausible typo
$r = Task-Run @('validate')
Assert 'a bogus seat fails validate' ($r.Code -eq 1)
Assert 'validate names the task and the value' ($r.Out -match "ODD SEAT: T4 = 'windows'")
$r = Task-Run @('next')
Assert 'the typo does not steal the head of the queue' ($r.Out -match 'NEXT: T1\b')
Assert 'and next reports it as skipped rather than dropping it' ($r.Out -match 'T4\(windows\)')
Remove-Item (Join-Path $fixture 'T4.md') -Force

# --- H. new writes the field ------------------------------------------------
""
"H. new -Seat writes the field"
$r = Task-Run @('new', '-Title', 'a mac thing', '-Seat', 'mac', '-Summary', 'fixture summary')
Assert 'new -Seat mac exits 0' ($r.Code -eq 0)
$macFile = Join-Path $fixture 'T4.md'
Assert 'new allocated T4' (Test-Path $macFile)
$txt = [System.IO.File]::ReadAllText($macFile)
Assert 'the created file carries seat: "mac"' ($txt -match '(?m)^seat: "mac"$')

$r = Task-Run @('new', '-Title', 'a win thing', '-Summary', 'fixture summary')
$winFile = Join-Path $fixture 'T5.md'
Assert 'new without -Seat defaults to win' (Test-Path $winFile)
$txt = [System.IO.File]::ReadAllText($winFile)
Assert 'the created file carries seat: "win"' ($txt -match '(?m)^seat: "win"$')
$r = Task-Run @('validate')
Assert 'both created files validate' ($r.Code -eq 0)

# --- I. the real tracker ----------------------------------------------------
""
"I. the real tracker"
$r = Task-Run @('validate') $realDir
Assert 'the real tracker validates' ($r.Code -eq 0 -and $r.Out -match 'ALL PASS')

$r = Task-Run @('next') $realDir
Assert 'next on the real tracker exits 0' ($r.Code -eq 0)
Assert 'next no longer returns the Mac-side T30' ($r.Out -notmatch 'NEXT: T30\b')
Assert 'next returns a task this box can do' ($r.Out -match 'seat=(win|any)')
Assert 'and it says which mac todos it passed over' ($r.Out -match 'another seat.*T30\(mac\)')

$r = Task-Run @('next', '-Seat', 'mac') $realDir
Assert 'the Mac seat gets T30 as its head' ($r.Out -match 'NEXT: T30\b')

# --- J. priority outranks id ------------------------------------------------
""
"J. next orders by priority before id"
Reset-Fixture
# Deliberately inverted: the lowest id is the LEAST important, so an ordering
# that still works in id order cannot pass this section by accident.
New-FixtureTask -Id 'T1' -PriorityLine 'priority: "P2"'
New-FixtureTask -Id 'T2'                                   # untriaged
New-FixtureTask -Id 'T3' -PriorityLine 'priority: "P1"'
New-FixtureTask -Id 'T4' -PriorityLine 'priority: "P0"'
New-FixtureTask -Id 'T5' -PriorityLine 'priority: "P0"'

$r = Task-Run @('next')
Assert 'next takes a P0 over three lower ids' ($r.Out -match 'NEXT: T4\b')
Assert 'next reports the priority it picked on' ($r.Out -match 'priority=P0')

# Id is the tiebreaker INSIDE a band, so removing T4 must yield T5 - not T1.
Remove-Item (Join-Path $fixture 'T4.md') -Force
$r = Task-Run @('next')
Assert 'id still breaks ties inside a band' ($r.Out -match 'NEXT: T5\b')

# An untriaged task sorts AFTER P2: it must not outrank a deliberate P2.
Remove-Item (Join-Path $fixture 'T5.md') -Force
Remove-Item (Join-Path $fixture 'T3.md') -Force
$r = Task-Run @('next')
Assert 'an untriaged task does not outrank a P2' ($r.Out -match 'NEXT: T1\b')
Assert 'and next names the untriaged one it passed over' ($r.Out -notmatch 'NEXT: T2\b')

$r = Task-Run @('list', '-Priority', 'P2')
Assert 'list -Priority filters to that band' ($r.Out -match '1 task\(s\)')
Assert 'list shows the Pri column value' ($r.Out -match '(?m)^\s*--\s+T1\s+P2\s+--\s+todo\b')

$r = Task-Run @('set-priority', 'T2', '-Priority', 'P0', '-Summary', 'it wedges the app')
Assert 'set-priority exits 0' ($r.Code -eq 0)
$txt = [System.IO.File]::ReadAllText((Join-Path $fixture 'T2.md'))
Assert 'set-priority writes the field on a file that lacked one' ($txt -match '(?m)^priority: "P0"$')
Assert 'set-priority records why' ($txt -match '(?m)^triage-reason: "it wedges the app"$')
$r = Task-Run @('next')
Assert 'and the newly-ranked task takes the head' ($r.Out -match 'NEXT: T2\b')
Assert 'next prints the reason for the rank' ($r.Out -match 'why: it wedges the app')

$r = Task-Run @('validate')
Assert 'a fixture with priorities still validates' ($r.Code -eq 0)

# Read the id back out of `new`'s own output rather than predicting it: ids are
# allocated from the highest one present, and this section has been deleting
# files. A hardcoded id makes ReadAllText throw, $txt keep its PREVIOUS value,
# and the assertion pass against the wrong file.
function New-AndRead {
    param([string[]]$ExtraArgs)
    $res = Task-Run (@('new', '-Title', 'a fixture thing', '-Summary', 'fixture summary') + $ExtraArgs)
    if ($res.Out -notmatch 'created (T\d+[a-z]?\d*):') { return @{ Code = $res.Code; Text = '' } }
    return @{ Code = $res.Code; Text = [System.IO.File]::ReadAllText((Join-Path $fixture ($Matches[1] + '.md'))) }
}
$n = New-AndRead @('-Priority', 'P0')
Assert 'new -Priority exits 0' ($n.Code -eq 0)
Assert 'new -Priority writes the field' ($n.Text -match '(?m)^priority: "P0"$')
$n = New-AndRead @()
Assert 'new without -Priority defaults to P1' ($n.Text -match '(?m)^priority: "P1"$')

# --- K. PRIORITY outranks order (D55) ----------------------------------------
""
"K. next orders by priority before order"
Reset-Fixture
# Inverted on purpose: the BEST priority gets the WORST order, and an UNPLACED
# P0 sits against a well-placed P2. That second pair is the whole incident this
# rule exists for - on 2026-08-11 three P0s the user reported by hand carried no
# `order:`, so they ranked MaxValue and sat behind ~200 positioned P2s for a
# full day. A sort that still consulted order first cannot pass this section by
# accident.
New-FixtureTask -Id 'T1' -PriorityLine 'priority: "P0"' -OrderLine 'order: 50'
New-FixtureTask -Id 'T2' -PriorityLine 'priority: "P2"' -OrderLine 'order: 2'
New-FixtureTask -Id 'T3' -PriorityLine 'priority: "P1"' -OrderLine 'order: 1'
New-FixtureTask -Id 'T4' -PriorityLine 'priority: "P0"'          # unordered

$r = Task-Run @('next')
Assert 'next takes a P0 at order 50 over a P1 at order 1' ($r.Out -match 'NEXT: T1\b')
Assert 'next reports the priority it picked on' ($r.Out -match 'priority=P0\b')
Assert 'the P1 at order 1 no longer heads the queue' ($r.Out -notmatch 'NEXT: T3\b')

$r = Task-Run @('list')
Assert 'list is printed in queue order: both P0s, then P1, then P2' (
    $r.Out -match '(?s)T1.*T4.*T3.*T2')

# The regression that started this: an unplaced P0 must still outrank every
# positioned lower-priority task. Removing the only ordered P0 leaves T4, which
# has no `order:` at all.
$r = Task-Run @('set-status', 'T1', '-Status', 'done')
$r = Task-Run @('next')
Assert 'an UNORDERED P0 beats a positioned P1 and P2' ($r.Out -match 'NEXT: T4\b')
Assert 'and it reports as unordered rather than inventing a position' ($r.Out -match 'order=unordered')

# `order:` keeps its job INSIDE the band: a decimal injects between two
# same-priority neighbours without renumbering, which is the whole reason it is
# fractional. It just cannot cross a priority boundary any more.
New-FixtureTask -Id 'T6' -PriorityLine 'priority: "P2"' -OrderLine 'order: 3'
$r = Task-Run @('set-order', 'T6', '-Order', '1.5')
Assert 'set-order accepts a decimal' ($r.Code -eq 0)
$txt = [System.IO.File]::ReadAllText((Join-Path $fixture 'T6.md'))
Assert 'set-order writes it invariantly (a dot, never a comma)' ($txt -match '(?m)^order: 1\.5$')
$r = Task-Run @('list')
Assert 'the injected P2 lands ahead of its same-band neighbour' ($r.Out -match '(?s)T6.*T2')
Assert 'but still behind every higher-priority task' ($r.Out -match '(?s)T4.*T3.*T6')

# A garbled order must not read as 0 and seize the head of its band.
New-FixtureTask -Id 'T5' -PriorityLine 'priority: "P2"' -OrderLine 'order: banana'
$r = Task-Run @('next')
Assert 'an unparseable order is treated as absent, not as 0' ($r.Out -match 'NEXT: T4\b')
$r = Task-Run @('validate')
Assert 'a fixture with orders validates' ($r.Code -eq 0)

# --- K2. triage can re-prioritise, and it moves the queue ---------------------
""
"K2. set-priority reassesses the queue and journals the change"
Reset-Fixture
New-FixtureTask -Id 'T1' -PriorityLine 'priority: "P2"' -OrderLine 'order: 1'
New-FixtureTask -Id 'T2' -PriorityLine 'priority: "P2"' -OrderLine 'order: 2'

$r = Task-Run @('next')
Assert 'the well-placed P2 heads the queue to begin with' ($r.Out -match 'NEXT: T1\b')

# The flexibility the user asked for: triage decides T2 matters more, and that
# alone must change what comes next - with no renumbering of anything.
$r = Task-Run @('set-priority', 'T2', '-Priority', 'P0', '-Summary', 'user reported it by hand')
Assert 'set-priority succeeds' ($r.Code -eq 0)
Assert 'and names what it changed FROM' ($r.Out -match 'was P2')
$r = Task-Run @('next')
Assert 're-prioritising alone moves the head of the queue' ($r.Out -match 'NEXT: T2\b')
Assert 'even though its order is still worse' ($r.Out -match 'order=2\b')

$txt = [System.IO.File]::ReadAllText((Join-Path $fixture 'T2.md'))
Assert 'the change is journalled in the progress log' ($txt -match 'priority: P2 -> P0')
Assert 'with the reason it was given' ($txt -match 'user reported it by hand')
Assert 'and the triage reason is written to frontmatter' ($txt -match '(?m)^triage-reason:')

# A no-op re-triage must not write an entry saying P0 -> P0; a bulk
# normalisation pass would otherwise journal every task on the board.
$before = [System.IO.File]::ReadAllText((Join-Path $fixture 'T2.md'))
$r = Task-Run @('set-priority', 'T2', '-Priority', 'P0')
$after = [System.IO.File]::ReadAllText((Join-Path $fixture 'T2.md'))
Assert 'a no-op re-priority writes no journal entry' ($before -eq $after)

# And the bulk escape hatch, same as set-status has.
$r = Task-Run @('set-priority', 'T2', '-Priority', 'P1', '-NoNote')
$txt = [System.IO.File]::ReadAllText((Join-Path $fixture 'T2.md'))
Assert '-NoNote suppresses the journal entry' ($txt -notmatch 'priority: P0 -> P1')
Assert 'but the field itself still changed' ($txt -match '(?m)^priority: "P1"$')

# --- K3. a low old id vs a high follow-up id (T345) ---------------------------
""
"K3. the loop's own follow-ups are ranked by worth, not by when they were filed"
Reset-Fixture
# The shape T345 was filed about: every turn ends by filing what it turned up,
# so a follow-up always carries a HIGHER id than the backlog task that produced
# it. Under the id-first sort those follow-ups sorted permanently last, behind
# every survivor of the original backlog - roughly the opposite of the order a
# person would pick. This section pins the answer so it is a test rather than a
# habit, with the ids deliberately far apart.
New-FixtureTask -Id 'T37'   -PriorityLine 'priority: "P2"'   # original backlog
New-FixtureTask -Id 'T1048' -PriorityLine 'priority: "P2"'   # filed by a turn today

# Inside one band, the older id still goes first: equal worth is worked FIFO,
# which is the only tiebreak that needs no judgement.
$r = Task-Run @('next')
Assert 'same band: the older id is worked first' ($r.Out -match 'NEXT: T37\b')

# ...and the moment triage says the follow-up is worth more, it takes the head
# on that alone - no renumbering, no hand-placement, which is the property that
# makes a filed-with-a-priority task reachable the day it is filed.
$r = Task-Run @('set-priority', 'T1048', '-Priority', 'P1', '-Summary', 'the shipped feature it follows is broken')
Assert 'set-priority exits 0' ($r.Code -eq 0)
$r = Task-Run @('next')
Assert 'a re-triaged follow-up outranks a 1011-id-older backlog task' ($r.Out -match 'NEXT: T1048\b')
$txt = [System.IO.File]::ReadAllText((Join-Path $fixture 'T1048.md'))
Assert 'and nothing was renumbered to do it' ($txt -notmatch '(?m)^order:')

# P3 is "reviewed, and deliberately behind everything else" (T345). It cannot
# be spelled with `order:` - an unplaced task ranks MaxValue, so ANY number
# written pulls a task AHEAD of every unordered one in its band - and it must
# not be spelled by leaving the field blank either, because blank means nobody
# looked. Both parked tasks here therefore sit behind the P2, and the written
# band sits ahead of the blank one.
Reset-Fixture
New-FixtureTask -Id 'T10'                                    # untriaged
New-FixtureTask -Id 'T20' -PriorityLine 'priority: "P3"'     # parked on purpose
New-FixtureTask -Id 'T30' -PriorityLine 'priority: "P2"'
$r = Task-Run @('list')
Assert 'queue order is P2, then P3, then untriaged' ($r.Out -match '(?s)T30.*T20.*T10')
$r = Task-Run @('next')
Assert 'next takes the P2 over both' ($r.Out -match 'NEXT: T30\b')
$r = Task-Run @('set-status', 'T30', '-Status', 'done')
$r = Task-Run @('next')
Assert 'a deliberate P3 outranks a task nobody has ranked' ($r.Out -match 'NEXT: T20\b')
Assert 'and next names the band it picked on' ($r.Out -match 'priority=P3\b')
$r = Task-Run @('list', '-Priority', 'P3')
Assert 'list -Priority P3 filters to the parked band' ($r.Out -match '1 task\(s\)')
$r = Task-Run @('validate')
Assert 'a fixture using P3 validates' ($r.Code -eq 0)

# A band outside the set is the failure this section exists to make loud. It
# reads as untriaged for sorting - a garbled value must never seize a position
# - but `validate` now NAMES it, because T499 and T551 carried `P3` for weeks
# while it was silently blanked and nothing ever said so.
New-FixtureTask -Id 'T40' -PriorityLine 'priority: "P4"'
$r = Task-Run @('validate')
Assert 'validate FAILS on a priority outside the set' ($r.Code -ne 0)
Assert 'and names the task and the bogus value' ($r.Out -match "ODD PRIORITY: T40 = 'P4'")
Assert 'and says what it is being read as' ($r.Out -match 'read as untriaged')
$r = Task-Run @('next')
Assert 'the bogus band still sorts last rather than seizing the head' ($r.Out -match 'NEXT: T20\b')

# --- K4. the milestone ranks inside a band (T1722) -----------------------------
""
"K4. inside a priority band, the current milestone's tasks come first"
Reset-Fixture
# The 2026-09-23 shape: the P0/P1 bands are empty, so the loop works the P2
# band - and by id that put 350 older non-M1 cards ahead of the 43 M1 P2s the
# convergence number counts. 35 closes that day, 8 of them M1.
New-FixtureTask -Id 'T5'   -PriorityLine 'priority: "P2"'                          # old, not in M1
New-FixtureTask -Id 'T6'   -PriorityLine 'priority: "P2"' -OrderLine 'order: 1'    # hand-placed, not in M1
New-FixtureTask -Id 'T900' -PriorityLine 'priority: "P2"' -ExtraLines @('milestone: "M1"')
New-FixtureTask -Id 'T901' -PriorityLine 'priority: "P2"' -ExtraLines @('milestone: "M2"')
$r = Task-Run @('next')
Assert 'an M1 P2 outranks older and hand-placed non-M1 P2s' ($r.Out -match 'NEXT: T900\b')
Assert 'and next names the milestone it picked on' ($r.Out -match 'milestone=M1\b')
$r = Task-Run @('list')
Assert 'list agrees with next: M1 first, then order, then id' ($r.Out -match '(?s)T900.*T6.*T5.*T901')
Assert 'and list shows the milestone column' ($r.Out -match '(?m)^\s*--\s+T900\s+P2\s+M1\s+todo\b')

# Below priority, never above it: an M1 P2 must not outrank a P1 somebody
# called more urgent.
New-FixtureTask -Id 'T7' -PriorityLine 'priority: "P1"'
$r = Task-Run @('next')
Assert 'a non-M1 P1 still outranks an M1 P2' ($r.Out -match 'NEXT: T7\b')
Assert 'and next says it is outside any milestone' ($r.Out -match 'milestone=none\b')

# Inside the milestone, `order:` and then id still sequence as before.
Reset-Fixture
New-FixtureTask -Id 'T50' -PriorityLine 'priority: "P2"' -ExtraLines @('milestone: "M1"')
New-FixtureTask -Id 'T60' -PriorityLine 'priority: "P2"' -OrderLine 'order: 2' -ExtraLines @('milestone: "M1"')
$r = Task-Run @('next')
Assert 'inside M1 a placed task still goes before an unplaced one' ($r.Out -match 'NEXT: T60\b')

# --- L. next -Claim marks the task -------------------------------------------
""
"L. next -Claim marks the task in-progress"
# Its own fixture, deliberately. L and M used to inherit whatever K happened to
# leave behind, so re-stating K's rule broke both of them nine assertions deep -
# in a file whose whole subject is that the queue must not depend on invisible
# state. T3 heads this queue because it is the only P0.
Reset-Fixture
New-FixtureTask -Id 'T3' -PriorityLine 'priority: "P0"' -OrderLine 'order: 1'
New-FixtureTask -Id 'T1' -PriorityLine 'priority: "P1"' -OrderLine 'order: 50'
New-FixtureTask -Id 'T2' -PriorityLine 'priority: "P1"' -OrderLine 'order: 2'
New-FixtureTask -Id 'T4' -PriorityLine 'priority: "P1"'          # unordered
New-FixtureTask -Id 'T5' -PriorityLine 'priority: "P2"' -OrderLine 'order: 3'
$r = Task-Run @('next')
Assert 'the only P0 heads this fixture' ($r.Out -match 'NEXT: T3\b')
$r = Task-Run @('next')
Assert 'next alone does NOT change status' (
    [System.IO.File]::ReadAllText((Join-Path $fixture 'T3.md')) -match '(?m)^status: "todo"$')

$r = Task-Run @('next', '-Claim')
Assert 'next -Claim still names the task' ($r.Out -match 'NEXT: T3\b')
Assert 'and says it claimed it' ($r.Out -match 'CLAIMED: T3')
Assert 'the file is now in-progress' (
    [System.IO.File]::ReadAllText((Join-Path $fixture 'T3.md')) -match '(?m)^status: "in-progress"$')
$r = Task-Run @('next')
Assert 'a claimed task is no longer offered' ($r.Out -notmatch 'NEXT: T3\b')

# --- M. stale in-progress resume + progress log + tags ------------------------
""
"M. stale resume, note, tags"
# From section L, T3 is in-progress (claimed) and T4/T2/T1/T5 are todo. A new
# turn's `next -Claim` must hand T3 BACK rather than claim fresh work.
$r = Task-Run @('next', '-Claim')
Assert 'next -Claim resumes the stale in-progress task' ($r.Code -eq 0 -and $r.Out -match 'RESUME: T3\b')
Assert 'resume does not claim new work' ($r.Out -notmatch 'CLAIMED:')
Assert 'resume says how to reassess' ($r.Out -match 'Progress log' -and $r.Out -match 'git status')
$txt = [System.IO.File]::ReadAllText((Join-Path $fixture 'T3.md'))
Assert 'the claim seeded a progress log' ($txt -match '(?m)^## Progress log\s*$')
Assert 'the resume appended its own entry' ($txt -match 'stale in-progress claim picked up')

# Plain `next` stays read-only: it reports the in-flight task and still
# answers with the queue head.
$r = Task-Run @('next')
Assert 'plain next reports IN FLIGHT' ($r.Out -match 'IN FLIGHT: T3\b')
Assert 'plain next still answers with a todo' ($r.Out -match 'NEXT: T\d')

# `note` appends a timestamped entry, with an optional session stamp.
$r = Task-Run @('note', 'T3', '-Text', 'built the thing; validating next', '-Session', 'sess-42')
Assert 'note exits 0' ($r.Code -eq 0)
$txt = [System.IO.File]::ReadAllText((Join-Path $fixture 'T3.md'))
Assert 'note appended the text' ($txt -match 'built the thing; validating next')
Assert 'note stamped the session' ($txt -match '\[session sess-42\]')
Assert 'entries are timestamped' ($txt -match '(?m)^- \d{4}-\d{2}-\d{2} \d{2}:\d{2}')
# Entries land inside the section, in chronological order.
Assert 'the new entry follows the claim entry' (
    $txt.IndexOf('built the thing') -gt $txt.IndexOf('claimed; work starting'))

# An in-progress task with no progress log fails validate.
New-FixtureTask -Id 'T90' -Status 'in-progress'
$r = Task-Run @('validate')
Assert 'in-progress without a progress log fails validate' ($r.Code -eq 1 -and $r.Out -match 'NO PROGRESS LOG: T90')
Remove-Item (Join-Path $fixture 'T90.md') -Force

# Tags: `new -Tags` writes the field, an unknown tag is refused at mint time,
# and a bogus tag in a file fails validate.
$n = New-AndRead @('-Tags', 'fix,polish')
Assert 'new -Tags exits 0' ($n.Code -eq 0)
Assert 'new -Tags writes the list' ($n.Text -match '(?m)^tags: \["fix", "polish"\]$')
Assert 'new scaffolds validation criteria' ($n.Text -match '(?m)^## Validation criteria$')
$r = Task-Run @('new', '-Title', 'bogus tag', '-Tags', 'testing')
Assert 'an unknown tag is refused at mint time' ($r.Code -ne 0 -or $r.Out -match 'Unknown tag')
New-FixtureTask -Id 'T91'
$p91 = Join-Path $fixture 'T91.md'
$t91 = [System.IO.File]::ReadAllText($p91) -replace '(?m)^commits: \[\]$', ("commits: []`ntags: [""banana""]")
[System.IO.File]::WriteAllText($p91, $t91, (New-Object System.Text.UTF8Encoding $false))
$r = Task-Run @('validate')
Assert 'a bogus tag in a file fails validate' ($r.Code -eq 1 -and $r.Out -match "ODD TAG: T91 = 'banana'")
Remove-Item $p91 -Force
$r = Task-Run @('validate')
Assert 'the fixture is clean again' ($r.Code -eq 0)

# --- N. every status change journals itself (T564) ---------------------------
""
"N. set-status journals the transition"
Reset-Fixture
New-FixtureTask -Id 'T1'          # todo, and deliberately with NO progress log

function Get-LogLines {
    param([string]$Id = 'T1')
    $t = [System.IO.File]::ReadAllText((Join-Path $fixture "$Id.md"))
    return @([regex]::Matches($t, '(?m)^- \d{4}-\d{2}-\d{2} \d{2}:\d{2}'))
}

$r = Task-Run @('set-status', 'T1', '-Status', 'blocked(waiting on a crash to recur)')
Assert 'set-status exits 0' ($r.Code -eq 0)
$txt = [System.IO.File]::ReadAllText((Join-Path $fixture 'T1.md'))
Assert 'a file with no progress log gains one' ($txt -match '(?m)^## Progress log\s*$')
Assert 'the entry names both ends of the transition' (
    $txt -match 'status: todo -> blocked\(waiting on a crash to recur\)')
Assert 'set-status says out loud that it journaled' ($r.Out -match 'journaled: status: todo ->')

# The T443 case exactly: the dashboard's button writes a BARE todo, so the
# reason only survives if the note captured the old status verbatim.
$r = Task-Run @('set-status', 'T1', '-Status', 'todo', '-SourceNote', 'dashboard: Mark unblocked', '-Session', 'sess-7')
$txt = [System.IO.File]::ReadAllText((Join-Path $fixture 'T1.md'))
Assert 'the discarded blocked(reason) survives in the log' (
    $txt -match 'status: blocked\(waiting on a crash to recur\) -> todo')
Assert 'the note names who asked for it' ($txt -match '\(by dashboard: Mark unblocked\)')
Assert 'and stamps the session' ($txt -match '\[session sess-7\]')
Assert 'two transitions, two entries' (@(Get-LogLines).Count -eq 2)

# A no-op is not a transition: re-running the same status must not pad the log.
$r = Task-Run @('set-status', 'T1', '-Status', 'todo')
Assert 'setting the same status again exits 0' ($r.Code -eq 0)
Assert 'and writes no entry' (@(Get-LogLines).Count -eq 2)

# -NoNote is the bulk-normalisation escape hatch, and nothing else.
$r = Task-Run @('set-status', 'T1', '-Status', 'done', '-Commit', 'abc1234', '-NoNote')
$txt = [System.IO.File]::ReadAllText((Join-Path $fixture 'T1.md'))
Assert '-NoNote still applies the status' ($txt -match '(?m)^status: "done"$')
Assert '-NoNote still records the commit' ($txt -match '(?m)^commits: \["abc1234"\]$')
Assert '-NoNote suppresses the entry' (@(Get-LogLines).Count -eq 2)

# A commit-carrying transition names the commit in the log, so `done` is
# traceable to its evidence from the task file alone.
$r = Task-Run @('set-status', 'T1', '-Status', 'todo')
$r = Task-Run @('set-status', 'T1', '-Status', 'done', '-Commit', 'def5678')
$txt = [System.IO.File]::ReadAllText((Join-Path $fixture 'T1.md'))
Assert 'a done transition carries its commit' ($txt -match 'status: todo -> done \(by [^)]+\) \[commit def5678\]')

# T861: a bare CLI set-status is attributed too. Until now the dashboard named
# itself and the loop named its turn, and a plain shell invocation journaled
# "status: a -> b" with no "(by ...)" at all - which is how the 2026-08-15
# reopen of T443's armed watch became a whodunit for the following turn.
New-FixtureTask -Id 'T9'
$r = Task-Run @('set-status', 'T9', '-Status', 'done')
Assert 'a bare set-status exits 0' ($r.Code -eq 0)
$txt = [System.IO.File]::ReadAllText((Join-Path $fixture 'T9.md'))
Assert 'an omitted -SourceNote still journals an attribution' (
    $txt -match 'status: todo -> done \(by cli: [^,)]+, from [^,)]+')
Assert 'the synthesized source names the CLI as the writer' ($txt -match '\(by cli: ')
Assert 'and set-status prints the attributed line it wrote' ($r.Out -match 'journaled: status: todo -> done \(by cli: ')
# An explicit note is never overwritten by the synthesized one.
$r = Task-Run @('set-status', 'T9', '-Status', 'todo', '-SourceNote', 'dashboard: Reopen')
$txt = [System.IO.File]::ReadAllText((Join-Path $fixture 'T9.md'))
Assert 'an explicit -SourceNote still wins' ($txt -match 'status: done -> todo \(by dashboard: Reopen\)')
Assert 'and the synthesized source is not appended to it' (-not ($txt -match '\(by dashboard: Reopen.*cli: '))

$r = Task-Run @('validate')
Assert 'a journaled fixture still validates' ($r.Code -eq 0)

# --- O. the dashboard button's label reaches the file (T564) -----------------
""
"O. dashboard /api/status writes the receipt end to end"
$node = (Get-Command node -ErrorAction SilentlyContinue)
if (-not $node) {
    Assert 'SKIP: node is not on PATH, so the server half cannot be exercised' $true
    $script:skipped = $true
}
else {
    Reset-Fixture
    New-FixtureTask -Id 'T1' -Status 'blocked(armed watch - needs an occurrence)'
    # A port of its own: 7788 is very likely serving the real tracker right now,
    # and this section must never write into it. Drawn rather than guessed
    # (T694), so back-to-back runs cannot meet each other's TIME_WAIT.
    $port = Resolve-TestPort -Name 'dashboard server'
    $dash = Join-Path $Repo 'scripts\task-dashboard.js'
    $env:GHOZTTY_TASK_DIR = $fixture
    # persistence: n/a - this starts node (the dashboard server), not ghoztty.
    # stderr: n/a - same reason.
    $srv = Start-Process -FilePath $node.Source `
        -ArgumentList @($dash, '--port', "$port") `
        -PassThru -WindowStyle Hidden
    # Cache the handle before the child can exit, or PS 5.1 hands back an empty
    # ExitCode and a dead server reads as a healthy one (the T443 soak lesson).
    $null = $srv.Handle
    try {
        # Liveness is asked of the static page, not of /api/data (T1660). The
        # payload endpoint walks git history over 1600+ task files and takes
        # about a minute on the real tracker, so probing it on a 5s timeout
        # read a merely-slow server as one that never started, and this whole
        # section went red for a reason it does not test. `/` answers from a
        # file read, which is exactly the question "is it listening".
        $up = $false
        foreach ($i in 1..40) {
            try {
                $null = Invoke-WebRequest -Uri "http://127.0.0.1:$port/" -UseBasicParsing -TimeoutSec 5
                $up = $true; break
            }
            catch { Start-Sleep -Milliseconds 250 }
        }
        Assert 'the dashboard server came up on its own port' $up
        if ($up) {
            $body = @{ id = 'T1'; status = 'todo'; source = 'is unblocked and back in the queue' } | ConvertTo-Json
            $resp = Invoke-RestMethod -Uri "http://127.0.0.1:$port/api/status" -Method Post `
                -ContentType 'application/json' -Body $body -TimeoutSec 30
            Assert 'the POST is accepted' ($null -ne $resp)
            $txt = [System.IO.File]::ReadAllText((Join-Path $fixture 'T1.md'))
            Assert 'the status moved' ($txt -match '(?m)^status: "todo"$')
            Assert 'the blocked reason survives in the log' (
                $txt -match 'status: blocked\(armed watch - needs an occurrence\) -> todo')
            Assert 'the log names the dashboard' ($txt -match '\(by dashboard: is unblocked and back in the queue\)')

            # A request with no source still leaves a receipt: "someone clicked
            # something here" beats silence, which is the whole defect.
            $body = @{ id = 'T1'; status = 'in-progress' } | ConvertTo-Json
            $null = Invoke-RestMethod -Uri "http://127.0.0.1:$port/api/status" -Method Post `
                -ContentType 'application/json' -Body $body -TimeoutSec 30
            $txt = [System.IO.File]::ReadAllText((Join-Path $fixture 'T1.md'))
            Assert 'a source-less POST still says it came from the dashboard' (
                $txt -match '\(by dashboard: status button\)')
        }
    }
    finally {
        if ($srv -and -not $srv.HasExited) { Stop-Process -Id $srv.Id -Force -ErrorAction SilentlyContinue }
        Remove-Item Env:\GHOZTTY_TASK_DIR -ErrorAction SilentlyContinue
    }
}

# --- P. un-blocking needs evidence (T892) ------------------------------------
""
"P0. next re-queues a task parked for an idle box when the box IS idle (2026-10-29)"
# The user slept 8 hours while T2418/T2395/T2396 sat blocked(needs the box
# idle) and every turn walked past them: nothing re-checked the condition.
Reset-Fixture
New-FixtureTask -Id 'T1' -Status 'blocked(needs the box idle - no input for 5 min - for the live run)' -PriorityLine 'priority: "P0"'
New-FixtureTask -Id 'T2' -Status 'todo' -PriorityLine 'priority: "P1"'
$prevPresence = $env:GHOZTTY_TEST_FORCE_USER_PRESENCE
try {
    $env:GHOZTTY_TEST_FORCE_USER_PRESENCE = 'present'
    $r = Task-Run @('next')
    Assert 'P0a user present: the parked task is named but not offered' ($r.Out -match 'parked for an idle box: T1' -and $r.Out -match 'NEXT: T2')
    $env:GHOZTTY_TEST_FORCE_USER_PRESENCE = 'absent'
    $r = Task-Run @('next')
    Assert 'P0b box idle: the parked P0 is offered ahead of the P1' ($r.Out -match 'BOX IDLE' -and $r.Out -match 'NEXT: T1')
    Assert 'P0c plain next writes nothing' ((Get-Content -Raw (Join-Path $fixture 'T1.md')) -match '(?m)^status: "blocked')
    $r = Task-Run @('next', '-Claim')
    $t1 = Get-Content -Raw (Join-Path $fixture 'T1.md')
    Assert 'P0d next -Claim claims it' ($t1 -match '(?m)^status: "in-progress"$')
    Assert 'P0e with a note saying the box was idle' ($t1 -match 'box idle at claim time')
} catch {
    "  FAIL P0 the idle-box section threw: $_"
    $script:failures++
} finally { $env:GHOZTTY_TEST_FORCE_USER_PRESENCE = $prevPresence }

""
"P0f. a park that names the display waits for it to be LIT, not just idle (T2645)"
# 2026-11-02: the box was idle 5.5 h with the monitor asleep; the re-queue
# handed out a live capture run that skipped every cell as occluded.
Reset-Fixture
New-FixtureTask -Id 'T1' -Status 'blocked(needs a live run on an idle box with the display lit)' -PriorityLine 'priority: "P0"'
New-FixtureTask -Id 'T3' -Status 'blocked(needs the box idle - no input for 5 min)' -PriorityLine 'priority: "P0"'
New-FixtureTask -Id 'T2' -Status 'todo' -PriorityLine 'priority: "P1"'
$prevPresence = $env:GHOZTTY_TEST_FORCE_USER_PRESENCE
$prevDisplay = $env:GHOZTTY_TEST_FORCE_DISPLAY_STATE
try {
    $env:GHOZTTY_TEST_FORCE_USER_PRESENCE = 'absent'
    $env:GHOZTTY_TEST_FORCE_DISPLAY_STATE = 'off'
    $r = Task-Run @('next')
    Assert 'P0f1 display off: the display park is held and named' ($r.Out -match 'parked for a lit display: T1 \(box idle, but the display is off\)')
    Assert 'P0f2 display off: a plain idle park still re-queues' ($r.Out -match 'BOX IDLE[^\r\n]*: T3 parked' -and $r.Out -match 'NEXT: T3')
    Assert 'P0f3 display off: no false "user present" line' ($r.Out -notmatch 'user present:')
    $env:GHOZTTY_TEST_FORCE_DISPLAY_STATE = 'on'
    $r = Task-Run @('next')
    Assert 'P0f4 display lit: both parks re-queue, the lower id first' ($r.Out -match 'BOX IDLE[^\r\n]*: T1, T3 parked' -and $r.Out -match 'NEXT: T1')
    $env:GHOZTTY_TEST_FORCE_USER_PRESENCE = 'present'
    $r = Task-Run @('next')
    Assert 'P0f5 user present: neither re-queues' ($r.Out -match 'parked for an idle box: T1, T3' -and $r.Out -match 'NEXT: T2')
} catch {
    "  FAIL P0f the lit-display section threw: $_"
    $script:failures++
} finally {
    $env:GHOZTTY_TEST_FORCE_USER_PRESENCE = $prevPresence
    $env:GHOZTTY_TEST_FORCE_DISPLAY_STATE = $prevDisplay
}

""
"P0g. an idle box never re-queues an @input-desktop-exception run (T2478)"
# 2026-10-29 / 2026-11-04: frame-lab -Live (T2395) and divider-flicker -Live
# (T2672) were handed out at 838 s and 2,860 s of quiet input - runs go.md's
# NEVER PULL FOCUS rule forbids the loop to start, so each turn re-parked them.
Reset-Fixture
New-FixtureTask -Id 'T1' -Status 'blocked(needs the box idle - no input for 5 min - for the frame-lab.ps1 -Live run)' -PriorityLine 'priority: "P0"'
New-FixtureTask -Id 'T3' -Status 'blocked(needs the box idle for the live capture)' -PriorityLine 'priority: "P0"' `
    -ExtraLines @(('unblock: ' + (ConvertTo-Json 'A turn finds the box idle. Then run test\win32\divider-flicker.ps1 -Live.' -Compress)))
New-FixtureTask -Id 'T4' -Status 'blocked(needs the box idle; the probe needs the input desktop)' -PriorityLine 'priority: "P0"'
New-FixtureTask -Id 'T5' -Status 'blocked(needs the box idle - no input for 5 min)' -PriorityLine 'priority: "P0"'
New-FixtureTask -Id 'T2' -Status 'todo' -PriorityLine 'priority: "P1"'
$prevPresence = $env:GHOZTTY_TEST_FORCE_USER_PRESENCE
$prevDisplay = $env:GHOZTTY_TEST_FORCE_DISPLAY_STATE
try {
    $env:GHOZTTY_TEST_FORCE_USER_PRESENCE = 'absent'
    $env:GHOZTTY_TEST_FORCE_DISPLAY_STATE = 'on'
    $r = Task-Run @('next')
    Assert 'P0g1 the exception runs (status, unblock, phrase) are held for the user' ($r.Out -match 'parked for the user to start: T1, T3, T4 ')
    Assert 'P0g2 an ordinary idle park still re-queues, alone' ($r.Out -match 'BOX IDLE[^\r\n]*: T5 parked' -and $r.Out -match 'NEXT: T5')
    $r = Task-Run @('next', '-Claim')
    Assert 'P0g3 -Claim leaves the exception runs blocked on disk' (@('T1', 'T3', 'T4' | Where-Object { (Get-Content -Raw (Join-Path $fixture "$_.md")) -match '(?m)^status: "blocked' }).Count -eq 3)
    Assert 'P0g4 -Claim takes the ordinary one' ((Get-Content -Raw (Join-Path $fixture 'T5.md')) -match '(?m)^status: "in-progress"$')
    # Negative control: with no exception named, the same shape re-queues -
    # so P0g1 is the name doing the holding, not the fixture.
    Reset-Fixture
    New-FixtureTask -Id 'T1' -Status 'blocked(needs the box idle - no input for 5 min - for the frame-capture run)' -PriorityLine 'priority: "P0"'
    $r = Task-Run @('next')
    Assert 'P0g5 control: a near-miss name (no exception script) re-queues' ($r.Out -match 'BOX IDLE[^\r\n]*: T1 parked' -and $r.Out -notmatch 'parked for the user to start')
} catch {
    "  FAIL P0g the input-desktop section threw: $_"
    $script:failures++
} finally {
    $env:GHOZTTY_TEST_FORCE_USER_PRESENCE = $prevPresence
    $env:GHOZTTY_TEST_FORCE_DISPLAY_STATE = $prevDisplay
}

""
"P0h. a night-window park comes back only inside D104's window (T3952)"
# 2026-11-29: T2419/T2610/T2416 were finished P0 cures whose one step left was
# an input-desktop run. D104 allows those 12am-4am; nothing read the hour, so
# triage closed them as needs-user. The park now names the window instead.
Reset-Fixture
New-FixtureTask -Id 'T1' -Status 'blocked(night window: re-run divider-ghost.ps1 -Live on the release build)' -PriorityLine 'priority: "P0"'
New-FixtureTask -Id 'T2' -Status 'todo' -PriorityLine 'priority: "P1"'
$prevPresence = $env:GHOZTTY_TEST_FORCE_USER_PRESENCE
$prevDisplay = $env:GHOZTTY_TEST_FORCE_DISPLAY_STATE
$prevNow = $env:GHOZTTY_NIGHT_WINDOW_NOW
$prevLane = $env:GHOZTTY_LOOP_LANE
try {
    $env:GHOZTTY_LOOP_LANE = 'a'
    $env:GHOZTTY_TEST_FORCE_USER_PRESENCE = 'absent'
    $env:GHOZTTY_TEST_FORCE_DISPLAY_STATE = 'on'
    # Negative control first: an idle, lit box at 14:00 is NOT the window.
    $env:GHOZTTY_NIGHT_WINDOW_NOW = '2026-11-30T14:00:00'
    $r = Task-Run @('next')
    Assert 'P0h1 daytime, box idle: the park is named and held' ($r.Out -match 'parked for the night window: T1 \(outside D104' -and $r.Out -match 'NEXT: T2')
    Assert 'P0h2 daytime: no idle-box re-queue of a night park either' ($r.Out -notmatch 'BOX IDLE' -and $r.Out -notmatch 'NIGHT WINDOW OPEN')
    $env:GHOZTTY_NIGHT_WINDOW_NOW = '2026-11-30T01:30:00'
    $r = Task-Run @('next')
    Assert 'P0h3 01:30, idle, lit: the park is back in the queue, ahead of the P1' ($r.Out -match 'NIGHT WINDOW OPEN[^\r\n]*: T1 parked' -and $r.Out -match 'NEXT: T1')
    Assert 'P0h4 plain next writes nothing' ((Get-Content -Raw (Join-Path $fixture 'T1.md')) -match '(?m)^status: "blocked\(night window')
    $env:GHOZTTY_TEST_FORCE_USER_PRESENCE = 'present'
    $r = Task-Run @('next')
    Assert 'P0h5 01:30, user present: held, with the presence reason' ($r.Out -match 'parked for the night window: T1 \(inside D104''s window, but the user is present' -and $r.Out -match 'NEXT: T2')
    $env:GHOZTTY_TEST_FORCE_USER_PRESENCE = 'absent'
    $env:GHOZTTY_TEST_FORCE_DISPLAY_STATE = 'off'
    $r = Task-Run @('next')
    Assert 'P0h6 01:30, display off: held' ($r.Out -match 'parked for the night window: T1 [^\r\n]*display is off' -and $r.Out -match 'NEXT: T2')
    $env:GHOZTTY_TEST_FORCE_DISPLAY_STATE = 'on'
    $env:GHOZTTY_NIGHT_WINDOW_NOW = '2026-11-30T03:55:00'
    $r = Task-Run @('next')
    Assert 'P0h7 03:55: too close to 04:00 to start a run' ($r.Out -match 'parked for the night window: T1 [^\r\n]*too little time' -and $r.Out -match 'NEXT: T2')
    $env:GHOZTTY_NIGHT_WINDOW_NOW = '2026-11-30T01:30:00'
    $env:GHOZTTY_LOOP_LANE = 'b'
    $r = Task-Run @('next')
    Assert 'P0h8 lane b inside the window: held for lane a' ($r.Out -match 'parked for the night window: T1 \(lane b: only lane a' -and $r.Out -match 'NEXT: T2')
    $env:GHOZTTY_LOOP_LANE = 'a'
    $r = Task-Run @('next', '-Claim')
    $t1 = Get-Content -Raw (Join-Path $fixture 'T1.md')
    Assert 'P0h9 next -Claim claims it' ($t1 -match '(?m)^status: "in-progress"$')
    Assert 'P0h10 with a note that says to re-check before each live script' ($t1 -match 'night window open at claim time' -and $t1 -match 'night-window\.ps1 check before EACH')
    # The park wording is not a park on the user (validate's USER PARK).
    Reset-Fixture
    New-FixtureTask -Id 'T1' -Status 'blocked(night window: chainfold.ps1 -Live x3 with the presenter on)' -PriorityLine 'priority: "P0"'
    $r = Task-Run @('validate')
    Assert 'P0h11 a night-window park is not a USER PARK' ($r.Out -notmatch 'USER PARK')
    # And the CLI answers the same question with an exit code.
    $env:GHOZTTY_NIGHT_WINDOW_NOW = '2026-11-30T01:30:00'
    $o = & powershell -NoProfile -File (Join-Path $Repo 'scripts\night-window.ps1') check 2>&1 | ForEach-Object { $_.ToString() } | Out-String
    Assert 'P0h12 night-window.ps1 check: OPEN exits 0' ($LASTEXITCODE -eq 0 -and $o -match 'NIGHT WINDOW OPEN')
    $env:GHOZTTY_NIGHT_WINDOW_NOW = '2026-11-30T12:00:00'
    $o = & powershell -NoProfile -File (Join-Path $Repo 'scripts\night-window.ps1') check 2>&1 | ForEach-Object { $_.ToString() } | Out-String
    Assert 'P0h13 night-window.ps1 check: CLOSED exits 3' ($LASTEXITCODE -eq 3 -and $o -match 'NIGHT WINDOW CLOSED: outside')
} catch {
    "  FAIL P0h the night-window section threw: $_"
    $script:failures++
} finally {
    $env:GHOZTTY_TEST_FORCE_USER_PRESENCE = $prevPresence
    $env:GHOZTTY_TEST_FORCE_DISPLAY_STATE = $prevDisplay
    $env:GHOZTTY_NIGHT_WINDOW_NOW = $prevNow
    $env:GHOZTTY_LOOP_LANE = $prevLane
}

""
"P0i. a card the window requeued and nobody reached goes back on the shelf when it closes (T3975)"
# 2026-11-30: T2648 and T2651 were requeued at 00:02, never reached, and
# handed out at 03:49 with ten minutes of window left and nothing to run.
function Add-FixtureLog {
    param([string]$Id, [string[]]$Entries)
    $p = Join-Path $fixture "$Id.md"
    $t = [System.IO.File]::ReadAllText($p) + "`n## Progress log`n`n" + (($Entries | ForEach-Object { "- $_" }) -join "`n") + "`n"
    [System.IO.File]::WriteAllText($p, $t, (New-Object System.Text.UTF8Encoding $false))
}
$prevPresence = $env:GHOZTTY_TEST_FORCE_USER_PRESENCE
$prevDisplay = $env:GHOZTTY_TEST_FORCE_DISPLAY_STATE
$prevNow = $env:GHOZTTY_NIGHT_WINDOW_NOW
$prevLane = $env:GHOZTTY_LOOP_LANE
try {
    $env:GHOZTTY_LOOP_LANE = 'a'
    $env:GHOZTTY_TEST_FORCE_USER_PRESENCE = 'absent'
    $env:GHOZTTY_TEST_FORCE_DISPLAY_STATE = 'on'
    Reset-Fixture
    $parkA = 'blocked(night window: film divider-flicker.ps1 -Live (vertical, 1/4/9 panes) and read ''banner path visual='')'
    New-FixtureTask -Id 'T1' -Status $parkA -PriorityLine 'priority: "P0"'
    New-FixtureTask -Id 'T3' -Status 'blocked(night window: chainfold.ps1 -Live x3)' -PriorityLine 'priority: "P0"'
    New-FixtureTask -Id 'T2' -Status 'todo' -PriorityLine 'priority: "P2"'
    # Midnight: both come back; the claim takes T1 and T3 is left unreached.
    $env:GHOZTTY_NIGHT_WINDOW_NOW = '2026-11-30T00:02:00'
    $r = Task-Run @('next', '-Claim')
    $t1 = Get-Content -Raw (Join-Path $fixture 'T1.md')
    $t3 = Get-Content -Raw (Join-Path $fixture 'T3.md')
    Assert 'P0i1 the requeue note records the park it lifted' ($t3 -match '(?m)^status: "todo"$' -and $t3 -match 'parked as: blocked\(night window: chainfold\.ps1 -Live x3\)')
    # Still inside the window: an unreached requeue stays in the queue.
    $env:GHOZTTY_NIGHT_WINDOW_NOW = '2026-11-30T01:30:00'
    $r = Task-Run @('next')
    Assert 'P0i2 window still open: the unreached card stays todo and is next' ($r.Out -match 'NEXT: T3' -and $r.Out -notmatch 'back on the shelf')
    # 03:55: the window reads closed (too little time). Plain next names it and
    # skips it but writes nothing.
    $env:GHOZTTY_NIGHT_WINDOW_NOW = '2026-11-30T03:55:00'
    $r = Task-Run @('next')
    Assert 'P0i3 window closed: the unreached card is named back on the shelf and skipped' ($r.Out -match 'NIGHT WINDOW CLOSED[^\r\n]*: T3 requeued' -and $r.Out -match 'NEXT: T2')
    Assert 'P0i4 plain next writes nothing' ((Get-Content -Raw (Join-Path $fixture 'T3.md')) -match '(?m)^status: "todo"$')
    # T1's turn finished, so the claim below is not a RESUME of it.
    $p1 = Join-Path $fixture 'T1.md'
    [System.IO.File]::WriteAllText($p1, ([System.IO.File]::ReadAllText($p1) -replace '(?m)^status: "in-progress"$', 'status: "done"'), (New-Object System.Text.UTF8Encoding $false))
    $r = Task-Run @('next', '-Claim')
    $t3 = Get-Content -Raw (Join-Path $fixture 'T3.md')
    Assert 'P0i5 next -Claim restores the exact park, with a note' ($t3 -match '(?m)^status: "blocked\(night window: chainfold\.ps1 -Live x3\)"$' -and $t3 -match 'night window closed at claim time')
    Assert 'P0i6 and claims the real next card instead' ((Get-Content -Raw (Join-Path $fixture 'T2.md')) -match '(?m)^status: "in-progress"$')
    # A requeue note from before T3975 carries no park: the last journaled
    # transition supplies it, nested parens and all.
    Reset-Fixture
    New-FixtureTask -Id 'T4' -Status 'todo' -PriorityLine 'priority: "P0"'
    Add-FixtureLog -Id 'T4' -Entries @(
        '2026-11-29 15:00: status: in-progress -> blocked(night window: film (vertical) at 1/4/9 panes) (by only the film is left)',
        '2026-11-30 00:02: night window open at claim time (D104''s window, 237 min left): back to todo for the live run.')
    # Negative: a card a turn took up after the requeue is left alone.
    New-FixtureTask -Id 'T5' -Status 'todo' -PriorityLine 'priority: "P0"'
    Add-FixtureLog -Id 'T5' -Entries @(
        '2026-11-29 15:00: status: in-progress -> blocked(night window: chainfold.ps1 -Live) (by x)',
        '2026-11-30 00:02: night window open at claim time (x): back to todo for the live run.',
        '2026-11-30 00:57: night window run: 3/3 pass; left: T3970 closes')
    New-FixtureTask -Id 'T6' -Status 'todo' -PriorityLine 'priority: "P2"'
    $r = Task-Run @('next', '-Claim')
    $t4 = Get-Content -Raw (Join-Path $fixture 'T4.md')
    Assert 'P0i7 a pre-T3975 note: the park comes from the journal, parens balanced' ($t4 -match '(?m)^status: "blocked\(night window: film \(vertical\) at 1/4/9 panes\)"$')
    Assert 'P0i8 a card a turn took up after the requeue stays in the queue' ($r.Out -match 'NEXT: T5' -and $r.Out -notmatch 'T5 requeued')
} catch {
    "  FAIL P0i the night-window shelf section threw: $_"
    $script:failures++
} finally {
    $env:GHOZTTY_TEST_FORCE_USER_PRESENCE = $prevPresence
    $env:GHOZTTY_TEST_FORCE_DISPLAY_STATE = $prevDisplay
    $env:GHOZTTY_NIGHT_WINDOW_NOW = $prevNow
    $env:GHOZTTY_LOOP_LANE = $prevLane
}

""
"P0j. every night-window verdict is recorded, and the night can be read back (T4178)"
# 2026-12-07: lane a turned six times between 00:05 and 04:00 while three P0
# films sat blocked(night window), and nothing on disk said why it read closed.
$prevPresence = $env:GHOZTTY_TEST_FORCE_USER_PRESENCE
$prevDisplay = $env:GHOZTTY_TEST_FORCE_DISPLAY_STATE
$prevNow = $env:GHOZTTY_NIGHT_WINDOW_NOW
$prevLane = $env:GHOZTTY_LOOP_LANE
$prevLog = $env:GHOZTTY_NIGHT_WINDOW_LOG
$prevTaskDir = $env:GHOZTTY_TASK_DIR
$nwLog = Join-Path $env:TEMP "ghoztty-night-window-$PID.jsonl"
$nwScript = Join-Path $Repo 'scripts\night-window.ps1'
function NW-Run([string[]]$A) {
    $o = & powershell -NoProfile -File $nwScript @A 2>&1 | ForEach-Object { $_.ToString() } | Out-String
    return @{ Code = $LASTEXITCODE; Out = $o }
}
function NW-Lines { if (Test-Path -LiteralPath $nwLog) { @(Get-Content -LiteralPath $nwLog | Where-Object { $_.Trim() } | ForEach-Object { $_ | ConvertFrom-Json }) } else { @() } }
try {
    if (Test-Path -LiteralPath $nwLog) { Remove-Item -LiteralPath $nwLog -Force }
    Reset-Fixture
    New-FixtureTask -Id 'T1' -Status 'blocked(night window: film viewer-comp.ps1 -Live)' -PriorityLine 'priority: "P0"'
    New-FixtureTask -Id 'T2' -Status 'todo' -PriorityLine 'priority: "P1"'
    $env:GHOZTTY_TASK_DIR = $fixture
    $env:GHOZTTY_LOOP_LANE = 'a'
    $env:GHOZTTY_TEST_FORCE_DISPLAY_STATE = 'on'
    # Negative control: a faked clock with no log override writes nowhere, so
    # a harness can never put a 01:30 verdict into the real night's record.
    $env:GHOZTTY_NIGHT_WINDOW_LOG = ''
    $env:GHOZTTY_TEST_FORCE_USER_PRESENCE = 'present'
    $env:GHOZTTY_NIGHT_WINDOW_NOW = '2026-12-07T01:30:00'
    $real = Join-Path $Repo 'temp\night-window.jsonl'
    $realBefore = if (Test-Path -LiteralPath $real) { (Get-Item -LiteralPath $real).Length } else { -1 }
    $null = NW-Run @('check')
    $realAfter = if (Test-Path -LiteralPath $real) { (Get-Item -LiteralPath $real).Length } else { -1 }
    Assert 'P0j1 a faked clock never writes the real record' ($realBefore -eq $realAfter)
    $env:GHOZTTY_NIGHT_WINDOW_LOG = $nwLog
    # Outside the hours: the clock is the whole answer, nothing recorded.
    $env:GHOZTTY_NIGHT_WINDOW_NOW = '2026-12-06T23:30:00'
    $r = NW-Run @('check')
    Assert 'P0j2 23:30 reads closed and records nothing' ($r.Code -eq 3 -and @(NW-Lines).Count -eq 0)
    # Inside, user present, from `next`: recorded with source, kind and the parks.
    $env:GHOZTTY_NIGHT_WINDOW_NOW = '2026-12-07T01:10:00'
    $r = Task-Run @('next')
    $L = @(NW-Lines)
    Assert 'P0j3 next inside the hours records its verdict' ($L.Count -eq 1 -and $L[0].source -eq 'next' -and $L[0].kind -eq 'present' -and -not $L[0].open -and $L[0].lane -eq 'a')
    Assert 'P0j4 with the parks it was judged for' (@($L[0].parked) -contains 'T1')
    # Display off, from `check`.
    $env:GHOZTTY_TEST_FORCE_USER_PRESENCE = 'absent'
    $env:GHOZTTY_TEST_FORCE_DISPLAY_STATE = 'off'
    $env:GHOZTTY_NIGHT_WINDOW_NOW = '2026-12-07T02:10:00'
    $r = NW-Run @('check')
    $L = @(NW-Lines)
    Assert 'P0j5 check records a display-off closure' ($r.Code -eq 3 -and $L.Count -eq 2 -and $L[1].source -eq 'check' -and $L[1].kind -eq 'display')
    # Lane b inside the hours: recorded as lane b, kind lane.
    $env:GHOZTTY_LOOP_LANE = 'b'
    $env:GHOZTTY_NIGHT_WINDOW_NOW = '2026-12-07T02:20:00'
    $null = NW-Run @('check')
    $env:GHOZTTY_LOOP_LANE = 'a'
    $L = @(NW-Lines)
    Assert 'P0j6 another lane''s refusal is recorded as that lane' ($L.Count -eq 3 -and $L[2].lane -eq 'b' -and $L[2].kind -eq 'lane')
    # The morning read: never opened, for a box-side reason -> exit 1, named.
    $env:GHOZTTY_NIGHT_WINDOW_NOW = '2026-12-07T08:00:00'
    $r = NW-Run @('night')
    Assert 'P0j7 night: a lost night with a park waiting exits 1 and says why' ($r.Code -eq 1 -and $r.Out -match 'NEVER OPENED - 2 checks' -and $r.Out -match 'display x1' -and $r.Out -match 'present x1' -and $r.Out -match '1 card\(s\) parked for it \(T1\)')
    Assert 'P0j8 and counts the other lane apart' ($r.Out -match '1 check\(s\) from other lanes')
    # The night before the record existed is unknown, never a flag.
    $r = NW-Run @('night', '-Date', '2026-12-06', '-Format', 'markdown')
    Assert 'P0j9 a night older than the record reads UNKNOWN and exits 0' ($r.Code -eq 0 -and $r.Out -match '^- \*\*Night window Sun 2026-12-06: UNKNOWN')
    # A night lost only to the user being present is the window working.
    $L0 = @(Get-Content -LiteralPath $nwLog)
    [System.IO.File]::WriteAllText($nwLog, ($L0[0] + "`n"), (New-Object System.Text.UTF8Encoding $false))
    $r = NW-Run @('night')
    Assert 'P0j10 present-only: NEVER OPENED, but not flagged (exit 0)' ($r.Code -eq 0 -and $r.Out -match 'NEVER OPENED')
    # An open verdict from a live check makes the night OPEN.
    $env:GHOZTTY_TEST_FORCE_DISPLAY_STATE = 'on'
    $env:GHOZTTY_NIGHT_WINDOW_NOW = '2026-12-07T03:00:00'
    $r = NW-Run @('check')
    Assert 'P0j11 an open check exits 0 and is recorded open' ($r.Code -eq 0 -and @(NW-Lines)[-1].open -eq $true)
    $env:GHOZTTY_NIGHT_WINDOW_NOW = '2026-12-07T08:00:00'
    $r = NW-Run @('night')
    Assert 'P0j12 night: OPEN, with the live-script count' ($r.Code -eq 0 -and $r.Out -match 'OPEN - 1 of 2 checks read open' -and $r.Out -match '1 of them before a live script')
    # The health line carries it, and only a flagged night degrades it.
    $env:GHOZTTY_NIGHT_WINDOW_NOW = ''
    $h = & powershell -NoProfile -File (Join-Path $Repo 'scripts\go-loop-health.ps1') -NoPaneProbe -NightLog $nwLog -NightAsOf '2026-12-07T08:00:00' 2>&1 | ForEach-Object { $_.ToString() } | Out-String
    Assert 'P0j13 go-loop-health: night=opened, no night note' ($h -match 'night=opened' -and $h -notmatch 'Night window')
    $old = '{"at":"2026-12-01T01:00:00","lane":"a","source":"next","open":false,"kind":"present","reason":"x","minutesLeft":180,"parked":["T1"],"pid":1}'
    [System.IO.File]::WriteAllText($nwLog, ($old + "`n"), (New-Object System.Text.UTF8Encoding $false))
    $h = & powershell -NoProfile -File (Join-Path $Repo 'scripts\go-loop-health.ps1') -NoPaneProbe -NightLog $nwLog -NightAsOf '2026-12-07T08:00:00' 2>&1 | ForEach-Object { $_.ToString() } | Out-String
    Assert 'P0j14 go-loop-health: a night nobody asked about with a park waiting is flagged' ($h -match 'night=no-checks' -and $h -match 'DEGRADED' -and $h -match 'Night window Mon 2026-12-07: NO CHECKS')
} catch {
    "  FAIL P0j the night-window record section threw: $_"
    $script:failures++
} finally {
    $env:GHOZTTY_TEST_FORCE_USER_PRESENCE = $prevPresence
    $env:GHOZTTY_TEST_FORCE_DISPLAY_STATE = $prevDisplay
    $env:GHOZTTY_NIGHT_WINDOW_NOW = $prevNow
    $env:GHOZTTY_LOOP_LANE = $prevLane
    $env:GHOZTTY_NIGHT_WINDOW_LOG = $prevLog
    $env:GHOZTTY_TASK_DIR = $prevTaskDir
    if (Test-Path -LiteralPath $nwLog) { Remove-Item -LiteralPath $nwLog -Force }
}

""
"P0k. a sleeping display is woken inside the window, a locked one never is (T4204)"
# 2026-12-07 and -08: every night check read `display` - the monitor is asleep
# at night - so 36 cards sat parked on a window that could never open. The
# wake and the lock probe are stood in for by GHOZTTY_TEST_NIGHT_WAKE, so this
# section never moves the real pointer or starts a holder.
$prevPresence = $env:GHOZTTY_TEST_FORCE_USER_PRESENCE
$prevDisplay = $env:GHOZTTY_TEST_FORCE_DISPLAY_STATE
$prevNow = $env:GHOZTTY_NIGHT_WINDOW_NOW
$prevLane = $env:GHOZTTY_LOOP_LANE
$prevLog = $env:GHOZTTY_NIGHT_WINDOW_LOG
$prevTaskDir = $env:GHOZTTY_TASK_DIR
$prevWake = $env:GHOZTTY_TEST_NIGHT_WAKE
$prevHold = $env:GHOZTTY_NIGHT_WINDOW_HOLD_FILE
$prevMutex = $env:GHOZTTY_NIGHT_WINDOW_HOLD_MUTEX
$nwLog = Join-Path $env:TEMP "ghoztty-night-window-k-$PID.jsonl"
$nwHold = Join-Path $env:TEMP "ghoztty-night-window-hold-k-$PID.json"
$nwScript = Join-Path $Repo 'scripts\night-window.ps1'
function NWk-Run([string[]]$A) {
    $o = & powershell -NoProfile -File $nwScript @A 2>&1 | ForEach-Object { $_.ToString() } | Out-String
    return @{ Code = $LASTEXITCODE; Out = $o }
}
function NWk-Last { if (Test-Path -LiteralPath $nwLog) { @(Get-Content -LiteralPath $nwLog | Where-Object { $_.Trim() } | ForEach-Object { $_ | ConvertFrom-Json })[-1] } }
function NWk-Lease { if (Test-Path -LiteralPath $nwHold) { [System.IO.File]::ReadAllText($nwHold) | ConvertFrom-Json } }
try {
    foreach ($f in @($nwLog, $nwHold)) { if (Test-Path -LiteralPath $f) { Remove-Item -LiteralPath $f -Force } }
    $env:GHOZTTY_NIGHT_WINDOW_LOG = $nwLog
    $env:GHOZTTY_NIGHT_WINDOW_HOLD_FILE = $nwHold
    $env:GHOZTTY_LOOP_LANE = 'a'
    $env:GHOZTTY_TEST_FORCE_USER_PRESENCE = 'absent'
    $env:GHOZTTY_TEST_FORCE_DISPLAY_STATE = 'off'
    $env:GHOZTTY_NIGHT_WINDOW_NOW = '2026-12-08T01:30:00'
    # Negative control: the display reading is forced and no wake hook is set,
    # so no wake is tried - the pre-T4204 verdict, and no lease.
    $env:GHOZTTY_TEST_NIGHT_WAKE = ''
    $r = NWk-Run @('check')
    Assert 'P0k1 forced-off display with no wake hook: closed as display, no lease' ($r.Code -eq 3 -and (NWk-Last).kind -eq 'display' -and -not (Test-Path -LiteralPath $nwHold))
    # The wake works: open, recorded as woke, and a 30-minute lease is written.
    $env:GHOZTTY_TEST_NIGHT_WAKE = 'on'
    $r = NWk-Run @('check')
    $last = NWk-Last
    Assert 'P0k2 display off, wake works: OPEN, exit 0, says it woke the display' ($r.Code -eq 0 -and $r.Out -match 'NIGHT WINDOW OPEN: the display was off; woke it')
    Assert 'P0k3 recorded open with kind woke' ($last.open -eq $true -and $last.kind -eq 'woke')
    Assert 'P0k4 the display is held on a 30-minute lease, named in the verdict' ((NWk-Lease).until -eq '2026-12-08T02:00:00' -and $r.Out -match 'display held on until 02:00')
    # A lease near the end of the window never runs past 04:00.
    $env:GHOZTTY_NIGHT_WINDOW_NOW = '2026-12-08T03:40:00'
    $r = NWk-Run @('check')
    Assert 'P0k5 at 03:40 the lease is capped at 04:00' ($r.Code -eq 0 -and (NWk-Lease).until -eq '2026-12-08T04:00:00')
    $env:GHOZTTY_NIGHT_WINDOW_NOW = '2026-12-08T01:30:00'
    # The wake fails: closed, and the record says the wake failed, not just "display".
    $env:GHOZTTY_TEST_NIGHT_WAKE = 'off'
    Remove-Item -LiteralPath $nwHold -Force
    $r = NWk-Run @('check')
    Assert 'P0k6 the wake fails: closed (exit 3), kind wake-failed, with why' ($r.Code -eq 3 -and (NWk-Last).kind -eq 'wake-failed' -and $r.Out -match 'waking it failed' -and -not (Test-Path -LiteralPath $nwHold))
    # Locked: never woken, recorded as locked - with the display off, and on.
    $env:GHOZTTY_TEST_NIGHT_WAKE = 'locked'
    $r = NWk-Run @('check')
    Assert 'P0k7 a locked session is closed as locked and not woken' ($r.Code -eq 3 -and (NWk-Last).kind -eq 'locked' -and $r.Out -match 'session is locked' -and $r.Out -notmatch 'woke')
    $env:GHOZTTY_TEST_FORCE_DISPLAY_STATE = 'on'
    $r = NWk-Run @('check')
    Assert 'P0k8 locked with the display lit is still closed' ($r.Code -eq 3 -and (NWk-Last).kind -eq 'locked')
    # The user being present outranks everything: no wake over a person.
    $env:GHOZTTY_TEST_FORCE_DISPLAY_STATE = 'off'
    $env:GHOZTTY_TEST_NIGHT_WAKE = 'on'
    $env:GHOZTTY_TEST_FORCE_USER_PRESENCE = 'present'
    $r = NWk-Run @('check')
    Assert 'P0k9 user present: closed as present, never woken' ($r.Code -eq 3 -and (NWk-Last).kind -eq 'present' -and $r.Out -notmatch 'woke')
    $env:GHOZTTY_TEST_FORCE_USER_PRESENCE = 'absent'
    # Outside the hours: no wake, nothing recorded.
    $env:GHOZTTY_NIGHT_WINDOW_NOW = '2026-12-08T14:00:00'
    $n = @(Get-Content -LiteralPath $nwLog).Count
    $r = NWk-Run @('check')
    Assert 'P0k10 14:00: closed by the clock, no wake, no record' ($r.Code -eq 3 -and $r.Out -match 'outside D104' -and @(Get-Content -LiteralPath $nwLog).Count -eq $n)
    $env:GHOZTTY_NIGHT_WINDOW_NOW = '2026-12-08T01:30:00'
    # `next`: plain next stays read-only (no wake), next -Claim wakes and requeues.
    Reset-Fixture
    New-FixtureTask -Id 'T1' -Status 'blocked(night window: film viewer-comp.ps1 -Live)' -PriorityLine 'priority: "P0"'
    New-FixtureTask -Id 'T2' -Status 'todo' -PriorityLine 'priority: "P1"'
    $env:GHOZTTY_TASK_DIR = $fixture
    if (Test-Path -LiteralPath $nwHold) { Remove-Item -LiteralPath $nwHold -Force }
    $r = Task-Run @('next')
    Assert 'P0k11 plain next never wakes: the park is held on the display' ($r.Out -match 'parked for the night window: T1 [^\r\n]*display is off' -and $r.Out -match 'NEXT: T2' -and -not (Test-Path -LiteralPath $nwHold))
    $r = Task-Run @('next', '-Claim')
    $t1 = Get-Content -Raw (Join-Path $fixture 'T1.md')
    Assert 'P0k12 next -Claim wakes the display and claims the park' ($r.Out -match 'NIGHT WINDOW OPEN \(the display was off; woke it' -and $t1 -match '(?m)^status: "in-progress"$' -and (Test-Path -LiteralPath $nwHold))
    # release ends the lease; a second release says there was none.
    $r = NWk-Run @('release')
    Assert 'P0k13 release removes the lease' ($r.Code -eq 0 -and $r.Out -match 'NIGHT WINDOW HOLD RELEASED' -and -not (Test-Path -LiteralPath $nwHold))
    $r = NWk-Run @('release')
    Assert 'P0k14 a second release says no lease was held' ($r.Code -eq 0 -and $r.Out -match 'no lease was held')
    # The morning line counts the wakes.
    $env:GHOZTTY_NIGHT_WINDOW_NOW = '2026-12-08T08:00:00'
    $r = NWk-Run @('night')
    Assert 'P0k15 night: OPEN, naming the checks that woke the display' ($r.Code -eq 0 -and $r.Out -match 'Night window [^\r\n]*: OPEN' -and $r.Out -match '\d+ after waking the display')
    # The holder itself, on a private mutex: a lease in the past ends it at
    # once; a live lease holds it until the lease is removed; a lease past the
    # 30-minute cap is refused.
    $env:GHOZTTY_NIGHT_WINDOW_HOLD_MUTEX = "Local\GhozttyNightWindowHoldTest-$PID"
    $holdScript = Join-Path $Repo 'scripts\night-window-hold.ps1'
    $holdLog = [System.IO.Path]::ChangeExtension($nwHold, '.log')
    if (Test-Path -LiteralPath $holdLog) { Remove-Item -LiteralPath $holdLog -Force }
    $enc = New-Object System.Text.UTF8Encoding $false
    [System.IO.File]::WriteAllText($nwHold, ('{"until":"' + (Get-Date).AddMinutes(-1).ToString('yyyy-MM-ddTHH:mm:ss') + '"}'), $enc)
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $null = & powershell -NoProfile -File $holdScript -LeaseFile $nwHold -PollSeconds 1 2>&1
    Assert 'P0k16 holder: an expired lease ends it at once, logged' ($sw.Elapsed.TotalSeconds -lt 30 -and (Get-Content -Raw $holdLog) -match 'released \(lease ran out')
    [System.IO.File]::WriteAllText($nwHold, ('{"until":"' + (Get-Date).AddHours(3).ToString('yyyy-MM-ddTHH:mm:ss') + '"}'), $enc)
    $null = & powershell -NoProfile -File $holdScript -LeaseFile $nwHold -PollSeconds 1 2>&1
    Assert 'P0k17 holder: a lease past the 30-min cap is refused' ((Get-Content -Raw $holdLog) -match 'past the 30-min cap')
    [System.IO.File]::WriteAllText($nwHold, ('{"until":"' + (Get-Date).AddMinutes(10).ToString('yyyy-MM-ddTHH:mm:ss') + '"}'), $enc)
    # CreateNoWindow: no console at all (a hidden-window powershell flashes one, T1198).
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = 'powershell.exe'
    $psi.Arguments = ('-NoProfile -File "{0}" -LeaseFile "{1}" -PollSeconds 1' -f $holdScript, $nwHold)
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $hp = [System.Diagnostics.Process]::Start($psi)
    $held = $false
    foreach ($i in 1..40) { Start-Sleep -Milliseconds 250; if ((Get-Content -Raw $holdLog) -match "pid=$($hp.Id) holding") { $held = $true; break } }
    $aliveBefore = -not $hp.HasExited
    Remove-Item -LiteralPath $nwHold -Force
    $exited = $hp.WaitForExit(15000)
    Assert 'P0k18 holder: holds while the lease lives, exits when it is released' ($held -and $aliveBefore -and $exited -and (Get-Content -Raw $holdLog) -match "pid=$($hp.Id) released \(lease released\)")
    if (-not $hp.HasExited) { $hp.Kill() }
    # Pure decision: -Locked sits after presence and before the display.
    . (Join-Path $Repo 'scripts\lib\NightWindow.ps1')
    $v = Resolve-NightWindow -Now ([datetime]'2026-12-08T01:30:00') -Lane 'a' -Present $false -Display 'on' -Locked $true
    $v2 = Resolve-NightWindow -Now ([datetime]'2026-12-08T01:30:00') -Lane 'a' -Present $true -Display 'off' -Locked $true
    Assert 'P0k19 Resolve-NightWindow: locked closes; present still outranks it' (-not $v.Open -and $v.Kind -eq 'locked' -and $v2.Kind -eq 'present')
} catch {
    "  FAIL P0k the night-window wake section threw: $_"
    $script:failures++
} finally {
    $env:GHOZTTY_TEST_FORCE_USER_PRESENCE = $prevPresence
    $env:GHOZTTY_TEST_FORCE_DISPLAY_STATE = $prevDisplay
    $env:GHOZTTY_NIGHT_WINDOW_NOW = $prevNow
    $env:GHOZTTY_LOOP_LANE = $prevLane
    $env:GHOZTTY_NIGHT_WINDOW_LOG = $prevLog
    $env:GHOZTTY_TASK_DIR = $prevTaskDir
    $env:GHOZTTY_TEST_NIGHT_WAKE = $prevWake
    $env:GHOZTTY_NIGHT_WINDOW_HOLD_FILE = $prevHold
    $env:GHOZTTY_NIGHT_WINDOW_HOLD_MUTEX = $prevMutex
    foreach ($f in @($nwLog, $nwHold, [System.IO.Path]::ChangeExtension($nwHold, '.log'))) { if (Test-Path -LiteralPath $f) { Remove-Item -LiteralPath $f -Force } }
}

""
"P0l. the night window stays shut while another program holds the GPU (T4412)"
# 2026-12-17 00:20-00:50: the window read OPEN while ComfyUI held the 3D engine
# at ~90%, and five resize films of three builds all scored 44-54 bad. The
# counter is stood in for by GHOZTTY_TEST_GPU_LOAD, so nothing here samples the
# real GPU, wakes the display or starts a holder.
$prevPresence = $env:GHOZTTY_TEST_FORCE_USER_PRESENCE
$prevDisplay = $env:GHOZTTY_TEST_FORCE_DISPLAY_STATE
$prevNow = $env:GHOZTTY_NIGHT_WINDOW_NOW
$prevLane = $env:GHOZTTY_LOOP_LANE
$prevLog = $env:GHOZTTY_NIGHT_WINDOW_LOG
$prevTaskDir = $env:GHOZTTY_TASK_DIR
$prevWake = $env:GHOZTTY_TEST_NIGHT_WAKE
$prevHold = $env:GHOZTTY_NIGHT_WINDOW_HOLD_FILE
$prevGpu = $env:GHOZTTY_TEST_GPU_LOAD
$nwLog = Join-Path $env:TEMP "ghoztty-night-window-l-$PID.jsonl"
$nwHold = Join-Path $env:TEMP "ghoztty-night-window-hold-l-$PID.json"
$nwScript = Join-Path $Repo 'scripts\night-window.ps1'
$rsDir = Join-Path $env:TEMP "ghoztty-t4412-film-$PID"
function NWl-Run([string[]]$A) {
    $o = & powershell -NoProfile -File $nwScript @A 2>&1 | ForEach-Object { $_.ToString() } | Out-String
    return @{ Code = $LASTEXITCODE; Out = $o }
}
function NWl-Last { if (Test-Path -LiteralPath $nwLog) { @(Get-Content -LiteralPath $nwLog | Where-Object { $_.Trim() } | ForEach-Object { $_ | ConvertFrom-Json })[-1] } }
try {
    foreach ($f in @($nwLog, $nwHold)) { if (Test-Path -LiteralPath $f) { Remove-Item -LiteralPath $f -Force } }
    $env:GHOZTTY_NIGHT_WINDOW_LOG = $nwLog
    $env:GHOZTTY_NIGHT_WINDOW_HOLD_FILE = $nwHold
    $env:GHOZTTY_LOOP_LANE = 'a'
    $env:GHOZTTY_TEST_FORCE_USER_PRESENCE = 'absent'
    $env:GHOZTTY_TEST_FORCE_DISPLAY_STATE = 'on'
    $env:GHOZTTY_TEST_NIGHT_WAKE = ''
    $env:GHOZTTY_NIGHT_WINDOW_NOW = '2026-12-17T00:30:00'
    # The pure rule.
    . (Join-Path $Repo 'scripts\lib\GpuBusy.ps1')
    $g = Resolve-GpuBusy -Load @([pscustomobject]@{ Name = 'python'; Pid = 44948; Pct = 91.2 })
    Assert 'P0l1 a foreign process at 91% is busy, named with pid and load' ($g.Busy -and $g.Reason -match 'gpu busy: python\.exe \(pid 44948\) holds the 3D engine at 91%')
    $g = Resolve-GpuBusy -Load @([pscustomobject]@{ Name = 'dwm'; Pid = 1; Pct = 95 }, [pscustomobject]@{ Name = 'ghoztty'; Pid = 2; Pct = 80 }, [pscustomobject]@{ Name = 'ghoztty-comp-spike'; Pid = 3; Pct = 60 })
    Assert 'P0l2 the compositor and our own processes never count' (-not $g.Busy)
    $g = Resolve-GpuBusy -Load @([pscustomobject]@{ Name = 'chrome'; Pid = 7; Pct = 15 })
    Assert 'P0l3 a light load under the threshold is not busy' (-not $g.Busy)
    $g = Resolve-GpuBusy -Load @([pscustomobject]@{ Name = 'a'; Pid = 7; Pct = 30 }, [pscustomobject]@{ Name = 'b'; Pid = 8; Pct = 70 })
    Assert 'P0l4 the heaviest offender is the one named' ($g.Busy -and $g.Name -eq 'b.exe' -and $g.Pct -eq 70)
    # Negative control: the same check with only our own load reads OPEN, so
    # the gate is not simply closed.
    $env:GHOZTTY_TEST_GPU_LOAD = 'dwm.exe:95,ghoztty.exe:80'
    $r = NWl-Run @('check')
    Assert 'P0l5 negative control: dwm + ghoztty on the engine, the window is OPEN' ($r.Code -eq 0 -and $r.Out -match 'NIGHT WINDOW OPEN')
    foreach ($f in @($nwLog, $nwHold)) { if (Test-Path -LiteralPath $f) { Remove-Item -LiteralPath $f -Force } }
    # The 2026-12-17 night: absent, lit, ComfyUI at 91%.
    $env:GHOZTTY_TEST_GPU_LOAD = 'python.exe@44948:91'
    $r = NWl-Run @('check')
    Assert 'P0l6 another program holds the GPU: CLOSED, exit 3, naming it' ($r.Code -eq 3 -and $r.Out -match 'NIGHT WINDOW CLOSED: [^\r\n]*gpu busy: python\.exe \(pid 44948\)[^\r\n]*91%')
    Assert 'P0l7 recorded as kind gpu, and no display lease taken' ((NWl-Last).kind -eq 'gpu' -and -not (Test-Path -LiteralPath $nwHold))
    # A sleeping display is never woken for a busy night.
    $env:GHOZTTY_TEST_FORCE_DISPLAY_STATE = 'off'
    $env:GHOZTTY_TEST_NIGHT_WAKE = 'on'
    $r = NWl-Run @('check')
    Assert 'P0l8 display off and GPU busy: closed as gpu, never woken' ($r.Code -eq 3 -and (NWl-Last).kind -eq 'gpu' -and $r.Out -notmatch 'woke' -and -not (Test-Path -LiteralPath $nwHold))
    $env:GHOZTTY_TEST_FORCE_DISPLAY_STATE = 'on'
    $env:GHOZTTY_TEST_NIGHT_WAKE = ''
    # next: the park is held, and -Claim does not claim it.
    Reset-Fixture
    New-FixtureTask -Id 'T1' -Status 'blocked(night window: resize-sync-onscreen film)' -PriorityLine 'priority: "P0"'
    New-FixtureTask -Id 'T2' -Status 'todo' -PriorityLine 'priority: "P1"'
    $env:GHOZTTY_TASK_DIR = $fixture
    $r = Task-Run @('next', '-Claim')
    $t1 = Get-Content -Raw (Join-Path $fixture 'T1.md')
    Assert 'P0l9 next -Claim holds the park on the busy GPU and claims the next card' ($r.Out -match 'parked for the night window: T1 [^\r\n]*gpu busy' -and $r.Out -match 'NEXT: T2' -and $t1 -match '(?m)^status: "blocked\(night window')
    # The morning line: a night lost only to the user's own GPU work is not flagged.
    $env:GHOZTTY_NIGHT_WINDOW_NOW = '2026-12-17T08:00:00'
    $r = NWl-Run @('night')
    Assert 'P0l10 night: NEVER OPENED with gpu in the tally, not flagged (exit 0)' ($r.Code -eq 0 -and $r.Out -match 'NEVER OPENED' -and $r.Out -match 'gpu x')
    # The film gate itself, in a child: busy -> SKIP ALL before anything else.
    $gpuLib = Join-Path $Repo 'scripts\lib\GpuBusy.ps1'
    $probe = ". '$gpuLib'; Assert-GpuIdle; 'AFTER-GATE'"
    $o = & powershell -NoProfile -Command $probe 2>&1 | ForEach-Object { $_.ToString() } | Out-String
    Assert 'P0l11 Assert-GpuIdle: busy prints SKIP ALL with the reason and stops (exit 0)' ($LASTEXITCODE -eq 0 -and $o -match 'SKIP ALL: gpu busy: python\.exe' -and $o -notmatch 'AFTER-GATE')
    $env:GHOZTTY_TEST_GPU_LOAD = 'none'
    $o = & powershell -NoProfile -Command $probe 2>&1 | ForEach-Object { $_.ToString() } | Out-String
    Assert 'P0l12 Assert-GpuIdle: a free engine passes silently' ($o -match 'AFTER-GATE' -and $o -notmatch 'SKIP ALL')
    # resize-sync-onscreen refuses before it launches anything (stand-in exe
    # paths: it must never reach them).
    $env:GHOZTTY_TEST_GPU_LOAD = 'python.exe@44948:91'
    $stand = (Get-Command powershell.exe).Source
    $o = & powershell -NoProfile -File (Join-Path $Repo 'scripts\resize-sync-onscreen.ps1') -Exe $stand -Spike $stand -OutDir $rsDir 2>&1 | ForEach-Object { $_.ToString() } | Out-String
    Assert 'P0l13 resize-sync-onscreen: SKIP ALL on a busy GPU, nothing launched' ($LASTEXITCODE -eq 0 -and $o -match 'SKIP ALL: gpu busy' -and -not (Test-Path -LiteralPath (Join-Path $rsDir 'stderr.txt')))
    foreach ($s in @('test\win32\frame-lab.ps1', 'test\win32\divider-ghost.ps1', 'test\win32\chainfold.ps1')) {
        $txt = [System.IO.File]::ReadAllText((Join-Path $Repo $s))
        Assert "P0l14 $s gates its live film on Assert-GpuIdle" ($txt -match '(?m)^\s+Assert-GpuIdle\s*$')
    }
} catch {
    "  FAIL P0l the night-window GPU section threw: $_"
    $script:failures++
} finally {
    $env:GHOZTTY_TEST_FORCE_USER_PRESENCE = $prevPresence
    $env:GHOZTTY_TEST_FORCE_DISPLAY_STATE = $prevDisplay
    $env:GHOZTTY_NIGHT_WINDOW_NOW = $prevNow
    $env:GHOZTTY_LOOP_LANE = $prevLane
    $env:GHOZTTY_NIGHT_WINDOW_LOG = $prevLog
    $env:GHOZTTY_TASK_DIR = $prevTaskDir
    $env:GHOZTTY_TEST_NIGHT_WAKE = $prevWake
    $env:GHOZTTY_NIGHT_WINDOW_HOLD_FILE = $prevHold
    $env:GHOZTTY_TEST_GPU_LOAD = $prevGpu
    foreach ($f in @($nwLog, $nwHold, [System.IO.Path]::ChangeExtension($nwHold, '.log'))) { if (Test-Path -LiteralPath $f) { Remove-Item -LiteralPath $f -Force } }
    if (Test-Path -LiteralPath $rsDir) { Remove-Item -LiteralPath $rsDir -Recurse -Force }
}

"P. set-status gates the way OUT of blocked(...)"
Reset-Fixture
$unblockText = 'powercfg PROCTHROTTLEMAX must read 99 (boost off) before this comes back.'
New-FixtureTask -Id 'T1' -Status 'blocked(armed watch - needs an occurrence)' `
    -ExtraLines @(("unblock: " + (ConvertTo-Json $unblockText -Compress)))

function Get-FixtureText { param([string]$Id = 'T1') [System.IO.File]::ReadAllText((Join-Path $fixture "$Id.md")) }
function Get-PLines { param([string]$Id = 'T1') @([regex]::Matches((Get-FixtureText $Id), '(?m)^- \d{4}-\d{2}-\d{2} \d{2}:\d{2}')) }

# The 2026-08-16 09:26 shape exactly: a bare flip out of blocked, with nothing
# said about the condition and nobody having checked it.
$r = Task-Run @('set-status', 'T1', '-Status', 'todo')
Assert 'a bare un-block FAILS' ($r.Code -ne 0)
Assert 'and says why in words' ($r.Out -match 'un-blocking needs evidence')
Assert 'and restates the unblock condition' ($r.Out -match 'PROCTHROTTLEMAX must read 99')
Assert 'and names the -SourceNote it wants' ($r.Out -match '-SourceNote')
Assert 'the file is untouched: still blocked' (
    (Get-FixtureText) -match '(?m)^status: "blocked\(armed watch - needs an occurrence\)"$')
Assert 'and nothing was journaled' (@(Get-PLines).Count -eq 0)

# With evidence it goes through, and the condition is echoed at the moment
# somebody claims it is satisfied.
$r = Task-Run @('set-status', 'T1', '-Status', 'todo', '-SourceNote', 'powercfg re-read: PROCTHROTTLEMAX is 99')
Assert 'an un-block WITH a source note exits 0' ($r.Code -eq 0)
Assert 'the status moved' ((Get-FixtureText) -match '(?m)^status: "todo"$')
Assert 'the receipt names what was checked' (
    (Get-FixtureText) -match '\(by powercfg re-read: PROCTHROTTLEMAX is 99\)')
Assert 'and the command echoed the condition being claimed' (
    $r.Out -match 'unblock condition you are claiming is satisfied' -and $r.Out -match 'PROCTHROTTLEMAX')

# The bulk hatch still opens, and is loud about it - same contract as
# -NoGuardDue: a flip made under it can be explained rather than excused.
$r = Task-Run @('set-status', 'T1', '-Status', 'blocked(re-parked)')
$before = @(Get-PLines).Count
$r = Task-Run @('set-status', 'T1', '-Status', 'todo', '-NoNote')
Assert '-NoNote gets a bulk pass through the gate' ($r.Code -eq 0)
Assert 'and says out loud that it bypassed it' ($r.Out -match 'bypassed the un-block evidence gate')
Assert 'the status still moved' ((Get-FixtureText) -match '(?m)^status: "todo"$')
Assert 'and no receipt was written' (@(Get-PLines).Count -eq $before)

# A parked task with no `unblock:` field is gated just the same - the gate is
# about the transition, not about the field being present.
New-FixtureTask -Id 'T2' -Status 'blocked(no condition recorded)'
$r = Task-Run @('set-status', 'T2', '-Status', 'todo')
Assert 'a blocked task with no unblock: is still gated' ($r.Code -ne 0)
Assert 'and the message says the condition is missing' ($r.Out -match 'records no')

# Everything that is NOT an un-block is untouched.
New-FixtureTask -Id 'T3' -Status 'todo'
$r = Task-Run @('set-status', 'T3', '-Status', 'in-progress')
Assert 'todo -> in-progress needs no source note' ($r.Code -eq 0)
$r = Task-Run @('set-status', 'T3', '-Status', 'done', '-Commit', 'abc1234')
Assert 'in-progress -> done needs no source note' ($r.Code -eq 0)
New-FixtureTask -Id 'T4' -Status 'blocked(first reason)'
$r = Task-Run @('set-status', 'T4', '-Status', 'blocked(second reason)')
Assert 'a re-park (blocked -> blocked) needs no source note' ($r.Code -eq 0)
Assert 'and still journals the transition' (
    (Get-FixtureText 'T4') -match 'status: blocked\(first reason\) -> blocked\(second reason\)')

$r = Task-Run @('validate')
Assert 'the gated fixture still validates' ($r.Code -eq 0)

# --- Q. "is this task still true?" (T404) ------------------------------------
# Runs in a THROWAWAY GIT REPO, because the whole signal is a question about
# history: a fixture task dir with no repo around it can only prove the silent
# path (which is section Q5).
'Q. staleness signal: age, moved files, and later commits that NAME the task'
$qrepo = Join-Path $env:TEMP "ghoztty-parity-stale-$PID"
$qtasks = Join-Path $qrepo 'docs\design\windows-parity-tasks'
if (Test-Path $qrepo) { Remove-Item -Recurse -Force $qrepo }
New-Item -ItemType Directory -Force $qtasks | Out-Null
New-Item -ItemType Directory -Force (Join-Path $qrepo 'src\sub') | Out-Null
New-Item -ItemType Directory -Force (Join-Path $qrepo 'scripts') | Out-Null
New-Item -ItemType Directory -Force (Join-Path $qrepo 'test') | Out-Null

function Q-Git { param([string[]]$GitArgs) & git -C $qrepo @GitArgs 2>&1 | Out-Null }
function Q-Write {
    param([string]$Rel, [string]$Text)
    $p = Join-Path $qrepo $Rel
    [System.IO.File]::WriteAllText($p, $Text, (New-Object System.Text.UTF8Encoding $false))
}
function Q-Task {
    param([string]$Id, [string]$Body)
    $lines = @('---', "id: $Id", ("title: " + (ConvertTo-Json "fixture $Id" -Compress)),
        'deps: []', 'status: "todo"', 'commits: []', 'seat: "win"', 'priority: "P2"',
        '---', '', "# $Id - fixture", '', $Body, '')
    Q-Write ("docs/design/windows-parity-tasks/$Id.md") ($lines -join "`n")
}

Q-Git @('init', '--quiet')
Q-Git @('config', 'user.email', 'seat@example.com')
Q-Git @('config', 'user.name', 'Seat Harness')
Q-Git @('config', 'commit.gpgsign', 'false')
Q-Write 'src/foo.zig' "// foo`n"
Q-Write 'src/bar.zig' "// bar`n"
Q-Write 'src/sub/deep.zig' "// deep`n"
# T1382: one script with a unique basename, two that share one.
Q-Write 'scripts/lonely-one.ps1' "# lonely`n"
Q-Write 'scripts/twin.ps1' "# twin a`n"
Q-Write 'test/twin.ps1' "# twin b`n"
Q-Git @('add', '-A'); Q-Git @('commit', '-m', 'seed', '--quiet')

# The three shapes, filed together so they share a filing date:
#   T1 names a file that later MOVES; T2 names a file nobody touches;
#   T3 names nothing at all but is NAMED by a later commit message;
#   T4 names only a DIRECTORY, which must not count (the hub-file trap).
Q-Task 'T1' 'The defect is in `src/foo.zig`, near the top.'
Q-Task 'T2' 'The defect is in `src/bar.zig`, which nobody has touched.'
Q-Task 'T3' 'A prose-only card. No code path is named here at all.'
Q-Task 'T4' 'Everything under `src/sub` is suspect.'
#   T5 is only CITED by a later commit ("known red"), T6 is named by a body
#   line that says it is already fixed (T1308: citing is not dealing with it).
Q-Task 'T5' 'A prose-only card that later commits only cite.'
Q-Task 'T6' 'A prose-only card a later commit body says is fixed.'
#   T7 names a script by BARE filename, the way prose does (T1382: T571 read
#   zero touches that way); T8 names a basename two tracked files share, which
#   must resolve to nothing; T10 names a sibling task file bare, which is the
#   tracker's own churn and must not count either.
Q-Task 'T7' 'The defect is in lonely-one.ps1, near its top.'
Q-Task 'T8' 'The defect is somewhere in twin.ps1.'
Q-Task 'T10' 'See T2.md for the background.'
Q-Git @('add', '-A'); Q-Git @('commit', '-m', 'file six fixture tasks', '--quiet')

# Backdate is not needed: the signal only requires the touching commit to be
# strictly newer than the filing one, and git timestamps to the second - so
# sleep past the boundary rather than rewriting history.
Start-Sleep -Seconds 2
Q-Write 'src/foo.zig' "// foo, fixed`n"
Q-Write 'scripts/lonely-one.ps1' "# lonely, rewritten`n"
Q-Write 'scripts/twin.ps1' "# twin a, rewritten`n"
Q-Write 'test/twin.ps1' "# twin b, rewritten`n"
Q-Write 'docs/design/windows-parity-tasks/T2.md' ([System.IO.File]::ReadAllText((Join-Path $qtasks 'T2.md')) + "`nA progress note.`n")
Q-Git @('add', '-A')
Q-Git @('commit', '-m', 'repair the foo path while here (T3)', '--quiet')
Q-Git @('commit', '--allow-empty', '--quiet', '-m', 'chore(tracker): T9 filed',
    '-m', ("Guards excused:`n- drag-perf is red (known T5 line), already tracked; T9 is closed as a duplicate of T5.`n" +
        "- a duplicate of T5 and is closed as skipped; a copy of T5 I filed, T9, is closed.`n" +
        "- T6 was already fixed by abc1234."))

$r = Task-Run -CmdArgs @('next') -Dir $qtasks
# Two matches rather than one long one: Out-String wraps at the host width, so
# a regex spanning 80 columns fails on a narrow console and nowhere else.
Assert 'Q1 next names the date the task was filed' ($r.Out -match 'filed \d{4}-\d\d-\d\d \(\d+d ago\)')
Assert 'Q1a ...and counts the commits that moved the files it names' ($r.Out -match '1 commit\(s\) since touched')
if ($r.Out -notmatch '1 commit\(s\) since touched') { "      (Q1a saw: " + ($r.Out -replace "`r?`n", ' / ') + ')' }
# The count is the point of Q1a, and getting it wrong is silent: git timestamps
# to the second and `--since` is inclusive, so before the strict re-check in
# Get-TouchingCommits the SEED commit (same second as the filing one, because
# this fixture builds its history in a burst) was reported as news about T1.
Assert 'Q1b ...and says to check the defect still reproduces before building' (
    $r.Out -match 'CHECK FIRST')

$r = Task-Run -CmdArgs @('stale-scan', '-Top', '10') -Dir $qtasks
Assert 'Q2 stale-scan reports the task whose file moved' ($r.Out -match 'T1\s+P2\s+age=\s*\d+d\s+named=\s*0\s+cited=\s*0\s+touched=\s*1')
Assert 'Q3 ...and ranks the task a later commit NAMED above it' (
    $r.Out -match 'T3\s+P2\s+age=\s*\d+d\s+named=\s*1' -and
    $r.Out.IndexOf('T3 ') -lt $r.Out.IndexOf('T1 '))
Assert 'Q3b ...naming the commit that mentioned it' ($r.Out -match 'named by \w+ \d{4}-\d\d-\d\d repair the foo path')
Assert 'Q3c a task a commit only CITES ("known red") is cited=1, not named' (
    $r.Out -match '(?m)^T5\s+P2\s+age=\s*\d+d\s+named=\s*0\s+cited=\s*1')
Assert 'Q3d ...and does not rank above a task a commit named' (
    $r.Out.IndexOf('T5 ') -gt $r.Out.IndexOf('T3 '))
Assert 'Q3e a body line saying the task is already fixed counts as NAMED' (
    $r.Out -match '(?m)^T6\s+P2\s+age=\s*\d+d\s+named=\s*1')
Assert 'Q4 a task whose files nobody touched is not listed' ($r.Out -notmatch '(?m)^T2\s')
# The trap that made the first cut of this report useless: ranked by raw hit
# count, seventeen tasks naming `test\win32` sat at the top with 300+ touches
# each, which measures how busy the repo is and says nothing about any task.
Assert 'Q4b a task naming only a DIRECTORY is not listed (the hub-file trap)' ($r.Out -notmatch '(?m)^T4\s')
# T1382. Red before the fix: the bare name matched no pattern, so T7 was
# "touched=0" and left off the report exactly like T2.
Assert 'Q6 a task naming a script by BARE filename counts the commit that rewrote it' (
    $r.Out -match '(?m)^T7\s+P2\s+age=\s*\d+d\s+named=\s*0\s+cited=\s*0\s+touched=\s*1')
Assert 'Q6b a basename two tracked files share resolves to nothing (silent, not a guess)' ($r.Out -notmatch '(?m)^T8\s')
Assert 'Q6c a bare sibling TASK file is the tracker''s own churn and does not count' ($r.Out -notmatch '(?m)^T10\s')
Assert 'Q4c the header says the report is a prompt, not a verdict' ($r.Out -match 'PROMPT TO VERIFY')

# Outside a repo there is no history to ask, and the answer is that sentence -
# not this repo's history reported against somebody's fixture.
$r = Task-Run -CmdArgs @('stale-scan') -Dir $fixture
Assert 'Q5 stale-scan outside a git repo says so and exits nonzero' (
    $r.Code -ne 0 -and $r.Out -match 'not inside a git repository')
Reset-Fixture
New-FixtureTask -Id 'T1'
$r = Task-Run -CmdArgs @('next') -Dir $fixture
Assert 'Q5b ...and next still hands out the task, silent about staleness rather than guessing' (
    $r.Out -match 'NEXT: T1' -and $r.Out -notmatch 'CHECK FIRST' -and $r.Out -notmatch 'filed \d{4}')

if (Test-Path $qrepo) { Remove-Item -Recurse -Force $qrepo -ErrorAction SilentlyContinue }

# --- Q7. a card that names only an IDENTIFIER (T2236) ---------------------------
# T1337 named `diffNavOverflow` and the directory src/apprt/win32, and nothing
# else; `next` said "0 commit(s) since touched its files" while a commit 13
# days later had added the handler. The fixture is that card: an identifier a
# later commit adds, under the one directory the card names. Two decoys must
# NOT count: a commit spelling the identifier OUTSIDE that directory, and a
# commit to the tracker's own docs.
'Q7. CHECK FIRST names the commit that added an identifier the card names'
$q7 = Join-Path $env:TEMP "ghoztty-parity-ident-$PID"
$qrepo = $q7
$qtasks = Join-Path $q7 'docs\design\windows-parity-tasks'
if (Test-Path $q7) { Remove-Item -Recurse -Force $q7 }
New-Item -ItemType Directory -Force $qtasks | Out-Null
New-Item -ItemType Directory -Force (Join-Path $q7 'src\apprt\win32') | Out-Null
New-Item -ItemType Directory -Force (Join-Path $q7 'test') | Out-Null
Q-Git @('init', '--quiet')
Q-Git @('config', 'user.email', 'seat@example.com')
Q-Git @('config', 'user.name', 'Seat Harness')
Q-Git @('config', 'commit.gpgsign', 'false')
Q-Write 'src/apprt/win32/viewer.zig' "// viewer`n"
Q-Write 'test/other.ps1' "# other`n"
Q-Git @('add', '-A'); Q-Git @('commit', '-m', 'seed', '--quiet')
Q-Task 'T1' 'diff.js posts `diffNavOverflow` at the end of a file; nothing under src/apprt/win32 handles that message.'
Q-Task 'T2' 'The bridge never answers `quietUnusedSignal`, and nothing handles it; see `viewer_bridge` too.'
# viewer_bridge is a tracked file's STEM - a module name the file signal owns -
# so the commit that only rewrites viewer_bridge.zig's import must not count.
Q-Write 'src/apprt/win32/viewer_bridge.zig' "// bridge`n"
Q-Git @('add', '-A'); Q-Git @('commit', '-m', 'file two fixture tasks', '--quiet')
# settle: git timestamps to the second, so the fix must land a full second after the filing commit; there is no event to wait on
Start-Sleep -Seconds 2
Q-Write 'test/other.ps1' "# other: diffNavOverflow quietUnusedSignal`n"
Q-Git @('add', '-A'); Q-Git @('commit', '-m', 'a test elsewhere spells the names', '--quiet')
Q-Write 'test/imports.ps1' "# imports viewer_bridge`n"
Q-Git @('add', '-A'); Q-Git @('commit', '-m', 'an import shuffle', '--quiet')
Q-Write 'docs/design/windows-parity-tasks/T2.md' ([System.IO.File]::ReadAllText((Join-Path $qtasks 'T2.md')) + "`nquietUnusedSignal again.`n")
Q-Git @('add', '-A'); Q-Git @('commit', '-m', 'chore(tracker): note on T2', '--quiet')
Q-Write 'src/apprt/win32/viewer.zig' "// viewer`nfn onMessage() void { _ = `"diffNavOverflow`"; }`n"
Q-Git @('add', '-A'); Q-Git @('commit', '-m', 'the viewer walks into the next file', '--quiet')

$r = Task-Run -CmdArgs @('next') -Dir $qtasks
Assert 'Q7 next on an identifier-only card counts the commit that added the identifier' (
    $r.Out -match 'NEXT: T1' -and $r.Out -match '1 commit\(s\) since touched')
if ($r.Out -notmatch '1 commit\(s\) since touched') { "      (Q7 saw: " + ($r.Out -replace "`r?`n", ' / ') + ')' }
Assert 'Q7a ...names that commit, and only that one (the out-of-scope test is a decoy)' (
    $r.Out -match 'the viewer walks into the next file' -and $r.Out -notmatch 'a test elsewhere')
Assert 'Q7b ...says which identifier, and says CHECK FIRST' (
    $r.Out -match 'identifier the card names: diffNavOverflow' -and $r.Out -match 'CHECK FIRST')
# T2 names no directory, so its scope is every code root: the test commit DOES
# count for it, and the tracker note does not. Close T1 to reach it.
$t1 = Join-Path $qtasks 'T1.md'
[System.IO.File]::WriteAllText($t1, ([System.IO.File]::ReadAllText($t1) -replace 'status: "todo"', 'status: "done"'), (New-Object System.Text.UTF8Encoding $false))
$r = Task-Run -CmdArgs @('next') -Dir $qtasks
Assert 'Q7c with no directory named the search covers the code roots, never the tracker docs' (
    $r.Out -match 'NEXT: T2' -and $r.Out -match '1 commit\(s\) since touched' -and
    $r.Out -match 'a test elsewhere' -and $r.Out -notmatch 'note on T2')
Assert 'Q7d a token that is a tracked file''s stem is the file signal''s, not a pickaxe hit' (
    $r.Out -notmatch 'an import shuffle' -and $r.Out -notmatch 'names: [^\r\n]*viewer_bridge')
if ($r.Out -notmatch 'a test elsewhere' -or $r.Out -match 'an import shuffle') { "      (Q7c/d saw: " + ($r.Out -replace "`r?`n", ' / ') + ')' }
if (Test-Path $q7) { Remove-Item -Recurse -Force $q7 -ErrorAction SilentlyContinue }

# --- R. set-tags on an already-filed task (T503) -----------------------------
# Tags arrived on `new` alone, so a task filed before them could only be
# categorised by hand-editing frontmatter - which is why the backlog carried
# none and the dashboard's category filter could not see those tasks at all.
""
"R. set-tags backfills a category onto a task that already exists"
Reset-Fixture
# Deliberately a PRE-TAG file: no tags: line anywhere, which is the shape the
# whole backfill had to handle.
New-FixtureTask -Id 'T1' -PriorityLine 'priority: "P2"'
New-FixtureTask -Id 'T2' -PriorityLine 'priority: "P2"' -ExtraLines @('tags: ["docs"]')
# A file from before priorities existed either: the insert has to fall back
# through seat: to status: rather than dropping the field on the floor.
New-FixtureTask -Id 'T3'

$r = Task-Run -CmdArgs @('set-tags', 'T1', '-Tags', 'fix,polish')
$t1 = Get-FixtureText 'T1'
Assert 'R1 set-tags writes the field onto a file that had none' ($t1 -match '(?m)^tags: \["fix", "polish"\]$')
Assert 'R1b ...directly under priority:, where new puts it' ($t1 -match '(?m)^priority: "P2"\r?\ntags: ')
Assert 'R1c ...and names what changed, not only what it became' ($r.Out -match 'T1 -> tags fix,polish \(was none\)')

# Replace is the default, because a correction has to be able to REMOVE a tag.
$r = Task-Run -CmdArgs @('set-tags', 'T2', '-Tags', 'perf')
Assert 'R2 without -Add the new set replaces the old one' ((Get-FixtureText 'T2') -match '(?m)^tags: \["perf"\]$')
Assert 'R2b ...reporting the tags it dropped' ($r.Out -match '\(was docs\)')

$r = Task-Run -CmdArgs @('set-tags', 'T2', '-Tags', 'docs,perf', '-Add')
Assert 'R3 -Add unions instead, and does not duplicate one already there' (
    (Get-FixtureText 'T2') -match '(?m)^tags: \["perf", "docs"\]$')

$r = Task-Run -CmdArgs @('set-tags', 'T3', '-Tags', 'infra')
Assert 'R4 a pre-priority file still gets the field (falls back past priority:)' (
    (Get-FixtureText 'T3') -match '(?m)^tags: \["infra"\]$')

# The vocabulary is closed on this verb for the same reason it is on `new`:
# one idea spelled three ways is a filter that silently misses tasks.
$before = Get-FixtureText 'T1'
$r = Task-Run -CmdArgs @('set-tags', 'T1', '-Tags', 'bugfix')
Assert 'R5 an out-of-vocabulary tag is refused' ($r.Code -ne 0 -and $r.Out -match "Unknown tag 'bugfix'")
Assert 'R5b ...and the file is left untouched' ((Get-FixtureText 'T1') -eq $before)

$r = Task-Run -CmdArgs @('set-tags', 'T1')
Assert 'R6 set-tags with no -Tags is refused rather than blanking the field' (
    $r.Code -ne 0 -and $r.Out -match 'set-tags requires -Tags')
Assert 'R6b ...and the file is still untouched' ((Get-FixtureText 'T1') -eq $before)

# The backfill's own closing condition, asked of the REAL tracker: every open
# task carries at least one category, so the dashboard's tag filter covers the
# whole live queue rather than only what was filed after T502.
$untagged = @()
foreach ($f in (Get-ChildItem -LiteralPath $realDir -Filter 'T*.md')) {
    $head = Get-Content -LiteralPath $f.FullName -TotalCount 20 -Encoding UTF8
    $st = ($head | Select-String '^status:\s*"?([^"]*)"?')
    if (-not $st) { continue }
    if ($st.Matches.Groups[1].Value -notmatch '^(todo|in-progress|blocked)') { continue }
    if (($head | Select-String '^tags:\s*\[.+\]').Count -eq 0) { $untagged += $f.BaseName }
}
Assert "R7 every OPEN task in the real tracker carries a category ($($untagged.Count) without)" (
    $untagged.Count -eq 0)
if ($untagged.Count) { "      untagged: " + (($untagged | Select-Object -First 12) -join ', ') }

Reset-Fixture

# --- S. filing a duplicate says so (T651) ------------------------------------
'S. new warns when an existing task already describes this defect (T651)'
Reset-Fixture

# The real incident, reduced: the T400 stale-debounce flake filed three times
# in two days, plus a backlog of unrelated titles that shares only the common
# words every task here uses (viewer, pane, windows, test, lane).
New-FixtureTask -Id 'T1' -Title "The T400 stale-debounce viewer test compares two cache-dependent fetch counts and flakes"
New-FixtureTask -Id 'T2' -Title "The tab strip loses its close button when the window is narrow"
New-FixtureTask -Id 'T3' -Title "Session restore reopens remote panes in the wrong order"
New-FixtureTask -Id 'T4' -Title "The machine chooser has no keyboard focus ring"
New-FixtureTask -Id 'T5' -Title "Viewer pane markdown headings do not wrap in a narrow pane"
New-FixtureTask -Id 'T6' -Title "test\win32\ipc-p2.ps1 leaks an agent process on the way out"

# S1/S2: the duplicate is named, and the file is STILL created - the check
# warns, it never blocks (goal 2). A refusal would lose a mid-turn filing,
# which is strictly worse than a duplicate.
$r = Task-Run @('new', '-Title', "T400's stale-debounce fetch count is intermittent in the win32 lane")
Assert 'S1 a near-duplicate title names the existing task' ($r.Out -match 'SIMILAR:' -and $r.Out -match '(?m)^\s+T1\s')
Assert 'S2 and the task is filed anyway, with a fresh id' ($r.Out -match 'created T7' -and (Test-Path (Join-Path $fixture 'T7.md')))

# S3: the shared tokens are the DISTINCTIVE ones, which is the whole reason
# this is idf-weighted rather than raw overlap.
Assert 'S3 the warning names what matched' ($r.Out -match 'match 0\.\d+ on: .*debounce')

# S4: a title sharing only common words with the backlog is silent. Raw token
# overlap would fire here - `viewer`, `pane`, `test` and `window` are in half
# the tracker - and a check that fires constantly is a check nobody reads.
$r = Task-Run @('new', '-Title', 'The window menu has no accelerator for the settings item')
Assert 'S4 an unrelated title warns about nothing' ($r.Out -notmatch 'SIMILAR:')
Assert 'S4b and is filed normally' ($r.Out -match 'created T8')

# S5: the question can be asked WITHOUT filing, which is what a turn wants
# before it writes a title - and what makes the heuristic testable.
$r = Task-Run @('similar', '-Title', 'the stale-debounce fetch count flakes')
Assert 'S5 similar reports without creating a file' (
    $r.Out -match 'SIMILAR:' -and $r.Out -match '(?m)^\s+T1\s' -and -not (Test-Path (Join-Path $fixture 'T9.md')))

# A title nothing in the fixture shares a distinctive word with - note it must
# also differ from what S1/S4 just FILED, since those are in the corpus now.
$r = Task-Run @('similar', '-Title', 'The find bar highlights the wrong occurrence after scrolling')
Assert 'S6 similar says so plainly when nothing matches' ($r.Out -match 'NO SIMILAR')

# S7: the status travels with the id. "T1 [skipped(duplicate of ...)]" reads as
# "already known and already handled"; the bare id reads as work to redo.
New-FixtureTask -Id 'T20' -Status 'skipped(duplicate of T1)' -Title "the t400 stale-debounce test calibrates on a cold cache and flakes"
$r = Task-Run @('similar', '-Title', 'the t400 stale-debounce test calibrates on a cold cache and flakes')
Assert 'S7 a match carries its status' ($r.Out -match 'T20.*\[skipped\(duplicate of T1\)\]')

# S8: an explicit near-twin can opt out of the noise (a split's children, a
# mac/win pair) - and opting out never changes whether the file is written.
$r = Task-Run @('new', '-Title', "T400's stale-debounce fetch count is intermittent in the win32 lane", '-NoSimilarCheck')
Assert 'S8 -NoSimilarCheck suppresses the warning, files anyway' (
    $r.Out -notmatch 'SIMILAR:' -and $r.Out -match 'created T')

# S9: the threshold is a knob the harness can probe on both sides, so the
# heuristic cannot silently rot into "always quiet" or "always loud".
$r = Task-Run @('similar', '-Title', 'the window menu has no accelerator', '-MinScore', '0.01', '-Top', '3')
Assert 'S9 a low threshold does find weak matches' ($r.Out -match 'SIMILAR:')

Reset-Fixture

# S10: against the REAL tracker, a title copied from an existing task finds
# that task. This is the end-to-end shape - 1400+ real titles, real idf - and
# it is what a turn about to file a duplicate would actually see.
$sample = 'parity-tasks.ps1 new should warn when a similar task already exists'
$r = Task-Run @('similar', '-Title', $sample) -Dir $realDir
Assert 'S10 the real tracker finds its own T651' ($r.Out -match '(?m)^\s+T651\s')

# S11-S16 (T1454): the backlog-wide question. `new` only holds the line on
# fresh intake; the duplicates already in the queue (T1453: one defect filed
# eight times) need `similar -All`, which clusters every OPEN task against
# every other. The fixture is the T1453 shape at small scale: a three-way
# duplicate, a two-way one, unrelated titles that share only common words, a
# CLOSED twin that must not be clustered, and a mac/win pair that must not be.
Reset-Fixture
New-FixtureTask -Id 'T1' -Title "overlay-zorder section B is red: the topmost injection no longer takes on the banner overlay"
New-FixtureTask -Id 'T2' -Title "The tab strip loses its close button when the window is narrow"
New-FixtureTask -Id 'T3' -Title "overlay-zorder B red: the topmost injection no longer takes"
New-FixtureTask -Id 'T4' -Title "The machine chooser has no keyboard focus ring"
New-FixtureTask -Id 'T5' -Title "activity-monitor-remote fails beside other scripts and passes alone"
New-FixtureTask -Id 'T6' -Title "overlay-zorder section B: topmost injection never takes on the overlay"
New-FixtureTask -Id 'T7' -Title "activity-monitor-remote is parallel-sensitive: fails beside other scripts, passes alone"
New-FixtureTask -Id 'T8' -Title "Session restore reopens remote panes in the wrong order"
New-FixtureTask -Id 'T9' -Status 'done' -Title "The tab strip loses its close button when the window is narrow (again)"
New-FixtureTask -Id 'T10' -SeatLine 'seat: "mac"' -Title "Mac: tunnelled viewer origin chip and title suffix"
New-FixtureTask -Id 'T11' -Title "Tunnelled viewer origin chip and title suffix (Windows)"
New-FixtureTask -Id 'T12' -Title "The find bar highlights the wrong occurrence after scrolling"

$r = Task-Run @('similar', '-All')
$c1 = [regex]::Match($r.Out, '(?s)cluster 1:.*?(?=cluster 2:|\z)').Value
$c2 = [regex]::Match($r.Out, '(?s)cluster 2:.*?(?=cluster 3:|\z)').Value
Assert 'S11 similar -All reports clusters among the open tasks' (
    $r.Code -eq 0 -and $r.Out -match 'SIMILAR CLUSTERS: 2 cluster\(s\) covering 5 of 11 open')
# Biggest first: the three-way overlay-zorder duplicate leads, the pair follows.
Assert 'S12 the biggest cluster is listed first, with all of its members' (
    $c1 -match 'cluster 1: 3 task' -and $c1 -match '(?m)^\s+T1\s' -and $c1 -match '(?m)^\s+T3\s' -and $c1 -match '(?m)^\s+T6\s')
Assert 'S13 the second cluster is the activity-monitor pair, with its evidence' (
    $c2 -match 'cluster 2: 2 task' -and $c2 -match 'T5 ~ T7\s+0\.\d+ on: .*activity')
# A closed twin is history, not backlog; a mac/win pair is the symmetry rule.
Assert 'S14 a closed task is never clustered' ($r.Out -notmatch '(?m)^\s+T9\s' -and $r.Out -notmatch '(?m)^\s+T2\s')
Assert 'S15 a mac/win pair is never clustered' ($r.Out -notmatch '(?m)^\s+T1[01]\s')
# Negative side: a threshold above every pair reports nothing - so the green
# above is a measurement, not a printer that always prints clusters.
$r = Task-Run @('similar', '-All', '-MinScore', '0.999')
Assert 'S16 a threshold no pair clears reports NO SIMILAR CLUSTERS' ($r.Out -match 'NO SIMILAR CLUSTERS: none of the 11 open')
$r = Task-Run @('similar', '-All', '-Top', '1')
Assert 'S16b -Top caps the clusters printed and says how many were held back' (
    $r.Out -match 'cluster 1:' -and $r.Out -notmatch 'cluster 2:' -and $r.Out -match '1 more cluster')

Reset-Fixture

# --- T. every field a task file carries is in the README table (T1049) -------
'T. the README field table lists every frontmatter field in use (T1049)'

# The README's field table is the one place that says what a task file may
# contain. `unblock:` and `user-report:` (plus three dashboard-only fields) were
# read by code and written into files for weeks without a row, so a hand-written
# file had nowhere to look them up. This compares the table against the keys the
# files actually carry. A row whose text starts "Retired" is documented as
# do-not-write, so a file carrying it is a finding too.
function Get-FieldTableGaps {
    param([string]$ReadmePath, [string]$Dir)
    $rows = @{}
    foreach ($line in [System.IO.File]::ReadAllLines($ReadmePath)) {
        if ($line -notmatch '^\| `([a-z][a-z0-9-]*)` \| (.*)$') { continue }
        # Capture before testing the text: a second -match overwrites $Matches.
        $key = $Matches[1]; $text = $Matches[2]
        $rows[$key] = ($text -match '^Retired')
    }
    $gaps = @()
    foreach ($f in Get-ChildItem -Path $Dir -Filter 'T*.md') {
        $lines = [System.IO.File]::ReadAllLines($f.FullName)
        if ($lines.Count -eq 0 -or $lines[0] -ne '---') { continue }
        for ($i = 1; $i -lt $lines.Count -and $lines[$i] -ne '---'; $i++) {
            if ($lines[$i] -notmatch '^([a-z][a-z0-9_-]*):') { continue }
            $key = $Matches[1]
            if (-not $rows.ContainsKey($key)) { $gaps += "undocumented $key ($($f.BaseName))" }
            elseif ($rows[$key]) { $gaps += "retired $key ($($f.BaseName))" }
        }
    }
    return $gaps
}

$realReadme = Join-Path $realDir 'README.md'

# T1/T2: the check can go red. A fixture with an invented field and a retired
# one, measured against the real table, must name both - otherwise T3's green
# says nothing.
Reset-Fixture
New-FixtureTask -Id 'T1' -ExtraLines @('invented-field: "x"')
New-FixtureTask -Id 'T2' -ExtraLines @('phase: "A"')
New-FixtureTask -Id 'T3' -PriorityLine 'priority: "P2"' -ExtraLines @('unblock: "a crash recurs"', 'user-report: true')
$gaps = @(Get-FieldTableGaps -ReadmePath $realReadme -Dir $fixture)
Assert 'T1 an invented field is named as undocumented' (@($gaps) -contains 'undocumented invented-field (T1)')
Assert 'T2 a retired field is named as retired' (@($gaps) -contains 'retired phase (T2)')
Assert 'T2b documented fields raise nothing' (@($gaps).Count -eq 2)

# T3: the real tracker. Every key in every task file has a row.
$gaps = @(Get-FieldTableGaps -ReadmePath $realReadme -Dir $realDir)
Assert 'T3 every field in the real tracker is in the README table' (@($gaps).Count -eq 0)
if (@($gaps).Count) { $gaps | Select-Object -First 10 | ForEach-Object { "    $_" } }
Reset-Fixture

# --- U. a failed `new` leaves no corpse (T1053) ------------------------------
""
"U. a failed new leaves no task file behind, and validate names an empty one (T1053)"

# U1/U2: the full-disk shape - the write fails after some bytes are down.
# Before T1053 `new` created T<n>.md empty and then wrote into it, so this left
# a zero-byte file holding the id.
New-FixtureTask -Id 'T1'
$env:GHOZTTY_TASKS_FAULT = 'write'
$r = Task-Run @('new', '-Title', 'a write that fails', '-NoSimilarCheck')
Remove-Item Env:\GHOZTTY_TASKS_FAULT
Assert 'U1 a failed write exits non-zero' ($r.Code -ne 0)
Assert 'U1b and says which id it burned and that nothing was filed' ($r.Out -match 'NOT FILED: writing T2 failed' -and $r.Out -match 'Nothing was filed')
Assert 'U2 no T2.md is left behind' (-not (Test-Path (Join-Path $fixture 'T2.md')))
Assert 'U2b nor a temp file' (@(Get-ChildItem -Path $fixture -Force -Filter '.new-*').Count -eq 0)
$r = Task-Run @('validate')
Assert 'U2c the tracker still validates after the failure' ($r.Code -eq 0)

# U3: a directory that refuses new files (a deny ACE on add-file).
$ro = Join-Path $fixture 'ro'
New-Item -ItemType Directory -Force $ro | Out-Null
New-FixtureTask -Id 'T1'
Copy-Item (Join-Path $fixture 'T1.md') $ro
$who = [System.Security.Principal.WindowsIdentity]::GetCurrent().Name
& icacls $ro /deny "${who}:(WD)" 2>&1 | Out-Null
$r = Task-Run @('new', '-Title', 'into a read-only dir', '-NoSimilarCheck') $ro
& icacls $ro /remove:d $who 2>&1 | Out-Null
Assert 'U3 a refusing directory exits non-zero and says NOT FILED' ($r.Code -ne 0 -and $r.Out -match 'NOT FILED')
Assert 'U3b and leaves nothing behind' (@(Get-ChildItem -Path $ro -Force).Count -eq 1)

# U4: validate names an empty task file for what it is, and passes once it goes.
[System.IO.File]::WriteAllBytes((Join-Path $fixture 'T7.md'), [byte[]]@())
$r = Task-Run @('validate')
Assert 'U4 a zero-byte task file fails validate' ($r.Code -eq 1)
Assert 'U4b named as a failed new, not as bad frontmatter' ($r.Out -match "EMPTY TASK FILE: T7\.md is empty - a failed 'new'" -and $r.Out -notmatch 'BAD FRONTMATTER: T7')
Remove-Item (Join-Path $fixture 'T7.md') -Force
$r = Task-Run @('validate')
Assert 'U4c and passes once it is removed' ($r.Code -eq 0)

# U5: the rename is still an atomic claim - concurrent callers never share an id.
$jobs = 1..4 | ForEach-Object {
    $i = $_
    Start-Job -ScriptBlock {
        param($s, $d, $i)
        & powershell -NoProfile -File $s new -Title "concurrent $i" -Summary "fixture summary" -NoSimilarCheck -TaskDir $d 2>&1 | ForEach-Object { $_.ToString() } | Out-String
    } -ArgumentList $taskScript, $fixture, $i
}
$outs = @($jobs | Wait-Job -Timeout 120 | Receive-Job)
$jobs | Remove-Job -Force
$ids = @($outs | ForEach-Object { [regex]::Matches($_, 'created (T\d+)') | ForEach-Object { $_.Groups[1].Value } })
Assert 'U5 four concurrent news all filed' ($ids.Count -eq 4)
Assert 'U5b with four distinct ids' (@($ids | Sort-Object -Unique).Count -eq 4)
$r = Task-Run @('validate')
Assert 'U5c and the result validates' ($r.Code -eq 0)
Reset-Fixture

# --- V. an edit to a task file is all-or-nothing (T2521) ---------------------
""
"V. an edit that dies part way leaves the task file whole (T2521)"

# On 2026-10-30 a `guard-ack` killed mid-write (its caller's pipeline stopped
# early) left T2380.md at 0 bytes: WriteAllText truncates before it writes.
New-FixtureTask -Id 'T1'
$before = [System.IO.File]::ReadAllText((Join-Path $fixture 'T1.md'))
$r = Task-Run @('note', 'T1', '-Text', 'v1 entry')
$after = [System.IO.File]::ReadAllText((Join-Path $fixture 'T1.md'))
Assert 'V1 a note lands in the task file' ($r.Code -eq 0 -and $after.Contains('v1 entry') -and $after.StartsWith($before.Substring(0, 20)))
Assert 'V2 and leaves no temp file beside it' (@(Get-ChildItem $fixture -Filter '*.tmp').Count -eq 0)

$env:GHOZTTY_TASKS_FAULT = 'edit'
$r = Task-Run @('note', 'T1', '-Text', 'v3 entry')
Remove-Item Env:\GHOZTTY_TASKS_FAULT
$faulted = [System.IO.File]::ReadAllText((Join-Path $fixture 'T1.md'))
Assert 'V3 the injected fault really failed the edit (negative control)' ($r.Code -ne 0)
Assert 'V4 a failed edit leaves the previous file byte for byte' ($faulted -ceq $after)
Assert 'V5 and cleans up its temp file' (@(Get-ChildItem $fixture -Filter '*.tmp').Count -eq 0)

# T2720. A writer KILLED between the temp write and the swap runs no
# `finally`, and on 2026-11-04 its leftover T2691.md.44368.tmp was committed.
# The planted pids (3999999, 3999998) are above anything Windows hands out on
# this box, so they stand for writers that are gone.
$deadTmp = Join-Path $fixture 'T1.md.3999999.tmp'
[System.IO.File]::WriteAllText($deadTmp, 'leftover')
(Get-Item $deadTmp).LastWriteTime = (Get-Date).AddMinutes(-10)
$r = Task-Run @('validate')
Assert 'V6 validate FAILS on a stale STRAY TASK-FOLDER FILE (a killed writer''s temp)' ($r.Code -ne 0 -and $r.Out -match 'STRAY TASK-FOLDER FILE: T1\.md\.3999999\.tmp')
$liveTmp = Join-Path $fixture ('T1.md.{0}.tmp' -f $PID)
[System.IO.File]::WriteAllText($liveTmp, 'mid-write')
(Get-Item $liveTmp).LastWriteTime = (Get-Date).AddMinutes(-10)
$r = Task-Run @('note', 'T1', '-Text', 'v7 entry')
Assert 'V7 the next write to that task sweeps the dead writer''s temp' ($r.Code -eq 0 -and -not (Test-Path -LiteralPath $deadTmp))
Assert 'V8 and leaves a LIVE writer''s temp alone (negative control)' (Test-Path -LiteralPath $liveTmp)
Remove-Item -LiteralPath $liveTmp -Force
$freshTmp = Join-Path $fixture 'T1.md.3999998.tmp'
[System.IO.File]::WriteAllText($freshTmp, 'in flight')
$r = Task-Run @('validate')
Assert 'V9 a seconds-old temp is named STRAY TASK-FOLDER FILE (in flight) and does not fail validate' ($r.Code -eq 0 -and $r.Out -match 'STRAY TASK-FOLDER FILE \(in flight\): T1\.md\.3999998\.tmp')
Remove-Item -LiteralPath $freshTmp -Force
foreach ($ok in 'README.md', '.gitignore', 'T89d1.md') {
    if ($ok -eq 'T89d1.md') { New-FixtureTask -Id 'T89d1' } else { [System.IO.File]::WriteAllText((Join-Path $fixture $ok), 'x') }
    (Get-Item -Force (Join-Path $fixture $ok)).LastWriteTime = (Get-Date).AddMinutes(-10)
}
$r = Task-Run @('validate')
Assert 'V10 README.md, .gitignore and a split id (T89d1.md) are not stray (positive control)' ($r.Code -eq 0 -and $r.Out -notmatch 'STRAY TASK-FOLDER FILE')
$gi = Join-Path $realDir '.gitignore'
Assert 'V11 the real task folder gitignores *.tmp, so a pathspec commit cannot carry one' ((Test-Path -LiteralPath $gi) -and ((Get-Content -LiteralPath $gi) -contains '*.tmp'))
Reset-Fixture

# --- W. a card's quoted evidence is re-checked (T1474) -----------------------
# T676 found three of seven swept cards right about the defect and wrong about
# its size: a quoted `file:line` that had moved, "the one other file" that was
# one of three, "roughly twenty sites" that was 55. Like Q this needs a real
# history, because the question is "do the lines read now what they read when
# the card quoted them?".
""
'W. card rot: moved/changed line refs, area-wide counts, PAST END'
$wrepo = Join-Path $env:TEMP "ghoztty-parity-rot-$PID"
$qrepo = $wrepo   # the Q-* helpers write into $qrepo
$wtasks = Join-Path $wrepo 'docs\design\windows-parity-tasks'
if (Test-Path $wrepo) { Remove-Item -Recurse -Force $wrepo }
New-Item -ItemType Directory -Force $wtasks | Out-Null
New-Item -ItemType Directory -Force (Join-Path $wrepo 'src') | Out-Null
New-Item -ItemType Directory -Force (Join-Path $wrepo 'test\area') | Out-Null
Q-Git @('init', '--quiet')
Q-Git @('config', 'user.email', 'seat@example.com')
Q-Git @('config', 'user.name', 'Seat Harness')
Q-Git @('config', 'commit.gpgsign', 'false')
$long = (1..30 | ForEach-Object { "const line_$_ = $_;" }) -join "`n"
Q-Write 'src/long.zig' ($long + "`n")
Q-Write 'src/other.zig' "// other`nconst stays = 1;`n"
Q-Write 'test/area/a.ps1' "# a`n"
Q-Git @('add', '-A'); Q-Git @('commit', '-m', 'seed', '--quiet')
# T1 quotes lines that will MOVE; T2 a line that will be REWRITTEN; T3 a line
# nobody touches; T4 counts across a DIRECTORY that will grow; T5 makes the
# same claim about one FILE (the line check's job, not this one); T6 is prose
# ("the only thing"), not a count; T7 is the negative control - a deliberately
# false reference past the end of the file, flagged with no history at all.
Q-Task 'T1' 'The defect is at `src/long.zig:10-11`.'
Q-Task 'T2' 'The bad constant is `src/long.zig:20`.'
Q-Task 'T3' 'The other site is `src/other.zig:2`.'
Q-Task 'T4' 'This is the only remaining instance under `test/area`, so it is one line.'
Q-Task 'T5' 'This is the only remaining instance in `src/other.zig`.'
Q-Task 'T6' 'It is the only thing that matters under `test/area` today.'
Q-Task 'T7' 'See `src/long.zig:900` for the defect.'
Q-Git @('add', '-A'); Q-Git @('commit', '-m', 'file rot fixture tasks', '--quiet')
$wFiled = (& git -C $wrepo rev-parse HEAD).Trim()
Start-Sleep -Seconds 2   # `next` counts touches strictly after the filing second (Q's rule)
$moved = @('// a', '// b', '// c', '// d', '// e') + @(1..30 | ForEach-Object {
        if ($_ -eq 20) { 'const line_20 = 2000; // rewritten' } else { "const line_$_ = $_;" } })
Q-Write 'src/long.zig' (($moved -join "`n") + "`n")
Q-Write 'test/area/b.ps1' "# b, a second instance`n"
Q-Git @('add', '-A'); Q-Git @('commit', '-m', 'move the code under the cards', '--quiet')

$r = Task-Run -CmdArgs @('rot-scan') -Dir $wtasks
Assert 'W1 a quoted line range that moved is MOVED, with where it went' (
    $r.Out -match '(?m)^\s+MOVED src/long\.zig:10-11 - .*now at :15-16')
Assert 'W2 a quoted line whose text is gone is CHANGED' ($r.Out -match '(?m)^\s+CHANGED src/long\.zig:20 ')
Assert 'W3 a quoted line nobody touched is not listed' ($r.Out -notmatch '(?m)^T3\s')
Assert 'W4 a count/uniqueness claim over a directory that grew is a CLAIM' (
    $r.Out -match '(?m)^T4\s+rot=1' -and $r.Out -match 'CLAIM "the only remaining instance" - .*about test/area; 1 commit')
Assert 'W5 the same claim about one named FILE is not (the line check owns files)' ($r.Out -notmatch '(?m)^T5\s')
Assert 'W6 "the only thing" is prose, not a count' ($r.Out -notmatch '(?m)^T6\s')
Assert 'W7 negative control: a deliberately false path:line is flagged PAST END' (
    $r.Out -match '(?m)^\s+PAST END src/long\.zig:900 - the file has 35 lines now')
Assert 'W8 it is a report: exit 0 with findings, and the summary says re-measure' (
    $r.Code -eq 0 -and $r.Out -match 'rot-scan: 7 card\(s\) read; 4 carry evidence that has moved' -and $r.Out -match 'RE-MEASURE')
if ($r.Out -notmatch 'rot-scan: 7 card') { "      (W saw: " + ($r.Out -replace "`r?`n", ' / ') + ')' }

# -At reads the cards AND the code as they stood: at the filing commit nothing
# had moved yet, so only the reference that was false from birth is flagged.
$r = Task-Run -CmdArgs @('rot-scan', '-At', $wFiled) -Dir $wtasks
Assert 'W9 -At the filing commit: nothing had moved, only the false ref is flagged' (
    $r.Code -eq 0 -and $r.Out -match '1 carry evidence' -and $r.Out -match '(?m)^T7\s' -and $r.Out -notmatch '(?m)^T1\s')
$r = Task-Run -CmdArgs @('rot-scan', 'T3,T1,T99') -Dir $wtasks
Assert 'W10 named cards: a fresh one says fresh, a missing one says so' (
    $r.Out -match '(?m)^T3\s+fresh' -and $r.Out -match '(?m)^T1\s+rot=1' -and $r.Out -match '(?m)^T99\s+\(no such card\)')

# `next` is where a turn actually reads it: the card it hands out names its rot
# before the turn plans, and still hands it out (a report, never a gate).
$r = Task-Run -CmdArgs @('next') -Dir $wtasks
Assert 'W11 next prints the ROT line for the card it hands out' (
    $r.Out -match 'NEXT: T1\b' -and $r.Out -match 'ROT: MOVED src/long\.zig:10-11')
Assert 'W11b ...and says to re-measure before planning' ($r.Out -match 'CHECK SCOPE')
Assert 'W11c ...and the pick still succeeds' ($r.Code -eq 0)
if (Test-Path $wrepo) { Remove-Item -Recurse -Force $wrepo -ErrorAction SilentlyContinue }

# The cards it was built from, as they stood the day before T676 corrected
# them by hand (c03cb4913): the three rotted ones are found, the four T676
# judged accurate are not.
$t676 = 'c03cb4913'
& git -C $Repo cat-file -e "$t676^{commit}" 2>$null
if ($LASTEXITCODE -eq 0) {
    $r = Task-Run -CmdArgs @('rot-scan', 'T1047,T736,T1437,T1030,T1136,T1409,T767', '-At', "$t676^") -Dir $realDir
    Assert 'W12 the T676 cards: T1047 hero-nav.ps1:464-465 is MOVED to :488-489' (
        $r.Out -match 'MOVED test/win32/hero-nav\.ps1:464-465 - .*now at :488-489')
    Assert 'W12b T736 "the one other file under src/build/" is a CLAIM' ($r.Out -match '(?m)^T736\s+rot=1' -and $r.Out -match 'CLAIM "the one other" - .*about src/build')
    Assert 'W12c T1437 "roughly twenty more sites" is a CLAIM' ($r.Out -match '(?m)^T1437\s+rot=1' -and $r.Out -match 'CLAIM "roughly twenty more sites"')
    Assert 'W12d the four cards T676 found accurate read fresh' (
        $r.Out -match '(?m)^T1030\s+fresh' -and $r.Out -match '(?m)^T1136\s+fresh' -and
        $r.Out -match '(?m)^T1409\s+fresh' -and $r.Out -match '(?m)^T767\s+fresh')
    if ($r.Out -notmatch '(?m)^T767\s+fresh') { "      (W12 saw: " + ($r.Out -replace "`r?`n", ' / ') + ')' }
} else {
    Assert "SKIP: W12 cannot run, $t676 is not in this checkout's history" $true
    $script:skipped = $true
}

# --- X. a parked task's own re-queue trigger (T3073) ------------------------
""
"X. requeue-after / requeue-when-closed bring a parked task back by themselves"
Reset-Fixture
$env:GHOZTTY_TEST_TODAY = '2026-11-20'
New-FixtureTask -Id 'T1' -PriorityLine 'priority: "P1"'
New-FixtureTask -Id 'T10' -Status 'blocked(needs a week to pass)' -PriorityLine 'priority: "P2"' -ExtraLines @('requeue-after: "2000-01-01"')
New-FixtureTask -Id 'T11' -Status 'blocked(needs a week to pass)' -PriorityLine 'priority: "P2"' -ExtraLines @('requeue-after: "2999-01-01"')
New-FixtureTask -Id 'T13' -Status 'blocked(needs a week to pass)' -PriorityLine 'priority: "P2"' -ExtraLines @('requeue-after: "2026-11-21"')
New-FixtureTask -Id 'T20' -Status 'done'
New-FixtureTask -Id 'T21' -Status 'todo' -PriorityLine 'priority: "P3"'
New-FixtureTask -Id 'T22' -Status 'skipped(duplicate of T20)'
New-FixtureTask -Id 'T12' -Status 'blocked(needs two of T20-T22 done)' -PriorityLine 'priority: "P2"' -ExtraLines @('requeue-when-closed: {"count": 2, "of": ["T20-T22"]}')
$st = { param($id) if ([System.IO.File]::ReadAllText((Join-Path $fixture "$id.md")) -match '(?m)^status: "([^"]*)"') { $Matches[1] } else { '?' } }

$r = Task-Run @('validate')
Assert 'X0 well-formed triggers validate (positive control)' ($r.Code -eq 0 -and $r.Out -match 'ALL PASS')
if ($r.Code -ne 0) { "      (X0 saw: " + ($r.Out -replace "`r?`n", ' / ') + ')' }

$r = Task-Run @('next')
Assert 'X1 plain next names the past-date task as re-queued' ($r.Out -match 'REQUEUED: T10 - requeue-after 2000-01-01 reached')
Assert 'X1b ...but writes nothing (plain next is read-only)' ((& $st 'T10') -match '^blocked')

$r = Task-Run @('next', '-Claim')
Assert 'X2 next -Claim flips the past-date task to todo' ((& $st 'T10') -eq 'todo')
Assert 'X2b ...and journals which trigger fired' ([System.IO.File]::ReadAllText((Join-Path $fixture 'T10.md')) -match 'by its own trigger: requeue-after 2000-01-01 reached')
Assert 'X2c ...at its own priority (the P1 still heads the queue)' ($r.Out -match 'NEXT: T1\b')
Assert 'X3 a future date stays parked' ((& $st 'T11') -match '^blocked' -and $r.Out -notmatch 'REQUEUED: T11')
Assert 'X3b the day before the date stays parked' ((& $st 'T13') -match '^blocked')
Assert 'X4 one done of two needed (N-1; a skipped one does not count) stays parked' ((& $st 'T12') -match '^blocked' -and $r.Out -notmatch 'REQUEUED: T12')

$env:GHOZTTY_TEST_TODAY = '2026-11-21'
$r = Task-Run @('next', '-Claim')
Assert 'X5 on the date itself the task comes back' ((& $st 'T13') -eq 'todo' -and $r.Out -match 'REQUEUED: T13 - requeue-after 2026-11-21 reached')

$p21 = Join-Path $fixture 'T21.md'
[System.IO.File]::WriteAllText($p21, ([System.IO.File]::ReadAllText($p21) -replace '(?m)^status: .*$', 'status: "done"'), (New-Object System.Text.UTF8Encoding $false))
$r = Task-Run @('next', '-Claim')
Assert 'X6 at exactly N done the closed-count trigger fires' ((& $st 'T12') -eq 'todo' -and $r.Out -match 'REQUEUED: T12 - requeue-when-closed reached: 2 of 3 named tasks done, 2 needed \(T20, T21\)')

# X6b (2026-12-03, T2400): a night-window park whose task trigger has already
# fired is held by the window alone - the spent trigger must not hand a
# live-only card out in daylight on every claim.
New-FixtureTask -Id 'T14' -Status 'blocked(night window: a live run)' -PriorityLine 'priority: "P0"' -ExtraLines @('requeue-when-closed: {"count": 1, "of": ["T20"]}', 'requeue-after: "2000-01-01"')
$r = Task-Run @('next', '-Claim')
Assert 'X6b a night-window park ignores its fired triggers' ($r.Out -notmatch 'REQUEUED: T14' -and [System.IO.File]::ReadAllText((Join-Path $fixture 'T14.md')) -notmatch 'by its own trigger')
Remove-Item Env:\GHOZTTY_TEST_TODAY

# The negative half (T1133 rule): each malformed shape is named by validate.
Reset-Fixture
New-FixtureTask -Id 'T1' -Status 'blocked(x)' -ExtraLines @('requeue-after: "2026-13-40"')
New-FixtureTask -Id 'T2' -Status 'blocked(x)' -ExtraLines @('requeue-when-closed: {"count": 1, "of": ["T1", "T999"]}')
New-FixtureTask -Id 'T3' -Status 'blocked(x)' -ExtraLines @('requeue-when-closed: {"count": 3, "of": ["T1-T2"]}')
New-FixtureTask -Id 'T4' -Status 'blocked(x)' -ExtraLines @('requeue-when-closed: ten of T1')
$r = Task-Run @('validate')
Assert 'X7 validate fails on malformed triggers' ($r.Code -eq 1)
Assert 'X7b a bad date is named' ($r.Out -match "BAD REQUEUE-AFTER: T1 = '2026-13-40' is not a YYYY-MM-DD date")
Assert 'X7c an unknown id is named' ($r.Out -match 'BAD REQUEUE-WHEN-CLOSED: T2 names task\(s\) with no file: T999')
Assert 'X7d a count that can never be reached is named' ($r.Out -match 'BAD REQUEUE-WHEN-CLOSED: T3 - count 3 is more than the 2')
Assert 'X7e a non-JSON value is named' ($r.Out -match 'BAD REQUEUE-WHEN-CLOSED: T4 - not JSON')
Reset-Fixture

# --- Y. a card's own verify: check (T1560) -----------------------------------
# A throwaway repo, because the check runs from the repo root and reads a file
# there: the card is "the old shape is gone from flag.txt", red while it is
# there and green the moment a commit that never names the card removes it -
# the T719 shape exactly.
""
"Y. verify: a card that names its own check proves itself already fixed"
$yrepo = Join-Path $env:TEMP "ghoztty-parity-verify-$PID"
$ytasks = Join-Path $yrepo 'docs\design\windows-parity-tasks'
if (Test-Path $yrepo) { Remove-Item -Recurse -Force $yrepo }
New-Item -ItemType Directory -Force $ytasks | Out-Null
$yUtf8 = New-Object System.Text.UTF8Encoding $false
function Y-Task {
    param([string]$Id, [string]$Status = 'todo', [string]$Pri = 'P2', [string]$VerifyLine = '')
    $lines = @('---', "id: $Id", ("title: " + (ConvertTo-Json "fixture $Id" -Compress)),
        'deps: []', ("status: " + (ConvertTo-Json $Status -Compress)), 'commits: []', 'seat: "win"', "priority: `"$Pri`"")
    if ($VerifyLine) { $lines += $VerifyLine }
    $lines += @('---', '', "# $Id - fixture", '')
    [System.IO.File]::WriteAllText((Join-Path $ytasks "$Id.md"), ($lines -join "`n"), $yUtf8)
}
$yflag = Join-Path $yrepo 'flag.txt'
[System.IO.File]::WriteAllText($yflag, "OLD shape`n", $yUtf8)
# The check reads a RELATIVE path, so a pass also proves it ran from the root.
Y-Task -Id 'T1' -Pri 'P1' -VerifyLine ('verify: ' + (ConvertTo-Json "if ((Get-Content flag.txt) -match 'OLD') { exit 1 }" -Compress))
Y-Task -Id 'T2' -VerifyLine 'verify: "exit 0"'
Y-Task -Id 'T3' -VerifyLine 'verify: "Start-Sleep 30"'
Y-Task -Id 'T4'
Y-Task -Id 'T5' -Status 'done' -VerifyLine 'verify: "exit 0"'
# An ERROR must read red, never green: a cmdlet that fails sets no exit code.
Y-Task -Id 'T6' -VerifyLine 'verify: "Get-Item no-such-file-T1560"'
& git -C $yrepo init --quiet 2>&1 | Out-Null
& git -C $yrepo config user.email 'seat@example.com' 2>&1 | Out-Null
& git -C $yrepo config user.name 'Seat Harness' 2>&1 | Out-Null
& git -C $yrepo config commit.gpgsign false 2>&1 | Out-Null
& git -C $yrepo add -A 2>&1 | Out-Null
& git -C $yrepo commit -m seed --quiet 2>&1 | Out-Null

$r = Task-Run @('validate') -Dir $ytasks
Assert 'Y0 well-formed verify lines validate (positive control)' ($r.Code -eq 0 -and $r.Out -match 'ALL PASS')
if ($r.Code -ne 0) { "      (Y0 saw: " + ($r.Out -replace "`r?`n", ' / ') + ')' }

$r = Task-Run @('next') -Dir $ytasks
Assert 'Y1 next runs the picked card''s check and reports it red' ($r.Out -match 'NEXT: T1\b' -and $r.Out -match 'VERIFY: still red \(exit 1 in')
Assert 'Y1b ...and does NOT call a red card satisfied' ($r.Out -notmatch 'ALREADY SATISFIED')

# A sibling's fix that never names T1.
[System.IO.File]::WriteAllText($yflag, "NEW shape`n", $yUtf8)
$r = Task-Run @('next') -Dir $ytasks
Assert 'Y2 once the defect is gone the same check reads PASS' ($r.Out -match 'VERIFY: PASS \(exit 0 in')
Assert 'Y2b ...and next says ALREADY SATISFIED' ($r.Out -match 'ALREADY SATISFIED: this card''s own check is green')
Assert 'Y2c ...and still hands the card out (a report, never a gate)' ($r.Code -eq 0 -and $r.Out -match 'NEXT: T1\b')

$r = Task-Run @('next', '-NoVerify') -Dir $ytasks
Assert 'Y3 -NoVerify runs nothing' ($r.Code -eq 0 -and $r.Out -notmatch 'VERIFY:')

$sw = [System.Diagnostics.Stopwatch]::StartNew()
$r = Task-Run @('stale-scan', '-VerifyTimeout', '3') -Dir $ytasks
$sw.Stop()
Assert 'Y4 stale-scan runs every open card''s check (done cards excluded)' ($r.Out -match 'VERIFY: 4 open todo\(s\) carry their own check; 2 already pass\.')
Assert 'Y4b the passes are named ALREADY SATISFIED' ($r.Out -match '(?m)^T1\s+ALREADY SATISFIED' -and $r.Out -match '(?m)^T2\s+ALREADY SATISFIED')
$iPass = $r.Out.IndexOf('T2      ALREADY SATISFIED'); $iOpen = $r.Out.IndexOf('T3      open')
Assert 'Y4c ...and lead the report, ahead of the still-open ones' ($iPass -ge 0 -and $iOpen -gt $iPass)
Assert 'Y4d a check that overruns is killed and named TIMEOUT' ($r.Out -match 'TIMEOUT \(killed after 3s' -and $sw.Elapsed.TotalSeconds -lt 25)
Assert 'Y4e a check that ERRORS reads red, never satisfied (negative control)' ($r.Out -match 'still red \(exit 99 in' -and $r.Out -notmatch '(?m)^T6\s+ALREADY')
Assert 'Y4f a done card''s check is not run' ($r.Out -notmatch '(?m)^T5\s')

$r = Task-Run @('stale-scan', '-NoVerify') -Dir $ytasks
Assert 'Y5 stale-scan -NoVerify names the checks and runs none' ($r.Out -match 'VERIFY: 4 open todo\(s\) carry their own check; not run \(-NoVerify\)\.')

Y-Task -Id 'T7' -VerifyLine 'verify: ""'
$r = Task-Run @('validate') -Dir $ytasks
Assert 'Y6 validate fails a verify: line with no command' ($r.Code -eq 1 -and $r.Out -match 'BAD VERIFY: T7 has a verify: line with no command')
Remove-Item (Join-Path $ytasks 'T7.md')
$r = Task-Run @('new', '-Title', 'verify filed at birth', '-NoSimilarCheck', '-Verify', "if (git grep -q 'needle') { exit 1 }") -Dir $ytasks
$yNew = Get-ChildItem $ytasks -Filter 'T*.md' | Where-Object { [System.IO.File]::ReadAllText($_.FullName) -match 'verify filed at birth' } | Select-Object -First 1
$yNewText = if ($yNew) { [System.IO.File]::ReadAllText($yNew.FullName) } else { '' }
Assert 'Y7 new -Verify writes the verify: line, quoting intact' ($r.Code -eq 0 -and $yNewText -match '(?m)^verify: "if \(git grep -q ''needle''\) \{ exit 1 \}"$')
if (Test-Path $yrepo) { Remove-Item -Recurse -Force $yrepo }

# --- Z. a card whose body is still the `new` scaffold (T1758) -----------------
# The placeholder text is built here from scratch rather than read from the
# script, so a drift between what `new` writes and what validate looks for
# shows up as Z1 going green when it should not.
""
"Z. validate refuses an open card whose Summary is still the TODO scaffold"
$zdir = Join-Path $env:TEMP "ghoztty-parity-scaffold-$PID"
if (Test-Path $zdir) { Remove-Item -Recurse -Force $zdir }
New-Item -ItemType Directory -Force $zdir | Out-Null
$zSum = 'TODO: describe the defect or gap, the evidence, the fix, and the validation.'
$zCrit = '- [ ] TODO: the observable checks that prove this is done, ticked with evidence of how each was validated.'
function Z-Task {
    param([string]$Id, [string]$Status = 'todo', [string]$Summary = $zSum, [string]$Criteria = $zCrit)
    $lines = @('---', "id: $Id", ("title: " + (ConvertTo-Json "fixture $Id" -Compress)),
        'deps: []', ("status: " + (ConvertTo-Json $Status -Compress)), 'commits: []', 'seat: "win"', 'priority: "P2"',
        '---', '', "# $Id - fixture", '', '## Summary', '', $Summary, '', '## Validation criteria', '', $Criteria, '')
    [System.IO.File]::WriteAllText((Join-Path $zdir "$Id.md"), ($lines -join "`n"), (New-Object System.Text.UTF8Encoding $false))
}
# Past the gate id: a real card, and one closed with the scaffold left in.
Z-Task -Id 'T9001' -Summary 'The thing breaks when X; evidence Y; fix Z.' -Criteria '- [ ] X no longer breaks (harness Q).'
Z-Task -Id 'T9002' -Status 'done'
$r = Task-Run @('validate') -Dir $zdir
Assert 'Z0 a card with a real Summary passes, and a closed scaffold card is nobody''s business (negative control)' ($r.Code -eq 0 -and $r.Out -match 'ALL PASS' -and $r.Out -notmatch 'SCAFFOLD')
if ($r.Code -ne 0) { "      (Z0 saw: " + ($r.Out -replace "`r?`n", ' / ') + ')' }

Z-Task -Id 'T9003'
$r = Task-Run @('validate') -Dir $zdir
Assert 'Z1 validate FAILS an open card filed past the gate whose Summary is the scaffold, by id' ($r.Code -eq 1 -and $r.Out -match 'SCAFFOLD SUMMARY: T9003 is todo')
Assert 'Z1b ...and does not name the card with a real Summary' ($r.Out -notmatch 'SCAFFOLD SUMMARY: T9001')
Z-Task -Id 'T9003' -Summary 'Now it says something.'
$r = Task-Run @('validate') -Dir $zdir
Assert 'Z2 writing the Summary clears it, whatever the criteria still say' ($r.Code -eq 0 -and $r.Out -notmatch 'SCAFFOLD SUMMARY')

# A low-id card: since T3363 there is no pre-gate cutoff, so it fails too.
Z-Task -Id 'T12'
$r = Task-Run @('validate') -Dir $zdir
Assert 'Z3 a low-id scaffold card FAILS like any other (T3363 removed the pre-gate cutoff)' ($r.Code -eq 1 -and $r.Out -match 'SCAFFOLD SUMMARY: T12 is todo' -and $r.Out -notmatch 'SCAFFOLD BACKLOG:')
Assert 'Z3b ...and placeholder criteria are counted on their own informational line' ($r.Out -match 'SCAFFOLD CRITERIA BACKLOG: 2 open card\(s\) still have placeholder validation criteria')
Z-Task -Id 'T12' -Status 'in-progress'
Add-Content -LiteralPath (Join-Path $zdir 'T12.md') -Value "`n## Progress log`n`n- 2026-11-21 20:00: claimed."
$r = Task-Run @('validate') -Dir $zdir
Assert 'Z4 ...but the same card FAILS once it is claimed, whatever its age' ($r.Code -eq 1 -and $r.Out -match 'SCAFFOLD SUMMARY: T12 is in-progress')

Remove-Item (Join-Path $zdir 'T12.md')
$r = Task-Run @('new', '-Title', 'filed with no summary', '-NoSimilarCheck') -Dir $zdir
Assert 'Z5 new without -Summary says the placeholder must be written before the commit' ($r.Code -eq 0 -and $r.Out -match "note: T\d+'s Summary is the TODO placeholder" -and $r.Out -match 'SCAFFOLD SUMMARY')
$r = Task-Run @('new', '-Title', 'filed with a summary', '-NoSimilarCheck', '-Summary', 'Real words.') -Dir $zdir
Assert 'Z5b ...and says nothing when it was given one' ($r.Code -eq 0 -and $r.Out -notmatch 'TODO placeholder')
$zNew = Get-ChildItem $zdir -Filter 'T*.md' | Where-Object { [System.IO.File]::ReadAllText($_.FullName) -match 'filed with no summary' } | Select-Object -First 1
$zNewText = if ($zNew) { [System.IO.File]::ReadAllText($zNew.FullName) } else { '' }
Assert 'Z6 what new writes is exactly the scaffold validate looks for (no drift)' ($zNewText.Contains($zSum) -and $zNewText.Contains($zCrit))
if (Test-Path $zdir) { Remove-Item -Recurse -Force $zdir }

# --- AA. no parking on the user (2026-11-29) ----------------------------------
# The user: "there are far too many blocked items on the status page and i
# will never resolve them". A task may park on an event, a date or other
# tasks; never on a person. set-status refuses the park without touching the
# file, validate catches one written by hand, and the allowed parks stay
# allowed (negative controls AA0/AA4).
""
"AA. a blocked task may not wait on the user"
Reset-Fixture
New-FixtureTask -Id 'T1'
$r = Task-Run @('set-status', 'T1', '-Status', 'blocked(armed watch: reopen on the next crash)', '-SourceNote', 'fixture')
Assert 'AA0 an event park is still allowed (negative control)' ($r.Code -eq 0 -and (Get-FixtureText 'T1') -match '(?m)^status: "blocked\(armed watch')
New-FixtureTask -Id 'T2'
$r = Task-Run @('set-status', 'T2', '-Status', 'blocked(needs the user to start frame-lab.ps1 -Live)')
Assert 'AA1 set-status REFUSES a park that waits on the user, exit 2' ($r.Code -eq 2 -and $r.Out -match 'may not wait on the user')
Assert 'AA1b ...and leaves the card exactly as it was' ((Get-FixtureText 'T2') -match '(?m)^status: "todo"$')
foreach ($s in @('blocked(waiting on user: D107)', 'blocked(needs one sign-in by the user)', 'blocked(needs an elevated ETW capture)', 'blocked(needs a second machine to originate RDP)')) {
    $r = Task-Run @('set-status', 'T2', '-Status', $s)
    Assert ("AA2 refused: $s") ($r.Code -eq 2)
}
New-FixtureTask -Id 'T3' -ExtraLines @('blocked-on: "user"')
$r = Task-Run @('set-status', 'T3', '-Status', 'blocked(something vague)')
Assert 'AA3 a card already marked blocked-on: user is refused whatever the wording' ($r.Code -eq 2)
$r = Task-Run @('set-status', 'T2', '-Status', 'skipped(needs-user, not run: the live film)', '-SourceNote', 'fixture')
Assert 'AA4 closing it skipped(needs-user, ...) is the way out and is allowed' ($r.Code -eq 0 -and (Get-FixtureText 'T2') -match 'skipped\(needs-user')
$r = Task-Run @('validate')
Assert 'AA5 validate passes with only an event park on file (negative control)' ($r.Code -eq 0 -and $r.Out -notmatch 'USER PARK')
if ($r.Code -ne 0) { "      (AA5 saw: " + ($r.Out -replace "`r?`n", ' / ') + ')' }
New-FixtureTask -Id 'T4' -Status 'blocked(needs the user to start it: an input-desktop film)'
$r = Task-Run @('validate')
Assert 'AA6 validate FAILS a hand-written user park, by id' ($r.Code -eq 1 -and $r.Out -match 'USER PARK: T4 ')
Assert 'AA6b ...and does not name the event park' ($r.Out -notmatch 'USER PARK: T1 ')

# --- AB. a duplicate close carries its guard-acks to the survivor (T2906) -----
# guard-due.ps1 expires an ack the moment its task closes. For a duplicate
# close that re-armed a guard over a red that was still filed (T2438 -> T2300,
# 2026-11-10). The fixture is a tree shaped like the real one, so the acks dir
# resolves as the task dir's sibling.
""
"AB. skipped(duplicate of Tn) carries the closed card's guard-acks to Tn"
$abRoot = Join-Path $env:TEMP "ghoztty-parity-ackcarry-$PID"
if (Test-Path $abRoot) { Remove-Item -Recurse -Force $abRoot }
$abTasks = Join-Path $abRoot 'docs\design\windows-parity-tasks'
$abAcks = Join-Path $abRoot 'docs\design\windows-parity-guard-acks'
New-Item -ItemType Directory -Force $abTasks, $abAcks | Out-Null
function AB-Task {
    param([string]$Id, [string]$Status = 'todo')
    $lines = @('---', "id: $Id", ("title: " + (ConvertTo-Json "fixture $Id" -Compress)), 'deps: []',
        ("status: " + (ConvertTo-Json $Status -Compress)), 'commits: []', '---', '', "# $Id - fixture", '', '## Progress log', '')
    [System.IO.File]::WriteAllText((Join-Path $abTasks "$Id.md"), ($lines -join "`n"), (New-Object System.Text.UTF8Encoding $false))
}
function AB-Ack {
    param([string]$Guard, [string]$Task)
    $doc = [ordered]@{ guard = $Guard; task = $Task; reason = 'red for the fixture defect'; at = '2026-12-03T00:00:00-08:00' }
    [System.IO.File]::WriteAllText((Join-Path $abAcks "$Guard.json"), (ConvertTo-Json -InputObject $doc), (New-Object System.Text.UTF8Encoding $false))
}
function AB-AckTask([string]$Guard) {
    $p = Join-Path $abAcks "$Guard.json"
    if (-not (Test-Path $p)) { return '(none)' }
    return [string](([System.IO.File]::ReadAllText($p) | ConvertFrom-Json).task)
}
function AB-Text([string]$Id) { [System.IO.File]::ReadAllText((Join-Path $abTasks "$Id.md")) }

AB-Task 'T10'; AB-Task 'T11'; AB-Task 'T12'; AB-Task 'T13' -Status 'done'
AB-Ack -Guard 'g-one' -Task 'T11'; AB-Ack -Guard 'g-two' -Task 'T11'; AB-Ack -Guard 'g-other' -Task 'T12'

$r = Task-Run @('set-status', 'T11', '-Status', 'skipped(duplicate of T10)', '-SourceNote', 'fixture') -Dir $abTasks
Assert 'AB1 the duplicate close succeeds' ($r.Code -eq 0 -and (AB-Text 'T11') -match '(?m)^status: "skipped\(duplicate of T10\)"$')
Assert 'AB1b both acks the closed card owned now name the survivor' ((AB-AckTask 'g-one') -eq 'T10' -and (AB-AckTask 'g-two') -eq 'T10')
Assert 'AB1c ...and an ack some other card owns is untouched (negative control)' ((AB-AckTask 'g-other') -eq 'T12')
Assert 'AB1d the carry is journaled on the closed card' ((AB-Text 'T11') -match "guard-ack 'g-one' carried to T10")
Assert 'AB1e ...and on the survivor, naming where it came from' ((AB-Text 'T10') -match "guard 'g-two' \(guard-ack carried from T11")
Assert 'AB1f the output says so' ($r.Out -match 'GUARD-ACK CARRIED: g-one T11 -> T10')
$abDoc = [System.IO.File]::ReadAllText((Join-Path $abAcks 'g-one.json')) | ConvertFrom-Json
Assert 'AB1g the carried ack keeps its reason and records carriedFrom' ($abDoc.carriedFrom -eq 'T11' -and $abDoc.reason -match 'red for the fixture defect')

# A survivor that cannot own the red: refused, nothing written.
AB-Task 'T14'; AB-Ack -Guard 'g-three' -Task 'T14'
foreach ($case in @(@('T13', 'closed'), @('T99', 'no task T99'), @('T14', 'itself'))) {
    $r = Task-Run @('set-status', 'T14', '-Status', "skipped(duplicate of $($case[0]))", '-SourceNote', 'fixture') -Dir $abTasks
    Assert ("AB2 refused, exit 2, when the survivor is {0}" -f $case[1]) ($r.Code -eq 2 -and $r.Out -match "T14: refused - it owns guard-ack\(s\) g-three" -and $r.Out -match [regex]::Escape($case[1]))
    Assert ("AB2b ...and the card and the ack are as they were ({0})" -f $case[1]) ((AB-Text 'T14') -match '(?m)^status: "todo"$' -and (AB-AckTask 'g-three') -eq 'T14')
}

# A plain close still releases the ack (guard-due expires it), and says so.
$r = Task-Run @('set-status', 'T12', '-Status', 'done', '-SourceNote', 'fixture') -Dir $abTasks
Assert 'AB3 a fix close is not a carry: the ack stays on the closed card for guard-due to expire, and the release is named' ($r.Code -eq 0 -and (AB-AckTask 'g-other') -eq 'T12' -and $r.Out -match 'guard-ack released: T12 owned g-other' -and $r.Out -notmatch 'CARRIED')
# A duplicate close of a card that owns nothing behaves as it always did.
AB-Task 'T15'
$r = Task-Run @('set-status', 'T15', '-Status', 'skipped(duplicate of T99)', '-SourceNote', 'fixture') -Dir $abTasks
Assert 'AB4 a duplicate close with no acks is untouched by the check, even naming a missing id (negative control)' ($r.Code -eq 0 -and $r.Out -notmatch 'guard-ack')
if (Test-Path $abRoot) { Remove-Item -Recurse -Force $abRoot }

# --- CR. set-status -Commit records only shas origin has (T3128) ----------------
# T3002's fix push failed, its local sha was recorded, and the next push-rebase
# gave the fix a new one - the card named a commit origin never got. The task
# dir sits inside a sandbox clone, so the check asks THAT clone's origin.
'CR. set-status -Commit refuses a sha origin does not have (T3128)'
$crRoot = Join-Path $env:TEMP "ghoztty-t3128-cr-$PID"
if (Test-Path $crRoot) { Remove-Item -Recurse -Force $crRoot }
$crBare = Join-Path $crRoot 'remote.git'; $crRepo = Join-Path $crRoot 'mine'
$crTasks = Join-Path $crRepo 'tasks'
$eapCr = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
git init -q --bare $crBare 2>&1 | Out-Null
git clone -q $crBare $crRepo 2>&1 | Out-Null
git -C $crRepo config user.email 't@t'; git -C $crRepo config user.name 't'
Set-Content -Path (Join-Path $crRepo 'seed.txt') -Value 'seed'
git -C $crRepo add seed.txt 2>&1 | Out-Null
git -C $crRepo -c core.hooksPath= commit -q -m 'seed' 2>&1 | Out-Null
git -C $crRepo push -q -u origin HEAD 2>&1 | Out-Null
$crPushed = (& git -C $crRepo rev-parse --short HEAD | Select-Object -First 1)
Set-Content -Path (Join-Path $crRepo 'fix.txt') -Value 'the fix'
git -C $crRepo add fix.txt 2>&1 | Out-Null
git -C $crRepo -c core.hooksPath= commit -q -m 'the fix, push failed' 2>&1 | Out-Null
$crLocal = (& git -C $crRepo rev-parse --short HEAD | Select-Object -First 1)
$ErrorActionPreference = $eapCr
New-Item -ItemType Directory -Force $crTasks | Out-Null
function CR-Task([string]$Id) {
    $lines = @('---', "id: $Id", ("title: " + (ConvertTo-Json "fixture $Id" -Compress)), 'deps: []',
        'status: "in-progress"', 'commits: []', '---', '', "# $Id - fixture", '', '## Progress log', '')
    [System.IO.File]::WriteAllText((Join-Path $crTasks "$Id.md"), ($lines -join "`n"), (New-Object System.Text.UTF8Encoding $false))
}
function CR-Text([string]$Id) { [System.IO.File]::ReadAllText((Join-Path $crTasks "$Id.md")) }
CR-Task 'T1'; CR-Task 'T2'; CR-Task 'T3'; CR-Task 'T4'
$r = Task-Run @('set-status', 'T1', '-Status', 'done', '-Commit', $crLocal) -Dir $crTasks
Assert 'CR1 a local-only sha is refused, exit 2, and named' ($r.Code -eq 2 -and $r.Out -match "T1: refused - commit $crLocal is not on origin" -and $r.Out -match 'git-commit-guard\.ps1 push')
Assert 'CR1b ...and the card is as it was (status and commits)' ((CR-Text 'T1') -match '(?m)^status: "in-progress"$' -and (CR-Text 'T1') -match '(?m)^commits: \[\]$')
$r = Task-Run @('set-status', 'T2', '-Status', 'done', '-Commit', "$crPushed,$crLocal") -Dir $crTasks
Assert 'CR2 one local-only sha in a list refuses the whole record' ($r.Code -eq 2 -and (CR-Text 'T2') -match '(?m)^commits: \[\]$')
$r = Task-Run @('set-status', 'T3', '-Status', 'done', '-Commit', $crPushed) -Dir $crTasks
Assert 'CR3 negative control: a sha origin has records as before' ($r.Code -eq 0 -and (CR-Text 'T3') -match ('(?m)^commits: \["' + $crPushed + '"\]$') -and $r.Out -notmatch 'refused')
$r = Task-Run @('set-status', 'T4', '-Status', 'done', '-Commit', $crLocal, '-NoPushCheck') -Dir $crTasks
Assert 'CR4 -NoPushCheck records it anyway, and says so' ($r.Code -eq 0 -and (CR-Text 'T4') -match ('(?m)^commits: \["' + $crLocal + '"\]$') -and $r.Out -match 'WARNING: -NoPushCheck recorded')
$eapCr = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
git -C $crRepo push -q origin HEAD 2>&1 | Out-Null
$ErrorActionPreference = $eapCr
$r = Task-Run @('set-status', 'T1', '-Status', 'done', '-Commit', $crLocal) -Dir $crTasks
Assert 'CR5 once pushed, the same sha records' ($r.Code -eq 0 -and (CR-Text 'T1') -match ('(?m)^commits: \["' + $crLocal + '"\]$'))
$r = Task-Run @('set-status', 'T2', '-Status', 'done', '-Commit', 'abc1234') -Dir $crTasks
Assert 'CR6 a sha this clone does not have (another seat''s, unfetched) is not refused' ($r.Code -eq 0)
if (Test-Path $crRoot) { Remove-Item -Recurse -Force $crRoot }

# --- teardown ---------------------------------------------------------------
if (Test-Path $fixture) { Remove-Item -Recurse -Force $fixture }

# --- stamp (T783/T892) ------------------------------------------------------
# A clean green run with nothing skipped records the covered files, so
# scripts\guard-due.ps1 can answer "has anyone run this harness against
# parity-tasks.ps1 as it now stands?". Nothing in the zig lanes or the P1-P3
# floor executes the tracker CLI, so this is its only gate.
Complete-TestBody  # T1039: before the stamp, which is a child process reading this run's state
if ($script:failures -eq 0 -and -not $script:skipped) {
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $Repo 'scripts\guard-due.ps1') `
        update -Guard parity-tasks -Repo $Repo 2>&1 | ForEach-Object { Write-Host "  $_" }
}
elseif ($script:skipped) {
    "  (no stamp: a section was skipped, so this run does not prove the harness ran whole)"
}

""
Write-TestVerdict -Pass $script:passes -Fail $script:failures -Skipped ([int][bool]$script:skipped)
