# wsl-run.ps1 guard acceptance (tracker T3329): the one Linux entry point
# refuses before it can boot WSL, and plans the run it would make.
#
# Every case here is a path that returns BEFORE wsl.exe could start the VM
# (-Plan, or a refusal), and the script asserts at the end that no WSL distro
# is running that was not running at the start - so it is safe to run from any
# lane and never boots WSL (CLAUDE.md: never start WSL unasked). The real
# `-- uname -a` run is the task's manual validation, recorded in T3329.
#
# Sections:
#   A. Memory floor: -FakeFreeGB under the floor -> exit 2, 'WSL-RUN REFUSED',
#      names both numbers. Also via $env:GHOZTTY_WSL_MIN_FREE_GB. Negative
#      control: the same call above the floor plans (exit 0).
#   B. Lane: GHOZTTY_LOOP_LANE=a and =b are refused; -AllowAnyLane lets a
#      person through; lane l plans.
#   C. Distro: docker-desktop is refused; the plan names -d's distro.
#   D. Argv: under `powershell -File`, `-- uname -a` reaches the command intact
#      (the param() block this replaced bound -a to -AllowAnyLane); an unknown
#      option before -- is refused, not silently swallowed.
#   E. Jobs: zig's -j comes from free memory above the floor (3 GB a job),
#      never under 1, never over the core count; the prelude wraps `zig build`
#      and drops /mnt/* from PATH.
#   F. Steps: -Step is repeatable and -CommandFile carries double quotes that
#      a plain command line loses.
#   G. Repo: the default is the in-distro clone; -Repo mnt exports a Linux
#      GIT_DIR (a worktree's .git file names a Windows path) with optional
#      locks off.
#   L. Lease (T3721): -KeepRunning on an idle VM plans a lease, -NoLease and a
#      running VM do not; -Release refuses without a lease, clears a stale one
#      (VM restarted) without stopping anything, refuses while a WSL session
#      is attached, and otherwise terminates the distro and shuts the VM down
#      only when nothing else runs. All WSL state is faked (-FakeRunning,
#      -FakeBootId, -FakeAttached turn every state-changing wsl.exe call into
#      a printed line) and the lease lives in a temp file.
#   Z. WSL state unchanged.
#
# Exit 0 all pass, 1 any fail. ASCII only, PS 5.1.

$ErrorActionPreference = 'Stop'
$root = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
$wrapper = Join-Path $root 'scripts\linux\wsl-run.ps1'
$script:fails = 0
$script:passes = 0

function Check([string]$name, [bool]$ok, [string]$detail = '') {
    if ($ok) { $script:passes++; Write-Host "PASS $name" }
    else { $script:fails++; Write-Host "FAIL $name $detail" }
}

# Run the wrapper as a real `powershell -File` child (the argv path under
# test), capture its combined output to a file and its exit code.
function Invoke-Wrapper([string[]]$argList, [hashtable]$envOver = @{}) {
    $out = Join-Path $env:TEMP ("wsl-run-guard-{0}-{1}.txt" -f $PID, [guid]::NewGuid().ToString('N').Substring(0, 8))
    $saved = @{}
    foreach ($kv in $envOver.GetEnumerator()) {
        $saved[$kv.Key] = [Environment]::GetEnvironmentVariable($kv.Key)
        [Environment]::SetEnvironmentVariable($kv.Key, $kv.Value)
    }
    try {
        & powershell -NoProfile -File $wrapper @argList *> $out
        $code = $LASTEXITCODE
    } finally {
        foreach ($kv in $saved.GetEnumerator()) { [Environment]::SetEnvironmentVariable($kv.Key, $kv.Value) }
    }
    $text = ''
    if (Test-Path $out) { $text = [System.IO.File]::ReadAllText($out); Remove-Item $out -Force }
    return [pscustomobject]@{ Code = $code; Text = $text }
}

