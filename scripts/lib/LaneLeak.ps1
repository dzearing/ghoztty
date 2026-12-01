<#
.SYNOPSIS
    Find, explain and reap the test binaries a floor lane leaves running after
    it has already reported its verdict (T837).

.DESCRIPTION
    Measured 2026-08-14: the agent lane printed `LANE agent PASS in 191s` and
    stopped writing its log at 14:15:20, while `ghoztty-agent-test.exe` (pid
    4136) and `ghoztty-agent-core-test.exe` (pid 14704) -- both started 14:12:14
    by that lane -- were still alive at 14:40 with their CPU frozen at ~122s.
    Nothing looked for them: floor-lane.ps1 sweeps leaked WebView2 hosts and
    reports `leaked webview hosts swept: N`, and a leaked TEST BINARY was
    invisible to that filter (it is neither an msedgewebview2.exe nor a member
    of the lane's process tree once the tree is gone).

    So the first job here is COUNTING, not cleaning: a leak nobody measures is
    a leak that gets rediscovered by accident every few weeks. Every lane run
    now ends with a `leaked test binaries: N` number, on the same line as the
    webview count, whether or not anything leaked.

    Identity, and why it cannot just be "a test binary is running": the lane's
    process tree is already gone when we look, so parentage is not available.
    A leak is therefore a process that (a) carries one of the lane's test-binary
    names, (b) was NOT running when this lane started, and (c) was created at or
    after this lane started. (b) is what keeps a sweep from reaching into a
    binary somebody else was already running -- including a debugger session a
    human left attached -- and (c) is belt and braces on top of it.

    (a)-(c) alone cannot separate a SECOND run overlapping this one, and since
    T841 that overlap is SCHEDULED rather than forbidden: the idle soak daemon
    runs floor lanes in the box's idle time, by design, while a turn is running.
    On 2026-09-18 a soak round therefore reaped a turn's `ghostty-test.exe` --
    same name, started after the round's own lane -- and the turn's lane died at
    exit 255 with nothing printed, wearing the costume of the crash the soak
    exists to hunt. So there is a fourth rule, (d): the process's image must live
    under one of THIS run's build roots (T1648). Two builds on one box write
    their test binaries to different cache paths, which separates them exactly.

    Functions, split so the caller owns the policy and a test can drive each
    one without staging a real 30-minute lane:

      Get-LaneTestProcess    the test binaries alive right now
      Get-LeakedLaneProcess  ...minus the ones that were already there, plus the
                             created-after-the-lane-started rule, plus the
                             built-where-this-run-builds rule
      Get-LaneBuildRoot      where a lane's command builds its binaries, from
                             its --cache-dir / --prefix / --global-cache-dir
      Split-LaneLeakByRoot   candidates split into this run's and somebody
                             else's, by image path
      Test-PathUnderRoot     is this path inside that directory?
      Get-LeakedProcessStack a non-invasive `cdb -pv -p <pid>` stack for one of
                             them, which is what turns "it leaked again" into a
                             named wait
      Get-SelfSpawnedTestPids  the pids in a live tree that are a test binary
                             under a test binary -- the shape of a self-spawn,
                             and the CPU the stall detector must not count
      Test-BuildRunnerCommandLine  did the build runner launch this, or did the
                             code under test launch its own image?
      Invoke-LaneLeakSweep   report each leak loudly, capture its stack, kill it

    Explaining before killing is the point of the ordering: the sweep is
    cleanup, and cleanup that destroys the evidence guarantees the underlying
    bug is still unexplained the next time it happens.
#>

function Get-LaneTestProcess {
    <#
    .SYNOPSIS
        Live processes whose image name is one of the lane's test binaries.
    .OUTPUTS
        One object per process: ProcessId, Name, ExecutablePath, CreationDate,
        CpuSeconds. Empty when nothing matches, which is the normal case.
    #>
    param([Parameter(Mandatory)][string[]]$ExeNames)
    $out = @()
    foreach ($n in $ExeNames) {
        if (-not $n) { continue }
        $procs = Get-CimInstance Win32_Process -Filter "Name='$n'" -ErrorAction SilentlyContinue
        foreach ($p in $procs) {
            $cpu = 0.0
            if ($null -ne $p.UserModeTime) {
                $cpu = [math]::Round(([double]$p.UserModeTime + [double]$p.KernelModeTime) / 10000000.0, 1)
            }
            $out += [pscustomobject]@{
                ProcessId       = [int]$p.ProcessId
                ParentProcessId = [int]$p.ParentProcessId
                Name            = [string]$p.Name
                ExecutablePath  = [string]$p.ExecutablePath
                # The command line is what NAMES the leak's cause: the build
                # runner launches a test binary with `--listen=-`, and anything
                # else is the code under test spawning its own image (T933).
                CommandLine     = [string]$p.CommandLine
                CreationDate    = $p.CreationDate
                CpuSeconds      = $cpu
            }
        }
    }
    # Plain return, no comma: callers wrap in @(). A `return ,$out` makes an
    # EMPTY result count as one item at an @() call site (PS 5.1 trap).
    return $out
}

function Test-PathUnderRoot {
    <#
    .SYNOPSIS
        Does $Path sit inside one of $Roots?
    .DESCRIPTION
        Full-path, case-insensitive, boundary-safe: a root is compared with a
        trailing separator, so `D:\zig-out2\x.exe` is NOT under `D:\zig-out`.
        Neither path has to exist -- the candidate's image may already be gone.
    #>
    param([string]$Path, [string[]]$Roots)
    if (-not $Path) { return $false }
    $p = $Path
    try { $p = [System.IO.Path]::GetFullPath($Path) } catch {}
    foreach ($r in @($Roots)) {
        if (-not $r) { continue }
        $full = $r
        try { $full = [System.IO.Path]::GetFullPath($r) } catch {}
        if (-not $full.EndsWith('\')) { $full += '\' }
        if ($p.StartsWith($full, [System.StringComparison]::OrdinalIgnoreCase)) { return $true }
    }
    return $false
}

function Get-LaneBuildRoot {
    <#
    .SYNOPSIS
        The directories a lane could have built a test binary into.
    .DESCRIPTION
        This is the answer to "whose binary is that?" (T1648). A zig build
        writes its test binaries under the caches and prefix it was given, so
        two builds on one box put their `ghostty-test.exe` at two different
        paths -- which is the only thing that separates them once the process
        tree is gone and the names are identical.

        A command carrying an explicit `--cache-dir` / `--prefix` is ISOLATED by
        construction (that is what the soak daemon's rounds do), so those paths
        are the whole answer and the repo is deliberately NOT added: a round
        that builds into its own scratch tree has no claim on a binary sitting
        in the repo's `.zig-cache`.

        A command with neither -- an ordinary floor lane -- builds into the local
        cache, which zig resolves against the cwd as `<repo>\.zig-cache`. That
        is where every lane test binary on this box actually lives.

        The GLOBAL cache is deliberately not a root, for both shapes. Zig builds
        packages and the build runner there, never a test binary, and it is the
        one directory the soak and a turn SHARE -- so admitting it would hand
        both runs a claim on the same path and reopen T1648 the day zig starts
        writing a test binary into it.
    .OUTPUTS
        [string[]] directories. Empty only when the caller supplied nothing.
    #>
    param([string]$Command, [string]$RepoPath)
    $roots = @()
    if ($Command) {
        foreach ($opt in @('--cache-dir', '--prefix')) {
            # `--opt <value>` or `--opt=<value>`, value optionally quoted.
            $rx = [regex]::Escape($opt) + '(?:\s+|=)(?:"([^"]+)"|''([^'']+)''|([^\s"'']+))'
            foreach ($m in [regex]::Matches($Command, $rx)) {
                $v = if ($m.Groups[1].Success) { $m.Groups[1].Value }
                elseif ($m.Groups[2].Success) { $m.Groups[2].Value }
                else { $m.Groups[3].Value }
                if ($v) { $roots += $v }
            }
        }
    }
    if ($roots.Count -eq 0 -and $RepoPath) { $roots += $RepoPath }
    return $roots
}

function Split-LaneLeakByRoot {
    <#
    .SYNOPSIS
        Split leak candidates into the ones this run built and the ones it did
        not.
    .DESCRIPTION
        The baseline rule above ("a matching name that was not running when this
        lane started") cannot separate two CONCURRENT runs, and as of T841 that
        overlap is scheduled: the idle soak daemon runs lanes in the box's idle
        time, on purpose, while a turn is running. Its round then found the
        turn's `ghostty-test.exe` -- a name it shares, started after its own lane
        did -- took a stack of it and killed it, and the turn's lane died at exit
        255 with nothing printed. Measured twice on 2026-09-18.

        So identity is the build tree, not the name plus a clock. A candidate
        whose image does not live under one of this run's roots is somebody
        else's process, however new it is.
    .PARAMETER Roots
        This run's build roots (Get-LaneBuildRoot). EMPTY means no scoping is
        possible, and then nothing is dropped -- the sweep behaves as it did
        before, because a caller that cannot say where it built must not be
        silently disarmed.
    .PARAMETER Names
        The image names the rule applies to -- the SHARED test-binary names
        (`ghostty-test.exe` and friends), which is exactly the set where a
        second run can be mistaken for this one. A candidate carrying any other
        name is private to its caller by construction (floor-lane's
        -ExtraTestExeNames names a fixture nobody else runs, and a fixture lives
        wherever its harness put it), so it is never scoped out. Empty means
        scope everything.
    .OUTPUTS
        Mine / Foreign, each an array of the candidate objects.
    #>
    param(
        [Parameter(Mandatory)][AllowNull()][AllowEmptyCollection()]$Candidates,
        [string[]]$Roots = @(),
        [string[]]$Names = @()
    )
    $all = @(@($Candidates) | Where-Object { $null -ne $_ })
    $scoped = @(@($Roots) | Where-Object { $_ })
    if ($scoped.Count -eq 0) {
        return [pscustomobject]@{ Mine = $all; Foreign = @() }
    }
    $only = @{}
    foreach ($n in @($Names)) { if ($n) { $only[$n.ToLowerInvariant()] = $true } }

    $mine = @()
    $foreign = @()
    foreach ($p in $all) {
        $name = [string]$p.Name
        if ($only.Count -gt 0 -and -not ($name -and $only.ContainsKey($name.ToLowerInvariant()))) {
            $mine += $p
            continue
        }
        if (Test-PathUnderRoot -Path $p.ExecutablePath -Roots $scoped) { $mine += $p }
        else { $foreign += $p }
    }
    return [pscustomobject]@{ Mine = $mine; Foreign = $foreign }
}

function Get-LeakedLaneProcess {
    <#
    .SYNOPSIS
        The test binaries THIS lane started and did not take with it.
    .PARAMETER Roots
        This lane's build roots (Get-LaneBuildRoot). When given, a candidate
        whose image does not live under one of them is not this lane's leak --
        the T1648 rule, which is what keeps two concurrent runs of the same
        lane off each other's processes. Omitted means no scoping.
    .PARAMETER ExcludePids
        The pids that already carried a test-binary name before the lane
        launched. Anything on this list is somebody else's process and is never
        reported or killed, however long it has been running.
    .PARAMETER Since
        When the lane launched. A matching process created before this is not
        ours even if its pid was recycled into existence a moment later.
    .PARAMETER SkewSeconds
        Slack on -Since, because Win32_Process.CreationDate and Get-Date are
        read from different clocks and a binary launched in the same second as
        the lane must not be excluded by a few hundred milliseconds.
    #>
    param(
        [Parameter(Mandatory)][string[]]$ExeNames,
        [int[]]$ExcludePids = @(),
        [datetime]$Since,
        [int]$SkewSeconds = 5,
        [string[]]$Roots = @(),
        [string[]]$ScopedNames = @()
    )
    $exclude = @{}
    # Same null rule as the tree parameters (T982): a caller whose "pids that
    # were already running" sample found none passes an unrolled $null, and
    # `[int]$null` is 0 -- which would quietly put the idle process on the
    # exclude list instead of leaving it empty.
    foreach ($p in @($ExcludePids)) { if ($null -eq $p) { continue }; $exclude[[int]$p] = $true }
    $cutoff = $null
    if ($PSBoundParameters.ContainsKey('Since')) { $cutoff = $Since.AddSeconds(-$SkewSeconds) }

    $out = @()
    foreach ($p in @(Get-LaneTestProcess -ExeNames $ExeNames)) {
        if ($exclude.ContainsKey($p.ProcessId)) { continue }
        if ($cutoff -and $p.CreationDate -and $p.CreationDate -lt $cutoff) { continue }
        $out += $p
    }
    # T1648: and it has to have been built where this run builds.
    return @((Split-LaneLeakByRoot -Candidates $out -Roots $Roots -Names $ScopedNames).Mine)
}

function Test-BuildRunnerCommandLine {
    <#
    .SYNOPSIS
        Was this test binary launched by the ZIG BUILD RUNNER, or by something
        else?
    .DESCRIPTION
        The build runner speaks to a test binary over stdin/stdout and always
        passes `--listen=-`. Every other command line on a test binary image is
        the code under test spawning its OWN exe -- which inside a test build is
        the test runner, not the product (T933). An empty/unreadable command
        line is treated as the build runner's: a leak is reported either way,
        and only the EXPLANATION line differs, so the uncertain case must not
        accuse.
    #>
    param([string]$CommandLine)
    if (-not $CommandLine) { return $true }
    return ($CommandLine -like '*--listen=-*')
}

function Get-SelfSpawnedTestPids {
    <#
    .SYNOPSIS
        The pids in a lane's process tree that are a test binary launched BY a
        test binary -- plus everything under them.
    .DESCRIPTION
        The build runner launches each test binary directly, so a test binary
        whose ANCESTOR is also a test binary is never a legitimate step of the
        lane: it is the code under test spawning its own image (T933). That
        distinction is what keeps the stall detector honest. The detector calls
        any CPU in the tree "progress", so a self-spawned copy of the suite --
        which burns a core running every test again, and hosts a tree of
        WebView2 children while it does -- reads as a lane that is working. It
        is the opposite: the lane is waiting, and the noise is the bug.

        Descendants are included because the copy's own children (its shells,
        its WebView2 hosts) are its CPU too, and counting them would leave the
        detector fooled by the same run through a different process.
    .PARAMETER Tree
        Process objects carrying ProcessId, ParentProcessId and Name -- e.g.
        floor-lane.ps1's Get-ProcessTree output, or a CIM snapshot.

        $null is accepted and means the same thing as an empty tree (T982).
        `Mandatory` on its own REFUSES null, and a caller cannot always tell it
        is passing one: a PS 5.1 function returning an empty collection unrolls
        it to $null on the way out, so a sample that found no processes -- a
        tree whose root exited a millisecond ago, or a CIM query that came back
        empty on a loaded box -- arrives here as null and used to abort the
        whole floor run with a binding exception instead of failing one lane.
        A watchdog that dies on the sample it took is worse than no watchdog.
    .PARAMETER ExeNames
        The lane's test-binary image names.
    .OUTPUTS
        [int[]] pids. Empty (the normal case) when nothing self-spawned.
    #>
    param(
        [Parameter(Mandatory)][AllowNull()][AllowEmptyCollection()]$Tree,
        [Parameter(Mandatory)][string[]]$ExeNames
    )
    $names = @{}
    foreach ($n in @($ExeNames)) { if ($n) { $names[$n.ToLowerInvariant()] = $true } }

    $byPid = @{}
    $kids = @{}
    foreach ($p in @($Tree)) {
        if ($null -eq $p) { continue }
        $id = [int]$p.ProcessId
        $byPid[$id] = $p
        $par = [int]$p.ParentProcessId
        if (-not $kids.ContainsKey($par)) { $kids[$par] = New-Object System.Collections.ArrayList }
        $null = $kids[$par].Add($id)
    }

    function Test-IsTestBinary($proc) {
        if ($null -eq $proc) { return $false }
        $n = [string]$proc.Name
        if (-not $n) { return $false }
        return $names.ContainsKey($n.ToLowerInvariant())
    }

    # T1869 (the T1840/T1867 rule): Windows recycles pids and never rewrites
    # ParentProcessId, so a process OLDER than the one now holding its parent
    # pid is not that process's child -- its real parent died and the pid was
    # handed on. Linking it in would drop a stranger's CPU from lane progress
    # (or count a stranger as the self-spawn's parent). A missing CreationDate
    # on either side keeps the old answer (link), so an undated tree degrades
    # to the pid-only walk rather than to no walk.
    function Test-ParentLink($child, $parent) {
        if ($null -eq $child -or $null -eq $parent) { return $true }
        $cBorn = $child.CreationDate
        $pBorn = $parent.CreationDate
        if ($null -eq $cBorn -or $null -eq $pBorn) { return $true }
        return ([datetime]$cBorn -ge [datetime]$pBorn)
    }

    # Roots: a test binary with a test-binary ancestor INSIDE this tree.
    $roots = @()
    foreach ($id in @($byPid.Keys)) {
        if (-not (Test-IsTestBinary $byPid[$id])) { continue }
        $child = $byPid[$id]
        $cur = [int]$child.ParentProcessId
        $guard = 0
        while ($byPid.ContainsKey($cur) -and $guard -lt 64) {
            if (-not (Test-ParentLink $child $byPid[$cur])) { break }
            if (Test-IsTestBinary $byPid[$cur]) { $roots += [int]$id; break }
            $child = $byPid[$cur]
            $cur = [int]$child.ParentProcessId
            $guard++
        }
    }

    # ...and everything under each root.
    $out = @{}
    foreach ($r in $roots) {
        $queue = New-Object System.Collections.Queue
        $queue.Enqueue([int]$r)
        while ($queue.Count -gt 0) {
            $cur = [int]$queue.Dequeue()
            if ($out.ContainsKey($cur)) { continue }
            $out[$cur] = $true
            if ($kids.ContainsKey($cur)) {
                foreach ($c in $kids[$cur]) {
                    if (-not (Test-ParentLink $byPid[[int]$c] $byPid[$cur])) { continue }
                    $queue.Enqueue([int]$c)
                }
            }
        }
    }
    $ids = @()
    foreach ($k in @($out.Keys)) { $ids += [int]$k }
    return $ids
}

function Get-LeakedProcessStack {
    <#
    .SYNOPSIS
        Every thread's stack for a leaked process, without killing it.
    .DESCRIPTION
        `cdb -pv -p <pid>` attaches NON-INVASIVELY: the target is not stopped,
        not modified and not owned by the debugger, so a hung process can be
        read and left exactly as it was for anything else that wants to look.
        `~*k` is the whole point -- a leaked binary with frozen CPU is waiting
        on something, and the wait names the bug.
    .OUTPUTS
        The transcript path on success, $null when no stack could be taken
        (no cdb, attach refused, or the process died first).
    #>
    param(
        [Parameter(Mandatory)][int]$ProcessId,
        [Parameter(Mandatory)][string]$CdbPath,
        [Parameter(Mandatory)][string]$OutDir,
        [string]$SymbolPath,
        [int]$TimeoutSeconds = 90
    )
    if (-not (Test-Path -LiteralPath $OutDir)) {
        New-Item -ItemType Directory -Path $OutDir -Force | Out-Null
    }
    $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
    $log = Join-Path $OutDir "lane-leak-$ProcessId-$stamp.log"

    # -pv attach, run every thread's stack, quit. `q` after a non-invasive
    # attach detaches; it does not kill the target (which the caller does
    # itself, deliberately, once the evidence is on disk).
    $argList = @('-pv', '-p', "$ProcessId", '-lines')
    if ($SymbolPath) { $argList += @('-y', "`"$SymbolPath`"") }
    $argList += @('-c', '"~*k; q"')

    try {
        $p = Start-Process -FilePath $CdbPath -ArgumentList ($argList -join ' ') `
            -RedirectStandardOutput $log -NoNewWindow -PassThru
        $null = $p.Handle
    }
    catch {
        return $null
    }
    if (-not $p.WaitForExit($TimeoutSeconds * 1000)) {
        try { Stop-Process -Id $p.Id -Force -ErrorAction Stop } catch {}
        return $null
    }
    if (-not (Test-Path -LiteralPath $log)) { return $null }
    # A refused attach still writes a transcript, so judge on content: a real
    # capture always contains at least one thread header.
    $body = Get-Content -LiteralPath $log -Raw -ErrorAction SilentlyContinue
    if (-not $body -or $body -notmatch '(?m)^\s*#?\s*\d+\s+Id:') { return $null }
    return $log
}

function Get-LaneSweepLedgerPath {
    <#
    .SYNOPSIS
        Where every lane leak sweep records the binaries it killed (T1432).
    .DESCRIPTION
        Box-wide on purpose: the run that kills a binary and the run whose lane
        that binary belonged to are DIFFERENT runs (the T1648 shape - the soak
        daemon's round and a turn's floor), so a record kept by the sweeper's
        own output is exactly the one the victim never reads. On 2026-09-07 the
        sweeper's line said `leaked test binaries: 1` and the victim's said
        `0` - both true, about two different runs - and the victim's lane read
        as a bare exit 255. GHOZTTY_LANE_SWEEP_LEDGER moves it, for the
        acceptance harness only.
    #>
    if ($env:GHOZTTY_LANE_SWEEP_LEDGER) { return $env:GHOZTTY_LANE_SWEEP_LEDGER }
    return (Join-Path $env:TEMP 'ghoztty-lane-sweeps.jsonl')
}

function Get-LaneStackTopFrame {
    <#
    .SYNOPSIS
        Where a swept binary's MAIN thread was: its top non-system frame, and
        the zig test it was inside, read from a `~*k` transcript.
    .DESCRIPTION
        Thread 0 is the build runner's test thread (`mainServer` runs the tests
        on it), so its stack is the answer to "which test wedged, and where".
        System frames (ntdll, KERNELBASE, ...) are skipped because a blocked
        thread's top is always a wait in ntdll, which names nothing.
    .OUTPUTS
        Frame / Test (either may be $null), or $null when the transcript has no
        thread 0 with a frame in it.
    #>
    param([string]$StackLog, [string[]]$Lines)
    if (-not $Lines) {
        if (-not $StackLog -or -not (Test-Path -LiteralPath $StackLog)) { return $null }
        $Lines = @(Get-Content -LiteralPath $StackLog -ErrorAction SilentlyContinue)
    }
    $system = '^(ntdll|kernelbase|kernel32|win32u|user32|ucrtbase|msvcrt|combase|rpcrt4|sechost|wow64\w*)(!|\+0x)'
    $inMain = $false
    $frame = $null
    $test = $null
    foreach ($line in @($Lines)) {
        if ($line -match '^\s*[.#]?\s*\d+\s+Id:\s') {
            if ($inMain) { break }
            $inMain = ($line -match '^\s*[.#]?\s*0\s+Id:\s')
            continue
        }
        if (-not $inMain) { continue }
        # `Child-SP RetAddr Call Site`: the call site is the third column, and
        # an inline frame's two address columns are dashes.
        # The site runs to the `[file @ line]` suffix (-lines), not to the first
        # space: zig names a test frame `test.<the test's own name>`, spaces
        # and all.
        if ($line -notmatch '^\s*(?:[0-9a-f`]+|\(Inline Function\))\s+[0-9a-f`-]+\s+(.+?)(?:\s+\[.*\])?\s*$') { continue }
        $site = $Matches[1]
        if ($site -notmatch '!' -and $site -notmatch '\+0x') { continue }
        if (-not $frame -and $site -notmatch $system) { $frame = $site }
        if (-not $test -and $site -match '!test\.(.+?)\+0x[0-9a-f]+$') { $test = $Matches[1] }
    }
    if (-not $frame) { return $null }
    return [pscustomobject]@{ Frame = $frame; Test = $test }
}

function Format-LaneStackTopFrame {
    param($Top)
    if ($null -eq $Top) { return $null }
    $s = $Top.Frame
    if ($Top.Test) { $s += " (in test '$($Top.Test)')" }
    return $s
}

function Add-LaneSweepRecord {
    <#
    .SYNOPSIS
        Append one swept binary to the box-wide sweep ledger (T1432).
    .DESCRIPTION
        Best effort, never throws: a ledger that cannot be written costs the
        victim its explanation, and must not also cost the sweeper its verdict.
        Trimmed to the newest 200 records once it passes 256 KB.
    #>
    param(
        [Parameter(Mandatory)]$Process,
        [string]$StackLog,
        $Top,
        [string]$Sweeper = '',
        [string]$LedgerPath = (Get-LaneSweepLedgerPath)
    )
    try {
        $created = $null
        if ($Process.CreationDate) { $created = ([datetime]$Process.CreationDate).ToString('o') }
        $rec = [ordered]@{
            time       = (Get-Date).ToString('o')
            pid        = [int]$Process.ProcessId
            name       = [string]$Process.Name
            exe        = [string]$Process.ExecutablePath
            created    = $created
            sweeperPid = $PID
            sweeper    = $Sweeper
            stack      = $StackLog
            frame      = $(if ($Top) { $Top.Frame } else { $null })
            test       = $(if ($Top) { $Top.Test } else { $null })
        }
        $dir = Split-Path -Parent $LedgerPath
        if ($dir -and -not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
        $json = ($rec | ConvertTo-Json -Compress)
        for ($i = 0; $i -lt 5; $i++) {
            try { [System.IO.File]::AppendAllText($LedgerPath, $json + "`r`n"); break }
            catch { Start-Sleep -Milliseconds 100 }
        }
        $fi = Get-Item -LiteralPath $LedgerPath -ErrorAction SilentlyContinue
        if ($fi -and $fi.Length -gt 256KB) {
            $keep = @(Get-Content -LiteralPath $LedgerPath -ErrorAction SilentlyContinue | Select-Object -Last 200)
            [System.IO.File]::WriteAllLines($LedgerPath, [string[]]$keep)
        }
    }
    catch {
        Write-Host "  (could not record the sweep in $LedgerPath : $($_.Exception.Message))"
    }
}

function Get-LaneSweepVictim {
    <#
    .SYNOPSIS
        The test binaries of THIS lane that some leak sweep killed while the
        lane was running (T1432).
    .DESCRIPTION
        A record matches when it was written at or after the lane started AND
        the binary was this lane's: its image lives under one of the lane's
        build roots, or its pid (with the same creation time, so a recycled pid
        cannot match) was seen in the lane's own process tree. Ask BEFORE this
        run's own sweep, which only ever records binaries that outlived the
        lane's verdict and so can never be what turned it red.
    .PARAMETER Seen
        Hashtable pid -> creation datetime of the test binaries the watchdog saw
        in the lane's tree.
    #>
    param(
        [Parameter(Mandatory)][datetime]$Since,
        [string[]]$Roots = @(),
        [hashtable]$Seen = @{},
        [string]$LedgerPath = (Get-LaneSweepLedgerPath),
        [int]$SkewSeconds = 2
    )
    if (-not (Test-Path -LiteralPath $LedgerPath)) { return @() }
    $cutoff = $Since.AddSeconds(-$SkewSeconds)
    $scoped = @(@($Roots) | Where-Object { $_ })
    $out = @()
    foreach ($line in @(Get-Content -LiteralPath $LedgerPath -ErrorAction SilentlyContinue)) {
        if (-not $line -or -not $line.Trim()) { continue }
        try { $r = $line | ConvertFrom-Json } catch { continue }
        try { $when = [datetime]::Parse([string]$r.time, $null, [System.Globalization.DateTimeStyles]::RoundtripKind).ToLocalTime() }
        catch { continue }
        if ($when -lt $cutoff) { continue }
        $mine = $false
        if ($scoped.Count -gt 0 -and $r.exe -and (Test-PathUnderRoot -Path $r.exe -Roots $scoped)) { $mine = $true }
        if (-not $mine -and $r.pid -and $Seen.ContainsKey([int]$r.pid)) {
            $seenAt = $Seen[[int]$r.pid]
            if (-not $r.created -or $null -eq $seenAt) { $mine = $true }
            else {
                try {
                    $c = [datetime]::Parse([string]$r.created, $null, [System.Globalization.DateTimeStyles]::RoundtripKind).ToLocalTime()
                    if ([math]::Abs(($c - [datetime]$seenAt).TotalSeconds) -le $SkewSeconds) { $mine = $true }
                }
                catch { $mine = $true }
            }
        }
        if ($mine) {
            $out += [pscustomobject]@{
                Time = $when; ProcessId = [int]$r.pid; Name = [string]$r.name; Exe = [string]$r.exe
                SweeperPid = [int]$r.sweeperPid; Sweeper = [string]$r.sweeper
                Stack = [string]$r.stack; Frame = [string]$r.frame; Test = [string]$r.test
            }
        }
    }
    return $out
}

function Format-LaneSweepVictim {
    <#
    .SYNOPSIS
        The lines a lane prints for a binary of its own that a sweep killed.
    #>
    param([Parameter(Mandatory)]$Victim, [string]$LaneName = '')
    $who = if ($Victim.Sweeper) { "$($Victim.Sweeper), pid $($Victim.SweeperPid)" } else { "pid $($Victim.SweeperPid)" }
    $lines = @()
    $lines += ("LANE {0} SWEPT: {1} pid={2} was killed at {3} by a lane leak sweep ({4}) while this lane was running it - the run is UNMEASURED past that point, not a product failure (T1432)" -f `
            $LaneName, $Victim.Name, $Victim.ProcessId, $Victim.Time.ToString('HH:mm:ss'), $who)
    if ($Victim.Exe) { $lines += "  binary: $($Victim.Exe)" }
    if ($Victim.Frame) {
        $f = $Victim.Frame
        if ($Victim.Test) { $f += " (in test '$($Victim.Test)')" }
        $lines += "  main thread was at: $f"
    }
    else { $lines += '  main thread: unknown (the sweep took no stack)' }
    if ($Victim.Stack) { $lines += "  stack (all threads): $($Victim.Stack)" }
    return $lines
}

function Invoke-LaneLeakSweep {
    <#
    .SYNOPSIS
        Report every leaked lane test binary, explain it, then reap it.
    .DESCRIPTION
        Loud by construction, in the shape of the CACHE HEAL lines: one
        `LANE LEAK` line per process naming what it is, when it started, how
        much CPU it has burned and how long it has outlived its lane, then
        either the stack that was captured or why there is none, then whether
        it was killed. A leak that is only ever a number in a summary line is
        one nobody can act on.
    .PARAMETER NoKill
        Report and explain, leave the processes alone (floor-lane's -NoSweep).
    .OUTPUTS
        Found / Swept / Stacks, so the caller can put the count on its own
        summary line.
    #>
    param(
        [Parameter(Mandatory)][AllowNull()][AllowEmptyCollection()]$Leaked,
        [string]$CdbPath,
        [string]$OutDir,
        [int]$StackTimeoutSeconds = 90,
        [switch]$NoStack,
        [switch]$NoKill,
        # Who is sweeping, in words, for the victim's report (T1432).
        [string]$Sweeper = ''
    )
    # Null is an empty leak set, not a leak (T982): an empty result unrolls to
    # $null on the way out of a PS 5.1 function, and `@($null)` is a ONE-element
    # array holding null -- so counting it straight would report a phantom leak
    # with no pid, on exactly the runs where nothing leaked.
    $found = @(@($Leaked) | Where-Object { $null -ne $_ })
    $swept = 0
    $stacks = @()
    if ($found.Count -eq 0) {
        return [pscustomobject]@{ Found = 0; Swept = 0; Stacks = @() }
    }

    $now = Get-Date
    foreach ($p in $found) {
        $age = ''
        if ($p.CreationDate) {
            $mins = [int]([math]::Round(($now - $p.CreationDate).TotalMinutes))
            $age = " started=$($p.CreationDate.ToString('HH:mm:ss')) age=${mins}m"
        }
        Write-Host ("LANE LEAK: {0} pid={1} still running after the lane's verdict (cpu={2}s{3})" -f `
                $p.Name, $p.ProcessId, $p.CpuSeconds, $age)
        if ($p.PSObject.Properties['CommandLine']) {
            if ($p.CommandLine) { Write-Host "  launched as: $($p.CommandLine)" }
            if (-not (Test-BuildRunnerCommandLine -CommandLine $p.CommandLine)) {
                # The whole diagnosis, on the line where the leak is reported:
                # this copy was started by the code under test, which inside a
                # test build means the test runner was spawned as if it were the
                # product (T933, src/os/self_exe.zig).
                Write-Host '  SELF-SPAWN: the code under test launched its own image (no --listen=-, so this is not the build runner)'
            }
        }

        $stack = $null
        $top = $null
        if (-not $NoStack -and $CdbPath -and $OutDir) {
            $sym = $null
            if ($p.ExecutablePath) { $sym = Split-Path -Parent $p.ExecutablePath }
            $stack = Get-LeakedProcessStack -ProcessId $p.ProcessId -CdbPath $CdbPath `
                -OutDir $OutDir -SymbolPath $sym -TimeoutSeconds $StackTimeoutSeconds
            if ($stack) {
                Write-Host "  stack (all threads, non-invasive): $stack"
                $stacks += $stack
                # T1432: the answer, not just the file it is in.
                $top = Get-LaneStackTopFrame -StackLog $stack
                if ($top) { Write-Host "  main thread was at: $(Format-LaneStackTopFrame -Top $top)" }
            }
            else {
                Write-Host '  no stack: the non-invasive attach produced none (process gone, or attach refused)'
            }
        }
        elseif (-not $NoStack) {
            Write-Host '  no stack: no cdb.exe found (scripts\crash-catch.ps1 explains where it is looked for)'
        }

        if ($NoKill) {
            Write-Host '  left running (-NoSweep)'
            continue
        }
        try {
            Stop-Process -Id $p.ProcessId -Force -ErrorAction Stop
            $swept++
            Write-Host '  swept'
            # T1432: if this binary still belonged to a running lane, that lane
            # is about to read exit 255 with nothing to say - so say it where
            # that lane will look.
            Add-LaneSweepRecord -Process $p -StackLog $stack -Top $top -Sweeper $Sweeper
        }
        catch {
            Write-Host "  could not stop it: $($_.Exception.Message)"
        }
    }
    return [pscustomobject]@{ Found = $found.Count; Swept = $swept; Stacks = $stacks }
}
