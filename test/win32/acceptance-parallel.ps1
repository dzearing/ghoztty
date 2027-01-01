<#
.SYNOPSIS
  Acceptance test for the parallel due-acceptance runner (T1960):
  scripts\acceptance-parallel.ps1 runs acceptance scripts about four at a time,
  each worker in its own mirror of the repo, and gives the verdicts a serial
  run gives.

.DESCRIPTION
  What this holds, and why each is the thing that would break:

    A  The classifier reads CODE, not comments: a pattern in a comment does not
       pin a script, the same pattern in code does; a `# @timing-sensitive`
       declaration makes it exclusive; a parameter defaulting to the repo's
       literal path is injected rather than refused; any other literal repo
       path pins it to main. And the real suite's ten declared timing-sensitive
       scripts classify exclusive.
    B  A worker root mirrors the repo (junction per directory, hard link per
       file, its own zig-out of hard links) and tearing it down never reaches
       the real tree - PS 5.1's recursive delete follows junctions, so this is
       the arm that keeps a test run from emptying the repo.
    C  THE PLANTED OVERLAP (validation criterion 2). A stand-in app runs out of
       worker 1's zig-out; worker 2's own CleanSlate kill (Stop-RepoGhoztty,
       loaded from worker 2's mirror) and the runner's per-worker sweep both
       leave it alive, CleanSlate refuses worker 1's exe outright as "not under
       the repo", and worker 1's own kill does take it (the positive control:
       a kill that never kills anything would pass the first half).
    D  The schedule (criterion 3), measured from the fixture scripts' OWN
       timestamps rather than the runner's: a `# @timing-sensitive` script and
       an exclusive one overlap nothing, two main scripts never overlap, the
       parallel ones really do overlap, each worker child runs in its own root
       with its own LOCALAPPDATA / agent lineage / no inherited pane socket and
       an injected exe that exists. A script red beside others and green alone
       is re-run, reported PARALLEL-SENSITIVE, and scored by the alone run. And
       the overlap oracle itself goes red on a planted bad schedule.
    E  The same fixture set at -Width 1 and -Width 4 scores the same final
       verdicts (criterion 1 at fixture level; the real due set is compared in
       T1960's own validation).
    F  T1961. A STALE zig-out is refused before any script starts (planted:
       a source newer than the exe; the probe script must never run), with the
       fresh run as its positive control; a failed rebuild refuses, a rebuild
       that relinks nothing still clears it once; -FailFast starts nothing
       after the first red and names what it skipped; `due` orders the most
       specific harness first.
    G  T1993. A run from ANOTHER checkout (lane B's worktree) tests that
       checkout: fixtures default -Exe to a different "lane A" checkout, and
       every phase - worker, main, exclusive, serial, confirm - must launch the
       running checkout's exe (the bare run is the negative control that the
       default really names lane A). A script whose BODY resolves the literal is
       the planted pin: refused, never started, scored red; pinned to its own
       checkout it runs (positive control). The classifier's literal is the
       fixed D:\git\ghoztty, a sibling `<literal>-b` path is neither pinned nor
       injected, and a job that passes its own -Exe keeps it.
       T1994 (G9-G13): in that other checkout every run - worker or not - has
       an agent lineage of its own, because the box's default debug lineage is
       lane A's agent; a script that hardcodes the unscoped agent state dir
       cannot honor one and is refused there (never started), while in the
       literal checkout it runs under the default (positive control); the
       runner removes the Run-key values its lineages may have written.
    H  T2010. Nothing the runner calls can wedge it: no runner file calls WMI
       (its per-worker sweep once sat in Get-CimInstance through a provider-host
       stall and four finished scripts went unscored for half an hour), with a
       planted call as the checker's negative control; the WMI-free sweep still
       finds and kills (positive control); and a worker killed mid-run, a hung
       one past its declared timeout, and their neighbour are all scored
       promptly.
    I  T1230. A run that leaves durable state behind is RED: a fixture that
       passes but leaves a lineage-suffixed startup entry in the real Run key
       turns the runner's verdict and exit code red and names the entry (its
       own row stays PASS); -NoStateCheck lets it through and says so; a clean
       script stays GREEN with no state line (positive control). The entry is
       removed by this harness, and its suffix is one the clean slate sweeps.
    J  T3364. A tree kill that fails does not end the sweep: the old inline
       taskkill throws under Stop when taskkill reports on stderr (negative
       control), Stop-ApProcessTree reports the same failure without throwing
       and kills a killable tree (positive control), and a timed-out row whose
       planted tree killer fails the way taskkill did is still scored, names
       what could not be killed, has what is left of its tree (the script's
       powershell under the job's cmd.exe root) stopped, and the next row runs.
    K  T3839. A script on the @input-desktop-exception list is never started:
       a planted declared fixture is named NOT RUN with its reason and the run
       stays green; a run of only such scripts starts nothing; undeclared, the
       same script runs and is red (negative control); a "-Live only" entry
       refuses only the -Live run; and on the real list translucent-window.ps1
       is refused while guard-due reads its row as advisory.
    L  T3326. `due` does not re-run a row ACKED to an open task: a planted acked
       red is named ACKED, not run with its task, never started, and the run
       stays green; a row acked to the in-progress task runs (the turn working
       the red needs it), as do unacked rows and a script with one unacked row
       of two; an all-acked set starts nothing; -IncludeAcked runs the acked
       red and scores it red (negative control).

  The "app" here is a renamed copy of ping.exe started with no window, and the
  scripts are fixtures written into a throwaway repo under %TEMP%, so the run
  takes a minute or two and never shows anything on the user's desktop.

  Prints a single ALL PASS / N FAILURE(S) line, like every other script here.
  ASCII-only by design (PS 5.1 on this box mangles non-ASCII on rewrite).
#>
# @lineage-safe - 'local-agent-debug' appears only in fixture text; the "app" is a ping.exe copy and no agent ever starts
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'

$RepoRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
. (Join-Path $PSScriptRoot 'lib\TestScore.ps1')
. (Join-Path $RepoRoot 'scripts\lib\AcceptanceParallel.ps1')

$script:Failures = 0
$script:Passes = 0
function Check {
    param([string]$Name, [bool]$Ok, [string]$Detail = '')
    if ($Ok) { Write-Host ("PASS  {0}" -f $Name); $script:Passes++ }
    else {
        Write-Host ("FAIL  {0}{1}" -f $Name, $(if ($Detail) { " - $Detail" } else { '' }))
        $script:Failures++
    }
}

function Invoke-Child {
    # A child powershell's text, stderr included. PS 5.1 turns a native
    # command's stderr into ErrorRecords under `2>&1`, which THROW under
    # ErrorActionPreference=Stop - so this one call runs with Continue.
    param([string]$Command)
    $ErrorActionPreference = 'Continue'
    return @(& powershell -NoProfile -ExecutionPolicy Bypass -Command $Command 2>&1 | ForEach-Object { "$_" })
}

function Write-Fixture {
    param([string]$Path, [string]$Text)
    [IO.File]::WriteAllText($Path, $Text, (New-Object System.Text.UTF8Encoding($false)))
}

$tag = [guid]::NewGuid().ToString('N').Substring(0, 8)
$fake = Join-Path $env:TEMP "ap-repo-$tag"
$wbase = Get-AcceptanceWorkerBase -Repo $fake
$fixLog = Join-Path $env:TEMP "ap-log-$tag"
$fakeHeld = Join-Path $env:TEMP "ap-held-$tag"
$heldBase = Get-AcceptanceWorkerBase -Repo $fakeHeld
$planted = @()

function Remove-FakeTree {
    foreach ($p in $script:planted) { try { if (-not $p.HasExited) { $p.Kill(); [void]$p.WaitForExit(5000) } } catch {} }
    if (Test-Path -LiteralPath $heldBase) {
        $hwRoot = Join-Path $heldBase 'w1'
        if (Test-Path -LiteralPath $hwRoot) { Remove-AcceptanceWorkerRoot -Root $hwRoot }
        [IO.Directory]::Delete($heldBase, $true)
    }
    if (Test-Path -LiteralPath $fakeHeld) { Remove-ApLinkTree $fakeHeld }
    if (Test-Path -LiteralPath $wbase) {
        foreach ($w in (Get-ChildItem -LiteralPath $wbase -Directory -Force)) {
            if ($w.Name -like '*-local') { [IO.Directory]::Delete($w.FullName, $true) }
            else { Remove-AcceptanceWorkerRoot -Root $w.FullName }
        }
        [IO.Directory]::Delete($wbase, $true)
    }
    if (Test-Path -LiteralPath $fake) {
        foreach ($link in (Join-Path $fake 'test\win32\lib'), (Join-Path $fake 'scripts')) {
            if (Test-ApReparsePoint $link) { Remove-ApJunction $link }
        }
        Remove-ApLinkTree $fake
    }
    if (Test-Path -LiteralPath $fixLog) { [IO.Directory]::Delete($fixLog, $true) }
}

try {
    # ---- the throwaway repo ----------------------------------------------------
    foreach ($d in 'src', 'test\win32', 'zig-out\bin', 'zig-out\share', 'zig-out-other') {
        New-Item -ItemType Directory -Force (Join-Path $fake $d) | Out-Null
    }
    Write-Fixture (Join-Path $fake 'src\a.txt') 'source'
    Write-Fixture (Join-Path $fake 'build.zig') 'build'
    Write-Fixture (Join-Path $fake 'zig-out\share\x.txt') 'share'
    Copy-Item (Join-Path $env:SystemRoot 'System32\PING.EXE') (Join-Path $fake 'zig-out\bin\ghoztty.exe')
    # The real harness libs, through a junction, so a worker's CleanSlate is
    # loaded FROM the worker's mirror and derives the worker's root.
    cmd /d /c "mklink /J `"$(Join-Path $fake 'test\win32\lib')`" `"$(Join-Path $RepoRoot 'test\win32\lib')`"" | Out-Null
    # ...and the scripts\lib they load in turn (BuildMode.ps1 -> BuildCache.ps1).
    cmd /d /c "mklink /J `"$(Join-Path $fake 'scripts')`" `"$(Join-Path $RepoRoot 'scripts')`"" | Out-Null

    # ---- A: classifier -----------------------------------------------------------
    $lit = $fake
    $cls = @{
        'cls-plain'     = "param()`n'ALL PASS'`n"
        'cls-comment'   = "# Set-Clipboard and local-agent-debug only in a comment`n<# zig build here too #>`n'ALL PASS'`n"
        'cls-clip'      = "if (`$false) { Set-Clipboard 'x' }`n'ALL PASS'`n"
        'cls-timing'    = "# @timing-sensitive - fixture`n'ALL PASS'`n"
        'cls-unsafe'    = "# @parallel-unsafe`n'ALL PASS'`n"
        'cls-agentdir'  = "`$d = 'ghoztty\local-agent-debug'`n'ALL PASS'`n"
        'cls-inject'    = "param([string]`$Exe = '$lit\zig-out\bin\ghoztty.exe', [string]`$Repo = '$lit')`nif (-not (Test-Path `$Exe)) { `$Exe = '$lit\zig-out\bin\ghoztty.exe' }`n'ALL PASS'`n"
        'cls-literal'   = "`$x = '$lit\src\a.txt'`n'ALL PASS'`n"
    }
    foreach ($k in $cls.Keys) { Write-Fixture (Join-Path $fake "test\win32\$k.ps1") $cls[$k] }
    $c = @{}
    foreach ($k in $cls.Keys) { $c[$k] = Get-AcceptanceScriptClass -Path (Join-Path $fake "test\win32\$k.ps1") -RepoLiteral $lit }
    Check 'A1 a script with nothing shared is parallel' ($c['cls-plain'].Class -eq 'parallel') $c['cls-plain'].Class
    Check 'A2 patterns that appear only in comments do not pin a script' ($c['cls-comment'].Class -eq 'parallel') ($c['cls-comment'].Reasons -join '; ')
    Check 'A3 the clipboard in code makes it exclusive' ($c['cls-clip'].Class -eq 'exclusive') $c['cls-clip'].Class
    Check 'A4 # @timing-sensitive makes it exclusive' ($c['cls-timing'].Class -eq 'exclusive' -and ($c['cls-timing'].Reasons -join ' ') -match 'timing-sensitive') ($c['cls-timing'].Reasons -join '; ')
    Check 'A5 # @parallel-unsafe makes it exclusive' ($c['cls-unsafe'].Class -eq 'exclusive') $c['cls-unsafe'].Class
    Check 'A6 the unscoped agent state dir in code makes it main' ($c['cls-agentdir'].Class -eq 'main') $c['cls-agentdir'].Class
    $inj = $c['cls-inject']
    Check 'A7 repo-path parameter defaults and the Test-Path fallback are injected, not refused' `
        ($inj.Class -eq 'parallel' -and $inj.Inject['Exe'] -eq 'zig-out\bin\ghoztty.exe' -and $inj.Inject.Contains('Repo') -and $inj.Inject['Repo'] -eq '') `
        ("class=$($inj.Class) inject=$(($inj.Inject.Keys | ForEach-Object { "$_=$($inj.Inject[$_])" }) -join ',') reasons=$($inj.Reasons -join ';')")
    Check 'A8 any other literal repo path pins it to main' ($c['cls-literal'].Class -eq 'main') $c['cls-literal'].Class
    $marked = 'drag-perf', 'ipc-startup-latency', 'layout-capture-cost', 'pane-ingest-lag', 'profile-latency',
    'resize-debounce', 'resize-flicker', 'send-keys-soak', 'soak', 'chooser-session-cpu'
    $notExcl = @($marked | Where-Object { (Get-AcceptanceScriptClass -Path (Join-Path $PSScriptRoot "$_.ps1") -RepoLiteral $RepoRoot).Class -ne 'exclusive' })
    Check 'A9 the suite''s declared timing-sensitive scripts all classify exclusive' ($notExcl.Count -eq 0) ($notExcl -join ', ')
    foreach ($k in $cls.Keys) { Remove-Item -LiteralPath (Join-Path $fake "test\win32\$k.ps1") -Force }

    # The `due` job list, from the shape guard-due check -Json really prints
    # (an array). PS 5.1 hands a JSON array down as ONE object; the first cut
    # looped over that and answered "nothing is due" over 13 due rows.
    $gj = ConvertTo-Json -Depth 3 -InputObject @(
        [pscustomobject]@{ Name = 'a'; Kind = 'due'; Advisory = $false; Script = 'test\win32\a.ps1'; RunArgs = '' },
        [pscustomobject]@{ Name = 'b'; Kind = 'current'; Advisory = $false; Script = 'test\win32\b.ps1'; RunArgs = '' },
        [pscustomobject]@{ Name = 'c'; Kind = 'due'; Advisory = $true; Script = 'test\win32\c.ps1'; RunArgs = '' },
        [pscustomobject]@{ Name = 'd'; Kind = 'due'; Advisory = $false; Script = 'test\win32\d.ps1'; RunArgs = '-RequireX' },
        [pscustomobject]@{ Name = 'a2'; Kind = 'due'; Advisory = $false; Script = 'test\win32\a.ps1'; RunArgs = '' })
    $dj = @(Get-AcceptanceDueJobs -GuardJson $gj)
    Check 'A10 due = every blocking DUE row, once per script+args, with its run args' `
        ($dj.Count -eq 2 -and $dj[0].Script -eq 'test\win32\a.ps1' -and $dj[1].Script -eq 'test\win32\d.ps1' -and $dj[1].Args -eq '-RequireX') `
        (($dj | ForEach-Object { "$($_.Script) $($_.Args)" }) -join ' | ')

    # A timeout declaration counts only as a real comment. test\win32\suite-run.ps1
    # writes one into a fixture here-string, and the raw-line regex capped that
    # harness itself at 40s - the first `due` run scored it STALL.
    $hs = "`$f = @'`n# suite-timeout-sec: 40`n'@`n'ALL PASS'`n"
    $real = "# suite-timeout-sec: 1200`r`n'ALL PASS'`r`n"
    Check 'A11 a timeout declared in a real comment counts (CRLF too); one inside a here-string does not' `
        ((Get-ScriptTimeout -Text $real) -eq 1200 -and (Get-ScriptTimeout -Text $hs) -eq 0) `
        ("real=$(Get-ScriptTimeout -Text $real) herestring=$(Get-ScriptTimeout -Text $hs)")
    # T1166: and one that TRIED and did not parse is named, rather than read as
    # no declaration - agent-lineage-suites.ps1 lost its 900s to a missing colon.
    $typo = "# suite-timeout-sec 900`r`n'ALL PASS'`r`n"
    $tp = Get-ScriptTimeoutProblem -Text $typo
    Check 'A12 an unparseable declaration is reported; a good one, a here-string and silence are not' `
        ($tp -match "line 1: '# suite-timeout-sec 900'" -and -not (Get-ScriptTimeoutProblem -Text $real) -and
        -not (Get-ScriptTimeoutProblem -Text $hs) -and -not (Get-ScriptTimeoutProblem -Text "'ALL PASS'`n")) "problem=$tp"

    # ---- B: worker root ------------------------------------------------------------
    $w1 = Join-Path $wbase 'w1'; $w2 = Join-Path $wbase 'w2'
    $n1 = Sync-AcceptanceWorkerRoot -Repo $fake -Root $w1
    $n2 = Sync-AcceptanceWorkerRoot -Repo $fake -Root $w2
    Check 'B1 every top-level directory is a junction, the repo''s zig-out is a real directory' `
        ((Test-ApReparsePoint (Join-Path $w1 'src')) -and (Test-ApReparsePoint (Join-Path $w1 'test')) -and
        (Test-Path (Join-Path $w1 'zig-out\bin\ghoztty.exe')) -and -not (Test-ApReparsePoint (Join-Path $w1 'zig-out'))) ''
    Check 'B2 other zig-out* dirs are not mirrored' (-not (Test-Path (Join-Path $w1 'zig-out-other'))) ''
    Check 'B3 zig-out is hard-linked file for file' ($n1 -eq 2 -and $n2 -eq 2) "linked $n1 / $n2"
    Write-Fixture (Join-Path $fake 'src\a.txt') 'edited'
    Check 'B4 the mirror shows the live tree (an edit in the repo is visible through it)' `
        ((Get-Content -Raw (Join-Path $w1 'src\a.txt')) -eq 'edited') ''
    $again = Sync-AcceptanceWorkerRoot -Repo $fake -Root $w1
    Check 'B5 re-syncing an existing root is clean and idempotent' ($again -eq 2 -and (Test-ApReparsePoint (Join-Path $w1 'src'))) "linked $again"
    $probe = Join-Path $env:TEMP "ap-probe-$tag"
    Sync-AcceptanceWorkerRoot -Repo $fake -Root $probe | Out-Null
    Remove-AcceptanceWorkerRoot -Root $probe
    Check 'B6 tearing a root down removes it and leaves every mirrored file in the repo' `
        (-not (Test-Path $probe) -and (Test-Path (Join-Path $fake 'src\a.txt')) -and (Test-Path (Join-Path $fake 'build.zig')) -and
        (Test-Path (Join-Path $fake 'zig-out\bin\ghoztty.exe')) -and (Test-Path (Join-Path $fake 'test\win32\lib\CleanSlate.ps1'))) ''
    $trap = Join-Path $env:TEMP "ap-trap-$tag"
    New-Item -ItemType Directory -Force $trap | Out-Null
    cmd /d /c "mklink /J `"$(Join-Path $trap 'link')`" `"$(Join-Path $fake 'src')`"" | Out-Null
    $refused = $false
    try { Remove-ApLinkTree $trap } catch { $refused = $true }
    Check 'B7 the link-tree delete refuses a tree holding a junction (it would follow it)' `
        ($refused -and (Test-Path (Join-Path $fake 'src\a.txt'))) ''
    Remove-ApJunction (Join-Path $trap 'link'); [IO.Directory]::Delete($trap, $true)

    # T3121: a test process leaked from an earlier run is still running the
    # repo's exe, and the repo was rebuilt since - so the worker mirror's hard
    # link is the LAST name of a mapped image, which Windows will not delete.
    # The sync used to die there with a raw "Access denied" and no verdict.
    # Its own throwaway repo: worker 1/2 above also link the fixture exe, and
    # the planted shape needs the probe's link to be the only one left.
    New-Item -ItemType Directory -Force (Join-Path $fakeHeld 'zig-out\bin') | Out-Null
    Write-Fixture (Join-Path $fakeHeld 'build.zig') 'build'
    $heldRepoExe = Join-Path $fakeHeld 'zig-out\bin\ghoztty.exe'
    Copy-Item (Join-Path $env:SystemRoot 'System32\PING.EXE') $heldRepoExe
    $hw = Join-Path $heldBase 'w1'
    [void](Sync-AcceptanceWorkerRoot -Repo $fakeHeld -Root $hw)
    $psiH = New-Object System.Diagnostics.ProcessStartInfo -ArgumentList $heldRepoExe, '-n 120 127.0.0.1'
    $psiH.UseShellExecute = $false; $psiH.CreateNoWindow = $true; $psiH.RedirectStandardOutput = $true
    # The image is mapped by CreateProcess itself, before Start returns.
    $held = [System.Diagnostics.Process]::Start($psiH); $planted += $held
    # The "rebuild": the repo's name is deletable while the mirror's survives.
    [IO.File]::Delete($heldRepoExe)
    Copy-Item (Join-Path $env:SystemRoot 'System32\PING.EXE') $heldRepoExe
    $rawDenied = $false
    try { [IO.File]::Delete((Join-Path $hw 'zig-out\bin\ghoztty.exe')) } catch { $rawDenied = $true }
    Check 'B8 planted: the mirror''s link is the last name of a running image and cannot be deleted (negative control)' `
        ($rawDenied -and -not $held.HasExited) "denied=$rawDenied running=$(-not $held.HasExited)"
    $noTrashMsg = ''
    try { Remove-ApLinkTree -Path (Join-Path $hw 'zig-out') -HolderRoots @((Join-Path $fakeHeld 'zig-out')) } catch { $noTrashMsg = $_.Exception.Message }
    Check 'B9 without a trash dir the delete refuses naming the holding process (pid and image), not a raw Access denied' `
        ($noTrashMsg -match "pid $($held.Id) " -and $noTrashMsg -match [regex]::Escape($heldRepoExe)) $noTrashMsg
    $syncOut = @(Sync-AcceptanceWorkerRoot -Repo $fakeHeld -Root $hw 6>&1 | ForEach-Object { "$_" })
    $heldTrash = Join-Path $heldBase '.trash'
    $trashed = @(Get-ChildItem -LiteralPath $heldTrash -File -Force -ErrorAction SilentlyContinue)
    $warn = @($syncOut | Where-Object { $_ -match 'WARNING' }) -join ' '
    Check 'B10 the sync moves the held link aside, relinks the new build, and warns naming the holder' `
        ($trashed.Count -eq 1 -and $trashed[0].Name -like '*-ghoztty.exe' -and (Test-Path (Join-Path $hw 'zig-out\bin\ghoztty.exe')) -and
        ($syncOut -contains '1') -and $warn -match "pid $($held.Id) ") "trash=$($trashed.Count) out=$($syncOut -join ' | ')"
    $held.Kill(); [void]$held.WaitForExit(5000)
    [void](Sync-AcceptanceWorkerRoot -Repo $fakeHeld -Root $hw)
    Check 'B11 once the holder exits, the next sync empties the trash' (-not (Test-Path -LiteralPath $heldTrash)) ''

    # ---- C: the planted overlap -----------------------------------------------------
    $exe1 = Join-Path $w1 'zig-out\bin\ghoztty.exe'
    $exe2 = Join-Path $w2 'zig-out\bin\ghoztty.exe'
    $psi = New-Object System.Diagnostics.ProcessStartInfo -ArgumentList $exe1, '-n 120 127.0.0.1'
    $psi.UseShellExecute = $false; $psi.CreateNoWindow = $true; $psi.RedirectStandardOutput = $true
    $app1 = [System.Diagnostics.Process]::Start($psi); $planted += $app1
    Start-Sleep -Milliseconds 500
    $seen = @(Get-CimInstance Win32_Process -Filter "ProcessId=$($app1.Id)")
    Check 'C0 the stand-in app runs out of worker 1 (ExecutablePath is the worker path)' `
        ($seen.Count -eq 1 -and $seen[0].ExecutablePath -ieq $exe1) "$($seen[0].ExecutablePath)"

    $cs2 = Join-Path $w2 'test\win32\lib\CleanSlate.ps1'
    $cs1 = Join-Path $w1 'test\win32\lib\CleanSlate.ps1'
    $out2 = Invoke-Child ". '$cs2'; Stop-RepoGhoztty -Exe '$exe2' -SettleMs 0"
    Check 'C1 worker 2''s clean-slate kill leaves worker 1''s app alive' (-not $app1.HasExited) ($out2 -join ' | ')
    $out3 = Invoke-Child ". '$cs2'; try { Stop-RepoGhoztty -Exe '$exe1' -SettleMs 0; 'NOT REFUSED' } catch { 'REFUSED: ' + `$_.Exception.Message }"
    Check 'C2 worker 2''s CleanSlate refuses worker 1''s exe as not under its repo' `
        (($out3 -join ' ') -match 'REFUSED: .*not under the repo' -and -not $app1.HasExited) ($out3 -join ' | ')
    $swept = Stop-ApWorkerProcess -Root $w2
    Check 'C3 the runner''s per-worker sweep of worker 2 leaves worker 1''s app alive' ($swept -eq 0 -and -not $app1.HasExited) "swept $swept"
    $out4 = Invoke-Child ". '$cs1'; Stop-RepoGhoztty -Exe '$exe1' -SettleMs 0"
    $app1.WaitForExit(5000) | Out-Null
    Check 'C4 positive control: worker 1''s own clean-slate does kill it' ($app1.HasExited) ($out4 -join ' | ')

    # ---- D: the schedule ------------------------------------------------------------
    New-Item -ItemType Directory -Force (Join-Path $fixLog 'running') | Out-Null
    $prologue = @'
$me = Split-Path -Leaf $PSCommandPath
$start = Get-Date
$runFile = Join-Path $env:AP_FIXTURE_LOG ('running\' + [guid]::NewGuid().ToString('N'))
Set-Content -LiteralPath $runFile -Value $me
function Save-Record([string]$verdictKind, [int]$others) {
    Remove-Item -LiteralPath $runFile -Force -ErrorAction SilentlyContinue
    $rec = [pscustomobject]@{ name = $me; start = $start.ToString('o'); end = (Get-Date).ToString('o')
        root = $PSScriptRoot; local = $env:LOCALAPPDATA; inst = $env:GHOZTTY_AGENT_INSTANCE
        sock = $env:GHOZTTY_IPC_SOCKET; exe = $script:Exe; exeOk = [bool]($script:Exe -and (Test-Path $script:Exe)); others = $others }
    $rec | ConvertTo-Json -Compress | Set-Content -LiteralPath (Join-Path $env:AP_FIXTURE_LOG ($me + '.' + [guid]::NewGuid().ToString('N') + '.json'))
}
'@
    $exeParam = "param([string]`$Exe = '$fake\zig-out\bin\ghoztty.exe')`n"
    $fx = [ordered]@{
        'p1'     = $exeParam + $prologue + "Start-Sleep -Seconds 4`nSave-Record pass 0`n'ALL PASS'`n"
        'p2'     = $exeParam + $prologue + "Start-Sleep -Seconds 4`nSave-Record pass 0`n'ALL PASS'`n"
        'flaky'  = $exeParam + $prologue + "Start-Sleep -Seconds 2`n`$n = @(Get-ChildItem (Join-Path `$env:AP_FIXTURE_LOG 'running')).Count - 1`nSave-Record x `$n`nif (`$n -gt 0) { '1 FAILURE(S)'; exit 1 }`n'ALL PASS'`n"
        'p3'     = $exeParam + $prologue + "Start-Sleep -Seconds 4`nSave-Record pass 0`n'ALL PASS'`n"
        'p4'     = $exeParam + $prologue + "Start-Sleep -Seconds 3`nSave-Record pass 0`n'ALL PASS'`n"
        'tsens'  = "# @timing-sensitive - fixture`n" + $prologue + "Start-Sleep -Seconds 2`nSave-Record pass 0`n'ALL PASS'`n"
        'excl'   = $prologue + "if (`$false) { Set-Clipboard 'x' }`nStart-Sleep -Seconds 2`nSave-Record pass 0`n'ALL PASS'`n"
        'm1'     = $prologue + "`$d = 'local-agent-debug'`nStart-Sleep -Seconds 3`nSave-Record pass 0`n'ALL PASS'`n"
        'm2'     = $prologue + "`$d = 'local-agent-debug'`nStart-Sleep -Seconds 3`nSave-Record pass 0`n'ALL PASS'`n"
        'red'    = $prologue + "Save-Record fail 0`n'1 FAILURE(S)'`nexit 1`n"
        'skipper' = $prologue + "Save-Record skip 0`n'SKIP ALL: fixture box cannot answer'`nexit 0`n"
    }
    foreach ($k in $fx.Keys) { Write-Fixture (Join-Path $fake "test\win32\$k.ps1") $fx[$k] }
    $jobs = @($fx.Keys | ForEach-Object { [pscustomobject]@{ Script = "test\win32\$_.ps1"; Args = '' } })

    $env:AP_FIXTURE_LOG = $fixLog
    $env:GHOZTTY_IPC_SOCKET = '\\.\pipe\ap-fixture-must-not-leak'
    $priorInst = $env:GHOZTTY_AGENT_INSTANCE
    Remove-Item Env:GHOZTTY_AGENT_INSTANCE -ErrorAction SilentlyContinue
    $clock = [Diagnostics.Stopwatch]::StartNew()
    $res4 = @(Invoke-AcceptanceRun -Repo $fake -Jobs $jobs -Width 4 -LogDir (Join-Path $fixLog 'w4') -TimeoutSec 120 -RepoLiteral $fake)
    $clock.Stop()
    $wall4 = $clock.Elapsed.TotalSeconds
    $recs = @(Get-ChildItem -LiteralPath $fixLog -Filter *.json | ForEach-Object { Get-Content -Raw $_.FullName | ConvertFrom-Json } |
        ForEach-Object { $_ | Add-Member -NotePropertyName s -NotePropertyValue ([datetime]$_.start) -PassThru | Add-Member -NotePropertyName e -NotePropertyValue ([datetime]$_.end) -PassThru })
    Get-ChildItem -LiteralPath $fixLog -Filter *.json | Remove-Item -Force

    $ov = @(Test-AcceptanceOverlap -Results $res4)
    Check 'D1 the runner''s own timeline shows no schedule violation' ($ov.Count -eq 0) ($ov -join ' | ')
    function Test-Ov($a, $b) { return ($a.s -lt $b.e -and $b.s -lt $a.e) }
    $alone = @($recs | Where-Object { $_.name -in @('tsens.ps1', 'excl.ps1') })
    $hits = @(foreach ($x in $alone) { foreach ($y in $recs) { if ($y -ne $x -and (Test-Ov $x $y)) { "$($x.name)~$($y.name)" } } })
    Check 'D2 a timing-sensitive and an exclusive script overlap nothing (fixtures'' own clocks)' `
        ($alone.Count -eq 2 -and $hits.Count -eq 0) ("records=$($alone.Count) overlaps=" + ($hits -join ','))
    $mains = @($recs | Where-Object { $_.name -in @('m1.ps1', 'm2.ps1') })
    Check 'D3 two main-lane scripts never run at once' ($mains.Count -eq 2 -and -not (Test-Ov $mains[0] $mains[1])) ''
    $par = @($recs | Where-Object { $_.name -match '^p\d' })
    $pairs = 0
    for ($a = 0; $a -lt $par.Count; $a++) { for ($b = $a + 1; $b -lt $par.Count; $b++) { if (Test-Ov $par[$a] $par[$b]) { $pairs++ } } }
    $sumSec = ($res4 | Where-Object { $_.Phase -eq 'pool' } | ForEach-Object { ($_.Ended - $_.Started).TotalSeconds } | Measure-Object -Sum).Sum
    Check 'D4 the parallel scripts really ran side by side' ($par.Count -eq 4 -and $pairs -ge 3 -and $wall4 -lt $sumSec) ("overlapping pairs=$pairs wall=$([int]$wall4)s script-time=$([int]$sumSec)s")
    $roots = @($par | ForEach-Object { $_.root } | Sort-Object -Unique)
    $locals = @($par | ForEach-Object { $_.local } | Sort-Object -Unique)
    $insts = @($par | ForEach-Object { $_.inst } | Sort-Object -Unique)
    $okRoots = @($par | Where-Object { $_.root -like "$wbase\w*\test\win32" }).Count -eq $par.Count
    Check 'D5 each parallel child ran from a worker root, with a worker LOCALAPPDATA and agent lineage' `
        ($okRoots -and $roots.Count -ge 3 -and $locals.Count -eq $roots.Count -and $insts.Count -eq $roots.Count -and
        @($par | Where-Object { $_.inst -like 'apw*' -and $_.local -like "$wbase\w*-local" }).Count -eq $par.Count) `
        ("roots=$($roots -join ',') locals=$($locals.Count) insts=$($insts -join ',')")
    Check 'D6 no worker child inherited the caller''s pane socket' (@($par | Where-Object { $_.sock }).Count -eq 0) ''
    Check 'D7 the injected -Exe names the worker''s own copy, and it exists' `
        (@($par | Where-Object { $_.exeOk -and $_.exe -like "$wbase\w*\zig-out\bin\ghoztty.exe" }).Count -eq $par.Count) (($par | ForEach-Object { $_.exe }) -join ',')
    $nonpar = @($recs | Where-Object { $_.name -in @('m1.ps1', 'm2.ps1', 'tsens.ps1', 'excl.ps1') })
    Check 'D8 main and exclusive scripts ran from the real repo with the caller''s environment' `
        (@($nonpar | Where-Object { $_.root -eq (Join-Path $fake 'test\win32') -and $_.sock -and -not $_.inst }).Count -eq 4) ''
    $f4 = @(Get-AcceptanceFinal -Results $res4)
    $byName = @{}; foreach ($f in $f4) { $byName[$f.Name] = $f }
    Check 'D9 a red script stays red, a SKIP ALL scores skip' ($byName['red.ps1'].Kind -eq 'fail' -and $byName['skipper.ps1'].Kind -eq 'skip') ''
    $fl = $byName['flaky.ps1']
    Check 'D10 red beside others and green alone: re-run, PARALLEL-SENSITIVE, scored by the alone run' `
        ($fl.PoolKind -eq 'fail' -and $fl.AloneKind -eq 'pass' -and $fl.Kind -eq 'pass' -and $fl.ParallelSensitive) `
        ("pool=$($fl.PoolKind) alone=$($fl.AloneKind) final=$($fl.Kind)")
    Check 'D11 a script red both ways is not called parallel-sensitive' ($byName['red.ps1'].AloneKind -eq 'fail' -and -not $byName['red.ps1'].ParallelSensitive) ''

    # The oracle can go red: plant the three bad schedules it exists to catch.
    $t0 = Get-Date
    $mk = { param($n, $cl, $slot, $s, $e, $ph = 'pool') [pscustomobject]@{ Name = $n; Class = $cl; Slot = $slot; Phase = $ph; Started = $t0.AddSeconds($s); Ended = $t0.AddSeconds($e) } }
    $badX = @(Test-AcceptanceOverlap -Results @((& $mk 'a' 'exclusive' 0 0 10), (& $mk 'b' 'parallel' 1 5 15)))
    $badM = @(Test-AcceptanceOverlap -Results @((& $mk 'a' 'main' 0 0 10), (& $mk 'b' 'main' 0 5 15)))
    $badS = @(Test-AcceptanceOverlap -Results @((& $mk 'a' 'parallel' 2 0 10), (& $mk 'b' 'parallel' 2 5 15)))
    $good = @(Test-AcceptanceOverlap -Results @((& $mk 'a' 'parallel' 1 0 10), (& $mk 'b' 'parallel' 2 5 15), (& $mk 'c' 'main' 0 0 15), (& $mk 'd' 'exclusive' 0 16 20)))
    Check 'D12 negative control: the overlap oracle flags an exclusive overlap, two mains, and a reused slot' `
        ($badX.Count -eq 1 -and $badM.Count -eq 1 -and $badS.Count -eq 1 -and $good.Count -eq 0) "x=$($badX.Count) m=$($badM.Count) s=$($badS.Count) good=$($good.Count)"

    # ---- E: serial and parallel agree -----------------------------------------------
    $res1 = @(Invoke-AcceptanceRun -Repo $fake -Jobs $jobs -Width 1 -LogDir (Join-Path $fixLog 'w1') -TimeoutSec 120 -RepoLiteral $fake)
    $f1 = @(Get-AcceptanceFinal -Results $res1)
    $diff = @(foreach ($f in $f1) { if ($byName[$f.Name].Kind -ne $f.Kind) { "$($f.Name): serial=$($f.Kind) width4=$($byName[$f.Name].Kind)" } })
    Check 'E1 -Width 1 and -Width 4 score the same final verdicts' ($f1.Count -eq $f4.Count -and $diff.Count -eq 0) ($diff -join ' | ')
    Check 'E2 -Width 1 runs every script from the real repo, one at a time' `
        (@($res1 | Where-Object { $_.Class -eq 'serial' }).Count -eq $jobs.Count -and @(Test-AcceptanceOverlap -Results $res1).Count -eq 0) ''

    # ---- F: stale build refused up front, fail fast (T1961) -------------------------
    . (Join-Path $RepoRoot 'scripts\lib\AcceptanceFresh.ps1')
    $fexe = Join-Path $fake 'zig-out\bin\ghoztty.exe'
    $witness = Join-Path $fake 'zig-out\bin\.build-fresh-witness.json'
    $marker = Join-Path $fixLog 'probe-ran.txt'
    Write-Fixture (Join-Path $fake 'test\win32\probe.ps1') "Set-Content -LiteralPath (Join-Path `$env:AP_FIXTURE_LOG 'probe-ran.txt') -Value ran`n'ALL PASS'`n"
    $now = Get-Date
    function Set-FixtureAge([bool]$Stale) {
        # Stale: the newest source is newer than the exe. Fresh: the reverse.
        Remove-Item -LiteralPath $witness -Force -ErrorAction SilentlyContinue
        foreach ($f in (Join-Path $fake 'src\a.txt'), (Join-Path $fake 'build.zig')) { (Get-Item $f).LastWriteTime = $now.AddHours(-2) }
        (Get-Item $fexe).LastWriteTime = $now.AddHours(-1)
        if ($Stale) { (Get-Item (Join-Path $fake 'src\a.txt')).LastWriteTime = $now.AddMinutes(-5) }
    }
    function Invoke-Runner([string]$ArgText) {
        $ErrorActionPreference = 'Continue'
        $out = @(& powershell -NoProfile -ExecutionPolicy Bypass -Command "& '$RepoRoot\scripts\acceptance-parallel.ps1' $ArgText -Repo '$fake' -LogDir '$fixLog\runner'; exit `$LASTEXITCODE" 2>&1 | ForEach-Object { "$_" })
        return [pscustomobject]@{ Code = $LASTEXITCODE; Text = ($out -join "`n") }
    }

    Set-FixtureAge $true
    $r = Invoke-Runner "run -Scripts probe.ps1 -Width 1 -NoRebuild"
    Check 'F1 THE PLANTED STALE BUILD: the run is refused (exit 4) before any script starts' `
        ($r.Code -eq 4 -and $r.Text -match 'BUILD STALE - REFUSED, nothing launched' -and $r.Text -match 'src\\a\.txt' -and -not (Test-Path $marker)) `
        ("exit=$($r.Code) probeRan=$(Test-Path $marker) :: $($r.Text)")
    Set-FixtureAge $false
    $r = Invoke-Runner "run -Scripts probe.ps1 -Width 1 -NoRebuild"
    Check 'F2 positive control: the same run over a fresh exe starts the script and passes' `
        ($r.Code -eq 0 -and $r.Text -match 'BUILD FRESH' -and (Test-Path $marker)) ("exit=$($r.Code) :: $($r.Text)")
    Remove-Item -LiteralPath $marker -Force -ErrorAction SilentlyContinue

    Set-FixtureAge $true
    $p = Invoke-AcceptanceFreshPreflight -Repo $fake -Builder { param($x) $false }
    Check 'F3 a stale exe whose rebuild FAILS refuses the run' ($p.State -eq 'refused' -and -not $p.Ok -and $p.Line -match 'rebuild FAILED') $p.Line
    $script:builds = 0
    $p = Invoke-AcceptanceFreshPreflight -Repo $fake -Builder { param($x) $script:builds++; $true }
    $p2 = Invoke-AcceptanceFreshPreflight -Repo $fake -Builder { param($x) $script:builds++; $true }
    Check 'F4 a stale exe is rebuilt ONCE; a build that relinked nothing still clears it (witness), so the next ask builds nothing' `
        ($p.State -eq 'rebuilt' -and $p.Ok -and $p2.State -eq 'fresh' -and $script:builds -eq 1 -and (Test-Path $witness)) "first=$($p.State) second=$($p2.State) builds=$($script:builds)"
    Set-FixtureAge $false
    $p = Invoke-AcceptanceFreshPreflight -Repo $fake -Builder { throw 'a fresh exe must not be rebuilt' }
    Check 'F5 a fresh exe is not rebuilt' ($p.State -eq 'fresh' -and $p.Ok) $p.Line
    Rename-Item -LiteralPath $fexe -NewName 'ghoztty.exe.away'
    $p = Invoke-AcceptanceFreshPreflight -Repo $fake -NoRebuild
    Rename-Item -LiteralPath "$fexe.away" -NewName 'ghoztty.exe'
    Check 'F6 a missing exe is refused, not waved through' ($p.State -eq 'refused' -and $p.Line -match 'no ghoztty.exe') $p.Line

    # Fail fast: the first red stops anything new from starting.
    $ffJobs = @('red', 'p1', 'p2', 'p3', 'p4', 'excl') | ForEach-Object { [pscustomobject]@{ Script = "test\win32\$_.ps1"; Args = '' } }
    $ff1 = @(Invoke-AcceptanceRun -Repo $fake -Jobs $ffJobs -Width 1 -LogDir (Join-Path $fixLog 'ff1') -TimeoutSec 120 -RepoLiteral $fake -FailFast)
    Check 'F7 -FailFast at -Width 1: the red is the last thing that ran' ($ff1.Count -eq 1 -and $ff1[0].Name -eq 'red.ps1') (($ff1 | ForEach-Object { $_.Name }) -join ',')
    $ff2 = @(Invoke-AcceptanceRun -Repo $fake -Jobs $ffJobs -Width 2 -LogDir (Join-Path $fixLog 'ff2') -TimeoutSec 120 -RepoLiteral $fake -FailFast)
    $ran2 = @($ff2 | Where-Object { $_.Phase -eq 'pool' } | ForEach-Object { $_.Name })
    Check 'F8 -FailFast in the pool: the running neighbour finishes, nothing else starts, no exclusive, the red is still confirmed alone' `
        ($ran2.Count -eq 2 -and $ran2 -contains 'red.ps1' -and $ran2 -contains 'p1.ps1' -and $ran2 -notcontains 'excl.ps1' -and
        @($ff2 | Where-Object { $_.Phase -eq 'confirm' -and $_.Name -eq 'red.ps1' }).Count -eq 1) ("pool=" + ($ran2 -join ','))
    $ffAll = @(Invoke-AcceptanceRun -Repo $fake -Jobs @($ffJobs | Select-Object -Skip 1) -Width 2 -LogDir (Join-Path $fixLog 'ff3') -TimeoutSec 120 -RepoLiteral $fake -FailFast)
    Check 'F9 -FailFast with nothing red runs everything' (@($ffAll | Where-Object { $_.Phase -eq 'pool' }).Count -eq 5) "$($ffAll.Count)"
    $r = Invoke-Runner "run -Scripts 'red.ps1,probe.ps1' -Width 1 -FailFast"
    Check 'F10 the runner names what -FailFast never ran, and a skipped script is not GREEN' `
        ($r.Code -eq 1 -and $r.Text -match 'NOT RUN \(-FailFast stopped at the first red\): probe\.ps1' -and $r.Text -match 'ACCEPTANCE RED' -and -not (Test-Path $marker)) `
        ("exit=$($r.Code) :: $($r.Text)")
    Check 'F12 a red row names its log file, and the file is there' `
        ($r.Text -match '(?m)^\s+log: (.+red[^\r\n]*)$' -and (Test-Path -LiteralPath $Matches[1].Trim())) ("text=$($r.Text)")
    # T2146: an Assert that writes FAIL to stderr leaves the .log holding a bare
    # verdict; the red row must name the .err.log and quote the FAIL inline.
    # Control: red.ps1 writes nothing to stderr, so its row names no err log.
    Write-Fixture (Join-Path $fake 'test\win32\errred.ps1') "'  PASS: a check that passed'`n`$host.UI.WriteErrorLine('  FAIL: planted stderr assertion T2146')`n'1 FAILURE(S) - evidence: C:\x\t2146-fail-20261124.log'`nexit 1`n"
    $r = Invoke-Runner "run -Scripts errred.ps1 -Width 1"
    Check 'F14 a red row whose FAIL went to stderr names the .err.log and quotes the failing assertion' `
        ($r.Code -eq 1 -and $r.Text -match '(?m)^\s+err log: (.+errred[^\r\n]*\.err\.log)$' -and (Test-Path -LiteralPath $Matches[1].Trim()) -and
        $r.Text -match '(?m)^\s+> FAIL: planted stderr assertion T2146$' -and
        # a lowercase '-fail-' in an evidence path is not an assertion (seen live on close-undo)
        $r.Text -notmatch '(?m)^\s+> .*t2146-fail-') ("exit=$($r.Code) :: $($r.Text)")
    $r = Invoke-Runner "run -Scripts red.ps1 -Width 1"
    Check 'F15 control: a red row with an empty stderr names no err log and quotes no FAIL line' `
        ($r.Code -eq 1 -and $r.Text -match '(?m)^\s+log: ' -and $r.Text -notmatch 'err log:' -and $r.Text -notmatch '(?m)^\s+> ') ("exit=$($r.Code) :: $($r.Text)")

    # T1086: -List is the queue and nothing else. Planted stale build: a list
    # that checked the build would refuse (exit 4); one that ran would make the
    # probe's marker.
    Set-FixtureAge $true
    $r = Invoke-Runner "run -Scripts 'red.ps1,probe.ps1' -List"
    Set-FixtureAge $false
    Check 'F13 -List prints the queue in order and exits 0 without checking the build or starting a script' `
        ($r.Code -eq 0 -and $r.Text -match 'ACCEPTANCE LIST run: 2 script' -and $r.Text -match '(?s)1\. \S+\s+test\\win32\\red\.ps1.*2\. \S+\s+test\\win32\\probe\.ps1' -and
        $r.Text -notmatch 'BUILD ' -and -not (Test-Path $marker)) ("exit=$($r.Code) probeRan=$(Test-Path $marker) :: $($r.Text)")

    # Most specific harness first: the changed feature's own row before the sweeps.
    $oj = ConvertTo-Json -Depth 4 -InputObject @(
        [pscustomobject]@{ Kind = 'due'; Advisory = $false; Script = 'test\win32\audit.ps1'; RunArgs = ''; Files = @(1..400 | ForEach-Object { "f$_" }) },
        [pscustomobject]@{ Kind = 'due'; Advisory = $false; Script = 'test\win32\feature.ps1'; RunArgs = ''; Files = @('a', 'b', 'c') },
        [pscustomobject]@{ Kind = 'due'; Advisory = $false; Script = 'test\win32\mid.ps1'; RunArgs = ''; Files = @(1..9 | ForEach-Object { "m$_" }) },
        [pscustomobject]@{ Kind = 'due'; Advisory = $false; Script = 'test\win32\feature2.ps1'; RunArgs = ''; Files = @('x', 'y', 'z') })
    $order = (@(Get-AcceptanceDueJobs -GuardJson $oj) | ForEach-Object { Split-Path -Leaf $_.Script }) -join ','
    Check 'F11 due runs the most specific harness first, ties in guard order' ($order -eq 'feature.ps1,feature2.ps1,mid.ps1,audit.ps1') $order

    # ---- G: a run from ANOTHER checkout tests that checkout (T1993) ----------------
    # The fixtures default -Exe to "lane A" ($litA, a checkout that is not this
    # one), the way 283 real scripts default to D:\git\ghoztty while lane B runs
    # from D:\git\ghoztty-b. Before T1993 only a pooled worker had its -Exe
    # re-rooted: main, exclusive, serial and confirm runs launched lane A's exe.
    $litA = "$fake-a"
    $aExe = "$litA\zig-out\bin\ghoztty.exe"
    $gParam = "param([string]`$Exe = '$aExe')`n"
    $gx = [ordered]@{
        'gpar'  = $gParam + $prologue + "Save-Record pass 0`n'ALL PASS'`n"
        'gmain' = $gParam + $prologue + "`$t = '$litA\src\main.zig:9:1: error'`nSave-Record pass 0`n'ALL PASS'`n"
        'gagent' = $gParam + $prologue + "`$d = 'local-agent-debug'`nSet-Content -LiteralPath (Join-Path `$env:AP_FIXTURE_LOG 'gagent-ran.txt') -Value ran`nSave-Record pass 0`n'ALL PASS'`n"
        'gexcl' = "# @parallel-unsafe`n" + $gParam + $prologue + "Save-Record pass 0`n'ALL PASS'`n"
        'gred'  = $gParam + $prologue + "Save-Record fail 0`n'1 FAILURE(S)'`nexit 1`n"
        'gpin'  = $gParam + "`$repo = '$litA'`nSet-Content -LiteralPath (Join-Path `$env:AP_FIXTURE_LOG 'gpin-ran.txt') -Value ran`n'ALL PASS'`n"
        'gself' = "`$repo = '$fake'`nSet-Content -LiteralPath (Join-Path `$env:AP_FIXTURE_LOG 'gself-ran.txt') -Value ran`n'ALL PASS'`n"
        'gdata' = $gParam + "`$t = '$litA\src\main.zig:9:1: error'`n`$u = '$litA' # @repo-literal-fixture`n`$s = '$litA-b\x'`n'ALL PASS'`n"
        'gsafe' = "# @lineage-safe - fixture text only`n`$d = 'local-agent-debug'`n'ALL PASS'`n"
        'gbare' = "# @lineage-safe`n`$d = 'local-agent-debug'`n'ALL PASS'`n"
        'gsib'  = "param([string]`$Exe = '$litA-b\zig-out\bin\ghoztty.exe')`n'ALL PASS'`n"
        'gdef'  = "param([string]`$Exe = 'D:\git\ghoztty\zig-out\bin\ghoztty.exe')`n'ALL PASS'`n"
    }
    foreach ($k in $gx.Keys) { Write-Fixture (Join-Path $fake "test\win32\$k.ps1") $gx[$k] }
    $gpath = { param($n) Join-Path $fake "test\win32\$n.ps1" }
    $readRecs = {
        $r = @(Get-ChildItem -LiteralPath $fixLog -Filter *.json | ForEach-Object { Get-Content -Raw $_.FullName | ConvertFrom-Json })
        Get-ChildItem -LiteralPath $fixLog -Filter *.json | Remove-Item -Force
        return $r
    }
    [void](& $readRecs)

    $cp = Get-AcceptanceScriptClass -Path (& $gpath 'gpin') -RepoLiteral $litA
    $cd = Get-AcceptanceScriptClass -Path (& $gpath 'gdata') -RepoLiteral $litA
    $cs = Get-AcceptanceScriptClass -Path (& $gpath 'gsib') -RepoLiteral $litA
    $cdef = Get-AcceptanceScriptClass -Path (& $gpath 'gdef')
    Check 'G1 a body that resolves the literal is PINNED; a parser fixture, a marked line and a sibling checkout are not' `
        (@($cp.Pinned).Count -eq 1 -and @($cp.Pinned)[0] -match '^line 2: ' -and @($cd.Pinned).Count -eq 0 -and @($cs.Pinned).Count -eq 0) `
        ("gpin=[$(@($cp.Pinned) -join ';')] gdata=[$(@($cd.Pinned) -join ';')] gsib=[$(@($cs.Pinned) -join ';')]")
    Check 'G2 a sibling checkout''s path (<literal>-b) is not injected as if it were the literal' (-not $cs.Inject.Contains('Exe')) ''
    Check 'G3 with no -RepoLiteral the literal is the fixed D:\git\ghoztty, not the caller''s repo' `
        ($cdef.Inject['Exe'] -eq 'zig-out\bin\ghoztty.exe') ("inject=$(($cdef.Inject.Keys | ForEach-Object { "$_=$($cdef.Inject[$_])" }) -join ',')")

    # The oracle can see the difference: run bare, the default IS lane A's exe.
    $null = Invoke-Child "& '$(& $gpath 'gmain')'"
    $bare = @(& $readRecs)
    Check 'G4 negative control: run with no arguments, the fixture''s -Exe is lane A''s' `
        ($bare.Count -eq 1 -and $bare[0].exe -eq $aExe) ("exe=$($bare[0].exe)")

    $gJobs = @('gpar', 'gmain', 'gexcl', 'gred', 'gpin', 'gagent') | ForEach-Object { [pscustomobject]@{ Script = "test\win32\$_.ps1"; Args = '' } }
    foreach ($wd in 4, 1) {
        $gr = @(Invoke-AcceptanceRun -Repo $fake -Jobs $gJobs -Width $wd -LogDir (Join-Path $fixLog "g$wd") -TimeoutSec 120 -RepoLiteral $litA)
        $recsG = @(& $readRecs)
        $phases = @($gr | Where-Object { $_.Phase -ne 'refused' } | ForEach-Object { "$($_.Class)/$($_.Phase)" } | Sort-Object -Unique)
        $leak = @($recsG | Where-Object { -not $_.exe -or $_.exe.StartsWith($litA, [StringComparison]::OrdinalIgnoreCase) -or -not $_.exeOk })
        $want = $(if ($wd -gt 1) { 5 } else { 4 })  # width 4: gred pool + confirm
        Check "G5 width ${wd}: every phase that ran ($($phases -join ', ')) launched THIS checkout's exe, none lane A's" `
            ($recsG.Count -eq $want -and $leak.Count -eq 0) ("records=$($recsG.Count)/$want exes=" + (($recsG | ForEach-Object { "$($_.name)=$($_.exe)" }) -join ' '))
        $pinRow = @($gr | Where-Object { $_.Name -eq 'gpin.ps1' })
        $fin = @(Get-AcceptanceFinal -Results $gr | Where-Object { $_.Name -eq 'gpin.ps1' })
        Check "G6 width ${wd}: THE PLANTED PIN is refused - never started, scored red, never confirmed" `
            ($pinRow.Count -eq 1 -and $pinRow[0].Kind -eq 'refused' -and $pinRow[0].Line -match 'REFUSED.*line 2' -and
            -not (Test-Path (Join-Path $fixLog 'gpin-ran.txt')) -and $fin.Count -eq 1 -and $fin[0].Kind -eq 'refused' -and
            @(Test-AcceptanceOverlap -Results $gr).Count -eq 0) ("rows=$($pinRow.Count) kind=$($pinRow[0].Kind) line=$($pinRow[0].Line)")
        # T1994: the default debug lineage in another checkout is LANE A's agent.
        $agRow = @($gr | Where-Object { $_.Name -eq 'gagent.ps1' })
        Check "G9 width ${wd}: a script hardcoding the unscoped agent state dir is refused here - never started, scored red" `
            ($agRow.Count -eq 1 -and $agRow[0].Kind -eq 'refused' -and $agRow[0].Line -match 'cannot run under its own agent lineage' -and
            -not (Test-Path (Join-Path $fixLog 'gagent-ran.txt'))) ("rows=$($agRow.Count) kind=$($agRow[0].Kind) line=$($agRow[0].Line)")
        $noInst = @($recsG | Where-Object { [string]$_.inst -notmatch '^(apm|apw\d+)-\d+$' })
        Check "G10 width ${wd}: every run from this checkout - worker or not - had an agent lineage of its own (none on the box default)" `
            ($recsG.Count -eq $want -and $noInst.Count -eq 0) ("lineages=" + (($recsG | ForEach-Object { "$($_.name)=$($_.inst)" }) -join ' '))
    }
    $ownJobs = @('gagent') | ForEach-Object { [pscustomobject]@{ Script = "test\win32\$_.ps1"; Args = '' } }
    $go = @(Invoke-AcceptanceRun -Repo $fake -Jobs $ownJobs -Width 1 -LogDir (Join-Path $fixLog 'gown') -TimeoutSec 120 -RepoLiteral $fake)
    $or = @(& $readRecs)
    Check 'G11 positive control: in the literal checkout the same script runs, under the box default lineage (lane A unchanged)' `
        ($go.Count -eq 1 -and $go[0].Kind -eq 'pass' -and $or.Count -eq 1 -and -not $or[0].inst) ("kind=$($go[0].Kind) $($go[0].Line) inst=$($or[0].inst)")
    Remove-Item -LiteralPath (Join-Path $fixLog 'gagent-ran.txt') -ErrorAction SilentlyContinue
    $csafe = Get-AcceptanceScriptClass -Path (& $gpath 'gsafe') -RepoLiteral $litA
    $cbare = Get-AcceptanceScriptClass -Path (& $gpath 'gbare') -RepoLiteral $litA
    $cag = Get-AcceptanceScriptClass -Path (& $gpath 'gagent') -RepoLiteral $litA
    Check 'G14 a reasoned # @lineage-safe clears the refusal (still main); a bare marker does not' `
        (@($cag.Unscoped).Count -eq 1 -and @($csafe.Unscoped).Count -eq 0 -and $csafe.Class -eq 'main' -and @($cbare.Unscoped).Count -eq 1) `
        ("gagent=[$(@($cag.Unscoped) -join ';')] gsafe=[$(@($csafe.Unscoped) -join ';')]/$($csafe.Class) gbare=[$(@($cbare.Unscoped) -join ';')]")
    $mEnv = Get-AcceptanceMainEnv -Foreign $true -RunnerPid 4242
    $lEnv = Get-AcceptanceMainEnv -Foreign $false
    Check 'G12 the non-worker lineage is minted only for another checkout, run-unique, inside the 24-char cap' `
        ($mEnv['GHOZTTY_AGENT_INSTANCE'] -eq 'apm-4242' -and $lEnv.Count -eq 0) ("foreign=$($mEnv['GHOZTTY_AGENT_INSTANCE']) literal-count=$($lEnv.Count)")
    # The runner removes what its lineages may have left in the Run key (T1168's
    # leak, for the lineages the RUNNER mints). A pid-unique value, planted here.
    $rkSub = 'Software\Microsoft\Windows\CurrentVersion\Run'
    $rkInst = "aptest$PID"
    $rk = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey($rkSub, $true)
    try { $rk.SetValue("GhozttyAgent-debug-$rkInst", 'C:
onexistent\ghoztty-agent.exe') } finally { $rk.Close() }
    $rkGone = Remove-ApLineageRunKeys -Instances @($rkInst, $null)
    $rk = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey($rkSub, $false)
    try { $rkLeft = $rk.GetValue("GhozttyAgent-debug-$rkInst") } finally { $rk.Close() }
    Check 'G13 a runner-minted lineage''s autostart value is removed at the end (planted, then gone)' ($rkGone -eq 1 -and $null -eq $rkLeft) ("removed=$rkGone left=$rkLeft")
    $gs = @(Invoke-AcceptanceRun -Repo $fake -Jobs @([pscustomobject]@{ Script = 'test\win32\gself.ps1'; Args = '' }) -Width 1 -LogDir (Join-Path $fixLog 'gself') -TimeoutSec 120 -RepoLiteral $fake)
    Check 'G7 positive control: a script pinned to the checkout it runs from is not refused' `
        ($gs.Count -eq 1 -and $gs[0].Kind -eq 'pass' -and (Test-Path (Join-Path $fixLog 'gself-ran.txt'))) ("kind=$($gs[0].Kind) $($gs[0].Line)")
    $own = Join-Path $fake 'zig-out\bin\ghoztty.exe'
    $ga = @(Invoke-AcceptanceRun -Repo $fake -Jobs @([pscustomobject]@{ Script = 'test\win32\gpar.ps1'; Args = "-Exe $own" }) -Width 1 -LogDir (Join-Path $fixLog 'gargs') -TimeoutSec 120 -RepoLiteral $litA)
    $ar = @(& $readRecs)
    Check 'G8 a -Exe the job''s own arguments pass is obeyed, not doubled' `
        ($ga.Count -eq 1 -and $ga[0].Kind -eq 'pass' -and $ar.Count -eq 1 -and $ar[0].exe -eq $own) ("kind=$($ga[0].Kind) $($ga[0].Line) exe=$($ar[0].exe)")
    if ($priorInst) { $env:GHOZTTY_AGENT_INSTANCE = $priorInst }

    # ---- H: nothing the runner calls can wedge it (T2010) ---------------------------
    # The runner scores every job, and enforces every timeout, on one thread. On
    # 2026-10-16 its per-worker sweep sat in Get-CimInstance while the WMI
    # provider host stalled, and never came back: four scripts finished and went
    # unscored, and the 1800s timeout could not fire. So no runner file may call
    # WMI (read from CODE, comments stripped, so the explanation above is legal).
    $wmiRx = '(?i)Get-CimInstance|Get-WmiObject|\bgwmi\b|Invoke-CimMethod|Get-CimAssociatedInstance|\[wmi(class|searcher)?\]|ManagementObjectSearcher'
    $findWmi = {
        param($p)
        $code = -join (Get-ApCodeText -Path $p).Chars
        $n = 0
        foreach ($l in ($code -split "`n")) { $n++; if ($l -match $wmiRx) { "$(Split-Path -Leaf $p):${n}: $($l.Trim())" } }
    }
    $runnerFiles = @('scripts\lib\AcceptanceParallel.ps1', 'scripts\acceptance-parallel.ps1', 'scripts\lib\RunVerdict.ps1', 'scripts\lib\AcceptanceFresh.ps1')
    $wmiHits = @(foreach ($rf in $runnerFiles) { & $findWmi (Join-Path $RepoRoot $rf) })
    Write-Fixture (Join-Path $fake 'test\win32\hwmi.ps1') "# Get-CimInstance only in a comment`n`$x = @(Get-CimInstance Win32_Process)`n"
    Write-Fixture (Join-Path $fake 'test\win32\hcomment.ps1') "# Get-CimInstance only in a comment`n<# Get-WmiObject here too #>`n'ALL PASS'`n"
    $plantHit = @(& $findWmi (Join-Path $fake 'test\win32\hwmi.ps1'))
    $commentHit = @(& $findWmi (Join-Path $fake 'test\win32\hcomment.ps1'))
    Check 'H1 no runner file calls WMI (the checker flags a planted call on its line, and ignores one in a comment)' `
        ($wmiHits.Count -eq 0 -and $plantHit.Count -eq 1 -and $plantHit[0] -match ':2: ' -and $commentHit.Count -eq 0) `
        ("runner=[$($wmiHits -join ' | ')] planted=[$($plantHit -join ' | ')] comment=[$($commentHit -join ' | ')]")

    # The WMI-free sweep still finds and kills: the positive control C3 lacks.
    $psiH = New-Object System.Diagnostics.ProcessStartInfo -ArgumentList $exe1, '-n 120 127.0.0.1'
    $psiH.UseShellExecute = $false; $psiH.CreateNoWindow = $true; $psiH.RedirectStandardOutput = $true
    $appH = [System.Diagnostics.Process]::Start($psiH); $planted += $appH
    Start-Sleep -Milliseconds 500
    $under = @(Get-ApProcessesUnder -Prefix ((Join-Path $w1 'zig-out') + '\'))
    $sweptH = Stop-ApWorkerProcess -Root $w1
    $appH.WaitForExit(5000) | Out-Null
    Check 'H2 positive control: the WMI-free sweep finds the app under worker 1 by its image path and kills it' `
        (@($under | Where-Object { $_.Id -eq $appH.Id -and $_.Path -ieq $exe1 }).Count -eq 1 -and $sweptH -ge 1 -and $appH.HasExited) `
        ("found=$(($under | ForEach-Object { "$($_.Id)=$($_.Path)" }) -join ',') swept=$sweptH exited=$($appH.HasExited)")

    # THE TASK'S FIXTURE: a worker killed mid-run is scored when it dies, a hung
    # one when its declared timeout runs out, and the neighbour beside them is
    # scored too - all well inside the 90s either would take on its own.
    $hx = [ordered]@{
        'hvictim' = "Set-Content -LiteralPath (Join-Path `$env:AP_FIXTURE_LOG 'hvictim.pid') -Value `$PID`nStart-Sleep -Seconds 90`n'ALL PASS'`n"
        'hhang'   = "# suite-timeout-sec: 6`nStart-Sleep -Seconds 90`n'ALL PASS'`n"
        'hok'     = "Start-Sleep -Seconds 2`n'ALL PASS'`n"
    }
    foreach ($k in $hx.Keys) { Write-Fixture (Join-Path $fake "test\win32\$k.ps1") $hx[$k] }
    $pidFile = Join-Path $fixLog 'hvictim.pid'
    $killer = "`$f = '$pidFile'; `$t = (Get-Date).AddSeconds(60); while (-not (Test-Path `$f) -and (Get-Date) -lt `$t) { Start-Sleep -Milliseconds 200 }; Start-Sleep -Seconds 2; Stop-Process -Id ([int](Get-Content `$f | Select-Object -First 1)) -Force"
    $kpsi = New-Object System.Diagnostics.ProcessStartInfo 'powershell.exe'
    $kpsi.Arguments = "-NoProfile -ExecutionPolicy Bypass -Command `"$killer`""
    $kpsi.UseShellExecute = $false; $kpsi.CreateNoWindow = $true
    $killProc = [System.Diagnostics.Process]::Start($kpsi); $planted += $killProc
    $hJobs = @($hx.Keys | ForEach-Object { [pscustomobject]@{ Script = "test\win32\$_.ps1"; Args = '' } })
    $hClock = [Diagnostics.Stopwatch]::StartNew()
    $hr = @(Invoke-AcceptanceRun -Repo $fake -Jobs $hJobs -Width 4 -LogDir (Join-Path $fixLog 'h') -TimeoutSec 120 -RepoLiteral $fake -NoConfirm)
    $hClock.Stop()
    $hBy = @{}; foreach ($r in $hr) { $hBy[$r.Name] = $r }
    $dur = { param($r) if ($r) { [int]($r.Ended - $r.Started).TotalSeconds } else { -1 } }
    $vic = $hBy['hvictim.ps1']; $hang = $hBy['hhang.ps1']; $ok = $hBy['hok.ps1']
    Check 'H3 a worker killed mid-run is scored red as soon as it dies, not left running' `
        ($vic -and $vic.Kind -notin @('pass', 'skip', 'stall') -and (& $dur $vic) -lt 30) ("kind=$($vic.Kind) $(& $dur $vic)s line=$($vic.Line)")
    Check 'H4 a hung worker is scored stall when its declared timeout runs out' `
        ($hang -and $hang.Kind -eq 'stall' -and (& $dur $hang) -lt 30) ("kind=$($hang.Kind) $(& $dur $hang)s")
    Check 'H5 the neighbour is scored, and the whole run ends well inside either script''s 90s' `
        ($ok -and $ok.Kind -eq 'pass' -and $hr.Count -eq 3 -and $hClock.Elapsed.TotalSeconds -lt 45) `
        ("rows=$($hr.Count) ok=$($ok.Kind) wall=$([int]$hClock.Elapsed.TotalSeconds)s")

    # ---- J: a tree kill that fails does not take the sweep down (T3364) ------------
    # PID 999999 is never a live process (Windows pids are multiples of 4), so
    # taskkill always answers it on stderr - the same channel as the
    # "could not be terminated" line that ended the 2026-11-21 sweep.
    $j1Threw = $false
    try { & { $ErrorActionPreference = 'Stop'; & taskkill.exe /T /F /PID 999999 *> $null } } catch { $j1Threw = $true }
    Check 'J1 negative control: the old inline taskkill throws under Stop when taskkill reports a failure' $j1Threw
    # An already-exited root is the "not found" shape: the gap between the
    # timeout check and the kill.
    $j2p = [System.Diagnostics.Process]::Start((New-Object System.Diagnostics.ProcessStartInfo 'cmd.exe' -Property @{ Arguments = '/c exit 0'; UseShellExecute = $false; CreateNoWindow = $true }))
    [void]$j2p.WaitForExit(10000)
    $j2 = $null; $j2Err = ''
    try { $j2 = & { $ErrorActionPreference = 'Stop'; Stop-ApProcessTree -Process $j2p } } catch { $j2Err = $_.Exception.Message }
    Check 'J2 Stop-ApProcessTree reports the same failure under Stop instead of throwing, with taskkill''s reason' `
        ($j2 -and -not $j2.Ok -and $j2.Message -match 'not found|ERROR' -and -not $j2Err) ("err=$j2Err ok=$($j2.Ok) msg=$($j2.Message)")
    $jpsi = New-Object System.Diagnostics.ProcessStartInfo 'ping.exe'
    $jpsi.Arguments = '-n 60 127.0.0.1'; $jpsi.UseShellExecute = $false; $jpsi.CreateNoWindow = $true
    $jp = [System.Diagnostics.Process]::Start($jpsi); $planted += $jp
    $j3 = & { $ErrorActionPreference = 'Stop'; Stop-ApProcessTree -Process $jp }
    $j3Gone = $jp.WaitForExit(5000)
    Check 'J3 positive control: a killable tree is killed and reported Ok' ($j3.Ok -and $j3Gone) ("ok=$($j3.Ok) exited=$j3Gone msg=$($j3.Message)")

    # The runner level: a timed-out row whose tree kill fails the way taskkill
    # did must still be scored, name what could not be killed, and leave the next
    # row to run. The planted killer kills nothing, so the root it leaves alive
    # proves the fallback too.
    $jStub = Join-Path $fixLog 'jkill.cmd'; $jMark = Join-Path $fixLog 'jkill.ran'
    Write-Fixture $jStub ("@echo off`r`necho ran>`"$jMark`"`r`necho ERROR: The process with PID 4242 (child process of PID 4141) could not be terminated. 1>&2`r`nexit /b 1`r`n")
    $jx = [ordered]@{
        'jhang' = "# suite-timeout-sec: 5`nSet-Content -LiteralPath (Join-Path `$env:AP_FIXTURE_LOG 'jhang.pid') -Value `$PID`nStart-Sleep -Seconds 90`n'ALL PASS'`n"
        'jnext' = "'ALL PASS'`n"
    }
    foreach ($k in $jx.Keys) { Write-Fixture (Join-Path $fake "test\win32\$k.ps1") $jx[$k] }
    $jJobs = @($jx.Keys | ForEach-Object { [pscustomobject]@{ Script = "test\win32\$_.ps1"; Args = '' } })
    $script:ApTreeKillExe = $jStub
    $jr = @(); $jErr = ''
    try { $jr = @(Invoke-AcceptanceRun -Repo $fake -Jobs $jJobs -Width 1 -LogDir (Join-Path $fixLog 'j') -TimeoutSec 120 -RepoLiteral $fake -NoConfirm) }
    catch { $jErr = "$($_.Exception.Message) at $($_.InvocationInfo.ScriptLineNumber)" }
    finally { $script:ApTreeKillExe = 'taskkill.exe' }
    $jBy = @{}; foreach ($r in $jr) { $jBy[$r.Name] = $r }
    $jh = $jBy['jhang.ps1']; $jn = $jBy['jnext.ps1']
    Check 'J4 a timed-out row whose tree kill fails is still scored, and the run returns instead of throwing' `
        (-not $jErr -and (Test-Path $jMark) -and $jh -and $jh.Kind -eq 'stall') ("err=$jErr stubRan=$(Test-Path $jMark) kind=$($jh.Kind)")
    Check 'J5 the row names what could not be killed' ($jh -and $jh.Line -match 'tree kill incomplete: .*could not be terminated') "line=$($jh.Line)"
    Check 'J6 the next row still runs and passes' ($jn -and $jn.Kind -eq 'pass' -and $jr.Count -eq 2) ("rows=$($jr.Count) next=$($jn.Kind)")
    $jPid = 0; try { $jPid = [int](Get-Content (Join-Path $fixLog 'jhang.pid') | Select-Object -First 1) } catch {}
    $jAlive = $false; if ($jPid) { try { $jAlive = -not ([System.Diagnostics.Process]::GetProcessById($jPid)).HasExited } catch {} }
    Check 'J7 the hung script the failed tree kill left alive (a child of the job''s cmd.exe root) is stopped directly' ($jPid -gt 0 -and -not $jAlive) "pid=$jPid alive=$jAlive"
    if ($jAlive) { Stop-Process -Id $jPid -Force -ErrorAction SilentlyContinue }

    # ---- I: a run that leaves durable state behind is RED (T1230) -------------------
    # The fixture passes on its own terms and leaves a lineage-suffixed startup
    # entry in the user's real Run key - the T1168 shape. The suffix is one the
    # clean slate sweeps, so even a harness killed here leaves nothing for long.
    Set-FixtureAge $false
    $script:t1230Value = "GhozttyAgent-t1230probe$tag"
    Write-Fixture (Join-Path $fake 'test\win32\ileak.ps1') ("`$k = [Microsoft.Win32.Registry]::CurrentUser.CreateSubKey('Software\Microsoft\Windows\CurrentVersion\Run')`n" +
        "`$k.SetValue('$script:t1230Value', 'C:\t1230\ghoztty-agent.exe'); `$k.Close()`n'ALL PASS'`n")
    $r = Invoke-Runner "run -Scripts ileak.ps1 -Width 1 -NoRebuild -StateSettleSeconds 1"
    Check 'I1 a passing script that leaves a startup entry behind turns the run RED (exit 1) and names the entry' `
        ($r.Code -eq 1 -and $r.Text -match "PERSISTENT STATE CHANGED: run ADDED $([regex]::Escape($script:t1230Value))" -and
        $r.Text -match 'ACCEPTANCE RED' -and $r.Text -match 'state-changes=1') ("exit=$($r.Code) :: $($r.Text)")
    Check 'I2 the script row itself is still PASS - the red is the machine, not the script' ($r.Text -match 'PASS\s+ileak\.ps1') $r.Text
    $rk = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey('Software\Microsoft\Windows\CurrentVersion\Run', $true)
    try { $rk.DeleteValue($script:t1230Value, $false) } finally { $rk.Close() }
    $r = Invoke-Runner "run -Scripts ileak.ps1 -Width 1 -NoRebuild -NoStateCheck"
    Check 'I3 -NoStateCheck lets the same run through and says the check was skipped' `
        ($r.Code -eq 0 -and $r.Text -match 'PERSISTENT STATE: not checked \(-NoStateCheck\)') ("exit=$($r.Code) :: $($r.Text)")
    $rk = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey('Software\Microsoft\Windows\CurrentVersion\Run', $true)
    try { $rk.DeleteValue($script:t1230Value, $false) } finally { $rk.Close() }
    $r = Invoke-Runner "run -Scripts probe.ps1 -Width 1 -NoRebuild"
    Check 'I4 positive control: a script that leaves nothing behind is GREEN with no state line' `
        ($r.Code -eq 0 -and $r.Text -match 'ACCEPTANCE GREEN' -and $r.Text -notmatch 'PERSISTENT STATE') ("exit=$($r.Code) :: $($r.Text)")

    # ---- K: an @input-desktop-exception script is never started (T3839) ----------
    # The fake repo's test\win32\lib is a JUNCTION to the real one, so the
    # fixture declaration list lives in $fixLog and is passed explicitly; nothing
    # here may write under $fake\test\win32\lib. idesk.ps1 leaves a marker if it runs.
    $kDecl = Join-Path $fixLog 'TestDesktop-fixture.ps1'
    $kMark = Join-Path $fixLog 'idesk-ran.txt'
    $kTwMark = Join-Path $fixLog 'tw-ran.txt'
    Write-Fixture (Join-Path $fake 'test\win32\idesk.ps1') "Set-Content -LiteralPath (Join-Path `$env:AP_FIXTURE_LOG 'idesk-ran.txt') -Value ran`n'1 FAILURE(S)'`nexit 1`n"
    Write-Fixture (Join-Path $fake 'test\win32\translucent-window.ps1') "Set-Content -LiteralPath (Join-Path `$env:AP_FIXTURE_LOG 'tw-ran.txt') -Value ran`n'1 FAILURE(S)'`nexit 1`n"
    Write-Fixture $kDecl "# @input-desktop-exception: idesk.ps1 -- (T3839) fixture: photographs the input desktop.`n"
    Remove-Item -LiteralPath $marker, $kMark, $kTwMark -Force -ErrorAction SilentlyContinue
    $r = Invoke-Runner "run -Scripts 'idesk.ps1,probe.ps1' -Width 1 -NoRebuild -NoStateCheck -InputDesktopList '$kDecl'"
    Check 'K1 THE PLANTED INPUT-DESKTOP SCRIPT is never started, is named NOT RUN with its reason, and the run stays GREEN' `
        ($r.Code -eq 0 -and $r.Text -match 'NOT RUN \(input-desktop-exception\) idesk\.ps1: \(T3839\) fixture' -and
        $r.Text -match 'ACCEPTANCE GREEN' -and $r.Text -match 'input-desktop-not-run=1' -and
        -not (Test-Path $kMark) -and (Test-Path $marker)) ("exit=$($r.Code) ideskRan=$(Test-Path $kMark) probeRan=$(Test-Path $marker) :: $($r.Text)")
    $r = Invoke-Runner "run -Scripts idesk.ps1 -Width 1 -NoRebuild -NoStateCheck -InputDesktopList '$kDecl'"
    Check 'K2 a run holding ONLY input-desktop scripts starts nothing and exits 0' `
        ($r.Code -eq 0 -and $r.Text -match 'nothing runnable - 1 script\(s\) NOT RUN' -and $r.Text -notmatch 'BUILD ' -and -not (Test-Path $kMark)) ("exit=$($r.Code) :: $($r.Text)")
    # The DEFAULT list is the checkout's own TestDesktop.ps1 (here, the real one
    # through the junction): a script named translucent-window.ps1 is refused.
    $r = Invoke-Runner "run -Scripts translucent-window.ps1 -Width 1 -NoRebuild -NoStateCheck"
    Check 'K2b with no -InputDesktopList the checkout''s own list applies: translucent-window.ps1 is never started' `
        ($r.Code -eq 0 -and $r.Text -match 'NOT RUN \(input-desktop-exception\) translucent-window\.ps1: \(T1787\)' -and -not (Test-Path $kTwMark)) ("exit=$($r.Code) :: $($r.Text)")
    # Negative control: drop the declaration and the same script runs (and is red).
    Write-Fixture $kDecl "# nothing declared`n"
    $r = Invoke-Runner "run -Scripts idesk.ps1 -Width 1 -NoRebuild -NoStateCheck -InputDesktopList '$kDecl'"
    Check 'K3 negative control: undeclared, the same script IS started and scores red' `
        ($r.Code -eq 1 -and (Test-Path $kMark) -and $r.Text -match 'ACCEPTANCE RED' -and $r.Text -notmatch 'input-desktop-exception') ("exit=$($r.Code) :: $($r.Text)")
    Remove-Item -LiteralPath $kDecl, $kMark, $kTwMark -Force -ErrorAction SilentlyContinue
    Remove-Item -LiteralPath (Join-Path $fake 'test\win32\translucent-window.ps1'), (Join-Path $fake 'test\win32\idesk.ps1') -Force -ErrorAction SilentlyContinue
    Check 'K7 the real TestDesktop.ps1 is untouched by this section' `
        ((Test-Path -LiteralPath (Join-Path $RepoRoot 'test\win32\lib\TestDesktop.ps1')) -and
        (Get-Content -Raw (Join-Path $RepoRoot 'test\win32\lib\TestDesktop.ps1')) -match '@input-desktop-exception: translucent-window\.ps1') ''

    # A flag-gated entry (divider-flicker's -Live shape) refuses only the gated run.
    . (Join-Path $RepoRoot 'scripts\lib\InputDesktopExceptions.ps1')
    $kEx = @(Get-InputDesktopExceptions -Text @('# @input-desktop-exception: iflag.ps1 -- (T3839) -Live only: fixture.'))
    $kPlain = Get-InputDesktopExceptionFor -Script 'test\win32\iflag.ps1' -RunArgs '' -Exceptions $kEx
    $kLive = Get-InputDesktopExceptionFor -Script 'test\win32\iflag.ps1' -RunArgs '-Seed 3 -Live' -Exceptions $kEx
    Check 'K4 a "-Live only" entry refuses the -Live run and lets the default run through' `
        ($kEx.Count -eq 1 -and $kEx[0].Flag -eq '-Live' -and $null -eq $kPlain -and $null -ne $kLive) ("flag=$($kEx[0].Flag) plain=$([bool]$kPlain) live=$([bool]$kLive)")

    # The real list and the real guard table: translucent-window.ps1 is refused,
    # divider-flicker's default run is not, and guard-due reads such a row as
    # ADVISORY so it never wedges validate.
    $kReal = @(Get-InputDesktopExceptions)
    $kTw = Get-InputDesktopExceptionFor -Script 'test\win32\translucent-window.ps1' -Exceptions $kReal
    $kDf = Get-InputDesktopExceptionFor -Script 'test\win32\divider-flicker.ps1' -Exceptions $kReal
    Check 'K5 the real TestDesktop.ps1 list refuses translucent-window.ps1 and not divider-flicker''s default run' `
        ($null -ne $kTw -and $null -eq $kDf -and $kReal.Count -ge 5) ("listed=$($kReal.Count) tw=$([bool]$kTw) df=$([bool]$kDf)")
    $kGd = & { $ErrorActionPreference = 'Continue'; & powershell -NoProfile -File (Join-Path $RepoRoot 'scripts\guard-due.ps1') check -Json -Guard translucent-window -Repo $RepoRoot 2>$null }
    $kRow = @(($kGd -join "`n") | ConvertFrom-Json | ForEach-Object { $_ })
    Check 'K6 guard-due reads the translucent-window row as ADVISORY (reported, never a validate gate)' `
        ($kRow.Count -eq 1 -and $kRow[0].Advisory -eq $true) ("rows=$($kRow.Count) advisory=$($kRow[0].Advisory)")

    # ---- L: a due row ACKED to an open task is not re-run (T3326) ---------------
    # The due rows come from a fixture file in guard-due check -Json's shape.
    # lown is acked to a todo task and is RED if it runs; lmine is acked to the
    # in-progress task (the turn working it); lfree has no ack; lshare has one
    # acked row and one unacked row for the same script. Each leaves a marker.
    $lMk = { param($n) Join-Path $fixLog "$n-ran.txt" }
    foreach ($n in 'lown', 'lmine', 'lfree', 'lshare') { Remove-Item -LiteralPath (& $lMk $n) -Force -ErrorAction SilentlyContinue }
    Write-Fixture (Join-Path $fake 'test\win32\lown.ps1') "Set-Content -LiteralPath (Join-Path `$env:AP_FIXTURE_LOG 'lown-ran.txt') -Value ran`n'1 FAILURE(S)'`nexit 1`n"
    foreach ($n in 'lmine', 'lfree', 'lshare') {
        Write-Fixture (Join-Path $fake "test\win32\$n.ps1") "Set-Content -LiteralPath (Join-Path `$env:AP_FIXTURE_LOG '$n-ran.txt') -Value ran`n'ALL PASS'`n"
    }
    function New-LRow([string]$n, [string]$by, [string]$st) {
        [pscustomobject]@{ Name = $n; Kind = 'due'; Advisory = $false; Script = "test\win32\$($n -replace '\d$','').ps1"; RunArgs = ''; Files = @('x')
            AckedBy = $by; AckedStatus = $st; AckedTitle = $(if ($by) { "fixture red owned by $by" } else { '' }); AckExpired = '' }
    }
    $lJson = Join-Path $fixLog 'guard-due-fixture.json'
    $lRows = @((New-LRow 'lown' 'T9001' 'todo'), (New-LRow 'lmine' 'T9002' 'in-progress'), (New-LRow 'lfree' '' ''),
        (New-LRow 'lshare' 'T9001' 'todo'), (New-LRow 'lshare2' '' ''))
    Set-Content -LiteralPath $lJson -Value (ConvertTo-Json -Depth 4 -InputObject $lRows) -Encoding ASCII
    $r = Invoke-Runner "due -GuardJsonFile '$lJson' -Width 1 -NoRebuild -NoStateCheck"
    Check 'L1 THE ACKED RED is not run and is named with its owning task; the run stays GREEN' `
        ($r.Code -eq 0 -and $r.Text -match 'ACKED, not run \(T9001, todo\) lown\.ps1' -and $r.Text -match 'ACCEPTANCE GREEN' -and
        $r.Text -match 'acked-not-run=1' -and -not (Test-Path (& $lMk 'lown'))) ("exit=$($r.Code) lownRan=$(Test-Path (& $lMk 'lown')) :: $($r.Text)")
    Check 'L2 a row acked to the IN-PROGRESS task (the turn working it) runs, and so do unacked rows' `
        ((Test-Path (& $lMk 'lmine')) -and (Test-Path (& $lMk 'lfree'))) ("mine=$(Test-Path (& $lMk 'lmine')) free=$(Test-Path (& $lMk 'lfree'))")
    Check 'L3 a script with one acked and one UNACKED due row still runs' (Test-Path (& $lMk 'lshare')) ''
    $lSum = Get-Content -Raw (Join-Path $fixLog 'runner\summary.json') | ConvertFrom-Json
    Check 'L4 summary.json lists the acked script with its task' `
        (@($lSum.ackedNotRun).Count -eq 1 -and $lSum.ackedNotRun[0].script -eq 'lown.ps1' -and $lSum.ackedNotRun[0].task -eq 'T9001') ($lSum.ackedNotRun | ConvertTo-Json -Compress)
    $r = Invoke-Runner "due -GuardJsonFile '$lJson' -Width 1 -NoRebuild -NoStateCheck -IncludeAcked"
    Check 'L5 negative control: -IncludeAcked runs the acked script, and it scores red' `
        ($r.Code -eq 1 -and (Test-Path (& $lMk 'lown')) -and $r.Text -match 'ACCEPTANCE RED' -and $r.Text -notmatch 'ACKED, not run') ("exit=$($r.Code) :: $($r.Text)")
    Remove-Item -LiteralPath (& $lMk 'lown') -Force -ErrorAction SilentlyContinue
    Set-Content -LiteralPath $lJson -Value (ConvertTo-Json -Depth 4 -InputObject @((New-LRow 'lown' 'T9001' 'todo'))) -Encoding ASCII
    $r = Invoke-Runner "due -GuardJsonFile '$lJson' -Width 1 -NoRebuild -NoStateCheck"
    Check 'L6 a due set that is ALL acked starts nothing and exits 0' `
        ($r.Code -eq 0 -and $r.Text -match 'nothing this turn owes - 1 due script\(s\) ACKED' -and $r.Text -notmatch 'BUILD ' -and -not (Test-Path (& $lMk 'lown'))) ("exit=$($r.Code) :: $($r.Text)")
    # Two acks on one script: the claimed (in-progress) one decides.
    $lTwo = ConvertTo-Json -Depth 4 -InputObject @((New-LRow 'lown' 'T9001' 'todo'), (New-LRow 'lown2' 'T9002' 'in-progress'))
    $lSplit = Split-AcceptanceAckedJobs -Jobs @(Get-AcceptanceDueJobs -GuardJson $lTwo)
    Check 'L7 a script acked to two tasks runs when either owning task is in-progress' `
        ($lSplit.Run.Count -eq 1 -and $lSplit.Skipped.Count -eq 0 -and $lSplit.Run[0].AckedBy -eq 'T9002') ("run=$($lSplit.Run.Count) skipped=$($lSplit.Skipped.Count)")
    # T3351: the shape the loop actually hit - `due -FailFast` with an acked red
    # listed FIRST and an owed green behind it. Before T3326 the acked red ran,
    # tripped -FailFast and left the owed row NOT RUN; now the owed row runs and
    # the sweep exits on ITS verdict.
    foreach ($n in 'lown', 'lfree') { Remove-Item -LiteralPath (& $lMk $n) -Force -ErrorAction SilentlyContinue }
    Set-Content -LiteralPath $lJson -Value (ConvertTo-Json -Depth 4 -InputObject @((New-LRow 'lown' 'T9001' 'todo'), (New-LRow 'lfree' '' ''))) -Encoding ASCII
    $r = Invoke-Runner "due -GuardJsonFile '$lJson' -Width 1 -NoRebuild -NoStateCheck -FailFast"
    Check 'L8 (T3351) due -FailFast: an acked red ahead of an owed green neither runs nor stops the sweep; the owed row runs and decides' `
        ($r.Code -eq 0 -and (Test-Path (& $lMk 'lfree')) -and -not (Test-Path (& $lMk 'lown')) -and $r.Text -match 'ACCEPTANCE GREEN' -and
        $r.Text -notmatch 'NOT RUN \(-FailFast') ("exit=$($r.Code) free=$(Test-Path (& $lMk 'lfree')) lownRan=$(Test-Path (& $lMk 'lown')) :: $($r.Text)")
    Remove-Item -LiteralPath $lJson -Force -ErrorAction SilentlyContinue
    # ---- M: driver resets are reported beside the scripts, never scored (T4680) --
    . (Join-Path $RepoRoot 'scripts\lib\GpuResets.ps1')
    $mAt = [datetime]'2026-12-31T18:45:03.952'
    $mEv = { param($offsetMs, $id) [pscustomobject]@{ Time = $mAt.AddMilliseconds($offsetMs); Source = 'nvlddmkm'; Id = $id } }
    $mRuns = @(
        [pscustomobject]@{ Name = 'before.ps1'; Started = $mAt.AddSeconds(-60); Ended = $mAt.AddSeconds(-1) }
        [pscustomobject]@{ Name = 'during.ps1'; Started = $mAt.AddSeconds(-30); Ended = $mAt.AddSeconds(30) }
        [pscustomobject]@{ Name = 'beside.ps1'; Started = $mAt.AddSeconds(-5); Ended = $mAt.AddSeconds(5) }
    )
    $mOne = @(Join-GpuResetsToRuns -Events @((& $mEv 2 153), (& $mEv 0 13), (& $mEv 0 13)) -Runs $mRuns)
    Check 'M1 the events of one reset are one row' ($mOne.Count -eq 1 -and ($mOne[0].Events -join ',') -eq 'nvlddmkm 13,nvlddmkm 153') "$($mOne.Count) row(s)"
    Check 'M2 it names the scripts running then, not the one that had ended' (($mOne[0].Running -join ',') -eq 'during.ps1,beside.ps1') "$($mOne[0].Running -join ',')"
    $mTwo = @(Join-GpuResetsToRuns -Events @((& $mEv 0 153), (& $mEv 50000 153)) -Runs $mRuns)
    Check 'M3 a reset 50s later is its own row, between scripts' ($mTwo.Count -eq 2 -and @($mTwo[1].Running).Count -eq 0 -and (Format-GpuReset $mTwo[1]) -match 'between scripts$')
    Check 'M4 the line gives UTC, the clock the app''s gpu trace uses' ((Format-GpuReset $mOne[0]) -match [regex]::Escape($mAt.ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ss.fff') + 'Z while during.ps1, beside.ps1 ran'))
    Check 'M5 no events is no rows' (@(Join-GpuResetsToRuns -Events @() -Runs $mRuns).Count -eq 0)
    Check 'M6 a window with no resets reads as none, not as an error' (@(Get-GpuResetEvents -Since ([datetime]'2001-01-01') -Until ([datetime]'2001-01-02')).Count -eq 0)
    $mSum = Get-Content -Raw (Join-Path $fixLog 'runner\summary.json') | ConvertFrom-Json
    Check 'M7 the runner looked, and its summary says so' ($mSum.PSObject.Properties.Name -contains 'gpuResets' -and $null -eq $mSum.gpuResetsError) "$($mSum.gpuResetsError)"

    foreach ($n in 'lown', 'lmine', 'lfree', 'lshare') {
        Remove-Item -LiteralPath (Join-Path $fake "test\win32\$n.ps1"), (& $lMk $n) -Force -ErrorAction SilentlyContinue
    }
}
catch { Write-Host "FAIL  the harness threw: $($_.Exception.Message) at $($_.InvocationInfo.ScriptLineNumber)"; $script:Failures++ }
finally {
    Remove-Item Env:AP_FIXTURE_LOG -ErrorAction SilentlyContinue
    if ($script:t1230Value) {
        try {
            $rk = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey('Software\Microsoft\Windows\CurrentVersion\Run', $true)
            if ($rk) { try { $rk.DeleteValue($script:t1230Value, $false) } finally { $rk.Close() } }
        } catch {}
    }
    try { Remove-FakeTree } catch { Write-Host "FAIL  teardown: $($_.Exception.Message)"; $script:Failures++ }
}

Complete-TestBody  # T1039: the run reached the end of its body

if ($script:Failures -eq 0) {
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $RepoRoot 'scripts\guard-due.ps1') `
        update -Guard acceptance-parallel -Repo $RepoRoot 2>&1 | ForEach-Object { "  $_" }
}

Write-Host ''
Write-TestVerdict -Pass $script:Passes -Fail $script:Failures
