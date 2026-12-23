<#
.SYNOPSIS
    T4552 - is any chrome button painting its own fill, corner or hover instead
    of using the shared component?

.DESCRIPTION
    Sweeps src\apprt\win32\*.zig with scripts\lib\ButtonPaintAudit.ps1 and
    holds the result against scripts\button-paint-baseline.json, which may only
    shrink. `parity-tasks.ps1 validate` relays a finding as HAND-PAINTED BUTTON.

    Exit 0: clean. Exit 1: findings (printed). Exit 2: the check could not run
    (no tree, no baseline) - which is never a reason to stop a turn.

    Acceptance: test\win32\button-component-audit.ps1.

.EXAMPLE
    powershell -NoProfile -File scripts\button-paint-check.ps1 check
#>
[CmdletBinding()]
param(
    [Parameter(Position = 0)][ValidateSet('check')][string]$Mode = 'check',
    [string]$Repo,
    [switch]$Quiet
)

$ErrorActionPreference = 'Continue'
if (-not $Repo) { $Repo = Split-Path $PSScriptRoot -Parent }
. (Join-Path $PSScriptRoot 'lib\ButtonPaintAudit.ps1')

$r = Invoke-ButtonPaintCheck -Repo $Repo
if ($r.Error) {
    Write-Host "BUTTON PAINT: could not run - $($r.Error)"
    exit 2
}
$problems = $r.Problems
if ($problems.Count -eq 0) {
    if (-not $Quiet) {
        Write-Host ("BUTTON PAINT: clean ({0} baseline site(s) in {1} file(s), all owned)" -f $r.Findings.Count, $r.Baseline.Keys.Count)
    }
    exit 0
}
Write-Host ("BUTTON PAINT: {0} problem(s) - a button is painted outside chrome_button_paint, or the baseline moved the wrong way (T4552)" -f $problems.Count)
foreach ($p in $problems) { Write-Host ("  {0,-12} {1}" -f $p.Code, $p.Text) }
Write-Host '  (rules: docs/claude/win32-ui.md; ask directly: scripts\button-paint-check.ps1)'
exit 1
