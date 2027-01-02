# Does the newest macOS release have its Windows half? (T579)
#
# Until the cutover a full release is TWO tag pushes: vX.Y.Z on main for macOS
# and win-vX.Y.Z on the Windows branch (T577 explains why one tag cannot do
# both). Skipping the second push produces no error anywhere: every download
# link keeps answering 200, it just hands people an old build -- that is how
# the Windows channel sat three weeks stale (T38), and how v1.32.0/v1.33.0
# shipped macOS-only for six days before this check existed.
#
# So this asserts VERSION DRIFT, not link liveness: the newest vX.Y.Z release
# and the newest win-vX.Y.Z release must carry the same version. It runs in
# two places off one implementation: on this box (the acceptance harness
# test\win32\release-parity.ps1 drives it against fixtures and, under
# -RequireNetwork, against the live repo), and in CI as fork-ci.yml's
# release-parity job on every push to the Windows branch -- the parity loop
# pushes many times a day, so a forgotten win-v tag is loud within hours
# instead of silent for weeks. It deliberately lives NOWHERE near release.yml,
# so it structurally cannot fail or delay the macOS release.
#
# Exit codes: 0 = in step (or nothing to compare), 1 = gap, 2 = could not
# answer (fetch/parse failure -- never conflate "could not look" with "looked
# and it was fine"), 3 = GitHub's API rate limit outlasted the retries.
#
# A rate limit says nothing about the releases, and the bucket is shared by
# every workflow in the repo, so it used to turn CI red for commits that had
# nothing to do with it (T3406). It is retried, and waited out when the reset
# is close. CI passes -NeutralOnRateLimit, which turns exit 3 into a ::warning::
# and exit 0; the next push asks again. Every other failure stays exit 2.
#
#   powershell -NoProfile -File scripts\check-release-parity.ps1
#   pwsh -NoProfile -File scripts/check-release-parity.ps1        # CI
#   ... -ReleasesJson fixture.json                                # tests
param(
    [string]$Repo = 'dzearing/ghoztty',
    # Path to a JSON array of release objects ({tag_name, draft, prerelease}),
    # the same shape the GitHub API returns. Fixtures for the harness; omitted
    # = ask the live API via gh.
    [string]$ReleasesJson,
    # Report a rate limit as a GitHub Actions warning and exit 0, not exit 3.
    [switch]$NeutralOnRateLimit,
    # Attempts after the first, and the wait before the first of them (it
    # doubles each time). GitHub asks for at least a minute on a secondary limit.
    [int]$MaxRetries = 2,
    [int]$RetryBaseSeconds = 60,
    # Never wait longer than this in total: the CI job has a 10 minute timeout.
    [int]$MaxWaitSeconds = 300
)

$ErrorActionPreference = 'Stop'

