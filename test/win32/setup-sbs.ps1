# T4157 acceptance: Ghoztty-Setup.exe lays out the SIDE-BY-SIDE install, and its
# uninstall takes all of it back out.
#
# WHY. The side-by-side install (T4088) updates by unpacking a new version
# beside the running one instead of through Windows Installer. Its updater
# (T4118/T4155) only works on a root that already has that layout, so the
# front door has to create it: the stable launchers at the root, current.json,
# app-<v>\, the Start-menu shortcut and PATH entry naming the ROOT, an Apps and
# Features entry, and an uninstall that leaves nothing behind.
#
# The setup runs in its Debug side-by-side mode against a release ZIP this
# script builds from zig-out (Ghoztty-portable-9.9.9-x64.zip, the release name),
# with a per-run LOCALAPPDATA (so the root is <sandbox>\Programs\Ghoztty-Debug)
# and GHOZTTY_SETUP_SANDBOX, which puts the Apps and Features key and the PATH
# value under HKCU\Software\Ghoztty-test\setup-<tag> and the shortcut under
# <sandbox>\Start Menu\Programs. The agent's Run value goes to the redirected
# test Run key (Set-GhozttyTestIsolation); the ghoztty-debug:// class is the
# debug lineage's shared one, saved and restored, and only a value naming THIS
# run's sandbox is ever read or removed.
#
# Sections:
#   A  install: exit 0; the root launchers are the T4117 launcher images byte for
#      byte; uninstall.exe; current.json names 9.9.9; app-9.9.9 holds the app;
#      the shortcut targets <root>\ghoztty.exe; PATH holds the root; the Apps
#      and Features entry names the version, the root and the uninstaller.
#   B  launch through the SHORTCUT's target: the app runs out of app-9.9.9, and
#      what it registers (Run value, ghoztty-debug://) names the root.
#   C  setup again over the running install: exit 0, nothing broken.
#   D  uninstall answered "no" while it runs: exit 1602 and nothing changed.
#   E  uninstall answered "yes": exit 0; no process from the root; the root,
#      shortcut, PATH entry, Apps and Features entry, Run value and the
#      ghoztty-debug:// class naming the root are all gone.
#   F  a root holding a non-side-by-side Ghoztty that no installed product
#      claims (an unpacked portable copy) is refused: exit 1603 and its files
#      untouched. A root an installed MSI product claims is CONVERTED instead
#      (T4167); that path needs a real product and is section S of
#      msi-migrate.ps1.
#   G  the release's shape (T4162): a setup built with the ZIP EMBEDDED
#      (-Dsetup-zip), run with no ZIP seam, installs 9.9.9 and its uninstall
#      takes it all back out.
#
# ORACLE. Files, registry values, the .lnk read back through WScript.Shell,
# process image paths and exit codes; never the setup's own log.
#
#   powershell -NoProfile -File test\win32\setup-sbs.ps1

param(
    [string]$Setup = '',
    [string]$Exe = '',
    [string]$AgentExe = '',
    [string]$LauncherExe = '',
    [string]$LauncherCom = ''
)

$repo = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$bin = Join-Path $repo 'zig-out\bin'
if (-not $Setup) { $Setup = Join-Path $bin 'ghoztty-setup.exe' }
if (-not $Exe) { $Exe = Join-Path $bin 'ghoztty.exe' }
if (-not $AgentExe) { $AgentExe = Join-Path $bin 'ghoztty-agent.exe' }
if (-not $LauncherExe) { $LauncherExe = Join-Path $bin 'ghoztty-launcher.exe' }
if (-not $LauncherCom) { $LauncherCom = Join-Path $bin 'ghoztty-launcher.com' }
$Com = Join-Path (Split-Path -Parent $Exe) 'ghoztty.com'

