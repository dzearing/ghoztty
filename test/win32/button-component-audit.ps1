<#
.SYNOPSIS
    T4552 acceptance - chrome code may not paint a button's fill, corner or
    hover outside the shared component, and the offender list only shrinks.

.DESCRIPTION
    THE DEFECT: the user, 2026-12-22 - "All of your buttons are different
    sizes, different hover effects, completely inconsistent ... All of these
    should be the same component." Five separate painters had grown although
    the design system said, in prose, one icon-button size and one fill
    treatment. T4549-T4551 put the sidebar and the pane header on
    chrome_button; this is the check that keeps the next button from getting
    its own look again (scripts\lib\ButtonPaintAudit.ps1 holds the analyzer,
    scripts\button-paint-check.ps1 is what validate relays).

      A. The analyzer against fixtures: a call into icon_button's fill
         internals and a hover-conditioned fill are findings; a list row, a
         fill with no hover, the component's own files, comments, strings and
         test blocks are not.

      A6-A9 (T4560). A text button painted by hand - a function named for a
         button that fills and draws its label - is a `text-button` finding,
         once per function; a labelled badge is not, and neither is a fill
         primitive's own declaration.

      B. The ratchet against fixture baselines: a new site (NEW), a fixed site
         the baseline still allows (STALE), an entry or count added against
         HEAD's baseline (GREW), a total over the seed (SEED), an entry with no
         owner and no why (UNOWNED), an owner task that has closed
         (OWNER-CLOSED).

      C. The real tree is clean against the committed baseline, every owner is
         an open task, and every ownerless entry says why it is not a button.

      D. The teeth (T1133): a planted scratch file that paints its own hover
         fill is exactly one NEW problem against the real tree, and validate,
         pointed at a fixture repo, reports HAND-PAINTED BUTTON and fails.

      E. The scan is not passing because it recognises nothing.

    -NegativeControl plants the scratch file into section C's real-tree check,
    so the run must score exactly 1 failure (C1).

    -UpdateBaseline LOWERS the baseline to the current sweep (the commit that
    migrates a site runs it). It never raises a count or adds a file.

    One ALL PASS / N FAILURE(S) line last, per the house convention.

.NOTES
    # persistence: launches no GUI - this reads source files and runs
    # parity-tasks.ps1 validate over a fixture; it does not build anything.
#>
[CmdletBinding()]
param(
    [switch]$NegativeControl,
    [switch]$UpdateBaseline
)

$ErrorActionPreference = 'Continue'
$Repo = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent

. (Join-Path $PSScriptRoot 'lib\TestScore.ps1')
. (Join-Path $Repo 'scripts\lib\ButtonPaintAudit.ps1')

$script:pass = 0
$script:fail = 0
function Assert([string]$name, [bool]$cond, [string]$detail = '') {
    if ($cond) { Write-Host "  PASS $name"; $script:pass++ }
    else {
        Write-Host "  FAIL $name" -ForegroundColor Red
        if ($detail) { foreach ($l in ($detail -split "`r?`n")) { if ($l.Trim()) { Write-Host "       $l" } } }
        $script:fail++
    }
}
function AssertEq([string]$name, $expected, $actual) {
    if ($expected -eq $actual) { Write-Host "  PASS $name"; $script:pass++ }
    else {
        Write-Host "  FAIL $name (expected '$expected', got '$actual')" -ForegroundColor Red
        $script:fail++
    }
}
function Get-Codes($problems) { return (($problems | ForEach-Object { "$($_.Code):$($_.File)" }) -join ',') }

$win32Root = Join-Path $Repo 'src\apprt\win32'
$baselinePath = Join-Path $Repo 'scripts\button-paint-baseline.json'
$tmp = Join-Path $env:TEMP "ghoztty-t4552-$PID"
if (Test-Path $tmp) { Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue }
New-Item -ItemType Directory -Force $tmp | Out-Null

