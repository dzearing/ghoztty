<#
.SYNOPSIS
    T3075 acceptance - shipped code does not spawn a thread (or a thread pool)
    with std's default 16 MB stack.

.DESCRIPTION
    THE DEFECT: Zig 0.15.2's `std.Thread.spawn(.{}, ...)` hands the default
    16 MB `stack_size` to CreateThread as the stack's initial COMMIT, so every
    such thread charges 16 MB of private bytes for as long as it lives
    (T2985, `src\os\thread_stack.zig`). T2985 fixed the pane pools and the
    long-lived threads; about 40 short-lived app workers (update check and
    download, dials, probes, restore fan-out, roster, viewer servers, ...)
    still used `.{}`, so a burst of dials or a restore fan-out spiked private
    bytes by 16 MB per thread. T3075 moved them to `thread_stack.config` (same
    16 MB reserve, 64 KB commit) - and this is the rule that keeps a new `.{}`
    from arriving.

    Sections:

      A. The analyzer (`lib\ThreadStackAudit.ps1`) against fixtures, both
         directions: a `.{}` spawn (one-line and zig-fmt multi-line) and a
         Pool.init without `stack_size` are named; `thread_stack.config`,
         `poolOptions`, a spawn inside a top-level or nested `test` block (a
         `;` in the title included), and a site or file carrying a waiver
         WITH a reason are not; a bare waiver waives nothing.

      B. All of `src\` (minus the GTK frontend) is CLEAN.

      C. Scope: the sweep read the whole tree, the files T3075 fixed among
         them, and left the GTK frontend out.

      D. Teeth: a real fixed file copied into a scratch tree with its
         `thread_stack.config` put back to `.{}` is reported by the sweep.

    One ALL PASS / N FAILURE(S) line last, per the house convention.

.NOTES
    # persistence: launches no GUI - this reads source files, it does not build
    # or run anything.
#>
[CmdletBinding()]
param()

$ErrorActionPreference = 'Continue'
$Repo = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent

. (Join-Path $PSScriptRoot 'lib\TestScore.ps1')
. (Join-Path $PSScriptRoot 'lib\ThreadStackAudit.ps1')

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

$tmp = Join-Path $env:TEMP "ghoztty-t3075-$PID"
if (Test-Path $tmp) { Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue }
New-Item -ItemType Directory -Force $tmp | Out-Null

function Write-Fixture([string]$Path, [string]$Body) {
    [System.IO.File]::WriteAllText($Path, ($Body -replace "`r`n", "`n"), (New-Object System.Text.UTF8Encoding($false)))
}
function Get-FixtureFindings([string]$Body, [string]$Tag) {
    $f = Join-Path $tmp "$Tag.zig"
    Write-Fixture $f $Body
    return , @(Get-ThreadStackFindings -Path $f)
}

# --- A. the analyzer, both directions --------------------------------------
Write-Host 'A. analyzer fixtures'

$x = Get-FixtureFindings -Tag 'default' -Body @'
const std = @import("std");
pub fn go() void {
    const t = std.Thread.spawn(.{}, run, .{}) catch return;
    t.detach();
}
'@
AssertEq 'A1 a one-line .{} spawn is named' 1 $x.Count
if ($x.Count -eq 1) { AssertEq 'A1b as default-spawn on its line' 'default-spawn@3' "$($x[0].Kind)@$($x[0].Line)" }

$x = Get-FixtureFindings -Tag 'multiline' -Body @'
const std = @import("std");
pub fn go() !void {
    const t = try std.Thread.spawn(
        .{},
        run,
        .{},
    );
    t.join();
}
'@
AssertEq 'A2 a zig-fmt multi-line .{} spawn is named' 1 $x.Count

$x = Get-FixtureFindings -Tag 'config' -Body @'
const std = @import("std");
const thread_stack = @import("../../os/thread_stack.zig");
pub fn go() !void {
    const t = try std.Thread.spawn(thread_stack.config, run, .{});
    t.join();
    const u = try std.Thread.spawn(
        thread_stack.config,
        run,
        .{},
    );
    u.join();
}
'@
AssertEq 'A3 thread_stack.config spawns (one-line and multi-line) are clean' 0 $x.Count

$x = Get-FixtureFindings -Tag 'pool' -Body @'
const std = @import("std");
pub fn go(pool: *std.Thread.Pool) !void {
    try pool.init(.{ .allocator = std.heap.page_allocator, .n_jobs = 4 });
}
'@
AssertEq 'A4 a Pool.init without stack_size is named' 1 $x.Count
if ($x.Count -eq 1) { AssertEq 'A4b as default-pool' 'default-pool' $x[0].Kind }

$x = Get-FixtureFindings -Tag 'poolok' -Body @'
const std = @import("std");
pub fn go(pool: *std.Thread.Pool) !void {
    try pool.init(thread_stack.poolOptions(std.heap.page_allocator, 4));
    try pool.init(.{ .allocator = a, .n_jobs = 4, .stack_size = 65536 });
}
'@
AssertEq 'A5 poolOptions and an explicit stack_size are clean' 0 $x.Count

