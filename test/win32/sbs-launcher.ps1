# T4117 acceptance (T4088 step 1): the side-by-side install's stable launcher.
#
# The launcher is installed at <root>\ghoztty.exe, ghoztty.com and
# ghoztty-agent.exe and runs <root>\app-<v>\<its own name>, where <v> is what
# <root>\current.json names, or the newest app-* folder holding that name
# when current.json is missing, garbled or stale. An update will write a new
# app-<v> folder and flip current.json; nothing a shortcut, the URL handler,
# the Run entry or PATH points at ever changes.
#
# Covers, against a sandbox root under %TEMP% (never an install location):
#   1. The two launcher images exist and their PE subsystems are right for
#      the build mode (the .com is always console).
#   2. Folder choice: current.json wins (including the rollback shape, an
#      OLDER folder); a BOM-prefixed current.json still reads; a missing,
#      garbled, or path-traversing current.json, or one naming a folder that
#      is gone or half-extracted, falls back to the newest RUNNABLE folder,
#      ordered numerically (1.0.10 above 1.0.9).
#   3. The command line arrives byte for byte: the fake app is a cmd.exe copy
#      that echoes %CMDCMDLINE%, so its output IS the command line the child
#      received - target path and tail.
#   4. The exit code is the child's, under both product names (.com and the
#      GUI-named .exe), and stdout/stderr redirection reaches the child.
#   5. No runnable version: a distinct exit code (0x4C41) and a message on
#      stderr that names the root, instead of a silent nothing.
#   6. The real thing: ghoztty.com +version through the launcher prints what
#      the build prints directly, exit 0.
#
# No window is opened and no instance is started; +version answers without a
# server. Safe to run beside a live session.
#
#   powershell -NoProfile -File test\win32\sbs-launcher.ps1
param(
    [string]$Bin = 'D:\git\ghoztty\zig-out\bin'
)

$ErrorActionPreference = 'Continue'
$script:failures = 0
$script:passes = 0
function Assert($name, $cond) {
    if ($cond) { "  PASS $name"; $script:passes++ } else { "  FAIL $name"; $script:failures++ }
}
. (Join-Path $PSScriptRoot 'lib\TestScore.ps1')

$Exe = Join-Path $Bin 'ghoztty.exe'
$Com = Join-Path $Bin 'ghoztty.com'
$LauncherGui = Join-Path $Bin 'ghoztty-launcher.exe'
$LauncherCon = Join-Path $Bin 'ghoztty-launcher.com'

. (Join-Path $PSScriptRoot 'lib\BuildMode.ps1')
Assert-GhozttyIsolatedBuild -Exe $Exe | Out-Null

foreach ($p in @($LauncherGui, $LauncherCon, $Com)) {
    if (-not (Test-Path $p)) {
        "SETUP FAIL: $p not found - build with zig build -Dapp-runtime=win32 -Doptimize=Debug"
        exit 1
    }
}

# +version answers without a server, but claim a private per-PID endpoint
# anyway so no instance (the user's or a test's) could ever answer.
. (Join-Path $PSScriptRoot 'lib\Isolation.ps1')
[void](Set-GhozttyTestIsolation -Tag 't4117sbs')

$root = Join-Path $env:TEMP "ghoztty-sbs-launcher-$PID"
$cmdExe = Join-Path $env:SystemRoot 'System32\cmd.exe'
$launchFailed = 0x4C41

function Get-PeSubsystem($path) {
    $b = [IO.File]::ReadAllBytes($path)
    $lfanew = [BitConverter]::ToUInt32($b, 0x3C)
    return [BitConverter]::ToUInt16($b, $lfanew + 4 + 20 + 68)
}