# The scratch offender: a new control that lights its own hover.
$plantName = 'zz_t4552_planted_button.zig'
$plantPath = Join-Path $tmp $plantName
$plantText = @(
    'fn paintMyButton(hdc: w32.HDC, box: w32.RECT, hovered: bool) void {',
    '    const c: u32 = if (hovered) 0x303030 else 0x202020;',
    '    if (brush_cache.solidBrush(c)) |brush| _ = w32.FillRect(hdc, &box, brush);',
    '}'
)
[System.IO.File]::WriteAllLines($plantPath, $plantText)

# ===========================================================================
Write-Host ''
Write-Host '== A: the analyzer'
# ===========================================================================

$fx = @'
const icon_button = @import("icon_button.zig");
fn a(state: State) void {
    const d = icon_button.fillDelta(state, true);
    const f = icon_button.fillRegion(m, box);
    _ = d; _ = f;
}
fn b(hdc: HDC, hovered: bool) void {
    const c = if (hovered) light else dark;
    fillRound(hdc, box, 4, c);
}
fn row(hdc: HDC, hovered: bool) void {
    const sel = list_selection.rowPaint(surface, accent, .{ .hovered = hovered });
    if (sel.fill) |f| fillRound(hdc, r, radius, rgb(f));
}
fn plain(hdc: HDC) void {
    _ = w32.FillRect(hdc, &area, bg_brush);
}
// icon_button.fillDelta(.hover, true) in a comment
const msg = "icon_button.fillRegion(m, b)";
test "a fixture" {
    const d = icon_button.fillDelta(.hover, true);
    if (hovered) fillRound(hdc, box, 4, c);
}
'@ -split "`n" | ForEach-Object { $_.TrimEnd("`r") }
$found = Get-ButtonPaintFindings -Name 'fx.zig' -Lines $fx
$desc = (($found | ForEach-Object { "$($_.Line):$($_.Kind)" }) -join ',')
AssertEq 'A1 the two helper calls and the hovered fill are found; the list row, the plain fill, the comment, the string and the test block are not' '3:helper,4:helper,9:hover-fill' $desc
$exempt = Get-ButtonPaintFindings -Name 'chrome_button_paint.zig' -Lines $fx
AssertEq 'A2 the component''s own file is exempt' 0 @($exempt).Count
$exempt2 = Get-ButtonPaintFindings -Name 'tab_shape.zig' -Lines $fx
AssertEq 'A3 tabs (tab_shape.zig) are a named non-button control' 0 @($exempt2).Count
$planted = Get-ButtonPaintFindings -Name $plantName -Lines $plantText
AssertEq 'A4 the scratch offender is one hover-fill finding' '3:hover-fill' (($planted | ForEach-Object { "$($_.Line):$($_.Kind)" }) -join ',')
$tb = @'
fn button(w: *W, hdc: HDC, label: []const u8) i32 {
    SettingsWindow.roundRect(hdc, r, 4, cr(p.field), cr(p.boundary), 1);
    _ = w.text.drawText(hdc, r.x, r.y, label, .{}, .caption, cr(p.text), true);
    fillRect(hdc, under, c);
    return r.w;
}
fn badge(hdc: HDC, label: []const u8) i32 {
    roundRect(hdc, r, 4, fill, null, 1);
    _ = self.text.drawText(hdc, x, y, label, .{}, .caption, fg, true);
    return r.w;
}
pub fn drawAction(hdc: HDC, verb: []const u8) void {
    fillRound(hdc, box, 4, face);
    drawTextCentered(hdc, verb, &r);
}
fn iconButton(hdc: HDC) void {
    fillRound(hdc, box, 4, face);
}
pub fn fillRound(hdc: HDC, r: Rect, radius: i32, color: u32) void {
    const hovered = false;
}
fn chromeButton(hdc: HDC, label: []const u8) void {
    const sp = text_button_paint.frame(hdc, scale, box, .right, lw, .{ .surface = s });
    _ = w.text.drawText(hdc, sp.text_left, y, label, .{}, .caption, text_button_paint.inkRef(sp), true);
}
'@ -split "`n" | ForEach-Object { $_.TrimEnd("`r") }
$tbFound = Get-ButtonPaintFindings -Name 'tb.zig' -Lines $tb
$tbDesc = (($tbFound | ForEach-Object { "$($_.Line):$($_.Kind)" }) -join ',')
AssertEq 'A6 a hand-painted text button is one text-button finding per function (button, drawAction); the badge, the fill-only iconButton, the declaration and the component call are not' '2:text-button,13:text-button' $tbDesc
$tbExempt = Get-ButtonPaintFindings -Name 'text_button_paint.zig' -Lines $tb
AssertEq 'A7 the text button component''s own files are exempt' 0 @($tbExempt).Count
$pre = @'
fn drawKill(hdc: HDC, hovered: bool) void {
    _ = hovered;
}

