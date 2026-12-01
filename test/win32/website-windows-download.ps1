# The website offers the Windows build, and keeps offering the right one (T39).
#
# T38 made every release PRODUCE the Windows artifacts. This is the other
# half: a user who lands on the site can actually get them. The failure mode
# it guards is the one T38 already paid for once -- the macOS channel reached
# v1.28.0 while Windows sat at win-v1.4.1, because the Windows half of the
# release needed a human to remember it. So the site's Windows links are NOT
# hand-edited: release-windows.yml retargets them from the release it just
# published, using dist/website/update-windows-links.py.
#
# What this asserts:
#
#   A  page shape: the Windows card sits beside the macOS card, its href is a
#      real win-v<version> asset whose FILENAME carries the same version plus
#      the arch, the portable ZIP alternative is offered as its own asset URL
#      on that same release (T354), and the minimum-OS
#      note is there, and the unsigned/SmartScreen caveat warns the user
#      before they download rather than after the scary dialog (T349), and
#      the Defender caveat says the files may be QUARANTINED and how to get
#      them back (T1293). Also that the card and the caveats reuse existing
#      CSS classes rather than inventing their own (the design-system rule,
#      applied to the site).
#   B  name agreement: the asset names in the rewrite script are the names the
#      workflow publishes and the shared build script produces. Three writers,
#      one convention -- the same check release-artifacts.ps1 makes.
#   C  the rewrite script, run for real: it moves all three Windows anchors,
#      it does NOT touch the macOS download (a version regex loose enough to
#      find "the version" also finds Ghoztty-X.Y.Z-arm64.dmg), it is
#      idempotent, and a page it cannot find an anchor in is an ERROR rather
#      than a silent no-op. "Reported success and changed nothing" is the
#      failure shape this repo keeps re-learning (T214, T303).
#   D  wiring: the workflow really calls it, after the publish and gated on
#      it, and both writers of the gh-pages branch retry on a rejected push
#      (release.yml pushes appcast.xml on the same tag push -- concurrent).
#   E  live: the URLs on the page answer 200. Needs network; SKIPs without.
#   F  source: A-D judge the DEPLOYED page (origin/gh-pages), the in-repo
#      mirror main deleted stays deleted (T2808), and the freshness probe
#      that says whether this clone's copy of the site is current works.
#   G  the gh-pages publish script, RUN, against bare repos on disk -- with a
#      rival push staged so its rejected-push retry actually executes (T353).
#      That loop is dead code on a normal release, so until this section the
#      first execution of it would have been a release depending on it.
#   H  the macOS half of the same branch: release.yml's appcast publish
#      script, RUN the same way with the website push staged as the rival
#      (T1089) -- entry written once and replaced on a re-release, the
#      rejected-push retry, bounded retries, a feed with no <channel>, and an
#      empty signature refused rather than shipped to every installed Mac.
#
# Read-only apart from a temp dir. Never launches the app, never publishes.
#
#   powershell -NoProfile -File test\win32\website-windows-download.ps1
param(
    [string]$Repo = 'D:\git\ghoztty',
    # No network is a SKIP by default (only E and F need it);
    # -RequireNetwork turns those skips into failures.
    [switch]$RequireNetwork
)

$ErrorActionPreference = 'Continue'

# T1511: arms the run, so an unwound body neither prints a pass nor stamps.
. (Join-Path $PSScriptRoot 'lib\TestScore.ps1')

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
    if ($RequireNetwork) { "  FAIL $name ($why)"; $script:failures++ }
    else { "  SKIP $name ($why)"; $script:skipped++ }
}
# T1201: is this clone's origin/gh-pages the sha origin has now? Read-only --
# ls-remote updates no ref. State: current | stale | unknown (with Why).
function Get-GhPagesFreshness($repo) {
    $local = (& git -C $repo rev-parse -q --verify 'refs/remotes/origin/gh-pages' 2>$null | Select-Object -First 1)
    if (-not $local) { return @{ State = 'unknown'; Why = 'no local origin/gh-pages' } }
    $prev = $env:GIT_TERMINAL_PROMPT; $env:GIT_TERMINAL_PROMPT = '0'
    try { $ls = & git -C $repo ls-remote origin 'refs/heads/gh-pages' 2>$null; $lsRc = $LASTEXITCODE }
    finally { $env:GIT_TERMINAL_PROMPT = $prev }
    $remote = if ($lsRc -eq 0 -and "$ls" -match '^([0-9a-f]{40})') { $Matches[1] } else { $null }
    if (-not $remote) { return @{ State = 'unknown'; Why = "ls-remote origin gh-pages failed (rc=$lsRc)" } }
    $short = { param($s) $s.Substring(0, 9) }
    if ($remote -eq $local.Trim()) { return @{ State = 'current'; Local = (& $short $local); Remote = (& $short $remote) } }
    return @{ State = 'stale'; Local = (& $short $local); Remote = (& $short $remote) }
}

