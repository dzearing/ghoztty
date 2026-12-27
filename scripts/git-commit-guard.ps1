# Commit guard for a SHARED working tree (tracker T948).
#
# Two Claude windows are the normal arrangement on this box - the go-loop
# window plus an unmarked window filing tasks or auditing (go.md step 0 never
# closes the unmarked one). They share one working tree, which means they share
# one INDEX, and `git commit` commits the index rather than "my work".
#
# On 2026-08-17 that cost T850 its own commit: the loop window had staged
# exactly its eight paths and was composing the message when the other window
# committed with `-A`. Git did what it was told - it committed the index, which
# by then held both sets of changes - so a whole clipboard fix landed under a
# subject describing none of it, and it was pushed before anyone noticed. Three
# things break when that happens: the dashboard's activity feed describes the
# wrong change, `set-status -Commit <sha>` points a task at a misleading
# artifact, and an unfinished edit from the other window can ship.
#
# Two mechanisms, deliberately independent, because either one alone still
# loses:
#
#   PREVENT - an advisory lock held across the stage->commit window (seconds),
#             enforced on everybody else by the `pre-commit` hook in
#             scripts\githooks. The holder's own git children carry
#             GHOZTTY_COMMIT_LOCK_KEY and pass through; another session's commit
#             is REFUSED with the remedy in the message. A lock older than its
#             ttl is stale and is cleared rather than obeyed, so a crashed
#             holder cannot wedge the repo.
#
#   DETECT  - `commit` reads the finished commit back and proves it contains
#             ONLY the paths it was asked to commit. A session that bypasses
#             the hook (--no-verify, a git that ignores hooksPath, a hook that
#             was never installed) still cannot make this quiet: the swallow is
#             named, with the sha, before the turn moves on. Prevention that is
#             only as good as the other window's cooperation is not a gate.
#
# The commit itself uses an explicit PATHSPEC (`git commit -- <paths>`), which
# ignores whatever else is sitting in the shared index. That is what keeps the
# theft from running in the other direction as well.
#
# A pathspec commit takes the WORKING TREE content of its paths and ignores the
# index, which is exactly what makes it immune to the other window - and equally
# blind to an INDEX-ONLY change, such as a mode bit set with
# `git update-index --chmod=+x` (core.filemode is false on Windows, so that is
# the only way to record one). Since T2073 `commit` reads each requested path's
# index mode before committing and, when the commit recorded another, amends it
# from a private index inside the lock - so a new +x file lands 100755 (it used
# to land 100644 under "all requested", 651ab1bde), and a carry that fails is
# MODE LOST, exit 6, with nothing pushed. What it still cannot do is commit a
# change that is ONLY a mode (git says "nothing to commit"); it names that as
# MODE-ONLY CHANGE. For that one, hold the lock and commit the index yourself:
#
#   $k = 'modebit'
#   scripts\git-commit-guard.ps1 hold -Key $k
#   $env:GHOZTTY_COMMIT_LOCK_KEY = $k; git commit -m '...'
#   scripts\git-commit-guard.ps1 release -Force
#
# PUSHING IS PART OF COMMITTING (T1057). `commit` pushes by default and
# `-NoPush` is the way out, because the other arrangement is the one that
# failed: the rule "push immediately after every commit" is go.md step 4, it is
# what makes a commit visible to the other seat and survivable across a dead
# box, and with `-Push` as an opt-in it stayed honour-system - the user had to
# state it twice (2026-08-07, 2026-08-21). A rule restated is a rule not
# enforced. `unpushed` is the same question asked at a turn boundary, and it is
# wired into both ends of the turn: go-loop-exec.ps1's claim reports it, and
# parity-tasks.ps1's validate FAILS on it, so a finished task cannot be
# narrated over a commit that never left this machine.
#
# SYNC IS THE PULL, TOO (T2393). go.md says pull before starting, and a bare
# `git pull --rebase` refuses the moment a harness has left a guard stamp
# dirty - so turns reached for `--autostash`, which parks EVERYTHING dirty on
# refs/stash. That stack is shared by every worktree of this repo (lane A and
# lane B alike), and when the pop conflicts - a stamp the pull also moved -
# git leaves the entry there "for safety", where the next turn can pop it as
# its own. 66 hand-typed autostash pulls in lane A's reflog and four orphaned
# entries on 2026-11-05. `sync` is the pull with the same stamp park the push
# path uses (T2027), and nothing else dirty is ever moved; the repo's
# PreToolUse hook (scripts\hooks\deny-git-autostash.ps1) refuses the flag.
#
# A PULL THAT BROUGHT IN CODE IS COMPILED BEFORE IT IS PUSHED (T2190). On
# 2026-10-23 T2187's commit was built and tested on a tree without lane b's
# T2186; the rejected push pulled T2186 in by rebase (git merged it textually,
# no conflict), and the guard pushed a tree that did not compile. Now, when the
# pulled commits touch source (src/, pkg/, build.zig, build.zig.zon) AND the
# commits being pushed do too, the merged tree is built (the Debug win32 build
# plus the lib lane's -Dapp-runtime=none build, both into a scratch prefix
# under the git dir so a running zig-out exe cannot fail the install) before
# the second push. A red build leaves the commit LOCAL and exits 8 with REBASE
# BROKE THE BUILD naming the pulled commits. A pull with no source in it costs
# nothing. `-NoBuildCheck -Reason` is the hatch (a box with no zig); a box
# where zig is not on PATH says BUILD CHECK SKIPPED and pushes.
#
# Actions: install | status | hold | release | commit | verify | push | unpushed | sync
# Exit codes: 0 ok, 2 usage/error, 3 lock held by another session,
#             4 not the owner (release), 5 the commit contains foreign paths,
#             6 git refused the commit, 7 HEAD is ahead of its upstream,
#             8 a push-rebase pulled in source and the merged tree did not
#               build (the commit is left local, T2190).
#
#   powershell -NoProfile -File scripts\git-commit-guard.ps1 install
#   powershell -NoProfile -File scripts\git-commit-guard.ps1 commit `
#       -Paths 'src\apprt\win32\App.zig','docs\design\windows-parity-log.md' `
#       -MessageFile temp\msg.txt
param(
    [Parameter(Position = 0)]
    [ValidateSet('install', 'status', 'hold', 'release', 'commit', 'verify', 'push', 'unpushed', 'sync')]
    [string]$Action = 'status',

    [string]$Repo,
    # Where the lock lives. Defaults to <git-dir>\ghoztty-commit.lock, which is
    # per-worktree and never committed - the same scope as the index it guards.
    [string]$LockPath,
    [string[]]$Paths,
    [string]$Message,
    [string]$MessageFile,
    [string]$Sha,
    # Identifies the holder to a human reading a refusal. Not an identity check.
    [string]$Holder,
    # The token a child git must carry to be let through the hook. Generated per
    # hold; passed explicitly only by tests.
    [string]$Key,
    [int]$TtlSeconds = 0,
    # Kept so the documented `-Push` invocations that predate T1057 still bind;
    # pushing is the default now, so it asks for what already happens.
    [switch]$Push,
    # The explicit way NOT to push, which is the only way a commit is allowed to
    # stay on this box. It prints that it was used and why, so a turn that took
    # it can be explained rather than silently excused.
    [switch]$NoPush,
    # T2190: skip compiling the merged tree after a push-rebase that pulled in
    # source. Prints that it was taken, with -Reason.
    [switch]$NoBuildCheck,
    # T2190 test seam: a .ps1 run as the build check instead of zig
    # (`powershell -File <it> -Repo <repo>`); non-zero exit = the tree is broken.
    [string]$BuildCheckScript,
    # T2292 test seam: how long a pull that hit a busy index.lock waits for it
    # to go before retrying (default 30s).
    [int]$PullLockWaitSeconds = 30,
    [string]$Reason,
    [switch]$Force,
    [switch]$Json,
    [switch]$Quiet
)

$ErrorActionPreference = 'Stop'

if (-not $Repo) { $Repo = Split-Path -Parent $PSScriptRoot }
$hooksDir = Join-Path $PSScriptRoot 'githooks'
. (Join-Path $PSScriptRoot 'lib\StampMerge.ps1')

# How long a hold is honoured before the hook treats it as debris. The window it
# covers is a `git add` plus a `git commit`; 120s is two orders of magnitude of
# headroom over that, and short enough that a crashed holder blocks the other
# window for less time than it takes to notice.
$DefaultTtl = 120

function Fail([string]$msg, [int]$code) { Write-Output $msg; exit $code }

# Run git and answer with @{ Code; Out }.
#
# `& git ... 2>&1` under PowerShell 5.1 wraps every stderr LINE in an
# ErrorRecord, and with $ErrorActionPreference = 'Stop' that record is
# terminating - so `git add` printing its routine "LF will be replaced by CRLF"
# warning killed this script mid-commit on its first real use, with exit code 0
# in hand. Exit codes are the only failure signal here; stderr is text.
function Git-Run([string[]]$argList) {
    $prev = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $out = & git -C $Repo @argList 2>&1 | ForEach-Object { $_.ToString() } | Out-String
        return @{ Code = $LASTEXITCODE; Out = $out.Trim() }
    } finally { $ErrorActionPreference = $prev }
}

# Run git and answer with its non-empty stdout lines, stderr discarded.
# `& git ... 2>$null` is NOT enough under PS 5.1 + 'Stop': the stderr line is
# still turned into a terminating ErrorRecord before the redirect drops it, so
# a routine "CRLF will be replaced by LF" warning killed a merge commit
# (T4574, 2026-12-23). Same cure as Git-Run.
function Git-Lines([string[]]$argList) {
    $prev = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        return @(& git -C $Repo @argList 2>$null | Where-Object { $_ })
    } finally { $ErrorActionPreference = $prev }
}

function Get-GitDir {
    $d = & git -C $Repo rev-parse --absolute-git-dir 2>$null
    if ($LASTEXITCODE -ne 0 -or -not $d) { return $null }
    return ($d | Select-Object -First 1).Trim()
}

# A git that dies mid-write leaves an empty index.lock, and every git after it
# refuses with "File exists" until somebody removes it - which wedged lane b
# (2026-11-01 15:09) and lane a (2026-11-02 01:51) for hours each, both times at
# the guard's own commit, both times with no git left running. A lock is only
# live while the git that wrote it is: one that started no later than the lock
# was written. With none of those alive, an empty lock at least 10s old is
# debris, and the guard clears it rather than stopping the loop to ask.
$StaleIndexLockSeconds = 10

# The one verdict on .git/index.lock, shared by the clearer and by the refusal
# text (T1412): $null when there is no lock, else Stale (safe to clear) plus a
# Why that names the size, the age and any git that may still own it.
function Get-IndexLockState {
    $gd = Get-GitDir
    if (-not $gd) { return $null }
    $il = Join-Path $gd 'index.lock'
    $item = Get-Item -LiteralPath $il -ErrorAction SilentlyContinue
    if (-not $item) { return $null }
    $written = $item.LastWriteTime
    $age = [int][Math]::Floor(((Get-Date) - $written).TotalSeconds)
    $desc = "$($item.Length) bytes, written $($written.ToString('yyyy-MM-dd HH:mm:ss')) ($($age)s ago)"
    $s = @{ Path = $il; Stale = $false; Written = $written; Age = $age; Why = '' }
    if ($item.Length -ne 0) {
        $s.Why = "$desc - not empty, so a git may be mid-write; left alone"
        return $s
    }
    if ($age -lt $StaleIndexLockSeconds) {
        $s.Why = "$desc - younger than $($StaleIndexLockSeconds)s, so its git may still be running; left alone"
        return $s
    }
    $owners = @(Get-CimInstance Win32_Process -Filter "Name='git.exe'" -ErrorAction SilentlyContinue |
        Where-Object { $_.CreationDate -and $_.CreationDate -le $written.AddSeconds(1) })
    if ($owners.Count -gt 0) {
        $who = ($owners | Select-Object -First 3 | ForEach-Object {
            "pid $($_.ProcessId) started $($_.CreationDate.ToString('HH:mm:ss'))" }) -join ', '
        $s.Why = "$desc - a git that started before it is still running ($who); left alone"
        return $s
    }
    $s.Stale = $true
    $s.Why = "$desc - empty, and no git from then still running"
    return $s
}

