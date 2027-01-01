<#
.SYNOPSIS
    T527 - say WHY a process an acceptance run launched is gone.

.DESCRIPTION
    Twice on 2026-08-06 the Debug GUI vanished in the middle of an acceptance
    run: no panic, no `error:`, the stderr log simply stopped after a normal
    line. Twenty-six later asserts then failed for the wrong reason, and the
    only thing anybody could say afterwards was "the app died". Nothing in the
    harness had read the ONE number that separates the two possible stories -
    the process exit code. An unhandled exception leaves an NTSTATUS there
    (0xC0000005 and friends) and a matching `Application Error` record in the
    Windows Application log; a `ExitProcess`/`abort` from the app or one of its
    dependencies leaves an ordinary small integer and no record at all. Those
    are different bugs with different fixes, and the harness threw the
    distinction away every time.

    This library is the missing read. Give it a pid (and, where the caller has
    it, the process object it launched and the stderr log it pointed the child
    at) and it answers with a verdict a human can act on:

        GUI POSTMORTEM ghoztty.exe pid 43112
          verdict : CRASHED - 0xC0000005 STATUS_ACCESS_VIOLATION
          ...

    It never launches anything and never kills anything - it only reads - so it
    is safe to call from a `finally`, from a SETUP FAIL branch, and from the
    teardown path that runs after a script has already given up.

.NOTES
    Dot-source it:  . "$PSScriptRoot\lib\GuiPostmortem.ps1"
    `lib\TestDesktop.ps1` already does, and records a launch for every process
    it starts, so a GUI script gets the automatic teardown report for free.
    ASCII only, PowerShell 5.1 compatible.
#>

$script:GUIPM_REPO = (Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSScriptRoot)))
. (Join-Path $script:GUIPM_REPO 'scripts\lib\CrashDiag.ps1')
# T809: the reader. floor-lane.ps1 has post-mortemed a crashed LANE binary out
# of the dump Windows already wrote since T460; the GUI half of the harness
# named the same file and never opened it. Same library, same three calls.
. (Join-Path $script:GUIPM_REPO 'scripts\lib\CrashDump.ps1')
# T2054: the kill-suspect list reads command lines from the kernel table, never WMI.
. (Join-Path $PSScriptRoot 'ProcessTable.ps1')

# Full NTSTATUS -> name, for the codes a Windows GUI process actually dies
# from. CrashDiag's table is keyed by LOW BYTE because that is all `zig build`
# leaves of a child's exit code; here the whole 32 bits survive, so the answer
# can be exact instead of a candidate list.
#
# Keyed by the printed hex STRING, not by a numeric literal. PowerShell 5.1
# parses `0xC0000005` as an Int32 and therefore as a NEGATIVE number, so a table
# written the obvious way answers nothing for the very codes it exists to name -
# which is exactly how the first run of this file reported an access violation
# as `unnamed NTSTATUS`.
$script:GUIPM_STATUS_NAME = @{
    '0x80000003' = 'STATUS_BREAKPOINT (a debugger break, or a Zig panic that reached __debugbreak)'
    '0xC0000005' = 'STATUS_ACCESS_VIOLATION'
    '0xC000001D' = 'STATUS_ILLEGAL_INSTRUCTION'
    '0xC0000025' = 'STATUS_NONCONTINUABLE_EXCEPTION'
    '0xC0000026' = 'STATUS_INVALID_DISPOSITION'
    '0xC000008C' = 'STATUS_ARRAY_BOUNDS_EXCEEDED'
    '0xC0000094' = 'STATUS_INTEGER_DIVIDE_BY_ZERO'
    '0xC0000096' = 'STATUS_PRIVILEGED_INSTRUCTION'
    '0xC00000FD' = 'STATUS_STACK_OVERFLOW'
    '0xC0000135' = 'STATUS_DLL_NOT_FOUND'
    '0xC0000142' = 'STATUS_DLL_INIT_FAILED'
    '0xC0000374' = 'STATUS_HEAP_CORRUPTION'
    '0xC0000409' = 'STATUS_STACK_BUFFER_OVERRUN (__fastfail)'
    '0xC000041D' = 'STATUS_FATAL_USER_CALLBACK_EXCEPTION (an exception escaped a window procedure)'
    '0xC0000602' = 'STATUS_FAIL_FAST_EXCEPTION'
    '0x40010004' = 'DBG_TERMINATE_PROCESS (something asked Windows to kill it)'
    # Not an exception code: exit -1 is what TerminateProcess(h, -1) leaves,
    # and that is the call PowerShell's Stop-Process and .NET's Process.Kill
    # make. Still reported (a child CAN exit -1 itself, section K), but named
    # so the reader looks for whoever stopped it before hunting a crash (T1685).
    '0xFFFFFFFF' = 'exit -1 (the TerminateProcess(-1) that Stop-Process / Process.Kill leave: usually an outside kill, not an exception)'
}