# The page under test is the DEPLOYED one (T2808). main deleted the in-repo
# mirror, relay/deploy/ghpages, as unused, and the mirror was only ever as
# current as its last hand sync anyway (T1088 existed to police that lag). So
# index.html and styles.css come out of this clone's origin/gh-pages, written
# byte for byte (cmd's redirect, not PowerShell's, which re-encodes) to a temp
# dir, because sections C and G hand the page to scripts as a FILE.
$ghPagesRef = 'refs/remotes/origin/gh-pages'
$ghPagesSha = (& git -C $Repo rev-parse -q --verify $ghPagesRef 2>$null | Select-Object -First 1)
if (-not $ghPagesSha) {
    "FATAL: no $ghPagesRef in $Repo - the page is read from the deployed branch; run 'git fetch origin gh-pages'"
    "1 FAILURE(S)"
    exit 1
}
$ghPagesSha = $ghPagesSha.Trim()
$siteDir = Join-Path $env:TEMP ('ghoztty-t2808-site-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
New-Item -ItemType Directory -Path $siteDir | Out-Null
$indexPath = Join-Path $siteDir 'index.html'
$cssPath   = Join-Path $siteDir 'styles.css'
foreach ($pair in @(@('index.html', $indexPath), @('landing/styles.css', $cssPath))) {
    & cmd /c "git -C `"$Repo`" show $($ghPagesSha):$($pair[0]) > `"$($pair[1])`" 2>nul"
    if ($LASTEXITCODE -ne 0) { Remove-Item -LiteralPath $pair[1] -Force -ErrorAction SilentlyContinue }
}
$ghFresh0 = Get-GhPagesFreshness $Repo
"  page read from deployed gh-pages $($ghPagesSha.Substring(0, 9)) (freshness: $($ghFresh0.State)$(if ($ghFresh0.Why) { ' - ' + $ghFresh0.Why }))"
$pyPath   = Join-Path $Repo 'dist\website\update-windows-links.py'
$pubPath   = Join-Path $Repo 'dist\website\publish-windows-links.sh'
$appcastPath = Join-Path $Repo 'dist\website\publish-appcast.sh'
$appcastPy   = Join-Path $Repo 'dist\website\update-appcast.py'
$wfPath    = Join-Path $Repo '.github\workflows\release-windows.yml'
$macWfPath = Join-Path $Repo '.github\workflows\release.yml'
$sharedSh  = Join-Path $Repo 'dist\windows-installer\build-release-artifacts.sh'

foreach ($p in @($indexPath, $cssPath, $pyPath, $pubPath, $appcastPath, $appcastPy, $wfPath, $macWfPath, $sharedSh)) {
    if (-not (Test-Path -LiteralPath $p)) {
        "FATAL: missing $p"
        "1 FAILURE(S)"
        exit 1
    }
}

$html   = Get-Content -LiteralPath $indexPath -Raw
$css    = Get-Content -LiteralPath $cssPath -Raw
$py     = Get-Content -LiteralPath $pyPath -Raw
$wf     = Get-Content -LiteralPath $wfPath -Raw
$macWf  = Get-Content -LiteralPath $macWfPath -Raw
$shared = Get-Content -LiteralPath $sharedSh -Raw
$pub    = Get-Content -LiteralPath $pubPath -Raw
$appcastPub = Get-Content -LiteralPath $appcastPath -Raw

"=== A. page shape ==="

$msiMatches = [regex]::Matches($html, 'id="win-msi-link"[^>]*?href="([^"]+)"')
AssertEq 'A1 exactly one win-msi-link with an href' 1 $msiMatches.Count

# T2199: the setup exe is the primary Windows download, from the same win-v
# release as the MSI, tag and filename versions agreeing.
$setupMatches = [regex]::Matches($html, 'id="win-setup-link"[^>]*?href="([^"]+)"')
AssertEq 'A1b exactly one win-setup-link with an href' 1 $setupMatches.Count
$setupHref = ''
if ($setupMatches.Count -eq 1) { $setupHref = $setupMatches[0].Groups[1].Value }
$setupOk = $setupHref -match '^https://github\.com/dzearing/ghoztty/releases/download/win-v(\d+\.\d+\.\d+)/Ghoztty-Setup-(\d+\.\d+\.\d+)-x64\.exe$'
Assert 'A1c setup href is a win-v Ghoztty-Setup release asset URL' $setupOk
if ($setupOk) {
    $setupTag = $Matches[1]; $setupFile = $Matches[2]
    AssertEq 'A1d setup filename version matches its tag' $setupTag $setupFile
} else {
    Assert 'A1d setup filename version matches its tag' $false
    $setupTag = ''
}

$msiHref = ''
if ($msiMatches.Count -eq 1) { $msiHref = $msiMatches[0].Groups[1].Value }

# The tag version and the FILENAME version must be the same number: a link
# whose tag says win-v1.5.0 and whose filename says 1.4.1 is a 404 that looks
# fine in review.
$msiRe = '^https://github\.com/dzearing/ghoztty/releases/download/win-v(\d+\.\d+\.\d+)/Ghoztty-(\d+\.\d+\.\d+)-x64\.msi$'
$msiOk = $msiHref -match $msiRe
Assert 'A2 msi href is a win-v release asset URL' $msiOk

$winVersion = ''
if ($msiOk) {
    $winVersion = $Matches[1]
    AssertEq 'A3 msi filename version matches its tag' $Matches[1] $Matches[2]
} else {
    Assert 'A3 msi filename version matches its tag' $false
}
Assert 'A4 msi filename carries the arch' ($msiHref -match '-x64\.msi$')

$zipMatches = [regex]::Matches($html, 'id="win-zip-link"[^>]*?href="([^"]+)"')
AssertEq 'A5 exactly one win-zip-link with an href' 1 $zipMatches.Count
$zipHref = ''
if ($zipMatches.Count -eq 1) { $zipHref = $zipMatches[0].Groups[1].Value }
# The ZIP link must be the portable-ZIP ASSET of the same win-v release as the
# MSI card, with the tag version and the filename version agreeing -- the same
# bar A2/A3 hold the MSI to. It used to be allowed to point at the release
# PAGE instead, because win-v1.4.1 (MSI only) was the newest published Windows
# release and a release page is never a 404. Every release since win-v1.31.0
# publishes the ZIP and the live page has carried the direct asset URL since
# win-v1.34.0, so as of T354 that allowance can only hide the one thing worth
# catching: a rewrite that failed to promote the link.
$zipRe = '^https://github\.com/dzearing/ghoztty/releases/download/win-v(\d+\.\d+\.\d+)/Ghoztty-portable-(\d+\.\d+\.\d+)-x64\.zip$'
$zipOk = $zipHref -match $zipRe
Assert 'A6 zip href is a portable-ZIP release asset URL' $zipOk
if ($zipOk) {
    # Captured before anything else runs: $Matches belongs to the last -match.
    $zipTagVersion = $Matches[1]
    $zipFileVersion = $Matches[2]
    AssertEq 'A6b zip filename version matches its tag' $zipTagVersion $zipFileVersion
    AssertEq 'A6c zip link targets the same win-v release as the msi' $winVersion $zipTagVersion
} else {
    # Not vacuously green: an href that never matched cannot agree with anything.
    Assert 'A6b zip filename version matches its tag' $false
    Assert 'A6c zip link targets the same win-v release as the msi' $false
}
Assert 'A7 zip link is offered as the portable alternative' `
    ($html -match 'id="win-zip-link"[^>]*>\s*portable ZIP\s*</a>')

AssertEq 'A8b setup link targets the same win-v release as the msi' $winVersion $setupTag
Assert 'A8 win-version label agrees with the msi link' `
    ($winVersion -ne '' -and $html -match ('<span id="win-version">v' + [regex]::Escape($winVersion) + '</span>'))

# Minimum-OS note. 1809 is the ConPTY floor the app actually requires
# (src/apprt/win32 targets it; see windows-parity-details.md).
Assert 'A9 minimum-OS note names the Windows floor' ($html -match 'Windows 10 1809\+')
Assert 'A10 minimum-OS note names the architecture' ($html -match '64-bit')

# The Windows artifacts are unsigned (no code-signing cert -- the macOS half
# is signed and notarized, which the page says two lines up). A download that
# trips "Windows protected your PC" with no warning on the page reads as
# broken, and a user who backs out of that dialog never runs Ghoztty. The
# portable ZIP's READ-ME-FIRST already says this (build-portable-zip.sh); the
# page is where a user reads it BEFORE downloading. T349.
$ssNote = [regex]::Match($html, '(?s)<p class="download-note" id="win-smartscreen-note">(.*?)</p>')
Assert 'A15 the page carries the unsigned/SmartScreen caveat' $ssNote.Success
if ($ssNote.Success) {
    $ssText = $ssNote.Groups[1].Value
    Assert 'A15b it names SmartScreen and the dialog wording' `
        ($ssText -match 'SmartScreen' -and $ssText -match 'Windows protected your PC')
    # It must name the button that is actually on the dialog, and lead with
    # it. The note used to instruct "choose More info, then Run anyway" as
    # though that were the only shape; on 2026-08-31 the user ran the MSI on
    # a clean machine and got Run anyway and Don't run directly, with no More
    # info link (T1203). A page that tells someone to look for a control that
    # is not there reads as a page describing a different program.
    Assert 'A15c it says what to click, leading with Run anyway' `
        ($ssText -match 'Run anyway' -and
         $ssText.IndexOf('Run anyway') -lt $ssText.IndexOf('More info'))
    Assert 'A15c2 More info is offered as the conditional second shape' `
        ($ssText -match 'More info')
    # It must not claim the Windows build is signed -- the section header
    # says "signed and notarized on macOS" and this line is the other half.
    Assert 'A15d it says the build is not signed' ($ssText -match 'not code-signed|unsigned')
    # And it must read as a MITIGATION rather than a blessing (T1203): the
    # instruction tells Windows to run something it does not recognize, and
    # the page is the only place that can say so before someone does it.
    Assert 'A15e it frames the override as a workaround, not trust' `
        ($ssText -match 'override' -or $ssText -match 'not a sign that|not a sign the')
}
# Same design-system rule as A14: the caveat reuses .download-note rather
# than introducing a class of its own.
Assert 'A16 the caveat reuses the existing download-note class' `
    ($html -match 'class="download-note" id="win-smartscreen-note"')

# Defender does not only warn on some machines -- it QUARANTINES, which
# removes the files rather than offering an override (T1293, reported by the
# user installing win-v1.36.2 on a second machine on 2026-09-03). A page that
# explains the SmartScreen dialog and stops there leaves that user with no
# program and no explanation, and the recovery path (Protection history ->
# Restore) is not one most people know exists. This note is the page's half of
# that; the portable ZIP's READ-ME-FIRST carries the same text for someone who
# never visits the site.
$dfNote = [regex]::Match($html, '(?s)<p class="download-note" id="win-defender-note">(.*?)</p>')
Assert 'A17 the page carries the Defender quarantine caveat' $dfNote.Success
if ($dfNote.Success) {
    $dfText = $dfNote.Groups[1].Value
    # Name the verdict the user actually sees, so the page is findable by the
    # string Defender put on their screen.
    Assert 'A17b it names the detection the user is shown' `
        ($dfText -match 'Wacatac')
    # Say that the files are TAKEN, not merely warned about -- that is the
    # difference from A15 and the reason this note exists.
    Assert 'A17c it says the files are quarantined' ($dfText -match 'quarantine')
    # And say how to get them back. Without this the note is bad news with no
    # exit, which is worse than saying nothing.
    Assert 'A17d it names the recovery path' `
        ($dfText -match 'Protection history' -and $dfText -match 'Restore')
    # The claim that makes the note credible rather than a plea: the build is
    # produced in public, so a reader can check where it came from themselves.
    Assert 'A17e it points at the public build provenance' `
        ($dfText -match 'github\.com/dzearing/ghoztty')
}
Assert 'A17f the quarantine caveat reuses the existing download-note class' `
    ($html -match 'class="download-note" id="win-defender-note"')

# 'not code-signed yet' promises the reader a date nobody can name (T1270), so
# the page states the current state as a fact instead. D89 (2026-09-04) since
# chose to buy an EV certificate, which does NOT bring the word back: the note
# is REMOVED the day the certificate signs a release (a T1246 criterion), not
# softened into a schedule the page cannot keep in the meantime.
Assert 'A18 the unsigned note is a standing statement, not a promise' `
    ($html -notmatch 'not code-signed yet')

