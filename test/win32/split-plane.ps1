<#
.SYNOPSIS
  Acceptance test for scripts\split-plane.py and scripts\split-plane-proof.py (T4460).

.DESCRIPTION
  The plane-split tool was written for the win32 pane files (T1775) and could
  not cut src\remote\connection.zig: it anchored its alias block after a
  `const log =` line that file does not have, its banner described a win32
  pane, it only made column-0 decls `pub` (a moved struct's private members
  the owner still reached failed to compile), and it had no notion of a plane
  that holds only tests - such a plane exports nothing, so nothing imports it
  and its tests silently stop running.

  Each arm builds a small owner fixture, cuts it, and reads the result:

    A. an owner with no `const log =`: the alias block lands after the
       LEADING import block, not after a later `const testing` import, and
       the banner names the owner file instead of "the pane".
    B. an owner WITH `const log =` keeps the old anchor.
    C. members: a moved struct's private member the owner reaches becomes
       `pub`; a function-local `const` inside the moved code does not.
    D. --tests with an existing `test { }` block: the plane is referenced
       there, no alias block is written, and the proof passes.
    E. --tests with no `test { }` block: one is created, and the proof passes.
    F. --tests refuses when the owner still names a moved helper.
    G. negative control: a hand edit in a plane fails the proof.

  When zig is on PATH every output is also run through `zig ast-check`.

  Pure logic: no exe, no window, no agent. Runs anywhere python runs.
  ASCII-only by design (PS 5.1 on this box mangles non-ASCII on rewrite).

  powershell -NoProfile -File test\win32\split-plane.ps1
#>
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'

$script:passes = 0
$script:failures = 0
function Assert($name, $cond, $detail = '') {
    if ($cond) {
        "  PASS $name"
        $script:passes++
    } else {
        "  FAIL $name$(if ($detail) { " -- $detail" })"
        $script:failures++
    }
}

. (Join-Path $PSScriptRoot 'lib\TestScore.ps1')

$repo = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$tool = Join-Path $repo 'scripts\split-plane.py'
$proof = Join-Path $repo 'scripts\split-plane-proof.py'
$work = Join-Path $env:TEMP ("t4460-split-plane-" + $PID)
$zig = Get-Command zig -ErrorAction SilentlyContinue

function Write-Lf([string]$path, [string[]]$lines) {
    [IO.File]::WriteAllText($path, (($lines -join "`n") + "`n"), (New-Object Text.UTF8Encoding($false)))
}

function Read-Lines([string]$path) {
    ([IO.File]::ReadAllText($path)) -split "`n"
}

# Runs python with the arguments; returns @{ Code; Out } (output joined).
function Invoke-Py([string[]]$argv) {
    # PS 5.1 wraps native stderr in ErrorRecords, which 'Stop' would throw on;
    # the refusal arm (F) reads python's stderr as its answer.
    $ErrorActionPreference = 'Continue'
    $out = & python @argv 2>&1 | ForEach-Object { "$_" }
    @{ Code = $LASTEXITCODE; Out = ($out -join "`n") }
}

function Test-AstCheck([string]$label, [string[]]$paths) {
    if (-not $zig) { return }
    foreach ($p in $paths) {
        $o = & zig ast-check $p 2>&1 | ForEach-Object { "$_" }
        Assert "$label zig ast-check $(Split-Path -Leaf $p)" ($LASTEXITCODE -eq 0) ($o -join ' | ')
    }
}

