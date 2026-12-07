# Every release ships Windows too, and ships BOTH Windows artifacts (T38).
#
# Before this, the Windows terminal was published by hand from this box (an
# on-box packaging script, retired in T1328) and the macOS app was published by
# a tag push. The two drifted exactly as far as you would expect: the Mac
# channel was at v1.28.0 and the Windows channel at win-v1.4.1 - 24 releases
# where a Windows user saw nothing. So the artifacts are now built by
# .github/workflows/release-windows.yml on a tag push, and that is the ONLY
# place a release is built: the on-box publisher only pushes the tag.
#
# What this asserts, in the order the release actually happens:
#
#   A  pure/static: the tag trigger cannot diverge from release.yml, the tag
#      the workflow publishes is the one the app's update check scans for,
#      and the artifact NAMES agree across the places that write them
#      (workflow, shared script, build-msi.sh). A release has exactly ONE
#      definition (T1328): nothing on this box packages one, and the on-box
#      publisher - which only pushes the tag - PARSES: a UTF-8 em dash in a
#      BOM-less .ps1 decodes to a cp1252 smart quote under PS 5.1 and closed a
#      string, which made the old publish script unparseable under
#      `powershell -File` until T38. A parse gate is the only thing that
#      catches that.
#   B  live packaging: the FILEVERSION rule has exactly one live definition
#      (asked of build-msi.sh through Git Bash; the msitools-local image only
#      under -RequireDocker or when there is no bash, T1329), and the portable
#      ZIP really contains the MSI's payload under a single Ghoztty/ root, twin
#      included (ZIP half - needs only bash + python3, so it runs here).
#   C  the documented process points at the automated one.
#   H  Ghoztty-Setup-<version>-x64.exe ships beside the MSI and carries THE
#      published portable ZIP, built after it from the signed payload (T2198,
#      T4162); a real setup is built around a fixture package here and the
#      embed check is shown to fail.
#   (D, the on-box -DryRun publish end to end, went with that publish in T1328.)
#
# Read-only apart from zig-out artifact files and a temp dir; never launches
# the app, never publishes anything.
#
# isolation: none - no ghoztty binary is ever run here. The packaging sections
# BUILD artifacts and read their bytes back (entry sets, PE headers), which
# needs no endpoint at all; the CLI verbs that appear below are quoted inside
# comments explaining what a user's broken `ghoztty +list` looked like.
#
#   powershell -NoProfile -File test\win32\release-artifacts.ps1
param(
    [string]$Repo = 'D:\git\ghoztty',
    # Docker not running is a SKIP by default (section B is the only part
    # that needs it); -RequireDocker turns those skips into failures.
    [switch]$RequireDocker
)

# T2007: -Repo defaults to the literal checkout, so a bare run from another
# worktree (lane B) would grade lane A's files. The guard refuses that before
# the body reads anything, naming the -Repo to pass instead.
. (Join-Path $PSScriptRoot 'lib\CheckoutGuard.ps1')
# T1512: the shared scorer, so a run that unwinds neither prints a pass nor
# stamps its three guards.
. (Join-Path $PSScriptRoot 'lib\TestScore.ps1')

$ErrorActionPreference = 'Continue'
$script:failures = 0
$script:passes = 0
$script:skipped = 0

function Assert($name, $cond) {
    if ($cond) { "  PASS $name"; $script:passes++ } else { "  FAIL $name"; $script:failures++ }
}
function AssertEq($name, $expected, $actual) {
    if ($expected -eq $actual) { "  PASS $name"; $script:passes++ }
    else { "  FAIL $name (expected '$expected', got '$actual')"; $script:failures++ }
}
function Skip($name, $why) {
    if ($RequireDocker) { "  FAIL $name ($why)"; $script:failures++ }
    else { "  SKIP $name ($why)"; $script:skipped++ }
}

$wf = Get-Content -LiteralPath (Join-Path $Repo '.github\workflows\release-windows.yml') -Raw
$macWf = Get-Content -LiteralPath (Join-Path $Repo '.github\workflows\release.yml') -Raw
$shared = Get-Content -LiteralPath (Join-Path $Repo 'dist\windows-installer\build-release-artifacts.sh') -Raw
$zipSh = Get-Content -LiteralPath (Join-Path $Repo 'dist\windows-installer\build-portable-zip.sh') -Raw
$msiSh = Get-Content -LiteralPath (Join-Path $Repo 'dist\windows-installer\build-msi.sh') -Raw
# The on-box publisher. Since T1328 it is the ONLY one, and it builds nothing.
$retiredPath = Join-Path $Repo 'scripts\publish-windows-release.ps1'
$ps1Path = Join-Path $Repo 'scripts\publish-windows-tag.ps1'
$ps1 = Get-Content -LiteralPath $ps1Path -Raw
$ps1Code = ($ps1 -split "`n" | Where-Object { $_ -notmatch '^\s*#' }) -join "`n"

# ============================================================================
"== A: the release cannot ship one platform (pure)"
# ============================================================================

# A1-A2: the Windows triggers are the macOS triggers PLUS win-v* (T577).
# Until the cutover a Windows release is cut as its own win-v tag on the
# Windows branch (main's tree cannot build one); at the cutover the shared v*
# pattern takes over with nothing rewired. A dropped v* is how "every release
# ships Windows" quietly breaks at the cutover; a dropped win-v* breaks it
# today. A stricter macOS-side pattern is the same disease in the other
# direction, hence per-pattern containment rather than string equality.
function Get-TagPatterns($yaml) {
    $m = [regex]::Match($yaml, '(?ms)^on:.*?tags:\s*\r?\n((?:\s*-\s*"[^"]+"\r?\n)+)')
    if (-not $m.Success) { return @() }
    return @([regex]::Matches($m.Groups[1].Value, '-\s*"([^"]+)"') |
        ForEach-Object { $_.Groups[1].Value })
}
$winTags = Get-TagPatterns $wf
$macTags = @(Get-TagPatterns $macWf)
Assert "A1 release.yml has a tag trigger" ($macTags.Count -gt 0)
foreach ($t in $macTags) {
    Assert "A2 Windows trigger carries macOS pattern '$t'" ($winTags -contains $t)
}
Assert "A2b Windows trigger carries win-v*" ($winTags -contains 'win-v*')

# A3-A4: a tag that is not X.Y.Z must fail loudly, not be skipped. The
# version comes from the tag with BOTH shapes normalized: win- stripped
# first, then v -- one combined substitution leaves `win-v1.31.0` untouched
# (the prefix `refs/tags/v` never matches it) and fails the X.Y.Z regex over
# a version that was never malformed.
Assert "A3 non-X.Y.Z tag is an error, not a skip" ($wf -match '::error::Version must be X\.Y\.Z')
Assert "A4 the version is taken from the tag" (
    ($wf -match 'TAG_NAME=\$\{GITHUB_REF#refs/tags/\}') -and
    ($wf -match 'VERSION=\$\{TAG_NAME#win-\}') -and
    ($wf -match 'VERSION=\$\{VERSION#v\}'))

# A5-A6: the tag it publishes is the one installed builds look for. This is a
# contract with shipped binaries (T24), not a naming preference.
$prefix = [regex]::Match(
    (Get-Content -LiteralPath (Join-Path $Repo 'src\apprt\win32\update_check.zig') -Raw),
    'pub const tag_prefix = "([^"]+)"').Groups[1].Value
AssertEq "A5 update_check scans win-v" 'win-v' $prefix
Assert "A6 the workflow publishes that prefix" ($wf -match ('TAG=' + [regex]::Escape($prefix) + '\$VERSION'))
Assert "A7 published with --latest=false (Mac latest flow untouched)" ($wf -match '--latest=false')

# A8-A11: the artifact names. The writers that remain, one convention:
# version + arch.
Assert "A8 workflow names both artifacts"  (($wf -match 'Ghoztty-\$VERSION-x64\.msi') -and ($wf -match 'Ghoztty-portable-\$VERSION-x64\.zip'))
Assert "A9 shared script names both"       (($shared -match 'Ghoztty-\$SEMVER-x64\.msi') -and ($shared -match 'Ghoztty-portable-\$SEMVER-x64\.zip'))
Assert "A11 build-msi.sh default matches"  ($msiSh -match 'Ghoztty-\$SEMVER-x64\.msi')

# A10, A12, A13: ONE definition of how a release is produced (T1328). There used
# to be two - the workflow, and an on-box script that packaged inside the
# msitools Docker image - and only the first ever ran, so the second could rot
# silently. Now the retired script is absent, the workflow runs the shared
# script, and no script on this box runs it (or Docker) to package a release.
Assert "A10 the on-box packaging publisher is retired" (-not (Test-Path -LiteralPath $retiredPath))
Assert "A12 workflow runs the shared script" ($wf -match 'build-release-artifacts\.sh')
$packagingRun = 'bash[^\r\n]*build-release-artifacts\.sh|build-release-artifacts\.sh[''"]?\s+--'
# Positive control: the retired publisher's own call line is what A13 exists to
# refuse, so the pattern has to match it, or a green A13 says nothing.
Assert "A13a the pattern catches the retired publisher's packaging call" (
    'Invoke-InImage bash dist/windows-installer/build-release-artifacts.sh --skip-build `' -match $packagingRun)
$onBoxPackagers = @(Get-ChildItem -LiteralPath (Join-Path $Repo 'scripts') -Filter '*.ps1' -File | Where-Object {
        $code = ((Get-Content -LiteralPath $_.FullName) | Where-Object { $_ -notmatch '^\s*#' }) -join "`n"
        # An INVOCATION (bash ... or the script followed by its flags), not a
        # mention: guard-due.ps1 lists the path as a file its rows cover.
        $code -match $packagingRun
    } | ForEach-Object { $_.Name })
Assert "A13 no on-box script runs the release packaging (found: $($onBoxPackagers -join ', '))" ($onBoxPackagers.Count -eq 0)
Assert "A13b the on-box publisher builds and packages nothing" (
    ($ps1Code -notmatch '\bdocker\b') -and ($ps1Code -notmatch 'zig build') -and ($ps1Code -notmatch 'gh release (create|upload)'))

# A14-A15: the agent sibling ships in BOTH layouts (T89h). The MSI has
# enforced this since T89h; the ZIP is new and needs the same gate.
Assert "A14 portable ZIP requires the agent" ($zipSh -match 'ghoztty-agent\.exe not found|must carry the session-persistence agent')
Assert "A15 portable ZIP requires the terminfo sentinel" ($zipSh -match 'ghostty\.terminfo')

# A14a-A14b2: the MSI side of the same rule, which the comment above has
# asserted in prose since T89h while nothing checked it (T913). The release the
# in-app updater installs is now the ONLY route an agent fix takes to the user -
# the morning refresh that used to swap the app in place was retired by D85 -
# so "the package carries a matching agent" stopped being a packaging nicety
# and became the thing that decides whether a landed agent fix ever arrives.
# Two ways it can fail, one assert each:
Assert "A14a MSI requires the agent" (
    $msiSh -match 'must carry the session-persistence agent')
