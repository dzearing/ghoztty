# T3403 acceptance (D110 o1): a portable (unzipped) Ghoztty updates its own
# folder in place, the way the Mac app updates its bundle wherever it lives.
#
# The defect it closes: since T3393 a portable copy offered an update refused
# "Install and Restart" and sent the user to the releases page. Now the copy
# picks the release's portable ZIP, checks its published digest, and converts
# its own folder to the side-by-side layout: app-<v>\ beside the old files,
# current.json, the launcher at <folder>\ghoztty.exe, the old files moved
# aside, nothing registered. It then relaunches through that launcher. A
# failure puts the folder back exactly as it was. The pure rules (mode, which
# files move, which folders are swept) are unit-tested in
# src\apprt\win32\portable_migrate.zig and update_sbs.zig.
#
# Every launch runs out of a sandbox folder under %TEMP% (never an install
# location), on the background test desktop, against a canned file:// feed.
# msiexec is never run.
#
# Sections:
#   A  idle, nobody clicking: ZIP chosen, digest checked, the folder converted,
#      the app quits and the folder's own ghoztty.exe (now the launcher)
#      reopens it out of app-9.9.9; a file the release does not ship stays
#   B  the next start sweeps what the conversion left: the moved-aside files
#      and the old share\ folder
#   C  a release with no launcher images (pre-T4163) is refused and the
#      portable folder is left byte for byte as it was
#   D  a root file held open mid-conversion: everything is put back
#      (the debug entry, so the hold is deterministic)
#   E  GHOZTTY_UPDATE_MODE=msi on a portable copy takes the MSI
#   F  NEGATIVE CONTROL: build output (zig-out itself) still takes the MSI
#
#   powershell -NoProfile -File test\win32\portable-update.ps1
param([string]$ExePath)

. (Join-Path $PSScriptRoot 'lib\CleanSlate.ps1')
$env:GHOZTTY_NO_STARTUP_ESCAPE = '1'
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'lib\Isolation.ps1')
. (Join-Path $PSScriptRoot 'lib\TestDesktop.ps1')
. (Join-Path $PSScriptRoot 'lib\TestScore.ps1')
. (Join-Path $PSScriptRoot 'lib\HarnessLeak.ps1')
[void](Set-GhozttyTestIsolation -Tag 't3403' -ReleaseSandbox)
$repo = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
$exe = Join-Path $repo 'zig-out\bin\ghoztty.exe'
if ($ExePath) { $exe = $ExePath }
$bin = Split-Path $exe -Parent
$com = Join-Path $bin 'ghoztty.com'
$agent = Join-Path $bin 'ghoztty-agent.exe'
$launcherGui = Join-Path $bin 'ghoztty-launcher.exe'
$launcherCon = Join-Path $bin 'ghoztty-launcher.com'
$uninstaller = Join-Path $bin 'ghoztty-uninstall.exe'
foreach ($p in @($exe, $com, $agent, $launcherGui, $launcherCon, $uninstaller)) {
    if (-not (Test-Path $p)) { Write-Host "SETUP FAIL: $p missing (zig build -Dapp-runtime=win32 -Doptimize=Debug first)"; exit 1 }
}
Assert-GhozttyIsolatedBuild -Exe $exe | Out-Null

Add-Type -AssemblyName System.IO.Compression
Add-Type -AssemblyName System.IO.Compression.FileSystem

$td = New-TestDesktop

$script:pass = 0
$script:fail = 0
function Assert([bool]$cond, [string]$label) {
    if ($cond) { $script:pass++; Write-Host "PASS  $label" }
    else { $script:fail++; Write-Host "FAIL  $label" -ForegroundColor Red }
}

# ---------------------------------------------------------------- fixtures
$work = Join-Path $env:TEMP "ghoztty-t3403-$PID"
Remove-Item -Recurse -Force $work -ErrorAction SilentlyContinue
New-Item -ItemType Directory -Force $work | Out-Null
$port = Join-Path $work 'Ghoztty'
$newDir = Join-Path $port 'app-9.9.9'
$currentFile = Join-Path $port 'current.json'
$legacyFile = Join-Path $port 'portable-legacy.txt'
$noteFile = Join-Path $port 'my-notes.txt'
$noteText = 'the user left this here'
# Anything left running out of the sandbox is reaped when this shell exits.
Register-HarnessGhozttyRoot -Root $work | Out-Null
$savedScheme = $env:GHOZTTY_URL_SCHEME
if (-not $env:GHOZTTY_URL_SCHEME) { $env:GHOZTTY_URL_SCHEME = 'off' }

