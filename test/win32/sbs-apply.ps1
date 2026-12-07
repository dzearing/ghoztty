# T4118 acceptance (T4088 step 2, core): the side-by-side update's install
# step. update_sbs.apply extracts a release ZIP into app-<v>.partial, checks
# the payload, renames it to app-<v>, and flips current.json atomically. The
# debug build exposes it as GHOZTTY_SBS_APPLY=<root>|<zip>|<version>, read by
# ghoztty.com before anything else starts.
#
# Covers, against a sandbox root under %TEMP% (never an install location):
#   1. A portable-shaped ZIP (single Ghoztty\ root, a deflated text file):
#      installed as app-<v>, the old folder untouched, current.json names the
#      new version and the old one as previous, no .partial or temp file left.
#      It also carries the side-by-side root's images (T4163: the launcher's
#      two links and the uninstaller), which arrive in app-<v> byte for byte.
#   2. The stable launcher (T4117) in that root now runs the new folder.
#   3. Re-applying the same version only re-flips and keeps previous.
#   4. An extract killed midway (GHOZTTY_SBS_FAIL_AFTER): current.json is
#      byte-identical, no app-<v> appears, the launcher still runs the old
#      version; a retry clears the leftover and installs.
#   5. A flat ZIP (no root folder) installs too.
#   6. Refusals that leave the old version current: a payload missing an image,
#      an entry that climbs out of the folder (zip-slip), a file that is not a
#      ZIP, a malformed spec (exit 2).
#
# No window is opened and no instance is started. Safe beside a live session.
#
#   powershell -NoProfile -File test\win32\sbs-apply.ps1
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
$LauncherCon = Join-Path $Bin 'ghoztty-launcher.com'
$LauncherGui = Join-Path $Bin 'ghoztty-launcher.exe'
$Uninstaller = Join-Path $Bin 'ghoztty-uninstall.exe'

. (Join-Path $PSScriptRoot 'lib\BuildMode.ps1')
Assert-GhozttyIsolatedBuild -Exe $Exe | Out-Null

foreach ($p in @($Com, $LauncherCon, $LauncherGui, $Uninstaller)) {
    if (-not (Test-Path $p)) {
        "SETUP FAIL: $p not found - build with zig build -Dapp-runtime=win32 -Doptimize=Debug"
        exit 1
    }
}

. (Join-Path $PSScriptRoot 'lib\Isolation.ps1')
[void](Set-GhozttyTestIsolation -Tag 't4118sbs')

Add-Type -AssemblyName System.IO.Compression
Add-Type -AssemblyName System.IO.Compression.FileSystem

$work = Join-Path $env:TEMP "ghoztty-sbs-apply-$PID"
$root = Join-Path $work 'root'
$cmdExe = Join-Path $env:SystemRoot 'System32\cmd.exe'
$images = @('ghoztty.exe', 'ghoztty.com', 'ghoztty-agent.exe')
$note = "side-by-side payload note`r`n" * 200   # compressible: exercises deflate

# A ZIP whose entries are given explicitly (name -> source file or string), so
# the shapes are exactly what each section needs, whatever .NET's defaults.
function New-Zip([string]$Path, [hashtable]$Entries) {
    if (Test-Path $Path) { Remove-Item $Path -Force }
    $fs = [IO.File]::Open($Path, 'CreateNew')
    $za = New-Object IO.Compression.ZipArchive($fs, [IO.Compression.ZipArchiveMode]::Create)
    try {
        foreach ($k in $Entries.Keys) {
            $e = $za.CreateEntry($k, [IO.Compression.CompressionLevel]::Optimal)
            $s = $e.Open()
            try {
                $v = $Entries[$k]
                $bytes = if ($v -is [IO.FileInfo]) { [IO.File]::ReadAllBytes($v.FullName) } else { [Text.Encoding]::UTF8.GetBytes([string]$v) }
                $s.Write($bytes, 0, $bytes.Length)
            } finally { $s.Dispose() }
        }
    } finally { $za.Dispose(); $fs.Dispose() }
}