function Clear-StaleIndexLock {
    $s = Get-IndexLockState
    if (-not $s -or -not $s.Stale) { return }
    Remove-Item -LiteralPath $s.Path -Force -ErrorAction SilentlyContinue
    if (-not (Test-Path -LiteralPath $s.Path)) {
        "note: cleared a stale index.lock (empty, written $($s.Written.ToString('yyyy-MM-dd HH:mm:ss')), no git from then still running)"
    }
}

# Printed under a failed git step: git's own advice ("another git process seems
# to be running... remove the file manually") names neither the age nor a
# holder, and two turns each deleted the file by hand on that text alone.
function Show-IndexLockDiagnosis {
    $s = Get-IndexLockState
    if (-not $s) { return }
    "  index.lock: $($s.Why)"
}

# A pull that stops part-way (T2292). On 2026-10-25 lane b's push-rejected
# `pull --rebase` hit lane A's index.lock between two picks: the rebase stopped
# with the pick rescheduled, the guard exited 6, and the shared tree sat
# mid-rebase with a stale CHERRY_PICK_HEAD - so the next commit, from EITHER
# window, failed with "cannot do a partial commit during a cherry-pick". The
# pull path now never leaves the tree mid-operation: a busy lock is waited out
# and the stopped rebase is finished (`rebase --continue`) or aborted and the
# pull run again; any failure it cannot recover - a real conflict included - is
# ABORTED, back to the pre-pull HEAD with the commit local, and says so.
$PullLockAttempts = 3

function Test-IndexLockFailure([string]$out) {
    return ($out -match "index\.lock'?: File exists|Another git process seems to be running|Unable to create '[^']*\.lock'")
}

# What a stopped pull left behind, or $null when the tree is not mid-anything.
function Get-InterruptedOp {
    $gd = Get-GitDir
    if (-not $gd) { return $null }
    if ((Test-Path (Join-Path $gd 'rebase-merge')) -or (Test-Path (Join-Path $gd 'rebase-apply'))) { return 'rebase' }
    if (Test-Path (Join-Path $gd 'MERGE_HEAD')) { return 'merge' }
    if (Test-Path (Join-Path $gd 'CHERRY_PICK_HEAD')) { return 'cherry-pick' }
    return $null
}

# Wait for a live index.lock to go away; a stale one is cleared on the way.
function Wait-IndexLockGone([int]$seconds) {
    $deadline = (Get-Date).AddSeconds($seconds)
    while ($true) {
        Clear-StaleIndexLock | Out-Null
        if (-not (Get-IndexLockState)) { return $true }
        if ((Get-Date) -ge $deadline) { return $false }
        Start-Sleep -Milliseconds 500
    }
}

# Back out of whatever the pull stopped in. Returns Ok (the tree is no longer
# mid-operation) and Lines.
function Exit-InterruptedOp([string]$op) {
    $lines = @()
    Wait-IndexLockGone $PullLockWaitSeconds | Out-Null
    switch ($op) {
        'rebase' { $a = Git-Run @('rebase', '--abort') }
        'merge' { $a = Git-Run @('merge', '--abort') }
        'cherry-pick' { $a = Git-Run @('cherry-pick', '--abort') }
        default { $a = @{ Code = 0; Out = '' } }
    }
    # The 2026-10-25 shape: rebase-merge gone, CHERRY_PICK_HEAD left over. No
    # sequencer owns it any more, so the ref alone is what blocks a commit.
    $gd = Get-GitDir
    if ($gd -and (Test-Path (Join-Path $gd 'CHERRY_PICK_HEAD')) -and -not (Test-Path (Join-Path $gd 'rebase-merge')) -and
        -not (Test-Path (Join-Path $gd 'sequencer'))) {
        Git-Run @('update-ref', '-d', 'CHERRY_PICK_HEAD') | Out-Null
        $lines += '  removed a stale CHERRY_PICK_HEAD no operation owned'
    }
    $left = Get-InterruptedOp
    if ($left) {
        $lines += "  STILL MID-$($left.ToUpper()): git $op --abort did not undo it (exit $($a.Code)): $($a.Out)"
        Show-IndexLockDiagnosis | ForEach-Object { $lines += $_ }
        return @{ Ok = $false; Lines = $lines }
    }
    return @{ Ok = $true; Lines = $lines }
}

function Invoke-RecoveringPull([string[]]$pullArgs) {
    $lines = @()
    $preHead = (Git-Run @('rev-parse', '--short', 'HEAD')).Out
    $pull = @{ Code = 1; Out = '' }
    for ($attempt = 1; $attempt -le $PullLockAttempts; $attempt++) {
        Clear-StaleIndexLock | ForEach-Object { $lines += $_ }
        $pull = Git-Run $pullArgs
        if ($pull.Code -eq 0) { return @{ Code = 0; Out = $pull.Out; Lines = $lines } }
        $op = Get-InterruptedOp
        if (-not (Test-IndexLockFailure $pull.Out)) { break }
        $lines += "pull hit a busy index.lock (attempt $attempt of $PullLockAttempts) - waiting it out (T2292)"
        Wait-IndexLockGone $PullLockWaitSeconds | Out-Null
        if ($op -eq 'rebase') {
            $prevEditor = $env:GIT_EDITOR
            $env:GIT_EDITOR = 'true'
            try { $c = Git-Run @('rebase', '--continue') } finally { $env:GIT_EDITOR = $prevEditor }
            if ($c.Code -eq 0 -and -not (Get-InterruptedOp)) {
                $lines += '  the stopped rebase FINISHED on rebase --continue'
                return @{ Code = 0; Out = ($pull.Out + "`n" + $c.Out); Lines = $lines }
            }
            $lines += '  rebase --continue could not finish it - aborting and pulling again'
            $pull.Out = $pull.Out + "`n" + $c.Out
        }
        $op = Get-InterruptedOp
        if ($op) {
            $x = Exit-InterruptedOp $op
            foreach ($l in @($x.Lines)) { $lines += $l }
            if (-not $x.Ok) { return @{ Code = $pull.Code; Out = $pull.Out; Lines = $lines } }
        }
    }
    # Unrecoverable: never hand the shared tree back mid-operation.
    $op = Get-InterruptedOp
    if ($op) {
        $x = Exit-InterruptedOp $op
        foreach ($l in @($x.Lines)) { $lines += $l }
        if ($x.Ok) {
            $now = (Git-Run @('rev-parse', '--short', 'HEAD')).Out
            $lines += "PULL ABORTED: the $op stopped and was undone - HEAD is back at $now (was $preHead before the pull); nothing pulled, the commit is local (T2292)"
            if ($now -ne $preHead) { $lines += "  WARNING: HEAD $now is not the pre-pull $preHead" }
            $lines += '  resolve it by hand (git pull --rebase, fix, git rebase --continue), then: scripts\git-commit-guard.ps1 push'
        }
    }
    return @{ Code = $pull.Code; Out = $pull.Out; Lines = $lines }
}

function Get-LockPath {
    if ($LockPath) { return $LockPath }
    $g = Get-GitDir
    if (-not $g) { return $null }
    return (Join-Path $g 'ghoztty-commit.lock')
}

function Read-Lock([string]$path) {
    if (-not $path -or -not (Test-Path -LiteralPath $path)) { return $null }
    $h = @{}
    foreach ($line in (Get-Content -LiteralPath $path)) {
        if ($line -match '^([a-z]+)=(.*)$') { $h[$matches[1]] = $matches[2] }
    }
    if (-not $h.ContainsKey('key')) { return $null }
    if (-not $h.ContainsKey('ttl')) { $h['ttl'] = "$DefaultTtl" }
    $h['age'] = [int]([DateTimeOffset]::UtcNow.ToUnixTimeSeconds() - [int]$h['epoch'])
    $h['stale'] = ($h['age'] -lt 0 -or $h['age'] -gt [int]$h['ttl'])
    return $h
}

function Write-Lock([string]$path, [string]$key, [string]$holder, [int]$ttl) {
    $epoch = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
    $lines = @(
        "key=$key",
        "holder=$holder",
        "pid=$PID",
        "epoch=$epoch",
        "ttl=$ttl",
        "iso=$((Get-Date).ToString('o'))"
    )
    $dir = Split-Path -Parent $path
    if ($dir -and -not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Force $dir | Out-Null }
    # LF + no BOM: the reader is a POSIX sh hook.
    [System.IO.File]::WriteAllText($path, (($lines -join "`n") + "`n"), (New-Object System.Text.UTF8Encoding $false))
}

function Default-Holder {
    $who = if ($env:GHOZTTY_PANE_ID) { "pane $env:GHOZTTY_PANE_ID" } else { "pid $PID" }
    return "$who ($env:USERNAME)"
}

# Repo-relative, forward slashes, no trailing slash - the shape `git show
# --name-only` answers in, so the two sets can be compared as strings.
function Normalize-Path([string]$p) {
    $s = $p.Trim() -replace '\\', '/'
    $rootFwd = ($Repo -replace '\\', '/').TrimEnd('/')
    if ($s -like "$rootFwd/*") { $s = $s.Substring($rootFwd.Length + 1) }
    return $s.TrimEnd('/')
}

# `powershell -File script.ps1 -Paths a,b,c` hands the whole list over as ONE
# string - -File binds every argument as text and never splits an array - so a
# comma-separated list is split here rather than silently becoming one absurd
# pathspec. Both spellings (repeated -Paths, or one comma-separated string) mean
# the same thing.
function Expand-Paths([string[]]$raw) {
    return @($raw | ForEach-Object { $_ -split ',' } | ForEach-Object { Normalize-Path $_ } | Where-Object { $_ })
}

# Where this branch stands against the thing it is supposed to be shared
# through. Kind is one of:
#   ok          - there is an upstream; Count says how far ahead HEAD is
#   no-upstream - the branch has never been pushed anywhere, so every commit on
#                 it is local-only. Not a lesser problem than being ahead: it is
#                 the same problem with a longer tail.
#   detached    - mid-rebase / a checked-out sha. Nothing to push, nothing to say.
#   no-repo     - caller's problem.
#
# Every git call here goes through Git-Run, and both reasons are traps this
# script has already been bitten by. `& git ... 2>$null` does NOT protect
# against $ErrorActionPreference = 'Stop' - a git that writes to stderr (asking
# for the upstream of a branch that has none does exactly that) still raises a
# terminating NativeCommandError. And `| Select-Object -First 1` tears the
# pipeline down before git exits, so the $LASTEXITCODE read afterwards belongs
# to a killed process: that alone made a branch with a perfectly good upstream
# report as having none.
function Get-PushState {
    $b = Git-Run @('symbolic-ref', '--quiet', '--short', 'HEAD')
    if ($b.Code -ne 0 -or -not $b.Out) {
        $inside = Git-Run @('rev-parse', '--is-inside-work-tree')
        if ($inside.Code -ne 0) { return @{ Kind = 'no-repo' } }
        return @{ Kind = 'detached'; Branch = ''; Upstream = ''; Count = 0 }
    }
    $branch = ($b.Out -split "`r?`n")[0].Trim()
    $u = Git-Run @('rev-parse', '--abbrev-ref', '--symbolic-full-name', '@{upstream}')
    if ($u.Code -ne 0 -or -not $u.Out) {
        return @{ Kind = 'no-upstream'; Branch = $branch; Upstream = ''; Count = 0 }
    }
    $up = ($u.Out -split "`r?`n")[0].Trim()
    $c = Git-Run @('rev-list', '--count', "$up..HEAD")
    $n = 0
    if ($c.Code -eq 0) { [int]::TryParse((($c.Out -split "`r?`n")[0].Trim()), [ref]$n) | Out-Null }
    $subjects = @()
    if ($n -gt 0) {
        $l = Git-Run @('log', '--oneline', '--no-decorate', '-n', '8', "$up..HEAD")
        if ($l.Code -eq 0) { $subjects = @($l.Out -split "`r?`n" | Where-Object { $_.Trim() }) }
    }
    return @{ Kind = 'ok'; Branch = $branch; Upstream = $up; Count = $n; Subjects = $subjects }
}

