# comp-capture-audit acceptance (T4001): a harness that photographs the app's
# TOP-LEVEL window with the synchronous capture says which chrome it is
# reading, because since T3954 that capture cannot see the chrome the product
# ships.
#
#   powershell -NoProfile -File test\win32\comp-capture-audit.ps1
#
# isolation: none - a static audit over source text; nothing here launches
# ghoztty or runs a CLI verb (T680 meta-check reads this marker).
#
# Why it exists. `Get-TestWindowPixels -Sync` is PrintWindow with no flags: the
# window repaints through WM_PAINT into PrintWindow's surface. Since T3954 the
# window chrome runs on the composition chrome host by default
# (`src\apprt\win32\chrome_comp.zig`), and on that host the same WM_PAINT sends
# the desk, the gaps, the glow, the elevated overlays and the caption band to
# composition VISUALS - which a PrintWindow surface never holds. So a desk or
# caption probe through -Sync reads black. T4000 found pane-elevation.ps1
# 22-red that way while the app was fine, and its guard stamp had stayed
# CURRENT across the flip because nothing said the harness depended on the
# chrome's default. Worse than a red is the other outcome: a probe whose
# assertion happens to hold on black (a "differs from the terminal" check, a
# "no accent here" check) goes on passing over a picture of nothing.
#
# THE RULE, in the form this file checks:
#
#     A synchronous read of the app's top-level window - a
#     `Get-TestWindowPixels ... -Sync` or a `Wait-TestPaint` (always
#     synchronous) whose -Window is `$top`/`$<x>.Top` - is a finding, unless
#     the line is the `-GdiChrome` opt-out leg (it names GdiChrome), or a
#     `# comp-capture-audit: <reason>` marker sits on the line or within the
#     10 lines above it. The fix is `Get-TestChromePixels` (lib\TestDesktop.ps1),
#     which reads the composed frame - or the synchronous one when the process
#     opted the chrome out with GHOZTTY_COMP_CHROME=0.
#
# The marker states why the synchronous read is right ON THE COMPOSITION
# CHROME: the probe reads something the window still paints into its own DC
# (a flat-style rearrange header, a translucent window's alpha-resolved band),
# or it measures geometry/distinctness that holds either way. The T4000 shape
# is the fix for a probe that needs the desk: read the composed capture
# (`Get-TestWindowPixels -TornReason`, read twice) and keep the GDI chrome as a
# `-GdiChrome` leg that never stamps.
#
# The heuristic is about NAMES: a top-level window held in a variable called
# something else (`$h`, `$remote`) is not seen. That can only make the sweep
# miss a site, never invent one; T4001's triage covered those by hand.
#
# Section A gives the analyzer teeth against fixtures in both directions;
# section B sweeps test\win32 against the pending ratchet; section C proves the
# SWEEP goes red on a planted site and green once it is marked; section D
# fails a pending entry whose task has closed or whose script no longer
# offends.
param(
    [string]$Repo = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
)

$ErrorActionPreference = 'Continue'
. (Join-Path $PSScriptRoot 'lib\TestScore.ps1')

$script:failures = 0
$script:passes = 0

function Assert($name, $cond, $detail = '') {
    if ($cond) { "  PASS $name"; $script:passes++ }
    else { "  FAIL $name$(if ($detail) { " -- $detail" })"; $script:failures++ }
}

$script:MarkerReach = 10

# A variable that holds the app's top-level window, by the names this suite
# uses for one: `$top`, `$top2`, `$g.Top`, `$g2.Top`.
$script:TopVar = '\$(\w*top\w*|\w+\.top)\b'

# Findings for one script's text. Line numbers are 1-based.
#
# "Code" is the part of the line before its first `#`. That is a cut rather
# than a parse; a `#` inside a string ahead of the call could only make the
# sweep miss a site, never invent one.
function Get-CompCaptureFindings {
    param([Parameter(Mandatory = $true)][AllowEmptyString()][string]$Text)

    $lines = $Text -split "`r?`n"
    $findings = @()
    for ($i = 0; $i -lt $lines.Count; $i++) {
        $line = $lines[$i]
        $cut = $line.IndexOf('#')
        $code = if ($cut -ge 0) { $line.Substring(0, $cut) } else { $line }
        $kind = $null
        if ($code -match "Get-TestWindowPixels\b.*-Window\s+\(?$($script:TopVar)" -and $code -match '\s-Sync\b') {
            $kind = 'sync capture'
        } elseif ($code -match "Wait-TestPaint\b.*-Window\s+\(?$($script:TopVar)" -and $code -notmatch '\s-Chrome\b') {
            $kind = 'Wait-TestPaint'
        }
        if (-not $kind) { continue }
        if ($code -match 'GdiChrome') { continue }
        $from = [Math]::Max(0, $i - $script:MarkerReach)
        if ((($lines[$from..$i]) -join "`n") -match '#\s*comp-capture-audit:[ \t]*\S') { continue }
        $findings += [pscustomobject]@{ Line = $i + 1; Kind = $kind; Text = $line.Trim() }
    }
    return , @($findings)
}