. (Join-Path $PSScriptRoot 'lib\CleanSlate.ps1')
. (Join-Path $PSScriptRoot 'lib\TestDesktop.ps1')
[void](Set-GhozttyTestAgentLineage -Tag 'setupsbs')
$env:GHOZTTY_NO_STARTUP_ESCAPE = '1'
. (Join-Path $PSScriptRoot 'lib\Isolation.ps1')
[void](Set-GhozttyTestIsolation -Tag 'setupsbs')
. (Join-Path $PSScriptRoot 'lib\TestScore.ps1')

$ErrorActionPreference = 'Continue'
$script:failures = 0
$script:passes = 0

function Assert($name, $cond, $detail = '') {
    if ($cond) { $script:passes++; "  PASS $name" }
    else { $script:failures++; "  FAIL $name$(if ($detail) { " - $detail" })" }
}

foreach ($f in @($Setup, $Exe, $Com, $AgentExe, $LauncherExe, $LauncherCom)) {
    if (-not (Test-Path $f)) {
        "  FAIL missing build output: $f (zig build -Dapp-runtime=win32 -Doptimize=Debug)"
        Write-TestVerdict -Pass 0 -Fail 1
        exit 1
    }
}

$runKey = Get-GhozttyRunKeyPath
Assert-RunKeyRedirected
$valueName = 'GhozttyAgent-debug'
if (Get-GhozttyAgentLineage) { $valueName = "GhozttyAgent-debug-$(Get-GhozttyAgentLineage)" }
$schemeKey = 'HKCU:\Software\Classes\ghoztty-debug\shell\open\command'
function Get-RunValue {
    try { (Get-ItemProperty -Path $runKey -Name $valueName -ErrorAction Stop).$valueName } catch { $null }
}
function Get-SchemeCommand {
    try { (Get-ItemProperty -Path $schemeKey -Name '(default)' -ErrorAction Stop).'(default)' } catch { $null }
}

$savedScheme = Get-SchemeCommand
$savedRun = Get-RunValue
$savedLocalAppData = $env:LOCALAPPDATA
$savedAutostart = $env:GHOZTTY_AGENT_AUTOSTART
$savedAgentBin = $env:GHOSTTY_LOCAL_AGENT_BIN
$seamVars = 'GHOZTTY_SETUP_ZIP_PATH', 'GHOZTTY_SETUP_SANDBOX', 'GHOZTTY_SETUP_LAUNCH', 'GHOZTTY_SETUP_CONFIRM', 'GHOZTTY_SETUP_REPORT_TIMEOUT_MS'

$work = Join-Path $env:TEMP "ghoztty-setupsbs-$PID"
$started = Get-Date
$lad = Join-Path $work 'lad'
$tag = "sbs$PID"
$regBase = "HKCU:\Software\Ghoztty-test\setup-$tag"
$arpKey = "$regBase\Uninstall\Ghoztty-Debug"
$envKey = "$regBase\Environment"
$sbsRoot = Join-Path $lad 'Programs\Ghoztty-Debug'
$appDir = Join-Path $sbsRoot 'app-9.9.9'
$lnk = Join-Path $lad 'Start Menu\Programs\Ghoztty (Debug).lnk'
New-Item -ItemType Directory -Force $lad | Out-Null

# The release ZIP, shaped like release-windows.yml's: one Ghoztty\ root.
$stage = Join-Path $work 'stage\Ghoztty'
New-Item -ItemType Directory -Force $stage | Out-Null
Copy-Item $Exe (Join-Path $stage 'ghoztty.exe') -Force
Copy-Item $Com (Join-Path $stage 'ghoztty.com') -Force
Copy-Item $AgentExe (Join-Path $stage 'ghoztty-agent.exe') -Force
$glDir = Join-Path $bin 'gl'
if (Test-Path $glDir) { Copy-Item $glDir (Join-Path $stage 'gl') -Recurse -Force }
$zip = Join-Path $work 'Ghoztty-portable-9.9.9-x64.zip'
Add-Type -AssemblyName System.IO.Compression.FileSystem
[IO.Compression.ZipFile]::CreateFromDirectory((Split-Path -Parent $stage), $zip, [IO.Compression.CompressionLevel]::Fastest, $false)