function New-PayloadEntries([string]$Prefix, [string[]]$Skip = @()) {
    $h = @{}
    foreach ($i in $images) { if ($Skip -notcontains $i) { $h["$Prefix$i"] = (Get-Item $cmdExe) } }
    $h["${Prefix}share/note.txt"] = $note
    return $h
}

# No arguments: main reads the applier variables only when there is no
# +action (a pane started while the app sets one on itself must stay a pane).
function Invoke-Apply([string]$Spec, [hashtable]$ExtraEnv = @{}, [int]$TimeoutMs = 60000) {
    $psi = New-Object Diagnostics.ProcessStartInfo
    $psi.FileName = $Com
    $psi.Arguments = ''
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.CreateNoWindow = $true
    $psi.EnvironmentVariables['GHOZTTY_SBS_APPLY'] = $Spec
    foreach ($k in $ExtraEnv.Keys) { $psi.EnvironmentVariables[$k] = $ExtraEnv[$k] }
    $p = [Diagnostics.Process]::Start($psi)
    $out = $p.StandardOutput.ReadToEndAsync()
    $err = $p.StandardError.ReadToEndAsync()
    if (-not $p.WaitForExit($TimeoutMs)) {
        try { $p.Kill() } catch {}
        return [pscustomobject]@{ Out = ''; Err = 'TIMEOUT'; Code = -1 }
    }
    $p.WaitForExit()
    return [pscustomobject]@{ Out = $out.Result; Err = $err.Result; Code = $p.ExitCode }
}

function Get-Current { $f = Join-Path $root 'current.json'; if (Test-Path $f) { [IO.File]::ReadAllText($f) } else { '<none>' } }

# Which app-<v> the stable launcher runs: the fake app is cmd.exe, so its
# command line names the folder.
function Get-RanVersion {
    $psi = New-Object Diagnostics.ProcessStartInfo
    $psi.FileName = Join-Path $root 'ghoztty.com'
    $psi.Arguments = '/c echo %CMDCMDLINE%'
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $psi.CreateNoWindow = $true
    $p = [Diagnostics.Process]::Start($psi)
    $o = $p.StandardOutput.ReadToEnd(); $p.WaitForExit()
    if ($o -match '\\app-([^\\]+)\\ghoztty\.com"') { return $Matches[1] }
    return "none($o)"
}

function Test-Complete([string]$Version) {
    foreach ($i in $images) {
        $f = Join-Path $root "app-$Version\$i"
        if (-not (Test-Path $f) -or (Get-Item $f).Length -le 0) { return $false }
    }
    return $true
}

function Get-Leftovers { @(Get-ChildItem $root -Force | Where-Object { $_.Name -like '*.partial' -or $_.Name -like 'current.json.tmp*' } | ForEach-Object { $_.Name }) }

