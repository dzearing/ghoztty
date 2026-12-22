<#
.SYNOPSIS
    Size/free-space accounting for the zig build caches, and the whole-cache
    clear that keeps the repo drive from filling up (T1054).

.DESCRIPTION
    Zig never evicts: every distinct build hash keeps its full output under
    `.zig-cache\o\<hash>\`, and a debug `ghoztty.exe` is 48 MB with a 100 MB
    `.pdb` beside it. Four floor lanes several times a day plus acceptance and
    staging builds is ~40 GB a day, and on 2026-08-21 that reached exactly 0
    bytes free on D: -- 31,359 entries, 1,235 GB. What that looks like from
    inside a turn is worse than an out-of-disk message: every lane dies in five
    seconds with a bare `error: Unexpected` from zig, which reads as red code.

    Two rules come out of that morning, and they are why this file is shaped
    the way it is.

    **Clear WHOLE, never by age.** The first remedy tried was an age prune of
    `.zig-cache\o` (28,369 entries, 1,082 GB) and it broke the very next lane:
    Zig's manifests under `.zig-cache\h\` still recorded those outputs as hits,
    so the build runner failed with `failed to spawn build runner
    .zig-cache\o\<hash>\build.exe: FileNotFound`. The user's call on seeing it
    was "clear it completely and start fresh if this is just build artifacts",
    and that is the policy: a cache that is entirely regenerable does not need
    a subtle eviction policy, and the subtle policy is what produced the
    dangling manifests. `Clear-BuildCache` therefore removes the cache
    directory whole -- `o\`, `h\`, `c\`, `tmp\`, all of it.

    **Ask the cheap question first.** The trigger is FREE SPACE, which is an
    O(1) call to the drive; a claim on a healthy box must not walk 30,000
    directories to learn that nothing is wrong. `Get-BuildCacheState` therefore
    never sums file sizes. Its second, still-cheap signal is the ENTRY COUNT of
    `.zig-cache\o` -- one non-recursive directory enumeration, no stat per file
    -- used as a size proxy at the measured ~40 MB per entry. That proxy is
    approximate on purpose: it only has to be right about "this cache is now
    enormous", and it is bounded by the free-space trigger on any drive where
    being wrong would matter.

.NOTES
    Functions only; no side effects at load. Dot-source from a CLI
    (scripts\build-cache.ps1) or a harness.
#>

# Remove-TreeHard: the clear has to survive the filenames a fetched package
# can hold (T1499). Sourcing it here rather than at every caller keeps
# `Clear-BuildCache` usable from a harness that knows nothing about it.
. (Join-Path $PSScriptRoot 'HardDelete.ps1')

# Measured on 2026-08-21: 31,359 entries in `.zig-cache\o` totalled 1,235 GB.
# Used to turn the cheap entry count into a size estimate, and documented as an
# average rather than a rule -- entries range from a few KB of generated zig to
# a 48 MB exe plus a 100 MB pdb.
$script:BUILDCACHE_MB_PER_ENTRY = 40

function Get-DriveFreeGB {
    <#
        Free gigabytes on the volume a path lives on, or $null when the path
        names no reachable volume. O(1): a DriveInfo query, never a walk.
    #>
    param([Parameter(Mandatory = $true)][string]$Path)
    try {
        $full = [System.IO.Path]::GetFullPath($Path)
        $root = [System.IO.Path]::GetPathRoot($full)
        if (-not $root) { return $null }
        $di = New-Object System.IO.DriveInfo($root)
        if (-not $di.IsReady) { return $null }
        return [math]::Round($di.AvailableFreeSpace / 1GB, 1)
    } catch { return $null }
}

function Resolve-ZigGlobalCacheDir {
    <#
        Where zig's GLOBAL cache lives for a build out of $RepoPath. One copy
        of the rule, because two would be free to disagree: floor-lane.ps1
        delegates here rather than keeping its own.

        CLAUDE.md/T243: the global cache MUST sit on the repo's drive, or zig
        0.15.2's build runner panics in convertPathArg before any test runs.
    #>
    param(
        [Parameter(Mandatory = $true)][string]$RepoPath,
        [string]$Explicit
    )
    if ($Explicit) { return $Explicit }
    if ($env:ZIG_GLOBAL_CACHE_DIR) { return $env:ZIG_GLOBAL_CACHE_DIR }
    $drive = (Split-Path -Qualifier $RepoPath)
    return (Join-Path $drive '\zig-global-cache')
}

function Get-FloorLaneRoot {
    <#
        Where ONE floor lane builds when `floor-lane.ps1 -Lane all` runs the
        lanes side by side (T1959): `<repo>\zig-lanes\<lane>`, holding that
        lane's own `.zig-cache` and `zig-out`. One copy of the rule, because the
        cache sweeper must find the same directories the lanes write.

        Separate roots are what make concurrent lanes safe here, not a speed
        trick: a lane's leak sweep and WebView sweep claim every test binary
        under ITS build root (T1648), so two lanes sharing `<repo>\.zig-cache`
        would each reap the other's running tests. The cache stays named
        `.zig-cache` so the torn-entry healer (lib\CacheHeal.ps1), which keys on
        that path segment, still recognizes it.
    #>
    param(
        [Parameter(Mandatory = $true)][string]$RepoPath,
        [Parameter(Mandatory = $true)][string]$Lane
    )
    return (Join-Path (Join-Path $RepoPath 'zig-lanes') $Lane)
}

function Get-FloorLaneCacheDirs {
    <# Every per-lane `.zig-cache` that exists under `<repo>\zig-lanes` (T1959). #>
    param([Parameter(Mandatory = $true)][string]$RepoPath)
    $base = Join-Path $RepoPath 'zig-lanes'
    if (-not (Test-Path -LiteralPath $base)) { return @() }
    $out = @()
    foreach ($d in @(Get-ChildItem -LiteralPath $base -Directory -ErrorAction SilentlyContinue)) {
        $c = Join-Path $d.FullName '.zig-cache'
        if (Test-Path -LiteralPath $c) { $out += $c }
    }
    return $out
}

function Resolve-BuildTempDir {
    <#
        Where a BUILD should scratch. Same shape and the same reason as
        `Resolve-ZigGlobalCacheDir` above: one copy of the rule, on the repo's
        own drive.

        T1431. Zig's C/C++ compile steps (glslang, oniguruma, translate-c,
        helpgen) write their intermediates into %TEMP%, which on this box lives
        on C: while everything else the build touches lives on D:. On
        2026-09-07 C: had 0.1 GB free and every `zig build` died with a bare
        `error: Unexpected` naming no file, no line and no disk -- the T1054
        failure again, but on a drive nothing was measuring, so the cache
        sweeper reported 1 TB free while the build could not write a byte.
        Pointing TMP/TEMP at the repo drive made the same build succeed with no
        other change.

        `GHOZTTY_BUILD_TEMP` overrides, which is what lets the acceptance
        harness drive a fixture directory instead of the real one.
    #>
    param(
        [Parameter(Mandatory = $true)][string]$RepoPath,
        [string]$Explicit
    )
    if ($Explicit) { return $Explicit }
    if ($env:GHOZTTY_BUILD_TEMP) { return $env:GHOZTTY_BUILD_TEMP }
    $drive = (Split-Path -Qualifier $RepoPath)
    return (Join-Path $drive '\zig-build-temp')
}

function Push-BuildTempEnv {
    <#
        Create the build scratch directory, point this process's TMP/TEMP at it,
        and return the values that were there before so `Pop-BuildTempEnv` can
        put them back.

        Deliberately environment-based rather than a flag on the zig command
        line: the compile steps that fill %TEMP% are several layers below the
        caller (zig -> clang -> a linker temp), and an environment a child
        inherits is the only place all of them can be reached from.

        Scoped rather than permanent because these callers keep using %TEMP% for
        their OWN files - a build log, a version probe - and a helper that moved
        those too would relocate paths its caller had already printed. A caller
        that must not move its own %TEMP% at all (`floor-lane.ps1`, whose lane
        logs an acceptance harness finds by path) asks `Resolve-BuildTempDir`
        instead and sets the two variables on the build shell it spawns.
    #>
    param(
        [Parameter(Mandatory = $true)][string]$RepoPath,
        [string]$Explicit
    )
    $dir = Resolve-BuildTempDir -RepoPath $RepoPath -Explicit $Explicit
    if (-not (Test-Path -LiteralPath $dir)) {
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
    }
    $prev = @{ TMP = $env:TMP; TEMP = $env:TEMP; Dir = $dir }
    $env:TMP = $dir
    $env:TEMP = $dir
    return $prev
}

function Pop-BuildTempEnv {
    <#
        Restore what `Push-BuildTempEnv` replaced. Tolerates $null so a caller
        can put this in a `finally` without asking whether the push happened.
    #>
    param($Previous)
    if (-not $Previous) { return }
    $env:TMP = $Previous.TMP
    $env:TEMP = $Previous.TEMP
}

function Get-SystemTempState {
    <#
        How much room the drive %TEMP% is on has left, and whether a build
        would be redirected off it.

        Reported rather than acted on: %TEMP% belongs to the user's session, so
        the remedy for a full C: is the redirect above plus a human deleting
        something -- never this script clearing a directory Windows and every
        other program on the box share. What it exists to stop is the SILENT
        version, where a claim prints 1 TB free about D: and the very next lane
        dies on C: with a message about neither.

        Returns Path, Drive, FreeGB, BuildTemp, Redirected, Low, Critical,
        Summary.
    #>
    param(
        [Parameter(Mandatory = $true)][string]$RepoPath,
        # At or below this, the summary says so out loud. 10 GB is the same
        # floor `floor-lane.ps1` refuses a lane below, so the two numbers cannot
        # tell different stories about the same box.
        [double]$LowFreeGB = 10,
        # At or below this, the redirect is NOT enough (T3937): on 2026-11-29
        # C: at 0.2 GB failed every zig build with 'error: Unexpected' while
        # TMP/TEMP and the zig cache all pointed at D:. Something in the
        # toolchain or the OS (the page file grows on C:) still needs room on
        # the system drive, so the summary must not say "does not stop a
        # build" down here. The same build was green again at 5.6 GB.
        [double]$CriticalFreeGB = 2,
        [string]$TempPath,
        [string]$BuildTemp
    )
    if (-not $TempPath) { $TempPath = $env:TEMP }
    $buildTempDir = Resolve-BuildTempDir -RepoPath $RepoPath -Explicit $BuildTemp

    $drive = ''
    $free = $null
    if ($TempPath) {
        try { $drive = Split-Path -Qualifier ([System.IO.Path]::GetFullPath($TempPath)) } catch { $drive = '' }
        $free = Get-DriveFreeGB -Path $TempPath
    }
    $buildDrive = ''
    try { $buildDrive = Split-Path -Qualifier ([System.IO.Path]::GetFullPath($buildTempDir)) } catch { $buildDrive = '' }

    $redirected = ($drive -ne '') -and ($buildDrive -ne '') -and ($drive -ne $buildDrive)
    $low = ($null -ne $free) -and ($free -le $LowFreeGB)
    $critical = ($null -ne $free) -and ($free -le $CriticalFreeGB)

    $freeText = if ($null -eq $free) { 'unknown' } else { "$free GB" }
    $summary =
        if ($critical) {
            "SYSTEM DRIVE FULL: $drive has $freeText free - zig builds fail with a bare 'error: Unexpected' even with their scratch on another drive (T3937); nothing built on this box is evidence until room is freed on $drive"
        } elseif ($low -and $redirected) {
            "system temp low: $drive has $freeText free - builds scratch in $buildTempDir instead, so this does not stop a build"
        } elseif ($low) {
            "system temp low: $drive has $freeText free and builds scratch there - a zig build will fail with a bare 'error: Unexpected'"
        } else {
            "system temp ok: $drive $freeText free, builds scratch in $buildTempDir"
        }

    return @{
        Path       = $TempPath
        Drive      = $drive
        FreeGB     = $free
        BuildTemp  = $buildTempDir
        Redirected = $redirected
        Low        = $low
        Critical   = $critical
        Summary    = $summary
    }
}

function Get-BuildCacheEntryCount {
    <#
        Number of output entries in a zig cache, counted with ONE non-recursive
        directory enumeration of `o\`. Never stats a file, never recurses.
        Returns 0 for a cache that does not exist or has no `o\` yet.
    #>
    param([Parameter(Mandatory = $true)][string]$CacheDir)
    $o = Join-Path $CacheDir 'o'
    if (-not (Test-Path -LiteralPath $o)) { return 0 }
    try {
        $n = 0
        foreach ($d in [System.IO.Directory]::EnumerateDirectories($o)) { $n++ }
        return $n
    } catch { return 0 }
}

function Get-BuildCacheState {
    <#
        The cheap health question, asked of one or more cache directories:
        how much room is left on their drives, how many entries do they hold,
        and does that put any of them over a limit?

        Returns a hashtable with:
          Caches     - one record per cache dir (Path, Exists, Entries, EstGB, FreeGB)
          FreeGB     - the SMALLEST free space across the drives involved
          Entries    - the LARGEST entry count across the caches
          Over       - $true when a limit is exceeded
          Reason     - 'free-space' | 'entries' | '' , which limit tripped
          Warn       - $true when free space is inside the warning band but not over
          Summary    - one line, safe to print from a claim
    #>
    param(
        [Parameter(Mandatory = $true)][string[]]$CacheDirs,
        [double]$MinFreeGB = 100,
        [int]$MaxEntries = 12000,
        # Free space at or below this prints a heads-up without clearing.
        # Defaults to twice the trigger, so the warning arrives a full cycle
        # of ~40 GB/day before the clear does.
        [double]$WarnFreeGB = 0
    )
    if ($WarnFreeGB -le 0) { $WarnFreeGB = $MinFreeGB * 2 }

    $records = @()
    $minFree = $null
    # NOT $maxEntries: PowerShell variable names are case-insensitive, so that
    # spelling silently overwrites the $MaxEntries parameter and every cache
    # reads as exactly at its own ceiling.
    $peakEntries = 0
    foreach ($dir in @($CacheDirs | Where-Object { $_ })) {
        $free = Get-DriveFreeGB -Path $dir
        $entries = Get-BuildCacheEntryCount -CacheDir $dir
        $records += [pscustomobject]@{
            Path    = $dir
            Exists  = (Test-Path -LiteralPath $dir)
            Entries = $entries
            EstGB   = [math]::Round(($entries * $script:BUILDCACHE_MB_PER_ENTRY) / 1024.0, 1)
            FreeGB  = $free
        }
        if ($null -ne $free -and ($null -eq $minFree -or $free -lt $minFree)) { $minFree = $free }
        if ($entries -gt $peakEntries) { $peakEntries = $entries }
    }

    $over = $false
    $reason = ''
    if ($null -ne $minFree -and $minFree -le $MinFreeGB) { $over = $true; $reason = 'free-space' }
    elseif ($peakEntries -ge $MaxEntries) { $over = $true; $reason = 'entries' }

    $warn = (-not $over) -and ($null -ne $minFree) -and ($minFree -le $WarnFreeGB)

    $freeText = if ($null -eq $minFree) { 'unknown' } else { "$minFree GB" }
    $summary =
        if ($over -and $reason -eq 'free-space') {
            "build cache over limit: $freeText free (floor $MinFreeGB GB), $peakEntries entries"
        } elseif ($over) {
            "build cache over limit: $peakEntries entries (ceiling $MaxEntries), $freeText free"
        } elseif ($warn) {
            "build cache getting large: $freeText free, $peakEntries entries - clears below $MinFreeGB GB"
        } else {
            "build cache ok: $freeText free, $peakEntries entries"
        }

    return @{
        Caches  = $records
        FreeGB  = $minFree
        Entries = $peakEntries
        Over    = $over
        Reason  = $reason
        Warn    = $warn
        Summary = $summary
    }
}

function Clear-BuildCache {
    <#
        Remove a zig cache directory WHOLE and report what it freed. Whole,
        not by age: pruning `o\` alone leaves Zig's manifests in `h\` pointing
        at outputs that no longer exist, and the next build fails with
        `failed to spawn build runner ... FileNotFound` -- a failure that reads
        like a broken repo and costs a turn to diagnose.

        Returns a record: Path, Removed ($true when the directory is gone),
        FreedGB (measured from the drive, before minus after), Error.
    #>
    param(
        [Parameter(Mandatory = $true)][string]$CacheDir,
        [switch]$WhatIf
    )
    $before = Get-DriveFreeGB -Path $CacheDir
    if (-not (Test-Path -LiteralPath $CacheDir)) {
        return [pscustomobject]@{ Path = $CacheDir; Removed = $false; FreedGB = 0; Error = 'absent' }
    }
    if ($WhatIf) {
        return [pscustomobject]@{ Path = $CacheDir; Removed = $false; FreedGB = 0; Error = 'what-if' }
    }
    # Remove-TreeHard rather than Remove-Item (T1499): a cache holds whatever
    # the archives it fetched held, and one AppleDouble `._.` inside any
    # package is enough to make the ordinary recursive delete refuse the whole
    # tree -- which here would read as a locked file and leave the
    # dangling-manifest state described below.
    $err = ''
    $r = Remove-TreeHard -Path $CacheDir
    if (-not $r.Removed) { $err = $r.Error }
    # A locked file (a lane still running, a virus scanner holding a handle)
    # leaves part of the tree behind. That is reported, not retried: a partial
    # clear is exactly the dangling-manifest state above, so the caller must be
    # able to see it happened.
    $gone = -not (Test-Path -LiteralPath $CacheDir)
    $after = Get-DriveFreeGB -Path $CacheDir
    $freed = if ($null -ne $before -and $null -ne $after) { [math]::Round($after - $before, 1) } else { 0 }
    if ($freed -lt 0) { $freed = 0 }
    return [pscustomobject]@{ Path = $CacheDir; Removed = $gone; FreedGB = $freed; Error = $err }
}

function Get-BuildCacheUser {
    <#
        The processes that may be using a build cache right now (T1061): any
        `zig.exe` - the global cache is shared by every worktree and lane on the
        box, so a compiler running for ANY of them is a reader of it - plus
        anything whose image lives under one of the cache directories, which is
        the build runner and every test binary a lane is executing.

        Clearing under one of them deletes a generated file mid-build, and the
        lane in the other window then fails on a vanished file: red code that is
        really housekeeping, the same misleading failure T1054 exists to remove.

        -ZigName exists so a harness can stand a harmless fixture in for the
        compiler. Returns records: Pid, Name, Path, Hung, AgeMinutes,
        CpuSeconds, Children, StartTime, ParentPid, ParentName (T4547). The
        caller's own process is never reported.

        HUNG (T4519): a compiler-named process with no live child, alive for
        -HungMinutes or more, that has used under -HungCpuPercent of one core
        over its life. On 2026-12-20 a WinGet `zig` shim left behind by a
        background task sat like that for nine hours (7 s of CPU, no child) and
        every claim deferred its clear "because a build is using the cache"
        while D: fell to 6 GB. A real build is never that shape: the shim's
        child is the compiler, `zig build` waits on its build runner, and the
        compiler itself burns a core. Callers report a hung one by name and do
        not count it as a user. Only the compiler-name test is judged this way;
        an image running out of a cache dir (a test binary) is always a user.

        -CommandLineRoots (T4519): a process whose command line names one of
        these paths is a user too. That is the per-TREE question the idle-lane
        sweep asks - "is anything building in D:\git\ghoztty-b?" - with that
        tree's cache paths (the build runner and the compilers name them), and
        with -ZigName @() so a compiler building some other tree does not hold
        this one's cache.
    #>
    param(
        [string[]]$CacheDirs = @(),
        [string[]]$ZigName = @('zig.exe'),
        [string[]]$CommandLineRoots = @(),
        [double]$HungMinutes = 60,
        [double]$HungCpuPercent = 0.5
    )
    $roots = @($CacheDirs | Where-Object { $_ } | ForEach-Object {
            $full = [IO.Path]::GetFullPath($_)
            if (-not $full.EndsWith('\')) { $full += '\' }
            $full
        })
    $cmdRoots = @()
    foreach ($c in @($CommandLineRoots | Where-Object { $_ })) {
        $full = ([IO.Path]::GetFullPath($c)).TrimEnd('\')
        $cmdRoots += $full
        $cmdRoots += $full.Replace('\', '/')
    }
    $procs = @()
    try { $procs = @(Get-CimInstance -ClassName Win32_Process -ErrorAction Stop) } catch { return @() }
    $now = Get-Date
    $users = @()
    foreach ($p in $procs) {
        if ([int]$p.ProcessId -eq $PID) { continue }
        $path = [string]$p.ExecutablePath
        $hit = $false
        $byName = $false
        foreach ($n in $ZigName) { if ([string]$p.Name -ieq $n) { $hit = $true; $byName = $true } }
        if (-not $hit -and $path) {
            foreach ($r in $roots) {
                if ($path.StartsWith($r, [StringComparison]::OrdinalIgnoreCase)) { $hit = $true; break }
            }
        }
        if (-not $hit -and $cmdRoots.Count -gt 0) {
            $cl = [string]$p.CommandLine
            if ($cl) {
                foreach ($r in $cmdRoots) {
                    # A root followed by a separator, a quote or the end, so
                    # D:\git\ghoztty-b never matches D:\git\ghoztty-bx.
                    $i = $cl.IndexOf($r, [StringComparison]::OrdinalIgnoreCase)
                    while ($i -ge 0) {
                        $end = $i + $r.Length
                        if ($end -ge $cl.Length -or '\/" '''.IndexOf($cl[$end]) -ge 0) { $hit = $true; break }
                        $i = $cl.IndexOf($r, $end, [StringComparison]::OrdinalIgnoreCase)
                    }
                    if ($hit) { break }
                }
            }
        }
        if (-not $hit) { continue }
        $age = $null; $cpu = $null; $kids = 0; $hung = $false
        try {
            if ($p.CreationDate) { $age = ($now - [datetime]$p.CreationDate).TotalMinutes }
            $cpu = ([double]$p.KernelModeTime + [double]$p.UserModeTime) / 1e7
        } catch { }
        if ($byName) {
            # A child is a process naming this one as parent that started after
            # it did - pid reuse would otherwise hand a dead shim a live "child".
            foreach ($q in $procs) {
                if ([int]$q.ParentProcessId -ne [int]$p.ProcessId) { continue }
                if ($p.CreationDate -and $q.CreationDate -and ([datetime]$q.CreationDate -lt [datetime]$p.CreationDate)) { continue }
                $kids++
            }
            if ($kids -eq 0 -and $null -ne $age -and $null -ne $cpu -and $age -ge $HungMinutes -and $age -gt 0) {
                $pct = 100.0 * $cpu / ($age * 60.0)
                if ($pct -lt $HungCpuPercent) { $hung = $true }
            }
        }
        # T4547: who started it, so the line says where the leftover came from
        # (the 2026-12-20 one was a Claude tool shell's `zig build`). A parent
        # that started AFTER it is a reused pid, not its parent.
        $parentName = $null
        $ppid = [int]$p.ParentProcessId
        if ($ppid -gt 0) {
            foreach ($q in $procs) {
                if ([int]$q.ProcessId -ne $ppid) { continue }
                if ($p.CreationDate -and $q.CreationDate -and ([datetime]$q.CreationDate -gt [datetime]$p.CreationDate)) { break }
                $parentName = [string]$q.Name
                break
            }
        }
        $users += [pscustomobject]@{
            Pid        = [int]$p.ProcessId
            Name       = [string]$p.Name
            Path       = $path
            Hung       = $hung
            AgeMinutes = $(if ($null -ne $age) { [math]::Round($age, 1) } else { $null })
            CpuSeconds = $(if ($null -ne $cpu) { [math]::Round($cpu, 1) } else { $null })
            Children   = $kids
            StartTime  = $(if ($p.CreationDate) { [datetime]$p.CreationDate } else { $null })
            ParentPid  = $ppid
            ParentName = $parentName
        }
    }
    return $users
}

function Format-HungBuildUser {
    <# One clause per hung compiler, for a claim line (T4519; start and parent T4547). #>
    param([object[]]$Users)
    return (@($Users | Select-Object -First 4 | ForEach-Object {
        $age = if ($null -ne $_.AgeMinutes) { '{0:N1}h old' -f ($_.AgeMinutes / 60.0) } else { 'age unknown' }
        $start = if ($_.StartTime) { 'started ' + ([datetime]$_.StartTime).ToString('yyyy-MM-dd HH:mm') + ', ' } else { '' }
        $parent = if ($_.ParentName) { "parent $($_.ParentName) pid $($_.ParentPid)" }
                  elseif ($_.ParentPid) { "parent pid $($_.ParentPid) (gone)" } else { 'no parent' }
        "$($_.Name) pid $($_.Pid) ($start$age, $($_.CpuSeconds) s CPU, no child, $parent)"
    }) -join ', ')
}

function Stop-HungBuildUser {
    <#
        Stops the hung compilers Get-BuildCacheUser found (T4547). On
        2026-12-20 a `zig build` left by a Claude tool shell sat for 35 hours
        with 8 s of CPU and no child; T4519 stopped it deferring the clear, but
        it was only named, so it went on holding whatever it had open in the
        cache (a clear under it is PARTIAL) until a turn stopped it by hand.
        Hung means no child and under -HungCpuPercent of a core for an hour or
        more: no build is that shape, so this stops it.

        The pid is re-read first and must still be the same process (same name,
        same start time); a reused pid is left alone and reported, never killed
        (the process-tree-kill lesson). Returns one record per input: Pid,
        Name, Stopped, Reason.
    #>
    param([object[]]$Users, [int]$WaitMs = 5000)
    $out = @()
    foreach ($u in @($Users | Where-Object { $_ })) {
        $rec = [pscustomobject]@{ Pid = [int]$u.Pid; Name = [string]$u.Name; Stopped = $false; Reason = '' }
        $now = $null
        try { $now = Get-CimInstance -ClassName Win32_Process -Filter "ProcessId=$([int]$u.Pid)" -ErrorAction Stop } catch { }
        if (-not $now) {
            $rec.Stopped = $true; $rec.Reason = 'already gone'
        } elseif ([string]$now.Name -ine [string]$u.Name -or
                  -not $u.StartTime -or -not $now.CreationDate -or
                  [math]::Abs(([datetime]$now.CreationDate - [datetime]$u.StartTime).TotalSeconds) -gt 1) {
            $rec.Reason = 'pid now names a different process - left alone'
        } else {
            try {
                $h = Get-Process -Id $u.Pid -ErrorAction Stop
                Stop-Process -Id $u.Pid -Force -ErrorAction Stop
                if ($h.WaitForExit($WaitMs)) { $rec.Stopped = $true; $rec.Reason = 'stopped' }
                else { $rec.Reason = "still running ${WaitMs}ms after Stop-Process" }
            } catch {
                if (-not (Get-Process -Id $u.Pid -ErrorAction SilentlyContinue)) { $rec.Stopped = $true; $rec.Reason = 'already gone' }
                else { $rec.Reason = "stop failed: $($_.Exception.Message)" }
            }
        }
        $out += $rec
    }
    return $out
}

function Get-LaneTreeCacheDirs {
    <#
        The caches a loop lane's worktree owns by itself (T4519): its repo
        `.zig-cache` and its floor lanes' caches. Never the global cache, which
        every lane shares and the claiming lane's own sweep already measures.
    #>
    param([Parameter(Mandatory = $true)][string]$Root)
    $dirs = @()
    $repoCache = Join-Path $Root '.zig-cache'
    if (Test-Path -LiteralPath $repoCache) { $dirs += $repoCache }
    $dirs += @(Get-FloorLaneCacheDirs -RepoPath $Root)
    return $dirs
}

function Get-StaleScratchDir {
    <#
        Leftovers from finished tasks that are NOT caches: `zig-out-*` staging
        copies, `.dumps`, and the per-task scratch directories under the cache
        (`t508-*`). ~3 GB when this was written.

        Reported only. Nothing here deletes them: they sit outside a cache, so
        "entirely regenerable" is an assumption rather than a fact, and the
        standing rule is to ask before deleting anything outside a cache.
    #>
    param(
        [Parameter(Mandatory = $true)][string]$Repo,
        # Every cache being managed, not just the global one: the per-task
        # scratch directories this project leaves behind (`t508-*`) sit under
        # the REPO cache, so a sweeper that only looked at the global cache
        # would report none of them.
        [string[]]$CacheDirs = @()
    )
    # Live outputs that scripts write and read today, so they are not leftovers
    # (T1062): `.dumps` is CrashCatch's default dump directory and floor-lane's
    # crash catch writes into it, `zig-out-release` is launch-upgrade's and the
    # delivery scripts' staging prefix, and `zig-out-release-stale` is the
    # older-agent build agent-upgrade.ps1 makes on demand. Reporting them every
    # turn taught the claim's reader to skip the line.
    $live = @('zig-out', '.zig-cache', '.dumps', 'zig-out-release', 'zig-out-release-stale')
    $found = @()
    foreach ($d in @(Get-ChildItem -LiteralPath $Repo -Directory -Force -ErrorAction SilentlyContinue)) {
        if ($d.Name -in $live) { continue }
        if ($d.Name -like 'zig-out-*' -or $d.Name -eq '.dumps') {
            $found += [pscustomobject]@{ Path = $d.FullName; Name = $d.Name; Kind = 'repo' }
        }
    }
    foreach ($cache in @($CacheDirs | Where-Object { $_ })) {
        if (-not (Test-Path -LiteralPath $cache)) { continue }
        foreach ($d in @(Get-ChildItem -LiteralPath $cache -Directory -Force -ErrorAction SilentlyContinue)) {
            # Zig's own subdirectories are o/h/c/tmp/z, plus p (fetched
            # packages) and b (builtin.zig per target) in the GLOBAL cache -
            # T1062 found both reported as scratch. Anything else under a cache
            # directory was put there by one of our scripts.
            if ($d.Name -in @('o', 'h', 'c', 'tmp', 'z', 'p', 'b')) { continue }
            $found += [pscustomobject]@{ Path = $d.FullName; Name = $d.Name; Kind = 'cache-scratch' }
        }
    }
    return $found
}

function Update-ScratchDirSeen {
    <#
        Stamp each scratch dir with the moment it was first seen, and say which
        are still NEW (T1062). The claim runs the sweeper once a turn, and a
        report of the same two dozen leftovers on every one of them is noise
        that trains the reader to skip the line - the guard-due list's fate. So
        a dir is announced while it is younger than -NewHours since first seen,
        long enough for the next few turns to notice a dead turn's leftover, and
        is then quiet. `build-cache.ps1 scratch` still lists every one.

        The stamp file is per worktree (`temp\` is gitignored and lane-local).
        A dir that has gone away is dropped from it, so one that comes back is
        new again. Returns the input records with FirstSeen and New added.
    #>
    param(
        # AllowNull: an empty list from Get-StaleScratchDir arrives as $null.
        [Parameter(Mandatory = $true)][AllowNull()][AllowEmptyCollection()][object[]]$Dirs,
        [Parameter(Mandatory = $true)][string]$StatePath,
        [double]$NewHours = 24,
        [datetime]$Now = (Get-Date)
    )
    $seen = @{}
    if (Test-Path -LiteralPath $StatePath) {
        try {
            $raw = Get-Content -LiteralPath $StatePath -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
            foreach ($p in @($raw.PSObject.Properties)) {
                $v = $p.Value
                if ($v -isnot [datetime]) { $v = [datetime]::Parse([string]$v, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::RoundtripKind) }
                $seen[$p.Name] = $v
            }
        } catch {
            # A torn stamp file costs one day of re-announcing, never the claim.
            $seen = @{}
        }
    }
    $out = @()
    $next = [ordered]@{}
    foreach ($d in @($Dirs | Where-Object { $_ })) {
        $first = if ($seen.ContainsKey($d.Path)) { $seen[$d.Path] } else { $Now }
        $next[$d.Path] = $first.ToString('o')
        $isNew = (($Now - $first).TotalHours -lt $NewHours)
        $out += [pscustomobject]@{ Path = $d.Path; Name = $d.Name; Kind = $d.Kind; FirstSeen = $first; New = $isNew }
    }
    try {
        $dir = Split-Path -Parent $StatePath
        if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Force $dir | Out-Null }
        [IO.File]::WriteAllText($StatePath, ($next | ConvertTo-Json -Depth 2), (New-Object Text.UTF8Encoding($false)))
    } catch { }
    return $out
}

function Get-ScratchDirReference {
    <#
        Which tracked scripts, tests or sources name this directory (T1062).
        An empty answer is what makes a leftover a delete CANDIDATE; it is
        still the user's yes that deletes it. Task files and the log are left
        out on purpose: they cite these dirs as evidence of past runs, which
        does not make anything read them.

        Returns a record, Known + Files, never a bare array: an empty array
        returned from a function unrolls to $null, which would read "named by
        nothing" as "could not ask". Known is $false outside a git repo.
    #>
    param(
        [Parameter(Mandatory = $true)][string]$Repo,
        [Parameter(Mandatory = $true)][string]$Name
    )
    if (-not (Test-Path -LiteralPath (Join-Path $Repo '.git'))) {
        return [pscustomobject]@{ Known = $false; Files = @() }
    }
    $hits = @(& git -C $Repo grep -l -F -e $Name -- scripts test src build.zig .github 2>$null | Where-Object { $_ })
    return [pscustomobject]@{ Known = $true; Files = $hits }
}