# 2^31 as an Int64. Written out rather than as `0x80000000`, for the reason in
# the comment above: that literal is Int32::MinValue here, and comparing an
# exit code against it makes every clean exit look like a crash.
$script:GUIPM_HIGH_BIT = 2147483648L

# The last block Write-GuiPostmortem printed, so a caller - the harness's own
# acceptance script above all - can assert on what a teardown reported without
# having to capture Write-Host output from its own process.
$script:GUIPM_LAST = @()

# Scratch the dump-stack writer appends into. A scriptblock passed to another
# module's -Writer runs in ITS scope, so a local `$stack += $s` inside one is
# thrown away; a script-scoped sink is the version that survives (PS 5.1).
$script:GUIPM_SINK = @()

# T3377: every block either writer printed this run, in order, each one an
# array of the exact lines that went to the host. Write-Host is the information
# stream in PS 5.1, and the floor's `& { ... } 2>&1 | Tee-Object` carries only
# streams 1 and 2 - so a crash this library diagnosed in teardown reached the
# console and NEVER the transcript Complete-TestTranscript preserves on a red
# run (the 2026-11-21 14:12 P1 red had a dump written one second earlier and a
# preserved transcript that said nothing about it). Transcript.ps1 reads this
# through Get-GuiPostmortemHostedBlocks and appends what the Tee missed.
$script:GUIPM_HOSTED = @()

<#
Turn a raw Win32 exit code into { IsCrash, Hex, Name }.

A process that ends through an unhandled exception exits with the exception
code, and every one of those has the high bit set - so the test is structural
rather than a lookup, and a status this table has never seen is still reported
as a crash (named `unnamed NTSTATUS`) instead of being read as a tidy exit.
#>
function ConvertTo-GuiExitVerdict {
    param([Parameter(Mandatory = $true)][int]$ExitCode)

    $u = ([int64]$ExitCode) -band 0xFFFFFFFFL
    $hex = '0x{0:X8}' -f $u
    if ($u -lt $script:GUIPM_HIGH_BIT) {
        return [pscustomobject]@{ IsCrash = $false; Hex = $hex; Name = '' }
    }
    $name = $script:GUIPM_STATUS_NAME[$hex]
    if (-not $name) { $name = 'unnamed NTSTATUS' }
    # T2054: 0xFFFFFFFF is the one high-bit code that is not an exception at
    # all. It is still an abnormal death (IsCrash stays true, so it is reported
    # and section K's teeth hold), but OutsideKill lets the verdict say what it
    # almost always is instead of sending the reader on a crash hunt.
    return [pscustomobject]@{ IsCrash = $true; Hex = $hex; Name = $name; OutsideKill = ($hex -eq '0xFFFFFFFF') }
}

<#
T2054: who could have killed it. Every PowerShell running a repo script right
now, other than this one - the shape of T2053, where lane A's agent-upgrade.ps1
teardown killed lane B's app by name and the card went hunting for a crash.
It is a snapshot taken at teardown, so a killer that already finished is not in
it; the line says so rather than implying an empty list clears everyone.
Never throws.
#>
function Get-GuiKillSuspects {
    $out = @()
    try {
        $rows = @(Get-OsProcess -Name @('powershell.exe', 'pwsh.exe') -CommandLine)
        foreach ($r in $rows) {
            if ($r.ProcessId -eq $PID) { continue }
            $cl = [string]$r.CommandLine
            $m = [regex]::Match($cl, '(?i)((?:test[\\/]win32|scripts)[\\/][\w\\/.-]+\.ps1)')
            if (-not $m.Success) { continue }
            $out += ('pid {0} {1}' -f $r.ProcessId, $m.Groups[1].Value)
        }
    } catch { $out = @() }
    # Unrolls: every call site wraps it in @(), so empty counts as zero.
    return $out
}