# ---------------------------------------------------------------------------
# Load the release list.
# ---------------------------------------------------------------------------
$releases = $null
if ($ReleasesJson) {
    if (-not (Test-Path -LiteralPath $ReleasesJson)) {
        Write-Output "ERROR: releases fixture not found: $ReleasesJson"
        exit 2
    }
    try {
        # Assignment, not @(pipeline): under PS 5.1 ConvertFrom-Json emits a
        # JSON array as ONE pipeline item, and @() around that wraps it a
        # second time -- the loop below would then see a single inner array
        # whose member-enumerated .draft is truthy, and skip every release.
        $releases = ConvertFrom-Json -InputObject (Get-Content -LiteralPath $ReleasesJson -Raw)
    } catch {
        Write-Output "ERROR: could not parse $($ReleasesJson): $($_.Exception.Message)"
        exit 2
    }
} else {
    # --paginate + --jq '.[]' emits one JSON object per line (NDJSON), which
    # sidesteps gh's concatenated-arrays pagination output that a plain
    # ConvertFrom-Json cannot parse. per_page=100 keeps it to one page for a
    # long time; --paginate keeps it correct after that.
    $waited = 0
    for ($attempt = 0; ; $attempt++) {
        # 'Continue' around the call: under PS 5.1 'Stop' turns gh's first
        # stderr line into a terminating error, and the script then dies with
        # exit 1 -- the code that means GAP.
        $ErrorActionPreference = 'Continue'
        $raw = & gh api "repos/$Repo/releases?per_page=100" --paginate `
            --jq '.[] | {tag_name, draft, prerelease}' 2>&1
        $code = $LASTEXITCODE
        $ErrorActionPreference = 'Stop'
        if ($code -eq 0) { break }

        $message = (@($raw | ForEach-Object { "$_" }) -join "`n").Trim()
        if ($message -notmatch 'rate limit|HTTP 429') {
            Write-Output "ERROR: gh api failed for repos/$Repo/releases:"
            Write-Output "  $message"
            exit 2
        }

        # An empty primary bucket refills at a known time, and this endpoint
        # does not spend from it. Anything else is a secondary limit: back off.
        $delay = $RetryBaseSeconds * [math]::Pow(2, $attempt)
        $ErrorActionPreference = 'Continue'
        $limit = @(& gh api rate_limit --jq '.resources.core.remaining,.resources.core.reset' 2>$null)
        $ErrorActionPreference = 'Stop'
        if ($limit.Count -eq 2 -and "$($limit[0])".Trim() -eq '0' -and "$($limit[1])".Trim() -match '^\d+$') {
            $untilReset = [long]"$($limit[1])".Trim() - [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
            $delay = [math]::Max($delay, $untilReset + 2)
        }

        if ($attempt -ge $MaxRetries -or ($waited + $delay) -gt $MaxWaitSeconds) {
            $why = "COULD NOT CHECK: GitHub's API rate limit blocked the release list after $($attempt + 1) attempt(s); release parity was not checked"
            if ($NeutralOnRateLimit) {
                Write-Output "::warning title=Release parity not checked::$why"
                exit 0
            }
            Write-Output $why
            Write-Output "  $message"
            exit 3
        }
        Write-Output "rate limited by the GitHub API; retrying in ${delay}s"
        Start-Sleep -Seconds $delay
        $waited += $delay
    }
    # gh can write a notice to stderr and still succeed; only stdout is JSON.
    $lines = @($raw | Where-Object { $_ -isnot [System.Management.Automation.ErrorRecord] })
    try {
        $releases = @($lines | Where-Object { $_ } | ForEach-Object { $_ | ConvertFrom-Json })
    } catch {
        Write-Output "ERROR: could not parse gh api output: $($_.Exception.Message)"
        exit 2
    }
}

# ---------------------------------------------------------------------------
# Newest published X.Y.Z per family. Drafts and prereleases are not releases a
# user can be behind on; tags that are not exactly (win-)vX.Y.Z (tip, rc
# builds) are other channels and never part of the pair.
# ---------------------------------------------------------------------------
$macBest = $null   # [version]
$winBest = $null
$macVersions = @()
foreach ($r in $releases) {
    if ($r.draft -or $r.prerelease) { continue }
    if ($r.tag_name -match '^v(\d+\.\d+\.\d+)$') {
        $v = [version]$Matches[1]
        $macVersions += $v
        if ($null -eq $macBest -or $v -gt $macBest) { $macBest = $v }
    } elseif ($r.tag_name -match '^win-v(\d+\.\d+\.\d+)$') {
        $v = [version]$Matches[1]
        if ($null -eq $winBest -or $v -gt $winBest) { $winBest = $v }
    }
}

if ($null -eq $macBest) {
    Write-Output "NOTHING TO COMPARE: no published vX.Y.Z releases in $Repo"
    exit 0
}

if ($null -ne $winBest -and $winBest -ge $macBest) {
    if ($winBest -eq $macBest) {
        Write-Output "IN STEP: v$macBest has its matching win-v$winBest release"
    } else {
        Write-Output "IN STEP: newest Windows release win-v$winBest is ahead of newest macOS release v$macBest"
    }
    exit 0
}

# Gap. Name both ends, and say how far behind in releases (not versions):
# "3 releases behind" is what a person acts on.
$behind = @($macVersions | Sort-Object -Unique | Where-Object { $null -eq $winBest -or $_ -gt $winBest }).Count
$winDesc = 'none'
if ($null -ne $winBest) { $winDesc = "win-v$winBest" }
Write-Output "GAP: newest macOS release v$macBest has no matching win-v$macBest release"
Write-Output "  newest Windows release: $winDesc ($behind release(s) behind)"
Write-Output "  fix: push tag win-v$macBest on the Windows branch (see docs in .github/workflows/release-windows.yml)"
exit 1
