# ButtonPaintAudit (T4552) - who paints a button's fill, corner or hover.
#
# THE RULE. One control, one implementation (user directive, 2026-12-22;
# CLAUDE.md "Non-negotiables", the shared-components bullet): a button's size, corner radius,
# colours and every state belong to the shared component -
# `chrome_button.zig` / `chrome_button_paint.zig`, over the geometry in
# `icon_button.zig` / `icon_button_paint.zig`. A call site says WHAT the
# control is and never paints its fill itself.
#
# Why a check and not prose: the design system already said "one icon-button
# size, one fill treatment" and five separate painters grew anyway. The user
# reported it (T4552's Summary quotes them): the info icon bright white while
# its neighbours were grey, square corners beside round ones, a hover with no
# background. This module gives the rule the same teeth the file-size ratchet
# (T4393) gave the line ceilings.
#
# WHAT IS A FINDING. Two shapes, both read from `src\apprt\win32\*.zig` with
# comments, string literals and `test` blocks removed:
#
#   helper      a call into the component's own fill internals -
#               icon_button.fillRegion / fillDelta / paintsFill -
#               from anywhere but the component. Those are how the component
#               computes its hover; a site calling them is building a second
#               copy of it.
#   hover-fill  a fill primitive (FillRect, FillRgn, RoundRect,
#               CreateRoundRectRgn, fillRect, fillRound, fillRoundRect,
#               roundRect) within $HoverWindow lines of a hover / pressed / hot
#               condition, unless that window takes its paint from
#               `list_selection` (a list row is a different, named control).
#   text-button a function whose NAME says it is a button (button / action /
#               verb) that both fills and draws text - a labelled button
#               painted by hand (T4560). One finding per function. A text
#               button is `text_button_paint.frame` plus the site's label;
#               a function that calls a fill primitive itself and writes a
#               label on it is a second text-button painter. The name is
#               the signal because a filled badge or chip with a label is
#               not a button; the limit is that a hand-painted button in a
#               function named for something else is not seen.
#
# A fill primitive's own DECLARATION (`fn fillRound(`) is not a call and is
# never a finding.
#
# WHO IS EXEMPT. The component files, and the two named non-button controls
# whose own modules own their state paint: list rows (`list_selection.zig`)
# and tabs (`tab_shape.zig`).
#
# THE BASELINE. `scripts\button-paint-baseline.json` lists today's offenders,
# per file and per kind, each with an `owner` task that migrates it onto the
# component or a `why` saying it is not a button (a divider, a gutter line). It
# may only SHRINK: a count above it is a new hand-painted button, a count below
# it is a stale entry (lower it with -UpdateBaseline in the fixing commit), an
# entry or count added against HEAD's baseline is refused, and the total may
# never exceed $ButtonPaintSeedTotal. An entry whose owner task has closed is
# also refused - the task said it would remove the site.
#
# Consumers: scripts\button-paint-check.ps1 (the check `validate` relays),
# test\win32\button-component-audit.ps1 (the acceptance harness).

Set-StrictMode -Off

# The component, and the named non-button controls that paint their own states.
$ButtonPaintExemptFiles = @(
    'icon_button.zig',
    'icon_button_paint.zig',
    'chrome_button.zig',
    'chrome_button_paint.zig',
    'text_button.zig',
    'text_button_paint.zig',
    'list_selection.zig',
    'tab_shape.zig'
)

# The baseline's total on the day it was written (2026-12-22). The total may
# only go down from here; raising this number is the one way to grow the list,
# and it is a visible edit to a file whose header says not to.
$ButtonPaintSeedTotal = 33

$HoverWindow = 8
# A list row computes its paint (list_selection.rowPaint) a few lines before
# it fills its indicator bar, further back than the hover window.
$ListRowWindow = 20

$ButtonPaintFillPattern = '(?<![A-Za-z0-9_])(?<!\bfn\s+)(FillRect|FillRgn|RoundRect|CreateRoundRectRgn|fillRect|fillRound|fillRoundRect|roundRect)\s*\('
$ButtonPaintHelperPattern = '\bicon_button\.(fillRegion|fillDelta|paintsFill)\s*\('
# A function whose name says it paints a button, and a text draw in it.
$ButtonPaintFnPattern = '^\s*(?:pub\s+)?(?:inline\s+)?fn\s+([A-Za-z0-9_]+)\s*\('
$ButtonPaintButtonNamePattern = '(?i)button|action|verb'
$ButtonPaintTextPattern = '(?<![A-Za-z0-9_])(drawText|DrawTextW|drawTextCentered|TextOutW|ExtTextOutW|drawWith)\s*\('
$ButtonPaintKinds = @('helper', 'hover-fill', 'text-button')
$ButtonPaintHoverPattern = '(?i)(?<![A-Za-z0-9])(hover\w*|hovered|pressed|is_hot|hot)(?![A-Za-z0-9])|_hover\b|_hot\b|\.hot\b'

