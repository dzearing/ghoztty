<#
.SYNOPSIS
  Acceptance test for scripts\guard-due.ps1 and its two wirings (T783).

.DESCRIPTION
  guard-due answers ONE question: has anybody run acceptance harness X against
  the code as it now stands? It is a CHANGE gate over a committed stamp, so the
  claims worth measuring are the ones a mtime- or "did this turn touch it"-based
  check would get wrong:

    * a covered file edited and edited BACK is not due (content, not events),
    * a file whose only difference is CRLF-vs-LF or a UTF-8 BOM is not due (a
      gate that fires on a differently-configured clone is a gate nobody reads),
    * a file the row does not cover moving does not make the row due (scope),
    * a covered file that APPEARED or VANISHED is due, not just one that changed.

  Every arm here runs against a fixture repo this script writes itself - the
  real scripts\guard-due.ps1 driven with -Repo <fixture> - so no arm depends on
  what the live tree's stamp happens to say today, and no arm has to dirty the
  real repo to make the gate fire.

  Sections D and E are the ones that matter most, because they measure FORCE
  rather than function: the same staleness must FAIL `parity-tasks.ps1 validate`
  (the pre-commit gate, which is where the remedy is the work this exists to
  cause) and must NOT fail `go-loop-exec.ps1 claim` (a claim that could exit
  nonzero over a stale stamp would wedge the loop, which is the disease and not
  the cure). Both directions are asserted; a gate that only ever reports, and a
  gate that can wedge the loop, are the two ways this feature fails.

  Prints a single ALL PASS / N FAILURE(S) line, like every other script here.

  ASCII-only by design (PS 5.1 on this box mangles non-ASCII on rewrite).
#>
[CmdletBinding()]
param(
    [string]$Repo = 'D:\git\ghoztty'
)

$ErrorActionPreference = 'Stop'

# isolation: none - every arm drives a fixture repo, and the one claim run uses
# where.exe as the ghoztty stand-in, so no CLI verb ever reaches a real
# endpoint; the +list mention below is commentary (T680 meta-check reads this).

. (Join-Path $PSScriptRoot 'lib\TestScore.ps1')

$Due = Join-Path $Repo 'scripts\guard-due.ps1'
$Tasks = Join-Path $Repo 'scripts\parity-tasks.ps1'
$Exec = Join-Path $Repo 'scripts\go-loop-exec.ps1'
$TaskDir = Join-Path $Repo 'docs\design\windows-parity-tasks'

$script:passes = 0
$script:failures = 0
function Check {
    param([string]$Name, [bool]$Ok, [string]$Detail = '')
    if ($Ok) { Write-Host ("PASS  {0}" -f $Name); $script:passes++ }
    else {
        Write-Host ("FAIL  {0}{1}" -f $Name, $(if ($Detail) { " - $Detail" } else { '' }))
        $script:failures++
    }
}

# --- the fixture repo ------------------------------------------------------
# A tree with the same SHAPE the go-loop row describes, so the row's globs are
# what is exercised rather than a bespoke test row: three scripts\go-loop-*.ps1,
# scripts\loop-session.ps1, the harness itself, and one script the row does not
# cover (the scope control). That control file has a SYNTHETIC name on purpose:
# it used to be `scripts\parity-tasks.ps1`, which was uncovered right up until
# T892 gave the tracker CLI a row of its own - and then three arms here failed
# over a table entry that had nothing to do with them. A name no row can ever
# claim keeps the scope control measuring scope.
$Fixture = Join-Path $env:TEMP ("ghoztty-guard-due-" + [guid]::NewGuid().ToString('N').Substring(0, 8))

function New-Fixture {
    New-Item -ItemType Directory -Force -Path (Join-Path $Fixture 'scripts') | Out-Null
    New-Item -ItemType Directory -Force -Path (Join-Path $Fixture 'test\win32') | Out-Null
    Set-FixtureFile 'scripts\go-loop-lock.ps1'    "# fake lock v1`n"
    Set-FixtureFile 'scripts\go-loop-exec.ps1'    "# fake exec v1`n"
    Set-FixtureFile 'scripts\go-loop-watchdog.ps1' "# fake watchdog v1`n"
    Set-FixtureFile 'scripts\loop-session.ps1'    "# fake loop-session v1`n"
    Set-FixtureFile 'scripts\uncovered-by-any-row.ps1' "# not covered by the go-loop row`n"
    Set-FixtureFile 'test\win32\go-loop-guard.ps1' "# fake harness v1`n"
}

function Set-FixtureFile([string]$rel, [string]$text) {
    # LF, no BOM, always - so an arm that deliberately writes CRLF or a BOM is
    # measuring that difference and not inheriting one.
    $p = Join-Path $Fixture $rel
    [System.IO.File]::WriteAllText($p, ($text -replace "`r`n", "`n"),
        (New-Object System.Text.UTF8Encoding($false)))
}

function Invoke-Due {
    param([string]$Action = 'check', [string]$Guard, [switch]$Json, [string]$AtRepo)
    $target = if ($AtRepo) { $AtRepo } else { $Fixture }
    $a = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $Due, $Action, '-Repo', $target)
    if ($Guard) { $a += @('-Guard', $Guard) }
    if ($Json) { $a += '-Json' }
    # T1039: `update` refuses to stamp while its caller's run is unfinished,
    # and this harness IS an unfinished run every time it drives one - against
    # a throwaway fixture repo, which is the case the gate is not about.
    # ... and `stamp-ci` refuses for the same reason, so the harness that
    # measures it must say the same thing about itself.
    if ($Action -eq 'update' -or $Action -eq 'stamp-ci') { $a += '-IgnoreRunState' }
    $out = & powershell.exe @a 2>&1
    return [pscustomobject]@{ Lines = @($out); Exit = $LASTEXITCODE; Text = (@($out) -join "`n") }
}