# The state as the lines a human acts on: @{ Ok; Lines }. A function that both
# printed and answered would be unusable here - PowerShell folds everything a
# function writes into its return value, so `$ok = Report ...` would swallow the
# very lines the report exists to show.
function Get-PushReport($st) {
    $lines = @()
    switch ($st.Kind) {
        'detached' { return @{ Ok = $true; Lines = @('push check skipped (detached HEAD - nothing to push)') } }
        'no-upstream' {
            $lines += "UNPUSHED WORK: branch $($st.Branch) has no upstream - nothing on it has ever been shared."
            $lines += "  (set one and push: git -C $Repo push -u origin $($st.Branch))"
            return @{ Ok = $false; Lines = $lines }
        }
        'ok' {
            if ($st.Count -eq 0) { return @{ Ok = $true; Lines = @("push clean ($($st.Branch) == $($st.Upstream))") } }
            $lines += "UNPUSHED WORK: $($st.Count) commit(s) on $($st.Branch) are not on $($st.Upstream):"
            foreach ($s in $st.Subjects) { $lines += "  $s" }
            $lines += "  (go.md step 4: every commit is pushed, mid-task ones included - an unpushed commit is"
            $lines += "   invisible to the other seat and dies with the box. Push them:"
            $lines += "   powershell -NoProfile -File scripts\git-commit-guard.ps1 push)"
            return @{ Ok = $false; Lines = $lines }
        }
    }
    return @{ Ok = $true; Lines = @() }
}

# Push, and treat the one recoverable failure as recoverable: a rejected push
# means somebody else moved the branch, which go.md step 4 answers with
# pull/rebase and push again. Deliberately NO autostash - the working tree is
# shared with the other Claude window, and quietly stashing its half-written
# edits to get a push through is a worse outcome than saying the push is stuck.
# Narration comes back in Lines rather than being written here, for the same
# reason Get-PushReport does not print: a bare string inside a function is not
# output, it is part of the RETURN VALUE, and one stray line turns the result
# hashtable into an array whose .Ok is a collection. That shape "worked" by
# accident on the first run of this code.
# The push names its destination instead of leaning on push.default (T1986).
# Loop lane B lives in its own worktree, and git will not check out one branch in
# two worktrees, so lane B works on a local branch (lane-b) that TRACKS
# origin/users/dzearing/windows-amd64. A bare `git push` under the default
# push.default=simple refuses that outright ("the upstream branch of your
# current branch does not match the name of your current branch"), so every
# lane B commit would have stayed on the box. `<remote> HEAD:<merge ref>` is
# what simple does when the names match, so lane A pushes exactly as before; a
# branch with no upstream keeps the bare push and its own error.
function Get-PushArgs {
    $b = Git-Run @('symbolic-ref', '--quiet', '--short', 'HEAD')
    if ($b.Code -ne 0 -or -not $b.Out) { return @('push') }
    $branch = ($b.Out -split "`r?`n")[0].Trim()
    $r = Git-Run @('config', '--get', "branch.$branch.remote")
    $m = Git-Run @('config', '--get', "branch.$branch.merge")
    if ($r.Code -ne 0 -or $m.Code -ne 0 -or -not $r.Out -or -not $m.Out) { return @('push') }
    $remote = ($r.Out -split "`r?`n")[0].Trim()
    $merge = ($m.Out -split "`r?`n")[0].Trim()
    if ($remote -eq '.' -or -not $merge.StartsWith('refs/heads/')) { return @('push') }
    return @('push', $remote, "HEAD:$merge")
}

# Where this checkout's per-clone config lives (T2036). Every worktree of one
# repository shares ONE .git/config, so a `config --local` write from lane B's
# tree is read by lane A's commits too: the last lane to claim armed ITS hooks
# for both. A linked worktree is told apart from the main one by its git dir.
function Get-WorktreeScope {
    $g = Git-Run @('rev-parse', '--path-format=absolute', '--absolute-git-dir')
    $c = Git-Run @('rev-parse', '--path-format=absolute', '--git-common-dir')
    if ($g.Code -ne 0 -or $c.Code -ne 0 -or -not $g.Out -or -not $c.Out) { return $null }
    $gd = (($g.Out -split "`r?`n")[0].Trim() -replace '\\', '/').TrimEnd('/')
    $cd = (($c.Out -split "`r?`n")[0].Trim() -replace '\\', '/').TrimEnd('/')
    $mainRoot = $null
    if ((Split-Path -Leaf $cd) -eq '.git') { $mainRoot = Split-Path -Parent $cd }
    return @{ Linked = ($gd -ne $cd); MainRoot = $mainRoot }
}

function Test-SameConfigValue([string]$a, [string]$b) {
    if (-not $a -or -not $b) { return $false }
    return (($a -replace '\\', '/').TrimEnd('/') -ieq ($b -replace '\\', '/').TrimEnd('/'))
}

function Get-ConfigValue([string[]]$scope, [string]$key) {
    $r = Git-Run (@('config') + $scope + @('--get', $key))
    if ($r.Code -ne 0 -or -not $r.Out) { return $null }
    return ($r.Out -split "`r?`n")[0].Trim()
}

# Write one per-checkout value so that it governs THIS worktree and no other
# (T2036): into the worktree's own config.worktree, which git reads after the
# shared file. The shared value stays the default for a worktree nobody armed,
# so it is the MAIN worktree's: the main worktree writes it, and a linked one
# that finds its own value there - the pre-T2036 shape - hands it back to the
# main tree's ($mainWant) or removes it when the main tree has none. Then the
# EFFECTIVE value is read back, since a write that does not govern is the
# failure this exists to end. Answers @{ Ok; Changed; Effective }.
function Install-OwnConfig([string]$key, [string]$want, [string]$mainWant) {
    $sc = Get-WorktreeScope
    if (-not $sc) { return @{ Ok = $false; Changed = $false; Effective = $null } }
    $changed = $false
    if ((Get-ConfigValue @('--local') 'extensions.worktreeConfig') -ne 'true') {
        $e = Git-Run @('config', '--local', 'extensions.worktreeConfig', 'true')
        if ($e.Code -ne 0) { return @{ Ok = $false; Changed = $false; Effective = $null } }
        $changed = $true
    }
    if (-not (Test-SameConfigValue (Get-ConfigValue @('--worktree') $key) $want)) {
        $w = Git-Run @('config', '--worktree', $key, $want)
        if ($w.Code -ne 0) { return @{ Ok = $false; Changed = $changed; Effective = $null } }
        $changed = $true
    }
    $shared = Get-ConfigValue @('--local') $key
    if (-not $sc.Linked) {
        if (-not (Test-SameConfigValue $shared $want)) {
            $null = Git-Run @('config', '--local', $key, $want); $changed = $true
        }
    } elseif ((Test-SameConfigValue $shared $want) -and -not (Test-SameConfigValue $shared $mainWant)) {
        # (A value both trees agree on - the driver's name - is nobody's to hand back.)
        if ($mainWant) { $null = Git-Run @('config', '--local', $key, $mainWant) }
        else { $null = Git-Run @('config', '--local', '--unset-all', $key) }
        $changed = $true
    }
    $eff = Get-ConfigValue @() $key
    return @{ Ok = (Test-SameConfigValue $eff $want); Changed = $changed; Effective = $eff }
}

# The main worktree's copy of a file of ours, or $null when it has none (a
# fixture repo, a main tree on a branch without the script).
function Get-MainTreeFile([string]$relative) {
    $sc = Get-WorktreeScope
    if (-not $sc -or -not $sc.MainRoot) { return $null }
    $f = Join-Path $sc.MainRoot $relative
    if (Test-Path -LiteralPath $f) { return $f }
    return $null
}

function Get-StampDriverCommand([string]$driverScript) {
    # Single quotes: git runs the driver through sh, which strips them, while
    # PS 5.1 silently drops embedded DOUBLE quotes on the way to git config.
    $p = $driverScript -replace '\\', '/'
    return "powershell -NoProfile -ExecutionPolicy Bypass -File '$p' %O %A %B"
}

# Register the stamp merge driver for this checkout (T2027) and answer with the
# line to print, or $null on failure. The path is absolute for the reason
# core.hooksPath's is: a driver resolved against the wrong cwd is a driver that
# silently is not there, and git runs it from wherever it is. Per worktree since
# T2036, for the same reason too: the shared entry named whichever lane last
# claimed, so one lane merged with the other lane's driver.
function Install-StampMergeDriver {
    $driverScript = (Join-Path $PSScriptRoot 'stamp-merge.ps1') -replace '\\', '/'
    $want = Get-StampDriverCommand $driverScript
    $mainFile = Get-MainTreeFile 'scripts\stamp-merge.ps1'
    $mainWant = if ($mainFile) { Get-StampDriverCommand $mainFile } else { $null }
    $name = 'keep the newer guard stamp (T2027)'
    $n = Install-OwnConfig 'merge.ghoztty-stamp.name' $name $name
    $d = Install-OwnConfig 'merge.ghoztty-stamp.driver' $want $mainWant
    if (-not $n.Ok -or -not $d.Ok) { return $null }
    if (-not $n.Changed -and -not $d.Changed) { return 'stamp merge driver registered (already set)' }
    return "stamp merge driver registered (merge.ghoztty-stamp -> $driverScript)"
}

# The other half of T2027: `pull --rebase` refuses ANY dirty tracked file, and a
# harness run leaves its stamp dirty until somebody commits it. When the only
# thing between the rejected push and its rebase is guard stamps - files a
# script wrote, not anybody's half-written edit - they are parked in memory,
# reset to HEAD, and put back after the rebase under the same keep-the-newer
# rule the merge driver applies. Anything else dirty is NOT touched: the
# no-autostash rule above stands for every file a person or the other window
# might be editing, and the pull refuses exactly as it did before.
function Get-StampPark([switch]$AnyDirty) {
    # Not Git-Run: its Trim() eats the leading blank of the first `XY path`
    # line (" M ..."), and the column-3 path slice below then loses a letter.
    $prev = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $stLines = @(& git -C $Repo status --porcelain --untracked-files=all 2>$null)
        $stCode = $LASTEXITCODE
    } finally { $ErrorActionPreference = $prev }
    if ($stCode -ne 0) { return @() }
    $park = @()
    foreach ($line in $stLines) {
        if (-not $line -or $line.Length -le 3) { continue }
        $path = $line.Substring(3).Trim().Trim('"')
        $xy = $line.Substring(0, 2)
        if (Test-StampPath $path) {
            $full = Join-Path $Repo $path
            $bytes = $null
            if (Test-Path -LiteralPath $full) { $bytes = [System.IO.File]::ReadAllBytes($full) }
            $park += [pscustomobject]@{ Path = $path; Full = $full; Bytes = $bytes; Untracked = ($xy -eq '??') }
            continue
        }
        # Untracked non-stamp files never block a rebase; a tracked edit does,
        # and it is not ours to move.
        if ($xy -ne '??' -and -not $AnyDirty) { return @() }
    }
    return $park
}