# An owner shaped like src\remote\connection.zig: no `const log =`, a
# leading import block, a later `const testing` import, private struct
# members used across the cut, a fn-local const, and a trailing test block.
$ownerNoLog = @(
    '//! Fixture owner (T4460).',
    '',
    'const std = @import("std");',
    'const Allocator = std.mem.Allocator;',
    '',
    'const protocol = @import("protocol.zig");',
    '',
    '/// Scratch size.',
    'const buf_size: usize = 16;',
    '',
    'const Beat = struct {',
    '    seq: u64,',
    '    const encoded_len = 8;',
    '    fn decode(x: u64) Beat {',
    '        const local_k = 2;',
    '        return .{ .seq = x * local_k };',
    '    }',
    '};',
    '',
    'pub const Conn = struct {',
    '    n: u64 = 0,',
    '    fn nowMs(self: *Conn) u64 {',
    '        return self.n;',
    '    }',
    '    pub fn take(self: *Conn) u64 {',
    '        const b = Beat.decode(self.n);',
    '        return b.seq + Beat.encoded_len;',
    '    }',
    '};',
    '',
    'fn useBeat(c: *Conn) u64 {',
    '    return c.nowMs() + buf_size;',
    '}',
    '',
    'const testing = std.testing;',
    'const test_util = @import("test_util.zig");',
    '',
    'fn helperForTests(x: u64) u64 {',
    '    return x + 1;',
    '}',
    '',
    'test "beat decodes" {',
    '    const b = Beat.decode(3);',
    '    try testing.expectEqual(@as(u64, 6), helperForTests(b.seq) - 1);',
    '}',
    '',
    'test "conn takes" {',
    '    var c: Conn = .{};',
    '    try testing.expect(c.take() >= 8);',
    '}',
    '',
    'test {',
    '    _ = @import("other.zig");',
    '}'
)

function Find-Line([string[]]$lines, [string]$text) {
    for ($i = 0; $i -lt $lines.Count; $i++) { if ($lines[$i] -eq $text) { return $i + 1 } }
    return -1
}