# Run with an EXACT command-line tail (ProcessStartInfo.Arguments is used
# verbatim), capturing both streams and the exit code.
function Invoke-Exact([string]$File, [string]$Arguments) {
    $psi = New-Object Diagnostics.ProcessStartInfo
    $psi.FileName = $File
    $psi.Arguments = $Arguments
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.CreateNoWindow = $true
    $p = [Diagnostics.Process]::Start($psi)
    $out = $p.StandardOutput.ReadToEndAsync()
    $err = $p.StandardError.ReadToEndAsync()
    if (-not $p.WaitForExit(30000)) {
        try { $p.Kill() } catch {}
        return [pscustomobject]@{ Out = ''; Err = 'TIMEOUT'; Code = -1 }
    }
    $p.WaitForExit()
    return [pscustomobject]@{ Out = $out.Result.TrimEnd("`r", "`n"); Err = $err.Result.TrimEnd("`r", "`n"); Code = $p.ExitCode }
}

function Set-Current([string]$Text, [switch]$Bom) {
    $path = Join-Path $root 'current.json'
    if ($null -eq $Text) { Remove-Item $path -Force -ErrorAction SilentlyContinue; return }
    [IO.File]::WriteAllText($path, $Text, (New-Object Text.UTF8Encoding ([bool]$Bom)))
}

function New-FakeApp([string]$Version, [string]$Name = 'ghoztty.com') {
    $d = Join-Path $root "app-$Version"
    New-Item -ItemType Directory -Force $d | Out-Null
    Copy-Item $cmdExe (Join-Path $d $Name) -Force
}

# Which folder ran, read from the child's own command line.
function Get-RanVersion([string]$Launcher) {
    $r = Invoke-Exact $Launcher '/c echo %CMDCMDLINE%'
    if ($r.Out -match '\\app-([^\\]+)\\[^\\"]+"') { return $Matches[1] }
    return "none(code=$($r.Code) out=$($r.Out) err=$($r.Err))"
}