function Restore-StampPark($park) {
    $lines = @()
    foreach ($p in @($park)) {
        if ($null -eq $p.Bytes) { continue }   # deleted locally: the rebase's answer stands
        $now = $null
        if (Test-Path -LiteralPath $p.Full) { $now = [System.IO.File]::ReadAllText($p.Full, [System.Text.Encoding]::UTF8) }
        $mine = [System.Text.Encoding]::UTF8.GetString($p.Bytes)
        $keepMine = $true
        if ($null -ne $now) { $keepMine = ((Select-NewerStamp $now $mine) -ne 'ours') }
        if ($keepMine) {
            [System.IO.File]::WriteAllBytes($p.Full, $p.Bytes)
            $lines += "  stamp kept (this lane's is newer): $($p.Path)"
        } else {
            $lines += "  stamp dropped (the pulled one is newer): $($p.Path)"
        }
    }
    return $lines
}

# How many merge commits the unpushed range holds (T2256). A plain
# `pull --rebase` drops a merge and replays every commit it brought in, so a
# main merge raced by the other lane came back as main's commits re-applied one
# by one (it stopped on a conflict at c2057a810 during T2249; had it applied
# cleanly the merge-base with main would never have moved, and the next intake
# would re-merge the same commits). `--rebase=merges` is no answer either: it
# re-runs the merge and throws its conflict resolutions away. So a range with a
# merge in it is answered by a MERGE pull, which keeps the merge commit - and
# every resolution in it - byte for byte. No upstream reads as 0: the plain
# rebase path stands, with its own error.
function Get-UnpushedMergeCount {
    $r = Git-Run @('rev-list', '--merges', '--count', '@{u}..HEAD')
    if ($r.Code -ne 0 -or -not $r.Out) { return 0 }
    $n = 0
    if ([int]::TryParse((($r.Out -split "`r?`n")[0].Trim()), [ref]$n)) { return $n }
    return 0
}

# The shas in .git/MERGE_HEAD (one per merged head; several for an octopus), or
# an empty list when no merge is in progress (T2047).
function Get-MergeHeads {
    $gd = Get-GitDir
    if (-not $gd) { return @() }
    $mh = Join-Path $gd 'MERGE_HEAD'
    if (-not (Test-Path -LiteralPath $mh)) { return @() }
    return @(Get-Content -LiteralPath $mh | ForEach-Object { $_.Trim() } | Where-Object { $_ -match '^[0-9a-f]{7,64}$' })
}

# Every path the merge brings in: what each merged head changed since its
# merge-base with HEAD. A resolved conflict is in this set too, since both
# sides touched it. This is the set a merge commit may contain without being
# asked for by -Paths.
function Get-MergeBroughtPaths([string[]]$heads) {
    $set = New-Object 'System.Collections.Generic.HashSet[string]'
    foreach ($h in $heads) {
        foreach ($p in @(Git-Lines @('diff','--name-only','--no-renames',"HEAD...$h"))) {
            [void]$set.Add($p)
        }
    }
    return @($set)
}

# Paths that can change whether the tree compiles (T2190).
function Test-SourcePath([string]$p) {
    return ($p -match '^(src|pkg)/' -or $p -match '^build\.zig(\.zon)?$')
}

function Get-RangePaths([string]$from, [string]$to) {
    $r = Git-Run @('diff', '--name-only', '--no-renames', $from, $to)
    if ($r.Code -ne 0 -or -not $r.Out) { return @() }
    return @($r.Out -split "`r?`n" | ForEach-Object { $_.Trim() } | Where-Object { $_ })
}

# After a rejected push's pull: did it bring source in beside our own source
# change, and if so does the merged tree still build? @{ Ok; Lines; Broken }.
# Ok=$false only for a build that ran and failed; anything the check cannot
# ask (no upstream, no zig) is said and passed.
function Invoke-PostPullBuildCheck([string]$preHead) {
    $lines = @()
    $up = Git-Run @('rev-parse', '@{u}')
    if ($up.Code -ne 0 -or -not $up.Out -or -not $preHead) {
        return @{ Ok = $true; Broken = $false; Lines = @('BUILD CHECK SKIPPED: could not read the pulled range') }
    }
    $upNew = ($up.Out -split "`r?`n")[0].Trim()
    $mb = Git-Run @('merge-base', $preHead, $upNew)
    if ($mb.Code -ne 0 -or -not $mb.Out) {
        return @{ Ok = $true; Broken = $false; Lines = @('BUILD CHECK SKIPPED: no merge-base for the pulled range') }
    }
    $base = ($mb.Out -split "`r?`n")[0].Trim()
    $theirSrc = @(Get-RangePaths $base $upNew | Where-Object { Test-SourcePath $_ })
    $ourSrc = @(Get-RangePaths $base $preHead | Where-Object { Test-SourcePath $_ })
    if ($theirSrc.Count -eq 0 -or $ourSrc.Count -eq 0) {
        return @{ Ok = $true; Broken = $false; Lines = $lines }
    }
    $pulled = Git-Run @('log', '--no-merges', '--format=%h %s', "$base..$upNew", '--', 'src', 'pkg', 'build.zig', 'build.zig.zon')
    $pulledLines = @($pulled.Out -split "`r?`n" | Where-Object { $_.Trim() })
    if ($NoBuildCheck) {
        $why = if ($Reason) { $Reason } else { 'no reason given' }
        $lines += "BUILD CHECK SKIPPED (-NoBuildCheck): $why - the pull brought in $($pulledLines.Count) source commit(s) and the merged tree was not compiled"
        return @{ Ok = $true; Broken = $false; Lines = $lines }
    }
    $lines += "the pull brought in source ($($theirSrc.Count) file(s), $($pulledLines.Count) commit(s)) beside this commit's own - building the merged tree before pushing (T2190)"
    $gd = Get-GitDir
    if (-not $gd) { $gd = $env:TEMP }
    $work = Join-Path $gd 'ghoztty-buildcheck'
    New-Item -ItemType Directory -Force -Path $work | Out-Null
    $log = Join-Path $work 'build.log'
    $prev = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    $code = 0
    try {
        if ($BuildCheckScript) {
            $o = @(& powershell -NoProfile -ExecutionPolicy Bypass -File $BuildCheckScript -Repo $Repo 2>&1 | ForEach-Object { $_.ToString() })
            $code = $LASTEXITCODE
            Set-Content -LiteralPath $log -Value $o -Encoding utf8
        } else {
            if (-not (Get-Command zig -ErrorAction SilentlyContinue)) {
                $lines += 'BUILD CHECK SKIPPED: zig is not on PATH - the merged tree was not compiled'
                return @{ Ok = $true; Broken = $false; Lines = $lines }
            }
            $cache = $env:ZIG_GLOBAL_CACHE_DIR
            if (-not $cache) { $cache = (Split-Path -Qualifier $Repo) + '\zig-global-cache' }
            $steps = @(
                @('build', '-Dapp-runtime=win32', '-Doptimize=Debug', '--prefix', (Join-Path $work 'win32')),
                @('build', '-Dapp-runtime=none', '--prefix', (Join-Path $work 'lib'))
            )
            Set-Content -LiteralPath $log -Value '' -Encoding utf8
            $saved = $env:ZIG_GLOBAL_CACHE_DIR
            $env:ZIG_GLOBAL_CACHE_DIR = $cache
            # T2944: a build slot, so a timing run on the box waits for this
            # compile. Loaded here, not at the top: no other verb needs it.
            $slot = $null
            $ml = Join-Path $PSScriptRoot 'lib\MachineLock.ps1'
            if (Test-Path -LiteralPath $ml) { . $ml; $slot = Enter-BuildSlot -Label "commit guard build check ($(Split-Path -Leaf $Repo))" }
            Push-Location -LiteralPath $Repo
            try {
                foreach ($s in $steps) {
                    Add-Content -LiteralPath $log -Value ("> zig " + ($s -join ' ')) -Encoding utf8
                    $o = @(& zig @s 2>&1 | ForEach-Object { $_.ToString() })
                    $code = $LASTEXITCODE
                    if ($o.Count -gt 0) { Add-Content -LiteralPath $log -Value $o -Encoding utf8 }
                    if ($code -ne 0) { break }
                }
            } finally { Pop-Location; $env:ZIG_GLOBAL_CACHE_DIR = $saved; if ($slot) { Exit-BuildSlot $slot } }
        }
    } finally { $ErrorActionPreference = $prev }
    if ($code -eq 0) {
        $lines += '  merged tree builds - pushing'
        return @{ Ok = $true; Broken = $false; Lines = $lines }
    }
    $lines += "REBASE BROKE THE BUILD: the merged tree does not compile (exit $code) - NOT pushed; the commit stays local"
    $lines += '  pulled source commits:'
    foreach ($l in $pulledLines) { $lines += "    $l" }
    $lines += "  build log: $log"
    $tail = @(Get-Content -LiteralPath $log -ErrorAction SilentlyContinue | Where-Object { $_.Trim() } | Select-Object -Last 25)
    foreach ($t in $tail) { $lines += "    | $t" }
    $lines += '  fix the merge on top of this commit, commit that through the guard, and it pushes both'
    return @{ Ok = $false; Broken = $true; Lines = $lines }
}

function Invoke-PushWithRebase {
    $lines = @()
    $preHead = (Git-Run @('rev-parse', 'HEAD')).Out
    $pushArgs = Get-PushArgs
    $res = Git-Run $pushArgs
    if ($res.Code -eq 0) { return @{ Ok = $true; Out = $res.Out; Rebased = $false; Merged = $false; Lines = $lines } }
    if ($res.Out -notmatch 'non-fast-forward|fetch first|Updates were rejected|behind its remote') {
        return @{ Ok = $false; Out = $res.Out; Rebased = $false; Merged = $false; Lines = $lines }
    }
    $merges = Get-UnpushedMergeCount
    if ($merges -gt 0) {
        $lines += "push rejected (the branch moved under us) - pulling with a MERGE, because the unpushed range holds $merges merge commit(s) a rebase would flatten (T2256)"
    } else {
        $lines += 'push rejected (the branch moved under us) - pulling with rebase, per go.md step 4'
    }
    $pr = Invoke-ParkedPull $(if ($merges -gt 0) { 'merge' } else { 'rebase' })
    foreach ($l in @($pr.Lines)) { $lines += $l }
    if (-not $pr.Ok) {
        if ($merges -gt 0) {
            return @{ Ok = $false; Rebased = $false; Merged = $true; Lines = $lines
                Out = ("push was rejected and the merge pull did not complete (git merge --abort undoes it):`n" + $pr.Out) }
        }
        return @{ Ok = $false; Rebased = $true; Merged = $false; Lines = $lines
            Out = ("push was rejected and the rebase did not run:`n" + $pr.Out) }
    }
    $bc = Invoke-PostPullBuildCheck $preHead
    foreach ($l in @($bc.Lines)) { $lines += $l }
    if (-not $bc.Ok) {
        return @{ Ok = $false; BuildBroken = $true; Rebased = ($merges -eq 0); Merged = ($merges -gt 0); Lines = $lines
            Out = 'the merged tree did not build, so it was not pushed (T2190)' }
    }
    $res2 = Git-Run $pushArgs
    return @{ Ok = ($res2.Code -eq 0); Out = $res2.Out; Rebased = ($merges -eq 0); Merged = ($merges -gt 0); Lines = $lines }
}