<#
Read the tail of a child's stderr log, and say whether it stops mid-line.

The T527 evidence was exactly this shape: the last line in the file was a
complete, ordinary `info(win32_ipc)` line and then nothing. That is worth
distinguishing from a file that ends halfway through a write, which says the
process died while the line was being flushed.
#>
function Get-GuiStdErrTail {
    param([string]$Path, [int]$Lines = 12)

    $out = [pscustomobject]@{ Found = $false; Tail = ''; EndsMidLine = $false; Bytes = 0 }
    if (-not $Path) { return $out }
    if (-not (Test-Path -LiteralPath $Path)) { return $out }
    $raw = ''
    try { $raw = [System.IO.File]::ReadAllText($Path) } catch { return $out }
    $out.Found = $true
    $out.Bytes = $raw.Length
    if ($raw.Length -gt 0) { $out.EndsMidLine = -not ($raw.EndsWith("`n")) }
    $all = @($raw -split "`r?`n" | Where-Object { $_ -ne '' })
    if ($all.Count -gt $Lines) { $all = $all[($all.Count - $Lines)..($all.Count - 1)] }
    $out.Tail = ($all -join "`n")
    return $out
}

<#
Any crash dump Windows kept for this process, if the box happens to have WER
LocalDumps armed. Absence is normal and is reported as such rather than as a
failure - arming LocalDumps writes under HKLM and needs elevation, which this
loop does not have.

Since T809 this is `Find-WerCrashDump` rather than a private glob of
`%LOCALAPPDATA%\CrashDumps`: that hard-coded folder is only the DEFAULT, a
box that has moved `DumpFolder` writes somewhere else entirely, and WER
finishes the file a beat AFTER the process disappears - so the old read raced
its own evidence and, on a box with a redirected folder, could never have found
it at all.

`-ProcessId` keeps the answer to THIS process (T4668): the folder is the user's
real one, shared with every concurrent worker and lane.
#>
function Get-GuiCrashDump {
    param(
        [Parameter(Mandatory = $true)][string]$Name,
        [datetime]$Since = [datetime]::MinValue,
        [int]$WaitSeconds = 10,
        [int]$ProcessId = 0
    )

    $since = $Since
    if ($since -eq [datetime]::MinValue) { $since = (Get-Date).AddMinutes(-30) }
    $hit = $null
    try { $hit = Find-WerCrashDump -ExeNames @($Name) -Since $since -WaitSeconds $WaitSeconds -ProcessId $ProcessId } catch { $hit = $null }
    if (-not $hit) { return $null }
    return $hit.FullName
}

<#
Why there is no dump to show, without guessing (T4668). "Not armed" is a claim
about the machine and is made only when the switch was read and is off; a dump
that simply was not found says that, and where it was looked for.
#>
function Get-GuiDumpAbsence {
    param([Parameter(Mandatory = $true)][string]$Name, [int]$ProcessId = 0)
    $cfg = $null
    try { $cfg = Get-WerLocalDumpConfig -ExeName $Name } catch { $cfg = $null }
    if (-not $cfg) { return 'none found (could not read whether Windows keeps dumps here)' }
    if (-not $cfg.Armed) { return 'none (WER LocalDumps is not armed on this box - see docs/claude/build.md)' }
    return "none found for pid $ProcessId in $($cfg.DumpFolder) (Windows does keep dumps here, so it was late, rotated out or never written)"
}

<#
Read a dump into the same stack answer `floor-lane.ps1` prints for a crashed
lane binary (T809).

`-Exe` is the binary that died, and all it is used for is its DIRECTORY: the
pdb sits beside the exe, and without it every frame degrades to module+offset.
The harness records the exe it launched, so the caller always has it.

