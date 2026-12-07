# T4165 acceptance (T4088 step 3c-3): an MSI-installed Ghoztty takes the
# in-place migration to the side-by-side layout as its NEXT UPDATE, through the
# app's own update path, and a later start clears what the migration left.
#
# The subject is a REAL published MSI, rewritten by scripts\msi-test-identity.ps1
# to a throwaway identity (lib\ThrowawayProduct.ps1) and installed for real.
# Its three images are then replaced by this build's (zig-out, Debug): that is
# "an MSI install of a build carrying T4165", which no published MSI is yet. The
# Windows Installer registration, shortcut, PATH entry and Apps and Features row
# are the real package's.
#
# The app is launched from <root>\ghoztty.exe on the background test desktop
# against a canned file:// feed (a release 9.9.1 with an MSI and a portable ZIP
# made from zig-out, root images included, with its published digest).
#
# Sections:
#   A  the package: the published MSI, rewritten, and the T3394 refusal
#   B  install it for real, then put this build in its root
#   N  NEGATIVE CONTROL: GHOZTTY_UPDATE_MODE=msi from the MSI root takes the
#      MSI as before; nothing is migrated
#   M  the update: the check picks the portable ZIP, the app migrates the root
#      on its own, quits, and the root launcher reopens it out of app-9.9.1;
#      afterwards one Apps and Features row (ours), the MSI product unknown,
#      the shortcut on <root>\ghoztty.exe, the root on PATH once, and the
#      agent started before the update still running (its image moved aside)
#   S  the next start sweeps the moved-aside files once nothing maps them
#   P  a migration whose placement stopped part way (the pending marker, a
#      root image missing) is finished by the next start
#   E  cleanup, and the user's own install is byte-for-byte what it was
#
# preflight: Assert-GhozttyIsolatedBuild on zig-out; the MSI's own binaries are
# replaced before anything runs, so no release image is ever started.
# isolation: -ReleaseSandbox (its own pipe, agent lineage and LOCALAPPDATA).
#
#   powershell -NoProfile -File test\win32\msi-update.ps1
param(
    [string]$Identity = 'GhozttyT4165Test',
    [string]$Tag = 'win-v1.57.29',
    [string]$NewVersion = '9.9.1',
    [string]$Bin = ''
)
$ErrorActionPreference = 'Stop'

# Windows Installer resolves the install directory from the SHELL's
# LocalAppData; -ReleaseSandbox moves $env:LOCALAPPDATA, so capture it first.
$realLocalAppData = $env:LOCALAPPDATA

$repo = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
if (-not $Bin) { $Bin = Join-Path $repo 'zig-out\bin' }
$Exe = Join-Path $Bin 'ghoztty.exe'
$Com = Join-Path $Bin 'ghoztty.com'
$Agent = Join-Path $Bin 'ghoztty-agent.exe'
$LauncherGui = Join-Path $Bin 'ghoztty-launcher.exe'
$LauncherCon = Join-Path $Bin 'ghoztty-launcher.com'
$Uninstaller = Join-Path $Bin 'ghoztty-uninstall.exe'

. (Join-Path $PSScriptRoot 'lib\CleanSlate.ps1')
$env:GHOZTTY_NO_STARTUP_ESCAPE = '1'
. (Join-Path $PSScriptRoot 'lib\TestScore.ps1')
. (Join-Path $PSScriptRoot 'lib\BuildMode.ps1')
Assert-GhozttyIsolatedBuild -Exe $Exe | Out-Null
foreach ($p in @($Com, $Agent, $LauncherGui, $LauncherCon, $Uninstaller)) {
    if (-not (Test-Path $p)) {
        Write-Host "SETUP FAIL: $p not found - build with zig build -Dapp-runtime=win32 -Doptimize=Debug"
        exit 1
    }
}
. (Join-Path $PSScriptRoot 'lib\Isolation.ps1')
. (Join-Path $PSScriptRoot 'lib\TestDesktop.ps1')
. (Join-Path $PSScriptRoot 'lib\ThrowawayProduct.ps1')
. (Join-Path $PSScriptRoot 'lib\UserInstallSentinel.ps1')
[void](Set-GhozttyTestIsolation -Tag 't4165' -ReleaseSandbox)

