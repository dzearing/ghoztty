<#
.SYNOPSIS
  Report which acceptance harnesses have not been run since the code they
  cover last changed.

.DESCRIPTION
  T783. On 2026-08-11 b64c3e8aa prefixed every scripts\go-loop-lock.ps1 message
  with an ISO timestamp. 26 assertions in test\win32\go-loop-guard.ps1 anchor on
  the answer's FIRST WORD (^ACQUIRED, ^held, ^stale-dead), so the whole guard
  went red against a lock script that was working perfectly - and nobody noticed
  for a day, because that guard is not in the P1-P3 floor and nothing tied an
  edit of the loop's scripts to it. The loop's supervisor is the one thing whose
  failure nothing else can catch, so its harness going quietly red is the worst
  place in the tree for that gap.

  THE MECHANISM. A green harness run STAMPS the content of every file it covers
  (scripts\guard-due.ps1 update, called by the harness itself). This command
  compares the files on disk against that stamp:

    * every covered file hashes the same as the stamp  => the harness has been
      run against exactly this code. CURRENT, exit 0.
    * any covered file changed, appeared, or vanished  => nothing has run that
      harness against the code as it now stands. DUE, exit 1, naming the files.

  It is a CHANGE gate, not a schedule: a stamp does not go stale with time, and
  a file edited and edited back is not due. The stamp is committed, so it
  travels with the change - a `git pull` that brings in a loop-script edit made
  on another seat reads as DUE here, which is the case a purely local mtime or
  a "did this turn touch it" check cannot see.

  WHAT IT IS NOT. It never runs the harness (that would put a multi-minute
  GUI-launching acceptance script inside whatever called this), and it never
  decides that a harness PASSES - only that one has not been asked. A red
  harness run leaves the stamp alone, so red stays due.

  ADVISORY ROWS (T1189). A row may declare `Advisory = $true`, which means it
  is REPORTED everywhere a blocking row is and never counted against the
  validate gate. That is not a softer version of the same claim - it is for the
  one shape this mechanism otherwise handles badly: a question this box is
  physically unable to answer (the MSI compile needs Linux tooling and
  therefore Docker, which is deliberately kept down here), whose real
  enforcement lives elsewhere (fork-ci compiles the package on every push and
  `validate` fails on a red CI verdict). Before it, that row was due after every
  packaging edit and the only way past the gate was `-NoGuardDue` on every
  commit; a hatch pressed every time stops being a signal, and it hid the case
  the hatch exists for. An advisory row still says `GUARD DUE (advisory)` until
  it is cleared, so nothing goes quiet.

  CLEARED FROM CI (T1189). A row may declare `CiEvidence` - a workflow and a
  job whose green run over a commit proves what the harness would have proved
  locally. `stamp-ci` finds a successful run of that job, checks that every
  covered file AT THAT RUN'S COMMIT hashes the same as the file on disk now, and
  only then writes the stamp (recording the run url and sha as its provenance).
  A stamp written from a run whose tree differed would be the exact lie this
  whole mechanism exists to prevent, so the content check is not optional and
  there is no hatch past it.

  KNOWN-BLOCKED ROWS (T938). A row may declare `KnownBlockedBy = 'T<id>'`,
  naming the open task that already explains why it cannot be cleared here.
  The DUE line, its wording and its exit code are unchanged; the report adds a
  `known-blocked by T<id>` line so the next turn does not file the same gap
  again (T898 collected twelve duplicates before this existed). The pointer is
  VERIFIED against the task's own file on every check: once that task is done
  or skipped - or if it does not exist - the line disappears and the row reads
  as an ordinary due guard again.

  ACKS (T1165). A known-blocked row still FAILS validate; an ack does not.
  `ack -Guard <name> -Task T<id>` (or `parity-tasks.ps1 guard-ack T<id> -Guard
  <name>`, which also journals it into the task) hands one due guard to the
  open task that owns its red. `check` then prints `GUARD ACKED <name> (T<id>)`
  instead of `GUARD DUE`, and that row alone stops counting - every other row
  is still enforced, which is what `-NoGuardDue` could not do. The ack is a
  committed file in docs\design\windows-parity-guard-acks\, verified on every
  check: once its task closes (or never existed) the row is `GUARD DUE` again
  with an `ACK EXPIRED` line naming the task. A green run's `update` deletes
  it. `unack -Guard <name>` removes one by hand.

  WIRED INTO (both deliberately different in force):
    * scripts\go-loop-exec.ps1 claim - go.md step 0, every turn. Reports, never
      fails: a claim that can exit nonzero over a stale stamp would wedge the
      loop, which is the disease, not the cure.
    * scripts\parity-tasks.ps1 validate - go.md step 6, before every commit.
      FAILS, because that is the gate with teeth, and the remedy (run the
      harness, or fix what it caught) is the work this exists to cause.

  THE OTHER QUESTION (T996). `check` can only speak for harnesses that HAVE a
  row. `uncovered` asks the inverse: which top-level test\win32\*.ps1 has none,
  and is not a harness-floor member or a stated exemption ($UncoveredExempt).
  It prints the count and the list, exits 1 while either is non-empty or an
  exemption has gone stale, and is never wired into a gate - the number is the
  deliverable, read at daily triage (go.md step 0.6).

  Since T1015 it asks the same of the shared test libraries (test\win32\lib),
  as a second `LIB COVERAGE` line: a library is covered when a row names it
  EXPLICITLY or a harness-floor member dot-sources it, never by a wildcard,
  because the wildcard rows are corpus sweeps that read a library without
  running it ($LibUncoveredExempt holds the stated-reason exceptions).

  Acceptance: test\win32\guard-due.ps1.

.EXAMPLE
  powershell -NoProfile -File scripts\guard-due.ps1 uncovered
  powershell -NoProfile -File scripts\guard-due.ps1
  powershell -NoProfile -File scripts\guard-due.ps1 check -Json
  powershell -NoProfile -File scripts\guard-due.ps1 update -Guard go-loop
#>
param(
    [Parameter(Position = 0)]
    [ValidateSet('check', 'update', 'list', 'stamp-ci', 'uncovered', 'ack', 'unack')]
    [string]$Action = 'check',

    # Limit to one harness by name. Omitted => every row in the table.
    [string]$Guard,

    # --- ack only (T1165) -------------------------------------------------
    # The OPEN task that owns this guard's red, and an optional line on why.
    [string]$Task,
    [string]$Reason,

    [string]$Repo,
    [switch]$Json,

    # --- stamp-ci only (T1189) --------------------------------------------
    # The GitHub repository to ask. NEVER let `gh` resolve this itself: this
    # repo has `upstream` (ghostty-org/ghostty) as a remote and a bare gh
    # command resolves to it (go.md, step 6.9).
    [string]$Nwo = 'dzearing/ghoztty',

    # The branch whose runs are enumerated. Defaults to the branch the current
    # one PUSHES to (its upstream), else its own name: lane b's local `lane-b`
    # tracks `users/dzearing/windows-amd64`, and CI has never seen `lane-b`.
    [string]$Branch,

    # T1236. Only the CI rows that are DUE right now, and silence (exit 0) when
    # there are none - the shape `go-loop-exec.ps1 claim` asks with every turn,
    # so a current row never costs a `gh` call.
    [switch]$DueOnly,

    # Read the run list from a file instead of calling gh, in the shape
    # `gh run list --json ...` returns (each run may carry its own `jobs`
    # array, as `gh run view --json jobs` returns them). This is how the
    # acceptance harness constructs green and red CI without a build machine:
    # the eligibility rules are the script's own, only the transport is
    # replaced. Also settable as GHOZTTY_GUARD_CI_RUNS_JSON.
    [string]$RunsJsonFile,

    # T1039 escape hatch, for the ONE caller whose subject is stamping itself:
    # `test\win32\guard-due.ps1` drives `update` against a throwaway fixture
    # repo from inside its own unfinished run, so the run-state gate below
    # would refuse the very thing it is measuring. It says so in the output
    # when it is used, because a silent hatch is how a gate stops meaning
    # anything.
    [switch]$IgnoreRunState
)

$ErrorActionPreference = 'Stop'
if (-not $Repo) { $Repo = Split-Path -Parent $PSScriptRoot }

# ---------------------------------------------------------------------------
# The coverage table. One row per harness; adding a row is the whole cost of
# closing this gap for the next harness that grows one.
#
# `Covers` are repo-relative globs. Keep a row to the family the harness is
# ABOUT: a gate that demands a go-loop run every time a shared library moves is
# noise, and noise is how a gate gets ignored. scripts\lib\NativeArgv.ps1 is
# reached transitively from here and is deliberately NOT covered - it has its
# own acceptance (test\win32\cli-argv-fidelity.ps1), which is the same argument
# in the other direction.
#
# Every pattern here must MATCH SOMETHING in this repo (T1227). One that does
# not is not an error you will see: it contributes no files and the row goes on
# reporting CURRENT over the ones that are left, so the guard quietly watches
# less code than it claims to. `check` audits the table for that before it
# reports any verdict; move a file and its entry moves with it.
# ---------------------------------------------------------------------------
$GuardTable = @(
    [pscustomobject]@{
        Name   = 'go-loop'
        Script = 'test\win32\go-loop-guard.ps1'
        Stamp  = 'test\win32\go-loop-guard.stamp.json'
        Covers = @(
            'scripts\go-loop-*.ps1',
            'scripts\loop-session.ps1',
            'scripts\git-commit-guard.ps1',
            'scripts\stamp-merge.ps1',
            'scripts\lib\StampMerge.ps1',
            'scripts\lib\UserAlert.ps1',
            'scripts\lib\DigestState.ps1',
            # T2842/T2966: sections MK and MR - which window the claim marks,
            # and which window is the loop's when the user renamed it.
            'scripts\lib\LoopMark.ps1',
            # T4145: sections H21-H29 - gone vs wedged when +list fails.
            'scripts\lib\AppState.ps1',
            'scripts\githooks\*',
            'test\win32\go-loop-guard.ps1'
        )
    },
    # The stop/resume recovery path (T1478). It shares its code with the guard
    # above, and a shared row would be worse than no row: a green go-loop-guard
    # would stamp away a question it never asked. The 2026-09-09 failure was
    # entirely in the seam between `resume`, the watchdog's re-entry choice and
    # the lock - three files each of which the guard exercises for other
    # reasons - so it gets its own stamp and its own end-to-end run.
    [pscustomobject]@{
        Name   = 'go-loop-resume'
        Script = 'test\win32\go-loop-resume.ps1'
        Stamp  = 'test\win32\go-loop-resume.stamp.json'
        Covers = @(
            'scripts\go-loop-watchdog.ps1',
            'scripts\go-loop-exec.ps1',
            'scripts\go-loop-lock.ps1',
            # T1482: whose session is in the pane - section F.
            'scripts\lib\LoopPaneSession.ps1',
            'test\win32\go-loop-resume.ps1'
        )
    },
    # The ship workflow (T1058): the cutover readiness gate and the per-feature
    # worktree/branch/PR lifecycle. Neither is touched by any lane - one only
    # reads git and the tracker, the other only runs when somebody starts or
    # finishes a feature - so an edit that broke a REFUSAL would be invisible
    # until the day it deleted a worktree holding unpushed work, or opened a
    # pull request against the upstream Ghostty project. The doc is covered too,
    # because section D asserts the workflow is reachable from it and that wiring
    # is what rots first. go.md is deliberately NOT covered: it is edited by
    # almost every process change in the project, so a row for it would leave
    # this harness permanently due, and a gate that is always red is a gate
    # nobody reads. Section D still asserts go.md's wiring on every run.
    [pscustomobject]@{
        Name   = 'ship-workflow'
        Script = 'test\win32\ship-workflow.ps1'
        Stamp  = 'test\win32\ship-workflow.stamp.json'
        Covers = @(
            'scripts\ship-readiness.ps1',
            'scripts\ship-feature.ps1',
            'scripts\pr-review.ps1',
            'test\win32\ship-workflow.ps1',
            'docs\design\windows-parity-ship-workflow.md'
        )
    },
    # The digest's open-PR block (T1059). Nothing runs it but the morning digest,
    # and its two failure modes - a red PR shown as healthy, an unreachable
    # GitHub shown as "none open" - both read as a quiet morning, so an edit
    # that introduced either would never be noticed by using it.
    [pscustomobject]@{
        Name   = 'pr-health'
        Script = 'test\win32\pr-health.ps1'
        Stamp  = 'test\win32\pr-health.stamp.json'
        Covers = @(
            'scripts\pr-health.ps1',
            # T3373: the timeout path's tree kill.
            'scripts\lib\ProcessTree.ps1',
            'test\win32\pr-health.ps1'
        )
    },
    # The digest's blocked-hours sentence (T1488). Like pr-health, only the
    # morning digest runs it, and its failure - a blocked day reported as not
    # blocked - reads as a quiet morning, so nothing else would notice.
    [pscustomobject]@{
        Name   = 'loop-blocked-time'
        Script = 'test\win32\loop-blocked-time.ps1'
        Stamp  = 'test\win32\loop-blocked-time.stamp.json'
        Covers = @(
            'scripts\loop-blocked-time.ps1',
            'test\win32\loop-blocked-time.ps1'
        )
    },
    # The comparison-worktree sweep and the disk floor (T4602). It deletes
    # folders, so the line between "closed task's A/B tree" and "a lane" is the
    # one a regression must not move quietly.
    [pscustomobject]@{
        Name   = 'worktree-sweep'
        Script = 'test\win32\worktree-sweep.ps1'
        Stamp  = 'test\win32\worktree-sweep.stamp.json'
        Covers = @(
            'scripts\worktree-sweep.ps1',
            'scripts\lib\StaleWorktrees.ps1',
            'test\win32\worktree-sweep.ps1'
        )
    },
    # The repo temp\ retention sweep (T4615). It deletes folders too: the line
    # between "a closed task's old film" and "a container, a link, or a folder
    # an open task still names" must not move quietly.
    [pscustomobject]@{
        Name   = 'temp-sweep'
        Script = 'test\win32\temp-sweep.ps1'
        Stamp  = 'test\win32\temp-sweep.stamp.json'
        Covers = @(
            'scripts\temp-sweep.ps1',
            'scripts\lib\TempRetention.ps1',
            'test\win32\temp-sweep.ps1'
        )
    },
    # A live loop waiting on its own background command is DEGRADED, never
    # DOWN (T4620): a DOWN there makes start-go open a second loop window.
    [pscustomobject]@{
        Name   = 'go-loop-health-bg-wait'
        Script = 'test\win32\go-loop-health-bg-wait.ps1'
        Stamp  = 'test\win32\go-loop-health-bg-wait.stamp.json'
        Covers = @(
            'scripts\go-loop-health.ps1',
            'scripts\loop-session.ps1',
            'test\win32\go-loop-health-bg-wait.ps1'
        )
    },
    # Stage 0 of the upstream pull (T957): the upstream remote and the union merge
    # drivers. Neither is exercised by any lane - the remote is git config and
    # the drivers only fire inside a merge - so nothing else would notice a
    # `.gitattributes` edit that stops matching, or an `ensure` that quietly
    # stops repairing. Both failures are invisible until a merge stage needs
    # them, which is the worst possible moment to find out.
    [pscustomobject]@{
        Name   = 'upstream-remote'
        Script = 'test\win32\upstream-remote.ps1'
        Stamp  = 'test\win32\upstream-remote.stamp.json'
        Covers = @(
            'test\win32\upstream-remote.ps1',
            'scripts\upstream-remote.ps1',
            '.gitattributes',
            # T1099: the plan doc IS the input - `check` derives the sha list
            # from it, so a re-cut stage introduces a sha nothing has anchored
            # yet, and the harness is what notices. Without this row the plan
            # could name a new merge point and the gate would stay green over it.
            'docs\design\windows-parity-upstream-pull-plan.md'
        )
    },
    # The pre-flight gate before an upstream pull stage (T1026). Like the row
    # above, nothing exercises it until a stage is attempted - and a gate that
    # stopped refusing would read exactly like a repo that was ready. It parses
    # the plan's stage table, so the plan doc is an input here too.
    [pscustomobject]@{
        Name   = 'upstream-stage'
        Script = 'test\win32\upstream-stage.ps1'
        Stamp  = 'test\win32\upstream-stage.stamp.json'
        Covers = @(
            'test\win32\upstream-stage.ps1',
            'scripts\upstream-stage.ps1',
            'docs\design\windows-parity-upstream-pull-plan.md'
        )
    },
    # The cleanup screen (T1188). It DELETES things on the user's primary
    # machine on the strength of a classification it makes itself, and the two
    # behaviours that keep that safe - the ghost-registration refusal and
    # per-item confirmation - are invisible when broken: a screen that offered
    # `msiexec /x` on {A10466B5-...} would look completely normal right up to
    # the moment it deleted the live install, and an "are you sure" that ignores
    # the answer produces a run that reads as successful. Nothing in the P1-P3
    # floor launches it, so this row is what ties an edit to its harness.
    [pscustomobject]@{
        Name   = 'ghoztty-cleanup'
        Script = 'test\win32\ghoztty-cleanup.ps1'
        Stamp  = 'test\win32\ghoztty-cleanup.stamp.json'
        Covers = @(
            'test\win32\ghoztty-cleanup.ps1',
            'scripts\ghoztty-cleanup.ps1'
        )
    },
    # The other half of Stage 0 (T956): the fork-identity overlay. Same argument
    # as above and one more - this one WRITES to a tree, so the failure mode is
    # not "a merge stage is harder than expected" but "52 upstream files were
    # rewritten by a rule that had quietly gone wrong". The rules are exercised
    # by nothing else, and the plan's appendix that the harness derives its file
    # list from is edited by the daily intake.
    [pscustomobject]@{
        Name   = 'fork-identity'
        Script = 'test\win32\fork-identity.ps1'
        Stamp  = 'test\win32\fork-identity.stamp.json'
        Covers = @(
            'test\win32\fork-identity.ps1',
            'scripts\fork-identity.ps1',
            # T1027: F10 asserts the repo against this ledger, so editing it
            # changes what the harness proves.
            'scripts\fork-identity-coverage.json'
        )
    },
    # The ghoztty:// URL scheme (T1124). The registration is a REGISTRY write
    # the user's shell then obeys, and nothing in the P1-P3 floor launches a GUI
    # to watch it happen: the unit lanes see the scheme name and the command
    # string, never the decision to write them. That is how a release build
    # sitting in `zig-out-release` came to own the user's links for days with
    # every lane green. This row ties that decision - the build-mode split and
    # the source-checkout location gate - to the one harness that measures it.
    [pscustomobject]@{
        Name   = 'url-scheme'
        Script = 'test\win32\url-scheme.ps1'
        Stamp  = 'test\win32\url-scheme.stamp.json'
        Covers = @(
            'test\win32\url-scheme.ps1',
            'src\apprt\win32\url_scheme.zig',
            'src\apprt\win32\source_checkout.zig',
            'src\os\source_checkout.zig',
            'src\apprt\ipc\url_scheme.zig'
        )
    },
    # The REGISTRATION CLASS (T1151): every write a build makes outside its own
    # checkout and state dir - the ghoztty:// handler, the agent Run key, the
    # user PATH, the home hook scripts, the standalone-MSI adoption - and the
    # inventory that names them. The per-site harnesses each prove ONE gate;
    # this one proves the SET is complete, so a new registration added without a
    # gate goes red instead of waiting for a third incident (T1124, T1146).
    [pscustomobject]@{
        Name   = 'registration-sites'
        Script = 'test\win32\registration-sites.ps1'
        Stamp  = 'test\win32\registration-sites.stamp.json'
        Covers = @(
            'test\win32\registration-sites.ps1',
            'docs\design\windows-registration-sites.md',
            'src\os\source_checkout.zig',
            'src\apprt\win32\source_checkout.zig',
            'src\apprt\win32\install_location.zig',
            'src\apprt\win32\url_scheme.zig',
            'src\apprt\win32\LocalAgent.zig',
            'src\apprt\win32\PathInstaller.zig',
            'src\apprt\win32\AgentIntegration.zig',
            'src\remote\agent\adopt.zig'
        )
    },
    # The startup job self-escape (T675): the only harness that proves a
    # pane-launched app respawns itself OUT of a kill-on-close job and
    # survives the teardown that used to kill it mid-refresh. Not in the
    # P1-P3 floor because it needs a real job object; the unit lanes see
    # shouldEscape but never one. (It used to need the interactive desktop
    # too - the escape rode the shell-parent hop - until T674's jobless-donor
    # tier made the escape work with no shell window at all.)
    [pscustomobject]@{
        Name   = 'job-escape-startup'
        Script = 'test\win32\job-escape-startup.ps1'
        Stamp  = 'test\win32\job-escape-startup.stamp.json'
        Covers = @(
            'test\win32\job-escape-startup.ps1',
            'src\apprt\win32\job_escape.zig',
            'src\apprt\win32\job_spawn.zig',
            'src\apprt\win32\job_object.zig',
            # T902: the exact membership probe spans a process boundary - the
            # NAME the agent creates its PTY job under and the name the app
            # opens have to be the same string, and nothing but this harness
            # runs both halves against each other.
            'src\remote\pty_job_name.zig',
            'src\remote\agent\pty_child.zig'
        )
    },
    # The agent's own job report (T1975): the only run that puts a REAL agent
    # inside a kill-on-close job and reads what it wrote into port.json, its
    # stderr and the adopting app's log. The unit lanes see the phrase and the
    # parse, never an agent that is actually jailed.
    [pscustomobject]@{
        Name   = 'agent-job-report'
        Script = 'test\win32\agent-job-report.ps1'
        Stamp  = 'test\win32\agent-job-report.stamp.json'
        Covers = @(
            'test\win32\agent-job-report.ps1',
            'src\apprt\win32\job_object.zig'
        )
    },
    # T1768: the agent family. Each is the only run that scores its behavior by
    # OUTCOME against a real agent - what a pane says, whether a session comes
    # up - where the unit lanes see only the frame or the helper.
    # An ATTACH the agent answers not_found must say so in the pane (T657).
    [pscustomobject]@{
        Name   = 'agent-attach-refused'
        Script = 'test\win32\agent-attach-refused.ps1'
        Stamp  = 'test\win32\agent-attach-refused.stamp.json'
        Covers = @(
            'test\win32\agent-attach-refused.ps1',
            'src\termio\attach_failed_notice.zig'
        )
    },
    # An OPEN the agent refuses fails fast and names the cap (T469), and an
    # agent without the capability degrades to the old timeout.
    [pscustomobject]@{
        Name   = 'agent-open-refused'
        Script = 'test\win32\agent-open-refused.ps1'
        Stamp  = 'test\win32\agent-open-refused.stamp.json'
        Covers = @(
            'test\win32\agent-open-refused.ps1',
            'src\termio\open_failed_notice.zig'
        )
    },
    # 256 dead tombstones must not cost a working pane (T278): the cap lives in
    # session.zig.
    [pscustomobject]@{
        Name   = 'agent-session-cap'
        Script = 'test\win32\agent-session-cap.ps1'
        Stamp  = 'test\win32\agent-session-cap.stamp.json'
        Covers = @(
            'test\win32\agent-session-cap.ps1',
            'src\remote\agent\session.zig'
        )
    },
    # A sandbox runs its own agent lineage beside the box's (T167): the lineage
    # derivation and the single-instance guard it keys.
    [pscustomobject]@{
        Name   = 'agent-instance-lineage'
        Script = 'test\win32\agent-instance-lineage.ps1'
        Stamp  = 'test\win32\agent-instance-lineage.stamp.json'
        Covers = @(
            'test\win32\agent-instance-lineage.ps1',
            'src\remote\agent_lineage.zig',
            'src\remote\agent\single_instance.zig'
        )
    },
    # The agent's named-pipe listener and +sessions over it (T89c).
    [pscustomobject]@{
        Name   = 'agent-pipe'
        Script = 'test\win32\agent-pipe.ps1'
        Stamp  = 'test\win32\agent-pipe.stamp.json'
        Covers = @(
            'test\win32\agent-pipe.ps1',
            'src\remote\pipe_stream.zig',
            'src\cli\sessions.zig'
        )
    },
    # An agent-spawned session gets the interactive user's environment (T42,
    # T358), with the GHOZTTY_USER_ENV=off negative control.
    [pscustomobject]@{
        Name   = 'agent-user-env'
        Script = 'test\win32\agent-user-env.ps1'
        Stamp  = 'test\win32\agent-user-env.stamp.json'
        Covers = @(
            'test\win32\agent-user-env.ps1',
            'src\os\user_env.zig'
        )
    },
    # The local agent spawned OUTSIDE the app's kill-on-close job (T426), and
    # surviving that job's teardown. ADVISORY for the background-blur reason:
    # it is a @user-desktop-launch script (T1238 - the shell-parent escape
    # needs a desktop with a shell window), and go.md forbids opening windows
    # on the user's desktop while they are present, so an unattended turn
    # cannot answer it. Reported as due after a job_spawn edit, never a gate.
    [pscustomobject]@{
        Name     = 'agent-job-escape'
        Script   = 'test\win32\agent-job-escape.ps1'
        Stamp    = 'test\win32\agent-job-escape.stamp.json'
        Advisory = $true
        Covers   = @(
            'test\win32\agent-job-escape.ps1',
            'src\apprt\win32\job_spawn.zig'
        )
    },
    # T1768: the chooser family. Each row names the module where its behavior is
    # decided. MachineChooser.zig appears only where the property lives in that
    # file and nowhere else (the two hover rows: the TME_LEAVE arms are its own
    # window procedures), on the chooser-modeless precedent; the rest leave it
    # out for the reason the chooser-resume row gives.
    # One warm relay connection per remote machine, counted on the relay's own
    # request log (T461).
    [pscustomobject]@{
        Name   = 'chooser-conn-pool'
        Script = 'test\win32\chooser-conn-pool.ps1'
        Stamp  = 'test\win32\chooser-conn-pool.stamp.json'
        Covers = @(
            'test\win32\chooser-conn-pool.ps1',
            'src\apprt\win32\MachineConnectionPool.zig',
            'src\apprt\win32\machine_pool.zig'
        )
    },
    # A session card's Kill hover clears when the pointer leaves the chooser
    # straight from the button (T588): the dialog's TME_LEAVE arm and the
    # roster's hover state it clears.
    [pscustomobject]@{
        Name   = 'chooser-kill-hover'
        Script = 'test\win32\chooser-kill-hover.ps1'
        Stamp  = 'test\win32\chooser-kill-hover.stamp.json'
        Covers = @(
            'test\win32\chooser-kill-hover.ps1',
            'src\apprt\win32\MachineChooser.zig',
            'src\apprt\win32\SessionRoster.zig',
            'src\apprt\win32\session_roster_input.zig',
            'src\apprt\win32\session_roster_paint.zig',
            'src\apprt\win32\session_roster_rows.zig'
        )
    },
    # The Sign Out link's underline clears when the pointer leaves the window
    # straight from the link (T315): the link's subclass proc and the account
    # row it sits in.
    [pscustomobject]@{
        Name   = 'chooser-link-hover'
        Script = 'test\win32\chooser-link-hover.ps1'
        Stamp  = 'test\win32\chooser-link-hover.stamp.json'
        Covers = @(
            'test\win32\chooser-link-hover.ps1',
            'src\apprt\win32\MachineChooser.zig',
            'src\apprt\win32\RelayAccountRow.zig'
        )
    },
    # The per-row "..." menu's shape and its Rename / Remove relay calls
    # (T176), proven by a stateful fake relay's request log.
    [pscustomobject]@{
        Name   = 'chooser-menu'
        Script = 'test\win32\chooser-menu.ps1'
        Stamp  = 'test\win32\chooser-menu.stamp.json'
        Covers = @(
            'test\win32\chooser-menu.ps1',
            'src\apprt\win32\chooser_menu.zig',
            'src\remote\relay_directory.zig'
        )
    },
    # Ctrl+Shift+N opens the chooser wherever the window's focus is - a
    # terminal, a viewer, the bare top-level (T746).
    [pscustomobject]@{
        Name   = 'chooser-open-chord'
        Script = 'test\win32\chooser-open-chord.ps1'
        Stamp  = 'test\win32\chooser-open-chord.stamp.json'
        Covers = @(
            'test\win32\chooser-open-chord.ps1',
            'src\apprt\win32\window_chord.zig'
        )
    },
    # Restore All rebuilds a machine's topology from the AGENT's layout copy
    # (T335), offered only for two or more live sessions.
    [pscustomobject]@{
        Name   = 'chooser-restore-all'
        Script = 'test\win32\chooser-restore-all.ps1'
        Stamp  = 'test\win32\chooser-restore-all.stamp.json'
        Covers = @(
            'test\win32\chooser-restore-all.ps1',
            'src\apprt\win32\RestoreAllLocal.zig',
            'src\apprt\win32\layout_blobs.zig'
        )
    },
    # The local Restore All's own rebuild into an already-running viewer
    # (T486): the arm launch-time restore no longer exercises.
    [pscustomobject]@{
        Name   = 'chooser-restore-all-adopt'
        Script = 'test\win32\chooser-restore-all-adopt.ps1'
        Stamp  = 'test\win32\chooser-restore-all-adopt.stamp.json'
        Covers = @(
            'test\win32\chooser-restore-all-adopt.ps1',
            'src\apprt\win32\RestoreAllLocal.zig'
        )
    },
    # A roster refetch keeps the scroll offset and the cursor (T333).
    [pscustomobject]@{
        Name   = 'chooser-roster-refetch'
        Script = 'test\win32\chooser-roster-refetch.ps1'
        Stamp  = 'test\win32\chooser-roster-refetch.stamp.json'
        Covers = @(
            'test\win32\chooser-roster-refetch.ps1',
            'src\apprt\win32\SessionRoster.zig',
            'src\apprt\win32\session_roster_input.zig',
            'src\apprt\win32\session_roster_paint.zig',
            'src\apprt\win32\session_roster_rows.zig'
        )
    },
    # The session roster end to end: off-thread load, painted cards, Kill, and
    # only actionable rows offered (T318, T1791).
    [pscustomobject]@{
        Name   = 'chooser-sessions'
        Script = 'test\win32\chooser-sessions.ps1'
        Stamp  = 'test\win32\chooser-sessions.stamp.json'
        Covers = @(
            'test\win32\chooser-sessions.ps1',
            'src\apprt\win32\SessionRoster.zig',
            'src\apprt\win32\session_roster_input.zig',
            'src\apprt\win32\session_roster_paint.zig',
            'src\apprt\win32\session_roster_rows.zig',
            'src\apprt\win32\chooser_sessions.zig'
        )
    },
    # T1768: the session family. Each row names the module where its behavior
    # is decided. App.zig and Window.zig are left out on the chooser-family
    # precedent: launch restore and savePlacement's ordering sit there, but a
    # row on a 15k-24k line file would make the harness due on nearly every
    # commit.
    # A persistent pane's +list leaf carries its agent session_id, a viewer's
    # omits it, and the verb answers only once the id is bound (T332, T1612).
    [pscustomobject]@{
        Name   = 'ipc-list-session-id'
        Script = 'test\win32\ipc-list-session-id.ps1'
        Stamp  = 'test\win32\ipc-list-session-id.stamp.json'
        Covers = @(
            'test\win32\ipc-list-session-id.ps1',
            'src\apprt\ipc\list.zig',
            'src\apprt\win32\ipc_session_await.zig'
        )
    },
    # A request the GUI thread is slow to answer is logged with its stage -
    # queued or handling - instead of waiting silently (T2934).
    [pscustomobject]@{
        Name   = 'ipc-stall-report'
        Script = 'test\win32\ipc-stall-report.ps1'
        Stamp  = 'test\win32\ipc-stall-report.stamp.json'
        Covers = @(
            'test\win32\ipc-stall-report.ps1',
            'src\apprt\win32\ipc_stall_report.zig'
        )
    },
    # A +rearrange that drops a pane ENDS its session; one that keeps every
    # pane ends none (T128): the swap and the sessionSpared rule.
    [pscustomobject]@{
        Name   = 'rearrange-session-drop'
        Script = 'test\win32\rearrange-session-drop.ps1'
        Stamp  = 'test\win32\rearrange-session-drop.stamp.json'
        Covers = @(
            'test\win32\rearrange-session-drop.ps1',
            'src\apprt\win32\LayoutUndo.zig',
            'src\apprt\win32\agent_recovery.zig'
        )
    },
    # A user close of a pane/window CLOSEs its session while an app exit
    # DETACHes it (T89e): the per-pane close intent and the backend teardown
    # that reads it.
    [pscustomobject]@{
        Name   = 'session-close'
        Script = 'test\win32\session-close.ps1'
        Stamp  = 'test\win32\session-close.stamp.json'
        Covers = @(
            'test\win32\session-close.ps1',
            'src\apprt\win32\PaneView.zig',
            'src\termio\Remote.zig'
        )
    },
    # A crash plus a lost manifest still restores every window from the
    # AGENT's layouts and adopts them back (T194): the reconcile union, the
    # blob decode and the retry bookkeeping.
    [pscustomobject]@{
        Name   = 'session-crash-recover'
        Script = 'test\win32\session-crash-recover.ps1'
        Stamp  = 'test\win32\session-crash-recover.stamp.json'
        Covers = @(
            'test\win32\session-crash-recover.ps1',
            'src\apprt\win32\session_layout.zig',
            'src\apprt\win32\layout_blobs.zig',
            'src\apprt\win32\restore_retry.zig'
        )
    },
    # A kill right after a drag-resize restores the NEW frame (T220): the
    # manifest frame and the placement memory written beside it.
    [pscustomobject]@{
        Name   = 'session-layout-geometry-race'
        Script = 'test\win32\session-layout-geometry-race.ps1'
        Stamp  = 'test\win32\session-layout-geometry-race.stamp.json'
        Covers = @(
            'test\win32\session-layout-geometry-race.ps1',
            'src\apprt\win32\session_layout.zig',
            'src\apprt\win32\window_memory.zig'
        )
    },
    # Panes OPEN under the local agent, and fall back to exec when persistence
    # is off or the agent cannot be reached (T89d, T99): find-or-spawn.
    [pscustomobject]@{
        Name   = 'session-open'
        Script = 'test\win32\session-open.ps1'
        Stamp  = 'test\win32\session-open.stamp.json'
        Covers = @(
            'test\win32\session-open.ps1',
            'src\apprt\win32\LocalAgent.zig'
        )
    },
    # The end-to-end persistence soak (T89i, T114/T115): crash-kill re-attach
    # with exact topology, winsize, flood gap-fill and the storm IPC bounds.
    [pscustomobject]@{
        Name   = 'session-persistence'
        Script = 'test\win32\session-persistence.ps1'
        Stamp  = 'test\win32\session-persistence.stamp.json'
        Covers = @(
            'test\win32\session-persistence.ps1',
            'src\apprt\win32\session_layout.zig',
            'src\termio\Remote.zig',
            'src\remote\agent\session.zig'
        )
    },
    # The manifest is written as the topology changes, and a relaunch
    # re-ATTACHes the same sessions with their names, scrollback, titles and
    # tints (T89f, T3176).
    [pscustomobject]@{
        Name   = 'session-reattach'
        Script = 'test\win32\session-reattach.ps1'
        Stamp  = 'test\win32\session-reattach.stamp.json'
        Covers = @(
            'test\win32\session-reattach.ps1',
            'src\apprt\win32\session_layout.zig',
            'src\termio\Remote.zig'
        )
    },
    # A restored pane is LIVE, not a painted photograph (T532): the resume
    # point clamped to the agent's stream head, and the alt-screen ATTACH
    # branch that skips the ring replay.
    [pscustomobject]@{
        Name   = 'session-reattach-zombie'
        Script = 'test\win32\session-reattach-zombie.ps1'
        Stamp  = 'test\win32\session-reattach-zombie.stamp.json'
        Covers = @(
            'test\win32\session-reattach-zombie.ps1',
            'src\remote\connection.zig',
            'src\remote\connection_link.zig',
            'src\remote\connection_types.zig',
            'src\remote\connection_push.zig',
            'src\remote\connection_requests.zig',
            'src\remote\connection_attach.zig',
            'src\remote\connection_panes.zig',
            'src\remote\connection_rpc.zig',
            'src\remote\connection_io.zig',
            'src\remote\agent\server.zig',
            'src\remote\agent\server_io.zig',
            'src\remote\agent\server_open_attach.zig',
            'src\remote\agent\server_session_verbs.zig',
            'src\remote\agent\server_roster.zig',
            'src\remote\agent\server_relaunch.zig',
            'src\remote\agent\server_pumps.zig',
            'src\remote\agent\server_viewer_proc.zig'
        )
    },
    # Restore round-trips a window's maximized state and normal rect as one
    # placement (T748).
    [pscustomobject]@{
        Name   = 'session-restore-maximized'
        Script = 'test\win32\session-restore-maximized.ps1'
        Stamp  = 'test\win32\session-restore-maximized.stamp.json'
        Covers = @(
            'test\win32\session-restore-maximized.ps1',
            'src\apprt\win32\window_placement.zig'
        )
    },
    # `+sessions --agent` reports the RUNNING agent build as not_running /
    # current / stale / newer (T662): the shared staleness rule and the verb.
    [pscustomobject]@{
        Name   = 'sessions-agent-build'
        Script = 'test\win32\sessions-agent-build.ps1'
        Stamp  = 'test\win32\sessions-agent-build.stamp.json'
        Covers = @(
            'test\win32\sessions-agent-build.ps1',
            'src\remote\agent_build.zig',
            'src\cli\sessions.zig'
        )
    },
    # A relaunch re-attaches on the WP-D3 delta path from the recorded
    # snapshot offset, and the snapshot drops the live input modes (T109,
    # T1055/T1066/T1067).
    [pscustomobject]@{
        Name   = 'session-snapshot-reattach'
        Script = 'test\win32\session-snapshot-reattach.ps1'
        Stamp  = 'test\win32\session-snapshot-reattach.stamp.json'
        Covers = @(
            'test\win32\session-snapshot-reattach.ps1',
            'src\termio\session_snapshot.zig',
            'src\termio\Remote.zig',
            'src\remote\agent\grid_snapshot.zig'
        )
    },
    # T1768: the ipc family. Same precedent as the session family: App.zig,
    # Window.zig and core src\Surface.zig are left out (each moves for a
    # hundred reasons the harness does not score), so a row names the module
    # where its verb's behavior is decided. ipc-fake-server.ps1 is a helper,
    # not a harness - it is covered through ipc-timeout's row below and
    # exempted in $UncoveredExempt.
    # A child exit keeps the pane with the in-terminal notice (clean) or the
    # rich diagnostic (abnormal), and a REAL key closes the waited pane (T65).
    [pscustomobject]@{
        Name   = 'ipc-child-exited'
        Script = 'test\win32\ipc-child-exited.ps1'
        Stamp  = 'test\win32\ipc-child-exited.stamp.json'
        Covers = @(
            'test\win32\ipc-child-exited.ps1',
            'src\apprt\win32\Surface.zig',
            'src\termio\Remote.zig'
        )
    },
    # A `--command=` pane lands at a LIVE shell: the per-flavor keep-alive
    # wrap is sent as OPEN.argv to the agent (T468).
    [pscustomobject]@{
        Name   = 'ipc-command-keepalive'
        Script = 'test\win32\ipc-command-keepalive.ps1'
        Stamp  = 'test\win32\ipc-command-keepalive.stamp.json'
        Covers = @(
            'test\win32\ipc-command-keepalive.ps1',
            'src\apprt\win32\IpcHandlers.zig',
            'src\apprt\win32\Surface.zig',
            'src\termio\Remote.zig'
        )
    },
    # A CLI run inside a pane drives the instance that owns the pane: the
    # baked $GHOZTTY_IPC_SOCKET, the client preferring it, and the server
    # never binding an inherited value (T118).
    [pscustomobject]@{
        Name   = 'ipc-instance-addressability'
        Script = 'test\win32\ipc-instance-addressability.ps1'
        Stamp  = 'test\win32\ipc-instance-addressability.stamp.json'
        Covers = @(
            'test\win32\ipc-instance-addressability.ps1',
            'src\apprt\ipc.zig',
            'src\os\ipc_client.zig',
            'src\os\env.zig',
            'src\apprt\win32\IpcServer.zig'
        )
    },
    # `+read` of an empty pane answers exit 0 with empty output, and every
    # failure names a different state (T181).
    [pscustomobject]@{
        Name   = 'ipc-read-race'
        Script = 'test\win32\ipc-read-race.ps1'
        Stamp  = 'test\win32\ipc-read-race.stamp.json'
        Covers = @(
            'test\win32\ipc-read-race.ps1',
            'src\cli\read.zig',
            'src\apprt\ipc\read_tail.zig',
            'src\apprt\ipc\verbs.zig',
            'src\apprt\win32\ipc_capture.zig'
        )
    },
    # +new-remote-window over direct TCP to a loopback agent: dial, round
    # trip, forwarded --command, dial-failure and protocol-skew errors (T20,
    # T628, T704).
    [pscustomobject]@{
        Name   = 'ipc-remote'
        Script = 'test\win32\ipc-remote.ps1'
        Stamp  = 'test\win32\ipc-remote.stamp.json'
        Covers = @(
            'test\win32\ipc-remote.ps1',
            'src\cli\new_remote_window.zig',
            'src\apprt\win32\ipc_remote_dial.zig',
            'src\apprt\win32\dial_failure.zig'
        )
    },
    # `+send-keys --keys-file=` reaches the pane byte-exact, against a
    # positional-argument negative control (T210).
    [pscustomobject]@{
        Name   = 'ipc-send-keys-fidelity'
        Script = 'test\win32\ipc-send-keys-fidelity.ps1'
        Stamp  = 'test\win32\ipc-send-keys-fidelity.stamp.json'
        Covers = @(
            'test\win32\ipc-send-keys-fidelity.ps1',
            'src\cli\send_keys.zig',
            'src\apprt\ipc\args.zig'
        )
    },
    # The app answers IPC while it is still restoring (T188): the GUI pump
    # and the deferred resolve that serve requests mid-restore.
    [pscustomobject]@{
        Name   = 'ipc-startup-latency'
        Script = 'test\win32\ipc-startup-latency.ps1'
        Stamp  = 'test\win32\ipc-startup-latency.stamp.json'
        Covers = @(
            'test\win32\ipc-startup-latency.ps1',
            'src\apprt\win32\gui_pump.zig',
            'src\apprt\win32\resolve_defer.zig',
            'src\apprt\win32\LocalAgent.zig'
        )
    },
    # `+new-window --target=<existing>` focuses it and says which flags it
    # dropped, but the CLI's implicit cwd never triggers the note (T135).
    [pscustomobject]@{
        Name   = 'ipc-target-exists-note'
        Script = 'test\win32\ipc-target-exists-note.ps1'
        Stamp  = 'test\win32\ipc-target-exists-note.stamp.json'
        Covers = @(
            'test\win32\ipc-target-exists-note.ps1',
            'src\cli\new_window.zig',
            'src\cli\verb_flags.zig',
            'src\apprt\ipc\server.zig',
            'src\apprt\win32\IpcHandlers.zig',
            'src\os\ipc_client.zig'
        )
    },
    # A verb whose peer never answers gives up inside its bound and says why;
    # slow is announced, not mistaken for dead (T755). The wedged peer is
    # ipc-fake-server.ps1 -Wedge, so the helper is covered here.
    [pscustomobject]@{
        Name   = 'ipc-timeout'
        Script = 'test\win32\ipc-timeout.ps1'
        Stamp  = 'test\win32\ipc-timeout.stamp.json'
        Covers = @(
            'test\win32\ipc-timeout.ps1',
            'test\win32\ipc-fake-server.ps1',
            'src\os\ipc_timeout.zig',
            'src\os\ipc_client.zig',
            'src\apprt\win32\ipc_pipe_io.zig'
        )
    },
    # CLI verbs keep answering while a pane streams heavily (T53a), through
    # the listener accept pool (T111b). The wakeup coalescing itself sits in
    # App.zig, left out on the precedent above.
    [pscustomobject]@{
        Name   = 'ipc-under-load'
        Script = 'test\win32\ipc-under-load.ps1'
        Stamp  = 'test\win32\ipc-under-load.stamp.json'
        Covers = @(
            'test\win32\ipc-under-load.ps1',
            'src\apprt\win32\IpcServer.zig'
        )
    },
    # T1768: the viewer family. ViewerPane.zig (14k lines) is left out the
    # way Window.zig is for the window rows: it moves for a hundred reasons
    # none of these harnesses score, so each row names the module where its
    # feature is decided.
    # git-status: / git-diff: panes (T463, T817): the file list, a bad revspec
    # reported rather than swallowed, the poll, +reload, and the nav bar's
    # previous/next-change and remembered layout toggle.
    [pscustomobject]@{
        Name   = 'viewer-diff'
        Script = 'test\win32\viewer-diff.ps1'
        Stamp  = 'test\win32\viewer-diff.stamp.json'
        Covers = @(
            'test\win32\viewer-diff.ps1',
            'src\apprt\win32\viewer_diff.zig',
            'src\apprt\win32\ViewerDiffProbe.zig',
            # The repo-root lookup a diff pane runs git against (T3962 moved
            # it here when the worktree-provenance harnesses went).
            'src\apprt\win32\viewer_worktree.zig',
            'src\apprt\win32\git_run.zig',
            'src\apprt\win32\viewer_prefs.zig',
            'src\apprt\win32\ViewerNavBar.zig',
            'src\viewer\diff.js'
        )
    },
    # A .html file renders as a live page (T601): relative assets, live
    # reload, real content types for a page's assets (T750) and seekable
    # media through Range requests (T1580).
    [pscustomobject]@{
        Name   = 'viewer-html'
        Script = 'test\win32\viewer-html.ps1'
        Stamp  = 'test\win32\viewer-html.stamp.json'
        Covers = @(
            'test\win32\viewer-html.ps1',
            'src\apprt\win32\ViewerResourceServe.zig',
            'src\apprt\win32\viewer_range.zig',
            'src\apprt\win32\viewer_watcher.zig',
            'src\apprt\win32\viewer_pane_html.zig',
            'src\apprt\win32\viewer_content.zig'
        )
    },
    # Back from an in-pane website returns to the local .html page it came
    # from, with that page's own read grant and no more (T4674).
    [pscustomobject]@{
        Name   = 'viewer-html-back'
        Script = 'test\win32\viewer-html-back.ps1'
        Stamp  = 'test\win32\viewer-html-back.stamp.json'
        Covers = @(
            'test\win32\viewer-html-back.ps1',
            'src\apprt\win32\viewer_html_history.zig',
            'src\apprt\win32\viewer_pane_html.zig',
            'src\apprt\win32\viewer_pane_links.zig'
        )
    },
    # GHOZTTY_VIEWER_COMP=1 hosts a viewer's page as a visual in the window's
    # pane layer and forwards the host window's mouse to it (T4077), with its
    # address band as a visual in front of it in the same commit (T4078), and
    # a mirror of the host showing its open cards over the page (T4084).
    [pscustomobject]@{
        Name   = 'viewer-comp'
        Script = 'test\win32\viewer-comp.ps1'
        Stamp  = 'test\win32\viewer-comp.stamp.json'
        Covers = @(
            'test\win32\viewer-comp.ps1',
            'src\apprt\win32\viewer_comp.zig',
            'src\apprt\win32\viewer_band_comp.zig',
            'src\apprt\win32\viewer_cards_comp.zig'
        )
    },
    # T4659: each split viewer's page follows its host across a workspace
    # switch and resize. Hero sizes all pages alike but clips hidden ones.
    [pscustomobject]@{
        Name   = 'viewer-split-width'
        Script = 'test\win32\viewer-split-width.ps1'
        Stamp  = 'test\win32\viewer-split-width.stamp.json'
        Covers = @(
            'test\win32\viewer-split-width.ps1',
            'src\apprt\win32\ViewerPane.zig',
            'src\apprt\win32\window_pane_handoff.zig',
            'src\apprt\win32\window_stack_slide.zig',
            'src\apprt\win32\window_layout.zig',
            'src\apprt\win32\window_resize.zig',
            'src\apprt\win32\window_hero.zig',
            'src\apprt\win32\viewer_comp.zig',
            'src\viewer\image.js'
        )
    },
    # T4696: a page split into a parked workspace must not stop later glides there.
    [pscustomobject]@{
        Name   = 'viewer-parked-split'
        Script = 'test\win32\viewer-parked-split.ps1'
        Stamp  = 'test\win32\viewer-parked-split.stamp.json'
        Covers = @(
            'test\win32\viewer-parked-split.ps1',
            'src\apprt\win32\frame_clock.zig',
            'src\apprt\win32\FrameClock.zig',
            'src\apprt\win32\pane_arrival_comp.zig',
            'src\apprt\win32\window_pane_handoff.zig',
            'src\apprt\win32\window_stack_slide.zig'
        )
    },
    # T4672: Back and Forward after a same-pane PNG, before and after a switch.
    [pscustomobject]@{
        Name   = 'viewer-image-back-repaint'
        Script = 'test\win32\viewer-image-back-repaint.ps1'
        Stamp  = 'test\win32\viewer-image-back-repaint.stamp.json'
        Covers = @(
            'test\win32\viewer-image-back-repaint.ps1',
            'src\apprt\win32\ViewerNavBar.zig',
            'src\apprt\win32\ViewerPane.zig',
            'src\apprt\win32\viewer_pane_links.zig',
            'src\apprt\win32\window_pane_handoff.zig'
        )
    },
    # A window.open() popup with no URL or a non-web scheme becomes its own
    # ghoztty window whose viewer pane IS the popup (T163).
    [pscustomobject]@{
        Name   = 'viewer-popup'
        Script = 'test\win32\viewer-popup.ps1'
        Stamp  = 'test\win32\viewer-popup.stamp.json'
        Covers = @(
            'test\win32\viewer-popup.ps1',
            'src\apprt\win32\viewer_popup.zig'
        )
    },
    # The nav bar's Reveal in File Explorer button (T1802) and every button's
    # tooltip rect (T639). Was `viewer-worktree` until T3962 deleted the
    # worktree provenance and the feedback button it also proved.
    [pscustomobject]@{
        Name   = 'viewer-nav-buttons'
        Script = 'test\win32\viewer-nav-buttons.ps1'
        Stamp  = 'test\win32\viewer-nav-buttons.stamp.json'
        Covers = @(
            'test\win32\viewer-nav-buttons.ps1',
            'src\apprt\win32\ViewerNavBar.zig',
            'src\apprt\win32\viewer_nav_layout.zig'
        )
    },
    # A viewer pane never gets the unfocused-split dim, and focus moving into
    # one still moves the dim onto the terminal (T1809).
    [pscustomobject]@{
        Name   = 'split-dim-viewer'
        Script = 'test\win32\split-dim-viewer.ps1'
        Stamp  = 'test\win32\split-dim-viewer.stamp.json'
        Covers = @(
            'src\apprt\win32\window_overlays.zig',
            'test\win32\split-dim-viewer.ps1',
            'src\apprt\win32\DimOverlay.zig',
            'src\apprt\win32\dim_math.zig'
        )
    },
    # T1768: the window family. Window.zig and App.zig are left out for the
    # same reason as the session and ipc families.
    # +list reports the ACTIVE window as focused, and an untargeted verb lands
    # there, on a background desktop with no foreground window (T215).
    [pscustomobject]@{
        Name   = 'window-active'
        Script = 'test\win32\window-active.ps1'
        Stamp  = 'test\win32\window-active.stamp.json'
        Covers = @(
            'test\win32\window-active.ps1',
            'src\apprt\win32\window_active.zig'
        )
    },
    # --color / --split-color tints, split inheritance, and the context
    # menu's Background Color picker (T67, T2310).
    [pscustomobject]@{
        Name   = 'window-color'
        Script = 'test\win32\window-color.ps1'
        Stamp  = 'test\win32\window-color.stamp.json'
        Covers = @(
            'test\win32\window-color.ps1',
            'src\apprt\win32\IpcHandlers.zig',
            'src\apprt\win32\context_menu.zig'
        )
    },
    # A window that ignores WM_CLOSE / WM_SYSCOMMAND is blocked by the close
    # confirmation's modal, not broken (T255).
    [pscustomobject]@{
        Name   = 'window-modal-block'
        Script = 'test\win32\window-modal-block.ps1'
        Stamp  = 'test\win32\window-modal-block.stamp.json'
        Covers = @(
            'test\win32\window-modal-block.ps1',
            'src\apprt\win32\ConfirmDialog.zig',
            'src\apprt\win32\confirm_dialog_layout.zig',
            'src\apprt\win32\confirm_dialog_window.zig'
        )
    },
    # Auto window-N names stay unique across a session restore (T121).
    [pscustomobject]@{
        Name   = 'window-name-restore'
        Script = 'test\win32\window-name-restore.ps1'
        Stamp  = 'test\win32\window-name-restore.stamp.json'
        Covers = @(
            'test\win32\window-name-restore.ps1',
            'src\apprt\win32\IpcRegistry.zig',
            'src\apprt\win32\session_layout.zig'
        )
    },
    # A GUI script's window geometry does not depend on run order (T267):
    # the test desktop clears the placement memory before every launch.
    [pscustomobject]@{
        Name   = 'window-placement-isolation'
        Script = 'test\win32\window-placement-isolation.ps1'
        Stamp  = 'test\win32\window-placement-isolation.stamp.json'
        Covers = @(
            'test\win32\window-placement-isolation.ps1',
            'test\win32\lib\TestDesktop.ps1',
            'src\apprt\win32\window_memory.zig'
        )
    },
    # New windows remember the last user-chosen size, and only user-driven
    # changes write that memory (T85).
    [pscustomobject]@{
        Name   = 'window-size-memory'
        Script = 'test\win32\window-size-memory.ps1'
        Stamp  = 'test\win32\window-size-memory.stamp.json'
        Covers = @(
            'test\win32\window-size-memory.ps1',
            'src\apprt\win32\window_memory.zig'
        )
    },
    # T1768: the CLI and launch family. App.zig, Window.zig, Surface.zig and
    # Config.zig are left out the way they are for every other family: each
    # row names the focused module where its behavior is decided, so a
    # GUI-launching harness is not due on nearly every commit.
    # `+new-window` with no running instance auto-launches the GUI in the
    # directory it was asked for, not the launcher's (T132, the loop-killer).
    [pscustomobject]@{
        Name   = 'auto-launch-cwd'
        Script = 'test\win32\auto-launch-cwd.ps1'
        Stamp  = 'test\win32\auto-launch-cwd.stamp.json'
        Covers = @(
            'test\win32\auto-launch-cwd.ps1',
            'src\apprt\ipc\args.zig',
            'src\os\cli_launch.zig'
        )
    },
    # Launching ghoztty from a shell opens where you stood (T506): the
    # command-line detection the `working-directory = inherit` default keys on.
    [pscustomobject]@{
        Name   = 'cli-launch-cwd'
        Script = 'test\win32\cli-launch-cwd.ps1'
        Stamp  = 'test\win32\cli-launch-cwd.stamp.json'
        Covers = @(
            'test\win32\cli-launch-cwd.ps1',
            'src\os\cli_launch.zig',
            'src\os\homedir.zig'
        )
    },
    # CLI output survives a PowerShell `>` redirect through the ghoztty.com
    # console twin (T245): the twin's relaunch logic and the build step that
    # flips its PE subsystem.
    [pscustomobject]@{
        Name   = 'cli-shim-redirect'
        Script = 'test\win32\cli-shim-redirect.ps1'
        Stamp  = 'test\win32\cli-shim-redirect.stamp.json'
        Covers = @(
            'test\win32\cli-shim-redirect.ps1',
            'src\cli\com_shim.zig',
            'src\build\patch_subsystem_main.zig',
            'src\build\GhosttyExe.zig'
        )
    },
    # The side-by-side install's stable launcher (T4117, T4088 step 1): which
    # app-<v> folder it runs and the byte-for-byte command line it hands on.
    [pscustomobject]@{
        Name   = 'sbs-launcher'
        Script = 'test\win32\sbs-launcher.ps1'
        Stamp  = 'test\win32\sbs-launcher.stamp.json'
        Covers = @(
            'test\win32\sbs-launcher.ps1',
            'src\apprt\win32\sbs_layout.zig',
            'src\apprt\win32\sbs_launcher_main.zig',
            'src\build\GhosttyLauncher.zig'
        )
    },
    # The side-by-side update's install step (T4118, T4088 step 2): extract to
    # app-<v>.partial, check, promote, flip current.json; a killed extract or a
    # bad payload leaves the old version current.
    [pscustomobject]@{
        Name   = 'sbs-apply'
        Script = 'test\win32\sbs-apply.ps1'
        Stamp  = 'test\win32\sbs-apply.stamp.json'
        Covers = @(
            'test\win32\sbs-apply.ps1',
            'src\apprt\win32\held_file.zig',
            'src\apprt\win32\update_sbs.zig',
            'src\apprt\win32\sbs_layout.zig'
        )
    },
    # The app taking an update BY the side-by-side path (T4155): from app-<v>
    # the check picks the portable ZIP, the download must match the published
    # SHA-256, apply runs while the app is up, and the relaunch goes through the
    # root launcher. App.zig is out for the usual reason.
    [pscustomobject]@{
        Name   = 'sbs-update'
        Script = 'test\win32\sbs-update.ps1'
        Stamp  = 'test\win32\sbs-update.stamp.json'
        Covers = @(
            'test\win32\sbs-update.ps1',
            'src\apprt\win32\held_file.zig',
            'src\apprt\win32\sbs_apply_job.zig',
            'src\apprt\win32\update_apply.zig',
            'src\apprt\win32\update_sbs.zig',
            'src\apprt\win32\update_install.zig',
            'src\apprt\win32\relaunch_guard.zig'
        )
    },
    # A portable (unzipped) copy updates its own folder by converting it to
    # the side-by-side layout, and puts it back on any failure (T3403).
    [pscustomobject]@{
        Name   = 'portable-update'
        Script = 'test\win32\portable-update.ps1'
        Stamp  = 'test\win32\portable-update.stamp.json'
        Covers = @(
            'test\win32\portable-update.ps1',
            'src\apprt\win32\held_file.zig',
            'src\apprt\win32\sbs_apply_job.zig',
            'src\apprt\win32\portable_migrate.zig',
            'src\apprt\win32\update_sbs.zig',
            'src\apprt\win32\app_update_apply.zig'
        )
    },
    # Under the side-by-side install, registrations name the stable root
    # launcher, never app-<v> (T4119): the agent Run value and the ghoztty://
    # handler, with a control that removes the launchers.
    [pscustomobject]@{
        Name   = 'sbs-registrations'
        Script = 'test\win32\sbs-registrations.ps1'
        Stamp  = 'test\win32\sbs-registrations.stamp.json'
        Covers = @(
            'test\win32\sbs-registrations.ps1',
            'src\os\self_exe.zig',
            'src\os\sbs_root.zig',
            'src\apprt\win32\url_scheme.zig',
            'src\apprt\win32\PathInstaller.zig',
            'src\apprt\win32\install_location.zig'
        )
    },
    # An MSI-installed root converted to the side-by-side layout in place, its
    # Windows Installer product retired (T4164): one Apps and Features row, the
    # shortcut and PATH on the root launcher, and a failed msiexec that puts
    # the MSI install back. Installs a real published MSI (throwaway identity).
    # Section S runs Ghoztty-Setup.exe over the same MSI install, which
    # converts it the same way (T4167), so the setup's entry point is here too.
    [pscustomobject]@{
        Name   = 'msi-migrate'
        Script = 'test\win32\msi-migrate.ps1'
        Stamp  = 'test\win32\msi-migrate.stamp.json'
        Covers = @(
            'test\win32\msi-migrate.ps1',
            'src\apprt\win32\msi_migrate.zig',
            'src\apprt\win32\setup_main.zig'
        )
    },
    # The MSI-installed app takes the migration as its next update (T4165): the
    # check picks the portable ZIP from an MSI root, the app migrates itself,
    # relaunches through the root launcher with the agent still alive, and a
    # later start sweeps the aside files and finishes a stopped placement.
    # Installs a real published MSI (throwaway identity). App.zig is out for
    # the usual reason.
    [pscustomobject]@{
        Name   = 'msi-update'
        Script = 'test\win32\msi-update.ps1'
        Stamp  = 'test\win32\msi-update.stamp.json'
        Covers = @(
            'test\win32\msi-update.ps1',
            'src\apprt\win32\held_file.zig',
            'src\apprt\win32\msi_migrate.zig',
            'src\apprt\win32\update_sbs.zig'
        )
    },
    # Ghoztty-Setup.exe lays out the side-by-side install and its uninstall
    # takes all of it back out (T4157): root launchers, app-<v>, shortcut,
    # PATH, Apps and Features, and the refusal over a root no product claims.
    [pscustomobject]@{
        Name   = 'setup-sbs'
        Script = 'test\win32\setup-sbs.ps1'
        Stamp  = 'test\win32\setup-sbs.stamp.json'
        Covers = @(
            'test\win32\setup-sbs.ps1',
            'src\apprt\win32\setup_sbs.zig',
            'src\apprt\win32\setup_main.zig',
            'src\build\GhosttySetup.zig',
            'src\os\path_env.zig'
        )
    },
    # The frozen PTY holder image (T4120, T4088 step 4): under the side-by-side
    # layout a session's holder runs from <root>\holder\, so an update can
    # delete the old app-<v> folder while every shell lives on.
    [pscustomobject]@{
        Name   = 'sbs-holder'
        Script = 'test\win32\sbs-holder.ps1'
        Stamp  = 'test\win32\sbs-holder.stamp.json'
        Covers = @(
            'test\win32\sbs-holder.ps1',
            'src\remote\agent\holder_image.zig',
            'src\remote\agent\pty_holder_child.zig'
        )
    },
    # Process identity under the side-by-side layout (T4159): the root launcher
    # shares the agent's name and waits on it, so every kill gate must pick
    # the app-<v> agent and never the launcher, and ending the agent ends it.
    [pscustomobject]@{
        Name   = 'sbs-identity'
        Script = 'test\win32\sbs-identity.ps1'
        Stamp  = 'test\win32\sbs-identity.stamp.json'
        Covers = @(
            'test\win32\sbs-identity.ps1',
            'src\os\sbs_root.zig',
            'src\apprt\win32\agent_upgrade.zig',
            'src\remote\agent\single_instance.zig',
            'src\apprt\win32\sbs_launcher_main.zig'
        )
    },
    # A new window opens in the focused pane's directory, never System32,
    # under session persistence (T144/T185): the CLI verb, the home fallback,
    # the config template self-heal and the agent-side cwd forwarding.
    [pscustomobject]@{
        Name   = 'new-window-cwd'
        Script = 'test\win32\new-window-cwd.ps1'
        Stamp  = 'test\win32\new-window-cwd.stamp.json'
        Covers = @(
            'test\win32\new-window-cwd.ps1',
            'src\cli\new_window.zig',
            'src\os\homedir.zig',
            'src\config\file_load.zig'
        )
    },
    # A local tab or split does not re-run the parent's `--command` but does
    # inherit its cwd (T148). The rule itself sits in Window.zig, left out as
    # above; the row holds the split path that resolves the parent's live cwd.
    [pscustomobject]@{
        Name   = 'local-split-no-command-rerun'
        Script = 'test\win32\local-split-no-command-rerun.ps1'
        Stamp  = 'test\win32\local-split-no-command-rerun.stamp.json'
        Covers = @(
            'test\win32\local-split-no-command-rerun.ps1',
            'src\apprt\win32\IpcHandlers.zig'
        )
    },
    # `+send-keys` text then a key arrives as a framed paste plus a bare CR
    # (T428/T658), byte-exact from an in-pane raw capture.
    [pscustomobject]@{
        Name   = 'send-keys-bracketed'
        Script = 'test\win32\send-keys-bracketed.ps1'
        Stamp  = 'test\win32\send-keys-bracketed.stamp.json'
        Covers = @(
            'test\win32\send-keys-bracketed.ps1',
            'src\cli\send_keys.zig',
            'src\apprt\ipc\segments.zig',
            'src\apprt\win32\IpcHandlers.zig'
        )
    },
    # Every pane has a stable UUID: exported as $GHOZTTY_PANE_ID, reported by
    # `+list`, accepted by every --target, and kept across re-attach (T113).
    [pscustomobject]@{
        Name   = 'pane-id'
        Script = 'test\win32\pane-id.ps1'
        Stamp  = 'test\win32\pane-id.stamp.json'
        Covers = @(
            'test\win32\pane-id.ps1',
            'src\apprt\ipc\pane_id.zig',
            'src\apprt\ipc\target_lookup.zig',
            'src\apprt\win32\IpcRegistry.zig'
        )
    },
    # A reused --target name never silently probes last run's pane (T248):
    # the test-state reset and per-run endpoint every other harness relies on.
    [pscustomobject]@{
        Name   = 'target-staleness'
        Script = 'test\win32\target-staleness.ps1'
        Stamp  = 'test\win32\target-staleness.stamp.json'
        Covers = @(
            'test\win32\target-staleness.ps1',
            'test\win32\lib\CleanSlate.ps1',
            'test\win32\lib\Isolation.ps1'
        )
    },
    # The command palette dispatches off the shared command registry (T189),
    # including a command that reached it only through the registry.
    [pscustomobject]@{
        Name   = 'command-registry'
        Script = 'test\win32\command-registry.ps1'
        Stamp  = 'test\win32\command-registry.stamp.json'
        Covers = @(
            'test\win32\command-registry.ps1',
            'src\apprt\win32\commands.zig'
        )
    },
    # T3751: the palette's "... with Shell" rows open a second step listing the
    # installed shells, and the pick opens a tab/window/split on that shell.
    [pscustomobject]@{
        Name   = 'palette-shell-pick'
        Script = 'test\win32\palette-shell-pick.ps1'
        Stamp  = 'test\win32\palette-shell-pick.stamp.json'
        Covers = @(
            'test\win32\palette-shell-pick.ps1',
            'src\apprt\win32\commands.zig',
            'src\apprt\win32\settings_controls.zig'
        )
    },
    # A broken config raises a visible, dark Configuration Errors dialog at
    # startup and on reload, and a clean one raises nothing (T69).
    [pscustomobject]@{
        Name   = 'config-errors'
        Script = 'test\win32\config-errors.ps1'
        Stamp  = 'test\win32\config-errors.stamp.json'
        Covers = @(
            'test\win32\config-errors.ps1',
            'src\apprt\win32\ConfirmDialog.zig',
            'src\apprt\win32\confirm_dialog_layout.zig',
            'src\apprt\win32\confirm_dialog_window.zig',
            'src\config\file_load.zig'
        )
    },
    # Free text a PowerShell 5.1 caller puts on a ghoztty argv arrives
    # byte-exact (T279): the shared native-argv quoter.
    [pscustomobject]@{
        Name   = 'cli-argv-fidelity'
        Script = 'test\win32\cli-argv-fidelity.ps1'
        Stamp  = 'test\win32\cli-argv-fidelity.stamp.json'
        Covers = @(
            'test\win32\cli-argv-fidelity.ps1',
            'scripts\lib\NativeArgv.ps1'
        )
    },
    # T1768: the build-and-tooling family. Each row names the file the harness
    # asserts on and nothing wider: parity-tasks.ps1 and the go-loop scripts are
    # already covered by their main harnesses, and these are the narrower
    # questions about one function or one subsystem in them.
    # `zig build` installs over an exe a running process holds open (T192): the
    # move-aside-and-sweep step and its build wiring.
    [pscustomobject]@{
        Name   = 'build-locked-artifact'
        Script = 'test\win32\build-locked-artifact.ps1'
        Stamp  = 'test\win32\build-locked-artifact.stamp.json'
        Covers = @(
            'test\win32\build-locked-artifact.ps1',
            'src\build\InstallUnlock.zig',
            'src\build\install_unlock_main.zig'
        )
    },
    # A crashed build child is reported as a crash with its decoded NTSTATUS,
    # not as a bare exit code (T444).
    [pscustomobject]@{
        Name   = 'crash-diagnostics'
        Script = 'test\win32\crash-diagnostics.ps1'
        Stamp  = 'test\win32\crash-diagnostics.stamp.json'
        Covers = @(
            'test\win32\crash-diagnostics.ps1',
            'scripts\lib\CrashDiag.ps1'
        )
    },
    # The loop's uptime figure floors its leading unit and carries a run across
    # a pane relaunch but not across a reboot (Format-Uptime,
    # Resolve-CarriedAcquired).
    [pscustomobject]@{
        Name   = 'go-loop-uptime'
        Script = 'test\win32\go-loop-uptime.ps1'
        Stamp  = 'test\win32\go-loop-uptime.stamp.json'
        Covers = @(
            'test\win32\go-loop-uptime.ps1',
            'scripts\go-loop-lock.ps1'
        )
    },
    # The scrollback guard arms from the pty flavor the agent reports in its
    # HELLO, not from the local OS (T471).
    [pscustomobject]@{
        Name   = 'history-guard-flavor'
        Script = 'test\win32\history-guard-flavor.ps1'
        Stamp  = 'test\win32\history-guard-flavor.stamp.json'
        Covers = @(
            'test\win32\history-guard-flavor.ps1',
            'src\termio\history_guard.zig'
        )
    },
    # The intake gate maps every incoming Mac/core commit to Windows work, and
    # a hex-shaped coincidence never counts as a mapping (T152/T685).
    [pscustomobject]@{
        Name   = 'parity-sweep'
        Script = 'test\win32\parity-sweep.ps1'
        Stamp  = 'test\win32\parity-sweep.stamp.json'
        Covers = @(
            'test\win32\parity-sweep.ps1',
            'scripts\parity-sweep.ps1'
        )
    },
    # A dependency on a split or redirected task resolves through its children
    # (T382/T518), so `next` never offers work whose prerequisites are open.
    [pscustomobject]@{
        Name   = 'parity-tasks-split-deps'
        Script = 'test\win32\parity-tasks-split-deps.ps1'
        Stamp  = 'test\win32\parity-tasks-split-deps.stamp.json'
        Covers = @(
            'test\win32\parity-tasks-split-deps.ps1',
            'scripts\parity-tasks.ps1'
        )
    },
    # The GUI self-heals the user PATH so `ghoztty` resolves from any shell
    # (T70/T2169): gated, idempotent, variant-aware, ahead of the release.
    [pscustomobject]@{
        Name   = 'path-selfheal'
        Script = 'test\win32\path-selfheal.ps1'
        Stamp  = 'test\win32\path-selfheal.stamp.json'
        Covers = @(
            'test\win32\path-selfheal.ps1',
            'src\apprt\win32\PathInstaller.zig'
        )
    },
    # The upgrade's resume waits for a replayed pane and retries a prompt that
    # did not arrive (T439): the loop-session helpers and the upgrade wiring.
    [pscustomobject]@{
        Name   = 'upgrade-resume-readiness'
        Script = 'test\win32\upgrade-resume-readiness.ps1'
        Stamp  = 'test\win32\upgrade-resume-readiness.stamp.json'
        Covers = @(
            'test\win32\upgrade-resume-readiness.ps1',
            'scripts\loop-session.ps1',
            'scripts\upgrade-ghoztty-windows.ps1'
        )
    },
    # The app mirrors its live window topology into the agent's layout store
    # and keeps it convergent across split, close and a hard kill (T334).
    [pscustomobject]@{
        Name   = 'layout-blobs'
        Script = 'test\win32\layout-blobs.ps1'
        Stamp  = 'test\win32\layout-blobs.stamp.json'
        Covers = @(
            'test\win32\layout-blobs.ps1',
            'src\apprt\win32\layout_blobs.zig',
            'src\remote\agent\layout_meta.zig'
        )
    },
    # T1768: the window-chrome family. Each row names the pure module its
    # harness scores. Window.zig (paint + hit tests, 24k lines) and Surface.zig
    # (7k lines, ~80 commits a month) are left out on purpose, as for the
    # session-layout-geometry-race row: either would make these GUI launches due
    # on nearly every commit, which trains the reader to ack rather than run.
    # The window draws its own caption bar - title, min/max/close, hit tests
    # and the caption hover fill (T254/T496).
    [pscustomobject]@{
        Name   = 'caption-bar'
        Script = 'test\win32\caption-bar.ps1'
        Stamp  = 'test\win32\caption-bar.stamp.json'
        Covers = @(
            'src\apprt\win32\chrome_comp.zig',
            'test\win32\caption-bar.ps1',
            'src\apprt\win32\caption_layout.zig',
            # T3466: captionMetrics/captionHeight/captionLayout - the window's
            # side of the caption geometry - left Window.zig for this plane.
            'src\apprt\win32\window_geometry.zig',
            # T3487: paintCaption, the caption slab and band, and the caption buttons it paints live here.
            'src\apprt\win32\window_caption.zig',
            # T3491: section 3t's caption button tooltips (buttonTipOnHoverChange, buttonTipShow).
            'src\apprt\win32\window_tips_rename.zig'
        )
    },
    # The tab strip lives inside the caption bar: one chrome row, not two (T205).
    [pscustomobject]@{
        Name   = 'chrome-merged-row'
        Script = 'test\win32\chrome-merged-row.ps1'
        Stamp  = 'test\win32\chrome-merged-row.stamp.json'
        Covers = @(
            'src\apprt\win32\chrome_comp.zig',
            'test\win32\chrome-merged-row.ps1',
            'src\apprt\win32\caption_layout.zig',
            'src\apprt\win32\tab_strip_layout.zig',
            # T3466: mergedChrome, tabBarTop and stripRegions moved out of
            # Window.zig into this plane.
            'src\apprt\win32\window_geometry.zig',
            # T3487: paintCaption and paintChromeRaw, which paint the merged caption row live here.
            'src\apprt\win32\window_caption.zig',
            # T3488: paintTabBar paints the tab strip inside the merged caption row.
            'src\apprt\win32\window_tab_bar_paint.zig'
        )
    },
    # The close button's glyph is white on its red hover fill (T528):
    # chrome_theme.dangerFillOn caps the fill so white always clears.
    [pscustomobject]@{
        Name   = 'close-glyph-white'
        Script = 'test\win32\close-glyph-white.ps1'
        Stamp  = 'test\win32\close-glyph-white.stamp.json'
        Covers = @(
            'src\apprt\win32\chrome_comp.zig',
            'test\win32\close-glyph-white.ps1',
            'src\apprt\win32\chrome_theme.zig',
            # T2894: the press/release repaint is scored by the probe's count
            'src\apprt\win32\paint_probe.zig'
        )
    },
    # The strip is not painted at one tab, and the window menu is the caption's
    # "..." button (T234).
    [pscustomobject]@{
        Name   = 'tab-strip-autohide'
        Script = 'test\win32\tab-strip-autohide.ps1'
        Stamp  = 'test\win32\tab-strip-autohide.stamp.json'
        Covers = @(
            'test\win32\tab-strip-autohide.ps1',
            'src\apprt\win32\caption_layout.zig',
            'src\apprt\win32\tab_strip_layout.zig',
            # T3486: the tab bar visibility rule and its apply (tabBarShouldShow, updateTabBarVisibility) live here.
            'src\apprt\win32\window_titles.zig'
        )
    },
    # window-title-font-family drives the tab bar's font (T78).
    [pscustomobject]@{
        Name   = 'title-font'
        Script = 'test\win32\title-font.ps1'
        Stamp  = 'test\win32\title-font.stamp.json'
        Covers = @(
            'src\apprt\win32\chrome_comp.zig',
            'test\win32\title-font.ps1',
            'src\apprt\win32\title_font.zig',
            # T3465: createTabFont and the reload path (onConfigChange, with
            # its T1591 repaint-count oracle) moved out of Window.zig into
            # this small plane, so an edit to them makes the row due.
            'src\apprt\win32\window_chrome_theme.zig',
            # T3487: titleFontEm, measureTitleText and drawTitleText live here.
            'src\apprt\win32\window_caption.zig',
            # T3488: paintTabBar draws the tab labels in tab_font.
            'src\apprt\win32\window_tab_bar_paint.zig'
        )
    },
    # The tab strip's leading slot holds still and dark while a window comes up (T3293).
    [pscustomobject]@{
        Name   = 'tab-lead-slot'
        Script = 'test\win32\tab-lead-slot.ps1'
        Stamp  = 'test\win32\tab-lead-slot.stamp.json'
        Covers = @(
            'test\win32\tab-lead-slot.ps1',
            'src\apprt\win32\chrome_comp.zig',
            'src\apprt\win32\caption_layout.zig',
            'src\apprt\win32\tab_strip_layout.zig',
            # T3488: paintTabBar paints the leading slot.
            'src\apprt\win32\window_tab_bar_paint.zig'
        )
    },
    # An animated leading glyph never moves the title, the tab or the "+" (T60).
    [pscustomobject]@{
        Name   = 'title-jitter'
        Script = 'test\win32\title-jitter.ps1'
        Stamp  = 'test\win32\title-jitter.stamp.json'
        Covers = @(
            'src\apprt\win32\chrome_comp.zig',
            'test\win32\title-jitter.ps1',
            'src\apprt\win32\title_spinner.zig',
            # T3488: paintTabBar draws the spinner glyph as a fixed cell before the title.
            'src\apprt\win32\window_tab_bar_paint.zig'
        )
    },
    # Tab accent colors from the tab context menu (T72, Mac TerminalTabColor).
    [pscustomobject]@{
        Name   = 'tab-color'
        Script = 'test\win32\tab-color.ps1'
        Stamp  = 'test\win32\tab-color.stamp.json'
        Covers = @(
            'src\apprt\win32\chrome_comp.zig',
            'test\win32\tab-color.ps1',
            'src\apprt\win32\tab_color.zig',
            # T2894: the pick's repaint is scored by the probe's count
            'src\apprt\win32\paint_probe.zig',
            # T3488: paintTabBar fills the tab accent colors.
            'src\apprt\win32\window_tab_bar_paint.zig',
            # T3490: right-clicks a tab and picks from the Tab Color submenu (handleTabBarRightClick, buildTabColorMenu, makeSwatchBitmap).
            'src\apprt\win32\window_tab_bar_input.zig'
        )
    },
    # Resizing a pane with a banner never leaves an unpainted band around the
    # card (T456: the overlay class redraws on a size change).
    [pscustomobject]@{
        Name   = 'banner-resize-repaint'
        Script = 'test\win32\banner-resize-repaint.ps1'
        Stamp  = 'test\win32\banner-resize-repaint.stamp.json'
        Covers = @(
            'test\win32\banner-resize-repaint.ps1',
            'src\apprt\win32\BannerOverlay.zig'
        )
    },
    # Context menus follow window-theme, dark and light (T79).
    [pscustomobject]@{
        Name   = 'dark-menus'
        Script = 'test\win32\dark-menus.ps1'
        Stamp  = 'test\win32\dark-menus.stamp.json'
        Covers = @(
            'test\win32\dark-menus.ps1',
            'src\apprt\win32\DarkMode.zig',
            # T3490: the tab-bar right-click menu it captures (handleTabBarRightClick).
            'src\apprt\win32\window_tab_bar_input.zig'
        )
    },
    # A new split or window inherits the live (zoomed) font size, or not, per
    # window-inherit-font-size (T76). The logic is in Surface.zig, left out
    # for the reason above, so this row holds the harness alone.
    [pscustomobject]@{
        Name   = 'font-inherit'
        Script = 'test\win32\font-inherit.ps1'
        Stamp  = 'test\win32\font-inherit.stamp.json'
        Covers = @(
            'test\win32\font-inherit.ps1'
        )
    },
    # T1768: the pane/split family. Same rule as the window-chrome block above:
    # each row names the module where its behavior is decided, and Window.zig /
    # Surface.zig are left out on purpose. Where the behavior lives ONLY in one
    # of those two (focus-follows-mouse's hover focus is Surface.handleMouseMove,
    # split-zoom-nav's zoom-vs-navigate choice is Window.gotoSplit) the row holds
    # the harness plus whatever pure module it does reach.
    # Unfocused split panes are washed with unfocused-split-fill at
    # unfocused-split-opacity, and the wash follows focus and zoom (T74).
    [pscustomobject]@{
        Name   = 'split-dim'
        Script = 'test\win32\split-dim.ps1'
        Stamp  = 'test\win32\split-dim.stamp.json'
        Covers = @(
            'src\apprt\win32\window_overlays.zig',
            'test\win32\split-dim.ps1',
            'src\apprt\win32\DimOverlay.zig',
            'src\apprt\win32\dim_math.zig'
        )
    },
    # goto_split under a zoom never focuses a hidden pane; split-preserve-zoom
    # decides clear vs follow (T77). The neighbour search is SplitTree's.
    [pscustomobject]@{
        Name   = 'split-zoom-nav'
        Script = 'test\win32\split-zoom-nav.ps1'
        Stamp  = 'test\win32\split-zoom-nav.stamp.json'
        Covers = @(
            'test\win32\split-zoom-nav.ps1',
            'src\datastruct\split_tree.zig',
            # T3485: the goto/zoom/equalize split actions it drives (gotoSplit, toggleSplitZoom, equalizeSplits) live here.
            'src\apprt\win32\window_split_actions.zig'
        )
    },
    # A closed pane's terminal HWND is destroyed off the close path, not leaked
    # for the life of the app (T681).
    [pscustomobject]@{
        Name   = 'pane-hwnd-reap'
        Script = 'test\win32\pane-hwnd-reap.ps1'
        Stamp  = 'test\win32\pane-hwnd-reap.stamp.json'
        Covers = @(
            'test\win32\pane-hwnd-reap.ps1',
            'src\apprt\win32\surface_reap.zig'
        )
    },
    # The debug-only capture-pane IPC action reads the GL glass off the test
    # desktop: each pane's capture is ITS tint (T275).
    [pscustomobject]@{
        Name   = 'pane-capture'
        Script = 'test\win32\pane-capture.ps1'
        Stamp  = 'test\win32\pane-capture.stamp.json'
        Covers = @(
            'test\win32\pane-capture.ps1',
            'src\apprt\win32\pane_capture.zig',
            'src\apprt\win32\ipc_capture.zig'
        )
    },
    # toggle_window_float_on_top actually pins: win32.setTopmost reads the
    # ex-style back and retries the call that reports success and lands
    # nothing (T277).
    [pscustomobject]@{
        Name   = 'float-on-top'
        Script = 'test\win32\float-on-top.ps1'
        Stamp  = 'test\win32\float-on-top.stamp.json'
        Covers = @(
            'test\win32\float-on-top.ps1',
            'src\apprt\win32\win32.zig'
        )
    },
    # focus-follows-mouse focuses the split under the pointer, and only when on
    # (T75). Surface.zig only - see the block comment.
    [pscustomobject]@{
        Name   = 'focus-follows-mouse'
        Script = 'test\win32\focus-follows-mouse.ps1'
        Stamp  = 'test\win32\focus-follows-mouse.stamp.json'
        Covers = @(
            'test\win32\focus-follows-mouse.ps1'
        )
    },
    # Hovering any surface of a background window activates nothing (T3275,
    # the acceptance half of the T3272 hover focus-steal report). Covers the
    # surfaces that own their own hover WndProc plus the activation log the
    # oracle reads; Window.zig's shared hover arms are deliberately left out
    # (it changes on nearly every turn, and the row would never be current).
    [pscustomobject]@{
        Name   = 'hover-activation'
        Script = 'test\win32\hover-activation.ps1'
        Stamp  = 'test\win32\hover-activation.stamp.json'
        Covers = @(
            'test\win32\hover-activation.ps1',
            'src\apprt\win32\BannerOverlay.zig',
            'src\apprt\win32\PaneGrabHandle.zig',
            'src\apprt\win32\PaneSidebar.zig',
            # T4448: the reorder motion (row drag tween, held-row paint, drag capture, reorder and settle clocks) moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_reorder_motion.zig',
            # T4449: the window/group item drag (cross-tray relayout, placement, finish/cancel, the held-item paint every sidebar paint calls) moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_item_drag.zig',
            # T4450: the composition tree, motion (sheen) and list transitions every sidebar paint and list change run moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_list_motion.zig',
            # T4451: the collapse/expand column glide (snapshot, width animation, frames, paintColumn) every sidebar paint runs moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_column.zig',
            'src\apprt\win32\sidebar_paint_rows.zig',
            'src\apprt\win32\sidebar_paint_heads.zig',
            'src\apprt\win32\sidebar_paint_tiles.zig',
            'src\apprt\win32\sidebar_hover_tips.zig',
            'src\apprt\win32\sidebar_search_rename.zig',
            'src\apprt\win32\sidebar_menus.zig',
            'src\apprt\win32\sidebar_wndproc.zig',
            'src\apprt\win32\sidebar_lifecycle.zig',
            # T4447: drop geometry, row-drag start, fonts and the paint primitives (theme, fills, text, paint, paintFrame) moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_drop_paint.zig',
            # T4446: the entry and group builders, header icons, layout and scrolling moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_entries.zig',
            'src\apprt\win32\Scrollbar.zig',
            'src\apprt\win32\ViewerNavBar.zig',
            'src\apprt\win32\window_active.zig',
            'src\apprt\win32\activation_trace.zig'
        )
    },
    # reset_window_size returns to the configured default (cells x cell size),
    # 800x600 DIP without one; a font zoom re-stores but never resizes (T66).
    [pscustomobject]@{
        Name   = 'reset-window-size'
        Script = 'test\win32\reset-window-size.ps1'
        Stamp  = 'test\win32\reset-window-size.stamp.json'
        Covers = @(
            'test\win32\reset-window-size.ps1',
            'src\apprt\win32\frame_size.zig',
            'src\apprt\win32\window_memory.zig'
        )
    },
    # Closing a window that ever opened the palette or the search bar does not
    # take the process down: a popup's WM_DESTROY clears only its own role
    # (T613).
    [pscustomobject]@{
        Name   = 'palette-close-crash'
        Script = 'test\win32\palette-close-crash.ps1'
        Stamp  = 'test\win32\palette-close-crash.stamp.json'
        Covers = @(
            'test\win32\palette-close-crash.ps1',
            'src\apprt\win32\surface_window_role.zig'
        )
    },
    # T1768: the remote + notification family. Same rule as the pane/split
    # block above: each row names the module where its behavior is decided, and
    # Window.zig / App.zig are left out on purpose.
    # +split / ctrl+t / +new-window --from-focused on a remote window reuse the
    # remote host and inherit the parent's live cwd through the agent (T68).
    [pscustomobject]@{
        Name   = 'remote-inherit'
        Script = 'test\win32\remote-inherit.ps1'
        Stamp  = 'test\win32\remote-inherit.stamp.json'
        Covers = @(
            'test\win32\remote-inherit.ps1',
            'src\apprt\win32\inherit_cwd.zig'
        )
    },
    # Close a pane, open a new one: the new pane is a FRESH session on both the
    # local-agent and the remote route, never the closed pane's (T4146). Covers
    # where a close decides CLOSE vs DETACH (Remote.threadExit), the undo park
    # that defers it, and the remote Disconnect policy.
    [pscustomobject]@{
        Name   = 'pane-reopen-fresh-session'
        Script = 'test\win32\pane-reopen-fresh-session.ps1'
        Stamp  = 'test\win32\pane-reopen-fresh-session.stamp.json'
        Covers = @(
            'test\win32\pane-reopen-fresh-session.ps1',
            'src\termio\Remote.zig',
            'src\apprt\win32\CloseUndo.zig',
            'src\apprt\win32\session_disconnect.zig'
        )
    },
    # A relay window's pill names the machine by its listed name, never its
    # device id; a listing renames open windows; a caller-pinned name holds
    # (T1418, T1736). The naming order is machine_cache's.
    [pscustomobject]@{
        Name   = 'remote-pill-relay-name'
        Script = 'test\win32\remote-pill-relay-name.ps1'
        Stamp  = 'test\win32\remote-pill-relay-name.stamp.json'
        Covers = @(
            'test\win32\remote-pill-relay-name.ps1',
            'src\apprt\win32\machine_cache.zig',
            'src\apprt\win32\remote_pill.zig',
            # T3466: machineDisplayName and refreshRemotePill moved out of
            # Window.zig into this plane.
            'src\apprt\win32\window_geometry.zig',
            # T3487: paintRemotePill and drawPillText, which draw the relay name live here.
            'src\apprt\win32\window_caption.zig'
        )
    },
    # Reconnect on a machine whose sessions are gone gives back the same split
    # with LIVE fresh shells, in the panes' last cwd; the automatic ladder
    # never does that on its own (T611, T752).
    [pscustomobject]@{
        Name   = 'remote-reconnect-fresh'
        Script = 'test\win32\remote-reconnect-fresh.ps1'
        Stamp  = 'test\win32\remote-reconnect-fresh.stamp.json'
        Covers = @(
            'test\win32\remote-reconnect-fresh.ps1',
            'src\apprt\win32\remote_reconnect.zig',
            'src\apprt\win32\RemoteReconnect.zig'
        )
    },
    # The per-host defaults store and its editor, and the three places a stored
    # cwd/shell may apply (T174).
    [pscustomobject]@{
        Name   = 'host-settings'
        Script = 'test\win32\host-settings.ps1'
        Stamp  = 'test\win32\host-settings.stamp.json'
        Covers = @(
            'test\win32\host-settings.ps1',
            'src\apprt\win32\host_defaults.zig',
            'src\apprt\win32\HostSettingsDialog.zig'
        )
    },
    # A balloon click focuses the pane (and window) that raised it - the
    # ROUTING half, with the tray callback posted (T448).
    [pscustomobject]@{
        Name   = 'notification-click-focus'
        Script = 'test\win32\notification-click-focus.ps1'
        Stamp  = 'test\win32\notification-click-focus.stamp.json'
        Covers = @(
            'test\win32\notification-click-focus.ps1',
            'src\apprt\win32\tray_notify.zig'
        )
    },
    # The DELIVERY half: a real click on a real shell toast (T572). ADVISORY:
    # it is an @input-desktop-exception script (toasts render only on the input
    # desktop), and go.md forbids taking the user's foreground while they are
    # present, so an unattended turn cannot answer it. Reported as due after a
    # tray_notify edit, never a gate.
    [pscustomobject]@{
        Name     = 'notification-click-real'
        Script   = 'test\win32\notification-click-real.ps1'
        Stamp    = 'test\win32\notification-click-real.stamp.json'
        Advisory = $true
        Covers   = @(
            'test\win32\notification-click-real.ps1',
            'src\apprt\win32\tray_notify.zig'
        )
    },
    # T1768: the input, menu, dialog and hero family. Same rule as the blocks
    # above: each row names the module where its behavior is decided, and
    # Window.zig / Surface.zig are left out on purpose (hero navigation's step
    # and the wheel handler live there, so those rows hold the pure geometry or
    # the harness alone, the font-inherit precedent). Since T3474 the hero
    # carousel has its own plane, window_hero.zig, and the hero rows cover it.
    # The dark confirm prompts (T80): close-surface, window close and About
    # open dark, and Enter on the default button never approves.
    [pscustomobject]@{
        Name   = 'confirm-dialogs'
        Script = 'test\win32\confirm-dialogs.ps1'
        Stamp  = 'test\win32\confirm-dialogs.stamp.json'
        Covers = @(
            'test\win32\confirm-dialogs.ps1',
            'src\apprt\win32\ConfirmDialog.zig',
            'src\apprt\win32\confirm_dialog_layout.zig',
            'src\apprt\win32\confirm_dialog_window.zig'
        )
    },
    # The right-click context menu (T102): item list, enable/check flags and
    # the action each item dispatches, driven by posted messages.
    [pscustomobject]@{
        Name   = 'context-menu'
        Script = 'test\win32\context-menu.ps1'
        Stamp  = 'test\win32\context-menu.stamp.json'
        Covers = @(
            'test\win32\context-menu.ps1',
            'src\apprt\win32\terminal_link.zig',
            'src\apprt\win32\terminal_link_target.zig',
            'src\apprt\win32\context_menu.zig'
        )
    },
    # The same menu under a PHYSICAL right-click (T240). ADVISORY: it is an
    # @input-desktop-exception script, and go.md forbids taking the user's
    # foreground while they are present, so an unattended turn cannot answer
    # it. Reported as due after a context_menu edit, never a gate.
    [pscustomobject]@{
        Name     = 'context-menu-real-input'
        Script   = 'test\win32\context-menu-real-input.ps1'
        Stamp    = 'test\win32\context-menu-real-input.stamp.json'
        Advisory = $true
        Covers   = @(
            'test\win32\context-menu-real-input.ps1',
            'src\apprt\win32\context_menu.zig'
        )
    },
    # Send-TestMouse routes a click the way Windows does: the caption band gets
    # the WM_NC* family with the window's own hit code, the terminal gets the
    # client form (T263). The subject is the harness library and the caption
    # hit geometry it is measured against.
    [pscustomobject]@{
        Name   = 'mouse-nc-routing'
        Script = 'test\win32\mouse-nc-routing.ps1'
        Stamp  = 'test\win32\mouse-nc-routing.stamp.json'
        Covers = @(
            'test\win32\mouse-nc-routing.ps1',
            'test\win32\lib\TestDesktop.ps1',
            'src\apprt\win32\caption_layout.zig',
            # T3487: handleCaptionHitTest and the NC mouse move/leave/down/up handlers live here.
            'src\apprt\win32\window_caption.zig'
        )
    },
    # One wheel notch scrolls exactly 3 lines (T40). The handler is in
    # Surface.zig, left out on purpose, so the row holds the harness alone.
    [pscustomobject]@{
        Name   = 'wheel-scroll'
        Script = 'test\win32\wheel-scroll.ps1'
        Stamp  = 'test\win32\wheel-scroll.stamp.json'
        Covers = @(
            'test\win32\wheel-scroll.ps1'
        )
    },
    # Hero mode's true-port oracle (T58/T59a): layout, hidden-pane snapshots,
    # the divider drag and toggle-off restoring the tree.
    [pscustomobject]@{
        Name   = 'hero-mode'
        Script = 'test\win32\hero-mode.ps1'
        Stamp  = 'test\win32\hero-mode.stamp.json'
        Covers = @(
            'src\apprt\win32\chrome_comp.zig',
            'test\win32\hero-mode.ps1',
            'src\apprt\win32\HeroCarousel.zig',
            'src\apprt\win32\hero_math.zig',
            'src\apprt\win32\hero_snap_schedule.zig',
            # T3474: the hero carousel (select, animations, wheel, divider drag, snap tick, layoutHero) moved out of Window.zig into this plane.
            'src\apprt\win32\window_hero.zig',
            # T3484: the divider hover oracle it reads ("divider hover=") lives here.
            'src\apprt\win32\window_divider_drag.zig'
        )
    },
    # Hero navigation reads the LIVE split tree, moves one tile per press and
    # only in the window it was aimed at (T126, T560).
    [pscustomobject]@{
        Name   = 'hero-nav'
        Script = 'test\win32\hero-nav.ps1'
        Stamp  = 'test\win32\hero-nav.stamp.json'
        Covers = @(
            'test\win32\hero-nav.ps1',
            'src\apprt\win32\HeroCarousel.zig',
            'src\apprt\win32\hero_math.zig',
            # T3474: the hero carousel (select, animations, wheel, divider drag, snap tick, layoutHero) moved out of Window.zig into this plane.
            'src\apprt\win32\window_hero.zig',
            # T3485: the hero step a goto in hero mode takes (heroStep, gotoVisible) lives here.
            'src\apprt\win32\window_split_actions.zig'
        )
    },
    # Resizing a ConPTY pane never destroys scrollback (T431): the guard that
    # keeps imported history out of the child's post-resize repaint.
    [pscustomobject]@{
        Name   = 'scrollback-narrow'
        Script = 'test\win32\scrollback-narrow.ps1'
        Stamp  = 'test\win32\scrollback-narrow.stamp.json'
        Covers = @(
            'test\win32\scrollback-narrow.ps1',
            'src\termio\history_guard.zig'
        )
    },
    # T1768: the last seven - the conformance run, the soaks, the installer,
    # the profiler and the harness's own probes. Same rule as above (the module
    # where the behavior is decided); the three that cannot run unattended are
    # ADVISORY with the reason on the row, and soak.ps1 is in $UncoveredExempt.
    # The spec S8 "definition of replica" checklist end to end (T25): the
    # docs/claude/cli.md three-pane example from a cold auto-launch. Every verb
    # it drives is answered in IpcHandlers.zig.
    [pscustomobject]@{
        Name   = 'conformance'
        Script = 'test\win32\conformance.ps1'
        Stamp  = 'test\win32\conformance.stamp.json'
        Covers = @(
            'test\win32\conformance.ps1',
            'src\apprt\win32\IpcHandlers.zig'
        )
    },
    # +send-keys byte integrity under the /reset-context shape (T664): a
    # --keys-file run a beat after a bare Enter, judged by a receipt file. Only
    # a full-strength run (-Rounds 40 or more, no -Break) stamps.
    [pscustomobject]@{
        Name   = 'send-keys-soak'
        Script = 'test\win32\send-keys-soak.ps1'
        Stamp  = 'test\win32\send-keys-soak.stamp.json'
        Covers = @(
            'test\win32\send-keys-soak.ps1',
            'src\cli\send_keys.zig'
        )
    },
    # The harness's topmost ledger (T179): a pin made through
    # Set-TestWindowTopmost is put back by Remove-TestDesktop and by interpreter
    # exit, and no script pins outside it. The ledger lives in TestDesktop.ps1.
    [pscustomobject]@{
        Name   = 'probe-topmost-restore'
        Script = 'test\win32\probe-topmost-restore.ps1'
        Stamp  = 'test\win32\probe-topmost-restore.stamp.json'
        Covers = @(
            'test\win32\probe-topmost-restore.ps1',
            'test\win32\lib\TestDesktop.ps1'
        )
    },
    # MSI install -> major upgrade -> uninstall under a throwaway product
    # identity (T23). ADVISORY: its two MSIs come from build-msi.sh, which
    # packages with wixl inside the msitools Docker image, and starting Docker
    # is the user's call (the release-artifacts-packaging precedent).
    [pscustomobject]@{
        Name     = 'msi-upgrade'
        Script   = 'test\win32\msi-upgrade.ps1'
        Stamp    = 'test\win32\msi-upgrade.stamp.json'
        Advisory = $true
        Covers   = @(
            'test\win32\msi-upgrade.ps1',
            'dist\windows-installer\build-msi.sh'
        )
    },
    # Real-keyboard input latency and scrollback seek at 150k lines (T53b).
    # ADVISORY: an @input-desktop-exception script (injection timing is the
    # measurement), so an unattended turn cannot run it. The latency it scores
    # comes from the whole input and render path, so the row holds the harness
    # alone (the font-inherit precedent) plus the roster library it closes the
    # auto-launch's startup window with (T2172; soak.ps1 shares it).
    [pscustomobject]@{
        Name     = 'profile-latency'
        Script   = 'test\win32\profile-latency.ps1'
        Stamp    = 'test\win32\profile-latency.stamp.json'
        Advisory = $true
        Covers   = @(
            'test\win32\profile-latency.ps1',
            'test\win32\lib\WindowRoster.ps1'
        )
    },
    # The spike that measured what works on a background desktop (T207/T1115):
    # isolation, input and the three capture paths. ADVISORY: an
    # @input-desktop-exception script - it has to reach both desktops.
    [pscustomobject]@{
        Name     = 'test-desktop-spike'
        Script   = 'test\win32\test-desktop-spike.ps1'
        Stamp    = 'test\win32\test-desktop-spike.stamp.json'
        Advisory = $true
        Covers   = @(
            'test\win32\test-desktop-spike.ps1',
            'test\win32\lib\TestDesktop.ps1'
        )
    },
    # The overview action (T708): the only thing that proves a bound
    # `toggle_tab_overview` actually opens hero mode, from a terminal AND from
    # a focused viewer. Covers the harness, the forwarding decision it rides
    # (viewer_accel) and the hero geometry its oracle reads.
    [pscustomobject]@{
        Name   = 'tab-overview-action'
        Script = 'test\win32\tab-overview-action.ps1'
        Stamp  = 'test\win32\tab-overview-action.stamp.json'
        Covers = @(
            'test\win32\tab-overview-action.ps1',
            'src\apprt\win32\viewer_accel.zig',
            'src\apprt\win32\hero_math.zig'
        )
    },
    # `macos-hero-carousel-ratio` (T2590): the only run that proves hero mode
    # starts at the configured carousel share, keeps a dragged one across
    # off/on, and that the divider double-click hands the tab back to the key.
    # Covers the harness and the activation/restore rule it exercises.
    [pscustomobject]@{
        Name   = 'hero-carousel-ratio'
        Script = 'test\win32\hero-carousel-ratio.ps1'
        Stamp  = 'test\win32\hero-carousel-ratio.stamp.json'
        Covers = @(
            'test\win32\hero-carousel-ratio.ps1',
            'src\apprt\win32\hero_math.zig',
            # T3474: the hero carousel (select, animations, wheel, divider drag, snap tick, layoutHero) moved out of Window.zig into this plane.
            'src\apprt\win32\window_hero.zig'
        )
    },
    # A terminal pane's frame pacing (T1737): the only run that proves the
    # frame-interval probe records, tells panes apart and resets, and the A/B
    # that shows T1423's capture pacing keeps thumbnail captures off the hero
    # pane's frames during a gesture. Covers the harness, the probe and its
    # IPC action, and the pacing rule it scores.
    [pscustomobject]@{
        Name   = 'frame-pacing'
        Script = 'test\win32\frame-pacing.ps1'
        Stamp  = 'test\win32\frame-pacing.stamp.json'
        Covers = @(
            'test\win32\frame-pacing.ps1',
            'src\apprt\win32\frame_pacing.zig',
            'src\apprt\win32\ipc_frame_pacing.zig',
            'src\apprt\win32\hero_snap_schedule.zig'
        )
    },
    # The hero carousel's tiles (T397, T1469): the only run that proves every
    # tile - terminal AND viewer - is painted with its border ring, and that
    # a viewer tile shows the decoded page. It went red on the terminal tile's
    # border in 2026-09 and nothing said so, because no row covered it. Covers
    # the harness, the carousel that paints the tiles, the geometry its oracle
    # mirrors, and the capture pacing that decides when a tile has a picture.
    [pscustomobject]@{
        Name   = 'hero-viewer-tile'
        Script = 'test\win32\hero-viewer-tile.ps1'
        Stamp  = 'test\win32\hero-viewer-tile.stamp.json'
        Covers = @(
            'src\apprt\win32\chrome_comp.zig',
            'test\win32\hero-viewer-tile.ps1',
            'src\apprt\win32\HeroCarousel.zig',
            'src\apprt\win32\hero_math.zig',
            'src\apprt\win32\hero_snap_schedule.zig',
            # T3474: the hero carousel (select, animations, wheel, divider drag, snap tick, layoutHero) moved out of Window.zig into this plane.
            'src\apprt\win32\window_hero.zig'
        )
    },
    # The rearrange-mode action (T1524): the only thing that proves a bound
    # `toggle_rearrange_mode` puts the window in the mode and raises the tab
    # strip it needs as a drop target, from a terminal AND from a focused
    # viewer. Covers the harness, the window that owns the mode, and the
    # forwarding decision the viewer arm rides.
    [pscustomobject]@{
        Name   = 'rearrange-mode-action'
        Script = 'test\win32\rearrange-mode-action.ps1'
        Stamp  = 'test\win32\rearrange-mode-action.stamp.json'
        Covers = @(
            'test\win32\rearrange-mode-action.ps1',
            'src\apprt\win32\Window.zig',
            # T4433: the pane header paint and its commands, hit-tests, tabs and drop slots moved out of Window.zig into these planes.
            'src\apprt\win32\window_pane_header.zig',
            'src\apprt\win32\window_pane_header_cmds.zig',
            # T3493: windowWndProc, which every message this row drives passes through, lives here.
            'src\apprt\win32\window_wndproc.zig',
            # T3469: toggleRearrangeMode, leaveRearrangeMode and chordState moved out of Window.zig into this plane.
            'src\apprt\win32\window_tab_close.zig',
            'src\apprt\win32\App.zig',
            'src\apprt\win32\viewer_accel.zig',
            # T3486: the forced tab strip of rearrange mode (tabBarShouldShow, updateTabBarVisibility) lives here.
            'src\apprt\win32\window_titles.zig'
        )
    },
    # T1530: the pane header rearrange mode grows - the band, its geometry, and
    # the layout inset that proves it takes real space rather than floating
    # over the terminal. Covers the harness, the pure geometry module, the
    # window that places and paints the band, and the shared chord table
    # Escape's exit lives in.
    [pscustomobject]@{
        Name   = 'rearrange-header'
        Script = 'test\win32\rearrange-header.ps1'
        Stamp  = 'test\win32\rearrange-header.stamp.json'
        Covers = @(
            'test\win32\rearrange-header.ps1',
            'src\apprt\win32\rearrange_header.zig',
            'src\apprt\win32\window_chord.zig',
            'src\apprt\win32\Window.zig',
            # T4433: the pane header paint and its commands, hit-tests, tabs and drop slots moved out of Window.zig into these planes.
            'src\apprt\win32\window_pane_header.zig',
            'src\apprt\win32\window_pane_header_cmds.zig',
            # T3493: windowWndProc, which every message this row drives passes through, lives here.
            'src\apprt\win32\window_wndproc.zig',
            # T3469: toggleRearrangeMode and leaveRearrangeMode moved out of Window.zig into this plane.
            'src\apprt\win32\window_tab_close.zig',
            # T3473: rearrangeHeaderFor, paneHeaderOn, headerStyle and the header metrics moved out of Window.zig into this plane.
            'src\apprt\win32\window_pane_handoff.zig'
        )
    },
    # T4273: the always-on pane header (Mac v1.58.0) - the 30 DIP band as real
    # layout space, rearrange mode growing no second one, a click focusing the
    # pane and the close button closing it. Covers the harness, the shared
    # geometry module, the window that places, paints and hits the band, and
    # the sidebar that lends it the kind glyph.
    [pscustomobject]@{
        Name   = 'pane-header'
        Script = 'test\win32\pane-header.ps1'
        Stamp  = 'test\win32\pane-header.stamp.json'
        Covers = @(
            'test\win32\pane-header.ps1',
            'src\apprt\win32\rearrange_header.zig',
            'src\apprt\win32\PaneSidebar.zig',
            # T4448: the reorder motion (row drag tween, held-row paint, drag capture, reorder and settle clocks) moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_reorder_motion.zig',
            # T4449: the window/group item drag (cross-tray relayout, placement, finish/cancel, the held-item paint every sidebar paint calls) moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_item_drag.zig',
            # T4450: the composition tree, motion (sheen) and list transitions every sidebar paint and list change run moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_list_motion.zig',
            # T4451: the collapse/expand column glide (snapshot, width animation, frames, paintColumn) every sidebar paint runs moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_column.zig',
            'src\apprt\win32\sidebar_paint_rows.zig',
            'src\apprt\win32\sidebar_paint_heads.zig',
            'src\apprt\win32\sidebar_paint_tiles.zig',
            'src\apprt\win32\sidebar_hover_tips.zig',
            'src\apprt\win32\sidebar_search_rename.zig',
            'src\apprt\win32\sidebar_menus.zig',
            'src\apprt\win32\sidebar_wndproc.zig',
            'src\apprt\win32\sidebar_lifecycle.zig',
            # T4447: drop geometry, row-drag start, fonts and the paint primitives (theme, fills, text, paint, paintFrame) moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_drop_paint.zig',
            # T4446: the entry and group builders, header icons, layout and scrolling moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_entries.zig',
            'src\apprt\win32\Window.zig',
            # T4433: the pane header paint and its commands, hit-tests, tabs and drop slots moved out of Window.zig into these planes.
            'src\apprt\win32\window_pane_header.zig',
            'src\apprt\win32\window_pane_header_cmds.zig',
            # T3493: windowWndProc, which every message this row drives passes through, lives here.
            'src\apprt\win32\window_wndproc.zig',
            # T3473: rearrangeHeaderFor, paneHeaderOn, headerStyle and the header metrics moved out of Window.zig into this plane.
            'src\apprt\win32\window_pane_handoff.zig'
        )
    },
    # T4295: a header band a layout moved is cleared from under the pane now
    # standing there - the record (vacated_headers) and the window that paints
    # the bands and clears the old ones.
    [pscustomobject]@{
        Name   = 'header-vacated'
        Script = 'test\win32\header-vacated.ps1'
        Stamp  = 'test\win32\header-vacated.stamp.json'
        Covers = @(
            'test\win32\header-vacated.ps1',
            'src\apprt\win32\vacated_headers.zig',
            'src\apprt\win32\Window.zig',
            # T4433: the pane header paint and its commands, hit-tests, tabs and drop slots moved out of Window.zig into these planes.
            'src\apprt\win32\window_pane_header.zig',
            'src\apprt\win32\window_pane_header_cmds.zig',
            # T3493: windowWndProc, which every message this row drives passes through, lives here.
            'src\apprt\win32\window_wndproc.zig',
            # T3475: the layout pass (layoutSplits, vacated bands, overlay placement, drag/glide/resize cost reports, presenter) moved out of Window.zig into this plane.
            'src\apprt\win32\window_layout.zig',
            # T3481: the vacated header and gutter clears (paintVacatedHeaders, the gutter paint) live here.
            'src\apprt\win32\window_gutters_strips.zig',
            # T3482: the desk overlay a moved header is painted over (overlayPass) lives here.
            'src\apprt\win32\window_desk_paint.zig'
        )
    },
    # T4384: a header that moves over the desk's overlay - a divider drag, a
    # blade gliding open - lays its title once per pass, never over its last
    # one: the overlay's erase (chrome_comp) and the window that paints it.
    [pscustomobject]@{
        Name   = 'header-overlay-smear'
        Script = 'test\win32\header-overlay-smear.ps1'
        Stamp  = 'test\win32\header-overlay-smear.stamp.json'
        Covers = @(
            'test\win32\header-overlay-smear.ps1',
            'src\apprt\win32\chrome_comp.zig',
            'src\apprt\win32\Window.zig',
            # T4433: the pane header paint and its commands, hit-tests, tabs and drop slots moved out of Window.zig into these planes.
            'src\apprt\win32\window_pane_header.zig',
            'src\apprt\win32\window_pane_header_cmds.zig',
            # T3493: windowWndProc, which every message this row drives passes through, lives here.
            'src\apprt\win32\window_wndproc.zig',
            # T3475: the layout pass (layoutSplits, vacated bands, overlay placement, drag/glide/resize cost reports, presenter) moved out of Window.zig into this plane.
            'src\apprt\win32\window_layout.zig',
            # T3482: the overlay passes and the overlay check (overlayPass, overlayCheck) live here.
            'src\apprt\win32\window_desk_paint.zig'
        )
    },
    # T4281: a double-click on a pane header folds the pane into a blade - the
    # pure rule of which pane may fold (pane_minimize), the restack it reuses,
    # and the window that routes the double-click.
    [pscustomobject]@{
        Name   = 'pane-header-minimize'
        Script = 'test\win32\pane-header-minimize.ps1'
        Stamp  = 'test\win32\pane-header-minimize.stamp.json'
        Covers = @(
            'test\win32\pane-header-minimize.ps1',
            'src\apprt\win32\pane_minimize.zig',
            'src\apprt\win32\pane_stack_state.zig',
            'src\apprt\win32\Window.zig',
            # T4433: the pane header paint and its commands, hit-tests, tabs and drop slots moved out of Window.zig into these planes.
            'src\apprt\win32\window_pane_header.zig',
            'src\apprt\win32\window_pane_header_cmds.zig',
            # T3493: windowWndProc, which every message this row drives passes through, lives here.
            'src\apprt\win32\window_wndproc.zig',
            # T3479: isStackMinimized, which the minimize button asks, lives here.
            'src\apprt\win32\window_stack_state.zig'
        )
    },
    # T4280: the pane header's ... menu - its rows (pure model), the ... slot
    # in the header layout, and the window that opens it and runs the rows.
    [pscustomobject]@{
        Name   = 'pane-header-menu'
        Script = 'test\win32\pane-header-menu.ps1'
        Stamp  = 'test\win32\pane-header-menu.stamp.json'
        Covers = @(
            'test\win32\pane-header-menu.ps1',
            'src\apprt\win32\pane_header_menu.zig',
            'src\apprt\win32\rearrange_header.zig',
            'src\apprt\win32\Window.zig',
            # T4433: the pane header paint and its commands, hit-tests, tabs and drop slots moved out of Window.zig into these planes.
            'src\apprt\win32\window_pane_header.zig',
            'src\apprt\win32\window_pane_header_cmds.zig',
            # T3493: windowWndProc, which every message this row drives passes through, lives here.
            'src\apprt\win32\window_wndproc.zig'
        )
    },
    # T1830: the hover grab handle - the band that reveals it on terminal and
    # viewer panes, its published state, and the drag it starts. Covers the
    # handle's pure rules and its window, the run-loop route that feeds it the
    # pointer, and the window that answers its probe and holds the drag.
    [pscustomobject]@{
        Name   = 'pane-grab-handle'
        Script = 'test\win32\pane-grab-handle.ps1'
        Stamp  = 'test\win32\pane-grab-handle.stamp.json'
        Covers = @(
            'test\win32\pane-grab-handle.ps1',
            'src\apprt\win32\pane_grab_handle.zig',
            'src\apprt\win32\PaneGrabHandle.zig',
            'src\apprt\win32\App.zig',
            'src\apprt\win32\Window.zig',
            # T4433: the pane header paint and its commands, hit-tests, tabs and drop slots moved out of Window.zig into these planes.
            'src\apprt\win32\window_pane_header.zig',
            'src\apprt\win32\window_pane_header_cmds.zig',
            # T3493: windowWndProc, which every message this row drives passes through, lives here.
            'src\apprt\win32\window_wndproc.zig',
            # T3470: grabHandleProbe, grabHandleTarget and beginGrabHandleDrag moved out of Window.zig into this plane.
            'src\apprt\win32\window_drop_targets.zig',
            # T3471: updateRearrangeDrag, endRearrangeDrag, blade geometry, tab dwell and the drag cursor moved out of Window.zig into this plane.
            'src\apprt\win32\window_rearrange_drag.zig',
            # T3472: every commit*Drop path (rearrange, gap, stash, list, sidebar, reorder, new tab, cross-tab, join, cross-window, pop-out) moved out of Window.zig into this plane.
            'src\apprt\win32\window_drop_commit.zig',
            # T3473: adoptPane, parking and the single-window HWND hand-off, the drag ghost and drop preview, pop-out and the rearrange header metrics moved out of Window.zig into this plane.
            'src\apprt\win32\window_pane_handoff.zig'
        )
    },
    # T2703: the card that follows the pointer during a pane drag. Covers the
    # harness, the pure card geometry and pixels, the window that shows it,
    # and the drag loop that puts it up, moves it and takes it down.
    [pscustomobject]@{
        Name   = 'pane-drag-ghost'
        Script = 'test\win32\pane-drag-ghost.ps1'
        Stamp  = 'test\win32\pane-drag-ghost.stamp.json'
        Covers = @(
            'test\win32\pane-drag-ghost.ps1',
            'src\apprt\win32\pane_drag_ghost.zig',
            'src\apprt\win32\PaneDragGhost.zig',
            'src\apprt\win32\Window.zig',
            # T4433: the pane header paint and its commands, hit-tests, tabs and drop slots moved out of Window.zig into these planes.
            'src\apprt\win32\window_pane_header.zig',
            'src\apprt\win32\window_pane_header_cmds.zig',
            # T3493: windowWndProc, which every message this row drives passes through, lives here.
            'src\apprt\win32\window_wndproc.zig',
            # T3470: beginRearrangeDrag and the drop candidates the ghost previews moved out of Window.zig into this plane.
            'src\apprt\win32\window_drop_targets.zig',
            # T3471: updateRearrangeDrag, endRearrangeDrag, blade geometry, tab dwell and the drag cursor moved out of Window.zig into this plane.
            'src\apprt\win32\window_rearrange_drag.zig',
            # T3472: every commit*Drop path (rearrange, gap, stash, list, sidebar, reorder, new tab, cross-tab, join, cross-window, pop-out) moved out of Window.zig into this plane.
            'src\apprt\win32\window_drop_commit.zig',
            # T3473: adoptPane, parking and the single-window HWND hand-off, the drag ghost and drop preview, pop-out and the rearrange header metrics moved out of Window.zig into this plane.
            'src\apprt\win32\window_pane_handoff.zig'
        )
    },
    # T1531: the drag itself - the gesture, the live preview and the tree
    # mutation it commits. Covers the harness, the pure preview geometry, the
    # overlay that draws it, the resolver it asks, the tree mutations it
    # applies, and the window that holds the capture.
    [pscustomobject]@{
        Name   = 'rearrange-drag'
        Script = 'test\win32\rearrange-drag.ps1'
        Stamp  = 'test\win32\rearrange-drag.stamp.json'
        Covers = @(
            'test\win32\rearrange-drag.ps1',
            'src\apprt\win32\drop_highlight.zig',
            'src\apprt\win32\DropHighlight.zig',
            'src\apprt\win32\pane_drop.zig',
            'src\datastruct\split_tree.zig',
            'src\apprt\win32\Window.zig',
            # T4433: the pane header paint and its commands, hit-tests, tabs and drop slots moved out of Window.zig into these planes.
            'src\apprt\win32\window_pane_header.zig',
            'src\apprt\win32\window_pane_header_cmds.zig',
            # T3493: windowWndProc, which every message this row drives passes through, lives here.
            'src\apprt\win32\window_wndproc.zig',
            # T3470: beginRearrangeDrag, collectDropSlots and ownedDrop moved out of Window.zig into this plane.
            'src\apprt\win32\window_drop_targets.zig',
            # T3471: updateRearrangeDrag, endRearrangeDrag, blade geometry, tab dwell and the drag cursor moved out of Window.zig into this plane.
            'src\apprt\win32\window_rearrange_drag.zig',
            # T3472: every commit*Drop path (rearrange, gap, stash, list, sidebar, reorder, new tab, cross-tab, join, cross-window, pop-out) moved out of Window.zig into this plane.
            'src\apprt\win32\window_drop_commit.zig',
            # T3473: adoptPane, parking and the single-window HWND hand-off, the drag ghost and drop preview, pop-out and the rearrange header metrics moved out of Window.zig into this plane.
            'src\apprt\win32\window_pane_handoff.zig'
        )
    },
    # T2704: a pane dropped on a divider goes into its gap with a third of the
    # split. The resolver's divider row, the tree walk that lists dividers and
    # finds one again, the gap insert, the seamed preview, and the window that
    # builds the candidates and commits the drop.
    [pscustomobject]@{
        Name   = 'rearrange-divider-drop'
        Script = 'test\win32\rearrange-divider-drop.ps1'
        Stamp  = 'test\win32\rearrange-divider-drop.stamp.json'
        Covers = @(
            'test\win32\rearrange-divider-drop.ps1',
            'src\apprt\win32\pane_drop.zig',
            'src\apprt\win32\pane_gap.zig',
            'src\apprt\win32\drop_highlight.zig',
            'src\apprt\win32\DropHighlight.zig',
            'src\datastruct\split_tree.zig',
            'src\apprt\win32\Window.zig',
            # T4433: the pane header paint and its commands, hit-tests, tabs and drop slots moved out of Window.zig into these planes.
            'src\apprt\win32\window_pane_header.zig',
            'src\apprt\win32\window_pane_header_cmds.zig',
            # T3493: windowWndProc, which every message this row drives passes through, lives here.
            'src\apprt\win32\window_wndproc.zig',
            # T3470: dropCandidateFor and the gap slots it builds moved out of Window.zig into this plane.
            'src\apprt\win32\window_drop_targets.zig',
            # T3471: updateRearrangeDrag, endRearrangeDrag, blade geometry, tab dwell and the drag cursor moved out of Window.zig into this plane.
            'src\apprt\win32\window_rearrange_drag.zig',
            # T3472: every commit*Drop path (rearrange, gap, stash, list, sidebar, reorder, new tab, cross-tab, join, cross-window, pop-out) moved out of Window.zig into this plane.
            'src\apprt\win32\window_drop_commit.zig',
            # T3473: adoptPane, parking and the single-window HWND hand-off, the drag ghost and drop preview, pop-out and the rearrange header metrics moved out of Window.zig into this plane.
            'src\apprt\win32\window_pane_handoff.zig'
        )
    },
    # T2705: a drop target that would leave the pane where it is doesn't
    # react (Mac `wouldLeaveInPlace`), and the previews that do show say what
    # they do - a swap's center box with its glyph, a split's one seam.
    [pscustomobject]@{
        Name   = 'rearrange-noop-drop'
        Script = 'test\win32\rearrange-noop-drop.ps1'
        Stamp  = 'test\win32\rearrange-noop-drop.stamp.json'
        Covers = @(
            'test\win32\rearrange-noop-drop.ps1',
            'src\apprt\win32\pane_drop.zig',
            'src\apprt\win32\pane_layout.zig',
            'src\apprt\win32\drop_highlight.zig',
            'src\apprt\win32\DropHighlight.zig',
            'src\apprt\win32\Window.zig',
            # T4433: the pane header paint and its commands, hit-tests, tabs and drop slots moved out of Window.zig into these planes.
            'src\apprt\win32\window_pane_header.zig',
            'src\apprt\win32\window_pane_header_cmds.zig',
            # T3493: windowWndProc, which every message this row drives passes through, lives here.
            'src\apprt\win32\window_wndproc.zig',
            # T3470: dropLeavesInPlace moved out of Window.zig into this plane.
            'src\apprt\win32\window_drop_targets.zig',
            # T3471: updateRearrangeDrag, endRearrangeDrag, blade geometry, tab dwell and the drag cursor moved out of Window.zig into this plane.
            'src\apprt\win32\window_rearrange_drag.zig',
            # T3472: every commit*Drop path (rearrange, gap, stash, list, sidebar, reorder, new tab, cross-tab, join, cross-window, pop-out) moved out of Window.zig into this plane.
            'src\apprt\win32\window_drop_commit.zig',
            # T3473: adoptPane, parking and the single-window HWND hand-off, the drag ghost and drop preview, pop-out and the rearrange header metrics moved out of Window.zig into this plane.
            'src\apprt\win32\window_pane_handoff.zig'
        )
    },
    # T1537: the drops that leave the layout you are looking at - a pane onto
    # the tab strip, and the dwell that carries a drag into another tab. Same
    # covered set as the drag above, because it is the same gesture reaching
    # further: the resolver already answered both questions, and what this
    # adds is the window integration that honours the answers.
    [pscustomobject]@{
        Name   = 'rearrange-tab-drop'
        Script = 'test\win32\rearrange-tab-drop.ps1'
        Stamp  = 'test\win32\rearrange-tab-drop.stamp.json'
        Covers = @(
            'test\win32\rearrange-tab-drop.ps1',
            'src\apprt\win32\drop_highlight.zig',
            'src\apprt\win32\DropHighlight.zig',
            'src\apprt\win32\pane_drop.zig',
            'src\datastruct\split_tree.zig',
            'src\apprt\win32\Window.zig',
            # T4433: the pane header paint and its commands, hit-tests, tabs and drop slots moved out of Window.zig into these planes.
            'src\apprt\win32\window_pane_header.zig',
            'src\apprt\win32\window_pane_header_cmds.zig',
            # T3493: windowWndProc, which every message this row drives passes through, lives here.
            'src\apprt\win32\window_wndproc.zig',
            # T3470: dropStrip and canNewTabDrop moved out of Window.zig into this plane.
            'src\apprt\win32\window_drop_targets.zig',
            # T3471: updateRearrangeDrag, endRearrangeDrag, blade geometry, tab dwell and the drag cursor moved out of Window.zig into this plane.
            'src\apprt\win32\window_rearrange_drag.zig',
            # T3472: every commit*Drop path (rearrange, gap, stash, list, sidebar, reorder, new tab, cross-tab, join, cross-window, pop-out) moved out of Window.zig into this plane.
            'src\apprt\win32\window_drop_commit.zig',
            # T3473: adoptPane, parking and the single-window HWND hand-off, the drag ghost and drop preview, pop-out and the rearrange header metrics moved out of Window.zig into this plane.
            'src\apprt\win32\window_pane_handoff.zig'
        )
    },
    # T4277: a pane dropped on another pane's HEADER becomes a tab of that
    # place (Mac `.tab`). The resolver's header target, the tab model that
    # takes the pane in, and the window that measures the headers and commits.
    [pscustomobject]@{
        Name   = 'pane-tab-drop'
        Script = 'test\win32\pane-tab-drop.ps1'
        Stamp  = 'test\win32\pane-tab-drop.stamp.json'
        Covers = @(
            'test\win32\pane-tab-drop.ps1',
            'src\apprt\win32\pane_drop.zig',
            'src\apprt\win32\pane_tabs.zig',
            'src\apprt\win32\pane_header_tabs.zig',
            'src\apprt\win32\drop_highlight.zig',
            'src\apprt\win32\Window.zig',
            # T4433: the pane header paint and its commands, hit-tests, tabs and drop slots moved out of Window.zig into these planes.
            'src\apprt\win32\window_pane_header.zig',
            'src\apprt\win32\window_pane_header_cmds.zig',
            # T3493: windowWndProc, which every message this row drives passes through, lives here.
            'src\apprt\win32\window_wndproc.zig',
            # T3479: stackTrace, which this harness reads back, lives here.
            'src\apprt\win32\window_stack_state.zig',
            # T3470: dropHeaders and the header drop slots moved out of Window.zig into this plane.
            'src\apprt\win32\window_drop_targets.zig',
            # T3471: updateRearrangeDrag, endRearrangeDrag, blade geometry, tab dwell and the drag cursor moved out of Window.zig into this plane.
            'src\apprt\win32\window_rearrange_drag.zig',
            # T3472: every commit*Drop path (rearrange, gap, stash, list, sidebar, reorder, new tab, cross-tab, join, cross-window, pop-out) moved out of Window.zig into this plane.
            'src\apprt\win32\window_drop_commit.zig',
            # T3473: adoptPane, parking and the single-window HWND hand-off, the drag ghost and drop preview, pop-out and the rearrange header metrics moved out of Window.zig into this plane.
            'src\apprt\win32\window_pane_handoff.zig'
        )
    },
    # T4305: `+split --tab` and `+list --json`'s tab fields - the CLI route to a
    # pane tab, and the on-box half of T4303's layout (hidden at the same frame,
    # focus shows, close hands on show back, stash leaves one) and T4304's
    # header strip. The shared split verb and its reply, the flag allowlist,
    # the win32 list model and the tab model the split joins.
    [pscustomobject]@{
        Name   = 'pane-tab-split'
        Script = 'test\win32\pane-tab-split.ps1'
        Stamp  = 'test\win32\pane-tab-split.stamp.json'
        Covers = @(
            'test\win32\pane-tab-split.ps1',
            'src\apprt\win32\pane_tabs.zig',
            'src\apprt\win32\ipc_list.zig',
            'src\apprt\win32\IpcHandlers.zig',
            'src\apprt\ipc\verbs.zig',
            'src\apprt\ipc\args.zig',
            'src\cli\verb_flags.zig',
            'src\apprt\win32\Window.zig',
            # T4433: the pane header paint and its commands, hit-tests, tabs and drop slots moved out of Window.zig into these planes.
            'src\apprt\win32\window_pane_header.zig',
            'src\apprt\win32\window_pane_header_cmds.zig',
            # T3493: windowWndProc, which every message this row drives passes through, lives here.
            'src\apprt\win32\window_wndproc.zig',
            # T3485: the split a pane tab is pulled out into (newSplitAt, insertPaneAsSplit) lives here.
            'src\apprt\win32\window_split_actions.zig'
        )
    },
    # T1538: the drops that leave the WINDOW you are looking at - a pane into
    # another window, and the header button that gives one a window of its own.
    # Two files beyond the set above, because a relocation is the first thing
    # here that re-parents a live child HWND: `pane_relocate.zig` states what
    # the window a pane LEFT must do, and `App.zig` owns the empty window a
    # pop-out fills.
    [pscustomobject]@{
        Name   = 'rearrange-window-drop'
        Script = 'test\win32\rearrange-window-drop.ps1'
        Stamp  = 'test\win32\rearrange-window-drop.stamp.json'
        Covers = @(
            'test\win32\rearrange-window-drop.ps1',
            'src\apprt\win32\pane_relocate.zig',
            'src\apprt\win32\drop_highlight.zig',
            'src\apprt\win32\DropHighlight.zig',
            'src\apprt\win32\pane_drop.zig',
            'src\apprt\win32\PaneView.zig',
            'src\apprt\win32\App.zig',
            'src\apprt\win32\Window.zig',
            # T4433: the pane header paint and its commands, hit-tests, tabs and drop slots moved out of Window.zig into these planes.
            'src\apprt\win32\window_pane_header.zig',
            'src\apprt\win32\window_pane_header_cmds.zig',
            # T3493: windowWndProc, which every message this row drives passes through, lives here.
            'src\apprt\win32\window_wndproc.zig',
            # T3470: collectDropWindows, zOrderDepth and dropCandidateFor moved out of Window.zig into this plane.
            'src\apprt\win32\window_drop_targets.zig',
            # T3471: updateRearrangeDrag, endRearrangeDrag, blade geometry, tab dwell and the drag cursor moved out of Window.zig into this plane.
            'src\apprt\win32\window_rearrange_drag.zig',
            # T3472: every commit*Drop path (rearrange, gap, stash, list, sidebar, reorder, new tab, cross-tab, join, cross-window, pop-out) moved out of Window.zig into this plane.
            'src\apprt\win32\window_drop_commit.zig',
            # T3473: adoptPane, parking and the single-window HWND hand-off, the drag ghost and drop preview, pop-out and the rearrange header metrics moved out of Window.zig into this plane.
            'src\apprt\win32\window_pane_handoff.zig'
        )
    },
    # T1539's half of the same machinery: the drop that lands on NO window at
    # all. It shares `pane_relocate` / `pane_drop` / `Window.zig` with the row
    # above and is a separate guard because it covers a separate GESTURE - the
    # drag released over the desktop, where that row drives the header's
    # pop-out button - so an edit to either can be answered by running the one
    # that actually exercises it.
    [pscustomobject]@{
        Name   = 'rearrange-desktop-drop'
        Script = 'test\win32\rearrange-desktop-drop.ps1'
        Stamp  = 'test\win32\rearrange-desktop-drop.stamp.json'
        Covers = @(
            'test\win32\rearrange-desktop-drop.ps1',
            'src\apprt\win32\pane_relocate.zig',
            'src\apprt\win32\drop_highlight.zig',
            'src\apprt\win32\pane_drop.zig',
            'src\apprt\win32\Window.zig',
            # T4433: the pane header paint and its commands, hit-tests, tabs and drop slots moved out of Window.zig into these planes.
            'src\apprt\win32\window_pane_header.zig',
            'src\apprt\win32\window_pane_header_cmds.zig',
            # T3493: windowWndProc, which every message this row drives passes through, lives here.
            'src\apprt\win32\window_wndproc.zig',
            # T3470: workAreaAt and newWindowFrameAt moved out of Window.zig into this plane.
            'src\apprt\win32\window_drop_targets.zig',
            # T3471: updateRearrangeDrag, endRearrangeDrag, blade geometry, tab dwell and the drag cursor moved out of Window.zig into this plane.
            'src\apprt\win32\window_rearrange_drag.zig',
            # T3472: every commit*Drop path (rearrange, gap, stash, list, sidebar, reorder, new tab, cross-tab, join, cross-window, pop-out) moved out of Window.zig into this plane.
            'src\apprt\win32\window_drop_commit.zig',
            # T3473: adoptPane, parking and the single-window HWND hand-off, the drag ghost and drop preview, pop-out and the rearrange header metrics moved out of Window.zig into this plane.
            'src\apprt\win32\window_pane_handoff.zig'
        )
    },
    # T3352: a relay window open at quit comes back at the next launch. The
    # record (`relay_manifest.zig`) and the launch worker that replays it
    # (`RelayWindowRestore.zig`) are the feature; the App/Window hooks around
    # them are covered by the rows that already name those files.
    [pscustomobject]@{
        Name   = 'relay-window-relaunch'
        Script = 'test\win32\relay-window-relaunch.ps1'
        Stamp  = 'test\win32\relay-window-relaunch.stamp.json'
        Covers = @(
            'test\win32\relay-window-relaunch.ps1',
            'src\apprt\win32\relay_manifest.zig',
            'src\apprt\win32\RelayWindowRestore.zig'
        )
    },
    # T3390: the chooser's contextual Restore - the button that reads
    # "Restore" on a machine the record still holds windows for, and the
    # scoped replay it starts.
    [pscustomobject]@{
        Name   = 'chooser-restore-relay'
        Script = 'test\win32\chooser-restore-relay.ps1'
        Stamp  = 'test\win32\chooser-restore-relay.stamp.json'
        Covers = @(
            'test\win32\chooser-restore-relay.ps1',
            'src\apprt\win32\chooser_restore.zig',
            'src\apprt\win32\relay_manifest.zig',
            'src\apprt\win32\RelayWindowRestore.zig'
        )
    },
    # T1544: the moves above SURVIVE a restart. A relocation is only durable if
    # its commit re-pushes the manifest (`markLayoutDirty`) and the restore
    # rebuilds each window from its cross-run uuid, so the row names the
    # relocation code, the manifest writer/reader, and the App that restores.
    [pscustomobject]@{
        Name   = 'rearrange-restore'
        Script = 'test\win32\rearrange-restore.ps1'
        Stamp  = 'test\win32\rearrange-restore.stamp.json'
        Covers = @(
            'test\win32\rearrange-restore.ps1',
            'src\apprt\win32\pane_relocate.zig',
            'src\apprt\win32\session_layout.zig',
            'src\apprt\win32\App.zig',
            'src\apprt\win32\Window.zig',
            # T4433: the pane header paint and its commands, hit-tests, tabs and drop slots moved out of Window.zig into these planes.
            'src\apprt\win32\window_pane_header.zig',
            'src\apprt\win32\window_pane_header_cmds.zig',
            # T3493: windowWndProc, which every message this row drives passes through, lives here.
            'src\apprt\win32\window_wndproc.zig'
        )
    },
    # T1838: a STASHED pane stays stashed across a restart, in stash order and
    # sized to its slot. The stash is written per leaf by the capture in
    # App.zig, carried by the manifest schema, re-applied by
    # `Window.applyRecordedStash`, and ordered by `pane_stash.applyRecorded`.
    [pscustomobject]@{
        Name   = 'stash-restore'
        Script = 'test\win32\stash-restore.ps1'
        Stamp  = 'test\win32\stash-restore.stamp.json'
        Covers = @(
            'test\win32\stash-restore.ps1',
            'src\apprt\win32\pane_stash.zig',
            'src\apprt\win32\session_layout.zig',
            'src\apprt\win32\App.zig',
            'src\apprt\win32\Window.zig',
            # T3493: windowWndProc, which every message this row drives passes through, lives here.
            'src\apprt\win32\window_wndproc.zig',
            # T3481: placeStashed, which sizes every stashed pane to its full-layout slot, lives here.
            'src\apprt\win32\window_gutters_strips.zig',
            # T3485: stash and restore themselves (stashPane, restorePane, restoreTopStashedPane) live here.
            'src\apprt\win32\window_split_actions.zig'
        )
    },
    # T4306: pane TABS survive a restart - groups, tab order and the tab on
    # show. Written per leaf (`pane_tab`) by the capture in App.zig, carried
    # by the manifest schema, re-applied by `Window.applyRecordedTabs`, and
    # settled by `pane_tabs.applyRecorded`.
    [pscustomobject]@{
        Name   = 'pane-tab-restore'
        Script = 'test\win32\pane-tab-restore.ps1'
        Stamp  = 'test\win32\pane-tab-restore.stamp.json'
        Covers = @(
            'test\win32\pane-tab-restore.ps1',
            'src\apprt\win32\pane_tabs.zig',
            'src\apprt\win32\session_layout.zig',
            'src\apprt\win32\App.zig',
            'src\apprt\win32\Window.zig',
            # T4433: the pane header paint and its commands, hit-tests, tabs and drop slots moved out of Window.zig into these planes.
            'src\apprt\win32\window_pane_header.zig',
            'src\apprt\win32\window_pane_header_cmds.zig',
            # T3493: windowWndProc, which every message this row drives passes through, lives here.
            'src\apprt\win32\window_wndproc.zig',
            # T3485: the recorded-tabs and recorded-stash restore (applyRecordedTabs, applyRecordedStash) lives here.
            'src\apprt\win32\window_split_actions.zig'
        )
    },
    # T1839: a divider drag beside a STASHED pane holds the other visible
    # dividers and leaves the stashed slot alone. The solver is
    # `split_resize.zig` (the `.pass` node), the snapshot that feeds it is
    # `Window.snapshotNodes`, and what counts as collapsed is `pane_stash`.
    [pscustomobject]@{
        Name   = 'stash-divider-drag'
        Script = 'test\win32\stash-divider-drag.ps1'
        Stamp  = 'test\win32\stash-divider-drag.stamp.json'
        Covers = @(
            'test\win32\stash-divider-drag.ps1',
            'src\apprt\win32\split_resize.zig',
            'src\apprt\win32\pane_stash.zig',
            'src\apprt\win32\Window.zig',
            # T3493: windowWndProc, which every message this row drives passes through, lives here.
            'src\apprt\win32\window_wndproc.zig',
            # T3475: the layout pass (layoutSplits, vacated bands, overlay placement, drag/glide/resize cost reports, presenter) moved out of Window.zig into this plane.
            'src\apprt\win32\window_layout.zig',
            # T3481: placeStashed, which keeps a stashed pane at its full-layout size through a drag, lives here.
            'src\apprt\win32\window_gutters_strips.zig',
            # T3483: the divider hit-test and row drag a stashed-pane drag starts from (hitTestDivider, beginRowDrag) live here.
            'src\apprt\win32\window_gutter_input.zig',
            # T3484: the divider drag it pins boundaries through (startDividerDrag..endDividerDrag) lives here.
            'src\apprt\win32\window_divider_drag.zig',
            # T3485: the stash and restore it drags across (stashPane, restorePane) live here.
            'src\apprt\win32\window_split_actions.zig'
        )
    },
    # T2277: a divider pushed past the panes it tucked tucks the expanded
    # pane sidebar into its rail, and back out brings it out (Mac 075d787d1).
    # The rule is `RowDrag.sidebarTuck` in `stack_drag.zig`, the give is
    # `pane_sidebar.dividerTuckGiveDip`, the wiring `Window.rowDragSidebar`.
    [pscustomobject]@{
        Name   = 'sidebar-divider-tuck'
        Script = 'test\win32\sidebar-divider-tuck.ps1'
        Stamp  = 'test\win32\sidebar-divider-tuck.stamp.json'
        Covers = @(
            'test\win32\sidebar-divider-tuck.ps1',
            'src\apprt\win32\stack_drag.zig',
            'src\apprt\win32\pane_sidebar.zig',
            'src\apprt\win32\Window.zig',
            # T3493: windowWndProc, which every message this row drives passes through, lives here.
            'src\apprt\win32\window_wndproc.zig',
            # T3475: the layout pass (layoutSplits, vacated bands, overlay placement, drag/glide/resize cost reports, presenter) moved out of Window.zig into this plane.
            'src\apprt\win32\window_layout.zig',
            # T3480: the sidebar column declare and its commit hold live here.
            'src\apprt\win32\window_stack_slide.zig',
            # T3483: the row drag that tucks the sidebar (rowDragSidebar) lives here.
            'src\apprt\win32\window_gutter_input.zig',
            # T3484: the divider drag and its release (updateDividerDrag, endDividerDrag) live here.
            'src\apprt\win32\window_divider_drag.zig'
        )
    },
    # T2108: the grid places panes through the stacked-panes layout - a pane
    # stops at 300 DIP and a row that cannot fit stacks. The engine is
    # `pane_stack_layout.zig`, the window's adapter `pane_stack_grid.zig`, the
    # run's memory `pane_stack_state.zig`, and `Window.stackGrid` reads them
    # for every geometry walk.
    [pscustomobject]@{
        Name   = 'pane-stack-grid'
        Script = 'test\win32\pane-stack-grid.ps1'
        Stamp  = 'test\win32\pane-stack-grid.stamp.json'
        Covers = @(
            'test\win32\pane-stack-grid.ps1',
            'src\apprt\win32\pane_stack_layout.zig',
            'src\apprt\win32\pane_stack_grid.zig',
            'src\apprt\win32\pane_stack_state.zig',
            'src\apprt\win32\Window.zig',
            # T3493: windowWndProc, which every message this row drives passes through, lives here.
            'src\apprt\win32\window_wndproc.zig',
            # T3479: the stack grid and its rows live here.
            'src\apprt\win32\window_stack_state.zig',
            # +list's minimized field (T2103).
            'src\apprt\ipc\list.zig',
            'src\cli\list.zig',
            # T3475: the layout pass (layoutSplits, vacated bands, overlay placement, drag/glide/resize cost reports, presenter) moved out of Window.zig into this plane.
            'src\apprt\win32\window_layout.zig',
            # T3480: placeGrid, which places every pane where the grid puts it, lives here.
            'src\apprt\win32\window_stack_slide.zig'
        )
    },
    # T3126: a blade is still a blade after a relaunch - each tab's collapses
    # and focus history ride the session layout (`Tab.pane_stack`), the
    # capture and restore are App.zig's, and the window adopts them and puts
    # the caret on a pane on show.
    [pscustomobject]@{
        Name   = 'session-blades'
        Script = 'test\win32\session-blades.ps1'
        Stamp  = 'test\win32\session-blades.stamp.json'
        Covers = @(
            'test\win32\session-blades.ps1',
            'src\apprt\win32\pane_stack_state.zig',
            'src\apprt\win32\session_layout.zig',
            'src\apprt\win32\App.zig',
            'src\apprt\win32\Window.zig',
            # T3493: windowWndProc, which every message this row drives passes through, lives here.
            'src\apprt\win32\window_wndproc.zig',
            # T3479: stackPersisted/adoptStackPersisted, which carry the rows across a restore, live here.
            'src\apprt\win32\window_stack_state.zig'
        )
    },
    # T3213: blades a real divider drag made, beside a stashed pane, survive
    # the updater's quit (the `quit` action path) and a relaunch that paces
    # the folded window in behind another, maximized - a term|viewer row.
    [pscustomobject]@{
        Name   = 'session-blades-update'
        Script = 'test\win32\session-blades-update.ps1'
        Stamp  = 'test\win32\session-blades-update.stamp.json'
        Covers = @(
            'test\win32\session-blades-update.ps1',
            'src\apprt\win32\pane_stack_state.zig',
            'src\apprt\win32\session_layout.zig',
            'src\apprt\win32\App.zig',
            'src\apprt\win32\Window.zig',
            # T3493: windowWndProc, which every message this row drives passes through, lives here.
            'src\apprt\win32\window_wndproc.zig',
            # T3479: stackPersisted/adoptStackPersisted live here.
            'src\apprt\win32\window_stack_state.zig'
        )
    },
    # A tucked pane's strip as a screen reader finds it (T2122): a UI
    # Automation button named 'Tucked pane: <name>' whose Invoke brings the
    # pane forward. Window.zig answers WM_GETOBJECT and lists the strips.
    [pscustomobject]@{
        Name   = 'pane-stack-strip-uia'
        Script = 'test\win32\pane-stack-strip-uia.ps1'
        Stamp  = 'test\win32\pane-stack-strip-uia.stamp.json'
        Covers = @(
            'test\win32\pane-stack-strip-uia.ps1',
            'test\win32\lib\UiaProbe.ps1',
            'src\apprt\win32\strip_uia.zig',
            'src\apprt\win32\strip_uia_provider.zig',
            'src\apprt\win32\Window.zig',
            # T3493: windowWndProc, which every message this row drives passes through, lives here.
            'src\apprt\win32\window_wndproc.zig',
            # T3481: the stack strips' UIA elements (UiaStrip) live here.
            'src\apprt\win32\window_gutters_strips.zig'
        )
    },
    # A tucked pane's strip (T2109): painted in the strip colour, named by the
    # banner title live on +set-banner, and a click on it brings the pane on
    # show. `pane_sidebar.zig` is named because the label is its `paneLabel`.
    [pscustomobject]@{
        Name   = 'pane-stack-strip'
        Script = 'test\win32\pane-stack-strip.ps1'
        Stamp  = 'test\win32\pane-stack-strip.stamp.json'
        Covers = @(
            'src\apprt\win32\window_strip_faces.zig',
            'test\win32\pane-stack-strip.ps1',
            'src\apprt\win32\pane_stack_strip.zig',
            'src\apprt\win32\pane_stack_grid.zig',
            'src\apprt\win32\pane_sidebar.zig',
            'src\apprt\win32\Window.zig',
            # T3493: windowWndProc, which every message this row drives passes through, lives here.
            'src\apprt\win32\window_wndproc.zig',
            # T3481: the stack strip bands and labels live here.
            'src\apprt\win32\window_gutters_strips.zig'
        )
    },
    # Each strip casts a blade shadow on the next one out, leaning away from
    # the run (T2307, Mac 5a9a2e2a4/afc64dc53). The parameters, the pixels and
    # the mid-glide fade are unit-tested in blade_shadow.zig; this proves the
    # desk lays it in paint order on a real stack.
    [pscustomobject]@{
        Name   = 'blade-shadow'
        Script = 'test\win32\blade-shadow.ps1'
        Stamp  = 'test\win32\blade-shadow.stamp.json'
        Covers = @(
            'src\apprt\win32\window_overlays.zig',
            'src\apprt\win32\chrome_comp.zig',
            'test\win32\blade-shadow.ps1',
            'src\apprt\win32\blade_shadow.zig',
            'src\apprt\win32\PaneDesk.zig',
            # T3482: the desk paint that lays the blade shadows (paintPaneDesk) lives here.
            'src\apprt\win32\window_desk_paint.zig'
        )
    },
    # Every focus path brings a tucked pane on show (T2110): a
    # ghoztty://focus link (the IPC focus), goto_split, a sidebar row - all
    # through `Window.showFocusedPane`.
    [pscustomobject]@{
        Name   = 'pane-stack-focus'
        Script = 'test\win32\pane-stack-focus.ps1'
        Stamp  = 'test\win32\pane-stack-focus.stamp.json'
        Covers = @(
            'test\win32\pane-stack-focus.ps1',
            'src\apprt\win32\pane_stack_state.zig',
            'src\apprt\win32\IpcHandlers.zig',
            'src\apprt\win32\Window.zig',
            # T3493: windowWndProc, which every message this row drives passes through, lives here.
            'src\apprt\win32\window_wndproc.zig',
            # T3479: adoptsFocus and focusRestoredPane live here.
            'src\apprt\win32\window_stack_state.zig'
        )
    },
    # Focus in another row never changes a stacked row's collapse (T4409,
    # Mac 5d120b9f1d): `pane_stack_layout.stickyRun` slides a row only for
    # the focused (or featured) pane, `Provider.lead` from the state.
    [pscustomobject]@{
        Name   = 'focus-keeps-collapsed'
        Script = 'test\win32\focus-keeps-collapsed.ps1'
        Stamp  = 'test\win32\focus-keeps-collapsed.stamp.json'
        Covers = @(
            'test\win32\focus-keeps-collapsed.ps1',
            'src\apprt\win32\pane_stack_layout.zig',
            'src\apprt\win32\pane_stack_state.zig'
        )
    },
    # A strip's close button (T4533, Mac f679433763): laid at the top of a
    # blade (`pane_stack_strip.closeRect`), pressed before the strip itself
    # (`window_wndproc`), closes the pane where it is and keeps the caret
    # (`closeSplitPane`'s caret rule, T4534).
    [pscustomobject]@{
        Name   = 'strip-close'
        Script = 'test\win32\strip-close.ps1'
        Stamp  = 'test\win32\strip-close.stamp.json'
        Covers = @(
            'test\win32\strip-close.ps1',
            'src\apprt\win32\strip_close.zig',
            'src\apprt\win32\pane_stack_strip.zig',
            'src\apprt\win32\window_tab_close.zig'
        )
    },
    # A close moves the caret only if the closed pane had it (T4534, Mac
    # f679433763 `removeSurfaceNode`): +close, the terminal focused last and a
    # shell exit each leave the caret in a focused viewer
    # (`window_tab_close.closeSplitPane`).
    [pscustomobject]@{
        Name   = 'close-keeps-viewer-caret'
        Script = 'test\win32\close-keeps-viewer-caret.ps1'
        Stamp  = 'test\win32\close-keeps-viewer-caret.stamp.json'
        Covers = @(
            'test\win32\close-keeps-viewer-caret.ps1',
            'src\apprt\win32\window_tab_close.zig',
            'src\apprt\win32\window_pane_sidebar.zig'
        )
    },
    # A side pane opened without focus into a full row comes on show and the
    # caller keeps the caret (T2257): `PaneStackState.featured`, set by
    # `Window.insertPaneAsSplit` for a background split.
    [pscustomobject]@{
        Name   = 'side-pane-featured'
        Script = 'test\win32\side-pane-featured.ps1'
        Stamp  = 'test\win32\side-pane-featured.stamp.json'
        Covers = @(
            'test\win32\side-pane-featured.ps1',
            'src\apprt\win32\pane_stack_state.zig',
            'src\apprt\win32\pane_stack_layout.zig',
            'src\apprt\win32\Window.zig',
            # T3493: windowWndProc, which every message this row drives passes through, lives here.
            'src\apprt\win32\window_wndproc.zig'
        )
    },
    # A side pane split off a strip the user minimized leaves the strips
    # minimized (T2925, Mac 251a1a1dc): `Window.backgroundSplitAnchor` anchors a
    # background split beside the pane on show nearest a minimized anchor.
    [pscustomobject]@{
        Name   = 'side-pane-from-strip'
        Script = 'test\win32\side-pane-from-strip.ps1'
        Stamp  = 'test\win32\side-pane-from-strip.stamp.json'
        Covers = @(
            'test\win32\side-pane-from-strip.ps1',
            'src\apprt\win32\pane_stack_state.zig',
            'src\apprt\win32\Window.zig',
            # T3493: windowWndProc, which every message this row drives passes through, lives here.
            'src\apprt\win32\window_wndproc.zig',
            # T3481: the stack strip bands, hit-test and hover live here.
            'src\apprt\win32\window_gutters_strips.zig'
        )
    },
    # The carousel slide (T2102): a run change glides the cards on show to
    # their slots and resizes no terminal mid-slide. `pane_stack_grid.zig` is
    # named because the slide's from/to rects are its placements.
    [pscustomobject]@{
        Name   = 'pane-stack-slide'
        Script = 'test\win32\pane-stack-slide.ps1'
        Stamp  = 'test\win32\pane-stack-slide.stamp.json'
        Covers = @(
            'test\win32\pane-stack-slide.ps1',
            'src\apprt\win32\pane_stack_slide.zig',
            'src\apprt\win32\pane_stack_grid.zig',
            'src\apprt\win32\Window.zig',
            # T3493: windowWndProc, which every message this row drives passes through, lives here.
            'src\apprt\win32\window_wndproc.zig',
            # T3475: the layout pass (layoutSplits, vacated bands, overlay placement, drag/glide/resize cost reports, presenter) moved out of Window.zig into this plane.
            'src\apprt\win32\window_layout.zig',
            # T3480: planStackSlide, runStackSlide and stackSlideTick, which run this glide, live here.
            'src\apprt\win32\window_stack_slide.zig'
        )
    },
    # A split's new pane waits unseen while its neighbour glides aside, then
    # fades in on the compositor (T4580, Mac 9bc4487641).
    [pscustomobject]@{
        Name   = 'pane-arrival-fade'
        Script = 'test\win32\pane-arrival-fade.ps1'
        Stamp  = 'test\win32\pane-arrival-fade.stamp.json'
        Covers = @(
            'test\win32\pane-arrival-fade.ps1',
            'src\apprt\win32\pane_arrival.zig',
            'src\apprt\win32\pane_arrival_comp.zig',
            'src\apprt\win32\window_stack_slide.zig'
        )
    },
    # A strip holds still while another pane collapses onto the stack (T2328,
    # T2312): its reach under the newcomer waits for the glide to land.
    [pscustomobject]@{
        Name   = 'pane-stack-strip-hold'
        Script = 'test\win32\pane-stack-strip-hold.ps1'
        Stamp  = 'test\win32\pane-stack-strip-hold.stamp.json'
        Covers = @(
            'test\win32\pane-stack-strip-hold.ps1',
            'src\apprt\win32\pane_stack_slide.zig',
            'src\apprt\win32\pane_stack_layout.zig',
            'src\apprt\win32\Window.zig',
            # T3493: windowWndProc, which every message this row drives passes through, lives here.
            'src\apprt\win32\window_wndproc.zig',
            # T3480: the stack slide plan/run/end that holds the strip until the glide lands lives here.
            'src\apprt\win32\window_stack_slide.zig',
            # T3481: the stack strip bands and their paint live here.
            'src\apprt\win32\window_gutters_strips.zig'
        )
    },
    # An unfold slides into view (T2187): a pane held at its old size mid-slide
    # is cut to its new card, so it never covers the pane coming back.
    [pscustomobject]@{
        Name   = 'pane-stack-unfold'
        Script = 'test\win32\pane-stack-unfold.ps1'
        Stamp  = 'test\win32\pane-stack-unfold.stamp.json'
        Covers = @(
            'src\apprt\win32\window_strip_faces.zig',
            'test\win32\pane-stack-unfold.ps1',
            'src\apprt\win32\pane_stack_slide.zig',
            'src\apprt\win32\Window.zig',
            # T3493: windowWndProc, which every message this row drives passes through, lives here.
            'src\apprt\win32\window_wndproc.zig',
            # T3475: the layout pass (layoutSplits, vacated bands, overlay placement, drag/glide/resize cost reports, presenter) moved out of Window.zig into this plane.
            'src\apprt\win32\window_layout.zig',
            # T3480: planStackSlide and the opening-frame ask an unfold rides on live here.
            'src\apprt\win32\window_stack_slide.zig'
        )
    },
    # The collapse gesture (T2124): a divider or stack grip dragged past a
    # pane's minimum folds panes into strips and back. `stack_drag.zig` is the
    # drag's state machine; the window turns pointer pixels into its steps.
    [pscustomobject]@{
        Name   = 'stack-collapse-drag'
        Script = 'test\win32\stack-collapse-drag.ps1'
        Stamp  = 'test\win32\stack-collapse-drag.stamp.json'
        Covers = @(
            'test\win32\stack-collapse-drag.ps1',
            'src\apprt\win32\stack_drag.zig',
            'src\apprt\win32\pane_stack_layout.zig',
            'src\apprt\win32\pane_stack_state.zig',
            'src\apprt\win32\Window.zig',
            # T3493: windowWndProc, which every message this row drives passes through, lives here.
            'src\apprt\win32\window_wndproc.zig',
            # T3475: the layout pass (layoutSplits, vacated bands, overlay placement, drag/glide/resize cost reports, presenter) moved out of Window.zig into this plane.
            'src\apprt\win32\window_layout.zig',
            # T3480: the stack slide and its drag holds and quiet ticks live here.
            'src\apprt\win32\window_stack_slide.zig',
            # T3483: the stack grip hit-test and drag and the row drag (startGripDrag, applyRowDrag) live here.
            'src\apprt\win32\window_gutter_input.zig',
            # T3484: the divider drag that collapses a stack (updateDividerDrag, endDividerDrag) lives here.
            'src\apprt\win32\window_divider_drag.zig'
        )
    },
    # The collapse gesture's motion (T2186): a fold under a drag slides - the
    # folding pane tucks away under the run, the others grow through every
    # width - and the unfold slides back. The slide's numbers are
    # `pane_stack_slide.zig`; the drag that starts it is `stack_drag.zig`.
    [pscustomobject]@{
        Name   = 'stack-fold-slide'
        Script = 'test\win32\stack-fold-slide.ps1'
        Stamp  = 'test\win32\stack-fold-slide.stamp.json'
        Covers = @(
            'src\apprt\win32\window_card_regions.zig',
            'src\apprt\win32\window_strip_faces.zig',
            'test\win32\stack-fold-slide.ps1',
            'src\apprt\win32\pane_stack_slide.zig',
            'src\apprt\win32\stack_drag.zig',
            'src\apprt\win32\Window.zig',
            # T3493: windowWndProc, which every message this row drives passes through, lives here.
            'src\apprt\win32\window_wndproc.zig',
            # T3479: stackTrace, which this harness reads back, lives here.
            'src\apprt\win32\window_stack_state.zig',
            # The strip's face over a card gliding into its strip (T2288, F10-F13).
            'src\apprt\win32\StripFace.zig',
            'src\apprt\win32\strip_face.zig',
            # T3475: the layout pass (layoutSplits, vacated bands, overlay placement, drag/glide/resize cost reports, presenter) moved out of Window.zig into this plane.
            'src\apprt\win32\window_layout.zig',
            # T3480: planStackSlide, the glide tree and stackSlideTick live here.
            'src\apprt\win32\window_stack_slide.zig',
            # T3483: the gutter bar that glides with a fold (litGutterBar) lives here.
            'src\apprt\win32\window_gutter_input.zig'
        )
    },
    # The same fold at Mac's own glide with every frame forced to 80 ms
    # (T2442): the strip's face still fades in over 2+ partial alphas, no frame
    # jumping more than a third of the fade - the user's window under a drag
    # crossed the whole fade in one frame and showed the content to the end.
    [pscustomobject]@{
        Name    = 'stack-fold-slide-slow'
        Script  = 'test\win32\stack-fold-slide.ps1'
        RunArgs = '-SlowFrames'
        Stamp   = 'test\win32\stack-fold-slide-slow.stamp.json'
        Covers  = @(
            'src\apprt\win32\window_card_regions.zig',
            'src\apprt\win32\window_strip_faces.zig',
            'test\win32\stack-fold-slide.ps1',
            'src\apprt\win32\pane_stack_slide.zig',
            'src\apprt\win32\Window.zig',
            # T3493: windowWndProc, which every message this row drives passes through, lives here.
            'src\apprt\win32\window_wndproc.zig',
            # T3479: stackTrace, which this harness reads back, lives here.
            'src\apprt\win32\window_stack_state.zig',
            'src\apprt\win32\StripFace.zig',
            'src\apprt\win32\strip_face.zig',
            # T3475: the layout pass (layoutSplits, vacated bands, overlay placement, drag/glide/resize cost reports, presenter) moved out of Window.zig into this plane.
            'src\apprt\win32\window_layout.zig',
            # T3480: planStackSlide, the glide tree and stackSlideTick live here.
            'src\apprt\win32\window_stack_slide.zig',
            # T3483: the gutter bar that glides with a fold (litGutterBar) lives here.
            'src\apprt\win32\window_gutter_input.zig'
        )
    },
    # A VIEWER folding into its strip carries its page's last frame (T2460),
    # the way a terminal carries its renderer's (T2457): CapturePreview at the
    # pane's full size, decoded bottom-up, the live WebView hidden under it.
    [pscustomobject]@{
        Name   = 'viewer-fold-carried'
        Script = 'test\win32\viewer-fold-carried.ps1'
        Stamp  = 'test\win32\viewer-fold-carried.stamp.json'
        Covers = @(
            'src\apprt\win32\window_strip_faces.zig',
            'test\win32\viewer-fold-carried.ps1',
            'src\apprt\win32\ViewerPane.zig',
            'src\apprt\win32\PaneView.zig',
            'src\apprt\win32\gdiplus_decode.zig',
            'src\apprt\win32\strip_face.zig'
        )
    },
    # A VIEWER opening out of its strip carries the frame its page draws at
    # its new size (T2635), the way a terminal does (T2458): presized while
    # hidden, the page rendering under the hidden host, an older capture
    # dropped, never resized on the way.
    [pscustomobject]@{
        Name   = 'viewer-unfold-carried'
        Script = 'test\win32\viewer-unfold-carried.ps1'
        Stamp  = 'test\win32\viewer-unfold-carried.stamp.json'
        Covers = @(
            'src\apprt\win32\window_strip_faces.zig',
            'test\win32\viewer-unfold-carried.ps1',
            'src\apprt\win32\ViewerPane.zig',
            'src\apprt\win32\PaneView.zig',
            'src\apprt\win32\gdiplus_decode.zig'
        )
    },
    # A collapsed row carried across a tree change (T2083/T2119): a pane on
    # show closed, undone, or split leaves the strips as strips and the caret
    # on a pane on show. `CloseUndo.zig` saves the stack state with the tree.
    [pscustomobject]@{
        Name   = 'stack-collapse-carry'
        Script = 'test\win32\stack-collapse-carry.ps1'
        Stamp  = 'test\win32\stack-collapse-carry.stamp.json'
        Covers = @(
            'test\win32\stack-collapse-carry.ps1',
            'src\apprt\win32\pane_stack_state.zig',
            'src\apprt\win32\CloseUndo.zig',
            'src\apprt\win32\Window.zig',
            # T3493: windowWndProc, which every message this row drives passes through, lives here.
            'src\apprt\win32\window_wndproc.zig'
        )
    },
    # The caret never handed to a strip (T2127): a stash of the focused pane
    # whose neighbour is a strip, plus the focus adoption guard every pane's
    # WM_SETFOCUS runs (`Window.adoptsFocus`).
    [pscustomobject]@{
        Name   = 'stack-caret-on-show'
        Script = 'test\win32\stack-caret-on-show.ps1'
        Stamp  = 'test\win32\stack-caret-on-show.stamp.json'
        Covers = @(
            'test\win32\stack-caret-on-show.ps1',
            'src\apprt\win32\pane_stack_state.zig',
            'src\apprt\win32\Window.zig',
            # T3493: windowWndProc, which every message this row drives passes through, lives here.
            'src\apprt\win32\window_wndproc.zig',
            # T3479: caretPaneOnShow lives here.
            'src\apprt\win32\window_stack_state.zig',
            'src\apprt\win32\App.zig',
            'src\apprt\win32\ViewerPane.zig'
        )
    },
    # The previous/next window chord (T3132; Mac 997b26535): ctrl+alt+page_up/
    # page_down is `goto_window` on Windows, walking the pane sidebar's
    # all-windows order (PaneSidebar.allWindowsOrder over
    # pane_sidebar_outline + pane_sidebar_window_order) and wrapping, with
    # hero mode taking it first (Window.heroStep). Config.zig holds the
    # binding; viewer_accel admits it from a focused viewer.
    [pscustomobject]@{
        Name   = 'goto-window'
        Script = 'test\win32\goto-window.ps1'
        Stamp  = 'test\win32\goto-window.stamp.json'
        Covers = @(
            'test\win32\goto-window.ps1',
            'src\apprt\win32\App.zig',
            'src\apprt\win32\PaneSidebar.zig',
            # T4448: the reorder motion (row drag tween, held-row paint, drag capture, reorder and settle clocks) moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_reorder_motion.zig',
            # T4449: the window/group item drag (cross-tray relayout, placement, finish/cancel, the held-item paint every sidebar paint calls) moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_item_drag.zig',
            # T4450: the composition tree, motion (sheen) and list transitions every sidebar paint and list change run moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_list_motion.zig',
            # T4451: the collapse/expand column glide (snapshot, width animation, frames, paintColumn) every sidebar paint runs moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_column.zig',
            'src\apprt\win32\sidebar_paint_rows.zig',
            'src\apprt\win32\sidebar_paint_heads.zig',
            'src\apprt\win32\sidebar_paint_tiles.zig',
            'src\apprt\win32\sidebar_hover_tips.zig',
            'src\apprt\win32\sidebar_search_rename.zig',
            'src\apprt\win32\sidebar_menus.zig',
            'src\apprt\win32\sidebar_wndproc.zig',
            'src\apprt\win32\sidebar_lifecycle.zig',
            # T4447: drop geometry, row-drag start, fonts and the paint primitives (theme, fills, text, paint, paintFrame) moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_drop_paint.zig',
            # T4446: the entry and group builders, header icons, layout and scrolling moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_entries.zig',
            # T4445: place, refresh, the roster hashing and log lines, and the all-windows order moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_refresh.zig',
            'src\apprt\win32\pane_sidebar_window_order.zig',
            'src\apprt\win32\pane_sidebar_outline.zig',
            'src\apprt\win32\viewer_accel.zig',
            'src\config\Config.zig'
        )
    },
    # A viewer folded into a strip stays folded when its page focuses itself
    # (T3125, Mac a7fe3e9f8): WebView2's GotFocus -> Window.adoptsFocus.
    [pscustomobject]@{
        Name   = 'blade-page-focus'
        Script = 'test\win32\blade-page-focus.ps1'
        Stamp  = 'test\win32\blade-page-focus.stamp.json'
        Covers = @(
            'test\win32\blade-page-focus.ps1',
            'src\apprt\win32\pane_stack_state.zig',
            'src\apprt\win32\Window.zig',
            # T3493: windowWndProc, which every message this row drives passes through, lives here.
            'src\apprt\win32\window_wndproc.zig',
            'src\apprt\win32\ViewerPane.zig'
        )
    },
    # A click in a viewer on show never brings out the viewer folded into a
    # strip beside it (T3280, Mac 084136b2f): a strip's pane is a hidden
    # window, so the click goes to the pane it lands on.
    [pscustomobject]@{
        Name   = 'blade-click-neighbour'
        Script = 'test\win32\blade-click-neighbour.ps1'
        Stamp  = 'test\win32\blade-click-neighbour.stamp.json'
        Covers = @(
            'test\win32\blade-click-neighbour.ps1',
            'src\apprt\win32\pane_stack_state.zig',
            'src\apprt\win32\Window.zig',
            # T3493: windowWndProc, which every message this row drives passes through, lives here.
            'src\apprt\win32\window_wndproc.zig',
            'src\apprt\win32\ViewerPane.zig'
        )
    },
    # A click on the farthest of three blades brings out only it, and the
    # blades left between hold through resize, focus moves and the window
    # losing activation (T4579, Mac 9bc4487641 BladesStayPutTests): the pin
    # that holds mid-row blades, the layout that places them, the gestures
    # that restore and minimize, and the window's strip hit-test.
    [pscustomobject]@{
        Name   = 'blades-stay-put'
        Script = 'test\win32\blades-stay-put.ps1'
        Stamp  = 'test\win32\blades-stay-put.stamp.json'
        Covers = @(
            'test\win32\blades-stay-put.ps1',
            'src\apprt\win32\pane_stack_pin.zig',
            'src\apprt\win32\pane_stack_state.zig',
            'src\apprt\win32\pane_stack_layout.zig',
            'src\apprt\win32\pane_stack_pieces.zig',
            'src\apprt\win32\pane_stack_grid.zig',
            'src\apprt\win32\pane_minimize.zig',
            'src\apprt\win32\window_stack_state.zig',
            'src\apprt\win32\window_gutters_strips.zig',
            'src\apprt\win32\window_pane_header_cmds.zig'
        )
    },
    # Where a split starts (T760). The answer is assembled in `newSplitAt`
    # from three sources - a viewer parent's file directory, the agent's
    # GET_CWD, and the local process read - and the defect this guards was
    # none of them applying, which handed the question to the shared core's
    # app-GLOBAL `focusedSurface()`. `apprt\surface.zig` is named because that
    # fallback is the thing being kept out of the answer: an edit there can
    # make the hole reappear without touching a win32 file.
    [pscustomobject]@{
        Name   = 'split-inherit-cwd'
        Script = 'test\win32\split-inherit-cwd.ps1'
        Stamp  = 'test\win32\split-inherit-cwd.stamp.json'
        Covers = @(
            'test\win32\split-inherit-cwd.ps1',
            'src\apprt\win32\Window.zig',
            # T3493: windowWndProc, which every message this row drives passes through, lives here.
            'src\apprt\win32\window_wndproc.zig',
            # T3468: inheritedCwd and buildRemoteInherit moved out of Window.zig into this plane.
            'src\apprt\win32\window_tab_open.zig',
            'src\apprt\win32\IpcHandlers.zig',
            'src\apprt\surface.zig',
            # T3485: the cwd a new split inherits (paneCwd, viewerSplitFallbackCwd) lives here.
            'src\apprt\win32\window_split_actions.zig'
        )
    },
    # Every new pane gets its own fresh shell and every closed pane's shell is
    # really gone (T3820, the user's open/echo/close lifecycle test). The
    # covered files are the ones that decide whether a pane can meet another
    # pane's shell: the parked-window pool a new pane takes its HWND from, the
    # close-undo park a closed pane's shell waits in, and the WSL argv rewrite.
    # The stamp is the powershell arm; the -Wsl arm is opt-in (real WSL).
    [pscustomobject]@{
        Name   = 'wsl-pane-lifecycle'
        Script = 'test\win32\wsl-pane-lifecycle.ps1'
        Stamp  = 'test\win32\wsl-pane-lifecycle.stamp.json'
        Covers = @(
            'test\win32\wsl-pane-lifecycle.ps1',
            'src\apprt\win32\pane_pool.zig',
            'src\apprt\win32\CloseUndo.zig',
            'src\apprt\win32\close_undo.zig',
            'src\apprt\ipc\shell_folder.zig'
        )
    },
    # A starting folder per shell (T3770): the pure matcher, the one seam in
    # `Surface.init` that applies it, the IPC sites that mark an explicit
    # folder, and the Settings row that validates a value as it is typed.
    [pscustomobject]@{
        Name   = 'shell-starting-folder'
        Script = 'test\win32\shell-starting-folder.ps1'
        Stamp  = 'test\win32\shell-starting-folder.stamp.json'
        Covers = @(
            'test\win32\shell-starting-folder.ps1',
            'src\apprt\ipc\shell_folder.zig',
            'src\apprt\win32\Surface.zig',
            'src\apprt\win32\IpcHandlers.zig',
            'src\apprt\win32\SettingsWindow.zig',
            'src\apprt\win32\ipc_settings.zig'
        )
    },
    # CLI-created windows and panes open in the background; `--focus` opts in
    # (T1797, main 3081022ec). Every file that decides it: the flag parse
    # (`ipc\args.zig`), the verbs (`IpcHandlers.zig`), the remote open tail and
    # the launch handoff's `--focus` (`App.zig`), the background first show and
    # the split baton (`Window.zig`), and the z-order rule.
    [pscustomobject]@{
        Name   = 'cli-focus-policy'
        Script = 'test\win32\cli-focus-policy.ps1'
        Stamp  = 'test\win32\cli-focus-policy.stamp.json'
        Covers = @(
            'test\win32\cli-focus-policy.ps1',
            'src\apprt\ipc\args.zig',
            'src\apprt\win32\IpcHandlers.zig',
            'src\apprt\win32\App.zig',
            'src\apprt\win32\Window.zig',
            # T3493: windowWndProc, which every message this row drives passes through, lives here.
            'src\apprt\win32\window_wndproc.zig',
            # T3468: showInBackground (the background first show) moved out of Window.zig into this plane.
            'src\apprt\win32\window_tab_open.zig',
            'src\apprt\win32\background_zorder.zig'
        )
    },
    # `+split --name=` reuses a pane that matches the request and fails one
    # that does not, and every success says where (T2184, main c2057a810): the
    # policy and its wording (`ipc\split_name_collision.zig`), the server
    # (`IpcHandlers.zig`), and the client that prints the line
    # (`os\ipc_client.zig`).
    [pscustomobject]@{
        Name   = 'split-name-collision'
        Script = 'test\win32\split-name-collision.ps1'
        Stamp  = 'test\win32\split-name-collision.stamp.json'
        Covers = @(
            'test\win32\split-name-collision.ps1',
            'src\apprt\ipc\split_name_collision.zig',
            'src\apprt\win32\IpcHandlers.zig',
            'src\os\ipc_client.zig'
        )
    },
    # A background window gets the focused window's frame (T1966, main
    # ec6c793d7): the creation size/cascade and the maximize-by-style first
    # show (`Window.zig`), its rect rule (`window_placement.zig`), and the
    # placement memory it reads (`window_memory.zig`).
    [pscustomobject]@{
        Name   = 'background-window-frame'
        Script = 'test\win32\background-window-frame.ps1'
        Stamp  = 'test\win32\background-window-frame.stamp.json'
        Covers = @(
            'test\win32\background-window-frame.ps1',
            'src\apprt\win32\Window.zig',
            # T3493: windowWndProc, which every message this row drives passes through, lives here.
            'src\apprt\win32\window_wndproc.zig',
            # T3468: showInBackground and maximizeHidden moved out of Window.zig into this plane.
            'src\apprt\win32\window_tab_open.zig',
            'src\apprt\win32\window_placement.zig',
            'src\apprt\win32\window_memory.zig',
            # T3489: savePlacement (the remembered size and maximized state) and creationDpi live here.
            'src\apprt\win32\window_sizing.zig',
            # T3494: createTopLevel (the creation size and cascade) moved out of Window.zig into this plane.
            'src\apprt\win32\window_lifecycle.zig'
        )
    },
    # New windows open maximized by default (T2342, main a0aaed0f2): the rule
    # (`window_placement.startMaximized`) and the one launch in the suite that
    # is NOT pinned to `--maximize=false` by Start-OnTestDesktop.
    [pscustomobject]@{
        Name   = 'new-window-maximized'
        Script = 'test\win32\new-window-maximized.ps1'
        Stamp  = 'test\win32\new-window-maximized.stamp.json'
        Covers = @(
            'test\win32\new-window-maximized.ps1',
            'src\apprt\win32\window_placement.zig'
        )
    },
    # The viewer suite carries the browser-leak tripwire (T594): the only
    # thing that scores whether a test run handed a page to the user's real
    # browser, and it is not in the P1-P3 floor. The zig-side guard
    # (ViewerPane's is_test refusal) is exercised by the win32 lane every
    # floor run and is deliberately NOT covered here.
    #
    # It is also the ACCEPTANCE for the pane itself (T984): building a viewer
    # from `--view`, the verbs that refuse one, `+reload`, and the `view:` /
    # `"type"` rows `+list` prints for it. Until T984 the row named only the
    # script and the leak lib, so T934's substantive ViewerPane.zig rewrite
    # never made it due and the run was done from memory. The sources are the
    # pane, the content it renders (the missing-file error lives there), the
    # IPC handlers that build/refuse/reload it, and the two CLI verbs whose
    # output the script reads. Unlike the Surface.zig exclusions further down
    # (window-name-env, gui-launch-command), these files ARE the subject.
    [pscustomobject]@{
        Name   = 'viewer-panes'
        Script = 'test\win32\viewer-panes.ps1'
        Stamp  = 'test\win32\viewer-panes.stamp.json'
        Covers = @(
            'test\win32\viewer-panes.ps1',
            'test\win32\lib\BrowserLeak.ps1',
            'src\apprt\win32\ViewerPane.zig',
            'src\apprt\win32\viewer_content.zig',
            # T2134: viewer placement lives in Window.zig, and the stacked-panes
            # layout there tucked T161's viewer for a day with nothing re-running
            # this; viewer_accel.zig is the T161 chord routing itself.
            'src\apprt\win32\Window.zig',
            # T3493: windowWndProc, which every message this row drives passes through, lives here.
            'src\apprt\win32\window_wndproc.zig',
            # T3468: addViewerTab and createViewerPane moved out of Window.zig into this plane.
            'src\apprt\win32\window_tab_open.zig',
            'src\apprt\win32\viewer_accel.zig',
            'src\apprt\win32\IpcHandlers.zig',
            'src\cli\list.zig',
            'src\cli\reload.zig',
            # T3485: the viewer split it opens (newViewerSplitAt) lives here.
            'src\apprt\win32\window_split_actions.zig'
        )
    },
    # The viewer's ERROR CARD (T381): the only thing that photographs the card a
    # viewer paints when there is no WebView2 runtime. The unit lane proves the
    # layout module's arithmetic and cannot see a pixel; this box HAS the
    # runtime, so nothing else here ever takes that branch at all. Covers the
    # painter, the geometry module, the failure strings it renders, and the
    # shared measurement lib the probe reads pixels through.
    [pscustomobject]@{
        Name   = 'viewer-error-card'
        Script = 'test\win32\viewer-error-card.ps1'
        Stamp  = 'test\win32\viewer-error-card.stamp.json'
        Covers = @(
            'test\win32\viewer-error-card.ps1',
            'test\win32\lib\ColorMath.ps1',
            'src\apprt\win32\viewer_error_card.zig'
        )
    },
    # Closing a viewer, and the window around one (T1356): the only thing that
    # closes a window holding a viewer pane and then keeps asserting. Every
    # other viewer harness opens viewers and lets the desktop teardown reap the
    # process, so the teardown ORDER - a WebView2 `Close` pumping messages into
    # a window whose tree is mid-free - had no coverage at all, and the one
    # script that stumbled on the crash was edited to stop closing. Covers the
    # window teardown sites and the sweep the pump re-entered.
    [pscustomobject]@{
        Name   = 'viewer-close'
        Script = 'test\win32\viewer-close.ps1'
        Stamp  = 'test\win32\viewer-close.stamp.json'
        Covers = @(
            'test\win32\viewer-close.ps1',
            'src\apprt\win32\Window.zig',
            # T3493: windowWndProc, which every message this row drives passes through, lives here.
            'src\apprt\win32\window_wndproc.zig',
            # T3468: closeViewerPaneFromPage moved out of Window.zig into this plane.
            'src\apprt\win32\window_tab_open.zig',
            'src\apprt\win32\PaneView.zig',
            'src\apprt\win32\ViewerPane.zig',
            # T3485: the viewer split and the terminal fallback it closes back to (newViewerSplitAt, anyTerminalSurface) live here.
            'src\apprt\win32\window_split_actions.zig'
        )
    },
    # T3034: the WebView2 browser tree exits on its own a few seconds after the
    # last viewer closes, with the app still holding the environment, and the
    # next viewer gets a new browser. That is the RUNTIME's behavior, so this
    # is the oracle that goes red if a WebView2 update (or a change to how the
    # host or a pane holds the environment) keeps the tree alive. Covers the
    # host and the pane that hold the environment and controllers.
    [pscustomobject]@{
        Name   = 'webview-browser-exit'
        Script = 'test\win32\webview-browser-exit.ps1'
        Stamp  = 'test\win32\webview-browser-exit.stamp.json'
        Covers = @(
            'test\win32\webview-browser-exit.ps1',
            'src\apprt\win32\webview2.zig',
            'src\apprt\win32\ViewerPane.zig'
        )
    },
    # T3740: what the 50th open window costs against the 2nd - open time,
    # keystroke to glyph, UI-thread lag, idle CPU - and that covered windows
    # draw nothing however many there are. The only harness that opens more
    # than a handful of windows, so it covers what runs once PER WINDOW: the
    # occlusion poll and its coverage test, and the window/surface lifecycle.
    [pscustomobject]@{
        Name   = 'window-count-scale'
        Script = 'test\win32\window-count-scale.ps1'
        Stamp  = 'test\win32\window-count-scale.stamp.json'
        Covers = @(
            'test\win32\window-count-scale.ps1',
            'src\apprt\win32\occlusion.zig',
            'src\apprt\win32\App.zig',
            'src\apprt\win32\Window.zig',
            # T3493: windowWndProc, which every message this row drives passes through, lives here.
            'src\apprt\win32\window_wndproc.zig',
            # T3469: applyView, syncPace and applyOcclusion (the hidden-window pace) moved out of Window.zig into this plane.
            'src\apprt\win32\window_tab_close.zig',
            'src\renderer\Thread.zig'
        )
    },
    # T2473: what a closed window gives back - private bytes, handles, GDI/USER,
    # threads, child processes and GPU memory across repeated open/close of a
    # split window with a viewer. The only harness that measures a window's
    # teardown instead of its survival, so it covers the teardown itself (the
    # window, its panes, the desk it paints, the surface's GL/composition
    # present) - a free dropped from any of them is a per-window leak that
    # every other script passes over.
    [pscustomobject]@{
        Name   = 'window-close-memory'
        Script = 'test\win32\window-close-memory.ps1'
        Stamp  = 'test\win32\window-close-memory.stamp.json'
        Covers = @(
            'test\win32\window-close-memory.ps1',
            'test\win32\lib\ProcessMemory.ps1',
            'test\win32\lib\MemoryVerdictShape.ps1',
            'src\apprt\win32\Window.zig',
            # T3493: windowWndProc, which every message this row drives passes through, lives here.
            'src\apprt\win32\window_wndproc.zig',
            # T3469: closeSplitPane, removeTabSlot and forceClose moved out of Window.zig into this plane.
            'src\apprt\win32\window_tab_close.zig',
            'src\apprt\win32\PaneDesk.zig',
            'src\apprt\win32\Surface.zig',
            'src\renderer\gl_comp_present.zig',
            # T3482: the desk visual and its sinks a closed window gives back (deskOffVisual) live here.
            'src\apprt\win32\window_desk_paint.zig',
            # T3492: closeNow, cleanupAllSurfaces and onDestroy (the frees a closed window owes) live here.
            'src\apprt\win32\window_close.zig',
            # T3494: deinit, releaseOwnedResources and releaseWindowBound (the rest of a window's teardown) moved out of Window.zig into this plane.
            'src\apprt\win32\window_lifecycle.zig'
        )
    },
    # T2673: which memory-harness runs may stamp. A diagnostic run (release
    # sandbox, foreign exe, census, bisect shape) stamped window-close-memory
    # green over a red default verdict; this pure harness pins the rule.
    [pscustomobject]@{
        Name   = 'memory-verdict-shape'
        Script = 'test\win32\memory-verdict-shape.ps1'
        Stamp  = 'test\win32\memory-verdict-shape.stamp.json'
        Covers = @(
            'test\win32\memory-verdict-shape.ps1',
            'test\win32\lib\MemoryVerdictShape.ps1',
            'test\win32\window-close-memory.ps1',
            'test\win32\hidden-window-memory.ps1'
        )
    },
    # T3004: clearing a full scrollback gives its pages back to the OS. The
    # page pool and the PageList destroy path decide whether a freed page is
    # kept or released, so an edit to either can quietly bring back PA-M04.
    [pscustomobject]@{
        Name   = 'scrollback-clear-memory'
        Script = 'test\win32\scrollback-clear-memory.ps1'
        Stamp  = 'test\win32\scrollback-clear-memory.stamp.json'
        Covers = @(
            'test\win32\scrollback-clear-memory.ps1',
            'test\win32\lib\ProcessMemory.ps1',
            'src\terminal\page_pool.zig',
            'src\terminal\PageList.zig'
        )
    },
    # T2494: the PANE half of the same question - what a split, a viewer, a
    # viewer closed before its WebView2 controller arrived, a split closed
    # mid-layout, and a tab give back while their window stays open. Covers
    # the close and undo-expiry paths a pane's teardown runs through and the
    # viewer's controller/renderer release.
    [pscustomobject]@{
        Name   = 'pane-close-memory'
        Script = 'test\win32\pane-close-memory.ps1'
        Stamp  = 'test\win32\pane-close-memory.stamp.json'
        Covers = @(
            'test\win32\pane-close-memory.ps1',
            'test\win32\lib\ProcessMemory.ps1',
            'src\apprt\win32\CloseUndo.zig',
            'src\apprt\win32\PaneView.zig',
            'src\apprt\win32\ViewerPane.zig',
            'src\apprt\win32\Surface.zig'
        )
    },
    # T2974: a pane's grow-only GPU storage (render target, shared texture,
    # swap chain, slot textures) comes back down once its size settles after
    # the window was bigger - maximize, restore, measure.
    [pscustomobject]@{
        Name   = 'storage-trim-memory'
        Script = 'test\win32\storage-trim-memory.ps1'
        Stamp  = 'test\win32\storage-trim-memory.stamp.json'
        Covers = @(
            'test\win32\storage-trim-memory.ps1',
            'test\win32\lib\ProcessMemory.ps1',
            'src\renderer\storage_trim.zig',
            'src\renderer\opengl\Target.zig'
        )
    },
    # T2474: a hidden WINDOW (minimized, covered) gives back its panes' render
    # targets and every pane redraws in full when it is shown. Covers the
    # shared release hook and the OpenGL half of it, and the visibility poll
    # that reads a covered window as hidden.
    [pscustomobject]@{
        Name   = 'hidden-window-memory'
        Script = 'test\win32\hidden-window-memory.ps1'
        Stamp  = 'test\win32\hidden-window-memory.stamp.json'
        Covers = @(
            'test\win32\hidden-window-memory.ps1',
            'test\win32\lib\ProcessMemory.ps1',
            'test\win32\lib\MemoryVerdictShape.ps1',
            'src\renderer\generic.zig',
            'src\renderer\OpenGL.zig',
            'src\apprt\win32\occlusion.zig',
            # T3469: applyOcclusion and refreshOcclusion moved out of Window.zig into this plane.
            'src\apprt\win32\window_tab_close.zig'
        )
    },
    # T3002: a window restored from maximized gives its desk and overlay
    # buffers back; GHOZTTY_DESK_KEEP_BUFFERS is its negative control.
    [pscustomobject]@{
        Name   = 'maximize-restore-memory'
        Script = 'test\win32\maximize-restore-memory.ps1'
        Stamp  = 'test\win32\maximize-restore-memory.stamp.json'
        Covers = @(
            'test\win32\maximize-restore-memory.ps1',
            'test\win32\lib\ProcessMemory.ps1',
            'src\apprt\win32\PaneDesk.zig',
            'src\apprt\win32\chrome_comp.zig'
        )
    },
    # T3090: a font atlas grown by a CJK burst is trimmed back to 512x512 once
    # it goes quiet, and the GPU and CPU memory come back with it.
    [pscustomobject]@{
        Name   = 'atlas-trim'
        Script = 'test\win32\atlas-trim.ps1'
        Stamp  = 'test\win32\atlas-trim.stamp.json'
        Covers = @(
            'test\win32\atlas-trim.ps1',
            'test\win32\lib\ProcessMemory.ps1',
            'src\font\Atlas.zig',
            'src\font\SharedGrid.zig',
            'src\renderer\generic.zig'
        )
    },
    # T3103 (Mac 8b0de569b): a pane on screen that stops drawing gives back its
    # target and atlas copies after 3 s and redraws in full on the next frame.
    [pscustomobject]@{
        Name   = 'idle-frame-release'
        Script = 'test\win32\idle-frame-release.ps1'
        Stamp  = 'test\win32\idle-frame-release.stamp.json'
        Covers = @(
            'test\win32\idle-frame-release.ps1',
            'test\win32\lib\ProcessMemory.ps1',
            'src\renderer\generic.zig',
            'src\renderer\OpenGL.zig',
            'src\renderer\Thread.zig'
        )
    },
    # T2914: a pane added to a hidden window starts hidden, and a layout pass
    # in a hidden window redraws nothing until it shows. Covers the gate in
    # the pane's visibility, the window's occlusion re-ask on restore,
    # activation and close-undo, and the coverage test it leans on.
    [pscustomobject]@{
        Name   = 'hidden-new-pane'
        Script = 'test\win32\hidden-new-pane.ps1'
        Stamp  = 'test\win32\hidden-new-pane.stamp.json'
        Covers = @(
            'test\win32\hidden-new-pane.ps1',
            'src\apprt\win32\PaneView.zig',
            'src\apprt\win32\CloseUndo.zig',
            'src\apprt\win32\occlusion.zig',
            # T3469: applyOcclusion and refreshOcclusion moved out of Window.zig into this plane.
            'src\apprt\win32\window_tab_close.zig'
        )
    },
    # T827: `+rearrange` over a window that holds a VIEWER pane. Main fixed a
    # Mac defect where a layout naming a preview pane failed with 'pane is no
    # longer alive' - win32 resolves names to *PaneView and cannot have it by
    # construction, which is exactly the kind of property that silently stops
    # being true. Covers the handler, the tree it swaps, and the surfaceless
    # pane whose identity the focus pick depends on.
    [pscustomobject]@{
        Name   = 'rearrange-viewer'
        Script = 'test\win32\rearrange-viewer.ps1'
        Stamp  = 'test\win32\rearrange-viewer.stamp.json'
        Covers = @(
            'test\win32\rearrange-viewer.ps1',
            'src\apprt\win32\IpcHandlers.zig',
            'src\apprt\win32\PaneView.zig',
            'src\datastruct\split_tree.zig'
        )
    },
    # The close confirmation's own harness (T41/T1398): the only thing on the box
    # that watches a BUSY pane and an IDLE pane answer the same chord
    # differently. It had no guard row until T1398, and that is how T1398
    # happened - ConPTY started emitting prompt marks, the core's verdict
    # silently flipped for a running command, and the confirmation that stands
    # between Ctrl+Shift+W and a build disappeared with nothing obliged to
    # notice. Covers both close paths and the process table they now decide on.
    [pscustomobject]@{
        Name   = 'close-confirm'
        Script = 'test\win32\close-confirm-idle.ps1'
        Stamp  = 'test\win32\close-confirm-idle.stamp.json'
        Covers = @(
            'test\win32\close-confirm-idle.ps1',
            'src\apprt\win32\Surface.zig',
            'src\apprt\win32\Window.zig',
            # T3493: windowWndProc, which every message this row drives passes through, lives here.
            'src\apprt\win32\window_wndproc.zig',
            # T3469: closeTab, closeTabMode and closeSplitPane (the confirm-gated close paths) moved out of Window.zig into this plane.
            'src\apprt\win32\window_tab_close.zig',
            'src\apprt\win32\ProcessTree.zig',
            # T3492: WM_CLOSE's confirm (confirmCloseIfNeeded) lives here.
            'src\apprt\win32\window_close.zig'
        )
    },
    # The T48 deferred-SetFocus regression (T1309): the only thing that clicks
    # real panes under an output flood and watches the GUI thread stay
    # responsive. WM_APP_SETFOCUS is named by a dozen win32 files, but the
    # dialogs only drain it in their own modal loops; the path the deadlock
    # rode is deferSetFocus + the run-loop dispatch (App.zig) and the surface
    # WndProc mouse handler that calls it (Surface.zig), so that is the row.
    [pscustomobject]@{
        Name   = 'focus-defer'
        Script = 'test\win32\focus-defer.ps1'
        Stamp  = 'test\win32\focus-defer.stamp.json'
        Covers = @(
            'test\win32\focus-defer.ps1',
            'src\apprt\win32\App.zig',
            'src\apprt\win32\Surface.zig'
        )
    },
    # The remote Disconnect offer (T1390): the only thing that watches a real
    # process survive a close. The unit lanes check the policy and the pin in
    # isolation, and neither can see the answer reach the agent - which is the
    # whole feature, since a Disconnect that silently marked CLOSE anyway looks
    # identical to one that worked from inside the app. Covers the policy, the
    # three-button dialog and both interactive close paths.
    [pscustomobject]@{
        Name   = 'remote-disconnect'
        Script = 'test\win32\remote-disconnect.ps1'
        Stamp  = 'test\win32\remote-disconnect.stamp.json'
        Covers = @(
            'test\win32\remote-disconnect.ps1',
            'src\apprt\win32\session_disconnect.zig',
            'src\apprt\win32\ConfirmDialog.zig',
            'src\apprt\win32\confirm_dialog_layout.zig',
            'src\apprt\win32\confirm_dialog_window.zig',
            'src\apprt\win32\Window.zig',
            # T3493: windowWndProc, which every message this row drives passes through, lives here.
            'src\apprt\win32\window_wndproc.zig',
            'src\apprt\win32\Surface.zig',
            # T3492: the caption X's disconnect offer (confirmCloseIfNeededOpts) lives here.
            'src\apprt\win32\window_close.zig'
        )
    },
    # Narrow viewer panes (T1130): the only thing that measures viewer chrome
    # against the pane it lives in. The unit lanes assert the pure layout
    # modules and cannot see a WINDOW placed outside its parent, and the P1-P3
    # floor never squeezes a pane - which is how a contents card 88px past its
    # own pane went unnoticed. Covers the two layout modules the containment
    # depends on as well as the script - and the pane minimum (T2157): the
    # widths this harness sizes its panes to are only reachable while the
    # stacked-panes floor allows them, and T2108's 300 DIP floor turned two
    # sections red while this row still read CURRENT.
    [pscustomobject]@{
        Name   = 'viewer-narrow-pane'
        Script = 'test\win32\viewer-narrow-pane.ps1'
        Stamp  = 'test\win32\viewer-narrow-pane.stamp.json'
        Covers = @(
            'test\win32\viewer-narrow-pane.ps1',
            'src\apprt\win32\pane_stack_layout.zig',
            'src\apprt\win32\viewer_toc_layout.zig',
            'src\apprt\win32\viewer_nav_layout.zig',
            'src\apprt\win32\ViewerTOCPanel.zig',
            'src\apprt\win32\viewer_toc_place.zig',
            'src\apprt\win32\viewer_toc_paint.zig',
            'src\apprt\win32\ViewerNavBar.zig'
        )
    },
    # The diff pane's file tree (T464): the only thing that proves the tree the
    # `none` lane builds ever reaches a card. The pure module asserts the
    # nesting, the chain collapsing and the sections exhaustively and cannot
    # see whether a row was drawn, whether clicking one opened a file, or
    # whether the card switched from listing headings to listing files. Covers
    # the transform, the card that paints it, and the pane that owns which of
    # the two subjects it is showing.
    [pscustomobject]@{
        Name   = 'viewer-diff-tree'
        Script = 'test\win32\viewer-diff-tree.ps1'
        Stamp  = 'test\win32\viewer-diff-tree.stamp.json'
        Covers = @(
            'test\win32\viewer-diff-tree.ps1',
            'src\apprt\win32\viewer_file_tree.zig',
            'src\apprt\win32\ViewerTOCPanel.zig',
            'src\apprt\win32\viewer_toc_paint.zig'
        )
    },
    # Image panes (T1183): the only thing that proves the zoom rules reach a
    # real picture. The none lane asserts the arithmetic exhaustively and
    # cannot see whether the number ever left the process - the whole feature
    # is a page, a served file and a bridge, none of which a unit test crosses.
    # Covers the rules, the page that draws them, and both halves of the bridge
    # between them.
    [pscustomobject]@{
        Name   = 'viewer-image'
        Script = 'test\win32\viewer-image.ps1'
        Stamp  = 'test\win32\viewer-image.stamp.json'
        Covers = @(
            'test\win32\viewer-image.ps1',
            'src\apprt\win32\viewer_image.zig',
            # ctrl+C copies the picture (T1872): section K.
            'src\apprt\win32\image_copy.zig',
            'src\apprt\win32\image_clipboard.zig',
            'src\viewer\image.js',
            'src\viewer\viewer.js',
            # Its page reads go over the DevTools protocol; the composer
            # harnesses that used to cover the library went in T3962.
            'test\win32\lib\WebViewCdp.ps1'
        )
    },
    # Find-in-page (T1184): the search is shared JavaScript and the card is a
    # native window, so what nothing else can check is that the two agree — a
    # chord posted into the page reaching the card, and the card's query
    # reaching the page's counter. Covers the engine, the pure half, the card,
    # and the pane that carries messages between them.
    [pscustomobject]@{
        Name   = 'viewer-find'
        Script = 'test\win32\viewer-find.ps1'
        Stamp  = 'test\win32\viewer-find.stamp.json'
        Covers = @(
            'test\win32\viewer-find.ps1',
            'src\viewer\find.js',
            'src\apprt\win32\viewer_find.zig',
            'src\apprt\win32\ViewerFindBar.zig',
            'src\apprt\win32\viewer_accel.zig'
        )
    },
    # T4657: activation of a split HTML viewer must leave its pane model and
    # GUI-thread keyboard target on the clicked pane (not the old terminal).
    [pscustomobject]@{
        Name   = 'viewer-activation-focus'
        Script = 'test\win32\viewer-activation-focus.ps1'
        Stamp  = 'test\win32\viewer-activation-focus.stamp.json'
        Covers = @(
            'test\win32\viewer-activation-focus.ps1',
            'src\apprt\win32\window_active.zig',
            'src\apprt\win32\app_lifecycle.zig',
            'src\apprt\win32\app_run.zig',
            'src\apprt\win32\window_wndproc.zig',
            'src\apprt\win32\ViewerPane.zig',
            'src\apprt\win32\ViewerNavBar.zig',
            'src\apprt\win32\window_split_actions.zig'
        )
    },
    # App keybindings from a focused viewer (T682, T1803): which chords the
    # page keeps and which reach Ghoztty is decided by the core's action
    # classification, so the unit lanes prove the policy - only this script
    # proves a real WebView2 accelerator event is claimed, routed (natively or
    # through the core) and acted on, and that the page keeps the rest.
    [pscustomobject]@{
        Name   = 'viewer-window-chords'
        Script = 'test\win32\viewer-window-chords.ps1'
        Stamp  = 'test\win32\viewer-window-chords.stamp.json'
        Covers = @(
            'test\win32\viewer-window-chords.ps1',
            'src\apprt\win32\viewer_accel.zig',
            'src\apprt\win32\ViewerPane.zig',
            'src\apprt\win32\Window.zig',
            # T3493: windowWndProc, which every message this row drives passes through, lives here.
            'src\apprt\win32\window_wndproc.zig',
            # T3468: viewerChordFromViewer moved out of Window.zig into this plane.
            'src\apprt\win32\window_tab_open.zig',
            'src\App.zig',
            # T3485: the viewer binding actions it fires (viewerChord, performViewerBindingAction) live here.
            'src\apprt\win32\window_split_actions.zig'
        )
    },
    # The viewer nav bar's PRESENCE (T1131, finished by T1185): every viewer
    # flavor keeps its address bar on screen, in every mode, with no hover
    # anywhere in the path. The unit lanes assert the band arithmetic; only
    # this script proves that a real `+split --view=` pane comes up with the
    # bar shown and reserving its band instead of covering the page. Covers the
    # pane that insets the content, the module that sizes the band, and the bar
    # itself - which is the window whose visibility is being measured.
    [pscustomobject]@{
        Name   = 'viewer-nav-pin'
        Script = 'test\win32\viewer-nav-pin.ps1'
        Stamp  = 'test\win32\viewer-nav-pin.stamp.json'
        Covers = @(
            'test\win32\viewer-nav-pin.ps1',
            'src\apprt\win32\viewer_nav_layout.zig',
            'src\apprt\win32\ViewerPane.zig',
            'src\apprt\win32\ViewerNavBar.zig'
        )
    },
    # The contents card's SELECTION EMPHASIS (T729): accent pill while the
    # viewer window is active, neutral wash the moment activation moves to
    # another window. chrome-theme.ps1 asserts the accent half only, and as an
    # accent-cache oracle; this script is the only thing that measures the
    # PAIR, which is what a build painting accent unconditionally would defeat.
    # Covers the panel that paints both treatments and the module whose
    # `isActive` decides which one - the gate T215 rewrote, and the one place a
    # change to it stops being visible anywhere else.
    [pscustomobject]@{
        Name   = 'viewer-toc-emphasis'
        Script = 'test\win32\viewer-toc-emphasis.ps1'
        Stamp  = 'test\win32\viewer-toc-emphasis.stamp.json'
        Covers = @(
            'test\win32\viewer-toc-emphasis.ps1',
            'src\apprt\win32\ViewerTOCPanel.zig',
            'src\apprt\win32\viewer_toc_paint.zig',
            'src\apprt\win32\window_active.zig',
            # T1407: B0/C0 read the card's own WM_PAINT count - the only
            # oracle here a capture cannot satisfy by itself.
            'src\apprt\win32\paint_probe.zig',
            # T1015: Find-SaturatedBar IS the emphasis assertion here - a helper
            # that stopped finding the bar would read a correct panel as broken,
            # or one that matched anything saturated would read a broken one as
            # correct.
            'test\win32\lib\SelectionBar.ps1'
        )
    },
    # The chrome's band painters run only when a paint's clip reaches their
    # band, and keep their buffers across paints (T2987, PA-W03). Scored from
    # the painters' own probe lines, so it covers the probe and the clip /
    # buffer helpers rather than Window.zig, whose every edit would keep it due.
    [pscustomobject]@{
        Name   = 'chrome-paint-clip'
        Script = 'test\win32\chrome-paint-clip.ps1'
        Stamp  = 'test\win32\chrome-paint-clip.stamp.json'
        Covers = @(
            'test\win32\chrome-paint-clip.ps1',
            'src\apprt\win32\chrome_comp.zig',
            'src\apprt\win32\paint_probe.zig'
        )
    },
    # The contents card's RESIZE HANDLE and its accent gutter bar (T2265, Mac
    # 5e4f30144): hover lights it, a drag widens the card with the bar at full
    # strength, the release leaves none lit. The bar is laid over the panel's
    # paint by gutter_bar_dc, which nothing else on the viewer side exercises.
    [pscustomobject]@{
        Name   = 'viewer-toc-handle'
        Script = 'test\win32\viewer-toc-handle.ps1'
        Stamp  = 'test\win32\viewer-toc-handle.stamp.json'
        Covers = @(
            'test\win32\viewer-toc-handle.ps1',
            'src\apprt\win32\ViewerTOCPanel.zig',
            'src\apprt\win32\viewer_toc_place.zig',
            'src\apprt\win32\viewer_toc_paint.zig',
            'src\apprt\win32\viewer_toc_layout.zig',
            'src\apprt\win32\gutter_bar_dc.zig'
        )
    },
    # The per-session ConPTY holder (T904): the only harness that drives a
    # real `--pty-host` process over its real control pipe - ConPTY output,
    # resize, reconnect gap-replay, exit-code delivery, the Job Object
    # subtree kill, and the pipe's owner-only DACL. The pure protocol/replay
    # units run in the test-agent lane every floor run and are deliberately
    # NOT covered here; the runtime files are.
    [pscustomobject]@{
        Name   = 'pty-host'
        Script = 'test\win32\pty-host.ps1'
        Stamp  = 'test\win32\pty-host.stamp.json'
        Covers = @(
            'test\win32\pty-host.ps1',
            'src\remote\agent\pty_host.zig',
            'src\remote\agent\pty_host_smoke.zig',
            'src\remote\agent\pty_host_proto.zig'
        )
    },
    # Holder-backed sessions (T905): the only harness that measures the promise
    # the holder design exists for - kill the AGENT and the shell keeps running.
    # It runs a real app + agent + holder and reads the outcome off the process
    # table and `sessions.json`, with a flag-OFF negative control proving the
    # old behavior (shell dies with the agent) is what changed. Neither test
    # lane can see any of this: it is entirely about which PROCESS owns a
    # ConPTY, and both children present the identical `session.Child` vtable.
    [pscustomobject]@{
        Name   = 'pty-holder'
        Script = 'test\win32\pty-holder.ps1'
        Stamp  = 'test\win32\pty-holder.stamp.json'
        Covers = @(
            'test\win32\pty-holder.ps1',
            'src\remote\agent\pty_holder_child.zig',
            'src\remote\agent\pty_host_spec.zig'
        )
    },
    # Agent AUTOSTART + the reboot floor (T89h; row added by T1108): the only
    # harness that executes the HKCU Run value the way winlogon does - raw
    # CreateProcess on the recorded command line - and then asserts what comes
    # back. A quoting slip in that value, or a Run-key name that stops matching
    # the build lineage, is invisible to every lane and to every other script:
    # they all start the agent themselves. The reboot half rides the same run,
    # so `session_meta`/`materialize` changing what a restored session looks
    # like makes it due too. T1108 is the case for the row - the script sat red
    # from the T1094 sweep with nothing obliged to run it, and it was red
    # because holders (T909) made its reboot proxy stop being one.
    [pscustomobject]@{
        Name   = 'agent-autostart'
        Script = 'test\win32\agent-autostart.ps1'
        Stamp  = 'test\win32\agent-autostart.stamp.json'
        Covers = @(
            'test\win32\agent-autostart.ps1',
            'src\apprt\win32\LocalAgent.zig',
            'src\apprt\win32\source_checkout.zig',
            'src\os\source_checkout.zig',
            'src\remote\agent\session_meta.zig',
            # T1140: section B's reboot proxy is the shared helper now.
            'test\win32\lib\RebootShape.ps1'
        )
    },
    # The SHIPPED agent resolution (T1619): the only harness that launches the
    # app with GHOSTTY_LOCAL_AGENT_BIN unset, so the only one that runs
    # `LocalAgent.agentBinary`'s sibling-of-our-exe branch - the one every
    # delivered build takes - and the missing-sibling fallback beside it. Every
    # other agent harness names the agent through the override, so an edit to
    # how the sibling is found (or to self_exe's install-dir answer) is
    # otherwise graded by nothing.
    [pscustomobject]@{
        Name   = 'agent-sibling-resolve'
        Script = 'test\win32\agent-sibling-resolve.ps1'
        Stamp  = 'test\win32\agent-sibling-resolve.stamp.json'
        Covers = @(
            'test\win32\agent-sibling-resolve.ps1',
            'src\apprt\win32\LocalAgent.zig',
            'src\os\self_exe.zig'
        )
    },
    # Suite LINEAGE ISOLATION (T691): the only harness that measures whether an
    # acceptance run cleans up after ITSELF. Everything it covers is shared by
    # every persistence-touching script here - the scoped kill, the lineage
    # naming, and the two product derivations (the agent's spec path and the
    # session manifest) that make a run's processes and files attributable at
    # all. A regression in any of them is silent in the ordinary direction: the
    # kill simply widens back to "every agent on the box", every suite still
    # passes, and the only symptom is somebody's live panes disappearing.
    [pscustomobject]@{
        Name   = 'agent-lineage-suites'
        Script = 'test\win32\agent-lineage-suites.ps1'
        Stamp  = 'test\win32\agent-lineage-suites.stamp.json'
        Covers = @(
            'test\win32\agent-lineage-suites.ps1',
            'test\win32\lib\AgentLineage.ps1',
            'test\win32\lib\CleanSlate.ps1',
            'src\remote\agent_lineage.zig',
            'src\remote\agent\pty_host_spec.zig',
            'src\apprt\win32\session_layout.zig'
        )
    },
    # ONE PANE PER SESSION (T1684): the only harness that measures what a
    # restore does when its own manifest names one session in TWO windows. The
    # agent binds a session to the newest ATTACH and never refuses, so getting
    # this wrong does not show up as an error anywhere - it shows up as two
    # windows typing into one shell, which is what the user reported. The rule
    # has two halves: the restore pass's claim set in `App.zig`, and the merge
    # that decides what the manifest RECORDS in `session_layout.zig`. Only the
    # second is covered here, for the same reason no guard row names `App.zig` -
    # it is touched most turns, and a row on it would report DUE every turn
    # regardless of whether restore was the thing that changed. The claim set's
    # own half is unit-tested in the win32 lane (`SessionClaims`).
    # The other side of that rule (T1506, T3265): when a second viewer DOES take
    # a session, the pane that lost it says "Session opened elsewhere" and its
    # typing never reaches the shell. The agent's re-bind and input fence live in
    # server.zig, the pane's notice and input stop in Remote.zig; the taker is
    # remote-test-client's --attach.
    [pscustomobject]@{
        Name   = 'session-taken'
        Script = 'test\win32\session-taken.ps1'
        Stamp  = 'test\win32\session-taken.stamp.json'
        Covers = @(
            'test\win32\session-taken.ps1',
            'src\remote\agent\server.zig',
            'src\remote\agent\server_io.zig',
            'src\remote\agent\server_open_attach.zig',
            'src\remote\agent\server_session_verbs.zig',
            'src\remote\agent\server_roster.zig',
            'src\remote\agent\server_relaunch.zig',
            'src\remote\agent\server_pumps.zig',
            'src\remote\agent\server_viewer_proc.zig',
            'src\termio\Remote.zig',
            'src\termio\session_notice.zig',
            'src\remote\test_client.zig'
        )
    },
    [pscustomobject]@{
        Name   = 'restore-session-dup'
        Script = 'test\win32\restore-session-dup.ps1'
        Stamp  = 'test\win32\restore-session-dup.stamp.json'
        Covers = @(
            'test\win32\restore-session-dup.ps1',
            'src\apprt\win32\session_layout.zig'
        )
    },
    # A restart that finds every session of a window gone (T1978): the window
    # is rebuilt at its frame with fresh shells instead of dropped. The rule is
    # App.deadWindowDisposition; App.zig is not a Covers entry anywhere (it
    # changes every day), so the manifest and reconcile code this reads is.
    [pscustomobject]@{
        Name   = 'restore-dead-sessions'
        Script = 'test\win32\restore-dead-sessions.ps1'
        Stamp  = 'test\win32\restore-dead-sessions.stamp.json'
        Covers = @(
            'test\win32\restore-dead-sessions.ps1',
            'src\apprt\win32\session_layout.zig'
        )
    },
    # A big launch restore: the last-focused window first, the rest paced one
    # at a time behind it (T1163, D102). `App.zig` is left off for the reason
    # the rows around this one give; the order and pace live in
    # `restore_pacing.zig`.
    @{
        Name   = 'restore-paced'
        Script = 'test\win32\restore-paced.ps1'
        Stamp  = 'test\win32\restore-paced.stamp.json'
        Covers = @(
            'test\win32\restore-paced.ps1',
            'src\apprt\win32\restore_pacing.zig'
        )
    },
    # The agent is replaced while a launch restore is answering IPC (T4670):
    # every saved window still comes back with its own shell. The link and its
    # roster live in `app_restore_link.zig`; `App.zig` is left off as above.
    [pscustomobject]@{
        Name   = 'restore-agent-swap'
        Script = 'test\win32\restore-agent-swap.ps1'
        Stamp  = 'test\win32\restore-agent-swap.stamp.json'
        Covers = @(
            'test\win32\restore-agent-swap.ps1',
            'src\apprt\win32\app_restore_link.zig',
            'src\apprt\win32\restore_pacing.zig'
        )
    },
    # Another machine's window that starts with a page stays that machine's
    # through a local agent outage (T4671). `session_link.zig` is the rule.
    [pscustomobject]@{
        Name   = 'remote-restore-page-first'
        Script = 'test\win32\remote-restore-page-first.ps1'
        Stamp  = 'test\win32\remote-restore-page-first.stamp.json'
        Covers = @(
            'test\win32\remote-restore-page-first.ps1',
            'src\apprt\win32\session_link.zig'
        )
    },
    # Viewer panes survive a restore, with the agent and without it (T2015).
    # The harness had no row, so it sat red for weeks: a T1797 contract change
    # stale in its fixture, and every agentless-restored viewer dead on a
    # missing COM apartment. `App.zig` is left off for the reason the rows
    # around this one give; `webview2.zig` is where that dead page starts.
    [pscustomobject]@{
        Name   = 'viewer-restore'
        Script = 'test\win32\viewer-restore.ps1'
        Stamp  = 'test\win32\viewer-restore.stamp.json'
        Covers = @(
            'test\win32\viewer-restore.ps1',
            'src\apprt\win32\session_layout.zig',
            'src\apprt\win32\webview2.zig'
        )
    },
    # A restored or remembered window size crosses a change of SCALE (T1971):
    # frames and the placement memory are physical pixels plus the DPI they
    # were measured at, converted to the monitor the window lands on. Over
    # Remote Desktop the scale changes per connection, so getting the
    # conversion wrong brings every window back small - which is how the user
    # reported it. `window_placement.zig` holds the rule and `window_memory.zig`
    # the memory's format; `App.zig`/`Window.zig` are left off for the reason
    # the row above gives.
    [pscustomobject]@{
        Name   = 'restore-dpi-frame'
        Script = 'test\win32\restore-dpi-frame.ps1'
        Stamp  = 'test\win32\restore-dpi-frame.stamp.json'
        Covers = @(
            'test\win32\restore-dpi-frame.ps1',
            'src\apprt\win32\window_placement.zig',
            'src\apprt\win32\window_memory.zig',
            # T3489: creationDpi, the DPI a new window opens at, lives here.
            'src\apprt\win32\window_sizing.zig'
        )
    },
    # A window asked for WHILE the local agent is still being resolved (T1688):
    # the nested IPC pump holds `+new-window` until the resolve returns, and
    # this is the only harness that drives a request into that gap - on
    # purpose, by holding the resolve open. A change to the pump or to the
    # resolve could quietly reopen the race, which reproduced two runs in five.
    [pscustomobject]@{
        Name   = 'resolve-window-persist'
        Script = 'test\win32\resolve-window-persist.ps1'
        Stamp  = 'test\win32\resolve-window-persist.stamp.json'
        Covers = @(
            'test\win32\resolve-window-persist.ps1',
            'src\apprt\win32\resolve_defer.zig',
            'src\apprt\win32\LocalAgent.zig'
        )
    },
    # Holder RE-ADOPTION (T906): the only harness that measures the number that
    # separates adoption from the relaunch path agent-recovery.ps1 covers - the
    # SHELL PID is unchanged across a manager kill. It also owns the orphan
    # sweep, which is destructive by design (it shuts holders down), so the
    # rules that decide who gets reaped must never ship un-run.
    [pscustomobject]@{
        Name   = 'holder-adopt'
        Script = 'test\win32\holder-adopt.ps1'
        Stamp  = 'test\win32\holder-adopt.stamp.json'
        Covers = @(
            'test\win32\holder-adopt.ps1',
            'src\remote\agent\holder_adopt.zig',
            'src\remote\agent\session_meta.zig'
        )
    },
    # TIME TO FIRST ANSWER (T1593): the only harness that measures how long the
    # session manager takes to say its first word, which the app turns into an
    # all-or-nothing verdict at `spawn_deadline_ms` - an agent a second too slow
    # is an agent the user's sessions do not come back from. It is a startup-path
    # guard: anything that adds work between binding the pipe and the accept loop
    # (the holder sweep is the one that already cost 27s) must be run past it.
    [pscustomobject]@{
        Name   = 'agent-first-answer'
        Script = 'test\win32\agent-first-answer.ps1'
        Stamp  = 'test\win32\agent-first-answer.stamp.json'
        Covers = @(
            'test\win32\agent-first-answer.ps1',
            'src\remote\agent\holder_adopt.zig',
            'src\remote\pipe_stream.zig'
        )
    },
    # PER-ROLE GUARD + PRIVATE ENV (T1967): the only harness that runs a session
    # agent and a relay agent side by side on this box, so it is the one that
    # notices a guard name or takeover rule that lets a relay launch kill the
    # agent owning the user's panes - and the one that reads a real pane
    # shell's environment for the device token the agent must not leak.
    [pscustomobject]@{
        Name   = 'agent-role-guard'
        Script = 'test\win32\agent-role-guard.ps1'
        Stamp  = 'test\win32\agent-role-guard.stamp.json'
        Covers = @(
            'test\win32\agent-role-guard.ps1',
            'src\remote\agent\single_instance.zig',
            'src\remote\agent\pty_child.zig',
            'src\remote\ws_client.zig'
        )
    },
    # Holder DURABILITY (T911): the only harness that measures the ring snapshot
    # FILE rather than the pane, which is the difference between "the app still
    # has the pixels" and "a fresh viewer can replay it". It owns the meaning of
    # an ACK to a holder - permission to FREE - and getting that wrong is silent:
    # every other holder harness passes while the tail of a user's scrollback
    # stops existing the moment the agent dies.
    [pscustomobject]@{
        Name   = 'holder-durable'
        Script = 'test\win32\holder-durable.ps1'
        Stamp  = 'test\win32\holder-durable.stamp.json'
        Covers = @(
            'test\win32\holder-durable.ps1',
            'test\win32\lib\RingSnapshot.ps1',
            'src\remote\agent\ring_snapshot.zig'
        )
    },
    # Holder VOLUME (T969): the sibling of the row above, for the other half of
    # the recoverable window. Durability answers "is anything still holding it";
    # this answers "was it written down before the holder had to drop it". The
    # failure it guards is a busy pane silently getting a smaller crash-recovery
    # guarantee than a quiet one, which no per-pane test can see - the pane is
    # correct either way, and only the file on disk is short.
    [pscustomobject]@{
        Name   = 'holder-volume'
        Script = 'test\win32\holder-volume.ps1'
        Stamp  = 'test\win32\holder-volume.stamp.json'
        Covers = @(
            'test\win32\holder-volume.ps1',
            'test\win32\lib\RingSnapshot.ps1',
            'src\remote\agent\ring_snapshot.zig',
            'src\remote\agent\session.zig',
            'src\remote\agent\pty_holder_child.zig'
        )
    },
    # VANISHED sessions (T1162): the reaper's process-table sweep, the only thing
    # that notices a persistent session whose shell exited with nothing reading
    # it. Both directions are the point and neither is visible to a unit test on
    # a synthetic map: a dead session must stop being offered, and a LIVE one
    # must survive every sweep. A regression either way is silent - one leaks
    # unusable sessions forever, the other kills panes the user is still using.
    [pscustomobject]@{
        Name   = 'session-vanished'
        Script = 'test\win32\session-vanished.ps1'
        Stamp  = 'test\win32\session-vanished.stamp.json'
        Covers = @(
            'test\win32\session-vanished.ps1',
            'src\remote\agent\session.zig',
            'src\remote\agent\proc.zig',
            'src\remote\agent\descendants.zig'
        )
    },
    # A shell that EXITS in a persistence pane (T1798, main c6619717b): ConPTY
    # never gives the reader an EOF, so the holder's exit poller and the store's
    # `reapExited` sweep are the whole mechanism on Windows. A regression is a
    # pane left dead and untypeable with its session still reported running.
    [pscustomobject]@{
        Name   = 'session-shell-exit'
        Script = 'test\win32\session-shell-exit.ps1'
        Stamp  = 'test\win32\session-shell-exit.stamp.json'
        Covers = @(
            'test\win32\session-shell-exit.ps1',
            'src\remote\agent\session.zig',
            'src\remote\agent\pty_child.zig',
            'src\remote\agent\pty_host.zig',
            'src\remote\agent\pty_holder_child.zig'
        )
    },
    # The RESUME-OFFSET accounting (T739/T804): how far through its session's
    # stream a reconnecting pane says it has read. The two files here are busy
    # and move for many reasons, and covering them anyway is the point - this
    # harness is the ONLY thing that can see either number, and T739 shipped a
    # week of green unit tests while the frame carrying them was being swallowed
    # on the real transport. T804 then found the labelling those tests assert
    # was inert end to end, which the harness could not see either until its
    # non-repainting arms existed. A wrong number here is silently skipped or
    # silently duplicated output on a restored pane.
    [pscustomobject]@{
        Name   = 'resume-offset'
        Script = 'test\win32\session-resume-offset.ps1'
        Stamp  = 'test\win32\session-resume-offset.stamp.json'
        Covers = @(
            'test\win32\session-resume-offset.ps1',
            'src\remote\connection.zig',
            'src\remote\connection_link.zig',
            'src\remote\connection_types.zig',
            'src\remote\connection_push.zig',
            'src\remote\connection_requests.zig',
            'src\remote\connection_attach.zig',
            'src\remote\connection_panes.zig',
            'src\remote\connection_rpc.zig',
            'src\remote\connection_io.zig',
            'src\termio\Remote.zig'
        )
    },
    # Pane INGEST LAG (T1142): the only harness that measures how far behind its
    # own child a pane's SCREEN runs. Every other test asks whether output
    # ARRIVES; this one asks how fast, on both the agent-backed path and the
    # local `termio.Exec` one, and asserts that the backlog drains rather than
    # stalls. It exists because "the app's terminal state trails the agent's ring
    # by minutes on a burst" was folklore for a week - true on the Debug build,
    # false on the release build, and nothing on the box could tell the two
    # apart. Neither test lane can see any of it: the number only exists with a
    # real ConPTY, a real child and a real parse loop under it.
    # The RELAY's cost, which is a different question from the one above (T1464).
    # `pane-ingest-lag` asks whether a pane's screen catches up; this asks
    # whether it is SLOWER for having its ConPTY held by the agent, by running
    # one workload down both paths and comparing. That contrast is what found a
    # 2.1x deficit in the shipped configuration - invisible to every other test
    # here, because each of them measures one path and none of them measures the
    # difference. Covers the whole trip: the holder's writer, the agent's ingest
    # and framing, and the app's end of the pipe.
    [pscustomobject]@{
        Name   = 'relay-throughput'
        Script = 'test\win32\pane-ingest-ab.ps1'
        Stamp  = 'test\win32\relay-throughput.stamp.json'
        Covers = @(
            'test\win32\pane-ingest-ab.ps1',
            'src\remote\agent\pty_host.zig',
            'src\remote\agent\pty_holder_child.zig',
            'src\remote\agent\server.zig',
            'src\remote\agent\server_io.zig',
            'src\remote\agent\server_open_attach.zig',
            'src\remote\agent\server_session_verbs.zig',
            'src\remote\agent\server_roster.zig',
            'src\remote\agent\server_relaunch.zig',
            'src\remote\agent\server_pumps.zig',
            'src\remote\agent\server_viewer_proc.zig',
            'src\remote\agent\relay_perf.zig',
            'src\remote\pipe_stream.zig',
            # T3239: the agent-held arm's 2-3x was the pane's programs running
            # in efficiency mode; the opt-out that reaches them lives here.
            'src\os\power.zig'
        )
    },
    [pscustomobject]@{
        Name   = 'pane-ingest-lag'
        Script = 'test\win32\pane-ingest-lag.ps1'
        Stamp  = 'test\win32\pane-ingest-lag.stamp.json'
        Covers = @(
            'test\win32\pane-ingest-lag.ps1',
            'src\termio\Remote.zig',
            'src\termio\Exec.zig',
            'src\renderer\State.zig',
            'src\remote\inbound_ring.zig'
        )
    },
    # Holders AT SCALE (T909): once holder-backed spawning became the default,
    # the per-session process stopped being a cost an opt-in user chose and
    # became one every box pays. This is the only harness that runs a realistic
    # fleet of sessions at once and reads the cost off the process table - and
    # the only one where a per-session teardown leak shows up as a pile of
    # orphans rather than as one process nobody notices. It also owns the
    # spawn-time decision in `pty_child.zig`, which no other harness covers:
    # a holder-spawn failure falls back to the in-process child with only a log
    # line, so "every live session has a holder" is the assertion that catches
    # a silent fallback.
    [pscustomobject]@{
        Name   = 'holder-soak'
        Script = 'test\win32\holder-soak.ps1'
        Stamp  = 'test\win32\holder-soak.stamp.json'
        Covers = @(
            'test\win32\holder-soak.ps1',
            'src\remote\agent\pty_child.zig'
        )
    },
    # Non-destructive agent HANDOFF (T907): the choreography that lets the
    # session manager replace itself with a newer build while sessions are open.
    # Two things make it un-shippable un-run. It is the only harness that proves
    # the ROLLBACK - a successor that dies must leave the ORIGINAL agent serving,
    # and the failure mode of getting that wrong is "no agent at all" - and it is
    # the only one that measures the shell pid ACROSS an upgrade rather than
    # across a kill.
    [pscustomobject]@{
        Name   = 'agent-handoff'
        Script = 'test\win32\agent-handoff.ps1'
        Stamp  = 'test\win32\agent-handoff.stamp.json'
        Covers = @(
            'test\win32\agent-handoff.ps1',
            'src\remote\agent\handoff.zig',
            # T4646: F requires the app to wake the pipe supervisor: polling
            # alone cannot pass. Cover both ends of that request.
            'src\apprt\win32\app_agent_upgrade.zig',
            'src\apprt\win32\sbs_layout.zig',
            'src\apprt\win32\update_sbs.zig',
            'src\remote\protocol.zig',
            'src\remote\connection.zig',
            'src\remote\connection_panes.zig',
            'src\remote\agent\main.zig',
            'src\remote\agent\server.zig',
            'src\remote\agent\server_open_attach.zig',
            'src\remote\agent\session.zig',
            'src\apprt\win32\agent_upgrade.zig',
            'src\remote\agent_build.zig'
        )
    },
    # T3252: a full quit + relaunch brings EVERY pane back attached - six panes,
    # so the restore's attaches queue behind each other (the T3254 shape), and a
    # second arm relaunching while an agent handoff is in flight. The covered
    # files are the client side of a bring-up: the connection's reply matching,
    # the termio attach path and the two failure notices it paints.
    [pscustomobject]@{
        Name   = 'relaunch-attach'
        Script = 'test\win32\relaunch-attach.ps1'
        Stamp  = 'test\win32\relaunch-attach.stamp.json'
        Covers = @(
            'test\win32\relaunch-attach.ps1',
            'src\remote\connection.zig',
            'src\remote\connection_link.zig',
            'src\remote\connection_types.zig',
            'src\remote\connection_push.zig',
            'src\remote\connection_requests.zig',
            'src\remote\connection_attach.zig',
            'src\remote\connection_panes.zig',
            'src\remote\connection_rpc.zig',
            'src\remote\connection_io.zig',
            'src\termio\Remote.zig',
            'src\termio\attach_failed_notice.zig',
            'src\termio\open_failed_notice.zig'
        )
    },
    # T3251: the same self-replacement in the shape a REAL delivery produces - the
    # running agent renamed aside (`.old-<stamp>` by the in-app updater) rather
    # than launched from a backup name, which is all agent-handoff.ps1 ever did.
    # That gap let the agent on every release box go unreplaced across four
    # updates. Agent-only and about ten seconds, so it is cheap to keep due.
    [pscustomobject]@{
        Name   = 'agent-handoff-rename'
        Script = 'test\win32\agent-handoff-rename.ps1'
        Stamp  = 'test\win32\agent-handoff-rename.stamp.json'
        Covers = @(
            'test\win32\agent-handoff-rename.ps1',
            'src\remote\agent\handoff.zig',
            'src\apprt\win32\update_apply.zig'
        )
    },
    # The handoff across the FIRST conversion to a versioned install (T4666):
    # both converters put the root launcher at the running agent's old name, so
    # what each leaves in the root is half of what the agent reads.
    [pscustomobject]@{
        Name   = 'agent-handoff-convert'
        Script = 'test\win32\agent-handoff-convert.ps1'
        Stamp  = 'test\win32\agent-handoff-convert.stamp.json'
        Covers = @(
            'test\win32\agent-handoff-convert.ps1',
            'src\remote\agent\handoff.zig',
            'src\apprt\win32\msi_migrate.zig',
            'src\apprt\win32\portable_migrate.zig',
            'src\apprt\win32\update_sbs.zig',
            'src\apprt\win32\sbs_layout.zig',
            'src\apprt\win32\sbs_launcher_main.zig'
        )
    },
    # The agent-upgrade DECISION as the user meets it (T147/T125/T907), and the
    # row T1037 exists because of: the policy grew a whole new arm when the agent
    # learned to replace itself, four of this harness's assertions became wrong
    # in the same commit, and nothing obliged anyone to re-run it - so it sat 27-
    # red at HEAD for 12 days. It is the only harness that drives the real dialog
    # (mandatory modality, decline, accept, the deferral to the next idle moment)
    # and the only one that measures the STAND-DOWN: no dialog, no restart, the
    # session carried across by the agent itself. App.zig is deliberately not
    # covered - it moves for a hundred unrelated reasons and would leave this
    # multi-minute GUI run due every turn - so the residual gap is App.zig's
    # WIRING of the check, which only a run of this catches.
    [pscustomobject]@{
        Name   = 'agent-upgrade'
        Script = 'test\win32\agent-upgrade.ps1'
        Stamp  = 'test\win32\agent-upgrade.stamp.json'
        Covers = @(
            'test\win32\agent-upgrade.ps1',
            'src\apprt\win32\agent_upgrade.zig',
            'src\apprt\win32\LocalAgent.zig',
            # T4669: arm M restores three windows while the agent is being
            # replaced. These build the windows, hold the link each one is put
            # on, and rebuild them when it changes - where T4667 crashed.
            'src\apprt\win32\app_restore_build.zig',
            'src\apprt\win32\app_workspace.zig',
            'src\apprt\win32\app_agent_recovery.zig',
            # T625: the What's New accessory hangs off this harness's skew
            # dialog (arm J), and its absence is arm N - so an edit to the
            # accessory, or to the dialog band it sits in, is due here.
            'src\apprt\win32\WhatsNewNotesView.zig',
            'src\apprt\win32\ConfirmDialog.zig',
            'src\apprt\win32\confirm_dialog_layout.zig',
            'src\apprt\win32\confirm_dialog_window.zig',
            # T626: the OTHER direction's answer - the tray notice arm K raises
            # when the app is the older side. Its uid and click routing live in
            # tray_notify.zig, and a change there is what would silently turn
            # the notice into one nobody can click.
            'src\apprt\win32\tray_notify.zig'
        )
    },
    # The OUTCOME half of that same restart (T421/T884): while the app is down
    # replacing its agent, a detached watcher holds its process handle and starts
    # it again if it ends early. The defect it exists for was reported twice and
    # is invisible to every lane - the app simply never comes back, with no crash
    # record and no further log line, and on 2026-08-03 the box sat with no
    # terminal for fourteen minutes. Nothing in the P1-P3 floor or either unit
    # lane can see it: the guard is a separate detached process, and the arms
    # that matter are the NEGATIVE ones (a cleared marker must relaunch nothing,
    # a malformed spec must launch nothing), which a broken always-relaunch guard
    # would pass on the positive arm alone. `job_spawn.zig` is covered because
    # arm F is precisely about it - the breakaway that keeps the relaunched app
    # alive through a kill-on-close job teardown was EXTRACTED out of
    # relaunch_guard.zig in T524, which is the exact shape where a row naming
    # only relaunch_guard.zig goes quietly blind. App.zig is deliberately not
    # here, for the reason agent-upgrade gives; its ARMING half is covered end to
    # end by that harness's arm H.
    [pscustomobject]@{
        Name   = 'relaunch-guard'
        Script = 'test\win32\relaunch-guard.ps1'
        Stamp  = 'test\win32\relaunch-guard.stamp.json'
        Covers = @(
            'test\win32\relaunch-guard.ps1',
            'src\apprt\win32\relaunch_guard.zig',
            'src\apprt\win32\job_spawn.zig'
        )
    },
    # Cross-lineage layout blobs (T337/T623): the only harness that proves the
    # REAL binary translates a Mac-shaped blob on the launch-restore path and,
    # since T623, that the restored window lands the right way up (the
    # primaryScreenHeight flip). Not in the P1-P3 floor, and the unit lanes
    # cannot see whether decodeLayouts is actually wired into restore.
    [pscustomobject]@{
        Name   = 'layout-blob-cross-lineage'
        Script = 'test\win32\layout-blob-cross-lineage.ps1'
        Stamp  = 'test\win32\layout-blob-cross-lineage.stamp.json'
        Covers = @(
            'src\apprt\win32\mac_layout_blob.zig',
            'src\apprt\win32\layout_blobs.zig',
            'src\apprt\win32\restore_frame.zig',
            'test\win32\layout-blob-cross-lineage.ps1'
        )
    },
    # The delivery pipeline (T531): upgrade-ghoztty-windows.ps1 kills the
    # user's terminal, swaps the installed release, and must bring the terminal
    # back - an edit that breaks any of that only ever fails during a real
    # delivery, where nobody is watching, and neither harness is in the P1-P3
    # floor. The -NoResume incident (2026-08-06: a delivery left the user with
    # no terminal at all) is exactly the class of regression these gate.
    [pscustomobject]@{
        Name   = 'upgrade-staleness'
        Script = 'test\win32\upgrade-staleness.ps1'
        Stamp  = 'test\win32\upgrade-staleness.stamp.json'
        Covers = @(
            'scripts\upgrade-ghoztty-windows.ps1',
            'scripts\launch-upgrade.ps1',
            'scripts\delivery-version.ps1',
            # T3373: the version probe's timeout kill (B24/B25).
            'scripts\lib\ProcessTree.ps1',
            'test\win32\upgrade-staleness.ps1',
            # T1098: section E is what raised a system-modal dialog for as long
            # as it existed, and E23 is the arm that would now catch it.
            'test\win32\lib\ModalSweep.ps1'
        )
    },
    # The INSTALL-OWNERSHIP rule (T1218, decision D85): nothing in this repo may
    # replace the user's installed Ghoztty - only the in-app updater, and only
    # with a published release. The rule lives in one dot-sourced file and is
    # enforced at two call sites, none of which any lane or P1-P3 script touches,
    # and the failure it prevents is silent by construction: the swap succeeds,
    # the terminal keeps working, and the version it reports describes bytes
    # nobody ever released. This row replaced `morning-refresh`, whose harness was
    # retired along with the morning swap it guarded.
    [pscustomobject]@{
        Name   = 'install-ownership'
        Script = 'test\win32\install-ownership.ps1'
        Stamp  = 'test\win32\install-ownership.stamp.json'
        Covers = @(
            'scripts\install-ownership.ps1',
            'scripts\upgrade-ghoztty-windows.ps1',
            'scripts\launch-upgrade.ps1',
            'test\win32\install-ownership.ps1'
        )
    },
    # The OTHER half of D85 (T1220): the daily publish is now the only way the
    # day's work reaches the user's terminal, and every part of it fails quietly.
    # A due decision that goes shy ships nothing and looks identical to a quiet
    # day; a version scheme that walks the wrong axis is only visible weeks
    # later; a skip that became a failure stalls the loop. Nothing in the lanes
    # or the P1-P3 floor touches any of it. This row is the replacement for
    # `morning-refresh`'s, which retired with the swap it guarded.
    [pscustomobject]@{
        Name   = 'daily-publish'
        Script = 'test\win32\daily-publish.ps1'
        Stamp  = 'test\win32\daily-publish.stamp.json'
        Covers = @(
            'scripts\daily-publish.ps1',
            'scripts\publish-windows-tag.ps1',
            # T1444: the release notes the publisher authors before it tags.
            'scripts\release-notes-author.ps1',
            # T2908: the notes commit's retry and its NOTES GUARD lines (section W).
            'scripts\lib\ReleaseNotesCommit.ps1',
            # T1451: the manual pre-release checks the publish names (section U).
            'scripts\lib\ManualChecks.ps1',
            'scripts\manual-check.ps1',
            'test\win32\daily-publish.ps1'
        )
    },
    # The MEASURED half of the delivery (T198), which had a harness but no row
    # here: `deliver-windows-build.ps1` is what proves the Desktop portable, the
    # network share, the loose agent and the portable ZIP actually received the
    # build - and every claim it makes is a read-back, so an edit that weakens
    # one turns a delivery into an assertion again without any lane going red.
    # Its harness is hermetic (a sandbox under %TEMP%, no Docker, no network), so
    # there is no reason for it not to be gated. Noticed while adding the
    # sign-in read-back in T795.
    [pscustomobject]@{
        Name   = 'deliver-verify'
        Script = 'test\win32\deliver-windows-build.ps1'
        Stamp  = 'test\win32\deliver-windows-build.stamp.json'
        Covers = @(
            'scripts\deliver-windows-build.ps1',
            'scripts\delivery-manifest.ps1',
            # T727: the audit's unattended reader. An edit to it changes what the
            # claim reports every morning, so it owes the same proof as the
            # delivery it reads.
            'scripts\deliver-audit.ps1',
            'test\win32\deliver-windows-build.ps1'
        )
    },
    # The reboot floor's ONE user-visible promise (T230/T823): an agent restart
    # must never put a recorded command back on a CPU. Nothing in the P1-P3 floor
    # or either unit lane can see it - the policy only fires when the agent has
    # restarted and materialized a dead tombstone from disk, which takes a real
    # reboot-equivalent cycle - so a `termio\Remote.zig` edit that broke it would
    # stay invisible until the user's next reboot silently started a brand-new
    # Claude Code session in every pane, which is the exact complaint that
    # produced T230. Only the DEFAULT-policy harness is gated: `rerun`/`prompt`
    # are opt-ins nobody's reboot lands on by accident, so their harness
    # (`session-relaunch.ps1`, where T824's DECRQM oracle lives) has its own row
    # below rather than a place in this one - since T1698, when "run it by hand"
    # turned out to mean "nobody runs it".
    [pscustomobject]@{
        Name   = 'session-relaunch'
        Script = 'test\win32\session-relaunch-notify.ps1'
        Stamp  = 'test\win32\session-relaunch-notify.stamp.json'
        Covers = @(
            'src\termio\Remote.zig',
            'src\termio\session_notice.zig',
            # T975: the agent's pipe TRANSPORT belongs here because this harness
            # is the only thing that noticed when it broke. A listener that
            # stopped accepting after one abandoned dial passed every test lane
            # (nothing there aborts a dial) and every other acceptance script
            # (they all reach a healthy agent first) - and cost a rebooting user
            # their entire layout, because the app's own timed-out dial was the
            # thing that wedged the agent it had just spawned.
            'src\remote\pipe_stream.zig',
            # T1015: how this harness reads the manifest it scores (Wait-Manifest,
            # the leaf and snapshot-offset readers). A reader that misparsed the
            # file would score a correct restore against the wrong leaves.
            'test\win32\lib\SessionManifest.ps1',
            # T922: what a restored pane can possibly SHOW is decided before the
            # kill, by the manifest. The writer and the refresh policy are
            # therefore part of this harness's subject - arm A15 is scored on a
            # marker that only reaches the pane through this file - even though
            # neither is on the restore path itself. `App.zig` is deliberately
            # NOT here: it is edited by most tasks and would leave this
            # twelve-minute GUI run due every turn, so the policy was split out
            # into `layout_refresh.zig` to be watchable on its own. The residual
            # gap is App.zig's WIRING of it (the timer, the pane walk), which
            # only a run of this harness catches.
            'src\apprt\win32\session_layout.zig',
            'src\apprt\win32\layout_refresh.zig',
            # T974: arm M is the only place the ADOPTION path is scored on what
            # the user sees - the program they were running is the same process,
            # and no pane claims an interruption. `holder-adopt` covers the same
            # file on the mechanism side (same shell pid, same holder); this
            # harness is what notices when adoption still "works" and the panes
            # get told they died anyway. Rarely edited, so the twelve-minute run
            # this makes due is not a per-turn cost.
            'src\remote\agent\holder_adopt.zig',
            # T1140: every reboot arm kills through the shared helper.
            'test\win32\lib\RebootShape.ps1',
            'test\win32\session-relaunch-notify.ps1'
        )
    },
    # T1698: the opt-in RELAUNCH policies (`rerun`/`prompt`), which the row above
    # deliberately left to "run it by hand". Nobody did: the restart divider
    # vanished on 2026-09-02 and the harness that says so sat red, unrun, for
    # three weeks. What broke it was not a RELAUNCH edit at all but cmd.exe's
    # prompt integration (the dead shell's OSC 133 prompt, replayed, left open),
    # so the shell-integration source is covered as well as the replay path.
    [pscustomobject]@{
        Name   = 'session-relaunch-rerun'
        Script = 'test\win32\session-relaunch.ps1'
        Stamp  = 'test\win32\session-relaunch.stamp.json'
        Covers = @(
            'src\termio\Remote.zig',
            'src\termio\restore_park.zig',
            'src\termio\shell_integration.zig',
            'src\remote\agent\ring_snapshot.zig',
            'test\win32\lib\RingSnapshot.ps1',
            'test\win32\session-relaunch.ps1'
        )
    },
    # T1817: a reboot restore of panes that were running a TUI - the shape every
    # one of the user's Claude Code panes is in, which the ping/echo panes of
    # the two rows above never exercise. It scores what the Mac's
    # `--reboot-tui` scenario scores (main 7e78aacf4): the conversation history
    # exactly once and in order, no query reply typed into the new shell, no
    # mode left armed, a live prompt, the real size, and history that survives
    # a resize. The snapshot writer, the restore-path helpers and the inbound
    # ring are each a place one of those outcomes was broken on the Mac.
    [pscustomobject]@{
        Name   = 'session-reboot-tui'
        Script = 'test\win32\session-reboot-tui.ps1'
        Stamp  = 'test\win32\session-reboot-tui.stamp.json'
        Covers = @(
            'src\termio\Remote.zig',
            'src\termio\restore_history.zig',
            'src\termio\session_snapshot.zig',
            'src\termio\session_notice.zig',
            'src\remote\inbound_ring.zig',
            'test\win32\lib\PaneLiveness.ps1',
            # T1140: the reboot shape it is named for.
            'test\win32\lib\RebootShape.ps1',
            'test\win32\session-reboot-tui.ps1'
        )
    },
    # T1048: the only harness that measures WHICH captured tree a rebuilt tab is
    # rebuilt from. It drives the one window nothing else can reach - the tab
    # list moving between `captureSessionLayout` and the rebuild, while the
    # re-dial is blocked on a frozen agent - and scores the shell pid at each tab
    # POSITION. agent-recovery.ps1 covers the same recovery on a single-tab
    # window, where a positional join and an identity join agree, so a pairing
    # regression is invisible there and green everywhere else: the panes all come
    # back, just holding each other's sessions.
    [pscustomobject]@{
        Name   = 'agent-recovery-tabs'
        Script = 'test\win32\agent-recovery-tabs.ps1'
        Stamp  = 'test\win32\agent-recovery-tabs.stamp.json'
        Covers = @(
            'test\win32\agent-recovery-tabs.ps1',
            # The pairing itself, and the identity it pairs on. `App.zig` is
            # deliberately not here for the same reason session-relaunch keeps it
            # out: it is edited by most tasks and would leave this GUI run due
            # every turn.
            'src\apprt\win32\session_layout.zig'
        )
    },
    # T1861: a STASHED pane stays stashed through in-place agent recovery, on
    # both rebuild paths - the leaf swap (`Window.replaceTabLeaf` carries
    # `stash_seq`) and the root fallback (`applyRecordedStash` from the
    # capture). stash-restore.ps1 covers only the app-restart path. App.zig and
    # Window.zig stay out for the agent-recovery-tabs reason above; what the
    # stash and the recovery decide lives in the pure modules listed.
    [pscustomobject]@{
        Name   = 'stash-recovery'
        Script = 'test\win32\stash-recovery.ps1'
        Stamp  = 'test\win32\stash-recovery.stamp.json'
        Covers = @(
            'test\win32\stash-recovery.ps1',
            'src\apprt\win32\pane_stash.zig',
            'src\apprt\win32\agent_recovery.zig',
            'src\apprt\win32\session_layout.zig'
        )
    },
    # T2876: in-place local-agent crash recovery on a single window - the kill
    # (C/E), the blip that must change nothing (G) and its negative control (H),
    # and the aborted re-dial a retry has to save (I/J), plus the pane opened
    # while the agent is wedged (K). It had no row, so T2597's pane-window pool
    # broke its rebuild oracle and nothing obliged anyone to re-run it for eight
    # days. `pane_pool.zig` is here for exactly that reason: the pool decides
    # what a rebuilt pane's window is, which is what the oracle used to read.
    [pscustomobject]@{
        Name   = 'agent-recovery'
        Script = 'test\win32\agent-recovery.ps1'
        Stamp  = 'test\win32\agent-recovery.stamp.json'
        Covers = @(
            'test\win32\agent-recovery.ps1',
            'src\apprt\win32\agent_recovery.zig',
            'src\apprt\win32\LocalAgent.zig',
            'src\apprt\win32\pane_pool.zig'
        )
    },
    # The clipboard is a machine-wide resource with a give-up-at-once API, so
    # its regressions are INTERMITTENT by construction: a copy that vanishes one
    # time in ten reads to a user as flakiness in their own hands, and to every
    # other harness here as a pass. This one manufactures the contention (a
    # second process holding the clipboard on a real HWND) and drives a real
    # copy through OSC 52, so the give-up shape fails ON PURPOSE rather than on
    # somebody's unlucky afternoon. Surface.zig is deliberately NOT covered - it
    # is edited by most tasks and would leave this due every turn; the retry
    # helper and the source guard in arm C are what keep the call sites honest.
    [pscustomobject]@{
        Name   = 'clipboard-retry'
        Script = 'test\win32\clipboard-retry.ps1'
        Stamp  = 'test\win32\clipboard-retry.stamp.json'
        Covers = @(
            'src\apprt\win32\clipboard_open.zig',
            'src\apprt\win32\clipboard_image.zig',
            'test\win32\clipboard-retry.ps1'
        )
    },
    # The paste chords themselves (T993): the only harness that proves ctrl+v
    # and shift+insert PASTE when the clipboard holds text and FALL THROUGH to
    # the pane as a raw key when it does not (T154/T156), and that ctrl+insert
    # copies or falls through the same way (T522). It had no row, so T947
    # rewrote the paste read and the gate stayed silent. Covers the read
    # (Surface.zig's clipboardRequest, over the retried open) and the Windows
    # mirror block in Config.zig that makes those chords performable. Surface.zig
    # is here - as it is for close-confirm and remote-disconnect - because the
    # read this harness exists to prove lives in it and nowhere else.
    [pscustomobject]@{
        Name   = 'clipboard-paste'
        Script = 'test\win32\clipboard-paste.ps1'
        Stamp  = 'test\win32\clipboard-paste.stamp.json'
        Covers = @(
            'src\apprt\win32\Surface.zig',
            'src\apprt\win32\clipboard_open.zig',
            'src\apprt\win32\claude_image_paste.zig',
            'src\config\Config.zig',
            'test\win32\clipboard-paste.ps1'
        )
    },
    # T1799: every win32 copy route (three chords, the context menu,
    # copy-on-select) and the link hover undo a TUI's own wrapping and margin,
    # while +read stays raw. Covers the shared transform (hard_wrap.zig decides
    # the seams, formatter.zig applies them) and the context menu's action
    # mapping, the one win32 file that chooses which action Copy performs.
    [pscustomobject]@{
        Name   = 'tui-copy-reflow'
        Script = 'test\win32\tui-copy-reflow.ps1'
        Stamp  = 'test\win32\tui-copy-reflow.stamp.json'
        Covers = @(
            'src\terminal\hard_wrap.zig',
            'src\terminal\formatter.zig',
            'src\apprt\win32\context_menu.zig',
            'test\win32\tui-copy-reflow.ps1'
        )
    },
    [pscustomobject]@{
        Name   = 'upgrade-no-fork'
        Script = 'test\win32\upgrade-no-fork.ps1'
        Stamp  = 'test\win32\upgrade-no-fork.stamp.json'
        Covers = @(
            'scripts\upgrade-ghoztty-windows.ps1',
            'scripts\loop-session.ps1',
            'test\win32\upgrade-no-fork.ps1'
        )
    },
    # The release wiring (T578): the workflows, the shared artifact/toolchain
    # scripts, and the on-box publish path only ever execute during an actual
    # release or a CI run nobody on this box watches, so an edit to any of
    # them can only be caught by the static harness -- which sat red for a
    # week after T577 changed the triggers, because nothing tied these files
    # to a run of it.
    #
    # SPLIT IN TWO (T898). release-artifacts.ps1 has a Docker-gated section, and
    # it only stamped on a run with zero skips - the right bar for the packaging
    # payload, and the wrong one for a workflow file. Docker is deliberately kept
    # down on this box, so between 2026-08-16 and 2026-08-18 an edit to
    # fork-ci.yml left this row due FOREVER: twelve turns met a permanently-red
    # guard, twelve filed a duplicate task for it, and every commit in between
    # went out under the `-NoGuardDue` hatch, which is how a hatch stops meaning
    # anything. The wiring files below are proved end to end by sections A, C, E
    # and F, none of which touch Docker, so this row stamps from an ordinary
    # green run. The two payload scripts moved to the packaging row, which keeps
    # the zero-skip bar.
    [pscustomobject]@{
        Name   = 'release-artifacts'
        Script = 'test\win32\release-artifacts.ps1'
        Stamp  = 'test\win32\release-artifacts.stamp.json'
        Covers = @(
            '.github\workflows\release-windows.yml',
            '.github\workflows\fork-ci.yml',
            'dist\windows-installer\build-release-artifacts.sh',
            'dist\windows-installer\install-msitools.sh',
            'dist\windows-installer\sign-artifacts.sh',
            'dist\windows-installer\verify-setup-embed.py',
            'test\win32\release-artifacts.ps1'
        )
    },
    # The PACKAGING half of the same harness (T898): the scripts that actually
    # build the payload, whose only real proof is section B running them and
    # reading the artifact back. A run that could not build vouching for the
    # payload is the exact lie T783's mechanism exists to prevent.
    #
    # Split in two by T1052, because the two payloads no longer have the same
    # requirement. The MSI needs wixl/msitools, which is Linux tooling and
    # therefore Docker on this box; the portable ZIP needs bash + python3 and
    # nothing else, so section B builds it through Git Bash and reads its entry
    # set back on any box with git installed. Keeping them on one row meant the
    # ZIP - the artifact that had silently shipped without ghoztty.com for
    # months - could not be proved here at all. The harness itself is
    # deliberately NOT covered by either row: it is the wiring row's subject,
    # and an edit to a static assertion must not put these rows out of reach.
    #
    # ADVISORY since T1189, and that word is doing real work. The question this
    # row asks - does the package still COMPILE? - cannot be answered on this
    # box at all: wixl is Linux tooling, Docker is deliberately kept down here
    # (a WSL2 backend that has buried the machine before), and starting it is
    # the user's call. So the row was due after every build-msi.sh edit and the
    # only way past the pre-commit gate was `validate -NoGuardDue` - an override
    # pressed every time, which is indistinguishable from the misuse that hatch
    # exists to make visible. A blocking gate with only one possible answer is
    # not a gate.
    #
    # What still holds build-msi.sh to account, so this is a de-escalation and
    # not a hole:
    #   * the `install-launch` row below covers the same file and IS blocking -
    #     it is cleared by a Docker-less run, so a build-msi.sh edit still has
    #     to produce evidence before it can be committed;
    #   * sections B5-B7 of this same harness parse the generated WXS without
    #     Docker, which is T1218's whole defect class;
    #   * fork-ci's `windows-cross` job COMPILES the MSI on every push, and
    #     `parity-tasks.ps1 validate` already FAILS on a red CI verdict (T1219),
    #     so the compile is enforced by the machine that can actually answer it,
    #     one turn later, rather than by a stamp nothing here can write.
    #
    # This row is what reports whether that answer has been READ: printed by
    # every claim, never counted against validate, and cleared either by a local
    # Docker run (exactly as before) or from the green CI run that proved it -
    #
    #   powershell -NoProfile -File scripts\guard-due.ps1 stamp-ci -Guard release-artifacts-packaging
    #
    # which stamps only when the covered files at that run's commit are byte for
    # byte what is on disk now (see `CiEvidence` and the `stamp-ci` action).
    [pscustomobject]@{
        Name       = 'release-artifacts-packaging'
        Script     = 'test\win32\release-artifacts.ps1'
        RunArgs    = '-RequireDocker'
        Stamp      = 'test\win32\release-artifacts-packaging.stamp.json'
        Advisory   = $true
        CiEvidence = [pscustomobject]@{ Workflow = 'Fork CI'; Job = 'windows-cross' }
        Covers     = @(
            'dist\windows-installer\build-msi.sh'
        )
    },
    # Remote Desktop, for real (T1253). This is the second shape of the row
    # above: a question this box is PHYSICALLY unable to answer, whose answer
    # matters anyway. Windows 11 Pro serves one interactive session at a time,
    # so an RDP connection from anywhere - localhost included - disconnects the
    # console rather than joining it; getting a remote session takes a second
    # machine and a person on it. Unlike `release-artifacts-packaging` there is
    # no `CiEvidence` to lean on either: a GitHub runner has no RDP session
    # either, and the whole point of T1253 is that the environment, not the
    # code path, is the subject. `GHOZTTY_GL_FORCE_VERSION` proves the path.
    #
    # So this row is a standing REMINDER with a narrow trigger: an edit to the
    # two files that decide which OpenGL implementation a remote session ends
    # up on makes the recorded RDP evidence stale, and says so at every claim,
    # until somebody re-runs it from a remote session. `Surface.zig` is
    # deliberately NOT covered - it is edited constantly for reasons that have
    # nothing to do with GL selection, and a row that is always due is a row
    # nobody reads.
    [pscustomobject]@{
        Name     = 'rdp-session'
        Script   = 'test\win32\rdp-session.ps1'
        Stamp    = 'test\win32\rdp-session.stamp.json'
        Advisory = $true
        # A remote session has to be ORIGINATED from a second machine by a
        # person; T1256 is parked on exactly that (T938).
        KnownBlockedBy = 'T1256'
        Covers   = @(
            'src\renderer\gl_loader.zig',
            'src\renderer\gl_report.zig',
            'test\win32\rdp-session.ps1'
        )
    },
    # The shared log sink (T270, T410). `%LOCALAPPDATA%\ghoztty\ghoztty.log` is
    # the only diagnostic surface a release build leaves behind, and its two
    # contracts - every line carries a timestamp and a pid inside ONE write, and
    # the file is bounded to two generations - are measured by nothing in the
    # P1-P3 floor. They cannot be: the sink is compiled out of Debug builds, so
    # the only thing that can answer is an acceptance run against a release exe.
    #
    # `src\main_ghostty.zig` is deliberately NOT covered, on the `Surface.zig`
    # argument above: it holds the ~25-line call site, and it is edited most
    # weeks for startup reasons that cannot reach the sink, while the logic that
    # decides line SHAPE and the size BOUND is entirely in the two modules
    # below. A row that is due after every unrelated startup edit is a row
    # nobody reads - and it would charge each of those edits a ReleaseFast
    # build, which is what running this harness costs.
    # The agent's and its pty holders' own sink (T1721): agent.log in the
    # agent's state dir, the Windows spelling of the Mac LaunchAgent redirect.
    # Covers the sink module, its root wiring and the rotation it reuses; the
    # Debug agent is the subject, so a run costs one debug build and seconds.
    [pscustomobject]@{
        Name   = 'agent-log'
        Script = 'test\win32\agent-log.ps1'
        Stamp  = 'test\win32\agent-log.stamp.json'
        Covers = @(
            'src\remote\agent\agent_log.zig',
            'src\agent_main.zig',
            'src\os\log_rotate.zig',
            'test\win32\agent-log.ps1'
        )
    },
    [pscustomobject]@{
        Name   = 'log-sink'
        Script = 'test\win32\log-append.ps1'
        Stamp  = 'test\win32\log-sink.stamp.json'
        Covers = @(
            'src\os\log_stamp.zig',
            'src\os\log_rotate.zig',
            'src\os\log_gate.zig',
            'test\win32\log-append.ps1'
        )
    },
    [pscustomobject]@{
        Name   = 'release-artifacts-zip'
        Script = 'test\win32\release-artifacts.ps1'
        Stamp  = 'test\win32\release-artifacts-zip.stamp.json'
        Covers = @(
            'dist\windows-installer\build-portable-zip.sh'
        )
    },
    # The release symbols asset (T1936). The packager's identity check and the
    # fetch script's MATCH/MISMATCH are the only thing between a release and a
    # symbol store that looks complete and resolves nothing, and both run only
    # inside a real release or a user's triage - no lane reaches either.
    [pscustomobject]@{
        Name   = 'release-symbols'
        Script = 'test\win32\release-symbols.ps1'
        Stamp  = 'test\win32\release-symbols.stamp.json'
        Covers = @(
            'dist\windows-installer\build-symbols-zip.py',
            'dist\windows-installer\build-release-artifacts.sh',
            'dist\windows-installer\upload-symbols-sentry.sh',
            'scripts\fetch-symbols.ps1',
            '.github\workflows\release-windows.yml',
            'test\win32\release-symbols.ps1'
        )
    },
    # The site's Windows downloads (T353). Both halves of the release's website
    # update -- the rewrite script and the gh-pages publish script it runs
    # inside -- only ever execute during a real release, and the publish
    # script's retry loop does not execute even then unless a concurrent
    # appcast push beats it. Section G runs both for real against local bare
    # repos with that collision staged, so an edit here can be caught on this
    # box; nothing else in the tree looks at either file. Stamped by any run
    # with zero failures: sections E and F need the network and cover neither
    # script, so gating the stamp on their skips would make this row a wedge on
    # an offline box (the T898 lesson).
    # One Windows installer (T1175). The retirement of the standalone agent
    # MSI is a SHAPE, not a code path: nothing crashes if a link, a publish
    # target or a doc paragraph brings the second installer back, and nothing
    # else in the tree reads these files. This row is what makes an edit to
    # any download surface ask whether the invariant still holds.
    [pscustomobject]@{
        Name   = 'one-installer'
        Script = 'test\win32\one-installer.ps1'
        Stamp  = 'test\win32\one-installer.stamp.json'
        # The product site itself is read from the deployed gh-pages branch
        # (T2808: main deleted the in-repo mirror), so it has no file here.
        Covers = @(
            'relay\deploy\www\index.html',
            'relay\deploy\install.ps1',
            'relay\deploy\publish-agent.sh',
            'relay\deploy\Caddyfile.example',
            'relay\README.md',
            '.claude\commands\release.md',
            # Section C reads the agent's relay entry point to assert the
            # self-updater is GONE from the code, not merely unpublished (T550).
            'src\remote\agent\main.zig',
            'test\win32\one-installer.ps1'
        )
    },
    # Installing ends with a running terminal, and installs the whole product
    # (T1176). Both halves are shapes inside one bash script: a dropped agent
    # or twin makes a half-product that looks installed, and a dropped custom
    # action makes an install that finishes with nothing on screen. Neither is
    # visible without building an MSI, which needs Docker on this box - so
    # this row is what makes an edit to build-msi.sh ask the question here,
    # where it can be answered with no toolchain at all.
    [pscustomobject]@{
        Name   = 'install-launch'
        Script = 'test\win32\install-launch.ps1'
        Stamp  = 'test\win32\install-launch.stamp.json'
        Covers = @(
            'dist\windows-installer\build-msi.sh',
            'dist\windows-installer\build-release-artifacts.sh',
            '.github\workflows\fork-ci.yml',
            'test\win32\install-launch.ps1'
        )
    },
    # Installing over a running Ghoztty closes it and brings it back, and never
    # asks for a reboot (T1204). The app half is a registration and one branch
    # in a window handler - both invisible until an installer meets a locked
    # file, which is the worst possible time to discover them missing - and the
    # MSI half is a property nobody would notice going absent until a user is
    # told to restart their PC. `Window.zig` and `App.zig` are deliberately not
    # listed: they are touched by nearly every task, and a row that is
    # permanently due is a row nobody reads.
    [pscustomobject]@{
        Name   = 'install-restart'
        Script = 'test\win32\install-restart.ps1'
        Stamp  = 'test\win32\install-restart.stamp.json'
        Covers = @(
            'src\apprt\win32\restart_manager.zig',
            'dist\windows-installer\build-msi.sh',
            'test\win32\install-restart.ps1',
            # T3493: the A4/A6/A7 source scans read these two; uncovered, A4 rotted for a month after T3464 moved register() into app_run.zig.
            'src\apprt\win32\app_run.zig',
            'src\apprt\win32\window_wndproc.zig'
        )
    },
    # An upgrade must not kill the sessions it exists to preserve (T1207). The
    # agent and its `--pty-host` holders are windowless, so the Restart
    # Manager's only move on them is termination - and the whole defence is one
    # custom action scheduled before InstallValidate plus a small module that
    # renames one image aside. Every part of that is invisible until an
    # installer meets a live session, which is the worst possible moment to
    # discover it missing. `App.zig` and `main_ghostty.zig` are deliberately not
    # listed: they are touched by nearly every task, and a row that is
    # permanently due is a row nobody reads.
    [pscustomobject]@{
        Name   = 'install-prepare'
        Script = 'test\win32\install-prepare.ps1'
        Stamp  = 'test\win32\install-prepare.stamp.json'
        Covers = @(
            'src\apprt\win32\install_prepare.zig',
            'dist\windows-installer\build-msi.sh',
            'test\win32\install-prepare.ps1'
        )
    },
    # Re-running the installer for the version already installed must say so
    # rather than vanish (T1291). The MSI half and the app half are one feature
    # - the package runs the exe and reads its exit code - so an edit to either
    # side asks the same harness whether the pair still agrees.
    [pscustomobject]@{
        Name   = 'install-maintenance'
        Script = 'test\win32\install-maintenance.ps1'
        Stamp  = 'test\win32\install-maintenance.stamp.json'
        Covers = @(
            'src\apprt\win32\install_maintenance.zig',
            'dist\windows-installer\build-msi.sh',
            'test\win32\install-maintenance.ps1'
        )
    },
    # The installer derives ghoztty.com at install time instead of carrying a
    # second 20 MB copy (T2071). The recipe (build-msi.sh), the DLL actions and
    # the shared PE edit are one feature: a slip in any of them is an install
    # whose `ghoztty` from PowerShell does nothing, seen only by a user.
    [pscustomobject]@{
        Name   = 'install-console-twin'
        Script = 'test\win32\install-console-twin.ps1'
        Stamp  = 'test\win32\install-console-twin.stamp.json'
        Covers = @(
            'dist\windows-installer\build-msi.sh',
            'src\apprt\win32\install_ca.zig',
            'src\apprt\win32\console_twin.zig',
            'src\build\patch_subsystem_main.zig',
            'test\win32\install-console-twin.ps1'
        )
    },
    # Somebody actually installs the installer and clicks through it (T1299).
    # Fresh install, upgrade, same-version maintenance, older-over-newer and
    # uninstall, driven with a real msiexec against a real package rewritten to
    # a throwaway identity - the only row in this table whose subject is the
    # product a user meets rather than the recipe that builds it.
    #
    # ADVISORY, and for the reason `release-artifacts-packaging` above is: the
    # subject is a PACKAGE, this box cannot build one (wixl, therefore Docker),
    # and the newest published release is by definition the state of the world
    # BEFORE the edit that makes this row due. So on the turn that edits
    # `build-msi.sh` the question is unanswerable here, which is exactly the
    # shape a hatch pressed every time cannot carry. It reports at every claim,
    # the daily publish gives it a package carrying the change within a day, and
    # its teeth in the meantime are fork-ci's `windows-cross` compile of the same
    # file. A clean walk with no skipped case stamps it the normal way.
    [pscustomobject]@{
        Name     = 'install-walkthrough'
        Script   = 'test\win32\install-walkthrough.ps1'
        Stamp    = 'test\win32\install-walkthrough.stamp.json'
        Advisory = $true
        Covers   = @(
            'dist\windows-installer\build-msi.sh',
            'scripts\msi-test-identity.ps1',
            'test\win32\install-walkthrough.ps1'
        )
    },
    # What Apps & Features shows, read off the machine (T1210). Every other
    # check of T1205's version split reads the recipe; this one reads the
    # Uninstall key Windows wrote and the cached MSI it installed from, and its
    # first run found Windows ignoring the property (T2168). Arm C reads the
    # user's real install, read-only: red while the rows earlier upgrades
    # orphaned are still listed (T2327 stopped new ones, T2679 sweeps the rest).
    [pscustomobject]@{
        Name   = 'arp-version'
        Script = 'test\win32\arp-version.ps1'
        Stamp  = 'test\win32\arp-version.stamp.json'
        Covers = @(
            'scripts\arp-version-check.ps1',
            'scripts\lib\ArpVersion.ps1',
            'test\win32\arp-version.ps1'
        )
    },
    # One Apps & Features entry after a major upgrade (T2327). wixl sequenced
    # RemoveExistingProducts after InstallFinalize, so every in-app update left
    # the replaced release listed; this installs a real published release over
    # its own predecessor, as published and with the removal moved early, and
    # counts what Settings > Apps would show.
    [pscustomobject]@{
        Name   = 'arp-orphan'
        Script = 'test\win32\arp-orphan.ps1'
        Stamp  = 'test\win32\arp-orphan.stamp.json'
        Covers = @(
            'dist\windows-installer\build-msi.sh',
            'scripts\msi-test-identity.ps1',
            'test\win32\lib\ThrowawayProduct.ps1',
            'test\win32\arp-orphan.ps1'
        )
    },
    # The dead Apps & Features rows pre-T2327 updates left behind are swept by
    # the app at launch (T2679). This writes throwaway rows into the real HKCU
    # Uninstall key and proves the app removes exactly the dead one in the
    # package's shape, nothing else, and nothing while an install is running.
    [pscustomobject]@{
        Name   = 'arp-sweep'
        Script = 'test\win32\arp-sweep.ps1'
        Stamp  = 'test\win32\arp-sweep.stamp.json'
        Covers = @(
            'src\apprt\win32\arp_orphan.zig',
            'src\apprt\win32\ArpOrphanSweep.zig',
            'test\win32\arp-sweep.ps1'
        )
    },
    # "Which Ghoztty am I running?" has ONE answer per surface (T1205). Windows
    # cannot replace a running image, so the file on disk and the process in
    # front of the user are routinely different builds - and the About box used
    # to print one's version beside the other's date, which is worse than
    # printing nothing. Nothing here fails to compile when it drifts: a lost
    # field, a renamed label, a comparison that quietly always answers "fresh"
    # all leave a green build and an unanswerable question. `Surface.zig` and
    # `App.zig` are deliberately not listed - every task touches them, and a
    # permanently-due row is a row nobody reads.
    [pscustomobject]@{
        Name   = 'build-identity'
        Script = 'test\win32\ipc-version.ps1'
        Stamp  = 'test\win32\ipc-version.stamp.json'
        Covers = @(
            'src\apprt\win32\provenance.zig',
            'src\apprt\win32\image_freshness.zig',
            'src\apprt\win32\tray_notify.zig',
            'src\cli\version.zig',
            'test\win32\ipc-version.ps1'
        )
    },
    # T1555: activating an About link reaches the URL it claims - click and
    # Enter, the release row's `win-v` tag page, Enter on a link leaving the
    # box open. ipc-version.ps1 proves the row exists; this proves it goes
    # somewhere, through the Debug-only openUrl recorder seam.
    [pscustomobject]@{
        Name   = 'about-links'
        Script = 'test\win32\about-links.ps1'
        Stamp  = 'test\win32\about-links.stamp.json'
        Covers = @(
            'src\apprt\win32\about_links.zig',
            'src\apprt\win32\open_url_seam.zig',
            'src\apprt\win32\ConfirmDialog.zig',
            'src\apprt\win32\confirm_dialog_layout.zig',
            'src\apprt\win32\confirm_dialog_window.zig',
            'test\win32\about-links.ps1'
        )
    },
    # T3288: the About box's labelled rows PAINT right in both themes - each
    # read-only value EDIT on the dialog surface in the panel secondary color,
    # each label in the body color - scored off a -Sync capture of a light and
    # a dark leg. ipc-version.ps1 asserts the rows' geometry and text only. The
    # colors come from ConfirmDialog's WM_CTLCOLORSTATIC and the panel palette
    # system_colors derives, and the expected values from lib\ColorMath.ps1.
    [pscustomobject]@{
        Name   = 'about-rows-theme'
        Script = 'test\win32\about-rows-theme.ps1'
        Stamp  = 'test\win32\about-rows-theme.stamp.json'
        Covers = @(
            'src\apprt\win32\ConfirmDialog.zig',
            'src\apprt\win32\confirm_dialog_layout.zig',
            'src\apprt\win32\system_colors.zig',
            'test\win32\lib\ColorMath.ps1',
            'test\win32\about-rows-theme.ps1'
        )
    },
    # The stale-build notification itself (T1211): the timer's decision, its
    # once-per-file dedupe, the About box's Restart/Later offer, and a restart
    # that cannot be set up leaving the window alive. ipc-version.ps1 covers
    # the sentence; this covers everything a user would actually be shown.
    [pscustomobject]@{
        Name   = 'stale-build-notify'
        Script = 'test\win32\stale-build-notify.ps1'
        Stamp  = 'test\win32\stale-build-notify.stamp.json'
        Covers = @(
            'src\apprt\win32\provenance.zig',
            'src\apprt\win32\image_freshness.zig',
            'src\apprt\win32\tray_notify.zig',
            'src\apprt\win32\relaunch_guard.zig',
            'test\win32\stale-build-notify.ps1'
        )
    },
    # The app never just stops (T1686). The exit ledger is the only witness a
    # vanished terminal leaves, and its failure modes are silent both ways: a
    # missing `exit` record makes every clean quit look like a disappearance,
    # and a bad liveness check makes every second window accuse the first.
    # `App.zig`/`Window.zig` hold the recordExit call sites and are left out for
    # the same permanently-due reason the startup-failure row gives.
    [pscustomobject]@{
        Name   = 'exit-reason'
        Script = 'test\win32\exit-reason.ps1'
        Stamp  = 'test\win32\exit-reason.stamp.json'
        Covers = @(
            'src\apprt\win32\exit_reason.zig',
            'src\os\exit_ledger.zig',
            'test\win32\exit-reason.ps1'
        )
    },
    # A crash leaves a report a user can send (T1355): the filter, the report
    # text it writes, the dispatch that installs it on Windows, and the exit
    # ledger's filter, which sits on top of it and must hand the crash on.
    [pscustomobject]@{
        Name   = 'crash-report'
        Script = 'test\win32\crash-report.ps1'
        Stamp  = 'test\win32\crash-report.stamp.json'
        Covers = @(
            'src\crash\windows.zig',
            'src\crash\windows_report.zig',
            'src\crash\main.zig',
            'src\apprt\win32\exit_reason.zig',
            'test\win32\crash-report.ps1'
        )
    },
    # A crash report leaves the machine (T4090): `+crash-report --send`, the
    # upload client it drives, and the crash-dir iterator both halves read.
    [pscustomobject]@{
        Name   = 'crash-upload'
        Script = 'test\win32\crash-upload.ps1'
        Stamp  = 'test\win32\crash-upload.stamp.json'
        Covers = @(
            'src\crash\upload.zig',
            'src\crash\dir.zig',
            'src\cli\crash_report.zig',
            # T4103: the launch-time send - the shared one-report sender, the
            # send/ask/nothing policy, and the win32 thread + ask dialog.
            'src\crash\send.zig',
            'src\crash\auto_send.zig',
            'src\apprt\win32\crash_auto_send.zig',
            'test\win32\crash-upload.ps1'
        )
    },
    # A hang leaves a report too (T4104): the in-process freeze watchdog, the
    # episode rule it asks, and the hang half of the crash writer. The report
    # goes up through the same send, tagged report_kind=hang.
    [pscustomobject]@{
        Name   = 'crash-hang'
        Script = 'test\win32\crash-hang.ps1'
        Stamp  = 'test\win32\crash-hang.stamp.json'
        Covers = @(
            'src\apprt\win32\hang_watchdog.zig',
            'src\crash\hang_detect.zig',
            'src\crash\windows.zig',
            'src\crash\windows_report.zig',
            'src\crash\send.zig',
            'test\win32\crash-hang.ps1'
        )
    },
    # A startup failure is VISIBLE (T1177). The whole point of this code is a
    # dialog that appears when nothing else can, so an edit to any link in that
    # chain - the reporter, the dialog it builds on, the message text, or the
    # `main` that routes every startup error into it - has to re-answer "does
    # the failure still reach the user?". `App.zig` holds the no-window guard
    # that MINTS the error and is deliberately not listed: no guard in this
    # table covers it, because a file every task touches would leave this row
    # permanently due and therefore permanently ignored.
    [pscustomobject]@{
        Name   = 'startup-failure'
        Script = 'test\win32\startup-failure.ps1'
        Stamp  = 'test\win32\startup-failure.stamp.json'
        Covers = @(
            'src\apprt\win32\startup_error.zig',
            'src\apprt\win32\ConfirmDialog.zig',
            'src\apprt\win32\confirm_dialog_layout.zig',
            'src\apprt\win32\confirm_dialog_window.zig',
            'src\main_ghostty.zig',
            # T1251: which GL implementation is chosen decides WHICH of arms E
            # and F the user gets - an honest refusal or a working terminal on
            # the fallback - so an edit here has to re-answer both.
            'src\renderer\gl_loader.zig',
            'test\win32\startup-failure.ps1'
        )
    },
    # Surviving a lost graphics device (T1690). A driver reset or swap used to
    # take every window down with it; now the pane rebuilds its context and
    # its GPU resources in place. Nothing but a real rebuild observed through
    # the pane's pixels can say that still works: a compile cannot, and the
    # unit tests cover only the policy half. The window presenter rebuilds its
    # share group's context first (T2616), so its file is covered here too.
    [pscustomobject]@{
        Name   = 'gl-device-lost'
        Script = 'test\win32\gl-device-lost.ps1'
        Stamp  = 'test\win32\gl-device-lost.stamp.json'
        Covers = @(
            'src\apprt\win32\WindowPresenter.zig',
            'src\renderer\gl_robust.zig',
            'src\renderer\gl_trace.zig',
            'src\renderer\OpenGL.zig',
            'src\renderer\Thread.zig',
            'test\win32\gl-device-lost.ps1'
        )
    },
    # Presenting a pane through a composition swap chain (T2466). The chain is
    # built from four COM APIs and a WGL extension whose vtable slots only a
    # live run can check, and its fallback and rebuild paths only fire when
    # something fails; the harness forces both.
    [pscustomobject]@{
        Name   = 'comp-present'
        Script = 'test\win32\comp-present.ps1'
        Stamp  = 'test\win32\comp-present.stamp.json'
        Covers = @(
            'src\renderer\gl_comp_present.zig',
            'src\renderer\OpenGL.zig',
            # The overlay stacking ranks (T2771): section V.
            'src\renderer\comp_zstack.zig',
            'test\win32\comp-present.ps1'
        )
    },
    # The window presenter child (T2614, T2610 step 3b): its z-order, window
    # region and HTTRANSPARENT hit-through are only true of a live window.
    [pscustomobject]@{
        Name   = 'window-presenter'
        Script = 'test\win32\window-presenter.ps1'
        Stamp  = 'test\win32\window-presenter.stamp.json'
        Covers = @(
            'src\apprt\win32\WindowPresenter.zig',
            'src\renderer\gl_window_presenter.zig',
            'test\win32\window-presenter.ps1'
        )
    },
    # The window chrome's composition host (T2508): D3D11 + Direct2D +
    # DirectComposition vtable slots that only a live run checks, and a
    # rebuild-on-device-loss path that only fires when the harness forces it.
    [pscustomobject]@{
        Name   = 'comp-chrome'
        Script = 'test\win32\comp-chrome.ps1'
        Stamp  = 'test\win32\comp-chrome.stamp.json'
        Covers = @(
            'src\apprt\win32\chrome_comp.zig',
            'test\win32\comp-chrome.ps1'
        )
    },
    # The focus glow fading on the compositor (T2574): the glow layers' effect
    # group and opacity animation are vtable slots only a live run reaches,
    # and the declare-once / end-tick clock lives in the window.
    [pscustomobject]@{
        Name   = 'focus-glow-comp'
        Script = 'test\win32\focus-glow-comp.ps1'
        Stamp  = 'test\win32\focus-glow-comp.stamp.json'
        Covers = @(
            'src\apprt\win32\window_overlays.zig',
            'src\apprt\win32\chrome_comp.zig',
            'src\apprt\win32\PaneDesk.zig',
            'test\win32\focus-glow-comp.ps1',
            # T3482: the glow layers' sink (lightsSinkUpload, syncLightsApart) lives here.
            'src\apprt\win32\window_desk_paint.zig'
        )
    },
    # The in-app update (T1178). This is the one code path that REPLACES the
    # app on disk and quits the terminal to do it, and every failure mode is
    # invisible to a compiler: an asset matcher that picks the wrong release,
    # a content check that lets an HTML page reach msiexec, an applier that
    # forgets to relaunch. `App.zig` holds the balloon and the dialog and is
    # deliberately not listed, for the same reason the startup-failure row
    # leaves it out - a file every task touches would leave this row
    # permanently due and therefore permanently ignored.
    [pscustomobject]@{
        Name   = 'update-apply'
        Script = 'test\win32\update-apply.ps1'
        Stamp  = 'test\win32\update-apply.stamp.json'
        Covers = @(
            'src\apprt\win32\update_apply.zig',
            'src\apprt\win32\update_install.zig',
            'src\apprt\win32\update_check.zig',
            'src\apprt\win32\install_location.zig',
            'test\win32\update-apply.ps1',
            'test\win32\lib\ApplierSandbox.ps1'
        )
    },
    # Whether a title that keeps changing costs frames or sidebar rebuilds
    # (T1935). Claude Code animates its title in every pane; each change used
    # to present a full frame and rebuild every sidebar, and twenty panes of it
    # made typing lag everywhere. Nothing else measures either cost.
    [pscustomobject]@{
        Name   = 'title-churn-redraw'
        Script = 'test\win32\title-churn-redraw.ps1'
        Stamp  = 'test\win32\title-churn-redraw.stamp.json'
        Covers = @(
            'src\renderer\Thread.zig',
            'src\renderer\generic.zig',
            'src\apprt\win32\PaneSidebar.zig',
            # T4448: the reorder motion (row drag tween, held-row paint, drag capture, reorder and settle clocks) moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_reorder_motion.zig',
            # T4449: the window/group item drag (cross-tray relayout, placement, finish/cancel, the held-item paint every sidebar paint calls) moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_item_drag.zig',
            # T4450: the composition tree, motion (sheen) and list transitions every sidebar paint and list change run moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_list_motion.zig',
            # T4451: the collapse/expand column glide (snapshot, width animation, frames, paintColumn) every sidebar paint runs moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_column.zig',
            'src\apprt\win32\sidebar_paint_rows.zig',
            'src\apprt\win32\sidebar_paint_heads.zig',
            'src\apprt\win32\sidebar_paint_tiles.zig',
            'src\apprt\win32\sidebar_hover_tips.zig',
            'src\apprt\win32\sidebar_search_rename.zig',
            'src\apprt\win32\sidebar_menus.zig',
            'src\apprt\win32\sidebar_wndproc.zig',
            'src\apprt\win32\sidebar_lifecycle.zig',
            # T4447: drop geometry, row-drag start, fonts and the paint primitives (theme, fills, text, paint, paintFrame) moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_drop_paint.zig',
            # T4446: the entry and group builders, header icons, layout and scrolling moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_entries.zig',
            # T4445: place, refresh, the roster hashing and log lines, and the all-windows order moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_refresh.zig',
            'test\win32\title-churn-redraw.ps1'
        )
    },
    # Whether a focused pane whose cursor cannot blink stays silent (T2970).
    # The title-churn row above asks about output that changes no cell; this
    # one asks about the blink timer itself, which wakes a frame with no
    # output at all, and its positive control is a cursor that still blinks.
    [pscustomobject]@{
        Name   = 'cursor-blink-redraw'
        Script = 'test\win32\cursor-blink-redraw.ps1'
        Stamp  = 'test\win32\cursor-blink-redraw.stamp.json'
        Covers = @(
            'src\renderer\Thread.zig',
            'src\renderer\generic.zig',
            'src\renderer\cursor.zig',
            'test\win32\cursor-blink-redraw.ps1'
        )
    },
    # Whether a failed update SAYS anything (T1206). The update-apply row above
    # covers the same two files for a different question - did the applier get
    # to msiexec and back - and neither row can answer the other's. A change
    # that keeps the choreography and drops the dialog leaves update-apply
    # green and puts the user back where they started: a window that said
    # "configuring" and then vanished.
    [pscustomobject]@{
        Name   = 'update-failure-visible'
        Script = 'test\win32\update-failure-visible.ps1'
        Stamp  = 'test\win32\update-failure-visible.stamp.json'
        Covers = @(
            'src\apprt\win32\update_apply.zig',
            'src\apprt\win32\update_install.zig',
            'test\win32\update-failure-visible.ps1',
            'test\win32\lib\ApplierSandbox.ps1'
        )
    },
    # The installer's front door (T2197): Ghoztty-Setup.exe runs the MSI and
    # reports a refusal - the 2026-08-31 collision above all - in our own
    # dialog. It shares that dialog through an app-less stub (dialog_app.zig),
    # so a change to either is a change to what the setup exe can show.
    [pscustomobject]@{
        Name   = 'setup-front-door'
        Script = 'test\win32\setup-front-door.ps1'
        Stamp  = 'test\win32\setup-front-door.stamp.json'
        Covers = @(
            'src\apprt\win32\setup_main.zig',
            'src\apprt\win32\setup_result.zig',
            'src\apprt\win32\dialog_app.zig',
            'src\setup_main.zig',
            'src\build\GhosttySetup.zig',
            'dist\windows\ghoztty-setup.rc',
            'test\win32\setup-front-door.ps1'
        )
    },
    # Whether a staged update installs ITSELF, and only at a moment that
    # interrupts nobody (T1934). Neither row above asks: both start from a
    # click, and the defect was that nothing but a click ever reached msiexec -
    # six weeks of releases downloaded and none installed.
    [pscustomobject]@{
        Name   = 'update-auto-apply'
        Script = 'test\win32\update-auto-apply.ps1'
        Stamp  = 'test\win32\update-auto-apply.stamp.json'
        Covers = @(
            'src\apprt\win32\update_auto_apply.zig',
            'src\apprt\win32\update_install.zig',
            # The idle clock it reads (T4566): a keep-awake nudge is not a person.
            'src\apprt\win32\input_clock.zig',
            'src\apprt\win32\input_clock_sink.zig',
            'test\win32\update-auto-apply.ps1',
            'test\win32\lib\ApplierSandbox.ps1'
        )
    },
    # A config edit made OUTSIDE the app is obeyed by the running app (T4071),
    # `auto-update = off` above all: the watch on the loaded files and the
    # re-read before every automatic update step. App.zig is out for the usual
    # reason; the watch module and the registry its timer id lives in are in.
    [pscustomobject]@{
        Name   = 'config-live-reload'
        Script = 'test\win32\config-live-reload.ps1'
        Stamp  = 'test\win32\config-live-reload.stamp.json'
        Covers = @(
            'src\apprt\win32\config_watch.zig',
            'src\apprt\win32\viewer_watcher.zig',
            'test\win32\config-live-reload.ps1'
        )
    },
    # The release-channel check itself (T24, T1171): does the app find a newly
    # published win-v release, and does it stay quiet about one it has already
    # offered? Nothing tied this harness to the code under it, and it drifted
    # into a SETUP FAIL nobody saw - T1217 renamed the `+version` "off" reason
    # and the flavor probe went on demanding the old wording, so every run
    # after it stopped at scenario 4. `App.zig` is out for the usual reason
    # (a file every task touches leaves a row permanently due); the version
    # line is in, because that string IS what the probe reads.
    [pscustomobject]@{
        Name   = 'update-check'
        Script = 'test\win32\update-check.ps1'
        Stamp  = 'test\win32\update-check.stamp.json'
        Covers = @(
            'src\apprt\win32\update_check.zig',
            'src\apprt\win32\install_location.zig',
            'src\cli\version.zig',
            'test\win32\update-check.ps1'
        )
    },
    # The last inch of the update, which update-apply cannot reach: msiexec
    # SUCCEEDING (T1194). It installs a REAL published win-v release under a
    # throwaway product identity, lets the app find and stage the next one, and
    # runs the applier for real - so it is the only thing in the suite that can
    # say the version on disk actually moved, that a live session's holder
    # survived it, and that the sidelined image is gone after the next launch.
    # The identity rewriter is covered too: a package it half-rewrites installs
    # fine and then cannot be upgraded or removed, which is a failure with no
    # symptom until somebody tries.
    [pscustomobject]@{
        Name   = 'update-real-msi'
        Script = 'test\win32\update-real-msi.ps1'
        Stamp  = 'test\win32\update-real-msi.stamp.json'
        Covers = @(
            'src\apprt\win32\update_apply.zig',
            'src\apprt\win32\update_install.zig',
            'scripts\msi-test-identity.ps1',
            'dist\windows-installer\build-msi.sh',
            'test\win32\lib\ThrowawayProduct.ps1',
            'test\win32\lib\UserInstallSentinel.ps1',
            'test\win32\update-real-msi.ps1'
        )
    },
    # The JOIN the two harnesses either side of it each stub out (T1209): a real
    # msiexec install driven by the IN-APP updater over a terminal that is
    # RUNNING, closed the way the Restart Manager closes it, with a live session
    # behind it. update-apply stops at msiexec's verdict; update-real-msi kills
    # the app first and hands the applier a pid that has already exited;
    # install-restart sends the close messages with no installer behind them.
    # This one measures the close, the replace, the reopen and the surviving
    # session as one sequence, which is the only order a user ever sees them in.
    [pscustomobject]@{
        Name   = 'update-graceful'
        Script = 'test\win32\update-graceful.ps1'
        Stamp  = 'test\win32\update-graceful.stamp.json'
        Covers = @(
            'src\apprt\win32\update_apply.zig',
            'src\apprt\win32\update_install.zig',
            'src\apprt\win32\install_prepare.zig',
            'scripts\msi-test-identity.ps1',
            'dist\windows-installer\build-msi.sh',
            'test\win32\lib\ThrowawayProduct.ps1',
            'test\win32\lib\UserInstallSentinel.ps1',
            'test\win32\update-graceful.ps1'
        )
    },
    # The user's 2026-12-04 report (T4101): after an update every session came
    # back except the main Claude one. A real update between two DIFFERENT
    # published releases, over four sessions - two shells and two full-screen
    # node programs (one typed at a prompt, one the pane's command) in the
    # last-focused window - asserting every holder, every node pid, every
    # per-pane restore verdict and every program's input, before and after the
    # agent hands itself off to the new build.
    [pscustomobject]@{
        Name   = 'update-sessions-survive'
        Script = 'test\win32\update-sessions-survive.ps1'
        Stamp  = 'test\win32\update-sessions-survive.stamp.json'
        Covers = @(
            'src\apprt\win32\update_apply.zig',
            'src\apprt\win32\update_install.zig',
            'src\apprt\win32\install_prepare.zig',
            'src\apprt\win32\restore_pane_verdict.zig',
            'src\remote\agent\holder_adopt.zig',
            'src\remote\agent\handoff.zig',
            'scripts\msi-test-identity.ps1',
            'test\win32\lib\ThrowawayProduct.ps1',
            'test\win32\lib\UserInstallSentinel.ps1',
            'test\win32\update-sessions-survive.ps1'
        )
    },
    # The same sessions through the OTHER installer path (T4110): a
    # double-clicked MSI / winget runs msiexec /quiet over the live agent and
    # holders, and the only thing between them and the Restart Manager is the
    # package's PrepareInstallDir step. The default run above never reaches it
    # (the in-app applier has already moved the agent aside), so without this
    # row an install_prepare.zig edit would be re-stamped green by a run that
    # never exercised it.
    [pscustomobject]@{
        Name    = 'update-sessions-survive-msiexec'
        Script  = 'test\win32\update-sessions-survive.ps1'
        RunArgs = '-Apply Msiexec'
        Stamp   = 'test\win32\update-sessions-survive-msiexec.stamp.json'
        Covers  = @(
            'src\apprt\win32\install_prepare.zig',
            'src\apprt\win32\restore_pane_verdict.zig',
            'src\remote\agent\holder_adopt.zig',
            'src\remote\agent\handoff.zig',
            'scripts\msi-test-identity.ps1',
            'test\win32\lib\ThrowawayProduct.ps1',
            'test\win32\lib\UserInstallSentinel.ps1',
            'test\win32\update-sessions-survive.ps1'
        )
    },
    # The proof that a real-msiexec harness never reached the user's installed
    # Ghoztty (T3394): the package pre-flight, the install snapshot and the
    # installer-event filter, each measured against a state it must catch -
    # including the 2026-11-22 shape (the agent renamed aside, file count
    # unchanged) that the old file-count check read as clean.
    [pscustomobject]@{
        Name   = 'user-install-sentinel'
        Script = 'test\win32\user-install-sentinel.ps1'
        Stamp  = 'test\win32\user-install-sentinel.stamp.json'
        Covers = @(
            'test\win32\lib\UserInstallSentinel.ps1',
            'test\win32\lib\ThrowawayProduct.ps1',
            'test\win32\update-real-msi.ps1',
            'test\win32\update-graceful.ps1',
            'test\win32\user-install-sentinel.ps1'
        )
    },
    # The update download's own REPORT (T1195): does a consented download show
    # progress a user can watch, is a stall named as a stall rather than left
    # looking like a slow link, and does the unprompted background pre-download
    # stay silent? The panel paints on a background desktop where no pixel can
    # be read, so the harness's oracle is the sentence the panel logs - which
    # is why `UpdateProgress.zig` is in this row and not just the model.
    [pscustomobject]@{
        Name   = 'update-progress'
        Script = 'test\win32\update-progress.ps1'
        Stamp  = 'test\win32\update-progress.stamp.json'
        Covers = @(
            'src\apprt\win32\update_progress.zig',
            'src\apprt\win32\UpdateProgress.zig',
            'src\apprt\win32\update_install.zig',
            'test\win32\update-progress.ps1'
        )
    },
    # The CONSENT step of the update (T1242): the balloon click, the "Install
    # and Restart" / "Later" dialog, and the arm that only "Install and
    # Restart" may reach. update-apply starts after the click and
    # update-progress clicks through on the `check` path only, so neither says
    # anything if "Later" started installing or the staged path stopped arming.
    # `ConfirmDialog.zig` is in because its button ids ARE the answer.
    [pscustomobject]@{
        Name   = 'update-consent'
        Script = 'test\win32\update-consent.ps1'
        Stamp  = 'test\win32\update-consent.stamp.json'
        Covers = @(
            'src\apprt\win32\update_install.zig',
            'src\apprt\win32\tray_notify.zig',
            'src\apprt\win32\ConfirmDialog.zig',
            'src\apprt\win32\confirm_dialog_layout.zig',
            'src\apprt\win32\confirm_dialog_window.zig',
            'test\win32\update-consent.ps1',
            'test\win32\lib\ApplierSandbox.ps1'
        )
    },
    # Every Update click ends in a visible outcome (T4415): the confirm opens
    # on a shown window - never centered on a minimized first window, off
    # screen - a second click raises no second modal, and each click logs one
    # `update-click:` line. `update_click.zig` is the owner rule and the
    # outcome set; `app_update_check.zig` is the click handler.
    [pscustomobject]@{
        Name   = 'update-click'
        Script = 'test\win32\update-click.ps1'
        Stamp  = 'test\win32\update-click.stamp.json'
        Covers = @(
            'src\apprt\win32\update_click.zig',
            'src\apprt\win32\app_update_check.zig',
            'src\apprt\win32\confirm_dialog_window.zig',
            'test\win32\update-click.ps1'
        )
    },
    [pscustomobject]@{
        Name   = 'update-arm-failure'
        Script = 'test\win32\update-arm-failure.ps1'
        Stamp  = 'test\win32\update-arm-failure.stamp.json'
        Covers = @(
            'src\apprt\win32\update_install.zig',
            'src\apprt\win32\update_apply.zig',
            'src\apprt\win32\update_badge.zig',
            'src\apprt\win32\ConfirmDialog.zig',
            'src\apprt\win32\confirm_dialog_layout.zig',
            'src\apprt\win32\confirm_dialog_window.zig',
            'test\win32\update-arm-failure.ps1',
            'test\win32\lib\ApplierSandbox.ps1'
        )
    },
    [pscustomobject]@{
        # T3393: a copy that is not the installed product never arms msiexec.
        Name   = 'update-target-guard'
        Script = 'test\win32\update-target-guard.ps1'
        Stamp  = 'test\win32\update-target-guard.stamp.json'
        Covers = @(
            'src\apprt\win32\update_install.zig',
            'src\apprt\win32\update_target.zig',
            'src\apprt\win32\update_target_msi.zig',
            'src\apprt\win32\update_apply.zig',
            'test\win32\update-target-guard.ps1',
            'test\win32\lib\ApplierSandbox.ps1'
        )
    },
    [pscustomobject]@{
        Name   = 'website-windows-links'
        Script = 'test\win32\website-windows-download.ps1'
        Stamp  = 'test\win32\website-windows-links.stamp.json'
        Covers = @(
            'dist\website\publish-windows-links.sh',
            'dist\website\update-windows-links.py',
            'dist\website\publish-appcast.sh',
            'dist\website\update-appcast.py',
            'test\win32\website-windows-download.ps1'
        )
    },
    # Single-instance launch (T1022): the only harness that proves a second
    # launch of one build JOINS the app already running while a second LINEAGE
    # still starts its own. Both arms need two real GUI launches racing for one
    # endpoint, which no unit lane can stage, and the whole behavior lives in
    # `App.init`'s bind -> AlreadyRunning -> forward path. It is not in the
    # P1-P3 floor, so without this row an edit to the endpoint derivation or to
    # the handoff could silently turn every launch into a second app again.
    [pscustomobject]@{
        Name   = 'single-instance-join'
        Script = 'test\win32\single-instance-join.ps1'
        Stamp  = 'test\win32\single-instance-join.stamp.json'
        Covers = @(
            'test\win32\single-instance-join.ps1',
            'src\os\ipc_handoff.zig',
            'src\apprt\win32\IpcServer.zig'
        )
    },
    # Release version-drift detection (T579): the checker and its CI wiring
    # only ever matter around a release, which is exactly when nobody on this
    # box is watching -- the same argument as release-artifacts above. Its
    # harness overlaps fork-ci.yml with that row on purpose: section B here
    # asserts the release-parity job's wiring, which release-artifacts.ps1
    # does not look at.
    [pscustomobject]@{
        Name   = 'release-parity'
        Script = 'test\win32\release-parity.ps1'
        Stamp  = 'test\win32\release-parity.stamp.json'
        Covers = @(
            'scripts\check-release-parity.ps1',
            '.github\workflows\fork-ci.yml',
            'test\win32\release-parity.ps1'
        )
    },
    # The second-opinion scanner check (T1312): a checker that has only ever
    # been observed saying "clean" is indistinguishable from one that cannot say
    # anything else, and this one is not in the P1-P3 floor -- it is an offline
    # canned-response harness that nothing else would ever run. Its covered set
    # includes daily-publish.ps1 because section G asserts the readback still
    # calls it, which is the wiring that makes the question get asked at all.
    [pscustomobject]@{
        Name   = 'verify-release-clean'
        Script = 'test\win32\verify-release-clean.ps1'
        Stamp  = 'test\win32\verify-release-clean.stamp.json'
        Covers = @(
            'scripts\verify-release-clean.ps1',
            'scripts\daily-publish.ps1',
            'test\win32\verify-release-clean.ps1'
        )
    },
    # The release asset readback (T1076): the one check that reads what GitHub
    # is SERVING rather than what was built or copied locally. Offline harness,
    # not in the P1-P3 floor, and every verdict in it is constructed - so an
    # edit that blinds one check would otherwise go unnoticed until a broken
    # download reached somebody. daily-publish.ps1 is covered because section D
    # asserts the readback still calls it.
    [pscustomobject]@{
        Name   = 'verify-release-assets'
        Script = 'test\win32\verify-release-assets.ps1'
        Stamp  = 'test\win32\verify-release-assets.stamp.json'
        Covers = @(
            'scripts\verify-release-assets.ps1',
            'scripts\delivery-manifest.ps1',
            'scripts\daily-publish.ps1',
            'test\win32\verify-release-assets.ps1'
        )
    },
    # The false-positive submission packet (T1313): a report to Microsoft
    # corrects the BYTES it names, and this project publishes new bytes several
    # times a day -- so the packet is generated from the current release rather
    # than typed once. Its harness is offline and not in the P1-P3 floor, and
    # its covered set includes verify-release-clean.ps1 because the packet gets
    # its hashes from there: if that script's idea of "the files" changes, the
    # packet's does too and nothing else would notice.
    [pscustomobject]@{
        Name   = 'false-positive-report'
        Script = 'test\win32\false-positive-report.ps1'
        Stamp  = 'test\win32\false-positive-report.stamp.json'
        Covers = @(
            'scripts\report-false-positive.ps1',
            'scripts\verify-release-clean.ps1',
            'test\win32\false-positive-report.ps1'
        )
    },
    # `--when-idle`'s busy detection (T46 motion, T517 --busy-marker): a broken
    # idle poll only ever fails inside a detached automation send — the loop
    # types into a mid-turn session and the damage reads as "the agent ignored
    # the prompt", never as a send_keys bug — and ipc-when-idle.ps1 is not in
    # the P1-P3 floor, so nothing else ties a send_keys.zig edit to a run of it.
    [pscustomobject]@{
        Name   = 'when-idle'
        Script = 'test\win32\ipc-when-idle.ps1'
        Stamp  = 'test\win32\ipc-when-idle.stamp.json'
        Covers = @(
            'src\cli\send_keys.zig',
            'test\win32\ipc-when-idle.ps1'
        )
    },
    # The sharing uplink (T546) only ever runs when a machine is marked shared,
    # so a regression in the raise/park/reconcile path is invisible to the
    # P1-P3 floor and to every local-agent test - nothing else ties an edit of
    # the uplink graft (main.zig), its config module, or the loop/creds
    # machinery it drives to a run of the harness that dials a real listener.
    [pscustomobject]@{
        Name   = 'agent-sharing-uplink'
        Script = 'test\win32\agent-sharing-uplink.ps1'
        Stamp  = 'test\win32\agent-sharing-uplink.stamp.json'
        Covers = @(
            'src\remote\agent\sharing.zig',
            'src\remote\agent\main.zig',
            'src\remote\agent\relay_creds.zig',
            'src\remote\agent\link_control.zig',
            # The revocation veto on that same reconciler (T1427): an armed
            # pending revocation must park the uplink and be completed by the
            # AGENT, with no app running. Section 5 is the only place on the
            # box that observes either half, and both are edits to the two
            # files above plus this one.
            'src\remote\agent\revoke_watch.zig',
            'src\remote\relay_revoke_pending.zig',
            'test\win32\agent-sharing-uplink.ps1'
        )
    },
    # The PAYLOAD half of the same uplink (T887). agent-sharing-uplink proves
    # the machine dials the relay; this one proves what arrives down that dial
    # becomes a session in the SAME store the local pipe serves. It is the only
    # thing on the box that exercises serveControl's open command, RelayWorker's
    # data dial, and serveOne over a relay transport - so an edit to any of them
    # that keeps the DIAL green can still break the one-store claim, which is
    # the whole point of the consolidated agent.
    [pscustomobject]@{
        Name   = 'agent-relay-session'
        Script = 'test\win32\agent-relay-session-e2e.ps1'
        Stamp  = 'test\win32\agent-relay-session-e2e.stamp.json'
        Covers = @(
            'src\remote\agent\main.zig',
            'src\remote\agent\server.zig',
            'src\remote\agent\server_io.zig',
            'src\remote\agent\server_open_attach.zig',
            'src\remote\agent\server_session_verbs.zig',
            'src\remote\agent\server_roster.zig',
            'src\remote\agent\server_relaunch.zig',
            'src\remote\agent\server_pumps.zig',
            'src\remote\agent\server_viewer_proc.zig',
            'src\remote\agent\session.zig',
            'src\remote\agent\link_control.zig',
            'src\remote\ws_client.zig',
            'src\cli\sessions.zig',
            # The CLIENT half of the same wire (T1307). `+sessions` reads the
            # roster through connection.zig, which frames it with protocol.zig,
            # so this run is the end-to-end proof that a relay-opened session
            # is decoded by the client the app uses. T403's whole diff was
            # these two files and left no relay harness due.
            'src\remote\connection.zig',
            'src\remote\connection_link.zig',
            'src\remote\connection_types.zig',
            'src\remote\connection_push.zig',
            'src\remote\connection_requests.zig',
            'src\remote\connection_attach.zig',
            'src\remote\connection_panes.zig',
            'src\remote\connection_rpc.zig',
            'src\remote\connection_io.zig',
            'src\remote\protocol.zig',
            # Section 7 (T1430): the revocation park in `--relay` daemon mode,
            # where the watcher owns the RESUME as well as the park. That
            # branch is exercised nowhere else on the box.
            'src\remote\agent\revoke_watch.zig',
            'src\remote\relay_revoke_pending.zig',
            'test\win32\lib\FakeAgentRelay.ps1',
            'test\win32\agent-relay-session-e2e.ps1'
        )
    },
    # The reconnect ladder ON THE RELAY PATH (T1276). The pure policy is unit
    # tested and the ladder's driver has an on-box script for the TCP case
    # (remote-reconnect-fresh), so what nothing else covered is the path a
    # user's second machine actually uses: the credential a relay re-dial
    # carries, and the difference between "the machine is unreachable" (climb)
    # and "the bearer was rejected" (terminal). The defect this closes lived
    # entirely in that gap and every other harness stayed green through it.
    [pscustomobject]@{
        Name   = 'remote-reconnect-relay'
        Script = 'test\win32\remote-reconnect-relay.ps1'
        Stamp  = 'test\win32\remote-reconnect-relay.stamp.json'
        Covers = @(
            'src\apprt\win32\RemoteReconnect.zig',
            'src\apprt\win32\remote_reconnect.zig',
            'src\remote\relay_dial.zig',
            'test\win32\lib\FakeRelay.ps1',
            'test\win32\remote-reconnect-relay.ps1'
        )
    },
    # A dialed pane's directory follows the user's `cd` (T1741, proving T1583).
    # The only on-box run of the agent's META{cwd} push for a shell that reports
    # no OSC 7: the ring hand-off, the pane-side apply, and the shell's OS cwd
    # read. Its restore half (the recorded value spent by a Reconnect swap) is
    # arm C6/D2 of remote-reconnect-fresh.ps1.
    [pscustomobject]@{
        Name   = 'remote-cwd-follow'
        Script = 'test\win32\remote-cwd-follow.ps1'
        Stamp  = 'test\win32\remote-cwd-follow.stamp.json'
        Covers = @(
            'src\remote\inbound_ring.zig',
            'src\termio\Remote.zig',
            'src\os\process_cwd.zig',
            'test\win32\remote-cwd-follow.ps1'
        )
    },
    # The relay window end to end against a REAL relay and a REAL agent (T368),
    # where remote-reconnect-relay above drives a fake one. It is the only thing
    # that kills and RESTARTS the agent under a live remote window, so it owns
    # two claims nothing else can make: the ladder settles on a definite verdict
    # rather than spinning, and the transports it dialed on the way are freed at
    # +close instead of accumulating threads. Until T368 the script had no row
    # at all, so an edit to the ladder or the dial was tied to nothing.
    [pscustomobject]@{
        Name   = 'ipc-relay'
        Script = 'test\win32\ipc-relay.ps1'
        Stamp  = 'test\win32\ipc-relay.stamp.json'
        Covers = @(
            'src\apprt\win32\RemoteReconnect.zig',
            'src\apprt\win32\remote_reconnect.zig',
            'src\remote\relay_dial.zig',
            'src\apprt\ipc\list.zig',
            'test\win32\ipc-relay.ps1'
        )
    },
    # Standalone-install adoption (T549) only fires on a box that still has
    # the old agent MSI, so the whole flow - idle-stop, the deny-terminate
    # shield around the uninstall, the Run-key repair - is invisible to the
    # P1-P3 floor; nothing else ties an adopt.zig edit to the harness that
    # proves the shield still refuses a mid-uninstall kill.
    [pscustomobject]@{
        Name   = 'agent-adopt'
        Script = 'test\win32\agent-adopt.ps1'
        Stamp  = 'test\win32\agent-adopt.stamp.json'
        Covers = @(
            'src\remote\agent\adopt.zig',
            'test\win32\agent-adopt.ps1'
        )
    },
    # The share-this-machine toggle (T547) only ever acts when a user flips it,
    # so its enrollment worker and file plumbing are invisible to the P1-P3
    # floor - nothing else ties an edit of the toggle's async module to a run
    # of the harness that drives the checkbox against a fake relay.
    [pscustomobject]@{
        Name   = 'share-machine'
        Script = 'test\win32\share-machine.ps1'
        Stamp  = 'test\win32\share-machine.stamp.json'
        Covers = @(
            'src\apprt\win32\ShareMachineRow.zig',
            'test\win32\share-machine.ps1'
        )
    },
    # The divergence inventory (T516) is upstream-pull planning's input: a set
    # computation that drifts wrong sends a future merge hunting conflicts in
    # the wrong files, and nothing in the P1-P3 floor runs its harness.
    [pscustomobject]@{
        Name   = 'divergence-inventory'
        Script = 'test\win32\divergence-inventory.ps1'
        Stamp  = 'test\win32\divergence-inventory.stamp.json'
        Covers = @(
            'scripts\divergence-inventory.ps1',
            'test\win32\divergence-inventory.ps1'
        )
    },
    # The claim's shell-picker report (T1823). It reports and never refuses, so
    # a regression in it is silent by construction - the one place that says a
    # turn left an "open with" picker over the user's screen just stops saying.
    [pscustomobject]@{
        Name   = 'focus-pull-scan'
        Script = 'test\win32\focus-pull-scan.ps1'
        Stamp  = 'test\win32\focus-pull-scan.stamp.json'
        Covers = @(
            'scripts\focus-pull-scan.ps1',
            'test\win32\focus-pull-scan.ps1'
        )
    },
    # T4511: the film aligner that lines a night film's frames up against the
    # resize trace. A regression reads a drag's steps from an earlier drag in
    # the same trace and hides the signature the film exists to find.
    [pscustomobject]@{
        Name   = 'resize-film-align'
        Script = 'test\win32\resize-film-align.ps1'
        Stamp  = 'test\win32\resize-film-align.stamp.json'
        Covers = @(
            'scripts\resize-film-align.ps1',
            # its -ScoreOnly scorer: sections C and D drive it on constructed films
            'scripts\resize-sync-onscreen.ps1',
            'test\win32\resize-film-align.ps1'
        )
    },
    # T4374: the process census that tells a healthy set of Ghoztty processes
    # from a pile-up. It reports and never stops anything, so a regression in
    # its rules reads as CLEAN on a leaking box.
    [pscustomobject]@{
        Name   = 'process-census'
        Script = 'test\win32\process-census.ps1'
        Stamp  = 'test\win32\process-census.stamp.json'
        Covers = @(
            'scripts\process-census.ps1',
            'test\win32\process-census.ps1'
        )
    },
    # T1561: the shared reader of pane ids out of +list --json. The shape it
    # walks (a `splits` tree, not a `panes` array) is what float-on-top.ps1 got
    # wrong for months without a single red row, so the reader is pinned by
    # constructed answers and a scan for the old idiom coming back.
    [pscustomobject]@{
        Name   = 'list-tree'
        Script = 'test\win32\list-tree.ps1'
        Stamp  = 'test\win32\list-tree.stamp.json'
        Covers = @(
            'test\win32\lib\ListTree.ps1',
            'test\win32\list-tree.ps1',
            'test\win32\float-on-top.ps1',
            # T1641: the pane -> window wiring it pins.
            'test\win32\viewer-diff.ps1',
            'test\win32\lib\TestDesktop.ps1'
        )
    },
    # T1996: a script run by hand from lane B's checkout must not grade lane A's
    # build. The guard is a refusal that only fires outside the literal
    # checkout, so lane A never sees it work - this row is the only thing that
    # does.
    [pscustomobject]@{
        Name   = 'checkout-guard'
        Script = 'test\win32\checkout-guard.ps1'
        Stamp  = 'test\win32\checkout-guard.stamp.json'
        Covers = @(
            'test\win32\lib\CheckoutGuard.ps1',
            'test\win32\lib\BuildMode.ps1',
            'test\win32\lib\TestScore.ps1',
            'scripts\suite-run.ps1',
            'scripts\guard-due.ps1',
            'test\win32\checkout-guard.ps1'
        )
    },
    # T1901: the gate in front of the PowerShell tool that keeps a .sh launch
    # (the banner hook line) from popping that same picker in the first place.
    # The scan above only reports a picker after the fact; this is the refusal.
    [pscustomobject]@{
        Name   = 'deny-sh-from-powershell'
        Script = 'test\win32\deny-sh-from-powershell.ps1'
        Stamp  = 'test\win32\deny-sh-from-powershell.stamp.json'
        Covers = @(
            'scripts\hooks\deny-sh-from-powershell.ps1',
            '.claude\settings.json',
            'test\win32\deny-sh-from-powershell.ps1'
        )
    },
    # T2393: the gate that refuses a git autostash (which parks work on the
    # stash every worktree shares), and the guard's `sync` it points at.
    [pscustomobject]@{
        Name   = 'deny-git-autostash'
        Script = 'test\win32\deny-git-autostash.ps1'
        Stamp  = 'test\win32\deny-git-autostash.stamp.json'
        Covers = @(
            'scripts\hooks\deny-git-autostash.ps1',
            'scripts\git-commit-guard.ps1',
            '.claude\settings.json',
            'test\win32\deny-git-autostash.ps1'
        )
    },
    # T1263: the gate in front of Edit/Write that refuses a tool call whose
    # arguments decoded a single backslash into a control byte - the writer of
    # every file control-char-scan has ever found damaged.
    [pscustomobject]@{
        Name   = 'deny-escape-damage'
        Script = 'test\win32\deny-escape-damage.ps1'
        Stamp  = 'test\win32\deny-escape-damage.stamp.json'
        Covers = @(
            'scripts\hooks\deny-escape-damage.ps1',
            'scripts\lib\EscapeDamage.ps1',
            '.claude\settings.json',
            'test\win32\deny-escape-damage.ps1'
        )
    },
    # The dashboard keep-alive launcher runs //B every 5 minutes and reports
    # nothing, so a clone path committed back into it (T1199) would start the
    # wrong checkout's dashboard - or none - in silence.
    [pscustomobject]@{
        Name   = 'dashboard-keepalive'
        Script = 'test\win32\dashboard-keepalive.ps1'
        Stamp  = 'test\win32\dashboard-keepalive.stamp.json'
        Covers = @(
            'scripts\dashboard-keepalive.vbs',
            'scripts\task-dashboard.ps1',
            'test\win32\dashboard-keepalive.ps1'
        )
    },
    # The vendored agent assets (T866) rot silently: main edits its copy of a
    # skill or hook script and nothing here goes red until someone re-runs the
    # drift compare, and a banner-script or +json edit that breaks the jq-free
    # flow only ever fails inside an agent's hook, where stderr is discarded.
    [pscustomobject]@{
        Name   = 'hook-json'
        Script = 'test\win32\hook-json.ps1'
        Stamp  = 'test\win32\hook-json.stamp.json'
        # T2001 (was T1988, folded in): red on the upstream hook mirror's drift from origin/main.
        KnownBlockedBy = 'T2001'
        Covers = @(
            'src\cli\json.zig',
            'src\apprt\win32\GhosttyAssets.zig',
            'src\apprt\win32\assets\ghoztty\hooks\*.sh',
            'src\apprt\win32\assets\ghoztty\skills\*\*.md',
            'src\apprt\win32\assets\ghoztty\upstream\hooks\*.sh',
            'src\apprt\win32\assets\ghoztty\upstream\skills\*\*.md',
            'macos\Resources\Ghoztty\skills\*\*.md',
            'test\win32\hook-json.ps1'
        )
        # And the OTHER side of the drift compare (T1325). Section A asserts the
        # mirror is byte-identical to tip-of-main, a question whose answer moves
        # when main moves and never when our tree does - so without these the
        # guard could only ever go red by accident. It did exactly that: main
        # rewrote both SKILL.md files on 2026-09-02, the mirror was stale from
        # that moment, and the check stayed quiet until an unrelated edit to a
        # covered file happened to reopen it two days later.
        Upstream = @(
            'macos/Resources/Ghoztty/hooks/ghoztty-banner.sh',
            'macos/Resources/Ghoztty/hooks/ghoztty-activity-state.sh',
            # The whole directory as one tree id (T2318): since main 71da9a680
            # the skill is SKILL.md plus reference files, and a file main adds
            # there moves the tree id although no list here names it.
            'macos/Resources/Ghoztty/skills/ghoztty'
        )
    },
    # The forgotten-session notification (T534): its policy only ever acts a
    # DAY after a session is orphaned, so a regression is invisible to every
    # interactive use of the tree, and its harness is not in the P1-P3 floor.
    [pscustomobject]@{
        Name   = 'orphan-notify'
        Script = 'test\win32\orphan-notify.ps1'
        Stamp  = 'test\win32\orphan-notify.stamp.json'
        Covers = @(
            'src\apprt\win32\orphan_notify.zig',
            'src\apprt\win32\tray_notify.zig',
            'test\win32\orphan-notify.ps1',
            'test\win32\lib\ChooserCursor.ps1'
        )
    },
    # What a plain-shell session is RUNNING, in the roster (T545). The sampler
    # behind it ticks every ~10s and its only other reader is a restart notice,
    # so a regression here is invisible to every interactive use of the tree —
    # `+sessions` simply goes back to saying nothing, which is also what it said
    # before the feature existed.
    [pscustomobject]@{
        Name   = 'sessions-running-cmd'
        Script = 'test\win32\sessions-running-cmd.ps1'
        Stamp  = 'test\win32\sessions-running-cmd.stamp.json'
        Covers = @(
            'src\cli\sessions.zig',
            'src\remote\agent\pty_child.zig',
            'src\remote\agent\pty_holder_child.zig',
            # T552 added arm D, the pane<->session round trip, so the harness now
            # also covers the path that carries `pane_id` from the OPEN's env to
            # the roster row: the agent records it, the wire type declares it and
            # the client dupes it. An edit anywhere along that chain makes this
            # script due, which is the point - the two directions of the join are
            # answered by two different servers and only this run compares them.
            'src\remote\agent\server.zig',
            'src\remote\agent\server_io.zig',
            'src\remote\agent\server_open_attach.zig',
            'src\remote\agent\server_session_verbs.zig',
            'src\remote\agent\server_roster.zig',
            'src\remote\agent\server_relaunch.zig',
            'src\remote\agent\server_pumps.zig',
            'src\remote\agent\server_viewer_proc.zig',
            'src\remote\protocol.zig',
            'src\remote\connection.zig',
            'src\remote\connection_link.zig',
            'src\remote\connection_types.zig',
            'src\remote\connection_push.zig',
            'src\remote\connection_requests.zig',
            'src\remote\connection_attach.zig',
            'src\remote\connection_panes.zig',
            'src\remote\connection_rpc.zig',
            'src\remote\connection_io.zig',
            'test\win32\sessions-running-cmd.ps1'
        )
    },
    # The activity-state machine (T605): main's own oracle run verbatim under
    # Git Bash against the live win32 hook asset, plus the native-pid arms the
    # oracle cannot see. A hook-script edit that breaks a transition only ever
    # fails inside an agent's hook, where stderr is discarded, and the vendored
    # oracle mirror rots exactly like the T866 asset mirrors.
    [pscustomobject]@{
        Name   = 'activity-state'
        Script = 'test\win32\activity-state.ps1'
        Stamp  = 'test\win32\activity-state.stamp.json'
        Covers = @(
            'src\apprt\win32\assets\ghoztty\hooks\ghoztty-activity-state.sh',
            'test\win32\lib\upstream\test-activity-state.sh',
            'test\win32\activity-state.ps1'
        )
    },
    # The Activity Monitor PANEL (T989), which is a different subject from the
    # activity-state hook above: a window with a text field, a live table and
    # two destructive actions, and the only harness that drives any of it.
    # T989 was a panic reachable by typing into that field, found by accident
    # while measuring something else - the class of defect the floor lanes
    # cannot see, since the panel's own logic only runs behind an HWND.
    # Deliberately narrow: the panel's pure modules (layout, rows, cards, the
    # gauge) carry their own unit tests in the win32 lane, and covering them
    # here would fire this gate on edits the script cannot fail on.
    #
    # The two IMPURE modules T299 split out of ActivityMonitor.zig are here
    # (T1040): `activity_input.zig` is the filter field, the focus ring and the
    # row keys that sections D, D2, L and O drive, and `activity_procs.zig` is
    # Kill and New Process, which H, I, M and O drive. Until T1040 the row named
    # only the file they had left, so an edit to either made nothing due.
    [pscustomobject]@{
        Name   = 'activity-monitor'
        Script = 'test\win32\activity-monitor.ps1'
        Stamp  = 'test\win32\activity-monitor.stamp.json'
        Covers = @(
            'src\apprt\win32\ActivityMonitor.zig',
            'src\apprt\win32\activity_input.zig',
            'src\apprt\win32\activity_procs.zig',
            # T1373: sections B2 and J score every tint through it.
            'test\win32\lib\PixelScan.ps1',
            'test\win32\activity-monitor.ps1'
        )
    },
    # The menu bar (T987): menu-bar.ps1 carries a full model of every submenu,
    # row and separator, and nothing tied that model to the tables it mirrors -
    # so T871's rename of one Help row left the harness one assertion red for
    # months, which is how a red suite becomes background noise. Covers the two
    # tables the model IS (menu_bar.zig's node tree, commands.zig's titles) and
    # the harness itself; the rest of the win32 chrome is out of scope, since a
    # gate that fires on every chrome edit is the noise T783 warns about.
    [pscustomobject]@{
        Name   = 'menu-bar'
        Script = 'test\win32\menu-bar.ps1'
        Stamp  = 'test\win32\menu-bar.stamp.json'
        Covers = @(
            'src\apprt\win32\chrome_comp.zig',
            'src\apprt\win32\menu_bar.zig',
            'src\apprt\win32\commands.zig',
            'test\win32\menu-bar.ps1',
            # T3490: openMenuBar, buildMenuNodes, menuBarState and performMenuCommand.
            'src\apprt\win32\window_tab_bar_input.zig'
        )
    },
    # Who owns the F10 key (T575): the menu claims it, unless the user has bound
    # it. The rule itself is a pure predicate with unit tests; what this harness
    # measures is the half that only a real app can answer - that a bound F10
    # dispatches AND that an unbound one still opens the menu. Covers the
    # predicate, the one call site that consults it, and the harness.
    [pscustomobject]@{
        Name   = 'menu-f10-binding'
        Script = 'test\win32\menu-f10-binding.ps1'
        Stamp  = 'test\win32\menu-f10-binding.stamp.json'
        Covers = @(
            'src\apprt\win32\menu_activation.zig',
            'test\win32\menu-f10-binding.ps1',
            # T3490: F10 and a lone Alt open the menu through openMenuBar.
            'src\apprt\win32\window_tab_bar_input.zig'
        )
    },
    # Real chords into a real surface (T1599): the rename dialog, ctrl+k's
    # clear, and injected character input. It had no row at all, which is how
    # its T47 section sat red over a clear that was working - nobody had run it
    # since the fill's marker started landing on the one line the at-prompt
    # scroll heuristic keeps. Covers the surface that receives the keys, the
    # dialog the chord opens, and the core clear the chord asks for.
    # src\apprt\win32\App.zig is deliberately NOT covered: it is edited most
    # turns for reasons that have nothing to do with key delivery, and a row
    # that is due every day costs a 3-minute GUI run every day and gets
    # ignored - the same call made for floor-lane.ps1 below.
    [pscustomobject]@{
        Name   = 'kb-actions'
        Script = 'test\win32\kb-actions.ps1'
        Stamp  = 'test\win32\kb-actions.stamp.json'
        Covers = @(
            'src\apprt\win32\Surface.zig',
            'src\apprt\win32\RenameDialog.zig',
            'src\termio\Termio.zig',
            'test\win32\kb-actions.ps1',
            # T3491: T50's ctrl+shift+r reaches the dialog through promptRenameWindow.
            'src\apprt\win32\window_tips_rename.zig'
        )
    },
    # The Windows ctrl-mirror defaults (T1600, the rest of T1599's gap):
    # ctrl+t/1/9/f4/d/shift+d/w/shift+p/c/v/n driven as real chords, asserted by
    # tab, leaf and window counts, the palette and the clipboard. The table it
    # proves lives in the shared Config.zig (Keybinds.init's windows block) and
    # resolves through input\Binding.zig, and keybinds-t01.ps1 is the only
    # harness that presses those chords, so it had no row and an edit to the
    # table made nothing due. Config.zig is edited every couple of days, and an
    # upstream pull lands there too - which is exactly when the defaults move.
    # Surface.zig (key delivery) is already kb-actions' row; Window.zig and
    # App.zig are left out for the reason kb-actions gives.
    [pscustomobject]@{
        Name   = 'keybinds-t01'
        Script = 'test\win32\keybinds-t01.ps1'
        Stamp  = 'test\win32\keybinds-t01.stamp.json'
        Covers = @(
            'src\config\Config.zig',
            'src\input\Binding.zig',
            'test\win32\keybinds-t01.ps1'
        )
    },
    # The three-level title model (T92/T2404/T1600): window pin > tab pin >
    # pane title, the Change Window Title dialog, and a user's title refusing a
    # script's +rename. Covers the title rules' own modules and the dialog; the
    # dispatch in Window.zig is left out (edited most turns for unrelated
    # reasons, so a row keyed on it would be due every day and ignored).
    [pscustomobject]@{
        Name   = 'window-title'
        Script = 'test\win32\window-title.ps1'
        Stamp  = 'test\win32\window-title.stamp.json'
        Covers = @(
            'src\apprt\win32\window_title_owner.zig',
            'src\apprt\win32\held_title.zig',
            'src\apprt\win32\RenameDialog.zig',
            'test\win32\window-title.ps1',
            # T3486: the window and tab titles it reads (updateWindowTitle, setTitleOverrideBy, setTabTitlePin) live here.
            'src\apprt\win32\window_titles.zig',
            # T3491: S3's ctrl+shift+r opens the dialog through promptRenameWindow.
            'src\apprt\win32\window_tips_rename.zig'
        )
    },
    # Crash evidence is the other thing whose failure nothing else catches: a
    # capture path that has quietly stopped working looks exactly like a lane
    # that did not crash, and is only ever exercised on a day already going
    # badly. scripts\floor-lane.ps1 is deliberately NOT covered - it is edited
    # for reasons that have nothing to do with crash capture (stall detection,
    # lane table), and a gate that fires on those is the noise T783 warns about.
    [pscustomobject]@{
        Name   = 'crash-first-chance'
        Script = 'test\win32\crash-first-chance.ps1'
        Stamp  = 'test\win32\crash-first-chance.stamp.json'
        Covers = @(
            'scripts\lib\CrashDump.ps1',
            'scripts\lib\CrashCatch.ps1',
            'scripts\crash-catch.ps1',
            'test\win32\crash-first-chance.ps1'
        )
    },
    # The cache self-heal (T494) fires only on a torn cache, i.e. on a day
    # already going badly, so a quietly broken detector looks exactly like "no
    # corruption happened". scripts\floor-lane.ps1 itself stays uncovered for
    # the same reason as in the crash rows: its heal wiring is proven by this
    # harness's parse/wiring arms without gating every stall-detector edit.
    [pscustomobject]@{
        Name   = 'cache-heal'
        Script = 'test\win32\floor-lane-cache-heal.ps1'
        Stamp  = 'test\win32\floor-lane-cache-heal.stamp.json'
        Covers = @(
            'scripts\lib\CacheHeal.ps1',
            # T4370: the build-runner repair Invoke-TornCacheRepair routes to;
            # arms 32-38 plant the quarantined-runner tree and drive it.
            'scripts\lib\RunnerQuarantine.ps1',
            # T1499: the heal's delete lives here, and the arms proving a
            # package holding `._.` can be removed at all are in this harness.
            # An edit to the hard delete with nothing re-run is exactly how the
            # heal came to be a no-op against the real torn package.
            'scripts\lib\HardDelete.ps1',
            # T998: the hand-run build is nothing BUT the heal wrapper, and
            # this harness drives it end to end with a stand-in zig.
            'scripts\zig-build.ps1',
            'test\win32\floor-lane-cache-heal.ps1'
        )
    },
    # T1500: the scripts that delete trees whose contents came from elsewhere
    # (a downloaded release, a wiped zig cache, a user's install folder) take
    # the hard delete; the harness proves each is wired and audits scripts\
    # so a new bare delete in a file that extracts or downloads is caught.
    [pscustomobject]@{
        Name   = 'hard-delete-sites'
        Script = 'test\win32\hard-delete-sites.ps1'
        Stamp  = 'test\win32\hard-delete-sites.stamp.json'
        Covers = @(
            'scripts\lib\HardDelete.ps1',
            'scripts\deliver-windows-build.ps1',
            'scripts\verify-release-assets.ps1',
            'scripts\verify-release-clean.ps1',
            'scripts\test-binary-soak.ps1',
            'scripts\ghoztty-cleanup.ps1',
            'test\win32\hard-delete-sites.ps1'
        )
    },
    # The solo confirm pass (T1170) only speaks on a day already going badly --
    # a red lane -- and a parser that has quietly stopped matching reports the
    # same "the log names no failing test" as a lane that crashed. Same rule as
    # the rows around it: the library and this harness are covered,
    # scripts\floor-lane.ps1 is not, so a stall-detector edit does not gate on
    # it; the wiring arms prove the wiring instead.
    [pscustomobject]@{
        Name   = 'lane-solo-confirm'
        Script = 'test\win32\floor-lane-solo-confirm.ps1'
        Stamp  = 'test\win32\floor-lane-solo-confirm.stamp.json'
        Covers = @(
            'scripts\lib\LaneSolo.ps1',
            'test\win32\floor-lane-solo-confirm.ps1'
        )
    },
    # The stall detector itself (T848). Unlike the rows around it this one DOES
    # cover scripts\floor-lane.ps1, because the file IS the subject: the rule
    # that decides WEDGED from BUSY lives in its watchdog loop and nowhere else,
    # and the defect it caught -- an unsampleable box reading as progress --
    # was invisible for a month precisely because nothing re-ran the wedge case
    # against a loaded machine. The harness stages the load rather than waiting
    # for one, so the question can be asked on any box, any day.
    [pscustomobject]@{
        Name   = 'lane-stall-sampling'
        Script = 'test\win32\floor-lane-stall-sampling.ps1'
        Stamp  = 'test\win32\floor-lane-stall-sampling.stamp.json'
        Covers = @(
            'scripts\floor-lane.ps1',
            'test\win32\floor-lane-stall-sampling.ps1'
        )
    },
    # The between-lane WebView2 settle (T592) speaks only on a box where the
    # previous lane's browser tree is still up, which is a matter of a second or
    # two -- so a matcher that has quietly stopped recognising a lane's browser
    # process is indistinguishable from a machine that never leaves one running.
    # Same coverage rule as the rows around it: the library and this harness
    # gate, scripts\floor-lane.ps1 does not; the wiring arms prove the wiring.
    [pscustomobject]@{
        Name   = 'webview-settle'
        Script = 'test\win32\floor-lane-webview-settle.ps1'
        Stamp  = 'test\win32\floor-lane-webview-settle.stamp.json'
        Covers = @(
            'scripts\lib\WebViewLane.ps1',
            'test\win32\floor-lane-webview-settle.ps1'
        )
    },
    # The commit preflight (T453) speaks only on a box that is already out of
    # memory, which is rarer still than a red lane -- and a gate nobody has ever
    # seen refuse is indistinguishable from one that cannot refuse. Same
    # coverage rule as the rows around it: the library and this harness gate,
    # scripts\floor-lane.ps1 does not; the wiring arms prove the wiring.
    [pscustomobject]@{
        Name   = 'lane-commit-headroom'
        Script = 'test\win32\floor-lane-commit-headroom.ps1'
        Stamp  = 'test\win32\floor-lane-commit-headroom.stamp.json'
        Covers = @(
            'scripts\lib\CommitHeadroom.ps1',
            'test\win32\floor-lane-commit-headroom.ps1'
        )
    },
    # The compiler-crash retry (T451) is the same shape again: it speaks only
    # when zig.exe itself has faulted, which is roughly weekly, so a classifier
    # that has quietly stopped matching is indistinguishable from a month with
    # no compiler crash in it -- and the failure mode is the expensive one, a
    # toolchain fault read as broken code. Same coverage rule as the rows around
    # it: the library and this harness gate, scripts\floor-lane.ps1 does not.
    # The failure detail that rides the verdict (T776) is the one part of a red
    # run a caller keeping only the tail gets to keep, and its failure mode is
    # silent by construction: a formatter that stopped emitting the log pointer
    # prints exactly what it printed before the task - the bare word FAIL - and
    # nothing goes red over it. Same coverage rule as the rows around it: the
    # library and this harness gate, scripts\floor-lane.ps1 does not; the wiring
    # arms prove the wiring.
    [pscustomobject]@{
        Name   = 'lane-verdict-detail'
        Script = 'test\win32\floor-lane-verdict-detail.ps1'
        Stamp  = 'test\win32\floor-lane-verdict-detail.stamp.json'
        Covers = @(
            'scripts\lib\LaneVerdict.ps1',
            'test\win32\floor-lane-verdict-detail.ps1'
        )
    },
    # The ReleaseSafe lanes (T846). This row DOES cover scripts\floor-lane.ps1,
    # unlike the rows around it, and deliberately: what it holds is the lane SET
    # and the flags each lane carries, which live nowhere else. The failure it
    # exists to catch is silent by construction - a ReleaseSafe lane that lost
    # `-Dtest-optimize` is a second Debug lane reporting green under a name that
    # says otherwise, and a `--seed` that stopped being printed turns a red run
    # into one nobody can reproduce. Both cost seconds to check (the harness
    # asserts through the dry-run paths), which is why a wide Covers is
    # affordable here.
    [pscustomobject]@{
        Name   = 'lane-releasesafe'
        Script = 'test\win32\floor-lane-releasesafe.ps1'
        Stamp  = 'test\win32\floor-lane-releasesafe.stamp.json'
        Covers = @(
            'scripts\floor-lane.ps1',
            'scripts\soak-daemon.ps1',
            'test\win32\floor-lane-releasesafe.ps1'
        )
    },
    # `-Lane all` runs its lanes side by side in their own build roots
    # (T1959). The scheduler, the per-lane roots, the crash attribution that
    # keeps one lane's crash out of another's verdict and the sweeper that
    # finds the lane caches are all wiring whose loss is silent: lanes reap
    # each other's tests, or the "parallel" floor quietly runs serial. The
    # harness plants its lanes and runs in about two minutes.
    [pscustomobject]@{
        Name   = 'lane-parallel'
        Script = 'test\win32\floor-lane-parallel.ps1'
        Stamp  = 'test\win32\floor-lane-parallel.stamp.json'
        Covers = @(
            'scripts\floor-lane.ps1',
            'scripts\lib\CrashDiag.ps1',
            'scripts\lib\BuildCache.ps1',
            'scripts\build-cache.ps1',
            'scripts\lib\FloorSource.ps1',
            'test\win32\floor-lane-parallel.ps1'
        )
    },
    # T1960: due acceptance runs four at a time, each worker in its own mirror
    # of the repo. What breaks silently here is ISOLATION - one worker's
    # clean-slate killing another's app reads as a flaky product test - and
    # the schedule: a timing-sensitive script measured beside three GUI
    # scripts. The harness plants both with stand-in processes and fixture
    # scripts, in about a minute and a half, and never shows a window.
    [pscustomobject]@{
        Name   = 'acceptance-parallel'
        Script = 'test\win32\acceptance-parallel.ps1'
        Stamp  = 'test\win32\acceptance-parallel.stamp.json'
        Covers = @(
            'scripts\acceptance-parallel.ps1',
            'scripts\lib\AcceptanceParallel.ps1',
            'scripts\lib\GpuResets.ps1',
            # T3373: Stop-ApProcessTree moved here; section J proves it.
            'scripts\lib\ProcessTree.ps1',
            'scripts\lib\InputDesktopExceptions.ps1',
            'test\win32\lib\ForegroundAudit.ps1',
            'scripts\lib\AcceptanceFresh.ps1',
            'test\win32\lib\BuildFresh.ps1',
            'scripts\lib\RunVerdict.ps1',
            'test\win32\lib\CleanSlate.ps1',
            'test\win32\acceptance-parallel.ps1'
        )
    },
    # Lanes run on a background desktop, and a window a lane's tree shows on
    # the input desktop turns the lane red (T1813). Covers floor-lane.ps1 for
    # the same reason lane-releasesafe does: the launch and the check are
    # wiring that lives nowhere else, and losing either is silent - test
    # windows go back to the user's screen and every lane still reads green.
    # The harness runs in under a minute and never shows a window to the user.
    [pscustomobject]@{
        Name   = 'lane-desktop'
        Script = 'test\win32\floor-lane-desktop.ps1'
        Stamp  = 'test\win32\floor-lane-desktop.stamp.json'
        Covers = @(
            'scripts\lib\LaneDesktop.ps1',
            'scripts\floor-lane.ps1',
            'test\win32\floor-lane-desktop.ps1'
        )
    },
    [pscustomobject]@{
        Name   = 'lane-compiler-crash'
        Script = 'test\win32\floor-lane-compiler-crash.ps1'
        Stamp  = 'test\win32\floor-lane-compiler-crash.stamp.json'
        Covers = @(
            'scripts\lib\CompilerCrash.ps1',
            'test\win32\floor-lane-compiler-crash.ps1'
        )
    },
    # The leaked-test-binary sweep (T837) is measurement first: its whole job is
    # to make a rare leak COUNTABLE, and a detector that has quietly stopped
    # matching reports the same "leaked test binaries: 0" as a clean run.
    #
    # Unlike the library-only rows above, this one DOES cover
    # scripts\floor-lane.ps1 (T1005). Its arms are the only ones that prove the
    # WRAPPER's own contract - arm 9 runs a lane end to end through it, arm 10
    # checks its wiring, arms 15-16 prove its watchdog survives its own sampling
    # - and T982 was a defect in exactly that file (the run aborting on an empty
    # process-tree sample) that nothing obliged anyone to re-run these arms
    # over. The "noise" argument that kept the file out no longer holds: the
    # stall-sampling, releasesafe and build-cache rows already gate every edit
    # to it, so the marginal cost is one more ~2 minute run, and a thin row over
    # a subset of arms would stamp a weaker proof under a second name.
    [pscustomobject]@{
        Name   = 'lane-leak-sweep'
        Script = 'test\win32\floor-lane-leak-sweep.ps1'
        Stamp  = 'test\win32\floor-lane-leak-sweep.stamp.json'
        Covers = @(
            'scripts\lib\LaneLeak.ps1',
            'scripts\floor-lane.ps1',
            'test\win32\floor-lane-leak-sweep.ps1'
        )
    },
    # The T443 instruments have the same failure profile as the crash captures,
    # in its purest form: T832 exists because both of them measured a condition
    # the defect has never occurred in, and reported "all clear" for months
    # while it was still there. A broken soak or a breakpoint that never arms
    # is indistinguishable from good news, so the harness has to be run against
    # the code as it stands rather than remembered.
    [pscustomobject]@{
        Name   = 'test-binary-soak'
        Script = 'test\win32\test-binary-soak.ps1'
        Stamp  = 'test\win32\test-binary-soak.stamp.json'
        Covers = @(
            'scripts\test-binary-soak.ps1',
            # The verdict the soak reports is DECIDED here since T877:
            # Get-CrashOccurrenceLine is what turns a round into `crash=` rather
            # than `fail=`. An edit to the classifier that never re-ran this
            # harness is the same hole T877 itself was, one layer down.
            'scripts\lib\CrashDiag.ps1',
            # Its workers die through Stop-ProcessFamily (T1867).
            'scripts\lib\ProcessFamily.ps1',
            'test\win32\test-binary-soak.ps1'
        )
    },
    # T1867: every process-tree walk that could adopt a stranger through a
    # reused parent pid. Two of them KILL what they walk, so a guard that
    # quietly stopped holding would be discovered as a user's app dying. The
    # harness lifts each walk out of the file it lives in, which is why those
    # files are covered here as well as by their own rows.
    [pscustomobject]@{
        Name   = 'process-family'
        Script = 'test\win32\process-family.ps1'
        Stamp  = 'test\win32\process-family.stamp.json'
        Covers = @(
            'scripts\lib\ProcessFamily.ps1',
            'scripts\soak-daemon.ps1',
            'scripts\test-binary-soak.ps1',
            'scripts\go-loop-pane-probe.ps1',
            'scripts\loop-session.ps1',
            'test\win32\lib\PaneIdle.ps1',
            'test\win32\process-family.ps1'
        )
    },
    # The idle-time soak (T841) is the same class again, one step further out:
    # it runs lanes on this box unattended, so the thing that must not rot is
    # the YIELD - a daemon that stopped getting off the box would be discovered
    # as "the lanes got flaky again", weeks later and by the wrong name.
    [pscustomobject]@{
        Name   = 'soak-daemon'
        Script = 'test\win32\soak-daemon.ps1'
        Stamp  = 'test\win32\soak-daemon.stamp.json'
        Covers = @(
            'scripts\soak-daemon.ps1',
            # Rounds launch through it (T1813); section L proves where they land.
            'scripts\lib\LaneDesktop.ps1',
            # The per-lane cache cap (T4518); section K drives it.
            'scripts\lib\SoakCache.ps1',
            'test\win32\soak-daemon.ps1'
        )
    },
    [pscustomobject]@{
        Name   = 'crash-databreak'
        Script = 'test\win32\crash-databreak.ps1'
        Stamp  = 'test\win32\crash-databreak.stamp.json'
        Covers = @(
            'scripts\crash-databreak.ps1',
            'scripts\lib\DataBreak.ps1',
            # DataBreak plants its breakpoints THROUGH New-CdbScript, so the
            # filter list and the script's tail are load-bearing here too. T478
            # armed the breakpoint exception and changed that tail; without this
            # row nothing would have asked whether a planted bp still fires.
            'scripts\lib\CrashCatch.ps1',
            'test\win32\crash-databreak.ps1'
        )
    },
    # A window class that paints itself but cannot paint into a caller's DC has
    # NO in-app symptom (T940): the app looks right and every pixel assertion
    # over that window silently goes back to the DWM capture that tears. Nothing
    # at compile time or run time notices, which is how 65 probes across 34
    # scripts stayed on the torn capture (T843). The guard is armed by any win32
    # source, deliberately: the case worth catching is a NEW window class, which
    # no narrower list could name in advance. The audit is static text over
    # source and finishes in about a second, so being due often costs a second,
    # not a turn.
    # `App.msg_hwnd` is one window, so every timer on it shares one id space and
    # a repeated number silently cancels somebody else's timer (T608: the
    # quick-terminal slide and the update balloon's icon cleanup were both id 3,
    # in two files, for months). The registry's comptime assertion catches a
    # duplicate INSIDE it; this audit is what keeps ids from being declared
    # outside it, where nothing compares them. Armed by the registry, by the
    # three files that arm msg_hwnd timers, and by the audit itself; it is
    # static text plus one `zig test` of a leaf module, so being due costs
    # seconds.
    [pscustomobject]@{
        Name   = 'msg-timer-ids'
        Script = 'test\win32\msg-timer-ids.ps1'
        Stamp  = 'test\win32\msg-timer-ids.stamp.json'
        Covers = @(
            'src\apprt\win32\msg_timer.zig',
            'src\apprt\win32\App.zig',
            'src\apprt\win32\QuickTerminal.zig',
            'src\apprt\win32\RemoteReconnect.zig',
            'test\win32\msg-timer-ids.ps1'
        )
    },
    # T730: the rule that product code reads activation through `window_active`
    # rather than by comparing `GetForegroundWindow` itself. The old spelling
    # compiles, reads correctly and passes every interactive check - it only
    # stops working on a desktop nobody is looking at - so a new site is caught
    # by this sweep or not at all.
    [pscustomobject]@{
        Name   = 'window-active-audit'
        Script = 'test\win32\window-active-audit.ps1'
        Stamp  = 'test\win32\window-active-audit.stamp.json'
        Covers = @(
            'src\apprt\win32\*.zig',
            'test\win32\window-active-audit.ps1'
        )
    },
    [pscustomobject]@{
        Name   = 'printclient-audit'
        Script = 'test\win32\printclient-audit.ps1'
        Stamp  = 'test\win32\printclient-audit.stamp.json'
        # paint_probe.zig is named on its own (T1406) although the glob already
        # takes it: section D defends the probe's WM_PAINT-only asymmetry, and
        # the row must keep watching the probe if the glob is ever narrowed.
        Covers = @(
            'src\apprt\win32\*.zig',
            'src\apprt\win32\paint_probe.zig',
            'test\win32\printclient-audit.ps1'
        )
    },
    # T4001: a harness that photographs the app's top-level window with the
    # synchronous capture says which chrome it reads - since T3954 that capture
    # cannot see the composition chrome, and pane-elevation.ps1 plus a dozen
    # others went red (or stayed green over black) without anything noticing.
    # The subject is the harness text, so the row watches every harness and the
    # two helpers the fix routes through.
    [pscustomobject]@{
        Name   = 'comp-capture-audit'
        Script = 'test\win32\comp-capture-audit.ps1'
        Stamp  = 'test\win32\comp-capture-audit.stamp.json'
        Covers = @(
            'test\win32\*.ps1',
            'test\win32\lib\TestDesktop.ps1',
            'test\win32\lib\PaintWait.ps1'
        )
    },
    # The WHEA report's whole subject is a filter that must never be applied
    # (T452): corrected hardware errors log at WARNING level, so a query
    # filtered to Error reads a box logging 8000 of them a month as silent -
    # which is exactly what T449 recorded. That defect lives in one line of
    # scripts\whea-report.ps1 and would be trivial to reintroduce while
    # "tidying" the query, with no symptom at all until the next crash
    # investigation trusts the answer.
    [pscustomobject]@{
        Name   = 'whea-report'
        Script = 'test\win32\whea-report.ps1'
        Stamp  = 'test\win32\whea-report.stamp.json'
        Covers = @(
            'scripts\whea-report.ps1',
            'test\win32\whea-report.ps1'
        )
    },
    # crash-stacks.ps1 is the acceptance for the catcher ITSELF, and until T478
    # nothing tied it to the library it tests: the `bpe` blind spot -- a Zig
    # panic reported as "ran clean" on 10 runs out of 10 -- went a month without
    # a harness anyone was obliged to run. Overlapping crash-first-chance's
    # coverage is deliberate; the two prove different halves (this one catches a
    # crash live, that one reads the dump Windows already wrote).
    [pscustomobject]@{
        Name   = 'crash-stacks'
        Script = 'test\win32\crash-stacks.ps1'
        Stamp  = 'test\win32\crash-stacks.stamp.json'
        Covers = @(
            'scripts\lib\CrashCatch.ps1',
            'scripts\crash-catch.ps1',
            'test\win32\crash-stacks.ps1'
        )
    },
    # T527: the GUI postmortem is the third crash row, and it covers the case
    # neither of the two above can - a death nobody was watching for, in a run
    # whose subject was something else entirely. Like them it is only ever
    # exercised on a bad day, so a quietly broken diagnosis is indistinguishable
    # from a run in which nothing died. lib\TestDesktop.ps1 is deliberately NOT
    # in Covers: it is the harness every GUI script edits for its own reasons,
    # and gating all of those on this one script is exactly the noise T783 warns
    # about. What IS covered is the postmortem library and its own acceptance.
    [pscustomobject]@{
        Name   = 'gui-postmortem'
        Script = 'test\win32\gui-postmortem.ps1'
        Stamp  = 'test\win32\gui-postmortem.stamp.json'
        Covers = @(
            'test\win32\lib\GuiPostmortem.ps1',
            'scripts\lib\CrashDiag.ps1',
            'test\win32\gui-postmortem.ps1'
        )
    },
    # The banner is the one piece of chrome the user reads all day, and its
    # regressions are HORIZONTAL - a column that stops halfway is invisible to
    # every height oracle in the suite, so only pane-banner.ps1's pixel probes
    # can see it. The row was held back while that script was one-run-in-three
    # red; T835 found the flake was in the CAPTURE, not the banner, and with a
    # synchronous capture the script is deterministic enough to gate on.
    # T574 put read-only mode on the WIRE as well as on the badge, and this is
    # the one script that can prove either: it really toggles the mode on a
    # live GUI and then reads both the badge and `+list --json` back. Without a
    # row here an edit to the badge or to the pane's read-only plumbing had
    # nothing tying it to the harness that already covers it - the same gap the
    # go-loop guard sat in for a day.
    [pscustomobject]@{
        Name   = 'readonly-badge'
        Script = 'test\win32\readonly-badge.ps1'
        Stamp  = 'test\win32\readonly-badge.stamp.json'
        Covers = @(
            'src\apprt\win32\ReadonlyBadge.zig',
            # T3478: updateReadonlyBadges, which places the badges, lives here.
            'src\apprt\win32\window_card_regions.zig',
            'src\apprt\win32\readonly_badge.zig',
            'test\win32\readonly-badge.ps1',
            # The [read-only] tag on plain +list (T1385).
            'src\cli\list.zig'
        )
    },
    # The way out of full screen (T2011): the entry notice, the top-edge
    # reveal, the chip click that restores the frame, F11, and the display-
    # change refit. fullscreen-exit.ps1 is the only thing that toggles the
    # mode on a real window and reads the frame and the chip back.
    [pscustomobject]@{
        Name   = 'fullscreen-exit'
        Script = 'test\win32\fullscreen-exit.ps1'
        Stamp  = 'test\win32\fullscreen-exit.stamp.json'
        Covers = @(
            'src\apprt\win32\FullscreenExit.zig',
            'src\apprt\win32\fullscreen_exit.zig',
            'src\apprt\win32\readonly_badge.zig',
            'test\win32\fullscreen-exit.ps1',
            # T3489: toggleFullscreen, enterFullscreen and leaveFullscreen live here.
            'src\apprt\win32\window_sizing.zig'
        )
    },
    # Modified Enter/Tab/Backspace/Escape reach a program that asked for the
    # kitty keyboard protocol or modifyOtherKeys, past ConPTY (T2693, the
    # user's Ctrl+Enter in Claude Code). kitty-key-bridge.ps1 is the only
    # thing that reads the bytes a raw-mode program actually receives.
    [pscustomobject]@{
        Name   = 'kitty-key-bridge'
        Script = 'test\win32\kitty-key-bridge.ps1'
        Stamp  = 'test\win32\kitty-key-bridge.stamp.json'
        Covers = @(
            'src\apprt\win32\kitty_key_bridge.zig',
            'test\win32\kitty-key-bridge.ps1'
        )
    },
    # The What's New window (T624). `whats-new.ps1` is the only thing that
    # drives the real anchor store, launches the real app and reads the split
    # back out of the store the window paints - which bundled version counts
    # as "new" is a decision no unit test can make against the REPO's own
    # notes, and no screenshot can check at all.
    [pscustomobject]@{
        Name   = 'whats-new'
        Script = 'test\win32\whats-new.ps1'
        Stamp  = 'test\win32\whats-new.stamp.json'
        Covers = @(
            'src\apprt\win32\WhatsNewWindow.zig',
            'src\apprt\win32\ipc_whats_new.zig',
            'src\apprt\win32\release_notes.zig',
            'src\apprt\win32\release_notes_bundle.zig',
            'src\apprt\win32\whats_new_seen.zig',
            'src\apprt\win32\whats_new_layout.zig',
            # The renderer both the window and the dialog accessory paint with
            # (T625) - shared on purpose, so it is covered by the harness that
            # drives the real notes.
            'src\apprt\win32\whats_new_notes.zig',
            'src\build\GhosttyReleaseNotes.zig',
            'test\win32\whats-new.ps1'
        )
    },
    # The keyboard shortcut guide (T2591). `shortcut-guide.ps1` is the only
    # thing that reads the guide's model - live vs default bindings, what a
    # key-combo search finds, what Run performs - off a real GUI.
    [pscustomobject]@{
        Name   = 'shortcut-guide'
        Script = 'test\win32\shortcut-guide.ps1'
        Stamp  = 'test\win32\shortcut-guide.stamp.json'
        Covers = @(
            'src\apprt\win32\ShortcutGuideWindow.zig',
            'src\apprt\win32\ipc_shortcut_guide.zig',
            'src\apprt\win32\shortcut_catalog.zig',
            'src\apprt\win32\shortcut_guide_layout.zig',
            # The guide's frame memory (T2667), section J.
            'src\apprt\win32\panel_frame_memory.zig',
            'src\config\keybind_list.zig',
            'test\win32\shortcut-guide.ps1'
        )
    },
    # The Settings window shell (T2675), its curated pages (T2585) and the
    # Appearance theme picker (T2586). `settings-window.ps1` is the only
    # harness that opens it, edits a row into the config file, and reads the
    # read-only override and inline refusal back through the `settings` seam.
    [pscustomobject]@{
        Name   = 'settings-window'
        Script = 'test\win32\settings-window.ps1'
        Stamp  = 'test\win32\settings-window.stamp.json'
        Covers = @(
            'src\apprt\win32\SettingsWindow.zig',
            'src\apprt\win32\ipc_settings.zig',
            'src\apprt\win32\settings_window_layout.zig',
            'src\apprt\win32\settings_line_edit.zig',
            'src\apprt\win32\SettingsModel.zig',
            'src\apprt\win32\SettingsSources.zig',
            'src\apprt\win32\SettingsCatalog.zig',
            'src\apprt\win32\settings_pages.zig',
            'src\apprt\win32\theme_catalog.zig',
            'src\apprt\win32\settings_theme.zig',
            'test\win32\settings-window.ps1'
        )
    },
    # Sessions & Agent's live-session count (T2687): the only harness that
    # puts a REAL agent behind the Settings page and checks its count against
    # `+sessions --json`, so an edit to the probe or the page's snapshot is
    # proved against a live connection rather than the persistence-off page.
    [pscustomobject]@{
        Name   = 'settings-agent-sessions'
        Script = 'test\win32\settings-agent-sessions.ps1'
        Stamp  = 'test\win32\settings-agent-sessions.stamp.json'
        Covers = @(
            'src\apprt\win32\agent_session_count.zig',
            'src\apprt\win32\settings_live.zig',
            'test\win32\settings-agent-sessions.ps1'
        )
    },
    # The Settings window from the keyboard (T2678): Tab / Shift+Tab walk the
    # painted controls, Space/Enter act on them, the list scrolls to keep the
    # focused one in view. `settings-keyboard.ps1` is the only harness that
    # drives the window's own key path and reads the focus back.
    [pscustomobject]@{
        Name   = 'settings-keyboard'
        Script = 'test\win32\settings-keyboard.ps1'
        Stamp  = 'test\win32\settings-keyboard.stamp.json'
        Covers = @(
            'src\apprt\win32\SettingsWindow.zig',
            'src\apprt\win32\ipc_settings.zig',
            'src\apprt\win32\settings_kbfocus.zig',
            'src\apprt\win32\settings_kbfocus_view.zig',
            'test\win32\settings-keyboard.ps1'
        )
    },
    # The Settings window shows at once (T3664): the theme catalog is read on
    # a worker while the window is already up. `settings-open-latency.ps1` is
    # the only harness that injects a slow catalog read and times the window
    # appearing from outside the app.
    [pscustomobject]@{
        Name   = 'settings-open-latency'
        Script = 'test\win32\settings-open-latency.ps1'
        Stamp  = 'test\win32\settings-open-latency.stamp.json'
        Covers = @(
            'src\apprt\win32\SettingsWindow.zig',
            'src\apprt\win32\ipc_settings.zig',
            'src\apprt\win32\settings_theme.zig',
            'src\apprt\win32\theme_catalog.zig',
            'test\win32\settings-open-latency.ps1'
        )
    },
    # Single-window mode (T3136, children T3180-T3187).
    # `single-window-mode.ps1` is the only harness that launches the app in
    # each mode and reads the launch latch back; one section per child.
    [pscustomobject]@{
        Name   = 'single-window-mode'
        Script = 'test\win32\single-window-mode.ps1'
        Stamp  = 'test\win32\single-window-mode.stamp.json'
        Covers = @(
            'src\apprt\win32\window_mode.zig',
            'src\apprt\win32\workspace_host.zig',
            'src\apprt\win32\app_workspace.zig',
            # M3: cold Restore All must hand off the picture and scrollbar together.
            'src\apprt\win32\app_restore_build.zig',
            'src\apprt\win32\restore_handoff_gate.zig',
            'src\apprt\win32\window_pane_handoff.zig',
            # I2b: a switch that beats a parked viewer's controller (T4665).
            'src\apprt\win32\viewer_reveal_wait.zig',
            'src\apprt\win32\viewer_controller_hold.zig',
            'src\renderer\comp_tree.zig',
            'src\apprt\win32\sidebar_refresh.zig',
            'src\apprt\win32\ipc_workspaces.zig',
            'test\win32\single-window-mode.ps1',
            # T3486: the workspace test and new_tab/goto_tab routing (isWorkspace, newTab, gotoTab) live here.
            'src\apprt\win32\window_titles.zig'
        )
    },
    # T4675: synthetic controls for the offline switch film scorer. This does
    # not start a capture or certify the pixels displayed by the application.
    [pscustomobject]@{
        Name   = 'switch-exposure'
        Script = 'test\win32\switch-exposure.ps1'
        Stamp  = 'test\win32\switch-exposure.stamp.json'
        Covers = @(
            'test\win32\lib\FrameCapture.ps1',
            'test\win32\lib\SwitchExposure.ps1',
            'test\win32\lib\SwitchInk.ps1',
            'test\win32\lib\SwitchBurst.ps1',
            'test\win32\lib\SwitchBurstLive.ps1',
            'test\win32\lib\SwitchFilm.ps1',
            'test\win32\lib\SwitchFilmLive.ps1',
            'test\win32\switch-exposure.ps1'
        )
    },
    # What a single-window switch costs from a real sidebar click (T4643).
    # `switch-timing.ps1` is the only harness that clicks the all-windows list
    # round four workspaces and reads the hand-off and click-to-present timing
    # lines back; on a release build (-ExePath) it holds them to the user's
    # 30/50 ms bar. A bare (Debug) run proves the lines and the release-build
    # geometry gate still work, which is what this row guards.
    [pscustomobject]@{
        Name   = 'switch-timing'
        Script = 'test\win32\switch-timing.ps1'
        Stamp  = 'test\win32\switch-timing.stamp.json'
        Covers = @(
            'src\apprt\win32\switch_timing.zig',
            'src\apprt\win32\handoff_profile.zig',
            'test\win32\switch-timing.ps1'
        )
    },
    # T4690: the 12-switch Debug pane-cut regression must keep one stable,
    # working sidebar across terminal, split and viewer workspace visits.
    # This is separate from the default timing run and its stamp.
    [pscustomobject]@{
        Name    = 'switch-timing-cut'
        Script  = 'test\win32\switch-timing.ps1'
        RunArgs = '-PaneCut -Switches 12'
        Stamp   = 'test\win32\switch-timing-cut.stamp.json'
        Covers  = @(
            'test\win32\switch-timing.ps1',
            'src\apprt\win32\window_pane_handoff.zig',
            'src\apprt\win32\window_pane_sidebar.zig',
            'src\apprt\win32\pane_layer_fade.zig'
        )
    },
    # Restart Pane with Shell (T3752, child of T3735). `restart-pane.ps1` is
    # the only harness that swaps a live pane's shell and reads back that the
    # pane kept its id and name while its process and session changed, and
    # that a busy pane asks first.
    [pscustomobject]@{
        Name   = 'restart-pane'
        Script = 'test\win32\restart-pane.ps1'
        Stamp  = 'test\win32\restart-pane.stamp.json'
        Covers = @(
            'src\apprt\win32\pane_restart.zig',
            # T3469: replaceTabLeaf (the in-place leaf swap a restart makes) moved out of Window.zig into this plane.
            'src\apprt\win32\window_tab_close.zig',
            'src\apprt\win32\restart_shell.zig',
            'src\apprt\win32\ipc_restart_pane.zig',
            'test\win32\restart-pane.ps1'
        )
    },
    # A pane comes back on ITS shell (T3755, child of T3735).
    # `restore-pane-shell.ps1` is the only harness that records a chosen shell
    # in the session layout, loses every session, and reads back that each
    # restored pane runs the shell it was opened on, in its own folder.
    # `App.zig` is left off for the reason the restore rows above give.
    [pscustomobject]@{
        Name   = 'restore-pane-shell'
        Script = 'test\win32\restore-pane-shell.ps1'
        Stamp  = 'test\win32\restore-pane-shell.stamp.json'
        Covers = @(
            'src\apprt\win32\session_layout.zig',
            'src\apprt\win32\pane_restart.zig',
            'src\apprt\win32\restart_shell.zig',
            'test\win32\restore-pane-shell.ps1'
        )
    },
    # A new tab on a chosen shell (T3753, child of T3735). `new-tab-shell.ps1`
    # is the only harness that opens the "+" dropdown and File > New Tab's
    # submenu, reads their rows against the shell catalog, and reads back the
    # shell process of the tab a pick opens, with persistence off and on.
    [pscustomobject]@{
        Name   = 'new-tab-shell'
        Script = 'test\win32\new-tab-shell.ps1'
        Stamp  = 'test\win32\new-tab-shell.stamp.json'
        Covers = @(
            'src\apprt\win32\new_tab_shell.zig',
            'src\apprt\win32\shell_menu.zig',
            'src\apprt\win32\pane_restart.zig',
            'test\win32\new-tab-shell.ps1',
            # T3486: the new_tab action it drives (newTab) lives here.
            'src\apprt\win32\window_titles.zig',
            # T3490: right-click on "+" opens openNewTabShellMenu and its shell rows.
            'src\apprt\win32\window_tab_bar_input.zig'
        )
    },
    # Settings > Remote Machines (T2686). `settings-remote-machines.ps1` is
    # the only harness that seeds the page from the device cache with the
    # relay held, lands presence, and saves Host Settings... from the page.
    [pscustomobject]@{
        Name   = 'settings-remote-machines'
        Script = 'test\win32\settings-remote-machines.ps1'
        Stamp  = 'test\win32\settings-remote-machines.stamp.json'
        Covers = @(
            'src\apprt\win32\settings_remote_view.zig',
            'src\apprt\win32\settings_live.zig',
            'src\apprt\win32\DirectoryProbe.zig',
            'test\win32\settings-remote-machines.ps1'
        )
    },
    # Settings > Advanced's Config file section and the change toast (T2676).
    # `settings-advanced.ps1` is the only harness that restores a backup,
    # undoes through the toast, and proves Undo refuses over an outside edit.
    [pscustomobject]@{
        Name   = 'settings-advanced'
        Script = 'test\win32\settings-advanced.ps1'
        Stamp  = 'test\win32\settings-advanced.stamp.json'
        Covers = @(
            'src\apprt\win32\settings_advanced.zig',
            'src\apprt\win32\settings_advanced_view.zig',
            'src\apprt\win32\SettingsWindow.zig',
            'src\apprt\win32\ipc_settings.zig',
            'src\apprt\win32\SettingsModel.zig',
            'src\apprt\win32\ConfigFileStore.zig',
            'test\win32\settings-advanced.ps1'
        )
    },
    # The key-state pill (T446) and its explainer (T576). `key-state-pill.ps1`
    # is the only thing that drives a real key table on a live GUI and reads
    # the pill's anchor, its content deltas, its per-point click-through and
    # the explainer bubble back - and until T576 nothing tied an edit to any of
    # that code to the harness that already covered it.
    # The remote connection pill (T367/T610). `remote-pill.ps1` is the only
    # thing that stands up a real remote window against a loopback agent and
    # reads the capsule's painted pixels, its WM_NCHITTEST answer and what a
    # click on it actually does - which is now two different things depending
    # on the live connection state. The row exists because T610 INVERTED one of
    # that script's assertions (a connected pill answers HTOBJECT where it used
    # to answer HTCAPTION): an edit that flips a harness's expected answer is
    # exactly the shape that has to be tied to running the harness, and nothing
    # tied `remote_pill.zig` or the caption band's click routing to it before.
    [pscustomobject]@{
        Name   = 'remote-pill'
        Script = 'test\win32\remote-pill.ps1'
        Stamp  = 'test\win32\remote-pill.stamp.json'
        Covers = @(
            'src\apprt\win32\chrome_comp.zig',
            'src\apprt\win32\remote_pill.zig',
            'src\apprt\win32\caption_layout.zig',
            # T3466: remotePillMode, captionPill, measurePillLabel and
            # refreshRemotePill moved out of Window.zig into this plane.
            'src\apprt\win32\window_geometry.zig',
            'test\win32\remote-pill.ps1',
            # T3487: paintRemotePill and drawPillText live here.
            'src\apprt\win32\window_caption.zig',
            # T3491: the pill's tooltip bubble it counts (pillTipOnHoverChange, pillTipShow).
            'src\apprt\win32\window_tips_rename.zig'
        )
    },
    # The pill's width IS the tab strip's seam on a merged row (T1435): the
    # band stops one group gap left of the pill, so a degraded pill that grows
    # by the machine's name takes that width out of the tab run. Only
    # `remote-pill-tabs.ps1` stands up a remote window WITH tabs and reads the
    # strip's published regions across a drop and a recovery.
    [pscustomobject]@{
        Name   = 'remote-pill-tabs'
        Script = 'test\win32\remote-pill-tabs.ps1'
        Stamp  = 'test\win32\remote-pill-tabs.stamp.json'
        Covers = @(
            'src\apprt\win32\remote_pill.zig',
            'src\apprt\win32\caption_layout.zig',
            # T3466: stripButtonsRight/stripRegions - the band's seam at the
            # pill - moved out of Window.zig into this plane.
            'src\apprt\win32\window_geometry.zig',
            'test\win32\remote-pill-tabs.ps1',
            # T3487: paintRemotePill, painted in the caption beside the tabs live here.
            'src\apprt\win32\window_caption.zig'
        )
    },
    [pscustomobject]@{
        Name   = 'key-state-pill'
        Script = 'test\win32\key-state-pill.ps1'
        Stamp  = 'test\win32\key-state-pill.stamp.json'
        Covers = @(
            'src\apprt\win32\window_overlays.zig',
            'src\apprt\win32\KeyStateIndicator.zig',
            'src\apprt\win32\key_state_pill.zig',
            'src\apprt\win32\key_state.zig',
            'test\win32\key-state-pill.ps1'
        )
    },
    [pscustomobject]@{
        Name   = 'pane-banner'
        Script = 'test\win32\pane-banner.ps1'
        Stamp  = 'test\win32\pane-banner.stamp.json'
        Covers = @(
            'src\apprt\win32\BannerOverlay.zig',
            # T3478: updatePaneBanners, which seats each pane's banner, lives here.
            'src\apprt\win32\window_card_regions.zig',
            'src\apprt\win32\banner_layout.zig',
            'src\apprt\win32\banner_card.zig',
            'src\apprt\win32\banner_markdown.zig',
            'src\apprt\win32\banner_link.zig',
            'src\apprt\win32\BannerDialog.zig',
            # T2252: the frozen-frame glide behind a toggle; only the 6f2
            # T2252 assertions drive it.
            'src\apprt\win32\BannerFreeze.zig',
            'src\apprt\win32\banner_glide.zig',
            # T1895: the T165 Ctrl+click section is the only harness that
            # catches a closed viewer's late page focus re-taking the window.
            'src\apprt\win32\ViewerPane.zig',
            # T4046: section 2c counts the popup's own WM_PAINTs through the
            # probe's `banner` surface.
            'src\apprt\win32\paint_probe.zig',
            'test\win32\pane-banner.ps1'
        )
    },
    # The z-order POLICY and the harness that proves it reaches the screen.
    # `overlay_zorder.zig` is where the rules live - what counts as a stray
    # topmost, when a popup is already seated, and (T721) which popups are in
    # the set at all - and `overlay-zorder.ps1` is the only thing on this box
    # that drives them against real windows. Nothing joined the two until T721,
    # which is how the two activatable popups sat unchecked for a month.
    #
    # The row covers the policy module and its harness, NOT `win32.zig`, which
    # holds `healOverlayZOrder` itself: that file is edited most turns for
    # reasons that have nothing to do with z-order, and a guard that is due
    # every turn teaches people to reach for the hatch. The policy file is the
    # narrow thing an intentional change to this behavior has to touch.
    #
    # T1415: `chrome_fanout.zig` too. It decides HOW MUCH of the heal a
    # reposition runs (`healScope`), and that is the decision T1345 got wrong -
    # it dropped the stray-topmost half along with the walk, and nothing flagged
    # it until T1413 found it by hand a week later. Unlike `win32.zig` it is a
    # cold file (one edit in the two months after T721), so covering it costs a
    # run only when somebody actually changes the heal policy.
    [pscustomobject]@{
        Name   = 'overlay-zorder'
        Script = 'test\win32\overlay-zorder.ps1'
        Stamp  = 'test\win32\overlay-zorder.stamp.json'
        Covers = @(
            'src\apprt\win32\overlay_zorder.zig',
            'src\apprt\win32\chrome_fanout.zig',
            'test\win32\overlay-zorder.ps1'
        )
    },
    # The divider's painted color is decided by two files and proven by one
    # harness, and until T581 nothing joined them. That task changed the
    # fallback from a fixed gray to a color DERIVED from the terminal
    # background, which moved the exact pixel `split-divider.ps1` run 2
    # asserts - an edit to the same arithmetic that forgot the harness would
    # ship a divider nobody had photographed. The unit tests own the formula;
    # this row owns the claim that the formula reaches the screen.
    [pscustomobject]@{
        Name   = 'split-divider'
        Script = 'test\win32\split-divider.ps1'
        Stamp  = 'test\win32\split-divider.stamp.json'
        Covers = @(
            'src\apprt\win32\chrome_comp.zig',
            'src\apprt\win32\split_geometry.zig',
            'test\win32\split-divider.ps1',
            # T3483: the divider bands re-color oracle it asserts ("divider bands invalidated", refreshAllDividerBands) and the gutter bar live here.
            'src\apprt\win32\window_gutter_input.zig',
            # T3484: the divider hover and release oracles it asserts ("divider hover=", "divider drag released") and the drag itself live here.
            'src\apprt\win32\window_divider_drag.zig'
        )
    },
    # T1831: the elevated pane style - the desk, the cards, their regions and
    # the gap-as-divider geometry. The raster is unit tested; this is the only
    # thing that photographs it and drags its gap.
    [pscustomobject]@{
        Name   = 'pane-elevation'
        Script = 'test\win32\pane-elevation.ps1'
        Stamp  = 'test\win32\pane-elevation.stamp.json'
        Covers = @(
            'src\apprt\win32\window_card_regions.zig',
            'src\apprt\win32\window_overlays.zig',
            'src\apprt\win32\pane_elevation.zig',
            'src\apprt\win32\desk_palette.zig',
            'src\apprt\win32\PaneDesk.zig',
            'src\apprt\win32\split_geometry.zig',
            # T4000: the desk, gaps, glow and glass chrome are drawn on the
            # composition chrome host by default (T3954), and this file is
            # where that default lives - flipping it left this stamp CURRENT
            # over a harness that read every desk probe as black.
            'src\apprt\win32\chrome_comp.zig',
            # T2897: the glow's move is proven by its tick's own count.
            'src\apprt\win32\paint_probe.zig',
            # T3466: paneStyle, cardInner, deskRect and glassDesk moved out of
            # Window.zig into this plane.
            'src\apprt\win32\window_geometry.zig',
            'test\win32\pane-elevation.ps1',
            # T3482: the desk and card paint (paintPaneDesk) and the glass backdrops live here.
            'src\apprt\win32\window_desk_paint.zig',
            # T3483: the lit gutter bar it reads (litGutterBar, logGutterBar) lives here.
            'src\apprt\win32\window_gutter_input.zig'
        )
    },
    # T2670: the two fragment shaders that find their pixel from gl_FragCoord
    # must count from the top of the FRAME, not of the grow-only GL storage
    # (T2577) - shifted, a glass pane showed a plain band along its bottom and
    # cell backgrounds sat above their text. Reads the target off-desktop.
    [pscustomobject]@{
        Name   = 'glass-frame-origin'
        Script = 'test\win32\glass-frame-origin.ps1'
        Stamp  = 'test\win32\glass-frame-origin.stamp.json'
        Covers = @(
            'src\renderer\shaders\glsl\bg_image.f.glsl',
            'src\renderer\shaders\glsl\cell_bg.f.glsl',
            'src\renderer\opengl\Target.zig',
            'test\win32\glass-frame-origin.ps1'
        )
    },
    # T1951 (rescope, GitHub #13): on a software renderer the panes' presents
    # are capped and a covered window presents nothing. The unit tests own the
    # cap maths and the coverage test; this row owns the claim that the forced
    # WARP path is detected and the frame rates actually move.
    [pscustomobject]@{
        Name   = 'low-power-render'
        Script = 'test\win32\low-power-render.ps1'
        Stamp  = 'test\win32\low-power-render.stamp.json'
        Covers = @(
            'src\renderer\low_power.zig',
            'src\renderer\Thread.zig',
            'src\apprt\win32\occlusion.zig',
            # T3469: applyView, syncPace and applyOcclusion moved out of Window.zig into this plane.
            'src\apprt\win32\window_tab_close.zig',
            'test\win32\low-power-render.ps1'
        )
    },
    # T1950: the probe the user runs inside a Remote Desktop session. Its
    # numbers are the evidence that session work is judged by, so a CLI or log
    # format change that silently zeroes them (its first draft printed 0/12
    # echo samples over a wrong flag) must re-run this.
    [pscustomobject]@{
        Name   = 'rdp-perf-probe'
        Script = 'test\win32\rdp-perf-probe.ps1'
        Stamp  = 'test\win32\rdp-perf-probe.stamp.json'
        Covers = @(
            'scripts\rdp-perf-probe.ps1',
            'src\renderer\low_power.zig',
            'src\renderer\OpenGL.zig',
            'test\win32\rdp-perf-probe.ps1'
        )
    },
    # T1951: over Remote Desktop the expensive effects go off by themselves
    # and come back live on the console. The unit tests own which keys swap
    # and the user-set rule; this row owns the claim that a launch, a live
    # switch either way and a user override reach the open window.
    [pscustomobject]@{
        Name   = 'remote-effects'
        Script = 'test\win32\remote-effects.ps1'
        Stamp  = 'test\win32\remote-effects.stamp.json'
        Covers = @(
            'src\apprt\win32\remote_session.zig',
            'src\config\remote_effects.zig',
            'test\win32\remote-effects.ps1'
        )
    },
    # T1899: a pane's own progress light - the ring circling a busy pane and
    # the percentage line - driven by a real OSC 9;4 stream and read off the
    # window's paint. The unit tests own the ring maths; this row owns the
    # claim that a report reaches the pane, moves, turns red, and goes dark.
    [pscustomobject]@{
        Name   = 'pane-busy-light'
        Script = 'test\win32\pane-busy-light.ps1'
        Stamp  = 'test\win32\pane-busy-light.stamp.json'
        Covers = @(
            'src\apprt\win32\window_overlays.zig',
            'src\apprt\win32\chrome_comp.zig',
            'src\apprt\win32\busy_light.zig',
            'src\apprt\win32\PaneDesk.zig',
            # T2897: the ring's turn is proven by its tick's own frame count.
            'src\apprt\win32\paint_probe.zig',
            'test\win32\pane-busy-light.ps1',
            # T3482: the lights sink the ring is uploaded through (lightsSinkUpload) lives here.
            'src\apprt\win32\window_desk_paint.zig'
        )
    },
    # T2909: the busy light and the sidebar sheen move only in the window in
    # use (Mac `WindowInUse.animates`); another window brought forward stills
    # them, and bringing it back starts them again.
    [pscustomobject]@{
        Name   = 'window-in-use'
        Script = 'test\win32\window-in-use.ps1'
        Stamp  = 'test\win32\window-in-use.stamp.json'
        Covers = @(
            'src\apprt\win32\window_overlays.zig',
            'src\apprt\win32\window_active.zig',
            'test\win32\window-in-use.ps1'
        )
    },
    # T2912: a minimized or covered window holds its title (lands on show or
    # every 5 s), while `+list` reports the held title at once.
    [pscustomobject]@{
        Name   = 'hidden-title'
        Script = 'test\win32\hidden-title.ps1'
        Stamp  = 'test\win32\hidden-title.stamp.json'
        Covers = @(
            'src\apprt\win32\held_title.zig',
            'test\win32\hidden-title.ps1',
            # T3486: the held-title timer and its landing (armHeldTitleTimer, landHeldTitle) live here.
            'src\apprt\win32\window_titles.zig'
        )
    },
    # T3298: output to a pane that is not drawing (minimized, or paced behind
    # another window) does not wake its renderer once per output batch; the
    # coalescing flag is cleared only when a frame is built.
    [pscustomobject]@{
        Name   = 'hidden-wake'
        Script = 'test\win32\hidden-wake.ps1'
        Stamp  = 'test\win32\hidden-wake.stamp.json'
        Covers = @(
            'src\renderer\Thread.zig',
            'src\renderer\wake_coalesce.zig',
            'test\win32\hidden-wake.ps1'
        )
    },
    # T2913: a git-status viewer in a minimized or covered window runs no git
    # and catches up once on show; a hidden page draws no frames (GIFs hold).
    [pscustomobject]@{
        Name   = 'hidden-viewer'
        Script = 'test\win32\hidden-viewer.ps1'
        Stamp  = 'test\win32\hidden-viewer.stamp.json'
        Covers = @(
            'src\apprt\win32\hidden_poll.zig',
            'test\win32\hidden-viewer.ps1'
        )
    },
    # T4515: a polling web page in a viewer keeps polling after the pane is
    # suspended and woken - minimized, session locked, and with a request in
    # flight across the sleep (T3035's sleep gate is the code under test).
    [pscustomobject]@{
        Name   = 'viewer-poll-resume'
        Script = 'test\win32\viewer-poll-resume.ps1'
        Stamp  = 'test\win32\viewer-poll-resume.stamp.json'
        Covers = @(
            'src\apprt\win32\viewer_suspend.zig',
            'test\win32\viewer-poll-resume.ps1'
        )
    },
    # T3245: a viewer loading its document and every resource from a slow
    # path never stalls the window's message loop (the reads run on workers,
    # the requests parked on their deferrals); the inline control must stall.
    [pscustomobject]@{
        Name   = 'viewer-slow-path'
        Script = 'test\win32\viewer-slow-path.ps1'
        Stamp  = 'test\win32\viewer-slow-path.stamp.json'
        Covers = @(
            'src\apprt\win32\ViewerResourceServe.zig',
            'src\apprt\win32\ViewerDocumentRead.zig',
            'src\apprt\win32\viewer_slow_path.zig',
            'test\win32\viewer-slow-path.ps1'
        )
    },
    # T1832: a window's own gradient - `+new-window --color=random`, the New
    # Window action, and the seed surviving a restart. The unit tests own the
    # palette maths; this row owns the claim that the right windows get one, the
    # terminals keep their theme, and a restore brings the same gradient back.
    [pscustomobject]@{
        Name   = 'desk-variant'
        Script = 'test\win32\desk-variant.ps1'
        Stamp  = 'test\win32\desk-variant.stamp.json'
        Covers = @(
            'src\apprt\win32\window_overlays.zig',
            'src\apprt\win32\chrome_comp.zig',
            'src\apprt\win32\desk_palette.zig',
            'src\apprt\win32\PaneDesk.zig',
            'src\apprt\win32\mac_layout_blob.zig',
            'test\win32\desk-variant.ps1'
        )
    },
    # T1579: a terminal pane is a child window and never hears WM_DPICHANGED
    # or WM_SETTINGCHANGE; the top-level window forwards both. The unit tests
    # own the rule for what each pane is owed; this row owns the claim that a
    # DPI change actually changes the grid's font in every pane.
    [pscustomobject]@{
        Name   = 'dpi-change'
        Script = 'test\win32\dpi-change.ps1'
        Stamp  = 'test\win32\dpi-change.stamp.json'
        Covers = @(
            'src\apprt\win32\window_broadcast.zig',
            'test\win32\dpi-change.ps1',
            # T3486: the WM_DPICHANGED handler and its pane fan-out (handleDpiChanged, forwardToPanes) live here.
            'src\apprt\win32\window_titles.zig'
        )
    },
    # The composited capture (T778) is a SEAM, not a feature: `split-divider`'s
    # cross-pane scan and anything that follows it read the product through it,
    # and a composite that placed a pane a few pixels off - or stopped placing
    # one at all - would not fail obviously anywhere. It would just quietly
    # agree with whatever it was asked. Same argument as the hover-capture row
    # below, and the same answer: tie the seam's own harness to the seam, which
    # here is the placement the app reports as well as the harness that reads
    # it.
    [pscustomobject]@{
        Name   = 'window-composite'
        Script = 'test\win32\window-composite.ps1'
        Stamp  = 'test\win32\window-composite.stamp.json'
        Covers = @(
            'src\apprt\win32\chrome_comp.zig',
            'src\apprt\win32\ipc_capture.zig',
            'test\win32\lib\WindowComposite.ps1',
            'test\win32\lib\PaneCapture.ps1',
            'test\win32\window-composite.ps1'
        )
    },
    # Per-pixel alpha (T1787): a translucent window shows the desktop through
    # the terminal background while text and chrome stay opaque. The rule that
    # keeps GDI chrome from painting invisible is `chrome_alpha`; a change to
    # it that let untouched pixels overwrite the caption, or painted pixels stay
    # transparent, compiles and unit-tests green and is only visible in DWM's
    # composite - which is what this harness reads, on the input desktop.
    [pscustomobject]@{
        Name   = 'translucent-window'
        Script = 'test\win32\translucent-window.ps1'
        Stamp  = 'test\win32\translucent-window.stamp.json'
        Covers = @(
            'src\apprt\win32\chrome_alpha.zig',
            'test\win32\translucent-window.ps1'
        )
    },
    # background-opacity on reload (T1789): an open window follows a config
    # reload into (and out of) translucency, and keeps the user's opacity
    # toggle across it. `opacity_mode` is the rule; whether the app actually
    # re-applies it on reload is only visible to a running app, which this
    # harness drives on the background desktop.
    [pscustomobject]@{
        Name   = 'opacity-reload'
        Script = 'test\win32\opacity-reload.ps1'
        Stamp  = 'test\win32\opacity-reload.stamp.json'
        Covers = @(
            'src\apprt\win32\opacity_mode.zig',
            'test\win32\opacity-reload.ps1',
            # T3465: syncTranslucency/setTranslucent - the app actually
            # re-applying the rule on reload - left Window.zig for this plane.
            'src\apprt\win32\window_chrome_theme.zig'
        )
    },
    # background-blur (T1788): the acrylic system backdrop behind a translucent
    # window. `blur_backdrop` decides acrylic vs the accent fallback and is
    # unit-tested; whether DWM actually BLURS what shows through is only
    # visible in its composite, on the input desktop. ADVISORY until a run can
    # tell the user is away (T1794): this harness drew over a fullscreen game
    # on 2026-09-27, and go.md forbids input-desktop runs while the user is
    # present. T1808 runs it once T1794 can tell, and drops `Advisory`.
    [pscustomobject]@{
        Name     = 'background-blur'
        Script   = 'test\win32\background-blur.ps1'
        Stamp    = 'test\win32\background-blur.stamp.json'
        Advisory = $true
        KnownBlockedBy = 'T1808'
        Covers   = @(
            'src\apprt\win32\blur_backdrop.zig',
            'test\win32\background-blur.ps1'
        )
    },
    # The hovered-frame capture is the ONLY way any script can photograph a
    # hover fill off the background desktop (T282), and it is a seam nothing
    # else exercises: four scripts consume it, none of them would fail
    # obviously if it started handing back the wrong frame. That is not
    # hypothetical - T845 is exactly that, a capture that returned the
    # UN-hovered frame about one run in ten and reported success, so the fill
    # assertions in pane-banner.ps1 read a correct build as a dead button. This
    # row ties the seam's own harness to the seam.
    [pscustomobject]@{
        Name   = 'hover-capture'
        Script = 'test\win32\hover-capture.ps1'
        Stamp  = 'test\win32\hover-capture.stamp.json'
        Covers = @(
            'src\apprt\win32\ipc_hover.zig',
            'src\apprt\win32\hover_capture.zig',
            'test\win32\lib\HoverCapture.ps1',
            'test\win32\hover-capture.ps1'
        )
    },
    # T1015: lib\ChromeGeometry.ps1 is the one place a script learns where the
    # win32 chrome is (T257), and twelve GUI scripts index their pixel probes
    # with it. Nothing ran it on an edit: the corpus sweeps cover it by
    # wildcard and read its text. tab-strip.ps1 is its widest consumer - the
    # derived metrics, DIP rounding, the published regions and the measured
    # extents - so a helper that stopped modelling the app fails here first.
    # T1921: it also covers the pure modules that PLACE the strip - the caption
    # band it sits in, the tab/button geometry, the tab outline and the strip's
    # icon buttons. Narrow-only coverage let a layout change (T1900's elevated
    # default) turn this harness red with nobody due to run it. All four change
    # a handful of times a month, so the row is not always-due. Window.zig (the
    # painter, edited constantly) stays out, and the elevated layout under the
    # strip is pane-sidebar-elevated.ps1's row: this script pins the flat style.
    [pscustomobject]@{
        Name   = 'tab-strip'
        Script = 'test\win32\tab-strip.ps1'
        Stamp  = 'test\win32\tab-strip.stamp.json'
        Covers = @(
            'src\apprt\win32\chrome_comp.zig',
            'src\apprt\win32\caption_layout.zig',
            'src\apprt\win32\tab_strip_layout.zig',
            'src\apprt\win32\tab_shape.zig',
            'src\apprt\win32\icon_button.zig',
            'test\win32\lib\ChromeGeometry.ps1',
            'test\win32\tab-strip.ps1',
            # T3487: paintIconButton, which paints the strip close and new-tab buttons live here.
            'src\apprt\win32\window_caption.zig',
            # T3488: paintTabBar, the tab strip painter, lives here.
            'src\apprt\win32\window_tab_bar_paint.zig',
            # T3490: handleTabBarClick and handleTabBarMouseMove, the strip's clicks and hover.
            'src\apprt\win32\window_tab_bar_input.zig',
            # T4549: the strip's buttons are painted by the shared chrome button.
            'src\apprt\win32\chrome_button.zig',
            'src\apprt\win32\chrome_button_paint.zig'
        )
    },
    # T4549: the one shared chrome button - the strip's "+", chevron, menu and
    # tab close at rest and hovered: no rest fill, a rounded inset hover fill,
    # one glyph colour through every state and across every button.
    [pscustomobject]@{
        Name   = 'chrome-button'
        Script = 'test\win32\chrome-button.ps1'
        Stamp  = 'test\win32\chrome-button.stamp.json'
        Covers = @(
            'src\apprt\win32\chrome_button.zig',
            'src\apprt\win32\chrome_button_paint.zig',
            'src\apprt\win32\icon_button.zig',
            'src\apprt\win32\window_tab_bar_paint.zig',
            'test\win32\lib\HoverCapture.ps1',
            'test\win32\chrome-button.ps1'
        )
    },
    # T4550: the sidebar's buttons (toggle, header +, all-windows, rail +, a
    # header's hover x and +) are the shared button - no fill at rest, the
    # strip "+"'s hover step, rounded and inset, its size - in the GDI and
    # composited chrome at 1.0 and 1.5 scale.
    [pscustomobject]@{
        Name   = 'sidebar-button'
        Script = 'test\win32\sidebar-button.ps1'
        Stamp  = 'test\win32\sidebar-button.stamp.json'
        Covers = @(
            'src\apprt\win32\chrome_button.zig',
            'src\apprt\win32\chrome_button_paint.zig',
            'src\apprt\win32\sidebar_paint_tiles.zig',
            'src\apprt\win32\sidebar_paint_heads.zig',
            'src\apprt\win32\sidebar_paint_rows.zig',
            'test\win32\lib\HoverCapture.ps1',
            'test\win32\sidebar-button.ps1'
        )
    },
    # T4554: single-window mode offers no "only this window" scope button -
    # the list is always every workspace's and the + takes the button's slot -
    # and separate mode still has it.
    [pscustomobject]@{
        Name   = 'sidebar-single-scope'
        Script = 'test\win32\sidebar-single-scope.ps1'
        Stamp  = 'test\win32\sidebar-single-scope.stamp.json'
        Covers = @(
            'src\apprt\win32\pane_sidebar_scope.zig',
            'src\apprt\win32\sidebar_lifecycle.zig',
            'test\win32\sidebar-single-scope.ps1'
        )
    },
    # T4551: the pane header's (i), ..., maximize and close are the shared
    # button - no fill at rest, one hover step, rounded and inset, the compact
    # size, and the (i) in its neighbours' grey - GDI and composited chrome at
    # 1.0 and 1.5 scale.
    [pscustomobject]@{
        Name   = 'pane-header-button'
        Script = 'test\win32\pane-header-button.ps1'
        Stamp  = 'test\win32\pane-header-button.stamp.json'
        Covers = @(
            'src\apprt\win32\chrome_button.zig',
            'src\apprt\win32\chrome_button_paint.zig',
            'src\apprt\win32\window_pane_header.zig',
            'test\win32\lib\HoverCapture.ps1',
            'test\win32\pane-header-button.ps1'
        )
    },
    # T4557: the viewer's nav bar and find card buttons are the shared button -
    # no fill at rest, a visible rounded inset standard-size fill on hover
    # (shaded off the glass band's real colour on the nav bar), one ink, and a
    # dimmer never-lit glyph when disabled - GDI and composited chrome.
    [pscustomobject]@{
        Name   = 'viewer-bar-button'
        Script = 'test\win32\viewer-bar-button.ps1'
        Stamp  = 'test\win32\viewer-bar-button.stamp.json'
        Covers = @(
            'src\apprt\win32\chrome_button.zig',
            'src\apprt\win32\chrome_button_paint.zig',
            'src\apprt\win32\ViewerNavBar.zig',
            'src\apprt\win32\ViewerFindBar.zig',
            'src\apprt\win32\viewer_find.zig',
            'test\win32\lib\HoverCapture.ps1',
            'test\win32\viewer-bar-button.ps1'
        )
    },
    # T1015: lib\paint-blocks.ps1 is color-contrast.ps1's fixture - it paints
    # the whole pane one color class at a time - and nothing else loads it.
    [pscustomobject]@{
        Name   = 'color-contrast'
        Script = 'test\win32\color-contrast.ps1'
        Stamp  = 'test\win32\color-contrast.stamp.json'
        Covers = @(
            'test\win32\lib\paint-blocks.ps1',
            'test\win32\color-contrast.ps1'
        )
    },
    # T1015: lib\PaneIdle.ps1 (pane-shell idle waits, the close-confirm dialog)
    # is called by this harness alone - readonly-badge.ps1 dot-sources it and
    # calls nothing in it, so it is not a consumer.
    [pscustomobject]@{
        Name   = 'chooser-close-chord'
        Script = 'test\win32\chooser-close-chord.ps1'
        Stamp  = 'test\win32\chooser-close-chord.stamp.json'
        Covers = @(
            'test\win32\lib\PaneIdle.ps1',
            'test\win32\chooser-close-chord.ps1'
        )
    },
    # The loop's own continuation mechanism, and a harness with a history of
    # crying wolf (T483): its section B once flaked 1-in-3, so an edit to it
    # that nobody re-runs is exactly the "trusted from memory" gap T783 closes.
    # The helper it tests lives in the plugin cache OUTSIDE this repo, so the
    # row can only cover the script itself - the D-section arms are what tie
    # the cache copy to its source repo.
    [pscustomobject]@{
        Name   = 'reset-context'
        Script = 'test\win32\reset-context.ps1'
        Stamp  = 'test\win32\reset-context.stamp.json'
        Covers = @(
            'test\win32\reset-context.ps1'
        )
    },
    # The CLI's flag-rejection contract (T489): every field-parsing verb
    # routes its unknown/misvalued flags through args.zig's reporter, and
    # nothing in the P1-P3 floor ever types a MISTYPED flag - a regression
    # here reads as scripts quietly doing the wrong thing, which is the
    # silent-ignore disease the task existed for. The row stays on the two
    # ENGINES - args.zig for the field-parsing verbs, verb_flags.zig for the
    # forwarding ones (T852) - rather than all of src\cli: per-verb wiring is
    # pinned by the none-lane unit tests the floor already runs.
    [pscustomobject]@{
        Name   = 'cli-unknown-flag'
        Script = 'test\win32\cli-unknown-flag.ps1'
        Stamp  = 'test\win32\cli-unknown-flag.stamp.json'
        Covers = @(
            'src\cli\args.zig',
            'src\cli\verb_flags.zig',
            'src\cli\stdio.zig',
            'test\win32\cli-unknown-flag.ps1'
        )
    },
    # The window-name env export (T492): panes of AUTO-named windows carry
    # $GHOZTTY_WINDOW_NAME, which nothing in the P1-P3 floor reads back out of
    # a pane's shell. The bake lives inside src\apprt\win32\Surface.zig's init,
    # which is deliberately NOT covered - that file moves for reasons that have
    # nothing to do with env bakes, and a gate that launches a multi-window GUI
    # harness on every Surface edit is the noise T783 warns about. The row
    # covers the script itself (the reset-context precedent).
    [pscustomobject]@{
        Name   = 'window-name-env'
        Script = 'test\win32\window-name-env.ps1'
        Stamp  = 'test\win32\window-name-env.stamp.json'
        Covers = @(
            'test\win32\window-name-env.ps1'
        )
    },
    # claude-code-fullscreen (T1801): CLAUDE_CODE_NO_FLICKER=1 in local and
    # persistence panes, never in a cross-machine one, and every explicit
    # choice (env, %USERPROFILE% settings `tui`, config env, the option)
    # wins. The code is a few lines of src\Surface.zig, which is far too hot
    # a file to cover (every edit would make this due); the unit tests pin
    # the decision, and this row pins the harness.
    [pscustomobject]@{
        Name   = 'claude-fullscreen-env'
        Script = 'test\win32\claude-fullscreen-env.ps1'
        Stamp  = 'test\win32\claude-fullscreen-env.stamp.json'
        Covers = @(
            'test\win32\claude-fullscreen-env.ps1'
        )
    },
    # The app-side half of the user-environment merge (T1972): an exec pane -
    # persistence off, or a restore that fell back because the local agent was
    # not reachable - must get the user's registry PATH like an agent pane
    # does. The merge itself is user_env.zig; the call site is the win32
    # Surface's defaultTermioEnv.
    [pscustomobject]@{
        Name   = 'exec-user-env'
        Script = 'test\win32\exec-user-env.ps1'
        Stamp  = 'test\win32\exec-user-env.stamp.json'
        Covers = @(
            'test\win32\exec-user-env.ps1',
            'src\os\user_env.zig'
        )
    },
    # The `+agent-setup` verb and the pane env var that points at it (T2605):
    # the only end-to-end proof that an agent in a pane can find, print and
    # install the bundled skill with no web, and that the hint reaches both
    # an agent-backed and an exec pane.
    [pscustomobject]@{
        Name   = 'agent-setup'
        Script = 'test\win32\agent-setup.ps1'
        Stamp  = 'test\win32\agent-setup.stamp.json'
        Covers = @(
            'test\win32\agent-setup.ps1',
            'src\cli\agent_setup.zig',
            'src\apprt\win32\agent_home.zig'
        )
    },
    # Shell-integration detection + the agent argv delivery (T151, T513):
    # detectShell's Windows spellings (.exe suffix, full paths, mixed case)
    # are proven end-to-end only by this harness — the none-lane unit tests
    # pin the table, but nothing else in the floor opens an agent-backed pane
    # and reads the child's command line back. The row stays on
    # shell_integration.zig (the subject) rather than all of src\termio:
    # Exec.zig moves for reasons that have nothing to do with detection.
    [pscustomobject]@{
        Name   = 'agent-shell-integration'
        Script = 'test\win32\agent-shell-integration.ps1'
        Stamp  = 'test\win32\agent-shell-integration.stamp.json'
        Covers = @(
            'src\termio\shell_integration.zig',
            'test\win32\agent-shell-integration.ps1'
        )
    },
    # The GUI launch-command path (T104, T487, T514): -e / --command= / a
    # config `command`, incl. the bare-shell-as-shell-choice forwarding. The
    # row stays on the harness itself: the code under test lives in core
    # src\Surface.zig, which moves for a hundred reasons this 4-minute GUI
    # harness cannot see, so covering it there would wedge every core edit.
    # An edit to the harness (or its assertions) must re-prove itself, which
    # before this row nothing required.
    [pscustomobject]@{
        Name   = 'gui-launch-command'
        Script = 'test\win32\gui-launch-command.ps1'
        Stamp  = 'test\win32\gui-launch-command.stamp.json'
        Covers = @(
            'test\win32\gui-launch-command.ps1'
        )
    },
    # Windows paths and URLs as LINKS in a pane (T757), and the gestures that
    # select one (T802's double-click arms). The regex half is pinned
    # exhaustively in the none lane; what only this harness can answer is what
    # the surface selects when clicked. The row covers the URL regex — the one
    # source file whose edits change this script's verdict and nothing else —
    # plus the harness itself. Deliberately NOT core src\Surface.zig: it moves
    # for a hundred reasons a 4-minute GUI harness cannot see (same call the
    # gui-launch-command row makes).
    [pscustomobject]@{
        Name   = 'terminal-link-paths'
        Script = 'test\win32\terminal-link-paths.ps1'
        Stamp  = 'test\win32\terminal-link-paths.stamp.json'
        Covers = @(
            'src\config\url.zig',
            'src\surface_mouse.zig',
            'src\apprt\win32\app_launch.zig',
            'src\apprt\win32\terminal_link.zig',
            'src\apprt\win32\terminal_link_target.zig',
            'test\win32\terminal-link-paths.ps1'
        )
    },
    # A printed URL rewritten in the same cells under a resting pointer
    # (T4687): no click may open an address other than the one the hover bubble
    # shows. Not core src\Surface.zig, for the reason in the row below.
    [pscustomobject]@{
        Name   = 'link-rewrite'
        Script = 'test\win32\link-rewrite.ps1'
        Stamp  = 'test\win32\link-rewrite.stamp.json'
        Covers = @(
            'src\surface_mouse.zig',
            'src\apprt\win32\terminal_link.zig',
            'test\win32\link-rewrite.ps1'
        )
    },
    # What one mouse move costs the GUI thread over a pane holding a 1 MB
    # unbroken line (T3226, T3064's criterion 2): the link check on hover
    # must not scale with the line. Covers the per-link modifier gate T3064
    # added (input\Link.zig `allowsMods`); the default Windows hover now
    # matches without Ctrl (T4677). Deliberately NOT core src\Surface.zig or
    # terminal\Screen.zig (the soft-wrap walk cap): both move for a hundred
    # reasons a 2-minute GUI harness cannot see, as the row above says.
    [pscustomobject]@{
        Name   = 'link-hover-cost'
        Script = 'test\win32\link-hover-cost.ps1'
        Stamp  = 'test\win32\link-hover-cost.stamp.json'
        Covers = @(
            'src\input\Link.zig',
            'src\surface_mouse.zig',
            'test\win32\link-hover-cost.ps1'
        )
    },
    # The agent-integration first-run + plugin migration (T870) and the
    # Agent Integrations management window (T871): the prompts, the
    # off-thread install/probe marshalling, the migration's uninstall-first
    # ordering and the dialog's row actions are proven end-to-end only by
    # this harness — the unit lanes pin the pure pieces (service, migration
    # module, manifest parse, row derivation) but nothing else in the floor
    # launches the GUI with an unanswered state file. The row stays on the
    # flow modules; the shared components underneath (RuntimeIntegration,
    # hook specs) move under their own unit tests.
    [pscustomobject]@{
        Name   = 'claude-integration'
        Script = 'test\win32\claude-integration.ps1'
        Stamp  = 'test\win32\claude-integration.stamp.json'
        Covers = @(
            'src\apprt\win32\AgentIntegration.zig',
            'src\apprt\win32\AgentIntegrationsDialog.zig',
            'src\apprt\win32\agent_integrations_vm.zig',
            'src\apprt\win32\claude_plugin_migration.zig',
            'src\apprt\win32\claude_setup.zig',
            'test\win32\claude-integration.ps1'
        )
    },
    # The agent-integration ENGINE end-to-end (T872): install idempotence,
    # staleness, the typed refusals, rollback, the shared-banner refcount,
    # uninstall exactness and the migration's script-ownership rules, driven
    # through the real app over the debug-only `agent-integration` IPC seam.
    # The unit lanes pin every component in tempdirs; what only this harness
    # proves is that the APP wires them together behind the sandbox seams —
    # so the row covers the component/service modules the claude-integration
    # row deliberately leaves to unit tests, plus the seam itself.
    [pscustomobject]@{
        Name   = 'agent-integrations'
        Script = 'test\win32\agent-integrations.ps1'
        Stamp  = 'test\win32\agent-integrations.stamp.json'
        Covers = @(
            'src\apprt\win32\ipc_agent_integration.zig',
            'src\apprt\win32\agent_integration_service.zig',
            'src\apprt\win32\RuntimeIntegration.zig',
            'src\apprt\win32\runtime_probe.zig',
            'src\apprt\win32\runtime_agent.zig',
            'src\apprt\win32\BannerScriptInstaller.zig',
            'src\apprt\win32\SkillComponent.zig',
            'src\apprt\win32\HookComponent.zig',
            'src\apprt\win32\ClaudeHookSpec.zig',
            'src\apprt\win32\CopilotHookSpec.zig',
            'src\apprt\win32\hook_scripts.zig',
            'src\apprt\win32\managed_marker.zig',
            'src\apprt\win32\managed_file.zig',
            'src\apprt\win32\claude_plugin_manifest.zig',
            'test\win32\agent-integrations.ps1'
        )
    },
    # The tracker CLI itself (T892). `scripts\parity-tasks.ps1` is what the loop
    # picks work with and what the dashboard writes through, and NOTHING in the
    # zig lanes or the P1-P3 floor executes a line of it - its only proof is
    # this harness. A silent regression here does not show up as a red test, it
    # shows up as the loop taking the wrong task or a status flip going
    # unrecorded, which is exactly the class of defect T564 and T892 exist to
    # stop. The task DIRECTORY is deliberately not covered: 200 task files move
    # every day for reasons the CLI's behaviour cannot notice.
    [pscustomobject]@{
        Name   = 'parity-tasks'
        Script = 'test\win32\parity-tasks-seat.ps1'
        Stamp  = 'test\win32\parity-tasks-seat.stamp.json'
        Covers = @(
            'scripts\parity-tasks.ps1',
            # T1474: `next`'s ROT: lines and `rot-scan` (section W).
            'scripts\lib\CardRot.ps1',
            # T1560: `next`'s VERIFY: line and stale-scan's verify pass (section Y).
            'scripts\lib\TaskVerify.ps1',
            # T3952: `next`'s night-window re-queue and its CLI (section P0h).
            'scripts\lib\NightWindow.ps1',
            'scripts\night-window.ps1',
            # T4204: the display wake and its holder (section P0k).
            'scripts\night-window-hold.ps1',
            # T4412: the GPU-busy gate and the film refusal (section P0l).
            'scripts\lib\GpuBusy.ps1',
            'test\win32\parity-tasks-seat.ps1'
        )
    },
    # The cross-lane claim ledger (T1981). Two loop lanes in two worktrees
    # pick work and mint ids through `scripts\parity-tasks.ps1`, and the only
    # thing keeping them off each other's task is `scripts\lib\LoopLedger.ps1`.
    # Its failure mode is silent - two lanes building the same fix, or two
    # tasks filed under one id - and nothing else races two lanes, so this
    # harness (with its ledger-off negative control) is its only proof.
    # The one Linux entry point (T3329): every refusal that keeps WSL from
    # booting on a short box or from a Windows lane, and the argv path that a
    # param() block silently broke. Its harness never boots WSL. Since T3721
    # also the -KeepRunning lease and -Release (section L), and open.ps1's
    # -NoLease that keeps a person's VM out of a lane's reach.
    [pscustomobject]@{
        Name   = 'wsl-run'
        Script = 'test\linux\wsl-run-guard.ps1'
        Stamp  = 'test\linux\wsl-run-guard.stamp.json'
        Covers = @(
            'scripts\linux\wsl-run.ps1',
            'scripts\lib\WslLease.ps1',
            'scripts\lib\MachineLock.ps1',
            'scripts\linux\open.ps1',
            'test\linux\wsl-run-guard.ps1'
        )
    },
    [pscustomobject]@{
        Name   = 'parity-tasks-lanes'
        Script = 'test\win32\parity-tasks-lanes.ps1'
        Stamp  = 'test\win32\parity-tasks-lanes.stamp.json'
        Covers = @(
            'scripts\lib\LoopLedger.ps1',
            'scripts\parity-tasks.ps1',
            'test\win32\parity-tasks-lanes.ps1'
        )
    },
    # One supervisor, marker and name set per loop lane, and lane A alone
    # publishing and delivering (T1984). Its failure modes are all silent: lane
    # B's watchdog exits on lane A's mutex and the lane has no supervisor, lane
    # B's claim closes lane A's window as a "duplicate", or two lanes race a
    # release tag. Only a real second worktree shows any of them.
    [pscustomobject]@{
        Name   = 'loop-lanes'
        Script = 'test\win32\loop-lanes.ps1'
        Stamp  = 'test\win32\loop-lanes.stamp.json'
        Covers = @(
            'scripts\lib\LoopLane.ps1',
            'scripts\go-loop-watchdog.ps1',
            'scripts\go-loop-boot.ps1',
            'scripts\go-loop-exec.ps1',
            'scripts\go-loop-health.ps1',
            'scripts\daily-publish.ps1',
            'scripts\publish-windows-tag.ps1',
            'scripts\upgrade-ghoztty-windows.ps1',
            'scripts\launch-upgrade.ps1',
            'scripts\deliver-windows-build.ps1',
            'scripts\morning-owner.ps1',
            'scripts\task-dashboard.js',
            'test\win32\loop-lanes.ps1'
        )
    },
    # The box-wide timing and floor locks two loop lanes take turns on (T1982).
    # A broken hook fails open - every timing script still runs, just beside
    # the other lane's compile - so nothing red would ever say so; this harness
    # (with its lock-off negative control) is the only proof the wait happens.
    [pscustomobject]@{
        Name   = 'machine-lock'
        Script = 'test\win32\machine-lock.ps1'
        Stamp  = 'test\win32\machine-lock.stamp.json'
        Covers = @(
            'scripts\lib\MachineLock.ps1',
            'test\win32\lib\CleanSlate.ps1',
            'scripts\harness-floor.ps1',
            'scripts\floor-lane.ps1',
            'test\win32\machine-lock.ps1'
        )
    },
    # When the Mac side's main is read into the Windows queue (T2260). A broken
    # due-check fails quiet - main moves, nothing says INTAKE DUE, and Mac work
    # waits a day again - so only this harness's fixture proves it can say due.
    # The crash intake (T4106). Its failure is silent the same way: a dedupe
    # that breaks files the same crash twice, a regression check that breaks
    # never reopens anything - only the fixture tracker in this harness shows it.
    [pscustomobject]@{
        Name   = 'crash-intake'
        Script = 'test\win32\crash-intake.ps1'
        Stamp  = 'test\win32\crash-intake.stamp.json'
        Covers = @(
            'scripts\crash-intake.ps1',
            'test\win32\crash-intake.ps1'
        )
    },
    [pscustomobject]@{
        Name   = 'main-intake'
        Script = 'test\win32\main-intake.ps1'
        Stamp  = 'test\win32\main-intake.stamp.json'
        Covers = @(
            'scripts\main-intake.ps1',
            'test\win32\main-intake.ps1'
        )
    },
    # The decisions CLI (T566), for the same reason as the row above: nothing
    # in the zig lanes or the P1-P3 floor executes a line of
    # `scripts\parity-decisions.ps1`, and its failure mode is not a red test
    # but a decision the USER reads - the one audience that cannot check it
    # against the code. `scripts\parity-tasks.ps1` is deliberately NOT covered
    # here even though it carries the relay: the `gate-negatives` row below
    # already fires on every edit to it, and its DECISION PROBLEMS registry row
    # points at this harness, so the relay has a guard without a third harness
    # falling due on every tracker change.
    [pscustomobject]@{
        Name   = 'parity-decisions'
        Script = 'test\win32\parity-decisions.ps1'
        Stamp  = 'test\win32\parity-decisions.stamp.json'
        Covers = @(
            'scripts\parity-decisions.ps1',
            'test\win32\parity-decisions.ps1'
        )
    },
    # The two gates every turn runs, held to the rule that a gate must be
    # SHOWN to fail (T1133). Deliberately overlapping the `go-loop` and
    # `parity-tasks` rows above: those two ask "does this script still work?",
    # and this one asks the different question "can each of its refusals still
    # go red, and is every condition it reports demonstrated somewhere?". An
    # edit that adds a report to either gate must therefore re-run this and
    # register the new condition, which is the whole point - three checks in
    # one month turned out to be unable to fail, and nothing was obliged to
    # notice.
    [pscustomobject]@{
        Name   = 'gate-negatives'
        Script = 'test\win32\gate-negatives.ps1'
        Stamp  = 'test\win32\gate-negatives.stamp.json'
        Covers = @(
            'scripts\parity-tasks.ps1',
            'scripts\go-loop-exec.ps1',
            'scripts\ci-status.ps1',
            'scripts\lib\DigestState.ps1',
            'test\win32\gate-negatives.ps1'
        )
    },
    # The on-demand test client (T359). `remote-test-client` is built by its own
    # zig step and by nothing the default build reaches, so six acceptance
    # scripts produce it themselves through lib\TestClient.ps1. Nothing in the
    # P1-P3 floor or the zig lanes runs a line of that helper, and its failure
    # mode is quiet: the client is simply absent again, and the scripts that
    # need it go back to failing on a precondition that reads like a product
    # bug. The six consumers are deliberately NOT covered - they move for agent
    # and session reasons this helper cannot see; section E re-derives the
    # consumer list from the tree on every run, so a seventh is caught without
    # a row here.
    [pscustomobject]@{
        Name   = 'test-client'
        Script = 'test\win32\test-client-build.ps1'
        Stamp  = 'test\win32\test-client-build.stamp.json'
        Covers = @(
            'test\win32\lib\TestClient.ps1',
            'test\win32\test-client-build.ps1'
        )
    },
    # The dashboard (T505): its detached server keeps serving whatever code it
    # was started with, so a page or server edit that broke the app stays "up"
    # and is only ever met by the user. Nothing in the P1-P3 floor touches it.
    # scripts\task-dashboard.ps1 (the launcher) is covered since T1701: its
    # section I runs the launcher's -NoPane server start under captured output,
    # where a spawn that leaks the caller's pipe hangs the caller. The pane
    # half of the launcher stays unexercised here.
    [pscustomobject]@{
        Name   = 'task-dashboard'
        Script = 'test\win32\task-dashboard.ps1'
        Stamp  = 'test\win32\task-dashboard.stamp.json'
        Covers = @(
            'scripts\task-dashboard.js',
            'scripts\task-dashboard.page.html',
            'scripts\task-dashboard.ps1',
            'test\win32\task-dashboard.ps1'
        )
    },
    # The dashboard's DOM level (T565): the page's 74k of inline JS, driven in a
    # real browser. The HTTP harness above proves the script PARSES; only this
    # one proves a button still does what it says. It shares the page and the
    # server with that guard on purpose - either harness going stale over a
    # dashboard edit is worth saying out loud, and they answer different
    # questions about the same file.
    [pscustomobject]@{
        Name   = 'dashboard-dom'
        Script = 'test\win32\dashboard-dom.ps1'
        Stamp  = 'test\win32\dashboard-dom.stamp.json'
        Covers = @(
            'scripts\task-dashboard.page.html',
            'scripts\task-dashboard.js',
            'test\win32\dashboard-dom.ps1',
            'test\win32\lib\dashboard-stub-server.js',
            'test\win32\lib\dashboard-dom-selftest.js'
        )
    },
    # The shared "count a record that might not be there" helper (T617). Its
    # whole value is one PS 5.1 edge - @($null.field).Count is 1 - and a change
    # that quietly reintroduced it would not fail anywhere loudly: the fixtures
    # using it would go on passing, and would start lying in exactly the way
    # that cost six days. Nothing in the P1-P3 floor reaches it.
    # The perf baseline's CPU reader and idle-CPU compare (T3111). The reader
    # read CreateTime as kernel time for three baselines and the compare let
    # a 7x idle rise pass; both are pure and nothing else runs them.
    [pscustomobject]@{
        Name   = 'perf-baseline-reader'
        Script = 'test\win32\perf-baseline-reader.ps1'
        Stamp  = 'test\win32\perf-baseline-reader.stamp.json'
        Covers = @(
            'scripts\perf-baseline.ps1',
            'test\win32\perf-baseline-reader.ps1',
            # Section D tests its descendant walk (T3235).
            'test\win32\lib\ProcessMemory.ps1',
            # Section G: the busy repeats' median and spread (T3080).
            'scripts\lib\PerfRunSummary.ps1',
            # Section J: the GHOZTTY_PERF counter parser (T3302).
            'scripts\lib\PerfCounters.ps1'
        )
    },
    # The no-elevation sampling CPU profiler (T3159).
    [pscustomobject]@{
        Name   = 'cpu-sample'
        Script = 'test\win32\cpu-sample.ps1'
        Stamp  = 'test\win32\cpu-sample.stamp.json'
        Covers = @(
            'scripts\cpu-sample.ps1',
            'scripts\lib\CpuSampler.cs',
            'test\win32\cpu-sample.ps1'
        )
    },
    # The plane-split tool and its proof (T4460): every mega-file split
    # (T1775, T4399, T4400) moves code through these two, so a regression
    # here is a wrong cut that still says PROOF OK.
    [pscustomobject]@{
        Name   = 'split-plane'
        Script = 'test\win32\split-plane.ps1'
        Stamp  = 'test\win32\split-plane.stamp.json'
        Covers = @(
            'scripts\split-plane.py',
            'scripts\split-plane-proof.py',
            'test\win32\split-plane.ps1'
        )
    },
    [pscustomobject]@{
        Name   = 'count-or-zero'
        Script = 'test\win32\count-or-zero.ps1'
        Stamp  = 'test\win32\count-or-zero.stamp.json'
        Covers = @(
            'test\win32\lib\CountOrZero.ps1',
            'test\win32\count-or-zero.ps1'
        )
    },
    # The comp-spike live oracle's box-state snapshot (T2733). A blind comp
    # score is a desktop state, not a code defect, until this line says which
    # state; its coverage math is the part that can silently lie.
    # The probes' film directories (T3937): pruning is a delete, so the rule
    # that decides what it may delete is the part that can silently lie.
    # T4327 adds the %TEMP% redirect and the claim's temp-archive move.
    [pscustomobject]@{
        Name   = 'scratch-dir'
        Script = 'test\win32\scratch-dir.ps1'
        Stamp  = 'test\win32\scratch-dir.stamp.json'
        Covers = @(
            'scripts\lib\ScratchDir.ps1',
            'scripts\build-cache.ps1',
            'scripts\comp-glide-hold-onscreen.ps1',
            'scripts\comp-present-glide.ps1',
            'test\win32\scratch-dir.ps1'
        )
    },
    [pscustomobject]@{
        Name   = 'comp-box-state'
        Script = 'test\win32\comp-box-state.ps1'
        Stamp  = 'test\win32\comp-box-state.stamp.json'
        Covers = @(
            'scripts\lib\CompBoxState.ps1',
            'test\win32\comp-box-state.ps1'
        )
    },
    # The clipboard-wedge capture (T2719) waits for a wedge nobody can build,
    # so the only time it runs for real is the one time it matters; its
    # classification and capture paths have to be proved before then.
    [pscustomobject]@{
        Name   = 'clipboard-wedge-capture'
        Script = 'test\win32\clipboard-wedge-capture.ps1'
        Stamp  = 'test\win32\clipboard-wedge-capture.stamp.json'
        Covers = @(
            'scripts\clipboard-wedge-capture.ps1',
            'test\win32\clipboard-wedge-capture.ps1'
        )
    },
    # The compiled exact-colour scan (T1373). Its callers poll on the NEGATIVE
    # answer, so the two ways it can rot are both quiet: a scan that drifts from
    # the GetPixel walk it replaced turns a pixel oracle green against nothing,
    # and one that gets slow again turns every wait it backs into a measurement
    # of itself. App-free, a few seconds.
    [pscustomobject]@{
        Name   = 'pixel-scan'
        Script = 'test\win32\pixel-scan.ps1'
        Stamp  = 'test\win32\pixel-scan.stamp.json'
        Covers = @(
            'test\win32\lib\PixelScan.ps1',
            'test\win32\pixel-scan.ps1'
        )
    },
    # The T2373 frame lab's scorer (T2381). Every later lab run is only as true
    # as this: a scorer that stops catching a planted bleed class, or starts
    # reading a lagging edge as a jank, turns the truth gate for resize and
    # animation into a green lie. App-free, a few seconds.
    [pscustomobject]@{
        Name   = 'frame-score'
        Script = 'test\win32\frame-score.ps1'
        Stamp  = 'test\win32\frame-score.stamp.json'
        Covers = @(
            'test\win32\lib\FrameScore.ps1',
            'test\win32\frame-score.ps1'
        )
    },
    # The lab's LIVE scorer (T2394): each frame's scene inferred from where the
    # window edges and divider are in that frame, never from the cards. A
    # tracker that follows the content, or a region rule that drifts from
    # FrameLabCard's, reads a stale-size frame as clean - so the card's layout
    # rules, the scorer it builds on and the capture worker it runs on all make
    # this due. App-free, a few seconds.
    [pscustomobject]@{
        Name   = 'frame-lab-scene'
        Script = 'test\win32\frame-lab-scene.ps1'
        Stamp  = 'test\win32\frame-lab-scene.stamp.json'
        Covers = @(
            'test\win32\lib\FrameLabScene.ps1',
            'test\win32\lib\FrameScore.ps1',
            'test\win32\lib\FrameLabCard.ps1',
            'test\win32\lib\FrameCapture.ps1',
            'test\win32\frame-lab-scene.ps1'
        )
    },
    # The lab's per-cell live scene (T2397): the backdrop window behind the
    # app, the edges and card anchors derived from a cell's geometry, the
    # still-frame calibration whose refusal is the cell's `incomplete`, and the
    # bridge from the scorer's records to the cell's bleed and motion numbers.
    # A spec that anchors a side to the wrong edge, or a sign slip in the grab
    # offset, scores a real drag wrong in a way no live run can tell apart from
    # the app - so the scene scorer, the gesture's capture rect (the reach
    # margin the backdrop scan needs) and the protocol's Scene hook make this
    # due. Synthetic frames plus a hidden-from-the-user backdrop on the test
    # desktop; a few seconds.
    [pscustomobject]@{
        Name   = 'frame-lab-live-scene'
        Script = 'test\win32\frame-lab-live-scene.ps1'
        Stamp  = 'test\win32\frame-lab-live-scene.stamp.json'
        Covers = @(
            'test\win32\lib\FrameLabLiveScene.ps1',
            'test\win32\lib\FrameLabScene.ps1',
            'test\win32\lib\FrameLabCatalogue.ps1',
            'test\win32\lib\FrameLabCard.ps1',
            'test\win32\frame-lab-live-scene.ps1'
        )
    },
    # The chain-fold oracle (T2485): the four checks T2485 closes on - a
    # band that blinks, a colour or rim neither end state has, a run of motion
    # ending on a jump, a stall while the pointer moves - scored over every
    # frame of a release capture. A threshold or a band index off by one reads
    # a janky drag as clean (or a clean one as red) in a way no live run can
    # tell apart from the app, so the oracle and the recorder it scores make
    # this due. Synthetic frames written to temp; a few seconds. Its -Live
    # mode moves the real pointer and never stamps.
    [pscustomobject]@{
        Name   = 'chainfold'
        Script = 'test\win32\chainfold.ps1'
        Stamp  = 'test\win32\chainfold.stamp.json'
        Covers = @(
            'test\win32\lib\ChainFoldOracle.ps1',
            'docs\design\t2485-chainfold\tools\record-chainfold.ps1',
            'test\win32\chainfold.ps1'
        )
    },
    # The blade fold film (T4443): the T2419 family's per-frame scorer (a port
    # of temp\t2419\bars2.py) and its recorder. A band row or a tint bound
    # off by a few reads a blinking bar as clean, and the recorder losing its
    # own-input ledger shuts the night window on its own drag (2026-12-19), so
    # both make this due. Synthetic frames in temp; a few seconds. Its -Live
    # mode moves the real pointer and never stamps.
    [pscustomobject]@{
        Name   = 'blade-fold-film'
        Script = 'test\win32\blade-fold-film.ps1'
        Stamp  = 'test\win32\blade-fold-film.stamp.json'
        Covers = @(
            'test\win32\lib\BladeFoldScore.ps1',
            'test\win32\blade-fold-film.ps1'
        )
    },
    # The divider-drag flicker scorer (T2476): dark strips, a bar gone from
    # the mid line, a banner biting the bar, the nav-vs-page edge. Proven on
    # synthetic frames, so it runs anywhere and stamps from a plain run.
    # Section E is also the acceptance for lib\OccludedDisplay.ps1 (T2650),
    # the occluded-display gate every live capture harness shares, and E3
    # reads FrameClock.zig's log format: T2724 reworded that line and nothing
    # made this row due, so the gate's own check sat red unseen.
    [pscustomobject]@{
        Name   = 'divider-flicker'
        Script = 'test\win32\divider-flicker.ps1'
        Stamp  = 'test\win32\divider-flicker.stamp.json'
        Covers = @(
            'test\win32\lib\DividerFlickerScore.ps1',
            'test\win32\lib\OccludedDisplay.ps1',
            'src\apprt\win32\FrameClock.zig',
            'test\win32\divider-flicker.ps1'
        )
    },
    # The same harness's -Live matrix (T2476, the T2400/T2414 regression
    # guard): a WGC capture of a posted drag at 1/4/9 panes, both divider
    # orientations, banner + HTML viewer. It needs the input desktop and
    # nobody at the box, so it stamps only from a green full-matrix live run;
    # ADVISORY, because a gate the user's presence decides must not wedge
    # `validate` while they are using their machine (fullscreen-guard's shape).
    [pscustomobject]@{
        Name     = 'divider-flicker-live'
        Script   = 'test\win32\divider-flicker.ps1'
        Stamp    = 'test\win32\divider-flicker-live.stamp.json'
        Advisory = $true
        Covers   = @(
            'src\apprt\win32\BannerOverlay.zig',
            'src\apprt\win32\Window.zig',
            # T3493: windowWndProc, which every message this row drives passes through, lives here.
            'src\apprt\win32\window_wndproc.zig',
            'test\win32\lib\DividerFlickerScore.ps1',
            'test\win32\lib\OccludedDisplay.ps1',
            'test\win32\divider-flicker.ps1',
            # T3475: the layout pass (layoutSplits, vacated bands, overlay placement, drag/glide/resize cost reports, presenter) moved out of Window.zig into this plane.
            'src\apprt\win32\window_layout.zig',
            # T3484: the divider drag and its preplaced drag visuals live here.
            'src\apprt\win32\window_divider_drag.zig'
        )
    },
    # The real-pointer divider-ghost scorer (T2441, the T2418 probe made
    # permanent): ghost bars, smears, a vanished bar, and the stale strip a
    # widening pane leaves when it does not repaint. Proven on synthetic
    # frames, so it runs anywhere and stamps from a plain run.
    [pscustomobject]@{
        Name   = 'divider-ghost'
        Script = 'test\win32\divider-ghost.ps1'
        Stamp  = 'test\win32\divider-ghost.stamp.json'
        Covers = @(
            'test\win32\lib\DividerGhostScore.ps1',
            'test\win32\divider-ghost.ps1'
        )
    },
    # The same harness's -Live run: SendInput drives the real pointer over the
    # divider and WGC photographs every composed frame. It needs the input
    # desktop and nobody at the box, so it stamps only from a green live run
    # with no control; ADVISORY for the same reason as divider-flicker-live.
    # Covers what paints a pane out to its new rect during the drag
    # (OpenGL.drawFrameEnd, Window.layoutSplits) per T2441's filing.
    [pscustomobject]@{
        Name     = 'divider-ghost-live'
        Script   = 'test\win32\divider-ghost.ps1'
        Stamp    = 'test\win32\divider-ghost-live.stamp.json'
        Advisory = $true
        Covers   = @(
            'src\renderer\OpenGL.zig',
            'src\apprt\win32\Window.zig',
            # T3493: windowWndProc, which every message this row drives passes through, lives here.
            'src\apprt\win32\window_wndproc.zig',
            'test\win32\lib\OccludedDisplay.ps1',
            'test\win32\lib\DividerGhostScore.ps1',
            'test\win32\divider-ghost.ps1',
            # T3475: the layout pass (layoutSplits, vacated bands, overlay placement, drag/glide/resize cost reports, presenter) moved out of Window.zig into this plane.
            'src\apprt\win32\window_layout.zig',
            # T3484: the divider drag and its preplaced drag visuals live here.
            'src\apprt\win32\window_divider_drag.zig'
        )
    },
    # The lab's deterministic scene and its planted positive controls (T2383).
    # A card that draws one cell wrong makes every lab frame a false B2/B6, and
    # a plant that stops firing makes the lab's 100%-caught control vacuous - so
    # the card, its in-pane runner and the plant parser all make this due. The
    # hooks themselves sit in big shared files (generic.zig, DimOverlay.zig)
    # whose other edits must not make it due; DimOverlay's hold has its own unit
    # test, and section D proves every hook fires on the real app.
    [pscustomobject]@{
        Name   = 'frame-lab-card'
        Script = 'test\win32\frame-lab-card.ps1'
        Stamp  = 'test\win32\frame-lab-card.stamp.json'
        Covers = @(
            'test\win32\lib\FrameLabCard.ps1',
            'test\win32\lib\lab-card.ps1',
            'src\apprt\win32\lab_plant.zig',
            'test\win32\frame-lab-card.ps1'
        )
    },
    # The T2373 frame lab's capture engine (T2382). The scorer above is only
    # as true as the frames it is handed: an engine that silently drops frames,
    # stamps them off the refresh grid, or miscounts what duplication saw makes
    # a smoothness number that describes the capture, not the app. Its pure
    # sections run anywhere; the live ones (D/E) read the screen, so since
    # T2730 they run only under -Live and stamp the advisory row below.
    [pscustomobject]@{
        Name   = 'frame-capture'
        Script = 'test\win32\frame-capture.ps1'
        Stamp  = 'test\win32\frame-capture.stamp.json'
        Covers = @(
            'test\win32\lib\FrameLabLiveScene.ps1',
            'test\win32\lib\FrameCapture.ps1',
            'test\win32\frame-capture.ps1'
        )
    },
    # The same harness's -Live sections (T2730, divider-flicker's shape): a WGC
    # + Desktop Duplication capture of the composed screen, an
    # @input-desktop-exception run a person starts while nobody is at the box,
    # so it is advisory and never wedges validate.
    [pscustomobject]@{
        Name     = 'frame-capture-live'
        Script   = 'test\win32\frame-capture.ps1'
        RunArgs  = '-Live'
        Stamp   = 'test\win32\frame-capture-live.stamp.json'
        Advisory = $true
        Covers   = @(
            'test\win32\lib\FrameLabLiveScene.ps1',
            'test\win32\lib\FrameCapture.ps1',
            'test\win32\frame-capture.ps1'
        )
    },
    # The T2373 frame lab's live driver (T2392): the two live probes every lab
    # verdict rests on - the pointer lands where the path says, and a capture
    # that misses frames says so. Two rows (T2657, divider-flicker's shape):
    # `frame-lab` is the pure section A, which a sweep's plain run stamps over
    # the by-design "-Live not passed" skip; `frame-lab-live` is B/C/D, which
    # move the real pointer, need -Live and nobody at the box, and so stamp
    # only from a person's live run - ADVISORY, and refused to the loop by the
    # `-Live only` input-desktop declaration in lib\TestDesktop.ps1.
    [pscustomobject]@{
        Name   = 'frame-lab'
        Script = 'test\win32\frame-lab.ps1'
        Stamp  = 'test\win32\frame-lab.stamp.json'
        Covers = @(
            'test\win32\frame-lab.ps1',
            'test\win32\lib\FrameCapture.ps1',
            'test\win32\lib\FrameLabInput.ps1',
            # T2395: the matrix driver its section D runs live (A9-A17 pure).
            'test\win32\lib\FrameLabDriver.ps1'
        )
    },
    [pscustomobject]@{
        Name     = 'frame-lab-live'
        Script   = 'test\win32\frame-lab.ps1'
        RunArgs  = '-Live'
        Stamp    = 'test\win32\frame-lab-live.stamp.json'
        Advisory = $true
        Covers   = @(
            'test\win32\frame-lab.ps1',
            'test\win32\lib\FrameCapture.ps1',
            'test\win32\lib\FrameLabInput.ps1',
            'test\win32\lib\FrameLabDriver.ps1'
        )
    },
    # The end-to-end proof that no automated run takes the foreground from a
    # fullscreen app (T1814): the presence gate, every declared input-desktop
    # exception under a real fullscreen window, and a full soak round. Live
    # sections need -Live and nobody at the box, so it stamps only from a real
    # live run; ADVISORY, because a gate the user's presence decides must not
    # wedge `validate` while they are using their machine.
    [pscustomobject]@{
        Name     = 'fullscreen-guard'
        Script   = 'test\win32\fullscreen-guard.ps1'
        Stamp    = 'test\win32\fullscreen-guard.stamp.json'
        Advisory = $true
        Covers   = @(
            'test\win32\fullscreen-guard.ps1',
            'test\win32\lib\UserPresence.ps1',
            'scripts\soak-daemon.ps1'
        )
    },
    # The human-input clock (T4567): a program's zero-distance keep-awake nudge
    # (Unreal Editor's) must not read as a person, or D104's night window never
    # opens. The default run is pure (classification, tick resolution, verdicts)
    # and runs anywhere; its -Live injector section is the advisory row below.
    [pscustomobject]@{
        Name   = 'input-clock'
        Script = 'test\win32\input-clock.ps1'
        Stamp  = 'test\win32\input-clock.stamp.json'
        Covers = @(
            'test\win32\input-clock.ps1',
            'test\win32\lib\InputClock.ps1',
            'test\win32\lib\UserPresence.ps1',
            'scripts\lib\NightWindow.ps1'
        )
    },
    # Its -Live section sends a zero move and a 1 px move on the input desktop,
    # so only a person or a night-window turn runs it: ADVISORY, like
    # fullscreen-guard above.
    [pscustomobject]@{
        Name     = 'input-clock-live'
        Script   = 'test\win32\input-clock.ps1'
        RunArgs  = '-Live'
        Stamp    = 'test\win32\input-clock-live.stamp.json'
        Advisory = $true
        Covers   = @(
            'test\win32\input-clock.ps1',
            'test\win32\lib\InputClock.ps1',
            'test\win32\lib\UserPresence.ps1',
            'scripts\lib\NightWindow.ps1'
        )
    },
    # The T2373 frame lab's input driver (T2384). Input-to-photon lag and the
    # reversal check are measured against its stamps, and it moves the user's
    # real pointer: a timer that drifts, a gate that lets it inject under the
    # user, or an abort that leaves the button held is a defect nothing else
    # sees. The harness sends no input, so it runs anywhere.
    [pscustomobject]@{
        Name   = 'frame-lab-input'
        Script = 'test\win32\frame-lab-input.ps1'
        Stamp  = 'test\win32\frame-lab-input.stamp.json'
        Covers = @(
            'test\win32\lib\FrameLabInput.ps1',
            'test\win32\frame-lab-input.ps1'
        )
    },
    # The T2373 lab's catalogue, matrix and per-cell protocol (T2389): which
    # gestures, over which layouts, capture-only then accounting, superseded
    # frames dropped. Fakes only, so it runs anywhere. Since T2391 it also
    # proves the trigger plans and player, and reads the sidebar glide's curve
    # back from the zig source - so a change to that curve re-runs it.
    [pscustomobject]@{
        Name   = 'frame-lab-catalogue'
        Script = 'test\win32\frame-lab-catalogue.ps1'
        Stamp  = 'test\win32\frame-lab-catalogue.stamp.json'
        Covers = @(
            'test\win32\lib\FrameLabCatalogue.ps1',
            'test\win32\lib\FrameLabInput.ps1',
            'test\win32\lib\FrameLabTrigger.ps1',
            'test\win32\lib\FrameScore.ps1',
            'src\apprt\win32\pane_sidebar_transition.zig',
            'test\win32\frame-lab-catalogue.ps1'
        )
    },
    # The frame lab's results JSON and HTML report (T2390): the run verdict is
    # derived from the cells, the audit reader refuses a file that disagrees,
    # and the filmstrip outlines each finding where it was. Fakes only.
    [pscustomobject]@{
        Name   = 'frame-lab-report'
        Script = 'test\win32\frame-lab-report.ps1'
        Stamp  = 'test\win32\frame-lab-report.stamp.json'
        Covers = @(
            'test\win32\lib\FrameLabReport.ps1',
            'test\win32\lib\FrameLabCatalogue.ps1',
            'test\win32\frame-lab-report.ps1'
        )
    },
    # The drawn-port helpers and the sweep that keeps them (T694). A script that
    # goes back to guessing a TCP port does not fail here - it fails on some
    # OTHER Tuesday, in some other script, as a fake relay that "never came up",
    # which is the shape T171 spent a whole task diagnosing. Nothing in the
    # P1-P3 floor scores it.
    [pscustomobject]@{
        Name   = 'fixed-ports'
        Script = 'test\win32\fixed-ports.ps1'
        Stamp  = 'test\win32\fixed-ports.stamp.json'
        Covers = @(
            'test\win32\lib\FreePort.ps1',
            'test\win32\lib\FixedPortAudit.ps1',
            'test\win32\fixed-ports.ps1'
        )
    },
    # The acceptance-suite runner (T361). It is the one tool whose subject is
    # the other 241 scripts, so a regression in it does not fail loudly - it
    # mis-scores a sweep, and a wall of green is exactly what nobody re-reads.
    # Nothing in the P1-P3 floor touches it.
    [pscustomobject]@{
        Name   = 'suite-run'
        Script = 'test\win32\suite-run.ps1'
        Stamp  = 'test\win32\suite-run.stamp.json'
        Covers = @(
            'scripts\suite-run.ps1',
            'scripts\lib\Duration.ps1',
            # T1960: the verdict scorer and the timeout-declaration reader moved
            # here so the parallel runner scores runs identically.
            'scripts\lib\RunVerdict.ps1',
            'test\win32\suite-run.ps1',
            # T1098: the between-script modal sweep is the runner's, and section
            # M is the only thing that exercises it.
            'test\win32\lib\ModalSweep.ps1',
            # T1125: soak.ps1 is the one script that declares its own timeout,
            # and section N reads that declaration out of the shipping file. A
            # turn that changes soak's runtime and not its declaration is
            # exactly the regression that put it back to `stall`, so the
            # harness owes an answer whenever that file moves.
            'test\win32\soak.ps1'
        )
    },
    # A launch whose forward goes unanswered takes the endpoint over once its
    # owner is gone (T2892) - the crash-relaunch case. The refusal/no-answer
    # line is pure (orphan_endpoint.zig, win32 lane); this harness is what
    # proves a launch behind a dying owner ends up as the app with a window.
    [pscustomobject]@{
        Name   = 'orphan-endpoint'
        Script = 'test\win32\orphan-endpoint.ps1'
        Stamp  = 'test\win32\orphan-endpoint.stamp.json'
        Covers = @(
            'test\win32\orphan-endpoint.ps1',
            'src\apprt\win32\orphan_endpoint.zig',
            # T4372: the "not responding" prompt and the identity-gated end.
            'src\apprt\win32\hung_owner.zig'
        )
    },
    # The palette's "Restart Ghoztty" / "...and Background Sessions" (T1804).
    # The question policy and its wording are pure (app_restart.zig, none lane);
    # this harness is the only thing that proves the relaunch actually comes
    # back, keeps the sessions, lands on the caller's desktop (job_spawn's
    # lpDesktop) and stops only this build's agent.
    #
    # T1592: arms R5/R6 are also the only run that drives the destructive kill
    # from an app born INSIDE a pane's kill-on-close job - R5 proves T771's
    # refusal (LocalAgent.terminateAgent, keyed off job_object's
    # AGENT_OWNS_JOB) fires when the agent owns the job and is a negative
    # control for it; R6 proves it stays quiet when a holder owns the job
    # (pty_holder_child / pty_child decide which). Hence the four sources below.
    [pscustomobject]@{
        Name   = 'app-restart'
        Script = 'test\win32\app-restart.ps1'
        Stamp  = 'test\win32\app-restart.stamp.json'
        Covers = @(
            'test\win32\app-restart.ps1',
            'src\apprt\win32\app_restart.zig',
            'src\apprt\win32\relaunch_guard.zig',
            'src\apprt\win32\job_spawn.zig',
            'src\apprt\win32\LocalAgent.zig',
            'src\apprt\win32\job_object.zig',
            'src\remote\agent\pty_holder_child.zig',
            'src\remote\agent\pty_child.zig'
        )
    },
    # The palette's "Focus: <pane>" jump entries (T555). The pure derivation
    # rides the none lane; this row ties the HARNESS to its own family only -
    # Surface.zig/IpcHandlers.zig move for a hundred non-palette reasons and
    # are the P1-P3 floor's problem, so gating this harness on them is noise.
    [pscustomobject]@{
        Name   = 'palette-jump'
        Script = 'test\win32\palette-jump.ps1'
        Stamp  = 'test\win32\palette-jump.stamp.json'
        Covers = @(
            'src\apprt\win32\palette_jump.zig',
            'test\win32\palette-jump.ps1'
        )
    },
    # The palette's ordering and its "Recent" section (T891). Same shape as
    # palette-jump: the ordering and the MRU are pure and ride the none lane,
    # so this row ties the on-box harness to its own family only.
    [pscustomobject]@{
        Name   = 'palette-order'
        Script = 'test\win32\palette-order.ps1'
        Stamp  = 'test\win32\palette-order.stamp.json'
        Covers = @(
            'src\apprt\win32\palette_order.zig',
            'test\win32\palette-order.ps1'
        )
    },
    # The three-windows-one-wndproc routing rule (T613 for WM_DESTROY, T742 for
    # everything else). The rule itself is `drivesTerminal` in
    # surface_window_role.zig and rides the none lane; this harness scores it
    # end-to-end - the grid the PTY was told about, the scrollbar overlay, an
    # injected WM_CHAR. Tied to the role module and the script, NOT to App.zig:
    # that file moves for a hundred unrelated reasons and gating a five-minute
    # GUI run on every one of them is noise, which is the same call palette-jump
    # makes about Surface.zig.
    [pscustomobject]@{
        Name   = 'palette-grid-size'
        Script = 'test\win32\palette-grid-size.ps1'
        Stamp  = 'test\win32\palette-grid-size.stamp.json'
        Covers = @(
            'src\apprt\win32\surface_window_role.zig',
            'test\win32\palette-grid-size.ps1'
        )
    },
    # The tab cwd tooltip (T447/T556/T557). Same shape as palette-jump: the
    # text derivation lives in tab_tooltip.zig (none-lane unit tested; this
    # harness scores it end-to-end at hover time), and the row ties the
    # harness to that family only - the show/theme plumbing sits in
    # Window.zig, which moves for a hundred non-tooltip reasons and is the
    # P1-P3 floor's problem, so gating this harness on it is noise.
    #
    # T1606: the tip's first line is decided by TWO inputs outside that file,
    # and a change to either one turned this harness red on 2026-09-16 while
    # the row read CURRENT from a month-old stamp. Both are narrow and slow to
    # move, unlike Window.zig: stream_handler.zig holds the untitled-pane
    # "title from pwd" rule (what the title IS), and tab_strip_layout.zig holds
    # preferredWidth/layout (whether the title counts as ELIDED).
    [pscustomobject]@{
        Name   = 'tab-tooltip'
        Script = 'test\win32\tab-tooltip.ps1'
        Stamp  = 'test\win32\tab-tooltip.stamp.json'
        Covers = @(
            'src\apprt\win32\tab_tooltip.zig',
            'src\apprt\win32\tab_strip_layout.zig',
            'src\termio\stream_handler.zig',
            'test\win32\tab-tooltip.ps1',
            # T3490: handleTabBarMouseMove drives the tab tip hover.
            'src\apprt\win32\window_tab_bar_input.zig',
            # T3491: the tab tip itself (tabTipOnHoverChange, tabTipTimerFire, tabTipEnsure, tabTipReset).
            'src\apprt\win32\window_tips_rename.zig'
        )
    },
    # The session-layout carry-forward (T590): the manifest's loss-prevention
    # arm only ever executes on a DEGRADED launch (agent unspawnable), which
    # no P1-P3 floor run produces, so an edit to the schema/merge module can
    # only be caught by this harness. Same shape as palette-jump: the row ties
    # the harness to its own family only - the restore/sync walk lives in
    # App.zig, which moves for a hundred non-layout reasons and is the floor's
    # problem, so gating this harness on it is noise.
    [pscustomobject]@{
        Name   = 'session-layout-preserve'
        Script = 'test\win32\session-layout-preserve.ps1'
        Stamp  = 'test\win32\session-layout-preserve.stamp.json'
        Covers = @(
            'src\apprt\win32\session_layout.zig',
            'test\win32\session-layout-preserve.ps1'
        )
    },
    # What a layout sync COSTS the UI thread (T412). The cost is paid on a real
    # box with real panes under real output pressure, so no unit lane can see
    # it: eight busy panes measured 991 ms per capture before the reuse rule,
    # and the only thing standing between that and a regression is this harness
    # actually being run. The row covers the cost/budget module and the script;
    # App.zig is deliberately NOT here (it moves daily for unrelated reasons and
    # would leave a multi-minute GUI run due every turn - the same call the
    # session-layout-preserve row above makes).
    [pscustomobject]@{
        Name   = 'layout-capture-cost'
        Script = 'test\win32\layout-capture-cost.ps1'
        Stamp  = 'test\win32\layout-capture-cost.stamp.json'
        # T1989: red run alone since at least 2026-10-15 (last green 2026-09-03).
        KnownBlockedBy = 'T1989'
        Covers = @(
            'src\apprt\win32\layout_cost.zig',
            # T3106: sections H and I measure and prove the manifest writer thread.
            'src\apprt\win32\layout_writer.zig',
            'test\win32\layout-capture-cost.ps1'
        )
    },
    # The cross-machine Restore All (T336/T339/T616). The whole feature lives in
    # ONE module a floor lane never reaches: `RestoreAllRelay.zig` runs on a
    # worker thread against a relay, so nothing short of the fixture in this
    # script (a real agent behind a pipe bridge behind a fake relay) exercises
    # it. Two properties are only observable there and nowhere else - that the
    # app keeps pumping while the dials are outstanding (T339's I), and that the
    # per-window dials are opened together rather than one after the other
    # (T616's F2/F3) - and both are timing claims read out of the relay's own
    # log, which no unit test can stand in for. `App.zig` is deliberately NOT
    # covered for the reason the row above gives.
    [pscustomobject]@{
        Name   = 'restore-all-remote'
        Script = 'test\win32\chooser-restore-all-remote.ps1'
        Stamp  = 'test\win32\chooser-restore-all-remote.stamp.json'
        # T2016: Restore All of a remote machine rebuilds no window (5 red
        # assertions, red on HEAD 161784011 with the script unchanged), so the
        # row cannot go green until that lands.
        KnownBlockedBy = 'T2016'
        Covers = @(
            'src\apprt\win32\RestoreAllRelay.zig',
            'test\win32\chooser-restore-all-remote.ps1'
        )
    },
    # The deferred launch restore (T976): the retry only ever runs on a launch
    # that found NO agent within its spawn deadline, which no P1-P3 floor run
    # produces - the floor always reaches a healthy agent first. The row covers
    # the policy module and the agent-side entry point the tick dials through;
    # App.zig is deliberately NOT here (it moves for a hundred unrelated reasons
    # and would leave this multi-minute GUI run due every turn), so the residual
    # gap is App.zig's WIRING of the timer, which only a run of this catches.
    [pscustomobject]@{
        Name   = 'restore-late-agent'
        Script = 'test\win32\restore-late-agent.ps1'
        Stamp  = 'test\win32\restore-late-agent.stamp.json'
        Covers = @(
            'src\apprt\win32\restore_retry.zig',
            'src\apprt\win32\LocalAgent.zig',
            'test\win32\restore-late-agent.ps1'
        )
    },
    # The chooser's control LOCATOR (T294) and its Tab walk (T342) - the module
    # every other chooser script asks "which control is this", and the one place
    # that answer is checked against MachineChooser.zig's own ids. It went red
    # unnoticed for the fortnight between T547 adding a SHARE_ID and T342
    # running this script for another reason: nothing tied an id added to the
    # dialog to the harness table that mirrors it, which is precisely the drift
    # section A exists to catch. Coverage is the id-bearing half of the dialog
    # plus the module and its script; the run is short and opens one chooser.
    [pscustomobject]@{
        Name   = 'chooser-controls'
        Script = 'test\win32\chooser-controls.ps1'
        Stamp  = 'test\win32\chooser-controls.stamp.json'
        Covers = @(
            'src\apprt\win32\MachineChooser.zig',
            'test\win32\lib\ChooserControls.ps1',
            'test\win32\chooser-controls.ps1'
        )
    },
    # The chooser's WARM LIST (T711): the remembered device cache, the refresh
    # policy behind the 5s poll, and the off-thread fetch all three stand on.
    # Nothing else on the box observes them - the floor lanes open no chooser,
    # and every other chooser harness runs against whatever the relay says
    # rather than against a list nobody could fetch. Coverage is deliberately
    # the three new modules and the script, NOT MachineChooser.zig: that file
    # hosts sixteen features and moves daily, and a gate on it would be due for
    # reasons this script cannot fail on (the `machine-chooser` row below says
    # the same thing for the same reason).
    [pscustomobject]@{
        Name   = 'chooser-warm-list'
        Script = 'test\win32\chooser-warm-list.ps1'
        Stamp  = 'test\win32\chooser-warm-list.stamp.json'
        Covers = @(
            'src\apprt\win32\machine_cache.zig',
            'src\apprt\win32\chooser_refresh.zig',
            'src\apprt\win32\DirectoryProbe.zig',
            'test\win32\chooser-warm-list.ps1'
        )
    },
    # The chooser's PUSHED roster and the window rename that reaches its rows
    # (T710). Nothing else on the box drives a live roster: the P1-P3 floor
    # opens no chooser, and every other chooser harness asserts a list that was
    # FETCHED - the whole question here is what happens to a list nobody
    # re-fetched. The subscription is also the only win32 consumer of
    # `decodeSessions`' push side, so an edit there has no other witness.
    [pscustomobject]@{
        Name   = 'chooser-roster-push'
        Script = 'test\win32\chooser-sessions-push.ps1'
        Stamp  = 'test\win32\chooser-sessions-push.stamp.json'
        Covers = @(
            'src\apprt\win32\SessionRosterProbe.zig',
            'test\win32\chooser-sessions-push.ps1'
        )
    },
    # The chooser's session-list sort (T602): the headers are owner-drawn and
    # the order is asserted through log oracles only this harness reads - the
    # P1-P3 floor opens no chooser, so a sort/cursor regression is invisible to
    # it. The row covers the sort model and its persistence, not the whole
    # chooser (chooser-*.ps1 have their own runs).
    [pscustomobject]@{
        Name   = 'chooser-session-sort'
        Script = 'test\win32\chooser-session-sort.ps1'
        Stamp  = 'test\win32\chooser-session-sort.stamp.json'
        Covers = @(
            'src\apprt\win32\chooser_session_sort.zig',
            'test\win32\chooser-session-sort.ps1'
        )
    },
    # The chooser's per-session CPU METER (T462/T812/T813): the subscription, the
    # pure meter model, and the staleness rule that decides whether the column is
    # honest. Nothing else on the box observes any of it - the floor lanes open no
    # chooser, and no other chooser harness subscribes to `session_cpu` at all. The
    # row is here because the failure this feature can have is SILENT by
    # construction: a meter that has stopped updating looks exactly like one that
    # is updating, so a regression shows up as a number nobody questions rather
    # than as a red run. Coverage is the two modules and the harness;
    # MachineChooser.zig is deliberately not here (see the `chooser-resume` row
    # for that call - it hosts sixteen features and moves daily).
    [pscustomobject]@{
        Name   = 'chooser-session-cpu'
        Script = 'test\win32\chooser-session-cpu.ps1'
        Stamp  = 'test\win32\chooser-session-cpu.stamp.json'
        Covers = @(
            'src\apprt\win32\SessionCpuProbe.zig',
            'src\apprt\win32\chooser_cpu.zig',
            # The meter's tooltip control moved here in T1633 (section G).
            'src\apprt\win32\chooser_tooltip.zig',
            # ...and its plumbing into the shared control in T1634.
            'src\apprt\win32\help_tooltip.zig',
            'test\win32\chooser-session-cpu.ps1'
        )
    },
    # The chooser's HOVER HELP (T1633): Mac's `.help()` text on every surface
    # the win32 chooser has - the End button, the column headers, the account,
    # a machine's status dot and the four action buttons - through the one
    # native tooltip control T812 introduced. The failure is silent by
    # construction (a tooltip that stopped appearing leaves nothing on screen to
    # notice), and no floor lane opens the chooser. Coverage is the pure text
    # module, the tooltip plumbing and the harness; MachineChooser.zig is
    # deliberately not here (see the `chooser-resume` row for that call).
    [pscustomobject]@{
        Name   = 'chooser-help-tooltips'
        Script = 'test\win32\chooser-help-tooltips.ps1'
        Stamp  = 'test\win32\chooser-help-tooltips.stamp.json'
        Covers = @(
            'src\apprt\win32\chooser_help.zig',
            'src\apprt\win32\chooser_tooltip.zig',
            'src\apprt\win32\help_tooltip.zig',
            # The machine rows' session-count capsule and its tooltip (T1745,
            # section G): the per-machine count cache nothing else runs.
            'src\apprt\win32\chooser_row_counts.zig',
            'test\win32\chooser-help-tooltips.ps1'
        )
    },
    # The chooser's roster against a REMOTE machine over a loopback relay (T319),
    # and since T1759 the only on-box run of the count capsule's REMOTE paths: a
    # device-keyed count, its drop when a session is ended from the list, and
    # its clearing when that machine's load fails. Coverage is the count cache,
    # the relay fixture the harness stands up, and the harness itself;
    # `MachineChooser.zig` is left out for the reason the `chooser-resume` row
    # states.
    [pscustomobject]@{
        Name   = 'chooser-sessions-remote'
        Script = 'test\win32\chooser-sessions-remote.ps1'
        Stamp  = 'test\win32\chooser-sessions-remote.stamp.json'
        Covers = @(
            'src\apprt\win32\chooser_row_counts.zig',
            'test\win32\lib\FakeRelay.ps1',
            'test\win32\chooser-sessions-remote.ps1'
        )
    },
    # The chooser's per-row LOAD readings (T2900): a probe per visible relay
    # row, the selected machine's reading on the pooled connection, Local from
    # an in-process sampler - and the teardown that frees every probe
    # connection, in-flight dials included. Silent by construction (the rows
    # are owner-drawn and no floor lane opens the chooser against a relay).
    # `MachineChooser.zig` is left out for the reason the `chooser-resume` row
    # states.
    [pscustomobject]@{
        Name   = 'chooser-load'
        Script = 'test\win32\chooser-load.ps1'
        Stamp  = 'test\win32\chooser-load.stamp.json'
        Covers = @(
            'src\apprt\win32\chooser_load.zig',
            'src\apprt\win32\chooser_load_conn.zig',
            'test\win32\lib\FakeRelay.ps1',
            'test\win32\chooser-load.ps1'
        )
    },
    # The Activity Monitor control bar's HOVER HELP (T1634): Mac's `.help()`
    # words on the count, the truncated-list badge, Show all, Kill and New
    # Process, through the tooltip control the chooser shares. Silent by
    # construction for the same reason as the row above, and no floor lane opens
    # the panel. Coverage is the pure text module, the panel's hover state
    # machine, the shared control and the harness; ActivityMonitor.zig is
    # covered by the 'activity-monitor' row already.
    [pscustomobject]@{
        Name   = 'activity-help-tooltips'
        Script = 'test\win32\activity-help-tooltips.ps1'
        Stamp  = 'test\win32\activity-help-tooltips.stamp.json'
        Covers = @(
            'src\apprt\win32\activity_help.zig',
            'src\apprt\win32\activity_hover.zig',
            'src\apprt\win32\help_tooltip.zig',
            'test\win32\activity-help-tooltips.ps1'
        )
    },
    # The Activity Monitor's "List truncated" badge (T1640): it must appear when
    # the table was cut and only then. A local table never reaches the real cap,
    # so this is the only harness that can show the badge PRESENT (through the
    # debug-only row-cap seam in activity_sample.zig); the row above only ever
    # sees it absent.
    [pscustomobject]@{
        Name   = 'activity-truncated'
        Script = 'test\win32\activity-truncated.ps1'
        Stamp  = 'test\win32\activity-truncated.stamp.json'
        Covers = @(
            'src\apprt\win32\activity_sample.zig',
            'src\apprt\win32\activity_actions.zig',
            'src\apprt\win32\activity_paint.zig',
            'test\win32\activity-truncated.ps1'
        )
    },
    # The Activity Monitor's "Show all" checkbox disables itself when there is
    # no spawned set to narrow to (T1748). Every real source this box can open
    # has one, so this is the only harness that sees the checkbox DISABLED
    # (through the debug-only no-spawned seam in activity_sample.zig), and the
    # only one that drives the disabled control's panel-routed hover help.
    [pscustomobject]@{
        Name   = 'activity-show-all-disabled'
        Script = 'test\win32\activity-show-all-disabled.ps1'
        Stamp  = 'test\win32\activity-show-all-disabled.stamp.json'
        Covers = @(
            'src\apprt\win32\activity_sample.zig',
            'src\apprt\win32\activity_view.zig',
            'src\apprt\win32\activity_hover.zig',
            'src\apprt\win32\activity_input.zig',
            'test\win32\activity-show-all-disabled.ps1'
        )
    },
    # The chooser's session RESUME (T320/T620/T816): taking over a live session
    # that has no window is the machine chooser's reason to list sessions at
    # all, and no other harness drives it - the P1-P3 floor never opens the
    # chooser, and the sort harness above stops at the cursor. The row exists
    # because this one went red for eight days without anybody noticing: its
    # FIXTURE broke when launch-time restore grew a second source, so the run
    # exited SETUP FAIL having proved nothing about resume. Coverage is the
    # roster the cursor walks - the RPC/state/paint half (SessionRoster.zig) and
    # the pure row model whose connectable filter decides which rows render
    # (chooser_sessions.zig) - plus the harness itself. MachineChooser.zig is
    # deliberately NOT here: it hosts sixteen chooser features, moves about
    # daily, and gating a four-minute GUI run on it would make this due for
    # reasons that have nothing to do with resume (the same call the
    # session-layout-preserve row makes about App.zig).
    [pscustomobject]@{
        Name   = 'chooser-resume'
        Script = 'test\win32\chooser-resume.ps1'
        Stamp  = 'test\win32\chooser-resume.stamp.json'
        Covers = @(
            'src\apprt\win32\SessionRoster.zig',
            'src\apprt\win32\session_roster_input.zig',
            'src\apprt\win32\session_roster_paint.zig',
            'src\apprt\win32\session_roster_rows.zig',
            'src\apprt\win32\chooser_sessions.zig',
            'test\win32\chooser-resume.ps1',
            'test\win32\lib\ChooserCursor.ps1'
        )
    },
    # The chooser's session resume against a REMOTE machine (T331): the same
    # keystroke as the row above, on a machine reached over the relay. Separate
    # from `chooser-resume` because the two prove different halves - that one
    # ends at the local agent, this one is the ONLY thing on box that runs
    # `App.resumeRelaySession`, the `.remote` arm of `resumeRow`, and the ATTACH
    # shape of `openDialedWindow` (a resume must NOT send the machine's per-host
    # default cwd, because an attach does not spawn). Coverage is that open tail
    # and the per-host store it deliberately skips, plus the shared roster the
    # cursor walks and the harness itself. `MachineChooser.zig` is left out for
    # the reason the row above states.
    [pscustomobject]@{
        Name   = 'chooser-resume-remote'
        Script = 'test\win32\chooser-resume-remote.ps1'
        Stamp  = 'test\win32\chooser-resume-remote.stamp.json'
        Covers = @(
            'src\apprt\win32\SessionRoster.zig',
            'src\apprt\win32\session_roster_input.zig',
            'src\apprt\win32\session_roster_paint.zig',
            'src\apprt\win32\session_roster_rows.zig',
            'src\apprt\win32\chooser_sessions.zig',
            'src\apprt\win32\host_defaults.zig',
            'test\win32\chooser-resume-remote.ps1',
            'test\win32\lib\ChooserCursor.ps1',
            # T1015: the pipe bridge that stands the local agent up as the
            # "remote" machine this harness resumes from.
            'test\win32\lib\PipeBridge.ps1'
        )
    },
    # The chooser's ORPHAN MARK (T520/T1106): the "not in any window" count and,
    # in its third section, the mark going AWAY when the row is resumed. Nothing
    # else asserts either half - the two resume rows above prove the resume and
    # never look at the mark, and the mark's oracle is a log line no floor lane
    # reads. The row exists because this harness sat `4 FAILURE(S)` in the
    # 242-script sweep with no guard obliging anyone to run it, and the failure
    # read as a broken attach when it was the harness walking the roster blind.
    # Coverage is the roster that both computes the count and hosts the cursor
    # (SessionRoster.zig), the pure row model behind what renders
    # (chooser_sessions.zig), the shared walk, and the harness itself.
    # MachineChooser.zig is left out for the reason the resume rows state.
    [pscustomobject]@{
        Name   = 'chooser-orphan-badge'
        Script = 'test\win32\chooser-orphan-badge.ps1'
        Stamp  = 'test\win32\chooser-orphan-badge.stamp.json'
        Covers = @(
            'src\apprt\win32\SessionRoster.zig',
            'src\apprt\win32\session_roster_input.zig',
            'src\apprt\win32\session_roster_paint.zig',
            'src\apprt\win32\session_roster_rows.zig',
            'src\apprt\win32\chooser_sessions.zig',
            'test\win32\chooser-orphan-badge.ps1',
            'test\win32\lib\ChooserCursor.ps1'
        )
    },
    # The chooser's ACCOUNT ROW (T316): the sign-in flow and the four
    # compositions the row takes (signed in / signing in / signed out /
    # unconfigured). No other harness drives it - the P1-P3 floor opens no
    # chooser, and the two rows above stop at the session list. The row exists
    # because this harness IS the only check on what the row says: T316 changed
    # the signed-out composition and every assertion that could have caught a
    # mistake lives here, in a script nothing obliged anyone to run. Coverage is
    # the row's own module (the pure label/status/monogram logic plus the async
    # sign-in it drives), the account state the CLI and the tray read the same
    # way, and the harness itself. MachineChooser.zig is deliberately NOT here
    # for the reason the chooser-resume row states: it hosts sixteen features
    # and moves about daily, and a GUI run gated on it would be due for reasons
    # this row cannot fail on.
    [pscustomobject]@{
        Name   = 'relay-account'
        Script = 'test\win32\relay-account.ps1'
        Stamp  = 'test\win32\relay-account.stamp.json'
        Covers = @(
            'src\apprt\win32\RelayAccountRow.zig',
            'src\remote\relay_signin.zig',
            # The account STORE itself (T972): the DPAPI account.dat a sign-in
            # writes and a sign-out removes, the legacy pre-T93 reader and the
            # renew-and-rotate seam. Sections 2, 3, 5 and 6 are the only
            # end-to-end proof of it, and until T972 it sat in no row at all.
            'src\remote\relay_account.zig',
            # The two records a sign-out leaves behind (T1424 pending
            # revocation, T1425 suspended enrollment). Their rules are unit
            # tested, but only section 9/10 of this harness proves the app
            # WRITES and REDEEMS them - that the machine actually comes off the
            # account and actually comes back - and neither file is reachable
            # from any other harness.
            'src\remote\relay_revoke_pending.zig',
            'src\remote\relay_suspend.zig',
            # What a sign-out does to the account's WINDOWS (T713). Its rules
            # are unit tested; only section 7b proves the app actually closes
            # them, spares the local one and leaves the far session running.
            'src\apprt\win32\relay_signout.zig',
            'test\win32\relay-account.ps1'
        )
    },
    # The SHIPPED sign-in configuration, against the real Google and the real
    # relay (T915). The row above proves the flow works against a FAKE relay
    # under GHOSTTY_GOOGLE_CLIENT_ID=cid-e2e, which is the right way to test the
    # mechanism and says nothing about whether the credential a delivered build
    # actually carries is a live one - T795 baked it and closed naming exactly
    # that gap. This harness asks Google, which answers for free and
    # unauthenticated: a client id that has been deleted, revoked, or issued as
    # the wrong application type is refused at the authorization endpoint, and
    # every delivered Windows build would then show the machine chooser's
    # sign-in as broken with nothing in the repo able to notice.
    #
    # Coverage is the two files that decide what gets dialed - the URL the
    # browser is sent to and the relay base baked in as the default - plus the
    # harness. Neither is reachable from the fake-relay run, which overrides
    # both.
    #
    # ADVISORY, and for the reason `rdp-session` above is: the subject is the
    # ENVIRONMENT rather than a code path. It needs the public internet, a live
    # third-party (Google) and a running relay, so a green run is evidence and a
    # red one may only mean the box is offline - which must never be able to
    # refuse a commit. Its teeth are in the run itself: section C proves the
    # check can say no, every time it passes.
    [pscustomobject]@{
        Name     = 'relay-signin-live'
        Script   = 'test\win32\relay-signin-live.ps1'
        Stamp    = 'test\win32\relay-signin-live.stamp.json'
        Advisory = $true
        Covers   = @(
            'src\remote\google_oauth.zig',
            'src\remote\relay_directory.zig',
            # Section F (T1683) reads back what CI bakes from the secret
            # these two pass along.
            '.github\workflows\release-windows.yml',
            'dist\windows-installer\build-release-artifacts.sh',
            'test\win32\relay-signin-live.ps1'
        )
    },
    # The chooser's TEXT FIELD (T990), the sibling of the activity-monitor row
    # above: both harnesses exist because a fixed-size UTF-8 destination behind
    # a win32 EDIT is a crash with a threshold, and neither floor lane can see
    # it - the conversion only runs behind an HWND. Coverage is the bounded
    # conversion itself (`utf16_text.zig`, which every text field in the app now
    # goes through) plus the harness. MachineChooser.zig is deliberately NOT
    # here for the reason the chooser-resume row states: it hosts sixteen
    # features and moves about daily, and a four-minute GUI run gated on it
    # would be due for reasons this script cannot fail on.
    [pscustomobject]@{
        Name   = 'machine-chooser'
        Script = 'test\win32\machine-chooser.ps1'
        Stamp  = 'test\win32\machine-chooser.stamp.json'
        Covers = @(
            'src\apprt\win32\utf16_text.zig',
            'test\win32\machine-chooser.ps1'
        )
    },
    # The chooser's SHAPE (T175, row T1021): the fixed 840x540 client, the
    # 260-wide washed machine column and its hairline rule, the detail pane
    # following the selection, Cancel alone in the footer, and the status strip
    # that wraps without clipping. Every one of those numbers is decided in
    # chooser_layout.zig; chooser_rows.zig is the row model the pixel probes
    # read. MachineChooser.zig IS here, on the chooser-selection precedent and
    # against the chooser-resume one: the wash, the rule and the footer are
    # PAINTED there from the layout's numbers, so a layout change the painter
    # does not honour is exactly the hole this row closes - and the run is
    # about a minute, not the four-minute harness the chooser-resume objection
    # is about.
    [pscustomobject]@{
        Name   = 'chooser-shape'
        Script = 'test\win32\ipc-machine-chooser.ps1'
        Stamp  = 'test\win32\ipc-machine-chooser.stamp.json'
        Covers = @(
            'src\apprt\win32\chooser_layout.zig',
            'src\apprt\win32\chooser_rows.zig',
            'src\apprt\win32\MachineChooser.zig',
            'test\win32\ipc-machine-chooser.ps1'
        )
    },
    # The picker's MODALITY (T712). Mac made the New Window picker modeless in
    # 78a21daa8 so you can keep working - and watch the roster react - while it
    # is up; the win32 half was one `EnableWindow(owner, 0)` in
    # `MachineChooser.open`, and nothing but this harness can see that line go
    # back. It covers MachineChooser.zig despite the caution on the rows above,
    # because the property lives in that file and nowhere else and the run is
    # under a minute - the objection there is a FOUR-minute harness, not a gate
    # on a busy file as such (`chooser-selection` covers it for the same shape
    # of reason).
    [pscustomobject]@{
        Name   = 'chooser-modeless'
        Script = 'test\win32\chooser-modeless.ps1'
        Stamp  = 'test\win32\chooser-modeless.stamp.json'
        Covers = @(
            'src\apprt\win32\MachineChooser.zig',
            'test\win32\chooser-modeless.ps1'
        )
    },
    # A window closed with a dialog up takes that dialog with it (T3012): the
    # rename and banner dialogs and the machine chooser, each closed by
    # `+close` and `+close --force`, judged on the app's GDI count against a
    # no-dialog control. Window.zig is where `dismissDialogs` lives, but it is
    # left out on the chooser-modeless reasoning above (every Window.zig edit
    # would make it due); the dialogs' own teardown is what it covers.
    [pscustomobject]@{
        Name   = 'window-close-dialogs'
        Script = 'test\win32\window-close-dialogs.ps1'
        Stamp  = 'test\win32\window-close-dialogs.stamp.json'
        Covers = @(
            'src\apprt\win32\RenameDialog.zig',
            'src\apprt\win32\BannerDialog.zig',
            'test\win32\window-close-dialogs.ps1'
        )
    },
    # The isolation meta-check (T680): the only thing that fails when a
    # test\win32 script drives the CLI with no private IPC endpoint - the
    # defect class that reads the user's own panes. The property must be
    # re-proved whenever ANY script changes; since T1962 the `harness-floor`
    # row is what makes it so (see the note above).
    #
    # T1962 - WHY THE CORPUS AUDITS NO LONGER COVER `test\win32\*.ps1` THEMSELVES.
    # Every row from here to `stderr-capture`, plus desktop-launch,
    # command-resolve, argv-hazard, unroll-count, dip-rounding and seam-audit
    # further down, is a harness-floor member, and the `harness-floor` row
    # carries the corpus-wide net for all of them: any edit under test\win32\
    # makes that row due, and its scoped run executes every turn-tier member.
    # When each member ALSO watched the whole corpus, one script edit made
    # fifteen rows due (28 of the last 36 feature commits), `acceptance-parallel
    # due` ran each member on its own and then the floor ran it again, and the
    # `daily` member command-resolve (~3 min) ran every turn in spite of T1958's
    # tiering. A member row now names only its own family -
    # its script, its analyzer library, any registry or baseline, and whatever
    # OUTSIDE test\win32\ it reads (src\, scripts\), which the floor row does not
    # cover. The corpus property is still re-proved on every test edit; it is
    # proved once, by the floor, instead of twice.
    [pscustomobject]@{
        Name   = 'isolation-meta'
        Script = 'test\win32\isolation-meta.ps1'
        Stamp  = 'test\win32\isolation-meta.stamp.json'
        Covers = @(
            'test\win32\isolation-meta.ps1',
            'test\win32\lib\Isolation.ps1'
        )
    },
    # The launch pre-flight meta-check (T1033): the only thing that fails when
    # a test\win32 script LAUNCHES the app without asking whether the exe is a
    # debug build - i.e. whether it is about to open windows in the user's own
    # terminal and grade a binary nobody here built. Covers lib\ as well as the
    # top level, because the seam it exercises (Start-OnTestDesktop's own
    # pre-flight, which ~80 GUI scripts inherit) lives in lib\TestDesktop.ps1.
    # Static text plus a handful of stub calls, about a second.
    [pscustomobject]@{
        Name   = 'launch-preflight'
        Script = 'test\win32\launch-preflight-audit.ps1'
        Stamp  = 'test\win32\launch-preflight-audit.stamp.json'
        Covers = @(
            'test\win32\launch-preflight-audit.ps1',
            'test\win32\lib\BuildMode.ps1',
            'test\win32\lib\TestDesktop.ps1'
        )
    },
    # The verdict/exit meta-check (T221, given a guard by T963): a script that
    # PRINTS failure and EXITS 0 reports a red run to the loop as green. Its two
    # siblings above were guarded and this one was not, so it sat red at HEAD
    # until T883 happened to run it by hand - which is the exact question this
    # table answers, asked about the audit that answers it. Same wide net and
    # the same reason: the sweep reads every acceptance script, so a new script
    # (or a new verdict tail on an old one) must re-prove the property. lib\ is
    # covered because the analyzer lives there. AST over source, about a second.
    [pscustomobject]@{
        Name   = 'verdict-exit'
        Script = 'test\win32\verdict-exit-audit.ps1'
        Stamp  = 'test\win32\verdict-exit-audit.stamp.json'
        Covers = @(
            'test\win32\verdict-exit-audit.ps1',
            'test\win32\lib\VerdictExitAudit.ps1'
        )
    },
    # The teardown meta-check (T1517): a harness's cleanup finishes in bounded
    # time. `relay-account.ps1` reached its last assertion and then sat in its
    # top-level `finally` for 25+ minutes - `Stop-Job` waiting on a job parked
    # inside `AcceptTcpClient()`, which can never acknowledge - so a run that
    # had done all of its work reported no verdict, no exit code, and held the
    # per-user pipe against everything queued behind it. Same wide net as its
    # siblings: section D is a rule about the CORPUS, so any new or edited
    # acceptance script must re-prove that no job of its can park where a stop
    # cannot reach it. Three loopback fixtures plus a text sweep, about 20s.
    [pscustomobject]@{
        Name   = 'job-teardown'
        Script = 'test\win32\job-teardown.ps1'
        Stamp  = 'test\win32\job-teardown.stamp.json'
        Covers = @(
            'test\win32\job-teardown.ps1',
            'test\win32\lib\JobTeardown.ps1',
            # T1519: section E drives these three helpers' teardowns.
            'test\win32\lib\FakeRelay.ps1',
            'test\win32\lib\FakeAgentRelay.ps1',
            'test\win32\lib\PipeBridge.ps1',
            # T1520: section G races this reader against a live appender.
            'test\win32\lib\SharedLog.ps1'
        )
    },
    # One shared kill for the app under test and its sibling agent (T351). T248
    # hoisted it and converted 19 scripts; three weeks later 133 scripts carried
    # a private copy again, four of them redefining the shared NAME so the copy
    # won inside the process. A sweep alone has already been tried, and the
    # regrowth is what a sweep alone buys. Same wide net as the audits above,
    # for the same reason: the property is about the corpus, so any new or
    # edited acceptance script must re-prove it. Static text over source, about
    # a second.
    [pscustomobject]@{
        Name   = 'cleanslate'
        Script = 'test\win32\cleanslate-audit.ps1'
        Stamp  = 'test\win32\cleanslate-audit.stamp.json'
        Covers = @(
            'test\win32\cleanslate-audit.ps1',
            'test\win32\lib\CleanSlate.ps1',
            'test\win32\lib\CleanSlateAudit.ps1'
        )
    },
    # The host-dependent capture meta-check (T883): a merged stream formatted
    # through Out-String reads differently in every host - decorated and
    # wrapped where one can format, blank where none can - so a stderr-text
    # oracle can pass for the wrong reason or fail for a phantom one. 14 red
    # asserts in viewer-panes.ps1 hid behind that for months (T526), and the
    # split brain is the worst part: green when a human runs the script by
    # hand, blind in the loop. Same wide net as isolation-meta, for the same
    # reason - the property must be re-proved whenever ANY script changes, and
    # the scan is AST over source in about a second. lib\ IS covered here: one
    # of the 56 swept sites was in lib\BuildMode.ps1.
    # The launch-capture sweep (T689): every launch of the app under test keeps
    # what the app said on its way out, either by naming a path or by going
    # through the helper that names one for it. Same wide net as the sweeps
    # above and for the same reason - the property is about the whole
    # directory, so ANY script gaining a launch has to re-prove it. Static over
    # source apart from one cmd.exe launch, a couple of seconds.
    # The persistence-declaration sweep (T158/T1012): every launch of the app
    # under test says whether it wants the previous launch's windows back. Same
    # wide net and the same reason as the launch-capture row below it - a
    # property of the whole directory, so any script that gains a launch has to
    # re-prove it. This row is why the count cannot quadruple unnoticed again:
    # nothing re-ran the sweep between 14 undeclared sites in August and 52 in
    # September, because no guard owned it. Static since T1572: a few seconds,
    # and it launches nothing (the live control is the next row).
    [pscustomobject]@{
        Name   = 'persistence-flag'
        Script = 'test\win32\persistence-flag.ps1'
        Stamp  = 'test\win32\persistence-flag.stamp.json'
        Covers = @(
            'test\win32\persistence-flag.ps1',
            'test\win32\lib\PersistenceSweep.ps1',
            'test\win32\lib\TestDesktop.ps1',
            'test\win32\lib\HarnessScope.ps1'
        )
    },
    # The live half of the row above (T1572): does a relaunch restore the last
    # run's window, and does `--session-persistence=false` stop it - the flag
    # every other acceptance script relies on. It used to be persistence-flag's
    # section C, which put a GUI run inside the harness floor (a source-sweep
    # lane) and made it the floor's one recurring false red. Its subject is the
    # PRODUCT, so it goes due when the restore code changes: the manifest writer
    # and reader, and the launch flag's plumbing. About two minutes (two GUIs).
    [pscustomobject]@{
        Name   = 'persistence-restore'
        Script = 'test\win32\persistence-restore.ps1'
        Stamp  = 'test\win32\persistence-restore.stamp.json'
        Covers = @(
            'test\win32\persistence-restore.ps1',
            'test\win32\lib\PaneLiveness.ps1',
            'src\apprt\win32\session_layout.zig',
            'src\apprt\win32\layout_blobs.zig',
            'src\apprt\win32\LocalAgent.zig'
        )
    },
    # T1079's end-to-end half (T1572): a `+split`/`+rearrange` with no explicit
    # anchor lands at the pane it was invoked FROM. It used to be a harness-floor
    # member, which made a two-window GUI run part of a source-sweep lane; the
    # floor is for static audits, and a row is how a behavior script stands. It
    # goes due on the three places the caller anchor lives: the CLI's seeding
    # (`apprt.ipc.seedCallerPane`), the precedence table
    # (`apprt.ipc.args.callerAnchorPane`) and the win32 server that honours it.
    [pscustomobject]@{
        Name   = 'caller-anchor'
        Script = 'test\win32\caller-anchor.ps1'
        Stamp  = 'test\win32\caller-anchor.stamp.json'
        Covers = @(
            'test\win32\caller-anchor.ps1',
            'src\apprt\ipc.zig',
            'src\apprt\ipc\args.zig',
            'src\apprt\win32\IpcHandlers.zig'
        )
    },
    [pscustomobject]@{
        Name   = 'stderr-launch-capture'
        Script = 'test\win32\stderr-launch-capture.ps1'
        Stamp  = 'test\win32\stderr-launch-capture.stamp.json'
        Covers = @(
            'test\win32\stderr-launch-capture.ps1',
            'test\win32\lib\PersistenceSweep.ps1',
            'test\win32\lib\TestDesktop.ps1',
            'docs\claude\testing.md'
        )
    },
    [pscustomobject]@{
        Name   = 'stderr-capture'
        Script = 'test\win32\stderr-capture-audit.ps1'
        Stamp  = 'test\win32\stderr-capture-audit.stamp.json'
        Covers = @(
            'test\win32\stderr-capture-audit.ps1',
            'test\win32\lib\StderrCaptureAudit.ps1',
            'docs\claude\testing.md'
        )
    },
    # The docs routing meta-check (T822): the pointers that make the
    # progressive-disclosure split navigable - the root routing table, every
    # `docs/claude/<file>.md` path cited in the tree, and every `<doc>
    # "<section>"` citation. The split shipped with two citations already
    # dangling at CLAUDE.md sections that had moved into a partition, and
    # nothing but a human reading validation criteria found them. Covering the
    # root and the whole partitions directory is the point: rename a heading or
    # a partition and the pointers at it must be re-proved. Static text, well
    # under a second.
    [pscustomobject]@{
        Name   = 'docs-routing'
        Script = 'test\win32\docs-routing.ps1'
        Stamp  = 'test\win32\docs-routing.stamp.json'
        Covers = @(
            'CLAUDE.md',
            'docs\claude\*.md',
            'docs\design\windows-parity-tasks.md',
            'docs\design\windows-parity-tasks-history.md',
            'test\win32\docs-routing.ps1'
        )
    },
    # The merge-terminology lint (T1097): "merge back" named three unrelated
    # operations - the cutover to `main`, an upstream pull FROM ghostty-org, and
    # upstreaming TO it (which never happens) - and reading one as another cost
    # a full round trip with the user twice in one day, plus a task filed on the
    # misreading. CLAUDE.md bans the bare phrase; this row is what keeps the ban
    # from decaying into a comment nobody checks. The net is wide on purpose:
    # the phrase can reappear in ANY doc, script or task file, so an edit to the
    # three disambiguating docs, to the tracker's live prose, or to the lint
    # itself must re-prove the tree. Static scan over tracked text, about a
    # second.
    [pscustomobject]@{
        Name   = 'merge-terminology'
        Script = 'test\win32\merge-terminology.ps1'
        Stamp  = 'test\win32\merge-terminology.stamp.json'
        Covers = @(
            'CLAUDE.md',
            'go.md',
            'docs\design\windows-parity-ship-workflow.md',
            'docs\design\windows-parity-upstream-pull-plan.md',
            'scripts\ship-readiness.ps1',
            'test\win32\merge-terminology.ps1'
        )
    },
    # The retired-claims lint (T1342): a sentence the code made false must not
    # come back. T1158 corrected "the agent pipe has no env override" in one
    # file and the same claim stood in four more for twelve days (T490). The
    # registry is the library; the scan is the whole tracked tree, so the row
    # covers the registry, the harness, and the docs and harness headers where
    # the seed claim lived - an edit to any of them re-proves the tree. Static
    # scan, a few seconds.
    [pscustomobject]@{
        Name   = 'doc-claims'
        Script = 'test\win32\doc-claims.ps1'
        Stamp  = 'test\win32\doc-claims.stamp.json'
        Covers = @(
            'CLAUDE.md',
            'go.md',
            'docs\claude\*.md',
            'test\win32\lib\BuildMode.ps1',
            'test\win32\lib\Isolation.ps1',
            'test\win32\lib\RetiredClaims.ps1',
            'test\win32\doc-claims.ps1'
        )
    },
    # The control-character lint (T1231): a text file holding a real 0x07/0x08/
    # 0x0c where a backslash escape was meant. Fifteen files were in that state,
    # and one of them was THIS file's own coverage table - `src\apprt\win32\...`
    # written as `src<0x07>pprt\...`, a path that could never resolve, in a guard
    # row whose whole job is to resolve paths. Coverage is deliberately narrow:
    # the scanner, its two callers (the loop's pre-commit validate and the git
    # hook that covers the other window sharing this tree) and the harness. The
    # tree it scans is NOT in the list - every commit would make the guard due,
    # which is what the pre-commit hook already answers per commit. About two
    # seconds.
    [pscustomobject]@{
        Name   = 'control-char-scan'
        Script = 'test\win32\control-char-scan.ps1'
        Stamp  = 'test\win32\control-char-scan.stamp.json'
        Covers = @(
            'scripts\control-char-scan.ps1',
            'scripts\lib\EscapeDamage.ps1',
            'scripts\githooks\pre-commit',
            'test\win32\control-char-scan.ps1'
        )
    },
    # The doubled-ledger-entry check (T1025): git's union driver merges the two
    # shared ledgers without ever conflicting, so a doubled entry is noticed here
    # or nowhere. .gitattributes is covered because it IS the ledger list - the
    # scanner reads its merge=union rows rather than naming files - and an edit
    # there changes what is checked. The ledgers themselves are NOT covered: they
    # change every turn, and validate already scans them on every commit. A few
    # seconds.
    [pscustomobject]@{
        Name   = 'ledger-dupes'
        Script = 'test\win32\ledger-dupes.ps1'
        Stamp  = 'test\win32\ledger-dupes.stamp.json'
        Covers = @(
            '.gitattributes',
            'scripts\ledger-dupes.ps1',
            'test\win32\ledger-dupes.ps1'
        )
    },
    # The file-size ratchet (T4393): no source file grows past its line ceiling.
    # Narrow on purpose, like the two rows above - the ratchet, its budget, its
    # two callers and the harness. The source tree it measures is NOT in the
    # list: the pre-commit hook already answers that per commit, and every
    # commit would make the guard due. A few seconds.
    [pscustomobject]@{
        Name   = 'file-size-ratchet'
        Script = 'test\win32\file-size-ratchet.ps1'
        Stamp  = 'test\win32\file-size-ratchet.stamp.json'
        Covers = @(
            'scripts\file-size-ratchet.ps1',
            'scripts\file-size-budget.tsv',
            'scripts\githooks\pre-commit',
            'test\win32\file-size-ratchet.ps1'
        )
    },
    # The agent's BUILD STAMP vs what the agent is actually built from (T784).
    # The stamp is the binary's self-update identity, so a path list narrower
    # than the compiler's input set makes two different agents read as the same
    # build - silently, on the user's box. Coverage is the recipe that derives
    # the stamp, the two readers that compare stamps, the scanner and the
    # harness. The 900-file input set itself is NOT in the list: the scanner
    # recomputes it from the build manifest on every run, so listing it would
    # make the guard due on every commit to src\ while proving nothing extra.
    # About a minute (a cached agent build, then a file scan).
    [pscustomobject]@{
        Name   = 'agent-stamp-inputs'
        Script = 'test\win32\agent-stamp-inputs.ps1'
        Stamp  = 'test\win32\agent-stamp-inputs.stamp.json'
        Covers = @(
            'src\build\GhosttyAgent.zig',
            'src\remote\agent_build.zig',
            'src\apprt\win32\agent_upgrade.zig',
            'scripts\agent-stamp-inputs.ps1',
            'test\win32\agent-stamp-inputs.ps1'
        )
    },
    # The chooser's SELECTION TREATMENT (T828): the pixels a user reported as "a
    # loud purple pill with a thick purple outline". Coverage is the row model
    # that resolves the pill, the mark and the rim (chooser_rows.zig), the
    # painter that draws them (MachineChooser.zig's drawRow), the session card's
    # copy of the same treatment (chooser_sessions.zig / SessionRoster.zig) and
    # the harness. MachineChooser.zig IS here, unlike the chooser-resume row
    # above, because the defect lived in the painter: a model change that the
    # painter does not draw is exactly the hole this guard exists to close, and
    # the run is under a minute.
    [pscustomobject]@{
        Name   = 'chooser-selection'
        Script = 'test\win32\chooser-selection.ps1'
        Stamp  = 'test\win32\chooser-selection.stamp.json'
        Covers = @(
            'src\apprt\win32\list_selection.zig',
            'src\apprt\win32\chooser_rows.zig',
            'src\apprt\win32\chooser_sessions.zig',
            'src\apprt\win32\MachineChooser.zig',
            'src\apprt\win32\SessionRoster.zig',
            'src\apprt\win32\session_roster_input.zig',
            'src\apprt\win32\session_roster_paint.zig',
            'src\apprt\win32\session_roster_rows.zig',
            'test\win32\chooser-selection.ps1',
            # T1372: its focused-fill wait polls through this
            'test\win32\lib\PaintWait.ps1'
        )
    },
    # The PROCESS TABLE's selection treatment (T1008): the second list on this
    # platform, and the one that was still wearing the accent pill T828 retired
    # on the chooser. Coverage is the shared model both lists resolve their
    # colours from (list_selection.zig), the painter that draws them
    # (ActivityMonitor.zig's paintTable / paintTableFocus) and the harness.
    #
    # ActivityMonitor.zig is deliberately in TWO rows - here and in
    # 'activity-monitor' above - because the panel makes two separate claims and
    # neither harness can check the other's: activity-monitor drives the panel's
    # behavior and reads its log, and this one reads the pixels of one row. A
    # painter edit owes both, which is the honest answer; the alternative is a
    # hole exactly where T1008's defect lived.
    [pscustomobject]@{
        Name   = 'activity-selection'
        Script = 'test\win32\activity-selection.ps1'
        Stamp  = 'test\win32\activity-selection.stamp.json'
        Covers = @(
            'src\apprt\win32\list_selection.zig',
            'src\apprt\win32\ActivityMonitor.zig',
            'test\win32\activity-selection.ps1'
        )
    },
    # The Activity Monitor's "Window / Pane" column (T709). A THIRD row for the
    # same panel, and for the reason the two above are separate from each other:
    # this one asserts what neither can reach - that attribution ran against the
    # LIVE window list, that the label follows the window the user renamed, and
    # that two real panes get two different strings. The pure half
    # (`activity_panes.zig`) carries its own unit tests in the `none` lane and is
    # deliberately NOT covered here, so a rule edit fires the lane and not this
    # gate; what IS covered is the impure collector, which lives in
    # `activity_view.zig`.
    [pscustomobject]@{
        Name   = 'activity-pane-column'
        Script = 'test\win32\activity-pane-column.ps1'
        Stamp  = 'test\win32\activity-pane-column.stamp.json'
        Covers = @(
            'src\apprt\win32\activity_view.zig',
            'test\win32\activity-pane-column.ps1'
        )
    },
    # The Activity Monitor on a REMOTE machine (T1419). The panel a remote
    # window opens is BORROWED - no dial, no relay - and it is the only shape in
    # which the panel's IDENTITY is derived twice: once by the window that opens
    # it (`Window.activityPanelSource`) and once by the carousel card the same
    # machine gets (`activity_machines.refreshWindowMachines`, keyed through
    # `activity_borrow.sourceId`). T610 edited the first and not the second, and
    # a direct-host box answered to two names a click apart - `127.0.0.1` from
    # the palette, `127.0.0.1:47913` after a trip through the carousel - with
    # this harness's sections A and B red for a day and nothing obliged to run
    # it. `Window.zig` is on the list despite moving for a hundred unrelated
    # reasons, because the entry point that names the panel lives there and its
    # absence is exactly how the drift shipped.
    #
    # `activity_probe_conn.zig` joined in T1040: section H is the only place a
    # per-card probe dials and CONNECTS (an inactive card carrying live numbers
    # from its own connection, and close handing every probe back), and the
    # module had no unit tests and no row.
    [pscustomobject]@{
        Name   = 'activity-monitor-remote'
        Script = 'test\win32\activity-monitor-remote.ps1'
        Stamp  = 'test\win32\activity-monitor-remote.stamp.json'
        Covers = @(
            'src\apprt\win32\activity_borrow.zig',
            'src\apprt\win32\activity_machines.zig',
            'src\apprt\win32\activity_probe_conn.zig',
            'src\apprt\win32\Window.zig',
            # T3493: windowWndProc, which every message this row drives passes through, lives here.
            'src\apprt\win32\window_wndproc.zig',
            # T3468: setRemoteMachine and adoptRelayNames moved out of Window.zig into this plane.
            'src\apprt\win32\window_tab_open.zig',
            # T3466: openActivityMonitor and activityPanelSource moved out of
            # Window.zig into this plane.
            'src\apprt\win32\window_geometry.zig',
            'test\win32\activity-monitor-remote.ps1'
        )
    },
    # The probe's OTHER half (T298, row T1040): a directory machine that
    # refuses the dial. activity-monitor-remote.ps1 cannot reach it - every card
    # in that fixture exists because a window is connected, so every card is
    # reachable - which is why this harness exists, and until T1040 it was in no
    # row at all, so it had no stamp and could never be reported stale.
    # `activity_probe_conn.zig` is the dial and its failure arm,
    # `activity_machines.zig` turns the directory entry into a card (claim A).
    # The backoff policy itself (`activity_probe.zig`) is pure and unit-tested,
    # and stays out by the table's convention; section C is the end-to-end
    # check that the policy is actually consulted.
    [pscustomobject]@{
        Name   = 'activity-monitor-probe-fail'
        Script = 'test\win32\activity-monitor-probe-fail.ps1'
        Stamp  = 'test\win32\activity-monitor-probe-fail.stamp.json'
        Covers = @(
            'src\apprt\win32\activity_probe_conn.zig',
            'src\apprt\win32\activity_machines.zig',
            'test\win32\activity-monitor-probe-fail.ps1'
        )
    },
    # The Activity Monitor's DIALED path (T297) - the third row on
    # ActivityMonitor.zig, for the same reason there is a second: it is the only
    # harness that runs a dial at all. 'activity-monitor' drives a LOCAL panel
    # and 'activity-monitor-remote' a BORROWED one, so the code that owns a
    # transport - startDial, onDialed, adoptDial, and close's shutdown-then-join
    # - is reachable from neither. `relay_dial.zig` is covered because the dial
    # IS that call, and `lib\FakeRelay.ps1` because the whole success case
    # exists only through its bridge: a change to either can make this harness
    # pass over a path it never took.
    #
    # `activity_dial.zig` joined the list in T329, and its absence until then is
    # the failure mode this table exists to prevent: T299 MOVED startDial /
    # onDialed / adoptDial / teardownSource out of `ActivityMonitor.zig` into a
    # file of their own, and the row that named those four functions in its own
    # comment kept pointing at the file they had left. An edit to the connection
    # plane made nothing due.
    [pscustomobject]@{
        Name   = 'activity-monitor-dialed'
        Script = 'test\win32\activity-monitor-dialed.ps1'
        Stamp  = 'test\win32\activity-monitor-dialed.stamp.json'
        Covers = @(
            'src\apprt\win32\ActivityMonitor.zig',
            'src\apprt\win32\activity_dial.zig',
            'src\remote\relay_dial.zig',
            'test\win32\lib\FakeRelay.ps1',
            'test\win32\activity-monitor-dialed.ps1'
        )
    },
    # The shared test-desktop library itself (T303). lib\TestDesktop.ps1 is what
    # every GUI acceptance script in this suite stands on - the desktop, the
    # input, the capture and the capture's GUARDS - and until now nothing
    # obliged anyone to run its acceptance after editing it, which is this
    # table's whole subject asked about its own foundation. A guard that grew
    # teeth here (T214's class refusal, T303's uniform refusal) is precisely
    # what a silent edit could file back down: both refuse a capture, and a
    # refusal that stops firing turns green without turning red first. About
    # two minutes, off the input desktop.
    [pscustomobject]@{
        Name   = 'test-desktop'
        Script = 'test\win32\test-desktop-harness.ps1'
        Stamp  = 'test\win32\test-desktop-harness.stamp.json'
        Covers = @(
            'test\win32\lib\TestDesktop.ps1',
            # T1100: the capability declaration is the same foundation asked the
            # other way round - what the desktop CANNOT do, and therefore which
            # scripts skip rather than fail. Section Z of the harness is the only
            # thing that drives its skip path.
            'test\win32\lib\DesktopCapability.ps1',
            # T1794: the user-presence gate `-Interactive` now asks first.
            # Section B2 drives every signal and both forced directions.
            'test\win32\lib\UserPresence.ps1',
            'test\win32\test-desktop-harness.ps1'
        )
    },
    # A whole click never leaves a modal move/size loop behind (T1141). The
    # cancel lives in lib\TestDesktop.ps1's click path and every GUI script
    # leans on it, so the one harness that constructs the stale-held-button
    # state (and goes red without the cancel) runs whenever that library or the
    # caption hit test it aims at changes. About thirty seconds.
    [pscustomobject]@{
        Name   = 'caption-click-modal'
        Script = 'test\win32\caption-click-modal.ps1'
        Stamp  = 'test\win32\caption-click-modal.stamp.json'
        Covers = @(
            'test\win32\lib\TestDesktop.ps1',
            'src\apprt\win32\caption_layout.zig',
            'test\win32\caption-click-modal.ps1',
            # T3487: the caption hit-test and the NC button down/up handlers live here.
            'src\apprt\win32\window_caption.zig'
        )
    },
    # The P1-P3 floor's fixture gate (T1285). The floor is what CLAUDE.md names
    # as the bar for every change, and on 2026-09-02 it scored sixteen product
    # failures for an app that had simply stopped answering - its fixture verbs
    # were called with `[void](...)`, so the one thing that would have said so
    # was thrown away. lib\FloorFixture.ps1 is the refusal that replaced them,
    # and a refusal is only a refusal while it can still fire: section B of the
    # harness constructs an unreachable app and demands ONE setup failure rather
    # than a cascade. The three floor scripts ride along because they are the
    # only callers, so an edit that quietly reverts one back to `[void]` has to
    # answer to the same harness. About a minute.
    [pscustomobject]@{
        Name   = 'ipc-floor-setup'
        Script = 'test\win32\ipc-floor-setup.ps1'
        Stamp  = 'test\win32\ipc-floor-setup.stamp.json'
        Covers = @(
            'test\win32\lib\FloorFixture.ps1',
            'test\win32\ipc-floor-setup.ps1',
            'test\win32\ipc-p1.ps1',
            'test\win32\ipc-p2.ps1',
            'test\win32\ipc-p3.ps1'
        )
    },
    # A RED run's transcript must outlive the re-run (T900). On 2026-08-16 the
    # floor's only observed flake wrote a full transcript to a FIXED path and
    # the green re-run ninety seconds later truncated it, so the one piece of
    # evidence anybody ever had lasted about as long as it took to type the
    # re-run. lib\Transcript.ps1 is the keeper that replaced it, and a keeper is
    # only a keeper while it can still fire: section D of the harness runs a
    # throwaway harness red, then green twice, and demands the preserved file
    # come out byte for byte. The seven teed harnesses ride along because
    # section F is what stops one of them quietly reverting to the fixed-path
    # shape. Pure PowerShell, no exe, about ten seconds.
    [pscustomobject]@{
        Name   = 'fail-transcript'
        Script = 'test\win32\fail-transcript.ps1'
        Stamp  = 'test\win32\fail-transcript.stamp.json'
        Covers = @(
            'test\win32\lib\Transcript.ps1',
            'test\win32\fail-transcript.ps1',
            'test\win32\ipc-p1.ps1',
            'test\win32\ipc-p2.ps1',
            'test\win32\ipc-p3.ps1',
            'test\win32\cli-argv-fidelity.ps1',
            'test\win32\ipc-floor-setup.ps1',
            'test\win32\ipc-list-session-id.ps1',
            'test\win32\ipc-target-exists-note.ps1',
            # T3377: section I drives the postmortem writers through a teed
            # body, so a change to how they print is a change to what a red
            # transcript holds.
            'test\win32\lib\GuiPostmortem.ps1'
        )
    },
    # A silent IPC client (T3105, Mac 1956f5f55): the bounded pipe I/O is
    # unit-tested over a real pipe, but whether other clients still get in
    # with the pool squatted, the silent ones are dropped, and quit is not
    # held up is only answered against the running app.
    [pscustomobject]@{
        Name   = 'ipc-silent-client'
        Script = 'test\win32\ipc-silent-client.ps1'
        Stamp  = 'test\win32\ipc-silent-client.stamp.json'
        Covers = @(
            'src\apprt\win32\IpcServer.zig',
            'src\apprt\win32\ipc_pipe_io.zig',
            'test\win32\ipc-silent-client.ps1'
        )
    },
    # A request queued at the instant of quit (T4144): the shutdown budget is
    # unit-tested, but whether the run loop answers the request in hand and
    # the app actually exits is only answered against the running app.
    # App.zig (where the loop lives) is left out: every unrelated edit there
    # would make this row due forever.
    [pscustomobject]@{
        Name   = 'quit-queued-ipc'
        Script = 'test\win32\quit-queued-ipc.ps1'
        Stamp  = 'test\win32\quit-queued-ipc.stamp.json'
        Covers = @(
            'src\apprt\win32\IpcServer.zig',
            'src\apprt\win32\ipc_stall_report.zig',
            'test\win32\quit-queued-ipc.ps1'
        )
    },
    # One deadline over ALL of a quit-to-install's teardown (T4147): the budget
    # against the IPC drain bound and the applier's wait is unit-tested, but
    # whether a stalled stage really ends in an exit, an install and a reopen
    # is only answered by the running app and a real applier. App.zig (where
    # the watchdog lives) is left out for the usual reason.
    [pscustomobject]@{
        Name   = 'quit-deadline'
        Script = 'test\win32\quit-deadline.ps1'
        Stamp  = 'test\win32\quit-deadline.stamp.json'
        Covers = @(
            'src\apprt\win32\quit_deadline.zig',
            'test\win32\quit-deadline.ps1',
            'test\win32\lib\ApplierSandbox.ps1'
        )
    },
    # The pane stash (T1827): the model's invariants are unit-tested in every
    # lane, but whether the window actually hides, sizes, refuses and restores
    # a stashed pane is only answered by the acceptance script. Covers the pure
    # model and the harness itself; Window.zig is deliberately left out, since
    # every unrelated edit there would make this row due forever.
    [pscustomobject]@{
        Name   = 'ipc-stash'
        Script = 'test\win32\ipc-stash.ps1'
        Stamp  = 'test\win32\ipc-stash.stamp.json'
        Covers = @(
            'src\apprt\win32\pane_stash.zig',
            'test\win32\ipc-stash.ps1'
        )
    },
    # Close undo (T1825): the expiring stack and the re-insertion anchor are
    # unit-tested in every lane, but whether a closed pane or tab is really
    # parked (hidden, shell alive, session held at the agent), comes back in
    # its slot on ctrl+shift+z, and is really ended when the undo expires is
    # only answered on the box. Window.zig is left out for the ipc-stash row's
    # reason.
    [pscustomobject]@{
        Name   = 'close-undo'
        Script = 'test\win32\close-undo.ps1'
        Stamp  = 'test\win32\close-undo.stamp.json'
        Covers = @(
            'src\apprt\win32\close_undo.zig',
            'src\apprt\win32\CloseUndo.zig',
            'test\win32\close-undo.ps1'
        )
    },
    # `+close --force` and the refusal of a plain +close over a close
    # confirmation (T2938, Mac 4b558ab8f): the open-dialog registry is
    # unit-tested, but whether the dialog is really answered, the window really
    # survives a Cancel, and the forced close really skips the undo (shell
    # exits, HWND destroyed, agent session ended) is only answered on the box.
    # Window.zig and App.zig are left out for the ipc-stash row's reason.
    [pscustomobject]@{
        Name   = 'close-force'
        Script = 'test\win32\close-force.ps1'
        Stamp  = 'test\win32\close-force.stamp.json'
        Covers = @(
            'src\apprt\win32\open_dialogs.zig',
            'src\apprt\win32\ConfirmDialog.zig',
            'src\apprt\win32\confirm_dialog_layout.zig',
            'src\apprt\win32\confirm_dialog_window.zig',
            'test\win32\close-force.ps1'
        )
    },
    # `+rearrange` can be undone (T2234, Mac "Rearrange Layout"): the previous
    # layout is parked on the close-undo stack, panes it left out alive and
    # hidden until the undo expires. Covers the pure shape/reconcile module,
    # the window glue, the stack it rides on, the verb that registers it, and
    # the harness.
    [pscustomobject]@{
        Name   = 'rearrange-undo'
        Script = 'test\win32\rearrange-undo.ps1'
        Stamp  = 'test\win32\rearrange-undo.stamp.json'
        Covers = @(
            'src\apprt\win32\layout_undo.zig',
            'src\apprt\win32\LayoutUndo.zig',
            'src\apprt\win32\CloseUndo.zig',
            'test\win32\rearrange-undo.ps1'
        )
    },
    # A pane DRAG is one undoable step (T4317, Mac "Move Pane"): the tabs a
    # drop touches are recorded by identity before it, and undo/redo rebuild
    # them together. Covers the record and its replay, the stack it rides on,
    # the shared rebuild rule, the drop site, and the harness.
    [pscustomobject]@{
        Name   = 'pane-drag-undo'
        Script = 'test\win32\pane-drag-undo.ps1'
        Stamp  = 'test\win32\pane-drag-undo.stamp.json'
        Covers = @(
            'src\apprt\win32\MoveUndo.zig',
            'src\apprt\win32\CloseUndo.zig',
            'src\apprt\win32\layout_undo.zig',
            'src\apprt\gtk\move_undo_rules.zig',
            'src\apprt\win32\Window.zig',
            # T4433: the pane header paint and its commands, hit-tests, tabs and drop slots moved out of Window.zig into these planes.
            'src\apprt\win32\window_pane_header.zig',
            'src\apprt\win32\window_pane_header_cmds.zig',
            # T3493: windowWndProc, which every message this row drives passes through, lives here.
            'src\apprt\win32\window_wndproc.zig',
            # T3470: ownedDrop and dropDirection moved out of Window.zig into this plane.
            'src\apprt\win32\window_drop_targets.zig',
            # T3471: updateRearrangeDrag, endRearrangeDrag, blade geometry, tab dwell and the drag cursor moved out of Window.zig into this plane.
            'src\apprt\win32\window_rearrange_drag.zig',
            # T3472: every commit*Drop path (rearrange, gap, stash, list, sidebar, reorder, new tab, cross-tab, join, cross-window, pop-out) moved out of Window.zig into this plane.
            'src\apprt\win32\window_drop_commit.zig',
            # T3473: adoptPane, parking and the single-window HWND hand-off, the drag ghost and drop preview, pop-out and the rearrange header metrics moved out of Window.zig into this plane.
            'src\apprt\win32\window_pane_handoff.zig',
            'test\win32\pane-drag-undo.ps1'
        )
    },
    # A pane's overlay popups leave the screen with the pane (T2012): a close
    # parked for undo hid the pane's window and left its banner, dim wash and
    # scrollbar standing over the neighbour for the whole undo window. Covers
    # the hide's two ends and the harness.
    [pscustomobject]@{
        Name   = 'close-overlays'
        Script = 'test\win32\close-overlays.ps1'
        Stamp  = 'test\win32\close-overlays.stamp.json'
        Covers = @(
            'src\apprt\win32\CloseUndo.zig',
            'src\apprt\win32\PaneView.zig',
            'test\win32\close-overlays.ps1'
        )
    },
    # The pane sidebar (T1828): its rules and geometry are unit-tested in every
    # lane, but whether the column is placed, pushes the grid over, paints, and
    # routes its clicks, toggle and chord is only answered on the box. Covers the
    # sidebar's own two files and the harness; Window.zig is left out for the
    # ipc-stash row's reason.
    [pscustomobject]@{
        Name   = 'pane-sidebar'
        Script = 'test\win32\pane-sidebar.ps1'
        Stamp  = 'test\win32\pane-sidebar.stamp.json'
        Covers = @(
            'src\apprt\win32\pane_sidebar.zig',
            'src\apprt\win32\pane_sidebar_tips.zig',
            'src\apprt\win32\PaneSidebar.zig',
            # T4448: the reorder motion (row drag tween, held-row paint, drag capture, reorder and settle clocks) moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_reorder_motion.zig',
            # T4449: the window/group item drag (cross-tray relayout, placement, finish/cancel, the held-item paint every sidebar paint calls) moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_item_drag.zig',
            # T4450: the composition tree, motion (sheen) and list transitions every sidebar paint and list change run moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_list_motion.zig',
            # T4451: the collapse/expand column glide (snapshot, width animation, frames, paintColumn) every sidebar paint runs moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_column.zig',
            'src\apprt\win32\sidebar_paint_rows.zig',
            'src\apprt\win32\sidebar_paint_heads.zig',
            'src\apprt\win32\sidebar_paint_tiles.zig',
            'src\apprt\win32\sidebar_hover_tips.zig',
            'src\apprt\win32\sidebar_search_rename.zig',
            'src\apprt\win32\sidebar_menus.zig',
            'src\apprt\win32\sidebar_wndproc.zig',
            'src\apprt\win32\sidebar_lifecycle.zig',
            # T4447: drop geometry, row-drag start, fonts and the paint primitives (theme, fills, text, paint, paintFrame) moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_drop_paint.zig',
            # T4446: the entry and group builders, header icons, layout and scrolling moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_entries.zig',
            # T4445: place, refresh, the roster hashing and log lines, and the all-windows order moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_refresh.zig',
            # T3467: paneSidebarMode, syncPaneSidebar and togglePaneSidebar moved out of Window.zig into this plane.
            'src\apprt\win32\window_pane_sidebar.zig',
            'test\win32\pane-sidebar.ps1'
        )
    },
    # The sidebar in the elevated pane style (T1850): the desk runs under the
    # column, the pinned panel is glass with no rule, and the rail takes the
    # panes' margin with none trailing. The insets and the material are
    # unit-tested in every lane; whether the sidebar's slice of the window's
    # desk lines up with the grid's, on screen, is only answered on the box.
    [pscustomobject]@{
        Name   = 'pane-sidebar-elevated'
        Script = 'test\win32\pane-sidebar-elevated.ps1'
        Stamp  = 'test\win32\pane-sidebar-elevated.stamp.json'
        Covers = @(
            'src\apprt\win32\chrome_comp.zig',
            'src\apprt\win32\pane_sidebar.zig',
            'src\apprt\win32\PaneSidebar.zig',
            # T4448: the reorder motion (row drag tween, held-row paint, drag capture, reorder and settle clocks) moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_reorder_motion.zig',
            # T4449: the window/group item drag (cross-tray relayout, placement, finish/cancel, the held-item paint every sidebar paint calls) moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_item_drag.zig',
            # T4450: the composition tree, motion (sheen) and list transitions every sidebar paint and list change run moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_list_motion.zig',
            # T4451: the collapse/expand column glide (snapshot, width animation, frames, paintColumn) every sidebar paint runs moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_column.zig',
            'src\apprt\win32\sidebar_paint_rows.zig',
            'src\apprt\win32\sidebar_paint_heads.zig',
            'src\apprt\win32\sidebar_paint_tiles.zig',
            'src\apprt\win32\sidebar_hover_tips.zig',
            'src\apprt\win32\sidebar_search_rename.zig',
            'src\apprt\win32\sidebar_menus.zig',
            'src\apprt\win32\sidebar_wndproc.zig',
            'src\apprt\win32\sidebar_lifecycle.zig',
            # T4447: drop geometry, row-drag start, fonts and the paint primitives (theme, fills, text, paint, paintFrame) moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_drop_paint.zig',
            # T4446: the entry and group builders, header icons, layout and scrolling moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_entries.zig',
            'src\apprt\win32\PaneDesk.zig',
            'src\apprt\win32\banner_card.zig',
            'test\win32\pane-sidebar-elevated.ps1'
        )
    },
    # Dragging the sidebar's edge (T1846): the pinned panel resizes between
    # 180 and 380 DIP and never unpins, the rail pulled out pins, and the
    # width is one preference for every window. The band and the drag rules
    # are unit-tested in every lane; whether a posted drag reaches the column,
    # relays the grid out and crosses windows is only answered on the box.
    [pscustomobject]@{
        Name   = 'pane-sidebar-resize'
        Script = 'test\win32\pane-sidebar-resize.ps1'
        Stamp  = 'test\win32\pane-sidebar-resize.stamp.json'
        Covers = @(
            'src\apprt\win32\pane_sidebar.zig',
            'src\apprt\win32\PaneSidebar.zig',
            # T4448: the reorder motion (row drag tween, held-row paint, drag capture, reorder and settle clocks) moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_reorder_motion.zig',
            # T4449: the window/group item drag (cross-tray relayout, placement, finish/cancel, the held-item paint every sidebar paint calls) moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_item_drag.zig',
            # T4450: the composition tree, motion (sheen) and list transitions every sidebar paint and list change run moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_list_motion.zig',
            # T4451: the collapse/expand column glide (snapshot, width animation, frames, paintColumn) every sidebar paint runs moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_column.zig',
            'src\apprt\win32\sidebar_paint_rows.zig',
            'src\apprt\win32\sidebar_paint_heads.zig',
            'src\apprt\win32\sidebar_paint_tiles.zig',
            'src\apprt\win32\sidebar_hover_tips.zig',
            'src\apprt\win32\sidebar_search_rename.zig',
            'src\apprt\win32\sidebar_menus.zig',
            'src\apprt\win32\sidebar_wndproc.zig',
            'src\apprt\win32\sidebar_lifecycle.zig',
            # T4447: drop geometry, row-drag start, fonts and the paint primitives (theme, fills, text, paint, paintFrame) moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_drop_paint.zig',
            # T4446: the entry and group builders, header icons, layout and scrolling moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_entries.zig',
            # T4445: place, refresh, the roster hashing and log lines, and the all-windows order moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_refresh.zig',
            # T3467: setPaneSidebarWidth, the drag tick and paneSidebarDragEnded moved out of Window.zig into this plane.
            'src\apprt\win32\window_pane_sidebar.zig',
            # T2265: the grip's accent bar, in the panel and in the gutter
            'src\apprt\win32\gutter_bar_dc.zig',
            'test\win32\pane-sidebar-resize.ps1',
            # T3483: the sidebar edge hover and drag it asserts (setSidebarEdgeHover, refreshSidebarEdge) and the gutter bar live here.
            'src\apprt\win32\window_gutter_input.zig'
        )
    },
    # The sidebar collapsing and expanding (T2291, Mac 543489bca): the grid's
    # cards glide over from where they were, each terminal resized once at the
    # end, while the column's width animates and the rail and panel crossfade.
    # The curve, the width and the compose are unit-tested; whether the column
    # and the panes actually pass through the middle on screen is the box's.
    [pscustomobject]@{
        Name   = 'pane-sidebar-glide'
        Script = 'test\win32\pane-sidebar-glide.ps1'
        Stamp  = 'test\win32\pane-sidebar-glide.stamp.json'
        Covers = @(
            'src\apprt\win32\PaneSidebar.zig',
            # T4448: the reorder motion (row drag tween, held-row paint, drag capture, reorder and settle clocks) moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_reorder_motion.zig',
            # T4449: the window/group item drag (cross-tray relayout, placement, finish/cancel, the held-item paint every sidebar paint calls) moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_item_drag.zig',
            # T4450: the composition tree, motion (sheen) and list transitions every sidebar paint and list change run moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_list_motion.zig',
            # T4451: the collapse/expand column glide (snapshot, width animation, frames, paintColumn) every sidebar paint runs moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_column.zig',
            'src\apprt\win32\sidebar_paint_rows.zig',
            'src\apprt\win32\sidebar_paint_heads.zig',
            'src\apprt\win32\sidebar_paint_tiles.zig',
            'src\apprt\win32\sidebar_hover_tips.zig',
            'src\apprt\win32\sidebar_search_rename.zig',
            'src\apprt\win32\sidebar_menus.zig',
            'src\apprt\win32\sidebar_wndproc.zig',
            'src\apprt\win32\sidebar_lifecycle.zig',
            # T4447: drop geometry, row-drag start, fonts and the paint primitives (theme, fills, text, paint, paintFrame) moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_drop_paint.zig',
            # T4446: the entry and group builders, header icons, layout and scrolling moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_entries.zig',
            # T4445: place, refresh, the roster hashing and log lines, and the all-windows order moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_refresh.zig',
            # T3467: setPaneSidebarExpanded and the column-shift/glide notes moved out of Window.zig into this plane.
            'src\apprt\win32\window_pane_sidebar.zig',
            'src\apprt\win32\pane_sidebar_xfade.zig',
            'src\apprt\win32\pane_sidebar_transition.zig',
            'src\apprt\win32\pane_stack_slide.zig',
            'test\win32\pane-sidebar-glide.ps1'
        )
    },
    # The sidebar's pin, hidden flag and width surviving a restart (T1847):
    # the new-window defaults file, the per-window session-layout fields and
    # which of the two a restore obeys. The parse/format and the manifest
    # round-trip are unit-tested; this is the relaunch.
    [pscustomobject]@{
        Name   = 'pane-sidebar-persist'
        Script = 'test\win32\pane-sidebar-persist.ps1'
        Stamp  = 'test\win32\pane-sidebar-persist.stamp.json'
        Covers = @(
            'src\apprt\win32\pane_sidebar_prefs.zig',
            'src\apprt\win32\PaneSidebar.zig',
            # T4448: the reorder motion (row drag tween, held-row paint, drag capture, reorder and settle clocks) moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_reorder_motion.zig',
            # T4449: the window/group item drag (cross-tray relayout, placement, finish/cancel, the held-item paint every sidebar paint calls) moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_item_drag.zig',
            # T4450: the composition tree, motion (sheen) and list transitions every sidebar paint and list change run moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_list_motion.zig',
            # T4451: the collapse/expand column glide (snapshot, width animation, frames, paintColumn) every sidebar paint runs moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_column.zig',
            'src\apprt\win32\sidebar_paint_rows.zig',
            'src\apprt\win32\sidebar_paint_heads.zig',
            'src\apprt\win32\sidebar_paint_tiles.zig',
            'src\apprt\win32\sidebar_hover_tips.zig',
            'src\apprt\win32\sidebar_search_rename.zig',
            'src\apprt\win32\sidebar_menus.zig',
            'src\apprt\win32\sidebar_wndproc.zig',
            'src\apprt\win32\sidebar_lifecycle.zig',
            # T4447: drop geometry, row-drag start, fonts and the paint primitives (theme, fills, text, paint, paintFrame) moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_drop_paint.zig',
            # T4446: the entry and group builders, header icons, layout and scrolling moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_entries.zig',
            # T4445: place, refresh, the roster hashing and log lines, and the all-windows order moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_refresh.zig',
            'src\apprt\win32\session_layout.zig',
            'test\win32\pane-sidebar-persist.ps1'
        )
    },
    # The sidebar's activity marks (T1843): a busy pane's mark shimmers, a
    # row's question badge breathes, the rail's corner "?" holds still, and a
    # stashed pane whose bell rang keeps a dot until it is looked at. The
    # timing is unit-tested in pane_sidebar_motion.zig; this proves the clock
    # really repaints, really stops, and that the bell reaches the row.
    [pscustomobject]@{
        Name   = 'pane-sidebar-activity'
        Script = 'test\win32\pane-sidebar-activity.ps1'
        Stamp  = 'test\win32\pane-sidebar-activity.stamp.json'
        Covers = @(
            'src\apprt\win32\pane_sidebar_motion.zig',
            'src\apprt\win32\PaneSidebar.zig',
            # T4448: the reorder motion (row drag tween, held-row paint, drag capture, reorder and settle clocks) moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_reorder_motion.zig',
            # T4449: the window/group item drag (cross-tray relayout, placement, finish/cancel, the held-item paint every sidebar paint calls) moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_item_drag.zig',
            # T4450: the composition tree, motion (sheen) and list transitions every sidebar paint and list change run moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_list_motion.zig',
            # T4451: the collapse/expand column glide (snapshot, width animation, frames, paintColumn) every sidebar paint runs moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_column.zig',
            'src\apprt\win32\sidebar_paint_rows.zig',
            'src\apprt\win32\sidebar_paint_heads.zig',
            'src\apprt\win32\sidebar_paint_tiles.zig',
            'src\apprt\win32\sidebar_hover_tips.zig',
            'src\apprt\win32\sidebar_search_rename.zig',
            'src\apprt\win32\sidebar_menus.zig',
            'src\apprt\win32\sidebar_wndproc.zig',
            'src\apprt\win32\sidebar_lifecycle.zig',
            # T4447: drop geometry, row-drag start, fonts and the paint primitives (theme, fills, text, paint, paintFrame) moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_drop_paint.zig',
            # T4446: the entry and group builders, header icons, layout and scrolling moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_entries.zig',
            # T4445: place, refresh, the roster hashing and log lines, and the all-windows order moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_refresh.zig',
            'test\win32\pane-sidebar-activity.ps1'
        )
    },
    # What the busy sheen costs (T1925, Mac 321e61d7c): a motion frame
    # repaints the moving pills alone, never the whole column. The dirty
    # tally is unit-tested in pane_sidebar_motion.zig; this proves a real
    # run's frames paint a fraction of the sidebar.
    [pscustomobject]@{
        Name   = 'pane-sidebar-motion-cost'
        Script = 'test\win32\pane-sidebar-motion-cost.ps1'
        Stamp  = 'test\win32\pane-sidebar-motion-cost.stamp.json'
        Covers = @(
            'src\apprt\win32\pane_sidebar_motion.zig',
            'src\apprt\win32\PaneSidebar.zig',
            # T4448: the reorder motion (row drag tween, held-row paint, drag capture, reorder and settle clocks) moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_reorder_motion.zig',
            # T4449: the window/group item drag (cross-tray relayout, placement, finish/cancel, the held-item paint every sidebar paint calls) moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_item_drag.zig',
            # T4450: the composition tree, motion (sheen) and list transitions every sidebar paint and list change run moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_list_motion.zig',
            # T4451: the collapse/expand column glide (snapshot, width animation, frames, paintColumn) every sidebar paint runs moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_column.zig',
            'src\apprt\win32\sidebar_paint_rows.zig',
            'src\apprt\win32\sidebar_paint_heads.zig',
            'src\apprt\win32\sidebar_paint_tiles.zig',
            'src\apprt\win32\sidebar_hover_tips.zig',
            'src\apprt\win32\sidebar_search_rename.zig',
            'src\apprt\win32\sidebar_menus.zig',
            'src\apprt\win32\sidebar_wndproc.zig',
            'src\apprt\win32\sidebar_lifecycle.zig',
            # T4447: drop geometry, row-drag start, fonts and the paint primitives (theme, fills, text, paint, paintFrame) moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_drop_paint.zig',
            # T4446: the entry and group builders, header icons, layout and scrolling moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_entries.zig',
            'test\win32\pane-sidebar-motion-cost.ps1'
        )
    },
    # What a scroll step costs (T2332, Mac 321e61d7c's other two numbers): 40
    # windows of two panes, every one unfolded on the all-windows list, a
    # dozen busy - a wheel step's full-column paint stays under Mac's pre-fix
    # 31 ms, and the app at rest is nowhere near a busy core.
    [pscustomobject]@{
        Name   = 'pane-sidebar-scroll-cost'
        Script = 'test\win32\pane-sidebar-scroll-cost.ps1'
        Stamp  = 'test\win32\pane-sidebar-scroll-cost.stamp.json'
        Covers = @(
            'src\apprt\win32\PaneSidebar.zig',
            # T4448: the reorder motion (row drag tween, held-row paint, drag capture, reorder and settle clocks) moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_reorder_motion.zig',
            # T4449: the window/group item drag (cross-tray relayout, placement, finish/cancel, the held-item paint every sidebar paint calls) moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_item_drag.zig',
            # T4450: the composition tree, motion (sheen) and list transitions every sidebar paint and list change run moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_list_motion.zig',
            # T4451: the collapse/expand column glide (snapshot, width animation, frames, paintColumn) every sidebar paint runs moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_column.zig',
            'src\apprt\win32\sidebar_paint_rows.zig',
            'src\apprt\win32\sidebar_paint_heads.zig',
            'src\apprt\win32\sidebar_paint_tiles.zig',
            'src\apprt\win32\sidebar_hover_tips.zig',
            'src\apprt\win32\sidebar_search_rename.zig',
            'src\apprt\win32\sidebar_menus.zig',
            'src\apprt\win32\sidebar_wndproc.zig',
            'src\apprt\win32\sidebar_lifecycle.zig',
            # T4447: drop geometry, row-drag start, fonts and the paint primitives (theme, fills, text, paint, paintFrame) moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_drop_paint.zig',
            # T4446: the entry and group builders, header icons, layout and scrolling moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_entries.zig',
            # T4445: place, refresh, the roster hashing and log lines, and the all-windows order moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_refresh.zig',
            'src\apprt\win32\pane_sidebar_scroll.zig',
            'src\apprt\win32\pane_sidebar_outline.zig',
            'test\win32\pane-sidebar-scroll-cost.ps1'
        )
    },
    # Each pane's own hue in the sidebar (T2278): the icons are drawn in it,
    # and hovering a row tints that pane - a popup glued to the pane, cut to
    # its card, faded back out on leave. The colours, pixels and curves are
    # unit-tested in pane_hue.zig; this proves the hover reaches the right
    # pane in the right colour.
    [pscustomobject]@{
        Name   = 'pane-sidebar-hue'
        Script = 'test\win32\pane-sidebar-hue.ps1'
        Stamp  = 'test\win32\pane-sidebar-hue.stamp.json'
        Covers = @(
            'src\apprt\win32\pane_hue.zig',
            'src\apprt\win32\HoverTint.zig',
            'src\apprt\win32\PaneSidebar.zig',
            # T4448: the reorder motion (row drag tween, held-row paint, drag capture, reorder and settle clocks) moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_reorder_motion.zig',
            # T4449: the window/group item drag (cross-tray relayout, placement, finish/cancel, the held-item paint every sidebar paint calls) moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_item_drag.zig',
            # T4450: the composition tree, motion (sheen) and list transitions every sidebar paint and list change run moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_list_motion.zig',
            # T4451: the collapse/expand column glide (snapshot, width animation, frames, paintColumn) every sidebar paint runs moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_column.zig',
            'src\apprt\win32\sidebar_paint_rows.zig',
            'src\apprt\win32\sidebar_paint_heads.zig',
            'src\apprt\win32\sidebar_paint_tiles.zig',
            'src\apprt\win32\sidebar_hover_tips.zig',
            'src\apprt\win32\sidebar_search_rename.zig',
            'src\apprt\win32\sidebar_menus.zig',
            'src\apprt\win32\sidebar_wndproc.zig',
            'src\apprt\win32\sidebar_lifecycle.zig',
            # T4447: drop geometry, row-drag start, fonts and the paint primitives (theme, fills, text, paint, paintFrame) moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_drop_paint.zig',
            # T4446: the entry and group builders, header icons, layout and scrolling moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_entries.zig',
            # T4445: place, refresh, the roster hashing and log lines, and the all-windows order moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_refresh.zig',
            'src\apprt\win32\PaneView.zig',
            'test\win32\pane-sidebar-hue.ps1'
        )
    },
    # A sidebar row's text lifted onto its icon's middle (T4378): the
    # letters' middle within 1 px of the icon's, at rest, busy, after
    # switches, a resize and a hover, in single-window mode.
    [pscustomobject]@{
        Name   = 'pane-sidebar-icon-align'
        Script = 'test\win32\pane-sidebar-icon-align.ps1'
        Stamp  = 'test\win32\pane-sidebar-icon-align.stamp.json'
        Covers = @(
            'src\apprt\win32\PaneSidebar.zig',
            # T4448: the reorder motion (row drag tween, held-row paint, drag capture, reorder and settle clocks) moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_reorder_motion.zig',
            # T4449: the window/group item drag (cross-tray relayout, placement, finish/cancel, the held-item paint every sidebar paint calls) moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_item_drag.zig',
            # T4450: the composition tree, motion (sheen) and list transitions every sidebar paint and list change run moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_list_motion.zig',
            # T4451: the collapse/expand column glide (snapshot, width animation, frames, paintColumn) every sidebar paint runs moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_column.zig',
            'src\apprt\win32\sidebar_paint_rows.zig',
            'src\apprt\win32\sidebar_paint_heads.zig',
            'src\apprt\win32\sidebar_paint_tiles.zig',
            'src\apprt\win32\sidebar_hover_tips.zig',
            'src\apprt\win32\sidebar_search_rename.zig',
            'src\apprt\win32\sidebar_menus.zig',
            'src\apprt\win32\sidebar_wndproc.zig',
            'src\apprt\win32\sidebar_lifecycle.zig',
            # T4447: drop geometry, row-drag start, fonts and the paint primitives (theme, fills, text, paint, paintFrame) moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_drop_paint.zig',
            # T4446: the entry and group builders, header icons, layout and scrolling moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_entries.zig',
            # T4445: place, refresh, the roster hashing and log lines, and the all-windows order moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_refresh.zig',
            'src\apprt\win32\pane_sidebar.zig',
            'test\win32\pane-sidebar-icon-align.ps1'
        )
    },
    # The quick terminal's slide on DWM (T2766): a slider thread carries it
    # through a stalled UI thread, lands it uncloaked with the host down, and
    # drops a stale answer after a reversal; the stepped arm is the control.
    # The slide's numbers are unit-tested in quick_terminal_slide.zig.
    [pscustomobject]@{
        Name   = 'quick-terminal-slide'
        Script = 'test\win32\quick-terminal-slide.ps1'
        Stamp  = 'test\win32\quick-terminal-slide.stamp.json'
        Covers = @(
            'src\apprt\win32\QuickTerminal.zig',
            'src\apprt\win32\QuickTerminalSlider.zig',
            'src\apprt\win32\quick_terminal_slide.zig',
            'test\win32\quick-terminal-slide.ps1'
        )
    },
    # The pane sidebar's own composition tree (T2765): built only when asked,
    # a layer hung on it, rebuilt after a device loss with the layer back on
    # the new generation. The back-off is unit-tested in child_comp.zig.
    # T2801: and a busy pill's sheen on that tree (comp vs stepped arms).
    [pscustomobject]@{
        Name   = 'sidebar-comp'
        Script = 'test\win32\sidebar-comp.ps1'
        Stamp  = 'test\win32\sidebar-comp.stamp.json'
        Covers = @(
            'src\apprt\win32\child_comp.zig',
            'src\apprt\win32\pane_sidebar_sheen_comp.zig',
            'src\apprt\win32\pane_sidebar_sheen_layers.zig',
            'src\renderer\comp_overlay.zig',
            'test\win32\sidebar-comp.ps1'
        )
    },
    # The sidebar's list transitions on the compositor (T2802): the scope
    # slide and a fold rendered once as layers on the column's tree, their
    # motion played by DWM - no frame composed on the UI thread. The crop,
    # mask and plans are unit-tested in pane_sidebar_transition_comp.zig.
    [pscustomobject]@{
        Name   = 'sidebar-transition-comp'
        Script = 'test\win32\sidebar-transition-comp.ps1'
        Stamp  = 'test\win32\sidebar-transition-comp.stamp.json'
        Covers = @(
            'src\apprt\win32\pane_sidebar_transition_comp.zig',
            'src\apprt\win32\pane_sidebar_xfade.zig',
            'src\apprt\win32\child_comp.zig',
            'src\renderer\comp_overlay.zig',
            'test\win32\sidebar-transition-comp.ps1'
        )
    },
    # A bell's `title` and `audio` features (T1890): the glyph in front of the
    # caption while the rung pane is unlooked-at, and the sound file played at
    # its volume. The strings and the volume mapping are unit-tested in
    # bell_math.zig; this proves a real BEL reaches the caption and the player.
    [pscustomobject]@{
        Name   = 'bell-features'
        Script = 'test\win32\bell-features.ps1'
        Stamp  = 'test\win32\bell-features.stamp.json'
        Covers = @(
            'src\apprt\win32\bell_math.zig',
            'src\apprt\win32\bell_audio.zig',
            'test\win32\bell-features.ps1',
            # T3486: the tab bell prefix and the bell-changed fan-out (tabBellPrefix, onPaneBellChanged) live here.
            'src\apprt\win32\window_titles.zig'
        )
    },
    # A pane going needs_input flashes its background window's taskbar button
    # (T2907, Mac's Dock bounce). The once-per-transition rule is unit-tested
    # in activity_attention.zig; this proves +set-state and OSC 7777 reach it.
    [pscustomobject]@{
        Name   = 'set-state-attention'
        Script = 'test\win32\set-state-attention.ps1'
        Stamp  = 'test\win32\set-state-attention.stamp.json'
        Covers = @(
            'src\apprt\win32\activity_attention.zig',
            'test\win32\set-state-attention.ps1'
        )
    },
    # The `border` bell feature (T1919): the frame popup's placement, width,
    # fade and teardown. Its pixels and curve are unit-tested in bell_math.zig;
    # this proves which pane gets the frame and that it follows the pane.
    [pscustomobject]@{
        Name   = 'bell-border'
        Script = 'test\win32\bell-border.ps1'
        Stamp  = 'test\win32\bell-border.stamp.json'
        Covers = @(
            'src\apprt\win32\window_overlays.zig',
            'src\apprt\win32\BellBorder.zig',
            'src\apprt\win32\bell_math.zig',
            'test\win32\bell-border.ps1'
        )
    },
    # Dragging panes into and out of the sidebar (T1844): the `.stash` drop
    # target and the row drag source. The resolver, preview and stash-order
    # rules are unit-tested in every lane; whether a posted drag from a row
    # actually stashes, reorders, restores and crosses windows is only answered
    # on the box. Window.zig is left out for the ipc-stash row's reason.
    [pscustomobject]@{
        Name   = 'pane-sidebar-drag'
        Script = 'test\win32\pane-sidebar-drag.ps1'
        Stamp  = 'test\win32\pane-sidebar-drag.stamp.json'
        Covers = @(
            'src\apprt\win32\pane_drop.zig',
            'src\apprt\win32\drop_highlight.zig',
            'src\apprt\win32\pane_stash.zig',
            'src\apprt\win32\PaneSidebar.zig',
            # T4448: the reorder motion (row drag tween, held-row paint, drag capture, reorder and settle clocks) moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_reorder_motion.zig',
            # T4449: the window/group item drag (cross-tray relayout, placement, finish/cancel, the held-item paint every sidebar paint calls) moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_item_drag.zig',
            # T4450: the composition tree, motion (sheen) and list transitions every sidebar paint and list change run moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_list_motion.zig',
            # T4451: the collapse/expand column glide (snapshot, width animation, frames, paintColumn) every sidebar paint runs moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_column.zig',
            'src\apprt\win32\sidebar_paint_rows.zig',
            'src\apprt\win32\sidebar_paint_heads.zig',
            'src\apprt\win32\sidebar_paint_tiles.zig',
            'src\apprt\win32\sidebar_hover_tips.zig',
            'src\apprt\win32\sidebar_search_rename.zig',
            'src\apprt\win32\sidebar_menus.zig',
            'src\apprt\win32\sidebar_wndproc.zig',
            'src\apprt\win32\sidebar_lifecycle.zig',
            # T4447: drop geometry, row-drag start, fonts and the paint primitives (theme, fills, text, paint, paintFrame) moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_drop_paint.zig',
            # T4446: the entry and group builders, header icons, layout and scrolling moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_entries.zig',
            # T4445: place, refresh, the roster hashing and log lines, and the all-windows order moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_refresh.zig',
            # T3470: beginSidebarDrag (the row drag source) moved out of Window.zig into this plane.
            'src\apprt\win32\window_drop_targets.zig',
            # T3471: updateRearrangeDrag, endRearrangeDrag, blade geometry, tab dwell and the drag cursor moved out of Window.zig into this plane.
            'src\apprt\win32\window_rearrange_drag.zig',
            # T3472: every commit*Drop path (rearrange, gap, stash, list, sidebar, reorder, new tab, cross-tab, join, cross-window, pop-out) moved out of Window.zig into this plane.
            'src\apprt\win32\window_drop_commit.zig',
            # T3473: adoptPane, parking and the single-window HWND hand-off, the drag ghost and drop preview, pop-out and the rearrange header metrics moved out of Window.zig into this plane.
            'src\apprt\win32\window_pane_handoff.zig',
            'test\win32\pane-sidebar-drag.ps1'
        )
    },
    # Acting on a pane from the sidebar (T1845): what a click, an Alt-click
    # and the right-click menu do is unit-tested in every lane; whether the
    # menu actually opens on a row, each choice reaches its verb, the swap
    # re-marks the stash, a trash-mode kill skips confirmation and undo, and
    # Escape leaves trash mode only answers on the box. Window.zig is left
    # out for the ipc-stash row's reason.
    [pscustomobject]@{
        Name   = 'pane-sidebar-actions'
        Script = 'test\win32\pane-sidebar-actions.ps1'
        Stamp  = 'test\win32\pane-sidebar-actions.stamp.json'
        Covers = @(
            'src\apprt\win32\pane_sidebar_menu.zig',
            'src\apprt\win32\PaneSidebar.zig',
            # T4448: the reorder motion (row drag tween, held-row paint, drag capture, reorder and settle clocks) moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_reorder_motion.zig',
            # T4449: the window/group item drag (cross-tray relayout, placement, finish/cancel, the held-item paint every sidebar paint calls) moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_item_drag.zig',
            # T4450: the composition tree, motion (sheen) and list transitions every sidebar paint and list change run moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_list_motion.zig',
            # T4451: the collapse/expand column glide (snapshot, width animation, frames, paintColumn) every sidebar paint runs moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_column.zig',
            'src\apprt\win32\sidebar_paint_rows.zig',
            'src\apprt\win32\sidebar_paint_heads.zig',
            'src\apprt\win32\sidebar_paint_tiles.zig',
            'src\apprt\win32\sidebar_hover_tips.zig',
            'src\apprt\win32\sidebar_search_rename.zig',
            'src\apprt\win32\sidebar_menus.zig',
            'src\apprt\win32\sidebar_wndproc.zig',
            'src\apprt\win32\sidebar_lifecycle.zig',
            # T4447: drop geometry, row-drag start, fonts and the paint primitives (theme, fills, text, paint, paintFrame) moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_drop_paint.zig',
            # T4446: the entry and group builders, header icons, layout and scrolling moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_entries.zig',
            # T4445: place, refresh, the roster hashing and log lines, and the all-windows order moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_refresh.zig',
            # T3467: paneSidebarToggleStash, paneSidebarExchange and paneSidebarPopOut moved out of Window.zig into this plane.
            'src\apprt\win32\window_pane_sidebar.zig',
            'src\apprt\win32\CloseUndo.zig',
            'test\win32\pane-sidebar-actions.ps1'
        )
    },
    # The sidebar's all-windows scope (T1829): the split, order, grouping and
    # line stream are unit-tested in every lane; whether every window's tabs
    # are gathered, the outline is laid out and painted, a click on another
    # window's row or header reaches THAT window, folds take, and the list
    # follows a rename and a close elsewhere is only answered on the box.
    [pscustomobject]@{
        Name   = 'pane-sidebar-all-windows'
        Script = 'test\win32\pane-sidebar-all-windows.ps1'
        Stamp  = 'test\win32\pane-sidebar-all-windows.stamp.json'
        Covers = @(
            'src\apprt\win32\pane_sidebar.zig',
            'src\apprt\win32\pane_sidebar_outline.zig',
            'src\apprt\win32\pane_sidebar_transition.zig',
            'src\apprt\win32\pane_sidebar_xfade.zig',
            'src\apprt\win32\PaneSidebar.zig',
            # T4448: the reorder motion (row drag tween, held-row paint, drag capture, reorder and settle clocks) moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_reorder_motion.zig',
            # T4449: the window/group item drag (cross-tray relayout, placement, finish/cancel, the held-item paint every sidebar paint calls) moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_item_drag.zig',
            # T4450: the composition tree, motion (sheen) and list transitions every sidebar paint and list change run moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_list_motion.zig',
            # T4451: the collapse/expand column glide (snapshot, width animation, frames, paintColumn) every sidebar paint runs moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_column.zig',
            'src\apprt\win32\sidebar_paint_rows.zig',
            'src\apprt\win32\sidebar_paint_heads.zig',
            'src\apprt\win32\sidebar_paint_tiles.zig',
            'src\apprt\win32\sidebar_hover_tips.zig',
            'src\apprt\win32\sidebar_search_rename.zig',
            'src\apprt\win32\sidebar_menus.zig',
            'src\apprt\win32\sidebar_wndproc.zig',
            'src\apprt\win32\sidebar_lifecycle.zig',
            # T4447: drop geometry, row-drag start, fonts and the paint primitives (theme, fills, text, paint, paintFrame) moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_drop_paint.zig',
            # T4446: the entry and group builders, header icons, layout and scrolling moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_entries.zig',
            # T4445: place, refresh, the roster hashing and log lines, and the all-windows order moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_refresh.zig',
            'test\win32\pane-sidebar-all-windows.ps1'
        )
    },
    # Another window's row in the all-windows outline is a drag source, and
    # another window's group a join target (T1879): a pane carried between
    # three windows through one sidebar is only answered on the box.
    [pscustomobject]@{
        Name   = 'pane-sidebar-foreign-drag'
        Script = 'test\win32\pane-sidebar-foreign-drag.ps1'
        Stamp  = 'test\win32\pane-sidebar-foreign-drag.stamp.json'
        Covers = @(
            'src\apprt\win32\pane_drop.zig',
            'src\apprt\win32\pane_sidebar.zig',
            'src\apprt\win32\PaneSidebar.zig',
            # T4448: the reorder motion (row drag tween, held-row paint, drag capture, reorder and settle clocks) moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_reorder_motion.zig',
            # T4449: the window/group item drag (cross-tray relayout, placement, finish/cancel, the held-item paint every sidebar paint calls) moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_item_drag.zig',
            # T4450: the composition tree, motion (sheen) and list transitions every sidebar paint and list change run moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_list_motion.zig',
            # T4451: the collapse/expand column glide (snapshot, width animation, frames, paintColumn) every sidebar paint runs moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_column.zig',
            'src\apprt\win32\sidebar_paint_rows.zig',
            'src\apprt\win32\sidebar_paint_heads.zig',
            'src\apprt\win32\sidebar_paint_tiles.zig',
            'src\apprt\win32\sidebar_hover_tips.zig',
            'src\apprt\win32\sidebar_search_rename.zig',
            'src\apprt\win32\sidebar_menus.zig',
            'src\apprt\win32\sidebar_wndproc.zig',
            'src\apprt\win32\sidebar_lifecycle.zig',
            # T4447: drop geometry, row-drag start, fonts and the paint primitives (theme, fills, text, paint, paintFrame) moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_drop_paint.zig',
            # T4446: the entry and group builders, header icons, layout and scrolling moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_entries.zig',
            # T4445: place, refresh, the roster hashing and log lines, and the all-windows order moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_refresh.zig',
            # T3470: beginForeignSidebarDrag (another window's row as a drag source) moved out of Window.zig into this plane.
            'src\apprt\win32\window_drop_targets.zig',
            # T3471: updateRearrangeDrag, endRearrangeDrag, blade geometry, tab dwell and the drag cursor moved out of Window.zig into this plane.
            'src\apprt\win32\window_rearrange_drag.zig',
            # T3472: every commit*Drop path (rearrange, gap, stash, list, sidebar, reorder, new tab, cross-tab, join, cross-window, pop-out) moved out of Window.zig into this plane.
            'src\apprt\win32\window_drop_commit.zig',
            # T3473: adoptPane, parking and the single-window HWND hand-off, the drag ghost and drop preview, pop-out and the rearrange header metrics moved out of Window.zig into this plane.
            'src\apprt\win32\window_pane_handoff.zig',
            'test\win32\pane-sidebar-foreign-drag.ps1'
        )
    },
    # A press in a background window's sidebar that raises ANOTHER window
    # leaves the background window where it is (T2863): the verb is
    # unit-tested in every lane; that WM_MOUSEACTIVATE reads the press the
    # click will act on, row, header and rail tile alike, is only answered on
    # the box.
    [pscustomobject]@{
        Name   = 'pane-sidebar-press-activate'
        Script = 'test\win32\pane-sidebar-press-activate.ps1'
        Stamp  = 'test\win32\pane-sidebar-press-activate.stamp.json'
        Covers = @(
            'src\apprt\win32\pane_sidebar_menu.zig',
            'src\apprt\win32\PaneSidebar.zig',
            # T4448: the reorder motion (row drag tween, held-row paint, drag capture, reorder and settle clocks) moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_reorder_motion.zig',
            # T4449: the window/group item drag (cross-tray relayout, placement, finish/cancel, the held-item paint every sidebar paint calls) moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_item_drag.zig',
            # T4450: the composition tree, motion (sheen) and list transitions every sidebar paint and list change run moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_list_motion.zig',
            # T4451: the collapse/expand column glide (snapshot, width animation, frames, paintColumn) every sidebar paint runs moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_column.zig',
            'src\apprt\win32\sidebar_paint_rows.zig',
            'src\apprt\win32\sidebar_paint_heads.zig',
            'src\apprt\win32\sidebar_paint_tiles.zig',
            'src\apprt\win32\sidebar_hover_tips.zig',
            'src\apprt\win32\sidebar_search_rename.zig',
            'src\apprt\win32\sidebar_menus.zig',
            'src\apprt\win32\sidebar_wndproc.zig',
            'src\apprt\win32\sidebar_lifecycle.zig',
            # T4447: drop geometry, row-drag start, fonts and the paint primitives (theme, fills, text, paint, paintFrame) moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_drop_paint.zig',
            # T4446: the entry and group builders, header icons, layout and scrolling moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_entries.zig',
            # T4445: place, refresh, the roster hashing and log lines, and the all-windows order moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_refresh.zig',
            # T3467: paneSidebarActivate moved out of Window.zig into this plane.
            'src\apprt\win32\window_pane_sidebar.zig',
            'test\win32\pane-sidebar-press-activate.ps1'
        )
    },
    # One sidebar for every window (T2336): the shared/per-window split, the
    # absolute folds and the catch-up rule are unit-tested in every lane; that
    # a background window stays as it was and takes a collapse, a width, the
    # scope, a fold, a search and a hide when it is ACTIVATED is only answered
    # on the box.
    [pscustomobject]@{
        Name   = 'pane-sidebar-shared'
        Script = 'test\win32\pane-sidebar-shared.ps1'
        Stamp  = 'test\win32\pane-sidebar-shared.stamp.json'
        Covers = @(
            'src\apprt\win32\pane_sidebar_shared.zig',
            'src\apprt\win32\PaneSidebar.zig',
            # T4448: the reorder motion (row drag tween, held-row paint, drag capture, reorder and settle clocks) moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_reorder_motion.zig',
            # T4449: the window/group item drag (cross-tray relayout, placement, finish/cancel, the held-item paint every sidebar paint calls) moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_item_drag.zig',
            # T4450: the composition tree, motion (sheen) and list transitions every sidebar paint and list change run moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_list_motion.zig',
            # T4451: the collapse/expand column glide (snapshot, width animation, frames, paintColumn) every sidebar paint runs moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_column.zig',
            'src\apprt\win32\sidebar_paint_rows.zig',
            'src\apprt\win32\sidebar_paint_heads.zig',
            'src\apprt\win32\sidebar_paint_tiles.zig',
            'src\apprt\win32\sidebar_hover_tips.zig',
            'src\apprt\win32\sidebar_search_rename.zig',
            'src\apprt\win32\sidebar_menus.zig',
            'src\apprt\win32\sidebar_wndproc.zig',
            'src\apprt\win32\sidebar_lifecycle.zig',
            # T4447: drop geometry, row-drag start, fonts and the paint primitives (theme, fills, text, paint, paintFrame) moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_drop_paint.zig',
            # T4446: the entry and group builders, header icons, layout and scrolling moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_entries.zig',
            # T4445: place, refresh, the roster hashing and log lines, and the all-windows order moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_refresh.zig',
            'test\win32\pane-sidebar-shared.ps1'
        )
    },
    # No stuck hover after switching windows (T2341): the resync rule is
    # unit-tested in every lane; that a real activation and deactivation of
    # the window asks the column's hover again, and drops it when the pointer
    # is not on the column, is only answered on the box.
    [pscustomobject]@{
        Name   = 'pane-sidebar-hover-resync'
        Script = 'test\win32\pane-sidebar-hover-resync.ps1'
        Stamp  = 'test\win32\pane-sidebar-hover-resync.stamp.json'
        Covers = @(
            'src\apprt\win32\window_overlays.zig',
            'src\apprt\win32\PaneSidebar.zig',
            # T4448: the reorder motion (row drag tween, held-row paint, drag capture, reorder and settle clocks) moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_reorder_motion.zig',
            # T4449: the window/group item drag (cross-tray relayout, placement, finish/cancel, the held-item paint every sidebar paint calls) moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_item_drag.zig',
            # T4450: the composition tree, motion (sheen) and list transitions every sidebar paint and list change run moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_list_motion.zig',
            # T4451: the collapse/expand column glide (snapshot, width animation, frames, paintColumn) every sidebar paint runs moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_column.zig',
            'src\apprt\win32\sidebar_paint_rows.zig',
            'src\apprt\win32\sidebar_paint_heads.zig',
            'src\apprt\win32\sidebar_paint_tiles.zig',
            'src\apprt\win32\sidebar_hover_tips.zig',
            'src\apprt\win32\sidebar_search_rename.zig',
            'src\apprt\win32\sidebar_menus.zig',
            'src\apprt\win32\sidebar_wndproc.zig',
            'src\apprt\win32\sidebar_lifecycle.zig',
            # T4447: drop geometry, row-drag start, fonts and the paint primitives (theme, fills, text, paint, paintFrame) moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_drop_paint.zig',
            # T4446: the entry and group builders, header icons, layout and scrolling moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_entries.zig',
            'test\win32\pane-sidebar-hover-resync.ps1'
        )
    },
    # The all-windows list reorders by drag (T2337): the order's rules, the
    # reorder index and the file are unit-tested in every lane; that a header
    # drag folds, slides, lands, saves, cancels on Escape, reaches another
    # window and survives a relaunch is only answered on the box. So is a
    # window dragged into a group and out of one (T2338): the outline while
    # it would join, the retitle and where it lands.
    [pscustomobject]@{
        Name   = 'pane-sidebar-window-order'
        Script = 'test\win32\pane-sidebar-window-order.ps1'
        Stamp  = 'test\win32\pane-sidebar-window-order.stamp.json'
        Covers = @(
            'src\apprt\win32\pane_sidebar_window_order.zig',
            'src\apprt\win32\pane_sidebar_cross_drop.zig',
            'src\apprt\win32\pane_sidebar_order.zig',
            'src\apprt\win32\PaneSidebar.zig',
            # T4448: the reorder motion (row drag tween, held-row paint, drag capture, reorder and settle clocks) moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_reorder_motion.zig',
            # T4449: the window/group item drag (cross-tray relayout, placement, finish/cancel, the held-item paint every sidebar paint calls) moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_item_drag.zig',
            # T4450: the composition tree, motion (sheen) and list transitions every sidebar paint and list change run moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_list_motion.zig',
            # T4451: the collapse/expand column glide (snapshot, width animation, frames, paintColumn) every sidebar paint runs moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_column.zig',
            'src\apprt\win32\sidebar_paint_rows.zig',
            'src\apprt\win32\sidebar_paint_heads.zig',
            'src\apprt\win32\sidebar_paint_tiles.zig',
            'src\apprt\win32\sidebar_hover_tips.zig',
            'src\apprt\win32\sidebar_search_rename.zig',
            'src\apprt\win32\sidebar_menus.zig',
            'src\apprt\win32\sidebar_wndproc.zig',
            'src\apprt\win32\sidebar_lifecycle.zig',
            # T4447: drop geometry, row-drag start, fonts and the paint primitives (theme, fills, text, paint, paintFrame) moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_drop_paint.zig',
            # T4446: the entry and group builders, header icons, layout and scrolling moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_entries.zig',
            # T4445: place, refresh, the roster hashing and log lines, and the all-windows order moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_refresh.zig',
            # T3467: paneSidebarOrder, setPaneSidebarOrder and paneSidebarOrderLive moved out of Window.zig into this plane.
            'src\apprt\win32\window_pane_sidebar.zig',
            'test\win32\pane-sidebar-window-order.ps1'
        )
    },
    # Closing from the sidebar (T2298): another window's row x, a window's
    # and a project's header x, and a window's own header x - none asks,
    # none raises a window, each ends what it closes. The geometry and the
    # rules are unit-tested in every lane; that the closes land in the right
    # windows, on the next loop turn, unconfirmed and parked for undo, with
    # activation left where it was, is only answered on the box.
    [pscustomobject]@{
        Name   = 'pane-sidebar-close'
        Script = 'test\win32\pane-sidebar-close.ps1'
        Stamp  = 'test\win32\pane-sidebar-close.stamp.json'
        Covers = @(
            'src\apprt\win32\pane_sidebar.zig',
            'src\apprt\win32\pane_sidebar_menu.zig',
            'src\apprt\win32\PaneSidebar.zig',
            # T4448: the reorder motion (row drag tween, held-row paint, drag capture, reorder and settle clocks) moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_reorder_motion.zig',
            # T4449: the window/group item drag (cross-tray relayout, placement, finish/cancel, the held-item paint every sidebar paint calls) moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_item_drag.zig',
            # T4450: the composition tree, motion (sheen) and list transitions every sidebar paint and list change run moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_list_motion.zig',
            # T4451: the collapse/expand column glide (snapshot, width animation, frames, paintColumn) every sidebar paint runs moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_column.zig',
            'src\apprt\win32\sidebar_paint_rows.zig',
            'src\apprt\win32\sidebar_paint_heads.zig',
            'src\apprt\win32\sidebar_paint_tiles.zig',
            'src\apprt\win32\sidebar_hover_tips.zig',
            'src\apprt\win32\sidebar_search_rename.zig',
            'src\apprt\win32\sidebar_menus.zig',
            'src\apprt\win32\sidebar_wndproc.zig',
            'src\apprt\win32\sidebar_lifecycle.zig',
            # T4447: drop geometry, row-drag start, fonts and the paint primitives (theme, fills, text, paint, paintFrame) moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_drop_paint.zig',
            # T4446: the entry and group builders, header icons, layout and scrolling moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_entries.zig',
            # T4445: place, refresh, the roster hashing and log lines, and the all-windows order moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_refresh.zig',
            # T3467: paneSidebarCloseNow and paneSidebarCloseTab moved out of Window.zig into this plane.
            'src\apprt\win32\window_pane_sidebar.zig',
            'test\win32\pane-sidebar-close.ps1'
        )
    },
    # Adding from the sidebar (T2323, Mac 44aa923f0): the header's +, a
    # project header's + and a window header's +. The geometry, the
    # placeholder names and the split memory are unit-tested in every lane;
    # that each + opens the right window or pane, titled into its group,
    # focused, and that a `+split` never moves the remembered direction, is
    # only answered on the box.
    [pscustomobject]@{
        Name   = 'pane-sidebar-add'
        Script = 'test\win32\pane-sidebar-add.ps1'
        Stamp  = 'test\win32\pane-sidebar-add.stamp.json'
        Covers = @(
            'src\apprt\win32\pane_sidebar.zig',
            'src\apprt\win32\pane_sidebar_add.zig',
            'src\apprt\win32\PaneSidebar.zig',
            # T4448: the reorder motion (row drag tween, held-row paint, drag capture, reorder and settle clocks) moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_reorder_motion.zig',
            # T4449: the window/group item drag (cross-tray relayout, placement, finish/cancel, the held-item paint every sidebar paint calls) moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_item_drag.zig',
            # T4450: the composition tree, motion (sheen) and list transitions every sidebar paint and list change run moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_list_motion.zig',
            # T4451: the collapse/expand column glide (snapshot, width animation, frames, paintColumn) every sidebar paint runs moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_column.zig',
            'src\apprt\win32\sidebar_paint_rows.zig',
            'src\apprt\win32\sidebar_paint_heads.zig',
            'src\apprt\win32\sidebar_paint_tiles.zig',
            'src\apprt\win32\sidebar_hover_tips.zig',
            'src\apprt\win32\sidebar_search_rename.zig',
            'src\apprt\win32\sidebar_menus.zig',
            'src\apprt\win32\sidebar_wndproc.zig',
            'src\apprt\win32\sidebar_lifecycle.zig',
            # T4447: drop geometry, row-drag start, fonts and the paint primitives (theme, fills, text, paint, paintFrame) moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_drop_paint.zig',
            # T4446: the entry and group builders, header icons, layout and scrolling moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_entries.zig',
            # T4445: place, refresh, the roster hashing and log lines, and the all-windows order moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_refresh.zig',
            'test\win32\pane-sidebar-add.ps1'
        )
    },
    # Renaming from the sidebar (T2339, Mac 379a352ef / a13bf6f43): the
    # pencils on window headers, project headers and terminal rows. The
    # commit rules, the field's selection and the pencils' geometry are
    # unit-tested in every lane; that each pencil opens its field, that
    # Return / Escape / a click away do what they say to real windows and
    # panes, that a group rename retitles its windows and that a pane's name
    # outranks its banner is only answered on the box.
    [pscustomobject]@{
        Name   = 'pane-sidebar-rename'
        Script = 'test\win32\pane-sidebar-rename.ps1'
        Stamp  = 'test\win32\pane-sidebar-rename.stamp.json'
        Covers = @(
            'src\apprt\win32\pane_sidebar.zig',
            'src\apprt\win32\pane_sidebar_rename.zig',
            'src\apprt\win32\pane_sidebar_search.zig',
            'src\apprt\win32\PaneSidebar.zig',
            # T4448: the reorder motion (row drag tween, held-row paint, drag capture, reorder and settle clocks) moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_reorder_motion.zig',
            # T4449: the window/group item drag (cross-tray relayout, placement, finish/cancel, the held-item paint every sidebar paint calls) moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_item_drag.zig',
            # T4450: the composition tree, motion (sheen) and list transitions every sidebar paint and list change run moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_list_motion.zig',
            # T4451: the collapse/expand column glide (snapshot, width animation, frames, paintColumn) every sidebar paint runs moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_column.zig',
            'src\apprt\win32\sidebar_paint_rows.zig',
            'src\apprt\win32\sidebar_paint_heads.zig',
            'src\apprt\win32\sidebar_paint_tiles.zig',
            'src\apprt\win32\sidebar_hover_tips.zig',
            'src\apprt\win32\sidebar_search_rename.zig',
            'src\apprt\win32\sidebar_menus.zig',
            'src\apprt\win32\sidebar_wndproc.zig',
            'src\apprt\win32\sidebar_lifecycle.zig',
            # T4447: drop geometry, row-drag start, fonts and the paint primitives (theme, fills, text, paint, paintFrame) moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_drop_paint.zig',
            # T4446: the entry and group builders, header icons, layout and scrolling moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_entries.zig',
            # T4445: place, refresh, the roster hashing and log lines, and the all-windows order moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_refresh.zig',
            'src\apprt\win32\PaneView.zig',
            'test\win32\pane-sidebar-rename.ps1'
        )
    },
    # This window's list is held by its header (T2324, Mac e94a9737e): the
    # header's + / fold / x in the panel and the rail's + slot of the
    # header's height. The geometry is unit-tested in every lane; that the
    # logged slot and header are where the clicks land, that they split, fold
    # and close, and that no icon moves between rail and panel, is only
    # answered on the box.
    [pscustomobject]@{
        Name   = 'pane-sidebar-this-window'
        Script = 'test\win32\pane-sidebar-this-window.ps1'
        Stamp  = 'test\win32\pane-sidebar-this-window.stamp.json'
        Covers = @(
            'src\apprt\win32\pane_sidebar.zig',
            'src\apprt\win32\pane_sidebar_scroll.zig',
            'src\apprt\win32\PaneSidebar.zig',
            # T4448: the reorder motion (row drag tween, held-row paint, drag capture, reorder and settle clocks) moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_reorder_motion.zig',
            # T4449: the window/group item drag (cross-tray relayout, placement, finish/cancel, the held-item paint every sidebar paint calls) moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_item_drag.zig',
            # T4450: the composition tree, motion (sheen) and list transitions every sidebar paint and list change run moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_list_motion.zig',
            # T4451: the collapse/expand column glide (snapshot, width animation, frames, paintColumn) every sidebar paint runs moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_column.zig',
            'src\apprt\win32\sidebar_paint_rows.zig',
            'src\apprt\win32\sidebar_paint_heads.zig',
            'src\apprt\win32\sidebar_paint_tiles.zig',
            'src\apprt\win32\sidebar_hover_tips.zig',
            'src\apprt\win32\sidebar_search_rename.zig',
            'src\apprt\win32\sidebar_menus.zig',
            'src\apprt\win32\sidebar_wndproc.zig',
            'src\apprt\win32\sidebar_lifecycle.zig',
            # T4447: drop geometry, row-drag start, fonts and the paint primitives (theme, fills, text, paint, paintFrame) moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_drop_paint.zig',
            # T4446: the entry and group builders, header icons, layout and scrolling moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_entries.zig',
            # T4445: place, refresh, the roster hashing and log lines, and the all-windows order moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_refresh.zig',
            'test\win32\pane-sidebar-this-window.ps1'
        )
    },
    # The sidebar scrolls (T1878): the wheel, the overlay thumb, revealing
    # the focused row, the sticky project header, and clicks and tips that
    # follow the offset. The pure half is unit-tested in every lane; that a
    # posted wheel and a thumb press reach the column, and that the logged
    # geometry is where the clicks land, is only answered on the box.
    [pscustomobject]@{
        Name   = 'pane-sidebar-scroll'
        Script = 'test\win32\pane-sidebar-scroll.ps1'
        Stamp  = 'test\win32\pane-sidebar-scroll.stamp.json'
        Covers = @(
            'src\apprt\win32\pane_sidebar.zig',
            'src\apprt\win32\pane_sidebar_scroll.zig',
            'src\apprt\win32\PaneSidebar.zig',
            # T4448: the reorder motion (row drag tween, held-row paint, drag capture, reorder and settle clocks) moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_reorder_motion.zig',
            # T4449: the window/group item drag (cross-tray relayout, placement, finish/cancel, the held-item paint every sidebar paint calls) moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_item_drag.zig',
            # T4450: the composition tree, motion (sheen) and list transitions every sidebar paint and list change run moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_list_motion.zig',
            # T4451: the collapse/expand column glide (snapshot, width animation, frames, paintColumn) every sidebar paint runs moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_column.zig',
            'src\apprt\win32\sidebar_paint_rows.zig',
            'src\apprt\win32\sidebar_paint_heads.zig',
            'src\apprt\win32\sidebar_paint_tiles.zig',
            'src\apprt\win32\sidebar_hover_tips.zig',
            'src\apprt\win32\sidebar_search_rename.zig',
            'src\apprt\win32\sidebar_menus.zig',
            'src\apprt\win32\sidebar_wndproc.zig',
            'src\apprt\win32\sidebar_lifecycle.zig',
            # T4447: drop geometry, row-drag start, fonts and the paint primitives (theme, fills, text, paint, paintFrame) moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_drop_paint.zig',
            # T4446: the entry and group builders, header icons, layout and scrolling moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_entries.zig',
            # T4445: place, refresh, the roster hashing and log lines, and the all-windows order moved out of PaneSidebar.zig into this plane.
            'src\apprt\win32\sidebar_refresh.zig',
            'test\win32\pane-sidebar-scroll.ps1'
        )
    },
    # The build-mode gate itself (T350, tightened by T1158). BuildMode.ps1 was
    # only ever covered by the build-fresh row above, whose script grades the
    # FRESHNESS half - so the gate's own harness, build-mode-guard.ps1, had no
    # row and an edit to the refusal logic pointed nobody at it. That is not
    # theoretical: T1158 is a defect in exactly this file, where `-Allow`
    # returned unconditionally and a release-lineage soak seeded the user's
    # agent with sessions nothing could reap. Isolation.ps1 rides along because
    # it is where the three knobs are now set in one call, and the gate's whole
    # question is whether they were. Non-interactive, launches nothing (release
    # builds are played by stub exes), a few seconds.
    # The T476 compiler-crash reduction. The reduction pins ghoztty's
    # `src\build\uucode_config.zig` verbatim - and the crash NEEDS that config,
    # since a trimmed one compiles clean - so an edit to the real config that
    # leaves the copy behind turns the reduction into a description of a build
    # that no longer exists. The harness also re-asks whether the compiler bug
    # is still there, which is the only thing standing between a zig upgrade
    # that fixes it and `-Dtest-llvm` living in build.zig forever. Two to three
    # minutes when it has to generate uucode's tables, seconds after that;
    # `-SkipCompile` runs the drift checks alone.
    [pscustomobject]@{
        Name   = 'zig-repro-t476'
        Script = 'test\win32\zig-repro-t476.ps1'
        Stamp  = 'test\win32\zig-repro-t476.stamp.json'
        Covers = @(
            'src\build\uucode_config.zig',
            'test\zig-repro\t476-selfhosted-backend\*',
            'test\zig-repro\t476-selfhosted-backend\src\*',
            'test\win32\zig-repro-t476.ps1'
        )
    },
    [pscustomobject]@{
        Name   = 'build-mode'
        Script = 'test\win32\build-mode-guard.ps1'
        Stamp  = 'test\win32\build-mode-guard.stamp.json'
        Covers = @(
            'test\win32\lib\BuildMode.ps1',
            'test\win32\lib\Isolation.ps1',
            'test\win32\build-mode-guard.ps1'
        )
    },
    # The freshness half of the pre-flight (T1028), and the most self-referential
    # row in this table: lib\BuildFresh.ps1 is what stops a green run STAMPING a
    # row here about an exe that was never built from the code it graded. It sits
    # in front of all 49 scripts that call Assert-GhozttyIsolatedBuild, so an
    # edit that quietly stops it refusing would turn every other stamp into a
    # claim nobody checked. Non-interactive, launches nothing, a few seconds.
    # The filtered-lane honesty guard (T631). `-Dtest-filter` is the cheap way
    # to prove a new test actually runs, and before this it reported green
    # whether the pattern matched or not - so it could certify code nobody
    # executed. Nothing in the floor lane covers it: the floor runs UNFILTERED,
    # which is the one shape the guard is inert in. Non-interactive, launches
    # nothing, cached builds so a few seconds.
    [pscustomobject]@{
        Name   = 'test-filter'
        Script = 'test\win32\test-filter-guard.ps1'
        Stamp  = 'test\win32\test-filter-guard.stamp.json'
        Covers = @(
            'src\build\TestFilterGuard.zig',
            'test\win32\test-filter-guard.ps1'
        )
    },
    # The sprite reference test's path resolution (T820). The floor lane always
    # runs from the repo root, which is the one cwd the old relative reference
    # path worked from - so the lane is structurally blind to this, and the
    # defect surfaced only as 36 stray PNGs in src\apprt\win32. Non-interactive,
    # launches nothing, cached builds so a couple of minutes.
    [pscustomobject]@{
        Name   = 'sprite-testdata'
        Script = 'test\win32\sprite-testdata.ps1'
        Stamp  = 'test\win32\sprite-testdata.stamp.json'
        Covers = @(
            'src\font\sprite\Face.zig',
            'test\win32\sprite-testdata.ps1'
        )
    },
    [pscustomobject]@{
        Name   = 'build-fresh'
        Script = 'test\win32\build-fresh-guard.ps1'
        Stamp  = 'test\win32\build-fresh-guard.stamp.json'
        Covers = @(
            'test\win32\lib\BuildFresh.ps1',
            'test\win32\lib\BuildMode.ps1',
            'test\win32\build-fresh-guard.ps1'
        )
    },
    # The build-cache sweeper and the floor lane's disk pre-flight (T1054). The
    # thing being protected is a diagnosis, not a feature: when the drive is
    # full zig fails in five seconds with a bare `error: Unexpected` and names
    # nothing, so a regression here does not look like a regression - it looks
    # like the code being red, which is what cost a turn its whole context on
    # 2026-08-21. Neither floor lane nor P1-P3 exercises the sweeper, and the
    # `sweep` path in particular DELETES, so it must not be able to drift
    # unwatched. Non-interactive, launches nothing, a few seconds.
    [pscustomobject]@{
        Name   = 'build-cache'
        Script = 'test\win32\build-cache.ps1'
        Stamp  = 'test\win32\build-cache.stamp.json'
        Covers = @(
            'scripts\lib\BuildCache.ps1',
            # T1499: Clear-BuildCache deletes through Remove-TreeHard, so the
            # whole-cache clear inherits whatever that file does.
            'scripts\lib\HardDelete.ps1',
            'scripts\build-cache.ps1',
            'test\win32\build-cache.ps1',
            # T1431 put the OTHER drive under the same argument: zig's C/C++
            # compile steps scratch in %TEMP%, and on this box that is C: while
            # everything the sweeper measures is on D:. The four files below are
            # where a build is told to scratch on the repo drive instead, and
            # F16-F25 assert exactly that - so an edit to any of them can un-wire
            # the fix while every other harness stays green. `floor-lane.ps1` is
            # here for its ENVIRONMENT lines only; the heal row still leaves it
            # out, and the leak-sweep row covers it for its contract arms (T1005).
            'scripts\floor-lane.ps1',
            'test\win32\lib\BuildFresh.ps1',
            'scripts\launch-upgrade.ps1',
            'scripts\crash-databreak.ps1'
        )
    },
    # The resize paint path (T1031). `resize_paint.zig` is the rule that says a
    # pane which already holds pixels must NOT blank itself ahead of the GL
    # frame, and the acceptance script asks a live pane that same question
    # through a DC it owns. Neither the floor lanes nor P1-P3 look at it: the
    # unit tests prove the rule, and nothing else proves the rule is still
    # WIRED to the window. The failure mode is the quiet one - the app goes
    # back to flashing background on every resize frame and every test stays
    # green, because a flicker is a timing artifact no other assertion can see.
    # Deliberately NARROW: Window.zig / App.zig / Surface.zig move for a
    # hundred unrelated reasons and would make this row due every other turn,
    # which is how a coverage table trains people to reach for -NoGuardDue.
    # About a minute, off the input desktop.
    # T1343: what a splitter drag COSTS. The batched frame wait is invisible to
    # every other check in the tree - a change that puts the per-pane wait back
    # breaks no assertion, compiles clean, and is felt as "janky" weeks later by
    # the user who reported it the first time. NARROW on purpose: the drag path
    # and the pure cost module, not Window.zig at large. About three minutes,
    # off the input desktop.
    [pscustomobject]@{
        Name   = 'drag-perf'
        Script = 'test\win32\drag-perf.ps1'
        Stamp  = 'test\win32\drag-perf.stamp.json'
        # T1854: section C reads the 2-pane drag summary at 4 and 8 panes, so the
        # "got worse with every split" control scores 2 vs 2 and cannot go green.
        KnownBlockedBy = 'T1854'
        Covers = @(
            'src\apprt\win32\window_card_regions.zig',
            'src\apprt\win32\drag_perf.zig',
            # The chrome fan-out counters the harness asserts on since T1345 —
            # the drag line's chrome_moves/blits/heals come from here, so an
            # edit to this module is an edit to what drag-perf.ps1 measures.
            'src\apprt\win32\chrome_fanout.zig',
            'test\win32\drag-perf.ps1',
            # T3475: the layout pass (layoutSplits, vacated bands, overlay placement, drag/glide/resize cost reports, presenter) moved out of Window.zig into this plane.
            'src\apprt\win32\window_layout.zig',
            # T3484: the splitter drag it times (updateDividerDrag, layoutDragStep, compDragPass) lives here.
            'src\apprt\win32\window_divider_drag.zig'
        )
    },
    # T2770: a divider drag keeps moving through a UI-thread stall - the
    # drag's composition thread and the pure model it extrapolates. NARROW:
    # the thread, the model and the pose writes it makes, not Window.zig.
    [pscustomobject]@{
        Name   = 'drag-stall'
        Script = 'test\win32\drag-stall.ps1'
        Stamp  = 'test\win32\drag-stall.stamp.json'
        Covers = @(
            'src\apprt\win32\CompDragThread.zig',
            'src\apprt\win32\comp_drag.zig',
            'test\win32\drag-stall.ps1',
            # T3484: the drag thread start/stop and the gutter visual oracles it asserts ("divider gutter visual up/down") live here.
            'src\apprt\win32\window_divider_drag.zig'
        )
    },
    # T2451: the fold glide under a divider drag, on a row with a viewer pane.
    # Its counts (deferred_moves, wm_paints, desk reuse) come from GlideStats
    # and the PaneDesk memo, so an edit to either is an edit to what it asserts.
    [pscustomobject]@{
        Name   = 'drag-glide'
        Script = 'test\win32\drag-glide.ps1'
        Stamp  = 'test\win32\drag-glide.stamp.json'
        Covers = @(
            'src\apprt\win32\window_card_regions.zig',
            'src\apprt\win32\drag_perf.zig',
            'src\apprt\win32\PaneDesk.zig',
            'test\win32\drag-glide.ps1',
            # T3475: the layout pass (layoutSplits, vacated bands, overlay placement, drag/glide/resize cost reports, presenter) moved out of Window.zig into this plane.
            'src\apprt\win32\window_layout.zig',
            # T3484: the divider drag the fold glides under (updateDividerDrag, endDividerDrag) lives here.
            'src\apprt\win32\window_divider_drag.zig'
        )
    },
    # T2986: a burst of size changes outside the modal size loop paints the
    # desk on the edge drag's canvas. The burst rule decides when it arms and
    # settles, so an edit there is an edit to what is measured.
    [pscustomobject]@{
        Name   = 'size-burst-canvas'
        Script = 'test\win32\size-burst-canvas.ps1'
        Stamp  = 'test\win32\size-burst-canvas.stamp.json'
        Covers = @(
            'src\apprt\win32\size_burst.zig',
            'test\win32\size-burst-canvas.ps1',
            # T3489: the size-burst hold and release (burstHold, releaseBurst, settleSizeBurst) live here.
            'src\apprt\win32\window_resize.zig'
        )
    },
    # T2603: what a window-edge drag step costs, with and without T2578's
    # pre-layout. The rule that decides which steps are laid out ahead is the
    # pre-layout's budget, so an edit there is an edit to what is measured.
    [pscustomobject]@{
        Name   = 'edge-drag-rate'
        Script = 'test\win32\edge-drag-rate.ps1'
        Stamp  = 'test\win32\edge-drag-rate.stamp.json'
        Covers = @(
            'src\apprt\win32\resize_prelayout.zig',
            'test\win32\edge-drag-rate.ps1',
            # T3489: prelayoutForPos and the edge-step timing it measures live here.
            'src\apprt\win32\window_resize.zig'
        )
    },
    # T2365: the app's one frame clock. Every animation steps on it, so an edit
    # to the clock or its dispatch is an edit to what frame-clock.ps1 measures:
    # whether ticks land a display frame apart, against the old 16 ms WM_TIMER.
    [pscustomobject]@{
        Name   = 'frame-clock'
        Script = 'test\win32\frame-clock.ps1'
        Stamp  = 'test\win32\frame-clock.stamp.json'
        Covers = @(
            'src\apprt\win32\FrameClock.zig',
            'src\apprt\win32\frame_clock.zig',
            'test\win32\frame-clock.ps1'
        )
    },
    [pscustomobject]@{
        Name   = 'resize-flicker'
        Script = 'test\win32\resize-flicker.ps1'
        Stamp  = 'test\win32\resize-flicker.stamp.json'
        Covers = @(
            'src\apprt\win32\resize_paint.zig',
            'test\win32\resize-flicker.ps1',
            # T3475: the layout pass (layoutSplits, vacated bands, overlay placement, drag/glide/resize cost reports, presenter) moved out of Window.zig into this plane.
            'src\apprt\win32\window_layout.zig',
            # T3489: handleResize and the live-resize relayout it drives moved out of Window.zig into this plane.
            'src\apprt\win32\window_resize.zig'
        )
    },
    # T2630: a plain-child pane (GHOZTTY_PANE_LAYER=0) gets its uncovered
    # strips filled under a held divider drag, the same as a layered one.
    [pscustomobject]@{
        Name   = 'plain-child-strip-fill'
        Script = 'test\win32\plain-child-strip-fill.ps1'
        Stamp  = 'test\win32\plain-child-strip-fill.stamp.json'
        Covers = @(
            'src\apprt\win32\resize_paint.zig',
            'test\win32\plain-child-strip-fill.ps1'
        )
    },
    # T1835: how many resizes a divider drag or a window resize delivers to the
    # PROGRAM in the pane (counted by the program, from its console input), that
    # the last size always lands, and that no size overlay shows by default.
    # The debounce lives in the shared termio thread and the default in the
    # shared config, so an upstream pull that edits either re-opens the
    # question here. About a minute, off the input desktop.
    [pscustomobject]@{
        Name   = 'resize-debounce'
        Script = 'test\win32\resize-debounce.ps1'
        Stamp  = 'test\win32\resize-debounce.stamp.json'
        Covers = @(
            'src\termio\Thread.zig',
            'test\win32\lib\count-resizes.ps1',
            'test\win32\resize-debounce.ps1'
        )
    },
    # Live prompt reflow (T2251, Mac a81db68f9): at a shell prompt a resize is
    # applied at once and the last frame is held until the prompt is redrawn;
    # a running program keeps the debounce. The pacing is decided in Termio
    # (with the ConPTY prompt-row rule for cmd), run by the termio thread and
    # released by the renderer, and the prompt marks come from the injected
    # cmd/PowerShell integrations - an edit to any of them is an edit to what
    # the harness proves. About three minutes, off the input desktop.
    [pscustomobject]@{
        Name   = 'prompt-reflow'
        Script = 'test\win32\prompt-reflow.ps1'
        Stamp  = 'test\win32\prompt-reflow.stamp.json'
        Covers = @(
            'src\termio\Termio.zig',
            'src\termio\Thread.zig',
            'src\termio\shell_integration.zig',
            'src\renderer\generic.zig',
            'src\renderer\Thread.zig',
            'src\shell-integration\powershell\ghostty.ps1',
            'test\win32\prompt-reflow.ps1'
        )
    },
    # The ConPTY sync hold (T1763): a ConPTY child's clear-and-redraw arrives
    # as an erase in a bracket that closes at once and then conhost's paint, so
    # the hold is what keeps a resized Claude Code pane from flashing blank.
    # The policy lives in conpty_sync_hold.zig; the stream handler and Termio
    # are where it is armed, fed and released, so an edit to any of the three
    # is an edit to what the harness proves.
    [pscustomobject]@{
        Name   = 'conpty-sync-hold'
        Script = 'test\win32\conpty-sync-hold.ps1'
        Stamp  = 'test\win32\conpty-sync-hold.stamp.json'
        Covers = @(
            'src\termio\conpty_sync_hold.zig',
            'src\termio\stream_handler.zig',
            'src\termio\Termio.zig',
            'test\win32\conpty-sync-hold.ps1'
        )
    },
    # The composition path's repeat of an unchanged frame (T2977): a pane held
    # in synchronized output reaches the 500 ms safety bound with nothing new,
    # and the chain already shows its last frame, so the repeat is skipped.
    # The decision lives in OpenGL.zig (presentLastTarget / drawFrameEnd) and
    # the chain's flag in gl_comp_present.zig. About half a minute, off the
    # input desktop.
    [pscustomobject]@{
        Name   = 'comp-repeat-present'
        Script = 'test\win32\comp-repeat-present.ps1'
        Stamp  = 'test\win32\comp-repeat-present.stamp.json'
        Covers = @(
            'src\renderer\OpenGL.zig',
            'src\renderer\gl_comp_present.zig',
            'test\win32\comp-repeat-present.ps1'
        )
    },
    # Terminal title pacing (T2428): a pane that re-titles itself per output
    # line (cmd's `for /L ... do @echo`) sends at most one title per frame, and
    # the last one still lands when the output stops. The policy lives in
    # title_pace.zig; the stream handler holds the title, Termio paces it after
    # each chunk and the termio thread runs the trailing timer. About a minute,
    # off the input desktop.
    [pscustomobject]@{
        Name   = 'title-flood'
        Script = 'test\win32\title-flood.ps1'
        Stamp  = 'test\win32\title-flood.stamp.json'
        Covers = @(
            'src\termio\title_pace.zig',
            'src\termio\stream_handler.zig',
            'src\termio\Termio.zig',
            'src\termio\Thread.zig',
            'test\win32\title-flood.ps1'
        )
    },
    # The leak teardown (T199, T1127). `lib\HarnessLeak.ps1` is the only thing
    # standing between a harness that dies mid-run and a live app left on the
    # box, and since T1127 it is also what stops the ordinary scripts leaking
    # the agent's `--pty-host` holders - a leak that is invisible to the script
    # causing it and surfaces as a failure in whichever script runs NEXT. No
    # lane touches it and P1-P3 does not either: it is harness plumbing, so the
    # only thing that ever exercises it is its own acceptance. About a minute,
    # off the input desktop.
    [pscustomobject]@{
        Name   = 'harness-leak'
        Script = 'test\win32\harness-process-leak.ps1'
        Stamp  = 'test\win32\harness-process-leak.stamp.json'
        Covers = @(
            'test\win32\lib\HarnessLeak.ps1',
            'test\win32\harness-process-leak.ps1',
            # T1168: the autostart half of the same leak is ARMED in
            # Isolation.ps1 (where the instance suffix is minted) and SWEPT in
            # CleanSlate.ps1 (the backstop for a killed run). Section R is the
            # only thing that exercises either, so an edit to them has to make
            # this guard due - their own guards audit the corpus, not this.
            'test\win32\lib\Isolation.ps1',
            'test\win32\lib\CleanSlate.ps1'
        )
    },
    # The persistent-state arm (T1230): every acceptance run snapshots the
    # durable surfaces a script could change - startup entries, the user PATH,
    # the ghoztty:// class, scheduled tasks, Start Menu, the installed product -
    # and goes red when one moved. Its own acceptance shows the arm each kind of
    # change and checks the runner still carries it; nothing else reads it.
    [pscustomobject]@{
        Name   = 'persistent-state'
        Script = 'test\win32\persistent-state.ps1'
        Stamp  = 'test\win32\persistent-state.stamp.json'
        Covers = @(
            'test\win32\lib\PersistentState.ps1',
            'test\win32\lib\FixtureClaim.ps1',   # T2452: the cross-lane claim ledger
            'test\win32\persistent-state.ps1',
            'scripts\acceptance-parallel.ps1'
        )
    },
    # The honesty of every OTHER row in this table (T1039). A harness whose body
    # unwinds mid-run used to print ALL PASS and then STAMP - recording every
    # file it covers as freshly proven while a whole section measured nothing -
    # so a guard could go quiet over code nobody had tested. The scorer's
    # completion marker and the `update` refusal above are what stop that, and
    # this row is what notices when either one stops working. It covers
    # `scripts\guard-due.ps1` itself, unlike every other row: a new harness row
    # landing here makes this one due, which is a few seconds of a non-GUI
    # script, and the alternative is leaving the stamp gate as the one piece of
    # this machinery nothing re-checks.
    [pscustomobject]@{
        Name   = 'body-complete'
        Script = 'test\win32\body-complete-audit.ps1'
        Stamp  = 'test\win32\body-complete-audit.stamp.json'
        Covers = @(
            'test\win32\body-complete-audit.ps1',
            'test\win32\lib\BodyCompleteAudit.ps1',
            'test\win32\lib\TestScore.ps1',
            'scripts\guard-due.ps1'
        )
    },
    # The gate's own acceptance (T921). body-complete above watches this script
    # for the stamp-honesty half alone; everything else the gate decides - the
    # hashing, the DUE/CURRENT verdict, the advisory and stamp-ci paths, the
    # claim and validate wirings - is measured by test\win32\guard-due.ps1, and
    # until this row an edit to any of it re-armed nothing.
    [pscustomobject]@{
        Name   = 'guard-due'
        Script = 'test\win32\guard-due.ps1'
        Stamp  = 'test\win32\guard-due.stamp.json'
        Covers = @(
            'scripts\guard-due.ps1',
            'scripts\lib\InputDesktopExceptions.ps1',
            'test\win32\guard-due.ps1'
        )
    }

    # T702 - the thread-join sweep. It covers the directories whose tests
    # actually spawn threads, because the case the rule exists for is a test
    # ADDING a spawn, and a row that watched only the analyzer would go green on
    # the day that test lands. The sweep itself reads every `.zig` file under
    # `src`; these are the ones where a change can move the verdict.
    [pscustomobject]@{
        Name   = 'thread-join'
        Script = 'test\win32\thread-join-audit.ps1'
        Stamp  = 'test\win32\thread-join-audit.stamp.json'
        Covers = @(
            'test\win32\thread-join-audit.ps1',
            'test\win32\lib\ThreadJoinAudit.ps1',
            'test\win32\thread-join-audit.baseline.json',
            'src\remote\*.zig',
            'src\remote\agent\*.zig',
            'src\terminal\search\*.zig',
            'src\datastruct\*.zig'
        )
    }

    # T3075 - the thread-stack sweep. A `std.Thread.spawn(.{}, ...)` commits a
    # 16 MB stack on Windows for the thread's lifetime (T2985), and a new one
    # can land anywhere in `src\`, so the whole tree is covered depth by depth;
    # the run is a few seconds of text scanning.
    [pscustomobject]@{
        Name   = 'thread-stack'
        Script = 'test\win32\thread-stack-audit.ps1'
        Stamp  = 'test\win32\thread-stack-audit.stamp.json'
        Covers = @(
            'test\win32\thread-stack-audit.ps1',
            'test\win32\lib\ThreadStackAudit.ps1',
            'src\*.zig',
            'src\*\*.zig',
            'src\*\*\*.zig',
            'src\*\*\*\*.zig',
            'src\*\*\*\*\*.zig'
        )
    }

    # T1358 - the swap-then-release sweep. The sweep reads every `.zig` file
    # in the win32 frontend, because the case the rule exists for is a NEW
    # site replacing or removing a tab's split tree, and that can land in any
    # of them (the IPC handlers already carry three).
    [pscustomobject]@{
        Name   = 'tree-swap'
        Script = 'test\win32\tree-swap-audit.ps1'
        Stamp  = 'test\win32\tree-swap-audit.stamp.json'
        Covers = @(
            'test\win32\tree-swap-audit.ps1',
            'test\win32\lib\TreeSwapAudit.ps1',
            'src\apprt\win32\*.zig'
        )
    }

    # T1389 - the type-ramp sweep. It reads every `.zig` file in the win32
    # frontend, because the case the rule exists for is a NEW hand-written font
    # size (T583's FONT_H was the eighth copy a one-time grep missed), and that
    # can land in any of them.
    [pscustomobject]@{
        Name   = 'type-ramp'
        Script = 'test\win32\type-ramp-audit.ps1'
        Stamp  = 'test\win32\type-ramp-audit.stamp.json'
        Covers = @(
            'test\win32\type-ramp-audit.ps1',
            'test\win32\lib\TypeRampAudit.ps1',
            'src\apprt\win32\*.zig'
        )
    }

    # T1399 - the corner-radius table. Section 3.1 of the design system names
    # the constants each radius row governs; this sweep holds the table and
    # every corner-radius constant in the win32 frontend together, so it covers
    # the document as well as the whole flat tree (a NEW card with its own
    # radius can land in any file). It borrows TypeRampAudit's noise stripper.
    [pscustomobject]@{
        Name   = 'radius-table'
        Script = 'test\win32\radius-table-audit.ps1'
        Stamp  = 'test\win32\radius-table-audit.stamp.json'
        Covers = @(
            'test\win32\radius-table-audit.ps1',
            'test\win32\lib\RadiusTableAudit.ps1',
            'test\win32\lib\TypeRampAudit.ps1',
            'docs\design\win32-design-system.md',
            'src\apprt\win32\*.zig'
        )
    }

    # T4552 - one button, one painter. A NEW hand-painted hover can land in
    # any file of the win32 frontend, so the sweep covers the whole flat tree
    # plus its analyzer, its check and the shrink-only offender baseline.
    [pscustomobject]@{
        Name   = 'button-component'
        Script = 'test\win32\button-component-audit.ps1'
        Stamp  = 'test\win32\button-component-audit.stamp.json'
        Covers = @(
            'test\win32\button-component-audit.ps1',
            'scripts\lib\ButtonPaintAudit.ps1',
            'scripts\button-paint-check.ps1',
            'scripts\button-paint-baseline.json',
            'src\apprt\win32\*.zig'
        )
    }

    # T1581 - the viewer's extension tables. viewer_content.mimeType and
    # highlightLanguage claim to be byte-identical with Mac's ViewerView tables;
    # the sweep parses both sides, so an edit to EITHER source file (a Zig-only
    # row, or a Mac row arriving with a main intake) makes it due.
    [pscustomobject]@{
        Name   = 'viewer-ext-tables'
        Script = 'test\win32\viewer-ext-tables.ps1'
        Stamp  = 'test\win32\viewer-ext-tables.stamp.json'
        Covers = @(
            'test\win32\viewer-ext-tables.ps1',
            'test\win32\lib\ViewerExtTableAudit.ps1',
            'src\apprt\win32\viewer_content.zig',
            'macos\Sources\Features\Viewer\ViewerView.swift'
        )
    }

    # T831 - the counted-wait sweep. It covers the two files that rediscovered
    # the wall-clock deadline independently, the shared helper they now share,
    # and the directories whose waits are cross-thread: the case the rule exists
    # for is a NEW wait arriving, and a row watching only the analyzer would go
    # green on the day that wait lands. `src\cli\*.zig` is in the list because
    # the sweep found one there too - the `--when-idle` poll budget.
    [pscustomobject]@{
        Name   = 'test-wait-oracle'
        Script = 'test\win32\test-wait-oracle.ps1'
        Stamp  = 'test\win32\test-wait-oracle.stamp.json'
        Covers = @(
            'test\win32\test-wait-oracle.ps1',
            'test\win32\lib\TestWaitAudit.ps1',
            'src\remote\test_util.zig',
            'src\remote\agent\test_util.zig',
            'src\remote\connection.zig',
            'src\remote\agent\pty_child.zig',
            'src\cli\*.zig'
        )
    }

    # T1191 - the reachability sweep. It covers `src\apprt\win32.zig` itself,
    # which is unusual for a row and is the whole point: the file the rule is
    # about is a hand-written list, and the moment somebody adds a win32 module
    # without adding its line, this row goes due and the sweep says which one.
    # It also covers the win32 module directory, because a NEW module with
    # tests is exactly the case the rule exists for and nothing else notices it
    # arriving.
    [pscustomobject]@{
        Name   = 'test-reach'
        Script = 'test\win32\test-reach-audit.ps1'
        Stamp  = 'test\win32\test-reach-audit.stamp.json'
        Covers = @(
            'test\win32\test-reach-audit.ps1',
            'test\win32\lib\TestReachAudit.ps1',
            'src\apprt\win32.zig',
            'src\apprt\win32\*.zig'
        )
    }

    # T788 - the `*_NEUTERED` sweep. It covers the five modules that declare a
    # negative control today AND the whole win32 module directory, because the
    # case the rule exists for is a NEW control arriving unpinned: T833, T1344
    # and T737 were all added after T283 swept the tree by hand, all three
    # shipped without a pin, and nothing noticed for a month. A row watching
    # only the analyzer would have gone green through every one of them.
    [pscustomobject]@{
        Name   = 'neuter-audit'
        Script = 'test\win32\neuter-audit.ps1'
        Stamp  = 'test\win32\neuter-audit.stamp.json'
        Covers = @(
            'test\win32\neuter-audit.ps1',
            'test\win32\lib\NeuterAudit.ps1',
            'test\win32\lib\HarnessScope.ps1',
            'src\apprt\win32\*.zig'
        )
    }

    # T1193 - the user-desktop launch sweep. The case it exists for is a NEW
    # script that starts the app outside the harness, so it must re-run when any
    # script lands - which the `harness-floor` row sees to since T1962 (see the
    # note at isolation-meta); this row is its own family only. It also covers
    # `src\cli\ghostty.zig`, because the "these verbs cannot create a process"
    # list is a claim about that enum and section C is what re-checks it.
    [pscustomobject]@{
        Name   = 'desktop-launch'
        Script = 'test\win32\desktop-launch-audit.ps1'
        Stamp  = 'test\win32\desktop-launch-audit.stamp.json'
        Covers = @(
            'test\win32\desktop-launch-audit.ps1',
            'test\win32\lib\DesktopLaunchAudit.ps1',
            'test\win32\lib\TestDesktop.ps1',
            'src\cli\ghostty.zig'
        )
    },
    # T2203 - the box-side half of the same question: the runner that executes
    # a script and watches the interactive desktop for a repo-build window. Its
    # harness runs planted scripts only (a renamed powershell decoy that owns
    # one off-screen, never-activated window), so it is safe to re-run on any
    # edit to the runner, its library, or the static audit it uses to refuse.
    [pscustomobject]@{
        Name   = 'desktop-escape'
        Script = 'test\win32\desktop-escape.ps1'
        Stamp  = 'test\win32\desktop-escape.stamp.json'
        Covers = @(
            'test\win32\desktop-escape.ps1',
            'test\win32\lib\DesktopEscape.ps1',
            'test\win32\lib\DesktopLaunchAudit.ps1',
            'scripts\desktop-escape-run.ps1'
        )
    },
    # T364 - the chrome's COLOR math, which nothing in the four lanes scores
    # against a painted pixel. chrome-theme.ps1 is the one harness that reads
    # the band, the hover and the panel surfaces off the screen and compares
    # them to values it DERIVES from these two modules, so an edit here is
    # exactly the kind that a green unit-test suite and a green build both miss.
    # The oracle library is covered with them: it mirrors the Zig, and a mirror
    # that drifts is the failure this harness cannot catch on its own.
    #
    # Deliberately NARROW. The painters that consume these colors
    # (Window.zig, tab_shape.zig) are not here - they change constantly, and a
    # row that is always due is a row nobody reads.
    [pscustomobject]@{
        Name   = 'chrome-theme'
        Script = 'test\win32\chrome-theme.ps1'
        Stamp  = 'test\win32\chrome-theme.stamp.json'
        Covers = @(
            'src\apprt\win32\chrome_comp.zig',
            'src\apprt\win32\chrome_theme.zig',
            'src\apprt\win32\color_math.zig',
            'src\apprt\win32\panel_theme.zig',
            # T585: section F scores `repaintForColorChange`'s RDW_ALLCHILDREN
            # directly - the child half of T307, which has no in-app symptom
            # short of a stale accent inside a child window. It is a painter,
            # but a nearly static one, so it does not make this row always-due.
            'src\apprt\win32\system_colors.zig',
            # T1405: section G scores the repaint itself by reading the paint
            # counter this module prints. Same argument as system_colors above -
            # it is app code, but a tiny and nearly static piece of it, and if it
            # stops printing that line the section silently measures nothing.
            'src\apprt\win32\paint_probe.zig',
            'test\win32\lib\ColorMath.ps1',
            'test\win32\chrome-theme.ps1',
            # T3465: chromePalette, its T43 debug tint and the
            # GHOZTTY_DEBUG_MARKER switch this harness owns moved out of
            # Window.zig into a small, nearly static plane - in scope now
            # without making the row always-due.
            'src\apprt\win32\window_chrome_theme.zig'
        )
    }

    # T586 - the sweep that answers "can this script even START?". It used to
    # cover the whole acceptance directory, making it due on every script edit.
    # It is a `daily` floor member since T1958 (about three minutes, 0 reds in
    # 41 runs), so since T1962 a script edit waits for the daily full sweep -
    # at most 26 hours - and this row fires only on its own family.
    [pscustomobject]@{
        Name   = 'command-resolve'
        Script = 'test\win32\command-resolve-audit.ps1'
        Stamp  = 'test\win32\command-resolve-audit.stamp.json'
        Covers = @(
            'test\win32\command-resolve-audit.ps1',
            'test\win32\lib\CommandResolveAudit.ps1'
        )
    },

    # T782 - the ARGV hazard: a script that hands the ghoztty CLI text which can
    # carry a `"` or end in `\` on a native argv. PowerShell 5.1 destroys it
    # silently, at exit 0 (T279 measured the rule), and the fix is
    # Invoke-NativeExact or an `# argv-audit:` marker saying why the text is
    # safe. It covers `scripts\` as well as the suite, because the live defect
    # T279 found was the LOOP's own relaunch and not a test at all. It launches
    # nothing and takes a few seconds.
    [pscustomobject]@{
        Name   = 'argv-hazard'
        Script = 'test\win32\argv-hazard-audit.ps1'
        Stamp  = 'test\win32\argv-hazard-audit.stamp.json'
        Covers = @(
            'test\win32\argv-hazard-audit.ps1',
            'test\win32\lib\ArgvHazardAudit.ps1',
            'test\win32\lib\HarnessScope.ps1',
            'scripts\*.ps1',
            'scripts\lib\*.ps1'
        )
    },

    # T980 - the self-spawn sweep. A test binary's selfExePath is the test
    # RUNNER, so a new site that launches "our own exe" starts a detached copy
    # of the suite (T933). The whole of `src\` is covered, depth by depth,
    # because the fifth site can arrive anywhere; the run is a few seconds of
    # text scanning.
    [pscustomobject]@{
        Name   = 'self-spawn'
        Script = 'test\win32\self-spawn-audit.ps1'
        Stamp  = 'test\win32\self-spawn-audit.stamp.json'
        Covers = @(
            'test\win32\self-spawn-audit.ps1',
            'test\win32\lib\SelfSpawnAudit.ps1',
            'test\win32\self-spawn-audit.registry.json',
            'src\*.zig',
            'src\*\*.zig',
            'src\*\*\*.zig',
            'src\*\*\*\*.zig',
            'src\*\*\*\*\*.zig'
        )
    },

    # T725 - the harness FLOOR: the whole family of audits above, run as one
    # command (`scripts\harness-floor.ps1`, or `floor-lane.ps1 -Lane harness`).
    # Several of its members had no row of their own and therefore no trigger at
    # all - `skip-visibility.ps1` was red against 13 unlisted violators and
    # `asserted-nothing.ps1` two over its ratchet, both for weeks, because the
    # only thing that ran them was a turn remembering to. One row over the same
    # wide net makes every member standing at once: a test script edited today
    # puts the floor DUE, and `parity-tasks.ps1 validate` refuses the commit
    # until it has been run green.
    #
    # A green floor may carry PENDING members - audits red against a filed task,
    # listed in $HARNESS_FLOOR_PENDING - and it still stamps. That is deliberate
    # and it is not the "only a clean run stamps" rule being bent: those reds are
    # named, tracked and re-reported on every run, and the alternative is a row
    # that is due forever, which wedges the gate it is supposed to arm.
    [pscustomobject]@{
        Name   = 'harness-floor'
        Script = 'scripts\harness-floor.ps1'
        # T1958: the per-turn sweep is scoped to what changed since the floor
        # was last verified green; it runs everything itself when it must.
        RunArgs = '-Scoped'
        Stamp  = 'test\win32\harness-floor.stamp.json'
        Covers = @(
            'test\win32\*.ps1',
            'test\win32\lib\*.ps1',
            'scripts\harness-floor.ps1',
            'scripts\lib\HarnessFloor.ps1',
            # T740: the floor's members mostly live under test\win32\ and are
            # covered by the wildcards above; this one's subject is a scanner
            # in scripts\, so name it or editing the scanner leaves the floor
            # green over code it has never run.
            'scripts\vt-escape-scan.ps1'
        )
    },

    # T2193 - libghostty-vt's own tests (`zig build test-lib-vt`): the two test
    # binaries rooted at src\lib_vt.zig (mod.vt and the C-ABI mod.vt_c). No
    # `-Lane all` lane builds them, so before this row nothing on this box ever
    # ran them. Covers the vt root, the terminal core and its C API, and the
    # unicode/simd helpers it imports, so an edit there puts the lane due;
    # floor-lane.ps1 -Lane vt stamps it on a whole green run.
    [pscustomobject]@{
        Name    = 'lib-vt'
        Script  = 'scripts\floor-lane.ps1'
        RunArgs = '-Lane vt'
        Stamp   = 'test\win32\lib-vt.stamp.json'
        Covers  = @(
            'src\lib_vt.zig',
            'src\terminal\*.zig',
            'src\terminal\*\*.zig',
            'src\terminal\*\*\*.zig',
            'src\unicode\*.zig',
            'src\simd\*.zig'
        )
    },

    # ...and the acceptance harness for the floor's own scoring, which is a
    # narrow row on purpose: it proves the ratchet has teeth (T1133) and needs
    # re-running when the ratchet moves, not when somebody edits an audit.
    [pscustomobject]@{
        Name   = 'harness-floor-teeth'
        Script = 'test\win32\harness-floor.ps1'
        Stamp  = 'test\win32\harness-floor-teeth.stamp.json'
        Covers = @(
            # H14 asserts the command floor-lane hands the runner; T2026
            # changed it and nothing made this harness due (T1032 turn).
            'scripts\floor-lane.ps1',
            'scripts\harness-floor.ps1',
            'scripts\lib\HarnessFloor.ps1',
            'test\win32\harness-floor.ps1'
        )
    },

    # T1969 - the scoped audits. A scoped harness-floor sweep hands its changed
    # top-level scripts to five members, which then read only those; this
    # proves each still catches a violator in a changed script, leaves one in
    # an unchanged script to the daily sweep, and reads the whole suite when
    # the list could hide a red.
    [pscustomobject]@{
        Name   = 'harness-scope'
        Script = 'test\win32\harness-scope.ps1'
        Stamp  = 'test\win32\harness-scope.stamp.json'
        Covers = @(
            'test\win32\harness-scope.ps1',
            'test\win32\lib\HarnessScope.ps1',
            'test\win32\foreground-audit.ps1',
            'test\win32\lib\ForegroundAudit.ps1',
            'test\win32\argv-hazard-audit.ps1',
            'test\win32\lib\ArgvHazardAudit.ps1',
            'test\win32\unroll-count-audit.ps1',
            'test\win32\lib\UnrollCountAudit.ps1',
            'test\win32\neuter-audit.ps1',
            'test\win32\lib\NeuterAudit.ps1',
            'test\win32\persistence-flag.ps1',
            'test\win32\lib\PersistenceSweep.ps1',
            'scripts\harness-floor.ps1',
            'scripts\lib\HarnessFloor.ps1'
        )
    },

    # T794 - the vacuous-count sweep. It covers BOTH trees rather than just the
    # analyzer, because the case the rule exists for is a script arriving with
    # `(Get-Thing ...).Count` in it: the harness-floor row above watches
    # `test\win32`, and `scripts\` has the same helpers and the same trap with
    # nothing else watching it. The sweep is about a minute.
    [pscustomobject]@{
        Name   = 'unroll-count'
        Script = 'test\win32\unroll-count-audit.ps1'
        Stamp  = 'test\win32\unroll-count-audit.stamp.json'
        Covers = @(
            'test\win32\unroll-count-audit.ps1',
            'test\win32\lib\UnrollCountAudit.ps1',
            'test\win32\lib\HarnessScope.ps1',
            'test\win32\unroll-count-audit.baseline.json',
            'scripts\*.ps1',
            'scripts\lib\*.ps1'
        )
    },

    # T1020 - the DIP-rounding sweep. It watches every script in the tree, not
    # just ChromeGeometry.ps1, because the defect arrives as a new script that
    # converts a DIP length with a bare `[Math]::Round`: four subject-scoped
    # hand sweeps each missed the one script they were not looking at.
    [pscustomobject]@{
        Name   = 'dip-rounding'
        Script = 'test\win32\dip-rounding-audit.ps1'
        Stamp  = 'test\win32\dip-rounding-audit.stamp.json'
        Covers = @(
            'test\win32\dip-rounding-audit.ps1',
            'test\win32\lib\DipRoundingAudit.ps1',
            'test\win32\dip-rounding-audit.baseline.json'
        )
    },

    # T1032 - the click-coordinate sweep. Its family, plus the two libraries
    # whose CONTENT it depends on: TestDesktop.ps1 declares Send-TestMouse's
    # parameter order (which the analyzer binds positional calls by) and the
    # Send-TestClickStorm exemption's reason, and ChromeGeometry.ps1 holds the
    # geometry objects its teeth are measured against. The corpus-wide net (a
    # new script with a new click) is the harness-floor row, as for every
    # floor member.
    [pscustomobject]@{
        Name   = 'click-coord'
        Script = 'test\win32\click-coord-audit.ps1'
        Stamp  = 'test\win32\click-coord-audit.stamp.json'
        Covers = @(
            'test\win32\click-coord-audit.ps1',
            'test\win32\lib\ClickCoordAudit.ps1',
            'test\win32\lib\TestDesktop.ps1',
            'test\win32\lib\ChromeGeometry.ps1'
        )
    },

    # T1143 - the echo-marker sweep: a wait for a marker the same script typed,
    # which the shell's echo of the command line satisfies before the command
    # has run (T1116). Its own family; the corpus-wide net (a new script with a
    # new wait) is the harness-floor row, as for every floor member.
    [pscustomobject]@{
        Name   = 'echo-marker'
        Script = 'test\win32\echo-marker-audit.ps1'
        Stamp  = 'test\win32\echo-marker-audit.stamp.json'
        Covers = @(
            'test\win32\echo-marker-audit.ps1',
            'test\win32\lib\EchoMarkerAudit.ps1',
            'test\win32\echo-marker-audit.baseline.json'
        )
    },

    # T2176 - the native-stderr sweep: a redirected app call under Stop, which
    # the CLI's "Waiting for Ghoztty to answer" note ends with no verdict
    # (T1215). Covers the shared Invoke-Tolerant helper too: section C runs it
    # live against a real stderr line.
    [pscustomobject]@{
        Name   = 'native-stderr'
        Script = 'test\win32\native-stderr-audit.ps1'
        Stamp  = 'test\win32\native-stderr-audit.stamp.json'
        Covers = @(
            'test\win32\native-stderr-audit.ps1',
            'test\win32\lib\NativeStderrAudit.ps1',
            'test\win32\lib\NativeTolerant.ps1',
            'test\win32\native-stderr-audit.baseline.json'
        )
    },

    # T2179 - the sleep-handshake sweep: a bare Start-Sleep standing in for a
    # handshake (T1164's section-M flake shape), held to a per-file ratchet
    # that may only fall; a new harness starts at zero.
    [pscustomobject]@{
        Name   = 'sleep-handshake'
        Script = 'test\win32\sleep-handshake-audit.ps1'
        Stamp  = 'test\win32\sleep-handshake-audit.stamp.json'
        Covers = @(
            'test\win32\sleep-handshake-audit.ps1',
            'test\win32\lib\SleepAudit.ps1',
            'test\win32\sleep-handshake-audit.baseline.json'
        )
    },

    # T2024 - the WMI-bound audit: the shared libraries look processes up in
    # the kernel table (lib\ProcessTable.ps1), and anything left on WMI is
    # bounded. Covers the table itself (section D runs it) and the libraries
    # converted onto it; the corpus-wide net (a NEW library with a new WMI call)
    # is the harness-floor row, as for every floor member.
    [pscustomobject]@{
        Name   = 'wmi-bound'
        Script = 'test\win32\wmi-bound-audit.ps1'
        Stamp  = 'test\win32\wmi-bound-audit.stamp.json'
        Covers = @(
            'test\win32\wmi-bound-audit.ps1',
            'test\win32\lib\WmiBoundAudit.ps1',
            'test\win32\lib\ProcessTable.ps1',
            'test\win32\lib\CleanSlate.ps1',
            'test\win32\lib\HarnessLeak.ps1',
            'test\win32\lib\ModalSweep.ps1',
            'test\win32\lib\PaneIdle.ps1',
            'test\win32\lib\FloorFixture.ps1',
            'test\win32\lib\ProcessMemory.ps1'
        )
    },

    # T1281 - the pixel-oracle audit: a whole-capture aggregate (a mean, a
    # count, a colour set over every pixel) has to say why the whole capture is
    # the right region, because chrome alone satisfied one for a month (T1115).
    # Its own family; the corpus-wide net is the harness-floor row.
    [pscustomobject]@{
        Name   = 'pixel-oracle'
        Script = 'test\win32\pixel-oracle-audit.ps1'
        Stamp  = 'test\win32\pixel-oracle-audit.stamp.json'
        Covers = @(
            'test\win32\pixel-oracle-audit.ps1',
            'test\win32\lib\PixelOracleAudit.ps1',
            'test\win32\pixel-oracle-audit.baseline.json'
        )
    },

    # T1034 - the unwired-hook sweep. A hook documented "called by X" loses its
    # caller when the CALLER changes, anywhere in the tree (signalFrameDrawn's
    # would have been in src\renderer), so all of `src\` is covered, and the
    # test scripts too, since a script that posts a WM_APP_* message by name
    # is that message's sender. The run is a couple of seconds.
    [pscustomobject]@{
        Name   = 'unwired-hook'
        Script = 'test\win32\unwired-hook-audit.ps1'
        Stamp  = 'test\win32\unwired-hook-audit.stamp.json'
        Covers = @(
            'test\win32\unwired-hook-audit.ps1',
            'test\win32\lib\UnwiredHookAudit.ps1',
            'build.zig',
            'src\*.zig',
            'src\*\*.zig',
            'src\*\*\*.zig',
            'src\*\*\*\*.zig',
            'src\*\*\*\*\*.zig',
            'test\win32\*.ps1'
        )
    },

    # T796 - the seam sweep. It watches `test\win32\*.ps1` because a NEW script
    # is exactly how an unclassified seam arrives, and `src\**` because the
    # other half of a seam is the product learning to read the variable. Both
    # sides have to be in the covers list or the audit only ever fires on
    # edits to itself, which is the shape of a rule about nothing.
    [pscustomobject]@{
        Name   = 'seam-audit'
        Script = 'test\win32\seam-audit.ps1'
        Stamp  = 'test\win32\seam-audit.stamp.json'
        Covers = @(
            'test\win32\seam-audit.ps1',
            'test\win32\lib\SeamAudit.ps1',
            'test\win32\seam-audit.registry.json',
            'src\apprt\win32\*.zig',
            'src\remote\*.zig',
            'src\remote\agent\*.zig',
            'src\os\*.zig',
            'src\cli\*.zig',
            'src\renderer\*.zig',
            'src\termio\*.zig'
        )
    }
)

# ---------------------------------------------------------------------------
# Harnesses that deliberately have NO row above (T996), each with the reason.
# `uncovered` lists every top-level test\win32\*.ps1 that is neither a row's
# Script, a harness-floor member (scripts\lib\HarnessFloor.ps1 - the
# `harness-floor` row runs them all), nor named here, so the coverage gap is a
# number rather than a series of surprises (T884, T967, T972, T981, T993 were
# each found by accident, one harness at a time).
#
# An entry here is a CLAIM that the harness needs no row, and `uncovered`
# checks it: an entry naming a script that does not exist, or one that has
# since grown a row, is reported STALE. Missing a row is not a reason - "nobody
# has written it yet" belongs in the uncovered list, where it is counted.
# ---------------------------------------------------------------------------
$UncoveredExempt = @(
    # The standing floor (go.md step 3): run by hand on every turn, so a stamp
    # could only ever say what the turn already did.
    [pscustomobject]@{ Script = 'test\win32\ipc-p1.ps1'; Why = 'standing P1 floor, run every turn (go.md step 3)' }
    [pscustomobject]@{ Script = 'test\win32\ipc-p2.ps1'; Why = 'standing P2 floor, run every turn (go.md step 3)' }
    [pscustomobject]@{ Script = 'test\win32\ipc-p3.ps1'; Why = 'standing P3 floor, run every turn (go.md step 3)' }
    # A helper process with no verdict (its own header, T221): ipc-timeout's
    # row runs it as the wedged peer and names it in its Covers (T1768).
    [pscustomobject]@{ Script = 'test\win32\ipc-fake-server.ps1'; Why = 'helper fake IPC server, no verdict; run and covered by the ipc-timeout row' }
    # The long-context soak (T53a/T53b): a 30-minute-to-hours drift measurement
    # whose product is a report under %TEMP%\ghoztty-soak, run on demand when a
    # tuning question is asked. Its daemon stays parked until T1795 (go.md), so
    # a row would only ever read due (T1768).
    [pscustomobject]@{ Script = 'test\win32\soak.ps1'; Why = 'on-demand long-context drift soak (30m+), a report not a gate; parked until T1795' }
)

# ---------------------------------------------------------------------------
# Shared test libraries that deliberately have NO behavioral row (T1015).
#
# `uncovered` asks the same question of test\win32\lib\*.ps1 that it asks of
# the harnesses: when this file changes, is some harness that actually RUNS it
# obliged to run again? A library answers yes when a row names it EXPLICITLY in
# its Covers, or when a harness-floor member loads it (the `harness-floor` row
# runs every member). A WILDCARD does not count - `test\win32\lib\*.ps1` is in
# the covers of the corpus sweeps (verdict-exit, stderr-capture, seam-audit,
# harness-floor, ...), which read a library's text without executing it, and
# T303 found TestDesktop.ps1 sitting behind exactly that for weeks: named by
# ten rows, run by none.
#
# The rows that answer for the libraries a single harness is not about, and
# why each was chosen (keep this list honest when a row moves):
#   PaneIdle.ps1         -> chooser-close-chord     (its only caller; readonly-badge loads it unused)
#   PipeBridge.ps1       -> chooser-resume-remote   (the bridged "remote" agent)
#   SelectionBar.ps1     -> viewer-toc-emphasis     (Find-SaturatedBar is the assertion)
#   SessionManifest.ps1  -> session-relaunch        (session-relaunch-notify's manifest reads)
#   ChromeGeometry.ps1   -> tab-strip               (the widest consumer: metrics, DIP rounding,
#                                                    published regions and measured extents)
#   paint-blocks.ps1     -> color-contrast          (its only consumer; a fixture, not a helper)
# and by the floor rather than a row: PaneLiveness.ps1 (persistence-flag.ps1
# asserts through Test-PaneLive), JobTeardown.ps1, VtText.ps1, TestScore.ps1
# and every *Audit.ps1 whose audit is a floor member.
#
# An entry below is a CLAIM that the library needs no row, checked the same
# way $UncoveredExempt is: a name that does not exist, or one that has since
# grown an explicit row, is reported STALE.
# ---------------------------------------------------------------------------
$LibUncoveredExempt = @(
    # A failure-message formatter. The composer scripts compare raw strings
    # with -ceq and call Show-Text only to RENDER the mismatch, so no edit here
    # can turn a red assertion green; the worst it can do is throw on a failure
    # path, which unwinds the body before Complete-TestBody and is scored red
    # by the T1039 completion marker anyway.
    [pscustomobject]@{ Script = 'test\win32\lib\ShowText.ps1'; Why = 'renders a failure message only; cannot flip a verdict (T1015)' }
)

function Get-RepoRelative([string]$full) {
    $rel = $full.Substring($Repo.Length).TrimStart('\', '/')
    return $rel.Replace('\', '/')
}

# T3292: an audit proving its own teeth plants a violator named `zz-...` (or
# `zzz-...`) into the shared tree for the length of its run and removes it in
# its `finally` (argv-hazard, body-complete, command-resolve, desktop-launch,
# foreground, fixed-ports, ... - T3638 tracks moving them to private mirrors).
# Under acceptance-parallel another worker's green run could stamp that
# transient file into ITS map, and the guard then read DUE (`removed ...`) the
# moment the planter cleaned up. No real file in the repo carries the prefix
# (the harness asserts that), so the walk simply never sees one: a planted
# fixture is neither stamped nor reported as `new`.
function Test-TransientFixture([string]$leaf) {
    return ($leaf -match '^zz+-')
}

function Get-CoveredFiles($row) {
    $found = New-Object System.Collections.Generic.List[string]
    foreach ($pattern in $row.Covers) {
        $full = Join-Path $Repo $pattern
        foreach ($f in @(Get-ChildItem -Path $full -File -ErrorAction SilentlyContinue)) {
            if (Test-TransientFixture $f.Name) { continue }
            $rel = Get-RepoRelative $f.FullName
            if (-not $found.Contains($rel)) { $found.Add($rel) | Out-Null }
        }
    }
    # Ordinal sort so the stamp's key order is the same on every box.
    return @($found.ToArray() | Sort-Object -CaseSensitive)
}

# Is this run auditing the repo the script itself lives in? The table's paths
# are FACTS ABOUT THIS REPOSITORY, so "that pattern matches nothing" only means
# something here; against a fixture or a foreign tree it is the normal case and
# already has its own sentence (`GUARD N/A`). Compared by resolved path rather
# than by "was -Repo passed", because the real pre-commit gate passes -Repo
# explicitly with the repo root in it (parity-tasks.ps1) - keying on the flag
# would have switched the check off in exactly the run that needs it.
$AuditingOwnRepo = $false
try {
    $ownRepo = Split-Path -Parent $PSScriptRoot
    $AuditingOwnRepo = ((Resolve-Path -LiteralPath $Repo).Path.TrimEnd('\', '/') -eq
        (Resolve-Path -LiteralPath $ownRepo).Path.TrimEnd('\', '/'))
} catch { $AuditingOwnRepo = $false }

function Get-TableFaults($rowsToAudit) {
    <#
      T1227. A `Covers` entry that matches NOTHING contributes nothing, silently:
      Get-CoveredFiles asks Get-ChildItem with -ErrorAction SilentlyContinue and
      moves on. A whole row that matches nothing is reported (`GUARD N/A`), but a
      row with one good pattern and one broken one is not - it looks CURRENT
      while quietly watching one file fewer than it claims. That is a check that
      cannot fire, which go.md says a gate must never be.

      Two faults, and they answer different questions:

        * control-char - a path carrying a byte below 0x20. Always checked, in
          any tree: no file can have such a name, so the entry is a typo
          wherever it is read. This is the shape a shell heredoc leaves behind
          when it halves a backslash (`\a` -> 0x07, `\b` -> 0x08).

        * matches-nothing - a pattern that matches no file while ANOTHER pattern
          in the same row does. The sibling is what makes it a typo rather than
          a foreign tree, and it is why this needs no allow-list: a row that is
          wholly inapplicable stays silent.
    #>
    $faults = @()
    foreach ($row in @($rowsToAudit)) {
        $matched = @{}
        foreach ($pattern in $row.Covers) {
            $n = @(Get-ChildItem -Path (Join-Path $Repo $pattern) -File -ErrorAction SilentlyContinue).Count
            $matched[$pattern] = $n
            if ($pattern -match '[\x00-\x1f\x7f]') {
                $shown = ($pattern -replace '[\x00-\x1f\x7f]', '?')
                $codes = @()
                foreach ($ch in $pattern.ToCharArray()) {
                    if ([int]$ch -lt 0x20 -or [int]$ch -eq 0x7f) { $codes += ('0x{0:x2}' -f [int]$ch) }
                }
                $faults += [pscustomobject]@{
                    Guard = $row.Name; Pattern = $shown; Reason = 'control-char'
                    Detail = ("contains {0} where a path separator belongs" -f ($codes -join ', '))
                }
            }
        }
        # T2790: a Scope must name a file the row covers, and every declaration
        # it names must exist there. Checked wherever the scoped file exists:
        # the file being present is what makes a missing name a stale scope
        # rather than a foreign tree.
        $covered = $null
        foreach ($entry in (Get-RowScopeMap $row).GetEnumerator()) {
            if ($null -eq $covered) { $covered = @(Get-CoveredFiles $row) }
            $rel = $entry.Key
            $full = Join-Path $Repo $rel
            if (-not (Test-Path -LiteralPath $full -PathType Leaf)) { continue }
            if ($covered -notcontains $rel) {
                $faults += [pscustomobject]@{
                    Guard = $row.Name; Pattern = $rel; Reason = 'scope-uncovered'
                    Detail = 'its Scope names a file the row does not cover, so the scope can never apply'
                }
                continue
            }
            $res = Get-ScopeResult $full $entry.Value
            if ($res.Unsupported) {
                $faults += [pscustomobject]@{
                    Guard = $row.Name; Pattern = $rel; Reason = 'scope-unsupported'
                    Detail = 'a Scope can only name declarations in a .zig or .ps1/.psm1 file'
                }
            } elseif (@($res.Missing).Count -gt 0) {
                $faults += [pscustomobject]@{
                    Guard = $row.Name; Pattern = $rel; Reason = 'scope-missing'
                    Detail = ("its Scope names {0}, which the file no longer declares - it compares byte-exact until the scope is fixed" -f
                        ((@($res.Missing) | ForEach-Object { "'$_'" }) -join ', '))
                }
            }
        }
        if (-not $AuditingOwnRepo) { continue }
        $live = @($matched.Values | Where-Object { $_ -gt 0 }).Count
        if ($live -eq 0) { continue }
        foreach ($pattern in $row.Covers) {
            if ($matched[$pattern] -eq 0 -and $pattern -notmatch '[\x00-\x1f\x7f]') {
                $faults += [pscustomobject]@{
                    Guard = $row.Name; Pattern = $pattern; Reason = 'matches-nothing'
                    Detail = 'nothing in this tree matches it, though the row''s other patterns do'
                }
            }
        }
    }
    return @($faults)
}

function Write-TableFaults($faults) {
    foreach ($f in @($faults)) {
        "GUARD TABLE FAULT {0}: covers '{1}' - {2}" -f $f.Guard, $f.Pattern, $f.Detail
    }
    if (@($faults).Count -gt 0) {
        "  (a covered path that cannot match never changes, so its guard can never go due)"
        "  fix the path in scripts\guard-due.ps1, or drop the entry if the file is gone"
    }
}

function Get-NormalizedFileHash([string]$fullPath) {
    <#
      SHA-256 of the file's bytes with CRLF folded to LF and any UTF-8 BOM
      dropped. .ps1 carries no `text` attribute in .gitattributes, so the bytes
      on disk depend on the checkout's line-ending settings; hashing them raw
      would report every file as changed on a differently-configured clone, and
      a gate that cries wolf on a fresh clone is a gate nobody reads.

      Takes a full path rather than a repo-relative one so `stamp-ci` can hash a
      blob it extracted from a commit through the SAME normalisation the stamp
      itself uses - comparing a git blob hash against a working-tree file would
      answer a subtly different question (whether the checkout's filters match),
      which is not the question.
    #>
    $bytes = [System.IO.File]::ReadAllBytes($fullPath)
    $out = New-Object System.Collections.Generic.List[byte]
    $start = 0
    if ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF) { $start = 3 }
    for ($i = $start; $i -lt $bytes.Length; $i++) {
        if ($bytes[$i] -eq 0x0D -and ($i + 1) -lt $bytes.Length -and $bytes[$i + 1] -eq 0x0A) { continue }
        $out.Add($bytes[$i])
    }
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        $digest = $sha.ComputeHash($out.ToArray())
    } finally { $sha.Dispose() }
    return ([System.BitConverter]::ToString($digest)).Replace('-', '').ToLowerInvariant()
}

function Get-NormalizedHash([string]$relPath) {
    return Get-NormalizedFileHash (Join-Path $Repo $relPath)
}

<#
  T1521. The stamp asks "has anything that RUNS changed?", and for a PowerShell
  file a comment is not something that runs. Before this, a pass that only wrote
  explanations into 25 test scripts (T1012) turned 27 unrelated guards DUE -
  hours of GUI runs that could not discover anything - and the commit went out
  under -NoGuardDue, which is the habit the gate exists to break.

  So beside the byte hash, a stamp records a CODE hash for each covered .ps1:
  the file run through PowerShell's own tokenizer with its comments removed.
  The tokenizer, not a line scan, because it is the only reader that agrees with
  the interpreter about what a comment is - a `#` inside a quoted string or a
  here-string body is string text to it, and so to this hash.

  Three things keep the rule honest:
    * MARKER comments stay in the hash. Sweeps read `# persistence:`,
      `# stderr:`, `# cleanslate-exempt:`, `# @timing-sensitive`, `#requires`
      and their kin, so editing one changes what a sweep concludes - see
      Test-MarkerCommentLine for the shape.
    * A row whose Covers holds a wildcard is a SOURCE AUDIT (harness-floor,
      argv-hazard, unwired-hook ...): it reads the text, comments included, so
      it keeps byte-exact hashing. `ByteExact = $true` opts any other row out.
    * The code hash only ever EXCUSES a byte difference. A stamp with no code
      entry for a file (every stamp written before T1521, or a file that does
      not parse) compares byte-exact as it always did, so this change makes no
      guard due and no guard current on the day it lands.
#>
$script:CodeHashCache = @{}

function Test-CommentInsensitiveRow($row) {
    if ($row.PSObject.Properties['ByteExact'] -and $row.ByteExact) { return $false }
    foreach ($p in @($row.Covers)) { if ([string]$p -match '[*?]') { return $false } }
    return $true
}

function Test-CodeHashPath([string]$relPath) {
    return ($relPath -match '\.(ps1|psm1)$')
}

function Test-MarkerCommentLine([string]$line) {
    # One line of a comment token, `#`/`<#`/`#>` stripped: a lowercase
    # `name:`/`name=` key, an `@tag`, or `requires`. Deliberately generous - a
    # prose line that happens to look like a key stays in the hash, which costs
    # one re-run; a marker that fell out of it would cost a missed sweep.
    $s = ($line.Trim() -replace '^<?#+', '' -replace '#>$', '').Trim()
    return ($s -cmatch '^(requires\b|@[A-Za-z][\w-]*|[a-z][a-z0-9]*(-[a-z0-9]+)*\s*[:=])')
}

function Get-PsCodeText([string]$text) {
    <#
      The file as the interpreter sees it, minus comments: tokens in order,
      runs of blank lines collapsed, indentation dropped, and a single space
      wherever the source had any gap between two tokens (adjacency is kept -
      `$a[0]` and `$a [0]` are different code). $null when the file does not
      parse, which sends the caller back to the byte hash.
    #>
    $tokens = $null; $errors = $null
    [void][System.Management.Automation.Language.Parser]::ParseInput($text, [ref]$tokens, [ref]$errors)
    if ($null -ne $errors -and @($errors).Count -gt 0) { return $null }
    $sb = New-Object System.Text.StringBuilder
    $prevEnd = 0
    $atLineStart = $true
    $pendingSpace = $false
    foreach ($t in $tokens) {
        $start = $t.Extent.StartOffset
        if ($start -gt $prevEnd) { $pendingSpace = $true }
        $prevEnd = $t.Extent.EndOffset
        $kind = [string]$t.Kind
        $piece = $t.Text
        if ($kind -eq 'Comment') {
            $kept = @(($t.Text -split "`r?`n") | Where-Object { Test-MarkerCommentLine $_ } | ForEach-Object { $_.Trim() })
            if ($kept.Count -eq 0) { $pendingSpace = $true; continue }
            $piece = $kept -join "`n"
        }
        if ($kind -eq 'NewLine' -or $kind -eq 'EndOfInput') {
            if (-not $atLineStart) { [void]$sb.Append("`n"); $atLineStart = $true }
            $pendingSpace = $false
            continue
        }
        if ($pendingSpace -and -not $atLineStart) { [void]$sb.Append(' ') }
        [void]$sb.Append($piece)
        $atLineStart = $false
        $pendingSpace = $false
    }
    return $sb.ToString()
}

function Get-CodeFileHash([string]$fullPath) {
    $bytes = [System.IO.File]::ReadAllBytes($fullPath)
    $text = (New-Object System.Text.UTF8Encoding($false)).GetString($bytes)
    if ($text.Length -gt 0 -and $text[0] -eq [char]0xFEFF) { $text = $text.Substring(1) }
    $code = Get-PsCodeText $text
    if ($null -eq $code) { return $null }
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        $digest = $sha.ComputeHash([System.Text.Encoding]::UTF8.GetBytes($code))
    } finally { $sha.Dispose() }
    return 'code1:' + ([System.BitConverter]::ToString($digest)).Replace('-', '').ToLowerInvariant()
}

function Get-CodeHash([string]$relPath) {
    if ($script:CodeHashCache.ContainsKey($relPath)) { return $script:CodeHashCache[$relPath] }
    $h = $null
    try { $h = Get-CodeFileHash (Join-Path $Repo $relPath) } catch { $h = $null }
    $script:CodeHashCache[$relPath] = $h
    return $h
}

function Get-LiveCodeMap($row, $live) {
    $map = [ordered]@{}
    if (-not (Test-CommentInsensitiveRow $row)) { return $map }
    foreach ($rel in $live.Keys) {
        if (-not (Test-CodeHashPath $rel)) { continue }
        $h = Get-CodeHash $rel
        if ($h) { $map[$rel] = $h }
    }
    return $map
}

function Get-StampCodeMap($stamp) {
    $map = [ordered]@{}
    if ($null -eq $stamp -or $null -eq $stamp.PSObject.Properties['code'] -or $null -eq $stamp.code) { return $map }
    foreach ($p in $stamp.code.PSObject.Properties) { $map[$p.Name] = [string]$p.Value }
    return $map
}

<#
  T2790. A row may also narrow WHAT inside a covered file can move its verdict:
  `Scope` maps a covered file to the declarations its harness actually reaches,

      Scope = @{ 'src\apprt\win32\Window.zig' = @('handleDrop', 'drop_slop_px') }

  and beside the byte hash the stamp records a SCOPE hash for that file - the
  named declarations' text (Zig `fn`/`const`/`var`, or PowerShell `function`),
  comments dropped. A byte difference the scope hash explains is an edit outside
  everything the harness exercises, and is not due. Before this, a one-constant
  flip in a file 45 rows list (Window.zig) obliged all 45 harnesses whether or
  not the changed lines were on any path they run.

  The scope is a CLAIM the row's author makes, so the rules lean one way:
    * Only a row that declares a scope is affected; every other row, and every
      file a scope does not name, compares exactly as before.
    * A declaration the file does not contain (renamed, deleted, typo) yields no
      scope hash, so that file falls back to the byte hash - and is reported as
      a table fault, because a scope that silently stopped narrowing is a row
      nobody maintains.
    * The scope hash only ever EXCUSES a byte difference. A stamp with no scope
      entry for a file compares byte-exact, and editing the scope list itself
      changes the hash (the names are part of it), so narrowing a row can never
      turn it current over code its last green run did not see.
    * List the knobs too. A function whose behaviour hangs on a file-level
      constant reaches that constant; leave it out and an edit to it is excused.
#>
$script:ScopeHashCache = @{}

function Get-RowScopeMap($row) {
    # The row's Scope as repo-relative forward-slash path -> string[] of names.
    $map = [ordered]@{}
    if ($null -eq $row.PSObject.Properties['Scope'] -or $null -eq $row.Scope) { return $map }
    foreach ($k in @($row.Scope.Keys)) {
        $rel = ([string]$k).Replace('\', '/')
        $map[$rel] = @(@($row.Scope[$k]) | ForEach-Object { [string]$_ } | Where-Object { $_ })
    }
    return $map
}

function Get-ZigDeclTexts([string]$text, [string]$name) {
    <#
      Every top-level-or-nested declaration of `$name` in Zig source, each as its
      text with `//` comments removed, lines trimmed and blank lines dropped. A
      name declared twice (two structs each with an `init`) yields both, so a
      scope naming it watches both. Empty when the name is not declared.

      The scan is a small lexer rather than a regex over the body, because a
      brace inside a string or a comment must not end a function: it skips
      `//` comments, "..." strings with escapes, '...' char literals, and `\\`
      multiline string lines.
    #>
    $out = @()
    $rx = '(?m)^[ \t]*(?:pub[ \t]+)?(?:(?:export|extern|inline|noinline|threadlocal)[ \t]+)*(fn|const|var)[ \t]+' +
        [regex]::Escape($name) + '\b'
    foreach ($m in [regex]::Matches($text, $rx)) {
        $isFn = ($m.Groups[1].Value -eq 'fn')
        $i = $m.Index
        $depth = 0
        $sb = New-Object System.Text.StringBuilder
        $end = -1
        while ($i -lt $text.Length) {
            $c = $text[$i]
            $n = if ($i + 1 -lt $text.Length) { $text[$i + 1] } else { [char]0 }
            if ($c -eq '/' -and $n -eq '/') {
                while ($i -lt $text.Length -and $text[$i] -ne "`n") { $i++ }
                continue
            }
            if ($c -eq '\' -and $n -eq '\') {
                while ($i -lt $text.Length -and $text[$i] -ne "`n") { [void]$sb.Append($text[$i]); $i++ }
                continue
            }
            if ($c -eq '"' -or $c -eq "'") {
                $q = $c
                [void]$sb.Append($c); $i++
                while ($i -lt $text.Length -and $text[$i] -ne $q -and $text[$i] -ne "`n") {
                    if ($text[$i] -eq '\' -and $i + 1 -lt $text.Length) { [void]$sb.Append($text[$i]); $i++ }
                    [void]$sb.Append($text[$i]); $i++
                }
                if ($i -lt $text.Length) { [void]$sb.Append($text[$i]); $i++ }
                continue
            }
            [void]$sb.Append($c)
            if ($c -eq '{' -or $c -eq '(' -or $c -eq '[') { $depth++ }
            elseif ($c -eq '}' -or $c -eq ')' -or $c -eq ']') {
                $depth--
                if ($isFn -and $c -eq '}' -and $depth -eq 0) { $end = $i; break }
            }
            elseif ($c -eq ';' -and $depth -eq 0) { $end = $i; break }
            $i++
        }
        if ($end -lt 0) { continue }
        $lines = @(($sb.ToString() -split "`r?`n") | ForEach-Object { $_.Trim() } | Where-Object { $_ })
        $out += ($lines -join "`n")
    }
    return @($out)
}

function Get-PsDeclTexts([string]$text, [string]$name) {
    # Every `function <name>` in PowerShell source, comments removed the T1521
    # way. Empty when the file does not parse or does not define it.
    $tokens = $null; $errors = $null
    $ast = [System.Management.Automation.Language.Parser]::ParseInput($text, [ref]$tokens, [ref]$errors)
    if ($null -ne $errors -and @($errors).Count -gt 0) { return @() }
    $out = @()
    $defs = $ast.FindAll({ param($a)
            $a -is [System.Management.Automation.Language.FunctionDefinitionAst] }, $true)
    foreach ($d in $defs) {
        if ($d.Name -ne $name) { continue }
        $code = Get-PsCodeText $d.Extent.Text
        if ($null -ne $code) { $out += $code }
    }
    return @($out)
}

function Get-ScopeResult([string]$fullPath, [string[]]$names) {
    <#
      The scope hash of one file under a list of declaration names, plus the
      names it could not find. Hash is $null when any name is missing, the file
      is not Zig or PowerShell, or it cannot be read - and $null always means
      "compare the bytes".
    #>
    $missing = @()
    $ext = [System.IO.Path]::GetExtension($fullPath).ToLowerInvariant()
    if ($ext -ne '.zig' -and $ext -ne '.ps1' -and $ext -ne '.psm1') {
        return [pscustomobject]@{ Hash = $null; Missing = @($names); Unsupported = $true }
    }
    $text = ''
    try {
        $bytes = [System.IO.File]::ReadAllBytes($fullPath)
        $text = (New-Object System.Text.UTF8Encoding($false)).GetString($bytes)
        if ($text.Length -gt 0 -and $text[0] -eq [char]0xFEFF) { $text = $text.Substring(1) }
        $text = $text -replace "`r`n", "`n"
    } catch {
        return [pscustomobject]@{ Hash = $null; Missing = @($names); Unsupported = $false }
    }
    $sb = New-Object System.Text.StringBuilder
    foreach ($nm in @($names | Sort-Object -CaseSensitive -Unique)) {
        $texts = if ($ext -eq '.zig') { Get-ZigDeclTexts $text $nm } else { Get-PsDeclTexts $text $nm }
        if (@($texts).Count -eq 0) { $missing += $nm; continue }
        [void]$sb.Append("== $nm`n")
        foreach ($t in $texts) { [void]$sb.Append($t).Append("`n") }
    }
    if ($missing.Count -gt 0) {
        return [pscustomobject]@{ Hash = $null; Missing = $missing; Unsupported = $false }
    }
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        $digest = $sha.ComputeHash([System.Text.Encoding]::UTF8.GetBytes($sb.ToString()))
    } finally { $sha.Dispose() }
    $h = 'scope1:' + ([System.BitConverter]::ToString($digest)).Replace('-', '').ToLowerInvariant()
    return [pscustomobject]@{ Hash = $h; Missing = @(); Unsupported = $false }
}

function Get-ScopeHash($row, [string]$relPath) {
    $scope = Get-RowScopeMap $row
    if (-not $scope.Contains($relPath)) { return $null }
    $key = $row.Name + '|' + $relPath
    if (-not $script:ScopeHashCache.ContainsKey($key)) {
        $script:ScopeHashCache[$key] = Get-ScopeResult (Join-Path $Repo $relPath) $scope[$relPath]
    }
    return $script:ScopeHashCache[$key].Hash
}

function Get-LiveScopeMap($row, $live) {
    $map = [ordered]@{}
    foreach ($rel in @((Get-RowScopeMap $row).Keys)) {
        if (-not $live.Contains($rel)) { continue }
        $h = Get-ScopeHash $row $rel
        if ($h) { $map[$rel] = $h }
    }
    return $map
}

function Get-StampScopeMap($stamp) {
    $map = [ordered]@{}
    if ($null -eq $stamp -or $null -eq $stamp.PSObject.Properties['scope'] -or $null -eq $stamp.scope) { return $map }
    foreach ($p in $stamp.scope.PSObject.Properties) { $map[$p.Name] = [string]$p.Value }
    return $map
}

function Get-LiveMap($row) {
    $map = [ordered]@{}
    foreach ($rel in (Get-CoveredFiles $row)) { $map[$rel] = Get-NormalizedHash $rel }
    return $map
}

<#
  T1325. A row may also watch files that live in ANOTHER tree - `Upstream` is a
  list of paths inside `origin/main`, and their blob shas go into the stamp
  beside the covered files' hashes.

  Why a row would want that: `hook-json` asserts that the vendored asset mirror
  is byte-identical to tip-of-main, and NOTHING in our tree changes when main
  advances. So the mirror went stale on 2026-09-02, the harness would have said
  so, and the guard never reopened to ask it - the T1099 shape, a verdict that
  can only ever say "fine" until something unrelated pokes it. Keying on the
  upstream BLOB rather than on main's head sha means ordinary main churn is
  silent and a change to a file we actually mirror is not.

  An answer is only possible where `origin/main` exists; a clone without it (a
  fixture repo, a fresh worktree with no fetch) gets $null, and $null means
  "cannot answer", never "changed" - so the gate can no more go red for missing
  a remote than it can for missing the files it covers.
#>
function Get-UpstreamMap($row) {
    if (-not $row.Upstream) { return $null }
    # try/catch as well as 2>$null: a tree with no `.git` at all makes git print
    # a repository-level fatal that --quiet cannot suppress, and under this
    # script's ErrorActionPreference that is a terminating NativeCommandError
    # rather than a line on stderr. That tree is precisely the "cannot answer"
    # case, so it must be a $null, not a throw.
    $head = ''
    try { $head = (& git -C $Repo rev-parse --verify --quiet origin/main 2>$null | Out-String).Trim() } catch { $head = '' }
    if (-not $head) { return $null }
    $map = [ordered]@{}
    foreach ($rel in @($row.Upstream)) {
        $ref = "origin/main:$($rel -replace '\\', '/')"
        $sha = ''
        try { $sha = (& git -C $Repo rev-parse --verify --quiet $ref 2>$null | Out-String).Trim() } catch { $sha = '' }
        # A path main has DELETED is a real finding, not a reason to bail: the
        # empty string differs from whatever the stamp holds, so it reads as
        # moved and the harness gets to say what that means.
        $map[$ref] = $sha
    }
    return $map
}

function Read-Stamp($row) {
    $path = Join-Path $Repo $row.Stamp
    if (-not (Test-Path -LiteralPath $path)) { return $null }
    try {
        $raw = [System.IO.File]::ReadAllText($path, [System.Text.Encoding]::UTF8)
        return ($raw | ConvertFrom-Json)
    } catch { return $null }
}

function Get-StampMap($stamp) {
    $map = [ordered]@{}
    if ($null -eq $stamp -or $null -eq $stamp.files) { return $map }
    foreach ($p in $stamp.files.PSObject.Properties) { $map[$p.Name] = [string]$p.Value }
    return $map
}

function Get-StampUpstreamMap($stamp) {
    $map = [ordered]@{}
    if ($null -eq $stamp -or $null -eq $stamp.upstream) { return $map }
    foreach ($p in $stamp.upstream.PSObject.Properties) { $map[$p.Name] = [string]$p.Value }
    return $map
}

function Get-KnownBlocker($row) {
    <#
      T938. A row may name the OPEN task that explains why it cannot be
      cleared on this box (`KnownBlockedBy = 'T1256'`). Returned only while
      that task is still open - read from its own file, never trusted from the
      table - so the note disappears the moment the reason for it does, rather
      than outliving it as the next false all-clear. A pointer to a task that
      is closed, or that does not exist, yields $null and the row reads as an
      ordinary due guard again.
    #>
    $t = Get-TaskInfo ([string]$row.KnownBlockedBy)
    if ($null -eq $t -or -not $t.Open) { return $null }
    return $t
}

function Get-TaskInfo([string]$id) {
    <#
      A task's status and title, read from its own file's frontmatter - the one
      reader behind both T938's known-blocked pointer and T1165's ack, so the
      two can never disagree about whether a task is still open. $null when
      there is no such file; `Open` is false for done/skipped (or no status).
    #>
    if (-not $id) { return $null }
    $file = Join-Path $Repo ("docs\design\windows-parity-tasks\{0}.md" -f $id)
    if (-not (Test-Path -LiteralPath $file)) { return $null }
    $status = ''; $title = ''
    $inFront = $false
    foreach ($line in [System.IO.File]::ReadAllLines($file, [System.Text.Encoding]::UTF8)) {
        if ($line -eq '---') { if ($inFront) { break } else { $inFront = $true; continue } }
        if (-not $inFront) { continue }
        if ($line -match '^status:\s*"?(.*?)"?\s*$') { $status = $Matches[1] }
        elseif ($line -match '^title:\s*"?(.*?)"?\s*$') { $title = $Matches[1] }
    }
    $open = [bool]($status -and $status -notmatch '^(done|skipped)')
    return [pscustomobject]@{ Id = $id; Status = $status; Title = $title; Open = $open }
}

<#
  T1165. An ACK hands one DUE guard to the open task that owns its red, so
  `validate` stops failing on THAT guard while every other row stays armed. The
  only way past before was `-NoGuardDue`, which switched off all ~300 rows to
  excuse one - and three turns on 2026-08-23 walked past fork-identity that way.

  The ack is a committed file per guard (it travels with the tree, like the
  stamp, so the other lane and the other seat see the same answer), and it is
  VERIFIED on every check, never trusted: once its task is done or skipped, or
  if the id does not exist, the guard reads `GUARD DUE` again with an
  `ACK EXPIRED` line naming the task, and fails the gate - an ack must not
  outlive its reason. A green run of the harness deletes the ack along with
  writing the stamp, so a fixed guard never carries a stale one.
#>
function Get-AckPath($row) {
    return Join-Path $Repo ("docs\design\windows-parity-guard-acks\{0}.json" -f $row.Name)
}

function Read-Ack($row) {
    $path = Get-AckPath $row
    if (-not (Test-Path -LiteralPath $path)) { return $null }
    try {
        return ([System.IO.File]::ReadAllText($path, [System.Text.Encoding]::UTF8) | ConvertFrom-Json)
    } catch {
        # An unreadable ack is an ack to nothing: it must expire, not excuse.
        return [pscustomobject]@{ task = '(unreadable ack file)' }
    }
}

function Get-GuardState($row) {
    <#
      The whole decision, as data: Kind ('current' | 'due'), Findings (one per
      file that moved), plus what the stamp said. Pure apart from reading files,
      so `check`, `-Json` and the acceptance script all read the same answer.
    #>
    $live = Get-LiveMap $row
    $stamp = Read-Stamp $row
    $stamped = Get-StampMap $stamp

    # A row whose coverage matches NO file in this tree is not applicable here:
    # there is nothing that could have changed, so it cannot be due. That is the
    # normal case whenever the gate is pointed at a foreign tree -- which is
    # exactly what this gate's own acceptance script does, with a fixture repo
    # shaped like ONE row. Without this, adding a second row to the table made
    # eight of its arms fail over an exit code that had nothing to do with them,
    # and every future row would do it again.
    #
    # It is reported, never silent: a row whose globs are a typo says so as
    # `GUARD N/A`, which is a different sentence from `GUARD CURRENT` and cannot
    # be mistaken for one.
    if ($live.Count -eq 0 -and $null -eq $stamp) {
        return [pscustomobject]@{
            Name = $row.Name; Script = $row.Script; RunArgs = [string]$row.RunArgs; Stamp = $row.Stamp
            Advisory = [bool]$row.Advisory; CiGuard = ($null -ne $row.CiEvidence)
            Kind = 'n/a'; Reason = 'no-covered-files'; Findings = @()
            Files = @(); StampedAt = ''; StampedCommit = ''; StampedUncommitted = @()
            StampedSource = ''; StampedCiUrl = ''
        }
    }
    # A plain array, not a generic List: PowerShell 5.1's enumerable binder
    # throws "Argument types do not match" on @(<empty List[object]>), which is
    # exactly the CURRENT case - the one this gate reports most often.
    $findings = @()

    if ($null -eq $stamp) {
        return [pscustomobject]@{
            Name = $row.Name; Script = $row.Script; RunArgs = [string]$row.RunArgs; Stamp = $row.Stamp
            Advisory = [bool]$row.Advisory; CiGuard = ($null -ne $row.CiEvidence)
            Kind = 'due'; Reason = 'no-stamp'; Findings = @()
            Files = @($live.Keys); StampedAt = ''; StampedCommit = ''; StampedUncommitted = @()
            StampedSource = ''; StampedCiUrl = ''
        }
    }

    # T1521: a byte difference the stamped CODE hash explains is a comment-only
    # edit, and is not due. Only a row that is comment-insensitive, and only a
    # file the stamp recorded a code hash for, can be excused this way.
    $stampedCode = Get-StampCodeMap $stamp
    $insensitive = Test-CommentInsensitiveRow $row
    $commentOnly = @()
    # T2790: and one the stamped SCOPE hash explains is an edit outside every
    # declaration the row says its harness reaches.
    $stampedScope = Get-StampScopeMap $stamp
    $outsideScope = @()
    foreach ($rel in $live.Keys) {
        if (-not $stamped.Contains($rel)) {
            $findings += [pscustomobject]@{ Kind = 'new'; Path = $rel }
        } elseif ($stamped[$rel] -ne $live[$rel]) {
            $h = $null
            if ($insensitive -and $stampedCode.Contains($rel) -and (Test-CodeHashPath $rel)) { $h = Get-CodeHash $rel }
            $sh = $null
            if ($stampedScope.Contains($rel)) { $sh = Get-ScopeHash $row $rel }
            if ($h -and $h -eq $stampedCode[$rel]) {
                $commentOnly += $rel
            } elseif ($sh -and $sh -eq $stampedScope[$rel]) {
                $outsideScope += $rel
            } else {
                $findings += [pscustomobject]@{ Kind = 'changed'; Path = $rel }
            }
        }
    }
    foreach ($rel in @($stamped.Keys)) {
        if (-not $live.Contains($rel)) {
            $findings += [pscustomobject]@{ Kind = 'removed'; Path = $rel }
        }
    }

    # The upstream half (T1325), reported as its own finding kind so a reader
    # can tell "somebody edited our copy" from "main edited theirs".
    $upstreamMoved = $false
    $liveUp = Get-UpstreamMap $row
    if ($null -ne $liveUp) {
        $stampedUp = Get-StampUpstreamMap $stamp
        foreach ($ref in $liveUp.Keys) {
            if (-not $stampedUp.Contains($ref) -or $stampedUp[$ref] -ne $liveUp[$ref]) {
                $findings += [pscustomobject]@{ Kind = 'upstream'; Path = $ref }
                $upstreamMoved = $true
            }
        }
    }

    $kind = if ($findings.Count -gt 0) { 'due' } else { 'current' }
    $reason = ''
    if ($findings.Count -gt 0) {
        $reason = if ($upstreamMoved -and $findings.Count -eq @($findings | Where-Object { $_.Kind -eq 'upstream' }).Count) {
            'upstream-moved'
        } else { 'covered-files-changed' }
    }
    return [pscustomobject]@{
        Name = $row.Name; Script = $row.Script; RunArgs = [string]$row.RunArgs; Stamp = $row.Stamp
        Advisory = [bool]$row.Advisory; CiGuard = ($null -ne $row.CiEvidence)
        Kind = $kind; Reason = $reason; Findings = $findings
        Files = @($live.Keys)
        CommentOnly = $commentOnly
        OutsideScope = $outsideScope
        StampedAt = [string]$stamp.generated
        StampedCommit = [string]$stamp.commit
        StampedUncommitted = @($stamp.uncommitted | Where-Object { $_ })
        StampedSource = [string]$stamp.source
        StampedCiUrl = [string]$stamp.ciRun
    }
}

function Write-Stamp($row, $Provenance) {
    <#
      Rewrite the stamp only when the file MAP actually moved. A green harness
      run that changed nothing must leave a clean working tree behind it -
      otherwise every run of the harness produces a diff, and a diff nobody
      means is a diff nobody reads.

      $Provenance (T1189) is an ordered map of extra fields describing WHERE the
      evidence came from - the CI run url and sha, for a stamp written by
      `stamp-ci`. A change of provenance over an unchanged file map still
      rewrites, because "the same code, proved somewhere else" is exactly the
      transition worth recording; a stamp that already names this run is left
      alone, so re-running stamp-ci is a no-op like every other update here.
    #>
    $live = Get-LiveMap $row
    $prevStamp = Read-Stamp $row
    $existing = Get-StampMap $prevStamp
    $same = ($existing.Count -eq $live.Count)
    if ($same) {
        foreach ($k in $live.Keys) {
            if (-not $existing.Contains($k) -or $existing[$k] -ne $live[$k]) { $same = $false; break }
        }
    }
    # T1521: the code map is part of what a stamp vouches for, so a stamp from
    # before it (no `code` key) is rewritten once by its next green run.
    $liveCode = Get-LiveCodeMap $row $live
    $prevCode = Get-StampCodeMap $prevStamp
    if ($same) {
        if ($liveCode.Count -ne $prevCode.Count) { $same = $false }
        else {
            foreach ($k in $liveCode.Keys) {
                if (-not $prevCode.Contains($k) -or $prevCode[$k] -ne $liveCode[$k]) { $same = $false; break }
            }
        }
    }
    # T2790: the scope map likewise, so a row that gains a Scope is rewritten
    # by its next green run rather than reporting STAMP UNCHANGED.
    $liveScope = Get-LiveScopeMap $row $live
    $prevScope = Get-StampScopeMap $prevStamp
    if ($same) {
        if ($liveScope.Count -ne $prevScope.Count) { $same = $false }
        else {
            foreach ($k in $liveScope.Keys) {
                if (-not $prevScope.Contains($k) -or $prevScope[$k] -ne $liveScope[$k]) { $same = $false; break }
            }
        }
    }
    # The upstream shas the run just vouched for (T1325). Where `origin/main` is
    # unreachable the previous stamp's map is carried forward untouched: a box
    # that cannot ask the question must not answer it by erasing the key, which
    # would silently retire the guard for everybody who pulls that stamp.
    $liveUp = Get-UpstreamMap $row
    $prevUp = Get-StampUpstreamMap $prevStamp
    if ($null -eq $liveUp) { $liveUp = $prevUp }
    if ($same) {
        if ($liveUp.Count -ne $prevUp.Count) { $same = $false }
        else {
            foreach ($k in $liveUp.Keys) {
                if (-not $prevUp.Contains($k) -or $prevUp[$k] -ne $liveUp[$k]) { $same = $false; break }
            }
        }
    }
    if ($same -and $Provenance) {
        foreach ($k in $Provenance.Keys) {
            $was = if ($prevStamp) { [string]$prevStamp.$k } else { '' }
            if ($was -ne [string]$Provenance[$k]) { $same = $false; break }
        }
    }
    elseif ($same -and $prevStamp -and [string]$prevStamp.source) {
        # A local harness run re-taking a stamp that CI had written must drop
        # the CI provenance with it, or the file keeps naming a run that is no
        # longer what vouches for it.
        $same = $false
    }
    if ($same) { return [pscustomobject]@{ Written = $false; Files = @($live.Keys) } }

    $commit = ''
    try { $commit = (& git -C $Repo rev-parse --short HEAD 2>$null | Out-String).Trim() } catch { $commit = '' }

    <#
      Which covered files were NOT that commit's content when the stamp was
      taken (T1164). The stamp gate is a CONTENT check and always was, so this
      changes no verdict - it exists because the provenance line did not say
      so. On 2026-08-23 a green run at 01:59 stamped the working tree that was
      committed seven minutes later as 9d445b377, and the line therefore read
      `stamped 2026-08-23 from 820193367` - a commit that predated the change.
      A turn read that as proof the gate had let a changed file through and
      opened a question about the gate; the gate was right and the sentence was
      not. `from <sha> +N uncommitted` cannot be read that way.
    #>
    $uncommitted = @()
    try {
        $porcelain = @(& git -C $Repo status --porcelain --untracked-files=all -- @($live.Keys) 2>$null)
        foreach ($line in $porcelain) {
            if (-not $line -or $line.Length -le 3) { continue }
            # `XY <path>`, and for a rename `XY <old> -> <new>`: the new name is
            # the one that is in the stamp.
            $path = $line.Substring(3).Trim()
            $arrow = $path.LastIndexOf(' -> ')
            if ($arrow -ge 0) { $path = $path.Substring($arrow + 4) }
            $uncommitted += $path.Trim('"').Replace('\', '/')
        }
    } catch { $uncommitted = @() }
    $uncommitted = @($uncommitted | Sort-Object -Unique)

    $files = [ordered]@{}
    foreach ($k in $live.Keys) { $files[$k] = $live[$k] }
    $doc = [ordered]@{
        guard        = $row.Name
        script       = $row.Script.Replace('\', '/')
        generated    = (Get-Date -Format 'yyyy-MM-ddTHH:mm:ssK')
        commit       = $commit
        uncommitted  = $uncommitted
    }
    if ($Provenance) { foreach ($k in $Provenance.Keys) { $doc[$k] = $Provenance[$k] } }
    if ($liveUp.Count -gt 0) {
        $up = [ordered]@{}
        foreach ($k in $liveUp.Keys) { $up[$k] = $liveUp[$k] }
        $doc['upstream'] = $up
    }
    $doc['files'] = $files
    if ($liveCode.Count -gt 0) {
        $code = [ordered]@{}
        foreach ($k in $liveCode.Keys) { $code[$k] = $liveCode[$k] }
        $doc['code'] = $code
    }
    if ($liveScope.Count -gt 0) {
        $sc = [ordered]@{}
        foreach ($k in $liveScope.Keys) { $sc[$k] = $liveScope[$k] }
        $doc['scope'] = $sc
    }
    $json = ($doc | ConvertTo-Json -Depth 5)
    $path = Join-Path $Repo $row.Stamp
    # A first stamp in a tree that has no test\win32 yet (a fixture repo, a
    # fresh worktree) must not die on the missing directory.
    $parent = Split-Path -Parent $path
    if ($parent -and -not (Test-Path -LiteralPath $parent)) {
        New-Item -ItemType Directory -Force -Path $parent | Out-Null
    }
    # UTF-8 without a BOM, LF endings: *.json is `text eol=lf` in .gitattributes.
    [System.IO.File]::WriteAllText($path, ($json -replace "`r`n", "`n") + "`n",
        (New-Object System.Text.UTF8Encoding($false)))
    return [pscustomobject]@{ Written = $true; Files = @($live.Keys) }
}

# T3839: a row whose harness is on the @input-desktop-exception list (with the
# row's own run arguments, so divider-flicker's synthetic default stays
# blocking and only a -Live row would match) can be cleared only by a person
# running it while the user is away - the loop is forbidden to, and
# acceptance-parallel refuses to start it. Blocking, it would sit owed forever
# and wedge `validate` after every edit to what it covers (translucent-window
# did, and the sweep ran it over the user's screen). So it is ADVISORY by
# construction: reported as `GUARD DUE (advisory)` until that run, never a gate.
# This script is otherwise self-contained, and test\win32\guard-due.ps1 runs a
# spliced copy of it from a bare fixture tree; there the lib is absent and no
# row is promoted (no real harness lives there to promote).
$script:InputDesktopExceptions = @()
$idxLib = Join-Path $PSScriptRoot 'lib\InputDesktopExceptions.ps1'
if (Test-Path -LiteralPath $idxLib) {
    . $idxLib
    $script:InputDesktopExceptions = @(Get-InputDesktopExceptions)
}
foreach ($row in $GuardTable) {
    if ($row.Advisory) { continue }
    if ($script:InputDesktopExceptions.Count -eq 0) { break }
    if (Get-InputDesktopExceptionFor -Script $row.Script -RunArgs ([string]$row.RunArgs) -Exceptions $script:InputDesktopExceptions) {
        $row | Add-Member -NotePropertyName Advisory -NotePropertyValue $true -Force
    }
}

$rows = @($GuardTable)
if ($Guard) {
    $rows = @($GuardTable | Where-Object { $_.Name -eq $Guard })
    if ($rows.Count -eq 0) {
        Write-Host ("ERROR unknown guard '{0}' (known: {1})" -f $Guard, (($GuardTable | ForEach-Object { $_.Name }) -join ', '))
        exit 2
    }
}

switch ($Action) {

    'list' {
        foreach ($row in $rows) {
            "{0}  {1}" -f $row.Name, $row.Script
            foreach ($rel in (Get-CoveredFiles $row)) { "    $rel" }
        }
        exit 0
    }

    'update' {
        # T1039. A stamp says "this harness was run against exactly this code",
        # and it is the half that OUTLIVES the run: a red line scrolls away, a
        # stamp keeps the guard quiet until the files change again. A harness
        # whose body unwound measured nothing past the throw, so it has no
        # business recording anything as proven - and it reaches here anyway,
        # because the stamp block sits between the `finally` and the verdict.
        #
        # `lib\TestScore.ps1` publishes the run's state in the environment and
        # this is a CHILD PROCESS of the harness, so it inherits it: `pending`
        # means armed-and-not-finished. Anything else - `complete`, or unset for
        # a caller that is not a scored run at all (a hand `update`, a script
        # that does not use the shared scorer) - stamps exactly as before.
        if ($env:GHOZTTY_TEST_BODY -eq 'pending') {
            if (-not $IgnoreRunState) {
                "STAMP REFUSED: the calling run has not reached the end of its body (GHOZTTY_TEST_BODY=pending)."
                "  Nothing was stamped, so this guard stays due - which is the correct answer for a run that did not finish."
                exit 3
            }
            "STAMP RUN-STATE IGNORED: -IgnoreRunState was passed over an unfinished run."
        }
        # T2306. A body that finished having scored NOTHING proved nothing
        # either: its stamp block's `failures -eq 0` holds trivially. The
        # harness publishes its pass count (lib\TestScore.ps1's
        # Complete-TestBody); unset means a caller that does not publish one,
        # which stamps as before. The ack is untouched too - the red it excused
        # was never re-measured.
        if ($env:GHOZTTY_TEST_PASSES -match '^\s*-?\d+\s*$' -and [int]$env:GHOZTTY_TEST_PASSES -le 0) {
            if (-not $IgnoreRunState) {
                "STAMP REFUSED: the calling run asserted nothing (GHOZTTY_TEST_PASSES=0)."
                "  Nothing was stamped and no ack was cleared, so this guard stays due - a run that proved nothing is not a green run."
                exit 3
            }
            "STAMP RUN-STATE IGNORED: -IgnoreRunState was passed over a run that asserted nothing."
        }
        $wrote = 0
        foreach ($row in $rows) {
            $r = Write-Stamp $row
            if ($r.Written) {
                "STAMPED {0} ({1} files) -> {2}" -f $row.Name, @($r.Files).Count, $row.Stamp
                $wrote++
            } else {
                "STAMP UNCHANGED {0} ({1} files)" -f $row.Name, @($r.Files).Count
            }
            # T1165: a green run is the end of the red an ack excused, so the
            # ack goes with it - a fixed guard must not carry one into the next
            # time it breaks.
            $ackPath = Get-AckPath $row
            if (Test-Path -LiteralPath $ackPath) {
                Remove-Item -LiteralPath $ackPath -Force
                "ACK CLEARED {0}: a green run replaced it" -f $row.Name
            }
        }
        exit 0
    }

    'ack' {
        # T1165. Hand ONE due guard to the open task that owns its red. Every
        # refusal below is a way an ack could excuse something it should not:
        # a task that cannot resolve it, a guard with nothing to excuse, or a
        # blanket ack across the whole table.
        if (-not $Guard) { "ACK REFUSED: name the one guard (-Guard <name>); an ack never covers the whole table"; exit 2 }
        if (-not $Task) { "ACK REFUSED: name the open task that owns the red (-Task T<id>)"; exit 2 }
        $row = $rows[0]
        $t = Get-TaskInfo $Task
        if ($null -eq $t) { "ACK REFUSED: no task {0} - an ack must name a filed task" -f $Task; exit 2 }
        if (-not $t.Open) { "ACK REFUSED: {0} is closed ({1}) - the ack must name a task that will actually clear the red" -f $Task, $t.Status; exit 2 }
        if ($row.Advisory) { "ACK REFUSED: {0} is advisory and never fails validate - there is nothing to ack" -f $row.Name; exit 3 }
        $st = Get-GuardState $row
        if ($st.Kind -ne 'due') { "ACK REFUSED: {0} is {1}, not due - there is nothing to ack" -f $row.Name, $st.Kind; exit 3 }
        $doc = [ordered]@{
            guard  = $row.Name
            task   = $t.Id
            reason = $(if ($Reason) { $Reason } else { '' })
            at     = (Get-Date).ToString('yyyy-MM-ddTHH:mm:sszzz')
        }
        $path = Get-AckPath $row
        $parent = Split-Path -Parent $path
        if (-not (Test-Path -LiteralPath $parent)) { New-Item -ItemType Directory -Force -Path $parent | Out-Null }
        [System.IO.File]::WriteAllText($path, ((ConvertTo-Json -InputObject $doc) -replace "`r`n", "`n") + "`n",
            (New-Object System.Text.UTF8Encoding($false)))
        "ACKED {0} -> {1} ({2}): {3}" -f $row.Name, $t.Id, $t.Status, $t.Title
        "  validate passes on this guard while {0} stays open; commit {1}" -f $t.Id, ($path.Substring($Repo.TrimEnd('\').Length + 1))
        exit 0
    }

    'unack' {
        if (-not $Guard) { "ACK REFUSED: name the one guard (-Guard <name>)"; exit 2 }
        $path = Get-AckPath $rows[0]
        if (Test-Path -LiteralPath $path) {
            Remove-Item -LiteralPath $path -Force
            "UNACKED {0}" -f $rows[0].Name
        } else {
            "UNACKED {0} (it had no ack)" -f $rows[0].Name
        }
        exit 0
    }

    'stamp-ci' {
        <#
          T1189. Clear a row from the build machine that CAN answer its
          question, for the case this box physically cannot: the MSI compile
          needs wixl, wixl is Linux tooling, and Docker is deliberately kept
          down here.

          The claim it writes is narrow on purpose - "a run of <workflow>'s
          <job> concluded success over a commit whose covered files are byte for
          byte the ones on disk now" - and every part of it is checked:

            * the run's workflow name matches the row's CiEvidence,
            * the run completed with conclusion `success`,
            * the NAMED JOB inside it concluded success (a run can be green with
              the job that matters skipped, which proves nothing),
            * every covered file at that run's commit hashes the same as the
              working tree, through this script's own normalisation.

          Anything short of that stamps nothing and exits 1: an unproved stamp
          is the exact lie the whole mechanism exists to prevent, so there is no
          hatch past the content check.
        #>
        if ($env:GHOZTTY_TEST_BODY -eq 'pending' -and -not $IgnoreRunState) {
            "STAMP REFUSED: the calling run has not reached the end of its body (GHOZTTY_TEST_BODY=pending)."
            exit 3
        }
        if (-not $RunsJsonFile -and $env:GHOZTTY_GUARD_CI_RUNS_JSON) { $RunsJsonFile = $env:GHOZTTY_GUARD_CI_RUNS_JSON }

        $ciRows = @($rows | Where-Object { $null -ne $_.CiEvidence })
        if ($DueOnly) {
            $ciRows = @($ciRows | Where-Object { (Get-GuardState $_).Kind -eq 'due' })
            if ($ciRows.Count -eq 0) { exit 0 }
        }
        if ($ciRows.Count -eq 0) {
            "ERROR no selected guard declares CiEvidence (known: {0})" -f (
                (@($GuardTable | Where-Object { $null -ne $_.CiEvidence } | ForEach-Object { $_.Name })) -join ', ')
            exit 2
        }

        # Same stderr discipline as ci-status.ps1's Invoke-Gh: under PS 5.1 with
        # $ErrorActionPreference = 'Stop' a native command's stderr line becomes
        # a TERMINATING error, so a routine gh warning would kill the run it was
        # only meant to inform.
        function Invoke-Gh([string[]]$argList) {
            $prev = $ErrorActionPreference
            $ErrorActionPreference = 'Continue'
            try {
                # NEVER `| Out-String` here: it wraps at the host's buffer width
                # and a wrap lands INSIDE a sha, which ConvertFrom-Json tolerates
                # (ci-status.ps1 paid half an hour for that one).
                $out = @(& gh @argList 2>&1 | ForEach-Object { $_.ToString() }) -join "`n"
                return @{ Code = $LASTEXITCODE; Out = $out.Trim() }
            } catch {
                return @{ Code = 127; Out = $_.Exception.Message }
            } finally { $ErrorActionPreference = $prev }
        }

        # PS 5.1 hands a JSON array back as ONE object rather than enumerating
        # it; the ForEach-Object is what unrolls it.
        function Expand-Json([string]$text) {
            if (-not $text) { return @() }
            return @($text | ConvertFrom-Json | ForEach-Object { $_ })
        }

        function Get-GitOut([string[]]$argList) {
            $prev = $ErrorActionPreference
            $ErrorActionPreference = 'Continue'
            try {
                $out = & git -C $Repo @argList 2>$null
                if ($LASTEXITCODE -ne 0) { return $null }
                return (@($out) -join "`n").Trim()
            } finally { $ErrorActionPreference = $prev }
        }

        $branch = $Branch
        if (-not $branch) {
            $local = Get-GitOut @('rev-parse', '--abbrev-ref', 'HEAD')
            if ($local -and $local -ne 'HEAD') {
                $branch = Get-GitOut @('for-each-ref', '--format=%(upstream:lstrip=3)', "refs/heads/$local")
            }
            if (-not $branch) { $branch = $local }
        }

        $runs = @()
        if ($RunsJsonFile) {
            if (-not (Test-Path -LiteralPath $RunsJsonFile)) {
                "CI EVIDENCE UNAVAILABLE: runs file not found: {0}" -f $RunsJsonFile
                exit 1
            }
            $runs = @(Expand-Json ([System.IO.File]::ReadAllText($RunsJsonFile, [System.Text.Encoding]::UTF8)))
        }
        else {
            if (-not (Get-Command gh -ErrorAction SilentlyContinue)) {
                "CI EVIDENCE UNAVAILABLE: gh is not installed on this box"
                exit 1
            }
            if (-not $branch -or $branch -eq 'HEAD') {
                "CI EVIDENCE UNAVAILABLE: no branch to enumerate runs for (detached HEAD?)"
                exit 1
            }
            $r = Invoke-Gh @('run', 'list', '--repo', $Nwo, '--branch', $branch, '--limit', '30',
                '--json', 'databaseId,headSha,workflowName,status,conclusion,url,createdAt')
            if ($r.Code -ne 0) {
                $why = (@($r.Out -split "`r?`n") | Where-Object { $_.Trim() } | Select-Object -First 1)
                if (-not $why) { $why = "gh run list exited $($r.Code)" }
                "CI EVIDENCE UNAVAILABLE: {0}" -f $why
                exit 1
            }
            try { $runs = @(Expand-Json $r.Out) }
            catch { "CI EVIDENCE UNAVAILABLE: gh returned output that is not JSON"; exit 1 }
        }

        function Test-JobGreen($run, [string]$jobName) {
            # Offline (the acceptance fixture): the run object carries its own
            # `jobs` array, in the shape `gh run view --json jobs` returns. The
            # rule below is the real one either way; only the transport moves.
            $jobs = $null
            if ($null -ne $run.jobs) { $jobs = @($run.jobs) }
            elseif ($run.databaseId) {
                $jr = Invoke-Gh @('run', 'view', [string]$run.databaseId, '--repo', $Nwo, '--json', 'jobs')
                if ($jr.Code -ne 0) { return @{ Ok = $false; Why = "could not read the run's jobs" } }
                try { $jobs = @(($jr.Out | ConvertFrom-Json).jobs) }
                catch { return @{ Ok = $false; Why = "the run's jobs are not JSON" } }
            }
            if ($null -eq $jobs -or $jobs.Count -eq 0) { return @{ Ok = $false; Why = 'the run lists no jobs' } }
            $mine = @($jobs | Where-Object { [string]$_.name -eq $jobName })
            if ($mine.Count -eq 0) { return @{ Ok = $false; Why = "no job named '$jobName' in that run" } }
            $bad = @($mine | Where-Object { [string]$_.conclusion -ne 'success' })
            if ($bad.Count -gt 0) {
                return @{ Ok = $false; Why = ("job '{0}' concluded {1}" -f $jobName, [string]$bad[0].conclusion) }
            }
            return @{ Ok = $true; Why = '' }
        }

        function Test-ContentMatches($row, [string]$sha) {
            # Every covered file, as that commit had it, hashed through this
            # script's own normalisation. Extracted with Start-Process rather
            # than a PowerShell redirect because a redirect re-encodes the
            # stream and would change the bytes being hashed.
            if ($null -eq (Get-GitOut @('cat-file', '-e', "$sha^{commit}"))) {
                # cat-file -e prints nothing on success, so a null here is
                # ambiguous; ask again in a form that answers.
                if ($null -eq (Get-GitOut @('rev-parse', '--verify', "$sha^{commit}"))) {
                    return @{ Ok = $false; Why = "commit $($sha.Substring(0, [Math]::Min(9, $sha.Length))) is not in this clone (fetch first)" }
                }
            }
            $work = Join-Path ([IO.Path]::GetTempPath()) ("guard-due-ci-" + [guid]::NewGuid().ToString('N').Substring(0, 8))
            New-Item -ItemType Directory -Force -Path $work | Out-Null
            try {
                foreach ($rel in (Get-CoveredFiles $row)) {
                    $blobOut = Join-Path $work 'blob.bin'
                    $errOut = Join-Path $work 'blob.err'
                    $pathInGit = $rel.Replace('\', '/')
                    $proc = Start-Process -FilePath 'git' -PassThru -Wait -NoNewWindow `
                        -ArgumentList @('-C', $Repo, 'show', "${sha}:${pathInGit}") `
                        -RedirectStandardOutput $blobOut -RedirectStandardError $errOut
                    if ($proc.ExitCode -ne 0) {
                        return @{ Ok = $false; Why = "$pathInGit did not exist at that commit" }
                    }
                    if ((Get-NormalizedFileHash $blobOut) -ne (Get-NormalizedHash $rel)) {
                        return @{ Ok = $false; Why = "$pathInGit differs from the version that run built" }
                    }
                }
                return @{ Ok = $true; Why = '' }
            }
            finally { Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue }
        }

        $failed = 0
        foreach ($row in $ciRows) {
            $ev = $row.CiEvidence
            $cands = @($runs | Where-Object {
                    [string]$_.workflowName -eq [string]$ev.Workflow -and
                    [string]$_.status -eq 'completed' -and
                    [string]$_.conclusion -eq 'success'
                })
            if ($cands.Count -eq 0) {
                "CI EVIDENCE NONE {0}: no successful '{1}' run on {2}" -f $row.Name, $ev.Workflow, $branch
                $failed++
                continue
            }
            $stamped = $false
            $reasons = @()
            foreach ($run in $cands) {
                $sha = [string]$run.headSha
                if (-not $sha) { continue }
                $short = $sha.Substring(0, [Math]::Min(9, $sha.Length))
                $jobOk = Test-JobGreen $run ([string]$ev.Job)
                if (-not $jobOk.Ok) { $reasons += ("{0}: {1}" -f $short, $jobOk.Why); continue }
                $contentOk = Test-ContentMatches $row $sha
                if (-not $contentOk.Ok) { $reasons += ("{0}: {1}" -f $short, $contentOk.Why); continue }
                $prov = [ordered]@{
                    source     = 'ci'
                    ciWorkflow = [string]$ev.Workflow
                    ciJob      = [string]$ev.Job
                    ciSha      = $sha
                    ciRun      = [string]$run.url
                }
                $w = Write-Stamp $row $prov
                if ($w.Written) {
                    "STAMPED FROM CI {0} ({1} files) <- {2} {3} at {4}" -f $row.Name, @($w.Files).Count, $ev.Workflow, $ev.Job, $short
                    if ($run.url) { "  run: {0}" -f [string]$run.url }
                    # The path the caller has to commit (the claim does, T1236).
                    "  stamp: {0}" -f $row.Stamp
                } else {
                    "STAMP UNCHANGED {0} (already stamped from this run)" -f $row.Name
                }
                $stamped = $true
                break
            }
            if (-not $stamped) {
                "CI EVIDENCE REJECTED {0}: no successful '{1}' run proves the code on disk" -f $row.Name, $ev.Job
                foreach ($why in @($reasons | Select-Object -First 5)) { "    $why" }
                "  (the covered files must be exactly what that run built; push this code and let CI answer)"
                $failed++
            }
        }
        exit ([int]($failed -gt 0))
    }

    'uncovered' {
        # T996. Always the whole table: a harness is covered if ANY row names
        # it, so -Guard would answer a narrower question than the one asked.
        $rowScripts = @{}
        foreach ($row in $GuardTable) { $rowScripts[([string]$row.Script).ToLowerInvariant()] = $row.Name }

        # Harness-floor members are covered by the `harness-floor` row, whose
        # run executes every one of them. Read from the repo being audited, so
        # a fixture tree answers for itself.
        $floor = @{}
        $floorLib = Join-Path $Repo 'scripts\lib\HarnessFloor.ps1'
        if (Test-Path -LiteralPath $floorLib) {
            . $floorLib
            foreach ($a in @(Get-HarnessFloorAudits)) {
                $floor[('test\win32\' + [string]$a.Name).ToLowerInvariant()] = $true
            }
        }

        $exempt = @{}
        $stale = @()
        # $null in a spliced fixture copy that declares no exemptions.
        foreach ($e in @($UncoveredExempt | Where-Object { $_ })) {
            $key = ([string]$e.Script).ToLowerInvariant()
            if (-not (Test-Path -LiteralPath (Join-Path $Repo $e.Script))) {
                $stale += [pscustomobject]@{ Script = $e.Script; Why = 'no such script' }
            } elseif ($rowScripts.ContainsKey($key)) {
                $stale += [pscustomobject]@{ Script = $e.Script; Why = ("it has a row now ({0})" -f $rowScripts[$key]) }
            } else {
                $exempt[$key] = [string]$e.Why
            }
        }

        $all = @(Get-ChildItem -Path (Join-Path $Repo 'test\win32\*.ps1') -File -ErrorAction SilentlyContinue |
                Sort-Object Name | ForEach-Object { 'test\win32\' + $_.Name })
        $nRow = 0; $nFloor = 0; $nExempt = 0
        $gap = @()
        foreach ($s in $all) {
            $k = $s.ToLowerInvariant()
            if ($rowScripts.ContainsKey($k)) { $nRow++ }
            elseif ($floor.ContainsKey($k)) { $nFloor++ }
            elseif ($exempt.ContainsKey($k)) { $nExempt++ }
            else { $gap += $s }
        }

        # --- the shared libraries (T1015) -----------------------------------
        # Covered by a row only when a row names the file EXPLICITLY: a
        # wildcard is how the static corpus sweeps cover everything, and none
        # of them executes a library (see $LibUncoveredExempt's header).
        $libRows = @{}
        foreach ($row in $GuardTable) {
            foreach ($p in @($row.Covers)) {
                $pp = ([string]$p).Replace('/', '\')
                if ($pp -match '[\*\?]') { continue }
                $pk = $pp.ToLowerInvariant()
                if (-not $libRows.ContainsKey($pk)) { $libRows[$pk] = $row.Name }
            }
        }
        # Covered by the floor when a member script DOT-SOURCES it - the
        # `harness-floor` row runs every member, so the library is executed. A
        # line that merely names the file does not count: several members are
        # static audits whose tables mention libraries they never load
        # (persistence-flag.ps1 names PaneLiveness.ps1 as a pattern to scan for).
        $floorLibs = @{}
        foreach ($m in @($floor.Keys)) {
            $mp = Join-Path $Repo $m
            if (-not (Test-Path -LiteralPath $mp)) { continue }
            $mt = [System.IO.File]::ReadAllText($mp)
            foreach ($lm in [regex]::Matches($mt, '(?im)^[ \t]*\.[ \t]+[^\r\n#]*?lib[\\/]([\w.-]+\.ps1)')) {
                $floorLibs[('test\win32\lib\' + $lm.Groups[1].Value).ToLowerInvariant()] = $true
            }
        }
        $libExempt = @{}
        # Absent in a spliced fixture copy that declares no library exemptions.
        # Read the variable itself, not `Get-Variable -ValueOnly`: that writes
        # the whole array as ONE pipeline object, so two exemptions arrive as a
        # single $e whose .Script is an array.
        $libExemptList = if (Get-Variable -Name LibUncoveredExempt -Scope Script -ErrorAction SilentlyContinue) { $LibUncoveredExempt } else { @() }
        foreach ($e in @($libExemptList | Where-Object { $_ })) {
            $key = ([string]$e.Script).ToLowerInvariant()
            if (-not (Test-Path -LiteralPath (Join-Path $Repo $e.Script))) {
                $stale += [pscustomobject]@{ Script = $e.Script; Why = 'no such library'; Table = 'LibUncoveredExempt' }
            } elseif ($libRows.ContainsKey($key)) {
                $stale += [pscustomobject]@{ Script = $e.Script; Why = ("it has a row now ({0})" -f $libRows[$key]); Table = 'LibUncoveredExempt' }
            } else {
                $libExempt[$key] = [string]$e.Why
            }
        }
        $libs = @(Get-ChildItem -Path (Join-Path $Repo 'test\win32\lib\*.ps1') -File -ErrorAction SilentlyContinue |
                Sort-Object Name | ForEach-Object { 'test\win32\lib\' + $_.Name })
        $lRow = 0; $lFloor = 0; $lExempt = 0
        $libGap = @()
        foreach ($s in $libs) {
            $k = $s.ToLowerInvariant()
            if ($libRows.ContainsKey($k)) { $lRow++ }
            elseif ($floorLibs.ContainsKey($k)) { $lFloor++ }
            elseif ($libExempt.ContainsKey($k)) { $lExempt++ }
            else { $libGap += $s }
        }

        if ($Json) {
            ConvertTo-Json -Depth 4 -InputObject ([ordered]@{
                    total = $all.Count; row = $nRow; floor = $nFloor; exempt = $nExempt
                    uncovered = @($gap); stale = @($stale)
                    libs = [ordered]@{
                        total = $libs.Count; row = $lRow; floor = $lFloor; exempt = $lExempt
                        uncovered = @($libGap)
                    }
                })
        } else {
            "GUARD COVERAGE {0} of {1} harnesses have no row ({2} by row, {3} by harness-floor, {4} exempt)" -f `
                $gap.Count, $all.Count, $nRow, $nFloor, $nExempt
            "LIB COVERAGE {0} of {1} shared test libraries have no behavioral row ({2} by row, {3} by harness-floor, {4} exempt)" -f `
                $libGap.Count, $libs.Count, $lRow, $lFloor, $lExempt
            foreach ($s in $gap) { "  uncovered {0}" -f $s }
            foreach ($s in $libGap) { "  uncovered-lib {0}" -f $s }
            foreach ($s in $stale) {
                $tbl = if ($s.PSObject.Properties['Table']) { $s.Table } else { 'UncoveredExempt' }
                "  EXEMPT STALE {0}: {1} - drop it from `${2} in scripts\guard-due.ps1" -f $s.Script, $s.Why, $tbl
            }
            if ($gap.Count -gt 0) {
                "  remedy: give the harness a row (and an ``update -Guard <name>`` tail), or add it to `$UncoveredExempt with the reason it needs none"
            }
            if ($libGap.Count -gt 0) {
                "  remedy: name the library explicitly in the Covers of a row whose harness runs it, or add it to `$LibUncoveredExempt with the reason it needs none"
            }
        }
        exit ([int](($gap.Count + $libGap.Count + $stale.Count) -gt 0))
    }

    'check' {
        $states = @(foreach ($row in $rows) {
                $st = Get-GuardState $row
                # The VERIFIED pointer (T938): the task id only while that task
                # is still open, '' otherwise - so -Json readers get the same
                # answer the text report prints.
                $kb = if ($st.Kind -eq 'due') { Get-KnownBlocker $row } else { $null }
                $st | Add-Member -NotePropertyName KnownBlockedBy -NotePropertyValue $(if ($kb) { $kb.Id } else { '' })
                $st | Add-Member -NotePropertyName KnownBlockedStatus -NotePropertyValue $(if ($kb) { $kb.Status } else { '' })
                $st | Add-Member -NotePropertyName KnownBlockedTitle -NotePropertyValue $(if ($kb) { $kb.Title } else { '' })
                # T1165: an ack is only read for a row that would otherwise
                # count - a current row needs none, and an advisory row never
                # fails anything. AckedBy is set only while the task is OPEN;
                # AckExpired names the task of an ack that no longer holds.
                $ackBy = ''; $ackStatus = ''; $ackTitle = ''; $ackExpired = ''; $ackExpiredStatus = ''
                if ($st.Kind -eq 'due' -and -not $st.Advisory) {
                    $ack = Read-Ack $row
                    if ($null -ne $ack) {
                        $at = Get-TaskInfo ([string]$ack.task)
                        if ($null -ne $at -and $at.Open) {
                            $ackBy = $at.Id; $ackStatus = $at.Status; $ackTitle = $at.Title
                        } else {
                            $ackExpired = [string]$ack.task
                            $ackExpiredStatus = if ($null -eq $at) { 'no such task' } else { $at.Status }
                        }
                    }
                }
                $st | Add-Member -NotePropertyName AckedBy -NotePropertyValue $ackBy
                $st | Add-Member -NotePropertyName AckedStatus -NotePropertyValue $ackStatus
                $st | Add-Member -NotePropertyName AckedTitle -NotePropertyValue $ackTitle
                $st | Add-Member -NotePropertyName AckExpired -NotePropertyValue $ackExpired
                $st | Add-Member -NotePropertyName AckExpiredStatus -NotePropertyValue $ackExpiredStatus
                $st
            })
        # The table's own integrity, before its verdicts (T1227): a row whose
        # coverage names a path that cannot match is reporting on less code than
        # it says it does, and every CURRENT line it prints afterwards is worth
        # correspondingly less.
        $faults = @(Get-TableFaults $rows)
        if ($Json) {
            # An array, always - a single-row table must not collapse to an object.
            ConvertTo-Json -Depth 6 -InputObject @($states)
            # The faults go to the error stream so the object stream stays valid
            # JSON for whoever parses it, and still reach a caller that merges
            # the two (2>&1, which is how the acceptance harness reads it).
            foreach ($line in (Write-TableFaults $faults)) { [Console]::Error.WriteLine($line) }
            # A row acked to an open task (T1165) is reported but does not
            # count - the same rule the text report below applies.
            exit ([int]((@($states | Where-Object { $_.Kind -eq 'due' -and -not $_.AckedBy }).Count + $faults.Count) -gt 0))
        }
        Write-TableFaults $faults
        $due = $faults.Count
        foreach ($s in $states) {
            if ($s.Kind -eq 'n/a') {
                "GUARD N/A {0}: nothing in this tree matches its coverage" -f $s.Name
                continue
            }
            if ($s.Kind -eq 'current') {
                $stampedAt = if ($s.StampedAt) { $s.StampedAt.Substring(0, [Math]::Min(10, $s.StampedAt.Length)) } else { '?' }
                # A stamp CI wrote says so, because "proved on the build machine"
                # and "proved here" are different sentences and the reader of a
                # green line is entitled to know which one they are reading.
                if ($s.StampedSource -eq 'ci') {
                    "GUARD CURRENT {0} ({1} files, stamped {2} from CI run {3})" -f $s.Name, @($s.Files).Count, $stampedAt, $s.StampedCiUrl
                    continue
                }
                # `from <sha>` is where the stamp was taken, not what it holds -
                # a green run over uncommitted work stamps the tree it saw, and
                # the sha it names predates that content (T1164). Say so, so the
                # line cannot be read as the gate having missed a change.
                $wip = @($s.StampedUncommitted).Count
                "GUARD CURRENT {0} ({1} files, stamped {2}{3}{4})" -f $s.Name, @($s.Files).Count, $stampedAt,
                    $(if ($s.StampedCommit) { " from $($s.StampedCommit)" } else { '' }),
                    $(if ($wip -gt 0) { " +$wip uncommitted" } else { '' })
                # T2790: an excuse is never silent - name every file whose bytes
                # moved outside the row's declared scope.
                foreach ($rel in @($s.OutsideScope | Where-Object { $_ })) {
                    "      outside scope  {0}" -f $rel
                }
                continue
            }
            # An advisory row (T1189) is reported in the same breath as every
            # other and counted against nothing: its subject is a question this
            # box cannot answer, and its enforcement lives elsewhere. The word
            # is in the line so a reader can never mistake one for a gate that
            # let something through.
            # T1165: a row acked to an OPEN task reads GUARD ACKED, not GUARD
            # DUE, and does not count - "it is red and owned" is a different
            # sentence from "nobody ran it", and only the second fails the gate.
            $head = 'GUARD DUE'
            if ($s.AckedBy) { $head = 'GUARD ACKED'; $tag = " ($($s.AckedBy))" }
            elseif ($s.Advisory) { $tag = ' (advisory)' }
            else { $due++; $tag = '' }
            if ($s.Reason -eq 'no-stamp') {
                "{0}{1} {2}: no stamp - {3} has never recorded a green run over this code" -f $head, $tag, $s.Name, $s.Script
            } else {
                "{0}{1} {2}: {3} has not been run since these changed:" -f $head, $tag, $s.Name, $s.Script
                foreach ($f in $s.Findings) { "    {0,-8} {1}" -f $f.Kind, $f.Path }
            }
            if ($s.AckedBy) {
                "  owned by {0} ({1}): {2}" -f $s.AckedBy, $s.AckedStatus, $s.AckedTitle
                "    acked - validate passes on this guard while {0} stays open; every other guard is still enforced" -f $s.AckedBy
            }
            if ($s.AckExpired) {
                "  ACK EXPIRED: this guard was acked to {0}, which is {1} - an ack must not outlive its reason" -f $s.AckExpired, $s.AckExpiredStatus
                "    run the harness, or re-ack it to the open task that owns the red: parity-tasks.ps1 guard-ack <Tid> -Guard {0}" -f $s.Name
            }
            # RunArgs is how a row says "this harness needs more than its bare
            # name to clear ME" - the packaging row wants -RequireDocker, which
            # turns the Docker skips into failures so a run that cannot clear it
            # says so instead of reporting ALL PASS and leaving it due.
            # T1996: outside the literal checkout (lane B) a bare run takes the
            # script's D:\git\ghoztty defaults - lane A's build - and
            # lib\CheckoutGuard.ps1 refuses it, so name the runner, which
            # re-roots them. A row with RunArgs keeps the bare form: the runner's
            # -Scripts carries no per-script arguments.
            if (-not $s.RunArgs -and -not [string]::Equals(
                    [IO.Path]::GetFullPath($Repo).TrimEnd('\'), 'D:\git\ghoztty', [StringComparison]::OrdinalIgnoreCase)) {
                "  run: powershell -NoProfile -File scripts\acceptance-parallel.ps1 run -Scripts {0}" -f (Split-Path -Leaf $s.Script)
            } else {
                "  run: powershell -NoProfile -File {0}{1}" -f $s.Script,
                    $(if ($s.RunArgs) { " $($s.RunArgs)" } else { '' })
            }
            # The second remedy, for a row whose evidence CI can produce and this
            # box cannot: name it, or the only route a reader knows about is the
            # one that does not work here.
            if ($s.CiGuard) {
                "  or, once the build machine has gone green over this exact code: powershell -NoProfile -File scripts\guard-due.ps1 stamp-ci -Guard {0}" -f $s.Name
            }
            # T938: a condition already tracked says so in the same breath, or
            # every turn that meets it files it again (T898 collected twelve
            # duplicates that way). The guard stays honestly due - same line,
            # same exit code - only the re-filing reflex is answered.
            if ($s.KnownBlockedBy) {
                "  known-blocked by {0} ({1}): {2}" -f $s.KnownBlockedBy, $s.KnownBlockedStatus, $s.KnownBlockedTitle
                "    already tracked - do not file a new task for this; run it anyway if you can"
            }
        }
        exit ([int]($due -gt 0))
    }
}