pub fn fillRound(hdc: HDC, r: Rect, radius: i32, color: u32) void {
    paintIt(hdc, r, radius, color);
}
'@ -split "`n" | ForEach-Object { $_.TrimEnd("`r") }
$preFound = Get-ButtonPaintFindings -Name 'pre.zig' -Lines $pre
AssertEq 'A8 a fill helper''s DECLARATION two lines under a hovered parameter is not a finding' 0 @($preFound).Count
# The real pre-T4560 sites, from git: the detector would have caught them.
$histHits = 0
foreach ($hn in 'settings_advanced_view.zig', 'settings_remote_view.zig', 'session_roster_paint.zig') {
    $hl = @(& git -C $Repo show "fa565fb085:src/apprt/win32/$hn" 2>$null)
    if ($hl.Count -gt 0) {
        $hr = Get-ButtonPaintFindings -Name $hn -Lines $hl
        foreach ($x in $hr) { if ($x.Kind -eq 'text-button') { $histHits++ } }
    }
}
AssertEq 'A9 the three hand-painted text buttons T4560 migrated (Settings x2, the chooser verb) are found in their pre-T4560 source' 3 $histHits
$none = Get-ButtonPaintFindings -Name 'empty.zig' -Lines @()
AssertEq 'A5 an empty file has no findings (and the empty result is not a phantom item)' 0 @($none | Where-Object { $_ }).Count

# ===========================================================================
Write-Host ''
Write-Host '== B: the ratchet'
# ===========================================================================

function New-Base([hashtable]$spec) {
    $m = @{}
    foreach ($k in $spec.Keys) {
        $v = $spec[$k]
        $m[$k] = @{ 'helper' = $v[0]; 'hover-fill' = $v[1]; 'owner' = $v[2]; 'why' = $v[3] }
    }
    return $m
}
$fxFind = @(
    [pscustomobject]@{ File = 'a.zig'; Line = 3; Kind = 'helper'; Text = '' },
    [pscustomobject]@{ File = 'a.zig'; Line = 4; Kind = 'helper'; Text = '' },
    [pscustomobject]@{ File = 'b.zig'; Line = 9; Kind = 'hover-fill'; Text = '' }
)
$base = New-Base @{ 'a.zig' = @(2, 0, 'T1', ''); 'b.zig' = @(0, 1, '', 'not a button: a divider') }
$open = @{ 'T1' = 'todo' }
$p = Compare-ButtonPaintBaseline -Findings $fxFind -Baseline $base -Head $base -TaskStatus $open -Seed 3
AssertEq 'B1 findings that match the baseline are clean' 0 @($p).Count
$p = Compare-ButtonPaintBaseline -Findings ($fxFind + [pscustomobject]@{ File = 'c.zig'; Line = 1; Kind = 'hover-fill'; Text = '' }) -Baseline $base -Head $base -TaskStatus $open -Seed 3
AssertEq 'B2 a site in a file the baseline does not list is NEW' 'NEW:c.zig' (Get-Codes $p)
$p = Compare-ButtonPaintBaseline -Findings @($fxFind[0], $fxFind[2]) -Baseline $base -Head $base -TaskStatus $open -Seed 3
AssertEq 'B3 a fixed site the baseline still allows is STALE' 'STALE:a.zig' (Get-Codes $p)
$grown = New-Base @{ 'a.zig' = @(2, 0, 'T1', ''); 'b.zig' = @(0, 1, '', 'not a button: a divider'); 'c.zig' = @(0, 1, 'T1', '') }
$p = Compare-ButtonPaintBaseline -Findings ($fxFind + [pscustomobject]@{ File = 'c.zig'; Line = 1; Kind = 'hover-fill'; Text = '' }) -Baseline $grown -Head $base -TaskStatus $open -Seed 9
AssertEq 'B4 an entry added against HEAD''s baseline is GREW (adding an entry fails the audit)' 'GREW:c.zig' (Get-Codes $p)
$raised = New-Base @{ 'a.zig' = @(3, 0, 'T1', ''); 'b.zig' = @(0, 1, '', 'not a button: a divider') }
$p = Compare-ButtonPaintBaseline -Findings ($fxFind + [pscustomobject]@{ File = 'a.zig'; Line = 5; Kind = 'helper'; Text = '' }) -Baseline $raised -Head $base -TaskStatus $open -Seed 9
AssertEq 'B5 a count raised against HEAD''s baseline is GREW' 'GREW:a.zig' (Get-Codes $p)
$p = Compare-ButtonPaintBaseline -Findings $fxFind -Baseline $base -Head $base -TaskStatus $open -Seed 2
AssertEq 'B6 a baseline total above the seed is SEED' 'SEED:' (Get-Codes $p)
$bare = New-Base @{ 'a.zig' = @(2, 0, '', ''); 'b.zig' = @(0, 1, '', 'not a button: a divider') }
$p = Compare-ButtonPaintBaseline -Findings $fxFind -Baseline $bare -Head $bare -TaskStatus $open -Seed 3
AssertEq 'B7 an entry with no owner and no why is UNOWNED' 'UNOWNED:a.zig' (Get-Codes $p)
$p = Compare-ButtonPaintBaseline -Findings $fxFind -Baseline $base -Head $base -TaskStatus @{ 'T1' = 'done' } -Seed 3
AssertEq 'B8 an entry whose owner task is done is OWNER-CLOSED' 'OWNER-CLOSED:a.zig' (Get-Codes $p)
$p = Compare-ButtonPaintBaseline -Findings $fxFind -Baseline $base -Head $null -TaskStatus $open -Seed 3
AssertEq 'B9 no HEAD baseline (the commit that adds it) is not a GREW' 0 @($p).Count

