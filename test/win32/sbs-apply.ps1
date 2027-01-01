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
#   7. T4704, another program reading one unpacked file (what a scanner does):
#      let go after 2 s, the update waits and lands; held past the limit, the
#      update fails with current.json untouched and the program named, and the
#      next try lands from the kept unpack without the ZIP being read again.
#      current.json held open is waited out too. An older version's abandoned
#      unpack is removed by the update that succeeds.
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

    "== 7: another program has an unpacked file open (T4704)"
    # The reader is its own process, so the name Windows gives for it is not
    # ours. It opens with every share flag, as a scanner does, the moment the
    # file appears, and lets go after HoldMs or when the stop file exists.
    $readerPs = Join-Path $work 'reader.ps1'
    [IO.File]::WriteAllText($readerPs, @'
param([string]$Target, [int]$HoldMs, [string]$Base)
$end = (Get-Date).AddSeconds(30)
$f = $null
while (-not $f -and (Get-Date) -lt $end) {
    try { $f = [IO.File]::Open($Target, 'Open', 'Read', 'ReadWrite,Delete') } catch { Start-Sleep -Milliseconds 2 }
}
if (-not $f) { exit 3 }
[IO.File]::WriteAllText("$Base.held", 'x')
$until = (Get-Date).AddMilliseconds($HoldMs)
while ((Get-Date) -lt $until -and -not (Test-Path "$Base.stop")) { Start-Sleep -Milliseconds 20 }
$f.Dispose()
'@)
    function Start-Reader([string]$File, [int]$HoldMs, [string]$Base) {
        $p = Start-Process powershell -WindowStyle Hidden -PassThru -ArgumentList ('-NoProfile -ExecutionPolicy Bypass -File "{0}" -Target "{1}" -HoldMs {2} -Base "{3}"' -f $readerPs, $File, $HoldMs, $Base)
        $null = $p.Handle
        return $p
    }
    function Wait-Held([string]$Base) {
        for ($t = 0; $t -lt 15000 -and -not (Test-Path "$Base.held"); $t += 50) { Start-Sleep -Milliseconds 50 }
        return (Test-Path "$Base.held")
    }
    $z7 = Join-Path $work 'Ghoztty-portable-1.0.7-x64.zip'
    New-Zip $z7 (New-PayloadEntries 'Ghoztty/')
    $app7 = Join-Path $root 'app-1.0.7'
    $ready7 = Join-Path $root 'app-1.0.7.partial\payload.ready'

    # Held past the limit. The payload is laid out by hand with its ready file
    # so the reader is certainly inside it before the apply starts.
    function New-KeptPayload([string]$Version, [string]$Zip) {
        $pd = Join-Path $root "app-$Version.partial\Ghoztty"
        New-Item -ItemType Directory -Force $pd | Out-Null
        foreach ($i in $images) { Copy-Item $cmdExe (Join-Path $pd $i) -Force }
        $zi = Get-Item $Zip
        $ns = ($zi.LastWriteTimeUtc.Ticks - 621355968000000000) * 100
        [IO.File]::WriteAllText((Join-Path $root "app-$Version.partial\payload.ready"), "$($zi.Length) $ns Ghoztty`n")
        return $pd
    }
    $before = Get-Current
    $pd = New-KeptPayload '1.0.7' $z7
    $base = Join-Path $work 'long'
    $rd = Start-Reader (Join-Path $pd 'ghoztty-agent.exe') 60000 $base
    Assert "the reader is inside the unpacked payload" (Wait-Held $base)
    $r = Invoke-Apply "$root|$z7|1.0.7" @{ GHOZTTY_SBS_WAIT_MS = '1000' }
    Assert "held past the limit: UpdateFilesHeld (code=$($r.Code))" (($r.Code -eq 1) -and ($r.Err -match 'SBS APPLY FAILED UpdateFilesHeld'))
    Assert "  the program is named, not us" (($r.Err -match "holder='[^']*PowerShell[^']*'"))
    Assert "  and logged with its pid and the file" (($r.Err -match "held by .*\(pid $($rd.Id)\)") -and ($r.Err -match 'first .*\\ghoztty-agent\.exe'))
    Assert "  current.json is byte-identical and no app-1.0.7 appeared" (((Get-Current) -eq $before) -and -not (Test-Path $app7))
    Assert "  the unpacked payload is kept for the next try" (Test-Path $ready7)
    [IO.File]::WriteAllText("$base.stop", 'x'); [void]$rd.WaitForExit(10000)
    # GHOZTTY_SBS_FAIL_AFTER=0 fails any unpack, so landing proves there was none.
    $r = Invoke-Apply "$root|$z7|1.0.7" @{ GHOZTTY_SBS_FAIL_AFTER = '0' }
    Assert "the next try lands without unpacking again (code=$($r.Code))" (($r.Code -eq 0) -and ($r.Err -match 'already unpacked') -and (Test-Complete '1.0.7'))
    Assert "  current.json names 1.0.7 and nothing is left over" (((Get-Current) -match '"version":"1\.0\.7"') -and (@(Get-Leftovers).Count -eq 0))

    # Let go after 2 s, with an older version's abandoned unpack beside it.
    $z8 = Join-Path $work 'Ghoztty-portable-1.0.8-x64.zip'
    New-Zip $z8 (New-PayloadEntries 'Ghoztty/')
    New-Item -ItemType Directory -Force (Join-Path $root 'app-1.0.6.partial\Ghoztty') | Out-Null
    $pd8 = New-KeptPayload '1.0.8' $z8
    $base = Join-Path $work 'short'
    $rd = Start-Reader (Join-Path $pd8 'ghoztty.exe') 2000 $base
    Assert "the second reader is inside the payload" (Wait-Held $base)
    $r = Invoke-Apply "$root|$z8|1.0.8"
    Assert "let go after 2 s: the update waits and lands (code=$($r.Code))" (($r.Code -eq 0) -and (Test-Complete '1.0.8'))
    Assert "  and it did have to wait" ($r.Err -match 'putting the new version in place: went through after \d+ms')
    Assert "  the abandoned unpack of 1.0.6 is gone" (@(Get-Leftovers).Count -eq 0)
    [void]$rd.WaitForExit(10000)

    # The stale payload of another ZIP is cleared, not trusted.
    $z9 = Join-Path $work 'Ghoztty-portable-1.0.9-x64.zip'
    New-Zip $z9 (New-PayloadEntries 'Ghoztty/')
    $pd9 = New-KeptPayload '1.0.9' $z8
    $r = Invoke-Apply "$root|$z9|1.0.9" @{ GHOZTTY_SBS_FAIL_AFTER = '0' }
    Assert "a payload kept from a different ZIP is unpacked again, not used" (($r.Code -eq 1) -and ($r.Err -match 'ForcedFailure'))

    $base = Join-Path $work 'cur'
    $rd = Start-Reader (Join-Path $root 'current.json') 1500 $base
    Assert "the third reader has current.json open" (Wait-Held $base)
    $r = Invoke-Apply "$root|$z9|1.0.9"
    Assert "current.json being read does not fail the update (code=$($r.Code))" (($r.Code -eq 0) -and ((Get-Current) -match '"version":"1\.0\.9"'))
    [void]$rd.WaitForExit(10000)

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
