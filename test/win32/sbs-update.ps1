# T4155 acceptance (T4088 step 2b): the app takes an update by the
# side-by-side path when it runs from <root>\app-<v>\.
#
# The defect it closes: T4118 landed the install step (update_sbs.apply) with
# no caller but a debug variable, so no update could take the side-by-side
# path. Now, from an app-<v> folder, the update check picks the release's
# PORTABLE ZIP (not the MSI), the download is refused unless its SHA-256 is the
# asset's published digest, apply runs on a worker while the app keeps
# running, and the app quits for a relaunch through <root>\ghoztty.exe (the
# T4117 launcher), which starts the new folder. The pure decisions (mode, asset
# pick, digest parse/check) are unit-tested in src\apprt\win32\update_sbs.zig.
#
# Every launch runs out of a sandbox root under %TEMP% (never an install
# location), on the background test desktop, against a canned file:// feed.
# msiexec is never run (no MSI is ever armed here; section E only stages one).
#
# Sections:
#   A  idle, persistence on: ZIP chosen, digest checked, installed beside the
#      running version, current.json flipped, the app quits and the launcher
#      reopens it out of app-9.9.9
#   B  a ZIP whose hash is not the published digest is refused; nothing staged
#   C  a release with no digest is refused; nothing staged
#   D  a payload missing an image (correct digest) fails the apply: the app
#      stays up, the old version stays current, the menu row says it failed
#   E  GHOZTTY_UPDATE_MODE=msi from the same root takes the MSI
#   F  a flat copy (not in app-<v>) is a portable copy now and takes the ZIP too
#   G  a ZIP already staged installs at launch, before any window
#   H  T4704: a clicked install while another program has an unpacked file open:
#      the app's own dialog names that program, nothing changes, and a second
#      click - no restart - lands once the file is free
#
#   powershell -NoProfile -File test\win32\sbs-update.ps1
param([string]$ExePath)