# Scripts not yet converted, each with the OPEN task that converts it (or
# marks it). This list may only SHRINK: section D fails an entry that no
# longer offends or whose task is closed, and section B fails an offender that
# is not listed.
$script:CompCapturePending = @{
}

function Invoke-CompCaptureSweep {
    param([Parameter(Mandatory = $true)][string]$Dir)
    $scanned = @()
    $offenders = @()
    foreach ($f in (Get-ChildItem -LiteralPath $Dir -Filter '*.ps1')) {
        if ($f.Name -eq 'comp-capture-audit.ps1') { continue }
        $text = Get-Content -LiteralPath $f.FullName -Raw
        if (-not $text) { continue }
        $scanned += $f.Name
        foreach ($find in (Get-CompCaptureFindings -Text $text)) {
            $offenders += [pscustomobject]@{ File = $f.Name; Line = $find.Line; Kind = $find.Kind; Text = $find.Text }
        }
    }
    return [pscustomobject]@{ Scanned = @($scanned); Offenders = @($offenders) }
}

function Get-TaskStatus([string]$id) {
    $p = Join-Path $Repo "docs\design\windows-parity-tasks\$id.md"
    if (-not (Test-Path -LiteralPath $p)) { return $null }
    $m = Select-String -LiteralPath $p -Pattern '^status:\s*"?([a-z-]+)' | Select-Object -First 1
    if ($null -eq $m) { return $null }
    return $m.Matches[0].Groups[1].Value
}

# ============================================================================
"== A: the analyzer catches the shapes it exists for, and only those"
# ============================================================================

$found = Get-CompCaptureFindings -Text '    $shot = Get-TestWindowPixels -Window $top -Sync'
Assert 'A1 a synchronous capture of $top is a finding' ($found.Count -eq 1)
Assert 'A2 the finding names the line and the kind' `
    ($found.Count -eq 1 -and $found[0].Line -eq 1 -and $found[0].Kind -eq 'sync capture') `
    ($found | ForEach-Object { "$($_.Line):$($_.Kind)" })
Assert 'A3 $g.Top and a parenthesised window are the top window too' `
    ((Get-CompCaptureFindings -Text "`$s = Get-TestWindowPixels -Window `$g.Top -Sync`n`$s = Get-TestWindowPixels -Window (`$top) -Sync -AllowUniform").Count -eq 2)
Assert 'A4 Wait-TestPaint on the top window is a finding (it polls synchronously by default)' `
    ((Get-CompCaptureFindings -Text '    $w = Wait-TestPaint -Window $top -KeepShot -Until {').Count -eq 1)
Assert 'A4b Wait-TestPaint -Chrome is not (it polls through Get-TestChromePixels)' `
    ((Get-CompCaptureFindings -Text '    $w = Wait-TestPaint -Window $top -Chrome -KeepShot -Until {').Count -eq 0)
Assert 'A5 the chrome capture helper is not a finding' `
    ((Get-CompCaptureFindings -Text '    $s = Get-TestChromePixels -Window $top').Count -eq 0)
Assert 'A6 Get-TestTabExtents is not (it takes the chrome capture itself since T4001)' `
    ((Get-CompCaptureFindings -Text '    $tabs = @(Get-TestTabExtents -Window $top -Metrics $m)').Count -eq 0)
Assert 'A7 the composed capture is not a finding' `
    ((Get-CompCaptureFindings -Text "    `$s = Get-TestWindowPixels -Window `$top -TornReason 'composition desk'").Count -eq 0)
Assert 'A8 a synchronous capture of another window (a popup, the sidebar) is not a finding' `
    ((Get-CompCaptureFindings -Text "`$s = Get-TestWindowPixels -Window `$chooser -Sync`n`$s = Get-TestWindowPixels -Window ([IntPtr]`$sb.Hwnd) -Sync").Count -eq 0)
Assert 'A9 the -GdiChrome opt-out leg is not a finding' `
    ((Get-CompCaptureFindings -Text '    if ($GdiChrome) { return Get-TestWindowPixels -Window $top -Sync }').Count -eq 0)
Assert 'A10 a comment naming the call is not a finding' `
    ((Get-CompCaptureFindings -Text '# the old Get-TestWindowPixels -Window $top -Sync read black').Count -eq 0)
