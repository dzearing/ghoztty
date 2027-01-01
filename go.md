# go.md — on-box (Windows) session entry point

You are the on-box Windows session for the Windows parity effort.

> **NEVER PULL FOCUS FROM THE USER** (user, 2026-10-10, after windows popped
> over a fullscreen game on 2026-09-27). Run acceptance scripts on the test
> desktop only. Do not run any `@input-desktop-exception` script
> (`test/win32/lib/TestDesktop.ps1` header). Do not run anything else that
> opens a window on the user's desktop and focuses it. If a task's validation needs one of
> those, record it as NOT RUN (the user is present) and move on. Never fake
> it. Do not resume the soak daemon until T1795 is done.
>
> **The one exception is D104's night window** (user, 2026-11-26: "after 12 am
> and before 4am"; T3952). Between 00:00 and 04:00 local, in lane `a` only, with
> the user absent and the display lit, a turn MAY run an
> `@input-desktop-exception` script (`frame-lab -Live`, `divider-ghost -Live`,
> `chainfold -Live`, `translucent-window`, a WGC capture). The gate is one
> command, asked before EACH such script, never once per turn:
>
> ```
> powershell -NoProfile -File scripts\night-window.ps1 check
> ```
>
> Exit 0 (`NIGHT WINDOW OPEN`) = run it; exit 3 (`NIGHT WINDOW CLOSED`, with
> the reason) = do not. At night the monitor is asleep, so `check` (and
> `next -Claim`) WAKES it when the user is away (T4204: a one-pixel pointer
> nudge, logged as the loop's own input) and holds it lit on a 30-minute lease
> that each open check renews and that never outlives 04:00. After the
> night's last live script, run `night-window.ps1 release`. A locked
> session is never woken or unlocked; it reads `locked`. A task whose only step left is such a run is parked
> `blocked(night window: <the live step>)` - never `skipped(needs-user)` - and
> `next -Claim` hands it back while the window is open (`night-window.ps1
> parked` lists them). If the window closes mid-task, commit what ran and
> re-park on what is left. The sweeps (`acceptance-parallel due`) still never
> start one; only the turn that holds the night card does.
>
> Every verdict judged inside the hours is recorded (T4178) in
> `temp\night-window.jsonl`: `night-window.ps1 night` says what last night did
> (opened and for how long, or why it never did), and `go-loop-health.ps1`
> carries it as `night=`, degrading only when cards were parked and the window
> never opened for a reason other than the user being at the box.

## THE TURN (user, 2026-07-28 — this is the whole job, every time)

> pick up a task, build it, test it, make sure it's right, assess if more
> tasks need to be done, update the task doc with status and new tasks, then
> `/reset-context` to start over

Concretely, in order, with no stops in between:

0. **Claim the loop** (T139) — one command, before anything else:

   ```
   powershell -NoProfile -File scripts\go-loop-exec.ps1 claim
   ```

   - Exit **0** (`PRIMARY …`): you are the execution window. Carry on.
   - Exit **3** (`STAND-DOWN …`): another session already holds the loop.
     This window has been unmarked and closed; **stop, do not pick a task.**
   - Exit **4** (`STOPPED by request …`): the user asked the queue to drain
     (`go-loop-exec.ps1 stop`). **Stop, do not pick a task, and do not
     `/reset-context`** — perpetuating the loop is the one thing that defeats
     the request. Report what the last turn finished and that the loop is
     parked; the window has already unmarked itself and given up the lock. This
     is not a failure: it is quiet on purpose, and nothing needs diagnosing.
     Only the user resumes it, with
     `powershell -NoProfile -File scripts\go-loop-exec.ps1 resume` — which since
     T1478 **restarts the parked session** as well as clearing the flag, and is
     judged on the loop reaching `held`. Clearing the flag alone used to say
     "claim will take the loop again on the next turn", a future that cannot
     arrive: the parked session is idle at its composer and nothing re-triggers
     it. A resume that does not bring the loop back now exits 5 and says
     `RESUME INCOMPLETE` with the remedy, instead of the 2026-09-09 exit 0 over
     a loop that stayed down for seven minutes.
   - What it does: takes the lock (`scripts\go-loop-lock.ps1`), pins this
     window's title to `[go-loop] …` so the execution window is identifiable
     on sight and in `+list --json`, then resolves duplicates **without
     asking anyone** — it messages the other window's session to say it is a
     duplicate, closes it, and continues.
   - **Only `[go-loop]`-marked windows are ever touched.** A second Claude
     window that is filing tasks, auditing, or reviewing is unmarked, so it is
     never a rival and never gets closed. That is the normal case on this box.
   - **It also reports STRANDED WORK** (T847): anything dirty in the tree at
     claim time is a dead turn's work, since this turn has not touched a file
     yet — the CLAUDE.md split sat uncommitted for two days because nothing at
     any boundary was obliged to notice. The claim snapshots those paths, and
     step 6's `validate` FAILS while they stay dirty: fold them into their own
     commit, revert them, or file a task for them and run
     `parity-tasks.ps1 ack-stranded <Tid>` (the ack holds while that task is
     open, so the gate cannot wedge the loop). Never sweep them silently into
     your task's commit, and never keep working past the report as if the tree
     were clean.
   - **It also reports the CI VERDICT** (T1219): every push this loop makes
     starts a build, and until this line nothing in the turn ever read the
     answer — fork-ci sat red for ten hours on 2026-08-31 with the exact
     failure that later killed the win-v1.36.0 release run. The claim names
     what the build machine concluded about the commit this branch is sitting
     on (`CI RED` names the workflow, the failing job and the run url), and
     step 6's `validate` FAILS on a red one. An **in-progress run is not a
     failure** — this turn's own push is still building at that point — and
     neither is `CI UNKNOWN` (no run yet, no `gh`, no network). The
     `-NoCiCheck` hatch is for a run that is red for a reason that is not this
     turn's, and it prints that it was used. Ask directly with
     `scripts\ci-status.ps1 check`; acceptance is section E of
     `test\win32\gate-negatives.ps1`.
   - **It also says whether a CRASH INTAKE is due** (T4106): crash reports
     from users' machines reach the collector grouped into issues, and
     `CRASH INTAKE DUE` (hourly) means read them before step 1:

     ```
     powershell -NoProfile -File scripts\crash-intake.ps1 run
     ```

     It files one P0 card per new Windows crash issue (the key
     `crash-issue: sentry:<id>` is on the card, so it never files twice),
     notes an open card whose count grew, and **reopens a closed card at P0**
     when its crash recurs on a release that carries the fix. Commit
     `docs/design/windows-parity-crash-intake.json` with the cards it touched
     through the guard. `CRASH INTAKE UNKNOWN` (exit 1) means the collector
     could not be read and nothing changed. `CRASH INTAKE SKIP` names what is
     missing. Today's collector is the relay, which has a read side since
     T4143 (`relay/crash_read.go`); the line stays SKIP until the box has
     `GHOZTTY_CRASH_RELAY_URL` and the relay's `CRASH_READ_KEY`
     (`crash-intake.ps1 set-token -Source relay`), which needs the deployed
     relay to carry that key (`relay/README.md`, Crash-report collector).
     Relay cards are keyed `relay:<signature hash>`. Acceptance:
     `test\win32\crash-intake.ps1`.
   - **It also checks the stall catch can still READ a composer** (T1320):
     it reads this turn's own Claude Code pane - the one live composer every
     turn is guaranteed to have - and prints `composer recognised`, or
     `COMPOSER UNRECOGNISED` with the lines it saw when a Claude Code update
     has moved the marker. That line is never a refusal; it means teach
     `scripts\go-loop-pane-probe.ps1` the new shape, because until then an
     unsent `/rc` reads as an empty composer and only the 180m backstop fires.
   - **It also AUDITS the install locations** (T727): `DELIVER AUDIT ...` says
     what is sitting in the Desktop portable, the share and the published zip
     RIGHT NOW — every check `deliver-windows-build.ps1` makes, run read-only
     and once a day, because until now all of them only ran as part of a
     *delivery* and the 2026-08-10 debug-build-in-both-portables state went
     unnoticed for seventeen hours. It reports and never refuses: what it names
     is fixed by a delivery - since T1221 that is `deliver-windows-build.ps1
     -FromRelease latest` from lane A, because those places take published
     releases only and the audit fails on an unpublished build. Ask it directly with
     `scripts\deliver-windows-build.ps1 -VerifyOnly` (nothing is written, ever),
     and `deliver=` on `scripts\go-loop-health.ps1` carries the same verdict for
     a reader that is not a turn. Acceptance: section G of
     `test\win32\deliver-windows-build.ps1`.
   - **It also reports a BOOT OUTAGE** (T829): after a restart with nobody at
     the keyboard, no process of ours can run at all — Windows creates no
     session, so both the Run entry and the supervisor's scheduled task are
     skipped, and one such reboot cost 25 hours. Nothing can send a signal
     *during* that window, so the claim sends it on the way back: it measures
     power-on against the moment a desktop actually existed and prints the gap
     once per reboot. A quiet claim means the box signed itself back in. The
     block names the one-time Windows sign-in setting that closes it — that
     link is the user's to flip and nothing here will do it for them. Full
     audit: `scripts\go-loop-boot.ps1 check`; `install` re-registers the revive
     task with its AT LOGON trigger and without the battery gate and 72-hour
     limit that Task Scheduler defaults to.
   - The arbiter is the lock, not a negotiation: whoever holds it is primary,
     which is symmetric and cannot deadlock. Ownership is keyed on the
     **pane**, so a relaunched claude in the same pane is the same slot (the
     upgrade script does exactly that). A lock whose owner died — or whose
     heartbeat is older than 30 min — is taken over automatically, so a crash
     never wedges the loop.
   - `scripts\go-loop-exec.ps1 list` shows every window and which are marked.
   - **Each loop LANE has its own of all of this** (T1984). A second loop runs
     in its own worktree (`D:\git\ghoztty-b` is lane `b`; the main worktree is
     lane `a`; `scripts\lib\LoopLane.ps1` decides). The lock, stop flag and
     watchdog state already lived under each worktree's `temp\`; the marker
     (`[go-loop b]`), the watchdog's mutex, Run entry, revive task, log, shim and
     re-entry window (`main-b`) are lane-qualified too, and lane `a` keeps every
     historical name. So a lane's claim never closes the other lane's window,
     `stop` stops one lane only, and `go-loop-health.ps1` (`lanes=`) and the
     dashboard's loop card show every lane and the task each has claimed.
     **Lane `a` alone publishes and delivers**: in any other lane step 6.5's
     `daily-publish.ps1` is a `LANE REFUSED` SKIP (exit 0, so the turn goes on;
     `-Request` and `-Status` stay open, and lane `a` ships what lane `b`
     pushed), and the tag, upgrade, launch and deliver scripts refuse outright.
     Acceptance: `test\win32\loop-lanes.ps1`. Both lanes append to the session
     log as usual: it is under `merge=union` (T957), so a `pull --rebase` keeps
     both lanes' entries without a conflict (T1985; section F of
     `test\win32\ledger-dupes.ps1`).
   - **Lane B is running as of 2026-10-16** (T1986). What it is and how to
     drive it:
     - The tree is `D:\git\ghoztty-b`, on a local branch `lane-b` that TRACKS
       `origin/users/dzearing/windows-amd64` (git will not check one branch
       out in two worktrees). Its turn is this file, word for word; the commit
       guard pushes `HEAD:users/dzearing/windows-amd64` by name, so its
       commits land on the shared trunk exactly like lane A's (W28c-f of
       `test\win32\go-loop-guard.ps1`). Every turn's `git pull --rebase` picks
       up the other lane's pushes.
     - Its window is `main-b`, titled `[go-loop b]`; its supervisor is
       `GhozttyGoLoopWatchdog-b` (Run entry + revive task), installed by
       `D:\git\ghoztty-b\scripts\go-loop-watchdog.ps1 -Install`.
     - Stop or resume one lane by running `go-loop-exec.ps1 stop|resume` from
       THAT lane's tree; the other lane is untouched.
     - Bring it up from scratch: `git worktree add --track -b lane-b
       D:\git\ghoztty-b origin/users/dzearing/windows-amd64`, then the
       `-Install` above, then `go-loop-watchdog.ps1 -Once -Force -RearmMinutes 0
       -WaitForHeldSeconds 540` from the same tree (it opens the window in
       the background, so it never takes the user's focus).
   - **Lane L is the Linux/WSL port** (user, 2026-11-21). Same shape as lane
     B: tree `D:\git\ghoztty-l` on a local branch `lane-l` tracking the trunk,
     window `main-l` titled `[go-loop l]`, supervisor
     `GhozttyGoLoopWatchdog-l`. `Get-LoopLaneSeat` makes its `next` hand out
     **only `seat: linux` and `any` tasks**. In lane L, read this file with
     these overrides:
     - Read `docs/design/linux-port.md` before picking a task.
     - Every Linux build, test or launch goes through
       `scripts\linux\wsl-run.ps1` (T3329) and nothing else. Until T3329 is
       done, it is the only task the lane may take. Never edit
       `%USERPROFILE%\.wslconfig`; it belongs to the user.
     - The floor for a Linux-only change (`src/apprt/gtk/`, `scripts/linux/`,
       `test/linux/`) is the Linux floor the lane builds (T3331), run in WSL.
       A change that touches shared code (`src/` outside `apprt/gtk`) ALSO
       runs the Windows floor, because both Windows lanes build that same
       code.
     - Follow-up work found in lane L is filed with `-Seat linux`.
     - **The Linux seat's main intake** (T3342), before step 1, every turn:
       `powershell -NoProfile -File scripts\parity-sweep.ps1 -Seat linux`.
       It lists the Mac commits since the Linux watermark
       (`docs/design/windows-parity-linux-intake.json`, baseline `9c0e90622`)
       that no `seat: linux`/`any` task cites - a Windows task citing one
       does not count. Exit 0 with commits evaluated: run it again with
       `-Record`. Exit 1: file a `-Seat linux` task per coherent change, citing
       the shas; cite an AppKit-only commit that owes Linux nothing in
       `-Note`; then `-Record -Note "<filed ids; no-parity-owed shas>"`, which
       refuses over a hole or a gap. Commit the watermark with the tasks.

0.5. **Daily digest** (user, 2026-08-05) — before picking a task, check
   `docs/design/windows-parity-digests/<today>.md` (local date). If it is
   **5am or later** and today's file does not exist, write it now; then carry
   on with the turn. Rules:

   - **Ask first whether the morning block is THIS lane's job** (T2115) —
     steps 0.5-0.7 are one block a day with one owner:

     ```
     powershell -NoProfile -File scripts\morning-owner.ps1
     ```

     Exit **0** (`MORNING OWNER ...`): write it. Exit **3** (`LANE REFUSED
     ...`): lane a is running the loop and owns it — skip steps 0.5-0.7 and go
     to step 1. Lane a always owns it; another lane takes it only while lane a
     is stopped, free or stale. On 2026-10-21 both lanes wrote the whole block
     and lane A's 40 minutes were thrown away at push-rebase. Acceptance:
     section F of `test\win32\loop-lanes.ps1`.
   - **The check that says whether you owe one** (T1223) is the `digest=`
     field on `scripts\go-loop-health.ps1`: `present`, `missing` (past 05:00,
     the loop turned today, no file — and the run reads DEGRADED), or
     `not-due`. It never writes one, because a generated digest would turn the
     light green and destroy the only thing the light measures. Before this
     the step had no enforcement at all: the 2026-09-01 miss surfaced because
     the user asked for it, and 08-24 → 08-29 surfaced never. **Since T1262
     step 0's claim asks the same question for you**: `DIGEST OWED: <path>`
     means this turn owes today's file and writes it before step 1; a lane
     that does not own the morning block is told so instead. Same answer as
     `digest=` (one function, `scripts\lib\DigestState.ps1`); demonstrated in
     section C of `test\win32\gate-negatives.ps1`.
   - **One file per day, today only — never backfill.** If the loop was down
     for three days, the next turn writes today's digest and nobody writes the
     missing two: a digest is a morning read, not a ledger, and a backfilled
     reflection is fiction.
   - It renders in the dashboard's **Daily digest** view (markdown: headings,
     lists, bold, links). Frontmatter: just `date: "YYYY-MM-DD"`. The view
     renders its own day/date header, so the body starts at the categories.
   - **The body has two CATEGORIES, each an H2, rendered as tabs** (user,
     2026-08-06): `## Commentary` (this step writes it) and `## Task triage`
     (step 0.6 writes it). Subsections inside a category are H3s.
   - **Audience: the user, over coffee.** Plain language, no task-id soup —
     name a task id only when they might click it. `## Commentary` covers:
     - **Yesterday** — what actually landed (from the log and the tracker's
       activity), and what it means for the end goal, not a commit list.
       **Name what SHIPPED**, not only what landed (T1220): the release the
       end-of-day publish created, and whether it carries the work described
       here — read it from `%LOCALAPPDATA%\ghoztty\daily-publish` (date, tag,
       commit, outcome) or `gh release list --repo dzearing/ghoztty`. If nothing
       was published, say so and why (a skip names its reason in
       `%TEMP%\ghoztty-daily-publish.log`), because the morning question this
       tab answers is "is what I am running the work I read about yesterday?".

       **And name what is STRANDED** (T1294): the commits that landed after that
       release and are therefore on nobody's machine. One command answers both
       halves —

       ```
       powershell -NoProfile -File scripts\daily-publish.ps1 -Status
       ```

       — and a stranded list holding a fix somebody is waiting on is exactly what
       this tab exists to surface. The remedy is a request, per step 6.5.

       **And name the hours the loop was BLOCKED** (T1488). The log and the
       tracker are silent while a usage limit or an expired login holds the
       loop, so a blocked day reads exactly like a slow one unless you ask:

       ```
       powershell -NoProfile -File scripts\loop-blocked-time.ps1 -Format markdown
       ```

       (yesterday by default, every lane, read from the watchdog logs). On
       `LOOP BLOCKED` - some lane blocked for an hour or more - paste its
       sentence into **Yesterday**: how long, what share of the day, why, and
       that the thin output is the block and not the work. `LOOP UNKNOWN` (no
       watchdog log for the day) is said as unknown, never as "not blocked".
       Drop `-Format` for the per-lane spans.

       **And name what the NIGHT WINDOW did** (T4178) when anything is
       parked for it - one line, pasted into **Yesterday**:

       ```
       powershell -NoProfile -File scripts\night-window.ps1 night -Format markdown
       ```

       OPEN (how long, how many live runs), NEVER OPENED (and the usual why:
       the user present, the display off, too late), or NO CHECKS. A night the
       films waited through is a day the P0s behind them did not move, and
       until this it left no trace at all.

       **And name any `MANUAL CHECK OWED` line it prints** (T1451) under
       **Decisions**, in one plain sentence: a check only a person can run
       (today, the IME checklist, which needs a Microsoft IME this box does not
       have) has no recorded pass for the release line the user is running.
       It never blocks a publish, so the digest is the only place it gets
       asked for. `scripts\manual-check.ps1` records a run.

       **And name a `BACKUP PILE` line** (T2178) under **Decisions** the same
       way, with the command it carries: step 0's claim repeats it under
       `DELIVER AUDIT` whenever the `.bak-*` generations beside the Desktop
       portable and the share pass 1 GB (6.1 GB on 2026-11-24). Deleting them
       is the user's call, so the loop never runs that command itself; the
       digest is how the offer reaches them.
     - **Open pull requests** (T1059) — paste the block this prints, verbatim,
       as an H3 inside `## Commentary`:

       ```
       powershell -NoProfile -File scripts\pr-health.ps1 -Format markdown
       ```

       It reads every open PR on the fork from GitHub (checks, review, merge
       state) and puts the ones that need a turn first — red checks, no checks,
       a conflict, changes requested, or no activity for three days. "None
       open" is the normal state until the cutover; "unknown" means GitHub could
       not be asked and is never to be rewritten as a green. A PR it says needs
       a turn is inherited work the same way step 6.9's `list` is.
     - **Today's focus** — what the queue says comes next and why that is the
       right next thing.
     - **Reflection** — a genuine step back: how the work has been going,
       common themes across recent tasks and decisions, what keeps recurring.
       Are tools missing? Skills missing? Is the UX clean? Which gaps still
       stand between here and the **cutover to `main`**? Think out of the
       box; propose process changes, not just code changes.
     - **Decisions** — anything filed for the user's call, and any directives
       from recently resolved ones that should steer the day.
   - Write it from evidence (the log, `git log` since yesterday 5am, the
     dashboard payload, resolved decisions), not from memory of the session.

