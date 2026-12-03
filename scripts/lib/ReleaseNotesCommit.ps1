# ReleaseNotesCommit.ps1 -- commit a release's notes through the commit guard,
# and say WHY when that fails (T2908).
#
# publish-windows-tag.ps1 commits the version's release notes before it tags
# (T1444). On 2026-11-10 that commit failed for win-v1.54.11 (guard exit 6) and
# the publish log said only "NOTES NOT SHIPPED ... (guard exit 6)": the guard's
# own error lines were printed indented to the console of a DETACHED run,
# because daily-publish.ps1 logs only lines that start with `NOTES `. The same
# guard command succeeded by hand minutes later, so the cause was transient
# (an index.lock or a commit hold from the other lane) - and undiagnosable.
#
# So this does two things:
#   - one retry, after a short pause, when the first attempt created NO commit
#     (HEAD unchanged). That is the transient shape: another lane's hold or
#     index.lock. A commit that WAS made and failed to push is not retried - a
#     second commit attempt would only say "no commit was created".
#   - every failure line it reports starts with `NOTES `, so daily-publish
#     carries it into the publish log: `NOTES GUARD: <line>` for the guard's
#     tail, `NOTES RETRY: ...` for the retry itself.
#
# Acceptance: section V of test\win32\daily-publish.ps1.

function Invoke-ReleaseNotesCommit {
    param(
        [Parameter(Mandatory)][string]$Repo,
        [Parameter(Mandatory)][string]$Guard,
        [Parameter(Mandatory)][string[]]$Paths,
        [Parameter(Mandatory)][string]$MessageFile,
        # The already-pushed HEAD the tag falls back to.
        [Parameter(Mandatory)][string]$BaseHash,
        [int]$RetryDelaySeconds = 5,
        [int]$TailLines = 8
    )
    $lines = New-Object System.Collections.Generic.List[string]
    $attempts = 0
    $guardCode = -1
    $guardOut = @()
    $head = $BaseHash
    while ($attempts -lt 2) {
        $attempts++
        # The guard deletes a message file once it has been committed, and
        # refuses a missing one; a retry needs the message back.
        $msgText = if (Test-Path -LiteralPath $MessageFile) { [IO.File]::ReadAllText($MessageFile) } else { $null }
        $guardOut = @(& powershell -NoProfile -ExecutionPolicy Bypass -File $Guard commit -Repo $Repo `
                -Paths ($Paths -join ',') -MessageFile $MessageFile 2>&1 | ForEach-Object { "$_" })
        $guardCode = $LASTEXITCODE
        $h = (git -C $Repo rev-parse HEAD 2>$null)
        $head = if ($h) { "$h".Trim() } else { '' }
        if ($guardCode -eq 0) { break }
        if ($head -and $head -ne $BaseHash) { break }   # committed, push failed: no retry
        if ($attempts -lt 2) {
            $why = @($guardOut | Where-Object { $_ -match '\S' } | Select-Object -Last 1)
            $lines.Add("NOTES RETRY: guard exit $guardCode with no commit made ($(if ($why.Count) { $why[0].Trim() } else { 'no output' })); retrying once in ${RetryDelaySeconds}s")
            if ($null -ne $msgText -and -not (Test-Path -LiteralPath $MessageFile)) {
                [IO.File]::WriteAllText($MessageFile, $msgText, (New-Object Text.UTF8Encoding($false)))
            }
            if ($RetryDelaySeconds -gt 0) { Start-Sleep -Seconds $RetryDelaySeconds }
        }
    }
    $onRemote = $false
    if ($guardCode -eq 0 -and $head -and $head -ne $BaseHash) {
        $onRemote = [bool](@(git -C $Repo branch -r --contains $head 2>$null).Count)
    }
    if (-not $onRemote) {
        $tail = @($guardOut | Where-Object { $_ -match '\S' } | Select-Object -Last $TailLines)
        if (-not $tail.Count) { $tail = @('(the guard printed nothing)') }
        foreach ($l in $tail) { $lines.Add("NOTES GUARD: $($l.TrimEnd())") }
    }
    return [pscustomobject]@{
        Shipped   = $onRemote
        Hash      = $(if ($onRemote) { $head } else { $BaseHash })
        GuardCode = $guardCode
        Attempts  = $attempts
        Lines     = $lines.ToArray()
    }
}