Never throws. This is called from teardown and from SETUP FAIL branches, where
the one thing worse than no stack is an exception thrown over the top of the
failure the script was already reporting.
#>
function Get-GuiDumpAnalysis {
    param(
        [Parameter(Mandatory = $true)][string]$DumpPath,
        [string]$Exe = '',
        [int]$MaxFrames = 40,
        [int]$TimeoutSeconds = 180
    )

    $out = [pscustomobject]@{ Ran = $false; Why = ''; Result = $null }
    if (-not (Get-CdbPath)) {
        $out.Why = 'no cdb.exe found, so the dump was not read (scripts\crash-catch.ps1 explains where it is looked for)'
        return $out
    }
    $sym = ''
    if ($Exe -and (Test-Path -LiteralPath $Exe)) { $sym = Split-Path -Parent $Exe }
    try {
        $out.Result = Invoke-CrashDumpAnalysis -DumpPath $DumpPath -SymbolPath $sym `
            -MaxFrames $MaxFrames -TimeoutSeconds $TimeoutSeconds -Repo $script:GUIPM_REPO
        $out.Ran = $true
    }
    catch {
        $out.Why = "reading the dump failed: $($_.Exception.Message)"
    }
    return $out
}

<#
The whole diagnosis for one process.

`-Process` is the System.Diagnostics.Process the caller launched. It is what
makes the exit code readable AT ALL after the process is gone: Windows keeps
the code only while some handle to the process is open, and the harness caches
one at launch for exactly this reason. Without it the answer degrades to
"gone, exit code unknown" rather than lying.

`-WaitSeconds` gives the Application log time to catch up - WER writes its
record a beat after the process disappears - and is only paid when the exit
code says a crash is plausible, so the healthy path costs nothing.
#>
function Get-GuiPostmortem {
    param(
        [Parameter(Mandatory = $true)][int]$ProcessId,
        [string]$Name = '',
        $Process = $null,
        [string]$StdErr = '',
        [datetime]$Since = [datetime]::MinValue,
        [int]$WaitSeconds = 20,
        [string]$Exe = '',
        [switch]$NoDumpRead
    )

    $alive = $false
    try { $alive = $null -ne (Get-Process -Id $ProcessId -ErrorAction Stop) } catch { $alive = $false }

    $exit = $null
    if (-not $alive -and $Process) {
        try { if ($Process.HasExited) { $exit = [int]$Process.ExitCode } } catch { $exit = $null }
    }

    $verdictLine = ''
    $crashed = $false
    $outside = $false
    $suspects = @()
    $hex = ''
    $status = ''
    if ($alive) {
        $verdictLine = 'still running'
    } elseif ($null -eq $exit) {
        $verdictLine = 'gone, and no handle was held so Windows no longer has its exit code'
    } else {
        $v = ConvertTo-GuiExitVerdict -ExitCode $exit
        $hex = $v.Hex
        $status = $v.Name
        $crashed = $v.IsCrash
        $outside = [bool]$v.OutsideKill
        if ($outside) {
            # T2054: not CRASHED. Nothing in the app raised; something outside
            # called TerminateProcess. Say where to look instead.
            $verdictLine = "KILLED FROM OUTSIDE - $hex $status - look for a script that kills by name or command line, not for a crash in the app"
            $suspects = @(Get-GuiKillSuspects)
        } elseif ($crashed) {
            $verdictLine = "CRASHED - $hex $status"
        } elseif ($exit -eq 0) {
            $verdictLine = 'exited cleanly (0)'
        } else {
            $verdictLine = "exited with $exit ($hex) - an ordinary exit code, so this was a deliberate ExitProcess/abort somewhere, NOT an unhandled exception"
        }
    }

    $evt = $null
    $dump = $null
    $dumpNone = 'none looked for (the exe name is not known)'
    $analysis = $null
    # An outside kill raises nothing, so WER writes no record and no dump: the
    # 20-second wait for one would only delay the verdict (T2054).
    if ($crashed -and -not $outside) {
        $since = $Since
        if ($since -eq [datetime]::MinValue) { $since = (Get-Date).AddMinutes(-30) }
        $like = ''
        if ($Name) { $like = $Name }
        $deadline = (Get-Date).AddSeconds($WaitSeconds)
        while ($null -eq $evt) {
            $found = @(Get-ProcessCrashEvent -Since $since -NameLike $like)
            if ($found.Count -gt 0) {
                $mine = @($found | Where-Object { $_.ProcessId -eq ('0x{0:x}' -f $ProcessId) })
                # Never another pid's record: it would describe a different crash.
                if ($mine.Count -gt 0) { $evt = $mine[-1]; break }
            }
            if ((Get-Date) -ge $deadline) { break }
            Start-Sleep -Seconds 2
        }
        # Windows logged this very crash, so a dump is coming: one was measured
        # landing 16 s after its event under load (T4676).
        $dumpWait = if ($evt) { 30 } else { 10 }
        if ($Name) {
            $dump = Get-GuiCrashDump -Name $Name -Since $since -WaitSeconds $dumpWait -ProcessId $ProcessId
            if (-not $dump) { $dumpNone = Get-GuiDumpAbsence -Name $Name -ProcessId $ProcessId }
        }
        # T809: and READ it. This is the only evidence of the crash that
        # actually happened - a GUI app cannot be re-run into the same fault the
        # way a lane binary can - and until now the block named the file and
        # stopped there, leaving a reader with a path and a dead pipe.
        if ($dump -and -not $NoDumpRead) { $analysis = Get-GuiDumpAnalysis -DumpPath $dump -Exe $Exe }
    }

    $tail = Get-GuiStdErrTail -Path $StdErr

    return [pscustomobject]@{
        ProcessId     = $ProcessId
        Name          = $Name
        Alive         = $alive
        ExitCode      = $exit
        ExitCodeHex   = $hex
        Status        = $status
        Crashed       = $crashed
        KilledOutside = $outside
        KillSuspects  = $suspects
        Verdict       = $verdictLine
        CrashEvent    = $evt
        DumpPath      = $dump
        DumpNone      = $dumpNone
        DumpRead      = $(if ($analysis) { $analysis.Ran } else { $false })
        DumpWhy       = $(if ($analysis) { $analysis.Why } else { '' })
        DumpAnalysis  = $(if ($analysis) { $analysis.Result } else { $null })
        StdErrFound   = $tail.Found
        StdErrTail    = $tail.Tail
        StdErrMidLine = $tail.EndsMidLine
    }
}

<#
Print one diagnosis as a block, and remember it.

Everything here goes through Write-Host on purpose: this is called from
teardown and from SETUP FAIL branches, where a script's own pipeline output is
its verdict line and must not be polluted.
#>
function Write-GuiPostmortem {
    param([Parameter(Mandatory = $true)]$Report, [string]$Indent = '  ')

    $lines = @()
    $who = $Report.Name
    if (-not $who) { $who = 'process' }
    $lines += "GUI POSTMORTEM $who pid $($Report.ProcessId)"
    $lines += "  verdict : $($Report.Verdict)"
    if ($Report.KilledOutside) {
        $sus = @($Report.KillSuspects)
        if ($sus.Count -gt 0) {
            $lines += '  suspects: repo scripts running at teardown (any of them may have stopped it):'
            foreach ($s in $sus) { $lines += "    | $s" }
        } else {
            $lines += '  suspects: no other repo script is running now (a killer that already finished leaves no trace here)'
        }
    } elseif ($Report.CrashEvent) {
        $e = $Report.CrashEvent
        $lines += "  WER     : $($e.App) $($e.ExceptionCode) $($e.ExceptionName) in $($e.Module) +$($e.FaultOffset) at $($e.Time)"
    } elseif ($Report.Crashed) {
        $lines += '  WER     : no Application Error record found for it (the log may lag, or WER is disabled here)'
    }
    if ($Report.DumpPath) {
        $lines += "  dump    : $($Report.DumpPath)"
        # T809: the stack out of that dump, indented into this block so the one
        # thing a reader wants - where it fell over - is in the same place as
        # the verdict rather than behind a command they have to think to run.
        if ($Report.DumpAnalysis) {
            $stack = @()
            $null = Write-CrashDumpStack -Result $Report.DumpAnalysis -MaxFrames 14 -Writer { param($s) $script:GUIPM_SINK += $s }
            $stack = @($script:GUIPM_SINK)
            $script:GUIPM_SINK = @()
            foreach ($l in $stack) { $lines += ('  ' + $l) }
        } elseif ($Report.DumpWhy) {
            $lines += "  stack   : $($Report.DumpWhy)"
        }
    } elseif ($Report.Crashed -and -not $Report.KilledOutside) {
        $lines += "  dump    : $($Report.DumpNone)"
    }
    if ($Report.StdErrFound) {
        $note = if ($Report.StdErrMidLine) { ' (the file stops MID-LINE, so it died while writing)' } else { ' (the file ends on a complete line, so it died between writes)' }
        $lines += "  stderr  :$note"
        foreach ($l in ($Report.StdErrTail -split "`n")) { if ($l) { $lines += "    | $l" } }
    }

    $script:GUIPM_LAST = $lines
    Write-GuiPostmortemHosted -Lines $lines -Indent $Indent
    return
}

