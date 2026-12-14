# A delivery to install locations 2 and 3 must be MEASURED, not asserted (T198).
#
# @parallel-unsafe - in a worker mirror the B/C sections read a release build
# the mirror does not carry (B1 subsystem 0, C1 exit 2) and go red; alone they
# pass (acceptance-parallel, 2026-10-15, T1984).
#
# The standing bar is that a user-facing fix reaches all three install
# locations. Only the installed release has ever been scripted; the Desktop
# portable, the network share, the share's loose agent and the portable ZIP were
# re-derived from prose in the session log every time. Two measurements say what
# that costs:
#
#   * T196 (2026-07-30) hand-built the zip. It exited 0 and was wrong twice -
#     rooted at `Ghoztty-portable-x64\Ghoztty\...` instead of `Ghoztty\...`, and
#     carrying both `.pdb` files (20.3 MB -> 41.9 MB over a network share).
#   * 2026-08-10, found while writing the script under test: both portable
#     locations held a DEBUG `ghoztty.exe` (+edc526574, PE subsystem 3) beside a
#     RELEASE `ghoztty.com` (+213a21f0d), an hour after the morning refresh had
#     logged `extra install '...': ghoztty.exe, ghoztty.com, ...`. The copy
#     reported success and the bytes on disk were from another build.
#
# So the arms below are about the CHECKS, not the copy:
#
#   A  pure: the manifest, the zip inclusion rule, the entry-set diff, the
#      backup-generation retention rule. No filesystem.
#   B  the PE subsystem read against real binaries - the one signal that tells a
#      release ghoztty.exe from a Debug one without trusting a version string.
#   C  end-to-end into a sandbox seeded with a DEBUG build, which is the
#      2026-08-10 state: it must be replaced and verified.
#   D  teeth. A staging prefix that is a Debug build is refused; a delivery whose
#      binaries do not answer the expected commit FAILS; a zip whose entry set
#      moved is NOT published.
#   E  the second run is a no-op apart from new backups, and still verifies.
#   G  the AUDIT (T727): the same checks run against the locations as they
#      stand, writing nothing - the question nobody could ask between
#      deliveries - plus the unattended reader that runs it and the health
#      field that reports its verdict.
#   H  the per-location AGENT read-back (T785): a live stale agent, pinned in
#      place so the copy cannot land on it, plus the positive twin that proves
#      the verdict is the read-back's and not the failed copy's.
#
# Hermetic: every directory it writes is under the sandbox root, the real
# install locations are never named, and no build is ever run. It reads two real
# binaries (the release staging prefix and the debug zig-out) but only ever
# copies them into the sandbox.
#
#   powershell -NoProfile -File test\win32\deliver-windows-build.ps1
param(
    [string]$Repo = 'D:\git\ghoztty',
    [string]$Staging = 'D:\git\ghoztty\zig-out-release',
    # Only ever used as a real binary that is a DEBUG build. Never launched.
    [string]$DebugBin = 'D:\git\ghoztty\zig-out\bin',
    [switch]$PureOnly,
    [switch]$Keep
)

$ErrorActionPreference = 'Continue'

# T1511: the shared scorer, and the dot-source is also what ARMS the run - a
# body that unwinds before `Complete-TestBody` may not print a pass, and the
# guard-stamping child below reads the same state and refuses to write.
. (Join-Path $PSScriptRoot 'lib\TestScore.ps1')

$script:failures = 0
$script:passes = 0
# T785: a section whose subject this box cannot supply (a second agent build) is
# a SKIP, and a skipped run does not stamp the guard - only a full green sweep
# may claim the harness measured what it covers.
$script:skipped = 0
$root = Join-Path $env:TEMP "ghoztty-deliver-$PID"

function Assert($name, $cond) {
    if ($cond) { "  PASS $name"; $script:passes++ } else { "  FAIL $name"; $script:failures++ }
}
function AssertEq($name, $expected, $actual) {
    if ($expected -eq $actual) { "  PASS $name"; $script:passes++ }
    else { "  FAIL $name (expected '$expected', got '$actual')"; $script:failures++ }
}

. (Join-Path $Repo 'scripts\delivery-manifest.ps1')
# T680: those +version runs dial the IPC endpoint for their "Running Instance"
# section, and the delivered binaries are RELEASE builds - unsuffixed, that
# query goes to the user's own app. The suffix is inherited by the child
# deliver script, so every read-back stays private. (Set only, no asserts:
# a release build is the SUBJECT here, which the asserts would refuse.)
. (Join-Path $PSScriptRoot 'lib\Isolation.ps1')
[void](Set-GhozttyTestIsolation -Tag 'deliver')
# T199: this run delivers real binaries into stand-in install dirs under $root
# and runs them for their +version. Arm the teardown so a run that dies mid-way
# still takes its ghoztty processes with it.
. (Join-Path $PSScriptRoot 'lib\HarnessLeak.ps1')
Register-HarnessGhozttyRoot -Root $root | Out-Null
$deliver = Join-Path $Repo 'scripts\deliver-windows-build.ps1'

# ============================================================================
"== A: what a delivery consists of (pure)"
# ============================================================================

$full = @(Get-DeliveryFileSet)
$app = @(Get-DeliveryFileSet -AppOnly)
Assert "A1 ghoztty.com ships (PATHEXT resolves .COM first, T245)" ($full -contains 'ghoztty.com')
Assert "A2 the agent ships in a full delivery" ($full -contains 'ghoztty-agent.exe')
Assert "A3 -AppOnly ships no agent at all" (-not ($app | Where-Object { $_ -like '*agent*' }))
Assert "A4 -AppOnly still ships the .com" ($app -contains 'ghoztty.com')

$bak = @(Get-BackupFileSet)
Assert "A5 backups keep what you RUN" ($bak -contains 'ghoztty.exe' -and $bak -contains 'ghoztty.com')
Assert "A6 backups skip the .pdb files (85 MB + 11 MB every delivery)" (-not ($bak | Where-Object { $_ -like '*.pdb' }))
Assert "A7 -BackupAll takes everything" ((@(Get-BackupFileSet -All) | Where-Object { $_ -like '*.pdb' }).Count -eq 2)

# The zip rule. T196 shipped both .pdb files; the portable directory also holds
# 62 `.bak-*` files, which is what "zip whatever is there" would have picked up.
Assert "A8 the zip takes the app" (Test-PortableZipIncludes 'ghoztty.exe')
Assert "A9 the zip takes share\ content" (Test-PortableZipIncludes 'share/ghostty/themes/Nord')
Assert "A10 the zip refuses a .pdb (the T196 defect)" (-not (Test-PortableZipIncludes 'ghoztty.pdb'))
Assert "A11 the zip refuses a plain .bak" (-not (Test-PortableZipIncludes 'ghoztty.exe.bak'))
Assert "A12 the zip refuses a dated .bak-*" (-not (Test-PortableZipIncludes 'ghoztty.exe.bak-20260730-t196'))
Assert "A13 the zip refuses a name someone stamped mid-word" (-not (Test-PortableZipIncludes 'ghoztty-agent-jul3.exe.bak'))
Assert "A14 the zip refuses a dotfile at the archive root" (-not (Test-PortableZipIncludes '.gitignore'))
Assert "A14b but a dotfile INSIDE share\ is shipped content, not junk" `
    (Test-PortableZipIncludes 'share/ghostty/shell-integration/zsh/.zshenv')
Assert "A14c the zip refuses an image a delivery had to shove aside" `
    (-not (Test-PortableZipIncludes 'ghoztty.exe.locked-20260810-213000'))