# The Windows card must live in the SAME .download-cards container as the
# macOS one -- "alongside the existing platform links", not a section of its
# own further down the page.
$cardsBlock = [regex]::Match($html, '(?s)<div class="download-cards">(.*?)</div>\s*<p class="download-note">')
Assert 'A11 download-cards block found' $cardsBlock.Success
if ($cardsBlock.Success) {
    $cards = $cardsBlock.Groups[1].Value
    Assert 'A12 macOS dmg card is in it' ($cards -match 'Ghoztty-\d+\.\d+\.\d+-arm64\.dmg')
    # T2199: the Windows CARD is the setup exe; the MSI is the secondary
    # managed-deployment link on the note line, not a second card.
    Assert 'A13 windows setup card is in it' ($cards -match 'id="win-setup-link"[^>]*class="download-card"')
    Assert 'A13b the msi is not a second card' ($cards -notmatch 'id="win-msi-link"')
}
Assert 'A13c the msi stays linked for managed deployment' `
    ($html -match '(?s)id="win-msi-link"[^>]*>[^<]*(managed deployment|msiexec)[^<]*</a>')

# Design-system rule, applied to the site: reuse the existing vocabulary
# instead of inventing a class for the new card.
$newClasses = @('download-card', 'download-icon', 'download-info', 'download-action', 'download-note')
$missingClass = @()
foreach ($c in $newClasses) {
    if ($css -notmatch ('\.' + [regex]::Escape($c) + '[\s,{:]')) { $missingClass += $c }
}
AssertEq 'A14 the windows card reuses only existing CSS classes' 0 $missingClass.Count

"=== B. asset names agree across their three writers ==="

Assert 'B1 rewrite script MSI name is Ghoztty-<v>-x64.msi' `
    ($py -match 'MSI_NAME\s*=\s*"Ghoztty-\{v\}-x64\.msi"')
Assert 'B2 rewrite script ZIP name is Ghoztty-portable-<v>-x64.zip' `
    ($py -match 'ZIP_NAME\s*=\s*"Ghoztty-portable-\{v\}-x64\.zip"')
Assert 'B3 workflow publishes that MSI name' `
    ($wf -match 'MSI=zig-out/Ghoztty-\$VERSION-x64\.msi')
Assert 'B4 workflow publishes that ZIP name' `
    ($wf -match 'ZIP=zig-out/Ghoztty-portable-\$VERSION-x64\.zip')
Assert 'B5 workflow tag is win-v<version>' ($wf -match 'TAG=win-v\$VERSION')
Assert 'B6 shared build script produces the same names' `
    ($shared -match 'Ghoztty-\$\{?SEMVER' -or $shared -match 'Ghoztty-\$SEMVER' -or $shared -match 'Ghoztty-.*-x64\.msi')
# T3703: the setup exe (T2198) is the fourth name, and the three writers must
# agree on it too, or the page's primary download is a 404 that reads fine.
Assert 'B7 rewrite script setup name is Ghoztty-Setup-<v>-x64.exe' `
    ($py -match 'SETUP_NAME\s*=\s*"Ghoztty-Setup-\{v\}-x64\.exe"')
Assert 'B8 workflow publishes that setup name' `
    ($wf -match 'SETUP=zig-out/Ghoztty-Setup-\$VERSION-x64\.exe')