function Get-Log($file) {
    if (-not (Test-Path $file)) { return '' }
    try {
        $fs = [IO.File]::Open($file, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite)
        try { $sr = New-Object IO.StreamReader($fs); try { return $sr.ReadToEnd() } finally { $sr.Dispose() } }
        finally { $fs.Dispose() }
    } catch { return '' }
}

# persistence: n/a - this launches the setup and uninstall images, never the terminal.
# Run an image on the test desktop with the seams set, wait for it, and return
# its exit code (-1 when it did not finish).
function Invoke-SetupExe([string]$Image, [string]$Label, [hashtable]$Seams, [string[]]$Arguments = @(), [string]$LocalAppData = $lad, [int]$TimeoutMs = 120000) {
    $err = Join-Path $work "$Label.err.txt"
    $env:LOCALAPPDATA = $LocalAppData
    foreach ($k in $Seams.Keys) { Set-Item "env:$k" $Seams[$k] }
    try {
        $p = Start-OnTestDesktop -Exe $Image -Arguments $Arguments -StdErr $err
    } finally {
        foreach ($v in $seamVars) { Remove-Item "env:$v" -ErrorAction SilentlyContinue }
        $env:LOCALAPPDATA = $savedLocalAppData
    }
    $code = -1
    try {
        if ($p.Process -and $p.Process.WaitForExit($TimeoutMs)) { $code = [int64]$p.Process.ExitCode }
    } catch { }
    if ($code -eq -1) { try { Stop-Process -Id $p.Pid -Force -ErrorAction SilentlyContinue } catch { } }
    # Write-Host, not the pipeline: anything emitted here would become part of
    # the return value and every exit-code compare would test an array.
    Write-Host "  [$Label] exit $code"
    (Get-Log $err) -split "`r?`n" | Where-Object { $_ -match 'error|warn|refus|install|uninstall|ended' } |
        Select-Object -First 12 | ForEach-Object { Write-Host "    | $_" }
    return [int64]$code
}

function Get-RootProcs {
    # cleanslate-exempt: the sandbox kill, scoped to THIS run's $work, which is
    # outside the repo by design (the subject is a layout placed there).
    Get-CimInstance Win32_Process |
        Where-Object { $_.ExecutablePath -and $_.ExecutablePath.StartsWith($work, 'OrdinalIgnoreCase') }
}
function Stop-SandboxProcs {
    Get-RootProcs | ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
    $deadline = (Get-Date).AddSeconds(10)
    while ((Get-Date) -lt $deadline -and @(Get-RootProcs).Count -gt 0) { Start-Sleep -Milliseconds 200 }
}