AssertEq "A15 the root prefix is Ghoztty/, not the wrapper folder (the other T196 defect)" `
    'Ghoztty/share/ghostty/themes/Nord' (ConvertTo-ZipEntryName -Root 'Ghoztty' -Relative 'share\ghostty\themes\Nord')

# The diff. .NET Framework's zip writer emits BACKSLASH entry names on Windows,
# which is what the artifact being replaced contains; correcting that to the
# spec's forward slash must not read as a shape change.
$sep = Get-ZipShapeDiff -Old @('Ghoztty\ghoztty.exe', 'Ghoztty\share\') -New @('Ghoztty/ghoztty.exe')
Assert "A16 a separator correction is not a shape change" (-not $sep.Changed)
AssertEq "A17 a directory entry is not counted on either side" 1 $sep.OldCount

$grew = Get-ZipShapeDiff -Old @('Ghoztty/ghoztty.exe') -New @('Ghoztty/ghoztty.exe', 'Ghoztty/ghoztty.com')
Assert "A18 an added file IS a shape change" $grew.Changed
AssertEq "A19 and it is named" 'Ghoztty/ghoztty.com' ($grew.Added -join ',')
$pdb = Get-ZipShapeDiff -Old @('Ghoztty/ghoztty.exe') -New @('Ghoztty/ghoztty.exe', 'Ghoztty/ghoztty.pdb')
Assert "A20 T196's stray .pdb would have been caught here" $pdb.Changed
$nest = Get-ZipShapeDiff -Old @('Ghoztty/ghoztty.exe') -New @('Ghoztty-portable-x64/Ghoztty/ghoztty.exe')
AssertEq "A21 T196's double-nested root shows as 1 added + 1 removed" '1/1' "$($nest.Added.Count)/$($nest.Removed.Count)"

# Backup generations.
AssertEq "A22 a dated backup carries its generation" '20260730-t196' (Get-BackupGeneration 'ghoztty.exe.bak-20260730-t196')
AssertEq "A23 the stampless convention is a generation too" '' (Get-BackupGeneration 'ghoztty.exe.bak')
Assert "A24 a shipped file is not a backup" ($null -eq (Get-BackupGeneration 'ghoztty.exe'))

$names = @(
    'ghoztty.exe.bak-20260801-000000', 'ghoztty.com.bak-20260801-000000',
    'ghoztty.exe.bak-20260802-000000', 'ghoztty.com.bak-20260802-000000',
    'ghoztty.exe.bak-20260803-000000', 'ghoztty.exe', 'share'
)
$doomed = @(Select-StaleBackups -Names $names -Keep 2)
AssertEq "A25 keeping 2 generations drops the oldest generation whole" `
    'ghoztty.com.bak-20260801-000000,ghoztty.exe.bak-20260801-000000' ($doomed -join ',')
Assert "A26 a live file is never selected" (-not ($doomed -contains 'ghoztty.exe'))
AssertEq "A27 keeping more generations than exist deletes nothing" 0 (@(Select-StaleBackups -Names $names -Keep 9).Count)
AssertEq "A28 -PruneBackups 0 takes them all" 5 (@(Select-StaleBackups -Names $names -Keep 0).Count)

if ($PureOnly) {
    ""
    # The pure half IS the whole body of a -PureOnly run, so it completes here.
    Complete-TestBody
    Write-TestVerdict -Pass $script:passes -Fail $script:failures -Skipped $script:skipped -Label 'PURE ONLY'
}

# ============================================================================
""
"== B: telling a release build from a Debug one"
# ============================================================================

$relExe = Join-Path $Staging 'bin\ghoztty.exe'
$relCom = Join-Path $Staging 'bin\ghoztty.com'
$dbgExe = Join-Path $DebugBin 'ghoztty.exe'
AssertEq "B1 a release ghoztty.exe is GUI subsystem" 2 (Get-PeSubsystem $relExe)
AssertEq "B2 its .com twin is console subsystem (T245)" 3 (Get-PeSubsystem $relCom)
AssertEq "B3 a DEBUG ghoztty.exe is console subsystem - the 2026-08-10 tell" 3 (Get-PeSubsystem $dbgExe)
AssertEq "B4 a file that is not a PE reads 0, never a wrong answer" 0 (Get-PeSubsystem (Join-Path $Repo 'go.md'))
AssertEq "B5 a missing file reads 0" 0 (Get-PeSubsystem (Join-Path $root 'nope.exe'))
AssertEq "B6 the expectation is per-binary" '2/3/0' `
    ("{0}/{1}/{2}" -f (Get-ExpectedSubsystem 'ghoztty.exe'), (Get-ExpectedSubsystem 'ghoztty.com'), (Get-ExpectedSubsystem 'ghostty-vt.dll'))

# ============================================================================
""
"== C: end to end into a sandbox seeded with a DEBUG build"
# ============================================================================

# T2043: every delivery from here on targets the sandbox, never a real install
# location, so it is not a delivery in the T1984 sense. Without this pin the
# lane-a gate refuses each one (exit 6) from any other lane and C-H go red by
# design - the same seam upgrade-no-fork/upgrade-staleness use (T1254).
# Restored around the one child that reads loop state (G22) and at the end.
$savedLane = $env:GHOZTTY_LOOP_LANE
$env:GHOZTTY_LOOP_LANE = 'a'

Remove-Item -Recurse -Force $root -ErrorAction SilentlyContinue
$p1 = Join-Path $root 'desktop\Ghoztty'
$p2 = Join-Path $root 'share-portable\Ghoztty'
$shareRoot = Join-Path $root 'share'
New-Item -ItemType Directory -Force -Path $p1, $p2, $shareRoot | Out-Null

# Seed p1 exactly as the box was found on 2026-08-10: a debug ghoztty.exe.
Copy-Item (Join-Path $DebugBin 'ghoztty.exe') (Join-Path $p1 'ghoztty.exe') -Force
Set-Content (Join-Path $p1 'READ-ME-FIRST.txt') 'portable' -Encoding ascii
Set-Content (Join-Path $p2 'READ-ME-FIRST.txt') 'portable' -Encoding ascii
$zipPath = Join-Path $shareRoot 'Ghoztty-portable-x64.zip'

# $Extra is a HASHTABLE, not an array: splatted array elements are always bound
# POSITIONALLY, so `@('-NoZip')` reaches a [CmdletBinding(PositionalBinding=$false)]
# script as a positional argument and the bind is rejected before line 1 - which
# reads here as the script exiting 2, i.e. a gate firing that never ran.
function Invoke-Deliver {
    param([hashtable]$Extra = @{})
    $out = & $deliver -Staging $Staging -Targets @($p1, $p2) -LooseAgentDir $shareRoot `
        -ZipPath $zipPath @Extra *>&1 | ForEach-Object { "$_" }
    return @{ Code = $LASTEXITCODE; Text = ($out -join "`n"); Last = @($out)[-1] }
}