# T3377: the one way a block reaches the host - printed, and remembered for
# Complete-TestTranscript, which runs after the Tee has closed its file.
function Write-GuiPostmortemHosted {
    param([string[]]$Lines = @(), [string]$Indent = '  ')
    $out = @($Lines | ForEach-Object { $Indent + $_ })
    if ($out.Count -eq 0) { return }
    $script:GUIPM_HOSTED += , $out
    foreach ($l in $out) { Write-Host $l }
}

# Every block printed this run, oldest first; each element is a string[].
# `return ,` so a single block is not unrolled into its lines at the call site.
function Get-GuiPostmortemHostedBlocks {
    return , @($script:GUIPM_HOSTED)
}

function Clear-GuiPostmortemHostedBlocks {
    $script:GUIPM_HOSTED = @()
}

<#
A crash of one of OUR binaries that no launch record can account for (T809).

WHY THIS EXISTS. `Write-TestDesktopPostmortems` can only diagnose a pid the
harness launched, and the app is routinely NOT one: `+new-window` auto-spawns
ghoztty.exe from inside the CLI process (`performIpc` in
`src/apprt/win32/App.zig`), so the process that owns the window - the one that
dies and leaves every later `+read` reporting a closed pipe - was never
launched through `Start-OnTestDesktop` and has no handle, no exit code and no
record. The dump Windows wrote does not care: it is on disk, named after the
exe, stamped with the moment it died. This finds the ones this run made and
reads them.

