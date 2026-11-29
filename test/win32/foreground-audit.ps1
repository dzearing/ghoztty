<#
.SYNOPSIS
    T272 + T276 acceptance - an acceptance script that can only run on the INPUT
    DESKTOP must be declared interactive-by-design, and the declaration must be
    true.

.DESCRIPTION
    Four sections:

      A. The declaration parser (`lib\ForegroundAudit.ps1`) against fixtures:
         a well-formed marker is read, a malformed one is named rather than
         silently dropped, and prose around the markers is ignored.

      B. The detector, both directions. The interesting half is what is NOT a
         finding: two thirds of this suite MENTIONS `SendInput` in a header
         explaining that it is dead on a background desktop, and reading those
         as violations would push 22 innocent scripts onto the exception list -
         the same rot from the other direction.

      D. The screen-DC family (T276) - the sites that need the input desktop
         while grabbing nothing. T272's rule was "takes the foreground", so its
         sweep could not see `color-contrast.ps1`, which read the composited
         screen with `GetDC(NULL)` + `GetPixel`. The load-bearing negative here
         is `GetDC($hwnd)`: a WINDOW DC is fine off the desktop, so a P/Invoke
         declaration must never trip the rule - only a call site naming the
         screen does.

      E. The scope (T780) - `lib\` is swept too, because a harness helper that
         reads the composited screen would make every script calling it
         input-desktop-only while the sweep read none of them. A helper states
         its intent on one `# input-desktop-helper:` line with a reason, which
         is the exemption; outside `lib\` that marker means nothing.

      F. The presence gate (T1795) - a DECLARED script must still ask
         lib\UserPresence.ps1 whether a person is using the box before it
         starts anything (`Assert-UserAbsent`, or
         `Assert-TestDesktopCapability -Interactive`). A declared script
         without it is an `ungated` finding. `-TeethCheck` plants one.

      G. A helper's callers (T2730) - a `lib\` helper names the functions
         that take the input desktop (`# input-desktop-entry:`), and a call to
         one is a site unless it passes an `unless` parameter or carries a
         reasoned `# input-desktop-call:` line.

      C. The sweep over `test\win32\*.ps1` and `test\win32\lib\*.ps1`: every
         site is declared or marked, and every declaration still names a script
         that needs the input desktop.

    `-TeethCheck` proves the section-C assertion can fail: it writes three real
    violators into the swept tree - a live `SendInput`, a live screen-DC read,
    and an unmarked `lib\` helper, all on no list - and requires the sweep to
    find each. Run it after any change to the analyzer.

.NOTES
    # persistence: launches no GUI - this scores scripts, it does not run them.

    # foreground-audit: this script's fixtures are string literals holding the
    # very P/Invokes it detects (`[Drv]::SendInput(...)`), so it NAMES every
    # watched API without calling one. It takes no foreground: it launches
    # nothing, and section C's planted violator is deleted in a finally block.
#>
[CmdletBinding()]
param(
    [switch]$TeethCheck,
    # T1969: read only these changed top-level scripts in section C (repo-
    # relative). scripts\harness-floor.ps1 -Scoped passes the same list through
    # $env:GHOZTTY_HARNESS_FLOOR_ONLY; lib\HarnessScope.ps1 says when it is
    # ignored and the whole suite is read instead.
    [string[]]$Only
)

$ErrorActionPreference = 'Continue'
$Repo = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
$Suite = Join-Path $Repo 'test\win32'

. (Join-Path $PSScriptRoot 'lib\TestScore.ps1')
. (Join-Path $PSScriptRoot 'lib\ForegroundAudit.ps1')
. (Join-Path $PSScriptRoot 'lib\HarnessScope.ps1')
$scope = Get-HarnessScope -Repo $Repo -Self $PSCommandPath -Only $Only
if ($TeethCheck -and $scope.Scoped) {
    # The teeth plant NEW files, which no changed-script list names.
    $scope = [pscustomobject]@{ Scoped = $false; Files = @(); Rel = @(); Reason = '-TeethCheck reads the whole suite' }
}

$script:pass = 0
$script:fail = 0
function Assert([string]$name, [bool]$cond) {
    if ($cond) { Write-Host "  PASS $name"; $script:pass++ }
    else { Write-Host "  FAIL $name" -ForegroundColor Red; $script:fail++ }
}
function AssertEq([string]$name, $expected, $actual) {
    if ($expected -eq $actual) { Write-Host "  PASS $name"; $script:pass++ }
    else {
        Write-Host "  FAIL $name (expected '$expected', got '$actual')" -ForegroundColor Red
        $script:fail++
    }
}

# ===========================================================================
Write-Host ''
Write-Host '== A: the declaration list, parsed out of the harness header'
# ===========================================================================

$declFixture = @(
    '# ESCAPE HATCH: -Interactive skips the desktop entirely.'
    '#'
    '# @input-desktop-exception: alpha.ps1 -- (T1) the injection timing IS the measurement.'
    '# @input-desktop-exception: beta.ps1 -- (T2) the subject is a real right-click.'
    '# prose about SendInput being dead here, which is not a declaration.'
)
$d = @(Get-ForegroundAuditDeclarations -Text $declFixture)
AssertEq 'A1 both marker lines are read' 2 @($d | Where-Object { -not $_.Malformed }).Count
AssertEq 'A2 the script name is captured' 'alpha.ps1' $d[0].Script
AssertEq 'A3 the reason is captured whole' '(T1) the injection timing IS the measurement.' $d[0].Reason
AssertEq 'A4 the marker line number is reported' 3 $d[0].Line

$badFixture = @(
    '# @input-desktop-exception: gamma.ps1'
    '# @input-desktop-exception: -- a reason with no script'
)
$bad = @(Get-ForegroundAuditDeclarations -Text $badFixture)
AssertEq 'A5 a declaration with no reason is malformed, not dropped' 2 @($bad | Where-Object { $_.Malformed }).Count

# The harness header is the real list; if this is empty the whole check is off.
$live = @(Get-ForegroundAuditDeclarations -Path (Join-Path $Suite 'lib\TestDesktop.ps1'))
Assert 'A6 the live harness header declares at least one exception' (@($live | Where-Object { -not $_.Malformed }).Count -ge 1)
AssertEq 'A7 and none of its declarations are malformed' 0 @($live | Where-Object { $_.Malformed }).Count

# ===========================================================================
Write-Host ''
Write-Host '== B: what is and is not a grab site'
# ===========================================================================

function SiteCount([string[]]$Text) { return @(Get-ForegroundAuditSites -Text $Text).Count }

Assert 'B1 a live P/Invoke call is a grab site' ((SiteCount @(
    '$null = [Drv]::SetForegroundWindow($hwnd)'
)) -ge 1)

Assert 'B2 so is a P/Invoke declared inside an Add-Type here-string' ((SiteCount @(
    'Add-Type @'''
    'public class Drv {'
    '  [DllImport("user32.dll")] public static extern uint SendInput(uint n, INPUT[] i, int cb);'
    '}'
    ''''
)) -ge 1)

AssertEq 'B3 a PowerShell comment mentioning it is NOT a grab site' 0 (SiteCount @(
    '# SendInput is BLOCKED on a background desktop; posted messages replace it.'
    '# SetForegroundWindow fails there too.'
    'Send-TestKeys -Window $top -Key T'
))

AssertEq 'B4 nor is a C# comment inside an embedded here-string' 0 (SiteCount @(
    'Add-Type @'''
    'public class Drv {'
    '  // SendInput is dead off the input desktop - posted messages instead.'
    '  /* SetCursorPos too */'
    '  public static void Post() { }'
    '}'
    ''''
))

$sites = @(Get-ForegroundAuditSites -Text @(
    'Add-Type @'''
    'public class Drv {'
    '  public static void A() { }'
    '  [DllImport("user32.dll")] public static extern bool SetCursorPos(int x, int y);'
    '}'
    ''''
))
AssertEq 'B5 a here-string site reports the line the call is really on' 4 $sites[0].Line

Assert 'B6 a hardcoded -Interactive is a grab site' ((SiteCount @(
    '$td = New-TestDesktop -Interactive'
)) -ge 1)

AssertEq 'B7 but forwarding the debug switch is not' 0 (SiteCount @(
    '$td = New-TestDesktop -Interactive:$Interactive'
))

# The analyzer as a whole, driven off an injected declaration list.
$decl = @([pscustomobject]@{ Script = 'declared.ps1'; Reason = 'because'; Line = 9; Malformed = $false })
$tmp = Join-Path $env:TEMP "ghoztty-t272-$PID"
if (Test-Path $tmp) { Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue }
New-Item -ItemType Directory -Force $tmp | Out-Null
# Declared AND gated (T1795): a declared script that never asks for presence is
# a finding of its own (section F), which is not what B8 measures.
Set-Content -LiteralPath (Join-Path $tmp 'declared.ps1') -Encoding ascii `
    -Value @('Assert-UserAbsent', '$null = [Drv]::SendInput(1, $i, 40)')