$r = Invoke-Deliver
AssertEq "C1 the delivery succeeds" 0 $r.Code
Assert "C2 and says so on its last line" ($r.Last -like 'DELIVER OK:*')
AssertEq "C3 the seeded DEBUG exe was replaced by the release one" 2 (Get-PeSubsystem (Join-Path $p1 'ghoztty.exe'))
Assert "C4 every shipped file landed in both locations" (
    (@(Get-DeliveryFileSet) | Where-Object {
        -not (Test-Path -LiteralPath (Join-Path $p1 $_)) -or -not (Test-Path -LiteralPath (Join-Path $p2 $_))
    }).Count -eq 0)
Assert "C5 share\ was mirrored" (Test-Path -LiteralPath (Join-Path $p1 'share\ghostty\themes\Nord'))
Assert "C6 the share's loose agent was refreshed" (Test-Path -LiteralPath (Join-Path $shareRoot 'ghoztty-agent.exe'))
Assert "C7 the portable zip was published" (Test-Path -LiteralPath $zipPath)

Add-Type -AssemblyName System.IO.Compression.FileSystem -ErrorAction SilentlyContinue
function Get-ZipNames([string]$p) {
    $z = [IO.Compression.ZipFile]::OpenRead($p)
    try { return @($z.Entries | ForEach-Object { $_.FullName }) } finally { $z.Dispose() }
}
$zipNames = @(Get-ZipNames $zipPath)
Assert "C8 the zip is rooted at Ghoztty/, not the wrapper folder" `
    (($zipNames | Where-Object { $_ -notlike 'Ghoztty/*' }).Count -eq 0)
Assert "C9 the zip carries no .pdb" (($zipNames | Where-Object { $_ -like '*.pdb' }).Count -eq 0)
Assert "C10 the zip carries no .bak" (($zipNames | Where-Object { $_ -like '*.bak*' }).Count -eq 0)
Assert "C11 the zip carries the .com the shell actually runs" ($zipNames -contains 'Ghoztty/ghoztty.com')
Assert "C12 the zip carries share\" (($zipNames | Where-Object { $_ -like 'Ghoztty/share/*' }).Count -gt 100)

# ============================================================================
""
"== D: teeth - every gate must be able to say no"
# ============================================================================

# D1/D2: a Debug staging prefix is refused outright. This is the check that
# would have stopped 2026-08-10 at the source instead of on two network shares.
$fakeStaging = Join-Path $root 'debug-staging'
New-Item -ItemType Directory -Force -Path (Join-Path $fakeStaging 'bin') | Out-Null
foreach ($n in @(Get-DeliveryFileSet)) {
    $src = Join-Path $DebugBin $n
    if (Test-Path -LiteralPath $src) { Copy-Item $src (Join-Path $fakeStaging "bin\$n") -Force }
}
Copy-Item (Join-Path $DebugBin 'ghoztty.exe') (Join-Path $fakeStaging 'bin\ghoztty.com') -Force
$p3 = Join-Path $root 'debug-target\Ghoztty'
New-Item -ItemType Directory -Force -Path $p3 | Out-Null
$out = & $deliver -Staging $fakeStaging -Targets @($p3) -LooseAgentDir '' -NoZip *>&1 | ForEach-Object { "$_" }
$code = $LASTEXITCODE
AssertEq "D1 a Debug staging prefix is refused before anything is written" 2 $code
Assert "D2 and it says which binary gave it away" (($out -join "`n") -match 'PE subsystem .*Debug build')
Assert "D3 nothing was copied into the target" (-not (Test-Path -LiteralPath (Join-Path $p3 'ghoztty.exe')))

# D4/D5: the delivered binaries must answer the commit the delivery is FOR.
# Same real staging, a commit it cannot be carrying.
$r = Invoke-Deliver -Extra @{ ExpectedCommit = 'deadbee'; NoZip = $true }
AssertEq "D4 a delivery whose bits report another commit FAILS" 1 $r.Code
Assert "D5 and says so on its last line" ($r.Last -like 'DELIVER FAILED:*')
Assert "D6 naming the commit it got instead" ($r.Text -match 'reports \+[0-9a-f]{7,} but this delivery is \+deadbee')

# D7-D9: an entry-set change stops the zip from being published.
$stray = Join-Path $p1 'STRAY-FILE.txt'
Set-Content $stray 'this was not in the artifact being replaced' -Encoding ascii
$before = (Get-Item -LiteralPath $zipPath).LastWriteTimeUtc
$r = Invoke-Deliver
AssertEq "D7 an unannounced zip shape change fails the run" 1 $r.Code
Assert "D8 and the zip on disk was NOT replaced" ((Get-Item -LiteralPath $zipPath).LastWriteTimeUtc -eq $before)
Assert "D9 the new entry is named in the output" ($r.Text -match 'STRAY-FILE\.txt')

$r = Invoke-Deliver -Extra @{ AcceptZipShape = $true }
AssertEq "D10 -AcceptZipShape is how a deliberate change ships" 0 $r.Code
Assert "D11 and the zip now carries it" ((Get-ZipNames $zipPath) -contains 'Ghoztty/STRAY-FILE.txt')
Remove-Item -LiteralPath $stray -Force

# D12b: -AppOnly ships no agent, so it must not publish an archive that pairs a
# new app with whatever agent the portable directory happened to have.
$zipStamp = (Get-Item -LiteralPath $zipPath).LastWriteTimeUtc
$r = Invoke-Deliver -Extra @{ AppOnly = $true }
AssertEq "D12a -AppOnly still delivers the app" 0 $r.Code
Assert "D12b and leaves the portable zip alone" ((Get-Item -LiteralPath $zipPath).LastWriteTimeUtc -eq $zipStamp)
Assert "D12c saying why" ($r.Text -match 'AppOnly ships no agent')
Assert "D12d and skips the share's loose agent for the same reason" ($r.Text -match 'loose share agent')
# T1604: -AppOnly still READS each location's agent against the staged one. Here
# both locations hold the staged agent (C's full delivery put it there), so the
# read clears them and the verdict carries no warning. The stale-agent arm needs a
# second agent build and lives in section H (H21-H25).
Assert "D12e -AppOnly reads the kept agent back and clears a staged-build one" `
    ($r.Text -match 'the staged build''s \(kept, -AppOnly\)')
Assert "D12f and a clean -AppOnly verdict carries no warning" (($r.Last -like 'DELIVER OK:*') -and ($r.Last -notmatch 'warning'))
# A location left with NO agent beside the new app is said on the verdict line.
$p1AgentD = Join-Path $p1 'ghoztty-agent.exe'
$p1AgentKeep = "$p1AgentD.t1604-keep"
Move-Item -LiteralPath $p1AgentD $p1AgentKeep -Force
try { $r = Invoke-Deliver -Extra @{ AppOnly = $true; NoZip = $true } } finally { Move-Item -LiteralPath $p1AgentKeep $p1AgentD -Force }
AssertEq "D12g a location with no agent still delivers the app (a warning, not a failure)" 0 $r.Code
Assert "D12h and the verdict line names the agentless location" `
    (($r.Last -like 'DELIVER OK:*') -and ($r.Last -match ([regex]::Escape($p1) + ' has no ghoztty-agent\.exe beside the new app')))

