# T4164 acceptance (T4088 step 3c-2): an MSI-installed Ghoztty is converted to
# the side-by-side layout IN PLACE, and its Windows Installer product is
# retired, leaving one Apps and Features row.
#
# The subject is a REAL published MSI, rewritten by scripts\msi-test-identity.ps1
# to a throwaway identity (its own ProductCode, UpgradeCode, install directory,
# component GUIDs, registry key and Start-menu name - lib\ThrowawayProduct.ps1),
# installed for real with msiexec. The migration is the debug build's entry
# GHOZTTY_MSI_MIGRATE=<root>|<zip>|<version>|<productcode> (msi_migrate.zig),
# fed a portable-shaped ZIP made from zig-out: the app, its console twin and
# agent, and the side-by-side root's own images (T4163: the launcher's two
# links and the uninstaller).
#
# Sections:
#   A  the package: the published MSI, rewritten, and the T3394 refusal
#   B  install it for real (msiexec exit 0): an MSI root, one registered product
#   R  refusals that leave the MSI install exactly as it was:
#        R1 a Debug build refuses a product registered under a refused
#           UpgradeCode: the throwaway, named by the T4174 seam (always), and
#           the user's real shipping product when one is registered - against
#           a scratch root, with msiexec stubbed as a second fence
#        R2 a release ZIP from before T4163 (no root images)
#        R3 NEGATIVE CONTROL: msiexec "fails" (the debug seam answers 1603) -
#           every file is put back, no current.json, no app-<v>, the product
#           still installed and its ghoztty.com still answers its version
#   C  the migration for real: exactly one Apps and Features row (ours, its
#      uninstaller at the root), MsiQueryProductState unknown, the Start-menu
#      shortcut targets <root>\ghoztty.exe, the root launcher answers +version
#      with the NEW build's version, the user PATH holds the root once, the
#      root images are the launcher/uninstaller bytes, no MSI file is left
#   S  Ghoztty-Setup.exe over the MSI install (T4167): the MSI is installed
#      again from scratch, then zig-out's setup runs in its side-by-side mode
#      with GHOZTTY_SETUP_ROOT naming the MSI root:
#        S1 NEGATIVE CONTROL: msiexec "fails" (GHOZTTY_MSI_MIGRATE_FORCE_CODE
#           1603) - Setup exits 1603 and the MSI install is intact
#        S2 Setup converts it: exit 0 and every check C makes
#   E  cleanup, and the user's own install is byte-for-byte what it was
#
# preflight: Assert-GhozttyIsolatedBuild on the zig-out migrator; the MSI's
# binaries are release builds by definition and are only ever asked +version.
# isolation: -ReleaseSandbox (its own pipe, agent lineage and LOCALAPPDATA), so
# the release binaries asked +version never dial the user's agent.
# No terminal window is opened. Section S runs the setup on the test desktop,
# where its failure dialog (S1) is shown and times itself out.
#
#   powershell -NoProfile -File test\win32\msi-migrate.ps1
param(
    [string]$Identity = 'GhozttyT4164Test',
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
$Setup = Join-Path $Bin 'ghoztty-setup.exe'

. (Join-Path $PSScriptRoot 'lib\TestScore.ps1')
. (Join-Path $PSScriptRoot 'lib\BuildMode.ps1')
Assert-GhozttyIsolatedBuild -Exe $Exe | Out-Null
foreach ($p in @($Com, $Agent, $LauncherGui, $LauncherCon, $Uninstaller, $Setup)) {
    if (-not (Test-Path $p)) {
        Write-Host "SETUP FAIL: $p not found - build with zig build -Dapp-runtime=win32 -Doptimize=Debug"
        exit 1
    }
}
. (Join-Path $PSScriptRoot 'lib\Isolation.ps1')
. (Join-Path $PSScriptRoot 'lib\ThrowawayProduct.ps1')
. (Join-Path $PSScriptRoot 'lib\UserInstallSentinel.ps1')
. (Join-Path $PSScriptRoot 'lib\TestDesktop.ps1')
[void](Set-GhozttyTestIsolation -Tag 't4164' -ReleaseSandbox)

Add-Type -AssemblyName System.IO.Compression
Add-Type -AssemblyName System.IO.Compression.FileSystem

$work = Join-Path $env:TEMP 'ghoztty-t4164'
New-Item -ItemType Directory -Force $work | Out-Null
$tagVer = $Tag -replace '^win-v', ''
$installDir = Get-ThrowawayInstallDir -RealLocalAppData $realLocalAppData -Identity $Identity
$userInstallDir = Get-ThrowawayUserInstallDir -RealLocalAppData $realLocalAppData
$startMenu = Join-Path $env:APPDATA 'Microsoft\Windows\Start Menu\Programs'
$shortcut = Join-Path $startMenu "$Identity.lnk"
$arpKey = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\$Identity"

$script:pass = 0
$script:fail = 0
$script:skip = 0
function Assert([bool]$cond, [string]$label) {
    if ($cond) { $script:pass++; Write-Host "PASS  $label" }
    else { $script:fail++; Write-Host "FAIL  $label" -ForegroundColor Red }
}
function Skip([string]$label) { $script:skip++; Write-Host "SKIP  $label" -ForegroundColor Yellow }

# The migrator: zig-out's console twin with the entry set, no arguments (the
# entry is read only when there is no +action).
function Invoke-Migrate([string]$Spec, [hashtable]$ExtraEnv = @{}, [int]$TimeoutMs = 400000) {
    $psi = New-Object Diagnostics.ProcessStartInfo
    $psi.FileName = $Com
    $psi.Arguments = ''
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.CreateNoWindow = $true
    $psi.EnvironmentVariables['GHOZTTY_MSI_MIGRATE'] = $Spec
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

# persistence: n/a - the setup image only, never the terminal (no window to restore).
# Ghoztty-Setup.exe in its Debug side-by-side mode, on the test desktop, with
# its root pointed at the MSI install. Returns the exit code (-1: no finish).
function Invoke-Setup([string]$Label, [hashtable]$ExtraEnv = @{}, [int]$TimeoutMs = 400000) {
    $errFile = Join-Path $work "setup-$Label.err.txt"
    $seams = @{
        GHOZTTY_SETUP_ZIP_PATH = $zip
        GHOZTTY_SETUP_ROOT = $installDir
        GHOZTTY_SETUP_LAUNCH = '0'
        GHOZTTY_SETUP_REPORT_TIMEOUT_MS = '3000'
    }
    foreach ($k in $ExtraEnv.Keys) { $seams[$k] = $ExtraEnv[$k] }
    foreach ($k in $seams.Keys) { Set-Item "env:$k" $seams[$k] }
    try {
        $p = Start-OnTestDesktop -Exe $Setup -StdErr $errFile
    } finally {
        foreach ($k in $seams.Keys) { Remove-Item "env:$k" -ErrorAction SilentlyContinue }
    }
    $code = -1
    try {
        if ($p.Process -and $p.Process.WaitForExit($TimeoutMs)) { $code = [int64]$p.Process.ExitCode }
    } catch { }
    if ($code -eq -1) { try { Stop-Process -Id $p.Pid -Force -ErrorAction SilentlyContinue } catch { } }
    Write-Host "  [setup $Label] exit $code"
    if (Test-Path $errFile) {
        Get-Content $errFile -ErrorAction SilentlyContinue | Where-Object { $_ -match 'error|warn|migrat|refus' } |
            Select-Object -First 10 | ForEach-Object { Write-Host "    | $_" }
    }
    return [int64]$code
}

# Everything C checks of a converted root, under a section label.
function Test-Converted([string]$Label) {
    $rows = @(Get-ThrowawayUninstallEntries -Identity $Identity -IncludeHidden)
    Assert ($rows.Count -eq 1) "${Label}: exactly one Apps and Features row is left, hidden ones included (got $($rows.Count))"
    $arp = Get-ItemProperty $arpKey -ErrorAction SilentlyContinue
    Assert ($null -ne $arp) "${Label}: it is the side-by-side row (Uninstall\$Identity)"
    if ($arp) {
        Assert ($arp.UninstallString -eq "`"$installDir\uninstall.exe`" --uninstall") "${Label}: its uninstall runs the root's uninstall.exe ($($arp.UninstallString))"
        Assert ($arp.DisplayVersion -eq $NewVersion) "${Label}: it shows $NewVersion (got '$($arp.DisplayVersion)')"
    }
    Assert ((Get-ProductState $productCode) -eq -1) "${Label}: MsiQueryProductState says the product is unknown (state $(Get-ProductState $productCode))"
    Assert ((Get-ShortcutTarget $shortcut) -ieq (Join-Path $installDir 'ghoztty.exe')) "${Label}: the Start-menu shortcut targets <root>\ghoztty.exe"
    Assert ((Get-RootPathCount) -eq 1) "${Label}: the user PATH holds the root exactly once (got $(Get-RootPathCount))"
    $names = Get-RootListing
    Assert ($names -contains 'current.json' -and $names -contains "app-$NewVersion") "${Label}: the root holds current.json and app-$NewVersion"
    Assert ([IO.File]::ReadAllText((Join-Path $installDir 'current.json')) -match "`"version`":`"$([regex]::Escape($NewVersion))`"") "${Label}: current.json names $NewVersion"
    Assert (Test-SameBytes (Join-Path $installDir 'ghoztty.exe') $LauncherGui) "${Label}: <root>\ghoztty.exe is the GUI launcher"
    Assert (Test-SameBytes (Join-Path $installDir 'ghoztty-agent.exe') $LauncherGui) "${Label}: <root>\ghoztty-agent.exe is the GUI launcher"
    Assert (Test-SameBytes (Join-Path $installDir 'ghoztty.com') $LauncherCon) "${Label}: <root>\ghoztty.com is the console launcher"
    Assert (Test-SameBytes (Join-Path $installDir 'uninstall.exe') $Uninstaller) "${Label}: <root>\uninstall.exe is the uninstaller"
    $leftover = @($names | Where-Object { $_ -like '*.msi-old-*' -or $_ -in @('share', 'gl') })
    Assert ($leftover.Count -eq 0) "${Label}: nothing of the MSI layout is left (got: $($leftover -join ', '))"
    $v = Get-VersionOf (Join-Path $installDir 'ghoztty.com')
    Assert ($v -eq $newBuildVersion) "${Label}: the root launcher answers +version with the new build's $newBuildVersion (got '$v')"
}

# Install the throwaway MSI for real, from nothing.
function Install-ThrowawayMsi([string]$Label) {
    Stop-ThrowawayInstances -InstallDir $installDir -RealLocalAppData $realLocalAppData
    Remove-ThrowawayProduct -Identity $Identity -InstallDir $installDir -RealLocalAppData $realLocalAppData
    Remove-Item $arpKey -Recurse -Force -ErrorAction SilentlyContinue
    Remove-Item $shortcut -Force -ErrorAction SilentlyContinue
    Remove-RootFromUserPath
    Remove-Item $installDir -Recurse -Force -ErrorAction SilentlyContinue
    $installLog = Join-Path $work "install-$Label.log"
    $p = Start-Process msiexec.exe -ArgumentList @('/i', "`"$msi`"", '/qn', '/norestart',
        'LAUNCHAPP=0', '/l*v', "`"$installLog`"") -Wait -PassThru
    $null = $p.Handle
    Assert ($p.ExitCode -eq 0) "${Label}: msiexec installed $Tag (exit $($p.ExitCode))"
    Assert ((Get-ProductState $productCode) -eq 5) "${Label}: Windows Installer has the product installed"
    Assert ((@(Get-ThrowawayUninstallEntries -Identity $Identity)).Count -eq 1) "${Label}: one visible Apps and Features row (the MSI's)"
}

function Remove-RootFromUserPath {
    $up = [Environment]::GetEnvironmentVariable('PATH', 'User')
    if (-not $up) { return }
    $kept = @($up -split ';' | Where-Object { $_ -ne '' -and $_.TrimEnd('\') -ine $installDir.TrimEnd('\') })
    if ($kept.Count -ne @($up -split ';' | Where-Object { $_ -ne '' }).Count) {
        [Environment]::SetEnvironmentVariable('PATH', ($kept -join ';'), 'User')
    }
}

function Get-ProductState([string]$Code) {
    $inst = New-Object -ComObject WindowsInstaller.Installer
    return [int]$inst.ProductState($Code)
}

# The version line of any console image, read from its own output.
function Get-VersionOf([string]$Bin) {
    if (-not (Test-Path $Bin)) { return '' }
    $out = & $Bin +version 2>&1 | ForEach-Object { $_.ToString() } | Out-String
    if ($out -match '(?m)^\s*-\s*version:\s*(\S+)') { return $Matches[1] }
    return ''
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

# A portable-shaped ZIP (single Ghoztty\ root) from zig-out. -NoRootImages
# leaves out the T4163 images, the shape of a release from before them.
function New-ReleaseZip([string]$Path, [switch]$NoRootImages) {
    if (Test-Path $Path) { Remove-Item $Path -Force }
    $entries = [ordered]@{
        'Ghoztty/ghoztty.exe'       = $Exe
        'Ghoztty/ghoztty.com'       = $Com
        'Ghoztty/ghoztty-agent.exe' = $Agent
    }
    if (-not $NoRootImages) {
        $entries['Ghoztty/ghoztty-launcher.exe'] = $LauncherGui
        $entries['Ghoztty/ghoztty-launcher.com'] = $LauncherCon
        $entries['Ghoztty/ghoztty-uninstall.exe'] = $Uninstaller
    }
    $fs = [IO.File]::Open($Path, 'CreateNew')
    $za = New-Object IO.Compression.ZipArchive($fs, [IO.Compression.ZipArchiveMode]::Create)
    try {
        foreach ($k in $entries.Keys) {
            $e = $za.CreateEntry($k, [IO.Compression.CompressionLevel]::Fastest)
            $s = $e.Open()
            try { $b = [IO.File]::ReadAllBytes($entries[$k]); $s.Write($b, 0, $b.Length) } finally { $s.Dispose() }
        }
        $e = $za.CreateEntry('Ghoztty/share/note.txt', [IO.Compression.CompressionLevel]::Fastest)
        $s = $e.Open()
        try { $b = [Text.Encoding]::UTF8.GetBytes("T4164 payload note`r`n"); $s.Write($b, 0, $b.Length) } finally { $s.Dispose() }
    } finally { $za.Dispose(); $fs.Dispose() }
}

# The MSI install, intact: its three images at the root, nothing of the
# side-by-side layout, no aside file, the product still installed.
function Test-MsiIntact([string]$Code, [string]$Label) {
    $names = Get-RootListing
    foreach ($img in @('ghoztty.exe', 'ghoztty.com', 'ghoztty-agent.exe')) {
        Assert ($names -contains $img) "${Label}: $img is back at the MSI path"
    }
    Assert (-not ($names -contains 'current.json')) "${Label}: no current.json is left"
    Assert (@($names | Where-Object { $_ -like 'app-*' }).Count -eq 0) "${Label}: no app-<v> folder is left"
    Assert (@($names | Where-Object { $_ -like '*.msi-old-*' }).Count -eq 0) "${Label}: no moved-aside file is left"
    Assert ((Get-ProductState $Code) -eq 5) "${Label}: the MSI product is still installed (state $(Get-ProductState $Code))"
    $v = Get-VersionOf (Join-Path $installDir 'ghoztty.com')
    # A release reports `<version>+<commit>`.
    Assert ($v -match "^$([regex]::Escape($tagVer))(\+|$)") "${Label}: the MSI's ghoztty.com still answers $tagVer (got '$v')"
}

$pathBefore = Get-UserPathEntryCount
$runStarted = Get-Date
$userSnapBefore = Get-UserInstallSnapshot -Dir $userInstallDir
$productCode = ''

try {

# ============================================================ A. package
Write-Host "`n-- A. the published $Tag MSI, rewritten to $Identity --"
$msi = Get-ThrowawayPackage -Tag $Tag -Version $tagVer -Work $work -Identity $Identity -Repo $repo
if (-not $msi) {
    Skip "A: could not obtain the published package ($Tag)"
    Write-Host "`nSKIPPED (no published package available)"
    exit 0
}
Assert ((Get-MsiProperty -Msi $msi -Name 'ProductName') -eq $Identity) "A: the package is the throwaway product"
$productCode = Get-MsiProperty -Msi $msi -Name 'ProductCode'
Assert ($productCode -match '^\{[0-9A-Fa-f-]{36}\}$') "A: it carries a product code ($productCode)"
$reach = @(Get-PackageUserProductReach -Msi $msi)
Assert ($reach.Count -eq 0) "A: the package cannot reach the user's installed Ghoztty$(if ($reach.Count) { ' - ' + ($reach -join '; ') })"
if ($reach.Count -gt 0) {
    Write-Host "`nREFUSED: no msiexec was run - the package is not a throwaway identity." -ForegroundColor Red
    Write-TestVerdict -Pass $script:pass -Fail $script:fail -Skipped $script:skip -Unit 'checks'
    exit 1
}

# Probe: a build without the entry would read the bare call as a normal start.
$probe = Invoke-Migrate 'x' -TimeoutMs 15000
if (-not (($probe.Code -eq 2) -and ($probe.Err -match 'MSI MIGRATE MALFORMED'))) {
    throw "$Com does not answer GHOZTTY_MSI_MIGRATE (code=$($probe.Code) err=$($probe.Err.Trim())) - rebuild Debug"
}
Assert $true 'A: the debug build answers GHOZTTY_MSI_MIGRATE (a malformed spec exits 2)'

$zip = Join-Path $work "Ghoztty-portable-$NewVersion-x64.zip"
New-ReleaseZip -Path $zip
$zipOld = Join-Path $work "Ghoztty-portable-$NewVersion-pre4163-x64.zip"
New-ReleaseZip -Path $zipOld -NoRootImages
$newBuildVersion = Get-VersionOf $Com
Assert ($newBuildVersion -ne '' -and $newBuildVersion -ne $tagVer) "A: the new build's version ($newBuildVersion) is not the MSI's ($tagVer)"

# ===================================================== B. install for real
Write-Host "`n-- B. install $Tag ($Identity) for real --"
Stop-ThrowawayInstances -InstallDir $installDir -RealLocalAppData $realLocalAppData
Remove-ThrowawayProduct -Identity $Identity -InstallDir $installDir -RealLocalAppData $realLocalAppData
Remove-Item $arpKey -Recurse -Force -ErrorAction SilentlyContinue
$installLog = Join-Path $work 'install.log'
$p = Start-Process msiexec.exe -ArgumentList @('/i', "`"$msi`"", '/qn', '/norestart',
    'LAUNCHAPP=0', '/l*v', "`"$installLog`"") -Wait -PassThru
$null = $p.Handle
Assert ($p.ExitCode -eq 0) "B: msiexec installed $Tag (exit $($p.ExitCode))"
Assert (Test-Path (Join-Path $installDir 'ghoztty.exe')) "B: ghoztty.exe is at $installDir"
Assert ((Get-ProductState $productCode) -eq 5) 'B: Windows Installer has the product installed'
Assert ((@(Get-ThrowawayUninstallEntries -Identity $Identity)).Count -eq 1) 'B: one visible Apps and Features row (the MSI''s)'
Assert ((Get-RootPathCount) -eq 1) 'B: the MSI put its root on the user PATH once'
Assert ((Get-ShortcutTarget $shortcut) -ieq (Join-Path $installDir 'ghoztty.exe')) "B: the MSI's Start-menu shortcut targets the root ghoztty.exe"

# ============================================================ R. refusals
Write-Host "`n-- R. refusals leave the MSI install as it was --"
# R1 (T4174): the refusal is proven against a product this run installed, so
# it runs on every box. GHOZTTY_MSI_MIGRATE_ALSO_REFUSE_UPGRADE names the
# throwaway's UpgradeCode as one more the Debug build refuses; the guard walks
# Windows Installer's registrations for it exactly as it does for the shipping
# code. The target is a scratch root, and msiexec is stubbed as a second fence.
$scratch = Join-Path $work 'r1-root'
Remove-Item $scratch -Recurse -Force -ErrorAction SilentlyContinue
New-Item -ItemType Directory -Force $scratch | Out-Null
$throwawayUpgrade = Get-MsiProperty -Msi $msi -Name 'UpgradeCode'
$r = Invoke-Migrate "$scratch|$zip|$NewVersion|$productCode" @{ GHOZTTY_MSI_MIGRATE_FORCE_CODE = '0'; GHOZTTY_MSI_MIGRATE_ALSO_REFUSE_UPGRADE = $throwawayUpgrade }
Assert (($r.Code -eq 1) -and ($r.Err -match 'MSI MIGRATE FAILED ShippingProduct')) "R1: a Debug build refuses a product registered under a refused UpgradeCode (code=$($r.Code))"
Assert (@(Get-ChildItem $scratch -Force).Count -eq 0) 'R1: and wrote nothing'
Test-MsiIntact -Code $productCode -Label 'R1'
# A seam value that is not an UpgradeCode refuses too, rather than reading as "none".
$r = Invoke-Migrate "$scratch|$zip|$NewVersion|$productCode" @{ GHOZTTY_MSI_MIGRATE_FORCE_CODE = '0'; GHOZTTY_MSI_MIGRATE_ALSO_REFUSE_UPGRADE = 'not-a-code' }
Assert (($r.Code -eq 1) -and ($r.Err -match 'MSI MIGRATE FAILED ShippingProduct')) "R1: a malformed refused UpgradeCode refuses (code=$($r.Code))"
Assert (@(Get-ChildItem $scratch -Force).Count -eq 0) 'R1: and wrote nothing'
# And the user's real shipping product, when this box still has one.
$userCodes = @(Get-UserProductCodes)
if ($userCodes.Count -gt 0) {
    $r = Invoke-Migrate "$scratch|$zip|$NewVersion|$($userCodes[0])" @{ GHOZTTY_MSI_MIGRATE_FORCE_CODE = '0' }
    Assert (($r.Code -eq 1) -and ($r.Err -match 'MSI MIGRATE FAILED ShippingProduct')) "R1: a Debug build refuses the user's shipping product (code=$($r.Code))"
    Assert (@(Get-ChildItem $scratch -Force).Count -eq 0) 'R1: and wrote nothing'
} else {
    Write-Host '  R1: no shipping product is registered for this user; the throwaway refusal above stands in for it'
}

$r = Invoke-Migrate "$installDir|$zipOld|$NewVersion|$productCode" @{ GHOZTTY_MSI_MIGRATE_FORCE_CODE = '0' }
Assert (($r.Code -eq 1) -and ($r.Err -match 'MSI MIGRATE FAILED NoRootImages')) "R2: a release without the root images is refused (code=$($r.Code))"
Test-MsiIntact -Code $productCode -Label 'R2'

$r = Invoke-Migrate "$installDir|$zip|$NewVersion|$productCode" @{ GHOZTTY_MSI_MIGRATE_FORCE_CODE = '1603' }
Assert (($r.Code -eq 1) -and ($r.Err -match 'MSI MIGRATE FAILED MsiexecFailed')) "R3: a failed msiexec fails the migration (code=$($r.Code))"
Test-MsiIntact -Code $productCode -Label 'R3'
Assert ((@(Get-ThrowawayUninstallEntries -Identity $Identity)).Count -eq 1) 'R3: still one Apps and Features row'

# ========================================================== C. migration
Write-Host "`n-- C. migrate $installDir to the side-by-side layout --"
$r = Invoke-Migrate "$installDir|$zip|$NewVersion|$productCode"
Write-Host "  migrator: code=$($r.Code) $($r.Err.Trim() -split "`n" | Select-Object -Last 1)"
Assert (($r.Code -eq 0) -and ($r.Err -match 'MSI MIGRATE OK')) "C: the migration succeeded (code=$($r.Code))"
Test-Converted -Label 'C'

# ============================================== S. Setup.exe over the MSI
Write-Host "`n-- S. Ghoztty-Setup.exe over an MSI install (T4167) --"
Install-ThrowawayMsi -Label 'S0'
[void](New-TestDesktop)
$code = Invoke-Setup -Label 's1' -ExtraEnv @{ GHOZTTY_MSI_MIGRATE_FORCE_CODE = '1603' }
Assert ($code -eq 1603) "S1: a failed msiexec fails the setup with 1603 (got $code)"
Test-MsiIntact -Code $productCode -Label 'S1'
Assert ((@(Get-ThrowawayUninstallEntries -Identity $Identity)).Count -eq 1) 'S1: still one Apps and Features row'

$code = Invoke-Setup -Label 's2'
Assert ($code -eq 0) "S2: Setup.exe converted the MSI install (exit $code)"
Test-Converted -Label 'S2'

Complete-TestBody

} catch {
    Write-Host "ABORT: $_" -ForegroundColor Red
    $script:fail++
} finally {
    Write-Host "`n-- E. cleanup --"
    Remove-TestDesktop | Out-Null
    Stop-ThrowawayInstances -InstallDir $installDir -RealLocalAppData $realLocalAppData
    if ($productCode -and (Get-ProductState $productCode) -ne -1) {
        Start-Process msiexec.exe -ArgumentList @('/x', $productCode, '/qn') -Wait | Out-Null
    }
    Remove-ThrowawayProduct -Identity $Identity -InstallDir $installDir -RealLocalAppData $realLocalAppData
    Remove-Item $arpKey -Recurse -Force -ErrorAction SilentlyContinue
    Remove-Item $shortcut -Force -ErrorAction SilentlyContinue
    Remove-RootFromUserPath
    Remove-Item $installDir -Recurse -Force -ErrorAction SilentlyContinue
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
        update -Guard msi-migrate -Repo $repo 2>&1 | ForEach-Object { Write-Host "  $_" }
}
Write-TestVerdict -Label 'T4164 ACCEPTANCE' -Pass $script:pass -Fail $script:fail -Skipped $script:skip -Unit 'checks'