# Bounded (T3915): a wedged WSL service never answers `wsl -l`, and this
# script must still report rather than hang. Answered=$false: no reply.
function Get-Running {
    $env:WSL_UTF8 = '1'
    $j = Start-Job { $env:WSL_UTF8 = '1'; @(& wsl.exe -l --running -q 2>$null) }
    if (-not (Wait-Job $j -Timeout 60)) {
        Stop-Job $j; Remove-Job $j -Force
        Get-CimInstance Win32_Process -Filter "Name='wsl.exe'" | Where-Object { $_.CommandLine -match '-l --running -q' } | ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
        return [pscustomobject]@{ Answered = $false; Names = @() }
    }
    $r = @(Receive-Job $j); Remove-Job $j -Force
    $names = @($r | ForEach-Object { (([string]$_) -replace "`0", '').Trim() } | Where-Object { $_ -and $_ -notmatch '^There are no' })
    return [pscustomobject]@{ Answered = $true; Names = $names }
}

$lane = @{ GHOZTTY_LOOP_LANE = 'l'; GHOZTTY_WSL_MIN_FREE_GB = $null }
$runningAtStart = Get-Running

# --- A. memory floor ---------------------------------------------------------
$r = Invoke-Wrapper @('-FakeFreeGB', '10', '-MinFreeGB', '16', '--', 'uname', '-a') $lane
Check 'A1 under the floor exits 2' ($r.Code -eq 2) "code=$($r.Code) $($r.Text)"
Check 'A2 refusal is one plain WSL-RUN REFUSED line naming both numbers' (($r.Text -match 'WSL-RUN REFUSED Windows has 10\.0 GB free, under the 16\.0 GB floor') -and ($r.Text -match 'WSL was not started')) $r.Text
Check 'A3 a refusal never plans or runs a step' ($r.Text -notmatch 'WSL-RUN (PLAN|step)') $r.Text
$r = Invoke-Wrapper @('-FakeFreeGB', '10', '--', 'uname', '-a') @{ GHOZTTY_LOOP_LANE = 'l'; GHOZTTY_WSL_MIN_FREE_GB = '12' }
Check 'A4 GHOZTTY_WSL_MIN_FREE_GB sets the floor' (($r.Code -eq 2) -and ($r.Text -match 'under the 12\.0 GB floor')) $r.Text
$r = Invoke-Wrapper @('-Plan', '-FakeFreeGB', '40', '-MinFreeGB', '16', '--', 'uname', '-a') $lane
Check 'A5 negative control: above the floor it plans' (($r.Code -eq 0) -and ($r.Text -match 'WSL-RUN PLAN')) "code=$($r.Code) $($r.Text)"

# --- B. lane -----------------------------------------------------------------
foreach ($l in @('a', 'b')) {
    $r = Invoke-Wrapper @('-Plan', '-FakeFreeGB', '40', '--', 'true') @{ GHOZTTY_LOOP_LANE = $l; GHOZTTY_WSL_MIN_FREE_GB = $null }
    Check "B1 Windows lane $l is refused" (($r.Code -eq 2) -and ($r.Text -match "WSL-RUN REFUSED lane $l is a Windows lane")) $r.Text
}
$r = Invoke-Wrapper @('-Plan', '-AllowAnyLane', '-FakeFreeGB', '40', '--', 'true') @{ GHOZTTY_LOOP_LANE = 'a'; GHOZTTY_WSL_MIN_FREE_GB = $null }
Check 'B2 -AllowAnyLane lets a person through from lane a' (($r.Code -eq 0) -and ($r.Text -match 'lane=a')) $r.Text
$r = Invoke-Wrapper @('-Plan', '-FakeFreeGB', '40', '--', 'true') $lane
Check 'B3 lane l plans' (($r.Code -eq 0) -and ($r.Text -match 'lane=l')) $r.Text