Set-Content -LiteralPath (Join-Path $tmp 'undeclared.ps1') -Encoding ascii `
    -Value '$null = [Drv]::SetForegroundWindow($hwnd)'
Set-Content -LiteralPath (Join-Path $tmp 'migrated.ps1') -Encoding ascii `
    -Value '# SendInput is dead here; posted messages replace it.'
$files = @(Get-ChildItem -LiteralPath $tmp -Filter *.ps1 -File | ForEach-Object { $_.FullName })

$f = @(Get-ForegroundAuditFindings -Files $files -Declared $decl)
AssertEq 'B8 the undeclared grabber is the only finding' 1 $f.Count
AssertEq 'B9 and it is named as undeclared' 'undeclared' $f[0].Kind
Assert 'B10 naming the script' ($f[0].Path -match 'undeclared\.ps1')

$stale = @([pscustomobject]@{ Script = 'migrated.ps1'; Reason = 'was'; Line = 9; Malformed = $false }) + $decl
$f = @(Get-ForegroundAuditFindings -Files $files -Declared $stale)
Assert 'B11 a declaration for a script that no longer grabs is named stale' (@($f | Where-Object { $_.Kind -eq 'stale-declaration' }).Count -eq 1)

$f = @(Get-ForegroundAuditFindings -Files $files -Declared @(
    [pscustomobject]@{ Script = ''; Reason = 'junk'; Line = 3; Malformed = $true }))
Assert 'B12 a malformed declaration is a finding' (@($f | Where-Object { $_.Kind -eq 'malformed-declaration' }).Count -ge 1)

$f = @(Get-ForegroundAuditFindings -Files $files -Declared @())
Assert 'B13 an empty declaration list is a finding, not a free pass' (@($f | Where-Object { $_.Kind -eq 'malformed-declaration' }).Count -ge 1)

# The narrow marker, for a file that NAMES the APIs without calling them.
Assert 'B14 the stated-intent marker exempts a file that only names the APIs' (
    Test-ForegroundAuditExempt -Text @('# foreground-audit: the fixtures are strings', '[Drv]::SendInput(1)'))