try {
    New-Fixture

    # --- A. the answer, over a stamp that does not exist yet ---------------
    Write-Host "`n-- A. no stamp --"
    $r = Invoke-Due list
    Check 'A1 list names the covered files' `
        ($r.Text -match 'scripts/go-loop-lock\.ps1' -and $r.Text -match 'scripts/loop-session\.ps1' `
            -and $r.Text -match 'test/win32/go-loop-guard\.ps1') $r.Text
    # Scoped to go-loop (T921): the whole-repo audits (argv-hazard,
    # unroll-count) glob scripts\*.ps1 and so DO cover the control file, and an
    # unscoped list went red the day they landed - unseen, since this harness
    # never stamped. The claim is about the row the fixture is shaped like.
    $r = Invoke-Due list -Guard 'go-loop'
    Check 'A2 list excludes a script the row does not cover' `
        ($r.Text -match 'go-loop-lock\.ps1' -and $r.Text -notmatch 'uncovered-by-any-row\.ps1') $r.Text

    $r = Invoke-Due check
    Check 'A3 with no stamp the guard is DUE' ($r.Text -match 'GUARD DUE go-loop') $r.Text
    Check 'A4 and says the harness has never recorded a run' ($r.Text -match 'never recorded') $r.Text
    Check 'A5 DUE exits 1' ($r.Exit -eq 1) "exit=$($r.Exit)"
    # T1996: the fixture is a checkout other than the literal D:\git\ghoztty,
    # and there a bare run would take lane A's defaults - so the command named
    # is the runner, which re-roots them.
    Check 'A6 and names the command that fixes it (the runner, outside the literal checkout)' `
        ($r.Text -match 'run: powershell -NoProfile -File scripts\\acceptance-parallel\.ps1 run -Scripts go-loop-guard\.ps1') $r.Text

    # --- B. stamping, and what a stamp does and does not survive -----------
    Write-Host "`n-- B. the stamp --"
    $r = Invoke-Due update
    Check 'B1 update stamps' ($r.Text -match 'STAMPED go-loop \(5 files\)') $r.Text
    Check 'B2 the stamp file is written' `
        (Test-Path -LiteralPath (Join-Path $Fixture 'test\win32\go-loop-guard.stamp.json')) ''

    $r = Invoke-Due check
    Check 'B3 a stamped tree is CURRENT' ($r.Text -match 'GUARD CURRENT go-loop \(5 files') $r.Text
    Check 'B4 CURRENT exits 0' ($r.Exit -eq 0) "exit=$($r.Exit)"

    # A green harness run must leave a clean working tree behind it.
    $before = [System.IO.File]::ReadAllText((Join-Path $Fixture 'test\win32\go-loop-guard.stamp.json'))
    Start-Sleep -Milliseconds 1100   # a second boundary, so a rewritten `generated` would show
    $r = Invoke-Due update
    $after = [System.IO.File]::ReadAllText((Join-Path $Fixture 'test\win32\go-loop-guard.stamp.json'))
    Check 'B5 a second update over unchanged files rewrites nothing' `
        ($r.Text -match 'STAMP UNCHANGED' -and $before -eq $after) $r.Text

    Set-FixtureFile 'scripts\go-loop-lock.ps1' "# fake lock v2 - now with a timestamp prefix`n"
    $r = Invoke-Due check
    Check 'B6 an edited covered file is DUE' ($r.Text -match 'GUARD DUE go-loop') $r.Text
    Check 'B7 and is named, as changed' `
        ($r.Text -match 'changed\s+scripts/go-loop-lock\.ps1') $r.Text
    Check 'B8 DUE over a change exits 1' ($r.Exit -eq 1) "exit=$($r.Exit)"

    Set-FixtureFile 'scripts\go-loop-lock.ps1' "# fake lock v1`n"
    $r = Invoke-Due check
    Check 'B9 edited BACK is CURRENT again (content, not events)' `
        ($r.Text -match 'GUARD CURRENT' -and $r.Exit -eq 0) $r.Text

    # --- C. the three ways a covered file moves, and the two that must not --
    Write-Host "`n-- C. appear, vanish, and the non-differences --"
    Set-FixtureFile 'scripts\go-loop-newthing.ps1' "# a loop script added later`n"
    $r = Invoke-Due check
    Check 'C1 a NEW file matching the glob is DUE' `
        ($r.Text -match 'new\s+scripts/go-loop-newthing\.ps1' -and $r.Exit -eq 1) $r.Text
    Remove-Item -LiteralPath (Join-Path $Fixture 'scripts\go-loop-newthing.ps1') -Force

    Remove-Item -LiteralPath (Join-Path $Fixture 'scripts\go-loop-watchdog.ps1') -Force
    $r = Invoke-Due check
    Check 'C2 a REMOVED covered file is DUE' `
        ($r.Text -match 'removed\s+scripts/go-loop-watchdog\.ps1' -and $r.Exit -eq 1) $r.Text
    Set-FixtureFile 'scripts\go-loop-watchdog.ps1' "# fake watchdog v1`n"
    $r = Invoke-Due check
    Check 'C3 restoring it is CURRENT again' ($r.Exit -eq 0) $r.Text

    # The same bytes with Windows line endings. A raw hash reports this as a
    # change; every fresh clone with core.autocrlf=true is exactly this.
    $p = Join-Path $Fixture 'scripts\loop-session.ps1'
    [System.IO.File]::WriteAllText($p, "# fake loop-session v1`r`n", (New-Object System.Text.UTF8Encoding($false)))
    $r = Invoke-Due check
    Check 'C4 CRLF instead of LF is not a change' ($r.Exit -eq 0) $r.Text

    [System.IO.File]::WriteAllText($p, "# fake loop-session v1`n", (New-Object System.Text.UTF8Encoding($true)))
    $r = Invoke-Due check
    Check 'C5 a UTF-8 BOM is not a change' ($r.Exit -eq 0) $r.Text
    Set-FixtureFile 'scripts\loop-session.ps1' "# fake loop-session v1`n"

    Set-FixtureFile 'scripts\uncovered-by-any-row.ps1' "# an uncovered script changed a lot`n"
    $r = Invoke-Due check -Guard 'go-loop'
    Check 'C6 an uncovered file changing does not make the row due' ($r.Exit -eq 0) $r.Text

    # Scoped to the row this fixture is shaped like: the table has other rows,
    # whose files do not exist here, and "one row must still be an array" is the
    # claim -- which -Guard states exactly rather than by accident of the table
    # having a single entry.
    $r = Invoke-Due check -Json -Guard 'go-loop'
    $j = $null
    try { $j = ($r.Text | ConvertFrom-Json) } catch { }
    Check 'C7 -Json emits an ARRAY even for one row' `
        ($null -ne $j -and $j -is [array] -and $j.Count -eq 1) $r.Text
    Check 'C8 -Json reports the machine token' `
        ($null -ne $j -and $j[0].Kind -eq 'current' -and $j[0].Name -eq 'go-loop') $r.Text

    # A row that covers nothing in THIS tree is not applicable, not due. Most
    # other rows in the real table are in that state against this fixture, and
    # before it existed each new row failed eight arms here over an exit code
    # that had nothing to do with them. Scoped to one such row (T921): the
    # scripts\*.ps1 audits DO match this fixture, so the table-wide exit is not
    # a statement about N/A.
    $r = Invoke-Due check -Guard 'crash-first-chance'
    Check 'C10 a row covering nothing here is N/A, not DUE' `
        ($r.Exit -eq 0 -and $r.Text -match 'GUARD N/A') "exit=$($r.Exit): $($r.Text)"
    Check 'C11 and N/A is not silent (a typo''d row still says so)' `
        ($r.Text -notmatch 'GUARD CURRENT crash-first-chance') $r.Text

    # T3292: a teeth fixture another audit plants for the length of its run
    # (`zz-...`, `zzz-...`) is never part of a row's map. scripts\githooks\* is
    # a bare wildcard in the go-loop row, so the planted name DOES match a glob
    # here - exactly the acceptance-parallel shape that stamped one and then
    # read DUE (`removed`) once the planter cleaned up.
    New-Item -ItemType Directory -Force -Path (Join-Path $Fixture 'scripts\githooks') | Out-Null
    Set-FixtureFile 'scripts\githooks\zz-t3292-teeth-fixture.ps1' "# planted by another audit`n"
    Set-FixtureFile 'scripts\githooks\zzz-t3292-teeth.ps1' "# planted by another audit`n"
    $r = Invoke-Due check -Guard 'go-loop'
    Check 'C12 a planted zz-/zzz- fixture matching a glob is not reported as new' `
        ($r.Exit -eq 0 -and $r.Text -notmatch 'zz-t3292' -and $r.Text -notmatch 'zzz-t3292') "exit=$($r.Exit): $($r.Text)"
    $r = Invoke-Due update -Guard 'go-loop'
    $stampText = [System.IO.File]::ReadAllText((Join-Path $Fixture 'test\win32\go-loop-guard.stamp.json'))
    Check 'C13 a green run beside a planted fixture does not stamp it' `
        ($stampText -notmatch 'zz-t3292' -and $stampText -notmatch 'zzz-t3292') $stampText
    Remove-Item -LiteralPath (Join-Path $Fixture 'scripts\githooks') -Recurse -Force
    $r = Invoke-Due check -Guard 'go-loop'
    Check 'C14 so the planter cleaning up leaves the row CURRENT, not DUE (removed)' `
        ($r.Exit -eq 0 -and $r.Text -notmatch 'removed') "exit=$($r.Exit): $($r.Text)"
    # Negative control: the exclusion is the prefix, not the directory - an
    # ordinary file in the same wildcard is still new.
    New-Item -ItemType Directory -Force -Path (Join-Path $Fixture 'scripts\githooks') | Out-Null
    Set-FixtureFile 'scripts\githooks\pre-commit' "# a real hook`n"
    $r = Invoke-Due check -Guard 'go-loop'
    Check 'C15 an ordinary file in the same glob is still DUE as new' `
        ($r.Exit -eq 1 -and $r.Text -match 'new\s+scripts/githooks/pre-commit') "exit=$($r.Exit): $($r.Text)"
    Remove-Item -LiteralPath (Join-Path $Fixture 'scripts\githooks') -Recurse -Force
    # And the prefix is free in the real repo: nothing tracked starts with it.
    $trackedZz = @(& git -C $Repo ls-files 2>$null | Where-Object { (Split-Path $_ -Leaf) -match '^zz+-' })
    Check 'C16 no tracked file in the repo carries the transient-fixture prefix' `
        ($trackedZz.Count -eq 0) ($trackedZz -join ', ')

    $r = Invoke-Due check -Guard 'no-such-harness'
    Check 'C9 an unknown guard name is an error, not a pass' `
        ($r.Exit -eq 2 -and $r.Text -match 'unknown guard') "exit=$($r.Exit): $($r.Text)"

    # --- CI. a comment is not code (T1521) --------------------------------
    # The guard-due row covers two named files and no wildcard, so it is the
    # comment-insensitive shape; go-loop (a wildcard row) is the byte-exact one
    # and B6 above already proves a comment-only edit still fires it. The base
    # file holds every trap the rule has to step around: a `#` inside a quoted
    # string, a `#` inside a here-string body, and a marker comment a sweep
    # reads.
    Write-Host "`n-- CI. comment-only edits (T1521) --"
    $ciBase = @(
        "param([string]`$Mode = 'a')",
        "`$x = 'not # a comment'",
        "`$h = @`"",
        "here-string body # not a comment either",
        "`"@",
        "Write-Output `$x # trailing note",
        "# persistence: none",
        ""
    ) -join "`n"
    Set-FixtureFile 'scripts\guard-due.ps1' $ciBase
    Set-FixtureFile 'test\win32\guard-due.ps1' "Write-Output 'fake gate harness'`n"
    $ciStamp = Join-Path $Fixture 'test\win32\guard-due.stamp.json'
    function Test-CiEdit([string]$name, [string]$text, [string]$expect) {
        Set-FixtureFile 'scripts\guard-due.ps1' $text
        $rr = Invoke-Due check -Guard 'guard-due'
        Set-FixtureFile 'scripts\guard-due.ps1' $ciBase
        $ok = if ($expect -eq 'current') {
            $rr.Exit -eq 0 -and $rr.Text -match 'GUARD CURRENT guard-due'
        } else {
            $rr.Exit -eq 1 -and $rr.Text -match 'GUARD DUE guard-due' -and $rr.Text -match 'changed\s+scripts/guard-due\.ps1'
        }
        Check $name $ok "exit=$($rr.Exit): $($rr.Text)"
    }
    $r = Invoke-Due update -Guard 'guard-due'
    $ciJ = $null
    try { $ciJ = ([System.IO.File]::ReadAllText($ciStamp) | ConvertFrom-Json) } catch { }
    Check 'CI1 a comment-insensitive row stamps a code hash per .ps1' `
        ($r.Text -match 'STAMPED guard-due' -and $null -ne $ciJ -and $null -ne $ciJ.code -and
         ([string]$ciJ.code.'scripts/guard-due.ps1') -match '^code1:[0-9a-f]{64}$' -and
         ([string]$ciJ.code.'test/win32/guard-due.ps1') -match '^code1:') "$($r.Text) :: $(if ($ciJ) { $ciJ | ConvertTo-Json -Depth 4 })"
    $goJ = $null
    try { $goJ = ([System.IO.File]::ReadAllText((Join-Path $Fixture 'test\win32\go-loop-guard.stamp.json')) | ConvertFrom-Json) } catch { }
    Check 'CI2 a wildcard (source-audit) row records no code hash - it stays byte-exact' `
        ($null -ne $goJ -and $null -eq $goJ.PSObject.Properties['code']) ''

    Test-CiEdit 'CI3 a new prose comment line and a reworded trailing comment leave it CURRENT' `
        ($ciBase.Replace("Write-Output `$x # trailing note", "# Why this prints: the caller reads stdout.`nWrite-Output `$x # a reworded note")) 'current'
    Test-CiEdit 'CI4 a block comment and extra blank lines leave it CURRENT' `
        ("<#`n.SYNOPSIS`n  A fixture.`n#>`n`n`n" + $ciBase) 'current'
    Test-CiEdit 'CI5 NEGATIVE CONTROL: one character of executable text makes it DUE' `
        ($ciBase.Replace("`$Mode = 'a'", "`$Mode = 'b'")) 'due'
    Test-CiEdit 'CI6 a # inside a quoted string is string text: editing after it is DUE' `
        ($ciBase.Replace("'not # a comment'", "'not # a comment at all'")) 'due'
    Test-CiEdit 'CI7 a # inside a here-string body is string text: editing after it is DUE' `
        ($ciBase.Replace('# not a comment either', '# not a comment either, really')) 'due'
    Test-CiEdit 'CI8 a MARKER comment a sweep reads is still code: editing it is DUE' `
        ($ciBase.Replace('# persistence: none', '# persistence: kept')) 'due'
    Test-CiEdit 'CI9 re-indenting a line (leading whitespace only) leaves it CURRENT' `
        ($ciBase.Replace("Write-Output `$x #", "    Write-Output `$x #")) 'current'

    # A stamp from before T1521 carries no code map: it must compare byte-exact
    # (this change may not turn any existing guard current), and its next green
    # run must add the map rather than report STAMP UNCHANGED.
    $legacy = [ordered]@{}
    foreach ($p in $ciJ.PSObject.Properties) { if ($p.Name -ne 'code') { $legacy[$p.Name] = $p.Value } }
    [System.IO.File]::WriteAllText($ciStamp, ($legacy | ConvertTo-Json -Depth 5), (New-Object System.Text.UTF8Encoding($false)))
    Test-CiEdit 'CI10 a legacy stamp (no code map) still reads a comment-only edit as DUE' `
        ($ciBase + "# appended prose`n") 'due'
    $r = Invoke-Due update -Guard 'guard-due'
    $ciJ2 = $null
    try { $ciJ2 = ([System.IO.File]::ReadAllText($ciStamp) | ConvertFrom-Json) } catch { }
    Check 'CI11 and the next green run over unchanged files adds the code map' `
        ($r.Text -match 'STAMPED guard-due' -and $null -ne $ciJ2 -and $null -ne $ciJ2.code) $r.Text

    # A file the tokenizer rejects has no code hash, so it falls back to bytes.
    $ciBroken = "function Broken( {`n  Write-Output 'x'`n"
    Set-FixtureFile 'scripts\guard-due.ps1' $ciBroken
    $r = Invoke-Due update -Guard 'guard-due'
    Set-FixtureFile 'scripts\guard-due.ps1' ($ciBroken + "# a comment on a file that does not parse`n")
    $r = Invoke-Due check -Guard 'guard-due'
    Check 'CI12 a file that does not parse falls back to byte-exact: a comment edit is DUE' `
        ($r.Exit -eq 1 -and $r.Text -match 'changed\s+scripts/guard-due\.ps1') "exit=$($r.Exit): $($r.Text)"
    foreach ($rel in 'scripts\guard-due.ps1', 'test\win32\guard-due.ps1', 'test\win32\guard-due.stamp.json') {
        Remove-Item -LiteralPath (Join-Path $Fixture $rel) -Force -ErrorAction SilentlyContinue
    }

    # --- D. the teeth: parity-tasks.ps1 validate ---------------------------
    # Asserted on the GUARD's own lines rather than on validate's overall
    # verdict alone, so an unrelated tracker problem cannot make an arm here
    # pass or fail for the wrong reason.
    Write-Host "`n-- D. validate has teeth --"
    Set-FixtureFile 'scripts\go-loop-lock.ps1' "# fake lock v3 - stale again`n"

    function Invoke-Validate {
        param([string]$GuardRepo, [switch]$NoGuardDue, [string]$UseTaskDir)
        $a = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $Tasks, 'validate')
        if ($NoGuardDue) { $a += '-NoGuardDue' }
        if ($UseTaskDir) { $a += @('-TaskDir', $UseTaskDir) }
        $old = $env:GHOZTTY_GUARD_DUE_REPO
        $env:GHOZTTY_GUARD_DUE_REPO = $GuardRepo
        try {
            $out = & powershell.exe @a 2>&1
            return [pscustomobject]@{ Exit = $LASTEXITCODE; Text = (@($out) -join "`n") }
        } finally {
            if ($null -eq $old) { Remove-Item Env:\GHOZTTY_GUARD_DUE_REPO -ErrorAction SilentlyContinue }
            else { $env:GHOZTTY_GUARD_DUE_REPO = $old }
        }
    }

    $r = Invoke-Validate -GuardRepo $Fixture
    Check 'D1 validate FAILS while a harness is due' `
        ($r.Exit -ne 0 -and $r.Text -match 'GUARD DUE go-loop') "exit=$($r.Exit): $($r.Text)"
    Check 'D2 and says what to do about it' `
        ($r.Text -match 'run it, or fix what it catches, before committing') $r.Text

    $r = Invoke-Validate -GuardRepo $Fixture -NoGuardDue
    # Asserted on the ENFORCEMENT, not on the absence of the words: since T1189
    # the hatch names what it excused, so the guard's own line appears here on
    # purpose - prefixed `excused:`, and with nothing counted against the run.
    Check 'D3 -NoGuardDue does not fail over it' `
        ($r.Text -notmatch 'unrun harness is a problem here') $r.Text
    Check 'D4 but says out loud that the check was skipped' `
        ($r.Text -match 'GUARD DUE CHECK SKIPPED') $r.Text

    $r = Invoke-Validate -GuardRepo $Fixture -UseTaskDir $TaskDir
    Check 'D5 a caller-named -TaskDir is a fixture run and is not gated' `
        ($r.Text -notmatch 'GUARD DUE') $r.Text

    Invoke-Due update | Out-Null
    $r = Invoke-Validate -GuardRepo $Fixture
    Check 'D6 a current stamp raises nothing in validate' `
        ($r.Text -notmatch 'GUARD DUE') $r.Text

    # --- E. and the loop's own claim must NOT be able to fail over it ------
    Write-Host "`n-- E. claim reports, never enforces --"
    Set-FixtureFile 'scripts\go-loop-lock.ps1' "# fake lock v4 - stale at claim time`n"
    # A fixture repo and a stand-in for ghoztty: the lock is a fresh file under
    # the fixture, `+list --json` answers nothing, so no window anywhere is
    # marked, messaged or closed. where.exe is the stand-in rather than a path
    # that does not exist, because Invoke-NativeExact reaches CreateProcess
    # directly and a missing image THROWS there; where.exe fails the way a
    # ghoztty that is not running does, which is the state being simulated.
    # The pane id is cleared out of the child's
    # ENVIRONMENT rather than passed as `-PaneId ''` - PS 5.1's -File parser
    # drops an empty-string argument and then reports the parameter as missing -
    # which keeps this session's own pane out of the claim entirely.
    $oldPane = $env:GHOZTTY_PANE_ID
    Remove-Item Env:\GHOZTTY_PANE_ID -ErrorAction SilentlyContinue
    try {
        $claimOut = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $Exec claim `
            -Repo $Fixture -GhozttyExe (Join-Path $env:SystemRoot 'System32\where.exe') `
            -NoSelfClose -NoClose 2>&1
        $claimCode = $LASTEXITCODE
    } finally {
        if ($oldPane) { $env:GHOZTTY_PANE_ID = $oldPane }
    }
    $claimText = (@($claimOut) -join "`n")
    Check 'E1 claim reports the stale harness' ($claimText -match 'GUARD DUE go-loop') $claimText
    Check 'E2 claim still exits 0 (a stale stamp must never wedge the loop)' `
        ($claimCode -eq 0) "exit=$($claimCode): $claimText"

    # --- F. the harness only stamps a run that proved the whole harness ----
    # Source-level, deliberately: the alternative is a multi-minute GUI run per
    # arm, and what is being asserted is a policy written in one `if`.
    Write-Host "`n-- F. red and skipped runs do not stamp --"
    $guardSrc = [System.IO.File]::ReadAllText((Join-Path $Repo 'test\win32\go-loop-guard.ps1'))
    Check 'F1 the stamp is inside a failures-eq-0 branch' `
        ($guardSrc -match '(?s)if \(\$script:failures -eq 0\) \{.*?guard-due\.ps1') ''
    Check 'F2 a run with skipped sections does not stamp' `
        ($guardSrc -match '(?s)if \(\$script:skipped -gt 0\) \{\s*\r?\n\s*"\s*stamp NOT updated') ''

    # --- G. a harness with a Docker-gated section: three rows, three bars ---
    # T898. release-artifacts.ps1 stamped ONE row and only on a zero-skip run.
    # That bar is right for the payload sections and wrong for the workflow
    # files, and on a box where Docker is deliberately kept down it made the
    # row unclearable: an edit to fork-ci.yml stayed due forever, twelve turns
    # filed a duplicate task about it, and every commit in between went out
    # under `-NoGuardDue`. The claims below are the two halves of the split -
    # a wiring edit clears WITHOUT Docker, a payload edit still does not.
    Write-Host "`n-- G. the release rows: wiring clears without Docker, payload does not --"

    # G1-G3 read the LIVE table (not the fixture): which files each row claims
    # is the whole substance of the split, so it is asserted where it ships.
    $wiring = Invoke-Due list -Guard 'release-artifacts' -AtRepo $Repo
    $packaging = Invoke-Due list -Guard 'release-artifacts-packaging' -AtRepo $Repo
    $ziprow = Invoke-Due list -Guard 'release-artifacts-zip' -AtRepo $Repo
    Check 'G1 the wiring row covers the workflow files' `
        ($wiring.Text -match '\.github/workflows/fork-ci\.yml' -and
         $wiring.Text -match '\.github/workflows/release-windows\.yml') $wiring.Text
    Check 'G2 and does NOT cover the payload scripts' `
        ($wiring.Text -notmatch 'build-msi\.sh' -and $wiring.Text -notmatch 'build-portable-zip\.sh') $wiring.Text
    # T1052 split the payload row in two: the MSI needs Linux msitools (Docker
    # here), the portable ZIP needs only bash + python3 and is built for real on
    # any box. One row for both meant the ZIP could not be proved where the work
    # happens - and a ZIP that had shipped for months without ghoztty.com was
    # the cost.
    Check 'G3 the packaging row covers the MSI builder and only it' `
        ($packaging.Text -match 'build-msi\.sh' -and
         $packaging.Text -notmatch 'build-portable-zip\.sh' -and
         $packaging.Text -notmatch 'fork-ci\.yml') $packaging.Text
    Check 'G3b the ZIP row covers the ZIP builder and only it' `
        ($ziprow.Text -match 'build-portable-zip\.sh' -and
         $ziprow.Text -notmatch 'build-msi\.sh' -and
         $ziprow.Text -notmatch 'fork-ci\.yml') $ziprow.Text
    Check 'G3c and the ZIP row does not demand Docker to clear it' `
        ($ziprow.Text -notmatch '-RequireDocker') $ziprow.Text

    # G4-G7 measure the behaviour itself, over a fixture shaped like both rows.
    $RelFixture = Join-Path $env:TEMP ("ghoztty-guard-due-rel-" + [guid]::NewGuid().ToString('N').Substring(0, 8))
    function Set-RelFile([string]$rel, [string]$text) {
        $p = Join-Path $RelFixture $rel
        New-Item -ItemType Directory -Force -Path (Split-Path -Parent $p) | Out-Null
        [System.IO.File]::WriteAllText($p, ($text -replace "`r`n", "`n"),
            (New-Object System.Text.UTF8Encoding($false)))
    }
    Set-RelFile '.github\workflows\release-windows.yml'          "# fake release workflow v1`n"
    Set-RelFile '.github\workflows\fork-ci.yml'                  "# fake CI workflow v1`n"
    Set-RelFile 'dist\windows-installer\build-release-artifacts.sh' "# fake shared artifact script v1`n"
    Set-RelFile 'dist\windows-installer\install-msitools.sh'     "# fake msitools install v1`n"
    Set-RelFile 'dist\windows-installer\build-msi.sh'            "# fake msi builder v1`n"
    Set-RelFile 'dist\windows-installer\build-portable-zip.sh'   "# fake zip builder v1`n"
    Set-RelFile 'test\win32\release-artifacts.ps1'               "# fake harness v1`n"

    Invoke-Due update -Guard 'release-artifacts' -AtRepo $RelFixture | Out-Null
    Invoke-Due update -Guard 'release-artifacts-packaging' -AtRepo $RelFixture | Out-Null

    # The wiring edit: what a Docker-less green run has to be able to clear.
    Set-RelFile '.github\workflows\fork-ci.yml' "# fake CI workflow v2 - a trigger changed`n"
    $rw = Invoke-Due check -Guard 'release-artifacts' -AtRepo $RelFixture
    $rp = Invoke-Due check -Guard 'release-artifacts-packaging' -AtRepo $RelFixture
    Check 'G4 a workflow edit makes the WIRING row due' `
        ($rw.Exit -eq 1 -and $rw.Text -match 'changed\s+\.github/workflows/fork-ci\.yml') $rw.Text
    Check 'G5 and leaves the packaging row alone (no Docker needed to clear it)' `
        ($rp.Exit -eq 0 -and $rp.Text -match 'GUARD CURRENT release-artifacts-packaging') $rp.Text
    Invoke-Due update -Guard 'release-artifacts' -AtRepo $RelFixture | Out-Null
    $rw = Invoke-Due check -Guard 'release-artifacts' -AtRepo $RelFixture
    Check 'G6 stamping the wiring row alone clears it' ($rw.Exit -eq 0) $rw.Text

    # The negative control: the zero-skip bar must survive the split, or a
    # Docker-less run ends up vouching for the MSI/ZIP payload.
    Set-RelFile 'dist\windows-installer\build-msi.sh' "# fake msi builder v2 - payload rule changed`n"
    $rp = Invoke-Due check -Guard 'release-artifacts-packaging' -AtRepo $RelFixture
    $rw = Invoke-Due check -Guard 'release-artifacts' -AtRepo $RelFixture
    Check 'G7 a payload edit makes the PACKAGING row due' `
        ($rp.Text -match 'changed\s+dist/windows-installer/build-msi\.sh') $rp.Text
    # T1189 made that row ADVISORY: it is still reported in the same words, and
    # it no longer counts against the exit code the validate gate reads. Both
    # halves are asserted, because either one alone is the wrong feature - a
    # silent row is a hole, and a blocking row nothing here can clear is what
    # trained twelve turns to pass -NoGuardDue.
    Check 'G7b and says so as advisory rather than as a blocking gate' `
        ($rp.Text -match 'GUARD DUE \(advisory\) release-artifacts-packaging') $rp.Text
    Check 'G7c and an advisory row alone does not make check exit nonzero' `
        ($rp.Exit -eq 0) "exit=$($rp.Exit): $($rp.Text)"
    Check 'G8 and does not touch the wiring row' ($rw.Exit -eq 0) $rw.Text
    Check 'G9 the packaging row asks for the run that can actually clear it' `
        ($rp.Text -match 'run: powershell -NoProfile -File test\\win32\\release-artifacts\.ps1 -RequireDocker') $rp.Text

    # G10-G11: the policy that decides which stamp a run earns. Source-level
    # for the same reason F1/F2 are - the alternative is a Docker-up run per arm.
    $relSrc = [System.IO.File]::ReadAllText((Join-Path $Repo 'test\win32\release-artifacts.ps1'))
    Check 'G10 the wiring stamp is reached with NO skip condition in the way' `
        ($relSrc -match '(?s)if \(\$script:failures -eq 0\) \{(?:(?!skipped).)*?-Guard release-artifacts -Repo') ''
    Check 'G11 the packaging stamp is behind a zero-skip condition' `
        ($relSrc -match '(?s)if \(\$script:skipped -eq 0\) \{(?:(?!-Guard).)*?-Guard release-artifacts-packaging') ''
    # G12: the ZIP stamp is earned by having BUILT a ZIP, not by the run merely
    # reaching the end. A skipped ZIP half that stamped anyway would be the same
    # lie as a Docker-less run vouching for the MSI (T1052).
    Check 'G12 the ZIP stamp is behind having actually built a ZIP' `
        ($relSrc -match '(?s)if \(\$builtZip\) \{(?:(?!-Guard).)*?-Guard release-artifacts-zip') ''

    # H: every row must be CLEARABLE. A row whose harness never calls
    # `guard-due update` goes due the moment anything it covers moves and stays
    # due through every green run of the thing it watches - a permanent red that
    # trains the next turn to pass -NoGuardDue, which is the one outcome T783
    # exists to prevent. agent-adopt shipped in exactly that state and was found
    # by hand while working T1042; this is the check that finds the next one.
    "== H: every guard row's harness can actually clear it"
    $rowScripts = @()
    foreach ($line in (Invoke-Due list -AtRepo $Repo).Text -split "`r?`n") {
        if ($line -match '(test\\win32\\[A-Za-z0-9._-]+\.ps1)') { $rowScripts += $matches[1] }
    }
    Check 'H1 the table lists harnesses at all (the parse found rows)' ($rowScripts.Count -ge 40) `
        "found $($rowScripts.Count)"
    $noStamp = @()
    foreach ($rel in ($rowScripts | Sort-Object -Unique)) {
        $abs = Join-Path $Repo $rel
        if (-not (Test-Path $abs)) { $noStamp += "$rel (missing)"; continue }
        if (-not (Select-String -Path $abs -Pattern 'guard-due' -Quiet)) { $noStamp += $rel }
    }
    Check 'H2 every row names a harness that exists and stamps itself' ($noStamp.Count -eq 0) `
        ($noStamp -join ', ')

    # --- J. what `from <sha>` on a CURRENT line actually means --------------
    # T1164. The gate compares content and only content, so a green run over
    # uncommitted work is a correct stamp - but it records the HEAD it was taken
    # at, which is a commit that does not contain the stamped content. On
    # 2026-08-23 that produced `stamped 2026-08-23 from 820193367` over the tree
    # committed seven minutes later as 9d445b377, and a turn read the line as
    # the gate having let a changed file through and opened a question about it.
    # The claim here is that the line now distinguishes the two cases itself.
    Write-Host "`n-- J. a stamp taken over uncommitted work says so --"
    $ProvFixture = Join-Path $env:TEMP ("ghoztty-guard-due-prov-" + [guid]::NewGuid().ToString('N').Substring(0, 8))
    function Set-ProvFile([string]$rel, [string]$text) {
        $p = Join-Path $ProvFixture $rel
        New-Item -ItemType Directory -Force -Path (Split-Path -Parent $p) | Out-Null
        [System.IO.File]::WriteAllText($p, ($text -replace "`r`n", "`n"),
            (New-Object System.Text.UTF8Encoding($false)))
    }
    Set-ProvFile 'scripts\go-loop-lock.ps1'     "# fake lock v1`n"
    Set-ProvFile 'scripts\go-loop-exec.ps1'     "# fake exec v1`n"
    Set-ProvFile 'scripts\go-loop-watchdog.ps1' "# fake watchdog v1`n"
    Set-ProvFile 'scripts\loop-session.ps1'     "# fake loop-session v1`n"
    Set-ProvFile 'test\win32\go-loop-guard.ps1' "# fake harness v1`n"
    # A real git repo, because the question is literally "was this committed".
    & git -C $ProvFixture init -q 2>$null | Out-Null
    & git -C $ProvFixture config user.email 'harness@example.invalid' 2>$null | Out-Null
    & git -C $ProvFixture config user.name 'guard-due harness' 2>$null | Out-Null
    # No autocrlf translation: a warning on stderr from a native command is an
    # ErrorRecord under `$ErrorActionPreference = 'Stop'`, and this fixture's
    # files are written LF on purpose.
    & git -C $ProvFixture config core.autocrlf false 2>$null | Out-Null
    & git -C $ProvFixture add -A 2>$null | Out-Null
    & git -C $ProvFixture -c commit.gpgsign=false commit -q -m 'fixture v1' 2>$null | Out-Null
    $gitOk = (& git -C $ProvFixture rev-parse --short HEAD 2>$null | Out-String).Trim()
    Check 'J1 the fixture is a real repo with a commit (positive control)' ($gitOk -ne '') "head '$gitOk'"

    Invoke-Due update -Guard 'go-loop' -AtRepo $ProvFixture | Out-Null
    $rj = Invoke-Due check -Guard 'go-loop' -AtRepo $ProvFixture
    Check 'J2 a stamp taken over a clean tree names its commit and nothing more' `
        ($rj.Text -match "GUARD CURRENT go-loop \(5 files, stamped \d{4}-\d{2}-\d{2} from $gitOk\)") $rj.Text
    Check 'J3 and does not claim uncommitted work it did not see' `
        ($rj.Text -notmatch 'uncommitted') $rj.Text

    # Now the 2026-08-23 shape: the harness goes green over an edit that has not
    # been committed yet, so the stamp holds content this HEAD does not.
    Set-ProvFile 'scripts\go-loop-lock.ps1' "# fake lock v2 - green, not yet committed`n"
    Invoke-Due update -Guard 'go-loop' -AtRepo $ProvFixture | Out-Null
    $rj = Invoke-Due check -Guard 'go-loop' -AtRepo $ProvFixture
    Check 'J4 the tree is still CURRENT (content is what the gate compares)' `
        ($rj.Exit -eq 0 -and $rj.Text -match 'GUARD CURRENT go-loop') $rj.Text
    Check 'J5 and the line says the stamp was taken over uncommitted work' `
        ($rj.Text -match "from $gitOk \+1 uncommitted") $rj.Text
    $provStamp = Get-Content -LiteralPath (Join-Path $ProvFixture 'test\win32\go-loop-guard.stamp.json') -Raw | ConvertFrom-Json
    Check 'J6 and the stamp names which file it was' `
        (@($provStamp.uncommitted) -contains 'scripts/go-loop-lock.ps1') `
        (@($provStamp.uncommitted) -join ', ')

    # Committing it does not change the verdict - it changes the sentence.
    & git -C $ProvFixture add -A 2>$null | Out-Null
    & git -C $ProvFixture -c commit.gpgsign=false commit -q -m 'fixture v2' 2>$null | Out-Null
    Set-ProvFile 'scripts\go-loop-exec.ps1' "# fake exec v2`n"
    & git -C $ProvFixture add -A 2>$null | Out-Null
    & git -C $ProvFixture -c commit.gpgsign=false commit -q -m 'fixture v3' 2>$null | Out-Null
    $head3 = (& git -C $ProvFixture rev-parse --short HEAD 2>$null | Out-String).Trim()
    Invoke-Due update -Guard 'go-loop' -AtRepo $ProvFixture | Out-Null
    $rj = Invoke-Due check -Guard 'go-loop' -AtRepo $ProvFixture
    Check 'J7 a stamp taken after the commit drops the qualifier again' `
        ($rj.Text -match 'GUARD CURRENT go-loop' -and $rj.Text -notmatch 'uncommitted') $rj.Text
    Check 'J8 and names the commit that does hold the stamped content' `
        ($rj.Text -match "from $head3\b") $rj.Text

    # --- K. cleared from CI: the machine that CAN answer -------------------
    # T1189. The packaging row asks whether the MSI still compiles, and this box
    # cannot answer it: wixl is Linux tooling, Docker is deliberately kept down
    # here, so the row was due after every build-msi.sh edit and every commit in
    # between went out under `validate -NoGuardDue`. fork-ci's windows-cross job
    # compiles that package on every push, so the answer exists - it just lived
    # somewhere no stamp could read. `stamp-ci` reads it.
    #
    # What is measured here is the NARROWNESS of the claim it writes, because a
    # stamp is only worth what it refuses to say: a red job, a job that did not
    # run, and a green run over different bytes must all stamp nothing.
    Write-Host "`n-- K. stamp-ci: a green build machine clears an advisory row --"
    $CiFixture = Join-Path $env:TEMP ("ghoztty-guard-due-ci-" + [guid]::NewGuid().ToString('N').Substring(0, 8))
    function Set-CiFile([string]$rel, [string]$text) {
        $p = Join-Path $CiFixture $rel
        New-Item -ItemType Directory -Force -Path (Split-Path -Parent $p) | Out-Null
        [System.IO.File]::WriteAllText($p, ($text -replace "`r`n", "`n"),
            (New-Object System.Text.UTF8Encoding($false)))
    }
    function Set-CiRuns($runs) {
        $f = Join-Path $CiFixture 'runs.json'
        [System.IO.File]::WriteAllText($f, (ConvertTo-Json -Depth 6 -InputObject @($runs)),
            (New-Object System.Text.UTF8Encoding($false)))
        return $f
    }
    function Invoke-StampCi([string]$RunsFile) {
        $a = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $Due, 'stamp-ci',
            '-Guard', 'release-artifacts-packaging', '-Repo', $CiFixture, '-RunsJsonFile', $RunsFile,
            '-IgnoreRunState')
        $out = & powershell.exe @a 2>&1
        return [pscustomobject]@{ Exit = $LASTEXITCODE; Text = (@($out) -join "`n") }
    }

    Set-CiFile 'dist\windows-installer\build-msi.sh' "# fake msi builder v1`n"
    & git -C $CiFixture init -q 2>$null | Out-Null
    & git -C $CiFixture config user.email 'harness@example.invalid' 2>$null | Out-Null
    & git -C $CiFixture config user.name 'guard-due harness' 2>$null | Out-Null
    & git -C $CiFixture config core.autocrlf false 2>$null | Out-Null
    & git -C $CiFixture add -A 2>$null | Out-Null
    & git -C $CiFixture -c commit.gpgsign=false commit -q -m 'msi v1' 2>$null | Out-Null
    $ciSha1 = (& git -C $CiFixture rev-parse HEAD 2>$null | Out-String).Trim()
    Set-CiFile 'dist\windows-installer\build-msi.sh' "# fake msi builder v2 - packaging rule changed`n"
    & git -C $CiFixture add -A 2>$null | Out-Null
    & git -C $CiFixture -c commit.gpgsign=false commit -q -m 'msi v2' 2>$null | Out-Null
    $ciSha2 = (& git -C $CiFixture rev-parse HEAD 2>$null | Out-String).Trim()
    Check 'K0 the CI fixture is a real repo with two commits (positive control)' `
        ($ciSha1 -and $ciSha2 -and $ciSha1 -ne $ciSha2) "1=$ciSha1 2=$ciSha2"

    $ciStampPath = Join-Path $CiFixture 'test\win32\release-artifacts-packaging.stamp.json'

    # K1: nothing green to read.
    $runsFile = Set-CiRuns @(
        [pscustomobject]@{ databaseId = 1; headSha = $ciSha2; workflowName = 'Fork CI'
            status = 'completed'; conclusion = 'failure'; url = 'https://example.invalid/1' })
    $rk = Invoke-StampCi $runsFile
    Check 'K1 a red build machine stamps nothing' `
        ($rk.Exit -eq 1 -and $rk.Text -match 'CI EVIDENCE NONE') "exit=$($rk.Exit): $($rk.Text)"
    Check 'K1b and writes no stamp file' (-not (Test-Path -LiteralPath $ciStampPath)) ''

    # K2: the run is green but the job that proves this row is not. A workflow
    # can go green with its packaging job skipped or failed-then-ignored, and a
    # stamp taken from that would vouch for a compile that never happened.
    $runsFile = Set-CiRuns @(
        [pscustomobject]@{ databaseId = 2; headSha = $ciSha2; workflowName = 'Fork CI'
            status = 'completed'; conclusion = 'success'; url = 'https://example.invalid/2'
            jobs = @([pscustomobject]@{ name = 'windows-cross'; conclusion = 'failure' }) })
    $rk = Invoke-StampCi $runsFile
    Check 'K2 a green run whose named job failed stamps nothing' `
        ($rk.Exit -eq 1 -and $rk.Text -match 'CI EVIDENCE REJECTED') "exit=$($rk.Exit): $($rk.Text)"
    Check 'K2b and says which job it was' ($rk.Text -match "job 'windows-cross' concluded failure") $rk.Text

    # K3: the whole point. The run is green, the job is green, and it built
    # DIFFERENT BYTES - which is the shape a stamp must never be written from.
    $runsFile = Set-CiRuns @(
        [pscustomobject]@{ databaseId = 3; headSha = $ciSha1; workflowName = 'Fork CI'
            status = 'completed'; conclusion = 'success'; url = 'https://example.invalid/3'
            jobs = @([pscustomobject]@{ name = 'windows-cross'; conclusion = 'success' }) })
    $rk = Invoke-StampCi $runsFile
    Check 'K3 a green job over OTHER code stamps nothing' `
        ($rk.Exit -eq 1 -and $rk.Text -match 'CI EVIDENCE REJECTED') "exit=$($rk.Exit): $($rk.Text)"
    Check 'K3b and names the file that differs from what that run built' `
        ($rk.Text -match 'build-msi\.sh differs from the version that run built') $rk.Text
    Check 'K3c and still writes no stamp file' (-not (Test-Path -LiteralPath $ciStampPath)) ''

    # K4: green job over exactly these bytes.
    $runsFile = Set-CiRuns @(
        [pscustomobject]@{ databaseId = 4; headSha = $ciSha2; workflowName = 'Fork CI'
            status = 'completed'; conclusion = 'success'; url = 'https://example.invalid/4'
            jobs = @([pscustomobject]@{ name = 'windows-cross'; conclusion = 'success' }) })
    $rk = Invoke-StampCi $runsFile
    Check 'K4 a green job over exactly this code stamps the row' `
        ($rk.Exit -eq 0 -and $rk.Text -match 'STAMPED FROM CI release-artifacts-packaging') "exit=$($rk.Exit): $($rk.Text)"
    $ciStamp = $null
    if (Test-Path -LiteralPath $ciStampPath) {
        $ciStamp = Get-Content -LiteralPath $ciStampPath -Raw | ConvertFrom-Json
    }
    Check 'K4b and the stamp records where the evidence came from' `
        ($ciStamp -and [string]$ciStamp.source -eq 'ci' -and [string]$ciStamp.ciSha -eq $ciSha2 -and
            [string]$ciStamp.ciRun -eq 'https://example.invalid/4') (($ciStamp | ConvertTo-Json -Depth 4))

    $rk2 = Invoke-Due check -Guard 'release-artifacts-packaging' -AtRepo $CiFixture
    Check 'K5 the row reads CURRENT afterwards' `
        ($rk2.Exit -eq 0 -and $rk2.Text -match 'GUARD CURRENT release-artifacts-packaging') $rk2.Text
    Check 'K5b and the line says the proof came from CI, not from here' `
        ($rk2.Text -match 'from CI run https://example\.invalid/4') $rk2.Text

    $rk = Invoke-StampCi $runsFile
    Check 'K6 re-stamping the same run is a no-op (no diff nobody meant)' `
        ($rk.Exit -eq 0 -and $rk.Text -match 'STAMP UNCHANGED') "exit=$($rk.Exit): $($rk.Text)"

    # K7: the next packaging edit is due again - advisory, with BOTH remedies
    # named, because on this box only one of them can ever work.
    Set-CiFile 'dist\windows-installer\build-msi.sh' "# fake msi builder v3 - not pushed yet`n"
    $rk2 = Invoke-Due check -Guard 'release-artifacts-packaging' -AtRepo $CiFixture
    Check 'K7 an edit after a CI stamp is due again' `
        ($rk2.Text -match 'GUARD DUE \(advisory\) release-artifacts-packaging') $rk2.Text
    Check 'K7b and names the CI route as well as the Docker one' `
        ($rk2.Text -match 'stamp-ci -Guard release-artifacts-packaging' -and
         $rk2.Text -match '-RequireDocker') $rk2.Text

    # K8: and the force. An advisory row must not fail the pre-commit gate -
    # that is the whole de-escalation - while a blocking row still does (D1).
    # Three other rows cover build-msi.sh too (install-launch, install-restart,
    # install-prepare) and all of them BLOCK - they are what makes a packaging
    # edit produce evidence at all. They are stamped first so what is measured
    # here is the advisory row ALONE, which is the state this box is permanently
    # in. Derived from the check output rather than named, so a fourth row
    # covering the same file does not quietly turn this arm into a pass for the
    # wrong reason.
    $rkAll = Invoke-Due check -AtRepo $CiFixture
    foreach ($line in ($rkAll.Text -split "`r?`n")) {
        if ($line -match '^GUARD DUE ([^ (][^:]*):') {
            Invoke-Due update -Guard $matches[1] -AtRepo $CiFixture | Out-Null
        }
    }
    $rk3 = Invoke-Validate -GuardRepo $CiFixture
    Check 'K8 validate does not fail over an advisory row' `
        ($rk3.Text -notmatch 'GUARD DUE' -and $rk3.Text -notmatch 'unrun harness is a problem here') $rk3.Text

    # K9: the hatch says what it excused. `-NoGuardDue` used to print one line
    # whatever the state was, so a turn excusing an unrunnable harness and a
    # turn excusing a RED one left identical evidence behind them.
    $rk4 = Invoke-Validate -GuardRepo $Fixture -NoGuardDue
    Check 'K9 -NoGuardDue names what it excused' `
        ($rk4.Text -match 'excused: GUARD DUE go-loop') $rk4.Text

    $rk5 = Invoke-Due 'stamp-ci' -Guard 'go-loop' -AtRepo $CiFixture
    Check 'K10 a row with no CI evidence cannot be stamped from CI' `
        ($rk5.Exit -eq 2 -and $rk5.Text -match 'no selected guard declares CiEvidence') "exit=$($rk5.Exit): $($rk5.Text)"

    # K11-K13 (T1236): the claim's shape. `-DueOnly` is silent over a current
    # row - every turn asks, so a current row must not cost a gh call - and
    # asks CI about the branch this one PUSHES to: lane b's local `lane-b`
    # tracks the shared trunk, and CI has never built a branch called lane-b.
    function Invoke-StampCiDue([string]$RunsFile) {
        $a = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $Due, 'stamp-ci', '-DueOnly',
            '-Repo', $CiFixture, '-RunsJsonFile', $RunsFile, '-IgnoreRunState')
        $out = & powershell.exe @a 2>&1
        return [pscustomobject]@{ Exit = $LASTEXITCODE; Text = (@($out) -join "`n") }
    }
    Set-CiFile 'dist\windows-installer\build-msi.sh' "# fake msi builder v2 - packaging rule changed`n"
    $rk = Invoke-StampCiDue $runsFile
    Check 'K11 -DueOnly over a CURRENT row says nothing and exits 0' `
        ($rk.Exit -eq 0 -and -not $rk.Text.Trim()) "exit=$($rk.Exit): $($rk.Text)"

    & git -C $CiFixture checkout -q -b lane-x 2>$null | Out-Null
    & git -C $CiFixture config remote.origin.url 'https://example.invalid/fixture.git' 2>$null | Out-Null
    & git -C $CiFixture config remote.origin.fetch '+refs/heads/*:refs/remotes/origin/*' 2>$null | Out-Null
    & git -C $CiFixture config branch.lane-x.remote origin 2>$null | Out-Null
    & git -C $CiFixture config branch.lane-x.merge 'refs/heads/users/fixture/trunk' 2>$null | Out-Null
    Set-CiFile 'dist\windows-installer\build-msi.sh' "# fake msi builder v4 - due again`n"
    $noneFile = Set-CiRuns @()
    $rk = Invoke-StampCiDue $noneFile
    Check 'K12 -DueOnly over a DUE row does ask, and names the PUSHED branch, not the local one' `
        ($rk.Exit -eq 1 -and $rk.Text -match "no successful 'Fork CI' run on users/fixture/trunk") "exit=$($rk.Exit): $($rk.Text)"
    # Set-CiRuns always rewrites the same runs.json, so K12's empty list has to
    # be replaced by K4's green run before this arm means anything.
    $runsFile = Set-CiRuns @(
        [pscustomobject]@{ databaseId = 4; headSha = $ciSha2; workflowName = 'Fork CI'
            status = 'completed'; conclusion = 'success'; url = 'https://example.invalid/4'
            jobs = @([pscustomobject]@{ name = 'windows-cross'; conclusion = 'success' }) })
    $rk = Invoke-StampCiDue $runsFile
    Check 'K13 a green run over other bytes still stamps nothing under -DueOnly' `
        ($rk.Exit -eq 1 -and $rk.Text -match 'CI EVIDENCE REJECTED' -and $rk.Text -notmatch 'stamp:') "exit=$($rk.Exit): $($rk.Text)"

    # --- L. the table's own integrity ---------------------------------------
    # T1227. Every arm above measures what the table SAYS about the tree; these
    # measure whether the table can say anything at all. A `Covers` entry that
    # matches no file contributes nothing and says nothing: Get-CoveredFiles
    # asks with -ErrorAction SilentlyContinue and moves on, so a row with one
    # good pattern and one broken one reads CURRENT while watching one file
    # fewer than it claims. The task that produced this section was filed
    # against two rows believed to hold control characters; they did not (the
    # bytes came from a tool that mangles backslashes on the way to a terminal),
    # and the check below is what makes that answerable in a second instead of
    # by reading a file's bytes by hand.
    #
    # Each arm drives a COPY of the real script whose table has been spliced out
    # for a fixture-sized one - so the fault logic under test is the shipped
    # code path, and the copy's own repo is the fixture, which is what arms the
    # check (it is deliberately inert against a foreign tree).
    Write-Host "`n-- L. the coverage table itself --"

    $TabFixture = Join-Path $env:TEMP ("ghoztty-guard-tab-" + [guid]::NewGuid().ToString('N').Substring(0, 8))
    New-Item -ItemType Directory -Force -Path (Join-Path $TabFixture 'scripts') | Out-Null
    New-Item -ItemType Directory -Force -Path (Join-Path $TabFixture 'test\win32') | Out-Null
    foreach ($n in @('good-one.ps1', 'good-two.ps1')) {
        [System.IO.File]::WriteAllText((Join-Path $TabFixture "scripts\$n"), "# fixture`n",
            (New-Object System.Text.UTF8Encoding($false)))
    }

    $realDue = [System.IO.File]::ReadAllText($Due, [System.Text.Encoding]::UTF8)
    $tabStart = $realDue.IndexOf('$GuardTable = @(')
    $tabEnd = $realDue.IndexOf("function Get-RepoRelative")
    Check 'L0 the real script still has the two anchors this section splices between' `
        ($tabStart -ge 0 -and $tabEnd -gt $tabStart) "start=$tabStart end=$tabEnd"

    function Set-FixtureTable([string[]]$patterns) {
        # The copy, with a one-row table naming exactly $patterns.
        $rows = ($patterns | ForEach-Object { "            '" + $_ + "'" }) -join ",`n"
        $table = @"