try {
    if (-not (Get-Command python -ErrorAction SilentlyContinue)) {
        throw 'python is not on PATH; split-plane.py cannot run here'
    }
    New-Item -ItemType Directory -Force $work | Out-Null

    # --- A. no `const log =`: anchor after the leading import block ---------
    ''
    '-- A. an owner with no const log line'
    $dirA = Join-Path $work 'a'; New-Item -ItemType Directory -Force $dirA | Out-Null
    $ownerA = Join-Path $dirA 'conn.zig'; $planeA = Join-Path $dirA 'conn_beat.zig'
    Write-Lf $ownerA $ownerNoLog
    Copy-Item $ownerA (Join-Path $dirA 'before.zig')
    $s = Find-Line $ownerNoLog 'const Beat = struct {'
    $e = $s + 7
    $r = Invoke-Py @($tool, $ownerA, $planeA, 'beat', "$s-$e")
    Assert 'A1 the cut runs (it used to raise StopIteration)' ($r.Code -eq 0) $r.Out
    $after = Read-Lines $ownerA
    $imp = Find-Line $after 'const protocol = @import("protocol.zig");'
    $planeImport = Find-Line $after 'const beat = @import("conn_beat.zig");'
    $testingAt = Find-Line $after 'pub const testing = std.testing;'
    if ($testingAt -lt 0) { $testingAt = Find-Line $after 'const testing = std.testing;' }
    Assert 'A2 the alias block follows the leading import block' `
        ($imp -gt 0 -and $planeImport -gt $imp -and $planeImport -lt (Find-Line $after '/// Scratch size.')) `
        "protocol import at $imp, plane import at $planeImport"
    Assert 'A3 and not the later const testing import' ($planeImport -lt $testingAt) "plane import at $planeImport, testing at $testingAt"
    $text = $after -join "`n"
    Assert 'A4 the banner names the owner file' ($text -match 'used to live inline in conn\.zig') ''
    Assert 'A5 and no longer calls it the pane' (-not ($text -match 'This file is the pane')) ''
    Assert 'A6 the moved struct is aliased back' ($after -contains 'pub const Beat = beat.Beat;') ''
    $p = Invoke-Py @($proof, (Join-Path $dirA 'before.zig'), $ownerA, $planeA)
    Assert 'A7 the proof passes' ($p.Out -match 'PROOF OK') $p.Out

    # --- C. members across the cut (same fixture as A) -----------------------
    ''
    '-- C. members made pub across the cut'
    $plane = Read-Lines $planeA
    Assert 'C1 a moved private member the owner reaches becomes pub' ($plane -contains '    pub const encoded_len = 8;') ''
    Assert 'C2 so does a moved private method the owner calls' ($plane -contains '    pub fn decode(x: u64) Beat {') ''
    Assert 'C3 a fn-local const in the moved code is left alone' ($plane -contains '        const local_k = 2;') ''
    Assert 'C4 the struct field line is untouched' ($plane -contains '    seq: u64,') ''
    Test-AstCheck 'A/C' @($ownerA, $planeA)

    # --- B. legacy anchor ----------------------------------------------------
    ''
    '-- B. an owner with a const log line keeps the old anchor'
    $dirB = Join-Path $work 'b'; New-Item -ItemType Directory -Force $dirB | Out-Null
    $ownerB = Join-Path $dirB 'conn.zig'; $planeB = Join-Path $dirB 'conn_beat.zig'
    $withLog = @($ownerNoLog[0..5]) + @('const log = std.log.scoped(.conn);') + @($ownerNoLog[6..($ownerNoLog.Count - 1)])
    Write-Lf $ownerB $withLog
    $s = Find-Line $withLog 'const Beat = struct {'
    $r = Invoke-Py @($tool, $ownerB, $planeB, 'beat', "$s-$($s + 7)")
    $after = Read-Lines $ownerB
    $logAt = Find-Line $after 'const log = std.log.scoped(.conn);'
    Assert 'B1 the cut runs' ($r.Code -eq 0) $r.Out
    Assert 'B2 the banner sits right after the log line' `
        ($logAt -gt 0 -and $after[$logAt] -eq '' -and $after[$logAt + 2] -eq '// Split modules (T1775)') `
        "log at $logAt; next lines: $($after[$logAt]) / $($after[$logAt + 2])"

    # --- D. --tests with an existing test block ------------------------------
    ''
    '-- D. --tests with an existing test { } block'
    $dirD = Join-Path $work 'd'; New-Item -ItemType Directory -Force $dirD | Out-Null
    $ownerD = Join-Path $dirD 'conn.zig'; $planeD = Join-Path $dirD 'conn_test_beat.zig'
    Write-Lf $ownerD $ownerNoLog
    Copy-Item $ownerD (Join-Path $dirD 'before.zig')
    $s = Find-Line $ownerNoLog 'fn helperForTests(x: u64) u64 {'
    $e = (Find-Line $ownerNoLog 'test "conn takes" {') + 3
    $r = Invoke-Py @($tool, '--tests', $ownerD, $planeD, 'beat_tests', "$s-$e")
    Assert 'D1 the tests cut runs' ($r.Code -eq 0) $r.Out
    $after = Read-Lines $ownerD
    $tb = Find-Line $after 'test {'
    Assert 'D2 the owner test block references the plane' `
        ($tb -gt 0 -and $after[$tb] -eq '    _ = @import("other.zig");' -and $after[$tb + 1] -eq '    _ = @import("conn_test_beat.zig");' -and $after[$tb + 2] -eq '}') `
        (($after[($tb - 1)..($tb + 2)]) -join ' | ')
    Assert 'D3 exactly one test block remains' (@($after | Where-Object { $_ -eq 'test {' }).Count -eq 1) ''
    Assert 'D4 no alias block was written' (-not ($after -contains '// Split modules (T1775)')) ''
    $plane = Read-Lines $planeD
    Assert 'D5 the moved helper stays private in the plane' ($plane -contains 'fn helperForTests(x: u64) u64 {') ''
    Assert 'D6 the plane aliases what its tests use' (($plane -contains 'const Beat = conn.Beat;') -and ($plane -contains 'const Conn = conn.Conn;')) ''
    Assert 'D7 the owner member a test calls through conn.take is already pub; nowMs is not touched' `
        ($after -contains '    fn nowMs(self: *Conn) u64 {') ''
    $p = Invoke-Py @($proof, (Join-Path $dirD 'before.zig'), $ownerD, $planeD)
    Assert 'D8 the proof passes' ($p.Out -match 'PROOF OK') $p.Out
    Test-AstCheck 'D' @($ownerD, $planeD)

    # --- E. --tests with no test block --------------------------------------
    ''
    '-- E. --tests when the owner has no test { } block'
    $dirE = Join-Path $work 'e'; New-Item -ItemType Directory -Force $dirE | Out-Null
    $ownerE = Join-Path $dirE 'conn.zig'; $planeE = Join-Path $dirE 'conn_test_beat.zig'
    $noBlock = @($ownerNoLog[0..($ownerNoLog.Count - 5)])
    Write-Lf $ownerE $noBlock
    Copy-Item $ownerE (Join-Path $dirE 'before.zig')
    $s = Find-Line $noBlock 'fn helperForTests(x: u64) u64 {'
    $e = (Find-Line $noBlock 'test "conn takes" {') + 3
    $r = Invoke-Py @($tool, '--tests', $ownerE, $planeE, 'beat_tests', "$s-$e")
    Assert 'E1 the tests cut runs' ($r.Code -eq 0) $r.Out
    $after = Read-Lines $ownerE
    $tb = Find-Line $after 'test {'
    Assert 'E2 a test block was created that references the plane' `
        ($tb -gt 0 -and $after[$tb] -eq '    _ = @import("conn_test_beat.zig");' -and $after[$tb + 1] -eq '}') `
        "test { at $tb"
    $p = Invoke-Py @($proof, (Join-Path $dirE 'before.zig'), $ownerE, $planeE)
    Assert 'E3 the proof passes over the created block' ($p.Out -match 'PROOF OK') $p.Out
    Test-AstCheck 'E' @($ownerE, $planeE)

    # --- F. --tests refuses a helper the owner still uses --------------------
    ''
    '-- F. --tests refuses to strand a helper the owner still uses'
    $dirF = Join-Path $work 'f'; New-Item -ItemType Directory -Force $dirF | Out-Null
    $ownerF = Join-Path $dirF 'conn.zig'; $planeF = Join-Path $dirF 'conn_test_beat.zig'
    Write-Lf $ownerF $ownerNoLog
    # move helperForTests alone; the remaining "beat decodes" test still calls it
    $s = Find-Line $ownerNoLog 'fn helperForTests(x: u64) u64 {'
    $r = Invoke-Py @($tool, '--tests', $ownerF, $planeF, 'beat_tests', "$s-$($s + 2)")
    Assert 'F1 the cut exits nonzero' ($r.Code -ne 0) "exit $($r.Code)"
    Assert 'F2 and names the stranded helper' ($r.Out -match 'still uses moved decls: helperForTests') $r.Out
    Assert 'F3 and writes nothing' (-not (Test-Path $planeF)) ''

    # --- G. negative control: the proof catches a hand edit -----------------
    ''
    '-- G. negative control: a hand edit fails the proof'
    $edited = (Read-Lines $planeD) | ForEach-Object { $_ -replace 'return x \+ 1;', 'return x + 2;' }
    $editedPath = Join-Path $dirD 'conn_test_beat.zig'
    Write-Lf $editedPath $edited
    $p = Invoke-Py @($proof, (Join-Path $dirD 'before.zig'), $ownerD, $editedPath)
    Assert 'G1 the proof fails' ($p.Out -match 'PROOF FAILED') $p.Out
    Assert 'G2 and names the edited line' ($p.Out -match 'return x \+ 2;') $p.Out

    Complete-TestBody
}
finally {
    if (Test-Path $work) { Remove-Item -Recurse -Force $work }
}

if ($script:failures -eq 0) {
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $repo 'scripts\guard-due.ps1') `
        update -Guard split-plane -Repo $repo 2>&1 | ForEach-Object { "  $_" }
}

''
Write-TestVerdict -Label 'T4460 SPLIT-PLANE' -Pass $script:passes -Fail $script:failures