$x = Get-FixtureFindings -Tag 'tests' -Body @'
const std = @import("std");
test "routing: a title with a ; and a { in it" {
    const t = try std.Thread.spawn(.{}, run, .{});
    t.join();
}

const Harness = struct {
    test "nested inside a struct" {
        const t = try std.Thread.spawn(.{}, run, .{});
        t.join();
    }

    fn start() !void {
        _ = try std.Thread.spawn(.{}, run, .{});
    }
};

test {
    _ = try std.Thread.spawn(.{}, run, .{});
}
'@
AssertEq 'A6 test blocks (top-level, nested, `;` in title, bare `test {`) are exempt; the helper fn after a nested test is not' 1 $x.Count
if ($x.Count -eq 1) { AssertEq 'A6b the one finding is the helper fn' 14 $x[0].Line }

$x = Get-FixtureFindings -Tag 'waived' -Body @'
const std = @import("std");
pub fn go() void {
    // thread-stack-audit: a test double
    _ = std.Thread.spawn(.{}, run, .{}) catch return;
    // thread-stack-audit:
    _ = std.Thread.spawn(.{}, run, .{}) catch return;
}
'@
AssertEq 'A7 a waiver with a reason exempts its site, a bare one does not' 1 $x.Count
if ($x.Count -eq 1) { AssertEq 'A7b the bare-marker site is the one named' 6 $x[0].Line }

$x = Get-FixtureFindings -Tag 'filewaived' -Body @'
//! a smoke exe
const std = @import("std");
// thread-stack-audit-file: a smoke exe that never ships
pub fn go() void {
    _ = std.Thread.spawn(.{}, run, .{}) catch return;
}
'@
AssertEq 'A8 a file waiver with a reason exempts the file' 0 $x.Count

$x = Get-FixtureFindings -Tag 'filebare' -Body @'
const std = @import("std");
// thread-stack-audit-file:
pub fn go() void {
    _ = std.Thread.spawn(.{}, run, .{}) catch return;
}
'@
AssertEq 'A9 a bare file waiver exempts nothing' 1 $x.Count

# --- B. the tree is clean ---------------------------------------------------
Write-Host 'B. src sweep'
$src = Join-Path $Repo 'src'
$sweep = @(Get-ThreadStackSweep -SrcRoot $src)
foreach ($f in $sweep) {
    Write-Host ("    {0}:{1} {2}  {3}" -f ($f.Path.Substring($Repo.Length + 1)), $f.Line, $f.Kind, $f.Text)
}
AssertEq 'B1 no default-stack spawn or pool in shipped code under src' 0 $sweep.Count

# --- C. scope ---------------------------------------------------------------
Write-Host 'C. scope'
$scope = @(Get-ThreadStackScope -SrcRoot $src)
Assert "C1 the sweep read the whole tree ($($scope.Count) files)" ($scope.Count -gt 500)
$names = @{}
foreach ($s in $scope) { $names[$s.FullName.Substring($Repo.Length + 1)] = $true }
foreach ($must in @('src\apprt\win32\App.zig', 'src\apprt\win32\MachineConnectionPool.zig',
        'src\apprt\win32\ViewerPane.zig', 'src\font\WindowsFontIndex.zig', 'src\remote\connection.zig')) {
    Assert "C2 $must is in scope" ($names.ContainsKey($must))
}
$gtk = @($names.Keys | Where-Object { $_ -like 'src\apprt\gtk\*' })
AssertEq 'C3 the GTK frontend (pthreads, lazily committed) is out of scope' 0 $gtk.Count

# --- D. teeth: a fixed file reverted is caught -------------------------------
Write-Host 'D. teeth'
$fake = Join-Path $tmp 'src\apprt\win32'
New-Item -ItemType Directory -Force $fake | Out-Null
$real = [System.IO.File]::ReadAllText((Join-Path $Repo 'src\apprt\win32\MachineConnectionPool.zig'))
$planted = $real -replace 'std\.Thread\.spawn\(thread_stack\.config,', 'std.Thread.spawn(.{},'
Assert 'D0 the real file has a thread_stack.config spawn to revert' ($planted -ne $real)
Write-Fixture (Join-Path $fake 'MachineConnectionPool.zig') $planted
$t = @(Get-ThreadStackSweep -SrcRoot (Join-Path $tmp 'src'))
Assert "D1 the reverted dial-worker spawn is reported ($($t.Count))" ($t.Count -ge 1)
Write-Fixture (Join-Path $fake 'MachineConnectionPool.zig') $real
$t = @(Get-ThreadStackSweep -SrcRoot (Join-Path $tmp 'src'))
AssertEq 'D2 and the file as committed is not' 0 $t.Count

Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue

Complete-TestBody

# --- stamp (T783) -----------------------------------------------------------
if ($script:fail -eq 0) {
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $Repo 'scripts\guard-due.ps1') `
        update -Guard thread-stack -Repo $Repo 2>&1 |
        ForEach-Object { Write-Host "  $($_.ToString())" }
}

Write-Host ''
Write-TestVerdict -Pass $script:pass -Fail $script:fail -Label 'THREAD STACK AUDIT' -MinPass 20