# ...and if the agent has no File-table version, Windows Installer falls back to
# the created/modified-date rule and can leave LAST release's agent beside a
# fresh app - a user who updates to get an agent fix then runs the old agent,
# with nothing anywhere saying so. Same row as its two siblings, same reason.
Assert "A14b2 MSI versions the agent like its siblings" (
    $msiSh -match 'want = \{[^}]*"ghoztty-agent\.exe": 0')

# A14b-A15c: the console twin ships in BOTH layouts too (T1052). It did not,
# for as long as either artifact has existed: `ghoztty.com` is the binary a
# shell actually runs (PATHEXT prefers .COM, and the GUI ghoztty.exe is not
# waited for), so every downloaded install answered `ghoztty +list` with
# silence while every install this repo's own delivery script made was whole.
# These are text assertions on the two build scripts, so they hold on a box
# with no Docker and no zig-out - which is exactly the box the gap survived on.
Assert "A14b portable ZIP stages the console twin" ($zipSh -match 'cp "\$COM_EXE" "\$ROOT/ghoztty\.com"')
Assert "A14c portable ZIP requires the console twin" ($zipSh -match 'COM_EXE" \]\] \|\|')
Assert "A14d portable ZIP validates the packaged twin is console-subsystem" (
    ($zipSh -match 'Ghoztty/ghoztty\.com') -and ($zipSh -match 'subsystem != 3'))
# T2071: the MSI no longer CARRIES the twin (a second 20 MB copy of one header
# word); it DERIVES it at install time, and build-msi.sh's read-back refuses a
# package that carries it again. Installed result unchanged: ghoztty.com beside
# ghoztty.exe, which install-walkthrough.ps1 asserts on a real install.
Assert "A15b MSI does not carry the console twin" ($msiSh -notmatch 'emit_file_component\("", com_exe')
Assert "A15c MSI derives the console twin at install" (
    ($msiSh -match 'DllEntry="DeriveConsoleTwinCA"') -and
    ($msiSh -match '<Custom Action="DeriveConsoleTwin" Sequence="\d+">NOT REMOVE~="ALL"</Custom>'))

# A15g-A15i: the fallback OpenGL implementation ships in BOTH layouts (T1252).
# It is the difference between a remote machine where Ghoztty starts and one
# where it refuses, and it is invisible on every box that has working graphics -
# so both packagers REQUIRE it rather than shipping whatever happens to be in
# zig-out. B8/B9 below check the shape it lands in; these check it is not
# optional.
Assert "A15g portable ZIP requires the fallback OpenGL" (
    $zipSh -match 'gl/opengl32\.dll' -and $zipSh -match 'must carry the fallback OpenGL')
Assert "A15h MSI requires the fallback OpenGL" (
    $msiSh -match 'GL_DIR/opengl32\.dll' -and $msiSh -match 'must carry the fallback OpenGL')
Assert "A15i both ship its licence beside it" (
    ($zipSh -match 'LICENSE-Mesa\.txt') -and ($msiSh -match 'LICENSE-Mesa\.txt'))
# Unversioned in the File table meant Windows Installer fell back to the
# created/modified-date rule and could leave last release's CLI beside a fresh
# app. Since T2071 the twin has no File row at all - it is re-derived from the
# freshly installed exe on every install, repair and upgrade - and the version
# patch refuses a package that carries it again.
Assert "A15d MSI's version patch refuses a carried console twin" (
    ($msiSh -notmatch 'want = \{[^}]*"ghoztty\.com": 0') -and
    ($msiSh -match 'the File table carries ghoztty\.com again'))

# A16-A17: the parse gate, and the trap that made it necessary.
$errs = $null
$null = [System.Management.Automation.PSParser]::Tokenize($ps1, [ref]$errs)
Assert "A16 publish-windows-tag.ps1 parses under PS 5.1" (-not $errs -or $errs.Count -eq 0)
$nonAscii = @([regex]::Matches($ps1, '[^\x00-\x7F]'))
Assert "A17 publish-windows-tag.ps1 is ASCII (no BOM-less mojibake)" ($nonAscii.Count -eq 0)

# A18: -First on a native pipeline tears the command down mid-stream (go.md).
# Comment lines are stripped first - the script explains the trap in a
# comment, and matching that would fail the file for documenting itself.
Assert "A18 no Select-Object -First on a native pipeline" ($ps1Code -notmatch 'Select-Object -First')

# A19: no script on this box restates the yy.m.d.NN FILEVERSION rule (four
# private copies of a shared datum is how T257's rounding bug survived four
# scripts). The retired on-box packager used to ASK build-msi.sh for it; with it
# gone, build-msi.sh is the rule's only home and the on-box publisher must not
# grow a copy.
Assert "A19 the on-box publisher carries no FILEVERSION rule of its own" (
    ($ps1Code -notmatch 'windows-file-version') -and ($ps1Code -notmatch 'print-file-version'))

# A20-A22: what Apps & Features SHOWS is the marketing version, not the
# yy.m.dNN sequencing number (T1205). The user installed Ghoztty-1.35.0-x64.msi
# and Apps & Features read "26.8.3108" - a number that matches neither the file
# they downloaded, the website, nor the release tag, so "am I on the new build?"
# had no answer anywhere. ARPDISPLAYVERSION carries the release number, but
# Windows does NOT display it (T2168): RegisterProduct writes DisplayVersion
# from ProductVersion whatever the package says, and a win-v1.43.3 install
# read 26.10.2290. So Windows' own entry is hidden (A22b) and the package
# writes the entry a person sees, formatting ARPDISPLAYVERSION into it (A22c).
# Static because the live proof is the package read-back inside build-msi.sh
# itself (section B), which needs Docker, and scripts\arp-version-check.ps1
# against a real install; these keep the wiring from being deleted on a
# Docker-less box.
Assert "A20 MSI derives a display version from the release semver" `
    ($msiSh -match 'DISPLAY_VERSION="\$\{SEMVER:-\$PRODUCT_VERSION\}"')
Assert "A21 MSI sets ARPDISPLAYVERSION from it" `
    (($msiSh -match 'Property Id="ARPDISPLAYVERSION" Value="@DISPLAY_VERSION@"') -and
     ($msiSh -match 's/@DISPLAY_VERSION@/\$DISPLAY_VERSION/g'))
Assert "A22 MSI reads the display version back out of the compiled package" `
    ($msiSh -match 'ARPDISPLAYVERSION" not in props')
Assert "A22b MSI hides Windows' own Apps & Features entry, and reads the flag back" `
    (($msiSh -match 'Property Id="ARPSYSTEMCOMPONENT" Value="1"') -and
     ($msiSh -match 'props.get\("ARPSYSTEMCOMPONENT", ""\) != "1"'))
Assert "A22c MSI writes the listed entry under the ProductCode, showing ARPDISPLAYVERSION, and reads its rows back" `
    (($msiSh -match '<ComponentRef Id="C_ArpEntry"/>') -and
     ($msiSh -match 'Name="DisplayVersion" Value="\[ARPDISPLAYVERSION\]"') -and
     ($msiSh -match 'Uninstall\\\\\[ProductCode\]') -and
     ($msiSh -match '"DisplayVersion": "\[ARPDISPLAYVERSION\]"'))

# ============================================================================
"== B: packaging (the artifacts are really built and read back)"
# ============================================================================
$repoUnix = $Repo -replace '\\', '/'
$dockerUp = $false
$prev = $ErrorActionPreference
$ErrorActionPreference = 'SilentlyContinue'
docker info *> $null
$dockerUp = ($LASTEXITCODE -eq 0)
if ($dockerUp) {
    # `:latest` explicitly: docker 29.x stopped defaulting the tag for
    # `image inspect` (it still does for `run`), so the bare name reports the
    # image missing on a box that has it - which under -RequireDocker scores a
    # RED B1 instead of running the check. Measured 2026-08-21 on docker 29.7.2.
    docker image inspect msitools-local:latest *> $null
    $imageUp = ($LASTEXITCODE -eq 0)
} else { $imageUp = $false }
$ErrorActionPreference = $prev

# -- B1 (the FILEVERSION rule) runs below, once Get-BashPath exists: it needs
# bash and nothing else (T1329).

# -- B2-B4: the portable ZIP half. This needs bash + python3 and NOTHING else
# (build-portable-zip.sh says so in its own header, so it runs the same on a CI
# runner, on macOS and inside the msitools image) - yet until T1052 it was
# nested inside the Docker branch above, so on this box, where Docker is
# deliberately never started, the only check that reads a real artifact back
# was permanently SKIPped. That is how both artifacts shipped for months
# without ghoztty.com and nothing went red. Git Bash is the local runner;
# Docker is the fallback; a SKIP now means neither exists.
function Get-BashPath {
    foreach ($p in @('C:\Program Files\Git\bin\bash.exe', 'C:\Program Files (x86)\Git\bin\bash.exe')) {
        if (Test-Path -LiteralPath $p) { return $p }
    }
    $git = Get-Command git.exe -ErrorAction SilentlyContinue
    if ($git) {
        $cand = Join-Path (Split-Path (Split-Path $git.Source -Parent) -Parent) 'bin\bash.exe'
        if (Test-Path -LiteralPath $cand) { return $cand }
    }
    return $null
}
# The stock Windows `python3` is the Microsoft Store alias, which prints an ad
# and exits non-zero; the real interpreter here is usually named `python`. A
# one-line shim on PATH lets the unmodified build script run rather than
# teaching it about this box.
function ConvertTo-MsysPath([string]$Path) {
    # D:\a\b -> /d/a/b, which is what a Git Bash PATH entry and an exec target
    # both need. cygpath would do it, but it is one more process to find.
    $p = $Path -replace '\\', '/'
    if ($p -match '^([A-Za-z]):(.*)$') { return '/' + $Matches[1].ToLower() + $Matches[2] }
    return $p
}
function New-Python3Shim([string]$WorkDir) {
    $py = Get-Command python.exe -ErrorAction SilentlyContinue
    if (-not $py) { return $null }
    $shimDir = Join-Path $WorkDir 'shim'
    New-Item -ItemType Directory -Path $shimDir -Force | Out-Null
    $body = "#!/bin/sh`nexec `"" + (ConvertTo-MsysPath $py.Source) + "`" `"`$@`"`n"
    [IO.File]::WriteAllText((Join-Path $shimDir 'python3'), $body, (New-Object Text.UTF8Encoding $false))
    return $shimDir
}