$marked = @(
    '    # comp-capture-audit: flat style - the rearrange header paints into the window DC on either chrome',
    '    $shot = Get-TestWindowPixels -Window $top -Sync'
) -join "`n"
Assert 'A11 a marked site is not a finding' ((Get-CompCaptureFindings -Text $marked).Count -eq 0)
$far = $marked + "`n" + ((@('    $x = 1') * ($script:MarkerReach + 1)) -join "`n") + "`n" + '    $later = Get-TestWindowPixels -Window $top -Sync'
Assert 'A12 the marker does not blanket the rest of the file' ((Get-CompCaptureFindings -Text $far).Count -eq 1)
Assert 'A13 an empty marker excuses nothing' `
    ((Get-CompCaptureFindings -Text "    # comp-capture-audit:`n    `$s = Get-TestWindowPixels -Window `$top -Sync").Count -eq 1)

# ============================================================================
"== B: the sweep -- test\win32 against the pending ratchet"
# ============================================================================

$testDir = Join-Path $Repo 'test\win32'
$sweep = Invoke-CompCaptureSweep -Dir $testDir
Assert "B1 the sweep read the harnesses ($($sweep.Scanned.Count) files)" ($sweep.Scanned.Count -ge 300)
$unlisted = @($sweep.Offenders | Where-Object { -not $script:CompCapturePending.ContainsKey($_.File) })
Assert 'B2 every top-window synchronous read is marked, a -GdiChrome leg, or owned by an open task' `
    ($unlisted.Count -eq 0) (($unlisted | ForEach-Object { "$($_.File):$($_.Line) [$($_.Kind)] $($_.Text)" }) -join ' | ')
foreach ($o in $sweep.Offenders) {
    if ($script:CompCapturePending.ContainsKey($o.File)) {
        "  NOTE pending ($($script:CompCapturePending[$o.File])): $($o.File):$($o.Line) [$($o.Kind)]"
    }
}
foreach ($f in (Get-ChildItem -LiteralPath $testDir -Filter '*.ps1')) {
    if ($f.Name -eq 'comp-capture-audit.ps1') { continue }
    $n = @(Select-String -LiteralPath $f.FullName -Pattern '#\s*comp-capture-audit:[ \t]*\S').Count
    if ($n -gt 0) { "  NOTE marked: $($f.Name) ($n site(s))" }
}

# ============================================================================
"== C: the sweep itself goes red on a planted site (teeth)"
# ============================================================================

$plantDir = Join-Path ([System.IO.Path]::GetTempPath()) ("comp-capture-audit-" + [guid]::NewGuid().ToString('n'))
try {
    New-Item -ItemType Directory -Path $plantDir -Force | Out-Null
    $plant = Join-Path $plantDir 'planted.ps1'
    Set-Content -LiteralPath $plant -Encoding ASCII -Value @(
        '$shot = Get-TestWindowPixels -Window $top -Sync',
        '$desk = Get-TestPixel -Shot $shot -X 10 -Y 10'
    )
    $red = Invoke-CompCaptureSweep -Dir $plantDir
    Assert 'C1 a planted desk probe through -Sync is caught by the sweep' `
        ($red.Offenders.Count -eq 1 -and $red.Offenders[0].File -eq 'planted.ps1')
    Set-Content -LiteralPath $plant -Encoding ASCII -Value @(
        '# comp-capture-audit: planted - reads geometry only',
        '$shot = Get-TestWindowPixels -Window $top -Sync'
    )
    $green = Invoke-CompCaptureSweep -Dir $plantDir
    Assert 'C2 and the same tree is clean once the site is marked' ($green.Offenders.Count -eq 0)
} catch {
    "  FAIL C0 the planted sweep ran to the end -- $_"
    $script:failures++
} finally {
    if (Test-Path -LiteralPath $plantDir) { Remove-Item -LiteralPath $plantDir -Recurse -Force -ErrorAction SilentlyContinue }
}

# ============================================================================
"== D: the pending list is still live"
# ============================================================================

foreach ($name in $script:CompCapturePending.Keys) {
    $task = $script:CompCapturePending[$name]
    $still = @($sweep.Offenders | Where-Object { $_.File -eq $name }).Count
    Assert "D1 pending $name still offends (else drop the entry)" ($still -gt 0) "no finding left in $name"
    $st = Get-TaskStatus $task
    Assert "D2 pending $name is owned by an open task ($task is $st)" ($null -ne $st -and $st -ne 'done' -and $st -notlike 'skipped*') `
        "the owning task is closed or missing; mark or fix the script"
}

# --- stamp (T783 / T478) ---------------------------------------------------
Complete-TestBody
if ($script:failures -eq 0) {
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $Repo 'scripts\guard-due.ps1') `
        update -Guard comp-capture-audit -Repo $Repo 2>&1 | ForEach-Object { "  $_" }
}

""
Write-TestVerdict -Pass $script:passes -Fail $script:failures