try {
    New-Item -ItemType Directory -Force $root | Out-Null

    # Probe first: a build without the entry would treat the bare call as a
    # normal start and open a window, so a malformed spec must answer exit 2
    # quickly before anything else is attempted.
    $probe = Invoke-Apply 'x' -TimeoutMs 10000
    if (-not (($probe.Code -eq 2) -and ($probe.Err -match 'SBS APPLY MALFORMED'))) {
        "SETUP FAIL: $Com does not answer GHOZTTY_SBS_APPLY (code=$($probe.Code) err=$($probe.Err.Trim())) - rebuild Debug"
        throw 'no sbs apply entry'
    }

    # The running version: a fake 1.0.0, current, with the launcher in front.
    New-Item -ItemType Directory -Force (Join-Path $root 'app-1.0.0') | Out-Null
    foreach ($i in $images) { Copy-Item $cmdExe (Join-Path $root "app-1.0.0\$i") -Force }
    [IO.File]::WriteAllText((Join-Path $root 'current.json'), '{"version":"1.0.0"}')
    Copy-Item $LauncherCon (Join-Path $root 'ghoztty.com') -Force
    $oldStamp = (Get-Item (Join-Path $root 'app-1.0.0\ghoztty.exe')).LastWriteTimeUtc
    Assert "setup: the launcher runs 1.0.0" ((Get-RanVersion) -eq '1.0.0')

    "== 1: a portable-shaped ZIP installs beside the running version"
    $z1 = Join-Path $work 'Ghoztty-portable-1.0.1-x64.zip'
    # Since T4163 the release ZIP also carries the side-by-side root's own
    # images (the launcher's two links and the uninstaller, update_sbs.
    # payload_*), so this ZIP does too: the real built ones, which apply must
    # carry into app-<v> byte for byte for a migration to copy out of.
    $sbsImages = @{ 'ghoztty-launcher.exe' = $LauncherGui; 'ghoztty-launcher.com' = $LauncherCon; 'ghoztty-uninstall.exe' = $Uninstaller }
    $e1 = New-PayloadEntries 'Ghoztty/'
    foreach ($k in $sbsImages.Keys) { $e1["Ghoztty/$k"] = (Get-Item $sbsImages[$k]) }
    New-Zip $z1 $e1
    $r = Invoke-Apply "$root|$z1|1.0.1"
    Assert "exit 0 and SBS APPLY OK installed (code=$($r.Code) err=$($r.Err.Trim()))" (($r.Code -eq 0) -and ($r.Err -match 'SBS APPLY OK installed 1\.0\.1'))
    Assert "app-1.0.1 holds all three images" (Test-Complete '1.0.1')
    foreach ($k in $sbsImages.Keys) {
        $got = Join-Path $root "app-1.0.1\$k"
        Assert "T4163: app-1.0.1\$k arrives byte for byte" ((Test-Path $got) -and
            ((Get-FileHash $got).Hash -eq (Get-FileHash $sbsImages[$k]).Hash))
    }
    $noteOut = Join-Path $root 'app-1.0.1\share\note.txt'
    Assert "the deflated file round-trips byte for byte" ((Test-Path $noteOut) -and ([IO.File]::ReadAllText($noteOut) -eq $note))
    Assert "current.json names 1.0.1 and previous 1.0.0" ((Get-Current) -eq "{`"version`":`"1.0.1`",`"previous`":`"1.0.0`"}`n")
    Assert "no .partial folder or current.json temp file is left" (@(Get-Leftovers).Count -eq 0)
    Assert "the running version's folder is untouched" ((Test-Complete '1.0.0') -and ((Get-Item (Join-Path $root 'app-1.0.0\ghoztty.exe')).LastWriteTimeUtc -eq $oldStamp))

    "== 2: the stable launcher follows the flip"
    Assert "the launcher now runs 1.0.1" ((Get-RanVersion) -eq '1.0.1')

    "== 3: re-applying the same version only re-flips"
    $r = Invoke-Apply "$root|$z1|1.0.1"
    Assert "exit 0 and SBS APPLY OK reflipped" (($r.Code -eq 0) -and ($r.Err -match 'SBS APPLY OK reflipped 1\.0\.1'))
    Assert "previous is kept on a re-apply" ((Get-Current) -eq "{`"version`":`"1.0.1`",`"previous`":`"1.0.0`"}`n")

    "== 4: an extract killed midway leaves the old version current"
    $z2 = Join-Path $work 'Ghoztty-portable-1.0.2-x64.zip'
    New-Zip $z2 (New-PayloadEntries 'Ghoztty/')
    $before = Get-Current
    $r = Invoke-Apply "$root|$z2|1.0.2" @{ GHOZTTY_SBS_FAIL_AFTER = '2' }
    Assert "exit 1 and SBS APPLY FAILED ForcedFailure (code=$($r.Code))" (($r.Code -eq 1) -and ($r.Err -match 'SBS APPLY FAILED ForcedFailure'))
    Assert "current.json is byte-identical" ((Get-Current) -eq $before)
    Assert "no app-1.0.2 folder appeared" (-not (Test-Path (Join-Path $root 'app-1.0.2')))
    Assert "the half-written extract sits under the invisible .partial name" (Test-Path (Join-Path $root 'app-1.0.2.partial'))
    Assert "the launcher still runs 1.0.1" ((Get-RanVersion) -eq '1.0.1')
    $r = Invoke-Apply "$root|$z2|1.0.2"
    Assert "a retry installs 1.0.2 (code=$($r.Code))" (($r.Code -eq 0) -and (Test-Complete '1.0.2'))
    Assert "and clears the leftover .partial" (@(Get-Leftovers).Count -eq 0)
    Assert "the launcher runs 1.0.2" ((Get-RanVersion) -eq '1.0.2')

    "== 5: a flat ZIP (no root folder) installs too"
    $z3 = Join-Path $work 'flat-1.0.3.zip'
    New-Zip $z3 (New-PayloadEntries '')
    $r = Invoke-Apply "$root|$z3|1.0.3"
    Assert "exit 0 and app-1.0.3 is complete (code=$($r.Code))" (($r.Code -eq 0) -and (Test-Complete '1.0.3'))
    Assert "current.json names 1.0.3, previous 1.0.2" ((Get-Current) -eq "{`"version`":`"1.0.3`",`"previous`":`"1.0.2`"}`n")

    "== 6: refusals leave the old version current"
    $before = Get-Current
    $z4 = Join-Path $work 'noagent-1.0.4.zip'
    New-Zip $z4 (New-PayloadEntries 'Ghoztty/' -Skip 'ghoztty-agent.exe')
    $r = Invoke-Apply "$root|$z4|1.0.4"
    Assert "a payload missing ghoztty-agent.exe is refused (IncompletePayload)" (($r.Code -eq 1) -and ($r.Err -match 'IncompletePayload'))
    Assert "  and no app-1.0.4 appears, current.json unchanged" ((-not (Test-Path (Join-Path $root 'app-1.0.4'))) -and ((Get-Current) -eq $before))

    $z5 = Join-Path $work 'slip-1.0.5.zip'
    $slip = New-PayloadEntries 'Ghoztty/'
    $slip['../../escaped.txt'] = 'out of bounds'
    New-Zip $z5 $slip
    $r = Invoke-Apply "$root|$z5|1.0.5"
    Assert "an entry climbing out of the folder is refused (code=$($r.Code))" ($r.Code -eq 1)
    Assert "  nothing was written outside the extraction folder" (-not (Test-Path (Join-Path $work 'escaped.txt')) -and -not (Test-Path (Join-Path $root 'escaped.txt')))
    Assert "  and current.json is unchanged" ((Get-Current) -eq $before)

    $z6 = Join-Path $work 'notazip-1.0.6.zip'
    [IO.File]::WriteAllText($z6, '<html>404 Not Found</html>')
    $r = Invoke-Apply "$root|$z6|1.0.6"
    Assert "a file that is not a ZIP is refused (code=$($r.Code))" (($r.Code -eq 1) -and ((Get-Current) -eq $before) -and -not (Test-Path (Join-Path $root 'app-1.0.6')))

    $r = Invoke-Apply "$root|$z1|..\evil"
    Assert "a malformed spec exits 2 and touches nothing" (($r.Code -eq 2) -and ($r.Err -match 'SBS APPLY MALFORMED') -and ((Get-Current) -eq $before))
    Assert "the launcher still runs 1.0.3 after every refusal" ((Get-RanVersion) -eq '1.0.3')

    Complete-TestBody
} catch {
    "  ABORT: $_"
    $script:failures++
} finally {
    Remove-Item -Recurse -Force $work -ErrorAction SilentlyContinue
    Remove-Item Env:\GHOZTTY_PIPE_SUFFIX -ErrorAction SilentlyContinue
}

""
if ($script:failures -eq 0) {
    $gdRepo = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $gdRepo 'scripts\guard-due.ps1') `
        update -Guard sbs-apply -Repo $gdRepo 2>&1 | ForEach-Object { "  $_" }
}
Write-TestVerdict -Label 'T4118 ACCEPTANCE' -Pass $script:passes -Fail $script:failures
