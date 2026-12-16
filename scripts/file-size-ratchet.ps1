<#
.SYNOPSIS
  Refuses a source file that grew past its line ceiling, and a new source file
  that is born oversized (T4393).

.DESCRIPTION
  "No mega files" was a standing rule with nothing measuring it. Window.zig was
  7,884 lines on 2026-08-31, 13,652 on 10-15, 23,377 on 11-15 and 29,849 on
  12-16 - while the tasks to split it (T1777, then T3465-T3494) sat at P2. A
  rule nobody measures is a rule that loses to every feature, one reasonable
  forty-line addition at a time.

  This is the measurement, shaped as a RATCHET so it can be switched on over a
  tree that is already in violation:

    1. scripts\file-size-budget.tsv lists every source file that is over the
       limit today, each with a CEILING (its size, rounded up to the next 100).
    2. A listed file may not exceed its ceiling.            -> GREW
    3. An unlisted file may not exceed the limit (1,500).   -> OVERSIZED
    4. A ceiling that sits 200 or more lines above its file, or names a file
       that is gone, must be tightened.                     -> SLACK
       That is what makes it a ratchet: a split has to hand its room back in
       the same commit, so the room cannot be quietly re-spent.

  New code therefore goes into a new or smaller file. For a file-as-struct
  owner (Window.zig, App.zig, ...) that is a plane file: T1013 describes the
  method and scripts\split-plane.py does the cut.

  SCOPE. Tracked files matching src/**.zig and macos/Sources/**.swift. Scripts
  are deliberately out of scope for now (T4393 files the follow-up): the guard
  registry grows by a row per new test, and capping it before it is split would
  refuse every new acceptance script.

  LINES are newline characters, the number `wc -l` prints. `check -Staged`
  measures the working-tree copy of each staged path.

  COMMANDS
    check     (default) report findings. -Staged limits it to staged files and
              is what the pre-commit hook runs; without it the whole tree is
              checked, which is what `parity-tasks.ps1 validate` runs.
    tighten   lower every ceiling to its file's size rounded up to the next
              100, and drop entries whose file is gone or back under the limit.
              Never raises anything. Run it after a split and commit the budget
              with the split.
    adopt     for a file that is ALREADY over at HEAD (a merge from main or an
              upstream pull brought it in - a merge commit is exempt from the
              hook), record the committed size as its ceiling. Needs -Reason.
              Measures the HEAD blob, so growth that is merely staged or in the
              working tree can never be adopted.
    raise     the hatch: set one file's ceiling by hand. Needs -Path, -To and
              -Reason, and the reason is written into the budget where the diff
              shows it. Never the way to land a feature - move code out instead.
    init      write a budget for a tree that has none.
    list      print the budget against the tree.

.EXAMPLE
  powershell -NoProfile -File scripts\file-size-ratchet.ps1
  powershell -NoProfile -File scripts\file-size-ratchet.ps1 check -Staged
  powershell -NoProfile -File scripts\file-size-ratchet.ps1 tighten
  powershell -NoProfile -File scripts\file-size-ratchet.ps1 adopt -Reason "main intake 2026-12-20"
  powershell -NoProfile -File scripts\file-size-ratchet.ps1 raise -Path src/x.zig -To 2100 -Reason "T9999: generated table"

.OUTPUTS
  Exit 0 = clean (or the command did its work). Exit 1 = findings. Exit 2 = the
  check could not run; a caller must not treat that as a refusal.

  ASCII-only by design (PS 5.1 on this box mangles non-ASCII on rewrite).
#>
[CmdletBinding()]
param(
    [Parameter(Position = 0)]
    [ValidateSet('check', 'tighten', 'adopt', 'raise', 'init', 'list')]
    [string]$Command = 'check',
    [switch]$Staged,
    [string]$Repo,
    [string]$Budget,
    [int]$Limit = 1500,
    [int]$Slack = 200,
    [string]$Path,
    [int]$To,
    [string]$Reason,
    [switch]$Quiet
)

$ErrorActionPreference = 'Stop'

if (-not $Repo) { $Repo = Split-Path -Parent $PSScriptRoot }
if (-not (Test-Path -LiteralPath $Repo)) {
    Write-Host "FILE SIZE RATCHET: repo not found: $Repo"
    exit 2
}
$Repo = (Resolve-Path -LiteralPath $Repo).ProviderPath
if (-not $Budget) { $Budget = Join-Path $Repo 'scripts\file-size-budget.tsv' }

# The scope, in one place. Forward slashes: these are git paths.
function Test-InScope([string]$Rel) {
    if ($Rel.StartsWith('src/') -and $Rel.EndsWith('.zig')) { return $true }
    if ($Rel.StartsWith('macos/Sources/') -and $Rel.EndsWith('.swift')) { return $true }
    return $false
}

function Get-RoundedCeiling([int]$Lines) {
    return [int]([math]::Ceiling($Lines / 100.0) * 100)
}

# Newline count of a working-tree file; -1 when it is not there.
function Get-FileLines([string]$Rel) {
    $full = Join-Path $Repo ($Rel -replace '/', '\')
    if (-not (Test-Path -LiteralPath $full -PathType Leaf)) { return -1 }
    $bytes = [System.IO.File]::ReadAllBytes($full)
    $n = 0
    $i = [Array]::IndexOf($bytes, [byte]10)
    while ($i -ge 0) {
        $n++
        $i = [Array]::IndexOf($bytes, [byte]10, $i + 1)
    }
    return $n
}

function Invoke-Git([string[]]$GitArgs) {
    Push-Location $Repo
    try {
        # 'Continue' for the call: under 5.1 a native command's stderr line is
        # an ErrorRecord even when redirected, and 'Stop' would throw on it.
        $ErrorActionPreference = 'Continue'
        $out = & git @GitArgs 2>$null
        if ($LASTEXITCODE -ne 0) { throw "git $($GitArgs -join ' ') failed in $Repo" }
        return @($out)
    } finally {
        Pop-Location
    }
}

function Get-TrackedInScope {
    $out = New-Object System.Collections.Generic.List[string]
    foreach ($rel in (Invoke-Git @('ls-files', '--', 'src', 'macos/Sources'))) {
        if ($rel -and (Test-InScope $rel)) { $out.Add($rel) }
    }
    return $out
}

# The budget: comment lines start with '#', every other line is
# ceiling<TAB>path<TAB>note. Returned as an ordered path -> entry map.
function Read-Budget {
    $map = New-Object 'System.Collections.Generic.SortedDictionary[string,object]' ([System.StringComparer]::Ordinal)
    if (-not (Test-Path -LiteralPath $Budget -PathType Leaf)) { return $map }
    foreach ($line in [System.IO.File]::ReadAllLines($Budget)) {
        $t = $line.Trim()
        if (-not $t -or $t.StartsWith('#')) { continue }
        $parts = $line.Split("`t")
        if ($parts.Count -lt 2) { throw "malformed budget line: $line" }
        $ceiling = 0
        if (-not [int]::TryParse($parts[0].Trim(), [ref]$ceiling)) { throw "malformed ceiling in budget line: $line" }
        $note = ''
        if ($parts.Count -ge 3) { $note = $parts[2].Trim() }
        $map[$parts[1].Trim()] = [pscustomobject]@{ Ceiling = $ceiling; Note = $note }
    }
    return $map
}

function Write-Budget($Map) {
    $sb = New-Object System.Text.StringBuilder
    [void]$sb.Append("# File-size budget (T4393) - read and written by scripts\file-size-ratchet.ps1.`n")
    [void]$sb.Append("# Every source file over the limit, with the line ceiling it may not exceed.`n")
    [void]$sb.Append("# Ceilings only come down: run 'tighten' after a split. Never raise one to land`n")
    [void]$sb.Append("# a feature - put the new code in another file. ceiling<TAB>path<TAB>note`n")
    foreach ($k in $Map.Keys) {
        $e = $Map[$k]
        [void]$sb.Append(("{0}`t{1}`t{2}" -f $e.Ceiling, $k, $e.Note).TrimEnd("`t"))
        [void]$sb.Append("`n")
    }
    # No BOM, LF endings: a byte-stable file whatever box wrote it.
    [System.IO.File]::WriteAllText($Budget, $sb.ToString(), (New-Object System.Text.UTF8Encoding($false)))
}

function Get-Findings($Map, [switch]$StagedOnly) {
    $findings = New-Object System.Collections.Generic.List[object]
    $scanned = 0
    if ($StagedOnly) {
        $targets = @(Invoke-Git @('diff', '--cached', '--name-only', '--diff-filter=ACMR') | Where-Object { $_ -and (Test-InScope $_) })
    } else {
        $targets = @(Get-TrackedInScope)
    }
    $seen = @{}
    foreach ($rel in $targets) {
        $seen[$rel] = $true
        $lines = Get-FileLines $rel
        if ($lines -lt 0) { continue }
        $scanned++
        if ($Map.ContainsKey($rel)) {
            $c = $Map[$rel].Ceiling
            if ($lines -gt $c) {
                $findings.Add([pscustomobject]@{ Kind = 'GREW'; File = $rel; Lines = $lines; Ceiling = $c })
            } elseif (($c - $lines) -ge $Slack) {
                $findings.Add([pscustomobject]@{ Kind = 'SLACK'; File = $rel; Lines = $lines; Ceiling = $c })
            }
        } elseif ($lines -gt $Limit) {
            $findings.Add([pscustomobject]@{ Kind = 'OVERSIZED'; File = $rel; Lines = $lines; Ceiling = $Limit })
        }
    }
    if (-not $StagedOnly) {
        foreach ($k in $Map.Keys) {
            if (-not $seen.ContainsKey($k)) {
                $findings.Add([pscustomobject]@{ Kind = 'SLACK'; File = $k; Lines = -1; Ceiling = $Map[$k].Ceiling })
            }
        }
    }
    return [pscustomobject]@{ Findings = $findings; Scanned = $scanned }
}

function Write-Findings($Findings) {
    $hard = @($Findings | Where-Object { $_.Kind -ne 'SLACK' })
    $slackOnly = @($Findings | Where-Object { $_.Kind -eq 'SLACK' })
    Write-Host ("OVERSIZED SOURCE FILE: {0} finding(s) - a source file may not grow past its ceiling (T4393):" -f $Findings.Count)
    foreach ($f in $Findings) {
        switch ($f.Kind) {
            'GREW'      { Write-Host ("  GREW       {0}: {1} lines, ceiling {2} (+{3})" -f $f.File, $f.Lines, $f.Ceiling, ($f.Lines - $f.Ceiling)) }
            'OVERSIZED' { Write-Host ("  OVERSIZED  {0}: {1} lines, limit {2} for a file not in the budget" -f $f.File, $f.Lines, $f.Ceiling) }
            'SLACK'     {
                if ($f.Lines -lt 0) { Write-Host ("  SLACK      {0}: in the budget but no longer in the tree" -f $f.File) }
                else { Write-Host ("  SLACK      {0}: {1} lines, ceiling {2} is {3} above it" -f $f.File, $f.Lines, $f.Ceiling, ($f.Ceiling - $f.Lines)) }
            }
        }
    }
    Write-Host ""
    if ($hard.Count -gt 0) {
        Write-Host "  GREW / OVERSIZED: put the new code in a new or smaller file instead. For a"
        Write-Host "  file-as-struct owner (Window.zig, App.zig, ...) that is a plane file - the"
        Write-Host "  method is in T1013 and scripts\split-plane.py does the cut; the file's own"
        Write-Host "  split tasks are in the tracker (parity-tasks.ps1 list -Status todo)."
        Write-Host "  Arrived by a merge from main or an upstream pull, so it is already at HEAD?"
        Write-Host "    powershell -NoProfile -File scripts\file-size-ratchet.ps1 adopt -Reason `"...`""
    }
    if ($slackOnly.Count -gt 0) {
        Write-Host "  SLACK: a file shrank - hand the room back, and stage the budget with it:"
        Write-Host "    powershell -NoProfile -File scripts\file-size-ratchet.ps1 tighten"
    }
}

try {
    $map = Read-Budget

    switch ($Command) {
        'check' {
            $r = Get-Findings $map -StagedOnly:$Staged
            if ($r.Findings.Count -eq 0) {
                if (-not $Quiet) {
                    Write-Host ("FILE SIZE RATCHET CLEAN: {0} file(s), {1} in the budget" -f $r.Scanned, $map.Count)
                }
                exit 0
            }
            Write-Findings $r.Findings
            exit 1
        }

        'list' {
            foreach ($k in $map.Keys) {
                $lines = Get-FileLines $k
                Write-Host ("{0,7} / {1,-7} {2}" -f $lines, $map[$k].Ceiling, $k)
            }
            exit 0
        }

        'init' {
            if ($map.Count -gt 0) {
                Write-Host "FILE SIZE RATCHET: a budget already exists at $Budget - init will not overwrite it"
                exit 2
            }
            $stamp = (Get-Date).ToString('yyyy-MM-dd')
            foreach ($rel in (Get-TrackedInScope)) {
                $lines = Get-FileLines $rel
                if ($lines -gt $Limit) {
                    $map[$rel] = [pscustomobject]@{ Ceiling = (Get-RoundedCeiling $lines); Note = "baseline $stamp" }
                }
            }
            Write-Budget $map
            Write-Host ("FILE SIZE RATCHET: wrote {0} baseline ceiling(s) to {1}" -f $map.Count, $Budget)
            exit 0
        }

        'tighten' {
            $changed = 0
            foreach ($k in @($map.Keys)) {
                $lines = Get-FileLines $k
                if ($lines -lt 0) {
                    [void]$map.Remove($k); $changed++
                    Write-Host ("  dropped  {0} (no longer in the tree)" -f $k)
                    continue
                }
                if ($lines -le $Limit) {
                    [void]$map.Remove($k); $changed++
                    Write-Host ("  dropped  {0} ({1} lines - back under the limit of {2})" -f $k, $lines, $Limit)
                    continue
                }
                $new = Get-RoundedCeiling $lines
                if ($new -lt $map[$k].Ceiling) {
                    Write-Host ("  lowered  {0}: {1} -> {2} ({3} lines)" -f $k, $map[$k].Ceiling, $new, $lines)
                    $map[$k].Ceiling = $new; $changed++
                }
            }
            if ($changed -gt 0) { Write-Budget $map }
            Write-Host ("FILE SIZE RATCHET: tightened {0} entr{1}" -f $changed, $(if ($changed -eq 1) { 'y' } else { 'ies' }))
            exit 0
        }

        'adopt' {
            if (-not $Reason) { Write-Host "FILE SIZE RATCHET: adopt needs -Reason (what brought the growth in)"; exit 2 }
            $stamp = (Get-Date).ToString('yyyy-MM-dd')
            $adopted = 0
            $r = Get-Findings $map
            foreach ($f in @($r.Findings | Where-Object { $_.Kind -ne 'SLACK' })) {
                # Measured at HEAD on purpose: only growth that is already
                # history can be adopted, never what this commit is adding.
                $headLines = -1
                Push-Location $Repo
                try {
                    $ErrorActionPreference = 'Continue'
                    $blob = & git cat-file -p ("HEAD:" + $f.File) 2>$null
                    if ($LASTEXITCODE -eq 0) { $headLines = @($blob).Count }
                } finally { Pop-Location }
                $floor = $Limit
                if ($map.ContainsKey($f.File)) { $floor = $map[$f.File].Ceiling }
                if ($headLines -le $floor) {
                    Write-Host ("  refused  {0}: over only in the working tree ({1} at HEAD) - that is new growth, not an arrival" -f $f.File, $headLines)
                    continue
                }
                $new = Get-RoundedCeiling $headLines
                $map[$f.File] = [pscustomobject]@{ Ceiling = $new; Note = "adopted $stamp`: $Reason" }
                Write-Host ("  adopted  {0}: ceiling {1} ({2} lines at HEAD)" -f $f.File, $new, $headLines)
                $adopted++
            }
            if ($adopted -gt 0) { Write-Budget $map }
            Write-Host ("FILE SIZE RATCHET: adopted {0} file(s)" -f $adopted)
            exit 0
        }

        'raise' {
            if (-not $Path -or -not $To -or -not $Reason) {
                Write-Host "FILE SIZE RATCHET: raise needs -Path, -To and -Reason"
                exit 2
            }
            $rel = $Path -replace '\\', '/'
            if (-not (Test-InScope $rel)) { Write-Host "FILE SIZE RATCHET: $rel is not in scope"; exit 2 }
            $stamp = (Get-Date).ToString('yyyy-MM-dd')
            $map[$rel] = [pscustomobject]@{ Ceiling = $To; Note = "raised $stamp`: $Reason" }
            Write-Budget $map
            Write-Host ("FILE SIZE RATCHET: {0} ceiling set to {1}" -f $rel, $To)
            exit 0
        }
    }
} catch {
    Write-Host ("FILE SIZE RATCHET: could not run - {0}" -f $_.Exception.Message)
    exit 2
}