# --- C. distro ---------------------------------------------------------------
$r = Invoke-Wrapper @('-Plan', '-Distro', 'docker-desktop', '-FakeFreeGB', '40', '--', 'true') $lane
Check 'C1 docker-desktop is refused' (($r.Code -eq 2) -and ($r.Text -match "WSL-RUN REFUSED distro 'docker-desktop'")) $r.Text
$r = Invoke-Wrapper @('-Plan', '-FakeFreeGB', '40', '--', 'true') $lane
Check 'C2 the default distro is Ubuntu, named' ($r.Text -match 'distro=Ubuntu ') $r.Text

# --- D. argv -----------------------------------------------------------------
$r = Invoke-Wrapper @('-Plan', '-FakeFreeGB', '40', '--', 'uname', '-a') $lane
Check 'D1 -- uname -a reaches the step intact' (($r.Code -eq 0) -and ($r.Text -match "--- step 1\r?\nuname -a\r?\n")) $r.Text
$r = Invoke-Wrapper @('-Plan', '-FakeFreeGB', '40', 'uname', '-a') $lane
Check 'D2 without --, the first non-option token starts the command' (($r.Code -eq 0) -and ($r.Text -match "--- step 1\r?\nuname -a\r?\n")) $r.Text
$r = Invoke-Wrapper @('-Plan', '-Bogus', '-FakeFreeGB', '40', '--', 'true') $lane
Check 'D3 an unknown option before -- is refused' (($r.Code -eq 2) -and ($r.Text -match "unknown option '-Bogus'")) $r.Text
$r = Invoke-Wrapper @('-Plan', '-FakeFreeGB', '40') $lane
Check 'D4 no command prints usage and exits 2' (($r.Code -eq 2) -and ($r.Text -match 'usage: wsl-run.ps1')) $r.Text

# --- E. jobs + prelude -------------------------------------------------------
$cores = [Environment]::ProcessorCount
$r = Invoke-Wrapper @('-Plan', '-FakeFreeGB', '25', '-MinFreeGB', '16', '--', 'true') $lane
$want = [math]::Min(3, $cores)
Check "E1 9 GB above the floor at 3 GB a job is -j$want" ($r.Text -match "jobs=$want\b") $r.Text
$r = Invoke-Wrapper @('-Plan', '-FakeFreeGB', '17', '-MinFreeGB', '16', '--', 'true') $lane
Check 'E2 never under one job' ($r.Text -match 'jobs=1\b') $r.Text
$r = Invoke-Wrapper @('-Plan', '-FakeFreeGB', '100000', '-MinFreeGB', '16', '--', 'true') $lane
Check "E3 never over the core count ($cores)" ($r.Text -match "jobs=$cores\b") $r.Text
Check 'E4 zig build is wrapped with -j' ($r.Text -match 'command zig build -j"\$GHOZTTY_WSL_JOBS"') $r.Text
Check 'E5 /mnt/* is dropped from PATH and zig-out/bin goes first' (($r.Text -match '/mnt/\*\) ;;') -and ($r.Text -match 'export PATH="\$PWD/zig-out/bin:')) $r.Text
Check 'E5b the pinned build tools dir is on PATH, right after zig-out/bin' ($r.Text -match 'export PATH="\$PWD/zig-out/bin:\$HOME/\.local/ghoztty-tools/bin:') $r.Text