# The pull itself, shared by the rejected-push path above and by `sync`
# (T2393): dirty guard stamps are parked in memory and put back under the
# keep-the-newer rule; any other dirty tracked file makes git refuse, and is
# left exactly where it was. Never an autostash - see the header.
# Mode 'ff' (sync with nothing unpushed) is the gentlest: a fast-forward leaves
# every dirty file that the incoming commits do not touch exactly as it is, and
# refuses without touching anything when one of them does - so the turn's own
# claimed task file, or the other window's edit, never blocks it.
# T3128: a rebase gives every unpushed commit a new sha, and a sha already
# written into a card (`set-status -Commit`) then names a commit origin never
# gets - T3002's fix push failed, and the NEXT commit's push rebased it from
# df8142975 to 5a7fa1191. So the rebase names each rewrite. Matched on author
# time + subject, which a rebase keeps; a commit upstream already had is
# dropped by the rebase and named as such.
function Get-UnpushedCommits {
    $r = Git-Run @('log', '--reverse', '--format=%h%x09%at%x09%s', '@{u}..HEAD')
    if ($r.Code -ne 0) { return @() }
    foreach ($ln in @("$($r.Out)" -split "`r?`n" | Where-Object { $_ })) {
        $f = $ln -split "`t", 3
        if ($f.Count -eq 3) { [pscustomobject]@{ Sha = $f[0]; Key = "$($f[1])`t$($f[2])"; Subject = $f[2] } }
    }
}

function Get-RewriteLines($before, $after) {
    $out = @()
    foreach ($b in @($before)) {
        $a = @($after | Where-Object { $_.Key -eq $b.Key }) | Select-Object -First 1
        $subj = if ($b.Subject.Length -gt 70) { $b.Subject.Substring(0, 67) + '...' } else { $b.Subject }
        if ($a) {
            if ($a.Sha -ne $b.Sha) { $out += "  REWROTE $($b.Sha) -> $($a.Sha) $subj" }
        } else {
            $out += "  REWROTE $($b.Sha) -> (dropped; upstream already had it) $subj"
        }
    }
    if ($out.Count -gt 0) {
        $out += '  a card that recorded an old sha above with set-status -Commit names a commit origin never got - record the new one (T3128)'
    }
    return $out
}

# Run git with raw bytes in and out (T3349). A commit object is rebuilt from the
# bytes git printed, and a round trip through PowerShell's text pipeline
# re-encodes a non-ASCII subject (this repo's messages are full of em dashes).
# Do not pass bytes on $stdin that must arrive exactly: under a UTF-8 console the
# runtime prepends a BOM to a redirected stdin (T4623). Give git a file path.
function Invoke-GitBytes([string[]]$argList, [byte[]]$stdin) {
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = 'git'
    $q = @('-C', $Repo) + $argList | ForEach-Object {
        if ($_ -match '[\s"]') { '"' + ($_ -replace '"', '\"') + '"' } else { $_ }
    }
    $psi.Arguments = ($q -join ' ')
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.RedirectStandardInput = ($null -ne $stdin)
    $p = [System.Diagnostics.Process]::Start($psi)
    $errTask = $p.StandardError.ReadToEndAsync()
    if ($null -ne $stdin) {
        $p.StandardInput.BaseStream.Write($stdin, 0, $stdin.Length)
        $p.StandardInput.Close()
    }
    $ms = New-Object System.IO.MemoryStream
    $p.StandardOutput.BaseStream.CopyTo($ms)
    $p.WaitForExit()
    return @{ Code = $p.ExitCode; Bytes = $ms.ToArray(); Err = $errTask.Result }
}

# The rebase a dirty tree refuses, done without touching the tree (T3349).
# go.md step 6 commits the work, then set-status edits the task file, then the
# tracker is committed - so when the first push is rejected the claimed task
# file is dirty, `pull --rebase` refuses ("You have unstaged changes"), the work
# commit stays local, and the next push's rebase rewrites the sha the card
# already recorded (lane l, 2026-11-21: 97b0abc52 became a8aa4f0d0). An
# autostash is still not the answer (header). Instead each unpushed commit is
# replayed in memory - `merge-tree --write-tree` against its own parent, the
# three-way merge a rebase pick is - and the branch is moved by a two-way
# `read-tree -m -u` (what checkout does) plus update-ref. That writes only the
# files the pulled range changed, keeps staged edits staged, and refuses,
# changing nothing, when one of those is dirty. A dirty file the pull
# does not touch - the task file, the other window's edit - is never written,
# never parked, never stashed. A conflicting pick also changes nothing: the
# commits stay local and git's own refusal is reported, as before.
function Invoke-TreeKeepingRebase {
    $lines = @()
    $f = Git-Run @('fetch')
    if ($f.Code -ne 0) { return @{ Ok = $false; Out = "fetch failed:`n$($f.Out)"; Lines = $lines } }
    $up = (Git-Run @('rev-parse', '@{u}')).Out
    $head = (Git-Run @('rev-parse', 'HEAD')).Out
    $base = Git-Run @('merge-base', 'HEAD', '@{u}')
    if ($base.Code -ne 0 -or -not $up -or -not $head) {
        return @{ Ok = $false; Out = 'could not read HEAD, its upstream and their merge-base'; Lines = $lines }
    }
    if ($base.Out -eq $up) { return @{ Ok = $true; Out = 'upstream has nothing new'; Lines = $lines } }
    # --cherry-pick drops what upstream already carries as the same patch,
    # exactly the commits `pull --rebase` would skip.
    $rl = Git-Run @('rev-list', '--reverse', '--no-merges', '--cherry-pick', '--right-only', '@{u}...HEAD')
    if ($rl.Code -ne 0) { return @{ Ok = $false; Out = "rev-list failed:`n$($rl.Out)"; Lines = $lines } }
    $picks = @("$($rl.Out)" -split "`r?`n" | Where-Object { $_ })
    $committer = (Git-Run @('var', 'GIT_COMMITTER_IDENT')).Out
    $enc = New-Object System.Text.UTF8Encoding($false)
    $tip = $up
    foreach ($c in $picks) {
        $mt = Git-Run @('merge-tree', '--write-tree', "--merge-base=$c^", $tip, $c)
        if ($mt.Code -ne 0) {
            return @{ Ok = $false; Lines = $lines
                Out = "replaying $($c.Substring(0, 10)) onto the moved branch conflicts - nothing was changed, the commits stay local:`n$($mt.Out)" }
        }
        $tree = ("$($mt.Out)" -split "`r?`n")[0].Trim()
        if ($tree -eq (Git-Run @('rev-parse', "$tip^{tree}")).Out) { continue }   # emptied by upstream: a rebase drops it
        $raw = Invoke-GitBytes @('cat-file', 'commit', $c) $null
        if ($raw.Code -ne 0) { return @{ Ok = $false; Out = "cat-file $c failed: $($raw.Err)"; Lines = $lines } }
        $b = $raw.Bytes
        $split = -1
        for ($i = 0; $i -lt $b.Length - 1; $i++) { if ($b[$i] -eq 10 -and $b[$i + 1] -eq 10) { $split = $i; break } }
        if ($split -lt 0) { return @{ Ok = $false; Out = "could not read commit $c"; Lines = $lines } }
        $hdr = @($enc.GetString($b, 0, $split) -split "`n")
        $keep = @()
        $inSig = $false
        foreach ($h in $hdr) {
            if ($inSig -and $h.StartsWith(' ')) { continue }
            $inSig = $false
            if ($h -match '^(tree|parent|committer) ') { continue }
            if ($h -match '^gpgsig(-sha256)? ') { $inSig = $true; continue }
            $keep += $h
        }
        $newHdr = @("tree $tree", "parent $tip") + $keep + @("committer $committer")
        $hb = $enc.GetBytes(($newHdr -join "`n") + "`n")
        $body = New-Object byte[] ($b.Length - $split - 1)
        [Array]::Copy($b, $split + 1, $body, 0, $body.Length)
        $obj = New-Object byte[] ($hb.Length + $body.Length)
        [Array]::Copy($hb, 0, $obj, 0, $hb.Length)
        [Array]::Copy($body, 0, $obj, $hb.Length, $body.Length)
        # Handed over as a FILE, never on stdin (T4623): .NET Framework's
        # Process writes the console input encoding's preamble down a
        # redirected stdin before any byte of ours, so under a UTF-8 console
        # (code page 65001) git read a BOM ahead of the `tree` line and refused
        # the object ("missingTree") - every commit beside a dirty tree failed
        # to push from such a console.
        $objFile = Join-Path ([System.IO.Path]::GetTempPath()) ("ghoztty-guard-commit-$PID-" + [guid]::NewGuid().ToString('N') + '.obj')
        [System.IO.File]::WriteAllBytes($objFile, $obj)
        try { $w = Invoke-GitBytes @('hash-object', '-t', 'commit', '-w', '--', $objFile) $null }
        finally { Remove-Item -LiteralPath $objFile -Force -ErrorAction SilentlyContinue }
        if ($w.Code -ne 0) { return @{ Ok = $false; Out = "hash-object failed: $($w.Err)"; Lines = $lines } }
        $tip = $enc.GetString($w.Bytes).Trim()
    }
    # Stamps the pulled range rewrites would make read-tree refuse; park
    # them the way the ordinary rebase does, under the keep-the-newer rule.
    $park = @(Get-StampPark -AnyDirty)
    foreach ($p in $park) {
        if ($p.Untracked) { Remove-Item -LiteralPath $p.Full -Force -ErrorAction SilentlyContinue }
        else { Git-Run @('checkout', 'HEAD', '--', $p.Path) | Out-Null }
    }
    # The two-way merge checkout uses: only paths that differ between HEAD and
    # the new tip are written, a dirty one among them refuses with nothing
    # changed, and the index keeps the other window's staged edits (reset
    # --keep would quietly unstage them).
    $rk = Git-Run @('read-tree', '-m', '-u', 'HEAD', $tip)
    if ($rk.Code -eq 0) {
        $ur = Git-Run @('update-ref', '-m', "rebase onto $($up.Substring(0, 10)) without touching the tree (git-commit-guard T3349)", 'HEAD', $tip, $head)
        if ($ur.Code -ne 0) {
            # The tree is the new tip's and HEAD is not: put the tree back.
            Git-Run @('read-tree', '-m', '-u', $tip, 'HEAD') | Out-Null
            $rk = $ur
        }
    }
    if ($park.Count -gt 0) {
        $lines += "parking $($park.Count) dirty guard stamp(s) across the rebase (T2027)"
        foreach ($l in @(Restore-StampPark $park)) { $lines += $l }
    }
    if ($rk.Code -ne 0) {
        return @{ Ok = $false; Lines = $lines
            Out = "the pulled range changes a file that is dirty here, so the branch was not moved - nothing was changed, the commits stay local:`n$($rk.Out)" }
    }
    $lines += "rebased $($picks.Count) commit(s) onto $($up.Substring(0, 10)) without touching the dirty tree (T3349)"
    return @{ Ok = $true; Out = $rk.Out; Lines = $lines }
}

function Test-DirtyTreeRefusal([string]$out) {
    return ($out -match 'unstaged changes|uncommitted changes|Please commit or stash')
}