$staging = Join-Path $env:LOCALAPPDATA 'ghoztty\updates-debug'
$attemptFile = Join-Path $env:LOCALAPPDATA 'ghoztty\update-auto-apply-debug.txt'
$offerFile = Join-Path $env:LOCALAPPDATA 'ghoztty\update-offer-debug.txt'
$relaunchMarker = Join-Path $env:LOCALAPPDATA 'ghoztty\update-relaunch-debug.marker'
$stagedZip = Join-Path $staging 'Ghoztty-portable-9.9.9-x64.zip'
$stagedMsi = Join-Path $staging 'Ghoztty-9.9.9-x64.msi'

# The flat portable copy, the shape the portable ZIP unpacks to.
$shareFile = Join-Path $work 'share-marker.txt'
[IO.File]::WriteAllText($shareFile, 'resources')
# Each section gets a fresh folder: a PTY holder a kept session started out of
# an earlier one's holder\ can outlive the reap for a while.
$script:portN = 0
function New-Portable {
    [void](Stop-HarnessGhoztty -Root $work)
    $script:portN++
    $script:port = Join-Path $work "p$($script:portN)\Ghoztty"
    $script:newDir = Join-Path $script:port 'app-9.9.9'
    $script:currentFile = Join-Path $script:port 'current.json'
    $script:legacyFile = Join-Path $script:port 'portable-legacy.txt'
    $script:noteFile = Join-Path $script:port 'my-notes.txt'
    New-Item -ItemType Directory -Force (Join-Path $port 'share') | Out-Null
    Copy-Item $exe (Join-Path $port 'ghoztty.exe') -Force
    Copy-Item $com (Join-Path $port 'ghoztty.com') -Force
    Copy-Item $agent (Join-Path $port 'ghoztty-agent.exe') -Force
    Copy-Item $shareFile (Join-Path $port 'share\marker.txt') -Force
    [IO.File]::WriteAllText($noteFile, $noteText)
}
function Get-Tree {
    if (-not (Test-Path $port)) { return '' }
    return ((Get-ChildItem -Recurse -Force $port | ForEach-Object {
        $rel = $_.FullName.Substring($port.Length)
        if ($_.PSIsContainer) { "$rel\" } else { "$rel $($_.Length) $((Get-FileHash -Algorithm SHA256 -LiteralPath $_.FullName).Hash)" }
    }) | Sort-Object) -join "`n"
}

$assetDir = Join-Path $work 'download\win-v9.9.9'
New-Item -ItemType Directory -Force $assetDir | Out-Null
function New-Zip([string]$Path, [hashtable]$Entries) {
    if (Test-Path $Path) { Remove-Item $Path -Force }
    $fs = [IO.File]::Open($Path, 'CreateNew')
    $za = New-Object IO.Compression.ZipArchive($fs, [IO.Compression.ZipArchiveMode]::Create)
    try {
        foreach ($k in $Entries.Keys) {
            $e = $za.CreateEntry($k, [IO.Compression.CompressionLevel]::Fastest)
            $s = $e.Open()
            try {
                $src = [IO.File]::OpenRead($Entries[$k])
                try { $src.CopyTo($s) } finally { $src.Dispose() }
            } finally { $s.Dispose() }
        }
    } finally { $za.Dispose(); $fs.Dispose() }
}
function Get-Digest([string]$Path) {
    return 'sha256:' + (Get-FileHash -Algorithm SHA256 -LiteralPath $Path).Hash.ToLowerInvariant()
}
function ConvertTo-FileUrl([string]$Path) { return 'file:///' + ($Path -replace '\\', '/') }

# The real build as the new version, with the root images (T4163) and a
# share\ folder, so the relaunch is a real app.
$zipGood = Join-Path $assetDir 'Ghoztty-portable-9.9.9-x64.zip'
New-Zip $zipGood @{
    'Ghoztty/ghoztty.exe' = $exe; 'Ghoztty/ghoztty.com' = $com; 'Ghoztty/ghoztty-agent.exe' = $agent
    'Ghoztty/ghoztty-launcher.exe' = $launcherGui; 'Ghoztty/ghoztty-launcher.com' = $launcherCon
    'Ghoztty/ghoztty-uninstall.exe' = $uninstaller; 'Ghoztty/share/marker.txt' = $shareFile
}
# A release from before T4163: the app, but no launcher to put at the root.
$oldDir = Join-Path $work 'old\download\win-v9.9.9'
New-Item -ItemType Directory -Force $oldDir | Out-Null
$zipOld = Join-Path $oldDir 'Ghoztty-portable-9.9.9-x64.zip'
New-Zip $zipOld @{ 'Ghoztty/ghoztty.exe' = $exe; 'Ghoztty/ghoztty.com' = $com; 'Ghoztty/ghoztty-agent.exe' = $agent }
# An MSI beside it in the same release, to prove which one was taken.
$msiPath = Join-Path $assetDir 'Ghoztty-9.9.9-x64.msi'
$mbytes = New-Object byte[] 8192
[Array]::Copy([byte[]](0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1), $mbytes, 8)
[IO.File]::WriteAllBytes($msiPath, $mbytes)

function New-Feed([string]$Name, [string]$Zip) {
    $json = '[{"tag_name":"win-v9.9.9","assets":[' +
        '{"name":"Ghoztty-9.9.9-x64.msi","browser_download_url":"' + (ConvertTo-FileUrl $msiPath) + '","digest":"' + (Get-Digest $msiPath) + '"},' +
        '{"name":"Ghoztty-portable-9.9.9-x64.zip","browser_download_url":"' + (ConvertTo-FileUrl $Zip) + '","digest":"' + (Get-Digest $Zip) + '"}]}]'
    $p = Join-Path $work "$Name.json"
    [IO.File]::WriteAllText($p, $json)
    return (ConvertTo-FileUrl $p)
}
$feedGood = New-Feed 'feed-good' $zipGood
$feedOld = New-Feed 'feed-old' $zipOld

function Reset-Update {
    [void](Stop-HarnessGhoztty -Root $work)
    foreach ($f in @($attemptFile, $offerFile, $relaunchMarker, (Join-Path $env:LOCALAPPDATA 'ghoztty\update_check_at'))) {
        Remove-Item $f -Force -ErrorAction SilentlyContinue
    }
    if (Test-Path $staging) { Remove-Item -Recurse -Force $staging -ErrorAction SilentlyContinue }
}

function Get-RunningFrom([string]$Dir) {
    $like = (Join-Path $Dir '*').ToLowerInvariant()
    return @(Get-CimInstance Win32_Process -Filter "Name='ghoztty.exe'" -ErrorAction SilentlyContinue |
        Where-Object { $_.ExecutablePath -and $_.ExecutablePath.ToLowerInvariant() -like $like })
}

# One launch of $App on the test desktop: its stderr, whether it exited ON ITS
# OWN inside $WatchSecs, and how many ghoztty.exe images then ran out of
# app-9.9.9 (the relaunch). -Keep leaves the relaunched app up.
function Invoke-Case {
    param(
        [string]$Label,
        [string]$App = (Join-Path $port 'ghoztty.exe'),
        [hashtable]$Env = @{},
        [string[]]$AppArgs = @('--session-persistence=true'),
        [int]$WatchSecs = 20,
        [string]$Feed = $feedGood,
        [switch]$Keep
    )
    $errFile = Join-Path $work "$Label.err.txt"
    Remove-Item $errFile -ErrorAction SilentlyContinue
    $all = @{
        GHOZTTY_UPDATE_URL                = $Feed
        GHOZTTY_UPDATE_AUTO_APPLY         = '1'
        GHOZTTY_UPDATE_AUTO_APPLY_TICK_MS = '1000'
        GHOZTTY_UPDATE_FULLSCREEN         = '2'
        GHOZTTY_UPDATE_IDLE_MS            = '600000'
        GHOZTTY_UPDATE_MODE               = $null
    }
    foreach ($k in $Env.Keys) { $all[$k] = $Env[$k] }
    $saved = @{}
    foreach ($k in $all.Keys) {
        $saved[$k] = [Environment]::GetEnvironmentVariable($k, 'Process')
        if ($null -eq $all[$k]) { [Environment]::SetEnvironmentVariable($k, $null, 'Process') }
        else { [Environment]::SetEnvironmentVariable($k, [string]$all[$k], 'Process') }
    }
    $exited = $false
    try {
        $p = Start-OnTestDesktop -Exe $App -Arguments $AppArgs -StdErr $errFile
        $exited = $p.Process.WaitForExit($WatchSecs * 1000)
        if (-not $exited) { try { $p.Process.Kill() } catch {} }
    } finally {
        foreach ($k in $saved.Keys) { [Environment]::SetEnvironmentVariable($k, $saved[$k], 'Process') }
    }
    $relaunched = @()
    if ($exited) {
        # The guard waits for the exit, then the launcher starts app-9.9.9; on a
        # loaded box that has taken longer than 15 s.
        $deadline = (Get-Date).AddSeconds(30)
        do {
            Start-Sleep -Milliseconds 500
            $relaunched = @(Get-RunningFrom $newDir)
        } while ($relaunched.Count -eq 0 -and (Get-Date) -lt $deadline)
    }
    if (-not $Keep) { [void](Stop-HarnessGhoztty -Root $work) }
    # Shared read: under -Keep the relaunched app inherited the stderr handle.
    $log = ''
    if (Test-Path $errFile) {
        $fs = [IO.File]::Open($errFile, 'Open', 'Read', 'ReadWrite, Delete')
        try { $log = (New-Object IO.StreamReader($fs)).ReadToEnd() } finally { $fs.Dispose() }
    }
    return [pscustomobject]@{ Log = $log; Exited = $exited; Relaunched = $relaunched.Count }
}

function Test-NewComplete {
    foreach ($i in @('ghoztty.exe', 'ghoztty.com', 'ghoztty-agent.exe', 'ghoztty-launcher.exe')) {
        $f = Join-Path $newDir $i
        if (-not (Test-Path $f) -or (Get-Item $f).Length -eq 0) { return $false }
    }
    return $true
}
function Get-Hash([string]$Path) { return (Get-FileHash -Algorithm SHA256 -LiteralPath $Path).Hash }
function Get-Asides { return @(Get-ChildItem -Force $port -File | Where-Object { $_.Name -match '\.old-\d+$' }) }

# (No top-level try: an unwind must not skip to the verdict. A throw still
# reaps the sandbox through Register-HarnessGhozttyRoot above.)
if ($true) {
    # -- A. the whole path, with nobody clicking anything -------------------
    New-Portable
    Reset-Update
    $a = Invoke-Case -Label 'idle' -WatchSecs 60 -Keep
    Assert ($a.Log -match 'update available \(automatic\): .*latest=win-v9\.9\.9 msi=file:///.*Ghoztty-portable-9\.9\.9-x64\.zip') 'A: the portable copy chose the portable ZIP, not the MSI'
    Assert ($a.Log -match 'sha256 matches the published digest') 'A: the download was checked against the published digest'
    Assert ($a.Log -match 'converting the portable copy at .*\\Ghoztty to the side-by-side layout at win-v9\.9\.9') 'A: the conversion started on its own'
    Assert ($a.Log -match 'portable update: .*\\Ghoztty is now a side-by-side copy of 9\.9\.9') 'A: the folder was converted'
    Assert ($a.Log -match 'relaunch guard: ARMED .*purpose=update_relaunch; relaunches .*\\Ghoztty\\ghoztty\.exe') 'A: the relaunch goes through the folder''s own ghoztty.exe'
    Assert ($a.Log -notmatch 'update apply: ARMED') 'A: msiexec''s applier was never armed'
    Assert ($a.Log -notmatch 'could not start the update|NotTheInstalledCopy') 'A: the T3393 refusal did not fire'
    Assert $a.Exited 'A: the app closed itself'
    Assert (Test-NewComplete) 'A: app-9.9.9 holds the app, the agent and the launcher'
    $cur = if (Test-Path $currentFile) { [IO.File]::ReadAllText($currentFile) } else { '' }
    Assert ($cur -match '^\{"version":"9\.9\.9"\}') "A: current.json names 9.9.9 ($($cur.Trim()))"
    Assert ((Get-Hash (Join-Path $port 'ghoztty.exe')) -eq (Get-Hash $launcherGui)) 'A: the folder''s ghoztty.exe is now the launcher'
    Assert ((Get-Hash (Join-Path $port 'ghoztty.com')) -eq (Get-Hash $launcherCon)) 'A: the folder''s ghoztty.com is now the console launcher'
    Assert (Test-Path (Join-Path $port 'uninstall.exe')) 'A: the root has its uninstall.exe'
    Assert ((Test-Path $noteFile) -and ([IO.File]::ReadAllText($noteFile) -eq $noteText)) 'A: a file the release does not ship was left alone'
    $legacy = if (Test-Path $legacyFile) { [IO.File]::ReadAllText($legacyFile) } else { '' }
    # The relaunched copy's own start may already have swept it (section B).
    $swept = -not (Test-Path (Join-Path $port 'share'))
    Assert (($legacy -match '(?m)^share$') -or $swept) "A: the old share\ folder is listed for a later start, or already swept (list: $($legacy.Trim()); swept: $swept)"
    Assert ($a.Log -match 'portable update: .*0 file\(s\) and 1 folder\(s\) left for a later start|portable update: .*\(\d+ file\(s\) and 1 folder\(s\)') 'A: the conversion counted share\ as the one old folder'
    Assert ($a.Relaunched -ge 1) "A: the launcher reopened the app out of app-9.9.9 ($($a.Relaunched) process(es))"
    Assert (-not (Test-Path $relaunchMarker)) 'A: the relaunch guard cleared its marker'
    $reg = Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*' -ErrorAction SilentlyContinue |
        Where-Object { $_.InstallLocation -and $_.InstallLocation.TrimEnd('\') -ieq $port }
    Assert (@($reg).Count -eq 0) 'A: nothing was registered in Apps and Features'
    [void](Stop-HarnessGhoztty -Root $work)

    # -- B. the next start sweeps the leftovers -----------------------------
    Reset-Update
    $b = Invoke-Case -Label 'sweep' -Feed '' -Env @{ GHOZTTY_UPDATE_AUTO_APPLY = $null } -WatchSecs 10 -Keep
    $bRunning = @(Get-RunningFrom $newDir).Count
    # The sweep runs on a background thread at start; give it the window.
    $deadline = (Get-Date).AddSeconds(20)
    while (((Test-Path (Join-Path $port 'share')) -or @(Get-Asides).Count -gt 0) -and (Get-Date) -lt $deadline) {
        Start-Sleep -Milliseconds 500
    }
    [void](Stop-HarnessGhoztty -Root $work)
    Assert (($b.Relaunched + $bRunning) -ge 1) "B: the folder's ghoztty.exe started app-9.9.9 ($bRunning process(es))"
    Assert (-not (Test-Path (Join-Path $port 'share'))) 'B: the old share\ folder is gone'
    Assert (-not (Test-Path $legacyFile)) 'B: and so is its list'
    $asides = @(Get-Asides)
    Assert ($asides.Count -eq 0) "B: no moved-aside file is left ($(($asides | ForEach-Object Name) -join ', '))"
    Assert (Test-Path (Join-Path $newDir 'share\marker.txt')) 'B: the new version''s own share\ is untouched'
    Assert ((Test-Path $noteFile)) 'B: the user''s file is still there'

    # -- C. a release with no launcher images -------------------------------
    New-Portable
    Reset-Update
    $before = Get-Tree
    $c = Invoke-Case -Label 'old-release' -Feed $feedOld -WatchSecs 15
    Assert ($c.Log -match 'the release has no ghoztty-launcher\.exe') 'C: a release without the root images is refused'
    Assert ($c.Log -match 'side-by-side install of win-v9\.9\.9 FAILED \(NoRootImages\)') 'C: the failure was reported'
    Assert ($c.Log -match 'the install row now says the last try failed') 'C: the menu row says the last try failed'
    Assert (-not $c.Exited) 'C: the app never closed'
    Assert ((Get-Tree) -eq $before) 'C: the portable folder is exactly as it was'

    # -- D. a held file: everything goes back --------------------------------
    New-Portable
    $held = Join-Path $port 'ghoztty.com'
    $before = Get-Tree
    $hold = [IO.File]::Open($held, 'Open', 'Read', 'Read')
    $dErr = Join-Path $work 'held.err.txt'
    try {
        $env:GHOZTTY_PORTABLE_MIGRATE = "$port|$zipGood|9.9.9"
        $dp = Start-Process -FilePath (Join-Path $port 'ghoztty.exe') -NoNewWindow -PassThru -RedirectStandardError $dErr
        [void]$dp.Handle
        $done = $dp.WaitForExit(60000)
        if (-not $done) { try { $dp.Kill() } catch {} }
    } finally {
        Remove-Item Env:GHOZTTY_PORTABLE_MIGRATE -ErrorAction SilentlyContinue
        $hold.Dispose()
    }
    $dLog = if (Test-Path $dErr) { [IO.File]::ReadAllText($dErr) } else { '' }
    Assert ($dLog -match 'PORTABLE MIGRATE FAILED MoveAsideFailed') "D: a held root file fails the conversion ($(($dLog -split "`n" | Select-String 'PORTABLE MIGRATE') -join ' '))"
    Assert ($dLog -match 'ghoztty\.com could not be moved aside') 'D: the held file is named'
    Assert ((Get-Tree) -eq $before) 'D: every moved file is back and app-9.9.9 and current.json are gone'

    # -- E. GHOZTTY_UPDATE_MODE=msi -----------------------------------------
    New-Portable
    Reset-Update
    $e = Invoke-Case -Label 'mode-msi' -Env @{ GHOZTTY_UPDATE_MODE = 'msi'; GHOZTTY_UPDATE_AUTO_APPLY = $null } -WatchSecs 10
    Assert ($e.Log -match 'latest=win-v9\.9\.9 msi=file:///.*Ghoztty-9\.9\.9-x64\.msi') 'E: GHOZTTY_UPDATE_MODE=msi takes the MSI from a portable copy'
    Assert ((Test-Path $stagedMsi) -and -not (Test-Path $stagedZip)) 'E: the MSI was staged, the ZIP was not'

    # -- F. NEGATIVE CONTROL: build output ----------------------------------
    Reset-Update
    $f = Invoke-Case -Label 'build-output' -App $exe -Env @{ GHOZTTY_UPDATE_AUTO_APPLY = $null } -WatchSecs 10
    Assert ($f.Log -match 'latest=win-v9\.9\.9 msi=file:///.*Ghoztty-9\.9\.9-x64\.msi') 'F: zig-out (build output) still takes the MSI'
    Assert ((Test-Path $stagedMsi) -and -not (Test-Path $stagedZip)) 'F: the MSI was staged, the ZIP was not'
    Assert (-not (Test-Path (Join-Path $bin 'current.json'))) 'F: zig-out was never converted'
}
Reset-Update
[void](Stop-HarnessGhoztty -Root $work)
if ($null -eq $savedScheme) { Remove-Item Env:GHOZTTY_URL_SCHEME -ErrorAction SilentlyContinue } else { $env:GHOZTTY_URL_SCHEME = $savedScheme }
Remove-TestDesktop | Out-Null

Write-Host ''
if ($script:fail -eq 0) { Remove-Item -Recurse -Force $work -ErrorAction SilentlyContinue }
else { Write-Host "logs kept in $work" }

Complete-TestBody

# --- stamp (T783) ----------------------------------------------------------
if ($script:fail -eq 0) {
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot '..\..\scripts\guard-due.ps1') `
        update -Guard portable-update -Repo $repo 2>&1 |
        ForEach-Object { Write-Host "  $_" }
}

Write-TestVerdict -Pass $script:pass -Fail $script:fail