. (Join-Path $PSScriptRoot 'lib\CleanSlate.ps1')
$env:GHOZTTY_NO_STARTUP_ESCAPE = '1'
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'lib\Isolation.ps1')
. (Join-Path $PSScriptRoot 'lib\TestDesktop.ps1')
. (Join-Path $PSScriptRoot 'lib\TestScore.ps1')
. (Join-Path $PSScriptRoot 'lib\HarnessLeak.ps1')
[void](Set-GhozttyTestIsolation -Tag 't4155' -ReleaseSandbox)
$repo = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
$exe = Join-Path $repo 'zig-out\bin\ghoztty.exe'
if ($ExePath) { $exe = $ExePath }
$bin = Split-Path $exe -Parent
$com = Join-Path $bin 'ghoztty.com'
$agent = Join-Path $bin 'ghoztty-agent.exe'
$launcherGui = Join-Path $bin 'ghoztty-launcher.exe'
$launcherCon = Join-Path $bin 'ghoztty-launcher.com'
foreach ($p in @($exe, $com, $agent, $launcherGui, $launcherCon)) {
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
$work = Join-Path $env:TEMP "ghoztty-t4155-$PID"
Remove-Item -Recurse -Force $work -ErrorAction SilentlyContinue
New-Item -ItemType Directory -Force $work | Out-Null
$root = Join-Path $work 'root'
$oldDir = Join-Path $root 'app-1.0.0'
$newDir = Join-Path $root 'app-9.9.9'
$flat = Join-Path $work 'flat'
New-Item -ItemType Directory -Force $oldDir, $flat | Out-Null
Copy-Item $exe (Join-Path $oldDir 'ghoztty.exe') -Force
Copy-Item $com (Join-Path $oldDir 'ghoztty.com') -Force
Copy-Item $agent (Join-Path $oldDir 'ghoztty-agent.exe') -Force
Copy-Item $launcherGui (Join-Path $root 'ghoztty.exe') -Force
Copy-Item $launcherCon (Join-Path $root 'ghoztty.com') -Force
Copy-Item $exe (Join-Path $flat 'ghoztty.exe') -Force
$currentFile = Join-Path $root 'current.json'
$currentOld = '{"version":"1.0.0"}' + "`n"
[IO.File]::WriteAllText($currentFile, $currentOld)
# Anything left running out of the sandbox is reaped when this shell exits.
Register-HarnessGhozttyRoot -Root $work | Out-Null
# A debug build registers ghoztty-debug:// wherever it runs (T2195); not here.
$savedScheme = $env:GHOZTTY_URL_SCHEME
if (-not $env:GHOZTTY_URL_SCHEME) { $env:GHOZTTY_URL_SCHEME = 'off' }

$staging = Join-Path $env:LOCALAPPDATA 'ghoztty\updates-debug'
$attemptFile = Join-Path $env:LOCALAPPDATA 'ghoztty\update-auto-apply-debug.txt'
$offerFile = Join-Path $env:LOCALAPPDATA 'ghoztty\update-offer-debug.txt'
$relaunchMarker = Join-Path $env:LOCALAPPDATA 'ghoztty\update-relaunch-debug.marker'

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

# The real build as the new version, so the relaunch is a real app.
$zipGood = Join-Path $assetDir 'Ghoztty-portable-9.9.9-x64.zip'
New-Zip $zipGood @{ 'Ghoztty/ghoztty.exe' = $exe; 'Ghoztty/ghoztty.com' = $com; 'Ghoztty/ghoztty-agent.exe' = $agent }
# Same name, missing the agent: the apply must refuse it (section D).
# (Still under /download/win-v9.9.9/: an asset URL outside its own release's
# folder is not picked at all, which is findZipAsset's self-check.)
$brokenDir = Join-Path $work 'broken\download\win-v9.9.9'
New-Item -ItemType Directory -Force $brokenDir | Out-Null
$zipBroken = Join-Path $brokenDir 'Ghoztty-portable-9.9.9-x64.zip'
New-Zip $zipBroken @{ 'Ghoztty/ghoztty.exe' = $exe; 'Ghoztty/ghoztty.com' = $com }
# An MSI beside it in the same release, to prove which one was taken.
$msiPath = Join-Path $assetDir 'Ghoztty-9.9.9-x64.msi'
$mbytes = New-Object byte[] 8192
[Array]::Copy([byte[]](0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1), $mbytes, 8)
[IO.File]::WriteAllBytes($msiPath, $mbytes)

function New-Feed([string]$Name, [string]$Zip, $Digest) {
    $d = if ($null -eq $Digest) { '' } else { ',"digest":"' + $Digest + '"' }
    $json = '[{"tag_name":"win-v9.9.9","assets":[' +
        '{"name":"Ghoztty-9.9.9-x64.msi","browser_download_url":"' + (ConvertTo-FileUrl $msiPath) + '","digest":"' + (Get-Digest $msiPath) + '"},' +
        '{"name":"Ghoztty-portable-9.9.9-x64.zip","browser_download_url":"' + (ConvertTo-FileUrl $Zip) + '"' + $d + '}]}]'
    $p = Join-Path $work "$Name.json"
    [IO.File]::WriteAllText($p, $json)
    return (ConvertTo-FileUrl $p)
}
$feedGood = New-Feed 'feed-good' $zipGood (Get-Digest $zipGood)
$feedWrong = New-Feed 'feed-wrong' $zipGood ('sha256:' + ('0' * 64))
$feedNone = New-Feed 'feed-none' $zipGood $null
$feedBroken = New-Feed 'feed-broken' $zipBroken (Get-Digest $zipBroken)
$stagedZip = Join-Path $staging 'Ghoztty-portable-9.9.9-x64.zip'
$stagedMsi = Join-Path $staging 'Ghoztty-9.9.9-x64.msi'

function Reset-State {
    [void](Stop-HarnessGhoztty -Root $work)
    foreach ($f in @($attemptFile, $offerFile, $relaunchMarker, (Join-Path $env:LOCALAPPDATA 'ghoztty\update_check_at'))) {
        Remove-Item $f -Force -ErrorAction SilentlyContinue
    }
    if (Test-Path $staging) { Remove-Item -Recurse -Force $staging -ErrorAction SilentlyContinue }
    foreach ($d in @($newDir, "$newDir.partial")) {
        if (Test-Path $d) { Remove-Item -Recurse -Force $d -ErrorAction SilentlyContinue }
    }
    [IO.File]::WriteAllText($currentFile, $currentOld)
}

function Get-RunningFrom([string]$Dir) {
    $like = (Join-Path $Dir '*').ToLowerInvariant()
    return @(Get-CimInstance Win32_Process -Filter "Name='ghoztty.exe'" -ErrorAction SilentlyContinue |
        Where-Object { $_.ExecutablePath -and $_.ExecutablePath.ToLowerInvariant() -like $like })
}

# One launch of $App on the test desktop. Returns its stderr, whether it exited
# ON ITS OWN inside $WatchSecs, and which ghoztty.exe images were running out
# of app-9.9.9 afterwards (the relaunch).
function Invoke-Case {
    param(
        [string]$Label,
        [string]$App = (Join-Path $oldDir 'ghoztty.exe'),
        [hashtable]$Env = @{},
        [string[]]$AppArgs = @('--session-persistence=true'),
        [int]$WatchSecs = 20,
        [string]$Feed = $feedGood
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
        # The guard waits for the exit, then the launcher starts the new folder.
        $deadline = (Get-Date).AddSeconds(15)
        do {
            Start-Sleep -Milliseconds 500
            $relaunched = @(Get-RunningFrom $newDir)
        } while ($relaunched.Count -eq 0 -and (Get-Date) -lt $deadline)
    }
    [void](Stop-HarnessGhoztty -Root $work)
    # Shared: a process killed a moment ago can still have its log open.
    $log = ''
    if (Test-Path $errFile) {
        $rs = New-Object IO.StreamReader([IO.File]::Open($errFile, 'Open', 'Read', 'ReadWrite,Delete'))
        try { $log = $rs.ReadToEnd() } finally { $rs.Dispose() }
    }
    return [pscustomobject]@{ Log = $log; Exited = $exited; Relaunched = $relaunched.Count }
}

function Get-Current { return [IO.File]::ReadAllText($currentFile) }
function Test-NewComplete {
    foreach ($i in @('ghoztty.exe', 'ghoztty.com', 'ghoztty-agent.exe')) {
        $f = Join-Path $newDir $i
        if (-not (Test-Path $f) -or (Get-Item $f).Length -eq 0) { return $false }
    }
    return $true
}

# -- A. the whole path, with nobody clicking anything -----------------------
# (No top-level try: an unwind must not skip to the verdict. A throw still
# reaps the sandbox through Register-HarnessGhozttyRoot above.)
if ($true) {
    Reset-State
    $a = Invoke-Case -Label 'idle' -WatchSecs 60
    Assert ($a.Log -match 'update available \(automatic\): .*latest=win-v9\.9\.9 msi=file:///.*Ghoztty-portable-9\.9\.9-x64\.zip') 'A: from app-1.0.0 the update check chose the portable ZIP, not the MSI'
    Assert ($a.Log -match 'sha256 matches the published digest') 'A: the download was checked against the published digest'
    Assert ($a.Log -match 'update staged for win-v9\.9\.9') 'A: the ZIP was staged'
    Assert ($a.Log -match 'side-by-side install of win-v9\.9\.9 starting into') 'A: the side-by-side install started on its own'
    Assert ($a.Log -match 'sbs apply: installed app-9\.9\.9 and made it current') 'A: app-9.9.9 was installed and made current'
    Assert ($a.Log -match 'relaunch guard: ARMED .*purpose=update_relaunch; relaunches .*\\root\\ghoztty\.exe') 'A: the relaunch goes through the root launcher'
    Assert ($a.Log -match 'quitting to relaunch through') 'A: the app quit for the relaunch'
    Assert ($a.Log -notmatch 'update apply: ARMED') 'A: msiexec''s applier was never armed'
    Assert $a.Exited 'A: the app closed itself'
    Assert (Test-NewComplete) 'A: app-9.9.9 holds all three images'
    Assert ((Get-Current) -match '^\{"version":"9\.9\.9","previous":"1\.0\.0"\}') "A: current.json names 9.9.9 with 1.0.0 as previous ($((Get-Current).Trim()))"
    Assert (Test-Path (Join-Path $oldDir 'ghoztty.exe')) 'A: the old version is untouched'
    Assert ($a.Relaunched -ge 1) "A: the launcher reopened the app out of app-9.9.9 ($($a.Relaunched) process(es))"
    Assert (-not (Test-Path $relaunchMarker)) 'A: the relaunch guard cleared its marker'

    # -- B. a ZIP that is not what the release published --------------------
    Reset-State
    $b = Invoke-Case -Label 'wrong-digest' -Feed $feedWrong -WatchSecs 12
    Assert ($b.Log -match 'REFUSED: DigestMismatch') 'B: a hash that is not the published digest is refused'
    Assert (-not (Test-Path $stagedZip)) 'B: nothing was staged'
    Assert (-not $b.Exited) 'B: the app stayed up'
    Assert ((-not (Test-Path $newDir)) -and ((Get-Current) -eq $currentOld)) 'B: nothing installed; 1.0.0 is still current'

    # -- C. a release with no digest ----------------------------------------
    Reset-State
    $c = Invoke-Case -Label 'no-digest' -Feed $feedNone -WatchSecs 12
    Assert ($c.Log -match 'REFUSED: NoDigest') 'C: a ZIP with no published digest is refused'
    Assert (-not (Test-Path $stagedZip)) 'C: nothing was staged'
    Assert ((-not $c.Exited) -and ((Get-Current) -eq $currentOld)) 'C: the app stayed up on 1.0.0'

    # -- D. the apply itself fails ------------------------------------------
    Reset-State
    $d = Invoke-Case -Label 'broken' -Feed $feedBroken -WatchSecs 15
    Assert ($d.Log -match 'sha256 matches the published digest') 'D: the broken package passed its digest (it is what was published)'
    Assert ($d.Log -match 'the payload is missing ghoztty-agent\.exe') 'D: the apply refused a payload missing the agent'
    Assert ($d.Log -match 'side-by-side install of win-v9\.9\.9 FAILED \(IncompletePayload\)') 'D: the failure was reported'
    Assert ($d.Log -match 'the install row now says the last try failed') 'D: the menu row says the last try failed'
    Assert (-not $d.Exited) 'D: the app never closed'
    Assert ((-not (Test-Path (Join-Path $newDir 'ghoztty.exe'))) -and ((Get-Current) -eq $currentOld)) 'D: 1.0.0 is still current'

    # -- E. GHOZTTY_UPDATE_MODE=msi ----------------------------------------
    Reset-State
    $e = Invoke-Case -Label 'mode-msi' -Env @{ GHOZTTY_UPDATE_MODE = 'msi'; GHOZTTY_UPDATE_AUTO_APPLY = $null } -WatchSecs 10
    Assert ($e.Log -match 'latest=win-v9\.9\.9 msi=file:///.*Ghoztty-9\.9\.9-x64\.msi') 'E: GHOZTTY_UPDATE_MODE=msi takes the MSI from a side-by-side root'
    Assert ((Test-Path $stagedMsi) -and -not (Test-Path $stagedZip)) 'E: the MSI was staged, the ZIP was not'

    # -- F. a flat copy is portable (T3403) --------------------------------
    # Its own conversion is test\win32\portable-update.ps1; build output's
    # MSI path is that script's negative control. Auto-install is off here,
    # so this only stages.
    Reset-State
    $f = Invoke-Case -Label 'flat' -App (Join-Path $flat 'ghoztty.exe') -Env @{ GHOZTTY_UPDATE_AUTO_APPLY = $null } -WatchSecs 10
    Assert ($f.Log -match 'latest=win-v9\.9\.9 msi=file:///.*Ghoztty-portable-9\.9\.9-x64\.zip') 'F: a flat portable copy takes the portable ZIP (T3403)'
    Assert ((Test-Path $stagedZip) -and -not (Test-Path $stagedMsi)) 'F: the ZIP was staged, the MSI was not'

    # -- G. staged before, installed at launch -----------------------------
    Reset-State
    $pre = Invoke-Case -Label 'stage-only' -Env @{ GHOZTTY_UPDATE_AUTO_APPLY = $null } -AppArgs @('--session-persistence=false') -WatchSecs 10
    Assert ((Test-Path $stagedZip) -and -not $pre.Exited) 'G: with auto-install off the ZIP is staged and just sits there'
    # No feed (the install must beat the network check), so lift the
    # isolation's kill switch for this one launch, as update-auto-apply F does.
    $g = Invoke-Case -Label 'launch' -Env @{ GHOZTTY_UPDATE_IDLE_MS = '1'; GHOZTTY_UPDATE_URL = $null; GHOZTTY_AUTO_UPDATE = $null } -AppArgs @('--session-persistence=false') -WatchSecs 30
    Assert ($g.Log -match 'restored pending update offer win-v9\.9\.9 .*staged=true') 'G: the launch kept the staged ZIP'
    Assert ($g.Log -match 'side-by-side install done at launch') 'G: it installed at launch'
    Assert ($g.Log -notmatch 'update available') 'G: before the network check went out'
    Assert $g.Exited 'G: the process ended for the relaunch'
    Assert ((Get-Current) -match '"version":"9\.9\.9"') 'G: 9.9.9 is current'
    Assert ($g.Relaunched -ge 1) "G: and the launcher reopened it out of app-9.9.9 ($($g.Relaunched) process(es))"

    # -- H. another program has the new files open, and a person clicked ----
    Reset-State
    $hLog = Join-Path $work 'held.err.txt'
    function Wait-Until([scriptblock]$Test, [int]$TimeoutMs = 20000) {
        for ($t = 0; $t -lt $TimeoutMs; $t += 200) {
            $v = & $Test
            if ($v) { return $v }
            Start-Sleep -Milliseconds 200
        }
        return $null
    }
    function Test-HeldLog([string]$Pattern) {
        return ((Test-Path $hLog) -and ([string](Get-Content -LiteralPath $hLog -Raw -ErrorAction SilentlyContinue) -match $Pattern))
    }
    function Wait-Dialog([string]$Title) {
        return (Wait-Until { @(Get-TestWindows -ProcessId $h.Pid -Class 'GhozttyConfirmDialog') |
                    Where-Object { (Get-TestWindowText -Window ([IntPtr]$_.Hwnd)) -eq $Title } | Select-Object -First 1 })
    }
    function Invoke-DialogButton($Dialog, [string]$Label) {
        $b = @(Get-TestChildWindows -Window ([IntPtr]$Dialog.Hwnd) -Class 'Button') |
            Where-Object { (Get-TestControlText -Control ([IntPtr]$_.Hwnd)) -eq $Label } | Select-Object -First 1
        if ($b) { [void](Send-TestControlClick -Control ([IntPtr]$b.Hwnd)) }
        return [bool]$b
    }
    # The balloon's click (as update-arm-failure.ps1), then "Install and Restart".
    function Invoke-InstallClick {
        $msg = Find-TestMessageWindow -ProcessId $h.Pid
        if (-not (Send-TestRawMessage -Window $msg -Message ([uint32]0x8003) -WParam ([IntPtr]2) -LParam ([IntPtr]0x0405))) { return $false }
        $d = Wait-Dialog 'Update Ghoztty'
        return ($null -ne $d -and (Invoke-DialogButton $d 'Install and Restart'))
    }
    $hEnv = @{ GHOZTTY_UPDATE_URL = $feedGood; GHOZTTY_UPDATE_AUTO_APPLY = $null; GHOZTTY_UPDATE_MODE = $null; GHOZTTY_SBS_WAIT_MS = '1000' }
    $hSaved = @{}
    foreach ($k in $hEnv.Keys) {
        $hSaved[$k] = [Environment]::GetEnvironmentVariable($k, 'Process')
        [Environment]::SetEnvironmentVariable($k, $hEnv[$k], 'Process')
    }
    try { $h = Start-OnTestDesktop -Exe (Join-Path $oldDir 'ghoztty.exe') -Arguments @('--session-persistence=false') -StdErr $hLog }
    finally { foreach ($k in $hSaved.Keys) { [Environment]::SetEnvironmentVariable($k, $hSaved[$k], 'Process') } }
    Assert ([bool](Wait-Until { Test-HeldLog 'update staged for win-v9\.9\.9' })) 'H: the ZIP was staged'

    # The payload as an earlier try leaves it, so the reader is certainly in it.
    $kept = "$newDir.partial\Ghoztty"
    New-Item -ItemType Directory -Force $kept | Out-Null
    foreach ($i in @($exe, $com, $agent)) { Copy-Item $i $kept -Force }
    $zi = Get-Item $stagedZip
    $ns = ($zi.LastWriteTimeUtc.Ticks - 621355968000000000) * 100
    [IO.File]::WriteAllText("$newDir.partial\payload.ready", "$($zi.Length) $ns Ghoztty`n")
    $stop = Join-Path $work 'reader.stop'
    $held = Join-Path $work 'reader.held'
    $readerPs = Join-Path $work 'reader.ps1'
    [IO.File]::WriteAllText($readerPs, @'
param([string]$Target, [string]$Held, [string]$Stop)
$f = [IO.File]::Open($Target, 'Open', 'Read', 'ReadWrite,Delete')
[IO.File]::WriteAllText($Held, 'x')
for ($i = 0; $i -lt 3000 -and -not (Test-Path $Stop); $i++) { Start-Sleep -Milliseconds 20 }
$f.Dispose()
'@)
    $reader = Start-Process powershell -WindowStyle Hidden -PassThru -ArgumentList ('-NoProfile -ExecutionPolicy Bypass -File "{0}" -Target "{1}" -Held "{2}" -Stop "{3}"' -f $readerPs, (Join-Path $kept 'ghoztty.exe'), $held, $stop)
    Assert ([bool](Wait-Until { Test-Path $held })) 'H: another program has the new ghoztty.exe open'

    Assert (Invoke-InstallClick) 'H: "Install and Restart" was clicked'
    $dlg = Wait-Dialog 'Ghoztty could not start the update'
    Assert ($null -ne $dlg) 'H: the app answered in its own dialog'
    $body = if ($dlg) { (@(Get-TestChildWindows -Window ([IntPtr]$dlg.Hwnd) -Class 'Static') | ForEach-Object { Get-TestControlText -Control ([IntPtr]$_.Hwnd) }) -join "`n" } else { '' }
    Assert ($body -match "PowerShell[^\r\n]* had the update's files open") "H: it names the program that had the files open ($($body -replace '\s+', ' '))"
    Assert ($body -notmatch 'earlier update') 'H: it does not blame an earlier update'
    Assert ($body -match '\(Error: UpdateFilesHeld\)') 'H: it carries the error for a bug report'
    Assert ((-not $h.Process.HasExited) -and ((Get-Current) -eq $currentOld) -and -not (Test-Path $newDir)) 'H: the app is up and 1.0.0 is still current'
    if ($dlg) { [void](Invoke-DialogButton $dlg 'Close') }

    [IO.File]::WriteAllText($stop, 'x')
    [void]$reader.WaitForExit(10000)
    Assert (Invoke-InstallClick) 'H: clicked again, without restarting the app'
    Assert ($h.Process.WaitForExit(30000)) 'H: this time the app closed for the relaunch'
    Assert (Test-HeldLog 'already unpacked; going straight to the rename') 'H: the kept unpack was used'
    Assert ((Test-NewComplete) -and ((Get-Current) -match '"version":"9\.9\.9"')) 'H: 9.9.9 is installed and current'
    Assert ([bool](Wait-Until { @(Get-RunningFrom $newDir).Count -ge 1 })) 'H: and the launcher reopened it'
}
Reset-State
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
        update -Guard sbs-update -Repo $repo 2>&1 |
        ForEach-Object { Write-Host "  $_" }
}

Write-TestVerdict -Pass $script:pass -Fail $script:fail