function Invoke-ParkedPull([string]$mode) {
    $lines = @()
    $park = @(Get-StampPark)
    if ($mode -eq 'ff') {
        # Only stamps the incoming range rewrites need parking; the rest can
        # stay put, and Get-StampPark's refusal on other dirty files is not a
        # refusal for a fast-forward.
        $park = @(Get-StampPark -AnyDirty)
    }
    if ($park.Count -gt 0) {
        $lines += "parking $($park.Count) dirty guard stamp(s) across the rebase (T2027)"
        foreach ($p in $park) {
            if ($p.Untracked) { Remove-Item -LiteralPath $p.Full -Force -ErrorAction SilentlyContinue }
            else { Git-Run @('checkout', 'HEAD', '--', $p.Path) | Out-Null }
        }
    }
    if ($mode -eq 'ff') {
        $pullArgs = @('-c', 'merge.autoStash=false', 'pull', '--ff-only')
    } elseif ($mode -eq 'merge') {
        $pullArgs = @('-c', 'merge.autoStash=false', 'pull', '--no-rebase', '--no-ff', '--no-edit')
    } else {
        $pullArgs = @('-c', 'rebase.autoStash=false', 'pull', '--rebase')
    }
    # @() outside the if: a one-commit answer unrolls to a bare object whose
    # .Count is $null in PS 5.1, which silently skipped the report.
    $before = @(if ($mode -eq 'rebase') { Get-UnpushedCommits })
    $pull = Invoke-RecoveringPull $pullArgs
    foreach ($l in @($pull.Lines)) { $lines += $l }
    if ($mode -eq 'rebase' -and $pull.Code -ne 0 -and $park.Count -eq 0 -and (Test-DirtyTreeRefusal $pull.Out) -and
        -not (Get-InterruptedOp)) {
        $lines += 'the rebase refused a dirty tree - replaying the commits in memory instead, leaving every dirty file where it is (T3349)'
        $ir = Invoke-TreeKeepingRebase
        foreach ($l in @($ir.Lines)) { $lines += $l }
        $pull = @{ Code = $(if ($ir.Ok) { 0 } else { 1 }); Out = $ir.Out }
    }
    if ($before.Count -gt 0 -and $pull.Code -eq 0) {
        foreach ($l in @(Get-RewriteLines $before @(Get-UnpushedCommits))) { $lines += $l }
    }
    if ($park.Count -gt 0) {
        $gd = Get-GitDir
        $midRebase = $gd -and ((Test-Path (Join-Path $gd 'rebase-merge')) -or (Test-Path (Join-Path $gd 'rebase-apply')) -or
            (Test-Path (Join-Path $gd 'MERGE_HEAD')))
        if ($midRebase) {
            # Writing into a stopped rebase would mix our stamps into its
            # conflict. Keep them beside it instead, and say where.
            $keep = Join-Path $gd 'ghoztty-parked-stamps'
            New-Item -ItemType Directory -Force -Path $keep | Out-Null
            foreach ($p in $park) {
                if ($null -ne $p.Bytes) { [System.IO.File]::WriteAllBytes((Join-Path $keep (Split-Path -Leaf $p.Path)), $p.Bytes) }
            }
            $lines += "  the rebase stopped; this lane's stamps are kept in $keep"
        } else {
            foreach ($l in @(Restore-StampPark $park)) { $lines += $l }
        }
    }
    return @{ Ok = ($pull.Code -eq 0); Out = $pull.Out; Lines = $lines }
}

# Autostash entries sitting on the shared stash stack (T2393). git names them
# `autostash` when a pull/rebase/merge with autostash could not put them back.
function Get-AutostashLitter {
    $prev = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try { $rows = @(& git -C $Repo stash list '--format=%gd|%ci|%gs' 2>$null) } finally { $ErrorActionPreference = $prev }
    $out = @()
    foreach ($r in $rows) {
        $f = ([string]$r) -split '\|', 3
        if ($f.Count -eq 3 -and $f[2] -match '(^|: )autostash$') {
            $out += [pscustomobject]@{ Ref = $f[0]; When = $f[1]; Subject = $f[2] }
        }
    }
    return $out
}

# Does pathspec $r cover $file, the way `git add -- $r` decided it did?
#
# A literal names the file or a directory above it. A WILDCARD (T1551) is
# matched as git matches a default pathspec: `*`, `?` and `[...]` with no
# special treatment of `/`, so `*` crosses directories - which is also exactly
# PowerShell's -like. Before T1551 a wildcard was compared as a literal string,
# so `test/win32/*.stamp.json` staged and committed 19 stamps and then the
# read-back called every one of them another session's work (exit 5, the
# commit already made). The `$r/*` arm is git's other rule: a pattern that
# matches a directory covers everything under it.
function Test-PathCovered([string]$file, [string[]]$requested) {
    foreach ($r in $requested) {
        if ($file -eq $r -or $file.StartsWith("$r/")) { return $true }
        if ([System.Management.Automation.WildcardPattern]::ContainsWildcardCharacters($r)) {
            if ($file -like $r -or $file -like "$r/*") { return $true }
        }
    }
    return $false
}

# T2073: the file mode of every requested path, as @{ path = '100755' }, read
# either from the index (`-Tree` omitted) or from a commit's tree. Only regular
# files count (100644/100755): a symlink or a submodule never changes mode by
# `--chmod`, so it is no part of the comparison below.
function Get-PathModes([string[]]$paths, [string]$Tree) {
    $modes = @{}
    if (-not $paths -or $paths.Count -eq 0) { return $modes }
    $lines = if ($Tree) {
        @(& git -C $Repo -c core.quotepath=off ls-tree -r $Tree -- @paths 2>$null)
    } else {
        @(& git -C $Repo -c core.quotepath=off ls-files -s -- @paths 2>$null)
    }
    foreach ($l in $lines) {
        if (-not $l) { continue }
        $tab = $l.IndexOf("`t")
        if ($tab -lt 0) { continue }
        $mode = ($l.Substring(0, $tab) -split ' ')[0]
        if ($mode -ne '100644' -and $mode -ne '100755') { continue }
        $modes[$l.Substring($tab + 1)] = $mode
    }
    return $modes
}

# T2073: requested paths whose committed mode is not the mode the index holds
# for them - the exec bit a pathspec commit cannot carry. Each row is
# @{ Path; Index; Head }.
function Get-ModeLoss([hashtable]$indexModes, [string[]]$paths) {
    $head = Get-PathModes $paths -Tree 'HEAD'
    $rows = @()
    foreach ($p in ($indexModes.Keys | Sort-Object)) {
        if ($head.ContainsKey($p) -and $head[$p] -ne $indexModes[$p]) {
            $rows += @{ Path = $p; Index = $indexModes[$p]; Head = $head[$p] }
        }
    }
    return ,$rows
}

