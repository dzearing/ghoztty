# T4393 meta-check: no source file grows past its line ceiling, and the check
# that says so has teeth.
#
# Why: "no mega files" was a standing rule with nothing measuring it.
# src\apprt\win32\Window.zig was 7,884 lines on 2026-08-31 and 29,849 on
# 2026-12-16, with the tasks to split it filed and waiting at P2 the whole
# time. Each addition was reasonable; the sum was a file nobody can hold in
# their head. A rule loses to every feature unless something measures it at the
# one moment a line count changes - the commit.
#
# THE RULE (scripts\file-size-ratchet.ps1, budget in scripts\file-size-budget.tsv).
# For a tracked src/**.zig or macos/Sources/**.swift file:
#   - listed in the budget: it may not exceed its ceiling            (GREW)
#   - not listed: it may not exceed the limit, 1,500 lines           (OVERSIZED)
#   - a ceiling 200+ lines above its file, or naming a file that is
#     gone, must be tightened - which is what makes it a ratchet     (SLACK)
#
# Sections:
#
#   A  the ratchet bites, and only on real growth (a throwaway git repo)
#   B  tighten only ever lowers; adopt takes committed growth and refuses
#      working-tree growth; raise needs a reason
#   C  the live tree is clean and was really measured
#   D  the gate is wired: the pre-commit hook asks about staged files and
#      exempts a merge, and parity-tasks.ps1 validate relays the whole-tree answer
#
# Static scan, no app, no CLI - safe on the off-desktop harness.
#
#   powershell -NoProfile -File test\win32\file-size-ratchet.ps1
#   powershell -NoProfile -File test\win32\file-size-ratchet.ps1 -NegativeControl
#
# isolation: none - this script never runs a ghoztty verb; it reads files and
# runs the ratchet over a fixture repo under temp\.
param(
    [string]$Repo,
    [switch]$NegativeControl
)

$ErrorActionPreference = 'Stop'
if (-not $Repo) { $Repo = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent }

. (Join-Path $PSScriptRoot 'lib\TestScore.ps1')

$script:failures = 0
$script:passes = 0
function Assert($name, $cond, $detail = '') {
    if ($cond) { "  PASS $name"; $script:passes++ }
    else { "  FAIL $name $detail"; $script:failures++ }
}

$Ratchet = Join-Path $Repo 'scripts\file-size-ratchet.ps1'

# A separate process on purpose: what is under test is the exit code and text a
# caller sees. Fixture runs use a limit of 20 lines and a slack of 10 so the
# fixture files stay small enough to read in a failure message.
function Invoke-Ratchet([string]$FixtureRepo, [string[]]$More) {
    $argv = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $Ratchet) + $More +
        @('-Repo', $FixtureRepo, '-Limit', '20', '-Slack', '10')
    $out = & powershell @argv 2>&1 | ForEach-Object { $_.ToString() } | Out-String
    return [pscustomobject]@{ Code = $LASTEXITCODE; Text = $out }
}

function Write-Lines([string]$Path, [int]$Count) {
    $dir = Split-Path -Parent $Path
    if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
    $sb = New-Object System.Text.StringBuilder
    for ($i = 1; $i -le $Count; $i++) { [void]$sb.Append("line $i`n") }
    [System.IO.File]::WriteAllText($Path, $sb.ToString(), (New-Object System.Text.UTF8Encoding($false)))
}

function Invoke-FixtureGit([string]$FixtureRepo, [string[]]$GitArgs) {
    Push-Location $FixtureRepo
    try {
        # The fixture must not inherit this clone's hooks (it would run the
        # live pre-commit) or need an identity the box may not have.
        # 'Continue' for the call: under 5.1 a native command's stderr line
        # (git's CRLF notice) is an ErrorRecord, and 'Stop' would throw on it.
        $ErrorActionPreference = 'Continue'
        & git -c core.hooksPath=NUL -c core.autocrlf=false -c user.name=fixture -c user.email=fixture@example.invalid @GitArgs 2>&1 | Out-Null
    } finally { Pop-Location }
}

function Read-BudgetCeiling([string]$FixtureRepo, [string]$Rel) {
    $budget = Join-Path $FixtureRepo 'scripts\file-size-budget.tsv'
    if (-not (Test-Path -LiteralPath $budget)) { return $null }
    foreach ($line in [System.IO.File]::ReadAllLines($budget)) {
        $parts = $line.Split("`t")
        if ($parts.Count -ge 2 -and $parts[1] -eq $Rel) { return [int]$parts[0] }
    }
    return $null
}