# -- B1: the yy.m.d.NN rule has ONE live definition. The on-box script used
# to restate it in PowerShell; four private copies of a shared datum is how
# T257's rounding bug survived four scripts. So ask build-msi.sh for it.
#
# This needs bash, not wixl: `--print-file-version` answers and exits before
# build-msi.sh looks for a single msitools binary. Until T1329 it ran only
# inside the msitools-local Docker image, so on this box - where Docker is
# deliberately kept down - it was skipped on every run there has ever been,
# and that one skip is what kept the packaging stamp below out of reach. Git
# Bash is the local runner; the image is the fallback.
#
# Pinned to UTC on both routes: the container's `date` is UTC, and so is a CI
# runner's, while the host's local date only agrees with it for part of the
# day. Comparing the two made this assertion fail every evening after 17:00
# PDT against a version string that was perfectly correct (measured
# 2026-08-21 23:12 local: expected 26.8.21.7, got 26.8.22.7).
#
# -RequireDocker keeps its old meaning: the run is asked for BY the packaging
# row, so it goes through the image and fails without it, and only that run
# can write the packaging stamp locally (see the stamp policy at the bottom).
$bash = Get-BashPath
$b1InImage = $false
$printed = $null
if ($RequireDocker) {
    if ($imageUp) {
        $printed = (docker run --rm -v "${repoUnix}:/repo" -w /repo msitools-local `
                bash dist/windows-installer/build-msi.sh --print-file-version --build-num 7 |
            Select-Object -Last 1)
        $b1InImage = $true
    }
} elseif ($bash) {
    $printed = (& $bash -c "export TZ=UTC; cd '$repoUnix' && bash dist/windows-installer/build-msi.sh --print-file-version --build-num 7" 2>&1 |
        Select-Object -Last 1)
} elseif ($imageUp) {
    $printed = (docker run --rm -v "${repoUnix}:/repo" -w /repo msitools-local `
            bash dist/windows-installer/build-msi.sh --print-file-version --build-num 7 |
        Select-Object -Last 1)
    $b1InImage = $true
}
if ($null -eq $printed) {
    $b1Why = 'no Git Bash and no msitools-local image'
    if ($RequireDocker) {
        $b1Why = $(if (-not $dockerUp) { 'Docker is not running' } else { 'msitools-local image missing' })
    }
    Skip "B1 FILEVERSION single source" $b1Why
} else {
    $utc = (Get-Date).ToUniversalTime()
    $expect = "{0}.{1}.{2}.7" -f [int]$utc.ToString('yy'), [int]$utc.Month, [int]$utc.Day
    AssertEq "B1 FILEVERSION single source" $expect ([string]$printed).Trim()
}

# -- B1b: same-day releases sequence UPWARD (T2320). The workflow used to pass
# run_number mod 99 as the within-day number, so 2026-10-25's win-v1.45.0
# drew 99 and 1.45.1-1.45.3 drew 01-03: three releases Windows Installer
# refused as downgrades, and the user's Install Update did nothing for a day.
# So: ask build-msi.sh for the ProductVersion of three same-day publishes -
# at clock instants, the way release-windows.yml now asks - and require them
# strictly increasing, the last slot of a day below the first of the next,
# and today's numbers above an installed two-digit-era release. The negative
# control runs the SAME ordering check over the old formula at run numbers
# 98..100 and requires it to fail, so the check is shown to be able to.
function Compare-MsiVersion([string]$a, [string]$b) {
    $pa = $a.Split('.') | ForEach-Object { [int]$_ }
    $pb = $b.Split('.') | ForEach-Object { [int]$_ }
    for ($i = 0; $i -lt 3; $i++) { if ($pa[$i] -ne $pb[$i]) { return [Math]::Sign($pa[$i] - $pb[$i]) } }
    return 0
}
function Test-StrictlyRising([string[]]$versions) {
    for ($i = 1; $i -lt $versions.Count; $i++) {
        if ((Compare-MsiVersion $versions[$i] $versions[$i - 1]) -le 0) { return $false }
    }
    return $true
}
$wfText = Get-Content -Raw -LiteralPath (Join-Path $Repo '.github\workflows\release-windows.yml')
Assert "B1b release-windows.yml derives the within-day number from the clock" `
    ($wfText -match 'build-release-artifacts\.sh[^\n]*\\\s*\n\s*--semver "\$VERSION" --build-num clock')
Assert "B1b release-windows.yml no longer derives it from run_number" (-not ($wfText -match 'BUILD_NUM=.*run_number'))
if (-not $bash) {
    Skip "B1b same-day ProductVersions rise" 'no Git Bash'
} else {
    # 2026-10-25 local in the release's own UTC: 00:01, 13:37, 13:39, 23:59.
    $base = [DateTimeOffset]::new(2026, 10, 25, 0, 0, 0, [TimeSpan]::Zero).ToUnixTimeSeconds()
    $pv = @{}
    foreach ($off in @(60, 49020, 49140, 86399, 86400)) {
        $e = $base + $off
        $pv[$off] = ([string](& $bash -c "export TZ=UTC GHOZTTY_BUILD_EPOCH=$e; cd '$repoUnix' && bash dist/windows-installer/build-msi.sh --build-num clock --print-product-version" 2>&1 |
            Select-Object -Last 1)).Trim()
    }
    "  (clock ProductVersions: $($pv[60]) $($pv[49020]) $($pv[49140]) $($pv[86399]) | next day $($pv[86400]))"
    Assert "B1b three same-day publishes rise strictly" (Test-StrictlyRising @($pv[60], $pv[49020], $pv[49140]))
    Assert "B1b a day's last slot sorts below the next day's first" (Test-StrictlyRising @($pv[86399], $pv[86400]))
    AssertEq "B1b the ProductVersion encodes the day and the 2-minute slot" '26.10.25409' $pv[49020]
    Assert "B1b a same-day build sorts above the installed two-digit-era 26.10.2599" `
        ((Compare-MsiVersion $pv[60] '26.10.2599') -gt 0)
    $badNum = ([string](& $bash -c "cd '$repoUnix' && bash dist/windows-installer/build-msi.sh --build-num 1000 --print-product-version; echo rc=`$?" 2>&1 |
        Select-Object -Last 1)).Trim()
    AssertEq "B1b a build number that would spill into the day is refused" 'rc=2' $badNum
    # Negative control: the old run_number formula, same day, same check.
    $old = @(98, 99, 100) | ForEach-Object { '26.10.25{0:D2}' -f ((($_ - 1) % 99) + 1) }
    Assert "B1b negative control: the old run_number mod 99 formula FAILS the check ($($old -join ' '))" `
        (-not (Test-StrictlyRising $old))
}

$zipRel = "zig-out/test-portable-$PID.zip"
$zipPath = Join-Path $Repo ("zig-out\test-portable-$PID.zip")
$work = Join-Path ([IO.Path]::GetTempPath()) "release-artifacts-$PID"
New-Item -ItemType Directory -Path $work -Force | Out-Null
$builtZip = $false
$zipWhy = ''
if (-not (Test-Path -LiteralPath (Join-Path $Repo 'zig-out\bin\ghoztty.exe'))) {
    $zipWhy = 'zig-out/bin/ghoztty.exe missing (build first)'
} elseif ($bash) {
    $shim = New-Python3Shim $work
    $prefix = ''
    if ($shim) { $prefix = 'export PATH="' + (ConvertTo-MsysPath $shim) + ':$PATH"; ' }
    $cmd = $prefix + "cd '$repoUnix' && bash dist/windows-installer/build-portable-zip.sh --semver 9.9.9 --out '$zipRel'"
    $log = Join-Path $work 'zip-build.log'
    & $bash -c $cmd *> $log
    $builtZip = (Test-Path -LiteralPath $zipPath)
    if (-not $builtZip) { $zipWhy = "local build failed, see $log" }
} elseif ($imageUp) {
    docker run --rm -v "${repoUnix}:/repo" -w /repo msitools-local `
        bash dist/windows-installer/build-portable-zip.sh --semver 9.9.9 `
        --out $zipRel *> $null
    $builtZip = (Test-Path -LiteralPath $zipPath)
    if (-not $builtZip) { $zipWhy = 'docker build produced no ZIP' }
} else {
    $zipWhy = 'no Git Bash and no msitools-local image'
}

if (-not $builtZip) {
    Skip "B2 portable ZIP layout" $zipWhy
    Skip "B4 portable ZIP console twin is console-subsystem" $zipWhy
} else {
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $za = [IO.Compression.ZipFile]::OpenRead($zipPath)
    $names = @($za.Entries | ForEach-Object { $_.FullName })
    # The twin is only worth shipping if it IS the console flip: a plain copy
    # of the GUI exe under a .com name is worse than nothing, because PATHEXT
    # prefers it and the shell still will not wait for it (T245/T1052).
    $comEntry = $za.Entries | Where-Object { $_.FullName -eq 'Ghoztty/ghoztty.com' }
    $comOut = Join-Path $work 'ghoztty.com'
    if ($comEntry) { [IO.Compression.ZipFileExtensions]::ExtractToFile($comEntry, $comOut, $true) }
    # T4163: the side-by-side launcher's console link becomes a migrated
    # install's root ghoztty.com, so it is held to the twin's rule.
    $lcomEntry = $za.Entries | Where-Object { $_.FullName -eq 'Ghoztty/ghoztty-launcher.com' }
    $lcomOut = Join-Path $work 'ghoztty-launcher.com'
    if ($lcomEntry) { [IO.Compression.ZipFileExtensions]::ExtractToFile($lcomEntry, $lcomOut, $true) }
    $readmeEntry = $za.Entries | Where-Object { $_.FullName -eq 'Ghoztty/READ-ME-FIRST.txt' }
    $readmeOut = Join-Path $work 'READ-ME-FIRST.txt'
    if ($readmeEntry) { [IO.Compression.ZipFileExtensions]::ExtractToFile($readmeEntry, $readmeOut, $true) }
    $za.Dispose()
    Remove-Item -LiteralPath $zipPath -Force -ErrorAction SilentlyContinue
    # T4163: the side-by-side launcher's two links and the uninstaller ride in
    # the ZIP, so an installed copy can lay out the side-by-side root from the
    # release it updates to without Setup.exe.
    foreach ($need in @('Ghoztty/ghoztty.exe', 'Ghoztty/ghoztty.com', 'Ghoztty/ghoztty-agent.exe',
            'Ghoztty/ghoztty-launcher.exe', 'Ghoztty/ghoztty-launcher.com', 'Ghoztty/ghoztty-uninstall.exe',
            'Ghoztty/share/terminfo/ghostty.terminfo', 'Ghoztty/READ-ME-FIRST.txt')) {
        Assert "B2 portable ZIP has $need" ($names -contains $need)
    }
    $roots = @($names | ForEach-Object { ($_ -split '/')[0] } | Sort-Object -Unique)
    AssertEq "B3 single Ghoztty/ root" 'Ghoztty' ($roots -join ',')

    # 3 = console. ghoztty.exe's own subsystem is deliberately NOT asserted
    # here: it is 2 for a release build and 3 for the Debug build this box is
    # required to keep in zig-out, so it says nothing about packaging.
    . (Join-Path $Repo 'scripts\delivery-manifest.ps1')
    if (Test-Path -LiteralPath $comOut) {
        AssertEq "B4 portable ZIP console twin is console-subsystem" 3 (Get-PeSubsystem $comOut)
    } else {
        Assert "B4 portable ZIP console twin is console-subsystem" $false
    }
    if (Test-Path -LiteralPath $lcomOut) {
        AssertEq "B4a portable ZIP launcher console link is console-subsystem" 3 (Get-PeSubsystem $lcomOut)
    } else {
        Assert "B4a portable ZIP launcher console link is console-subsystem" $false
    }

    # B4b: the READ-ME-FIRST's SmartScreen caveat. Every release ships
    # unsigned until D89's EV certificate lands in the repo secrets, so
    # EXPLAINING the warning is a shipped feature rather than a footnote --
    # and until D87's audit nothing checked it. It
    # still said 'Click "More info" -> "Run anyway"', the wording the website
    # note was corrected away from in T1203 after the user ran the MSI on a
    # clean machine and got Run anyway and Don't run with no More info link at
    # all. Same three rules as the page (website-windows-download.ps1 A15c/e):
    # lead with the button that is always there, offer More info as the
    # conditional second shape, and frame the click as an override rather than
    # a blessing.
    if (Test-Path -LiteralPath $readmeOut) {
        $rm = Get-Content -LiteralPath $readmeOut -Raw
        Assert "B4b READ-ME-FIRST names SmartScreen and the dialog wording" `
            ($rm -match 'SmartScreen' -and $rm -match 'Windows protected your PC')
        Assert "B4b2 it leads with Run anyway, not More info" `
            ($rm -match 'Run anyway' -and $rm -match 'More info' -and
             $rm.IndexOf('Run anyway') -lt $rm.IndexOf('More info'))
        Assert "B4b3 it says the build is not signed" `
            ($rm -match 'not code-signed|unsigned')
        Assert "B4b4 it frames the click as an override, not trust" `
            ($rm -match 'does not recognize|override')
        # B4c: quarantine is not the same event as a warning (T1293). On
        # 2026-09-03 the user installed win-v1.36.2 on a second machine and
        # Defender REMOVED ghoztty.exe and ghoztty.com as
        # Trojan:Script/Wacatac.C!ml -- there is no Run anyway for that, so
        # someone who reads only step 3 is left with an empty folder and no
        # idea why. The recovery path is Windows Security -> Protection
        # history -> Restore, which almost nobody knows without being told.
        Assert "B4c it names the quarantine verdict the user is shown" `
            ($rm -match 'Wacatac')
        Assert "B4c2 it says the files are quarantined, not merely warned about" `
            ($rm -match 'QUARANTINE|quarantine')
        Assert "B4c3 it names the recovery path" `
            ($rm -match 'Protection history' -and $rm -match 'Restore')
        Assert "B4c4 it points at the public build provenance" `
            ($rm -match 'github\.com/dzearing/ghoztty')
    } else {
        Assert "B4b READ-ME-FIRST names SmartScreen and the dialog wording" $false
    }
}
# -- B5-B7: the WXS the MSI is compiled from is well-formed, checked WITHOUT
# Docker. On 2026-08-31 the win-v1.36.0 release run died after a ten-minute
# ReleaseFast build with `Failed to parse XML` and a libxml2 line number: a
# comment T1207 added to the package quoted the flag `--pty-host`, and XML
# forbids a double hyphen inside a comment. Nothing on this box could have
# caught it, because the only section that compiles a package is B1 and Docker
# is deliberately never started here - so the first thing to notice was a
# failed release, on the gate task's own critical path.
#
# The generator is pure python and needs no exe to run over, so it is
# extracted from build-msi.sh and run against a fixture. B7 is the negative
# control: put the double hyphen back and the check must go red, or it is not
# a check (go.md).
$pyExe = $null
foreach ($cand in @('py.exe', 'python.exe')) {
    $c = Get-Command $cand -ErrorAction SilentlyContinue
    # The stock `python3` on PATH is the Store alias, which prints an ad and
    # exits 49; `py` and `python` are the real interpreters.
    if ($c) { $pyExe = $c.Source; break }
}
# The WXS generator is the python heredoc that writes "$WXS".
$genMatch = [regex]::Match($msiSh, "(?s)python3 - [^\r\n]*?\`"\`$WXS\`"[^\r\n]*<<'PYEOF'\r?\n(.*?)\r?\nPYEOF\r?\n")
$wxsWork = Join-Path ([IO.Path]::GetTempPath()) "release-artifacts-wxs-$PID"
if (-not $genMatch.Success) {
    Assert "B5 WXS generator located in build-msi.sh" $false
    Assert "B6 generated WXS is well-formed XML" $false
    Assert "B7 a double hyphen in a WXS comment is caught" $false
    Assert "B8 the WXS installs the fallback OpenGL under gl\" $false
    Assert "B9 and nowhere else, so an install cannot hijack its own launch" $false
} elseif (-not $pyExe) {
    Assert "B5 WXS generator located in build-msi.sh" $true
    Skip "B6 generated WXS is well-formed XML" 'no python interpreter on PATH'
    Skip "B7 a double hyphen in a WXS comment is caught" 'no python interpreter on PATH'
    Skip "B8 the WXS installs the fallback OpenGL under gl\" 'no python interpreter on PATH'
    Skip "B9 and nowhere else, so an install cannot hijack its own launch" 'no python interpreter on PATH'
} else {
    Assert "B5 WXS generator located in build-msi.sh" $true
    $gen = $genMatch.Groups[1].Value
    New-Item -ItemType Directory -Path (Join-Path $wxsWork 'share\sub') -Force | Out-Null
    New-Item -ItemType Directory -Path (Join-Path $wxsWork 'gl') -Force | Out-Null
    foreach ($f in @('exe.exe', 'com.com', 'agent.exe', 'share\a.txt', 'share\sub\b.txt',
                     'gl\opengl32.dll', 'gl\LICENSE-Mesa.txt')) {
        [IO.File]::WriteAllText((Join-Path $wxsWork $f), 'x')
    }
    $enc = New-Object Text.UTF8Encoding $false
    $goodPy = Join-Path $wxsWork 'gen.py'
    [IO.File]::WriteAllText($goodPy, $gen, $enc)
    # argv: exe com agent share <out.wxs> <test-identity> <gl-dir>, exactly as
    # build-msi.sh passes them. The identity is a NON-EMPTY fixture name on
    # purpose: PowerShell 5.1 silently DROPS an empty-string argument to a
    # native command, so `'', 'gl'` would arrive as a single `gl` in the
    # identity slot and the gl directory would vanish from the package with
    # every check still green. (That is exactly what B8 did on its first run.)
    $genArgs = @('exe.exe', 'com.com', 'agent.exe', 'share')
    $genTail = @('wxs-fixture', 'gl')
    Push-Location $wxsWork
    $goodOut = & $pyExe $goodPy @genArgs 'good.wxs' @genTail 2>&1 | ForEach-Object { "$_" } | Out-String
    $goodRc = $LASTEXITCODE
    # The negative control: reintroduce the exact 2026-08-31 defect.
    $badPy = Join-Path $wxsWork 'gen-bad.py'
    [IO.File]::WriteAllText($badPy, ($gen -replace '`pty-host`', '`--pty-host`'), $enc)
    $badOut = & $pyExe $badPy @genArgs 'bad.wxs' @genTail 2>&1 | ForEach-Object { "$_" } | Out-String
    $badRc = $LASTEXITCODE
    Pop-Location
    $wellFormed = $false
    $goodWxs = Join-Path $wxsWork 'good.wxs'
    if ($goodRc -eq 0 -and (Test-Path -LiteralPath $goodWxs)) {
        try { [xml](Get-Content -LiteralPath $goodWxs -Raw) | Out-Null; $wellFormed = $true } catch { }
    }
    Assert "B6 generated WXS is well-formed XML" $wellFormed
    if (-not $wellFormed) { "    $($goodOut.Trim())" }
    Assert "B7 a double hyphen in a WXS comment is caught" (
        $badRc -ne 0 -and $badOut -match 'not well-formed')
    if ($badRc -eq 0) { "    the generator accepted a comment containing a double hyphen" }

    # T1252: the fallback OpenGL implementation is installed, and installed
    # under gl\ rather than beside ghoztty.exe. The second half is the one with
    # no symptom: opengl32.dll is not a KnownDLL, so a component that put it in
    # INSTALLDIR would be loaded on every launch and would silently move every
    # user with a working GPU onto the fallback renderer. Read out of the
    # generated WXS rather than asserted about the script's source text,
    # because what ships is the package, not the intention.
    # NOTE: on an XmlElement, `.Name` is the .NET node name ("File"), not the
    # Name ATTRIBUTE - reading it that way makes these checks pass vacuously,
    # which is what B9 did on its first run.
    #
    # Where a File INSTALLS is decided by the Directory it hangs under, so that
    # is what is read here: climb from each File past its Component to the
    # enclosing Directory. (Asking the gl Directory element for its descendant
    # Files does not work through PowerShell's XML adapter - it answers empty.)
    $glOk = $false
    $glHijack = $true
    if ($wellFormed) {
        $doc = [xml](Get-Content -LiteralPath $goodWxs -Raw)
        $glFiles = @($doc.GetElementsByTagName('File', '*') |
            Where-Object { $_.GetAttribute('Name') -eq 'opengl32.dll' } |
            ForEach-Object {
                $p = $_.ParentNode
                while ($p -and $p.LocalName -ne 'Directory') { $p = $p.ParentNode }
                if ($p) { $p.GetAttribute('Name') } else { '<none>' }
            })
        $glOk = ($glFiles.Count -eq 1) -and ($glFiles[0] -eq 'gl')
        # Every opengl32.dll in the package must be the one inside gl\.
        $glHijack = ($glFiles.Count -eq 0) -or
            (@($glFiles | Where-Object { $_ -ne 'gl' }).Count -gt 0)
    }
    Assert "B8 the WXS installs the fallback OpenGL under gl\" $glOk
    Assert "B9 and nowhere else, so an install cannot hijack its own launch" (-not $glHijack)
}
Remove-Item -LiteralPath $wxsWork -Recurse -Force -ErrorAction SilentlyContinue

Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue

# ============================================================================
"== C: the documented process points at the automated one"
# ============================================================================
$releaseMd = Get-Content -LiteralPath (Join-Path $Repo '.claude\commands\release.md') -Raw
Assert "C1 release.md covers the Windows terminal build" ($releaseMd -match 'release-windows\.yml')
Assert "C2 release.md names both artifacts" (($releaseMd -match '-x64\.msi') -and ($releaseMd -match 'portable-.*-x64\.zip'))

# ============================================================================
"== E: CI proves the release path before release time (T578, pure)"
# ============================================================================
# T577 found that release-windows.yml's cross-compile had never once executed
# before an actual release. fork-ci's windows-cross job closes that: the same
# artifact script, the same msitools install, on every push to the Windows
# branch -- and publishing nothing.
$forkCi = Get-Content -LiteralPath (Join-Path $Repo '.github\workflows\fork-ci.yml') -Raw
$msiInstallPath = Join-Path $Repo 'dist\windows-installer\install-msitools.sh'
$msiInstall = Get-Content -LiteralPath $msiInstallPath -Raw

Assert "E1 fork-ci has a windows-cross job" ($forkCi -match '(?m)^  windows-cross:')
Assert "E2 fork-ci pushes on the Windows branch" ($forkCi -match 'users/dzearing/windows-amd64')
Assert "E3 windows-cross runs the shared artifact script" ($forkCi -match 'build-release-artifacts\.sh')

# E4: ONE msitools install, shared by both workflows. Two inline copies is
# how the release's toolchain and CI's would drift back apart.
Assert "E4 fork-ci installs msitools via the shared script" ($forkCi -match 'install-msitools\.sh')
Assert "E4b release workflow installs msitools via the shared script" ($wf -match 'install-msitools\.sh')
Assert "E4c the shared script pins msitools 0.106" ($msiInstall -match 'MSITOOLS_TAG="\$\{MSITOOLS_TAG:-v0\.106\}"')

# E5: the CI job must never publish. Slice the windows-cross job's own text
# (from its header to end-of-file; it is the last job) so a publish step
# elsewhere in the file cannot mask one added here.
$jobM = [regex]::Match($forkCi, '(?ms)^  windows-cross:.*\z')
Assert "E5 windows-cross publishes nothing" ($jobM.Success -and
    $jobM.Value -notmatch 'gh release' -and
    $jobM.Value -notmatch 'gh-pages')
# E5b (T2071): the ONE thing it keeps is the unsigned MSI, as a short-lived run
# artifact the Windows seat installs under a throwaway identity - the only
# package that seat can install-test before a release. Never the ZIP, never
# kept long enough to look like a download channel.
$uploads = [regex]::Matches($jobM.Value, '(?ms)uses: actions/upload-artifact@.*?(?=\r?\n      - |\z)')
Assert "E5b windows-cross keeps only the MSI, briefly, as a run artifact" ($uploads.Count -eq 1 -and
    $uploads[0].Value -match 'name: windows-msi' -and
    $uploads[0].Value -match 'path: zig-out/Ghoztty-\*-x64\.msi' -and
    $uploads[0].Value -match 'retention-days: [1-7]\b')

# E6: gated on tree content, not branch name -- main's tree has no win32
# frontend, and a branch-name gate would also silence the deliberate-break
# check (a PR from a scratch branch must get the real build).
Assert "E6 windows-cross detects the win32 tree" ($jobM.Success -and
    $jobM.Value -match 'src/apprt/win32')

# E12 (T2117): a poisoned restored Zig cache is wiped and the compile retried,
# and ONLY on the LLD UnableToWriteArchive signature -- six pushes read red on
# 2026-10-21 over one bad cached artifact, and a broad retry would turn every
# real compile error into a cold rebuild before it went red.
$compileM = [regex]::Match($forkCi, '(?ms)- name: Cross-compile the Windows exe.*?(?=\r?\n      - name: )')
Assert "E12 windows-cross heals a poisoned Zig cache on UnableToWriteArchive" ($compileM.Success -and
    $compileM.Value -match "grep -q 'UnableToWriteArchive'" -and
    $compileM.Value -match 'ZIG_GLOBAL_CACHE_DIR' -and
    $compileM.Value -match 'set -o pipefail' -and
    ([regex]::Matches($compileM.Value, 'build-release-artifacts\.sh --semver 0\.0\.0 --build-only')).Count -eq 2)

# E14 (T3440): only a GREEN compile may hand its Zig cache on. setup-zig's own
# post step saves unconditionally -- after a cancel too -- and on 2026-11-22 a
# run cancelled mid-compile by the concurrency group saved a glslang.lib that
# was missing objects; every run after it restored that and died in lld-link
# (`undefined symbol: glslang_default_resource`). So: setup-zig's cache off,
# restore by actions/cache/restore BEFORE the compile, save by
# actions/cache/save AFTER it with no always()/failure()/cancelled() override,
# both on the same key.
$szM = [regex]::Match($jobM.Value, '(?ms)- name: Setup Zig.*?(?=\r?\n      - name: )')
$restoreAt = $jobM.Value.IndexOf('actions/cache/restore@')
$saveAt = $jobM.Value.IndexOf('actions/cache/save@')
$compileAt = $jobM.Value.IndexOf('- name: Cross-compile the Windows exe')
$saveM = [regex]::Match($jobM.Value, '(?ms)- name: Upload the Zig cache.*?(?=\r?\n      - name: )')
$keyRe = 'key: (zig-cross-v\d+-[^\r\n]+)'
$restoreKey = [regex]::Match($jobM.Value.Substring([Math]::Max($restoreAt, 0)), $keyRe).Groups[1].Value
$saveKey = [regex]::Match($saveM.Value, $keyRe).Groups[1].Value
Assert "E14 windows-cross saves its Zig cache only after a green compile" ($szM.Success -and
    $szM.Value -match 'use-cache: false' -and
    $restoreAt -ge 0 -and $compileAt -gt $restoreAt -and $saveAt -gt $compileAt -and
    $saveM.Success -and
    $saveM.Value -notmatch 'always\(\)|failure\(\)|cancelled\(\)' -and
    $restoreKey -ne '' -and $restoreKey -eq $saveKey)

# E15 (T3440): a PUSH must not cancel the run in flight. With E14 a cancelled
# run saves no cache, so under cancel-in-progress every run on the loop's
# branch was cold, was cancelled by the next push, and no commit ever got a
# verdict (2026-11-22). Pushes queue; only pull requests cancel.
$cancelM = [regex]::Match($forkCi,'(?m)^concurrency:\r?\n(?:  .*\r?\n)*?  cancel-in-progress: (.+)$')
Assert "E15 a push never cancels the Fork CI run in flight" ($cancelM.Success -and
    $cancelM.Groups[1].Value.Trim() -eq "`${{ github.event_name == 'pull_request' }}")

# E7: the runbook expects CI to have proven the build, not the release.
Assert "E7 release.md points at the windows-cross job" ($releaseMd -match 'windows-cross')

# ----------------------------------------------------------------------------
# E8-E11: the compile verdict is not hostage to the packaging toolchain
# (T1481).
#
# On 2026-09-09 this job died inside install-msitools.sh -- a third-party apt
# repo the runner image ships (dl.google.com's chrome-stable, which we install
# nothing from) served an index whose hash did not match its Release file,
# `apt-get update` exited 100, and `set -e` ended the script. The compile step
# after it never ran, so for three days every push read red with nothing wrong
# in the tree, and every turn's close had to reach for validate's -NoCiCheck
# hatch. Two independent guards, because either one alone still leaves a way
# back to that morning.

# E8: ORDER. The cross-compile runs BEFORE the msitools install, so a
# packaging dependency that moves cannot cost us the answer to "does the
# branch build?".
# Anchored on the full run commands, not the bare flags: the comment above
# them names both flags, so a bare-flag IndexOf finds the prose instead of the
# step and reports an order the job does not have.
$compileAt = $jobM.Value.IndexOf('build-release-artifacts.sh --semver 0.0.0 --build-only')
$msitoolsAt = $jobM.Value.IndexOf('run: dist/windows-installer/install-msitools.sh')
$packageAt = $jobM.Value.IndexOf('build-release-artifacts.sh --semver 0.0.0 --skip-build')
Assert "E8 windows-cross cross-compiles before installing msitools" (
    $compileAt -ge 0 -and $msitoolsAt -ge 0 -and $compileAt -lt $msitoolsAt)
Assert "E8b windows-cross packages after installing msitools" (
    $packageAt -gt $msitoolsAt)

# E9: still ONE definition of the build flags. The split is two invocations of
# the shared script, never a zig command line pasted into the workflow -- that
# is the whole reason the artifact script exists.
Assert "E9 windows-cross never spells out its own zig build" (
    $jobM.Value -notmatch 'zig build')

# E10: --build-only and --skip-build are opposites the script itself rejects
# together, so a caller cannot ask for a run that builds nothing.
$sharedArtifacts = Get-Content -LiteralPath (
    Join-Path $Repo 'dist\windows-installer\build-release-artifacts.sh') -Raw
Assert "E10 the artifact script implements --build-only" (
    $sharedArtifacts -match '--build-only\)\s+BUILD_ONLY=1')
Assert "E10b --build-only and --skip-build are mutually exclusive" (
    $sharedArtifacts -match 'SKIP_BUILD"\s+-eq\s+1\s+&&\s+"\$BUILD_ONLY"\s+-eq\s+1')

# E11: the msitools install no longer lets an apt source we never use decide
# the run. Third-party source lists are moved aside before the update, and the
# update itself retries and is not the gate -- the package installs are.
Assert "E11 install-msitools disables third-party apt sources" (
    $msiInstall -match 'apt-sources-disabled')
Assert "E11b it keeps ubuntu's own archives" (
    $msiInstall -match 'ubuntu\.sources')
Assert "E11c apt-get update is retried and non-fatal" (
    $msiInstall -match 'apt_update_retried' -and
    $msiInstall -notmatch '(?m)^sudo apt-get update$')

# E13 (T1582): the msitools SOURCE is not one unguarded network call to a host
# we do not run. gitlab.gnome.org answered 503 on 2026-09-15, 09-24 and 10-13,
# and each time the one bare `git clone` exited 128 and the branch head read
# red with nothing wrong in it. The clone now goes through clone_pinned_tag:
# retries with backoff, falls back to GNOME's GitHub mirror, and refuses any
# source whose tag does not resolve to the pinned commit.
$cloneRetryPath = Join-Path $Repo 'dist\windows-installer\clone-retry.sh'
Assert "E13 install-msitools clones through clone_pinned_tag" (
    $msiInstall -match 'clone-retry\.sh' -and
    $msiInstall -match '(?m)^clone_pinned_tag /tmp/msitools "\$MSITOOLS_TAG" "\$MSITOOLS_COMMIT"' -and
    $msiInstall -notmatch '(?m)^git clone')
Assert "E13b it has a second source besides gitlab.gnome.org" (
    $msiInstall -match 'https://gitlab\.gnome\.org/GNOME/msitools\.git' -and
    $msiInstall -match 'https://github\.com/GNOME/msitools\.git')
Assert "E13c the tag is pinned to a full commit sha" (
    $msiInstall -match 'MSITOOLS_COMMIT="\$\{MSITOOLS_COMMIT:-[0-9a-f]{40}\}"')

# E13d-g drive the helper itself against local repositories: a dead source
# falls through to a live one, a source serving the wrong commit is refused
# even though its clone succeeded, and no good source at all is a non-zero
# exit with nothing left at the destination.
$bashE = Get-BashPath
if (-not $bashE -or -not (Test-Path -LiteralPath $cloneRetryPath)) {
    $why = if (-not $bashE) { 'no Git Bash' } else { 'clone-retry.sh missing' }
    foreach ($n in 'E13d a dead source falls through to the next', 'E13e the dead source was retried',
                   'E13f a source serving the wrong commit is refused', 'E13g no good source fails and leaves nothing') {
        Skip $n $why
    }
} else {
    $cloneWork = Join-Path ([IO.Path]::GetTempPath()) "release-clone-retry-$PID"
    New-Item -ItemType Directory -Path $cloneWork -Force | Out-Null
    $cw = ConvertTo-MsysPath $cloneWork
    $helper = ConvertTo-MsysPath $cloneRetryPath
    # Two origin repos carrying the same annotated tag at DIFFERENT commits:
    # "good" is the one we pin, "other" plays a mirror that drifted.
    $setup = @"
set -e
cd '$cw'
for r in good other; do
  git init -q `$r
  git -C `$r -c user.name=t -c user.email=t@t commit -q --allow-empty -m `$r
  git -C `$r -c user.name=t -c user.email=t@t tag -a v9.9 -m v9.9
done
git -C good rev-parse HEAD
"@
    $want = ([string](& $bashE -c $setup 2>&1 | Select-Object -Last 1)).Trim()
    $run = {
        param([string]$urls)
        $script = "export CLONE_RETRY_SLEEP=0 CLONE_RETRY_ATTEMPTS=2; . '$helper'; " +
                  "clone_pinned_tag '$cw/dest' v9.9 $want $urls; echo rc=`$?"
        ((& $bashE -c $script 2>&1) | Out-String)
    }
    $dead = "file://$cw/does-not-exist"
    $outA = & $run "'$dead' 'file://$cw/good'"
    $gotA = if (Test-Path -LiteralPath (Join-Path $cloneWork 'dest\.git')) {
        ([string](& $bashE -c "git -C '$cw/dest' rev-parse HEAD" 2>&1)).Trim() } else { '' }
    Assert "E13d a dead source falls through to the next" (
        $want -match '^[0-9a-f]{40}$' -and $outA -match 'rc=0' -and $gotA -eq $want)
    Assert "E13e the dead source was retried" (
        ([regex]::Matches($outA, [regex]::Escape("from $dead (attempt"))).Count -eq 2)
    $outB = & $run "'file://$cw/other' 'file://$cw/good'"
    Assert "E13f a source serving the wrong commit is refused" (
        $outB -match 'rc=0' -and $outB -match "file://$cw/other serves v9\.9 at" -and
        ([regex]::Matches($outB, [regex]::Escape("from file://$cw/other (attempt"))).Count -eq 1)
    $outC = & $run "'$dead' 'file://$cw/other'"
    Assert "E13g no good source fails and leaves nothing" (
        $outC -match 'rc=1' -and $outC -match 'could not clone v9\.9' -and
        -not (Test-Path -LiteralPath (Join-Path $cloneWork 'dest')))
    Remove-Item -LiteralPath $cloneWork -Recurse -Force -ErrorAction SilentlyContinue
}

# ============================================================================
"== F: a published build can sign in (T795, pure)"
# ============================================================================
# The macOS job has baked the public Google OAuth client id from a repository
# secret since T93. The Windows job never passed one, and the CI runner has no
# git-ignored google-client-id.txt to fall back to - so every published MSI and
# portable ZIP shipped with relay sign-in UNAVAILABLE while the DMG built from
# the same tag worked. Nothing could see it: the id is build configuration, so a
# green release and a correct release looked identical.
$macBuild = [regex]::Match($macWf, '(?ms)^      - name: Build macOS app.*?(?=^      - name: )')
$winBuild = [regex]::Match($wf, '(?ms)^      - name: Build Windows artifacts.*?(?=^      - name: )')
Assert "F1 the macOS job still bakes the client id (the standard being matched)" `
    ($macBuild.Success -and $macBuild.Value -match '-Dgoogle-client-id')
Assert "F2 the Windows build step takes the client id from a secret" `
    ($winBuild.Success -and $winBuild.Value -match 'GOOGLE_CLIENT_ID:\s*\$\{\{\s*secrets\.GOOGLE_CLIENT_ID\s*\}\}')
# The SAME secret on both seats, by name. Two clients baked with two ids sign in
# to two Google projects, which is a divergence no test of either seat alone can
# see (CLAUDE.md: the CLI/feature surface is identical on both platforms).
$macSecret = [regex]::Match($macBuild.Value, 'GOOGLE_CLIENT_ID:\s*\$\{\{\s*secrets\.(\w+)\s*\}\}')
$winSecret = [regex]::Match($winBuild.Value, 'GOOGLE_CLIENT_ID:\s*\$\{\{\s*secrets\.(\w+)\s*\}\}')
Assert "F3 both seats bake the same repository secret" `
    ($macSecret.Success -and $winSecret.Success -and
     $macSecret.Groups[1].Value -eq $winSecret.Groups[1].Value)
Assert "F4 the shared artifact script passes it to zig build" `
    ($shared -match '-Dgoogle-client-id=\$GOOGLE_CLIENT_ID')
# Load-bearing: an explicit `-Dgoogle-client-id=""` SATISFIES the build option
# and short-circuits src/build/Config.zig's fallback to a git-ignored
# google-client-id.txt, which is how an on-box release build gets one (D72). So
# the flag must be conditional, not always-present-and-sometimes-empty.
Assert "F5 and only when the environment actually has one" `
    ($shared -match '(?m)^\s*if \[\[ -n "\$\{GOOGLE_CLIENT_ID:-\}" \]\]; then')
Assert "F6 a build with no id says so instead of shipping quietly" `
    ($shared -match 'sign-in unavailable')
# The OBSERVABLE half of T795 - the version report printing the bake, and the
# delivery reading it back per location - is pinned where it belongs and against
# real binaries rather than by regex: arms A36-A48/B1b of upgrade-staleness.ps1
# and section F of deliver-windows-build.ps1. (Deliberately not spelled with the
# literal verb: isolation-meta.ps1 scans comments too, and a static harness that
# names one reads as a script that drives the CLI without a private endpoint.)

# ============================================================================
"== G: the release payload is Authenticode-signable (T1203)"
# ============================================================================
# macOS ships signed and notarized; Windows shipped unsigned, so the first
# thing a new user met was SmartScreen's "Windows protected your PC / Unknown
# publisher" wall. The certificate itself is the user's to obtain, so what is
# asserted here is the PIPELINE: that the day a .pfx lands in the repo secrets
# every release is signed with no further code change, and that until then a
# release still builds and says plainly that it did not sign anything.
$signShPath = Join-Path $Repo 'dist\windows-installer\sign-artifacts.sh'
Assert "G1 the signing script exists" (Test-Path -LiteralPath $signShPath)
$signSh = if (Test-Path -LiteralPath $signShPath) { Get-Content -LiteralPath $signShPath -Raw } else { '' }

# It lives in the SHARED build script, not in the workflow: a signing step
# only one caller runs is a step another caller can skip, and then one channel
# ships signed bits and the other does not (fork-ci and the release both reach
# it through the shared script).
Assert "G2 the shared build script signs the payload" `
    ($shared -match 'sign-artifacts\.sh')
# Before the packages are cut. The MSI and the portable ZIP are built FROM
# these three binaries, so signing them here is what makes BOTH packages
# carry signed bits; signing only the MSI wrapper leaves every portable-ZIP
# user exactly as unknown to SmartScreen as before.
$signPayloadAt = $shared.IndexOf('zig-out/bin/ghoztty-agent.exe')
# The MSI BUILD, not the earlier --print-file-version query of the same script.
$msiBuildAt = $shared.IndexOf('build-msi.sh" --skip-build')
Assert "G3 the payload is signed before the MSI is built" `
    ($signPayloadAt -ge 0 -and $msiBuildAt -ge 0 -and $signPayloadAt -lt $msiBuildAt)
foreach ($bin in @('ghoztty.exe', 'ghoztty.com', 'ghoztty-agent.exe',
        'ghoztty-launcher.exe', 'ghoztty-launcher.com', 'ghoztty-uninstall.exe')) {
    Assert "G4 $bin is in the signed set" `
        ($shared -match ('zig-out/bin/' + [regex]::Escape($bin) + '"'))
}
# And the MSI on top of it: that is the file the user downloads and
# double-clicks, so it is the one SmartScreen judges.
Assert "G5 the MSI itself is signed too" `
    ($shared -match 'sign-artifacts\.sh" "\$MSI"')

# The workflow supplies the toolchain and the secrets, and does so as ENV
# rather than interpolated into a `run:` body, so the value never reaches a
# command line and cannot land in a public log.
Assert "G6 the release workflow installs osslsigncode" `
    ($wf -match 'osslsigncode')
Assert "G7 the certificate arrives as an env secret" `
    ($wf -match '(?m)^\s*WINDOWS_SIGN_PFX_BASE64: \$\{\{ secrets\.WINDOWS_SIGN_PFX_BASE64 \}\}')
Assert "G8 its password arrives the same way" `
    ($wf -match '(?m)^\s*WINDOWS_SIGN_PASSWORD: \$\{\{ secrets\.WINDOWS_SIGN_PASSWORD \}\}')
# G8b-G8d: the PKCS#11 backend (T1246). D89 chose to buy an EV certificate,
# and an EV certificate does not arrive as a .pfx -- the CA/B rules put the
# key on a hardware token or in a cloud HSM, reached through a PKCS#11 module.
# A pfx-only pipeline is one the certificate being bought cannot use, so the
# runner carries the pkcs11 toolchain and the secrets on every run, unset,
# for the same reason osslsigncode is installed unconditionally: the day the
# certificate lands must be a secrets change and not a workflow change.
Assert "G8b the runner installs the OpenSSL pkcs11 engine" `
    ($wf -match 'libengine-pkcs11-openssl')
foreach ($p11 in @('WINDOWS_SIGN_PKCS11_MODULE', 'WINDOWS_SIGN_PKCS11_KEY',
                   'WINDOWS_SIGN_PKCS11_CERT', 'WINDOWS_SIGN_CERT_CHAIN_BASE64')) {
    Assert "G8c $p11 arrives as an env secret" `
        ($wf -match ('(?m)^\s*' + $p11 + ': \$\{\{ secrets\.' + $p11 + ' \}\}'))
}
# The key material never leaves the token: osslsigncode is handed a PKCS#11
# URI, not an exported key file.
Assert "G8d the script reaches the key through PKCS#11, not an export" `
    ($signSh -match '-pkcs11module' -and $signSh -match '-pkcs11engine' -and
     $signSh -match '-key "\$P11_KEY"')
Assert "G9 nothing echoes the certificate or its password" `
    (-not ($wf -match 'echo[^\r\n]*WINDOWS_SIGN') -and
     -not ($signSh -match 'echo[^\r\n]*\$(PFX_B64|\{?WINDOWS_SIGN_PASSWORD)'))
# argv is visible to every process on the box, so the password goes through a
# file (-readpass), never as an option value.
Assert "G10 the password is passed by file, not on the command line" `
    ($signSh -match '-readpass' -and -not ($signSh -match '-pass\s'))
# SHA-1 Authenticode is trusted by no supported Windows, and an untimestamped
# signature stops being trusted the day the certificate expires -- which would
# retroactively break every build already in the field.
Assert "G11 it signs with SHA-256" ($signSh -match '-h sha256')
Assert "G12 it timestamps the signature" ($signSh -match '-ts "\$TIMESTAMP_URL"')
# "osslsigncode returned 0" is the same class of evidence as "Copy-Item did
# not throw". Read it back.
Assert "G13 it verifies the signature before installing it" `
    ($signSh -match 'osslsigncode verify')

# Now RUN it, because a gate nobody has watched fail is indistinguishable
# from a gate that cannot fail (T1133).
if (-not $bash) {
    Skip 'G14 the unsigned path really exits 0' 'no bash on this box'
    Skip 'G15 a configured-but-unusable certificate really fails' 'no bash on this box'
    Skip 'G16 a missing input is a usage error' 'no bash on this box'
    Skip 'G17 both backends at once really fails' 'no bash on this box'
    Skip 'G18 a PKCS#11 module that does not exist really fails' 'no bash on this box'
    Skip 'G19 a PKCS#11 backend with no key really fails' 'no bash on this box'
    Skip 'G20 a PKCS#11 backend with no certificate really fails' 'no bash on this box'
    Skip 'G21 a PKCS#11 backend given both certificate forms really fails' 'no bash on this box'
} else {
    # Section B's $work is gone by now (it cleans up after itself), so this
    # section owns its own scratch dir.
    $signWork = Join-Path ([IO.Path]::GetTempPath()) "release-signing-$PID"
    New-Item -ItemType Directory -Path $signWork -Force | Out-Null
    $sample = Join-Path $signWork 'sign-sample.bin'
    [IO.File]::WriteAllBytes($sample, [byte[]](1..64))
    $before = (Get-FileHash -LiteralPath $sample -Algorithm SHA256).Hash
    $signUnix = ConvertTo-MsysPath $signShPath
    $sampleUnix = ConvertTo-MsysPath $sample

    # No certificate configured: build, say so loudly, exit 0, touch nothing.
    # A release must never be held hostage to a certificate the build cannot
    # obtain for itself.
    $out = & $bash -c "unset WINDOWS_SIGN_PFX_BASE64; bash '$signUnix' '$sampleUnix' 2>&1"
    $code = $LASTEXITCODE
    $outText = ($out | Out-String)
    Assert "G14 the unsigned path really exits 0" `
        ($code -eq 0 -and $outText -match 'NOT CONFIGURED' -and $outText -match 'UNSIGNED' -and
         (Get-FileHash -LiteralPath $sample -Algorithm SHA256).Hash -eq $before)

    # Configured and unusable is the OPPOSITE call: a release that claims to
    # be signed and is not is worse than an openly unsigned one, so this is a
    # hard failure rather than a fallback to unsigned.
    $out = & $bash -c "export WINDOWS_SIGN_PFX_BASE64='!!!not base64!!!'; bash '$signUnix' '$sampleUnix' 2>&1"
    $code = $LASTEXITCODE
    $outText = ($out | Out-String)
    Assert "G15 a configured-but-unusable certificate really fails" `
        ($code -eq 1 -and $outText -match '::error::' -and
         (Get-FileHash -LiteralPath $sample -Algorithm SHA256).Hash -eq $before)

    # Called after the thing it signs is built, so an absent input is a
    # caller bug, not a signing failure -- distinct exit code, distinct blame.
    $missingUnix = ConvertTo-MsysPath (Join-Path $signWork 'does-not-exist.bin')
    $null = & $bash -c "unset WINDOWS_SIGN_PFX_BASE64; bash '$signUnix' '$missingUnix' 2>&1"
    $usageCode = $LASTEXITCODE
    $null = & $bash -c "bash '$signUnix' 2>&1"
    $noArgCode = $LASTEXITCODE
    Assert "G16 a missing input is a usage error" `
        ($usageCode -eq 2 -and $noArgCode -eq 2)

    # G17-G21: the PKCS#11 backend's refusals (T1246). Every one of these is
    # a MISCONFIGURATION that must be caught before the first artifact is
    # touched, because a token that fails on the third of four files leaves a
    # payload where some binaries are signed and some are not -- the one
    # output shape worse than an openly unsigned release. So each case
    # asserts the sample is byte-identical afterwards, not merely that the
    # exit code was 1. None of them needs a real token: the point is that the
    # script refuses before it would ever reach one.
    #
    # A helper rather than five copies, because the only thing that varies is
    # the environment: run the script with $Env set, and answer with the exit
    # code, the output and whether the sample survived untouched.
    function Invoke-SignEnv {
        param([string[]] $Env)
        $prefix = ($Env | ForEach-Object { "export $_;" }) -join ' '
        $out = & $bash -c "unset WINDOWS_SIGN_PFX_BASE64; $prefix bash '$signUnix' '$sampleUnix' 2>&1"
        [pscustomobject]@{
            Code      = $LASTEXITCODE
            Text      = ($out | Out-String)
            Untouched = ((Get-FileHash -LiteralPath $sample -Algorithm SHA256).Hash -eq $before)
        }
    }

    # A real module path is needed for the cases that are NOT about the module,
    # or they would fail for the wrong reason and prove nothing. The sample
    # file itself is a perfectly good stand-in: the script checks that the
    # path EXISTS, and never loads it before the checks below.
    $fakeModule = "WINDOWS_SIGN_PKCS11_MODULE='$sampleUnix'"
    # Same trick for the engine, whose autodetect looks at Linux paths that do
    # not exist here -- without it G19-G21 would stop at "no pkcs11 engine"
    # and never reach the refusal each one is about.
    $fakeEngine = "WINDOWS_SIGN_PKCS11_ENGINE='$sampleUnix'"

    # Both backends configured: a hard error, not a precedence rule. Which
    # certificate signed a release must not be answerable only by reading
    # sign-artifacts.sh.
    $r = Invoke-SignEnv @("WINDOWS_SIGN_PFX_BASE64='Zm9v'", $fakeModule)
    Assert "G17 both backends at once really fails" `
        ($r.Code -eq 1 -and $r.Text -match 'both signing backends' -and $r.Untouched)

    # A module path that does not exist. This is the misconfiguration a
    # secrets edit produces most easily, and the message names the path.
    $r = Invoke-SignEnv @("WINDOWS_SIGN_PKCS11_MODULE='/nonexistent/pkcs11.so'",
                          "WINDOWS_SIGN_PKCS11_KEY='pkcs11:object=k;type=private'",
                          "WINDOWS_SIGN_PKCS11_CERT='pkcs11:object=c;type=cert'")
    Assert "G18 a PKCS#11 module that does not exist really fails" `
        ($r.Code -eq 1 -and $r.Text -match '/nonexistent/pkcs11\.so' -and $r.Untouched)

    # No key URI: there is nothing to sign WITH.
    $r = Invoke-SignEnv @($fakeModule, $fakeEngine, "WINDOWS_SIGN_PKCS11_CERT='pkcs11:object=c;type=cert'",
                          "WINDOWS_SIGN_PKCS11_KEY=''")
    Assert "G19 a PKCS#11 backend with no key really fails" `
        ($r.Code -eq 1 -and $r.Text -match 'WINDOWS_SIGN_PKCS11_KEY' -and $r.Untouched)

    # Key but no certificate. osslsigncode would happily produce a signature
    # with no certificate attached, and that is not an Authenticode signature
    # -- it would ship as "signed" and warn exactly as before.
    $r = Invoke-SignEnv @($fakeModule, $fakeEngine, "WINDOWS_SIGN_PKCS11_KEY='pkcs11:object=k;type=private'",
                          "WINDOWS_SIGN_PKCS11_CERT=''", "WINDOWS_SIGN_CERT_CHAIN_BASE64=''")
    Assert "G20 a PKCS#11 backend with no certificate really fails" `
        ($r.Code -eq 1 -and $r.Text -match 'not an Authenticode signature' -and $r.Untouched)

    # Both certificate forms: the same ambiguity as G17, one level down.
    $r = Invoke-SignEnv @($fakeModule, $fakeEngine, "WINDOWS_SIGN_PKCS11_KEY='pkcs11:object=k;type=private'",
                          "WINDOWS_SIGN_PKCS11_CERT='pkcs11:object=c;type=cert'",
                          "WINDOWS_SIGN_CERT_CHAIN_BASE64='Zm9v'")
    Assert "G21 a PKCS#11 backend given both certificate forms really fails" `
        ($r.Code -eq 1 -and $r.Text -match 'are alternatives' -and $r.Untouched)

    Remove-Item -LiteralPath $signWork -Recurse -Force -ErrorAction SilentlyContinue
}

# ============================================================================
"== H: the release ships Ghoztty-Setup carrying THE published portable ZIP (T2198, T4162)"
# ============================================================================
# The setup exe (T2197) embeds the package it installs. Since T4162 that is
# the portable ZIP, laid out as the side-by-side install (T4157); before it,
# the MSI. So the setup can only be built once the ZIP exists - built from
# the SIGNED payload, or the setup would carry bytes nobody can download.
# The MSI is still published beside it. H1-H6 pin the order and the publish;
# H12 is the negative of the switch: no release setup embeds the MSI. H7-H11 build
# a real setup around a fixture package on this box (no wixl needed: the
# embed does not care what the bytes are) and prove the embed check both
# passes and FAILS, and that `zig build setup` installs nothing but the setup
# exe - a full install would copy unsigned images over the signed payload.
$wfSetupOk = ($wf -match 'SETUP=zig-out/Ghoztty-Setup-\$VERSION-x64\.exe')
Assert "H1 workflow names Ghoztty-Setup-<version>-x64.exe" $wfSetupOk
Assert "H2 workflow verifies, uploads and publishes it (create AND re-upload)" (
    ($wf -match 'for f in "\$MSI" "\$SETUP" "\$ZIP" "\$SYMBOLS"') -and
    ($wf -match '\$\{\{ env\.SETUP \}\}') -and
    ($wf -match 'gh release upload "\$TAG" "\$MSI" "\$SETUP"') -and
    ($wf -match '"\$MSI" "\$SETUP" "\$ZIP" "\$SYMBOLS"\s*\r?\n\s*fi'))
Assert "H3 shared script names it" ($shared -match 'SETUP="\$OUT_DIR/Ghoztty-Setup-\$SEMVER-x64\.exe"')
$iMsiSign = $shared.IndexOf('bash "$SCRIPT_DIR/sign-artifacts.sh" "$MSI"')
$iSetupBuild = $shared.IndexOf('zig build setup "${ZIG_ARGS[@]}" "-Dsetup-zip=$ZIP"')
$iSetupSign = $shared.IndexOf('bash "$SCRIPT_DIR/sign-artifacts.sh" "$SETUP"')
$iZip = $shared.IndexOf('bash "$SCRIPT_DIR/build-portable-zip.sh"')
$iPayloadSign = $shared.IndexOf('bash "$SCRIPT_DIR/sign-artifacts.sh" \')
Assert "H4 the setup is built from the ZIP only AFTER the ZIP is built from the signed payload ($iPayloadSign < $iZip < $iSetupBuild)" (
    $iPayloadSign -ge 0 -and $iZip -gt $iPayloadSign -and $iSetupBuild -gt $iZip -and $iMsiSign -ge 0)
$verifyCalls = [regex]::Matches($shared, 'verify-setup-embed\.py" "\$SETUP" "\$ZIP"').Count
$iVerifyLast = $shared.LastIndexOf('verify-setup-embed.py" "$SETUP" "$ZIP"')
Assert "H5 the setup is signed, and its embed checked before AND after signing ($verifyCalls checks)" (
    $iSetupSign -gt $iSetupBuild -and $verifyCalls -ge 2 -and $iVerifyLast -gt $iSetupSign)
Assert "H6 the setup is built with the named step (never a bare zig build) and the release flags" (
    $iSetupBuild -ge 0 -and
    ((Get-Content -LiteralPath (Join-Path $Repo 'build.zig') -Raw) -match 'b\.step\("setup",'))
# T4162: the switch itself. A setup carrying the MSI would run Windows
# Installer on a new machine and never lay down the side-by-side layout.
Assert "H12 no release setup embeds the MSI any more (-Dsetup-msi absent from the shared script)" (
    $shared -notmatch '-Dsetup-msi' -and $shared -notmatch 'verify-setup-embed\.py" "\$SETUP" "\$MSI"')

$zigH = Get-Command zig -ErrorAction SilentlyContinue
$verifyPy = Join-Path $Repo 'dist\windows-installer\verify-setup-embed.py'
if (-not $pyExe) {
    foreach ($n in 'H7 zig build setup installs ONLY the setup exe', 'H8 the setup embeds the package byte for byte',
                   'H9 negative control: a package that differs by one byte is NOT embedded',
                   'H10 negative control: a setup built with no package is refused',
                   'H11 negative control: a package embedded twice is refused') {
        Skip $n 'no python interpreter on PATH'
    }
} elseif (-not $zigH) {
    foreach ($n in 'H7 zig build setup installs ONLY the setup exe', 'H8 the setup embeds the package byte for byte',
                   'H9 negative control: a package that differs by one byte is NOT embedded',
                   'H10 negative control: a setup built with no package is refused',
                   'H11 negative control: a package embedded twice is refused') {
        Skip $n 'zig is not on PATH'
    }
} else {
    if (-not $env:ZIG_GLOBAL_CACHE_DIR) {
        $env:ZIG_GLOBAL_CACHE_DIR = (Split-Path -Qualifier $Repo) + '\zig-global-cache'
    }
    $hWork = Join-Path ([IO.Path]::GetTempPath()) "release-artifacts-setup-$PID"
    $hPrefix = Join-Path $hWork 'prefix'
    New-Item -ItemType Directory -Path $hWork -Force | Out-Null
    # A fixture package: random bytes, so it cannot occur in the exe by chance.
    $fixture = New-Object byte[] 65536
    (New-Object Random 2198).NextBytes($fixture)
    # Named like the release ZIP, because the setup reads its version off it.
    $fixturePath = Join-Path $hWork 'Ghoztty-portable-9.9.9-x64.zip'
    [IO.File]::WriteAllBytes($fixturePath, $fixture)
    $hLog = Join-Path $hWork 'zig-build-setup.log'
    Push-Location $Repo
    try {
        # Same redirect shape as build-locked-artifact.ps1: zig's stderr as
        # strings, never ErrorRecords, and the exit code read straight after.
        & zig build setup -Dapp-runtime=win32 -Doptimize=Debug "-Dsetup-zip=$fixturePath" --prefix $hPrefix 2>&1 |
            ForEach-Object { $_.ToString() } | Set-Content -LiteralPath $hLog -Encoding UTF8
        $hRc = $LASTEXITCODE
    } finally { Pop-Location }
    $hSetup = Join-Path $hPrefix 'bin\ghoztty-setup.exe'
    $hFiles = @()
    if (Test-Path -LiteralPath $hPrefix) {
        $hFiles = @(Get-ChildItem -LiteralPath $hPrefix -Recurse -File | ForEach-Object { $_.Name } | Sort-Object)
    }
    $hOthers = @($hFiles | Where-Object { $_ -notmatch '^ghoztty-setup\.(exe|pdb)$' })
    if ($hRc -ne 0 -or -not (Test-Path -LiteralPath $hSetup)) {
        $tail = (Get-Content -LiteralPath $hLog -ErrorAction SilentlyContinue | Select-Object -Last 8) -join ' | '
        Assert "H7 zig build setup installs ONLY the setup exe (rc=$($hRc): $tail)" $false
    } else {
        Assert "H7 zig build setup installs ONLY the setup exe (others: $($hOthers -join ','))" ($hOthers.Count -eq 0)
    }
    function Invoke-VerifyEmbed($exePath, $msiPath) {
        $out = & $pyExe $verifyPy $exePath $msiPath 2>&1 | ForEach-Object { $_.ToString() }
        [pscustomobject]@{ Code = $LASTEXITCODE; Text = ($out -join ' ') }
    }
    if (Test-Path -LiteralPath $hSetup) {
        $r = Invoke-VerifyEmbed $hSetup $fixturePath
        Assert "H8 the setup embeds the package byte for byte (rc=$($r.Code) - $($r.Text))" (
            $r.Code -eq 0 -and $r.Text -match 'byte for byte')
        $flipped = [byte[]]$fixture.Clone()
        $flipped[32768] = $flipped[32768] -bxor 0xFF
        $flippedPath = Join-Path $hWork 'flipped.zip'
        [IO.File]::WriteAllBytes($flippedPath, $flipped)
        $r = Invoke-VerifyEmbed $hSetup $flippedPath
        Assert "H9 negative control: a package that differs by one byte is NOT embedded (rc=$($r.Code))" (
            $r.Code -eq 1 -and $r.Text -match '0 time\(s\)')
        # The setup exe a plain dev build installs carries no package at all.
        $emptySetup = Join-Path $Repo 'zig-out\bin\ghoztty-setup.exe'
        if (Test-Path -LiteralPath $emptySetup) {
            $r = Invoke-VerifyEmbed $emptySetup $fixturePath
            Assert "H10 negative control: a setup built with no package is refused (rc=$($r.Code))" ($r.Code -eq 1)
        } else {
            Skip "H10 negative control: a setup built with no package is refused" "no $emptySetup (dev build not built)"
        }
        $twice = Join-Path $hWork 'twice.exe'
        [IO.File]::Copy($hSetup, $twice, $true)
        $fs = [IO.File]::Open($twice, 'Append')
        try { $fs.Write($fixture, 0, $fixture.Length) } finally { $fs.Close() }
        $r = Invoke-VerifyEmbed $twice $fixturePath
        Assert "H11 negative control: a package embedded twice is refused (rc=$($r.Code))" (
            $r.Code -eq 1 -and $r.Text -match '2 time\(s\)')
    } else {
        Assert "H8 the setup embeds the package byte for byte" $false
        Assert "H9 negative control: a package that differs by one byte is NOT embedded" $false
        Assert "H10 negative control: a setup built with no package is refused" $false
        Assert "H11 negative control: a package embedded twice is refused" $false
    }
    Remove-Item -LiteralPath $hWork -Recurse -Force -ErrorAction SilentlyContinue
}

# A clean green run stamps the covered files (T783) so scripts\guard-due.ps1
# can answer "has this harness been run against the release wiring as it now
# stands?". Red leaves both stamps alone: red stays due.
#
# THREE STAMPS, THREE BARS (T898, split by T1052). One bar for all of them is
# what left this harness's guard permanently due on a box where Docker is
# deliberately kept down -- an edit to fork-ci.yml could not be cleared by any
# run, twelve turns filed a duplicate task about it, and every commit in
# between used `-NoGuardDue`. Each row is stamped by the evidence that actually
# covers its files, and by nothing weaker.
#
#   release-artifacts (wiring)     stamped by any run with zero FAILURES.
#     Sections A, C, E and F prove the workflows, the shared artifact and
#     msitools scripts, the on-box tag publisher and this harness end to end,
#     and not one of them touches Docker. A skipped section B says nothing
#     about them.
#   release-artifacts-zip          stamped when section B actually BUILT a ZIP
#     and read its entry set back -- which needs bash + python3 and no Docker,
#     so it happens on any box with git installed. This is the row that would
#     have caught a payload missing ghoztty.com; while it was welded to the
#     Docker bar below, nothing on this box could go red over it (T1052).
#   release-artifacts-packaging    stamped only by a run with zero skips that
#     ran B1 inside the msitools-local image (-RequireDocker). Be clear about
#     what that is: nothing in THIS harness compiles the MSI - B1 asks
#     build-msi.sh a question that exits before it touches wixl - so the
#     compile proof for build-msi.sh is fork-ci's windows-cross job, and since
#     T1236 the claim stamps this row from that job's green run on its own.
#     Since T1329 a Docker-less run performs B1 through Git Bash instead of
#     skipping it, and still does not vouch for this row: running the same
#     question through bash is not more evidence about wixl than the image
#     was. What changed in T1189 is what a due row COSTS.
#     It is ADVISORY now (scripts\guard-due.ps1): reported by every claim,
#     never failing the pre-commit gate, and clearable from the fork-ci run that
#     compiled the same bytes -
#       powershell -NoProfile -File scripts\guard-due.ps1 stamp-ci -Guard release-artifacts-packaging
#     Before that, every packaging edit on this Docker-less box ended in
#     `validate -NoGuardDue`, and a hatch pressed every time says nothing.
Complete-TestBody  # T1512: the body ends here; the stamps below read it
if ($script:failures -eq 0) {
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $Repo 'scripts\guard-due.ps1') `
        update -Guard release-artifacts -Repo $Repo 2>&1 | ForEach-Object { "  $_" }
    if ($builtZip) {
        & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $Repo 'scripts\guard-due.ps1') `
            update -Guard release-artifacts-zip -Repo $Repo 2>&1 | ForEach-Object { "  $_" }
    } else {
        "  ZIP stamp NOT updated (section B could not build a portable ZIP: $zipWhy)"
    }
    if ($script:skipped -eq 0) {
        if ($b1InImage) {
            & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $Repo 'scripts\guard-due.ps1') `
                update -Guard release-artifacts-packaging -Repo $Repo 2>&1 | ForEach-Object { "  $_" }
        } else {
            "  packaging stamp NOT updated (B1 ran through Git Bash, not the msitools image; the"
            "    claim clears it from fork-ci's windows-cross, which compiles the MSI: T1236)"
        }
    } else {
        "  packaging stamp NOT updated ($($script:skipped) section(s) skipped; re-run with Docker up,"
        "    or clear it from CI: scripts\guard-due.ps1 stamp-ci -Guard release-artifacts-packaging)"
    }
}

""
Write-TestVerdict -Label 'RELEASE ARTIFACTS' -Pass $script:passes -Fail $script:failures -Skipped $script:skipped