switch ($Action) {

    # ---------------------------------------------------------------- install
    # core.hooksPath is per-checkout config (like the index it guards), so this
    # cannot ride in with a `git pull` - it is re-asserted every turn by
    # go-loop-exec.ps1's claim. Absolute path on purpose: git's handling of a
    # relative hooksPath has changed between versions, and a hooks dir resolved
    # against the wrong cwd is a guard that silently is not there. Written per
    # WORKTREE since T2036 (Install-OwnConfig): each loop lane is a worktree of
    # one repository, and a shared entry ran the last-claiming lane's hooks for
    # both - so a hook edit in one lane governed the other.
    'install' {
        $hook = Join-Path $hooksDir 'pre-commit'
        if (-not (Test-Path -LiteralPath $hook)) { Fail "ERROR no pre-commit hook at $hook" 2 }
        $want = (Resolve-Path -LiteralPath $hooksDir).Path
        # The stamp merge driver rides on the same per-checkout install (T2027):
        # merge.<name>.driver is local config too, so it never arrives by pull.
        $driverMsg = Install-StampMergeDriver
        if ($null -eq $driverMsg) { Fail "ERROR could not register the stamp merge driver" 2 }
        $mainHooks = Get-MainTreeFile 'scripts\githooks\pre-commit'
        if ($mainHooks) { $mainHooks = Split-Path -Parent $mainHooks }
        $h = Install-OwnConfig 'core.hooksPath' $want $mainHooks
        if (-not $h.Ok) {
            Fail "ERROR core.hooksPath does not govern this worktree: effective '$($h.Effective)', wanted '$want'" 2
        }
        if (-not $h.Changed) {
            if (-not $Quiet) { "commit guard armed (hooksPath already set)"; $driverMsg }
            exit 0
        }
        if (-not $Quiet) { "commit guard armed (hooksPath -> $want)"; $driverMsg }
        exit 0
    }

    # ----------------------------------------------------------------- status
    'status' {
        $lp = Get-LockPath
        if (-not $lp) { Fail "ERROR not a git repo: $Repo" 2 }
        $L = Read-Lock $lp
        $hooks = (& git -C $Repo config --get core.hooksPath 2>$null)
        if ($LASTEXITCODE -ne 0) { $hooks = '' }
        if ($Json) {
            $jKey = ''; $jHolder = ''; $jAge = 0; $jTtl = $DefaultTtl
            if ($L) { $jKey = $L['key']; $jHolder = $L['holder']; $jAge = $L['age']; $jTtl = [int]$L['ttl'] }
            ([ordered]@{
                lock      = $lp
                held      = ($null -ne $L -and -not $L['stale'])
                stale     = ($null -ne $L -and $L['stale'])
                key       = $jKey
                holder    = $jHolder
                age       = $jAge
                ttl       = $jTtl
                hooksPath = $hooks
            } | ConvertTo-Json -Depth 3)
            exit 0
        }
        if (-not $L) { "free (hooksPath=$hooks)"; exit 0 }
        if ($L['stale']) { "stale holder=`"$($L['holder'])`" age=$($L['age'])s ttl=$($L['ttl'])s - the next commit clears it"; exit 0 }
        "held holder=`"$($L['holder'])`" age=$($L['age'])s ttl=$($L['ttl'])s key=$($L['key'])"
        exit 0
    }

    # ------------------------------------------------------------------- hold
    'hold' {
        $lp = Get-LockPath
        if (-not $lp) { Fail "ERROR not a git repo: $Repo" 2 }
        $ttl = if ($TtlSeconds -gt 0) { $TtlSeconds } else { $DefaultTtl }
        $L = Read-Lock $lp
        if ($L -and -not $L['stale'] -and -not $Force -and ($L['key'] -ne $Key)) {
            "BUSY holder=`"$($L['holder'])`" age=$($L['age'])s - another session is composing a commit"
            exit 3
        }
        $k = if ($Key) { $Key } else { [guid]::NewGuid().ToString('N') }
        $h = if ($Holder) { $Holder } else { Default-Holder }
        Write-Lock $lp $k $h $ttl
        if (-not $Quiet) { "HELD key=$k holder=`"$h`" ttl=${ttl}s" }
        exit 0
    }

    # ---------------------------------------------------------------- release
    'release' {
        $lp = Get-LockPath
        if (-not $lp) { Fail "ERROR not a git repo: $Repo" 2 }
        $L = Read-Lock $lp
        if (-not $L) { if (-not $Quiet) { "free" }; exit 0 }
        if (-not $Force -and $Key -and $L['key'] -ne $Key) {
            "NOT OWNER holder=`"$($L['holder'])`" - pass -Force to break it"
            exit 4
        }
        Remove-Item -LiteralPath $lp -Force -ErrorAction SilentlyContinue
        if (-not $Quiet) { "RELEASED" }
        exit 0
    }

    # ----------------------------------------------------------------- commit
    # Stage exactly these paths, commit exactly these paths, then read the
    # commit back and prove it. The pathspec is what makes the commit immune to
    # what else is in the shared index; the read-back is what makes a bypassed
    # hook loud instead of silent.
    'commit' {
        # T2047: an in-progress MERGE is committed whole. git refuses a
        # pathspec ("partial") commit while MERGE_HEAD exists, so a main merge
        # (T1902) used to be committed bare - outside the lock, the read-back
        # and the push. In merge mode the index is committed as it stands, but
        # only after proving it holds nothing beyond what the merge brought in
        # plus the -Paths named here, and the commit is read back against that
        # same set (diffed against the FIRST parent, since `git show` of a
        # merge lists no files).
        $mergeHeads = @(Get-MergeHeads)
        $merging = $mergeHeads.Count -gt 0
        if ((-not $Paths -or $Paths.Count -eq 0) -and -not $merging) { Fail "ERROR commit needs -Paths" 2 }
        if (-not $Message -and -not $MessageFile) { Fail "ERROR commit needs -Message or -MessageFile" 2 }

        # T1245: the subject has to have been written for THIS commit. A
        # -MessageFile the turn never wrote is not a missing message - a
        # leftover from an earlier turn is sitting at that path, and git will
        # happily commit somebody else's subject over this work. The commit
        # message IS the dashboard's activity feed, so that is a feed item
        # describing something the commit does not contain (e4824918e).
        # git resolves a relative -F against its own cwd, which -C makes $Repo.
        $mfResolved = $null
        $mfNoBom = $null
        if ($MessageFile) {
            $mfResolved = if ([System.IO.Path]::IsPathRooted($MessageFile)) { $MessageFile }
                          else { Join-Path $Repo $MessageFile }
            if (-not (Test-Path -LiteralPath $mfResolved -PathType Leaf)) {
                Fail ("MESSAGE FILE MISSING: $mfResolved" + [Environment]::NewLine +
                      "  Write the message for THIS commit before committing; nothing was committed.") 2
            }
            $mfText = ''
            try { $mfText = [System.IO.File]::ReadAllText($mfResolved) } catch { $mfText = '' }
            if (-not $mfText.Trim()) {
                Fail ("MESSAGE FILE EMPTY: $mfResolved" + [Environment]::NewLine +
                      "  A commit with no subject is not a commit anybody can read; nothing was committed.") 2
            }
            # A UTF-8 BOM at the head of the file is three bytes git puts
            # STRAIGHT INTO THE SUBJECT, where they are invisible here and
            # permanent in the history and the dashboard feed. It is not a
            # typo anybody makes twice on purpose: PowerShell 5.1's
            # `Set-Content -Encoding utf8` writes one, and that is the obvious
            # way to write a one-line message from a script. So this is
            # normalised rather than refused - the message is right, only its
            # first three bytes are not - and it is said out loud so the shape
            # is learnable. Cost of learning it the other way: 2d9959fd6.
            #
            # T1014: the same goes for a UTF-16 file, which is what PS 5.1's
            # bare `Out-File` and `>` write. git refuses that one outright
            # ("a NUL byte in commit log message") - but only AFTER this script
            # has staged into the shared index, so it is decoded here, before
            # anything is touched. ReadAllText honours all three BOMs, so the
            # UTF-16 text is already in $mfText; only the bytes are rewritten.
            $mfBytes = $null
            try { $mfBytes = [System.IO.File]::ReadAllBytes($mfResolved) } catch { $mfBytes = $null }
            $bomKind = $null
            if ($mfBytes -and $mfBytes.Length -ge 3 -and
                $mfBytes[0] -eq 0xEF -and $mfBytes[1] -eq 0xBB -and $mfBytes[2] -eq 0xBF) {
                $bomKind = 'UTF-8'
            } elseif ($mfBytes -and $mfBytes.Length -ge 2 -and
                      (($mfBytes[0] -eq 0xFF -and $mfBytes[1] -eq 0xFE) -or
                       ($mfBytes[0] -eq 0xFE -and $mfBytes[1] -eq 0xFF))) {
                $bomKind = 'UTF-16'
            }
            if ($bomKind) {
                $mfNoBom = Join-Path ([System.IO.Path]::GetTempPath()) "ghoztty-commit-nobom-$PID.txt"
                [System.IO.File]::WriteAllText($mfNoBom, $mfText, (New-Object System.Text.UTF8Encoding $false))
                if (-not $Quiet) {
                    if ($bomKind -eq 'UTF-8') {
                        "note: stripped a UTF-8 BOM from $MessageFile (Set-Content -Encoding utf8 writes one; git would have put it in the subject)"
                    } else {
                        "note: re-encoded $MessageFile from UTF-16 to UTF-8 (Out-File and > write UTF-16 in PowerShell 5.1; git would have refused it after staging)"
                    }
                }
            } elseif ($mfBytes -and ([Array]::IndexOf($mfBytes, [byte]0) -ge 0)) {
                Fail ("MESSAGE FILE NOT TEXT: $mfResolved contains a NUL byte and no byte-order mark" + [Environment]::NewLine +
                      "  git refuses NUL bytes in a message. Write it with [System.IO.File]::WriteAllText(<path>, <text>); nothing was committed.") 2
            }
        }

        # T1014: git's cleanup drops leading BLANK lines, but not leading
        # whitespace or an invisible format character on the subject itself.
        # "  chore(tracker): ..." then fails the dashboard's
        # startsWith('chore(tracker)') test and counts as work on every task
        # file it touched, and once it is pushed it is permanent. The subject
        # is the first non-blank line, the same line git will keep.
        $subjSource = if ($MessageFile) { $mfText } else { $Message }
        $subject = @($subjSource -split "`r?`n" | Where-Object { $_.Trim() }) | Select-Object -First 1
        if ($subject) {
            $c0 = $subject[0]
            if ([char]::IsWhiteSpace($c0) -or
                [System.Globalization.CharUnicodeInfo]::GetUnicodeCategory($c0) -eq [System.Globalization.UnicodeCategory]::Format) {
                $what = if ([char]::IsWhiteSpace($c0)) { 'whitespace' } else { ('an invisible character U+{0:X4}' -f [int]$c0) }
                $src = if ($MessageFile) { $mfResolved } else { '-Message' }
                Fail ("SUBJECT STARTS WITH ${what}: $src" + [Environment]::NewLine +
                      "  git keeps it in the subject, where it is permanent after a push and breaks prefix checks like chore(tracker)." + [Environment]::NewLine +
                      "  Start the first line at column 0; nothing was committed.") 2
            }
        }
        $lp = Get-LockPath
        if (-not $lp) { Fail "ERROR not a git repo: $Repo" 2 }

        $want = @()
        if ($Paths -and $Paths.Count -gt 0) { $want = @(Expand-Paths $Paths) }
        $ttl = if ($TtlSeconds -gt 0) { $TtlSeconds } else { $DefaultTtl }

        $mergePaths = @()
        if ($merging) {
            $unmerged = @(Git-Lines @('diff','--name-only','--diff-filter=U'))
            if ($unmerged.Count -gt 0) {
                $u = @("MERGE UNRESOLVED: $($unmerged.Count) path(s) still conflicted - resolve and stage them first; nothing was committed.")
                foreach ($f in ($unmerged | Select-Object -First 10)) { $u += "  $f" }
                Fail ($u -join [Environment]::NewLine) 2
            }
            $mergePaths = @(Get-MergeBroughtPaths $mergeHeads)
        }

        $L = Read-Lock $lp
        if ($L -and -not $L['stale'] -and -not $Force) {
            "BUSY holder=`"$($L['holder'])`" age=$($L['age'])s - another session is composing a commit"
            exit 3
        }
        $k = if ($Key) { $Key } else { [guid]::NewGuid().ToString('N') }
        $holderText = if ($Holder) { $Holder } else { Default-Holder }
        Write-Lock $lp $k $holderText $ttl

        # The BOM-stripped copy when there was one, so the commit reads the
        # bytes git should have been given. `$tempMsg` is what the finally
        # block deletes, and the original -MessageFile is still consumed below
        # by the same rule as ever (T1245).
        $msgFile = $MessageFile
        $tempMsg = $null
        if ($mfNoBom) {
            $msgFile = $mfNoBom
            $tempMsg = $mfNoBom
        }
        if (-not $msgFile) {
            $tempMsg = Join-Path ([System.IO.Path]::GetTempPath()) "ghoztty-commit-$PID.txt"
            [System.IO.File]::WriteAllText($tempMsg, $Message, (New-Object System.Text.UTF8Encoding $false))
            $msgFile = $tempMsg
        }

        $prev = & git -C $Repo rev-parse HEAD 2>$null
        $indexModes = $null
        $env:GHOZTTY_COMMIT_LOCK_KEY = $k
        try {
            Clear-StaleIndexLock

            # Stage first so a NEW file is known to the index - a pathspec
            # commit only matches paths git already knows.
            if ($want.Count -gt 0) {
                $add = Git-Run (@('add', '--') + $want)
                if ($add.Code -ne 0) { "ERROR git add failed:"; $add.Out; Show-IndexLockDiagnosis; exit 6 }
            }

            # What else is somebody else holding in the index right now? Not an
            # error - the pathspec excludes it - but the one moment where the
            # shared index is observable, so it is said out loud.
            $stagedAll = @(Git-Lines @('diff','--cached','--name-only'))
            if ($merging) {
                # No pathspec can exclude anything during a merge, so a foreign
                # staged path is not a note here: it would ride along. Refused
                # before the commit, with nothing made.
                $foreignStaged = @($stagedAll | Where-Object { -not (Test-PathCovered $_ $want) -and ($mergePaths -notcontains $_) })
                if ($foreignStaged.Count -gt 0) {
                    "MERGE INDEX HOLDS FOREIGN WORK: $($foreignStaged.Count) staged path(s) are neither brought in by the merge nor named in -Paths:"
                    foreach ($f in ($foreignStaged | Select-Object -First 10)) { "  $f" }
                    "A merge commits the whole index, so these would land under its subject (T948/T2047). Nothing was committed."
                    "Name them in -Paths if they belong to the merge, or unstage them: git -C $Repo restore --staged -- <path>"
                    exit 5
                }
                $commit = Git-Run @('commit', '-F', $msgFile, '--cleanup=whitespace')
            } else {
                $foreignStaged = @($stagedAll | Where-Object { -not (Test-PathCovered $_ $want) })
                if ($foreignStaged.Count -gt 0 -and -not $Quiet) {
                    "note: $($foreignStaged.Count) path(s) staged by another session are EXCLUDED by the pathspec:"
                    foreach ($f in ($foreignStaged | Select-Object -First 5)) { "  $f" }
                }
                # T2073: what mode the index holds for each requested path,
                # read now, because the pathspec commit below builds its tree
                # from HEAD plus the working tree and ignores the index's mode.
                $indexModes = Get-PathModes $want
                $commit = Git-Run (@('commit', '-F', $msgFile, '--cleanup=whitespace', '--') + $want)
            }
            if ($commit.Code -ne 0) {
                "ERROR git commit failed:"; $commit.Out; Show-IndexLockDiagnosis
                # A change that is ONLY a staged mode bit leaves the pathspec
                # commit nothing to commit. Say so, with the way that works.
                if (-not $merging -and $indexModes) {
                    $modeOnly = Get-ModeLoss $indexModes $want
                    if ($modeOnly.Count -gt 0) {
                        "MODE-ONLY CHANGE: the index holds a mode the pathspec commit cannot see (T2073):"
                        foreach ($m in $modeOnly) { "  $($m.Path): HEAD $($m.Head), index $($m.Index)" }
                        "  Commit the index under the lock instead - see the header of scripts\git-commit-guard.ps1 (hold / git commit / release)."
                    }
                }
                exit 6
            }

            # T2073: carry a staged mode the pathspec commit dropped. The commit
            # is amended from a PRIVATE index (HEAD's tree plus the --chmod), so
            # the shared index is never committed whole, and it happens inside
            # the lock, before anything is read back or pushed. 651ab1bde
            # shipped a new +x script as 100644 under "all requested".
            if (-not $merging -and $indexModes -and $indexModes.Count -gt 0) {
                $lost = Get-ModeLoss $indexModes $want
                if ($lost.Count -gt 0) {
                    $tmpIndex = Join-Path ([System.IO.Path]::GetTempPath()) "ghoztty-commit-index-$PID"
                    $prevIndexEnv = $env:GIT_INDEX_FILE
                    $env:GIT_INDEX_FILE = $tmpIndex
                    try {
                        $carry = Git-Run @('read-tree', 'HEAD')
                        foreach ($m in $lost) {
                            if ($carry.Code -ne 0) { break }
                            $flag = if ($m.Index -eq '100755') { '--chmod=+x' } else { '--chmod=-x' }
                            $carry = Git-Run @('update-index', $flag, '--', $m.Path)
                        }
                        if ($carry.Code -eq 0) {
                            $carry = Git-Run @('commit', '--amend', '--no-edit', '--allow-empty', '--cleanup=verbatim')
                        }
                    } finally {
                        if ($null -ne $prevIndexEnv) { $env:GIT_INDEX_FILE = $prevIndexEnv }
                        else { Remove-Item Env:GIT_INDEX_FILE -ErrorAction SilentlyContinue }
                        Remove-Item -LiteralPath $tmpIndex -Force -ErrorAction SilentlyContinue
                    }
                    $still = Get-ModeLoss $indexModes $want
                    if ($carry.Code -ne 0 -or $still.Count -gt 0) {
                        $bad = if ($still.Count -gt 0) { $still } else { $lost }
                        "MODE LOST: the commit recorded a different file mode than the index holds, and carrying it failed (T2073):"
                        foreach ($m in $bad) { "  $($m.Path): committed $($m.Head), index $($m.Index)" }
                        if ($carry.Code -ne 0 -and $carry.Out) { $carry.Out }
                        "Nothing has been pushed. Amend it under the lock - see the header of scripts\git-commit-guard.ps1 (hold / git commit / release)."
                        exit 6
                    }
                    if (-not $Quiet) {
                        foreach ($m in $lost) { "note: carried the staged mode of $($m.Path) ($($m.Head) -> $($m.Index)); a pathspec commit drops it (T2073)" }
                    }
                }
            }
        } finally {
            Remove-Item Env:GHOZTTY_COMMIT_LOCK_KEY -ErrorAction SilentlyContinue
            Remove-Item -LiteralPath $lp -Force -ErrorAction SilentlyContinue
            if ($tempMsg) { Remove-Item -LiteralPath $tempMsg -Force -ErrorAction SilentlyContinue }
        }

        $sha = (& git -C $Repo rev-parse HEAD 2>$null | Select-Object -First 1)
        if ($sha -eq $prev) { "ERROR no commit was created"; exit 6 }
        $short = (& git -C $Repo rev-parse --short HEAD 2>$null | Select-Object -First 1)

        if ($merging) {
            $parents = @((& git -C $Repo rev-list --parents -n 1 $sha 2>$null | Select-Object -First 1) -split ' ' | Where-Object { $_ })
            if ($parents.Count -lt 3) {
                "ERROR the merge was committed as $short, but it has $($parents.Count - 1) parent(s) - not a merge commit. Nothing has been pushed."
                exit 6
            }
            $actual = @(Git-Lines @('diff','--name-only','--no-renames',"$sha^1",$sha))
            $extra = @($actual | Where-Object { -not (Test-PathCovered $_ $want) -and ($mergePaths -notcontains $_) })
        } else {
            $actual = @(& git -C $Repo show --pretty=format: --name-only --no-renames $sha 2>$null | Where-Object { $_ })
            $extra = @($actual | Where-Object { -not (Test-PathCovered $_ $want) })
        }
        if ($extra.Count -gt 0) {
            ""
            "SWALLOWED WORK: commit $short contains $($extra.Count) path(s) it was never asked to commit."
            foreach ($f in $extra) { "  $f" }
            "This is T948: another session's changes landed under this subject."
            "Nothing has been pushed. Split them out before anything else:"
            "  git -C $Repo reset --soft HEAD~1   # then re-stage only your paths"
            exit 5
        }
        if ($merging) {
            "COMMITTED $short (merge of $($parents.Count - 1) parents; $($actual.Count) path(s) vs the first parent, all brought in by the merge or requested)"
        } else {
            "COMMITTED $short ($($actual.Count) path(s), all requested)"
        }

        # T1245: consume the message so a later turn cannot inherit it. The
        # missing-file refusal above only has teeth if a used message stops
        # existing - staleness is what actually shipped the wrong subject.
        if ($mfResolved) {
            Remove-Item -LiteralPath $mfResolved -Force -ErrorAction SilentlyContinue
        }

        # T1057: the push is not a switch any more. A commit that stays on this
        # box is invisible to the other seat and dies with the box, and the rule
        # saying so had to be restated twice while it was opt-in.
        if ($NoPush) {
            $why = if ($Reason) { $Reason } else { 'no reason given' }
            "PUSH SKIPPED (-NoPush): $why"
            "  $short is now local-only; the next claim and the next validate will both say so until it is pushed."
            exit 0
        }
        # Nowhere to push TO is not the same failure as a push that did not
        # work: the commit is made and correct, and exiting non-zero over it
        # would read as "the commit failed". Say it, and leave the teeth to the
        # gate - `unpushed` counts a branch with no upstream as unpushed work,
        # so this cannot go quiet.
        $st = Get-PushState
        if ($st.Kind -eq 'detached') { "PUSH SKIPPED: detached HEAD - there is no branch to push"; exit 0 }
        if ($st.Kind -eq 'no-upstream') {
            "PUSH SKIPPED: branch $($st.Branch) has no upstream - $short is local-only until one is set"
            "  (set one and push: git -C $Repo push -u origin $($st.Branch))"
            exit 0
        }
        # git push narrates progress on stderr even when it works - the same
        # trap Git-Run exists for, and here it would report a good push as a
        # failure right after a commit that is already made.
        # NOT $push: PowerShell variable names are case-insensitive, so that
        # would assign a hashtable to the [switch]$Push parameter and die in
        # its type conversion before a line of this block ran.
        $pushRes = Invoke-PushWithRebase
        $pushRes.Lines
        if ($pushRes.BuildBroken) { "ERROR push held back: $($pushRes.Out)"; exit 8 }
        if (-not $pushRes.Ok) { "ERROR push failed:"; $pushRes.Out; exit 6 }
        if ($pushRes.Rebased) {
            # A rebase rewrites the commit, so the sha reported before it is no
            # longer the one on the remote - and `set-status -Commit <sha>`
            # would pin the task to a commit that no longer exists.
            $short = (& git -C $Repo rev-parse --short HEAD 2>$null | Select-Object -First 1)
            "PUSHED $short (rebased onto the moved branch; the sha above is the pre-rebase one)"
        } elseif ($pushRes.Merged) {
            # The commit keeps its sha; HEAD is now the merge that carries it.
            $head = (& git -C $Repo rev-parse --short HEAD 2>$null | Select-Object -First 1)
            "PUSHED $short (merged with the moved branch as $head, so the merge commit it carries kept its parents)"
        } else {
            "PUSHED $short"
        }
        exit 0
    }

    # ------------------------------------------------------------------- push
    # The remedy `unpushed` names, so the answer to "you have unpushed work" is
    # one command rather than a decision about how to handle a rejection.
    'push' {
        $st = Get-PushState
        if ($st.Kind -eq 'no-repo') { Fail "ERROR not a git repo: $Repo" 2 }
        if ($st.Kind -eq 'detached') { "push check skipped (detached HEAD - nothing to push)"; exit 0 }
        if ($st.Kind -eq 'no-upstream') { (Get-PushReport $st).Lines; exit 7 }
        if ($st.Count -eq 0) { "push clean ($($st.Branch) == $($st.Upstream))"; exit 0 }
        $res = Invoke-PushWithRebase
        $res.Lines
        if ($res.BuildBroken) { "ERROR push held back: $($res.Out)"; exit 8 }
        if (-not $res.Ok) { "ERROR push failed:"; $res.Out; exit 6 }
        $how = if ($res.Merged) { ' (after a merge pull, which kept the merge commit intact)' } elseif ($res.Rebased) { ' (after a rebase onto the moved branch)' } else { '' }
        "PUSHED $($st.Count) commit(s) to $($st.Upstream)$how"
        exit 0
    }

    # ------------------------------------------------------------------- sync
    # The pull go.md asks for before a turn starts, without --autostash
    # (T2393). Exit 0 synced (or nothing to sync from), 6 git refused.
    'sync' {
        $st = Get-PushState
        if ($st.Kind -eq 'no-repo') { Fail "ERROR not a git repo: $Repo" 2 }
        if ($st.Kind -eq 'detached') { "sync skipped (detached HEAD - mid-rebase or a checked-out sha)"; exit 0 }
        if ($st.Kind -eq 'no-upstream') { "sync skipped ($($st.Branch) has no upstream - nothing to pull from)"; exit 0 }
        $before = (Git-Run @('rev-parse', '--short', 'HEAD')).Out
        $merges = Get-UnpushedMergeCount
        $mode = if ($st.Count -eq 0) { 'ff' } elseif ($merges -gt 0) { 'merge' } else { 'rebase' }
        # T3319: clear a dead git's lock BEFORE the stamp park, whose
        # `checkout HEAD -- <stamp>` is a git index write too - with the lock
        # still there it failed silently, the stamp stayed dirty, and the pull
        # then refused over it with nothing naming the lock.
        Clear-StaleIndexLock
        $pr = Invoke-ParkedPull $mode
        $pr.Lines
        if (-not $pr.Ok) {
            "ERROR sync failed - the pull did not complete:"
            $pr.Out
            Show-IndexLockDiagnosis
            if ($pr.Out -match 'unstaged changes|uncommitted changes|Please commit or stash|would be overwritten') {
                "  a tracked file other than a guard stamp is dirty. Commit it, or set it aside yourself -"
                "  never with --autostash: refs/stash is shared with every lane's worktree (T2393)."
            }
            exit 6
        }
        $after = (Git-Run @('rev-parse', '--short', 'HEAD')).Out
        $how = switch ($mode) { 'ff' { 'fast-forward' } 'merge' { 'merge pull' } default { 'rebase pull' } }
        if ($before -eq $after) { "SYNCED $($st.Branch) - already up to date with $($st.Upstream) ($after)" }
        else { "SYNCED $($st.Branch) $before -> $after from $($st.Upstream) ($how)" }
        $litter = @(Get-AutostashLitter)
        if ($litter.Count -gt 0) {
            "  note: $($litter.Count) autostash entr$(if ($litter.Count -eq 1) { 'y' } else { 'ies' }) on the shared stash, oldest $($litter[-1].Ref) from $($litter[-1].When) - not this turn's; never pop one as your own (T2393)"
        }
        exit 0
    }

    # --------------------------------------------------------------- unpushed
    # "Is anything committed here that origin has never seen?" Asked at both
    # ends of a turn: reported by go-loop-exec.ps1 claim, failed on by
    # parity-tasks.ps1 validate. Exit 7 is the whole point - a report nobody is
    # obliged to act on is how the same rule ends up being restated twice.
    'unpushed' {
        $st = Get-PushState
        if ($st.Kind -eq 'no-repo') { Fail "ERROR not a git repo: $Repo" 2 }
        if ($Json) {
            ([ordered]@{
                kind     = $st.Kind
                branch   = [string]$st.Branch
                upstream = [string]$st.Upstream
                count    = [int]$st.Count
                clean    = ($st.Kind -eq 'detached' -or ($st.Kind -eq 'ok' -and $st.Count -eq 0))
            } | ConvertTo-Json -Depth 3)
            if ($st.Kind -eq 'no-upstream' -or ($st.Kind -eq 'ok' -and $st.Count -gt 0)) { exit 7 }
            exit 0
        }
        $report = Get-PushReport $st
        if (-not ($Quiet -and $report.Ok)) { $report.Lines }
        if ($report.Ok) { exit 0 }
        exit 7
    }

    # ----------------------------------------------------------------- verify
    # The same read-back, after the fact: does <sha> contain only these paths?
    'verify' {
        if (-not $Paths -or $Paths.Count -eq 0) { Fail "ERROR verify needs -Paths" 2 }
        $target = if ($Sha) { $Sha } else { 'HEAD' }
        $want = @(Expand-Paths $Paths)
        $actual = @(& git -C $Repo show --pretty=format: --name-only --no-renames $target 2>$null | Where-Object { $_ })
        if ($LASTEXITCODE -ne 0) { Fail "ERROR no such commit: $target" 2 }
        $extra = @($actual | Where-Object { -not (Test-PathCovered $_ $want) })
        if ($extra.Count -gt 0) {
            "SWALLOWED WORK: $target contains $($extra.Count) foreign path(s):"
            foreach ($f in $extra) { "  $f" }
            exit 5
        }
        "CLEAN $target ($($actual.Count) path(s), all requested)"
        exit 0
    }
}
