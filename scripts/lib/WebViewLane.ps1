<#
.SYNOPSIS
  The WebView2 browser processes a test lane leaves behind, and waiting for
  them to actually be gone before the next lane asks for an environment (T592).

.DESCRIPTION
  Two of the four floor lanes (win32 and agent) stand up a REAL WebView2
  environment, and `floor-lane.ps1 -Lane all` starts the next lane the instant
  the previous one exits. Three times between 2026-08-08 and 2026-08-09 that
  produced a red floor that was not red code: the incoming lane asked for an
  environment while the outgoing lane's browser tree was still tearing down,
  got `hr=0x80004005`, and the host-floor test reported it as a failure. Each
  occurrence cost a turn, and -- worse -- taught the loop to re-run a red gate
  instead of reading it.

  What this file owns is the identity question and the wait:

  * WHICH msedgewebview2.exe processes belong to a test lane. They live under
    Program Files, so a path filter on zig-out or zig-cache never sees them.
    Two markers name them, and BOTH are needed: `--webview-exe-name=<test exe>`
    is on the browser process the test binary created, and
    `--user-data-dir=...\ghoztty-wv2test-<pid>` is on that browser AND on every
    renderer/GPU/utility child it spawned. Matching only the first counted the
    tree as one process, which is how a sweep could report "0 leaked hosts"
    while several children were still holding the profile open.

  * WAITING for them to be gone. `Stop-Process` returns before the process
    dies, and a lane that starts on that return is racing the same teardown
    the kill was meant to end.

  * The OTHER thing a lane can start into (T678): an acceptance script's viewer
    panes. `test\win32\*.ps1` launch a repo-built debug Ghoztty, open viewer
    panes in it and kill it at the end, and that browser tree carries neither
    test marker -- so the wait above reported "nothing to settle" in precisely
    the back-to-back case it exists for. `Get-WebViewAppDebugHost` names it by
    the DEBUG profile folder, which a release install never uses.

  * WHOSE RUN a lane host belongs to (T1649). Both markers above are shared by
    every concurrent run of the same lane -- the profile PREFIX is a constant
    and the exe name is the same `ghostty-test.exe` -- so a soak round ending
    its lane killed the browser processes a turn's win32 lane was using right
    then. That is T1648's cross-kill on a second resource, and the separator is
    the same one: a host belongs to the run whose BUILD ROOT its owning test
    binary was launched from. `Get-WebViewHostOwnerPid` reads that owner off the
    profile folder (or, for an exe-name-only match, off the creator), and
    `Split-WebViewHostByOwner` applies `Test-PathUnderRoot` to its image.

  Nothing here ever touches a WebView2 process that is not a test lane's: the
  user's own Ghoztty runs its viewer panes out of the same exe, and a sweep
  that took those would close the panes they are reading this in.
#>

# Test-PathUnderRoot / Get-LaneBuildRoot: ownership by build root is one rule,
# written once, for test binaries (T1648) and for the browser processes they own
# (T1649). Nothing in LaneLeak.ps1 runs at load.
. "$PSScriptRoot\LaneLeak.ps1"

# Profile directories `webview2.TestProfile` mints, one per test-binary pid.
# The name is the contract between the Zig side and this file.
$script:WEBVIEW_LANE_PROFILE_PREFIX = 'ghoztty-wv2test-'

# The profile a DEBUG ghoztty uses for its viewer panes -- the build every
# acceptance script in test\win32 launches, and the one a lane can find still
# tearing down when it starts (T678). A release install uses the same path
# WITHOUT `-debug`, so this marker can never match the user's own terminal.
$script:WEBVIEW_APP_DEBUG_PROFILE_MARKER = '\ghoztty\EBWebView-debug'