function Remove-ButtonPaintNoise {
    # One line of Zig without its string literals and line comment.
    param([string]$Line)
    $s = [regex]::Replace($Line, '"(?:[^"\\]|\\.)*"', '""')
    $s = [regex]::Replace($s, "'(?:[^'\\]|\\.)*'", "''")
    $i = $s.IndexOf('//')
    if ($i -ge 0) { $s = $s.Substring(0, $i) }
    if ($s.TrimStart().StartsWith('\\')) { return '' }  # a multiline string line
    return $s
}

function Get-ButtonPaintCode {
    # The file's lines with noise removed and `test` blocks blanked, so line
    # numbers still match the file.
    param([string[]]$Lines)
    $out = New-Object System.Collections.Generic.List[string]
    $inTest = $false
    foreach ($raw in $Lines) {
        if (-not $inTest -and $raw -match '^test\s+"') { $inTest = $true }
        if ($inTest) {
            $out.Add('')
            if ($raw -match '^\}') { $inTest = $false }
            continue
        }
        $out.Add((Remove-ButtonPaintNoise $raw))
    }
    return , $out.ToArray()
}

function Get-ButtonPaintFindings {
    # Findings for one file. -Name is the file name the exemption list and the
    # baseline key on; -Lines supplies the text (fixtures pass it directly).
    param(
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][AllowNull()][AllowEmptyCollection()][AllowEmptyString()][string[]]$Lines
    )
    $found = New-Object System.Collections.Generic.List[object]
    if ($ButtonPaintExemptFiles -icontains $Name) { return , $found.ToArray() }
    if ($null -eq $Lines) { return , $found.ToArray() }
    $code = Get-ButtonPaintCode -Lines $Lines
    # text-button: per function, the first fill line of a button-named
    # function that also draws text.
    $fnName = $null; $fnFill = -1; $fnText = $false
    $flush = {
        if ($fnName -and $fnFill -ge 0 -and $fnText -and $fnName -match $ButtonPaintButtonNamePattern) {
            $found.Add([pscustomobject]@{ File = $Name; Line = $fnFill + 1; Kind = 'text-button'; Text = $Lines[$fnFill].Trim() })
        }
    }
    for ($i = 0; $i -lt $code.Count; $i++) {
        $c = $code[$i]
        if (-not $c) { continue }
        if ($c -match $ButtonPaintFnPattern) {
            # The name first: the flush's own -match overwrites $Matches.
            $nextName = $Matches[1]
            . $flush
            $fnName = $nextName; $fnFill = -1; $fnText = $false
        }
        if ($fnName) {
            if ($fnFill -lt 0 -and $c -match $ButtonPaintFillPattern) { $fnFill = $i }
            if ($c -match $ButtonPaintTextPattern) { $fnText = $true }
        }
        if ($c -match $ButtonPaintHelperPattern) {
            $found.Add([pscustomobject]@{ File = $Name; Line = $i + 1; Kind = 'helper'; Text = $Lines[$i].Trim() })
        }
        if ($c -match $ButtonPaintFillPattern) {
            $from = [Math]::Max(0, $i - $HoverWindow)
            $window = ($code[$from..$i] -join "`n")
            $rowFrom = [Math]::Max(0, $i - $ListRowWindow)
            $rowWindow = ($code[$rowFrom..$i] -join "`n")
            if ($window -match $ButtonPaintHoverPattern -and $rowWindow -notmatch '\blist_selection\.') {
                $found.Add([pscustomobject]@{ File = $Name; Line = $i + 1; Kind = 'hover-fill'; Text = $Lines[$i].Trim() })
            }
        }
    }
    . $flush
    return , $found.ToArray()
}