`-ExePaths` also decides whose crash it is (T4668): the dump folder is shared
with the user's installed app and every other worker, so a dump is only this
run's when it was taken of the exe this run uses. A name with no known path is
not filtered.

`-ExcludePaths` is the dumps a per-pid postmortem already reported, so the same
crash is never printed twice.

Returns the number of blocks printed; prints nothing when there are none, which
is what every healthy run looks like.
#>
function Write-GuiUnclaimedCrashDump {
    param(
        [Parameter(Mandatory = $true)][string[]]$ExeNames,
        [Parameter(Mandatory = $true)][datetime]$Since,
        [string[]]$ExcludePaths = @(),
        [hashtable]$ExePaths = @{},
        [string]$Indent = '  '
    )

    $n = 0
    foreach ($name in $ExeNames) {
        $dump = $null
        # WaitSeconds 0: this runs in teardown behind a per-pid sweep that has
        # already paid the wait, and a sweep that idles for 20s per exe on every
        # clean run would be a tax on the 99% case.
        $exe = ''
        if ($ExePaths.ContainsKey($name)) { $exe = [string]$ExePaths[$name] }
        try { $dump = Find-WerCrashDump -ExeNames @($name) -Since $Since -WaitSeconds 0 -ModulePath $exe -ExcludePaths $ExcludePaths } catch { $dump = $null }
        if (-not $dump) { continue }

        $lines = @()
        $lines += "GUI POSTMORTEM $name - a crash this run left behind that no launched pid accounts for"
        $lines += "  why     : it was not started through this harness (an auto-spawned app, or a child of one), so there is no exit code - but Windows kept the dump"
        $lines += "  dump    : $($dump.FullName)"
        $a = Get-GuiDumpAnalysis -DumpPath $dump.FullName -Exe $exe
        if ($a.Result) {
            $null = Write-CrashDumpStack -Result $a.Result -MaxFrames 14 -Writer { param($s) $script:GUIPM_SINK += $s }
            foreach ($l in @($script:GUIPM_SINK)) { $lines += ('  ' + $l) }
            $script:GUIPM_SINK = @()
        } elseif ($a.Why) {
            $lines += "  stack   : $($a.Why)"
        }

        $script:GUIPM_LAST = $lines
        Write-GuiPostmortemHosted -Lines $lines -Indent $Indent
        $n++
    }
    return $n
}

# The lines Write-GuiPostmortem printed last. Empty when nothing has been
# reported, which is what a healthy run looks like.
function Get-LastGuiPostmortem {
    return @($script:GUIPM_LAST)
}

function Clear-LastGuiPostmortem {
    $script:GUIPM_LAST = @()
}