function Get-WebViewLaneHost {
    <#
    .SYNOPSIS
        Every live msedgewebview2.exe process belonging to a test lane.
    .PARAMETER ExeNames
        Test binary names (e.g. ghostty-test.exe) whose browser processes count.
    .OUTPUTS
        Zero or more Win32_Process instances. Wrap the call in @().
    #>
    param([string[]]$ExeNames)

    $found = @()
    $all = Get-CimInstance Win32_Process -Filter "Name='msedgewebview2.exe'" -ErrorAction SilentlyContinue
    foreach ($h in $all) {
        $cl = $h.CommandLine
        if (-not $cl) { continue }
        # The children carry the profile but not the embedder's exe name, so
        # the profile marker is checked first: it is the one that matches the
        # whole tree.
        if ($cl -like "*$script:WEBVIEW_LANE_PROFILE_PREFIX*") { $found += $h; continue }
        foreach ($n in @($ExeNames)) {
            if ($n -and $cl -like "*--webview-exe-name=$n*") { $found += $h; break }
        }
    }
    return $found
}

function Get-WebViewHostOwnerPid {
    <#
    .SYNOPSIS
        The pid of the TEST BINARY a lane's WebView2 host belongs to, or 0 when
        nothing on the process says.
    .DESCRIPTION
        The private profile a test binary mints carries that binary's own pid in
        the folder name -- `ghoztty-wv2test-<pid>`, minted by
        `webview2.TestProfile` -- and every process in the browser tree inherits
        the folder on its command line, children included. So the profile is an
        ownership RECORD rather than a mere marker, and it survives the tree
        being reparented, which is what makes it usable after the fact.

        A host matched only by `--webview-exe-name=` carries no profile, and
        then the creator is the best answer available: the WebView2 loader
        launches the browser process from the embedder, so the parent pid is the
        test binary until that binary exits.
    .OUTPUTS
        [int] the owning pid, or 0.
    #>
    param([string]$CommandLine, [int]$ParentProcessId = 0)

    if ($CommandLine -and $CommandLine -match "$script:WEBVIEW_LANE_PROFILE_PREFIX(\d+)") {
        return [int]$matches[1]
    }
    if ($ParentProcessId -gt 0) { return [int]$ParentProcessId }
    return 0
}