`$GuardTable = @(
    [pscustomobject]@{
        Name   = 'fixture-row'
        Script = 'test\win32\fixture-row.ps1'
        Stamp  = 'test\win32\fixture-row.stamp.json'
        Covers = @(
$rows
        )
    }
)

"@
        $text = $realDue.Substring(0, $tabStart) + $table + $realDue.Substring($tabEnd)
        [System.IO.File]::WriteAllText((Join-Path $TabFixture 'scripts\guard-due.ps1'), $text,
            (New-Object System.Text.UTF8Encoding($false)))
    }

    function Invoke-TabDue([string]$Action = 'check') {
        $a = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File',
            (Join-Path $TabFixture 'scripts\guard-due.ps1'), $Action, '-Repo', $TabFixture)
        if ($Action -eq 'update') { $a += '-IgnoreRunState' }
        $out = & powershell.exe @a 2>&1
        return [pscustomobject]@{ Exit = $LASTEXITCODE; Text = (@($out) -join "`n") }
    }

    # L1: the negative control. A table whose every path resolves is silent, and
    # a check that is silent for a table with a hole would prove nothing.
    Set-FixtureTable @('scripts\good-one.ps1', 'scripts\good-two.ps1')
    Invoke-TabDue update | Out-Null
    $rl = Invoke-TabDue
    Check 'L1 a table whose paths all resolve reports no fault' `
        ($rl.Exit -eq 0 -and $rl.Text -notmatch 'GUARD TABLE FAULT' -and $rl.Text -match 'GUARD CURRENT') `
        "exit=$($rl.Exit): $($rl.Text)"

    # L2: the fault itself - one good pattern, one that names a file that is not
    # there. This is the state T1227 was filed about.
    Set-FixtureTable @('scripts\good-one.ps1', 'scripts\gone-missing.ps1')
    $rl = Invoke-TabDue
    Check 'L2 a pattern matching nothing beside one that matches is a FAULT' `
        ($rl.Text -match "GUARD TABLE FAULT fixture-row: covers 'scripts\\gone-missing\.ps1'") $rl.Text
    Check 'L2b and it FAILS the check, so the pre-commit gate refuses it' `
        ($rl.Exit -ne 0) "exit=$($rl.Exit): $($rl.Text)"
    Check 'L2c and the fault names the remedy' `
        ($rl.Text -match 'fix the path in scripts\\guard-due\.ps1') $rl.Text

    # L3: the exact byte shape the task described - a backslash eaten by a shell
    # heredoc, leaving 0x07 behind. Named by code, because "a path that looks
    # right and is not" is unreadable without one.
    $bel = [string][char]7
    Set-FixtureTable @('scripts\good-one.ps1', ("scripts" + $bel + "pprt.ps1"))
    $rl = Invoke-TabDue
    Check 'L3 a Covers path carrying a control character is a FAULT' `
        ($rl.Exit -ne 0 -and $rl.Text -match 'GUARD TABLE FAULT fixture-row' -and $rl.Text -match 'contains 0x07') $rl.Text

    # L4: scope. A row that matches nothing AT ALL is a foreign tree, not a
    # typo, and already has its own sentence; faulting it would make this check
    # fire on every fixture run in this file and be turned off within a day.
    Set-FixtureTable @('scripts\nope-one.ps1', 'scripts\nope-two.ps1')
    # Without L1's stamp: an unmatched row that HAS one is a row whose files
    # vanished, which is a different (and correctly due) sentence.
    Remove-Item -LiteralPath (Join-Path $TabFixture 'test\win32\fixture-row.stamp.json') -Force -ErrorAction SilentlyContinue
    $rl = Invoke-TabDue
    Check 'L4 a row that matches nothing at all is N/A, not a fault' `
        ($rl.Text -match 'GUARD N/A fixture-row' -and $rl.Text -notmatch 'GUARD TABLE FAULT') $rl.Text

    # L5: and the live table, which is the answer T1227 actually wanted. The
    # real script, the real repo, no fixture: every one of its rows names paths
    # that exist.
    $out5 = & powershell.exe @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $Due, 'check', '-Repo', $Repo) 2>&1
    Check 'L5 the shipped coverage table has no unmatched or corrupt path' `
        ((@($out5) -join "`n") -notmatch 'GUARD TABLE FAULT') (@($out5 | Select-String 'FAULT') -join "`n")

    # --- M. the OTHER tree moving reopens the question ----------------------
    # T1325. Every arm above keys the guard on files in OUR tree, and that is
    # the whole vocabulary a row had. `hook-json` asserts something else: that
    # the vendored asset mirror is byte-identical to tip-of-main. Nothing here
    # changes when main advances, so on 2026-09-02 main rewrote two SKILL.md
    # files, the mirror was stale from that moment, and the guard stayed CURRENT
    # for two days until an unrelated edit to a covered file happened to reopen
    # it. A check that can only go red by accident is the T1099 shape.
    #
    # So a row may also name `Upstream` paths, read out of `origin/main`, whose
    # BLOB shas go in the stamp. Blob rather than head sha: ordinary main churn
    # stays silent, and a change to a file we actually mirror does not.
    #
    # Proved against a synthetic advance of a fixture's own origin/main, never
    # by waiting for the real main to move.
    Write-Host "`n-- M. an upstream advance reopens the guard --"

    $UpFixture = Join-Path $env:TEMP ("ghoztty-guard-up-" + [guid]::NewGuid().ToString('N').Substring(0, 8))
    New-Item -ItemType Directory -Force -Path (Join-Path $UpFixture 'scripts') | Out-Null
    New-Item -ItemType Directory -Force -Path (Join-Path $UpFixture 'test\win32') | Out-Null
    New-Item -ItemType Directory -Force -Path (Join-Path $UpFixture 'vendor') | Out-Null
    New-Item -ItemType Directory -Force -Path (Join-Path $UpFixture 'source') | Out-Null

    function Set-UpFile([string]$rel, [string]$text) {
        [System.IO.File]::WriteAllText((Join-Path $UpFixture $rel), ($text -replace "`r`n", "`n"),
            (New-Object System.Text.UTF8Encoding($false)))
    }
    function Invoke-UpGit([string[]]$argList) {
        # An explicit identity and NO hooks path: this fixture must not inherit
        # the repo's commit guard, whose whole job is to refuse a commit it did
        # not arrange.
        # core.autocrlf=false so `git add` does not warn about line endings, and
        # try/catch because a native command's stderr is a terminating
        # NativeCommandError under this harness's ErrorActionPreference - a
        # warning must not end the run.
        $a = @('-C', $UpFixture, '-c', 'core.hooksPath=', '-c', 'core.autocrlf=false',
            '-c', 'user.name=guard-due fixture', '-c', 'user.email=fixture@example.invalid',
            '-c', 'commit.gpgsign=false') + $argList
        $code = 1
        try { & git @a *> $null; $code = $LASTEXITCODE } catch { $code = $LASTEXITCODE }
        return $code
    }
    function Set-UpTable {
        # The real script, its table spliced out for one row that watches both
        # a local file and an upstream one.
        $table = @"
`$GuardTable = @(
    [pscustomobject]@{
        Name     = 'fixture-row'
        Script   = 'test\win32\fixture-row.ps1'
        Stamp    = 'test\win32\fixture-row.stamp.json'
        Covers   = @(
            'scripts\good-one.ps1',
            'vendor\mirror.md'
        )
        Upstream = @(
            'source/thing.md'
        )
    }
)

"@
        $text = $realDue.Substring(0, $tabStart) + $table + $realDue.Substring($tabEnd)
        [System.IO.File]::WriteAllText((Join-Path $UpFixture 'scripts\guard-due.ps1'), $text,
            (New-Object System.Text.UTF8Encoding($false)))
    }
    function Invoke-UpDue([string]$Action = 'check') {
        $a = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File',
            (Join-Path $UpFixture 'scripts\guard-due.ps1'), $Action, '-Repo', $UpFixture)
        if ($Action -eq 'update') { $a += '-IgnoreRunState' }
        $out = & powershell.exe @a 2>&1
        return [pscustomobject]@{ Exit = $LASTEXITCODE; Text = (@($out) -join "`n") }
    }

    Set-UpFile 'scripts\good-one.ps1' "# fixture`n"
    Set-UpFile 'source\thing.md' "upstream v1`n"
    Set-UpFile 'vendor\mirror.md' "upstream v1`n"
    Set-UpTable
    Invoke-UpGit @('init', '--initial-branch=main') | Out-Null
    Invoke-UpGit @('add', '-A') | Out-Null
    $rcCommit = Invoke-UpGit @('commit', '--no-verify', '-m', 'fixture v1')
    # `origin/main` fabricated locally: a remote-tracking ref is just a ref, and
    # nothing in the gate cares how it got there.
    Invoke-UpGit @('update-ref', 'refs/remotes/origin/main', 'HEAD') | Out-Null
    $mainSha1 = ''
    try { $mainSha1 = (& git -C $UpFixture rev-parse --verify --quiet 'origin/main:source/thing.md' 2>$null | Out-String).Trim() } catch { $mainSha1 = '' }
    Check 'M0 the fixture has a fabricated origin/main naming the watched blob' `
        ($rcCommit -eq 0 -and $mainSha1) "commit=$rcCommit blob=$mainSha1"

    $r = Invoke-UpDue update
    Check 'M1 a first stamp records the run' ($r.Text -match 'STAMPED fixture-row') $r.Text
    $stampPath = Join-Path $UpFixture 'test\win32\fixture-row.stamp.json'
    $stampText = [System.IO.File]::ReadAllText($stampPath)
    Check 'M2 the stamp carries the upstream blob sha beside the file hashes' `
        ($stampText -match 'origin/main:source/thing\.md' -and $stampText -match [regex]::Escape($mainSha1)) $stampText

    # The negative control: nothing has moved on either side.
    $r = Invoke-UpDue
    Check 'M3 with main where it was, the guard is CURRENT' `
        ($r.Exit -eq 0 -and $r.Text -match 'GUARD CURRENT fixture-row') "exit=$($r.Exit): $($r.Text)"

    # The advance. Only the upstream tree moves; every covered file in this tree
    # is byte-for-byte what it was when the stamp was taken.
    Set-UpFile 'source\thing.md' "upstream v2 - main said something new`n"
    Invoke-UpGit @('add', '-A') | Out-Null
    Invoke-UpGit @('commit', '--no-verify', '-m', 'fixture v2') | Out-Null
    Invoke-UpGit @('update-ref', 'refs/remotes/origin/main', 'HEAD') | Out-Null
    # `vendor\mirror.md` - the only covered file this row shares a subject with -
    # is deliberately left holding the stamped bytes, so the ONLY difference in
    # the world is main's.

    $r = Invoke-UpDue
    Check 'M4 main advancing over a watched file reopens the guard' `
        ($r.Exit -eq 1 -and $r.Text -match 'GUARD DUE fixture-row') "exit=$($r.Exit): $($r.Text)"
    Check 'M5 and it is named as an upstream move, not as our edit' `
        ($r.Text -match 'upstream\s+origin/main:source/thing\.md' -and $r.Text -notmatch 'changed\s+vendor/mirror\.md') $r.Text

    Check 'M6 the local files are untouched, so this is the upstream half alone' `
        ($r.Text -notmatch 'changed\s+scripts/good-one\.ps1') $r.Text

    # Re-vendoring alone does not clear it - only a run of the harness does,
    # which is the same contract every other arm here measures.
    Set-UpFile 'vendor\mirror.md' "upstream v2 - main said something new`n"
    $r = Invoke-UpDue
    Check 'M7 re-vendoring without running the harness is still DUE' `
        ($r.Exit -eq 1) "exit=$($r.Exit): $($r.Text)"

    Invoke-UpDue update | Out-Null
    $r = Invoke-UpDue
    Check 'M8 a run over the new upstream sha is CURRENT again' `
        ($r.Exit -eq 0 -and $r.Text -match 'GUARD CURRENT fixture-row') "exit=$($r.Exit): $($r.Text)"

    # A tree that cannot ask the question must not answer it. Deleting the
    # remote-tracking ref is the fresh-clone / fixture-repo case, and it has to
    # read as "no upstream finding", never as "everything moved".
    $stampBefore = [System.IO.File]::ReadAllText($stampPath)
    Invoke-UpGit @('update-ref', '-d', 'refs/remotes/origin/main') | Out-Null
    $r = Invoke-UpDue
    Check 'M9 with no origin/main the upstream half is silent, not red' `
        ($r.Exit -eq 0 -and $r.Text -notmatch 'upstream\s+origin/main') "exit=$($r.Exit): $($r.Text)"
    Invoke-UpDue update | Out-Null
    $stampAfter = [System.IO.File]::ReadAllText($stampPath)
    Check 'M10 and stamping there carries the upstream shas forward rather than erasing them' `
        ($stampAfter -match 'origin/main:source/thing\.md') $stampAfter

    # M11: the live table. `hook-json` is the row this section exists for, and
    # the claim worth holding is that it still declares the watch.
    $realTableText = $realDue.Substring($tabStart, $tabEnd - $tabStart)
    # The ghoztty skill is watched as its whole directory (T2318: a tree id, so
    # a reference file main adds moves it too).
    # process-feedback left the list with main 51905d81f, which retired that
    # skill (T3960).
    Check 'M11 the shipped hook-json row watches main''s copies of the vendored assets' `
        ($realTableText -match "'macos/Resources/Ghoztty/skills/ghoztty'" -and
         $realTableText -match 'macos/Resources/Ghoztty/hooks/ghoztty-banner\.sh') $realTableText

    # --- N. the gate watches itself (T921) ----------------------------------
    # The one script that can fail a commit over a stale harness used to be the
    # one nothing re-checked: no row pointed its harness at it, and this file
    # never stamped. Both halves are pinned here.
    Write-Host "`n-- N. the gate's own row --"
    Check 'N1 the live table has a guard-due row run by this harness' `
        ($realTableText -match "(?s)Name\s*=\s*'guard-due'\s*\r?\n\s*Script\s*=\s*'test\\win32\\guard-due\.ps1'") $realTableText
    Check 'N2 and it covers the gate itself and this harness' `
        ($realTableText -match "(?s)Name\s*=\s*'guard-due'.*?Covers\s*=\s*@\(\s*'scripts\\guard-due\.ps1',(\s*'[^']+',)*\s*'test\\win32\\guard-due\.ps1'\s*\)") $realTableText
    $selfSrc = [System.IO.File]::ReadAllText($PSCommandPath)
    Check 'N3 this harness stamps its row only inside a failures-eq-0 branch' `
        ($selfSrc -match '(?s)if \(\$script:failures -eq 0\) \{\s*\r?\n\s*&[^\r\n]*\$Due `\s*\r?\n\s*update -Guard guard-due') ''

    # --- O. a known-blocked row names its task, and only while it is open ----
    # T938. A guard this box cannot clear, reported identically to a fresh
    # regression, was filed as a NEW task by every turn that met it - T898
    # collected twelve duplicates. A row may now name the open task that
    # already explains it. The pointer is read from the task file, never
    # trusted, so closing the task makes the note disappear by itself.
    Write-Host "`n-- O. known-blocked rows --"

    $KbFixture = Join-Path $env:TEMP ("ghoztty-guard-kb-" + [guid]::NewGuid().ToString('N').Substring(0, 8))
    foreach ($d in @('scripts', 'test\win32', 'docs\design\windows-parity-tasks')) {
        New-Item -ItemType Directory -Force -Path (Join-Path $KbFixture $d) | Out-Null
    }
    function Set-KbFile([string]$rel, [string]$text) {
        [System.IO.File]::WriteAllText((Join-Path $KbFixture $rel), ($text -replace "`r`n", "`n"),
            (New-Object System.Text.UTF8Encoding($false)))
    }
    function Set-KbTask([string]$status) {
        Set-KbFile 'docs\design\windows-parity-tasks\T9001.md' (
            "---`nid: T9001`ntitle: `"The fixture harness needs a second machine`"`nstatus: `"$status`"`n---`n`n# T9001`n")
    }
    Set-KbFile 'scripts\blocked-one.ps1' "# fixture`n"
    Set-KbFile 'scripts\plain-one.ps1' "# fixture`n"
    $kbTable = @"