# D12: an absent location is skipped, never a failure - a sleeping NAS must not
# fail a delivery that otherwise worked.
$out = & $deliver -Staging $Staging -Targets @((Join-Path $root 'no-such-place')) `
    -LooseAgentDir '' -NoZip *>&1 | ForEach-Object { "$_" }
$code = $LASTEXITCODE
AssertEq "D12 an unreachable location exits 0" 0 $code
Assert "D13 but never claims OK" (@($out)[-1] -like 'DELIVER SKIPPED:*')

# ============================================================================
""
"== E: re-run - a no-op apart from new backups, still verified"
# ============================================================================

$r = Invoke-Deliver -Extra @{ AcceptZipShape = $true }
AssertEq "E1 the second run succeeds" 0 $r.Code
Assert "E2 and still verifies every location" ($r.Last -like 'DELIVER OK:*')
$baks = @(Get-ChildItem -LiteralPath $p1 -File | Where-Object { $null -ne (Get-BackupGeneration $_.Name) })
Assert "E3 it left dated backups behind" ($baks.Count -gt 0)
Assert "E4 and no .pdb among them" (($baks | Where-Object { $_.Name -like '*.pdb.bak*' }).Count -eq 0)

# The retention offer: reported by default, acted on only when asked.
$out = & $deliver -Staging $Staging -Targets @($p1) -LooseAgentDir '' -NoZip *>&1 | ForEach-Object { "$_" }
Assert "E5 backups are OFFERED for pruning, never pruned by default" (($out -join "`n") -match 'prune with -PruneBackups')
$gensBefore = @($baks | ForEach-Object { Get-BackupGeneration $_.Name } | Sort-Object -Unique).Count
$out = & $deliver -Staging $Staging -Targets @($p1) -LooseAgentDir '' -NoZip -PruneBackups 1 *>&1 | ForEach-Object { "$_" }
$gensAfter = @(Get-ChildItem -LiteralPath $p1 -File |
    ForEach-Object { Get-BackupGeneration $_.Name } | Where-Object { $null -ne $_ } | Sort-Object -Unique).Count
Assert "E6 -PruneBackups keeps only what it was asked to" ($gensAfter -le 2 -and $gensBefore -ge 1)

# ============================================================================
""
"== F: what the delivery says about relay sign-in (T795)"
# ============================================================================
# A build with no Google OAuth client id baked in cannot start a relay sign-in
# at all; the machine chooser says so rather than offering a dead button (T747).
# Every delivered Windows build was in that state for months and no delivery log
# mentioned it once, because the id is build configuration - so a delivery that
# silently disabled sign-in and one that enabled it produced identical output.
#
# The arms below are about the REPORT. The comparator itself has its teeth in
# arms A36-A48 of upgrade-staleness.ps1, where a mismatch can be constructed:
# here the delivered file is by definition the copy of the staged one, so a
# forced disagreement would have to be faked rather than measured.
. (Join-Path $Repo 'scripts\delivery-version.ps1')
$stagedBake = (Resolve-GhozttyExeCommit -Exe (Join-Path $Staging 'bin\ghoztty.exe')).SignIn
$r = Invoke-Deliver -Extra @{ AcceptZipShape = $true }
AssertEq "F2 the delivery still succeeds" 0 $r.Code
# The invariant that holds whatever staging happens to carry, and the one thing
# that was missing for months: a delivery is never SILENT about sign-in. Which
# of the three sentences it prints is asserted below, against the state the
# staged binary actually reports - a staging prefix built before T795 prints no
# line of its own and must read as unreported, not as broken.
Assert "F1 the run says something about sign-in, in one of the three known phrasings ($(Format-SignInBake $stagedBake))" `
    ($r.Text -match 'sign-in configured|NO google client id baked in|sign-in unreported by the staged exe')
if ($stagedBake.Known -and -not $stagedBake.Configured) {
    # Today's real state on this box: no google-client-id.txt exists, so the
    # warning is what a human would need to see to know sign-in is off.
    Assert "F3 a build that cannot sign in WARNS, in words that name the fix" `
        ($r.Text -match 'NO google client id baked in' -and $r.Text -match 'relay sign-in will be unavailable')
} elseif ($stagedBake.Configured) {
    Assert "F3 a configured build names the id it is shipping" `
        ($r.Text -match [regex]::Escape($stagedBake.ClientId))
    Assert "F3b and every verified location reports it back" ($r.Text -match 'sign-in configured')
} else {
    Assert "F3 a pre-T795 staging build says it cannot be checked" `
        ($r.Text -match 'sign-in unreported by the staged exe')
}

# ============================================================================
""
"== G: the audit - what is in those locations RIGHT NOW (T727)"
# ============================================================================
#
# Everything above verifies a DELIVERY. On 2026-08-10 both portable locations
# held a DEBUG ghoztty.exe beside a release ghoztty.com for seventeen hours
# between deliveries, and the only way to find out was to read file sizes by
# hand. These arms are about the read-only pass that answers that question, and
# the first thing they have to prove is that it is genuinely read-only.

function Invoke-Audit {
    param([hashtable]$Extra = @{})
    if (-not $Extra.ContainsKey('ZipPath')) { $Extra = $Extra + @{ ZipPath = $zipPath } }
    $out = & $deliver -VerifyOnly -Targets @($p1, $p2) -LooseAgentDir $shareRoot @Extra *>&1 |
        ForEach-Object { "$_" }
    return @{ Code = $LASTEXITCODE; Text = ($out -join "`n"); Last = @($out)[-1] }
}
function Get-TreeShape([string]$Dir) {
    return @(Get-ChildItem -LiteralPath $Dir -Recurse -File -ErrorAction SilentlyContinue |
        ForEach-Object { "$($_.FullName)|$($_.Length)|$($_.LastWriteTimeUtc.Ticks)" } | Sort-Object)
}