function Split-WebViewHostByOwner {
    <#
    .SYNOPSIS
        Split lane WebView2 hosts into the ones THIS run owns and the ones
        another concurrent run does (T1649).
    .DESCRIPTION
        `Get-WebViewLaneHost` answers "is this a test lane's browser process?",
        and that was the only question anyone asked until the idle soak daemon
        (T841) started running lanes alongside a turn on purpose. Both of its
        markers are shared by every concurrent run, so the end-of-lane sweep --
        which KILLS what it finds -- reached the browser processes the other
        run's tests were driving, and that run went red for somebody else's
        cleanup. Same failure as T1648, same remedy: identity is where the
        owning test binary was BUILT.

        A host is this run's when its owner is: the owner's image lives under
        one of this run's roots. An owner that is GONE is nobody's live process
        -- a true orphan, which is exactly what the sweep exists to reap -- so
        it stays ours. An owner that is alive but whose image cannot be read is
        left alone, the same conservative call `Split-LaneLeakByRoot` makes.
    .PARAMETER Roots
        This run's build roots (`Get-LaneBuildRoot`). EMPTY means no scoping is
        possible and nothing is dropped: a caller that cannot say where it built
        must not be silently disarmed.
    .OUTPUTS
        Mine / Foreign, each an array of the host objects passed in.
    #>
    param(
        [Parameter(Mandatory)][AllowNull()][AllowEmptyCollection()]$Hosts,
        [string[]]$Roots = @()
    )

    $all = @(@($Hosts) | Where-Object { $null -ne $_ })
    $scoped = @(@($Roots) | Where-Object { $_ })
    if ($scoped.Count -eq 0) {
        return [pscustomobject]@{ Mine = $all; Foreign = @() }
    }

    # One CIM lookup per distinct owner: a browser tree is a dozen processes
    # sharing one owner, and the sweep runs at every lane boundary.
    $imageOf = @{}
    $mine = @()
    $foreign = @()
    foreach ($h in $all) {
        $ownerPid = Get-WebViewHostOwnerPid -CommandLine ([string]$h.CommandLine) `
            -ParentProcessId ([int]$h.ParentProcessId)
        if ($ownerPid -le 0) { $mine += $h; continue }
        if (-not $imageOf.ContainsKey($ownerPid)) {
            $owner = Get-CimInstance Win32_Process -Filter "ProcessId=$ownerPid" -ErrorAction SilentlyContinue
            $image = $null
            if ($owner) { $image = [string]$owner.ExecutablePath }
            $imageOf[$ownerPid] = $image
        }
        $image = $imageOf[$ownerPid]
        # Owner gone: an orphan belongs to no live run, and reaping it is the
        # whole point of the sweep.
        if ($null -eq $image) { $mine += $h; continue }
        if (Test-PathUnderRoot -Path $image -Roots $scoped) { $mine += $h }
        else { $foreign += $h }
    }
    return [pscustomobject]@{ Mine = $mine; Foreign = $foreign }
}

function Get-WebViewAppDebugHost {
    <#
    .SYNOPSIS
        Every live msedgewebview2.exe process belonging to a DEBUG ghoztty --
        an acceptance run's viewer panes (T678).
    .DESCRIPTION
        The lane's own settle only ever knew about test-binary browser trees, so
        the shape it was built for -- an acceptance script, then a lane, back to
        back -- was exactly the one it could not see: `viewer-panes.ps1` stands
        up seventeen of these against a repo build and kills it at the end, and
        every one of them carries the app's profile rather than either test
        marker.

        Identity is the DEBUG profile folder and nothing else. A release install
        uses the same path WITHOUT `-debug`, so the user's own terminal -- whose
        viewer panes run out of the same exe -- can never be matched here,
        waited for, or (elsewhere in this file) killed. That exclusion is the
        rule; everything else about this function is a wait.

        It deliberately does NOT try to tell a tearing-down app from a healthy
        one. That refinement was written first and measurement threw it out: an
        acceptance script's app and its whole browser tree disappear inside a
        single 250ms sample (kill-on-close job objects take the tree with the
        app), so "orphaned" is a state that is essentially never observed, and a
        wait keyed on it would have been a no-op wearing a fix's clothes. What
        is left is honest: if a debug browser tree is up when a lane starts, the
        lane waits for it, bounded, and SAYS so if it runs out -- which also
        names the one case that legitimately costs the deadline, a dev Ghoztty
        somebody left open.
    .OUTPUTS
        Zero or more Win32_Process instances. Wrap the call in @().
    #>
    param()

    return @(Get-CimInstance Win32_Process -Filter "Name='msedgewebview2.exe'" -ErrorAction SilentlyContinue |
            Where-Object { $_.CommandLine -and $_.CommandLine -like "*$script:WEBVIEW_APP_DEBUG_PROFILE_MARKER*" })
}

function Wait-WebViewLaneSettle {
    <#
    .SYNOPSIS
        Block until no test-lane WebView2 process remains, or the deadline.
    .DESCRIPTION
        Returns rather than throws on a deadline: a lane that starts anyway is
        the behavior we have today, and the caller's job is to SAY that it did
        so the next red result can be read against it.
    .PARAMETER IncludeAppTeardown
        Also wait for a DEBUG-ghoztty browser tree (T678) -- an acceptance
        script's viewer panes, on their way down or still up. This is for the
        wait a lane does BEFORE it starts; the end-of-lane sweep stays strictly
        about the lane's own leaks, because it KILLS what it finds.
    .PARAMETER Roots
        This run's build roots (T1649). When given, only hosts owned by a test
        binary built under one of them are counted -- so a concurrent run's live
        browser tree neither holds this lane at the gate for the full deadline
        nor gets reported as an unsettled teardown that never was one.
    .OUTPUTS
        [pscustomobject] Settled (bool), WaitedMs (int; 0 when nothing was
        there on the first look), Polls (int), Remaining (int),
        RemainingApp (int).
    #>
    param(
        [string[]]$ExeNames,
        [int]$TimeoutSeconds = 20,
        [int]$PollMs = 250,
        [switch]$IncludeAppTeardown,
        [string[]]$Roots = @()
    )

    $count = {
        $lane = @((Split-WebViewHostByOwner -Hosts (Get-WebViewLaneHost -ExeNames $ExeNames) `
                    -Roots $Roots).Mine).Count
        $app = if ($IncludeAppTeardown) { @(Get-WebViewAppDebugHost).Count } else { 0 }
        [pscustomobject]@{ Lane = $lane; App = $app; Total = $lane + $app }
    }

    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $deadlineMs = [math]::Max(0, $TimeoutSeconds) * 1000
    $remaining = & $count
    $polls = 0
    while ($remaining.Total -gt 0 -and $sw.ElapsedMilliseconds -lt $deadlineMs) {
        Start-Sleep -Milliseconds ([math]::Max(10, $PollMs))
        $remaining = & $count
        $polls++
    }
    $sw.Stop()
    # Nothing there on the first look is no wait at all, however long that one
    # process query took. On a pegged box (T4614: another project's benchmark
    # at 100% CPU) the CIM query alone ran 650-2300ms, and a lane with nothing
    # to wait for printed "waited 746ms for the previous lane" -- a teardown
    # that never happened, in the exact line T592 says to read a red lane by.
    $waitedMs = if ($polls -eq 0 -and $remaining.Total -eq 0) { 0 } else { [int]$sw.ElapsedMilliseconds }
    return [pscustomobject]@{
        Settled      = ($remaining.Total -eq 0)
        WaitedMs     = $waitedMs
        Polls        = $polls
        Remaining    = [int]$remaining.Total
        RemainingApp = [int]$remaining.App
    }
}