function Get-RegValue($key, $name) {
    try { (Get-ItemProperty -Path $key -Name $name -ErrorAction Stop).$name } catch { $null }
}
function Test-PathHolds($value, $dir) {
    if (-not $value) { return $false }
    foreach ($e in ($value -split ';')) { if ($e.Trim().TrimEnd('\') -ieq $dir.TrimEnd('\')) { return $true } }
    return $false
}
function Get-FileHashHex($p) { if (Test-Path $p) { (Get-FileHash -Algorithm SHA256 $p).Hash } else { 'missing' } }

$env:GHOZTTY_AGENT_AUTOSTART = 'gate'
Remove-Item env:GHOSTTY_LOCAL_AGENT_BIN -ErrorAction SilentlyContinue
# A PATH value seeded with an entry that must survive the uninstall.
New-Item -Path $envKey -Force | Out-Null
Set-ItemProperty -Path $envKey -Name 'Path' -Value 'C:\keep-me;' -Type ExpandString
$td = New-TestDesktop
$installSeams = @{ GHOZTTY_SETUP_ZIP_PATH = $zip; GHOZTTY_SETUP_SANDBOX = $tag; GHOZTTY_SETUP_LAUNCH = '0'; GHOZTTY_SETUP_REPORT_TIMEOUT_MS = '5000' }

try {
    # ------------------------------------------------------------------ A
    "A: install"
    $codeA = Invoke-SetupExe -Image $Setup -Label 'a' -Seams $installSeams
    Assert 'A1 setup exits 0' ($codeA -eq 0) "exit $codeA"
    $guiHash = Get-FileHashHex $LauncherExe
    $conHash = Get-FileHashHex $LauncherCom
    Assert 'A2 root ghoztty.exe and ghoztty-agent.exe are the GUI launcher' (
        (Get-FileHashHex (Join-Path $sbsRoot 'ghoztty.exe')) -eq $guiHash -and
        (Get-FileHashHex (Join-Path $sbsRoot 'ghoztty-agent.exe')) -eq $guiHash)
    Assert 'A3 root ghoztty.com is the console launcher' ((Get-FileHashHex (Join-Path $sbsRoot 'ghoztty.com')) -eq $conHash)
    Assert 'A4 uninstall.exe sits at the root' ((Get-Item (Join-Path $sbsRoot 'uninstall.exe') -ErrorAction SilentlyContinue).Length -gt 0)
    $cur = try { (Get-Content -Raw (Join-Path $sbsRoot 'current.json') | ConvertFrom-Json).version } catch { $null }
    Assert 'A5 current.json names 9.9.9' ($cur -eq '9.9.9') "got: $cur"
    Assert 'A6 app-9.9.9 holds this build''s app' ((Get-FileHashHex (Join-Path $appDir 'ghoztty.exe')) -eq (Get-FileHashHex $Exe))
    $target = $null
    if (Test-Path $lnk) { $target = (New-Object -ComObject WScript.Shell).CreateShortcut($lnk).TargetPath }
    Assert 'A7 the Start-menu shortcut targets the root launcher' ($target -ieq (Join-Path $sbsRoot 'ghoztty.exe')) "got: $target"
    $pathA = Get-RegValue $envKey 'Path'
    Assert 'A8 PATH holds the root and keeps what was there' ((Test-PathHolds $pathA $sbsRoot) -and (Test-PathHolds $pathA 'C:\keep-me')) "got: $pathA"
    Assert 'A9 Apps and Features: name, version, location' (
        (Get-RegValue $arpKey 'DisplayName') -eq 'Ghoztty (Debug)' -and
        (Get-RegValue $arpKey 'DisplayVersion') -eq '9.9.9' -and
        (Get-RegValue $arpKey 'InstallLocation') -ieq $sbsRoot) "got: $(Get-RegValue $arpKey 'DisplayName') / $(Get-RegValue $arpKey 'DisplayVersion') / $(Get-RegValue $arpKey 'InstallLocation')"
    $un = Get-RegValue $arpKey 'UninstallString'
    Assert 'A10 Apps and Features uninstalls through the root uninstall.exe' ($un -ieq "`"$(Join-Path $sbsRoot 'uninstall.exe')`" --uninstall") "got: $un"

    # ------------------------------------------------------------------ B
    "B: launch through the shortcut's target"
    Remove-ItemProperty -Path $runKey -Name $valueName -ErrorAction SilentlyContinue
    if (Test-Path $schemeKey) { Set-ItemProperty -Path $schemeKey -Name '(default)' -Value '' }
    $state = Join-Path $work 'state'
    New-Item -ItemType Directory -Force (Get-GhozttyAgentStateDir -Root $state) | Out-Null
    $env:LOCALAPPDATA = $state
    # persistence: on (default) - the agent Run value is written when the agent
    # connection engages, and this launch has its own empty LOCALAPPDATA.
    try { $launched = Start-OnTestDesktop -Exe $target -Arguments @('--title=t4157') } finally { $env:LOCALAPPDATA = $savedLocalAppData }
    $app = $null; $run = $null; $scheme = $null
    $deadline = (Get-Date).AddSeconds(40)
    while ((Get-Date) -lt $deadline) {
        if (-not $app) { $app = Get-RootProcs | Where-Object { $_.ExecutablePath -ieq (Join-Path $appDir 'ghoztty.exe') } | Select-Object -First 1 }
        if (-not $run) { $run = Get-RunValue }
        if (-not $scheme) { $v = Get-SchemeCommand; if ($v -and $v.StartsWith("`"$work", 'OrdinalIgnoreCase')) { $scheme = $v } }
        if ($app -and $run -and $scheme) { break }
        Start-Sleep -Milliseconds 500
    }
    Assert 'B1 the shortcut starts the app out of app-9.9.9' ($null -ne $app)
    Assert 'B2 the agent Run value names the root launcher' ($run -like "`"$(Join-Path $sbsRoot 'ghoztty-agent.exe')`" *") "got: $run"
    Assert 'B3 the ghoztty-debug:// handler names the root launcher' ($scheme -eq "`"$(Join-Path $sbsRoot 'ghoztty.exe')`" `"%1`"") "got: $scheme"

    # ------------------------------------------------------------------ C
    "C: setup again over the running install"
    $codeC = Invoke-SetupExe -Image $Setup -Label 'c' -Seams $installSeams
    Assert 'C1 a re-run over a running install exits 0' ($codeC -eq 0) "exit $codeC"
    Assert 'C2 the root launcher is still the launcher' ((Get-FileHashHex (Join-Path $sbsRoot 'ghoztty.exe')) -eq $guiHash)
    Assert 'C3 the app is still running' (@(Get-RootProcs | Where-Object { $_.ExecutablePath -ieq (Join-Path $appDir 'ghoztty.exe') }).Count -gt 0)

    # ------------------------------------------------------------------ D
    "D: uninstall, answered no, while Ghoztty runs"
    $uninstaller = Join-Path $sbsRoot 'uninstall.exe'
    $codeD = Invoke-SetupExe -Image $uninstaller -Label 'd' -Seams @{ GHOZTTY_SETUP_SANDBOX = $tag; GHOZTTY_SETUP_CONFIRM = 'no' } -Arguments @('--uninstall')
    Assert 'D1 a declined uninstall exits 1602' ($codeD -eq 1602) "exit $codeD"
    Assert 'D2 ...and changes nothing' (
        (Test-Path (Join-Path $appDir 'ghoztty.exe')) -and (Test-Path $uninstaller) -and (Test-Path $lnk) -and
        (Get-RegValue $arpKey 'DisplayName') -and @(Get-RootProcs).Count -gt 0)

    # ------------------------------------------------------------------ E
    "E: uninstall, answered yes"
    $codeE = Invoke-SetupExe -Image $uninstaller -Label 'e' -Seams @{ GHOZTTY_SETUP_SANDBOX = $tag; GHOZTTY_SETUP_CONFIRM = 'yes' } -Arguments @('--uninstall')
    Assert 'E1 uninstall exits 0' ($codeE -eq 0) "exit $codeE"
    $left = @(Get-RootProcs | Where-Object { $_.ExecutablePath.StartsWith($sbsRoot, 'OrdinalIgnoreCase') })
    Assert 'E2 nothing runs from the root any more' ($left.Count -eq 0) "left: $(($left | ForEach-Object ExecutablePath) -join ', ')"
    Assert 'E3 the root is gone' (-not (Test-Path $sbsRoot))
    Assert 'E4 the shortcut is gone' (-not (Test-Path $lnk))
    $pathE = Get-RegValue $envKey 'Path'
    Assert 'E5 PATH no longer holds the root, and keeps the rest' ((-not (Test-PathHolds $pathE $sbsRoot)) -and (Test-PathHolds $pathE 'C:\keep-me')) "got: $pathE"
    Assert 'E6 the Apps and Features entry is gone' (-not (Test-Path $arpKey))
    Assert 'E7 the Run value naming the root is gone' ($null -eq (Get-RunValue)) "got: $(Get-RunValue)"
    $schemeE = Get-SchemeCommand
    Assert 'E8 no ghoztty-debug:// handler names the root' (-not ($schemeE -and $schemeE.StartsWith("`"$sbsRoot", 'OrdinalIgnoreCase'))) "got: $schemeE"

    # ------------------------------------------------------------------ F
    "F: a root holding a non-side-by-side Ghoztty no product claims is refused"
    $ladF = Join-Path $work 'ladF'
    $rootF = Join-Path $ladF 'Programs\Ghoztty-Debug'
    New-Item -ItemType Directory -Force $rootF | Out-Null
    [IO.File]::WriteAllText((Join-Path $rootF 'ghoztty.exe'), 'MSI-installed app')
    $codeF = Invoke-SetupExe -Image $Setup -Label 'f' -Seams $installSeams -LocalAppData $ladF
    Assert 'F1 setup refuses with 1603' ($codeF -eq 1603) "exit $codeF"
    Assert 'F2 ...and leaves that install untouched' (
        ([IO.File]::ReadAllText((Join-Path $rootF 'ghoztty.exe')) -eq 'MSI-installed app') -and
        -not (Test-Path (Join-Path $rootF 'uninstall.exe')) -and -not (Test-Path (Join-Path $rootF 'current.json')))

    # ------------------------------------------------------------------ G
    # T4162: the release builds the setup with the ZIP EMBEDDED
    # (`zig build setup -Dsetup-zip=<zip>`), not the GHOZTTY_SETUP_ZIP_PATH
    # seam A-F use. Same build, same layout: the release only differs in mode.
    "G: a setup with the release ZIP embedded installs and uninstalls with no ZIP seam"
    if (-not $env:ZIG_GLOBAL_CACHE_DIR) { $env:ZIG_GLOBAL_CACHE_DIR = (Split-Path -Qualifier $repo) + '\zig-global-cache' }
    $gPrefix = Join-Path $work 'gprefix'
    $gLog = Join-Path $work 'g-build.log'
    Push-Location $repo
    try {
        & zig build setup -Dapp-runtime=win32 -Doptimize=Debug "-Dsetup-zip=$zip" --prefix $gPrefix 2>&1 |
            ForEach-Object { $_.ToString() } | Set-Content -LiteralPath $gLog -Encoding UTF8
        $gRc = $LASTEXITCODE
    } finally { Pop-Location }
    $gSetup = Join-Path $gPrefix 'bin\ghoztty-setup.exe'
    $gTail = (Get-Content -LiteralPath $gLog -ErrorAction SilentlyContinue | Select-Object -Last 6) -join ' | '
    Assert 'G1 zig build setup -Dsetup-zip builds the setup' ($gRc -eq 0 -and (Test-Path $gSetup)) "rc=$gRc $gTail"
    $ladG = Join-Path $work 'ladG'
    $rootG = Join-Path $ladG 'Programs\Ghoztty-Debug'
    $lnkG = Join-Path $ladG 'Start Menu\Programs\Ghoztty (Debug).lnk'
    New-Item -ItemType Directory -Force $ladG | Out-Null
    $gSeams = @{ GHOZTTY_SETUP_SANDBOX = $tag; GHOZTTY_SETUP_LAUNCH = '0'; GHOZTTY_SETUP_REPORT_TIMEOUT_MS = '5000' }
    $codeG = -1
    if (Test-Path $gSetup) { $codeG = Invoke-SetupExe -Image $gSetup -Label 'g' -Seams $gSeams -LocalAppData $ladG }
    Assert 'G2 the embedded setup exits 0' ($codeG -eq 0) "exit $codeG"
    $curG = try { (Get-Content -Raw (Join-Path $rootG 'current.json') | ConvertFrom-Json).version } catch { $null }
    Assert 'G3 current.json names the version read off the embedded ZIP''s name (9.9.9)' ($curG -eq '9.9.9') "got: $curG"
    Assert 'G4 app-9.9.9 holds this build''s app and the root holds the launcher' (
        (Get-FileHashHex (Join-Path $rootG 'app-9.9.9\ghoztty.exe')) -eq (Get-FileHashHex $Exe) -and
        (Get-FileHashHex (Join-Path $rootG 'ghoztty.exe')) -eq $guiHash)
    Assert 'G5 Apps and Features names 9.9.9 at this root' (
        (Get-RegValue $arpKey 'DisplayVersion') -eq '9.9.9' -and (Get-RegValue $arpKey 'InstallLocation') -ieq $rootG)
    $codeG2 = -1
    $unG = Join-Path $rootG 'uninstall.exe'
    if (Test-Path $unG) {
        $codeG2 = Invoke-SetupExe -Image $unG -Label 'g-un' -Seams @{ GHOZTTY_SETUP_SANDBOX = $tag; GHOZTTY_SETUP_CONFIRM = 'yes' } -Arguments @('--uninstall') -LocalAppData $ladG
    }
    Assert 'G6 its uninstall exits 0 and takes the root, shortcut and Apps and Features entry' (
        $codeG2 -eq 0 -and -not (Test-Path $rootG) -and -not (Test-Path $lnkG) -and -not (Test-Path $arpKey)) "exit $codeG2"
}
catch {
    # An unwind is a red run, never a quiet one that still reaches a verdict.
    "  FAIL the body ran to its end - $_"
    $script:failures++
}
finally {
    Stop-SandboxProcs
    Remove-TestDesktop | Out-Null
    Remove-ItemProperty -Path $runKey -Name $valueName -ErrorAction SilentlyContinue
    if ($null -ne $savedRun) { Set-ItemProperty -Path $runKey -Name $valueName -Value $savedRun }
    $nowScheme = Get-SchemeCommand
    if ($null -ne $savedScheme) {
        if (-not (Test-Path $schemeKey)) { New-Item -Path $schemeKey -Force | Out-Null }
        Set-ItemProperty -Path $schemeKey -Name '(default)' -Value $savedScheme
    } elseif ($nowScheme -and $nowScheme.StartsWith("`"$work", 'OrdinalIgnoreCase')) {
        Remove-Item -Path 'HKCU:\Software\Classes\ghoztty-debug' -Recurse -Force -ErrorAction SilentlyContinue
    }
    Remove-Item -Path $regBase -Recurse -Force -ErrorAction SilentlyContinue
    foreach ($v in $seamVars) { Remove-Item "env:$v" -ErrorAction SilentlyContinue }
    $env:LOCALAPPDATA = $savedLocalAppData
    if ($null -ne $savedAutostart) { $env:GHOZTTY_AGENT_AUTOSTART = $savedAutostart }
    else { Remove-Item env:GHOZTTY_AGENT_AUTOSTART -ErrorAction SilentlyContinue }
    if ($null -ne $savedAgentBin) { $env:GHOSTTY_LOCAL_AGENT_BIN = $savedAgentBin }
    Remove-Item -Recurse -Force $work -ErrorAction SilentlyContinue
    # The uninstaller moves its own running image into %TEMP% to free the root;
    # this run's copies are the ones written since it started.
    Get-ChildItem (Join-Path $env:TEMP 'ghoztty-uninstall-*.exe') -ErrorAction SilentlyContinue |
        Where-Object { $_.LastWriteTime -ge $started.AddMinutes(-1) } | Remove-Item -Force -ErrorAction SilentlyContinue
}

Complete-TestBody
if ($script:failures -eq 0) {
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $repo 'scripts\guard-due.ps1') `
        update -Guard setup-sbs -Repo $repo 2>&1 | ForEach-Object { "  $_" }
}

""
Write-TestVerdict -Pass $script:passes -Fail $script:failures
