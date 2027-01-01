# T527 - a process that dies during an acceptance run must say WHY.
#
# WHY THIS FILE EXISTS. Twice on 2026-08-06 the Debug GUI vanished mid-run with
# no panic and no crash-looking tail: the stderr log's last line was an ordinary
# `info(win32_ipc): IPC: received action 'read'` and then end of file. Twenty-six
# later asserts failed for the wrong reason and the investigation had nothing to
# work with, because the harness had never read the one number that separates
# the two possible stories - the exit code. An unhandled exception leaves an
# NTSTATUS there and an `Application Error` record in the Windows log; a
# deliberate ExitProcess leaves a small integer and no record. Those are
# different bugs.
#
# So what is under test is not "does the helper run". It is: does a REAL access
# violation launched through the same path the GUI is launched through come back
# named, does a silent ExitProcess come back distinguished FROM a crash rather
# than folded into it, is the exit code readable at all once the process is gone
# (it is not, unless a handle was held from launch), and does the teardown report
# a death nobody asked about while staying silent about the processes it killed
# itself.
#
# isolation: none - this script never launches ghoztty and never runs a CLI
# verb. It builds a scratch crasher, runs cmd.exe, and reads the Application
# event log; there is no IPC endpoint to isolate.
[CmdletBinding()]
param(
    [string]$Repo = 'D:\git\ghoztty'
)

$ErrorActionPreference = 'Continue'

# T675: this harness tracks the pids it launches; a self-escaping child would
# hand its work to a respawned twin and the postmortem would read the wrong one.
$env:GHOZTTY_NO_STARTUP_ESCAPE = '1'

. (Join-Path $PSScriptRoot 'lib\TestDesktop.ps1')
# T2058: section J drives the harness's own kill, Stop-RepoGhoztty.
. (Join-Path $PSScriptRoot 'lib\CleanSlate.ps1')

# T1511: the shared scorer. The dot-source is what ARMS the run, so the child
# process that writes this harness's guard stamp below refuses to write one
# over a run that unwound before its end.
. (Join-Path $PSScriptRoot 'lib\TestScore.ps1')

$script:failures = 0
$script:skipped = 0
$script:asserted = 0
function Assert($name, $cond) {
    $script:asserted++
    if ($cond) { Write-Host "  PASS $name" }
    else { Write-Host "  FAIL $name"; $script:failures++ }
}
function Skip($name) { Write-Host "  SKIP $name"; $script:skipped++ }

$tmp = Join-Path ([IO.Path]::GetTempPath()) ("gui-postmortem-" + [guid]::NewGuid().ToString('N').Substring(0, 8))
New-Item -ItemType Directory -Path $tmp -Force | Out-Null

# Wait for a pid to be gone. Returns $true if it went, $false on timeout.
function Wait-Gone([int]$ProcessId, [int]$TimeoutSec = 30) {
    $deadline = (Get-Date).AddSeconds($TimeoutSec)
    while ((Get-Date) -lt $deadline) {
        $live = $null
        try { $live = Get-Process -Id $ProcessId -ErrorAction Stop } catch { $live = $null }
        if (-not $live) { return $true }
        Start-Sleep -Milliseconds 200
    }
    return $false
}