Add-Type -AssemblyName System.IO.Compression
Add-Type -AssemblyName System.IO.Compression.FileSystem

$work = Join-Path $env:TEMP 'ghoztty-t4165'
New-Item -ItemType Directory -Force $work | Out-Null
$tagVer = $Tag -replace '^win-v', ''
$installDir = Get-ThrowawayInstallDir -RealLocalAppData $realLocalAppData -Identity $Identity
$userInstallDir = Get-ThrowawayUserInstallDir -RealLocalAppData $realLocalAppData
$startMenu = Join-Path $env:APPDATA 'Microsoft\Windows\Start Menu\Programs'
$shortcut = Join-Path $startMenu "$Identity.lnk"
$arpKey = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\$Identity"
$newDir = Join-Path $installDir "app-$NewVersion"

$staging = Join-Path $env:LOCALAPPDATA 'ghoztty\updates-debug'
$attemptFile = Join-Path $env:LOCALAPPDATA 'ghoztty\update-auto-apply-debug.txt'
$offerFile = Join-Path $env:LOCALAPPDATA 'ghoztty\update-offer-debug.txt'
$relaunchMarker = Join-Path $env:LOCALAPPDATA 'ghoztty\update-relaunch-debug.marker'
$savedScheme = $env:GHOZTTY_URL_SCHEME
if (-not $env:GHOZTTY_URL_SCHEME) { $env:GHOZTTY_URL_SCHEME = 'off' }

$script:pass = 0
$script:fail = 0
$script:skip = 0
function Assert([bool]$cond, [string]$label) {
    if ($cond) { $script:pass++; Write-Host "PASS  $label" }
    else { $script:fail++; Write-Host "FAIL  $label" -ForegroundColor Red }
}
function Skip([string]$label) { $script:skip++; Write-Host "SKIP  $label" -ForegroundColor Yellow }