function Get-ButtonPaintSweep {
    # Every finding under -Root (the win32 frontend), plus any -Extra files (a
    # negative control plants one without copying the tree).
    param([Parameter(Mandatory)][string]$Root, [string[]]$Extra = @())
    $all = New-Object System.Collections.Generic.List[object]
    $files = @(Get-ChildItem -LiteralPath $Root -Filter *.zig -File | ForEach-Object { $_.FullName })
    foreach ($e in $Extra) { if ($e) { $files += $e } }
    foreach ($f in $files) {
        $lines = [System.IO.File]::ReadAllLines($f)
        # Not @(...): a `return ,` of an EMPTY array would count as one item.
        $r = Get-ButtonPaintFindings -Name ([System.IO.Path]::GetFileName($f)) -Lines $lines
        foreach ($x in $r) { $all.Add($x) }
    }
    return , $all.ToArray()
}

function Get-ButtonPaintCounts {
    # file -> kind -> count, from a sweep.
    param([AllowEmptyCollection()][object[]]$Findings)
    $m = @{}
    foreach ($x in $Findings) {
        if (-not $m.ContainsKey($x.File)) { $m[$x.File] = @{ 'helper' = 0; 'hover-fill' = 0; 'text-button' = 0 } }
        $m[$x.File][$x.Kind] = $m[$x.File][$x.Kind] + 1
    }
    return $m
}

function Read-ButtonPaintBaseline {
    # The baseline as file -> @{ helper; hover-fill; owner; why }. -Json takes
    # the text (HEAD's copy, a fixture); -Path reads a file. $null when absent.
    param([string]$Path, [string]$Json)
    if (-not $Json) {
        if (-not $Path -or -not (Test-Path -LiteralPath $Path)) { return $null }
        $Json = [System.IO.File]::ReadAllText($Path)
    }
    $o = $Json | ConvertFrom-Json
    $m = @{}
    foreach ($p in $o.files.PSObject.Properties) {
        $v = $p.Value
        $m[$p.Name] = @{
            'helper'     = [int]$v.helper
            'hover-fill' = [int]$v.'hover-fill'
            'text-button' = [int]$v.'text-button'
            'owner'      = [string]$v.owner
            'why'        = [string]$v.why
        }
    }
    return $m
}

function Get-ButtonPaintTotal {
    param($Baseline)
    $t = 0
    if ($null -eq $Baseline) { return 0 }
    foreach ($k in $Baseline.Keys) { $t += [int]$Baseline[$k]['helper'] + [int]$Baseline[$k]['hover-fill'] + [int]$Baseline[$k]['text-button'] }
    return $t
}