Assert 'B9 shared build script produces that setup name' `
    ($shared -match 'SETUP="\$OUT_DIR/Ghoztty-Setup-\$SEMVER-x64\.exe"')

"=== C. the rewrite script, run for real ==="

# Find an interpreter. On this box `python3` is the Microsoft Store alias
# (prints an ad and exits non-zero); CI has a real python3.
$interp = $null
foreach ($cand in @('python', 'python3', 'py')) {
    $v = & $cand --version 2>&1
    if ($LASTEXITCODE -eq 0 -and "$v" -match 'Python 3') { $interp = $cand; break }
}

if (-not $interp) {
    Skip 'C1-C7 rewrite script behavior' 'no python 3 interpreter on PATH'
} else {
    $work = Join-Path $env:TEMP ('ghoztty-t39-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
    New-Item -ItemType Directory -Path $work | Out-Null
    try {
        $target = '9.9.9'
        $sample = Join-Path $work 'index.html'
        Copy-Item -LiteralPath $indexPath -Destination $sample

        $macBefore = [regex]::Matches($html, 'Ghoztty-\d+\.\d+\.\d+-arm64\.dmg') |
            ForEach-Object { $_.Value }

        $out1 = & $interp $pyPath $sample $target 2>&1
        $rc1 = $LASTEXITCODE
        AssertEq 'C1 rewrite exits 0' 0 $rc1

        $after = Get-Content -LiteralPath $sample -Raw
        Assert 'C2 msi link moved to the new release' `
            ($after -match ('id="win-msi-link"[^>]*?href="https://github\.com/dzearing/ghoztty/releases/download/win-v' + [regex]::Escape($target) + '/Ghoztty-' + [regex]::Escape($target) + '-x64\.msi"'))
        Assert 'C3 zip link moved to the new release asset' `
            ($after -match ('id="win-zip-link"[^>]*?href="https://github\.com/dzearing/ghoztty/releases/download/win-v' + [regex]::Escape($target) + '/Ghoztty-portable-' + [regex]::Escape($target) + '-x64\.zip"'))
        Assert 'C4 version label moved' `
            ($after -match ('<span id="win-version">v' + [regex]::Escape($target) + '</span>'))

        # The whole reason the script matches by element id.
        $macAfter = [regex]::Matches($after, 'Ghoztty-\d+\.\d+\.\d+-arm64\.dmg') |
            ForEach-Object { $_.Value }
        AssertEq 'C5 macOS dmg link is untouched' ($macBefore -join ',') ($macAfter -join ',')

        # Idempotent: a re-run must not churn the file (the workflow diffs
        # before committing, and a no-op commit on every release is noise).
        $out2 = & $interp $pyPath $sample $target 2>&1
        $rc2 = $LASTEXITCODE
        $after2 = Get-Content -LiteralPath $sample -Raw
        AssertEq 'C6 second run exits 0' 0 $rc2
        Assert 'C6b second run says nothing to do' ("$out2" -match 'nothing to do')
        AssertEq 'C6c second run changed nothing' $after $after2

        # A page it cannot find an anchor in must FAIL, not quietly succeed.
        $broken = Join-Path $work 'broken.html'
        ($html -replace 'id="win-msi-link"', 'id="win-msi-link-renamed"') |
            Set-Content -LiteralPath $broken -Encoding UTF8
        $out3 = & $interp $pyPath $broken $target 2>&1
        $rc3 = $LASTEXITCODE
        Assert 'C7 missing anchor is an error, not a silent no-op' ($rc3 -ne 0)
        Assert 'C7b and it says which id it could not find' ("$out3" -match 'win-msi-link')

        # A bad version must be rejected before it reaches the page.
        $out4 = & $interp $pyPath $sample 'v9.9.9' 2>&1
        Assert 'C8 leading-v version is rejected' ($LASTEXITCODE -ne 0)

        # The setup download (T3703 taught the rewriter it; T2199 put it on
        # the page as the primary Windows card and made the anchor REQUIRED).
        # A page that has lost it must fail the release the way a missing MSI
        # anchor does (C9, the C7 shape) and name the id (C9b); a page WITH it
        # is retargeted (C10), idempotently (C11); a doubled anchor is the
        # usual error (C12).
        $setupUrl = 'https://github.com/dzearing/ghoztty/releases/download/win-v' +
            $target + '/Ghoztty-Setup-' + $target + '-x64.exe'
        $hasSetupAnchor = ($html -match 'id="win-setup-link"')
        $noSetup = Join-Path $work 'no-setup.html'
        ($html -replace 'id="win-setup-link"', 'id="win-setup-link-renamed"') |
            Set-Content -LiteralPath $noSetup -Encoding UTF8
        $out9 = & $interp $pyPath $noSetup $target 2>&1
        Assert 'C9 a page missing the setup anchor is an error, not a silent no-op' `
            ($hasSetupAnchor -and $LASTEXITCODE -ne 0)
        Assert 'C9b and it says it could not find win-setup-link' ("$out9" -match 'win-setup-link')
        $withSetup = Join-Path $work 'with-setup.html'
        $setupPage = $html
        if (-not $hasSetupAnchor) {
            $setupPage = ([regex]'(<p class="download-note">)').Replace($html,
                '<a id="win-setup-link" href="https://example.invalid/old.exe" class="download-card">setup</a>$1', 1)
        }
        $setupPage | Set-Content -LiteralPath $withSetup -Encoding UTF8
        $out5 = & $interp $pyPath $withSetup $target 2>&1
        $rc5 = $LASTEXITCODE
        $afterSetup = Get-Content -LiteralPath $withSetup -Raw
        AssertEq 'C10 a page with the setup anchor rewrites (exit 0)' 0 $rc5
        Assert 'C10b setup link moved to the new release asset' `
            ($afterSetup -match ('id="win-setup-link"[^>]*?href="' + [regex]::Escape($setupUrl) + '"'))
        Assert 'C10c and the msi link still moved beside it' `
            ($afterSetup -match ('id="win-msi-link"[^>]*?href="[^"]*/win-v' + [regex]::Escape($target) + '/Ghoztty-' + [regex]::Escape($target) + '-x64\.msi"'))
        Assert 'C10d the run names the setup url it wrote' ("$out5" -match [regex]::Escape($setupUrl))
        Assert 'C10e and does not claim the anchor is missing' ("$out5" -notmatch 'no id=')
        $out6 = & $interp $pyPath $withSetup $target 2>&1
        AssertEq 'C11 setup rewrite is idempotent' $afterSetup (Get-Content -LiteralPath $withSetup -Raw)
        $doubled = Join-Path $work 'doubled-setup.html'
        ([regex]'(<p class="download-note">)').Replace($setupPage,
            '<a id="win-setup-link" href="https://example.invalid/two.exe">again</a>$1', 1) |
            Set-Content -LiteralPath $doubled -Encoding UTF8
        $out7 = & $interp $pyPath $doubled $target 2>&1
        Assert 'C12 two setup anchors are an error' ($LASTEXITCODE -ne 0)
        Assert 'C12b and it names the setup id' ("$out7" -match 'win-setup-link')
    } finally {
        Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue
    }
}

"=== D. release wiring ==="

Assert 'D1 workflow updates the site through the publish script' `
    ($wf -match 'dist/website/publish-windows-links\.sh')
Assert 'D1b the publish script is what calls the rewrite script' `
    ($pub -match 'update-windows-links\.py')
Assert 'D2 the website step is gated on PUBLISH' `
    ($wf -match "(?s)Update website Windows download links.*?if:\s*env\.PUBLISH == 'true'")
# Ordering matters: links must never precede the assets they point at.
$iPublish = $wf.IndexOf('Publish win-v release')
$iWeb     = $wf.IndexOf('Update website Windows download links')
Assert 'D3 the website step runs after the publish step' `
    ($iPublish -ge 0 -and $iWeb -gt $iPublish)
Assert 'D4 windows gh-pages push retries on rejection' `
    ($pub -match 'git pull --rebase origin gh-pages')
# T1089: the mac writer's retry lives in a script too, so section H can run it.
Assert 'D5 mac appcast step publishes through its script' `
    ($macWf -match 'dist/website/publish-appcast\.sh')
Assert 'D5b mac appcast push retries on rejection too' `
    ($appcastPub -match 'git pull --rebase origin gh-pages')
Assert 'D5c and the inline YAML copy of that loop is gone' `
    (-not ($macWf -match 'git pull --rebase origin gh-pages'))
Assert 'D6 both writers target the gh-pages branch' `
    (($pub -match 'clone --branch gh-pages') -and ($appcastPub -match 'clone --branch gh-pages'))
# The workflow invokes the script directly (not `bash script`), so a file that
# lost its executable bit is a release that dies at the last step. git's index
# mode is the one that travels to the runner; the working-tree bit on this box
# is not.
$pubMode = ''
Push-Location $Repo
try { $pubMode = (& git ls-files -s -- 'dist/website/publish-windows-links.sh' 2>$null) } finally { Pop-Location }
Assert 'D6b the publish script is executable in the index (100755)' `
    ("$pubMode" -match '^100755\s')
$appcastMode = ''
Push-Location $Repo
try { $appcastMode = (& git ls-files -s -- 'dist/website/publish-appcast.sh' 2>$null) } finally { Pop-Location }
Assert 'D6c the appcast publish script is executable in the index (100755)' `
    ("$appcastMode" -match '^100755\s')