# ===========================================================================
if ($UpdateBaseline) {
    Write-Host ''
    Write-Host '== -UpdateBaseline: lowering the baseline to the sweep'
    $cur = Get-ButtonPaintCounts -Findings (Get-ButtonPaintSweep -Root $win32Root)
    $obj = [System.IO.File]::ReadAllText($baselinePath) | ConvertFrom-Json
    $files = [ordered]@{}
    foreach ($prop in $obj.files.PSObject.Properties) {
        $n = $prop.Name; $v = $prop.Value
        $h = 0; $f = 0; $tx = 0
        if ($cur.ContainsKey($n)) {
            $h = [Math]::Min([int]$v.helper, $cur[$n]['helper'])
            $f = [Math]::Min([int]$v.'hover-fill', $cur[$n]['hover-fill'])
            $tx = [Math]::Min([int]$v.'text-button', $cur[$n]['text-button'])
        }
        if (($h + $f + $tx) -eq 0) { Write-Host "  dropped $n (no sites left)"; continue }
        if ($h -ne [int]$v.helper -or $f -ne [int]$v.'hover-fill' -or $tx -ne [int]$v.'text-button') { Write-Host "  lowered $n to helper=$h hover-fill=$f text-button=$tx" }
        $files[$n] = [ordered]@{ 'helper' = $h; 'hover-fill' = $f; 'text-button' = $tx; 'owner' = [string]$v.owner; 'why' = [string]$v.why }
    }
    # Written by hand in the committed shape - one line per file - because
    # PS5.1's ConvertTo-Json re-indents the whole document into a column-aligned
    # sprawl and every lowering would read as a rewrite of the file (T4557).
    # (and by hand-escaped strings: PS5.1 writes an apostrophe as \u0027)
    $q = { param($s) '"' + ([string]$s).Replace('\', '\\').Replace('"', '\"') + '"' }
    $rows = @(foreach ($n in $files.Keys) {
        $e = $files[$n]
        # "text-button" only where it is non-zero (T4560), so the lines that
        # never had one keep their committed shape.
        $txt = ''
        if ($e['text-button'] -gt 0) { $txt = ', "text-button": ' + $e['text-button'] }
        '        ' + (& $q $n) + ': { "helper": ' + $e['helper'] + ', "hover-fill": ' + $e['hover-fill'] + $txt +
            ', "owner": ' + (& $q $e['owner']) + ', "why": ' + (& $q $e['why']) + ' }'
    })
    $lines = @('{', ('    "note": ' + (& $q $obj.note) + ','), ('    "generated": ' + (& $q (Get-Date -Format 'yyyy-MM-dd')) + ','), '    "files": {')
    $lines += ($rows -join ",`n")
    $lines += @('    }', '}')
    [System.IO.File]::WriteAllText($baselinePath, (($lines -join "`n") + "`n"))
}

# ===========================================================================
Write-Host ''
Write-Host '== C: the real tree against the committed baseline'
# ===========================================================================

$extra = @()
if ($NegativeControl) {
    Write-Host '  NEGATIVE CONTROL: a scratch file that paints its own hover fill is planted into this check'
    $extra = @($plantPath)
}
$real = Invoke-ButtonPaintCheck -Repo $Repo -Extra $extra
Assert 'C0 the check ran (tree and baseline present)' (-not $real.Error) "$($real.Error)"
$realProblems = @()
if (-not $real.Error) { $realProblems = $real.Problems }
Assert 'C1 no button is painted outside the component beyond the baseline, and the baseline has not moved the wrong way' (@($realProblems).Count -eq 0) (($realProblems | ForEach-Object { "$($_.Code) $($_.Text)" }) -join "`n")
$base = Read-ButtonPaintBaseline -Path $baselinePath
$owners = @($base.Keys | ForEach-Object { $base[$_]['owner'] } | Where-Object { $_ } | Sort-Object -Unique)
$st = Get-ButtonPaintTaskStatus -TaskDir (Join-Path $Repo 'docs\design\windows-parity-tasks') -Ids $owners
foreach ($o in $owners) {
    Assert "C2 owner $o is a filed, open task ($($st[$o]))" ($st[$o] -and $st[$o] -ne 'missing' -and $st[$o] -notmatch '^(done|skipped)')
}
$whyless = @($base.Keys | Where-Object { -not $base[$_]['owner'] -and $base[$_]['why'] -notmatch '^not a button: \S' })
AssertEq 'C3 every ownerless entry says "not a button: <what it is>"' 0 $whyless.Count
$total = Get-ButtonPaintTotal -Baseline $base
Assert "C4 the baseline total ($total) is within the seed ($ButtonPaintSeedTotal)" ($total -le $ButtonPaintSeedTotal)

# ===========================================================================
Write-Host ''
Write-Host '== D: the teeth'
# ===========================================================================

$teeth = Invoke-ButtonPaintCheck -Repo $Repo -Extra @($plantPath)
$newOnes = @($teeth.Problems | Where-Object { $_.Code -eq 'NEW' })
Assert "D1 the planted hover fill is exactly one NEW problem against the real tree ($(Get-Codes $teeth.Problems))" (
    $newOnes.Count -eq 1 -and $newOnes[0].File -eq $plantName -and $newOnes[0].Text -match "${plantName}:3")

# validate, pointed at a fixture repo with one hand-painted button.
$fxRepo = Join-Path $tmp 'repo'
New-Item -ItemType Directory -Force (Join-Path $fxRepo 'src\apprt\win32') | Out-Null
New-Item -ItemType Directory -Force (Join-Path $fxRepo 'scripts') | Out-Null
$fxTasks = Join-Path $fxRepo 'docs\design\windows-parity-tasks'
New-Item -ItemType Directory -Force $fxTasks | Out-Null
$t = @(
    '---', 'id: T1', 'title: "Fixture"', 'order: null', 'deps: []', 'status: "todo"',
    'commits: []', 'seat: "win"', 'priority: "P2"', 'tags: ["infra"]', '---', '',
    '# T1 - Fixture', '', '## Summary', '', 'A fixture task.', ''
)
[System.IO.File]::WriteAllText((Join-Path $fxTasks 'T1.md'), ($t -join "`r`n"))
[System.IO.File]::WriteAllText((Join-Path $fxRepo 'scripts\button-paint-baseline.json'), '{ "note": "fixture", "files": { } }')
[System.IO.File]::WriteAllLines((Join-Path $fxRepo 'src\apprt\win32\plain.zig'), @('fn plain(hdc: HDC) void {', '    _ = w32.FillRect(hdc, &area, bg_brush);', '}'))

function Invoke-Validate {
    $env:GHOZTTY_BUTTON_PAINT_REPO = $fxRepo
    try {
        $o = & powershell -NoProfile -ExecutionPolicy Bypass `
            -File (Join-Path $Repo 'scripts\parity-tasks.ps1') validate -TaskDir $fxTasks 2>&1 |
            ForEach-Object { $_.ToString() } | Out-String
        return [pscustomobject]@{ Code = $LASTEXITCODE; Text = $o }
    } finally {
        Remove-Item Env:\GHOZTTY_BUTTON_PAINT_REPO -ErrorAction SilentlyContinue
    }
}
$v = Invoke-Validate
Assert 'D2 validate over a fixture with no hand-painted button does not report one' ($v.Text -notmatch 'HAND-PAINTED BUTTON') $v.Text
Copy-Item -LiteralPath $plantPath -Destination (Join-Path $fxRepo "src\apprt\win32\$plantName")
$v = Invoke-Validate
Assert 'D3 validate reports HAND-PAINTED BUTTON over the planted button' ($v.Text -match 'HAND-PAINTED BUTTON') $v.Text
Assert 'D4 ...and scores it as a problem' ($v.Code -ne 0) "(exit $($v.Code))"
Assert 'D5 ...naming the file and line' ($v.Text -match [regex]::Escape("${plantName}:3"))

# ===========================================================================
Write-Host ''
Write-Host '== E: the scan saw what it judges'
# ===========================================================================

$zigCount = @(Get-ChildItem -LiteralPath $win32Root -Filter *.zig -File).Count
Assert "E1 the sweep walked the win32 frontend ($zigCount .zig files)" ($zigCount -ge 300)
$sweep = $real.Findings
# E2 against the committed baseline rather than a fixed floor: the list only
# shrinks, so a floor would fail the commit that migrates a site (T4559).
$eTotal = Get-ButtonPaintTotal (Read-ButtonPaintBaseline -Path $baselinePath)
# -NegativeControl plants one more site into this same sweep (C1 is its one red).
if ($NegativeControl) { $eTotal++ }
Assert "E2 the sweep found the baseline's sites ($(@($sweep).Count) findings, baseline $eTotal)" ((@($sweep).Count -gt 0) -and (@($sweep).Count -eq $eTotal))
# E3 names sites that stay by design - the caption trio (the documented
# exception) and two controls that are not buttons - so migrating a button
# never turns this red.
foreach ($want in @('window_caption.zig:helper', 'activity_paint.zig:hover-fill', 'window_gutters_strips.zig:hover-fill')) {
    $f, $k = $want -split ':'
    Assert "E3 the scan judged $want" (@($sweep | Where-Object { $_.File -eq $f -and $_.Kind -eq $k }).Count -ge 1)
}
foreach ($clean in @('pane_sidebar.zig', 'sidebar_paint_rows.zig', 'chrome_button_paint.zig', 'ShortcutGuideWindow.zig', 'session_roster_paint.zig', 'settings_advanced_view.zig', 'settings_remote_view.zig', 'settings_button.zig')) {
    Assert "E4 $clean (on the component or a list row) has no findings" (@($sweep | Where-Object { $_.File -eq $clean }).Count -eq 0)
}

Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue

Complete-TestBody  # T1039: the run reached the end of its body

# --- stamp (T783) ----------------------------------------------------------
if ($script:fail -eq 0 -and -not $NegativeControl) {
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $Repo 'scripts\guard-due.ps1') `
        update -Guard button-component -Repo $Repo 2>&1 |
        ForEach-Object { Write-Host "  $($_.ToString())" }
}

Write-Host ''
Write-TestVerdict -Pass $script:pass -Fail $script:fail -Label 'BUTTON COMPONENT AUDIT' -MinPass 30