$fixtureDir = Join-Path $Repo ("temp\file-size-ratchet-{0}" -f $PID)
$fx = Join-Path $fixtureDir 'repo'
New-Item -ItemType Directory -Force -Path (Join-Path $fx 'scripts') | Out-Null

try {
    # -----------------------------------------------------------------------
    "== A: the ratchet bites, and only on real growth"
    # -----------------------------------------------------------------------
    Invoke-FixtureGit $fx @('init', '-q')
    Write-Lines (Join-Path $fx 'src\small.zig') 10
    Write-Lines (Join-Path $fx 'src\god.zig') 95
    Write-Lines (Join-Path $fx 'macos\Sources\Big.swift') 55
    Write-Lines (Join-Path $fx 'docs\huge.md') 500
    Write-Lines (Join-Path $fx 'src\notes.txt') 500
    Invoke-FixtureGit $fx @('add', '-A')
    Invoke-FixtureGit $fx @('commit', '-q', '-m', 'fixture base')

    $r = Invoke-Ratchet $fx @('init')
    Assert 'A1 init writes a budget' ($r.Code -eq 0 -and (Test-Path -LiteralPath (Join-Path $fx 'scripts\file-size-budget.tsv'))) $r.Text
    Assert 'A2 an oversized file gets a ceiling rounded up to the next 100' ((Read-BudgetCeiling $fx 'src/god.zig') -eq 100)
    Assert 'A3 a swift file under macos/Sources is in scope' ((Read-BudgetCeiling $fx 'macos/Sources/Big.swift') -eq 100)
    Assert 'A4 a file under the limit is not listed' ($null -eq (Read-BudgetCeiling $fx 'src/small.zig'))
    Assert 'A5 a huge file outside the scope is not listed' `
        ($null -eq (Read-BudgetCeiling $fx 'docs/huge.md') -and $null -eq (Read-BudgetCeiling $fx 'src/notes.txt'))
    $r = Invoke-Ratchet $fx @('init')
    Assert 'A6 init refuses to overwrite a budget' ($r.Code -eq 2) "(exit $($r.Code))"

    # Big.swift is 55 lines under a ceiling of 100: 45 of slack against a
    # fixture slack of 10. The baseline rounds to 100 whatever the limit, so
    # this fixture starts with a SLACK finding - tighten is section B's job.
    $r = Invoke-Ratchet $fx @('check')
    Assert 'A7 a ceiling far above its file is SLACK' ($r.Code -eq 1 -and $r.Text -match 'SLACK\s+macos/Sources/Big\.swift') $r.Text
    Assert 'A8 the SLACK remedy names tighten' ($r.Text -match 'file-size-ratchet\.ps1 tighten')
    Assert 'A9 a file within its ceiling is not a finding' ($r.Text -notmatch 'src/god\.zig')
    Assert 'A10 the report leads with OVERSIZED SOURCE FILE' ($r.Text -match 'OVERSIZED SOURCE FILE')

    # Grow the listed file past its ceiling.
    Write-Lines (Join-Path $fx 'src\god.zig') 101
    $r = Invoke-Ratchet $fx @('check')
    Assert 'A11 a listed file one line past its ceiling is GREW' ($r.Code -eq 1 -and $r.Text -match 'GREW\s+src/god\.zig: 101 lines, ceiling 100 \(\+1\)') $r.Text
    Write-Lines (Join-Path $fx 'src\god.zig') 100
    $r = Invoke-Ratchet $fx @('check')
    Assert 'A12 exactly at the ceiling is allowed' ($r.Text -notmatch 'src/god\.zig') $r.Text
    Write-Lines (Join-Path $fx 'src\god.zig') 95

    # A new file born over the limit.
    Write-Lines (Join-Path $fx 'src\fresh.zig') 21
    Invoke-FixtureGit $fx @('add', 'src/fresh.zig')
    $r = Invoke-Ratchet $fx @('check')
    Assert 'A13 an unlisted file one line over the limit is OVERSIZED' ($r.Code -eq 1 -and $r.Text -match 'OVERSIZED\s+src/fresh\.zig: 21 lines, limit 20') $r.Text
    Assert 'A14 the remedy says to move code out, not to raise' ($r.Text -match 'new or smaller file')

    # -Staged looks at staged files and nothing else: fresh.zig is staged,
    # Big.swift's slack is not.
    $r = Invoke-Ratchet $fx @('check', '-Staged')
    Assert 'A15 -Staged reports the staged offender' ($r.Code -eq 1 -and $r.Text -match 'src/fresh\.zig') $r.Text
    Assert 'A16 -Staged ignores findings in files that are not staged' ($r.Text -notmatch 'Big\.swift') $r.Text
    Write-Lines (Join-Path $fx 'src\fresh.zig') 20
    Invoke-FixtureGit $fx @('add', 'src/fresh.zig')
    $r = Invoke-Ratchet $fx @('check', '-Staged')
    Assert 'A17 a staged file at the limit is clean' ($r.Code -eq 0) $r.Text
    Invoke-FixtureGit $fx @('commit', '-q', '-m', 'fresh')

    # -----------------------------------------------------------------------
    ""
    "== B: tighten only lowers; adopt takes history, not work in progress"
    # -----------------------------------------------------------------------
    # god.zig shrinks to 50 (a split landed); Big.swift goes back under the limit.
    Write-Lines (Join-Path $fx 'src\god.zig') 150
    Write-Lines (Join-Path $fx 'macos\Sources\Big.swift') 12
    $r = Invoke-Ratchet $fx @('tighten')
    Assert 'B1 tighten never raises a ceiling to cover growth' ((Read-BudgetCeiling $fx 'src/god.zig') -eq 100) $r.Text
    Assert 'B2 tighten drops a file that is back under the limit' ($null -eq (Read-BudgetCeiling $fx 'macos/Sources/Big.swift')) $r.Text
    $r = Invoke-Ratchet $fx @('check')
    Assert 'B3 ...so the growth is still a finding afterwards' ($r.Code -eq 1 -and $r.Text -match 'GREW\s+src/god\.zig') $r.Text

    # adopt: the growth is only in the working tree, so it must be refused.
    $r = Invoke-Ratchet $fx @('adopt', '-Reason', 'fixture')
    Assert 'B4 adopt refuses growth that is not at HEAD' ($r.Text -match 'refused\s+src/god\.zig' -and (Read-BudgetCeiling $fx 'src/god.zig') -eq 100) $r.Text
    $r = Invoke-Ratchet $fx @('adopt')
    Assert 'B5 adopt needs a reason' ($r.Code -eq 2) "(exit $($r.Code))"
    # Now it IS history (as a merge would leave it): adopt records it.
    Invoke-FixtureGit $fx @('add', '-A')
    Invoke-FixtureGit $fx @('commit', '-q', '-m', 'arrived by merge')
    $r = Invoke-Ratchet $fx @('adopt', '-Reason', 'fixture intake')
    Assert 'B6 adopt records committed growth as the new ceiling' ((Read-BudgetCeiling $fx 'src/god.zig') -eq 200) $r.Text
    $budgetText = [System.IO.File]::ReadAllText((Join-Path $fx 'scripts\file-size-budget.tsv'))
    Assert 'B7 ...with the reason written into the budget' ($budgetText -match 'adopted \d{4}-\d\d-\d\d: fixture intake')
    Assert 'B8 the budget is written without a BOM or CRs' `
        ($budgetText[0] -eq '#' -and $budgetText.IndexOf([char]13) -lt 0 -and [System.IO.File]::ReadAllBytes((Join-Path $fx 'scripts\file-size-budget.tsv'))[0] -eq 35)

    # The split lands: the ceiling comes down with it. (95, not something
    # smaller: ceilings round to the next 100 whatever the limit, so with the
    # fixture's slack of 10 only a file within 10 of a round hundred can be
    # clean. The shipped slack of 200 is wider than the rounding, so a
    # tightened file is always clean there.)
    Write-Lines (Join-Path $fx 'src\god.zig') 95
    $r = Invoke-Ratchet $fx @('check')
    Assert 'B9 a shrunken file is SLACK until the budget is tightened' ($r.Code -eq 1 -and $r.Text -match 'SLACK\s+src/god\.zig') $r.Text
    $r = Invoke-Ratchet $fx @('tighten')
    Assert 'B10 tighten lowers the ceiling to the next 100' ((Read-BudgetCeiling $fx 'src/god.zig') -eq 100) $r.Text
    $r = Invoke-Ratchet $fx @('check')
    Assert 'B11 ...and the tree is clean' ($r.Code -eq 0 -and $r.Text -match 'CLEAN') $r.Text

    # A listed file that is deleted.
    Invoke-FixtureGit $fx @('rm', '-q', '-f', 'src/god.zig')
    $r = Invoke-Ratchet $fx @('check')
    Assert 'B12 a budget entry for a file that is gone is SLACK' ($r.Code -eq 1 -and $r.Text -match 'no longer in the tree') $r.Text
    $r = Invoke-Ratchet $fx @('tighten')
    Assert 'B13 tighten drops it' ($null -eq (Read-BudgetCeiling $fx 'src/god.zig')) $r.Text

    # raise: the hatch announces itself and cannot be taken silently.
    $r = Invoke-Ratchet $fx @('raise', '-Path', 'src/fresh.zig', '-To', '300')
    Assert 'B14 raise without a reason is refused' ($r.Code -eq 2 -and $null -eq (Read-BudgetCeiling $fx 'src/fresh.zig')) "(exit $($r.Code))"
    $r = Invoke-Ratchet $fx @('raise', '-Path', 'docs/huge.md', '-To', '900', '-Reason', 'x')
    Assert 'B15 raise refuses a path outside the scope' ($r.Code -eq 2) "(exit $($r.Code))"

    # -----------------------------------------------------------------------
    ""
    "== C: the live tree is clean"
    # -----------------------------------------------------------------------
    $live = & powershell -NoProfile -ExecutionPolicy Bypass -File $Ratchet check -Repo $Repo 2>&1 |
        ForEach-Object { $_.ToString() } | Out-String
    $liveCode = $LASTEXITCODE
    Assert 'C1 a whole-tree check exits 0' ($liveCode -eq 0) `
        ("(exit $liveCode) " + (($live -split "`r?`n" | Select-Object -First 8) -join ' / '))
    Assert 'C2 the check reports what it measured' ($live -match 'CLEAN: (\d+) file\(s\), (\d+) in the budget') $live
    if ($live -match 'CLEAN: (\d+) file\(s\), (\d+) in the budget') {
        # A check that enumerated a handful of files is a broken enumeration
        # reporting success.
        Assert 'C3 the check covered the source tree, not a corner' ([int]$Matches[1] -gt 1000) "($($Matches[1]) files)"
    }
    $liveBudget = [System.IO.File]::ReadAllText((Join-Path $Repo 'scripts\file-size-budget.tsv'))
    Assert 'C4 no live ceiling was raised by hand without saying why' `
        (@([regex]::Matches($liveBudget, '(?m)^\d+\t[^\t\n]+\traised \d{4}-\d\d-\d\d: \S')).Count -eq @([regex]::Matches($liveBudget, '(?m)\traised ')).Count)

    # -----------------------------------------------------------------------
    ""
    "== D: the gate is wired"
    # -----------------------------------------------------------------------
    $hook = [System.IO.File]::ReadAllText((Join-Path $Repo 'scripts\githooks\pre-commit'))
    Assert 'D1 the pre-commit hook runs the ratchet over staged files' ($hook -match 'file-size-ratchet\.ps1" check -Staged')
    Assert 'D2 ...refuses only on exit 1' ($hook -match '(?s)file-size-ratchet\.ps1.{0,200}"\$\?" -eq 1')
    Assert 'D3 ...and exempts a commit that concludes a merge' ($hook -match '(?s)file-size-ratchet\.ps1" \] && \[ ! -f "\$git_dir/MERGE_HEAD" \]')

    # validate, pointed at the fixture: red over a grown file, quiet once fixed.
    $fixtureTasks = Join-Path $fixtureDir 'tasks'
    New-Item -ItemType Directory -Force -Path $fixtureTasks | Out-Null
    $t = @(
        '---', 'id: T1', 'title: "Fixture"', 'order: null', 'deps: []', 'status: "todo"',
        'commits: []', 'seat: "win"', 'priority: "P2"', 'tags: ["infra"]', '---', '',
        '# T1 - Fixture', '', '## Summary', '', 'A fixture task.', ''
    )
    [System.IO.File]::WriteAllText((Join-Path $fixtureTasks 'T1.md'), ($t -join "`r`n"))
    # The fixture's own budget was written with the fixture limit; validate
    # runs the ratchet with the shipped limit, so plant a file past THAT.
    Write-Lines (Join-Path $fx 'src\validate_probe.zig') 1501
    Invoke-FixtureGit $fx @('add', '-A')

    function Invoke-Validate {
        $env:GHOZTTY_FILE_SIZE_REPO = $fx
        try {
            $o = & powershell -NoProfile -ExecutionPolicy Bypass `
                -File (Join-Path $Repo 'scripts\parity-tasks.ps1') validate -TaskDir $fixtureTasks 2>&1 |
                ForEach-Object { $_.ToString() } | Out-String
            return [pscustomobject]@{ Code = $LASTEXITCODE; Text = $o }
        } finally {
            Remove-Item Env:\GHOZTTY_FILE_SIZE_REPO -ErrorAction SilentlyContinue
        }
    }
    $v = Invoke-Validate
    Assert 'D4 validate reports OVERSIZED SOURCE FILE over a grown tree' ($v.Text -match 'OVERSIZED SOURCE FILE') $v.Text
    Assert 'D5 ...and scores it as a problem' ($v.Code -ne 0) "(exit $($v.Code))"
    Assert 'D6 ...naming the file' ($v.Text -match 'validate_probe\.zig')
    Write-Lines (Join-Path $fx 'src\validate_probe.zig') 1500
    $v = Invoke-Validate
    Assert 'D7 the same tree with the file at the limit is not reported' ($v.Text -notmatch 'OVERSIZED SOURCE FILE') $v.Text

    # -----------------------------------------------------------------------
    # Negative control: the check must be able to go RED against the REAL tree,
    # not only against the fixture. Run the live check with a copy of the
    # budget in which the largest file's ceiling is lowered by 1,000 lines and
    # assert - INVERTED - that it stays clean. A working ratchet fails that
    # assertion, so a healthy repo scores exactly 1 FAILURE here; a ratchet
    # whose enumeration quietly stopped measuring the tree would pass it. No
    # live file is touched: the altered budget lives under temp\.
    # -----------------------------------------------------------------------
    if ($NegativeControl) {
        ""
        "NEGATIVE CONTROL: asserting a file 1,000 lines over its ceiling is NOT found - a working ratchet MUST fail this"
        $probeBudget = Join-Path $fixtureDir 'probe-budget.tsv'
        $biggest = $null; $biggestCeiling = 0
        foreach ($line in [System.IO.File]::ReadAllLines((Join-Path $Repo 'scripts\file-size-budget.tsv'))) {
            $parts = $line.Split("`t")
            if ($parts.Count -ge 2 -and $parts[0] -match '^\d+$' -and [int]$parts[0] -gt $biggestCeiling) {
                $biggestCeiling = [int]$parts[0]; $biggest = $parts[1]
            }
        }
        $altered = $liveBudget.Replace(("{0}`t{1}" -f $biggestCeiling, $biggest), ("{0}`t{1}" -f ($biggestCeiling - 1000), $biggest))
        [System.IO.File]::WriteAllText($probeBudget, $altered, (New-Object System.Text.UTF8Encoding($false)))
        & powershell -NoProfile -ExecutionPolicy Bypass -File $Ratchet check -Repo $Repo -Budget $probeBudget -Quiet 2>&1 |
            ForEach-Object { $_.ToString() } | Out-Null
        $code = $LASTEXITCODE
        Assert 'N1 a file past its ceiling goes unreported (inverted)' ($code -eq 0) `
            "(exit $code over $biggest, and 1 is the healthy answer)"
    }
}
catch {
    # T1511: a throw is scored as a failure rather than unwinding to a green verdict.
    Assert 'the run finished its sections' $false "(threw: $($_.Exception.Message))"
    $_.ScriptStackTrace
}
finally {
    Remove-Item -Recurse -Force -LiteralPath $fixtureDir -ErrorAction SilentlyContinue
}

# A clean green run stamps the covered files (T783) so scripts\guard-due.ps1 can
# answer "has this check been run against the tree as it now stands?".
Complete-TestBody
if ($script:failures -eq 0 -and -not $NegativeControl) {
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $Repo 'scripts\guard-due.ps1') `
        update -Guard file-size-ratchet -Repo $Repo 2>&1 | ForEach-Object { "  $_" }
}

""
Write-TestVerdict -Pass $script:passes -Fail $script:failures