# T577. The workflow was correct for two weeks and had still never run once,
# because a workflow runs from the tree of the ref that triggered it and the
# only trigger was `v*` -- a tag cut from main, which carries neither this
# file nor the win32 apprt it builds. So the wiring check is not "does the
# file exist", it is "is there a tag shape THIS tree can be tagged with that
# reaches this workflow", plus "does the version parse survive that shape".
$tagBlock = ''
if ($wf -match '(?s)on:\s*\r?\n\s*push:\s*\r?\n(.*?)\r?\n\s*workflow_dispatch:') { $tagBlock = $Matches[1] }
Assert 'D7 workflow triggers on a tag the windows branch can carry (win-v*)' `
    ($tagBlock -match '(?m)^\s*-\s*"win-v\*"\s*$')
Assert 'D8 workflow still triggers on v* for after the cutover' `
    ($tagBlock -match '(?m)^\s*-\s*"v\*"\s*$')
# A win-v tag must parse to a bare X.Y.Z or the version regex rejects it and
# the release dies on a version that was never malformed.
Assert 'D9 the version parse strips the win- prefix before the v' `
    ($wf -match '(?s)VERSION=\$\{TAG_NAME#win-\}.*?VERSION=\$\{VERSION#v\}')
# What the workflow builds has to be present in the same tree as the
# workflow, which is the whole point of D7.
Assert 'D10 this tree carries the win32 apprt the workflow builds' `
    (Test-Path -LiteralPath (Join-Path $Repo 'src\apprt\win32'))

"=== E. the links answer (live) ==="

function Test-Url($url) {
    try {
        # HEAD first; GitHub's asset redirect answers HEAD fine. -MaximumRedirection
        # default follows to the S3 blob.
        $r = Invoke-WebRequest -Uri $url -Method Head -UseBasicParsing -TimeoutSec 25
        return [int]$r.StatusCode
    } catch {
        $resp = $_.Exception.Response
        if ($resp -ne $null) { return [int]$resp.StatusCode }
        return -1
    }
}