$before = Get-TreeShape $root
$r = Invoke-Audit
$after = Get-TreeShape $root
AssertEq "G1 an audit of locations that agree exits 0" 0 $r.Code
Assert "G2 and says so on its last line" ($r.Last -like 'AUDIT OK:*')
Assert "G3 it wrote NOT ONE BYTE - same files, same lengths, same mtimes" `
    ((Compare-Object $before $after -SyncWindow 4096).Count -eq 0)
Assert "G4 it read the published zip against the manifest rule" ($r.Text -match 'none the manifest excludes')

# An unreachable location is a SKIP, exactly as it is for a delivery: a sleeping
# NAS must not read as a wrong build.
$out = & $deliver -VerifyOnly -Targets @((Join-Path $root 'no-such-place')) -LooseAgentDir '' -NoZip *>&1 |
    ForEach-Object { "$_" }
$code = $LASTEXITCODE
AssertEq "G5 an unreachable location exits 0" 0 $code
Assert "G6 and never claims OK" (@($out)[-1] -like 'AUDIT SKIPPED:*')

# D1's state, found BETWEEN deliveries instead of during one.
$goodExe = Join-Path $p2 'ghoztty.exe'
$stash = Join-Path $root 'good-ghoztty.exe'
Copy-Item -LiteralPath $goodExe $stash -Force
Copy-Item -LiteralPath (Join-Path $DebugBin 'ghoztty.exe') $goodExe -Force
$r = Invoke-Audit
AssertEq "G7 a Debug exe sitting in a location FAILS the audit" 1 $r.Code
Assert "G8 naming the location and what gave it away" `
    ($r.Text -match [regex]::Escape($p2) -and $r.Text -match 'PE subsystem .*Debug build')
Assert "G9 and says so on its last line" ($r.Last -like 'AUDIT FAILED:*')
Copy-Item -LiteralPath $stash $goodExe -Force

# The stricter question, asked on purpose: these bits are not that commit.
$r = Invoke-Audit -Extra @{ ExpectedCommit = 'deadbee' }
AssertEq "G10 -ExpectedCommit fails locations that do not carry it" 1 $r.Code
Assert "G11 naming the commit it found instead" ($r.Text -match 'reports \+[0-9a-f]{7,} but \+deadbee is expected')

# A published archive carrying something the manifest excludes. Built by hand:
# the point is the audit's reading of an artifact, not a rebuild of one.
$badZip = Join-Path $root 'bad.zip'
Add-Type -AssemblyName System.IO.Compression.FileSystem -ErrorAction SilentlyContinue
$z = [IO.Compression.ZipFile]::Open($badZip, 'Create')
try {
    $null = [IO.Compression.ZipFileExtensions]::CreateEntryFromFile($z, $stash, 'Ghoztty/ghoztty.exe')
    $null = [IO.Compression.ZipFileExtensions]::CreateEntryFromFile($z, $stash, 'Ghoztty/ghoztty.pdb')
} finally { $z.Dispose() }
$r = Invoke-Audit -Extra @{ ZipPath = $badZip }
AssertEq "G12 a published zip shipping an excluded file FAILS" 1 $r.Code
Assert "G13 naming the file" ($r.Text -match 'ghoztty\.pdb')

# T2178: the .bak-* pile. 39 deliveries had stacked 6 GB beside the Desktop
# portable and on the NAS and nothing said so anywhere a person reads. Seed
# five fake generations (tiny files - the threshold is a parameter) and ask.
$pileDir = Join-Path $root 'pile\Ghoztty'
New-Item -ItemType Directory -Force -Path $pileDir | Out-Null
# A whole install (so the audit's own verdict is OK) minus p1's real backups.
Get-ChildItem -LiteralPath $p1 -File | Where-Object { $null -eq (Get-BackupGeneration $_.Name) } |
    ForEach-Object { Copy-Item -LiteralPath $_.FullName (Join-Path $pileDir $_.Name) -Force }
$auditScript = Join-Path $Repo 'scripts\deliver-audit.ps1'
foreach ($g in 1..5) {
    foreach ($n in @('ghoztty.exe', 'ghoztty-agent.exe')) {
        Set-Content -LiteralPath (Join-Path $pileDir "$n.bak-2026010$g-000000") ('x' * 2048) -Encoding ascii
    }
}
$pileBefore = Get-TreeShape $pileDir
$out = & $deliver -VerifyOnly -Targets @($pileDir) -LooseAgentDir '' -NoZip -BackupPileMB 0 *>&1 | ForEach-Object { "$_" }
$pileText = $out -join "`n"
Assert "G13a the audit reports the pile per location" ($pileText -match '10 file\(s\) / 5 generation\(s\)')
Assert "G13b with a BACKUP PILE line naming the one command that trims it" `
    ($pileText -match 'BACKUP PILE: .* -PruneOnly -PruneBackups 3 -Targets ')
Assert "G13c the pile is not a problem - the verdict is unchanged" (@($out)[-1] -like 'AUDIT OK:*')
Assert "G13d and the audit deleted nothing" ((Compare-Object $pileBefore (Get-TreeShape $pileDir) -SyncWindow 4096).Count -eq 0)
# Negative control: under the threshold there is no line to read.
$out = & $deliver -VerifyOnly -Targets @($pileDir) -LooseAgentDir '' -NoZip *>&1 | ForEach-Object { "$_" }
Assert "G13e under -BackupPileMB the BACKUP PILE line stays quiet" (-not (($out -join "`n") -match 'BACKUP PILE'))

# The unattended reader relays it - on the run that measures it AND on the
# cached path every later claim that day takes.
$pileWm = Join-Path $root 'pile-audit.json'
$out = & $auditScript -Repo $Repo -Watermark $pileWm -Targets @($pileDir) -LooseAgentDir '' -NoZip -BackupPileMB 0 *>&1 |
    ForEach-Object { "$_" }
Assert "G13f deliver-audit relays the BACKUP PILE line into the claim" (($out -join "`n") -match 'BACKUP PILE: ')
$out = & $auditScript -Repo $Repo -Watermark $pileWm -Targets @($pileDir) -LooseAgentDir '' -NoZip -BackupPileMB 0 *>&1 |
    ForEach-Object { "$_" }
Assert "G13g and repeats it from the watermark on the already-run-today path" `
    ((($out -join "`n") -match 'already run today') -and (($out -join "`n") -match 'BACKUP PILE: '))

# The trim it offers: -PruneOnly keeps the newest N generations and touches
# nothing else; without -PruneBackups it refuses rather than guess a number.
$out = & $deliver -PruneOnly -Targets @($pileDir) -LooseAgentDir '' -NoZip *>&1 | ForEach-Object { "$_" }
AssertEq "G13h -PruneOnly without -PruneBackups refuses" 2 $LASTEXITCODE
$out = & $deliver -PruneOnly -PruneBackups 2 -DryRun -Targets @($pileDir) -LooseAgentDir '' -NoZip *>&1 | ForEach-Object { "$_" }
Assert "G13i a -DryRun prune deletes nothing" ((Compare-Object $pileBefore (Get-TreeShape $pileDir) -SyncWindow 4096).Count -eq 0)
$out = & $deliver -PruneOnly -PruneBackups 2 -Targets @($pileDir) -LooseAgentDir '' -NoZip *>&1 | ForEach-Object { "$_" }
AssertEq "G13j -PruneOnly -PruneBackups 2 exits 0" 0 $LASTEXITCODE
$left = @(Get-ChildItem -LiteralPath $pileDir -File | ForEach-Object { Get-BackupGeneration $_.Name } |
    Where-Object { $null -ne $_ } | Sort-Object -Unique)
Assert "G13k it kept exactly the newest two generations ($($left -join ','))" `
    ($left.Count -eq 2 -and $left -contains '20260105-000000' -and $left -contains '20260104-000000')