try {

# --------------------------------------------------------- A. the exit verdict

Write-Host 'A the exit-code verdict'
$a1 = ConvertTo-GuiExitVerdict -ExitCode 0
Assert 'A1 exit 0 is not a crash' ((-not $a1.IsCrash) -and $a1.Hex -eq '0x00000000')

$a2 = ConvertTo-GuiExitVerdict -ExitCode 3
Assert 'A2 exit 3 is not a crash (it is the T527 shape, not an exception)' `
    ((-not $a2.IsCrash) -and $a2.Hex -eq '0x00000003')

$a3 = ConvertTo-GuiExitVerdict -ExitCode -1073741819
Assert 'A3 0xC0000005 is named as an access violation' `
    ($a3.IsCrash -and $a3.Hex -eq '0xC0000005' -and $a3.Name -like '*ACCESS_VIOLATION*')

$a4 = ConvertTo-GuiExitVerdict -ExitCode -1073741309   # 0xC0000203, not in the table
Assert 'A4 an NTSTATUS the table has never seen is still a crash, named as unknown' `
    ($a4.IsCrash -and $a4.Hex -eq '0xC0000203' -and $a4.Name -eq 'unnamed NTSTATUS')

$a5 = ConvertTo-GuiExitVerdict -ExitCode -1073740791
Assert 'A5 0xC0000409 is named as the fastfail it is' `
    ($a5.IsCrash -and $a5.Name -like '*STACK_BUFFER_OVERRUN*')

# --------------------------------------------------------- B. the stderr tail

Write-Host 'B the stderr tail'
$clean = Join-Path $tmp 'clean.log'
[System.IO.File]::WriteAllText($clean, "one`r`ntwo`r`ninfo(win32_ipc): IPC: received action 'read'`r`n")
$b1 = Get-GuiStdErrTail -Path $clean
Assert 'B1 a log ending on a newline is read as ending between writes' `
    ($b1.Found -and (-not $b1.EndsMidLine) -and $b1.Tail -like "*received action 'read'*")

$mid = Join-Path $tmp 'mid.log'
[System.IO.File]::WriteAllText($mid, "one`r`ntwo`r`ninfo(win32_ipc): half a li")
$b2 = Get-GuiStdErrTail -Path $mid
Assert 'B2 a log stopping mid-line is read as dying while writing' ($b2.Found -and $b2.EndsMidLine)

$b3 = Get-GuiStdErrTail -Path (Join-Path $tmp 'nope.log')
Assert 'B3 a missing log is absent, not an error' ((-not $b3.Found) -and $b3.Tail -eq '')

$b4 = Get-GuiStdErrTail -Path ''
Assert 'B4 no log path at all is absent, not an error' (-not $b4.Found)

# The tail is bounded: a 500-line log must not paste 500 lines into a verdict.
$big = Join-Path $tmp 'big.log'
[System.IO.File]::WriteAllText($big, ((1..500 | ForEach-Object { "line $_" }) -join "`r`n") + "`r`n")
$b5 = Get-GuiStdErrTail -Path $big -Lines 12
Assert 'B5 the tail is bounded to the lines asked for' `
    ((@($b5.Tail -split "`n")).Count -eq 12 -and $b5.Tail -like '*line 500*')

# --------------------------------------------------- C. a REAL crash, live

Write-Host 'C a real access violation through the launch path'
$td = New-TestDesktop
$src = Join-Path $tmp 'av.zig'
@(
    'pub fn main() void {',
    '    const p: *volatile u8 = @ptrFromInt(0x10);',
    '    p.* = 1;',
    '}'
) | Set-Content -Path $src -Encoding ASCII
if (-not $env:ZIG_GLOBAL_CACHE_DIR) {
    # CLAUDE.md: the global cache must sit on the repo's drive.
    $env:ZIG_GLOBAL_CACHE_DIR = (Join-Path (Split-Path -Qualifier $Repo) '\zig-global-cache')
}
Push-Location $tmp
# ReleaseFast on purpose: a Debug build installs Zig's own segfault handler and
# panics, which is the case that already reports itself. What T527 is about is
# the death that reaches Windows unannounced.
$buildOut = & zig build-exe av.zig -OReleaseFast 2>&1
Pop-Location
$avExe = Join-Path $tmp 'av.exe'
Assert 'C1 the crasher built' (Test-Path $avExe)

if (Test-Path $avExe) {
    $avErr = Join-Path $tmp 'av.err.log'
    $av = Start-OnTestDesktop -Exe $avExe -StdErr $avErr
    $gone = Wait-Gone -ProcessId $av.Pid -TimeoutSec 60
    Assert 'C2 the crasher died' $gone

    $r = Write-TestGuiPostmortem -ProcessId $av.Pid -WaitSeconds 40
    Assert 'C3 the postmortem was produced for a pid this harness launched' ($null -ne $r)
    if ($r) {
        Assert 'C4 it is reported as a crash' $r.Crashed
        Assert 'C5 with the access violation named' `
            ($r.ExitCodeHex -eq '0xC0000005' -and $r.Status -like '*ACCESS_VIOLATION*')
        Assert 'C6 the verdict line leads with CRASHED' ($r.Verdict -like 'CRASHED*')
        if ($r.CrashEvent) {
            Assert 'C7 the Windows Application Error record was found and names the exe' `
                ($r.CrashEvent.App -like 'av.exe')
        } else {
            # WER can be disabled by policy, and the log lags. The verdict above
            # does not depend on it, so this is a skip rather than a failure.
            Skip 'C7 (no Application Error record within the wait - WER may be off here)'
        }
        $block = @(Get-LastGuiPostmortem)
        Assert 'C8 the printed block names the pid and the status' `
            (($block -join "`n") -like "*pid $($av.Pid)*" -and ($block -join "`n") -like '*ACCESS_VIOLATION*')

        # T809: the dump is the evidence of the crash that ACTUALLY happened -
        # a GUI app cannot be re-run into the same fault the way a lane binary
        # can - and the block used to stop at naming the file.
        if (-not $r.DumpPath) {
            Skip 'C9-C12 (no dump was written - WER LocalDumps is not armed on this box)'; $script:skipped += 3
        } elseif (-not (Get-CdbPath)) {
            Skip 'C9-C12 (no cdb.exe on this box)'; $script:skipped += 3
        } else {
            Assert 'C9 the dump Windows wrote was READ, not merely named' $r.DumpRead
            Assert 'C10 it parsed as a crash' ($null -ne $r.DumpAnalysis -and $r.DumpAnalysis.Crashed)
            $joined = ($block -join "`n")
            Assert 'C11 the stack is inside the same block as the verdict' `
                ($joined -like '*-- crash stack --*' -and $joined -like '*no re-run, no reproduction*')
            Assert 'C12 the frames name the binary that fell over' ($joined -match '(?im)^\s*\|.*\bav')
        }
    } else {
        Skip 'C4-C12 (no report)'; $script:skipped += 8
    }
} else {
    Write-Host "     build output: $buildOut"
    Skip 'C2-C8 (crasher did not build)'; $script:skipped += 6
}

# -------------------------------------- D. the T527 shape: a silent ExitProcess

Write-Host 'D a silent exit is told apart from a crash'
# `ping` rather than an immediate exit: StartProcess closes its own handle, so
# the harness has to open one of its own, and a process that is gone before it
# can is unreadable through no fault of the diagnosis.
$dErr = Join-Path $tmp 'd.err.log'
$d = Start-OnTestDesktop -Exe $env:ComSpec -Arguments @('/c', 'ping -n 3 127.0.0.1 >nul & echo info(win32_ipc): IPC: received action read 1>&2 & exit 3') -StdErr $dErr
$dGone = Wait-Gone -ProcessId $d.Pid -TimeoutSec 60
Assert 'D1 the child exited' $dGone

$dr = Write-TestGuiPostmortem -ProcessId $d.Pid -WaitSeconds 2
Assert 'D2 the exit code survived the process (a handle was held from launch)' `
    ($null -ne $dr -and $null -ne $dr.ExitCode)
if ($dr -and $null -ne $dr.ExitCode) {
    Assert 'D3 exit 3 is read as an ordinary exit' ((-not $dr.Crashed) -and $dr.ExitCode -eq 3)
    Assert 'D4 the verdict says out loud that this was not an unhandled exception' `
        ($dr.Verdict -like '*NOT an unhandled exception*')
    Assert 'D5 the stderr tail is carried into the report' `
        ($dr.StdErrFound -and $dr.StdErrTail -like '*received action read*')
} else {
    Skip 'D3-D5 (no exit code)'; $script:skipped += 2
}

# ------------------------------------------ E. the teardown reports it by itself

Write-Host 'E the teardown reports a death nobody asked about'
Clear-LastGuiPostmortem
$eErr = Join-Path $tmp 'e.err.log'
$e = Start-OnTestDesktop -Exe $env:ComSpec -Arguments @('/c', 'ping -n 3 127.0.0.1 >nul & exit 4') -StdErr $eErr
Assert 'E1 nothing is reported while it is still running' ((@(Get-LastGuiPostmortem)).Count -eq 0)
$eGone = Wait-Gone -ProcessId $e.Pid -TimeoutSec 60
Assert 'E2 the child exited' $eGone
Remove-TestDesktop
$eBlock = @(Get-LastGuiPostmortem)
Assert 'E3 tearing down reported it without any script asking' `
    ($eBlock.Count -gt 0 -and ($eBlock -join "`n") -like "*pid $($e.Pid)*")
Assert 'E4 the report names the exit code' (($eBlock -join "`n") -like '*exited with 4*')

# ------------------------------- F. a process WE killed is not a mystery death

Write-Host 'F a deliberate kill is not reported as a death'
$td2 = New-TestDesktop
Assert 'F1 a new desktop starts with no postmortem' ((@(Get-LastGuiPostmortem)).Count -eq 0)
$f = Start-OnTestDesktop -Exe $env:ComSpec -Arguments @('/c', 'ping -n 60 127.0.0.1 >nul')
Start-Sleep -Milliseconds 500
Remove-TestDesktop
Assert 'F2 the process the teardown killed is not reported' ((@(Get-LastGuiPostmortem)).Count -eq 0)

# -------------------------------------------- G. a clean exit stays quiet

Write-Host 'G a clean exit stays quiet'
$td3 = New-TestDesktop
$g = Start-OnTestDesktop -Exe $env:ComSpec -Arguments @('/c', 'ping -n 3 127.0.0.1 >nul & exit 0')
$gGone = Wait-Gone -ProcessId $g.Pid -TimeoutSec 60
Assert 'G1 the child exited' $gGone
$reported = Write-TestDesktopPostmortems -WaitSeconds 1
Assert 'G2 an exit 0 produces no block' (($reported -eq 0) -and (@(Get-LastGuiPostmortem)).Count -eq 0)
Remove-TestDesktop

# --------------------------------------------- H. the records outlive teardown

Write-Host 'H the launch records outlive the teardown'
$recs = @(Get-TestLaunchRecords)
Assert 'H1 every launch is still on the record after the desktop is gone' ($recs.Count -ge 1)
Assert 'H2 a record carries what a postmortem needs' `
    ($null -ne $recs[-1].Name -and $null -ne $recs[-1].StartedAt)

# ------------------- I. a crash of OURS that no launched pid accounts for

# WHY. `+new-window` auto-spawns the app from inside the CLI process, so the
# process that owns the window is not one this harness launched: no handle, no
# exit code, no record. Every per-pid diagnosis above is structurally blind to
# it, and what the log shows instead is the next verb failing on a closed pipe.
# The dump does not care who started it.
Write-Host 'I a crash nothing launched through the harness still gets read'
if (-not (Test-Path $avExe)) {
    Skip 'I1-I4 (crasher did not build)'; $script:skipped += 3
} else {
    $iStart = Get-Date
    # Deliberately NOT Start-OnTestDesktop: this is the unlaunched population.
    $unclaimed = Join-Path $tmp 'unclaimed.exe'
    Copy-Item -LiteralPath $avExe -Destination $unclaimed -Force
    $pdb = Join-Path $tmp 'av.pdb'
    if (Test-Path $pdb) { Copy-Item -LiteralPath $pdb -Destination (Join-Path $tmp 'unclaimed.pdb') -Force }
    $ip = Start-Process -FilePath $unclaimed -PassThru -WindowStyle Hidden
    $iGone = Wait-Gone -ProcessId $ip.Id -TimeoutSec 60
    Assert 'I1 the unlaunched crasher died' $iGone
    # WER writes the file a beat after the process is gone; the sweep itself
    # deliberately does not wait, so the test pays the wait once here.
    $iDump = Find-WerCrashDump -ExeNames @('unclaimed.exe') -Since $iStart -WaitSeconds 40
    if (-not $iDump) {
        Skip 'I2-I4 (no dump was written - WER LocalDumps is not armed on this box)'; $script:skipped += 2
    } elseif (-not (Get-CdbPath)) {
        Skip 'I2-I4 (no cdb.exe on this box)'; $script:skipped += 2
    } else {
        Clear-LastGuiPostmortem
        $n = Write-GuiUnclaimedCrashDump -ExeNames @('unclaimed.exe') -Since $iStart `
            -ExePaths @{ 'unclaimed.exe' = $unclaimed }
        $iBlock = (@(Get-LastGuiPostmortem) -join "`n")
        Assert 'I2 the unclaimed crash was reported' (($n -eq 1) -and $iBlock -like '*no launched pid accounts for*')
        Assert 'I3 with the stack read out of the dump' `
            ($iBlock -like '*-- crash stack --*' -and $iBlock -like '*unclaimed*')
        Clear-LastGuiPostmortem
        $n2 = Write-GuiUnclaimedCrashDump -ExeNames @('unclaimed.exe') -Since $iStart `
            -ExcludePaths @($iDump.FullName)
        Assert 'I4 a dump a per-pid postmortem already printed is not printed twice' `
            (($n2 -eq 0) -and (@(Get-LastGuiPostmortem)).Count -eq 0)
        # T4668: the folder is shared with other workers and the installed app.
        $n3 = Write-GuiUnclaimedCrashDump -ExeNames @('unclaimed.exe') -Since $iStart `
            -ExePaths @{ 'unclaimed.exe' = (Join-Path $tmp 'elsewhere\unclaimed.exe') }
        Assert 'I5 the same exe name crashing from another path is not claimed as this run''s' `
            (($n3 -eq 0) -and (@(Get-LastGuiPostmortem)).Count -eq 0)
    }
}

# ------------- J. a kill through Stop-RepoGhoztty is not a crash either (T2058)

# WHY. Section F covers the teardown's own kill. drag-perf stops its app once per
# round through `Stop-RepoGhoztty` instead, and that path never marked the launch
# record: the teardown then read Stop-Process's exit -1 as `CRASHED - 0xFFFFFFFF`
# three times over a run whose app never crashed. The fixture is a copy of
# cmd.exe UNDER the repo, because Stop-RepoGhoztty refuses any exe that is not.
# J3 is the teeth: a launch that died on its own before the stop is still
# reported, so the mark is per stopped pid rather than a blanket silence.
Write-Host 'J a kill through Stop-RepoGhoztty is not reported as a death'
$jDir = Join-Path $Repo ('temp\gui-postmortem-j-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
New-Item -ItemType Directory -Path $jDir -Force | Out-Null
try {
    $jExe = Join-Path $jDir 'jsleeper.exe'
    Copy-Item -LiteralPath $env:ComSpec -Destination $jExe -Force
    $td4 = New-TestDesktop
    $jKill = Start-OnTestDesktop -Exe $jExe -Arguments @('/c', 'ping -n 30 127.0.0.1 >nul')
    $jDie = Start-OnTestDesktop -Exe $jExe -Arguments @('/c', 'ping -n 2 127.0.0.1 >nul & exit 5')
    $jDieGone = Wait-Gone -ProcessId $jDie.Pid -TimeoutSec 60
    Assert 'J1 the self-exiting child exited before the stop' $jDieGone
    $jStopped = Stop-RepoGhoztty -Exe $jExe -AppOnly -SettleMs 0
    Assert 'J2 Stop-RepoGhoztty stopped the long-running child' ($jStopped -ge 1)
    Clear-LastGuiPostmortem
    $jCount = Write-TestDesktopPostmortems -WaitSeconds 1
    # Get-LastGuiPostmortem holds only the LAST block printed, so J4 counts
    # blocks rather than searching text: the killed launch was started first
    # and its block, if any, would already have been overwritten by J3's.
    $jBlock = (@(Get-LastGuiPostmortem) -join "`n")
    Assert 'J3 the child that died on its own is still reported' `
        ($jBlock -like "*pid $($jDie.Pid)*" -and $jBlock -like '*exited with 5*')
    Assert "J4 the child Stop-RepoGhoztty killed is not reported (blocks: $jCount, want 1)" ($jCount -eq 1)
    $jRec = @(Get-TestLaunchRecords | Where-Object { $_.Pid -eq $jKill.Pid })
    Assert 'J5 the stopped launch is on the record as killed' ($jRec.Count -eq 1 -and $jRec[0].Killed)
    Remove-TestDesktop
} finally {
    Remove-Item -Recurse -Force $jDir -ErrorAction SilentlyContinue
}

# ------------- K. 0xFFFFFFFF with no harness kill is still a crash (T1363)

# WHY. Sections F and J silence the teardown's own kills, which exit with
# TerminateProcess's 0xFFFFFFFF. That code is indistinguishable by value from
# an exception code, so the silence must come from the kill mark and never from
# the value: a child that exits -1 ON ITS OWN has to keep the CRASHED verdict.
# Without this section, widening ConvertTo-GuiExitVerdict's "not a crash" range
# would pass every other check here.
Write-Host 'K an unkilled 0xFFFFFFFF exit is still reported (as KILLED FROM OUTSIDE, T2054)'
$td5 = New-TestDesktop
$kDie = Start-OnTestDesktop -Exe $env:ComSpec -Arguments @('/c', 'ping -n 2 127.0.0.1 >nul & exit -1')
$kGone = Wait-Gone -ProcessId $kDie.Pid -TimeoutSec 60
Assert 'K1 the -1 child exited on its own' $kGone
Clear-LastGuiPostmortem
$kCount = Write-TestDesktopPostmortems -WaitSeconds 1
$kBlock = (@(Get-LastGuiPostmortem) -join "`n")
Assert "K2 the unkilled -1 exit is reported (blocks: $kCount, want 1)" `
    ($kCount -eq 1 -and $kBlock -like "*pid $($kDie.Pid)*")
# T2054: reported, but as what it is - an outside TerminateProcess - so the
# reader goes looking for the script that killed it, not for a crash.
Assert 'K3 its verdict is KILLED FROM OUTSIDE - 0xFFFFFFFF' ($kBlock -like '*verdict : KILLED FROM OUTSIDE - 0xFFFFFFFF*')
$kRec = @(Get-TestLaunchRecords | Where-Object { $_.Pid -eq $kDie.Pid })
Assert 'K4 the launch is not on the record as killed' ($kRec.Count -eq 1 -and -not $kRec[0].Killed)
# T1685: the verdict names what the code almost always means - an outside
# TerminateProcess(-1), the exit Stop-Process / Process.Kill leave - instead of
# "unnamed NTSTATUS", which sent that card hunting for an in-app crash.
Assert 'K5 the 0xFFFFFFFF verdict names the outside-kill signature' `
    ($kBlock -like '*0xFFFFFFFF exit -1*Stop-Process*' -and $kBlock -notlike '*0xFFFFFFFF unnamed NTSTATUS*')
# T2054: the block never says CRASHED for it, carries the suspects line, and does
# not send the reader to WER or a dump an outside kill can never have written.
Assert 'K6 the -1 block says neither CRASHED nor WER/dump, and names suspects' `
    ($kBlock -notlike '*CRASHED*' -and $kBlock -like '*suspects:*' -and
     $kBlock -notlike '*WER     :*' -and $kBlock -notlike '*dump    : none*')
Remove-TestDesktop

# K7 (T2054): the suspect list actually finds a repo script that is running. A
# planted PowerShell runs a sleeper from a `scripts\` path; it must be listed,
# and this script's own pid must not be (it is never its own suspect).
$kSusDir = Join-Path $tmp 'scripts'
New-Item -ItemType Directory -Path $kSusDir -Force | Out-Null
$kSusPs1 = Join-Path $kSusDir 'gpm-suspect.ps1'
Set-Content -LiteralPath $kSusPs1 -Value 'Start-Sleep -Seconds 60' -Encoding ASCII
$kSus = Start-Process -FilePath 'powershell.exe' -ArgumentList @('-NoProfile', '-File', "`"$kSusPs1`"") -WindowStyle Hidden -PassThru
try {
    $kFound = @()
    $kDeadline = (Get-Date).AddSeconds(15)
    do {
        $kFound = @(Get-GuiKillSuspects)
        if (@($kFound | Where-Object { $_ -like "pid $($kSus.Id) *gpm-suspect.ps1" }).Count -gt 0) { break }
        Start-Sleep -Milliseconds 300
    } while ((Get-Date) -lt $kDeadline)
    Assert "K7 a running repo script is named as a suspect (got: $($kFound -join '; '))" `
        (@($kFound | Where-Object { $_ -like "pid $($kSus.Id) *gpm-suspect.ps1" }).Count -eq 1)
    Assert 'K8 this script is never its own suspect' `
        (@($kFound | Where-Object { $_ -like "pid $PID *" }).Count -eq 0)
} finally {
    Stop-Process -Id $kSus.Id -Force -ErrorAction SilentlyContinue
}

# ------------- L. a bare Stop-Process on a harness launch is not a crash (T1550)

# WHY. Sections F and J cover the two kills that marked their records by hand.
# About seventy scripts stop the app they launched with a bare
# `Stop-Process -Id $app.Pid` instead (caption-bar.ps1 drops its windowless first
# instance that way), and every one of those green runs ended with `CRASHED -
# 0xFFFFFFFF`. The library now marks the record inside Stop-Process itself, so
# all three spellings below must be silent. L4 is the teeth: a launch that died
# on its own BEFORE a script stopped its pid is still reported, so the mark is
# per live pid at the moment of the kill rather than a blanket silence.
Write-Host 'L a bare Stop-Process on a harness launch is not reported as a death'
$td6 = New-TestDesktop
$lById = Start-OnTestDesktop -Exe $env:ComSpec -Arguments @('/c', 'ping -n 30 127.0.0.1 >nul')
$lByPipe = Start-OnTestDesktop -Exe $env:ComSpec -Arguments @('/c', 'ping -n 30 127.0.0.1 >nul')
$lPositional = Start-OnTestDesktop -Exe $env:ComSpec -Arguments @('/c', 'ping -n 30 127.0.0.1 >nul')
$lDie = Start-OnTestDesktop -Exe $env:ComSpec -Arguments @('/c', 'ping -n 2 127.0.0.1 >nul & exit -1')
$lDieGone = Wait-Gone -ProcessId $lDie.Pid -TimeoutSec 60
Assert 'L1 the self-exiting -1 child exited before the stop' $lDieGone
Stop-Process -Id $lById.Pid -Force -ErrorAction SilentlyContinue
Get-Process -Id $lByPipe.Pid -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
Stop-Process $lPositional.Pid -Force -ErrorAction SilentlyContinue
Stop-Process -Id $lDie.Pid -Force -ErrorAction SilentlyContinue
$lAllGone = (Wait-Gone -ProcessId $lById.Pid -TimeoutSec 10) -and
    (Wait-Gone -ProcessId $lByPipe.Pid -TimeoutSec 10) -and
    (Wait-Gone -ProcessId $lPositional.Pid -TimeoutSec 10)
Assert 'L2 all three spellings of Stop-Process actually stopped their child' $lAllGone
Clear-LastGuiPostmortem
$lCount = Write-TestDesktopPostmortems -WaitSeconds 1
$lBlock = (@(Get-LastGuiPostmortem) -join "`n")
Assert "L3 the three stopped children are not reported (blocks: $lCount, want 1)" ($lCount -eq 1)
Assert 'L4 the child that died on its own is still reported (KILLED FROM OUTSIDE - 0xFFFFFFFF since T2054)' `
    ($lBlock -like "*pid $($lDie.Pid)*" -and $lBlock -like '*verdict : KILLED FROM OUTSIDE - 0xFFFFFFFF*')
$lMarked = @(Get-TestLaunchRecords | Where-Object {
        $_.Killed -and @($lById.Pid, $lByPipe.Pid, $lPositional.Pid) -contains $_.Pid })
Assert "L5 all three stopped launches are on the record as killed (got $($lMarked.Count))" ($lMarked.Count -eq 3)
$lDieRec = @(Get-TestLaunchRecords | Where-Object { $_.Pid -eq $lDie.Pid })
Assert 'L6 the already-dead launch was NOT marked killed by the later stop' `
    ($lDieRec.Count -eq 1 -and -not $lDieRec[0].Killed)
$lForeign = Start-Process -FilePath $env:ComSpec -ArgumentList '/c', 'ping -n 30 127.0.0.1 >nul' -WindowStyle Hidden -PassThru
Stop-Process -Id $lForeign.Id -Force -ErrorAction SilentlyContinue
Assert 'L7 Stop-Process still stops a pid the harness never launched' (Wait-Gone -ProcessId $lForeign.Id -TimeoutSec 10)
Remove-TestDesktop

# ------------- M. the right dump, from a sandboxed run, and no guessing (T4668)

# WHY. A release-lineage run points LOCALAPPDATA at a sandbox, and the finder
# expanded the dump folder from it: the dump sat in the user's real folder while
# the block said capture was not armed. Looking in the real, SHARED folder then
# makes the pid and the age the only things between a reader and somebody else's
# stack, so both are controlled for here.
Write-Host 'M a sandboxed run finds its own dump and nobody else''s'
$mPlant = Join-Path $tmp 'planted'
New-Item -ItemType Directory -Path $mPlant -Force | Out-Null
$mStart = Get-Date
foreach ($p in @(4242, 5151)) { [IO.File]::WriteAllText((Join-Path $mPlant "m.exe.$p.dmp"), 'x') }
(Get-Item (Join-Path $mPlant 'm.exe.4242.dmp')).LastWriteTime = $mStart.AddHours(-1)
$mFind = @{ ExeNames = @('m.exe'); Since = $mStart.AddSeconds(-5); WaitSeconds = 0; Folder = $mPlant }
Assert 'M1 a stale dump from a reused pid is rejected, and a fresh one from another pid is not taken instead' `
    ($null -eq (Find-WerCrashDump @mFind -ProcessId 4242))
$mHit = Find-WerCrashDump @mFind -ProcessId 5151
Assert 'M2 the fresh dump of the asked-for pid is found (positive control)' `
    ($null -ne $mHit -and $mHit.Name -eq 'm.exe.5151.dmp')

$mKeyWas = $env:GHOZTTY_WER_KEY_ROOT
$mLocalWas = $env:LOCALAPPDATA
try {
    # Two keys that are only ever READ: one that exists and one that does not.
    $env:GHOZTTY_WER_KEY_ROOT = 'HKCU:\Software\Microsoft'
    $mOn = Get-GuiDumpAbsence -Name 'm.exe' -ProcessId 4242
    Assert "M3 a missing dump with capture on says not found, not unarmed (got: $mOn)" `
        ($mOn -like 'none found for pid 4242 in *' -and $mOn -notlike '*not armed*')
    $env:GHOZTTY_WER_KEY_ROOT = 'HKCU:\Software\ghoztty-no-such-key'
    $mOff = Get-GuiDumpAbsence -Name 'm.exe' -ProcessId 4242
    Assert "M4 capture that really is off is still named (got: $mOff)" ($mOff -like '*not armed*')
    $env:GHOZTTY_WER_KEY_ROOT = $mKeyWas

    $env:LOCALAPPDATA = Join-Path $tmp 'sandbox'
    if (-not (Test-Path $avExe)) {
        Skip 'M5-M7 (crasher did not build)'; $script:skipped += 2
    } elseif (-not (Get-WerLocalDumpConfig -ExeName 'av.exe').Armed) {
        Skip 'M5-M7 (WER LocalDumps is not armed on this box)'; $script:skipped += 2
    } else {
        $td7 = New-TestDesktop
        $mAv = Start-OnTestDesktop -Exe $avExe -StdErr (Join-Path $tmp 'm.err.log')
        Assert 'M5 the sandboxed crasher died' (Wait-Gone -ProcessId $mAv.Pid -TimeoutSec 60)
        $mr = Write-TestGuiPostmortem -ProcessId $mAv.Pid -WaitSeconds 40
        Assert "M6 its own dump is found outside the sandbox (got: $($mr.DumpPath))" `
            ($mr.DumpPath -and (Split-Path -Leaf $mr.DumpPath) -eq "av.exe.$($mAv.Pid).dmp" -and
             $mr.DumpPath -notlike "$($env:LOCALAPPDATA)*")
        Assert 'M7 any event record shown is this pid''s' `
            ($null -eq $mr.CrashEvent -or [Convert]::ToInt32($mr.CrashEvent.ProcessId, 16) -eq $mAv.Pid)
        Remove-TestDesktop
    }
} finally {
    $env:LOCALAPPDATA = $mLocalWas
    $env:GHOZTTY_WER_KEY_ROOT = $mKeyWas
}

Complete-TestBody

} finally {
    Remove-TestDesktop
    Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue
}

# A clean green run stamps the covered files (T783) so scripts\guard-due.ps1 can
# answer "has this been run against the code as it now stands?". A run with
# skipped arms does not stamp - the question is about coverage, not about
# whether the script exited zero.
if ($script:failures -eq 0 -and $script:skipped -eq 0) {
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $Repo 'scripts\guard-due.ps1') `
        update -Guard gui-postmortem -Repo $Repo 2>&1 | ForEach-Object { "  $_" }
}

""
Write-TestVerdict -Pass ($script:asserted - $script:failures) -Fail $script:failures -Skipped $script:skipped
