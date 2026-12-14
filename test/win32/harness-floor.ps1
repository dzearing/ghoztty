# harness-floor acceptance (T725): the standing set of harness audits is
# well-formed, its pending ratchet has teeth, and the runner scores a run the
# way the ratchet says.
#
#   powershell -NoProfile -File test\win32\harness-floor.ps1
#   powershell -NoProfile -File test\win32\harness-floor.ps1 -NegativeControl
#
# Non-interactive, launches no Ghoztty and touches no user state: the subject is
# a script list and a scorer, so this reads source text, plants summary rows and
# runs ONE cheap audit end to end.
#
# isolation: none - a static audit plus one scored run; nothing here launches
# ghoztty or runs a CLI verb (T680 meta-check reads this marker).
#
# Why it exists. `scripts\harness-floor.ps1` is a gate, and a gate whose teeth
# have never been observed is indistinguishable from a gate that has none
# (T1133). The condition it exists to catch - a harness audit going red with
# nobody noticing - is exactly the condition that cannot be produced by waiting,
# so it is produced here: planted rows, a red one that is not excused, a red one
# that is, and an exception that has gone green.
param(
    [string]$Repo = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path,

    # Invert one assertion, to prove a green run here is evidence and not a
    # script that asserts nothing (T221's shape).
    [switch]$NegativeControl
)

$ErrorActionPreference = 'Continue'
. (Join-Path $PSScriptRoot 'lib\TestScore.ps1')
. (Join-Path $Repo 'scripts\lib\HarnessFloor.ps1')

$script:failures = 0
$script:passes = 0

function Assert($name, $cond, $detail = '') {
    if ($cond) { "  PASS $name"; $script:passes++ }
    else { "  FAIL $name$(if ($detail) { " -- $detail" })"; $script:failures++ }
}

function New-Row($name, $verdict) { return [pscustomobject]@{ Name = $name; Verdict = $verdict } }

$audits = @(Get-HarnessFloorAudits)
$pending = Get-HarnessFloorPending
$testRoot = Join-Path $Repo 'test\win32'
$work = Join-Path $env:TEMP ("harness-floor-acc-" + (Get-Date -Format 'yyyyMMddHHmmssfff'))
New-Item -ItemType Directory -Force -Path $work | Out-Null