Assert "G13l and left the install itself alone" (Test-Path -LiteralPath (Join-Path $pileDir 'ghoztty.exe'))

# The unattended reader. It is the half that matters: a flag nobody invokes is
# not an improvement over reading file sizes by hand.
$auditScript = Join-Path $Repo 'scripts\deliver-audit.ps1'
$wm = Join-Path $root 'deliver-audit.json'
$out = & $auditScript -Repo $Repo -Watermark $wm -Targets @($p1, $p2) -LooseAgentDir $shareRoot `
    -ZipPath $zipPath *>&1 | ForEach-Object { "$_" }
$code = $LASTEXITCODE
AssertEq "G14 the unattended reader exits 0 over a clean audit" 0 $code
Assert "G15 and reports the verdict in one line" (($out -join "`n") -match 'DELIVER AUDIT ok')
Assert "G16 leaving a verdict a reader that never runs the audit can read" (Test-Path -LiteralPath $wm)
$wmObj = Get-Content -LiteralPath $wm -Raw | ConvertFrom-Json
AssertEq "G17 the watermark records the result" 'ok' ([string]$wmObj.result)
$out2 = & $auditScript -Repo $Repo -Watermark $wm -Targets @($p1, $p2) -LooseAgentDir $shareRoot `
    -ZipPath $zipPath *>&1 | ForEach-Object { "$_" }
Assert "G18 a second call the same day is a no-op, so the claim pays once" (($out2 -join "`n") -match 'already run today')

# And the reader's teeth: a wrong location is reported, and -Strict is how a
# caller that WANTS to fail over it asks.
Copy-Item -LiteralPath (Join-Path $DebugBin 'ghoztty.exe') $goodExe -Force
$out = & $auditScript -Repo $Repo -Watermark $wm -Force -Strict -Targets @($p1, $p2) `
    -LooseAgentDir $shareRoot -ZipPath $zipPath *>&1 | ForEach-Object { "$_" }
$code = $LASTEXITCODE
AssertEq "G19 -Strict exits 1 over a wrong location" 1 $code
Assert "G20 and names what is wrong, not just a count" (($out -join "`n") -match 'PE subsystem')
$wmObj = Get-Content -LiteralPath $wm -Raw | ConvertFrom-Json
AssertEq "G21 the watermark says wrong, for the health line to read" 'wrong' ([string]$wmObj.result)
Copy-Item -LiteralPath $stash $goodExe -Force

# The health line is where a reader who is not a turn sees it (T727).
$env:GHOZTTY_LOOP_LANE = $savedLane
$hOut = & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $Repo 'scripts\go-loop-health.ps1') `
    -Repo $Repo -DeliverWatermark $wm -NoPaneProbe *>&1 | ForEach-Object { "$_" }
$env:GHOZTTY_LOOP_LANE = 'a'
Assert "G22 go-loop-health reports deliver=wrong from that watermark" (($hOut -join "`n") -match 'deliver=wrong\(\d+\)')

# ============================================================================
""
"== H: the per-location AGENT read-back, with live teeth (T785)"
# ============================================================================
#
# T281 made a delivery read the agent back in every location it reached, and the
# branch that matters there - the file is present and it is ANOTHER BUILD - had
# no live control: every run that exercised it agreed with itself, because the
# only agent in the sandbox was the one the copy had just put there. The pure
# comparator (Test-AgentStampsMatch, arm A-level) proves the string compare, and
# proves nothing about the wiring around it.
#
# The state cannot be SEEDED, because the copy overwrites the destination before
# the verify runs. It can be PINNED, and that is the real shape anyway: on
# 2026-07-20 an upgrade's agent swap was skipped, a months-old agent stayed on
# disk, and the run reported OK (upgrade-staleness.ps1 section E). Holding the
# destination open with FileShare.Read makes both halves of Copy-DeliveredFile
# fail - the overwrite and the move-aside fallback - which is exactly a copy that
# did not happen, while leaving the image launchable so the read-back gets a real
# stamp out of a real, differently-built agent.
#
# The pair is what gives the branch teeth: the SAME mechanical copy failure with
# a stale agent pinned FAILS naming both stamps, and with the staged agent pinned
# passes the stamp check - so the verdict is the read-back's doing and not a side
# effect of the failed copy.

$stagedAgent = Join-Path $Staging 'bin\ghoztty-agent.exe'
$staleAgent = Join-Path $DebugBin 'ghoztty-agent.exe'
$p2Agent = Join-Path $p2 'ghoztty-agent.exe'
$stagedStamp = (Resolve-GhozttyAgentStamp -Exe $stagedAgent).Stamp
$staleStamp = if (Test-Path -LiteralPath $staleAgent) { (Resolve-GhozttyAgentStamp -Exe $staleAgent).Stamp } else { '' }
Assert "H1 the staged agent reports a stamp ('$stagedStamp')" ($stagedStamp -match '^(dev|\d{8}-[0-9a-f]{7,40})$')

function Lock-ForReading([string]$Path) {
    return [IO.File]::Open($Path, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::Read)
}