function Get-ProductState([string]$Code) {
    $inst = New-Object -ComObject WindowsInstaller.Installer
    return [int]$inst.ProductState($Code)
}
function Get-RootListing {
    if (-not (Test-Path $installDir)) { return @() }
    return @(Get-ChildItem $installDir -Force | ForEach-Object { $_.Name } | Sort-Object)
}
function Get-RootPathCount {
    $p = [Environment]::GetEnvironmentVariable('PATH', 'User')
    if (-not $p) { return 0 }
    $want = $installDir.TrimEnd('\')
    return @($p -split ';' | Where-Object { $_.TrimEnd('\') -ieq $want }).Count
}
function Get-ShortcutTarget([string]$Lnk) {
    if (-not (Test-Path $Lnk)) { return '' }
    $sh = New-Object -ComObject WScript.Shell
    return [string]$sh.CreateShortcut($Lnk).TargetPath
}
function Test-SameBytes([string]$A, [string]$B) {
    if (-not (Test-Path $A) -or -not (Test-Path $B)) { return $false }
    return (Get-FileHash $A -Algorithm SHA256).Hash -eq (Get-FileHash $B -Algorithm SHA256).Hash
}
function Get-Digest([string]$Path) {
    return 'sha256:' + (Get-FileHash -Algorithm SHA256 -LiteralPath $Path).Hash.ToLowerInvariant()
}
function ConvertTo-FileUrl([string]$Path) { return 'file:///' + ($Path -replace '\\', '/') }
function Get-AgentsUnderRoot {
    return @(Get-ThrowawayProcesses -InstallDir $installDir -Names @('ghoztty-agent'))
}
function Get-AppsFrom([string]$Dir) {
    $like = (Join-Path $Dir '*').ToLowerInvariant()
    return @(Get-CimInstance Win32_Process -Filter "Name='ghoztty.exe'" -ErrorAction SilentlyContinue |
        Where-Object { $_.ExecutablePath -and $_.ExecutablePath.ToLowerInvariant() -like $like })
}

# A portable-shaped release ZIP (single Ghoztty\ root) made from zig-out, root
# images included (T4163).
function New-ReleaseZip([string]$Path) {
    if (Test-Path $Path) { Remove-Item $Path -Force }
    $entries = [ordered]@{
        'Ghoztty/ghoztty.exe'           = $Exe
        'Ghoztty/ghoztty.com'           = $Com
        'Ghoztty/ghoztty-agent.exe'     = $Agent
        'Ghoztty/ghoztty-launcher.exe'  = $LauncherGui
        'Ghoztty/ghoztty-launcher.com'  = $LauncherCon
        'Ghoztty/ghoztty-uninstall.exe' = $Uninstaller
    }
    $fs = [IO.File]::Open($Path, 'CreateNew')
    $za = New-Object IO.Compression.ZipArchive($fs, [IO.Compression.ZipArchiveMode]::Create)
    try {
        foreach ($k in $entries.Keys) {
            $e = $za.CreateEntry($k, [IO.Compression.CompressionLevel]::Fastest)
            $s = $e.Open()
            try { $b = [IO.File]::ReadAllBytes($entries[$k]); $s.Write($b, 0, $b.Length) } finally { $s.Dispose() }
        }
    } finally { $za.Dispose(); $fs.Dispose() }
}

function Reset-UpdateState {
    foreach ($f in @($attemptFile, $offerFile, $relaunchMarker, (Join-Path $env:LOCALAPPDATA 'ghoztty\update_check_at'))) {
        Remove-Item $f -Force -ErrorAction SilentlyContinue
    }
    if (Test-Path $staging) { Remove-Item -Recurse -Force $staging -ErrorAction SilentlyContinue }
}

# One launch of $App on the test desktop with the canned feed. Returns its
# stderr and whether it exited on its own inside $WatchSecs.
function Invoke-App {
    param(
        [string]$Label,
        [string]$App,
        [hashtable]$Env = @{},
        [string[]]$AppArgs = @('--session-persistence=true'),
        [int]$WatchSecs = 20,
        [switch]$LeaveRunning
    )
    $errFile = Join-Path $work "$Label.err.txt"
    Remove-Item $errFile -ErrorAction SilentlyContinue
    $all = @{
        GHOZTTY_UPDATE_URL                = $script:feed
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
        if (-not $exited -and -not $LeaveRunning) { try { $p.Process.Kill() } catch {} }
    } finally {
        foreach ($k in $saved.Keys) { [Environment]::SetEnvironmentVariable($k, $saved[$k], 'Process') }
    }
    # Shared read: a child that inherited the handle (the agent, a pty host)
    # may still hold it open.
    $log = ''
    if (Test-Path $errFile) {
        $fs = [IO.File]::Open($errFile, 'Open', 'Read', 'ReadWrite, Delete')
        try { $log = (New-Object IO.StreamReader($fs)).ReadToEnd() } finally { $fs.Dispose() }
    }
    return [pscustomobject]@{ Log = $log; Exited = $exited }
}

$pathBefore = Get-UserPathEntryCount
$runStarted = Get-Date
$userSnapBefore = Get-UserInstallSnapshot -Dir $userInstallDir
$productCode = ''
$td = $null

try {

# ============================================================ A. package
Write-Host "`n-- A. the published $Tag MSI, rewritten to $Identity --"
$msi = Get-ThrowawayPackage -Tag $Tag -Version $tagVer -Work $work -Identity $Identity -Repo $repo
if (-not $msi) {
    Skip "A: could not obtain the published package ($Tag)"
    Write-Host "`nSKIPPED (no published package available)"
    exit 0
}
Assert ((Get-MsiProperty -Msi $msi -Name 'ProductName') -eq $Identity) 'A: the package is the throwaway product'
$productCode = Get-MsiProperty -Msi $msi -Name 'ProductCode'
Assert ($productCode -match '^\{[0-9A-Fa-f-]{36}\}$') "A: it carries a product code ($productCode)"
$reach = @(Get-PackageUserProductReach -Msi $msi)
Assert ($reach.Count -eq 0) "A: the package cannot reach the user's installed Ghoztty$(if ($reach.Count) { ' - ' + ($reach -join '; ') })"
if ($reach.Count -gt 0) {
    Write-Host "`nREFUSED: no msiexec was run - the package is not a throwaway identity." -ForegroundColor Red
    Write-TestVerdict -Pass $script:pass -Fail $script:fail -Skipped $script:skip -Unit 'checks'
    exit 1
}

# The release 9.9.1 the feed offers: an MSI (never to be taken here) and the
# portable ZIP with its digest, under /download/win-v9.9.1/.
$assetDir = Join-Path $work "download\win-v$NewVersion"
New-Item -ItemType Directory -Force $assetDir | Out-Null
$zip = Join-Path $assetDir "Ghoztty-portable-$NewVersion-x64.zip"
New-ReleaseZip -Path $zip
$fakeMsi = Join-Path $assetDir "Ghoztty-$NewVersion-x64.msi"
$mbytes = New-Object byte[] 8192
[Array]::Copy([byte[]](0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1), $mbytes, 8)
[IO.File]::WriteAllBytes($fakeMsi, $mbytes)
$json = '[{"tag_name":"win-v' + $NewVersion + '","assets":[' +
    '{"name":"Ghoztty-' + $NewVersion + '-x64.msi","browser_download_url":"' + (ConvertTo-FileUrl $fakeMsi) + '","digest":"' + (Get-Digest $fakeMsi) + '"},' +
    '{"name":"Ghoztty-portable-' + $NewVersion + '-x64.zip","browser_download_url":"' + (ConvertTo-FileUrl $zip) + '","digest":"' + (Get-Digest $zip) + '"}]}]'
$feedFile = Join-Path $work 'feed.json'
[IO.File]::WriteAllText($feedFile, $json)
$script:feed = ConvertTo-FileUrl $feedFile
$stagedZip = Join-Path $staging "Ghoztty-portable-$NewVersion-x64.zip"
$stagedMsi = Join-Path $staging "Ghoztty-$NewVersion-x64.msi"

# ===================================================== B. install for real
Write-Host "`n-- B. install $Tag ($Identity) for real, then put this build in it --"
Stop-ThrowawayInstances -InstallDir $installDir -RealLocalAppData $realLocalAppData
Remove-ThrowawayProduct -Identity $Identity -InstallDir $installDir -RealLocalAppData $realLocalAppData
Remove-Item $arpKey -Recurse -Force -ErrorAction SilentlyContinue
$installLog = Join-Path $work 'install.log'
$p = Start-Process msiexec.exe -ArgumentList @('/i', "`"$msi`"", '/qn', '/norestart',
    'LAUNCHAPP=0', '/l*v', "`"$installLog`"") -Wait -PassThru
$null = $p.Handle
Assert ($p.ExitCode -eq 0) "B: msiexec installed $Tag (exit $($p.ExitCode))"
Assert ((Get-ProductState $productCode) -eq 5) 'B: Windows Installer has the product installed'
Assert ((@(Get-ThrowawayUninstallEntries -Identity $Identity)).Count -eq 1) 'B: one visible Apps and Features row (the MSI''s)'
Stop-ThrowawayInstances -InstallDir $installDir -RealLocalAppData $realLocalAppData
Copy-Item $Exe (Join-Path $installDir 'ghoztty.exe') -Force
Copy-Item $Com (Join-Path $installDir 'ghoztty.com') -Force
Copy-Item $Agent (Join-Path $installDir 'ghoztty-agent.exe') -Force
Assert (Test-SameBytes (Join-Path $installDir 'ghoztty.exe') $Exe) 'B: the MSI root now runs this build'
$td = New-TestDesktop

# ============================================== N. NEGATIVE CONTROL: msi
Write-Host "`n-- N. GHOZTTY_UPDATE_MODE=msi keeps msiexec --"
Reset-UpdateState
$n = Invoke-App -Label 'mode-msi' -App (Join-Path $installDir 'ghoztty.exe') -Env @{ GHOZTTY_UPDATE_MODE = 'msi'; GHOZTTY_UPDATE_AUTO_APPLY = $null } -AppArgs @('--session-persistence=false') -WatchSecs 12
Stop-ThrowawayInstances -InstallDir $installDir -RealLocalAppData $realLocalAppData
Assert ($n.Log -match "latest=win-v$([regex]::Escape($NewVersion)) msi=file:///.*Ghoztty-$([regex]::Escape($NewVersion))-x64\.msi") 'N: with GHOZTTY_UPDATE_MODE=msi the MSI root takes the MSI'
Assert ((Test-Path $stagedMsi) -and -not (Test-Path $stagedZip)) 'N: the MSI was staged, the ZIP was not'
Assert ((Get-ProductState $productCode) -eq 5 -and -not (Test-Path (Join-Path $installDir 'current.json'))) 'N: nothing was migrated'

# ========================================================= M. the update
Write-Host "`n-- M. the MSI-installed app takes the update as a migration --"
Reset-UpdateState
# Persistence on with nothing else running: the agent this start spawns is
# the session host that must outlive the update.
$m = Invoke-App -Label 'migrate' -App (Join-Path $installDir 'ghoztty.exe') -WatchSecs 240
Assert ($m.Log -match "update available \(automatic\): .*latest=win-v$([regex]::Escape($NewVersion)) msi=file:///.*Ghoztty-portable-$([regex]::Escape($NewVersion))-x64\.zip") 'M: from the MSI root the update check chose the portable ZIP'
Assert ($m.Log -match 'sha256 matches the published digest') 'M: the download was checked against the published digest'
Assert ($m.Log -match "migrating MSI product $([regex]::Escape($productCode)) at ") 'M: the app recognised itself as the MSI product and migrated'
Assert ($m.Log -match 'msiexec /x .* exited (0|3010|1605); the product is retired') 'M: msiexec retired the product'
Assert ($m.Log -match "migrated to the side-by-side layout at win-v$([regex]::Escape($NewVersion))") 'M: the migration finished'
Assert ($m.Log -match 'relaunch guard: ARMED .*purpose=update_relaunch; relaunches .*\\ghoztty\.exe') 'M: a relaunch was armed'
Assert ($m.Log -match "quitting to relaunch through $([regex]::Escape((Join-Path $installDir 'ghoztty.exe')))") 'M: through the root launcher'
Assert ($m.Log -notmatch 'update apply: ARMED') 'M: msiexec''s applier was never armed'
Assert $m.Exited 'M: the app closed itself'

$relaunched = @()
if ($m.Exited) {
    $deadline = (Get-Date).AddSeconds(20)
    do { Start-Sleep -Milliseconds 500; $relaunched = @(Get-AppsFrom $newDir) } while ($relaunched.Count -eq 0 -and (Get-Date) -lt $deadline)
}
Assert ($relaunched.Count -ge 1) "M: the launcher reopened the app out of app-$NewVersion ($($relaunched.Count) process(es))"

$rows = @(Get-ThrowawayUninstallEntries -Identity $Identity -IncludeHidden)
Assert ($rows.Count -eq 1) "M: exactly one Apps and Features row is left (got $($rows.Count))"
$arp = Get-ItemProperty $arpKey -ErrorAction SilentlyContinue
Assert ($null -ne $arp -and $arp.UninstallString -eq "`"$installDir\uninstall.exe`" --uninstall") 'M: it is the side-by-side row, uninstalled by <root>\uninstall.exe'
Assert ((Get-ProductState $productCode) -eq -1) "M: the MSI product is gone (state $(Get-ProductState $productCode))"
Assert ((Get-ShortcutTarget $shortcut) -ieq (Join-Path $installDir 'ghoztty.exe')) 'M: the Start-menu shortcut targets <root>\ghoztty.exe'
Assert ((Get-RootPathCount) -eq 1) "M: the user PATH holds the root once (got $(Get-RootPathCount))"
Assert (Test-SameBytes (Join-Path $installDir 'ghoztty.exe') $LauncherGui) 'M: <root>\ghoztty.exe is the launcher'
Assert ([IO.File]::ReadAllText((Join-Path $installDir 'current.json')) -match "`"version`":`"$([regex]::Escape($NewVersion))`"") "M: current.json names $NewVersion"
Assert (-not (Test-Path (Join-Path $installDir 'msi-migrate.pending'))) 'M: no pending marker is left'

# The session host from before the update: the agent the MSI-installed app
# spawned (its pid is in the app's log) is still running, and its image is
# the one the migration moved aside, which is why that file is still there.
$agentPid = 0
if ($m.Log -match 'spawned local agent pid (\d+)') { $agentPid = [int]$Matches[1] }
$agentAlive = ($agentPid -gt 0) -and ($null -ne (Get-Process -Id $agentPid -ErrorAction SilentlyContinue))
Assert $agentAlive "M: the agent started before the update (pid $agentPid) is still running after it"
Assert (@(Get-RootListing | Where-Object { $_ -like 'ghoztty-agent.exe.msi-old-*' }).Count -ge 1) 'M: its image waits moved aside, still mapped by that agent'

# ============================================================ S. sweep
Write-Host "`n-- S. the next start sweeps what the migration moved aside --"
Stop-ThrowawayInstances -InstallDir $installDir -RealLocalAppData $realLocalAppData -SettleMs 1500
$before = @(Get-RootListing | Where-Object { $_ -like '*.msi-old-*' })
Write-Host "  aside files before the start: $($before -join ', ')"
$s = Invoke-App -Label 'sweep' -App (Join-Path $installDir 'ghoztty.exe') -Env @{ GHOZTTY_UPDATE_URL = $null; GHOZTTY_UPDATE_AUTO_APPLY = $null } -AppArgs @('--session-persistence=false') -WatchSecs 10
Stop-ThrowawayInstances -InstallDir $installDir -RealLocalAppData $realLocalAppData
$after = @(Get-RootListing | Where-Object { $_ -like '*.msi-old-*' })
if ($before.Count -eq 0) {
    Assert $true 'S: the migration had already deleted every aside file (nothing left to sweep)'
} else {
    Assert ($after.Count -eq 0) "S: a start of the side-by-side copy deleted the aside files (left: $($after -join ', '))"
}

# ========================================================= P. finish at start
Write-Host "`n-- P. a placement that stopped part way is finished by the next start --"
Remove-Item (Join-Path $installDir 'uninstall.exe') -Force
Remove-ItemProperty $arpKey -Name DisplayVersion -ErrorAction SilentlyContinue
[IO.File]::WriteAllText((Join-Path $installDir 'msi-migrate.pending'), "$Identity`n$NewVersion`n")
$pp = Invoke-App -Label 'finish' -App (Join-Path $installDir 'ghoztty.exe') -Env @{ GHOZTTY_UPDATE_URL = $null; GHOZTTY_UPDATE_AUTO_APPLY = $null } -AppArgs @('--session-persistence=false') -WatchSecs 10
Stop-ThrowawayInstances -InstallDir $installDir -RealLocalAppData $realLocalAppData
Assert (Test-SameBytes (Join-Path $installDir 'uninstall.exe') $Uninstaller) 'P: the missing uninstall.exe was placed from app-<v>'
Assert (-not (Test-Path (Join-Path $installDir 'msi-migrate.pending'))) 'P: the pending marker was cleared'
Assert ((Get-ItemProperty $arpKey -ErrorAction SilentlyContinue).DisplayVersion -eq $NewVersion) 'P: the Apps and Features row was written again'
Assert ((@(Get-ThrowawayUninstallEntries -Identity $Identity -IncludeHidden)).Count -eq 1) 'P: still exactly one Apps and Features row'

Complete-TestBody

} catch {
    Write-Host "ABORT: $_" -ForegroundColor Red
    $script:fail++
} finally {
    Write-Host "`n-- E. cleanup --"
    Stop-ThrowawayInstances -InstallDir $installDir -RealLocalAppData $realLocalAppData
    if ($productCode -and (Get-ProductState $productCode) -ne -1) {
        Start-Process msiexec.exe -ArgumentList @('/x', $productCode, '/qn') -Wait | Out-Null
    }
    Remove-ThrowawayProduct -Identity $Identity -InstallDir $installDir -RealLocalAppData $realLocalAppData
    Remove-Item $arpKey -Recurse -Force -ErrorAction SilentlyContinue
    Remove-Item $shortcut -Force -ErrorAction SilentlyContinue
    $up = [Environment]::GetEnvironmentVariable('PATH', 'User')
    if ($up) {
        $kept = @($up -split ';' | Where-Object { $_ -ne '' -and $_.TrimEnd('\') -ine $installDir.TrimEnd('\') })
        if ($kept.Count -ne @($up -split ';' | Where-Object { $_ -ne '' }).Count) {
            [Environment]::SetEnvironmentVariable('PATH', ($kept -join ';'), 'User')
        }
    }
    Remove-Item $installDir -Recurse -Force -ErrorAction SilentlyContinue
    Reset-UpdateState
    if ($td) { Remove-TestDesktop | Out-Null }
    if ($null -eq $savedScheme) { Remove-Item Env:GHOZTTY_URL_SCHEME -ErrorAction SilentlyContinue } else { $env:GHOZTTY_URL_SCHEME = $savedScheme }
    Assert ((Get-UserPathEntryCount) -eq $pathBefore) "E: the user PATH is back to $pathBefore entries (got $(Get-UserPathEntryCount))"
    Assert (-not (Test-Path $installDir)) 'E: the throwaway root is gone'
    Assert ((@(Get-ThrowawayUninstallEntries -Identity $Identity -IncludeHidden)).Count -eq 0) 'E: no throwaway row is left in Apps and Features'
    Assert (-not (Test-Path $shortcut)) 'E: no throwaway shortcut is left'

    $userDiff = Compare-UserInstallSnapshot -Before $userSnapBefore -After (Get-UserInstallSnapshot -Dir $userInstallDir)
    if ($userDiff) { Write-Host "  user install changed:`n    $($userDiff -replace "`n", "`n    ")" -ForegroundColor Red }
    Assert (-not $userDiff) 'E: the user''s install is byte-for-byte what it was (product, version, files, image hashes)'
    $userEvents = Get-UserProductInstallerEvents -Since $runStarted
    if ($userEvents) { Write-Host "  installer events naming the user's product:`n    $($userEvents -replace "`n", "`n    ")" -ForegroundColor Red }
    Assert (-not $userEvents) 'E: Windows Installer logged nothing against the user''s product during the run'
}

Write-Host ''
if ($script:fail -eq 0 -and $script:skip -eq 0) {
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $repo 'scripts\guard-due.ps1') `
        update -Guard msi-update -Repo $repo 2>&1 | ForEach-Object { Write-Host "  $_" }
}
Write-TestVerdict -Label 'T4165 ACCEPTANCE' -Pass $script:pass -Fail $script:fail -Skipped $script:skip -Unit 'checks'