[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
$online = (Test-Url 'https://github.com') -eq 200

if (-not $online) {
    Skip 'E1-E2 live link checks' 'github.com unreachable'
} else {
    $codeMsi = Test-Url $msiHref
    AssertEq "E1 msi link answers 200 ($msiHref)" 200 $codeMsi
    $codeZip = Test-Url $zipHref
    AssertEq "E2 portable-zip link answers 200 ($zipHref)" 200 $codeZip
    $codeSetup = Test-Url $setupHref
    AssertEq "E3 setup link answers 200 ($setupHref)" 200 $codeSetup
}

"=== F. the page under test is the deployed page, and the mirror stays gone ==="

# T2808. Until main deleted it (2c9432071), relay/deploy/ghpages carried a
# copy of the product site, hand-synced after every release by
# dist/website/site-mirror.py (T1088) and policed here for drift. main
# removed it as unused; this branch kept it only because this harness read
# it. Now the page comes straight out of origin/gh-pages (top of file), so a
# mirror coming back is the cutover resurrecting files main deleted - F1/F2.
$mirrorDir = Join-Path $Repo 'relay\deploy\ghpages'
Assert 'F1 the in-repo site mirror relay/deploy/ghpages is gone' (-not (Test-Path -LiteralPath $mirrorDir))
Assert 'F2 its sync tool dist/website/site-mirror.py is gone' (-not (Test-Path -LiteralPath (Join-Path $Repo 'dist\website\site-mirror.py')))

# T1201: the freshness probe the page line and F7 trust, against a bare
# origin on disk. A clone whose origin moved on must read STALE, a fetch must
# make it CURRENT, and a dead remote must read UNKNOWN -- never 'current'.
$fw = Join-Path $env:TEMP ('ghoztty-t2808-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
New-Item -ItemType Directory -Path $fw | Out-Null
try {
    $utf8 = New-Object Text.UTF8Encoding $false
    $sr = Join-Path $fw 'repo'
    New-Item -ItemType Directory -Path $sr | Out-Null
    $null = & git -C $sr init -q 2>&1
    $null = & git -C $sr checkout -q -b gh-pages 2>&1
    [IO.File]::WriteAllText((Join-Path $sr 'index.html'), "<p>live</p>`n", $utf8)
    $null = & git -C $sr add index.html 2>&1
    $null = & git -C $sr -c user.name=t -c user.email=t@t commit -q -m live 2>&1
    $fo = Join-Path $fw 'origin.git'
    $null = & git init -q --bare $fo 2>&1
    $null = & git -C $sr push -q $fo gh-pages 2>&1
    $fc = Join-Path $fw 'clone'
    $null = & git clone -q $fo $fc 2>&1
    $fr = Get-GhPagesFreshness $fc
    Assert "F3 a just-cloned origin/gh-pages reads current ($($fr.State))" ($fr.State -eq 'current')
    [IO.File]::WriteAllText((Join-Path $sr 'index.html'), "<p>live</p>`n<p>later</p>`n", $utf8)
    $null = & git -C $sr -c user.name=t -c user.email=t@t commit -q -am later 2>&1
    $null = & git -C $sr push -q $fo gh-pages 2>&1
    $fr = Get-GhPagesFreshness $fc
    Assert "F4 after origin moves, the unfetched ref reads stale ($($fr.State) $($fr.Local)->$($fr.Remote))" ($fr.State -eq 'stale' -and $fr.Local -ne $fr.Remote)
    $null = & git -C $fc fetch -q origin gh-pages 2>&1
    $fr = Get-GhPagesFreshness $fc
    Assert "F5 a fetch makes it current again ($($fr.State))" ($fr.State -eq 'current')
    $null = & git -C $fc remote set-url origin (Join-Path $fw 'no-such.git') 2>&1
    $fr = Get-GhPagesFreshness $fc
    Assert "F6 an unreachable origin reads unknown, not current ($($fr.State): $($fr.Why))" ($fr.State -eq 'unknown')
} catch {
    "  FAIL F3-F6 the freshness fixture threw: $_"; $script:failures++
} finally {
    Remove-Item -LiteralPath $fw -Recurse -Force -ErrorAction SilentlyContinue
}

# The real clone: sections A-D judged the page this clone last fetched. If
# origin has moved on since, they judged yesterday's site, so say which.
if ($ghFresh0.State -eq 'current') {
    "  PASS F7 the page under test is the live one ($($ghFresh0.Local))"; $script:passes++
} elseif ($ghFresh0.State -eq 'stale') {
    Skip 'F7 the page under test is the live one' "local origin/gh-pages is STALE ($($ghFresh0.Local) here, $($ghFresh0.Remote) on origin) - run 'git fetch origin gh-pages' and re-run"
} else {
    Skip 'F7 the page under test is the live one' "could not confirm origin/gh-pages is current ($($ghFresh0.Why))"
}

"=== G. the publish script, run for real against a staged collision ==="

# T353. Everything above is text-matching. This section RUNS
# dist/website/publish-windows-links.sh end to end against bare repos on
# disk -- and, on purpose, makes its push lose the race the way release.yml's
# concurrent appcast push makes it lose one during a real release. That retry
# loop is dead code on a normal run, so before this section the first
# execution of it would have been the first release that needed it, with a
# broken download page as the way anyone found out.
#
# The collision is staged with a pre-push hook planted through GIT_TEMPLATE_DIR
# (the fresh clone the script makes picks it up): on the first push, a rival
# clone commits appcast.xml and pushes it first, so our push is rejected
# non-fast-forward exactly as a real appcast push would reject it.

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
function ConvertTo-MsysPath([string]$Path) {
    $p = $Path -replace '\\', '/'
    if ($p -match '^([A-Za-z]):(.*)$') { return '/' + $Matches[1].ToLower() + $Matches[2] }
    return $p
}
# The script calls `python3`, which is what ubuntu-latest has and what this box
# does not (the Store alias prints an ad and exits non-zero). A one-line shim on
# PATH lets the UNMODIFIED script run here -- so what is exercised is the exact
# command line CI runs, not a special-cased one.
function New-Python3Shim([string]$WorkDir, [string]$Interp) {
    $exe = (Get-Command $Interp -ErrorAction SilentlyContinue)
    if (-not $exe) { return $null }
    $shimDir = Join-Path $WorkDir 'shim'
    New-Item -ItemType Directory -Path $shimDir -Force | Out-Null
    $body = "#!/bin/sh`nexec `"" + (ConvertTo-MsysPath $exe.Source) + "`" `"`$@`"`n"
    [IO.File]::WriteAllText((Join-Path $shimDir 'python3'), $body, (New-Object Text.UTF8Encoding $false))
    return $shimDir
}

$bash = Get-BashPath
if (-not $bash) {
    Skip 'G1-G8, H1-H9 publish script behavior' 'no Git Bash on this box'
} elseif (-not $interp) {
    Skip 'G1-G8, H1-H9 publish script behavior' 'no python 3 interpreter on PATH'
} else {
    $g = Join-Path $env:TEMP ('ghoztty-t353-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
    New-Item -ItemType Directory -Path $g -Force | Out-Null
    $savedPath = $env:PATH
    try {
        $gu       = ConvertTo-MsysPath $g
        $originW  = Join-Path $g 'origin.git'
        $brokenW  = Join-Path $g 'origin-broken.git'
        $shimDir  = New-Python3Shim $g $interp
        if ($shimDir) { $env:PATH = "$shimDir;$savedPath" }

        # -- fixture: a bare gh-pages with the real page on it, a second bare
        #    one whose page is missing the anchor, and a rival clone to push
        #    the colliding commit from.
        $setup = @'
#!/bin/sh
set -e
W="$1"; SRC_INDEX="$2"
export GIT_AUTHOR_NAME=harness GIT_AUTHOR_EMAIL=harness@example.invalid
export GIT_COMMITTER_NAME=harness GIT_COMMITTER_EMAIL=harness@example.invalid
cd "$W"
git init -q --bare origin.git
git init -q --bare origin-broken.git
git init -q seed
cd seed
git checkout -q -b gh-pages
cp "$SRC_INDEX" index.html
printf '<rss>appcast base</rss>\n' > appcast.xml
git add index.html appcast.xml
git commit -qm "base"
git remote add origin "$W/origin.git"
git push -q origin gh-pages
sed 's/id="win-msi-link"/id="win-msi-link-renamed"/' index.html > broken.html
mv broken.html index.html
git add index.html
git commit -qm "page with no windows anchor"
git remote add broken "$W/origin-broken.git"
git push -q broken gh-pages
cd "$W"
git clone -q --branch gh-pages --single-branch "$W/origin.git" rival
# Section H (T1089): a gh-pages whose appcast is a real Sparkle feed, one whose
# appcast has no <channel>, and a rival clone to push the website from.
for repo in origin-appcast origin-nochannel; do
    git init -q --bare "$repo.git"
    git init -q "seed-$repo"
    cd "seed-$repo"
    git checkout -q -b gh-pages
    printf '<html>website base</html>\n' > index.html
    if [ "$repo" = origin-appcast ]; then
        printf '%s\n' "<?xml version='1.0' encoding='utf-8'?>" \
            '<rss xmlns:sparkle="http://www.andymatuschak.net/xml-namespaces/sparkle" version="2.0">' \
            '    <channel>' '        <title>Ghoztty</title>' '    </channel>' '</rss>' > appcast.xml
    else
        printf '<rss version="2.0"></rss>\n' > appcast.xml
    fi
    git add index.html appcast.xml
    git commit -qm "base"
    git remote add origin "$W/$repo.git"
    git push -q origin gh-pages
    cd "$W"
done
git clone -q --branch gh-pages --single-branch "$W/origin-appcast.git" rival-appcast
echo SETUP-OK
'@
        $hook = @'
#!/bin/sh
# The concurrent appcast push, staged. Fires once unless RIVAL_ALWAYS=1.
if [ "${RIVAL_ALWAYS:-0}" != "1" ]; then
    [ -e "$RIVAL_MARKER" ] && exit 0
    : > "$RIVAL_MARKER"
fi
{
    # The rival has to be CURRENT to win the race -- a rejected rival push is
    # no collision at all, and it would leave our push succeeding on attempt 1
    # while the assertions below read as a broken retry.
    git -C "$RIVAL" fetch -q origin gh-pages
    git -C "$RIVAL" reset -q --hard FETCH_HEAD
    # Section G races the appcast against the website; section H the website
    # against the appcast (RIVAL_FILE=index.html RIVAL_WORD=website).
    F="${RIVAL_FILE:-appcast.xml}"
    printf '<rss>%s %s</rss>\n' "${RIVAL_WORD:-appcast}" "$(date +%s)-$$" > "$RIVAL/$F"
    git -C "$RIVAL" add "$F"
    git -C "$RIVAL" -c user.name=rival -c user.email=rival@example.invalid \
        commit -qm "rival gh-pages push ($F)"
    git -C "$RIVAL" push origin gh-pages
} >> "$RIVAL_LOG" 2>&1
echo "hook rc=$? at $(date +%s)" >> "$RIVAL_LOG"
# Always 0: this hook stages a race, it does not veto the push. A rival that
# could not push must let our push SUCCEED, so a broken fixture reads as
# "the retry was never exercised" rather than as a passing retry test.
exit 0
'@
        $setupPath = Join-Path $g 'setup.sh'
        [IO.File]::WriteAllText($setupPath, ($setup -replace "`r`n", "`n"), (New-Object Text.UTF8Encoding $false))
        $tmplHooks = Join-Path $g 'tmpl\hooks'
        New-Item -ItemType Directory -Path $tmplHooks -Force | Out-Null
        [IO.File]::WriteAllText((Join-Path $tmplHooks 'pre-push'), ($hook -replace "`r`n", "`n"), (New-Object Text.UTF8Encoding $false))

        $setupOut = & $bash (ConvertTo-MsysPath $setupPath) "$gu" (ConvertTo-MsysPath $indexPath) 2>&1
        if ("$setupOut" -notmatch 'SETUP-OK') {
            Assert "G0 fixture repos built ($setupOut)" $false
        } else {
            $pubU = ConvertTo-MsysPath $pubPath
            # git.exe reads these out of the environment, and MSYS does not
            # path-convert environment variables the way it converts argv --
            # so they are drive-letter paths with forward slashes, which both
            # bash and native git resolve.
            $gw = $g -replace '\\', '/'
            $rivalLog = Join-Path $g 'rival.log'
            $env:WEBSITE_PUSH_BACKOFF = '0'   # the loop's sleep, not its logic
            $env:RIVAL = "$gw/rival"
            $env:RIVAL_MARKER = "$gw/collided.once"
            $env:RIVAL_LOG = "$gw/rival.log"

            function Invoke-Publish($originPath, $version, $clone) {
                $out = & $bash $pubU $originPath $version "$gu/$clone" 2>&1
                return [pscustomobject]@{ Out = ("$out"); Code = $LASTEXITCODE }
            }
            function GhPages($repo, $file) {
                $t = & git -C $repo show "gh-pages:$file" 2>$null
                return ($t -join "`n")
            }
            function CommitCount($repo) {
                return [int](& git -C $repo rev-list --count gh-pages 2>$null)
            }

            # -- G1: the ordinary path. Clone, rewrite, commit, push, first try.
            $r1 = Invoke-Publish "$gu/origin.git" '9.9.9' 'clone1'
            AssertEq 'G1 publish exits 0 on an uncontended push' 0 $r1.Code
            Assert 'G1b it says which attempt succeeded' ($r1.Out -match 'website updated \(attempt 1\)')
            $page1 = GhPages $originW 'index.html'
            Assert 'G2 gh-pages now offers win-v9.9.9' ($page1 -match 'win-v9\.9\.9')
            Assert 'G2b and the macOS download is untouched' ($page1 -match 'arm64\.dmg')
            $countAfter1 = CommitCount $originW

            # -- G3: same version again. A republish must not pile empty
            #    commits onto the branch.
            $r2 = Invoke-Publish "$gu/origin.git" '9.9.9' 'clone2'
            AssertEq 'G3 a second run for the same version exits 0' 0 $r2.Code
            Assert 'G3b and says the site is already current' ($r2.Out -match 'already current')
            AssertEq 'G3c and pushed nothing' $countAfter1 (CommitCount $originW)

            # -- G4: THE POINT OF THIS SECTION. A rival push lands between our
            #    clone and our push; the retry must rebase and win.
            $env:GIT_TEMPLATE_DIR = "$gw/tmpl"
            $r3 = Invoke-Publish "$gu/origin.git" '9.9.10' 'clone3'
            Remove-Item Env:\GIT_TEMPLATE_DIR -ErrorAction SilentlyContinue
            AssertEq 'G4 publish still exits 0 when its push is rejected' 0 $r3.Code
            Assert 'G4b the rejection was real (attempt 1 lost)' `
                ($r3.Out -match 'push rejected \(attempt 1\)')
            Assert 'G4c the rebase-retry then landed it' `
                ($r3.Out -match 'website updated \(attempt 2\)')
            $page2 = GhPages $originW 'index.html'
            Assert 'G5 gh-pages carries the new version after the retry' `
                ($page2 -match 'win-v9\.9\.10')
            # The half a force-push would have destroyed: the concurrent
            # writer's file must survive, which is why this is a rebase.
            Assert 'G5b and the rival appcast push survived the retry' `
                ((GhPages $originW 'appcast.xml') -match 'appcast \d')

            # -- G6: retries are bounded. Losing every race must fail loudly
            #    rather than spin, and must leave the branch as it was.
            $env:GIT_TEMPLATE_DIR = "$gw/tmpl"
            $env:RIVAL_ALWAYS = '1'
            $env:WEBSITE_PUSH_ATTEMPTS = '2'
            $r4 = Invoke-Publish "$gu/origin.git" '9.9.11' 'clone4'
            Remove-Item Env:\GIT_TEMPLATE_DIR -ErrorAction SilentlyContinue
            Remove-Item Env:\RIVAL_ALWAYS -ErrorAction SilentlyContinue
            Remove-Item Env:\WEBSITE_PUSH_ATTEMPTS -ErrorAction SilentlyContinue
            Assert 'G6 losing every race fails' ($r4.Code -ne 0)
            Assert 'G6b and says so as a workflow error' `
                ($r4.Out -match 'could not push the website update after 2 attempts')
            Assert 'G6c and the page was left at the last version that landed' `
                ((GhPages $originW 'index.html') -match 'win-v9\.9\.10')

            # -- G7: a page the rewrite cannot retarget must fail the step,
            #    not report success over an unchanged site (T214/T303 shape).
            $r5 = Invoke-Publish "$gu/origin-broken.git" '9.9.9' 'clone5'
            Assert 'G7 a page with no windows anchor fails the publish' ($r5.Code -ne 0)
            Assert 'G7b and nothing was committed to that branch' `
                ((CommitCount $brokenW) -eq 2)

            # -- G8: called wrong is a usage error, not a mystery.
            $out6 = & $bash $pubU 2>&1
            $code6 = $LASTEXITCODE
            AssertEq 'G8 no arguments exits 2' 2 $code6
            Assert 'G8b and prints usage' ("$out6" -match 'usage: publish-windows-links\.sh')

            # ============================================================
            # H. The appcast half of the same branch (T1089). release.yml's
            #    appcast push is the OTHER writer G races against; if its
            #    retry is broken it loses to the website push, and installed
            #    Macs stop seeing updates. Same fixture, roles reversed: the
            #    rival pushes index.html, the script under test appcast.xml.
            # ============================================================
            "=== H. the appcast publish script, run ==="
            $acU      = ConvertTo-MsysPath $appcastPath
            $acOrigin = Join-Path $g 'origin-appcast.git'
            $ncOrigin = Join-Path $g 'origin-nochannel.git'
            $notesW   = Join-Path $g 'notes.json'
            [IO.File]::WriteAllText($notesW, '{"notes":"t1089 client notes"}', (New-Object Text.UTF8Encoding $false))
            $notesU   = ConvertTo-MsysPath $notesW
            $env:APPCAST_PUSH_BACKOFF = '0'
            $env:APPCAST_PUB_DATE = 'Sun, 18 Oct 2026 00:00:00 +0000'
            $sparkleNs = 'http://www.andymatuschak.net/xml-namespaces/sparkle'

            function Invoke-Appcast($originPath, $version, $sig, $clone, $notes) {
                $url = "https://example.invalid/v$version/Ghoztty-$version-arm64.dmg"
                $out = & $bash $acU $originPath $version $url $sig '12345' $notes "$gu/$clone" 2>&1
                return [pscustomobject]@{ Out = ("$out"); Code = $LASTEXITCODE }
            }
            # Facts about one version's entries, as a string: the count, then the
            # first entry's enclosure attributes and description. A string
            # because a function's array return unrolls (PS5.1 trap).
            function AppcastFacts($repo, $version) {
                $text = GhPages $repo 'appcast.xml'
                try { $x = [xml]$text } catch { return 'unparseable' }
                $m = New-Object Xml.XmlNamespaceManager $x.NameTable
                $m.AddNamespace('s', $sparkleNs)
                $items = $x.SelectNodes("/rss/channel/item[s:version='$version']", $m)
                if ($items.Count -eq 0) { return 'count=0' }
                $e = $items.Item(0).SelectSingleNode('enclosure')
                $d = $items.Item(0).SelectSingleNode('description')
                return ('count={0} url={1} sig={2} length={3} desc={4}' -f $items.Count,
                    $e.GetAttribute('url'), $e.GetAttribute('edSignature', $sparkleNs),
                    $e.GetAttribute('length'), $(if ($d) { $d.InnerText } else { '' }))
            }

            # -- H1/H2: the ordinary path.
            $h1 = Invoke-Appcast "$gu/origin-appcast.git" '9.9.9' 'SIG-ONE' 'ac1' $notesU
            AssertEq 'H1 appcast publish exits 0 on an uncontended push' 0 $h1.Code
            Assert 'H1b it says which attempt succeeded' ($h1.Out -match 'appcast pushed \(attempt 1\)')
            $f1 = AppcastFacts $acOrigin '9.9.9'
            Assert "H2 gh-pages appcast has exactly one 9.9.9 entry ($f1)" ($f1 -match '^count=1 ')
            Assert 'H2b with the download url, signature and length it was given' `
                ($f1 -match 'url=https://example\.invalid/v9\.9\.9/Ghoztty-9\.9\.9-arm64\.dmg sig=SIG-ONE length=12345 ')
            Assert 'H2c and the client release notes as its description' ($f1 -match 't1089 client notes')
            $acCount1 = CommitCount $acOrigin

            # -- H3: same release, same date. Nothing to say is not a commit.
            $h2 = Invoke-Appcast "$gu/origin-appcast.git" '9.9.9' 'SIG-ONE' 'ac2' $notesU
            AssertEq 'H3 a byte-identical re-run exits 0' 0 $h2.Code
            Assert 'H3b and says the appcast is already up to date' ($h2.Out -match 'already up to date')
            AssertEq 'H3c and pushed nothing' $acCount1 (CommitCount $acOrigin)

            # -- H3d: a re-release (new DMG, new signature) REPLACES the entry.
            $env:APPCAST_PUB_DATE = 'Sun, 18 Oct 2026 01:00:00 +0000'
            $h3 = Invoke-Appcast "$gu/origin-appcast.git" '9.9.9' 'SIG-TWO' 'ac3' $notesU
            $f3 = AppcastFacts $acOrigin '9.9.9'
            AssertEq 'H3d a re-release exits 0' 0 $h3.Code
            Assert "H3e and leaves ONE 9.9.9 entry, carrying the new signature ($f3)" `
                ($f3 -match '^count=1 .*sig=SIG-TWO ')

            # -- H4: THE POINT. The website push lands between our clone and
            #    our push; the retry must rebase and win, keeping both writes.
            $env:GIT_TEMPLATE_DIR = "$gw/tmpl"
            $env:RIVAL = "$gw/rival-appcast"
            $env:RIVAL_MARKER = "$gw/collided-appcast.once"
            $env:RIVAL_FILE = 'index.html'
            $env:RIVAL_WORD = 'website'
            $h4 = Invoke-Appcast "$gu/origin-appcast.git" '9.9.10' 'SIG-TEN' 'ac4' "$gu/no-notes.json"
            Remove-Item Env:\GIT_TEMPLATE_DIR -ErrorAction SilentlyContinue
            AssertEq 'H4 appcast publish still exits 0 when its push is rejected' 0 $h4.Code
            Assert 'H4b the rejection was real (attempt 1 lost)' `
                ($h4.Out -match 'push rejected \(attempt 1\)')
            Assert 'H4c the rebase-retry then landed it' ($h4.Out -match 'appcast pushed \(attempt 2\)')
            Assert 'H5 gh-pages appcast carries 9.9.10 after the retry' `
                ((AppcastFacts $acOrigin '9.9.10') -match '^count=1 .*sig=SIG-TEN ')
            Assert 'H5b and the earlier 9.9.9 entry is still there' `
                ((AppcastFacts $acOrigin '9.9.9') -match '^count=1 ')
            Assert 'H5c and the rival website push survived the retry' `
                ((GhPages $acOrigin 'index.html') -match 'website \d')

            # -- H6: retries are bounded, and losing every race is an error.
            $env:GIT_TEMPLATE_DIR = "$gw/tmpl"
            $env:RIVAL_ALWAYS = '1'
            $env:APPCAST_PUSH_ATTEMPTS = '2'
            $h5 = Invoke-Appcast "$gu/origin-appcast.git" '9.9.11' 'SIG-ELEVEN' 'ac5' "$gu/no-notes.json"
            Remove-Item Env:\GIT_TEMPLATE_DIR -ErrorAction SilentlyContinue
            Remove-Item Env:\RIVAL_ALWAYS -ErrorAction SilentlyContinue
            Remove-Item Env:\APPCAST_PUSH_ATTEMPTS -ErrorAction SilentlyContinue
            Assert 'H6 losing every race fails' ($h5.Code -ne 0)
            Assert 'H6b and says so as a workflow error' `
                ($h5.Out -match 'could not push the appcast to gh-pages after 2 attempts')
            AssertEq 'H6c and no 9.9.11 entry reached the branch' 'count=0' (AppcastFacts $acOrigin '9.9.11')

            # -- H7: an appcast the edit cannot place an entry in fails the
            #    step rather than reporting success over an unchanged feed.
            $h6 = Invoke-Appcast "$gu/origin-nochannel.git" '9.9.9' 'SIG-ONE' 'ac6' "$gu/no-notes.json"
            Assert 'H7 an appcast with no <channel> fails the publish' ($h6.Code -ne 0)
            Assert 'H7b and names the missing channel' ($h6.Out -match 'has no <channel>')
            AssertEq 'H7c and nothing was committed to that branch' 1 (CommitCount $ncOrigin)

            # -- H8: an EMPTY signature (a sign step that printed nothing) is
            #    refused: Sparkle rejects an update whose signature does not
            #    verify, so publishing it offers every Mac an uninstallable
            #    update. PS5.1 drops an empty native argument, so a two-line
            #    wrapper passes the empty string for real.
            $wrap = Join-Path $g 'empty-sig.sh'
            [IO.File]::WriteAllText($wrap, "#!/bin/sh`nexec `"`$1`" `"`$2`" 9.9.12 https://example.invalid/x.dmg `"`" 12345 `"`" `"`$3`"`n", (New-Object Text.UTF8Encoding $false))
            $acCountBefore = CommitCount $acOrigin
            $out7 = & $bash (ConvertTo-MsysPath $wrap) $acU "$gu/origin-appcast.git" "$gu/ac7" 2>&1
            $code7 = $LASTEXITCODE
            AssertEq 'H8 an empty signature exits 2' 2 $code7
            Assert 'H8b and says why' ("$out7" -match 'no Sparkle edSignature')
            AssertEq 'H8c and nothing was pushed' $acCountBefore (CommitCount $acOrigin)

            # -- H9: called wrong is a usage error.
            $out8 = & $bash $acU 2>&1
            $code8 = $LASTEXITCODE
            AssertEq 'H9 no arguments exits 2' 2 $code8
            Assert 'H9b and prints usage' ("$out8" -match 'usage: publish-appcast\.sh')
        }
    } finally {
        $env:PATH = $savedPath
        foreach ($v in @('WEBSITE_PUSH_BACKOFF', 'WEBSITE_PUSH_ATTEMPTS', 'RIVAL', 'RIVAL_MARKER',
                         'RIVAL_ALWAYS', 'RIVAL_LOG', 'GIT_TEMPLATE_DIR', 'RIVAL_FILE', 'RIVAL_WORD',
                         'APPCAST_PUSH_BACKOFF', 'APPCAST_PUSH_ATTEMPTS', 'APPCAST_PUB_DATE')) {
            Remove-Item ("Env:\" + $v) -ErrorAction SilentlyContinue
        }
        Remove-Item -LiteralPath $g -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# A clean green run stamps the files this harness covers (T783), so an edit to
# the publish script or the rewrite script reads as DUE until someone runs this
# again. Sections E and F need the network and SKIP without it; they cover
# neither script, so a skip there must not withhold the stamp -- the T898
# lesson about a bar that can never be met on this box.
Remove-Item -LiteralPath $siteDir -Recurse -Force -ErrorAction SilentlyContinue
Complete-TestBody  # T1039/T1511: before the stamp, which is a child process reading this run's state
if ($script:failures -eq 0) {
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $Repo 'scripts\guard-due.ps1') `
        update -Guard website-windows-links -Repo $Repo 2>&1 | ForEach-Object { "  $_" }
}

""
Write-TestVerdict -Pass $script:passes -Fail $script:failures -Skipped $script:skipped -Label 'WEBSITE-WINDOWS-DOWNLOAD'