`$GuardTable = @(
    [pscustomobject]@{
        Name           = 'kb-blocked'
        Script         = 'test\win32\kb-blocked.ps1'
        Stamp          = 'test\win32\kb-blocked.stamp.json'
        KnownBlockedBy = 'T9001'
        Covers         = @(
            'scripts\blocked-one.ps1'
        )
    },
    [pscustomobject]@{
        Name   = 'kb-plain'
        Script = 'test\win32\kb-plain.ps1'
        Stamp  = 'test\win32\kb-plain.stamp.json'
        Covers = @(
            'scripts\plain-one.ps1'
        )
    }
)

"@
    [System.IO.File]::WriteAllText((Join-Path $KbFixture 'scripts\guard-due.ps1'),
        ($realDue.Substring(0, $tabStart) + $kbTable + $realDue.Substring($tabEnd)),
        (New-Object System.Text.UTF8Encoding($false)))
    function Invoke-KbDue([string]$Guard, [switch]$Json) {
        $a = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File',
            (Join-Path $KbFixture 'scripts\guard-due.ps1'), 'check', '-Repo', $KbFixture, '-Guard', $Guard)
        if ($Json) { $a += '-Json' }
        $out = & powershell.exe @a 2>&1
        return [pscustomobject]@{ Exit = $LASTEXITCODE; Text = (@($out) -join "`n") }
    }

    Set-KbTask 'blocked(needs a second machine)'
    $rb = Invoke-KbDue 'kb-blocked'
    Check 'O1 a due row naming an OPEN task prints the pointer beside the DUE line' `
        ($rb.Text -match 'GUARD DUE kb-blocked' -and
         $rb.Text -match 'known-blocked by T9001 \(blocked\(needs a second machine\)\): The fixture harness needs a second machine' -and
         $rb.Text -match 'do not file a new task') $rb.Text
    Check 'O2 and it is still honestly due: same exit code as any due row' `
        ($rb.Exit -eq 1) "exit=$($rb.Exit)"

    # The control: an ordinary due row. Same wording, same exit, no annotation.
    $rp = Invoke-KbDue 'kb-plain'
    Check 'O3 an ordinarily-due row is unchanged: no annotation, exit 1' `
        ($rp.Exit -eq 1 -and $rp.Text -match 'GUARD DUE kb-plain: no stamp' -and $rp.Text -notmatch 'known-blocked') `
        "exit=$($rp.Exit): $($rp.Text)"
    # Wording parity: the blocked row's report minus its two added lines is the
    # plain row's report with the name swapped - nothing else moved.
    $rbCore = (@($rb.Text -split "`n") | Where-Object { $_ -notmatch 'known-blocked|already tracked' }) -join "`n"
    Check 'O3b and the blocked row says nothing else differently' `
        (($rbCore -replace 'kb-blocked', 'kb-X') -eq ($rp.Text -replace 'kb-plain', 'kb-X')) "blocked:`n$rbCore`nplain:`n$($rp.Text)"

    $rj = Invoke-KbDue 'kb-blocked' -Json
    Check 'O4 -Json carries the verified pointer' `
        ($rj.Text -match '"KnownBlockedBy":\s*"T9001"') $rj.Text

    # The negative controls: the task closes, and the note must go with it.
    Set-KbTask 'done'
    $rb = Invoke-KbDue 'kb-blocked'
    Check 'O5 once the named task is DONE the annotation disappears' `
        ($rb.Exit -eq 1 -and $rb.Text -match 'GUARD DUE kb-blocked' -and $rb.Text -notmatch 'known-blocked') `
        "exit=$($rb.Exit): $($rb.Text)"
    $rj = Invoke-KbDue 'kb-blocked' -Json
    Check 'O5b and -Json reports no pointer for it' `
        ($rj.Text -match '"KnownBlockedBy":\s*""') $rj.Text
    Set-KbTask 'skipped(superseded)'
    $rb = Invoke-KbDue 'kb-blocked'
    Check 'O6 a SKIPPED task drops the annotation too' ($rb.Text -notmatch 'known-blocked') $rb.Text
    Remove-Item -LiteralPath (Join-Path $KbFixture 'docs\design\windows-parity-tasks\T9001.md') -Force
    $rb = Invoke-KbDue 'kb-blocked'
    Check 'O7 a pointer to a task that does not exist is dropped, not trusted' `
        ($rb.Exit -eq 1 -and $rb.Text -notmatch 'known-blocked') "exit=$($rb.Exit): $($rb.Text)"

    # O8: the live table. rdp-session is the row that needs this today - a
    # remote session must be originated by a person on a second machine.
    Check 'O8 the shipped rdp-session row names T1256 as its known blocker' `
        ($realTableText -match "(?s)Name\s*=\s*'rdp-session'.*?KnownBlockedBy\s*=\s*'T1256'.*?Covers") ''

    # --- P. every row's harness can clear its own row (T981) ---------------
    # A row whose harness never runs `update -Guard <its name>` is due forever:
    # a green run leaves it red, and the only way past is the -NoGuardDue hatch,
    # which is how the hatch stops meaning anything. agent-adopt shipped that
    # way and stayed due through every green run until T1042 added its tail.
    # Read as text, both spellings: `update -Guard name` and the array form
    # `'update', '-Guard', 'name'`. The name must end at a non-name character
    # so `viewer-feedback` is not satisfied by `viewer-feedback-capture`.
    Write-Host "`n-- P. every harness stamps its own row --"
    function Test-HarnessStampsGuard([string]$text, [string]$name) {
        $n = [regex]::Escape($name)
        if ($text -notmatch '\bupdate\b') { return $false }
        return ($text -match ("-Guard\s+'?" + $n + "(?![\w-])") -or
                $text -match ("'-Guard',\s*'" + $n + "'"))
    }
    $liveRows = @([regex]::Matches($realTableText,
        "Name\s*=\s*'([^']+)'\s*\r?\n\s*Script\s*=\s*'([^']+)'"))
    $untailed = New-Object System.Collections.Generic.List[string]
    foreach ($m in $liveRows) {
        $rowName = $m.Groups[1].Value
        $scriptPath = Join-Path $Repo $m.Groups[2].Value
        $src = if (Test-Path -LiteralPath $scriptPath) { [System.IO.File]::ReadAllText($scriptPath) } else { '' }
        if (-not (Test-HarnessStampsGuard $src $rowName)) { $untailed.Add("$rowName ($($m.Groups[2].Value))") }
    }
    Check 'P1 the sweep found the live rows (not an empty table scoring green)' ($liveRows.Count -ge 100) "rows=$($liveRows.Count)"
    Check 'P2 every live row''s harness runs update for its own guard' ($untailed.Count -eq 0) ($untailed -join '; ')
    # Negative controls: the check must be able to say no. agent-adopt as it
    # stood before T1042 is the real instance, read out of history.
    $preTail = (& git -C $Repo show '39b03d125^:test/win32/agent-adopt.ps1' 2>$null) -join "`n"
    Check 'P3 negative control: pre-T1042 agent-adopt.ps1 is flagged as untailed' `
        ($preTail.Length -gt 1000 -and -not (Test-HarnessStampsGuard $preTail 'agent-adopt')) "len=$($preTail.Length)"
    Check 'P4 negative control: a tail for a longer name does not satisfy the shorter one' `
        (-not (Test-HarnessStampsGuard "update -Guard viewer-feedback-capture -Repo x" 'viewer-feedback')) ''
    Check 'P5 positive control: the array spelling is recognised' `
        (Test-HarnessStampsGuard "@('-File', `$D, 'update', '-Guard', 'parity-decisions')" 'parity-decisions') ''

    # --- Q. the harnesses with NO row are a number (T996) -------------------
    # `check` can only speak for rows that exist, so a harness nobody gave a row
    # was found one at a time, by accident (T884, T967, T972, T981, T993).
    # `uncovered` enumerates test\win32\*.ps1 against the row Scripts, the
    # harness-floor members and a stated-reason exemption list. Driven against
    # a spliced copy whose table and exemptions are fixture-sized, with a
    # fixture HarnessFloor.ps1, so every bucket is exercised by name.
    Write-Host "`n-- Q. uncovered harnesses --"

    $QFixture = Join-Path $env:TEMP ("ghoztty-guard-q-" + [guid]::NewGuid().ToString('N').Substring(0, 8))
    foreach ($d in @('scripts\lib', 'test\win32\lib')) {
        New-Item -ItemType Directory -Force -Path (Join-Path $QFixture $d) | Out-Null
    }
    function Set-QFile([string]$rel, [string]$text) {
        [System.IO.File]::WriteAllText((Join-Path $QFixture $rel), ($text -replace "`r`n", "`n"),
            (New-Object System.Text.UTF8Encoding($false)))
    }
    foreach ($n in @('q-covered.ps1', 'q-floor.ps1', 'q-exempt.ps1', 'q-bare.ps1')) { Set-QFile "test\win32\$n" "# fixture`n" }
    # A helper under lib\ and a stamp are not harnesses and must not be counted.
    Set-QFile 'test\win32\lib\q-helper.ps1' "# fixture`n"
    Set-QFile 'test\win32\q-covered.stamp.json' "{}`n"
    # T1015: the four library buckets. q-helper is named EXPLICITLY by q-row;
    # q-floorlib is dot-sourced by a floor member; q-wild is covered only by a
    # wildcard and named in a floor member's COMMENT, neither of which runs it;
    # q-libexempt is the stated-reason exemption.
    foreach ($n in @('q-floorlib.ps1', 'q-wild.ps1', 'q-libexempt.ps1')) { Set-QFile "test\win32\lib\$n" "# fixture`n" }
    Set-QFile 'test\win32\q-floor.ps1' (
        ". (Join-Path `$PSScriptRoot 'lib\q-floorlib.ps1')`n" +
        "# the scan below looks for lib\q-wild.ps1 but never loads it`n")
    Set-QFile 'scripts\lib\HarnessFloor.ps1' (
        "`$script:HARNESS_FLOOR_AUDITS = @([pscustomobject]@{ Name = 'q-floor.ps1'; Why = 'fixture' })`n" +
        "function Get-HarnessFloorAudits { return @(`$script:HARNESS_FLOOR_AUDITS) }`n")
    function Set-QTable([string[]]$exemptScripts,
        [string[]]$libExempt = @('test\win32\lib\q-wild.ps1', 'test\win32\lib\q-libexempt.ps1')) {
        $ex = ($exemptScripts | ForEach-Object {
                "    [pscustomobject]@{ Script = '" + $_ + "'; Why = 'fixture reason' }" }) -join "`n"
        $lex = ($libExempt | ForEach-Object {
                "    [pscustomobject]@{ Script = '" + $_ + "'; Why = 'fixture reason' }" }) -join "`n"
        $table = @"
`$GuardTable = @(
    [pscustomobject]@{
        Name   = 'q-row'
        Script = 'test\win32\q-covered.ps1'
        Stamp  = 'test\win32\q-covered.stamp.json'
        Covers = @(
            'test\win32\q-covered.ps1',
            'test\win32\lib\q-helper.ps1',
            'test\win32\lib\q-w*.ps1'
        )
    }
)
`$UncoveredExempt = @(
$ex
)
`$LibUncoveredExempt = @(
$lex
)

"@
        [System.IO.File]::WriteAllText((Join-Path $QFixture 'scripts\guard-due.ps1'),
            ($realDue.Substring(0, $tabStart) + $table + $realDue.Substring($tabEnd)),
            (New-Object System.Text.UTF8Encoding($false)))
    }
    function Invoke-QDue([switch]$Json) {
        $a = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File',
            (Join-Path $QFixture 'scripts\guard-due.ps1'), 'uncovered', '-Repo', $QFixture)
        if ($Json) { $a += '-Json' }
        $out = & powershell.exe @a 2>&1
        return [pscustomobject]@{ Exit = $LASTEXITCODE; Text = (@($out) -join "`n") }
    }

    Set-QTable @('test\win32\q-exempt.ps1')
    $rq = Invoke-QDue
    Check 'Q1 the count line sorts every harness into its bucket' `
        ($rq.Text -match 'GUARD COVERAGE 1 of 4 harnesses have no row \(1 by row, 1 by harness-floor, 1 exempt\)') $rq.Text
    Check 'Q2 it names the uncovered harness and only that one' `
        ($rq.Text -match 'uncovered test\\win32\\q-bare\.ps1' -and
         @([regex]::Matches($rq.Text, '(?m)^\s+uncovered ')).Count -eq 1) $rq.Text
    Check 'Q3 a gap exits 1 and names the remedy' `
        ($rq.Exit -eq 1 -and $rq.Text -match 'remedy: give the harness a row') "exit=$($rq.Exit): $($rq.Text)"

    # The negative controls for the exemption list: an exemption is a claim,
    # and a claim that has stopped being true must say so.
    Set-QTable @('test\win32\q-exempt.ps1', 'test\win32\q-bare.ps1', 'test\win32\q-gone.ps1')
    $rq = Invoke-QDue
    Check 'Q4 an exemption naming a script that does not exist is STALE and exits 1' `
        ($rq.Exit -eq 1 -and $rq.Text -match 'EXEMPT STALE test\\win32\\q-gone\.ps1: no such script') "exit=$($rq.Exit): $($rq.Text)"
    Set-QTable @('test\win32\q-exempt.ps1', 'test\win32\q-bare.ps1', 'test\win32\q-covered.ps1')
    $rq = Invoke-QDue
    Check 'Q5 an exemption for a harness that has a row is STALE and names the row' `
        ($rq.Exit -eq 1 -and $rq.Text -match 'EXEMPT STALE test\\win32\\q-covered\.ps1: it has a row now \(q-row\)') "exit=$($rq.Exit): $($rq.Text)"

    # And the all-clear, so the exit code is shown to be able to say both things.
    Set-QTable @('test\win32\q-exempt.ps1', 'test\win32\q-bare.ps1')
    $rq = Invoke-QDue
    Check 'Q6 with every harness accounted for it reports 0 and exits 0' `
        ($rq.Exit -eq 0 -and $rq.Text -match 'GUARD COVERAGE 0 of 4 harnesses have no row \(1 by row, 1 by harness-floor, 2 exempt\)' -and
         $rq.Text -notmatch 'STALE|remedy') "exit=$($rq.Exit): $($rq.Text)"
    Set-QTable @('test\win32\q-exempt.ps1')
    $rj = Invoke-QDue -Json
    $qj = $null; try { $qj = $rj.Text | ConvertFrom-Json } catch { $qj = $null }
    Check 'Q7 -Json carries the same buckets' `
        ($null -ne $qj -and $qj.total -eq 4 -and $qj.row -eq 1 -and $qj.floor -eq 1 -and $qj.exempt -eq 1 -and
         @($qj.uncovered).Count -eq 1 -and @($qj.uncovered)[0] -eq 'test\win32\q-bare.ps1' -and
         $qj.libs.total -eq 4 -and @($qj.libs.uncovered).Count -eq 0) $rj.Text

    # T1015: the shared libraries get the same question. The negative control
    # is q-wild: a wildcard in a row's Covers and a mention in a floor member's
    # comment are exactly how TestDesktop.ps1 looked covered while nothing ran
    # it (T303), so neither may count.
    Set-QTable @('test\win32\q-exempt.ps1', 'test\win32\q-bare.ps1') @('test\win32\lib\q-libexempt.ps1')
    $rq = Invoke-QDue
    Check 'Q9 a library covered only by a wildcard or a comment is uncovered, and the gap exits 1' `
        ($rq.Exit -eq 1 -and
         $rq.Text -match 'LIB COVERAGE 1 of 4 shared test libraries have no behavioral row \(1 by row, 1 by harness-floor, 1 exempt\)' -and
         $rq.Text -match 'uncovered-lib test\\win32\\lib\\q-wild\.ps1' -and
         @([regex]::Matches($rq.Text, '(?m)^\s+uncovered-lib ')).Count -eq 1 -and
         $rq.Text -match 'remedy: name the library explicitly') "exit=$($rq.Exit): $($rq.Text)"
    Set-QTable @('test\win32\q-exempt.ps1', 'test\win32\q-bare.ps1') @(
        'test\win32\lib\q-wild.ps1', 'test\win32\lib\q-libexempt.ps1', 'test\win32\lib\q-gone.ps1', 'test\win32\lib\q-helper.ps1')
    $rq = Invoke-QDue
    Check 'Q10 a library exemption that is missing, or whose library has a row, is STALE in its own table' `
        ($rq.Exit -eq 1 -and
         $rq.Text -match 'EXEMPT STALE test\\win32\\lib\\q-gone\.ps1: no such library - drop it from \$LibUncoveredExempt' -and
         $rq.Text -match 'EXEMPT STALE test\\win32\\lib\\q-helper\.ps1: it has a row now \(q-row\) - drop it from \$LibUncoveredExempt') "exit=$($rq.Exit): $($rq.Text)"

    # The live table: the report runs, sees the real suite, and every shipped
    # exemption is still true. The gap itself is NOT asserted to be zero - it is
    # the number this exists to make readable, and it is worked down by rows.
    $outQ = @(& powershell.exe @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $Due, 'uncovered', '-Repo', $Repo) 2>&1) -join "`n"
    $liveTotal = if ($outQ -match 'GUARD COVERAGE \d+ of (\d+) harnesses') { [int]$Matches[1] } else { 0 }
    Check 'Q8 the live report counts the real suite and no shipped exemption is stale' `
        ($liveTotal -ge 300 -and $outQ -match 'LIB COVERAGE \d+ of \d+ shared test libraries' -and $outQ -notmatch 'EXEMPT STALE') `
        ((@($outQ -split "`n" | Select-Object -First 1) + @($outQ -split "`n" | Where-Object { $_ -match 'STALE' })) -join '; ')

    # --- R. an ack hands ONE red guard to the open task that owns it (T1165) -
    # The only way past a guard that runs and is red for a FILED defect used to
    # be -NoGuardDue, which switched off every row to excuse one. An ack names
    # the guard and the task, holds only while that task is open, and leaves
    # every other row enforced. Check-level arms run against the spliced
    # two-row table from section O; the validate arms run the real
    # parity-tasks.ps1 against the go-loop-shaped fixture.
    Write-Host "`n-- R. guard acks --"

    function Invoke-KbAck([string[]]$AckArgs) {
        $a = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File',
            (Join-Path $KbFixture 'scripts\guard-due.ps1')) + $AckArgs + @('-Repo', $KbFixture)
        $out = & powershell.exe @a 2>&1
        return [pscustomobject]@{ Exit = $LASTEXITCODE; Text = (@($out) -join "`n") }
    }
    function Set-KbTaskId([string]$id, [string]$status) {
        Set-KbFile ("docs\design\windows-parity-tasks\{0}.md" -f $id) (
            "---`nid: $id`ntitle: `"Fixture owner $id`"`nstatus: `"$status`"`n---`n`n# $id`n")
    }
    $kbAckFile = Join-Path $KbFixture 'docs\design\windows-parity-guard-acks\kb-plain.json'
    Set-KbTaskId 'T9001' 'todo'
    Set-KbTaskId 'T9002' 'done'

    $ra = Invoke-KbAck @('ack', '-Guard', 'kb-plain', '-Task', 'T9001')
    Check 'R1 ack hands a due guard to an open task and writes the ack file' `
        ($ra.Exit -eq 0 -and $ra.Text -match 'ACKED kb-plain -> T9001' -and (Test-Path -LiteralPath $kbAckFile)) "exit=$($ra.Exit): $($ra.Text)"
    $rc = Invoke-KbDue 'kb-plain'
    Check 'R2 the acked guard reads GUARD ACKED, names its owner, and exits 0' `
        ($rc.Exit -eq 0 -and $rc.Text -match 'GUARD ACKED \(T9001\) kb-plain: no stamp' -and
         $rc.Text -match 'owned by T9001 \(todo\): Fixture owner T9001' -and $rc.Text -notmatch 'GUARD DUE') "exit=$($rc.Exit): $($rc.Text)"
    $rall = Invoke-KbAck @('check')
    Check 'R3 an UNRELATED due guard in the same tree still fails the check (GUARD DUE beside GUARD ACKED)' `
        ($rall.Exit -eq 1 -and $rall.Text -match 'GUARD DUE kb-blocked' -and $rall.Text -match 'GUARD ACKED \(T9001\) kb-plain') "exit=$($rall.Exit): $($rall.Text)"
    $rj = Invoke-KbDue 'kb-plain' -Json
    Check 'R4 -Json carries the owner and exits 0 for an acked-only table' `
        ($rj.Exit -eq 0 -and $rj.Text -match '"AckedBy":\s*"T9001"') "exit=$($rj.Exit): $($rj.Text)"

    # The ack must not outlive its reason.
    Set-KbTaskId 'T9001' 'done'
    $rc = Invoke-KbDue 'kb-plain'
    Check 'R5 once the owning task closes the guard is GUARD DUE again with ACK EXPIRED naming the task, exit 1' `
        ($rc.Exit -eq 1 -and $rc.Text -match 'GUARD DUE kb-plain' -and
         $rc.Text -match 'ACK EXPIRED: this guard was acked to T9001, which is done') "exit=$($rc.Exit): $($rc.Text)"
    Remove-Item -LiteralPath (Join-Path $KbFixture 'docs\design\windows-parity-tasks\T9001.md') -Force
    $rc = Invoke-KbDue 'kb-plain'
    Check 'R6 an ack whose task does not exist is ACK EXPIRED (no such task), exit 1' `
        ($rc.Exit -eq 1 -and $rc.Text -match 'ACK EXPIRED: this guard was acked to T9001, which is no such task') "exit=$($rc.Exit): $($rc.Text)"

    # The refusals.
    $ra = Invoke-KbAck @('ack', '-Guard', 'kb-blocked', '-Task', 'T9002')
    Check 'R7 ACK REFUSED for a task that is already closed' `
        ($ra.Exit -eq 2 -and $ra.Text -match 'ACK REFUSED: T9002 is closed \(done\)') "exit=$($ra.Exit): $($ra.Text)"
    $ra = Invoke-KbAck @('ack', '-Guard', 'kb-blocked', '-Task', 'T9999')
    Check 'R8 ACK REFUSED for an id that does not exist' `
        ($ra.Exit -eq 2 -and $ra.Text -match 'ACK REFUSED: no task T9999') "exit=$($ra.Exit): $($ra.Text)"
    $ra = Invoke-KbAck @('ack', '-Task', 'T9002')
    Check 'R9 ACK REFUSED without a guard: an ack never covers the whole table' `
        ($ra.Exit -eq 2 -and $ra.Text -match 'ACK REFUSED: name the one guard') "exit=$($ra.Exit): $($ra.Text)"
    Set-KbTaskId 'T9003' 'in-progress'
    $ra = Invoke-KbAck @('ack', '-Guard', 'kb-blocked', '-Task', 'T9003')
    Invoke-KbAck @('update', '-Guard', 'kb-plain', '-IgnoreRunState') | Out-Null
    $ra = Invoke-KbAck @('ack', '-Guard', 'kb-plain', '-Task', 'T9003')
    Check 'R10 ACK REFUSED for a guard that is not due (nothing to excuse)' `
        ($ra.Exit -eq 3 -and $ra.Text -match 'ACK REFUSED: kb-plain is current, not due') "exit=$($ra.Exit): $($ra.Text)"

    # A green run clears the ack along with writing the stamp.
    $kbBlockedAck = Join-Path $KbFixture 'docs\design\windows-parity-guard-acks\kb-blocked.json'
    $hadAck = Test-Path -LiteralPath $kbBlockedAck
    $ru = Invoke-KbAck @('update', '-Guard', 'kb-blocked', '-IgnoreRunState')
    Check 'R11 a green run (update) deletes the guard''s ack and says ACK CLEARED' `
        ($hadAck -and $ru.Text -match 'ACK CLEARED kb-blocked' -and -not (Test-Path -LiteralPath $kbBlockedAck)) "had=${hadAck}: $($ru.Text)"
    # A CODE edit, not a comment one: since T1521 a comment-only edit to a
    # named .ps1 leaves the guard current, and this arm needs it due.
    Set-KbFile 'scripts\plain-one.ps1' "Write-Output 'fixture v2'`n"
    Invoke-KbAck @('ack', '-Guard', 'kb-plain', '-Task', 'T9003') | Out-Null
    $ru = Invoke-KbAck @('unack', '-Guard', 'kb-plain')
    $rc = Invoke-KbDue 'kb-plain'
    Check 'R12 unack removes the ack by hand and the guard is plainly due again' `
        ($ru.Text -match 'UNACKED kb-plain' -and $rc.Exit -eq 1 -and $rc.Text -match 'GUARD DUE kb-plain' -and
         $rc.Text -cnotmatch 'ACK') "exit=$($rc.Exit): $($ru.Text) / $($rc.Text)"

    # The teeth, where the turn meets them: the real parity-tasks.ps1 validate
    # and its guard-ack verb, against the go-loop-shaped fixture.
    $FixTasks = Join-Path $Fixture 'docs\design\windows-parity-tasks'
    New-Item -ItemType Directory -Force -Path $FixTasks | Out-Null
    function Set-FixTask([string]$status) {
        Set-FixtureFile 'docs\design\windows-parity-tasks\T9101.md' (
            "---`nid: T9101`ntitle: `"Fixture owner of the go-loop red`"`nstatus: `"$status`"`n---`n`n# T9101`n`n## Progress log`n`n- claimed`n")
    }
    function Invoke-GuardAck([string]$TaskId, [string]$GuardName) {
        $old = $env:GHOZTTY_GUARD_DUE_REPO
        $env:GHOZTTY_GUARD_DUE_REPO = $Fixture
        try {
            $out = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $Tasks guard-ack $TaskId -Guard $GuardName 2>&1
            return [pscustomobject]@{ Exit = $LASTEXITCODE; Text = (@($out) -join "`n") }
        } finally {
            if ($null -eq $old) { Remove-Item Env:\GHOZTTY_GUARD_DUE_REPO -ErrorAction SilentlyContinue }
            else { $env:GHOZTTY_GUARD_DUE_REPO = $old }
        }
    }
    Set-FixTask 'todo'
    Invoke-Due update | Out-Null
    Set-FixtureFile 'scripts\go-loop-lock.ps1' "# fake lock R - red for a filed defect`n"
    # Every row the edit made due is handed to the fixture task, so the gate's
    # verdict below is about acks alone, whatever the live table looks like.
    $dueRows = @()
    try {
        $dueRows = @((Invoke-Due check -Json).Lines | Where-Object { $_ -is [string] } | Out-String | ConvertFrom-Json |
            ForEach-Object { $_ } | Where-Object { $_.Kind -eq 'due' -and -not $_.Advisory } | ForEach-Object { $_.Name })
    } catch { $dueRows = @() }
    $acked = 0
    foreach ($n in $dueRows) { if ((Invoke-GuardAck 'T9101' $n).Exit -eq 0) { $acked++ } }
    $rg = Invoke-GuardAck 'T9101' 'go-loop'
    $taskText = [System.IO.File]::ReadAllText((Join-Path $FixTasks 'T9101.md'))
    Check 'R13 guard-ack acks through guard-due and journals the receipt into the task' `
        ($dueRows -contains 'go-loop' -and $acked -eq $dueRows.Count -and $rg.Exit -eq 0 -and
         $taskText -match "owns the red of acceptance guard 'go-loop' \(guard-ack\)") "due=$($dueRows -join ','); acked=$acked; $($rg.Text)"
    $r = Invoke-Validate -GuardRepo $Fixture
    Check 'R14 validate passes the guard gate with go-loop still red, reporting it GUARD ACKED' `
        ($r.Text -match 'GUARD ACKED \(T9101\) go-loop' -and $r.Text -notmatch 'unrun harness is a problem here') $r.Text
    Invoke-Due unack -Guard 'go-loop' | Out-Null
    $r = Invoke-Validate -GuardRepo $Fixture
    Check 'R15 an unacked guard still FAILS validate while the other acks hold (no blanket excuse)' `
        ($r.Exit -ne 0 -and $r.Text -match 'GUARD DUE go-loop' -and $r.Text -match 'unrun harness is a problem here' -and
         ($dueRows.Count -lt 2 -or $r.Text -match 'GUARD ACKED \(T9101\)')) $r.Text
    Invoke-GuardAck 'T9101' 'go-loop' | Out-Null
    Set-FixTask 'done'
    $r = Invoke-Validate -GuardRepo $Fixture
    Check 'R16 closing the owning task FAILS validate again, ACK EXPIRED naming the closed task' `
        ($r.Exit -ne 0 -and $r.Text -match 'ACK EXPIRED: this guard was acked to T9101, which is done' -and
         $r.Text -match 'unrun harness is a problem here') $r.Text
    $rg = Invoke-GuardAck 'T9101' 'go-loop'
    Check 'R17 guard-ack relays ACK REFUSED for a closed task and exits nonzero' `
        ($rg.Exit -ne 0 -and $rg.Text -match 'ACK REFUSED: T9101 is closed') "exit=$($rg.Exit): $($rg.Text)"
    $r = Invoke-Validate -GuardRepo $Fixture -NoGuardDue
    Check 'R18 the -NoGuardDue hatch points at guard-ack as the narrower tool' `
        ($r.Text -match 'GUARD DUE CHECK SKIPPED' -and $r.Text -match 'narrower tool.*guard-ack <Tid> -Guard <name>') $r.Text

    # --- SC. a row may declare what its harness reaches (T2790) -------------
    # A covered file is due on ANY byte moving, so a one-constant flip in a file
    # 45 rows list makes 45 harnesses due whether or not they run that code. A
    # row may now name, per covered file, the declarations its harness reaches
    # (`Scope`); an edit outside all of them is excused and NAMED on the
    # CURRENT line. Driven through a spliced copy of the real script, like L
    # and M, so the shipped code path is the one measured.
    Write-Host "`n-- SC. a declared scope narrows what can make a row due (T2790) --"
    $ScFixture = Join-Path $env:TEMP ("ghoztty-guard-sc-" + [guid]::NewGuid().ToString('N').Substring(0, 8))
    foreach ($d in 'src', 'scripts', 'test\win32') {
        New-Item -ItemType Directory -Force -Path (Join-Path $ScFixture $d) | Out-Null
    }
    function Set-ScFile([string]$rel, [string]$text) {
        [System.IO.File]::WriteAllText((Join-Path $ScFixture $rel), ($text -replace "`r`n", "`n"),
            (New-Object System.Text.UTF8Encoding($false)))
    }
    # `reached` holds the lexer's traps: a `}` inside a string and inside a char
    # literal, a `//` comment carrying a brace, and a multiline `\\` string line.
    # An edit AFTER them must still count as inside the function.
    $scZig = @(
        "const std = @import(`"std`");",
        "pub const KNOB: u32 = 4;",
        "pub fn reached(a: u32) u32 {",
        "    const s = `"} not the end`";",
        "    const c = '}';",
        "    // a comment with a } brace",
        "    const m =",
        "        \\ multiline } line",
        "    ;",
        "    _ = s; _ = c; _ = m;",
        "    return a + KNOB;",
        "}",
        "fn unrelated() u32 {",
        "    return 1;",
        "}",
        ""
    ) -join "`n"
    $scPs = @(
        "function Use-It { param(`$x) return `$x + 1 }",
        "function Other { return 'other' }",
        ""
    ) -join "`n"
    Set-ScFile 'src\big.zig' $scZig
    Set-ScFile 'scripts\lib.ps1' $scPs
    Set-ScFile 'src\plain.zig' "pub fn plain() void {}`n"
    function Set-ScTable([string[]]$bigNames = @('reached', 'KNOB')) {
        $names = ($bigNames | ForEach-Object { "'" + $_ + "'" }) -join ', '
        $table = @"
`$GuardTable = @(
    [pscustomobject]@{
        Name   = 'fixture-row'
        Script = 'test\win32\fixture-row.ps1'
        Stamp  = 'test\win32\fixture-row.stamp.json'
        Covers = @(
            'src\big.zig',
            'src\plain.zig',
            'scripts\lib.ps1'
        )
        Scope  = @{
            'src\big.zig'     = @($names)
            'scripts\lib.ps1' = @('Use-It')
        }
    }
)

"@
        $text = $realDue.Substring(0, $tabStart) + $table + $realDue.Substring($tabEnd)
        [System.IO.File]::WriteAllText((Join-Path $ScFixture 'scripts\guard-due.ps1'), $text,
            (New-Object System.Text.UTF8Encoding($false)))
    }
    function Invoke-ScDue([string]$Action = 'check') {
        $a = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File',
            (Join-Path $ScFixture 'scripts\guard-due.ps1'), $Action, '-Repo', $ScFixture)
        if ($Action -eq 'update') { $a += '-IgnoreRunState' }
        $out = & powershell.exe @a 2>&1
        return [pscustomobject]@{ Exit = $LASTEXITCODE; Text = (@($out) -join "`n") }
    }
    $scStamp = Join-Path $ScFixture 'test\win32\fixture-row.stamp.json'
    function Test-ScEdit([string]$name, [string]$rel, [string]$text, [string]$expect, [string]$restore) {
        Set-ScFile $rel $text
        $rr = Invoke-ScDue
        Set-ScFile $rel $restore
        $relFwd = $rel.Replace('\', '/')
        $ok = if ($expect -eq 'current') {
            $rr.Exit -eq 0 -and $rr.Text -match 'GUARD CURRENT fixture-row' -and
                $rr.Text -match ('outside scope\s+' + [regex]::Escape($relFwd))
        } else {
            $rr.Exit -eq 1 -and $rr.Text -match 'GUARD DUE fixture-row' -and
                $rr.Text -match ('changed\s+' + [regex]::Escape($relFwd))
        }
        Check $name $ok "exit=$($rr.Exit): $($rr.Text)"
    }

    Set-ScTable
    $r = Invoke-ScDue update
    $scJ = $null
    try { $scJ = ([System.IO.File]::ReadAllText($scStamp) | ConvertFrom-Json) } catch { }
    Check 'SC1 a scoped row stamps a scope hash for each scoped file, and none for the unscoped one' `
        ($r.Text -match 'STAMPED fixture-row' -and $null -ne $scJ -and $null -ne $scJ.scope -and
         ([string]$scJ.scope.'src/big.zig') -match '^scope1:[0-9a-f]{64}$' -and
         ([string]$scJ.scope.'scripts/lib.ps1') -match '^scope1:' -and
         $null -eq $scJ.scope.PSObject.Properties['src/plain.zig']) "$($r.Text) :: $(if ($scJ) { $scJ | ConvertTo-Json -Depth 4 })"
    $r = Invoke-ScDue
    Check 'SC2 a fresh scoped stamp is CURRENT with no table fault and no excuse line' `
        ($r.Exit -eq 0 -and $r.Text -match 'GUARD CURRENT fixture-row' -and $r.Text -notmatch 'outside scope' -and
         $r.Text -notmatch 'GUARD TABLE FAULT') "exit=$($r.Exit): $($r.Text)"

    Test-ScEdit 'SC3 an edit inside a function the scope does not name leaves it CURRENT, and names the file' `
        'src\big.zig' ($scZig.Replace('return 1;', 'return 2;')) 'current' $scZig
    Test-ScEdit 'SC4 a new declaration added outside the scope leaves it CURRENT' `
        'src\big.zig' ($scZig + "fn added() void {}`n") 'current' $scZig
    Test-ScEdit 'SC5 NEGATIVE CONTROL: the scoped knob changing makes it DUE' `
        'src\big.zig' ($scZig.Replace('KNOB: u32 = 4', 'KNOB: u32 = 5')) 'due' $scZig
    Test-ScEdit 'SC6 an edit in the scoped function''s body makes it DUE' `
        'src\big.zig' ($scZig.Replace('return a + KNOB;', 'return a * KNOB;')) 'due' $scZig
    Test-ScEdit 'SC7 braces in a string, a char literal, a comment and a \\ line do not end the function early' `
        'src\big.zig' ($scZig.Replace('_ = s; _ = c; _ = m;', '_ = s; _ = c; _ = m; _ = a;')) 'due' $scZig
    Test-ScEdit 'SC8 a comment edit inside the scoped function leaves it CURRENT' `
        'src\big.zig' ($scZig.Replace('// a comment with a } brace', '// a reworded comment')) 'current' $scZig
    Test-ScEdit 'SC9 PowerShell: an edit to a function outside the scope leaves it CURRENT' `
        'scripts\lib.ps1' ($scPs.Replace("'other'", "'changed'")) 'current' $scPs
    Test-ScEdit 'SC10 PowerShell: an edit to the scoped function makes it DUE' `
        'scripts\lib.ps1' ($scPs.Replace('$x + 1', '$x + 2')) 'due' $scPs
    Test-ScEdit 'SC11 a covered file the scope does not name stays byte-exact: any edit is DUE (as before T2790)' `
        'src\plain.zig' "pub fn plain() void {} // only a comment`n" 'due' "pub fn plain() void {}`n"

    # Widening the scope over an edit its old scope excused: the names are part
    # of the hash, so the stamp no longer explains the bytes.
    Set-ScTable @('reached', 'KNOB', 'unrelated')
    Set-ScFile 'src\big.zig' ($scZig.Replace('return 1;', 'return 2;'))
    $r = Invoke-ScDue
    Set-ScFile 'src\big.zig' $scZig
    Set-ScTable
    Check 'SC12 widening the scope to cover an edit the old one excused makes it DUE' `
        ($r.Exit -eq 1 -and $r.Text -match 'changed\s+src/big\.zig') "exit=$($r.Exit): $($r.Text)"

    # A stamp from before T2790 carries no scope map: byte-exact, and its next
    # green run adds the map.
    $legacy = [ordered]@{}
    foreach ($p in $scJ.PSObject.Properties) { if ($p.Name -ne 'scope') { $legacy[$p.Name] = $p.Value } }
    [System.IO.File]::WriteAllText($scStamp, ($legacy | ConvertTo-Json -Depth 5), (New-Object System.Text.UTF8Encoding($false)))
    Test-ScEdit 'SC13 a stamp with no scope map still reads an out-of-scope edit as DUE' `
        'src\big.zig' ($scZig.Replace('return 1;', 'return 2;')) 'due' $scZig
    $r = Invoke-ScDue update
    $scJ2 = $null
    try { $scJ2 = ([System.IO.File]::ReadAllText($scStamp) | ConvertFrom-Json) } catch { }
    Check 'SC14 and the next green run over unchanged files adds the scope map' `
        ($r.Text -match 'STAMPED fixture-row' -and $null -ne $scJ2 -and $null -ne $scJ2.scope) $r.Text

    # A declaration the file no longer has: a table fault (the scope stopped
    # narrowing), and the file falls back to bytes.
    Set-ScFile 'src\big.zig' ($scZig.Replace('pub fn reached(', 'pub fn renamed(').Replace('return 1;', 'return 2;'))
    $r = Invoke-ScDue
    Set-ScFile 'src\big.zig' $scZig
    Check 'SC15 a scoped declaration that vanished is a TABLE FAULT naming it, and FAILS the check' `
        ($r.Exit -ne 0 -and $r.Text -match "GUARD TABLE FAULT fixture-row: covers 'src/big\.zig' - its Scope names 'reached'") `
        "exit=$($r.Exit): $($r.Text)"
    Check 'SC16 and the file falls back to byte-exact: the edit outside the old scope is DUE' `
        ($r.Text -match 'GUARD DUE fixture-row' -and $r.Text -match 'changed\s+src/big\.zig') $r.Text

    Complete-TestBody  # T1039: the run reached the end of its body
}
finally {
    Remove-Item -LiteralPath $Fixture -Recurse -Force -ErrorAction SilentlyContinue
    if ($RelFixture) { Remove-Item -LiteralPath $RelFixture -Recurse -Force -ErrorAction SilentlyContinue }
    if ($ProvFixture) { Remove-Item -LiteralPath $ProvFixture -Recurse -Force -ErrorAction SilentlyContinue }
    if ($CiFixture) { Remove-Item -LiteralPath $CiFixture -Recurse -Force -ErrorAction SilentlyContinue }
    if ($TabFixture) { Remove-Item -LiteralPath $TabFixture -Recurse -Force -ErrorAction SilentlyContinue }
    if ($UpFixture) { Remove-Item -LiteralPath $UpFixture -Recurse -Force -ErrorAction SilentlyContinue }
    if ($KbFixture) { Remove-Item -LiteralPath $KbFixture -Recurse -Force -ErrorAction SilentlyContinue }
    if ($QFixture) { Remove-Item -LiteralPath $QFixture -Recurse -Force -ErrorAction SilentlyContinue }
    if ($ScFixture) { Remove-Item -LiteralPath $ScFixture -Recurse -Force -ErrorAction SilentlyContinue }
}

# --- stamp (T921) ----------------------------------------------------------
# The gate's own harness stamps like every other one: only a clean green run
# records scripts\guard-due.ps1 as proven, so an edit to the gate is DUE until
# this has been run over it.
if ($script:failures -eq 0) {
    & powershell -NoProfile -ExecutionPolicy Bypass -File $Due `
        update -Guard guard-due -Repo $Repo 2>&1 |
        ForEach-Object { Write-Host "  $($_.ToString())" }
}

Write-Host ''
Write-TestVerdict -Pass $script:passes -Fail $script:failures -MinPass 81