function Compare-ButtonPaintBaseline {
    # The ratchet. Returns problem objects { Code; File; Text }:
    #   NEW        a file/kind above its baseline (or absent from it)
    #   STALE      a file/kind below its baseline
    #   GREW       an entry or count added against -Head's baseline
    #   SEED       the baseline total above $ButtonPaintSeedTotal
    #   UNOWNED    an entry with neither an owner task nor a why
    #   OWNER-CLOSED  an entry whose owner task is done or skipped
    param(
        [Parameter(Mandatory)][AllowNull()][AllowEmptyCollection()][object[]]$Findings,
        [Parameter(Mandatory)]$Baseline,
        $Head = $null,
        [hashtable]$TaskStatus = @{},
        [int]$Seed = $ButtonPaintSeedTotal
    )
    $out = New-Object System.Collections.Generic.List[object]
    if ($null -eq $Findings) { $Findings = @() }
    $cur = Get-ButtonPaintCounts -Findings $Findings
    $kinds = $ButtonPaintKinds
    $names = @($cur.Keys) + @($Baseline.Keys) | Sort-Object -Unique
    foreach ($n in $names) {
        foreach ($k in $kinds) {
            # [int]: a baseline written before a kind existed has no key for
            # it, and `0 -gt $null` is true in PowerShell.
            $have = 0; if ($cur.ContainsKey($n)) { $have = [int]$cur[$n][$k] }
            $allow = 0; if ($Baseline.ContainsKey($n)) { $allow = [int]$Baseline[$n][$k] }
            if ($have -gt $allow) {
                $lines = @($Findings | Where-Object { $_.File -eq $n -and $_.Kind -eq $k } | ForEach-Object { "${n}:$($_.Line)" })
                $out.Add([pscustomobject]@{ Code = 'NEW'; File = $n; Text = "$n has $have $k site(s), baseline allows $allow - paint it with chrome_button_paint ($($lines -join ', '))" })
            } elseif ($have -lt $allow) {
                $out.Add([pscustomobject]@{ Code = 'STALE'; File = $n; Text = "$n has $have $k site(s), baseline still allows $allow - lower it: test\win32\button-component-audit.ps1 -UpdateBaseline" })
            }
        }
    }
    if ($null -ne $Head) {
        foreach ($n in $Baseline.Keys) {
            if (-not $Head.ContainsKey($n)) {
                $out.Add([pscustomobject]@{ Code = 'GREW'; File = $n; Text = "$n was added to the baseline - the list only shrinks; use the component instead" })
                continue
            }
            foreach ($k in $kinds) {
                if ([int]$Baseline[$n][$k] -gt [int]$Head[$n][$k]) {
                    $out.Add([pscustomobject]@{ Code = 'GREW'; File = $n; Text = "$n $k raised from $($Head[$n][$k]) to $($Baseline[$n][$k]) - the list only shrinks" })
                }
            }
        }
    }
    $total = Get-ButtonPaintTotal -Baseline $Baseline
    if ($total -gt $Seed) {
        $out.Add([pscustomobject]@{ Code = 'SEED'; File = ''; Text = "the baseline allows $total site(s), above the seed of $Seed it may never exceed" })
    }
    foreach ($n in $Baseline.Keys) {
        $e = $Baseline[$n]
        if (-not $e['owner'] -and -not $e['why']) {
            $out.Add([pscustomobject]@{ Code = 'UNOWNED'; File = $n; Text = "$n has no owner task and no why" })
        } elseif ($e['owner'] -and $TaskStatus.ContainsKey($e['owner'])) {
            $st = [string]$TaskStatus[$e['owner']]
            if ($st -match '^(done|skipped)') {
                $out.Add([pscustomobject]@{ Code = 'OWNER-CLOSED'; File = $n; Text = "$n is owned by $($e['owner']), which is $st - migrate the site or give it a new owner" })
            }
        }
    }
    return , $out.ToArray()
}

function Get-ButtonPaintTaskStatus {
    # owner id -> status, read from the task files' frontmatter.
    param([Parameter(Mandatory)][string]$TaskDir, [string[]]$Ids)
    $m = @{}
    foreach ($id in ($Ids | Where-Object { $_ } | Sort-Object -Unique)) {
        $p = Join-Path $TaskDir "$id.md"
        if (-not (Test-Path -LiteralPath $p)) { $m[$id] = 'missing'; continue }
        foreach ($l in [System.IO.File]::ReadLines($p)) {
            if ($l -match '^status:\s*"?([^"]*)"?\s*$') { $m[$id] = $Matches[1]; break }
        }
    }
    return $m
}

function Invoke-ButtonPaintCheck {
    # The whole check against a repo: sweep, baseline, HEAD's baseline, owners.
    # Returns { Problems; Findings; Baseline; Error }.
    param([Parameter(Mandatory)][string]$Repo, [string[]]$Extra = @())
    $root = Join-Path $Repo 'src\apprt\win32'
    $bpath = Join-Path $Repo 'scripts\button-paint-baseline.json'
    if (-not (Test-Path -LiteralPath $root)) { return [pscustomobject]@{ Error = "no $root" } }
    $base = Read-ButtonPaintBaseline -Path $bpath
    if ($null -eq $base) { return [pscustomobject]@{ Error = "no baseline at $bpath" } }
    $sweep = Get-ButtonPaintSweep -Root $root -Extra $Extra
    $head = $null
    Push-Location $Repo
    try {
        $ErrorActionPreference = 'Continue'
        $blob = & git show 'HEAD:scripts/button-paint-baseline.json' 2>$null
        if ($LASTEXITCODE -eq 0 -and $blob) { $head = Read-ButtonPaintBaseline -Json (@($blob) -join "`n") }
    } catch { $head = $null } finally { Pop-Location }
    $owners = @($base.Keys | ForEach-Object { $base[$_]['owner'] })
    $status = Get-ButtonPaintTaskStatus -TaskDir (Join-Path $Repo 'docs\design\windows-parity-tasks') -Ids $owners
    $problems = Compare-ButtonPaintBaseline -Findings $sweep -Baseline $base -Head $head -TaskStatus $status
    return [pscustomobject]@{ Problems = $problems; Findings = $sweep; Baseline = $base; Error = $null }
}
