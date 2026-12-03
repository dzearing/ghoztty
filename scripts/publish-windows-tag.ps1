# publish-windows-tag.ps1 -- publish a Windows release by pushing its tag (T1292).
#
# THE PROBLEM THIS EXISTS FOR. The old publish path (an on-box script that
# built the MSI on this box with wixl inside the msitools Docker image; retired
# in T1328, so this is now the ONLY publisher). wixl does not run on Windows, so that path
# needs Docker Desktop -- and Docker Desktop is deliberately kept DOWN on this
# machine (its WSL2 backend once took 28 GB and buried the box), which is why
# every script here says starting it is the user's call. The daily publish was
# wired to that path, so it asked every evening for a precondition it was never
# allowed to satisfy, logged a polite SKIP, and shipped nothing. Between
# 2026-08-31 and 2026-09-03 nineteen tasks closed and the user was still
# downloading win-v1.36.0.
#
# THE PATH THAT ALREADY WORKS. .github\workflows\release-windows.yml builds the
# same artifacts on ubuntu-latest, installing msitools from source -- no Docker,
# no local wixl -- and creates the win-v<Version> release with the MSI and the
# portable ZIP attached. It fires on a `win-v*` tag push. That is how
# win-v1.35.0 and win-v1.36.0 were published. So the publish this box can always
# do is: put the tag on the commit and push it.
#
# WHAT THIS DOES, therefore, is small on purpose: check that the version is
# publishable, tag HEAD, push the tag to ORIGIN, and print where to watch. The
# artifacts are CI's job. Nothing here builds, packages, or uploads, which is
# the entire reason it can run on a box with no Docker and no release
# toolchain.
#
#   scripts\publish-windows-tag.ps1 -Version 1.36.2
#   scripts\publish-windows-tag.ps1 -Version 1.36.2 -DryRun   # everything but the push
#
# It takes the arguments daily-publish.ps1 passes (-Version, -DryRun); that
# script's -PublishScript seam exists for its acceptance test's stand-in, not for
# a second way to produce a release (T1328).
#
# ORIGIN, ALWAYS, BY NAME. This repo has `upstream` (ghostty-org/ghostty) as a
# remote and this branch's work is never offered to it (CLAUDE.md, D80). A bare
# `git push --tags` or a `gh` call without --repo can resolve there. Every
# command below names `origin` or `dzearing/ghoztty` explicitly.
#
# Acceptance: test\win32\daily-publish.ps1 (section H).
[CmdletBinding(PositionalBinding = $false)]
param(
    [Parameter(Mandatory)][string]$Version,
    # Everything except the push: useful to see the refusals fire.
    [switch]$DryRun,
    [string]$Remote = 'origin',
    # Test seam. Empty = the repo this script lives in.
    [string]$Repo = '',
    # Test seam (T1444). Empty = release-notes-author.ps1 beside this script.
    [string]$NotesAuthor = '',
    # Tag without authoring notes; says so (NOTES NOT SHIPPED) rather than
    # skipping silently.
    [switch]$NoNotes
)

$ErrorActionPreference = 'Continue'
if (-not $Repo) { $Repo = Split-Path -Parent $PSScriptRoot }
Set-Location $Repo

function Fail([string]$m) { Write-Host "publish-windows-tag: $m"; exit 1 }

# Lane A alone pushes release tags (T1984); -DryRun pushes nothing, so it stays
# open to every lane.
. (Join-Path $PSScriptRoot 'lib\LoopLane.ps1')
if (-not $DryRun -and -not (Assert-LoopLaneOwnsDelivery -Repo $Repo -What 'push release tags')) { exit 1 }

if ($Version -notmatch '^\d+\.\d+\.\d+$') { Fail "Version must be X.Y.Z (got '$Version')" }
$tag = "win-v$Version"

# Probe natives that talk on stderr without letting PS 5.1 turn their stderr
# into a terminating error.
function Invoke-Probe([scriptblock]$block) {
    $prev = $ErrorActionPreference
    $ErrorActionPreference = 'SilentlyContinue'
    try { & $block *> $null } finally { $ErrorActionPreference = $prev }
    return $LASTEXITCODE
}

$hash = (git rev-parse HEAD 2>$null)
if (-not $hash) { Fail 'could not read HEAD' }
$hash = $hash.Trim()
$short = (git rev-parse --short HEAD).Trim()

# The tag must point at a commit the remote already has: CI checks the tag out
# and builds it, and a tag on a local-only commit is a release of code nobody
# else can see.
$remoteHas = @(git branch -r --contains HEAD 2>$null)
if (-not $remoteHas.Count) {
    Fail "HEAD ($short) is not on any remote branch -- push the branch first; a release tag must point at a pushed commit"
}

# Refuse a tag that exists anywhere. Locally is the cheap check; on the remote
# is the one that matters, because a tag push that is not a fast-forward is
# rejected and would read as a mysterious publish failure.
if ((Invoke-Probe { git rev-parse -q --verify "refs/tags/$tag" }) -eq 0) {
    Fail "$tag already exists locally -- pick a higher version (daily-publish.ps1 derives one from the releases that exist)"
}
$remoteTag = @(git ls-remote --tags $Remote "refs/tags/$tag" 2>$null) | Where-Object { $_ }
if ($remoteTag.Count) {
    Fail "$tag already exists on $Remote -- pick a higher version"
}