# --- F. steps ----------------------------------------------------------------
$r = Invoke-Wrapper @('-Plan', '-FakeFreeGB', '40', '-Step', 'echo one', '-Step', 'echo two') $lane
Check 'F1 -Step is repeatable, one step each' (($r.Text -match "--- step 1\r?\necho one") -and ($r.Text -match "--- step 2\r?\necho two")) $r.Text
$cf = Join-Path $env:TEMP "wsl-run-guard-cf-$PID.sh"
[System.IO.File]::WriteAllText($cf, "echo `"a  b`"`r`n", (New-Object System.Text.UTF8Encoding($false)))
$r = Invoke-Wrapper @('-Plan', '-FakeFreeGB', '40', '-CommandFile', $cf) $lane
Remove-Item $cf -Force
Check 'F2 -CommandFile keeps double quotes and drops CR' (($r.Text -match '--- step 1\r?\necho "a  b"') -and ($r.Text -notmatch "echo `"a  b`"`r`r")) $r.Text
$r = Invoke-Wrapper @('-Plan', '-FakeFreeGB', '40', '-CommandFile', 'C:\no\such\file.sh') $lane
Check 'F3 a missing -CommandFile is refused' (($r.Code -eq 2) -and ($r.Text -match 'does not exist')) $r.Text

# --- G. repo -----------------------------------------------------------------
$r = Invoke-Wrapper @('-Plan', '-FakeFreeGB', '40', '--', 'true') $lane
Check 'G1 the default is the in-distro clone, synced to HEAD' (($r.Text -match 'repo=clone') -and ($r.Text -match 'checkout --quiet --force --detach [0-9a-f]{40}') -and ($r.Text -match 'cd \$HOME/ghoztty-l')) $r.Text
Check 'G2 the clone is made from the common git dir in /mnt form' ($r.Text -match "git clone --quiet --no-checkout '/mnt/[a-z]/") $r.Text
$r = Invoke-Wrapper @('-Plan', '-Repo', 'mnt', '-FakeFreeGB', '40', '--', 'true') $lane
Check 'G3 -Repo mnt exports a Linux GIT_DIR with optional locks off' (($r.Text -match "export GIT_DIR='/mnt/[a-z]/") -and ($r.Text -match 'GIT_OPTIONAL_LOCKS=0') -and ($r.Text -notmatch "GIT_DIR='[A-Za-z]:")) $r.Text
$r = Invoke-Wrapper @('-Plan', '-Repo', 'nfs', '-FakeFreeGB', '40', '--', 'true') $lane
Check 'G4 an unknown -Repo is refused' ($r.Code -eq 2) $r.Text

# --- L. lease (T3721) ------------------------------------------------------------
. (Join-Path $root 'scripts\lib\WslLease.ps1')
$leaseFile = Join-Path $env:TEMP ("wsl-run-guard-lease-{0}.json" -f $PID)
if (Test-Path $leaseFile) { Remove-Item $leaseFile -Force }
$le = @{ GHOZTTY_LOOP_LANE = 'l'; GHOZTTY_WSL_MIN_FREE_GB = $null; GHOZTTY_WSL_LEASE_FILE = $leaseFile }
function Set-TestLease([string]$bootId) {
    $env:GHOZTTY_WSL_LEASE_FILE = $leaseFile
    try { Write-WslLease $root 'Ubuntu' $bootId 'l' } finally { $env:GHOZTTY_WSL_LEASE_FILE = $null }
}

$r = Invoke-Wrapper @('-Plan', '-KeepRunning', '-FakeRunning', 'none', '-FakeFreeGB', '40', '--', 'true') $le
Check 'L1 -KeepRunning on an idle VM plans a lease' ($r.Text -match 'WSL-RUN PLAN cleanup=lease') $r.Text
$r = Invoke-Wrapper @('-Plan', '-FakeRunning', 'none', '-FakeFreeGB', '40', '--', 'true') $le
Check 'L2 a plain call on an idle VM plans the shutdown' ($r.Text -match 'WSL-RUN PLAN cleanup=shutdown') $r.Text
$r = Invoke-Wrapper @('-Plan', '-KeepRunning', '-NoLease', '-FakeRunning', 'none', '-FakeFreeGB', '40', '--', 'true') $le
Check 'L3 -NoLease keeps the VM for a person and records nothing' ($r.Text -match 'WSL-RUN PLAN cleanup=keep') $r.Text
$r = Invoke-Wrapper @('-Plan', '-KeepRunning', '-FakeRunning', 'Ubuntu', '-FakeFreeGB', '40', '--', 'true') $le
Check 'L4 a VM already running is left alone and not leased' ($r.Text -match 'WSL-RUN PLAN cleanup=leave') $r.Text

$r = Invoke-Wrapper @('-LeaseStatus') $le
Check 'L5 -LeaseStatus with no lease says NONE, exit 0' (($r.Code -eq 0) -and ($r.Text -match 'WSL-RUN LEASE NONE')) $r.Text
$r = Invoke-Wrapper @('-Release', '-FakeRunning', 'Ubuntu', '-FakeBootId', 'b1', '-FakeAttached', '0') $le
Check 'L6 -Release with no lease is REFUSED (exit 2) and stops nothing' (($r.Code -eq 2) -and ($r.Text -match 'WSL-RUN REFUSED no lease') -and ($r.Text -notmatch 'would run')) $r.Text

Set-TestLease 'b1'
$r = Invoke-Wrapper @('-LeaseStatus') $le
Check 'L7 -LeaseStatus reports a held lease with the release command' (($r.Text -match 'WSL LEASE HELD: lane l booted the Ubuntu VM') -and ($r.Text -match 'wsl-run\.ps1 -Release')) $r.Text
$env:GHOZTTY_WSL_LEASE_FILE = $leaseFile
try { $rep = Get-WslLeaseReport $root } finally { $env:GHOZTTY_WSL_LEASE_FILE = $null }
Check 'L8 Get-WslLeaseReport (what claim and validate print) names the held lease' ($rep -match '^WSL LEASE HELD: ') $rep

$r = Invoke-Wrapper @('-Release', '-FakeRunning', 'Ubuntu', '-FakeBootId', 'b2', '-FakeAttached', '0') $le
Check 'L9 a VM restarted since the lease is STALE: nothing stopped, lease cleared' (($r.Code -eq 0) -and ($r.Text -match 'WSL-RUN RELEASE STALE') -and ($r.Text -notmatch 'would run') -and -not (Test-Path $leaseFile)) $r.Text

Set-TestLease 'b1'
$r = Invoke-Wrapper @('-Release', '-FakeRunning', 'Ubuntu', '-FakeBootId', 'b1', '-FakeAttached', '1') $le
Check 'L10 an attached WSL session REFUSES the release and keeps the lease' (($r.Code -eq 2) -and ($r.Text -match 'WSL-RUN REFUSED 1 WSL session') -and ($r.Text -notmatch 'would run') -and (Test-Path $leaseFile)) $r.Text

$r = Invoke-Wrapper @('-Release', '-FakeRunning', 'Ubuntu', '-FakeBootId', 'b1', '-FakeAttached', '0') $le
Check 'L11 our VM, nobody attached: terminate AND shut down, lease cleared' (($r.Code -eq 0) -and ($r.Text -match 'would run: wsl\.exe --terminate Ubuntu') -and ($r.Text -match 'would run: wsl\.exe --shutdown') -and ($r.Text -match 'WSL-RUN RELEASED') -and -not (Test-Path $leaseFile)) $r.Text

Set-TestLease 'b1'
$r = Invoke-Wrapper @('-Release', '-FakeRunning', 'Ubuntu,docker-desktop', '-FakeBootId', 'b1', '-FakeAttached', '0') $le
Check 'L12 another distro running: terminate only, the VM is kept for it' (($r.Text -match 'would run: wsl\.exe --terminate Ubuntu') -and ($r.Text -notmatch '--shutdown') -and ($r.Text -match 'VM kept for: docker-desktop')) $r.Text

Set-TestLease 'b1'
$r = Invoke-Wrapper @('-Release', '-FakeRunning', 'none', '-FakeBootId', 'b1', '-FakeAttached', '0') $le
Check 'L13 our distro already idled out: the VM it leaves behind is still shut down, lease cleared (T3722)' (($r.Code -eq 0) -and ($r.Text -match 'had already stopped by itself; VM shut down') -and ($r.Text -match 'would run: wsl\.exe --shutdown') -and ($r.Text -notmatch '--terminate') -and -not (Test-Path $leaseFile)) $r.Text

Set-TestLease 'b1'
$r = Invoke-Wrapper @('-Release', '-FakeRunning', 'docker-desktop', '-FakeBootId', 'b1', '-FakeAttached', '0') $le
Check 'L16 our distro idled out but another distro runs: nothing stopped, the VM is kept for it' (($r.Code -eq 0) -and ($r.Text -match 'VM kept for: docker-desktop') -and ($r.Text -notmatch 'would run') -and -not (Test-Path $leaseFile)) $r.Text

[System.IO.File]::WriteAllText($leaseFile, '{not json')
$r = Invoke-Wrapper @('-LeaseStatus') $le
Check 'L14 negative control: a torn lease file still reads HELD, never NONE' ($r.Text -match 'WSL LEASE HELD') $r.Text
Remove-Item $leaseFile -Force -ErrorAction SilentlyContinue

$openText = [System.IO.File]::ReadAllText((Join-Path $root 'scripts\linux\open.ps1'))
$openCalls = @([regex]::Matches($openText, '-KeepRunning[^\r\n]*'))
$openNoLease = @($openCalls | Where-Object { $_.Value -match '-NoLease' })
Check 'L15 every open.ps1 -KeepRunning call passes -NoLease (a person''s app is never a lane lease)' (($openCalls.Count -ge 3) -and ($openNoLease.Count -eq $openCalls.Count)) ("calls=$($openCalls.Count) noLease=$($openNoLease.Count)")

# --- K. clone lock (T3915) -------------------------------------------------------
# A stub .cmd stands in for wsl.exe (GHOZTTY_WSL_EXE) and every WSL query is
# faked, so the real run path - lock, step, cleanup - executes without WSL.
. (Join-Path $root 'scripts\lib\MachineLock.ps1')
$stubDir = Join-Path $env:TEMP ("wsl-run-guard-stub-{0}" -f $PID)
New-Item -ItemType Directory -Force $stubDir | Out-Null
$echoStub = Join-Path $stubDir 'echo.cmd'
$hangStub = Join-Path $stubDir 'hang.cmd'
[System.IO.File]::WriteAllText($echoStub, "@echo off`r`necho STUB-RAN %*`r`nexit /b 0`r`n")
[System.IO.File]::WriteAllText($hangStub, "@echo off`r`nping -n 120 127.0.0.1 >nul`r`nexit /b 0`r`n")
$lockScope = "wslguard$PID"
$lockDir = Join-Path $env:TEMP ("wsl-run-guard-locks-{0}" -f $PID)
$ke = @{ GHOZTTY_LOOP_LANE = 'l'; GHOZTTY_WSL_MIN_FREE_GB = $null; GHOZTTY_WSL_LEASE_FILE = $leaseFile
         GHOZTTY_MACHINE_LOCK_SCOPE = $lockScope; GHOZTTY_MACHINE_LOCK_DIR = $lockDir; GHOZTTY_WSL_EXE = $echoStub }
# The claim's question, asked from ANOTHER process (this one would re-enter
# its own mutex and read it free).
function Get-CloneInFlightFromChild {
    $cmd = ". '{0}'; `$f = Get-TestRunInFlight -Kind wslclone; if (`$f) {{ 'HELD ' + `$f.Text }} else {{ 'FREE' }}" -f (Join-Path $root 'scripts\lib\MachineLock.ps1')
    $saved = @($env:GHOZTTY_MACHINE_LOCK_SCOPE, $env:GHOZTTY_MACHINE_LOCK_DIR)
    $env:GHOZTTY_MACHINE_LOCK_SCOPE = $lockScope; $env:GHOZTTY_MACHINE_LOCK_DIR = $lockDir
    try { return ((& powershell -NoProfile -Command $cmd) -join ' ') } finally { $env:GHOZTTY_MACHINE_LOCK_SCOPE = $saved[0]; $env:GHOZTTY_MACHINE_LOCK_DIR = $saved[1] }
}
$run = @('-FakeRunning', 'none', '-FakeFreeGB', '40', '--', 'true')

$r = Invoke-Wrapper $run $ke
Check 'K1 control: lock free, the clone run runs its step and its cleanup' (($r.Code -eq 0) -and ($r.Text -match 'STUB-RAN -d Ubuntu -- bash /mnt/') -and ($r.Text -match 'would run: wsl\.exe --terminate Ubuntu') -and ($r.Text -notmatch 'BUSY|HUNG')) "code=$($r.Code) $($r.Text)"
$after = Get-CloneInFlightFromChild
Check 'K2 the finished run released the clone lock' ($after -eq 'FREE') $after

$env:GHOZTTY_MACHINE_LOCK_SCOPE = $lockScope; $env:GHOZTTY_MACHINE_LOCK_DIR = $lockDir
try { $held = Enter-MachineLock -Kind wslclone -Label 'guard holder' -WaitMinutes 0 } finally { $env:GHOZTTY_MACHINE_LOCK_SCOPE = $null; $env:GHOZTTY_MACHINE_LOCK_DIR = $null }
Check 'K3 setup: this script holds the clone lock' ($held.Acquired) ''
$r = Invoke-Wrapper $run $ke
Check 'K4 a second clone run is refused at once: WSL-RUN BUSY, exit 2, the holder named, nothing run' (($r.Code -eq 2) -and ($r.Text -match 'WSL-RUN BUSY') -and ($r.Text -match "guard holder \(lane [^,]+, pid $PID") -and ($r.Text -notmatch 'STUB-RAN|would run')) "code=$($r.Code) $($r.Text)"
$r = Invoke-Wrapper @('-Repo', 'mnt', '-FakeRunning', 'none', '-FakeFreeGB', '40', '--', 'true') $ke
Check 'K5 a -Repo mnt run shares no checkout and is not locked' (($r.Code -eq 0) -and ($r.Text -match 'STUB-RAN') -and ($r.Text -notmatch 'BUSY')) "code=$($r.Code) $($r.Text)"
$seen = Get-CloneInFlightFromChild
Check 'K6 Get-TestRunInFlight -Kind wslclone (what the claim prints) names the live holder' ($seen -match '^HELD guard holder') $seen
Set-TestLease 'b1'
$r = Invoke-Wrapper @('-Release', '-FakeRunning', 'Ubuntu', '-FakeBootId', 'b1', '-FakeAttached', '0') $ke
Check 'K7 -Release under a live clone run is refused and keeps the lease' (($r.Code -eq 2) -and ($r.Text -match 'a wsl-run is live') -and ($r.Text -notmatch 'would run') -and (Test-Path $leaseFile)) "code=$($r.Code) $($r.Text)"
Remove-Item $leaseFile -Force -ErrorAction SilentlyContinue
Exit-MachineLock $held
$seen = Get-CloneInFlightFromChild
Check 'K8 negative control: released, the claim reads it free' ($seen -eq 'FREE') $seen

$claimText = [System.IO.File]::ReadAllText((Join-Path $root 'scripts\go-loop-exec.ps1'))
Check 'K9 step 0''s claim asks for a live clone run and names it WSL RUN IN FLIGHT' (($claimText -match 'Get-TestRunInFlight -Kind wslclone') -and ($claimText -match 'WSL RUN IN FLIGHT')) ''

# --- H. a hung WSL (T3915) -------------------------------------------------------
$kh = $ke.Clone(); $kh.GHOZTTY_WSL_EXE = $hangStub; $kh.GHOZTTY_WSL_QUERY_TIMEOUT_SEC = '3'
$t0 = Get-Date
$r = Invoke-Wrapper @('-FakeFreeGB', '40', '--', 'true') $kh
$secs = ((Get-Date) - $t0).TotalSeconds
Check 'H1 a wsl.exe query that never answers ends the call: WSL-RUN HUNG, exit 4, no step run' (($r.Code -eq 4) -and ($r.Text -match 'WSL-RUN HUNG wsl\.exe -l -q did not answer in 3s') -and ($r.Text -notmatch 'WSL-RUN step')) "code=$($r.Code) $($r.Text)"
Check 'H2 ... within the query timeout, not the 120 s ping' ($secs -lt 40) ("took {0:N0}s" -f $secs)
$after = Get-CloneInFlightFromChild
Check 'H3 the hung call released the clone lock' ($after -eq 'FREE') $after

$t0 = Get-Date
$r = Invoke-Wrapper @('-StepTimeoutMinutes', '0.1', '-FakeRunning', 'none', '-FakeFreeGB', '40', '--', 'true') $kh
$secs = ((Get-Date) - $t0).TotalSeconds
Check 'H4 a step still running after -StepTimeoutMinutes is killed: WSL-RUN HUNG step 1, exit 4' (($r.Code -eq 4) -and ($r.Text -match 'WSL-RUN HUNG step 1 was still running after 0\.1m')) "code=$($r.Code) $($r.Text)"
Check 'H5 ... the cleanup still runs after it' ($r.Text -match 'would run: wsl\.exe --terminate Ubuntu') $r.Text
Check 'H6 ... and the call ends near the timeout, not the 120 s ping' ($secs -lt 60) ("took {0:N0}s" -f $secs)
$r = Invoke-Wrapper @('-StepTimeoutMinutes', '0.1', '-FakeRunning', 'none', '-FakeFreeGB', '40', '--', 'true') $ke
Check 'H7 negative control: a step that ends in time is never reported HUNG' (($r.Code -eq 0) -and ($r.Text -match 'STUB-RAN') -and ($r.Text -notmatch 'HUNG')) "code=$($r.Code) $($r.Text)"
$r = Invoke-Wrapper @('-Plan', '-FakeFreeGB', '40', '--', 'true') $lane
Check 'H8 the plan names both timeouts (defaults 120 m, 60 s)' ($r.Text -match 'step-timeout=120m query-timeout=60s') $r.Text
Remove-Item $stubDir -Recurse -Force -ErrorAction SilentlyContinue
Remove-Item $lockDir -Recurse -Force -ErrorAction SilentlyContinue

# --- Z. nothing booted ---------------------------------------------------------
$runningAtEnd = Get-Running
if (-not $runningAtStart.Answered -or -not $runningAtEnd.Answered) {
    # Not a pass: the check could not be made. Every case above stops before
    # a real wsl.exe call (-Plan, a refusal, a fake, or a stub), so a wedged
    # service is the only way here.
    Write-Host 'SKIP Z1 wsl.exe -l --running did not answer in 60s (the WSL service is wedged), so "nothing booted" could not be checked'
} else {
    $new = @($runningAtEnd.Names | Where-Object { $runningAtStart.Names -notcontains $_ })
    Check 'Z1 no WSL distro was started by this script' ($new.Count -eq 0) ("now running: " + ($new -join ', '))
}

# --- stamp (T783) ----------------------------------------------------------------
if ($script:fails -eq 0 -and $script:passes -gt 0) {
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $root 'scripts\guard-due.ps1') `
        update -Guard wsl-run -Repo $root 2>&1 | ForEach-Object { Write-Host "  $_" }
}

Write-Host ("wsl-run-guard: {0} pass, {1} fail" -f $script:passes, $script:fails)
if ($script:fails -gt 0) { exit 1 }
exit 0