if (-not $staleStamp -or (Test-AgentStampsMatch $staleStamp $stagedStamp)) {
    # The stand-in has to be a REAL agent of another build; there is no way to
    # fake a stamp, since it is printed by the binary itself. A box whose debug
    # and release trees were built from the same source has none, and saying so
    # is the honest answer - a fabricated one would be the defect this section
    # exists to remove.
    "  SKIP H2-H13: no second agent build on this box to stand in for a stale one" +
        " (debug '$staleStamp' vs staged '$stagedStamp')"
    $script:skipped++
} else {
    Assert "H2 a real agent from another build is on hand to stand in for a stale one ('$staleStamp')" `
        (-not (Test-AgentStampsMatch $staleStamp $stagedStamp))

    # The control: a delivery that lands reads the agent back and names it.
    $r = Invoke-Deliver -Extra @{ NoZip = $true }
    AssertEq "H3 a delivery that lands succeeds" 0 $r.Code
    Assert "H4 and the agent read-back names the staged stamp in every location" `
        ($r.Text -match "ghoztty-agent\.exe reports $([regex]::Escape($stagedStamp))")

    # NEGATIVE CONTROL: the location keeps another build's agent, exactly as a
    # box whose swap was skipped does.
    Copy-Item -LiteralPath $staleAgent $p2Agent -Force
    $lock = Lock-ForReading $p2Agent
    try { $r = Invoke-Deliver -Extra @{ NoZip = $true } } finally { $lock.Close(); $lock.Dispose() }
    # H5 is the weak half on purpose: the refused copy alone would fail the run,
    # so the exit code says nothing about the read-back. H6/H7 carry the claim,
    # and the mutation run below is what proved the difference - blanking the
    # comparator leaves H5 and H10 green and takes H6, H7 and H14 red.
    AssertEq "H5 the pinned location fails the delivery (the refused copy alone would do that)" 1 $r.Code
    Assert "H6 THE POINT: the read-back names the stale stamp and the staged one" `
        ($r.Text -match "reports $([regex]::Escape($staleStamp)) but staging has $([regex]::Escape($stagedStamp))")
    Assert "H7 naming the location it is sitting in" `
        ($r.Text -match ([regex]::Escape($p2) + '\\ghoztty-agent\.exe reports'))
    Assert "H8 the stale bytes really were still there to be caught" `
        ((Get-FileHash -LiteralPath $p2Agent).Hash -eq (Get-FileHash -LiteralPath $staleAgent).Hash)
    Assert "H9 and the location that took the copy is not blamed for it" `
        (-not ($r.Text -match ([regex]::Escape($p1) + '\\ghoztty-agent\.exe reports')))
    Assert "H10 the verdict is DELIVER FAILED" ($r.Last -like 'DELIVER FAILED:*')

    # POSITIVE TWIN: same pinned file, same failed copy - but these bytes ARE the
    # staged build, so the stamp check must exonerate them. Without this arm H5
    # could be the copy failure talking.
    Copy-Item -LiteralPath $stagedAgent $p2Agent -Force
    $lock = Lock-ForReading $p2Agent
    try { $r = Invoke-Deliver -Extra @{ NoZip = $true } } finally { $lock.Close(); $lock.Dispose() }
    Assert "H11 the copy was refused the same way" ($r.Text -match 'ghoztty-agent\.exe could not be written')
    Assert "H12 but the stamp check clears a binary that IS the staged build" `
        (($r.Text -match "ghoztty-agent\.exe reports $([regex]::Escape($stagedStamp))") -and
         -not ($r.Text -match 'but staging has'))

    # The third outcome of the same read: a file under that name which is not a
    # program at all - a half-copied agent. It must be caught off its header
    # rather than by launching it (T1098's loader dialog).
    Set-Content -LiteralPath $p2Agent -Encoding ascii -Value 'this is not a program'
    $lock = Lock-ForReading $p2Agent
    try { $r = Invoke-Deliver -Extra @{ NoZip = $true } } finally { $lock.Close(); $lock.Dispose() }
    AssertEq "H13 the run fails with a non-program under the agent's name too" 1 $r.Code
    Assert "H14 saying it could not be asked its version, and why" `
        ($r.Text -match 'ghoztty-agent\.exe could not be asked its version')

    # And the location recovers the moment the pin is gone: the failures above
    # are about the bytes on disk, not about a sandbox this section broke.
    $r = Invoke-Deliver -Extra @{ NoZip = $true }
    AssertEq "H15 the next delivery repairs the location" 0 $r.Code
    Assert "H16 and the staged agent really is the one on disk now" `
        ((Get-FileHash -LiteralPath $p2Agent).Hash -eq (Get-FileHash -LiteralPath $stagedAgent).Hash)

    # T1603: the share's LOOSE agent, the one bootstrap.ps1 and the watcher
    # fetch. Its read-back used to sit inside the copy-succeeded branch, so the
    # one path that leaves a stale binary there - a copy that could not land -
    # was also the one path that never asked what was there. Same pin, same
    # pair: stale pinned must name both stamps, staged pinned must clear.
    $looseAgent = Join-Path $shareRoot 'ghoztty-agent.exe'
    Copy-Item -LiteralPath $staleAgent $looseAgent -Force
    $lock = Lock-ForReading $looseAgent
    try { $r = Invoke-Deliver -Extra @{ NoZip = $true } } finally { $lock.Close(); $lock.Dispose() }
    Assert "H16a the loose agent's copy was refused" `
        ($r.Text -match ([regex]::Escape($looseAgent) + ' could not be written'))
    Assert "H16b THE POINT: the loose read-back still names the stale stamp and the staged one" `
        ($r.Text -match ([regex]::Escape($looseAgent) + " reports $([regex]::Escape($staleStamp)) but staging has $([regex]::Escape($stagedStamp))"))
    Assert "H16c the stale loose bytes really were still there to be caught" `
        ((Get-FileHash -LiteralPath $looseAgent).Hash -eq (Get-FileHash -LiteralPath $staleAgent).Hash)
    AssertEq "H16d and the run fails" 1 $r.Code
    Copy-Item -LiteralPath $stagedAgent $looseAgent -Force
    $lock = Lock-ForReading $looseAgent
    try { $r = Invoke-Deliver -Extra @{ NoZip = $true } } finally { $lock.Close(); $lock.Dispose() }
    Assert "H16e with the staged build pinned instead, the read-back clears it" `
        (($r.Text -match ([regex]::Escape($looseAgent) + ' could not be written')) -and
         -not ($r.Text -match 'but staging has'))
    $r = Invoke-Deliver -Extra @{ NoZip = $true }
    AssertEq "H16f and the loose location recovers once unpinned" 0 $r.Code

    # The AUDIT half (T727) reads the same binary with a different yardstick -
    # the locations against each other, with no staging in the picture - and that
    # comparison had no live control either.
    Copy-Item -LiteralPath $staleAgent $p2Agent -Force
    $r = Invoke-Audit
    AssertEq "H17 an audit of locations whose agents disagree FAILS" 1 $r.Code
    Assert "H18 naming the stamp it found and the one the others carry" `
        ($r.Text -match ('ghoztty-agent\.exe reports ' + [regex]::Escape($staleStamp) + ' but .+ has ' + [regex]::Escape($stagedStamp)))
    Copy-Item -LiteralPath $stagedAgent $p2Agent -Force
    $r = Invoke-Audit
    AssertEq "H19 and agrees again once the location is repaired" 0 $r.Code
    Assert "H20 reporting the one agent stamp every location shares" `
        ($r.Text -match ("ghoztty-agent\.exe $([regex]::Escape($stagedStamp)) in \d+ location"))

    # T1604: -AppOnly ships no agent, so a location keeping another build's agent
    # is LEFT that way - and must be SAID, on the verdict line, never failed.
    Copy-Item -LiteralPath $staleAgent $p2Agent -Force
    $r = Invoke-Deliver -Extra @{ AppOnly = $true; NoZip = $true }
    AssertEq "H21 -AppOnly beside another build's agent still delivers the app" 0 $r.Code
    Assert "H22 THE POINT: the run names the stale agent it left beside the new app, and staging's" `
        ($r.Text -match ([regex]::Escape($p2) + ' keeps ghoztty-agent\.exe ' + [regex]::Escape($staleStamp) +
            ' beside the new app, but staging''s agent is ' + [regex]::Escape($stagedStamp)))
    Assert "H23 on the verdict line, not only mid-run" (($r.Last -like 'DELIVER OK:*') -and ($r.Last -match '1 warning\(s\)'))
    Assert "H24 and -AppOnly really did leave the stale bytes in place" `
        ((Get-FileHash -LiteralPath $p2Agent).Hash -eq (Get-FileHash -LiteralPath $staleAgent).Hash)
    Copy-Item -LiteralPath $stagedAgent $p2Agent -Force
    $r = Invoke-Deliver -Extra @{ AppOnly = $true; NoZip = $true }
    Assert "H25 POSITIVE TWIN: the same run over the staged agent warns about nothing" `
        (($r.Last -like 'DELIVER OK:*') -and ($r.Last -notmatch 'warning') -and -not ($r.Text -match 'keeps ghoztty-agent'))
}

