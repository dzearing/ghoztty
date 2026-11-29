# T2726 acceptance: a run on the user's real LOCALAPPDATA starts from the
# design defaults for every remembered chrome preference, and leaves the user's
# own debug preferences exactly as it found them.
#
# THE DEFECT. The debug build remembers chrome tastes in files under
# %LOCALAPPDATA%\ghoztty\*-debug. A pooled acceptance worker has a private
# LOCALAPPDATA; a hand run, the runner's main / exclusive / confirm phases and
# both lanes' turns all share the real one, so one run's drag became the next
# run's default (T2380: a 360 DIP card width left on 2026-10-27 kept
# viewer-narrow-pane.ps1 red for nine days). lib\ChromePrefVault.ps1 is the
# fix; lib\TestDesktop.ps1 arms it at load for every GUI harness.
#
# Sections:
#
#   A  the source scanner: a planted non-test literal is a finding, a test
#      block and a comment are not, and a row whose literal is gone is stale
#   B  every `-debug` literal in src\apprt\win32 is classified (the teeth: a
#      new remembered preference cannot leak run to run without a row)
#   C  the vault over a scratch LOCALAPPDATA: snapshot, reset, restore, two
#      holders, and recovery after a killed holder
#   D  the decision: only the real per-user folder is vaulted
#   E  end to end on the REAL LOCALAPPDATA: a child PowerShell that loads the
#      vault and poisons the card width leaves every preference file
#      byte-identical once it exits (validation criterion 3, in miniature)
#   F  the wiring: TestDesktop.ps1 arms it, and the harness floor runs this
#
# No app launch, no ghoztty verb, no zig build - safe on the harness floor.
#
#   powershell -NoProfile -File test\win32\chrome-pref-vault.ps1
#   powershell -NoProfile -File test\win32\chrome-pref-vault.ps1 -NegativeControl
#
# @lineage-safe - the session-layout name in section C is a fixture file in a
# scratch LOCALAPPDATA, planted to prove an exempt file is never touched.
#
# isolation: none - this script never runs a ghoztty verb. Section E touches
# the real debug preference files only through the vault under test, and puts
# them back.
param(
    [string]$Repo,
    [switch]$NegativeControl
)

$ErrorActionPreference = 'Stop'
if (-not $Repo) { $Repo = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent }

# T1511: the shared scorer, and the dot-source is also what ARMS the run.
. (Join-Path $PSScriptRoot 'lib\TestScore.ps1')
. (Join-Path $PSScriptRoot 'lib\ChromePrefVault.ps1')
. (Join-Path $Repo 'scripts\lib\HardDelete.ps1')

$script:failures = 0
$script:passes = 0
$script:skipped = 0
function Assert($name, $cond, $detail = '') {
    if ($cond) { "  PASS $name"; $script:passes++ }
    else { "  FAIL $name $detail"; $script:failures++ }
}