0.6. **Daily triage** (user, 2026-08-06; option A of the convergence
   decision) — runs whenever step 0.5 wrote a new digest, immediately after
   it. Purpose: the backlog CONVERGES only if intake is controlled and the
   completion number has a fixed denominator. Mechanics:

   - **Milestone cutline.** `milestone: "M1"` in a task's frontmatter marks
     it part of the current convergence target; the dashboard's number is
     M1-closed / M1-total, never done/all-time. **New tasks default OUT of
     M1** — promotion is a deliberate triage act, with the same bar as a P0/
     P1 call: user-facing, or blocking a user-facing task, or blocking the
     cutover goal (this branch -> `main`). Never remove a task from M1 to make
     the number move —
     scope-cuts are `skipped(reason)`, visible as closures, not silent
     demotions.
   - **Sweep new-since-yesterday tasks** (git: task files added since the
     last triage): confirm each has a sane `priority:` + `triage-reason:`,
     wire `deps:` both ways (a follow-up depends on its parent; a split's
     children carry the parent's deps), and make the M1 in/out call.
   - **Dependency hygiene, whole backlog**: deps naming a missing id, deps
     already satisfied (parent done/skipped), and cycles. `order:` is
     re-derived where it contradicts deps — a dependent never sorts before
     what it waits on. (Do not hand-renumber the world; fix contradictions.)
   - **Staleness sweep**: open todos untouched for 30+ days, or whose
     subject a later task/fix superseded, become PROPOSED closes — listed in
     the triage summary with a one-line reason each. A proposal the user has
     not vetoed by the NEXT day's triage is closed as `skipped(stale: …)`.
     Never close a P0/P1 by staleness alone.
   - **Already-fixed sweep** (T404): run
     `scripts\parity-tasks.ps1 stale-scan -Top 20` and check the `named=` rows —
     open todos a LATER commit named by id, which is the shape of a card
     something else already fixed in passing. Verify before closing; the report
     is a prompt, not a verdict. Anything closed this way names the commit that
     actually fixed it and lands the validation the card was owed.
     The same report opens with a `VERIFY:` block (T1560): every open card
     carrying its own `verify:` check is run, and an `ALREADY SATISFIED:` row
     is the one verdict in it - that card's definition of done passes now,
     whoever fixed it. Close those first, with the commit that fixed them.
     And when a card you file or triage is done the moment ONE fast read-only
     command comes back clean, give it that command
     (`new -Verify "<command>"`, or a `verify:` line), so it can prove itself.
   - **Rotted-evidence sweep** (T1474): run
     `scripts\parity-tasks.ps1 rot-scan` — open cards whose quoted `path:line`
     moved or changed since they quoted it, or whose count ("the only
     remaining", "roughly twenty sites") is over a directory that has changed
     since. A card still real but mis-sized gets its Summary re-measured by
     hand (a P0/P1 first); the scan never edits a card. `next` prints the same
     `ROT:` lines for the card it hands out, so a turn re-measures before it
     plans the job's size.
   - **Duplicate sweep** (T1454): run
     `scripts\parity-tasks.ps1 similar -All -Top 10` — every open task scored
     against every other, duplicate clusters biggest first. `new` only warns
     at filing time; this is how the duplicates already in the queue get
     worked down. Where two members ARE one defect, fold the newer card's new
     facts into the older with `note` and close the newer as
     `skipped(duplicate of <older>)` — moving any guard-ack it owns first.
     Split children look alike on purpose; leave them.
   - **Guard coverage** (T996): run
     `scripts\guard-due.ps1 uncovered` and put its `GUARD COVERAGE <n> of
     <total>` number in `## Task triage`, with the delta since yesterday. It
     lists every acceptance harness that no guard-due row covers, so editing
     the code it scores obliges nobody to re-run it. A rising number means new
     harnesses are landing without rows; an `EXEMPT STALE` line is fixed the
     same day. The number is worked down by adding rows, never by exempting a
     harness because nobody wrote its row. The `LIB COVERAGE` line below it
     (T1015) asks the same of the shared libraries in `test\win32\lib\`; it
     reached 0 on 2026-09-27, so any non-zero there is a new library that
     landed without a row that runs it.
   - **Main intake** (user, 2026-08-07: "reduce the lag of the windows
     client to virtually hours rather than days"; user, 2026-10-25: "checking
     main maybe a few times a day for mac updates so that updates stream with
     a very low latency"). **It is NOT part of the morning block any more**
     (T2260): it runs whenever it is DUE, from any lane, at any task boundary.
     Step 0's claim asks `scripts\main-intake.ps1 check` every turn and prints
     `INTAKE DUE` when origin/main has moved past the watermark AND 4 hours
     have passed since the last intake (`INTAKE BUSY` when the other lane is
     running it; `INTAKE NOT DUE` says why not and when it falls due). On
     `INTAKE DUE`, before step 1:

     ```
     powershell -NoProfile -File scripts\main-intake.ps1 claim
     ```

     (a box-wide lease - exactly one lane reads main at a time), then do the
     intake below, then

     ```
     powershell -NoProfile -File scripts\main-intake.ps1 record -Tasks T1,T2 -MergeTask T3 -Note "<the intake note>"
     ```

     which moves the watermark (date AND time, plus a `runs` entry carrying
     the worst Mac-commit -> filed latency), commit it WITH the filed tasks
     through the commit guard, and `main-intake.ps1 release`. `record`
     refuses without the lease, refuses while the branch on origin carries a
     newer watermark (pull first - the two lanes' watermark commits never
     conflict), and refuses Mac commits with no open P1 **merge task** (the
     T2249 shape: file or refresh "merge origin/main" so the code merge
     follows the same day; `-NoMergeTask -Reason` for release notes only).
     The morning triage reports yesterday's
     `main-intake.ps1 day -Date <yesterday>` line (intakes run, worst
     latency). The intake itself: `git fetch
     origin main`, then evaluate every commit new since the last intake and
     BREAK THE INCOMING CHANGES INTO TASKS for the windows seat — one task
     per coherent change (feature, fix, behavior change), priority by user
     impact, `milestone: "M1"` when it is user-facing parity, dep-linked to
     each other where the upstream commits build on each other. Watermark:
     `docs/design/windows-parity-main-intake.json` holds the last evaluated
     main sha (`lastEvaluated`, `date`, `at`, `runs`, `note`) — `record`
     writes it; commit it in the same commit as the filed tasks, so intake
     never double-files and never skips. Pure refactors with no windows-visible
     behavior can be batched into one task; note what was batched. The goal
     is that main's changes are IN THE QUEUE within hours of landing, and
     the lag is worked off task by task instead of accumulating into a
     merge cliff.

     **Gate the intake on the sweep, not on your reading of it** (T152).
     After filing, run

     ```
     powershell -NoProfile -File scripts\parity-sweep.ps1
     ```

     which enumerates every non-merge commit in
     `<lastEvaluated>..origin/main` touching `macos/` or **`src/`** (minus the
     two frontends that owe Windows nothing — `src/apprt/win32/` is ours,
     `src/apprt/gtk/` is Linux's) and reports the ones no Windows task, log
     entry, digest or decision has ever cited. The shared core is in the watch
     list since **T685**: a parity obligation arrives through it as often as
     through `macos/` (T604 exists because main rewrote `src/cli/send_keys.zig`
     underneath this branch and nothing flagged it), and subtracting from
     `src/` rather than listing subtrees means a directory main adds next month
     is watched by default. Widening it puts OUR work in scope too, so only the
     **incoming side** is enumerated — a commit in the range that is not
     reachable from `-IncomingRef` (`origin/main`, else `main`) is branch-local,
     dropped, and counted separately in the report. That is a no-op for the
     daily intake range and the difference between a usable report and 187
     lines of our own history for `-Range <merge-base>..HEAD`.
     **Exit 1 means unmapped commits — file a task for each (or cite
     it as no-parity-owed in the intake note) and re-run until it exits 0**;
     only then move the watermark. This exists because the sweeps before it
     (T88, T117) recorded a *narrative* of what a merge contained, and a
     narrative cannot be checked for holes: 16 Mac commits were merged and
     never mapped to any work item, which is how a Mac feature silently never
     arrives here. `-Format markdown` emits the `## Parity coverage` block —
     paste it into the intake note so the enumeration is the evidence rather
     than prose about it. Acceptance: `test\win32\parity-sweep.ps1`.
   - **Daily full harness sweep** (T1958): run

     ```
     powershell -NoProfile -File scripts\floor-lane.ps1 -Lane harness -HarnessFull
     ```

     and put its `HARNESS FLOOR:` line in `## Task triage`. It is the one run a
     day of the two `daily` members (`test-reach-audit`,
     `command-resolve-audit`), which the per-turn scoped sweep leaves out, and a
     green one restarts the 26-hour clock that lets the scoped sweep stand in for
     a full one. Skip it and nothing is lost but time: the next turn's scoped
     sweep sees the clock run out and runs everything itself. A red row is
     fixed the T1955 way (re-run only the red rows), or filed as PENDING.
   - **Monthly upstream divergence** (T960): ask
     `powershell -NoProfile -File scripts\divergence-inventory.ps1 -Check`.
     Exit 3 (`DIVERGENCE DUE`, 30 days since the last run) means run the
     inventory itself (no `-Check`; it fetches ghostty-org `main` read-only) and
     commit the regenerated `windows-parity-divergence.md` plus its
     `-history.json` with the triage. Its `DELTA` lines - risk-set growth, new
     upstream commits, whether the fork point or either side's
     `minimum_zig_version` moved - go into `## Task triage` as one bullet. This
     measures the gap an upstream pull would have to close; it never starts one
     (D80: that is the user's call).
   - **Write `## Task triage`** into today's digest: counts (filed
     yesterday, closed yesterday, net flow, M1 closed/total), **main intake
     (yesterday's `main-intake.ps1 day` line - intakes run, commits
     evaluated, tasks filed, worst Mac-commit -> filed latency - plus the
     current lag in commits)**, what
     was promoted into M1 and why, dep repairs made, proposed closes
     awaiting veto, and yesterday's proposals now enacted. **Scannable, never dense**
     (user, 2026-08-06): lead with an H3 stat line (`### M1: X of Y
     closed`), then short bold-labeled bullets — one idea each, two
     sentences max. No wall-of-prose paragraphs; this is read on a
     dashboard at a glance.
   - Commit triage-only frontmatter churn as `chore(triage): …` — the
     modified-date column must not read a bulk re-triage as work on 200
     tasks.

0.7. **Daily feature ideas** (user, 2026-08-09) — runs with steps 0.5/0.6,
   writing a third digest category, `## Feature ideas` (rendered as its own
   tab). This is product imagination time, not backlog grooming:

   - **Customer-facing only, UX first.** Ideas are things a USER of the
     terminal would feel and thank you for — never internal plumbing dressed
     up as a feature, and never tied to app-centric machinery. Group them:
     user-facing UX improvements FIRST, then technical / performance /
     stability / refactoring increasingly as it makes sense (soft ordering,
     not a quota — a great perf idea beats a weak UX one only rarely).
   - **Graded and sorted by user value.** Each idea: a bold name, a value
     grade (High / Medium — skip filing Low, think of better ones instead),
     and 1-2 sentences on what the user gets. Sort best-first within each
     group.
   - **Fresh every day — the ledger is the memory.** Before writing, read
     `docs/design/windows-parity-feature-ideas.md` (every idea ever
     suggested, dated). Do NOT re-suggest anything on it; an old idea may
     return only with a materially new angle, marked as such. After
     writing, append today's ideas to the ledger in the same commit. The
     point of the tab is that each morning's read is NEW thinking.
   - **5-8 ideas a day** is the shape — enough to be worth the tab, few
     enough that each one got thought. Inspiration sources: what the user
     struggled with this week (the reports), what other terminals and tools
     do well, what the digest's own Reflection keeps circling, what main
     shipped that suggests a next step.
   - An idea the user likes becomes a TASK (filed normally, named in the
     next digest); the tab itself is never a queue and carries no ids until
     promotion.

1. **Pick up a task — ONE command, which also claims it:**

   ```
   powershell -NoProfile -File scripts\parity-tasks.ps1 next -Claim
   ```

   Never ask which one. `-Claim` marks the task it hands you `in-progress` in
   the same breath, and that mark is the ONLY thing that says what is being
   worked right now: the loop lock records the pane, the turn and a heartbeat
   but NOT the task. This used to be two commands — `next`, then a separate
   `set-status` — and a turn that ran the first and forgot the second left a
   watching human with a dashboard that could see the loop was alive and still
   could not name what it was doing (user, 2026-08-04: *"why is the loop status
   not getting updated"*). Picking and claiming are one act; they are now one
   command, which is the only version that cannot be half-done.

   **If it answers `RESUME:` instead of `NEXT:`, that IS your task** (user,
   2026-08-05). One agent runs this queue at a time, so a task still
   in-progress when a turn starts is a stale claim — the turn that made it
   died (crash, reboot, reset) or forgot to close out. Two bluescreens on
   2026-08-05 left T496/T497 exactly there: in-progress with no agent, half
   the fix uncommitted in the tree, and nothing telling the next turn. On a
   RESUME, **reassess before you build**: read the task's `## Progress log`,
   run `git status`/`git diff` on the files its Where section names, and
   decide from evidence whether to keep-and-finish the uncommitted work or
   reset it and restart clean. If the task should NOT be resumed (superseded,
   wrong approach), record why with `note` and set it back to `todo` — never
   just take fresh work over the top of a stale claim.

   **Journal as you work.** `next -Claim` writes the first `## Progress log`
   entry for you; add one at each meaningful step:

   ```
   powershell -NoProfile -File scripts\parity-tasks.ps1 note T144 -Text "root cause: X; fix going into Y" -Session <your-session-id>
   ```

   At minimum: after the root cause / design is settled, after the build,
   after validation, and whenever something surprising changes the plan
   (include ids of any tasks you filed). This is not ceremony — the progress
   log is what the RESUME path reads when a turn dies mid-task, and
   `validate` fails an in-progress task that has none. Pass `-Session` with
   your session id when you know it, so a stale task names the conversation
   that was working it.

   **Check the task is still TRUE before you build it** (T404). A todo is a
   claim about the code made on the day it was filed, and until now nothing
   re-checked it: T98 was handed out fourteen days after T41 had already fixed
   its defect at the source, and that turn produced no code. So `next` now
   prints the filing date and any commits that have touched the files the task
   itself names since, and says `CHECK FIRST` when there are any. It is a
   prompt, not a verdict — verify against the code, then take one of three
   paths: **already fixed** → close it with the commit that ACTUALLY fixed it
   (not a new one) and land the validation it was owed, since on that shape the
   *test* is the deliverable; **partly fixed** → rewrite its Summary to what is
   LEFT before you build, so you are not implementing over a fix you never
   read; **still real** → journal the re-verification and carry on.

   `stale-scan` asks the same question of the whole queue, ranked by a later
   commit having NAMED the task, then oldest first:

   ```
   powershell -NoProfile -File scripts\parity-tasks.ps1 stale-scan -Top 40
   ```

   **Tag it when you file it.** `new -Tags fix,polish` (closed set: `feature`
   / `fix` / `polish` / `perf` / `test` / `infra` / `docs` / `security`) —
   tags are how the dashboard tells user-facing work from internal work at a
   glance. When you claim an untagged task, tag it as part of making it
   readable — `set-tags <id> -Tags fix,polish` (T503), which validates against
   the same closed set and takes `-Add` to union with what is already there.
   Every open task carries one as of T503, so in practice this is for a
   category you realise is missing rather than a blank field.

   **And say so when a USER reported it** (T1315): `new -UserReport` writes
   `user-report: true`, and that flag is what makes closing the task ask for the
   release that carries the fix — see step 6.5. A task filed from anything the
   user said (a report in the terminal, a screenshot, "it did it again") gets
   the flag; `set-priority <id> -UserReport` adds it to one already filed.

   `next` picks by **`priority:`** (P0 → P1 → P2 → P3 → untriaged), then
   **milestone** (M1 members first), then `order:` within that band, then id
   (D55; user, 2026-08-12; milestone since T1722). Priority is what the work is
   WORTH and it decides; `order:` only sequences tasks that are worth the same.
   The milestone rank is what makes promoting a task into M1 (step 0.6) move the
   queue: before it, the loop worked the P2 band by id and closed 35 tasks on
   2026-09-23 while M1 moved by 8.

   **`next` IS the ordering authority, as of 2026-08-21 (T345).** There is no
   hand-curated list above it any more: every task named in **Current
   priorities** is closed, and that section is now frozen history like the
   state table beside it (both in `windows-parity-tasks-history.md` since
   T1050). What replaces it is
   re-triage — `set-priority` moves a task to the head of the queue on its own
   and journals why — so the queue is a pure function of the task files and no
   turn negotiates with itself about what to work on.

   **P3 means "reviewed, and deliberately behind everything else"** (T345).
   Leaving `priority:` blank does NOT say that: blank means *nobody has looked*,
   which is why untriaged sorts behind even P3. `order:` cannot say it either —
   an unplaced task ranks last within its band, so any number you write pulls
   the task *ahead* of every unordered one. A value outside the set is a
   `validate` failure, not a silent demotion to untriaged.

   It used to be the other way round, and the inversion was invisible: an
   unplaced task ranks last, so a P0 with no `order:` sorted behind every
   positioned P2 on the board. On 2026-08-11 that left three P0s the user had
   reported by hand sitting `todo` for a full day while twenty-four P2
   test-harness tasks closed in front of them.

   The consequence to rely on: **a task filed with a priority is queued
   correctly the moment it is filed** — no renumbering, no hand-placement. Give
   `order:` only when the sequence *within* a band matters (this P0 before that
   one), and use `set-order` to inject between two neighbours.

   **Re-triage is how you change what comes next.** `set-priority <id>
   -Priority P0 -Summary "<why>"` moves a task to the head of the queue on its
   own, and journals the transition (old → new, plus the reason) into the
   task's `## Progress log` — since D55 a re-prioritisation *is* a queue edit,
   so it is no longer a silent one. `-NoNote` is for a bulk normalisation pass
   and nothing else. Acceptance: sections K, K2 and K3 of
   `test\win32\parity-tasks-seat.ps1` — K3 is the loop's own shape, a low old
   id against a high follow-up id, plus the P3 band and the validate failure.

   `next` answers for **this box's seat** (T344): tasks marked `seat: mac` — a
   Swift fix, a macOS regression run — are the Mac seat's and are listed as
   skipped rather than handed to you. Do not take one; if you find a task you
   cannot validate here, mark it `seat: mac` and re-run `next`.

   **And for this LANE** (T2175): a task carrying `lane: "a"` (delivery,
   publishing - work a lane-scoped script refuses elsewhere) is skipped by every
   other lane's `next` and listed as `Skipped ... for another lane`. A lane-b
   turn handed lane-A-only work marks it `lane: "a"`, sets it back to `todo`
   and re-runs `next`; without the field it would just be handed out again.

   Step 6 moves it to `done`; if you abandon it instead, set it back to `todo`
   rather than leaving it in progress. A task left in-progress whose file then
   goes untouched shows as **stale** on the dashboard and gets offered up for
   reset, which is the cleanup path for exactly this mistake.

   **Then make it readable.** Add these two sections to the task file if they
   are not already there — they are what a human watching the dashboard sees
   while you work:

   ```markdown
   ## In plain terms

   Two or three sentences, no jargon: what is wrong or missing right now,
   what will be different when this lands, and who notices. Name the symptom
   a user would describe, not the mechanism.

   ## Goals

   - [ ] the first concrete outcome
   - [ ] the second
   - [x] tick them off as they land
   ```

   A task title is a defect sentence written for whoever will fix it — "the
   session-interrupted notice never survives the ConPTY repaint" is precise
   and tells a watching human nothing. `## In plain terms` is the version
   they can read: no ConPTY, no repaint, no task ids. Write it for someone
   who has never opened this repo. Tick the goals as you go, so the card
   shows progress rather than a frozen list.

   **And give it validation criteria.** Every task carries a `## Validation
   criteria` checklist (`new` scaffolds it; add one to older files when you
   claim them): the observable checks that prove the task is done. Step 4
   ticks them — each tick names HOW it was verified (which script, which
   lane, which manual check). The dashboard's task detail view renders this
   checklist, so "what was validated" is answerable without the diff.
2. **Build it.**
3. **Test it** — the task's own Validation, plus the standing floor (both
   `zig build test` lanes, `zig build test-agent`, the `lib` compile, P1–P3).

   **In this order, cheapest-to-be-wrong first, and stop at the first red**
   (T1961). A red found after the lanes and the floor have run costs all of
   them again; found first, it costs only itself.

   1. **Build** (`-Doptimize=Debug`). The acceptance runner checks this for
      you before any script starts: a `zig-out` older than the sources is
      rebuilt once, and a failed rebuild refuses the run with exit 4 and
      nothing launched (`-NoRebuild` refuses instead of building). Before
      this, every worker met the same stale exe and the turn read a page of
      red rows about one cause; T1936 lost 10–30 minutes to the re-run.
   2. **The changed feature's own acceptance**, alone, failing fast:
      `scripts\acceptance-parallel.ps1 run -Scripts <its harness> -FailFast`.
      Red here ends the testing until it is fixed — do not go on to the lanes.
   3. **The zig lanes** (`floor-lane.ps1 -Lane all`, below).
   4. **Whatever else is due**: `acceptance-parallel.ps1 due -FailFast`, which
      runs the most specific harness first (fewest covered files) and names
      every script it never started.
   5. **The harness floor**, only if it is due (below).
   Run the four zig lanes through `scripts\floor-lane.ps1 -Lane all` (T430)
   rather than bare. Since T1959 it runs them side by side, each in its own
   build root, and re-runs any lane that is not green there alone. That
   verdict stands. `-Serial` runs them one after another, the way it did
   before.

   The fourth lane, `lib`, is a **build** rather than a test, and it is the
   only thing on this box that compiles the shared core — and the libghostty
   C API the Mac seat lives on — for a Windows target (T323/T475). Two whole
   classes of breakage were invisible without it: POSIX-only code in `src/`,
   and a C API edit made from this seat that the Mac seat discovers at its
   next build. It costs about a second cached. A note on why the test lanes
   cannot cover the first one: the tests that reach POSIX-only code open with
   `if (builtin.os.tag == .windows) return error.SkipZigTest;`, and a
   comptime-known `return` stops Zig analyzing the rest of the body, so the
   lane never looks at the code it appears to cover.

   The wrapper's own reason for existing: a
   bare lane can wedge with no output and no timeout, and a wedge you cannot
   tell from a slow run is worse than a red test. The wrapper watches CPU as
   well as the clock, so it always ends with `PASS`, `FAIL` or `STALL` plus a
   diagnostic. **Run the lanes and the acceptance scripts sequentially, never
   overlapped** (T401): an acceptance script deliberately kills agents and
   takes the per-user pipe, and box load from a concurrent lane starved test
   waits badly enough to wedge the lane for 11+ minutes before T346/T258
   bounded them — today the same overlap costs a red flake that reads as
   "test-agent is flaky again". A background lane plus a foreground script is
   the exact shape that burned the T96 turn.

   **And run the harness the code you touched already has, not only the floor**
   (T783). `scripts\guard-due.ps1 check` answers "has anybody run acceptance
   harness X against the code as it now stands?" — from a stamp that a clean
   green run of that harness writes and commits, so the question survives a
   `git pull` that brings in somebody else's edit. Step 0's `claim` prints the
   answer every turn and step 6's `validate` FAILS on it, because the go-loop
   guard sat 26-red for a day with nobody the wiser: it is not in the P1–P3
   floor and nothing tied a `scripts\go-loop-*.ps1` edit to
   `test\win32\go-loop-guard.ps1`. The remedy is to RUN the named harness — red
   stays due, since only a clean green sweep re-stamps, and a run with skipped
   sections does not stamp at all. Adding a row to the coverage table in
   `scripts\guard-due.ps1` is the whole cost of closing the same gap for the
   next harness that grows one.

   **Run the due harnesses with one command, about four at a time** (T1960):

   ```
   powershell -NoProfile -File scripts\acceptance-parallel.ps1 due -FailFast
   ```

   Each worker runs from its own mirror of the repo, so no worker's clean-slate
   can kill another's app; scripts that cannot run in a worker run one at a time
   beside them, and anything marked `# @timing-sensitive` (or touching the
   clipboard, HKCU, the installer, a build) runs with nothing beside it. A row
   red beside others is re-run alone, and `PARALLEL-SENSITIVE` means: mark that
   script. Rules and the `-Width 1` serial baseline: `docs/claude/testing.md`.
   Still never beside a floor LANE (the T401 rule above stands).
   A row ACKED to an open task is named `ACKED, not run` and skipped unless
   that task is the one you have claimed (T3326); `-IncludeAcked` runs them all.

   **Run ONE sweep, and wait for THAT one** (T2717). If you background a
   sweep, do not launch another while it runs: a second `due` (or `harness`)
   beside the first doubles the box load and makes neither of them faster. On
   2026-11-04/05 turns sat idle with four to six duplicate "Run all due
   harnesses" tasks outstanding, and none of them was still running. If a
   notification seems overdue, read the task's `.output` file once rather than
   relaunching. The watchdog no longer waits on a task whose output file nobody
   is writing (`bgdead=` in its log), so a lost notification costs minutes, not
   the 180m backstop.

   **And a sweep outlives a reset** (T1658). A batch you background and then
   `/reset-context` away from keeps running; the next turn's claim prints
   `TEST RUN IN FLIGHT` naming it and its logs, and `acceptance-parallel` /
   `floor-lane` WAIT on it (one test run per worktree) instead of overlapping
   it. Read its results; do not stop it to make room for your own. A direct
   `scripts\harness-floor.ps1` run holds the same lock (T2151), and an
   acceptance script you run by hand beside a live run prints `WARNING TEST
   RUN IN FLIGHT` before it starts - read a red from it as suspect, not as a
   defect to file.

   **The sweep's own result file is the signal, not the notification** (T2805).
   Redirect the sweep to a named file (`> $env:TEMP\<task>-due-$PID.txt`), and
   if the notification seems late, read that file: a final verdict line there
   means the sweep is over, whatever the tool says. A finished sweep's tool
   host used to stay alive for hours because an orphaned Start-Job worker (a
   test's fake relay, its script killed) had inherited its handles. The
   watchdog now reaps orphaned job workers every tick, which lets the host
   exit and the notification arrive. It also stops waiting on a file held
   only by such leaked handles (`bghung=` in its log).

   **One of those rows is a whole family: `harness-floor`** (T725). The audits
   that sweep `test\win32\` for harness defects - exit codes, skips, verdicts,
   isolation, capture - are a single command now:

   ```
   powershell -NoProfile -File scripts\floor-lane.ps1 -Lane harness
   ```

   It is not part of `-Lane all` (source scanning whose answer can only change
   when the test sources change - about 40 minutes for the full set run one at a
   time, so since T1657 it runs four at a time under the 3600s budget
   `harness-floor.ps1` declares, not the 1800s zig-lane cap), so the guard row is
   what makes it standing: touch any script under `test\win32\` and the floor is
   DUE, and step 6's `validate` refuses the commit until it has been run green.
   A member that is red against a filed task is reported as PENDING and does not
   fail it; anything else red does. **A red sweep is not re-run whole** (T1955):
   fix the red rows and run the `-Include` command the sweep printed — a green
   re-run of every red row completes the sweep and stamps it, unless a shared
   library changed in between (the rules are in `docs/claude/testing.md`). The set, and why each audit is in it, is
   `scripts\lib\HarnessFloor.ps1`; the story is in `docs/claude/testing.md`.
   **And the per-turn sweep is scoped** (T1958): `-Lane harness` runs only what
   changed since the floor was last verified green - every member except the
   two slow daily ones, plus any member whose own script you edited - and runs
   everything by itself when a shared library changed or the morning's full
   sweep (step 0.6) did not happen. Since T1969 the five heaviest members read
   only the scripts that changed, too. A scoped sweep is about 5 minutes instead of 24, or
   nothing at all when nothing the floor reads changed.

   **Two lines you may see there mean something different** (T1189).
   `GUARD DUE (advisory) ...` is a row whose question this box cannot answer at
   all - today that is `release-artifacts-packaging`, which needs wixl and
   therefore Docker, and starting Docker is the user's call. It is reported and
   never fails `validate`; its teeth are elsewhere (fork-ci compiles the package
   on every push, and `validate` fails on a red CI verdict). Clear it from the
   run that proved it rather than reaching for the hatch:

   ```
   powershell -NoProfile -File scripts\guard-due.ps1 stamp-ci -Guard release-artifacts-packaging
   ```

   which stamps only when the covered files at that green run's commit are byte
   for byte the ones on disk. And `-NoGuardDue` now NAMES what it excused, so
   the hatch is readable after the fact instead of one line that fit every
   case.

   **A new gate ships with the demonstration that it can fail, or it is not a
   gate** (T1133). A check that has never been observed saying anything but
   "fine" is indistinguishable from a check that cannot say anything else, and
   this month that cost three times: the upstream verdict answered a weaker
   question than the one it existed to answer and stayed green through it
   (T1099), the go-loop guard sat 26-red for a day (T783), and the push rule
   was a habit for two weeks before it was a check (T1057). So when you add a
   refusal to `go-loop-exec.ps1 claim` or `parity-tasks.ps1 validate`,
   construct the state it is supposed to catch and prove it goes red, in

   ```
   powershell -NoProfile -File test\win32\gate-negatives.ps1
   ```

   which carries the registry of every condition those two gates report. A
   condition that is neither declared a gate with a demonstration nor declared
   an informational line FAILS that harness, so an undemonstrated gate cannot
   ship quietly. `-NegativeControl` is its own proof that it can score red.
4. **Make sure it's right** — validation must actually pass, on the box. A
   clean build is not evidence, and neither is a passing script you did not
   read the last line of.
5. **Assess whether more tasks are needed** — every bug, gap, or surprise the
   work turned up becomes a NEW task file, minted with
   `scripts\parity-tasks.ps1 new -Title "…"`. Loose threads are how work gets
   lost. Never hand-pick an id; `new` allocates atomically so a second agent
   filing at the same moment cannot collide with you.

   **Give it a Summary** (`new -Summary "…"`, or write the section before the
   commit). Since T1758 `validate` FAILS on `SCAFFOLD SUMMARY`: an open card
   whose Summary is still the TODO placeholder - every open card, since T3363
   wrote the last pre-gate ones and removed the cutoff. Placeholder validation
   criteria are only counted (`SCAFFOLD CRITERIA BACKLOG`).

   **Read the `SIMILAR:` block when it prints** (T651). `new` names existing
   tasks whose titles look like the one you are filing, before it writes the
   file, because the same defect used to be filed three times - the T400
   stale-debounce flake as T615, then T643, then T649, by three turns that had
   each just watched the lane go red. It warns and never blocks, so the filing
   still happens; if one of the named tasks is the same defect, close YOUR
   duplicate in the same breath rather than leaving the backlog counting one
   problem twice. `parity-tasks.ps1 similar -Title "..."` asks the question
   without filing anything.
5b. **File any judgement call as a decision.** You never stop to ask (THE
   CONTEXT RULE), and that stays true — but a call the user might want to
   overturn gets a receipt, so it reaches them without blocking you:

   ```
   powershell -NoProfile -File scripts\parity-decisions.ps1 new ^
       -Title "<the question, phrased as a question>" -Task T123 ^
       -Assumed "<what you did meanwhile, so work continued>" ^
       -Options "Do X (Recommended)::Pros: a | b::Cons: c::Mitigation: d;;Do Y::Pros: e::Cons: f | g" ^
       -Why "<what forced the choice, in two or three sentences>"
   ```

   It surfaces at the top of the dashboard's Activity feed
   (`scripts\task-dashboard.ps1`). When the user picks an option, the answer
   is folded into the linked task automatically — so the reply lands where
   whoever picks that task up will see it.

   **What belongs here changed on 2026-08-14** (user directive, recorded in
   D46's resolution): the user can adjudicate EXPERIENCE, not implementation
   — "the how is very foreign to me". Before filing, apply the **experience
   test**: *could the user tell the options apart by using the app?*

   - **No — the options differ only in mechanism** (which API or control,
     which module, which wire shape, where a value is computed, how a test or
     script is structured, build/delivery/tracker process): this is YOUR
     call, not a decision to file. Make it — weigh robustness, performance,
     user experience, scale over time, stability, and parity as always —
     and record the choice and its why in the task file and the log.
     "Consider the feature's goal and presentation, make it work and look
     just like the Mac experience, pick the best tech and approach to bring
     parity" is standing policy, not a question to ask.
   - **Yes — the options produce experiences the user could tell apart**, and
     the Mac-to-Windows translation is genuinely ambiguous (no native
     counterpart, a Windows convention that pulls against Mac's look, a
     behavior that cannot be carried across exactly): file it, framed as the
     experience gap. These are the ONLY decisions that should reach the
     user's Activity feed.

   **What does not belong** (unchanged): anything you can settle by reading
   the code or running something — investigate instead; a decision is not a
   way to outsource work. Anything the tracker already answers. And never
   file one and then wait: keep going, exactly as before.

   Write it for someone who will never read the code and does not know
   win32. The TITLE names what the user would see or feel, never the
   mechanism ("When the banner collapses, should its text fade out like
   Mac's?", not "Should the collapse AlphaBlend an offscreen DIB?"). `-Why`
   states the experience gap in plain terms: what Mac shows, what Windows
   would show under each option, and why the translation is not obvious.
   Each option's LABEL says what the user gets; its Pros/Cons lead with
   user-visible consequences, with implementation detail after or not at
   all. If the question cannot be phrased without API or module names, that
   is the tell it fails the experience test — answer it yourself.

   Each option carries **Pros:** and **Cons:** lists (`|` between
   items) — a list without both is not a choice, it is a quiz — and where a
   con can be reduced, a **Mitigation:** naming the extra work that reduces
   it ("adds complexity" → a thorough design pass to make sure the shape is
   the one that scales; "touches shared core" → cross-platform tests on both
   lanes first). If the mitigation is real work, file it with
   `parity-tasks.ps1 new` so picking that option does not silently drop its
   safety net. The dashboard renders these as bulleted Pros/Cons columns, so
   keep each item one crisp clause, not a paragraph.

   Exactly ONE option's label ends in **"(Recommended)"**, and that option is
   **listed first**: the pick that best balances robustness, performance,
   user experience, scale over time, and stability, with the fewest
   sacrifices. **Implementation effort and time are NEVER part of that
   balance** (user directive, 2026-08-05): we have time to get things right,
   and what a choice costs in engineering hours is not what it costs the
   customer. "Cheapest" and "fastest" are not pros; "no named experiment left
   that could produce information" is a valid con, because that is about
   evidence, not effort. (`parity-decisions.ps1` sorts the recommended option
   to the front and warns if the flag count is not exactly one.)
6. **Update the tracker** — `scripts\parity-tasks.ps1 set-status <id> -Status
   done -Commit <sha>`, evidence into that task's own file, ONE log entry in
   `docs/design/windows-parity-log.md`. Run `scripts\parity-tasks.ps1
   validate` before committing. Commit and push.

   **Remove any comparison worktree you made** (T4602) — an A/B base, a
   bisect, a control tree — in the same step that records its result:

   ```
   powershell -NoProfile -File scripts\worktree-sweep.ps1 remove -Path D:\git\ghoztty-t1234base
   ```

   It refuses a lane and a HEAD no remote has seen. Fifty left behind held
   65 GB of build output and took D: to 10 GB on 2026-12-25. The watchdog's
   6-hourly `worktree-sweep.ps1 sweep` (closed task, idle a day) is the net
   under this, not a substitute, and `disk=` on `go-loop-health.ps1` degrades
   below 20 GB free.

   **Put captures in `temp\scratch\<task-id>-...`** (T4615): the same watchdog
   tick runs `scripts\temp-sweep.ps1 sweep`, which removes a closed task's
   folder after 3 idle days and an id-less one after 14, and never one an open
   task's file names. A folder with no task id in its name is kept the longest
   and is the hardest to attribute. `temp=` on the health line is its size.

   **Commit through the guard, not with a bare `git commit -a`** (T948) — you
   share this working tree, and therefore this INDEX, with the other Claude
   window:

   ```
   powershell -NoProfile -File scripts\git-commit-guard.ps1 commit ^
       -Paths 'src\...','docs\design\windows-parity-log.md' -MessageFile temp\msg.txt
   ```

   It holds a seconds-long advisory lock across stage→commit (the other
   window's commit is REFUSED by the `pre-commit` hook while it is held, with
   the remedy in the message), commits with an explicit pathspec so whatever
   else is sitting in the shared index cannot ride along, and then READS THE
   COMMIT BACK and fails loudly if it contains a path you did not ask for. On
   2026-08-17 the other window's `git add -A; git commit` landed in the gap
   between this loop's `git add` and its `git commit`: a whole clipboard fix
   shipped under a subject describing none of it, and it was pushed before
   anyone noticed. `install` (which step 0's claim re-runs every turn) is what
   arms the hook — `core.hooksPath` is local config, so it never arrives by
   `git pull`. `status` / `release -Force` are the escape hatches, and a hold
   older than its ttl is cleared rather than obeyed, so a crashed holder cannot
   wedge the repo. Acceptance: section W of `test\win32\go-loop-guard.ps1`.

   **A merge (a main merge, T1902-shaped) goes through the guard too** (T2047).
   With a merge in progress, `commit` commits the whole index - git allows no
   pathspec then - after refusing unresolved conflicts and any staged path the
   merge did not bring in and `-Paths` does not name; `-Paths` is optional. Its
   rejected push is merge-pulled, never rebased (T2256), so no resolution is
   replayed. Never commit a merge bare.

   **The message file has to have been written for THIS commit** (T1245). A
   `-MessageFile` that does not exist is REFUSED and the path is named, an
   empty one is refused too, and a message that HAS been committed is deleted —
   so a leftover from an earlier turn cannot be picked up silently. On
   2026-09-01 a turn passed `-MessageFile temp\msg2.txt` without writing it,
   and the previous turn's file was still sitting there: the commit recording
   T1195's sha went out titled after T1170, into the activity feed, pushed.

   **That commit PUSHES on its own** (T1057) — `commit` pushes by default, and
   a rejected push is answered the way step 4 says to (pull with rebase, push
   again) rather than reported and left. `-NoPush -Reason "<why>"` is the only
   way to leave a commit on this box, and it says so on the way past. The other
   half is a gate: `validate` FAILS when HEAD is ahead of its upstream, and
   step 0's claim reports the same thing at the top of the turn, so a finished
   task cannot be narrated over a commit that never left the machine. The
   `-NoPushCheck` hatch is for a box with no network and prints that it was
   used. Acceptance: section W of `test\win32\go-loop-guard.ps1`.

   **A pull that brought in the other lane's CODE is compiled before the push**
   (T2190). When the rejected push's pull carries commits touching `src/`,
   `pkg/` or `build.zig` and your commit touches them too, the guard builds the
   merged tree (Debug win32 + the lib lane, about 90s warm) first. Exit **8**,
   `REBASE BROKE THE BUILD`, means git merged two changes cleanly that do not
   compile together: nothing was pushed, the pulled commits are named, and the
   fix is a follow-up commit through the guard, which pushes both. A pull with
   no source in it builds nothing. `-NoBuildCheck -Reason` is the hatch. W28t.

   Since T1219 `validate` also FAILS when the build machine says the branch head
   does not build. Same two-ended arrangement as the push check above: step 0's
   claim reports the verdict, this gate refuses the commit, and an in-progress
   run passes so the loop is never stopped by its own in-flight build. Fix the
   build, or take `-NoCiCheck` when the red belongs to somebody else's commit.

   Since T783 `validate` is also the gate with TEETH for harness staleness: it
   fails when `scripts\guard-due.ps1` reports an acceptance harness that has not
   been run since the code it covers changed (step 3). Run that harness; the
   `-NoGuardDue` hatch exists for a harness that genuinely cannot run on this
   box and prints that it was used, so a commit made under it can be explained
   rather than silently excused. A harness that RUNS and is red for a defect
   already filed wants the narrower tool (T1165): `parity-tasks.ps1 guard-ack
   <Tid> -Guard <name>` hands that one guard to the open task, every other
   guard stays enforced, and the ack expires (`ACK EXPIRED`, red again) the
   moment the task closes.

   Since T847 `validate` also fails on STRANDED WORK — paths that step 0's
   claim found already dirty and that are still dirty now. Resolve them the way
   the claim report says (own commit / revert / `ack-stranded` to a filed
   task); acceptance is section S of `test\win32\go-loop-guard.ps1`.

   Since T564 `set-status` **journals every transition** into the task's own
   `## Progress log` (`status: <old> -> <new>`, plus `[commit <sha>]`), so a
   status change is never the silent edit it used to be — and the old status is
   preserved verbatim, which is the only place a discarded `blocked(reason)`
   survives. Pass `-SourceNote "<who asked>"` when the reason is not obvious
   from the turn. `-NoNote` exists for a bulk normalisation pass and nothing
   else.

   Since T892 the one transition that needs more than a receipt is the way OUT
   of `blocked(...)`: it asserts that the park condition is satisfied, so
   `set-status` refuses it without `-SourceNote "<what you checked>"` and prints
   the task's `unblock:` text back at you. Two evidence-free reopens of T443's
   armed watch each cost the following turn its whole context.

   **Your commit message is the activity feed.** The dashboard builds each
   feed item from the commit that finished the work: the subject becomes the
   headline, the first paragraph of the body becomes "what changed", and the
   tasks completed and filed in that commit hang off it. Write the subject as
   a plain statement of what now behaves differently, and open the body with a
   paragraph a reader can understand without the diff. That is already the
   house style — this is just what depends on it.

   Refresh the lock while you are here
   (`scripts\go-loop-lock.ps1 heartbeat`). Since T253 this is a checkpoint,
   not the loop's only pulse: the lock also follows the session transcript's
   mtime, which Claude Code advances on every message and tool result, so a
   long turn no longer reads as stale just because nobody ran a command. The
   manual refresh still matters as the fallback for a session whose transcript
   could not be resolved (`acquire` says which: `pulse=transcript` vs
   `pulse=heartbeat-only`).
6.5. **The user's terminal is not yours to swap; publish to it instead**
   (T1218/T1220; decision D85, 2026-08-31). One command at this step, and it is
   a publish rather than a swap:

   ```
   powershell -NoProfile -File scripts\daily-publish.ps1
   ```

   Exit **0** = not due, or skipped with a named reason. Exit **10** = published
   (the tag is in the line above it). Exit **1** = it was due and the publish
   failed, and nothing was released. **All three end the turn the same way** -
   carry on to step 7. A publish must never be able to stall the loop.

   **`SKIP: HELD` means releases wait for the user's approval** (the hold file
   beside the watermark). That is the normal answer while it stands: finish the
   turn. Never pass `-Approved`, delete the hold or run
   `publish-windows-tag.ps1` directly unless the user has just said to publish.
   On 2027-01-01 a turn ran this step against its instructions and tagged
   win-v1.60.24; the script now refuses instead of relying on a note.

   Until 2026-08-31 this step ran a morning refresh that replaced the user's
   installed Ghoztty out of a repo build. D85 put the question to them and the
   answer was the option the loop had NOT assumed:

   > "the terminal should only ever run something that was actually published"

   So the installed app at `%LOCALAPPDATA%\Programs\Ghoztty` is the product, and
   the ONLY thing that may replace it is the in-app updater taking a published
   release. `scripts\install-ownership.ps1` is the rule;
   `scripts\upgrade-ghoztty-windows.ps1` and `scripts\launch-upgrade.ps1` refuse
   a user-install target rather than merely defaulting away from it, and
   `test\win32\install-ownership.ps1` is the demonstration that the refusal
   actually fires.

   What that changes for a turn:

   - **Getting today's work to the user is a PUBLISH, and it is automatic**
     (T1220). `daily-publish.ps1` fires on the first task-boundary push at or
     after **17:00 local** each day - a real signal that the day's work is good,
     the way the retired morning refresh keyed on a push rather than a clock -
     **or, if that hour was never reached, on the first push once 24 hours have
     passed since the last publish** (T1292: on 2026-09-02 the loop's last push
     was 14:28 and it then stalled, so the evening gate never fired and the day
     shipped nothing, silently). It carries everything that landed since the
     last one. Their terminal then offers the update the way it does for every
     other user, which is also the T1179 install-and-update walk being exercised
     continuously instead of once.

     **It publishes by pushing the tag, not by packaging here** (T1292). The
     `win-v<Version>` tag goes onto HEAD and up to origin
     (`scripts\publish-windows-tag.ps1`), and `release-windows.yml` builds the
     MSI and the portable ZIP on ubuntu-latest and creates the release. Before
     this it ran `publish-windows-release.ps1`, which packages with wixl inside
     the msitools **Docker** image - a precondition this box is forbidden to
     satisfy, so the publish asked for it every evening, logged a polite SKIP and
     shipped nothing for three days while nineteen tasks closed. That script and
     its `-Local` switch are gone since T1328: the CI tag build is the only
     definition of a release, so there is no second one to drift.

     **The daily cadence is the FLOOR, not the ceiling** (T1294). One publish per
     day strands everything that lands after it: on 2026-09-03 the release went
     out at 09:28, the fix for the installer bug the user had reported that
     morning landed at 11:01, and the evening run answered `already published
     today` — so they downloaded the same broken installer and reported the same
     bug again, with 24 commits sitting behind that date. **When the work you just
     landed is something somebody is waiting for — anything filed from a user
     report, and anything whose task says a user hit it — record a request
     BEFORE step 6.5**:

     ```
     powershell -NoProfile -File scripts\daily-publish.ps1 -Request ^
         -Reason "T1291: the installer dies silently on a same-version install"
     ```

     It publishes nothing itself; the step 6.5 run seconds later, after the
     commit guard has pushed, ships it despite the day's watermark. An ordinary
     turn files no request and the one-a-day cadence is untouched, so this is not
     a route to publish-per-commit. A request with nothing behind it clears
     itself rather than minting an empty release, and one the loop has NOT
     honoured within three hours degrades `go-loop-health.ps1`. **A task closed
     from a user report is not done from where the user stands until the fix has
     shipped** — the request is how that stops being a thing to remember.

     **And since T1315 you do not have to remember it at all.** A task that came
     from a user carries `user-report: true` — `parity-tasks.ps1 new -UserReport`
     writes it, `set-priority <id> -UserReport` adds it when triage recognises
     one — and `set-status <id> -Status done` on such a task files the request
     ITSELF, with the task id and title as the reason, and writes the receipt
     into the task's progress log. `validate` then FAILS on `UNSHIPPED USER
     REPORT`: a closed user report whose log carries no publish request. In
     ordinary operation the gate never fires, because the close filed the
     request; what it catches is a status hand-edited in the file, a request
     write that failed, and a task retro-flagged after it was already closed —
     all three of which the user experiences identically, as a fix they were
     told about and cannot install. The close records its request at the
     fix's own sha (`-AtCommit`), and a request whose commit the last
     PUBLISHED release already contains is cleared as satisfied rather than
     honoured (T1689) - otherwise a close made just after the release that
     carried the fix cut a second release over tracker commits alone. Flag it when you file it; the hand-run
     `-Request` above stays the way to ask for anything else. Acceptance:
     section F of `test\win32\gate-negatives.ps1`.

     **And a big enough gap files its own request** (T1588). Both routes above
     are keyed on somebody having reported something; on 2026-09-25 a morning
     with no report behind it had banked 37 commits behind a release that had
     already gone out. So once `-StrandedThreshold` commits (30, about half a
     working day) have landed behind a *published* release, the step 6.5 run
     writes an ordinary request itself, reason `stranded threshold: ...`, and
     honours it the same way. A normal day stays under it and still cuts one
     release; a heavy day cuts a second. Acceptance: sections P and Q of
     `test\win32\daily-publish.ps1`.

     **A pushed tag is not yet a release**, so the watermark records `tagged` and
     the next run reconciles it against `gh release view`: `published` if CI
     built it, `failed` if an hour passed and no release exists.

     **The version is decided, not defaulted.** A Windows release tracks the
     newest Mac `vX.Y.Z` line and walks the PATCH from there:
     `v1.37.0` -> `win-v1.37.0`, `win-v1.37.1`, `win-v1.37.2` ... one per
     publishing day, until the next Mac release pulls the base up. So the number
     the user sees names the Mac line their build corresponds to, the daily walk
     never squats on a Mac minor that has not shipped, and the version is
     derived from the releases that EXIST, so it cannot collide with one.

     **A publish that cannot run is a SKIP, never a failure.** That is one
     condition - HEAD must already be on the remote, which the commit guard sees
     to. The reason is named in the log, the watermark is
     NOT consumed - so a later push the same day still publishes - and the turn
     carries on. `-Check` asks the question without doing anything; `-Force`
     publishes a second time in a day on purpose.
     Acceptance: `test\win32\daily-publish.ps1`.

     **And a skip is no longer invisible.** `publish=` on
     `scripts\go-loop-health.ps1` reads the watermark and reports
     `ok` / `stale-<n>d` / `failed` / `never`, degrading the run when nothing has
     shipped for a day - the same shape as `digest=`, for the same reason. The
     morning digest names what shipped, and names the absence when nothing did.
     Since T1294 it also answers the *other* question that `ok` used to hide:
     `publish=ok+<n>` means the release exists and **n commits have landed since
     it**, which was the true and misleading state on 2026-09-03.
   - **To run what you just built, run what you just built.**
     `zig-out\bin\ghoztty.exe` directly, or point the upgrade script at the dev
     install (`%LOCALAPPDATA%\ghoztty\dev-install`), which the loop owns.
   - **Never reach for a "just this once" swap.** That failure is silent by
     construction: the swap succeeds, the terminal keeps working, and the only
     symptom is a version number describing bytes nobody ever released.
6.9. **The ship workflow — where a turn's commit goes** (T1058). Today it goes
   straight onto `users/dzearing/windows-amd64`, and steps 1 and 6 above are
   written for that. That is the CURRENT path and it stays the current path
   until the cutover happens; nothing below changes what you do today.

   What changes it is the cutover to `origin/main` plus per-feature worktrees
   and pull requests (user directive, 2026-08-21). The whole transition — entry
   criteria, the merge itself, and the turn shape after it — is
   `docs/design/windows-parity-ship-workflow.md`. Two commands and one rule are
   worth knowing before you get there:

   ```
   powershell -NoProfile -File scripts\ship-readiness.ps1 -RunLanes
   powershell -NoProfile -File scripts\ship-feature.ps1 list
   ```

   - `ship-readiness.ps1` answers whether the branch may become the trunk. Ten
     criteria, each a number or an exit code, and an **unmeasured** criterion
     counts as unmet — a lane that was green yesterday says nothing about
     today's tree. Exit 0 is the only thing that authorises the cutover.
   - `ship-feature.ps1 new|list|pr|merge|done` is the lifecycle afterwards: a
     worktree off a freshly fetched `main`, a branch, a PR against the fork, a
     merge, and a teardown that refuses to delete unpushed work. **`merge`
     refuses until an adversarial review of the exact pushed head has passed**
     (T1060): `scripts\pr-review.ps1 prompt` is the brief, handed to a FRESH
     subagent (never the turn that wrote the code), and `pr-review.ps1 record`
     writes its verdict. The checklist and the rules are in the workflow doc's
     "The adversarial review" section. **After the cutover,
     `list` runs BEFORE step 1's `next`**: an open, unmerged PR is inherited
     work and outranks a fresh task, exactly the way a `RESUME:` outranks a
     `NEXT:`.
   - **Never run a repository-scoped `gh` command here without `--repo`.** This
     repo has `upstream` (ghostty-org/ghostty) as a remote and `gh` resolves to
     it by default; a bare `gh pr create` would offer this fork's Windows work
     to the public Ghostty project, and that is not retractable. The scripts
     pass `--repo dzearing/ghoztty` on every call and
     `test\win32\ship-workflow.ps1` section C fails if one stops.

   The cutover is gated on work that is not this seat's: **T87** (the Mac
   regression build) and the 93 `origin/main` commits that must be merged into
   this branch first. `ship-readiness.ps1` names both every time it runs, so the
   gap is a report rather than a thing to remember.

7. **`/reset-context read go.md and go`, and end the turn there.**

**Ending a turn any other way is a failure, not a pause.** The loop
perpetuates itself through step 7. A turn that stops after step 6 to report
success leaves the loop dead — that already cost six days (2026-07-21 →
2026-07-27) and killed it again on 2026-07-28. Finishing a task is not a
reason to stop; finishing IS the trigger to reset and take the next one.

**Waiting on a box condition is the same failure** (user, 2026-10-28). When the
next step needs something only the box can grant — an idle, unlocked desktop,
no input for N minutes, a fullscreen app gone — do NOT hold the turn open
watching for it with a background poll. The user is often at the machine for
hours, and a turn idling at "waiting for the box to read idle" blocks every P0
behind it: on 2026-10-28 lane A sat 1h10m that way on T2395 while two P0 user
reports (T2400, T2401) waited. Commit what is done, park the live part as
`blocked(needs …)` with `blocked-on: event` (as T2396 is), and go to step 7.

**Which parks come back on their own** (T2478). `next -Claim` re-queues a
`blocked(needs … idle | unlocked | user away | absent …)` task when the box
reads absent (and lit, when the park names the display) — that wording means
*the loop may run it on its own*. It **never** re-queues a park whose status or
`unblock:` names an `@input-desktop-exception` script (the list in
`test\win32\lib\TestDesktop.ps1`) or says it needs the input desktop: those are
*the user starts it*, whatever else the wording says, because the rule at the
top of this file forbids the loop to run one and five quiet minutes is not
absence. `next` names them as `parked for the user to start`.

**Never park a task on the user** (user, 2026-11-29: "there are far too many
blocked items on the status page and i will never resolve them"). That day 84
tasks were blocked and 57 of them were waiting for the user to start an
input-desktop film, run an elevated trace, sign in somewhere, reproduce a bug,
install a release or answer a question. None of them was ever going to move.
When the only step left on a task needs a person, **close it this turn**:
`done` when what shipped is verified by what the loop can run (the
off-desktop harness, the floor, a unit lane), or
`skipped(needs-user, not run: <the step>)` when it is not. If the defect is
real, the user will report it again. A decision is the same: file the
`D###`, take the recommended option and finish the task on it (step 5b). Do
not park the task waiting for the answer. `set-status` refuses a park that
names the user (exit 2), and `validate` fails one written by hand
(`USER PARK`). A blocked task may wait only on an event, a date or other
tasks closing - or, when the step left is an input-desktop run, on D104's
night window (`blocked(night window: ...)`, top of this file; T3952).

A park that waits on a **date or on other tasks closing** comes back on its own
too (T3073): give it `requeue-after: "YYYY-MM-DD"` and/or
`requeue-when-closed: {"count": N, "of": ["T1", "T5-T9"]}` (README field
table), and `next -Claim` flips it to `todo` and journals the trigger. Write the
`unblock:` sentence as well, for the human reading the card.

Since T139 there IS a supervisor, but do not lean on it: the watchdog
(`scripts\go-loop-watchdog.ps1`) re-enters only after tens of minutes of dead
time. It is the safety net for a crash, not a substitute for step 7.

**And it will catch a continuation you typed but never sent** (T1319), which is
worth knowing precisely so you do not rely on it. Step 7 is not "type the
reset", it is "submit it": on 2026-09-04 turn 86 ended with `/rc` sitting in the
composer, and because typing it refreshed the session transcript — the signal
the watchdog trusted — the supervisor logged `healthy` every five minutes over a
2h32m stall. The watchdog now decides by the lock's `turn_age` (only a completed
turn moves it, so a nudge cannot buy health) and reads a pane holding UNSENT
composer text as a stalled turn rather than as activity. That closes the hole in
tens of minutes; ending the turn properly closes it in zero.

The supervisor has its own supervision (T440): it stamps a heartbeat on every
tick, the dashboard shows a "Supervisor is down" line when that stops, and a
per-user scheduled task re-launches it every 10 minutes (a no-op while it is
alive — the single-instance mutex sees to that). Before T440 it was an HKCU Run
entry alone, which fires at logon and never again; it died at 09:14 one morning
and nothing noticed for thirteen hours. Ask it directly with:

```
powershell -NoProfile -File scripts\go-loop-watchdog.ps1 -Status
```

**And ask whether the loop is WORKING, not merely alive** (T1290).
`scripts\go-loop-health.ps1` now reports `turn_age=` beside `uptime=`: how long
the current turn has been running, from a lock field only a completed turn moves.
Every other clock on that line measures liveness — a pid, a port, a pane that
produced output — and on 2026-09-03 the loop sat inert for 14.5 hours reading
HEALTHY, six minutes after the watchdog's own nudge had refreshed the transcript
the verdict was keying off. A nudge is a treatment, not evidence. Past
`-TurnStaleMinutes` (180) the run is DEGRADED and the note sends you to read the
pane — three stalls running were theorised about from the ledger when
`ghoztty +read --name=<pane>` had the answer, which that week was
`API Error: 529 Overloaded`. `-Postmortem` prints that tail for you.

The watchdog reads that same clock as of T1319, on the same default — so the
thing that REPORTS a stall and the thing that RECOVERS one can no longer
disagree, which they did for two and a half hours on 2026-09-04 with the
observer right and the actor wrong.

**If the reset reports that this session is not in a Ghoztty pane, ASK WHY
before you accept it** (T849). There are two different states behind that one
message, and only one of them is the user's problem:

- **The app is gone and this session is not.** Session persistence gives the
  app and the session separate lifetimes: the window can close - a delivery
  restart that did not come back, a window closed by hand - while
  `ghoztty-agent.exe` goes on hosting this session's ConPTYs. The turn is
  alive, healthy, detached, and has nowhere to type, which is the one state in
  which the loop cannot perpetuate itself. One command ends the turn from
  there:

  ```
  powershell -NoProfile -File scripts\go-loop-exec.ps1 recover
  ```

  It launches a fresh loop window and waits for the lock to read `held`, so the
  loop is back in seconds rather than at the watchdog's next sweep - which is
  up to 45 minutes, and is what happened on 2026-08-14. Exit 0 means the loop
  is running again and **this turn is over**: do not pick up another task, and
  do not keep working in a window nobody can see. Exit 5 means the app was
  launched and the loop did not come back - say so and stop. Exit **6**,
  `APP WEDGED` (T4145), means the app's process IS running but answers no
  IPC (a T4144-shaped half-quit): the lock is released, nothing is launched,
  and the line names the pid and the app log's last still-waiting line - say
  so and stop; the watchdog re-enters once that app is closed. Exit **2** means
  an app IS running and answering, so this was never the app-gone case:
  fall through to the line below.
- **This session genuinely is not in a Ghoztty** (Windows Terminal, a
  pre-IPC build): say so plainly and ask the user to run `/clear`.

## THE CONTEXT RULE (read this first, it overrides everything below)

**One task per context. Then reset. No exceptions.**

A previous session ignored this and ran to a 716k-token context by chaining
task after task. Long contexts get slow, expensive, and forgetful — and the
work is *already* durable in git + the tracker doc, so there is nothing to
"keep in your head" across tasks.

Concretely:

1. Pick exactly **one** task (`scripts\parity-tasks.ps1 next`).
2. Do it: implement → validate on the box → update the task file + session
   log → commit → push.
3. **STOP and reset context.** Do NOT keep working after invoking a reset —
   the clear only fires when your turn ends, so continuing silently cancels
   it (this is exactly how the 716k session happened).
   - `/reset-context` works on this box as of 2026-07-13 IF this session
     runs inside the installed release Ghoztty
     (`%LOCALAPPDATA%\Programs\Ghoztty\ghoztty.exe`, on the user PATH,
     IPC-capable, refreshed via T36). The skill's Step 1 branches on
     `/proc/self/winpid` → `ghoztty +list --pid=…` (fixed in the
     dzearing-claude-marketplace repo + the plugin cache).
   - If the session is NOT in a Ghoztty pane (e.g. Windows Terminal, or the
     old pre-IPC portable build), the probe returns nothing — then **ask
     the user to run `/clear`** and stop, as before.
4. The fresh session re-reads this file and the tracker, and picks up the
   next task with a clean context.

**Check your context usage at every task boundary.** If you are above ~150k,
reset even if you feel mid-flow. If a single task pushes you past ~250k, the
task is too big: split it into sub-tasks (e.g. "T19a design" + "T19
implement" — `parity-tasks.ps1 new`, then set the parent to
`skipped(split → …)`), commit the split, and reset.

**Keep tool output small.** Prefer `zig build ... 2>&1 | Select-String error`
over dumping full build logs; prefer `| Select-Object -Last 1` on acceptance
scripts (they print a single ALL PASS / N FAILURE(S) line by design). Read
only the parts of files you need.

**NEVER pipe a build into `Select-Object -First N`.** `-First` STOPS the
pipeline once it has N items, which tears down the still-running native
command: `zig build` dies mid-run and reports **exit -1 with no failure
text**. This is a FALSE failure and it has already been mis-filed twice as a
"transient exit=-1" flake (T89h, then T89i). `-Last N` is safe (it must drain
the whole stream). When you want the first few matches, redirect first and
filter the file: `zig build test -Dapp-runtime=win32 *> $log; "exit:
$LASTEXITCODE"; Select-String -Path $log -Pattern 'error:' | Select-Object
-First 10`. Rule of thumb: a lane that "fails" with warnings but no `error:`
line did not fail — re-run it unfiltered before believing it.

**Set `ZIG_GLOBAL_CACHE_DIR` to a path on the repo's drive** —
`$env:ZIG_GLOBAL_CACHE_DIR = 'D:\zig-global-cache'` — in every shell you build
or test from. Zig 0.15.2's build runner cannot make a path on one drive relative
to a cwd on another and asserts instead of saying so, so the default `C:` cache
turns any build here into `panic: reached unreachable code` out of
`std/Build/Step/Run.zig` with nothing pointing at your change. Same trap shape as
the `-First N` rule above, and it has been paid at least four times: since T243
`build.zig` refuses such a shell up front with `error:
GlobalCacheOnDifferentDrive` and the line to paste, so if you see that message
the fix is the message.

## What to do

1. **Tasks live one-per-file** in `docs/design/windows-parity-tasks/`
   (`T<id>.md`, YAML frontmatter + Summary + Details). This replaced the
   single state table on 2026-07-29 so two agents can file and edit tasks
   without writing to the same file — see that directory's `README.md` for
   the format and the full command set.

   **Do not read the directory wholesale.** Use the script, then read only
   the one task file you are working:

   ```
   powershell -NoProfile -File scripts\parity-tasks.ps1 next
   powershell -NoProfile -File scripts\parity-tasks.ps1 show T144
   ```

   `docs/design/windows-parity-tasks.md` holds only what is live — the resume
   protocol, the user's standing bar and goal, and the key code landmarks —
   and is short enough to read whole. The frozen **state table** (2026-07-29)
   and **Current priorities** (2026-08-21, T345) moved to
   `windows-parity-tasks-history.md` in T1050: history only, never consulted
   to pick work. `next` is the ordering authority; re-triage with
   `set-priority`, which moves the queue and leaves a receipt. Likewise `windows-parity-details.md` is frozen; its
   per-task sections were copied into the task files, and the task file
   wins. The session log (`windows-parity-log.md`), the audit appendix
   (`windows-parity-audit.md`), and the spec (`windows-parity-spec.md`) are
   unchanged — open at most the one section you actually need, never all of
   them "for background".
   **The live status dashboard** answers "where is this project" without
   reading any task file. It renders in a Ghoztty viewer pane and refreshes
   itself as task and decision files change:

   ```
   powershell -NoProfile -File scripts\task-dashboard.ps1
   ```

   Three views behind a side nav: **Activity** (open decisions that need the
   user, then a timeline of what landed), **Data** (the charts), **Tasks**
   (lookup and filtering, newest first). Decisions are filed by step 5b below
   and live in `docs/design/windows-parity-decisions/`.

   That starts a small localhost server (detached, survives the session) and
   splits a viewer pane **off the pane you ran it from** — it defaults
   `--target` to `$GHOZTTY_PANE_ID`, because a bare `+split` targets the most
   recently focused window and lands somewhere else. Both halves are
   idempotent: re-running reuses the server and focuses the existing pane.
   `-Stop` kills the server, `-NoPane` skips the split, `-Port` moves it off
   7788. It is served over http rather than written to a `.html` file, which
   since T601 is for its own reasons and no longer because a viewer would show
   the source: the dashboard fetches its data from the server and re-renders as
   task files change, which a static file cannot do. A local `.html` pane now
   renders the page (with live reload on save), so a page that needs no server
   does not need one. After a reboot, run it again.
2. Work **one** task, per the context rule above. At the boundary, record
   status and evidence in the task's own file, and append ONE short entry to
   `windows-parity-log.md` (no build output, no diffs). Run
   `scripts\parity-tasks.ps1 validate` before you commit.
3. The repo CLAUDE.md is written from the Mac seat (app bundles, unix
   sockets, /Applications paths). Where it conflicts with the tracker doc,
   the tracker doc wins on Windows. The "never touch /Applications/
   Ghoztty.app" rule has an on-box analog: never touch an installed
   Ghoztty under Program Files or the user's extracted portable dir —
   always run the freshly built `zig-out\bin\ghoztty.exe`.

   **Build it with `-Doptimize=Debug`, and not for speed** (T350): the app's
   IPC pipe, the local agent's pipe and the state directory are all derived
   from the build mode, and a non-debug `zig-out` derives *the user's* — so the
   whole acceptance suite silently drives the terminal they are sitting in and
   passes. That is **endpoint isolation**, it is what the flag buys, and a
   private `GHOZTTY_PIPE_SUFFIX` does not substitute for it — it moves the APP
   endpoint alone, and a release build under it still dials the agent holding
   the user's live sessions. Isolating a release-lineage run takes all THREE
   knobs (`GHOZTTY_PIPE_SUFFIX`, `GHOZTTY_AGENT_INSTANCE` for the agent's pipe /
   state dir / autostart, `LOCALAPPDATA` for the files), which
   `Set-GhozttyTestIsolation -ReleaseSandbox` sets in one call. Acceptance
   scripts now refuse such a build before they
   launch anything (`test\win32\lib\BuildMode.ps1`, which since T1158 checks the
   sandbox rather than taking the caller's word); if you hit that refusal,
   rebuild rather than reach for the `GHOZTTY_TEST_ALLOW_RELEASE=1` opt-in,
   which exists for the handful of scripts whose subject IS the release build.
4. Sync discipline: pull before starting **with
   `powershell -NoProfile -File scripts\git-commit-guard.ps1 sync`, never
   `git pull --autostash`** (T2393). The stash is shared by every worktree of
   this repo, and an autostash whose pop conflicts (a guard stamp the pull also
   rewrote) is left on it for a later turn to pop as its own; four such
   entries had piled up by 2026-11-05. `sync` fast-forwards past dirty files
   the pull does not touch (your claimed task file included), parks dirty
   guard stamps across a rebase, and refuses untouched when a real edit is in
   the way. The repo's PreToolUse hook (`scripts\hooks\deny-git-autostash.ps1`)
   refuses the flag, and the claim's `STASH LITTER` line names leftovers -
   never pop one. And **push immediately after
   EVERY commit** — mid-task small commits included, never only at the task
   boundary (user directive, 2026-08-07: "we should also PUSH them to
   remote, not just horde them locally"). An unpushed commit is invisible to
   the other seat and every parallel session, and dies with a crashed box.
   If the push is rejected, pull/rebase and push before continuing.

## Standing quality bar (from the user, 2026-07-12; expanded 2026-07-15)

- Full parity with every Mac feature that translates; build Windows-native
  equivalents where the concept doesn't (e.g. shell flavors, `+list --pid`
  instead of `--tty`).
- **UX components are shared, never re-implemented** (user, 2026-12-22).
  A button, chevron, pill, list row or text field is painted by its one
  shared component, which owns size, corner radius, colours and every state.
  A call site names what the control is and never passes a colour, a radius
  or a size. If the component lacks something, extend it; never copy it into
  a surface. A second painter for the same kind of control is a defect, and a
  task that adds a control uses the component or is not done. Rules and the
  one exception: `docs/claude/win32-ui.md`; the component: T4549.
- **No mega files.** Split modules as they grow (see `src/apprt/win32/`
  IpcServer/IpcHandlers/IpcRegistry and `src/apprt/ipc/args.zig`).
  **This is measured (T4393):** `scripts\file-size-ratchet.ps1` refuses a
  commit that grows a listed source file past its ceiling in
  `scripts\file-size-budget.tsv`, or adds an unlisted one over 1,500 lines.
  When it refuses, put the new code in a new or smaller file (a plane file for
  a file-as-struct owner - T1013 has the method) or land one of that file's
  split tasks first. Never `raise` a ceiling to land a feature; run `tighten`
  after a split and commit the budget with it.
- **Everything gets tests.** Pure logic → unit tests in the none-runtime
  lane; behavior → an on-box validation script. Both test lanes
  (`-Dapp-runtime=none` and `-Dapp-runtime=win32`) must be green, `zig build
  test-agent` must be green (agent floor, T89b), and the P1–P3 acceptance
  scripts in `test/win32/` must stay ALL PASS.
- **Reliable and fast under long-context use** (2026-07-15): no crashes,
  no slowdowns, tuned for hours-long Claude Code sessions (T53 tracks the
  soak/tuning pass). Windows UI affordances should look Windows-native,
  not like bare controls (T50 is the pattern-setter).
- **Fully autonomous** (2026-07-15): the user steps away — never stop to
  ask clarifying questions mid-process; audit your own trail; use
  adversarial investigation for hard problems and recommended approaches
  where they exist. After a task: verify, mark the doc, audit the task
  list for gaps, commit/push, `/reset-context read go.md and go`, repeat.
- **Deliver by PUBLISHING** when a fix matters to the user (T1218/D85,
  2026-08-31 — this bullet used to say "deliver to every install location", and
  the installed release was one of them). The installed release
  (`%LOCALAPPDATA%\Programs\Ghoztty`) is the user's, and only the in-app
  updater may replace it, with a published build. The Desktop portable
  (`D:\Users\David\Desktop\Ghoztty-portable-x64`) and the share copy
  (`\\homeassistant\share\ghoztty-windows`) are still scripted delivery
  targets, and they are what `deliver-windows-build.ps1` proves below - but
  since T1221 they take PUBLISHED releases only (`-FromRelease latest`; a repo
  build is refused, see `docs/claude/build.md`). A fix
  that only lives in zig-out still does not exist as far as the user can tell
  (the T49 lesson) — the answer to that is now a release, not a swap.

  **Locations 2 and 3 are scripted now, and every claim they make is measured**
  (T198). `launch-upgrade.ps1` runs `scripts\deliver-windows-build.ps1`
  in-process, after the staging build and before it launches the detached
  upgrade, so a failure over there happens while someone is still watching; the
  child upgrade is then told `-NoExtraInstalls` so the verified path and the old
  best-effort mirror never both copy. What the script proves, rather than
  asserts: every delivered file matches its staging source (length + mtime;
  SHA-256 under `-DeepVerify`), every delivered `ghoztty.exe`/`ghoztty.com`
  answers `+version` with the commit being shipped, their PE subsystems are
  GUI/console (a console `ghoztty.exe` is a Debug build), every delivered
  `ghoztty-agent.exe` — including the share's loose copy — answers `--version`
  with the STAGED agent's build stamp (T281; the agent carries a
  `YYYYMMDD-<hash>` stamp rather than the app's semver, so what is measured is
  "these bytes are the staged bytes"), and the portable ZIP is rebuilt from an
  explicit manifest — root entry `Ghoztty\`, no `.pdb`, no `.bak*` — with its
  entry set diffed against the artifact it replaces. An unannounced shape change
  fails the run and the zip is NOT published; pass `-AcceptZipShape` (through
  `launch-upgrade.ps1` too) when the shipped file set legitimately moved.

  Why the checking rather than just the copying: T196's hand-built zip exited 0
  and was wrong twice over (double-nested root, both `.pdb` files, 20.3 MB →
  41.9 MB), and on 2026-08-10 both portable locations were found holding a
  **Debug** `ghoztty.exe` beside a release `ghoztty.com` an hour after the
  morning refresh had logged `extra install '...': ghoztty.exe, ghoztty.com,
  ...`. The copy reported success; nothing read the result back.

  An unreachable location is SKIPPED and named in the verdict, never a failure —
  a sleeping NAS must not hold up the install the user is sitting in front of. A
  location that is present and WRONG is a failure, which is the distinction the
  old best-effort mirror could not make. Run it standalone with `-DryRun` to see
  what it would replace; `-PruneBackups <keep>` is how the `.bak-*` pile is
  trimmed (it is only ever OFFERED, since deleting is user-gated). Acceptance:
  `test\win32\deliver-windows-build.ps1`.
- **Never override `-ResumeCommand` on `scripts/upgrade-ghoztty-windows.ps1`**
  (2026-07-18): the default (`claude --dangerously-skip-permissions
  --continue "read go.md and go"`) is what re-enters this loop after the
  kill/swap. A plain `claude` override relaunched a blank session and
  stalled the loop for ~1.5 days (2026-07-17 02:32 → user return). The
  script now substitutes the default for any --continue-less override
  unless `-AllowPlainResume` is passed. Also finish the turn (commit,
  tracker updated) BEFORE launching the script — it kills Claude after
  `-DelaySeconds`.
- **The launcher now BUILDS the staging release and refuses to ship anything
  else** (2026-07-31, T208). `upgrade-ghoztty-windows.ps1` still never builds —
  it copies whatever sits in `zig-out-release` — so `launch-upgrade.ps1` does it
  first, with the exact incantation that used to be a remembered precondition:

  ```powershell
  zig build -Dapp-runtime=win32 -Doptimize=ReleaseFast `
      -Dtarget=x86_64-windows-gnu -Dstrip=false --prefix zig-out-release
  ```

  It then reads the staged exe's `+version` and compares the baked commit
  against `git rev-parse --short HEAD`. A mismatch is **STALE STAGING**: the
  launcher exits 3 and nothing is delivered. The upgrade script re-checks the
  same number before the kill (a stale prefix skips the swap entirely and the
  installed release is left untouched) and reads the *installed* exe back after
  the swap, so `UPGRADE OK` means the right bits are on disk rather than "a file
  copy returned success". Then it mirrors to the Desktop portable and the
  `\\homeassistant\share` copy, best-effort.

  **The agent is held to that same standard** (T281). `agent exe swapped` used
  to mean only that `Move-Item` + `Copy-Item` did not throw — and that branch has
  a `WARNING:` path where neither ran (2026-07-20: the `.bak` was the still-mapped
  image of the running agent, undeletable AND unrenameable), so a delivery could
  leave a months-old `ghoztty-agent.exe` on disk and still say `UPGRADE OK`. It
  now reads the installed agent's `--version` back and compares its build stamp
  against the STAGED agent's; a mismatch is `AGENT VERIFY FAILED` and the run is
  a failure with nothing propagated onward. What is deliberately NOT asserted is
  the RUNNING agent's build — it is expected to be older, which is the whole
  lazy-upgrade contract — and `-AppOnly` (which ships no agent at all, and since
  D85 retired the morning refresh has no automatic caller left) logs
  `AGENT VERIFY SKIP` rather than failing. The route an agent fix takes to the
  user is the daily publish: the MSI both requires `ghoztty-agent.exe` and gives
  it the same File-table version as `ghoztty.exe`, so the in-app updater installs
  an agent from the same build as the app rather than leaving the previous
  release's beside it (T913; A14a/A14b2 of `test\win32\release-artifacts.ps1`). The
  mirrored locations are read back too, as a `WARNING` naming the location: they
  are best-effort by design, but silence was the wrong outcome. Acceptance:
  section E of `test\win32\upgrade-staleness.ps1`, whose negative control holds
  the `.bak` open with `FileShare.None` to reproduce the 2026-07-20 skipped swap.

  Why all that: skipping the build shipped the PREVIOUS delivery's binary while
  `LAUNCH OK`, `exe swapped` and `UPGRADE OK` all reported success. That happened
  delivering T202 — the installed release still reported `+9968a62d9`
  afterwards. **A delivery is still not done until you have READ that commit
  back** from `ghoztty +version`; the gates make a lie loud, not unnecessary.

  Escape hatches, both loud in the log: `-SkipBuild` (I already built it — the
  freshness check still runs) and `-AllowStaleStaging` (ship a commit that is
  not HEAD, e.g. a deliberate rollback). Acceptance:
  `test\win32\upgrade-staleness.ps1`.

- **Launch that upgrade through `scripts/launch-upgrade.ps1`, never with a
  hand-rolled `Start-Process`** (2026-07-30, T200). Call it IN-PROCESS from
  the turn's last tool call so the prompt binds as one string:

  ```powershell
  & D:\git\ghoztty\scripts\launch-upgrade.ps1 `
      -Prompt '/reset-context <verify this delivery…> Then read go.md and go'
  ```

  It writes the prompt to a file (never argv), starts the upgrade detached,
  and then WAITS for the upgrade script's first log line before reporting
  success — so a launch that dies fails in *this* turn, while someone is
  still watching. Exit 0 = confirmed running; anything else = the installed
  release was NOT upgraded, so do not report the delivery as done.

  **Give that tool call a long timeout** (T208): it now builds first, and a cold
  ReleaseFast build runs several minutes. A call that gets pushed to the
  background takes the "fails while someone is watching" guarantee with it. The
  cheap shape is to run the build in its own earlier tool call — the launcher's
  rebuild is then a no-op of a few seconds, and the build path still gets
  exercised, which `-SkipBuild` would skip.

  Why it exists: `Start-Process -ArgumentList @(…)` does not quote its
  elements, so a multi-word `-ResumePrompt` is re-tokenized into positional
  arguments. On 2026-07-30 that killed parameter binding *before* the
  script's first line — nothing logged, stderr thrown away with the hidden
  window — and the turn reported "upgrading now" over a delivery that never
  happened. The loop then sat dead for 45 minutes until the watchdog fired.