try {
    New-Item -ItemType Directory -Force $root | Out-Null
    $l = Join-Path $root 'ghoztty.com'
    Copy-Item $LauncherCon $l -Force

    "== 1: the launcher images"
    Assert "ghoztty-launcher.com is a console image (3)" ((Get-PeSubsystem $LauncherCon) -eq 3)
    $mode = Get-GhozttyBuildMode -Exe $Exe
    $want = if ($mode -eq 'Debug') { 3 } else { 2 }
    Assert "ghoztty-launcher.exe subsystem matches a $mode build ($want)" ((Get-PeSubsystem $LauncherGui) -eq $want)

    "== 2: which folder runs"
    New-FakeApp '1.0.9'
    New-FakeApp '1.0.10'
    # An interrupted extract: newest folder, no exe in it.
    New-Item -ItemType Directory -Force (Join-Path $root 'app-2.0.0') | Out-Null
    # Not version folders at all; never candidates.
    New-Item -ItemType Directory -Force (Join-Path $root 'app-latest') | Out-Null
    Copy-Item $cmdExe (Join-Path $root 'app-latest\ghoztty.com') -Force
    New-Item -ItemType Directory -Force (Join-Path $root 'holder') | Out-Null

    Set-Current $null
    Assert "no current.json: the newest runnable folder, numerically (1.0.10)" ((Get-RanVersion $l) -eq '1.0.10')
    Set-Current '{"version":"1.0.9"}'
    Assert "current.json names an older folder: rollback runs it (1.0.9)" ((Get-RanVersion $l) -eq '1.0.9')
    Set-Current '{"version":"1.0.9"}' -Bom
    Assert "a BOM-prefixed current.json still reads (1.0.9)" ((Get-RanVersion $l) -eq '1.0.9')
    Set-Current '{"version":"1.0.9", "previous":"1.0.8"}'
    Assert "unknown fields are ignored (1.0.9)" ((Get-RanVersion $l) -eq '1.0.9')
    Set-Current '{"version":"2.0.0"}'
    Assert "current.json names a half-extracted folder: fall back (1.0.10)" ((Get-RanVersion $l) -eq '1.0.10')
    Set-Current '{"version":"9.9.9"}'
    Assert "current.json names a folder that is gone: fall back (1.0.10)" ((Get-RanVersion $l) -eq '1.0.10')
    Set-Current '{"version":"1.0'
    Assert "truncated current.json: fall back (1.0.10)" ((Get-RanVersion $l) -eq '1.0.10')
    Set-Current '{"version":"..\\app-1.0.9"}'
    Assert "a path in current.json is refused, not followed (1.0.10)" ((Get-RanVersion $l) -eq '1.0.10')
    Set-Current '{"version":"latest"}'
    Assert "a non-version name is refused (1.0.10)" ((Get-RanVersion $l) -eq '1.0.10')

    "== 3: the command line arrives byte for byte"
    Set-Current '{"version":"1.0.10"}'
    $tail = '/c echo %CMDCMDLINE%  "a b"  \"q\"  c\\ tail'
    $r = Invoke-Exact $l $tail
    $target = Join-Path $root 'app-1.0.10\ghoztty.com'
    $expect = '"' + $target + '" /c echo %CMDCMDLINE%  "a b"  \"q\"  c\\ tail'
    Assert "the child's command line is the target plus the tail, verbatim" ($r.Out.StartsWith($expect))
    if (-not $r.Out.StartsWith($expect)) { "    want: $expect"; "    got:  $($r.Out)" }

    "== 4: exit codes and streams"
    $r = Invoke-Exact $l '/c exit 7'
    Assert "the child's exit code comes back (7)" ($r.Code -eq 7)
    $r = Invoke-Exact $l '/c exit 0'
    Assert "and a zero stays zero" ($r.Code -eq 0)
    # Parenthesised so cmd's echo carries no trailing space before the
    # redirect.
    $r = Invoke-Exact $l '/c (echo to-stderr)1>&2'
    Assert "the child's stderr reaches the caller" ($r.Err -eq 'to-stderr')
    # The GUI image under the product exe name runs app-<v>\ghoztty.exe: the
    # name it was STARTED as picks the target, so one image serves every name.
    $lg = Join-Path $root 'ghoztty.exe'
    Copy-Item $LauncherGui $lg -Force
    New-FakeApp '1.0.10' 'ghoztty.exe'
    $r = Invoke-Exact $lg '/c echo %CMDCMDLINE% & exit 5'
    Assert "ghoztty.exe runs app-1.0.10\ghoztty.exe" ($r.Out -like ('"' + (Join-Path $root 'app-1.0.10\ghoztty.exe') + '"*'))
    Assert "and returns its exit code (5)" ($r.Code -eq 5)

    "== 5: nothing runnable is said out loud"
    $empty = Join-Path $root 'empty'
    New-Item -ItemType Directory -Force $empty | Out-Null
    $le = Join-Path $empty 'ghoztty.com'
    Copy-Item $LauncherCon $le -Force
    $r = Invoke-Exact $le '+version'
    Assert "exit code is the launcher's own (0x4C41), got $($r.Code)" ($r.Code -eq $launchFailed)
    Assert "stderr says no installed version was found" ($r.Err -match 'no installed version was found')
    Assert "and names the root it looked in" ($r.Err.Contains($empty))

    "== 6: the real CLI through the launcher"
    $real = Join-Path $root 'app-1.1.0'
    New-Item -ItemType Directory -Force $real | Out-Null
    Copy-Item $Com (Join-Path $real 'ghoztty.com') -Force
    Set-Current '{"version":"1.1.0"}'
    $via = Invoke-Exact $l '+version'
    $direct = Invoke-Exact $Com '+version'
    Assert "+version exits 0 through the launcher" ($via.Code -eq 0)
    Assert "+version prints what the build prints directly" (($via.Out.Length -gt 0) -and ($via.Out -eq $direct.Out))

    Complete-TestBody
} finally {
    Remove-Item -Recurse -Force $root -ErrorAction SilentlyContinue
    Remove-Item Env:\GHOZTTY_PIPE_SUFFIX -ErrorAction SilentlyContinue
}

""
if ($script:failures -eq 0) {
    $gdRepo = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $gdRepo 'scripts\guard-due.ps1') `
        update -Guard sbs-launcher -Repo $gdRepo 2>&1 | ForEach-Object { "  $_" }
}
Write-TestVerdict -Label 'T4117 ACCEPTANCE' -Pass $script:passes -Fail $script:failures