function Get-FileSig([string]$Path) {
    if (-not (Test-Path -LiteralPath $Path)) { return '<absent>' }
    return (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash
}

function Start-Sleeper {
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = Join-Path $env:SystemRoot 'System32\cmd.exe'
    $psi.Arguments = '/c ping -n 120 127.0.0.1 >nul'
    $psi.CreateNoWindow = $true
    $psi.UseShellExecute = $false
    return [System.Diagnostics.Process]::Start($psi)
}

$fixtureDir = Join-Path $Repo ("temp\chrome-pref-vault-{0}" -f $PID)
$mutex = "Local\ghoztty-test-chrome-pref-vault-t2726-$PID"
$sleepers = New-Object System.Collections.ArrayList
$findings = @()

try {
    New-Item -ItemType Directory -Force -Path $fixtureDir | Out-Null

    # -----------------------------------------------------------------------
    "== A: the scanner reads code, not tests or comments"
    # -----------------------------------------------------------------------
    $src = Join-Path $fixtureDir 'src'
    New-Item -ItemType Directory -Force -Path $src | Out-Null
    $zig = @(
        'const std = @import("std");'
        '/// stored in "doc_comment-debug"'
        '// "line_comment-debug"'
        'fn path() []const u8 {'
        '    return if (is_debug) "new_pref-debug" else "new_pref";'
        '}'
        'test "name" {'
        '    try std.testing.expectEqualStrings("in_test-debug", path());'
        '}'
    ) -join "`n"
    [System.IO.File]::WriteAllText((Join-Path $src 'fixture.zig'), $zig)
    $lits = @(Get-ChromePrefDebugLiterals -SrcDir $src)
    $names = @($lits | ForEach-Object { $_.Literal })
    Assert 'A1 a non-test literal is read' ($names -contains 'new_pref-debug') "(got: $($names -join ', '))"
    Assert 'A2 ...at its line' ($lits.Count -ge 1 -and $lits[0].Line -eq 5) "(got: $(@($lits | ForEach-Object { $_.Line }) -join ','))"
    Assert 'A3 a test block and comments are not' ($names.Count -eq 1) "(got: $($names -join ', '))"
    $fixtureTable = @([pscustomobject]@{ File = 'fixture.zig'; Literal = 'gone-debug'; Class = 'exempt'; Names = @(); Why = 'x' })
    $fx = @(Get-ChromePrefVaultFindings -SrcDir $src -Table $fixtureTable)
    $findings = $fx
    Assert 'A4 the unlisted literal is an unclassified finding' (@($fx | Where-Object { $_.Kind -eq 'unclassified' -and $_.Literal -eq 'new_pref-debug' }).Count -eq 1)
    Assert 'A5 a row whose literal is gone is stale' (@($fx | Where-Object { $_.Kind -eq 'stale' -and $_.Literal -eq 'gone-debug' }).Count -eq 1)

    # -----------------------------------------------------------------------
    ""
    "== B: every -debug name the win32 app spells is classified"
    # -----------------------------------------------------------------------
    $live = Join-Path $Repo 'src\apprt\win32'
    $liveLits = @(Get-ChromePrefDebugLiterals -SrcDir $live)
    Assert 'B0 premise: the scanner finds the known literals' ($liveLits.Count -ge 20) "(found $($liveLits.Count))"
    $liveFind = @(Get-ChromePrefVaultFindings -SrcDir $live)
    foreach ($f in $liveFind) { "    $($f.Kind): $($f.File) '$($f.Literal)'$(if ($f.Line) { " line $($f.Line)" }) - classify it in test\win32\lib\ChromePrefVault.ps1" }
    Assert "B1 no unclassified or stale -debug literal ($($liveLits.Count) read)" ($liveFind.Count -eq 0) "($($liveFind.Count) found)"
    $resetNames = @((Get-ChromePrefVaultTable) | Where-Object { $_.Class -eq 'reset' } | ForEach-Object { $_.Names })
    Assert 'B2 the T2380 card width is in the reset class' ($resetNames -contains 'viewer_sidepanel_width-debug')
    Assert 'B3 the pane sidebar flags are in the reset class' ($resetNames -contains 'pane_sidebar-debug')

    # -----------------------------------------------------------------------
    ""
    "== C: the vault over a scratch LOCALAPPDATA"
    # -----------------------------------------------------------------------
    $lad = Join-Path $fixtureDir 'lad'
    $gd = Join-Path $lad 'ghoztty'
    New-Item -ItemType Directory -Force -Path $gd | Out-Null
    $width = Join-Path $gd 'viewer_sidepanel_width-debug'
    $sidebar = Join-Path $gd 'pane_sidebar-debug'
    $seen = Join-Path $gd 'whats-new-seen-debug'
    $frame = Join-Path $gd 'shortcut-guide-frame-debug'
    $layout = Join-Path $gd 'session-layout-debug.json'
    [System.IO.File]::WriteAllText($width, "360`n")
    [System.IO.File]::WriteAllText($sidebar, "1 0 300 1`n")
    [System.IO.File]::WriteAllText($seen, "1.56.40`n")
    [System.IO.File]::WriteAllText($layout, '{"windows":[]}')
    $before = @{}
    foreach ($p in @($width, $sidebar, $seen, $frame, $layout)) { $before[$p] = Get-FileSig $p }

    $e = Enter-ChromePrefVault -LocalAppData $lad -MutexName $mutex
    Assert 'C1 the first holder snapshots' ($e.Snapshotted -eq $true)
    Assert 'C2 the reset class is gone after entry' (-not (Test-Path $width) -and -not (Test-Path $sidebar)) "(width=$(Test-Path $width) sidebar=$(Test-Path $sidebar))"
    Assert 'C3 a preserve-class file is left in place' ((Get-FileSig $seen) -eq $before[$seen])
    Assert 'C4 an exempt file is never touched' ((Get-FileSig $layout) -eq $before[$layout])

    # The run moves things, as a drag and a panel open would.
    [System.IO.File]::WriteAllText($width, "220`n")
    [System.IO.File]::WriteAllText($frame, "10 10 400 300 96`n")
    [System.IO.File]::WriteAllText($seen, "9.9.9`n")
    $x = Exit-ChromePrefVault -LocalAppData $lad -MutexName $mutex
    Assert 'C5 the last holder restores' ($x.Restored -eq $true)
    $same = @(@($width, $sidebar, $seen, $frame, $layout) | Where-Object { (Get-FileSig $_) -ne $before[$_] })
    Assert 'C6 every file is byte-identical to before (a created frame removed)' ($same.Count -eq 0) "(differs: $(@($same | ForEach-Object { Split-Path -Leaf $_ }) -join ', '))"
    Assert 'C7 the vault directory is gone' (-not (Test-Path (Get-ChromePrefVaultDir -LocalAppData $lad)))

    # Two holders: the second must not snapshot the first one's resets, and
    # the first to leave must not restore under the other.
    $s1 = Start-Sleeper; [void]$sleepers.Add($s1)
    $e1 = Enter-ChromePrefVault -LocalAppData $lad -HolderPid $s1.Id -MutexName $mutex
    [System.IO.File]::WriteAllText($width, "500`n")
    $e2 = Enter-ChromePrefVault -LocalAppData $lad -MutexName $mutex
    Assert 'C8 a second live holder does not re-snapshot' ($e1.Snapshotted -and -not $e2.Snapshotted -and $e2.Holders -eq 2) "(snap1=$($e1.Snapshotted) snap2=$($e2.Snapshotted) holders=$($e2.Holders))"
    $x2 = Exit-ChromePrefVault -LocalAppData $lad -MutexName $mutex
    Assert 'C9 leaving while another holder lives restores nothing' ($x2.Restored -eq $false -and $x2.Holders -eq 1) "(restored=$($x2.Restored) holders=$($x2.Holders))"

    # The other holder is KILLED: no teardown runs. The next entry restores
    # the user's originals first, then snapshots THOSE.
    $s1.Kill(); [void]$s1.WaitForExit(10000)
    [System.IO.File]::WriteAllText($width, "999`n")
    $e3 = Enter-ChromePrefVault -LocalAppData $lad -MutexName $mutex
    Assert 'C10 a killed holder is pruned and its originals recovered' ($e3.Snapshotted -and $e3.Recovered -gt 0 -and $e3.Holders -eq 1) "(snap=$($e3.Snapshotted) recovered=$($e3.Recovered) holders=$($e3.Holders))"
    $x3 = Exit-ChromePrefVault -LocalAppData $lad -MutexName $mutex
    $same = @(@($width, $sidebar, $seen, $frame, $layout) | Where-Object { (Get-FileSig $_) -ne $before[$_] })
    Assert 'C11 ...and the user ends with their own files, not the killed run''s' ($x3.Restored -and $same.Count -eq 0) "(differs: $(@($same | ForEach-Object { Split-Path -Leaf $_ }) -join ', '))"

    # -----------------------------------------------------------------------
    ""
    "== D: only the real per-user folder is vaulted"
    # -----------------------------------------------------------------------
    $real = 'C:\Users\someone\AppData\Local'
    Assert 'D1 the real folder is' (Test-ChromePrefVaultNeeded -LocalAppData $real -RealLocalAppData $real)
    Assert 'D2 ...however it is spelled' (Test-ChromePrefVaultNeeded -LocalAppData 'c:\users\SOMEONE\appdata\local\' -RealLocalAppData $real)
    Assert 'D3 a worker''s private root is not' (-not (Test-ChromePrefVaultNeeded -LocalAppData 'D:\temp\apw1\lad' -RealLocalAppData $real))
    Assert 'D4 an unknown real folder is not' (-not (Test-ChromePrefVaultNeeded -LocalAppData $real -RealLocalAppData ''))

    # -----------------------------------------------------------------------
    ""
    "== E: end to end on the real LOCALAPPDATA"
    # -----------------------------------------------------------------------
    $realLad = [Environment]::GetFolderPath('LocalApplicationData')
    $realVault = Get-ChromePrefVaultDir -LocalAppData $realLad
    $otherHolders = @()
    if (Test-Path -LiteralPath $realVault) { $otherHolders = @(Get-ChromePrefVaultHolders -VaultDir $realVault) }
    if ($otherHolders.Count -gt 0) {
        # A live run elsewhere (the other lane) holds the vault, so the child's
        # exit would rightly restore nothing yet; the C section proved the
        # mechanics on a scratch root.
        "  SKIP E: the real vault is held by live run(s) $($otherHolders -join ', ') - the restore would wait for them"
        $script:skipped++
    } else {
        $prefPaths = @(Get-ChromePrefPaths -LocalAppData $realLad | ForEach-Object { $_.Path })
        $sigBefore = @{}
        foreach ($p in $prefPaths) { $sigBefore[$p] = Get-FileSig $p }
        $childLib = Join-Path $PSScriptRoot 'lib\ChromePrefVault.ps1'
        $childWidth = Join-Path $realLad 'ghoztty\viewer_sidepanel_width-debug'
        $childScript = Join-Path $fixtureDir 'child.ps1'
        $childOut = Join-Path $fixtureDir 'child.txt'
        [System.IO.File]::WriteAllText($childScript, (@(
                    ". '$childLib'"
                    'Initialize-TestChromePrefVault'
                    "`$armed = [bool]`$global:GhozttyChromePrefVaultArmed"
                    "`$reset = -not (Test-Path -LiteralPath '$childWidth')"
                    "[System.IO.File]::WriteAllText('$childWidth', ""444``n"")"
                    "`"armed=`$armed reset=`$reset`""
                ) -join "`r`n"))
        $env:GHOZTTY_TEST_CHROME_PREFS = $null
        # The child's stderr is the evidence, not a reason to unwind (T2176).
        $eap = $ErrorActionPreference
        $ErrorActionPreference = 'Continue'
        try {
            $cp = Start-Process -FilePath (Join-Path $PSHOME 'powershell.exe') -NoNewWindow -Wait -PassThru `
                -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$childScript`"") `
                -RedirectStandardOutput $childOut -RedirectStandardError "$childOut.err"
            $null = $cp
        } finally { $ErrorActionPreference = $eap }
        $childText = if (Test-Path $childOut) { [System.IO.File]::ReadAllText($childOut) } else { '' }
        Assert 'E1 the child armed the vault on the real folder' ($childText -match 'armed=True') "(child said: $($childText.Trim()))"
        Assert 'E2 ...and started with the card width at its default (no file)' ($childText -match 'reset=True') "(child said: $($childText.Trim()))"
        $moved = @($prefPaths | Where-Object { (Get-FileSig $_) -ne $sigBefore[$_] })
        Assert "E3 every one of $($prefPaths.Count) real preference file(s) is byte-identical after the child exits" ($moved.Count -eq 0) "(moved: $(@($moved | ForEach-Object { Split-Path -Leaf $_ }) -join ', '))"
        Assert 'E4 the real vault is gone once its last holder left' (-not (Test-Path -LiteralPath $realVault))
    }

    # -----------------------------------------------------------------------
    ""
    "== F: the wiring"
    # -----------------------------------------------------------------------
    $tdText = [System.IO.File]::ReadAllText((Join-Path $PSScriptRoot 'lib\TestDesktop.ps1'))
    $code = ($tdText -split "`n" | Where-Object { $_ -notmatch '^\s*#' }) -join "`n"
    Assert 'F1 TestDesktop.ps1 loads the vault and arms it at load' (
        $code -match "ChromePrefVault\.ps1" -and $code -match '(?m)^Initialize-TestChromePrefVault\s*$')
    . (Join-Path $Repo 'scripts\lib\HarnessFloor.ps1')
    $floor = @(Get-HarnessFloorAudits | ForEach-Object { [string]$_.Name })
    Assert 'F2 chrome-pref-vault.ps1 is a member of the harness floor' ($floor -contains 'chrome-pref-vault.ps1') "(set: $($floor.Count) rows)"
    Assert 'F3 it is not listed as a pending exception' (-not (Get-HarnessFloorPending).ContainsKey('chrome-pref-vault.ps1'))

    # -----------------------------------------------------------------------
    # Negative control: section A's planted literal must be reported; assert -
    # INVERTED - that it is not. A working scanner fails this, so a healthy
    # repo scores exactly 1 FAILURE here.
    # -----------------------------------------------------------------------
    if ($NegativeControl) {
        ""
        "NEGATIVE CONTROL: asserting the planted unclassified literal goes unreported - a working scanner MUST fail this"
        Assert 'N1 the planted literal goes unreported (inverted)' (@($findings | Where-Object { $_.Kind -eq 'unclassified' }).Count -eq 0) "(1 finding is the healthy answer)"
    }
}
catch {
    # T1511: score the throw rather than unwinding past it to a green verdict.
    Assert 'the run finished its sections' $false "(threw: $($_.Exception.Message))"
    $_.ScriptStackTrace
}
finally {
    foreach ($s in $sleepers) { try { if (-not $s.HasExited) { $s.Kill() } } catch { } }
    if (Test-Path -LiteralPath $fixtureDir) { [void](Remove-TreeHard -Path $fixtureDir) }
}

Complete-TestBody

""
Write-TestVerdict -Pass $script:passes -Fail $script:failures -Skipped $script:skipped