try {
    # ========================================================================
    "== A: the floor set is well-formed"
    # ========================================================================

    Assert 'A1 the set is not empty' ($audits.Count -gt 0) "count=$($audits.Count)"

    $names = @($audits | ForEach-Object { [string]$_.Name })
    $dupes = @($names | Group-Object | Where-Object { $_.Count -gt 1 } | ForEach-Object { $_.Name })
    Assert 'A2 no audit is listed twice' ($dupes.Count -eq 0) ($dupes -join ', ')

    $absent = @($names | Where-Object { -not (Test-Path (Join-Path $testRoot $_)) })
    Assert 'A3 every audit in the set exists on disk' ($absent.Count -eq 0) ($absent -join ', ')

    $whyless = @($audits | Where-Object { -not $_.Why } | ForEach-Object { $_.Name })
    Assert 'A4 every audit says why it is in the floor' ($whyless.Count -eq 0) ($whyless -join ', ')

    # The deliberate exclusion, asserted so it cannot drift back in by accident.
    # `test-filter-guard.ps1` guards a real harness trap (T631) and belongs to
    # the same family, but its subject is `zig build` itself: it runs the real
    # test step, which on a cold cache is minutes of compiling and is the zig
    # lanes' job. A source-sweep set that quietly grows a compiler is no longer
    # a fifteen-minute lane, which is the property that lets this be run at all.
    Assert 'A5 the set excludes the audit that drives a real zig build' (
        $names -notcontains 'test-filter-guard.ps1') ''

    $strayPending = @(@($pending.Keys) | Where-Object { $names -notcontains $_ })
    Assert 'A6 every pending exception names an audit in the set' ($strayPending.Count -eq 0) ($strayPending -join ', ')

    $unlinked = @(@($pending.Keys) | Where-Object { $pending[$_] -notmatch '^T\d+$' })
    Assert 'A7 every pending exception names the task that converts it' ($unlinked.Count -eq 0) ($unlinked -join ', ')

    $taskDir = Join-Path $Repo 'docs\design\windows-parity-tasks'
    $deadTask = @(@($pending.Values) | Sort-Object -Unique | Where-Object {
            -not (Test-Path (Join-Path $taskDir "$_.md")) })
    Assert 'A8 those tasks are filed' ($deadTask.Count -eq 0) ($deadTask -join ', ')

    # T1572: the membership rule - a member launches nothing and builds nothing -
    # checked on every row rather than only on A5's one case. caller-anchor.ps1
    # (two GUI windows) got into the set because nothing read the rule, and
    # persistence-flag.ps1's live section made the lane the box's colour.
    $launchers = @()
    foreach ($n in $names) {
        $p = Join-Path $testRoot $n
        if (-not (Test-Path -LiteralPath $p)) { continue }
        $h = @(Get-HarnessFloorLaunch ([System.IO.File]::ReadAllText($p)))
        if ($h.Count -gt 0) { $launchers += "$n ($($h[0]))" }
    }
    Assert 'A9 no member of the set launches the app or runs zig build' ($launchers.Count -eq 0) ($launchers -join '; ')

    # A9's teeth: planted rows, one per shape the check reads, plus the shapes
    # it must leave alone. Text is assembled so this file's own source carries
    # no launch the check (or launch-preflight-audit) would read as real.
    $sod = 'Start-' + 'OnTestDesktop'
    $plant = @{
        'gui.ps1'      = "`$exe = Join-Path `$repo 'zig-out\bin\ghoztty.exe'`r`n`$app = $sod -Exe `$exe -Arguments @('--session-persistence=false')"
        'param.ps1'    = "param([string]`$Exe = 'D:\x\zig-out\bin\ghoztty.exe')`r`n`$p = Start-Process -FilePath cmd.exe -ArgumentList `"/c `"`"`$Exe`"`" +list`" -PassThru"
        'callop.ps1'   = "`$exe = Join-Path `$repo 'zig-out\bin\ghoztty.exe'`r`n& `$exe +list --json"
        'zig.ps1'      = "zig build test -Dapp-runtime=none"
        'shell.ps1'    = "`$cmd = `"cd /d `"`"`$Repo`"`" && zig build `$argLine`"`r`ncmd /c `$cmd"
        'fake.ps1'     = "`$fakeExe = Join-Path `$env:TEMP 'ghoztty.exe'`r`nStart-Process -FilePath `$fakeExe -ArgumentList '/c','exit' -PassThru"
        'prose.ps1'    = "# $sod -Exe zig-out\bin\ghoztty.exe, then zig build`r`n`$msg = `"zig build test exited 1`"`r`n`$fix = @'`r`n$sod -Exe 'zig-out\bin\ghoztty.exe'`r`n'@"
    }
    $found = @{}
    foreach ($k in $plant.Keys) { $found[$k] = @(Get-HarnessFloorLaunch $plant[$k]).Count }
    Assert 'A9a a planted GUI launch of the repo build is caught' ($found['gui.ps1'] -ge 1) "hits=$($found['gui.ps1'])"
    Assert 'A9b a CLI call through a wrapper on a param()-bound build is caught' ($found['param.ps1'] -ge 1) "hits=$($found['param.ps1'])"
    Assert 'A9c the call operator on the repo build is caught' ($found['callop.ps1'] -ge 1) "hits=$($found['callop.ps1'])"
    Assert 'A9d a bare zig build is caught' ($found['zig.ps1'] -ge 1) "hits=$($found['zig.ps1'])"
    Assert 'A9e a zig build inside a shell command line is caught' ($found['shell.ps1'] -ge 1) "hits=$($found['shell.ps1'])"
    Assert 'A9f a fake ghoztty.exe outside zig-out is not the app' ($found['fake.ps1'] -eq 0) "hits=$($found['fake.ps1'])"
    Assert 'A9g prose, a message and a here-string fixture are not launches' ($found['prose.ps1'] -eq 0) "hits=$($found['prose.ps1'])"
    # And end to end through the rule A9 states: a set with a planted GUI row is red.
    $plantedSet = @($names) + 'gui.ps1'
    $plantedRed = @($plantedSet | Where-Object {
            $t = if ($plant.ContainsKey($_)) { $plant[$_] } else { [System.IO.File]::ReadAllText((Join-Path $testRoot $_)) }
            @(Get-HarnessFloorLaunch $t).Count -gt 0 })
    Assert 'A9h a set that gains a GUI row fails the rule, naming only that row' (
        $plantedRed.Count -eq 1 -and $plantedRed[0] -eq 'gui.ps1') ($plantedRed -join ', ')
    Assert 'A9i the scripts that left the set are still caught by the rule' (
        @('caller-anchor.ps1', 'persistence-restore.ps1', 'test-filter-guard.ps1' | Where-Object {
                @(Get-HarnessFloorLaunch ([System.IO.File]::ReadAllText((Join-Path $testRoot $_)))).Count -eq 0 }).Count -eq 0) ''

    # ========================================================================
    ""
    "== B: the scorer, in both directions"
    # ========================================================================

    $twoAudits = @(
        [pscustomobject]@{ Name = 'alpha.ps1'; Why = 'a' }
        [pscustomobject]@{ Name = 'beta.ps1'; Why = 'b' }
    )
    $noPending = @{}
    $betaPending = @{ 'beta.ps1' = 'T725' }

    $green = Get-HarnessFloorVerdict -Audits $twoAudits -Pending $noPending `
        -Rows @((New-Row 'alpha.ps1' 'pass'), (New-Row 'beta.ps1' 'pass'))
    Assert 'B1 an all-green run is green' ($green.Ok) ''
    Assert 'B2 and counts both audits' ($green.Passed.Count -eq 2) "passed=$($green.Passed.Count)"

    $red = Get-HarnessFloorVerdict -Audits $twoAudits -Pending $noPending `
        -Rows @((New-Row 'alpha.ps1' 'pass'), (New-Row 'beta.ps1' 'fail'))
    Assert 'B3 an unexcused red fails the floor' (-not $red.Ok) ''
    Assert 'B4 and the red row is named' (@($red.Red | ForEach-Object { $_.Name }) -contains 'beta.ps1') ''

    $excused = Get-HarnessFloorVerdict -Audits $twoAudits -Pending $betaPending `
        -Rows @((New-Row 'alpha.ps1' 'pass'), (New-Row 'beta.ps1' 'fail'))
    Assert 'B5 a red that is a named exception does NOT fail the floor' ($excused.Ok) ''
    Assert 'B6 and it is reported as pending against its task' (
        @($excused.Excused | Where-Object { $_.Name -eq 'beta.ps1' -and $_.Task -eq 'T725' }).Count -eq 1) ''

    $stale = Get-HarnessFloorVerdict -Audits $twoAudits -Pending $betaPending `
        -Rows @((New-Row 'alpha.ps1' 'pass'), (New-Row 'beta.ps1' 'pass'))
    Assert 'B7 an exception that has gone green fails the floor as STALE' (-not $stale.Ok) ''
    Assert 'B8 and names the entry to drop' ($stale.Stale -contains 'beta.ps1') ''

    $missing = Get-HarnessFloorVerdict -Audits $twoAudits -Pending $noPending `
        -Rows @((New-Row 'alpha.ps1' 'pass'))
    Assert 'B9 an audit the run never produced a row for fails the floor' (-not $missing.Ok) ''
    Assert 'B10 and is reported as NOT RUN rather than counted green' ($missing.Missing -contains 'beta.ps1') ''

    $orphan = Get-HarnessFloorVerdict -Audits $twoAudits -Pending @{ 'gamma.ps1' = 'T725' } `
        -Rows @((New-Row 'alpha.ps1' 'pass'), (New-Row 'beta.ps1' 'pass'))
    Assert 'B11 an exception for an audit not in the set fails the floor' (-not $orphan.Ok) ''
    Assert 'B12 and is named as excusing nothing' ($orphan.Orphan -contains 'gamma.ps1') ''

    # A skip is the box saying it cannot answer, not the suite saying no (T1100).
    $skipped = Get-HarnessFloorVerdict -Audits $twoAudits -Pending $noPending `
        -Rows @((New-Row 'alpha.ps1' 'pass'), (New-Row 'beta.ps1' 'skip'))
    Assert 'B13 a skipped audit is not red' ($skipped.Ok) ''
    Assert 'B14 but it is reported, never silently counted as proof' ($skipped.Skipped -contains 'beta.ps1') ''

    $lines = @(Format-HarnessFloorVerdict -Verdict $green)
    Assert 'B15 a green verdict ends in ALL PASS' ($lines[-1] -match '^HARNESS FLOOR: ALL PASS \(2 audits\)$') $lines[-1]
    $redLines = @(Format-HarnessFloorVerdict -Verdict $red)
    Assert 'B16 a red verdict ends in a failure count' ($redLines[-1] -match '^HARNESS FLOOR: 1 FAILURE\(S\) of 2 audits$') $redLines[-1]
    $exLines = @(Format-HarnessFloorVerdict -Verdict $excused)
    Assert 'B17 a pending row is visible in the verdict, not hidden by the pass' (
        ($exLines -join "`n") -match 'PENDING\s+beta\.ps1 \(fail\) - tracked by T725') ''

    # T1734: a red row says WHY - its FAIL lines, how it did alone, and where
    # the transcript is - instead of the audit name alone.
    $whyDir = Join-Path $work 'why'
    New-Item -ItemType Directory -Force -Path $whyDir | Out-Null
    Set-Content -LiteralPath (Join-Path $whyDir 'beta.log') -Encoding UTF8 -Value @(
        '== B: something'
        '  PASS B0 fine'
        '  FAIL B1 the lane builds -- zig build test exited 1; failed test: ''x'''
        '1 FAILURE(S) (1 assertions passed)'
    )
    $whyRow = [pscustomobject]@{ Name = 'beta.ps1'; Verdict = 'fail'; Log = 'beta.log'; Alone = 'pass' }
    $why = Get-HarnessFloorVerdict -Audits $twoAudits -Pending $noPending -LogDir $whyDir `
        -Rows @((New-Row 'alpha.ps1' 'pass'), $whyRow)
    $whyRed = @($why.Red)[0]
    Assert 'B18 a red row carries its FAIL line' (
        @($whyRed.Fails).Count -eq 1 -and $whyRed.Fails[0] -match '^FAIL B1 the lane builds') ($whyRed.Fails -join ' | ')
    $whyText = (@(Format-HarnessFloorVerdict -Verdict $why) -join "`n")
    Assert 'B19 and the verdict prints it, the alone result and the log path' (
        $whyText -match 'FAIL B1 the lane builds' -and $whyText -match 'alone: pass' -and
        $whyText -match [regex]::Escape((Join-Path $whyDir 'beta.log'))) $whyText
    $noLog = Get-HarnessFloorVerdict -Audits $twoAudits -Pending $noPending -LogDir $whyDir `
        -Rows @((New-Row 'alpha.ps1' 'pass'), [pscustomobject]@{ Name = 'beta.ps1'; Verdict = 'fail'; Log = 'gone.log' })
    Assert 'B20 a red row whose log is gone is still red, with no detail rather than a throw' (
        -not $noLog.Ok -and @(@($noLog.Red)[0].Fails).Count -eq 0 -and -not @($noLog.Red)[0].LogPath) ''
    $refused = Get-HarnessFloorVerdict -Audits $twoAudits -Pending $noPending -LogDir $whyDir `
        -Rows @((New-Row 'alpha.ps1' 'pass'), [pscustomobject]@{
                Name = 'beta.ps1'; Verdict = 'fail'; Log = 'gone.log'; Line = 'refused: the build is stale' })
    Assert 'B21 a red row with no FAIL line falls back to its last line' (
        @(@($refused.Red)[0].Fails) -contains 'refused: the build is stale') ''

    # ========================================================================
    ""
    "== C: the runner on the wire"
    # ========================================================================

    $runner = Join-Path $Repo 'scripts\harness-floor.ps1'
    Assert 'C1 the runner exists' (Test-Path $runner) $runner

    $listOut = & powershell -NoProfile -ExecutionPolicy Bypass -File $runner -Repo $Repo -List 2>&1
    $listCode = $LASTEXITCODE
    $listText = ($listOut | Out-String)
    Assert 'C2 -List exits 0' ($listCode -eq 0) "exit=$listCode"
    Assert 'C3 -List names every audit in the set' (
        @($names | Where-Object { $listText -notmatch [regex]::Escape($_) }).Count -eq 0) ''
    Assert 'C4 -List marks the pending exceptions' (
        ($pending.Count -eq 0) -or ($listText -match '\[PENDING T\d+\]')) ''

    # The scoring path end to end, over a planted summary: a red row that is not
    # excused must come back as a nonzero exit from the RUNNER, not merely from
    # the scorer function above.
    $plantDir = Join-Path $work 'plant'
    New-Item -ItemType Directory -Force -Path $plantDir | Out-Null
    $plant = Join-Path $plantDir 'summary.json'
    $redRows = @($names | ForEach-Object { New-Row $_ 'pass' })
    $redRows[0].Verdict = 'fail'
    $firstName = $names[0]
    if ($pending.ContainsKey($firstName)) {
        # The first audit is an excused one, so plant the red on one that is not:
        # this section is about the UNEXCUSED path.
        $idx = 0
        for ($k = 0; $k -lt $names.Count; $k++) {
            if (-not $pending.ContainsKey($names[$k])) { $idx = $k; break }
        }
        $redRows[0].Verdict = 'pass'
        $redRows[$idx].Verdict = 'fail'
        $firstName = $names[$idx]
    }
    # A pending audit must be red in the plant too, or the scorer would call it
    # STALE and the section would be red for the wrong reason.
    foreach ($r in $redRows) { if ($pending.ContainsKey($r.Name)) { $r.Verdict = 'fail' } }
    # The red row's transcript, beside the summary as suite-run leaves it, so C6b
    # can prove the runner reads it from there (T1734).
    $plantedRed = @($redRows | Where-Object { $_.Name -eq $firstName })[0]
    $plantedRed | Add-Member -NotePropertyName Log -NotePropertyValue 'planted-red.log'
    Set-Content -LiteralPath (Join-Path $plantDir 'planted-red.log') -Encoding UTF8 `
        -Value @('  FAIL Z9 the planted assertion -- planted by harness-floor.ps1', '1 FAILURE(S)')
    ([pscustomobject]@{ schema = 'ghoztty-suite-run/1'; results = $redRows } | ConvertTo-Json -Depth 5) |
        Set-Content -LiteralPath $plant -Encoding UTF8

    $scoreOut = & powershell -NoProfile -ExecutionPolicy Bypass -File $runner -Repo $Repo -ScoreSummary $plant 2>&1
    $scoreCode = $LASTEXITCODE
    $scoreText = ($scoreOut | Out-String)
    Assert 'C5 the runner exits 1 on an unexcused red row' ($scoreCode -eq 1) "exit=$scoreCode"
    Assert 'C6 and names it' ($scoreText -match ("RED\s+" + [regex]::Escape($firstName))) ''
    Assert 'C6b and prints the failing assertion out of the transcript beside the summary' (
        $scoreText -match 'FAIL Z9 the planted assertion') ''

    $greenRows = @($names | ForEach-Object { New-Row $_ 'pass' })
    foreach ($r in $greenRows) { if ($pending.ContainsKey($r.Name)) { $r.Verdict = 'fail' } }
    $plant2 = Join-Path $plantDir 'summary-green.json'
    ([pscustomobject]@{ schema = 'ghoztty-suite-run/1'; results = $greenRows } | ConvertTo-Json -Depth 5) |
        Set-Content -LiteralPath $plant2 -Encoding UTF8
    $ok2 = & powershell -NoProfile -ExecutionPolicy Bypass -File $runner -Repo $Repo -ScoreSummary $plant2 2>&1
    $ok2Code = $LASTEXITCODE
    Assert 'C7 and exits 0 when every unexcused audit passed' ($ok2Code -eq 0) "exit=$ok2Code`n$($ok2 | Out-String)"

    $gone = Join-Path $plantDir 'nope.json'
    $null = & powershell -NoProfile -ExecutionPolicy Bypass -File $runner -Repo $Repo -ScoreSummary $gone 2>&1
    Assert 'C8 a run that left no summary is a failure, not a green floor' ($LASTEXITCODE -eq 1) "exit=$LASTEXITCODE"

    # ========================================================================
    ""
    "== D: one real audit, all the way through suite-run"
    # ========================================================================

    # The cheapest member measured (about two seconds), so the wiring from the
    # runner through suite-run and back into the scorer is proved on real rows
    # rather than planted ones - without paying the whole fifteen minutes.
    # A narrowed run measured part of the suite, so it must not tell guard-due
    # the whole of it is proven. Recorded before and compared after, because the
    # stamp is a committed file and a false stamp here would be invisible.
    $floorStamp = Join-Path $testRoot 'harness-floor.stamp.json'
    $stampBefore = if (Test-Path $floorStamp) { (Get-FileHash $floorStamp -Algorithm SHA256).Hash } else { '<absent>' }

    $realDir = Join-Path $work 'real'
    # A scratch record path: the box's own last-full.json could be a red full
    # run that this one-audit run would COMPLETE, and that writes the real stamp.
    $realOut = & powershell -NoProfile -ExecutionPolicy Bypass -File $runner `
        -Repo $Repo -Include 'printclient-audit.ps1' -OutDir $realDir `
        -RecordPath (Join-Path $work 'no-record.json') 2>&1
    $realCode = $LASTEXITCODE
    $realText = ($realOut | Out-String)
    Assert 'D1 a one-audit floor run exits 0' ($realCode -eq 0) "exit=$realCode`n$realText"
    Assert 'D2 and its verdict line counts exactly that audit' (
        $realText -match 'HARNESS FLOOR: ALL PASS \(1 audits') ''
    Assert 'D3 suite-run really ran it (a summary is on disk)' (
        Test-Path (Join-Path $realDir 'summary.json')) $realDir

    $stampAfter = if (Test-Path $floorStamp) { (Get-FileHash $floorStamp -Algorithm SHA256).Hash } else { '<absent>' }
    Assert 'D4 a narrowed run does NOT stamp the floor guard' ($stampAfter -eq $stampBefore) `
        "before=$stampBefore after=$stampAfter"

    $bad = & powershell -NoProfile -ExecutionPolicy Bypass -File $runner `
        -Repo $Repo -Include 'no-such-audit-*.ps1' 2>&1
    Assert 'D5 an -Include that matches nothing is a failure, not an empty pass' (
        $LASTEXITCODE -eq 1) "exit=$LASTEXITCODE`n$($bad | Out-String)"

    # ========================================================================
    ""
    "== E: the lane"
    # ========================================================================

    $lanePath = Join-Path $Repo 'scripts\floor-lane.ps1'
    $laneText = Get-Content -LiteralPath $lanePath -Raw

    # Ask the PARAMETER what it accepts, not the source text what it looks
    # like. This assertion used to pin the whole ValidateSet literal on one
    # line, so T846 adding the releasesafe lanes - and wrapping the list onto a
    # second line - scored it red over a lane that works perfectly well. A
    # summary that matches on spelling reports the wrong thing the moment the
    # spelling moves; the lesson is T1662's, and this is the same shape.
    $laneSet = @()
    try {
        $laneParam = (Get-Command -Name $lanePath -CommandType ExternalScript).Parameters['Lane']
        foreach ($attr in @($laneParam.Attributes)) {
            if ($attr -is [System.Management.Automation.ValidateSetAttribute]) {
                $laneSet = @($attr.ValidValues)
            }
        }
    }
    catch { $laneSet = @() }
    Assert 'E1 floor-lane accepts -Lane harness' ($laneSet -contains 'harness') `
        "-Lane accepts: $($laneSet -join ', ')"
    Assert 'E2 and runs the floor runner for it' ($laneText -match 'harness-floor\.ps1') ''
    # Deliberate, and asserted so it cannot drift by accident: the set is ~15
    # minutes of source scanning and guard-due is what makes it standing.
    Assert 'E3 -Lane all stays the four zig lanes' (
        $laneText -match "\`$lanes = if \(\`$Lane -eq 'all'\) \{ @\('lib', 'none', 'win32', 'agent'\) \}") ''

    # ========================================================================
    ""
    "== F: the entry point a script author reads (T732)"
    # ========================================================================

    # A floor is only half of what T732 asked for. The other half is that the
    # rules are WRITTEN DOWN somewhere a new script author finds them, instead
    # of being four paragraphs of CLAUDE.md prose plus twenty script headers -
    # the state in which they were learned one red run at a time. A README can
    # rot the day a row is added, so the set and the document are checked
    # against each other here rather than trusted to agree.
    $readme = Join-Path $testRoot 'README.md'
    Assert 'F1 test\win32 has a README' (Test-Path $readme) $readme

    $readmeText = if (Test-Path $readme) { Get-Content -LiteralPath $readme -Raw } else { '' }
    $undocumented = @($names | Where-Object { $readmeText -notmatch [regex]::Escape($_) })
    Assert 'F2 every audit in the floor set is documented there' ($undocumented.Count -eq 0) `
        ($undocumented -join ', ')

    Assert 'F3 and it names the one command that runs them' (
        $readmeText -match 'floor-lane\.ps1\s+-Lane\s+harness') ''
    Assert 'F4 and the guard row that makes the floor standing' (
        $readmeText -match 'harness-floor' -and $readmeText -match 'guard-due') ''
    # The membership criterion is the property that keeps the lane runnable at
    # all (section A5's exclusion is the same rule enforced on one case), so the
    # document has to state it or the next row will be a GUI script.
    Assert 'F5 and the criterion a new row has to meet' (
        $readmeText -match 'static sweep') ''

    # ========================================================================
    ""
    "== G: a green re-run of only the red rows completes a red full run (T1955)"
    # ========================================================================

    # The rule saves a 16-25 minute sweep on every turn that fixes one audit, so
    # each way it must REFUSE is planted here: a gate that has only ever said
    # yes is not a gate (T1133).
    $fp = Get-HarnessFloorFingerprint $Repo
    Assert 'G0 the fingerprint covers the suite and its shared libraries' (
        $fp.Count -gt 50 -and $fp.ContainsKey('test\win32\lib\TestScore.ps1') -and
        $fp.ContainsKey('scripts\lib\HarnessFloor.ps1')) "count=$($fp.Count)"

    $redOnBeta = Get-HarnessFloorVerdict -Audits $twoAudits -Pending $noPending `
        -Rows @((New-Row 'alpha.ps1' 'pass'), (New-Row 'beta.ps1' 'fail'))
    $now = Get-Date
    $mkRec = {
        param($verdict, $fpr, $at)
        # Through a JSON round trip, as the runner reads it back off disk.
        (New-HarnessFloorRecord -Verdict $verdict -Fingerprint $fpr -Head 'abc1234' -FinishedAt $at |
            ConvertTo-Json -Depth 5 | ConvertFrom-Json)
    }
    $rec = & $mkRec $redOnBeta $fp $now.AddMinutes(-20)
    $betaGreen = Get-HarnessFloorVerdict -Audits @($twoAudits[1]) -Pending $noPending -Rows @((New-Row 'beta.ps1' 'pass'))
    $alphaGreen = Get-HarnessFloorVerdict -Audits @($twoAudits[0]) -Pending $noPending -Rows @((New-Row 'alpha.ps1' 'pass'))

    $c = Test-HarnessFloorCompletion -Record $rec -Selected @('beta.ps1') -Verdict $betaGreen -Fingerprint $fp -Now $now
    Assert 'G1 a green re-run of exactly the red row completes the full run' ($c.Ok) $c.Reason
    Assert 'G2 and names the row it completes' (@($c.Red) -contains 'beta.ps1') ($c.Red -join ',')

    $c = Test-HarnessFloorCompletion -Record $rec -Selected @('alpha.ps1') -Verdict $alphaGreen -Fingerprint $fp -Now $now
    Assert 'G3 a re-run of a DIFFERENT audit does not complete it (the red one is still red)' (
        -not $c.Ok -and $c.Reason -match 'missing beta\.ps1') $c.Reason

    $twoRed = Get-HarnessFloorVerdict -Audits $twoAudits -Pending $noPending `
        -Rows @((New-Row 'alpha.ps1' 'fail'), (New-Row 'beta.ps1' 'fail'))
    $rec2 = & $mkRec $twoRed $fp $now.AddMinutes(-20)
    $c = Test-HarnessFloorCompletion -Record $rec2 -Selected @('beta.ps1') -Verdict $betaGreen -Fingerprint $fp -Now $now
    Assert 'G4 fixing one of two red rows does not complete it' (-not $c.Ok -and $c.Reason -match 'alpha\.ps1') $c.Reason

    $betaRed = Get-HarnessFloorVerdict -Audits @($twoAudits[1]) -Pending $noPending -Rows @((New-Row 'beta.ps1' 'fail'))
    $c = Test-HarnessFloorCompletion -Record $rec -Selected @('beta.ps1') -Verdict $betaRed -Fingerprint $fp -Now $now
    Assert 'G5 a re-run that is still red completes nothing' (-not $c.Ok) $c.Reason

    $c = Test-HarnessFloorCompletion -Record $null -Selected @('beta.ps1') -Verdict $betaGreen -Fingerprint $fp -Now $now
    Assert 'G6 with no full run on record there is nothing to complete' (-not $c.Ok) $c.Reason

    $old = & $mkRec $redOnBeta $fp $now.AddHours(-5)
    $c = Test-HarnessFloorCompletion -Record $old -Selected @('beta.ps1') -Verdict $betaGreen -Fingerprint $fp -Now $now
    Assert 'G7 a full run older than the limit cannot be completed' (-not $c.Ok -and $c.Reason -match 'old') $c.Reason

    $libMoved = @{}; foreach ($k in $fp.Keys) { $libMoved[$k] = $fp[$k] }
    $libMoved['test\win32\lib\TestScore.ps1'] = 'CHANGED'
    $c = Test-HarnessFloorCompletion -Record $rec -Selected @('beta.ps1') -Verdict $betaGreen -Fingerprint $libMoved -Now $now
    Assert 'G8 a shared-library edit since the full run forces a full sweep' (
        -not $c.Ok -and $c.Reason -match 'TestScore\.ps1') $c.Reason

    $scriptMoved = @{}; foreach ($k in $fp.Keys) { $scriptMoved[$k] = $fp[$k] }
    $scriptMoved['test\win32\harness-floor.ps1'] = 'CHANGED'
    $c = Test-HarnessFloorCompletion -Record $rec -Selected @('beta.ps1') -Verdict $betaGreen -Fingerprint $scriptMoved -Now $now
    Assert 'G9 a top-level script edit (the fix itself) is allowed, and listed' (
        $c.Ok -and @($c.Changed) -contains 'test\win32\harness-floor.ps1') "$($c.Reason) changed=$($c.Changed -join ',')"

    $structural = Get-HarnessFloorVerdict -Audits $twoAudits -Pending $noPending `
        -Rows @((New-Row 'beta.ps1' 'fail'))
    $recS = & $mkRec $structural $fp $now.AddMinutes(-20)
    $c = Test-HarnessFloorCompletion -Record $recS -Selected @('beta.ps1') -Verdict $betaGreen -Fingerprint $fp -Now $now
    Assert 'G10 a full run with a structural red (a member with no row) cannot be completed' (
        -not $c.Ok -and $c.Reason -match 'structural') $c.Reason

    $used = & $mkRec $redOnBeta $fp $now.AddMinutes(-20)
    $used.consumed = $true
    $c = Test-HarnessFloorCompletion -Record $used -Selected @('beta.ps1') -Verdict $betaGreen -Fingerprint $fp -Now $now
    Assert 'G11 a full run completes once, never twice' (-not $c.Ok -and $c.Reason -match 'already been completed') $c.Reason

    $recG = & $mkRec $green $fp $now.AddMinutes(-20)
    $c = Test-HarnessFloorCompletion -Record $recG -Selected @('beta.ps1') -Verdict $betaGreen -Fingerprint $fp -Now $now
    Assert 'G12 a green full run has nothing to complete' (-not $c.Ok) $c.Reason

    # On the wire: a planted red full run naming one real, cheap audit, then the
    # runner re-running only that audit. -DryRunStamp, because this run must
    # never write the committed floor stamp.
    $stampBeforeG = if (Test-Path $floorStamp) { (Get-FileHash $floorStamp -Algorithm SHA256).Hash } else { '<absent>' }
    $pcRed = Get-HarnessFloorVerdict -Audits @([pscustomobject]@{ Name = 'printclient-audit.ps1'; Why = 'x' }) `
        -Pending @{} -Rows @((New-Row 'printclient-audit.ps1' 'fail'))
    $recPath = Join-Path $work 'last-full.json'
    Write-HarnessFloorRecord -Path $recPath -Record (New-HarnessFloorRecord -Verdict $pcRed `
            -Fingerprint (Get-HarnessFloorFingerprint $Repo) -Head 'abc1234' -FinishedAt (Get-Date).AddMinutes(-5))
    $wOut = & powershell -NoProfile -ExecutionPolicy Bypass -File $runner -Repo $Repo `
        -Include 'printclient-audit.ps1' -OutDir (Join-Path $work 'g-real') -RecordPath $recPath -DryRunStamp 2>&1
    $wCode = $LASTEXITCODE
    $wText = ($wOut | Out-String)
    Assert 'G13 the runner says the re-run completes the planted red full run' (
        $wCode -eq 0 -and $wText -match 'HARNESS FLOOR COMPLETED: .*red only on printclient-audit\.ps1') "exit=$wCode`n$wText"
    Assert 'G14 and the dry run wrote no stamp' ($wText -match 'DRY RUN: would stamp' -and
        $(if (Test-Path $floorStamp) { (Get-FileHash $floorStamp -Algorithm SHA256).Hash } else { '<absent>' }) -eq $stampBeforeG) ''

    # The same re-run against a record whose red row it does NOT cover.
    $otherRed = Get-HarnessFloorVerdict -Audits @([pscustomobject]@{ Name = 'vt-escape-scan.ps1'; Why = 'x' }) `
        -Pending @{} -Rows @((New-Row 'vt-escape-scan.ps1' 'fail'))
    Write-HarnessFloorRecord -Path $recPath -Record (New-HarnessFloorRecord -Verdict $otherRed `
            -Fingerprint (Get-HarnessFloorFingerprint $Repo) -Head 'abc1234' -FinishedAt (Get-Date).AddMinutes(-5))
    $nOut = & powershell -NoProfile -ExecutionPolicy Bypass -File $runner -Repo $Repo `
        -Include 'printclient-audit.ps1' -OutDir (Join-Path $work 'g-neg') -RecordPath $recPath -DryRunStamp 2>&1
    $nText = ($nOut | Out-String)
    Assert 'G15 a re-run that leaves another audit red is NOT a completion' (
        $nText -match 'not a completion of the last full run: .*missing vt-escape-scan\.ps1' -and
        $nText -notmatch 'HARNESS FLOOR COMPLETED') $nText

    # ========================================================================
    ""
    "== H: the per-turn sweep is scoped to what changed (T1958)"
    # ========================================================================

    # Every way the scope must widen back to a full sweep is planted here, and
    # the one way it narrows (a script edit leaves the daily members to the
    # daily sweep) is pinned to exactly the two members it was measured on.
    $daily = @($audits | Where-Object { (Get-HarnessFloorTier $_) -eq 'daily' } | ForEach-Object { [string]$_.Name })
    Assert 'H1 exactly the two slow cross-suite audits are daily' (
        $daily.Count -eq 2 -and $daily -contains 'test-reach-audit.ps1' -and $daily -contains 'command-resolve-audit.ps1') ($daily -join ',')
    $turnNames = @($audits | Where-Object { (Get-HarnessFloorTier $_) -ne 'daily' } | ForEach-Object { [string]$_.Name })

    $vNow = Get-Date
    $mkVer = {
        param($fpr, $at)
        (New-HarnessFloorVerified -FullAt $at -Fingerprint $fpr -Head 'abc1234' | ConvertTo-Json -Depth 5 | ConvertFrom-Json)
    }
    $ver = & $mkVer $fp $vNow.AddHours(-2)
    $edit = {
        param([string[]]$paths)
        $m = @{}; foreach ($k in $fp.Keys) { $m[$k] = $fp[$k] }
        foreach ($p in $paths) { $m[$p] = 'CHANGED' }
        return $m
    }

    $s = Get-HarnessFloorScope -Verified $null -Fingerprint $fp -Audits $audits -Now $vNow
    Assert 'H2 nothing verified on this box: a FULL sweep' ($s.Mode -eq 'full' -and @($s.Selected).Count -eq $audits.Count) "$($s.Mode) $($s.Reason)"

    $s = Get-HarnessFloorScope -Verified $ver -Fingerprint $fp -Audits $audits -Now $vNow
    Assert 'H3 nothing changed since the floor was verified: CURRENT, nothing runs' (
        $s.Mode -eq 'current' -and @($s.Selected).Count -eq 0) "$($s.Mode) $($s.Reason)"

    $s = Get-HarnessFloorScope -Verified $ver -Fingerprint (& $edit @('test\win32\ipc-p1.ps1')) -Audits $audits -Now $vNow
    $missingTurn = @($turnNames | Where-Object { @($s.Selected) -notcontains $_ })
    Assert 'H4 one acceptance-script edit: SCOPED to every turn member, the daily ones left to the daily sweep' (
        $s.Mode -eq 'scoped' -and $missingTurn.Count -eq 0 -and
        @($s.Selected | Where-Object { $daily -contains $_ }).Count -eq 0) "$($s.Mode) sel=$(@($s.Selected).Count) missing=$($missingTurn -join ',') $($s.Reason)"

    $s = Get-HarnessFloorScope -Verified $ver -Fingerprint (& $edit @('test\win32\test-reach-audit.ps1')) -Audits $audits -Now $vNow
    Assert 'H5 an edit to a daily member''s own script runs that member in the scoped sweep' (
        $s.Mode -eq 'scoped' -and @($s.Selected) -contains 'test-reach-audit.ps1' -and
        @($s.Selected) -notcontains 'command-resolve-audit.ps1') "$($s.Mode) $($s.Selected -join ',')"

    $s = Get-HarnessFloorScope -Verified $ver -Fingerprint (& $edit @('test\win32\ipc-p1.ps1', 'test\win32\lib\TestScore.ps1')) -Audits $audits -Now $vNow
    Assert 'H6 a shared-library edit forces a FULL sweep, daily members included' (
        $s.Mode -eq 'full' -and $s.Reason -match 'TestScore\.ps1' -and @($s.Selected) -contains 'test-reach-audit.ps1') "$($s.Mode) $($s.Reason)"

    $s = Get-HarnessFloorScope -Verified ($ver = & $mkVer $fp $vNow.AddHours(-27)) -Fingerprint (& $edit @('test\win32\ipc-p1.ps1')) -Audits $audits -Now $vNow
    Assert 'H7 a missed daily sweep (last green full sweep 27h old) forces a FULL sweep' (
        $s.Mode -eq 'full' -and $s.Reason -match 'daily sweep is due') "$($s.Mode) $($s.Reason)"
    $ver = & $mkVer $fp $vNow.AddHours(-2)

    $s = Get-HarnessFloorScope -Verified $ver -Fingerprint (& $edit @('scripts\vt-escape-scan.ps1')) -Audits $audits -Now $vNow
    Assert 'H8 a file a member Owns selects that member rather than forcing a full sweep' (
        $s.Mode -eq 'scoped' -and @($s.Selected) -contains 'vt-escape-scan.ps1') "$($s.Mode) $($s.Reason)"

    $s = Get-HarnessFloorScope -Verified $ver -Fingerprint (& $edit @('scripts\harness-floor.ps1')) -Audits $audits -Now $vNow
    Assert 'H9 an edit to the floor runner itself forces a FULL sweep' ($s.Mode -eq 'full') "$($s.Mode) $($s.Reason)"

    $recSc = (New-HarnessFloorRecord -Verdict $redOnBeta -Fingerprint $fp -Head 'abc1234' -Kind scoped -FinishedAt $now.AddMinutes(-20) |
        ConvertTo-Json -Depth 5 | ConvertFrom-Json)
    $c = Test-HarnessFloorCompletion -Record $recSc -Selected @('beta.ps1') -Verdict $betaGreen -Fingerprint $fp -Now $now
    Assert 'H10 a red SCOPED sweep is completed by re-running its red row, like a full one' (
        $c.Ok -and $recSc.kind -eq 'scoped') "$($c.Reason) kind=$($recSc.kind)"

    # On the wire, through the runner, with -PlanOnly so nothing runs or stamps.
    $verPath = Join-Path $work 'verified.json'
    $noRec = Join-Path $work 'no-such-record.json'
    $pOut = (& powershell -NoProfile -ExecutionPolicy Bypass -File $runner -Repo $Repo -Scoped -PlanOnly `
            -VerifiedPath $verPath -RecordPath $noRec 2>&1 | ForEach-Object { "$_" } | Out-String)
    Assert 'H11 the runner with nothing verified plans a FULL sweep of every member' (
        $pOut -match 'scope: FULL' -and ([regex]::Matches($pOut, 'would run: ')).Count -eq $audits.Count) $pOut
    Write-HarnessFloorRecord -Path $verPath -Record (New-HarnessFloorVerified -FullAt (Get-Date).AddHours(-1) -Fingerprint $fp)
    $pOut = (& powershell -NoProfile -ExecutionPolicy Bypass -File $runner -Repo $Repo -Scoped -PlanOnly `
            -VerifiedPath $verPath -RecordPath $noRec 2>&1 | ForEach-Object { "$_" } | Out-String)
    Assert 'H12 and with the tree exactly as verified, plans nothing (CURRENT)' ($pOut -match 'scope: CURRENT') $pOut

    # T3278: the same CURRENT state run for real (stamp dry-run) ends on the
    # standard verdict line, so a runner that scores by that line - suite-run and
    # acceptance-parallel share scripts\lib\RunVerdict.ps1 - reads PASS, not
    # ERROR. Before the fix it printed only `HARNESS FLOOR CURRENT: ...` and a
    # green sweep ended ACCEPTANCE RED. The negative control keeps the scorer
    # honest: a red floor's verdict line still scores FAIL.
    . (Join-Path $Repo 'scripts\lib\RunVerdict.ps1')
    $curLog = Join-Path $work 'current-run.log'
    $curText = (& powershell -NoProfile -ExecutionPolicy Bypass -File $runner -Repo $Repo -Scoped -DryRunStamp `
            -VerifiedPath $verPath -RecordPath $noRec 2>&1 | ForEach-Object { "$_" } | Out-String)
    $curExit = $LASTEXITCODE
    Set-Content -LiteralPath $curLog -Encoding ascii -Value $curText
    $curV = Get-RunVerdict -ExitCode $curExit -LogPath $curLog -TimedOut $false
    Assert 'H12b a CURRENT run exits 0 on a HARNESS FLOOR: ALL PASS line and scores PASS (T3278)' (
        $curExit -eq 0 -and $curText -match 'HARNESS FLOOR CURRENT' -and
        $curV.Kind -eq 'pass' -and $curV.Line -match '^HARNESS FLOOR: ALL PASS') "exit=$curExit kind=$($curV.Kind) line=$($curV.Line)`n$curText"
    $redLog = Join-Path $work 'red-run.log'
    Set-Content -LiteralPath $redLog -Encoding ascii -Value @('harness floor: 2 audit(s)', '', 'HARNESS FLOOR: 1 FAILURE(S) of 2 audits')
    $redV = Get-RunVerdict -ExitCode 1 -LogPath $redLog -TimedOut $false
    Assert 'H12c negative control: a red floor still scores FAIL (T3278)' (
        $redV.Kind -eq 'fail' -and $redV.Line -match 'FAILURE\(S\)') "kind=$($redV.Kind) line=$($redV.Line)"
    $fpOld = @{}; foreach ($k in $fp.Keys) { $fpOld[$k] = $fp[$k] }; $fpOld['test\win32\ipc-p1.ps1'] = 'OLD'
    Write-HarnessFloorRecord -Path $verPath -Record (New-HarnessFloorVerified -FullAt (Get-Date).AddHours(-1) -Fingerprint $fpOld)
    $pOut = (& powershell -NoProfile -ExecutionPolicy Bypass -File $runner -Repo $Repo -Scoped -PlanOnly `
            -VerifiedPath $verPath -RecordPath $noRec 2>&1 | ForEach-Object { "$_" } | Out-String)
    Assert 'H13 and after one script edit, plans the turn members and not the daily ones' (
        $pOut -match 'scope: SCOPED' -and $pOut -match 'changed since verified: test\\win32\\ipc-p1\.ps1' -and
        ([regex]::Matches($pOut, 'would run: ')).Count -eq $turnNames.Count -and
        $pOut -notmatch 'would run: test-reach-audit') $pOut

    $dry = (& powershell -NoProfile -File (Join-Path $Repo 'scripts\floor-lane.ps1') -Lane harness -DryRun 2>&1 | ForEach-Object { "$_" } | Out-String)
    $dryFull = (& powershell -NoProfile -File (Join-Path $Repo 'scripts\floor-lane.ps1') -Lane harness -DryRun -HarnessFull 2>&1 | ForEach-Object { "$_" } | Out-String)
    Assert 'H14 floor-lane -Lane harness runs the scoped sweep; -HarnessFull runs the full one' (
        # T2026 names the checkout under test (`-Repo "<tree>"`) after the script,
        # and T1657 the lane's cap (`[cap Ns]`) after that.
        $dry -match 'harness-floor\.ps1"?( -Repo "[^"]*")? -Scoped' -and
        $dryFull -match 'harness-floor\.ps1"?( -Repo "[^"]*")?( \[cap \d+s\])?\s*$' -and $dryFull -notmatch '-Scoped') "$dry`n$dryFull"
    $gdText = Get-Content -Raw (Join-Path $Repo 'scripts\guard-due.ps1')
    Assert 'H15 the guard row names the scoped sweep as the command a due floor runs' (
        $gdText -match "(?s)Name\s+=\s+'harness-floor'.{0,400}RunArgs = '-Scoped'") ''
    $goText = Get-Content -Raw (Join-Path $Repo 'go.md')
    $tsText = Get-Content -Raw (Join-Path $Repo 'docs\claude\testing.md')
    Assert 'H16 go.md runs the full sweep in the daily digest step and says why (T1958)' (
        $goText -match 'HarnessFull' -and $goText -match 'T1958') ''
    Assert 'H17 testing.md states the scoped per-turn sweep (T1958)' ($tsText -match 'T1958' -and $tsText -match '-Scoped') ''

    # ========================================================================
    "== I: a stale app is settled before a member that grades it runs (T1571)"
    # ========================================================================
    # floor-lane -Lane all builds test binaries and never the app, so after any
    # .zig edit the members that grade zig-out\bin\ghoztty.exe used to score
    # red on staleness, ten minutes in, naming GHOZTTY_TEST_ALLOW_STALE.

    # I1: the flag matches the code. A member whose own source points at the
    # repo's real exe (a `[string]$Exe = '...zig-out\bin\ghoztty.exe'` default
    # or a `Join-Path $repo 'zig-out\bin\ghoztty.exe'`) and gates or launches
    # it must carry NeedsApp,
    # and a flagged member must still do so - otherwise a new member that runs
    # the app goes back to scoring staleness red.
    # Pointing at the path is not enough (cleanslate-audit kills by it,
    # stderr-launch-capture quotes it in fixtures): the member must also hand
    # that exe to a call that gates or launches it, on a line that is not a
    # quoted fixture.
    $exeRef = "(?m)(\[string\]\`$Exe\s*=\s*'[^']*zig-out\\bin\\ghoztty\.exe'|Join-Path \`$repo 'zig-out\\bin\\ghoztty\.exe')"
    $exeUse = "(?m)^[^'\r\n]*\b(Assert-GhozttyIsolatedBuild|Assert-GhozttyPrivateEndpoint|Assert-GhozttyFreshBuild|Test-GhozttyFreshBuild|Start-OnTestDesktop)\s+-Exe\s+\`$exe\b"
    $appMembers = @(Get-HarnessFloorAppMembers $audits)
    $drift = @(foreach ($a in $audits) {
            $src = Get-Content -Raw -LiteralPath (Join-Path $testRoot $a.Name) -ErrorAction SilentlyContinue
            $runs = [bool]($src -match $exeRef) -and [bool]($src -match $exeUse)
            $flag = $appMembers -contains [string]$a.Name
            if ($runs -ne $flag) { "$($a.Name): runs-real-exe=$runs NeedsApp=$flag" }
        })
    Assert 'I1 NeedsApp is set on exactly the members whose source runs the real zig-out exe' (
        $drift.Count -eq 0 -and $appMembers.Count -ge 1) ("members=$($appMembers -join ',') drift=$($drift -join ' | ')")

    . (Join-Path $Repo 'scripts\lib\AcceptanceFresh.ps1')
    $fk = Join-Path $work 'fresh-repo'
    foreach ($d in 'src', 'zig-out\bin') { New-Item -ItemType Directory -Force -Path (Join-Path $fk $d) | Out-Null }
    Set-Content -LiteralPath (Join-Path $fk 'src\a.zig') -Value 'const a = 1;'
    Set-Content -LiteralPath (Join-Path $fk 'build.zig') -Value 'build'
    $fkExe = Join-Path $fk 'zig-out\bin\ghoztty.exe'
    Copy-Item (Join-Path $env:SystemRoot 'System32\PING.EXE') $fkExe
    $fkNow = Get-Date
    function Set-FreshFixture([bool]$Stale) {
        Remove-Item -LiteralPath (Join-Path $fk 'zig-out\bin\.build-fresh-witness.json') -Force -ErrorAction SilentlyContinue
        foreach ($f in (Join-Path $fk 'src\a.zig'), (Join-Path $fk 'build.zig')) { (Get-Item $f).LastWriteTime = $fkNow.AddHours(-2) }
        (Get-Item $fkExe).LastWriteTime = $fkNow.AddHours(-1)
        if ($Stale) { (Get-Item (Join-Path $fk 'src\a.zig')).LastWriteTime = $fkNow.AddMinutes(-5) }
    }
    $appRow = @($audits | Where-Object { $_.NeedsApp } | Select-Object -First 1)
    $srcRows = @($audits | Where-Object { -not $_.NeedsApp } | Select-Object -First 3)

    Set-FreshFixture $true
    $script:fkBuilds = 0
    $p = Invoke-HarnessFloorFreshness -Repo $fk -Audits $srcRows -Builder { param($x) $script:fkBuilds++; $true }
    Assert 'I2 a sweep with no app member never checks or builds, even over a stale exe' (
        -not $p.Ran -and $p.Ok -and $script:fkBuilds -eq 0) "ran=$($p.Ran) builds=$($script:fkBuilds)"

    $p = Invoke-HarnessFloorFreshness -Repo $fk -Audits ($srcRows + $appRow) -NoRebuild
    Assert 'I3 THE PLANTED STALE APP under -NoRebuild is refused, and the line names the member' (
        $p.Ran -and -not $p.Ok -and $p.State -eq 'refused' -and $p.Line -match [regex]::Escape($appRow[0].Name)) $p.Line

    $p = Invoke-HarnessFloorFreshness -Repo $fk -Audits $appRow -Builder { param($x) $false }
    Assert 'I4 a stale app whose rebuild fails is refused' (-not $p.Ok -and $p.Line -match 'rebuild FAILED') $p.Line

    $script:fkBuilds = 0
    $p = Invoke-HarnessFloorFreshness -Repo $fk -Audits $appRow -Builder { param($x) $script:fkBuilds++; $true }
    $p2 = Invoke-HarnessFloorFreshness -Repo $fk -Audits $appRow -Builder { param($x) $script:fkBuilds++; $true }
    Assert 'I5 a stale app is rebuilt once, and the next sweep finds it fresh' (
        $p.Ok -and $p.State -eq 'rebuilt' -and $p2.State -eq 'fresh' -and $script:fkBuilds -eq 1) "first=$($p.State) second=$($p2.State) builds=$($script:fkBuilds)"

    # I6: the runner itself, end to end - a stale app under -NoRebuild stops the
    # sweep before suite-run starts anything (no OutDir summary), exit 1, with
    # the rebuild named. The lock flag keeps it from queueing behind a real
    # sweep on the box.
    Set-FreshFixture $true
    New-Item -ItemType Directory -Force -Path (Join-Path $fk 'test\win32') | Out-Null
    $i6Out = Join-Path $work 'i6-out'
    $env:GHOZTTY_FLOOR_LOCK_HELD = '1'
    $i6 = @(& powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $Repo 'scripts\harness-floor.ps1') `
            -Repo $fk -Include $appRow[0].Name -NoRebuild -OutDir $i6Out -RecordPath (Join-Path $work 'i6-rec.json') `
            -VerifiedPath (Join-Path $work 'i6-ver.json') -DryRunStamp 2>&1 | ForEach-Object { "$_" })
    $i6Code = $LASTEXITCODE
    Remove-Item Env:GHOZTTY_FLOOR_LOCK_HELD -ErrorAction SilentlyContinue
    $i6Text = $i6 -join "`n"
    Assert 'I6 harness-floor.ps1 refuses a stale app before any member runs, and names the build that clears it' (
        $i6Code -eq 1 -and $i6Text -match 'BUILD STALE - REFUSED' -and $i6Text -match 'zig build -Dapp-runtime=win32 -Doptimize=Debug' -and
        -not (Test-Path (Join-Path $i6Out 'summary.json'))) "exit=$i6Code :: $i6Text"

    if ($NegativeControl) {
        "  NEGATIVE CONTROL: one assertion is inverted below; this run MUST be red"
        Assert 'N1 (inverted) the floor set is empty' ($audits.Count -eq 0) "count=$($audits.Count)"
    }

    Complete-TestBody
}
finally {
    Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue
}

# A green run stamps the covered files (T783) so guard-due can answer "has this
# harness been run against the floor as it now stands?". Red leaves the stamp
# alone: red stays due.
if ($script:failures -eq 0) {
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $Repo 'scripts\guard-due.ps1') `
        update -Guard harness-floor-teeth -Repo $Repo 2>&1 | ForEach-Object { "  $_" }
}

''
Write-TestVerdict -Label 'T725 HARNESS FLOOR' -Pass $script:passes -Fail $script:failures