Assert 'B15 and a file without it is not exempt' (
    -not (Test-ForegroundAuditExempt -Text @('# just a comment', '[Drv]::SendInput(1)')))

$marked = Join-Path $tmp 'marked.ps1'
Set-Content -LiteralPath $marked -Encoding ascii -Value @(
    '# foreground-audit: a fixture, not a call'
    '$fixture = ''$null = [Drv]::SendInput(1, $i, 40)'''
)
$f = @(Get-ForegroundAuditFindings -Files @($marked) -Declared $decl)
AssertEq 'B16 a marked file is not swept as an undeclared grabber' 0 @($f | Where-Object { $_.Kind -eq 'undeclared' }).Count

# ===========================================================================
Write-Host ''
Write-Host '== D: the screen-DC family - input-desktop-only without grabbing'
# ===========================================================================

function ScreenDcCount([string[]]$Text) {
    return @(Get-ForegroundAuditSites -Text $Text | Where-Object { $_.Family -eq 'screen-dc' }).Count
}

Assert 'D1 a PowerShell screen-DC read is a site' ((ScreenDcCount @(
    '$hdc = [Drv]::GetDC([IntPtr]::Zero)'
)) -ge 1)

Assert 'D2 so is the C# spelling inside an Add-Type here-string' ((ScreenDcCount @(
    'Add-Type @'''
    'public class Drv {'
    '  public static int Peek() { IntPtr h = GetDC(IntPtr.Zero); return 0; }'
    '}'
    ''''
)) -ge 1)

Assert 'D3 and Graphics.CopyFromScreen' ((ScreenDcCount @(
    '$g.CopyFromScreen($x, $y, 0, 0, $size)'
)) -ge 1)

Assert 'D4 and a bare zero handle' ((ScreenDcCount @('$hdc = [Drv]::GetDC(0)')) -ge 1)

Assert 'D5 and the desktop window spelled out' ((ScreenDcCount @(
    '$hdc = [Drv]::GetWindowDC([Drv]::GetDesktopWindow())'
)) -ge 1)

# The load-bearing negatives. A WINDOW DC works off the input desktop, so
# neither a real window read nor the P/Invoke declaration behind it is a finding
# - otherwise every script that captures a window would land on the list.
AssertEq 'D6 a window DC is NOT a screen-DC site' 0 (ScreenDcCount @(
    '$hdc = [Drv]::GetDC($hwnd)'
    '$dc  = [Drv]::GetWindowDC($top)'
))
AssertEq 'D7 nor is the P/Invoke declaration it is called through' 0 (ScreenDcCount @(
    'Add-Type @'''
    'public class Drv {'
    '  [DllImport("user32.dll")] public static extern IntPtr GetDC(IntPtr hWnd);'
    '  [DllImport("user32.dll")] public static extern int ReleaseDC(IntPtr h, IntPtr dc);'
    '}'
    ''''
))
AssertEq 'D8 nor a comment saying CopyFromScreen is dead here' 0 (ScreenDcCount @(
    '# CopyFromScreen is dead off the input desktop; PrintWindow replaces it.'
    '# GetDC(IntPtr.Zero) likewise - DWM composes only the input desktop.'
))
AssertEq 'D9 nor a C# comment inside a here-string' 0 (ScreenDcCount @(
    'Add-Type @'''
    'public class Drv {'
    '  // GetDC(IntPtr.Zero) would be dead here.'
    '  public static void Post() { }'
    '}'
    ''''
))

# End to end through the analyzer: the same declaration list covers both
# families, because it is one exemption - "this script needs the input desktop".
Set-Content -LiteralPath (Join-Path $tmp 'probe.ps1') -Encoding ascii `
    -Value @('Assert-TestDesktopCapability -Name screen-pixels -Interactive',
        '$hdc = [Drv]::GetDC([IntPtr]::Zero); $c = [Drv]::GetPixel($hdc, 4, 4)')
$probe = @((Join-Path $tmp 'probe.ps1'))

$declProbe = @([pscustomobject]@{
    Script = 'probe.ps1'; Reason = 'its oracle is GL pixels'; Line = 11; Malformed = $false })

$f = @(Get-ForegroundAuditFindings -Files $probe -Declared $decl)
AssertEq 'D10 an undeclared screen-DC prober is a finding' 1 @($f | Where-Object { $_.Kind -eq 'undeclared' }).Count
Assert 'D11 and the detail names the composited screen, not a foreground grab' (
    @($f | Where-Object { $_.Kind -eq 'undeclared' })[0].Detail -match 'composited screen')

$f = @(Get-ForegroundAuditFindings -Files $probe -Declared $declProbe)
AssertEq 'D12 declaring it clears the finding' 0 $f.Count

# And a declaration for a script that has since migrated off the screen DC goes
# stale, exactly as a foreground one does - the list must not outlive the need.
Set-Content -LiteralPath (Join-Path $tmp 'probe.ps1') -Encoding ascii `
    -Value '$shot = Get-TestPaneCapture -Target $t; $c = $shot.Bitmap.GetPixel(4, 4)'
$f = @(Get-ForegroundAuditFindings -Files $probe -Declared $declProbe)
Assert 'D13 a migrated screen probe makes its declaration stale' (
    @($f | Where-Object { $_.Kind -eq 'stale-declaration' }).Count -eq 1)

Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue

# ===========================================================================
Write-Host ''
Write-Host '== E: lib\ is swept too, and a helper states its intent (T780)'
# ===========================================================================
# The hole this closes: the sweep was top-level only, so a new lib\ helper that
# read the composited screen would make EVERY script calling it
# input-desktop-only and not one of them would be flagged - the site would not
# be in a swept file. Scope is not a detail of the rule, it IS the rule.

$lt = Join-Path $env:TEMP "ghoztty-t780-$PID"
if (Test-Path $lt) { Remove-Item -Recurse -Force $lt -ErrorAction SilentlyContinue }
New-Item -ItemType Directory -Force (Join-Path $lt 'lib') | Out-Null
$libHelper = Join-Path $lt 'lib\Probe.ps1'
$declNone = @([pscustomobject]@{ Script = 'nothing.ps1'; Reason = 'placeholder'; Line = 1; Malformed = $false })

function LibFindings([object[]]$Declared) {
    return @(Get-ForegroundAuditFindings -Root $lt -Declared $Declared)
}

Set-Content -LiteralPath $libHelper -Encoding ascii -Value @(
    'function Get-Probe { $hdc = [Drv]::GetDC([IntPtr]::Zero); return [Drv]::GetPixel($hdc, 4, 4) }'
)
$f = LibFindings $declNone
AssertEq 'E1 an unmarked lib helper that reads the screen is a finding' 1 @($f | Where-Object { $_.Kind -eq 'undeclared' }).Count
Assert 'E2 and it is the helper that is named, not its callers' (
    @($f | Where-Object { $_.Kind -eq 'undeclared' })[0].Path -match 'Probe\.ps1')

# The exemption is one findable line with a why on it - not a directory that
# was quietly out of scope.
Set-Content -LiteralPath $libHelper -Encoding ascii -Value @(
    '# input-desktop-helper: the screen read IS the measurement here.'
    'function Get-Probe { $hdc = [Drv]::GetDC([IntPtr]::Zero); return [Drv]::GetPixel($hdc, 4, 4) }'
)
AssertEq 'E3 the helper marker clears it' 0 @(LibFindings $declNone | Where-Object { $_.Kind -eq 'undeclared' }).Count

Set-Content -LiteralPath $libHelper -Encoding ascii -Value @(
    '# input-desktop-helper:'
    'function Get-Probe { $hdc = [Drv]::GetDC([IntPtr]::Zero); return [Drv]::GetPixel($hdc, 4, 4) }'
)
AssertEq 'E4 a marker with no reason states no intent and does not exempt' 1 @(LibFindings $declNone | Where-Object { $_.Kind -eq 'undeclared' }).Count

# A marker that outlives the site it excused is the same rot as a stale
# declaration: a list naming files that need no naming.
Set-Content -LiteralPath $libHelper -Encoding ascii -Value @(
    '# input-desktop-helper: the screen read IS the measurement here.'
    'function Get-Probe { return Get-TestPaneCapture -Target $t }'
)
$f = LibFindings $declNone
Assert 'E5 a marked helper that no longer grabs is a stale marker' (
    @($f | Where-Object { $_.Kind -eq 'stale-declaration' -and $_.Path -match 'Probe\.ps1' }).Count -eq 1)

# A lib helper that genuinely IS input-desktop-only can still be declared, and
# it is declared BY PATH - keys are relative to test\win32, so a helper and a
# top-level script of the same name cannot be confused with each other.
Set-Content -LiteralPath $libHelper -Encoding ascii -Value @(
    'function Get-Probe { $hdc = [Drv]::GetDC([IntPtr]::Zero); return [Drv]::GetPixel($hdc, 4, 4) }'
)
$byPath = @([pscustomobject]@{ Script = 'lib\Probe.ps1'; Reason = 'needs the composited screen'; Line = 7; Malformed = $false })
AssertEq 'E6 declaring it by path clears the finding' 0 @(LibFindings $byPath).Count

$byLeaf = @([pscustomobject]@{ Script = 'Probe.ps1'; Reason = 'the bare leaf'; Line = 7; Malformed = $false })
$f = LibFindings $byLeaf
Assert 'E7 the bare leaf does NOT exempt a lib file' (
    @($f | Where-Object { $_.Kind -eq 'undeclared' -and $_.Path -match 'Probe\.ps1' }).Count -eq 1)
Assert 'E8 and that declaration reads as stale rather than silently matching' (
    @($f | Where-Object { $_.Kind -eq 'stale-declaration' }).Count -eq 1)

# The marker is for helpers only. An acceptance script is declared in
# lib\TestDesktop.ps1 or it is a finding; a helper marker is not a second door.
Remove-Item -LiteralPath $libHelper -Force
$topLevel = Join-Path $lt 'pretender.ps1'
Set-Content -LiteralPath $topLevel -Encoding ascii -Value @(
    '# input-desktop-helper: I am not a helper.'
    '$null = [Drv]::SendInput(1, $i, 40)'
)
$f = LibFindings $declNone
AssertEq 'E9 the helper marker does not exempt a top-level script' 1 @($f | Where-Object { $_.Kind -eq 'undeclared' }).Count
Assert 'E10 and the finding says the marker is only honoured under lib\' (
    @($f | Where-Object { $_.Kind -eq 'undeclared' })[0].Detail -match 'only honoured under lib')

$parsed = @(Get-ForegroundAuditDeclarations -Text @(
    '# @input-desktop-exception: lib\Probe.ps1 -- (T780) needs the composited screen.'))
AssertEq 'E11 the declaration grammar accepts a lib\ path' 'lib\Probe.ps1' $parsed[0].Script

Remove-Item -Recurse -Force $lt -ErrorAction SilentlyContinue

# The three real lib\ files that hold these APIs each carry their exemption
# line. If one ever stops, the sweep in C says so - this says WHICH mechanism
# is carrying it, so a silent drift to "nothing in lib matches any more" is
# visible here rather than as an unexplained green.
$libExempt = @{
    'TestDesktop.ps1'       = 'helper'
    'DesktopCapability.ps1' = 'helper'
    'ForegroundAudit.ps1'   = 'named-not-called'
}
foreach ($n in $libExempt.Keys) {
    $p = Join-Path $Suite "lib\$n"
    $ok = if ($libExempt[$n] -eq 'helper') {
        (Test-ForegroundAuditHelperMarker -Path $p) -and -not (Test-ForegroundAuditExempt -Path $p)
    } else {
        Test-ForegroundAuditExempt -Path $p
    }
    Assert "E12 lib\$n states its exemption ($($libExempt[$n]))" $ok
}

# ===========================================================================
Write-Host ''
Write-Host '== F: a declared script asks whether a person is at the box (T1795)'
# ===========================================================================
# Declared means the script MAY use the user's real screen; it does not mean
# it may use it while they are on it. 2026-09-27: two declared scripts ran over
# a fullscreen game. The gate is read off the AST, both directions.
function Gated([string[]]$Text) { return (Test-ForegroundAuditPresenceGate -Text $Text) }
Assert 'F1 Assert-UserAbsent is a gate' (Gated @('Assert-UserAbsent', '$null = [Drv]::SendInput(1, $i, 40)'))
Assert 'F2 so is Assert-TestDesktopCapability -Interactive' (Gated @('Assert-TestDesktopCapability -Name real-input, foreground -Interactive'))
Assert 'F3 a conditional gate counts (rdp-session''s shape)' (Gated @('if (-not ($BackgroundDesktop -or $SelfTest)) { Assert-UserAbsent }'))
Assert 'F4 the capability check WITHOUT -Interactive is not one' (-not (Gated @('Assert-TestDesktopCapability -Name screen-pixels')))
Assert 'F5 a gate named only in a comment is not one' (-not (Gated @('# Assert-UserAbsent is called elsewhere', '$null = [Drv]::SendInput(1, $i, 40)')))
Assert 'F6 nor one named only in a string' (-not (Gated @('Write-Host "remember Assert-UserAbsent"')))
Assert 'F7 a script with no gate at all is not one' (-not (Gated @('$null = [Drv]::SendInput(1, $i, 40)')))

# The analyzer over a scratch directory: a declared, ungated grabber is a hard
# finding; the same script gated is clean; a lib\ helper is never asked.
$fx = Join-Path $env:TEMP ("fg-audit-gate-{0}" -f $PID)
New-Item -ItemType Directory -Force (Join-Path $fx 'lib') | Out-Null
try {
    Set-Content -LiteralPath (Join-Path $fx 'ungated.ps1') -Encoding ascii -Value '$null = [Drv]::SendInput(1, $i, 40)'
    Set-Content -LiteralPath (Join-Path $fx 'gated.ps1') -Encoding ascii -Value @('Assert-UserAbsent', '$null = [Drv]::SendInput(1, $i, 40)')
    Set-Content -LiteralPath (Join-Path $fx 'lib\helper.ps1') -Encoding ascii -Value '$null = [Drv]::SendInput(1, $i, 40)'
    $decl = @(
        [pscustomobject]@{ Script = 'ungated.ps1'; Reason = 'fixture'; Line = 1; Malformed = $false }
        [pscustomobject]@{ Script = 'gated.ps1'; Reason = 'fixture'; Line = 2; Malformed = $false }
        [pscustomobject]@{ Script = 'lib\helper.ps1'; Reason = 'fixture'; Line = 3; Malformed = $false }
    )
    $fxFind = @(Get-ForegroundAuditFindings -Root $fx -Declared $decl)
    Assert 'F8 a declared script with no presence gate is an `ungated` finding' (
        @($fxFind | Where-Object { $_.Kind -eq 'ungated' -and $_.Path -match 'ungated\.ps1$' }).Count -eq 1)
    Assert 'F9 the gated twin is clean' (@($fxFind | Where-Object { $_.Path -match '\\gated\.ps1$' }).Count -eq 0)
    Assert 'F10 a declared lib\ helper is not asked (its caller gates)' (
        @($fxFind | Where-Object { $_.Path -match 'helper\.ps1$' }).Count -eq 0)
    Assert 'F11 and `ungated` is a hard kind, so the sweep fails on it' ((Get-ForegroundAuditHardKinds) -contains 'ungated')
} catch {
    # An unwind here must score red, not skip to a green verdict (T1039).
    Write-Host "  FAIL F the analyzer fixture threw: $($_.Exception.Message)" -ForegroundColor Red
    $script:fail++
} finally {
    Remove-Item -Recurse -Force $fx -ErrorAction SilentlyContinue
}

# ===========================================================================
Write-Host ''
Write-Host '== G: a call to a helper''s named input-desktop entry is a site (T2730)'
# ===========================================================================
# The T780 hole from the other side: the helper marker exempts the HELPER, and
# nothing made its CALLERS sites - divider-ghost.ps1 -Live drives the real
# pointer only through Invoke-FrameLabInput, so its declaration read as stale.
$gx = Join-Path $env:TEMP ("fg-audit-entry-{0}" -f $PID)
New-Item -ItemType Directory -Force (Join-Path $gx 'lib') | Out-Null
try {
    $helperBody = @(
        '# input-desktop-helper: the SendInput below IS the input.'
        '# input-desktop-entry: Invoke-Pointer unless -Sink, -DryRun -- plays through SendInput by default.'
        'function Invoke-Pointer { param($Sink, [switch]$DryRun) $null = [Drv]::SendInput(1, $i, 40) }'
        'function Get-Helpless { return 1 }'
    )
    Set-Content -LiteralPath (Join-Path $gx 'lib\Pointer.ps1') -Encoding ascii -Value $helperBody
    Set-Content -LiteralPath (Join-Path $gx 'caller.ps1') -Encoding ascii -Value @(
        '. (Join-Path $PSScriptRoot ''lib\Pointer.ps1'')', 'Invoke-Pointer')
    Set-Content -LiteralPath (Join-Path $gx 'sinked.ps1') -Encoding ascii -Value @(
        'Invoke-Pointer -Sink $rec', 'Invoke-Pointer -DryRun', 'Get-Helpless')
    Set-Content -LiteralPath (Join-Path $gx 'nullsink.ps1') -Encoding ascii -Value @('Invoke-Pointer -Sink $null')
    Set-Content -LiteralPath (Join-Path $gx 'refused.ps1') -Encoding ascii -Value @(
        '# input-desktop-call: the forced Present answer is refused before anything is sent.'
        'Invoke-Pointer -Presence $present')
    Set-Content -LiteralPath (Join-Path $gx 'mentions.ps1') -Encoding ascii -Value @(
        '# Invoke-Pointer is dead off the input desktop.', 'Write-Host "Invoke-Pointer"')

    $g = @(Get-ForegroundAuditFindings -Root $gx -Declared $declNone)
    $undecl = @($g | Where-Object { $_.Kind -eq 'undeclared' })
    Assert 'G1 an undeclared script calling a helper entry point is a finding' (
        @($undecl | Where-Object { $_.Path -match '\\caller\.ps1$' }).Count -eq 1)
    Assert 'G2 and the finding names the entry and the helper it came through' (
        @($undecl | Where-Object { $_.Path -match '\\caller\.ps1$' -and $_.Detail -match 'Invoke-Pointer \(lib\\Pointer\.ps1\)' }).Count -eq 1)
    Assert 'G3 a call passing an `unless` parameter (-Sink $rec, -DryRun) is not a site' (
        @($g | Where-Object { $_.Path -match 'sinked\.ps1$' }).Count -eq 0)
    Assert 'G4 but -Sink $null is still the live sink, so it IS a site' (
        @($undecl | Where-Object { $_.Path -match 'nullsink\.ps1$' }).Count -eq 1)
    Assert 'G5 a call marked `# input-desktop-call:` with a reason is not a site' (
        @($g | Where-Object { $_.Path -match 'refused\.ps1$' }).Count -eq 0)
    Assert 'G6 an entry named only in a comment or a string is not a call' (
        @($g | Where-Object { $_.Path -match 'mentions\.ps1$' }).Count -eq 0)
    Assert 'G7 the helper''s own definition is not a finding (its marker exempts it)' (
        @($g | Where-Object { $_.Path -match 'Pointer\.ps1$' }).Count -eq 0)

    # Declared: the site is excused, and THEN the presence gate is required.
    $dCaller = @([pscustomobject]@{ Script = 'caller.ps1'; Reason = 'fixture'; Line = 1; Malformed = $false })
    $g = @(Get-ForegroundAuditFindings -Root $gx -Declared $dCaller -Files @((Join-Path $gx 'caller.ps1'), (Join-Path $gx 'lib\Pointer.ps1')))
    Assert 'G8 declared with no presence gate, a helper caller is `ungated`' (
        @($g | Where-Object { $_.Kind -eq 'ungated' -and $_.Path -match 'caller\.ps1$' }).Count -eq 1)
    Assert 'G9 and its declaration is NOT stale (the helper call is the site)' (
        @($g | Where-Object { $_.Kind -eq 'stale-declaration' }).Count -eq 0)
    Set-Content -LiteralPath (Join-Path $gx 'caller.ps1') -Encoding ascii -Value @('Assert-UserAbsent', 'Invoke-Pointer')
    $g = @(Get-ForegroundAuditFindings -Root $gx -Declared $dCaller -Files @((Join-Path $gx 'caller.ps1'), (Join-Path $gx 'lib\Pointer.ps1')))
    AssertEq 'G10 declared and gated, it is clean' 0 $g.Count

    # A scoped sweep that reads only the caller still knows the helper's entries.
    Set-Content -LiteralPath (Join-Path $gx 'caller.ps1') -Encoding ascii -Value @('Invoke-Pointer')
    $g = @(Get-ForegroundAuditFindings -Root $gx -Declared $declNone -Files @(Join-Path $gx 'caller.ps1') -Partial)
    Assert 'G11 a scoped sweep of the caller alone still reads lib\ for entries' (
        @($g | Where-Object { $_.Kind -eq 'undeclared' -and $_.Path -match 'caller\.ps1$' }).Count -eq 1)

    # The entry list cannot outlive a rename, and cannot be written badly.
    Set-Content -LiteralPath (Join-Path $gx 'lib\Pointer.ps1') -Encoding ascii -Value ($helperBody + @(
        '# input-desktop-entry: Invoke-Gone -- renamed away.'
        '# input-desktop-entry: Invoke-Pointer'))
    $g = @(Get-ForegroundAuditFindings -Root $gx -Declared $declNone -Files @(Join-Path $gx 'lib\Pointer.ps1'))
    Assert 'G12 an entry naming a function the file does not define is stale' (
        @($g | Where-Object { $_.Kind -eq 'stale-declaration' -and $_.Detail -match 'Invoke-Gone' }).Count -eq 1)
    Assert 'G13 an entry with no reason is malformed, not silently dropped' (
        @($g | Where-Object { $_.Kind -eq 'malformed-declaration' -and $_.Path -match 'Pointer\.ps1$' }).Count -eq 1)
    Set-Content -LiteralPath (Join-Path $gx 'pretend.ps1') -Encoding ascii -Value @(
        '# input-desktop-entry: Invoke-Mine -- a top-level script is not a helper.', 'function Invoke-Mine { }')
    $g = @(Get-ForegroundAuditFindings -Root $gx -Declared $declNone -Files @(Join-Path $gx 'pretend.ps1'))
    Assert 'G14 an entry line outside lib\ is not honoured: it is a malformed declaration' (
        @($g | Where-Object { $_.Kind -eq 'malformed-declaration' -and $_.Detail -match 'only honoured under lib' }).Count -eq 1)

    # The parser, direct.
    $pe = @(Get-ForegroundAuditEntryDecls -Text @('# input-desktop-entry: Start-Thing unless -Sink, -DryRun -- why', 'function Start-Thing { }') -Key 'lib\T.ps1')
    Assert 'G15 the entry parser reads the function, the unless list and the reason' (
        $pe.Count -eq 1 -and $pe[0].Function -eq 'Start-Thing' -and (@($pe[0].Unless) -join ',') -eq 'Sink,DryRun' -and $pe[0].Reason -eq 'why' -and $pe[0].Defined)
} catch {
    Write-Host "  FAIL G the entry fixture threw: $($_.Exception.Message)" -ForegroundColor Red
    $script:fail++
} finally {
    Remove-Item -Recurse -Force $gx -ErrorAction SilentlyContinue
}

# The real helpers name their entries: if one stops, the callers go quiet again.
$realEntries = @{
    'FrameLabInput.ps1'   = 'Invoke-FrameLabInput'
    'FrameLabTrigger.ps1' = 'Invoke-FrameLabTrigger'
    'FrameCapture.ps1'    = 'Start-FrameCapture'
    'FrameLabDriver.ps1'  = 'Invoke-FrameLabLiveRun'
}
foreach ($n in $realEntries.Keys) {
    $es = @(Get-ForegroundAuditEntryDecls -Path (Join-Path $Suite "lib\$n") -Key "lib\$n" |
        Where-Object { -not $_.Malformed -and $_.Defined -and $_.Function -eq $realEntries[$n] })
    AssertEq "G16 lib\$n names $($realEntries[$n]) as an input-desktop entry" 1 $es.Count
}

# ===========================================================================
Write-Host ''
Write-Host '== C: the sweep over the acceptance suite'
# ===========================================================================
Write-Host (Format-HarnessScopeLine $scope)

$planted = @()
if ($TeethCheck) {
    # Real files in the real swept directory, not synthesized findings: the
    # claim under test is that the SWEEP notices, which a hand-made object would
    # not exercise. One per family - a screen-DC violator is invisible to the
    # pre-T276 detector, so it is the arm that proves the widening landed.
    $planted = @(
        @{ Name = 'zz-foreground-audit-teeth.ps1'
           Body = '$null = [Drv]::SendInput(1, $inputs, 40)' }
        @{ Name = 'zz-foreground-audit-teeth-screendc.ps1'
           Body = '$hdc = [Drv]::GetDC([IntPtr]::Zero)' }
        # T780: in lib\, which the sweep did not read at all until it did.
        @{ Name = 'lib\zz-foreground-audit-teeth-helper.ps1'
           Body = '$hdc = [Drv]::GetDC([IntPtr]::Zero)' }
        # T2730: no site of its own - it reaches the real pointer through a
        # real helper's named entry point.
        @{ Name = 'zz-foreground-audit-teeth-entrycall.ps1'
           Body = '$r = Invoke-FrameLabInput -Path $p' }
        # T1795: DECLARED (below) but never asks whether a person is present.
        @{ Name = 'zz-foreground-audit-teeth-ungated.ps1'
           Body = '$null = [Drv]::SendInput(1, $inputs, 40)' }
    ) | ForEach-Object {
        $p = Join-Path $Suite $_.Name
        Set-Content -LiteralPath $p -Encoding ascii -Value @(
            '# planted by foreground-audit.ps1 -TeethCheck; deleted at the end of the run.'
            $_.Body
        )
        $p
    }
    Write-Host '  TEETH CHECK: four real undeclared violators are in the swept tree (one in lib\, one through a helper entry), plus one declared but ungated'
}

try {
    if ($TeethCheck) {
        # The real declaration list plus one for the planted ungated script, so
        # the sweep reads it as declared and the only thing wrong is the gate.
        $teethDecl = @(Get-ForegroundAuditDeclarations -Path (Join-Path $Suite 'lib\TestDesktop.ps1')) + @(
            [pscustomobject]@{ Script = 'zz-foreground-audit-teeth-ungated.ps1'; Reason = 'teeth'; Line = 0; Malformed = $false })
        $sweep = @(Get-ForegroundAuditFindings -Root $Suite -Declared $teethDecl)
    } elseif ($scope.Scoped) {
        # T1969: the changed scripts only. -Partial leaves a declaration naming
        # an unchanged script alone - it was judged when the floor last read it.
        $sweep = @(Get-ForegroundAuditFindings -Root $Suite -Files $scope.Files -Partial)
    } else {
        $sweep = @(Get-ForegroundAuditSweep $Suite)
    }
} finally {
    foreach ($p in $planted) { Remove-Item -LiteralPath $p -Force -ErrorAction SilentlyContinue }
}

$hardKinds = Get-ForegroundAuditHardKinds
$hard = @($sweep | Where-Object { $hardKinds -contains $_.Kind })

if ($TeethCheck) {
    Assert 'C1 goes red when an undeclared foreground grab is added' (
        @($hard | Where-Object { $_.Path -match 'zz-foreground-audit-teeth\.ps1' }).Count -eq 1)
    Assert 'C1b and when an undeclared screen-DC probe is added' (
        @($hard | Where-Object { $_.Path -match 'zz-foreground-audit-teeth-screendc' }).Count -eq 1)
    Assert 'C1c and when the unmarked helper is in lib\ (T780)' (
        @($hard | Where-Object { $_.Path -match 'zz-foreground-audit-teeth-helper' }).Count -eq 1)
    Assert 'C1e and when a script reaches the input desktop only through a helper entry (T2730)' (
        @($hard | Where-Object { $_.Path -match 'zz-foreground-audit-teeth-entrycall' -and $_.Kind -eq 'undeclared' }).Count -eq 1)
    Assert 'C1d and when a declared script never asks whether a person is present (T1795)' (
        @($hard | Where-Object { $_.Path -match 'zz-foreground-audit-teeth-ungated' -and $_.Kind -eq 'ungated' }).Count -eq 1)
} else {
    Assert 'C1 every input-desktop site in the suite is declared, and every declaration is live' ($hard.Count -eq 0)
    foreach ($h in $hard) {
        Write-Host "       $(Split-Path $h.Path -Leaf):$($h.Line) $($h.Kind) - $($h.Detail)"
    }
}

# A sweep that read no files would report zero violations and look identical to
# a clean one - the exact shape T271 exists for.
if ($scope.Scoped) {
    $read = @(@($scope.Files) | Where-Object { Test-Path -LiteralPath $_ -PathType Leaf })
    Assert "C2 the scoped sweep read every changed script ($($read.Count) of $(@($scope.Rel).Count))" (
        $read.Count -ge 1 -and $read.Count -eq @($scope.Rel).Count)
} else {
    $scanned = @(Get-ChildItem -LiteralPath $Suite -Filter *.ps1 -File).Count
    Assert 'C2 the sweep read the whole suite' ($scanned -gt 100)
}

# And the harness with it (T780). A scope regression is silent by construction:
# the findings stay at zero and nothing says fewer files were read.
$libCount = @(Get-ChildItem -LiteralPath (Join-Path $Suite 'lib') -Filter *.ps1 -File).Count
Assert "C2b the sweep reads lib\ too ($libCount helper(s))" ($libCount -ge 5)
Assert 'C2c and keys a helper by its lib\ path' (
    (Get-ForegroundAuditKey -Path (Join-Path $Suite 'lib\TestDesktop.ps1') -Root $Suite) -eq 'lib\TestDesktop.ps1')

# And it must still be finding the declared exceptions, or the detector has
# gone blind and C1 is green for the wrong reason.
$declaredNames = @(Get-ForegroundAuditDeclarations -Path (Join-Path $Suite 'lib\TestDesktop.ps1') |
    Where-Object { -not $_.Malformed } | ForEach-Object { $_.Script })
# Helper-entry calls count (T2730): divider-ghost.ps1 reaches the input desktop
# only through lib\FrameLabInput.ps1 / lib\FrameCapture.ps1.
$liveEntries = New-Object System.Collections.ArrayList
foreach ($lf in @(Get-ChildItem -LiteralPath (Join-Path $Suite 'lib') -Filter *.ps1 -File)) {
    if (Test-ForegroundAuditExempt -Path $lf.FullName) { continue }
    foreach ($e in @(Get-ForegroundAuditEntryDecls -Path $lf.FullName -Key "lib\$($lf.Name)")) { [void]$liveEntries.Add($e) }
}
$liveTable = ConvertTo-ForegroundAuditEntryTable $liveEntries
$stillGrabbing = 0
$viaHelper = @()
foreach ($n in $declaredNames) {
    $p = Join-Path $Suite $n
    if (-not (Test-Path -LiteralPath $p)) { continue }
    $ss = @(Get-ForegroundAuditSites -Path $p -Entries $liveTable -Key $n)
    if ($ss.Count -gt 0) { $stillGrabbing++ }
    if (@($ss | Where-Object { $_.Family -ne 'helper' }).Count -eq 0 -and $ss.Count -gt 0) { $viaHelper += $n }
}
AssertEq 'C3 every declared exception still needs the input desktop' $declaredNames.Count $stillGrabbing
Write-Host "  ($($declaredNames.Count) script(s) declared interactive-by-design: $($declaredNames -join ', '))"
# The helper family must be live in the sweep too, or C1's green says nothing
# about it (T2730).
Assert "C3b the helper-entry family is exercised by a real declared script ($($viaHelper -join ', '))" ($viaHelper.Count -ge 1)

# The widened family must be LIVE in the sweep, not merely implemented: if no
# script in the suite still reads a screen DC, C1's green says nothing about it.
# test-desktop-spike is that script by design (it MEASURES what is dead off the
# input desktop, so it has to reach both), and it is declared.
$screenDc = @()
foreach ($n in $declaredNames) {
    $p = Join-Path $Suite $n
    if (-not (Test-Path -LiteralPath $p)) { continue }
    if (@(Get-ForegroundAuditSites -Path $p | Where-Object { $_.Family -eq 'screen-dc' }).Count -gt 0) {
        $screenDc += $n
    }
}
Assert 'C4 the screen-DC family is exercised by a real declared script' ($screenDc.Count -ge 1)
Write-Host "  (screen-DC readers, all declared: $($screenDc -join ', '))"

Write-Host ''
Complete-TestBody  # T1039: the run reached the end of its body
Write-TestVerdict -Label ('T272/T276/T780 ACCEPTANCE' + (Get-HarnessScopeLabel $scope)) -Pass $script:pass -Fail $script:fail -MinPass 50