# ============================================================================
"== I: the portable locations hold PUBLISHED releases only (T1221)"
# ============================================================================
#
# D85 settled that the user's terminal only runs something that was actually
# published; T1221 asks the same of the Desktop portable and the share, whose
# zip is the thing a stranger downloads. The rule is a refusal plus an audit,
# and both have to be seen saying no.

. (Join-Path $Repo 'scripts\install-ownership.ps1')
. (Join-Path $Repo 'scripts\delivery-version.ps1')
$realDesk = 'D:\Users\David\Desktop\Ghoztty-portable-x64\Ghoztty'
$realZip = '\\homeassistant\share\ghoztty-windows\Ghoztty-portable-x64.zip'
Assert "I1 the Desktop portable is a published-only path" (Test-IsPublishedOnlyPath $realDesk)
Assert "I2 so is the share's download, spelled in any case" (Test-IsPublishedOnlyPath $realZip.ToUpperInvariant())
Assert "I3 a sandbox is not" (-not (Test-IsPublishedOnlyPath $p1))
Assert "I4 nor is a sibling that merely shares the prefix" (-not (Test-IsPublishedOnlyPath 'D:\Users\David\Desktop\Ghoztty-portable-x64-old'))
$pubSet = @(Get-DeliveryFileSet -Published)
Assert "I5 the published set is what a release zip carries: no .pdb" (-not ($pubSet | Where-Object { $_ -like '*.pdb' }))
Assert "I6 and still the .com and the agent" ($pubSet -contains 'ghoztty.com' -and $pubSet -contains 'ghoztty-agent.exe')

# The refusal, with a DryRun on top: if the gate were broken a dry run still
# writes nothing, so proving it can never touch the real portable.
$out = & $deliver -Staging $Staging -Targets @($realDesk) -LooseAgentDir '' -NoZip -DryRun *>&1 | ForEach-Object { "$_" }
$code = $LASTEXITCODE
AssertEq "I7 a repo build aimed at the Desktop portable is REFUSED" 3 $code
Assert "I8 naming the rule and the way to ship a release" ((($out -join "`n") -match 'published releases only') -and (($out -join "`n") -match '-FromRelease'))
$out = & $deliver -Staging $Staging -Targets @($p1) -LooseAgentDir '' -ZipPath $realZip -DryRun *>&1 | ForEach-Object { "$_" }
AssertEq "I9 so is one that would only replace the share's zip" 3 $LASTEXITCODE

# The audit's half: the build the locations agree on must be a published one.
$held = (Resolve-GhozttyExeCommit -Exe (Join-Path $p1 'ghoztty.exe')).Commit
$r = Invoke-Audit @{ PublishedCommits = @('0000000000000000000000000000000000000000=win-v0.0.0') }
AssertEq "I10 an audit of an UNPUBLISHED build FAILS" 1 $r.Code
Assert "I11 saying it is not a published release" ($r.Text -match 'is not a published release')
$r = Invoke-Audit @{ PublishedCommits = @("$held=win-v9.9.9") }
AssertEq "I12 and passes once a release carries that commit" 0 $r.Code
Assert "I13 naming the release" ($r.Text -match 'is the published release win-v9\.9\.9')

# End to end from a real release, when GitHub can be asked.
$ghOk = $false
try { $null = & gh release list --repo dzearing/ghoztty --limit 1 2>$null; $ghOk = ($LASTEXITCODE -eq 0) } catch { }
if (-not $ghOk) {
    "  SKIP I14-I18 (gh cannot list releases on this box)"
    $script:skipped++
} else {
    $r = Invoke-Deliver @{ FromRelease = 'latest' }
    AssertEq "I14 -FromRelease latest delivers" 0 $r.Code
    # T3297: a red I14 used to say only "got '2'" - the ABORT line naming why
    # was swallowed with the rest of the delivery's output. Show its tail.
    if ($r.Code -ne 0) { @($r.Text -split "`n" | Select-Object -Last 12) | ForEach-Object { "      | $_" } }
    Assert "I15 publishing the release's own zip verbatim" ($r.Text -match 'published the release asset verbatim')
    $zn = @(Get-ZipNames $zipPath)
    Assert "I16 so the share's download carries no repo-only file" (-not ($zn | Where-Object { $_ -like '*ghostty-vt.dll' -or $_ -like '*.pdb' }))
    $rel = $r.Text -match '== release (win-v\S+)'
    $tagName = if ($rel) { $Matches[1] } else { '' }
    $relCommit = (& git -C $Repo ls-remote --tags origin "refs/tags/$tagName^{}" 2>$null | Select-Object -First 1) -replace '\s.*$', ''
    if (-not $relCommit) { $relCommit = (& git -C $Repo ls-remote --tags origin "refs/tags/$tagName" 2>$null | Select-Object -First 1) -replace '\s.*$', '' }
    Assert "I17 the delivered exe is the release's commit ($tagName)" (Test-CommitsMatch (Resolve-GhozttyExeCommit -Exe (Join-Path $p1 'ghoztty.exe')).Commit $relCommit)
    $r = Invoke-Audit @{ PublishedCommits = @("$relCommit=$tagName") }
    AssertEq "I18 and the audit, held to the published file set, is green over it" 0 $r.Code
}

# ============================================================================
$env:GHOZTTY_LOOP_LANE = $savedLane
if (-not $Keep) { Remove-Item -Recurse -Force $root -ErrorAction SilentlyContinue }

# A clean green FULL run stamps the covered files (T783) so scripts\guard-due.ps1
# can answer "has anybody proved the delivery still measures what it claims,
# against the code as it now stands?". Red leaves the stamp alone, and so does
# -PureOnly, which exits above without ever having run a delivery.
Complete-TestBody  # T1039: before the stamp, a child process that reads this run's state
if ($script:failures -eq 0 -and $script:skipped -eq 0) {
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $Repo 'scripts\guard-due.ps1') `
        update -Guard deliver-verify -Repo $Repo 2>&1 | ForEach-Object { "  $_" }
}

""
Write-TestVerdict -Pass $script:passes -Fail $script:failures -Skipped $script:skipped