function Get-WebViewAppProfileRoot {
    <#
    .SYNOPSIS
        The DEBUG viewer-pane profile a ghoztty launched under the given
        LOCALAPPDATA will use: `<LOCALAPPDATA>\ghoztty\EBWebView-debug` (T1477).
    .DESCRIPTION
        Mirrors `webview2_paths.zig`'s userDataFolder for a debug build. Only the
        `-debug` form is ever returned: the release form is the user's own
        terminal and nothing in a test harness waits on it.
    #>
    param([string]$LocalAppData = $env:LOCALAPPDATA)
    if (-not $LocalAppData) { return $null }
    return (Join-Path ($LocalAppData.TrimEnd('\')) 'ghoztty\EBWebView-debug')
}

function Select-WebViewProfileOrphan {
    <#
    .SYNOPSIS
        Pure: from a process list, the msedgewebview2 processes on ONE debug
        profile whose owning app is gone -- a viewer tree still tearing down
        after its app died (T1477).
    .DESCRIPTION
        The acceptance-script half of T592/T678. Each viewer script stands up a
        debug Ghoztty and kills it; the next script's app asks for the SAME
        profile, and a browser tree still unwinding on it is the hr=0x80004005
        shape. Three rules, each one a reason this is not just
        `Get-WebViewAppDebugHost`:

        * PROFILE-EXACT. A parallel acceptance worker has its own LOCALAPPDATA
          and therefore its own profile, so another worker's live viewer panes
          are never this script's to wait for. The marker-only match would
          hold every launch in a parallel sweep at the gate for the deadline.
        * ORPHANS ONLY. A tree whose app is alive is not a teardown: it is a
          script's own first window while it opens a second, or a dev Ghoztty
          somebody left open -- and WebView2 shares one browser among apps on
          the same profile, which is not the failure. The owner is the parent
          of the topmost process of the tree (the loader launches the browser
          from the embedder); an owner pid that is alive but STARTED AFTER the
          host is a reused pid, and counts as gone.
        * DEBUG ONLY. A root that is not `...\EBWebView-debug` is refused, so
          the user's release profile cannot be passed in by mistake.
    .PARAMETER Processes
        Win32_Process-shaped objects (ProcessId, ParentProcessId, CommandLine,
        CreationDate) -- every process, so owners can be looked up.
    .OUTPUTS
        The orphaned hosts. Wrap the call in @().
    #>
    param(
        [AllowNull()][AllowEmptyCollection()]$Processes,
        [Parameter(Mandatory)][string]$ProfileRoot
    )
    if ((Split-Path -Leaf $ProfileRoot.TrimEnd('\')) -ine 'EBWebView-debug') {
        throw "Select-WebViewProfileOrphan: '$ProfileRoot' is not a debug viewer profile - the release profile is the user's terminal (T1477)"
    }
    $needle = $ProfileRoot.TrimEnd('\') + '\'
    $all = @(@($Processes) | Where-Object { $null -ne $_ })
    $byPid = @{}
    foreach ($p in $all) { $byPid[[int]$p.ProcessId] = $p }

    $hosts = @($all | Where-Object {
            $_.CommandLine -and
            ([string]$_.CommandLine).IndexOf($needle, [System.StringComparison]::OrdinalIgnoreCase) -ge 0
        })
    $hostPids = @{}
    foreach ($h in $hosts) { $hostPids[[int]$h.ProcessId] = $true }

    $orphans = @()
    foreach ($h in $hosts) {
        # Climb to the top of the tree: children are parented by the browser.
        $top = $h
        for ($i = 0; $i -lt 16; $i++) {
            $pp = [int]$top.ParentProcessId
            if ($hostPids.ContainsKey($pp) -and $pp -ne [int]$top.ProcessId) { $top = $byPid[$pp] } else { break }
        }
        $ownerPid = [int]$top.ParentProcessId
        $owner = if ($ownerPid -gt 0) { $byPid[$ownerPid] } else { $null }
        $alive = $null -ne $owner
        if ($alive -and $owner.CreationDate -and $top.CreationDate -and
            ([datetime]$owner.CreationDate) -gt ([datetime]$top.CreationDate)) {
            $alive = $false   # pid reused since the browser was launched
        }
        if (-not $alive) { $orphans += $h }
    }
    return $orphans
}

function Wait-WebViewProfileSettle {
    <#
    .SYNOPSIS
        Block until no orphaned browser process remains on this run's debug
        viewer profile, or the deadline (T1477). Returns, never throws, on the
        deadline -- the launch goes ahead and the caller SAYS so.
    .OUTPUTS
        [pscustomobject] Settled, WaitedMs, Remaining, ProfileRoot.
    #>
    param(
        [string]$ProfileRoot = (Get-WebViewAppProfileRoot),
        [int]$TimeoutSeconds = 15,
        [int]$PollMs = 250
    )
    $needle = $ProfileRoot.TrimEnd('\') + '\'
    $count = {
        # Cheap first: this runs before every GUI launch, and the normal answer
        # is "no browser on this profile at all", which one name-filtered query
        # settles. Only a hit pays for the full process list owners live in.
        $wv = @(Get-CimInstance Win32_Process -Filter "Name='msedgewebview2.exe'" -ErrorAction SilentlyContinue |
                Where-Object { $_.CommandLine -and
                    ([string]$_.CommandLine).IndexOf($needle, [System.StringComparison]::OrdinalIgnoreCase) -ge 0 })
        if ($wv.Count -eq 0) { return 0 }
        $procs = @(Get-CimInstance Win32_Process -ErrorAction SilentlyContinue)
        @(Select-WebViewProfileOrphan -Processes $procs -ProfileRoot $ProfileRoot |
            Where-Object { $_.Name -ieq 'msedgewebview2.exe' }).Count
    }
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $deadlineMs = [math]::Max(0, $TimeoutSeconds) * 1000
    $remaining = & $count
    $initial = $remaining
    while ($remaining -gt 0 -and $sw.ElapsedMilliseconds -lt $deadlineMs) {
        Start-Sleep -Milliseconds ([math]::Max(10, $PollMs))
        $remaining = & $count
    }
    $sw.Stop()
    return [pscustomobject]@{
        Settled     = ($remaining -eq 0)
        WaitedMs    = [int]$sw.ElapsedMilliseconds
        Remaining   = [int]$remaining
        ProfileRoot = $ProfileRoot
        # Whether there was anything to wait for at all: the first sample.
        Waited      = ($initial -gt 0)
    }
}

function Format-WebViewProfileSettle {
    <#
    .SYNOPSIS
        The one line a launch prints about its profile settle, or '' when the
        profile was already clear (T1477). Silent in the normal case.
    #>
    param([Parameter(Mandatory)]$Settle)
    if (-not $Settle.Settled) {
        return ("[webview] PROFILE NOT SETTLED: $($Settle.Remaining) orphaned browser process(es) still on " +
            "$($Settle.ProfileRoot) after $([int]($Settle.WaitedMs / 1000))s - a viewer failure in this script " +
            "may be the previous script's teardown, not this code (T1477)")
    }
    if ($Settle.Waited) {
        return "[webview] waited $($Settle.WaitedMs)ms for the previous run's viewer browser tree to exit (T1477)"
    }
    return ''
}

function Test-WebViewProfileOwnerLive {
    <#
    .SYNOPSIS
        Is the test binary that minted this profile still running?
    .DESCRIPTION
        A pid alone is not an owner (T4614). Windows hands pids out again, and
        a profile whose owner died weeks ago is kept forever once some
        unrelated process draws the same number: 13 profiles back to
        2026-09-27 sat behind pids now held by CrossDeviceService and friends.
        A process that started AFTER the profile directory was created cannot
        be the one that created it, so it counts as gone -- the T1477 rule for
        browser trees, applied to the directory. A process whose start time
        cannot be read at all is treated as the owner: leaking one directory
        is recoverable, deleting a live run's profile is not.
    #>
    param(
        [Parameter(Mandatory)][int]$OwnerPid,
        [Parameter(Mandatory)][datetime]$ProfileCreated,
        # Test seam: a fake process lookup, pid -> start time ($null = no such
        # process). Absent means ask the box.
        [scriptblock]$StartTimeOf = $null
    )
    if ($StartTimeOf) {
        $started = & $StartTimeOf $OwnerPid
        if ($null -eq $started) { return $false }
    }
    else {
        $proc = Get-Process -Id $OwnerPid -ErrorAction SilentlyContinue
        if (-not $proc) { return $false }
        $started = $null
        try { $started = $proc.StartTime } catch {}
        if ($null -eq $started) {
            $cim = Get-CimInstance Win32_Process -Filter "ProcessId=$OwnerPid" -ErrorAction SilentlyContinue
            if ($cim) { $started = $cim.CreationDate }
        }
        if ($null -eq $started) { return $true }
    }
    # Slack for clock granularity: the binary starts a moment BEFORE it mints
    # its profile, never after, so a minute of tolerance costs nothing.
    return ([datetime]$started -le $ProfileCreated.AddMinutes(1))
}

function Remove-WebViewLaneProfile {
    <#
    .SYNOPSIS
        Delete the private profile directories of test binaries that are gone.
    .DESCRIPTION
        A test cannot delete its own: the browser process outlives it and holds
        the files open. Only a directory whose owning pid is gone is removed,
        so a concurrent run's profile is never pulled out from under it.
    .OUTPUTS
        [int] directories removed.
    #>
    param([string]$Root = $env:TEMP)

    $removed = 0
    $dirs = Get-ChildItem $Root -Directory -Filter "$script:WEBVIEW_LANE_PROFILE_PREFIX*" -ErrorAction SilentlyContinue
    foreach ($d in @($dirs)) {
        $ownerPid = 0
        if ($d.Name -match "^$script:WEBVIEW_LANE_PROFILE_PREFIX(\d+)$") { $ownerPid = [int]$matches[1] }
        if ($ownerPid -and (Test-WebViewProfileOwnerLive -OwnerPid $ownerPid -ProfileCreated $d.CreationTime)) { continue }
        try {
            Remove-Item $d.FullName -Recurse -Force -ErrorAction Stop
            $removed++
        }
        catch {}
    }
    return $removed
}

function Invoke-WebViewLaneSweep {
    <#
    .SYNOPSIS
        Kill a lane's leaked WebView2 processes, WAIT for them to exit, then
        remove the profile directories they were holding.
    .DESCRIPTION
        The order is the whole point. Killing and immediately deleting was the
        old shape, and it lost both halves on a loaded box: the delete failed
        because the browser still had the files open, and the next lane started
        while the tree was still unwinding.
        And it only ever kills THIS run's hosts (T1649). Both identity markers
        are shared by every concurrent run, so without `-Roots` a soak round
        ending its lane takes down the browser processes a turn's lane is
        driving right now -- a red lane that is somebody else's cleanup, which
        is the whole T1648 story on a second resource.
    .PARAMETER Roots
        This run's build roots (`Get-LaneBuildRoot`). Empty means no scoping,
        which is the pre-T1649 behavior for a caller that cannot say where it
        built.
    .PARAMETER ProfileRoots
        Every TEMP this run handed its test binaries (T4614). A test binary
        mints its profile under ITS OWN %TEMP%, and floor-lane gives the zig
        build a build TEMP on the repo's drive (Resolve-BuildTempDir), not this
        process's $env:TEMP. A sweep that only looked in $env:TEMP never saw
        them, and 802 dead profiles (29.9 GB) piled up on D: in two weeks.
        Empty means $env:TEMP alone.
    .OUTPUTS
        [pscustomobject] Killed (int), Settled (bool), WaitedMs (int),
        Remaining (int), ProfilesRemoved (int), Foreign (the hosts left alone
        because another run owns them).
    #>
    param(
        [string[]]$ExeNames,
        [int]$TimeoutSeconds = 20,
        [switch]$NoKill,
        [string[]]$Roots = @(),
        [string[]]$ProfileRoots = @()
    )

    $split = Split-WebViewHostByOwner -Hosts (Get-WebViewLaneHost -ExeNames $ExeNames) -Roots $Roots
    $hosts = @($split.Mine)
    if (-not $NoKill) {
        foreach ($h in $hosts) {
            try { Stop-Process -Id $h.ProcessId -Force -ErrorAction Stop } catch {}
        }
    }

    $settle = Wait-WebViewLaneSettle -ExeNames $ExeNames -TimeoutSeconds $TimeoutSeconds -Roots $Roots
    $profiles = 0
    $seen = @{}
    $wanted = @($ProfileRoots | Where-Object { $_ })
    if ($wanted.Count -eq 0) { $wanted = @($env:TEMP) }
    foreach ($pr in $wanted) {
        $key = $pr.TrimEnd('\').ToLowerInvariant()
        if ($seen.ContainsKey($key)) { continue }
        $seen[$key] = $true
        $profiles += Remove-WebViewLaneProfile -Root $pr
    }

    return [pscustomobject]@{
        Killed          = [int]$hosts.Count
        Settled         = $settle.Settled
        WaitedMs        = $settle.WaitedMs
        Remaining       = $settle.Remaining
        ProfilesRemoved = $profiles
        Foreign         = @($split.Foreign)
    }
}

function Format-WebViewSettle {
    <#
    .SYNOPSIS
        The one line a lane prints about its settle, or '' when there was
        nothing to say.
    .DESCRIPTION
        Silence is the normal case and it has to stay silent, or the signal
        drowns: a settle that waited nothing gets no line at all. A settle that
        WAITED says how long, and one that gave up says so in the words a
        reader needs when the lane behind it goes red.
    #>
    param(
        [Parameter(Mandatory)]$Settle,
        [string]$Lane = ''
    )
    $where = if ($Lane) { "LANE $Lane " } else { '' }
    $app = 0
    if ($null -ne $Settle.PSObject.Properties['RemainingApp']) { $app = [int]$Settle.RemainingApp }
    if (-not $Settle.Settled) {
        $whose = if ($app -gt 0) { "$app of them an acceptance run's viewer panes (T678)" } else { 'T592' }
        return ("${where}WEBVIEW NOT SETTLED: $($Settle.Remaining) browser process(es) still up after " +
            "$([int]($Settle.WaitedMs / 1000))s - a WebView2 failure in this lane may be that teardown, not this code ($whose)")
    }
    if ($Settle.WaitedMs -ge 500) {
        return "${where}waited $($Settle.WaitedMs)ms for the previous lane's WebView2 processes to exit"
    }
    return ''
}