# The release notes for THIS version (T1444). They are embedded in the exe at
# build time, so they have to be on the commit CI builds -- which means written,
# committed and pushed before the tag goes on. Without this every win-v release
# shipped whatever notes the Mac line last left behind, and What's New described
# older work as the update the user had just taken.
#
# Late notes beat no release: if the author or the commit fails, the gap is
# named (NOTES NOT SHIPPED) and the tag still goes on the commit that was
# already pushed. A new HEAD is only adopted once the remote has it, so a commit
# whose push failed can never be what a release tag points at.
$author = Join-Path $PSScriptRoot 'release-notes-author.ps1'
if (-not $NotesAuthor) { $NotesAuthor = $author }
if ($NoNotes) {
    Write-Host "NOTES NOT SHIPPED: -NoNotes was passed; $tag carries no notes of its own"
} elseif (-not (Test-Path -LiteralPath $NotesAuthor -PathType Leaf)) {
    Write-Host "NOTES NOT SHIPPED: $NotesAuthor is missing"
} else {
    $authorArgs = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $NotesAuthor,
        '-Version', $Version, '-Repo', $Repo)
    if ($DryRun) { $authorArgs += '-DryRun' }
    $authorOut = @(& powershell @authorArgs 2>&1 | ForEach-Object { "$_" })
    $authorCode = $LASTEXITCODE
    foreach ($l in $authorOut) { if ($l -notmatch '^NOTES-PATH ') { Write-Host $l } }
    $written = @($authorOut | Where-Object { $_ -match '^NOTES-PATH ' } | ForEach-Object { ($_ -replace '^NOTES-PATH ', '').Trim() })
    if ($authorCode -ne 0) {
        Write-Host "NOTES NOT SHIPPED: the notes author failed (exit $authorCode)"
        # T2908: its reason, in lines daily-publish.ps1 carries into the log.
        foreach ($l in @($authorOut | Where-Object { $_ -match '\S' -and $_ -notmatch '^NOTES' } | Select-Object -Last 5)) {
            Write-Host "NOTES AUTHOR: $($l.TrimEnd())"
        }
    } elseif ($written.Count -and -not $DryRun) {
        $msgFile = Join-Path $env:TEMP "T1444-notes-msg-$PID.txt"
        $msg = "Release notes for Ghoztty for Windows $Version`n`nWhat's New for $tag, written from the user-facing work that landed since the previous Windows release.`n"
        [IO.File]::WriteAllText($msgFile, $msg, (New-Object Text.UTF8Encoding($false)))
        # T2908: one retry on a transient no-commit failure, and the guard's
        # own reason as `NOTES GUARD:` lines, which daily-publish.ps1 logs.
        . (Join-Path $PSScriptRoot 'lib\ReleaseNotesCommit.ps1')
        $nc = Invoke-ReleaseNotesCommit -Repo $Repo -Guard (Join-Path $PSScriptRoot 'git-commit-guard.ps1') `
            -Paths $written -MessageFile $msgFile -BaseHash $hash
        if ($nc.Shipped) {
            foreach ($l in $nc.Lines) { Write-Host $l }
            $hash = $nc.Hash
            $short = (git rev-parse --short $hash).Trim()
            Write-Host "NOTES COMMITTED: $($written -join ', ') at $short, pushed"
        } else {
            Write-Host "NOTES NOT SHIPPED: the notes commit did not reach $Remote (guard exit $($nc.GuardCode), $($nc.Attempts) attempt(s)); tagging the already-pushed $short without them"
            foreach ($l in $nc.Lines) { Write-Host $l }
        }
    }
}

Write-Host "== publish $tag by tag push (commit $short, remote $Remote) =="

if ($DryRun) {
    Write-Host "== DRY RUN: would tag $short as $tag and push it to $Remote =="
    exit 0
}

# Annotated, so the tag carries who/when and shows up in `git tag -n`.
git tag -a $tag -m "Ghoztty for Windows v$Version ($short)" $hash
if ($LASTEXITCODE -ne 0) { Fail "could not create tag $tag" }

git push $Remote "refs/tags/${tag}:refs/tags/${tag}"
if ($LASTEXITCODE -ne 0) {
    # Leave no local tag behind on a failed push: the next attempt would then
    # trip the "already exists locally" refusal above and never retry.
    git tag -d $tag | Out-Null
    Fail "could not push $tag to $Remote -- local tag removed so the next attempt can retry"
}

Write-Host "== pushed $tag ($short) to $Remote =="
Write-Host "   Release (Windows) builds the MSI + portable ZIP and creates the release:"
Write-Host "   https://github.com/dzearing/ghoztty/actions/workflows/release-windows.yml"
Write-Host "   https://github.com/dzearing/ghoztty/releases/tag/$tag"
exit 0
